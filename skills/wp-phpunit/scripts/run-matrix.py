#!/usr/bin/env python3
"""run-matrix.py — run a plugin's whole PHPUnit suite on chosen versions of
WordPress and WooCommerce, in several processes at once.

Usage:
  run-matrix.py [--wp <version>] [--wc <version>] [options] [-- <phpunit options>]
  run-matrix.py --clean <run> [--cache <dir>]

Versions ("latest" is turned into a number first):
  --wp <version>      WordPress release (default: latest). No beta or RC: the
                      test library has no tag for them.
  --wc <version>      WooCommerce release, beta or RC. Without it, WooCommerce is
                      not installed.

What to run:
  --root <dir>        the plugin (default: the current directory)
  --config <file>     default: phpunit.xml, else phpunit.xml.dist, in --root
  --testsuite <a,b>   only these test suites of the configuration
  --phpunit <file>    default: vendor/bin/phpunit in --root (PHPUnit 9.3 to 9.6)
  --php <command>     default: php
  --env NAME=VALUE    set for the tests; {core}, {wc} and {lib} become the
                      directories of WordPress, WooCommerce and the test library.
                      WP_CORE_DIR, WP_TESTS_DIR and WC_DIR are set already. May be
                      given more than once.
  --shards <n>        processes, 1 to 16 (default: up to 4, fewer on a small
                      machine). 1 runs the files in the order of a plain run.
  -- <options>        for phpunit: --filter, --group, --exclude-group,
                      --stop-on-*, --testdox and the like. As in a plain run, a
                      run that --stop-on-skipped or the like ended early passes.

Database (a running MySQL or MariaDB; the user must be allowed to create
databases):
  --db-host <host>    default: localhost. host, host:port or host:/socket
  --db-user <user>    default: root
  RUN_MATRIX_DB_PASS  the password, in the environment (default: empty)

Other:
  --dry-run           print the versions and the shards. Needs no database and
                      downloads only small files.
  --keep              after the tests, leave the databases and the copies for a
                      closer look, and print how to run a shard again
  --clean <run>       remove what --keep, or a killed run, left behind, on the
                      database server of that run (password as above)
  --cache <dir>       default: wp-phpunit-matrix in $XDG_CACHE_HOME or ~/.cache.
                      Every version is downloaded once.

Each shard has its own copy of WordPress, WooCommerce and the test library, and
its own database. The plugin itself is not copied: the shards share its files.
After the run each process reports which WordPress and WooCommerce it loaded,
and from where. Anything else than what was asked for fails the run.

Exit status: 0 every shard passed; 1 a test failed, a shard gave no result, no
test ran, a test was not run because it depends on one in another shard, or
something else was loaded; 2 nothing was run (a refused combination,
a failed download, no database) or the run broke off; 128+n stopped by signal n.
"""
import argparse
import fcntl
import json
import os
import re
import secrets
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import traceback
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER = os.path.join(HERE, "run-matrix.php")

WP_RELEASE = re.compile(r"[0-9]+\.[0-9]+(\.[0-9]+)?")
WC_RELEASE = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+(-(beta|rc)\.[0-9]+)?")
RUN_ID = re.compile(r"[0-9a-f]{12}")

# PHPUnit options that leave alone which files run and how the result is printed.
FLAGS = set("""
    --stop-on-defect --stop-on-error --stop-on-failure --stop-on-warning
    --stop-on-risky --stop-on-skipped --stop-on-incomplete
    --fail-on-incomplete --fail-on-risky --fail-on-skipped --fail-on-warning
    --testdox --verbose -v --debug --process-isolation --globals-backup
    --static-backup --strict-global-state --disallow-test-output
    --enforce-time-limit --dont-report-useless-tests --no-interaction
""".split())
WITH_VALUE = set("""
    --filter --group --exclude-group --order-by --random-order-seed
    --default-time-limit -d
""".split())

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
RESULT = re.compile(r"OK \((\d+) tests?, (\d+) assertions?\)|Tests: (\d+), Assertions: (\d+)(, .*)?\.")
TAIL = 60


class Refused(Exception):
    """Nothing was run: exit 2."""


class Stopped(Exception):
    """A signal arrived: raised where the script waits, never in the handler."""


stop_signal = None
# Every process that this script starts inherits the lock of the run, so --clean
# refuses a run whose tests go on after a kill -9 of this script.
inherited = []


def on_signal(number, _frame):
    global stop_signal
    if stop_signal is None:
        stop_signal = number


def check_stop():
    if stop_signal is not None:
        raise Stopped()


def say(text=""):
    # A closed stdout must not keep the databases from being dropped.
    try:
        print(text, flush=True)
    except OSError:
        pass


def warn(text):
    try:
        print("run-matrix.py: " + text, file=sys.stderr, flush=True)
    except OSError:
        pass


def kill_group(process):
    """Stop a process started by start() and everything below it."""
    for which in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, which)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass


def start(command, **options):
    """Start a command in a session of its own. Ctrl-C reaches only this script,
    and the command can be stopped together with its children."""
    return subprocess.Popen(command, stdin=subprocess.DEVNULL, start_new_session=True, pass_fds=inherited, **options)


def run(command, **options):
    """Run a command to its end, or stop it when a signal arrives.
    Returns (exit status, stdout, stderr)."""
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        try:
            process = start(command, stdout=out, stderr=err, **options)
        except OSError as error:
            raise Refused("could not run %s: %s" % (command[0], error.strerror))
        try:
            while process.poll() is None:
                check_stop()
                time.sleep(0.02)
        except BaseException:
            kill_group(process)
            raise
        out.seek(0)
        err.seek(0)
        return (process.returncode, out.read().decode("utf-8", "replace"),
                err.read().decode("utf-8", "replace").strip())


def number(version):
    """7.2 and 7.2.0 are the same number."""
    parts = [int(part) for part in re.match(r"[0-9]+(\.[0-9]+)*", version).group().split(".")]
    while parts and parts[-1] == 0:
        parts.pop()
    return parts


def read_text(path):
    with open(path, encoding="utf-8", errors="replace") as file:
        return file.read()


def header(text, name):
    """A field of a plugin header, or None."""
    match = re.search(r"^[ \t/*#@]*%s:[ \t]*([^\r\n]*?)[ \t]*$" % re.escape(name), text, re.M | re.I)
    return match.group(1) if match and match.group(1) else None


def php_variable(text, name):
    match = re.search(r"^\$%s\s*=\s*'([^']*)'\s*;" % name, text, re.M)
    return match.group(1) if match else None


# --- downloads -----------------------------------------------------------------

def fetch(url, path):
    """Download to path. False when the server has no such file."""
    code, out, err = run(["curl", "-sS", "-L", "-g", "--connect-timeout", "20", "--max-time", "900",
                          "--retry", "2", "-o", path, "-w", "%{http_code}", url])
    if code != 0:
        raise Refused("could not download %s: %s" % (url, err or "curl exit %d" % code))
    if out == "404":
        return False
    if out != "200":
        raise Refused("could not download %s: HTTP %s" % (url, out))
    return True


def fetch_text(url, work):
    path = os.path.join(work, "small")
    return read_text(path) if fetch(url, path) else None


def latest(url, pick, pattern, what, work):
    text = fetch_text(url, work)
    try:
        version = pick(json.loads(text or ""))
    except (ValueError, KeyError, IndexError, TypeError):
        version = None
    if not isinstance(version, str) or not pattern.fullmatch(version):
        raise Refused("could not read the latest version of %s from %s" % (what, url))
    return version


class Cache:
    """One directory per version. A download is made beside them and renamed when
    it is complete, so a directory with the final name is never half done."""

    def __init__(self, path):
        self.path = path
        os.makedirs(path, exist_ok=True)

    def place(self, source, name):
        target = os.path.join(self.path, name)
        try:
            os.rename(source, target)
        except OSError:
            # Another run may have been faster.
            if not os.path.isdir(target):
                raise
        return target

    def unzip(self, path, work, top):
        try:
            with zipfile.ZipFile(path) as archive:
                for member in archive.infolist():
                    check_stop()
                    archive.extract(member, work)
        except (zipfile.BadZipFile, EOFError) as error:
            raise Refused("the downloaded archive is damaged: %s" % error)
        found = os.path.join(work, top)
        if not os.path.isdir(found):
            raise Refused("the downloaded archive has no directory %s" % top)
        return found

    def installed(self, name, version_of, version):
        """The cached directory, or None. Its files must say the version in its name."""
        path = os.path.join(self.path, name)
        if not os.path.isdir(path):
            return None
        self.verify(path, version_of, version)
        return path

    @staticmethod
    def verify(path, version_of, version):
        found = version_of(path)
        if found is None or found.lower() != version.lower():
            raise Refused("%s says it is version %s, not %s. Delete it and run this again"
                          % (path, found or "(unknown)", version))


def wp_version_file(path):
    return os.path.join(path, "wp-includes", "version.php")


def wp_version_of(path):
    file = wp_version_file(path)
    return php_variable(read_text(file), "wp_version") if os.path.isfile(file) else None


def wc_version_of(path):
    file = os.path.join(path, "woocommerce.php")
    return header(read_text(file), "Version") if os.path.isfile(file) else None


class Versions:
    """Which versions to run on, and whether they go together."""

    def __init__(self, args, cache, work, php_version):
        self.cache = cache
        self.work = work
        self.wp_note = self.wc_note = ""
        self.wp = args.wp
        self.wc = args.wc

        if self.wp == "latest":
            self.wp_note = " (latest)"
            self.wp = latest("https://api.wordpress.org/core/version-check/1.7/",
                             lambda data: data["offers"][0]["current"], WP_RELEASE, "WordPress", work)
        if not WP_RELEASE.fullmatch(self.wp):
            raise Refused("--wp must be latest or a release such as 7.1 or 7.1.2, got %s" % self.wp)
        # 7.2.0 is released as 7.2.
        self.wp = re.sub(r"^([0-9]+\.[0-9]+)\.0$", r"\1", self.wp)

        if self.wc == "latest":
            self.wc_note = " (latest)"
            self.wc = latest("https://api.wordpress.org/plugins/info/1.2/?action=plugin_information"
                             "&request[slug]=woocommerce&request[fields][sections]=0",
                             lambda data: data["version"], WC_RELEASE, "WooCommerce", work)
        if self.wc is not None and not WC_RELEASE.fullmatch(self.wc):
            raise Refused("--wc must be latest or a version such as 11.4.1 or 11.5.0-beta.1, got %s" % self.wc)

        self.wp_cached = cache.installed("wordpress-" + self.wp, wp_version_of, self.wp)
        self.wc_cached = self.wc and cache.installed("woocommerce-" + self.wc, wc_version_of, self.wc)
        self.check_together(php_version)

    def check_together(self, php_version):
        # A few small files say all this, before the archives are downloaded.
        if self.wp_cached:
            text = read_text(wp_version_file(self.wp_cached))
        else:
            text = fetch_text("https://develop.svn.wordpress.org/tags/%s/src/wp-includes/version.php" % self.wp,
                              self.work)
            if text is None:
                raise Refused("there is no WordPress %s" % self.wp)
        self.need("WordPress " + self.wp, "PHP", php_variable(text, "required_php_version"), php_version)

        if self.wc is None:
            return
        if self.wc_cached:
            text = read_text(os.path.join(self.wc_cached, "woocommerce.php"))
        else:
            text = fetch_text("https://plugins.svn.wordpress.org/woocommerce/tags/%s/woocommerce.php" % self.wc,
                              self.work)
            if text is None:
                raise Refused("there is no WooCommerce %s" % self.wc)
        self.need("WooCommerce " + self.wc, "WordPress", header(text, "Requires at least"), self.wp)
        self.need("WooCommerce " + self.wc, "PHP", header(text, "Requires PHP"), php_version)

    @staticmethod
    def need(what, other, minimum, version):
        if minimum is None or not re.match(r"[0-9]", minimum):
            raise Refused("could not read which %s %s requires" % (other, what))
        if number(version) < number(minimum):
            raise Refused("%s requires %s %s or later, and this is %s" % (what, other, minimum, version))

    def download(self):
        """Fill the cache. Returns the directories of WordPress, WooCommerce and the test library."""
        wordpress = self.wp_cached or self.download_zip(
            "WordPress", self.wp, "https://wordpress.org/wordpress-%s.zip" % self.wp, "wordpress", wp_version_of)
        woocommerce = None
        if self.wc is not None:
            woocommerce = self.wc_cached or self.download_zip(
                "WooCommerce", self.wc, "https://downloads.wordpress.org/plugin/woocommerce.%s.zip" % self.wc,
                "woocommerce", wc_version_of)
        return wordpress, woocommerce, self.library()

    def download_zip(self, label, version, url, top, version_of):
        say("Downloading %s %s..." % (label, version))
        work = tempfile.mkdtemp(dir=self.work)
        archive = os.path.join(work, "archive.zip")
        if not fetch(url, archive):
            raise Refused("%s does not exist" % url)
        found = self.cache.unzip(archive, work, top)
        Cache.verify(found, version_of, version)
        return self.cache.place(found, "%s-%s" % (top, version))

    def library(self):
        """The test library of the same release as WordPress itself."""
        name = "wordpress-tests-lib-" + self.wp
        path = os.path.join(self.cache.path, name)
        if os.path.isdir(path):
            self.check_library(path)
            return path
        say("Downloading the test library of WordPress %s..." % self.wp)
        work = tempfile.mkdtemp(dir=self.work)
        for part in ("includes", "data"):
            url = "https://develop.svn.wordpress.org/tags/%s/tests/phpunit/%s/" % (self.wp, part)
            code, _out, err = run(["svn", "export", "--quiet", "--non-interactive", "--ignore-externals",
                                   url, os.path.join(work, part)])
            if code != 0:
                raise Refused("could not export %s: %s" % (url, err or "svn exit %d" % code))
        self.check_library(work)
        return self.cache.place(work, name)

    @staticmethod
    def check_library(path):
        for file in ("includes/bootstrap.php", "includes/functions.php", "includes/install.php"):
            if not os.path.isfile(os.path.join(path, file)):
                raise Refused("the test library %s has no %s. Delete it and run this again" % (path, file))


# --- one run -------------------------------------------------------------------

def php_string(text):
    return "'" + text.replace("\\", "\\\\").replace("'", "\\'") + "'"


def tests_config(core, database, args, php):
    """wp-tests-config.php, with the constants of wp-tests-config-sample.php."""
    constants = [
        ("ABSPATH", core + "/"),
        ("WP_DEFAULT_THEME", "default"),
        ("WP_DEBUG", True),
        ("DB_NAME", database),
        ("DB_USER", args.db_user),
        ("DB_PASSWORD", os.environ.get("RUN_MATRIX_DB_PASS", "")),
        ("DB_HOST", args.db_host),
        ("DB_CHARSET", "utf8mb4"),
        ("DB_COLLATE", ""),
    ]
    constants += [(name, "put your unique phrase here") for name in (
        "AUTH_KEY", "SECURE_AUTH_KEY", "LOGGED_IN_KEY", "NONCE_KEY",
        "AUTH_SALT", "SECURE_AUTH_SALT", "LOGGED_IN_SALT", "NONCE_SALT")]
    constants += [
        ("WP_TESTS_DOMAIN", "example.org"),
        ("WP_TESTS_EMAIL", "admin@example.org"),
        ("WP_TESTS_TITLE", "Test Blog"),
        # The library puts this into a shell command as it is.
        ("WP_PHP_BINARY", shlex.quote(php)),
        ("WPLANG", ""),
    ]
    lines = ["define( '%s', %s );" % (name, "true" if value is True else php_string(value))
             for name, value in constants]
    # A plugin's bootstrap may define these itself. The library reads this file right
    # before it connects, in every process, also in the one of an isolated test.
    checks = ["if ( defined( '%s' ) && %s !== %s ) {\n\techo '%s is defined already: the tests would use another "
              "database or WordPress.' . PHP_EOL;\n\texit( 1 );\n}" % (name, name, php_string(value), name)
              for name, value in constants
              if name in ("ABSPATH", "DB_NAME", "DB_USER", "DB_PASSWORD", "DB_HOST")]
    return "<?php\n" + "\n".join(checks + lines) + "\n$table_prefix = 'wptests_';\n"


def copy_tree(source, target):
    """A clone that shares its blocks with the original where the file system can
    (APFS, Btrfs, XFS), a plain copy elsewhere."""
    clone = ["cp", "-cR"] if sys.platform == "darwin" else ["cp", "-R", "--reflink=auto"]
    for command in (clone, ["cp", "-R"]):
        code, _out, err = run(command + [source, target])
        if code == 0:
            return
        shutil.rmtree(target, ignore_errors=True)
    raise Refused("could not copy %s: %s" % (source, err))


class Database:
    """The databases of one run. Their names and their server are written to files
    before they are created, so that --clean finds them even after kill -9."""

    def __init__(self, directory, php, host=None, user=None):
        """Without host: the server that the run itself wrote down."""
        self.list = os.path.join(directory, "databases")
        self.server = os.path.join(directory, "server.json")
        self.php = php
        if host is None:
            host, user = self.recorded(os.path.basename(directory))
        self.host, self.user = host, user
        self.env = dict(os.environ, RUN_MATRIX_DB_HOST=host, RUN_MATRIX_DB_USER=user,
                        RUN_MATRIX_DB_PASS=os.environ.get("RUN_MATRIX_DB_PASS", ""))

    def recorded(self, run_id):
        names = self.names()
        for name in names:
            if not re.fullmatch("wpmatrix_%s_[0-9]+" % run_id, name):
                raise Refused("%s names %s, which is not a database of this run" % (self.list, name))
        try:
            data = json.loads(read_text(self.server))
            return str(data["host"]), str(data["user"])
        except (OSError, ValueError, KeyError, TypeError):
            if names:
                raise Refused("%s does not say on which server the databases %s are"
                              % (self.server, " ".join(names)))
            return "", ""

    def call(self, *arguments):
        # Not stopped by a signal: whether the database exists must be known.
        try:
            done = subprocess.run([self.php, HELPER] + list(arguments), env=self.env, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True,
                                  pass_fds=inherited, timeout=120)
        except subprocess.TimeoutExpired:
            return 1, "MySQL gave no answer for 120 seconds"
        return done.returncode, done.stderr.decode("utf-8", "replace").strip()

    def check(self):
        code, err = self.call("db-check")
        if code != 0:
            raise Refused(err or "could not use the database (exit %d)" % code)

    def names(self):
        return read_text(self.list).split() if os.path.isfile(self.list) else []

    def write(self, names):
        with open(self.list, "w", encoding="utf-8") as file:
            file.write("".join(name + "\n" for name in names))

    def create(self, name):
        before = self.names()
        if not before:
            with open(self.server, "w", encoding="utf-8") as file:
                json.dump({"host": self.host, "user": self.user}, file)
        self.write(before + [name])
        code, err = self.call("db-create", name)
        if code == 3:
            # It belongs to somebody else: it must not be dropped.
            self.write(before)
        if code != 0:
            raise Refused(err or "could not create the database %s (exit %d)" % (name, code))

    def drop(self):
        """True when none is left."""
        names = self.names()
        if not names:
            return True
        code, err = self.call("db-drop", *names)
        if code != 0:
            warn("the databases %s may be left: %s" % (" ".join(names), err))
            return False
        self.write([])
        return True


class Shard:
    def __init__(self, number, directory):
        self.number = number
        self.core = os.path.join(directory, "core%d" % number)
        self.lib = os.path.join(directory, "lib%d" % number)
        self.tmp = os.path.join(directory, "tmp%d" % number)
        self.config = os.path.join(directory, "shard-%d.xml" % number)
        self.log = os.path.join(directory, "shard-%d.log" % number)
        self.report = os.path.join(directory, "shard-%d.json" % number)
        self.missing = os.path.join(directory, "shard-%d.missing.json" % number)
        self.woocommerce = None
        self.database = None
        self.environment = {}
        self.process = None
        self.started = None
        self.seconds = None
        self.problems = []
        self.tests = self.assertions = self.skipped = self.warnings = 0
        self.summary = ""

    def prepare(self, wordpress, woocommerce, library, database, data, args, php):
        self.database = database
        copy_tree(wordpress, self.core)
        copy_tree(library, self.lib)
        if woocommerce:
            self.woocommerce = os.path.join(self.core, "wp-content", "plugins", "woocommerce")
            copy_tree(woocommerce, self.woocommerce)
        os.mkdir(self.tmp)
        config = os.path.join(self.lib, "wp-tests-config.php")
        with open(config, "w", encoding="utf-8", errors="surrogateescape") as file:
            file.write(tests_config(self.core, database, args, php))

        self.environment = {"WP_CORE_DIR": self.core, "WP_TESTS_DIR": self.lib, "TMPDIR": self.tmp,
                            "RUN_MATRIX_CONFIG": config, "RUN_MATRIX_BOOTSTRAP": data["bootstrap"]}
        if self.woocommerce:
            self.environment["WC_DIR"] = self.woocommerce
        for item in args.env:
            name, value = item.split("=", 1)
            for key, directory in (("{core}", self.core), ("{lib}", self.lib), ("{wc}", self.woocommerce or "")):
                value = value.replace(key, directory)
            self.environment[name] = value

    def command(self, php, phpunit, options):
        return [php, phpunit, "-c", self.config] + options

    def start(self, php, phpunit, options, root):
        with open(self.log, "wb") as log:
            self.process = start(self.command(php, phpunit, options), cwd=root, stdout=log,
                                 stderr=subprocess.STDOUT,
                                 env=dict(os.environ, RUN_MATRIX_REPORT=self.report, **self.environment))
        self.started = time.monotonic()

    def finish(self, versions, alone):
        self.seconds = time.monotonic() - self.started
        # What a test left running in the background would use a dropped database.
        kill_group(self.process)
        self.judge_result(self.process.returncode)
        self.judge_loaded(versions)
        if not alone:
            self.judge_dependencies()

    def judge_result(self, code):
        """Both the exit status and the result line: a test that calls exit( 0 )
        ends PHPUnit with status 0 and no result."""
        if code != 0:
            self.problems.append("killed by signal %d" % -code if code < 0 else "exit %d" % code)
        lines = [ANSI.sub("", line).strip() for line in read_text(self.log).splitlines()]
        results = [match for match in map(RESULT.fullmatch, lines) if match]
        if results:
            match = results[-1]
            self.tests = int(match.group(1) or match.group(3))
            self.assertions = int(match.group(2) or match.group(4))
            self.skipped, self.warnings = (
                int(found.group(1)) if found else 0
                for found in (re.search(r", %s: (\d+)" % what, match.group(5) or "")
                              for what in ("Skipped", "Warnings")))
            self.summary = match.group(0)
        elif "No tests executed!" in lines:
            self.summary = "No tests executed!"
        else:
            self.problems.append("no result line")

    def judge_loaded(self, versions):
        try:
            loaded = json.loads(read_text(self.report))
        except (OSError, ValueError):
            self.problems.append("could not confirm which WordPress was loaded")
            return
        real = os.path.realpath
        for label, got, where, want, place in (
                ("WordPress", loaded["wp_version"], loaded["core"], versions.wp, self.core),
                ("WooCommerce", loaded["wc_version"], loaded["woocommerce"], versions.wc, self.woocommerce)):
            if got == want and where == (place and real(place)):
                continue
            self.problems.append("loaded %s, not %s" % (
                "%s %s from %s" % (label, got, where) if got else "no " + label,
                "%s from %s" % (want, place) if want else "none (--wc was not given)"))
        if loaded["wp_version"] and loaded["library"] != real(self.lib):
            self.problems.append("loaded the test library from %s, not from %s" % (loaded["library"], self.lib))
        if loaded["wp_version"] and loaded["db_name"] != self.database:
            self.problems.append("used the database %s, not %s" % (loaded["db_name"], self.database))

    def judge_dependencies(self):
        """PHPUnit leaves out a test whose dependency did not run, and ends with 0.
        run-matrix-extension.php writes down which dependencies are not in this shard."""
        try:
            missing = json.loads(read_text(self.missing))
        except (OSError, ValueError):
            # A process that was killed has its own problem.
            if not self.problems:
                self.problems.append("could not see whether PHPUnit left out a test")
            return
        if missing:
            self.problems.append("a test was not run because it depends on %s, which is not in this shard: "
                                 "use --shards 1" % ", ".join(missing))

    def tail(self):
        lines = read_text(self.log).splitlines()
        return "\n".join(lines[-TAIL:])


class Run:
    def __init__(self, cache, args, php):
        self.id = secrets.token_hex(6)
        runs = os.path.join(cache.path, "runs")
        os.makedirs(runs, exist_ok=True)
        # Holds the database password, so nobody else may read it.
        self.directory = os.path.join(runs, self.id)
        os.mkdir(self.directory, 0o700)
        self.lock = lock_run(self.directory)
        inherited.append(self.lock)
        # For downloads. In the same file system as the cache, so a rename places them.
        self.work = os.path.join(self.directory, "work")
        os.mkdir(self.work)
        self.database = Database(self.directory, php, args.db_host, args.db_user)
        self.shards = []
        self.finished = False

    def stop(self):
        for shard in self.shards:
            if shard.process and shard.process.returncode is None:
                kill_group(shard.process)

    def remove(self, logs):
        """Drop the databases and delete the copies. The logs in the list stay."""
        if not self.database.drop():
            logs = logs + [self.database.list, self.database.server]
        remove_directory(self.directory, logs)
        os.close(self.lock)

    def end(self, args, php):
        self.stop()
        shutil.rmtree(self.work, ignore_errors=True)
        if args.keep and self.finished:
            explain_keep(self, args, php)
            os.close(self.lock)
            return
        failed = [shard for shard in self.shards if shard.problems] if self.finished else []
        self.remove([shard.log for shard in failed])
        if failed:
            say("Full logs: " + " ".join(shlex.quote(shard.log) for shard in failed))


def lock_run(directory):
    """Held while the run lasts, so that --clean does not take it for a left one."""
    path = os.path.join(directory, "lock")
    try:
        lock = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    except OSError as error:
        raise Refused("could not open %s: %s" % (path, error.strerror))
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        os.close(lock)
        raise Refused("the run %s is still going on, or something that it started is. To see what: lsof %s"
                      % (os.path.basename(directory), shlex.quote(path)))
    return lock


def remove_directory(directory, keep):
    for entry in os.listdir(directory):
        path = os.path.join(directory, entry)
        if path in keep:
            continue
        if os.path.isdir(path) and not os.path.islink(path):
            shutil.rmtree(path, ignore_errors=True)
        elif keep:
            os.unlink(path)
    if not keep:
        shutil.rmtree(directory, ignore_errors=True)
    if os.path.isdir(directory) and set(os.listdir(directory)) - {os.path.basename(path) for path in keep}:
        warn("could not delete everything in %s" % directory)


def split(args, php, autoload, work, directory=""):
    result = os.path.join(work, "split.json")
    code, out, err = run([php, HELPER, "split", autoload, args.config, str(args.shards), args.testsuite or "",
                          result, directory], cwd=args.root)
    if code != 0 or not os.path.isfile(result):
        raise Refused("could not divide the tests: %s" % (err or out.strip() or "exit %d" % code))
    data = json.loads(read_text(result))
    planned = [file for shard in data["planned"] for file in shard]
    if len(planned) != len(set(planned)) or set(planned) != set(data["files"]):
        raise Refused("the shards hold %d test files, and there are %d" % (len(planned), len(data["files"])))
    return data


def default_shards():
    try:
        memory = os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES") // 1024 ** 3
    except (OSError, ValueError):
        memory = 4
    return max(1, min(4, (os.cpu_count() or 2) // 2, memory // 2))


def check_phpunit_options(options):
    """Every option must be known: a file name, -c or --testsuite would give each
    shard the same tests, and a report would be written by all of them."""
    rest = list(options)
    while rest:
        option = rest.pop(0)
        name = option.split("=", 1)[0]
        if option in FLAGS:
            continue
        if name in WITH_VALUE and (name != option):
            continue
        if option in WITH_VALUE:
            if not rest:
                raise Refused("%s needs a value" % option)
            rest.pop(0)
            continue
        hint = {"--testsuite": ". Give it before --", "-c": ". Use --config before --",
                "--configuration": ". Use --config before --"}.get(name, "")
        raise Refused("%s cannot be passed to phpunit here%s" % (option, hint))


def parse(argv):
    options = []
    if "--" in argv:
        at = argv.index("--")
        argv, options = argv[:at], argv[at + 1:]
    parser = argparse.ArgumentParser(usage="run-matrix.py [--wp <version>] [--wc <version>] [options] "
                                           "[-- <phpunit options>]", add_help=False, allow_abbrev=False)
    parser.add_argument("--wp", default="latest")
    parser.add_argument("--wc")
    parser.add_argument("--root", default=".")
    parser.add_argument("--config")
    parser.add_argument("--testsuite")
    parser.add_argument("--phpunit")
    parser.add_argument("--php", default="php")
    parser.add_argument("--env", action="append", default=[])
    parser.add_argument("--shards", type=int)
    parser.add_argument("--db-host")
    parser.add_argument("--db-user")
    parser.add_argument("--cache")
    parser.add_argument("--clean")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--keep", action="store_true")
    parser.add_argument("-h", "--help", action="store_true")
    args = parser.parse_args(argv)
    if args.help:
        print(__doc__.strip())
        sys.exit(0)

    check_phpunit_options(options)
    args.options = options
    if args.shards is None:
        args.shards = default_shards()
    if not 1 <= args.shards <= 16:
        raise Refused("--shards must be 1 to 16, got %d" % args.shards)
    for item in args.env:
        if not re.match(r"[A-Za-z_][A-Za-z0-9_]*=", item):
            raise Refused("--env needs NAME=VALUE, got %s" % item)
        if item.startswith("RUN_MATRIX_"):
            raise Refused("--env cannot set %s: run-matrix.py uses it itself" % item.split("=", 1)[0])
        if "{wc}" in item and args.wc is None:
            raise Refused("--env %s uses {wc}, but --wc was not given" % item)
    if args.clean is not None and (args.db_host is not None or args.db_user is not None):
        raise Refused("--clean uses the server and the user of the run itself. Leave out --db-host and --db-user")
    args.db_host = "localhost" if args.db_host is None else args.db_host
    args.db_user = "root" if args.db_user is None else args.db_user
    args.cache = os.path.abspath(args.cache or os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"), "wp-phpunit-matrix"))
    return args


def find_plugin(args):
    args.root = os.path.abspath(args.root)
    if args.config:
        args.config = os.path.abspath(args.config)
    else:
        for name in ("phpunit.xml", "phpunit.xml.dist"):
            args.config = os.path.join(args.root, name)
            if os.path.isfile(args.config):
                break
    if not os.path.isfile(args.config):
        raise Refused("there is no PHPUnit configuration at %s" % args.config)
    args.phpunit = os.path.abspath(args.phpunit or os.path.join(args.root, "vendor", "bin", "phpunit"))
    autoload = os.path.join(os.path.dirname(os.path.dirname(args.phpunit)), "autoload.php")
    for file in (args.phpunit, autoload):
        if not os.path.isfile(file):
            raise Refused("%s is missing. Install PHPUnit with Composer, or give --phpunit <vendor>/bin/phpunit" % file)
    return autoload


def find_php(args):
    php = shutil.which(args.php)
    if not php:
        raise Refused("%s was not found" % args.php)
    php = os.path.abspath(php)
    code, out, err = run([php, "-r", "echo PHP_VERSION;"])
    if code != 0 or not re.match(r"[0-9]+\.[0-9]+", out):
        raise Refused("could not read the version of %s: %s" % (php, err or out))
    return php, out


def clean(args):
    if not RUN_ID.fullmatch(args.clean):
        raise Refused("--clean needs the 12 characters of a run, got %s" % args.clean)
    directory = os.path.join(args.cache, "runs", args.clean)
    if os.path.islink(directory) or not os.path.isdir(directory):
        raise Refused("there is no run %s in %s" % (args.clean, os.path.dirname(directory)))
    php, _version = find_php(args)
    lock = lock_run(directory)
    database = Database(directory, php)
    names = database.names()
    if not database.drop():
        raise Refused("the run %s was left as it is" % args.clean)
    remove_directory(directory, [])
    os.close(lock)
    say("Removed the run %s (databases: %s)." % (args.clean, " ".join(names) or "none"))
    return 0


def main(argv):
    args = parse(argv)
    if args.clean is not None:
        return clean(args)
    autoload = find_plugin(args)
    php, php_version = find_php(args)
    cache = Cache(args.cache)
    this = Run(cache, args, php)
    try:
        versions = Versions(args, cache, this.work, php_version)
        say("WordPress %s%s, %s, PHP %s" % (
            versions.wp, versions.wp_note,
            "WooCommerce %s%s" % (versions.wc, versions.wc_note) if versions.wc else "no WooCommerce", php_version))
        if args.dry_run:
            return show_shards(split(args, php, autoload, this.work), args)
        return run_tests(this, args, php, autoload, versions)
    finally:
        this.end(args, php)


def show_shards(data, args):
    say("%d test files in %d shards (the number is the test methods found in the text):"
        % (len(data["files"]), len(data["planned"])))
    for i, files in enumerate(data["planned"]):
        say("shard %d: %d files, %d" % (i + 1, len(files), data["weights"][i]))
        for file in files:
            say("  " + os.path.relpath(file, os.path.realpath(args.root)))
    return 0


def run_tests(this, args, php, autoload, versions):
    this.database.check()
    data = split(args, php, autoload, this.work, this.directory)
    for note in data["notes"]:
        say("NOTE: " + note)
    wordpress, woocommerce, library = versions.download()
    sizes = [len(files) for files in data["planned"]]
    say("%d test files in %d shards (%s). Preparing run %s..."
        % (len(data["files"]), len(sizes), " + ".join(map(str, sizes)), this.id))
    for i in range(len(sizes)):
        shard = Shard(i + 1, this.directory)
        name = "wpmatrix_%s_%d" % (this.id, i + 1)
        shard.prepare(wordpress, woocommerce, library, name, data, args, php)
        check_stop()
        this.database.create(name)
        this.shards.append(shard)
    begun = time.monotonic()
    for shard in this.shards:
        check_stop()
        shard.start(php, args.phpunit, args.options, args.root)
    wait_for(this.shards, versions)
    this.finished = True
    return conclude(this, versions, time.monotonic() - begun)


def wait_for(shards, versions):
    waiting = list(shards)
    while waiting:
        check_stop()
        for shard in list(waiting):
            if shard.process.poll() is not None:
                waiting.remove(shard)
                shard.finish(versions, len(shards) == 1)
                say("shard %d: %s  %s  (%ds)" % (shard.number, "FAILED" if shard.problems else "ok",
                                                 shard.summary or "-", shard.seconds))
        time.sleep(0.05)


def conclude(this, versions, seconds):
    failed = [shard for shard in this.shards if shard.problems]
    for shard in failed:
        say("\n=== shard %d: %s ===" % (shard.number, "; ".join(shard.problems)))
        say(shard.tail())
    tests = sum(shard.tests for shard in this.shards)
    warnings = sum(shard.warnings for shard in this.shards)
    say("\nTotal: %d tests, %d assertions, %d skipped%s in %d shards, %ds"
        % (tests, sum(shard.assertions for shard in this.shards), sum(shard.skipped for shard in this.shards),
           ", %d warnings" % warnings if warnings else "", len(this.shards), seconds))
    if failed:
        say("FAILED: %d of %d shards (%s)" % (len(failed), len(this.shards),
                                              ", ".join(str(shard.number) for shard in failed)))
        return 1
    if tests == 0:
        say("FAILED: no test ran")
        return 1
    say("PASSED. Every shard loaded WordPress %s and %s." % (
        versions.wp, "WooCommerce %s" % versions.wc if versions.wc else "no WooCommerce"))
    return 0


def explain_keep(this, args, php):
    say("\nKept: %s" % this.directory)
    for shard in this.shards:
        words = ["%s=%s" % (name, shlex.quote(value)) for name, value in shard.environment.items()]
        command = " ".join(map(shlex.quote, shard.command(php, args.phpunit, args.options)))
        say("Shard %d again:\n  cd %s && env %s %s" % (shard.number, shlex.quote(args.root), " ".join(words), command))
    say("Remove it (with the password in RUN_MATRIX_DB_PASS):\n  python3 %s --clean %s --cache %s" % (
        shlex.quote(os.path.join(HERE, "run-matrix.py")), this.id, shlex.quote(args.cache)))


def open_standard_streams():
    """A closed stdin, stdout or stderr would give its number to the next file that
    is opened, and Python has no object for it. And a character that the encoding
    of the output does not have must not end the run."""
    while True:
        number = os.open(os.devnull, os.O_RDWR)
        if number > 2:
            os.close(number)
            break
    for name in ("stdout", "stderr"):
        if getattr(sys, name) is None:
            setattr(sys, name, open(os.devnull, "w", encoding="utf-8"))
        else:
            getattr(sys, name).reconfigure(errors="backslashreplace")


if __name__ == "__main__":
    open_standard_streams()
    handled = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT)
    for which in handled:
        # nohup ignores SIGHUP on purpose.
        if signal.getsignal(which) != signal.SIG_IGN:
            signal.signal(which, on_signal)
    try:
        status = main(sys.argv[1:])
    except Refused as error:
        warn(str(error))
        status = 2
    except Stopped:
        warn("stopped by %s" % signal.Signals(stop_signal).name)
        status = 128 + stop_signal
    except OSError as error:
        warn(str(error))
        status = 2
    except Exception:
        # Python would end with 1, which means that a test failed.
        traceback.print_exc()
        status = 2
    # Everything is done. Python takes its handlers away before it ends, and a
    # second Ctrl-C would replace the status then.
    for which in handled:
        signal.signal(which, signal.SIG_IGN)
    try:
        sys.stdout.flush()
    except OSError:
        # Do not let the interpreter try again at exit and change the status.
        os.dup2(os.open(os.devnull, os.O_WRONLY), 1)
    sys.exit(status)
