#!/usr/bin/env bash
# Scenario tests for head-report.py with fixture HTML (no WordPress, no network).
# Usage: bash test-head-report.sh [path/to/head-report.py]
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/head-report.py}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the
# writer with SIGPIPE, and a match reads as none (hasnt would pass).
has() { if grep -qE -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line matching '$2')"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
hasnt() { if grep -qE -- "$2" <<<"$OUT"; then bad "$1 (unexpected line matching '$2')"; else ok "$1"; fi }
run() { OUT="$(python3 -I "$SCRIPT" "$@" 2>&1)"; RC=$?; }

# What Boost produces with Critical CSS and concatenation on, the theme CSS inline after global styles.
cat >"$W/boost.html" <<'HTML'
<!DOCTYPE html><html><head>
<style id="jetpack-boost-critical-css">body{margin:0}</style>
<noscript><link rel='stylesheet' id='all-css-abc' href='http://example.test/_jb_static/??x' type='text/css' media='all' /></noscript><link data-media="all" onload="this.media=this.dataset.media" rel='stylesheet' id='all-css-abc' href='http://example.test/_jb_static/??x' type='text/css' media='not all' />
<link rel='stylesheet' id='static-css-def' href='http://example.test/wp-content/boost-cache/static/abc.min.css' media='all' />
<style id="global-styles-inline-css">:root{}</style>
<noscript><link rel='stylesheet' id='fonts-css' href='https://fonts.example/css' media='all' /></noscript><link data-media="all" onload="x" rel='stylesheet' id='fonts-css' href='https://fonts.example/css' media='not all' />
<style id="theme-inline-css">.a{}</style>
<link rel="stylesheet" id="theme-link-css" href="http://example.test/theme.css" media="all">
</head><body>
<style id="late-inline-css">.b{}</style>
</body></html>
HTML

run "$W/boost.html"
status "a page without checks exits 0" 0
has "lists the Critical CSS first" '^  0  head   style  jetpack-boost-critical-css'
has "marks the <noscript> copy of a concatenated link" '^  1  head   link   all-css-abc +noscript concat$'
has "marks the async concatenated link" '^  2  head   link   all-css-abc +async concat$'
has "recognises the static cache URL as concatenated" 'static-css-def +concat$'
has "a plain link has no flags" 'theme-link-css$'
has "a style after <body> is listed as body" '^ *[0-9]+  body   style  late-inline-css'
hasnt "prints no summary without checks" 'checks passed'

run "$W/boost.html" --present jetpack-boost-critical-css --absent anchor-base-theme-css \
    --after global-styles-inline-css:theme-inline-css --async 'all-css-*' --not-async theme-inline-css \
    --not-async theme-link-css
status "passing checks exit 0" 0
has "summarises the passed checks" '^6/6 checks passed$'
has "globs match the concatenated bundle" '^PASS  --async all-css-\*'

run "$W/boost.html" --after theme-inline-css:global-styles-inline-css
status "a reversed order fails" 1
has "shows both positions" 'FAIL  --after theme-inline-css:global-styles-inline-css  \(theme-inline-css #7, global-styles-inline-css #4\)'

run "$W/boost.html" --after global-styles-inline-css:missing-css
status "--after with a missing ID fails" 1
has "names the missing ID" 'not found: missing-css'

run "$W/boost.html" --after 'all-css-*:global-styles-inline-css'
status "--after ignores the <noscript> copy when ordering" 0

run "$W/boost.html" --after '*-inline-css:fonts-css'
status "--after fails when one of several A comes after B" 1
has "--after compares the last A with the first B" '\(\*-inline-css #9, fonts-css #6\)'

run "$W/boost.html" --after 'fonts-css:*-inline-css'
status "--after fails when one of several B comes before A" 1
has "--after reports the first B" '\(fonts-css #6, \*-inline-css #4\)'

run "$W/boost.html" --not-async fonts-css
status "--not-async fails for a link Boost made async" 1
has "--not-async points at the async link and its <noscript> copy" 'async or <noscript> copy at #6, #5'

run "$W/boost.html" --async theme-link-css
status "--async fails for a render-blocking link" 1

run "$W/boost.html" --async theme-inline-css
status "--async fails when only a <style> matches" 1
has "--async says no link matched" 'no matching <link>'

run "$W/boost.html" --absent fonts-css
status "--absent counts the <noscript> copy too" 1

run "$W/boost.html" --present missing-css
status "--present fails for a missing ID" 1

run "$W/boost.html" --absent missing-css --present fonts-css --absent all-css-abc
status "one failing check among passing ones exits 1" 1
has "counts the passed checks" '^2/3 checks passed$'

# Boost's async <link> has both media="not all" and data-media; one half alone is not async.
cat >"$W/half-async.html" <<'HTML'
<html><head>
<link rel="stylesheet" id="data-media-only-css" href="/a.css" media="all" data-media="all">
<link rel="stylesheet" id="not-all-only-css" href="/b.css" media="not all">
</head><body></body></html>
HTML
run "$W/half-async.html"
has "data-media with media=\"all\" is not marked async" '^  0  head   link   data-media-only-css$'
has "media=\"not all\" without data-media is not marked async" '^  1  head   link   not-all-only-css$'
run "$W/half-async.html" --async data-media-only-css
status "--async fails for data-media with media=\"all\"" 1
run "$W/half-async.html" --async not-all-only-css
status "--async fails for media=\"not all\" without data-media" 1
run "$W/half-async.html" --not-async data-media-only-css --not-async not-all-only-css
status "--not-async passes for a link with only one half of Boost's markup" 0

# A media query is case-insensitive, and its spacing is free.
cat >"$W/media-case.html" <<'HTML'
<html><head>
<link rel="stylesheet" id="upper-css" href="/u.css" media="NOT ALL" data-media="all">
<link rel="stylesheet" id="spaced-css" href="/s.css" media=" not  all " data-media="all">
</head><body></body></html>
HTML
run "$W/media-case.html"
has "media=\"NOT ALL\" with data-media is marked async" '^  0  head   link   upper-css +async$'
has "media=\" not  all \" with data-media is marked async" '^  1  head   link   spaced-css +async$'
run "$W/media-case.html" --async upper-css --async spaced-css
status "--async passes for media in another case or spacing" 0

cat >"$W/noscript-only.html" <<'HTML'
<html><head><noscript><link rel="stylesheet" id="only-css" href="/x.css"></noscript></head><body></body></html>
HTML
run "$W/noscript-only.html" --present only-css
status "--present ignores an element that is only inside <noscript>" 1

cat >"$W/rel.html" <<'HTML'
<html><head><link rel="preload stylesheet" id="multi-css" href="/x.css"><link rel="preload" id="font-preload" href="/f.woff2"></head><body></body></html>
HTML
run "$W/rel.html"
has "a rel with several values that include stylesheet is listed" 'multi-css'
hasnt "a preload link is not listed" 'font-preload'

printf '<html><head><title>x</title></head><body><p>no css</p></body></html>\n' >"$W/none.html"
run "$W/none.html"
status "a page without stylesheets exits 2" 2
run "$W/none.html" --absent theme-css --absent 'all-css-*'
status "a page without stylesheets passes --absent checks alone" 0
has "--absent alone: warns that the page has no stylesheet" 'WARNING: no <link rel=stylesheet> or <style> in the page'
has "--absent alone: runs the checks" '^2/2 checks passed$'
run "$W/none.html" --absent theme-css --present theme-inline-css
status "a page without stylesheets exits 2 when another check comes with --absent" 2
hasnt "another check with --absent: runs no check" 'checks passed'

run "$W/missing.html"
status "an unreadable file exits 2" 2

run "$W/boost.html" --after no-colon
status "--after without a colon fails" 1
has "--after explains the format" 'expected A:B'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
