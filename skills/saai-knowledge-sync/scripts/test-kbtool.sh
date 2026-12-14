#!/usr/bin/env bash
# Scenario tests for kbtool.py on throwaway source folders (no network, no browser).
# Usage: bash test-kbtool.sh [path/to/kbtool.py]
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/kbtool.py}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
run() {
	OUT="$(python3 -I "$SCRIPT" "$@" 2>&1)"
	RC=$?
}
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the
# writer with SIGPIPE, and a match reads as none (a check for an absent line would pass).
has() { if grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
# file_has NAME FILE TEXT / file_hasnt: a fixed string in a file.
file_has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (not in $(basename "$2"): $3)"; fi }
file_hasnt() { if grep -qF -- "$3" "$2"; then bad "$1 (unexpected in $(basename "$2"): $3)"; else ok "$1"; fi }
# json_is NAME FILE EXPRESSION EXPECTED: a Python expression over the JSON (d) equals EXPECTED.
json_is() {
	local got
	got="$(python3 -I -c "import json,sys; d=json.load(open(sys.argv[1], encoding='utf-8')); print(json.dumps(eval(sys.argv[2], {'d': d}), ensure_ascii=False))" "$2" "$3" 2>&1)"
	if [ "$got" = "$4" ]; then ok "$1"; else bad "$1 (got $got, expected $4)"; fi
}

# source DIR KIND NAME SLUG ORDER CATEGORY BODY...: one source file.
source_file() {
	local dir="$1" kind="$2" name="$3" slug="$4" order="$5" category="$6"
	shift 6
	mkdir -p "$dir/$kind"
	{
		printf -- '---\ntype: %s\nslug: %s\ntitle: Title of %s\ncategory: %s\norder: %s\nproducts: [188]\nsource: test\n---\n\n' \
			"$kind" "$slug" "$slug" "$category" "$order"
		printf '%s\n' "$@"
	} >"$dir/$kind/$name.md"
}
manifest() {
	cat >"$1/manifest.json" <<'EOF'
{
  "categories": {
    "cat-a": {"id": 11, "name": "A", "parent": null, "saai_order": 10},
    "cat-b": {"id": 12, "name": "B", "parent": "cat-a", "saai_order": 20}
  },
  "faq_date_base": "2026-12-01T12:00:00",
  "items": {}
}
EOF
}

echo "kbtool.py"

# Conversion --------------------------------------------------------------------------------

D="$W/convert"
# The backticks below are Markdown code spans in the source text, not command substitutions.
# shellcheck disable=SC2016
source_file "$D" kb 01-a kb-a 10 cat-a \
	'First paragraph with `code <b>` and **bold** and [a link](https://example.com/?a=1&b=2).' \
	'' '## Heading two' '' '### Heading three' '' \
	'- one' '- two & three' '' \
	'1. first' '2. second' '' \
	'| H1 | H2 |' '|---|---|' '| a | b < c |' '' \
	'```' 'define( "X", true ); // <tag>' '```' '' \
	'Put `[my_code]` or [plain] on a page.' '' \
	'```' '[my_code id="1"]' '```' '' \
	'See [the list](https://example.com/?q=[my_link]) first.'
source_file "$D" faq q1 faq-q1 10 cat-b 'An answer.'
manifest "$D"

run build "$D" "$W/items.json"
status "build exits 0" 0
has "build counts the items" "2 items, 0 problems"
json_is "kb item is saai_kb" "$W/items.json" "d[1]['post_type'] if d[0]['post_type'] == 'saai_faq' else d[0]['post_type']" '"saai_kb"'
python3 -I -c "import json,sys; d=json.load(open(sys.argv[1], encoding='utf-8')); print([i for i in d if i['slug']=='kb-a'][0]['content'])" "$W/items.json" >"$W/kb.html"
file_has "paragraph block" "$W/kb.html" '<!-- wp:paragraph -->'
file_has "inline code is escaped" "$W/kb.html" '<code>code &lt;b&gt;</code>'
file_has "bold" "$W/kb.html" '<strong>bold</strong>'
file_has "link href keeps & as &amp;" "$W/kb.html" '<a href="https://example.com/?a=1&amp;b=2">a link</a>'
file_has "h2 heading" "$W/kb.html" '<h2 class="wp-block-heading">Heading two</h2>'
file_has "h3 heading carries its level" "$W/kb.html" '<!-- wp:heading {"level":3} -->'
file_has "unordered list" "$W/kb.html" '<ul class="wp-block-list"><!-- wp:list-item -->'
file_has "list text is escaped" "$W/kb.html" '<li>two &amp; three</li>'
file_has "ordered list" "$W/kb.html" '<!-- wp:list {"ordered":true} -->'
file_has "table head" "$W/kb.html" '<thead><tr><th>H1</th><th>H2</th></tr></thead>'
file_has "table cell is escaped" "$W/kb.html" '<td>b &lt; c</td>'
file_has "code block is escaped" "$W/kb.html" '<pre class="wp-block-code"><code>define( "X", true ); // &lt;tag&gt;</code></pre>'
file_hasnt "no raw tag from the source" "$W/kb.html" '<tag>'
file_has "a shortcode in inline code is not run by the site" "$W/kb.html" '<code>&#91;my_code]</code>'
file_has "a shortcode in the text is not run by the site" "$W/kb.html" ' or &#91;plain] on a page.'
file_has "a shortcode in a code block is not run by the site" "$W/kb.html" '<code>&#91;my_code id="1"]</code></pre>'
file_hasnt "no raw opening bracket of a shortcode" "$W/kb.html" '[my_code'
file_has "a shortcode in a link URL is not run by the site" "$W/kb.html" '<a href="https://example.com/?q=&#91;my_link]">the list</a>'
file_hasnt "no raw opening bracket in a link URL" "$W/kb.html" '[my_link'

# Problems ----------------------------------------------------------------------------------

P="$W/problems"
source_file "$P" kb no-heading kb-plain 10 cat-a 'Only a paragraph.'
source_file "$P" kb bad-slug 'Bad_Slug' 10 cat-a '## H' '' 'text'
source_file "$P" kb h1 kb-h1 10 cat-a '# Top heading' '' '## H'
source_file "$P" kb fence kb-fence 10 cat-a '## H' '' '```' 'never closed'
source_file "$P" kb link kb-link 10 cat-a '## H' '' '[x](javascript:alert(1))'
source_file "$P" kb dup1 kb-dup 10 cat-a '## H' '' 'a'
source_file "$P" kb dup2 kb-dup 20 cat-a '## H' '' 'b'
source_file "$P" faq same-slug kb-dup 10 cat-a 'A faq may share a slug with a kb article.'
printf -- '---\ntype: faq\nslug: no-order\ntitle: T\ncategory: cat-a\n---\n\nbody\n' >"$P/faq/no-order.md"
printf -- '---\ntype: kb\nslug: wrong-folder\ntitle: T\ncategory: cat-a\norder: 1\n---\n\nbody\n' >"$P/faq/wrong-folder.md"
printf -- '---\ntype: faq\nslug: nbsp\ntitle: T\ncategory: cat-a\norder: 1\n---\n\nbody\302\240here\n' >"$P/faq/nbsp.md"
source_file "$P" kb nested kb-nested 10 cat-a '## H' '' '- Enable only these options:' '  - Payments' '  - Shipping'
manifest "$P"

run check "$P"
status "check with problems exits 1" 1
has "kb without headings" "kb/no-heading.md: a kb article needs ## headings"
has "bad slug" "kb/bad-slug.md: slug must be lowercase ASCII"
has "h1 is refused" "kb/h1.md: only ## and ### headings are supported"
has "open fence" "kb/fence.md: a code fence is not closed"
has "javascript link is refused" "kb/link.md: a link must be http(s) or start with one /"
has "duplicate slug in one type" "kb/dup2.md: slug also used by kb/dup1.md"
has "missing order" "faq/no-order.md: front matter lacks order"
has "type and folder differ" "faq/wrong-folder.md: type kb in the faq folder"
has "no-break space" "faq/nbsp.md: contains a no-break space"
has "a nested list is refused" "kb/nested.md: nested lists are not supported:   - Payments"
if grep -qF 'faq/same-slug.md' <<<"$OUT"; then bad "a faq may share a slug with a kb article"; else ok "a faq may share a slug with a kb article"; fi

run build "$P" "$W/never.json"
status "build with problems exits 1" 1
if [ -e "$W/never.json" ]; then bad "build writes nothing when there are problems"; else ok "build writes nothing when there are problems"; fi

# Payload -----------------------------------------------------------------------------------

S="$W/sync"
source_file "$S" kb 01-a kb-a 30 cat-a '## H' '' 'kb body'
source_file "$S" faq q1 faq-q1 10 cat-b 'first answer'
source_file "$S" faq q2 faq-q2 20 '[cat-b, cat-a]' 'second answer'
manifest "$S"

run payload "$S" "$W/p1.json"
status "payload exits 0" 0
has "everything is new at first" "3 to send (3 new, 0 existing)"
json_is "new items are drafts" "$W/p1.json" "sorted(set(i['body']['status'] for i in d))" '["draft"]'
json_is "kb carries menu_order" "$W/p1.json" "[i['body']['menu_order'] for i in d if i['post_type']=='saai_kb']" '[30]'
json_is "faq dates: a smaller order is later" "$W/p1.json" "[i['body']['date'] for i in d if i['post_type']=='saai_faq']" '["2026-12-01T11:50:00", "2026-12-01T11:40:00"]'
json_is "categories become term IDs in order" "$W/p1.json" "[i['body']['saai_category'] for i in d if i['file']=='faq/q2.md']" '[[12, 11]]'
json_is "products become the linked meta" "$W/p1.json" "d[0]['body']['meta']" '{"saai_linked_products": [188]}'
json_is "every item carries the hash of its source" "$W/p1.json" "[len(i['sha256']) for i in d]" '[64, 64, 64]'

printf 'kb/01-a.md|501|draft|true\nfaq/q1.md|502|draft|true\nfaq/q2.md|503|draft|true\n' >"$W/r1.txt"
run apply "$S" "$W/p1.json" "$W/r1.txt" --date 2026-12-02
status "apply exits 0" 0
has "apply reports the entries" "3 entries written to manifest.json"
json_is "manifest holds the IDs" "$S/manifest.json" "sorted(v['id'] for v in d['items'].values())" '[501, 502, 503]'
json_is "manifest holds the date" "$S/manifest.json" "d['items']['faq/q1.md']['synced']" '"2026-12-02"'

run payload "$S" "$W/p2.json"
has "nothing changed, nothing to send" "0 to send (0 new, 0 existing)"

cp "$S/faq/q1.md" "$W/q1.orig"
printf 'changed answer\n' >>"$S/faq/q1.md"
run payload "$S" "$W/p3.json"
has "only the changed file is sent" "1 to send (0 new, 1 existing)"
json_is "an update names the post" "$W/p3.json" "[(i['file'], i['id']) for i in d]" '[["faq/q1.md", 502]]'
json_is "an update sends no status" "$W/p3.json" "'status' in d[0]['body']" 'false'

run payload "$S" "$W/p4.json" --all
has "--all sends everything" "3 to send (0 new, 3 existing)"

run payload "$S" "$W/p5x.json" --publish
status "--publish with a draft changed since it was sent exits 1" 1
has "--publish names the draft changed since it was sent" "faq/q1.md: changed since its draft was sent"
if [ -e "$W/p5x.json" ]; then bad "--publish writes nothing when a draft is stale"; else ok "--publish writes nothing when a draft is stale"; fi
cp "$W/q1.orig" "$S/faq/q1.md"
run payload "$S" "$W/p5.json" --publish
has "--publish names the drafts" "3 to send (0 new, 3 existing)"
json_is "--publish sends only the status" "$W/p5.json" "[i['body'] for i in d][0]" '{"status": "publish"}'
json_is "--publish items carry no hash" "$W/p5.json" "['sha256' in i for i in d]" '[false, false, false]'

printf 'kb/01-a.md|501|publish|-\nfaq/q1.md|502|publish|-\nfaq/q2.md|503|publish|-\n' >"$W/r2.txt"
run apply "$S" "$W/p5.json" "$W/r2.txt" --date 2026-12-03
printf 'changed answer\n' >>"$S/faq/q1.md"
json_is "publishing keeps the stored hash" "$S/manifest.json" "len(d['items']['kb/01-a.md']['sha256'])" '64'
run payload "$S" "$W/p6.json" --publish
has "published items are not published again" "0 to send (0 new, 0 existing)"
run payload "$S" "$W/p7.json"
has "the changed file is still to send after publishing" "1 to send (0 new, 1 existing)"

# Refusals of apply and payload ---------------------------------------------------------------

printf 'faq/q1.md|502|publish|false\n' >"$W/r3.txt"
run apply "$S" "$W/p3.json" "$W/r3.txt"
status "content changed by the site exits 1" 1
has "content changed by the site is named" "faq/q1.md: the site did not keep the content as sent"

printf 'faq/q1.md|999|publish|true\n' >"$W/r4.txt"
run apply "$S" "$W/p3.json" "$W/r4.txt"
has "a different post ID is refused" "faq/q1.md: manifest.json says post 502, the site answered 999"

printf 'faq/q1.md 502 publish\n' >"$W/r5.txt"
run apply "$S" "$W/p3.json" "$W/r5.txt"
has "a malformed line is refused" 'expected "file|id|status|same"'

printf 'kb/01-a.md|501|publish|-\n' >"$W/r6.txt"
run apply "$S" "$W/p3.json" "$W/r6.txt"
status "a result for a file not in the payload exits 1" 1
has "a result for a file not in the payload is refused" "kb/01-a.md is not in $W/p3.json"

python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); [i.pop('sha256') for i in d]; json.dump(d, open(sys.argv[2], 'w'))" "$W/p3.json" "$W/p3-old.json"
printf 'faq/q1.md|502|publish|true\n' >"$W/r7.txt"
run apply "$S" "$W/p3-old.json" "$W/r7.txt"
has "a payload without hashes is refused" "faq/q1.md: $W/p3-old.json has no hash for it"

# A source edited after the payload was made ----------------------------------------------------

E="$W/edited"
source_file "$E" faq q1 faq-q1 10 cat-b 'first answer'
manifest "$E"
run payload "$E" "$W/e1.json"
SENT="$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1]))[0]['sha256'])" "$W/e1.json")"
python3 -I -c "import sys; p=sys.argv[1]; t=open(p, encoding='utf-8').read(); open(p, 'w', encoding='utf-8').write(t.replace('slug: faq-q1', 'slug: faq-q1-renamed') + 'edited after the payload\n')" "$E/faq/q1.md"
printf 'faq/q1.md|601|draft|true\n' >"$W/e1.txt"
run apply "$E" "$W/e1.json" "$W/e1.txt" --date 2026-12-04
status "apply after an edit exits 0" 0
has "apply says the file changed since the payload" "NOTE faq/q1.md: changed since the payload was made"
json_is "the manifest holds the hash that was sent" "$E/manifest.json" "d['items']['faq/q1.md']['sha256']" "\"$SENT\""
json_is "the manifest holds the slug that was sent" "$E/manifest.json" "d['items']['faq/q1.md']['slug']" '"faq-q1"'
run payload "$E" "$W/e2.json"
has "the edited file is sent again" "1 to send (0 new, 1 existing)"

source_file "$S" faq q3 faq-q3 30 cat-unknown 'third answer'
run payload "$S" "$W/p8.json"
status "unknown category exits 1" 1
has "unknown category is named" "faq/q3.md: category cat-unknown has no term ID in manifest.json"
rm "$S/faq/q3.md" "$S/faq/q2.md"
run payload "$S" "$W/p9.json"
has "a file that is gone is reported" "faq/q2.md: in manifest.json but the file is gone"

# FAQ dates in the future ---------------------------------------------------------------------

# base_manifest DIR BASE [TIMEZONE]: a manifest with that faq_date_base (and time zone).
base_manifest() {
	python3 -I -c 'import json, sys; m = {"categories": {"cat-a": {"id": 11}}, "faq_date_base": sys.argv[2], "items": {}}
if len(sys.argv) > 3: m["timezone"] = sys.argv[3]
json.dump(m, open(sys.argv[1] + "/manifest.json", "w"))' "$@"
}
F="$W/future"
source_file "$F" faq q1 faq-q1 10 cat-a 'an answer'
base_manifest "$F" 2099-01-01T00:00:00
run payload "$F" "$W/f1.json"
status "a future faq_date_base exits 1" 1
has "a future faq_date_base is refused" "faq_date_base 2099-01-01T00:00:00 is in the future"
if [ -e "$W/f1.json" ]; then bad "nothing is written for a future faq_date_base"; else ok "nothing is written for a future faq_date_base"; fi
# 13 hours ahead of UTC: already past in Kiritimati (UTC+14), still to come in Pago Pago (UTC-11).
SOON="$(python3 -I -c 'from datetime import datetime, timedelta, timezone; print((datetime.now(timezone.utc) + timedelta(hours=13)).strftime("%Y-%m-%dT%H:%M:%S"))')"
base_manifest "$F" "$SOON" Pacific/Kiritimati
run payload "$F" "$W/f2.json"
status "the base is compared in the site's time zone (past there)" 0
base_manifest "$F" "$SOON" Pacific/Pago_Pago
run payload "$F" "$W/f3.json"
has "the base is compared in the site's time zone (future there)" "in Pacific/Pago_Pago's clock"
base_manifest "$F" 2020-01-01T00:00:00 Not/A_Zone
run payload "$F" "$W/f4.json"
has "an unknown time zone is named" "timezone Not/A_Zone is not a time zone name"
K="$W/kb-only"
source_file "$K" kb 01-a kb-a 10 cat-a '## H' '' 'kb body'
base_manifest "$K" 2099-01-01T00:00:00
run payload "$K" "$W/k1.json"
status "a future base does not matter without FAQs" 0

# Images --------------------------------------------------------------------------------------

I="$W/images"
source_file "$I" kb 01-img kb-img 10 cat-a \
	'## Heading' '' 'Text before.' '![The "COD" panel & more](https://example.com/wp-content/uploads/a.png)' 'Text after.' '' \
	'![Shot](https://example.com/wp-content/uploads/[my_img].png)'
manifest "$I"
run build "$I" "$W/images.json"
status "an image line builds" 0
file_has "an image becomes an image block without the theme duotone" "$W/images.json" 'wp:image {\"sizeSlug\":\"full\",\"linkDestination\":\"none\",\"style\":{\"color\":{\"duotone\":\"unset\"}}}'
file_has "the alt text is escaped" "$W/images.json" 'alt=\"The &quot;COD&quot; panel &amp; more\"'
file_has "the text after an image is its own paragraph" "$W/images.json" '<p>Text after.</p>'
file_has "a shortcode in an image URL is not run by the site" "$W/images.json" 'src=\"https://example.com/wp-content/uploads/&#91;my_img].png\"'
file_hasnt "no raw opening bracket in an image URL" "$W/images.json" '[my_img'
source_file "$I" kb 02-noalt kb-noalt 20 cat-a '## Heading' '' '![](https://example.com/a.png)'
source_file "$I" kb 03-local kb-local 30 cat-a '## Heading' '' '![Alt](images/a.png)'
source_file "$I" kb 04-inline kb-inline 40 cat-a '## Heading' '' 'See ![Alt](https://example.com/a.png) here.'
run check "$I"
status "image problems exit 1" 1
has "an image without alt text is refused" "kb/02-noalt.md: an image needs alt text"
has "a local image path is refused" "kb/03-local.md: an image must be an https:// URL"
has "an image inside a paragraph is refused" "kb/04-inline.md: an image must be on a line of its own"

run payload "$W/convert-nope" "$W/p10.json"
status "missing folder exits 1" 1

run
status "missing argument is a usage error" 2
run apply "$S" "$W/p1.json" "$W/r1.txt" --date tomorrow
status "a bad --date is a usage error" 2
run apply "$S" "$W/r1.txt"
status "apply without the payload is a usage error" 2

echo ""
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
