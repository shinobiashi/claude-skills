#!/usr/bin/env bash
# Scenario tests for mutate-commit-check.sh using a throwaway git repo and a
# fake check that reads a commit, as a distribution ZIP build does (no network,
# no real build).
# Usage: bash test-mutate-commit-check.sh [path/to/mutate-commit-check.sh]
#   TEST_BASH=/bin/bash runs the script under another bash (default: bash).
# The test commands are single-quoted on purpose: bash -c expands them.
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/mutate-commit-check.sh}"
RUN_BASH="${TEST_BASH:-bash}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
check() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1"; fi }

# Starts a command with INT, TERM and HUP at their defaults, as a terminal does.
# This suite may itself have been started with one of them ignored (nohup, or
# "&" in a script, which ignores INT), and what it starts with "&" ignores INT:
# a shell cannot trap a signal it was started with ignored, and neither script
# undoes that, so a scenario that sends one would test nothing (issue #40).
cat > "$W/start.py" <<'EOF'
import os
import signal
import sys

# SIGPIPE: Python ignores it from its own start.
for name in ('SIGINT', 'SIGTERM', 'SIGHUP', 'SIGPIPE'):
    signal.signal(getattr(signal, name), signal.SIG_DFL)
os.execvp(sys.argv[1], sys.argv[1:])
EOF

# Runs the script; OUT holds stdout and stderr, STATUS the exit status.
run() { OUT="$("$RUN_BASH" "$SCRIPT" "$@" 2>&1)"; STATUS=$?; }
has() { grep -qF -e "$1" <<<"$OUT"; }
has_re() { grep -qE -e "$1" <<<"$OUT"; }
# The sha the script printed for the mutated commit.
out_sha() { sed -n 's/^--- mutated commit \([0-9a-f]*\) .*/\1/p' <<<"$OUT" | head -1; }
yes_if() { if "$@"; then echo 0; else echo 1; fi; }
# How a line that is new starts in the diff the script prints: "> " (GNU, BSD),
# or "+" (BusyBox diff writes the unified form only).
NEW='^(> |\+)'

# ---- fixture: a repository whose "distribution" is checked from a commit.
git init -q "$W/repo"
cd "$W/repo" || exit 2
git config user.email t@example.com
git config user.name tester
git config core.autocrlf false

mkdir -p bin includes docs
printf '<?php\n/* Version: 1.0 */\n' > plugin.php
printf 'GPL\n' > license.txt
printf '#!/bin/sh\necho run\n' > bin/run.sh && chmod +x bin/run.sh
printf '<?php // a\n' > includes/a.php
printf '<?php // b\n' > includes/b.php
printf 'v1\n' > docs/readme.md
printf 'space\n' > 'my file.txt'
printf 'dash\n' > ./-dash.txt
printf 'brackets\n' > '[ab].txt'
printf 'plain a\n' > a.txt
printf 'one\r\ntwo\r\n' > crlf.txt
git add -A && git commit -q -m init
FIRST="$(git rev-parse HEAD)"
printf 'v2\n' > docs/readme.md
git add docs/readme.md && git commit -q -m second
HEAD_SHA="$(git rev-parse HEAD)"

# The check: reads only the commit it is given. Exit 1 with "FAIL: …" lines,
# exit 2 for a usage error (as bin/build-zip.sh).
cat > "$W/check.sh" <<'EOF'
#!/usr/bin/env bash
[ $# -eq 1 ] || { echo "usage: check.sh <commit>" >&2; exit 2; }
sha="$1"
git cat-file -e "$sha^{commit}" 2>/dev/null || { echo "not a commit: $sha" >&2; exit 2; }
fail=0
while IFS= read -r f; do
	case "$f" in
		plugin.php|license.txt|bin|includes|docs|'my file.txt'|-dash.txt|'[ab].txt'|a.txt|crlf.txt) ;;
		*) echo "FAIL: unexpected top file $f"; fail=1 ;;
	esac
done < <(git ls-tree --name-only "$sha")
grep -q 'Version: 1.0' <<<"$(git show "$sha:plugin.php" 2>/dev/null)" || { echo "FAIL: version"; fail=1; }
while IFS= read -r line; do
	case "$line" in 120000*) echo "FAIL: link ${line#*	}"; fail=1 ;; esac
done < <(git ls-tree -r "$sha")
[ "$(git ls-tree "$sha" bin/run.sh | cut -c1-6)" = 100755 ] || { echo "FAIL: bin/run.sh is not executable"; fail=1; }
for f in license.txt includes/a.php; do
	git cat-file -e "$sha:$f" 2>/dev/null || { echo "FAIL: missing $f"; fail=1; }
done
[ "$fail" -eq 0 ] && echo "PASS"
exit "$fail"
EOF
chmod +x "$W/check.sh"
CHECK="$W/check.sh {sha}"
# A check that leaves a mark when it runs.
MARK="$W/ran"
MARKED='touch '"$MARK"'; '"$CHECK"

# What a run must leave alone.
state() {
	{
		git rev-parse HEAD
		git symbolic-ref HEAD
		git for-each-ref --format='%(objectname) %(refname)'
		git ls-files -v --stage
		git status --porcelain=v1 --untracked-files=all
	} 2>&1
}
STATE0="$(state)"
same_state() { [ "$(state)" = "$STATE0" ]; }

echo "mutate-commit-check.sh"

# ---- 1. a path the commit lacks is added (the --add the manual steps forgot)
printf 'extra\n' > "$W/extra.txt"
run --test-cmd "$CHECK" --put extra.txt "$W/extra.txt" --expect-exit 1 --expect '^FAIL: unexpected top file extra.txt$'
SHA="$(out_sha)"
check "new path: exits 0 (caught)" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "new path: says CAUGHT" "$(yes_if has 'CAUGHT: the check exited 1')"
check "new path: the mutated commit has the path" "$(yes_if git cat-file -e "$SHA:extra.txt")"
check "new path: the mutated commit's parent is HEAD" "$( [ "$(git rev-parse "$SHA^")" = "$HEAD_SHA" ] && echo 0 || echo 1 )"
check "new path: the mutated commit is on no ref" "$( [ -z "$(git for-each-ref --contains "$SHA")" ] && echo 0 || echo 1 )"
check "new path: HEAD, refs, index and status unchanged" "$(yes_if same_state)"
check "new path: no tag anywhere" "$( [ -z "$(git tag -l)" ] && echo 0 || echo 1 )"

# ---- 2. the check passes: NOT CAUGHT
run --test-cmd "$CHECK" --replace docs/readme.md 'v2' 'v3'
check "not caught: exits 1" "$( [ "$STATUS" -eq 1 ] && echo 0 || echo 1 )"
check "not caught: says NOT CAUGHT" "$(yes_if has 'NOT CAUGHT: the check passed')"
check "not caught: shows the check's output" "$(yes_if has 'PASS')"

# ---- 3. --replace reads the commit, not the working tree; uncommitted work survives
printf '<?php\n/* Version: 9.9 (uncommitted) */\n' > plugin.php
printf '<?php // b staged\n' > includes/b.php && git add includes/b.php
printf 'notes\n' > notes.txt
DIRTY_STATE="$(state)"
DIRTY_PLUGIN="$(cat plugin.php)"
run --test-cmd "$CHECK" --replace plugin.php 'Version: 1.0' 'Version: 1.1' --expect-exit 1 --expect '^FAIL: version$'
check "dirty tree: the mutation applies to the committed file" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "dirty tree: status, index, HEAD and refs unchanged" "$( [ "$(state)" = "$DIRTY_STATE" ] && echo 0 || echo 1 )"
check "dirty tree: the modified file keeps its uncommitted content" "$( [ "$(cat plugin.php)" = "$DIRTY_PLUGIN" ] && echo 0 || echo 1 )"
check "dirty tree: the staged change is still staged" "$( [ "$(git diff --cached --name-only)" = includes/b.php ] && echo 0 || echo 1 )"
check "dirty tree: the untracked file is still there" "$(yes_if test -f notes.txt)"
SHA="$(out_sha)"
check "dirty tree: the mutated commit carries the committed text, mutated" "$(grep -q 'Version: 1.1' <<<"$(git show "$SHA:plugin.php")" && echo 0 || echo 1)"
check "dirty tree: the uncommitted text is not in the mutated commit" "$(grep -q '9.9' <<<"$(git show "$SHA:plugin.php")" && echo 1 || echo 0)"
run --dry-run --replace includes/b.php 'b' 'B'
SHA="$(out_sha)"
check "dirty tree: the staged content is not in the mutated commit" "$(grep -q 'staged' <<<"$(git show "$SHA:includes/b.php")" && echo 1 || echo 0)"
printf '#!/bin/sh\necho UNCOMMITTED\n' > bin/run.sh
run --dry-run --chmod bin/run.sh 644
SHA="$(out_sha)"
check "dirty tree: --chmod changes the mode only" "$( [ "$STATUS" -eq 0 ] && [ "$(git rev-parse "$SHA:bin/run.sh")" = "$(git rev-parse "HEAD:bin/run.sh")" ] && [ "$(git ls-tree "$SHA" bin/run.sh | cut -c1-6)" = 100644 ] && echo 0 || echo 1 )"
run --dry-run --chmod includes/b.php 755
check "dirty tree: --chmod of a staged file takes the committed content" "$( [ "$STATUS" -eq 0 ] && [ "$(git rev-parse "$(out_sha):includes/b.php")" = "$(git rev-parse "HEAD:includes/b.php")" ] && echo 0 || echo 1 )"
git checkout -q -- bin/run.sh
git checkout -q -- plugin.php
git reset -q -- includes/b.php && git checkout -q -- includes/b.php
rm -f notes.txt
check "fixture restored" "$(yes_if same_state)"

# ---- 4. a link (mode 120000)
run --test-cmd "$CHECK" --symlink docs/link.md ../license.txt --expect-exit 1 --expect '^FAIL: link docs/link.md$'
SHA="$(out_sha)"
check "symlink: caught" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "symlink: mode 120000" "$( [ "$(git ls-tree "$SHA" docs/link.md | cut -c1-6)" = 120000 ] && echo 0 || echo 1 )"
check "symlink: the blob is the target, with no newline" "$( [ "$(git cat-file blob "$SHA:docs/link.md" | od -An -c | tr -s ' ')" = "$(printf '../license.txt' | od -An -c | tr -s ' ')" ] && echo 0 || echo 1 )"

# ---- 5. removing a file, and a directory
run --test-cmd "$CHECK" --remove license.txt --expect-exit 1 --expect '^FAIL: missing license.txt$'
check "remove file: caught" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "remove file: gone from the commit" "$(git cat-file -e "$(out_sha):license.txt" 2>/dev/null && echo 1 || echo 0)"
run --test-cmd "$CHECK" --remove includes/ --expect-exit 1 --expect '^FAIL: missing includes/a.php$'
check "remove directory: caught" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "remove directory: every file under it is gone" "$( [ -z "$(git ls-tree -r "$(out_sha)" includes)" ] && echo 0 || echo 1 )"

# ---- 6. --chmod and --delete-matching
run --test-cmd "$CHECK" --chmod bin/run.sh 644 --expect-exit 1 --expect '^FAIL: bin/run.sh is not executable$'
check "chmod: caught" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "chmod: mode 100644 in the commit" "$( [ "$(git ls-tree "$(out_sha)" bin/run.sh | cut -c1-6)" = 100644 ] && echo 0 || echo 1 )"
run --test-cmd "$CHECK" --delete-matching plugin.php 'Version' --expect-exit 1 --expect '^FAIL: version$'
check "delete-matching: caught" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "delete-matching: the line is gone, the rest is kept" "$( [ "$(git show "$(out_sha):plugin.php")" = '<?php' ] && echo 0 || echo 1 )"

# ---- 7. no-op mutations are refused before the check runs
noop() {
	rm -f "$MARK"
	run --test-cmd "$MARKED" "$@"
	[ "$STATUS" -eq 2 ] && [ ! -e "$MARK" ]
}
# Called directly, not in $( ): OUT is read after it.
noop --replace plugin.php 'nothing like this' 'x'
check "no-op: --replace that matches nothing" $?
check "no-op: says it did not match" "$(yes_if has 'it did not match')"
noop --delete-matching plugin.php 'nothing like this'
check "no-op: --delete-matching that matches no line" $?
printf 'GPL\n' > "$W/same.txt"
noop --put license.txt "$W/same.txt"
check "no-op: --put of the same content" $?
check "no-op: says the mutation changed nothing" "$(yes_if has 'changed nothing in the commit')"
noop --chmod bin/run.sh 755
check "no-op: --chmod to the mode it has" $?
noop --remove no-such-file.txt
check "no-op: --remove of a path the commit lacks" $?
check "no-op: says the commit has no such path" "$(yes_if has 'the commit has no file or directory no-such-file.txt')"
noop --put extra.txt "$W/extra.txt" --remove extra.txt
check "no-op: mutations that cancel out" $?
check "no-op: says the tree is the base's" "$(yes_if has 'changed nothing: the mutated commit would have the tree of HEAD')"
noop --remove license.txt --chmod bin/run.sh 755
check "no-op: a later no-op in a list is refused too" $?

# ---- 8. mutations chain in order on one path
printf 'alpha\n' > "$W/alpha.txt"
run --dry-run --put new.txt "$W/alpha.txt" --replace new.txt 'alpha' 'beta'
check "chain: put then replace on one path" "$( [ "$STATUS" -eq 0 ] && [ "$(git show "$(out_sha):new.txt")" = beta ] && echo 0 || echo 1 )"
run --dry-run --symlink lnk plugin.php --replace lnk 'plugin' 'x'
check "chain: --replace on a link is refused" "$( [ "$STATUS" -eq 2 ] && has 'is not a regular file' && echo 0 || echo 1 )"
run --dry-run --replace docs 'v2' 'x'
check "replace: a directory is not a file" "$( [ "$STATUS" -eq 2 ] && has 'the commit has no file docs' && echo 0 || echo 1 )"

run --dry-run --put new.sh "$W/alpha.txt" --chmod new.sh 755
check "chain: put then chmod on a new path" "$( [ "$STATUS" -eq 0 ] && [ "$(git show "$(out_sha):new.sh")" = alpha ] && [ "$(git ls-tree "$(out_sha)" new.sh | cut -c1-6)" = 100755 ] && echo 0 || echo 1 )"
run --dry-run --put bin/run.sh "$W/alpha.txt" --chmod bin/run.sh 644
check "chain: put then chmod keeps the put content" "$( [ "$STATUS" -eq 0 ] && [ "$(git show "$(out_sha):bin/run.sh")" = alpha ] && echo 0 || echo 1 )"

# ---- 9. modes of --put
printf '#!/bin/sh\n' > "$W/exec.sh" && chmod +x "$W/exec.sh"
run --dry-run --put tool.sh "$W/exec.sh"
check "put: a new path from an executable file is 100755" "$( [ "$(git ls-tree "$(out_sha)" tool.sh | cut -c1-6)" = 100755 ] && echo 0 || echo 1 )"
run --dry-run --put other.txt "$W/extra.txt"
check "put: a new path from a plain file is 100644" "$( [ "$(git ls-tree "$(out_sha)" other.txt | cut -c1-6)" = 100644 ] && echo 0 || echo 1 )"
run --dry-run --put bin/run.sh "$W/extra.txt"
check "put: an existing file keeps its mode" "$( [ "$(git ls-tree "$(out_sha)" bin/run.sh | cut -c1-6)" = 100755 ] && echo 0 || echo 1 )"
: > "$W/empty"
run --dry-run --put docs/readme.md "$W/empty"
check "put: an empty file" "$( [ "$STATUS" -eq 0 ] && [ "$(git rev-parse "$(out_sha):docs/readme.md")" = "$(git hash-object -t blob /dev/null)" ] && echo 0 || echo 1 )"
run --dry-run --put includes "$W/extra.txt"
check "put: over a directory is refused" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
run --dry-run --put x.txt "$W/no-such-src"
check "put: a missing source is refused" "$( [ "$STATUS" -eq 2 ] && has 'no such file' && echo 0 || echo 1 )"

# ---- 10. line ends: stored as given, CRLF kept by --replace
printf 'crlf\r\nfile\r\n' > "$W/crlf-src.txt"
git config core.autocrlf true
run --dry-run --put crlf2.txt "$W/crlf-src.txt"
check "autocrlf: --put keeps CRLF" "$(grep -q $'\r' <<<"$(git cat-file blob "$(out_sha):crlf2.txt")" && echo 0 || echo 1)"
run --dry-run --replace crlf.txt 'one' 'uno'
check "autocrlf: --replace keeps CRLF" "$( [ "$(git cat-file blob "$(out_sha):crlf.txt" | od -An -c | tr -s ' ')" = "$(printf 'uno\r\ntwo\r\n' | od -An -c | tr -s ' ')" ] && echo 0 || echo 1 )"
git config core.autocrlf false
run --dry-run --replace crlf.txt $'one\ntwo' $'1\n2'
check "crlf: a multi-line OLD written with \\n matches CRLF, and NEW takes CRLF" "$( [ "$(git cat-file blob "$(out_sha):crlf.txt" | od -An -c | tr -s ' ')" = "$(printf '1\r\n2\r\n' | od -An -c | tr -s ' ')" ] && echo 0 || echo 1 )"
# A lone CR left right before an LF would read as one line end (CRLF), as in
# mutate-check.sh (issue #40).
printf 'a\rX\nb\rdrop\n\nc\n' > "$W/cr"
JOINS='mutate-commit-check.sh: could not apply the mutation: it would leave a lone CR right before an LF, and the two line ends would read as one (CRLF)'
run --dry-run --put cr.txt "$W/cr" --replace cr.txt 'X' ''
check "lone CR: --replace that joins it with an LF is refused" "$( [ "$STATUS" -eq 2 ] && grep -qxF -e "$JOINS" <<<"$OUT" && [ -z "$(out_sha)" ] && echo 0 || echo 1 )"
run --dry-run --put cr.txt "$W/cr" --delete-matching cr.txt 'drop'
check "lone CR: --delete-matching that joins it with an LF is refused" "$( [ "$STATUS" -eq 2 ] && grep -qxF -e "$JOINS" <<<"$OUT" && [ -z "$(out_sha)" ] && echo 0 || echo 1 )"
run --dry-run --replace crlf.txt $'one\r\n' $'1\r\n1b\r\n'
check "crlf: a NEW written with CRLF applies" "$( [ "$STATUS" -eq 0 ] && [ "$(git cat-file blob "$(out_sha):crlf.txt" | od -An -c | tr -s ' ')" = "$(printf '1\r\n1b\r\ntwo\r\n' | od -An -c | tr -s ' ')" ] && echo 0 || echo 1 )"
run --dry-run --put cr.txt "$W/cr" --replace cr.txt 'X' 'Y'
check "lone CR: a --replace that joins no line ends applies" "$( [ "$STATUS" -eq 0 ] && [ "$(git cat-file blob "$(out_sha):cr.txt" | od -An -c | tr -s ' ')" = "$(printf 'a\rY\nb\rdrop\n\nc\n' | od -An -c | tr -s ' ')" ] && echo 0 || echo 1 )"
printf 'bin\377ary\n' > "$W/binary"
run --dry-run --put bin.dat "$W/binary" --replace bin.dat 'bin' 'x'
check "non-UTF-8: --replace says so and exits 2" "$( [ "$STATUS" -eq 2 ] && has 'is not UTF-8 text' && echo 0 || echo 1 )"
run --dry-run --delete-matching plugin.php '('
check "bad regex: --delete-matching says so and exits 2" "$( [ "$STATUS" -eq 2 ] && has 'not a valid Python regular expression' && echo 0 || echo 1 )"

# ---- 11. paths: from the top, read literally
run --dry-run --replace '[ab].txt' 'brackets' 'x'
check "literal path: [ab].txt is not a glob for a.txt" "$( [ "$(git diff --name-only "$HEAD_SHA" "$(out_sha)")" = '[ab].txt' ] && echo 0 || echo 1 )"
run --dry-run --remove '[ab].txt'
check "literal path: --remove [ab].txt leaves a.txt" "$( [ "$(git diff --name-only "$HEAD_SHA" "$(out_sha)")" = '[ab].txt' ] && echo 0 || echo 1 )"
run --dry-run --replace 'my file.txt' 'space' 'x'
check "path with a space" "$( [ "$(git diff --name-only "$HEAD_SHA" "$(out_sha)")" = 'my file.txt' ] && echo 0 || echo 1 )"
run --dry-run --replace -dash.txt 'dash' 'x'
check "path starting with -" "$( [ "$(git diff --name-only "$HEAD_SHA" "$(out_sha)")" = '-dash.txt' ] && echo 0 || echo 1 )"
run --dry-run --replace ./plugin.php 'Version: 1.0' 'x'
check "a leading ./ is dropped" "$( [ "$STATUS" -eq 0 ] && [ "$(git diff --name-only "$HEAD_SHA" "$(out_sha)")" = plugin.php ] && echo 0 || echo 1 )"
run --dry-run --remove /plugin.php
check "an absolute path is refused" "$( [ "$STATUS" -eq 2 ] && has 'from the top of the repository, not absolute' && echo 0 || echo 1 )"
run --dry-run --remove includes/../plugin.php
check "a path with .. is refused" "$( [ "$STATUS" -eq 2 ] && has "cannot hold '.', '..'" && echo 0 || echo 1 )"
OUT="$(cd includes && "$RUN_BASH" "$SCRIPT" --dry-run --replace plugin.php 'Version: 1.0' 'x' --put docs/readme.md ./a.php 2>&1)"
STATUS=$?
SHA="$(out_sha)"
check "subdirectory: paths in the commit are from the top" "$( [ "$STATUS" -eq 0 ] && [ "$(git diff --name-only "$HEAD_SHA" "$SHA" | tr '\n' ' ')" = 'docs/readme.md plugin.php ' ] && echo 0 || echo 1 )"
check "subdirectory: --put reads its source from the current directory" "$( [ "$(git show "$SHA:docs/readme.md")" = '<?php // a' ] && echo 0 || echo 1 )"

# ---- 12. --base
run --test-cmd "$CHECK" --base "$FIRST" --replace docs/readme.md 'v1' 'v0'
SHA="$(out_sha)"
check "base: mutates the given commit" "$( [ "$(git show "$SHA:docs/readme.md")" = v0 ] && echo 0 || echo 1 )"
check "base: it is the parent" "$( [ "$(git rev-parse "$SHA^")" = "$FIRST" ] && echo 0 || echo 1 )"
run --dry-run --base "$FIRST" --chmod docs/readme.md 755
check "base: --chmod keeps the base's content" "$( [ "$STATUS" -eq 0 ] && [ "$(git show "$(out_sha):docs/readme.md")" = v1 ] && [ "$(git diff --numstat "$FIRST" "$(out_sha)")" = "$(printf '0\t0\tdocs/readme.md')" ] && echo 0 || echo 1 )"
run --test-cmd "$CHECK" --base no-such-ref --remove license.txt
check "base: an unknown ref is refused" "$( [ "$STATUS" -eq 2 ] && has 'not a commit' && echo 0 || echo 1 )"

# ---- 13. --dry-run
rm -f "$MARK"
run --dry-run --test-cmd "$MARKED" --chmod bin/run.sh 644 --symlink l plugin.php --remove license.txt
check "dry-run: exits 0" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "dry-run: does not run the check" "$(yes_if test ! -e "$MARK")"
check "dry-run: prints the sha" "$( [ -n "$(out_sha)" ] && echo 0 || echo 1 )"
check "dry-run: the summary shows the mode change" "$(yes_if has 'mode change 100755 => 100644 bin/run.sh')"
check "dry-run: the summary shows the link and the removal" "$(has 'create mode 120000 l' && has 'delete mode 100644 license.txt' && echo 0 || echo 1)"

# ---- 14. verdicts: --expect-exit, --expect
run --test-cmd "$CHECK"' extra-arg' --remove license.txt
check "usage error: counts as caught without --expect-exit" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
run --test-cmd "$CHECK"' extra-arg' --remove license.txt --expect-exit 1
check "usage error: NOT CAUGHT with --expect-exit 1" "$( [ "$STATUS" -eq 1 ] && has 'exited 2, not 1' && echo 0 || echo 1 )"
run --test-cmd "$CHECK" --remove license.txt --expect '^FAIL: version$'
check "expect: no matching line is NOT CAUGHT BY THE EXPECTED LINE" "$( [ "$STATUS" -eq 1 ] && has 'NOT CAUGHT BY THE EXPECTED LINE' && echo 0 || echo 1 )"
run --test-cmd "$CHECK" --remove license.txt --expect '-missing|^FAIL: missing'
check "expect: a pattern starting with - is read as a pattern" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
rm -f "$MARK"
run --test-cmd "$MARKED" --remove license.txt --expect '('
check "expect: an invalid ERE exits 2 before anything runs" "$( [ "$STATUS" -eq 2 ] && [ ! -e "$MARK" ] && has 'not a valid extended regular expression' && echo 0 || echo 1 )"
run --test-cmd "$CHECK" --remove license.txt --expect-exit 0
check "expect-exit: 0 is refused" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
run --test-cmd "$CHECK" --remove license.txt --expect-exit x
check "expect-exit: a non-number is refused" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
run --test-cmd "$CHECK"' extra-arg' --remove license.txt --expect-exit ''
check "expect-exit: an empty value is refused, not the default" "$( [ "$STATUS" -eq 2 ] && has '--expect-exit has an empty value' && echo 0 || echo 1 )"
run --test-cmd "$CHECK" --remove license.txt --expect ''
check "expect: an empty value is refused" "$( [ "$STATUS" -eq 2 ] && has '--expect has an empty value' && echo 0 || echo 1 )"
run --test-cmd 'printf "FAIL  binary\0output\n"; echo {sha} >/dev/null; exit 1' --remove license.txt --expect-exit 1 --expect '^FAIL  binary'
check "expect: a NUL in the output still matches the line" "$( [ "$STATUS" -eq 0 ] && grep -q '^--- matching lines ---$' <<<"$OUT" && has_re '^FAIL  binary' && ! has 'Binary file' && echo 0 || echo 1 )"
# bash 4.4 and later warn of a NUL byte a $( ) meets (bash 3.2 never does).
check "expect: no warning about the NUL byte" "$(has 'ignored null byte' && echo 1 || echo 0)"
run --test-cmd "$CHECK" --remove license.txt --quiet
check "quiet: prints only the verdict" "$( [ "$STATUS" -eq 0 ] && [ "$OUT" = 'CAUGHT: the check failed on the mutated commit (exit 1).' ] && echo 0 || echo 1 )"

# A colour in the middle of the words of --expect (issue #76), and before them:
# read, and listed, without it.
COLOURED='printf "\033[31mFAIL:\033[0m \033[1mmissing\033[22m license.txt\n"; echo {sha} >/dev/null; exit 1'
run --test-cmd "$COLOURED" --remove license.txt --expect-exit 1 --expect '^FAIL: missing license\.txt$'
check "expect: a coloured line matches, and is listed without the colour" "$( [ "$STATUS" -eq 0 ] && grep -qxF -e 'FAIL: missing license.txt' <<<"$(sed -n '/^--- matching lines ---$/,$p' <<<"$OUT")" && echo 0 || echo 1 )"
# A byte that is not UTF-8 before the match, as in test-mutate-check.sh.
# The UTF-8 locales in which the grep here does not find a match that comes after
# a byte that is not UTF-8 on its line, or tr stops at one (BSD, BusyBox). In any
# other, one that is not installed too, the scenarios about such a byte would
# pass whatever the script does. UTF8_LOCALES sets the ones to try.
trips() {
	[ "$(printf 'x \377 FAIL named\n' | LC_ALL=C grep -a -E -e 'FAIL named' | LC_ALL=C tr -d '\0' | LC_ALL=C tr '\377' '?')" = 'x ? FAIL named' ] &&
		[ "$(printf 'x \377 FAIL named\n' | LC_ALL="$1" grep -a -E -e 'FAIL named' 2>/dev/null | LC_ALL="$1" tr -d '\0' 2>/dev/null | LC_ALL=C tr '\377' '?')" != 'x ? FAIL named' ]
}
tried14=0
for loc in ${UTF8_LOCALES-en_US.UTF-8 C.UTF-8}; do
	if ! trips "$loc"; then
		echo "  skip - expect: a non-UTF-8 byte before the match, $loc (grep and tr here do not trip on it in this locale)"
		continue
	fi
	tried14=1
	OUT="$(LC_ALL="$loc" "$RUN_BASH" "$SCRIPT" --test-cmd 'printf "FAIL: caf\351 missing\nFAIL: 名 missing\n"; echo {sha} >/dev/null; exit 1' --remove license.txt --expect-exit 1 --expect '^FAIL: .* missing$' 2>&1)"
	STATUS=$?
	check "expect: a non-UTF-8 byte before the match, $loc: CAUGHT, both lines listed whole" "$( [ "$STATUS" -eq 0 ] && [ "$(sed -n '/^--- matching lines ---$/,$p' <<<"$OUT")" = "$(printf '%s\n' '--- matching lines ---' 'FAIL: caf� missing' 'FAIL: 名 missing')" ] && echo 0 || echo 1 )"
	OUT="$(LC_ALL="$loc" "$RUN_BASH" "$SCRIPT" --test-cmd 'printf "FAIL: 名 missing\n"; echo {sha} >/dev/null; exit 1' --remove license.txt --expect-exit 1 --expect '^FAIL: . missing$' 2>&1)"
	STATUS=$?
	check "expect: \".\" for a character of three bytes, $loc: CAUGHT" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
done
[ "$tried14" -eq 1 ] || echo "  skip - expect: a non-UTF-8 byte before the match (no locale to try it in)"
# The output cannot be read (a sed, then a python3, that fails): nothing is
# concluded, and the repository is still compared. Without --expect, or with a
# check that passed, the output is not needed.
mkdir -p "$W/sed14" "$W/python14"
printf '#!/bin/sh\nexit 1\n' > "$W/sed14/sed"
printf '#!/bin/sh\n[ -z "$2" ]\n' > "$W/python14/python3"
chmod +x "$W/sed14/sed" "$W/python14/python3"
for tool in sed python; do
	OUT="$(PATH="$W/${tool}14:$PATH" "$RUN_BASH" "$SCRIPT" --test-cmd 'touch dirty.txt; '"$CHECK" --remove license.txt --expect '^FAIL: missing' 2>&1)"
	STATUS=$?
	rm -f dirty.txt
	OUT14="$(PATH="$W/${tool}14:$PATH" "$RUN_BASH" "$SCRIPT" --test-cmd "$CHECK" --remove license.txt --expect '^FAIL: missing' 2>&1)"
	STATUS14=$?
	check "expect: the output cannot be read ($tool fails), the repository as before: exits 2" "$( [ "$STATUS14" -eq 2 ] && grep -q '^NOTHING CONCLUDED: ' <<<"$OUT14" && ! grep -q 'CHANGED' <<<"$OUT14" && echo 0 || echo 1 )"
	check "expect: the output cannot be read ($tool fails): exits 2, no verdict, the repository still compared" "$( [ "$STATUS" -eq 2 ] && has 'NOTHING CONCLUDED: the check failed (exit 1), but its output could not be read' && ! has 'CAUGHT' && has 'WORK TREE CHANGED' && echo 0 || echo 1 )"
done
OUT="$(PATH="$W/sed14:$PATH" "$RUN_BASH" "$SCRIPT" --test-cmd "$CHECK" --remove license.txt 2>&1)"; STATUS=$?
check "no --expect: a sed that fails changes nothing" "$( [ "$STATUS" -eq 0 ] && has 'CAUGHT: the check failed' && echo 0 || echo 1 )"
OUT="$(PATH="$W/sed14:$PATH" "$RUN_BASH" "$SCRIPT" --test-cmd 'true {sha}' --remove license.txt --expect 'x' 2>&1)"; STATUS=$?
check "expect: a sed that fails, the check passed: NOT CAUGHT" "$( [ "$STATUS" -eq 1 ] && has 'NOT CAUGHT: the check passed' && echo 0 || echo 1 )"
# Without python3 (needed for --replace and --delete-matching only), a coloured
# line still matches. A PATH of links to the commands the script uses.
mkdir -p "$W/nopython"
for tool in awk basename bash cat cksum cmp cp diff dirname git grep head mktemp readlink rm sed tail tr xargs; do
	ln -s "$(command -v "$tool")" "$W/nopython/$tool"
done
OUT="$(PATH="$W/nopython" "$(command -v "$RUN_BASH")" "$SCRIPT" --test-cmd "$COLOURED" --remove license.txt --expect-exit 1 --expect '^FAIL: missing license\.txt$' 2>&1)"; STATUS=$?
check "expect, no python3: a coloured line matches" "$( ! PATH="$W/nopython" command -v python3 >/dev/null && [ "$STATUS" -eq 0 ] && has 'CAUGHT: the check exited 1' && echo 0 || echo 1 )"
# A python3 that is there and does not run (a pyenv shim with no version).
mkdir -p "$W/shim14"
printf '#!/bin/sh\nexit 127\n' > "$W/shim14/python3"
chmod +x "$W/shim14/python3"
OUT="$(PATH="$W/shim14:$PATH" "$RUN_BASH" "$SCRIPT" --test-cmd "$COLOURED" --remove license.txt --expect-exit 1 --expect '^FAIL: missing license\.txt$' 2>&1)"; STATUS=$?
check "expect, a python3 that does not run: a coloured line matches" "$( [ "$STATUS" -eq 0 ] && has 'CAUGHT: the check exited 1' && echo 0 || echo 1 )"
check "expect, how the output is read: HEAD, refs, index and status as before" "$(yes_if same_state)"

# ---- 15. a check that cannot run, or is killed, concludes nothing
run --test-cmd "$W/no-such-check {sha}" --remove license.txt
check "127: exits 2" "$( [ "$STATUS" -eq 2 ] && has 'could not run' && echo 0 || echo 1 )"
run --test-cmd 'kill -KILL $$; echo {sha}' --remove license.txt
check "killed: exits 2" "$( [ "$STATUS" -eq 2 ] && has 'was killed' && echo 0 || echo 1 )"
run --test-cmd 'kill -KILL $$; echo {sha}' --remove license.txt --expect-exit 1
check "killed: exits 2 with --expect-exit too" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"

# ---- 16. setup errors
rm -f "$MARK"
run --test-cmd 'touch '"$MARK"'; '"$W"'/check.sh HEAD' --remove license.txt
check "no {sha}: refused before anything runs" "$( [ "$STATUS" -eq 2 ] && [ ! -e "$MARK" ] && has 'has no {sha}' && echo 0 || echo 1 )"
run --test-cmd "$CHECK"
check "no mutation: refused" "$( [ "$STATUS" -eq 2 ] && has 'a mutation is required' && echo 0 || echo 1 )"
SEEN2="$W/seen2.txt"
run --test-cmd 'echo {sha} > '"$SEEN2"'; echo {sha} >> '"$SEEN2"'; '"$CHECK" --remove license.txt
check "every {sha} becomes the sha" "$( [ "$(sort -u "$SEEN2")" = "$(git rev-parse "$(out_sha)")" ] && [ "$(wc -l < "$SEEN2" | tr -d ' ')" = 2 ] && echo 0 || echo 1 )"
run --remove license.txt
check "no --test-cmd without --dry-run: refused" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
run --test-cmd "$CHECK" --put license.txt
check "missing argument: refused" "$( [ "$STATUS" -eq 2 ] && has '--put needs' && echo 0 || echo 1 )"
run --test-cmd "$CHECK" --chmod bin/run.sh 700
check "chmod: only 644 or 755" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
OUT="$(cd "$W" && "$RUN_BASH" "$SCRIPT" --test-cmd "$CHECK" --remove license.txt 2>&1)"
STATUS=$?
check "outside a repository: refused" "$( [ "$STATUS" -eq 2 ] && has 'not inside a git work tree' && echo 0 || echo 1 )"

# ---- 17. the temporary index: never handed to the check, removed afterwards
mkdir -p "$W/fakebin"
cat > "$W/fakebin/mktemp" <<EOF
#!/usr/bin/env bash
mkdir -p "$W/fixed-tmp" && echo "$W/fixed-tmp"
EOF
chmod +x "$W/fakebin/mktemp"
run_fixed() { OUT="$(PATH="$W/fakebin:$PATH" python3 "$W/start.py" "$RUN_BASH" "$SCRIPT" "$@" 2>&1)"; STATUS=$?; }
# What the check saw goes to a file: its output is not printed on CAUGHT.
SEEN="$W/seen.txt"
run_fixed --test-cmd '{ echo "index=${GIT_INDEX_FILE-unset} literal=${GIT_LITERAL_PATHSPECS-unset}"; test -f '"$W"'/fixed-tmp/index && echo "index file found"; } > '"$SEEN"'; '"$CHECK" --remove license.txt
check "temp index: the run used the fixed directory" "$(grep -qx 'index file found' "$SEEN" && echo 0 || echo 1)"
check "temp index: GIT_INDEX_FILE is not passed to the check" "$(grep -q '^index=unset ' "$SEEN" && echo 0 || echo 1)"
check "temp index: GIT_LITERAL_PATHSPECS is not passed to the check" "$(grep -q ' literal=unset$' "$SEEN" && echo 0 || echo 1)"
check "temp index: the directory is removed afterwards" "$(yes_if test ! -e "$W/fixed-tmp")"
run_fixed --test-cmd "$CHECK" --replace plugin.php 'nothing like this' 'x'
check "temp index: removed after a setup error too" "$( [ "$STATUS" -eq 2 ] && [ ! -e "$W/fixed-tmp" ] && echo 0 || echo 1 )"
run_fixed --test-cmd 'kill -TERM $PPID; echo {sha}; exit 1' --remove license.txt
check "SIGTERM: exits 2 and says so" "$( [ "$STATUS" -eq 2 ] && has 'stopped by SIGTERM; nothing was concluded.' && echo 0 || echo 1 )"
check "SIGTERM: the directory is removed" "$(yes_if test ! -e "$W/fixed-tmp")"
check "SIGTERM: no verdict" "$(has 'CAUGHT' && echo 1 || echo 0)"
check "every run so far left HEAD, refs, index and status alone" "$(yes_if same_state)"

# ---- 18. a check that changes the repository is reported
run --test-cmd 'touch dirty.txt; '"$CHECK" --remove license.txt
check "tree changed: exits 2" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
check "tree changed: still gives the verdict" "$(yes_if has 'CAUGHT: the check failed')"
check "tree changed: says WORK TREE CHANGED" "$(yes_if has 'WORK TREE CHANGED')"
check "tree changed: names the untracked file" "$(yes_if has_re "$NEW"'\?\? dirty\.txt$')"
rm -f dirty.txt
run --test-cmd 'git add license.txt && git update-index --chmod=+x license.txt; '"$CHECK" --remove license.txt
check "index changed: reported" "$( [ "$STATUS" -eq 2 ] && has 'WORK TREE CHANGED' && echo 0 || echo 1 )"
git update-index --chmod=-x license.txt
# An index change git status cannot show: staged and unstaged both before
# ("MM") and after, with another blob staged.
printf 'staged one\n' > license.txt && git add license.txt && printf 'worktree\n' > license.txt
printf 'staged two\n' > "$W/staged-two.txt"
TWO="$(git hash-object -w "$W/staged-two.txt")"
run --test-cmd 'git update-index --cacheinfo 100644,'"$TWO"',license.txt; '"$CHECK" --remove includes/a.php
check "index changed under the same status: reported" "$( [ "$STATUS" -eq 2 ] && has 'WORK TREE CHANGED' && echo 0 || echo 1 )"
git reset -q -- license.txt && git checkout -q -- license.txt
# A flag on an index entry: neither ls-files --stage nor git status shows it.
run --test-cmd 'git update-index --skip-worktree license.txt; '"$CHECK" --remove includes/a.php
check "skip-worktree set: reported" "$( [ "$STATUS" -eq 2 ] && has 'WORK TREE CHANGED' && has_re "$NEW"'S .*	license\.txt$' && echo 0 || echo 1 )"
git update-index --no-skip-worktree license.txt
run --test-cmd 'git update-index --assume-unchanged license.txt; '"$CHECK" --remove includes/a.php
check "assume-unchanged set: reported" "$( [ "$STATUS" -eq 2 ] && has 'WORK TREE CHANGED' && has_re "$NEW"'h .*	license\.txt$' && echo 0 || echo 1 )"
git update-index --no-assume-unchanged license.txt
# A file already modified, or untracked, keeps its status line however much
# more it changes: its content is compared too. A touch alone is no change.
printf 'modified\n' >> includes/b.php
printf 'loose\n' > loose.txt
ln -s license.txt loose-link
run --test-cmd 'printf more >> includes/b.php; '"$CHECK" --remove license.txt
check "a modified file changed further: reported" "$( [ "$STATUS" -eq 2 ] && has 'WORK TREE CHANGED' && has_re "$NEW"'[0-9]+ [0-9]+ \./includes/b\.php$' && echo 0 || echo 1 )"
run --test-cmd 'printf more >> loose.txt; '"$CHECK" --remove license.txt
check "an untracked file changed further: reported" "$( [ "$STATUS" -eq 2 ] && has 'WORK TREE CHANGED' && has_re "$NEW"'[0-9]+ [0-9]+ \./loose\.txt$' && echo 0 || echo 1 )"
run --test-cmd 'ln -sfn plugin.php loose-link; '"$CHECK" --remove license.txt
check "an untracked link given another target: reported" "$( [ "$STATUS" -eq 2 ] && has 'WORK TREE CHANGED' && has_re "$NEW"'link loose-link -> plugin\.php$' && echo 0 || echo 1 )"
run --test-cmd 'touch -t 200001010000 includes/b.php loose.txt; '"$CHECK" --remove license.txt
check "the files only touched: not reported" "$( [ "$STATUS" -eq 0 ] && ! has 'WORK TREE CHANGED' && echo 0 || echo 1 )"
git checkout -q -- includes/b.php
rm -f loose.txt loose-link
# The run's own output sent into an untracked file of the work tree changes
# its content too (--dry-run included): reported, and the message says so.
"$RUN_BASH" "$SCRIPT" --dry-run --remove license.txt > mut.log 2>&1
STATUS=$?
OUT="$(cat mut.log)"
rm -f mut.log
check "own output sent into the work tree: reported, with the way out" "$( [ "$STATUS" -eq 2 ] && has 'send it outside, or to an ignored path' && has_re "$NEW"'[0-9]+ [0-9]+ \./mut\.log$' && echo 0 || echo 1 )"
run --test-cmd 'git branch mutate-test-branch; '"$CHECK" --remove license.txt
check "refs changed: reported" "$( [ "$STATUS" -eq 2 ] && has 'WORK TREE CHANGED' && has 'refs/heads/mutate-test-branch' && echo 0 || echo 1 )"
git branch -q -D mutate-test-branch
check "fixture restored after the changing checks" "$(yes_if same_state)"

# ---- 19. the commit: an author when git has none, never signed
git config --unset user.name
git config --unset user.email
run_noid() {
	OUT="$(HOME="$W/nohome" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.useConfigOnly GIT_CONFIG_VALUE_0=true \
		"$RUN_BASH" "$SCRIPT" "$@" 2>&1)"
	STATUS=$?
}
mkdir -p "$W/nohome"
run_noid --dry-run --remove license.txt
check "no identity: the commit is still written" "$( [ "$STATUS" -eq 0 ] && [ -n "$(out_sha)" ] && echo 0 || echo 1 )"
check "no identity: with a fixed author" "$( [ "$(git log -1 --format=%an "$(out_sha)" 2>/dev/null)" = mutate-commit-check ] && echo 0 || echo 1 )"
git config user.email t@example.com
git config user.name tester
run --dry-run --remove license.txt
check "identity: the caller's author is kept" "$( [ "$(git log -1 --format=%an "$(out_sha)")" = tester ] && echo 0 || echo 1 )"
# commit-tree does not read commit.gpgSign (git 2.54): this passes without the
# script's --no-gpg-sign too, which is kept in case that changes.
git config commit.gpgSign true
git config gpg.program "$W/no-such-gpg"
run --dry-run --remove license.txt
check "commit.gpgSign: the commit can be written while it is set" "$( [ "$STATUS" -eq 0 ] && [ -n "$(out_sha)" ] && echo 0 || echo 1 )"
git config --unset commit.gpgSign
git config --unset gpg.program
# commit-tree fails (a date git cannot read): no empty sha reaches the check,
# which would take it as a usage error, read as CAUGHT.
rm -f "$MARK"
OUT="$(GIT_AUTHOR_DATE=garbage "$RUN_BASH" "$SCRIPT" --test-cmd "$MARKED" --remove license.txt 2>&1)"
STATUS=$?
check "commit-tree fails: exits 2 before the check runs" "$( [ "$STATUS" -eq 2 ] && [ ! -e "$MARK" ] && has 'could not write the mutated commit' && echo 0 || echo 1 )"
check "nothing was left behind in the repository" "$(yes_if same_state)"
check "no tag was ever made" "$( [ -z "$(git tag -l)" ] && echo 0 || echo 1 )"

# ---- 20. nothing under .git but objects: the git status of the checks before
#      and after does not write the stat data it refreshes back to .git/index.
#      A modified and an untracked file are there too, for what the checks
#      read of them. No state() between the touch and the run: its git status
#      would refresh the index first.
printf 'modified\n' >> includes/a.php
printf 'untracked\n' > loose.txt
touch -t 200001010000 license.txt
INDEX_SUM="$(cksum < .git/index)"
run --dry-run --remove includes/b.php
check "no index refresh: the run exits 0" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "no index refresh: .git/index is byte for byte as before" "$( [ "$(cksum < .git/index)" = "$INDEX_SUM" ] && echo 0 || echo 1 )"
git checkout -q -- includes/a.php
rm -f loose.txt
check "fixture restored after the index refresh" "$(yes_if same_state)"

# ---- 21. core.splitIndex: the temporary index is written whole, and no
#      .git/sharedindex.* is left behind
git config core.splitIndex true
git update-index --split-index
shared() { find .git -maxdepth 1 -name 'sharedindex.*' | sort; }
SHARED0="$(shared)"
run --dry-run --remove includes/b.php
check "split index: the run exits 0" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "split index: no new .git/sharedindex.* file" "$( [ -n "$SHARED0" ] && [ "$(shared)" = "$SHARED0" ] && echo 0 || echo 1 )"
git update-index --no-split-index
git config --unset core.splitIndex
check "fixture restored after the split index" "$(yes_if same_state)"

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
