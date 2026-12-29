#!/usr/bin/env bash
# Scenario tests for run.sh with a fake WP-CLI (no WordPress, no network).
# Usage: bash test-run.sh [path/to/run.sh]
#   UTF8_LOCALES='...'  the locales to look for one in which sed trips on bytes that are not valid
#                       UTF-8 (default: en_US.UTF-8, C.UTF-8 and what `locale -a` lists)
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
# The output can hold bytes that are not valid UTF-8; read it as bytes. A here-string,
# not a pipe: under pipefail, grep -q closing the pipe early kills the writer with
# SIGPIPE, and a match reads as none (hasnt would pass).
has() { if LC_ALL=C grep -qE -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line matching '$2')"; printf '%s\n' "$OUT" | LC_ALL=C sed 's/^/         | /'; fi }
hasnt() { if LC_ALL=C grep -qE -- "$2" <<<"$OUT"; then bad "$1 (unexpected line matching '$2')"; printf '%s\n' "$OUT" | LC_ALL=C sed 's/^/         | /'; else ok "$1"; fi }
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
    status503)
        printf '@@JBCC boost_version=4.7.0\n@@JBCC status=503\n@@JBCC-HTML-BEGIN@@\n%s\n@@JBCC-HTML-END@@\n' "$page" ;;
    # The page itself holds lines that look like render.php's own (a post quoting them).
    bodyerror)
        printf '@@JBCC boost_version=4.7.0\n@@JBCC status=200\n@@JBCC-HTML-BEGIN@@\n%s\n@@JBCC error=quoted in a post\n@@JBCC-HTML-END@@\n' "$page" ;;
    bodyinfo)
        printf '@@JBCC boost_version=4.7.0\n@@JBCC status=200\n@@JBCC-HTML-BEGIN@@\n%s\n@@JBCC status=404\n@@JBCC boost_version=9.9\n@@JBCC-HTML-END@@\n' "$page" ;;
    bodymarker)
        printf '@@JBCC boost_version=4.7.0\n@@JBCC status=200\n@@JBCC-HTML-BEGIN@@\n<html><head><style id="global-styles-inline-css">:root{}</style>\n'
        printf '@@JBCC-HTML-END@@\n@@JBCC error=quoted in a post\n<style id="after-marker-css">.a{}</style></head><body></body></html>\n@@JBCC-HTML-END@@\n' ;;
    bodybegin)
        printf '@@JBCC boost_version=4.7.0\n@@JBCC status=200\n@@JBCC-HTML-BEGIN@@\n<html><head><style id="before-marker-css">:root{}</style>\n'
        printf '@@JBCC error=quoted in a post\n@@JBCC status=404\n@@JBCC-HTML-BEGIN@@\n<style id="after-begin-css">.a{}</style></head><body></body></html>\n@@JBCC-HTML-END@@\n' ;;
    bodybeginstatus)
        # As bodybegin, without an error line: that one alone would end run.sh with exit 2.
        printf '@@JBCC boost_version=4.7.0\n@@JBCC status=200\n@@JBCC-HTML-BEGIN@@\n<html><head><style id="before-marker-css">:root{}</style>\n'
        printf '@@JBCC status=404\n@@JBCC-HTML-BEGIN@@\n<style id="after-begin-css">.a{}</style></head><body></body></html>\n@@JBCC-HTML-END@@\n' ;;
    # Bytes that are not valid UTF-8 (a page or a message in another encoding).
    badpage)
        printf '@@JBCC boost_version=4.7.0\n@@JBCC status=200\n@@JBCC-HTML-BEGIN@@\n<html><head><style id="first-css">x</style><!-- \xff\xfe -->\n'
        printf '<style id="after-bad-bytes-css">.a{}</style></head><body></body></html>\n@@JBCC-HTML-END@@\n' ;;
    badrollback)
        printf '@@JBCC status=200\n@@JBCC-HTML-BEGIN@@\n%s\n@@JBCC-HTML-END@@\nprinted by a shutdown hook \xff\xfe\n' "$page"
        printf '@@JBCC error=ROLLBACK failed (Lost connection). The writes made while rendering may have been committed.\n' ;;
    badredirect)
        printf '<html><head><style id="a">\xff\xfe</style></head><body><footer>@@JBCC error=The page redirected (302 http://example.test/cart/). Pass --path /cart/ to render the destination.\n' ;;
    badnoise)
        # A rendered page, after a WP-CLI warning in another encoding.
        printf 'Warning: noise from WP-CLI \xff\xfe\n@@JBCC boost_version=4.7.0\n@@JBCC status=200\n'
        printf '@@JBCC-HTML-BEGIN@@\n%s\n@@JBCC-HTML-END@@\n' "$page" ;;
    badstopped)
        printf 'PHP Fatal error:  Uncaught Error: Call to undefined function foo() in theme/functions.php:12\n'
        printf '<html><head>\xff\xfe%s</head><body><footer>\n' "$(printf '<style>.x{}</style>%.0s' $(seq 1 200))"
        printf '@@JBCC error=The page stopped before it finished rendering (exit, die or a fatal error).\n'
        exit 255 ;;
esac
FAKE
chmod +x "$W/fake-wp"
mkdir -p "$W/site" "$W/bin"

# An awk and a sed that fail at one of run.sh's readings of the WP-CLI output (FAKE_TOOL, a
# piece of that program): they print FAKE_TOOL_OUT (default: nothing) and exit FAKE_TOOL_RC
# (default: 2). The other calls go to the real tools.
for tool in awk sed; do
    cat >"$W/bin/$tool" <<FAKE
#!/usr/bin/env bash
if [ -n "\${FAKE_TOOL:-}" ]; then
    for arg in "\$@"; do
        case "\$arg" in *"\$FAKE_TOOL"*) : >"$W/tool-failed"; printf '%s' "\${FAKE_TOOL_OUT:-}"; exit "\${FAKE_TOOL_RC:-2}" ;; esac
    done
fi
exec "$(command -v "$tool")" "\$@"
FAKE
    chmod +x "$W/bin/$tool"
done
run_failing() { rm -f "$W/tool-failed"; PATH="$W/bin:$PATH" run "$@"; }
tool_failed() { if [ -e "$W/tool-failed" ]; then ok "$1"; else bad "$1"; fi }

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

FAKE_MODE=status503 run --present theme-inline-css
status "a page that answered 503 still renders" 0
has "warns about a status other than 200" '^run\.sh: WARNING: the page answered with status 503, not 200'
hasnt "does not call a 503 a 404" 'is a 404'

FAKE_MODE=bodyerror run --present theme-inline-css
status "an error line inside the page is not an error" 0
hasnt "does not report the page's error line" 'quoted in a post'

FAKE_MODE=bodyinfo run
status "info lines inside the page: renders" 0
has "prints render.php's own info line" '^boost_version: 4\.7\.0$'
hasnt "does not print the page's info lines" '^boost_version: 9\.9$|^status: 404$'
hasnt "does not warn about the page's status line" 'WARNING'

FAKE_MODE=bodymarker run --present after-marker-css --present global-styles-inline-css
status "an end marker inside the page: the page runs to the last end marker" 0
hasnt "an end marker inside the page: the line after it is not an error" 'quoted in a post'

FAKE_MODE=bodybegin run --present before-marker-css --present after-begin-css
status "a start marker inside the page: the page runs from the first start marker" 0
has "a start marker inside the page: the HTML before it is kept" '^2/2 checks passed$'
hasnt "a start marker inside the page: the lines before it are not errors" 'quoted in a post'
FAKE_MODE=bodybeginstatus run --present after-begin-css
status "a start marker and a status line inside the page: renders" 0
hasnt "a start marker inside the page: the status line before it is not read" '^status: 404$'

echo "run.sh: awk or sed fails (these checks would pass on an empty page, or on a page read without its errors)"
FAKE_TOOL='HTML-BEGIN' run_failing --absent missing-css
tool_failed "awk fails at looking for the page"
status "awk fails at looking for the page: exits 2" 2
has "awk fails at looking for the page: says so" '^run\.sh: could not look for the page in the WP-CLI output'
FAKE_TOOL='HTML-BEGIN' FAKE_TOOL_RC=0 run_failing --absent missing-css
status "awk prints nothing when looking for the page: exits 2" 2
has "awk prints nothing when looking for the page: says so" '^run\.sh: could not look for the page in the WP-CLI output'
FAKE_TOOL='HTML-BEGIN' FAKE_TOOL_OUT='3 5' run_failing --absent missing-css
status "awk fails after printing a page range: exits 2" 2
has "awk fails after printing a page range: says so" '^run\.sh: could not look for the page in the WP-CLI output'
FAKE_MODE=rollback FAKE_TOOL='NR < b' run_failing --present theme-inline-css
tool_failed "awk fails at reading around the page"
status "awk fails at reading around the page, where a failed ROLLBACK is: exits 2" 2
has "awk fails at reading around the page: says so" '^run\.sh: could not look for errors in the WP-CLI output'
FAKE_TOOL='NR > b' run_failing --absent theme-inline-css
tool_failed "awk fails at taking the page out"
status "awk fails at taking the page out: exits 2" 2
has "awk fails at taking the page out: says so" '^run\.sh: could not take the page out of the WP-CLI output'
FAKE_MODE=status503 FAKE_TOOL='[a-z_]' run_failing --present theme-inline-css
tool_failed "sed fails at the info lines"
status "sed fails at the info lines: exits 2" 2
has "sed fails at the info lines: says so" '^run\.sh: could not read the info lines in the WP-CLI output'
FAKE_MODE=status503 FAKE_TOOL='^status: ' run_failing --present theme-inline-css
tool_failed "sed fails at the status"
status "sed fails at the status: exits 2" 2
has "sed fails at the status: says so" '^run\.sh: could not read the status in the WP-CLI output'

# A locale in which LC_ALL=C makes a difference: sed, as run.sh calls it, does not find an error
# after bytes that are not valid UTF-8. In any other (one that is not installed reads bytes
# too, like C), these scenes would pass without LC_ALL=C in run.sh.
finds_error() { LC_ALL="$1" sed -n 's/^.*@@JBCC error=//p' <<<$'x \xff\xfe @@JBCC error=found'; }
U8=""
for l in ${UTF8_LOCALES-en_US.UTF-8 C.UTF-8 $(locale -a 2>/dev/null | LC_ALL=C grep -iE 'utf-?8')}; do
    if [ "$(finds_error C)" = found ] && [ "$(finds_error "$l" 2>/dev/null)" != found ]; then U8="$l"; break; fi
done
if [ -z "$U8" ]; then
    echo "  skip - bytes that are not valid UTF-8 (no locale here in which sed trips on them)"
else
    echo "run.sh: bytes that are not valid UTF-8, in $U8"
    LC_ALL="$U8" FAKE_MODE=badpage run --present first-css --present after-bad-bytes-css
    status "a page with invalid bytes is read whole" 0
    has "a page with invalid bytes: both checks pass" '^2/2 checks passed$'

    LC_ALL="$U8" FAKE_MODE=badnoise run --present theme-inline-css
    status "invalid bytes before a rendered page: exits 0" 0
    has "invalid bytes before a rendered page: prints the info lines" '^boost_version: 4\.7\.0$'
    hasnt "invalid bytes before a rendered page: reads the status" 'WARNING'

    LC_ALL="$U8" FAKE_MODE=badrollback run --present theme-inline-css
    status "invalid bytes before a failed ROLLBACK: exits 2" 2
    has "invalid bytes before a failed ROLLBACK: reports it" '^run\.sh: ROLLBACK failed \(Lost connection\)'

    LC_ALL="$U8" FAKE_MODE=badredirect run
    status "invalid bytes before a redirect error: exits 2" 2
    has "invalid bytes before a redirect error: reports it" '^run\.sh: The page redirected \(302 http://example\.test/cart/\)'

    LC_ALL="$U8" FAKE_MODE=badstopped run
    status "invalid bytes in a page that stopped: exits 2" 2
    has "invalid bytes in a page that stopped: says so" '^run\.sh: The page stopped before it finished rendering'
    has "invalid bytes in a page that stopped: shows PHP's fatal error" '^  \| Fatal error: +Uncaught Error: Call to undefined function foo\(\)'
    has "invalid bytes in a page that stopped: shows the half page" '^  \| <html><head>'
    if printf '%s\n' "$OUT" | LC_ALL=C awk 'length > 310 { bad = 1 } END { exit bad }'; then ok "invalid bytes: still cuts long lines"; else bad "invalid bytes: still cuts long lines"; fi
    hasnt "cut does not complain" 'Illegal byte sequence|illegal byte sequence|multibyte conversion'
fi

run --bogus
status "an unknown option exits 2" 2

run --path
status "an option without its value exits 2" 2

OUT="$(bash "$SCRIPT" --help 2>&1)"; RC=$?
status "--help exits 0" 0
has "--help shows the options" '--no-critical'
has "--help says B comes after A for --after A:B" '^  --after A:B +every A comes before the first B \(B is after A\)$'
has "--help shows the exit codes" 'could not render \(Boost missing or active, an https site without --url,$'
has "--help shows what else exits 2" '^ +redirect, fatal error, no HTML, a failed transaction, a WP-CLI failure$'
has "--help shows that a page without any stylesheet exits 2" '^ +after the page, unreadable output\), or the page has no stylesheet at all\.$'
has "--help says when a page without any stylesheet is checked" '^A page without any stylesheet is still checked, with a warning, when there is at least$'
has "--help shows the exit codes to the end" '^A page that answers with another status than 200 .* is rendered with a warning\.$'
has "--help says how to render an https site" 'for an https site add --url=<home URL>'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
