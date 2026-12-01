#!/usr/bin/env bash
# Scenario tests for mutate-batch.py using a throwaway git repo and a fake
# test runner (no network, no real test suite). It runs the real
# mutate-check.sh next to it, except where a stand-in is the point.
# Usage: bash test-mutate-batch.sh [path/to/mutate-batch.py]
# The PHP fixture and the JSON entries hold a literal $ids, not a shell variable.
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/mutate-batch.py}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
check() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1"; fi }
has() { grep -qF -- "$1" <<<"$OUT"; }
batch() { python3 -B "$SCRIPT" "$@" 2>&1; }

# ---- fixture: two covered guards (one a block of three lines), one that no
#      test covers, and a word that occurs twice.
git init -q "$W/repo"
cd "$W/repo" || exit 2
git config user.email t@example.com
git config user.name tester

printf '%s\n' '<?php' 'function visible( $ids ) {' \
	"$(printf '\tif ( empty( $ids ) ) {')" "$(printf '\t\treturn array();')" "$(printf '\t}')" \
	"$(printf "\treturn array_filter( \$ids, 'current_user_can' );")" '}' \
	'function hidden() {' "$(printf "\treturn 'secret';")" '}' '// note: note' > guard.php

# Counts its runs in runs.txt; fails, naming the test, when a covered guard is gone.
cat > runner.sh <<'EOF'
#!/usr/bin/env bash
echo run >> runs.txt
if ! grep -q "current_user_can" guard.php; then
	echo "1) Test_Guard::test_hides_invisible_items"
	exit 1
fi
if ! grep -q "empty( \$ids )" guard.php; then
	echo "1) Test_Guard::test_empty_ids"
	exit 1
fi
echo "OK (2 tests, 3 assertions)"
exit 0
EOF
# Like runner.sh, but a second test fails with the capability guard too.
cat > runner-two.sh <<'EOF'
#!/usr/bin/env bash
if ! grep -q "current_user_can" guard.php; then
	echo "1) Test_Guard::test_hides_invisible_items"
	echo "2) Test_Guard::test_lists_everything"
	exit 1
fi
echo "OK (2 tests, 3 assertions)"
exit 0
EOF
# Slow: lets the test interrupt it.
cat > slow.sh <<'EOF'
#!/usr/bin/env bash
echo started >> started.txt
i=0
while [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
exit 0
EOF
# A stand-in for mutate-check.sh that mutates the file and never restores it.
cat > leaky-check.sh <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
	case "$1" in
		--file) file="$2"; shift ;;
	esac
	shift
done
echo leaked >> leaks.txt
echo "// mutated" >> "$file"
echo "CAUGHT: the tests failed with the guard broken."
exit 0
EOF
# A stand-in for mutate-check.sh that finishes CAUGHT after a Ctrl-C reached
# the batch alone (between two entries, where no mutate-check.sh gets it).
cat > late-signal-check.sh <<'EOF'
#!/usr/bin/env bash
echo ran >> late.txt
kill -INT "$PPID"
echo "CAUGHT: the tests failed with the guard broken."
exit 0
EOF
chmod +x runner.sh runner-two.sh slow.sh leaky-check.sh late-signal-check.sh
printf '%s\n' runs.txt started.txt leaks.txt late.txt '*.json' > .gitignore
git add . && git commit -q -m init

clean_tree() { git diff --quiet -- guard.php; }
runs() { if [ -f runs.txt ]; then grep -c . runs.txt; else echo 0; fi; }
reset() { rm -f runs.txt started.txt leaks.txt late.txt; }

COVERED='{"name": "capability", "replace": ["current_user_can", "__return_true"], "expect": "test_hides_invisible_items"}'
BLOCK='{"name": "empty block", "replace": ["\tif ( empty( $ids ) ) {\n\t\treturn array();\n\t}\n", ""]}'
DELETE='{"name": "delete the filter line", "delete_matching": "array_filter"}'
UNCOVERED='{"name": "secret", "replace": ["'"'"'secret'"'"'", "'"'"'public'"'"'"]}'
STALE='{"name": "stale", "replace": ["no_such_text", "x"]}'
AMBIGUOUS='{"name": "ambiguous", "replace": ["note", "x"]}'

write() { # write NAME ENTRY... : a mutations file with the given entries
	local name="$1" list=""
	shift
	for entry in "$@"; do list="${list:+$list, }$entry"; done
	printf '{"file": "guard.php", "test_cmd": "./runner.sh", "mutations": [%s]}\n' "$list" > "$name"
}

echo "mutate-batch.py"

# ---- 1. every guard caught: single-line, multi-line block, delete_matching
reset; write all.json "$COVERED" "$BLOCK" "$DELETE"
OUT="$(batch all.json)"; STATUS=$?
check "caught: exits 0" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "caught: one CAUGHT line per entry" "$( [ "$(grep -c '^CAUGHT ' <<<"$OUT")" -eq 3 ] && echo 0 || echo 1 )"
check "caught: the multi-line OLD is applied (its test failed)" "$(has 'CAUGHT      empty block' && echo 0 || echo 1)"
check "caught: counts in the summary" "$(has '3 of 3 entries: 3 CAUGHT' && echo 0 || echo 1)"
check "caught: the tests ran once per entry" "$( [ "$(runs)" -eq 3 ] && echo 0 || echo 1 )"
check "caught: the file is restored" "$(clean_tree && echo 0 || echo 1)"
write block.json "$BLOCK"
OUT="$(batch block.json --dry-run --verbose)"
check "caught: the whole multi-line OLD is replaced, not its first line" "$(has "$(printf -- '-\t\treturn array();')" && has "$(printf -- '-\t}')" && echo 0 || echo 1)"

# ---- 2. a guard no test covers: NOT CAUGHT, named in the list, the rest runs
reset; write miss.json "$UNCOVERED" "$COVERED"
OUT="$(batch miss.json)"; STATUS=$?
check "miss: exits 1" "$( [ "$STATUS" -eq 1 ] && echo 0 || echo 1 )"
check "miss: NOT CAUGHT with mutate-check.sh's verdict" "$(has 'NOT CAUGHT  secret: NOT CAUGHT: the tests passed' && echo 0 || echo 1)"
check "miss: the next entry still runs" "$(has 'CAUGHT      capability' && echo 0 || echo 1)"
check "miss: listed under not caught" "$(grep -A1 '^not caught' <<<"$OUT" | grep -q '^  secret$' && echo 0 || echo 1)"
check "miss: the file is restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 3. a stale and an ambiguous OLD: ERROR, the others still run, 2 wins over 1
reset; write errors.json "$STALE" "$AMBIGUOUS" "$UNCOVERED" "$COVERED"
OUT="$(batch errors.json)"; STATUS=$?
check "errors: exits 2 (wins over a NOT CAUGHT)" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
check "errors: a stale OLD is an ERROR" "$(has 'ERROR       stale: OLD is not in guard.php' && echo 0 || echo 1)"
check "errors: an ambiguous OLD is an ERROR" "$(has 'ERROR       ambiguous: OLD occurs 2 times in guard.php' && echo 0 || echo 1)"
check "errors: neither reaches the tests" "$( [ "$(runs)" -eq 2 ] && echo 0 || echo 1 )"
check "errors: the entries after them run" "$(has 'CAUGHT      capability' && has 'NOT CAUGHT  secret' && echo 0 || echo 1)"
check "errors: counts each state" "$(has '4 of 4 entries: 1 CAUGHT, 1 NOT CAUGHT, 2 ERROR' && echo 0 || echo 1)"
check "errors: the file is restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 4. the named test is another one: NOT CAUGHT BY THE NAMED TEST counts as not caught
reset; write named.json '{"replace": ["current_user_can", "__return_true"], "expect": "test_empty_ids"}'
OUT="$(batch named.json)"; STATUS=$?
check "named: exits 1" "$( [ "$STATUS" -eq 1 ] && echo 0 || echo 1 )"
check "named: says which verdict" "$(has 'NOT CAUGHT BY THE NAMED TEST' && echo 0 || echo 1)"
check "named: an entry without a name is named from its OLD" "$(has 'NOT CAUGHT  #1 current_user_can' && echo 0 || echo 1)"

# ---- 4b. "only": with "expect", other failing tests make it NOT CAUGHT
reset
ONLY='{"name": "only the named test", "replace": ["current_user_can", "__return_true"], "expect": "test_hides_invisible_items", "only": true}'
write only.json "$ONLY"
OUT="$(batch only.json)"; STATUS=$?
check "only: caught when the named test alone fails" "$( [ "$STATUS" -eq 0 ] && has 'CAUGHT      only the named test' && echo 0 || echo 1)"
printf '{"file": "guard.php", "test_cmd": "./runner-two.sh", "mutations": [%s]}\n' "$ONLY" > only-two.json
OUT="$(batch only-two.json)"; STATUS=$?
check "only: NOT CAUGHT CLEANLY when another test fails too" "$( [ "$STATUS" -eq 1 ] && has 'NOT CAUGHT  only the named test: NOT CAUGHT CLEANLY' && echo 0 || echo 1)"
write only-alone.json '{"replace": ["current_user_can", "x"], "only": true}'
OUT="$(batch only-alone.json)"; STATUS=$?
check "only: without expect is a wrong file" "$( [ "$STATUS" -eq 2 ] && has '"only" needs "expect"' && echo 0 || echo 1)"
check "only: the file is restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 5. --dry-run: every entry applies and is restored, no test runs
reset; write all.json "$COVERED" "$BLOCK" "$DELETE"
OUT="$(batch all.json --dry-run)"; STATUS=$?
check "dry-run: exits 0" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "dry-run: APPLIES per entry" "$( [ "$(grep -c '^APPLIES ' <<<"$OUT")" -eq 3 ] && echo 0 || echo 1 )"
check "dry-run: runs no test" "$( [ "$(runs)" -eq 0 ] && echo 0 || echo 1 )"
check "dry-run: the file is restored" "$(clean_tree && echo 0 || echo 1)"
reset; write stale.json "$STALE" "$COVERED"
OUT="$(batch stale.json --dry-run)"; STATUS=$?
check "dry-run: a stale entry exits 2" "$( [ "$STATUS" -eq 2 ] && has 'ERROR       stale' && echo 0 || echo 1)"
printf '{"file": "guard.php", "mutations": [%s]}\n' "$COVERED" > notest.json
OUT="$(batch notest.json --dry-run)"; STATUS=$?
check "dry-run: needs no test_cmd" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
OUT="$(batch notest.json)"; STATUS=$?
check "no test_cmd: an ERROR when running" "$( [ "$STATUS" -eq 2 ] && has 'no "test_cmd"' && echo 0 || echo 1)"

# ---- 6. a wrong mutations file: exit 2, nothing runs
reset
echo 'not json' > bad.json
OUT="$(batch bad.json)"; STATUS=$?
check "wrong file: not JSON exits 2" "$( [ "$STATUS" -eq 2 ] && has 'is not JSON' && echo 0 || echo 1)"
echo '{"file": "guard.php", "test_cmd": "./runner.sh", "mutations": []}' > empty.json
OUT="$(batch empty.json)"; STATUS=$?
check "wrong file: no mutations exits 2" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
write both.json '{"replace": ["a", "b"], "delete_matching": "a"}'
OUT="$(batch both.json)"; STATUS=$?
check "wrong file: two kinds in one entry exits 2" "$( [ "$STATUS" -eq 2 ] && has 'exactly one of' && echo 0 || echo 1)"
write typo.json '{"replace": ["current_user_can", "x"], "expcet": "test_a"}'
OUT="$(batch typo.json)"; STATUS=$?
check "wrong file: an unknown key exits 2" "$( [ "$STATUS" -eq 2 ] && has 'unknown key(s): expcet' && echo 0 || echo 1)"
printf '{"test_cmd": "./runner.sh", "mutations": [%s]}\n' "$COVERED" > nofile.json
OUT="$(batch nofile.json)"; STATUS=$?
check "wrong file: no file exits 2" "$( [ "$STATUS" -eq 2 ] && has 'no "file"' && echo 0 || echo 1)"
check "wrong file: no test ran" "$( [ "$(runs)" -eq 0 ] && echo 0 || echo 1 )"
OUT="$(batch all.json --verbos)"; STATUS=$?
check "usage: an unknown flag exits 2" "$( [ "$STATUS" -eq 2 ] && has 'unknown: --verbos' && echo 0 || echo 1)"

# ---- 7. --verbose prints mutate-check.sh's output
reset; write one.json "$COVERED"
OUT="$(batch one.json --verbose)"; STATUS=$?
check "verbose: shows mutate-check.sh's output" "$( [ "$STATUS" -eq 0 ] && has '--- mutation applied to guard.php ---' && echo 0 || echo 1)"

# ---- 8. a file left changed after an entry: written back, the batch stops
reset; write leak.json "$COVERED" "$BLOCK"
OUT="$(MUTATE_BATCH_CHECK="$PWD/leaky-check.sh" python3 -B "$SCRIPT" leak.json 2>&1)"; STATUS=$?
check "leak: exits 2" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
check "leak: says it wrote the file back" "$(has 'wrote back the copy taken before it. Stopping.' && echo 0 || echo 1)"
check "leak: the file is as before" "$(clean_tree && echo 0 || echo 1)"
check "leak: no entry after it runs" "$( [ "$(grep -c . leaks.txt)" -eq 1 ] && echo 0 || echo 1 )"

# ---- 9. a Ctrl-C that reaches the batch between two entries: no other starts
reset; write late.json "$COVERED" "$BLOCK"
OUT="$(MUTATE_BATCH_CHECK="$PWD/late-signal-check.sh" python3 -B "$SCRIPT" late.json 2>&1)"; STATUS=$?
check "late signal: exits 130" "$( [ "$STATUS" -eq 130 ] && echo 0 || echo 1 )"
check "late signal: the finished entry keeps its verdict" "$(has 'CAUGHT      capability' && echo 0 || echo 1)"
check "late signal: the next entry does not start" "$( [ "$(grep -c . late.txt)" -eq 1 ] && echo 0 || echo 1 )"

# ---- 10. Ctrl-C to the process group (as a terminal sends it): mutate-check.sh
#      restores the file, the batch waits for it and stops
reset
printf '{"file": "guard.php", "test_cmd": "./slow.sh", "mutations": [%s, %s]}\n' "$COVERED" "$BLOCK" > slow.json
python3 -c 'import os, sys; os.setpgid(0, 0); os.execvp(sys.argv[1], sys.argv[1:])' \
	python3 -B "$SCRIPT" slow.json > ctrlc.out 2>&1 &
PID=$!
for _ in $(seq 1 100); do [ -f started.txt ] && break; sleep 0.1; done
if [ -f started.txt ]; then
	kill -INT -- "-$PID" 2>/dev/null
	wait "$PID"; STATUS=$?
	OUT="$(cat ctrlc.out)"
	check "ctrl-c: exits 130" "$( [ "$STATUS" -eq 130 ] && echo 0 || echo 1 )"
	check "ctrl-c: says it stopped the running entry" "$(has 'STOPPED     capability: interrupted (the file is as before)' && echo 0 || echo 1)"
	check "ctrl-c: the file is restored" "$(clean_tree && echo 0 || echo 1)"
	check "ctrl-c: the next entry does not start" "$( [ "$(grep -c . started.txt)" -eq 1 ] && echo 0 || echo 1 )"
else
	kill -KILL -- "-$PID" 2>/dev/null
	bad "ctrl-c: the slow entry did not start"
fi

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
