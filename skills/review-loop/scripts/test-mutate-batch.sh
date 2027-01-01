#!/usr/bin/env bash
# Scenario tests for mutate-batch.py using a throwaway git repo and a fake
# test runner (no network, no real test suite). It runs the real
# mutate-check.sh next to it, except where a stand-in is the point.
# Usage: bash test-mutate-batch.sh [path/to/mutate-batch.py]
# The PHP fixture and the JSON entries hold a literal $ids, not a shell variable.
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/mutate-batch.py}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
# The batch keeps a file's bytes in a temporary directory when it cannot write
# them back (scenarios 17 and 26): here, inside the work directory.
mkdir "$W/tmp" && export TMPDIR="$W/tmp"
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
check() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1"; fi }
# For a scenario in which the test changes the file's mode and the restore leaves
# it so: BusyBox cp makes the file anew, with the mode of the copy, and there is
# no such scene to test. Decided by trying it, not by the name of the system.
printf 'a\n' > "$W/cp-from"; printf 'b\n' > "$W/cp-to"; chmod 644 "$W/cp-from"; chmod 755 "$W/cp-to"
cp -- "$W/cp-from" "$W/cp-to"
if [ -x "$W/cp-to" ]; then CP_KEEPS_MODE=1; else CP_KEEPS_MODE=0; fi
check_mode() { if [ "$CP_KEEPS_MODE" -eq 1 ]; then check "$@"; else echo "  skip - $1 (cp here gives the file the mode of the copy back)"; fi; }
has() { grep -qF -- "$1" <<<"$OUT"; }
batch() { python3 "$W/start.py" python3 -B "$SCRIPT" "$@" 2>&1; }

# Starts a command with INT, TERM and HUP at their defaults, as a terminal does.
# This suite may itself have been started with one of them ignored (nohup, or
# "&" in a script, which ignores INT), and what it starts with "&" ignores INT:
# a shell cannot trap a signal it was started with ignored, and neither script
# undoes that, so a scenario that sends one would test nothing (issue #40).
# --group: in a process group of its own; --ignore NAME[,NAME]: with those ignored.
cat > "$W/start.py" <<'EOF'
import os
import signal
import sys

args = sys.argv[1:]
# SIGPIPE: Python ignores it from its own start.
for name in ('SIGINT', 'SIGTERM', 'SIGHUP', 'SIGPIPE'):
    signal.signal(getattr(signal, name), signal.SIG_DFL)
if args[0] == '--group':
    os.setpgid(0, 0)
    args = args[1:]
if args[0] == '--ignore':
    for name in args[1].split(','):
        signal.signal(getattr(signal, name), signal.SIG_IGN)
    args = args[2:]
os.execvp(args[0], args)
EOF

# ---- fixture: two covered guards (one a block of three lines), one that no
#      test covers, and a word that occurs twice.
git init -q "$W/repo"
cd "$W/repo" || exit 2
git config user.email t@example.com
git config user.name tester
git config core.autocrlf false

printf '%s\n' '<?php' 'function visible( $ids ) {' \
	"$(printf '\tif ( empty( $ids ) ) {')" "$(printf '\t\treturn array();')" "$(printf '\t}')" \
	"$(printf "\treturn array_filter( \$ids, 'current_user_can' );")" '}' \
	'function hidden() {' "$(printf "\treturn 'secret';")" '}' '// note: note' > guard.php
# CRLF line ends, as a file checked out on Windows has them.
printf '<?php\r\nfunction early( $a ) {\r\n\tif ( $a ) {\r\n\t\treturn;\r\n\t}\r\n\techo $a;\r\n}\r\n' > crlf.php
# The target of the stand-in that leaves it unwritable (guard.php stays intact).
printf '%s\n' '<?php' "echo 'victim';" > victim.php
# "aa" starts twice in 'aaa' (str.count says once).
printf '%s\n' '<?php' "\$a = 'aaa';" > overlap.php

# Counts its runs in runs.txt; fails, naming the test, when a covered guard is gone.
cat > runner.sh <<'EOF'
#!/usr/bin/env bash
echo run >> runs.txt
if ! grep -q "current_user_can" guard.php; then
	echo "1) Test_Guard::test_hides_invisible_items"
	exit 1
fi
if ! grep -q "empty( \$ids )" guard.php; then
	echo "1) Test_Guard::test_empty_ids"
	exit 1
fi
echo "OK (2 tests, 3 assertions)"
exit 0
EOF
# Like runner.sh, but a second test fails with the capability guard too.
cat > runner-two.sh <<'EOF'
#!/usr/bin/env bash
if ! grep -q "current_user_can" guard.php; then
	echo "1) Test_Guard::test_hides_invisible_items"
	echo "2) Test_Guard::test_lists_everything"
	exit 1
fi
echo "OK (2 tests, 3 assertions)"
exit 0
EOF
# Slow: lets the test interrupt it.
cat > slow.sh <<'EOF'
#!/usr/bin/env bash
echo started >> started.txt
i=0
while [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
exit 0
EOF
# A stand-in for mutate-check.sh that mutates the file and never restores it.
# It also prints lines that look like mutate-check.sh's but name no copy the
# batch may point to: a pre-run copy that is not there, an existing file that
# is not in a pre-run/ directory (its parent is no temporary directory to
# delete), and a line of another kind. The last two name a pre-run copy that
# is there (leakcopy/pre-run/), but are not what mutate-check.sh writes for
# this file: another file's name of the same length, and another ending of the
# same length. Read at the offsets of the real line, both give that copy's
# path: only matching the whole line keeps them out.
cat > leaky-check.sh <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
	case "$1" in
		--file) file="$2"; shift ;;
	esac
	shift
done
echo leaked >> leaks.txt
echo "// mutated" >> "$file"
echo "mutate-check.sh: the pre-run copy of $file is /nonexistent-mutate-batch-test/pre-run/$file (the only way back if this run is killed hard)"
echo "mutate-check.sh: the pre-run copy of $file is $PWD/victim.php (the only way back if this run is killed hard)"
echo "mutate-check.sh: an unrelated line"
mkdir -p leakcopy/pre-run && cp "$file" "leakcopy/pre-run/$file"
echo "mutate-check.sh: the pre-run copy of ${file%?}q is $PWD/leakcopy/pre-run/$file (the only way back if this run is killed hard)"
echo "mutate-check.sh: the pre-run copy of $file is $PWD/leakcopy/pre-run/$file (the only way back if this run is killed HARD)"
echo "CAUGHT: the tests failed with the guard broken."
exit 0
EOF
# A stand-in for mutate-check.sh whose first run leaves the file alone and names
# a pre-run copy that is there (in stale/pre-run/), and whose later runs mutate
# the file.
cat > stale-check.sh <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
	case "$1" in
		--file) file="$2"; shift ;;
	esac
	shift
done
n=$(( $(cat stale-calls.txt 2>/dev/null || echo 0) + 1 ))
echo "$n" > stale-calls.txt
if [ "$n" -eq 1 ]; then
	mkdir -p stale/pre-run && cp "$file" "stale/pre-run/$file"
	echo "mutate-check.sh: the pre-run copy of $file is $PWD/stale/pre-run/$file (the only way back if this run is killed hard)"
else
	echo "// mutated" >> "$file"
fi
echo "CAUGHT: the tests failed with the guard broken."
exit 0
EOF
# A stand-in for mutate-check.sh that finishes CAUGHT (NOT CAUGHT with
# LATE_EXIT=1) after a Ctrl-C (LATE_SIGNAL) reached the batch alone (as from
# `kill`, or between two entries, where no mutate-check.sh gets it).
cat > late-signal-check.sh <<'EOF'
#!/usr/bin/env bash
echo ran >> late.txt
kill -"${LATE_SIGNAL:-INT}" "$PPID"
if [ "${LATE_EXIT:-0}" -eq 1 ]; then
	echo "NOT CAUGHT: the tests passed with the guard broken — nothing covers it."
	exit 1
fi
echo "CAUGHT: the tests failed with the guard broken."
exit 0
EOF
# A stand-in for mutate-check.sh that records its arguments, one per line,
# and a ==== line after each run.
cat > argv-check.sh <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" ==== >> argv.txt
echo "CAUGHT: the tests failed with the guard broken."
exit 0
EOF
# A stand-in for mutate-check.sh that leaves a directory where the file was:
# the batch can neither read the file nor write it back.
cat > vanish-check.sh <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
	case "$1" in
		--file) file="$2"; shift ;;
	esac
	shift
done
echo vanished >> vanish.txt
rm -f "$file" && mkdir "$file"
echo "CAUGHT: the tests failed with the guard broken."
exit 0
EOF
# Fails when the early return of crlf.php is gone.
cat > runner-crlf.sh <<'EOF'
#!/usr/bin/env bash
if ! grep -q 'return;' crlf.php; then
	echo "1) Test_Early::test_returns_early"
	exit 1
fi
echo "OK (1 test, 1 assertion)"
exit 0
EOF
# Prints failures the way this repo's test-*.sh do ("  FAIL - <name>"), with
# test names that start with "--".
cat > runner-dash.sh <<'EOF'
#!/usr/bin/env bash
if ! grep -q "current_user_can" guard.php; then
	echo "  FAIL - -- hides invisible items"
	echo "  FAIL - --only: counts items"
	exit 1
fi
echo "  ok   - -- hides invisible items"
exit 0
EOF
# Runs the batch (argv: the script, then its arguments) with run() made to
# raise once mutate-check.sh has finished: the batch fails on an entry after
# the child ran. From the RAISE_FROM-th call on (1 by default); the calls
# before it return as usual. Leaves a line in raised.txt each time.
cat > raise-after-run.py <<'EOF'
import importlib.util
import os
import sys

spec = importlib.util.spec_from_file_location('mutate_batch', sys.argv[1])
batch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(batch)
real_run = batch.run
raise_from = int(os.environ.get('RAISE_FROM', '1'))
calls = []


def run_then_raise(*args):
    result = real_run(*args)
    calls.append(1)
    if len(calls) < raise_from:
        return result
    with open('raised.txt', 'a') as fh:
        fh.write('raised\n')
    raise RuntimeError('failed after mutate-check.sh ran')


batch.run = run_then_raise
sys.exit(batch.main(sys.argv[2:]))
EOF
# Runs the batch (argv: the script, then its arguments) with stdout and stderr
# as one stream that refuses a write starting while another is in progress
# (as io.BufferedWriter does: "reentrant call"). Writing the first verdict
# line sends this process a SIGTERM, whose handler runs in mid-write.
cat > reentrant-signal.py <<'EOF'
import importlib.util
import os
import signal
import sys

spec = importlib.util.spec_from_file_location('mutate_batch', sys.argv[1])
batch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(batch)


class OneStream:
    encoding = 'utf-8'

    def __init__(self):
        self.text, self.busy, self.fired, self.mid_write = [], False, False, None

    def write(self, text):
        if self.busy:
            raise RuntimeError('reentrant call inside OneStream.write')
        self.busy = True
        try:
            self.text.append(text)
            if not self.fired and text.startswith('CAUGHT '):
                self.fired = True
                os.kill(os.getpid(), signal.SIGTERM)
                for _ in range(100000):  # the handler runs in here
                    if self.mid_write is not None:
                        break
        finally:
            self.busy = False
        return len(text)

    def flush(self):
        pass


stream = OneStream()
real_handler = batch.Signals.handler


def handler(self, signum, frame):
    stream.mid_write = stream.busy
    real_handler(self, signum, frame)


batch.Signals.handler = handler
sys.stdout = sys.stderr = stream
try:
    code = batch.main(sys.argv[2:])
finally:
    sys.stdout, sys.stderr = sys.__stdout__, sys.__stderr__
    sys.stdout.write(''.join(stream.text) + f'handler ran mid-write: {stream.mid_write}\n')
    sys.stdout.flush()
sys.exit(code)
EOF
# Runs the batch (argv: the script, then its arguments) with Path.is_file
# raising for any path in a pre-run/ directory, as Python before 3.14 does when
# a directory on the way cannot be searched (PermissionError).
cat > isfile-raises.py <<'EOF'
import importlib.util
import pathlib
import sys

spec = importlib.util.spec_from_file_location('mutate_batch', sys.argv[1])
batch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(batch)
real_is_file = pathlib.Path.is_file


def is_file(self, *args, **kwargs):
    if 'pre-run' in self.parts:
        raise PermissionError(13, 'Permission denied', str(self))
    return real_is_file(self, *args, **kwargs)


pathlib.Path.is_file = is_file
sys.exit(batch.main(sys.argv[2:]))
EOF
# Runs the batch (argv: the script, then its arguments) with tempfile.mkdtemp
# failing for the directory the batch keeps a file's bytes in (prefix
# mutate-batch-); its own temporary directory is made as usual.
cat > mkdtemp-raises.py <<'EOF'
import importlib.util
import sys
import tempfile

spec = importlib.util.spec_from_file_location('mutate_batch', sys.argv[1])
batch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(batch)
real_mkdtemp = tempfile.mkdtemp


def mkdtemp(*args, **kwargs):
    if kwargs.get('prefix') == 'mutate-batch-':
        raise PermissionError(13, 'Permission denied', 'mutate-batch-')
    return real_mkdtemp(*args, **kwargs)


tempfile.mkdtemp = mkdtemp
sys.exit(batch.main(sys.argv[2:]))
EOF
chmod +x runner.sh runner-two.sh slow.sh leaky-check.sh stale-check.sh late-signal-check.sh argv-check.sh vanish-check.sh runner-crlf.sh runner-dash.sh
printf '%s\n' runs.txt started.txt leaks.txt late.txt argv.txt vanish.txt raised.txt stale-calls.txt stale/ leakcopy/ crlf.orig '*.json' > .gitignore
git add . && git commit -q -m init

clean_tree() { git diff --quiet -- guard.php; }
runs() { if [ -f runs.txt ]; then grep -c . runs.txt; else echo 0; fi; }
reset() { rm -rf runs.txt started.txt leaks.txt late.txt argv.txt vanish.txt raised.txt stale-calls.txt stale leakcopy; }
call() { awk -v n="$1" '/^====$/ { c++; next } c + 1 == n' argv.txt; } # call N: the arguments of the Nth run

COVERED='{"name": "capability", "replace": ["current_user_can", "__return_true"], "expect": "test_hides_invisible_items"}'
BLOCK='{"name": "empty block", "replace": ["\tif ( empty( $ids ) ) {\n\t\treturn array();\n\t}\n", ""]}'
DELETE='{"name": "delete the filter line", "delete_matching": "array_filter"}'
UNCOVERED='{"name": "secret", "replace": ["'"'"'secret'"'"'", "'"'"'public'"'"'"]}'
STALE='{"name": "stale", "replace": ["no_such_text", "x"]}'
AMBIGUOUS='{"name": "ambiguous", "replace": ["note", "x"]}'

write() { # write NAME ENTRY... : a mutations file with the given entries
	local name="$1" list=""
	shift
	for entry in "$@"; do list="${list:+$list, }$entry"; done
	printf '{"file": "guard.php", "test_cmd": "./runner.sh", "mutations": [%s]}\n' "$list" > "$name"
}

echo "mutate-batch.py"

# ---- 1. every guard caught: single-line, multi-line block, delete_matching
reset; write all.json "$COVERED" "$BLOCK" "$DELETE"
OUT="$(batch all.json)"; STATUS=$?
check "caught: exits 0" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "caught: one CAUGHT line per entry" "$( [ "$(grep -c '^CAUGHT ' <<<"$OUT")" -eq 3 ] && echo 0 || echo 1 )"
check "caught: the multi-line OLD is applied (its test failed)" "$(has 'CAUGHT      empty block' && echo 0 || echo 1)"
check "caught: counts in the summary" "$(has '3 of 3 entries: 3 CAUGHT' && echo 0 || echo 1)"
check "caught: the tests ran once per entry" "$( [ "$(runs)" -eq 3 ] && echo 0 || echo 1 )"
check "caught: the file is restored" "$(clean_tree && echo 0 || echo 1)"
write block.json "$BLOCK"
OUT="$(batch block.json --dry-run --verbose)"
check "caught: the whole multi-line OLD is replaced, not its first line" "$(has "$(printf -- '-\t\treturn array();')" && has "$(printf -- '-\t}')" && echo 0 || echo 1)"

# ---- 2. a guard no test covers: NOT CAUGHT, named in the list, the rest runs
reset; write miss.json "$UNCOVERED" "$COVERED"
OUT="$(batch miss.json)"; STATUS=$?
check "miss: exits 1" "$( [ "$STATUS" -eq 1 ] && echo 0 || echo 1 )"
check "miss: NOT CAUGHT with mutate-check.sh's verdict" "$(has 'NOT CAUGHT  secret: NOT CAUGHT: the tests passed' && echo 0 || echo 1)"
check "miss: the next entry still runs" "$(has 'CAUGHT      capability' && echo 0 || echo 1)"
check "miss: listed under not caught" "$(grep -q '^  secret$' <<<"$(grep -A1 '^not caught' <<<"$OUT")" && echo 0 || echo 1)"
check "miss: the file is restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 3. a stale and an ambiguous OLD: ERROR, the others still run, 2 wins over 1
reset; write errors.json "$STALE" "$AMBIGUOUS" "$UNCOVERED" "$COVERED"
OUT="$(batch errors.json)"; STATUS=$?
check "errors: exits 2 (wins over a NOT CAUGHT)" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
check "errors: a stale OLD is an ERROR" "$(has 'ERROR       stale: OLD is not in guard.php' && echo 0 || echo 1)"
check "errors: an ambiguous OLD is an ERROR" "$(has 'ERROR       ambiguous: OLD occurs 2 times in guard.php' && echo 0 || echo 1)"
check "errors: neither reaches the tests" "$( [ "$(runs)" -eq 2 ] && echo 0 || echo 1 )"
check "errors: the entries after them run" "$(has 'CAUGHT      capability' && has 'NOT CAUGHT  secret' && echo 0 || echo 1)"
check "errors: counts each state" "$(has '4 of 4 entries: 1 CAUGHT, 1 NOT CAUGHT, 2 ERROR' && echo 0 || echo 1)"
check "errors: the file is restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 4. the named test is another one: NOT CAUGHT BY THE NAMED TEST counts as not caught
reset; write named.json '{"replace": ["current_user_can", "__return_true"], "expect": "test_empty_ids"}'
OUT="$(batch named.json)"; STATUS=$?
check "named: exits 1" "$( [ "$STATUS" -eq 1 ] && echo 0 || echo 1 )"
check "named: says which verdict" "$(has 'NOT CAUGHT BY THE NAMED TEST' && echo 0 || echo 1)"
check "named: an entry without a name is named from its OLD" "$(has 'NOT CAUGHT  #1 current_user_can' && echo 0 || echo 1)"

# ---- 4b. "only": with "expect", other failing tests make it NOT CAUGHT
reset
ONLY='{"name": "only the named test", "replace": ["current_user_can", "__return_true"], "expect": "test_hides_invisible_items", "only": true}'
write only.json "$ONLY"
OUT="$(batch only.json)"; STATUS=$?
check "only: caught when the named test alone fails" "$( [ "$STATUS" -eq 0 ] && has 'CAUGHT      only the named test' && echo 0 || echo 1)"
printf '{"file": "guard.php", "test_cmd": "./runner-two.sh", "mutations": [%s]}\n' "$ONLY" > only-two.json
OUT="$(batch only-two.json)"; STATUS=$?
check "only: NOT CAUGHT CLEANLY when another test fails too" "$( [ "$STATUS" -eq 1 ] && has 'NOT CAUGHT  only the named test: NOT CAUGHT CLEANLY' && echo 0 || echo 1)"
write only-alone.json '{"replace": ["current_user_can", "x"], "only": true}'
OUT="$(batch only-alone.json)"; STATUS=$?
check "only: without expect is a wrong file" "$( [ "$STATUS" -eq 2 ] && has '"only" needs "expect"' && echo 0 || echo 1)"
check "only: the file is restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 5. --dry-run: every entry applies and is restored, no test runs
reset; write all.json "$COVERED" "$BLOCK" "$DELETE"
OUT="$(batch all.json --dry-run)"; STATUS=$?
check "dry-run: exits 0" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "dry-run: APPLIES per entry" "$( [ "$(grep -c '^APPLIES ' <<<"$OUT")" -eq 3 ] && echo 0 || echo 1 )"
check "dry-run: runs no test" "$( [ "$(runs)" -eq 0 ] && echo 0 || echo 1 )"
check "dry-run: the file is restored" "$(clean_tree && echo 0 || echo 1)"
reset; write stale.json "$STALE" "$COVERED"
OUT="$(batch stale.json --dry-run)"; STATUS=$?
check "dry-run: a stale entry exits 2" "$( [ "$STATUS" -eq 2 ] && has 'ERROR       stale' && echo 0 || echo 1)"
printf '{"file": "guard.php", "mutations": [%s]}\n' "$COVERED" > notest.json
OUT="$(batch notest.json --dry-run)"; STATUS=$?
check "dry-run: needs no test_cmd" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
OUT="$(batch notest.json)"; STATUS=$?
check "no test_cmd: an ERROR when running" "$( [ "$STATUS" -eq 2 ] && has 'no "test_cmd"' && echo 0 || echo 1)"

# ---- 6. a wrong mutations file: exit 2, nothing runs
reset
echo 'not json' > bad.json
OUT="$(batch bad.json)"; STATUS=$?
check "wrong file: not JSON exits 2" "$( [ "$STATUS" -eq 2 ] && has 'is not JSON' && echo 0 || echo 1)"
echo '{"file": "guard.php", "test_cmd": "./runner.sh", "mutations": []}' > empty.json
OUT="$(batch empty.json)"; STATUS=$?
check "wrong file: no mutations exits 2" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
write both.json '{"replace": ["a", "b"], "delete_matching": "a"}'
OUT="$(batch both.json)"; STATUS=$?
check "wrong file: two kinds in one entry exits 2" "$( [ "$STATUS" -eq 2 ] && has 'exactly one of' && echo 0 || echo 1)"
write typo.json '{"replace": ["current_user_can", "x"], "expcet": "test_a"}'
OUT="$(batch typo.json)"; STATUS=$?
check "wrong file: an unknown key exits 2" "$( [ "$STATUS" -eq 2 ] && has 'unknown key(s): expcet' && echo 0 || echo 1)"
printf '{"test_cmd": "./runner.sh", "mutations": [%s]}\n' "$COVERED" > nofile.json
OUT="$(batch nofile.json)"; STATUS=$?
check "wrong file: no file exits 2" "$( [ "$STATUS" -eq 2 ] && has 'no "file"' && echo 0 || echo 1)"
check "wrong file: no test ran" "$( [ "$(runs)" -eq 0 ] && echo 0 || echo 1 )"
OUT="$(batch all.json --verbos)"; STATUS=$?
check "usage: an unknown flag exits 2" "$( [ "$STATUS" -eq 2 ] && has 'unknown: --verbos' && echo 0 || echo 1)"

# ---- 7. --verbose prints mutate-check.sh's output
reset; write one.json "$COVERED"
OUT="$(batch one.json --verbose)"; STATUS=$?
check "verbose: shows mutate-check.sh's output" "$( [ "$STATUS" -eq 0 ] && has '--- mutation applied to guard.php ---' && echo 0 || echo 1)"

# ---- 8. a file left changed after an entry: written back, the batch stops
reset; write leak.json "$COVERED" "$BLOCK"
OUT="$(MUTATE_BATCH_CHECK="$PWD/leaky-check.sh" python3 -B "$SCRIPT" leak.json 2>&1)"; STATUS=$?
check "leak: exits 2" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
check "leak: says it wrote the file back" "$(has 'wrote back the copy taken before it. Stopping.' && echo 0 || echo 1)"
check "leak: no copy kept by mutate-check.sh, none mentioned" "$(has 'RESTORE FAILED' || has 'mutate-check.sh left' && echo 1 || echo 0)"
check "leak: a pre-run line naming no copy that is there is not printed" "$(has '/nonexistent-mutate-batch-test/' && echo 1 || echo 0)"
check "leak: a pre-run line naming a file outside pre-run/ is not printed" "$(has "$PWD/victim.php" && echo 1 || echo 0)"
check "leak: another mutate-check.sh line is not printed" "$(has 'an unrelated line' && echo 1 || echo 0)"
check "leak: a pre-run line for another file is not printed" "$(has 'pre-run copy of guard.phq' && echo 1 || echo 0)"
check "leak: a pre-run line with another ending is not printed" "$(has 'killed HARD' && echo 1 || echo 0)"
check "leak: the file is as before" "$(clean_tree && echo 0 || echo 1)"
check "leak: an ERROR, counted, whatever its tests said" "$(has 'ERROR       capability: guard.php was not as before after it ran, so nothing was concluded' && has '1 of 2 entries: 1 ERROR' && ! has 'CAUGHT      ' && echo 0 || echo 1)"
check "leak: no entry after it runs" "$( [ "$(grep -c . leaks.txt)" -eq 1 ] && echo 0 || echo 1 )"

# ---- 9. a Ctrl-C that reaches the batch between two entries: no other starts
reset; write late.json "$COVERED" "$BLOCK"
OUT="$(MUTATE_BATCH_CHECK="$PWD/late-signal-check.sh" python3 "$W/start.py" python3 -B "$SCRIPT" late.json 2>&1)"; STATUS=$?
check "late signal: exits 130" "$( [ "$STATUS" -eq 130 ] && echo 0 || echo 1 )"
check "late signal: the finished entry keeps its verdict" "$(has 'CAUGHT      capability' && echo 0 || echo 1)"
check "late signal: the next entry does not start" "$( [ "$(grep -c . late.txt)" -eq 1 ] && echo 0 || echo 1 )"

# ---- 10. Ctrl-C to the process group (as a terminal sends it): mutate-check.sh
#      restores the file, the batch waits for it and stops
reset
printf '{"file": "guard.php", "test_cmd": "./slow.sh", "mutations": [%s, %s]}\n' "$COVERED" "$BLOCK" > slow.json
python3 "$W/start.py" --group \
	python3 -B "$SCRIPT" slow.json > ctrlc.out 2>&1 &
PID=$!
for _ in $(seq 1 100); do [ -f started.txt ] && break; sleep 0.1; done
if [ -f started.txt ]; then
	kill -INT -- "-$PID" 2>/dev/null
	wait "$PID"; STATUS=$?
	OUT="$(cat ctrlc.out)"
	check "ctrl-c: exits 130" "$( [ "$STATUS" -eq 130 ] && echo 0 || echo 1 )"
	check "ctrl-c: says it stopped the running entry" "$(has 'STOPPED     capability: interrupted (the file is as before)' && echo 0 || echo 1)"
	check "ctrl-c: the stopped entry is counted" "$(has '1 of 2 entries: 1 STOPPED' && echo 0 || echo 1)"
	check "ctrl-c: the file is restored" "$(clean_tree && echo 0 || echo 1)"
	check "ctrl-c: the next entry does not start" "$( [ "$(grep -c . started.txt)" -eq 1 ] && echo 0 || echo 1 )"
else
	kill -KILL -- "-$PID" 2>/dev/null
	bad "ctrl-c: the slow entry did not start"
fi

# ---- 11. SIGTERM that reaches the batch alone while an entry runs: the entry
#      finishes NOT CAUGHT, keeps that verdict, and the batch stops with 143
reset; write term.json "$UNCOVERED" "$COVERED"
OUT="$(LATE_SIGNAL=TERM LATE_EXIT=1 MUTATE_BATCH_CHECK="$PWD/late-signal-check.sh" python3 "$W/start.py" python3 -B "$SCRIPT" term.json 2>&1)"; STATUS=$?
check "sigterm: exits 143" "$( [ "$STATUS" -eq 143 ] && echo 0 || echo 1 )"
check "sigterm: a finished NOT CAUGHT keeps its verdict" "$(has 'NOT CAUGHT  secret: NOT CAUGHT: the tests passed' && ! has 'STOPPED' && echo 0 || echo 1)"
check "sigterm: it is in the summary and the not-caught list" "$(has '1 of 2 entries: 1 NOT CAUGHT' && grep -q '^  secret$' <<<"$(grep -A1 '^not caught' <<<"$OUT")" && echo 0 || echo 1)"
check "sigterm: the next entry does not start" "$( [ "$(grep -c . late.txt)" -eq 1 ] && echo 0 || echo 1 )"

# ---- 12. settings reach mutate-check.sh; an entry's own value beats the top's
reset
printf '{"file": "guard.php", "test_cmd": "./runner.sh", "failure_line": "^TOP", "allow_dirty": true, "mutations": [%s, %s]}\n' \
	'{"name": "defaults", "replace": ["current_user_can", "x"], "allow_errors": true}' \
	'{"name": "own", "replace": ["current_user_can", "x"], "test_cmd": "./runner-two.sh", "failure_line": "^OWN", "allow_dirty": false}' > argv.json
OUT="$(MUTATE_BATCH_CHECK="$PWD/argv-check.sh" python3 -B "$SCRIPT" argv.json 2>&1)"; STATUS=$?
check "settings: both entries ran" "$( [ "$STATUS" -eq 0 ] && [ "$(grep -c '^====$' argv.txt)" -eq 2 ] && echo 0 || echo 1 )"
check "settings: failure_line from the top is passed" "$(grep -qxF -- '^TOP' <<<"$(call 1 | grep -A1 -xF -- '--failure-line')" && echo 0 || echo 1)"
check "settings: allow_dirty from the top is passed" "$(grep -qxF -- '--allow-dirty' <<<"$(call 1)" && echo 0 || echo 1)"
check "settings: allow_errors is passed" "$(grep -qxF -- '--allow-errors' <<<"$(call 1)" && ! grep -qxF -- '--allow-errors' <<<"$(call 2)" && echo 0 || echo 1)"
check "settings: the entry's failure_line wins" "$(grep -qxF -- '^OWN' <<<"$(call 2 | grep -A1 -xF -- '--failure-line')" && ! grep -qxF -- '^TOP' <<<"$(call 2)" && echo 0 || echo 1)"
check "settings: the entry's allow_dirty false wins" "$(! grep -qxF -- '--allow-dirty' <<<"$(call 2)" && echo 0 || echo 1)"
check "settings: the entry's test_cmd wins" "$(grep -qxF -- './runner-two.sh' <<<"$(call 2 | grep -A1 -xF -- '--test-cmd')" && echo 0 || echo 1)"

# ---- 13. mutate-check.sh refuses (exit 2: here a no-op): ERROR, the rest runs
reset; write noop.json '{"name": "no-op", "delete_matching": "no_such_line"}' "$COVERED"
OUT="$(batch noop.json)"; STATUS=$?
check "refused: exits 2" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
check "refused: an ERROR with mutate-check.sh's reason" "$(has 'ERROR       no-op: mutate-check.sh: the mutation changed nothing in guard.php' && echo 0 || echo 1)"
check "refused: the next entry still runs" "$(has 'CAUGHT      capability' && has '2 of 2 entries: 1 CAUGHT, 1 ERROR' && echo 0 || echo 1)"

# ---- 14. a target that cannot be read: ERROR, the rest runs
reset; write missing.json '{"name": "missing", "file": "missing.php", "replace": ["a", "b"]}' "$COVERED"
OUT="$(batch missing.json)"; STATUS=$?
check "unreadable: an ERROR" "$(has 'ERROR       missing: cannot read missing.php: No such file or directory' && echo 0 || echo 1)"
check "unreadable: exits 2, the next entry still runs" "$( [ "$STATUS" -eq 2 ] && has 'CAUGHT      capability' && echo 0 || echo 1)"

# ---- 15. more wrong files: exit 2 with the reason, before any entry runs
reset
wrong() { # wrong NAME TEXT: the file is refused with TEXT and nothing ran
	OUT="$(batch "$1")"; STATUS=$?
	[ "$STATUS" -eq 2 ] && has "$2" && ! has ' entries: ' && ! has 'Traceback'
}
printf '{"file": "guard.php", "test_cmd": "./runner.sh", "expect": "test_a", "mutations": [%s]}\n' "$COVERED" > topkey.json
check "wrong file: an entry's key at the top exits 2" "$(wrong topkey.json 'unknown key(s) in topkey.json: expect' && echo 0 || echo 1)"
write onestr.json '{"replace": ["current_user_can"]}'
check "wrong file: replace with one string exits 2" "$(wrong onestr.json '"replace" is [OLD, NEW], two strings' && echo 0 || echo 1)"
write number.json '{"replace": ["current_user_can", 1]}'
check "wrong file: replace with a number exits 2" "$(wrong number.json '"replace" is [OLD, NEW], two strings' && echo 0 || echo 1)"
write emptyold.json '{"replace": ["", "x"]}'
check "wrong file: an empty OLD exits 2" "$(wrong emptyold.json 'OLD of "replace" is empty' && echo 0 || echo 1)"
write onlystr.json '{"replace": ["current_user_can", "x"], "expect": "test_hides_invisible_items", "only": "yes"}'
check "wrong file: only not true or false exits 2" "$(wrong onlystr.json '"only" is true or false' && echo 0 || echo 1)"
write dirtystr.json '{"replace": ["current_user_can", "x"], "allow_dirty": "no"}'
check "wrong file: an entry's allow_dirty not true or false exits 2" "$(wrong dirtystr.json 'mutation 1: "allow_dirty" is true or false' && echo 0 || echo 1)"
write filenum.json '{"file": 3, "replace": ["current_user_can", "x"]}'
check "wrong file: an entry's file that is not a string exits 2" "$(wrong filenum.json 'mutation 1: "file" is a non-empty string' && echo 0 || echo 1)"
# A wrong top-level default is refused even when every entry overrides it.
printf '{"file": "guard.php", "test_cmd": "./runner.sh", "allow_dirty": "not-a-boolean", "mutations": [%s]}\n' \
	'{"replace": ["current_user_can", "x"], "allow_dirty": false}' > topdirty.json
check "wrong file: an overridden top allow_dirty not true or false exits 2" "$(wrong topdirty.json 'top level: "allow_dirty" is true or false' && echo 0 || echo 1)"
printf '{"file": 3, "test_cmd": "./runner.sh", "mutations": [%s]}\n' \
	'{"replace": ["current_user_can", "x"], "file": "guard.php"}' > topfile.json
check "wrong file: an overridden top file that is not a string exits 2" "$(wrong topfile.json 'top level: "file" is a non-empty string' && echo 0 || echo 1)"
printf '{"file": "guard.php", "test_cmd": "", "mutations": [%s]}\n' \
	'{"replace": ["current_user_can", "x"], "test_cmd": "./runner.sh"}' > toptest.json
check "wrong file: an overridden empty top test_cmd exits 2" "$(wrong toptest.json 'top level: "test_cmd" is a non-empty string' && echo 0 || echo 1)"
printf '{"file": "guard.php", "test_cmd": "./runner.sh", "failure_line": 1, "mutations": [%s]}\n' \
	'{"replace": ["current_user_can", "x"], "failure_line": "^[0-9]+\\\\)"}' > topfailure.json
check "wrong file: an overridden top failure_line that is not a string exits 2" "$(wrong topfailure.json 'top level: "failure_line" is a non-empty string' && echo 0 || echo 1)"
write surrogate.json '{"name": "surrogate", "replace": ["current_user_can\ud800", "x"]}'
check "wrong file: a lone surrogate exits 2" "$(wrong surrogate.json 'not valid UTF-8' && echo 0 || echo 1)"
check "wrong file: none of them ran a test" "$( [ "$(runs)" -eq 0 ] && echo 0 || echo 1 )"

# ---- 16. the batch fails on one entry (an argument with a NUL): ERROR, no
#      traceback, the rest runs
reset; write crash.json '{"name": "nul", "replace": ["current_user_can", "x"], "test_cmd": "./runner.sh\u0000"}' "$COVERED"
OUT="$(batch crash.json)"; STATUS=$?
check "crash: an ERROR naming the exception" "$(has 'ERROR       nul: mutate-batch.py failed on it: ValueError' && ! has 'Traceback' && echo 0 || echo 1)"
check "crash: exits 2, the next entry still runs" "$( [ "$STATUS" -eq 2 ] && has '2 of 2 entries: 1 CAUGHT, 1 ERROR' && echo 0 || echo 1)"
check "crash: the file is restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 17. the file cannot be written back after an entry: says so, stops
#      after the counts of the entries so far (they were dropped, issue #12),
#      and saves the bytes before the entry to a directory of their own
#      (TMPDIR fixes where): they were only in memory, and went with the batch
#      (issue #12). When even that fails (mkdtemp-raises.py), it says to
#      recover the file by hand.
reset; rm -rf "$W/tmp17"; mkdir "$W/tmp17"
printf '{"file": "victim.php", "test_cmd": "./runner.sh", "mutations": [%s, %s]}\n' \
	'{"name": "vanish", "replace": ["victim", "x"]}' '{"name": "after", "replace": ["victim", "y"]}' > vanish.json
OUT="$(TMPDIR="$W/tmp17" MUTATE_BATCH_CHECK="$PWD/vanish-check.sh" python3 -B "$SCRIPT" vanish.json 2>&1)"; STATUS=$?
RESCUED17="$(find "$W/tmp17" -path '*/mutate-batch-*/victim.php')"
check "cannot write back: exits 2" "$( [ "$STATUS" -eq 2 ] && ! has 'Traceback' && echo 0 || echo 1 )"
check "cannot write back: says so, naming where the bytes before it are kept" "$( [ -n "$RESCUED17" ] && has "victim.php was not as before \"vanish\" after it ran; COULD NOT WRITE IT BACK: its bytes before the entry are kept at $RESCUED17: copy them back by hand. Stopping." && echo 0 || echo 1)"
check "cannot write back: the kept bytes are the file before the entry" "$( [ -n "$RESCUED17" ] && git show HEAD:victim.php | cmp -s - "$RESCUED17" && echo 0 || echo 1)"
check "cannot write back: stops there (no entry after it), after the counts so far" "$( [ "$(grep -c . vanish.txt)" -eq 1 ] && has 'ERROR       vanish: victim.php was not as before after it ran, so nothing was concluded' && has '1 of 2 entries: 1 ERROR' && echo 0 || echo 1 )"
[ -d victim.php ] && rmdir victim.php
git checkout -q -- victim.php
reset
OUT="$(MUTATE_BATCH_CHECK="$PWD/vanish-check.sh" python3 -B mkdtemp-raises.py "$SCRIPT" vanish.json 2>&1)"; STATUS=$?
check "cannot write back or keep the bytes: says to recover it by hand" "$( [ "$STATUS" -eq 2 ] && ! has 'Traceback' && has 'victim.php was not as before "vanish" after it ran; COULD NOT WRITE IT BACK: recover it by hand. Stopping.' && echo 0 || echo 1)"
[ -d victim.php ] && rmdir victim.php
git checkout -q -- victim.php

# ---- 18. CRLF line ends: OLD is matched as mutate-check.sh reads the file
reset; cp crlf.php crlf.orig
printf '{"file": "crlf.php", "test_cmd": "./runner-crlf.sh", "mutations": [%s]}\n' \
	'{"name": "early return", "replace": ["\tif ( $a ) {\n\t\treturn;\n\t}\n", ""]}' > crlf.json
OUT="$(batch crlf.json)"; STATUS=$?
check "crlf: an OLD written with \\n applies to a CRLF file (its test failed)" "$( [ "$STATUS" -eq 0 ] && has 'CAUGHT      early return' && echo 0 || echo 1)"
check "crlf: the file is restored byte for byte" "$(cmp -s crlf.php crlf.orig && echo 0 || echo 1)"
printf '{"file": "crlf.php", "test_cmd": "./runner-crlf.sh", "mutations": [%s]}\n' \
	'{"name": "gone", "replace": ["\tif ( $b ) {\n", ""]}' > crlf-stale.json
OUT="$(batch crlf-stale.json)"; STATUS=$?
check "crlf: an OLD that is not there is still stale" "$( [ "$STATUS" -eq 2 ] && has 'ERROR       gone: OLD is not in crlf.php' && echo 0 || echo 1)"
write lf.json '{"name": "crlf old", "replace": ["\tif ( empty( $ids ) ) {\r\n\t\treturn array();\r\n\t}\r\n", ""]}'
OUT="$(batch lf.json)"; STATUS=$?
check "crlf: an OLD written with \\r\\n applies to an LF file" "$( [ "$STATUS" -eq 0 ] && has 'CAUGHT      crlf old' && clean_tree && echo 0 || echo 1)"

# ---- 19. the batch fails on an entry after mutate-check.sh changed the file
#      (raise-after-run.py makes run() raise once the child has finished):
#      the file is still compared and written back, and the batch stops
reset; write leak-crash.json "$COVERED" "$BLOCK"
OUT="$(MUTATE_BATCH_CHECK="$PWD/leaky-check.sh" python3 -B raise-after-run.py "$SCRIPT" leak-crash.json 2>&1)"; STATUS=$?
check "failed entry: the batch raised after the child ran" "$( [ -f raised.txt ] && [ "$(grep -c . raised.txt)" -eq 1 ] && ! has 'Traceback' && echo 0 || echo 1)"
check "failed entry: the file is still compared and written back" "$(has 'guard.php was not as before "capability" after it ran; wrote back the copy taken before it. Stopping.' && clean_tree && echo 0 || echo 1)"
check "failed entry: exits 2, no entry after it runs" "$( [ "$STATUS" -eq 2 ] && [ "$(grep -c . leaks.txt)" -eq 1 ] && echo 0 || echo 1 )"

# ---- 20. an ASCII-only stdout: a Japanese name and mutate-check.sh's output
#      (an em dash) are printed escaped, not raised
reset; write ascii.json '{"name": "権限", "replace": ["'"'"'secret'"'"'", "'"'"'public'"'"'"]}'
OUT="$(PYTHONIOENCODING=ascii:strict python3 -B "$SCRIPT" ascii.json --verbose 2>&1)"; STATUS=$?
# Matched with case, not grep: some greps read \u in a fixed string as an escape.
literal() { case "$OUT" in *"$1"*) return 0 ;; esac; return 1; }
check "ascii stdout: the name and the reason print escaped" "$(literal 'NOT CAUGHT  \u6a29\u9650: NOT CAUGHT: the tests passed with the guard broken \u2014 nothing covers it.' && ! has 'Traceback' && echo 0 || echo 1)"
check "ascii stdout: the summary and the not-caught list still come, exit 1" "$( [ "$STATUS" -eq 1 ] && has '1 of 1 entries: 1 NOT CAUGHT' && [ "$(printf '%s\n' "$OUT" | tail -1)" = '  \u6a29\u9650' ] && echo 0 || echo 1)"

# ---- 21. OLD that starts at two overlapping places ("aa" in 'aaa'): ambiguous
reset
printf '{"file": "overlap.php", "mutations": [%s]}\n' '{"name": "overlapping", "replace": ["aa", "b"]}' > overlap.json
OUT="$(batch overlap.json --dry-run)"; STATUS=$?
check "overlap: an OLD at two overlapping places is an ERROR" "$( [ "$STATUS" -eq 2 ] && has 'ERROR       overlapping: OLD occurs 2 times in overlap.php' && echo 0 || echo 1)"

# ---- 22. a SIGTERM whose handler runs while the batch is writing a line: the
#      handler writes nothing, so the line and the verdict survive
reset
printf '{"file": "guard.php", "test_cmd": "./runner.sh", "mutations": [%s, %s]}\n' \
	'{"name": "first", "replace": ["current_user_can", "x"]}' '{"name": "second", "replace": ["current_user_can", "y"]}' > reentrant.json
OUT="$(MUTATE_BATCH_CHECK="$PWD/argv-check.sh" python3 "$W/start.py" python3 -B reentrant-signal.py "$SCRIPT" reentrant.json 2>&1)"; STATUS=$?
check "signal mid-write: the verdict is kept, exit 143" "$( [ "$STATUS" -eq 143 ] && has 'handler ran mid-write: True' && has 'CAUGHT      first' && ! has 'reentrant call' && ! has 'Traceback' && echo 0 || echo 1)"
check "signal mid-write: says it stops, the next entry does not start" "$(has 'mutate-batch.py: interrupted; no further entry starts.' && [ "$(grep -c '^====$' argv.txt)" -eq 1 ] && echo 0 || echo 1)"

# ---- 23. "expect" and "failure_line" that start with "-" reach mutate-check.sh
#      as patterns, not grep options (issue #22: it read them as options, and the
#      named test came out NOT CAUGHT BY THE NAMED TEST)
reset
printf '{"file": "guard.php", "test_cmd": "./runner-dash.sh", "failure_line": "^  FAIL - ", "mutations": [%s, %s]}\n' \
	'{"name": "dash name", "replace": ["current_user_can", "x"], "expect": "-- hides invisible items"}' \
	'{"name": "dash only", "replace": ["current_user_can", "x"], "expect": "-- hides invisible items", "only": true}' > dash.json
OUT="$(batch dash.json)"; STATUS=$?
check "dash: an expect that starts with \"-\" is CAUGHT" "$(has 'CAUGHT      dash name' && echo 0 || echo 1)"
check "dash: with only, the other failing test makes it NOT CAUGHT CLEANLY" "$( [ "$STATUS" -eq 1 ] && has 'NOT CAUGHT  dash only: NOT CAUGHT CLEANLY' && echo 0 || echo 1)"
check "dash: the file is restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 24. a "file" that starts with "-" reaches mutate-check.sh as a file
#      (issue #26: its basename and cp read it as an option, it mutated the file
#      without a copy, and the batch had to write it back and stop with 2)
reset
cp guard.php ./-guard.php
git add -- ./-guard.php && git commit -q -m dash-file
sed 's/guard\.php/.\/-guard.php/g' runner.sh > runner-dashfile.sh && chmod +x runner-dashfile.sh
printf '{"file": "-guard.php", "test_cmd": "./runner-dashfile.sh", "mutations": [%s]}\n' "$COVERED" > dashfile.json
OUT="$(batch dashfile.json)"; STATUS=$?
check "dash file: CAUGHT, exit 0" "$( [ "$STATUS" -eq 0 ] && has 'CAUGHT      capability' && echo 0 || echo 1)"
check "dash file: the batch did not have to write it back" "$(has 'was not as before' && echo 1 || echo 0)"
check "dash file: the file is restored" "$(git diff --quiet -- ./-guard.php && echo 0 || echo 1)"

# ---- 25. an "expect" that grep cannot compile is an ERROR, found before the
#      entry's tests run (issue #27: mutate-check.sh ran them, read grep's
#      failure as "no match", and the entry counted as NOT CAUGHT)
reset; write badre.json '{"name": "bad pattern", "replace": ["current_user_can", "x"], "expect": "hides ("}' "$COVERED"
OUT="$(batch badre.json)"; STATUS=$?
check "invalid expect: exits 2, an ERROR naming the pattern" "$( [ "$STATUS" -eq 2 ] && has 'ERROR       bad pattern: mutate-check.sh: --expect is not a valid extended regular expression: hides (' && echo 0 || echo 1)"
check "invalid expect: its tests never ran, the next entry's did" "$( [ "$(runs)" -eq 1 ] && has 'CAUGHT      capability' && has '2 of 2 entries: 1 CAUGHT, 1 ERROR' && echo 0 || echo 1)"
check "invalid expect: the file is restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 26. mutate-check.sh cannot restore the file and keeps its pre-run copy:
#      the batch prints the RESTORE FAILED line naming it, without --verbose,
#      on stderr. Unshown, a file the batch could not write back either had no
#      way back named (with allow_dirty the uncommitted content was only in
#      that copy), and a written-back one left the copy behind unannounced
#      (issue #31). A cp that hands its first call (the pre-run copy) to the
#      real cp and fails from the second (the restore) leaves the file to the
#      batch; a test that puts a directory where the file was stops the
#      batch's write too (a read-only file would not stop root). The first
#      mktemp makes a known directory, to show what is left behind.
REAL_CP="$(command -v cp)"
REAL_MKTEMP="$(command -v mktemp)"
mkdir -p "$W/badcp26" "$W/mk26"
cat > "$W/badcp26/cp" <<EOF
#!/bin/sh
n=\$(cat "$W/cp-calls" 2>/dev/null || echo 0)
n=\$((n + 1))
echo "\$n" > "$W/cp-calls"
[ "\$n" -eq 1 ] && exec "$REAL_CP" "\$@"
echo "cp: stand-in failure" >&2
exit 1
EOF
cat > "$W/mk26/mktemp" <<EOF
#!/bin/sh
[ -e "$W/work26" ] && exec "$REAL_MKTEMP" "\$@"
mkdir "$W/work26" && echo "$W/work26"
EOF
cp "$W/mk26/mktemp" "$W/badcp26/mktemp"
# Like mk26, but an editor saves the file just before mutate-check.sh copies it
# (mktemp comes right before the copy): the copy holds bytes the batch never read.
mkdir -p "$W/mkrace26"
cat > "$W/mkrace26/mktemp" <<EOF
#!/bin/sh
[ -e "$W/work26" ] && exec "$REAL_MKTEMP" "\$@"
echo "// saved meanwhile" >> guard.php
mkdir "$W/work26" && echo "$W/work26"
EOF
chmod +x "$W/badcp26/cp" "$W/badcp26/mktemp" "$W/mk26/mktemp" "$W/mkrace26/mktemp"
KEPT="$W/work26/pre-run/guard.php"
reset26() {
	rm -rf "$W/work26" "$W/cp-calls"
	if [ -d guard.php ]; then rm -rf guard.php; else chmod 644 guard.php; fi
	git checkout -q -- guard.php
}
# Collected first, then matched: under pipefail, `grep | grep -q` can read a
# match as a miss (grep -q closes the pipe on its first match).
names_kept() {
	local lines
	lines="$(grep -F -e 'mutate-check.sh: RESTORE FAILED' <<<"$OUT")"
	grep -qF -e "kept at $KEPT" <<<"$lines"
}
DIRTY_END='(the only way back if this run is killed hard)'
CLEAN_END='(a way back if this run is killed hard; the file was clean, so git has it too)'
names_prerun() { # [FILE] [ENDING]: the pre-run line, once, naming the copy (allow_dirty's ending by default)
	local lines
	lines="$(grep -F -e 'mutate-check.sh: the pre-run copy of' <<<"$OUT")"
	[ "$lines" = "mutate-check.sh: the pre-run copy of ${1:-guard.php} is $KEPT ${2:-$DIRTY_END}" ]
}
kept_line_first() { # the line comes before the batch's own, which says "(named above)"
	awk '/^mutate-check\.sh: (RESTORE FAILED|the pre-run copy of)/ && !r { r = NR } /was not as before/ && !w { w = NR } END { exit !(r && w && r < w) }' <<<"$OUT"
}
# AFTER: what follows "after it ran" — the signal, when mutate-check.sh was
# killed (it went unnamed when the batch wrote the file back, issue #37).
AFTER=''
KILL9=' (mutate-check.sh was killed by signal 9 (SIGKILL))'
not_needed() { # NAME [FILE]: the batch wrote the file back and names the directory to delete
	has "${2:-guard.php} was not as before \"$1\" after it ran$AFTER; wrote back the copy taken before it, so the pre-run copy mutate-check.sh left (named above) is not needed: delete its temporary directory $W/work26 (all of it, not only pre-run/). Stopping."
}
copy_back() { # NAME: the batch could not write the file back and points to the copy
	has "guard.php was not as before \"$1\" after it ran$AFTER; COULD NOT WRITE IT BACK: its bytes before the entry are kept at " &&
		has ": copy them back by hand (or from the pre-run copy mutate-check.sh left, named above). Stopping."
}
reset; cp guard.php "$W/before26"
write kept.json "$COVERED" "$BLOCK"
# stdout and stderr apart: the lines about the file go to stderr, and stdout
# holds only the entry's line and the counts, as the batch stops on the first
# entry (which was left out of both, "none run", issue #40).
STDOUT_STOPPED="ERROR       capability: guard.php was not as before after it ran, so nothing was concluded
1 of 2 entries: 1 ERROR"
OUT="$(PATH="$W/badcp26:$PATH" python3 -B "$SCRIPT" kept.json 2>"$W/err26")"; STATUS=$?
STDOUT26="$OUT"; OUT="$(cat "$W/err26")"
check "kept copy, written back: exits 2, mutate-check.sh kept its copy" "$( [ "$STATUS" -eq 2 ] && cmp -s "$W/before26" "$KEPT" && echo 0 || echo 1 )"
check "kept copy, written back: prints the RESTORE FAILED line naming the copy on stderr, before its own" "$(names_kept && kept_line_first && [ "$STDOUT26" = "$STDOUT_STOPPED" ] && echo 0 || echo 1)"
check "kept copy, written back: says the copy is not needed, naming its directory" "$(not_needed capability && echo 0 || echo 1)"
check "kept copy, written back: the file is as before, no entry after it runs" "$(clean_tree && [ "$(runs)" -eq 1 ] && echo 0 || echo 1)"
reset26
reset; echo "// uncommitted" >> guard.php; cp guard.php "$W/before26"
printf '{"file": "guard.php", "test_cmd": "rm -f guard.php; mkdir guard.php; exit 1", "allow_dirty": true, "mutations": [%s]}\n' "$COVERED" > kept-stuck.json
OUT="$(PATH="$W/mk26:$PATH" python3 -B "$SCRIPT" kept-stuck.json 2>&1)"; STATUS=$?
check "kept copy, not written back: exits 2, the file is not back" "$( [ "$STATUS" -eq 2 ] && [ -d guard.php ] && echo 0 || echo 1 )"
check "kept copy, not written back: prints the RESTORE FAILED line naming the copy (not the pre-run line too), before its own" "$(names_kept && ! has 'mutate-check.sh: the pre-run copy of' && kept_line_first && echo 0 || echo 1)"
check "kept copy, not written back: says to copy it back from there" "$(copy_back capability && echo 0 || echo 1)"
check "kept copy, not written back: the copy holds the uncommitted content byte for byte" "$(cmp -s "$W/before26" "$KEPT" && echo 0 || echo 1)"
reset26
# The bytes are back and only `git diff --quiet` fails (the test set the exec
# bit): mutate-check.sh says so and keeps no copy (it held the same bytes; it
# used to say "copy it back by hand" and leave its directory, issue #33). The
# batch has nothing to write back, reads the line as the ERROR reason and goes
# on (the next entry allows the mode change as uncommitted). Its run makes the
# known directory again only if the first one removed it, and removes it when
# it ends: none is left after the batch only if the first one removed it.
reset
printf '{"file": "guard.php", "test_cmd": "./runner.sh", "mutations": [%s, %s]}\n' \
	'{"name": "mode only", "replace": ["current_user_can", "x"], "test_cmd": "chmod +x guard.php; exit 1"}' \
	'{"name": "after it", "replace": ["current_user_can", "x"], "expect": "test_hides_invisible_items", "allow_dirty": true}' > kept-mode.json
OUT="$(PATH="$W/mk26:$PATH" python3 -B "$SCRIPT" kept-mode.json 2>&1)"; STATUS=$?
check_mode "only git diff fails: an ERROR whose reason says the bytes are back" "$(has 'ERROR       mode only: mutate-check.sh: RESTORE FAILED — the bytes of guard.php are back, but git diff still reports it changed (its mode? the index?): see git status -- guard.php. The pre-run copy held the same bytes and was removed.' && echo 0 || echo 1)"
check "only git diff fails: no copy is left behind" "$( [ ! -e "$W/work26" ] && echo 0 || echo 1 )"
check_mode "only git diff fails: nothing written back, the next entry runs" "$( [ "$STATUS" -eq 2 ] && ! has 'was not as before' && has 'CAUGHT      after it' && echo 0 || echo 1)"
reset26
# Killed hard (SIGKILL) with allow_dirty: there is no RESTORE FAILED line, and
# only the line mutate-check.sh printed before anything ran names the copy.
# Unshown (issue #33), a file the batch could not write back had only "recover
# it by hand", and a written-back one left the directory behind unannounced.
AFTER="$KILL9"
reset; echo "// uncommitted" >> guard.php; cp guard.php "$W/before26"
printf '{"file": "guard.php", "test_cmd": "kill -KILL $PPID", "allow_dirty": true, "mutations": [%s, %s]}\n' "$COVERED" "$BLOCK" > killed.json
OUT="$(PATH="$W/mk26:$PATH" python3 -B "$SCRIPT" killed.json 2>"$W/err26")"; STATUS=$?
STDOUT26="$OUT"; OUT="$(cat "$W/err26")"
check "killed, written back: exits 2, the file is as before with its uncommitted content" "$( [ "$STATUS" -eq 2 ] && cmp -s guard.php "$W/before26" && echo 0 || echo 1 )"
check "killed, written back: prints the pre-run line naming the copy on stderr, before its own" "$(names_prerun && kept_line_first && [ "$STDOUT26" = "$STDOUT_STOPPED" ] && echo 0 || echo 1)"
check "killed, written back: says the copy is not needed, naming its directory" "$(not_needed capability && echo 0 || echo 1)"
check "killed, written back: the copy holds the uncommitted content byte for byte" "$(cmp -s "$W/before26" "$KEPT" && echo 0 || echo 1)"
reset26
reset; echo "// uncommitted" >> guard.php; cp guard.php "$W/before26"
printf '{"file": "guard.php", "test_cmd": "rm -f guard.php; mkdir guard.php; kill -KILL $PPID", "allow_dirty": true, "mutations": [%s]}\n' "$COVERED" > killed-stuck.json
OUT="$(PATH="$W/mk26:$PATH" python3 -B "$SCRIPT" killed-stuck.json 2>&1)"; STATUS=$?
check "killed, not written back: exits 2, the file is not back" "$( [ "$STATUS" -eq 2 ] && [ -d guard.php ] && echo 0 || echo 1 )"
check "killed, not written back: prints the pre-run line naming the copy, before its own" "$(names_prerun && kept_line_first && echo 0 || echo 1)"
check "killed, not written back: says to copy it back from there" "$(copy_back capability && echo 0 || echo 1)"
check "killed, not written back: the copy holds the uncommitted content byte for byte" "$(cmp -s "$W/before26" "$KEPT" && echo 0 || echo 1)"
reset26
# The file changed between the batch's read and mutate-check.sh's copy: the
# batch writes back what it read, and what was saved meanwhile is in the copy
# only. It says the copy holds other bytes, not that it is not needed.
reset; echo "// uncommitted" >> guard.php; cp guard.php "$W/before26"
OUT="$(PATH="$W/mkrace26:$PATH" python3 -B "$SCRIPT" killed.json 2>&1)"; STATUS=$?
check "changed meanwhile: written back, the copy holds what was saved meanwhile" "$( [ "$STATUS" -eq 2 ] && cmp -s guard.php "$W/before26" && grep -qF -e '// saved meanwhile' "$KEPT" && echo 0 || echo 1 )"
check "changed meanwhile: says the copy holds other bytes, not that it is not needed" "$(names_prerun && has "guard.php was not as before \"capability\" after it ran$KILL9; wrote back the copy taken before it, but the pre-run copy mutate-check.sh left (named above) holds other bytes (the file changed as the entry started?): compare the two before deleting that copy. Stopping." && ! has 'is not needed' && echo 0 || echo 1)"
reset26
# A file in a subdirectory: mutate-check.sh names it by its path, the copy by
# its base name. Every other scenario uses a file at the top, where the two are
# the same.
reset
mkdir -p sub && cp guard.php sub/guard.php
git add -- sub/guard.php && git commit -q -m sub-file
echo "// uncommitted" >> sub/guard.php; cp sub/guard.php "$W/before26"
printf '{"file": "sub/guard.php", "test_cmd": "kill -KILL $PPID", "allow_dirty": true, "mutations": [%s]}\n' "$COVERED" > killed-sub.json
OUT="$(PATH="$W/mk26:$PATH" python3 -B "$SCRIPT" killed-sub.json 2>&1)"; STATUS=$?
check "killed, in a subdirectory: written back with its uncommitted content" "$( [ "$STATUS" -eq 2 ] && cmp -s sub/guard.php "$W/before26" && echo 0 || echo 1 )"
check "killed, in a subdirectory: prints the pre-run line, says the copy is not needed" "$(names_prerun sub/guard.php && not_needed capability sub/guard.php && echo 0 || echo 1)"
git checkout -q -- sub/guard.php
reset26
# The copy cannot be looked at (isfile-raises.py makes Path.is_file raise, as
# Python before 3.14 does for a directory that cannot be searched): the line is
# not printed, and the batch still says what it did, without a traceback.
reset; echo "// uncommitted" >> guard.php; cp guard.php "$W/before26"
OUT="$(PATH="$W/mk26:$PATH" python3 -B isfile-raises.py "$SCRIPT" killed.json 2>&1)"; STATUS=$?
check "copy not checkable: exits 2 without a traceback, the file written back" "$( [ "$STATUS" -eq 2 ] && ! has 'Traceback' && cmp -s guard.php "$W/before26" && echo 0 || echo 1 )"
check "copy not checkable: no line about the copy, the plain message" "$(! has 'mutate-check.sh: the pre-run copy of' && has "guard.php was not as before \"capability\" after it ran$KILL9; wrote back the copy taken before it. Stopping." && echo 0 || echo 1)"
reset26

# ---- 27. an entry's comparison reads its own output only: when run() raises
#      after the child changed the file, a line an earlier entry printed
#      (naming a pre-run copy that is there) is not taken for this entry's.
#      stale-check.sh's first run prints such a line and its second mutates
#      the file; raise-after-run.py raises from the second call on.
reset; write stale.json "$COVERED" "$BLOCK"
OUT="$(RAISE_FROM=2 MUTATE_BATCH_CHECK="$PWD/stale-check.sh" python3 -B raise-after-run.py "$SCRIPT" stale.json 2>&1)"; STATUS=$?
check "earlier line: the first entry finished, the second raised" "$(has 'CAUGHT      capability' && [ "$(grep -c . raised.txt 2>/dev/null)" = 1 ] && [ -f stale/pre-run/guard.php ] && echo 0 || echo 1)"
check "earlier line: the second entry is an ERROR with why the batch failed on it, counted" "$(has 'ERROR       empty block: mutate-batch.py failed on it: RuntimeError: failed after mutate-check.sh ran' && has '2 of 2 entries: 1 CAUGHT, 1 ERROR' && echo 0 || echo 1)"
check "earlier line: not printed for the second entry, which is written back plainly" "$( [ "$STATUS" -eq 2 ] && ! has 'stale/pre-run' && has 'guard.php was not as before "empty block" after it ran; wrote back the copy taken before it. Stopping.' && clean_tree && echo 0 || echo 1)"

# ---- 28. a clean file (no allow_dirty): mutate-check.sh names its pre-run copy
#      too, in a form of its own (issue #35). Killed hard, the copy's directory
#      was left unannounced: only the allow_dirty form was printed and matched.
reset; cp guard.php "$W/before26"
printf '{"file": "guard.php", "test_cmd": "kill -KILL $PPID", "mutations": [%s, %s]}\n' "$COVERED" "$BLOCK" > killed-clean.json
OUT="$(PATH="$W/mk26:$PATH" python3 -B "$SCRIPT" killed-clean.json 2>&1)"; STATUS=$?
check "killed, clean file: exits 2, the file written back, the batch stopped after the counts" "$( [ "$STATUS" -eq 2 ] && clean_tree && has '1 of 2 entries: 1 ERROR' && echo 0 || echo 1 )"
check "killed, clean file: prints the clean form of the pre-run line, says the copy is not needed" "$(names_prerun guard.php "$CLEAN_END" && kept_line_first && not_needed capability && echo 0 || echo 1)"
reset26
# The line naming the copy is no reason: mutate-check.sh prints it before
# anything runs. Stopped by TERM with the file restored, it says nothing after
# it, and the line became the ERROR reason (for allow_dirty, and for every file
# once it was printed for clean ones too).
reset
printf '{"file": "guard.php", "test_cmd": "kill -TERM $PPID; exit 1", "mutations": [%s, %s]}\n' \
	'{"name": "term clean", "replace": ["current_user_can", "x"]}' \
	'{"name": "term dirty", "replace": ["current_user_can", "x"], "allow_dirty": true}' > term-alone.json
OUT="$(batch term-alone.json)"; STATUS=$?
ERRORS28="$(grep '^ERROR ' <<<"$OUT")"
check "TERM to mutate-check.sh alone: an ERROR for each, the file restored" "$( [ "$STATUS" -eq 2 ] && has 'ERROR       term clean: ' && has 'ERROR       term dirty: ' && clean_tree && echo 0 || echo 1 )"
check "TERM to mutate-check.sh alone: the pre-run line is not the reason" "$( [ -n "$ERRORS28" ] && ! grep -q 'pre-run copy' <<<"$ERRORS28" && echo 0 || echo 1 )"
# The reason is mutate-check.sh's line saying it was stopped (issue #37: it was
# "--- running: ... ---", the last line it had printed).
check "TERM to mutate-check.sh alone: the reason is its stop line" "$(has 'ERROR       term clean: mutate-check.sh: stopped by SIGTERM; nothing was concluded.' && has 'ERROR       term dirty: mutate-check.sh: stopped by SIGTERM; nothing was concluded.' && echo 0 || echo 1 )"
# The test changed the mode before the signal: the RESTORE FAILED line that
# comes after the stop line stays the reason.
printf '{"file": "guard.php", "test_cmd": "chmod 755 guard.php; kill -TERM $PPID; exit 1", "mutations": [%s]}\n' \
	'{"name": "term mode", "replace": ["current_user_can", "x"]}' > term-mode.json
OUT="$(batch term-mode.json)"; STATUS=$?
check_mode "TERM to mutate-check.sh alone, the mode changed: the reason is the RESTORE FAILED line" "$( [ "$STATUS" -eq 2 ] && has 'ERROR       term mode: mutate-check.sh: RESTORE FAILED — the bytes of guard.php are back' && echo 0 || echo 1 )"
chmod 644 guard.php

# ---- 29. killed hard after its restore and before its cleanup: the file is as
#      before, so the batch had nothing to write back, and it said nothing of
#      the copy left behind (issue #35). killcp's cp hands every call but the
#      second to the real cp; the second (the restore) copies, then kills
#      mutate-check.sh (with KILLCP_TOUCH, after changing the copy). The batch
#      names the copy, says what to do with it, and goes on.
#      readbytes-raises.py runs the batch with Path.read_bytes raising for any
#      path in a pre-run/ directory: a copy that cannot be read.
mkdir -p "$W/killcp"
cat > "$W/killcp/cp" <<EOF
#!/bin/sh
n=\$(cat "$W/cp-calls" 2>/dev/null || echo 0)
n=\$((n + 1))
echo "\$n" > "$W/cp-calls"
[ "\$n" -eq 2 ] || exec "$REAL_CP" "\$@"
"$REAL_CP" "\$@" || exit 1
[ -z "\${KILLCP_TOUCH:-}" ] || echo "// touched" >> "\$2"
kill -KILL \$PPID
EOF
cp "$W/mk26/mktemp" "$W/killcp/mktemp"
chmod +x "$W/killcp/cp" "$W/killcp/mktemp"
cat > readbytes-raises.py <<'EOF'
import importlib.util
import pathlib
import sys

spec = importlib.util.spec_from_file_location('mutate_batch', sys.argv[1])
batch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(batch)
real_read_bytes = pathlib.Path.read_bytes


def read_bytes(self):
    if 'pre-run' in self.parts:
        raise PermissionError(13, 'Permission denied', str(self))
    return real_read_bytes(self)


pathlib.Path.read_bytes = read_bytes
sys.exit(batch.main(sys.argv[2:]))
EOF
as_before() { # NAME TAIL: the batch's line about a copy left with the file as before
	has "guard.php is as before \"$1\", but mutate-check.sh ended without removing its pre-run copy (named above); $2."
}
LATE_KILLED='ERROR       capability: mutate-check.sh was killed by signal 9 (SIGKILL)'
reset; echo "// uncommitted" >> guard.php; cp guard.php "$W/before26"
printf '{"file": "guard.php", "test_cmd": "./runner.sh", "allow_dirty": true, "mutations": [%s, %s]}\n' "$COVERED" "$BLOCK" > late-kill.json
OUT="$(PATH="$W/killcp:$PATH" python3 -B "$SCRIPT" late-kill.json 2>"$W/err29")"; STATUS=$?
STDOUT29="$OUT"; OUT="$(cat "$W/err29")"
check "killed after its restore: the file is as before, the copy left in place" "$( [ "$STATUS" -eq 2 ] && cmp -s guard.php "$W/before26" && cmp -s "$KEPT" "$W/before26" && echo 0 || echo 1 )"
check "killed after its restore: prints the pre-run line on stderr, then says the copy is not needed, naming its directory" "$(names_prerun && as_before capability "it is not needed: delete its temporary directory $W/work26 (all of it, not only pre-run/)" && awk '/^mutate-check\.sh: the pre-run copy of/ && !r { r = NR } /is as before/ && !w { w = NR } END { exit !(r && w && r < w) }' <<<"$OUT" && echo 0 || echo 1 )"
check "killed after its restore: an ERROR naming the signal, the next entry runs" "$(grep -qxF -e "$LATE_KILLED" <<<"$STDOUT29" && grep -q '^CAUGHT      empty block' <<<"$STDOUT29" && grep -qF -e '2 of 2 entries: 1 CAUGHT, 1 ERROR' <<<"$STDOUT29" && echo 0 || echo 1 )"
reset26
reset; cp guard.php "$W/before26"
printf '{"file": "guard.php", "test_cmd": "./runner.sh", "mutations": [%s, %s]}\n' "$COVERED" "$BLOCK" > late-kill-clean.json
OUT="$(PATH="$W/killcp:$PATH" python3 -B "$SCRIPT" late-kill-clean.json 2>&1)"; STATUS=$?
check "killed after its restore, clean file: the clean pre-run line, the copy not needed, the next entry runs" "$( [ "$STATUS" -eq 2 ] && clean_tree && names_prerun guard.php "$CLEAN_END" && as_before capability "it is not needed: delete its temporary directory $W/work26 (all of it, not only pre-run/)" && has "$LATE_KILLED" && has 'CAUGHT      empty block' && echo 0 || echo 1 )"
reset26
reset; echo "// uncommitted" >> guard.php; cp guard.php "$W/before26"
OUT="$(KILLCP_TOUCH=1 PATH="$W/killcp:$PATH" python3 -B "$SCRIPT" late-kill.json 2>&1)"; STATUS=$?
check "killed after its restore, the copy changed: says it holds other bytes, not that it is not needed" "$( [ "$STATUS" -eq 2 ] && cmp -s guard.php "$W/before26" && names_prerun && as_before capability 'it holds other bytes than the file: compare the two before deleting that copy' && ! has 'not needed' && echo 0 || echo 1 )"
reset26
reset; echo "// uncommitted" >> guard.php; cp guard.php "$W/before26"
OUT="$(PATH="$W/killcp:$PATH" python3 -B readbytes-raises.py "$SCRIPT" late-kill.json 2>&1)"; STATUS=$?
check "killed after its restore, the copy unreadable: says it could not be read, not that it holds other bytes" "$( [ "$STATUS" -eq 2 ] && ! has 'Traceback' && names_prerun && as_before capability 'it could not be read: check it before deleting it' && ! has 'holds other bytes' && echo 0 || echo 1 )"
reset26
# The same unreadable copy when the batch writes the file back (killed during
# the test): it used to say the copy holds other bytes.
reset; echo "// uncommitted" >> guard.php; cp guard.php "$W/before26"
OUT="$(PATH="$W/mk26:$PATH" python3 -B readbytes-raises.py "$SCRIPT" killed.json 2>&1)"; STATUS=$?
check "killed, written back, the copy unreadable: says it could not be read, not that it holds other bytes" "$( [ "$STATUS" -eq 2 ] && ! has 'Traceback' && cmp -s guard.php "$W/before26" && names_prerun && has "guard.php was not as before \"capability\" after it ran$KILL9; wrote back the copy taken before it, but could not read the pre-run copy mutate-check.sh left (named above) to compare it with what was written back: check it before deleting it. Stopping." && ! has 'holds other bytes' && echo 0 || echo 1 )"
reset26

# ---- 30. a Ctrl-C to the process group while the test has changed the file's
#      mode: mutate-check.sh puts the bytes back, but git still sees the mode,
#      and its RESTORE FAILED line says so. The batch said only "interrupted
#      (the file is as before)" (issue #35).
reset; cp guard.php "$W/before30"
cat > slow-mode.sh <<'EOF'
#!/usr/bin/env bash
chmod +x guard.php
echo started >> started.txt
i=0
while [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
exit 0
EOF
chmod +x slow-mode.sh
printf '{"file": "guard.php", "test_cmd": "./slow-mode.sh", "mutations": [%s, %s]}\n' "$COVERED" "$BLOCK" > slow-mode.json
python3 "$W/start.py" --group \
	python3 -B "$SCRIPT" slow-mode.json > ctrlc-mode.out 2>&1 &
PID=$!
for _ in $(seq 1 100); do [ -f started.txt ] && break; sleep 0.1; done
if [ -f started.txt ]; then
	kill -INT -- "-$PID" 2>/dev/null
	wait "$PID"; STATUS=$?
	OUT="$(cat ctrlc-mode.out)"
	check "ctrl-c, mode changed: exits 130, the bytes are as before" "$( [ "$STATUS" -eq 130 ] && cmp -s guard.php "$W/before30" && echo 0 || echo 1 )"
	check_mode "ctrl-c, mode changed: STOPPED with the RESTORE FAILED line, not \"the file is as before\"" "$(has 'STOPPED     capability: interrupted; mutate-check.sh: RESTORE FAILED — the bytes of guard.php are back, but git diff still reports it changed (its mode? the index?): see git status -- guard.php. The pre-run copy held the same bytes and was removed.' && ! has '(the file is as before)' && echo 0 || echo 1)"
	check "ctrl-c, mode changed: the next entry does not start" "$( [ "$(grep -c . started.txt)" -eq 1 ] && echo 0 || echo 1 )"
else
	kill -KILL -- "-$PID" 2>/dev/null
	bad "ctrl-c, mode changed: the slow entry did not start"
fi
chmod 644 guard.php

# ---- 31. --verbose prints the line naming the copy twice, on purpose: in
#      mutate-check.sh's output on stdout (which may go to a file) and on
#      stderr, where it stays on the terminal (issue #33 item 5, #35 item 5).
reset; echo "// uncommitted" >> guard.php; cp guard.php "$W/before26"
OUT="$(PATH="$W/mk26:$PATH" python3 -B "$SCRIPT" killed.json --verbose 2>"$W/err31")"; STATUS=$?
STDOUT31="$OUT"; OUT="$(cat "$W/err31")"
check "verbose, killed: exits 2, the pre-run line once on stderr" "$( [ "$STATUS" -eq 2 ] && names_prerun && not_needed capability && echo 0 || echo 1 )"
OUT="$STDOUT31"
check "verbose, killed: and once on stdout, in mutate-check.sh's output" "$(names_prerun && has '--- capability' && echo 0 || echo 1 )"
reset26

# ---- 32. a STOPPED entry adds mutate-check.sh's RESTORE FAILED line only when
#      it says the bytes are back (issue #37). A line saying the file still
#      differs, with the file as before (the test removed the copy and put the
#      file back itself), replaced the right "the file is as before". A stand-in
#      prints that line, then a Ctrl-C reaches the batch alone.
cat > restore-failed-check.sh <<'EOF'
#!/usr/bin/env bash
echo "mutate-check.sh: RESTORE FAILED — guard.php still differs from its state before the run; the copy taken before it is kept at /nonexistent-mutate-batch-test/pre-run/guard.php: copy it back by hand."
kill -INT "$PPID"
exit 2
EOF
chmod +x restore-failed-check.sh
reset; write stopped-differs.json "$COVERED" "$BLOCK"
OUT="$(MUTATE_BATCH_CHECK="$PWD/restore-failed-check.sh" python3 "$W/start.py" python3 -B "$SCRIPT" stopped-differs.json 2>&1)"; STATUS=$?
check "STOPPED, a RESTORE FAILED line of another form: the file is as before, the line not added" "$( [ "$STATUS" -eq 130 ] && has 'STOPPED     capability: interrupted (the file is as before)' && ! has 'interrupted; mutate-check.sh' && clean_tree && echo 0 || echo 1 )"

# ---- 33. what the bytes do not show (issue #37): before calling mutate-check.sh's
#      copy not needed, the batch checks the file's mode against its mode before
#      the entry, and for a clean entry what git still reports. killcp kills
#      mutate-check.sh right after its restore, which copies the bytes back
#      and leaves the mode the test set; mk26 lets the test's kill come first.
reset; chmod 644 guard.php
printf '{"file": "guard.php", "test_cmd": "chmod 755 guard.php; exit 1", "mutations": [%s]}\n' "$COVERED" > drift-mode.json
OUT="$(PATH="$W/killcp:$PATH" python3 -B "$SCRIPT" drift-mode.json 2>&1)"; STATUS=$?
check_mode "killed after its restore, the mode changed: says so, not that the copy is not needed" "$( [ "$STATUS" -eq 2 ] && as_before capability 'it holds the same bytes as the file, but its mode changed from 644 to 755; git still reports it changed: see git status -- guard.php before deleting it' && ! has 'not needed' && echo 0 || echo 1 )"
reset26
reset
printf '{"file": "guard.php", "test_cmd": "git add guard.php; exit 1", "mutations": [%s]}\n' "$COVERED" > drift-index.json
OUT="$(PATH="$W/killcp:$PATH" python3 -B "$SCRIPT" drift-index.json 2>&1)"; STATUS=$?
check "killed after its restore, the mutation staged: says git still reports it, not that the copy is not needed" "$( [ "$STATUS" -eq 2 ] && as_before capability 'it holds the same bytes as the file, but git still reports it changed: see git status -- guard.php before deleting it' && ! has 'not needed' && echo 0 || echo 1 )"
git reset -q -- guard.php
reset26
# Removed from the index alone: the work tree matches it (the file is now
# untracked), and only `git diff --cached` sees the change.
reset
printf '{"file": "guard.php", "test_cmd": "git rm -q --cached guard.php; exit 1", "mutations": [%s]}\n' "$COVERED" > drift-cached.json
OUT="$(PATH="$W/killcp:$PATH" python3 -B "$SCRIPT" drift-cached.json 2>&1)"; STATUS=$?
check "killed after its restore, removed from the index: says git reports it in the index, not that the copy is not needed" "$( [ "$STATUS" -eq 2 ] && as_before capability 'it holds the same bytes as the file, but git still reports it changed in the index: see git status -- guard.php before deleting it' && ! has 'not needed' && echo 0 || echo 1 )"
git reset -q -- guard.php
reset26
# A file git does not track (allow_dirty): only its mode before the entry
# tells, and git has nothing to say.
reset; printf '%s\n' '<?php' "echo 'current_user_can';" > loose.php; chmod 644 loose.php
printf '{"file": "loose.php", "test_cmd": "chmod 755 loose.php; exit 1", "allow_dirty": true, "mutations": [%s]}\n' \
	'{"name": "loose", "replace": ["current_user_can", "x"]}' > drift-loose.json
OUT="$(PATH="$W/killcp:$PATH" python3 -B "$SCRIPT" drift-loose.json 2>&1)"; STATUS=$?
check_mode "killed after its restore, a file git does not track: names the mode change" "$( [ "$STATUS" -eq 2 ] && has 'loose.php is as before "loose", but mutate-check.sh ended without removing its pre-run copy (named above); it holds the same bytes as the file, but its mode changed from 644 to 755: see git status -- loose.php before deleting it.' && echo 0 || echo 1 )"
rm -f loose.php
reset26
# The git check reads the name literally: as a pathspec, "[ab].php" would also
# match a.php, which has uncommitted changes of its own.
reset; printf '%s\n' '<?php' "echo 'current_user_can';" > '[ab].php'; printf '%s\n' '<?php' > a.php
git add -- '[ab].php' a.php && git commit -q -m glob-names && echo '// uncommitted' >> a.php
printf '{"file": "[ab].php", "test_cmd": "exit 1", "mutations": [%s]}\n' '{"name": "glob", "replace": ["current_user_can", "x"]}' > drift-glob.json
OUT="$(PATH="$W/killcp:$PATH" python3 -B "$SCRIPT" drift-glob.json 2>&1)"; STATUS=$?
check "killed after its restore, a name with glob characters: git is asked about that file alone" "$( [ "$STATUS" -eq 2 ] && has '[ab].php is as before "glob", but mutate-check.sh ended without removing its pre-run copy (named above); it is not needed: delete its temporary directory' && echo 0 || echo 1 )"
git checkout -q -- a.php
reset26
# Killed during the test: the batch writes the bytes back, and the mode stays.
reset; chmod 644 guard.php
printf '{"file": "guard.php", "test_cmd": "chmod 755 guard.php; kill -KILL $PPID", "mutations": [%s]}\n' "$COVERED" > drift-killed.json
OUT="$(PATH="$W/mk26:$PATH" python3 -B "$SCRIPT" drift-killed.json 2>&1)"; STATUS=$?
check "killed, written back, the mode changed: says so, not that the copy is not needed" "$( [ "$STATUS" -eq 2 ] && has "guard.php was not as before \"capability\" after it ran$KILL9; wrote back the copy taken before it, but its mode changed from 644 to 755; git still reports it changed: see git status -- guard.php before deleting the pre-run copy mutate-check.sh left (named above; it holds the bytes written back). Stopping." && ! has 'not needed' && echo 0 || echo 1 )"
reset26

# ---- 34. no "test_cmd" but $MUTATE_CHECK_TEST_CMD set: mutate-check.sh takes it
#      (issue #12: the batch refused the entry with no "test_cmd")
reset
OUT="$(MUTATE_CHECK_TEST_CMD=./runner.sh python3 -B "$SCRIPT" notest.json 2>&1)"; STATUS=$?
check "MUTATE_CHECK_TEST_CMD: an entry without test_cmd runs with it" "$( [ "$STATUS" -eq 0 ] && has 'CAUGHT      capability' && [ "$(runs)" -eq 1 ] && clean_tree && echo 0 || echo 1 )"

# ---- 35. SIGHUP to the process group (a closed terminal): the batch waits for
#      mutate-check.sh to restore the file, then stops with 129. It used to end
#      at once, with 129 and nothing said (issue #12).
reset
python3 "$W/start.py" --group \
	python3 -B "$SCRIPT" slow.json > hup.out 2>&1 &
PID=$!
for _ in $(seq 1 100); do [ -f started.txt ] && break; sleep 0.1; done
if [ -f started.txt ]; then
	kill -HUP -- "-$PID" 2>/dev/null
	wait "$PID"; STATUS=$?
	OUT="$(cat hup.out)"
	check "sighup: exits 129, says it stopped the running entry" "$( [ "$STATUS" -eq 129 ] && has 'STOPPED     capability: interrupted (the file is as before)' && has 'mutate-batch.py: interrupted; no further entry starts.' && echo 0 || echo 1 )"
	check "sighup: the file is restored, the next entry does not start" "$(clean_tree && [ "$(grep -c . started.txt)" -eq 1 ] && echo 0 || echo 1 )"
else
	kill -KILL -- "-$PID" 2>/dev/null
	bad "sighup: the slow entry did not start"
fi
# A signal ignored when the batch starts stays ignored, for it and for
# mutate-check.sh and its tests: SIGHUP under nohup (closing the terminal stops
# none of them), SIGINT for a job a script starts with "&" (issue #40: a
# handler set over INT and TERM stopped the batch all the same).
printf '{"file": "guard.php", "test_cmd": "echo started >> started.txt; sleep 1; exit 1", "mutations": [%s, %s]}\n' \
	'{"name": "capability", "replace": ["current_user_can", "__return_true"]}' "$BLOCK" > ignored.json
for sig in HUP INT TERM; do
	reset
	python3 "$W/start.py" --group --ignore "SIG$sig" python3 -B "$SCRIPT" ignored.json > ignored.out 2>&1 &
	PID=$!
	for _ in $(seq 1 100); do [ -f started.txt ] && break; sleep 0.1; done
	if [ -f started.txt ]; then
		kill -"$sig" -- "-$PID" 2>/dev/null
		wait "$PID"; STATUS=$?
		OUT="$(cat ignored.out)"
		check "SIG$sig ignored from the start: every entry runs to its verdict" "$( [ "$STATUS" -eq 0 ] && has '2 of 2 entries: 2 CAUGHT' && ! has 'STOPPED' && ! has 'interrupted' && [ "$(grep -c . started.txt)" -eq 2 ] && clean_tree && echo 0 || echo 1 )"
	else
		kill -KILL -- "-$PID" 2>/dev/null
		bad "SIG$sig ignored from the start: the entry did not start"
	fi
done

# ---- 36. SIGTERM to the batch alone while a slow entry runs: still running 2
#      seconds later, the entry is named on stderr with how to stop it sooner
#      (issue #12: nothing said how long the batch would wait). The command
#      line it prints, run as it stands, stops the entry: STOPPED, the file
#      restored, exit 143. The test command starts two runners side by side, so
#      they are not mutate-check.sh's children but those of the bash between
#      them: the line used to stop that bash alone, and the runners went on
#      (issue #40). mutate-check.sh comes first in what it signals: tests that
#      end before its own TERM arrives would read as failed (CAUGHT).
cat > slow36.sh <<'EOF'
#!/usr/bin/env bash
echo $$ >> runner36.pid
echo started >> started.txt
i=0
while [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
exit 0
EOF
chmod +x slow36.sh
reset; rm -f runner36.pid
printf '{"file": "guard.php", "test_cmd": "./slow36.sh & ./slow36.sh & wait; exit 1", "mutations": [%s, %s]}\n' "$COVERED" "$BLOCK" > slow36.json
python3 "$W/start.py" --group python3 -B "$SCRIPT" slow36.json > wait.out 2>&1 &
PID=$!
started36() { [ "$(grep -c . started.txt 2>/dev/null)" = 2 ]; }
for _ in $(seq 1 100); do started36 && break; sleep 0.1; done
if started36; then
	RUNNERS36="$(sort runner36.pid)"
	# Not kill -0: it succeeds for a zombie too, and a runner whose bash ended
	# first stays one in a container whose PID 1 reaps no orphans. Not ps -p
	# either: BusyBox ps has none, and read as "not running" (issue #98).
	alive36() {
		local pid all
		all="$(ps -A -o pid= -o stat=)"
		for pid in $RUNNERS36; do
			case "$(awk -v pid="$pid" '$1 == pid { print $2 }' <<<"$all")" in ''|*Z*) ;; *) return 0 ;; esac
		done
		return 1
	}
	alive36; ALIVE36=$? # before the line runs: the check after it can fail
	kill -TERM "$PID"
	CHILD36=""
	STOP36=""
	for _ in $(seq 1 60); do
		CHILD36="$(sed -n 's/^mutate-batch\.py: "capability" is still running (mutate-check\.sh, pid \([0-9]*\), for [0-9]*s); the batch waits until its tests end, then stops\. .*/\1/p' wait.out)"
		STOP36="$(sed -n '/ is still running (mutate-check\.sh, pid /{n;p;}' wait.out)"
		[ -n "$CHILD36" ] && [ -n "$STOP36" ] && break
		sleep 0.1
	done
	case "$STOP36" in
		"kill -TERM "*"=$CHILD36;"*)
			ok "sigterm alone, slow entry: names it, with a command line of its own for its pid"
			PIDS36="$(bash -c "printf '%s\n' ${STOP36#kill -TERM }")"
			check "sigterm alone, slow entry: the line signals mutate-check.sh first, and both runners" "$( [ "$(head -n 1 <<<"$PIDS36")" = "$CHILD36" ] && [ "$(grep -xF -e "$RUNNERS36" <<<"$PIDS36" | sort)" = "$RUNNERS36" ] && echo 0 || echo 1 )"
			bash -c "$STOP36" 2>/dev/null
			wait "$PID"; STATUS=$?
			OUT="$(cat wait.out)"
			check "sigterm alone, slow entry: the line stops it, STOPPED, the file restored, exit 143" "$( [ "$STATUS" -eq 143 ] && has 'STOPPED     capability: interrupted (the file is as before)' && has '1 of 2 entries: 1 STOPPED' && clean_tree && started36 && echo 0 || echo 1 )"
			for _ in $(seq 1 20); do alive36 || break; sleep 0.1; done
			check "sigterm alone, slow entry: the line stops both runners under the test command's bash too" "$( [ "$ALIVE36" -eq 0 ] && ! alive36 && echo 0 || echo 1 )"
			;;
		*)
			bad "sigterm alone, slow entry: names it, with a command line of its own for its pid"
			;;
	esac
	kill -KILL -- "-$PID" 2>/dev/null; wait "$PID" 2>/dev/null
	git checkout -q -- guard.php
else
	kill -KILL -- "-$PID" 2>/dev/null
	bad "sigterm alone, slow entry: the slow entry did not start"
fi

# With TERM ignored when the batch started, mutate-check.sh and its tests ignore
# it too, and the line sent nothing else: the tests ran to their end (issue #98).
# It sends the first of TERM, HUP and INT that was not ignored. slow.sh runs for
# 10 seconds and passes: stopped, the entry is STOPPED, and well before that.
# INT is sent again while the batch runs, as its message says to: a shell whose
# command had just ended goes on after one.
for ignored in SIGTERM:HUP:HUP:129 SIGTERM,SIGHUP:INT:INT:130 SIGHUP:INT:TERM:130; do
	IFS=: read -r IGN36 SENT36 LINE36 CODE36 <<<"$ignored"
	reset
	python3 "$W/start.py" --group --ignore "$IGN36" python3 -B "$SCRIPT" slow.json > ign36.out 2>&1 &
	PID=$!
	for _ in $(seq 1 100); do [ -f started.txt ] && break; sleep 0.1; done
	T36=$SECONDS
	kill -"$SENT36" "$PID" 2>/dev/null
	STOP36=""
	for _ in $(seq 1 60); do
		STOP36="$(sed -n '/ is still running (mutate-check\.sh, pid /{n;p;}' ign36.out)"
		[ -n "$STOP36" ] && break
		sleep 0.1
	done
	bash -c "${STOP36:-false}" 2>/dev/null
	AGAIN36=1
	if [ "$LINE36" = INT ]; then
		while sleep 0.5; kill -0 "$PID" 2>/dev/null && [ $((SECONDS - T36)) -lt 8 ]; do
			bash -c "${STOP36:-false}" 2>/dev/null
		done
	fi
	wait "$PID"; STATUS=$?
	T36=$((SECONDS - T36))
	OUT="$(cat ign36.out)"
	if has 'if the entry goes on, run the line again'; then AGAIN36=0; fi
	if [ "$LINE36" != INT ]; then AGAIN36=$((1 - AGAIN36)); fi
	check "$IGN36 ignored from the start: says to run the line again only when it sends INT" "$AGAIN36"
	check "$IGN36 ignored from the start, SIG$SENT36 to the batch alone: the line sends $LINE36 and stops the entry" "$( [ "${STOP36#"kill -$LINE36 "}" != "$STOP36" ] && has "run the next line ($LINE36 to mutate-check.sh, " && [ "$STATUS" -eq "$CODE36" ] && has 'STOPPED     capability: interrupted (the file is as before)' && [ "$T36" -lt 8 ] && clean_tree && echo 0 || echo 1 )"
	kill -KILL -- "-$PID" 2>/dev/null
	git checkout -q -- guard.php
done

# ---- 36b. a signal reaches the batch while an entry leaves its file changed: the
#      file is written back, and the exit status is 2, not that of the signal
#      (issue #98: untested).
cat > leaky-signal-check.sh <<'EOF'
#!/usr/bin/env bash
echo "// mutated" >> guard.php
kill -TERM "$PPID"
echo "CAUGHT: the tests failed with the guard broken."
exit 0
EOF
chmod +x leaky-signal-check.sh
reset; write leaky-signal.json "$COVERED" "$BLOCK"
OUT="$(MUTATE_BATCH_CHECK="$PWD/leaky-signal-check.sh" batch leaky-signal.json)"; STATUS=$?
check "a signal, and the file written back: exits 2, not 143" "$( [ "$STATUS" -eq 2 ] && has 'interrupted; no further entry starts.' && has 'guard.php was not as before "capability" after it ran; wrote back the copy taken before it' && has '1 of 2 entries: 1 ERROR' && clean_tree && echo 0 || echo 1 )"
git checkout -q -- guard.php

# ---- 36c. only the file's mode changes after mutate-check.sh's verdict: it ends
#      with 2 (issue #98: with 0, and the entry was CAUGHT with nothing said).
mkdir -p "$W/late36"
printf '#!/bin/sh\n[ "$1" = -20 ] && chmod 755 guard.php\nexec "%s" "$@"\n' "$(command -v head)" > "$W/late36/head"
chmod +x "$W/late36/head"
reset; write late-mode.json "$COVERED"
OUT="$(PATH="$W/late36:$PATH" batch late-mode.json)"; STATUS=$?
check "the mode changes after the verdict: an ERROR with the RESTORE FAILED line, exit 2" "$( [ "$STATUS" -eq 2 ] && has 'ERROR       capability: mutate-check.sh: RESTORE FAILED — the bytes of guard.php are back' && echo 0 || echo 1 )"
chmod 644 guard.php

# ---- 37. names: one line each, and no two alike (issue #12: a line break split
#      the one line per entry, and two entries of one name could not be told
#      apart). A name made from OLD counts too.
reset
write dup.json "$COVERED" '{"name": "capability", "replace": ["'"'"'secret'"'"'", "x"]}'
check "wrong file: a name used twice exits 2" "$(wrong dup.json 'mutation 2: the name "capability" is also the name of mutation 1' && echo 0 || echo 1)"
write dup-made.json '{"replace": ["current_user_can", "x"]}' '{"name": "#1 current_user_can", "replace": ["'"'"'secret'"'"'", "x"]}'
check "wrong file: a name that is another entry's made-up name exits 2" "$(wrong dup-made.json 'mutation 2: the name "#1 current_user_can" is also the name of mutation 1' && echo 0 || echo 1)"
write newline.json '{"name": "two\nlines", "replace": ["current_user_can", "x"]}'
check "wrong file: a name with a line break exits 2" "$(wrong newline.json 'mutation 1: "name" is one line' && echo 0 || echo 1)"
check "wrong file: none of the names ran a test" "$( [ "$(runs)" -eq 0 ] && echo 0 || echo 1 )"

# ---- 38. the usage (issue #12: untested): --help, a name made from a long OLD,
#      no mutate-check.sh, and two mutations files
OUT="$(batch --help)"; STATUS=$?
check "help: prints the docstring, exits 0" "$( [ "$STATUS" -eq 0 ] && has 'mutate-batch.py — run mutate-check.sh over a list of mutations.' && has 'Exit status:' && echo 0 || echo 1 )"
reset
printf '{"file": "guard.php", "mutations": [%s]}\n' '{"replace": ["\treturn array_filter( $ids, '"'"'current_user_can'"'"' );\n}\nfunction hidden() {\n", "x"]}' > long.json
OUT="$(batch long.json --dry-run)"; STATUS=$?
check "a name made from a long OLD: 50 characters of it, then ..." "$( [ "$STATUS" -eq 0 ] && has "APPLIES     #1 return array_filter( \$ids, 'current_user_can' ); }..." && echo 0 || echo 1 )"
OUT="$(MUTATE_BATCH_CHECK="$W/no-such-dir/mutate-check.sh" python3 -B "$SCRIPT" long.json 2>&1)"; STATUS=$?
check "no mutate-check.sh: exits 2, says where it looked" "$( [ "$STATUS" -eq 2 ] && has "mutate-batch.py: mutate-check.sh is not at $W/no-such-dir/mutate-check.sh" && ! has ' entries: ' && echo 0 || echo 1 )"
OUT="$(batch long.json long.json)"; STATUS=$?
check "two mutations files: the usage, exits 2" "$( [ "$STATUS" -eq 2 ] && has 'mutate-batch.py: usage: mutate-batch.py <mutations.json> [--dry-run] [--verbose]' && ! has ' entries: ' && echo 0 || echo 1 )"

# ---- 39. run() waits for mutate-check.sh even when reading its output fails
#      (issue #12: untested): communicate-raises.py makes the first read raise
#      while the stand-in still holds the file mutated (it puts it back a
#      second later). Compared before it ended, the file would be written back
#      and the batch stopped; waited for, it is as before, the entry an ERROR,
#      and the next one runs.
cat > slow-restore-check.sh <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
	case "$1" in
		--file) file="$2"; shift ;;
	esac
	shift
done
cp "$file" slow-restore.bak
echo "// mutated" >> "$file"
sleep 1
cp slow-restore.bak "$file" && rm -f slow-restore.bak
exit 0
EOF
chmod +x slow-restore-check.sh
cat > communicate-raises.py <<'EOF'
import importlib.util
import subprocess
import sys

spec = importlib.util.spec_from_file_location('mutate_batch', sys.argv[1])
batch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(batch)
real_communicate = subprocess.Popen.communicate
calls = []


def communicate(self, *args, **kwargs):
    calls.append(1)
    if len(calls) == 1:
        raise RuntimeError('reading failed')
    return real_communicate(self, *args, **kwargs)


subprocess.Popen.communicate = communicate
sys.exit(batch.main(sys.argv[2:]))
EOF
reset; write wait-child.json "$COVERED" "$BLOCK"
OUT="$(MUTATE_BATCH_CHECK="$PWD/slow-restore-check.sh" python3 -B communicate-raises.py "$SCRIPT" wait-child.json 2>&1)"; STATUS=$?
check "reading fails: waits for the child, an ERROR, nothing written back" "$( [ "$STATUS" -eq 2 ] && has 'ERROR       capability: mutate-batch.py failed on it: RuntimeError: reading failed' && ! has 'was not as before' && echo 0 || echo 1 )"
check "reading fails: the next entry runs, the file as before" "$(has 'CAUGHT      empty block' && clean_tree && [ ! -e slow-restore.bak ] && echo 0 || echo 1 )"

# ---- 40. a file with lone CR line ends (classic Mac): an OLD written with \n is
#      found in it (as_read reads a lone \r as \n, issue #12: untested), and the
#      file keeps its CR line ends while the tests run.
reset
printf '<?php\rfunction early( $a ) {\r\tif ( $a ) {\r\t\treturn;\r\t}\r\techo $a;\r}\r' > cr.php
git add cr.php && git commit -q -m cr
cp cr.php "$W/cr.orig"
printf '<?php\rfunction early( $a ) {\r\techo $a;\r}\r' > "$W/cr.expected"
printf '{"file": "cr.php", "test_cmd": "cp cr.php %s; exit 1", "mutations": [%s]}\n' "'$W/cr-during'" \
	'{"name": "cr early return", "replace": ["\tif ( $a ) {\n\t\treturn;\n\t}\n", ""]}' > cr.json
OUT="$(batch cr.json)"; STATUS=$?
check "lone CR: an OLD written with \\n applies" "$( [ "$STATUS" -eq 0 ] && has 'CAUGHT      cr early return' && echo 0 || echo 1 )"
check "lone CR: the file keeps CR line ends while the tests run, restored byte for byte" "$(cmp -s "$W/cr-during" "$W/cr.expected" && cmp -s cr.php "$W/cr.orig" && echo 0 || echo 1 )"

# ---- 41. a failure header that starts with a terminal escape (issue #66):
#      Playwright's line reporter writes "ESC[1A ESC[2K" before each failure.
#      mutate-check.sh read the header as no header at all, and the entry was
#      NOT CAUGHT (NOT CAUGHT BY THE NAMED TEST).
reset
cat > line41.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
printf '\033[1A\033[2K[1/2] [chromium] › a.spec.ts:3:5 › guard › named test\n'
printf '\033[1A\033[2K  1) [chromium] › a.spec.ts:3:5 › guard › named test ─────\n'
exit 1
EOF
chmod +x line41.sh
printf '{"file": "guard.php", "test_cmd": "./line41.sh", "mutations": [%s]}\n' \
	'{"name": "escaped header", "replace": ["current_user_can", "__return_true"], "expect": "named test"}' > line41.json
OUT="$(batch line41.json)"; STATUS=$?
check "escaped header: the entry is CAUGHT" "$( [ "$STATUS" -eq 0 ] && has 'CAUGHT      escaped header' && has '1 of 1 entries: 1 CAUGHT' && echo 0 || echo 1 )"
check "escaped header: the file is restored" "$(clean_tree && echo 0 || echo 1)"

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
