#!/usr/bin/env bash
# Scenario tests for release-bump.sh on a throwaway plugin repository with
# two bare remotes (origin = fork, upstream = canonical), a fake gh and a fake
# npm. No network. Usage: bash test-release-bump.sh [path/to/release-bump.sh]
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/release-bump.sh}"
case "$SCRIPT" in /*) ;; *) SCRIPT="$PWD/$SCRIPT" ;; esac
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0
TAB="$(printf '\t')"

ok()   { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad()  { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; [ -z "${OUT:-}" ] || printf '%s\n' "$OUT" | LC_ALL=C sed 's/^/         | /' | head -20; }
check() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1"; fi; }
run()   { OUT="$("$SCRIPT" "$@" 2>&1)"; RC=$?; }
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the
# writer with SIGPIPE, and a match reads as none (a check for an absent line would pass).
# LC_ALL=C: $OUT can hold bytes that are not UTF-8 (== invalid UTF-8), which `.` and
# [^...] do not match in a UTF-8 locale.
has()   { LC_ALL=C grep -qE -- "$1" <<<"$OUT"; }

# ---- fixtures ------------------------------------------------------------
git init -q --bare "$W/upstream.git"
git init -q --bare "$W/origin.git"
git clone -q "$W/origin.git" "$W/repo" 2>/dev/null
cd "$W/repo"
git config user.email t@example.com
git config user.name tester
git remote add upstream "$W/upstream.git"
git checkout -q -b main

cat > my-plugin.php <<'EOF'
<?php
/**
 * Plugin Name: My Plugin
 * Version: 1.2.3
 */
define( 'MP_VERSION', '1.2.3' );

/**
 * Shipped in the 1.2.3 cycle.
 *
 * @since 1.2.3
 */
function mp_boot() {}
new WC_AM_Client_2_12_2( __FILE__, null, 188, '1.2.3', 'plugin', 'https://example.com/', 'My Plugin', 'mp' );
EOF
cat > readme.txt <<'EOF'
=== My Plugin ===
Contributors: tester
Stable tag: 1.2.3
License: GPLv2 or later

== Description ==

A plugin.

== Changelog ==

= 1.2.3 - 2026-01-01 =
* **Fixed** - Something that was broken (#5)

= 1.2.2 - 2025-12-01 =
* **Added** - The first thing

== Upgrade Notice ==

= 1.2.3 =
Nothing special.
EOF
cat > package.json <<'EOF'
{
  "name": "my-plugin",
  "version": "1.2.3",
  "scripts": {
    "version": "echo hook-must-not-run && exit 1"
  }
}
EOF
cat > package-lock.json <<'EOF'
{
  "name": "my-plugin",
  "version": "1.2.3",
  "lockfileVersion": 3,
  "packages": {
    "": {
      "name": "my-plugin",
      "version": "1.2.3"
    },
    "node_modules/dep": {
      "version": "1.2.3"
    }
  }
}
EOF
printf -- '- **Version**: 1.2.3 | **PHP**: 8.3+\n- Delivery meta is stored as entered since 1.2.3 (pitfall, must stay)\n- 現バージョン: 1.2.3\n- 1.2.3 までの版は手数料が 0 円になっていた（落とし穴、残す）\n' > CLAUDE.md
mkdir -p docs includes tests i18n .github/workflows
printf 'Shipped in 1.2.3.\nVersion 1.2.30 is unrelated and 11.2.3 too.\n' > docs/notes.md
cat > includes/class-foo.php <<'EOF'
<?php
/**
 * @since 1.2.3
 * @version 1.2.3
 */
class MP_Foo {
	const VERSION = '1.2.3';
}
EOF
# a class with its own @version that happens to equal the release: not a carrier
cat > includes/class-baz.php <<'EOF'
<?php
/**
 * @version 1.2.3
 */
class MP_Baz {}
EOF
printf '<?php\n$this->assertSame( "1.2.3", MP_VERSION );\n' > tests/test-x.php
printf '"Project-Id-Version: My Plugin 1.2.3\\n"\n' > i18n/my-plugin.pot
git add -A && git commit -q -m init
git tag v1.2.2
git tag v1.2.3
git tag 1.2.3
git push -q -u origin main 2>/dev/null
git push -q upstream main --tags 2>/dev/null
git remote set-head upstream main
git remote set-head origin main
INIT="$(git rev-parse HEAD)"

merge_pr() { # number, branch, file, content -> merge sha in $SHA
	git checkout -q -b "$2" main
	mkdir -p "$(dirname "$3")"
	printf '%s\n' "$4" >> "$3"
	git add -A && git commit -q -m "$2 change"
	git checkout -q main
	git merge -q --no-ff -m "Merge pull request #$1 from x/$2" "$2"
	SHA="$(git rev-parse HEAD)"
}
merge_pr 10 f10 includes/class-foo.php "// __( 'New string', 'mp' );"; S10="$SHA"
merge_pr 11 f11 docs/notes.md "More notes."; S11="$SHA"
merge_pr 12 f12 .github/workflows/ci.yml "name: ci"; S12="$SHA"
git push -q upstream main 2>/dev/null
# a commit that is not on main at all (PR "merged" into another base)
git checkout -q -b stray main && printf 'x\n' > stray.txt && git add -A && git commit -q -m stray && S13="$(git rev-parse HEAD)" && git checkout -q main

# ---- fakes ---------------------------------------------------------------
mkdir -p "$W/bin"
cat > "$W/bin/gh" <<'EOF'
#!/usr/bin/env bash
# `gh pr list ... --jq` output as the real --jq would print it: number, sha, issues, title, files.
if [ "$1 $2" = "pr list" ]; then printf '%b' "${FAKE_PRS:-}"; exit 0; fi
echo "unexpected gh call: $*" >&2; exit 99
EOF
cat > "$W/bin/npm" <<'EOF'
#!/usr/bin/env bash
# fake `npm version <v> --no-git-tag-version ...`: rewrite package.json and the
# two top-level versions of package-lock.json, like npm does.
[ "$1" = version ] || { echo "unexpected npm call: $*" >&2; exit 99; }
v="$2"
case "$*" in *--ignore-scripts*) ;; *) echo "scripts not ignored" >&2; exit 98 ;; esac
for f in package.json package-lock.json; do
  [ -f "$f" ] || continue
  awk -v v="$v" '/^(  |      )"version": "/ && n < 2 { sub(/"version": "[^"]*"/, "\"version\": \"" v "\""); n++ } { print }' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done
EOF
chmod +x "$W/bin/gh" "$W/bin/npm"
export PATH="$W/bin:$PATH"
# empty fields are "-", as the script's --jq filter prints them
export FAKE_PRS="9${TAB}${INIT}${TAB}-${TAB}old: in the tag${TAB}my-plugin.php
10${TAB}${S10}${TAB}7${TAB}fix: the thing${TAB}includes/class-foo.php
11${TAB}${S11}${TAB}-${TAB}docs: notes${TAB}docs/notes.md
12${TAB}${S12}${TAB}-${TAB}ci: workflow${TAB}.github/workflows/ci.yml
13${TAB}${S13}${TAB}-${TAB}stray: not on main${TAB}stray.txt
"

# ---- detect --------------------------------------------------------------
echo "== detect"
run detect
[ "$RC" -eq 0 ]; check "detect succeeds" $?
has '^PLUGIN_FILE=my-plugin.php$'; check "finds the main plugin file by its header" $?
has '^VERSION=1\.2\.3$'; check "reads the current version" $?
has '^PREVIOUS_TAG=1\.2\.3$'; check "unprefixed tag beats v1.2.3 and v1.2.2" $?
has '^REMOTE=upstream$' && has '^DEFAULT_BRANCH=main$'; check "canonical remote is upstream, default branch main" $?
[ "$(printf '%s\n' "$OUT" | grep -c '^CARRIER')" -eq 9 ]; check "9 carriers (header, define, WC_AM_Client, @version, const, Stable tag, package.json, CLAUDE.md x2)" $?
has "^CARRIER${TAB}my-plugin.php${TAB}4${TAB}" && has "^CARRIER${TAB}my-plugin.php${TAB}6${TAB}"; check "header and define of the plugin file are carriers" $?
has "^CARRIER${TAB}my-plugin.php${TAB}14${TAB}new WC_AM_Client"; check "the WC_AM_Client version argument is a carrier" $?
has "^CARRIER${TAB}includes/class-foo.php${TAB}7${TAB}"; check "class constant is a carrier" $?
has "^CARRIER${TAB}includes/class-foo.php${TAB}4${TAB} \* @version 1\.2\.3$"; check "@version in a file that holds a carrier is a carrier" $?
! has "class-baz"; check "@version in a file without a carrier is not listed" $?
has "^CARRIER${TAB}CLAUDE.md${TAB}1${TAB}" && has "^MENTION${TAB}CLAUDE.md${TAB}2${TAB}"; check "CLAUDE.md: the Version line is a carrier, a 'since x.y.z' pitfall is a mention" $?
has "^CARRIER${TAB}CLAUDE.md${TAB}3${TAB}- 現バージョン" && has "^MENTION${TAB}CLAUDE.md${TAB}4${TAB}"; check "CLAUDE.md: '現バージョン: x.y.z' is a carrier, Japanese prose a mention" $?
has "^MENTION${TAB}docs/notes.md${TAB}1${TAB}" && has "^MENTION${TAB}tests/test-x.php${TAB}"; check "docs and tests only mention the version" $?
has "^MENTION${TAB}my-plugin.php${TAB}9${TAB}"; check "prose in the plugin file is a mention, not a carrier" $?
! has '@since'; check "@since lines are not listed" $?
! has "= 1\.2\.3 - 2026" ; check "changelog headings are not listed" $?
! has "^MENTION${TAB}docs/notes.md${TAB}2${TAB}" ; check "1.2.30 and 11.2.3 do not match 1.2.3" $?
! has "^(CARRIER|MENTION)${TAB}[^${TAB}]*\.pot${TAB}" ; check ".pot files hold no carriers and no mentions" $?
run detect --version 1.3.0
has '^RELEASE_BRANCH=release/1\.3\.0$' && has '^NEW_VERSION=1\.3\.0$'; check "--version adds the release branch name" $?
git tag -d 1.2.3 v1.2.3 >/dev/null
run detect
has '^PREVIOUS_TAG=v1\.2\.2$' && has '^WARN=.*v prefix'; check "v-prefixed previous tag is reported with a warning" $?
git tag 1.2.3 "$INIT" && git tag v1.2.3 "$INIT"
printf '{\n\t"name": "my-plugin",\n\t"version": "1.2.3",\n\t"scripts": {\n\t\t"version": "1.2.3"\n\t}\n}\n' > package.json
run detect
has "^CARRIER${TAB}package.json${TAB}3${TAB}" && has "^MENTION${TAB}package.json${TAB}5${TAB}"; check "tab-indented package.json: top-level version is a carrier, nested one a mention" $?
# issue #83: payjp-for-wc indents package.json with four spaces
printf '{\n    "name": "my-plugin",\n    "version": "1.2.3",\n    "scripts": {\n        "version": "1.2.3"\n    }\n}\n' > package.json
run detect
has "^CARRIER${TAB}package.json${TAB}3${TAB}" && has "^MENTION${TAB}package.json${TAB}5${TAB}"; check "four-space package.json: top-level version is a carrier, nested one a mention" $?
# the step is the file's own: four spaces in a two-space file are nested
printf '{\n  "name": "my-plugin",\n  "version": "1.2.3",\n  "scripts": {\n    "version": "1.2.3"\n  }\n}\n' > package.json
run detect
has "^CARRIER${TAB}package.json${TAB}3${TAB}" && has "^MENTION${TAB}package.json${TAB}5${TAB}"; check "two-space package.json: a four-space (nested) version is a mention" $?
# composer.json reads its own step, not package.json's (two spaces here)
git checkout -q -- package.json
printf '{\n    "name": "me/my-plugin",\n    "version": "1.2.3"\n}\n' > composer.json
git add composer.json
run detect
has "^CARRIER${TAB}composer.json${TAB}3${TAB}"; check "four-space composer.json next to a two-space package.json: its version is a carrier" $?
git rm -q -f composer.json

# ---- bump ----------------------------------------------------------------
echo "== bump"
printf '* **Fixed** - Entry one (#10)\n\n* **Changed** - Entry two\n' > "$W/entries.md"
echo dirty > dirty.txt
run bump 1.3.0 --entries "$W/entries.md"
[ "$RC" -ne 0 ] && has 'working tree has changes'; check "refuses a dirty tree" $?
rm dirty.txt
run bump v1.3.0
[ "$RC" -ne 0 ] && has 'not x.y.z'; check "refuses a v prefix" $?
run bump 1.3.0 --date 2026/02/01
[ "$RC" -ne 0 ] && has 'YYYY-MM-DD'; check "refuses a malformed date" $?

run bump 1.3.0 --date 2026-02-01 --entries "$W/entries.md"
[ "$RC" -eq 0 ]; check "bump succeeds" $?
grep -q '^ \* Version: 1.3.0$' my-plugin.php && grep -q "define( 'MP_VERSION', '1.3.0' );" my-plugin.php; check "plugin header and constant bumped" $?
grep -q '@since 1.2.3' my-plugin.php && grep -q '@since 1.2.3' includes/class-foo.php; check "@since docblocks untouched" $?
grep -q 'Shipped in the 1.2.3 cycle' my-plugin.php; check "prose mention in the plugin file untouched" $?
grep -q "const VERSION = '1.3.0';" includes/class-foo.php; check "class constant bumped" $?
grep -q "188, '1.3.0', 'plugin'" my-plugin.php; check "WC_AM_Client version argument bumped" $?
grep -q '^ \* @version 1.3.0$' includes/class-foo.php && grep -q '^ \* @version 1.2.3$' includes/class-baz.php; check "@version bumped next to the class constant, a class's own @version untouched" $?
grep -q '^Stable tag: 1.3.0$' readme.txt; check "Stable tag bumped" $?
grep -q '"version": "1.3.0"' package.json; check "package.json bumped (via npm)" $?
[ "$(grep -c '"version": "1.3.0"' package-lock.json)" -eq 2 ] && grep -q '"version": "1.2.3"' package-lock.json; check "package-lock.json: root and packages[\"\"] bumped, dependency version untouched" $?
grep -q 'Version\*\*: 1.3.0' CLAUDE.md && grep -q 'since 1.2.3 (pitfall' CLAUDE.md; check "CLAUDE.md: version line bumped, pitfall prose untouched" $?
grep -q '^- 現バージョン: 1.3.0$' CLAUDE.md && grep -q '^- 1.2.3 までの版' CLAUDE.md; check "CLAUDE.md: '現バージョン' bumped, Japanese prose untouched" $?
grep -q 'Shipped in 1.2.3' docs/notes.md && grep -q '"1.2.3"' tests/test-x.php; check "docs and tests untouched" $?
grep -q '1.2.3' i18n/my-plugin.pot; check ".pot untouched" $?
EXPECT="$(cat <<'EOF'
== Changelog ==

= 1.3.0 - 2026-02-01 =
* **Fixed** - Entry one (#10)
* **Changed** - Entry two

= 1.2.3 - 2026-01-01 =
EOF
)"
[ "$(awk '/^== Changelog ==/{f=1} f' readme.txt | head -7)" = "$EXPECT" ]; check "changelog heading, entries and blank lines are exactly right" $?
grep -q '^= 1.2.3 =$' readme.txt && grep -q 'Nothing special' readme.txt; check "Upgrade Notice untouched" $?
git diff --quiet -- docs tests i18n includes/class-baz.php; check "no other file changed" $?
run bump 1.3.0 --allow-dirty
[ "$RC" -ne 0 ] && has 'already at 1.3.0'; check "refuses to bump to the current version" $?
git checkout -q -- . && printf '\n= 1.4.0 - 2026-03-01 =\n' > "$W/x"
run bump 1.4.0 --date 2026-03-01
[ "$RC" -eq 0 ] && grep -q '^= 1.4.0 - 2026-03-01 =$' readme.txt; check "bump without --entries writes an empty block" $?
git checkout -q -- .
run bump 1.3.0
[ "$RC" -eq 0 ] && grep -q "^= 1.3.0 - $(date +%Y-%m-%d) =$" readme.txt; check "default date is today" $?
git checkout -q -- .
( PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v git)")"; export PATH; command -v npm >/dev/null && exit 3; "$SCRIPT" bump 1.3.0 --date 2026-02-01 >"$W/nonpm.out" 2>&1 )
RC=$?; OUT="$(cat "$W/nonpm.out")"
[ "$RC" -eq 0 ] && grep -q '"version": "1.3.0"' package.json && [ "$(grep -c '"version": "1.3.0"' package-lock.json)" -eq 2 ] && grep -q 'hook-must-not-run' package.json && has 'package-lock.json: rewritten without npm'; check "without npm the package files are rewritten directly" $?
git checkout -q -- .
printf '{\n\t"name": "my-plugin",\n\t"version": "1.2.3",\n\t"packages": {\n\t\t"": {\n\t\t\t"version": "1.2.3"\n\t\t},\n\t\t"node_modules/dep": {\n\t\t\t"version": "1.2.3"\n\t\t}\n\t}\n}\n' > package-lock.json
git add package-lock.json && git commit -q -m "tab lock"
( PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v git)")"; export PATH; "$SCRIPT" bump 1.3.0 --date 2026-02-01 >"$W/nonpm.out" 2>&1 )
RC=$?; OUT="$(cat "$W/nonpm.out")"
[ "$RC" -eq 0 ] && [ "$(grep -c '"version": "1.3.0"' package-lock.json)" -eq 2 ] && [ "$(sed -n '9p' package-lock.json)" = "$(printf '\t\t\t"version": "1.2.3"')" ]; check "without npm a tab-indented lock file: root and packages[\"\"] bumped, dependency untouched" $?
git checkout -q -- . && git reset -q --hard HEAD~1
# issue #83: four-space package.json and lock file (payjp-for-wc); without the fix
# bump said DONE and left both at the old version ("lines none")
printf '{\n    "name": "my-plugin",\n    "version": "1.2.3",\n    "scripts": {\n        "version": "echo hook-must-not-run && exit 1"\n    }\n}\n' > package.json
printf '{\n    "name": "my-plugin",\n    "version": "1.2.3",\n    "lockfileVersion": 3,\n    "packages": {\n        "": {\n            "name": "my-plugin",\n            "version": "1.2.3"\n        },\n        "node_modules/dep": {\n            "version": "1.2.3"\n        }\n    }\n}\n' > package-lock.json
git add package.json package-lock.json && git commit -q -m "four-space package files"
( PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v git)")"; export PATH; "$SCRIPT" bump 1.3.0 --date 2026-02-01 >"$W/nonpm.out" 2>&1 )
RC=$?; OUT="$(cat "$W/nonpm.out")"
[ "$RC" -eq 0 ] && [ "$(sed -n '3p' package.json)" = '    "version": "1.3.0",' ] && grep -q 'hook-must-not-run' package.json; check "without npm a four-space package.json: top-level version bumped, scripts untouched" $?
[ "$(sed -n '3p' package-lock.json)" = '    "version": "1.3.0",' ] && [ "$(sed -n '8p' package-lock.json)" = '            "version": "1.3.0"' ] && [ "$(sed -n '11p' package-lock.json)" = '            "version": "1.2.3"' ] && has 'package-lock.json: rewritten without npm \(lines 3 8\)'; check "without npm a four-space lock file: root and packages[\"\"] bumped, dependency untouched" $?
git checkout -q -- . && git reset -q --hard HEAD~1
# PR #84 review: the lock file's lines are chosen by where they sit, not as the
# first two matches. A v1 lock file has no packages[""] and keeps its
# dependencies three steps in; a dependency may also come before packages[""].
# Each scene puts a dependency of the same version where the first two matches
# would pick it.
expect() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
nonpm_bump() { # $1 = lock file contents (printf format)
	# shellcheck disable=SC2059
	printf "$1" > package-lock.json
	git add package-lock.json && git commit -q -m "lock"
	( PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v git)")"; export PATH; command -v npm >/dev/null && exit 3; "$SCRIPT" bump 1.3.0 --date 2026-02-01 >"$W/nonpm.out" 2>&1 )
	RC=$?; OUT="$(cat "$W/nonpm.out")"
}
lock_lines() { # $1 = the reported lines ("3 11"), then <line>:<text> of package-lock.json
	local want="$1" pair; shift
	if [ "$RC" -ne 0 ] || ! has "package-lock\\.json: rewritten without npm \\(lines $want\\)\$"; then return 1; fi
	for pair in "$@"; do [ "$(sed -n "${pair%%:*}p" package-lock.json)" = "${pair#*:}" ] || return 1; done
}
nonpm_bump '{\n  "name": "my-plugin",\n  "version": "1.2.3",\n  "lockfileVersion": 3,\n  "packages": {\n    "node_modules/dep": {\n      "version": "1.2.3"\n    },\n    "": {\n      "name": "my-plugin",\n      "version": "1.2.3"\n    }\n  }\n}\n'
expect "without npm a dependency before packages[\"\"]: root and packages[\"\"] bumped, dependency untouched" \
	lock_lines '3 11' '3:  "version": "1.3.0",' '7:      "version": "1.2.3"' '11:      "version": "1.3.0"'
git checkout -q -- . && git reset -q --hard HEAD~1
nonpm_bump '{\n  "name": "my-plugin",\n  "version": "1.2.3",\n  "lockfileVersion": 1,\n  "requires": true,\n  "dependencies": {\n    "dep": {\n      "version": "1.2.3",\n      "resolved": "https://registry.npmjs.org/dep/-/dep-1.2.3.tgz"\n    }\n  }\n}\n'
expect "without npm a v1 lock file: root bumped, a dependency of the same version untouched" \
	lock_lines '3' '3:  "version": "1.3.0",' '8:      "version": "1.2.3",'
git checkout -q -- . && git reset -q --hard HEAD~1
nonpm_bump '{\n    "name": "my-plugin",\n    "version": "1.2.3",\n    "lockfileVersion": 1,\n    "requires": true,\n    "dependencies": {\n        "dep": {\n            "version": "1.2.3",\n            "resolved": "https://registry.npmjs.org/dep/-/dep-1.2.3.tgz"\n        }\n    }\n}\n'
expect "without npm a four-space v1 lock file: root bumped, a dependency of the same version untouched" \
	lock_lines '3' '3:    "version": "1.3.0",' '8:            "version": "1.2.3",'
git checkout -q -- . && git reset -q --hard HEAD~1
# issue #87 moved the search into lock_version_lines(), which prints both lines
# whatever they hold: bump still rewrites, and reports, only a line at the old version
nonpm_bump '{\n  "name": "my-plugin",\n  "version": "1.2.3",\n  "lockfileVersion": 3,\n  "packages": {\n    "": {\n      "name": "my-plugin",\n      "version": "9.9.9"\n    }\n  }\n}\n'
expect "without npm a packages[\"\"] at another version is left alone and not reported" \
	lock_lines '3' '3:  "version": "1.3.0",' '8:      "version": "9.9.9"'
git checkout -q -- . && git reset -q --hard HEAD~1
# CRLF line endings (a Windows checkout): the lines that open "packages" and ""
# end in a carriage return, and the rewritten lines keep theirs
CR="$(printf '\r')"
nonpm_bump '{\r\n  "name": "my-plugin",\r\n  "version": "1.2.3",\r\n  "lockfileVersion": 3,\r\n  "packages": {\r\n    "": {\r\n      "name": "my-plugin",\r\n      "version": "1.2.3"\r\n    },\r\n    "node_modules/dep": {\r\n      "version": "1.2.3"\r\n    }\r\n  }\r\n}\r\n'
expect "without npm a CRLF lock file: root and packages[\"\"] bumped, dependency untouched, line endings kept" \
	lock_lines '3 8' "3:  \"version\": \"1.3.0\",$CR" "8:      \"version\": \"1.3.0\"$CR" "11:      \"version\": \"1.2.3\"$CR"
git checkout -q -- . && git reset -q --hard HEAD~1

# ---- add-entries ---------------------------------------------------------
echo "== add-entries"
printf '* **Fixed** - Something that was broken (#5)\n* **Security** - New line (#10)\n' > "$W/more.md"
run add-entries "$W/more.md"
[ "$RC" -eq 0 ] && has '1 new line'; check "adds only the line that is not there yet" $?
EXPECT="$(cat <<'EOF'
= 1.2.3 - 2026-01-01 =
* **Fixed** - Something that was broken (#5)
* **Security** - New line (#10)

= 1.2.2 - 2025-12-01 =
EOF
)"
[ "$(awk '/^= 1.2.3 - /{f=1} f' readme.txt | head -5)" = "$EXPECT" ]; check "new line sits after the last bullet, blank line kept" $?
run add-entries "$W/more.md"
[ "$RC" -eq 0 ] && has '0 new line'; check "second run adds nothing" $?
printf '* **Added** - Into the old block\n' > "$W/old.md"
run add-entries "$W/old.md" --version 1.2.2
[ "$RC" -eq 0 ] && [ "$(awk '/^= 1.2.2 - /{f=1} f' readme.txt | sed -n '3p')" = '* **Added** - Into the old block' ]; check "--version targets an older block" $?
run add-entries "$W/old.md" --version 9.9.9
[ "$RC" -ne 0 ] && has 'no changelog heading for 9.9.9'; check "unknown version is refused" $?
git checkout -q -- readme.txt
printf '== Changelog ==\n\n= 1.2.3 - 2026-01-01 =\n* only\n' > readme.txt
run add-entries "$W/old.md"
[ "$RC" -eq 0 ] && [ "$(tail -1 readme.txt)" = '* **Added** - Into the old block' ]; check "a block at the end of the file gets the line appended" $?
git checkout -q -- readme.txt

# ---- prs -----------------------------------------------------------------
echo "== prs"
run prs
[ "$RC" -eq 0 ]; check "prs succeeds" $?
[ "$(printf '%s\n' "$OUT" | grep -c "^1[0-9]${TAB}")" -eq 3 ]; check "3 PRs after the tag (#9 in the tag and #13 off main are dropped)" $?
has "^10${TAB}code${TAB}${S10:0:7}${TAB}7${TAB}no${TAB}fix: the thing$"; check "#10: code, linked issue 7, not referenced" $?
has "^11${TAB}docs${TAB}" && has "^12${TAB}ci${TAB}"; check "#11 is docs, #12 is ci" $?
run prs --skip 10,12
has "^10${TAB}code${TAB}[0-9a-f]{7}${TAB}7${TAB}skip${TAB}"; check "--skip marks the PR" $?
printf '* **Fixed** - Fixed the thing (#7)\n' > "$W/e7.md"
"$SCRIPT" add-entries "$W/e7.md" >/dev/null
run prs
has "^10${TAB}code${TAB}[0-9a-f]{7}${TAB}7${TAB}yes${TAB}"; check "an entry citing the linked issue counts as referenced" $?
git checkout -q -- readme.txt
run prs --since v1.2.2
[ "$RC" -eq 0 ] && [ "$(printf '%s\n' "$OUT" | grep -c "^1[0-9]${TAB}")" -eq 3 ]; check "--since accepts a v-prefixed tag" $?
run prs --since no-such-tag
[ "$RC" -ne 0 ] && has 'unknown tag'; check "unknown --since is refused" $?

# ---- check on a release branch ------------------------------------------
echo "== check"
git checkout -q -b release/1.3.0 main
printf '* **Fixed** - Fixed the thing (#10)\n' > "$W/entries.md"
"$SCRIPT" bump 1.3.0 --date 2026-02-01 --entries "$W/entries.md" >/dev/null
git add -A && git commit -q -m "chore: bump version to 1.3.0 and add changelog"
git push -q -u upstream release/1.3.0 2>/dev/null
run check
[ "$RC" -eq 0 ]; check "check passes on a complete release branch" $?
has '^OK +carriers: 9 lines' && has '^OK +heading: = 1\.3\.0 - 2026-02-01 ='; check "carriers and heading reported OK" $?
# issue #87: package-lock.json is no carrier (classify_lines skips it), so a lock
# file left at the old version passed without a word. check reads the lines bump
# writes, where bump finds them: the root "version" (one indent step) and
# packages[""] (three steps). The formats take those two versions; the
# dependency three steps in stays at 1.2.3 and is neither of them.
LOCK2='{\n  "name": "my-plugin",\n  "version": "%s",\n  "lockfileVersion": 3,\n  "packages": {\n    "": {\n      "name": "my-plugin",\n      "version": "%s"\n    },\n    "node_modules/dep": {\n      "version": "1.2.3"\n    }\n  }\n}\n'
LOCK4='{\n    "name": "my-plugin",\n    "version": "%s",\n    "lockfileVersion": 3,\n    "packages": {\n        "": {\n            "name": "my-plugin",\n            "version": "%s"\n        },\n        "node_modules/dep": {\n            "version": "1.2.3"\n        }\n    }\n}\n'
lock_check() { # $1 = lock file (printf format), then its versions: written over the tracked one
	# shellcheck disable=SC2059
	printf "$@" > package-lock.json
	run check
}
# $1 = the exit code of check, $2 = its one line about a lock file, whole
lock_says() { [ "$RC" -eq "$1" ] && [ "$(LC_ALL=C grep -c 'package-lock' <<<"$OUT")" -eq 1 ] && LC_ALL=C grep -qxF -- "$2" <<<"$OUT"; }
# check ran to its end and passed without a line about a lock file
lock_unread() { [ "$RC" -eq 0 ] && has '^OK +carriers: ' && has '^DONE' && [ "$(LC_ALL=C grep -c 'package-lock' <<<"$OUT")" -eq 0 ]; }
expect "check: after a bump the lock file is reported with its two lines" lock_says 0 'OK       package-lock.json: lines 3 8 hold 1.3.0'
has '^OK +every code PR'; check "every code PR referenced" $?
has '^OK +up to date'; check "not behind upstream/main" $?
has '^WARN +1 added line\(s\) with translation calls.*POT regen'; check "translation call added without a .pot change is flagged" $?
# the POT is regenerated on the release branch, before main has it
printf '"Project-Id-Version: My Plugin 1.3.0\\n"\nmsgid "New string"\n' > i18n/my-plugin.pot
git add -A && git commit -q -m "chore: regenerate the POT"
run check
[ "$RC" -eq 0 ] && has '^OK +1 added line\(s\) with translation calls.*regenerated after all of them'; check "a POT regen on the release branch (not yet on main) clears the warning" $?
printf "<?php\n// __( 'Later string', 'mp' );\n" > includes/class-qux.php
git add -A && git commit -q -m "feat: later string"
LATE="$(git rev-parse --short=7 HEAD)"
run check
has "^WARN +translation calls changed after i18n/my-plugin.pot was last regenerated .*: ${LATE} "; check "a translation change after the regen is named by its commit" $?
git reset -q --hard HEAD~1
# prettier breaks a long call after `__(` and puts the string on the next line
mkdir -p src && printf "const label = ok\n\t? __(\n\t\t'Later JS string',\n\t\t'mp'\n\t)\n\t: '';\n" > src/later.js
git add -A && git commit -q -m "feat: later JS string"
LATE="$(git rev-parse --short=7 HEAD)"
run check
has "^WARN +translation calls changed after i18n/my-plugin.pot was last regenerated .*: ${LATE} "; check "a later call whose string is on the next line (prettier) is named by its commit" $?
git reset -q --hard HEAD~1
run prs
has "^10${TAB}code${TAB}[0-9a-f]{7}${TAB}7${TAB}yes${TAB}"; check "prs reads the changelog from the single release/* branch on upstream by default" $?

git checkout -q main
merge_pr 14 f14 includes/class-bar.php "<?php // later fix"; S14="$SHA"
git push -q upstream main 2>/dev/null
export FAKE_PRS="${FAKE_PRS}14${TAB}${S14}${TAB}-${TAB}fix: later${TAB}includes/class-bar.php
"
git checkout -q release/1.3.0
run check
[ "$RC" -ne 0 ]; check "a code PR merged after the branch point fails the check" $?
has '^MISSING +code PRs without a changelog reference: #14' && has '#14 fix: later'; check "the missing PR is named with its title" $?
has '^BEHIND +2 commit'; check "and the branch is reported behind (branch commit + merge commit)" $?
run check --skip 14
! has '^MISSING' && has '^BEHIND'; check "--skip silences the reference, not the behind count" $?
git merge -q upstream/main 2>/dev/null
printf '* **Fixed** - Later fix (#14)\n' > "$W/e14.md"
"$SCRIPT" add-entries "$W/e14.md" >/dev/null
git add -A && git commit -q -m "chore: add the 1.3.0 changelog entry for #14"
run check
[ "$RC" -eq 0 ] && ! has '^BEHIND'; check "after merging main and adding the entry the check passes" $?
sed -e 's/^Stable tag: 1.3.0$/Stable tag: 1.2.3/' readme.txt > "$W/r" && cat "$W/r" > readme.txt
run check
[ "$RC" -ne 0 ] && has "^MISSING +readme.txt 'Stable tag:' is not 1.3.0"; check "a stale Stable tag is caught" $?
git checkout -q -- readme.txt
# issue #83: package.json is checked at its top level, in the file's own indent step
printf '{\n    "name": "my-plugin",\n    "version": "1.3.0"\n}\n' > package.json
run check
[ "$RC" -eq 0 ] && ! has 'MISSING +package.json'; check "a four-space package.json at the version passes" $?
printf '{\n    "name": "my-plugin",\n    "version": "1.2.3",\n    "config": {\n        "version": "1.3.0"\n    }\n}\n' > package.json
run check
[ "$RC" -ne 0 ] && has '^MISSING +package.json version is not 1\.3\.0'; check "a stale top-level package.json version is caught even when a nested one is at the version" $?
git checkout -q -- package.json
# issue #87: the lock file, in its own indent step (payjp-for-wc indents with four)
lock_scenes() { # $1 = name, $2 = lock file format
	lock_check "$2" 1.3.0 1.3.0
	expect "check: a $1 lock file at the version is OK, a dependency at another version is not read" lock_says 0 'OK       package-lock.json: lines 3 8 hold 1.3.0'
	lock_check "$2" 1.2.3 1.3.0
	expect "check: a $1 lock file whose root version is stale is caught" lock_says 1 'MISSING  package-lock.json version is not 1.3.0 (line 3)'
	lock_check "$2" 1.3.0 1.2.3
	expect "check: a $1 lock file whose packages[\"\"] version is stale is caught" lock_says 1 'MISSING  package-lock.json version is not 1.3.0 (line 8)'
	lock_check "$2" 1.2.3 1.2.3
	expect "check: a $1 lock file stale in both places names both lines" lock_says 1 'MISSING  package-lock.json version is not 1.3.0 (lines 3 8)'
}
lock_scenes two-space "$LOCK2"
lock_scenes four-space "$LOCK4"
LOCKT='{\n\t"name": "my-plugin",\n\t"version": "%s",\n\t"packages": {\n\t\t"": {\n\t\t\t"version": "%s"\n\t\t},\n\t\t"node_modules/dep": {\n\t\t\t"version": "1.2.3"\n\t\t}\n\t}\n}\n'
lock_check "$LOCKT" 1.3.0 1.3.0
expect "check: a tab-indented lock file at the version is OK" lock_says 0 'OK       package-lock.json: lines 3 6 hold 1.3.0'
lock_check "$LOCKT" 1.3.0 1.2.3
expect "check: a tab-indented lock file whose packages[\"\"] version is stale is caught" lock_says 1 'MISSING  package-lock.json version is not 1.3.0 (line 6)'
# CRLF line endings: the lines that open "packages" and "" end in a carriage return
LOCKCR='{\r\n  "name": "my-plugin",\r\n  "version": "%s",\r\n  "lockfileVersion": 3,\r\n  "packages": {\r\n    "": {\r\n      "name": "my-plugin",\r\n      "version": "%s"\r\n    },\r\n    "node_modules/dep": {\r\n      "version": "1.2.3"\r\n    }\r\n  }\r\n}\r\n'
lock_check "$LOCKCR" 1.3.0 1.3.0
expect "check: a CRLF lock file at the version is OK with both lines" lock_says 0 'OK       package-lock.json: lines 3 8 hold 1.3.0'
lock_check "$LOCKCR" 1.3.0 1.2.3
expect "check: a CRLF lock file whose packages[\"\"] version is stale is caught" lock_says 1 'MISSING  package-lock.json version is not 1.3.0 (line 8)'
# the lines are chosen by where they sit: a v1 lock file has no packages[""] and
# keeps its dependencies three steps in; a dependency may come before packages[""]
LOCKV1='{\n  "name": "my-plugin",\n  "version": "%s",\n  "lockfileVersion": 1,\n  "requires": true,\n  "dependencies": {\n    "dep": {\n      "version": "1.2.3",\n      "resolved": "https://registry.npmjs.org/dep/-/dep-1.2.3.tgz"\n    }\n  }\n}\n'
lock_check "$LOCKV1" 1.3.0
expect "check: a v1 lock file at the version is OK with its one line, a dependency three steps in is not read" lock_says 0 'OK       package-lock.json: line 3 holds 1.3.0'
lock_check "$LOCKV1" 1.2.3
expect "check: a v1 lock file whose root version is stale is caught" lock_says 1 'MISSING  package-lock.json version is not 1.3.0 (line 3)'
# lockfileVersion 2 keeps both: packages, then the v1 tree as top-level dependencies
LOCKV2='{\n  "name": "my-plugin",\n  "version": "%s",\n  "lockfileVersion": 2,\n  "requires": true,\n  "packages": {\n    "": {\n      "name": "my-plugin",\n      "version": "%s"\n    },\n    "node_modules/dep": {\n      "version": "1.2.3"\n    }\n  },\n  "dependencies": {\n    "dep": {\n      "version": "1.2.3"\n    }\n  }\n}\n'
lock_check "$LOCKV2" 1.3.0 1.3.0
expect "check: a v2 lock file at the version is OK, neither copy of the dependency is read" lock_says 0 'OK       package-lock.json: lines 3 9 hold 1.3.0'
lock_check "$LOCKV2" 1.3.0 1.2.3
expect "check: a v2 lock file whose packages[\"\"] version is stale is caught" lock_says 1 'MISSING  package-lock.json version is not 1.3.0 (line 9)'
LOCKDEP='{\n  "name": "my-plugin",\n  "version": "%s",\n  "lockfileVersion": 3,\n  "packages": {\n    "node_modules/dep": {\n      "version": "1.2.3"\n    },\n    "": {\n      "name": "my-plugin",\n      "version": "%s"\n    }\n  }\n}\n'
lock_check "$LOCKDEP" 1.3.0 1.3.0
expect "check: a dependency before packages[\"\"] is not read" lock_says 0 'OK       package-lock.json: lines 3 11 hold 1.3.0'
lock_check "$LOCKDEP" 1.3.0 1.2.3
expect "check: packages[\"\"] after a dependency is caught when stale" lock_says 1 'MISSING  package-lock.json version is not 1.3.0 (line 11)'
# the root "version" is there but its value is no string: not the version
lock_check '{\n  "name": "my-plugin",\n  "version": 3,\n  "lockfileVersion": 3\n}\n'
expect "check: a root version that is not a string is caught" lock_says 1 'MISSING  package-lock.json version is not 1.3.0 (line 3)'
# nothing to compare: a warning, not a failure (the exit code stays 0)
lock_check '{\n  "name": "my-plugin",\n  "lockfileVersion": 3,\n  "packages": {\n    "": {\n      "name": "my-plugin",\n      "version": "%s"\n    }\n  }\n}\n' 1.2.3
expect "check: a lock file without a root version is a warning, its packages[\"\"] is not judged" lock_says 0 'WARN     package-lock.json: no top-level version found (not checked)'
lock_check '{"name":"my-plugin","version":"%s","lockfileVersion":3}\n' 1.2.3
expect "check: a lock file on one line is a warning" lock_says 0 'WARN     package-lock.json: no top-level version found (not checked)'
# without an indent step the lines cannot be told apart by where they sit: every
# "version" (the dependency's too) would read as the root's
lock_check '{\n"name": "my-plugin",\n"version": "%s",\n"packages": {\n"": {\n"version": "%s"\n},\n"node_modules/dep": {\n"version": "1.2.3"\n}\n}\n}\n' 1.3.0 1.3.0
expect "check: a lock file without indentation is a warning, its lines are not guessed" lock_says 0 'WARN     package-lock.json: no top-level version found (not checked)'
# a lock file git does not track is in no commit and no tag: left alone, and
# the same file is caught once it is tracked
lock_check "$LOCK2" 1.2.3 1.2.3
git rm -q --cached package-lock.json
run check
expect "check: a stale lock file git does not track is left alone" lock_unread
git add package-lock.json
run check
expect "check: the same lock file is caught once git tracks it" lock_says 1 'MISSING  package-lock.json version is not 1.3.0 (lines 3 8)'
# bump leaves a lock file without a package.json alone, and so does check
mv package.json "$W/package.json.kept"
run check
expect "check: a stale lock file without a package.json is left alone" lock_unread
mv "$W/package.json.kept" package.json
git reset -q -- package-lock.json && git checkout -q -- package-lock.json
# tracked, but gone from the work tree: there is nothing to read, and no line
rm package-lock.json
run check
expect "check: a tracked lock file missing from the work tree gets no line" lock_unread
git checkout -q -- package-lock.json

# ---- tag -----------------------------------------------------------------
echo "== tag"
run tag 1.3.0
[ "$RC" -ne 0 ] && has 'not on main'; check "refuses on a non-default branch" $?
git checkout -q main
run tag 1.3.0
[ "$RC" -ne 0 ] && has 'says 1.2.3, not 1.3.0'; check "refuses before the bump PR is merged" $?
git merge -q --no-ff -m "Merge pull request #15 from x/release/1.3.0" release/1.3.0
run tag 1.3.0
[ "$RC" -ne 0 ] && has 'HEAD is not upstream/main'; check "refuses when main is not pushed" $?
git push -q upstream main 2>/dev/null
run tag v1.3.0
[ "$RC" -ne 0 ] && has 'no v prefix'; check "refuses a v prefix" $?
run tag 1.3.0 --remote origin
[ "$RC" -ne 0 ] && has 'not the canonical remote'; check "refuses the fork" $?
echo dirty > dirty.txt
run tag 1.3.0
[ "$RC" -ne 0 ] && has 'working tree has changes'; check "refuses a dirty tree" $?
rm dirty.txt
run tag 1.3.0 --dry-run
[ "$RC" -eq 0 ] && has '^DRY-RUN' && [ -z "$(git tag --list 1.3.0)" ]; check "--dry-run creates nothing" $?
run tag 1.3.0
[ "$RC" -eq 0 ] && has '^DONE pushed 1\.3\.0 to upstream'; check "tag is created and pushed" $?
[ -n "$(git ls-remote --tags upstream refs/tags/1.3.0)" ]; check "upstream has the tag" $?
[ -z "$(git ls-remote --tags origin refs/tags/1.3.0)" ]; check "origin (the fork) does not" $?
run tag 1.3.0
[ "$RC" -ne 0 ] && has 'already exists'; check "a second run is refused" $?
git tag -d 1.3.0 >/dev/null
run tag 1.3.0
[ "$RC" -ne 0 ] && has 'already exists' && [ -n "$(git tag --list 1.3.0)" ]; check "a tag deleted locally is fetched back from the remote and refused" $?

# ---- monorepo: plugins/<slug>/ ------------------------------------------
# Two plugins at the same version (free with a readme without dates, pro
# without a readme), root tooling at that version too, v* and pro-v* tags.
echo "== monorepo"
git init -q --bare "$W/mono-up.git"
git clone -q "$W/mono-up.git" "$W/mono" 2>/dev/null
cd "$W/mono"
git config user.email t@example.com
git config user.name tester
git checkout -q -b main
mkdir -p plugins/free/includes plugins/free/languages plugins/pro bin tools/mu .claude/skills
cat > plugins/free/free.php <<'EOF'
<?php
/**
 * Plugin Name: Free
 * Version: 1.2.3
 */
define( 'FREE_VERSION', '1.2.3' );

/**
 * @since 1.2.3
 */
function free_boot() {}
EOF
cat > plugins/free/readme.txt <<'EOF'
=== Free ===
Stable tag: 1.2.3

== Changelog ==

= 1.2.3 =
* Old entry.

== Upgrade Notice ==

= 1.2.3 =
Nothing.
EOF
printf '{\n  "name": "free",\n  "version": "1.2.3"\n}\n' > plugins/free/package.json
printf '"Project-Id-Version: Free 1.2.3\\n"\n' > plugins/free/languages/free.pot
printf '<?php\n// free code\n' > plugins/free/includes/class-a.php
cat > plugins/pro/pro.php <<'EOF'
<?php
/**
 * Plugin Name: Pro
 * Version: 1.2.3
 */
define( 'PRO_VERSION', '1.2.3' );
EOF
printf '{\n  "name": "dev-tools",\n  "version": "1.2.3"\n}\n' > package.json
printf -- '- Version: 1.2.3\n' > CLAUDE.md
printf '#!/bin/sh\n' > bin/tool.sh
# plugins that are not release candidates: no readme, or under a dot directory
printf '<?php\n/**\n * Plugin Name: MU helper\n */\n' > tools/mu/mu.php
printf '<?php\n/**\n * Plugin Name: Template\n */\n' > .claude/skills/template.php
printf '=== Template ===\n' > .claude/skills/readme.txt
git add -A && git commit -q -m init
git tag v1.2.3
git tag pro-v1.2.3
git tag pro-v1.2.9
git push -q -u origin main --tags 2>/dev/null
git remote set-head origin main

run detect
[ "$RC" -eq 0 ] && has '^PLUGIN_FILE=plugins/free/free\.php$' && has '^PLUGIN_DIR=plugins/free$' && has '^README=plugins/free/readme\.txt$'; check "monorepo: detect finds the one plugins/<slug>/ with a readme.txt" $?
[ "$(printf '%s\n' "$OUT" | grep -c '^CARRIER')" -eq 4 ] && [ -z "$(printf '%s\n' "$OUT" | grep '^CARRIER' | grep -v "${TAB}plugins/free/")" ]; check "monorepo: 4 carriers, all in plugins/free (header, define, Stable tag, its package.json)" $?
has "^MENTION${TAB}package.json${TAB}3${TAB}" && has "^MENTION${TAB}CLAUDE.md${TAB}1${TAB}"; check "monorepo: the root package.json and CLAUDE.md are only mentions" $?
! has 'plugins/pro'; check "monorepo: the other plugin at the same version is not listed" $?
has '^HEADING_STYLE=bare$'; check "a readme whose headings have no date: bare style" $?
has '^PREVIOUS_TAG=v1\.2\.3$' && has '^WARN=.*--tag-prefix v'; check "no prefix: v1.2.3 is the previous tag (pro-v* ignored), with a warning" $?
run detect --tag-prefix v --version 1.3.0
has '^PREVIOUS_TAG=v1\.2\.3$' && has '^TAG_PREFIX=v$' && has '^NEW_TAG=v1\.3\.0$' && ! has '^WARN='; check "--tag-prefix v: previous tag, new tag, no warning" $?
run detect --plugin plugins/pro --tag-prefix pro-v
has '^PLUGIN_FILE=plugins/pro/pro\.php$' && has '^PREVIOUS_TAG=pro-v1\.2\.9$' && has '^README=plugins/pro/readme\.txt \(missing\)$' && has "^CARRIER${TAB}plugins/pro/pro.php${TAB}6${TAB}" && ! has 'plugins/free'; check "--plugin selects the other plugin; --tag-prefix pro-v picks pro-v1.2.9" $?
printf '=== Pro ===\nStable tag: 1.2.3\n' > plugins/pro/readme.txt
run detect
[ "$RC" -ne 0 ] && has 'more than one plugin directory' && has 'plugins/free plugins/pro'; check "two plugin directories with a readme are refused without --plugin" $?
run detect --plugin plugins/free/
[ "$RC" -eq 0 ] && has '^PLUGIN_FILE=plugins/free/free\.php$'; check "--plugin with a trailing slash" $?
OUT="$(RELEASE_BUMP_PLUGIN_DIR=./plugins/free "$SCRIPT" detect 2>&1)"; RC=$?
[ "$RC" -eq 0 ] && has '^PLUGIN_FILE=plugins/free/free\.php$'; check "RELEASE_BUMP_PLUGIN_DIR=./plugins/free" $?
run "--plugin=$W/mono/plugins/free" detect
[ "$RC" -eq 0 ] && has '^PLUGIN_DIR=plugins/free$'; check "an absolute --plugin= before the subcommand" $?
rm plugins/pro/readme.txt
run detect --plugin plugins/none
[ "$RC" -ne 0 ] && has 'no directory plugins/none'; check "a missing --plugin directory is refused" $?
run detect --plugin ../mono
[ "$RC" -ne 0 ] && has 'without \. or \.\. parts'; check "a --plugin path with .. is refused" $?
run detect --plugin bin
[ "$RC" -ne 0 ] && has "no \*\.php with a 'Plugin Name:' header in bin"; check "a --plugin directory without a plugin file is refused" $?

printf '* Fixed the thing (#20)\n' > "$W/m-entries.md"
run bump 1.3.0 --date 2026-02-01 --entries "$W/m-entries.md"
[ "$RC" -eq 0 ] && has '^NOTE .*have no date'; check "monorepo bump succeeds; --date is not written into a readme without dates" $?
grep -q '^ \* Version: 1.3.0$' plugins/free/free.php && grep -q "define( 'FREE_VERSION', '1.3.0' );" plugins/free/free.php && grep -q '@since 1.2.3' plugins/free/free.php; check "monorepo: header and constant bumped, @since untouched" $?
grep -q '^Stable tag: 1.3.0$' plugins/free/readme.txt && grep -q '"version": "1.3.0"' plugins/free/package.json; check "monorepo: Stable tag and the plugin's package.json (npm in its directory) bumped" $?
grep -q '^ \* Version: 1.2.3$' plugins/pro/pro.php && grep -q "define( 'PRO_VERSION', '1.2.3' );" plugins/pro/pro.php; check "monorepo: the other plugin is untouched" $?
grep -q '"version": "1.2.3"' package.json && grep -q 'Version: 1.2.3' CLAUDE.md; check "monorepo: the root package.json and CLAUDE.md are untouched" $?
EXPECT="$(cat <<'EOF'
== Changelog ==

= 1.3.0 =
* Fixed the thing (#20)

= 1.2.3 =
EOF
)"
[ "$(awk '/^== Changelog ==/{f=1} f' plugins/free/readme.txt | head -6)" = "$EXPECT" ]; check "a heading without a date, entries and blank lines are exactly right" $?
git checkout -q -- .

merge_pr 20 f20 plugins/free/includes/class-a.php "// fix"; M20="$SHA"
merge_pr 21 f21 plugins/pro/pro.php "// __( 'Pro string', 'pro' );"; M21="$SHA"
merge_pr 22 f22 bin/tool.sh "echo hi"; M22="$SHA"
merge_pr 23 f23 plugins/free/docs/notes.md "Notes."; M23="$SHA"
git checkout -q -b f24 main
printf '<?php\n// both\n' > plugins/free/includes/class-b.php && printf 'echo both\n' >> bin/tool.sh
git add -A && git commit -q -m "f24 change" && git checkout -q main
git merge -q --no-ff -m "Merge pull request #24 from x/f24" f24
M24="$(git rev-parse HEAD)"
git push -q origin main 2>/dev/null
export FAKE_PRS="20${TAB}${M20}${TAB}-${TAB}fix: free${TAB}plugins/free/includes/class-a.php
21${TAB}${M21}${TAB}-${TAB}feat: pro${TAB}plugins/pro/pro.php
22${TAB}${M22}${TAB}-${TAB}chore: tool${TAB}bin/tool.sh
23${TAB}${M23}${TAB}-${TAB}docs: free notes${TAB}plugins/free/docs/notes.md
24${TAB}${M24}${TAB}-${TAB}fix: both${TAB}bin/tool.sh plugins/free/includes/class-b.php
"
export RELEASE_BUMP_TAG_PREFIX=v
run prs
[ "$RC" -eq 0 ] && has "^20${TAB}code${TAB}" && has "^24${TAB}code${TAB}" && has "^23${TAB}docs${TAB}"; check "monorepo prs: a PR with a file in the plugin is code (or docs), whatever else it touches" $?
has "^21${TAB}outside${TAB}" && has "^22${TAB}outside${TAB}"; check "monorepo prs: the other plugin's and the tooling's PRs are outside" $?

git checkout -q -b release/1.3.0 main
"$SCRIPT" bump 1.3.0 --entries "$W/m-entries.md" >/dev/null
git add -A && git commit -q -m "chore: bump version to 1.3.0 and add changelog"
git push -q -u origin release/1.3.0 2>/dev/null
run check
[ "$RC" -ne 0 ] && has '^MISSING +code PRs without a changelog reference: #24$' && ! has '#2[123] '; check "monorepo check: only the plugin's unreferenced code PR is missing" $?
has '^OK +heading: = 1\.3\.0 =$' && has '^OK +carriers: 4 lines'; check "monorepo check: a heading without a date is OK, 4 carriers" $?
has '^OK +no translation calls added'; check "monorepo check: a translation call in the other plugin does not ask for this plugin's POT" $?
printf '* Fixed both (#24)\n' > "$W/m24.md"
"$SCRIPT" add-entries "$W/m24.md" >/dev/null
[ "$(awk '/^= 1.3.0 =/{f=1} f' plugins/free/readme.txt | sed -n '3p')" = '* Fixed both (#24)' ]; check "monorepo add-entries writes into the plugin's readme" $?
git add -A && git commit -q -m "chore: add the 1.3.0 changelog entry for #24"
printf "<?php\n// __( 'Free string', 'free' );\n" > plugins/free/includes/class-c.php
git add -A && git commit -q -m "feat: free string"
run check
has '^WARN +1 added line\(s\) with translation calls.*no \.pot change'; check "monorepo check: a translation call in the plugin asks for its POT" $?
git reset -q --hard HEAD~1
mkdir -p plugins/free/src && printf "const label = ok\n\t? __(\n\t\t'Free JS string',\n\t\t'free'\n\t)\n\t: '';\n" > plugins/free/src/label.js
git add -A && git commit -q -m "feat: free JS string"
run check
has '^WARN +1 added line\(s\) with translation calls.*no \.pot change'; check "monorepo check: a call whose string is on the next line (prettier) asks for its POT" $?
git reset -q --hard HEAD~1
git push -q origin release/1.3.0 2>/dev/null
run check
[ "$RC" -eq 0 ]; check "monorepo check passes once the entry is in" $?
# issue #87: the plugin's own lock file, under its path; the root's belongs to
# the repository's tooling, like the root package.json
# shellcheck disable=SC2059
printf "$LOCK2" 1.3.0 1.2.3 > plugins/free/package-lock.json
# shellcheck disable=SC2059
printf "$LOCK2" 1.2.3 1.2.3 > package-lock.json
git add plugins/free/package-lock.json package-lock.json
run check
expect "monorepo check: the plugin's stale lock file is caught under its path, the root's is not read" lock_says 1 'MISSING  plugins/free/package-lock.json version is not 1.3.0 (line 8)'
# shellcheck disable=SC2059
printf "$LOCK2" 1.3.0 1.3.0 > plugins/free/package-lock.json
run check
expect "monorepo check: the plugin's lock file at the version is OK under its path" lock_says 0 'OK       plugins/free/package-lock.json: lines 3 8 hold 1.3.0'
git rm -q -f plugins/free/package-lock.json package-lock.json

git checkout -q main
git merge -q --no-ff -m "Merge pull request #25 from x/release/1.3.0" release/1.3.0
git push -q origin main 2>/dev/null
run tag 1.3.0 --dry-run
[ "$RC" -eq 0 ] && has '^tag: +v1\.3\.0 at .*plugins/free/free\.php 1\.3\.0'; check "monorepo tag --dry-run names v1.3.0" $?
run tag 1.3.0 --tag-prefix 'bad prefix '
[ "$RC" -ne 0 ] && has 'not a valid tag name'; check "an invalid tag prefix is refused" $?
run tag 1.3.0
[ "$RC" -eq 0 ] && [ -n "$(git ls-remote --tags origin refs/tags/v1.3.0)" ] && [ -z "$(git ls-remote --tags origin refs/tags/1.3.0)" ]; check "monorepo tag pushes v1.3.0, not 1.3.0" $?
run tag 1.3.0
[ "$RC" -ne 0 ] && has 'v1\.3\.0 already exists'; check "a second run is refused by the prefixed name" $?
unset RELEASE_BUMP_TAG_PREFIX

# ---- a plugin file git does not track yet --------------------------------
echo "== untracked"
git init -q "$W/fresh"
cd "$W/fresh"
printf '<?php\n/**\n * Plugin Name: Fresh\n * Version: 0.1.0\n */\n' > fresh.php
printf '=== Fresh ===\nStable tag: 0.1.0\n\n== Changelog ==\n\n= 0.1.0 =\n* First.\n' > readme.txt
run detect
[ "$RC" -eq 0 ] && has '^WARN=fresh\.php is not tracked' && ! has '^CARRIER'; check "detect warns that an untracked plugin file has no carriers" $?
run bump 0.2.0 --allow-dirty
[ "$RC" -ne 0 ] && has "not among the carriers" && grep -q '^ \* Version: 0.1.0$' fresh.php && ! grep -q '0\.2\.0' readme.txt; check "bump refuses and writes nothing when the header is not a carrier" $?

# ---- an Upgrade Notice entry written before the bump ---------------------
# '= 1.1.0 =' under '== Upgrade Notice ==' has the form of a changelog heading
# without a date; only the '== Changelog ==' section counts (JP4WC 3.0.0).
echo "== upgrade notice"
git init -q --bare "$W/notice.git"
git clone -q "$W/notice.git" "$W/notice" 2>/dev/null
cd "$W/notice"
git config user.email t@example.com
git config user.name tester
git checkout -q -b main
printf '<?php\n/**\n * Plugin Name: Notice\n * Version: 1.0.0\n */\n' > notice.php
cat > readme.txt <<'EOF'
=== Notice ===
Stable tag: 1.0.0

== Changelog ==

= 1.0.0 - 2026-01-01 =
* **Added** - First (#1)

== Upgrade Notice ==

= 1.1.0 =
Read this before updating.
EOF
git add -A && git commit -q -m init && git push -q origin main 2>/dev/null
git tag 1.0.0
export FAKE_PRS=""
NOTICE_BLOCK="$(awk '/^== Upgrade Notice ==/ { f = 1 } f' readme.txt)"

git checkout -q -b release/1.1.0
printf '* **Fixed** - Second (#2)\n' > "$W/n-entries.md"
run bump 1.1.0 --date 2026-02-01 --entries "$W/n-entries.md"
[ "$RC" -eq 0 ] && grep -q '^ \* Version: 1.1.0$' notice.php; check "bump is not refused by an Upgrade Notice heading for the new version" $?
[ "$(awk '/^== Changelog ==/ { f = 1; next } f && /^= / { print; exit }' readme.txt)" = '= 1.1.0 - 2026-02-01 =' ] \
	&& [ "$(awk '/^== Upgrade Notice ==/ { f = 1 } f' readme.txt)" = "$NOTICE_BLOCK" ]; check "the changelog heading goes into the Changelog section, the Upgrade Notice is untouched" $?
printf '* **Fixed** - Third (#3)\n' > "$W/n-more.md"
run add-entries "$W/n-more.md"
[ "$RC" -eq 0 ] && [ "$(awk '/^= 1\.1\.0 - /{ f = 1; next } f { print; exit }' readme.txt | sed -n 1p)" = '* **Fixed** - Second (#2)' ] \
	&& grep -q '^\* \*\*Fixed\*\* - Third (#3)$' readme.txt \
	&& [ "$(awk '/^== Upgrade Notice ==/ { f = 1 } f' readme.txt)" = "$NOTICE_BLOCK" ]; check "add-entries writes under the changelog heading, not the Upgrade Notice" $?
run check
has '^OK +heading: = 1\.1\.0 - 2026-02-01 =$'; check "check reads the changelog heading" $?
git commit -qam "bump 1.1.0"

# a refused bump rewrites no version
git checkout -q 1.0.0 -- notice.php
run bump 1.1.0 --allow-dirty
[ "$RC" -ne 0 ] && has 'already has a changelog heading for 1\.1\.0' && grep -q '^ \* Version: 1.0.0$' notice.php; check "bump refuses an existing changelog heading before rewriting any version" $?
git checkout -q -- notice.php

# versions bumped by hand on main, the changelog heading forgotten
git checkout -q main
for f in notice.php readme.txt; do
	sed -e 's/Version: 1\.0\.0/Version: 1.1.0/' -e 's/^Stable tag: 1\.0\.0$/Stable tag: 1.1.0/' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done
git commit -qam "by hand" && git push -q origin main 2>/dev/null
run check
[ "$RC" -ne 0 ] && has "^MISSING +readme\.txt has no '= 1\.1\.0" && ! has '^OK +heading'; check "check does not take the Upgrade Notice heading for the changelog heading" $?
run tag 1.1.0 --dry-run
[ "$RC" -ne 0 ] && has "has no '= 1\.1\.0"; check "tag refuses when only the Upgrade Notice has the version" $?

# ---- another plugin below the plugin directory ---------------------------
# Japanized for WooCommerce keeps its server plugin plugins/artws-security-hub/
# (its own Text Domain) in the repository: its calls are not in this plugin's
# POT, a PR that changes only it needs no changelog line, and its version is
# its own. A plugin below with the same Text Domain still counts.
echo "== nested plugin"
git init -q --bare "$W/nest.git"
git clone -q "$W/nest.git" "$W/nest" 2>/dev/null
cd "$W/nest"
git config user.email t@example.com
git config user.name tester
git checkout -q -b main
mkdir -p plugins/hub i18n templates/mu
printf "<?php\n/**\n * Plugin Name: Main\n * Version: 2.0.0\n * Text Domain: main\n */\ndefine( 'MAIN_VERSION', '2.0.0' );\n" > main.php
printf '=== Main ===\nStable tag: 2.0.0\n\n== Changelog ==\n\n= 2.0.0 - 2026-01-01 =\n* **Added** - First (#1)\n' > readme.txt
printf '"Project-Id-Version: Main 2.0.0\\n"\n' > i18n/main.pot
printf "<?php\n/**\n * Plugin Name: Hub\n * Version: 2.0.0\n * Text Domain: hub\n */\ndefine( 'HUB_VERSION', '2.0.0' );\n" > plugins/hub/hub.php
printf "<?php\n/**\n * Plugin Name: Bundled MU plugin\n * Text Domain: main\n */\n" > templates/mu/mu.php
git add -A && git commit -q -m init && git push -q origin main 2>/dev/null
git tag 2.0.0
run detect --version 2.1.0
[ "$RC" -eq 0 ] && has "^CARRIER${TAB}main\.php${TAB}7${TAB}" && ! has 'plugins/hub/'; check "nested: detect does not take another plugin's version for a carrier" $?

merge_pr 40 hub-string plugins/hub/class-hub.php "<?php // __( 'Hub string', 'hub' );"; S40="$SHA"
git push -q origin main 2>/dev/null
export FAKE_PRS="40${TAB}${S40}${TAB}-${TAB}feat: hub string${TAB}plugins/hub/class-hub.php
"
run prs
has "^40${TAB}outside${TAB}"; check "nested: a PR that changes only another plugin below the plugin directory is outside" $?

git checkout -q -b release/2.1.0 main
printf '* **Fixed** - Something (#9)\n' > "$W/nest-entries.md"
"$SCRIPT" bump 2.1.0 --date 2026-02-01 --entries "$W/nest-entries.md" >/dev/null
grep -q "define( 'MAIN_VERSION', '2.1.0' );" main.php && grep -q "define( 'HUB_VERSION', '2.0.0' );" plugins/hub/hub.php; check "nested: bump leaves another plugin's version alone" $?
git add -A && git commit -q -m "chore: bump version to 2.1.0 and add changelog"
git push -q -u origin release/2.1.0 2>/dev/null
run check
[ "$RC" -eq 0 ] && has '^OK +no translation calls added' && has '^OK +every code PR'; check "nested: another plugin's call asks for no POT regen and its PR for no changelog line" $?
printf "<?php\n// __( 'MU string', 'main' );\n" > templates/mu/class-mu.php
git add -A && git commit -q -m "feat: mu string"
run check
has '^WARN +1 added line\(s\) with translation calls.*no \.pot change'; check "nested: a plugin below with the same Text Domain still asks for the POT" $?
git reset -q --hard HEAD~1

# ---- readme section lengths (WordPress.org word limits) ------------------
# The WordPress.org parser cuts the changelog and the FAQ past 5000 words and
# every other section past 2500 (Japanized for WooCommerce 3.1.0: changelog
# 5822 words, cut inside 2.9.10 with its "Earlier versions" link).
echo "== readme length"
words() { awk -v n="$1" 'BEGIN { for (i = 1; i <= n; i++) printf "w%d%s", i, (i % 20 ? " " : "\n"); print "" }'; }
run check
[ "$RC" -eq 0 ] && has '^OK +readme sections within the WordPress\.org word limits: changelog 20/5000$'; check "length: a short changelog is reported with its count" $?
{ printf '\n= 1.0.0 - 2025-01-01 =\n'; words 4475; } >> readme.txt
run check
[ "$RC" -eq 0 ] && ! has '^WARN +readme' && has 'changelog 4500/5000'; check "length: 4500 words is not a warning yet" $?
words 1 >> readme.txt
run check
[ "$RC" -eq 0 ] && has '^WARN +readme\.txt changelog: 4501 words, near the WordPress\.org limit of 5000' && ! has '^OK +readme'; check "length: past 90% (4501 words) the changelog is warned, without failing the check" $?
words 499 >> readme.txt
run check
[ "$RC" -eq 0 ] && has '^WARN +readme\.txt changelog: 5000 words, near'; check "length: exactly 5000 words is not cut (the parser keeps up to the limit)" $?
words 1 >> readme.txt
run check
[ "$RC" -eq 0 ] && has '^WARN +readme\.txt changelog: 5001 words, past the WordPress\.org limit of 5000 .*Earlier versions'; check "length: 5001 words is past the limit and says how to fix it" $?
git checkout -q -- readme.txt
{ printf '\n== Frequently Asked Questions ==\n\n= A question? =\n'; words 3000; } >> readme.txt
run check
! has '^WARN +readme' && has 'faq 3004/5000'; check "length: 'Frequently Asked Questions' is the faq section, limited to 5000" $?
git checkout -q -- readme.txt
{ printf '\n== Upgrade Notice ==\n\n= 2.1.0 =\n'; words 6000; } >> readme.txt
run check
! has '^WARN +readme' && ! has 'upgrade'; check "length: the Upgrade Notice has no limit" $?
git checkout -q -- readme.txt
{ printf '\n== Description ==\n\n'; words 1200; printf '\n== Developer notes ==\n\n'; words 1100; } >> readme.txt
run check
has '^WARN +readme\.txt description: 2302 words, near the WordPress\.org limit of 2500'; check "length: an unknown section (with its title) counts toward the description" $?
git checkout -q -- readme.txt
{ printf '\n## Screenshots\n\n'; words 2600; printf '\n### Not a section\n'; } >> readme.txt
run check
has '^WARN +readme\.txt screenshots: 2604 words, past the WordPress\.org limit of 2500 .*shorten it'; check "length: a '## ' header starts a section, a '### ' line does not" $?
git checkout -q -- readme.txt
unset FAKE_PRS

# ---- the .pot regen behind a header-only commit (issue #86) --------------
# Setting Project-Id-Version in the bump commit was read as a regen, so a
# string added without one passed. Only a commit that changes the .pot outside
# its header is a regen, and the line names that commit.
echo "== pot regen"
git init -q --bare "$W/pot.git"
git clone -q "$W/pot.git" "$W/pot" 2>/dev/null
cd "$W/pot" || exit 1
git config user.email t@example.com
git config user.name tester
git checkout -q -b main
export FAKE_PRS=""
POT=languages/potted.pot
mkdir -p languages
pot_text() { # $1 = version, $2 = line of the first reference, $3 = more entries (printf format)
	printf '# Copyright (C) 2026 Tester\nmsgid ""\nmsgstr ""\n"Project-Id-Version: Potted %s\\n"\n"POT-Creation-Date: 2026-01-01T00:00:00+00:00\\n"\n\n#: potted.php:%s\nmsgid "Potted"\nmsgstr ""\n' "$1" "$2"
	# shellcheck disable=SC2059
	printf "${3:-}"
}
commit() { git add -A && git commit -q -m "$1"; }
pot_repo() { git checkout -q -f main && git reset -q --hard 1.0.0 && git checkout -q -B work; }
# check passed (nothing here fails it), ran to its end and printed the line, whole
says() { [ "$RC" -eq 0 ] && LC_ALL=C grep -qx 'DONE' <<<"$OUT" && LC_ALL=C grep -qxF -- "$1" <<<"$OUT"; }
regen_ok() { # $1 = commit, $2 = .pot, $3 = added lines
	says "OK       ${3:-1} added line(s) with translation calls since 1.0.0; ${2:-$POT} was regenerated after all of them ($(git log -1 --format='%h %cs' "$1"))"
}
regen_missing() { # $1 = what follows "no .pot change"
	says "WARN     1 added line(s) with translation calls since 1.0.0 and no .pot change${1:-} — a POT regen is probably needed"
}
printf "<?php\n/**\n * Plugin Name: Potted\n * Version: 1.0.0\n * Text Domain: potted\n */\ndefine( 'POTTED_VERSION', '1.0.0' );\n" > potted.php
printf '=== Potted ===\nStable tag: 1.0.0\n\n== Changelog ==\n\n= 1.0.0 =\n* First (#1)\n' > readme.txt
pot_text 1.0.0 3 > "$POT"
commit init && git push -q -u origin main 2>/dev/null
git tag 1.0.0
NEW='\n#: a.php:2\nmsgid "New"\nmsgstr ""\n'

pot_repo
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; commit "feat: new string"
run check
expect "pot regen: a string and no .pot commit is flagged" regen_missing
pot_text 1.1.0 3 > "$POT"; commit "chore: bump"
run check
expect "pot regen: a commit that changes only the header is not a regen" regen_missing " outside the header of $POT"
git rm -q "$POT"; commit "chore: drop the POT"
run check
expect "pot regen: a deleted .pot is not a regen" regen_missing

pot_repo
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; commit "feat: new string"
pot_text 1.0.0 3 "$NEW" > "$POT"; commit "chore: regenerate the POT"; R="$(git rev-parse HEAD)"
pot_text 1.1.0 3 "$NEW" > "$POT"; commit "chore: bump"
run check
expect "pot regen: a header-only commit after the regen: OK names the regen" regen_ok "$R"
# a .pot that git cannot read (here its object is gone) is not one without strings
unreadable() { [ "$RC" -eq 2 ] && has "^release-bump: check: cannot read the history of $POT\$" && ! has 'no \.pot change'; }
for at in "HEAD:$POT" "1.0.0:$POT"; do
	BLOB="$(git rev-parse "$at")"; BLOB=".git/objects/${BLOB:0:2}/${BLOB:2}"
	mv "$BLOB" "$W/blob"
	run check
	mv "$W/blob" "$BLOB"
	expect "pot regen: the .pot of ${at%%:*} cannot be read: check stops" unreadable
done
printf "<?php\necho __( 'Late', 'potted' );\n" > b.php; commit "feat: late string"; LATE="$(git rev-parse --short=7 HEAD)"
pot_text 1.1.1 3 "$NEW" > "$POT"; commit "chore: header again"
run check
expect "pot regen: a string between the regen and a header-only commit is named" \
	says "WARN     translation calls changed after $POT was last regenerated ($(git log -1 --format='%h %cs' "$R")): $LATE — regenerate the POT"

# two regens: the older one is only read as a parent, the .pot of <since> only to compare
pot_repo
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; pot_text 1.0.0 3 "$NEW" > "$POT"; commit "feat: new string"
pot_text 1.0.0 9 "$NEW" > "$POT"; commit "chore: regenerate the POT"
for at in "HEAD~1:$POT" "1.0.0:$POT"; do
	BLOB="$(git rev-parse "$at")"; BLOB=".git/objects/${BLOB:0:2}/${BLOB:2}"
	mv "$BLOB" "$W/blob"
	run check
	mv "$W/blob" "$BLOB"
	expect "pot regen: two regens, the .pot of ${at%%:*} cannot be read: check stops" unreadable
done

pot_repo
printf "<?php\necho __( 'Potted', 'potted' );\n" > a.php; commit "refactor: move a call"
pot_text 1.0.0 9 > "$POT"; commit "chore: regenerate the POT"; R="$(git rev-parse HEAD)"
run check
expect "pot regen: a regen that only moves a reference counts" regen_ok "$R"

# A .pot without references whose first entry is a long string (msgid "" and
# continuation lines), with CRLF line endings: only the blank line after msgid "" ends the header (not the one before it).
long_pot() { printf '# Copyright (C) 2026 Tester\r\n\r\nmsgid ""\r\nmsgstr ""\r\n"Project-Id-Version: Potted %s\\n"\r\n\r\nmsgid ""\r\n"A long %s "\r\n"string"\r\nmsgstr ""\r\n' "$1" "$2"; }
pot_repo
long_pot 1.0.0 old > "$POT"; commit "chore: POT without references"
git tag -f long >/dev/null
printf "<?php\necho __( 'A long new string', 'potted' );\n" > a.php; commit "fix: reword"
long_pot 1.1.0 old > "$POT"; commit "chore: bump"
run check --since long
expect "pot regen: CRLF, no references: a header-only commit is not a regen" \
	says "WARN     1 added line(s) with translation calls since long and no .pot change outside the header of $POT — a POT regen is probably needed"
long_pot 1.1.0 new > "$POT"; commit "chore: regenerate the POT"; R="$(git rev-parse HEAD)"
run check --since long
expect "pot regen: CRLF, no references: a regen that changes only a continuation line counts" \
	says "OK       1 added line(s) with translation calls since long; $POT was regenerated after all of them ($(git log -1 --format='%h %cs' "$R"))"

# Two .pot files: the header of the first one is set, the second is regenerated.
pot_repo
pot_text 1.0.0 3 > languages/z.pot; commit "chore: a second POT"
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; commit "feat: new string"
pot_text 1.0.0 3 "$NEW" > languages/z.pot; commit "chore: regenerate the second"; R="$(git rev-parse HEAD)"
pot_text 1.1.0 3 > "$POT"; commit "chore: header of the first"
run check
expect "pot regen: of two .pot files, the regenerated one is found behind the header-only one" regen_ok "$R" languages/z.pot
pot_text 1.1.0 3 "$NEW" > "$POT"; commit "chore: regenerate the first"; R="$(git rev-parse HEAD)"
run check
expect "pot regen: of two regenerated .pot files, the first is named" regen_ok "$R"

# Merges. sync: the release branch set the header and has a string of its own,
# main regenerated; the merge takes main's entries under the release header.
pot_repo
printf "<?php\necho __( 'Own', 'potted' );\n" > own.php; commit "feat: own string"; OWN="$(git rev-parse --short=7 HEAD)"
pot_text 1.1.0 3 > "$POT"; commit "chore: bump"
git checkout -q -b side 1.0.0
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; commit "feat: new string"
pot_text 1.0.0 3 "$NEW" | sed 's/2026-01-01T/2026-01-02T/' > "$POT"; commit "chore: regenerate the POT"; R="$(git rev-parse HEAD)"
git checkout -q work
git merge -q --no-commit side >/dev/null 2>&1
pot_text 1.1.0 3 "$NEW" | sed 's/2026-01-01T/2026-01-02T/' > "$POT"; commit "merge main"
expect "pot regen: (fixture) the sync commit is a merge" git rev-parse -q --verify HEAD^2
run check
expect "pot regen: a merge that only settles the header is not a regen, the branch's own string is named" \
	says "WARN     translation calls changed after $POT was last regenerated ($(git log -1 --format='%h %cs' "$R")): $OWN — regenerate the POT"
# the other way round: the merge keeps this branch's entries and drops those of
# side, whose regen has the later date
pot_repo
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; pot_text 1.0.0 3 "$NEW" > "$POT"; commit "feat: new string"; R="$(git rev-parse HEAD)"
git checkout -q -B side 1.0.0
printf "<?php\necho __( 'Side', 'potted' );\n" > side.php; pot_text 1.0.0 9 > "$POT"
GIT_COMMITTER_DATE="2037-01-01T00:00:00Z" commit "feat: side string"; SIDE="$(git rev-parse --short=7 HEAD)"
git checkout -q work
git merge -q --no-commit side >/dev/null 2>&1
pot_text 1.1.0 3 "$NEW" > "$POT"; commit "merge side, keep our POT"
run check
expect "pot regen: a merge that keeps one side's entries leads to the regen of that side, the other side's string is named" \
	says "WARN     translation calls changed after $POT was last regenerated ($(git log -1 --format='%h %cs' "$R")): $SIDE — regenerate the POT"
# Three pull requests from the tag, merged without a conflict: own and new each
# add their string and its .pot entry, forgot adds a string and no entry. The last
# merge puts two regens together; it is no regen, or it would cover forgot too.
OWN_ENTRY='\n#: own.php:2\nmsgid "Own"\nmsgstr ""\n'
pot_repo
printf "<?php\necho __( 'Own', 'potted' );\n" > own.php; pot_text 1.0.0 3 "$OWN_ENTRY" > "$POT"; commit "feat: own string"; R="$(git rev-parse HEAD)"
git checkout -q -B side 1.0.0
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; pot_text 1.0.0 3 "$NEW" > "$POT"; commit "feat: new string"; R2="$(git rev-parse HEAD)"
git checkout -q work
git merge -q --no-commit side >/dev/null 2>&1
pot_text 1.0.0 3 "$NEW$OWN_ENTRY" > "$POT"; commit "merge side"
TWO="($(git log -1 --format='%h %cs' "$R"), $(git log -1 --format='%h %cs' "$R2"))"
run check
expect "pot regen: a merge of two regens: OK names both" \
	says "OK       2 added line(s) with translation calls since 1.0.0; $POT was regenerated after all of them $TWO"
git checkout -q -B forgot 1.0.0
printf "<?php\necho __( 'Forgot', 'potted' );\n" > forgot.php; commit "feat: forgot the POT"; FORGOT="$(git rev-parse --short=7 HEAD)"
git checkout -q work && git reset -q --hard "$R"
git merge -q --no-ff -m "merge forgot" forgot
git merge -q --no-commit side >/dev/null 2>&1
pot_text 1.0.0 3 "$NEW$OWN_ENTRY" > "$POT"; commit "merge side"
pot_text 1.1.0 3 "$NEW$OWN_ENTRY" > "$POT"; commit "chore: bump"
run check
expect "pot regen: a string merged without a regen between two regens is named" \
	says "WARN     translation calls changed after $POT was last regenerated $TWO: $FORGOT — regenerate the POT"

# a newer string that is in the POT, and an older one of the merged branch that is not
pot_repo
printf "<?php\necho __( 'Own', 'potted' );\n" > own.php; pot_text 1.0.0 3 "$OWN_ENTRY" > "$POT"
GIT_COMMITTER_DATE="2037-01-01T00:00:00Z" commit "feat: own string"; R="$(git rev-parse HEAD)"
git merge -q --no-ff -m "merge forgot" forgot
run check
expect "pot regen: a string in the POT does not cover an older one that is not" \
	says "WARN     translation calls changed after $POT was last regenerated ($(git log -1 --format='%h %cs' "$R")): $FORGOT — regenerate the POT"
# the header set on one side before the two regens are merged
pot_repo
printf "<?php\necho __( 'Own', 'potted' );\n" > own.php; pot_text 1.0.0 3 "$OWN_ENTRY" > "$POT"; commit "feat: own string"; R="$(git rev-parse HEAD)"
pot_text 1.1.0 3 "$OWN_ENTRY" > "$POT"; commit "chore: bump"
git merge -q --no-commit side >/dev/null 2>&1
pot_text 1.1.0 3 "$NEW$OWN_ENTRY" > "$POT"; commit "merge side"
run check
expect "pot regen: a header-only commit on one side of a merge of two regens: both are named" \
	says "OK       2 added line(s) with translation calls since 1.0.0; $POT was regenerated after all of them ($(git log -1 --format='%h %cs' "$R"), $(git log -1 --format='%h %cs' "$R2"))"
# Regenerated while merging: the merge is not taken for a regen, so the string is
# asked for again (a warning too many). The commits before <since> are not named.
regen_in_merge() { # side adds a string and no entry, work goes on; the merge has the entry
	git checkout -q -B side
	printf "<?php\necho __( 'New', 'potted' );\n" > a.php; commit "feat: new string"; SIDE="$(git rev-parse --short=7 HEAD)"
	git checkout -q work
	echo "* text" > notes.txt; commit "docs: notes"
	git merge -q --no-commit side >/dev/null 2>&1
	pot_text 1.0.0 3 "$1$NEW" > "$POT"; commit "merge side, regenerate the POT"
}
pot_repo
regen_in_merge ""
run check
expect "pot regen: a regen made while merging is not seen, nor a commit before <since> named" regen_missing " outside the header of $POT"
pot_text 1.0.0 3 "$NEW" > languages/z.pot; commit "chore: a second POT"; R="$(git rev-parse HEAD)"
run check
expect "pot regen: after a .pot changed only while merging, the next one is looked at" regen_ok "$R" languages/z.pot
pot_repo
printf "<?php\necho __( 'Own', 'potted' );\n" > own.php; pot_text 1.0.0 3 "$OWN_ENTRY" > "$POT"; commit "feat: own string"; R="$(git rev-parse HEAD)"
regen_in_merge "$OWN_ENTRY"
run check
expect "pot regen: a regen that both sides of a merge come from is named once" \
	says "WARN     translation calls changed after $POT was last regenerated ($(git log -1 --format='%h %cs' "$R")): $SIDE — regenerate the POT"

# a regen that was undone, and an editor that rewrote the line endings
pot_repo
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; pot_text 1.0.0 3 "$NEW" > "$POT"; commit "feat: new string"
pot_text 1.0.0 3 > "$POT"; commit "revert the POT"
pot_text 1.1.0 3 > "$POT"; commit "chore: bump"
run check
expect "pot regen: a .pot back at the entries of the previous release was not regenerated" regen_missing " outside the header of $POT"
pot_repo
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; commit "feat: new string"
pot_text 1.1.0 3 | LC_ALL=C sed "s/\$/ $(printf '\r')/" > "$POT"; commit "chore: bump, line endings changed"
run check
expect "pot regen: other line endings and trailing blanks are not a regen" regen_missing " outside the header of $POT"

# Headers of other shapes: a comment that looks like an entry's above msgid "",
# and no blank line below the header, with and without a comment in between.
shape() { # $1 = name, $2 = the .pot (printf format; %s is the version)
	pot_repo
	# shellcheck disable=SC2059
	printf "$2" 1.0.0 > "$POT"; commit "chore: POT, $1"; git tag -f shape >/dev/null
	printf "<?php\necho __( 'New', 'potted' );\n" > a.php; commit "feat: new string"
	# shellcheck disable=SC2059
	printf "$2" 1.1.0 > "$POT"; commit "chore: bump"
	run check --since shape
	expect "pot regen: $1: a header-only commit is not a regen" \
		says "WARN     1 added line(s) with translation calls since shape and no .pot change outside the header of $POT — a POT regen is probably needed"
	{ LC_ALL=C sed 's/Last entry/Last entry, new/' "$POT"; } > "$W/shape" && cat "$W/shape" > "$POT"; commit "chore: regenerate"; R="$(git rev-parse HEAD)"
	run check --since shape
	expect "pot regen: $1: a regen counts" \
		says "OK       1 added line(s) with translation calls since shape; $POT was regenerated after all of them ($(git log -1 --format='%h %cs' "$R"))"
}
shape "a '#.' line above the header" '#. Generated by a tool\nmsgid ""\nmsgstr ""\n"Project-Id-Version: Potted %s\\n"\n\nmsgid "Last entry"\nmsgstr ""\n'
shape "no blank line, a long string first" 'msgid ""\nmsgstr ""\n"Project-Id-Version: Potted %s\\n"\nmsgid ""\n"Last entry "\n"goes on"\nmsgstr ""\n'
shape "no blank line, a context first" 'msgid ""\nmsgstr ""\n"Project-Id-Version: Potted %s\\n"\nmsgctxt "Last entry"\nmsgid ""\n"x"\nmsgstr ""\n'
shape "a byte order mark, a reference changed" '\357\273\277msgid ""\nmsgstr ""\n"Project-Id-Version: Potted %s\\n"\n\n#: Last entry\nmsgid "x"\nmsgstr ""\n'
# no header: the first entry, a long string, is one of the strings
pot_repo
printf '# no header\nmsgid ""\n"Last entry "\n"goes on"\nmsgstr ""\n' > "$POT"; commit "chore: a POT without a header"; git tag -f shape >/dev/null
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; commit "feat: new string"
printf '# no header\nmsgid ""\n"Last entry "\n"is new"\nmsgstr ""\n' > "$POT"; commit "chore: regenerate"; R="$(git rev-parse HEAD)"
run check --since shape
expect "pot regen: no header, a long string first: a regen counts" \
	says "OK       1 added line(s) with translation calls since shape; $POT was regenerated after all of them ($(git log -1 --format='%h %cs' "$R"))"

# Which .pot files count: the first one regenerated, by any name; not those of
# dependencies, builds and other plugins.
pot_repo
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; commit "feat: new string"
pot_text 1.0.0 3 "$NEW" > "$POT"; commit "chore: regenerate the POT"; R="$(git rev-parse HEAD)"
pot_text 1.0.0 3 > languages/z.pot; commit "chore: a second POT"; git tag -f two >/dev/null
printf "<?php\necho __( 'More', 'potted' );\n" > b.php; commit "feat: another string"
pot_text 1.0.0 3 "$NEW$NEW" > "$POT"; commit "chore: regenerate the POT"; R="$(git rev-parse HEAD)"
pot_text 1.1.0 3 > languages/z.pot; commit "chore: header of the second"
run check --since two
expect "pot regen: a header-only .pot after the regenerated one takes nothing away" \
	says "OK       1 added line(s) with translation calls since two; $POT was regenerated after all of them ($(git log -1 --format='%h %cs' "$R"))"
pot_repo
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; commit "feat: new string"
pot_text 1.1.0 3 > "$POT"; pot_text 1.1.0 3 > languages/z.pot
mkdir -p vendor/lib node_modules/lib dist/lib hub
for d in vendor/lib node_modules/lib dist/lib hub; do pot_text 5.0.0 3 > "$d/lib.pot"; done
printf '<?php\n/**\n * Plugin Name: Hub\n * Version: 5.0.0\n * Text Domain: hub\n */\n' > hub/hub.php
git add -A && git commit -q -m "chore: other .pot files"
git tag -f others 1.0.0 >/dev/null
run check
regen_or_new() { ! has 'hub/lib\.pot' && ! has 'vendor/lib' && ! has 'node_modules/lib' && ! has 'dist/lib' && has "^OK +1 added line.*; languages/z\.pot was regenerated"; }
expect "pot regen: the .pot of a dependency, a build and another plugin is not this plugin's" regen_or_new
pot_repo
pot_text 1.0.0 3 > languages/日本.pot; pot_text 1.0.0 3 > languages/z.pot; commit "chore: more .pot files"; git tag -f names >/dev/null
printf "<?php\necho __( 'New', 'potted' );\n" > a.php; commit "feat: new string"
pot_text 1.1.0 3 > "$POT"; pot_text 1.1.0 3 > languages/z.pot; commit "chore: bump"
run check --since names
expect "pot regen: every .pot changed only in its header is named" \
	says "WARN     1 added line(s) with translation calls since names and no .pot change outside the header of $POT, languages/z.pot — a POT regen is probably needed"
pot_text 1.1.0 3 "$NEW" > languages/日本.pot; commit "chore: regenerate"; R="$(git rev-parse HEAD)"
run check --since names
expect "pot regen: a .pot whose name is not ASCII is read" \
	says "OK       1 added line(s) with translation calls since names; languages/日本.pot was regenerated after all of them ($(git log -1 --format='%h %cs' "$R"))"
expect "project id: a .pot whose name is not ASCII is read" says "WARN     languages/日本.pot: Project-Id-Version 'Potted 1.1.0' does not end in 1.0.0 — set that line, or regenerate the POT"
# in a monorepo, the .pot of the plugin next to it
pot_repo
mkdir -p plugins/a/vendor plugins/b
cp potted.php readme.txt plugins/a/; pot_text 1.0.0 3 > plugins/a/a.pot; pot_text 7.0.0 3 > plugins/b/b.pot; pot_text 7.0.0 3 > plugins/a/vendor/v.pot
commit "chore: monorepo"; git tag -f mono >/dev/null
printf "<?php\necho __( 'New', 'potted' );\n" > plugins/a/a.php; commit "feat: new string"
pot_text 7.0.0 3 "$NEW" > plugins/b/b.pot; commit "chore: regenerate the POT of b"
run check --since mono --plugin plugins/a
expect "pot regen: a monorepo neighbour's regen is not this plugin's" \
	says "WARN     1 added line(s) with translation calls since mono and no .pot change — a POT regen is probably needed"
neighbour() { [ "$RC" -eq 0 ] && has '^OK +plugins/a/a\.pot: Project-Id-Version ends in 1\.0\.0$' && [ "$(LC_ALL=C grep -c 'Project-Id-Version' <<<"$OUT")" -eq 1 ]; }
expect "project id: a monorepo neighbour's .pot and this plugin's vendor/ are not read" neighbour

# ---- Project-Id-Version and the Upgrade Notice (issue #88) ---------------
# Both are read in the working tree, as the versions and the readme are, and
# only warn. The version of the previous release is read at --since.
echo "== project id"
pot_repo
sed -e 's/1\.0\.0/1.1.0/' potted.php > "$W/p" && cat "$W/p" > potted.php
printf '=== Potted ===\nStable tag: 1.1.0\n\n== Changelog ==\n\n= 1.1.0 =\n* Second (#2)\n\n= 1.0.0 =\n* First (#1)\n' > readme.txt
commit "chore: bump"; BUMPED="$(git rev-parse HEAD)"
run check
expect "project id: a .pot left at the old version is warned, without failing the check" \
	says "WARN     $POT: Project-Id-Version 'Potted 1.0.0' does not end in 1.1.0 — set that line, or regenerate the POT"
id_scene() { # $1 = the Project-Id-Version line (printf format)
	# shellcheck disable=SC2059
	{ printf 'msgid ""\nmsgstr ""\n'; printf "$1"; printf '"X-Domain: potted\\n"\n\nmsgid "Project-Id-Version: 9.9.9"\nmsgstr ""\n'; } > "$POT"
	run check
}
ID_OK="OK       $POT: Project-Id-Version ends in 1.1.0"
ID_NONE="WARN     $POT has no Project-Id-Version (expected one that ends in 1.1.0)"
id_stale() { says "WARN     $POT: Project-Id-Version '$1' does not end in 1.1.0 — set that line, or regenerate the POT"; }
id_scene '"Project-Id-Version: Potted 1.1.0\\n"\n'
expect "project id: a .pot at the version is OK" says "$ID_OK"
id_scene '"Project-Id-Version: 1.1.0\\n"\n'
expect "project id: the version alone is OK" says "$ID_OK"
id_scene '"Project-Id-Version: Potted 1.1.0 \\n"\r\n'
expect "project id: a CRLF line with a space before its end is OK" says "$ID_OK"
id_scene '"Project-Id-Version: Potted 11.1.0\\n"\n'
expect "project id: 11.1.0 does not end in 1.1.0" id_stale 'Potted 11.1.0'
id_scene '"Project-Id-Version: Potted 3.1.1.0\\n"\n'
expect "project id: 3.1.1.0 does not end in 1.1.0" id_stale 'Potted 3.1.1.0'
id_scene '"Project-Id-Version: Potted, a name that msgcat wraps "\n"1.1.0\\n"\n'
expect "project id: a value wrapped before the version is OK" says "$ID_OK"
id_scene '"Project-Id-Version: "\r\n"Potted "\r\n"1.0.0\\n"\r\n'
expect "project id: a value wrapped twice, CRLF, is read whole" id_stale 'Potted 1.0.0'
{ printf 'msgid ""\nmsgstr ""\n"Project-Id-Version: Potted 1.1.0"\nmsgid "Potted"\nmsgstr ""\n'; } > "$POT"
run check
expect "project id: a header that ends without a line break ends at the next entry" says "$ID_OK"
# a string of the plugin with such a line: below a header without it, and without a header
STRING='msgid ""\n"text"\n"Project-Id-Version: 1.1.0\\n"\n"more"\nmsgstr ""\n'
for head in 'msgid ""\nmsgstr ""\n"X-Domain: potted\\n"\n\n' '# no header\n'; do
	# shellcheck disable=SC2059
	printf "$head$STRING" > "$POT"
	run check
	expect "project id: a string is not the header (${head%%\\n*})" says "$ID_NONE"
done
printf 'msgid "Potted"\nmsgstr ""\n"Project-Id-Version: 1.1.0\\n"\n' > "$POT"
run check
expect "project id: the msgstr of another entry is not the header" says "$ID_NONE"
printf '\357\273\277msgid ""\nmsgstr ""\n"Project-Id-Version: Potted 1.1.0\\n"\n' > "$POT"
run check
expect "project id: a header right after a byte order mark is read" says "$ID_OK"
id_scene '"Project-Id-Version: Potted 1.1.0.1\\n"\n'
expect "project id: 1.1.0.1 does not end in 1.1.0" id_stale 'Potted 1.1.0.1'
id_scene '"Project-Id-Version: Potted 1.110\\n"\n'
expect "project id: the dots of the version are dots" id_stale 'Potted 1.110'
id_scene '"Project-Id-Version: Potted\\n"\n'
expect "project id: a name without a version is warned" id_stale 'Potted'
id_scene ''
expect "project id: a .pot without the line is warned" says "$ID_NONE"
rm "$POT"
run check
no_id() { [ "$RC" -eq 0 ] && has '^DONE$' && ! has 'Project-Id-Version'; }
expect "project id: a tracked .pot that is not in the working tree is left out" no_id
git checkout -q -- "$POT"
# only this plugin's own, tracked .pot files
only_potted() { [ "$RC" -eq 0 ] && [ "$(LC_ALL=C grep -c 'Project-Id-Version' <<<"$OUT")" -eq 1 ] && has "^WARN +$POT: Project-Id-Version"; }
mkdir -p vendor/lib node_modules/lib dist/lib hub
for d in vendor/lib node_modules/lib dist/lib hub; do pot_text 5.0.0 3 > "$d/lib.pot"; done
printf '<?php\n/**\n * Plugin Name: Hub\n * Version: 5.0.0\n * Text Domain: hub\n */\n' > hub/hub.php
commit "chore: other .pot files"
pot_text 5.0.0 3 > languages/untracked.pot
run check
expect "project id: dependencies, builds, another plugin and an untracked .pot are not read" only_potted
rm languages/untracked.pot
git reset -q --hard "$BUMPED"

echo "== upgrade notice check"
notice_scene() { # $1 = what follows the changelog (printf format), $2... = more arguments of check
	git checkout -q -- readme.txt
	# shellcheck disable=SC2059
	printf "$1" >> readme.txt
	shift; run check "$@"
}
NOTICE_WARN="WARN     readme.txt Upgrade Notice has '= 1.0.0 =' (the previous release) and no '= 1.1.0 =' — add one unless this release needs none"
NOTICE_OK="OK       readme.txt Upgrade Notice has '= 1.1.0 ='"
no_notice() { [ "$RC" -eq 0 ] && has '^DONE$' && ! has 'Upgrade Notice'; }
notice_scene ''
expect "notice: a readme without the section is not asked for one" no_notice
notice_scene '\n== Upgrade Notice ==\n\n= 1.0.0 =\nOld.\n'
expect "notice: one for the previous release and none for this one is warned, without failing the check" says "$NOTICE_WARN"
notice_scene '\n== Upgrade Notice ==\n\n= 1.0.0 =\nOld.\n' --since "$(git rev-parse 1.0.0)"
expect "notice: the previous version is read from the plugin file, not from the name of --since" says "$NOTICE_WARN"
notice_scene '\n== Upgrade Notice ==\n\n= 1.1.0 =\nNew.\n\n= 1.0.0 =\nOld.\n'
expect "notice: one for this version is OK" says "$NOTICE_OK"
notice_scene '\n== Upgrade Notice ==\n\n= 0.9.0 =\nOlder.\n'
expect "notice: one for an older release only is not asked for" no_notice
notice_scene '\n## Upgrade Notice ##\r\n\r\n### 1.1.0\r\nNew.\r\n'
expect "notice: Markdown headings and CRLF are read as the WordPress.org parser does" says "$NOTICE_OK"
notice_scene '\n== Upgrade Notice ==\n\n= 1.1.0 - 2026-02-01 =\nNew.\n\n= 1.0.0 =\nOld.\n'
expect "notice: a heading with a date is not the notice of the version" says "$NOTICE_WARN"
notice_scene '\n== Upgrade Notice ==\n\n= 1.0.0 =\nOld.\n\n== More ==\n\n= 1.1.0 =\nNot a notice.\n'
expect "notice: a heading in the next section is not a notice" says "$NOTICE_WARN"
notice_scene '\n== Upgrade Notice ==\n\n= 1a1.0 =\nNot this version.\n\n1.1.0\nNo heading.\n\n= 1.0.0 =\nOld.\n'
expect "notice: only a heading with this very version counts" says "$NOTICE_WARN"
notice_scene '\n== Upgrade Notice ==\n\n= 1a0.0 =\nNot the previous version.\n'
expect "notice: only a heading with the very previous version asks for one" no_notice
notice_scene '\n== Upgrade Notice ==\n\n  = 1.1.0 =\nNew.\n'
expect "notice: an indented heading counts" says "$NOTICE_OK"
notice_scene ''
git mv potted.php renamed.php; commit "refactor: rename the plugin file"
run check
expect "notice: a plugin file that <since> does not have: nothing is asked, check goes on" no_notice
unset FAKE_PRS

# ---- bytes that are not UTF-8 (issue #56) --------------------------------
# In a UTF-8 locale macOS awk stops ("towc: multibyte conversion failure",
# exit 2) at the first regex on such a line: one Latin-1 byte in readme.txt cut
# the changelog block short (prs read every #N as unreferenced) and left a bump
# with the versions rewritten and no heading. The script runs under
# en_US.UTF-8 here whatever the caller's locale; the test's own tools read
# the fixtures under LC_ALL=C.
echo "== invalid UTF-8"
run8() { OUT="$(LC_ALL=en_US.UTF-8 "$SCRIPT" "$@" 2>&1)"; RC=$?; }
B=$'\351'   # é in Latin-1
if printf 'caf%s\n' "$B" | LC_ALL=en_US.UTF-8 awk '/x/' >/dev/null 2>&1; then
	echo "  NOTE - awk does not stop on a byte that is not UTF-8 here: the scenes below pass with or without LC_ALL=C"
fi
bytes_php() { # $1 = version
	printf "<?php\n/**\n * Plugin Name: Bytes\n * Version: %s\n */\ndefine( 'BYTES_VERSION', '%s' );\n// Caf%s menu since 1.0.0\n" "$1" "$1" "$B"
}
# A byte before == Changelog ==, in the newest block, on a line that holds the
# version and in the Upgrade Notice. With $2 = 1, the block bump writes for 1.1.0.
bytes_readme() { # $1 = Stable tag, $2 = 1 for the 1.1.0 block
	printf '=== Bytes ===\nContributors: caf%s\nStable tag: %s\n\n== Description ==\n\nCaf%s au lait.\n\n== Changelog ==\n\n' "$B" "$1" "$B"
	if [ "${2:-}" = 1 ]; then printf '= 1.1.0 - 2026-02-01 =\n'; cat "$W/bytes-entries.md"; printf '\n'; fi
	printf '= 1.0.0 - 2026-01-01 =\n* **Added** - Caf%s first, before 1.0.0\n\n== Upgrade Notice ==\n\n= 1.0.0 =\nCaf%s.\n' "$B" "$B"
}
# #11 on a line with the byte, #12 with the byte right after the number, #13 after both
printf '* **Fixed** - Caf%s menu (#11)\n* **Fixed** - Bytes next to the number (#12%s)\n* **Fixed** - The other thing (#13)\n' "$B" "$B" > "$W/bytes-entries.md"
git init -q --bare "$W/bytes.git"
git clone -q "$W/bytes.git" "$W/bytes" 2>/dev/null
cd "$W/bytes" || exit 1
git config user.email t@example.com
git config user.name tester
git checkout -q -b main
bytes_php 1.0.0 > bytes.php
bytes_readme 1.0.0 > readme.txt
git add -A && git commit -q -m init && git tag 1.0.0
# A tag named with the byte: macOS cannot write it as a loose ref (Illegal byte
# sequence), but packed-refs holds it, as a clone of a repository that has it writes it.
printf '%s refs/tags/caf%s\n' "$(git rev-parse HEAD)" "$B" >> .git/packed-refs
merge_pr 11 f11 includes/a.php "<?php // a"; Y11="$SHA"
merge_pr 12 f12 includes/b.php "<?php // b"; Y12="$SHA"
merge_pr 13 f13 includes/c.php "<?php // c"; Y13="$SHA"
git push -q -u origin main 2>/dev/null
export FAKE_PRS="11${TAB}${Y11}${TAB}-${TAB}fix: menu${TAB}includes/a.php
12${TAB}${Y12}${TAB}-${TAB}fix: bytes${TAB}includes/b.php
13${TAB}${Y13}${TAB}-${TAB}fix: other${TAB}includes/c.php
"

run8 detect
[ "$RC" -eq 0 ] && has '^HEADING_STYLE=date$'; check "bytes: detect reads the heading style" $?
[ "$(LC_ALL=C grep -c '^CARRIER' <<<"$OUT")" -eq 3 ] && has "^CARRIER${TAB}bytes\.php${TAB}4${TAB}" && has "^CARRIER${TAB}bytes\.php${TAB}6${TAB}" && has "^CARRIER${TAB}readme\.txt${TAB}3${TAB}Stable tag"; check "bytes: detect lists the 3 carriers" $?
has "^MENTION${TAB}bytes\.php${TAB}7${TAB}" && has "^MENTION${TAB}readme\.txt${TAB}12${TAB}"; check "bytes: lines with the version and a byte that is not UTF-8 are mentions" $?
[ "$(LC_ALL=C grep -c "^caf$B$" <<<"$(git tag --list)")" -eq 1 ] && has '^PREVIOUS_TAG=1\.0\.0$'; check "bytes: a tag name with the byte (in packed-refs) is skipped, 1.0.0 is the previous tag" $?

git checkout -q -b release/1.1.0 main
bytes_php 1.1.0 > "$W/bytes-exp.php"
bytes_readme 1.1.0 1 > "$W/bytes-exp.txt"
run8 bump 1.1.0 --date 2026-02-01 --entries "$W/bytes-entries.md"
[ "$RC" -eq 0 ] && has '^DONE version=1\.1\.0 date=2026-02-01$'; check "bytes: bump succeeds" $?
cmp -s bytes.php "$W/bytes-exp.php" && LC_ALL=C grep -q '^Stable tag: 1\.1\.0$' readme.txt; check "bytes: bump rewrites the header, the constant and the Stable tag" $?
cmp -s readme.txt "$W/bytes-exp.txt"; check "bytes: bump writes the heading and the entries at the top of the changelog, every byte kept" $?
# the next scenes start from the expected files, not from what bump wrote
git checkout -q -- .
cp "$W/bytes-exp.php" bytes.php && cp "$W/bytes-exp.txt" readme.txt
git commit -q -am "chore: bump version to 1.1.0 and add changelog"

run8 prs
has 'read at the working tree' && has "^11${TAB}code${TAB}[0-9a-f]{7}${TAB}-${TAB}yes${TAB}fix: menu$" && has "^12${TAB}code${TAB}[0-9a-f]{7}${TAB}-${TAB}yes${TAB}" && has "^13${TAB}code${TAB}[0-9a-f]{7}${TAB}-${TAB}yes${TAB}"; check "bytes: prs (working tree) finds #11 on the line with the byte, #12 next to it and #13 after it" $?
git push -q -u origin release/1.1.0 2>/dev/null
run8 prs
has 'read at origin/release/1\.1\.0' && has "^11${TAB}code${TAB}[0-9a-f]{7}${TAB}-${TAB}yes${TAB}" && has "^12${TAB}code${TAB}[0-9a-f]{7}${TAB}-${TAB}yes${TAB}" && has "^13${TAB}code${TAB}[0-9a-f]{7}${TAB}-${TAB}yes${TAB}"; check "bytes: prs (the release branch through git show) finds #11, #12 and #13" $?

printf '* **Fixed** - Caf%s late (#14)\n' "$B" > "$W/bytes-more.md"
run8 add-entries "$W/bytes-more.md"
[ "$RC" -eq 0 ] && has '1 new line\(s\) under .= 1\.1\.0' && [ "$(LC_ALL=C awk -v want='* **Fixed** - The other thing (#13)' 'prev == want { print; exit } { prev = $0 }' readme.txt)" = "$(cat "$W/bytes-more.md")" ]; check "bytes: add-entries finds the newest heading and appends after the last bullet" $?
git checkout -q -- readme.txt

run8 check
[ "$RC" -eq 0 ] && has '^OK +heading: = 1\.1\.0 - 2026-02-01 =$' && has '^OK +every code PR'; check "bytes: check finds the heading and every code PR" $?
has '^OK +readme sections within the WordPress\.org word limits: .*changelog [0-9]+/5000'; check "bytes: check counts the readme sections" $?
# issue #87: the lock file is read under the UTF-8 locale too. The byte sits
# inside the stale version, where the regex that takes the value has to cross
# it (on a line no regex reads, awk does not stop, with or without LC_ALL=C).
# Staged for this scene only, then taken away.
printf '{\n  "name": "bytes",\n  "version": "1.1.0"\n}\n' > package.json
printf '{\n  "name": "bytes",\n  "version": "1.1.0",\n  "packages": {\n    "": {\n      "name": "bytes",\n      "version": "1.0.0-caf%s"\n    }\n  }\n}\n' "$B" > package-lock.json
git add package.json package-lock.json
run8 check
expect "bytes: check reads a lock file whose stale version holds the byte" lock_says 1 'MISSING  package-lock.json version is not 1.1.0 (line 7)'
git rm -q -f package.json package-lock.json
# issue #86, #88: the .pot and the Upgrade Notice under the UTF-8 locale. The
# byte is in the name of the plugin (cart-bridge-jp's holds a dash), in the first
# reference and in the heading of an older notice, where the regexes meet it.
bytes_pot() { printf 'msgid ""\nmsgstr ""\n"Project-Id-Version: Caf%s %s\\n"\n\n#: caf%s.php:%s\nmsgid "Menu"\nmsgstr ""\n' "$B" "$1" "$B" "$2"; }
bytes_pot 1.0.0 1 > bytes.pot; git add bytes.pot; git commit -q -m "chore: POT"
bytes_pot 1.0.0 2 > bytes.pot; printf "<?php\necho __( 'Menu', 'bytes' );\n" > includes/d.php; git add -A; git commit -q -m "feat: string and POT"; YR="$(git log -1 --format='%h %cs')"
bytes_pot 1.1.0 2 > bytes.pot; git commit -q -am "chore: POT header"
printf '\n= 0.9%s =\nOlder.\n' "$B" >> readme.txt
run8 check
[ "$RC" -eq 0 ] && LC_ALL=C grep -qF "bytes.pot was regenerated after all of them ($YR)" <<<"$OUT"; check "bytes: check finds the regen behind a header-only commit" $?
has '^OK +bytes\.pot: Project-Id-Version ends in 1\.1\.0$'; check "bytes: check reads the Project-Id-Version" $?
has "^WARN +readme\.txt Upgrade Notice has '= 1\.0\.0 ='"; check "bytes: check reads the Upgrade Notice" $?
git reset -q --hard HEAD~3

git checkout -q main
git merge -q --no-ff -m "Merge pull request #15 from x/release/1.1.0" release/1.1.0
git push -q origin main 2>/dev/null
run8 tag 1.1.0 --dry-run
[ "$RC" -eq 0 ] && has '^DRY-RUN'; check "bytes: tag finds the changelog heading" $?

# A byte only in an older block: the heading style and the version lines read
# fine, and bump got as far as rewriting the versions before it stopped. Its
# CLAUDE.md writes the version after a full-width colon: under LC_ALL=C the
# pattern (:|：) is two byte sequences, still one carrier.
git init -q "$W/older"
cd "$W/older" || exit 1
git config user.email t@example.com
git config user.name tester
printf '<?php\n/**\n * Plugin Name: Older\n * Version: 1.0.0\n */\n' > older.php
printf -- '- バージョン：1.0.0\n' > CLAUDE.md
printf '=== Older ===\nStable tag: 1.0.0\n\n== Changelog ==\n\n= 1.0.0 - 2026-01-01 =\n* Plain (#1)\n\n= 0.9.0 - 2025-12-01 =\n* Caf%s first\n' "$B" > readme.txt
git add -A && git commit -q -m init
run8 bump 1.1.0 --date 2026-02-01
[ "$RC" -eq 0 ] && LC_ALL=C grep -q '^ \* Version: 1\.1\.0$' older.php && [ "$(LC_ALL=C sed -n '6p' readme.txt)" = '= 1.1.0 - 2026-02-01 =' ]; check "bytes: a byte in an older block does not leave the versions bumped without a heading" $?
has '^CLAUDE\.md:1: 1\.0\.0 -> 1\.1\.0$' && LC_ALL=C grep -qx -- '- バージョン：1\.1\.0' CLAUDE.md; check "bytes: 'バージョン：x.y.z' (full-width colon) is still a carrier under LC_ALL=C" $?
unset FAKE_PRS

# ---- bump: the .pot header and the Upgrade Notice (issue #88) ------------
# Each scene starts from the tag 1.0.0 and compares whole files, so a byte
# that changes anywhere else in them fails it.
echo "== bump pot and notice"
git init -q --bare "$W/hdr.git"
git clone -q "$W/hdr.git" "$W/hdr" 2>/dev/null
cd "$W/hdr" || exit 1
git config user.email t@example.com
git config user.name tester
git config core.autocrlf false
git checkout -q -b main
export FAKE_PRS=""
printf "<?php\n/**\n * Plugin Name: Hdr\n * Version: 1.0.0\n * Text Domain: hdr\n */\ndefine( 'HDR_VERSION', '1.0.0' );\n" > hdr.php
printf '=== Hdr ===\nStable tag: 1.0.0\n\n== Changelog ==\n\n= 1.0.0 =\n* First (#1)\n' > readme.txt
git add -A && git commit -q -m init && git push -q -u origin main 2>/dev/null
git tag 1.0.0
HP=languages/hdr.pot
mkdir -p "$W/want"
# A .pot whose header holds $1 (printf format: the Project-Id-Version lines). Its
# body has a string that reads like the header line and one that holds a version.
hdr_pot() {
	printf '# Copyright (C) 2026 Hdr 1.0.0\nmsgid ""\nmsgstr ""\n'
	# shellcheck disable=SC2059
	printf "$1"
	printf '"X-Generator: WP-CLI 1.0.0\\n"\n\n#: hdr.php:1\nmsgid ""\n"Project-Id-Version: Hdr 1.0.0\\n"\nmsgstr ""\n\nmsgid "Hdr 1.0.0"\nmsgstr ""\n'
}
hdr_repo() { git checkout -q -f main && git reset -q --hard 1.0.0 && git clean -q -fdx && git checkout -q -B work && mkdir -p languages; }
# $1 = header lines before, $2 = after (printf formats), then bump's own arguments
pot_scene() {
	hdr_repo
	hdr_pot "$1" > "$HP"; hdr_pot "$2" > "$W/want/pot"
	commit "feat: POT"
	shift 2
	run bump 1.1.0 "$@"
}
# the bump ended well, the .pot is byte for byte the expected one, and each $1... is a whole line of the output
pot_is() {
	[ "$RC" -eq 0 ] && has '^DONE version=1\.1\.0 ' && cmp -s "$HP" "$W/want/pot" || return 1
	local l
	for l in "$@"; do LC_ALL=C grep -qxF -- "$l" <<<"$OUT" || return 1; done
}
lacks() { ! LC_ALL=C grep -qxF -- "$1" <<<"$OUT"; } # $1 = a whole line
pot_quiet() { ! has '^NOTE'; }
wrote() { printf '%s:%s: %s -> 1.1.0 (Project-Id-Version)' "$HP" "$1" "$2"; } # $1 = line, $2 = old
was() { printf "NOTE %s: Project-Id-Version was '%s', not at 1.0.0 — is this the POT of this plugin, and up to date? Only this line was changed" "$HP" "$1"; }
left() { printf "NOTE %s: Project-Id-Version '%s' does not end in a version that can be replaced; left alone" "$HP" "$1"; }

pot_scene '"Project-Id-Version: Hdr 1.0.0\\n"\n' '"Project-Id-Version: Hdr 1.1.0\\n"\n'
expect "pot header: the version is set, the look-alike lines of the body are not" pot_is "$(wrote 4 1.0.0)"
expect "pot header: nothing to note about a .pot at the current version" pot_quiet
pot_scene '"Project-Id-Version: 1.0.0 for 1.0.0 1.0.0\\n"\n' '"Project-Id-Version: 1.0.0 for 1.0.0 1.1.0\\n"\n'
expect "pot header: only the version at the end is set, not the same digits in the name" pot_is "$(wrote 4 1.0.0)"
pot_scene '"Project-Id-Version: 1.0.0\\n"\n' '"Project-Id-Version: 1.1.0\\n"\n'
expect "pot header: a value that is only the version" pot_is "$(wrote 4 1.0.0)"
pot_scene '"Project-Id-Version: Hdr 0.9.0\\n"\n' '"Project-Id-Version: Hdr 1.1.0\\n"\n'
expect "pot header: an older version is set too, and its old value is noted" pot_is "$(wrote 4 0.9.0)" "$(was 'Hdr 0.9.0')"
pot_scene '"Project-Id-Version: Hdr 0.9.0-beta.2\\n"\n' '"Project-Id-Version: Hdr 1.1.0\\n"\n'
expect "pot header: an older version goes with its suffix" pot_is "$(wrote 4 0.9.0-beta.2)" "$(was 'Hdr 0.9.0-beta.2')"
pot_scene '"Project-Id-Version: Hdr 11.0.0\\n"\n' '"Project-Id-Version: Hdr 1.1.0\\n"\n'
expect "pot header: 11.0.0 is not the current 1.0.0 behind a 1" pot_is "$(wrote 4 11.0.0)" "$(was 'Hdr 11.0.0')"
pot_scene '"Project-Id-Version: Hdr 1.1.0\\n"\n' '"Project-Id-Version: Hdr 1.1.0\\n"\n'
expect "pot header: one that is at the new version already" pot_is "$HP:4: Project-Id-Version is already at 1.1.0"
pot_scene '"Project-Id-Version: Hdr for WooCommerce\\n"\n' '"Project-Id-Version: Hdr for WooCommerce\\n"\n'
expect "pot header: a value without a version is left alone with a NOTE" pot_is "$(left 'Hdr for WooCommerce')"
pot_scene '"Project-Id-Version: Hdr 1.0.0 (draft)\\n"\n' '"Project-Id-Version: Hdr 1.0.0 (draft)\\n"\n'
expect "pot header: a version that does not end the value is left alone" pot_is "$(left 'Hdr 1.0.0 (draft)')"
pot_scene '"Project-Id-Version: Hdr .1.0.0\\n"\n' '"Project-Id-Version: Hdr .1.0.0\\n"\n'
expect "pot header: a version that does not stand on its own is left alone" pot_is "$(left 'Hdr .1.0.0')"
pot_scene '' ''
expect "pot header: a .pot without the line gets none, with a NOTE" pot_is "NOTE $HP has no Project-Id-Version; none is written"
pot_scene '"Project-Id-Version: A long name with 1.0.0 in it "\n"Hdr 1.0.0\\n"\n' '"Project-Id-Version: A long name with 1.0.0 in it "\n"Hdr 1.1.0\\n"\n'
expect "pot header: a wrapped value is set on the line it ends on" pot_is "$(wrote 5 1.0.0)"
pot_scene '"Project-Id-Version: Hdr 1.0.0"\n"\\n"\n' '"Project-Id-Version: Hdr 1.1.0"\n"\\n"\n'
expect "pot header: a value with its newline on the next line" pot_is "$(wrote 4 1.0.0)"
pot_scene '"Project-Id-Version: Hdr 0.9.0-"\n"beta\\n"\n' '"Project-Id-Version: Hdr 0.9.0-"\n"beta\\n"\n'
expect "pot header: a version that is broken over two lines is left alone" pot_is "$(left 'Hdr 0.9.0-beta')"
pot_scene '"Project-Id-Version: Hdr 1.0.0 \\n" \n' '"Project-Id-Version: Hdr 1.1.0 \\n" \n'
expect "pot header: blanks after the version stay" pot_is "$(wrote 4 1.0.0)"

# the last line of the file has no newline, and gets none
hdr_repo
printf 'msgid ""\nmsgstr ""\n"X: y\\n"\n"Project-Id-Version: Hdr 1.0.0\\n"' > "$HP"; commit "feat: POT"
printf 'msgid ""\nmsgstr ""\n"X: y\\n"\n"Project-Id-Version: Hdr 1.1.0\\n"' > "$W/want/pot"
run bump 1.1.0
expect "pot header: a file that ends without a newline still does" pot_is "$(wrote 4 1.0.0)"

# a .pot that cannot be read or written: nothing is half bumped (root can do both)
refused() { # $1 = the message; the work tree is as it was
	[ "$RC" -eq 2 ] && LC_ALL=C grep -qxF -- "release-bump: bump: $1" <<<"$OUT" && [ -z "$(git status --porcelain)" ]
}
hdr_repo
hdr_pot '"Project-Id-Version: Hdr 1.0.0\\n"\n' > "$HP"; cp "$HP" "$W/want/pot"
printf '{\n  "name": "hdr",\n  "version": "1.0.0"\n}\n' > package.json; commit "feat: POT"
chmod a-w "$HP"
if [ -w "$HP" ]; then echo "  skip - pot header: a .pot without permissions (this user can write it)"; else
	run bump 1.1.0
	expect "pot header: a .pot that cannot be written: refused before anything is written" refused "cannot read and write $HP"
	chmod u+w,a-r "$HP"
	run bump 1.1.0 --allow-dirty   # git cannot tell that the file is unchanged
	chmod u+r "$HP"
	expect "pot header: a .pot that cannot be read: refused before anything is written" refused "cannot read and write $HP"
	chmod a-r "$HP"
	run detect
	chmod u+r "$HP"
	unread_shown() { [ "$RC" -eq 0 ] && has "^POT${TAB}$HP${TAB}-${TAB}\(cannot be read\)\$"; }
	expect "pot header: detect goes on past a .pot that cannot be read" unread_shown
	# it stops being writable on the way: here the fake npm, which runs before, sees to that
	mv "$W/bin/npm" "$W/npm.kept"
	printf '#!/bin/sh\nchmod a-w "%s"\n' "$HP" > "$W/bin/npm"; chmod +x "$W/bin/npm"
	run bump 1.1.0
	mv -f "$W/npm.kept" "$W/bin/npm"
	not_written() { [ "$RC" -eq 2 ] && cmp -s "$HP" "$W/want/pot" && has "^release-bump: bump: cannot write $HP " && lacks "$(wrote 4 1.0.0)" && ! has '^DONE'; }
	expect "pot header: a write that fails is not reported as written" not_written
fi
chmod u+rw "$HP"

# a .pot that is gone from the work tree, and a name that git would quote
hdr_repo
hdr_pot '"Project-Id-Version: Hdr 1.0.0\\n"\n' > "$HP"; cp "$HP" languages/gone.pot; cp "$HP" 'languages/a "b".pot'; commit "feat: POT"
rm languages/gone.pot
run detect
gone_unlisted() { [ "$RC" -eq 0 ] && has "^POT${TAB}$HP${TAB}" && ! has 'gone'; }
expect "pot header: detect skips a deleted .pot" gone_unlisted
run bump 1.1.0 --allow-dirty
gone_skipped() { [ "$RC" -eq 0 ] && has '^DONE' && ! has 'gone' && [ ! -e languages/gone.pot ] && LC_ALL=C grep -qF 'Hdr 1.1.0' 'languages/a "b".pot' && LC_ALL=C grep -qF 'Hdr 1.1.0' "$HP"; }
expect "pot header: a deleted .pot is skipped, one with a quote in its name is not" gone_skipped

# a byte order mark and CRLF
bom_pot() { printf '\357\273\277msgid ""\r\nmsgstr ""\r\n"Project-Id-Version: Hdr %s\\n"\r\n\r\nmsgid "a"\r\nmsgstr ""\r\n' "$1"; }
hdr_repo
bom_pot 1.0.0 > "$HP"; bom_pot 1.1.0 > "$W/want/pot"; commit "feat: POT"
run bump 1.1.0
expect "pot header: a byte order mark and CRLF are kept" pot_is "$(wrote 3 1.0.0)"

# which files: the ones check looks at
hdr_repo
mkdir -p vendor/x node_modules/x dist plugins/other modules
for f in languages/hdr.pot languages/two.pot modules/m.pot vendor/x/x.pot node_modules/x/x.pot dist/d.pot plugins/other/o.pot languages/hdr-ja.po; do
	hdr_pot '"Project-Id-Version: Hdr 1.0.0\\n"\n' > "$f"
done
printf 'Hdr 1.0.0' > languages/hdr-ja.mo
printf "<?php\n/**\n * Plugin Name: Other\n * Version: 1.0.0\n * Text Domain: other\n */\n" > plugins/other/other.php
git add -A -f && git commit -q -m "feat: many"
hdr_pot '"Project-Id-Version: Hdr 1.0.0\\n"\n' > languages/untracked.pot; cp languages/untracked.pot "$W/want/untracked"
printf '%s\n' hdr.php languages/hdr.pot languages/two.pot modules/m.pot readme.txt > "$W/want/files"
run detect
OUT_DETECT="$(LC_ALL=C grep '^POT' <<<"$OUT")"
pots_listed() { [ "$OUT_DETECT" = "$(for f in languages/hdr.pot languages/two.pot modules/m.pot; do printf 'POT\t%s\t4\tHdr 1.0.0\n' "$f"; done)" ]; }
expect "pot header: detect lists the .pot files bump writes, with their value" pots_listed
run bump 1.1.0 --allow-dirty
only_ours() { [ "$RC" -eq 0 ] && [ "$(git diff --name-only)" = "$(cat "$W/want/files")" ] && cmp -s languages/untracked.pot "$W/want/untracked"; }
expect "pot header: dependencies, builds, another plugin, .po, .mo and untracked files are left alone" only_ours

hdr_repo
hdr_pot '' > "$HP"; commit "feat: POT"
run detect
expect "pot header: detect shows a .pot without the line" has "^POT${TAB}$HP${TAB}-${TAB}\(no Project-Id-Version\)\$"

# a .pot that is a link: what it points to may be outside the repository
hdr_repo
hdr_pot '"Project-Id-Version: Hdr 1.0.0\\n"\n' > "$W/want/outside.pot"; cp "$W/want/outside.pot" "$W/want/outside.old"
ln -s "$W/want/outside.pot" "$HP"; commit "feat: link"
run bump 1.1.0
link_kept() { [ "$RC" -eq 0 ] && [ -L "$HP" ] && cmp -s "$W/want/outside.pot" "$W/want/outside.old" && LC_ALL=C grep -qxF "NOTE $HP is a symbolic link; its Project-Id-Version is left alone" <<<"$OUT"; }
expect "pot header: a symbolic link is not written through" link_kept

chmod a-w "$W/want/outside.pot"
git checkout -q -- . && run bump 1.1.0
chmod u+w "$W/want/outside.pot"
expect "pot header: a link whose target cannot be written does not stop the bump" link_kept

# a link that points nowhere, and one to a directory: shown and noted too
hdr_repo
mkdir -p d; : > d/x; ln -s "$W/no-such.pot" "$HP"; ln -s ../d languages/dir.pot; commit "feat: links"
run detect
links_shown() { [ "$RC" -eq 0 ] && has "^POT${TAB}$HP${TAB}-${TAB}\(cannot be read\)\$" && has "^POT${TAB}languages/dir\.pot${TAB}-${TAB}\(cannot be read\)\$"; }
expect "pot header: detect shows a link that leads to no file" links_shown
run bump 1.1.0
links_noted() { [ "$RC" -eq 0 ] && has '^DONE' && ! lacks "NOTE $HP is a symbolic link; its Project-Id-Version is left alone" && ! lacks "NOTE languages/dir.pot is a symbolic link; its Project-Id-Version is left alone"; }
expect "pot header: a link that leads to no file gets the NOTE of a link" links_noted

# a plugin directory: its own .pot only
git init -q "$W/hdrmono" && cd "$W/hdrmono" || exit 1
git config user.email t@example.com
git config user.name tester
mkdir -p plugins/a plugins/b
for p in a b; do
	printf "<?php\n/**\n * Plugin Name: %s\n * Version: 1.0.0\n * Text Domain: %s\n */\n" "$p" "$p" > "plugins/$p/$p.php"
	printf '=== %s ===\nStable tag: 1.0.0\n\n== Changelog ==\n\n= 1.0.0 =\n* First\n\n== Upgrade Notice ==\n\n= 1.0.0 =\nOld.\n' "$p" > "plugins/$p/readme.txt"
	hdr_pot '"Project-Id-Version: P 1.0.0\\n"\n' > "plugins/$p/$p.pot"
done
hdr_pot '"Project-Id-Version: Root 1.0.0\\n"\n' > root.pot
commit init
printf 'New.\n' > "$W/hdr-new.txt"
run bump 1.1.0 --plugin plugins/a --upgrade-notice "$W/hdr-new.txt"
mono_ours() { [ "$RC" -eq 0 ] && [ "$(git diff --name-only | tr '\n' ' ')" = 'plugins/a/a.php plugins/a/a.pot plugins/a/readme.txt ' ] && [ "$(LC_ALL=C grep -c '^= 1\.1\.0 =$' plugins/a/readme.txt)" -eq 2 ]; }
expect "pot header: with --plugin, that plugin's .pot and readme only" mono_ours
cd "$W/hdr" || exit 1

# -- the Upgrade Notice. The readme is written as: $1 what follows the
# changelog, before; $2 the same after (printf formats). The text of the notice
# is in $W/hdr-notice.txt
hdr_readme() { # $1 = Stable tag, $2 = 1 for the new block, $3 = what follows (printf format)
	printf '=== Hdr ===\nStable tag: %s\n\n== Changelog ==\n\n' "$1"
	if [ "$2" = 1 ]; then printf '= 1.1.0 =\n\n'; fi
	printf '= 1.0.0 =\n* First (#1)\n'
	# shellcheck disable=SC2059
	printf "$3"
}
notice_bump() { # $1 = before, $2 = after
	hdr_repo
	hdr_readme 1.0.0 0 "$1" > readme.txt; hdr_readme 1.1.0 1 "$2" > "$W/want/readme"
	git add -A && git commit -q --allow-empty -m "docs: readme"
	run bump 1.1.0 --upgrade-notice "$W/hdr-notice.txt"
}
readme_is() { # $1 = a line of the output
	[ "$RC" -eq 0 ] && has '^DONE version=1\.1\.0 ' && cmp -s readme.txt "$W/want/readme" && LC_ALL=C grep -qxF -- "$1" <<<"$OUT"
}
lacks_line() { [ "$RC" -eq 0 ] && lacks "$1"; }
ADDED="readme.txt: added '= 1.1.0 =' to the Upgrade Notice"
printf 'Read \\this & that: 100%% 日本.\n' > "$W/hdr-notice.txt"
N='Read \\this & that: 100%% 日本.'   # the same as a printf format
notice_bump '\n== Upgrade Notice ==\n\n= 1.0.0 =\nOld.\n' "\n== Upgrade Notice ==\n\n= 1.1.0 =\n$N\n\n= 1.0.0 =\nOld.\n"
expect "notice bump: the new one goes above the newest" readme_is "$ADDED"
notice_bump '\n== Upgrade Notice ==\n= 1.0.0 =\nOld.\n\n== More ==\n\n= 1.0.0 =\nx\n' "\n== Upgrade Notice ==\n= 1.1.0 =\n$N\n\n= 1.0.0 =\nOld.\n\n== More ==\n\n= 1.0.0 =\nx\n"
expect "notice bump: no blank line below the section title, and a section after it" readme_is "$ADDED"
notice_bump '\n== Upgrade Notice ==\n\nNotes.\n \n\n= 1.0.0 =\nOld.\n' "\n== Upgrade Notice ==\n\nNotes.\n \n\n= 1.1.0 =\n$N\n\n= 1.0.0 =\nOld.\n"
expect "notice bump: text before the first heading stays before the new one" readme_is "$ADDED"
notice_bump '\n== Upgrade Notice ==\n' "\n== Upgrade Notice ==\n\n= 1.1.0 =\n$N\n"
expect "notice bump: an empty section at the end of the readme" readme_is "$ADDED"
notice_bump '\n== Upgrade Notice ==\n\n\n== More ==\n\nx\n' "\n== Upgrade Notice ==\n\n= 1.1.0 =\n$N\n\n== More ==\n\nx\n"
expect "notice bump: an empty section before another one" readme_is "$ADDED"
notice_bump '\n== Upgrade Notice ==\n\nNotes.\n\n## More\n\nx\n' "\n== Upgrade Notice ==\n\nNotes.\n\n= 1.1.0 =\n$N\n\n## More\n\nx\n"
expect "notice bump: a section with text and no heading" readme_is "$ADDED"
notice_bump '\n## upgrade notice ##\r\n\r\n### 1.0.0\r\nOld.\r\n' "\n## upgrade notice ##\r\n\r\n= 1.1.0 =\r\n$N\r\n\r\n### 1.0.0\r\nOld.\r\n"
expect "notice bump: a Markdown title and CRLF" readme_is "$ADDED"
run check
expect "notice bump: check finds the notice bump wrote there" has "^OK +readme\.txt Upgrade Notice has '= 1\.1\.0 ='\$"
notice_bump '\n## Upgrade Notice\n### 1.0.0\nOld.\n' "\n## Upgrade Notice\n= 1.1.0 =\n$N\n\n### 1.0.0\nOld.\n"
expect "notice bump: a '###' line is a heading of the section, not another section" readme_is "$ADDED"
printf '\n \r\nOne.\r\n\r\nTwo.\r\n\r\n\n' > "$W/hdr-notice.txt"
notice_bump '\n== Upgrade Notice ==\n\n= 1.0.0 =\nOld.\n' "\n== Upgrade Notice ==\n\n= 1.1.0 =\nOne.\n\nTwo.\n\n= 1.0.0 =\nOld.\n"
expect "notice bump: blank lines around the text and its CRLF are dropped, one inside it stays" readme_is "$ADDED"
printf 'New.\n' > "$W/hdr-notice.txt"
notice_bump '\n== FAQ ==\n\nUpgrade Notice\n' '\n== FAQ ==\n\nUpgrade Notice\n'
expect "notice bump: a readme without the section is left alone with a NOTE" readme_is "NOTE readme.txt has no '== Upgrade Notice ==' section; the notice is not written"
expect "notice bump: and says nothing of a notice that was added" lacks_line "$ADDED"

notice_bump '\n== Upgrade Notice ==\n\n= 11.1.0 =\nOld.\n' "\n== Upgrade Notice ==\n\n= 1.1.0 =\nNew.\n\n= 11.1.0 =\nOld.\n"
expect "notice bump: 11.1.0 is not the notice of 1.1.0" readme_is "$ADDED"
# lines that are bold as a whole are the headings of a section without others
BOLD="NOTE the Upgrade Notice of readme.txt has bold lines as headings, which a '= 1.1.0 =' would turn into text; the notice is not written"
notice_bump '\n== Upgrade Notice ==\n\n **1.0.0** \nOld.\n\n== More ==\n\n= x =\n' '\n== Upgrade Notice ==\n\n **1.0.0** \nOld.\n\n== More ==\n\n= x =\n'
expect "notice bump: bold headings are left alone with a NOTE" readme_is "$BOLD"
expect "notice bump: and says nothing of a notice that was added to them" lacks_line "$ADDED"
notice_bump '\n== Upgrade Notice ==\n\n= 1.0.0 =\n**Old.**\n' '\n== Upgrade Notice ==\n\n= 1.1.0 =\nNew.\n\n= 1.0.0 =\n**Old.**\n'
expect "notice bump: a bold line next to a '=' heading is text" readme_is "$ADDED"
notice_bump '\n== FAQ ==\n\n**Q**\nA\n\n== Upgrade Notice ==\n\n**Note** that.\n\nA **word**\n' '\n== FAQ ==\n\n**Q**\nA\n\n== Upgrade Notice ==\n\n**Note** that.\n\nA **word**\n\n= 1.1.0 =\nNew.\n'
expect "notice bump: a line that is bold in part, or in another section, is no heading" readme_is "$ADDED"
printf '\357\273\277New.\n' > "$W/hdr-notice.txt"
notice_bump '\n== Upgrade Notice ==\n\n= 1.0.0 =\nOld.\n' '\n== Upgrade Notice ==\n\n= 1.1.0 =\nNew.\n\n= 1.0.0 =\nOld.\n'
expect "notice bump: a byte order mark of the text is dropped" readme_is "$ADDED"
# characters whose bytes are close to those of the line breaks below
NEAR=$'Fix \342\200\223 please update\342\200\246 \342\200\234now\342\200\235 \345\205\250 \360\237\221\205 \303\205.'
printf '%s\n' "$NEAR" > "$W/hdr-notice.txt"
notice_bump '\n== Upgrade Notice ==\n\n= 1.0.0 =\nOld.\n' "\n== Upgrade Notice ==\n\n= 1.1.0 =\n$NEAR\n\n= 1.0.0 =\nOld.\n"
expect "notice bump: dashes, quotes, Japanese and emoji are no line breaks" readme_is "$ADDED"

# refused before anything is written
refuse_scene() { # $1 = the text of the notice (printf format), $2 = what follows the changelog
	# shellcheck disable=SC2059
	printf "$1" > "$W/hdr-notice.txt"
	hdr_repo
	hdr_pot '"Project-Id-Version: Hdr 1.0.0\\n"\n' > "$HP"
	hdr_readme 1.0.0 0 "$2" > readme.txt; commit "docs: readme"
	run bump 1.1.0 --upgrade-notice "$W/hdr-notice.txt"
}
OLD_NOTICE='\n== Upgrade Notice ==\n\n= 1.0.0 =\nOld.\n'
READ_AS="a line of $W/hdr-notice.txt begins with '=' or '#', which readme.txt reads as a heading (give the text only; bump writes '= 1.1.0 =')"
refuse_scene 'New.\n' '\n== Upgrade Notice ==\n\n= 1.0.0 =\nOld.\n\n= 1.1.0 =\nWritten before.\n'
expect "notice bump: refused when the notice of the version exists" refused "readme.txt already has an Upgrade Notice for 1.1.0"
refuse_scene ' \n\r\n\n' "$OLD_NOTICE"
expect "notice bump: refused when the text is blank" refused "the upgrade notice file is empty: $W/hdr-notice.txt"
refuse_scene 'New.\n = 1.1.0 =\n' "$OLD_NOTICE"
expect "notice bump: refused when a line would be a heading (=)" refused "$READ_AS"
refuse_scene '#12 is fixed.\n' "$OLD_NOTICE"
expect "notice bump: refused when a line would be a heading (#)" refused "$READ_AS"
for odd in '\r' '\013' '\014' '\302\205' '\342\200\250' '\342\200\251'; do
	refuse_scene "New.$odd= 9.9.9 =\nLost.\n" "$OLD_NOTICE"
	expect "notice bump: refused when a heading hides behind a line break the parser sees ($odd)" refused "$W/hdr-notice.txt has a line break other than LF and CRLF"
done
run bump 1.1.0 --upgrade-notice "$W/no-such-file"
expect "notice bump: refused when the file is missing" refused "upgrade notice file not found: $W/no-such-file"
run bump 1.1.0 --upgrade-notice ''
expect "notice bump: refused when the file name is empty" refused "--upgrade-notice needs a file"

# bump, commit, check: both lines are OK, and the bump is no regen (issue #86)
printf 'New.\n' > "$W/hdr-notice.txt"
hdr_repo
hdr_pot '"Project-Id-Version: Hdr 1.0.0\\n"\n' > "$HP"; hdr_readme 1.0.0 0 "$OLD_NOTICE" > readme.txt; commit "docs: readme and POT"
git tag -f 1.0.0-base >/dev/null
printf "<?php\necho __( 'New', 'hdr' );\n" > a.php; commit "feat: new string"
run bump 1.1.0 --upgrade-notice "$W/hdr-notice.txt"; commit "chore: bump"
run check --since 1.0.0-base
expect "bump then check: the .pot header is OK" says "OK       $HP: Project-Id-Version ends in 1.1.0"
expect "bump then check: the Upgrade Notice is OK" says "OK       readme.txt Upgrade Notice has '= 1.1.0 ='"
expect "bump then check: the header that bump wrote is not a regen" says "WARN     1 added line(s) with translation calls since 1.0.0-base and no .pot change outside the header of $HP — a POT regen is probably needed"

# bytes that are not UTF-8, in the value, the readme and the notice
hdr_repo
hdr_pot "\"Project-Id-Version: Caf$B 0.9.0\\\\n\"\n" > "$HP"; hdr_pot "\"Project-Id-Version: Caf$B 1.1.0\\\\n\"\n" > "$W/want/pot"
hdr_readme 1.0.0 0 "\n== FAQ ==\n\nCaf$B?\n\n== Upgrade Notice ==\n\nCaf$B\n\n= 1.0.0 =\n" > readme.txt; commit "docs: bytes"
hdr_readme 1.1.0 1 "\n== FAQ ==\n\nCaf$B?\n\n== Upgrade Notice ==\n\nCaf$B\n\n= 1.1.0 =\nNew caf$B.\n\n= 1.0.0 =\n" > "$W/want/readme"
printf 'New caf%s.\n' "$B" > "$W/hdr-notice.txt"
run8 detect
expect "bytes: detect shows the Project-Id-Version" has "^POT${TAB}$HP${TAB}4${TAB}Caf$B 0\.9\.0\$"
run8 bump 1.1.0 --upgrade-notice "$W/hdr-notice.txt"
expect "bytes: bump sets the Project-Id-Version" pot_is "$(wrote 4 0.9.0)" "$(was "Caf$B 0.9.0")"
expect "bytes: bump writes the Upgrade Notice" readme_is "$ADDED"
hdr_repo
hdr_readme 1.0.0 0 "$OLD_NOTICE" > readme.txt; commit "docs: readme"
printf 'New caf%s.\n= 1.1.0 =\n' "$B" > "$W/hdr-notice.txt"
run8 bump 1.1.0 --upgrade-notice "$W/hdr-notice.txt"
expect "bytes: a heading after the byte in the text of the notice is refused" refused "$READ_AS"
# a file name with the byte, in the index only (APFS has no such names), before the other .pot
hdr_repo
hdr_pot '"Project-Id-Version: Hdr 1.0.0\\n"\n' > "$HP"; commit "feat: POT"
printf '100644 %s 0\tlanguages/a%s.pot\n' "$(git rev-parse "HEAD:$HP")" "$B" | git update-index --index-info
run8 detect
expect "bytes: a .pot name with the byte does not hide the ones after it" has "^POT${TAB}$HP${TAB}4${TAB}Hdr 1\.0\.0\$"
unset FAKE_PRS

echo ""
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
