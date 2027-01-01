#!/usr/bin/env bash
# Scenario tests for mutate-check.sh using a throwaway git repo and a fake
# test runner (no network, no real test suite).
# Usage: bash test-mutate-check.sh [path/to/mutate-check.sh]
# The PHP fixtures hold a literal $ids / $a, not a shell variable.
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/mutate-check.sh}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
check() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1"; fi }
# For a scenario in which the test changes the file's mode and the restore leaves
# it so: BusyBox cp makes the file anew, with the mode of the copy, and there is
# no such scene to test. Decided by trying it, not by the name of the system.
printf 'a\n' > "$W/cp-from"; printf 'b\n' > "$W/cp-to"; chmod 644 "$W/cp-from"; chmod 755 "$W/cp-to"
cp -- "$W/cp-from" "$W/cp-to"
if [ -x "$W/cp-to" ]; then CP_KEEPS_MODE=1; else CP_KEEPS_MODE=0; fi
check_mode() { if [ "$CP_KEEPS_MODE" -eq 1 ]; then check "$@"; else echo "  skip - $1 (cp here gives the file the mode of the copy back)"; fi; }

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

# ---- fixture: a repo with a "guard" and a fake runner that only fails when
#      the guard is gone.
git init -q "$W/repo"
cd "$W/repo" || exit 2
git config user.email t@example.com
git config user.name tester

cat > guard.php <<'EOF'
<?php
function visible( $ids ) {
	return array_filter( $ids, 'current_user_can' );
}
EOF

# Fails (exit 1) when the guard line is missing — i.e. a covered guard.
cat > runner.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	echo "OK (3 tests, 5 assertions)"
	exit 0
fi
echo "There was 1 failure:"
echo ""
echo "1) Test_Guard::test_hides_invisible_items"
echo "Failed asserting that two arrays are identical."
exit 1
EOF
chmod +x runner.sh

# A runner that never notices anything — i.e. an uncovered guard.
cat > blind.sh <<'EOF'
#!/usr/bin/env bash
echo "OK (3 tests, 5 assertions)"
exit 0
EOF
chmod +x blind.sh

git add . && git commit -q -m init
ORIGINAL="$(cat guard.php)"

clean_tree() { git diff --quiet -- guard.php; }

echo "mutate-check.sh"

# ---- 1. a covered guard: mutation caught, file restored
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh \
	--delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "caught: exits 0 when the mutation breaks a test" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "caught: says CAUGHT" "$(grep -q 'CAUGHT' <<<"$OUT" && echo 0 || echo 1)"
check "caught: restores the file" "$(clean_tree && echo 0 || echo 1)"
check "caught: content is byte-identical" "$( [ "$(cat guard.php)" = "$ORIGINAL" ] && echo 0 || echo 1 )"

# ---- 2. an uncovered guard: mutation not caught, file still restored
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./blind.sh \
	--delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "uncovered: exits 1 when the tests pass anyway" "$( [ "$STATUS" -eq 1 ] && echo 0 || echo 1 )"
check "uncovered: says NOT CAUGHT" "$(grep -q 'NOT CAUGHT' <<<"$OUT" && echo 0 || echo 1)"
check "uncovered: restores the file" "$(clean_tree && echo 0 || echo 1)"

# ---- 3. a no-op mutation is refused (would otherwise read as "covered")
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh \
	--delete-matching 'this_pattern_matches_nothing' 2>&1)"
STATUS=$?
check "no-op: exits 2" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
check "no-op: explains that nothing changed" "$(grep -q 'changed nothing' <<<"$OUT" && echo 0 || echo 1)"
check "no-op: leaves the file alone" "$(clean_tree && echo 0 || echo 1)"

# ---- 4. --expect matches the failing test name
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh \
	--expect 'test_hides_invisible_items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "expect: exits 0 when the named test fails" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"

# ---- 5. --expect naming a test that did not fail
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh \
	--expect 'test_some_other_thing' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "expect: exits 1 when a different test failed" "$( [ "$STATUS" -eq 1 ] && echo 0 || echo 1 )"
check "expect: says which expectation missed" "$(grep -q 'NOT CAUGHT BY THE NAMED TEST' <<<"$OUT" && echo 0 || echo 1)"

# ---- 6. a dirty file is refused (restore could not be verified)
echo "// scratch" >> guard.php
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh \
	--delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "dirty: exits 2" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
check "dirty: mentions uncommitted changes" "$(grep -q 'uncommitted changes' <<<"$OUT" && echo 0 || echo 1)"
check "dirty: points at --allow-dirty" "$(grep -q -- '--allow-dirty' <<<"$OUT" && echo 0 || echo 1)"

# ---- 6b. --allow-dirty: a fix that is not committed yet (waiting at a
#      confirmation gate) can be checked; the uncommitted change survives
DIRTY="$(cat guard.php)"
same_as_dirty() { [ "$(cat guard.php)" = "$DIRTY" ]; }
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --allow-dirty \
	--expect 'test_hides_invisible_items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "allow-dirty: exits 0 when caught" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "allow-dirty: says CAUGHT" "$(grep -q 'CAUGHT' <<<"$OUT" && echo 0 || echo 1)"
check "allow-dirty: restores the uncommitted content byte-for-byte" "$(same_as_dirty && echo 0 || echo 1)"
check "allow-dirty: the uncommitted change is still uncommitted" "$(clean_tree && echo 1 || echo 0)"
check "allow-dirty: prints where the pre-run copy is, as the only way back" "$(grep -qF -e 'pre-run copy of guard.php is ' <<<"$OUT" && grep -qF -e '(the only way back if this run is killed hard)' <<<"$OUT" && echo 0 || echo 1)"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./blind.sh --allow-dirty \
	--delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "allow-dirty: exits 1 when not caught" "$( [ "$STATUS" -eq 1 ] && echo 0 || echo 1 )"
check "allow-dirty: restored after a miss too" "$(same_as_dirty && echo 0 || echo 1)"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --allow-dirty \
	--delete-matching 'this_pattern_matches_nothing' 2>&1)"
STATUS=$?
check "allow-dirty: a no-op mutation is still refused" "$( [ "$STATUS" -eq 2 ] && grep -q 'changed nothing' <<<"$OUT" && echo 0 || echo 1)"
OUT="$(bash "$SCRIPT" --file guard.php --dry-run --allow-dirty \
	--replace "'current_user_can'" "'__return_true'" 2>&1)"
STATUS=$?
check "allow-dirty dry-run: shows the mutation" "$( [ "$STATUS" -eq 0 ] && grep -q '^+.*__return_true' <<<"$OUT" && echo 0 || echo 1)"
check "allow-dirty dry-run: does not show the uncommitted change as part of it" "$(grep -qE '^[-+]// scratch' <<<"$OUT" && echo 1 || echo 0)"
check "allow-dirty dry-run: restores" "$(same_as_dirty && echo 0 || echo 1)"
printf '#!/usr/bin/env bash\nexit 143\n' > killed.sh && chmod +x killed.sh
bash "$SCRIPT" --file guard.php --test-cmd ./killed.sh --allow-dirty --quiet \
	--delete-matching 'current_user_can' >/dev/null 2>&1
check "allow-dirty: restores after an interrupted runner" "$(same_as_dirty && echo 0 || echo 1)"
git checkout -q -- guard.php
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --allow-dirty \
	--delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "allow-dirty on a clean file: works as usual" "$( [ "$STATUS" -eq 0 ] && clean_tree && echo 0 || echo 1)"

# ---- 7. --replace and --dry-run
OUT="$(bash "$SCRIPT" --file guard.php --dry-run \
	--replace "'current_user_can'" "'__return_true'" 2>&1)"
STATUS=$?
check "dry-run: exits 0" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "dry-run: shows the diff" "$(grep -q '__return_true' <<<"$OUT" && echo 0 || echo 1)"
check "dry-run: restores without running tests" "$(clean_tree && echo 0 || echo 1)"

# ---- 8. --replace-file for a multi-line body
printf 'function visible( $ids ) {\n\treturn array_filter( $ids, '"'"'current_user_can'"'"' );\n}\n' > "$W/old.txt"
printf 'function visible( $ids ) {\n\treturn $ids;\n}\n' > "$W/new.txt"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh \
	--replace-file "$W/old.txt" "$W/new.txt" 2>&1)"
STATUS=$?
check "replace-file: exits 0 (caught)" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "replace-file: restores the file" "$(clean_tree && echo 0 || echo 1)"

# ---- 9. restores even when the runner is killed mid-way
cat > slow.sh <<'EOF'
#!/usr/bin/env bash
exit 143
EOF
chmod +x slow.sh
bash "$SCRIPT" --file guard.php --test-cmd ./slow.sh --quiet \
	--delete-matching 'current_user_can' >/dev/null 2>&1
check "interrupted runner: still restores" "$(clean_tree && echo 0 || echo 1)"

# ---- 10. rejects two mutations at once
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh \
	--delete-matching 'a' --replace 'b' 'c' 2>&1)"
STATUS=$?
check "two mutations: exits 2" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"

# ---- 11. --expect reads Vitest and Jest failure headers too
cat > vitest.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	echo " Test Files  1 passed (1)"
	exit 0
fi
echo " ❯ assets/src/Guard.test.tsx (3 tests | 1 failed) 40ms"
echo "     ✓ shows visible items 5ms"
echo "     × hides invisible items 12ms"
echo " FAIL  assets/src/Guard.test.tsx > Guard > hides invisible items"
echo "      Tests  1 failed | 2 passed (3)"
exit 1
EOF
cat > jest.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
echo "  Guard"
echo "    ✓ shows visible items (3 ms)"
echo "    ✕ hides invisible items (5 ms)"
echo "  ● Guard › hides invisible items"
exit 1
EOF
chmod +x vitest.sh jest.sh
for runner in vitest jest; do
	OUT="$(bash "$SCRIPT" --file guard.php --test-cmd "./$runner.sh" \
		--expect 'hides invisible items' --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "$runner: --expect matches the failing test" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
	OUT="$(bash "$SCRIPT" --file guard.php --test-cmd "./$runner.sh" \
		--expect 'shows visible items' --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "$runner: --expect ignores a test that passed" "$( [ "$STATUS" -eq 1 ] && echo 0 || echo 1 )"
done
check "vitest/jest: file restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 11b. Jest prints a per-file "FAIL <path>" summary line that names no test.
#      It must not count as a failing test (with --only it read as "another test
#      failed", NOT CAUGHT CLEANLY, although only the named test had failed).
#      Vitest's " FAIL  file > suite > name" does name a test and still counts.
cat > jest-real.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	echo "PASS src/Guard.test.ts"
	exit 0
fi
echo "FAIL src/Guard.test.ts"
echo "  Guard"
echo "    ✓ shows visible items (3 ms)"
echo "    ✕ hides invisible items (5 ms)"
echo ""
echo "  ● Guard › hides invisible items"
echo ""
echo "Tests:       1 failed, 1 passed, 2 total"
exit 1
EOF
cat > vitest-wide.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
echo " FAIL  assets/src/Guard.test.tsx > Guard > hides invisible items"
echo " FAIL  assets/src/Guard.test.tsx > Guard > counts items"
exit 1
EOF
chmod +x jest-real.sh vitest-wide.sh
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./jest-real.sh --only \
	--expect 'hides invisible items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "jest FAIL line: --only is CAUGHT when only the named test failed" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT' <<<"$OUT" && echo 0 || echo 1 )"
check "jest FAIL line: not listed as a failing test" "$(grep -q '^FAIL src/Guard.test.ts' <<<"$OUT" && echo 1 || echo 0)"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./jest-real.sh \
	--expect 'hides invisible items' --delete-matching 'current_user_can' 2>&1)"
check "jest FAIL line: no WARNING about other failing tests" "$(grep -q 'WARNING' <<<"$OUT" && echo 1 || echo 0)"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./vitest-wide.sh --only \
	--expect 'hides invisible items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "vitest FAIL > name: another failing test still makes --only fail" "$( [ "$STATUS" -eq 1 ] && grep -q 'NOT CAUGHT CLEANLY' <<<"$OUT" && echo 0 || echo 1 )"
check "jest/vitest FAIL lines: file restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 12. a mutation that breaks the code (fatal / parse error) is BROKEN,
#      even though the named test is among the failures
cat > fatal.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
echo "There were 2 errors:"
echo ""
echo "1) Test_Guard::test_hides_invisible_items"
echo 'Error: Class "OverwritePolicy" not found'
echo "2) Test_Guard::test_shows_visible_items"
echo 'Error: Class "OverwritePolicy" not found'
exit 2
EOF
chmod +x fatal.sh
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./fatal.sh \
	--expect 'test_hides_invisible_items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "broken: exits 1 when the code itself broke" "$( [ "$STATUS" -eq 1 ] && echo 0 || echo 1 )"
check "broken: says BROKEN and quotes the error" "$(grep -q 'BROKEN' <<<"$OUT" && grep -q 'not found' <<<"$OUT" && echo 0 || echo 1)"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./fatal.sh --allow-errors \
	--expect 'test_hides_invisible_items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "broken: --allow-errors accepts it" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"

# ---- 13. other tests failing too: a warning by default, a failure with --only
cat > wide.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
echo "1) Test_Guard::test_hides_invisible_items"
echo "Failed asserting that two arrays are identical."
echo "2) Test_Guard::test_counts_items"
echo "Failed asserting that 2 is identical to 3."
exit 1
EOF
chmod +x wide.sh
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./wide.sh \
	--expect 'test_hides_invisible_items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "others: still caught by default" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "others: warns about the other failure" "$(grep -q 'WARNING: 1 other failing test' <<<"$OUT" && echo 0 || echo 1)"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./wide.sh --only \
	--expect 'test_hides_invisible_items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "--only: exits 1 when other tests failed" "$( [ "$STATUS" -eq 1 ] && echo 0 || echo 1 )"
check "--only: says NOT CAUGHT CLEANLY" "$(grep -q 'NOT CAUGHT CLEANLY' <<<"$OUT" && echo 0 || echo 1)"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./wide.sh --only \
	--expect 'test_hides_invisible_items|test_counts_items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "--only: exits 0 when every failure is expected" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --only \
	--delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "--only: without --expect is a setup error" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh \
	--expect 'test_hides_invisible_items' --delete-matching 'current_user_can' 2>&1)"
check "clean catch: no warning" "$(grep -q 'WARNING' <<<"$OUT" && echo 1 || echo 0)"
check "broken/others: file restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 14. --help prints the whole leading comment block
OUT="$(bash "$SCRIPT" --help 2>&1)"
STATUS=$?
check "help: exits 0" "$( [ "$STATUS" -eq 0 ] && echo 0 || echo 1 )"
check "help: lists --allow-dirty" "$(grep -q -- '--allow-dirty' <<<"$OUT" && echo 0 || echo 1)"
check "help: ends with the exit codes, not the code" "$(grep -q 'setup error' <<<"$(tail -1 <<<"$OUT")" && ! grep -q 'pipefail' <<<"$OUT" && echo 0 || echo 1)"

# ---- 15. --expect and --failure-line that start with "-" are patterns, not
#      grep options. Unguarded, grep failed (exit 2) and the failure read as
#      "no match": the named test was NOT CAUGHT BY THE NAMED TEST, --only and
#      the WARNING missed the other failures, and a failure line like Go's
#      "--- FAIL:" collected nothing (issue #22).
#      dash.sh prints failures the way this repo's test-*.sh do ("  FAIL - <name>",
#      and names that start with "--"); gotest.sh the way `go test -v` does.
cat > dash.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	echo "  ok   - -- hides invisible items"
	exit 0
fi
echo "  ok   - shows visible items"
echo "  FAIL - -- hides invisible items"
echo "  FAIL - --only: counts items"
exit 1
EOF
cat > gotest.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	echo "ok  	example.com/guard	0.01s"
	exit 0
fi
echo "=== RUN   TestShowsVisibleItems"
echo "--- PASS: TestShowsVisibleItems (0.00s)"
echo "=== RUN   TestHidesInvisibleItems"
echo "--- FAIL: TestHidesInvisibleItems (0.00s)"
echo "FAIL"
exit 1
EOF
chmod +x dash.sh gotest.sh
no_grep_error() { ! grep -q '^grep:' <<<"$OUT"; }
DASH=(--file guard.php --test-cmd ./dash.sh --failure-line '^  FAIL - ' --delete-matching 'current_user_can')
OUT="$(bash "$SCRIPT" "${DASH[@]}" --expect '-- hides invisible items' 2>&1)"
STATUS=$?
check "dash expect: the named test is CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT: a failing test matches' <<<"$OUT" && echo 0 || echo 1 )"
check "dash expect: warns about the other failing test" "$(grep -q 'WARNING: 1 other failing test' <<<"$OUT" && echo 0 || echo 1)"
check "dash expect: grep says nothing about options" "$(no_grep_error && echo 0 || echo 1)"
OUT="$(bash "$SCRIPT" "${DASH[@]}" --only --expect '-- hides invisible items' 2>&1)"
STATUS=$?
check "dash expect with --only: the other failure makes it NOT CAUGHT CLEANLY" "$( [ "$STATUS" -eq 1 ] && grep -q '^NOT CAUGHT CLEANLY' <<<"$OUT" && echo 0 || echo 1 )"
OUT="$(bash "$SCRIPT" "${DASH[@]}" --only --expect '-- hides invisible items|--only: counts items' 2>&1)"
STATUS=$?
check "dash expect with --only: CAUGHT when both failures are named" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT' <<<"$OUT" && no_grep_error && echo 0 || echo 1 )"
GO=(--file guard.php --test-cmd ./gotest.sh --failure-line '--- FAIL: ' --delete-matching 'current_user_can')
OUT="$(bash "$SCRIPT" "${GO[@]}" --expect 'TestHidesInvisibleItems' 2>&1)"
STATUS=$?
check "dash failure-line: the Go failure is collected and CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT' <<<"$OUT" && grep -qF -e '--- FAIL: TestHidesInvisibleItems' <<<"$OUT" && echo 0 || echo 1 )"
OUT="$(bash "$SCRIPT" "${GO[@]}" --expect 'TestShowsVisibleItems' 2>&1)"
STATUS=$?
check "dash failure-line: a test that passed is not a failure" "$( [ "$STATUS" -eq 1 ] && grep -q '^NOT CAUGHT BY THE NAMED TEST' <<<"$OUT" && no_grep_error && echo 0 || echo 1 )"
check "dash patterns: file restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 16. a --file that starts with "-" is a file, not an option. Unguarded,
#      basename and cp read it as one: the run went on without a copy, mutated
#      the file and could not put it back — RESTORE FAILED, the file left
#      mutated (issue #26). Only --file gets the bare name; the fixture says
#      ./-guard.php, so its own commands cannot misread it.
cp guard.php ./-guard.php
git add -- ./-guard.php && git commit -q -m dash-file
cat > dashfile.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" ./-guard.php; then
	echo "OK (3 tests, 5 assertions)"
	exit 0
fi
echo "1) Test_Guard::test_hides_invisible_items"
exit 1
EOF
chmod +x dashfile.sh
dash_clean() { git diff --quiet -- ./-guard.php; }
no_option_error() { ! grep -qE 'illegal option|invalid option|unrecognized option' <<<"$OUT"; }
OUT="$(bash "$SCRIPT" --file -guard.php --test-cmd ./dashfile.sh \
	--expect 'test_hides_invisible_items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "dash file: the named test is CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT: a failing test matches' <<<"$OUT" && echo 0 || echo 1 )"
check "dash file: restored" "$(dash_clean && echo 0 || echo 1)"
check "dash file: no command read it as an option" "$(no_option_error && echo 0 || echo 1)"
# --allow-dirty compares with the copy through diff, the one command left that
# reads the file outside git. A diff that fails does not change the verdict,
# so its output is what is checked.
git checkout -q -- ./-guard.php
echo "// scratch" >> ./-guard.php
cp ./-guard.php "$W/dash-dirty"
dash_as_dirty() { cmp -s "$W/dash-dirty" ./-guard.php; }
OUT="$(bash "$SCRIPT" --file -guard.php --test-cmd ./dashfile.sh --allow-dirty \
	--expect 'test_hides_invisible_items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "dash file allow-dirty: CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT' <<<"$OUT" && echo 0 || echo 1 )"
check "dash file allow-dirty: the uncommitted content is kept byte-for-byte" "$(dash_as_dirty && echo 0 || echo 1)"
check "dash file allow-dirty: the summary counts the changed line" "$(grep -qF -e ' -guard.php | 1 lines changed' <<<"$OUT" && echo 0 || echo 1)"
check "dash file allow-dirty: no command read it as an option" "$(no_option_error && echo 0 || echo 1)"
OUT="$(bash "$SCRIPT" --file -guard.php --dry-run --allow-dirty \
	--replace "'current_user_can'" "'__return_true'" 2>&1)"
STATUS=$?
check "dash file allow-dirty dry-run: shows both sides of the mutation" "$( [ "$STATUS" -eq 0 ] && grep -q "^-.*'current_user_can'" <<<"$OUT" && grep -q '^+.*__return_true' <<<"$OUT" && echo 0 || echo 1 )"
check "dash file allow-dirty dry-run: restored" "$(dash_as_dirty && echo 0 || echo 1)"
git checkout -q -- ./-guard.php

# ---- 17. no copy, no run: when the copy before the mutation cannot be taken,
#      it stops with the file untouched. Unguarded, it mutated the file anyway,
#      ran the tests, and left the file mutated when the restore failed too.
#      A cp that always fails stands in for any reason the copy may fail, and a
#      mktemp that makes a known directory shows whether the work directory is
#      left behind (macOS mktemp -d ignores TMPDIR).
mkdir -p "$W/nocp"
printf '#!/bin/sh\necho "cp: stand-in failure" >&2\nexit 1\n' > "$W/nocp/cp"
cat > "$W/nocp/mktemp" <<EOF
#!/bin/sh
mkdir "$W/work17" && echo "$W/work17"
EOF
chmod +x "$W/nocp/cp" "$W/nocp/mktemp"
OUT="$(PATH="$W/nocp:$PATH" bash "$SCRIPT" --file guard.php \
	--test-cmd "echo run >> '$W/runs17.txt'; ./runner.sh" --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "no copy: exits 2" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
check "no copy: says nothing was changed" "$(grep -q 'nothing was changed' <<<"$OUT" && echo 0 || echo 1)"
check "no copy: the file is untouched" "$(clean_tree && [ "$(cat guard.php)" = "$ORIGINAL" ] && echo 0 || echo 1)"
check "no copy: the tests never ran" "$( [ ! -e "$W/runs17.txt" ] && echo 0 || echo 1 )"
check "no copy: leaves no work directory behind" "$( [ ! -e "$W/work17" ] && echo 0 || echo 1 )"
git checkout -q -- guard.php
# A cp that reports success but copies nothing: the copy is compared with the
# file before anything is mutated, not trusted on cp's word.
mkdir -p "$W/fakecp"
printf '#!/bin/sh\nexit 0\n' > "$W/fakecp/cp"
chmod +x "$W/fakecp/cp"
OUT="$(PATH="$W/fakecp:$PATH" bash "$SCRIPT" --file guard.php \
	--test-cmd "echo run >> '$W/runs17b.txt'; ./runner.sh" --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "copy that does not match: exits 2 saying nothing was changed" "$( [ "$STATUS" -eq 2 ] && grep -q 'nothing was changed' <<<"$OUT" && echo 0 || echo 1 )"
check "copy that does not match: the file is untouched and the tests never ran" "$(clean_tree && [ ! -e "$W/runs17b.txt" ] && echo 0 || echo 1)"
git checkout -q -- guard.php

# ---- 18. a file named out.txt, the name of the runner's output: the pre-run
#      copy and the output shared a path. The output replaced the copy, the
#      restore wrote it over the file, and with --allow-dirty the run still
#      read "byte-identical" and CAUGHT — the uncommitted change lost. Without
#      --allow-dirty, git caught the difference: RESTORE FAILED.
printf 'keep current_user_can\n' > out.txt
git add -- out.txt && git commit -q -m out-file
OUT_CMD='echo "1) Test_Out::test_keeps"; exit 1'
OUT="$(bash "$SCRIPT" --file out.txt --test-cmd "$OUT_CMD" --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "out.txt: CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT' <<<"$OUT" && echo 0 || echo 1 )"
check "out.txt: restored" "$(git diff --quiet -- out.txt && echo 0 || echo 1)"
git checkout -q -- out.txt
echo "// uncommitted" >> out.txt
cp out.txt "$W/out-dirty"
OUT="$(bash "$SCRIPT" --file out.txt --allow-dirty --test-cmd "$OUT_CMD" --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "out.txt allow-dirty: CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT' <<<"$OUT" && echo 0 || echo 1 )"
check "out.txt allow-dirty: the uncommitted content is kept byte-for-byte" "$(cmp -s "$W/out-dirty" out.txt && echo 0 || echo 1)"
git checkout -q -- out.txt

# ---- 19. a restore that fails keeps the pre-run copy and names it. Unguarded,
#      the EXIT trap deleted the work directory with the copy in it: the message
#      said to recover by hand, --allow-dirty had printed the copy as "the only
#      way back", and it was gone — the uncommitted change lost (issue #29).
#      A cp that hands its first call (the pre-run copy) to the real cp and fails
#      from the second (the restore) stands in for any reason the restore may
#      fail; a mktemp that makes a known directory shows what is left behind.
REAL_CP="$(command -v cp)"
mkdir -p "$W/badcp" "$W/mk19"
cat > "$W/badcp/cp" <<EOF
#!/bin/sh
n=\$(cat "$W/cp-calls" 2>/dev/null || echo 0)
n=\$((n + 1))
echo "\$n" > "$W/cp-calls"
[ "\$n" -eq 1 ] && exec "$REAL_CP" "\$@"
echo "cp: stand-in failure" >&2
exit 1
EOF
cat > "$W/mk19/mktemp" <<EOF
#!/bin/sh
mkdir "$W/work19" && echo "$W/work19"
EOF
cp "$W/mk19/mktemp" "$W/badcp/mktemp"
chmod +x "$W/badcp/cp" "$W/badcp/mktemp" "$W/mk19/mktemp"
KEPT="$W/work19/pre-run/guard.php"
reset19() { rm -rf "$W/work19" "$W/cp-calls"; git checkout -q -- guard.php; }
failing_cp() { PATH="$W/badcp:$PATH" python3 "$W/start.py" bash "$SCRIPT" "$@" 2>&1; }
restore_failed_once() { [ "$(grep -c 'RESTORE FAILED' <<<"$OUT")" -eq 1 ]; }
# Collected first, then matched: under pipefail, `grep | grep -q` can read a
# match as a miss (grep -q closes the pipe on its first match).
names_copy() {
	local lines
	lines="$(grep -F -e 'RESTORE FAILED' <<<"$OUT")"
	grep -qF -e "kept at $KEPT" <<<"$lines"
}
kept_as_before() { cmp -s "$W/before19" "$KEPT"; }
cp guard.php "$W/before19"
OUT="$(failing_cp --file guard.php --test-cmd ./runner.sh --delete-matching 'current_user_can')"
STATUS=$?
check "restore failed: exits 2" "$( [ "$STATUS" -eq 2 ] && echo 0 || echo 1 )"
check "restore failed: the stand-in did stop the restore" "$(clean_tree && echo 1 || echo 0)"
check "restore failed: says RESTORE FAILED once, naming the kept copy" "$(restore_failed_once && names_copy && echo 0 || echo 1)"
check "restore failed: the copy is kept, as the file was before the run" "$(kept_as_before && echo 0 || echo 1)"
reset19
echo "// uncommitted" >> guard.php
cp guard.php "$W/before19"
OUT="$(failing_cp --file guard.php --allow-dirty --test-cmd ./runner.sh --delete-matching 'current_user_can')"
STATUS=$?
check "restore failed allow-dirty: exits 2 naming the kept copy" "$( [ "$STATUS" -eq 2 ] && names_copy && echo 0 || echo 1 )"
check "restore failed allow-dirty: the copy holds the uncommitted content byte-for-byte" "$(kept_as_before && echo 0 || echo 1)"
reset19
cp guard.php "$W/before19"
OUT="$(failing_cp --file guard.php --dry-run --replace "'current_user_can'" "'__return_true'")"
STATUS=$?
check "restore failed dry-run: exits 2, says it once, naming the kept copy" "$( [ "$STATUS" -eq 2 ] && restore_failed_once && names_copy && echo 0 || echo 1 )"
check "restore failed dry-run: the copy is kept" "$(kept_as_before && echo 0 || echo 1)"
reset19
# Stopped by TERM: the trap restores and exits, and the EXIT trap runs cleanup
# again. Said twice, the second time after the first had already decided.
# shellcheck disable=SC2016  # $PPID is for the runner's shell
OUT="$(failing_cp --file guard.php --test-cmd 'kill -TERM $PPID; exit 1' --delete-matching 'current_user_can')"
STATUS=$?
check "restore failed on TERM: exits 2, says it once, naming the kept copy" "$( [ "$STATUS" -eq 2 ] && restore_failed_once && names_copy && echo 0 || echo 1 )"
check "restore failed on TERM: the copy is kept" "$(kept_as_before && echo 0 || echo 1)"
reset19
# A second signal while the restore runs (Ctrl-C pressed twice is INT): the
# restoring cp sends it and fails. Unguarded, bash 5 ran the trap again, which
# returned at once and exited before the first cleanup had said where the copy is.
for sig in TERM INT HUP; do
	mkdir -p "$W/sigcp-$sig"
	sed "s/^echo \"cp: stand-in failure\"/kill -$sig \$PPID; &/" "$W/badcp/cp" > "$W/sigcp-$sig/cp"
	cp "$W/mk19/mktemp" "$W/sigcp-$sig/mktemp"
	chmod +x "$W/sigcp-$sig/cp" "$W/sigcp-$sig/mktemp"
	OUT="$(PATH="$W/sigcp-$sig:$PATH" python3 "$W/start.py" bash "$SCRIPT" --file guard.php --test-cmd "kill -$sig \$PPID; exit 1" \
		--delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "second $sig during the restore: exits 2, says it once, naming the kept copy" "$( [ "$STATUS" -eq 2 ] && restore_failed_once && names_copy && kept_as_before && echo 0 || echo 1 )"
	reset19
done
# A signal while cleanup runs on the EXIT trap (the run ended without one, the
# restore failed): cleanup itself ignores it. The signal traps' own ignoring
# does not cover this path; unguarded, the trap ran, returned from cleanup at
# once and exited before the line naming the copy. The restore runs once, so
# the signal comes from a cmp stand-in: the second cmp after the failed restore
# is cleanup's (the first is the check just after the restore).
REAL_CMP="$(command -v cmp)"
for sig in TERM INT HUP; do
	mkdir -p "$W/exitcmp-$sig"
	sed "s|^echo \"cp: stand-in failure\"|touch \"$W/restore-failed\"; &|" "$W/badcp/cp" > "$W/exitcmp-$sig/cp"
	cat > "$W/exitcmp-$sig/cmp" <<EOF
#!/bin/sh
if [ -e "$W/restore-failed" ]; then
	n=\$(cat "$W/cmp-calls" 2>/dev/null || echo 0)
	n=\$((n + 1))
	echo "\$n" > "$W/cmp-calls"
	[ "\$n" -eq 2 ] && kill -$sig \$PPID
fi
exec "$REAL_CMP" "\$@"
EOF
	cp "$W/mk19/mktemp" "$W/exitcmp-$sig/mktemp"
	chmod +x "$W/exitcmp-$sig/cp" "$W/exitcmp-$sig/cmp" "$W/exitcmp-$sig/mktemp"
	OUT="$(PATH="$W/exitcmp-$sig:$PATH" python3 "$W/start.py" bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh \
		--delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "$sig while cleanup runs on exit: exits 2, says it once, naming the kept copy" "$( [ "$STATUS" -eq 2 ] && restore_failed_once && names_copy && kept_as_before && ! grep -q 'stopped by SIG' <<<"$OUT" && echo 0 || echo 1 )"
	rm -f "$W/restore-failed" "$W/cmp-calls"
	reset19
done
# Removed from the index by the test: the work tree matches the index (the
# file is untracked now), so only `git diff --cached` sees the staged removal.
# It used to say "working tree clean" and give the verdict.
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file guard.php --test-cmd 'git rm -q --cached guard.php; exit 1' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "removed from the index by the test: exits 2, says the bytes are back but git reports a change, no verdict" "$( [ "$STATUS" -eq 2 ] && grep -qxF -e 'mutate-check.sh: RESTORE FAILED — the bytes of guard.php are back, but git diff still reports it changed (its mode? the index?): see git status -- guard.php. The pre-run copy held the same bytes and was removed.' <<<"$OUT" && ! grep -q 'CAUGHT' <<<"$OUT" && [ ! -e "$W/work19" ] && echo 0 || echo 1 )"
git reset -q -- guard.php
reset19
# The restoring cp dies of a signal in the middle of its write. A Ctrl-C goes to
# the whole process group, so the script gets it too: its trap has to copy
# again. It found the restore already "done", and left the file mutated (issue
# #98). A cp that dies alone (KILL here) is tried again, and the verdict stands.
for sig in TERM INT HUP KILL; do
	mkdir -p "$W/dyingcp-$sig"
	{
		sed '/^\[ "\$n" -eq 1 \]/,$d' "$W/badcp/cp"
		printf '[ "$n" -eq 2 ] || exec "%s" "$@"\n' "$REAL_CP"
		printf 'printf partial > "$3"\n'
		[ "$sig" = KILL ] || printf 'kill -%s $PPID\n' "$sig"
		printf 'kill -%s $$\nsleep 5\n' "$sig"
	} > "$W/dyingcp-$sig/cp"
	cp "$W/mk19/mktemp" "$W/dyingcp-$sig/mktemp"
	chmod +x "$W/dyingcp-$sig/cp" "$W/dyingcp-$sig/mktemp"
	OUT="$(PATH="$W/dyingcp-$sig:$PATH" python3 "$W/start.py" bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh \
		--delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	restored_again() { clean_tree && kept_nothing && [ "$(cat "$W/cp-calls")" -eq 3 ] && ! grep -q 'RESTORE FAILED' <<<"$OUT"; }
	kept_nothing() { [ ! -e "$W/work19" ]; }
	if [ "$sig" = KILL ]; then
		check "the restoring cp dies alone: copied again, CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT' <<<"$OUT" && restored_again && echo 0 || echo 1 )"
	else
		check "the restoring cp dies of the SIG$sig that stops the run: copied again, exit 2" "$( [ "$STATUS" -eq 2 ] && grep -qxF -e "mutate-check.sh: stopped by SIG$sig; nothing was concluded." <<<"$OUT" && restored_again && echo 0 || echo 1 )"
	fi
	reset19
done
# A restore that works still leaves nothing behind, after a verdict or a refusal.
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "restored: CAUGHT, the work directory removed" "$( [ "$STATUS" -eq 0 ] && clean_tree && [ ! -e "$W/work19" ] && echo 0 || echo 1 )"
check "restored: no RESTORE FAILED" "$(grep -q 'RESTORE FAILED' <<<"$OUT" && echo 1 || echo 0)"
rm -rf "$W/work19"
# Stopped by TERM with a cp that works: the trap puts the file back. Scenario 9
# only returns 143 and never sends a signal.
# shellcheck disable=SC2016  # $PPID is for the runner's shell
OUT="$(PATH="$W/mk19:$PATH" python3 "$W/start.py" bash "$SCRIPT" --file guard.php --test-cmd 'kill -TERM $PPID; exit 1' \
	--delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "TERM: exits 2 with the file restored and the work directory removed" "$( [ "$STATUS" -eq 2 ] && clean_tree && [ ! -e "$W/work19" ] && ! grep -q 'RESTORE FAILED' <<<"$OUT" && echo 0 || echo 1 )"
reset19
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --delete-matching 'this_pattern_matches_nothing' 2>&1)"
STATUS=$?
check "refused after the copy: exits 2, the work directory removed" "$( [ "$STATUS" -eq 2 ] && clean_tree && [ ! -e "$W/work19" ] && echo 0 || echo 1 )"
reset19
# The bytes are back and only `git diff --quiet` fails (the test set the exec
# bit): the copy holds nothing the file does not, so it goes, and the line says
# the bytes are back. It used to say "copy it back by hand" and leave the work
# directory behind (issue #33).
cp guard.php "$W/before19"
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file guard.php --test-cmd 'chmod +x guard.php; exit 1' \
	--delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check_mode "mode only: exits 2, says once that the bytes are back" "$( [ "$STATUS" -eq 2 ] && restore_failed_once && grep -qF -e 'RESTORE FAILED — the bytes of guard.php are back, but git diff still reports it changed (its mode? the index?): see git status -- guard.php. The pre-run copy held the same bytes and was removed.' <<<"$OUT" && echo 0 || echo 1 )"
check "mode only: the bytes are as before, the work directory removed" "$(cmp -s "$W/before19" guard.php && [ ! -e "$W/work19" ] && echo 0 || echo 1)"
chmod 644 guard.php
reset19
# A test that stages the mutated file: the bytes are back, but the index holds
# the mutation, so `git diff --quiet` fails the same way. The line says the
# bytes are back and names no git command (`git checkout` would bring the
# staged mutation back). The index is reset before the next scenario.
cp guard.php "$W/before19"
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file guard.php --test-cmd 'git add guard.php; exit 1' \
	--delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "staged only: exits 2, says once that the bytes are back" "$( [ "$STATUS" -eq 2 ] && restore_failed_once && grep -qF -e 'RESTORE FAILED — the bytes of guard.php are back, but git diff still reports it changed (its mode? the index?): see git status -- guard.php. The pre-run copy held the same bytes and was removed.' <<<"$OUT" && echo 0 || echo 1 )"
check "staged only: the bytes are as before, the mutation staged, the work directory removed" "$(cmp -s "$W/before19" guard.php && ! git diff --cached --quiet -- guard.php && [ ! -e "$W/work19" ] && echo 0 || echo 1)"
git reset -q -- guard.php
reset19
check "staged only: unstaged again, the file as committed" "$(clean_tree && git diff --cached --quiet -- guard.php && [ "$(cat guard.php)" = "$ORIGINAL" ] && echo 0 || echo 1)"

# ---- 20. an --expect or --failure-line that grep cannot compile is a setup
#      error, found before anything runs. Unguarded, grep failed (exit 2) on
#      each check of the output and that read as "no match": the tests ran to
#      the end and the verdict was NOT CAUGHT BY THE NAMED TEST (issue #27).
#      runs20.txt counts the runs; dash.sh fails the way scenario 15 shows.
RUNS20="$W/runs20.txt"
for bad in "--expect|hides (" "--failure-line|^  FAIL - ("; do
	opt="${bad%%|*}" pat="${bad#*|}"
	rm -f "$RUNS20"
	OUT="$(bash "$SCRIPT" --file guard.php --test-cmd "echo run >> '$RUNS20'; ./dash.sh" \
		--failure-line '^  FAIL - ' "$opt" "$pat" --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "invalid $opt: exits 2 naming it" "$( [ "$STATUS" -eq 2 ] && grep -qF -e "$opt is not a valid extended regular expression: $pat" <<<"$OUT" && echo 0 || echo 1 )"
	check "invalid $opt: the tests never ran, no verdict" "$( [ ! -e "$RUNS20" ] && ! grep -q 'CAUGHT' <<<"$OUT" && echo 0 || echo 1 )"
	check "invalid $opt: the file is untouched" "$(clean_tree && echo 0 || echo 1)"
	git checkout -q -- guard.php
done

# ---- 21. the line naming the pre-run copy is printed for a clean file too
#      (issue #35): a hard kill leaves the work directory there as well, and
#      only this line names it. It says git has the file too, and names no git
#      command. --quiet drops it for a clean file, not with --allow-dirty (where
#      the copy is the only way back). mk19 makes the work directory known.
prerun_line() { # ENDING [FILE]: the pre-run line for FILE (guard.php), once, ending so
	local lines file="${2:-guard.php}"
	lines="$(grep -F -e 'mutate-check.sh: the pre-run copy of' <<<"$OUT")"
	[ "$lines" = "mutate-check.sh: the pre-run copy of $file is $W/work19/pre-run/$file $1" ]
}
CLEAN_END='(a way back if this run is killed hard; the file was clean, so git has it too)'
DIRTY_END='(the only way back if this run is killed hard)'
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "pre-run line, clean file: printed once, saying git has the file too" "$( [ "$STATUS" -eq 0 ] && prerun_line "$CLEAN_END" && ! grep -q 'git checkout' <<<"$OUT" && echo 0 || echo 1 )"
reset19
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file guard.php --quiet --test-cmd ./runner.sh --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "pre-run line, clean file, --quiet: not printed" "$( [ "$STATUS" -eq 0 ] && ! grep -q 'pre-run copy' <<<"$OUT" && grep -q '^CAUGHT' <<<"$OUT" && echo 0 || echo 1 )"
reset19
echo "// uncommitted" >> guard.php
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file guard.php --quiet --allow-dirty --test-cmd ./runner.sh --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "pre-run line, --allow-dirty --quiet: still printed, as the only way back" "$( [ "$STATUS" -eq 0 ] && prerun_line "$DIRTY_END" && echo 0 || echo 1 )"
reset19
# A file git does not track passes the clean check (git diff does not see it),
# but git has no version of it: it is refused without --allow-dirty (issue #37:
# it was checked against the copy alone and called "working tree clean"). With
# --allow-dirty the copy is the only way back, even with --quiet.
printf 'keep current_user_can\n' > loose.php
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file loose.php --test-cmd 'echo ran > ran21.txt; exit 1' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "a file git does not track: refused without --allow-dirty, before anything runs" "$( [ "$STATUS" -eq 2 ] && grep -qF -e 'mutate-check.sh: loose.php is not tracked by git, so git can neither verify the restore nor bring it back; pass --allow-dirty' <<<"$OUT" && [ ! -e ran21.txt ] && [ "$(cat loose.php)" = 'keep current_user_can' ] && [ ! -e "$W/work19" ] && echo 0 || echo 1 )"
rm -f ran21.txt
reset19
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file loose.php --quiet --allow-dirty --test-cmd 'exit 1' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "a file git does not track, --allow-dirty --quiet: the pre-run line, as the only way back" "$( [ "$STATUS" -eq 0 ] && prerun_line "$DIRTY_END" loose.php && echo 0 || echo 1 )"
reset19
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file loose.php --allow-dirty --test-cmd 'exit 1' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "a file git does not track, --allow-dirty: the only way back, restored byte for byte" "$( [ "$STATUS" -eq 0 ] && prerun_line "$DIRTY_END" loose.php && ! grep -q 'git has it too' <<<"$OUT" && grep -qF -e 'byte-identical to its state before the run' <<<"$OUT" && [ "$(cat loose.php)" = 'keep current_user_can' ] && echo 0 || echo 1 )"
rm -f loose.php
reset19
# The name is read literally: read as a pathspec, "[gu]uard.php" would match the
# tracked guard.php, and the untracked file would pass as tracked and clean.
printf 'keep current_user_can\n' > '[gu]uard.php'
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file '[gu]uard.php' --test-cmd 'exit 1' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "an untracked name that globs a tracked file: refused as not tracked" "$( [ "$STATUS" -eq 2 ] && grep -qF -e 'mutate-check.sh: [gu]uard.php is not tracked by git' <<<"$OUT" && [ "$(cat '[gu]uard.php')" = 'keep current_user_can' ] && echo 0 || echo 1 )"
rm -f '[gu]uard.php'
reset19

# ---- 22. a CRLF file keeps its line ends while the tests run, and a
#      --delete-matching that matches no line in it is refused as a no-op
#      (issue #12: read and written in text mode, every line became LF, so the
#      no-op check saw a change, ran the tests and said NOT CAUGHT). Lines and
#      OLD are matched with their line ends read as "\n", as before. The test
#      command copies the file as it is while the tests run.
git config core.autocrlf false
printf '<?php\r\nfunction early( $a ) {\r\n\tif ( $a ) {\r\n\t\treturn;\r\n\t}\r\n\techo $a;\r\n}\r\n' > crlf.php
printf 'one\r\ntwo\nthree\r\n' > mixed.txt
git add crlf.php mixed.txt && git commit -q -m crlf
cp crlf.php "$W/crlf.orig"
cp mixed.txt "$W/mixed.orig"
printf '<?php\r\nfunction early( $a ) {\r\n\tif ( $a ) {\r\n\t}\r\n\techo $a;\r\n}\r\n' > "$W/crlf.deleted"
DURING="cp crlf.php '$W/during22'; exit 1"
OUT="$(bash "$SCRIPT" --file crlf.php --test-cmd "$DURING" --delete-matching 'return;' 2>&1)"
STATUS=$?
check "crlf, delete: the other lines keep CRLF while the tests run" "$( [ "$STATUS" -eq 0 ] && cmp -s "$W/during22" "$W/crlf.deleted" && echo 0 || echo 1 )"
check "crlf, delete: restored byte for byte" "$(cmp -s crlf.php "$W/crlf.orig" && echo 0 || echo 1)"
rm -f "$W/during22"
OUT="$(bash "$SCRIPT" --file crlf.php --test-cmd "$DURING" --delete-matching 'return;$' 2>&1)"
STATUS=$?
check "crlf, delete: a pattern anchored with \$ still matches before the CRLF" "$( [ "$STATUS" -eq 0 ] && cmp -s "$W/during22" "$W/crlf.deleted" && echo 0 || echo 1 )"
OUT="$(bash "$SCRIPT" --file crlf.php --test-cmd 'exit 0' --delete-matching 'this_pattern_matches_nothing' 2>&1)"
STATUS=$?
check "crlf, a delete that matches no line: refused as a no-op, not NOT CAUGHT" "$( [ "$STATUS" -eq 2 ] && grep -qF -e 'the mutation changed nothing in crlf.php' <<<"$OUT" && ! grep -q 'NOT CAUGHT' <<<"$OUT" && cmp -s crlf.php "$W/crlf.orig" && echo 0 || echo 1 )"
printf '\tif ( $a ) {\n' > "$W/old22"
printf '\tif ( ! $a ) {\n\t\techo 1;\n' > "$W/new22"
printf '<?php\r\nfunction early( $a ) {\r\n\tif ( ! $a ) {\r\n\t\techo 1;\r\n\t\treturn;\r\n\t}\r\n\techo $a;\r\n}\r\n' > "$W/crlf.replaced"
rm -f "$W/during22"
OUT="$(bash "$SCRIPT" --file crlf.php --test-cmd "$DURING" --replace-file "$W/old22" "$W/new22" 2>&1)"
STATUS=$?
check "crlf, replace-file: an OLD written with \\n applies, the new lines take CRLF" "$( [ "$STATUS" -eq 0 ] && cmp -s "$W/during22" "$W/crlf.replaced" && cmp -s crlf.php "$W/crlf.orig" && echo 0 || echo 1 )"
# Mixed line ends: the lines left alone keep theirs; the new lines take the line
# end of the text they replace (here LF, between two CRLF lines).
printf 'one\r\n2a\n2b\nthree\r\n' > "$W/mixed.replaced"
OUT="$(bash "$SCRIPT" --file mixed.txt --test-cmd "cp mixed.txt '$W/during22'; exit 1" --replace $'two\n' $'2a\n2b\n' 2>&1)"
STATUS=$?
check "mixed line ends: the others keep theirs, the new lines take the replaced one's" "$( [ "$STATUS" -eq 0 ] && cmp -s "$W/during22" "$W/mixed.replaced" && cmp -s mixed.txt "$W/mixed.orig" && echo 0 || echo 1 )"
# --replace reads OLD as --replace-file does: an OLD copied with CRLF matches.
rm -f "$W/during22"
OUT="$(bash "$SCRIPT" --file crlf.php --test-cmd "$DURING" --replace $'\tif ( $a ) {\r\n' $'\tif ( ! $a ) {\r\n\t\techo 1;\r\n' 2>&1)"
STATUS=$?
check "crlf, replace: an OLD written with CRLF applies like one written with \\n" "$( [ "$STATUS" -eq 0 ] && cmp -s "$W/during22" "$W/crlf.replaced" && cmp -s crlf.php "$W/crlf.orig" && echo 0 || echo 1 )"

# ---- 23. a file that is not UTF-8, or a --delete-matching regex Python cannot
#      compile: one line saying why, no traceback, the file untouched (issue #12).
#      It is the last line of this script's, which mutate-batch.py takes as the
#      reason.
last_line() { grep '^mutate-check.sh: ' <<<"$OUT" | tail -1; }
printf 'caf\351 current_user_can\n' > latin1.php
git add latin1.php && git commit -q -m latin1
OUT="$(bash "$SCRIPT" --file latin1.php --test-cmd 'exit 1' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "not UTF-8: one line saying so, no traceback, the file untouched" "$( [ "$STATUS" -eq 2 ] && [ "$(last_line)" = 'mutate-check.sh: could not apply the mutation: latin1.php is not UTF-8 text (byte 0xe9 at offset 3)' ] && ! grep -q 'Traceback' <<<"$OUT" && git diff --quiet -- latin1.php && echo 0 || echo 1 )"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd 'exit 1' --delete-matching 'a(?P<' 2>&1)"
STATUS=$?
check "a regex Python cannot compile: one line saying so, no traceback" "$( [ "$STATUS" -eq 2 ] && grep -qF -e 'mutate-check.sh: could not apply the mutation: --delete-matching is not a valid Python regular expression: ' <<<"$OUT" && ! grep -q 'Traceback' <<<"$OUT" && clean_tree && echo 0 || echo 1 )"

# ---- 24. stopped by a signal, it says so on a line of its own before the
#      restore (issue #37: a run stopped with the file put back said nothing
#      after "--- running: ... ---", and mutate-batch.py took that line as the
#      reason). HUP is trapped too (a closed terminal). When the restore then
#      fails, its RESTORE FAILED line comes last.
for sig in TERM INT HUP; do
	OUT="$(PATH="$W/mk19:$PATH" python3 "$W/start.py" bash "$SCRIPT" --file guard.php --test-cmd "kill -$sig \$PPID; exit 1" --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "stopped by SIG$sig: says so last, exits 2, the file restored" "$( [ "$STATUS" -eq 2 ] && [ "$(last_line)" = "mutate-check.sh: stopped by SIG$sig; nothing was concluded." ] && clean_tree && [ ! -e "$W/work19" ] && echo 0 || echo 1 )"
	reset19
done
# shellcheck disable=SC2016  # $PPID is for the runner's shell
OUT="$(PATH="$W/mk19:$PATH" python3 "$W/start.py" bash "$SCRIPT" --file guard.php --test-cmd 'chmod 755 guard.php; kill -TERM $PPID; exit 1' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
bytes_back_last() { case "$(last_line)" in 'mutate-check.sh: RESTORE FAILED — the bytes of guard.php are back'*) return 0 ;; esac; return 1; }
check_mode "stopped by SIGTERM, the mode changed: the stop line, then RESTORE FAILED last" "$( [ "$STATUS" -eq 2 ] && grep -qxF -e 'mutate-check.sh: stopped by SIGTERM; nothing was concluded.' <<<"$OUT" && bytes_back_last && echo 0 || echo 1 )"
chmod 644 guard.php
reset19

# ---- 25. the test removes the pre-run copy: there is nothing to copy back,
#      and the line said the copy was "kept at" a path that was gone (issue
#      #37). When the file matches git again (the test put it back), it says
#      so; else that it may still hold the mutation. Nothing is left behind.
cp guard.php "$W/before19"
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file guard.php --test-cmd "rm -rf '$W/work19/pre-run'; cp '$W/before19' guard.php; exit 1" --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "copy removed, the file put back: says it matches git again, names no copy" "$( [ "$STATUS" -eq 2 ] && grep -qxF -e 'mutate-check.sh: RESTORE FAILED — the pre-run copy of guard.php was removed during the run, so it was not copied back; the file matches git again, as it did before the run.' <<<"$OUT" && ! grep -q 'kept at' <<<"$OUT" && ! grep -q '^cp: ' <<<"$OUT" && clean_tree && [ ! -e "$W/work19" ] && echo 0 || echo 1 )"
reset19
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file guard.php --test-cmd "rm -rf '$W/work19/pre-run'; exit 1" --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "copy removed, the file still mutated: says it may still hold the mutation, names no copy" "$( [ "$STATUS" -eq 2 ] && grep -qxF -e 'mutate-check.sh: RESTORE FAILED — the pre-run copy of guard.php was removed during the run, so the file could not be put back or checked: it may still hold the mutation, and no copy of its state before the run is left (see git status -- guard.php).' <<<"$OUT" && ! grep -q 'kept at' <<<"$OUT" && ! grep -q '^cp: ' <<<"$OUT" && ! clean_tree && [ ! -e "$W/work19" ] && echo 0 || echo 1 )"
reset19
# "Matches git" needs the index too: a mutation the test staged matches the
# work tree, and only `git diff --cached` sees it.
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file guard.php --test-cmd "rm -rf '$W/work19/pre-run'; git add guard.php; exit 1" --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "copy removed, the mutation staged: says it may still hold the mutation" "$( [ "$STATUS" -eq 2 ] && grep -qxF -e 'mutate-check.sh: RESTORE FAILED — the pre-run copy of guard.php was removed during the run, so the file could not be put back or checked: it may still hold the mutation, and no copy of its state before the run is left (see git status -- guard.php).' <<<"$OUT" && echo 0 || echo 1 )"
git reset -q -- guard.php
reset19
# With --allow-dirty git cannot tell (here a file it does not track, which
# git diff does not see at all), even when the test put the file back.
printf '%s\n' '<?php' 'current_user_can();' > loose25.php; cp loose25.php "$W/loose25"
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file loose25.php --allow-dirty --test-cmd "rm -rf '$W/work19/pre-run'; cp '$W/loose25' loose25.php; exit 1" --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "copy removed, --allow-dirty: says it could not be checked, not that it matches git" "$( [ "$STATUS" -eq 2 ] && grep -qxF -e 'mutate-check.sh: RESTORE FAILED — the pre-run copy of loose25.php was removed during the run, so the file could not be put back or checked: it may still hold the mutation, and no copy of its state before the run is left (see git status -- loose25.php).' <<<"$OUT" && echo 0 || echo 1 )"
rm -f loose25.php
reset19

# ---- 26. only this script's own git commands read the name literally: the
#      test command keeps the caller's environment, where git's pathspec globs
#      work (an export of GIT_LITERAL_PATHSPECS would reach it).
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd "git ls-files -- '[g]uard.php' | grep -q . && exit 1; exit 0" --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "the test command's git still reads globs: CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT' <<<"$OUT" && echo 0 || echo 1 )"

# ---- 27. a NUL byte in the test output: the failure and error lines are still
#      read as lines (grep took the output for binary and printed "Binary file
#      … matches" instead, or, GNU grep 3.5 and later, nothing at all)
cat > nul.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
printf '  FAIL - hides invisible items\0 (binary)\n'
exit 1
EOF
cat > nulfatal.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
echo "1) Test_Guard::test_hides_invisible_items"
printf 'Error: Class "OverwritePolicy" not found\0\n'
exit 2
EOF
chmod +x nul.sh nulfatal.sh
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./nul.sh --failure-line '^  FAIL - ' \
	--expect 'hides invisible items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "NUL in the output: the named failure is CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT: a failing test matches' <<<"$OUT" && echo 0 || echo 1 )"
# bash 4.4 and later warn of a NUL byte a $( ) meets (bash 3.2 never does).
check "NUL in the output: no warning about the NUL byte" "$(grep -q 'ignored null byte' <<<"$OUT" && echo 1 || echo 0)"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./nulfatal.sh \
	--expect 'test_hides_invisible_items' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "NUL in the output: a broken run is still BROKEN, quoting the error" "$( [ "$STATUS" -eq 1 ] && grep -q '^BROKEN' <<<"$OUT" && grep -q 'OverwritePolicy" not found' <<<"$OUT" && echo 0 || echo 1 )"
check "NUL in the output: no warning about the NUL byte of the BROKEN line" "$(grep -q 'ignored null byte' <<<"$OUT" && echo 1 || echo 0)"
check "NUL in the output: file restored" "$(clean_tree && echo 0 || echo 1)"

# ---- 28. a failure header that starts with a terminal escape (issue #66).
#      Playwright's line reporter writes "ESC[1A ESC[2K" (one line up, erase
#      it) before each failure, into a file too, and a coloured run
#      (FORCE_COLOR) starts each header with a colour. FAILURE_LINE is anchored
#      to the start of the line: the named test went unmatched (NOT CAUGHT BY
#      THE NAMED TEST, nothing listed), and with --only the other failures went
#      unseen. The output is now read with its escapes (CSI) taken out, and the
#      lines listed and quoted are those without them. The bytes are the ones
#      Playwright 1.59.1 writes (line, and list with FORCE_COLOR=1).
ESC="$(printf '\033')"
H28='  1) [chromium] › a.spec.ts:3:5 › guard › named test ─────'
O28='  2) [chromium] › a.spec.ts:9:5 › guard › other test ─────'
cat > line28.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
printf '\033[1A\033[2K[1/2] [chromium] › a.spec.ts:3:5 › guard › named test\n'
printf '\033[1A\033[2K  1) [chromium] › a.spec.ts:3:5 › guard › named test ─────\n\n'
printf '    Error: expect(received).toContain(expected)\n\n'
printf '\033[1A\033[2K  1 failed\n    [chromium] › a.spec.ts:3:5 › guard › named test ─────\n'
exit 1
EOF
cat > color28.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
printf '  \033[31m✘\033[39m  \033[2m1\033[22m \033[31m[chromium] › a.spec.ts:3:5 › guard › named test\033[39m\n'
printf '\033[31m  1) [chromium] › a.spec.ts:3:5 › guard › named test \033[2m─────\033[22m\033[39m\n\n'
printf '\033[31m  2) [chromium] › a.spec.ts:9:5 › guard › other test \033[2m─────\033[22m\033[39m\n\n'
exit 1
EOF
cat > broken28.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
printf '\033[31m  1) [chromium] › a.spec.ts:3:5 › guard › named test\033[39m\n'
printf '\033[31mPHP Parse error:  syntax error, unexpected token "}" in guard.php on line 3\033[39m\n'
exit 1
EOF
# A byte that is not UTF-8 on a line before the header.
cat > badbyte28.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
printf 'Running 2 tests using 1 worker \377\n'
printf '\033[1A\033[2K  1) [chromium] › a.spec.ts:3:5 › guard › named test ─────\n'
exit 1
EOF
# Any CSI, not only digits and ";": a private parameter ("?25l", hide the
# cursor), colour with ":" between the parameters, an intermediate byte
# (" q", the cursor's shape).
cat > csi28.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
printf '\033[?25l\033[38:2::255:0:0m\033[1 q  1) [chromium] › a.spec.ts:3:5 › guard › named test ─────\033[m\n'
exit 1
EOF
chmod +x line28.sh color28.sh broken28.sh badbyte28.sh csi28.sh
# From "--- restored" on (the verdict, the list, the quoted errors): the
# --stat of the mutation above it is git's, coloured under color.diff=always.
# Without that line there is nothing to look at, and that is no "no escape".
no_esc() {
	local shown
	shown="$(LC_ALL=C sed -n '/^--- restored/,$p' <<<"$OUT")"
	[ -n "$shown" ] && ! grep -qF -- "$ESC" <<<"$shown"
}
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./line28.sh \
	--expect 'named test' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "escape before the header: the named failure is CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT: a failing test matches' <<<"$OUT" && echo 0 || echo 1 )"
check "escape before the header: the header is listed whole, without the escape" "$(grep -qxF -- "$H28" <<<"$OUT" && echo 0 || echo 1)"
check "escape before the header: no escape anywhere in the output" "$(no_esc && echo 0 || echo 1)"
check "escape before the header: file restored" "$(clean_tree && echo 0 || echo 1)"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./csi28.sh \
	--expect 'named test' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "other CSI before the header (?, :, intermediate byte): CAUGHT, listed whole" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT: a failing test matches' <<<"$OUT" && grep -qxF -- "$H28" <<<"$OUT" && no_esc && echo 0 || echo 1 )"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./color28.sh --only \
	--expect 'named test' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "coloured headers, --only: the other failure is seen (NOT CAUGHT CLEANLY)" "$( [ "$STATUS" -eq 1 ] && grep -q '^NOT CAUGHT CLEANLY' <<<"$OUT" && echo 0 || echo 1 )"
check "coloured headers, --only: both listed whole, without colour" "$(grep -qxF -- "$H28" <<<"$OUT" && grep -qxF -- "$O28" <<<"$OUT" && no_esc && echo 0 || echo 1)"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./color28.sh \
	--expect 'named test' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "coloured headers: CAUGHT, warning of the other one" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT: a failing test matches' <<<"$OUT" && grep -q '^WARNING: 1 other failing test' <<<"$OUT" && echo 0 || echo 1 )"
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./broken28.sh \
	--expect 'named test' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "coloured error: BROKEN, quoting the line without colour" "$( [ "$STATUS" -eq 1 ] && grep -q '^BROKEN' <<<"$OUT" && grep -qxF -- 'PHP Parse error:  syntax error, unexpected token "}" in guard.php on line 3' <<<"$OUT" && no_esc && echo 0 || echo 1 )"
# In a UTF-8 locale BSD sed refuses the byte ranges of the pattern
# (en_US.UTF-8: "invalid character range"), or takes them and stops at the byte
# that is not UTF-8 (C.UTF-8: "illegal byte sequence"): taken out under LC_ALL=C.
# Only in a locale where that makes a difference: in one that is not installed,
# or with GNU sed, this would pass without LC_ALL=C in the script.
sed_trips() {
	local out
	out="$(printf 'x \377\n\033[2Ky\n' | LC_ALL="$1" sed "s|${ESC}\[[0-?]*[ -/]*[@-~]||g" 2>/dev/null | LC_ALL=C tr '\377' '?')"
	[ "$out" != "$(printf 'x ?\ny')" ]
}
if sed_trips C; then bad "escape and a non-UTF-8 byte: sed under LC_ALL=C takes the escape out"; fi
tried28=0
for loc in ${UTF8_LOCALES-en_US.UTF-8 C.UTF-8}; do
	if ! sed_trips "$loc"; then
		echo "  skip - escape and a non-UTF-8 byte, $loc (sed here does not trip on them in this locale)"
		continue
	fi
	tried28=1
	OUT="$(LC_ALL="$loc" bash "$SCRIPT" --file guard.php --test-cmd ./badbyte28.sh \
		--expect 'named test' --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "escape and a non-UTF-8 byte, $loc: CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT: a failing test matches' <<<"$OUT" && grep -qxF -- "${H28}" <<<"$OUT" && echo 0 || echo 1 )"
done
[ "$tried28" -eq 1 ] || echo "  skip - escape and a non-UTF-8 byte (no locale to try them in)"
# A sed that fails is said and concludes nothing (exit 2, its line last, which
# mutate-batch.py takes as the reason); it is not read as "no failure header".
mkdir -p "$W/sed28"
cp "$W/mk19/mktemp" "$W/sed28/mktemp"
printf '#!/bin/sh\necho "sed: stand-in failure" >&2\nexit 1\n' > "$W/sed28/sed"
chmod +x "$W/sed28/sed" "$W/sed28/mktemp"
reset19
OUT="$(PATH="$W/sed28:$PATH" bash "$SCRIPT" --file guard.php --test-cmd ./line28.sh \
	--expect 'named test' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "sed fails: exit 2, no verdict" "$( [ "$STATUS" -eq 2 ] && ! grep -q 'CAUGHT' <<<"$OUT" && echo 0 || echo 1 )"
check "sed fails: says the output could not be read, on the last line" "$(tail -n 1 <<<"$OUT" | grep -q '^mutate-check.sh: could not read the test output' && echo 0 || echo 1)"
check "sed fails: file restored, work directory removed" "$(clean_tree && [ ! -e "$W/work19" ] && echo 0 || echo 1)"
reset19
# When the tests passed, the verdict does not need the output (issue #76: a sed
# that failed took it away, exit 2).
OUT="$(PATH="$W/sed28:$PATH" bash "$SCRIPT" --file guard.php --test-cmd ./blind.sh --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "sed fails, the tests passed: NOT CAUGHT, exit 1" "$( [ "$STATUS" -eq 1 ] && grep -q '^NOT CAUGHT: the tests passed' <<<"$OUT" && clean_tree && [ ! -e "$W/work19" ] && echo 0 || echo 1 )"
reset19
# The list of failure headers is still read then: it shows a test command that
# hides its exit status.
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd './runner.sh | cat' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "failing tests with exit 0: NOT CAUGHT, and they are listed" "$( [ "$STATUS" -eq 1 ] && grep -q '^NOT CAUGHT: the tests passed' <<<"$OUT" && grep -qxF -e '1) Test_Guard::test_hides_invisible_items' <<<"$OUT" && echo 0 || echo 1 )"
# The python3 that replaces the bytes that are not UTF-8 fails: the same. (The
# one that applies the mutation is `python3 -`.)
mkdir -p "$W/python28"
printf '#!/bin/sh\n[ "$1" = -c ] && exit 1\nexec "%s" "$@"\n' "$(command -v python3)" > "$W/python28/python3"
chmod +x "$W/python28/python3"
OUT="$(PATH="$W/python28:$PATH" bash "$SCRIPT" --file guard.php --test-cmd ./line28.sh \
	--expect 'named test' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "python3 fails on the output: exit 2, no verdict, says so last, file restored" "$( [ "$STATUS" -eq 2 ] && ! grep -q 'CAUGHT' <<<"$OUT" && grep -q '^mutate-check.sh: could not read the test output' <<<"$(tail -n 1 <<<"$OUT")" && clean_tree && echo 0 || echo 1 )"

# ---- 29. a file git cannot answer for (outside this work tree: git diff exits
#      128) is refused for that, not as "has uncommitted changes" (issue #40).
#      A staged change alone still is one. --allow-dirty takes the outside file.
printf 'keep current_user_can\n' > "$W/outside29.php"
OUT="$(PATH="$W/mk19:$PATH" bash "$SCRIPT" --file "$W/outside29.php" --test-cmd 'echo ran > ran29.txt; exit 1' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "outside the work tree: refused with git's reason, not as uncommitted changes" "$( [ "$STATUS" -eq 2 ] && grep -q "^mutate-check.sh: git cannot check $W/outside29.php here (..*): run this in the work tree that has the file, or pass --allow-dirty" <<<"$OUT" && ! grep -q 'uncommitted changes' <<<"$OUT" && echo 0 || echo 1 )"
check "outside the work tree: nothing ran, the file untouched" "$( [ ! -e ran29.txt ] && [ ! -e "$W/work19" ] && [ "$(cat "$W/outside29.php")" = 'keep current_user_can' ] && echo 0 || echo 1 )"
rm -f ran29.txt
OUT="$(bash "$SCRIPT" --file "$W/outside29.php" --allow-dirty --test-cmd 'exit 1' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "outside the work tree, --allow-dirty: CAUGHT, restored" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT' <<<"$OUT" && [ "$(cat "$W/outside29.php")" = 'keep current_user_can' ] && echo 0 || echo 1 )"
# A git that fails without a word: refused, with its exit code as the reason.
mkdir -p "$W/git29"
cat > "$W/git29/git" <<EOF
#!/bin/sh
[ "\$1" = diff ] && exit 141
exec "$(command -v git)" "\$@"
EOF
chmod +x "$W/git29/git"
OUT="$(PATH="$W/git29:$PATH" bash "$SCRIPT" --file guard.php --test-cmd 'exit 1' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "git diff fails without a word: refused, naming its exit code" "$( [ "$STATUS" -eq 2 ] && grep -qF -e 'mutate-check.sh: git cannot check guard.php here (git diff exited 141): ' <<<"$OUT" && clean_tree && echo 0 || echo 1 )"
echo "// staged" >> guard.php; git add guard.php
OUT="$(bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "a staged change alone: refused as uncommitted changes" "$( [ "$STATUS" -eq 2 ] && grep -qF -e 'mutate-check.sh: guard.php has uncommitted changes' <<<"$OUT" && echo 0 || echo 1 )"
git reset -q -- guard.php; git checkout -q -- guard.php

# ---- 30. a mutation that would leave a lone CR right before an LF is refused:
#      the two line ends would read as one CRLF, and the tests would see a line
#      less than the mutation says (issue #40). Three ways to get there: the
#      text between them goes, the line between them goes, and NEW starts with
#      a line end after a lone CR. Others in the same file apply as before.
refused30() { # NAME ARG...: the mutation of cr30.txt is refused, and no test runs
	local name="$1"
	shift
	rm -f "$W/during30"
	OUT="$(bash "$SCRIPT" --file cr30.txt --test-cmd "cp cr30.txt '$W/during30'; exit 1" "$@" 2>&1)"
	STATUS=$?
	check "$name" "$( [ "$STATUS" -eq 2 ] && [ "$(last_line)" = 'mutate-check.sh: could not apply the mutation: it would leave a lone CR right before an LF, and the two line ends would read as one (CRLF)' ] && [ ! -e "$W/during30" ] && cmp -s cr30.txt "$W/cr30.orig" && echo 0 || echo 1 )"
}
printf 'a\rX\nb\rdrop\n\nc\n' > cr30.txt
git add cr30.txt && git commit -q -m cr30
cp cr30.txt "$W/cr30.orig"
refused30 "lone CR, the text up to the LF removed: refused" --replace 'X' ''
refused30 "lone CR, the line up to an empty line deleted: refused" --delete-matching 'drop'
refused30 "lone CR, NEW starts with a line end: refused" --replace $'X\n' $'\nY\n'
printf 'a\rY\nb\rdrop\n\nc\n' > "$W/cr30.replaced"
rm -f "$W/during30"
OUT="$(bash "$SCRIPT" --file cr30.txt --test-cmd "cp cr30.txt '$W/during30'; exit 1" --replace 'X' 'Y' 2>&1)"
STATUS=$?
check "lone CR, a mutation that joins no line ends: applied" "$( [ "$STATUS" -eq 0 ] && cmp -s "$W/during30" "$W/cr30.replaced" && cmp -s cr30.txt "$W/cr30.orig" && echo 0 || echo 1 )"

# ---- 31. a signal between the verdict and the exit: the verdict stands. It
#      printed "stopped by SIG...; nothing was concluded" after the verdict and
#      exited 2 (issue #40). The signal comes from a head stand-in: the list of
#      failing tests, printed after the verdict, goes through `head -20`. With
#      --dry-run it comes from the first `git diff --cached` after the mutation
#      is shown: the check just after the restore.
REAL_HEAD="$(command -v head)"
REAL_GIT="$(command -v git)"
for sig in TERM INT HUP; do
	mkdir -p "$W/sig31-$sig" "$W/dry31-$sig"
	cat > "$W/sig31-$sig/head" <<EOF
#!/bin/sh
[ "\$1" = -20 ] && echo sent >> "$W/sent31" && kill -$sig \$PPID
exec "$REAL_HEAD" "\$@"
EOF
	cat > "$W/dry31-$sig/git" <<EOF
#!/bin/sh
case "\$*" in
	"--no-pager diff "*) echo shown >> "$W/shown31" ;;
	"diff "*--cached*) [ -e "$W/shown31" ] && [ ! -e "$W/sent31" ] && echo sent >> "$W/sent31" && kill -$sig \$PPID ;;
esac
exec "$REAL_GIT" "\$@"
EOF
	chmod +x "$W/sig31-$sig/head" "$W/dry31-$sig/git"
	rm -f "$W/sent31"
	OUT="$(PATH="$W/sig31-$sig:$PATH" python3 "$W/start.py" bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "SIG$sig after CAUGHT: the verdict stands, exit 0" "$( [ "$STATUS" -eq 0 ] && [ -e "$W/sent31" ] && grep -q '^CAUGHT' <<<"$OUT" && ! grep -q 'stopped by' <<<"$OUT" && clean_tree && echo 0 || echo 1 )"
	rm -f "$W/sent31"
	OUT="$(PATH="$W/sig31-$sig:$PATH" python3 "$W/start.py" bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --expect 'another test' --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "SIG$sig after NOT CAUGHT BY THE NAMED TEST: the verdict stands, exit 1" "$( [ "$STATUS" -eq 1 ] && [ -e "$W/sent31" ] && grep -q '^NOT CAUGHT BY THE NAMED TEST' <<<"$OUT" && ! grep -q 'stopped by' <<<"$OUT" && clean_tree && echo 0 || echo 1 )"
	rm -f "$W/sent31" "$W/shown31"
	OUT="$(PATH="$W/dry31-$sig:$PATH" python3 "$W/start.py" bash "$SCRIPT" --file guard.php --dry-run --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "SIG$sig after a dry run's restore: restored, exit 0" "$( [ "$STATUS" -eq 0 ] && [ -e "$W/sent31" ] && [ "$(tail -n 1 <<<"$OUT")" = 'restored.' ] && ! grep -q 'stopped by' <<<"$OUT" && clean_tree && echo 0 || echo 1 )"
done

# ---- 32. the file changes after the verdict (a process the tests left running):
#      the RESTORE FAILED line came with the exit status of the verdict (issue
#      #98: exit 0 with the file changed). A head stand-in, as in scenario 31,
#      changes it. The copy taken before the run, gone by then, is the same.
for late in 'echo "// late" >> guard.php' 'chmod 755 guard.php' "rm -f '$W/work19/pre-run/guard.php'"; do
	case "$late" in
		rm*) name="its pre-run copy" says='RESTORE FAILED — the pre-run copy of guard.php was removed during the run' ;;
		chmod*) name="its mode" says='RESTORE FAILED — the bytes of guard.php are back, but git diff still reports it changed' ;;
		*) name="its bytes" says="RESTORE FAILED — guard.php still differs from its state before the run; the copy taken before it is kept at $W/work19/pre-run/guard.php" ;;
	esac
	mkdir -p "$W/late32"
	printf '#!/bin/sh\n[ "$1" = -20 ] && { %s; }\nexec "%s" "$@"\n' "$late" "$REAL_HEAD" > "$W/late32/head"
	cp "$W/mk19/mktemp" "$W/late32/mktemp"
	chmod +x "$W/late32/head" "$W/late32/mktemp"
	reset19
	OUT="$(PATH="$W/late32:$PATH" bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "the file changes after CAUGHT ($name): RESTORE FAILED, exit 2" "$( [ "$STATUS" -eq 2 ] && grep -q '^CAUGHT' <<<"$OUT" && grep -qF -e "$says" <<<"$(last_line)" && echo 0 || echo 1 )"
	OUT="$(reset19; PATH="$W/late32:$PATH" bash "$SCRIPT" --file guard.php --test-cmd ./runner.sh --expect 'another test' --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "the file changes after NOT CAUGHT BY THE NAMED TEST ($name): RESTORE FAILED, exit 2" "$( [ "$STATUS" -eq 2 ] && grep -q '^NOT CAUGHT BY THE NAMED TEST' <<<"$OUT" && grep -qF -e "$says" <<<"$(last_line)" && echo 0 || echo 1 )"
	chmod 644 guard.php
	reset19
done

# ---- 33. a byte that is not UTF-8 before the match, on its line (issue #76). In
#      a UTF-8 locale BSD grep did not find the match, and BSD tr stopped at the
#      byte: a broken run was CAUGHT, a named failure went unmatched, and the
#      failures after the byte were not listed.
# The UTF-8 locales in which the grep here does not find a match that comes after
# a byte that is not UTF-8 on its line, or tr stops at one (BSD, BusyBox). In any
# other, one that is not installed too, the scenarios about such a byte would
# pass whatever the script does. UTF8_LOCALES sets the ones to try.
trips() {
	[ "$(printf 'x \377 FAIL named\n' | LC_ALL=C grep -a -E -e 'FAIL named' | LC_ALL=C tr -d '\0' | LC_ALL=C tr '\377' '?')" = 'x ? FAIL named' ] &&
		[ "$(printf 'x \377 FAIL named\n' | LC_ALL="$1" grep -a -E -e 'FAIL named' 2>/dev/null | LC_ALL="$1" tr -d '\0' 2>/dev/null | LC_ALL=C tr '\377' '?')" != 'x ? FAIL named' ]
}
cat > broken33.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
printf '1) Test_Guard::test_hides_invisible_items\n'
printf 'caf\351: PHP Parse error:  syntax error, unexpected token "}"\n'
exit 1
EOF
cat > named33.sh <<'EOF'
#!/usr/bin/env bash
if grep -q "current_user_can" guard.php; then
	exit 0
fi
printf '1) caf\351 named test\n'
printf '2) caf\351 other test\n'
printf '3) 名 last test\n'
exit 1
EOF
chmod +x broken33.sh named33.sh
tried33=0
for loc in ${UTF8_LOCALES-en_US.UTF-8 C.UTF-8}; do
	if ! trips "$loc"; then
		echo "  skip - a non-UTF-8 byte before the match, $loc (grep and tr here do not trip on it in this locale)"
		continue
	fi
	tried33=1
	OUT="$(LC_ALL="$loc" bash "$SCRIPT" --file guard.php --test-cmd ./broken33.sh --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "a non-UTF-8 byte before the error, $loc: BROKEN, quoting the whole line" "$( [ "$STATUS" -eq 1 ] && grep -q '^BROKEN' <<<"$OUT" && grep -qxF -e 'caf�: PHP Parse error:  syntax error, unexpected token "}"' <<<"$OUT" && echo 0 || echo 1 )"
	OUT="$(LC_ALL="$loc" bash "$SCRIPT" --file guard.php --test-cmd ./named33.sh --expect 'named test' --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "a non-UTF-8 byte before the name, $loc: CAUGHT, the others counted, all listed whole" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT: a failing test matches' <<<"$OUT" && grep -q '^WARNING: 2 other failing test' <<<"$OUT" && [ "$(sed -n '/^--- failing tests ---$/,$p' <<<"$OUT")" = "$(printf '%s\n' '--- failing tests ---' '1) caf� named test' '2) caf� other test' '3) 名 last test')" ] && ! grep -qi 'illegal byte' <<<"$OUT" && echo 0 || echo 1 )"
	# --expect keeps the caller's locale: under LC_ALL=C "." is one byte, and
	# this one would not match (or, for the others, not be left out).
	OUT="$(LC_ALL="$loc" bash "$SCRIPT" --file guard.php --test-cmd ./named33.sh --expect '^3\) . last test$' --delete-matching 'current_user_can' 2>&1)"
	STATUS=$?
	check "--expect with \".\" for a character of three bytes, $loc: CAUGHT" "$( [ "$STATUS" -eq 0 ] && grep -q '^CAUGHT: a failing test matches' <<<"$OUT" && grep -q '^WARNING: 2 other failing test' <<<"$OUT" && echo 0 || echo 1 )"
done
[ "$tried33" -eq 1 ] || echo "  skip - a non-UTF-8 byte before the match (no locale to try it in)"

# ---- 34. a git that explains itself over several lines (hints, a warning first):
#      the refusal gives the last one, which says why, and stays one line. It is
#      what mutate-batch.py prints as the reason.
mkdir -p "$W/git34"
printf '#!/bin/sh\n[ "$1" = diff ] && { printf "warning: first line\\nfatal: the reason\\n" >&2; exit 128; }\nexec "%s" "$@"\n' "$REAL_GIT" > "$W/git34/git"
chmod +x "$W/git34/git"
OUT="$(PATH="$W/git34:$PATH" bash "$SCRIPT" --file guard.php --test-cmd 'exit 1' --delete-matching 'current_user_can' 2>&1)"
STATUS=$?
check "git diff fails over several lines: refused in one line, with the last as the reason" "$( [ "$STATUS" -eq 2 ] && [ "$(grep -c . <<<"$OUT")" -eq 1 ] && grep -qF -e 'mutate-check.sh: git cannot check guard.php here (fatal: the reason): ' <<<"$OUT" && clean_tree && echo 0 || echo 1 )"

echo ""
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
