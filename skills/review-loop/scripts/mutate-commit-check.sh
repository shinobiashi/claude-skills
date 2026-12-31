#!/usr/bin/env bash
# mutate-commit-check.sh — prove that a check built from a commit notices a
# broken commit.
#
# The commit version of mutate-check.sh. Some checks read a commit, not the
# working tree: a distribution ZIP built with `git archive <commit>` (its
# .distignore, the version in every file, the files at its top, no links,
# files shipped as they came), say. Changing the working tree changes nothing
# such a check sees. This builds the mutation as a commit object of its own —
# from a temporary index, with the commit as its parent — passes its sha to the
# check, and says whether the check noticed. The working tree, the index,
# HEAD, the branches and the tags are never touched: the commit is on no ref,
# and git gc removes it with the blobs this wrote.
#
# Why a script: the manual sequence (GIT_INDEX_FILE, read-tree, update-index
# --cacheinfo, write-tree, commit-tree) has silent failures. Without --add,
# update-index cannot add a path the commit lacks, and the commit came out
# with the tree of HEAD: the check passed and read as "not caught" (twice in
# wcpdf-jp-v2 PR #5). A mutation script that put files back with
# `git checkout` also rolled back fixes that were not committed yet.
#
# Usage:
#   mutate-commit-check.sh --test-cmd '<command with {sha}>' <mutation>... [options]
#
# Mutations (one or more, applied in the order given, each on the result of
# the ones before it). Paths are paths in the commit, from the top of the
# repository, whatever the current directory:
#   --put <path> <src>              give <path> the content of the file <src>
#                                   (added when the commit lacks it). An
#                                   existing file keeps its mode; a new one is
#                                   100755 when <src> is executable, else 100644
#   --replace <path> <old> <new>    literal replacement of the first occurrence
#   --delete-matching <path> <regex>  delete every line matching the regex
#                                   (Python's re, as mutate-check.sh)
#   --remove <path>                 remove a file, or every file under a directory
#   --symlink <path> <target>       make <path> a symbolic link (mode 120000)
#   --chmod <path> <644|755>        change the mode of a file
#   --replace and --delete-matching read the file as it is in the commit being
#   built — not the working tree — and keep its line ends (CRLF stays CRLF; the
#   regex and <old> see them as "\n"), as mutate-check.sh does. The file is
#   read as UTF-8. Content is stored as given (no autocrlf or attributes).
#   A mutation that changes nothing is refused (exit 2), and so is a set of
#   mutations whose commit has the tree of the base.
#
# Options:
#   --test-cmd <cmd>   the check, run with bash -c in the current directory.
#                      Every {sha} in it becomes the sha of the mutated commit;
#                      one without {sha} would check the base and is refused
#   --base <ref>       the commit to mutate (default HEAD); it is the parent
#   --expect-exit <n>  the exit status of a check that noticed. Without it, 1
#                      to 125 count, 0 is NOT CAUGHT, and 126, 127 (the command
#                      could not run) and 128 or more (killed by a signal)
#                      conclude nothing (exit 2). Pass it when the check has an
#                      exit status of its own for a usage error (bin/build-zip.sh:
#                      1 FAIL, 2 usage): otherwise that error reads as CAUGHT
#   --expect <ERE>     additionally require a line of the check's output to
#                      match (the FAIL line that names the broken rule). The
#                      output is read as mutate-check.sh reads it: as UTF-8, with
#                      its terminal escapes (colour) taken out and each byte that
#                      is not UTF-8 replaced (U+FFFD; not without python3).
#                      Checked before anything runs: one grep -E cannot compile
#                      is a setup error
#   --dry-run          build the commit, show its sha and
#                      `git diff --stat --summary <base> <sha>`, and stop
#                      (--test-cmd is then optional)
#   --quiet            only print the verdict
#
# Afterwards HEAD, the refs, the index (its skip-worktree and assume-unchanged
# flags too), `git status` and the content of each file it lists (a modified
# or untracked file keeps its status line however much more it changes) are
# compared with their state before the run. This script changes none of them,
# and writes nothing under .git but objects; when they differ, the test command
# (or something running at the same time) did, and that is reported after the
# verdict with exit 2.
#
# Exit codes (as mutate-check.sh):
#   0  the mutation was caught
#   1  the mutation was NOT caught (the check passed, exited with another
#      status than --expect-exit, or printed no line matching --expect)
#   2  setup error, a test command that could not run or was killed, its output
#      could not be read (with --expect), the repository changed during the run,
#      or stopped by INT, TERM or HUP — nothing was concluded

set -uo pipefail

PROG="$(basename "$0")"

# Every path is read literally: without this, a name such as "[ab].php" would
# be a pathspec glob and match "a.php" too. A function, not an export: the test
# command runs with the caller's environment.
git() { GIT_LITERAL_PATHSPECS=1 command git "$@"; }

die() {
	printf '%s: %s\n' "$PROG" "$1" >&2
	exit 2
}

TEST_CMD=""
BASE_REF="HEAD"
EXPECT_EXIT=""
EXPECT=""
DRY_RUN=0
QUIET=0
# The mutations, as parallel arrays (bash 3.2 has no associative ones). N_MUT
# counts them: under `set -u`, bash 3.2 cannot expand an empty array.
N_MUT=0
MUT_KIND=()
MUT_PATH=()
MUT_A=()
MUT_B=()

add_mutation() {
	MUT_KIND[N_MUT]="$1"
	MUT_PATH[N_MUT]="$2"
	MUT_A[N_MUT]="${3:-}"
	MUT_B[N_MUT]="${4:-}"
	N_MUT=$((N_MUT + 1))
}

# How many arguments an option takes, checked before they are read: a missing
# one would shift the next option into its place.
need() {
	[ "$1" -gt "$2" ] || die "$3 needs $4"
}
# An option whose value is empty: --expect-exit '' or --expect '' (a variable
# that was never set) silently fell back to the default, and a usage error of
# the check read as CAUGHT.
nonempty() {
	[ -n "$2" ] || die "$1 has an empty value"
}

while [ $# -gt 0 ]; do
	case "$1" in
		--test-cmd) need $# 1 "$1" '<command>'; nonempty "$1" "$2"; TEST_CMD="$2"; shift 2 ;;
		--base) need $# 1 "$1" '<ref>'; nonempty "$1" "$2"; BASE_REF="$2"; shift 2 ;;
		--expect-exit) need $# 1 "$1" '<n>'; nonempty "$1" "$2"; EXPECT_EXIT="$2"; shift 2 ;;
		--expect) need $# 1 "$1" '<ERE>'; nonempty "$1" "$2"; EXPECT="$2"; shift 2 ;;
		--dry-run|-n) DRY_RUN=1; shift ;;
		--quiet|-q) QUIET=1; shift ;;
		--put) need $# 2 "$1" '<path> <src>'; add_mutation put "$2" "$3"; shift 3 ;;
		--replace) need $# 3 "$1" '<path> <old> <new>'; add_mutation replace "$2" "$3" "$4"; shift 4 ;;
		--delete-matching) need $# 2 "$1" '<path> <regex>'; add_mutation delete-matching "$2" "$3"; shift 3 ;;
		--remove) need $# 1 "$1" '<path>'; add_mutation remove "$2"; shift 2 ;;
		--symlink) need $# 2 "$1" '<path> <target>'; add_mutation symlink "$2" "$3"; shift 3 ;;
		--chmod) need $# 2 "$1" '<path> <644|755>'; add_mutation chmod "$2" "$3"; shift 3 ;;
		-h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
		*) die "unknown argument: $1" ;;
	esac
done

[ "$N_MUT" -gt 0 ] || die "a mutation is required (--put / --replace / --delete-matching / --remove / --symlink / --chmod)"
if [ -n "$TEST_CMD" ]; then
	case "$TEST_CMD" in
		*'{sha}'*) ;;
		*) die "--test-cmd has no {sha}: the check would read the base, not the mutated commit, and prove nothing" ;;
	esac
elif [ "$DRY_RUN" -eq 0 ]; then
	die "--test-cmd is required"
fi
if [ -n "$EXPECT_EXIT" ]; then
	case "$EXPECT_EXIT" in
		*[!0-9]*) die "--expect-exit takes a number from 1 to 255: $EXPECT_EXIT" ;;
	esac
	[ "$EXPECT_EXIT" -ge 1 ] && [ "$EXPECT_EXIT" -le 255 ] || die "--expect-exit takes a number from 1 to 255: $EXPECT_EXIT"
fi
# A pattern grep cannot compile made the check of the output fail with exit 2,
# read as "no match" (mutate-check.sh, issue #27): refused before anything runs.
# One empty line to read: BusyBox grep takes any pattern when it has none.
if [ -n "$EXPECT" ]; then
	err="$(grep -E -e "$EXPECT" 2>&1 >/dev/null <<<'')"
	[ $? -ne 2 ] || die "--expect is not a valid extended regular expression: $EXPECT (${err%%$'\n'*})"
fi

TOP="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$TOP" ] || die "not inside a git work tree"
BASE="$(git rev-parse --verify --quiet "${BASE_REF}^{commit}")" && [ -n "$BASE" ] || die "--base: not a commit: $BASE_REF"
BASE_TREE="$(git rev-parse --verify --quiet "${BASE}^{tree}")" && [ -n "$BASE_TREE" ] || die "could not read the tree of $BASE_REF"

# A path in the commit: "./" and a trailing "/" are dropped; an absolute path,
# "." / ".." / an empty component and a newline are refused (git would refuse
# some of them itself, but not before a --remove found nothing under them).
NORM=""
norm_path() {
	local p="$1" rest
	while [ "${p#./}" != "$p" ]; do p="${p#./}"; done
	while [ "${p%/}" != "$p" ]; do p="${p%/}"; done
	case "$p" in
		'') die "an empty path: $2" ;;
		/*) die "a path in the commit is from the top of the repository, not absolute: $1" ;;
		*$'\n'*) die "a path with a newline is not supported: $1" ;;
	esac
	rest="/$p/"
	case "$rest" in
		*/./*|*/../*|*//*) die "a path in the commit cannot hold '.', '..' or an empty component: $1" ;;
	esac
	NORM="$p"
}

# Only the commands below see the temporary index (and run from the top, where
# paths in the commit are paths). It is never exported: the test command runs
# with the caller's environment, index included. It is written whole: with
# core.splitIndex, each write left a .git/sharedindex.<sha> behind.
WORK_DIR="$(mktemp -d)" && [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ] || die "could not make a temporary directory"
INDEX="$WORK_DIR/index"
OUT_FILE="$WORK_DIR/out.txt"
tgit() { GIT_INDEX_FILE="$INDEX" GIT_LITERAL_PATHSPECS=1 command git -c core.splitIndex=false -C "$TOP" "$@"; }

# shellcheck disable=SC2329  # called from the traps below
cleanup() {
	trap '' INT TERM HUP
	rm -rf "$WORK_DIR"
}
# shellcheck disable=SC2329  # called from the traps below
on_signal() {
	trap '' INT TERM HUP
	printf '%s: stopped by SIG%s; nothing was concluded.\n' "$PROG" "$1" >&2
	cleanup
	exit 2
}
trap 'cleanup' EXIT
trap 'on_signal INT' INT
trap 'on_signal TERM' TERM
trap 'on_signal HUP' HUP

say() { [ "$QUIET" -eq 1 ] || printf '%s\n' "$1"; }

# What the run must leave as it found: HEAD, the refs (tags included), the
# index and git status (untracked files too). Written to a file: the -z output
# has NUL bytes, which a shell variable cannot hold. git status takes no
# optional lock: with one, it writes the stat data it refreshes back to
# .git/index, and this script would change the index it says it leaves alone.
# The index with -v: --stage alone shows no skip-worktree or assume-unchanged
# flag, and a check that set one changed nothing git status shows either.
snapshot() {
	{
		printf 'HEAD %s\n' "$(git -C "$TOP" rev-parse --verify --quiet HEAD)"
		printf 'symbolic HEAD %s\n' "$(git -C "$TOP" symbolic-ref --quiet HEAD)"
		printf -- '--- refs\n'
		git -C "$TOP" for-each-ref --format='%(objectname) %(refname)'
		printf -- '--- index (S: skip-worktree, lower case: assume-unchanged)\n'
		git -C "$TOP" ls-files -v --stage -z | tr '\0' '\n'
		printf -- '--- status\n'
		git --no-optional-locks -C "$TOP" status --porcelain=v1 -z --untracked-files=all >"$WORK_DIR/status"
		tr '\0' '\n' <"$WORK_DIR/status"
		printf -- '--- the content of each file it lists\n'
		listed_contents "$WORK_DIR/status"
	} >"$1" 2>&1
}
# A file that is already modified, or untracked, keeps its status line however
# much more it changes: the content of each file git status lists, as cksum
# lines (a link: its target). No git command here, so nothing writes the index.
# Directories (a submodule, a nested repository) and deleted files are skipped.
listed_contents() {
	local entry p
	: >"$WORK_DIR/listed"
	while IFS= read -r -d '' entry; do
		p="${entry:3}"
		# A rename or copy is followed by the path it came from.
		case "${entry:0:2}" in *[RC]*) IFS= read -r -d '' _ ;; esac
		if [ -L "$TOP/$p" ]; then
			printf 'link %s -> %s\n' "$p" "$(readlink "$TOP/$p")"
		elif [ -f "$TOP/$p" ]; then
			printf './%s\0' "$p" >>"$WORK_DIR/listed"
		fi
	done <"$1"
	# Not xargs -r: GNU xargs runs cksum once on empty input without it, and an
	# older BSD xargs may not take it. An empty list runs nothing.
	[ -s "$WORK_DIR/listed" ] || return 0
	(cd "$TOP" && xargs -0 cksum <"$WORK_DIR/listed")
}
snapshot "$WORK_DIR/before.txt"

# The temporary index's entries for a path (a file, or every file under a
# directory), one "mode sha stage<TAB>path" a line. Compared before and after
# each mutation: update-index says nothing when --force-remove finds no such
# path, or --cacheinfo writes the entry that is already there (the same bytes
# put, the mode already set).
entries() {
	tgit ls-files --stage -z -- "$1" | tr '\0' '\n'
}
# The entry of exactly this path (not of the files under a directory of the
# same name): "mode sha", or nothing.
ENTRY_MODE=""
ENTRY_SHA=""
entry_of() {
	local line
	ENTRY_MODE=""
	ENTRY_SHA=""
	while IFS= read -r line; do
		if [ "${line#*$'\t'}" = "$1" ]; then
			ENTRY_MODE="${line%% *}"
			line="${line#* }"
			ENTRY_SHA="${line%% *}"
		fi
	done < <(entries "$1")
}

# Stores content as given: no autocrlf, no attributes. With filters, a CRLF
# file put in a repository with core.autocrlf came out LF, and the mutation was
# not the one asked for.
hash_file() { git hash-object -w --no-filters -- "$1"; }
set_entry() {
	tgit update-index --add --cacheinfo "$1,$2,$3" || die "could not put $3 in the commit (see git's message above)"
}

# The line-end-preserving rewrite of mutate-check.sh's apply_mutation, on a
# copy of the blob: keep the two in step.
rewrite_text() {
	MCC_PROG="$PROG" MCC_MUTATION="$1" MCC_ARG1="$2" MCC_ARG2="$3" MCC_LABEL="$5" python3 - "$4" <<-'PY'
		import io, os, re, sys

		ENDS = re.compile('\r\n|\r|\n')


		class Refused(Exception):
		    """Why the mutation cannot be applied, said as is."""


		def as_read(text):
		    """open() in text mode: \r\n, then a lone \r, read as \n."""
		    return text.replace('\r\n', '\n').replace('\r', '\n')


		def raw_offset(raw, k):
		    """Offset k of as_read(raw) in raw: each \r\n before it is one longer."""
		    shift = 0
		    for match in re.finditer('\r\n', raw):
		        if match.start() - shift >= k:
		            break
		        shift += 1
		    return k + shift


		def read(name, label):
		    """The text of a file as it is, line ends included."""
		    with open(name, 'rb') as fh:
		        data = fh.read()
		    try:
		        return data.decode('utf-8')
		    except UnicodeDecodeError as error:
		        raise Refused(f'{label} is not UTF-8 text (byte {data[error.start]:#04x} at offset {error.start})')


		path, mutation = sys.argv[1], os.environ['MCC_MUTATION']
		try:
		    raw = read(path, os.environ['MCC_LABEL'])
		    if mutation == 'delete-matching':
		        try:
		            pattern = re.compile(os.environ['MCC_ARG1'])
		        except re.error as error:
		            raise Refused(f'--delete-matching is not a valid Python regular expression: {error}')
		        lines = io.StringIO(raw, newline='').readlines()
		        kept = [line for line in lines if not pattern.search(as_read(line))]
		        out, want = ''.join(kept), ''.join(map(as_read, kept))
		    else:
		        old, new = as_read(os.environ['MCC_ARG1']), os.environ['MCC_ARG2']
		        out, want = raw, as_read(raw)
		        start = want.find(old)
		        if start != -1:
		            begin, end = raw_offset(raw, start), raw_offset(raw, start + len(old))
		            newline = (ENDS.findall(raw[begin:end]) or ENDS.findall(raw) or ['\n'])[0]
		            out = raw[:begin] + as_read(new).replace('\n', newline) + raw[end:]
		            want = want[:start] + as_read(new) + want[start + len(old):]
		    # A lone CR kept right before an LF reads as one line end (CRLF): the
		    # tests would see a line less than the mutation says (issue #40). There is
		    # no way to write the two next to each other, so it is refused. The CR may
		    # be NEW's: NEW takes the first line end in OLD, or the file's first when
		    # OLD has none. An OLD that takes in the LF after it, and no line end
		    # before that one, gives NEW an LF.
		    if as_read(out) != want:
		        raise Refused('it would leave a lone CR right before an LF, and the two line ends would read as one (CRLF)')
		    if out != raw:
		        with open(path, 'w', encoding='utf-8', newline='') as fh:
		            fh.write(out)
		except Exception as error:
		    why = str(error) if isinstance(error, Refused) else f'{type(error).__name__}: {error}'
		    print(f"{os.environ['MCC_PROG']}: could not apply the mutation: {why}", file=sys.stderr)
		    sys.exit(3)
	PY
}

command -v python3 >/dev/null 2>&1 || {
	i=0
	while [ "$i" -lt "$N_MUT" ]; do
		case "${MUT_KIND[i]}" in replace|delete-matching) die "python3 is required for --${MUT_KIND[i]}" ;; esac
		i=$((i + 1))
	done
}

tgit read-tree "$BASE" || die "could not read $BASE_REF into a temporary index"

DESC=""
i=0
while [ "$i" -lt "$N_MUT" ]; do
	kind="${MUT_KIND[i]}"
	norm_path "${MUT_PATH[i]}" "--$kind"
	p="$NORM"
	a="${MUT_A[i]}"
	b="${MUT_B[i]}"
	label="--$kind $p"
	before="$(entries "$p")"
	entry_of "$p"
	case "$kind" in
		put)
			[ -f "$a" ] || die "$label: no such file: $a"
			blob="$(hash_file "$a")" && [ -n "$blob" ] || die "$label: could not store $a"
			case "$ENTRY_MODE" in
				100644|100755) mode="$ENTRY_MODE" ;;
				*) if [ -x "$a" ]; then mode=100755; else mode=100644; fi ;;
			esac
			set_entry "$mode" "$blob" "$p"
			;;
		replace|delete-matching)
			case "$ENTRY_MODE" in
				100644|100755) ;;
				'') die "$label: the commit has no file $p" ;;
				*) die "$label: $p is not a regular file in the commit (mode $ENTRY_MODE)" ;;
			esac
			text="$WORK_DIR/text"
			git cat-file blob "$ENTRY_SHA" >"$text" || die "$label: could not read $p from the commit"
			cp -- "$text" "$WORK_DIR/text.before" || die "$label: could not copy $p"
			rewrite_text "$kind" "$a" "$b" "$text" "$p"
			case $? in
				0) ;;
				3) exit 2 ;;   # the Python above said why, in a line of this script's
				*) die "$label: could not apply the mutation" ;;
			esac
			cmp -s -- "$text" "$WORK_DIR/text.before" && die "$label: the mutation changed nothing in $p — it did not match, so the run would prove nothing"
			blob="$(hash_file "$text")" && [ -n "$blob" ] || die "$label: could not store the mutated $p"
			set_entry "$ENTRY_MODE" "$blob" "$p"
			;;
		remove)
			[ -n "$before" ] || die "$label: the commit has no file or directory $p"
			tgit ls-files -z -- "$p" | tgit update-index --force-remove -z --stdin || die "$label: could not remove $p"
			;;
		symlink)
			[ -n "$a" ] || die "$label: the link target is empty"
			blob="$(printf '%s' "$a" | git hash-object -w --no-filters --stdin)" && [ -n "$blob" ] || die "$label: could not store the link"
			set_entry 120000 "$blob" "$p"
			;;
		chmod)
			case "$a" in
				644|100644) mode=100644 ;;
				755|100755) mode=100755 ;;
				*) die "$label: the mode is 644 or 755, not $a" ;;
			esac
			case "$ENTRY_MODE" in
				100644|100755) ;;
				'') die "$label: the commit has no file $p" ;;
				*) die "$label: $p is not a regular file in the commit (mode $ENTRY_MODE)" ;;
			esac
			# Not `update-index --chmod`: it reads the file in the working tree
			# again first (an entry from read-tree has no stat data), and the
			# commit got the working tree's content — uncommitted changes, or
			# HEAD's over an older --base — or refused a path only --put had made.
			set_entry "$mode" "$ENTRY_SHA" "$p"
			;;
	esac
	# The mutation that matched nothing, put the same bytes, or set the mode
	# already set leaves the entry as it was: the run would prove nothing.
	[ "$(entries "$p")" != "$before" ] || die "$label: the mutation changed nothing in the commit, so the run would prove nothing"
	DESC="${DESC:+$DESC; }$label"
	i=$((i + 1))
done

TREE="$(tgit write-tree)" && [ -n "$TREE" ] || die "could not write the mutated tree"
[ "$TREE" != "$BASE_TREE" ] || die "the mutations together changed nothing: the mutated commit would have the tree of $BASE_REF, so the run would prove nothing"

# The commit needs an author: the caller's when git knows one, else a fixed
# name (git would refuse, and the check would get an empty sha). Never signed:
# commit-tree does not read commit.gpgSign (git 2.54), and --no-gpg-sign keeps
# it so should that change, rather than ask for a key.
commit_tree() {
	if git var GIT_AUTHOR_IDENT >/dev/null 2>&1 && git var GIT_COMMITTER_IDENT >/dev/null 2>&1; then
		git commit-tree --no-gpg-sign -p "$BASE" -m "mutate-commit-check: $DESC" "$TREE"
	else
		GIT_AUTHOR_NAME=mutate-commit-check GIT_AUTHOR_EMAIL=mutate-commit-check@localhost \
			GIT_COMMITTER_NAME=mutate-commit-check GIT_COMMITTER_EMAIL=mutate-commit-check@localhost \
			git commit-tree --no-gpg-sign -p "$BASE" -m "mutate-commit-check: $DESC" "$TREE"
	fi
}
SHA="$(commit_tree)" && [ -n "$SHA" ] || die "could not write the mutated commit"

# HEAD, the refs, the index, git status and the files it lists as before the
# run. Nothing here changed them; if they differ, the test command did, or
# something else running at the same time. That includes this script's own
# output sent into an untracked file of the work tree (> mut.log): it changes
# the content compared, and the file cannot be told apart (on macOS, neither
# /dev/stdout nor /dev/fd/1 is the same file as the one written to).
TREE_CHANGED=0
check_unchanged() {
	snapshot "$WORK_DIR/after.txt"
	cmp -s -- "$WORK_DIR/before.txt" "$WORK_DIR/after.txt" && return 0
	TREE_CHANGED=1
	printf 'WORK TREE CHANGED: HEAD, the refs, the index, git status or the content of a file it lists differ from before the run. This script writes only objects, so the test command, something running at the same time, or the output of this script sent into a file of the work tree (send it outside, or to an ignored path) changed them:\n'
	diff -- "$WORK_DIR/before.txt" "$WORK_DIR/after.txt" | head -40
}

if [ "$DRY_RUN" -eq 1 ]; then
	printf -- '--- mutated commit %s (parent %s; on no ref, not run) ---\n' "$SHA" "$BASE"
	git --no-pager diff --stat --summary "$BASE" "$SHA"
	printf 'See it with: git show %s\n' "$SHA"
	check_unchanged
	[ "$TREE_CHANGED" -eq 0 ] || exit 2
	exit 0
fi

RUN_CMD="${TEST_CMD//\{sha\}/$SHA}"
say "--- mutated commit $SHA (parent $BASE; on no ref, git gc removes it) ---"
[ "$QUIET" -eq 1 ] || git --no-pager diff --stat --summary "$BASE" "$SHA"
say "--- running: $RUN_CMD ---"

bash -c "$RUN_CMD" >"$OUT_FILE" 2>&1
STATUS=$?

# The output as --expect reads it: without its terminal escapes, and with each
# byte that is not UTF-8 replaced. A colour in the middle of the expected words
# (issue #76) or such a byte before them kept the line from matching. As in
# mutate-check.sh, which says why it is done so: keep the two in step. Without a
# python3 that runs (a shim may be there with no version behind it), which this
# script needs for some mutations only, the bytes stay.
ESC="$(printf '\033')"
PLAIN_FILE="$WORK_DIR/out-plain.txt"
plain_text() {
	LC_ALL=C sed "s|${ESC}\[[0-?]*[ -/]*[@-~]||g" "$1" >"$2" || return 1
	python3 -c '' </dev/null >/dev/null 2>&1 || return 0
	python3 -c '
import sys
with open(sys.argv[1], "rb") as fh:
    text = fh.read().decode("utf-8", "replace")
with open(sys.argv[1], "wb") as fh:
    fh.write(text.encode("utf-8"))' "$2" </dev/null
}

show_tail() {
	printf -- '--- the last lines of its output ---\n'
	tail -n 20 "$OUT_FILE"
}

VERDICT=0
if [ -n "$EXPECT_EXIT" ] && [ "$STATUS" -eq "$EXPECT_EXIT" ]; then
	:
elif [ "$STATUS" -eq 126 ] || [ "$STATUS" -eq 127 ]; then
	printf 'NOTHING CONCLUDED: the test command could not run (exit %s).\n' "$STATUS"
	show_tail
	VERDICT=2
elif [ "$STATUS" -ge 128 ]; then
	printf 'NOTHING CONCLUDED: the test command was killed (exit %s).\n' "$STATUS"
	show_tail
	VERDICT=2
elif [ "$STATUS" -eq 0 ]; then
	printf 'NOT CAUGHT: the check passed on the mutated commit — nothing covers it.\n'
	[ "$QUIET" -eq 1 ] || show_tail
	VERDICT=1
elif [ -n "$EXPECT_EXIT" ]; then
	printf 'NOT CAUGHT: the check exited %s, not %s — it failed for another reason.\n' "$STATUS" "$EXPECT_EXIT"
	show_tail
	VERDICT=1
fi

# Collected once, not with grep -q in a pipe (pipefail would read its early
# exit as a failure), and with -e: a pattern may start with "-". -a: output
# with a NUL byte is "binary" to grep, which then prints "Binary file …
# matches" instead of the line (GNU grep 3.5 and later to stderr, leaving
# nothing to match). The NUL bytes are then dropped: a $( ) that meets one
# warns "ignored null byte in input" (bash 4.4 and later).
MATCHED=""
if [ "$VERDICT" -eq 0 ] && [ -n "$EXPECT" ]; then
	if plain_text "$OUT_FILE" "$PLAIN_FILE"; then
		MATCHED="$(grep -a -E -e "$EXPECT" "$PLAIN_FILE" | tr -d '\0' || true)"
	else
		printf 'NOTHING CONCLUDED: the check failed (exit %s), but its output could not be read: its terminal escapes and the bytes that are not UTF-8 could not be taken out.\n' "$STATUS"
		show_tail
		VERDICT=2
	fi
fi

if [ "$VERDICT" -eq 0 ]; then
	if [ -n "$EXPECT" ] && [ -z "$MATCHED" ]; then
		printf 'NOT CAUGHT BY THE EXPECTED LINE: the check failed (exit %s), but printed no line matching %s.\n' "$STATUS" "$EXPECT"
		show_tail
		VERDICT=1
	elif [ -n "$EXPECT" ]; then
		printf 'CAUGHT: the check exited %s and printed a line matching %s.\n' "$STATUS" "$EXPECT"
		if [ "$QUIET" -eq 0 ]; then
			printf -- '--- matching lines ---\n'
			printf '%s\n' "$MATCHED" | head -20
		fi
	else
		printf 'CAUGHT: the check failed on the mutated commit (exit %s).\n' "$STATUS"
	fi
fi

check_unchanged
[ "$TREE_CHANGED" -eq 0 ] || exit 2
exit "$VERDICT"
