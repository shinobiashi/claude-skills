#!/usr/bin/env bash
# Scenario tests for shellcheck-diff.sh in throwaway repositories (no network).
# Usage: bash test-shellcheck-diff.sh [path/to/shellcheck-diff.sh]
# The script runs under the bash that runs this test: `/bin/bash test-shellcheck-diff.sh` checks bash 3.2.
# A fake shellcheck and a fake mktemp come first in PATH: the real shellcheck is not used, and the work
# directory of the script is a fixed path in the scratch directory, checked after every run.
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/shellcheck-diff.sh}"
[ -f "$SCRIPT" ] || { echo "no such file: $SCRIPT" >&2; exit 2; }
SCRIPT="$(cd "$(dirname "$SCRIPT")" && pwd)/$(basename "$SCRIPT")"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

# Git in the scratch repositories ignores the user's configuration (signing, hooks, default branch).
export GIT_CONFIG_GLOBAL="$W/gitconfig"
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
: >"$GIT_CONFIG_GLOBAL"

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
show() { printf '%s\n' "$OUT" | LC_ALL=C sed 's/^/         | /'; }
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the writer with
# SIGPIPE, and a match reads as none. LC_ALL=C: the output may hold bytes that are not UTF-8.
has()   { if LC_ALL=C grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; show; fi }
hasnt() { if LC_ALL=C grep -qF -- "$2" <<<"$OUT"; then bad "$1 (unexpected line: $2)"; show; else ok "$1"; fi }
# has_line LABEL LINE: a whole line of the output is LINE.
has_line() { if LC_ALL=C grep -qxF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; show; fi }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; show; fi }
# logged LABEL LINE / not_logged LABEL LINE: a whole line of the fake shellcheck's log is (is not) LINE.
logged() { if LC_ALL=C grep -qxF -- "$2" "$SC_LOG"; then ok "$1"; else bad "$1 (not in the shellcheck log: $2)"; LC_ALL=C sed 's/^/         | /' "$SC_LOG"; fi }
not_logged() { if LC_ALL=C grep -qxF -- "$2" "$SC_LOG"; then bad "$1 (in the shellcheck log: $2)"; LC_ALL=C sed 's/^/         | /' "$SC_LOG"; else ok "$1"; fi }
# called LABEL N: the fake shellcheck ran N times.
called() {
	local n
	n="$(LC_ALL=C grep -c '^end$' "$SC_LOG")"
	if [ "$n" -eq "$2" ]; then ok "$1"; else bad "$1 (shellcheck ran $n times, expected $2)"; fi
}
# cleaned LABEL: the work directory was made in this run, and it is gone.
cleaned() {
	if LC_ALL=C grep -qxF -- "$TMP_DIR" "$MKTEMP_LOG"; then ok "$1: work directory made"; else bad "$1: work directory made (mktemp was not run)"; fi
	if [ "$LEFT" = 0 ]; then ok "$1: work directory removed"; else bad "$1: work directory removed (left: $TMP_DIR)"; fi
}

# Fakes ------------------------------------------------------------------------------------------

FAKEBIN="$W/bin"
mkdir -p "$FAKEBIN" "$W/tmp"
export SC_LOG="$W/shellcheck.log"
export MKTEMP_LOG="$W/mktemp.log"
# Matches the clean-up guard of the script (it removes only */shellcheck-diff.*).
export TMP_DIR="$W/tmp/shellcheck-diff.fixed"

# A fake shellcheck: reads each file given, relative to the current directory, and prints a finding in
# the gcc format for each line holding "# FIND: <severity> <code> <message>" (the column is where "#"
# is). "@NEXT@" in a message becomes the number of the next line, as SC2032 names a line ("... on line
# 12."). "# FIND-IF-MISSING: <path> <severity> <code> <message>" prints the finding only when <path>
# (relative to the current directory) does not exist, as -x does for a file that `source` cannot read.
# Exits 1 if it printed a finding, as shellcheck does. Logs its directory and arguments.
# FAKE_SC_SLEEP, FAKE_SC_STDERR, FAKE_SC_EXTRA (a line before the findings) and FAKE_SC_EXIT change it.
cat >"$FAKEBIN/shellcheck" <<'EOF'
#!/usr/bin/env bash
export LC_ALL=C
{ printf 'cwd=%s\n' "$PWD"; printf 'arg=%s\n' "$@"; echo end; } >>"$SC_LOG"
if [ -n "${FAKE_SC_SLEEP:-}" ]; then echo started >>"$SC_LOG.started"; sleep "$FAKE_SC_SLEEP"; fi
[ -z "${FAKE_SC_STDERR:-}" ] || echo "$FAKE_SC_STDERR" >&2
[ -z "${FAKE_SC_EXTRA:-}" ] || echo "$FAKE_SC_EXTRA"
[ -z "${FAKE_SC_EXIT:-}" ] || exit "$FAKE_SC_EXIT"
rc=0
skip=
for a in "$@"; do
	if [ -n "$skip" ]; then skip=; continue; fi
	case "$a" in
		-f) skip=1; continue ;;
		-*) continue ;;
	esac
	if [ ! -f "$a" ]; then echo "$a: $a: openBinaryFile: does not exist (No such file or directory)"; exit 2; fi
	n=0
	while IFS= read -r line || [ -n "$line" ]; do
		n=$((n + 1))
		case "$line" in
			*'# FIND-IF-MISSING: '*)
				pre="${line%%'# FIND-IF-MISSING: '*}"
				rest="${line#*'# FIND-IF-MISSING: '}"
				need="${rest%% *}"
				rest="${rest#* }"
				[ ! -e "$need" ] || continue
				;;
			*'# FIND: '*)
				pre="${line%%'# FIND: '*}"
				rest="${line#*'# FIND: '}"
				;;
			*) continue ;;
		esac
		sev="${rest%% *}"
		rest="${rest#* }"
		code="${rest%% *}"
		msg="${rest#* }"
		msg="${msg//@NEXT@/$((n + 1))}"
		printf '%s:%d:%d: %s: %s [%s]\n' "$a" "$n" $((${#pre} + 1)) "$sev" "$msg" "$code"
		rc=1
	done <"$a"
done
exit "$rc"
EOF
# A fake mktemp: makes TMP_DIR (it must not exist yet) and logs it. FAKE_MKTEMP_BLOCK: a directory made
# in it, where the script will want to write a file.
cat >"$FAKEBIN/mktemp" <<'EOF'
#!/bin/sh
mkdir "$TMP_DIR" || exit 1
[ -z "${FAKE_MKTEMP_BLOCK:-}" ] || mkdir "$TMP_DIR/$FAKE_MKTEMP_BLOCK" || exit 1
echo "$TMP_DIR" >>"$MKTEMP_LOG"
echo "$TMP_DIR"
EOF
chmod +x "$FAKEBIN/shellcheck" "$FAKEBIN/mktemp"

# Findings, as the real shellcheck words them.
F_QUOTE='note SC2086 Double quote to prevent globbing and word splitting.'
F_UNUSED='warning SC2034 x appears unused. Verify use (or export if used externally).'
F_CD="warning SC2164 Use 'cd ... || exit' or 'cd ... || return' in case cd fails."
F_UNSET='warning SC2154 v is referenced but not assigned.'
F_SHEBANG="error SC2148 Tips depend on target shell and yours is unknown. Add a shebang or a 'shell' directive."
# The line the script prints for a finding: gcc_line PATH FINDING.
gcc_line() {
	local sev="${2%% *}" rest="${2#* }"
	printf '%s: %s: %s [%s]' "$1" "$sev" "${rest#* }" "${rest%% *}"
}

# Repositories -----------------------------------------------------------------------------------

N=0
# put FILE LINE...: write the lines to FILE in $REPO.
put() {
	local f="$REPO/$1"
	shift
	mkdir -p "$(dirname "$f")"
	printf '%s\n' "$@" >"$f"
}
# commit MESSAGE: commit everything in $REPO.
commit() { git -C "$REPO" add -A && git -C "$REPO" commit -q -m "$1"; }
# fresh: a new repository, committed on main, with origin/main at that commit. alpha has 4 findings
# (2 in scripts/a.sh, 1 in scripts/b.sh, 1 in templates/t.sh) and a text file with a marker that is not
# a script; alpha-extra (alpha is a prefix of its name) has 1; beta has 1; gamma has no *.sh.
fresh() {
	N=$((N + 1))
	REPO="$W/repo.$N"
	mkdir -p "$REPO"
	git -C "$REPO" init -q -b main
	put skills/alpha/SKILL.md alpha
	put skills/alpha/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE" ": # FIND: $F_UNUSED"
	put skills/alpha/scripts/b.sh '#!/usr/bin/env bash' ": # FIND: $F_CD"
	put skills/alpha/templates/t.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE"
	put skills/alpha/notes.txt 'not a script'
	put skills/alpha-extra/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE"
	put skills/beta/SKILL.md beta
	put skills/beta/scripts/c.sh ": # FIND: $F_SHEBANG"
	put skills/gamma/SKILL.md gamma
	commit base
	git -C "$REPO" update-ref refs/remotes/origin/main HEAD
	TOP="$(cd "$REPO" && pwd -P)"
	SHORT="$(git -C "$REPO" rev-parse --short HEAD)"
}
# run ARGS...: the script, run from $REPO (or RUN_DIR), with the fakes first in PATH (or RUN_PATH);
# its stdout and stderr in $OUT, its status in $RC. LEFT=1 if the work directory is left behind (it is
# removed then, so that the next run can make it).
run() {
	: >"$SC_LOG"
	: >"$MKTEMP_LOG"
	rm -rf "$TMP_DIR"
	OUT="$(cd "${RUN_DIR:-$REPO}" && PATH="${RUN_PATH:-$FAKEBIN:$PATH}" "$BASH" "$SCRIPT" "$@" 2>&1)"
	RC=$?
	LEFT=0
	if [ -e "$TMP_DIR" ]; then LEFT=1; rm -rf "$TMP_DIR"; fi
}

echo "shellcheck-diff.sh ($BASH_VERSION)"

# Unchanged --------------------------------------------------------------------------------------

fresh
run alpha
status "unchanged: exit 0" 0
has_line "unchanged: the tree is the repository" "shellcheck-diff.sh: $TOP"
has_line "unchanged: the old version is origin/main" "  old version: $SHORT (origin/main)"
has_line "unchanged: alpha has 4 findings in both (templates/ included)" "  alpha: 4 -> 4"
has_line "unchanged: nothing added" "shellcheck-diff.sh: no finding added since $SHORT"
hasnt "unchanged: no NEW section" "NEW:"
hasnt "unchanged: no GONE section" "GONE"
called "unchanged: shellcheck ran on both versions" 2
logged "unchanged: shellcheck ran in the working tree" "cwd=$TOP"
logged "unchanged: shellcheck ran in the old version" "cwd=$TMP_DIR/old"
logged "unchanged: with --norc" "arg=--norc"
logged "unchanged: with -x" "arg=-x"
logged "unchanged: in the gcc format" "arg=gcc"
logged "unchanged: a path relative to the root" "arg=skills/alpha/scripts/a.sh"
logged "unchanged: a script under templates/" "arg=skills/alpha/templates/t.sh"
not_logged "unchanged: not a file that is not *.sh" "arg=skills/alpha/notes.txt"
not_logged "unchanged: not a path in the working tree" "arg=$TOP/skills/alpha/scripts/a.sh"
not_logged "unchanged: not a path in the old version" "arg=$TMP_DIR/old/skills/alpha/scripts/a.sh"
not_logged "unchanged: not another skill whose name alpha begins" "arg=skills/alpha-extra/scripts/a.sh"
cleaned "unchanged"

# Line and column ----------------------------------------------------------------------------------

fresh
put skills/alpha/scripts/a.sh '#!/usr/bin/env bash' '' '' ": # FIND: $F_QUOTE" "    : # FIND: $F_UNUSED"
put skills/alpha/scripts/b.sh '#!/usr/bin/env bash' '#' ": # FIND: $F_CD"
run alpha
status "lines and columns moved: exit 0" 0
has_line "lines and columns moved: same count" "  alpha: 4 -> 4"
hasnt "lines and columns moved: nothing new" "NEW:"
hasnt "lines and columns moved: nothing gone" "GONE"

# Added ----------------------------------------------------------------------------------------------

fresh
put skills/alpha/scripts/b.sh '#!/usr/bin/env bash' ": # FIND: $F_CD" ": # FIND: $F_UNSET"
run alpha
status "a new finding: exit 1" 1
has_line "a new finding: counted" "  alpha: 4 -> 5"
has_line "a new finding: NEW section" "NEW: 1 finding(s) added"
has_line "a new finding: the line" "  +1 (0 -> 1)  $(gcc_line skills/alpha/scripts/b.sh "$F_UNSET")"
has_line "a new finding: summary" "shellcheck-diff.sh: 1 finding(s) added since $SHORT"
hasnt "a new finding: no GONE section" "GONE"
cleaned "a new finding"

fresh
put skills/alpha/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE" ": # FIND: $F_UNUSED" ": # FIND: $F_QUOTE"
run alpha
status "one finding twice: exit 1" 1
has_line "one finding twice: the line with both counts" "  +1 (1 -> 2)  $(gcc_line skills/alpha/scripts/a.sh "$F_QUOTE")"

fresh
put skills/alpha/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE" ": # FIND: $F_UNUSED" ": # FIND: $F_QUOTE" ": # FIND: $F_QUOTE"
run alpha
status "one finding three times: exit 1" 1
has_line "one finding three times: +2" "  +2 (1 -> 3)  $(gcc_line skills/alpha/scripts/a.sh "$F_QUOTE")"
has_line "one finding three times: counted as 2" "NEW: 2 finding(s) added"

fresh
put skills/alpha/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE" ": # FIND: $F_UNUSED" ": # FIND: $F_CD"
put skills/alpha/scripts/b.sh '#!/usr/bin/env bash'
run alpha
status "a finding moved to another file: exit 1" 1
has_line "a finding moved to another file: the same count" "  alpha: 4 -> 4"
has_line "a finding moved to another file: new in a.sh" "  +1 (0 -> 1)  $(gcc_line skills/alpha/scripts/a.sh "$F_CD")"
has_line "a finding moved to another file: gone from b.sh" "  -1 (1 -> 0)  $(gcc_line skills/alpha/scripts/b.sh "$F_CD")"

fresh
put skills/alpha/templates/t.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE" ": # FIND: $F_UNSET"
run alpha
status "a new finding under templates/: exit 1" 1
has_line "a new finding under templates/: the line" "  +1 (0 -> 1)  $(gcc_line skills/alpha/templates/t.sh "$F_UNSET")"

fresh
put skills/alpha/scripts/new.sh '#!/usr/bin/env bash' ": # FIND: $F_UNSET"
run alpha
status "an untracked script: exit 1" 1
has_line "an untracked script: its finding" "  +1 (0 -> 1)  $(gcc_line skills/alpha/scripts/new.sh "$F_UNSET")"

# Gone ----------------------------------------------------------------------------------------------

fresh
put skills/alpha/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE"
run alpha
status "a finding gone: exit 0" 0
has_line "a finding gone: counted" "  alpha: 4 -> 3"
has_line "a finding gone: GONE section" "GONE (for reference): 1 finding(s) fewer"
has_line "a finding gone: the line" "  -1 (1 -> 0)  $(gcc_line skills/alpha/scripts/a.sh "$F_UNUSED")"
hasnt "a finding gone: no NEW section" "NEW:"
has_line "a finding gone: nothing added" "shellcheck-diff.sh: no finding added since $SHORT"
cleaned "a finding gone"

fresh
git -C "$REPO" rm -q skills/alpha/scripts/b.sh
run alpha
status "a script deleted: exit 0" 0
has_line "a script deleted: its finding is gone" "  -1 (1 -> 0)  $(gcc_line skills/alpha/scripts/b.sh "$F_CD")"

# Deleted outside git: still tracked, gone from the working tree.
fresh
rm "$REPO/skills/alpha/scripts/b.sh"
run alpha
status "a script removed with rm: exit 0" 0
has_line "a script removed with rm: its finding is gone" "  -1 (1 -> 0)  $(gcc_line skills/alpha/scripts/b.sh "$F_CD")"

# Not checked ----------------------------------------------------------------------------------------

fresh
put skills/alpha-extra/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE" ": # FIND: $F_UNSET"
put skills/alpha/notes.txt ": # FIND: $F_UNSET"
run alpha
status "another skill and a text file changed: exit 0" 0
hasnt "another skill and a text file changed: not alpha-extra" "alpha-extra"
hasnt "another skill and a text file changed: not notes.txt" "notes.txt"

# A link committed in the old version and kept, and an untracked link, are not scripts of their own.
fresh
printf '%s\n' 'skills/alpha/ignored/' >"$REPO/.gitignore"
ln -s b.sh "$REPO/skills/alpha/scripts/old-link.sh"
commit "ignore and link"
git -C "$REPO" update-ref refs/remotes/origin/main HEAD
SHORT="$(git -C "$REPO" rev-parse --short HEAD)"
put skills/alpha/ignored/x.sh ": # FIND: $F_UNSET"
ln -s a.sh "$REPO/skills/alpha/scripts/link.sh"
run alpha
status "an ignored script and links: exit 0" 0
has_line "an ignored script and links: same count" "  alpha: 4 -> 4"
hasnt "an ignored script and links: not the ignored script" "ignored/x.sh"
hasnt "an ignored script and links: not the links" "link.sh"
not_logged "an ignored script and links: the new link is not checked" "arg=skills/alpha/scripts/link.sh"
not_logged "an ignored script and links: the old link is not checked" "arg=skills/alpha/scripts/old-link.sh"

# A merge that stopped on a conflict: git ls-files lists the path once for each stage, and the file
# is still checked once.
fresh
git -C "$REPO" switch -q -c other
put skills/alpha/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE" ": # FIND: $F_UNUSED" ": # FIND: $F_UNSET"
commit other
git -C "$REPO" switch -q main
put skills/alpha/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE" ": # FIND: $F_UNUSED" ": # FIND: $F_CD"
commit "main side"
git -C "$REPO" merge -q other >/dev/null 2>&1
run alpha
status "a conflict: exit 1" 1
has_line "a conflict: counted once" "  alpha: 4 -> 6"
has_line "a conflict: one side" "  +1 (0 -> 1)  $(gcc_line skills/alpha/scripts/a.sh "$F_CD")"
has_line "a conflict: the other side" "  +1 (0 -> 1)  $(gcc_line skills/alpha/scripts/a.sh "$F_UNSET")"
hasnt "a conflict: the old findings not doubled" "(1 -> 3)"

# Line numbers in a message ---------------------------------------------------------------------------

F_SUDO="note SC2032 This function can't be invoked via sudo on line @NEXT@."
F_PARSE="error SC1072 Unexpected keyword (line @NEXT@, column 7)."
fresh
put skills/alpha/scripts/b.sh '#!/usr/bin/env bash' ": # FIND: $F_CD" ": # FIND: $F_SUDO" ": # FIND: $F_PARSE"
commit "line numbers in messages"
git -C "$REPO" update-ref refs/remotes/origin/main HEAD
SHORT="$(git -C "$REPO" rev-parse --short HEAD)"
put skills/alpha/scripts/b.sh '#!/usr/bin/env bash' '' '' ": # FIND: $F_CD" ": # FIND: $F_SUDO" ": # FIND: $F_PARSE"
run alpha
status "messages naming a line that moved: exit 0" 0
has_line "messages naming a line that moved: same count" "  alpha: 6 -> 6"
hasnt "messages naming a line that moved: nothing new" "NEW:"
put skills/alpha/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE" ": # FIND: $F_UNUSED" ": # FIND: $F_SUDO"
run alpha
status "a new message naming a line: exit 1" 1
has_line "a new message naming a line: without the number" "  +1 (0 -> 1)  skills/alpha/scripts/a.sh: note: This function can't be invoked via sudo on line N. [SC2032]"

# Files that source reads ------------------------------------------------------------------------------

# beta reads a file of alpha and a file at the top: with -x, shellcheck finds them in the old version
# as in the working tree, whatever skills are named and in whatever order.
F_FOLLOW="warning SC1091 Not following: the file was not found."
fresh
put skills/alpha/scripts/lib.sh '#!/usr/bin/env bash' 'v=1'
put lib/common.sh 'w=1'
put skills/beta/scripts/c.sh ": # FIND: $F_SHEBANG" ": # FIND-IF-MISSING: skills/alpha/scripts/lib.sh $F_FOLLOW" ": # FIND-IF-MISSING: lib/common.sh $F_FOLLOW"
commit "beta reads other files"
git -C "$REPO" update-ref refs/remotes/origin/main HEAD
run beta
status "source in another skill: exit 0" 0
has_line "source in another skill: same count" "  beta: 1 -> 1"
hasnt "source in another skill: not missing in the old version" "SC1091"
run beta alpha
status "source in another skill, named first: exit 0" 0
hasnt "source in another skill, named first: not missing in the old version" "SC1091"

# Skills -----------------------------------------------------------------------------------------------

fresh
run alpha beta gamma alpha/
status "three skills: exit 0" 0
has_line "three skills: alpha" "  alpha: 4 -> 4"
has_line "three skills: beta" "  beta: 1 -> 1"
has_line "three skills: gamma (no script)" "  gamma: 0 -> 0"
called "three skills: shellcheck ran twice for each skill with a script" 4

fresh
run gamma
status "a skill without a script: exit 0" 0
called "a skill without a script: shellcheck not run" 0
has_line "a skill without a script: no finding" "  gamma: 0 -> 0"

fresh
put skills/beta/scripts/c.sh ": # FIND: $F_SHEBANG" ": # FIND: $F_UNSET"
run alpha beta
status "two skills, one with a new finding: exit 1" 1
has_line "two skills, one with a new finding: alpha unchanged" "  alpha: 4 -> 4"
has_line "two skills, one with a new finding: beta" "  beta: 1 -> 2"
has_line "two skills, one with a new finding: the line" "  +1 (0 -> 1)  $(gcc_line skills/beta/scripts/c.sh "$F_UNSET")"

# A name that would be a wildcard to git is taken as it is.
fresh
put 'skills/glob*/scripts/g.sh' '#!/usr/bin/env bash' ": # FIND: $F_QUOTE"
put skills/globber/scripts/h.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE"
put 'skills/br[a]/scripts/k.sh' '#!/usr/bin/env bash' ": # FIND: $F_QUOTE"
commit globs
git -C "$REPO" update-ref refs/remotes/origin/main HEAD
put skills/globber/scripts/h.sh '#!/usr/bin/env bash' ": # FIND: $F_UNSET"
run 'glob*' 'br[a]'
status "names with * and []: exit 0" 0
has_line "names with * and []: glob* alone" "  glob*: 1 -> 1"
has_line "names with * and []: br[a] (a wildcard that does not match itself)" "  br[a]: 1 -> 1"
hasnt "names with * and []: not the skill glob* would match" "globber"
not_logged "names with * and []: globber not checked" "arg=skills/globber/scripts/h.sh"

# A skill that is not in the old version.
fresh
put skills/delta/scripts/d.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE" ": # FIND: $F_UNSET"
commit delta
run --base origin/main delta
status "a skill not in --base: exit 1" 1
has "a skill not in --base: said so" "  delta: 0 -> 2 (not in $SHORT: every finding counts as added)"
has_line "a skill not in --base: every finding is new (1)" "  +1 (0 -> 1)  $(gcc_line skills/delta/scripts/d.sh "$F_QUOTE")"
has_line "a skill not in --base: every finding is new (2)" "  +1 (0 -> 1)  $(gcc_line skills/delta/scripts/d.sh "$F_UNSET")"
called "a skill not in --base: shellcheck ran only on the working tree" 1

# The old version -------------------------------------------------------------------------------------

# origin/main removed a finding after the branch was made: the branch, which still has it, is
# compared with the commit it was made from.
fresh
git -C "$REPO" switch -q -c feature
git -C "$REPO" switch -q main
put skills/alpha/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE"
commit "fix on main"
git -C "$REPO" update-ref refs/remotes/origin/main HEAD
MAIN_SHORT="$(git -C "$REPO" rev-parse --short HEAD)"
git -C "$REPO" switch -q feature
run alpha
status "origin/main moved on: exit 0" 0
has_line "origin/main moved on: the merge-base" "  old version: $SHORT (merge-base of origin/main $MAIN_SHORT and HEAD)"
has_line "origin/main moved on: same count" "  alpha: 4 -> 4"
run --base "$SHORT" alpha
status "--base an ancestor: exit 0" 0
has_line "--base an ancestor: that commit" "  old version: $SHORT ($SHORT)"
run "--base=origin/main" alpha
status "--base=REF: exit 0" 0
has_line "--base=REF: the merge-base" "  old version: $SHORT (merge-base of origin/main $MAIN_SHORT and HEAD)"

# An older --base: the findings added since then are new.
fresh
FIRST="$SHORT"
put skills/alpha/scripts/b.sh '#!/usr/bin/env bash' ": # FIND: $F_CD" ": # FIND: $F_UNSET"
commit "add a finding"
git -C "$REPO" update-ref refs/remotes/origin/main HEAD
run alpha
status "committed on origin/main: exit 0" 0
run --base "$FIRST" alpha
status "--base before the commit: exit 1" 1
has_line "--base before the commit: the line" "  +1 (0 -> 1)  $(gcc_line skills/alpha/scripts/b.sh "$F_UNSET")"

# Where it runs ----------------------------------------------------------------------------------------

fresh
RUN_DIR="$REPO/skills/alpha/scripts"
run alpha
unset RUN_DIR
status "from a subdirectory: exit 0" 0
has_line "from a subdirectory: the top of the tree" "shellcheck-diff.sh: $TOP"
logged "from a subdirectory: shellcheck ran at the top" "cwd=$TOP"

fresh
OTHER="$W/other.$N"
mkdir -p "$OTHER"
git -C "$OTHER" init -q -b main
RUN_DIR="$OTHER"
run alpha
unset RUN_DIR
status "a repository without skills/: exit 2" 2
has "a repository without skills/: said so" "no skills/ directory at the top of the working tree"

mkdir -p "$W/nogit"
RUN_DIR="$W/nogit"
OUT="$(cd "$RUN_DIR" && GIT_CEILING_DIRECTORIES="$W" PATH="$FAKEBIN:$PATH" "$BASH" "$SCRIPT" alpha 2>&1)"
RC=$?
unset RUN_DIR
status "outside a repository: exit 2" 2
has "outside a repository: said so" "not in a git working tree"

# Usage errors ---------------------------------------------------------------------------------------

fresh
run
status "no name: exit 2" 2
has "no name: said so" "name at least one skill"

run nope ../alpha '' alpha/scripts . alpha
status "bad names: exit 2" 2
has_line "bad names: the first" "  'nope': no such directory in skills/ (names are case-sensitive)"
has_line "bad names: a path" "  '../alpha': not the name of a directory"
has_line "bad names: an empty name" "  '': not the name of a directory"
has_line "bad names: a path inside a skill" "  'alpha/scripts': not the name of a directory"
has_line "bad names: a dot" "  '.': not the name of a directory"
hasnt "bad names: not a good name" "  'alpha'"
called "bad names: shellcheck not run" 0
if [ -s "$MKTEMP_LOG" ]; then bad "bad names: no work directory made"; else ok "bad names: no work directory made"; fi

# Names that a check on the file system alone would take, but under which git finds no file: each
# would read as a skill without findings (exit 0) whatever the files hold.
fresh
put skills/alpha/scripts/b.sh '#!/usr/bin/env bash' ": # FIND: $F_CD" ": # FIND: $F_UNSET"
ln -s alpha "$REPO/skills/alias"
printf '%s\n' 'skills/wip/' >"$REPO/.gitignore"
put skills/wip/scripts/w.sh ": # FIND: $F_UNSET"
mkdir -p "$REPO/skills/empty"
# An empty directory whose name, as a wildcard to git, would match alpha.
mkdir -p "$REPO/skills/alph*"
if [ -d "$REPO/skills/Alpha" ]; then CASE_NAME=Alpha; else CASE_NAME=; fi
run ${CASE_NAME:+"$CASE_NAME"} alias wip empty 'alph*'
status "names git finds nothing under: exit 2" 2
if [ -n "$CASE_NAME" ]; then
	has_line "names git finds nothing under: another case" "  'Alpha': no such directory in skills/ (names are case-sensitive)"
else
	ok "names git finds nothing under: another case (skipped: this file system tells cases apart)"
fi
has_line "names git finds nothing under: a link" "  'alias': a symbolic link"
has_line "names git finds nothing under: an ignored skill" "  'wip': git knows of no file under it, now or in $SHORT (ignored, or empty)"
has_line "names git finds nothing under: an empty directory" "  'empty': git knows of no file under it, now or in $SHORT (ignored, or empty)"
has_line "names git finds nothing under: a name with * taken as it is" "  'alph*': git knows of no file under it, now or in $SHORT (ignored, or empty)"
called "names git finds nothing under: shellcheck not run" 0
run alpha
status "names git finds nothing under: the real name finds the finding" 1

# A skill whose files were all deleted (the directory is still there): git knows them in the old
# version, and every finding is gone.
fresh
git -C "$REPO" rm -q -r skills/beta/scripts
mkdir -p "$REPO/skills/beta/scripts"
git -C "$REPO" rm -q skills/beta/SKILL.md
mkdir -p "$REPO/skills/beta"
run beta
status "a skill emptied: exit 0" 0
has_line "a skill emptied: counted" "  beta: 1 -> 0"

run --frobnicate alpha
status "an unknown option: exit 2" 2
has "an unknown option: said so" "unknown option: --frobnicate"

run alpha --base
status "--base without a ref: exit 2" 2
has "--base without a ref: said so" "--base needs a ref"

run --base '' alpha
status "--base with an empty ref: exit 2" 2

run --base no-such-ref alpha
status "--base not a commit: exit 2" 2
has "--base not a commit: said so" "not a commit: no-such-ref"
called "--base not a commit: shellcheck not run" 0

run -- alpha
status "-- before the names: exit 0" 0

run --help
status "--help: exit 0" 0
has "--help: the usage" "bash shellcheck-diff.sh --base <ref> <skill>..."

# Tools that fail ------------------------------------------------------------------------------------

fresh
export FAKE_SC_EXIT=2 FAKE_SC_STDERR="fake shellcheck: cannot read"
run alpha
unset FAKE_SC_EXIT FAKE_SC_STDERR
status "shellcheck exits 2: exit 2" 2
has "shellcheck exits 2: its message" "fake shellcheck: cannot read"
has "shellcheck exits 2: said so" "shellcheck exited with 2"
hasnt "shellcheck exits 2: no result" "no finding added"
cleaned "shellcheck exits 2"

export FAKE_SC_EXIT=3
run alpha
unset FAKE_SC_EXIT
status "shellcheck exits 3: exit 2" 2

export FAKE_SC_EXIT=1
run alpha
unset FAKE_SC_EXIT
status "shellcheck exits 1 without a finding: exit 2" 2
has "shellcheck exits 1 without a finding: said so" "reported no finding"

export FAKE_SC_EXTRA="In skills/alpha/scripts/a.sh line 2:"
run alpha
unset FAKE_SC_EXTRA
status "shellcheck prints another format: exit 2" 2
has "shellcheck prints another format: the line" "In skills/alpha/scripts/a.sh line 2:"

# A script in the old version that git archive did not write: shellcheck cannot read it.
fresh
printf '%s\n' 'skills/alpha/scripts/b.sh export-ignore' >"$REPO/.gitattributes"
commit attributes
git -C "$REPO" update-ref refs/remotes/origin/main HEAD
run alpha
status "a script left out of git archive: exit 2" 2

# Without shellcheck: only the tools the script uses, and the fake mktemp.
TOOLS="$W/tools"
mkdir -p "$TOOLS"
for t in git tar sort sed awk grep cat cp mkdir rm sleep; do ln -sf "$(command -v "$t")" "$TOOLS/$t"; done
# The fake shellcheck starts with `#!/usr/bin/env bash`.
ln -sf "$BASH" "$TOOLS/bash"
ln -sf "$FAKEBIN/mktemp" "$TOOLS/mktemp"
fresh
RUN_PATH="$TOOLS"
run alpha
status "without shellcheck: exit 2" 2
has "without shellcheck: said so" "shellcheck is not installed"
called "without shellcheck: nothing ran" 0
# The same PATH with the fake shellcheck: the tools above are all the script needs.
ln -sf "$FAKEBIN/shellcheck" "$TOOLS/shellcheck"
run alpha
unset RUN_PATH
status "only the tools above and shellcheck: exit 0" 0
rm -f "$TOOLS/shellcheck"

# tar or git archive fails.
FAKETAR="$W/faketar"
mkdir -p "$FAKETAR"
printf '%s\n' '#!/bin/sh' 'cat >/dev/null' 'exit 1' >"$FAKETAR/tar"
export REAL_GIT
REAL_GIT="$(command -v git)"
FAKEGIT="$W/fakegit"
mkdir -p "$FAKEGIT"
# A fake git: fails `git archive`, runs the real git for anything else.
cat >"$FAKEGIT/git" <<'EOF'
#!/bin/sh
for a in "$@"; do
	if [ "$a" = archive ]; then echo "fake git: archive failed" >&2; exit 128; fi
done
exec "$REAL_GIT" "$@"
EOF
chmod +x "$FAKETAR/tar" "$FAKEGIT/git"
fresh
RUN_PATH="$FAKETAR:$FAKEBIN:$PATH"
run alpha
status "tar fails: exit 2" 2
has "tar fails: said so" "could not take $SHORT out (git archive | tar)"
cleaned "tar fails"
RUN_PATH="$FAKEGIT:$FAKEBIN:$PATH"
run alpha
unset RUN_PATH
status "git archive fails: exit 2" 2
has "git archive fails: its message" "fake git: archive failed"
has "git archive fails: said so" "could not take $SHORT out (git archive | tar)"

# A write that fails in a function (the findings of alpha cannot be written): 2, not the 1 of "findings
# were added" that set -e alone would end with.
fresh
export FAKE_MKTEMP_BLOCK=now.1
run alpha
unset FAKE_MKTEMP_BLOCK
status "a write that fails: exit 2" 2
hasnt "a write that fails: no result" "no finding added"
cleaned "a write that fails"

# Clean-up on a signal ---------------------------------------------------------------------------------

# TERM while shellcheck runs: the script stops with 143 and removes the work directory.
fresh
: >"$SC_LOG"
: >"$MKTEMP_LOG"
rm -f "$SC_LOG.started"
rm -rf "$TMP_DIR"
export FAKE_SC_SLEEP=1
(cd "$REPO" && PATH="$FAKEBIN:$PATH" exec "$BASH" "$SCRIPT" alpha >"$W/term.out" 2>&1) &
pid=$!
i=0
while [ ! -s "$SC_LOG.started" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
kill -TERM "$pid"
wait "$pid"
RC=$?
unset FAKE_SC_SLEEP
OUT="$(cat "$W/term.out")"
LEFT=0
if [ -e "$TMP_DIR" ]; then LEFT=1; rm -rf "$TMP_DIR"; fi
status "TERM: exit 143" 143
hasnt "TERM: no result" "no finding added"
cleaned "TERM"

# Output into a pipe that is already closed (`| head` that has exited): SIGPIPE, 141, removed.
fresh
: >"$SC_LOG"
: >"$MKTEMP_LOG"
rm -rf "$TMP_DIR"
# shellcheck disable=SC2016  # expanded by the inner bash
(cd "$REPO" && PATH="$FAKEBIN:$PATH" "$BASH" -c 'sleep 0.5; exec "$0" "$@"' "$BASH" "$SCRIPT" alpha 2>"$W/pipe.err") | true
RC="${PIPESTATUS[0]}"
OUT="$(cat "$W/pipe.err")"
LEFT=0
if [ -e "$TMP_DIR" ]; then LEFT=1; rm -rf "$TMP_DIR"; fi
status "closed pipe: exit 141" 141
cleaned "closed pipe"

# The same, but the parent ignores SIGPIPE (the script cannot trap it then): the write fails, and the
# script ends with 2, not with the 1 of "findings were added".
fresh
: >"$SC_LOG"
: >"$MKTEMP_LOG"
rm -rf "$TMP_DIR"
# shellcheck disable=SC2016  # expanded by the inner bash
(cd "$REPO" && PATH="$FAKEBIN:$PATH" "$BASH" -c 'trap "" PIPE; sleep 0.5; exec "$0" "$@"' "$BASH" "$SCRIPT" alpha 2>"$W/pipe.err") | true
RC="${PIPESTATUS[0]}"
OUT="$(cat "$W/pipe.err")"
LEFT=0
if [ -e "$TMP_DIR" ]; then LEFT=1; rm -rf "$TMP_DIR"; fi
status "closed pipe, SIGPIPE ignored: exit 2" 2
cleaned "closed pipe, SIGPIPE ignored"

# Bytes that are not UTF-8 ------------------------------------------------------------------------------

# Under a UTF-8 locale, a message with bytes that are not UTF-8 is compared like any other: moved to
# another line, it is the same; a new one is listed.
fresh
BYTES="$(printf 'warning SC2154 v\377\376w is referenced but not assigned.')"
put skills/alpha/scripts/b.sh '#!/usr/bin/env bash' ": # FIND: $F_CD" ": # FIND: $BYTES"
commit bytes
git -C "$REPO" update-ref refs/remotes/origin/main HEAD
SHORT="$(git -C "$REPO" rev-parse --short HEAD)"
put skills/alpha/scripts/b.sh '#!/usr/bin/env bash' '' ": # FIND: $F_CD" ": # FIND: $BYTES"
put skills/alpha/scripts/a.sh '#!/usr/bin/env bash' ": # FIND: $F_QUOTE" ": # FIND: $F_UNUSED" ": # FIND: $BYTES"
SAVED_LC_ALL="${LC_ALL-}"
export LC_ALL=en_US.UTF-8
run alpha
if [ -n "$SAVED_LC_ALL" ]; then LC_ALL="$SAVED_LC_ALL"; else unset LC_ALL; fi
status "bytes that are not UTF-8: exit 1" 1
has_line "bytes that are not UTF-8: one added" "NEW: 1 finding(s) added"
has_line "bytes that are not UTF-8: the line" "  +1 (0 -> 1)  $(gcc_line skills/alpha/scripts/a.sh "$BYTES")"
has_line "bytes that are not UTF-8: counted" "  alpha: 5 -> 6"
cleaned "bytes that are not UTF-8"

echo ""
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
