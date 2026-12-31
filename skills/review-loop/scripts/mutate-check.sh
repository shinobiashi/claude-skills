#!/usr/bin/env bash
# mutate-check.sh — prove that a test actually pins a guard.
#
# Breaks one guard on purpose, runs the tests that claim to cover it, and
# restores the file no matter how the run ends. Answers one question: did the
# test notice?
#
# Why a script: the manual sequence (back up, edit, run, restore, confirm the
# tree is clean) is short but has two failure modes that are easy to hit and
# expensive to miss — leaving a mutated file behind in a shared working tree,
# and mutating something that turns out to be a no-op, which makes the tests
# pass for the wrong reason and reads as "the guard is covered".
#
# Usage:
#   mutate-check.sh --file <path> --test-cmd <cmd> <mutation> [options]
#
# Mutation (exactly one):
#   --delete-matching <ERE>        delete every line matching the regex
#   --replace <OLD> <NEW>          literal replacement of the first occurrence
#   --replace-file <OLD> <NEW>     same, with both sides read from files
#                                  (for multi-line bodies)
#   --apply <script>               run an executable that mutates the file;
#                                  it receives the path as $1
#   The file keeps its own line ends (CRLF stays CRLF); the regex and OLD see
#   them as "\n". The file and the --replace-file sides are read as UTF-8.
#
# Options:
#   --expect <REGEX>   additionally require a failure header naming this test
#                      (PHPUnit "1) Name", Vitest "× name" / "FAIL  file > name",
#                      Jest "✕ name" / "● Suite › name", Playwright
#                      "1) [project] › file:3:5 › name"; override with
#                      --failure-line)
#   --failure-line <ERE>  what a failure header looks like
#                         (default: any of the above, see FAILURE_LINE)
#                      Both are checked before anything runs: one that grep -E
#                      cannot compile is a setup error. Both are matched against
#                      the output read as UTF-8, with its terminal escapes
#                      (colour, cursor moves) taken out and each byte that is
#                      not UTF-8 replaced (U+FFFD)
#   --only             with --expect: every failing test must match it, or the
#                      verdict is NOT CAUGHT CLEANLY (the mutation broke more
#                      than the guard). Without it, other failures only warn
#   --allow-errors     accept a run whose output shows the code itself broke
#                      (see BROKEN_LINE); by default that is NOT CAUGHT
#   --allow-dirty      accept a file with uncommitted changes — e.g. a fix that
#                      is waiting at a confirmation gate and may not be committed
#                      yet — or one git does not track (refused without it).
#                      The restore is then verified byte-for-byte against the
#                      copy taken before the mutation (not against git), and the
#                      uncommitted changes are kept. A hard kill (SIGKILL) skips
#                      the restore, and git can no longer bring the file back,
#                      so the path of that copy is printed to stderr first (for
#                      a clean file too, unless --quiet: git has it there)
#   --dry-run          show the mutation diff, restore, and stop
#   --quiet            only print the verdict (and, with --allow-dirty, the
#                      copy: there it is the only way back)
#
# --test-cmd may also come from $MUTATE_CHECK_TEST_CMD. Filter it down to the
# tests under examination — the verdict keys on its exit status.
#
# A mutation that breaks the code rather than the guard (a parse error, a
# class or function that no longer exists — e.g. a replacement naming a class
# the file does not import) fails every test, the named one included, and
# would read as CAUGHT while proving nothing. Such a run is reported as
# BROKEN, and failures of tests other than --expect are reported.
#
# Exit codes:
#   0  the mutation was caught (the guard is genuinely covered)
#   1  the mutation was NOT caught (tests passed, the wrong test failed, the
#      mutation broke the code, or --only saw other tests fail)
#   2  RESTORE FAILED, setup error, or the output of tests that failed could
#      not be read (after the restore) — nothing was concluded. RESTORE FAILED
#      wins over a verdict printed before it: something changed the file (its
#      bytes; without --allow-dirty its mode and the index too) after the
#      tests had ended. After
#      RESTORE FAILED the copy taken before the run is kept and its path
#      printed; when the bytes are back and only git still reports a change
#      (a mode change, a staged file), the line says so and no copy is kept
#      (it held the same bytes); when the copy itself was removed during the
#      run, the line says so, and whether the file matches git again. Stopped
#      by INT, TERM or HUP, it says so on a line of its own, restores the file
#      and exits 2 (one that comes once the verdict is being printed is
#      ignored: the verdict stands). After a setup error the file is as before

set -uo pipefail

PROG="$(basename "$0")"

# Every git command here names the file after "--", and reads it literally:
# without this, a name such as "[ab].php" would be a pathspec glob and would
# match a tracked "a.php" too (issue #37). A function, not an export: the test
# command and an --apply script run with the caller's environment, and a test
# may use git's globs.
git() { GIT_LITERAL_PATHSPECS=1 command git "$@"; }

die() {
	printf '%s: %s\n' "$PROG" "$1" >&2
	exit 2
}

FILE=""
TEST_CMD="${MUTATE_CHECK_TEST_CMD:-}"
EXPECT=""
# Failure headers that name the test: PHPUnit "1) Class::test", Vitest
# "  × name 12ms" and " FAIL  file > suite > name", Jest "  ✕ name (5 ms)"
# and "  ● Suite › name", Playwright "  1) [chromium] › a.spec.ts:3:5 › name"
# (the first form). They are matched with the output's terminal escapes taken
# out (see PLAIN_FILE below). Written as an alternation, not a bracket
# expression, so the multi-byte marks match in any locale. A "FAIL" line only
# counts when it names a test (" > "): Jest's per-file summary "FAIL <path>"
# names none, and counting it made --only report the file itself as "another
# failing test" (NOT CAUGHT CLEANLY) when only the named test had failed.
FAILURE_LINE='^[[:space:]]*([0-9]+\)|×|✕|●|FAIL[[:space:]].*[[:space:]]>[[:space:]])'
# The code did not load or compile: PHP parse errors and missing
# classes / functions, JS syntax and reference errors. A null dereference or a
# type error is left out on purpose: breaking a guard legitimately causes them.
BROKEN_LINE='(Parse error|ParseError|syntax error, unexpected|(Class|Interface|Trait|Enum) "[^"]+" not found|Call to undefined (function|method)|Cannot redeclare|SyntaxError|ReferenceError)'
ONLY=0
ALLOW_ERRORS=0
ALLOW_DIRTY=0
DRY_RUN=0
QUIET=0
MUTATION=""
ARG1=""
ARG2=""

set_mutation() {
	[ -z "$MUTATION" ] || die "choose one mutation, got --$MUTATION and --$1"
	MUTATION="$1"
}

while [ $# -gt 0 ]; do
	case "$1" in
		--file) FILE="${2:-}"; shift 2 ;;
		--test-cmd) TEST_CMD="${2:-}"; shift 2 ;;
		--expect) EXPECT="${2:-}"; shift 2 ;;
		--failure-line) FAILURE_LINE="${2:-}"; shift 2 ;;
		--only) ONLY=1; shift ;;
		--allow-errors) ALLOW_ERRORS=1; shift ;;
		--allow-dirty) ALLOW_DIRTY=1; shift ;;
		--dry-run|-n) DRY_RUN=1; shift ;;
		--quiet|-q) QUIET=1; shift ;;
		--delete-matching) set_mutation delete-matching; ARG1="${2:-}"; shift 2 ;;
		--replace) set_mutation replace; ARG1="${2:-}"; ARG2="${3:-}"; shift 3 ;;
		--replace-file) set_mutation replace-file; ARG1="${2:-}"; ARG2="${3:-}"; shift 3 ;;
		--apply) set_mutation apply; ARG1="${2:-}"; shift 2 ;;
		-h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
		*) die "unknown argument: $1" ;;
	esac
done

[ -n "$FILE" ] || die "--file is required"
[ -f "$FILE" ] || die "no such file: $FILE"
[ -n "$MUTATION" ] || die "a mutation is required (--delete-matching / --replace / --replace-file / --apply)"
[ "$ONLY" -eq 0 ] || [ -n "$EXPECT" ] || die "--only needs --expect (the tests that are allowed to fail)"
if [ "$DRY_RUN" -eq 0 ]; then
	[ -n "$TEST_CMD" ] || die "--test-cmd is required (or set MUTATE_CHECK_TEST_CMD)"
fi

# A pattern grep cannot compile made every check of the output fail with exit 2,
# read as "no match": the tests ran to the end and the verdict was NOT CAUGHT BY
# THE NAMED TEST, and a bad --failure-line collected no failure at all, so --only
# and the WARNING went blind too (issue #27). Checked here, before anything is
# copied or run, with the same grep and the same -e as the checks below. With one
# empty line to read: BusyBox grep compiles the pattern only once it has a line,
# and took every pattern when it had none (issue #98).
check_ere() {
	local err
	err="$(grep -E -e "$2" 2>&1 >/dev/null <<<'')"
	[ $? -ne 2 ] || die "$1 is not a valid extended regular expression: $2 (${err%%$'\n'*})"
}
[ -z "$EXPECT" ] || check_ere --expect "$EXPECT"
check_ere --failure-line "$FAILURE_LINE"

command -v python3 >/dev/null 2>&1 || die "python3 is required"
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not inside a git work tree"

# By default the file has to start clean, so the restore can be checked against
# git as well as against the copy below (and a hard kill leaves `git checkout`
# as a way back). --allow-dirty drops that for a fix that may not be committed
# yet; the copy is then the only reference.
if [ "$ALLOW_DIRTY" -eq 0 ]; then
	for staged in "" --cached; do
		err="$(git diff --quiet ${staged:+"$staged"} -- "$FILE" 2>&1)"
		code=$?
		err="${err##*$'\n'}"
		case $code in
			0) ;;
			1) die "$FILE has uncommitted changes; commit or stash them first so the restore can be verified (or pass --allow-dirty)" ;;
			# Not an answer: a path outside this work tree (exit 128), a git
			# that failed. It read as "has uncommitted changes" (issue #40).
			*) die "git cannot check $FILE here (${err:-git diff exited $code}): run this in the work tree that has the file, or pass --allow-dirty (the restore is then checked against the copy taken before the run)" ;;
		esac
	done
	# A file git does not track passed the check above (git diff does not see
	# it), but git has no version of it: the restore was checked against the
	# copy alone, and "working tree clean" was said of it (issue #37). That is
	# --allow-dirty's case.
	if ! git ls-files --error-unmatch -- "$FILE" >/dev/null 2>&1; then
		die "$FILE is not tracked by git, so git can neither verify the restore nor bring it back; pass --allow-dirty (the restore is then checked against the copy taken before the run)"
	fi
fi

say() { [ "$QUIET" -eq 1 ] || printf '%s\n' "$1"; }

WORK_DIR="$(mktemp -d)"
# The file goes after "--" in every command that takes it: a --file that
# starts with "-" ("-guard.php") was read as an option. basename and cp failed,
# the run went on without a copy, mutated the file and could not put it back
# (issue #26). GNU cmp and diff read it so too, wherever it stands.
# The copy keeps the file's name (it is printed as the way back) in a directory
# of its own: next to the runner's output, a file named out.txt shared its path,
# the output replaced the copy, and the restore wrote the output over the file.
BACKUP="$WORK_DIR/pre-run/$(basename -- "$FILE")"
OUT_FILE="$WORK_DIR/out.txt"
# No copy, no run: the restore below copies it back. This stays ahead of the
# traps, so a partial copy is never written over the file.
if ! mkdir -- "$WORK_DIR/pre-run" || ! cp -- "$FILE" "$BACKUP" || ! cmp -s -- "$FILE" "$BACKUP"; then
	rm -rf "$WORK_DIR"
	die "could not copy $FILE before mutating it; nothing was changed"
fi
# Where the copy is, for a run killed hard: the restore and the cleanup are
# skipped, and the copy is left. For a clean file too: there git can bring the
# file back, but only this line names the directory left behind (issue #35).
# With --allow-dirty (uncommitted changes, or a file git does not track) the
# copy is the only way back, and "git has it too" would invite deleting it.
# Neither form names a git command: `git checkout` would bring back a mutation
# the test staged. mutate-batch.py matches both forms as written, to name the
# copy a hard kill leaves, and so the "still differs" RESTORE FAILED line in
# cleanup below, to name the copy a failed restore keeps, and the "bytes of"
# one, to add it to a STOPPED entry: keep them in step.
if [ "$ALLOW_DIRTY" -eq 1 ]; then
	printf '%s: the pre-run copy of %s is %s (the only way back if this run is killed hard)\n' "$PROG" "$FILE" "$BACKUP" >&2
elif [ "$QUIET" -eq 0 ]; then
	printf '%s: the pre-run copy of %s is %s (a way back if this run is killed hard; the file was clean, so git has it too)\n' "$PROG" "$FILE" "$BACKUP" >&2
fi

RESTORED=0
# Restoring and cleaning up are deliberately separate: the runner's output
# lives in the same directory, and the verdict is read from it *after* the
# file has been put back.
# RESTORED is set after the cp, not before it: a Ctrl-C reaches the cp too, and
# one that died of it left the file mutated, as the signal trap found the
# restore already "done" (issue #98). Now the trap copies again, with signals
# ignored. A cp that failed or died alone (the script got no signal) is tried
# once more here. Once the file is back it is never copied over again.
restore() {
	[ "$RESTORED" -eq 0 ] || return 0
	if [ -e "$BACKUP" ]; then
		cp -- "$BACKUP" "$FILE" || cp -- "$BACKUP" "$FILE"
	fi
	RESTORED=1
}
# The copy goes only once the file is back. Deleting it unconditionally threw
# away the way back the failure message pointed to: with --allow-dirty git
# could not bring the file back either, and the uncommitted changes were lost
# (issue #29). The message comes from here alone, as one line naming the copy.
# mutate-batch.py prints it when the file is left changed, after trying to
# write the file back itself, and stops.
# When the bytes are back and only `git diff --quiet` fails (a test changed the
# mode, or staged the mutated file), the copy holds nothing the file does not:
# it goes too, and the line says the bytes are back. It used to say "copy it
# back by hand" and leave the directory behind (issue #33). mutate-batch.py
# reads that line as the entry's ERROR reason and goes on. It names no git
# command: `git checkout` would bring a staged mutation back.
# When the copy itself is gone (the test removed it), there is nothing to copy
# back and no directory worth keeping: the line said the copy was "kept at" a
# path that no longer existed (issue #37). Only git can still tell whether the
# file is as before, and only for a clean file.
# Once only: after the signal trap runs this and exits, the EXIT trap calls
# it again. Signals are ignored from here on, and by the cp it starts: a second
# Ctrl-C during the restore ran the trap again, which returned at once and
# exited before the first call had said where the copy is.
# A file that is not as before ends the run with exit 2, a verdict printed or
# not: from the EXIT trap, the exit status stayed that of the verdict, and a
# file changed after it (a process the tests left running) went out as RESTORE
# FAILED with exit 0 (issue #98).
CLEANED=0
cleanup() {
	trap '' INT TERM HUP
	[ "$CLEANED" -eq 0 ] || return 0
	CLEANED=1
	restore
	if is_restored; then
		rm -rf "$WORK_DIR"
		return 0
	fi
	if [ ! -e "$BACKUP" ]; then
		rm -rf "$WORK_DIR"
		if [ "$ALLOW_DIRTY" -eq 0 ] && git diff --quiet -- "$FILE" && git diff --cached --quiet -- "$FILE"; then
			printf '%s: RESTORE FAILED — the pre-run copy of %s was removed during the run, so it was not copied back; the file matches git again, as it did before the run.\n' "$PROG" "$FILE" >&2
		else
			printf '%s: RESTORE FAILED — the pre-run copy of %s was removed during the run, so the file could not be put back or checked: it may still hold the mutation, and no copy of its state before the run is left (see git status -- %s).\n' "$PROG" "$FILE" "$FILE" >&2
		fi
	elif cmp -s -- "$BACKUP" "$FILE"; then
		rm -rf "$WORK_DIR"
		printf '%s: RESTORE FAILED — the bytes of %s are back, but git diff still reports it changed (its mode? the index?): see git status -- %s. The pre-run copy held the same bytes and was removed.\n' "$PROG" "$FILE" "$FILE" >&2
	else
		printf '%s: RESTORE FAILED — %s still differs from its state before the run; the copy taken before it is kept at %s: copy it back by hand.\n' "$PROG" "$FILE" "$BACKUP" >&2
	fi
	exit 2
}
# Byte-for-byte against the pre-run copy — valid with or without uncommitted
# changes. A clean file must also still match git, in the index too: a test
# that ran `git rm --cached` left the work tree matching the index (the file
# untracked), and the staged removal went unreported.
is_restored() {
	cmp -s -- "$BACKUP" "$FILE" || return 1
	[ "$ALLOW_DIRTY" -eq 1 ] || { git diff --quiet -- "$FILE" && git diff --cached --quiet -- "$FILE"; }
}
# The mutation alone: against the pre-run copy when the file was dirty (git
# would mix in the uncommitted changes), against git otherwise (unchanged output).
# The changed lines are counted in the unified form, after its two header lines:
# BusyBox diff writes no other, and the count of "<" and ">" lines was 0.
show_diff() {
	if [ "$ALLOW_DIRTY" -eq 1 ]; then
		if [ "${1:-}" = "--stat" ]; then
			printf ' %s | %s lines changed\n' "$FILE" "$(diff -u -- "$BACKUP" "$FILE" | tail -n +3 | grep -c '^[-+]')"
		else
			diff -u --label "a/$FILE" --label "b/$FILE" -- "$BACKUP" "$FILE"
		fi
	else
		git --no-pager diff ${1:+"$1"} -- "$FILE"
	fi
}
# Stopped by a signal: said on a line of its own, before the restore, so that a
# RESTORE FAILED line still comes last (mutate-batch.py takes the last line of
# this script's as the reason). Unsaid, a run stopped with the file put back
# printed nothing after "--- running: ... ---", and that line became the reason
# (issue #37). HUP too: a closed terminal sends it to the whole process group.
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

# The file is read and written with its own line ends. Read in text mode, a
# CRLF file had LF in every line while the tests ran, and a --delete-matching
# that matched no line still rewrote it, so the no-op check below did not see
# that nothing had matched (issue #12). What matches is decided as before, on
# the text with its line ends read as "\n" (and so mutate-batch.py counts OLD),
# and mapped back onto the file's own text; NEW takes the line end of the text
# it replaces (else the file's first). A Python failure (a file that is not
# UTF-8, a regex Python cannot compile) is one line of this script's and exit 3,
# not a traceback.
apply_mutation() {
	case "$MUTATION" in
		replace-file)
			[ -f "$ARG1" ] || die "--replace-file: no such file: $ARG1"
			[ -f "$ARG2" ] || die "--replace-file: no such file: $ARG2"
			;;
		apply)
			[ -x "$ARG1" ] || die "--apply: not executable: $ARG1"
			"$ARG1" "$FILE" || die "--apply: mutation script failed"
			return 0
			;;
	esac
	MC_PROG="$PROG" MC_MUTATION="$MUTATION" MC_ARG1="$ARG1" MC_ARG2="$ARG2" python3 - "$FILE" <<-'PY'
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


		def read(name):
		    """The text of a file as it is, line ends included."""
		    with open(name, 'rb') as fh:
		        data = fh.read()
		    try:
		        return data.decode('utf-8')
		    except UnicodeDecodeError as error:
		        raise Refused(f'{name} is not UTF-8 text (byte {data[error.start]:#04x} at offset {error.start})')


		path, mutation = sys.argv[1], os.environ['MC_MUTATION']
		try:
		    raw = read(path)
		    if mutation == 'delete-matching':
		        try:
		            pattern = re.compile(os.environ['MC_ARG1'])
		        except re.error as error:
		            raise Refused(f'--delete-matching is not a valid Python regular expression: {error}')
		        lines = io.StringIO(raw, newline='').readlines()
		        kept = [line for line in lines if not pattern.search(as_read(line))]
		        out, want = ''.join(kept), ''.join(map(as_read, kept))
		    else:
		        if mutation == 'replace':
		            old, new = as_read(os.environ['MC_ARG1']), os.environ['MC_ARG2']
		        else:
		            old, new = as_read(read(os.environ['MC_ARG1'])), read(os.environ['MC_ARG2'])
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
		    print(f"{os.environ['MC_PROG']}: could not apply the mutation: {why}", file=sys.stderr)
		    sys.exit(3)
	PY
}

apply_mutation
case $? in
	0) ;;
	3) exit 2 ;;   # the Python above said why, in a line of this script's
	*) die "could not apply the mutation" ;;
esac

# A mutation that changed nothing would let the tests pass for the wrong
# reason and read as "the guard is covered". This is the trap worth catching.
if cmp -s -- "$BACKUP" "$FILE"; then
	die "the mutation changed nothing in $FILE — it did not match, so the run would prove nothing"
fi

if [ "$DRY_RUN" -eq 1 ]; then
	say "--- mutation (not run, will be restored) ---"
	show_diff
	restore
	trap '' INT TERM HUP    # concluded, as at the verdict below
	is_restored || exit 2   # cleanup reports it (and keeps the copy unless the bytes are back)
	say "restored."
	exit 0
fi

say "--- mutation applied to $FILE ---"
[ "$QUIET" -eq 1 ] || show_diff --stat
say "--- running: $TEST_CMD ---"

bash -c "$TEST_CMD" >"$OUT_FILE" 2>&1
TEST_STATUS=$?

restore
is_restored || exit 2   # cleanup reports it (and keeps the copy unless the bytes are back)
if [ "$ALLOW_DIRTY" -eq 1 ]; then
	say "--- restored, $FILE is byte-identical to its state before the run (uncommitted changes kept) ---"
else
	say "--- restored, working tree clean for $FILE ---"
fi

# The output is read with its terminal escapes taken out (CSI: ESC "[",
# parameter, intermediate and final bytes — colour, cursor moves). A header
# that started with one was not at the start of its line for FAILURE_LINE:
# Playwright's line reporter writes "ESC[1A ESC[2K" (one line up, erase it)
# before each failure even when its output is not a terminal, and a coloured
# run (FORCE_COLOR) starts each header with a colour. The named test failed,
# the verdict was NOT CAUGHT BY THE NAMED TEST and no failing test was listed
# (issue #66). The lines listed and quoted below are the ones without escapes.
# LC_ALL=C: in a UTF-8 locale BSD sed refuses the byte ranges (en_US.UTF-8:
# "invalid character range"), or takes them and stops at a byte that is not
# UTF-8 (C.UTF-8: "illegal byte sequence"). It keeps NUL bytes, which grep -a
# reads below.
# Then each byte that is not UTF-8 becomes U+FFFD. In a UTF-8 locale BSD and
# BusyBox grep do not find a match that comes after such a byte on its line, and
# BSD tr stops at it: a run that broke the code was CAUGHT instead of BROKEN, a
# named failure went unmatched, and the list ended in the middle of a line
# (issue #76). Not LC_ALL=C on the greps: --expect is the caller's, and there "."
# and [[:alpha:]] no longer match a character such as "é".
# plain_text IN OUT (mutate-commit-check.sh has it too: keep the two in step).
ESC="$(printf '\033')"
PLAIN_FILE="$WORK_DIR/out-plain.txt"
plain_text() {
	LC_ALL=C sed "s|${ESC}\[[0-?]*[ -/]*[@-~]||g" "$1" >"$2" || return 1
	python3 -c '
import sys
with open(sys.argv[1], "rb") as fh:
    text = fh.read().decode("utf-8", "replace")
with open(sys.argv[1], "wb") as fh:
    fh.write(text.encode("utf-8"))' "$2" </dev/null
}
# A failure here is said, not read as "no failure header" — unless the tests
# passed: that verdict does not need the output (issue #76), only the list of
# failure headers does (a test command that hides its status, "... | tail").
if ! plain_text "$OUT_FILE" "$PLAIN_FILE"; then
	[ "$TEST_STATUS" -eq 0 ] || die "could not read the test output: its terminal escapes and the bytes that are not UTF-8 could not be taken out (the file is restored; nothing was concluded)"
	: >"$PLAIN_FILE"
fi

# Collected once, without a pipe: `grep -q` closes the pipe on its first
# match, which SIGPIPEs the upstream grep, and `pipefail` would then report
# the whole pipeline as failed — turning a match into a miss.
# Every pattern goes in with -e: --expect and --failure-line come from the
# caller, and one that starts with "-" (a test named "--only: ...", Go's
# "--- FAIL:") was read as an option. grep then failed, and the failure read
# as "no match": the named test went unmatched and the others went unseen.
# -a: output with a NUL byte is "binary" to grep, which then prints "Binary
# file … matches" instead of the lines (GNU grep 3.5 and later to stderr,
# leaving nothing): a named failure read as NOT CAUGHT BY THE NAMED TEST, and
# a broken run was not BROKEN. The NUL bytes are then dropped: a $( ) that
# meets one warns "ignored null byte in input" (bash 4.4 and later).
FAILING="$(grep -a -E -e "$FAILURE_LINE" "$PLAIN_FILE" | tr -d '\0' || true)"
BROKEN="$(grep -a -E -e "$BROKEN_LINE" "$PLAIN_FILE" | tr -d '\0' | head -3 || true)"
OTHERS=""
if [ -n "$EXPECT" ] && [ -n "$FAILING" ]; then
	OTHERS="$(grep -Ev -e "$EXPECT" <<<"$FAILING" || true)"
fi

# From here on the run is concluded: a signal between the verdict and the exit
# printed "stopped by SIG...; nothing was concluded" after it, and exit 2 took
# the verdict back (issue #40). The file is restored and only lines are left to
# print, so there is nothing to stop.
trap '' INT TERM HUP
VERDICT=0
if [ "$TEST_STATUS" -eq 0 ]; then
	printf 'NOT CAUGHT: the tests passed with the guard broken — nothing covers it.\n'
	VERDICT=1
elif [ -n "$BROKEN" ] && [ "$ALLOW_ERRORS" -eq 0 ]; then
	printf 'BROKEN: the mutation broke the code, not the guard — the failures prove nothing.\n'
	printf 'Rewrite the mutation so the file still loads (or pass --allow-errors if this is intended):\n'
	printf '%s\n' "$BROKEN"
	VERDICT=1
elif [ "$ONLY" -eq 1 ] && [ -n "$OTHERS" ]; then
	printf 'NOT CAUGHT CLEANLY: tests other than %s failed too — the mutation breaks more than the guard.\n' "$EXPECT"
	VERDICT=1
elif [ -n "$EXPECT" ]; then
	if [ -n "$FAILING" ] && grep -Eq -e "$EXPECT" <<<"$FAILING"; then
		printf 'CAUGHT: a failing test matches %s.\n' "$EXPECT"
	else
		printf 'NOT CAUGHT BY THE NAMED TEST: the run failed, but no failure header matched %s.\n' "$EXPECT"
		printf 'Something else broke, or the test that should pin this is a different one.\n'
		VERDICT=1
	fi
else
	printf 'CAUGHT: the tests failed with the guard broken.\n'
fi

if [ "$VERDICT" -eq 0 ] && [ -n "$OTHERS" ]; then
	printf 'WARNING: %s other failing test(s) besides %s — check they fail for the same reason (--only makes this a failure).\n' "$(grep -c . <<<"$OTHERS")" "$EXPECT"
fi

if { [ "$QUIET" -eq 0 ] || [ "$VERDICT" -ne 0 ]; } && [ -n "$FAILING" ]; then
	printf -- '--- failing tests ---\n'
	printf '%s\n' "$FAILING" | head -20
fi

exit "$VERDICT"
