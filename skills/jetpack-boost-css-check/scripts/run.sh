#!/usr/bin/env bash
# run.sh — Render a page through an inactive Jetpack Boost (CSS concatenation +
# Critical CSS async loading) with WP-CLI, then list and check its stylesheets.
#
# Usage:
#   bash run.sh [options] [checks]
#
# Options:
#   --wp CMD            WP-CLI command, split on spaces (default: "wp"; Studio: "studio wp")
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
#             2 could not render (Boost missing or active, redirect, fatal error, no HTML).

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
# The WP-CLI output without the @@JBCC lines, kept short: the first PHP fatal error
# (its message can sit above a long stack trace, or at the end of a long line), then
# the last $1 lines, each cut to 300 characters (a half-rendered page can be one line).
show_output() {
    {
        grep -m 1 -oE '(Fatal|Parse) error.*' "$OUT"
        grep -v '@@JBCC' "$OUT" | grep -v '^[[:space:]]*$' | tail -n "$1"
    } | cut -c 1-300 | sed 's/^/  | /' >&2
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

# render.php prints its error on a line of its own; still find it after output
# that did not end with a newline.
ERROR="$(sed -n 's/^.*@@JBCC error=//p' "$OUT" | head -1)"
if [ -n "$ERROR" ]; then
    echo "run.sh: $ERROR" >&2
    case "$ERROR" in
        "The page stopped"*)
            echo "run.sh: the WP-CLI output (exit $WP_RC) ends with:" >&2
            show_output 10 ;;
    esac
    exit 2
fi
if ! grep -q '^@@JBCC-HTML-BEGIN@@$' "$OUT" || ! grep -q '^@@JBCC-HTML-END@@$' "$OUT"; then
    echo "run.sh: no rendered page in the WP-CLI output (exit $WP_RC). Last lines:" >&2
    show_output 15
    exit 2
fi

awk '/^@@JBCC-HTML-END@@$/{f=0} f{print} /^@@JBCC-HTML-BEGIN@@$/{f=1}' "$OUT" >"$HTML"
sed -n 's/^@@JBCC \([a-z_]*\)=/\1: /p' "$OUT"
if grep -q '^@@JBCC status=404$' "$OUT"; then
    echo "run.sh: WARNING: the page is a 404 (a draft or a wrong --path?)" >&2
fi
if [ -n "$SAVE_HTML" ]; then
    cp "$HTML" "$SAVE_HTML" || die "could not write $SAVE_HTML"
    echo "html: $SAVE_HTML"
fi
echo

python3 -I "$HERE/head-report.py" "$HTML" "${CHECKS[@]+"${CHECKS[@]}"}"
