#!/usr/bin/env bash
#
# Helper for dev-cycle's gate-round bookkeeping: the push that ends a round
# (Step 7-6), the "reflect on GitHub" step that follows it (Step 7-7), and the
# rows of the log in the state file (every step).
#
# A gate round used to be a hand-typed sequence of ~8 commands (capture T,
# push, one `gate-threads.sh done|reply` per thread, `gh pr comment`, check
# the unresolved count). Done five times in a row on one PR, the same slips
# are easy to make, so the rules are baked in:
#
#   1. T is the UTC time captured *immediately before* the push. The next
#      bot's `--since` and `gate-threads.sh list` filter on it, so a T taken
#      after the push (or reused from an earlier round) drops or duplicates
#      threads. `push` prints it only when the push succeeded, so a stale T
#      is never printed for a failed push.
#   2. Replies say "fixed in <sha>". They must only go out after that commit
#      is on the PR head, or the bot and the reader are pointed at a sha
#      GitHub does not have. `publish` waits up to 60s for the PR head to
#      catch up with a push just made (GitHub moves it a few seconds after
#      the push lands; saai-signal-mail PR #2 hit the refusal three times
#      out of three by publishing right after pushing) and refuses when the
#      local HEAD still is not the PR head (override: --allow-unpushed).
#   3. A half-published round is worse than an unpublished one. `publish`
#      validates every input file before it posts anything, and on a failure
#      midway it names what was already posted so the rerun can leave those
#      out (a rerun of the full list would reply twice).
#   4. Never push the default branch from here.
#   5. A push to a branch whose PR is already merged or closed goes nowhere:
#      the commits never reach the base branch. On Japanized-for-WooCommerce
#      PR #222 a record commit pushed two minutes after the merge was left
#      behind and had to be cherry-picked onto main. `push` refuses when the
#      branch has PRs and none of them is open (override: --allow-closed-pr).
#      A branch with no PR yet (the first push, before `gh pr create`) is fine.
#   6. A replaced PR body is read back and compared with its file. On PR #41
#      (saai-knowledge-sync) the body was replaced, read back and diffed by
#      hand four times, and the diff failed every time on the trailing
#      newline alone: GitHub keeps the body as sent, trailing newline
#      included, and `gh --jq .body` prints one more after it. Here trailing
#      newlines are ignored on both sides; any other difference is printed
#      and fails. This shows whether GitHub holds what was sent; it cannot
#      catch a file that was already garbled when it was written.
#   7. What `push` sends is HEAD; the branch only says where it goes. `push
#      <branch>` used to run `git push -u <remote> <branch>`, which sends the
#      local branch of that name. In a detached worktree (how a PR branch
#      that is checked out in another worktree is worked on) the new commit
#      on HEAD stayed behind, and `HEAD=` and `T=` were printed with exit 0
#      for a push that sent nothing (issue #103). A detached HEAD now goes
#      out as HEAD:refs/heads/<branch>, to a branch the remote already has
#      (a mistyped name would create one). On another branch, the push is
#      refused unless <branch> is the same commit as HEAD. A local branch is
#      looked up in the list of refs, not on disk: where the file system
#      ignores case, git takes Feat/X for feat/x there, and a remote that
#      tells the two apart would get a new branch from a push that names it.
#   8. <branch> is a name, never a refspec. The checks of rules 4 and 5 read
#      it as typed, so `push HEAD:main` reached main and `push +feat/x` was a
#      force push, both with exit 0. A name with `:`, or one that starts
#      with `+` or `refs/`, is refused, and the push names full refs: the
#      branch on the remote has the name of the local one. Before, git chose
#      the destination of `git push -u <remote> <branch>`, and with
#      push.default=upstream that was the upstream of the branch: a branch
#      made from origin/main without --no-track was pushed to main.
#   9. The time of a log row comes from the clock, not from the caller. Rows
#      typed by hand carried guessed times, and one PR had to correct them
#      twice (issue #75). `log` adds one row right after the last row of the
#      `## ログ` table, or writes nothing: where it cannot tell which row is
#      the last one (a second `## ログ`, a table cut in two by a blank line,
#      text right under the table), or where the column is not in JST, it
#      names the line and stops. JST is written as the POSIX TZ JST-9: with
#      a zone name, `date` prints UTC and exits 0 where the zone data is
#      missing.
#
# Usage:
#   gate-round.sh push [<branch>] [--remote <name>] [--allow-closed-pr]
#       Capture T, push HEAD to <branch> on <remote> (default: the current
#       branch, origin), then print `HEAD=<short sha>` and `T=<ISO8601 UTC>`.
#       On <branch> itself this is `git push -u`. On a detached HEAD, <branch>
#       is required and must already be on the remote: HEAD goes to it, and
#       the local branch of that name, if any, is not moved. On another
#       branch, <branch> must be the same commit as HEAD. The destination is
#       always the branch of that name on <remote>, whatever push.default is.
#       Refuses main / master / the remote's default branch, a name shaped
#       like a refspec (rule 8), and a branch whose PRs are all merged or
#       closed. Uncommitted changes are not part of the push; they are
#       reported on stderr.
#
#   gate-round.sh publish <PR> --summary <FILE> [--body <FILE>]
#                         [--done <THREAD_ID>=<REPLY_FILE>]...
#                         [--hold <THREAD_ID>=<REPLY_FILE>]...
#                         [--since <T>] [--allow-unpushed]
#       In this order: for each --done, reply and Resolve the thread; for each
#       --hold, reply and leave it open; then post FILE as a PR comment (the
#       round summary); then, with --body, replace the PR body and check it
#       as `body` does; then, with --since, print the unresolved-thread
#       status so the round ends on a visible 0.
#       --done  a finding you fixed  (gate-threads.sh done)
#       --hold  a finding you left open (gate-threads.sh reply; never resolved)
#       --body  the whole new PR body: make it from the current one
#               (gh pr view <PR> --json body --jq .body), so that edits made
#               on GitHub are not overwritten by an older file
#
#   gate-round.sh body <PR> <FILE>
#       Replace the PR body with FILE (`gh pr edit --body-file`), read it back
#       (`gh pr view --json body`) and compare (rule 6). For use outside a
#       round, such as after the final report: unlike publish, it does not
#       check that the local HEAD is the PR head.
#
#   gate-round.sh log <STATE_FILE> <STEP> <TEXT>
#       Add the row `| <now in JST> | <STEP> | <TEXT> |` to the end of the
#       `## ログ` table of STATE_FILE, and print it. STEP and TEXT are one line
#       each, given as they should read: every `|` in them is written as `\|`,
#       so do not escape it yourself. The table needs three columns, the first
#       headed 日時(JST). The rest of the file is kept byte for byte (a last
#       line without a newline gets one when the row goes after it). While it
#       writes, it holds the directory STATE_FILE.lock; a second `log` waits
#       for it up to 10 seconds. A STATE_FILE that is a symbolic link is
#       refused. Without --dry-run, exit 0 means that the row was written
#       (even if it could not be printed); any other exit, that nothing was.
#
#   --dry-run (anywhere) prints what would be done instead of doing it.
#
# Environment:
#   GATE_THREADS  path to gate-threads.sh (default: the fix-copilot-review
#                 skill next to this one)
#
# Text that goes to GitHub (replies, summary, body) is only ever read from
# files, never from the command line, for the same quoting reasons as
# gate-threads.sh. The row of `log` is one line for a local file and is taken
# from the command line: put STEP and TEXT in single quotes, or the shell runs
# what is between backquotes.
set -euo pipefail

# How long `publish` waits for GitHub to report the just-pushed HEAD as the PR head.
HEAD_WAIT=60
HEAD_STEP=5

# How often `log` tries to take the lock of the state file, LOCK_STEP seconds apart.
LOCK_TRIES=50
LOCK_STEP=0.2

DRY_RUN=0
ARGS=()
for arg in "$@"; do
	if [ "$arg" = "--dry-run" ]; then
		DRY_RUN=1
	else
		ARGS+=( "$arg" )
	fi
done
set -- "${ARGS[@]+"${ARGS[@]}"}"

usage() {
	# The header comment, up to the first line that is not a comment.
	awk 'NR > 2 && !/^#/ { exit } NR > 2 { sub(/^# ?/, ""); print }' "$0"
	exit 64
}

die() {
	echo "gate-round: $*" >&2
	exit 1
}

# Print a command in dry-run mode, run it otherwise.
run() {
	if [ "$DRY_RUN" -eq 1 ]; then
		printf '+'
		printf ' %q' "$@"
		printf '\n'
	else
		"$@"
	fi
}

gate_threads_path() {
	local here
	here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
	echo "${GATE_THREADS:-${here}/../../fix-copilot-review/scripts/gate-threads.sh}"
}

default_branch() {
	local ref
	ref="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)"
	echo "${ref#origin/}"
}

# Refuse when the branch has PRs and none of them is open (rule 5). `gh pr
# list --head` is used rather than `gh pr view <branch>`, which picks one PR
# by its own preference; here every PR for the branch is seen. When gh cannot
# answer, warn and let the push go: the check is a safety net, and a missing
# gh or an auth problem should not block a gate round.
check_pr_open() {
	local branch="$1" out
	if ! command -v gh >/dev/null 2>&1; then
		echo "gate-round: warning: gh not found; could not check whether a PR for $branch is still open" >&2
		return 0
	fi
	if ! out="$(gh pr list --head "$branch" --state all --limit 100 \
		--json number,state --jq '.[] | "\(.number) \(.state)"' 2>&1)"; then
		echo "gate-round: warning: could not check whether a PR for $branch is still open: $out" >&2
		return 0
	fi
	# No PR yet: the first push, before `gh pr create`.
	[ -n "$out" ] || return 0
	if LC_ALL=C grep -q ' OPEN$' <<<"$out"; then
		return 0
	fi
	local prs
	prs="$(printf '%s\n' "$out" | sed 's/^/#/' | paste -sd ',' - | sed 's/,/, /g')"
	die "refusing to push $branch: none of its PRs is open ($prs). These commits would not reach the base branch; land them another way (a new PR, or a cherry-pick where docs-only commits may go straight to the base branch), or pass --allow-closed-pr"
}

# Rule 8: the argument of push is the name of a branch. The second test also
# turns down what git itself would not take as one (a space, `..`, `~`).
check_branch_name() {
	local branch="$1"
	case "$branch" in
		*:*|+*|refs/*)
			die "not a branch name: $branch (push takes the name of a branch, such as feat/x; a refspec, a leading + and a leading refs/ are refused)"
			;;
	esac
	git check-ref-format "refs/heads/$branch" >/dev/null 2>&1 || die "not a branch name: $branch"
}

# Whether the remote has the branch: 0 yes, 1 no. ls-remote matches its
# pattern against the tail of each ref, so the ref column is compared whole.
# When the remote cannot be asked, stop: the push would fail on the same thing.
remote_has_branch() {
	local remote="$1" branch="$2" out ref
	if ! out="$(git ls-remote "$remote" "refs/heads/$branch" 2>&1)"; then
		die "could not ask $remote whether it has the branch $branch: $out"
	fi
	while IFS=$'\t' read -r _ ref; do
		[ "$ref" != "refs/heads/$branch" ] || return 0
	done <<<"$out"
	return 1
}

# The local branch git finds for <name>, as "<sha> <ref>", or nothing. git
# does the matching, on the names in its list of refs:
#   - Not `git rev-parse refs/heads/<name>`, which asks the file system. With
#     loose refs on one that ignores case (macOS) it finds feat/x for Feat/X,
#     the commit is the one HEAD is, and a push that names refs/heads/Feat/X
#     would make that branch on a remote that tells the two apart.
#   - Not a comparison of the typed bytes with the ref either. Where
#     core.precomposeunicode is set (macOS), a name typed in decomposed form
#     is the branch git stores in composed form, and the push used to take
#     it. The ref printed here is the spelling to go on with.
# for-each-ref answers refs/heads/feat with every branch under feat/ as
# well: the branch itself is the ref with as many components as the name
# (when there is no answer, the one empty line read below has none).
local_branch() {
	local want="refs/heads/$1" sha ref a b
	a="${want//[^\/]/}"
	while read -r sha ref; do
		b="${ref//[^\/]/}"
		if [ "${#a}" -eq "${#b}" ]; then
			echo "$sha $ref"
			return 0
		fi
	done <<<"$(git for-each-ref --format='%(objectname) %(refname)' "$want")"
	return 0
}

cmd_push() {
	local remote="origin" branch="" allow_closed_pr=0
	while [ $# -gt 0 ]; do
		case "$1" in
			--remote) [ $# -ge 2 ] || die "--remote needs a name"; remote="$2"; shift 2 ;;
			--allow-closed-pr) allow_closed_pr=1; shift ;;
			-*) die "unknown option for push: $1" ;;
			*) [ -z "$branch" ] || die "push takes at most one branch"; branch="$1"; shift ;;
		esac
	done

	local cur
	cur="$(git branch --show-current)"
	[ -n "$branch" ] || branch="$cur"
	[ -n "$branch" ] || die "detached HEAD: pass a branch name (HEAD is pushed to that branch on the remote)"
	check_branch_name "$branch"

	# From here on <branch> is spelled as git spells it, if there is a local
	# branch of that name (see local_branch): the checks below, gh and the
	# push all read it.
	local found local_sha=""
	found="$(local_branch "$branch")"
	if [ -n "$found" ]; then
		local_sha="${found%% *}"
		branch="${found#* refs/heads/}"
	fi

	local dflt
	dflt="$(default_branch)"
	if [ "$branch" = "main" ] || [ "$branch" = "master" ] || { [ -n "$dflt" ] && [ "$branch" = "$dflt" ]; }; then
		die "refusing to push the default branch ($branch) from a gate round"
	fi

	# Rule 7: what goes out is HEAD. On the branch itself that is the branch.
	# Detached, HEAD is named as the source (and -u is left out: there is no
	# branch here to track with). On another branch, <branch> has to be the
	# commit HEAD is, or HEAD= below would name a commit that was not pushed.
	# Not detached, git has to list a local branch under the name that is
	# pushed, for the branch HEAD is on as well: after `git switch Feat/X`,
	# HEAD names Feat/X while the branch is feat/x (see local_branch).
	local head_sha src="refs/heads/$branch" detached=0
	head_sha="$(git rev-parse --verify --quiet HEAD)" || die "HEAD has no commit to push"
	if [ -z "$cur" ]; then
		detached=1
		src="HEAD"
	else
		if [ -z "$local_sha" ]; then
			[ "$cur" != "$branch" ] \
				|| die "HEAD is on $cur, and no local branch is spelled that way (HEAD names another spelling of a branch, on a file system that ignores case). Check the branch out by its own name and run push again"
			die "you are on $cur, and there is no local branch $branch to push. Run push on the branch this round ends on"
		fi
		[ "$local_sha" = "$head_sha" ] \
			|| die "refusing to push $branch (${local_sha:0:7}): HEAD is ${head_sha:0:7} on $cur, so HEAD= would name a commit that was not pushed. Run push on the branch this round ends on"
	fi

	if [ "$allow_closed_pr" -eq 0 ]; then
		check_pr_open "$branch"
	fi

	if [ "$detached" -eq 1 ]; then
		remote_has_branch "$remote" "$branch" \
			|| die "refusing to push a detached HEAD to $branch: $remote has no branch of that name, and a mistyped name would create one. The first push of a new branch is made on that branch itself: run push in a worktree that has it checked out"
		echo "gate-round: detached HEAD: pushing HEAD ${head_sha:0:7} to $branch on $remote" >&2
		if [ -n "$local_sha" ] && [ "$local_sha" != "$head_sha" ]; then
			echo "gate-round: note: the local branch $branch stays at ${local_sha:0:7}; only the branch on $remote moves" >&2
		fi
	fi

	if [ -n "$(git status --porcelain)" ]; then
		echo "gate-round: warning: uncommitted changes are not part of this push:" >&2
		git status --short >&2
	fi

	# T is taken right before the push; it is printed only if the push worked.
	local t
	t="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	if [ "$detached" -eq 1 ]; then
		run git push "$remote" "$src:refs/heads/$branch"
	else
		run git push -u "$remote" "$src:refs/heads/$branch"
	fi

	if [ "$DRY_RUN" -eq 1 ]; then
		echo "HEAD=$(git rev-parse --short HEAD) (not pushed: dry run)"
	else
		echo "HEAD=$(git rev-parse --short HEAD)"
	fi
	echo "T=$t"
}

# Split "ID=file" into $ENTRY_ID / $ENTRY_FILE.
split_entry() {
	local flag="$1" value="$2"
	case "$value" in
		*=*) ;;
		*) die "$flag expects THREAD_ID=REPLY_FILE, got: $value" ;;
	esac
	ENTRY_ID="${value%%=*}"
	ENTRY_FILE="${value#*=}"
	[ -n "$ENTRY_ID" ] || die "$flag: empty thread id in: $value"
	[ -n "$ENTRY_FILE" ] || die "$flag: empty file in: $value"
	case "$ENTRY_ID" in
		*[!A-Za-z0-9_-]*) die "$flag: thread id has unexpected characters: $ENTRY_ID" ;;
	esac
}

require_file() {
	local what="$1" file="$2"
	[ -f "$file" ] || die "$what not found: $file"
	[ -s "$file" ] || die "$what is empty: $file"
}

# The body replaces the whole PR description, so a file of blank lines would
# wipe it.
require_body_file() {
	local file="$1"
	require_file "body file" "$file"
	LC_ALL=C grep -q '[^[:space:]]' "$file" || die "body file has only blank lines (it would empty the PR body): $file"
}

check_pr_number() {
	case "$1" in
		''|*[!0-9]*) die "PR must be a number, got: $1" ;;
	esac
}

# The line that replaces the body again, quoted to be pasted as it is. gh
# finds the PR's repository from the directory it runs in (or GH_REPO), and
# the same number in another repository is another PR, so the line first goes
# to the top of this work tree (outside one, such as inside .git, to the
# directory this ran in, where gh found the PR) and keeps GH_REPO when it is
# set. The paths are absolute, so it can be pasted from any directory.
body_rerun_line() {
	local self file="$2" top prefix=""
	self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
	case "$file" in
		/*) ;;
		*) file="$PWD/$file" ;;
	esac
	if top="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$top" ]; then
		prefix="cd $(printf '%q' "$top") && "
	else
		prefix="cd $(printf '%q' "$PWD") && "
	fi
	if [ -n "${GH_REPO:-}" ]; then
		prefix="${prefix}GH_REPO=$(printf '%q' "$GH_REPO") "
	fi
	printf '  %s%q body %q %q\n' "$prefix" "$self" "$1" "$file"
}

# Replace the body of PR $1 with file $2, read it back and compare (rule 6).
# On a failure, say on stderr which of the three it was (not sent; sent but
# not read back; sent but different) and return 1.
replace_body() {
	local pr="$1" file="$2" want got
	if [ "$DRY_RUN" -eq 1 ]; then
		run gh pr edit "$pr" --body-file "$file"
		echo "+ (then read the body back with gh pr view $pr --json body and compare it with $file)"
		return 0
	fi
	# Command substitution drops the trailing newlines of both sides: GitHub
	# keeps the body as sent, trailing newline included, and --jq adds one.
	if ! want="$(cat "$file")"; then
		echo "gate-round: could not read the body file: $file" >&2
		return 1
	fi
	if ! gh pr edit "$pr" --body-file "$file"; then
		echo "gate-round: could not replace the body of PR #$pr (gh pr edit failed). See what it holds now: gh pr view $pr --json body --jq .body" >&2
		return 1
	fi
	if ! got="$(gh pr view "$pr" --json body --jq .body)"; then
		echo "gate-round: sent the body of PR #$pr, but could not read it back to compare it with $file. Check it by hand: gh pr view $pr --json body --jq .body" >&2
		return 1
	fi
	if [ "$got" != "$want" ]; then
		echo "gate-round: sent the body of PR #$pr, but it reads back different from $file (trailing newlines aside):" >&2
		diff -u --label "$file" --label "PR #$pr body on GitHub" <(printf '%s\n' "$want") <(printf '%s\n' "$got") >&2 || true
		return 1
	fi
	echo "gate-round: replaced the body of PR #$pr with $file; read back, it is the same (trailing newlines aside)"
}

cmd_body() {
	[ $# -ge 1 ] || usage
	check_pr_number "$1"
	[ $# -ge 2 ] || die "body needs a file: gate-round.sh body <PR> <FILE>"
	[ $# -eq 2 ] || die "body takes one file, got also: ${*:3}"
	require_body_file "$2"
	command -v gh >/dev/null 2>&1 || die "gh is required"
	replace_body "$1" "$2" || exit 1
}

cmd_publish() {
	[ $# -ge 1 ] || usage
	local pr="$1"
	shift
	check_pr_number "$pr"

	local summary="" body="" since="" allow_unpushed=0
	local kinds=() ids=() files=()
	while [ $# -gt 0 ]; do
		case "$1" in
			--summary) [ $# -ge 2 ] || die "--summary needs a file"; summary="$2"; shift 2 ;;
			--body)
				# An empty value (an unset variable) must not pass for "no --body".
				[ $# -ge 2 ] || die "--body needs a file"
				[ -n "$2" ] || die "--body needs a file, got an empty path"
				body="$2"
				shift 2
				;;
			--since) [ $# -ge 2 ] || die "--since needs a timestamp"; since="$2"; shift 2 ;;
			--allow-unpushed) allow_unpushed=1; shift ;;
			--done|--hold)
				[ $# -ge 2 ] || die "$1 needs THREAD_ID=REPLY_FILE"
				split_entry "$1" "$2"
				kinds+=( "${1#--}" )
				ids+=( "$ENTRY_ID" )
				files+=( "$ENTRY_FILE" )
				shift 2
				;;
			*) die "unknown option for publish: $1" ;;
		esac
	done

	[ -n "$summary" ] || die "--summary is required (the round summary comment)"

	# Validate everything before posting anything. (Loops run over a count,
	# not "${!ids[@]}": an empty array trips `set -u` on macOS's bash 3.2.)
	require_file "summary file" "$summary"
	[ -z "$body" ] || require_body_file "$body"
	local i j count="${#ids[@]}"
	for (( i = 0; i < count; i++ )); do
		require_file "reply file for ${ids[$i]}" "${files[$i]}"
		for (( j = i + 1; j < count; j++ )); do
			if [ "${ids[$i]}" = "${ids[$j]}" ]; then
				die "thread listed twice: ${ids[$i]}"
			fi
		done
	done

	local gt
	gt="$(gate_threads_path)"
	if [ "$count" -gt 0 ] || [ -n "$since" ]; then
		[ -x "$gt" ] || die "gate-threads.sh not found or not executable: $gt (set GATE_THREADS)"
	fi
	command -v gh >/dev/null 2>&1 || die "gh is required"

	if [ "$allow_unpushed" -eq 0 ]; then
		# GitHub moves the PR head a few seconds after a push lands: wait for it
		# instead of refusing a publish that follows its push immediately.
		local local_head pr_head waited=0
		local_head="$(git rev-parse HEAD)"
		while :; do
			pr_head="$(gh pr view "$pr" --json headRefOid --jq .headRefOid)"
			[ "$local_head" != "$pr_head" ] || break
			if [ "$waited" -ge "$HEAD_WAIT" ]; then
				die "local HEAD ${local_head:0:7} is not the PR head ${pr_head:0:7} after ${HEAD_WAIT}s: push first (replies must point at commits GitHub has), or pass --allow-unpushed"
			fi
			echo "gate-round: PR head is ${pr_head:0:7}, local HEAD is ${local_head:0:7}; waiting for GitHub to catch up (${waited}/${HEAD_WAIT}s)" >&2
			sleep "$HEAD_STEP"
			waited=$((waited + HEAD_STEP))
		done
	fi

	local posted=() n
	for (( i = 0; i < count; i++ )); do
		if [ "${kinds[$i]}" = "done" ]; then
			n="done"
		else
			n="reply"
		fi
		if ! run "$gt" "$n" "$pr" "${ids[$i]}" "${files[$i]}"; then
			{
				echo "gate-round: stopped at ${kinds[$i]} ${ids[$i]}."
				if [ "${#posted[@]}" -gt 0 ]; then
					echo "gate-round: already posted: ${posted[*]}"
				else
					echo "gate-round: nothing was posted yet."
				fi
				echo "gate-round: rerun with the remaining entries only (and the summary), or those threads get a second reply."
				if [ -n "$body" ]; then
					echo "gate-round: the PR body is not replaced yet; keep --body $body in that rerun."
				fi
			} >&2
			exit 1
		fi
		posted+=( "${kinds[$i]}:${ids[$i]}" )
	done

	if ! run gh pr comment "$pr" --body-file "$summary"; then
		{
			echo "gate-round: the summary comment failed."
			if [ "${#posted[@]}" -gt 0 ]; then
				echo "gate-round: already posted: ${posted[*]}"
			else
				echo "gate-round: already posted: none"
			fi
			echo "gate-round: post the summary by hand: gh pr comment $pr --body-file $summary"
			if [ -n "$body" ]; then
				echo "gate-round: the PR body is not replaced yet; after the summary, replace it with:"
				body_rerun_line "$pr" "$body"
			fi
		} >&2
		exit 1
	fi
	posted+=( "summary" )

	if [ -n "$body" ] && ! replace_body "$pr" "$body"; then
		{
			echo "gate-round: already posted: ${posted[*]}"
			echo "gate-round: do not rerun publish (it would post the replies and the summary again); replace the body alone (doing it again does no harm):"
			body_rerun_line "$pr" "$body"
		} >&2
		exit 1
	fi

	if [ -n "$since" ]; then
		run "$gt" status "$pr" "$since"
	fi
}

# Where the next row of the log goes, from the state file on stdin. Prints
#   ok <line of the last row> <lines in the file> <1 if the table is CRLF, or 0>
#   no <why there is no such place>
# Names are compared as strings: under LC_ALL=C they are only bytes.
log_spot() {
	LC_ALL=C awk '
		function stop(why) { if (msg == "") msg = why }
		function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
		{
			line = $0
			cr = sub(/\r$/, "", line)
			text = trim(line)
			heading = (line ~ /^#+([ \t]|$)/)
			row = (line ~ /^ ? ? ?[|]/)
		}
		line ~ /^##[ \t]/ {
			name = line
			sub(/^##[ \t]+/, "", name)
			if (trim(name) == "ログ") {
				if (found) stop("a second `## ログ` in line " NR " (the first is in line " found ")")
				else { found = NR; state = "before"; next }
			}
		}
		heading { if (state != "") state = "done"; next }
		state == "before" && row {
			n = split(text, c, "|")
			first = trim(c[2])
			if (n != 5 || c[5] != "")
				stop("the table in line " NR " does not have the three columns 日時(JST), ステップ, 内容")
			else if (first != "日時(JST)" && first != "日時（JST）")
				stop("the first column in line " NR " is not headed 日時(JST), so a time in JST does not belong there")
			crlf = cr
			state = "rule"
			next
		}
		state == "rule" {
			rule = text
			gsub(/[ \t]/, "", rule)
			if (rule !~ /^[|]:?-+:?[|]:?-+:?[|]:?-+:?[|]$/)
				stop("line " NR " is not the |---|---|---| line of the table above it")
			last = NR
			state = "rows"
			next
		}
		state == "rows" {
			if (row) { last = NR; next }
			if (text != "") stop("text right under the last row of the table, in line " NR " (put a blank line between them)")
			state = "after"
			next
		}
		state == "after" && row {
			stop("the table goes on after a blank line, in line " NR " (remove the blank line above it, or give the second table a heading of its own)")
		}
		END {
			if (!found) stop("no `## ログ` heading")
			if (!last) stop("no table under `## ログ`")
			if (msg != "") print "no " msg
			else print "ok " last " " NR " " crlf
		}
	'
}

# Read the answer of log_spot for file $1 into LOG_LAST, LOG_LINES and LOG_CR.
# $2 is the name to show.
find_log_spot() {
	local spot form='^ok ([0-9]+) ([0-9]+) ([01])$'
	spot="$(log_spot < "$1")" || die "could not read the log table of $2 (awk failed); nothing was written"
	case "$spot" in
		"no "*) die "nothing was written to $2: ${spot#no }" ;;
	esac
	[[ "$spot" =~ $form ]] || die "could not read the log table of $2 (awk answered: $spot); nothing was written"
	LOG_LAST="${BASH_REMATCH[1]}"
	LOG_LINES="${BASH_REMATCH[2]}"
	LOG_CR="${BASH_REMATCH[3]}"
}

# The current time in JST, checked for its form: a `date` that fails, or
# prints something else, must not reach the log.
log_now() {
	local now
	now="$(LC_ALL=C TZ=JST-9 date '+%Y-%m-%d %H:%M')" || die "could not read the time (date failed); nothing was written"
	case "$now" in
		[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\ [0-9][0-9]:[0-9][0-9]) ;;
		*) die "could not read the time (date answered: $now); nothing was written" ;;
	esac
	echo "$now"
}

size_of() {
	local n
	n="$(LC_ALL=C wc -c < "$1")" || return 1
	n="${n//[[:space:]]/}"
	case "$n" in
		''|*[!0-9]*) return 1 ;;
	esac
	echo "$n"
}

# The lock is a directory next to the state file; the working copies are in
# it, on the same file system, so the last step is one rename.
LOG_LOCK=""
log_unlock() {
	[ -n "$LOG_LOCK" ] || return 0
	# A second signal must not end the clean-up halfway.
	trap '' HUP INT TERM
	rm -f "$LOG_LOCK/old" "$LOG_LOCK/row" "$LOG_LOCK/new" || true
	rmdir "$LOG_LOCK" 2>/dev/null || true
	LOG_LOCK=""
}

# A signal ends the script, except while mkdir runs: LOG_LOCK is not set yet
# then, so the clean-up would leave the new directory behind.
LOG_MKDIR=0
LOG_MKDIR_ERR=""
LOG_SIGNAL=""
log_stop() {
	if [ "$LOG_MKDIR" -eq 1 ]; then
		LOG_SIGNAL="$1"
	else
		# Here and not only in the trap for EXIT: the signal may have come
		# when that trap had begun, and it is not run a second time. Not in
		# the child of a $(...): in bash 3.2 a signal can find it with this
		# handler still set, and the lock is the parent's to remove (by the
		# time the parent does so too, it may be the lock of another log).
		trap '' HUP INT TERM
		[ "$BASH_SUBSHELL" -ne 0 ] || log_unlock
		exit "$1"
	fi
}

# Ask for the lock once.
log_try_lock() {
	LOG_MKDIR=1
	if LOG_MKDIR_ERR="$(trap '' HUP INT TERM; mkdir "$1" 2>&1)"; then
		LOG_LOCK="$1"
	fi
	LOG_MKDIR=0
	[ -z "$LOG_SIGNAL" ] || exit "$LOG_SIGNAL"
	[ -n "$LOG_LOCK" ]
}

log_take_lock() {
	local lock="$1" tries=0
	trap log_unlock EXIT
	trap 'log_stop 129' HUP
	trap 'log_stop 130' INT
	trap 'log_stop 143' TERM
	# Not `exit 141`: with stderr a closed pipe, bash 5 came back to that trap
	# from inside itself and never ran the one for EXIT. Ignored, a write to a
	# closed pipe is an ordinary failure.
	trap '' PIPE
	while :; do
		! log_try_lock "$lock" || return 0
		tries=$((tries + 1))
		# Not there and not to be made: waiting would not help.
		if [ ! -e "$lock" ] && [ ! -w "$(dirname "$lock")" ]; then
			tries="$LOCK_TRIES"
		fi
		[ "$tries" -lt "$LOCK_TRIES" ] \
			|| die "could not take the lock $lock ($LOG_MKDIR_ERR); nothing was written. If it is there and no other gate-round.sh log is running, one was killed and left it. Remove it with:
  rm -f $(printf '%q %q %q' "$lock/old" "$lock/row" "$lock/new") && rmdir $(printf '%q' "$lock")"
		sleep "$LOCK_STEP"
	done
}

check_log_text() {
	local what="$1" text="$2"
	case "$text" in
		*$'\n'*|*$'\r'*) die "$what must be one line; nothing was written" ;;
	esac
	[ -n "${text//[[:space:]]/}" ] || die "$what is empty; nothing was written"
}

# The row, with every | in the two cells escaped. The replacement is in a
# variable: how a backslash written in the expansion itself is read differs
# between bash versions.
log_row() {
	local bar='\|'
	printf '| %s | %s | %s |' "$1" "${2//|/$bar}" "${3//|/$bar}"
}

cmd_log() {
	[ $# -ge 1 ] || usage
	[ $# -eq 3 ] || die "log takes a state file, a step and a text (each in single quotes), got $# arguments; nothing was written"
	local shown="$1" step="$2" text="$3" file row now eol=$'\n'
	check_log_text "the step" "$step"
	check_log_text "the text" "$text"
	# The rename below would replace the link and leave the file it names as it was.
	[ ! -L "$shown" ] || die "the state file is a symbolic link; pass the file it points to: $shown"
	require_file "state file" "$shown"
	[ -w "$shown" ] || die "the state file is not writable: $shown"
	case "$shown" in
		/*) file="$shown" ;;
		*) file="$PWD/$shown" ;;
	esac

	if [ "$DRY_RUN" -eq 1 ]; then
		find_log_spot "$file" "$shown"
		now="$(log_now)" || exit 1
		log_row "$now" "$step" "$text"
		echo
		echo "gate-round: dry run: nothing was written (the row would go after line $LOG_LAST of $shown)" >&2
		return 0
	fi

	log_take_lock "$file.lock"
	local old="$LOG_LOCK/old" add="$LOG_LOCK/row" new="$LOG_LOCK/new"
	# `new` starts as a copy for the mode of the file; its content is replaced.
	{ cp -p "$file" "$old" && cp -p "$old" "$new"; } || die "could not copy $shown; nothing was written"
	find_log_spot "$old" "$shown"
	[ "$LOG_CR" -eq 0 ] || eol=$'\r\n'
	# Read with the lock held, so the rows are in the order of their times.
	now="$(log_now)" || exit 1
	row="$(log_row "$now" "$step" "$text")"
	{
		# The last row is the last line of a file that does not end in a newline.
		if [ "$LOG_LAST" -eq "$LOG_LINES" ] && [ -n "$(LC_ALL=C tail -c 1 "$old")" ]; then
			printf '%s' "$eol"
		fi
		printf '%s%s' "$row" "$eol"
	} > "$add" || die "could not write in $LOG_LOCK; nothing was written to $shown"
	{
		LC_ALL=C head -n "$LOG_LAST" "$old" && cat "$add" && LC_ALL=C tail -n "+$((LOG_LAST + 1))" "$old"
	} > "$new" || die "could not write in $LOG_LOCK; nothing was written to $shown"

	# The tools above can fail without saying so: the new version has to be the
	# old one plus the row, with the row on a line of its own.
	local old_size add_size new_size got
	{ old_size="$(size_of "$old")" && add_size="$(size_of "$add")" && new_size="$(size_of "$new")"; } \
		|| die "could not check the new version of $shown; nothing was written"
	[ "$new_size" -eq $((old_size + add_size)) ] \
		|| die "the new version of $shown is $new_size bytes, not $old_size + $add_size; nothing was written"
	got="$(LC_ALL=C sed -n "$((LOG_LAST + 1))p" "$new")" || got=""
	[ "${got%$'\r'}" = "$row" ] || die "the row did not get a line of its own in the new version of $shown; nothing was written"
	cmp -s "$file" "$old" || die "$shown was changed by something else in the meantime; nothing was written. Run log again"
	# From here on the row is written: a signal, or a closed output, must not
	# make it look as if it were not.
	trap '' HUP INT TERM
	mv -f "$new" "$file" || die "could not replace $shown; nothing was written"
	log_unlock
	printf '%s\n' "$row" || echo "gate-round: the row was written to $shown, but could not be printed" >&2 || true
}

sub="${1:-}"
[ -n "$sub" ] || usage
shift || true

case "$sub" in
	push) cmd_push "$@" ;;
	publish) cmd_publish "$@" ;;
	body) cmd_body "$@" ;;
	log) cmd_log "$@" ;;
	-h|--help|help) usage ;;
	*) echo "gate-round: unknown command: $sub" >&2; usage ;;
esac
