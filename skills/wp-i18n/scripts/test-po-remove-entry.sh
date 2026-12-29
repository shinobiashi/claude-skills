#!/usr/bin/env bash
# Scenario tests for po-remove-entry.py on a throwaway plugin repository with a
# WP-CLI style .pot (no wrapping), a Poedit style ja .po (wrapped at 79
# columns, nplurals=1), a de .po (nplurals=2) and .mo files built from them.
# No network.
# Usage: bash test-po-remove-entry.sh [path/to/po-remove-entry.py]
# check "name" $(condition; echo $?) passes the status as one word.
# shellcheck disable=SC2046,SC2319
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/po-remove-entry.py}"
case "$SCRIPT" in /*) ;; *) SCRIPT="$PWD/$SCRIPT" ;; esac
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()    { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad()   { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; [ -z "${OUT:-}" ] || printf '%s\n' "$OUT" | sed 's/^/         | /' | head -20; }
check() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1"; fi; }
run()   { OUT="$(python3 "$SCRIPT" "$@" 2>&1)"; RC=$?; }
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the
# writer with SIGPIPE, and a match reads as none (a check for an absent line would pass).
has()   { grep -qF -- "$1" <<<"$OUT"; }
sums()  { cat lang/*.pot lang/*.po lang/*.mo 2>/dev/null | cksum; }
keep()  { mkdir -p "$W/old" && cp lang/* "$W/old/"; }
# The new file is the old one minus one contiguous run of lines.
only_deleted() {
	local d
	d="$(diff "$W/old/$1" "lang/$1")"
	[ -n "$d" ] && [ "$(printf '%s\n' "$d" | grep -cvE '^< ')" -eq 1 ] &&
		grep -qE '^[0-9]+(,[0-9]+)?d[0-9]+$' <<<"$(head -1 <<<"$d")"
}
single_blanks() { ! awk 'NR > 1 && prev ~ /^\r?$/ && $0 ~ /^\r?$/ {f = 1} {prev = $0} END {exit !f}' "$@"; }
# Keys of a compiled .mo, one per line (context EOT shown as "|").
mo_keys() {
	python3 - "$1" <<'EOF'
import gettext, sys
t = gettext.GNUTranslations(open(sys.argv[1], "rb"))
for k in sorted(str(k) for k in t._catalog):
    print(k.replace("\x04", "|"))
EOF
}
mo_has() { grep -qxF -- "$2" <<<"$(mo_keys "$1")"; }
# The .mo reads as one and lacks the key. `! mo_has` also passed for a .mo that is gone or broken.
mo_lacks() { local keys; keys="$(mo_keys "$1")" || return 1; ! grep -qxF -- "$2" <<<"$keys"; }

# ---- fixtures ------------------------------------------------------------
fixtures() {
	rm -rf "$W/repo" "$W/old"
	mkdir -p "$W/repo/inc" "$W/repo/tests" "$W/repo/vendor/lib" "$W/repo/assets/build" "$W/repo/lang"
	cd "$W/repo" || exit 2
	git init -q .
	cat > dom.php <<'EOF'
<?php
/**
 * Plugin Name: Dom
 * Description: Header string still here.
 */
EOF
	cat > inc/class-a.php <<'EOF'
<?php
echo esc_html__( 'Alpha', 'dom' );
echo _x( 'Post', 'verb', 'dom' );
echo sprintf( __( 'Kept %s', 'dom' ), 'x' );
$label = 'Loose';
echo _n( 'One file', '%d files', 2, 'dom' );
EOF
	cat > tests/test-a.php <<'EOF'
<?php
$this->assertSame( 'x', __( 'Gamma %s', 'dom' ) );
EOF
	cat > vendor/lib/x.php <<'EOF'
<?php
echo __( 'Last', 'dom' );
EOF
	printf '(()=>{var e=(0,wp.i18n.__)("Script string","dom");console.log(e)})();\n' > assets/build/index.js
	git add .
	cat > lang/dom.pot <<'EOF'
# Copyright (C) 2026 Test
msgid ""
msgstr ""
"Project-Id-Version: Test 1.0\n"
"MIME-Version: 1.0\n"
"Content-Type: text/plain; charset=UTF-8\n"
"Content-Transfer-Encoding: 8bit\n"
"X-Generator: WP-CLI 2.12.0\n"

#. Description of the plugin
#: dom.php
msgid "Header string still here."
msgstr ""

#: inc/class-a.php:2
msgid "Alpha"
msgstr ""

#: inc/class-a.php:9
#, php-format
msgid "Gamma %s"
msgstr ""

#: inc/class-a.php:10
msgid "Delta is a long sentence that is clearly longer than the seventy-nine columns gettext wraps at."
msgstr ""

#: inc/class-a.php:3
msgctxt "verb"
msgid "Post"
msgstr ""

#: inc/class-a.php:11
msgctxt "noun"
msgid "Post"
msgstr ""

#: inc/class-a.php:4
#, php-format
msgid "Kept %s"
msgstr ""

#: inc/class-a.php:5
msgid "Loose"
msgstr ""

#: inc/class-a.php:12
#, php-format
msgid "One item"
msgid_plural "%d items"
msgstr[0] ""
msgstr[1] ""

#: inc/class-a.php:6
#, php-format
msgid "One file"
msgid_plural "%d files"
msgstr[0] ""
msgstr[1] ""

#: inc/class-a.php:13
msgid "Fuzzy thing"
msgstr ""

#: inc/class-a.php:14
msgid "Untranslated"
msgstr ""

#: assets/build/index.js:1
msgid "Script string"
msgstr ""

#: inc/class-a.php:15
msgid "Last"
msgstr ""
EOF
	cat > lang/dom-ja.po <<'EOF'
# Translation of Test in Japanese
msgid ""
msgstr ""
"Project-Id-Version: Test 1.0\n"
"Language: ja_JP\n"
"MIME-Version: 1.0\n"
"Content-Type: text/plain; charset=UTF-8\n"
"Content-Transfer-Encoding: 8bit\n"
"Plural-Forms: nplurals=1; plural=0;\n"
"X-Generator: Poedit 3.9\n"

#. Description of the plugin
#: dom.php
msgid "Header string still here."
msgstr "まだあるヘッダー。"

#: inc/class-a.php:2
msgid "Alpha"
msgstr "アルファ"

#: inc/class-a.php:9
#, php-format
msgid "Gamma %s"
msgstr "ガンマ %s"

#: inc/class-a.php:10
msgid ""
"Delta is a long sentence that is clearly longer than the seventy-nine "
"columns gettext wraps at."
msgstr "デルタ"

#: inc/class-a.php:3
msgctxt "verb"
msgid "Post"
msgstr "投稿する"

#: inc/class-a.php:11
msgctxt "noun"
msgid "Post"
msgstr "投稿"

#: inc/class-a.php:4
#, php-format
msgid "Kept %s"
msgstr "残す %s"

#: inc/class-a.php:12
#, php-format
msgid "One item"
msgid_plural "%d items"
msgstr[0] "%d 個"

#: inc/class-a.php:6
#, php-format
msgid "One file"
msgid_plural "%d files"
msgstr[0] "%d ファイル"

#: inc/class-a.php:13
#, fuzzy
msgid "Fuzzy thing"
msgstr "あいまい"

#: inc/class-a.php:14
msgid "Untranslated"
msgstr ""

#: assets/build/index.js:1
msgid "Script string"
msgstr "スクリプト"

#: inc/class-a.php:15
msgid "Last"
msgstr "最後"

#~ msgid "Ancient"
#~ msgstr "古代"
EOF
	cat > lang/dom-de_DE.po <<'EOF'
msgid ""
msgstr ""
"Language: de_DE\n"
"Content-Type: text/plain; charset=UTF-8\n"
"Plural-Forms: nplurals=2; plural=(n != 1);\n"

#: inc/class-a.php:2
msgid "Alpha"
msgstr "Alfa"

#: inc/class-a.php:9
#, php-format
msgid "Gamma %s"
msgstr "Gamma %s (de)"

#: inc/class-a.php:15
msgid "Last"
msgstr "Letzte"
EOF
	msgfmt -o lang/dom-ja.mo lang/dom-ja.po
	msgfmt -o lang/dom-de_DE.mo lang/dom-de_DE.po
}

POT=(--pot lang/dom.pot)
PO=(--po lang/dom-ja.po)
DELTA='Delta is a long sentence that is clearly longer than the seventy-nine columns gettext wraps at.'

# ---- 1. basic removal -------------------------------------------------------
echo "1. remove a string whose code is gone"
fixtures
keep
run --msgid 'Gamma %s' "${POT[@]}" "${PO[@]}"
check "exit 0" $([ "$RC" -eq 0 ]; echo $?)
check "the copy in tests/ is not a use" $(! has 'still used' && ! has 'tests/'; echo $?)
check ".pot: the entry is gone" $(! grep -qF 'msgid "Gamma %s"' lang/dom.pot; echo $?)
check ".po: the entry is gone" $(! grep -qF 'msgid "Gamma %s"' lang/dom-ja.po; echo $?)
check ".pot: only the entry and one blank line were deleted" $(only_deleted dom.pot && [ "$(diff "$W/old/dom.pot" lang/dom.pot | grep -c '^< ')" -eq 5 ]; echo $?)
check ".po: only the entry and one blank line were deleted" $(only_deleted dom-ja.po && [ "$(diff "$W/old/dom-ja.po" lang/dom-ja.po | grep -c '^< ')" -eq 5 ]; echo $?)
check ".mo: the string is gone, the others stay" $(mo_lacks lang/dom-ja.mo 'Gamma %s' && mo_has lang/dom-ja.mo 'Alpha' && mo_has lang/dom-ja.mo 'noun|Post'; echo $?)
check "reports the .mo differs by exactly the removed entries" $(has 'differs from the old one by exactly the removed entries' && ! has 'not in the old .mo'; echo $?)
check "shows the removed lines" $(has '     | msgstr "ガンマ %s"'; echo $?)
check "blank lines stay single" $(single_blanks lang/dom.pot lang/dom-ja.po; echo $?)
check "msgfmt accepts both files" $(msgfmt -o /dev/null lang/dom.pot && msgfmt --check-format -o /dev/null lang/dom-ja.po; echo $?)
check "no __pycache__ is left next to the script" $([ ! -d "$(dirname "$SCRIPT")/__pycache__" ]; echo $?)

# ---- 2. several entries, the last one and the one before #~ --------------------
echo "2. a wrapped entry, the last entry of the .pot, the entry before the obsolete ones"
fixtures
keep
run --msgid "$DELTA" --msgid 'Last' "${POT[@]}" "${PO[@]}" --allow-used
check "exit 0" $([ "$RC" -eq 0 ]; echo $?)
check "vendor/ is not a use (no note)" $(! has 'vendor/'; echo $?)
check ".po: the wrapped entry is gone, whole" $(! grep -qF 'Delta is a long' lang/dom-ja.po && ! grep -qF 'columns gettext wraps at.' lang/dom-ja.po; echo $?)
check ".pot: ends with the entry before, no blank line" $([ "$(tail -1 lang/dom.pot)" = 'msgstr ""' ] && [ "$(tail -2 lang/dom.pot | head -1)" = 'msgid "Script string"' ]; echo $?)
check ".po: the obsolete entries stay, one blank line before them" $([ "$(tail -3 lang/dom-ja.po | head -1)" = '' ] && [ "$(tail -2 lang/dom-ja.po | head -1)" = '#~ msgid "Ancient"' ] && [ "$(tail -4 lang/dom-ja.po | head -1)" = 'msgstr "スクリプト"' ]; echo $?)
check "blank lines stay single" $(single_blanks lang/dom.pot lang/dom-ja.po; echo $?)
check ".mo lost both" $(mo_lacks lang/dom-ja.mo 'Last' && mo_lacks lang/dom-ja.mo "$DELTA" && mo_has lang/dom-ja.mo 'Script string'; echo $?)
fixtures
keep
run --msgid 'Last' "${POT[@]}"
check "the last entry alone: one run of deleted lines" $([ "$RC" -eq 0 ] && only_deleted dom.pot; echo $?)
fixtures
printf '(()=>{console.log(1)})();\n' > assets/build/index.js
run --msgid 'Script string' --msgid 'Last' "${POT[@]}"
check "the last two entries: ends at the entry before them, no blank line" $([ "$RC" -eq 0 ] && [ "$(tail -1 lang/dom.pot)" = 'msgstr ""' ] && [ "$(tail -2 lang/dom.pot | head -1)" = 'msgid "Untranslated"' ]; echo $?)

# ---- 3. still used in PHP ------------------------------------------------------
echo "3. a string a gettext call still uses"
fixtures
S="$(sums)"
run --msgid 'Alpha' --msgid 'Gamma %s' "${POT[@]}" "${PO[@]}"
check "exit 1" $([ "$RC" -eq 1 ]; echo $?)
check "names the call" $(has '"Alpha": inc/class-a.php:2: esc_html__()'; echo $?)
check "nothing written (Gamma neither)" $([ "$(sums)" = "$S" ]; echo $?)
run --msgid 'Alpha' "${POT[@]}" "${PO[@]}" --allow-used
check "--allow-used: exit 0, noted" $([ "$RC" -eq 0 ] && has 'removed anyway (--allow-used)' && ! grep -qF 'msgid "Alpha"' lang/dom-ja.po; echo $?)
fixtures
run --msgid 'One file' "${POT[@]}" "${PO[@]}"
check "a plural still used: exit 1" $([ "$RC" -eq 1 ] && has 'inc/class-a.php:6: _n()'; echo $?)
run --msgid 'Loose' "${POT[@]}"
check "a literal outside a gettext call: exit 0 with a note" $([ "$RC" -eq 0 ] && has 'inc/class-a.php:5 has the string, but not as the first argument'; echo $?)

# ---- 4. references that are not PHP lines --------------------------------------
echo "4. the plugin header and a built script"
fixtures
S="$(sums)"
run --msgid 'Header string still here.' "${POT[@]}" "${PO[@]}"
check "a header reference (no line) still in the file: exit 1" $([ "$RC" -eq 1 ] && has 'dom.php: the referenced file still has the text' && [ "$(sums)" = "$S" ]; echo $?)
run --msgid 'Script string' "${POT[@]}" "${PO[@]}"
check "a built script that still has the text: exit 1" $([ "$RC" -eq 1 ] && has 'assets/build/index.js: the referenced file still has the text'; echo $?)
printf '(()=>{console.log(1)})();\n' > assets/build/index.js
run --msgid 'Script string' "${POT[@]}" "${PO[@]}"
check "once the script no longer has it: exit 0" $([ "$RC" -eq 0 ] && ! grep -qF 'Script string' lang/dom-ja.po; echo $?)
check "says the script translation JSON still has it" $(has 'its {domain}-{locale}-{md5}.json still has it' && has 'wp i18n make-json'; echo $?)
fixtures
printf '(()=>{var e=(0,wp.i18n.__)("Script \\"x\\"","dom")})();\n' > assets/build/index.js
printf '\n#: assets/build/index.js:1\nmsgid "Script \\"x\\""\nmsgstr ""\n' >> lang/dom.pot
run --msgid 'Script "x"' "${POT[@]}"
check "a JSON-escaped string in a script is found" $([ "$RC" -eq 1 ] && has 'the referenced file still has the text'; echo $?)
fixtures
rm assets/build/index.js
run --msgid 'Script string' "${POT[@]}"
check "a referenced file that is not there: exit 0 with a note naming --source-root" $([ "$RC" -eq 0 ] && has 'assets/build/index.js (referenced) is not under' && has 'pass --source-root'; echo $?)

# ---- 5. context ------------------------------------------------------------------
echo "5. _x(): the same msgid in two contexts"
fixtures
S="$(sums)"
run --msgid 'Post' "${POT[@]}" "${PO[@]}"
check "without --context: exit 1, names the contexts" $([ "$RC" -eq 1 ] && has 'with the context "verb"' && has 'with the context "noun"' && [ "$(sums)" = "$S" ]; echo $?)
run --msgid 'Post' --context 'verb' "${POT[@]}" "${PO[@]}"
check "--context verb (still used): exit 1" $([ "$RC" -eq 1 ] && has 'inc/class-a.php:3: _x()'; echo $?)
echo "echo __( 'Post', 'dom' );" >> inc/class-a.php
run --msgid 'Post' --context 'noun' "${POT[@]}" "${PO[@]}"
check "--context noun: exit 0" $([ "$RC" -eq 0 ]; echo $?)
check "the verb call is noted as another context" $(has 'calls _x() without the context "noun"'; echo $?)
check "a __() call with the same text is noted as another entry" $(has 'inc/class-a.php:7 calls __() without a context'; echo $?)
check ".po: only the noun entry is gone" $(! grep -qx 'msgctxt "noun"' lang/dom-ja.po && grep -qx 'msgctxt "verb"' lang/dom-ja.po; echo $?)
check ".mo: noun gone, verb kept" $(mo_lacks lang/dom-ja.mo 'noun|Post' && mo_has lang/dom-ja.mo 'verb|Post'; echo $?)
fixtures
printf '\n#: inc/class-a.php:20\nmsgid "Post"\nmsgstr ""\n' >> lang/dom.pot
printf '\n#: inc/class-a.php:20\nmsgid "Post"\nmsgstr "投稿（文脈なし）"\n' > "$W/post.po"
sed '/^#~ msgid "Ancient"/,$d' lang/dom-ja.po > "$W/ja.po" && cat "$W/post.po" >> "$W/ja.po" && cp "$W/ja.po" lang/dom-ja.po
msgfmt -o lang/dom-ja.mo lang/dom-ja.po
run --msgid 'Post' "${POT[@]}" "${PO[@]}"
check "no context, while _x() uses the same text: exit 0, noted as another entry" $([ "$RC" -eq 0 ] && has 'calls _x() with a context: another entry, not this one'; echo $?)
check "the context entries stay" $(grep -qx 'msgctxt "verb"' lang/dom-ja.po && grep -qx 'msgctxt "noun"' lang/dom-ja.po && mo_lacks lang/dom-ja.mo 'Post' && mo_has lang/dom-ja.mo 'verb|Post'; echo $?)

# ---- 6. plural, fuzzy, untranslated -------------------------------------------
echo "6. a plural, a fuzzy and an untranslated entry"
fixtures
run --msgid 'One item' "${POT[@]}" "${PO[@]}"
# A plural key lists as ('One item', 0), so not mo_lacks (whole lines); the .mo must still read.
check "plural: exit 0, gone from the .mo" $([ "$RC" -eq 0 ] && ! grep -qF 'msgid "One item"' lang/dom.pot && keys="$(mo_keys lang/dom-ja.mo)" && ! grep -qF 'One item' <<<"$keys"; echo $?)
check "plural: the msgid_plural line went too" $(! grep -qF '"%d items"' lang/dom.pot lang/dom-ja.po; echo $?)
fixtures
M="$(mo_keys lang/dom-ja.mo)"
run --msgid 'Fuzzy thing' --msgid 'Untranslated' "${POT[@]}" "${PO[@]}"
check "exit 0, says 2 were not in the old .mo" $([ "$RC" -eq 0 ] && has '2 of them were not in the old .mo: untranslated or fuzzy'; echo $?)
check "the .mo keys did not change" $([ "$(mo_keys lang/dom-ja.mo)" = "$M" ]; echo $?)

# ---- 7. a .mo not built from this .po -------------------------------------------
echo "7. the old .mo was not built from this .po"
fixtures
sed 's/msgstr "アルファ"/msgstr "古いアルファ"/' lang/dom-ja.po > "$W/stale.po" && msgfmt -o lang/dom-ja.mo "$W/stale.po"
S="$(sums)"
run --msgid 'Gamma %s' "${POT[@]}" "${PO[@]}"
check "exit 1" $([ "$RC" -eq 1 ]; echo $?)
check "names the other changed entry" $(has 'changed: Alpha'; echo $?)
check "nothing written (.pot and .po too)" $([ "$(sums)" = "$S" ]; echo $?)
run --msgid 'Gamma %s' "${POT[@]}" "${PO[@]}" --accept-mo-drift
check "--accept-mo-drift: exit 0 and lists the drift" $([ "$RC" -eq 0 ] && has 'also changes 1 other entries' && mo_lacks lang/dom-ja.mo 'Gamma %s'; echo $?)

# ---- 8. not found ------------------------------------------------------------------
echo "8. a msgid no file has"
fixtures
S="$(sums)"
run --msgid 'Gama %s' "${POT[@]}" "${PO[@]}"
check "a typo: exit 1, nothing written" $([ "$RC" -eq 1 ] && has 'no file given has an entry "Gama %s"' && [ "$(sums)" = "$S" ]; echo $?)
run --msgid 'Gamma %s' --msgid 'Gama %s' "${POT[@]}" "${PO[@]}"
check "one good, one typo: exit 1, nothing written" $([ "$RC" -eq 1 ] && [ "$(sums)" = "$S" ]; echo $?)
run --msgid 'Ancient' "${PO[@]}"
check "only obsolete: exit 1, says so" $([ "$RC" -eq 1 ] && has '(only as an obsolete #~ entry)'; echo $?)

# ---- 9. several locales --------------------------------------------------------------
echo "9. a second locale, and several .po files at once"
fixtures
run --msgid 'Gamma %s' "${POT[@]}" "${PO[@]}"
S_POT="$(cksum < lang/dom.pot)"
run --msgid 'Gamma %s' "${POT[@]}" --po lang/dom-de_DE.po
check "the .pot no longer has it: left alone, exit 0" $([ "$RC" -eq 0 ] && has 'has no entry "Gamma %s"; left alone' && [ "$(cksum < lang/dom.pot)" = "$S_POT" ]; echo $?)
check "the de .po and .mo lost it" $(! grep -qF 'Gamma' lang/dom-de_DE.po && mo_lacks lang/dom-de_DE.mo 'Gamma %s' && mo_has lang/dom-de_DE.mo 'Alpha'; echo $?)
fixtures
run --msgid 'Last' "${POT[@]}" "${PO[@]}" --po lang/dom-de_DE.po --allow-used
check "two --po: both .mo rebuilt" $([ "$RC" -eq 0 ] && [ "$(grep -c '^mo:  rebuilt' <<< "$OUT")" -eq 2 ] && mo_lacks lang/dom-ja.mo 'Last' && mo_lacks lang/dom-de_DE.mo 'Last'; echo $?)
check "the de .po ends with the entry before" $([ "$(tail -1 lang/dom-de_DE.po)" = 'msgstr "Gamma %s (de)"' ]; echo $?)

# ---- 10. a block holding two entries ---------------------------------------------
echo "10. two entries with no blank line between them"
fixtures
python3 - <<'EOF'
p = "lang/dom-ja.po"
s = open(p, encoding="utf-8").read()
s = s.replace('msgstr "アルファ"\n\n#: inc/class-a.php:9', 'msgstr "アルファ"\n#: inc/class-a.php:9')
open(p, "w", encoding="utf-8").write(s)
EOF
S="$(sums)"
run --msgid 'Gamma %s' "${PO[@]}"
check "exit 1, nothing written" $([ "$RC" -eq 1 ] && has 'holds more than one entry with no blank line between them' && [ "$(sums)" = "$S" ]; echo $?)

# ---- 11. CRLF, no final newline ---------------------------------------------------
echo "11. CRLF line ends and a file without a final newline"
fixtures
python3 - <<'EOF'
p = "lang/dom-ja.po"
s = open(p, encoding="utf-8", newline="").read()
open(p, "w", encoding="utf-8", newline="").write(s.replace("\n", "\r\n"))
EOF
msgfmt -o lang/dom-ja.mo lang/dom-ja.po
keep
run --msgid 'Gamma %s' "${PO[@]}"
check "CRLF: exit 0, one run of deleted lines" $([ "$RC" -eq 0 ] && only_deleted dom-ja.po; echo $?)
check "CRLF: no bare LF" $([ "$(tr -d '\r' < lang/dom-ja.po | wc -c)" -eq $(( $(wc -c < lang/dom-ja.po) - $(grep -c '' lang/dom-ja.po) )) ]; echo $?)
fixtures
printf '%s' "$(cat lang/dom.pot)" > "$W/nonl.pot" && cp "$W/nonl.pot" lang/dom.pot
run --msgid 'Last' "${POT[@]}" --allow-used
check "no final newline, last entry removed: ends at the entry before, still no newline" $([ "$RC" -eq 0 ] && [ "$(tail -c 9 lang/dom.pot)" = 'msgstr ""' ] && [ "$(tail -c 1 lang/dom.pot | od -An -c | tr -d ' ')" = '"' ]; echo $?)
cp "$W/nonl.pot" lang/dom.pot
run --msgid 'Gamma %s' "${POT[@]}"
check "no final newline, a middle entry removed: still no newline" $([ "$RC" -eq 0 ] && [ "$(tail -c 1 lang/dom.pot | od -An -c | tr -d ' ')" = '"' ]; echo $?)

# ---- 12. .mo options, .l10n.php, --dry-run ----------------------------------------
echo "12. --no-mo, --mo, no .mo, .l10n.php, --dry-run"
fixtures
S="$(sums)"
run --msgid 'Gamma %s' "${POT[@]}" "${PO[@]}" --dry-run
check "--dry-run: exit 0, says so, nothing written" $([ "$RC" -eq 0 ] && has 'dry run: nothing written' && [ "$(sums)" = "$S" ]; echo $?)
S_MO="$(cksum < lang/dom-ja.mo)"
run --msgid 'Gamma %s' "${PO[@]}" --no-mo
check "--no-mo leaves the .mo alone" $([ "$RC" -eq 0 ] && [ "$(cksum < lang/dom-ja.mo)" = "$S_MO" ] && ! has 'mo:'; echo $?)
fixtures
mkdir -p lang/compiled && cp lang/dom-ja.mo lang/compiled/dom-ja.mo
S_MO="$(cksum < lang/dom-ja.mo)"
run --msgid 'Gamma %s' "${PO[@]}" --mo lang/compiled/dom-ja.mo
check "--mo rebuilds the named file only" $([ "$RC" -eq 0 ] && mo_lacks lang/compiled/dom-ja.mo 'Gamma %s' && [ "$(cksum < lang/dom-ja.mo)" = "$S_MO" ]; echo $?)
fixtures
rm lang/dom-ja.mo
run --msgid 'Gamma %s' "${PO[@]}"
check "no .mo: exit 0, none created" $([ "$RC" -eq 0 ] && has 'does not exist; nothing rebuilt' && [ ! -e lang/dom-ja.mo ]; echo $?)
fixtures
printf '<?php\nreturn array();\n' > lang/dom-ja.l10n.php
run --msgid 'Gamma %s' "${PO[@]}"
check "says WordPress loads the .l10n.php instead" $([ "$RC" -eq 0 ] && has 'loads lang/dom-ja.l10n.php instead of the .mo' && has 'wp i18n make-php lang'; echo $?)

# ---- 13. a string with line breaks ---------------------------------------------
echo "13. line breaks"
fixtures
cat > inc/class-c.php <<'EOF'
<?php
echo sprintf( __( "Order #%1\$s\n\nLast\tline.", 'dom' ), 1 );
echo __( 'Real
break', 'dom' );
echo __(
	"Below\nthe call", 'dom' );
echo __( 'Real
other', 'dom' );
echo __( "Ends here\n", 'dom' );
$label = "Loose\n\nend";
echo __(
	'Under
the call', 'dom' );
echo __( 'Same
middle one
end', 'dom' );
echo __( 'Same
middle two
end', 'dom' );
echo __( 'Short', 'dom' ) . 'Short
and long';
echo __( "Carriage\r\nreturn", 'dom' );
echo __( 'Write _x( before
the break', 'dom' );
EOF
ORDER=$'Order #%1$s\n\nLast\tline.'
for f in lang/dom.pot lang/dom-ja.po; do
	T=''; [ "$f" = lang/dom.pot ] || T='訳'
	{
		# shellcheck disable=SC2016  # %1$s is the placeholder, not a variable
		printf '\n#: inc/class-c.php:2\n#, php-format\nmsgid ""\n"Order #%%1$s\\n"\n"\\n"\n"Last\\tline."\nmsgstr "%s%s"\n' "$T" "${T:+ %1\$s}"
		printf '\n#: inc/class-c.php:3\nmsgid ""\n"Real\\n"\n"break"\nmsgstr "%s"\n' "$T"
		printf '\n#: inc/class-c.php:23\nmsgid ""\n"Write _x( before\\n"\n"the break"\nmsgstr "%s"\n' "$T"
		printf '\n#: inc/class-c.php:40\nmsgid ""\n"Gone\\n"\n"\\n"\n"now"\nmsgstr "%s"\n' "$T"
	} >> "$f"
done
msgfmt -o lang/dom-ja.mo lang/dom-ja.po
keep
S="$(sums)"
run --msgid "$ORDER" "${POT[@]}" "${PO[@]}"
check "a break written as \\n, still used: refused, names the call" $([ "$RC" -eq 1 ] && has 'inc/class-c.php:2: __()' && [ "$(sums)" = "$S" ]; echo $?)
run --msgid $'Real\nbreak' "${POT[@]}" "${PO[@]}"
check "a break in the source, still used: refused, names the call" $([ "$RC" -eq 1 ] && has 'inc/class-c.php:3: __()' && ! has 'class-c.php:7' && [ "$(sums)" = "$S" ]; echo $?)
run --msgid $'Write _x( before\nthe break' "${POT[@]}" "${PO[@]}"
check "a call's name inside the string is not taken for the call" $([ "$RC" -eq 1 ] && has 'inc/class-c.php:23: __()' && [ "$(sums)" = "$S" ]; echo $?)
run --msgid $'Gone\n\nnow' "${POT[@]}" "${PO[@]}"
check "a break, not in the source: removed, no line is named" $([ "$RC" -eq 0 ] && ! has 'the string, but not as' && only_deleted dom.pot && only_deleted dom-ja.po; echo $?)

# ---- 14. calls that are easy to miss ---------------------------------------------
# Missing one removes a translation in use.
echo "14. calls that are easy to miss"
fixtures
cat > inc/class-d.php <<'EOF'
<?php
echo _x( 'Hi', 'greeting', 'dom' ) . __( "Hi\nthere", 'dom' );
echo __( 'Hi', 'dom' ) . _x( "Hi\nyou", 'greeting', 'dom' );
echo _x( 'Both', 'noun', 'dom' ) . __( 'Both', 'dom' );
echo _x( 'Dear customer,

thank you for your order.

Regards', 'mail body', 'dom' );
echo _nx( 'One line', '%d lines', max( 1, count( $rows ) /* :) */ ), 'table', 'dom' );
echo __( "Total: $5\nThanks", 'dom' );
echo __( 'Use App\Models here', 'dom' );
echo __( "\x41 \u{3042} \xE3\x81\x84", 'dom' );
echo '__(' . __( 'After a name in a string', 'dom' );
echo __( 'Joined ' . /* it's */ "with\n"
	. 'dots', 'dom' );
echo _x( /* translators: it's a note */ 'After a comment', 'two ' . 'parts', 'dom' );
echo __( "\u{D800}", 'dom' );
echo '__(//' . __( 'After a slash in a string', 'dom' );
'x';
echo __( "Hello $name", 'dom' );
echo _x( 'One', 'first', 'dom' ) . _x( 'Two', 'second', 'dom' );
EOF
printf "<?php\r\necho __( 'Real\r\nline', 'dom' );\r\n" > inc/class-e.php
printf "<?php\necho __( 'In a\nnamed file', 'dom' );\n" > 'inc/メール.php'
cp lang/dom.pot "$W/base.pot"
# used NAME MSGID CONTEXT CALL: the entry is in the .pot and the string in the call.
used() {
	cp "$W/base.pot" lang/dom.pot
	python3 "$(dirname "$SCRIPT")/po-add-entry.py" --msgid "$2" ${3:+--context "$3"} --ref inc/class-d.php:1 --pot lang/dom.pot > /dev/null 2>&1
	run --msgid "$2" ${3:+--context "$3"} --pot lang/dom.pot
	check "$1" $([ "$RC" -eq 1 ] && has 'refused: still used' && has "$4"; echo $?)
}
# unused NAME MSGID CONTEXT NOTE: no call passes the string (with that context).
unused() {
	cp "$W/base.pot" lang/dom.pot
	python3 "$(dirname "$SCRIPT")/po-add-entry.py" --msgid "$2" ${3:+--context "$3"} --ref inc/class-d.php:1 --pot lang/dom.pot > /dev/null 2>&1
	run --msgid "$2" ${3:+--context "$3"} --pot lang/dom.pot
	check "$1" $([ "$RC" -eq 0 ] && has "$4" && cmp -s "$W/base.pot" lang/dom.pot; echo $?)
}
used "after _x() with the first line of the string" $'Hi\nthere' '' 'inc/class-d.php:2: __()'
used "_x() after __() with the first line of the string" $'Hi\nyou' greeting 'inc/class-d.php:3: _x()'
used "_x() and __() with the same string on one line" 'Both' '' 'inc/class-d.php:4: __()'
used "the context after a string of five lines" $'Dear customer,\n\nthank you for your order.\n\nRegards' 'mail body' 'inc/class-d.php:5: _x()'
used "the context after parentheses and a comment" 'One line' table 'inc/class-d.php:10: _nx()'
used "a dollar sign that is not a variable" $'Total: $5\nThanks' '' 'inc/class-d.php:11: __()'
used "one backslash in single quotes" 'Use App\Models here' '' 'inc/class-d.php:12: __()'
used "characters written as numbers" 'A あ い' '' 'inc/class-d.php:13: __()'
used "a function's name at the end of a string before the call" 'After a name in a string' '' 'inc/class-d.php:14: __()'
used "strings joined with dots, over two lines" $'Joined with\ndots' '' 'inc/class-d.php:15: __()'
used "a comment before the string, a context joined with dots" 'After a comment' 'two parts' 'inc/class-d.php:17: _x()'
used "a call and a comment that begin inside a string" 'After a slash in a string' '' 'inc/class-d.php:19: __()'
# shellcheck disable=SC2016  # the name of a variable, as the source has it
unused "a string with a variable is not that text" 'Hello $name' '' 'Hello'
unused "the context of the next call is not this call's" 'One' second 'without the context "second"'
used "a break in a CRLF file" $'Real\r\nline' '' 'inc/class-e.php:2: __()'
used "a file name that is not ASCII" $'In a\nnamed file' '' 'inc/メール.php:2: __()'

# ---- 15. what is not a use ----------------------------------------------------------
# Each text that is not a use stands next to calls that are: hiding one of those removes a translation in use.
echo "15. contexts by position, calls in comments and strings"
cat > inc/class-g.php <<'EOF'
<?php
echo _nx( 'Row', 'Rows', max( 1, 2 ), 'table', 'dom' );
$x = _nx_noop( 'Cell', 'Cells', 'grid', 'dom' );
echo _x( 'Named', domain: 'dom', context: 'by name' );
echo _nx( 'Counted', 'Counts', <<<X
1, it's
X, 'after a heredoc', 'dom' );
echo _nx( 'Listed', 'Lists', [ 1, 2 ][ $n ], 'after a list', 'dom' );
EOF
cat > inc/class-h.php <<'EOF'
<p>It's __( 'In HTML', 'dom' ) here</p>
<?= __( 'After HTML', 'dom' ) ?>
<?php
echo "documentation: __( 'Quoted', 'dom' )";
// old: __( 'Commented', 'dom' )
/** @example __( 'Documented', 'dom' ) */
$a = <<<'X'
it's __( 'In a nowdoc', 'dom' )
X;
echo __( 'After a nowdoc', 'dom' );
// it's closed ?><b>it's</b><?php echo __( 'After a close tag', 'dom' );
#[A( 'x' )] function f() { return __( 'After an attribute', 'dom' ); }
echo "{$a["it's"]}" . __( 'After an array key', 'dom' );
echo "{$a[ __( 'In braces', 'dom' ) ]}";
/* __( 'Both ways', 'dom' ) */ echo __( 'Both ways', 'dom' );
echo <<<X
it's {$a[ __( 'In heredoc braces', 'dom' ) ]}
X . __( 'After a heredoc', 'dom' );
EOF
printf "<?php\n\$x = 'it's wrong';\necho __( \"Half written\", 'dom' );\n" > inc/class-i.php
cat > inc/class-m.php <<'EOF'
<?php
echo __ /* a note */ ( 'Comment first', 'dom' );
echo __ // it's a note (
	( 'Line comment first', 'dom' );
echo ESC_HTML_X( 'Upper case', 'loud', 'dom' );
echo __( text: 'By name', domain: 'dom' );
echo _x( domain: 'dom', context: 'by name', text: 'Any order' );
echo _nx( number: max( 1, 2 ), single: 'Single', plural: 'Plural', domain: 'dom', context: 'named' );
$x = _nx_noop( /* a */ singular /* b */ : 'Singular', plural: 'Plurals', context: 'named', domain: 'dom' );
echo __( domain: 'Only a domain', text: $x );
echo _x( text: 'Left', context: 'one', domain: 'dom' ) . _x( text: 'Right', context: 'two', domain: 'dom' );
EOF
cat > inc/class-j.php <<'EOF'
<?php
// old: __( 'Joined ' . 'and gone', 'dom' )
$a = <<<'X'
{$b[ __( 'In nowdoc braces', 'dom' ) ]}
X;
?>
<p>__( 'In the last HTML', 'dom' )</p>
EOF
printf "<?php\r\necho _nx( 'Lined', 'Lines', <<<X\r\n1, it's\r\nX, 'after a CRLF heredoc', 'dom' );\r\n" > inc/class-k.php
printf "<?php\r// it's\recho __( 'CR only', 'dom' );\recho __( // it's\r 'CR gap', 'dom' );\recho _x( 'CR context', // it's, (\r 'verb', 'dom' );\recho _nx( 'CR count', 'CR counts', <<<X\r1, it's\rX, 'table', 'dom' );\r" > inc/class-l.php
unused "_x(): the text domain is not the context" 'One' dom 'without the context "dom"'
unused "_nx(): nor is the plural" 'Row' Rows 'without the context "Rows"'
unused "_nx(): nor is the text domain" 'Row' dom 'without the context "dom"'
unused "_nx_noop(): nor is the plural" 'Cell' Cells 'without the context "Cells"'
unused "_nx_noop(): nor is the text domain" 'Cell' dom 'without the context "dom"'
used "_nx(): the context is the fourth argument" 'Row' table 'inc/class-g.php:2: _nx()'
used "_nx_noop(): the context is the third argument" 'Cell' grid 'inc/class-g.php:3: _nx_noop()'
used "a context passed by name, after the text domain" 'Named' 'by name' 'inc/class-g.php:4: _x()'
used "the context after a heredoc with a comma and a quote" 'Counted' 'after a heredoc' 'inc/class-g.php:5: _nx()'
used "the context after a list with a comma" 'Listed' 'after a list' 'inc/class-g.php:8: _nx()'
unused "a text domain passed by name is not the context" 'Named' dom 'without the context "dom"'
used "a comment between the name and the parenthesis" 'Comment first' '' 'inc/class-m.php:2: __()'
used "a line comment between the name and the parenthesis" 'Line comment first' '' 'inc/class-m.php:3: __()'
used "a function's name in upper case" 'Upper case' loud 'inc/class-m.php:5: esc_html_x()'
used "the string passed by name" 'By name' '' 'inc/class-m.php:6: __()'
used "arguments passed by name in another order" 'Any order' 'by name' 'inc/class-m.php:7: _x()'
unused "and the text domain before them is not the context" 'Any order' dom 'without the context "dom"'
used "_nx() with every argument by name" 'Single' named 'inc/class-m.php:8: _nx()'
used "_nx_noop() with every argument by name" 'Singular' named 'inc/class-m.php:9: _nx_noop()'
unused "a context named in the next call is not this call's" 'Left' two 'without the context "two"'
unused "a named argument that is not the string" 'Only a domain' '' 'inc/class-m.php:10 has the string'
unused "a call in inline HTML" 'In HTML' '' 'inc/class-h.php:1 has the string'
unused "a call in a string" 'Quoted' '' 'inc/class-h.php:4 has the string'
unused "a call in a line comment" 'Commented' '' 'inc/class-h.php:5 has the string'
unused "a call in a docblock" 'Documented' '' 'inc/class-h.php:6 has the string'
unused "a call in a nowdoc" 'In a nowdoc' '' 'inc/class-h.php:8 has the string'
unused "a call in a comment, with the string in two parts" 'Joined and gone' '' 'inc/class-j.php:2 has the string'
unused "a call in braces in a nowdoc, which are text" 'In nowdoc braces' '' 'inc/class-j.php:4 has the string'
unused "a call in the HTML after the last close tag" 'In the last HTML' '' 'inc/class-j.php:7 has the string'
used "the context after a heredoc in a CRLF file" 'Lined' 'after a CRLF heredoc' 'inc/class-k.php:2: _nx()'
used "after a comment in a file with CR line ends" 'CR only' '' 'inc/class-l.php:3: __()'
used "a comment before the string, CR line ends" 'CR gap' '' 'inc/class-l.php:4: __()'
used "a comment before the context, CR line ends" 'CR context' verb 'inc/class-l.php:6: _x()'
used "a heredoc before the context, CR line ends" 'CR count' table 'inc/class-l.php:8: _nx()'
used "after inline HTML with an apostrophe" 'After HTML' '' 'inc/class-h.php:2: __()'
used "after a nowdoc with an apostrophe" 'After a nowdoc' '' 'inc/class-h.php:10: __()'
used "after a close tag that ends a comment" 'After a close tag' '' 'inc/class-h.php:11: __()'
used "after an attribute on the same line" 'After an attribute' '' 'inc/class-h.php:12: __()'
used "after an apostrophe in braces in a string" 'After an array key' '' 'inc/class-h.php:13: __()'
used "in braces in a string" 'In braces' '' 'inc/class-h.php:14: __()'
used "in a comment and in code on one line" 'Both ways' '' 'inc/class-h.php:15: __()'
used "in braces in a heredoc" 'In heredoc braces' '' 'inc/class-h.php:17: __()'
used "after a heredoc with an apostrophe" 'After a heredoc' '' 'inc/class-h.php:18: __()'
used "in a file with a string that does not end" 'Half written' '' 'inc/class-i.php:3: __()'

# ---- 16. argument errors ----------------------------------------------------------
echo "16. argument errors"
fixtures
run --msgid 'Gamma %s'
check "neither --pot nor --po: exit 2" $([ "$RC" -eq 2 ]; echo $?)
run --msgid '' "${PO[@]}"
check "empty --msgid: exit 2" $([ "$RC" -eq 2 ]; echo $?)
run --msgid 'Gamma %s' "${PO[@]}" --po lang/dom-de_DE.po --mo lang/dom-ja.mo
check "--mo with two --po: exit 2" $([ "$RC" -eq 2 ]; echo $?)
run --msgid 'Gamma %s' "${PO[@]}" --mo lang/missing.mo
check "--mo that does not exist: exit 2" $([ "$RC" -eq 2 ]; echo $?)
cp lang/dom.pot "$W/dom.pot"
(cd "$W" && OUT="$(python3 "$SCRIPT" --msgid 'Gamma %s' --pot dom.pot 2>&1)"; echo "$?" > "$W/rc")
check "outside a git repository without --source-root: exit 2" $([ "$(cat "$W/rc")" -eq 2 ]; echo $?)
mkdir -p "$W/plain"
run --msgid 'Gamma %s' "${POT[@]}" --source-root "$W/plain"
check "--source-root outside a git repository: exit 2, says how to go on" $([ "$RC" -eq 2 ] && has 'is not in a git repository' && has 'pass --allow-used' && ! has 'pass --ref'; echo $?)
run --msgid 'Gamma %s' "${POT[@]}" --source-root "$W/plain" --allow-used
check "--source-root outside a git repository with --allow-used: exit 0" $([ "$RC" -eq 0 ]; echo $?)

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
