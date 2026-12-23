#!/usr/bin/env bash
# Scenario tests for install.sh in a throwaway repository and target directory (no network).
# Usage: bash test-install.sh [path/to/install.sh]
# install.sh runs under the bash that runs this test: `/bin/bash test-install.sh` checks bash 3.2.
# The real ~/.claude/skills is never touched: CLAUDE_SKILLS_DIR points into the scratch directory.
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/install.sh}"
[ -f "$SCRIPT" ] || { echo "no such file: $SCRIPT" >&2; exit 2; }
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
# A helper called before it is defined is "command not found", and no FAIL. bash 4 and later
# run this hook in a subshell, so it leaves a mark that the end of the run counts (bash 3.2 has
# no such hook: a run with bash 5 catches it).
command_not_found_handle() { echo "$1" >>"$W/not-found"; echo "test-install.sh: $1: command not found" >&2; return 127; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the
# writer with SIGPIPE, and a match reads as none (a check for an absent line would pass).
has() { if grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
hasnt() { if grep -qF -- "$2" <<<"$OUT"; then bad "$1 (unexpected line: $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; else ok "$1"; fi }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
present() { if [ -e "$2" ]; then ok "$1"; else bad "$1 (missing: $2)"; fi }
absent() { if [ -e "$2" ]; then bad "$1 (unexpected: $2)"; else ok "$1"; fi }
# A line about one skill, whatever its tag and the spaces after it
# ("[install] alpha", "[update]  alpha", "[ok]      alpha", "[missing] alpha — …").
skill_line() { printf '^  \\[[a-zA-Z]+\\] +%s( |$)' "$1"; }
# count LABEL N SKILL: N lines of $OUT are about SKILL.
count() {
	local n
	n="$(grep -cE -- "$(skill_line "$3")" <<<"$OUT")"
	if [ "$n" -eq "$2" ]; then ok "$1"; else bad "$1 ($n lines about $3, expected $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi
}
# order LABEL FIRST SECOND: the line about FIRST comes before the line about SECOND.
order() {
	local a b
	a="$(grep -nE -- "$(skill_line "$2")" <<<"$OUT" | LC_ALL=C cut -d: -f1)"
	b="$(grep -nE -- "$(skill_line "$3")" <<<"$OUT" | LC_ALL=C cut -d: -f1)"
	if [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; then ok "$1"; else bad "$1 ($2 on line '${a}', $3 on line '${b}')"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi
}

# A repository with three skills, and a target with a skill that is not in the repository.
REPO="$W/repo"
SB="$W/sb"
T="$SB/target"
export CLAUDE_SKILLS_DIR="$T"
# A second fence: an install.sh that stops reading CLAUDE_SKILLS_DIR writes into the scratch HOME,
# not into the real ~/.claude/skills.
export HOME="$W/home"
mkdir -p "$REPO/skills"
cp "$SCRIPT" "$REPO/install.sh"
for s in alpha beta gamma; do
	mkdir -p "$REPO/skills/$s/scripts"
	echo "$s" >"$REPO/skills/$s/SKILL.md"
	echo "echo $s" >"$REPO/skills/$s/scripts/run.sh"
done

# A PATH without rsync: install.sh then removes and copies with rm and cp. Only the commands
# install.sh runs (its builtins aside), each a link to the real one.
NORSYNC="$W/norsync"
mkdir -p "$NORSYNC"
for c in awk basename cp diff dirname mkdir readlink rm sed; do ln -s "$(command -v "$c")" "$NORSYNC/$c"; done
[ ! -e "$NORSYNC/rsync" ] || { echo "rsync in $NORSYNC" >&2; exit 2; }

# reset: a fresh target and a sentinel beside it (an older install.sh may have deleted them).
reset() {
	rm -rf "$SB"
	mkdir -p "$T/extra-skill"
	echo keep >"$T/extra-skill/SKILL.md"
	echo keep >"$SB/sentinel"
}
# place NAME: copy a skill into the target by hand (set up without the script under test).
place() { cp -R "$REPO/skills/$1" "$T/"; }
# run ARGS...: the output (stdout and stderr) in $OUT, the exit status in $RC.
run() { OUT="$("$BASH" "$REPO/install.sh" "$@" 2>&1)"; RC=$?; }
# run_norsync ARGS...: run, with no rsync on the PATH.
run_norsync() { OUT="$(PATH="$NORSYNC" "$BASH" "$REPO/install.sh" "$@" 2>&1)"; RC=$?; }
# run_at SCRIPT ARGS...: the same with SCRIPT (a link to install.sh, or a copy elsewhere).
run_at() { local s="$1"; shift; OUT="$("$BASH" "$s" "$@" 2>&1)"; RC=$?; }
# own_repo DIR: a repository of its own at DIR (under $SB, so reset removes it), with the same
# skills and install.sh, for a scene that changes skills/: $REPO is shared by every scene.
own_repo() { mkdir -p "$1"; cp -R "$REPO/skills" "$REPO/install.sh" "$1/"; }
# same LABEL A B: the two outputs are the same, and not empty.
same() { if [ -n "$2" ] && [ "$2" = "$3" ]; then ok "$1"; else bad "$1"; diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | sed 's/^/         | /'; fi }
# untouched LABEL: the target holds only what reset put there.
untouched() {
	present "$1: sentinel beside the target kept" "$SB/sentinel"
	present "$1: skill not in the repo kept" "$T/extra-skill/SKILL.md"
	absent "$1: alpha not installed" "$T/alpha"
	absent "$1: beta not installed" "$T/beta"
	absent "$1: gamma not installed" "$T/gamma"
}

echo "install.sh ($BASH_VERSION)"

# Names ----------------------------------------------------------------------------------------

reset
run alpha
status "one name: exit 0" 0
has "one name: installed" "[install] alpha"
count "one name: no other skill" 0 beta
present "one name: alpha in the target" "$T/alpha/scripts/run.sh"
absent "one name: beta not installed" "$T/beta"
absent "one name: gamma not installed" "$T/gamma"

reset
run alpha gamma
status "two names: exit 0" 0
has "two names: the first is installed" "[install] alpha"
has "two names: the second is installed" "[install] gamma"
present "two names: alpha in the target" "$T/alpha/SKILL.md"
present "two names: gamma in the target" "$T/gamma/SKILL.md"
absent "two names: beta not installed" "$T/beta"
present "two names: a skill not in the repo is kept" "$T/extra-skill/SKILL.md"

reset
place alpha
echo stale >"$T/alpha/stale.txt"
run alpha beta
status "update and install: exit 0" 0
has "update and install: an installed skill is updated" "[update]  alpha"
has "update and install: a new skill is installed" "[install] beta"
absent "update and install: a file not in the source is removed" "$T/alpha/stale.txt"
present "update and install: beta in the target" "$T/beta/SKILL.md"

reset
run gamma alpha
status "the order given: exit 0" 0
order "the order given: gamma first" gamma alpha

reset
run alpha alpha
status "a name twice: exit 0" 0
count "a name twice: installed once" 1 alpha

reset
run alpha/ alpha
status "a trailing slash: exit 0" 0
count "a trailing slash: the same skill, installed once" 1 alpha
present "a trailing slash: alpha in the target" "$T/alpha/SKILL.md"
absent "a trailing slash: not nested" "$T/alpha/alpha"

reset
run
status "no names: exit 0" 0
has "no names: alpha" "[install] alpha"
has "no names: beta" "[install] beta"
has "no names: gamma" "[install] gamma"
present "no names: gamma in the target" "$T/gamma/SKILL.md"
present "no names: a skill not in the repo is kept" "$T/extra-skill/SKILL.md"

# Names that are not skills --------------------------------------------------------------------

reset
run alpha zzz gamma
status "an unknown name among others: exit 1" 1
has "an unknown name among others: named" "'zzz'"
hasnt "an unknown name among others: the valid names are not listed" "'alpha'"
hasnt "an unknown name among others: nothing reported as installed" "[install]"
untouched "an unknown name among others"

reset
run zzz alpha yyy
status "two unknown names: exit 1" 1
has "two unknown names: the first is named" "'zzz'"
has "two unknown names: the second is named" "'yyy'"

for name in .. . '' ../ ./ / alpha/../beta; do
	reset
	run "$name"
	status "path-like name '$name': exit 1" 1
	has "path-like name '$name': named" "'$name'"
	untouched "path-like name '$name'"
done

reset
run alpha ..
status "a path-like name after a valid one: exit 1" 1
untouched "a path-like name after a valid one"

reset
rm -rf "$T"
run zzz
status "an unknown name, no target yet: exit 1" 1
absent "an unknown name, no target yet: the target is not created" "$T"
hasnt "an unknown name, no target yet: no header" "skills/ →"

reset
run --chek alpha
status "an unknown option: exit 1" 1
has "an unknown option: named" "unknown option: --chek"
untouched "an unknown option"

# A name must be spelled as in skills/ (issue #59). Where the disk does not tell ALPHA from
# alpha (APFS by default), -d skills/ALPHA is true: these scenes catch that only on such a disk.
touch "$W/case"
if [ -e "$W/CASE" ]; then echo "  (this disk does not tell ALPHA from alpha)"; else echo "  note - this disk tells ALPHA from alpha: the case scenes prove less here"; fi

reset
run ALPHA
status "a name in other case: exit 1" 1
has "a name in other case: named" "'ALPHA'"
untouched "a name in other case"

reset
run alpha ALPHA
status "a name and the same in other case: exit 1" 1
has "a name and the same in other case: the other case is named" "'ALPHA'"
hasnt "a name and the same in other case: the right one is not named" "'alpha'"
hasnt "a name and the same in other case: nothing reported as installed" "[install]"
untouched "a name and the same in other case"

reset
own_repo "$SB/dot"
mkdir -p "$SB/dot/skills/.hidden"
echo hidden >"$SB/dot/skills/.hidden/SKILL.md"
run_at "$SB/dot/install.sh"
status "a skill starting with a dot, no names: exit 0" 0
has "a skill starting with a dot, no names: the skills are installed" "[install] alpha"
hasnt "a skill starting with a dot, no names: not installed" ".hidden"
absent "a skill starting with a dot, no names: not in the target" "$T/.hidden"
reset
own_repo "$SB/dot"
mkdir -p "$SB/dot/skills/.hidden"
echo hidden >"$SB/dot/skills/.hidden/SKILL.md"
run_at "$SB/dot/install.sh" .hidden
status "a name starting with a dot: exit 1" 1
has "a name starting with a dot: named" "'.hidden'"
absent "a name starting with a dot: not installed" "$T/.hidden"
untouched "a name starting with a dot"

# Every argument is read before any is reported (issue #59).
reset
run zzz --chek
status "an unknown name and an unknown option: exit 1" 1
has "an unknown name and an unknown option: the option is named" "unknown option: --chek"
has "an unknown name and an unknown option: the name is named" "'zzz'"
untouched "an unknown name and an unknown option"

reset
run --chek zzz --chak
status "two unknown options and a name: exit 1" 1
has "two unknown options and a name: the first option" "unknown option: --chek"
has "two unknown options and a name: the second option" "unknown option: --chak"
has "two unknown options and a name: the name" "'zzz'"

reset
run zzz -h
status "help with an unknown name: exit 1" 1
has "help with an unknown name: the name is named" "'zzz'"
hasnt "help with an unknown name: no usage" "# Usage:"
untouched "help with an unknown name"

reset
run --help --chek
status "help with an unknown option: exit 1" 1
has "help with an unknown option: the option is named" "unknown option: --chek"
hasnt "help with an unknown option: no usage" "# Usage:"

reset
run alpha --help
status "help with a skill: exit 0" 0
has "help with a skill: the usage" "# Usage:"
hasnt "help with a skill: nothing reported as installed" "[install]"
untouched "help with a skill"

# "--" ends the options.
reset
run -- alpha
status "a name after --: exit 0" 0
has "a name after --: installed" "[install] alpha"
present "a name after --: alpha in the target" "$T/alpha/SKILL.md"
absent "a name after --: beta not installed" "$T/beta"
hasnt "a name after --: -- is not an unknown option" "unknown option"

reset
run -- --check -h
status "options after --: exit 1" 1
has "options after --: --check is a name" "'--check'"
has "options after --: -h is a name" "'-h'"
hasnt "options after --: not unknown options" "unknown option"
hasnt "options after --: no usage" "# Usage:"
untouched "options after --"

reset
place alpha
run --check -- alpha
status "check, then a name after --: exit 0" 0
has "check, then a name after --: compared" "[ok]      alpha"
hasnt "check, then a name after --: no extra list" "Installed but not in this repo"

reset
run -- --
status "-- after --: exit 1" 1
has "-- after --: a name" "'--'"

# A link to install.sh (~/bin/install.sh): skills/ is beside the file it leads to (issue #59).
reset
mkdir -p "$SB/bin"
ln -s "$REPO/install.sh" "$SB/bin/abs"
run_at "$SB/bin/abs" alpha
status "an absolute link to the script: exit 0" 0
has "an absolute link to the script: installed" "[install] alpha"
present "an absolute link to the script: alpha in the target" "$T/alpha/SKILL.md"
reset
mkdir -p "$SB/bin" "$SB/links" "$SB/deep"
ln -s ../links/second "$SB/bin/chain"
ln -s ../../repo/install.sh "$SB/links/second"
ln -s ../bin "$SB/deep/via"
# Where the chain leads if ".." is read in the path as written ($SB/deep/via/../links), not
# from where the link really is: cd without -P goes there when it exists.
mkdir -p "$SB/deep/links"
run_at "$SB/bin/chain" beta
status "a chain of relative links: exit 0" 0
has "a chain of relative links: installed" "[install] beta"
present "a chain of relative links: beta in the target" "$T/beta/SKILL.md"
run_at "$SB/deep/via/chain"
status "a chain reached through a linked directory, no names: exit 0" 0
has "a chain reached through a linked directory, no names: alpha" "[install] alpha"
has "a chain reached through a linked directory, no names: gamma" "[install] gamma"
hasnt "a chain reached through a linked directory, no names: no skip" "[skip]"
present "a chain reached through a linked directory, no names: gamma in the target" "$T/gamma/SKILL.md"

# A path to the script with ".." after a linked directory: $SB/ld/.. is $REPO, not $SB.
reset
ln -s ../repo/skills "$SB/ld"
run_at "$SB/ld/../install.sh" alpha
status "'..' after a linked directory: exit 0" 0
has "'..' after a linked directory: installed" "[install] alpha"
present "'..' after a linked directory: alpha in the target" "$T/alpha/SKILL.md"

# Paths to the script that start with - (Copilot G1): dirname, readlink and cd read them as
# options without "--". A link named -link, and a directory named -dir holding a link.
reset
mkdir -p "$SB/cwd" "$SB/-dir"
ln -s ../../repo/install.sh "$SB/cwd/-link"
ln -s ../../repo/install.sh "$SB/-dir/install.sh"
OUT="$(cd "$SB/cwd" && "$BASH" -- -link alpha 2>&1)"
RC=$?
status "a link to the script named -link: exit 0" 0
has "a link to the script named -link: installed" "[install] alpha"
present "a link to the script named -link: alpha in the target" "$T/alpha/SKILL.md"
OUT="$(cd "$SB" && "$BASH" -- -dir/install.sh beta 2>&1)"
RC=$?
status "a link to the script in a directory named -dir: exit 0" 0
has "a link to the script in a directory named -dir: installed" "[install] beta"
present "a link to the script in a directory named -dir: beta in the target" "$T/beta/SKILL.md"
OUT="$(cd "$SB/cwd" && "$BASH" -- -link --help 2>&1)"
RC=$?
status "help through a link named -link: exit 0" 0
has "help through a link named -link: the usage" "bash install.sh --check dev-cycle"
# The script itself, not a link, in a directory named -repo: only the last dirname sees the -.
reset
own_repo "$SB/-repo"
OUT="$(cd "$SB" && "$BASH" -- -repo/install.sh alpha 2>&1)"
RC=$?
status "the script in a directory named -repo: exit 0" 0
has "the script in a directory named -repo: installed" "[install] alpha"
present "the script in a directory named -repo: alpha in the target" "$T/alpha/SKILL.md"

# No skill in skills/ (issue #59): a glob that matches nothing is a literal "*".
reset
own_repo "$SB/empty"
rm -rf "$SB/empty/skills"
mkdir -p "$SB/empty/skills/.hidden"
echo not-a-skill >"$SB/empty/skills/README"
run_at "$SB/empty/install.sh"
status "no skills, no names: exit 1" 1
has "no skills, no names: said" "install.sh: no skills in "
has "no skills, no names: where" "/empty/skills (nothing was installed or compared)"
hasnt "no skills, no names: no skip" "[skip]"
hasnt "no skills, no names: no header" "skills/ →"
untouched "no skills, no names"
run_at "$SB/empty/install.sh" --check
status "no skills, check: exit 1" 1
has "no skills, check: said" "install.sh: no skills in "
hasnt "no skills, check: nothing missing" "[missing]"
hasnt "no skills, check: no extra list" "Installed but not in this repo"
run_at "$SB/empty/install.sh" alpha
status "no skills, a name: exit 1" 1
has "no skills, a name: named" "'alpha'"
untouched "no skills, a name"

reset
mkdir -p "$SB/lone"
cp "$REPO/install.sh" "$SB/lone/"
run_at "$SB/lone/install.sh"
status "no skills/ beside the script: exit 1" 1
has "no skills/ beside the script: said" "/lone/skills (nothing was installed or compared)"
untouched "no skills/ beside the script"

# --check --------------------------------------------------------------------------------------

reset
place alpha
place beta
place gamma
run --check
status "check, no names: exit 0" 0
has "check, no names: alpha" "[ok]      alpha"
has "check, no names: gamma" "[ok]      gamma"
has "check, no names: the extra list" "Installed but not in this repo:"
has "check, no names: the extra skill" "[extra]   extra-skill"

reset
place alpha
run --check alpha
status "check one name: exit 0" 0
has "check one name: compared" "[ok]      alpha"
count "check one name: beta not compared" 0 beta
hasnt "check one name: no extra list" "Installed but not in this repo"
hasnt "check one name: no extra skill" "extra-skill"

run alpha/ --check
status "check after the name: exit 0" 0
has "check after the name: compared" "[ok]      alpha"
hasnt "check after the name: no extra list" "Installed but not in this repo"
absent "check after the name: nothing installed" "$T/beta"

reset
place alpha
place beta
echo changed >"$T/beta/SKILL.md"
run --check alpha beta
status "check two names, one drifted: exit 1" 1
has "check two names, one drifted: the first is ok" "[ok]      alpha"
has "check two names, one drifted: the drift" "[DRIFT]   beta"
count "check two names, one drifted: gamma not compared" 0 gamma
hasnt "check two names, one drifted: no extra list" "Installed but not in this repo"
if [ "$(cat "$T/beta/SKILL.md")" = changed ]; then ok "check two names, one drifted: the drift is left alone"; else bad "check two names, one drifted: the drift is left alone"; fi

reset
place alpha
run --check alpha zzz
status "check an unknown name: exit 1" 1
has "check an unknown name: named" "'zzz'"
hasnt "check an unknown name: nothing compared" "[ok]"
hasnt "check an unknown name: no extra list" "Installed but not in this repo"

reset
place alpha
run --check beta
status "check a name not installed: exit 1" 1
has "check a name not installed: missing" "[missing] beta"

# The target (issue #59) -----------------------------------------------------------------------

reset
rm -rf "$T"
run --check
status "check, no target yet: exit 1" 1
has "check, no target yet: each skill missing" "[missing] gamma"
absent "check, no target yet: the target is not created" "$T"
hasnt "check, no target yet: no extra skill" "[extra]"
run --check alpha
status "check a name, no target yet: exit 1" 1
has "check a name, no target yet: missing" "[missing] alpha"
absent "check a name, no target yet: the target is not created" "$T"

reset
rm -rf "$T/extra-skill"
echo not-a-skill >"$T/README"
run --check
status "check, an empty target: exit 1" 1
has "check, an empty target: the extra list" "Installed but not in this repo:"
hasnt "check, an empty target: no extra skill" "[extra]"

reset
cp -R "$REPO/skills/alpha" "$T/ALPHA"
place beta
place gamma
run --check
has "check, a skill in other case in the target: listed as extra" "[extra]   ALPHA"
has "check, a skill in other case in the target: the extra skill" "[extra]   extra-skill"

# The target is the repository's skills/ (issue #72): each skill would be copied onto itself,
# and without rsync deleted first. The repository is one of its own, with a file not committed.
# self_repo: that repository, and a link to its skills/.
self_repo() {
	own_repo "$SB/self"
	echo "not committed" >"$SB/self/skills/alpha/notes.txt"
	ln -s self/skills "$SB/to-skills"
}
# self_kept LABEL: the skills of that repository are as they were.
self_kept() {
	present "$1: the skill's file is kept" "$SB/self/skills/alpha/SKILL.md"
	present "$1: the file not committed is kept" "$SB/self/skills/alpha/notes.txt"
	present "$1: the other skills are kept" "$SB/self/skills/gamma/scripts/run.sh"
}
for how in rsync norsync; do
	reset
	self_repo
	if [ "$how" = rsync ]; then PATH_RUN="$PATH"; else PATH_RUN="$NORSYNC"; fi
	OUT="$(CLAUDE_SKILLS_DIR="$SB/to-skills" PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" alpha 2>&1)"
	RC=$?
	status "a target linked to skills/ ($how): exit 1" 1
	has "a target linked to skills/ ($how): said" "install.sh: the target is this repository's skills/ (nothing was installed or compared)"
	has "a target linked to skills/ ($how): the target is named" "'$SB/to-skills' is "
	hasnt "a target linked to skills/ ($how): no header" "skills/ →"
	hasnt "a target linked to skills/ ($how): nothing reported as updated" "[update]"
	self_kept "a target linked to skills/ ($how)"
	reset
	self_repo
	OUT="$(CLAUDE_SKILLS_DIR="$SB/self/skills" PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" 2>&1)"
	RC=$?
	status "the target set to skills/, no names ($how): exit 1" 1
	has "the target set to skills/, no names ($how): said" "install.sh: the target is this repository's skills/"
	self_kept "the target set to skills/, no names ($how)"
done
reset
self_repo
OUT="$(CLAUDE_SKILLS_DIR="$SB/to-skills" "$BASH" "$SB/self/install.sh" --check 2>&1)"
RC=$?
status "check, a target linked to skills/: exit 1" 1
has "check, a target linked to skills/: said" "install.sh: the target is this repository's skills/"
hasnt "check, a target linked to skills/: nothing compared" "[ok]"
self_kept "check, a target linked to skills/"

# A target inside skills/ (Copilot G2): every skill was copied into the skills, rsync --delete
# replacing alpha's directory beta (named as the skill beta) and cp -R copying alpha into
# itself until the path was too long. self_repo's alpha gets that directory.
inside_repo() { self_repo; mkdir -p "$SB/self/skills/alpha/beta"; echo own >"$SB/self/skills/alpha/beta/own.txt"; }
inside_kept() {
	self_kept "$1"
	present "$1: alpha's directory beta is kept" "$SB/self/skills/alpha/beta/own.txt"
	absent "$1: no alpha in alpha" "$SB/self/skills/alpha/alpha"
	absent "$1: no gamma in alpha" "$SB/self/skills/alpha/gamma"
}
for how in rsync norsync; do
	if [ "$how" = rsync ]; then PATH_RUN="$PATH"; else PATH_RUN="$NORSYNC"; fi
	reset
	inside_repo
	OUT="$(CLAUDE_SKILLS_DIR="$SB/self/skills/alpha" PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" 2>&1)"
	RC=$?
	status "a target inside skills/ ($how): exit 1" 1
	has "a target inside skills/ ($how): said" "install.sh: the target is inside this repository's skills/ (nothing was installed or compared)"
	has "a target inside skills/ ($how): the target is named" "'$SB/self/skills/alpha' is "
	hasnt "a target inside skills/ ($how): no header" "skills/ →"
	inside_kept "a target inside skills/ ($how)"
	reset
	inside_repo
	OUT="$(CLAUDE_SKILLS_DIR="$SB/self/skills/alpha/new/t" PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" alpha 2>&1)"
	RC=$?
	status "a target not made yet inside skills/ ($how): exit 1" 1
	has "a target not made yet inside skills/ ($how): said" "the target is inside this repository's skills/"
	absent "a target not made yet inside skills/ ($how): nothing made" "$SB/self/skills/alpha/new"
	inside_kept "a target not made yet inside skills/ ($how)"
	reset
	inside_repo
	OUT="$(cd "$SB/self/skills/alpha" && CLAUDE_SKILLS_DIR=t PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" alpha 2>&1)"
	RC=$?
	status "a relative target inside skills/ ($how): exit 1" 1
	has "a relative target inside skills/ ($how): said" "the target is inside this repository's skills/"
	absent "a relative target inside skills/ ($how): nothing made" "$SB/self/skills/alpha/t"
	reset
	inside_repo
	OUT="$(CLAUDE_SKILLS_DIR="$SB/to-skills/beta/t" PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" alpha 2>&1)"
	RC=$?
	status "a target inside skills/ through a link ($how): exit 1" 1
	has "a target inside skills/ through a link ($how): said" "the target is inside this repository's skills/"
	absent "a target inside skills/ through a link ($how): nothing made" "$SB/self/skills/beta/t"
	reset
	inside_repo
	OUT="$(CLAUDE_SKILLS_DIR="$SB/self/zz/../skills/beta" PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" alpha 2>&1)"
	RC=$?
	status "'..' after a directory not made yet, into skills/ ($how): exit 1" 1
	has "'..' after a directory not made yet, into skills/ ($how): said" "the target is inside this repository's skills/"
	absent "'..' after a directory not made yet, into skills/ ($how): nothing made" "$SB/self/zz"
	inside_kept "'..' after a directory not made yet, into skills/ ($how)"
	# '..' right after a link into skills/: mkdir -p (the kernel) goes up from where the link
	# leads, into skills/, where a logical cd would only drop the link's name.
	reset
	inside_repo
	ln -s self/skills/alpha "$SB/la"
	OUT="$(CLAUDE_SKILLS_DIR="$SB/la/../t" PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" alpha 2>&1)"
	RC=$?
	status "'..' after a link into skills/ ($how): exit 1" 1
	has "'..' after a link into skills/ ($how): said" "the target is inside this repository's skills/"
	absent "'..' after a link into skills/ ($how): nothing made in skills/" "$SB/self/skills/t"
	absent "'..' after a link into skills/ ($how): nothing made beside the link" "$SB/t"
	# A link after a '..' that follows a directory not made yet (Copilot, after G3): mkdir -p
	# makes zz, goes back up and through the link into skills/. Only the deepest directory that
	# existed had its links resolved, so la/inner was read as a directory to make beside skills/.
	for mode in install check; do
		reset
		inside_repo
		ln -s self/skills/alpha "$SB/la"
		if [ "$mode" = check ]; then set -- --check; else set --; fi
		OUT="$(CLAUDE_SKILLS_DIR="$SB/zz/../la/inner" PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" "$@" 2>&1)"
		RC=$?
		status "a link after '..' after a directory not made yet, $mode ($how): exit 1" 1
		has "a link after '..' after a directory not made yet, $mode ($how): said" "the target is inside this repository's skills/"
		absent "a link after '..' after a directory not made yet, $mode ($how): nothing made in skills/" "$SB/self/skills/alpha/inner"
		absent "a link after '..' after a directory not made yet, $mode ($how): the directory not made" "$SB/zz"
		inside_kept "a link after '..' after a directory not made yet, $mode ($how)"
	done
	set --
	# The same path in other case, where the disk does not tell SELF from self: pwd keeps the
	# case it was typed in, so a check by spelling let it through.
	if [ -e "$W/CASE" ]; then
		for spelt in "$SB/SELF/skills/alpha" "$SB/self/SKILLS/alpha"; do
			reset
			inside_repo
			OUT="$(CLAUDE_SKILLS_DIR="$spelt" PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" 2>&1)"
			RC=$?
			status "a target inside skills/ in other case, ${spelt#"$SB"/} ($how): exit 1" 1
			has "a target inside skills/ in other case, ${spelt#"$SB"/} ($how): said" "the target is inside this repository's skills/"
			inside_kept "a target inside skills/ in other case, ${spelt#"$SB"/} ($how)"
		done
		reset
		inside_repo
		OUT="$(CLAUDE_SKILLS_DIR="$SB/self/skills/alpha" PATH="$PATH_RUN" "$BASH" "$SB/SELF/install.sh" 2>&1)"
		RC=$?
		status "the script in other case, a target inside skills/ ($how): exit 1" 1
		has "the script in other case, a target inside skills/ ($how): said" "the target is inside this repository's skills/"
		inside_kept "the script in other case, a target inside skills/ ($how)"
	fi
done
reset
inside_repo
OUT="$(CLAUDE_SKILLS_DIR="$SB/self/skills/alpha" "$BASH" "$SB/self/install.sh" --check 2>&1)"
RC=$?
status "check, a target inside skills/: exit 1" 1
has "check, a target inside skills/: said" "the target is inside this repository's skills/"
hasnt "check, a target inside skills/: nothing compared" "[ok]"
# Targets beside skills/ are not inside it: '..' out of skills/, and a name that starts the same.
reset
self_repo
OUT="$(CLAUDE_SKILLS_DIR="$SB/self/skills/../elsewhere" "$BASH" "$SB/self/install.sh" alpha 2>&1)"
RC=$?
status "'..' out of skills/: exit 0" 0
present "'..' out of skills/: installed beside skills/" "$SB/self/elsewhere/alpha/SKILL.md"
OUT="$(CLAUDE_SKILLS_DIR="$SB/self/skills-copy" "$BASH" "$SB/self/install.sh" alpha 2>&1)"
RC=$?
status "a target named as skills/ and more: exit 0" 0
present "a target named as skills/ and more: installed" "$SB/self/skills-copy/alpha/SKILL.md"
# CDPATH: cd would read a relative directory from there first, here skills/, and print it. The
# physical path ($SB may be under a link, /var on macOS), so what cd prints is in skills/ too.
reset
self_repo
mkdir -p "$SB/alpha"
OUT="$(cd "$SB" && CDPATH="$(cd -P "$SB/self/skills" && pwd)" CLAUDE_SKILLS_DIR=alpha/t "$BASH" "$SB/self/install.sh" beta 2>&1)"
RC=$?
status "a relative target with CDPATH set: exit 0" 0
present "a relative target with CDPATH set: installed where it says" "$SB/alpha/t/beta/SKILL.md"
absent "a relative target with CDPATH set: not in skills/" "$SB/self/skills/alpha/t"

# A skill in skills/ that is a link to its installed copy: that copy is the only one, and
# without rsync it was deleted. self_repo's alpha is moved into the target and linked back.
for how in rsync norsync; do
	reset
	self_repo
	mv "$SB/self/skills/alpha" "$T/alpha"
	ln -s ../../target/alpha "$SB/self/skills/alpha"
	if [ "$how" = rsync ]; then PATH_RUN="$PATH"; else PATH_RUN="$NORSYNC"; fi
	OUT="$(PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" alpha beta 2>&1)"
	RC=$?
	status "a skill linked to its installed copy ($how): exit 1" 1
	has "a skill linked to its installed copy ($how): said" "install.sh: installed skills that are the skill in skills/ itself (nothing was installed or compared)"
	has "a skill linked to its installed copy ($how): named" "'$T/alpha' is "
	hasnt "a skill linked to its installed copy ($how): beta is not named" "'$T/beta' is"
	hasnt "a skill linked to its installed copy ($how): no header" "skills/ →"
	present "a skill linked to its installed copy ($how): the only copy is kept" "$T/alpha/notes.txt"
	present "a skill linked to its installed copy ($how): its skill file is kept" "$T/alpha/SKILL.md"
	absent "a skill linked to its installed copy ($how): beta not installed" "$T/beta"
done
reset
self_repo
mv "$SB/self/skills/alpha" "$T/alpha"
ln -s ../../target/alpha "$SB/self/skills/alpha"
run_at "$SB/self/install.sh" --check
status "check a skill linked to its installed copy: exit 1" 1
has "check a skill linked to its installed copy: said" "installed skills that are the skill in skills/ itself"
hasnt "check a skill linked to its installed copy: nothing compared" "[ok]"

# A skill in skills/ that is a link into its installed copy (Copilot, after G3): the copy is not
# the skill, so the check above let it through, and rsync --delete (or rm without rsync) deleted
# the skill with the copy's other files before copying from it.
NEWH="install.sh: skills in skills/ and installed copies inside one another (nothing was installed or compared)"
into_copy() {
	reset
	self_repo
	mkdir -p "$T/alpha"
	mv "$SB/self/skills/alpha" "$T/alpha/source"
	ln -s ../../target/alpha/source "$SB/self/skills/alpha"
	echo mine >"$T/alpha/user-notes.txt"
}
into_kept() {
	present "$1: the skill is kept" "$T/alpha/source/SKILL.md"
	present "$1: the skill's file not committed is kept" "$T/alpha/source/notes.txt"
	present "$1: the user's file in the copy is kept" "$T/alpha/user-notes.txt"
}
for how in rsync norsync; do
	if [ "$how" = rsync ]; then PATH_RUN="$PATH"; else PATH_RUN="$NORSYNC"; fi
	into_copy
	OUT="$(PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" alpha beta 2>&1)"
	RC=$?
	status "a skill linked into its installed copy ($how): exit 1" 1
	has "a skill linked into its installed copy ($how): said" "install.sh: skills in skills/ and installed copies inside one another (nothing was installed or compared)"
	has "a skill linked into its installed copy ($how): named" "/self/skills/alpha' is '"
	has "a skill linked into its installed copy ($how): the copy named" "', in the installed copy '$T/alpha'"
	hasnt "a skill linked into its installed copy ($how): not taken for the copy itself" "the skill in skills/ itself"
	into_kept "a skill linked into its installed copy ($how)"
	absent "a skill linked into its installed copy ($how): beta not installed" "$T/beta"
done
into_copy
run_at "$SB/self/install.sh" --check alpha
status "check a skill linked into its installed copy: exit 1" 1
has "check a skill linked into its installed copy: said" "skills in skills/ and installed copies inside one another"
into_kept "check a skill linked into its installed copy"
# The repository itself inside an installed copy: every skill of it is inside that copy.
reset
mkdir -p "$T/alpha"
echo mine >"$T/alpha/user-notes.txt"
own_repo "$T/alpha/repo"
run_at "$T/alpha/repo/install.sh" alpha
status "the repository inside an installed copy: exit 1" 1
has "the repository inside an installed copy: said" "skills in skills/ and installed copies inside one another"
present "the repository inside an installed copy: its skill is kept" "$T/alpha/repo/skills/alpha/SKILL.md"
present "the repository inside an installed copy: the user's file is kept" "$T/alpha/user-notes.txt"
# An installed copy inside a skill in skills/ (Copilot, after G3): with skills/alpha -> the
# target itself, the copy of alpha is inside alpha. rsync copied the target into its own alpha
# and ended with exit 0; cp -R copied it into itself until the path was too long.
holds_copy() {
	reset
	self_repo
	rm -rf "$SB/self/skills/alpha"
	ln -s ../../target "$SB/self/skills/alpha"
	echo mine >"$T/user-notes.txt"
}
for how in rsync norsync; do
	if [ "$how" = rsync ]; then PATH_RUN="$PATH"; else PATH_RUN="$NORSYNC"; fi
	for mode in install check; do
		holds_copy
		if [ "$mode" = check ]; then set -- --check alpha; else set -- alpha; fi
		OUT="$(PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" "$@" 2>&1)"
		RC=$?
		status "an installed copy inside its skill, $mode ($how): exit 1" 1
		has "an installed copy inside its skill, $mode ($how): said" "$NEWH"
		has "an installed copy inside its skill, $mode ($how): named" "the installed copy '$T/alpha' would be '"
		absent "an installed copy inside its skill, $mode ($how): no copy made" "$T/alpha"
		present "an installed copy inside its skill, $mode ($how): the user's file is kept" "$T/user-notes.txt"
		present "an installed copy inside its skill, $mode ($how): the skill not in the repo is kept" "$T/extra-skill/SKILL.md"
	done
done
set --
# A skill in skills/ inside another skill's installed copy (Copilot, after G3): with
# skills/alpha -> the copy of beta's src, installing beta (or every skill) deleted alpha's only
# copy with exit 0, rsync or not. Installed alone, alpha is copied from there.
cross_copy() {
	reset
	self_repo
	mkdir -p "$T/beta"
	mv "$SB/self/skills/alpha" "$T/beta/src"
	ln -s ../../target/beta/src "$SB/self/skills/alpha"
}
for how in rsync norsync; do
	if [ "$how" = rsync ]; then PATH_RUN="$PATH"; else PATH_RUN="$NORSYNC"; fi
	for sel in beta all; do
		cross_copy
		if [ "$sel" = all ]; then set --; else set -- beta; fi
		OUT="$(PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" "$@" 2>&1)"
		RC=$?
		status "a skill inside another skill's installed copy, installing $sel ($how): exit 1" 1
		has "a skill inside another skill's installed copy, installing $sel ($how): said" "$NEWH"
		has "a skill inside another skill's installed copy, installing $sel ($how): named" "/self/skills/alpha' is '"
		has "a skill inside another skill's installed copy, installing $sel ($how): the copy named" "', in the installed copy '$T/beta'"
		present "a skill inside another skill's installed copy, installing $sel ($how): the skill is kept" "$T/beta/src/SKILL.md"
		present "a skill inside another skill's installed copy, installing $sel ($how): its file not committed is kept" "$T/beta/src/notes.txt"
	done
	cross_copy
	OUT="$(PATH="$PATH_RUN" "$BASH" "$SB/self/install.sh" alpha 2>&1)"
	RC=$?
	status "a skill inside another skill's installed copy, installed alone ($how): exit 0" 0
	present "a skill inside another skill's installed copy, installed alone ($how): installed" "$T/alpha/notes.txt"
	present "a skill inside another skill's installed copy, installed alone ($how): the skill is kept" "$T/beta/src/notes.txt"
done
set --
# A link beside the installed copy, to a name that starts the same: not inside it.
reset
self_repo
mkdir -p "$T/alpha"
mv "$SB/self/skills/alpha" "$T/alpha-src"
ln -s ../../target/alpha-src "$SB/self/skills/alpha"
run_at "$SB/self/install.sh" alpha
status "a skill linked beside its installed copy: exit 0" 0
present "a skill linked beside its installed copy: installed" "$T/alpha/SKILL.md"
present "a skill linked beside its installed copy: the skill is kept" "$T/alpha-src/notes.txt"

# A regular file where a skill goes: mkdir -p stops before anything removes it (rsync or not).
for how in rsync norsync; do
	reset
	echo "a file of the user" >"$T/alpha"
	if [ "$how" = rsync ]; then run alpha; else run_norsync alpha; fi
	status "a file where the skill goes ($how): exit 1" 1
	if [ -f "$T/alpha" ] && [ "$(cat "$T/alpha")" = "a file of the user" ]; then ok "a file where the skill goes ($how): the file is kept"; else bad "a file where the skill goes ($how): the file is kept"; fi
done

# Without rsync (issue #59): the skill's directory is made afresh, files starting with a dot
# included. The skill has a .config directory; in the target, .config is a link to a
# directory outside, and an old .stale file is left from an earlier version of the skill.
reset
own_repo "$SB/dots"
mkdir -p "$SB/dots/skills/alpha/.config"
echo new >"$SB/dots/skills/alpha/.config/settings"
cp -R "$SB/dots/skills/alpha" "$T/alpha"
rm -rf "$T/alpha/.config"
mkdir -p "$SB/outside-config"
echo keep >"$SB/outside-config/precious.txt"
ln -s ../../outside-config "$T/alpha/.config"
echo old >"$T/alpha/.stale"
echo old >"$T/alpha/stale.txt"
OUT="$(PATH="$NORSYNC" "$BASH" "$SB/dots/install.sh" alpha 2>&1)"
RC=$?
status "no rsync, old files starting with a dot: exit 0" 0
has "no rsync, old files starting with a dot: updated" "[update]  alpha"
absent "no rsync, old files starting with a dot: the old dot file is removed" "$T/alpha/.stale"
absent "no rsync, old files starting with a dot: the old file is removed" "$T/alpha/stale.txt"
if [ -d "$T/alpha/.config" ] && [ ! -L "$T/alpha/.config" ]; then ok "no rsync, old files starting with a dot: the link is replaced by the directory"; else bad "no rsync, old files starting with a dot: the link is replaced by the directory"; fi
present "no rsync, old files starting with a dot: the skill's dot directory is copied" "$T/alpha/.config/settings"
present "no rsync, old files starting with a dot: the skill's files are copied" "$T/alpha/scripts/run.sh"
present "no rsync, old files starting with a dot: what the link pointed to is kept" "$SB/outside-config/precious.txt"
absent "no rsync, old files starting with a dot: nothing written where the link pointed" "$SB/outside-config/settings"
present "no rsync, old files starting with a dot: a skill not in the repo kept" "$T/extra-skill/SKILL.md"
OUT="$(PATH="$NORSYNC" "$BASH" "$SB/dots/install.sh" --check alpha 2>&1)"
RC=$?
status "no rsync, then check: exit 0" 0
has "no rsync, then check: no drift" "[ok]      alpha"

reset
run_norsync alpha beta
status "no rsync, install: exit 0" 0
has "no rsync, install: installed" "[install] beta"
present "no rsync, install: alpha in the target" "$T/alpha/scripts/run.sh"
present "no rsync, install: beta in the target" "$T/beta/SKILL.md"
absent "no rsync, install: gamma not installed" "$T/gamma"

# Symbolic links (issue #58) -------------------------------------------------------------------
# An installed skill that is a link: rsync --delete would replace what it points to with the
# skill. Everything a link points to lives under $SB, so reset rebuilds it after an older
# install.sh has written into it. absent cannot say "not installed" for a link (-e follows it).

# linked NAME: the installed NAME is a link to $SB/outside-NAME, which holds a file the skill does not have.
linked() {
	mkdir -p "$SB/outside-$1"
	echo keep >"$SB/outside-$1/precious.txt"
	ln -s "../outside-$1" "$T/$1"
}
# linked_copy NAME: the installed NAME is a link to $SB/copy-NAME, a copy of the skill
# (comparing through the link finds no drift).
linked_copy() {
	cp -R "$REPO/skills/$1" "$SB/copy-$1"
	ln -s "../copy-$1" "$T/$1"
}
# still_link LABEL NAME DEST: the installed NAME is still a link to DEST.
still_link() {
	if [ -L "$T/$2" ] && [ "$(readlink "$T/$2")" = "$3" ]; then ok "$1"; else bad "$1 ($T/$2 is not a link to $3)"; fi
}
# has_line LABEL LINE: a whole line of $OUT is LINE (has matches a part of a line).
has_line() { if LC_ALL=C grep -qxF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
# link_kept LABEL NAME: the link linked made is still there, and what it points to is as it was.
link_kept() {
	still_link "$1: $2 is still a link" "$2" "../outside-$2"
	present "$1: the file where $2 points is kept" "$SB/outside-$2/precious.txt"
	absent "$1: nothing written where $2 points" "$SB/outside-$2/SKILL.md"
}

reset
linked beta
run alpha beta
status "a linked skill after another: exit 1" 1
has "a linked skill after another: the link is named" "'$T/beta' -> ../outside-beta"
hasnt "a linked skill after another: alpha is not named" "$T/alpha"
has "a linked skill after another: the heading" "installed skills that are symbolic links (nothing was installed or compared)"
has "a linked skill after another: why, installing" "Installing would write into what a link to a directory points to (rsync --delete follows it)"
has "a linked skill after another: why, other links" "and fail on any other link;"
has_line "a linked skill after another: how to remove it" "  rm -- '$T/beta'"
hasnt "a linked skill after another: no header" "skills/ →"
hasnt "a linked skill after another: nothing reported as installed" "[install]"
absent "a linked skill after another: the one before it is not installed either" "$T/alpha"
present "a linked skill after another: sentinel beside the target kept" "$SB/sentinel"
link_kept "a linked skill after another" beta

reset
linked beta
OUT="$("$BASH" "$REPO/install.sh" beta 2>&1 >/dev/null)"
RC=$?
status "a linked skill, stderr: exit 1" 1
has "a linked skill, stderr: the heading" "installed skills that are symbolic links"
has "a linked skill, stderr: the link" "'$T/beta' -> ../outside-beta"
has_line "a linked skill, stderr: how to remove it" "  rm -- '$T/beta'"
OUT="$("$BASH" "$REPO/install.sh" beta 2>/dev/null)"
if [ -z "$OUT" ]; then ok "a linked skill, stdout: nothing"; else bad "a linked skill, stdout: nothing"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi

# The rm line, run as printed, removes the link and nothing else when the path needs quoting.
reset
Q="$SB/it's a dir"
mkdir -p "$Q" "$SB/outside-q"
echo keep >"$SB/outside-q/precious.txt"
ln -s ../outside-q "$Q/beta"
OUT="$(CLAUDE_SKILLS_DIR="$Q" "$BASH" "$REPO/install.sh" beta 2>&1)"
RC=$?
status "a path that needs quoting: exit 1" 1
has_line "a path that needs quoting: the rm line" "  rm -- '$SB/it'\\''s a dir/beta'"
RM_LINE="$(LC_ALL=C grep -E '^  rm ' <<<"$OUT")"
"$BASH" -c "$RM_LINE" >/dev/null 2>&1
if [ ! -L "$Q/beta" ] && [ ! -e "$Q/beta" ]; then ok "a path that needs quoting: the rm line removes the link"; else bad "a path that needs quoting: the rm line removes the link (ran: $RM_LINE)"; fi
present "a path that needs quoting: what the link pointed to is kept" "$SB/outside-q/precious.txt"
present "a path that needs quoting: the directory holding it is kept" "$Q"

# rm_case LABEL CWD TARGET LINE LINK [LOCALE]: run from CWD with CLAUDE_SKILLS_DIR=TARGET (and
# LC_ALL=LOCALE, C by default), where the installed beta is LINK, a link to outside-q (made by
# the caller). The rm line printed is LINE; run as printed from CWD, it removes the link and
# nothing else (issue #59).
rm_case() {
	OUT="$(cd "$2" && LC_ALL="${6:-C}" CLAUDE_SKILLS_DIR="$3" "$BASH" "$REPO/install.sh" beta 2>&1)"
	RC=$?
	status "$1: exit 1" 1
	has_line "$1: the rm line" "$4"
	RM_LINE="$(LC_ALL=C grep -E '^  rm ' <<<"$OUT")"
	(cd "$2" && LC_ALL="${6:-C}" "$BASH" -c "$RM_LINE") >/dev/null 2>&1
	if [ ! -L "$5" ] && [ ! -e "$5" ]; then ok "$1: run as printed, it removes the link"; else bad "$1: run as printed, it removes the link (ran: $RM_LINE)"; fi
	present "$1: what the link pointed to is kept" "$SB/outside-q/precious.txt"
}
# outside_q: the directory the links of rm_case point to.
outside_q() { mkdir -p "$SB/outside-q"; echo keep >"$SB/outside-q/precious.txt"; }

# A relative target starting with ~: in bash 3.2, %q left the ~ for the shell to expand, and
# the line removed $HOME/t/beta instead.
reset
outside_q
mkdir -p "$SB/~/t" "$HOME/t"
ln -s ../../outside-q "$SB/~/t/beta"
echo keep >"$HOME/t/beta"
# shellcheck disable=SC2088 # the ~ is meant literally: a directory named ~ in $SB
rm_case "a target starting with ~" "$SB" "~/t" "  rm -- '~/t/beta'" "$SB/~/t/beta"
present "a target starting with ~: the same path under HOME is kept" "$HOME/t/beta"
rm -rf "$HOME/t"

# A relative target starting with -: rm (and readlink) read it as options.
reset
outside_q
mkdir -p "$SB/-t"
ln -s ../outside-q "$SB/-t/beta"
rm_case "a target starting with -" "$SB" "-t" "  rm -- '-t/beta'" "$SB/-t/beta"
has_line "a target starting with -: the link is named" "  '-t/beta' -> ../outside-q"

# A path that is not ASCII, in a UTF-8 locale: in bash 3.2, %q mixed raw bytes and octal
# escapes, and the line shown on a terminal was garbled.
reset
outside_q
mkdir -p "$SB/日本"
ln -s ../outside-q "$SB/日本/beta"
rm_case "a path that is not ASCII" "$SB" "$SB/日本" "  rm -- '$SB/日本/beta'" "$SB/日本/beta" en_US.UTF-8

reset
linked beta
run beta/
status "a linked skill with a trailing slash: exit 1" 1
has "a linked skill with a trailing slash: the link is named" "'$T/beta' -> ../outside-beta"
link_kept "a linked skill with a trailing slash" beta

reset
linked gamma
run
status "a linked skill, no names: exit 1" 1
has "a linked skill, no names: the link is named" "'$T/gamma' -> ../outside-gamma"
hasnt "a linked skill, no names: nothing reported as installed" "[install]"
absent "a linked skill, no names: alpha not installed" "$T/alpha"
absent "a linked skill, no names: beta not installed" "$T/beta"
present "a linked skill, no names: a skill not in the repo kept" "$T/extra-skill/SKILL.md"
link_kept "a linked skill, no names" gamma

reset
linked alpha
linked gamma
run alpha beta gamma
status "two linked skills: exit 1" 1
has "two linked skills: the first is named" "'$T/alpha' -> ../outside-alpha"
has "two linked skills: the second is named" "'$T/gamma' -> ../outside-gamma"
has_line "two linked skills: how to remove the first" "  rm -- '$T/alpha'"
has_line "two linked skills: how to remove the second" "  rm -- '$T/gamma'"
hasnt "two linked skills: beta is not named" "$T/beta"
absent "two linked skills: beta not installed" "$T/beta"
link_kept "two linked skills" alpha
link_kept "two linked skills" gamma

reset
ln -s ../nowhere "$T/beta"
run alpha beta
status "a dangling link: exit 1" 1
has "a dangling link: named" "'$T/beta' -> ../nowhere"
hasnt "a dangling link: not reported as installed" "[install]"
hasnt "a dangling link: no mkdir error" "mkdir:"
absent "a dangling link: the one before it is not installed" "$T/alpha"
absent "a dangling link: nothing made where it points" "$SB/nowhere"
still_link "a dangling link: still a link" beta ../nowhere

reset
place alpha
place beta
ln -s ../nowhere "$T/gamma"
run --check
status "check a dangling link, no names: exit 1" 1
has "check a dangling link, no names: named" "'$T/gamma' -> ../nowhere"
hasnt "check a dangling link, no names: nothing compared" "[ok]"
hasnt "check a dangling link, no names: not reported as missing" "[missing]"
still_link "check a dangling link, no names: still a link" gamma ../nowhere

reset
echo keep >"$SB/file"
ln -s ../file "$T/alpha"
run alpha
status "a link to a file: exit 1" 1
has "a link to a file: named" "'$T/alpha' -> ../file"
if [ "$(cat "$SB/file")" = keep ]; then ok "a link to a file: the file is kept"; else bad "a link to a file: the file is kept"; fi
still_link "a link to a file: still a link" alpha ../file

reset
place alpha
linked_copy beta
run --check alpha beta
status "check a linked skill: exit 1" 1
has "check a linked skill: the link is named" "'$T/beta' -> ../copy-beta"
has "check a linked skill: why, checking" "--check would compare what a link points to, or call it missing."
hasnt "check a linked skill: nothing compared" "[ok]"
hasnt "check a linked skill: no header" "skills/ →"
still_link "check a linked skill: still a link" beta ../copy-beta

reset
place alpha
place gamma
linked beta
run --check
status "check a linked skill, no names: exit 1" 1
has "check a linked skill, no names: the link is named" "'$T/beta' -> ../outside-beta"
hasnt "check a linked skill, no names: nothing compared" "[ok]"
hasnt "check a linked skill, no names: no drift reported" "[DRIFT]"
hasnt "check a linked skill, no names: no extra list" "Installed but not in this repo"
link_kept "check a linked skill, no names" beta

# A link that is not one of the skills selected is left alone, and is no reason to stop.
reset
linked beta
run alpha
status "a link not selected: exit 0" 0
has "a link not selected: the named skill is installed" "[install] alpha"
present "a link not selected: alpha in the target" "$T/alpha/SKILL.md"
link_kept "a link not selected" beta
run --check alpha
status "a link not selected, check: exit 0" 0
has "a link not selected, check: compared" "[ok]      alpha"

reset
linked linked-extra
run
status "a linked skill not in the repo: exit 0" 0
has "a linked skill not in the repo: the skills are installed" "[install] gamma"
link_kept "a linked skill not in the repo" linked-extra
run --check
status "a linked skill not in the repo, check: exit 0" 0
has "a linked skill not in the repo, check: listed as extra" "[extra]   linked-extra"

# The other way round: the installed alpha is a link to the skill in skills/ (a common setup
# while working on a skill). It is a link to remove, as any other: -ef follows it, so the
# check above must not take it for a skill that is its installed copy.
reset
self_repo
ln -s ../self/skills/alpha "$T/alpha"
linked beta
OUT="$("$BASH" "$SB/self/install.sh" alpha beta 2>&1)"
RC=$?
status "an installed skill linked to the skill: exit 1" 1
has "an installed skill linked to the skill: the links heading" "installed skills that are symbolic links (nothing was installed or compared)"
has_line "an installed skill linked to the skill: how to remove it" "  rm -- '$T/alpha'"
has_line "an installed skill linked to the skill: the other link too" "  rm -- '$T/beta'"
hasnt "an installed skill linked to the skill: not taken for the skill itself" "the skill in skills/ itself"
self_kept "an installed skill linked to the skill"
still_link "an installed skill linked to the skill: still a link" alpha ../self/skills/alpha
OUT="$("$BASH" "$SB/self/install.sh" --check alpha 2>&1)"
RC=$?
status "check an installed skill linked to the skill: exit 1" 1
has_line "check an installed skill linked to the skill: how to remove it" "  rm -- '$T/alpha'"
hasnt "check an installed skill linked to the skill: not taken for the skill itself" "the skill in skills/ itself"

# The target directory itself may be a link.
reset
mv "$T" "$SB/real"
ln -s real "$T"
run alpha
status "a linked target directory: exit 0" 0
has "a linked target directory: installed" "[install] alpha"
present "a linked target directory: alpha where the link points" "$SB/real/alpha/SKILL.md"
if [ -L "$T" ] && [ "$(readlink "$T")" = real ]; then ok "a linked target directory: still a link"; else bad "a linked target directory: still a link"; fi
run --check alpha
status "a linked target directory, check: exit 0" 0
has "a linked target directory, check: compared" "[ok]      alpha"

# Help -----------------------------------------------------------------------------------------

reset
run --help
status "help: exit 0" 0
has "help: several names" "bash install.sh dev-cycle review-loop"
has "help: check with names" "bash install.sh --check dev-cycle"
has "help: the last line of the header" "never hand-edit the installed copies"
hasnt "help: not the code" "set -euo pipefail"
hasnt "help: not the shebang" "#!/usr/bin/env bash"
untouched "help"
HELP_OUT="$OUT"

reset
run -h
status "-h: exit 0" 0
same "-h: the same as --help" "$HELP_OUT" "$OUT"
untouched "-h"

if [ -s "$W/not-found" ]; then bad "commands not found: $(tr '\n' ' ' <"$W/not-found")"; fi

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
