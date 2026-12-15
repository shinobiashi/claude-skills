#!/usr/bin/env bash
# Scenario tests for youtube.cjs: the subtitles, the chapters, and the check of the notes. No network.
# A fake ffprobe prints what a "clip" holds as its length, so a scene can be any length; one scenario at the end
# uses the real ffmpeg and ffprobe, when they are there.
#
# Usage: bash test-youtube.sh [<path to youtube.cjs>]
# shellcheck disable=SC2016  # The backquotes in the printf formats are Markdown fences.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${1:-$HERE/youtube.cjs}"
SCRIPT="$(cd "$(dirname "$SCRIPT")" && pwd)/$(basename "$SCRIPT")" # Node takes a bare relative path for a package.
TEMPLATES="$(cd "$(dirname "$SCRIPT")/../references" && pwd)"
REAL_PATH="$PATH"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
show() { printf '%s\n' "$1" | sed 's/^/         | /'; }
# run ARGS...: stdout in $OUT, stderr in $ERR, the exit status in $RC.
run() { OUT="$(node "$SCRIPT" "$@" 2>"$W/stderr")"; RC=$?; ERR="$(cat "$W/stderr")"; }
# Here-strings, not pipes: under pipefail, grep -q closing the pipe early kills the writer, and a match reads as none.
has() { if grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; show "$OUT"; fi }
# row: a whole line. A part of one would not see what follows it.
row() { if grep -qxF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line is: $2)"; show "$OUT"; fi }
hasnt() { if grep -qF -- "$2" <<<"$OUT"; then bad "$1 (unexpected line: $2)"; show "$OUT"; else ok "$1"; fi }
says() { if grep -qF -- "$2" <<<"$ERR"; then ok "$1"; else bad "$1 (stderr has no: $2)"; show "$ERR"; fi }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; show "$OUT"; show "$ERR"; fi }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1"; show "got:      $2"; show "expected: $3"; fi }
absent() { if [ -e "$2" ]; then bad "$1 ($2 is there)"; else ok "$1"; fi }

# fresh NAME: an empty project with a directory for the scenes and one for the beats.
fresh() { P="$W/$1"; mkdir -p "$P/scenes" "$P/beats"; }
# scene NN SECONDS
scene() { printf '%s' "$2" >"$P/scenes/$1.mp4"; }
# beats NN JSON
beats() { printf '%s' "$2" >"$P/beats/$1.beats.json"; }
srt() { run srt "$P/beats" "$P/scenes" "$P/out.srt" "$@"; SRT="$(cat "$P/out.srt" 2>/dev/null)"; }
# refused NAME MESSAGE: the last srt stopped with that message and wrote nothing.
refused() { status "$1: exit 1" 1; says "$1: says why" "$2"; absent "$1: nothing is written" "$P/out.srt"; }

mkdir -p "$W/bin"
cat >"$W/bin/ffprobe" <<'EOF'
#!/usr/bin/env bash
# Prints the length written in the file, and only for the question youtube.cjs asks.
[ "$*" = "-v error -show_entries format=duration -of csv=p=0 ${!#}" ] || { echo "fake ffprobe: unexpected arguments: $*" >&2; exit 9; }
[ -f "${!#}" ] || { echo "${!#}: No such file or directory" >&2; exit 1; }
cat "${!#}"
echo
EOF
chmod +x "$W/bin/ffprobe"
PATH="$W/bin:$PATH"

# ---- srt ----------------------------------------------------------------------------------------------------
echo "srt: times"

fresh times
scene 01 10.5
scene 02 8
scene 03 6
beats 01 '{"source":"takes","gap":0.15,"beats":[{"id":"01-01","text":"The first sentence.","seconds":3.15},{"id":"01-02","text":"The second one.","seconds":2.65}]}'
beats 03 '{"gap":0.5,"beats":[{"text":"The third scene.","seconds":2.5}]}'
srt
status "a plain run succeeds" 0
is "the gap is taken off each end, and a scene starts where the clips before it end" "$SRT" "1
00:00:00,000 --> 00:00:03,000
The first sentence.

2
00:00:03,150 --> 00:00:05,650
The second one.

3
00:00:18,500 --> 00:00:20,500
The third scene."
says "a scene without beats is named, with the time it covers" "02.mp4 has no beats file: no subtitles from 00:00:10,500 to 00:00:18,500"
has "the summary counts the cues" "3 cues, the last ends at 00:00:20,500 (3 scenes, 00:00:24,500)"

fresh nogap
scene 01 10
beats 01 '{"source":"placeholder","beats":[{"text":"No gap here.","seconds":2.25},{"text":"None at all.","seconds":3}]}'
srt
status "beats without a gap succeed" 0
is "without a gap, a sentence runs to the next one" "$SRT" "1
00:00:00,000 --> 00:00:02,250
No gap here.

2
00:00:02,250 --> 00:00:05,250
None at all."

fresh hour
scene 01 3725.25
scene 02 10
beats 02 '{"beats":[{"text":"Past the hour.","seconds":2}]}'
srt
is "times past an hour" "$SRT" "1
01:02:05,250 --> 01:02:07,250
Past the hour."

fresh rounding
scene 01 4.95
scene 02 5
beats 01 '{"beats":[{"text":"Rounded up a little.","seconds":5.0}]}'
beats 02 '{"beats":[{"text":"The next scene.","seconds":2}]}'
srt
status "beats a rounding error longer than the scene are fine" 0
is "and the last cue ends with its scene" "$(sed -n '2p;6p' <<<"$SRT")" "00:00:00,000 --> 00:00:04,950
00:00:04,950 --> 00:00:06,950"

fresh others
scene 01 5
scene 01-old 50
scene 02-placeholder 50
scene 00-overview-en 50
scene 02 5
beats 01 '{"beats":[{"text":"One.","seconds":2}]}'
beats 02 '{"beats":[{"text":"Two.","seconds":2}]}'
beats 02.placeholder '{"beats":[{"text":"Not this one.","seconds":2}]}'
srt
is "only NN.mp4 and NN.beats.json are read" "$(grep -c . <<<"$SRT") $(sed -n 6p <<<"$SRT")" "6 00:00:05,000 --> 00:00:07,000"

echo "srt: splitting"

fresh split
scene 01 60
beats 01 '{"gap":0.2,"beats":[
 {"text":"It holds the points they earn by shopping, and the prepaid points they buy from you.","seconds":5},
 {"text":"Here, five hundred points are worth five dollars. So the total drops from twenty-six dollars to twenty-one.","seconds":10.2},
 {"text":"So, the store administrator can configure the settings for every country that the shop delivers to today","seconds":6}]}'
srt
is "two lines when they fit, broken after the comma" "$(sed -n 3,4p <<<"$SRT")" "It holds the points they earn by shopping,
and the prepaid points they buy from you."
is "a longer sentence is split after the period" "$(sed -n '8,9p;13,14p' <<<"$SRT")" "Here, five hundred points
are worth five dollars.
So the total drops from
twenty-six dollars to twenty-one."
# 49 and 57 letters of 106 share the 10 seconds.
is "the time is shared by length" "$(sed -n '7p;12p' <<<"$SRT")" "00:00:05,000 --> 00:00:09,623
00:00:09,623 --> 00:00:15,000"
if grep -qx 'So,' <<<"$SRT"; then bad "no cue of its own for a short opening word"; else ok "no cue of its own for a short opening word"; fi

fresh nobreak
scene 01 60
beats 01 '{"gap":0.15,"beats":[
 {"text":"The store administrator configures the internationalization settings everyone everywhere needs constantly","seconds":6},
 {"text":"See https://woocommerce.com/document/saai-points-wallet/getting-started/installation-and-configuration/","seconds":6}]}'
srt
status "a long sentence with no place to break succeeds" 0
is "a word that had to be cut is named, once and whole" "$(grep 'cut inside' <<<"$ERR")" "NOTE  01.beats.json: no place to break, cut inside a word: https://woocommerce.com/document/saai-points-wallet/getting-started/installation-and-configuration/"
is "the words are cut nowhere else" "$(grep -vE '^[0-9]*$|-->' <<<"$SRT" | tr '\n' ' ' | cut -c1-105)" "The store administrator configures the internationalization settings everyone everywhere needs constantly"

fresh japanese
scene 01 60
beats 01 '{"gap":0.15,"beats":[
 {"text":"マイアカウントでは、残高、次回の失効日、履歴を確認できます。","seconds":5.66},
 {"text":"クーポンには、ポイント報酬を付けられます。固定のポイント、注文額の割合、送料の割合から選べます。","seconds":8.4},
 {"text":"使われるのは、期限が近い獲得ポイントからです。","seconds":3.6}]}'
srt
is "Japanese: two lines of at most 21 characters, broken after a comma" "$(sed -n 3,4p <<<"$SRT")" "マイアカウントでは、残高、
次回の失効日、履歴を確認できます。"
is "Japanese: a longer sentence is split after the full stop" "$(sed -n '8p;12,13p' <<<"$SRT")" "クーポンには、ポイント報酬を付けられます。
固定のポイント、注文額の割合、
送料の割合から選べます。"
is "Japanese: uneven lines rather than a phrase cut in two" "$(sed -n 17,18p <<<"$SRT")" "使われるのは、
期限が近い獲得ポイントからです。"

fresh sentences
scene 01 60
beats 01 '{"beats":[
 {"text":"カテゴリーや商品ごとに、別のレートも設定できます。商品を対象外にもできます。","seconds":5.5},
 {"text":"You can add or remove points by hand. A note says why, for you and the customer.","seconds":6},
 {"text":"失効の前には、顧客にメールが届きます。初期設定では、三十日前と七日前です。","seconds":7},
 {"text":"No. It only works for the customers of the store.","seconds":4}]}'
srt
is "two sentences share a cue only when the line ends with the first" "$(grep -vE '^[0-9]+$|-->' <<<"$SRT")" "カテゴリーや商品ごとに、
別のレートも設定できます。

商品を対象外にもできます。

You can add or remove points by hand.
A note says why, for you and the customer.

失効の前には、顧客にメールが届きます。
初期設定では、三十日前と七日前です。

No. It only works for the
customers of the store."

fresh longer
scene 01 60
beats 01 '{"beats":[{"text":"二十二文字から二十五文字までは既定では折り返し。","seconds":5}]}'
srt
is "24 characters take two lines by default" "$(grep -vcE '^[0-9]*$|-->' <<<"$SRT")" "2"
srt --line 50
is "and one line with --line 50" "$(grep -vcE '^[0-9]*$|-->' <<<"$SRT")" "1"

# broken NAME TEXT LINES: the cues of one sentence, an empty line between two.
broken() {
	beats 01 "{\"beats\":[{\"text\":\"$2\",\"seconds\":6}]}"
	srt
	is "$1" "$(grep -vE '^[0-9]+$|-->' <<<"$SRT")" "$3"
}
fresh rules
scene 01 7
broken "a short form does not end a sentence" 'Classic checkout vs. Checkout block: both show the same points field.' 'Classic checkout vs. Checkout block:
both show the same points field.'
broken "nor does a full stop before a small letter" 'Points Wallet is made by Shinobiashi Inc. in Japan, and it is sold on the Marketplace.' 'Points Wallet is made by
Shinobiashi Inc. in Japan,

and it is sold on the Marketplace.'
broken "nor does the one of a number" 'Most stores pick No. 5 in the list for their first program.' 'Most stores pick No. 5 in the
list for their first program.'
broken "but \"etc.\" before a capital does" 'It covers refunds, cancellations, etc. The customer sees every change.' 'It covers refunds, cancellations, etc.

The customer sees every change.'
broken "a line breaks before a conjunction" 'The customer opens the account page and sees the balance there.' 'The customer opens the account page
and sees the balance there.'
broken "what is in brackets is kept together" 'Points do not expire at all (unless you set a limit) in this store.' 'Points do not expire at all
(unless you set a limit) in this store.'
broken "Japanese: broken after a particle" 'ポイントの残高は商品ページとカート画面の両方に表示できます。' 'ポイントの残高は商品ページと
カート画面の両方に表示できます。'
broken "Japanese: a word that ends like a particle is kept whole" '子ども向けおもちゃと子ども服のカテゴリーだけを対象にできます。' '子ども向けおもちゃと子ども服の
カテゴリーだけを対象にできます。'
broken "Japanese: a name of two words is kept whole" 'このショートコードを貼ると Points Wallet の残高が表示されます。' 'このショートコードを貼ると
Points Wallet の残高が表示されます。'
broken "Japanese: a number keeps its unit, across a space" 'お支払いの合計額が税込 10,000 円未満なら送料は 800 円。' 'お支払いの合計額が
税込 10,000 円未満なら送料は 800 円。'
broken "Japanese: no line starts with the particle after a name" 'サポートは Shinobiashi Inc. の日本語チームが担当します。' 'サポートは Shinobiashi Inc. の
日本語チームが担当します。'
broken "Japanese: a name with an exclamation mark goes on" '楽天市場や Yahoo! ショッピングの店舗とは、ポイントの残高を共有しません。' '楽天市場や Yahoo! ショッピングの店舗とは、
ポイントの残高を共有しません。'
broken "Japanese: a label in brackets is kept whole" '設定の「ポイントの有効期限（日数）」に三百六十五と入力します。' '設定の「ポイントの有効期限（日数）」に
三百六十五と入力します。'
broken "Japanese: only hiragana is broken at the end of a phrase" 'これはとてもかんたんなのでだれでもすぐにつかいはじめることができます。' 'これはとてもかんたんなので

だれでもすぐにつかいはじめることが
できます。'
broken "Japanese: nor is a label cut after the particle in it" '商品の編集画面で「残高を表示する」をオンにします。' '商品の編集画面で
「残高を表示する」をオンにします。'
broken "Japanese: a request is one phrase" 'お客様にアプリをインストールしてもらう必要はありません。' 'お客様にアプリを
インストールしてもらう必要はありません。'
broken "Japanese: a particle is found after a word that ends like one" '細かい調整は管理者のほうで注文の画面から行えます。' '細かい調整は管理者のほうで
注文の画面から行えます。'
broken "Japanese: two exclamation marks end a sentence" 'これで終わりです!! 次はお客様の画面を見てみましょう。' 'これで終わりです!!
次はお客様の画面を見てみましょう。'
broken "Japanese: a space between two words is a pause" 'ご覧いただきありがとうございました また次の動画でお会いしましょう' 'ご覧いただきありがとうございました
また次の動画でお会いしましょう'
broken "a name in initials goes on" 'Prices can be shown in U.S. Dollars or in Japanese yen.' 'Prices can be shown in U.S. Dollars
or in Japanese yen.'
broken "a sentence that ends with a capital ends" 'Choose option A. The points are added as soon as the order is paid for.' 'Choose option A.

The points are added as soon
as the order is paid for.'
broken "two lines broken in brackets rather than a cue of one word" 'Points (the free ones that a customer earns by buying in your store) expire.' 'Points (the free ones that a customer
earns by buying in your store) expire.'
broken "Japanese: two rough lines rather than a cue of one word" 'この機能は WooCommerce Blocks Checkout でのみ動きます。' 'この機能は WooCommerce Blocks
Checkout でのみ動きます。'
broken "a sentence is split near its middle" 'Open the settings of the plugin now, pick the rate for the whole store, add one for each category, and save the page when you are done.' 'Open the settings of the plugin now,
pick the rate for the whole store,

add one for each category,
and save the page when you are done.'
MARKED="$(for _ in $(seq 60); do printf 'q\314\204'; done)" # A q with a line above it: there is no single character for it.
broken "a mark stays with its letter, where a word must be cut" "$MARKED" "$(for _ in $(seq 30); do printf 'q\314\204'; done)
$(for _ in $(seq 30); do printf 'q\314\204'; done)"
broken "Japanese: what is quoted goes on" '「えっ、もう終わり？」と思うくらい、すぐに終わります。' '「えっ、もう終わり？」と思うくらい、
すぐに終わります。'
GA="$(printf 'か\343\202\231')" # "が" as macOS writes it in two: か and the mark on its own.
broken "a letter and its mark become one character" "ポイント${GA}つきます。" 'ポイントがつきます。'

# Texts put together from a fixed seed: whatever comes in, a cue must fit, nothing may be lost, and the Japanese
# rules must hold wherever a word did not have to be cut.
# The columns are counted here on their own, not with the width() under test. The words below are all either plain
# Latin (one column) or Japanese (two), but for the signs a Japanese line draws wide.
PROPERTY="$(node -e '
const { cuesOf } = require(process.argv[1]);
let state = 19;
const next = (n) => { // mulberry32
  state = (state + 0x6d2b79f5) | 0;
  let t = Math.imul(state ^ (state >>> 15), 1 | state);
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
  return ((t ^ (t >>> 14)) >>> 0) % n;
};
const columns = (l, ja) => [...l].reduce((a, c) => a + (/[ -~é]/.test(c) || (!ja && /[“”…]/.test(c)) ? 1 : 2), 0);
const words = {
  en: ["the", "a", "points", "and", "so", "or", "checkout,", "done.", "WooCommerce", "internationalization", "twenty-six", "x", "https://example.com/a/very/long/path/to/a/page/about/the/wallet/and/more", "“quoted”", "why?", "it:", "café", "e.g.", "(see", "below)"],
  ja: ["ポイント", "は、", "を", "に", "の", "顧客", "失効します。", "プリペイドポイント", "ウォレット", "「残高」", "REST API", "WP-CLI", " ", "二千六百円", "（税込）", "っ", "ー", "…", "でき", "ます", "500", "Subscriptions", "スーパーカリフラジリスティックエクスピアリドーシャス", "が", "、", "。", "𠮷野家", "👍", "Yahoo!", "子ども"],
};
const bad = [];
const used = new Set();
const texts = new Set();
let cues = 0;
for (let i = 0; i < 6000; i++) {
  const kind = i % 2 ? "ja" : "en";
  const parts = Array.from({ length: 1 + next(30) }, () => words[kind][next(words[kind].length)]);
  const text = parts.join(kind === "en" ? " " : "").replace(/\s+/g, " ").trim();
  if (!text) continue;
  const line = [42, 50, 10, 21][next(4)];
  parts.forEach((w) => used.add(kind + w));
  used.add(line);
  texts.add(text);
  const ja = /[ぁ-んァ-ヴ一-龠𠮷]/u.test(text);
  let cut = false;
  const out = cuesOf(text, line, () => { cut = true; });
  cues += out.length;
  const squeeze = (t) => t.replace(/ /g, "");
  if (squeeze(out.flatMap((c) => c.lines).join("")) !== squeeze(text)) bad.push("text lost: " + text);
  for (const c of out) {
    if (c.lines.length > 2) bad.push("three lines: " + text);
    if (c.lines.some((l) => columns(l, ja && /[ぁ-んァ-ヴ一-龠𠮷]/u.test(l)) > line || !l.trim())) bad.push("width " + line + ": " + JSON.stringify(c.lines));
  }
  if (ja && !cut) {
    const lines = out.flatMap((c) => c.lines);
    lines.slice(1).forEach((l, j) => {
      const before = lines[j];
      const space = text.includes(before.slice(-3) + " " + l.slice(0, 3));
      if (/^[、。）」ーっ…]/.test(l)) bad.push("starts with " + l[0] + ": " + JSON.stringify(lines));
      if (/[「（]$/.test(before)) bad.push("ends with an opening bracket: " + JSON.stringify(lines));
      if (!space && /[ァ-ヴー]$/.test(before) && /^[ァ-ヴー]/.test(l)) bad.push("katakana cut: " + JSON.stringify(lines));
      if (!space && /[A-Za-z0-9]$/.test(before) && /^[A-Za-z0-9]/.test(l)) bad.push("Latin cut: " + JSON.stringify(lines));
    });
  }
}
if (used.size !== words.en.length + words.ja.length + 4) bad.push("only " + used.size + " of the words and widths were used");
if (texts.size < 5000) bad.push("only " + texts.size + " different texts");
if (cues < 10000) bad.push("only " + cues + " cues");
console.log(bad.length ? bad.length + " bad, " + bad[0] : "fine");
' "$SCRIPT" 2>&1)"
is "6,000 generated texts: every cue fits, no text is lost, and the Japanese rules hold" "$PROPERTY" "fine"

echo "srt: what it refuses"

fresh bad
scene 01 20
beats 01 '{"gap":0.15,"beats":[{"text":"Fine.","seconds":2},{"text":"No length."}]}'
srt
refused "a sentence without seconds" '01.beats.json, sentence 2: "seconds" is not a number (undefined)'
beats 01 '{"gap":0.15,"beats":[{"text":"As text.","seconds":"2.5"}]}'
srt
refused "seconds written as text" '"seconds" is not a number ("2.5")'
beats 01 '{"gap":null,"beats":[{"text":"Null.","seconds":2}]}'
srt
refused "a gap that is not a number" '01.beats.json: "gap" is not a number of seconds (null)'
beats 01 '{"gap":-0.5,"beats":[{"text":"Negative.","seconds":2}]}'
srt
refused "a negative gap" '"gap" is not a number of seconds (-0.5)'
beats 01 '{"gap":0.35,"beats":[{"text":"Hm.","seconds":0.35}]}'
srt
refused "a sentence no longer than its gap" "sentence 1: 0.35 s is no longer than the gap after it (0.35 s)"
beats 01 '{"gap":0.15,"beats":[{"text":"Fine.","seconds":2},{"text":"  ","seconds":2}]}'
srt
refused "an empty sentence" "01.beats.json, sentence 2 has no text"
beats 01 '{"gap":0.15,"beats":[null]}'
srt
refused "a sentence that is not an object" "01.beats.json, sentence 1 has no text"
beats 01 '{"gap":0.15,"beats":[]}'
srt
refused "a beats file without sentences" '01.beats.json has no "beats"'
beats 01 '{"gap":0.15,'
srt
refused "a beats file that is not JSON" "01.beats.json is not readable as JSON"
beats 01 '{"beats":[{"text":"Too short to show.","seconds":0.0004}]}'
srt
refused "a cue with no length" "Cue 1 (Too short to show.) is shorter than a millisecond. Nothing was written"
beats 01 '{"beats":[{"text":"An arrow --> here.","seconds":2}]}'
srt
refused "a text that breaks the file" "holds text that breaks the file"
beats 01 '{"gap":0.15,"beats":[{"text":"Recorded again, and longer.","seconds":12},{"text":"Past the end.","seconds":9}]}'
srt
refused "narration longer than its scene" "The narration of 01.beats.json runs 0.85 s past the end of 01.mp4"
beats 01 '{"beats":[{"text":"Fine.","seconds":2}]}'
beats 02 '{"beats":[{"text":"No scene.","seconds":2}]}'
srt
refused "beats without a scene" "No scene for 02.beats.json"
rm "$P/beats/01.beats.json" "$P/beats/02.beats.json"
srt
refused "no beats at all" "No beats files"
run srt "$P/beats" "$P/beats" "$P/out.srt"
refused "no scenes at all" "No scenes (01.mp4, 02.mp4, ...)"
run srt "$P/beats" "$P/nowhere" "$P/out.srt"
refused "a directory that is not there" "nowhere: ENOENT"

fresh names
scene 1 10
scene 2 10
scene 10 10
beats 1 '{"beats":[{"text":"One.","seconds":2}]}'
srt
refused "numbers that do not sort" "10.mp4 sorts before 2.mp4"
rm "$P/scenes/10.mp4"
scene 01 10
srt
refused "one scene under two names" "01.mp4 and 1.mp4"

fresh probe
scene 01 "N/A"
beats 01 '{"beats":[{"text":"One.","seconds":2}]}'
srt
refused "a clip without a length" "ffprobe gave no length for"
scene 01 ""
srt
refused "a clip ffprobe says nothing about" "(nothing)"
scene 01 10
# ffprobe may be in the same directory as node (Homebrew): a directory with node alone.
mkdir -p "$W/nodeonly"
ln -s "$(command -v node)" "$W/nodeonly/node"
OUT="$(PATH="$W/nodeonly" node "$SCRIPT" srt "$P/beats" "$P/scenes" "$P/out.srt" 2>&1)"; RC=$?; ERR="$OUT"
refused "no ffprobe" "ffprobe was not found"
printf 'the one before' >"$P/out.srt"
beats 01 '{"beats":[{"text":"One."}]}'
srt
is "a run that stops leaves the file of the run before" "$SRT" "the one before"
run srt "$P/beats" "$P/scenes" "$P/script.md"
status "an output that is not .srt is refused" 2
beats 01 '{"beats":[{"text":"One.","seconds":2}]}'
run srt "$P/beats" "$P/scenes" "$P/nowhere/out.srt"
status "an output that cannot be written: exit 1" 1
says "an output that cannot be written: says why" "Cannot write $P/nowhere/out.srt: ENOENT"

# The last look before the file is written. Nothing above lets such a cue through, so it is asked directly.
# last NAME CUES MESSAGE
last() { is "the last look: $1" "$(node -e 'const { verify } = require(process.argv[1]); try { verify(JSON.parse(process.argv[2]), 42); console.log("passed"); } catch (e) { console.log(e.message); }' "$SCRIPT" "$2")" "$3"; }
last "a good list passes" '[{"start":0,"end":5,"lines":["a"]},{"start":5,"end":6,"lines":["b","c"]}]' "passed"
last "a time that is not a number" '[{"start":0,"end":null,"lines":["a"]}]' "Cue 1 (a) has no time. Nothing was written"
last "cues that overlap" '[{"start":0,"end":5,"lines":["a"]},{"start":4,"end":6,"lines":["b"]}]' "Cue 2 (b) starts before the one before it ends. Nothing was written"
last "three lines" '[{"start":0,"end":5,"lines":["a","b","c"]}]' "Cue 1 (a / b / c) has more than two lines. Nothing was written"
last "a line that is too wide" '[{"start":0,"end":5,"lines":["あいうえおかきくけこさしすせそたちつてとなに"]}]' "Cue 1 (あいうえおかきくけこさしすせそたちつてとなに) is wider than 42 columns. Nothing was written"

echo "the scenes as they are"

fresh takes
scene 01 12
scene 02 12
beats 01 '{"gap":0.5,"beats":[{"text":"Another take.","seconds":10}]}'
beats 02 '{"gap":0.5,"beats":[{"text":"Another take.","seconds":10.5}]}'
srt
status "a scene that goes on after its last sentence succeeds" 0
says "but it is pointed at" "01.mp4 goes on for 2.50 s after its last sentence: a hold, or 01.beats.json is from another take"
if grep -q '02.mp4 goes on' <<<"$ERR"; then bad "two seconds or less are not"; show "$ERR"; else ok "two seconds or less are not"; fi
mv "$P/scenes/02.mp4" "$P/scenes/04.mp4"
mv "$P/beats/02.beats.json" "$P/beats/04.beats.json"
srt
says "a number that is missing is named" "No scene 2 to 3: if the video has it, every time after it is too early"
mv "$P/scenes/01.mp4" "$P/scenes/02.mp4"
mv "$P/beats/01.beats.json" "$P/beats/02.beats.json"
srt
says "the first one too" "No scene 1, 3: if the video has it"
scene 20261215 5
srt
if [ "${#ERR}" -lt 2000 ]; then ok "a date as a name does not fill the screen"; else bad "a date as a name does not fill the screen (${#ERR} characters)"; fi
rm "$P/scenes/20261215.mp4"
mv "$P/scenes/02.mp4" "$P/scenes/01.mp4"
mv "$P/beats/02.beats.json" "$P/beats/01.beats.json"
mv "$P/scenes/04.mp4" "$P/scenes/02.MP4"
mv "$P/beats/04.beats.json" "$P/beats/02.beats.json"
srt
has "a clip named .MP4 counts" "2 cues, the last ends at 00:00:22,000 (2 scenes, 00:00:24,000)"

echo "--video"

fresh video
scene 01 12
scene 02 12
scene 03 12
beats 01 '{"beats":[{"text":"One.","seconds":2}]}'
printf 38.02 >"$P/joined.mp4"
srt --video "$P/joined.mp4"
status "a joined video with an end card succeeds" 0
says "what it adds is measured" "The joined video goes on for 2.02 s after 03.mp4: no chapter starts there and no subtitle covers it."
printf 36.05 >"$P/joined.mp4"
srt --video "$P/joined.mp4"
says "a joined video that adds nothing" "The joined video ends with 03.mp4 (0.05 s apart)."
printf 35.81 >"$P/joined.mp4"
srt --video "$P/joined.mp4"
status "a joined video a few frames shorter than its scenes is fine" 0
rm "$P/out.srt"
printf 34.5 >"$P/joined.mp4"
srt --video "$P/joined.mp4"
refused "a joined video shorter than its scenes" "is 34.50 s, shorter than its 3 scenes together (36.00 s)"
run chapters "$P/scenes" --video "$P/joined.mp4"
status "chapters refuses it too" 1
printf 35.79 >"$P/joined.mp4"
srt --video "$P/joined.mp4"
refused "a joined video shorter by more than the frames of its joins" "is 35.79 s, shorter than its 3 scenes together"

fresh manyscenes
for n in $(seq 10 49); do scene "$n" 10; done
beats 10 '{"beats":[{"text":"One.","seconds":9}]}'
printf 402 >"$P/joined.mp4"
srt --video "$P/joined.mp4"
says "a hold is seen after many scenes too" "The joined video goes on for 2.00 s after 49.mp4"
printf 399.51 >"$P/joined.mp4"
srt --video "$P/joined.mp4"
status "half a second may go missing over many scenes" 0
rm "$P/out.srt"
printf 399.49 >"$P/joined.mp4"
srt --video "$P/joined.mp4"
refused "but no more, however many there are" "is 399.49 s, shorter than its 40 scenes together (400.00 s)"

# ---- chapters -----------------------------------------------------------------------------------------------
echo "chapters"

fresh chapters
scene 01 14.967
scene 02 47.467
scene 03 43.866
scene 04 11
printf '# Script\n\n## 1. What it is\n\n> Narration.\n\n## 2. What the customer sees\n\n## 3. Earning rules\n\n## Notes\n\n## 4. Expiry\n' >"$P/script.md"
run chapters "$P/scenes" "$P/script.md"
status "a list YouTube takes succeeds" 0
is "the times are the real lengths: rounded down, or up when a scene starts just before the second" "$OUT" "0:00 What it is
0:15 What the customer sees
1:02 Earning rules
1:46 Expiry"
is "nothing else to say" "$ERR" ""
run chapters "$P/scenes"
is "without a script, a scene gets a placeholder" "$(sed -n 2p <<<"$OUT")" "0:15 [TITLE of scene 2]"
printf '## Notes only\n' >"$P/notitles.md"
run chapters "$P/scenes" "$P/notitles.md"
status "a script without numbered headings is refused" 1
says "and the message says what is missing" 'No "## 1. Title" headings'
printf 119.5 >"$P/joined.mp4"
run chapters "$P/scenes" "$P/script.md" --video "$P/joined.mp4"
says "--video says what no chapter covers" "goes on for 2.20 s after 04.mp4"

scene 03 9.2
run chapters "$P/scenes" "$P/script.md"
status "a scene under 10 seconds: exit 1" 1
has "the list is still printed" "1:11 Expiry"
says "the short one is named" "NG    the chapter at 1:02 is 9 s long: YouTube needs 10 s or more"
is "and what to do about it" "$(tail -1 <<<"$ERR")" "Leave out the line of a short scene: it becomes part of the chapter before it."
scene 03 43.866
scene 04 9.2
run chapters "$P/scenes" "$P/script.md"
says "the last chapter is measured to the end of the scenes" "the chapter at 1:46 is 9 s long"
printf 117.7 >"$P/joined.mp4"
run chapters "$P/scenes" "$P/script.md" --video "$P/joined.mp4"
status "and to the end of the joined video with --video" 0
rm "$P/scenes/03.mp4" "$P/scenes/04.mp4"
run chapters "$P/scenes" "$P/script.md"
status "two chapters: exit 1" 1
says "two chapters are too few" "2 chapter(s): YouTube needs 3 or more"

is "and there is no short scene to leave out" "$(grep -c 'Leave out' <<<"$ERR")" "0"
says "a scene of the script that is not there is named" 'NG    the script has a scene 3 ("Earning rules")'

fresh opening
scene 00 3
scene 01 15
scene 02 47.91
scene 03 44
run chapters "$P/scenes"
status "a short opening scene: exit 1" 1
is "its line cannot be left out: the list starts at 0:00" "$(tail -1 <<<"$ERR")" "The list must start at 0:00: keep that line with the title of the first scene that matters, and leave out the other lines before 0:10."
is "a scene that starts a tenth of a second early counts as the next second" "$(tail -1 <<<"$OUT")" "1:06 [TITLE of scene 3]"
scene 02 47.89
run chapters "$P/scenes"
is "earlier than that, it does not" "$(tail -1 <<<"$OUT")" "1:05 [TITLE of scene 3]"
printf '## 1. What it is\n\n## 2. Rules\n\n## 3. Expiry\n\n## 4. Not made yet\n' >"$P/script.md"
scene 00 12
run chapters "$P/scenes" "$P/script.md"
status "a script with a scene that is not there: exit 1" 1
says "the missing scene is named" 'NG    the script has a scene 4 ("Not made yet"), '"$P/scenes has not: every time after it is too early"

fresh longvideo
scene 01 3599.95
scene 02 65.5
scene 03 30
run chapters "$P/scenes"
is "times past an hour" "$(cut -d' ' -f1 <<<"$OUT" | tr '\n' ' ')" "0:00 1:00:00 1:01:05 "

# ---- check --------------------------------------------------------------------------------------------------
echo "check"

fresh notes
scene 01 15
scene 02 47
scene 03 44
scene 04 20
# notes TITLE DESCRIPTION TAGS PINNED: a notes file with those blocks.
notes() {
	{
		echo '# YouTube — 00 Overview'
		echo
		echo 'A note with [A PLACEHOLDER] and TODO outside the blocks is fine.'
		printf '\n## Title\n\n```text\n%s\n```\n' "$1"
		printf '\n## Description\n\n```text\n%s\n```\n' "$2"
		printf '\n## Tags\n\n```text\n%s\n```\n' "$3"
		printf '\n## Pinned comment\n\n```text\n%s\n```\n' "$4"
		printf '\n## Subtitles\n\n```sh\nnode youtube.cjs srt <beats dir> [TODO]\n```\n'
	} >"$P/notes.md"
}
TITLE='Points Wallet for WooCommerce — Overview in 5 Minutes'
CHAPTERS='0:00 What it is
0:15 What the customer sees
1:02 Earning rules
1:46 Expiry'
DESCRIPTION="A points program for WooCommerce.

Chapters
$CHAPTERS

Get it: https://woocommerce.com/products/points/.

#WooCommerce #Points"
check() { run check "$P/notes.md" "$@"; }

notes "$TITLE" "$DESCRIPTION" 'WooCommerce points, rewards' 'Docs: https://woocommerce.com/document/points/'
check --scenes "$P/scenes"
status "complete notes pass" 0
has "the title is counted" "ok    title, \"$TITLE\": 53 of 100"
has "the hashtags are counted" "ok    hashtags: 2 of 60"
# 18 + 2 for the quotes, 7, and the separator.
has "the tags are counted with separators and quotes" "ok    tags: 28 of 500"
row "the URLs are listed, without the full stop after one" "URL   https://woocommerce.com/products/points/"
row "and those of the pinned comment" "URL   https://woocommerce.com/document/points/"
hasnt "nothing to look at" "LOOK  "
has "the result" "RESULT: no problems"
check
status "without --scenes the notes still pass" 0
has "but the times are not called checked" "LOOK  chapters: the times were not compared with the scenes"

for l in en ja; do
	cp "$TEMPLATES/notes-template.$l.md" "$P/template.md"
	run check "$P/template.md"
	status "the unfilled $l template does not pass" 1
	# Every placeholder of the template, in brackets of either width, has its own NG line.
	holders="$(awk '/^```text/ { on = 1; next } /^```/ { on = 0 } on' "$P/template.md" | node -e 'const t = require("fs").readFileSync(0, "utf8"); console.log((t.match(/[[［]/g) || []).length)')"
	is "each of the $holders placeholders of the $l template is named" "$(grep -c '^NG .*a placeholder:' <<<"$OUT")" "$holders"
	if [ "$holders" -gt 5 ]; then ok "the $l template was read"; else bad "the $l template was read ($holders placeholders)"; fi
done

# expect_ng NAME LINE: the last check failed on that line.
expect_ng() { status "$1: exit 1" 1; has "$1: is named" "$2"; }
# expect_look NAME LINE: the last check passed, and points at something.
expect_look() { status "$1: passes" 0; has "$1: is pointed at" "$2"; }
A50='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
notes "$A50$A50" "$DESCRIPTION" 'a' 'b'
check
status "a title of 100 characters passes" 0
has "but search results would cut it" "LOOK  title, line 8: 100 columns"
notes "${A50}bbbbbbbbbbbbbbbbbbbb" "$DESCRIPTION" 'a' 'b'
check
hasnt "a title of 70 columns is not cut" "LOOK  title"
notes "${A50}bbbbbbbbbbbbbbbbbbbbb" "$DESCRIPTION" 'a' 'b'
check
has "a title of 71 is" "LOOK  title, line 8: 71 columns"
notes "$TITLE
${A50}${A50}b" "$DESCRIPTION" 'a' 'b'
check
expect_ng "a title of 101 characters" '": 101 of 100'
notes 'WooCommerce ポイントプラグイン Points Wallet｜4分でわかる総まとめ' "$DESCRIPTION" 'a' 'b'
check
has "Japanese is counted in characters" '": 46 of 100'
notes 'Points < 100' "$DESCRIPTION" 'a' 'b'
check
expect_ng "a < in a title" 'line 8: YouTube takes no "<" or ">" here: Points < 100'
notes "$TITLE" "$DESCRIPTION
Settings > Points" 'a' 'b'
check
expect_ng "a > in the description" 'here: Settings > Points'

LONG="$(node -e 'console.log("あ".repeat(5000 - [...process.argv[1]].length - 1))' "$DESCRIPTION")"
notes "$TITLE" "$DESCRIPTION
$LONG" 'a' 'b'
check
has "a description of 5,000 characters passes" "ok    description: 5000 of 5000"
notes "$TITLE" "$DESCRIPTION
${LONG}あ" 'a' 'b'
check
expect_ng "a description of 5,001 characters" "NG    description: 5001 of 5000"
notes "$TITLE" "$DESCRIPTION
$(node -e 'console.log(Array.from({ length: 59 }, (_, i) => "#t" + i).join(" "))')" 'a' 'b'
check
expect_ng "61 hashtags" "NG    hashtags: 61 of 60"
notes 'Points #a
Points #a #b
Points' "$DESCRIPTION" 'a' 'b'
check
has "the hashtags of the title with the most count too" "ok    hashtags: 4 of 60"
notes "$TITLE" "$DESCRIPTION" "$(node -e 'console.log(Array(100).fill("aaaa").join(", "))'), bb" 'b'
check
expect_ng "tags over 500 characters" "NG    tags: 502 of 500"
notes "$TITLE" "$DESCRIPTION
See a#b and https://woocommerce.com/points/#rules" 'points
rewards,loyalty' 'b'
check
has "a # inside a word or an address is no hashtag" "ok    hashtags: 2 of 60"
has "tags on lines of their own count too" "ok    tags: 22 of 500"
notes "$TITLE" "$DESCRIPTION
Docs: https://ja.wikipedia.org/wiki/ポイント and (https://example.org/wiki/Foo_(bar)), https://woocommerce.com/products/points/!
アカウントは https://woocommerce.com/my-account/！" 'a' 'b'
check
row "an address with Japanese in it is listed whole" "URL   https://ja.wikipedia.org/wiki/ポイント"
row "a full-width mark after one is not part of it" "URL   https://woocommerce.com/my-account/"
row "one in brackets, with brackets of its own" "URL   https://example.org/wiki/Foo_(bar)"
is "an address that is there twice is listed once" "$(grep -c '^URL   https://woocommerce.com/products/points/$' <<<"$OUT")" "1"

echo "check: placeholders"
# placeholder NAME TEXT LINE
placeholder() { notes "$TITLE" "$DESCRIPTION
$2" 'a' 'b'; check; expect_ng "$1" "$3"; }
placeholder "the one that was left in" '[PLAYLIST URL — add after the playlist exists]' 'a placeholder: [PLAYLIST URL — add after the playlist exists]'
placeholder "a Japanese one" '［ここに URL］' 'a placeholder: ［ここに URL］'
placeholder "TODO" 'TODO: the price' 'a placeholder: TODO'
placeholder "circles" '価格は〇〇円です' 'a placeholder: 〇〇'
placeholder "circles of the other kind" '価格は◯◯円です' 'a placeholder: ◯◯'
placeholder "one that runs over the end of a line" '[PLAYLIST URL — add
after the playlist exists]' 'line 25: a placeholder: [PLAYLIST URL — add after the playlist exists]'
placeholder "thick brackets" '【ここに再生リストの URL】' 'a placeholder: 【ここに再生リストの URL】'
placeholder "thick brackets over the end of a line" '【ここに再生リストの
URL】' 'a placeholder: 【ここに再生リストの URL】'
placeholder "a note to write something in" '【ここに商品名を記入】' 'a placeholder: 【ここに商品名を記入】'
placeholder "a name in capitals, in brackets" 'Docs: [PRODUCT_URL]' 'a placeholder: [PRODUCT_URL]'
placeholder "circles in brackets" '［〇〇ストア］の商品です' 'a placeholder: ［〇〇ストア］'
placeholder "a long one" "[PLAYLIST URL: $A50 $A50 $A50 $A50 $A50]" 'a placeholder: [PLAYLIST URL: '
placeholder "one with brackets inside" '[PLAYLIST URL, see [1] in the notes]' 'a placeholder: [PLAYLIST URL, see [1] in the notes]'
placeholder "a shop of an example address" 'https://shop.example.com/' 'a placeholder: https://shop.example.com'
placeholder "an example address" 'https://example.com/points' 'a placeholder: https://example.com'
placeholder "an example address in Japan" 'https://www.example.co.jp/points' 'a placeholder: https://www.example.co.jp'
for word in TBD FIXME XXX PLACEHOLDER 'Lorem ipsum'; do placeholder "$word" "The price: $word" "a placeholder: $word"; done
# doubtful NAME TEXT LINE: may be what the text is about.
doubtful() { notes "$TITLE" "$DESCRIPTION
$2" 'a' 'b'; check; expect_look "$1" "$3"; }
doubtful "a template tag" 'Use {{order_number}} in the mail.' 'a placeholder? {{order_number}}'
doubtful "an example mail address" 'Such as support@example.com.' 'a placeholder? example.com'
doubtful "the word itself" 'Edit the placeholder text of every field.' 'a placeholder? placeholder'
doubtful "a date pattern" 'Dates are YYYY-MM-DD.' 'a placeholder? YYYY-MM-DD'
doubtful "a note in round brackets" '再生リスト（ここに URL）' 'a placeholder? （ここに URL）'
doubtful "a name in capitals" 'Set API_URL and SHOP_PAGE_URL.' 'a placeholder? SHOP_PAGE_URL'
doubtful "a shortcode" 'Paste [saai_points_link] anywhere.' 'square brackets, a placeholder? [saai_points_link]'
placeholder "a Markdown link" 'Get it [here](https://woocommerce.com/)' 'a Markdown link, which YouTube shows as it is: [here](https://woocommerce.com/)'
notes "$TITLE" "$DESCRIPTION" 'a' 'Docs: <docs address>'
check
expect_ng "one in the pinned comment" 'a placeholder: <docs address>'
notes '【日本語字幕・チャプター付き】ポイントの使い方' "$DESCRIPTION" 'a' 'b'
check
status "a title with thick brackets passes" 0
hasnt "and nothing is said about them" "placeholder"
notes '【2026年版】(初心者向け)ポイントの使い方' "$DESCRIPTION
【URL】https://woocommerce.com/
【ここに注目】設定は 1 か所です。" 'a' 'b'
check
status "nor about the labels of a Japanese description" 0
hasnt "nor about the labels: no line" "placeholder"
hasnt "and round brackets after them are no Markdown link" "Markdown"
notes '[Free] Points for WooCommerce' "$DESCRIPTION
Todo sobre los puntos. 5 > 4 no." 'a' 'b'
check
has "other square brackets are only pointed at" 'LOOK  line 8: square brackets, a placeholder? [Free]'
hasnt "a Spanish \"todo\" is a word" 'a placeholder: Todo'

echo "check: chapters"
# times NAME CHAPTERS LINE
times() { notes "$TITLE" "$2" 'a' 'b'; check --scenes "$P/scenes"; expect_ng "$1" "$3"; }
times "a time from before a re-render" '0:00 One
0:15 Two
1:05 Three
1:46 Four' 'line 16: no scene starts at 1:05 (the nearest, 03.mp4, starts at 1:02)'
times "a list that does not start at 0:00" '0:15 Two
1:02 Three
1:46 Four' 'chapters: the first chapter starts at 0:15, not at 0:00'
times "times out of order" '0:00 One
1:02 Three
0:15 Two
1:46 Four' 'chapters: 1:02 is followed by 0:15: the times must go up'
times "two chapters" '0:00 One
0:15 Two' 'chapters: 2 chapter(s): YouTube needs 3 or more'
times "a time that is none" '0:00 One
0:15 Two
0:62 Three
1:46 Four' 'line 16: 0:62 is not a time'
times "a time without a title" '0:00 One
0:15
1:02 Three
1:46 Four' 'line 15: the chapter at 0:15 has no title'
times "a dash alone is no title" '0:00 One
0:15 Two
1:02 –
1:46 |' 'line 16: the chapter at 1:02 has no title'
has "nor is a bar" 'NG    line 17: the chapter at 1:46 has no title'
notes "$TITLE" '0:00 🎉
0:15 2
1:02 – はじめに
1:46 | Four' 'a' 'b'
check --scenes "$P/scenes"
status "an emoji, a number, and a title after a dash are titles" 0
notes "$TITLE" '0:00 One
0:05 Two
1:02 Three' 'a' 'b'
check
expect_ng "a chapter of five seconds, without --scenes" 'chapters: the chapter at 0:00 is 5 s long'
times "minutes past 59 in a time with hours" '0:00 One
0:15 Two
1:75:00 Three' 'line 16: 1:75:00 is not a time'
scene 04 9
times "a last chapter that is too short" "$CHAPTERS" 'chapters: the chapter at 1:46 is 9 s long'
# What "chapters --video" passed, "check --video" passes: the last one runs to the end of the joined video.
printf 117.5 >"$P/joined.mp4"
check --scenes "$P/scenes" --video "$P/joined.mp4"
status "with --video it runs to the end of the joined video" 0
printf 100 >"$P/joined.mp4"
check --scenes "$P/scenes" --video "$P/joined.mp4"
status "a joined video shorter than its scenes is refused here too" 1
says "and the message says so" "is 100.00 s, shorter than its 4 scenes together"
mv "$P/scenes/03.mp4" "$P/held.mp4"
check --scenes "$P/scenes"
has "a scene that is missing is pointed at" 'LOOK  No scene 3: if the video has it'
mv "$P/held.mp4" "$P/scenes/03.mp4"
scene 04 20
notes "$TITLE" '0:00 One
0:15 Two
1:02 Three and four' 'a' 'b'
check --scenes "$P/scenes"
status "a scene may go without a chapter" 0
has "but it is pointed at" 'LOOK  chapters: 04.mp4 (1:46) has no chapter of its own'
notes "$TITLE" 'No list here. At 0:15 the customer comes in.' 'a' 'b'
check --scenes "$P/scenes"
status "a description without chapters passes" 0
has "but it is pointed at, and a time in a sentence is not a chapter" 'LOOK  description: no chapters'

echo "check: the file"
printf '## タイトル\n\n```text\nポイントの使い方\n```\n\n## 概要欄\n\n~~~\n0:00 はじめに\n~~~\n\n## タグ\n\n```text\nポイント\n```\n\n## 固定コメント\n\n```text\nTODO\n```\n' >"$P/notes.md"
check
has "Japanese headings are known" 'ok    title, "ポイントの使い方": 8 of 100'
has "a block without a language counts as text" '1 chapter(s): YouTube needs 3 or more'
has "the pinned comment is read under its Japanese heading" 'a placeholder: TODO'
printf '## Title\n\n1. **Points Wallet** (12)\n\n## Description\n\n```text\nOne.\n```\n\n```text\nTwo.\n```\n' >"$P/notes.md"
check
expect_ng "a title outside a block" 'NG    title: no ```text block under its "## " heading'
expect_ng "a description in two blocks" 'NG    description: 2 text blocks (lines 7, 11), there must be one'
printf '## Title\n\n````text\nOne\n```\nTODO\n````\n\n## Description\n\n```text\nTwo\n```\n' >"$P/notes.md"
check
has "a longer fence is closed by one as long" 'line 6: a placeholder: TODO'
printf '## Title\n\n```text\nOne\n\n## Description\n' >"$P/notes.md"
check
status "a block that is never closed is refused" 1
says "and the message says where it opens" "the block opened on line 3 is never closed"
printf '\xef\xbb\xbf## Title\r\n\r\n```text\r\nOne\r\n```\r\n\r\n## Description\r\n\r\n```text\r\nTwo\r\n```\r\n' >"$P/notes.md"
check
status "a file with a byte order mark and CRLF line ends is read" 0
has "and its line ends are not counted" 'title, "One": 3 of 100'
run check "$P/none.md"
status "a file that is not there" 1
says "a file that is not there: says why" "none.md: ENOENT"

# ---- Command line -------------------------------------------------------------------------------------------
echo "command line"
# usage NAME MESSAGE ARGS...
usage() { local name="$1" message="$2"; shift 2; run "$@"; status "$name: exit 2" 2; says "$name: says why" "$message"; }
usage "no command" "No command"
usage "an unknown command" "Unknown command: subtitles" subtitles
usage "the name of an object's method" "Unknown command: constructor" constructor
usage "too few arguments" "Wrong number of arguments for srt" srt "$P/beats" "$P/scenes"
usage "too many arguments" "Wrong number of arguments for check" check a.md b.md
usage "an option of another command" "Unknown option for check: --line" check a.md --line 42
usage "a joined video without the scenes" "--video needs --scenes" check a.md --video b.mp4
usage "an option without a value" "--video needs a value" chapters "$P/scenes" --video
usage "an option with an empty value" "--scenes needs a value" check a.md --scenes ''
usage "an option in place of a value" "--video needs a value" srt a b c.srt --video --line 42
usage "lines that are too short" "--line must be a whole number of columns, 10 or more" srt a b c.srt --line 9
usage "lines that are not a number" "--line must be a whole number" srt a b c.srt --line 42.5
says "the usage names the three commands" "node youtube.cjs check <notes.md> [--scenes <scenes dir>] [--video <joined.mp4>]"

# ---- The real ffprobe ---------------------------------------------------------------------------------------
echo "with the real ffmpeg"
PATH="$REAL_PATH"
if command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null; then
	fresh real
	for s in 01:11.5 02:10.2 03:12; do
		ffmpeg -v error -y -f lavfi -i "color=black:size=64x36:rate=30:duration=${s#*:}" -f lavfi -i "sine=frequency=220:duration=${s#*:}" -pix_fmt yuv420p "$P/scenes/${s%:*}.mp4" </dev/null
		echo "file 'scenes/${s%:*}.mp4'" >>"$P/list.txt"
	done
	ffmpeg -v error -y -f concat -safe 0 -i "$P/list.txt" -vf tpad=stop_mode=clone:stop_duration=2 -af apad=pad_dur=2 -pix_fmt yuv420p "$P/joined.mp4" </dev/null
	beats 02 '{"gap":0.15,"beats":[{"text":"In the second scene.","seconds":2.15}]}'
	srt --video "$P/joined.mp4"
	status "real clips are measured" 0
	is "the second scene starts after the first (to a frame)" "$(node -e 'const m = /^00:00:(\d\d),(\d{3}) --> 00:00:(\d\d),(\d{3})$/m.exec(process.argv[1]); const t = (a, b) => Number(a) + Number(b) / 1000; console.log(m && Math.abs(t(m[1], m[2]) - 11.5) < 0.05 && Math.abs(t(m[3], m[4]) - 13.5) < 0.05 ? "yes" : "no: " + process.argv[1])' "$SRT")" "yes"
	if grep -qE 'goes on for (1\.9|2\.0)[0-9] s after 03\.mp4' <<<"$ERR"; then ok "the two seconds the join adds are measured"; else bad "the two seconds the join adds are measured"; show "$ERR"; fi
	run chapters "$P/scenes" --video "$P/joined.mp4"
	is "the chapters of real clips" "$(cut -d' ' -f1 <<<"$OUT" | tr '\n' ' ')" "0:00 0:11 0:21 "
	printf 'not a video' >"$P/scenes/04.mp4"
	run chapters "$P/scenes"
	status "a file that is not a video is refused" 1
	says "and named" "ffprobe could not read $P/scenes/04.mp4"
else
	echo "  (skipped: no ffmpeg or ffprobe)"
fi

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
