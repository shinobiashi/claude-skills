#!/usr/bin/env bash
# Do the tests of the working tree fail with an old version of a skill? (suite-diff.sh)
#
# Usage:
#   bash suite-diff.sh <commit> <skill>                  # every suite of the skill
#   bash suite-diff.sh <commit> <skill> <test-x.sh>...   # these suites only (file names in its scripts/)
#   bash suite-diff.sh --bash /bin/bash --python /usr/bin/python3 <commit> <skill> ...
#                                                        # with these interpreters (see test-all.sh --help)
#
# A test that was added for a fix should fail without the fix. This runs the suites as they are in the
# working tree twice, and compares the names of the checks that failed:
#   old  skills/<skill>/ of <commit> (itself, not a merge-base), with its scripts/test-*.sh replaced by
#        the suites of the working tree
#   now  skills/<skill>/ of the working tree: the files that git tracks or would track, uncommitted
#        changes included, ignored files left out
# Each is put into a git repository of its own in a temporary directory, with no other skill and nothing
# from the top of the tree, and its suites run there without arguments, one after the other, under
# test-all.sh (the one next to this script). Both are taken out in the same way: a check that fails
# because something is missing there fails with both. Apart from the suites, a file that both versions
# have is the one of its version: a fixture that was changed too is the old one in "old".
#
# Run it anywhere in the working tree to check. The skill must be a directory directly under skills/,
# spelled as it is there (case included; one trailing slash is dropped), and in <commit> under the same
# name. Suites at the top (test-install.sh) are not for this script: give them the path of the old script.
#
# What is printed: the result of each suite with both versions; the checks that failed with the old
# version only, with both, and with the working tree only (a name that failed twice is counted twice);
# the files that the old version does not have, since a check that reads one of them may fail for that
# reason alone; the end of the output of a suite that stopped before its result line. A check that a
# suite did not reach is not among those that failed. What the suites skipped with the working tree is
# listed too: a check that failed with the old version and is skipped now counts as caught all the same.
#
# Exit status:
#   0  at least one check failed with the old version, and every suite passed with the working tree
#   1  no check failed with the old version (also when its suites failed in another way: they could not
#      start, or stopped early), or a suite did not pass with the working tree
#   2  usage error, or anything else failed
#   129, 130, 131, 141, 143  stopped by SIGHUP, SIGINT, SIGQUIT, SIGPIPE, SIGTERM (the suites are stopped too)

set -euo pipefail
# A command that fails unexpectedly ends the script with 2, not with its own status: that is often 1,
# which would read as "the tests do not catch it". -E: in functions and subshells too.
set -E
SELF_NAME="suite-diff.sh"
trap 'if [ "$?" -eq 141 ]; then exit 141; fi; [ "$BASH_SUBSHELL" -gt 0 ] || echo "${SELF_NAME}: a command failed on line ${LINENO}" >&2; exit 2' ERR
unset CDPATH

SELF="${BASH_SOURCE[0]}"
TEST_ALL="$(cd "$(dirname "$SELF")" && pwd)/test-all.sh"
OPTIONS=()
RAW=()
WORK=

# The leading comment block, without the shebang.
usage() { LC_ALL=C awk 'NR == 1 { next } /^#/ { print; next } { exit }' "$SELF"; }
die() {
	echo "${SELF_NAME}: $*" >&2
	exit 2
}

while [ $# -gt 0 ]; do
	case "$1" in
		--bash | --python)
			if [ $# -lt 2 ] || [ -z "$2" ]; then die "$1 needs a value (see --help)"; fi
			# test-all.sh runs in another directory.
			case "$2" in
				/*) OPTIONS+=("$1" "$2") ;;
				*/*) OPTIONS+=("$1" "${PWD}/$2") ;;
				*) OPTIONS+=("$1" "$2") ;;
			esac
			shift
			;;
		-h | --help)
			usage
			exit 0
			;;
		--)
			shift
			while [ $# -gt 0 ]; do
				RAW+=("$1")
				shift
			done
			break
			;;
		-*) die "unknown option: $1 (see --help)" ;;
		*) RAW+=("$1") ;;
	esac
	shift
done
[ "${#RAW[@]}" -ge 2 ] || die "name a commit and a skill (see --help)"
[ -f "$TEST_ALL" ] || die "no test-all.sh next to this script"

if ! TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || [ -z "$TOP" ]; then
	die "not in a git working tree (run it inside the repository to check)"
fi
COMMIT="${RAW[0]}"
case "$COMMIT" in '' | -*) die "not a commit: '${COMMIT}'" ;; esac
if ! SHA="$(git -C "$TOP" rev-parse --verify --quiet "${COMMIT}^{commit}")"; then die "not a commit: ${COMMIT}"; fi
SHORT="$(git -C "$TOP" rev-parse --short "$SHA")"

# spelled DIR NAME: NAME is an entry of DIR as it is spelled there. A file system that ignores case
# finds skills/Alpha for skills/alpha; git does not.
spelled() {
	local d
	for d in "$1/"* "$1/".[!.]*; do
		[ "${d##*/}" = "$2" ] && return 0
	done
	return 1
}

NAME="${RAW[1]%/}"
case "$NAME" in '' | . | .. | */*) die "not the name of a skill: '${RAW[1]}'" ;; esac
SKILL="${TOP}/skills/${NAME}"
if ! spelled "${TOP}/skills" "$NAME" || [ ! -d "$SKILL" ]; then
	die "no such directory in skills/ (names are case-sensitive): '${NAME}'"
fi
if [ -L "$SKILL" ] || [ -L "${SKILL}/scripts" ]; then die "a symbolic link, or its scripts/ is one: '${NAME}'"; fi
TYPE="$(git -C "$TOP" cat-file -t "${SHA}:skills/${NAME}" 2>/dev/null || echo none)"
if [ "$TYPE" != tree ]; then die "no skills/${NAME}/ in ${SHORT}: there is no old version to test"; fi

TESTS=()
if [ "${#RAW[@]}" -gt 2 ]; then
	for t in "${RAW[@]:2}"; do
		case "$t" in
			*/*) die "not the name of a suite in skills/${NAME}/scripts/: '${t}'" ;;
			test-*.sh) ;;
			*) die "not the name of a suite (test-*.sh): '${t}'" ;;
		esac
		if ! spelled "${SKILL}/scripts" "$t" || [ ! -f "${SKILL}/scripts/${t}" ]; then
			die "no such suite in skills/${NAME}/scripts/ (names are case-sensitive): '${t}'"
		fi
		TESTS+=("$t")
	done
else
	for t in "${SKILL}/scripts/"test-*.sh; do
		if [ -f "$t" ]; then TESTS+=("${t##*/}"); fi
	done
	[ "${#TESTS[@]}" -gt 0 ] || die "no scripts/test-*.sh in skills/${NAME}/"
fi

# From here on git works in the temporary repositories too: a GIT_DIR of the caller (a hook) would send
# their commits to the repository under test.
# shellcheck disable=SC2046  # names of variables, one per line
unset $(git rev-parse --local-env-vars)

# Stopping and cleaning up -----------------------------------------------------------------------

# shellcheck disable=SC2329  # called from the EXIT trap
cleanup() {
	local rc=$? pid
	trap '' INT QUIT TERM HUP PIPE
	trap - ERR
	set +e
	if [ -n "$WORK" ]; then
		# test-all.sh stops its suites at TERM. It ignores INT: it was started with &.
		for pid in $(jobs -p); do
			kill -TERM "$pid" 2>/dev/null
			wait "$pid" 2>/dev/null
		done
		case "$WORK" in
			*/suite-diff.*) rm -rf "${WORK:?}" 2>/dev/null ;;
		esac
		if [ -e "$WORK" ]; then echo "${SELF_NAME}: could not remove ${WORK}; remove it by hand" >&2; fi
	fi
	exit "$rc"
}
# shellcheck disable=SC2329  # called from the signal traps
on_signal() {
	trap '' INT QUIT TERM HUP PIPE
	exit "$1"
}
trap cleanup EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 131' QUIT
# Output piped into `head` that has exited: clean up too (a plain SIGPIPE would end the script without it).
trap 'on_signal 141' PIPE
trap 'on_signal 143' TERM

# test-all.sh runs in another directory.
case "${TMPDIR:-/}" in /*) ;; *) export TMPDIR="${PWD}/${TMPDIR}" ;; esac
TMP_ROOT="${TMPDIR:-/tmp}"
if ! WORK="$(mktemp -d "${TMP_ROOT%/}/suite-diff.XXXXXX")" || [ -z "$WORK" ] || [ ! -d "$WORK" ]; then
	WORK=
	die "could not create a temporary directory"
fi

# The two trees ----------------------------------------------------------------------------------

mkdir "${WORK}/old" "${WORK}/now" "${WORK}/suites"
if ! git --literal-pathspecs -C "$TOP" archive "$SHA" -- "skills/${NAME}" | tar -x -f - -C "${WORK}/old"; then
	die "could not take skills/${NAME} of ${SHORT} out (git archive | tar)"
fi
git --literal-pathspecs -C "$TOP" ls-files -z --cached --others --exclude-standard --full-name \
	-- "skills/${NAME}" >"${WORK}/files" || die "git ls-files failed in ${TOP}"
while IFS= read -r -d '' f; do
	# Not one that is deleted in the working tree (or is a directory: a submodule).
	if [ ! -L "${TOP}/${f}" ] && [ ! -f "${TOP}/${f}" ]; then continue; fi
	mkdir -p "${WORK}/now/${f%/*}"
	cp -pP "${TOP}/${f}" "${WORK}/now/${f}"
done <"${WORK}/files"

OLD_SCRIPTS="${WORK}/old/skills/${NAME}/scripts"
NOW_SCRIPTS="${WORK}/now/skills/${NAME}/scripts"
if [ -L "$OLD_SCRIPTS" ]; then die "skills/${NAME}/scripts is a symbolic link in ${SHORT}"; fi
mkdir -p "$OLD_SCRIPTS"
for t in "${TESTS[@]}"; do
	[ -f "${NOW_SCRIPTS}/${t}" ] || die "git ignores skills/${NAME}/scripts/${t}"
	# What a link points to: the old version may not have it.
	cp -pL "${NOW_SCRIPTS}/${t}" "${WORK}/suites/${t}"
done
rm -f "${OLD_SCRIPTS:?}/"test-*.sh "${NOW_SCRIPTS:?}/"test-*.sh

for tree in old now; do
	(cd "${WORK}/${tree}" && find "skills/${NAME}" ! -type d) | LC_ALL=C sort >"${WORK}/${tree}.files"
done
LC_ALL=C comm -13 "${WORK}/old.files" "${WORK}/now.files" >"${WORK}/missing"

# in_tree TREE ARGS...: git in this tree, without the user's hooks and signing. The repository is named:
# if there is none, git must not go on to one above it (TMPDIR may be inside the repository under test).
in_tree() {
	local dir="${WORK}/$1"
	shift
	git -C "$dir" --git-dir="${dir}/.git" --work-tree="$dir" -c core.hooksPath=/dev/null \
		-c user.name=suite-diff -c user.email=suite-diff@example.invalid -c commit.gpgsign=false "$@"
}
for tree in old now; do
	cp -pP "${WORK}/suites/"test-*.sh "${WORK}/${tree}/skills/${NAME}/scripts/"
	# -f: also what a global ignore file names.
	{
		in_tree "$tree" init -q . && in_tree "$tree" add -A -f . && in_tree "$tree" commit -q -m "$tree"
	} >"${WORK}/git.log" 2>&1 || {
		cat "${WORK}/git.log" >&2
		die "could not make a repository of the ${tree} version"
	}
done

# Running ----------------------------------------------------------------------------------------

echo "${SELF_NAME}: ${TOP}"
echo "  skills/${NAME}: the suites of the working tree, with ${SHORT} (old) and with the working tree (now)"

# run_tree TREE: run the suites in this tree. They may fail; test-all.sh may not. --jobs 1: a check that
# fails under load only would read as one that catches something.
run_tree() {
	local rc=0
	(
		cd "${WORK}/$1"
		exec "$BASH" "$TEST_ALL" --jobs 1 --record "${WORK}/$1.record" \
			${OPTIONS[@]+"${OPTIONS[@]}"} -- "$NAME"
	) </dev/null >"${WORK}/$1.out" 2>&1 &
	wait "$!" || rc=$?
	case "$rc" in
		0 | 1) ;;
		*)
			cat "${WORK}/$1.out" >&2
			die "test-all.sh ended with ${rc} for the ${1} version"
			;;
	esac
}
run_tree old
run_tree now

# The comparison ---------------------------------------------------------------------------------

# suites TREE: a line for each suite, and the end of the output of one without a result line. STOPPED is
# how many of these there are.
suites() {
	local kind suite verdict passed failed why
	STOPPED=0
	while IFS=$'\t' read -r kind _ suite verdict passed failed why; do
		[ "$kind" = suite ] || continue
		if [ "$verdict" = PASS ]; then
			echo "  $1  ${suite##*/}  passed=${passed} failed=0"
		elif [ "$passed" != - ]; then
			echo "  $1  ${suite##*/}  passed=${passed} failed=${failed}  <- ${why}"
		else
			STOPPED=$((STOPPED + 1))
			echo "  $1  ${suite##*/}  <- ${why}: the checks after that did not run. The end of its output:"
			LC_ALL=C awk -v head="=== ${suite}: " '
				index($0, "=== ") == 1 { on = (index($0, head) == 1); next }
				on && /^    \| / { line[n++] = $0; next }
				{ if (!/^    /) on = 0 }
				END { for (i = (n > 8 ? n - 8 : 0); i < n; i++) print "  " line[i] }' "${WORK}/$1.out"
		fi
	done <"${WORK}/$1.record"
}
suites old
OLD_STOPPED="$STOPPED"
suites now

# Into WORK/compared: kind (old, both, now), count, suite and name of the checks that failed.
LC_ALL=C awk -F '\t' '
	$1 != "FAIL" { next }
	{
		k = $0
		sub(/^[^\t]*\t[^\t]*\t/, "", k)
		suite = k
		sub(/\t.*/, "", suite)
		sub(/^[^\t]*\t/, "", k)
		sub(/.*\//, "", suite)
		k = suite "\t" k
		if (!(k in seen)) { seen[k] = 1; key[n++] = k }
		if (FILENAME == ARGV[1]) o[k]++; else w[k]++
	}
	END {
		for (i = 0; i < n; i++) {
			k = key[i]
			both = (o[k] < w[k] ? o[k] : w[k]) + 0
			if (o[k] > both) printf "old\t%d\t%s\n", o[k] - both, k
			if (both) printf "both\t%d\t%s\n", both, k
			if (w[k] > both) printf "now\t%d\t%s\n", w[k] - both, k
		}
	}' "${WORK}/old.record" "${WORK}/now.record" >"${WORK}/compared"

# section KIND TITLE: the checks of one kind, if there are any; COUNT is how many.
section() {
	COUNT="$(LC_ALL=C awk -F '\t' -v kind="$1" '$1 == kind { n += $2 } END { print n + 0 }' "${WORK}/compared")"
	[ "$COUNT" -gt 0 ] || return 0
	echo "$2: ${COUNT}"
	LC_ALL=C awk -F '\t' -v kind="$1" '
		$1 == kind {
			name = $0
			sub(/^[^\t]*\t[^\t]*\t[^\t]*\t/, "", name)
			print "  " $3 ": " name ($2 > 1 ? "  (" $2 " times)" : "")
		}' "${WORK}/compared"
}
section old "FAILED WITH THE OLD VERSION ONLY"
CAUGHT="$COUNT"
section both "FAILED WITH BOTH"
section now "FAILED WITH THE WORKING TREE ONLY"

LC_ALL=C awk -F '\t' '
	$1 == "skip" {
		if (!n++) print "Skipped with the working tree (a check named above that is skipped there did not pass there):"
		suite = $3
		sub(/.*\//, "", suite)
		sub(/^[^\t]*\t[^\t]*\t[^\t]*\t/, "")
		print "  " suite ": " $0
	}' "${WORK}/now.record"

if [ -s "${WORK}/missing" ]; then
	echo "Not in the old version (a check that reads one of these may fail for that reason alone):"
	LC_ALL=C awk '{ print "  " $0 }' "${WORK}/missing"
fi

RESULT=0
if LC_ALL=C grep -q $'^suite\t[^\t]*\t[^\t]*\tFAIL\t' "${WORK}/now.record"; then
	echo "${SELF_NAME}: a suite does not pass with the working tree"
	RESULT=1
fi
if [ "$CAUGHT" -eq 0 ]; then
	if [ "$OLD_STOPPED" -gt 0 ]; then
		echo "${SELF_NAME}: no check failed with ${SHORT} only, but a suite stopped before its end there: it says nothing about the change"
	else
		echo "${SELF_NAME}: no check failed with ${SHORT} only: the tests do not catch the change"
	fi
	RESULT=1
fi
if [ "$RESULT" -eq 0 ]; then
	echo "${SELF_NAME}: ${CAUGHT} check(s) failed with ${SHORT}, and every suite passed with the working tree"
fi
exit "$RESULT"
