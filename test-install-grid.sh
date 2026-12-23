#!/usr/bin/env bash
# A grid of layouts for install.sh, in a throwaway sandbox (no network): where skills/alpha
# really is, how the target is spelled, rsync or not, which skills are named, install or --check.
# Usage: bash test-install-grid.sh [path/to/install.sh]
# install.sh runs under the bash that runs this test: `/bin/bash test-install-grid.sh` checks
# bash 3.2. HOME and CLAUDE_SKILLS_DIR point into the sandbox: the real ~/.claude/skills is never
# touched.
#
# Whether a layout is to stop comes from the layout, not from install.sh. A skill in skills/ and
# an installed copy may not be one inside the other, nor the target be inside skills/:
#   - the target through a link to skills/beta after a ".." (new/../lb/inner), or a ".." after
#     that link too (new/../lb/../zz/inner, in skills/ but in no skill): it stops
#   - a target apart from where every skill is (newt, not made yet): it installs
#   - the target itself, spelled three ways: alpha in its own directory or outside installs;
#     alpha the installed copy of alpha, or inside it, stops when alpha is named or none are;
#     alpha inside beta's copy stops when beta is; alpha linked to the target always stops
# A layout that stops leaves the sandbox as it was, with a message of install.sh's own. --check
# never writes. An install copies each named skill as it is and changes nothing else: no skill's
# files, no file of the user's in the target, no other installed skill.
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/install.sh}"
[ -f "$SCRIPT" ] || { echo "no such file: $SCRIPT" >&2; exit 2; }
# A physical path: on macOS the temporary directory is under /var, a link to /private/var, and
# a check that resolves links or not would read the same either way.
W="$(cd -P -- "$(mktemp -d)" && pwd)" || exit 2
trap 'rm -rf "$W"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 141' PIPE
trap 'exit 143' TERM
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
# bash 4 and later run this hook in a subshell, so it leaves a mark that the end of the run counts.
command_not_found_handle() { echo "$1" >>"$W/not-found"; echo "test-install-grid.sh: $1: command not found" >&2; return 127; }
show() { printf '%s\n' "$OUT" | sed 's/^/         | /'; }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; show; fi }
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the writer
# with SIGPIPE, and a match reads as none.
said() { if LC_ALL=C grep -qE -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; show; fi }
not_said() { if LC_ALL=C grep -qE -- "$2" <<<"$OUT"; then bad "$1 (unexpected line: $2)"; show; else ok "$1"; fi }
# same LABEL BEFORE AFTER: two snapshots are the same, and not empty.
same() {
	if [ -n "$2" ] && [ "$2" = "$3" ]; then ok "$1"; else
		bad "$1"
		diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | head -20 | sed 's/^/         | /'
	fi
}
# snap DIR: each entry under DIR, links not followed: directories, links and where they point,
# files with their cksum. Sorted, one per line.
snap() {
	(
		cd -- "$1" || exit 1
		find . -type d -print | LC_ALL=C sed 's/^/d /'
		find . -type l -print | while IFS= read -r p; do printf 'l %s %s\n' "$p" "$(readlink -- "$p")"; done
		find . -type f -exec cksum {} + | LC_ALL=C awk '{ print "f " $3 " " $1 " " $2 }'
	) 2>/dev/null | LC_ALL=C sort
}
# without SNAPSHOT PATH...: the snapshot without each PATH and what is under it.
without() {
	local s="$1"
	shift
	LC_ALL=C awk -v drop="$*" 'BEGIN { n = split(drop, d, " ") }
		{ for (i = 1; i <= n; i++) if ($2 == d[i] || index($2, d[i] "/") == 1) next; print }' <<<"$s"
}

# A PATH without rsync: install.sh then removes and copies with rm and cp. Only the commands it
# runs (its builtins aside), each a link to the real one.
NORSYNC="$W/norsync"
mkdir -p "$NORSYNC" "$W/home"
for c in awk basename cp diff dirname mkdir readlink rm sed; do ln -s "$(command -v "$c")" "$NORSYNC/$c"; done
[ ! -e "$NORSYNC/rsync" ] || { echo "rsync in $NORSYNC" >&2; exit 2; }

# layout SHAPE: a fresh sandbox $R. The repository self/ has the skills alpha and beta; the target
# target/ holds an earlier copy of each (with a src/ directory in it), a file of the user's and
# a skill not in the repository; ext/ is a directory apart from both. lb is a link to
# self/skills/beta, its own directory in every layout. skills/alpha is SHAPE:
#   plain     its own directory
#   same      a link to its installed copy, target/alpha
#   holds     a link into it, target/alpha/src
#   cross     a link into beta's copy, target/beta/src
#   reverse   a link to the target itself
#   external  a link to ext/
layout() {
	R="$W/r"
	rm -rf "$R"
	mkdir -p "$R/self/skills/beta/scripts" "$R/target/alpha/src" "$R/target/beta/src" "$R/target/extra-skill" "$R/ext"
	cp "$SCRIPT" "$R/self/install.sh"
	echo beta >"$R/self/skills/beta/SKILL.md"
	echo "echo beta" >"$R/self/skills/beta/scripts/run.sh"
	echo "alpha, an earlier copy" >"$R/target/alpha/SKILL.md"
	echo "beta, an earlier copy" >"$R/target/beta/SKILL.md"
	for d in "$R/target/alpha/src" "$R/target/beta/src" "$R/ext"; do
		echo "alpha from ${d#"$R"/}" >"$d/SKILL.md"
		echo "the only copy" >"$d/only.txt"
	done
	echo "the user's" >"$R/target/notes.txt"
	echo extra >"$R/target/extra-skill/SKILL.md"
	case "$1" in
		plain)
			mkdir -p "$R/self/skills/alpha"
			echo alpha >"$R/self/skills/alpha/SKILL.md"
			echo "not committed" >"$R/self/skills/alpha/notes.txt"
			;;
		same) ln -s ../../target/alpha "$R/self/skills/alpha" ;;
		holds) ln -s ../../target/alpha/src "$R/self/skills/alpha" ;;
		cross) ln -s ../../target/beta/src "$R/self/skills/alpha" ;;
		reverse) ln -s ../../target "$R/self/skills/alpha" ;;
		external) ln -s ../../ext "$R/self/skills/alpha" ;;
	esac
	ln -s self/skills/beta "$R/lb"
}

# stops SHAPE TARGET NAMES: the layout is to stop (the table at the top).
stops() {
	case "$2" in
		into-beta | into-skills) return 0 ;;
		missing) return 1 ;;
	esac
	case "$1" in
		plain | external) return 1 ;;
		same | holds) [ "$3" != beta ] ;;
		cross) [ "$3" != alpha ] ;;
		reverse) return 0 ;;
	esac
}

for shape in plain same holds cross reverse external; do
	for target in exists missing dotdot-ok into-beta into-skills relative; do
		# The target as CLAUDE_SKILLS_DIR spells it (relative to $R for "relative"), and where
		# mkdir -p makes it, from $R.
		case "$target" in
			exists) spelt="$W/r/target" dir=target ;;
			missing) spelt="$W/r/newt" dir=newt ;;
			dotdot-ok) spelt="$W/r/new/../target" dir=target ;;
			into-beta) spelt="$W/r/new/../lb/inner" dir="" ;;
			into-skills) spelt="$W/r/new/../lb/../zz/inner" dir="" ;;
			relative) spelt=target dir=target ;;
		esac
		for how in rsync norsync; do
			if [ "$how" = rsync ]; then path_run="$PATH"; else path_run="$NORSYNC"; fi
			for names in all alpha beta; do
				if [ "$names" = all ]; then selected="alpha beta"; else selected="$names"; fi
				for mode in install check; do
					label="$shape, target $target, $how, $names, $mode"
					layout "$shape"
					set --
					[ "$mode" = check ] && set -- --check
					[ "$names" = all ] || set -- "$@" "$names"
					before="$(snap "$R")"
					if LC_ALL=C grep -qxF -- "f ./self/install.sh $(cksum <"$SCRIPT")" <<<"$before"; then
						ok "$label: the sandbox is read"
					else
						bad "$label: the sandbox is read"
					fi
					OUT="$(cd "$R" && CLAUDE_SKILLS_DIR="$spelt" HOME="$W/home" PATH="$path_run" "$BASH" "$R/self/install.sh" "$@" 2>&1)"
					RC=$?
					after="$(snap "$R")"
					if stops "$shape" "$target" "$names"; then
						status "$label: exit 1" 1
						said "$label: it stops" '^install\.sh: .*\(nothing was installed or compared\)'
						same "$label: nothing changed" "$before" "$after"
					elif [ "$mode" = check ]; then
						not_said "$label: not stopped" 'nothing was installed or compared'
						same "$label: nothing changed" "$before" "$after"
					else
						status "$label: exit 0" 0
						not_said "$label: not stopped" 'nothing was installed or compared'
						drop="./new ./newt"
						for skill in $selected; do
							drop="$drop ./$dir/$skill"
							src="$(cd -P -- "$R/self/skills/$skill" && pwd)"
							if diff -r "$src" "$R/$dir/$skill" >/dev/null 2>&1; then
								ok "$label: the copy of $skill is the skill"
							else
								bad "$label: the copy of $skill is the skill"
							fi
						done
						# shellcheck disable=SC2086 # the paths have no spaces
						same "$label: nothing else changed" "$(without "$before" $drop)" "$(without "$after" $drop)"
					fi
					rm -rf "$R"
				done
			done
		done
	done
done

if [ -s "$W/not-found" ]; then bad "commands not found: $(tr '\n' ' ' <"$W/not-found")"; fi

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
