#!/usr/bin/env python3
"""mutate-batch.py — run mutate-check.sh over a list of mutations.

Usage:
  mutate-batch.py <mutations.json> [--dry-run] [--verbose]

Each entry of the list is one run of mutate-check.sh (next to this script),
which breaks the guard, runs the tests, restores the file and gives the
verdict. This script adds what a hand-written loop over it keeps getting
wrong:
  - OLD and NEW may span lines: they go to mutate-check.sh as files
    (--replace-file), never through shell quoting.
  - OLD must occur exactly once in the file, overlapping places counted ("aa"
    is twice in "aaa"). mutate-check.sh replaces the first occurrence; an OLD
    found twice would break some other place than the guard. Such an entry,
    and one whose OLD is gone (a stale entry), is an ERROR, and the remaining
    entries still run. OLD is counted the way mutate-check.sh looks for it
    (\\r\\n and a lone \\r read as \\n, on both sides), so an OLD written with
    \\n is found in a CRLF file.
  - After every entry the file is compared with its bytes before the entry.
    When it differs (mutate-check.sh was killed hard, ...), it is written back
    from that copy, the entry is an ERROR whatever its tests said, and the
    batch stops, after the counts of the entries so far, this one too (the
    signal that killed mutate-check.sh, if one did, is named). When it cannot
    be written back, those bytes are saved to a directory of their own
    (outside the batch's temporary directory, which goes when it ends) and
    named. When mutate-check.sh left its own
    pre-run copy behind (its restore failed: the RESTORE FAILED line; it was
    killed hard: the line naming the pre-run copy), that line
    is printed too: the way back if this write fails; otherwise, when the copy
    holds what was written back, a temporary directory to delete, named (when
    it holds other bytes, the file changed as the entry started: the two are
    to be compared; when it cannot be read, it is to be checked). When the
    file is as before but mutate-check.sh ended without a verdict and left its
    copy (killed hard after its restore), the line and what to do with the
    copy are printed too, and the batch goes on. Before it calls that copy not
    needed, it checks what the bytes do not show: the file's mode against its
    mode before the entry, and for a clean entry what git still reports; if
    either changed, it says so instead. An entry this script itself fails on
    is an ERROR, and the comparison still runs.
  - Ctrl-C reaches mutate-check.sh from the terminal, and its trap restores the
    file: this script only waits for it, then stops (subprocess.run would kill
    it on KeyboardInterrupt and leave the file mutated). So does SIGHUP (a
    closed terminal). A Ctrl-C, SIGTERM or SIGHUP that reaches this script
    alone lets the running entry finish: its verdict is kept, then the batch
    stops. Still running 2 seconds after the signal, the entry is named on
    stderr, with a command line that stops it sooner (mutate-check.sh and
    every process under it; with SIGTERM, or the first of SIGHUP and SIGINT
    that was not ignored when the batch started). A signal ignored when the
    batch starts stays ignored: SIGHUP under nohup, SIGINT for a job a script
    starts with "&".

The JSON file:

  {
    "file": "includes/class-foo.php",           the default target
    "test_cmd": "composer test -- --filter Foo",  the default test command
    "failure_line": "^  FAIL - ",                 optional: --failure-line
    "allow_dirty": false,                          optional: --allow-dirty
    "mutations": [
      {"name": "R1-1 the capability check", "replace": ["current_user_can", "__return_true"],
       "expect": "test_hides_invisible_items"},
      {"name": "R1-2 the filter", "delete_matching": "add_filter\\\\( 'foo'"},
      {"replace": ["if ( $a ) {\\n\\treturn;\\n}\\n", ""], "file": "other.php",
       "expect": "test_returns_early", "only": true}
    ]
  }

An entry has exactly one of "replace" ([OLD, NEW], literal) or
"delete_matching" (a Python regex: every matching line is deleted), and may
set "name" (one line, used by no other entry), "file", "test_cmd", "expect",
"only" (needs "expect": only the named tests may fail), "allow_errors",
"failure_line" and "allow_dirty" for itself. The top level takes only "file",
"test_cmd", "failure_line" and "allow_dirty", as defaults for every entry (an
entry's own value wins; a default of the wrong type is refused even when every
entry overrides it); any other key there is refused. Without "test_cmd",
mutate-check.sh takes $MUTATE_CHECK_TEST_CMD. Paths are relative to the current
directory, where mutate-check.sh also runs (it has to be inside the git work
tree).

One line per entry as it finishes:
  CAUGHT       the tests noticed
  NOT CAUGHT   they did not (with mutate-check.sh's verdict: NOT CAUGHT,
               NOT CAUGHT BY THE NAMED TEST, NOT CAUGHT CLEANLY or BROKEN)
  ERROR        nothing was concluded (with the reason)
  STOPPED      a signal interrupted it (the file is as before; when only
               git still sees a change, with mutate-check.sh's RESTORE FAILED
               line saying the bytes are back)
then the counts (of every entry that started, a STOPPED one too) and the names
of the entries that were not caught. A guard that another one already covers
shows up there too: whether that is a gap is the reader's call. What the
terminal cannot encode (a Japanese name on an ASCII-only stream) is printed
escaped (\\u6a29).

  --dry-run   apply and restore each mutation (mutate-check.sh --dry-run): the
              entries still apply, nothing is run
  --verbose   print mutate-check.sh's whole output for every entry

Exit status: 0 every entry caught (with --dry-run: every entry applies),
1 an entry not caught, 2 an entry ERROR, a file not restored, or a wrong
mutations file — 2 wins over 1: a batch with an entry that concluded nothing
is incomplete — 129 SIGHUP, 130 Ctrl-C, 143 SIGTERM (2 when the file also had to
be written back).

MUTATE_BATCH_CHECK overrides the path of mutate-check.sh (for the tests).
"""

import json
import os
import signal
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.dont_write_bytecode = True

CHECK = os.environ.get('MUTATE_BATCH_CHECK') or str(Path(__file__).resolve().parent / 'mutate-check.sh')
PROG = 'mutate-batch.py'
ENTRY_KEYS = {'name', 'file', 'test_cmd', 'expect', 'only', 'allow_errors', 'failure_line', 'allow_dirty', 'replace', 'delete_matching'}
TOP_KEYS = {'file', 'test_cmd', 'failure_line', 'allow_dirty', 'mutations'}
# How mutate-check.sh starts the line naming its pre-run copy (both forms).
PRE_RUN = 'mutate-check.sh: the pre-run copy of '
# How it starts the RESTORE FAILED line saying the bytes are back and only git
# still sees a change: the one line a STOPPED entry adds.
BYTES_BACK = 'mutate-check.sh: RESTORE FAILED — the bytes of '
# Ctrl-C, SIGTERM and SIGHUP (a closed terminal) only set a mark.
SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


class Wrong(Exception):
    """The mutations file is not what this script reads."""


def say(text, stream=None):
    stream = stream or sys.stdout
    try:
        try:
            print(text, file=stream, flush=True)
        except UnicodeEncodeError:
            # A stream that cannot take a name or an output line (ASCII only):
            # what it cannot encode is printed escaped (\u6a29), never raised.
            encoding = getattr(stream, 'encoding', None) or 'ascii'
            print(text.encode(encoding, errors='backslashreplace').decode(encoding), file=stream, flush=True)
    except OSError:
        pass


class Signals:
    """Ctrl-C, SIGTERM and SIGHUP only set a mark: mutate-check.sh gets the
    terminal's Ctrl-C (and the SIGHUP of a closed terminal) itself and
    restores the file. A SIGHUP used to end this script at once, with 129 and
    nothing said, before the file was compared (issue #12)."""

    def __init__(self):
        self.received = None
        self.when = None
        self.announced = False
        self.saved = {}

    def handler(self, signum, frame):
        # Only the mark. Printing here could re-enter a write the main flow is
        # in the middle of (RuntimeError: reentrant call) and lose the verdict;
        # announce() and run() print from the main flow instead.
        if self.when is None:
            self.when = time.monotonic()
        self.received = signum

    def announce(self):
        """Once a signal has come, say (once) that the batch stops."""
        if self.received is not None and not self.announced:
            self.announced = True
            # Not "after it has restored its file": when mutate-check.sh could
            # not, its RESTORE FAILED line follows this one (issue #33).
            say(f'\n{PROG}: interrupted; no further entry starts.', sys.stderr)

    def __enter__(self):
        for signum in SIGNALS:
            # A signal ignored from the start stays ignored: SIGHUP under
            # nohup, SIGINT for a job a script starts with "&". A handler here
            # undid it for this script and, reset to the default by exec, for
            # mutate-check.sh and its tests: closing the terminal, or a Ctrl-C
            # meant for the script in front, stopped a batch started to outlive
            # it (issue #40: SIGHUP alone was left ignored).
            if signal.getsignal(signum) == signal.SIG_IGN:
                continue
            self.saved[signum] = signal.signal(signum, self.handler)
        return self

    def __exit__(self, *exc):
        for signum, handler in self.saved.items():
            signal.signal(signum, handler)
        return False

    def exit_code(self):
        return 128 + self.received


def load(path):
    """The entries of the mutations file, each with its settings resolved."""
    try:
        data = json.loads(Path(path).read_text(encoding='utf-8'))
    except OSError as error:
        raise Wrong(f'cannot read {path}: {error.strerror}')
    except ValueError as error:
        raise Wrong(f'{path} is not JSON: {error}')
    try:
        # JSON allows a lone surrogate ("\ud800"); it could not be written to
        # a file, an argument or the terminal later, in the middle of the batch.
        json.dumps(data, ensure_ascii=False).encode('utf-8')
    except UnicodeEncodeError:
        raise Wrong(f'{path} has a string that is not valid UTF-8 (a lone surrogate such as \\ud800)')
    if not isinstance(data, dict) or not isinstance(data.get('mutations'), list) or not data['mutations']:
        raise Wrong(f'{path} needs an object with a non-empty "mutations" list')
    unknown = set(data) - TOP_KEYS
    if unknown:
        raise Wrong(f'unknown key(s) in {path}: {", ".join(sorted(unknown))}')
    # Checked here too: a wrong default that every entry overrides is still wrong.
    for key in ('file', 'test_cmd', 'failure_line'):
        if key in data and not (isinstance(data[key], str) and data[key]):
            raise Wrong(f'top level: "{key}" is a non-empty string')
    if 'allow_dirty' in data and not isinstance(data['allow_dirty'], bool):
        raise Wrong('top level: "allow_dirty" is true or false')
    entries, names = [], {}
    for n, raw in enumerate(data['mutations'], 1):
        if not isinstance(raw, dict):
            raise Wrong(f'mutation {n} is not an object')
        unknown = set(raw) - ENTRY_KEYS
        if unknown:
            raise Wrong(f'mutation {n}: unknown key(s): {", ".join(sorted(unknown))}')
        entry = {key: data[key] for key in ('file', 'test_cmd', 'failure_line', 'allow_dirty') if key in data}
        entry.update(raw)
        kinds = [kind for kind in ('replace', 'delete_matching') if kind in entry]
        if len(kinds) != 1:
            raise Wrong(f'mutation {n}: give exactly one of "replace" and "delete_matching"')
        if 'replace' in entry:
            pair = entry['replace']
            if not (isinstance(pair, list) and len(pair) == 2 and all(isinstance(side, str) for side in pair)):
                raise Wrong(f'mutation {n}: "replace" is [OLD, NEW], two strings')
            if not pair[0]:
                raise Wrong(f'mutation {n}: OLD of "replace" is empty')
        elif not (isinstance(entry['delete_matching'], str) and entry['delete_matching']):
            raise Wrong(f'mutation {n}: "delete_matching" is a non-empty regex')
        for key in ('file', 'test_cmd', 'expect', 'failure_line', 'name'):
            if key in entry and not (isinstance(entry[key], str) and entry[key]):
                raise Wrong(f'mutation {n}: "{key}" is a non-empty string')
        for key in ('only', 'allow_errors', 'allow_dirty'):
            if key in entry and not isinstance(entry[key], bool):
                raise Wrong(f'mutation {n}: "{key}" is true or false')
        if 'file' not in entry:
            raise Wrong(f'mutation {n}: no "file" (give one at the top or in the entry)')
        if entry.get('only') and 'expect' not in entry:
            raise Wrong(f'mutation {n}: "only" needs "expect" (the tests that are allowed to fail)')
        # A name is printed as one line per entry, and is how a line, the list
        # of the entries not caught, and the advice about a copy tell entries
        # apart: a line break split its line, and two entries of one name could
        # not be told apart (issue #12).
        if 'name' in entry and entry['name'].splitlines() != [entry['name']]:
            raise Wrong(f'mutation {n}: "name" is one line (it is printed as one line per entry)')
        if 'name' not in entry:
            shown = entry['replace'][0] if 'replace' in entry else entry['delete_matching']
            shown = ' '.join(shown.split())
            entry['name'] = f'#{n} ' + (shown[:50] + '...' if len(shown) > 50 else shown)
        if entry['name'] in names:
            raise Wrong(f'mutation {n}: the name "{entry["name"]}" is also the name of mutation {names[entry["name"]]}')
        names[entry['name']] = n
        entries.append(entry)
    return entries


def command(entry, work, dry_run):
    """The mutate-check.sh command of an entry (OLD and NEW written to files)."""
    args = ['bash', CHECK, '--file', entry['file']]
    if 'replace' in entry:
        old, new = work / 'old', work / 'new'
        old.write_text(entry['replace'][0], encoding='utf-8')
        new.write_text(entry['replace'][1], encoding='utf-8')
        args += ['--replace-file', str(old), str(new)]
    else:
        args += ['--delete-matching', entry['delete_matching']]
    if dry_run:
        args.append('--dry-run')
    elif 'test_cmd' in entry:
        args += ['--test-cmd', entry['test_cmd']]
    # else mutate-check.sh takes $MUTATE_CHECK_TEST_CMD (precheck saw it set)
    for key, flag in (('expect', '--expect'), ('failure_line', '--failure-line')):
        if key in entry:
            args += [flag, entry[key]]
    for key, flag in (('only', '--only'), ('allow_errors', '--allow-errors'), ('allow_dirty', '--allow-dirty')):
        if entry.get(key):
            args.append(flag)
    return args


def as_read(text):
    """Text as mutate-check.sh compares it: it reads the bytes of the file and
    of OLD, and looks for OLD with \\r\\n, then a lone \\r, read as \\n."""
    return text.replace('\r\n', '\n').replace('\r', '\n')


def occurrences(body, old):
    """Every place OLD starts in body, overlapping ones too ("aa" is twice in
    "aaa"; str.count says once)."""
    count, start = 0, body.find(old)
    while start != -1:
        count += 1
        start = body.find(old, start + 1)
    return count


def precheck(entry, body, dry_run):
    """Why the entry cannot run, or None."""
    # mutate-check.sh takes $MUTATE_CHECK_TEST_CMD when it is given no
    # --test-cmd: refused here, an entry could not use it (issue #12).
    if not dry_run and 'test_cmd' not in entry and not os.environ.get('MUTATE_CHECK_TEST_CMD'):
        return 'no "test_cmd" (give one at the top or in the entry, or set MUTATE_CHECK_TEST_CMD)'
    if 'replace' in entry:
        # mutate-check.sh looks for OLD with the line ends of both read as \n.
        count = occurrences(as_read(body), as_read(entry['replace'][0]))
        if count == 0:
            return f'OLD is not in {entry["file"]} (a stale entry?)'
        if count > 1:
            return f'OLD occurs {count} times in {entry["file"]}: make it unique (mutate-check.sh would change the first one only)'
    return None


def verdict(code, output):
    """The state of an entry from mutate-check.sh, and the line telling why.

    Never the line naming the pre-run copy: mutate-check.sh prints it before
    anything runs, so it tells where the copy was, not why the entry ended. A
    run that said nothing after it (killed, or stopped by TERM with the file
    restored) gave that line as its reason once it was printed for every file
    (issue #35). A run killed by a signal says so."""
    lines = [line for line in output.splitlines() if line.strip() and not line.startswith(PRE_RUN)]
    if code == 0:
        return 'CAUGHT', ''
    if code == 1:
        reasons = [line for line in lines if line.startswith(('NOT CAUGHT', 'BROKEN'))]
        return 'NOT CAUGHT', reasons[0] if reasons else (lines[-1] if lines else '(no output)')
    reasons = [line for line in lines if line.startswith('mutate-check.sh: ')]
    if reasons:
        return 'ERROR', reasons[-1]
    if code < 0:
        return 'ERROR', killed_by(code)
    return 'ERROR', lines[-1] if lines else f'exit {code}'


def killed_by(code):
    """What a negative exit status of mutate-check.sh says."""
    try:
        name = f' ({signal.Signals(-code).name})'
    except ValueError:
        name = ''
    return f'mutate-check.sh was killed by signal {-code}{name}'


def left_copy(output, file):
    """The line of mutate-check.sh's output naming the pre-run copy it left
    behind, and that copy (in a pre-run/ directory of its temporary directory);
    else (None, None).

    Two lines name it, matched as mutate-check.sh writes them for this file:
    RESTORE FAILED (its restore failed and it kept the copy), and the line it
    prints before anything runs (all a hard kill leaves, issue #33), in its
    allow_dirty form or its clean-file form (issue #35). RESTORE FAILED wins
    when both are there. A line counts only when the copy it names is a file
    in a pre-run/ directory: a copy that is gone is no way back, and a path
    read wrong is no directory to delete."""
    forms = (
        (f'mutate-check.sh: RESTORE FAILED — {file} still differs from its state before the run; the copy taken before it is kept at ',
         ': copy it back by hand.'),
        (f'{PRE_RUN}{file} is ',
         ' (the only way back if this run is killed hard)'),
        (f'{PRE_RUN}{file} is ',
         ' (a way back if this run is killed hard; the file was clean, so git has it too)'),
    )
    lines = output.splitlines()
    for prefix, suffix in forms:
        for line in lines:
            if not (line.startswith(prefix) and line.endswith(suffix)):
                continue
            copy = Path(line[len(prefix):len(line) - len(suffix)])
            try:
                there = copy.parent.name == 'pre-run' and copy.is_file()
            except (OSError, ValueError):
                there = False
            if there:
                return line, copy
    return None, None


def unchanged(path, before):
    """Whether the file still holds exactly these bytes (unreadable: no)."""
    try:
        return path.read_bytes() == before
    except OSError:
        return False


def copy_holds(copy, before):
    """What mutate-check.sh's pre-run copy holds next to the file's bytes
    before the entry: 'same', 'other' or 'unreadable'. A copy that could not
    be read used to read as 'other' bytes (issue #35)."""
    try:
        return 'same' if copy.read_bytes() == before else 'other'
    except OSError:
        return 'unreadable'


def mode_of(path):
    """The permission bits of the file (unreadable: None)."""
    try:
        return stat.S_IMODE(path.stat().st_mode)
    except OSError:
        return None


def drifted(path, entry, before_mode):
    """What is not as before the entry although the bytes are, or None: the
    file's mode (for a file git does not track, nothing else has it), and for
    a clean entry, a change git still reports (the index). Calling the copy
    mutate-check.sh left "not needed" hid both (issue #37)."""
    found = []
    mode = mode_of(path)
    if None not in (before_mode, mode) and mode != before_mode:
        found.append(f'its mode changed from {before_mode:o} to {mode:o}')
    if not entry.get('allow_dirty'):
        env = dict(os.environ, GIT_LITERAL_PATHSPECS='1')
        for extra in ([], ['--cached']):
            try:
                status = subprocess.run(['git', 'diff', '--quiet', *extra, '--', entry['file']], env=env, stdin=subprocess.DEVNULL,
                                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode
            except OSError:
                status = None
            if status == 1:
                found.append('git still reports it changed' + (' in the index' if extra else ''))
                break
    return '; '.join(found) or None


def rescue(path, before):
    """Where the bytes of the file before the entry were saved when they
    could not be written back, or None. Outside the batch's temporary
    directory, which goes when the batch ends: they were only in memory, and
    for an allow_dirty entry they held the uncommitted changes (issue #12)."""
    try:
        directory = Path(tempfile.mkdtemp(prefix='mutate-batch-'))
    except OSError:
        return None
    kept = directory / path.name
    try:
        kept.write_bytes(before)
    except OSError:
        try:
            kept.unlink()
        except OSError:
            pass
        try:
            directory.rmdir()
        except OSError:
            pass
        return None
    return kept


def stop_signal():
    """The name of the signal the stop line sends: TERM, or when that was
    ignored as the batch started, HUP, then INT. An ignored signal is ignored by
    mutate-check.sh (bash cannot trap it) and its tests too, and the line stopped
    nothing (issue #98). One of them is left: this is asked once one has come.
    INT comes last: what the tests started with "&" ignores it, and a shell goes
    on after one INT when the command it was running had just ended (10 of 30
    loops did), so the message says to run the line again."""
    for signum in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        if signal.getsignal(signum) != signal.SIG_IGN:
            return signum.name[3:]
    return 'TERM'


def stop_command(pid, name):
    """A command line that sends a signal to mutate-check.sh (pid), then to every
    process under it, parents first. The tree is read when the line runs, not
    when it is printed: by then the tests have started others. `pkill -P`
    reached the direct child only: of a test_cmd such as "a && b" that is the
    bash running it, and the runner under it went on, on the restored file
    (issue #40)."""
    walk = ('{c[$2]=c[$2]" "$1} END{q[n=1]=%d; for(i=1;i<=n;i++){print q[i]; '
            'm=split(c[q[i]],k); for(j=1;j<=m;j++)q[++n]=k[j]}}' % pid)
    return f"kill -{name} $(ps -A -o pid= -o ppid= | awk '{walk}')"


def run(args, signals, name):
    """Run mutate-check.sh, waiting for it however long it takes (a Ctrl-C
    reaches it from the terminal and its trap restores the file).

    A signal that reached this script alone (a SIGTERM to its pid) leaves the
    entry's tests running to their end, and nothing said how long that would
    be (issue #12): still running 2 seconds after the signal, the entry is
    named once, with how to stop it sooner. mutate-check.sh first: bash runs
    its trap only once the tests it waits for end, and tests that end before
    the signal reaches it would read as failed (CAUGHT). Said from here, never
    from the handler (a write there could re-enter one in progress)."""
    process = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    started, told, output = time.monotonic(), False, b''
    try:
        while True:
            try:
                output = process.communicate(timeout=1)[0]
                break
            except subprocess.TimeoutExpired:
                if told or signals.when is None or time.monotonic() - signals.when < 2:
                    continue
                told, stop = True, stop_signal()
                again = '; a shell can outlive one INT: if the entry goes on, run the line again' if stop == 'INT' else ''
                say(f'{PROG}: "{name}" is still running (mutate-check.sh, pid {process.pid}, '
                    f'for {int(time.monotonic() - started)}s); the batch waits until its tests end, then stops. '
                    f'To stop it sooner, run the next line ({stop} to mutate-check.sh, whose trap restores the file, '
                    f'then to every process under it{again}):\n{stop_command(process.pid, stop)}', sys.stderr)
    finally:
        # Never leave it running: the file is compared once this returns.
        if process.returncode is None:
            process.stdout.close()
            process.wait()
    return process.returncode, output.decode('utf-8', errors='replace')


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    flags = [arg for arg in argv if arg.startswith('-')]
    paths = [arg for arg in argv if not arg.startswith('-')]
    if any(flag in ('-h', '--help') for flag in flags):
        say(__doc__.strip())
        return 0
    wrong = [flag for flag in flags if flag not in ('--dry-run', '--verbose')]
    if wrong or len(paths) != 1:
        say(f'{PROG}: usage: {PROG} <mutations.json> [--dry-run] [--verbose]' + (f' (unknown: {" ".join(wrong)})' if wrong else ''), sys.stderr)
        return 2
    dry_run = '--dry-run' in flags
    verbose = '--verbose' in flags
    try:
        entries = load(paths[0])
    except Wrong as error:
        say(f'{PROG}: {error}', sys.stderr)
        return 2
    if not Path(CHECK).is_file():
        say(f'{PROG}: mutate-check.sh is not at {CHECK}', sys.stderr)
        return 2

    results, written_back = [], False
    with Signals() as signals, tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        for entry in entries:
            if signals.received is not None:
                signals.announce()
                break
            path = Path(entry['file'])
            try:
                before = path.read_bytes()
            except Exception as error:
                results.append((entry['name'], 'ERROR', f'cannot read {entry["file"]}: {getattr(error, "strerror", None) or error}'))
                say(f'{"ERROR":<11} {entry["name"]}: {results[-1][2]}')
                continue
            before_mode = mode_of(path)
            reason = None
            # Per entry: unset when the precheck refuses or run() raises, and
            # never a previous entry's lines or exit status.
            output, code = '', None
            try:
                reason = precheck(entry, before.decode('utf-8', errors='replace'), dry_run)
                if reason is None:
                    code, output = run(command(entry, work, dry_run), signals, entry['name'])
                    if verbose:
                        say(f'--- {entry["name"]}\n{output.rstrip()}')
            except Exception as error:
                # This script failed on the entry: an ERROR for it, not a
                # crash, and the comparison below still runs.
                reason = f'{PROG} failed on it: {type(error).__name__}: {error}'
            signals.announce()
            if not unchanged(path, before):
                # mutate-check.sh restores and checks the file itself; this is
                # the net under it (a hard kill, a test that wrote the file).
                try:
                    path.write_bytes(before)
                except OSError:
                    pass
                put_back = unchanged(path, before)
                # When mutate-check.sh could not restore it either, or was
                # killed hard, its pre-run copy is left and one line names it.
                # Shown only with --verbose, that copy went unmentioned: the way
                # back when this write fails too (with allow_dirty the
                # uncommitted content is only there), and left behind for
                # nothing when it works (issues #31, #33). With --verbose the
                # line is printed twice, on purpose: that copy went to stdout,
                # which may be a log file, and this one stays on the terminal.
                line, copy = left_copy(output, entry['file'])
                if line is not None:
                    say(line, sys.stderr)
                held = copy_holds(copy, before) if line is not None else None
                drift = drifted(path, entry, before_mode) if put_back and held in (None, 'same') else None
                if put_back and line is None:
                    outcome = 'wrote back the copy taken before it' + (
                        f', but {drift}: see git status -- {entry["file"]}' if drift else '')
                elif put_back and held == 'same' and drift:
                    outcome = (f'wrote back the copy taken before it, but {drift}: see git status -- {entry["file"]} '
                               'before deleting the pre-run copy mutate-check.sh left (named above; it holds the bytes written back)')
                elif put_back and held == 'same':
                    outcome = ('wrote back the copy taken before it, so the pre-run copy mutate-check.sh left (named above) is not needed: '
                               f'delete its temporary directory {copy.parent.parent} (all of it, not only pre-run/)')
                elif put_back and held == 'other':
                    # The file changed between this script's read and
                    # mutate-check.sh's copy (an editor saved it): what was
                    # saved is in that copy only, so it is not to be deleted.
                    outcome = ('wrote back the copy taken before it, but the pre-run copy mutate-check.sh left (named above) holds other bytes '
                               '(the file changed as the entry started?): compare the two before deleting that copy')
                elif put_back:
                    outcome = ('wrote back the copy taken before it, but could not read the pre-run copy mutate-check.sh left (named above) '
                               'to compare it with what was written back: check it before deleting it')
                else:
                    kept = rescue(path, before)
                    if kept is not None:
                        outcome = (f'COULD NOT WRITE IT BACK: its bytes before the entry are kept at {kept}: copy them back by hand'
                                   + (' (or from the pre-run copy mutate-check.sh left, named above)' if line is not None else ''))
                    else:
                        outcome = 'COULD NOT WRITE IT BACK: ' + (
                            'copy it back by hand from the pre-run copy mutate-check.sh left (named above)'
                            if line is not None else 'recover it by hand')
                # The signal that killed mutate-check.sh, as an ERROR names it:
                # here it went unsaid (issue #37).
                killed = f' ({killed_by(code)})' if code is not None and code < 0 else ''
                say(f'{PROG}: {entry["file"]} was not as before "{entry["name"]}" after it ran{killed}; {outcome}. Stopping.', sys.stderr)
                # An entry like the others, on a line of its own and in the
                # counts: left out, the batch that stopped on its first entry
                # said "none run" (issue #40). An ERROR even when the tests
                # gave a verdict: the file changed under them, or after them.
                # The counts still follow: stopping here used to drop them
                # (issue #12).
                why = reason or f'{entry["file"]} was not as before after it ran, so nothing was concluded'
                results.append((entry['name'], 'ERROR', why))
                say(f'{"ERROR":<11} {entry["name"]}: {why}')
                written_back = True
                break
            if code is not None and code not in (0, 1):
                # The file is as before, yet mutate-check.sh ended without a
                # verdict and may have left its copy: killed hard after its
                # restore and before its cleanup, the copy stays behind with
                # nothing to write back. Unnamed, the batch said nothing of it
                # (issue #35). A run with a verdict removed its copy, and the
                # copy a line of it names is no copy of this entry's.
                line, copy = left_copy(output, entry['file'])
                if line is not None:
                    held = copy_holds(copy, before)
                    drift = drifted(path, entry, before_mode) if held == 'same' else None
                    if drift:
                        advice = f'it holds the same bytes as the file, but {drift}: see git status -- {entry["file"]} before deleting it'
                    elif held == 'same':
                        advice = f'it is not needed: delete its temporary directory {copy.parent.parent} (all of it, not only pre-run/)'
                    elif held == 'other':
                        # Its restore copied it over the file, so something
                        # changed one of the two since: not to be deleted.
                        advice = 'it holds other bytes than the file: compare the two before deleting that copy'
                    else:
                        advice = 'it could not be read: check it before deleting it'
                    say(line, sys.stderr)
                    say(f'{PROG}: {entry["file"]} is as before "{entry["name"]}", but mutate-check.sh ended without removing '
                        f'its pre-run copy (named above); {advice}.', sys.stderr)
            if reason is not None:
                results.append((entry['name'], 'ERROR', reason))
                say(f'{"ERROR":<11} {entry["name"]}: {reason}')
                continue
            if signals.received is not None and code not in (0, 1):
                # mutate-check.sh's trap (exit 2) or a signal ends it so, or a
                # file whose mode or index entry changed after its verdict (2
                # as well); a 0 or 1 is a finished verdict, kept before the
                # batch stops.
                # The bytes are as before (else the file was written back
                # above), but when only git still sees a change (a test changed
                # its mode, or staged it), mutate-check.sh's RESTORE FAILED line
                # says so: "the file is as before" alone hid it (issue #35).
                # That form only: another RESTORE FAILED line (the copy kept,
                # or removed) speaks of a file whose bytes are not back, and
                # replaced the right "the file is as before" (issue #37).
                failed = [line for line in output.splitlines() if line.startswith(BYTES_BACK)]
                why = f'interrupted; {failed[-1]}' if failed else 'interrupted (the file is as before)'
                results.append((entry['name'], 'STOPPED', why))
                say(f'{"STOPPED":<11} {entry["name"]}: {why}')
                break
            state, why = verdict(code, output)
            if dry_run and state == 'CAUGHT':
                state = 'APPLIES'
            results.append((entry['name'], state, why))
            say(f'{state:<11} {entry["name"]}' + (f': {why}' if why else ''))

    counts = {}
    for _, state, _ in results:
        counts[state] = counts.get(state, 0) + 1
    shown = ', '.join(f'{counts[state]} {state}' for state in ('APPLIES', 'CAUGHT', 'NOT CAUGHT', 'ERROR', 'STOPPED') if state in counts)
    say(f'{len(results)} of {len(entries)} entries: {shown or "none run"}')
    missed = [name for name, state, _ in results if state == 'NOT CAUGHT']
    if missed:
        say('not caught (a gap, or a guard another one already covers):')
        for name in missed:
            say(f'  {name}')
    if written_back:
        return 2
    if signals.received is not None:
        signals.announce()  # a signal during the last entry's line or later
        return signals.exit_code()
    if any(state == 'ERROR' for _, state, _ in results):
        return 2
    return 1 if missed else 0


if __name__ == '__main__':
    sys.exit(main())
