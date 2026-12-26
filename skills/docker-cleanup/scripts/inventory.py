#!/usr/bin/env python3
"""inventory.py — sort what Docker holds into what may go and what stays.

It reads Docker and prints. It removes nothing: removing is done by name, after
approval, with the commands in SKILL.md.

Usage:
  inventory.py repo [<dir>...]
  inventory.py all [--root <dir>]... [--show-keep]
  inventory.py recheck <kind>:<name>...
  inventory.py peek <volume>... [--image <local image>]
  inventory.py record <kind> <name> keep|disposable --note <text> [--replace]

repo     what belongs to these directories (default: the git work tree of the
         current directory, else the current directory). A directory that no
         longer exists (a removed worktree) can still be named: the names of its
         wp-env environments follow from its path.
all      everything on this machine. --root (default ~/Dev) is where repositories
         are looked for; rows of the tier "keep" are only counted unless
         --show-keep is given.
recheck  right before removing: exit 0 when every named object still exists and
         is not in the tier "keep", exit 1 otherwise. Remove only the names on
         the lines that start with "ok". Kinds: container, volume, image,
         wpenv-dir.
peek     the top level of each volume, mounted read-only in a container that is
         removed afterwards (no network; no image is pulled). A MySQL data
         directory is shown as the names of its databases.
record   remember an answer in the ledger, so that it is not asked twice. Kinds:
         project (the name in the owner column), container, volume, image (its
         name for every tag, or name:tag for one), database (a MySQL database
         seen by peek). A verdict is changed only with --replace. Records made at
         the same time wait for one another: each holds a lock on <ledger>.lock,
         an empty file that stays beside the ledger, while it reads the ledger
         and writes it.

Rows are tab-separated: tier, kind, name, size, owner, why. The size is what a
volume holds, the layers an image has to itself, and the files of a wp-env
directory added up (repo and all walk the directories they list, and say in the
last cell what is under wp-content/uploads; recheck does not). A container has
no size (-).

  disposable  rebuilt by the tool that made it, or recorded disposable; nothing
              uses it now
  ask         someone's data or a stopped container of a known project
  unknown     nothing says what it is (only with all)
  keep        running, attached to something running, part of a project that is
              running, used by a container, or recorded keep

A project is a Docker Compose project. A wp-env environment is one, named by
the md5 of its config file's path, or wp-env-<directory>[-<variant>]-<the first
8 digits of that md5>, in the spelling of a Compose project name (lower case
letters, digits, _ and -). An image belongs to a project only by such a name
(<environment>-wordpress and so on): any other image is kept while a container,
a stopped one too, uses it. When none does, one with a tag is unknown, and one
without a tag is disposable.

Options: --known <file> is the ledger (default: $DOCKER_CLEANUP_KNOWN, else
~/.config/docker-cleanup/known.json; a missing file is an empty ledger, one that
cannot be read or reached stops the run). Environment: WP_ENV_HOME (default
~/.wp-env; a home that is there and cannot be listed stops the run).
Test seam: DOCKER_CLEANUP_DOCKER names a substitute docker command.

Exit codes: 0 done; 1 recheck refused at least one name; 2 usage, docker
failed, the ledger cannot be read, or anything unexpected (never 1).
"""

import argparse
import contextlib
import datetime
import fcntl
import hashlib
import json
import os
import re
import signal
import subprocess
import sys
import tempfile

SELF = 'inventory.py'
DISPOSABLE, ASK, UNKNOWN, KEEP = 'disposable', 'ask', 'unknown', 'keep'
TIERS = (DISPOSABLE, ASK, UNKNOWN, KEEP)
KINDS = ('container', 'volume', 'image', 'wpenv-dir')
LEDGER_KINDS = ('project', 'container', 'volume', 'image', 'database')
VERDICTS = ('keep', 'disposable')
# The name of a wp-env environment, in its two spellings. As a Docker Compose project it has only
# what a project name can have (lower case letters, digits, _ and -): an image or a label with
# anything else in that place (the / of a namespace, a dot) is not wp-env's. The directory in the
# wp-env home keeps the spelling wp-env gave it, capitals and dots too: compose_name() makes the
# project name of it.
WPENV_PROJECT_RE = re.compile(r'^(?:[0-9a-f]{32}|wp-env-[a-z0-9_-]+-[0-9a-f]{8})$')
WPENV_DIR_RE = re.compile(r'^(?:[0-9a-f]{32}|wp-env-.+-[0-9a-f]{8})$')
MD5_NAME_RE = re.compile(r'^[0-9a-f]{32}$')
ANONYMOUS_RE = re.compile(r'^[0-9a-f]{64}$')
VOLUME_NAME_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9_.-]*$')
LEDGER_NAME_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9_.:/@-]*$')
WPENV_TEST_VOLUMES = ('mysql-test', 'tests-user-home')
WPENV_SERVICES = ('tests-wordpress', 'tests-cli', 'wordpress', 'cli')  # the longer suffix first
SKIP_DIRS = {'node_modules', 'vendor', '.git', 'tmp', 'build', 'dist'}
SCRIPT_NAMES = {'composer.json', 'package.json', 'Makefile'}
SCRIPT_SUFFIXES = ('.sh', '.bash', '.yml', '.yaml', '.mk')
MYSQL_MARKERS = {'ibdata1', 'mysql.ibd', 'auto.cnf', 'aria_log_control'}
MYSQL_SYSTEM = {'mysql', 'sys', 'performance_schema', 'information_schema', 'lost+found'}
NOT_LIVE = {'exited', 'created', 'dead'}
UNITS = {'B': 1, 'kB': 10 ** 3, 'KB': 10 ** 3, 'MB': 10 ** 6, 'GB': 10 ** 9, 'TB': 10 ** 12}
PEEK_IMAGES = ('busybox:latest', 'alpine:latest')
PEEK_BATCH = 16
PEEK_LIMIT = 300
# Prints, for each mounted volume /v/<n>: "<n> TAB d|f TAB mtime TAB name" per
# entry of its top level (the first PEEK_LIMIT of them), "<n> TAB truncated TAB
# <count>" when there are more, then "<n> TAB end" (or "<n> TAB unreadable").
PEEK_SCRIPT = r'''
for d in /v/*/; do
	n="${d%/}"; n="${n##*/}"
	if ! ls -1A "$d" >/dev/null 2>&1; then printf '%s\tunreadable\n' "$n"; continue; fi
	ls -1A "$d" | head -n @LIMIT@ | while IFS= read -r e; do
		t=f; [ -d "$d$e" ] && t=d
		printf '%s\t%s\t%s\t%s\n' "$n" "$t" "$(stat -c %Y "$d$e" 2>/dev/null || echo 0)" "$e"
	done
	c=$((0 + $(ls -1A "$d" | wc -l)))
	if [ "$c" -gt @LIMIT@ ]; then printf '%s\ttruncated\t%s\n' "$n" "$c"; fi
	printf '%s\tend\n' "$n"
done
'''.replace('@LIMIT@', str(PEEK_LIMIT))


class Fail(Exception):
    pass


class Thing:
    def __init__(self, **fields):
        self.__dict__.update(fields)


# ---- docker ----------------------------------------------------------------

def docker_command():
    return os.environ.get('DOCKER_CLEANUP_DOCKER') or 'docker'


def docker(*args):
    """The output of a docker command. A command that fails stops the run: an
    empty answer would read as "nothing is there"."""
    try:
        done = subprocess.run([docker_command()] + list(args), stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, timeout=900)
    except OSError as error:
        raise Fail('cannot run %s: %s' % (docker_command(), error.strerror or error))
    except subprocess.TimeoutExpired:
        raise Fail('docker %s did not finish in 900 seconds' % ' '.join(args[:2]))
    if done.returncode != 0:
        detail = done.stderr.decode('utf-8', 'replace').strip().splitlines()
        raise Fail('docker %s failed (exit %d)%s' % (
            ' '.join(args[:2]), done.returncode, ': ' + detail[-1] if detail else ''))
    return done.stdout.decode('utf-8', 'replace')


def docker_succeeds(*args):
    try:
        return subprocess.run([docker_command()] + list(args), stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=120).returncode == 0
    except OSError as error:
        raise Fail('cannot run %s: %s' % (docker_command(), error.strerror or error))
    except subprocess.TimeoutExpired:
        raise Fail('docker %s did not finish in 120 seconds' % ' '.join(args[:2]))


def parsed(text, what, kind):
    try:
        value = json.loads(text)
    except ValueError:
        raise Fail('docker %s did not print JSON' % what)
    if not isinstance(value, kind):
        raise Fail('docker %s printed JSON of another shape than expected' % what)
    return value


def chunks(items, size=100):
    for start in range(0, len(items), size):
        yield items[start:start + size]


def size_bytes(text):
    match = re.match(r'^\s*([0-9]+(?:\.[0-9]+)?)\s*([kKMGT]?B)\s*$', text or '')
    return int(float(match.group(1)) * UNITS[match.group(2)]) if match else None


def human(count):
    for unit, size in (('GB', 10 ** 9), ('MB', 10 ** 6), ('kB', 10 ** 3)):
        if count >= size:
            return '%.1f%s' % (count / float(size), unit)
    return '%dB' % count


def day(stamp):
    """The date of a Docker time stamp; '' for the zero time and for no time."""
    match = re.match(r'^(\d{4}-\d{2}-\d{2})', stamp or '')
    return '' if not match or match.group(1) == '0001-01-01' else match.group(1)


def short(name):
    return name[:12] if ANONYMOUS_RE.match(name) else name


# ---- reading the state -----------------------------------------------------

def wpenv_home():
    return os.path.abspath(os.path.expanduser(os.environ.get('WP_ENV_HOME') or '~/.wp-env'))


def compose_name(directory):
    """The project name Docker Compose makes of a directory name: lower case,
    and without the characters a project name cannot have."""
    return re.sub(r'[^a-z0-9_-]', '', directory.lower()).lstrip('_-')


def wpenv_project_of_image(repository):
    for service in WPENV_SERVICES:
        if repository.endswith('-' + service):
            project = repository[:-len(service) - 1]
            if WPENV_PROJECT_RE.match(project):
                return project
    return None


def container_of(raw):
    state = raw.get('State') or {}
    config = raw.get('Config') or {}
    labels = config.get('Labels') or {}
    status = state.get('Status') or 'unknown'
    return Thing(
        id=raw.get('Id') or '', name=(raw.get('Name') or '').lstrip('/'),
        status=status, live=status not in NOT_LIVE,
        finished=state.get('FinishedAt'), created=raw.get('Created'),
        image_ref=config.get('Image') or '', image_id=raw.get('Image') or '',
        project=labels.get('com.docker.compose.project') or None,
        service=labels.get('com.docker.compose.service') or None,
        workdir=labels.get('com.docker.compose.project.working_dir') or None,
        mounts=[Thing(type=m.get('Type'), name=m.get('Name') or '', source=m.get('Source') or '')
                for m in raw.get('Mounts') or []])


def load_state():
    ids = docker('ps', '-aq', '--no-trunc').split()
    raw = []
    for part in chunks(ids):
        raw.extend(parsed(docker('inspect', '--type', 'container', *part), 'inspect', list))
    containers = [container_of(item) for item in raw]

    names = docker('volume', 'ls', '-q').split()
    raw = []
    for part in chunks(names):
        raw.extend(parsed(docker('volume', 'inspect', *part), 'volume inspect', list))
    usage = parsed(docker('system', 'df', '-v', '--format', '{{json .}}'), 'system df', dict)
    for key in ('Volumes', 'Images'):
        if not isinstance(usage.get(key) or [], list):
            raise Fail('docker system df printed JSON of another shape than expected')
    sizes = {item.get('Name'): item.get('Size') for item in usage.get('Volumes') or []}
    # system df has one row per image, so a second tag of an image is missing from it:
    # the tags come from image ls -a, the size of an image's own layers from system df.
    own = {item.get('ID'): item.get('UniqueSize') for item in usage.get('Images') or []}
    # How many containers use an image, as system df counts them. (The Engine API documents
    # the same field of the image list, which image ls prints, as not computed.)
    counts = {item.get('ID'): item.get('Containers') for item in usage.get('Images') or []}
    tagged = [parsed(line, 'image ls', dict)
              for line in docker('image', 'ls', '-a', '--no-trunc', '--format', '{{json .}}').splitlines()
              if line.strip()]

    attached = {}
    for container in containers:
        for mount in container.mounts:
            if mount.type == 'volume' and mount.name:
                attached.setdefault(mount.name, []).append(container)
    volumes = []
    for item in raw:
        labels = item.get('Labels') or {}
        name = item.get('Name') or ''
        volumes.append(Thing(
            name=name, created=item.get('CreatedAt'), size=sizes.get(name),
            project=labels.get('com.docker.compose.project') or None,
            key=labels.get('com.docker.compose.volume') or None,
            anonymous=bool(ANONYMOUS_RE.match(name)) or 'com.docker.volume.anonymous' in labels,
            attached=attached.get(name, [])))

    def image_name(item):
        repository, tag = item.get('Repository') or '<none>', item.get('Tag') or '<none>'
        return None if '<none>' in (repository, tag) else '%s:%s' % (repository, tag)

    images = []
    for item in tagged:
        repository = item.get('Repository') or '<none>'
        tag = item.get('Tag') or '<none>'
        dangling = image_name(item) is None
        ident = item.get('ID') or ''
        refs = {ident}
        if not dangling:
            refs.add('%s:%s' % (repository, tag))
            if tag == 'latest':
                refs.add(repository)
        users = [c for c in containers if c.image_id == ident or c.image_ref in refs]
        try:
            counted = int(counts.get(ident) or 0)
        except (TypeError, ValueError):
            counted = 0
        images.append(Thing(
            name=ident if dangling else '%s:%s' % (repository, tag), repository=repository, ident=ident,
            dangling=dangling, size=own.get(ident), created=item.get('CreatedAt'),
            project=None if dangling else wpenv_project_of_image(repository),
            users=users, counted=counted,
            twins=sorted(name for name in (image_name(other) for other in tagged if other.get('ID') == ident)
                         if name and name != image_name(item))))

    home = wpenv_home()
    try:
        dirs = sorted(entry for entry in os.listdir(home)
                      if WPENV_DIR_RE.match(entry) and os.path.isdir(os.path.join(home, entry)))
    except FileNotFoundError:
        dirs = []  # no wp-env home: wp-env started nothing here
    except OSError as error:  # a home that cannot be listed would read as one without directories
        raise Fail('%s: the wp-env home cannot be listed (%s)' % (home, error.strerror or error))

    projects = {}

    def project(name):
        if name not in projects:
            projects[name] = Thing(name=name, containers=[], volumes=[], images=[], dir=None,
                                   dir_name=None, state='no-containers')
        return projects[name]

    for container in containers:
        if container.project:
            project(container.project).containers.append(container)
    for volume in volumes:
        if volume.project:
            project(volume.project).volumes.append(volume)
    for image in images:
        if image.project:
            project(image.project).images.append(image)
    for name in dirs:
        item = project(compose_name(name))
        if item.dir is None:
            item.dir, item.dir_name = os.path.join(home, name), name
    for item in projects.values():
        if any(c.live for c in item.containers):
            item.state = 'running'
        elif item.containers:
            item.state = 'stopped'
    return Thing(containers=containers, volumes=volumes, images=images, projects=projects, home=home)


# ---- where a project comes from ---------------------------------------------

def unique(items):
    seen = []
    for item in items:
        if item not in seen:
            seen.append(item)
    return seen


def path_forms(path):
    """The spellings of a path that tools may have seen: as given, resolved, and
    with or without macOS's /private in front of /tmp, /var and /etc."""
    forms = [path, os.path.realpath(path)]
    for form in list(forms):
        if form.startswith('/private/'):
            forms.append(form[len('/private'):])
        elif form.startswith(('/tmp/', '/var/', '/etc/')):
            forms.append('/private' + form)
    return unique(forms)


def host_path(path):
    return re.sub(r'^/host_mnt(?=/)', '', path or '')


def inside(path, directories):
    for form in path_forms(host_path(path)):
        for directory in directories:
            if form == directory or form.startswith(directory + os.sep):
                return True
    return False


def is_config_name(name):
    return name == '.wp-env.json' or (
        name.startswith('.wp-env.') and name.endswith('.json') and name != '.wp-env.override.json')


def find_configs(root, depth=3):
    found = []

    def walk(directory, left):
        try:
            entries = sorted(os.listdir(directory))
        except OSError:
            return
        for entry in entries:
            full = os.path.join(directory, entry)
            if is_config_name(entry):
                if os.path.isfile(full):
                    found.append(full)
            elif left > 0 and entry not in SKIP_DIRS and not os.path.islink(full) and os.path.isdir(full):
                walk(full, left - 1)

    walk(root, depth)
    return found


class Names:
    """The wp-env environment names that follow from config file paths."""

    def __init__(self):
        self.full = {}
        self.head = {}

    def add(self, config):
        for form in path_forms(config):
            digest = hashlib.md5(form.encode('utf-8')).hexdigest()
            self.full.setdefault(digest, config)
            self.head.setdefault(digest[:8], config)

    def config_of(self, project):
        if project in self.full:
            return self.full[project]
        match = re.match(r'^wp-env-.+-([0-9a-f]{8})$', project)
        return self.head.get(match.group(1)) if match else None


def names_under(directories):
    names = Names()
    for directory in directories:
        for config in find_configs(directory):
            names.add(config)
    return names


def compose_file_paths(directory, home):
    """Host paths that the docker-compose.yml wp-env wrote mounts from outside
    its own home: the plugin or theme the environment was made for."""
    try:
        with open(os.path.join(directory, 'docker-compose.yml'), encoding='utf-8', errors='replace') as handle:
            lines = handle.read().splitlines()
    except OSError:
        return []
    found = []
    for line in lines:
        match = re.match(r'''^\s*(?:-\s+)?['"]?(/[^'":]+):/[^'"]*['"]?\s*$''', line)
        if match and not inside(match.group(1), [home]):
            found.append(match.group(1))
    return unique(found)


def evidence_paths(project, home):
    """(path, how) pairs that say where a project comes from, apart from its name."""
    found = []
    for container in project.containers:
        if container.workdir and not inside(container.workdir, [home]):
            found.append((container.workdir, 'compose working_dir'))
    for container in project.containers:
        for mount in container.mounts:
            if mount.type == 'bind' and mount.source and not inside(mount.source, [home]):
                found.append((host_path(mount.source), 'bind mount of %s' % container.name))
    if project.dir:
        for path in compose_file_paths(project.dir, home):
            found.append((path, 'docker-compose.yml in the wp-env home'))
    return found


def source_of(project, names, home):
    config = names.config_of(project.name)
    if config:
        return config, 'config path'
    found = evidence_paths(project, home)
    return found[0] if found else (None, None)


def scope_directories(given):
    if not given:
        try:
            done = subprocess.run(['git', 'rev-parse', '--show-toplevel'], stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL)
            top = done.stdout.decode('utf-8', 'replace').strip() if done.returncode == 0 else ''
        except OSError:
            top = ''
        given = [top or os.getcwd()]
    directories = []
    for item in given:
        path = os.path.abspath(os.path.expanduser(item))
        directories.append(path.rstrip(os.sep) or os.sep)
    return unique(directories)


def script_mentions(directories, names):
    """{container name: 'file:line'} for the names that a script of these
    directories spells out (a test database started with docker run)."""
    found = {}
    if not names:
        return found
    patterns = {name: re.compile(r'(?<![A-Za-z0-9_.-])%s(?![A-Za-z0-9_.-])' % re.escape(name))
                for name in names}
    budget = [3000]

    def walk(directory, left):
        try:
            entries = sorted(os.listdir(directory))
        except OSError:
            return
        for entry in entries:
            full = os.path.join(directory, entry)
            if os.path.islink(full):
                continue
            if os.path.isdir(full):
                if left > 0 and entry not in SKIP_DIRS:
                    walk(full, left - 1)
            elif entry in SCRIPT_NAMES or entry.endswith(SCRIPT_SUFFIXES):
                if budget[0] <= 0:
                    return
                budget[0] -= 1
                try:
                    if os.path.getsize(full) > 512 * 1024:
                        continue
                    with open(full, encoding='utf-8', errors='replace') as handle:
                        lines = handle.read().splitlines()
                except OSError:
                    continue
                for number, line in enumerate(lines, 1):
                    for name, pattern in patterns.items():
                        if name not in found and pattern.search(line):
                            found[name] = '%s:%d' % (full, number)

    for directory in directories:
        walk(directory, 4)
    return found


# ---- the ledger --------------------------------------------------------------

def ledger_path(args):
    path = args.known or os.environ.get('DOCKER_CLEANUP_KNOWN') or '~/.config/docker-cleanup/known.json'
    return os.path.abspath(os.path.expanduser(path))


def entry_problem(entry):
    if not isinstance(entry, dict):
        return 'not an object'
    if entry.get('kind') not in LEDGER_KINDS:
        return 'kind must be one of %s' % ', '.join(LEDGER_KINDS)
    name = entry.get('name')
    if not isinstance(name, str) or not LEDGER_NAME_RE.match(name):
        return 'name must be a plain Docker name'
    if ANONYMOUS_RE.match(name) or name.startswith('sha256:'):
        return ('an id is not a stable name: record what the volume holds (kind database) '
                'or the container or project that makes it')
    if entry['kind'] == 'project' and name != compose_name(name):
        # Such a name matches no project, so a keep recorded under it would hold nothing.
        return ('not a name Docker Compose gives a project (lower case letters, digits, - and _). '
                'The owner column has the name to record: %s' % (compose_name(name) or '?'))
    if entry.get('verdict') not in VERDICTS:
        return 'verdict must be keep or disposable'
    if not isinstance(entry.get('note'), str) or not entry['note'].strip():
        return 'note is required: say what it is'
    if re.search(r'[\x00-\x1f\x7f]', entry['note']):
        return 'note must be one line, without tabs or other control characters'  # it is printed in a row
    return None


def dangling_link(path):
    """The first part of a path, from its end, that is a link to something that is not there."""
    part = path
    while True:
        if os.path.islink(part) and not os.path.exists(part):
            return part
        parent = os.path.dirname(part)
        if parent == part:
            return None
        part = parent


# record reads the ledger before it writes, so it cannot put right an entry that stops the reading.
LEDGER_BY_HAND = 'Correct that entry in the file, or take it out: no command runs before the ledger reads'


def read_ledger(path):
    """(the file's data, {(kind, name): entry}). No ledger yet is an empty one.
    A ledger that cannot be read or reached stops the run: going on without it
    would drop every recorded keep."""
    try:
        with open(path, encoding='utf-8') as handle:
            data = json.load(handle)
    except FileNotFoundError:
        link = dangling_link(path)
        if link:
            raise Fail('%s: cannot be reached: %s is a link to something that is not there. '
                       'Fix it, or name another ledger with --known' % (path, link))
        return {'entries': []}, {}
    except OSError as error:  # a directory that cannot be entered, a file where a directory should be
        raise Fail('%s: cannot be read (%s). Fix it, or name another ledger with --known'
                   % (path, error.strerror or error))
    except ValueError as error:
        raise Fail('%s: cannot be read as JSON (%s). Fix it, or name another ledger with --known' % (path, error))
    entries = data.get('entries') if isinstance(data, dict) else None
    if not isinstance(entries, list):
        raise Fail('%s: no "entries" list. Fix it, or name another ledger with --known' % path)
    ledger = {}
    for number, entry in enumerate(entries, 1):
        problem = entry_problem(entry)
        if problem:
            raise Fail('%s: entry %d: %s. %s' % (path, number, problem, LEDGER_BY_HAND))
        key = (entry['kind'], entry['name'])
        if key in ledger:
            raise Fail('%s: entry %d: %s %s is recorded twice. %s' % (path, number, key[0], key[1], LEDGER_BY_HAND))
        ledger[key] = entry
    return data, ledger


def recorded(ledger, *keys):
    """The entry that decides among these (kind, name) pairs: a keep wins."""
    found = [ledger[key] for key in keys if key[1] and key in ledger]
    for verdict in VERDICTS:
        for entry in found:
            if entry['verdict'] == verdict:
                return entry
    return None


def as_recorded(entry):
    return 'recorded %s: %s' % (entry['verdict'], entry['note'].strip())


# ---- sorting into tiers ------------------------------------------------------

def classify(state, ledger, known_projects, known_containers):
    """One row per container, volume, image and wp-env directory on the machine.
    known_projects and known_containers decide between ask and unknown."""
    rows = []
    projects = state.projects

    def running(name):
        return bool(name) and projects[name].state == 'running'

    def doubt(project, container_name=None):
        if project:
            return ASK if project in known_projects else UNKNOWN
        return ASK if container_name in known_containers else UNKNOWN

    tier_of_container = {}
    for container in state.containers:
        entry = recorded(ledger, ('container', container.name), ('project', container.project))
        if container.live:
            tier, why = KEEP, container.status
        elif entry and entry['verdict'] == 'keep':
            tier, why = KEEP, as_recorded(entry)
        elif running(container.project):
            tier, why = KEEP, 'its project has running containers'
        else:
            since = '%s since %s' % (container.status, day(container.finished) or day(container.created) or '?')
            if entry:
                tier, why = DISPOSABLE, '%s; %s' % (as_recorded(entry), since)
            else:
                tier, why = doubt(container.project, container.name), since
            held = [short(m.name) for m in container.mounts if m.type == 'volume' and m.name]
            if held:
                why += '; holds %s' % ', '.join(held)
        tier_of_container[container.id] = tier
        rows.append(Thing(tier=tier, kind='container', name=container.name, size=None,
                          owner=container.project or '', why=why, scope_projects=[container.project],
                          scope_containers=[container.name]))

    for volume in state.volumes:
        users = volume.attached
        owner = volume.project or (users[0].project if users else None)
        # A project's record speaks for the volumes labelled as that project's. A volume without
        # that label follows the containers that mount it, whichever of them Docker lists first.
        entry = recorded(ledger, ('volume', volume.name), ('project', volume.project),
                         *[('container', c.name) for c in users])
        live = [c for c in users if c.live]
        if live:
            tier, why = KEEP, 'attached to %s container %s' % (live[0].status, live[0].name)
        elif entry and entry['verdict'] == 'keep':
            tier, why = KEEP, as_recorded(entry)
        elif running(owner):
            tier, why = KEEP, 'its project has running containers'
        elif users:
            tiers = [tier_of_container[c.id] for c in users]
            tier = next(t for t in (KEEP, UNKNOWN, ASK, DISPOSABLE) if t in tiers)
            holder = users[tiers.index(tier)].name  # the container that decides the tier
            if tier == KEEP:
                why = 'attached to stopped container %s, which is kept' % holder
            else:
                why = 'attached to stopped container %s: free only once that is removed' % holder
                if volume.anonymous:
                    why += ' (docker rm -v takes it along)'
                elif tier == DISPOSABLE and not (ledger.get(('volume', volume.name)) or volume.project
                                                 and ledger.get(('project', volume.project))):
                    # The record that makes a container disposable speaks for its anonymous volumes,
                    # and a project's for the volumes labelled as that project's: not for another
                    # named volume that the container mounts.
                    tier = ASK
                    why += ' (a named volume: the record that makes its container disposable does not cover it)'
        elif entry:
            tier, why = DISPOSABLE, as_recorded(entry)
        elif volume.project and WPENV_PROJECT_RE.match(volume.project) and volume.key in WPENV_TEST_VOLUMES:
            tier, why = DISPOSABLE, 'wp-env tests data (%s), unattached: wp-env start makes it again' % volume.key
        elif volume.project:
            tier = doubt(volume.project)
            why = 'data of the project (%s), unattached' % (volume.key or 'volume')
        elif volume.anonymous:
            tier = UNKNOWN
            why = 'anonymous, unattached, created %s: look inside with peek' % (day(volume.created) or '?')
        else:
            tier, why = UNKNOWN, 'no compose label, unattached, created %s' % (day(volume.created) or '?')
        # The pass of a repository shows a volume labelled as one of its projects', and a volume
        # without that label when any of the containers that mount it is the repository's. The owner
        # column has room for one name: for such a volume, the project of the container listed first.
        rows.append(Thing(tier=tier, kind='volume', name=volume.name, size=volume.size,
                          owner=owner or (users[0].name if users else ''), why=why,
                          scope_projects=[volume.project] if volume.project else unique(c.project for c in users),
                          scope_containers=[c.name for c in users]))

    for image in state.images:
        entry = recorded(ledger, ('image', image.repository), ('image', image.name), ('project', image.project))
        if image.users:
            tier, why = KEEP, 'used by %d container(s), such as %s' % (len(image.users), image.users[0].name)
        elif image.counted:
            tier, why = KEEP, 'docker counts %d container(s) that use it' % image.counted
        elif entry and entry['verdict'] == 'keep':
            tier, why = KEEP, as_recorded(entry)
        elif running(image.project):
            tier, why = KEEP, 'its project has running containers'
        elif entry:
            tier, why = DISPOSABLE, as_recorded(entry)
        elif image.name in PEEK_IMAGES:  # peek pulls nothing, so without them it cannot look
            tier, why = KEEP, 'peek needs %s here, and pulls nothing' % ' or '.join(PEEK_IMAGES)
        elif image.project:
            tier, why = DISPOSABLE, 'built by wp-env, no container uses it: wp-env start builds it again'
        elif image.dangling:
            tier, why = DISPOSABLE, 'untagged, no container uses it'
        else:
            tier, why = UNKNOWN, 'no container uses it, created %s' % (day(image.created) or '?')
        if image.twins:
            why += '; the same image is also tagged %s' % ', '.join(image.twins)
        rows.append(Thing(tier=tier, kind='image', name=image.name, size=image.size, ident=image.ident,
                          owner=image.project or '', why=why, scope_projects=[image.project],
                          scope_containers=[]))

    for name in sorted(projects):
        item = projects[name]
        if not item.dir:
            continue
        entry = recorded(ledger, ('project', name))
        if item.state == 'running':
            tier, why = KEEP, 'its project has running containers'
        elif entry and entry['verdict'] == 'keep':
            tier, why = KEEP, as_recorded(entry)
        elif entry:
            tier, why = DISPOSABLE, as_recorded(entry)
        else:
            tier = doubt(name)
            why = 'files wp-env keeps for this environment (WordPress, plugins, possibly uploads), %s' % (
                'containers stopped' if item.state == 'stopped' else 'no containers')
        rows.append(Thing(tier=tier, kind='wpenv-dir', name=item.dir_name, size=None, owner=name, why=why,
                          scope_projects=[name], scope_containers=[]))
    return rows


def measure_dirs(rows, home):
    """Give the wp-env directories among rows their size, and say what they hold
    under <site>/wp-content/uploads: files that no download brings back."""
    for row in rows:
        if row.kind != 'wpenv-dir':
            continue
        top = os.path.join(home, row.name)
        total = uploads = uploaded = 0
        unread = []  # a directory that cannot be listed would read as an empty one
        for root, _, files in os.walk(top, onerror=unread.append):
            inside_uploads = os.path.relpath(root, top).split(os.sep)[1:3] == ['wp-content', 'uploads']
            for name in files:
                try:
                    size = os.lstat(os.path.join(root, name)).st_size
                except OSError as error:
                    unread.append(error)
                    continue
                total += size
                if inside_uploads:
                    uploads += 1
                    uploaded += size
        row.size, row.measured = human(total), total
        row.why += '; uploads: %d files, %s' % (uploads, human(uploaded)) if uploads else '; no uploads'
        if unread:
            row.why += '; could not read %d of its directories or files: it holds more than this' % len(unread)


def print_rows(rows):
    order = {tier: index for index, tier in enumerate(TIERS)}
    print('# tier\tkind\tname\tsize\towner\twhy')
    for row in sorted(rows, key=lambda r: (order[r.tier], r.owner, KINDS.index(r.kind), r.name)):
        print('\t'.join([row.tier, row.kind, row.name, row.size or '-', row.owner or '-', row.why]))


def print_totals(rows):
    for tier in TIERS:
        mine = [row for row in rows if row.tier == tier]
        if not mine:
            continue
        counts = ', '.join('%d %s' % (sum(1 for r in mine if r.kind == kind), kind)
                           for kind in KINDS if any(r.kind == kind for r in mine))
        volumes = sum(size_bytes(r.size) or 0 for r in mine if r.kind == 'volume')
        images = sum(size_bytes(size) or 0 for size in
                     {r.ident: r.size for r in mine if r.kind == 'image'}.values())  # an image once, whatever its tags
        line = '# %s: %s; volumes %s, images %s (their own layers only)' % (
            tier, counts, human(volumes), human(images))
        measured = [row.measured for row in mine if row.kind == 'wpenv-dir' and row.size]
        if measured:  # the directories that were walked: all leaves those of the tier keep alone
            line += ', wp-env directories %s' % human(sum(measured))
        print(line)


def print_projects(state, chosen, names, note_of):
    print('# project\tname\tstate\tsource\tnote')
    for name in sorted(chosen):
        source, how = source_of(state.projects[name], names, state.home)
        notes = [note for note in (note_of.get(name),) if note]
        if source and not os.path.exists(source):
            notes.append('the source is no longer on disk')
        print('\t'.join(['project', name, state.projects[name].state,
                         '%s (%s)' % (source, how) if source else '-', '; '.join(notes) or '-']))


def second_names(chosen, names, projects):
    """{project: note} for the environments that share one config file, and for
    a pair of the two forms of one name, which of them wp-env's commands use."""
    by_config = {}
    for name in chosen:
        config = names.config_of(name)
        if config:
            by_config.setdefault(config, []).append(name)
    notes = {}
    for config, group in by_config.items():
        if len(group) < 2:
            continue
        uses = {}
        full = [name for name in group if MD5_NAME_RE.match(name)]
        other = [name for name in group if name not in full]
        # Two spellings of one path (/tmp and /private/tmp) give two md5s: only names of one md5 are a pair.
        if len(group) == 2 and len(full) == 1 and other[0].endswith('-' + full[0][:8]):
            # lib/config/load-config.js of @wordpress/env: 10.4.0, 10.39.0 and 11.4.0 know the md5 name
            # alone; 11.10.0 to 12.2.0 keep to it while its directory is in the wp-env home, and
            # make the wp-env-... name when it is not.
            if projects[full[0]].dir:
                uses[full[0]] = 'wp-env uses this one (its directory is in the wp-env home)'
                uses[other[0]] = 'wp-env does not use this one while %s has a directory in the wp-env home' % full[0]
            else:
                uses[full[0]] = uses[other[0]] = (
                    'no directory of the md5 name in the wp-env home: wp-env 11.10 and later uses the '
                    'name that starts with wp-env-, 11.4 and earlier the md5 name')
        for name in group:
            notes[name] = '; '.join(note for note in (
                '%d environments for one config file: %s' % (
                    len(group), ', '.join(sorted(item for item in group if item != name))),
                uses.get(name)) if note)
    return notes


# ---- commands ----------------------------------------------------------------

def cmd_repo(args):
    directories = scope_directories(args.dirs)
    _, ledger = read_ledger(ledger_path(args))
    state = load_state()
    names = names_under(directories)
    for directory in directories:
        names.add(os.path.join(directory, '.wp-env.json'))  # a directory that is gone still has a name
    spellings = unique(form for directory in directories for form in path_forms(directory))

    chosen = set()
    for name, item in state.projects.items():
        if names.config_of(name) or any(inside(path, spellings) for path, _ in evidence_paths(item, state.home)):
            chosen.add(name)
    loose = [c for c in state.containers if not c.project]
    mentions = script_mentions([d for d in directories if os.path.isdir(d)], [c.name for c in loose])
    containers = {}
    for container in loose:
        mounted = [m.source for m in container.mounts if m.type == 'bind' and inside(m.source, spellings)]
        if mounted:
            containers[container.name] = 'mounts %s' % host_path(mounted[0])
        elif container.name in mentions:
            containers[container.name] = 'named in %s' % mentions[container.name]

    rows = classify(state, ledger, chosen, set(containers))
    mine = [row for row in rows
            if any(project in chosen for project in row.scope_projects)
            or any(name in containers for name in row.scope_containers)]
    print('# docker-cleanup repo: %s' % ', '.join(directories))
    if chosen:
        print_projects(state, chosen, names, second_names(chosen, names, state.projects))
    for name in sorted(containers):
        print('\t'.join(['container', name, containers[name]]))
    if not mine:
        print('# nothing in Docker belongs to these directories')
    else:
        measure_dirs(mine, state.home)
        print_rows(mine)
        print_totals(mine)
    others = len(rows) - len(mine)
    adrift = sum(1 for row in rows if row.kind == 'volume' and row.tier == UNKNOWN and not row.owner)
    # Both lines are about the rest of the machine: they are no reason to leave the repository's own pass.
    print('# not shown: %d other objects on this machine. They are for the machine-wide pass '
          '(inventory.py all), not for this one' % others)
    if adrift:
        print('# for the machine-wide pass: %d unattached volumes on this machine belong to no project. Look at '
              'them now (inventory.py all, then peek) only if this repository starts a database with docker run'
              % adrift)
    return 0


def cmd_all(args):
    roots = [os.path.abspath(os.path.expanduser(root)) for root in (args.root or ['~/Dev'])]
    _, ledger = read_ledger(ledger_path(args))
    state = load_state()
    names = names_under(roots)
    known = set()
    for name, item in state.projects.items():
        source, _ = source_of(item, names, state.home)
        if source and os.path.exists(source):
            known.add(name)
    rows = classify(state, ledger, known, set())
    print('# docker-cleanup all: repositories looked for under %s' % ', '.join(roots))
    listed = set(name for name, item in state.projects.items() if item.state != 'running')
    if listed:
        print_projects(state, listed, names, second_names(set(state.projects), names, state.projects))
    shown = rows if args.show_keep else [row for row in rows if row.tier != KEEP]
    measure_dirs(shown, state.home)
    if shown:
        print_rows(shown)
    print_totals(rows)
    if not args.show_keep:
        print('# rows of the tier keep are counted above, not listed (--show-keep)')
    return 0


def cmd_recheck(args):
    wanted = []
    for item in args.items:
        kind, _, name = item.partition(':')
        if kind not in KINDS or not name:
            raise Fail('%s: write <kind>:<name>, with a kind of %s' % (item, ', '.join(KINDS)))
        wanted.append((kind, name))
    _, ledger = read_ledger(ledger_path(args))
    state = load_state()
    rows = {}
    for row in classify(state, ledger, set(), set()):
        rows[(row.kind, row.name)] = row
        if row.kind == 'image' and row.name.endswith(':latest'):
            rows[(row.kind, row.name[:-len(':latest')])] = row
    refused = 0
    for kind, name in wanted:
        row = rows.get((kind, name))
        if row is None:
            refused += 1
            print('\t'.join(['REFUSED', kind, name, 'not there (already removed, or another name)']))
        elif row.tier == KEEP:
            refused += 1
            print('\t'.join(['REFUSED', kind, name, row.why]))
        else:
            print('\t'.join(['ok', kind, name, row.why]))
    return 1 if refused else 0


def mysql_name(directory):
    return re.sub(r'@([0-9a-f]{4})', lambda match: chr(int(match.group(1), 16)), directory)


def cmd_peek(args):
    for name in args.volumes:
        if not VOLUME_NAME_RE.match(name):
            raise Fail('%s: not a volume name (a path would be mounted from this computer)' % name)
    _, ledger = read_ledger(ledger_path(args))
    existing = set(docker('volume', 'ls', '-q').split())
    for name in args.volumes:
        if name not in existing:
            raise Fail('%s: no such volume (docker would create it)' % name)
    image = args.image
    if not image:
        image = next((candidate for candidate in PEEK_IMAGES if docker_succeeds('image', 'inspect', candidate)), None)
        if not image:
            raise Fail('neither %s is here to look with, and nothing is pulled: pass --image <a local image that has sh>'
                       % ' nor '.join(PEEK_IMAGES))
    elif not docker_succeeds('image', 'inspect', image):
        raise Fail('%s: no such local image, and nothing is pulled' % image)

    for batch in chunks(unique(args.volumes), PEEK_BATCH):
        command = ['run', '--rm', '--pull', 'never', '--network', 'none', '--read-only', '--entrypoint', 'sh']
        for index, name in enumerate(batch):
            command += ['-v', '%s:/v/%d:ro' % (name, index)]
        output = docker(*(command + [image, '-c', PEEK_SCRIPT]))
        entries = {index: [] for index in range(len(batch))}
        ended = {}
        cut = {}  # {index: the count of entries}, where only the first PEEK_LIMIT were listed
        for line in output.splitlines():
            cells = line.split('\t')
            if not cells[0].isdigit() or int(cells[0]) not in entries:
                continue
            if len(cells) == 2:
                ended[int(cells[0])] = cells[1]
            elif len(cells) == 3 and cells[1] == 'truncated':
                cut[int(cells[0])] = cells[2]
            elif len(cells) >= 4:
                entries[int(cells[0])].append((cells[1], cells[2], '\t'.join(cells[3:])))
        for index, name in enumerate(batch):
            if ended.get(index) != 'end':
                raise Fail('%s: %s' % (name, 'cannot be read' if ended.get(index) == 'unreadable'
                                       else 'the container gave no answer for it'))
            found = entries[index]
            stamps = [int(stamp) for _, stamp, _ in found if stamp.isdigit() and int(stamp) > 0]
            newest = datetime.datetime.fromtimestamp(max(stamps), datetime.timezone.utc).strftime('%Y-%m-%d') if stamps else '-'
            more = cut.get(index)
            unread = 'only the first %d of %s entries were read' % (PEEK_LIMIT, more) if more else ''
            if not found:
                cells = ['empty', '-', 'nothing in it']
            elif MYSQL_MARKERS & set(entry for _, _, entry in found):
                databases = sorted(mysql_name(entry) for kind, _, entry in found
                                   if kind == 'd' and entry not in MYSQL_SYSTEM and not entry.startswith('#'))
                kept = [db for db in databases if (ledger.get(('database', db)) or {}).get('verdict') == 'keep']
                unrecorded = [db for db in databases if ('database', db) not in ledger]
                if kept:
                    verdict = 'holds a database recorded keep: %s' % ', '.join(kept)
                elif unrecorded:
                    verdict = 'not recorded: %s' % ', '.join(unrecorded)
                elif more:  # the databases that were not listed are not known to be disposable, or absent
                    verdict = 'not judged'
                elif not databases:
                    verdict = 'no database besides the system ones'
                else:
                    verdict = 'every database is recorded disposable'
                if more:
                    verdict += '; %s, and more databases may be among the rest' % unread
                cells = ['mysql', 'databases=%s' % (','.join(databases) or '-'), verdict]
            else:
                listing = ', '.join(entry + ('/' if kind == 'd' else '') for kind, _, entry in found[:12])
                listing += ', ...' if len(found) > 12 else ''
                if more:  # the files that mark a MySQL data directory may be among the rest
                    listing += '; %s, and a database may be among the rest' % unread
                cells = ['files', 'entries=%s' % (more or len(found)), listing]
            print('\t'.join(['peek', name] + cells[:2] + ['newest=%s' % newest, cells[2]]))
    return 0


@contextlib.contextmanager
def ledger_lock(path):
    """Held by record from before it reads the ledger until it has replaced it. Without it, two
    records at once read the same entries, and the one that replaces the file last drops what
    the other added, while both say "recorded". The lock is on a file beside the ledger, as
    os.replace gives the ledger another inode each time. The kernel lets go of the lock when
    the process ends, so a record that is killed leaves none behind."""
    handle = os.open(path + '.lock', os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(handle, fcntl.LOCK_EX)
        yield
    finally:
        os.close(handle)


def cmd_record(args):
    path = ledger_path(args)
    read_ledger(path)  # a ledger that cannot be read or reached stops the run here, before anything is made
    entry = {'kind': args.kind, 'name': args.name, 'verdict': args.verdict, 'note': args.note.strip(),
             'date': datetime.date.today().isoformat()}
    problem = entry_problem(entry)
    if problem:
        raise Fail('%s %s: %s' % (args.kind, args.name, problem))
    key = (args.kind, args.name)
    # The file to lock and replace is the one the name leads to. Replacing a name that is a link
    # puts a file of its own in the link's place: the file the link led to, which another session
    # may name, stays without the new entry, and the two no longer follow one another. With the
    # lock beside that file, a record through the link and one through the file wait for each other.
    target = os.path.realpath(path)
    directory = os.path.dirname(target)
    os.makedirs(directory, exist_ok=True)
    with ledger_lock(target):
        data, ledger = read_ledger(target)  # what it holds now that no other record can write in between
        old = ledger.get(key)
        if old and old['verdict'] != args.verdict and not args.replace:
            raise Fail('%s %s is recorded %s (%s). Pass --replace to change the verdict' % (
                args.kind, args.name, old['verdict'], old['note'].strip()))
        data['entries'] = [item for item in data['entries'] if (item['kind'], item['name']) != key] + [entry]
        handle, temporary = tempfile.mkstemp(dir=directory, prefix='.known-')
        try:
            with os.fdopen(handle, 'w', encoding='utf-8') as out:
                json.dump(data, out, ensure_ascii=False, indent='\t')
                out.write('\n')
            os.replace(temporary, target)
        except BaseException:
            if os.path.exists(temporary):
                os.unlink(temporary)
            raise
    print('recorded\t%s\t%s\t%s\t%s' % (args.kind, args.name, args.verdict, path))
    return 0


def main(argv):
    if hasattr(signal, 'SIGPIPE'):
        signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument('--known', metavar='FILE')
    parser = argparse.ArgumentParser(prog=SELF, description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest='command', metavar='repo|all|recheck|peek|record')
    commands.required = True
    repo = commands.add_parser('repo', parents=[common])
    repo.add_argument('dirs', nargs='*', metavar='dir')
    repo.set_defaults(run=cmd_repo)
    everything = commands.add_parser('all', parents=[common])
    everything.add_argument('--root', action='append', metavar='DIR')
    everything.add_argument('--show-keep', action='store_true')
    everything.set_defaults(run=cmd_all)
    recheck = commands.add_parser('recheck', parents=[common])
    recheck.add_argument('items', nargs='+', metavar='kind:name')
    recheck.set_defaults(run=cmd_recheck)
    peek = commands.add_parser('peek', parents=[common])
    peek.add_argument('volumes', nargs='+', metavar='volume')
    peek.add_argument('--image', metavar='IMAGE')
    peek.set_defaults(run=cmd_peek)
    record = commands.add_parser('record', parents=[common])
    record.add_argument('kind', choices=LEDGER_KINDS)
    record.add_argument('name')
    record.add_argument('verdict', choices=VERDICTS)
    record.add_argument('--note', required=True)
    record.add_argument('--replace', action='store_true')
    record.set_defaults(run=cmd_record)
    args = parser.parse_args(argv)
    try:
        return args.run(args)
    except Fail as error:
        print('%s: %s' % (SELF, error), file=sys.stderr)
        return 2
    except Exception as error:  # never exit 1 for a failure of this script: 1 is recheck's verdict
        print('%s: unexpected %s: %s' % (SELF, type(error).__name__, error), file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
