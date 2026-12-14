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

# A missing capture time cannot rule reuse out.
{
	line 1 75 10500 78 290
	AT='null' line 2 75 10500 78 290
} >"$W/at-null.jsonl"
run "$W/at-null.jsonl" --format json
jq_is "equal values without a capture time are a reuse" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1]"

# A capture time that is not YYYY/M/D H:MM:SS (the English UI) is compared as a string.
{
	AT='"Captured at Nov 24, 2026, 12:00 PM GMT+9"' line 1 75 10500 78 290
	AT='"Captured at Nov 24, 2026, 12:00 PM GMT+9"' line 2 75 10500 78 290
	AT='"Captured at Nov 24, 2026, 12:02 PM GMT+9"' line 3 75 10500 78 290
} >"$W/at-text.jsonl"
run "$W/at-text.jsonl" --format json
jq_is "unparsed capture times: equal is a reuse, different is counted" "[n for n, _ in d['summary']['formFactors']['mobile']['scores']]" "[1, 3]"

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

printf '{"reportPath":"/a/b/c","error":"timed out after 150s waiting for: mobile, desktop","mobile":null,"desktop":null}\n' >"$W/allerr.jsonl"
run "$W/allerr.jsonl"
status "only failed runs exits 1" 1

run "$W/does-not-exist.jsonl"
status "missing file exits 1" 1

run
status "missing argument is a usage error" 2

echo ""
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
