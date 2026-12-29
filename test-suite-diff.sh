#!/usr/bin/env bash
# Scenario tests for suite-diff.sh in throwaway repositories with fake skills (no network).
# Usage: bash test-suite-diff.sh [path/to/suite-diff.sh]
# The script runs under the bash that runs this test: `/bin/bash test-suite-diff.sh` checks bash 3.2.
# It runs the real test-all.sh next to it. A fake mktemp comes first in PATH: the work directories are
# fixed paths in the scratch directory, checked after every run.
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/suite-diff.sh}"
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
has() { LC_ALL=C grep -qF -- "$1" <<<"$OUT"; }
has_line() { LC_ALL=C grep -qxF -- "$1" <<<"$OUT"; }
# lacks TEXT: the comparison was printed, and no line has TEXT.
lacks() { has "  skills/" && ! has "$1"; }
exited() { [ "$RC" -eq "$1" ]; }
# refused TEXT ARGS...: exit 2 with the text, before anything ran.
refused() {
	local text="$1"
	shift
	run "$@"
	exited 2 && has "suite-diff.sh: $text" && [ ! -s "$MARKS/ran" ] && [ ! -s "$MKTEMP_LOG" ]
}
# cleaned: both work directories were made in this run, and they are gone.
cleaned() {
	LC_ALL=C grep -q suite-diff "$MKTEMP_LOG" && LC_ALL=C grep -q test-all "$MKTEMP_LOG" &&
		[ ! -e "$W/tmp/suite-diff.fixed" ] && [ ! -e "$W/tmp/test-all.fixed" ]
}

FAKEBIN="$W/bin"
mkdir -p "$FAKEBIN" "$W/tmp" "$W/marks"
export MARKS="$W/marks" MKTEMP_LOG="$W/mktemp.log" TMPDIR="$W/tmp"
cat >"$FAKEBIN/mktemp" <<'EOS'
#!/usr/bin/env bash
[ -z "${FAKE_MKTEMP_FAIL:-}" ] || exit 1
echo "$2" >>"$MKTEMP_LOG"
mkdir "${2%XXXXXX}fixed" && printf '%s\n' "${2%XXXXXX}fixed"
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
# suite PATH: a fake suite; stdin is what it does. `check NAME CMD...` is there for it.
suite() {
	mkdir -p "$(dirname "$1")"
	{
		cat <<'EOS'
#!/usr/bin/env bash
HERE="$(cd "$(dirname "$0")" && pwd)"
echo "${0##*/}" >>"$MARKS/ran"
P=0; F=0
check() { local n="$1"; shift; if "$@"; then P=$((P + 1)); echo "  ok   - $n"; else F=$((F + 1)); echo "  FAIL - $n"; fi; }
finish() { echo; echo "passed: $P, failed: $F"; [ "$F" -eq 0 ]; exit; }
EOS
		cat
	} >"$1"
}
run() {
	: >"$MARKS/ran"
	: >"$MKTEMP_LOG"
	RC=0
	OUT="$(PATH="$FAKEBIN:$PATH" "$BASH" "$SCRIPT" "$@" 2>&1)" || RC=$?
}

echo "== a new test catches the old version"
repo catch
mkdir -p skills/alpha/scripts skills/alpha/templates
# shellcheck disable=SC2016  # expanded by the fake tool
echo 'echo "$1"' >skills/alpha/scripts/tool.sh
echo text >skills/alpha/templates/page.txt
suite skills/alpha/scripts/test-tool.sh <<'EOS'
check "prints its argument" test "$(bash "$HERE/tool.sh" x)" = x
finish
EOS
suite skills/alpha/scripts/test-gone.sh <<<'check "a suite that is not there any more" false; finish'
suite skills/alpha/scripts/test-other.sh <<<'check "always" true; finish'
commit old
BASE="$(git rev-parse HEAD)"
git rm -q skills/alpha/scripts/test-gone.sh
# shellcheck disable=SC2016  # expanded by the fake tool
printf '[ -n "$1" ] || exit 2\necho "$1"\n' >skills/alpha/scripts/tool.sh
suite skills/alpha/scripts/test-tool.sh <<'EOS'
check "prints its argument" test "$(bash "$HERE/tool.sh" x)" = x
bash "$HERE/tool.sh" "" >/dev/null; RC=$?
check "an empty argument is refused" test "$RC" -eq 2
check "reads ../templates" test -s "$HERE/../templates/page.txt"
finish
EOS
commit new
HEAD_BEFORE="$(git rev-parse HEAD)"
run "$BASE" alpha
expect "caught: exit 0" exited 0
expect "caught: the check is named" has_line '  test-tool.sh: an empty argument is refused'
expect "caught: how many" has_line 'FAILED WITH THE OLD VERSION ONLY: 1'
expect "caught: a check that passes with both is not named" lacks 'prints its argument'
expect "caught: the old version has the directory next to scripts/" lacks 'reads ../templates'
expect "caught: the result with the old version" has_line '  old  test-tool.sh  passed=2 failed=1  <- exit 1; failed is 1'
expect "caught: the result with the working tree" has_line '  now  test-tool.sh  passed=3 failed=0'
expect "caught: the verdict" has 'suite-diff.sh: 1 check(s) failed with '
expect "caught: a suite that only the old version has does not run" lacks 'test-gone.sh'
expect "caught: nothing is missing in the old version" lacks 'Not in the old version'
expect "caught: work directories removed" cleaned
unchanged() { [ "$(git rev-parse HEAD)" = "$HEAD_BEFORE" ] && [ -z "$(git status --porcelain)" ]; }
expect "caught: the repository is as before" unchanged
run "$BASE" alpha/ test-other.sh
expect "one suite: only this one ran, twice" test "$(tr '\n' ' ' <"$MARKS/ran")" = 'test-other.sh test-other.sh '
expect "one suite: it catches nothing: exit 1" exited 1
expect "one suite: said" has 'the tests do not catch the change'
run "$BASE" -- alpha test-other.sh test-tool.sh
expect "two suites, one catches: exit 0" exited 0
cd skills/alpha || exit 2
run "$BASE" alpha
expect "from a subdirectory: exit 0" exited 0
cd "$R" || exit 2
run HEAD alpha
expect "the version itself: exit 1" exited 1
expect "the version itself: said" has "no check failed with $(git rev-parse --short HEAD) only"

echo "== the working tree is what is tested"
# shellcheck disable=SC2016  # expanded by the fake tool
printf 'echo "$1"\n' >skills/alpha/scripts/tool.sh
run "$BASE" alpha
expect "an uncommitted change that breaks the fix: exit 1" exited 1
expect "failed with both: named" has_line 'FAILED WITH BOTH: 1'
expect "failed with both: a suite does not pass" has 'suite-diff.sh: a suite does not pass with the working tree'
expect "failed with both: not among those of the old version only" lacks 'FAILED WITH THE OLD VERSION ONLY'
printf 'exit 2\n' >skills/alpha/scripts/tool.sh
run "$BASE" alpha
expect "failed with the working tree only: named" has_line 'FAILED WITH THE WORKING TREE ONLY: 1'
expect "failed with the working tree only: which" has_line '  test-tool.sh: prints its argument'
expect "failed with the working tree only: exit 1, though the old version is caught" exited 1
expect "failed with the working tree only: the old version's too" has_line 'FAILED WITH THE OLD VERSION ONLY: 1'
git checkout -q -- .
echo helper >skills/alpha/scripts/new.txt
echo '*.tmp' >.gitignore
echo ignored >skills/alpha/scripts/left.tmp
suite skills/alpha/scripts/test-tool.sh <<'EOS'
check "the new file is there" test -s "$HERE/new.txt"
check "the page is gone" test ! -e "$HERE/../templates/page.txt"
check "the ignored file is not there" test ! -e "$HERE/left.tmp"
check "in a git repository of its own" test "$(git rev-parse --show-toplevel)" = "$(cd "$HERE/../../.." && pwd -P)"
finish
EOS
rm skills/alpha/templates/page.txt
run "$BASE" alpha test-tool.sh
expect "an untracked file is taken, a deleted one and an ignored one are not" has_line '  now  test-tool.sh  passed=4 failed=0'
expect "a file that the old version lacks is listed" has_line '  skills/alpha/scripts/new.txt'
expect "a file that the old version lacks: under its heading" has 'Not in the old version (a check that reads one of these'
expect "a file that the old version lacks: the suites are not among them" lacks '  skills/alpha/scripts/test-tool.sh'
echo 'test-*.sh' >>.gitignore
suite skills/alpha/scripts/test-hidden.sh <<<'check "one" true; finish'
run "$BASE" alpha test-hidden.sh
expect "a suite that git ignores: exit 2" exited 2
expect "a suite that git ignores: said" has 'suite-diff.sh: git ignores skills/alpha/scripts/test-hidden.sh'

echo "== the executable bit"
repo mode
suite skills/m/scripts/test-m.sh <<'EOS'
check "the tool runs" "$HERE/tool"
check "the fix" test -e "$HERE/fixed"
finish
EOS
printf '#!/bin/sh\nexit 0\n' >skills/m/scripts/tool
chmod +x skills/m/scripts/tool
commit old
touch skills/m/scripts/fixed
run HEAD m
expect "the tool keeps its bit in both versions" has_line '  old  test-m.sh  passed=1 failed=1  <- exit 1; failed is 1'
expect "the tool keeps its bit: exit 0" exited 0

echo "== what the old version looks like"
repo links
mkdir -p skills/l "$W/outside"
echo text >skills/l/SKILL.md
commit "no scripts yet"
suite skills/l/scripts/real.sh <<'EOS'
check "the link is a link" test -L "$HERE/link"
finish
EOS
ln -s real.sh skills/l/scripts/test-l.sh
ln -s ../SKILL.md skills/l/scripts/link
run HEAD l
expect "no scripts/ in the old version: exit 0" exited 0
expect "a suite that is a link to a file that the old version lacks: it runs there too" has_line \
	'  old  test-l.sh  passed=0 failed=1  <- exit 1; failed is 1; no check passed'
expect "a link in the working tree stays a link" has_line '  now  test-l.sh  passed=1 failed=0'
rm -r skills/l/scripts
echo precious >"$W/outside/test-precious.sh"
ln -s "$W/outside" skills/l/scripts
commit "scripts is a link"
rm skills/l/scripts
suite skills/l/scripts/test-l.sh <<<'check "one" true; finish'
run HEAD l
expect "scripts/ is a link in the old version: exit 2" exited 2
expect "scripts/ is a link in the old version: said" has 'suite-diff.sh: skills/l/scripts is a symbolic link in '
expect "scripts/ is a link in the old version: nothing is written there" \
	test "$(cd "$W/outside" && echo *):$(cat "$W/outside/test-precious.sh")" = 'test-precious.sh:precious'

echo "== a check that the working tree skips"
repo skipped
mkdir -p skills/k/scripts
echo 1 >skills/k/scripts/version
suite skills/k/scripts/test-k.sh <<'EOS'
check "one" true
if [ "$(cat "$HERE/version")" = 1 ]; then check "needs a tool" false; else echo "  skip - needs a tool (not here)"; fi
finish
EOS
commit old
echo 2 >skills/k/scripts/version
run HEAD k
expect "skipped now: under its heading" has 'Skipped with the working tree (a check named above that is skipped there'
expect "skipped now: the line" has_line '  test-k.sh: skip - needs a tool (not here)'
echo 1 >skills/k/scripts/version
run HEAD k
expect "skipped by neither: no heading" lacks 'Skipped with the working tree'

echo "== one suite at a time"
repo alone
for n in 1 2 3; do
	suite "skills/o/scripts/test-$n.sh" <<'EOS'
check "no other suite is running" mkdir "$MARKS/busy"
sleep 0.3
rmdir "$MARKS/busy"
finish
EOS
done
commit first
run HEAD o
expect "one at a time, with both versions" lacks 'failed=1'

echo "== a suite that does not reach its end"
repo stops
mkdir -p skills/s/scripts
echo 1 >skills/s/scripts/version
suite skills/s/scripts/test-s.sh <<'EOS'
if [ "$(cat "$HERE/version")" = 1 ]; then echo "about to stop"; exit 3; fi
check "one" true
finish
EOS
commit old
echo 2 >skills/s/scripts/version
run HEAD s
expect "stopped without a FAIL line: exit 1" exited 1
expect "stopped: it is not said that the tests do not catch it" has 'but a suite stopped before its end there: it says nothing about the change'
expect "stopped: the reason" has_line '  old  test-s.sh  <- exit 3; no result line: the checks after that did not run. The end of its output:'
expect "stopped: the end of its output" has_line '      | about to stop'
suite skills/s/scripts/test-s.sh <<'EOS'
check "the first" test "$(cat "$HERE/version")" = 2
if [ "$(cat "$HERE/version")" = 1 ]; then exit 3; fi
check "the second" true
finish
EOS
run HEAD s
expect "stopped after a FAIL line: exit 0" exited 0
expect "stopped after a FAIL line: said all the same" has 'the checks after that did not run'
suite skills/s/scripts/test-s.sh <<'EOS'
check "one" true
if [ "$(cat "$HERE/version")" = 2 ]; then exit 3; fi
check "two" false
finish
EOS
run HEAD s
expect "the working tree stops, without a FAIL line: exit 1" exited 1
expect "the working tree stops: said" has 'a suite does not pass with the working tree'

echo "== a name that fails more than once"
repo twice
mkdir -p skills/t/scripts
echo 1 >skills/t/scripts/version
suite skills/t/scripts/test-t.sh <<'EOS'
check "the same name" test "$(cat "$HERE/version")" = 2
check "the same name" test "$(cat "$HERE/version")" = 2
check "the same name" false
printf '  FAIL - a\ttab\n'
finish
EOS
suite skills/t/scripts/test-u.sh <<<'check "the same name" true; finish'
commit old
echo 2 >skills/t/scripts/version
run HEAD t
expect "twice: the old version only" has_line '  test-t.sh: the same name  (2 times)'
expect "twice: once with both" has_line '  test-t.sh: the same name'
expect "twice: a name with a tab" has_line "  test-t.sh: a$(printf '\t')tab"
expect "twice: not in the other suite" lacks '  test-u.sh: the same name'

echo "== bytes that are not UTF-8"
# A locale in which LC_ALL=C makes a difference: awk trips on such a byte there. In others these
# checks would pass without it.
UTF8_LOCALE=
for l in en_US.UTF-8 C.UTF-8 $(locale -a 2>/dev/null | LC_ALL=C grep -iE 'utf-?8'); do
	if ! printf 'FAIL\ta\377b\n' | LC_ALL="$l" awk '{ sub(/\t.*/, ""); print }' >/dev/null 2>&1; then
		UTF8_LOCALE="$l"
		break
	fi
done
if [ -z "$UTF8_LOCALE" ]; then
	echo "  skip - bytes that are not UTF-8 (no locale here in which awk trips on them)"
else
	suite skills/t/scripts/test-t.sh <<'EOS'
if [ "$(cat "$HERE/version")" = 1 ]; then F=1; printf '  FAIL - a\377b\n'; else check "one" true; echo; printf '  skip - c\377d\n'; fi
check "two" true
finish
EOS
	LC_ALL="$UTF8_LOCALE" run HEAD t test-t.sh
	expect "a name that is not UTF-8: exit 0" exited 0
	expect "a name that is not UTF-8: named" has_line "$(printf '  test-t.sh: a\377b')"
	expect "a skipped check that is not UTF-8: named" has_line "$(printf '  test-t.sh: skip - c\377d')"
fi

echo "== names and usage"
repo names
suite skills/alpha/scripts/test-a.sh <<<'check "one" true; finish'
mkdir -p skills/bare && echo x >skills/bare/SKILL.md
commit first
suite skills/fresh/scripts/test-f.sh <<<'check "one" true; finish'
ln -s alpha skills/linked
mkdir skills/inside && ln -s ../alpha/scripts skills/inside/scripts
NO_SKILL="no such directory in skills/ (names are case-sensitive)"
expect "skill in another case" refused "$NO_SKILL: 'Alpha'" HEAD Alpha
expect "skill that is not there" refused "$NO_SKILL: 'gamma'" HEAD gamma
expect "skill that is a link" refused "a symbolic link, or its scripts/ is one: 'linked'" HEAD linked
expect "skill whose scripts/ is a link" refused "a symbolic link, or its scripts/ is one: 'inside'" HEAD inside
expect "skill with a slash" refused "not the name of a skill: 'alpha/scripts'" HEAD alpha/scripts
expect "skill .." refused "not the name of a skill: '..'" HEAD ..
expect "empty skill" refused "not the name of a skill: ''" HEAD ''
expect "skill that the old version does not have" refused "no skills/fresh/ in " HEAD fresh
expect "skill without a suite" refused "no scripts/test-*.sh in skills/bare/" HEAD bare
expect "suite in another case" refused "no such suite in skills/alpha/scripts/" HEAD alpha test-A.sh
expect "suite that is not there" refused "no such suite in skills/alpha/scripts/" HEAD alpha test-b.sh
expect "suite with a path" refused "not the name of a suite in skills/alpha/scripts/" HEAD alpha scripts/test-a.sh
expect "a file that is no suite" refused "not the name of a suite (test-*.sh): 'tool.sh'" HEAD alpha tool.sh
expect "not a commit" refused "not a commit: nope" nope alpha
expect "an option as the commit" refused "not a commit: '--all'" -- --all alpha
expect "no skill" refused "name a commit and a skill" HEAD
expect "unknown option" refused "unknown option: --nope" --nope HEAD alpha
expect "--bash without a value" refused "--bash needs a value" HEAD alpha --bash
run --help
expect "--help: the usage" has_line '# Exit status:'
expect "--help: exit 0" exited 0
no_code() { ! has 'set -euo'; }
expect "--help: stops at the end of the comment" no_code
mkdir "$W/nogit" && cd "$W/nogit" || exit 2
expect "not in a git working tree" refused "not in a git working tree" HEAD alpha
cp "$SCRIPT" "$W/nogit/suite-diff.sh"
cd "$R" || exit 2
KEEP="$SCRIPT"
SCRIPT="$W/nogit/suite-diff.sh"
expect "no test-all.sh next to it" refused "no test-all.sh next to this script" HEAD alpha
SCRIPT="$KEEP"

echo "== the caller's settings"
repo caller
mkdir -p skills/c/scripts
echo 1 >skills/c/scripts/version
suite skills/c/scripts/test-c.sh <<'EOS'
echo "bash=${FAKE_BASH:-path} python=${PYTHON:-path}" >"$MARKS/env"
check "one" test "$(cat "$HERE/version")" = 2
finish
EOS
commit old
echo 2 >skills/c/scripts/version
HEAD_BEFORE="$(git rev-parse HEAD)"
same_head() { exited 0 && [ "$(git rev-parse HEAD)" = "$HEAD_BEFORE" ] && [ "$(git status --porcelain)" = ' M skills/c/scripts/version' ]; }
GIT_DIR="$R/.git" GIT_WORK_TREE="$R" run HEAD c
expect "with GIT_DIR set (a hook): the repository gets no commit" same_head
mkdir "$W/hooks"
printf '#!/bin/sh\nexit 1\n' >"$W/hooks/pre-commit"
chmod +x "$W/hooks/pre-commit"
printf '[core]\n\thooksPath = %s\n\texcludesFile = %s\n[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = false\n' \
	"$W/hooks" "$W/excludes" >"$GIT_CONFIG_GLOBAL"
echo 'scripts' >"$W/excludes"
run HEAD c
expect "with a hook that refuses, signing that fails and an ignore file that names scripts/: exit 0" exited 0
: >"$GIT_CONFIG_GLOBAL"
# A TMPDIR inside the repository under test, and a git init that fails: git finds the repository above.
cat >"$FAKEBIN/git" <<EOS
#!/bin/sh
for a in "\$@"; do [ "\$a" != init ] || exit 1; done
exec "$(command -v git)" "\$@"
EOS
chmod +x "$FAKEBIN/git"
mkdir "$R/inside"
TMPDIR="$R/inside" run HEAD c
rm "$FAKEBIN/git"
expect "git init fails: exit 2" exited 2
expect "git init fails: said" has 'suite-diff.sh: could not make a repository of the old version'
rmdir "$R/inside"
no_commit() { [ "$(git rev-parse HEAD)" = "$HEAD_BEFORE" ] && [ "$(git status --porcelain)" = ' M skills/c/scripts/version' ]; }
expect "git init fails: the repository above gets no commit" no_commit
mkdir "$W/other" "$R/rel"
printf '#!/bin/sh\nFAKE_BASH=other exec "%s" "$@"\n' "$(command -v bash)" >"$W/other/mybash"
chmod +x "$W/other/mybash"
run --bash ../other/mybash --python "$(command -v python3)" HEAD c
expect "--bash with a relative path, and --python" test "$(cat "$MARKS/env")" = "bash=other python=$(command -v python3)"
TMPDIR=rel run HEAD c
expect "with a relative TMPDIR: exit 0" exited 0
expect "with a relative TMPDIR: nothing is left" test -z "$(ls "$R/rel")"
rmdir "$R/rel"

echo "== a failure of the script is exit 2, not 1"
run --bash /bin/cat HEAD c
expect "test-all.sh refuses: exit 2" exited 2
expect "test-all.sh refuses: its message, and which version" has 'suite-diff.sh: test-all.sh ended with 2 for the old version'
expect "test-all.sh refuses: its own words" has 'not a bash?'
FAKE_MKTEMP_FAIL=1 run HEAD c
expect "no temporary directory: exit 2" exited 2
expect "no temporary directory: said" has 'could not create a temporary directory'
# fails NAME: a command of this name that fails comes first in PATH.
fails() {
	printf '#!/bin/sh\nexit 1\n' >"$FAKEBIN/$1"
	chmod +x "$FAKEBIN/$1"
	run HEAD c
	rm "$FAKEBIN/$1"
}
fails tar
expect "tar fails: exit 2" exited 2
expect "tar fails: said" has 'could not take skills/c of '
fails comm
expect "a command that fails: exit 2" exited 2
expect "a command that fails: said" has 'suite-diff.sh: a command failed on line '
expect "a command that fails: work directory removed" test ! -e "$W/tmp/suite-diff.fixed"

# The reader closes the pipe after the first line; the suite takes longer than that.
suite skills/c/scripts/test-c.sh <<<'sleep 1; check "one" false; finish'
: >"$MKTEMP_LOG"
OUT="$({ PATH="$FAKEBIN:$PATH" "$BASH" "$SCRIPT" HEAD c 2>/dev/null; echo "$?" >"$W/rc"; } | head -1)"
RC="$(cat "$W/rc")"
expect "a closed pipe: exit 141" exited 141
expect "a closed pipe: work directories removed" cleaned

echo "== signals"
# These end by themselves after 30 seconds, in case the script under test leaves them running.
suite skills/c/scripts/test-c.sh <<'EOS'
echo $$ >>"$MARKS/pids"
sleep 30 &
echo $! >>"$MARKS/pids"
wait
EOS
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
	[ "$(LC_ALL=C wc -l <"$MARKS/pids")" -ge 2 ] || return 1
	while read -r pid; do
		stat="$(ps -o stat= -p "$pid")" || continue
		case "$stat" in '' | Z*) ;; *) return 1 ;; esac
	done <"$MARKS/pids"
}
# soon: the script did not wait for the suite to end by itself.
soon() { [ "$TOOK" -lt 20 ]; }
# signalled SIG: start the script, send SIG once the suite runs, and wait for its end. With GROUP=1 to
# its process group, as Ctrl-C in a terminal does.
signalled() {
	local pid tries=0
	: >"$MARKS/pids"
	: >"$MKTEMP_LOG"
	PATH="$FAKEBIN:$PATH" python3 "$W/start.py" "$BASH" "$SCRIPT" HEAD c >"$W/out" 2>&1 &
	pid=$!
	while [ "$(LC_ALL=C wc -l <"$MARKS/pids")" -lt 2 ] && [ "$tries" -lt 100 ]; do
		sleep 0.1
		tries=$((tries + 1))
	done
	kill "-$1" -- "${GROUP:+-}$pid"
	RC=0
	SECONDS=0
	wait "$pid" 2>/dev/null || RC=$?
	TOOK="$SECONDS"
	OUT="$(cat "$W/out")"
}
for pair in INT:130 QUIT:131 TERM:143 HUP:129; do
	sig="${pair%%:*}"
	signalled "$sig"
	expect "$sig: exit ${pair##*:}" exited "${pair##*:}"
	expect "$sig: the suite and what it started are gone" gone
	expect "$sig: they were stopped" soon
	expect "$sig: work directories removed" cleaned
done
GROUP=1 signalled INT
expect "Ctrl-C (INT to the group): exit 130" exited 130
expect "Ctrl-C: the suite and what it started are gone" gone
expect "Ctrl-C: work directories removed" cleaned

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
