#!/usr/bin/env bash
# run.sh — Render a page through an inactive Jetpack Boost (CSS concatenation +
# Critical CSS async loading) with WP-CLI, then list and check its stylesheets.
#
# Usage:
#   bash run.sh [options] [checks]
#
# Options:
#   --wp CMD            WP-CLI command, split on spaces (default: "wp"; Studio: "studio wp");
#                       for an https site add --url=<home URL> ("wp --url=https://example.test")
#   --cwd DIR           run WP-CLI from DIR (a Studio site directory, a wp-env project, ...)
#   --path PATH         page to render, relative to the site root (default: /)
#   --boost-dir DIR     Boost's plugin directory, absolute or relative to WP_PLUGIN_DIR
#                       (default: jetpack-boost)
#   --critical-css CSS  dummy Critical CSS that turns on the async loading (default: body{margin:0})
#   --no-critical       render without Critical CSS (stylesheets stay render-blocking)
#   --no-concat         render without the CSS concatenation
#   --css-excludes LIST comma-separated handles Boost must not concatenate
#                       (default: Boost's defaults; copy production's list from the Boost settings)
#   --save-html FILE    keep the rendered HTML
#
# Checks (forwarded to head-report.py; IDs may be globs):
#   --present ID    at least one element has the ID
#   --absent ID     no element has the ID, not even inside <noscript>
#   --after A:B     every A comes before the first B (B is after A)
#   --async ID      every matching <link> is loaded asynchronously by Boost
#   --not-async ID  no matching <link> is async, and none has a <noscript> twin
#
# Exit codes: 0 rendered and every check passed, 1 a check failed,
#             2 could not render (Boost missing or active, an https site without --url,
#               redirect, fatal error, no HTML, a failed transaction, a WP-CLI failure
#               after the page, unreadable output), or the page has no stylesheet at all.
# A page without any stylesheet is still checked, with a warning, when there is at least
# one check and every check is --absent.
# A page that answers with another status than 200 (404, 503, ...) is rendered with a warning.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WP_CMD="wp"
CWD=""
JBCC_PATH="/"
BOOST_DIR=""
CRITICAL="body{margin:0}"
CONCAT=1
EXCLUDES=""
EXCLUDES_SET=0
SAVE_HTML=""
CHECKS=()

die() { echo "run.sh: $*" >&2; exit 2; }
need() { [ "$#" -ge 2 ] && [ -n "$2" ] || die "$1 needs a value"; }
# The text tools that read the WP-CLI output run with LC_ALL=C, reading bytes: in a
# UTF-8 locale, macOS's awk, sed and cut stop at a byte that is not valid UTF-8 (a
# page or a message in another encoding) and its grep does not match such a line,
# so an error printed after one went unseen. WP-CLI and python3 keep the locale.
#
# The WP-CLI output outside the rendered page, which run.sh takes its errors and
# info lines from: all but the lines PAGE_FIRST..PAGE_LAST (all of it without a page).
outside_page() {
    LC_ALL=C awk -v b="$PAGE_FIRST" -v e="$PAGE_LAST" '!b || NR < b || NR > e' "$OUT"
}
# That output without the @@JBCC lines, kept short: the first PHP fatal error (its
# message can sit above a long stack trace, or at the end of a long line), then the
# last $1 lines, each cut to 300 bytes (a half-rendered page can be one line).
show_output() {
    outside_page | LC_ALL=C grep -v '@@JBCC' | LC_ALL=C grep -v '^[[:space:]]*$' >"$TMP/rest.txt"
    {
        LC_ALL=C grep -m 1 -oE '(Fatal|Parse) error.*' "$TMP/rest.txt"
        LC_ALL=C tail -n "$1" "$TMP/rest.txt"
    } | LC_ALL=C cut -c 1-300 | LC_ALL=C sed 's/^/  | /' >&2
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --wp) need "$@"; WP_CMD="$2"; shift 2 ;;
        --cwd) need "$@"; CWD="$2"; shift 2 ;;
        --path) need "$@"; JBCC_PATH="$2"; shift 2 ;;
        --boost-dir) need "$@"; BOOST_DIR="$2"; shift 2 ;;
        --critical-css) need "$@"; CRITICAL="$2"; shift 2 ;;
        --no-critical) CRITICAL=""; shift ;;
        --no-concat) CONCAT=0; shift ;;
        --css-excludes) [ "$#" -ge 2 ] || die "--css-excludes needs a value"; EXCLUDES="$2"; EXCLUDES_SET=1; shift 2 ;;
        --save-html) need "$@"; SAVE_HTML="$2"; shift 2 ;;
        --present|--absent|--after|--async|--not-async) need "$@"; CHECKS+=("$1" "$2"); shift 2 ;;
        -h|--help) awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"; exit 0 ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
done

[ -z "$CWD" ] || [ -d "$CWD" ] || die "--cwd: no such directory: $CWD"
command -v python3 >/dev/null || die "python3 is required"

# The settings go to PHP as base64-encoded JSON, so no quoting can break the code.
CONFIG_B64="$(
    JBCC_PATH="$JBCC_PATH" BOOST_DIR="$BOOST_DIR" CRITICAL="$CRITICAL" CONCAT="$CONCAT" \
    EXCLUDES="$EXCLUDES" EXCLUDES_SET="$EXCLUDES_SET" python3 -I -c '
import base64, json, os
e = os.environ
excludes = [h.strip() for h in e["EXCLUDES"].split(",") if h.strip()] if e["EXCLUDES_SET"] == "1" else None
config = {"path": e["JBCC_PATH"], "boost_dir": e["BOOST_DIR"], "concat": e["CONCAT"] == "1",
          "critical_css": e["CRITICAL"], "css_excludes": excludes}
print(base64.b64encode(json.dumps(config).encode()).decode())
'
)" || die "could not encode the settings"

CODE="\$jbcc_config = json_decode( base64_decode( '${CONFIG_B64}' ), true );
$(sed '1{/^<?php/d;}' "$HERE/render.php")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
OUT="$TMP/out.txt"
HTML="$TMP/page.html"

read -r -a WP <<<"$WP_CMD"
[ "${#WP[@]}" -gt 0 ] || die "--wp is empty"
if [ -n "$CWD" ]; then
    (cd "$CWD" && "${WP[@]}" eval "$CODE") >"$OUT" 2>&1
else
    "${WP[@]}" eval "$CODE" >"$OUT" 2>&1
fi
WP_RC=$?

# The rendered page's lines: from the first begin marker to the last end marker, as
# the page itself may hold a line that looks like a marker (or like an error or an
# info line, which must not count). "0 0" when there is no whole page.
# Without these lines, the errors after the page cannot be told from the page: stop.
PAGE_LINES="$(LC_ALL=C awk '
    /^@@JBCC-HTML-BEGIN@@$/ && !b { b = NR }
    /^@@JBCC-HTML-END@@$/ { e = NR }
    END { if (b && e > b) print b, e; else print 0, 0 }' "$OUT")" && [ -n "$PAGE_LINES" ] ||
    die "could not look for the page in the WP-CLI output (awk failed)"
read -r PAGE_FIRST PAGE_LAST <<<"$PAGE_LINES"

# render.php prints each error on a line of its own (a failed ROLLBACK comes after
# the page); still find one after output that did not end with a newline.
ERRORS="$(outside_page | LC_ALL=C sed -n 's/^.*@@JBCC error=//p')" ||
    die "could not look for errors in the WP-CLI output (awk or sed failed)"
if [ -n "$ERRORS" ]; then
    printf '%s\n' "$ERRORS" | LC_ALL=C sed 's/^/run.sh: /' >&2
    case "$ERRORS" in
        *"The page stopped"*)
            echo "run.sh: the WP-CLI output (exit $WP_RC) ends with:" >&2
            show_output 10 ;;
    esac
    exit 2
fi
if [ "$PAGE_FIRST" -eq 0 ]; then
    echo "run.sh: no rendered page in the WP-CLI output (exit $WP_RC). Last lines:" >&2
    show_output 15
    exit 2
fi
# A failure after the page, e.g. a fatal error in the "shutdown" action, which also
# skips render.php's ROLLBACK (the database drops the open transaction instead).
if [ "$WP_RC" -ne 0 ]; then
    echo "run.sh: WP-CLI failed (exit $WP_RC) after printing the page; not using it. Output outside the page:" >&2
    show_output 15
    exit 2
fi

LC_ALL=C awk -v b="$PAGE_FIRST" -v e="$PAGE_LAST" 'NR > b && NR < e' "$OUT" >"$HTML" ||
    die "could not take the page out of the WP-CLI output"
INFO="$(outside_page | LC_ALL=C sed -n 's/^@@JBCC \([a-z_]*\)=/\1: /p')" ||
    die "could not read the info lines in the WP-CLI output (awk or sed failed)"
STATUS="$(LC_ALL=C sed -n 's/^status: //p' <<<"$INFO")" ||
    die "could not read the status in the WP-CLI output (sed failed)"
[ -z "$INFO" ] || printf '%s\n' "$INFO"
STATUS="${STATUS%%$'\n'*}"
case "$STATUS" in
    200) ;;
    404) echo "run.sh: WARNING: the page is a 404 (a draft or a wrong --path?)" >&2 ;;
    *) echo "run.sh: WARNING: the page answered with status ${STATUS:-unknown}, not 200 (an error or maintenance page?)" >&2 ;;
esac
if [ -n "$SAVE_HTML" ]; then
    cp "$HTML" "$SAVE_HTML" || die "could not write $SAVE_HTML"
    echo "html: $SAVE_HTML"
fi
echo

python3 -I "$HERE/head-report.py" "$HTML" "${CHECKS[@]+"${CHECKS[@]}"}"
