#!/usr/bin/env bash
# Scenario tests for run.sh with a fake WP-CLI (no WordPress, no network).
# Usage: bash test-run.sh [path/to/run.sh]
# run.sh must sit next to render.php and head-report.py (it reads them from its own directory).
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/run.sh}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', expected '$3')"; fi }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
has() { if printf '%s\n' "$OUT" | grep -qE -- "$2"; then ok "$1"; else bad "$1 (no line matching '$2')"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
hasnt() { if printf '%s\n' "$OUT" | grep -qE -- "$2"; then bad "$1 (unexpected line matching '$2')"; printf '%s\n' "$OUT" | sed 's/^/         | /'; else ok "$1"; fi }
run() { OUT="$(bash "$SCRIPT" --wp "$W/fake-wp" "$@" 2>&1)"; RC=$?; }
config() { python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))[sys.argv[2]]))' "$W/config.json" "$1"; }

# The fake WP-CLI records how it was called, decodes the settings run.sh passed,
# and answers according to FAKE_MODE.
cat >"$W/fake-wp" <<'FAKE'
#!/usr/bin/env bash
W="$(cd "$(dirname "$0")" && pwd)"
printf '%s\n' "$1" >"$W/subcommand"
pwd >"$W/cwd"
printf '%s' "$2" >"$W/code.php"
printf '%s' "$2" | sed -n "s/.*base64_decode( '\([A-Za-z0-9+\/=]*\)' ).*/\1/p" | head -1 | base64 --decode >"$W/config.json"
page='<html><head><style id="global-styles-inline-css">:root{}</style><style id="theme-inline-css">.a{}</style></head><body></body></html>'
case "${FAKE_MODE:-ok}" in
    ok)
        echo "Warning: noise from WP-CLI"
        printf '@@JBCC boost_version=4.7.0\n@@JBCC request=/\n@@JBCC status=200\n'
        printf '@@JBCC-HTML-BEGIN@@\n%s\n@@JBCC-HTML-END@@\n' "$page" ;;
    notfound)
        printf '@@JBCC status=404\n@@JBCC-HTML-BEGIN@@\n%s\n@@JBCC-HTML-END@@\n' "$page" ;;
    error)
        printf '@@JBCC error=The page redirected (302 http://example.test/cart/). Pass --path /cart/ to render the destination.\n' ;;
    midline)
        # An error printed right after a half page that did not end with a newline.
        printf '<html><head><style id="a">x</style></head><body><footer>@@JBCC error=The page redirected (302 http://example.test/cart/). Pass --path /cart/ to render the destination.\n' ;;
    stopped)
        # PHP logs a fatal error with a long stack trace, then WordPress flushes the
        # half page (one long line) before render.php prints its error.
        printf 'PHP Fatal error:  Uncaught Error: Call to undefined function foo() in theme/functions.php:12\nStack trace:\n'
        for i in $(seq 0 29); do printf '#%s wp-includes/class-wp-hook.php(324): frame_%s()\n' "$i" "$i"; done
        printf '  thrown in theme/functions.php on line 12\n<html><head>%s</head><body><footer>\n' "$(printf '<style>.x{}</style>%.0s' $(seq 1 200))"
        printf '@@JBCC error=The page stopped before it finished rendering (exit, die or a fatal error).\n'
        exit 255 ;;
    fatal)
        printf 'PHP Fatal error:  Uncaught Error: Call to undefined function foo()\n'; exit 255 ;;
    pagefatal)
        # A whole page, then a fatal error in the "shutdown" action.
        printf '@@JBCC status=200\n@@JBCC-HTML-BEGIN@@\n%s\n<p>Fatal error: the page talks about errors</p>\n@@JBCC-HTML-END@@\n' "$page"
        printf 'PHP Fatal error:  Uncaught Error: Call to undefined function bar() in plugin.php:3\n'
        exit 255 ;;
    rollback)
        # A whole page, then render.php's error about the ROLLBACK.
        printf '@@JBCC status=200\n@@JBCC-HTML-BEGIN@@\n%s\n@@JBCC-HTML-END@@\n\n' "$page"
        printf '@@JBCC error=ROLLBACK failed (Lost connection). The writes made while rendering may have been committed.\n' ;;
    truncated)
        printf '@@JBCC-HTML-BEGIN@@\n<html><head><style id="x">\n' ;;
esac
FAKE
chmod +x "$W/fake-wp"
mkdir -p "$W/site"

run --after global-styles-inline-css:theme-inline-css --not-async theme-inline-css
status "a rendered page with passing checks exits 0" 0
eq "calls wp eval" "$(cat "$W/subcommand")" "eval"
has "prints the info lines" '^boost_version: 4\.7\.0$'
has "forwards the checks to head-report.py" '^2/2 checks passed$'
eq "passes the default path" "$(config path)" '"/"'
eq "turns the concatenation on by default" "$(config concat)" 'true'
eq "passes the default Critical CSS" "$(config critical_css)" '"body{margin:0}"'
eq "leaves the exclude list to Boost by default" "$(config css_excludes)" 'null'
eq "leaves the Boost directory to the default" "$(config boost_dir)" '""'
if grep -q '^<?php' "$W/code.php"; then bad "strips the PHP opening tag"; else ok "strips the PHP opening tag"; fi
if grep -q 'register_shutdown_function' "$W/code.php"; then ok "sends render.php as the code"; else bad "sends render.php as the code"; fi

run --after theme-inline-css:global-styles-inline-css
status "a failing check exits 1" 1

run --path "/shop/?orderby=price&x='y'" --no-critical --no-concat --css-excludes "a, b,,c" --boost-dir /opt/boost
status "options with quotes still render" 0
eq "passes the path verbatim" "$(config path)" "\"/shop/?orderby=price&x='y'\""
eq "--no-critical sends an empty Critical CSS" "$(config critical_css)" '""'
eq "--no-concat turns the concatenation off" "$(config concat)" 'false'
eq "--css-excludes is split and trimmed" "$(config css_excludes)" '["a", "b", "c"]'
eq "--boost-dir is passed" "$(config boost_dir)" '"/opt/boost"'

run --css-excludes ""
eq "an empty --css-excludes means exclude nothing" "$(config css_excludes)" '[]'

run --cwd "$W/site"
eq "--cwd runs WP-CLI from that directory" "$(cat "$W/cwd")" "$(cd "$W/site" && pwd)"

run --cwd "$W/nowhere"
status "a missing --cwd exits 2" 2

run --save-html "$W/saved.html"
if grep -q 'theme-inline-css' "$W/saved.html" 2>/dev/null; then ok "--save-html keeps the page"; else bad "--save-html keeps the page"; fi
if grep -q '@@JBCC' "$W/saved.html" 2>/dev/null; then bad "--save-html keeps only the HTML"; else ok "--save-html keeps only the HTML"; fi

FAKE_MODE=notfound run
status "a 404 still renders" 0
has "warns about a 404" 'WARNING: the page is a 404'

FAKE_MODE=error run
status "an error from render.php exits 2" 2
has "shows the error from render.php" 'The page redirected \(302 http://example\.test/cart/\)'

FAKE_MODE=midline run
status "an error after a half page exits 2" 2
has "finds the error after a half page without a newline" '^run\.sh: The page redirected \(302 http://example\.test/cart/\)'
hasnt "shows no half page for a redirect" '<footer>'

FAKE_MODE=stopped run
status "a page that stopped exits 2" 2
has "says the page stopped" '^run\.sh: The page stopped before it finished rendering'
has "shows PHP's fatal error from above the stack trace" '^  \| Fatal error: +Uncaught Error: Call to undefined function foo\(\) in theme/functions\.php:12$'
has "shows the last lines of the output" '^  \| +thrown in theme/functions\.php on line 12$'
has "shows the start of the half page" '^  \| <html><head><style>'
hasnt "keeps the output short" 'frame_5\(\)'
if printf '%s\n' "$OUT" | awk 'length > 310 { bad = 1 } END { exit bad }'; then ok "cuts long lines"; else bad "cuts long lines"; fi

FAKE_MODE=fatal run
status "a fatal error exits 2" 2
has "shows the last lines of the WP-CLI output" 'Uncaught Error: Call to undefined function foo'

FAKE_MODE=pagefatal run --present theme-inline-css
status "a page followed by a WP-CLI failure exits 2" 2
has "says WP-CLI failed after the page" '^run\.sh: WP-CLI failed \(exit 255\) after printing the page'
has "shows the fatal error after the page" '^  \| Fatal error: +Uncaught Error: Call to undefined function bar\(\) in plugin\.php:3$'
hasnt "shows nothing of the page itself" 'theme-inline-css|talks about errors'

FAKE_MODE=rollback run --present theme-inline-css
status "an error after the page exits 2" 2
has "shows the error after the page" '^run\.sh: ROLLBACK failed \(Lost connection\)'

FAKE_MODE=truncated run
status "output without the end marker exits 2" 2

run --bogus
status "an unknown option exits 2" 2

run --path
status "an option without its value exits 2" 2

OUT="$(bash "$SCRIPT" --help 2>&1)"; RC=$?
status "--help exits 0" 0
has "--help shows the options" '--no-critical'
has "--help says B comes after A for --after A:B" '^  --after A:B +every A comes before the first B \(B is after A\)$'
has "--help shows the exit codes to the end" 'could not render \(Boost missing or active, redirect, fatal error, no HTML\)\.$'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
