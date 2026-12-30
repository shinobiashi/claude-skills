#!/usr/bin/env bash
#
# Helper for dev-cycle's bot gate: request the Copilot / Codex review of the
# PR's current head and wait for each bot's ACTUAL response to that head.
#
# Lessons baked in from real gate rounds (jp4wc-rakusync PR #4-#11 and
# omotegae-project, 2026-09-18..24):
#
# - Requesting Copilot through the REST reviewers endpoint with the login
#   `Copilot` returns 201 but, from about 2026-09-21 on, registered the
#   request only about one time in six: no `review_requested` timeline
#   event, no pending reviewer, and no review ever came — while the same
#   request made from the web UI registered every single time. `Copilot` is
#   not an identifier GitHub documents. The documented ones are
#   `gh pr edit <pr> --add-reviewer @copilot` (gh >= 2.88; the same GraphQL
#   mutation the web UI uses) and, for REST, the login
#   `copilot-pull-request-reviewer[bot]`. This script tries them in that
#   order and confirms each attempt before trusting it.
# - Registration is confirmed, never assumed. A request that silently never
#   registered used to cost a full --timeout (15 minutes) before anyone
#   noticed. Evidence that an attempt registered is any of: Copilot in the
#   PR's pending reviewers (GraphQL `reviewRequests` or REST
#   `requested_reviewers`; counted only when Copilot was absent before the
#   attempt, since a leftover request from an earlier round looks the same),
#   a `review_requested` timeline event stamped at or after the attempt (the
#   timeline endpoint can lag several minutes, so it is never the only
#   source), or a Copilot review of the current head submitted after the
#   attempt. Each method gets 90s to confirm; after both, evidence is
#   polled for a further grace period (5 minutes from the first attempt in
#   total: the timeline can lag that long, and a real review usually lands
#   within it). Still nothing → exit 2, with the manual fallback (request
#   in the UI, then rerun with --wait-only) spelled out on stderr.
# - Both bots have taken well over an hour to respond at times, so the wait
#   matches a response to the current commit by the review's `commit_id`
#   — a delayed review of an *older* push landing inside this round's wait
#   window would otherwise pass as a fresh response — and, since a round
#   can be asked again on the same head, by a submission at or after T.
#   A T in the future (a hand-made one, say) therefore shows as a TIMEOUT.
#   Codex additionally counts as responded when it posts an issue
#   comment after T (its "Didn't find any major issues" note has no review
#   object) or puts 👍 on the PR body after T (its documented no-findings
#   sign).
# - Codex's "Codex Review Summary" comment (marked
#   `<!-- codex-pull-request-review-summary -->`) is a status board, not a
#   response: it appears as "🔄 Running" the moment Codex starts, and is
#   edited to "✅ Completed" a few seconds after the real response
#   lands. It used to count as a response, so on a PR's first request the
#   wait ended while Codex was still running (saai-pi4t PR #5 and #6,
#   2026-10-06). It is excluded from the count; its state is shown in each
#   poll line and explained on a timeout.
# - Codex is only asked for when `--request-codex` is given: on
#   repositories where Codex auto-reviews every push, posting "@codex
#   review" just yields a "connect a Codex account" reply, and the
#   auto-review of the current head is what gets waited on. When the post
#   itself fails twice, Codex is not waited for — nothing was asked.
# - Requests go out before any waiting, Codex first (its request is one
#   comment; Copilot's confirmation can take up to 90s per method).
# - `--wait-ci` waits for the CI of the current head before asking anything,
#   so a turn no longer needs a hand-written wait loop in front of this
#   script (jp4wc-rakusync PR #14 wrote the same loop five times;
#   saai-signal-mail PR #8 six). It follows the GitHub Actions workflow runs
#   of the head sha, which exist from the moment the push registers, even
#   while they wait for a runner — `gh pr checks` says "no checks" until a
#   job starts, which once read a 20-minute runner backlog as "CI did not
#   start". A repository without Actions falls back to `gh pr checks`. A red
#   run stops the wait before any request: a bot asked to review a commit
#   whose CI failed reviews code that is about to change. "No run and no
#   check ever appeared" is reported as its own failure, never as "passed".
# - `--ci-only` is the same CI wait with nothing requested and no bot waited
#   on: for the push after the last gate round, and for the record commits
#   (Step 5, Step 8). A hand-written loop there passed a short sha to
#   `gh run list --commit`, which matches only the full sha, and kept
#   waiting for a CI that had long been green (wcpdf-jp-v1 PR #33,
#   2026-10-18).
# - Copilot can review the same head twice, the second review a few minutes
#   after the first (Japanized-for-WooCommerce PR #281 and #282, 2026-10-23:
#   3 and 4 minutes later, with a new finding). The wait used to end on the
#   first one, and the second was caught only because the thread count was
#   read again before triage. Once every bot has responded, the wait goes on
#   until --copilot-settle seconds (default 300) have passed since the last
#   Copilot review of the head was seen; another review restarts that
#   window and is announced. Time spent waiting for Codex counts towards
#   it, so the window adds nothing when Codex answers later anyway.
# - Codex has stayed "Running" for well over an hour (1h46m for one review
#   on Japanized-for-WooCommerce PR #282, 2026-10-23). A timeout now says for
#   how long its summary comment has said Running, and past
#   CODEX_LONG_RUN minutes suggests going on without it, re-reading the
#   threads right before the next push so that a late review is not missed.
# - GitHub can take a few seconds to move a PR's head to a commit that was
#   just pushed. Read right after the push, the head was still the commit
#   before it: the CI wait saw that commit's green CI, read the head again
#   and stopped with CI=head-moved (jp4wc-pro PR #86, 2026-11-14: the
#   --ci-only after the final record commit; the rerun passed), and a bot
#   wait would match reviews against the old commit. When this checkout is
#   on the PR's branch, its HEAD is pushed (equal to its upstream) and the
#   PR's head is an ancestor of it, the PR is only behind the push, and the
#   script waits up to HEAD_CATCHUP seconds for the PR to show it. Anything
#   else (unpushed commits, another branch, no checkout) keeps the PR's
#   head, and so does a PR that never catches up: the push then went
#   somewhere the PR does not follow, and the PR's head is what CI and the
#   bots see. Said on stderr.
# - A probe can fail (jp4wc-pro PR #98 G1, 2026-11-22: four jq `Invalid
#   numeric literal` in a row after the machine slept past the deadline).
#   Every failure used to read as 0, and the settle wait took that for "no
#   response": a round whose bots had both answered ended as a timeout. A
#   response once seen is now kept, and each caller decides what a failure
#   (probe_raw prints F) means where it is:
#   * the pending list read before the request is unknown, not "absent": an
#     absent-to-present change is what confirms a request, and a leftover
#     request would pass as this one. It is read up to PENDING_READS times
#     first, so that one failure does not make it unknown. When nothing else
#     confirms, the list is read again: Copilot listed → waited on, as when
#     it was already pending; not listed → exit 2.
#   * the confirmation looks and the response wait keep looking: a failure
#     is "nothing this time". But when the last look before giving up (exit
#     2, a timeout, the end of the settle wait) had a failed probe, stderr
#     says what it may have hidden: a registered request, a response,
#     Copilot's second review. Exit status and status lines do not change.
#   * a probe that answers counts every review up to then, so failures are
#     counted only since the last probe that answered (PR #6 counted them
#     all, and warned of a second review it had in fact seen).
# - Copilot also reviews pushes nobody asked it to review, record commits
#   included. On saai-knowledge PR #123 (2026-12-21) both bots had converged
#   when a review with a finding arrived for the record commit, already behind
#   the head by then: the final report was about to say "converged", because
#   the wait before it was for the CI only. With --since, --ci-only goes on
#   after the CI and waits for those reviews. They count whatever their
#   commit. GitHub asks for the review of a push once the review before it is
#   in, so the wait is measured from the last review seen, not from the push.
#   From the request to the review it took 2m21s to 4m57s (the 30 reviews of
#   7 PRs, 2026-12-21..30), too close to the 300s of --copilot-settle to stop
#   there while Copilot is still listed as a pending reviewer.
#
# Usage:
#   request-gate-review.sh <PR> [--copilot-only|--codex-only] [--request-codex]
#                          [--wait-only] [--timeout SECONDS] [--since TIMESTAMP]
#                          [--wait-ci] [--ci-timeout SECONDS]
#                          [--copilot-settle SECONDS]
#   request-gate-review.sh <PR> --ci-only [--ci-timeout SECONDS]
#                          [--since TIMESTAMP [--copilot-settle SECONDS]
#                          [--timeout SECONDS]]
#
#   --wait-only   request nothing; only wait for the responses. For after a
#                 manual request in the UI (exit 2), or to resume a wait that
#                 timed out (exit 1). Pass the original run's --since.
#   --timeout     how long to wait for the responses once the requests are
#                 out (default 900). Ends at that many seconds of the clock
#                 or of the sleeps between the polls, whichever comes first
#                 (the clock, in a real run).
#   --wait-ci     first wait until the CI of the PR's head has finished;
#                 request only when it passed. Polled every 20s through the
#                 workflow runs of the head sha (`gh api
#                 repos/{owner}/{repo}/actions/runs?head_sha=…`), with
#                 `gh pr checks` as the fallback when the repository has no
#                 Actions run for that sha. A failed or cancelled run stops
#                 the wait at once and lists the run's failed jobs with the
#                 `gh run rerun <id> --failed` to use when a job died in
#                 setup (runner, network, image build) rather than in the
#                 code. Exit 3 when CI failed, when no run and no check
#                 appeared within 180s (saying so when the repository has no
#                 Actions workflow at all: drop the wait there), when the PR head changed during the
#                 wait, or when CI was still running after --ci-timeout
#                 (default 2700s = 45 min: a 15-minute pipeline plus a runner
#                 backlog; giving --ci-timeout implies --wait-ci). Size the
#                 outer background timeout to --ci-timeout + 5 min + --timeout.
#   --copilot-settle
#                 once every bot has responded, keep waiting until this many
#                 seconds have passed since the last Copilot review of the head
#                 was seen (default 300; 0 = stop at the first response). A
#                 further review restarts the window. Counted in sleeps, and
#                 the time spent waiting for Codex counts towards it.
#   --ci-only     only the --wait-ci wait: request nothing, wait for no bot.
#                 Exit 0 with CI=passed and DONE when the CI of the head
#                 passed, 3 otherwise (as --wait-ci). Not combined with
#                 --copilot-only, --codex-only, --request-codex or
#                 --wait-only (exit 64). Size the outer background timeout
#                 to --ci-timeout + 1 min.
#   --ci-only --since TIMESTAMP
#                 when the CI passed, or none appeared (a push of docs only
#                 may start none), also wait for the Copilot reviews
#                 submitted at or after TIMESTAMP, of any commit: until
#                 --copilot-settle seconds have passed since the last new one
#                 was seen (or since the CI wait ended), and then for as long
#                 as a review is still owed (or that cannot be read), up to
#                 --timeout seconds after the CI wait. Owed: Copilot is a
#                 pending reviewer, or its last `review_requested` timeline
#                 event is newer than its last review. The pending lists
#                 alone are not enough: they never showed the request that a
#                 push makes by itself (claude-skills PR #124, 2026-12-30:
#                 empty from 16 s after it until the review). A review
#                 that arrives by then restarts the window, so the wait can
#                 end up to --copilot-settle seconds later than that.
#                 --copilot-settle 0 looks once. Every review since TIMESTAMP
#                 is counted, those already judged too: tell them apart by
#                 the ID in the URL. Neither the reviews nor a failure to
#                 read them changes the exit status: read the COPILOT-AUTO
#                 line. Add 30 min to the outer background timeout.
#
# Prints `T=<UTC timestamp>` once the requests are out — record it, it is
# what `gate-threads.sh list/status/bodies` needs to identify this round's
# new findings. Pass `--since` with the time of the push that started this
# round (captured once, right before `git push`) instead of letting this
# default to "now": Codex reviews automatically on push and this script
# only runs after the CI wait, so its review of the current commit can
# already exist, with a comment timestamp earlier than "now" — and
# `gate-threads.sh list <PR> <T>` would then filter those findings out as
# not being new. A cutoff from before the push has no such gap, since
# nothing either bot does in response to it can predate the push itself.
#
# Ends with one status line per bot and one for CI, then `DONE` only on success:
#   COPILOT=responded|timeout|unregistered|not-waited
#   CODEX=responded|timeout|request-failed|not-waited
#   CI=passed|failed|none|timeout|head-moved|not-waited
# and, with --ci-only --since, one more:
#   COPILOT-AUTO=<n> reviews, <m> with findings   findings in the review body, as `gate-threads.sh
#                                                 bodies` sees them; the URLs of the m are printed
#                                                 above. Threads are not looked at: see `list`.
#                                                 With ", still pending" at the end, a review was still
#                                                 owed when --timeout ran out; with ", pending unknown",
#                                                 that could not be read then. A review may still come
#                                                 in both cases
#   COPILOT-AUTO=unread       the reviews could not be read, or TIMESTAMP is in the future (stderr
#                             says which): not "none"
#   COPILOT-AUTO=not-waited   the CI failed, was still running, or the head moved
#
# Exit status:
#   0  every bot being waited on responded to the current head (--ci-only:
#      the CI of the head passed)
#   1  the request was made and confirmed, but a bot did not respond within
#      --timeout (default 900s). Not "no findings": rerun with --wait-only
#      later, or proceed and re-check with fix-copilot-review afterwards
#   2  a request could not be made or never registered: Copilot confirmed
#      through neither method (request it in the UI, then --wait-only; when
#      stderr says "could not be confirmed", a probe failed, so first look
#      at the PR: Copilot awaiting review, or a review of the head
#      submitted at or after T, means only --wait-only), or
#      the "@codex review" comment could not be posted. Returned within a
#      few minutes when nothing else is waited on; when the other bot is
#      waited on, that wait runs first and the status lines say which bot
#      responded
#   3  --wait-ci: CI did not pass (a run or check failed or was cancelled,
#      no run and no check appeared, the PR head moved during the wait, or
#      CI was still running at --ci-timeout). Nothing was requested; the CI
#      line says which
#
# Worst case: --ci-timeout (with --wait-ci), then about 5 minutes of
# requesting/confirming plus --timeout, plus --copilot-settle for each
# Copilot review of the head that arrives after the others have responded.
# Requires `jq` (not bundled with `gh`) and gh 2.88+ (for `@copilot`).
# --ci-only --since also needs gate-threads.sh of the fix-copilot-review skill
# next to this one (or GATE_THREADS, its path).
set -euo pipefail

pr="${1:?PR number required}"
shift
case "$pr" in
	''|*[!0-9]*) echo "request-gate-review: PR must be a number, got: $pr" >&2; exit 64 ;;
esac

want_copilot=1
want_codex=1
request_codex=0
wait_only=0
timeout=900
since=""
wait_ci=0
ci_timeout=2700
ci_only=0
copilot_settle=300
bot_flags=""

while [ $# -gt 0 ]; do
	case "$1" in
		--copilot-only) want_codex=0; bot_flags="$bot_flags $1" ;;
		--codex-only) want_copilot=0; bot_flags="$bot_flags $1" ;;
		--request-codex) request_codex=1; bot_flags="$bot_flags $1" ;;
		--wait-only) wait_only=1; bot_flags="$bot_flags $1" ;;
		--ci-only) ci_only=1; wait_ci=1 ;;
		--timeout)
			shift
			timeout="${1:?--timeout requires a value}"
			case "$timeout" in
				''|*[!0-9]*) echo "request-gate-review: --timeout wants a positive integer, got: $timeout" >&2; exit 64 ;;
			esac
			;;
		--since) shift; since="${1:?--since requires a UTC timestamp}" ;;
		--copilot-settle)
			shift
			copilot_settle="${1:?--copilot-settle requires a value}"
			case "$copilot_settle" in
				''|*[!0-9]*) echo "request-gate-review: --copilot-settle wants a non-negative integer, got: $copilot_settle" >&2; exit 64 ;;
			esac
			;;
		--wait-ci) wait_ci=1 ;;
		--ci-timeout)
			shift
			ci_timeout="${1:?--ci-timeout requires a value}"
			case "$ci_timeout" in
				''|*[!0-9]*) echo "request-gate-review: --ci-timeout wants a positive integer, got: $ci_timeout" >&2; exit 64 ;;
			esac
			wait_ci=1
			;;
		*) echo "request-gate-review: unknown argument: $1" >&2; exit 64 ;;
	esac
	shift
done

if [ "$ci_only" -eq 1 ] && [ -n "$bot_flags" ]; then
	echo "request-gate-review: --ci-only requests nothing and waits for no bot; drop$bot_flags" >&2
	exit 64
fi

if [ "$want_copilot" -eq 0 ] && [ "$want_codex" -eq 0 ]; then
	echo "request-gate-review: --copilot-only and --codex-only together wait for nothing" >&2
	exit 64
fi

# Every probe below pipes through jq; without it every probe would fail and
# both request methods would look unconfirmed. Fail before asking anything.
command -v jq >/dev/null 2>&1 || {
	echo "request-gate-review: jq is required but was not found on PATH" >&2
	exit 69
}

copilot_status=not-waited
codex_status=not-waited
ci_status=not-waited
auto_status=not-waited

# Prints the status lines and exits. DONE marks success only.
finish() {
	echo "COPILOT=$copilot_status"
	echo "CODEX=$codex_status"
	echo "CI=$ci_status"
	if [ "$ci_only" -eq 1 ] && [ -n "$since" ]; then echo "COPILOT-AUTO=$auto_status"; fi
	[ "$1" -eq 0 ] && echo DONE
	exit "$1"
}

slug="$(gh repo view --json nameWithOwner --jq '.nameWithOwner')"
owner="${slug%%/*}"
repo="${slug#*/}"
head_sha="$(gh pr view "$pr" --json headRefOid --jq '.headRefOid')"

# How long to wait for the PR's head to show a push this checkout just made,
# and the interval between looks (see the note at the top).
HEAD_CATCHUP=60
HEAD_STEP=5

# Prints this checkout's HEAD when the PR is only behind it: on the PR's
# branch, pushed (HEAD equals its upstream), and the PR's head an ancestor
# of HEAD. Returns 1 otherwise, with nothing printed. The PR's branch is
# asked last, so a checkout already at the PR's head costs no extra call.
pushed_head_ahead() {
	local local_sha upstream branch pr_branch
	local_sha="$(git rev-parse --verify -q HEAD 2>/dev/null)" || return 1
	[ -n "$local_sha" ] && [ "$local_sha" != "$head_sha" ] || return 1
	upstream="$(git rev-parse --verify -q '@{upstream}' 2>/dev/null)" || return 1
	[ "$upstream" = "$local_sha" ] || return 1
	git merge-base --is-ancestor "$head_sha" "$local_sha" 2>/dev/null || return 1
	branch="$(git symbolic-ref --short -q HEAD 2>/dev/null)" || return 1
	pr_branch="$(gh pr view "$pr" --json headRefName --jq '.headRefName' 2>/dev/null)" || return 1
	[ -n "$branch" ] && [ "$branch" = "$pr_branch" ] || return 1
	echo "$local_sha"
}

pushed_sha="$(pushed_head_ahead)" || pushed_sha=""
if [ -n "$pushed_sha" ]; then
	echo "request-gate-review: PR #$pr still shows ${head_sha:0:7}, behind the pushed HEAD ${pushed_sha:0:7} — waiting up to ${HEAD_CATCHUP}s for GitHub to take the push"
	catchup_waited=0
	while [ "$catchup_waited" -lt "$HEAD_CATCHUP" ]; do
		sleep "$HEAD_STEP"
		catchup_waited=$((catchup_waited + HEAD_STEP))
		if [ "$(gh pr view "$pr" --json headRefOid --jq '.headRefOid' 2>/dev/null || true)" = "$pushed_sha" ]; then
			head_sha="$pushed_sha"
			echo "request-gate-review: PR #$pr shows ${head_sha:0:7} now (after ${catchup_waited}s)"
			break
		fi
	done
	if [ "$head_sha" != "$pushed_sha" ]; then
		echo "request-gate-review: PR #$pr still shows ${head_sha:0:7} after ${HEAD_CATCHUP}s, not the pushed HEAD ${pushed_sha:0:7} — going on with the PR's head (does this branch's upstream feed the PR?)" >&2
	fi
fi

# CI wait: poll interval, and how long a PR may show neither a workflow run
# nor a check before that counts as "CI did not start" (a push takes a few
# seconds to register its runs).
CI_STEP=20
CI_APPEAR=180

# A run's conclusion that is not one of these is a failure (failure,
# cancelled, timed_out, action_required, startup_failure, stale).
CI_OK='($c == "success" or $c == "skipped" or $c == "neutral")'

# The workflow runs of the head sha as a JSON array of {id, name, status,
# conclusion}; `[]` when there are none or gh cannot answer. Dynamic runs
# (event "dynamic": Copilot code review, Dependabot, Pages) are GitHub's own
# jobs, not the repository's CI: a Copilot review of the head would read as
# a green CI in a repository that has none.
ci_runs() {
	gh api "repos/$slug/actions/runs?head_sha=$head_sha&per_page=50" 2>/dev/null \
		| jq -c '[.workflow_runs[]? | select(.event != "dynamic") | {id, name, status, conclusion}]' 2>/dev/null || echo '[]'
}

# The repository's own workflows (.github/workflows/), leaving out the dynamic
# ones GitHub registers by itself (Copilot code review once it has run).
own_workflows() {
	gh api "repos/$slug/actions/workflows?per_page=100" 2>/dev/null \
		| jq 'if (.workflows | type) == "array" then [.workflows[] | select(.path | startswith(".github/workflows/"))] | length else empty end' 2>/dev/null
}

# Lists the failed runs and their failed jobs, with the rerun to use when a
# job died in setup rather than in the code.
report_failed_runs() {
	local id name conclusion jobs
	while IFS=$'\t' read -r id name conclusion; do
		[ -n "$id" ] || continue
		echo "request-gate-review:   $name ($conclusion, run $id)" >&2
		jobs="$(gh run view "$id" --json jobs 2>/dev/null | jq -r --arg ok "$CI_OK" '.jobs[]? | (.conclusion // "") as $c | select($c != "" and ($c == "success" or $c == "skipped" or $c == "neutral" | not)) | "request-gate-review:     \(.name): \(.conclusion)"' 2>/dev/null || true)"
		[ -n "$jobs" ] && echo "$jobs" >&2
		echo "request-gate-review:   if a job died in setup (runner, network, image build) rather than in the code: gh run rerun $id --failed, then run this again" >&2
	done < <(printf '%s' "$1" | jq -r ".[] | select(.status == \"completed\" and ((.conclusion // \"\") as \$c | $CI_OK | not)) | [(.id | tostring), .name, (.conclusion // \"unknown\")] | @tsv" 2>/dev/null || true)
}

# The PR head is re-read when CI passes: a push during the wait means the
# green CI belongs to a commit that is no longer the head.
head_moved() {
	local now_sha
	now_sha="$(gh pr view "$pr" --json headRefOid --jq '.headRefOid' 2>/dev/null || echo "$head_sha")"
	if [ -n "$now_sha" ] && [ "$now_sha" != "$head_sha" ]; then
		ci_status=head-moved
		echo "request-gate-review: the PR head moved from ${head_sha:0:7} to ${now_sha:0:7} during the CI wait — nothing is requested; run again for the new head" >&2
		return 0
	fi
	return 1
}

# Waits until the CI of the PR's head has finished. Sets ci_status and
# returns 0 only when it passed. The workflow runs of the head sha decide
# while any exists (queued ones included); without any, the PR's checks
# (`gh pr checks`, bucket = pass, fail, pending, skipping, cancel) do, for
# repositories whose CI is not GitHub Actions. The budget is counted in
# sleeps, like the confirmation polls.
wait_for_ci() {
	local waited=0 seen=0 runs counts total pending failed out rc=0
	echo "request-gate-review: waiting for the CI of PR #$pr (head ${head_sha:0:7}) to finish (up to ${ci_timeout}s)"
	while :; do
		runs="$(ci_runs)"
		counts="$(printf '%s' "$runs" | jq -r "if type == \"array\" and length > 0 then \"\(length) \([.[] | select(.status != \"completed\")] | length) \([.[] | select(.status == \"completed\" and ((.conclusion // \"\") as \$c | $CI_OK | not))] | length)\" else empty end" 2>/dev/null || true)"
		if [ -n "$counts" ]; then
			set -- $counts
			total="$1" pending="$2" failed="$3"
			seen=1
			if [ "$failed" -gt 0 ]; then
				ci_status=failed
				echo "request-gate-review: CI failed — nothing is requested:" >&2
				report_failed_runs "$runs"
				return 1
			fi
			if [ "$pending" -eq 0 ]; then
				head_moved && return 1
				ci_status=passed
				echo "request-gate-review: CI passed ($total workflow run(s) on ${head_sha:0:7})"
				return 0
			fi
		else
			rc=0
			out="$(gh pr checks "$pr" --json name,bucket 2>&1)" || rc=$?
			# gh exits non-zero while checks are pending or failing, so the exit
			# status says nothing here; only parsable JSON counts.
			counts="$(printf '%s' "$out" | jq -r 'if type == "array" then "\(length) \([.[] | select(.bucket == "pending")] | length) \([.[] | select(.bucket == "fail" or .bucket == "cancel")] | length)" else empty end' 2>/dev/null || true)"
			if [ -n "$counts" ]; then
				set -- $counts
				total="$1" pending="$2" failed="$3"
				[ "$total" -gt 0 ] && seen=1
				if [ "$failed" -gt 0 ]; then
					ci_status=failed
					echo "request-gate-review: CI failed — nothing is requested:" >&2
					printf '%s' "$out" | jq -r '.[] | select(.bucket == "fail" or .bucket == "cancel") | "request-gate-review:   \(.name) (\(.bucket))"' >&2 2>/dev/null || true
					return 1
				fi
				if [ "$total" -gt 0 ] && [ "$pending" -eq 0 ]; then
					head_moved && return 1
					ci_status=passed
					echo "request-gate-review: CI passed ($total checks)"
					return 0
				fi
			fi
		fi
		if [ "$seen" -eq 0 ] && [ "$waited" -ge "$CI_APPEAR" ]; then
			ci_status=none
			echo "request-gate-review: no workflow run and no check appeared on PR #$pr within ${CI_APPEAR}s (last gh pr checks output, exit $rc: $out) — nothing is requested" >&2
			# GitHub starts no pull_request workflow on a PR that conflicts with its base.
			if [ "$(gh pr view "$pr" --json mergeable --jq '.mergeable' 2>/dev/null)" = CONFLICTING ]; then
				echo "request-gate-review: PR #$pr conflicts with its base, and GitHub runs no pull_request workflow until that is resolved: merge the base into the branch and push" >&2
			# A repository with no CI at all has nothing to wait for: say so, so the next call drops the wait.
			# --ci-only --since goes on to wait for the reviews, so there is nothing to drop.
			elif { [ "$ci_only" -eq 0 ] || [ -z "$since" ]; } && [ "$(own_workflows)" = 0 ]; then
				echo "request-gate-review: $slug has no GitHub Actions workflow at all: if it has no CI, request without --wait-ci / --ci-only (dev-cycle skips Step 5 for a repository without CI)" >&2
			fi
			return 1
		fi
		if [ "$waited" -ge "$ci_timeout" ]; then
			ci_status=timeout
			echo "request-gate-review: CI was still running after ${ci_timeout}s — nothing is requested" >&2
			return 1
		fi
		sleep "$CI_STEP"
		waited=$((waited + CI_STEP))
	done
}

# --ci-only: the CI wait was all that was asked for, unless --since asks for
# Copilot's own reviews too (below, once the probes are defined). "No CI
# appeared" does not end that: a push of docs only may start none, and Copilot
# reviews it all the same.
ci_exit=0
if [ "$wait_ci" -eq 1 ]; then
	wait_for_ci || ci_exit=3
fi
if [ "$ci_only" -eq 1 ] && [ -n "$since" ]; then
	case "$ci_status" in passed|none) ;; *) finish "$ci_exit" ;; esac
elif [ "$ci_only" -eq 1 ] || [ "$ci_exit" -ne 0 ]; then
	finish "$ci_exit"
fi

# request_time is for confirming Copilot's own registration (taken right
# before the requests, or an older still-pending request could be mistaken
# for this one); T is only what gets printed for gate-threads.sh and is the
# push time when given via --since. See the --since note above for why T
# can't just be "now" here.
request_time="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
T="${since:-$request_time}"

# Seconds to look for confirmation evidence after each request method, the
# interval between looks, and the total budget from the first attempt
# before an unconfirmed request is declared unregistered (what is left of
# it after both methods is the grace period).
CONFIRM_WINDOW=90
CONFIRM_STEP=10
CONFIRM_TOTAL=300

# Reads of the pending reviewer list before the request, and the seconds
# between them. One failed read used to leave it unknown (F) at once, and
# only the timeline or a review could then confirm the request, after the
# whole confirmation budget and a REST re-request (issue #21).
PENDING_READS=3
PENDING_READ_STEP=3

# Copilot's login differs by endpoint: `Copilot` in REST user objects and
# timeline events, `copilot-pull-request-reviewer[bot]` as a review author,
# `copilot-pull-request-reviewer` as a GraphQL Bot. All are one account
# (id 175728472), so every probe matches any of them. A jq boolean over an
# object that may or may not carry `login`.
COPILOT='((.login // "") | ascii_downcase | . == "copilot" or startswith("copilot-pull-request-reviewer"))'
CODEX_LOGIN='chatgpt-codex-connector[bot]'
CODEX_SUMMARY_MARK='<!-- codex-pull-request-review-summary -->'

# One paginated `gh api` probe reduced to a single number. `--paginate`
# emits one JSON document per page (gh documents that pages stay separate
# unless --slurp), so the pages are combined with `jq -s` before the
# caller's expression runs — otherwise `--jq` could print one count per
# page ("0\n1") and the numeric test below would reject valid evidence.
# Array pages (timeline, reviews, comments) are flattened into one list of
# items; object pages (`requested_reviewers` returns `{users, teams}`) are
# kept whole, so the expression sees `.[]` as either one item or one page
# object. Prints F instead of a number after reporting a transient failure,
# so a single bad request never aborts the poll and each caller decides what
# a failure means (see the header). F never goes to `-ge` or arithmetic.
# A number counts only when the pipeline also succeeded: on an HTTP error gh
# exits non-zero but still prints the JSON error body on stdout, which the
# expression can reduce to a valid-looking 0 (only gh's stderr line, merged
# in, happens to garble it today).
probe_raw() {
	local out rc=0 bad=0
	out="$(gh api --paginate "$1" 2>&1 | jq -s "[.[] | if type == \"array\" then .[] else . end] | $2" 2>&1)" || rc=$?
	case "$out" in ''|*[!0-9]*) bad=1 ;; esac
	if [ "$rc" -ne 0 ] || [ "$bad" -eq 1 ]; then
		echo "request-gate-review: probe failed (exit $rc): $out" >&2
		echo F
		return 0
	fi
	printf '%s' "$out"
}

# `<status>@<commit>` from Codex's summary comment, read off its table row
# ("| 📝 **Code Review** | 🔄 **Running** since … | `a70dda6` | …", or
# "✅ **Completed** …"); `none` without such a comment, `unknown` when it
# cannot be read or parsed. For the log and the timeout message only — it
# never decides whether Codex responded.
codex_summary_state() {
	local out
	out="$(gh api --paginate "repos/$slug/issues/$pr/comments" 2>/dev/null | jq -rs --arg l "$CODEX_LOGIN" --arg m "$CODEX_SUMMARY_MARK" '
		[.[] | if type == "array" then .[] else . end
		 | select(.user.login == $l and ((.body // "") | contains($m)))] | last
		| if . == null then "none"
		  else [.body | scan("\\*\\*([A-Za-z][A-Za-z ]*)\\*\\*[^|\\n]*\\|\\s*`([0-9a-f]{7,40})`")] | .[0]
		       | if . == null then "unknown" else "\(.[0] | gsub(" "; "-"))@\(.[1])" end
		  end' 2>/dev/null)" || out=""
	case "$out" in
		''|*[[:space:]]*) echo unknown ;;
		*) printf '%s' "$out" ;;
	esac
}

# Whole minutes since the "Running since" time in Codex's summary comment;
# nothing when it is not running or the time cannot be read. For the
# timeout message only.
CODEX_LONG_RUN=60
codex_running_minutes() {
	gh api --paginate "repos/$slug/issues/$pr/comments" 2>/dev/null | jq -rs --arg l "$CODEX_LOGIN" --arg m "$CODEX_SUMMARY_MARK" '
		[.[] | if type == "array" then .[] else . end
		 | select(.user.login == $l and ((.body // "") | contains($m)))] | last
		| select(. != null)
		| (.body | capture("\\*\\*Running\\*\\* since <relative-time datetime=\"(?<t>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})")? | .t)
		| (now - ((. + "Z") | fromdateiso8601)) / 60 | floor' 2>/dev/null || true
}

# 1 while the GraphQL `reviewRequests` (what the web UI shows as pending
# reviewers) lists Copilot, else 0; F when it could not be read, as
# probe_raw.
copilot_pending_graphql() {
	local out rc=0 bad=0
	out="$(gh api graphql \
		-f query='query($o: String!, $r: String!, $n: Int!) { repository(owner: $o, name: $r) { pullRequest(number: $n) { reviewRequests(first: 100) { nodes { requestedReviewer { __typename ... on Bot { login } ... on User { login } ... on Team { slug } } } } } } }' \
		-f o="$owner" -f r="$repo" -F n="$pr" 2>&1 \
		| jq "[.data.repository.pullRequest.reviewRequests.nodes[]?.requestedReviewer // {} | select($COPILOT)] | length" 2>&1)" || rc=$?
	# As in probe_raw: an error response (exit 1, `errors` and a null `data`)
	# reduces to 0 as well.
	case "$out" in ''|*[!0-9]*) bad=1 ;; esac
	if [ "$rc" -ne 0 ] || [ "$bad" -eq 1 ]; then
		echo "request-gate-review: GraphQL probe failed (exit $rc): $out" >&2
		echo F
		return 0
	fi
	printf '%s' "$out"
}

# 1 while Copilot is a pending reviewer of the PR, 0 when both lists say it
# is not, F when neither lists it and at least one could not be read (that
# one may be the list that shows it). Asked of both the GraphQL and the
# REST pending list, so a lag or a bot-shaped gap in one of them does not
# hide a registration.
copilot_pending() {
	local g r
	g="$(copilot_pending_graphql)"
	r="$(probe_raw "repos/$slug/pulls/$pr/requested_reviewers" "[.[].users[]? | select($COPILOT)] | length")"
	if { [ "$g" != F ] && [ "$g" -ge 1 ]; } || { [ "$r" != F ] && [ "$r" -ge 1 ]; }; then
		echo 1
	elif [ "$g" = F ] || [ "$r" = F ]; then
		echo F
	else
		echo 0
	fi
}

# 1 while a Copilot review is still to come, 0 when none is, F when that
# could not be read. The request that a push makes by itself never shows in
# the pending lists, so the timeline is asked too: 1 when the last request is
# not older than the last review (or removal of a request). The request of the
# next push follows the review before it within a second or two, so one in the
# same second is newer; a review never answers a request that fast.
copilot_review_owed() {
	local p t
	p="$(copilot_pending)"
	[ "$p" != 1 ] || { echo 1; return 0; }
	t="$(probe_raw "repos/$slug/issues/$pr/timeline" "([.[] | select(.event == \"review_requested\" and ((.requested_reviewer // {}) | $COPILOT)) | .created_at] | max // \"\") as \$asked
		| ([.[] | select((.event == \"reviewed\" and ((.user // {}) | $COPILOT)) or (.event == \"review_request_removed\" and ((.requested_reviewer // {}) | $COPILOT))) | .submitted_at // .created_at] | max // \"\") as \$done
		| if \$asked != \"\" and \$asked >= \$done then 1 else 0 end")"
	if [ "$t" = 0 ]; then echo "$p"; else echo "$t"; fi
}

# Prints the evidence source showing Copilot's request registered, or
# nothing: then returns 1 when every probe of this look answered, 2 when one
# failed (the evidence may be in it). $1 is whether Copilot was already
# pending before this run's attempts — 1, 0, or F when that could not be
# read: the pending list only reports the current state, so it proves a
# registration only on an absent-to-present transition, and only after a
# read that said "absent" — a request left over from an earlier round would
# otherwise pass as fresh evidence.
copilot_registration_evidence() {
	local was_pending="${1:?pending state before the request required}" n failed=0
	if [ "$was_pending" = 0 ]; then
		n="$(copilot_pending)"
		case "$n" in
			1) echo "pending reviewer list (absent before the request)"; return 0 ;;
			F) failed=1 ;;
		esac
	fi

	# `created_at >= $request_time`, not `>`: the request lands within the
	# same second often enough that a strict `>` throws out a request that
	# did register. request_time, not T: T can be well before the request
	# (--since), and an older leftover request would then satisfy `>= T`.
	n="$(probe_raw "repos/$slug/issues/$pr/timeline" "[.[] | select(.event == \"review_requested\" and ((.requested_reviewer // {}) | $COPILOT) and .created_at >= \"$request_time\")] | length")"
	if [ "$n" = F ]; then
		failed=1
	elif [ "$n" -ge 1 ]; then
		echo "timeline event"
		return 0
	fi

	n="$(probe_raw "repos/$slug/pulls/$pr/reviews" "[.[] | select(((.user // {}) | $COPILOT) and .commit_id == \"$head_sha\" and .submitted_at >= \"$request_time\")] | length")"
	if [ "$n" = F ]; then
		failed=1
	elif [ "$n" -ge 1 ]; then
		echo "review of $head_sha"
		return 0
	fi

	[ "$failed" -eq 1 ] && return 2
	return 1
}

# Polls copilot_registration_evidence for up to $2 seconds (counted in
# sleeps, so the budget is the same whatever the probes' own latency).
# Prints the evidence and returns 0 as soon as any shows up; otherwise
# returns what the last look returned (1, or 2 when a probe of it failed).
confirm_copilot() {
	local was_pending="$1" window="$2" waited=0 evidence rc
	while :; do
		rc=0
		evidence="$(copilot_registration_evidence "$was_pending")" || rc=$?
		if [ "$rc" -eq 0 ]; then
			printf '%s' "$evidence"
			return 0
		fi
		[ "$waited" -ge "$window" ] && return "$rc"
		sleep "$CONFIRM_STEP"
		waited=$((waited + CONFIRM_STEP))
	done
}

# Method 1: the documented CLI path (GraphQL requestReviews, the same
# mutation as the web UI). gh < 2.88 rejects @copilot, and gh can fail with
# "'' not found" while a Bot reviewer is already pending (cli/cli#11245);
# either way the REST method is tried next.
request_copilot_cli() {
	local out rc=0
	out="$(gh pr edit "$pr" --add-reviewer @copilot 2>&1)" || rc=$?
	if [ "$rc" -ne 0 ]; then
		echo "request-gate-review: gh pr edit --add-reviewer @copilot failed (exit $rc): $out" >&2
		return 1
	fi
	echo "request-gate-review: requested Copilot via gh pr edit --add-reviewer @copilot"
	return 0
}

# Method 2: the documented REST login. The response is the PR object; how
# many Copilot entries its pending list carries is reported for the log,
# but the confirmation poll still decides (a leftover request looks the
# same in that list).
request_copilot_rest() {
	local out rc=0 n
	out="$(gh api -X POST "repos/$slug/pulls/$pr/requested_reviewers" -f 'reviewers[]=copilot-pull-request-reviewer[bot]' 2>&1)" || rc=$?
	if [ "$rc" -ne 0 ]; then
		echo "request-gate-review: POST requested_reviewers (copilot-pull-request-reviewer[bot]) failed (exit $rc): $out" >&2
		return 1
	fi
	n="$(printf '%s' "$out" | jq "[.requested_reviewers[]? | select($COPILOT)] | length" 2>/dev/null || echo 0)"
	echo "request-gate-review: requested Copilot via REST (copilot-pull-request-reviewer[bot]); the response lists Copilot as pending: $n"
	return 0
}

# The command that waits again for what this run waits on. The flag follows
# the run's scope, not which bot is still missing: after Codex timed out
# inside Copilot's settle window, a --codex-only wait would drop the rest of
# that window, and Copilot's review, already there, counts again at once.
# An unregistered Copilot stays in the scope: it is to be requested by hand
# and waited on, as request_copilot's hint says, with the same command. A
# Codex whose "@codex review" could not be posted was never asked, and drops
# out of it.
wait_again() {
	local cmd copilot="$want_copilot"
	[ "$copilot_status" = unregistered ] && copilot=1
	cmd="$(basename "$0") $pr --wait-only --since $T"
	if [ "$want_codex" -eq 0 ]; then
		cmd="$cmd --copilot-only"
	elif [ "$copilot" -eq 0 ]; then
		cmd="$cmd --codex-only"
	fi
	printf '%s\n' "$cmd"
}

# Returns 0 when a request is registered (or was accepted while Copilot
# was already pending, which presence cannot confirm — or while the pending
# list could not be read, and it lists Copilot afterwards), 2 when nothing
# registered — the caller then has nothing to wait for on Copilot's side.
request_copilot() {
	local was_pending reads=1 accepted=0 spent=0 grace evidence rerun rc last_look=1 unseen=0 verdict
	was_pending="$(copilot_pending)"
	while [ "$was_pending" = F ] && [ "$reads" -lt "$PENDING_READS" ]; do
		sleep "$PENDING_READ_STEP"
		was_pending="$(copilot_pending)"
		reads=$((reads + 1))
	done
	case "$was_pending" in
		1) echo "request-gate-review: Copilot is already listed as pending — only a post-request timeline event or a review of $head_sha will count as confirmation" >&2 ;;
		F) echo "request-gate-review: the pending reviewers could not be read before the request — only a post-request timeline event or a review of $head_sha will count as confirmation (read $reads times)" >&2 ;;
	esac

	if request_copilot_cli; then
		accepted=1
		rc=0
		evidence="$(confirm_copilot "$was_pending" "$CONFIRM_WINDOW")" || rc=$?
		if [ "$rc" -eq 0 ]; then
			echo "request-gate-review: Copilot request confirmed ($evidence)"
			return 0
		fi
		last_look="$rc"
		spent=$((spent + CONFIRM_WINDOW))
		echo "request-gate-review: nothing confirms the gh pr edit request after ${CONFIRM_WINDOW}s — trying the REST endpoint" >&2
	fi

	if request_copilot_rest; then
		accepted=1
		rc=0
		evidence="$(confirm_copilot "$was_pending" "$CONFIRM_WINDOW")" || rc=$?
		if [ "$rc" -eq 0 ]; then
			echo "request-gate-review: Copilot request confirmed ($evidence)"
			return 0
		fi
		last_look="$rc"
		spent=$((spent + CONFIRM_WINDOW))
		echo "request-gate-review: nothing confirms the REST request after ${CONFIRM_WINDOW}s" >&2
	fi

	# Grace period: a registered request whose only trace so far is a lagging
	# timeline event (or a review still being written) shows up here rather
	# than being declared unregistered — and re-requested — by mistake.
	grace=$((CONFIRM_TOTAL - spent))
	if [ "$accepted" -eq 1 ] && [ "$grace" -gt 0 ]; then
		echo "request-gate-review: polling for evidence for another ${grace}s before giving up (the timeline endpoint can lag)" >&2
		rc=0
		evidence="$(confirm_copilot "$was_pending" "$grace")" || rc=$?
		if [ "$rc" -eq 0 ]; then
			echo "request-gate-review: Copilot request confirmed late ($evidence)"
			return 0
		fi
		last_look="$rc"
	fi

	if [ "$accepted" -eq 1 ] && [ "$was_pending" = 1 ]; then
		echo "request-gate-review: Copilot was already pending before this run and the re-request was accepted; waiting for a review of $head_sha (the pending list cannot confirm a re-request)" >&2
		return 0
	fi

	# Unread before the request, the pending list could confirm nothing; read
	# now, it still tells whether Copilot is pending at all — this request or
	# a leftover one, waited on as when Copilot was already pending.
	if [ "$accepted" -eq 1 ] && [ "$was_pending" = F ]; then
		case "$(copilot_pending)" in
			1)
				echo "request-gate-review: the pending reviewers could not be read before the request but list Copilot now (this request or a leftover one); waiting for a review of $head_sha" >&2
				return 0
				;;
			F) unseen=1 ;;
		esac
	fi
	[ "$last_look" -eq 2 ] && unseen=1

	rerun="$(wait_again)"
	verdict="did not register"
	[ "$unseen" -eq 1 ] && verdict="could not be confirmed"
	echo "request-gate-review: Copilot's review request $verdict through either method (gh pr edit --add-reviewer @copilot, REST copilot-pull-request-reviewer[bot])." >&2
	if [ "$unseen" -eq 1 ]; then
		echo "request-gate-review: GitHub could not be read in the last look (probe failed, above), so the request may have registered unseen: before requesting by hand, look at the PR — if Reviewers shows Copilot as awaiting review (not merely as having reviewed an earlier push), or a Copilot review of ${head_sha:0:7} submitted at or after $T has appeared (an earlier round's review of the same head does not count), only run the --wait-only below." >&2
	fi
	cat >&2 <<EOM
request-gate-review: request it by hand — open the PR (gh pr view $pr --web), Reviewers → Copilot — then wait for it with:
request-gate-review:   $rerun
EOM
	return 2
}

# Posts "@codex review". The body goes through stdin on purpose: `--body
# "..."` breaks on shell parsing for anything less trivial than this, and
# keeping one habit avoids the accident elsewhere. Two attempts.
post_codex_request() {
	local attempt
	for attempt in 1 2; do
		if printf '@codex review\n' | gh pr comment "$pr" --body-file - >/dev/null 2>&1; then
			echo "request-gate-review: posted @codex review"
			return 0
		fi
		echo "request-gate-review: posting @codex review failed (attempt $attempt/2)" >&2
		[ "$attempt" -eq 1 ] && sleep 10
	done
	return 1
}

# Reads the Copilot reviews submitted since $since with `gate-threads.sh
# bodies`, which decides what a finding in a review body is (one definition,
# there), and sets auto_status from its header lines, and auto_total to their
# number. $1 is how many reviews the wait saw: fewer header lines than that
# means that they were not understood, or not all listed, and must not read
# as "none".
auto_total=0
auto_findings=""
read_auto_reviews() {
	local seen="$1" gt out="" tries=1 total findings
	gt="${GATE_THREADS:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../fix-copilot-review/scripts/gate-threads.sh}"
	auto_status=unread
	if [ ! -x "$gt" ]; then
		echo "request-gate-review: gate-threads.sh not found or not executable: $gt (install the fix-copilot-review skill, or set GATE_THREADS) — the $seen Copilot review(s) since $since were counted, not read" >&2
		return 0
	fi
	while ! out="$("$gt" bodies "$pr" "$since")"; do
		if [ "$tries" -ge "$PENDING_READS" ]; then
			echo "request-gate-review: the Copilot reviews since $since could not be read ($tries times) — read them with: gate-threads.sh bodies $pr $since" >&2
			return 0
		fi
		sleep "$PENDING_READ_STEP"
		tries=$((tries + 1))
	done
	# "=== review <id> <time> <commit>[ (not head)] has_findings=<bool> ===",
	# and the URL on the line below.
	findings="$(LC_ALL=C awk '
		/^=== review [0-9]+ [^ ]+ [0-9a-f]+( \(not head\))? has_findings=true ===$/ {
			what = $5 (/\(not head\)/ ? ", not head" : "") ", " $4
			if ((getline url) > 0) print url " (" what ")"
		}' <<<"$out")"
	total="$(LC_ALL=C awk '/^=== review [0-9]+ [^ ]+ [0-9a-f]+( \(not head\))? has_findings=(true|false) ===$/ { n++ } END { print n + 0 }' <<<"$out")"
	if [ "$total" -lt "$seen" ]; then
		echo "request-gate-review: $seen Copilot review(s) since $since were seen, but gate-threads.sh bodies lists $total — read them on the PR" >&2
		return 0
	fi
	auto_total="$total"
	auto_findings="$findings"
	if [ -n "$findings" ]; then
		auto_status="$total reviews, $(LC_ALL=C awk 'END { print NR }' <<<"$findings") with findings"
	else
		auto_status="$total reviews, 0 with findings"
	fi
}

# The wait of --ci-only --since: see the header. Counted in sleeps, like the
# other windows. A failed look is "nothing new this time"; the read at the end
# is what counts. A failure to read whether one is owed is no reason to stop
# early either, as --timeout bounds the wait. A review that only the read at
# the end finds (it came after the last look, or the last looks failed) is new
# too: the wait goes on from there, as the review of the next push is asked for
# only once that one is in.
wait_for_auto_reviews() {
	local n seen=0 left="$copilot_settle" waited=0 step pending=0 said=0 note="" line
	# A T in the future matches nothing, and here no timeout would show it.
	if [[ "$since" > "$(date -u +%Y-%m-%dT%H:%M:%SZ)" ]]; then
		echo "request-gate-review: --since $since is in the future (a local time marked Z?), so no review can match it" >&2
		auto_status=unread
		return 0
	fi
	echo "request-gate-review: waiting for the Copilot reviews submitted since $since, whatever their commit (until ${copilot_settle}s pass without a new one)"
	while :; do
		n="$(probe_raw "repos/$slug/pulls/$pr/reviews" "[.[] | select(((.user // {}) | $COPILOT) and (.submitted_at // \"\") >= \"$since\")] | length")"
		echo "$(date -u +%H:%M:%S) copilot-auto=$n"
		if [ "$n" != F ] && [ "$n" -gt "$seen" ]; then
			seen="$n"
			left="$copilot_settle"
		fi
		if [ "$left" -eq 0 ]; then
			pending=0
			[ "$copilot_settle" -eq 0 ] || pending="$(copilot_review_owed)"
			if [ "$pending" = 0 ]; then
				read_auto_reviews "$seen"
				[ "$copilot_settle" -gt 0 ] && [ "$auto_total" -gt "$seen" ] || break
				seen="$auto_total"
				left="$copilot_settle"
			fi
		fi
		if [ "$left" -gt 0 ]; then
			step=$((left < 60 ? left : 60))
		else
			if [ "$waited" -ge "$timeout" ]; then
				echo "request-gate-review: after ${waited}s a Copilot review is still owed, or that cannot be read (pending=$pending): it may still come" >&2
				read_auto_reviews "$seen"
				note=", still pending"
				[ "$pending" = 1 ] || note=", pending unknown"
				break
			fi
			if [ "$said" -eq 0 ]; then
				echo "request-gate-review: a Copilot review is still owed, or that cannot be read (pending=$pending); waiting on, up to ${timeout}s in all"
				said=1
			fi
			step=$((timeout - waited < 60 ? timeout - waited : 60))
		fi
		sleep "$step"
		waited=$((waited + step))
		left=$((left > step ? left - step : 0))
	done
	if [ -n "$auto_findings" ]; then
		echo "request-gate-review: Copilot reviews since $since with findings in the body:"
		while IFS= read -r line; do echo "request-gate-review:   $line"; done <<<"$auto_findings"
	fi
	[ "$auto_status" = unread ] || auto_status="$auto_status$note"
}

if [ "$ci_only" -eq 1 ]; then
	wait_for_auto_reviews
	finish "$ci_exit"
fi

# Requests first, Codex before Copilot — see header.
if [ "$want_codex" -eq 1 ] && [ "$request_codex" -eq 1 ] && [ "$wait_only" -eq 0 ]; then
	if ! post_codex_request; then
		echo "request-gate-review: Codex was not asked, so it will not be waited for" >&2
		want_codex=0
		codex_status=request-failed
	fi
fi

if [ "$want_copilot" -eq 1 ] && [ "$wait_only" -eq 0 ]; then
	rc=0
	request_copilot || rc=$?
	if [ "$rc" -ne 0 ]; then
		want_copilot=0
		copilot_status=unregistered
	fi
fi

echo "T=$T"

# 2 when a request failed or never registered, else $1.
exit_code_for() {
	if [ "$copilot_status" = unregistered ] || [ "$codex_status" = request-failed ]; then
		echo 2
	else
		echo "$1"
	fi
}

if [ "$want_copilot" -eq 0 ] && [ "$want_codex" -eq 0 ]; then
	echo "request-gate-review: nothing to wait for" >&2
	finish "$(exit_code_for 1)"
fi

codex_summary=none
# Copilot reviews of the head seen so far, and what is left of the settle
# window that follows the last one (see --copilot-settle), in slept seconds.
copilot_seen=0
settle_left=0
settle_said=0
# Polls whose probe for that bot failed, since the last one that answered:
# a response, or Copilot's second review, may have arrived unseen in them,
# and the end of the wait says so (see the header).
copilot_failed=0
codex_failed=0

# Says on stderr what the failed probes at the end of the wait may have
# hidden. A Copilot failure after its review was seen can only be about a
# second review, as the review came from a probe that answered. Said with
# --copilot-settle 0 too: it then comes only from a wait for Codex, which
# still announces a second review, so the failed probes may have hidden one
# (issue #21: not noise).
report_unseen() {
	if [ "$want_copilot" -eq 1 ] && [ "$copilot_failed" -gt 0 ]; then
		if [ "$copilot_status" = responded ]; then
			echo "request-gate-review: the last $copilot_failed Copilot probe(s) failed after its review was seen, so a second Copilot review of ${head_sha:0:7} may have been missed — take gate-threads.sh status again before acting on this round" >&2
		else
			echo "request-gate-review: the last $copilot_failed Copilot probe(s) failed, so its response may have arrived unseen — wait again with: $(wait_again)" >&2
		fi
	fi
	if [ "$want_codex" -eq 1 ] && [ "$codex_failed" -gt 0 ] && [ "$codex_status" != responded ]; then
		echo "request-gate-review: the last $codex_failed Codex poll(s) had a failed probe, so its response may have arrived unseen — wait again with: $(wait_again)" >&2
	fi
	return 0
}

deadline=$((SECONDS + timeout))
# Seconds slept between the polls. The wait ends when either the clock or
# this reaches --timeout: in a real run the clock always gets there first
# (sleeping takes at least as long as it says), and with a fake sleep the
# number of polls no longer runs on the clock. Each sleep is still cut to
# what the clock leaves, so that number is fixed only when --timeout is a
# multiple of the 60s poll interval (the scenarios that count polls or
# sleeps use 0, 120, 900).
slept=0
while :; do
	c=-
	x=-
	# Match by commit_id, not by submission time alone: a bot's review of an
	# *older* push can land inside this round's wait window (Copilot and
	# Codex have both taken well over an hour to respond at times), and a
	# time-only check would mistake that stale review for a response to
	# the current commit. The review must also be submitted at or after T:
	# a round asked again on the same head (nothing to push, and no record
	# commit in a repository that keeps its records out of git) passes a
	# fresh T, and the previous round's review of that head is not a
	# response. On a new head this changes nothing, since T is taken before
	# the push that created it. Codex's no-findings note is an issue comment
	# with no commit, and its 👍 a reaction, so both are matched by time (T,
	# inclusive) instead. The summary comment is left out (see header).
	if [ "$want_copilot" -eq 1 ]; then
		c="$(probe_raw "repos/$slug/pulls/$pr/reviews" "[.[] | select(((.user // {}) | $COPILOT) and .commit_id == \"$head_sha\" and (.submitted_at // \"\") >= \"$T\")] | length")"
		# A failure is "no review this time" (the wait goes on), counted until
		# a probe answers again: that one counts every review up to then.
		if [ "$c" = F ]; then
			c=0
			copilot_failed=$((copilot_failed + 1))
		else
			copilot_failed=0
		fi
	fi
	summary_note=""
	if [ "$want_codex" -eq 1 ]; then
		xr="$(probe_raw "repos/$slug/pulls/$pr/reviews" "[.[] | select(.user.login == \"$CODEX_LOGIN\" and .commit_id == \"$head_sha\" and (.submitted_at // \"\") >= \"$T\")] | length")"
		xc="$(probe_raw "repos/$slug/issues/$pr/comments" "[.[] | select(.user.login == \"$CODEX_LOGIN\" and .created_at >= \"$T\" and ((.body // \"\") | contains(\"$CODEX_SUMMARY_MARK\") | not))] | length")"
		xt="$(probe_raw "repos/$slug/issues/$pr/reactions" "[.[] | select(.user.login == \"$CODEX_LOGIN\" and .content == \"+1\" and .created_at >= \"$T\")] | length")"
		# The same for Codex, whose response can be in any of the three.
		if [ "$xr" = F ] || [ "$xc" = F ] || [ "$xt" = F ]; then
			codex_failed=$((codex_failed + 1))
		else
			codex_failed=0
		fi
		[ "$xr" = F ] && xr=0
		[ "$xc" = F ] && xc=0
		[ "$xt" = F ] && xt=0
		x=$((xr + xc + xt))
		codex_summary="$(codex_summary_state)"
		summary_note=" codex-summary=$codex_summary"
	fi
	echo "$(date -u +%H:%M:%S) copilot=$c codex=$x$summary_note"

	if [ "$want_copilot" -eq 1 ] && [ "$c" -gt "$copilot_seen" ]; then
		[ "$copilot_seen" -ge 1 ] && echo "request-gate-review: another Copilot review of ${head_sha:0:7} arrived ($c in all) — read every one of them (gate-threads.sh status / bodies)"
		copilot_seen="$c"
		settle_left="$copilot_settle"
	fi

	# A response once seen is kept, whatever later probes say (see the
	# header: jp4wc-pro PR #98 G1).
	all=1
	if [ "$want_copilot" -eq 1 ]; then
		if [ "$c" -ge 1 ]; then copilot_status=responded; fi
		if [ "$copilot_status" != responded ]; then all=0; fi
	fi
	if [ "$want_codex" -eq 1 ]; then
		if [ "$x" -ge 1 ]; then codex_status=responded; fi
		if [ "$codex_status" != responded ]; then all=0; fi
	fi

	if [ "$all" -eq 1 ]; then
		if [ "$settle_left" -le 0 ]; then
			report_unseen
			finish "$(exit_code_for 0)"
		fi
		if [ "$settle_said" -eq 0 ]; then
			echo "request-gate-review: every bot has responded; waiting ${settle_left}s more in case Copilot reviews ${head_sha:0:7} again (--copilot-settle)"
			settle_said=1
		fi
		step=$((settle_left < 60 ? settle_left : 60))
	else
		if [ "$SECONDS" -ge "$deadline" ] || [ "$slept" -ge "$timeout" ]; then
			break
		fi
		remaining=$((deadline - SECONDS))
		step=$((remaining < 60 ? remaining : 60))
	fi
	sleep "$step"
	slept=$((slept + step))
	settle_left=$((settle_left > step ? settle_left - step : 0))
done

[ "$want_copilot" -eq 1 ] && [ "$copilot_status" != responded ] && copilot_status=timeout
[ "$want_codex" -eq 1 ] && [ "$codex_status" != responded ] && codex_status=timeout
echo "request-gate-review: timed out waiting for a response" >&2
report_unseen
# What Codex's summary comment says about the current head, when it says
# anything: the cheapest hint at what to do next.
if [ "$codex_status" = timeout ]; then
	summary_sha="${codex_summary#*@}"
	case "$codex_summary" in
		*@*) case "$head_sha" in "$summary_sha"*) ;; *) summary_sha="" ;; esac ;;
		*) summary_sha="" ;;
	esac
	if [ -n "$summary_sha" ]; then
		case "${codex_summary%%@*}" in
			Completed)
				echo "request-gate-review: Codex's summary comment says Completed for $summary_sha, but no review, comment or 👍 of this round was found — look at the PR before asking again" >&2 ;;
			*)
				running_min="$(codex_running_minutes)"
				case "$running_min" in ''|*[!0-9]*) running_min="" ;; esac
				echo "request-gate-review: Codex is still reviewing $summary_sha (its summary comment says ${codex_summary%%@*}${running_min:+, for $running_min min}) — wait again with: $(wait_again)" >&2
				if [ -n "$running_min" ] && [ "$running_min" -ge "$CODEX_LONG_RUN" ]; then
					echo "request-gate-review: that is over $CODEX_LONG_RUN min. Going on without Codex is reasonable: record it as unconfirmed, and right before the next push run gate-threads.sh status $pr $T again, so that a review landing in between is not missed" >&2
				fi
				;;
		esac
	fi
fi
finish "$(exit_code_for 1)"
