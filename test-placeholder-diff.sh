#!/usr/bin/env bash
# Scenario tests for placeholder-diff.py on throwaway files and repositories (no network).
# Usage: bash test-placeholder-diff.sh [path/to/placeholder-diff.py]
# PYTHON=/usr/bin/python3 runs the script with another python3.
# The fixtures hold literal quotes, backquotes and $: none of them is for this shell.
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/placeholder-diff.py}"
[ -f "$SCRIPT" ] || { echo "no such file: $SCRIPT" >&2; exit 2; }
SCRIPT="$(cd "$(dirname "$SCRIPT")" && pwd)/$(basename "$SCRIPT")"
PYTHON="${PYTHON:-python3}"
W="$(mktemp -d)"
W="$(cd -P "$W" && pwd -P)"
trap 'rm -rf "$W"' EXIT
cd "$W" || exit 2
PASS=0
FAIL=0
TAB="$(printf '\t')"

# Git in the scratch repositories ignores the user's configuration (signing, hooks, default branch).
export HOME="$W/home"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$W/gitconfig"
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
: >"$GIT_CONFIG_GLOBAL"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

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
# Here-strings, not pipes: under pipefail, grep -q closing a pipe early reads a match as none.
status() { [ "$RC" -eq "$1" ]; }
out_line() { LC_ALL=C grep -qxF -- "$1" <<<"$OUT"; }
out_has() { LC_ALL=C grep -qF -- "$1" <<<"$OUT"; }
err_has() { LC_ALL=C grep -qF -- "$1" <<<"$ERR"; }
# refused TEXT: exit 2 with the script's own message, and no verdict.
refused() { status 2 && err_has "placeholder-diff.py: $1" && ! out_has 'placeholder(s)' && ! out_has 'no placeholder was added'; }

# --list -----------------------------------------------------------------------------------------

# shell_block: t.md with one bash block of the lines on stdin, then --list. The first line of the
# block is line 4 of the file.
shell_block() {
	{ printf '%s\n' '# t' '' '```bash'; cat; printf '%s\n' '```'; } >"$W/t.md"
	cd "$W" || exit 2
	run --list t.md
}
# found N PLACEHOLDER WHERE: the listing names this placeholder on line N of t.md.
found() { out_line "t.md:$1: $2 $3"; }
# total N: the listing ended well and counted N findings.
total() { status 0 && [ -z "$ERR" ] && out_line "placeholder-diff.py: $1 placeholder(s) outside single quotes in 1 file(s) (listed only)"; }
# lacks PLACEHOLDER: the listing ended well and does not name this placeholder.
lacks() { status 0 && out_has '(listed only)' && ! out_has ": $1 "; }
# noted N OPENER: the listing says that OPENER on line N does not close.
noted() { out_line "t.md:$1: note: $2 opens here and does not close in its block"; }

echo "where a placeholder is"

shell_block <<'MD'
cmd <x>
cmd "<y>"
cmd '<z>'
cmd $'<w>'
MD
expect "outside quotes: reported" found 4 '<x>' 'outside quotes'
expect "in double quotes: reported" found 5 '<y>' 'in double quotes'
expect "in \$'...': reported" found 7 '<w>' "in \$'...'"
expect "in single quotes: not reported (3 of the 4 are)" total 3

shell_block <<'MD'
echo "a $'b" '<p>' <q>
echo $'a\'<r>' $'\<s>' <t>
MD
expect "\$' inside double quotes opens nothing: the next '...' is single-quoted" lacks '<p>'
expect "and what follows it is outside quotes" found 4 '<q>' 'outside quotes'
expect "\\' inside \$'...' does not close it" found 5 '<r>' "in \$'...'"
expect "a placeholder after a backslash inside \$'...' is still read" found 5 '<s>' "in \$'...'"
expect "\$'...' ends at its own quote" found 5 '<t>' 'outside quotes'
expect "\$' and backslashes: 4 findings" total 4

shell_block <<'MD'
echo \'<c>\' "\"<d>\"" \<e>
echo 'it'\''s <a>' <b>
MD
expect "a backslash before a quote: the quote opens nothing" found 4 '<c>' 'outside quotes'
expect "\\\" inside double quotes does not close them" found 4 '<d>' 'in double quotes'
expect "a placeholder after a backslash is still read" found 4 '<e>' 'outside quotes'
expect "after '\\'' the text is single-quoted again, and what follows the last ' is not" found 5 '<b>' 'outside quotes'
expect "escaped quotes: 4 findings, <a> is fine" total 4

shell_block <<'MD'
echo "default=$(git rev-parse 'origin/<a>') head=$H"
echo "$(git rev-parse "origin/<b>")" "$(git rev-parse origin/<c>)"
echo "`git rev-parse 'origin/<d>'`" `git rev-parse <e>`
x=$(cmd (sub '<f>') <g>)
y=$((1 << 2)) <h>
cmd <i>
echo "$(cmd (sub x) '<j>')" "<k>"
MD
expect "double quotes inside \$( ) inside double quotes" found 5 '<b>' 'in double quotes'
expect "no quotes inside \$( ) inside double quotes" found 5 '<c>' 'outside quotes'
expect "between backquotes, inside '...': reported (bash ends the substitution at a backquote in the value)" found 6 '<d>' 'in backquotes'
expect "between backquotes, outside quotes there: reported as in backquotes" found 6 '<e>' 'in backquotes'
expect "inside \$( ), after a group in it: outside quotes" found 7 '<g>' 'outside quotes'
expect "what follows \$(( )) is outside quotes" found 8 '<h>' 'outside quotes'
expect "<< inside \$(( )) starts no here-document" found 9 '<i>' 'outside quotes'
expect "\$( ) ends at its own ), not at an inner one: '...' after the inner ) is single-quoted" lacks '<j>'
expect "and the double quotes close after it" found 10 '<k>' 'in double quotes'
expect "'...' inside \"\$( )\" is fine (8 findings, <a> <f> <j> are not)" total 8

shell_block <<'MD'
x=`echo a # note <q>` ; echo '<r>' <s>
y=`cmd \` '<t>' \` done` <u>
z=`cat <<'EOF'
literal <v>
EOF
` <w>
MD
expect "a # between backquotes starts no comment that hides its placeholder" found 4 '<q>' 'in backquotes'
expect "and none that runs past the closing backquote" found 4 '<s>' 'outside quotes'
expect "an escaped backquote does not end the substitution" found 5 '<t>' 'in backquotes'
expect "what follows the closing backquote is outside quotes" found 5 '<u>' 'outside quotes'
expect "a here-document with a quoted delimiter between backquotes: reported" found 7 '<v>' 'in backquotes'
expect "backquotes over several lines end at the closing one" found 9 '<w>' 'outside quotes'
expect "backquotes: 6 findings, <r> after them is fine" total 6

shell_block <<'MD'
cmd '<a>'
echo `never closed '<b>'
MD
expect "a backquote that does not close is noted" noted 5 '`'
expect "what follows it is in backquotes" found 5 '<b>' 'in backquotes'
expect "a backquote left open: what looked fine in the block is unclear" found 4 '<a>' 'unclear'

shell_block <<'MD'
echo ${V:-<a>} "${V:-<b>}" "${V:-'<c>'}" ${V:-'<d>'} "${M:?}":'<e>'
echo "$(echo ${V:-'<f>'} ${V:-<g>})"
MD
expect "\${ } outside quotes" found 4 '<a>' 'outside quotes'
expect "\${ } in double quotes" found 4 '<b>' 'in double quotes'
expect "' inside \"\${ }\" is a character, not a quote" found 4 '<c>' 'in double quotes'
expect "\${ } inside \$( ) inside double quotes is not in those double quotes" found 5 '<g>' 'outside quotes'
expect "'...' inside an unquoted \${ } (also inside \"\$( )\") and after \"\${M:?}\": fine (4 findings)" total 4

shell_block <<'MD'
echo ${V:-"}"} '<a>' <b>
MD
expect "a } inside double quotes inside \${ } does not end it" found 4 '<b>' 'outside quotes'
expect "\"}\" inside \${ }: 1 finding, <a> is fine" total 1

shell_block <<'MD'
cmd '<a>'   # it's <b> and "<c>
cmd <d>   # '<e>'
echo a#<f> $# ${#v} <g>
MD
expect "a quote in a comment opens nothing: the next line is read as a command" found 5 '<d>' 'outside quotes'
expect "# inside a word starts no comment" found 6 '<f>' 'outside quotes'
expect "\$# and \${#v} start no comment" found 6 '<g>' 'outside quotes'
expect "placeholders in comments are not reported (3 findings)" total 3

shell_block <<'MD'
# <v> is on the first line of the block: it's a comment
echo a\ #b <a> \ #c <a2>
echo $(echo x)#b <b> $((1+2))#c <c> `echo t `#b <n>
echo "q"#b <d> ${V:-y}#b <e> 'r'#b <l> $'s'#b <m>
(# it's a comment <f>
echo sub) <g>
x=$(# it's a comment <h>
echo inner) <i>
echo arg \
# <j> is on a joined line: it's a comment
echo a\
#b <k>
(echo sub)# <o> it's a comment
y=$( (echo a)# it's a comment <q>
echo b) <r>
ls @(#a|b) <p>
open <url>#<anchor>
cat <<EOF
body
EOF
# it's a comment after a here-document <s>
cmd <t>
z=`# it's a comment <w>
echo inner` <x>
MD
expect "a comment on the first line of a block" lacks '<v>'
expect "# after an escaped space goes on the word" found 5 '<a>' 'outside quotes'
expect "an escaped space begins a word: the # after it goes on it" found 5 '<a2>' 'outside quotes'
expect "# after \$( ) goes on the word" found 6 '<b>' 'outside quotes'
expect "# after \$(( )) goes on the word" found 6 '<c>' 'outside quotes'
expect "# after backquotes goes on the word" found 6 '<n>' 'outside quotes'
expect "# after a closing double quote goes on the word" found 7 '<d>' 'outside quotes'
expect "# after the } of \${ } goes on the word" found 7 '<e>' 'outside quotes'
expect "# after a closing single quote goes on the word" found 7 '<l>' 'outside quotes'
expect "# after \$'...' goes on the word" found 7 '<m>' 'outside quotes'
expect "# right after a ( that opens a group starts a comment" found 9 '<g>' 'outside quotes'
expect "# right after \$( starts a comment" found 11 '<i>' 'outside quotes'
expect "# after a joined line break starts a comment when a gap came before the backslash" lacks '<j>'
expect "and none when a word did" found 15 '<k>' 'outside quotes'
expect "# after the ) of a group starts a comment" lacks '<o>'
expect "# after the ) of a group inside \$( ) starts a comment" found 18 '<r>' 'outside quotes'
expect "# after a ( that goes on a word starts none" found 19 '<p>' 'outside quotes'
expect "# after a placeholder goes on the word" found 20 '<anchor>' 'outside quotes'
expect "# on the line after a here-document starts a comment" found 25 '<t>' 'outside quotes'
expect "a comment between backquotes: its placeholder is in backquotes" found 26 '<w>' 'in backquotes'
expect "and its quote opens nothing: what follows the closing backquote is outside quotes" found 27 '<x>' 'outside quotes'
expect "comments and words: 19 findings, and no quote of a comment opened anything" total 19

{
	printf '%s\n' "echo a;# <c1> it's a comment" "echo a&# <c2> it's a comment" "echo a|# <c3> it's a comment" 'cat <c4>'
	printf '%s\n' "echo a${TAB}# <c5> it's a comment" 'cmd <c6>'
} >"$W/lines"
shell_block <"$W/lines"
expect "# after ; starts a comment" lacks '<c1>'
expect "# after & starts a comment" lacks '<c2>'
expect "# after | starts a comment" lacks '<c3>'
expect "the line after it is read as a command" found 7 '<c4>' 'outside quotes'
expect "# after a tab starts a comment" lacks '<c5>'
expect "; & | and a tab: 2 findings, and no quote of a comment opened anything" total 2

shell_block <<'MD'
python3 <this skill's base directory>/x.py '<a>' <b>
cd '<this skill's base directory>' && cmd <c>
gh pr comment <N> --body-file <BODY_FILE|->
MD
expect "a placeholder with ' in it is reported whole" found 4 "<this skill's base directory>" 'outside quotes'
expect "and its ' opens no quote" found 4 '<b>' 'outside quotes'
expect "inside '...' its ' closes nothing" found 5 '<c>' 'outside quotes'
expect "a placeholder with | in it" found 6 '<BODY_FILE|->' 'outside quotes'
expect "placeholders taken whole: 5 findings" total 5

{
	printf '%s\n' "cat <<'EOF' > '<a>'" 'literal <b> $x' 'EOF'
	printf '%s\n' 'cat <<EOF' 'expands <c> $x' 'EOF'
	printf '%s\n' 'cat <<-EOF' "${TAB}tabbed <d>" "${TAB}EOF" 'cmd <t>'
	printf '%s\n' 'cat <<\EOF' 'literal <e>' 'EOF'
	printf '%s\n' 'cat <<"E O F"' 'literal <f>' 'E O F'
	printf '%s\n' 'x=$(cat <<EOF' 'inner <g>' 'EOF' ') <h>'
	printf '%s\n' "cat <<A <<'B'" 'first <i>' 'A' 'second <j>' 'B'
	printf '%s\n' 'cmd <k>'
} >"$W/lines"
shell_block <"$W/lines"   # not through a pipe: the checks would read the variables of a subshell
expect "a here-document that expands" found 8 '<c>' 'in a here-document'
expect "<<- : the body" found 11 '<d>' 'in a here-document'
expect "<<- ends at a delimiter after tabs" found 13 '<t>' 'outside quotes'
expect "a here-document inside \$( )" found 21 '<g>' 'in a here-document'
expect "the command goes on after it" found 23 '<h>' 'outside quotes'
expect "two here-documents on a line: the first" found 25 '<i>' 'in a here-document'
expect "the command after the last here-document" found 29 '<k>' 'outside quotes'
expect "quoted delimiters ('EOF', \\EOF, \"E O F\", 'B') are fine (7 findings)" total 7

printf '%s\n' 'cat <<EOF' 'EOF ' "echo '<q>'" 'EOF' 'cmd <r>' >"$W/lines"
shell_block <"$W/lines"
expect "a delimiter followed by a blank does not end a here-document" found 6 '<q>' 'in a here-document'
expect "the line that is the delimiter alone ends it" found 8 '<r>' 'outside quotes'
expect "a delimiter line with a blank: 2 findings" total 2

# heredoc_end LINE N: a block whose here-document is opened by LINE. What follows its body is read
# as a command only when the delimiter ended where LINE says.
heredoc_end() { printf '%s\n' '```bash' "$1" "body <h$2>" 'EOF' "cmd '<fine$2>' <after$2>" '```'; }
{
	heredoc_end 'cat <<EOF;' 1
	heredoc_end 'cat <<EOF&' 2
	heredoc_end 'cat <<EOF|cat' 3
	heredoc_end 'cat <<EOF>out' 4
	heredoc_end 'cat <<EOF<in' 5
	heredoc_end '(cat <<EOF)' 6
} >"$W/t.md"
run --list t.md
expect "a here-document delimiter ends before ;" lacks '<fine1>'
expect "a here-document delimiter ends before &" lacks '<fine2>'
expect "a here-document delimiter ends before |" lacks '<fine3>'
expect "a here-document delimiter ends before >" lacks '<fine4>'
expect "a here-document delimiter ends before <" lacks '<fine5>'
expect "a here-document delimiter ends before )" lacks '<fine6>'
expect "each of the 6 blocks: the body and what follows it (12 findings)" total 12

shell_block <<'MD'
echo "see <<EOF in a string" <a>
cmd <b>
MD
expect "<< inside double quotes starts no here-document" found 5 '<b>' 'outside quotes'
expect "<< inside double quotes: 2 findings" total 2

shell_block <<'MD'
grep -q x <<<"$OUT" 2>/dev/null
cmd < in > out
cmd <in >out 2>&1
cmd <&3 >&4
diff <(sort a) <(sort b) > out
cmd <"$f" 2>/dev/null
[[ $a < $b ]] && [[ $c > $d ]]
(( a <= b && c >= d ))
grep -q x <<<'<a>' <<<"<b>"
sort <<<word>out.txt
MD
expect "a here-string in double quotes" found 12 '<b>' 'in double quotes'
expect "redirections, <( ), <&, <<< and comparisons are not placeholders (1 finding)" total 1

shell_block <<'MD'
sort <in>out
MD
expect "a redirection without spaces has the shape of a placeholder (as --help says)" found 4 '<in>' 'outside quotes'

shell_block <<'MD'
gh api graphql -f query='
  query { repository(owner: "<OWNER>", name: "<REPO>") {
    pullRequest(number: <N>) { id } } }
' -F n=<N>
MD
expect "after '...' over several lines" found 7 '<N>' 'outside quotes'
expect "inside '...' over several lines: fine (1 finding)" total 1

shell_block <<'MD'
cmd '<a>' <b>
echo 'never closed <c>
cmd '<d>' "<e>" <f>
MD
expect "a quote that does not close is noted" noted 6 "'"
expect "a block with it: what looked fine before it is unclear" found 4 '<a>' 'unclear'
expect "and inside it" found 5 '<c>' 'unclear'
expect "and after it" found 6 '<f>' 'unclear'
expect "what was a finding stays one" found 4 '<b>' 'outside quotes'
expect "nothing in that block is taken as fine (6 findings)" total 6

shell_block <<'MD'
cat <<'EOF'
literal <a>
MD
expect "a here-document that does not end is noted" noted 4 '<<'
expect "its placeholders are unclear" found 5 '<a>' 'unclear'

shell_block <<'MD'
echo "$(cmd '<a>'
MD
expect "\$( that does not close is noted" noted 4 '$('
expect "and the \" before it" noted 4 '"'

shell_block <<'MD'
cmd '<a>'
cat <<EOF
MD
expect "a here-document on the last line of a block is noted" noted 5 '<<'
expect "and what looked fine in the block is unclear" found 4 '<a>' 'unclear'

echo "which blocks are read"

cat >"$W/t.md" <<'MD'
# t

```bash
echo 'open <first>
```

```bash
cmd '<fine>' <second>
```
MD
run --list t.md
expect "a quote left open in one block does not reach the next" found 8 '<second>' 'outside quotes'
expect "the block it is in: unclear" found 4 '<first>' 'unclear'
expect "two blocks: 2 findings" total 2

cat >"$W/t.md" <<'MD'
# t

```bash
cmd <bash>
```
```sh
cmd <sh>
```
```Shell
cmd <shell>
```
```zsh title="x"
cmd <zsh>
```
~~~bash
cmd <tilde>
```
cmd <tilde2>
~~~
```bash
cmd <word1>
```console
cmd <word2>
```

```sh cmd <span>``` begins a line: a code span, not a fence.
This <text> is not in a block.

- item

  ```bash
  cat <<'EOF'
  literal <list-doc>
  EOF
  cmd <list>
  ```

> ```bash
> cat <<'EOF'
> literal <quote-doc>
> EOF
> cmd <quote>
> ```

```
cmd <none>
```
```console
$ cmd <console>
```
```php
echo "<php>";
```
````markdown
```bash
cmd <nested>
```
````

Inline `cmd <inline>` and ```cmd <span>``` are not blocks.

````bash
cmd <long>
```
cmd <still>
````
```bash
cmd <eof>
MD
run --list t.md
names() { out_has ": $1 outside quotes"; }
# listed PLACEHOLDER: named as in backquotes. A line of ``` inside a block is three backquotes for
# a shell, so what follows it in the block is in backquotes.
listed() { out_has ": $1 in backquotes"; }
expect "bash" names '<bash>'
expect "sh" names '<sh>'
expect "Shell (any case)" names '<shell>'
expect "zsh with more in the info string" names '<zsh>'
expect "a ~~~ fence" names '<tilde>'
expect "a \`\`\` line does not close a ~~~ block" listed '<tilde2>'
expect "a fence followed by a word does not close a block" listed '<word2>'
expect "a code span that begins a line opens no block" lacks '<text>'
expect "a block in a list item: its here-document ends at the indented delimiter" names '<list>'
expect "a block in a block quote: its here-document ends at the quoted delimiter" names '<quote>'
expect "a longer fence" names '<long>'
expect "a shorter fence inside it does not close it" listed '<still>'
expect "a block that the file ends in" names '<eof>'
expect "no language, console, php, a block shown inside a markdown block, inline code: not read (13 findings)" total 13

cat >"$W/t.md" <<'MD'
1. ```bash
   gh pr view <marker> --json body
   cat <<'EOF'
   literal <marker-doc>
   EOF
   ```
2. then

```bash
cmd <after>
```
- ```sh
  cmd <dash>
  ```
> - ```sh
>   cmd <quoted-item>
>   ```

```bash
cmd <last>
- ```
cmd <inside>
```

1) ```bash
   cmd <paren>
   ```

* ```sh
  cmd <star>
  ```

+ ```sh
  cmd <plus>
  ```

- 1. ```bash
     cat <<'EOF'
     literal <nested-doc>
     EOF
     cmd <nested>
     ```
MD
run --list t.md
expect "a fence on the line that begins a list item" names '<marker>'
expect "its lines lose the indentation of the marker: the here-document ends" lacks '<marker-doc>'
expect "the block after it is a block of its own" names '<after>'
expect "a fence after a - marker" names '<dash>'
expect "a fence after a marker in a block quote" names '<quoted-item>'
expect "a list marker before a fence does not close a block" listed '<inside>'
expect "a fence after a 1) marker" names '<paren>'
expect "a fence after a * marker" names '<star>'
expect "a fence after a + marker" names '<plus>'
expect "a fence after two markers" names '<nested>'
expect "the width of both markers is taken off its lines: the here-document ends" lacks '<nested-doc>'
expect "fences on the lines of list markers: 10 findings" total 10

echo "what a placeholder is"

shell_block <<'MD'
cmd <N> <ID の列の全体> <x.y/z-1>
cmd < x> <x > <> <=x> <(x)> <&x> <"x"> <'x'> <$x> <`x`>
MD
expect "one letter" found 4 '<N>' 'outside quotes'
expect "spaces and other scripts inside" found 4 '<ID の列の全体>' 'outside quotes'
expect "punctuation inside" found 4 '<x.y/z-1>' 'outside quotes'
expect "a space at either end, nothing inside, or = ( & \" ' \$ \` first: not a placeholder (3 findings)" total 3

printf '# t\r\n\r\n```bash\r\ncmd <a>\r\ncmd '\''<b>'\''\r\ncat <<'\''EOF'\'' >out\r\nliteral <d>\r\nEOF\r\ncmd <e>\r\n```\r\ncmd <c>\r\n' >"$W/t.md"
run --list t.md
expect "CRLF: the placeholder" found 4 '<a>' 'outside quotes'
expect "CRLF: a here-document ends at its delimiter" found 9 '<e>' 'outside quotes'
expect "CRLF: the fence closes (2 findings)" total 2

printf '```bash\ncmd <a\377> \377\n```\n' >"$W/t.md"
run --list t.md
expect "a byte that is not UTF-8 is shown escaped" found 2 '<a\udcff>' 'outside quotes'
expect "and the listing ends well" total 1

printf '%s\n' '```bash' 'cmd <日本語>' '```' >"$W/t.md"
LC_ALL=C PYTHONUTF8=0 PYTHONCOERCECLOCALE=0 PYTHONIOENCODING=ascii run --list t.md
expect "the report is UTF-8 whatever the locale" found 2 '<日本語>' 'outside quotes'
expect "and ends well there" total 1

echo "--list"

printf '%s\n' '```bash' 'cmd <a> <b>' '```' >"$W/one.md"
printf '%s\n' '```bash' "cmd '<c>'" '```' >"$W/two.md"
ln -s one.md "$W/link.md"
run --list one.md two.md link.md
expect "several files: each finding with its file" out_line 'one.md:2: <b> outside quotes'
expect "the line is shown under it" out_line '    cmd <a> <b>'
expect "--list: a symbolic link is left out" out_line 'link.md: a symbolic link, left out'
expect "the count is over the files read" out_line 'placeholder-diff.py: 2 placeholder(s) outside single quotes in 2 file(s) (listed only)'
expect "exit 0 with findings" status 0
run --list one.md gone.md
expect "--list: a file that is not there: exit 2" refused 'cannot read gone.md: No such file or directory'
run --list
expect "--list without a file: exit 2" refused '--list needs at least one file'
"$PYTHON" -B "$SCRIPT" --list one.md >&- 2>"$W/err"
RC=$?
OUT=""
ERR="$(cat "$W/err")"
expect "stdout is closed: exit 2, not 1" refused 'AttributeError'
OUT=""
ERR=""
"$PYTHON" -B "$SCRIPT" --list one.md gone.md >"$W/out" 2>&-
RC=$?
expect "stderr is closed and a file is not there: exit 2, not 1" status 2
"$PYTHON" -B "$SCRIPT" --nope >"$W/out" 2>&-
RC=$?
expect "stderr is closed and an option is unknown: exit 2, not 1" status 2
"$PYTHON" -B "$SCRIPT" --list one.md gone.md >&- 2>&-
RC=$?
expect "stdout and stderr are closed: exit 2, not 1" status 2
mkdir -p "$W/plain"
cp "$W/one.md" "$W/plain/one.md"
cd "$W/plain" || exit 2
run --list one.md
expect "--list needs no repository" out_line 'one.md:2: <a> outside quotes'
run
expect "a comparison outside a repository: exit 2" refused 'not in a git working tree'
cd "$W" || exit 2

# comparison -------------------------------------------------------------------------------------

# repo NAME: a new repository $W/NAME on the branch main; the current directory.
repo() {
	mkdir -p "$W/$1"
	cd "$W/$1" || exit 2
	git init -q . >/dev/null 2>&1 || exit 2
	git symbolic-ref HEAD refs/heads/main
}
commit() { git add -A && git commit -q -m "$1"; }
# base: origin/main is the commit of HEAD.
base() { git update-ref refs/remotes/origin/main HEAD; }
# doc FILE: FILE with one bash block of the lines on stdin (the first is line 4).
doc() {
	mkdir -p "$(dirname "$1")"
	{ printf '%s\n' '# t' '' '```bash'; cat; printf '%s\n' '```'; } >"$1"
}
# added N FILES: exit 1, and the verdict for N findings added in FILES files.
added() { status 1 && [ -z "$ERR" ] && out_has "placeholder-diff.py: $1 placeholder(s) outside single quotes added in $2 file(s) ("; }
# none FILES KEPT: exit 0, and the verdict for FILES files compared with KEPT findings that stayed.
none() { status 0 && [ -z "$ERR" ] && out_line "placeholder-diff.py: no placeholder was added outside single quotes ($1 file(s) compared; $2 were there before and still are)"; }
# rows N: N findings are listed.
rows() { [ "$(LC_ALL=C grep -cE '^  [0-9]+: <' <<<"$OUT")" -eq "$1" ]; }

echo "a finding that is added"

repo c1
doc skills/a/SKILL.md <<'MD'
gh pr view <N> --json body
cp '<backlog>' <copy>
MD
commit base
base
run
expect "nothing changed: exit 0, no file to compare" none 0 0
run skills/a/SKILL.md
expect "a file named that did not change: compared, its 2 findings were there before" none 1 2
doc skills/a/SKILL.md <<'MD'
gh pr view <N> --json body
cp '<backlog>' <copy>
git show <ref>:'<path>'
MD
run
expect "an uncommitted line with a placeholder outside quotes: exit 1" added 1 1
expect "the file and the count" out_line 'skills/a/SKILL.md: 1 added'
expect "the line number now, the placeholder and where it is" out_line '  6: <ref> outside quotes'
expect "the line itself" out_line '      git show <ref>:'\''<path>'\'''
expect "the findings that were there before are not listed" rows 1
expect "the old version is named" out_line "placeholder-diff.py: old version: $(git rev-parse --short origin/main) (the merge-base of origin/main and HEAD)"
git add -A
run
expect "the same when it is staged" added 1 1
commit more
run
expect "the same when it is committed (the old version is the merge-base, not HEAD)" added 1 1
doc skills/a/SKILL.md <<'MD'
gh pr view <N> --json body
cp '<backlog>' <copy>
git show '<ref>':'<path>'
MD
run
expect "written inside single quotes: exit 0" none 1 2
doc skills/a/SKILL.md <<'MD'
gh pr view <N> --json body
cp '<backlog>' '<copy>'
git show '<ref>':'<path>'
MD
run
expect "one of the two findings was fixed: 1 was there before and still is" none 1 1

echo "what is compared"

repo c2
doc skills/a/SKILL.md <<'MD'
gh pr view <N> --json body
cp '<backlog>' <copy>
MD
commit base
base
cat >skills/a/SKILL.md <<'MD'
# t

More text above, so that every line number moves.

- now inside a list item

  ```bash
  gh pr view <N> --json body
      cp '<backlog>' <copy>
  ```
MD
run
expect "line numbers and indentation are not compared" none 1 2
printf '# t\r\n\r\n```bash\r\ngh pr view <N> --json body\r\ncp '\''<backlog>'\'' <copy>\r\n```\r\n' >skills/a/SKILL.md
run
expect "line endings are not compared: the same lines with CRLF" none 1 2
printf '# t\n\n```bash\ngh pr view <N> --json body  \ncp '\''<backlog>'\'' <copy>\t\n```\n' >skills/a/SKILL.md
run
expect "blanks at the end of a line are not compared" none 1 2
# A full-width space is no blank for a shell: it is a part of the word.
printf '# t\n\n```bash\n\343\200\200gh pr view <N> --json body\ncp '\''<backlog>'\'' <copy>\n```\n' >skills/a/SKILL.md
run
expect "a full-width space before a line is compared: the line was changed, its finding is added" added 1 1

repo c3
doc a.md <<'MD'
gh pr view <N> --json body
MD
commit base
base
doc a.md <<'MD'
gh pr view <N> --json body,title
MD
run
expect "a line that was changed counts as added" added 1 1
expect "it is listed" out_line '  4: <N> outside quotes'

repo c4
doc a.md <<'MD'
gh pr view <N> --json body
MD
commit base
base
doc a.md <<'MD'
gh pr view <N> --json body
echo between
gh pr view <N> --json body
MD
run
expect "a line that is there twice where it was there once: 1 added" added 1 1
expect "the counts are given with the first" out_line '  4: <N> outside quotes (2 now, 1 in the old version)'
expect "the second is listed too" out_line '  6: <N> outside quotes'

repo c5
doc a.md <<'MD'
cmd-a <N>
cmd-b '<N>'
MD
commit base
base
doc a.md <<'MD'
cmd-a '<N>'
cmd-b <N>
MD
run
expect "one fixed and the same placeholder left open on another line: 1 added" added 1 1
expect "the new line is the one listed" out_line '  5: <N> outside quotes'
expect "only that one" rows 1

repo c6
doc a.md <<'MD'
jq '
  .a | <x>
' f.json
MD
commit base
base
run a.md
expect "inside '...' over several lines: nothing was there before" none 1 0
doc a.md <<'MD'
jq "
  .a | <x>
" f.json
MD
run
expect "a line that did not change, but is now in double quotes: added" added 1 1
expect "it is listed with where it is now" out_line '  5: <x> in double quotes'

repo c7
doc a.md <<'MD'
cmd '<a>' <b>
MD
commit base
base
doc a.md <<'MD'
cmd '<a>' <b>
echo 'left open <c>
MD
run
expect "a quote left open: what looked fine in the block is added as unclear" added 2 1
expect "the placeholder that was fine before" out_line '  4: <a> unclear'
expect "the one inside the open quote" out_line '  5: <c> unclear'
expect "the quote is named" out_line "  note: line 5: ' opens here and does not close in its block"
printf '%s\n' '# t' '' '```bash' "cmd '<a>' <b>" 'cmd <d>' '```' '```bash' "echo 'left open" '```' >a.md
run
no_note() { added 1 1 && ! out_has 'note:'; }
expect "a block left open elsewhere in the file, with nothing unclear added: no note" no_note

echo "which files are compared"

repo c8
printf '%s\n' 'ignored.md' >.gitignore
doc keep.md <<'MD'
cmd <k>
MD
doc gone.md <<'MD'
cmd <g>
MD
doc old-name.md <<'MD'
cmd <r>
MD
doc tracked.txt <<'MD'
cmd <x>
MD
doc was-dir.md/inner.md <<'MD'
cmd <w>
MD
ln -s keep.md was-link.md
commit base
base
doc tracked.txt <<'MD'
cmd <x>
cmd <y>
MD
rm -r was-dir.md
doc was-dir.md <<'MD'
cmd <w>
MD
rm was-link.md
doc was-link.md <<'MD'
cmd <k>
MD
doc 'docs/メモ 1.md' <<'MD'
cmd <n>
MD
doc ignored.md <<'MD'
cmd <i>
MD
doc notes.txt <<'MD'
cmd <t>
MD
rm gone.md
git mv old-name.md new-name.md
ln -s keep.md link.md
run
expect "an untracked file, in a directory, with spaces and other scripts in its name" out_line 'docs/メモ 1.md: 1 added'
expect "a renamed file: its findings count as added (as --help says)" out_line 'new-name.md: 1 added'
expect "a symbolic link is left out" out_line 'link.md: a symbolic link, left out'
expect "a path that was a directory in the old version: its findings count as added" out_line 'was-dir.md: 1 added'
expect "a path that was a symbolic link in the old version: its findings count as added" out_line 'was-link.md: 1 added'
expect "4 added in 4 files: not the ignored file, not the .txt files (tracked or not), not the deleted file, not the unchanged file" added 4 4
expect "4 findings listed" rows 4
# listed_before A B: the line A of the report comes before the line B.
listed_before() {
	local first second
	first="$(LC_ALL=C grep -nxF -m1 -- "$1" <<<"$OUT" | LC_ALL=C cut -d: -f1)"
	second="$(LC_ALL=C grep -nxF -m1 -- "$2" <<<"$OUT" | LC_ALL=C cut -d: -f1)"
	[ -n "$first" ] && [ -n "$second" ] && [ "$first" -lt "$second" ]
}
expect "the files are listed in the order of their paths" listed_before 'docs/メモ 1.md: 1 added' 'was-dir.md: 1 added'
GIT_LITERAL_PATHSPECS=1 run
expect "with GIT_LITERAL_PATHSPECS=1 in the environment: the same files" added 4 4
GIT_NOGLOB_PATHSPECS=1 run
expect "with GIT_NOGLOB_PATHSPECS=1: the same files" added 4 4
GIT_ICASE_PATHSPECS=1 run
expect "with GIT_ICASE_PATHSPECS=1: the same files" added 4 4
GIT_GLOB_PATHSPECS=1 run
expect "with GIT_GLOB_PATHSPECS=1: the same files, also the one in a directory" added 4 4
run ignored.md
expect "an ignored file that is named is compared" added 1 1
run keep.md
expect "an unchanged file that is named: its finding was there before" none 1 1
run keep.md keep.md ./keep.md
expect "a file named three times is compared once" none 1 1

echo "the old version"

repo c9
doc a.md <<'MD'
cmd <a>
cmd <b>
MD
commit first
git branch older
doc a.md <<'MD'
cmd <a>
cmd '<b>'
cmd <m>
MD
commit second
base
doc a.md <<'MD'
cmd <a>
cmd '<b>'
cmd <m>
cmd <c>
MD
run
expect "against origin/main: the line since then" added 1 1
run --base older
expect "--base older: the lines since that commit" added 2 1
expect "the old version is named with the ref" out_line "placeholder-diff.py: old version: $(git rev-parse --short older) (the merge-base of older and HEAD)"
run --base=older a.md
expect "--base=older, with a path" added 2 1
git checkout -q -- a.md
git checkout -q -b side older
doc a.md <<'MD'
cmd <a>
cmd <b>
cmd <s>
MD
commit side
run
expect "a branch behind origin/main: the old version is where it left main (main fixed <b> since: it is not added here)" added 1 1
expect "its own line is the one listed" out_line '  6: <s> outside quotes'
expect "the old version is named: the merge-base, not origin/main" out_line "placeholder-diff.py: old version: $(git rev-parse --short older) (the merge-base of origin/main and HEAD)"
run --base nope
expect "--base with no such ref: exit 2" refused 'not a commit: nope'
run --base
expect "--base without a value: exit 2" status 2
run --base=
expect "--base= with nothing: exit 2" refused '--base needs a ref'
run --nope
expect "an unknown option: exit 2" status 2
expect "and it is named" err_has '--nope'
git checkout -q --orphan lone
commit lone
run --base main
expect "no common ancestor: exit 2" refused 'main and HEAD have no common ancestor'
repo c10
doc a.md <<'MD'
cmd <a>
MD
commit only
run
expect "no origin/main: exit 2" refused 'not a commit: origin/main'

echo "paths"

repo c11
doc skills/a/SKILL.md <<'MD'
cmd <a>
MD
commit base
base
doc skills/a/SKILL.md <<'MD'
cmd <a>
cmd <b>
MD
printf '%s\n' '```bash' 'cmd <o>' '```' >"$W/outside.md"
cd skills/a || exit 2
run SKILL.md
expect "a path is relative to the current directory" added 1 1
expect "and is shown from the top" out_line 'skills/a/SKILL.md: 1 added'
run
expect "without paths, from a directory below the top: the whole tree" added 1 1
run "$W/outside.md"
expect "a file outside the working tree: exit 2" refused "$W/outside.md is outside the working tree"
run nope.md
expect "a file that is not there: exit 2" refused 'no such file: nope.md'
run .
expect "a directory: exit 2" refused '. is a directory: name its files'
run "$W/c11/skills"
expect "a directory that was there in the old version: exit 2, not left out" refused "$W/c11/skills is a directory"
GIT_DIR="$W/c1/.git" run SKILL.md
expect "GIT_DIR of another repository: the repository is still the one of the current directory" added 1 1
expect "and the old version is this repository's" out_line "placeholder-diff.py: old version: $(git -C "$W/c11" rev-parse --short origin/main) (the merge-base of origin/main and HEAD)"
GIT_WORK_TREE="$W/c1" run SKILL.md
expect "GIT_WORK_TREE of another repository: the files are still those of this working tree" added 1 1
GIT_DIR="$W/c1/.git" GIT_WORK_TREE="$W/c1" run
expect "both, without a path: this repository and its files" added 1 1
: >"$W/not-an-index"
GIT_INDEX_FILE="$W/not-an-index" run
expect "GIT_INDEX_FILE that names no index: the index is still this repository's" added 1 1
ln -s "$W/c11/skills" "$W/c11/dirlink.md"
run "$W/c11/dirlink.md"
expect "a symbolic link to a directory, named: left out as a link, not refused as a directory" out_line 'dirlink.md: a symbolic link, left out'
rm "$W/c11/dirlink.md"
ln -s nowhere.md "$W/c11/dangling.md"
run "$W/c11/dangling.md"
expect "a symbolic link that leads nowhere, named: left out as a link, not refused as a missing file" out_line 'dangling.md: a symbolic link, left out'
rm "$W/c11/dangling.md"
if [ -e skill.md ]; then
	run skill.md
	expect "a name in another case (found by this file system, not by git): exit 2" refused 'no file is spelled like this: skill.md'
else
	echo "  skip - a name in another case: this file system tells the two apart"
fi
cd "$W/c11" || exit 2
if chmod 000 skills/a/SKILL.md && ! [ -r skills/a/SKILL.md ]; then
	run
	expect "a file that cannot be read: exit 2, not 1" refused 'cannot read'
else
	echo "  skip - a file that cannot be read: this user reads it anyway"
fi
chmod 644 skills/a/SKILL.md
if chmod 000 skills/a && ! [ -x skills/a ]; then
	run
	expect "a directory that cannot be searched: exit 2, the changed file in it is not taken for a deleted one" refused 'cannot read'
	run skills/a/SKILL.md
	expect "the same file, named: exit 2 for the same reason, not 'no such file'" refused 'cannot read'
else
	echo "  skip - a directory that cannot be searched: this user searches it anyway"
fi
chmod 755 skills/a

echo "exit status"

run --help
expect "--help: exit 0" status 0
expect "--help prints the usage" out_has 'python3 placeholder-diff.py --list <path>...'
i=0
{
	printf '%s\n' '```bash'
	while [ "$i" -lt 6000 ]; do
		printf 'cmd-%s <a long placeholder to fill the pipe %s>\n' "$i" "$i"
		i=$((i + 1))
	done
	printf '%s\n' '```'
} >big.md
"$PYTHON" -B "$SCRIPT" --list big.md 2>"$W/err" | head -n 1 >/dev/null
RC="${PIPESTATUS[0]}"
OUT=""
ERR="$(cat "$W/err")"
expect "the reader closes the pipe during --list: exit 2" status 2
expect "during --list: nothing on stderr" [ -z "$ERR" ]
"$PYTHON" -B "$SCRIPT" big.md 2>"$W/err" | head -n 1 >/dev/null
RC="${PIPESTATUS[0]}"
ERR="$(cat "$W/err")"
expect "the reader closes the pipe while added findings are listed: exit 2, not 1" status 2
expect "while added findings are listed: nothing on stderr" [ -z "$ERR" ]
run big.md
expect "the same comparison, read to its end: exit 1" added 6000 1
# A pipe that nobody reads any more: the report fits in the buffer, so the failure comes when it
# is flushed at the end.
# gone_reader WHICH ARGS...: the script with its stdout (WHICH is stdout) or its stderr on such a
# pipe.
gone_reader() {
	local which="$1"
	shift
	rm -f "$W/fifo"
	mkfifo "$W/fifo" || return 1
	# The same FIFO is opened to read and to write on purpose: fd 3 lets fd 4 open without waiting
	# for a reader, and is then closed, so that fd 4 has none.
	# shellcheck disable=SC2094
	exec 3<>"$W/fifo" 4>"$W/fifo" 3<&-
	: >"$W/err"
	if [ "$which" = stdout ]; then
		"$PYTHON" -B "$SCRIPT" "$@" >&4 2>"$W/err"
	else
		"$PYTHON" -B "$SCRIPT" "$@" >"$W/out" 2>&4
	fi
	RC=$?
	exec 4>&-
	OUT=""
	ERR="$(cat "$W/err")"
}
gone_reader stdout skills/a/SKILL.md
expect "the reader is gone before a short report with added findings is written: exit 2, not 1" status 2
expect "a short report: nothing on stderr" [ -z "$ERR" ]
run skills/a/SKILL.md
expect "the same short comparison, read: exit 1" added 1 1
gone_reader stderr --base nope
expect "nobody reads stderr: the message is lost, the exit status is 2 all the same" status 2
gone_reader stderr --nope
expect "a usage error with nobody reading stderr: exit 2, not 120" status 2
gone_reader stdout --list "$W/one.md" "$W/gone.md"
expect "a failure after a part of the report, and nobody reads stdout: exit 2, not 120" status 2
only_its_own_line() { [ "$ERR" = "placeholder-diff.py: cannot read $W/gone.md: No such file or directory" ]; }
expect "and stderr holds the failure alone, nothing of the interpreter's" only_its_own_line

repo c13
doc a.md <<'MD'
cmd <a>
MD
commit base
base
doc a.md <<'MD'
cmd <a>
cmd <b>
MD
run a.md
expect "before the old version is damaged: 1 added" added 1 1
# loose SHA: the file of a loose object.
loose() { printf '.git/objects/%s/%s' "$(LC_ALL=C cut -c1-2 <<<"$1")" "$(LC_ALL=C cut -c3- <<<"$1")"; }
rm -f "$(loose "$(git rev-parse origin/main:a.md)")"
run a.md
expect "git cannot read the old version: exit 2, and the findings are not taken for new" refused 'git cat-file failed (exit '
rm -f "$(loose "$(git rev-parse 'origin/main^{tree}')")"
run a.md
expect "git cannot read the old tree: the command that failed is named, not its option" refused 'git ls-tree failed (exit '

repo c14
doc skills/a/SKILL.md <<'MD'
cmd <a>
MD
doc ':x.md' <<'MD'
cmd <c>
MD
commit base
base
ln -s skills/a alias
run alias/SKILL.md
expect "a file named through a symbolic link to its directory: the file it is, with its old version" none 1 1
run ':x.md'
expect "a file whose name begins with a colon, named: its old version is found" none 1 1
cd "$W/c11" || exit 2

echo "the lines of PR #113"

# What was there before the PR: 9 placeholders outside single quotes, in lines the PR left alone.
before_113() {
	cat <<'MD'
gh issue create --title '<題>' --body-file <本文ファイル> --label <ラベル>      # milestone を付けると決まったら --milestone '<題>' も
cp '<backlog>' <控えのファイル>
python3 "$S" mark '<ID>' '#56（2026-12-15 起票）' --line <行番号> --file '<backlog>'      # 重大度を変えたら --severity も
diff -u <控えのファイル> '<backlog>'
gh pr view <N> --json body --jq .body > <本文ファイル>      # これを直す
bash ~/.claude/skills/dev-cycle/scripts/gate-round.sh body <N> <本文ファイル>
MD
}
repo c12
before_113 | doc skills/backlog-issue/SKILL.md
commit base
base
# The lines as they were first pushed (1d80424).
{
	cat <<'MD'
git fetch origin "pull/<N>/head" && H=$(git rev-parse FETCH_HEAD) && git fetch origin &&
  echo "default=$(git rev-parse "origin/<既定ブランチ>") head=$H" &&
  M=$(git merge-tree --write-tree "origin/<既定ブランチ>" "$H") && echo "merged=$M" &&
  git rev-parse "origin/<既定ブランチ>:<path>" "${M:?}:<path>"; echo "exit=$?"
IDX="<まだ無いファイルのパス>"; GIT_INDEX_FILE="$IDX" git read-tree <版> &&
  GIT_INDEX_FILE="$IDX" git checkout-index -a --prefix="<新しい空のディレクトリ>/"; echo "exit=$?"
MD
	before_113
} | doc skills/backlog-issue/SKILL.md
run
expect "as first pushed: 9 added" added 9 1
expect "the path (the first review)" out_line '  7: <path> in double quotes'
expect "the temporary paths (the third review)" out_line '  8: <まだ無いファイルのパス> in double quotes'
expect "the default branch (the fourth review)" out_line '  5: <既定ブランチ> in double quotes'
expect "the version outside quotes (found with the fourth review)" out_line '  8: <版> outside quotes'
expect "9 findings listed, none of the 9 that were there before" rows 9
# The lines as they were merged (7caa2c4).
{
	cat <<'MD'
git fetch origin 'pull/<N>/head' && H=$(git rev-parse FETCH_HEAD) && git fetch origin &&
  echo "default=$(git rev-parse 'origin/<既定ブランチ>') head=$H" &&
  M=$(git merge-tree --write-tree 'origin/<既定ブランチ>' "$H") && echo "merged=$M" &&
  git rev-parse 'origin/<既定ブランチ>':'<path>' "${M:?}":'<path>'; echo "exit=$?"
IDX='<まだ無いファイルのパス>'; GIT_INDEX_FILE="$IDX" git read-tree '<版>' &&
  GIT_INDEX_FILE="$IDX" git checkout-index -a --prefix='<新しい空のディレクトリ>'/; echo "exit=$?"
MD
	before_113
} | doc skills/backlog-issue/SKILL.md
run
expect "as merged: none added, the 9 from before still there" none 1 9

cd "$W" || exit 2
echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
