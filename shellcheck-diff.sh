#!/usr/bin/env bash
# Did a change add shellcheck findings to a skill? (shellcheck-diff.sh)
#
# Usage:
#   bash shellcheck-diff.sh <skill>...               # old version: the merge-base of origin/main and HEAD
#   bash shellcheck-diff.sh --base <ref> <skill>...  # old version: the merge-base of <ref> and HEAD
#
# Run it anywhere in the working tree to check: the tree is the top of the git working tree of the
# current directory, not the directory of this script. Each name must be a directory directly under
# skills/ there (one trailing slash is dropped).
#
# For each skill, `shellcheck --norc -x -f gcc` runs twice, each time from its own root with paths
# relative to that root:
#   now  every *.sh under skills/<skill>/ in the working tree that git tracks or would track
#        (uncommitted and untracked files included, ignored files left out)
#   old  every *.sh under skills/<skill>/ in the old version, taken out with `git archive` into a
#        temporary directory together with the rest of the skill (for the files that `source` reads)
# --norc keeps .shellcheckrc files out of both runs: the working tree and the temporary directory have
# different parent directories to search.
#
# A finding is compared without its line and column; its path from the root, severity, message and
# code stay. Findings are counted as a multiset: a finding that appears twice where it appeared once
# is one added. A skill that is not in the old version has all its findings added.
#
# Exit status:
#   0  no finding was added (findings that are gone are listed for reference)
#   1  findings were added: each is listed with its count in the old version and now
#   2  usage error, or git, tar or shellcheck failed (shellcheck exiting with other than 0 or 1)
#
# Run `git fetch` first if origin/main may be behind.

set -euo pipefail

SELF_NAME="shellcheck-diff.sh"
SELF="${BASH_SOURCE[0]}"
BASE="origin/main"
RAW=()
NAMES=()
WORK=
TAB="$(printf '\t')"

# The leading comment block, without the shebang.
usage() { LC_ALL=C awk 'NR == 1 { next } /^#/ { print; next } { exit }' "$SELF"; }
die() {
	echo "${SELF_NAME}: $*" >&2
	exit 2
}

while [ $# -gt 0 ]; do
	case "$1" in
		--base)
			[ $# -ge 2 ] || die "--base needs a ref (see --help)"
			BASE="$2"
			shift 2
			continue
			;;
		--base=*) BASE="${1#--base=}" ;;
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
case "$BASE" in
	'' | -*) die "--base needs a ref, not '${BASE}'" ;;
esac
[ "${#RAW[@]}" -gt 0 ] || die "name at least one skill (see --help)"

if ! TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || [ -z "$TOP" ]; then
	die "not in a git working tree (run it inside the repository to check)"
fi
[ -d "${TOP}/skills" ] || die "no skills/ directory at the top of the working tree ${TOP}"

# add_name NAME: keep each name once, in the order given.
add_name() {
	local n
	for n in ${NAMES[@]+"${NAMES[@]}"}; do
		[ "$n" = "$1" ] && return 0
	done
	NAMES+=("$1")
}

# Every name is checked before anything runs; a bad name is listed as given.
bad=()
for arg in "${RAW[@]}"; do
	name="${arg%/}"
	case "$name" in
		'' | . | .. | */*) bad+=("$arg") ;;
		*) if [ -d "${TOP}/skills/${name}" ]; then add_name "$name"; else bad+=("$arg"); fi ;;
	esac
done
if [ "${#bad[@]}" -gt 0 ]; then
	echo "${SELF_NAME}: not a skill in ${TOP}/skills/ (nothing was checked):" >&2
	for arg in "${bad[@]}"; do echo "  '${arg}'" >&2; done
	exit 2
fi

command -v shellcheck >/dev/null 2>&1 || die "shellcheck is not installed (brew install shellcheck)"

if ! BASE_SHA="$(git -C "$TOP" rev-parse --verify --quiet "${BASE}^{commit}")" || [ -z "$BASE_SHA" ]; then
	die "not a commit: ${BASE}"
fi
if ! OLD="$(git -C "$TOP" merge-base "$BASE_SHA" HEAD 2>/dev/null)" || [ -z "$OLD" ]; then
	die "${BASE} and HEAD have no common ancestor (or HEAD has no commit yet)"
fi
OLD_SHORT="$(git -C "$TOP" rev-parse --short "$OLD")"

# shellcheck disable=SC2329  # called from the EXIT trap
cleanup() {
	local rc=$?
	trap '' INT TERM HUP PIPE
	case "$WORK" in
		*/shellcheck-diff.*) rm -rf "$WORK" 2>/dev/null || true ;;
	esac
	if [ -n "$WORK" ] && [ -e "$WORK" ]; then
		echo "${SELF_NAME}: could not remove ${WORK}; remove it by hand" >&2
	fi
	exit "$rc"
}
# shellcheck disable=SC2329  # called from the signal traps
on_signal() {
	trap '' INT TERM HUP PIPE
	exit "$1"
}
trap cleanup EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
# Output piped into `head` that has exited: clean up too (a plain SIGPIPE would end the script without it).
trap 'on_signal 141' PIPE
trap 'on_signal 143' TERM

TMP_ROOT="${TMPDIR:-/tmp}"
if ! WORK="$(mktemp -d "${TMP_ROOT%/}/shellcheck-diff.XXXXXX")" || [ -z "$WORK" ] || [ ! -d "$WORK" ]; then
	WORK=
	die "could not create a temporary directory"
fi
mkdir "${WORK}/old" || die "could not create ${WORK}/old"

echo "${SELF_NAME}: ${TOP}"
if [ "$OLD" = "$BASE_SHA" ]; then
	echo "  old version: ${OLD_SHORT} (${BASE})"
else
	echo "  old version: ${OLD_SHORT} (merge-base of ${BASE} $(git -C "$TOP" rev-parse --short "$BASE_SHA") and HEAD)"
fi

# list_now SKILL LIST: into LIST, the *.sh files of skills/SKILL in the working tree that git tracks or
# would track (regular files only), NUL-separated, relative to the top.
list_now() {
	local f
	git --literal-pathspecs -C "$TOP" ls-files -z -c -o --exclude-standard -- "skills/$1" >"${WORK}/ls" ||
		die "git ls-files failed for skills/$1"
	: >"$2"
	while IFS= read -r -d '' f; do
		case "$f" in *.sh) ;; *) continue ;; esac
		if [ -f "${TOP}/${f}" ] && [ ! -L "${TOP}/${f}" ]; then printf '%s\0' "$f" >>"$2"; fi
	done <"${WORK}/ls"
	# An unmerged path is listed once for each stage.
	LC_ALL=C sort -z -u "$2" >"${WORK}/ls" || die "could not sort the files of skills/$1"
	cp "${WORK}/ls" "$2" || die "could not write ${2}"
}

# list_old SKILL LIST: into LIST, the *.sh files of skills/SKILL in the old version (regular files
# only), NUL-separated, relative to the top.
list_old() {
	local rec mode path
	git --literal-pathspecs -C "$TOP" ls-tree -r -z "$OLD" -- "skills/$1" >"${WORK}/ls" ||
		die "git ls-tree failed for skills/$1 in ${OLD_SHORT}"
	: >"$2"
	while IFS= read -r -d '' rec; do
		mode="${rec%% *}"
		path="${rec#*"$TAB"}"
		case "$mode" in 100644 | 100755) ;; *) continue ;; esac
		case "$path" in *.sh) printf '%s\0' "$path" >>"$2" ;; esac
	done <"${WORK}/ls"
}

# findings ROOT LIST OUT: into OUT, the findings of shellcheck on the files in LIST (paths relative to
# ROOT, run from ROOT), with the line and column taken out, sorted. No file: no finding, and shellcheck
# is not run (with no file it would stop with a usage error).
findings() {
	local root="$1" list="$2" out="$3" f rc=0
	local files=()
	while IFS= read -r -d '' f; do files+=("$f"); done <"$list"
	: >"$out"
	[ "${#files[@]}" -gt 0 ] || return 0
	(cd "$root" 2>/dev/null || exit 125; exec shellcheck --norc -x -f gcc "${files[@]}") \
		>"${WORK}/sc.out" 2>"${WORK}/sc.err" || rc=$?
	[ ! -s "${WORK}/sc.err" ] || cat "${WORK}/sc.err" >&2
	case "$rc" in
		0 | 1) ;;
		*)
			[ ! -s "${WORK}/sc.out" ] || cat "${WORK}/sc.out" >&2
			die "shellcheck exited with ${rc} in ${root}"
			;;
	esac
	if [ "$rc" -eq 1 ] && [ ! -s "${WORK}/sc.out" ]; then
		die "shellcheck exited with 1 in ${root} but reported no finding"
	fi
	if LC_ALL=C grep -qvE '^[^:]+:[0-9]+:[0-9]+: ' "${WORK}/sc.out"; then
		echo "${SELF_NAME}: lines from shellcheck that are not in the gcc format (path:line:column: ...):" >&2
		LC_ALL=C grep -vE '^[^:]+:[0-9]+:[0-9]+: ' "${WORK}/sc.out" >&2 || true
		die "unexpected output from shellcheck in ${root}"
	fi
	if ! LC_ALL=C sed -E 's/^([^:]+):[0-9]+:[0-9]+: /\1: /' "${WORK}/sc.out" | LC_ALL=C sort >"$out"; then
		die "could not sort the findings of shellcheck in ${root}"
	fi
}

# count FILE: the number of lines in FILE.
count() { LC_ALL=C awk 'END { print NR }' "$1"; }

: >"${WORK}/all.old"
: >"${WORK}/all.now"
i=0
for name in "${NAMES[@]}"; do
	i=$((i + 1))
	list_now "$name" "${WORK}/now.list"
	findings "$TOP" "${WORK}/now.list" "${WORK}/now.${i}"
	note=
	if [ "$(git -C "$TOP" cat-file -t "${OLD}:skills/${name}" 2>/dev/null)" = tree ]; then
		list_old "$name" "${WORK}/old.list"
		if ! git --literal-pathspecs -C "$TOP" archive "$OLD" -- "skills/${name}" | tar -x -f - -C "${WORK}/old"; then
			die "could not take skills/${name} out of ${OLD_SHORT} (git archive | tar)"
		fi
		findings "${WORK}/old" "${WORK}/old.list" "${WORK}/old.${i}"
	else
		: >"${WORK}/old.${i}"
		note=" (not in ${OLD_SHORT}: every finding counts as added)"
	fi
	echo "  ${name}: $(count "${WORK}/old.${i}") -> $(count "${WORK}/now.${i}")${note}"
	cat "${WORK}/old.${i}" >>"${WORK}/all.old"
	cat "${WORK}/now.${i}" >>"${WORK}/all.now"
done

# One line per finding whose count changed: sign, count in the old version, count now, finding; sorted
# by the finding.
if ! LC_ALL=C awk '
	FILENAME == ARGV[1] { o[$0]++; k[$0] = 1; next }
	{ n[$0]++; k[$0] = 1 }
	END {
		for (f in k) {
			if (n[f] > o[f]) printf "+\t%d\t%d\t%s\n", o[f], n[f], f
			else if (n[f] < o[f]) printf "-\t%d\t%d\t%s\n", o[f], n[f], f
		}
	}' "${WORK}/all.old" "${WORK}/all.now" | LC_ALL=C sort -t "$TAB" -k4 >"${WORK}/changed"; then
	die "could not compare the findings"
fi

# section SIGN: the lines of one sign, as "  +1 (1 -> 2)  <finding>".
section() {
	LC_ALL=C awk -F '\t' -v sign="$1" '
		$1 == sign {
			f = $0
			sub(/^[^\t]*\t[^\t]*\t[^\t]*\t/, "", f)
			d = $3 - $2
			if (d < 0) d = -d
			printf "  %s%d (%d -> %d)  %s\n", sign, d, $2, $3, f
		}' "${WORK}/changed"
}
added="$(LC_ALL=C awk -F '\t' '$1 == "+" { s += $3 - $2 } END { print s + 0 }' "${WORK}/changed")"
gone="$(LC_ALL=C awk -F '\t' '$1 == "-" { s += $2 - $3 } END { print s + 0 }' "${WORK}/changed")"

if [ "$added" -gt 0 ]; then
	echo "NEW: ${added} finding(s) added"
	section +
fi
if [ "$gone" -gt 0 ]; then
	echo "GONE (for reference): ${gone} finding(s) fewer"
	section -
fi
if [ "$added" -gt 0 ]; then
	echo "${SELF_NAME}: ${added} finding(s) added since ${OLD_SHORT}"
	exit 1
fi
echo "${SELF_NAME}: no finding added since ${OLD_SHORT}"
exit 0
