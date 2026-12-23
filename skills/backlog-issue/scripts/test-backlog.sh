#!/usr/bin/env bash
# Scenario tests for backlog.py on throwaway backlogs (no network).
# Usage: bash test-backlog.sh [path/to/backlog.py]
# PYTHON=/usr/bin/python3 runs the script with another python3.
# The cells hold literal backticks, not command substitutions.
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/backlog.py}"
PYTHON="${PYTHON:-python3}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
cd "$W" || exit 2
PASS=0
FAIL=0
F="$W/backlog.md"

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
# expect NAME CMD...: CMD must succeed.
expect() {
	local name="$1"
	shift
	if "$@"; then ok "$name"; else
		bad "$name"
		printf '%s\n' "exit $RC" "$OUT" "$ERR" | LC_ALL=C sed 's/^/         | /'
	fi
}
# run ARGS...: stdout in $OUT, stderr in $ERR, the exit status in $RC.
run() {
	"$PYTHON" -B "$SCRIPT" "$@" >"$W/out" 2>"$W/err"
	RC=$?
	OUT="$(cat "$W/out")"
	ERR="$(cat "$W/err")"
}
status() { [ "$RC" -eq "$1" ]; }
out_is() { [ "$OUT" = "$1" ]; }
out_has() { LC_ALL=C grep -qF -- "$1" <<<"$OUT"; }
err_has() { LC_ALL=C grep -qF -- "$1" <<<"$ERR"; }
# The column of line numbers in the output of list, on one line.
lines_are() { [ "$(cut -f1 <<<"$OUT" | tr '\n' ' ')" = "$1 " ]; }
same() { cmp -s "$F" "$W/want"; }
# refused TEXT: exit 2, the script's own message, and the file as it was.
refused() { status 2 && err_has "backlog.py: $1" && [ -z "$OUT" ] && same; }

# table [STATUS] [SEVERITY]: the backlog, with these two cells in the row of
# line 6 (R1-X1). Lines: 4 R1-L1, 5 R1-X10, 6 R1-X1, 7 a branch, 8 R1-L1 again,
# 9 partly filed, 10 done, 11 filed.
table() {
	cat <<TABLE
# レビューバックログ(今回対応しない指摘)
| 追記日 | ID | 重大度 | 場所 | 内容 | 起票状況 |
|---|---|---|---|---|---|
| 2026-01-01 | R1-L1 | Low | \`a.php:1\` | 一つ目 | 未起票 |
| 2026-01-01 | R1-X10 | Low | \`a.php:2\` | R1-X1 と同じ原因 | 未起票 |
| 2026-01-02 | R1-X1 | ${2-Low} | \`a.php:3\` | 対象の行 | ${1-未起票（PR #5 で保留）} |
| 2026-01-02 | fix/9-foo X1 | Medium | \`b.php\` | ブランチ名の付いた ID | 未起票 |
| 2026-01-03 | R1-L1 | Low | \`c.php\` | 二つ目 | 未起票 |
| 2026-01-03 | R1-L2 | Low | \`c.php\` | 途中 | 一部解消（JS は未起票） |
| 2026-01-03 | R1-L3 | Low | \`c.php\` | 済み | 解消済み（未起票のまま） |
| 2026-01-03 | R1-L4 | Low | \`c.php\` | 起票済み | #12 |
TABLE
}
# row LINE: a backlog of one row, given whole.
row() {
	printf '%s\n' '| 追記日 | ID | 重大度 | 場所 | 内容 | 起票状況 |' '|---|---|---|---|---|---|' "$1"
}

echo "mark"

table >"$F"
table '#56（2026-12-15 起票）' >"$W/want"
run mark R1-X1 '#56（2026-12-15 起票）' --file "$F"
expect "mark writes the status cell and leaves every other byte" same
expect "mark exits 0" status 0
expect "mark names the row" out_has "$F:6 R1-X1"
expect "mark prints the old and the new value" out_has '起票状況: 未起票（PR #5 で保留） -> #56（2026-12-15 起票）'

table >"$F"
table '#56' Medium >"$W/want"
run mark R1-X1 '#56' --severity Medium --file "$F"
expect "--severity writes that cell too" same
expect "--severity prints the change" out_has '重大度: Low -> Medium'

table >"$F"
table >"$W/want"
run mark R1-X1 '未起票（PR #5 で保留）' --file "$F"
expect "mark with the current value changes nothing" same
expect "mark with the current value says so" out_has '起票状況: 未起票（PR #5 で保留） (unchanged)'

echo "which row"

table >"$F"
cp "$F" "$W/want"
run mark X1 '#56' --file "$F"
expect "an ID that is only part of a cell is refused" refused 'no row has the ID "X1"'
expect "the refusal names the IDs that contain it" err_has 'fix/9-foo X1'
run mark R1 '#56' --file "$F"
expect "R1 lists R1-X10" err_has $'\tR1-X10\t'
run mark 'R1-X' '#56' --file "$F"
expect "a cut ID is refused" refused 'no row has the ID "R1-X"'
lacks_candidates() { [ -n "$ERR" ] && ! err_has 'IDs that contain it'; }
expect "a cut ID is not taken for part of R1-X1 or R1-X10" lacks_candidates
run mark R1-L1 '#56' --file "$F"
expect "an ID of two rows is refused" refused '2 rows have the ID "R1-L1"'
both() { err_has $'  4\t2026-01-01\tR1-L1\t' && err_has $'  8\t2026-01-03\tR1-L1\t'; }
expect "the refusal lists both rows with their lines" both
run mark R1-L1 '#56' --line 6 --file "$F"
expect "--line on a row with another ID is refused" refused 'line 6 is not a row with the ID "R1-L1"'
expect "--line on another ID lists the rows with the ID" both
run mark '' '#56' --file "$F"
expect "an empty ID is refused" refused 'the ID is empty'

LC_ALL=C sed '8s/| 未起票 |$/| #56 |/' "$F" >"$W/want"
run mark R1-L1 '#56' --line 8 --file "$F"
second() { same && ! cmp -s "$W/want" <(table); }
expect "--line picks one of the rows with the ID" second

echo "cells"

row '| d | R1-L1 | Low | x\|y | `a\|b` と c | 未起票 |' >"$F"
row '| d | R1-L1 | High | x\|y | `a\|b` と c | #56 |' >"$W/want"
run mark R1-L1 '#56' --severity High --file "$F"
expect "an escaped pipe does not end a cell" same

row '| d | R1-L1 | Low | x\\|y | c | 未起票 |' >"$F"
row '| d | R1-L1 | Low | x\\|y | c | #56 |' >"$W/want"
run mark R1-L1 '#56' --file "$F"
expect "a pipe after two backslashes does not end a cell either (as on GitHub)" same

row '| d | R1-L1 | Low | `x|y` p\|q | ``a|`|b`` と `c |d` と `e| f` | 未起票 |' >"$F"
row '| d | R1-L1 | Low | `x|y` p\|q | ``a|`|b`` と `c |d` と `e| f` | #56 |' >"$W/want"
run mark R1-L1 '#56' --file "$F"
expect "a pipe in a code span does not end a cell" same

row '| d | R1-L1 | Low | a ` b | c | 未起票 |' >"$F"
row '| d | R1-L1 | Low | a ` b | c | #56 |' >"$W/want"
run mark R1-L1 '#56' --file "$F"
expect "a lone backtick, and no pipe in a code span" same

row '| d | R1-L1 | Low | a \` b | `c|d` | 未起票 |' >"$F"
row '| d | R1-L1 | Low | a \` b | `c|d` | #56 |' >"$W/want"
run mark R1-L1 '#56' --file "$F"
expect "an escaped backtick opens no code span" same
row '| d | R1-L1 | Low | a \` b | \` `c|d` | 未起票 |' >"$F"
row '| d | R1-L1 | Low | a \` b | \` `c|d` | #56 |' >"$W/want"
run mark R1-L1 '#56' --file "$F"
expect "two escaped backticks do not make a code span" same
row '| d | R1-L1 | Low | a \` b | `c|d` | 未起票 |' >"$F"
run show R1-L1 --file "$F"
shows_cells() { out_has '場所: a \` b' && out_has '内容: `c|d`'; }
expect "the cells around an escaped backtick are told apart" shows_cells

row '| d | R1-L1 | Low | x\\`a|b` | `a```|b` | 未起票 |' >"$F"
row '| d | R1-L1 | Low | x\\`a|b` | `a```|b` | #56 |' >"$W/want"
run mark R1-L1 '#56' --file "$F"
expect "a code span after an escaped backslash, and one that holds a longer run of backticks" same

row '|d|R1-L1|Low|x|y||' >"$F"
row '|d|R1-L1|High|x|y| #56 |' >"$W/want"
run mark R1-L1 '#56' --severity High --file "$F"
expect "an empty cell and cells without spaces" same

row '| d | R1-L1 | Low | x | y | 未起票' >"$F"
row '| d | R1-L1 | Low | x | y | #56' >"$W/want"
run mark R1-L1 '#56' --file "$F"
expect "a row without the last pipe" same

for bad_row in '| d | R1-L1 | Low | a | b | c | 未起票 |' '| d | R1-L1 | Low | a | 未起票 |'; do
	row "$bad_row" >"$F"
	cp "$F" "$W/want"
	run mark R1-L1 '#56' --file "$F"
	expect "a row with $(LC_ALL=C tr -cd '|' <<<"$bad_row" | wc -c | tr -d ' ') pipes is refused" \
		refused 'the cells of the row cannot be told apart'
	run list --pending --file "$F"
	expect "list --pending names that row in a NOTE" err_has "look at them by hand: line 3"
done

row '| d | R1-L1 | Low | a ` b | c | 未起票 |' >"$F"
cp "$F" "$W/want"
run mark R1-L1 '#56 `x' --file "$F"
expect "a new value whose backtick would pair with one in the row is refused" \
	refused 'with the new value the cells of line 3 would be read differently'

# Each of these rows has 6 cells in one reading, the wrong one: mark would write
# over the end of the cell before the status, and exit 0.
wrong_cell() {
	row "$2" >"$F"
	cp "$F" "$W/want"
	run mark R1-L1 '#56' --file "$F"
	expect "$1 is refused" refused 'the cells of the row cannot be told apart'
}
wrong_cell "a row without its status, with a pipe in a code span" '| d | R1-L1 | Low | w | `a|b` c |'
wrong_cell "a row without its status, with a spaced pipe in a code span" '| d | R1-L1 | Low | w | `a|b` c `d | e` |'
wrong_cell "a lone backtick in two cells" '| d | R1-L1 | Low | a ` b | c ` d | 未起票 |'
wrong_cell "a lone backtick in two cells, and a pipe in a code span" '| d | R1-L1 | Low | w | a ` b | `x|y` z ` w |'
wrong_cell "a lone backtick before a pipe in a code span" '| d | R1-L1 | Low | w | a ` b `c|d` | 解消 `x` |'
wrong_cell "a separator without a space, after a lone backtick" '| d | R1-L1 | Low | w | a ` b| 解消 `c | d` |'
wrong_cell "a lone backtick next to a pipe in a code span" '| d | R1-L1 | Low | `x|y` | a ` b | 未起票 |'
wrong_cell "a spaced pipe in a code span" '| d | R1-L1 | Low | w | `c | d` | 未起票 |'
wrong_cell "a row without its status, with a pipe outside code" '| d | R1-L1 | Low | w | a|b c |'
wrong_cell "a pipe in a code span of a table without spaces" '|d|R1-L1|Low|w|`c|d`|未起票|'

row '|d|R1-L1|Low|x|y|未起票|' >"$F"
cp "$F" "$W/want"
run mark R1-L1 $'#56 \\' --file "$F"
expect "a new value whose backslash would escape the pipe is refused" \
	refused 'with the new value the cells of line 3 would be read differently'

{
	row '| d | R1-L1 | Low | x | y | 未起票 |'
	echo '| d | R1-L1 | Low | a | b | c | 未起票 |'
} >"$F"
cp "$F" "$W/want"
run mark R1-L1 '#56' --file "$F"
expect "a row that cannot be read still counts as a row with the ID" refused '2 rows have the ID "R1-L1"'

echo "values"

table >"$F"
cp "$F" "$W/want"
run mark R1-X1 'a|b' --file "$F"
expect "a pipe in the new status is refused" refused 'the new 起票状況 has a "|"'
run mark R1-X1 $'#56\n| x |' --file "$F"
expect "a line break in the new status is refused" refused 'the new 起票状況 has a line break'
run mark R1-X1 $'#56\rx' --file "$F"
expect "a carriage return in the new status is refused" refused 'the new 起票状況 has a line break'
run mark R1-X1 ' ' --file "$F"
expect "an empty new status is refused" refused 'the new 起票状況 is empty'
run mark R1-X1 '#56' --severity 'a|b' --file "$F"
expect "a pipe in the new severity is refused" refused 'the new 重大度 has a "|"'
table 'a\|b' >"$W/want"
run mark R1-X1 'a\|b' --file "$F"
expect "an escaped pipe in the new status is written" same

echo "bytes"

table | LC_ALL=C awk '{ printf "%s\r\n", $0 }' >"$F"
table '#56' | LC_ALL=C awk '{ printf "%s\r\n", $0 }' >"$W/want"
run mark R1-X1 '#56' --file "$F"
expect "CRLF line ends stay" same

row '| d | R1-L1 | Low | x | y | 未起票' | LC_ALL=C awk '{ printf "%s\r\n", $0 }' >"$F"
row '| d | R1-L1 | Low | x | y | #56' | LC_ALL=C awk '{ printf "%s\r\n", $0 }' >"$W/want"
run mark R1-L1 '#56' --file "$F"
expect "a CR after a row without the last pipe stays" same

printf '%s' "$(row '| d | R1-L1 | Low | x | y | 未起票 |')" >"$F"
printf '%s' "$(row '| d | R1-L1 | Low | x | y | #56 |')" >"$W/want"
run mark R1-L1 '#56' --file "$F"
expect "a missing line break at the end stays missing" same

{ table; printf '| d | R9-L1 | Low | x | \xff\xfe | \xff |\n\n\n'; } >"$F"
{ table '#56'; printf '| d | R9-L1 | Low | x | \xff\xfe | \xff |\n\n\n'; } >"$W/want"
run mark R1-X1 '#56' --file "$F"
expect "invalid UTF-8 and blank lines at the end stay" same
LC_ALL=C run list --file "$F"
expect "list prints a row with invalid UTF-8" out_has $'\tR9-L1\t'

table >"$F"
chmod 640 "$F"
ln -s "$F" "$W/link.md"
table '#56' >"$W/want"
run mark R1-X1 '#56' --file "$W/link.md"
kept() { same && [ -L "$W/link.md" ] && [ -n "$(find "$F" -perm 640)" ]; }
expect "through a symbolic link: the link and the mode stay" kept
no_leftover() { [ -f "$F" ] && [ -z "$(find "$W" -name '.review-backlog.*')" ]; }
expect "no temporary file is left" no_leftover

table >"$F"
ln "$F" "$W/before.md"
run mark R1-X1 '#56' --file "$F"
expect "the file is replaced in one step, not written over" cmp -s "$W/before.md" <(table)

rm -f "$F"
table >"$F"
cp "$F" "$W/want"
chmod 444 "$F"
run mark R1-X1 '#56' --file "$F"
if [ "$(id -u)" -eq 0 ]; then
	echo "  skip - a read-only file and a read-only directory (running as root)"
else
	mkdir "$W/closed"
	table >"$W/closed/b.md"
	chmod 555 "$W/closed"
	cp "$W/out" "$W/out1"; cp "$W/err" "$W/err1"; RC1=$RC
	run mark R1-X1 '#56' --file "$W/closed/b.md"
	closed() { status 2 && [ -z "$OUT" ] && err_has 'cannot write ' && cmp -s "$W/closed/b.md" <(table); }
	expect "a directory that cannot be written to is refused" closed
	chmod 755 "$W/closed"
	OUT="$(cat "$W/out1")"; ERR="$(cat "$W/err1")"; RC=$RC1
	expect "a read-only file is refused" refused "$(cd "$W" && pwd -P)/backlog.md is not writable"
fi
rm -f "$F"

echo "list"

table >"$F"
run list --file "$F"
expect "list prints every row" lines_are '4 5 6 7 8 9 10 11'
expect "list prints date, ID, severity, status and content" \
	out_has $'6\t2026-01-02\tR1-X1\tLow\t未起票（PR #5 で保留）\t対象の行'
run list --pending --file "$F"
expect "list --pending prints the rows whose status starts with 未起票" lines_are '4 5 6 7 8'
expect "list --pending names the rows that say it later" err_has '未起票 later in the cell (done, or only partly filed): line 9, 10'
row '| d | R1-L1 | Low | x | y | |' >"$F"
run list --pending --file "$F"
expect "list --pending names a row with an empty status" err_has 'no 起票状況: line 3'
{ row '| d | R1-L1 | Low | x | y | 未起票 |'; printf '\n| d | R1-L2 | Low | x | y | 未起票 |\n'; } >"$F"
run list --file "$F"
expect "list names a row cut off from the table" err_has 'not read, no "|" at the start or cut off from the table: line 5'
expect "list does not read that row" lines_are 3
{ row '| d | R1-L1 | Low | x | y | 未起票 |'; printf 'd | R1-L%s | Low | x | y | 未起票 |\n' 2 3; echo '| d | R1-L4 | Low | x | y | 未起票 |'; printf 'd | R1-L5 | Low | x | y | 未起票 |\n\nx | y\n'; } >"$F"
run list --pending --file "$F"
nl=$'\n'
stray_lines() { [[ "$nl$ERR$nl" == *'cut off from the table: line 4, 5, 6, 7'"$nl"* ]]; }
expect "list names the rows without their first pipe, and no text after them" stray_lines
row '| d | R1-L1 | Low | x | y |' >"$F"
run list --pending --file "$F"
nothing_read() { status 0 && [ -z "$OUT" ] && err_has 'look at them by hand: line 3'; }
expect "list --pending with no row that can be read" nothing_read
row '' >"$F"
run list --pending --file "$F"
no_rows() { status 0 && [ -z "$OUT" ] && err_has '0 row(s)'; }
expect "a backlog without rows yet is no error" no_rows
table >"$F"
PYTHONIOENCODING=ascii run list --pending --file "$F"
expect "list prints Japanese whatever the encoding of the output" out_has '対象の行'

echo "show"

table >"$F"
run show R1-X1 --file "$F"
expect "show prints every column" out_is "line: 6
追記日: 2026-01-02
ID: R1-X1
重大度: Low
場所: \`a.php:3\`
内容: 対象の行
起票状況: 未起票（PR #5 で保留）"
run show R1-L1 --line 8 --file "$F"
expect "show takes --line" out_has '内容: 二つ目'

echo "tables"

{
	printf '%s\n' '| 状況 | 件数 |' '|---|---|' '| R1-L1 | 3 |' '' \
		'| ID | 起票状況 | 重大度 |' '|:--|---|--:|' '| R1-L1 | 未起票 | Low |'
} >"$F"
LC_ALL=C sed '7s/未起票 | Low/#56 | High/' "$F" >"$W/want"
run mark R1-L1 '#56' --severity High --file "$F"
expect "columns are found by the header" same
run list --file "$F"
expect "a table without an ID column is skipped" lines_are 7

printf '%s\n' '| ID | 重大度 | 内容 |' '|---|---|---|' '| B-1 | Low | x |' >"$F"
cp "$F" "$W/want"
run mark B-1 '#56' --file "$F"
expect "a table without a status column is refused" refused 'the table has no "起票状況" column'
sed 's/重大度/起票状況/' "$F" >"$W/x" && cp "$W/x" "$F" && cp "$F" "$W/want"
run mark B-1 '#56' --severity High --file "$F"
expect "--severity without a severity column is refused" refused 'the table has no "重大度" column'
printf '%s\n' '| ID | 起票状況 | 起票状況 |' '|---|---|---|' '| B-1 | 未起票 | x |' >"$F"
cp "$F" "$W/want"
run mark B-1 '#56' --file "$F"
expect "two columns with the same header are refused" refused 'line 1: two columns have the same header'
printf '%s\n' '| ID | 起票状況 |' '|---|---|---|' '| B-1 | 未起票 |' >"$F"
cp "$F" "$W/want"
run mark B-1 '#56' --file "$F"
expect "a delimiter row with another number of cells makes no table" refused "$F has no table"
printf '%s\n' '| ID | 重大度 | 内容 |' '|---|---|---|' '| B-1 | Low | x |' >"$F"
cp "$F" "$W/want"
run list --pending --file "$F"
expect "list --pending refuses it too" refused 'the table has no "起票状況" column'
run list --file "$F"
expect "list still prints its rows" out_has $'3\t\tB-1\tLow\t\tx'
printf '%s\n' '| 名前 | 起票状況 |' '|---|---|' '| B-1 | 未起票 |' >"$F"
cp "$F" "$W/want"
run list --file "$F"
expect "a file whose table has no ID column is refused" refused "$F has no table with an \"ID\" column"
printf 'no table\n' >"$F"
cp "$F" "$W/want"
run list --file "$F"
expect "a file without a table is refused" refused "$F has no table with an \"ID\" column"

echo "the default file"

mkdir -p "$W/repo/docs" "$W/repo/sub"
git init -q "$W/repo"
table >"$W/repo/docs/review-backlog.md"
cd "$W/repo/sub" || exit 2
run show R1-X1
expect "docs/review-backlog.md at the top of the work tree" out_has 'line: 6'
rm "$W/repo/docs/review-backlog.md"
run list
missing() { status 2 && err_has 'docs/review-backlog.md: No such file or directory (pass the backlog with --file)'; }
expect "a missing default file points to --file" missing
cd "$W" || exit 2

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
