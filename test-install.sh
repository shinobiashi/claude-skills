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
has "a linked skill after another: why, installing" "Installing would write through a link into what it points to"
has_line "a linked skill after another: how to remove it" "  rm $T/beta"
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
has_line "a linked skill, stderr: how to remove it" "  rm $T/beta"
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
RM_LINE="$(LC_ALL=C grep -E '^  rm ' <<<"$OUT")"
"$BASH" -c "$RM_LINE" >/dev/null 2>&1
if [ ! -L "$Q/beta" ] && [ ! -e "$Q/beta" ]; then ok "a path that needs quoting: the rm line removes the link"; else bad "a path that needs quoting: the rm line removes the link (ran: $RM_LINE)"; fi
present "a path that needs quoting: what the link pointed to is kept" "$SB/outside-q/precious.txt"
present "a path that needs quoting: the directory holding it is kept" "$Q"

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
has_line "two linked skills: how to remove the first" "  rm $T/alpha"
has_line "two linked skills: how to remove the second" "  rm $T/gamma"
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
has "check a linked skill: why, checking" "--check would compare what it points to"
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

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
