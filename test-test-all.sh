#!/usr/bin/env bash
# Scenario tests for test-all.sh in throwaway repositories with fake suites (no network).
# Usage: bash test-test-all.sh [path/to/test-all.sh]
# The script runs under the bash that runs this test: `/bin/bash test-test-all.sh` checks bash 3.2.
# A fake mktemp comes first in PATH: the work directory of the script is a fixed path in the scratch
# directory, checked after every run.
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/test-all.sh}"
[ -f "$SCRIPT" ] || { echo "no such file: $SCRIPT" >&2; exit 2; }
SCRIPT="$(cd "$(dirname "$SCRIPT")" && pwd)/$(basename "$SCRIPT")"
W="$(mktemp -d)"
W="$(cd -P "$W" && pwd -P)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

# Git in the scratch repositories ignores the user's configuration (signing, hooks, default branch).
export GIT_CONFIG_GLOBAL="$W/gitconfig"
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
: >"$GIT_CONFIG_GLOBAL"
# test-all.sh may be what runs this test.
unset TEST_ALL_TOP PYTHON TEST_BASH

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; LC_ALL=C awk '{ print "         | " $0 }' <<<"$OUT"; }
# expect NAME CMD...: CMD succeeds.
expect() {
	local name="$1"
	shift
	if "$@"; then ok "$name"; else bad "$name"; fi
}
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the writer with
# SIGPIPE, and a match reads as none. LC_ALL=C: the output may hold bytes that are not UTF-8.
has() { LC_ALL=C grep -qF -- "$1" <<<"$OUT"; }
has_line() { LC_ALL=C grep -qxF -- "$1" <<<"$OUT"; }
has_re() { LC_ALL=C grep -qE -- "$1" <<<"$OUT"; }
# lacks TEXT: the run printed its first line, and no line has TEXT.
lacks() { has "test-all.sh: " && ! has "$1"; }
exited() { [ "$RC" -eq "$1" ]; }
# ran NAME...: exactly these suites ran (once each, by the log that every fake suite writes).
ran() {
	local want
	want="$(printf '%s\n' "$@" | LC_ALL=C sort)"
	[ "$(LC_ALL=C sort "$RAN")" = "$want" ]
}
nothing_ran() { [ ! -s "$RAN" ]; }
# before A B: the line with A comes before the line with B.
before() {
	local a b
	a="$(LC_ALL=C grep -nF -m1 -- "$1" <<<"$OUT")" || return 1
	b="$(LC_ALL=C grep -nF -m1 -- "$2" <<<"$OUT")" || return 1
	[ "${a%%:*}" -lt "${b%%:*}" ]
}
# cleaned: the work directory was made in this run, and it is gone.
cleaned() { [ -s "$W/mktemp.log" ] && [ ! -e "$TMP_DIR" ]; }

FAKEBIN="$W/bin"
mkdir -p "$FAKEBIN" "$W/tmp"
export RAN="$W/ran" SLOTS="$W/slots" MARKS="$W/marks" MKTEMP_LOG="$W/mktemp.log"
# Matches the clean-up guard of the script (it removes only */test-all.*).
export TMP_DIR="$W/tmp/test-all.fixed"
cat >"$FAKEBIN/mktemp" <<'EOS'
#!/usr/bin/env bash
echo ran >>"$MKTEMP_LOG"
[ -z "${FAKE_MKTEMP_FAIL:-}" ] || exit 1
mkdir "$TMP_DIR" && printf '%s\n' "$TMP_DIR"
EOS
chmod +x "$FAKEBIN/mktemp"

# repo NAME: a new repository, and the current directory in it.
repo() {
	R="$W/$1"
	mkdir -p "$R/skills"
	cd "$R" || exit 2
	git init -q .
}
commit() { git add -A && git commit -qm "$1"; }
# suite PATH: a fake suite; stdin is what it does after it has logged that it ran.
suite() {
	mkdir -p "$(dirname "$1")"
	{
		echo '#!/usr/bin/env bash'
		echo "echo '$1' >>\"\$RAN\""
		cat
	} >"$1"
}
# good PATH N: a fake suite with N checks that pass.
good() {
	suite "$1" <<EOS
for n in \$(seq 1 $2); do echo "  ok   - check \$n"; done
echo
echo "passed: $2, failed: 0"
EOS
}
# run ARGS...: run the script in the current directory. A scenario that needs suites to run at the same
# time, or a failed one to run again, passes --jobs: the default is 1 on a machine with few CPUs.
run() {
	rm -rf "$TMP_DIR" "$SLOTS" "$MARKS"
	mkdir -p "$SLOTS" "$MARKS"
	: >"$RAN"
	: >"$MKTEMP_LOG"
	RC=0
	OUT="$(PATH="$FAKEBIN:$PATH" "$BASH" "$SCRIPT" "$@" 2>&1)" || RC=$?
}

echo "== every suite passes: the four forms of the result line, both forms of the ok line"
repo forms
good test-top.sh 2
suite skills/alpha/scripts/test-commas.sh <<'EOS'
echo "  ok   - one"; echo "  ok   - two"; echo "  ok   - three"
echo "passed: 3, failed: 0"
EOS
suite skills/alpha/scripts/test-spaces.sh <<'EOS'
echo "  ok   - one"; echo "  ok   - two"; echo "  ok   - three"; echo "  ok   - four"
echo "passed: 4  failed: 0"
EOS
suite skills/beta/scripts/test-words.sh <<'EOS'
echo "  ok - one"; echo "  ok - two"; echo "  ok - three"; echo "  ok - four"; echo "  ok - five"
echo "5 passed, 0 failed"
EOS
suite skills/beta/scripts/test-equals.sh <<'EOS'
echo "  ok   - one"
echo "passed=1 failed=0"
EOS
suite skills/beta/scripts/helper.sh <<<'exit 1'
suite skills/beta/test-not-here.sh <<<'exit 1'
commit first
run
expect "all pass: exit 0" exited 0
expect "all pass: every suite ran once, and nothing else" ran test-top.sh \
	skills/alpha/scripts/test-commas.sh skills/alpha/scripts/test-spaces.sh \
	skills/beta/scripts/test-words.sh skills/beta/scripts/test-equals.sh
expect "form: passed: N, failed: M" has_re '^PASS  skills/alpha/scripts/test-commas\.sh  passed=3 failed=0  [0-9]+s$'
expect "form: passed: N  failed: M" has_re '^PASS  skills/alpha/scripts/test-spaces\.sh  passed=4 failed=0  [0-9]+s$'
expect "form: N passed, M failed" has_re '^PASS  skills/beta/scripts/test-words\.sh  passed=5 failed=0  [0-9]+s$'
expect "form: passed=N failed=M" has_re '^PASS  skills/beta/scripts/test-equals\.sh  passed=1 failed=0  [0-9]+s$'
expect "all pass: the totals" has_re '^runs: 5 passed, 0 failed; checks: 15 passed; skip lines: 0; [0-9]+s$'
expect "all pass: the commit, clean" has_line "commit: $(git rev-parse HEAD) (no uncommitted changes)"
expect "all pass: no warning of a change" lacks "WARNING"
expect "all pass: work directory removed" cleaned
cd skills/alpha || exit 2
run
expect "from a subdirectory: the whole tree" has_re '^runs: 5 passed, 0 failed'
cd "$R" || exit 2

echo "== what makes a suite fail"
repo reasons
good skills/a/scripts/test-good.sh 1
suite skills/a/scripts/test-subshell.sh <<'EOS'
echo "  ok   - one"; echo "  ok   - two"; echo "  ok   - lost in a subshell"
echo "passed: 2, failed: 0"
EOS
suite skills/a/scripts/test-lost-fail.sh <<'EOS'
echo "  ok   - one"; echo "  FAIL - lost in a subshell"
echo "passed: 1, failed: 0"
EOS
suite skills/a/scripts/test-nul.sh <<'EOS'
printf '\000  FAIL - after a NUL byte\n'
echo "  ok   - one"
echo "passed: 1, failed: 0"
EOS
suite skills/a/scripts/test-no-result.sh <<<'echo "  ok   - one"'
suite skills/a/scripts/test-exit.sh <<'EOS'
echo "  ok   - one"
echo "passed: 1, failed: 0"
exit 3
EOS
suite skills/a/scripts/test-failed.sh <<'EOS'
echo "  ok   - one"; echo "  FAIL - two"
echo "passed: 1, failed: 1"
EOS
suite skills/a/scripts/test-nothing.sh <<<'echo "passed: 0, failed: 0"'
suite skills/a/scripts/test-whole.sh <<'EOS'
echo "test-whole.sh: SKIPPED, not passed: php is not installed"
exit 77
EOS
suite skills/a/scripts/test-tail.sh <<'EOS'
echo "  ok   - one"
echo "passed: 1, failed: 0 (more)"
echo "  passed: 1, failed: 0"
EOS
suite skills/a/scripts/test-two-results.sh <<'EOS'
echo "passed: 9, failed: 9"
echo "  ok   - one"
echo "passed: 1, failed: 0"
EOS
suite skills/a/scripts/test-quoted.sh <<'EOS'
echo "  ok   - the output says"
echo "         |   ok   - not a check of this suite"
echo "         |   FAIL - not a check of this suite"
echo "passed: 1, failed: 0"
EOS
suite skills/a/scripts/test-bytes.sh <<'EOS'
printf '  ok   - nul \000 and \377\376 bytes\n'
printf 'passed: 1, failed: 0\n'
EOS
commit first
run --jobs 4
why() { LC_ALL=C grep -qE -- "^FAIL  skills/a/scripts/$1\.sh  .*  <- $2\$" <<<"$OUT"; }
passed() { LC_ALL=C grep -qE -- "^PASS  skills/a/scripts/$1\.sh  passed=1 failed=0  [0-9]+s\$" <<<"$OUT"; }
expect "reasons: exit 1" exited 1
expect "ok lines more than passed" why test-subshell '3 ok lines, but passed is 2'
expect "FAIL line with failed: 0 and exit 0" why test-lost-fail '1 FAIL lines, but failed is 0'
expect "FAIL line after a NUL byte" why test-nul '1 FAIL lines, but failed is 0'
expect "no result line" why test-no-result 'no result line'
expect "exit status with good counts" why test-exit 'exit 3'
expect "failed is not 0 with exit 0" why test-failed 'failed is 1'
expect "no check passed" why test-nothing 'no check passed'
expect "whole suite skipped" why test-whole 'the whole suite was skipped \(exit 77\)'
expect "more on the line: not a result line" why test-tail 'no result line'
expect "the last result line counts" passed test-two-results
expect "lines that quote another output are not counted" passed test-quoted
expect "NUL and bytes that are not UTF-8" passed test-bytes
expect "a good suite next to them passes" passed test-good
expect "reasons: the totals" has_re '^runs: 4 passed, 9 failed; '
expect "reasons: named again at the end" has_line 'FAILED: skills/a/scripts/test-exit.sh: exit 3 (failed again alone)'
expect "reasons: the output of a failed suite" has_line '    |   FAIL - lost in a subshell'
expect "reasons: not the output of one that passed" lacks 'not a check of this suite'

echo "== skipped checks are listed, and do not fail"
repo skips
suite skills/a/scripts/test-skip.sh <<'EOS'
echo "  ok   - one"
echo "  skip - pixel tests (no Pillow)"
echo "  (skipped: no ffmpeg)"
echo "  skipped lines in a sentence of the suite: no"
echo "passed: 1, failed: 0"
EOS
good skills/a/scripts/test-zz.sh 1
commit first
run
expect "skip: exit 0" exited 0
expect "skip: the reason" has_line '        skip - pixel tests (no Pillow)'
expect "skip: the form in brackets" has_line '        (skipped: no ffmpeg)'
expect "skip: counted" has_re 'checks: 2 passed; skip lines: 3; '

echo "== names of skills"
repo names
good test-top.sh 1
good skills/alpha/scripts/test-a.sh 1
good skills/alpha/scripts/test-b.sh 1
good skills/beta/scripts/test-c.sh 1
mkdir -p skills/bare && echo x >skills/bare/SKILL.md
commit first
run beta
expect "one name: exit 0" exited 0
expect "one name: only its suites" ran skills/beta/scripts/test-c.sh
run alpha/ -- alpha beta
expect "names: a trailing slash, a name twice, --" ran skills/alpha/scripts/test-a.sh \
	skills/alpha/scripts/test-b.sh skills/beta/scripts/test-c.sh
good skills/.dotted/scripts/test-d.sh 1
run .dotted
expect "a name that starts with a dot" ran skills/.dotted/scripts/test-d.sh
run
expect "every suite: also of a name that starts with a dot" ran skills/.dotted/scripts/test-d.sh \
	skills/alpha/scripts/test-a.sh skills/alpha/scripts/test-b.sh skills/beta/scripts/test-c.sh test-top.sh
rm -r skills/.dotted
ln -s alpha skills/linked
mkdir skills/inside && ln -s ../alpha/scripts skills/inside/scripts
# refused NAME REASON: exit 2 with the reason, and no suite ran, not even those of a good name.
refused() {
	run beta "$1"
	exited 2 && has "  '$1': $2" && nothing_ran
}
expect "name in another case" refused Alpha 'no such directory in skills/ (names are case-sensitive)'
expect "name that is not there" refused gamma 'no such directory in skills/ (names are case-sensitive)'
expect "name that is a link" refused linked 'a symbolic link'
expect "name whose scripts/ is a link" refused inside 'a symbolic link, or its scripts/ is one'
expect "name with a slash" refused alpha/scripts 'not the name of a directory'
expect "name .." refused .. 'not the name of a directory'
expect "empty name" refused '' 'not the name of a directory'
expect "skill without a suite" refused bare 'no scripts/test-*.sh in it'
run
expect "every suite, with a linked scripts/: exit 2" exited 2
expect "every suite, with a linked scripts/: named" has 'skills/inside or its scripts/ is a symbolic link'
rm skills/inside/scripts
run
expect "every suite, with a linked skill: exit 2" exited 2
expect "every suite, with a linked skill: named" has 'skills/linked or its scripts/ is a symbolic link'
expect "every suite, with a linked skill: nothing ran" nothing_ran

echo "== usage errors"
usage_error() {
	local text="$1"
	shift
	run "$@"
	exited 2 && has "$text" && nothing_ran
}
rm skills/linked
expect "unknown option" usage_error 'unknown option: --nope' --nope
expect "--jobs 0" usage_error '--jobs needs a number' --jobs 0
expect "--jobs x" usage_error '--jobs needs a number' --jobs 2x
expect "--jobs without a value" usage_error '--jobs needs a value' --jobs
expect "--matrix with --bash" usage_error '--matrix chooses the interpreters itself' --matrix --bash /bin/bash
expect "--bash that is not there" usage_error '--bash: not a program' --bash "$W/none"
expect "--bash that is no bash" usage_error 'not a bash?' --bash /bin/cat
expect "--python that is no python" usage_error 'not a python3?' --python /bin/cat
expect "a usage error leaves no work directory" cleaned
run --help
expect "--help: exit 0 and the usage" has_line '# Exit status:'
no_code() { ! has 'set -euo'; }
expect "--help: stops at the end of the comment" no_code
mkdir "$W/empty" && cd "$W/empty" && git init -q . && git commit -q --allow-empty -m first
expect "no suite at all" usage_error 'no test-*.sh at the top or in skills/*/scripts/'
mkdir "$W/nogit" && cd "$W/nogit" || exit 2
expect "not in a git working tree" usage_error 'not in a git working tree'

echo "== suites at the same time"
repo parallel
for n in 1 2 3 4 5 6; do
	suite "skills/p/scripts/test-$n.sh" <<'EOS'
me="$SLOTS/$$"
: >"$me"
ls "$SLOTS" | wc -l >>"$MARKS/seen"
sleep 0.6
rm "$me"
echo "  ok   - one"
echo "passed: 1, failed: 0"
EOS
done
commit first
most() { LC_ALL=C sort -n "$MARKS/seen" | tail -1 | tr -d ' '; }
most_is() { [ "$(most)" = "$1" ]; }
run --jobs 3
expect "--jobs 3: all pass" has_re '^runs: 6 passed, 0 failed'
expect "--jobs 3: three at the same time, never more" most_is 3
run --jobs 1
expect "--jobs 1: one at a time" most_is 1

# default_jobs CPUS N: with CPUS processors, the default is N.
default_jobs() {
	printf '#!/bin/sh\necho %s\n' "$1" >"$FAKEBIN/getconf"
	chmod +x "$FAKEBIN/getconf"
	run
	rm "$FAKEBIN/getconf"
	has_line "  6 suites, 6 runs, up to $2 at the same time"
}
expect "1 CPU: one at a time" default_jobs 1 1
expect "6 CPUs: 4 at the same time" default_jobs 6 4
expect "64 CPUs: 8 at the same time" default_jobs 64 8
expect "an unknown number of CPUs: one at a time" default_jobs undefined 1

echo "== the report is in the order of the names"
repo order
suite skills/o/scripts/test-1.sh <<'EOS'
sleep 1; echo "  ok   - one"; echo "passed: 1, failed: 0"
EOS
good skills/o/scripts/test-2.sh 1
good skills/o/scripts/test-3.sh 1
commit first
run --jobs 3
expect "order: the slow one first" before 'test-1.sh  passed' 'test-2.sh  passed'
expect "order: then the others" before 'test-2.sh  passed' 'test-3.sh  passed'

echo "== a failed suite runs once more, alone"
repo again
suite skills/r/scripts/test-first-only.sh <<'EOS'
echo "  ok   - one"
if [ ! -e "$MARKS/second" ]; then
	: >"$MARKS/second"
	echo "  FAIL - under load"
	echo "passed: 1, failed: 1"
	exit 1
fi
echo "passed: 1, failed: 0"
EOS
suite skills/r/scripts/test-always.sh <<'EOS'
echo run >>"$MARKS/always"
for n in 1 2 3 4 5 6 7 8 9; do echo "  ok   - check $n"; done
echo "  FAIL - run $(wc -l <"$MARKS/always" | tr -d ' ')"
echo "passed: 9, failed: 1"
exit 1
EOS
good skills/r/scripts/test-good.sh 1
commit first
run --jobs 4
expect "again: exit 1 even if it passes alone" exited 1
expect "again: failed only in parallel" has_line \
	'FAILED: skills/r/scripts/test-first-only.sh: exit 1; failed is 1 (failed only in parallel)'
expect "again: the output of the run that failed" has_line '    |   FAIL - under load'
expect "again: failed again alone" has_line \
	'FAILED: skills/r/scripts/test-always.sh: exit 1; failed is 1 (failed again alone)'
expect "again: the output of the second run" has_line '    |   FAIL - run 2'
expect "again: a suite that passed runs once" ran skills/r/scripts/test-good.sh \
	skills/r/scripts/test-first-only.sh skills/r/scripts/test-first-only.sh \
	skills/r/scripts/test-always.sh skills/r/scripts/test-always.sh
expect "output: ok lines are left out" lacks '    |   ok   - check 5'
expect "output: how many" has_line '    (6 ok lines left out)'
expect "output: the last ones stay" has_line '    |   ok   - check 9'
run --jobs 1
expect "--jobs 1: not run again" ran skills/r/scripts/test-good.sh \
	skills/r/scripts/test-first-only.sh skills/r/scripts/test-always.sh
expect "--jobs 1: exit 1" exited 1

echo "== the interpreters"
repo env
cat >skills/inner.sh <<'EOS'
#!/usr/bin/env bash
echo "inner=${FAKE_BASH:-path}"
EOS
suite skills/e/scripts/test-env.sh <<'EOS'
echo "suite=${FAKE_BASH:-path} TEST_BASH=${TEST_BASH:-unset} PYTHON=${PYTHON:-unset}" >"$MARKS/env"
(unset FAKE_BASH; bash skills/inner.sh) >>"$MARKS/env"
echo "python=$(python3 -c 'import os; print(os.environ.get("FAKE_PYTHON", "path"))')" >>"$MARKS/env"
echo "  ok   - one"
if [ -n "${TEST_BASH:-}" ] || [ -n "${EXTRA:-}" ]; then echo "  skip - two"; echo "passed: 1, failed: 0"; exit; fi
echo "  ok   - two"
echo "passed: 2, failed: 0"
EOS
good skills/e/scripts/test-same.sh 1
commit first
mkdir "$W/other"
printf '#!/bin/sh\nFAKE_BASH=other exec "%s" "$@"\n' "$(command -v bash)" >"$W/other/mybash"
printf '#!/bin/sh\nFAKE_PYTHON=other exec "%s" "$@"\n' "$(command -v python3)" >"$W/other/mypython"
chmod +x "$W/other/mybash" "$W/other/mypython"
saw() { LC_ALL=C grep -qxF -- "$1" "$MARKS/env"; }
PYTHON=/leaked TEST_BASH=/leaked run
expect "default: PYTHON and TEST_BASH of the caller are not passed on" saw 'suite=path TEST_BASH=unset PYTHON=unset'
run --bash "$W/other/mybash"
expect "--bash: the suite, and TEST_BASH" saw "suite=other TEST_BASH=$W/other/mybash PYTHON=unset"
expect "--bash: a script that the suite runs" saw 'inner=other'
expect "--bash: python3 stays" saw 'python=path'
expect "--bash: named in the header" has_re "^  bash [0-9.]+ \($W/other/mybash\), python3 [0-9.]+\$"
run --python "$W/other/mypython"
expect "--python: PYTHON" saw "suite=path TEST_BASH=unset PYTHON=$W/other/mypython"
expect "--python: python3 in the suite" saw 'python=other'
# A python3 that finds its files by the path it is started with, as one of a venv does; a quote in it.
mkdir -p "$W/it's venv/bin"
cat >"$W/it's venv/bin/python3" <<EOS
#!/bin/sh
FAKE_PYTHON="\$(basename "\$(dirname "\$(dirname "\$0")")")" exec "$(command -v python3)" "\$@"
EOS
chmod +x "$W/it's venv/bin/python3"
run --python "$W/it's venv/bin/python3"
expect "--python: started by its own path, as a venv needs" saw "python=it's venv"
# A python3 in PATH that is a shim: it puts a directory with another python3 first in PATH.
mkdir "$W/shim"
cp "$W/other/mypython" "$W/shim/python3"
# shellcheck disable=SC2016  # expanded by the shim
printf '#!/bin/sh\nPATH="%s:$PATH" exec "%s" "$@"\n' "$W/shim" "$(command -v python3)" >"$FAKEBIN/python3"
chmod +x "$FAKEBIN/python3"
run --python "$W/it's venv/bin/python3"
rm "$FAKEBIN/python3"
expect "--python: also when the python3 in PATH is a shim that changes PATH" saw "python=it's venv"
# From another directory than the one that the suites run in: there the relative path names nothing.
mkdir skills/relative
RELATIVE="$TMP_DIR"
TMP_DIR=relative/test-all.fixed
cd skills || exit 2
run --bash "$W/other/mybash"
cd "$R" || exit 2
expect "--bash: with a relative TMPDIR" saw 'inner=other'
TMP_DIR="$RELATIVE"
rmdir skills/relative
# PATH with a relative entry: it means another directory where the suites run, or none.
mkdir -p skills/bin
# shellcheck disable=SC2016  # expanded by the fake python3
printf '#!/bin/sh\ncase "$*" in *platform*) echo 9.9.9 ;; *) exec "%s" "$@" ;; esac\n' "$(command -v python3)" >skills/bin/python3
chmod +x skills/bin/python3
cd skills || exit 2
RELATIVE="$PATH"
PATH="./bin:$PATH"
run
PATH="$RELATIVE"
cd "$R" || exit 2
expect "a relative entry of PATH: exit 0" exited 0
expect "a relative entry of PATH: the header names the python3 of the suites" lacks 'python3 9.9.9'
rm -r skills/bin
cd "$W/other" && cp -R "$R/." "$W/other/tree" && cd "$W/other/tree" || exit 2
run --bash ../mybash
expect "--bash: a relative path" saw "suite=other TEST_BASH=$W/other/mybash PYTHON=unset"
cd "$R" || exit 2
run --matrix
expect "--matrix: exit 0" exited 0
expect "--matrix: each suite in both" ran skills/e/scripts/test-env.sh skills/e/scripts/test-env.sh \
	skills/e/scripts/test-same.sh skills/e/scripts/test-same.sh
expect "--matrix: the second environment" has_re '^  \[2\] bash [0-9.]+ \(/bin/bash\), python3 [0-9.]+ \(/usr/bin/python3\)$'
expect "--matrix: the lines of a suite are together" before '[2] skills/e/scripts/test-env.sh' '[1] skills/e/scripts/test-same.sh'
expect "--matrix: a suite with fewer checks in one is named" has_line \
	'NOTE: skills/e/scripts/test-env.sh passed 2 checks in [1] and 1 in [2]'
expect "--matrix: a suite with the same number is not" lacks 'NOTE: skills/e/scripts/test-same.sh'

suite skills/e/scripts/test-env.sh <<'EOS'
echo "  ok   - one"
if [ -n "${TEST_BASH:-}" ]; then echo "  FAIL - only here"; echo "passed: 1, failed: 1"; exit 1; fi
echo "passed: 1, failed: 0"
EOS
run --matrix --jobs 4
expect "--matrix: run again in the same environment" has_line \
	'FAILED: [2] skills/e/scripts/test-env.sh: exit 1; failed is 1 (failed again alone)'
expect "--matrix: the other environment passed" has_re '^runs: 3 passed, 1 failed; '

echo "== what a suite starts with"
repo start
suite skills/s/scripts/test-start.sh <<'EOS'
python3 - >"$MARKS/signals" <<'PY'
import signal
print("INT", signal.getsignal(signal.SIGINT) is signal.default_int_handler)
print("QUIT", signal.getsignal(signal.SIGQUIT) == signal.SIG_DFL)
PY
bash -c 'kill -PIPE $$'; echo "PIPE $?" >>"$MARKS/signals"
echo "stdin $(wc -c | tr -d ' ')" >>"$MARKS/signals"
pwd >>"$MARKS/signals"
echo "  ok   - one"
echo "passed: 1, failed: 0"
EOS
commit first
run <<<'typed'
started() { LC_ALL=C grep -qxF -- "$1" "$MARKS/signals"; }
expect "INT is not ignored" started 'INT True'
expect "QUIT is not ignored" started 'QUIT True'
expect "PIPE is not ignored" started 'PIPE 141'
expect "stdin is empty" started 'stdin 0'
expect "the directory is the top" started "$R"

echo "== the version under test"
repo version
good skills/v/scripts/test-v.sh 1
echo one >file.txt
commit first
echo two >file.txt
echo new >untracked.txt
run
expect "changes: exit 0" exited 0
expect "changes: the commit" has_line "commit: $(git rev-parse HEAD) with uncommitted changes:"
expect "changes: a tracked file" has_line '     M file.txt'
expect "changes: an untracked file" has_line '    ?? untracked.txt'
expect "changes: not moved" lacks 'WARNING'
MOVED='WARNING: HEAD or the uncommitted changes moved during the run: these counts are of no single version'
suite skills/v/scripts/test-v.sh <<'EOS'
echo "$$" >file.txt
echo "  ok   - one"
echo "passed: 1, failed: 0"
EOS
run
expect "a file with changes that changes again" has_line "$MOVED"
suite skills/v/scripts/test-v.sh <<'EOS'
git commit -q --allow-empty -m moved
echo "  ok   - one"
echo "passed: 1, failed: 0"
EOS
run
expect "a commit during the run" has_line "$MOVED"

suite skills/v/scripts/test-v.sh <<'EOS'
echo "$$" >>untracked.txt
echo "  ok   - one"
echo "passed: 1, failed: 0"
EOS
run
expect "an untracked file that changes" has_line "$MOVED"
suite skills/v/scripts/test-v.sh <<'EOS'
mkdir -p new && : >"new/$$"
echo "  ok   - one"
echo "passed: 1, failed: 0"
EOS
mkdir new && : >new/first
run
expect "an untracked file more, in an untracked directory" has_line "$MOVED"
rm -r new
suite skills/v/scripts/test-v.sh <<'EOS'
mv untracked.txt renamed.txt
echo "  ok   - one"
echo "passed: 1, failed: 0"
EOS
run
expect "an untracked file with another name" has_line "$MOVED"
good skills/v/scripts/test-v.sh 1
chmod 000 renamed.txt
run
expect "an untracked file that cannot be read: exit 0" exited 0
expect "an untracked file that cannot be read: not moved" lacks 'WARNING'
good skills/hidden/scripts/test-h.sh 1
rm -f renamed.txt
echo /skills/hidden >.gitignore
commit second
run
expect "a suite that git ignores: exit 0" exited 0
expect "a suite that git ignores: not called clean" has_line "commit: $(git rev-parse HEAD) with uncommitted changes:"
expect "a suite that git ignores: named" has_line '    !! skills/hidden/scripts/test-h.sh (a suite that git ignores)'
expect "a suite that git ignores: not moved" lacks 'WARNING'
suite skills/hidden/scripts/test-h.sh <<'EOS'
echo "  ok   - one"
echo "passed: 1, failed: 0"
echo "# $$" >>"$0"
EOS
run
expect "a suite that git ignores and that changes" has_line "$MOVED"
rm -r skills/hidden
ln -s nowhere link
suite skills/v/scripts/test-v.sh <<'EOS'
ln -sfn "elsewhere-$$" link
echo "  ok   - one"
echo "passed: 1, failed: 0"
EOS
run
expect "an untracked link that points elsewhere" has_line "$MOVED"

echo "== --record"
repo record
good skills/a/scripts/test-1.sh 2
suite skills/a/scripts/test-2.sh <<'EOS'
echo "  ok   - one"
printf '  FAIL - two\twith a tab\n'
printf '\000  FAIL - after a NUL byte\n'
echo "         |   FAIL - not a check of this suite"
echo "passed: 1, failed: 2"
exit 1
EOS
suite skills/a/scripts/test-3.sh <<'EOS'
echo "  FAIL - before the end"
exit 3
EOS
good skills/a/scripts/test-4.sh 1
suite skills/a/scripts/test-5.sh <<'EOS'
echo "  ok   - one"
echo "  skip - two (no tool)"
echo "passed: 1, failed: 0"
EOS
good skills/a/scripts/test-6.sh 1
commit first
TAB="$(printf '\t')"
# recorded LINE: the file has this line, with a TAB for each "|".
recorded() { LC_ALL=C grep -qxF -- "${1//|/$TAB}" "$W/record.tsv"; }
run --jobs 4 --record "$W/record.tsv"
expect "--record: exit 1 as without it" exited 1
expect "--record: a suite that passed" recorded 'suite|1|skills/a/scripts/test-1.sh|PASS|2|0|-'
expect "--record: a suite that failed" recorded 'suite|1|skills/a/scripts/test-2.sh|FAIL|1|2|exit 1; failed is 2'
expect "--record: a suite without a result line" recorded 'suite|1|skills/a/scripts/test-3.sh|FAIL|-|-|exit 3; no result line'
expect "--record: a check that failed, with a tab in its name" recorded 'FAIL|1|skills/a/scripts/test-2.sh|two|with a tab'
expect "--record: a check after a NUL byte" recorded 'FAIL|1|skills/a/scripts/test-2.sh|after a NUL byte'
expect "--record: a check of a suite that stopped" recorded 'FAIL|1|skills/a/scripts/test-3.sh|before the end'
expect "--record: a skipped check" recorded 'skip|1|skills/a/scripts/test-5.sh|skip - two (no tool)'
lines_are() { [ "$(LC_ALL=C awk 'END { print NR }' "$W/record.tsv")" = "$1" ]; }
expect "--record: nothing else, also after the runs alone" lines_are 10
run --matrix --record "$W/record.tsv" a
expect "--record: the file is written anew" lines_are 20
expect "--record: the second environment" recorded 'suite|2|skills/a/scripts/test-1.sh|PASS|2|0|-'
expect "--record: a file that cannot be written: exit 2" usage_error 'cannot write ' --record "$W/none/record.tsv"

echo "== --all-checks"
repo checks
good skills/a/scripts/test-a.sh 1
good skills/b/scripts/test-b.sh 1
mkdir -p skills/c skills/gone skills/turned skills/from
echo x >skills/c/other.md
echo "a file that moves to another skill" >skills/from/moves.md
echo "a file that stays" >skills/from/stays.md
echo x >skills/c/SKILL.md
echo x >skills/gone/SKILL.md
echo x >skills/turned/SKILL.md
echo 'print("a")' >skills/a/scripts/a.py
echo 'print("b")' >skills/b/scripts/b.py
echo 'print("top")' >top.py
printf 'one\ntwo\n' >text.txt
cat >shellcheck-diff.sh <<'EOS'
echo "shellcheck $*" >>"$MARKS/checks"
echo "words of shellcheck-diff"
exit "${FAKE_SHELLCHECK:-0}"
EOS
cat >placeholder-diff.py <<'EOS'
import os, sys
with open(os.environ["MARKS"] + "/checks", "a") as f:
    print("placeholder", *sys.argv[1:], file=f)
sys.exit(int(os.environ.get("FAKE_PLACEHOLDER", "0")))
EOS
commit first
FIRST="$(git rev-parse HEAD)"
git update-ref refs/remotes/origin/main HEAD
called() { LC_ALL=C grep -qxF -- "$1" "$MARKS/checks"; }
not_called() { [ -s "$MARKS/checks" ] && ! LC_ALL=C grep -q -- "$1" "$MARKS/checks"; }
run
expect "without --all-checks: no other check" lacks 'ther checks'
run --all-checks
expect "nothing changed: exit 0" exited 0
expect "nothing changed: shellcheck-diff.sh is not run, and that is said" has_line \
	'----  shellcheck-diff.sh: not run, no skill differs from the old version'
expect "nothing changed: placeholder-diff.py runs" called "placeholder --base $FIRST"
expect "nothing changed: the count" has_line 'other checks: 3 passed, 0 failed'
expect "nothing changed: the suites ran too" has_re '^runs: 2 passed, 0 failed'
expect "the old version is named" has_line "Other checks (old version: $(git rev-parse --short HEAD), from origin/main)"
expect "Python syntax: every file of the tree" has_re '^PASS  Python syntax \(4 files, python3 [0-9.]+\)  [0-9]+s$'
# A commit on another line of origin/main: the merge-base stays the first commit.
git checkout -q -b other && echo more >>text.txt && commit other
git update-ref refs/remotes/origin/main HEAD
git checkout -q -
echo y >skills/c/SKILL.md
echo y >skills/c/other.md
mkdir skills/to && git mv skills/from/moves.md skills/to/moves.md
rm -r skills/gone skills/turned
ln -s c skills/turned
commit second
mkdir -p "skills/d d"
echo new >"skills/d d/new.txt"
echo loose >skills/loose.txt
run --all-checks
expect "changed skills: committed and untracked, not one that is gone or a link now, nor a file" \
	called "shellcheck --base $FIRST -- c from to d d"
# A file system that ignores case finds skills/CC for skills/cc.
mkdir skills/CC && echo x >skills/CC/SKILL.md && commit upper
git mv skills/CC skills/cc.tmp && git mv skills/cc.tmp skills/cc
run --all-checks --base HEAD
expect "a skill whose name changed in case only: as it is spelled now" \
	called "shellcheck --base $(git rev-parse HEAD) -- cc"
git reset -q --hard HEAD~1
run --all-checks b
expect "a named skill: only this one" called "shellcheck --base $FIRST -- b"
expect "a named skill: Python syntax of its files only" has_re '^PASS  Python syntax \(1 files, '
run --all-checks --base HEAD a
expect "--base: the version of that ref" called "shellcheck --base $(git rev-parse HEAD) -- a"
FAKE_SHELLCHECK=1 run --all-checks a
expect "a check that fails: exit 1" exited 1
expect "a check that fails: in its line" has_re '^FAIL  shellcheck-diff\.sh \(a\)  [0-9]+s  <- exit 1$'
expect "a check that fails: its output" has_line '    | words of shellcheck-diff'
expect "a check that fails: named at the end" has_line 'FAILED: shellcheck-diff.sh (a): exit 1'
expect "a check that fails: the others run" has_line 'other checks: 3 passed, 1 failed'
expect "a check that fails: the suites passed" has_re '^runs: 1 passed, 0 failed'
FAKE_PLACEHOLDER=2 run --all-checks a
expect "a check that could not be made: exit 1" exited 1
expect "a check that could not be made: its status" has_line 'FAILED: placeholder-diff.py: exit 2'
run --all-checks a
expect "a check that passes: not its output" lacks 'words of shellcheck-diff'

printf 'if 1:\n  print(\n' >skills/b/scripts/b.py
run --all-checks
expect "Python syntax: exit 1" exited 1
expect "Python syntax: the file and the error" has_re '^    \| skills/b/scripts/b\.py: SyntaxError: '
run --all-checks a
expect "Python syntax: not of a skill that is not named" exited 0
git checkout -q -- skills/b
echo 'return 1' >skills/b/scripts/b.py
echo 'print(' >skills/b/scripts/new.py
run --all-checks b
expect "Python syntax: what only the compiler refuses" has_re '^    \| skills/b/scripts/b\.py: SyntaxError: .*return'
expect "Python syntax: an untracked file" has_re '^    \| skills/b/scripts/new\.py: SyntaxError: '
rm skills/b/scripts/new.py
git checkout -q -- skills/b
printf 'match 1:\n    case 1:\n        pass\n' >skills/a/scripts/a.py
run --all-checks --matrix a
if /usr/bin/python3 -c 'import sys; sys.exit(sys.version_info >= (3, 10))' &&
	python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))'; then
	expect "Python syntax: with the python3 of each environment" has_re '^FAIL  Python syntax \(1 files, python3 3\.9'
	expect "Python syntax: the other python3 reads it" has_line 'other checks: 4 passed, 1 failed'
else
	echo "  skip - syntax that only the python3 in PATH reads (it is older than 3.10, or /usr/bin/python3 is not)"
fi
echo 'open("run-by-the-check", "w")' >skills/a/scripts/a.py
run --all-checks a
expect "Python syntax: nothing is run" test ! -e run-by-the-check
git checkout -q -- skills/a
no_cache() { [ -z "$(find . -name __pycache__)" ]; }
expect "no __pycache__ is left" no_cache

INDEX="$(cksum <.git/index)"
printf 'trailing \n' >untracked.txt
run --all-checks a
expect "white space at the end of a line of an untracked file: exit 1" exited 1
expect "white space at the end of a line: where" has_line '    | untracked.txt:1: trailing whitespace.'
expect "the index is as before" test "$(cksum <.git/index)" = "$INDEX"
expect "the version did not move" lacks 'WARNING'
rm untracked.txt
printf 'one \ntwo\n' >text.txt
run --all-checks a
expect "white space at the end of a line of a tracked file" has_line '    | text.txt:1: trailing whitespace.'
printf '\tone\ntwo\n' >text.txt
printf 'print("other")\n' >top.py
run --all-checks a
expect "lines that differ in white space only: named" has_line 'NOTE: lines that differ in white space only: text.txt'
expect "lines that differ in white space only: exit 0" exited 0
expect "a file with another change: not named" lacks 'white space only: top.py'
git checkout -q -- .
printf 'one\ntwo\nthree\nfour\nfive\n' >long.txt && commit long
git mv long.txt renamed.txt
printf 'one\n\ttwo\nthree\nfour\nfive\n' >renamed.txt
run --all-checks --base HEAD a
expect "white space only, in a renamed file: named" has_line \
	'NOTE: lines that differ in white space only: long.txt => renamed.txt'
git reset -q --hard HEAD~1
# A repository in the tree without a commit: git add and git diff refuse it.
git init -q nested
run --all-checks a
expect "git cannot compare: exit 1" exited 1
expect "git cannot compare: a check that failed" has_re '^FAIL  git diff --check  '
expect "git cannot compare: the summary is there" has_re '^runs: 1 passed, 0 failed'
rm -rf nested
# With a commit, git takes it for one entry: what is in it is not checked, and nothing fails.
IN=skills/a/nested
in_nested() { git --git-dir="$IN/.git" --work-tree="$IN" "$@"; }
nested() {
	git init -q "$IN" && printf 'trailing \n' >"$IN/bad.txt" && echo 'print(' >"$IN/bad.py" &&
		in_nested add -A . && in_nested commit -qm nested
}
expect "a repository with a commit in the tree: it was made" nested
run --all-checks a
expect "a repository with a commit in the tree: exit 0" exited 0
expect "a repository with a commit in the tree: every check ran" has_line 'other checks: 4 passed, 0 failed'
expect "a repository with a commit in the tree: its files are not read" has_re '^PASS  Python syntax \(1 files, '
expect "a repository with a commit in the tree: named with the changes" has_line "    ?? $IN/"
rm "$IN/.git/HEAD"
run --all-checks a
expect "the same files, no longer a repository: they are read" has_line "    | $IN/bad.txt:1: trailing whitespace."
expect "the same files, no longer a repository: Python syntax too" has_re "^    \\| $IN/bad\\.py: SyntaxError: "
rm -rf "$IN"

expect "--base without --all-checks" usage_error '--base goes with --all-checks' --base HEAD
expect "--base that is no commit" usage_error 'not a commit: nope' --all-checks --base nope
expect "--base that is an option" usage_error "--base needs a ref, not '--all'" --all-checks --base --all
git checkout -q --orphan apart && git commit -qm apart
expect "--base without a common ancestor" usage_error "$FIRST and HEAD have no common ancestor" --all-checks --base "$FIRST"
rm placeholder-diff.py
expect "a tree without one of the checks" usage_error '--all-checks: no placeholder-diff.py at the top' --all-checks

echo "== the script itself among the suites"
repo self
good test-a.sh 1
cp "$SCRIPT" test-all.sh
cp "$SCRIPT" test-copy.sh
commit first
run --jobs 1
expect "self: left out, also when the script is run from elsewhere" lacks 'test-all.sh  '
expect "self: the suite next to it ran" has_re '^PASS  test-a\.sh  '
expect "self: a copy under another name stops" has 'started by a suite of'

echo "== signals"
# These end by themselves after 20 to 30 seconds, in case the script under test leaves them running.
repo signals
# One process has lost its parent before the signal: only its process group says whose it is.
suite skills/s/scripts/test-long.sh <<'EOS'
echo $$ >>"$MARKS/pids"
(bash -c 'echo $$ >>"$MARKS/pids"; exec sleep 30' &)
bash -c 'echo $$ >>"$MARKS/pids"; sleep 30 & echo $! >>"$MARKS/pids"; wait' && true
EOS
suite skills/s/scripts/test-stubborn.sh <<'EOS'
trap '' TERM INT HUP
echo $$ >>"$MARKS/pids"
for n in $(seq 1 100); do sleep 0.2; done
EOS
commit first
# Start with the default dispositions (this test may run where INT is ignored), and as a process group.
cat >"$W/start.py" <<'EOS'
import os, signal, sys
os.setsid()
for name in ("SIGINT", "SIGQUIT", "SIGTERM", "SIGHUP", "SIGPIPE"):
    signal.signal(getattr(signal, name), signal.SIG_DFL)
os.execvp(sys.argv[1], sys.argv[1:])
EOS
# gone: every process of the suites has ended (a zombie has).
gone() {
	local pid stat
	[ "$(LC_ALL=C wc -l <"$MARKS/pids")" -ge "$WANT_PIDS" ] || return 1
	while read -r pid; do
		stat="$(ps -o stat= -p "$pid")" || continue
		case "$stat" in '' | Z*) ;; *) return 1 ;; esac
	done <"$MARKS/pids"
}
# signalled SIG ARGS...: start the script, send SIG once the suites run, and wait for its end. With
# GROUP=1 to its process group, as Ctrl-C in a terminal does; with TWICE=1 once more after 0.3 seconds.
signalled() {
	local sig="$1" pid tries=0
	shift
	rm -rf "$TMP_DIR" "$MARKS"
	mkdir -p "$MARKS"
	: >"$RAN"
	: >"$MKTEMP_LOG"
	: >"$MARKS/pids"
	PATH="$FAKEBIN:$PATH" python3 "$W/start.py" "$BASH" "$SCRIPT" "$@" >"$W/out" 2>&1 &
	pid=$!
	while [ "$(LC_ALL=C wc -l <"$MARKS/pids")" -lt "$WANT_PIDS" ] && [ "$tries" -lt 100 ]; do
		sleep 0.1
		tries=$((tries + 1))
	done
	kill "-$sig" -- "${GROUP:+-}$pid"
	if [ -n "${TWICE:-}" ]; then
		sleep 0.3
		kill "-$sig" "$pid" 2>/dev/null
	fi
	RC=0
	wait "$pid" 2>/dev/null || RC=$?
	OUT="$(cat "$W/out")"
}
mv skills/s/scripts/test-stubborn.sh "$W/stubborn.sh"
WANT_PIDS=4
for pair in INT:130 QUIT:131 TERM:143 HUP:129; do
	sig="${pair%%:*}"
	signalled "$sig"
	expect "$sig: exit ${pair##*:}" exited "${pair##*:}"
	expect "$sig: the suites and what they started are gone" gone
	expect "$sig: work directory removed" cleaned
	expect "$sig: no verdict" lacks 'runs: '
done
GROUP=1 signalled INT
expect "Ctrl-C (INT to the group): exit 130" exited 130
expect "Ctrl-C: what a suite started with & is gone" gone
expect "Ctrl-C: work directory removed" cleaned
cat >"$FAKEBIN/ps" <<'EOS'
#!/bin/sh
exit 1
EOS
chmod +x "$FAKEBIN/ps"
signalled TERM
rm "$FAKEBIN/ps"
expect "ps fails: said" has 'ps failed: processes of the suites may be left'
sleep 0.5
expect "ps fails: the process groups are stopped" gone
mv skills/s/scripts/test-long.sh "$W/long.sh"
good skills/s/scripts/test-short.sh 1
cat >shellcheck-diff.sh <<'EOS'
echo $$ >>"$MARKS/pids"
sleep 30 &
echo $! >>"$MARKS/pids"
wait
EOS
: >placeholder-diff.py
WANT_PIDS=2
signalled TERM --all-checks --base HEAD s
expect "a signal during another check: exit 143" exited 143
expect "a signal during another check: it and what it started are gone" gone
expect "a signal during another check: work directory removed" cleaned
rm shellcheck-diff.sh placeholder-diff.py skills/s/scripts/test-short.sh
mv "$W/long.sh" skills/s/scripts/test-long.sh
# Its parent ends at TERM; the child ignores it.
suite skills/s/scripts/test-long.sh <<'EOS'
echo $$ >>"$MARKS/pids"
python3 -c 'import os, sys; os.setsid(); os.execvp("bash", ["bash", "-c", sys.argv[1]])' \
	'trap "" TERM INT; echo $$ >>"$MARKS/pids"; for n in $(seq 1 100); do sleep 0.2; done' &
wait
EOS
WANT_PIDS=2
signalled TERM
expect "a grandchild in a group of its own that ignores TERM: gone" gone
rm skills/s/scripts/test-long.sh
mv "$W/stubborn.sh" skills/s/scripts/test-stubborn.sh
WANT_PIDS=1
TWICE=1 signalled INT
expect "a suite that ignores INT and TERM, and a second INT: gone" gone
expect "a suite that ignores INT and TERM, and a second INT: exit 130" exited 130
expect "a suite that ignores INT and TERM, and a second INT: work directory removed" cleaned
good skills/s/scripts/test-1.sh 1
rm skills/s/scripts/test-stubborn.sh
suite skills/s/scripts/test-2.sh <<'EOS'
echo $$ >>"$MARKS/pids"
sleep 2
echo "  ok   - one"
echo "passed: 1, failed: 0"
EOS
rm -rf "$TMP_DIR" "$MARKS"
mkdir -p "$MARKS"
: >"$MKTEMP_LOG"
# The reader ends once the suite runs; the script notices at the first line it writes after that.
reader() {
	local tries=0
	head -1
	while [ ! -s "$MARKS/pids" ] && [ "$tries" -lt 100 ]; do
		sleep 0.1
		tries=$((tries + 1))
	done
}
OUT="$({ PATH="$FAKEBIN:$PATH" python3 "$W/start.py" "$BASH" "$SCRIPT" 2>/dev/null; echo "$?" >"$W/rc"; } | reader)"
RC="$(cat "$W/rc")"
expect "a closed pipe: exit 141" exited 141
expect "a closed pipe: the suites are gone" gone
expect "a closed pipe: work directory removed" cleaned

suite skills/s/scripts/test-2.sh <<'EOS'
for n in $(seq 1 20000); do echo "a long line of output of the suite, number $n"; done
exit 1
EOS
{ PATH="$FAKEBIN:$PATH" python3 "$W/start.py" "$BASH" "$SCRIPT" 2>/dev/null; echo "$?" >"$W/rc"; } | head -12 >/dev/null
RC="$(cat "$W/rc")"
expect "a pipe closed while awk writes: exit 141" exited 141

echo "== processes that the script did not start"
rm skills/s/scripts/test-2.sh
rm -rf "$TMP_DIR"
# exec: the child of this shell becomes a child of the script.
PATH="$FAKEBIN:$PATH" bash -c 'sleep 20 & echo $! >"$1"; exec "$2" "$3" >/dev/null 2>&1' _ "$W/other.pid" "$BASH" "$SCRIPT"
alive() { ps -o pid= -p "$(cat "$W/other.pid")" >/dev/null; }
expect "a child of the shell that became the script is left alone" alive
kill "$(cat "$W/other.pid")" 2>/dev/null

echo "== a failure of the script is exit 2, not 1"
FAKE_MKTEMP_FAIL=1 run
expect "no temporary directory: exit 2" exited 2
expect "no temporary directory: said" has 'could not create a temporary directory'
cat >"$FAKEBIN/sort" <<'EOS'
#!/bin/sh
exit 1
EOS
chmod +x "$FAKEBIN/sort"
run
rm "$FAKEBIN/sort"
expect "a command that fails: exit 2" exited 2
expect "a command that fails: said" has_re '^test-all\.sh: a command failed on line [0-9]+$'
no_verdict() { ! has 'runs: '; }
expect "a command that fails: no verdict" no_verdict
expect "a command that fails: work directory removed" cleaned
cat >"$FAKEBIN/wc" <<'EOS'
#!/bin/sh
exit 1
EOS
chmod +x "$FAKEBIN/wc"
run
rm "$FAKEBIN/wc"
expect "a command that fails in a command substitution: exit 2" exited 2
cat >"$FAKEBIN/tr" <<'EOS'
#!/bin/sh
exit 1
EOS
chmod +x "$FAKEBIN/tr"
run
rm "$FAKEBIN/tr"
expect "a command that fails in a function: exit 2" exited 2

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
