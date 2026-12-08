#!/usr/bin/env bash
# Scenario tests for request-gate-review.sh using a fake gh and a fake sleep
# (no network, no real PR, no real waiting).
# Usage: bash test-request-gate-review.sh [path/to/request-gate-review.sh]
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/request-gate-review.sh}"
# Absolute, since the head catch-up scenarios run from a scratch repository.
SCRIPT="$(cd "$(dirname "$SCRIPT")" && pwd)/$(basename "$SCRIPT")"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()   { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad()  { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
check() { # name, then the command that must succeed
	local name="$1"
	shift
	if "$@"; then ok "$name"; else bad "$name"; fi
}

HEAD=1111111111111111111111111111111111111111
OLD=2222222222222222222222222222222222222222
mkdir -p "$W/bin"
LOG="$W/calls.log"

# `sleep` is replaced so the confirmation windows and the wait loop pass
# instantly; every call is logged so a test can assert which waits happened.
cat > "$W/bin/sleep" <<'EOS'
#!/usr/bin/env bash
echo "sleep $*" >> "$FAKE_LOG"
exit 0
EOS

# Fake gh. State lives in $FAKE_STATE:
#   pending   Copilot is in the pending reviewer list (GraphQL and REST)
#   event     a review_requested event exists; content = its timestamp
#   reviews / comments   probe counters ("responds from the nth probe on")
# Knobs (env):
#   FAKE_HEAD              PR head sha
#   FAKE_EDIT_RC           exit status of `gh pr edit` (0)
#   FAKE_EDIT_REGISTERS    1: `gh pr edit` registers the request
#   FAKE_POST_RC           exit status of the REST POST (0)
#   FAKE_POST_REGISTERS    1: the REST POST registers the request
#   FAKE_COMMENT_RC        exit status of `gh pr comment` (0)
#   FAKE_COPILOT_AFTER     nth reviews probe from which a Copilot review of
#                          FAKE_HEAD exists
#   FAKE_COPILOT_STALE     sha: a Copilot review of that other commit exists
#                          from the start
#   FAKE_COPILOT_SECOND_AFTER  nth reviews probe from which a second Copilot review
#                          of FAKE_HEAD exists (Copilot reviewing the same head twice)
#   FAKE_CODEX_AFTER       nth reviews probe from which a Codex review exists
#   FAKE_CODEX_COMMENT_AFTER  nth comments probe from which a Codex comment exists
#   FAKE_CODEX_SUMMARY     Running | Completed: Codex's "Codex Review Summary" comment
#                          exists from the start, in that state (the real table row)
#   FAKE_CODEX_SUMMARY_SHA commit in that row (default: the first 7 of FAKE_HEAD)
#   FAKE_CODEX_SUMMARY_SINCE  now: the row says Running since now (default: a time in 2026-10-06)
#   FAKE_CODEX_THUMBS      new | old: Codex's 👍 on the PR body, given now or in January
#   FAKE_CI                `gh pr checks` answer from the (FAKE_CI_PENDING+1)th call on:
#                          pass | fail | none (no checks: gh's error) | pending (forever)
#   FAKE_CI_PENDING        number of `gh pr checks` calls that report a check still running
#   FAKE_CI_EARLY_FAIL     1: while pending, another check has already failed
#   FAKE_RUNS              workflow runs of the head (`gh api .../actions/runs?head_sha=`) from the
#                          (FAKE_RUNS_PENDING+1)th call on: none (default: no run, so `gh pr checks`
#                          decides) | pass (one success, one skipped) | fail (one failure, run 77)
#                          | dynamic (only a Copilot code review run, event "dynamic")
#   FAKE_RUNS_PENDING      number of runs calls that report the run still queued
#   FAKE_WORKFLOWS         the repository's Actions workflows: ci (default: ci.yml and the dynamic Copilot
#                          workflow) | dynamic (only the dynamic Copilot workflow, as in a repository with no CI)
#                          | error (gh prints the API's error JSON and exits 1)
#   FAKE_REVIEWS_AT        time: Copilot and Codex reviews of FAKE_HEAD exist from the start, submitted then
#   FAKE_REVIEWS_FAIL_FROM nth reviews probe from which gh prints an error that is not JSON and exits 1
#                          (a transient failure: the probe prints F)
#   FAKE_REVIEWS_FAIL_AT   space-separated reviews probe numbers that fail the same way, the ones between
#                          them answering (a failure the probes recover from)
#   FAKE_PENDING_FAIL_UNTIL  the first n reads of each pending reviewer list (GraphQL reviewRequests, REST
#                          requested_reviewers) fail the same way
#   FAKE_GRAPHQL_FAIL / FAKE_RR_FAIL / FAKE_TIMELINE_FAIL / FAKE_COMMENTS_FAIL / FAKE_REACTIONS_FAIL
#                          the calls of that endpoint (GraphQL reviewRequests, REST requested_reviewers, timeline,
#                          issue comments, reactions) that fail the same way: space-separated call numbers,
#                          "N-" for the Nth and every later one (the comments count includes the summary reads)
#   FAKE_FAIL_STYLE        how those failures look: text (default: a line that is not JSON) | json (gh's own HTTP
#                          error: the JSON error body on stdout, nothing on stderr, exit 1 — jq still parses it)
#   FAKE_REVIEWS_BEFORE_T  1: Copilot and Codex reviews of FAKE_HEAD exist, submitted before T
#                          (the previous round's reviews when a round is asked again on the same head)
#   FAKE_HEAD_MOVES_TO     sha: from the 2nd `gh pr view` on, the PR head is this (a push during the wait,
#                          or GitHub taking a push the PR did not show yet)
#   FAKE_BRANCH            the PR's head branch (`gh pr view --json headRefName`; default feat/x)
cat > "$W/bin/gh" <<'EOS'
#!/usr/bin/env bash
S="$FAKE_STATE"
log() { echo "gh $*" >> "$FAKE_LOG"; }
count() { local n; n="$(cat "$S/$1" 2>/dev/null || echo 0)"; n=$((n + 1)); echo "$n" > "$S/$1"; echo "$n"; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
register() { touch "$S/pending"; now > "$S/event"; }
# Succeeds when call number $2 is in the list $1 ("2 3", "5-": the 5th and every later one).
listed() { local item; for item in $1; do case "$item" in *-) [ "$2" -ge "${item%-}" ] && return 0 ;; *) [ "$2" -eq "$item" ] && return 0 ;; esac; done; return 1; }
fail() {
	if [ "${FAKE_FAIL_STYLE:-text}" = json ]; then
		echo '{"message":"Server Error","documentation_url":"https://docs.github.com/rest","status":"500"}'
	else
		echo "error connecting to api.github.com"
	fi
	exit 1
}

case "$1 $2" in
	"repo view") echo "o/r"; exit 0 ;;
	"pr view")
		case "$*" in
			*mergeable*) echo "${FAKE_MERGEABLE:-MERGEABLE}"; exit 0 ;;
			*headRefName*) log "pr view headRefName"; echo "${FAKE_BRANCH:-feat/x}"; exit 0 ;;
		esac
		n="$(count prview)"
		if [ -n "${FAKE_HEAD_MOVES_TO:-}" ] && [ "$n" -ge 2 ]; then echo "$FAKE_HEAD_MOVES_TO"; else echo "$FAKE_HEAD"; fi
		exit 0 ;;
	"api repos/"*/actions/workflows*)
		log "$1 $2"
		copilot='{"path":"dynamic/agents/copilot-pull-request-reviewer","state":"active"}'
		case "${FAKE_WORKFLOWS:-ci}" in
			ci) echo "{\"total_count\":2,\"workflows\":[{\"path\":\".github/workflows/ci.yml\",\"state\":\"active\"},$copilot]}" ;;
			dynamic) echo "{\"total_count\":1,\"workflows\":[$copilot]}" ;;
			error) echo '{"message":"Not Found","status":"404"}'; exit 1 ;;
		esac
		exit 0 ;;
	"api repos/"*)
		log "$1 $2"
		n="$(count runs)"
		mode="${FAKE_RUNS:-none}"
		[ "$mode" != none ] && [ "$n" -le "${FAKE_RUNS_PENDING:-0}" ] && mode=queued
		case "$mode" in
			none) echo '{"total_count":0,"workflow_runs":[]}' ;;
			queued) echo '{"total_count":1,"workflow_runs":[{"id":77,"name":"CI","status":"queued","conclusion":null}]}' ;;
			pass) echo '{"total_count":2,"workflow_runs":[{"id":77,"name":"CI","status":"completed","conclusion":"success"},{"id":78,"name":"Docs","status":"completed","conclusion":"skipped"}]}' ;;
			fail) echo '{"total_count":1,"workflow_runs":[{"id":77,"name":"CI","status":"completed","conclusion":"failure"}]}' ;;
			dynamic) echo '{"total_count":1,"workflow_runs":[{"id":79,"name":"Running Copilot Code Review","event":"dynamic","status":"completed","conclusion":"success"}]}' ;;
		esac
		exit 0 ;;
	"run view")
		log "$@"
		echo '{"jobs":[{"name":"PHPCS","conclusion":"success"},{"name":"PHPUnit (PHP 8.3, WC 10.0, HPOS off)","conclusion":"failure"},{"name":"E2E","conclusion":"skipped"}]}'
		exit 0 ;;
	"pr checks")
		log "$@"
		n="$(count checks)"
		mode="${FAKE_CI:-pass}"
		[ "$n" -le "${FAKE_CI_PENDING:-0}" ] && mode=pending
		case "$mode" in
			none) echo "no checks reported on the 'feat/x' branch" >&2; exit 1 ;;
			pass) echo '[{"name":"lint","bucket":"pass"},{"name":"test","bucket":"pass"},{"name":"docs","bucket":"skipping"}]'; exit 0 ;;
			fail) echo '[{"name":"lint","bucket":"pass"},{"name":"test","bucket":"fail"}]'; exit 1 ;;
			pending)
				if [ "${FAKE_CI_EARLY_FAIL:-0}" -eq 1 ]; then
					echo '[{"name":"lint","bucket":"fail"},{"name":"test","bucket":"pending"}]'
				else
					echo '[{"name":"lint","bucket":"pass"},{"name":"test","bucket":"pending"}]'
				fi
				exit 8 ;;
		esac ;;
	"pr edit")
		log "$@"
		if [ "${FAKE_EDIT_RC:-0}" -ne 0 ]; then echo "'' not found" >&2; exit "$FAKE_EDIT_RC"; fi
		[ "${FAKE_EDIT_REGISTERS:-0}" -eq 1 ] && register
		echo "https://github.com/o/r/pull/$3"
		exit 0 ;;
	"pr comment")
		cat > /dev/null
		log "$@"
		exit "${FAKE_COMMENT_RC:-0}" ;;
	"api graphql")
		n="$(count graphql)"
		if [ "$n" -le "${FAKE_PENDING_FAIL_UNTIL:-0}" ] || listed "${FAKE_GRAPHQL_FAIL:-}" "$n"; then
			fail
		fi
		if [ -f "$S/pending" ]; then
			echo '{"data":{"repository":{"pullRequest":{"reviewRequests":{"nodes":[{"requestedReviewer":{"__typename":"Bot","login":"copilot-pull-request-reviewer"}}]}}}}}'
		else
			echo '{"data":{"repository":{"pullRequest":{"reviewRequests":{"nodes":[{"requestedReviewer":{"__typename":"Team","slug":"maintainers"}}]}}}}}'
		fi
		exit 0 ;;
	"api -X")
		log "$@"
		if [ "${FAKE_POST_RC:-0}" -ne 0 ]; then echo "HTTP 422" >&2; exit "$FAKE_POST_RC"; fi
		[ "${FAKE_POST_REGISTERS:-0}" -eq 1 ] && register
		if [ -f "$S/pending" ]; then echo '{"requested_reviewers":[{"login":"Copilot","type":"Bot"}]}'; else echo '{"requested_reviewers":[]}'; fi
		exit 0 ;;
	"api --paginate")
		case "$3" in
			*/requested_reviewers)
				n="$(count rr)"
				if [ "$n" -le "${FAKE_PENDING_FAIL_UNTIL:-0}" ] || listed "${FAKE_RR_FAIL:-}" "$n"; then
					fail
				fi
				if [ -f "$S/pending" ]; then echo '{"users":[{"login":"Copilot","type":"Bot"}],"teams":[]}'; else echo '{"users":[],"teams":[]}'; fi ;;
			*/timeline)
				listed "${FAKE_TIMELINE_FAIL:-}" "$(count timeline)" && fail
				if [ -f "$S/event" ]; then
					printf '[{"event":"committed"},{"event":"review_requested","requested_reviewer":{"login":"Copilot"},"created_at":"%s"}]\n' "$(cat "$S/event")"
				else
					echo '[{"event":"committed"}]'
				fi ;;
			*/reviews)
				n="$(count reviews)"
				if [ -n "${FAKE_REVIEWS_FAIL_FROM:-}" ] && [ "$n" -ge "$FAKE_REVIEWS_FAIL_FROM" ]; then
					fail
				fi
				case " ${FAKE_REVIEWS_FAIL_AT:-} " in
					*" $n "*) fail ;;
				esac
				items=""
				[ -n "${FAKE_COPILOT_STALE:-}" ] && items="{\"user\":{\"login\":\"copilot-pull-request-reviewer[bot]\"},\"commit_id\":\"$FAKE_COPILOT_STALE\",\"submitted_at\":\"$(now)\"}"
				if [ -n "${FAKE_COPILOT_AFTER:-}" ] && [ "$n" -ge "$FAKE_COPILOT_AFTER" ]; then
					items="${items:+$items,}{\"user\":{\"login\":\"copilot-pull-request-reviewer[bot]\"},\"commit_id\":\"$FAKE_HEAD\",\"submitted_at\":\"$(now)\"}"
				fi
				if [ -n "${FAKE_COPILOT_SECOND_AFTER:-}" ] && [ "$n" -ge "$FAKE_COPILOT_SECOND_AFTER" ]; then
					items="${items:+$items,}{\"user\":{\"login\":\"copilot-pull-request-reviewer[bot]\"},\"commit_id\":\"$FAKE_HEAD\",\"submitted_at\":\"$(now)\"}"
				fi
				if [ -n "${FAKE_REVIEWS_AT:-}" ]; then
					items="${items:+$items,}{\"user\":{\"login\":\"copilot-pull-request-reviewer[bot]\"},\"commit_id\":\"$FAKE_HEAD\",\"submitted_at\":\"$FAKE_REVIEWS_AT\"}"
					items="${items:+$items,}{\"user\":{\"login\":\"chatgpt-codex-connector[bot]\"},\"commit_id\":\"$FAKE_HEAD\",\"submitted_at\":\"$FAKE_REVIEWS_AT\"}"
				fi
				if [ "${FAKE_REVIEWS_BEFORE_T:-0}" -eq 1 ]; then
					items="${items:+$items,}{\"user\":{\"login\":\"copilot-pull-request-reviewer[bot]\"},\"commit_id\":\"$FAKE_HEAD\",\"submitted_at\":\"2026-01-01T00:00:00Z\"}"
					items="${items:+$items,}{\"user\":{\"login\":\"chatgpt-codex-connector[bot]\"},\"commit_id\":\"$FAKE_HEAD\",\"submitted_at\":\"2026-01-01T00:00:00Z\"}"
				fi
				if [ -n "${FAKE_CODEX_AFTER:-}" ] && [ "$n" -ge "$FAKE_CODEX_AFTER" ]; then
					items="${items:+$items,}{\"user\":{\"login\":\"chatgpt-codex-connector[bot]\"},\"commit_id\":\"$FAKE_HEAD\",\"submitted_at\":\"$(now)\"}"
				fi
				echo "[$items]" ;;
			*/comments)
				n="$(count comments)"
				listed "${FAKE_COMMENTS_FAIL:-}" "$n" && fail
				items=""
				if [ -n "${FAKE_CODEX_SUMMARY:-}" ]; then
					since="2026-10-06T21:55:21.778548Z"
					[ "${FAKE_CODEX_SUMMARY_SINCE:-}" = now ] && since="$(date -u +%Y-%m-%dT%H:%M:%S).123456Z"
					items="$(jq -cn --arg st "$FAKE_CODEX_SUMMARY" --arg sha "${FAKE_CODEX_SUMMARY_SHA:-${FAKE_HEAD:0:7}}" --arg now "$(now)" --arg since "$since" '
						{user: {login: "chatgpt-codex-connector[bot]"}, created_at: $now, updated_at: $now,
						 body: ("<!-- codex-pull-request-review-summary -->\n\n## Codex Review Summary\n\n"
							+ "| Review | Status | Commit | Review trigger |\n| --- | --- | --- | --- |\n"
							+ "| 📝 **Code Review** | "
							+ (if $st == "Running" then "🔄 **Running** since" else "✅ **Completed**" end)
							+ " <relative-time datetime=\"" + $since + "\">" + $since + "</relative-time> | `"
							+ $sha + "` | Manual request |\n")}')"
				fi
				if [ -n "${FAKE_CODEX_COMMENT_AFTER:-}" ] && [ "$n" -ge "$FAKE_CODEX_COMMENT_AFTER" ]; then
					items="${items:+$items,}{\"user\":{\"login\":\"chatgpt-codex-connector[bot]\"},\"created_at\":\"$(now)\",\"body\":\"Codex Review: Didn't find any major issues.\"}"
				fi
				echo "[$items]" ;;
			*/reactions)
				listed "${FAKE_REACTIONS_FAIL:-}" "$(count reactions)" && fail
				case "${FAKE_CODEX_THUMBS:-}" in
					new) printf '[{"user":{"login":"chatgpt-codex-connector[bot]"},"content":"+1","created_at":"%s"}]\n' "$(now)" ;;
					old) echo '[{"user":{"login":"chatgpt-codex-connector[bot]"},"content":"+1","created_at":"2026-01-05T00:00:00Z"}]' ;;
					*) echo '[]' ;;
				esac ;;
			*) echo "unexpected gh api call: $*" >&2; exit 99 ;;
		esac
		exit 0 ;;
esac
echo "unexpected gh call: $*" >&2
exit 99
EOS
chmod +x "$W/bin/gh" "$W/bin/sleep"
export PATH="$W/bin:$PATH" FAKE_LOG="$LOG" FAKE_STATE="$W/state" FAKE_HEAD="$HEAD"

# Runs the script with a fresh state. FAKE_PENDING_INITIAL=1 starts with
# Copilot already pending (a leftover request from an earlier round).
run() {
	rm -rf "$W/state"
	mkdir -p "$W/state"
	[ "${FAKE_PENDING_INITIAL:-0}" -eq 1 ] && touch "$W/state/pending"
	: > "$LOG"
	OUT="$("$SCRIPT" "$@" 2>&1)"
	RC=$?
}
calls() { cat "$LOG" 2>/dev/null; }
rc_is() { [ "$RC" -eq "$1" ]; }
has() { grep -q -- "$1" <<<"$OUT"; }
hasnt() { ! has "$1"; }
called() { grep -q -- "$1" <<<"$(calls)"; }
not_called() { ! called "$1"; }
call_count() { [ "$(calls | grep -c -- "$1")" -eq "$2" ]; }
call_count_at_least() { [ "$(calls | grep -c -- "$1")" -ge "$2" ]; }
polled() { grep -q '^[0-9:]* copilot=' <<<"$OUT"; }
not_polled() { ! polled; }
# $1 appears in the call log before $2 (both must appear).
called_before() {
	local a b
	a="$(calls | grep -n -- "$1" | head -1 | cut -d: -f1)"
	b="$(calls | grep -n -- "$2" | head -1 | cut -d: -f1)"
	[ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
}

echo "== argument validation (nothing is asked)"
run abc
check "non-numeric PR rejected" rc_is 64
check "non-numeric PR: nothing asked" not_called "gh"
run 5 --copilot-only --codex-only
check "--copilot-only with --codex-only rejected" rc_is 64
run 5 --timeout abc
check "non-numeric --timeout rejected" rc_is 64
run 5 --bogus
check "unknown argument rejected" rc_is 64
run 5 --ci-timeout abc
check "non-numeric --ci-timeout rejected" rc_is 64
run 5 --copilot-settle abc
check "non-numeric --copilot-settle rejected" rc_is 64

echo "== Copilot: gh pr edit registers (the documented CLI path)"
FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=2 run 5 --copilot-only --since 2026-09-20T00:00:00Z --timeout 5
check "exit 0 when Copilot reviews the head" rc_is 0
check "requests through gh pr edit --add-reviewer @copilot" called "gh pr edit 5 --add-reviewer @copilot"
check "confirmed by the pending list transition" has "confirmed (pending reviewer list (absent before the request))"
check "REST not tried after a confirmed gh pr edit" not_called "api -X POST"
check "Codex not asked on a Copilot-only turn" not_called "pr comment"
check "T is the --since value" has "^T=2026-09-20T00:00:00Z$"
check "COPILOT=responded" has "^COPILOT=responded$"
check "CODEX=not-waited" has "^CODEX=not-waited$"
check "DONE on success" has "^DONE$"

echo "== Copilot: gh pr edit fails (cli/cli#11245 style) -> REST fallback with the documented login"
FAKE_EDIT_RC=1 FAKE_POST_REGISTERS=1 FAKE_COPILOT_AFTER=1 run 5 --copilot-only --timeout 5
check "exit 0 via the REST fallback" rc_is 0
check "REST uses reviewers[]=copilot-pull-request-reviewer[bot]" called "requested_reviewers -f reviewers\[\]=copilot-pull-request-reviewer\[bot\]"
check "the undocumented login Copilot is never used" not_called "reviewers\[\]=Copilot$"
check "the gh pr edit failure is reported with its message" has "gh pr edit --add-reviewer @copilot failed (exit 1): '' not found"
check "REST request confirmed" has "confirmed (pending reviewer list"

echo "== Copilot: gh pr edit accepted but never registers -> REST registers"
FAKE_POST_REGISTERS=1 FAKE_COPILOT_AFTER=11 run 5 --copilot-only --timeout 5
check "exit 0 after the REST retry" rc_is 0
check "explains why REST was tried" has "nothing confirms the gh pr edit request after 90s"
check "waited the 90s window (9 x 10s) before falling back" call_count_at_least "sleep 10" 9
check "gh pr edit is tried before REST" called_before "pr edit" "api -X POST"

echo "== Copilot: registered, but the only evidence (a review) appears after both windows -> confirmed in the grace period"
FAKE_COPILOT_AFTER=21 run 5 --copilot-only --timeout 5
check "exit 0" rc_is 0
check "late evidence is accepted instead of declaring the request unregistered" has "confirmed late (review of $HEAD)"
check "COPILOT=responded" has "^COPILOT=responded$"

echo "== Copilot: neither method registers -> exit 2 after the 5-minute confirmation budget, no response wait"
run 5 --copilot-only --since 2026-09-20T00:00:00Z --timeout 5
check "exit 2 when nothing registers" rc_is 2
check "COPILOT=unregistered" has "^COPILOT=unregistered$"
check "no response wait with nothing registered" not_polled
check "no DONE on exit 2" hasnt "^DONE$"
check "announces the grace period" has "polling for evidence for another 120s"
check "tells how to wait after a manual request" has "request-gate-review.sh 5 --wait-only --since 2026-09-20T00:00:00Z --copilot-only"
check "waited 90s + 90s + 120s grace (30 x 10s)" call_count "sleep 10" 30
check "no other wait happened" not_called "sleep [^1]"
check "every probe answered: called unregistered" has "request did not register through either method"
check "every probe answered: no hint that it may have registered unseen" hasnt "may have registered unseen"

echo "== Copilot: the confirmation probes keep failing -> exit 2, saying the request may have registered unseen"
FAKE_REVIEWS_FAIL_FROM=1 run 5 --copilot-only --since 2026-09-20T00:00:00Z --timeout 5
check "exit 2 (nothing confirmed)" rc_is 2
check "COPILOT=unregistered" has "^COPILOT=unregistered$"
check "not called unregistered" hasnt "did not register"
check "called unconfirmed" has "request could not be confirmed through either method"
check "says it may have registered unseen" has "may have registered unseen"
check "says to look at the PR before requesting by hand" has "before requesting by hand, look at the PR"
check "an earlier review listed in Reviewers is not taken for this request" has "awaiting review (not merely as having reviewed an earlier push)"
check "an earlier round's review of the same head is not taken for this request" has "submitted at or after 2026-09-20T00:00:00Z has appeared"
check "still tells how to wait" has "request-gate-review.sh 5 --wait-only --since 2026-09-20T00:00:00Z --copilot-only"

echo "== Copilot: probes fail early in the confirmation, then answer -> plain unregistered"
FAKE_REVIEWS_FAIL_AT="1 2 3" run 5 --copilot-only --timeout 5
check "exit 2" rc_is 2
check "the failures are reported" has "probe failed"
check "the last look answered: called unregistered" has "request did not register through either method"
check "the last look answered: no unseen hint" hasnt "may have registered unseen"

echo "== Copilot: the pending list cannot be read before the request, and a leftover request is pending"
FAKE_PENDING_INITIAL=1 FAKE_PENDING_FAIL_UNTIL=3 FAKE_COPILOT_AFTER=40 run 5 --copilot-only --copilot-settle 0 --timeout 900
check "exit 0 once the review arrives" rc_is 0
check "says the pending list could not be read before the request" has "pending reviewers could not be read before the request — only"
check "the leftover request is not taken for an absent-to-present change" hasnt "absent before the request"
check "nothing else confirms it" hasnt "request confirmed"
check "read again, the list shows Copilot: waited on" has "but list Copilot now"
check "COPILOT=responded" has "^COPILOT=responded$"

echo "== Copilot: the pending list cannot be read before the request, and nothing registers"
FAKE_PENDING_FAIL_UNTIL=3 run 5 --copilot-only --timeout 5
check "exit 2" rc_is 2
check "COPILOT=unregistered" has "^COPILOT=unregistered$"
check "read again, the list says absent: called unregistered" has "request did not register through either method"
check "no unseen hint" hasnt "may have registered unseen"
check "no response wait" not_polled

FAKE_PENDING_FAIL_UNTIL=999 run 5 --copilot-only --timeout 5
check "never readable: exit 2" rc_is 2
check "never readable: called unconfirmed" has "request could not be confirmed through either method"
check "never readable: says to look at the PR" has "before requesting by hand, look at the PR"
check "never readable: no response wait" not_polled
check "never readable: read 3 times before the request" has "could not be read before the request — .* (read 3 times)"
check "never readable: 3s between the reads (2 waits)" call_count "^sleep 3$" 2

echo "== Copilot: one failed read of the pending list before the request is read again (issue #21, R1-L1)"
FAKE_PENDING_FAIL_UNTIL=1 FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=2 run 5 --copilot-only --copilot-settle 0 --timeout 900
check "read once more: exit 0" rc_is 0
check "read once more: the failure is reported" has "probe failed"
check "read once more: not called unknown" hasnt "could not be read before the request"
check "read once more: confirmed by the pending list transition" has "confirmed (pending reviewer list (absent before the request))"
check "read once more: one wait of 3s" call_count "^sleep 3$" 1
check "read once more: no REST re-request" not_called "api -X POST"

FAKE_GRAPHQL_FAIL="1 2" FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=2 run 5 --copilot-only --copilot-settle 0 --timeout 900
check "GraphQL failing twice, read a third time: confirmed by the pending list transition" has "confirmed (pending reviewer list (absent before the request))"
check "GraphQL failing twice, read a third time: two waits of 3s" call_count "^sleep 3$" 2

echo "== Copilot: each confirmation probe's failure counts on its own (R1-2)"
FAKE_GRAPHQL_FAIL="2-" FAKE_RR_FAIL="2-" run 5 --copilot-only --timeout 5
check "pending lists failing after the first read: exit 2" rc_is 2
check "pending lists failing after the first read: called unconfirmed" has "request could not be confirmed through either method"

FAKE_TIMELINE_FAIL="1-" run 5 --copilot-only --timeout 5
check "timeline failing: exit 2" rc_is 2
check "timeline failing: called unconfirmed" has "request could not be confirmed through either method"

echo "== gh's own HTTP error (JSON body, exit 1) is a failure, not a count of 0 (G2-1)"
FAKE_FAIL_STYLE=json FAKE_REVIEWS_FAIL_FROM=1 run 5 --wait-only --copilot-only --timeout 0
check "REST: exit 1" rc_is 1
check "REST: reported as a failed probe" has "probe failed (exit 1)"
check "REST: says the response may have arrived unseen" has "the last 1 Copilot probe(s) failed, so its response may have arrived unseen"

FAKE_FAIL_STYLE=json FAKE_GRAPHQL_FAIL="1 2 3" FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=2 run 5 --copilot-only --copilot-settle 0 --timeout 5
check "GraphQL: reported as a failed probe" has "GraphQL probe failed (exit 1)"
check "GraphQL: the pending list before the request is unknown, not absent" has "pending reviewers could not be read before the request"
check "GraphQL: exit 0 (confirmed by the timeline)" rc_is 0

echo "== Copilot: one pending list fails, the other answers (R1-2)"
FAKE_GRAPHQL_FAIL="2-" FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=2 run 5 --copilot-only --copilot-settle 0 --timeout 5
check "GraphQL failing, REST lists Copilot: confirmed by the pending list" has "confirmed (pending reviewer list (absent before the request))"
check "GraphQL failing, REST lists Copilot: exit 0" rc_is 0

FAKE_RR_FAIL="2-" FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=2 run 5 --copilot-only --copilot-settle 0 --timeout 5
check "REST failing, GraphQL lists Copilot: confirmed by the pending list" has "confirmed (pending reviewer list (absent before the request))"

FAKE_GRAPHQL_FAIL="1 2 3" FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=2 run 5 --copilot-only --copilot-settle 0 --timeout 5
check "GraphQL failing before the request, REST says absent: unknown, not absent" has "pending reviewers could not be read before the request"
check "GraphQL failing before the request, REST says absent: confirmed by the timeline instead" has "confirmed (timeline event)"
check "GraphQL failing before the request, REST says absent: exit 0" rc_is 0

echo "== parallel: Copilot unregistered but Codex responds"
FAKE_CODEX_COMMENT_AFTER=1 run 5 --request-codex --timeout 5
check "exit 2 (a request did not register) after Codex responded" rc_is 2
check "CODEX=responded" has "^CODEX=responded$"
check "COPILOT=unregistered" has "^COPILOT=unregistered$"
check "no DONE when a request never registered" hasnt "^DONE$"
check "Codex is asked before Copilot's confirmation starts" called_before "pr comment" "pr edit"

# Copilot unregistered (to be requested by hand) and Codex not answering: every
# wait-again command waits on both, like the manual request hint (R1-1).
FAKE_CODEX_SUMMARY=Running run 5 --request-codex --since 2026-09-20T00:00:00Z --timeout 60
check "unregistered, Codex Running: exit 2" rc_is 2
check "unregistered, Codex Running: the manual request hint waits on both" has "request-gate-review:   request-gate-review.sh 5 --wait-only --since 2026-09-20T00:00:00Z$"
check "unregistered, Codex Running: so does the Codex hint" has "Codex is still reviewing .* wait again with: request-gate-review.sh 5 --wait-only --since 2026-09-20T00:00:00Z$"
check "unregistered, Codex Running: nothing narrowed to Codex" hasnt "\-\-codex-only"

FAKE_COMMENTS_FAIL="1-" run 5 --request-codex --since 2026-09-20T00:00:00Z --timeout 0
check "unregistered, Codex probes failing: the hint waits on both" has "Codex poll(s) had a failed probe, .* wait again with: request-gate-review.sh 5 --wait-only --since 2026-09-20T00:00:00Z$"
check "unregistered, Codex probes failing: nothing narrowed to Codex" hasnt "\-\-codex-only"

echo "== --wait-only: nothing is requested"
FAKE_COPILOT_AFTER=1 FAKE_CODEX_AFTER=1 run 5 --wait-only --request-codex --since 2026-09-20T00:00:00Z --timeout 5
check "exit 0 when both respond" rc_is 0
check "--wait-only does not run gh pr edit" not_called "pr edit"
check "--wait-only does not POST" not_called "api -X"
check "--wait-only does not post @codex review" not_called "pr comment"
check "COPILOT=responded" has "^COPILOT=responded$"
check "CODEX=responded" has "^CODEX=responded$"
check "DONE" has "^DONE$"

echo "== stale review of another commit is not a response"
FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_STALE="$OLD" run 5 --copilot-only --timeout 1
check "exit 1 (timeout) when only a stale review exists" rc_is 1
check "COPILOT=timeout" has "^COPILOT=timeout$"
check "timeout reported" has "timed out waiting for a response"

echo "== Codex: posting @codex review fails twice"
FAKE_COMMENT_RC=1 run 5 --codex-only --request-codex --timeout 5
check "exit 2 when the Codex request could not be posted" rc_is 2
check "CODEX=request-failed" has "^CODEX=request-failed$"
check "two attempts were made" call_count "pr comment" 2
check "no wait for an unasked Codex" not_polled

echo "== Codex: auto-review repository (no --request-codex)"
FAKE_CODEX_AFTER=1 run 5 --codex-only --timeout 5
check "exit 0 on Codex's review of the head" rc_is 0
check "no @codex review without --request-codex" not_called "pr comment"

echo "== Codex: the no-findings note (issue comment after T) counts"
FAKE_CODEX_COMMENT_AFTER=1 run 5 --codex-only --request-codex --timeout 5
check "exit 0" rc_is 0
check "CODEX=responded" has "^CODEX=responded$"

echo "== Codex: the Running summary comment is not a response (saai-pi4t PR #5 / #6 G1)"
FAKE_CODEX_SUMMARY=Running run 5 --codex-only --request-codex --timeout 1
check "exit 1 (timeout) while the summary only says Running" rc_is 1
check "CODEX=timeout" has "^CODEX=timeout$"
check "the poll line shows the summary state" has "codex=0 codex-summary=Running@${HEAD:0:7}"
check "the timeout says Codex is still reviewing the head" has "Codex is still reviewing ${HEAD:0:7}"
check "the timeout says for how long Codex has been running" has "says Running, for [0-9][0-9]* min)"
check "past an hour it suggests going on without Codex" has "over 60 min. Going on without Codex is reasonable"
check "the wait-again command keeps the run's scope (--codex-only)" has "Codex is still reviewing .* wait again with: request-gate-review.sh 5 --wait-only --since [^ ]* --codex-only$"
check "and re-reading the threads before the next push" has "gate-threads.sh status 5 "

FAKE_CODEX_SUMMARY=Running FAKE_CODEX_SUMMARY_SINCE=now run 5 --codex-only --request-codex --timeout 1
check "a review running for minutes: the time is shown" has "says Running, for 0 min)"
check "a review running for minutes: no suggestion to go on" hasnt "Going on without Codex"

FAKE_CODEX_SUMMARY=Running FAKE_CODEX_AFTER=2 run 5 --codex-only --request-codex --timeout 120
check "Running summary, then a review of the head: exit 0" rc_is 0
check "CODEX=responded" has "^CODEX=responded$"
check "waited for the review (two polls)" call_count "sleep 60" 1

FAKE_CODEX_SUMMARY=Completed run 5 --codex-only --request-codex --timeout 1
check "a Completed summary alone is not a response (exit 1)" rc_is 1
check "the timeout points at the missing review, comment or thumbs-up" has "says Completed for ${HEAD:0:7}, but"

FAKE_CODEX_SUMMARY=Running FAKE_CODEX_SUMMARY_SHA="${OLD:0:7}" run 5 --codex-only --request-codex --timeout 1
check "a summary about another commit is not called a review of the head" hasnt "still reviewing"

echo "== Codex: a thumbs-up on the PR body after T counts (its no-findings sign)"
FAKE_CODEX_THUMBS=new run 5 --codex-only --request-codex --timeout 5
check "exit 0" rc_is 0
check "CODEX=responded" has "^CODEX=responded$"

FAKE_CODEX_THUMBS=old run 5 --codex-only --request-codex --since 2026-09-20T00:00:00Z --timeout 1
check "a thumbs-up from before T is an earlier round (exit 1)" rc_is 1

echo "== Copilot reviews the same head twice (PR #281 / #282): the wait goes on for --copilot-settle"
FAKE_COPILOT_AFTER=1 FAKE_COPILOT_SECOND_AFTER=3 run 5 --wait-only --copilot-only --timeout 900
check "exit 0" rc_is 0
check "announces the settle wait" has "every bot has responded; waiting 300s more"
check "announces the second review" has "another Copilot review of ${HEAD:0:7} arrived (2 in all)"
check "the second review restarts the window (2 + 5 polls of 60s)" call_count "sleep 60" 7
check "COPILOT=responded" has "^COPILOT=responded$"
check "DONE" has "^DONE$"

FAKE_COPILOT_AFTER=1 run 5 --wait-only --copilot-only --timeout 900
check "one review: exit 0 after the window" rc_is 0
check "one review: waited the 300s window (5 x 60s)" call_count "sleep 60" 5
check "one review: no second review announced" hasnt "another Copilot review"

FAKE_COPILOT_AFTER=1 run 5 --wait-only --copilot-only --copilot-settle 0
check "--copilot-settle 0: exit 0" rc_is 0
check "--copilot-settle 0: stops at the first response" not_called "sleep 60"
check "--copilot-settle 0: no settle message" hasnt "waiting 0s more"

# --copilot-settle 0 with Codex waited on: Copilot answers (probe 1), its probes
# fail while Codex is waited for (3, 5), Codex answers (6). The wait for Codex
# still announces a second Copilot review, so the warning stays (issue #21, R1-L3).
FAKE_COPILOT_AFTER=1 FAKE_REVIEWS_FAIL_AT="3 5" FAKE_CODEX_AFTER=6 run 5 --wait-only --copilot-settle 0 --timeout 900
check "--copilot-settle 0, Codex waited on: exit 0" rc_is 0
check "--copilot-settle 0, Codex waited on: DONE" has "^DONE$"
check "--copilot-settle 0, Codex waited on: the failed probes are warned about" has "the last 2 Copilot probe(s) failed after its review was seen, so a second Copilot review of ${HEAD:0:7} may have been missed"

FAKE_COPILOT_AFTER=1 FAKE_CODEX_AFTER=12 run 5 --wait-only --timeout 900
check "Copilot first, Codex 5 polls later: exit 0" rc_is 0
check "the time waiting for Codex counts towards the window (5 polls, not 10)" call_count "sleep 60" 5
check "no settle wait left once Codex answered" hasnt "every bot has responded; waiting"
check "no failed probe: no warning about a missed second review" hasnt "may have been missed"

echo "== A probe fails after the bots answered, past the deadline (jp4wc-pro PR #98 G1): the responses are kept"
FAKE_COPILOT_AFTER=1 FAKE_REVIEWS_FAIL_FROM=2 run 5 --wait-only --copilot-only --timeout 0
check "Copilot: exit 0" rc_is 0
check "Copilot: the failed probes are reported" has "probe failed"
check "Copilot: no timeout" hasnt "timed out waiting"
check "Copilot: waited the whole settle window (5 x 60s)" call_count "sleep 60" 5
check "Copilot: COPILOT=responded" has "^COPILOT=responded$"
check "Copilot: the failed settle polls are warned about" has "the last 5 Copilot probe(s) failed after its review was seen, so a second Copilot review of ${HEAD:0:7} may have been missed"
check "Copilot: DONE" has "^DONE$"

# Two reviews probes per poll (Copilot, then Codex's review): both answered in the first.
FAKE_COPILOT_AFTER=1 FAKE_CODEX_AFTER=1 FAKE_REVIEWS_FAIL_FROM=3 run 5 --wait-only --timeout 0
check "both bots: exit 0" rc_is 0
check "both bots: no timeout" hasnt "timed out waiting"
check "both bots: CODEX=responded" has "^CODEX=responded$"
check "both bots: DONE" has "^DONE$"
check "both bots: the failed settle polls are warned about" has "the last 5 Copilot probe(s) failed after its review was seen"
check "both bots: nothing said about Codex, which had answered" hasnt "Codex poll(s) had a failed probe"

FAKE_REVIEWS_FAIL_FROM=1 run 5 --wait-only --copilot-only --timeout 0
check "no response ever seen: still a timeout (exit 1)" rc_is 1
check "no response ever seen: COPILOT=timeout" has "^COPILOT=timeout$"
check "no response ever seen: says the response may have arrived unseen" has "the last 1 Copilot probe(s) failed, so its response may have arrived unseen"
check "no response ever seen: not about a second review" hasnt "second Copilot review"
check "no response ever seen: the wait-again command keeps the run's scope (--copilot-only)" has "wait again with: request-gate-review.sh 5 --wait-only --since [^ ]* --copilot-only$"

# Both bots waited on: Copilot answered, Codex did not and its probes failed. The
# command waits on both again (issue #21, R1-L2): --codex-only would drop what
# is left of the settle window, and Copilot's review counts again at once.
FAKE_COPILOT_AFTER=1 FAKE_COMMENTS_FAIL="1-" run 5 --wait-only --timeout 0
check "both waited, Codex missing: exit 1" rc_is 1
check "both waited, Codex missing: COPILOT=responded" has "^COPILOT=responded$"
check "both waited, Codex missing: the wait-again command has no bot flag" has "Codex poll(s) had a failed probe, .* wait again with: request-gate-review.sh 5 --wait-only --since [^ ]*$"
check "both waited, Codex missing: not narrowed to Codex" hasnt "wait again with: .*--codex-only"

echo "== The settle wait: probes fail, then answer again (issue #11)"
FAKE_COPILOT_AFTER=1 FAKE_REVIEWS_FAIL_AT="2 3" FAKE_COPILOT_SECOND_AFTER=4 run 5 --wait-only --copilot-only --timeout 900
check "recovered, second review: exit 0" rc_is 0
check "recovered, second review: the failures are reported" has "probe failed"
check "recovered, second review: announced" has "another Copilot review of ${HEAD:0:7} arrived (2 in all)"
check "recovered, second review: the window restarts (3 + 5 polls of 60s)" call_count "sleep 60" 8
check "recovered, second review: no warning, the probe that answered saw it" hasnt "may have been missed"
check "recovered, second review: DONE" has "^DONE$"

FAKE_COPILOT_AFTER=1 FAKE_REVIEWS_FAIL_AT="2 3" run 5 --wait-only --copilot-only --timeout 900
check "recovered, no second review: exit 0" rc_is 0
check "recovered, no second review: the window is not restarted (5 x 60s)" call_count "sleep 60" 5
check "recovered, no second review: no warning" hasnt "may have been missed"

FAKE_COPILOT_AFTER=1 FAKE_REVIEWS_FAIL_AT="2 3" FAKE_REVIEWS_FAIL_FROM=5 run 5 --wait-only --copilot-only --timeout 900
check "recovered, then failing to the end: exit 0" rc_is 0
check "recovered, then failing to the end: warned with only the failures since the last answer" has "the last 2 Copilot probe(s) failed after its review was seen"

echo "== Codex: probes that fail while waiting (issue #11)"
FAKE_REVIEWS_FAIL_FROM=1 run 5 --wait-only --codex-only --timeout 0
check "reviews probe failing, no response: exit 1" rc_is 1
check "reviews probe failing, no response: CODEX=timeout" has "^CODEX=timeout$"
check "reviews probe failing, no response: says the response may have arrived unseen" has "the last 1 Codex poll(s) had a failed probe"
check "reviews probe failing, no response: the wait-again command keeps the run's scope (--codex-only)" has "wait again with: request-gate-review.sh 5 --wait-only --since [^ ]* --codex-only$"

# --timeout 120 is two sleeps of 60s, so three polls: the wait also ends on
# the sleeps, and the fake sleep returns at once (issue #21, R1-L4).
FAKE_REVIEWS_FAIL_AT="1" run 5 --wait-only --codex-only --timeout 120
check "reviews probe failing once, then answering: exit 1" rc_is 1
check "reviews probe failing once, then answering: three polls (2 x 60s)" call_count "^sleep 60$" 2
check "reviews probe failing once, then answering: the failure is reported" has "probe failed"
check "reviews probe failing once, then answering: no hint, the later polls answered" hasnt "Codex poll(s) had a failed probe"

for probe in COMMENTS REACTIONS; do
	export "FAKE_${probe}_FAIL=1-"
	run 5 --wait-only --codex-only --timeout 0
	unset "FAKE_${probe}_FAIL"
	check "$probe probe failing, no response: exit 1" rc_is 1
	check "$probe probe failing, no response: CODEX=timeout (the status lines: no F in the arithmetic)" has "^CODEX=timeout$"
	check "$probe probe failing, no response: says the response may have arrived unseen" has "the last 1 Codex poll(s) had a failed probe"
done

FAKE_REVIEWS_FAIL_FROM=1 FAKE_CODEX_COMMENT_AFTER=1 run 5 --wait-only --codex-only --timeout 5
check "reviews probe failing, Codex's note found: exit 0" rc_is 0
check "reviews probe failing, Codex's note found: CODEX=responded" has "^CODEX=responded$"
check "reviews probe failing, Codex's note found: no hint" hasnt "Codex poll(s) had a failed probe"

echo "== Copilot already pending before the run (leftover request)"
# The review comes at the 30th reviews probe: --timeout must cover the polls
# up to it (the wait also ends on the sleeps, 60s each).
FAKE_PENDING_INITIAL=1 FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=30 run 5 --copilot-only --timeout 1800
check "exit 0 once the review arrives" rc_is 0
check "warns that presence cannot confirm" has "already listed as pending"
check "confirmed by the post-request timeline event, not by presence" has "confirmed (timeline event)"

FAKE_PENDING_INITIAL=1 FAKE_EDIT_RC=1 FAKE_COPILOT_AFTER=40 run 5 --copilot-only --timeout 1800
check "leftover pending + accepted REST re-request: exit 0 on the review" rc_is 0
check "explains why the unconfirmed re-request is waited on" has "already pending before this run and the re-request was accepted"
check "COPILOT=responded" has "^COPILOT=responded$"

echo "== --wait-ci: the workflow run of the head is waited on, even while only queued"
FAKE_RUNS=pass FAKE_RUNS_PENDING=2 FAKE_CI=none FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=2 run 5 --copilot-only --wait-ci --timeout 5
check "exit 0" rc_is 0
check "CI=passed" has "^CI=passed$"
check "polled the runs until none was pending (3 calls)" call_count "actions/runs" 3
check "a queued run is a run: gh pr checks is not consulted" not_called "pr checks"
check "waited 20s between polls" call_count "sleep 20" 2
check "a skipped run does not hold the wait" has "CI passed (2 workflow run(s)"
check "the run is waited on before Copilot is asked" called_before "actions/runs" "pr edit"
check "DONE" has "^DONE$"

echo "== --wait-ci: a failed run stops before any request and names the failed jobs"
FAKE_RUNS=fail run 5 --request-codex --wait-ci --timeout 5
check "exit 3" rc_is 3
check "CI=failed" has "^CI=failed$"
check "names the run" has "CI (failure, run 77)"
check "names the failed job, not the passed or skipped ones" has "PHPUnit (PHP 8.3, WC 10.0, HPOS off): failure"
check "passed jobs are not listed" hasnt "PHPCS: success"
check "points at the rerun for a setup failure" has "gh run rerun 77 --failed"
check "Copilot is not asked" not_called "pr edit"
check "Codex is not asked" not_called "pr comment"
check "no DONE" hasnt "^DONE$"

echo "== --ci-timeout: a run still queued -> exit 3"
FAKE_RUNS=pass FAKE_RUNS_PENDING=99 run 5 --copilot-only --ci-timeout 40
check "exit 3" rc_is 3
check "CI=timeout" has "^CI=timeout$"
check "bounded by --ci-timeout (2 x 20s)" call_count "sleep 20" 2
check "Copilot is not asked" not_called "pr edit"

echo "== --wait-ci: the PR head moved during the wait -> exit 3"
FAKE_RUNS=pass FAKE_HEAD_MOVES_TO="$OLD" run 5 --copilot-only --wait-ci
check "exit 3" rc_is 3
check "CI=head-moved" has "^CI=head-moved$"
check "names both heads" has "moved from ${HEAD:0:7} to ${OLD:0:7}"
check "Copilot is not asked" not_called "pr edit"

echo "== --wait-ci: checks finish green, then the request goes out (no Actions run: gh pr checks decides)"
FAKE_CI_PENDING=2 FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=2 run 5 --copilot-only --wait-ci --timeout 5
check "exit 0" rc_is 0
check "CI=passed" has "^CI=passed$"
check "polled the checks until none was pending (3 calls)" call_count "pr checks" 3
check "waited 20s between CI polls" call_count "sleep 20" 2
check "the checks are waited on before Copilot is asked" called_before "pr checks" "pr edit"
check "a skipped check does not hold the wait" has "CI passed (3 checks)"
check "DONE" has "^DONE$"

echo "== --wait-ci: a failed check stops the run before any request"
FAKE_CI=fail FAKE_CI_PENDING=1 run 5 --request-codex --wait-ci --timeout 5
check "exit 3" rc_is 3
check "CI=failed" has "^CI=failed$"
check "names the failed check" has "test (fail)"
check "Copilot is not asked" not_called "pr edit"
check "Codex is not asked" not_called "pr comment"
check "no response wait" not_polled
check "no DONE" hasnt "^DONE$"

echo "== --wait-ci: a failure while other checks still run stops at once"
FAKE_CI=pending FAKE_CI_EARLY_FAIL=1 run 5 --copilot-only --wait-ci
check "exit 3" rc_is 3
check "CI=failed" has "^CI=failed$"
check "one poll, no wait for the pending check" call_count "pr checks" 1
check "no CI sleep" not_called "sleep 20"

echo "== --wait-ci: no check ever appears -> exit 3 (not reported as passed)"
FAKE_CI=none run 5 --copilot-only --wait-ci
check "exit 3" rc_is 3
check "CI=none" has "^CI=none$"
check "gh's own message is shown" has "no checks reported"
check "reported as neither run nor check" has "no workflow run and no check appeared"
check "gave up after the 180s appear budget (9 x 20s)" call_count "sleep 20" 9
check "Copilot is not asked" not_called "pr edit"
check "no conflict is claimed" hasnt "conflicts with its base"
check "a repository with workflows is not called CI-less" hasnt "no GitHub Actions workflow at all"

echo "== --wait-ci: no check, and the repository has no workflow of its own -> exit 3, saying so"
FAKE_CI=none FAKE_WORKFLOWS=dynamic run 5 --copilot-only --wait-ci
check "exit 3" rc_is 3
check "CI=none" has "^CI=none$"
check "the missing CI is named, with what to do" has "has no GitHub Actions workflow at all: if it has no CI, request without --wait-ci"
check "Copilot is not asked" not_called "pr edit"

echo "== --wait-ci: the workflows API fails -> no claim that the repository has no CI"
FAKE_CI=none FAKE_WORKFLOWS=error run 5 --copilot-only --wait-ci
check "exit 3" rc_is 3
check "an API error is not read as no workflow" hasnt "no GitHub Actions workflow at all"

echo "== --ci-only: a Copilot code review run on the head is not CI"
FAKE_RUNS=dynamic FAKE_CI=none FAKE_WORKFLOWS=dynamic run 5 --ci-only
check "exit 3, not a pass" rc_is 3
check "CI=none" has "^CI=none$"
check "not reported as passed" hasnt "CI passed"

echo "== reviews of the head that arrived after T but before the script started still count"
FAKE_REVIEWS_AT=2026-01-01T00:00:10Z run 5 --wait-only --since 2026-01-01T00:00:00Z --copilot-settle 0 --timeout 40
check "exit 0" rc_is 0
check "COPILOT=responded" has "^COPILOT=responded$"
check "CODEX=responded" has "^CODEX=responded$"
FAKE_REVIEWS_AT=2026-01-01T00:00:00Z run 5 --wait-only --since 2026-01-01T00:00:00Z --copilot-settle 0 --timeout 40
check "a review submitted in the second of T counts (inclusive)" rc_is 0

echo "== the same head asked again: the previous round's reviews are no response"
FAKE_REVIEWS_BEFORE_T=1 run 5 --wait-only --since "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --timeout 40
check "exit 1 (no response yet)" rc_is 1
check "COPILOT=timeout" has "^COPILOT=timeout$"
check "CODEX=timeout" has "^CODEX=timeout$"

echo "== --ci-only: no run because the PR conflicts -> the conflict is named"
FAKE_CI=none FAKE_MERGEABLE=CONFLICTING run 5 --ci-only
check "exit 3" rc_is 3
check "CI=none" has "^CI=none$"
check "the conflict is named" has "conflicts with its base"

echo "== --ci-timeout: checks still running -> exit 3"
FAKE_CI=pending run 5 --copilot-only --ci-timeout 40
check "exit 3" rc_is 3
check "CI=timeout" has "^CI=timeout$"
check "--ci-timeout implies --wait-ci and bounds the wait (2 x 20s)" call_count "sleep 20" 2
check "Copilot is not asked" not_called "pr edit"

echo "== --ci-only: waits for the run of the head, then stops without asking anyone"
FAKE_RUNS=pass FAKE_RUNS_PENDING=2 FAKE_CI=none run 5 --ci-only
check "exit 0" rc_is 0
check "CI=passed" has "^CI=passed$"
check "polled the runs until none was pending (3 calls)" call_count "actions/runs" 3
check "Copilot is not asked" not_called "pr edit"
check "Codex is not asked" not_called "pr comment"
check "no T (nothing was requested)" hasnt "^T="
check "no response wait" not_polled
check "COPILOT=not-waited" has "^COPILOT=not-waited$"
check "CODEX=not-waited" has "^CODEX=not-waited$"
check "DONE" has "^DONE$"

echo "== --ci-only: a failed run -> exit 3, no DONE"
FAKE_RUNS=fail run 5 --ci-only
check "exit 3" rc_is 3
check "CI=failed" has "^CI=failed$"
check "no DONE" hasnt "^DONE$"

echo "== --ci-only: --ci-timeout bounds the wait"
FAKE_RUNS=pass FAKE_RUNS_PENDING=99 run 5 --ci-only --ci-timeout 40
check "exit 3" rc_is 3
check "CI=timeout" has "^CI=timeout$"
check "bounded by --ci-timeout (2 x 20s)" call_count "sleep 20" 2

echo "== --ci-only with a bot flag is rejected (nothing is asked)"
for flag in --wait-only --request-codex --copilot-only --codex-only; do
	run 5 --ci-only "$flag"
	check "--ci-only $flag rejected" rc_is 64
	check "--ci-only $flag: names the flag" has "drop $flag"
	check "--ci-only $flag: nothing asked" not_called "gh"
done

echo "== without --wait-ci the checks are not looked at"
FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=1 run 5 --copilot-only --timeout 5
check "gh pr checks is not called" not_called "pr checks"
check "CI=not-waited" has "^CI=not-waited$"

echo "== T defaults to now when --since is absent"
FAKE_EDIT_REGISTERS=1 FAKE_COPILOT_AFTER=1 run 5 --copilot-only --timeout 5
iso_t() { grep -Eq '^T=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' <<<"$OUT"; }
check "T printed in ISO 8601 UTC" iso_t

# A real checkout for the head catch-up: branch feat/x with commits A and B,
# B pushed to a bare origin (so HEAD equals its upstream).
TOP="$PWD"
R="$W/repo"
G() { git -C "$R" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
git init -q --bare "$W/origin.git"
git init -q -b feat/x "$R"
G commit -q --allow-empty -m a
A="$(G rev-parse HEAD)"
G commit -q --allow-empty -m b
B="$(G rev-parse HEAD)"
G remote add origin "$W/origin.git"
G push -q -u origin feat/x
cd "$R" || exit 1

echo "== the PR head lags the push this checkout just made: wait for it (jp4wc-pro PR #86)"
FAKE_HEAD="$A" FAKE_HEAD_MOVES_TO="$B" FAKE_RUNS=pass run 5 --ci-only
check "lag: exit 0" rc_is 0
check "lag: CI=passed" has "^CI=passed$"
check "lag: not head-moved" hasnt "head-moved"
check "lag: says the PR is behind the pushed HEAD" has "behind the pushed HEAD ${B:0:7}"
check "lag: the CI wait follows the pushed HEAD" has "(head ${B:0:7})"
check "lag: one 5s look" call_count "^sleep 5$" 1

echo "== the PR head never takes the push: bounded, then the PR's own head"
FAKE_HEAD="$A" FAKE_RUNS=pass run 5 --ci-only
check "never: exit 0" rc_is 0
check "never: says it goes on with the PR's head" has "going on with the PR's head"
check "never: bounded (12 x 5s)" call_count "^sleep 5$" 12
check "never: the CI wait is on the PR's head" has "(head ${A:0:7})"

echo "== the PR head is the checkout's HEAD: nothing to wait for"
FAKE_HEAD="$B" FAKE_RUNS=pass run 5 --ci-only
check "in step: exit 0" rc_is 0
check "in step: no catch-up wait" not_called "^sleep 5$"
check "in step: the PR's branch is not even asked" not_called "headRefName"

echo "== the checkout is on another branch than the PR's: no wait"
FAKE_HEAD="$A" FAKE_BRANCH=feat/other FAKE_RUNS=pass run 5 --ci-only
check "other branch: exit 0" rc_is 0
check "other branch: no catch-up wait" not_called "^sleep 5$"
check "other branch: the CI wait is on the PR's head" has "(head ${A:0:7})"

echo "== the PR's head is a commit this checkout does not have (pushed from elsewhere): no wait"
FAKE_HEAD="$OLD" FAKE_RUNS=pass run 5 --ci-only
check "unknown head: exit 0" rc_is 0
check "unknown head: no catch-up wait" not_called "^sleep 5$"
check "unknown head: the CI wait is on the PR's head" has "(head ${OLD:0:7})"

echo "== the checkout has a commit it has not pushed: no wait"
G commit -q --allow-empty -m c
FAKE_HEAD="$B" FAKE_RUNS=pass run 5 --ci-only
check "unpushed: exit 0" rc_is 0
check "unpushed: no catch-up wait" not_called "^sleep 5$"
check "unpushed: the PR's branch is not even asked" not_called "headRefName"
check "unpushed: the CI wait is on the PR's head" has "(head ${B:0:7})"
cd "$TOP" || exit 1

echo
echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
