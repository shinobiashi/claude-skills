#!/usr/bin/env bash
# Scenario tests for psi-median.py on throwaway JSON lines (no network, no browser).
# Usage: bash test-psi-median.sh [path/to/psi-median.py]
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/psi-median.py}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
# run ARGS...: stdout+stderr in $OUT, stdout alone in $STDOUT, exit status in $RC.
run() {
	STDOUT="$(python3 -I "$SCRIPT" "$@" 2>"$W/stderr")"
	RC=$?
	OUT="$STDOUT"$'\n'"$(cat "$W/stderr")"
}
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the
# writer with SIGPIPE, and a match reads as none (a check for an absent line would pass).
has() { if grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
hasnt() { if grep -qF -- "$2" <<<"$OUT"; then bad "$1 (unexpected line: $2)"; else ok "$1"; fi }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
# jq_is NAME FILTER EXPECTED: the JSON output, filtered, equals EXPECTED.
jq_is() {
	local got
	got="$(printf '%s' "$STDOUT" | python3 -I -c "import json,sys; d=json.load(sys.stdin); print(json.dumps(eval(sys.argv[1], {'d': d})))" "$2" 2>&1)"
	if [ "$got" = "$3" ]; then ok "$1"; else bad "$1 (got $got, expected $3)"; fi
}

# line N MOBILE_SCORE MOBILE_LCP DESKTOP_SCORE DESKTOP_TBT [EXTRA_JSON_FIELDS]
# capturedAt is the JSON literal in $AT (default "2026/11/24 12:00:00"): AT='null' line 1 …
DEFAULT_AT='"2026/11/24 12:00:00"'
line() {
	printf '{"reportPath":"/analysis/https-example-com/r%s","capturedAt":%s,"error":null,"mobile":{"score":%s,"fcp":1100,"lcp":%s,"tbt":60,"cls":0.001,"si":2500},"desktop":{"score":%s,"fcp":400,"lcp":1900,"tbt":%s,"cls":0.001,"si":1200}%s}\n' "$1" "${AT:-$DEFAULT_AT}" "$2" "$3" "$4" "$5" "${6:-}"
}

echo "psi-median.py"

# Three runs: the medians are the observed middle values ---------------------------------------

{
	line 1 75 10500 78 290
	line 2 73 11500 84 210
	line 3 85 4300 98 20
} >"$W/three.jsonl"

run "$W/three.jsonl"
status "three runs exit 0" 0
has "mobile row lists the runs and the median" "| モバイル | 75 | 73 | 85 | **75** |"
has "desktop row lists the runs and the median" "| デスクトップ | 78 | 84 | 98 | **84** |"
has "LCP median per form factor (metrics are independent)" "| LCP | 10.5 s | 1.9 s |"
has "TBT shown in ms" "| TBT | 60 ms | 210 ms |"
has "CLS keeps three decimals" "| CLS | 0.001 | 0.001 |"
has "median run link for mobile (run 1 scored 75)" "[1 回目](https://pagespeed.web.dev/analysis/https-example-com/r1?form_factor=mobile)"
has "median run link for desktop (run 2 scored 84)" "[2 回目](https://pagespeed.web.dev/analysis/https-example-com/r2?form_factor=desktop)"
has "spread over 10 points is flagged" "デスクトップ のスコアの幅が 20 点ある（78〜98）"
has "mobile spread of 12 is flagged too" "モバイル のスコアの幅が 12 点ある（73〜85）"

run "$W/three.jsonl" --spread 25
hasnt "--spread raises the warning threshold" "スコアの幅"
hasnt "three usable runs are not warned about as too few" "有効な計測が"
hasnt "metrics read in every run are not warned about" "回の値だけで"

run "$W/three.jsonl" --spread 12
hasnt "a spread equal to --spread is not flagged" "モバイル のスコアの幅"
has "a spread over --spread is still flagged" "デスクトップ のスコアの幅が 20 点ある"

run "$W/three.jsonl" --lang en
has "--lang en uses English labels" "| Mobile | 75 | 73 | 85 | **75** |"
has "--lang en median run label" "[Run 1](https://pagespeed.web.dev/analysis/https-example-com/r1?form_factor=mobile)"

run "$W/three.jsonl" --format json
status "--format json exit 0" 0
jq_is "json mobile median" "d['summary']['formFactors']['mobile']['median']" "75"
jq_is "json desktop tbt median" "d['summary']['formFactors']['desktop']['metrics']['tbt']" "210"
jq_is "json median run index" "d['summary']['formFactors']['desktop']['medianRun']" "2"
jq_is "json spread" "d['summary']['formFactors']['mobile']['spread']" "12"
jq_is "json lists the spread warnings" "[w.startswith(('モバイル のスコアの幅が 12 点ある（73〜85）', 'デスクトップ のスコアの幅が 20 点ある（78〜98）')) for w in d['warnings'] if 'スコアの幅' in w]" "[true, true]"
has "json prints the spread warnings to stderr" "psi-median: warning: デスクトップ のスコアの幅が 20 点ある"
run "$W/three.jsonl" --format json --spread 12
jq_is "--spread applies to json too" "[w.startswith('デスクトップ のスコアの幅が 20 点ある') for w in d['warnings'] if 'スコアの幅' in w]" "[true]"
run "$W/three.jsonl" --format json --lang en
jq_is "--lang en json spread warning" "[w for w in d['warnings'] if 'spread' in w][:1]" '["Mobile scores spread over 12 points (73-85); consider more runs or measuring again later"]'
run "$W/three.jsonl"
hasnt "markdown keeps the spread warning below the table only" "psi-median: warning: デスクトップ のスコアの幅"

# Even number of runs: the lower median, so the value was observed ----------------------------

{
	line 1 70 9000 80 100
	line 2 80 5000 90 50
} >"$W/two.jsonl"
run "$W/two.jsonl" --format json
jq_is "two runs use the lower median score" "d['summary']['formFactors']['mobile']['median']" "70"
jq_is "two runs use the lower median metric" "d['summary']['formFactors']['mobile']['metrics']['lcp']" "5000"
has "fewer than three runs is warned about" "モバイル の有効な計測が 2 回しかない"

# Duplicates, errors, missing form factors -----------------------------------------------------

{
	line 1 75 10500 78 290
	line 1 75 10500 78 290
	line 2 73 11500 84 210
	printf '{"reportPath":"/analysis/https-example-com/r9","capturedAt":null,"error":"Lighthouse returned error: NO_FCP","mobile":null,"desktop":null}\n'
	printf '{"reportPath":"/analysis/https-example-com/r4","capturedAt":null,"error":null,"mobile":{"score":60,"fcp":1,"lcp":1,"tbt":1,"cls":0,"si":1},"desktop":null}\n'
	line 3 85 4300 98 20
} >"$W/messy.jsonl"
run "$W/messy.jsonl" --format json
status "messy input still exits 0" 0
has "duplicate report is counted once, naming both runs" "2 回目は 1 回目と同じレポートなので、1 回として数えた: /analysis/https-example-com/r1"
has "error run is skipped with its message" "Lighthouse returned error: NO_FCP"
has "run without desktop is noted" "デスクトップ の結果が無いため"
jq_is "desktop median ignores the run without desktop" "d['summary']['formFactors']['desktop']['median']" "84"
jq_is "mobile keeps the run without desktop" "[s for _, s in d['summary']['formFactors']['mobile']['scores']]" "[75, 73, 60, 85]"

# A reused result: a new report path, but all twelve values equal an earlier run -----------------

{
	line 1 75 10500 78 290
	line 2 75 10500 78 290
	line 3 75 10500 79 290
	line 4 85 4300 98 20
} >"$W/reused.jsonl"
run "$W/reused.jsonl" --format json
status "reused input exits 0" 0
has "reused run is named with the run it copies" "2 回目は 1 回目と 12 個の値がすべて同じなので、PSI が結果を使い回したとみて除外した（/analysis/https-example-com/r2）"
jq_is "reused run is left out of the scores" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 3, 4]"
jq_is "a run matching on mobile only is kept" "[s for _, s in d['summary']['formFactors']['desktop']['scores']]" "[78, 79, 98]"
hasnt "a run matching on mobile only is not called reused" "3 回目は"

run "$W/reused.jsonl" --lang en
has "--lang en reused warning" "run 2 skipped: all twelve values equal run 1, so PSI likely reused that result"

{
	line 1 75 10500 78 290
	line 2 75 10500 78 290
	line 3 85 4300 98 20
} >"$W/reused-few.jsonl"
run "$W/reused-few.jsonl"
has "dropping a reused run below three runs is warned about" "モバイル の有効な計測が 2 回しかない"

# A failed attempt is run again on the same tab, so the success shares its report path.
{
	printf '{"reportPath":"/analysis/https-example-com/r1","capturedAt":null,"error":"timed out after 40s waiting for: mobile, desktop","mobile":null,"desktop":null}\n'
	line 1 75 10500 78 290
	line 2 73 11500 84 210
	line 3 85 4300 98 20
} >"$W/retry.jsonl"
run "$W/retry.jsonl" --format json
hasnt "an error row does not make the retried success a duplicate" "同じレポート"
jq_is "the retried success is counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[2, 3, 4]"

# The values and capture times of a real reuse (2026-11-26): the second row came back 42 s after the
# first with a new report path; the others were measured after a pause.
{
	printf '{"reportPath":"/analysis/https-example-com/real1","capturedAt":"2026/11/26 12:12:00","error":null,"mobile":{"score":74,"fcp":1200,"lcp":10700,"tbt":100,"cls":0.001,"si":2800},"desktop":{"score":98,"fcp":400,"lcp":1200,"tbt":30,"cls":0.001,"si":600}}\n'
	printf '{"reportPath":"/analysis/https-example-com/real2","capturedAt":"2026/11/26 12:12:42","error":null,"mobile":{"score":74,"fcp":1200,"lcp":10700,"tbt":100,"cls":0.001,"si":2800},"desktop":{"score":98,"fcp":400,"lcp":1200,"tbt":30,"cls":0.001,"si":600}}\n'
	printf '{"reportPath":"/analysis/https-example-com/real3","capturedAt":"2026/11/26 12:14:51","error":null,"mobile":{"score":83,"fcp":1100,"lcp":4700,"tbt":90,"cls":0.001,"si":1500},"desktop":{"score":98,"fcp":300,"lcp":1200,"tbt":50,"cls":0.001,"si":600}}\n'
	printf '{"reportPath":"/analysis/https-example-com/real4","capturedAt":"2026/11/26 12:16:13","error":null,"mobile":{"score":85,"fcp":1100,"lcp":4300,"tbt":50,"cls":0.001,"si":1500},"desktop":{"score":99,"fcp":300,"lcp":800,"tbt":90,"cls":0.001,"si":600}}\n'
} >"$W/real.jsonl"
run "$W/real.jsonl" --format json
has "a reuse captured 42 s later is left out" "2 回目は 1 回目と 12 個の値がすべて同じなので、PSI が結果を使い回したとみて除外した"
jq_is "real reuse: only the reused row is left out" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 3, 4]"
jq_is "real reuse: medians as if excluded by hand" "[d['summary']['formFactors'][ff]['median'] for ff in ('mobile', 'desktop')]" "[83, 98]"

# A fast, stable site: equal rounded values captured after the documented pause are independent runs.
{
	AT='"2026/11/24 12:00:00"' line 1 75 10500 78 290
	AT='"2026/11/24 12:01:30"' line 2 75 10500 78 290
	AT='"2026/11/24 12:03:00"' line 3 75 10500 78 290
} >"$W/stable.jsonl"
run "$W/stable.jsonl" --format json
hasnt "equal values captured apart are not called reused" "使い回した"
jq_is "equal values captured apart are all counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2, 3]"
has "equal values captured apart are warned about" "2 回目は 1 回目と 12 個の値がすべて同じだが、計測日時が離れている（2026/11/24 12:00:00 / 2026/11/24 12:01:30）ので別の計測として数えた"
has "the next equal run is compared with the latest kept one" "3 回目は 2 回目と 12 個の値がすべて同じだが"
hasnt "three runs left after equal values are not too few" "有効な計測が"

run "$W/stable.jsonl" --lang en
has "--lang en equal-values warning" "run 2 has all twelve values equal to run 1 but was captured apart from it"

# The threshold: 60 s apart is independent, 59 s (single-digit hour as PSI prints it) is reuse.
{
	AT='"2026/11/24 12:00:00"' line 1 75 10500 78 290
	AT='"2026/11/24 12:01:00"' line 2 75 10500 78 290
} >"$W/at60.jsonl"
run "$W/at60.jsonl" --format json
jq_is "equal values 60 s apart are counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2]"
{
	AT='"2026/11/27 6:40:32"' line 1 75 10500 78 290
	AT='"2026/11/27 6:41:31"' line 2 75 10500 78 290
} >"$W/at59.jsonl"
run "$W/at59.jsonl" --format json
jq_is "equal values 59 s apart are a reuse" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"

# Compared with the latest kept run that has the values: 30 s after run 2 (but 120 s after run 1).
{
	AT='"2026/11/24 12:00:00"' line 1 75 10500 78 290
	AT='"2026/11/24 12:01:30"' line 2 75 10500 78 290
	AT='"2026/11/24 12:02:00"' line 3 75 10500 78 290
} >"$W/latest.jsonl"
run "$W/latest.jsonl" --format json
has "a reuse of the latest equal run is named with it" "3 回目は 2 回目と 12 個の値がすべて同じなので"
jq_is "a reuse of the latest equal run is left out" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2]"

# Rows out of time order (a later row captured earlier): the distance counts, not its sign.
{
	AT='"2026/11/24 12:05:00"' line 1 75 10500 78 290
	AT='"2026/11/24 12:00:00"' line 2 75 10500 78 290
} >"$W/reversed.jsonl"
run "$W/reversed.jsonl" --format json
jq_is "equal values captured 5 min earlier than the row before are counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2]"
has "a row captured earlier is warned about as equal values" "2 回目は 1 回目と 12 個の値がすべて同じだが、計測日時が離れている（2026/11/24 12:05:00 / 2026/11/24 12:00:00）"
{
	AT='"2026/11/24 12:00:30"' line 1 75 10500 78 290
	AT='"2026/11/24 12:00:00"' line 2 75 10500 78 290
} >"$W/reversed-close.jsonl"
run "$W/reversed-close.jsonl" --format json
jq_is "equal values captured 30 s earlier than the row before are a reuse" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"
{
	AT='"2026/11/24 12:01:00"' line 1 75 10500 78 290
	AT='"2026/11/24 12:00:00"' line 2 75 10500 78 290
} >"$W/reversed60.jsonl"
run "$W/reversed60.jsonl" --format json
jq_is "equal values captured 60 s earlier than the row before are counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2]"

# A missing capture time cannot rule reuse out.
{
	line 1 75 10500 78 290
	AT='null' line 2 75 10500 78 290
} >"$W/at-null.jsonl"
run "$W/at-null.jsonl" --format json
jq_is "equal values without a capture time are a reuse" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"
has "a missing capture time is named in the warning" "2 回目は 1 回目と 12 個の値がすべて同じで、計測日時（2026/11/24 12:00:00 / -）からは 60 秒以上離れていると確かめられないので、PSI が結果を使い回したとみて除外した（/analysis/https-example-com/r2）"
hasnt "a missing capture time is not called apart" "計測日時が離れている"

# Lighthouse's "Captured at" (what the English UI gave before 2026-12-15) is read to the minute:
# the same minute is a reuse, two minutes apart are at least 61 s apart.
{
	AT='"Captured at Nov 24, 2026, 12:00 PM GMT+9"' line 1 75 10500 78 290
	AT='"Captured at Nov 24, 2026, 12:00 PM GMT+9"' line 2 75 10500 78 290
	AT='"Captured at Nov 24, 2026, 12:02 PM GMT+9"' line 3 75 10500 78 290
} >"$W/at-text.jsonl"
run "$W/at-text.jsonl" --format json
jq_is "minute capture times: the same minute is a reuse, two minutes apart are counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 3]"
has "the same minute is called a reuse" "2 回目は 1 回目と 12 個の値がすべて同じなので、PSI が結果を使い回したとみて除外した"
has "two minutes apart are called apart" "3 回目は 1 回目と 12 個の値がすべて同じだが、計測日時が離れている"

# One minute apart can be 1 s or 119 s: not shown to be 60 s apart, so left out, and not called apart.
{
	AT='"Captured at Nov 24, 2026, 12:00 PM GMT+9"' line 1 75 10500 78 290
	AT='"Captured at Nov 24, 2026, 12:01 PM GMT+9"' line 2 75 10500 78 290
} >"$W/at-minute.jsonl"
run "$W/at-minute.jsonl" --format json
jq_is "one minute apart to the minute is left out" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"
has "one minute apart says the times cannot show it" "2 回目は 1 回目と 12 個の値がすべて同じで、計測日時（Captured at Nov 24, 2026, 12:00 PM GMT+9 / Captured at Nov 24, 2026, 12:01 PM GMT+9）からは 60 秒以上離れていると確かめられない"
hasnt "one minute apart is not called apart" "計測日時が離れている"
run "$W/at-minute.jsonl" --lang en
has "--lang en unsure warning" "run 2 skipped: all twelve values equal run 1, and the capture times (Captured at Nov 24, 2026, 12:00 PM GMT+9 / Captured at Nov 24, 2026, 12:01 PM GMT+9) do not show the runs were 60 seconds or more apart"

# The Japanese form without seconds is read to the minute as well.
{
	AT='"2026/11/24 12:00"' line 1 75 10500 78 290
	AT='"2026/11/24 12:01"' line 2 75 10500 78 290
	AT='"2026/11/24 12:03"' line 3 75 10500 78 290
} >"$W/at-ja-minute.jsonl"
run "$W/at-ja-minute.jsonl" --format json
jq_is "Japanese minutes: one minute apart is left out, two are counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 3]"

# Capture times that cannot be read at all cannot show the distance either.
{
	AT='"sometime"' line 1 75 10500 78 290
	AT='"much later"' line 2 75 10500 78 290
} >"$W/at-unreadable.jsonl"
run "$W/at-unreadable.jsonl" --format json
jq_is "unreadable capture times are left out" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"
hasnt "unreadable capture times are not called apart" "計測日時が離れている"

# PSI's own "Report from" line (English UI) is read to the second, on a 12-hour clock: 11:59:30 AM
# and 12:00:20 PM are 50 s apart (a reuse), 12:01:30 PM is 2 min after run 1, and 1:00:20 PM is
# 40 s after 12:59:40 PM (a reuse; 11 hours apart if PM were not read).
{
	AT='"Report from Nov 24, 2026, 11:59:30 AM"' line 1 75 10500 78 290
	AT='"Report from Nov 24, 2026, 12:00:20 PM"' line 2 75 10500 78 290
	AT='"Report from Nov 24, 2026, 12:01:30 PM"' line 3 75 10500 78 290
	AT='"Report from Nov 24, 2026, 12:59:40 PM"' line 4 75 10500 78 290
	AT='"Report from Nov 24, 2026, 1:00:20 PM"' line 5 75 10500 78 290
} >"$W/at-en.jsonl"
run "$W/at-en.jsonl" --format json
jq_is "English seconds: 50 s across noon and 40 s across 1 PM are reuses" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 3, 4]"
has "English seconds: the reuse is named" "2 回目は 1 回目と 12 個の値がすべて同じなので、PSI が結果を使い回したとみて除外した"
has "English seconds: 70 s apart is called apart" "3 回目は 1 回目と 12 個の値がすべて同じだが、計測日時が離れている"

# Midnight on a 12-hour clock: 11:59:50 PM and 12:00:30 AM the next day are 40 s apart.
{
	AT='"Report from Dec 15, 2026, 11:59:50 PM"' line 1 75 10500 78 290
	AT='"Report from Dec 16, 2026, 12:00:30 AM"' line 2 75 10500 78 290
} >"$W/at-midnight.jsonl"
run "$W/at-midnight.jsonl" --format json
jq_is "12:00:30 AM is 40 s after 11:59:50 PM the day before (a reuse)" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"
has "12 AM is read, so the warning says reused, not unsure" "2 回目は 1 回目と 12 個の値がすべて同じなので、PSI が結果を使い回したとみて除外した"

# One time to the minute, the other to the second: 12:00 PM (12:00:00 to 12:00:59) and 12:01:00 PM
# are 1 to 60 s apart, so the minute's width counts.
{
	AT='"Captured at Nov 24, 2026, 12:00 PM GMT+9"' line 1 75 10500 78 290
	AT='"Report from Nov 24, 2026, 12:01:00 PM"' line 2 75 10500 78 290
} >"$W/at-mixed.jsonl"
run "$W/at-mixed.jsonl" --format json
jq_is "a minute and a second 60 s apart as shown are left out" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"
# The same in the other order: the time to the second first, the minute (12:00:00 to 12:00:59) after it.
{
	AT='"Report from Nov 24, 2026, 12:01:00 PM"' line 1 75 10500 78 290
	AT='"Captured at Nov 24, 2026, 12:00 PM GMT+9"' line 2 75 10500 78 290
} >"$W/at-mixed-rev.jsonl"
run "$W/at-mixed-rev.jsonl" --format json
jq_is "a second then a minute 60 s apart as shown are left out" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"
run "$W/at-mixed.jsonl"
has "a minute and a second: the times cannot show it" "2 回目は 1 回目と 12 個の値がすべて同じで、計測日時（Captured at Nov 24, 2026, 12:00 PM GMT+9 / Report from Nov 24, 2026, 12:01:00 PM）からは 60 秒以上離れていると確かめられない"
run "$W/at-mixed-rev.jsonl"
has "a second then a minute: the times cannot show it" "2 回目は 1 回目と 12 個の値がすべて同じで、計測日時（Report from Nov 24, 2026, 12:01:00 PM / Captured at Nov 24, 2026, 12:00 PM GMT+9）からは 60 秒以上離れていると確かめられない"

# The direction counts: a minute is the time shown or up to 59 s later, never earlier. 12:00:00 PM and
# 12:01 PM (12:01:00 to 12:01:59) are 60 to 119 s apart, in either row order.
{
	AT='"Report from Nov 24, 2026, 12:00:00 PM"' line 1 75 10500 78 290
	AT='"Captured at Nov 24, 2026, 12:01 PM GMT+9"' line 2 75 10500 78 290
} >"$W/at-mixed-apart.jsonl"
run "$W/at-mixed-apart.jsonl" --format json
jq_is "a second, then a minute that starts 60 s later, are counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2]"
has "a second, then a minute that starts 60 s later, are called apart" "2 回目は 1 回目と 12 個の値がすべて同じだが、計測日時が離れている（Report from Nov 24, 2026, 12:00:00 PM / Captured at Nov 24, 2026, 12:01 PM GMT+9）"
{
	AT='"Captured at Nov 24, 2026, 12:01 PM GMT+9"' line 1 75 10500 78 290
	AT='"Report from Nov 24, 2026, 12:00:00 PM"' line 2 75 10500 78 290
} >"$W/at-mixed-apart-rev.jsonl"
run "$W/at-mixed-apart-rev.jsonl" --format json
jq_is "a minute, then a second 60 s before it starts, are counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2]"
# One second less: 12:00:01 PM and 12:01 PM can be 59 s apart.
{
	AT='"Report from Nov 24, 2026, 12:00:01 PM"' line 1 75 10500 78 290
	AT='"Captured at Nov 24, 2026, 12:01 PM GMT+9"' line 2 75 10500 78 290
} >"$W/at-mixed-59.jsonl"
run "$W/at-mixed-59.jsonl" --format json
jq_is "a second, then a minute that starts 59 s later, are left out" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"
has "a second, then a minute that starts 59 s later: the times cannot show it" "からは 60 秒以上離れていると確かめられない"

# The end of the minute: 12:00 PM is 12:00:59 at the latest, so 12:01:59 PM is at least 60 s after it,
# and 12:01:58 PM can be 59 s after it.
{
	AT='"Captured at Nov 24, 2026, 12:00 PM GMT+9"' line 1 75 10500 78 290
	AT='"Report from Nov 24, 2026, 12:01:59 PM"' line 2 75 10500 78 290
} >"$W/at-mixed-end.jsonl"
run "$W/at-mixed-end.jsonl" --format json
jq_is "a minute, then a second 60 s after its last second, are counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2]"
{
	AT='"Captured at Nov 24, 2026, 12:00 PM GMT+9"' line 1 75 10500 78 290
	AT='"Report from Nov 24, 2026, 12:01:58 PM"' line 2 75 10500 78 290
} >"$W/at-mixed-end59.jsonl"
run "$W/at-mixed-end59.jsonl" --format json
jq_is "a minute, then a second 59 s after its last second, are left out" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"
has "a minute, then a second 59 s after its last second: the times cannot show it" "からは 60 秒以上離れていると確かめられない"

# A time to the second inside the other's minute is at most 59 s from it: a reuse, in either row order.
{
	AT='"Captured at Nov 24, 2026, 12:00 PM GMT+9"' line 1 75 10500 78 290
	AT='"Report from Nov 24, 2026, 12:00:59 PM"' line 2 75 10500 78 290
} >"$W/at-mixed-inside.jsonl"
run "$W/at-mixed-inside.jsonl" --format json
jq_is "a minute, then a second inside it, are a reuse" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"
has "a minute, then a second inside it, are called a reuse" "2 回目は 1 回目と 12 個の値がすべて同じなので、PSI が結果を使い回したとみて除外した"
{
	AT='"Report from Nov 24, 2026, 12:00:59 PM"' line 1 75 10500 78 290
	AT='"Captured at Nov 24, 2026, 12:00 PM GMT+9"' line 2 75 10500 78 290
} >"$W/at-mixed-inside-rev.jsonl"
run "$W/at-mixed-inside-rev.jsonl" --format json
jq_is "a second, then the minute it is in, are a reuse" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"
has "a second, then the minute it is in, are called a reuse" "2 回目は 1 回目と 12 個の値がすべて同じなので、PSI が結果を使い回したとみて除外した"

# A month name that is not one cannot be read (and is not taken for another month).
{
	AT='"Report from Foo 24, 2026, 12:00:00 PM"' line 1 75 10500 78 290
	AT='"Report from Foo 24, 2026, 12:05:00 PM"' line 2 75 10500 78 290
} >"$W/at-month.jsonl"
run "$W/at-month.jsonl" --format json
jq_is "an unknown month is unreadable" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"

# Lighthouse's line in the Japanese UI (what extract-report.js returns without PSI's line) is read to the minute.
{
	AT='"Captured at 2026年11月24日 12:00 JST"' line 1 75 10500 78 290
	AT='"Captured at 2026年11月24日 12:01 JST"' line 2 75 10500 78 290
	AT='"Captured at 2026年11月24日 12:03 JST"' line 3 75 10500 78 290
} >"$W/at-ja-lighthouse.jsonl"
run "$W/at-ja-lighthouse.jsonl" --format json
jq_is "Japanese Captured at: one minute apart is left out, two are counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 3]"

# Chrome may put a narrow no-break space (U+202F) before AM/PM.
NNBSP="$(printf '\342\200\257')"
{
	AT="\"Report from Nov 24, 2026, 11:59:00${NNBSP}AM\"" line 1 75 10500 78 290
	AT="\"Report from Nov 24, 2026, 12:00:01${NNBSP}PM\"" line 2 75 10500 78 290
} >"$W/at-nnbsp.jsonl"
if grep -q "$NNBSP" "$W/at-nnbsp.jsonl"; then ok "the U+202F fixture holds the character"; else bad "the U+202F fixture holds the character"; fi
run "$W/at-nnbsp.jsonl" --format json
jq_is "a narrow no-break space before AM/PM is read (61 s apart)" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2]"

# The English rows of 2026-12-15 (example.com, hl=en): runs 3 and 5 equal run 1 in all twelve values and
# are 69 s apart. Run 4 is a forced time-out on run 5's tab. With PSI's "Report from" line all are kept;
# with Lighthouse's "Captured at" (11:54 / 11:55) run 5 could not be told from a reuse.
en_row() {
	printf '{"reportPath":"/analysis/https-example-com/%s","capturedAt":"%s","error":null,"mobile":{"score":100,"fcp":%s,"lcp":900,"tbt":0,"cls":0,"si":%s},"desktop":{"score":100,"fcp":%s,"lcp":%s,"tbt":0,"cls":0,"si":%s}}\n' "$1" "$2" "$3" "$3" "$4" "$4" "$4"
}
en_rows() {
	en_row tfatxc "$1 11:52$2 AM$3" 900 200
	en_row ec96gx "$1 11:53$4 AM$3" 800 300
	en_row mxjwrp "$1 11:54$5 AM$3" 900 200
	printf '{"reportPath":"/analysis/https-example-com/1406pu","capturedAt":null,"error":"timed out after 1s waiting for: mobile, desktop","mobile":null,"desktop":null}\n'
	en_row 1406pu "$1 11:55$6 AM$3" 900 200
	en_row gdlti0 "$1 11:57$7 AM$3" 900 300
}
en_rows "Report from Dec 15, 2026," ":16" "" ":49" ":42" ":51" ":16" >"$W/real-en.jsonl"
run "$W/real-en.jsonl" --format json
jq_is "real English rows: every run is kept" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2, 3, 5, 6]"
has "real English rows: run 5 is warned about as equal to run 3" "5 回目は 3 回目と 12 個の値がすべて同じだが、計測日時が離れている（Report from Dec 15, 2026, 11:54:42 AM / Report from Dec 15, 2026, 11:55:51 AM）"
en_rows "Captured at Dec 15, 2026," "" " GMT+9" "" "" "" "" >"$W/real-en-minutes.jsonl"
run "$W/real-en-minutes.jsonl" --format json
jq_is "the same rows read to the minute leave run 5 out" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2, 3, 6]"

# Metrics that could not be read (null) are not twelve equal values.
{
	printf '{"reportPath":"/analysis/https-example-com/n1","capturedAt":"2026/11/24 12:00:00","error":null,"mobile":{"score":75,"fcp":null,"lcp":null,"tbt":null,"cls":null,"si":null},"desktop":{"score":90,"fcp":null,"lcp":null,"tbt":null,"cls":null,"si":null}}\n'
	printf '{"reportPath":"/analysis/https-example-com/n2","capturedAt":"2026/11/24 12:00:00","error":null,"mobile":{"score":75,"fcp":null,"lcp":null,"tbt":null,"cls":null,"si":null},"desktop":{"score":90,"fcp":null,"lcp":null,"tbt":null,"cls":null,"si":null}}\n'
} >"$W/nulls.jsonl"
run "$W/nulls.jsonl" --format json
hasnt "runs with unread metrics are never called reused" "使い回した"
jq_is "runs with unread metrics are both counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2]"

# Two runs with only mobile, both 75 with the same five metrics: six equal values are not proof.
{
	printf '{"reportPath":"/analysis/https-example-com/r5","capturedAt":null,"error":null,"mobile":{"score":75,"fcp":1100,"lcp":10500,"tbt":60,"cls":0.001,"si":2500},"desktop":null}\n'
	printf '{"reportPath":"/analysis/https-example-com/r6","capturedAt":null,"error":null,"mobile":{"score":75,"fcp":1100,"lcp":10500,"tbt":60,"cls":0.001,"si":2500},"desktop":null}\n'
} >"$W/half.jsonl"
run "$W/half.jsonl" --format json
hasnt "runs with one form factor are never called reused" "使い回した"
jq_is "runs with one form factor keep their equal mobile values" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 2]"

# A metric that could not be read in one run: its median comes from fewer runs, which is warned about.
{
	line 1 75 10500 78 290
	printf '{"reportPath":"/analysis/https-example-com/r2","capturedAt":"2026/11/24 12:02:00","error":null,"mobile":{"score":73,"fcp":1100,"lcp":null,"tbt":60,"cls":0.001,"si":2500},"desktop":{"score":84,"fcp":400,"lcp":1900,"tbt":210,"cls":0.001,"si":1200}}\n'
	line 3 85 4300 98 20
} >"$W/unread.jsonl"
run "$W/unread.jsonl" --format json
has "a metric read in fewer runs is warned about" "モバイル の LCP は 3 回のうち 2 回の値だけで中央値を出した"
hasnt "the other form factor's LCP is not warned about" "デスクトップ の LCP は"
jq_is "the median of a metric read in fewer runs" "d['summary']['formFactors']['mobile']['metrics']['lcp']" "4300"
jq_is "json counts the runs behind each metric" "d['summary']['formFactors']['mobile']['metricRuns']" '{"lcp": 2, "fcp": 3, "tbt": 3, "cls": 3, "si": 3}'
run "$W/unread.jsonl" --lang en
has "--lang en metric read in fewer runs" "Mobile LCP median is from 2 of 3 runs"

# Blank lines and comments are ignored ---------------------------------------------------------

{
	echo "# measured after PR #7"
	echo
	line 1 75 10500 78 290
} >"$W/comments.jsonl"
run "$W/comments.jsonl"
status "comments and blank lines are ignored" 0

# Baseline comparison -------------------------------------------------------------------------

{
	line 1 62 89800 57 280
	line 2 60 90000 55 300
	line 3 64 88000 59 260
} >"$W/before.jsonl"
run "$W/three.jsonl" --baseline "$W/before.jsonl"
status "baseline exit 0" 0
has "baseline columns in the score table" "|  | 1 回目 | 2 回目 | 3 回目 | 中央値 | 基準 | 差 |"
has "mobile change against the baseline" "| モバイル | 75 | 73 | 85 | **75** | 62 | +13 |"
has "desktop change against the baseline" "| デスクトップ | 78 | 84 | 98 | **84** | 57 | +27 |"
has "metric cell shows before and change" "10.5 s（89.8 s → -79.3 s）"

# A baseline with a failed run and a higher CLS: its warnings are prefixed, CLS change keeps its sign.
{
	printf '{"reportPath":"/analysis/https-example-com/b1","capturedAt":"2026/11/20 10:00:00","error":null,"mobile":{"score":62,"fcp":1100,"lcp":9000,"tbt":90,"cls":0.120,"si":2500},"desktop":{"score":57,"fcp":400,"lcp":1900,"tbt":300,"cls":0.050,"si":1200}}\n'
	printf '{"reportPath":"/analysis/https-example-com/b2","capturedAt":"2026/11/20 10:02:00","error":null,"mobile":{"score":60,"fcp":1100,"lcp":9000,"tbt":90,"cls":0.120,"si":2500},"desktop":{"score":55,"fcp":400,"lcp":1900,"tbt":300,"cls":0.050,"si":1200}}\n'
	printf '{"reportPath":"/analysis/https-example-com/b3","capturedAt":null,"error":"Lighthouse returned error: NO_FCP","mobile":null,"desktop":null}\n'
	printf '{"reportPath":"/analysis/https-example-com/b4","capturedAt":"2026/11/20 10:04:00","error":null,"mobile":{"score":64,"fcp":1100,"lcp":9000,"tbt":90,"cls":0.120,"si":2500},"desktop":{"score":59,"fcp":400,"lcp":1900,"tbt":300,"cls":0.050,"si":1200}}\n'
} >"$W/before-cls.jsonl"
run "$W/three.jsonl" --baseline "$W/before-cls.jsonl"
status "baseline with a failed run exit 0" 0
has "baseline warnings are prefixed" "psi-median: warning: baseline: 3 回目はエラーのため除外した: Lighthouse returned error: NO_FCP"
has "CLS improvement is negative" "| CLS | 0.001（0.120 → -0.119） | 0.001（0.050 → -0.049） |"
has "TBT change in ms" "| TBT | 60 ms（90 ms → -30 ms） | 210 ms（300 ms → -90 ms） |"

# The change is taken between the two values as the table shows them, so the three numbers of a cell
# agree. 850 ms and 790 ms are both shown as 0.8 s: the change is +0.0 s, not the -0.1 s of the
# unrounded values. Mobile has pairs that are shown the same; desktop has ties (950 ms is shown as
# 0.9 s, 60.5 ms as 60 ms and 61.5 ms as 62 ms), where rounding another way would disagree again.
{
	printf '{"reportPath":"/analysis/https-example-com/s1","capturedAt":"2026/11/24 12:00:00","error":null,"mobile":{"score":75,"fcp":790,"lcp":790,"tbt":59.6,"cls":0.0006,"si":790},"desktop":{"score":84,"fcp":1051,"lcp":1900,"tbt":61.5,"cls":0.0026,"si":1051}}\n'
} >"$W/shown-after.jsonl"
{
	printf '{"reportPath":"/analysis/https-example-com/s0","capturedAt":"2026/11/20 12:00:00","error":null,"mobile":{"score":75,"fcp":850,"lcp":850,"tbt":60.4,"cls":0.0014,"si":850},"desktop":{"score":84,"fcp":950,"lcp":1900,"tbt":60.5,"cls":0.0015,"si":950}}\n'
} >"$W/shown-before.jsonl"
run "$W/shown-after.jsonl" --baseline "$W/shown-before.jsonl"
status "changes between shown values exit 0" 0
has "an LCP shown the same before and after changes by +0.0 s" "| LCP | 0.8 s（0.8 s → +0.0 s） | 1.9 s（1.9 s → +0.0 s） |"
has "FCP: shown the same, and 0.9 s to 1.1 s is +0.2 s" "| FCP | 0.8 s（0.8 s → +0.0 s） | 1.1 s（0.9 s → +0.2 s） |"
has "Speed Index likewise" "| Speed Index | 0.8 s（0.8 s → +0.0 s） | 1.1 s（0.9 s → +0.2 s） |"
has "TBT: shown the same, and 60 ms to 62 ms is +2 ms" "| TBT | 60 ms（60 ms → +0 ms） | 62 ms（60 ms → +2 ms） |"
has "CLS: shown the same, and 0.002 to 0.003 is +0.001" "| CLS | 0.001（0.001 → +0.000） | 0.003（0.002 → +0.001） |"
run "$W/shown-after.jsonl" --baseline "$W/shown-before.jsonl" --lang en
has "--lang en change between shown values" "| LCP | 0.8 s (0.8 s, +0.0 s) | 1.9 s (1.9 s, +0.0 s) |"
# The other way round the changes are negative, and still those of the shown values.
run "$W/shown-before.jsonl" --baseline "$W/shown-after.jsonl"
has "0.9 s after 1.1 s is -0.2 s" "| FCP | 0.8 s（0.8 s → +0.0 s） | 0.9 s（1.1 s → -0.2 s） |"
has "60 ms after 62 ms is -2 ms" "| TBT | 60 ms（60 ms → +0 ms） | 60 ms（62 ms → -2 ms） |"
has "0.002 after 0.003 is -0.001" "| CLS | 0.001（0.001 → +0.000） | 0.002（0.003 → -0.001） |"

# A value below zero cannot come from PSI. A hand-written one that rounds to zero is shown as zero,
# and its change as +0.0 s / +0.000, not as -0.0 s / -0.000.
{
	printf '{"reportPath":"/analysis/https-example-com/n1","capturedAt":"2026/11/24 12:00:00","error":null,"mobile":{"score":75,"fcp":1100,"lcp":-40,"tbt":-0.4,"cls":-0.0004,"si":2500},"desktop":{"score":84,"fcp":400,"lcp":1900,"tbt":210,"cls":0.001,"si":1200}}\n'
} >"$W/below-after.jsonl"
{
	printf '{"reportPath":"/analysis/https-example-com/n0","capturedAt":"2026/11/20 12:00:00","error":null,"mobile":{"score":75,"fcp":1100,"lcp":40,"tbt":0.4,"cls":0.0004,"si":2500},"desktop":{"score":84,"fcp":400,"lcp":1900,"tbt":210,"cls":0.001,"si":1200}}\n'
} >"$W/below-before.jsonl"
run "$W/below-after.jsonl" --baseline "$W/below-before.jsonl"
has "an LCP of -40 ms is shown as 0.0 s, changed by +0.0 s" "| LCP | 0.0 s（0.0 s → +0.0 s） |"
has "a CLS of -0.0004 is shown as 0.000, changed by +0.000" "| CLS | 0.000（0.000 → +0.000） |"
has "a TBT of -0.4 ms is shown as 0 ms, changed by +0 ms" "| TBT | 0 ms（0 ms → +0 ms） |"
hasnt "no negative zero for a value below zero" "-0."

# An LCP 40 ms faster and a CLS 0.0004 lower are shown the same before and after, so they change by
# +0.0 s / +0.000, never -0.0 / -0.000.
{
	printf '{"reportPath":"/analysis/https-example-com/z1","capturedAt":"2026/11/24 12:00:00","error":null,"mobile":{"score":75,"fcp":1100,"lcp":10500,"tbt":60,"cls":0.001,"si":2500},"desktop":{"score":84,"fcp":400,"lcp":1900,"tbt":210,"cls":0.001,"si":1200}}\n'
} >"$W/zero-after.jsonl"
{
	printf '{"reportPath":"/analysis/https-example-com/z0","capturedAt":"2026/11/20 12:00:00","error":null,"mobile":{"score":75,"fcp":1100,"lcp":10540,"tbt":60.4,"cls":0.0014,"si":2500},"desktop":{"score":84,"fcp":400,"lcp":1900,"tbt":210,"cls":0.001,"si":1200}}\n'
} >"$W/zero-before.jsonl"
run "$W/zero-after.jsonl" --baseline "$W/zero-before.jsonl"
status "changes rounding to zero exit 0" 0
has "an LCP 40 ms faster shows +0.0 s" "| LCP | 10.5 s（10.5 s → +0.0 s） |"
has "a CLS 0.0004 lower shows +0.000" "| CLS | 0.001（0.001 → +0.000） |"
hasnt "no negative zero anywhere" "→ -0"
# These two never had a negative zero to lose (a whole number is not printed as "-0") and passed
# before PR #64 as well: they pin the plus sign of a zero change.
has "a TBT 0.4 ms lower shows +0 ms" "| TBT | 60 ms（60 ms → +0 ms） |"
has "an equal score shows +0" "| モバイル | 75 | **75** | 75 | +0 |"

# Scores that are not integers (hand-written rows) are compared without a Traceback.
{
	printf '{"reportPath":"/analysis/https-example-com/f1","capturedAt":"2026/11/24 12:00:00","error":null,"mobile":{"score":75.0,"fcp":1100,"lcp":10500,"tbt":60,"cls":0.001,"si":2500},"desktop":{"score":84.5,"fcp":400,"lcp":1900,"tbt":210,"cls":0.001,"si":1200}}\n'
} >"$W/float.jsonl"
run "$W/float.jsonl" --baseline "$W/before.jsonl"
status "float scores with a baseline exit 0" 0
hasnt "float scores with a baseline do not raise" "Traceback"
has "a whole float score change is shown as points" "| モバイル | 75.0 | **75.0** | 62 | +13 |"
has "a fractional score change keeps one decimal" "| デスクトップ | 84.5 | **84.5** | 57 | +27.5 |"

# A fractional score change that rounds to zero is +0.0 from either side: 84.54 -> 84.5 is -0.04,
# which Python prints as -0.0. A real fractional drop keeps its minus.
{
	printf '{"reportPath":"/analysis/https-example-com/f0","capturedAt":"2026/11/20 12:00:00","error":null,"mobile":{"score":74.96,"fcp":1100,"lcp":10500,"tbt":60,"cls":0.001,"si":2500},"desktop":{"score":84.54,"fcp":400,"lcp":1900,"tbt":210,"cls":0.001,"si":1200}}\n'
} >"$W/float-before.jsonl"
run "$W/float.jsonl" --baseline "$W/float-before.jsonl"
has "a score 0.04 lower shows +0.0, not -0.0" "| デスクトップ | 84.5 | **84.5** | 84.54 | +0.0 |"
has "a score 0.04 higher shows +0.0" "| モバイル | 75.0 | **75.0** | 74.96 | +0.0 |"
{
	printf '{"reportPath":"/analysis/https-example-com/f2","capturedAt":"2026/11/20 12:00:00","error":null,"mobile":{"score":76.5,"fcp":1100,"lcp":10500,"tbt":60,"cls":0.001,"si":2500},"desktop":{"score":85.0,"fcp":400,"lcp":1900,"tbt":210,"cls":0.001,"si":1200}}\n'
} >"$W/float-higher.jsonl"
run "$W/float.jsonl" --baseline "$W/float-higher.jsonl"
has "a fractional score drop keeps its minus" "| デスクトップ | 84.5 | **84.5** | 85.0 | -0.5 |"
has "a larger fractional score drop keeps its minus" "| モバイル | 75.0 | **75.0** | 76.5 | -1.5 |"

# A baseline with no usable run is an input error, like the measured runs.
printf '# nothing yet\n' >"$W/base-empty.jsonl"
run "$W/three.jsonl" --baseline "$W/base-empty.jsonl"
status "an empty baseline exits 1" 1
has "an empty baseline says so" "psi-median: baseline: no usable run"
hasnt "an empty baseline prints no table" "| モバイル |"
printf '{"reportPath":"/analysis/https-example-com/e1","capturedAt":null,"error":"timed out after 40s waiting for: mobile, desktop","mobile":null,"desktop":null}\n' >"$W/base-allerr.jsonl"
run "$W/three.jsonl" --baseline "$W/base-allerr.jsonl" --format json
status "a baseline of failed runs exits 1" 1
has "a baseline of failed runs names the error" "psi-median: warning: baseline: 1 回目はエラーのため除外した: timed out after 40s"
has "a baseline of failed runs says no usable run" "psi-median: baseline: no usable run"
printf '{"reportPath":"/analysis/https-example-com/m1","capturedAt":null,"error":null,"mobile":{"score":60,"fcp":1100,"lcp":9000,"tbt":90,"cls":0.001,"si":2500},"desktop":null}\n' >"$W/base-mobile.jsonl"
run "$W/three.jsonl" --baseline "$W/base-mobile.jsonl"
status "a baseline with mobile only still exits 0" 0
has "a baseline with mobile only compares mobile" "| モバイル | 75 | 73 | 85 | **75** | 60 | +15 |"
has "a baseline with mobile only leaves desktop blank" "| デスクトップ | 78 | 84 | 98 | **84** | - |  |"

# Errors --------------------------------------------------------------------------------------

printf '{"reportPath":"x","error":null,\n' >"$W/broken.jsonl"
run "$W/broken.jsonl"
status "malformed JSON exits 1" 1
has "malformed JSON names the line" "broken.jsonl:1: not valid JSON"

printf '[1, 2]\n' >"$W/array.jsonl"
run "$W/array.jsonl"
status "a non-object line exits 1" 1

printf '# nothing yet\n' >"$W/empty.jsonl"
run "$W/empty.jsonl"
status "no runs exits 1" 1
has "no runs says so" "no usable run"

printf '{"reportPath":"/a/b/c","error":"timed out after 40s waiting for: mobile, desktop","mobile":null,"desktop":null}\n' >"$W/allerr.jsonl"
run "$W/allerr.jsonl"
status "only failed runs exits 1" 1

run "$W/does-not-exist.jsonl"
status "missing file exits 1" 1

run
status "missing argument is a usage error" 2

echo ""
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
