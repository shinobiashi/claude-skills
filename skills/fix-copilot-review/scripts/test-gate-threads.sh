#!/usr/bin/env bash
# Scenario tests for gate-threads.sh using a fake gh (no network, no real PR).
# Usage: bash test-gate-threads.sh [path/to/gate-threads.sh]
# shellcheck disable=SC2016  # the backquotes in the fixtures are Markdown
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/gate-threads.sh}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0
TAB=$'\t'

ok()       { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad()      { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
expect()   { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
has()      { LC_ALL=C grep -qF -- "$1" <<<"$OUT"; }
hasnt()    { ! has "$1"; }
has_line() { LC_ALL=C grep -qxF -- "$1" <<<"$OUT"; }
no_output() { [ ! -s "$W/out" ]; }
err_has()  { LC_ALL=C grep -qF -- "$1" <<<"$ERR"; }
rc_is()    { [ "$RC" -eq "$1" ]; }
out_is()   { [ "$OUT" = "$1" ]; }
sorted_is() { [ "$(LC_ALL=C sort <<<"$OUT")" = "$(LC_ALL=C sort <<<"$1")" ]; }
no_odd_call() { ! err_has "unexpected gh call"; }
calls_are() { [ "$(cat "$LOG" 2>/dev/null)" = "$1" ]; }
# The severity column of one thread; the line has to be there with 6 columns.
severity_is() { # thread id, severity
	[ "$(awk -F'\t' -v id="$1" '$1 == id { print NF ":" $6 }' <<<"$OUT")" = "6:$2" ]
}
# Every heading `bodies` printed, in order.
headings_are() { [ "$(LC_ALL=C grep '^=== ' <<<"$OUT")" = "$1" ]; }

run() { # args for gate-threads.sh
	: > "$LOG"
	"$SCRIPT" "$@" >"$W/out" 2>"$W/err"
	RC=$?
	OUT="$(cat "$W/out")"
	ERR="$(cat "$W/err")"
}

# ---- fake gh: answers from the files below, applying --jq with the real jq
mkdir -p "$W/bin"
LOG="$W/calls.log"
cat > "$W/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
filter="" cursor="" id="" args="$*"
prev=""
for a in "$@"; do
  [ "$prev" != "--jq" ] || filter="$a"
  case "$a" in cursor=*) cursor="${a#cursor=}" ;; id=*) id="${a#id=}" ;; body=*) body="${a#body=}" ;; esac
  prev="$a"
done
answer() { if [ -n "$filter" ]; then jq -r "$filter"; else cat; fi; }
fail() { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
case "$args" in
  "repo view "*)
    [ -z "${FAKE_FAIL_REPO:-}" ] || fail
    echo '{"nameWithOwner":"o/r"}' | answer ;;
  "pr view 7 --json headRefOid "*)
    [ -z "${FAKE_FAIL_HEAD:-}" ] || fail
    if [ -n "${FAKE_NO_HEAD:-}" ]; then exit 0; fi
    echo '{"headRefOid":"cccccccccccccccccccccccccccccccccccccccc"}' | answer ;;
  "api --paginate repos/o/r/pulls/7/reviews")
    # quiet: fail with nothing on stdout. partial: a page, then the failure.
    # empty: succeed with nothing on stdout. none: a PR without reviews.
    [ "${FAKE_FAIL_REVIEWS:-}" != "empty" ] || exit 0
    if [ "${FAKE_FAIL_REVIEWS:-}" = "none" ]; then echo '[]'; exit 0; fi
    [ "${FAKE_FAIL_REVIEWS:-}" != "quiet" ] || fail
    cat "$FAKE_DIR/reviews-1.json"
    [ "${FAKE_FAIL_REVIEWS:-}" != "partial" ] || fail
    cat "$FAKE_DIR/reviews-2.json" ;;
  "api graphql "*resolveReviewThread*)
    echo "resolve $id" >> "$FAKE_LOG"
    echo "{\"data\":{\"resolveReviewThread\":{\"thread\":{\"isResolved\":${FAKE_RESOLVED:-true}}}}}" | answer ;;
  "api graphql "*reviewThreads*)
    [ -z "${FAKE_FAIL_THREADS:-}" ] || fail
    if [ "$cursor" = "null" ]; then cat "$FAKE_DIR/threads-1.json"; else cat "$FAKE_DIR/threads-2.json"; fi | answer ;;
  "api graphql "*databaseId*)
    echo '{"data":{"node":{"comments":{"nodes":[{"databaseId":9001}]}}}}' | answer ;;
  "api repos/o/r/pulls/7/comments/9001/replies "*)
    [ -z "${FAKE_FAIL_REPLY:-}" ] || fail
    printf 'reply %s\n' "$body" >> "$FAKE_LOG"
    echo '{"html_url":"https://github.com/o/r/pull/7#discussion_r9999"}' | answer ;;
  *) echo "unexpected gh call: $args" >&2; exit 99 ;;
esac
EOF
chmod +x "$W/bin/gh"
export PATH="$W/bin:$PATH" FAKE_LOG="$LOG" FAKE_DIR="$W"

# ---- fixtures. The head is ccc…; aaa… and bbb… are earlier commits.
A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
C=cccccccccccccccccccccccccccccccccccccccc
SINCE=2026-12-21T08:27:00Z
ICON=https://github.githubassets.com/static/images/icons/copilot-code-review

# The two shapes Copilot wrote in payjp-for-wc PR #67: with <source> and without.
image() { # severity, file name
	printf '<picture><source media="(prefers-color-scheme: dark)" srcset="%s/%s-v2-dark.svg"><source media="(prefers-color-scheme: light)" srcset="%s/%s-v2-light.svg"><img src="%s/%s-v2-light.png" alt="%s severity" width="62" height="18" align="texttop"></picture>' \
		"$ICON" "$2" "$ICON" "$2" "$ICON" "$2" "$1"
}
bare_image() {
	printf '<picture><img src="%s/%s-v2-light.png" alt="%s severity" width="62" height="18" align="texttop"></picture>' "$ICON" "$2" "$1"
}
link() { printf '[%s](https://github.com/o/r/pull/7#discussion_r%s)' "$1" "$2"; }
review() { # id, submitted_at, commit, body file ("" for a null body), login
	jq -n --argjson id "$1" --arg at "$2" --arg commit "$3" --rawfile body "${4:-/dev/null}" --arg null "${4:-null}" \
		--arg login "${5:-copilot-pull-request-reviewer[bot]}" \
		'{id: $id, submitted_at: $at, commit_id: $commit, user: {login: $login},
		  html_url: "https://github.com/o/r/pull/7#pullrequestreview-\($id)",
		  body: (if $null == "null" then null else $body end)}'
}
thread() { # id, login, createdAt, comment id, resolved, line
	jq -n --arg id "$1" --arg login "$2" --arg at "$3" --arg c "$4" --argjson resolved "${5:-false}" --argjson line "${6:-12}" \
		'{id: $id, isResolved: $resolved, path: "src/a.php", line: $line,
		  comments: {nodes: [{author: {login: $login}, createdAt: $at,
		    url: "https://github.com/o/r/pull/7#discussion_r\($c)"}]}}'
}
page() { # hasNextPage, endCursor; nodes on stdin
	jq -s --argjson next "$1" --arg cursor "$2" \
		'{data: {repository: {pullRequest: {reviewThreads: {pageInfo: {hasNextPage: $next, endCursor: $cursor}, nodes: .}}}}}'
}

# Before SINCE, commit aaa: names 101 (then Medium) and 102, which no later review names.
{
	printf '<!-- ccr-overview-v2 -->\n\n### 🟡 Changes recommended\n\nOld verdict sentence.\n\n<details open>\n<summary><strong>2 open issues</strong></summary>\n\n'
	printf -- '- %s %s · New\n' "$(image Medium medium)" "$(link 'First title' 101)"
	printf -- '- %s %s · New\n</details>\n' "$(image Low low)" "$(link 'Second title' 102)"
} > "$W/b1"
# After SINCE, commit bbb: not the head any more when it arrived (issue #79).
printf '### 🔵 Needs a closer look\n\nThe fix commit changes a public default.\n' > "$W/b2"
# After SINCE, the head: a finding per image shape, and one with a name nobody has seen.
{
	printf '<!-- ccr-overview-v2 -->\n\n### 🟡 Changes recommended\n\nHead verdict sentence.\n\n<details open>\n<summary><strong>3 open issues</strong></summary>\n\n'
	printf -- '- %s %s\n' "$(image High high)" "$(link 'First title' 101)"
	printf -- '- %s %s · New\n' "$(bare_image Medium medium)" "$(link 'Third title' 103)"
	printf -- '- %s %s · New\n</details>\n' "$(bare_image 'Very odd' odd)" "$(link 'Fourth title' 104)"
	# A finding with a severity but no link, then a link without a severity.
	printf -- '- %s A finding without a thread\n- %s\n' "$(bare_image High high)" "$(link 'Codex title' 10)"
	printf '\n| File | Summary |\n| --- | --- |\n| `src/a.php` | Plain row |\n| `src/b.php` | **Moderate (1 vote):** Row with a finding |\n'
	printf '\n**src/zero\xe2\x80\x8bwidth.php:3**\n* Suppressed text\n\n💡 Tip line\n'
} > "$W/b3"
printf 'A human wrote this. ### Changes recommended\n' > "$W/b4"

# Two pages, and the newest review first: the order of the answer must not matter.
{ review 30 2026-12-21T08:33:36Z "$C" "$W/b3"; review 20 2026-12-21T08:29:43Z "$B" "$W/b2"; review 25 2026-12-21T08:31:00Z "$C" "$W/b4" someone; } | jq -s . > "$W/reviews-1.json"
{ review 10 2026-12-21T07:23:43Z "$A" "$W/b1"; review 31 2026-12-21T08:39:45Z "$C" ""; } | jq -s . > "$W/reviews-2.json"
{
	thread T101 copilot-pull-request-reviewer 2026-12-21T07:23:43Z 101
	thread T102 copilot-pull-request-reviewer 2026-12-21T07:23:43Z 102
	thread T100 copilot-pull-request-reviewer 2026-12-21T08:33:36Z 100 true
} | page true CUR > "$W/threads-1.json"
{
	thread T103 copilot-pull-request-reviewer 2026-12-21T08:33:36Z 103
	thread T104 copilot-pull-request-reviewer 2026-12-21T08:33:36Z 104 false null
	thread T10 chatgpt-codex-connector "$SINCE" 10
} | page false END > "$W/threads-2.json"

echo "== list"
run list 7
expect "list succeeds" rc_is 0
expect "the header names the new last column" has_line "thread_id${TAB}author${TAB}path${TAB}line${TAB}url${TAB}severity"
expect "the first five columns are as before" has "T103${TAB}copilot-pull-request-reviewer${TAB}src/a.php${TAB}12${TAB}https://github.com/o/r/pull/7#discussion_r103${TAB}"
expect "severity from an image with <source>, the newer review winning over the older" severity_is T101 High
expect "severity that only a review of an earlier commit gives" severity_is T102 Low
expect "severity from an image without <source>" severity_is T103 Medium
expect "a severity name nobody has seen is kept as written" severity_is T104 "Very odd"
expect "a thread named without a severity gets -, not the one of the line above" severity_is T10 -
expect "resolved threads stay out" hasnt T100
expect "a thread without a line shows -" has "T104${TAB}copilot-pull-request-reviewer${TAB}src/a.php${TAB}-${TAB}"

run list 7 "$SINCE"
expect "list SINCE keeps the threads from SINCE on, that second included" out_is "$(printf 'thread_id\tauthor\tpath\tline\turl\tseverity\nT103\tcopilot-pull-request-reviewer\tsrc/a.php\t12\thttps://github.com/o/r/pull/7#discussion_r103\tMedium\nT104\tcopilot-pull-request-reviewer\tsrc/a.php\t-\thttps://github.com/o/r/pull/7#discussion_r104\tVery odd\nT10\tchatgpt-codex-connector\tsrc/a.php\t12\thttps://github.com/o/r/pull/7#discussion_r10\t-')"

echo "== bodies"
run bodies 7 "$SINCE"
expect "bodies SINCE succeeds" rc_is 0
expect "bodies SINCE prints the head and the other commits, and marks the latter" headings_are "=== review 20 2026-12-21T08:29:43Z bbbbbbb (not head) has_findings=true ===
=== review 30 2026-12-21T08:33:36Z ccccccc has_findings=true ===
=== review 31 2026-12-21T08:39:45Z ccccccc has_findings=false ==="
expect "with the body of the other commit's review" has_line "The fix commit changes a public default."
expect "a review from before SINCE stays out" hasnt "Old verdict sentence."
expect "a human's review stays out" hasnt "A human wrote this."
expect "the severity image with <source> becomes text" has_line "- [High] [First title](https://github.com/o/r/pull/7#discussion_r101)"
expect "and so does the one without" has_line "- [Medium] [Third title](https://github.com/o/r/pull/7#discussion_r103) · New"
expect "and a name nobody has seen" has_line "- [Very odd] [Fourth title](https://github.com/o/r/pull/7#discussion_r104) · New"
expect "no HTML is left" hasnt "<"
expect "a table row with a bold severity stays" has "**Moderate (1 vote):** Row with a finding"
expect "a plain table row goes" hasnt "Plain row"
expect "zero-width spaces go" has_line "**src/zerowidth.php:3**"
expect "the tip line goes" hasnt "Tip line"

run bodies 7
expect "bodies without SINCE prints the head only, unmarked" headings_are "=== review 30 2026-12-21T08:33:36Z ccccccc has_findings=true ===
=== review 31 2026-12-21T08:39:45Z ccccccc has_findings=false ==="

run bodies 7 2026-12-21T08:29:43Z
expect "a review of another commit in the very second of SINCE counts" has "=== review 20 "

run bodies 7 2026-12-22T00:00:00Z
expect "nothing to print is not an error" rc_is 0
expect "and prints nothing, not even an empty line" no_output

echo "== status"
line() { printf '%-34s %s' "$1" "$2"; }
run status 7 "$SINCE"
# The order of the bots is awk's, so the lines are compared sorted.
expect "status SINCE prints these five lines and no other" sorted_is "$(line copilot-pull-request-reviewer 2)
$(line chatgpt-codex-connector 1)
$(line '(unresolved total)' 3)
$(line 'copilot review bodies (head, since)' '2 reviews, 1 with findings to read — see: bodies')
$(line 'copilot review bodies (other commits, since)' '1 reviews, 1 with findings to read — see: bodies')"

run status 7
expect "status without SINCE counts the head as before" has_line "$(line 'copilot review bodies (head, since)' '2 reviews, 1 with findings to read — see: bodies')"
expect "and has no line for other commits, which it does not look at" hasnt "other commits"

run status 7 2026-12-22T00:00:00Z
expect "status with nothing since says 0 for the head" has_line "$(line 'copilot review bodies (head, since)' '0 reviews, 0 with findings to read — see: bodies')"
expect "and 0 for the other commits" has_line "$(line 'copilot review bodies (other commits, since)' '0 reviews, 0 with findings to read — see: bodies')"

echo "== what cannot be read is an error, not a zero or a -"
for how in quiet partial empty; do
	export FAKE_FAIL_REVIEWS="$how"
	run list 7
	expect "list stops when the reviews cannot be read ($how)" rc_is 1
	expect "and prints no thread ($how)" out_is ""
	expect "and says why ($how)" err_has "gate-threads: failed to read the severities"
	run bodies 7 "$SINCE"
	expect "bodies stops ($how)" rc_is 1
	expect "and prints no review ($how)" out_is ""
	expect "and says why, bodies ($how)" err_has "gate-threads: failed to read Copilot reviews"
	run status 7 "$SINCE"
	expect "status stops ($how)" rc_is 1
	expect "and counts no review ($how)" hasnt "review bodies"
	unset FAKE_FAIL_REVIEWS
done
export FAKE_FAIL_REVIEWS=none
run list 7
expect "a PR without reviews is not an error" rc_is 0
expect "and its threads have no severity" severity_is T101 -
run status 7 "$SINCE"
expect "status says 0 for it" has_line "$(line 'copilot review bodies (head, since)' '0 reviews, 0 with findings to read — see: bodies')"
unset FAKE_FAIL_REVIEWS
for how in FAKE_FAIL_HEAD FAKE_NO_HEAD FAKE_FAIL_REPO; do
	export "$how=1"
	run bodies 7 "$SINCE"
	expect "bodies stops without the head or the repository ($how)" rc_is 1
	expect "and prints no review ($how), bodies" out_is ""
	run status 7 "$SINCE"
	expect "status stops too ($how)" rc_is 1
	expect "and counts no review ($how), status" hasnt "review bodies"
	expect "and asks for nothing without a repository name ($how)" no_odd_call
	unset "$how"
done
export FAKE_FAIL_THREADS=1
run status 7 "$SINCE"
expect "status stops when the threads cannot be read" rc_is 1
expect "and says so" err_has "gate-threads: failed to list threads"
run list 7
expect "list too" rc_is 1
unset FAKE_FAIL_THREADS

echo "== reply and done"
printf 'Fixed in `abc` (see "x").\n' > "$W/reply.md"
printf ' \n' > "$W/blank.md"
run reply 7 T101 "$W/reply.md"
expect "reply succeeds" rc_is 0
expect "reply posts the file and resolves nothing" calls_are 'reply Fixed in `abc` (see "x").'
run "done" 7 T101 "$W/reply.md"
expect "done replies, then resolves the same thread" calls_are 'reply Fixed in `abc` (see "x").
resolve T101'
export FAKE_FAIL_REPLY=1
run "done" 7 T101 "$W/reply.md"
expect "done fails when the reply does" rc_is 1
expect "and does not resolve" calls_are ""
unset FAKE_FAIL_REPLY
export FAKE_RESOLVED=false
run "done" 7 T101 "$W/reply.md"
expect "done says when the thread stayed open" rc_is 70
unset FAKE_RESOLVED
run reply 7 T101 "$W/blank.md"
expect "an empty reply is refused" rc_is 65
expect "and nothing is posted" calls_are ""
run --dry-run "done" 7 T101 "$W/reply.md"
expect "--dry-run says what it would do" has_line "would resolve thread T101"
expect "and does nothing" calls_are ""

echo "== usage"
run
expect "no arguments: exit 64" rc_is 64
expect "the usage starts with the first line of the header" has_line "Helper for the fix-copilot-review skill (and any other workflow that needs"
expect "and runs to its last line" has_line '`list` / `status` / `bodies` depend on `jq` (not bundled with `gh`).'
expect "and stops before the code" hasnt "set -euo"

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
