#!/usr/bin/env bash
# Scenario tests for gate-round.sh using a fake gh and a fake gate-threads.sh
# (no network, no real PR). Usage: bash test-gate-round.sh [path/to/gate-round.sh]
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/gate-round.sh}"
# gate-round.sh passes GH_REPO on in the line it prints; one from the caller's
# environment would change those lines.
unset GH_REPO
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()   { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad()  { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
check() { # name, condition-as-exit-status
	if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1"; fi
}
# Newer checks take a command (expect NAME CMD...), not `[ ... ]; check $?`,
# which shellcheck flags as SC2319.
expect()   { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
has()      { LC_ALL=C grep -q -- "$1" <<<"$OUT"; }
hasnt()    { ! LC_ALL=C grep -q -- "$1" <<<"$OUT"; }
has_line() { LC_ALL=C grep -qxF -- "$1" <<<"$OUT"; }
rc_is()    { [ "$RC" -eq "$1" ]; }
rc_not()   { [ "$RC" -ne "$1" ]; }
no_posts() { [ -z "$(calls)" ]; }
no_views() { [ ! -s "$LOG.view" ]; }
no_head_lookup() { [ ! -e "$LOG.prview" ]; }
no_edit()  { ! LC_ALL=C grep -q '^gh pr edit' <<<"$(calls)"; }
calls_are() { [ "$(calls)" = "$1" ]; }
views_are() { [ "$(cat "$LOG.view" 2>/dev/null)" = "$1" ]; }
# The body GitHub was sent is byte for byte the file.
sent_as() { cmp -s -- "$1" "$LOG.body"; }

# ---- fixtures: bare remote + clone on a feature branch
git init -q --bare "$W/remote.git"
git clone -q "$W/remote.git" "$W/repo" 2>/dev/null
cd "$W/repo"
git config user.email t@example.com
git config user.name tester
git checkout -q -b main
echo a > a.txt && git add a.txt && git commit -q -m init && git push -q -u origin main 2>/dev/null
git checkout -q -b feat/x
echo b > b.txt && git add b.txt && git commit -q -m "feat: b"
HEAD_SHA="$(git rev-parse HEAD)"

# ---- fakes
mkdir -p "$W/bin"
LOG="$W/calls.log"
# `sleep` is replaced so publish's wait for the PR head passes instantly; its
# calls go to their own log so the exact-order checks on $FAKE_LOG stay clean.
cat > "$W/bin/sleep" <<'EOF'
#!/usr/bin/env bash
echo "sleep $*" >> "$FAKE_LOG.sleep"
exit 0
EOF
cat > "$W/bin/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$1 $2" = "pr edit" ]; then
  # Only the shape gate-round.sh sends: pr edit <N> --body-file <FILE>.
  if [ "$#" -ne 5 ] || [ "$4" != "--body-file" ]; then echo "unexpected gh call: $*" >&2; exit 99; fi
  echo "gh $*" >> "$FAKE_LOG"
  # Where it ran and which GH_REPO it saw: gh picks the repository from them.
  pwd > "$FAKE_LOG.pwd"
  printf '%s\n' "${GH_REPO:-}" > "$FAKE_LOG.ghrepo"
  [ -z "${FAKE_FAIL_EDIT:-}" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
  # What GitHub keeps: the file as sent (trailing newline included), unless
  # FAKE_BODY_SED changes it or FAKE_BODY_STRIP drops the trailing newlines.
  if [ -n "${FAKE_BODY_SED:-}" ]; then
    LC_ALL=C sed "$FAKE_BODY_SED" "$5" > "$FAKE_LOG.body" || exit 1
  elif [ -n "${FAKE_BODY_STRIP:-}" ]; then
    printf '%s' "$(cat "$5")" > "$FAKE_LOG.body" || exit 1
  else
    cat "$5" > "$FAKE_LOG.body" || exit 1
  fi
  echo "https://github.com/o/r/pull/$3"
  exit 0
fi
if [ "$1 $2" = "pr view" ] && [ "${4:-}" = "--json" ] && [ "${5:-}" = "body" ]; then
  # The read-back has its own log, so the exact-order checks on $FAKE_LOG stay as they were.
  echo "gh $*" >> "$FAKE_LOG.view"
  if [ "$#" -ne 7 ] || [ "$6 $7" != "--jq .body" ]; then echo "unexpected gh call: $*" >&2; exit 99; fi
  [ -z "${FAKE_FAIL_VIEW_BODY:-}" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
  # --jq prints the string and then one more newline.
  cat "$FAKE_LOG.body" 2>/dev/null; echo
  exit 0
fi
if [ "$1 $2" = "pr view" ]; then
  # FAKE_PR_HEAD_LAG: that many `pr view` calls still answer the old head (GitHub catching up).
  n=$(( $(cat "$FAKE_LOG.prview" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FAKE_LOG.prview"
  if [ -n "${FAKE_PR_HEAD_LAG:-}" ] && [ "$n" -le "$FAKE_PR_HEAD_LAG" ]; then echo "0000000000000000000000000000000000000000"; else echo "${FAKE_PR_HEAD:-}"; fi
  exit 0
fi
if [ "$1 $2" = "pr list" ]; then
  # Which branch was asked about: its own log, as for `pr view`.
  echo "gh $*" >> "$FAKE_LOG.prlist"
  # FAKE_PR_LIST holds what the --jq filter would print: "<number> <state>" lines.
  [ -z "${FAKE_FAIL_PR_LIST:-}" ] || { echo "HTTP 401: Bad credentials" >&2; exit 1; }
  [ -z "${FAKE_PR_LIST:-}" ] || printf '%b\n' "$FAKE_PR_LIST"
  exit 0
fi
if [ "$1 $2" = "pr comment" ]; then
  echo "gh $*" >> "$FAKE_LOG"
  [ -z "${FAKE_FAIL_COMMENT:-}" ] || exit 1
  exit 0
fi
echo "unexpected gh call: $*" >&2; exit 99
EOF
cat > "$W/bin/gate-threads.sh" <<'EOF'
#!/usr/bin/env bash
echo "gate-threads $*" >> "$FAKE_LOG"
if [ "$1" = "done" ] || [ "$1" = "reply" ]; then
  [ "$3" != "${FAKE_FAIL_ID:-none}" ] || exit 1
fi
exit 0
EOF
chmod +x "$W/bin/gh" "$W/bin/gate-threads.sh" "$W/bin/sleep"
export PATH="$W/bin:$PATH" FAKE_LOG="$LOG" GATE_THREADS="$W/bin/gate-threads.sh"

printf 'reply one\n' > "$W/r1.md"
printf 'reply two\n' > "$W/r2.md"
printf 'summary\n' > "$W/sum.md"
: > "$W/empty.md"

run() { : > "$LOG"; rm -f "$LOG.sleep" "$LOG.prview" "$LOG.prlist" "$LOG.body" "$LOG.view" "$LOG.pwd" "$LOG.ghrepo"; OUT="$("$SCRIPT" "$@" 2>&1)"; RC=$?; }
sleeps() { cat "$LOG.sleep" 2>/dev/null; }
calls() { cat "$LOG" 2>/dev/null; }

echo "== push"
run push --dry-run
[ -z "$(git ls-remote --heads origin feat/x)" ]; check "push --dry-run does not push (remote has no feat/x)" $?
grep -q '^T=20' <<<"$OUT" ; check "push --dry-run still prints T" $?

run push
[ "$RC" -eq 0 ]; check "push succeeds" $?
grep -q "^HEAD=${HEAD_SHA:0:7}" <<<"$OUT"; check "push prints HEAD" $?
grep -Eq '^T=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' <<<"$OUT"; check "push prints T in ISO 8601 UTC" $?
[ "$(git ls-remote --heads origin feat/x | cut -c1-40)" = "$HEAD_SHA" ]; check "remote now has the pushed HEAD" $?

echo dirty > dirty.txt
run push
grep -q "uncommitted changes are not part of this push" <<<"$OUT"; check "push warns about uncommitted changes" $?
rm -f dirty.txt

git checkout -q main
run push
[ "$RC" -ne 0 ]; check "push refuses main" $?
grep -q "refusing to push the default branch" <<<"$OUT"; check "push explains the refusal" $?
git checkout -q feat/x

run push nonexistent-branch
[ "$RC" -ne 0 ]; check "push of a missing branch fails" $?
grep -q '^T=' <<<"$OUT" && bad "failed push must not print T" || ok "failed push prints no T"

echo "== push: the branch's PR must still be open"
echo c > c.txt && git add c.txt && git commit -q -m "docs: c"
NEW_SHA="$(git rev-parse HEAD)"
remote_head() { git ls-remote --heads origin feat/x | cut -c1-40; }

FAKE_PR_LIST="5 MERGED" run push
[ "$RC" -ne 0 ]; check "push refuses when the only PR is merged" $?
[ "$(remote_head)" = "$HEAD_SHA" ]; check "nothing was pushed for a merged PR" $?
grep -q '#5 MERGED' <<<"$OUT"; check "the refusal names the PR and its state" $?
grep -q -- '--allow-closed-pr' <<<"$OUT"; check "the refusal names the override" $?
grep -q '^T=' <<<"$OUT" && bad "refused push must not print T" || ok "refused push prints no T"

FAKE_PR_LIST="6 CLOSED" run push
[ "$RC" -ne 0 ] && [ "$(remote_head)" = "$HEAD_SHA" ]; check "push refuses when the only PR is closed" $?

FAKE_PR_LIST="5 MERGED" run push --dry-run
[ "$RC" -ne 0 ]; check "push --dry-run refuses a merged PR too" $?

FAKE_PR_LIST="5 MERGED\n7 OPEN" run push --dry-run
[ "$RC" -eq 0 ]; check "an open PR for a reused branch name lets the push go" $?

FAKE_FAIL_PR_LIST=1 run push --dry-run
[ "$RC" -eq 0 ] && grep -q "could not check whether a PR" <<<"$OUT"; check "a gh failure warns and lets the push go" $?

FAKE_PR_LIST="5 MERGED" run push --allow-closed-pr
[ "$RC" -eq 0 ] && [ "$(remote_head)" = "$NEW_SHA" ]; check "--allow-closed-pr pushes anyway" $?
HEAD_SHA="$NEW_SHA"

FAKE_PR_LIST="7 OPEN" run push
[ "$RC" -eq 0 ]; check "push goes ahead while the PR is open" $?

echo "== push: what goes out is HEAD (issue #103)"
# ls-remote matches its pattern against the tail of each ref: keep the line of
# the branch itself (awk reads to the end, so the pipe is not closed early).
remote_sha()   { git ls-remote "${2:-origin}" "refs/heads/$1" | LC_ALL=C awk -F'\t' -v ref="refs/heads/$1" '$2 == ref { print $1 }'; }
# An empty answer only counts when the remote (the repository) could be read:
# `remote_is feat/typo ""` and no_local must not pass on a failed git.
remote_is()    { local got; got="$(remote_sha "$1" "${3:-origin}")" || return 1; [ "$got" = "$2" ]; }
local_is()     { [ "$(git rev-parse --verify --quiet "refs/heads/$1")" = "$2" ]; }
no_local()     { local refs; refs="$(git for-each-ref --format='%(refname)' refs/heads)" || return 1; [ -n "$refs" ] && ! LC_ALL=C grep -qxF -- "refs/heads/$1" <<<"$refs"; }
upstream_is()  { [ "$(git rev-parse --abbrev-ref "$1@{u}" 2>/dev/null)" = "$2" ]; }
not_upstream() { git rev-parse --verify --quiet "refs/heads/$1" >/dev/null || return 1; ! upstream_is "$@"; }
no_result()    { hasnt '^HEAD=' && hasnt '^T='; }
# Which branch gh was asked about (the bytes of the name, as they were sent).
asked_pr_for()     { LC_ALL=C grep -qF -- "gh pr list --head $1 --state" "$LOG.prlist" 2>/dev/null; }
not_asked_pr_for() { [ -s "$LOG.prlist" ] && ! asked_pr_for "$1"; }

run push --dry-run
expect "on the branch itself, the push names full refs and keeps -u" has_line "+ git push -u origin refs/heads/feat/x:refs/heads/feat/x"

# A tag of the same name makes the short name ambiguous for git ("src refspec
# feat/x matches more than one"); the full refs are not.
git tag feat/x
run push
expect "a tag named like the branch does not stop the push" rc_is 0
expect "... and HEAD= is printed (tag of the same name)" has_line "HEAD=${HEAD_SHA:0:7}"
git tag -d feat/x >/dev/null

# On another branch, <branch> has to be the commit HEAD is. feat/x gets a
# commit that is not pushed yet, so the old `git push -u origin feat/x` had
# something to send: it sent it and printed the HEAD= of the branch it was on.
echo x2 > x2.txt && git add x2.txt && git commit -q -m "fix: x2"
X2_SHA="$(git rev-parse HEAD)"
git checkout -q -b feat/y
echo y > y.txt && git add y.txt && git commit -q -m "feat: y"
Y_SHA="$(git rev-parse HEAD)"

run push feat/x
expect "on another branch, a branch that is not HEAD is refused" rc_not 0
expect "... and the refusal names both commits" has "gate-round: refusing to push feat/x (${X2_SHA:0:7}): HEAD is ${Y_SHA:0:7} on feat/y"
expect "... nothing is pushed for it" remote_is feat/x "$HEAD_SHA"
expect "... and neither HEAD= nor T= is printed (not HEAD)" no_result

run push feat/x --dry-run
expect "--dry-run refuses a branch that is not HEAD too" rc_not 0
expect "... with the same refusal" has "gate-round: refusing to push feat/x (${X2_SHA:0:7})"
expect "... and does not say what it would push" hasnt "not pushed: dry run"

run push feat/none
expect "on another branch, a name with no local branch is refused" rc_not 0
expect "... by this script, before git is asked to push" has "gate-round: you are on feat/y, and there is no local branch feat/none"
expect "... and neither HEAD= nor T= is printed (no local branch)" no_result

# A name that other branches only start with is not a branch: for-each-ref
# answers refs/heads/feat with every branch under it.
run push feat
expect "on another branch, a name that other branches only start with is refused" rc_not 0
expect "... as a name with no local branch (the start of others)" has "gate-round: you are on feat/y, and there is no local branch feat to push"

git checkout -q feat/x
git checkout -q -b feat/same
git branch -q --unset-upstream feat/x
run push feat/x
expect "on another branch at the same commit, the push goes ahead" rc_is 0
expect "... the remote branch is HEAD" remote_is feat/x "$X2_SHA"
expect "... HEAD= is that commit" has_line "HEAD=${X2_SHA:0:7}"
expect "... the upstream is set on the branch that was named" upstream_is feat/x origin/feat/x
expect "... and not on the branch HEAD is on" not_upstream feat/same origin/feat/x

# A case variant is another branch to git and to the remote, even where the
# file system finds the loose ref of feat/x for Feat/X (macOS): it is the same
# commit as HEAD there, and a push that names Feat/X makes that branch. The
# remote of this scene is an empty one: origin is on the same file system, has
# feat/x, and turns Feat/X down for that, which a hosted remote does not.
git init -q --bare "$W/other.git"
git remote add other "$W/other.git"
run push Feat/X --remote other
expect "a case variant of a branch name is not that branch" rc_not 0
expect "... there is no local branch of that spelling" has "gate-round: you are on feat/same, and there is no local branch Feat/X"
expect "... and neither HEAD= nor T= is printed (case variant)" no_result
expect "... and the remote gets no branch of that spelling" remote_is Feat/X "" other

# The same with HEAD itself on the other spelling, which git allows where the
# file system ignores case and the ref is a loose file: a push with no name
# takes the name from HEAD.
if git checkout -q Feat/X 2>/dev/null && [ "$(git branch --show-current)" = "Feat/X" ]; then
	run push --remote other
	expect "HEAD on a case variant of a branch: the push is refused" rc_not 0
	expect "... because no local branch is spelled that way" has "gate-round: HEAD is on Feat/X, and no local branch is spelled that way"
	expect "... and neither HEAD= nor T= is printed (HEAD on a case variant)" no_result
	expect "... and the remote gets no branch of that spelling (HEAD on a case variant)" remote_is Feat/X "" other
	run push Feat/X --remote other --dry-run
	expect "... --dry-run refuses it too (HEAD on a case variant)" rc_not 0
	expect "... and does not say what it would push (HEAD on a case variant)" hasnt "not pushed: dry run"
else
	echo "  skip - HEAD on a case variant of a branch (git does not take Feat/X for feat/x here: the file system tells them apart, or the refs are not loose files)"
fi
git checkout -q -f feat/same
git remote remove other

# A name typed in decomposed form (pasted from a file name, say) is the branch
# git stores in composed form where core.precomposeunicode is set (macOS), and
# `git push` takes it. A comparison of the typed bytes with the ref refuses
# it. gh is asked about the name as git stores it.
NFC=$'feat/\xc3\xa9'
NFD=$'feat/e\xcc\x81'
# Whether git takes the one form for the other is asked of git, not read from
# the setting: `yes` sets it as well, and git on Linux does not use it.
git branch -q "$NFC"
PRECOMPOSED=0
[ -z "$(git for-each-ref "refs/heads/$NFD")" ] || PRECOMPOSED=1
if [ "$PRECOMPOSED" -eq 1 ]; then
	git checkout -q "$NFC"
	echo u > u.txt && git add u.txt && git commit -q -m "feat: u"
	U_SHA="$(git rev-parse HEAD)"
	run push "$NFD"
	expect "a name typed in decomposed form is the branch stored composed: the push goes ahead" rc_is 0
	expect "... to the branch as git stores it" remote_is "$NFC" "$U_SHA"
	expect "... with the upstream on that branch" upstream_is "$NFC" "origin/$NFC"
	expect "... gh is asked about the name as git stores it" asked_pr_for "$NFC"
	expect "... and not about the typed bytes" not_asked_pr_for "$NFD"
	git checkout -q -b feat/u2
	run push "$NFD"
	expect "... and from another branch at the same commit" rc_is 0
	# The check of the default branch reads the name as git stores it as well.
	git symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$NFC"
	run push "$NFD" --dry-run
	expect "a default branch typed in decomposed form is refused" rc_not 0
	expect "... as the default branch, under the name git stores" has "gate-round: refusing to push the default branch ($NFC)"
	git symbolic-ref -d refs/remotes/origin/HEAD
	git checkout -q -f feat/same
else
	git branch -q -D "$NFC"
	echo "  skip - a branch name typed in decomposed form (git does not take the one form for the other here: the two are two branches)"
fi

# An unborn branch has no commit: the old version pushed the named branch and
# printed an empty HEAD= with T=.
git checkout -q --orphan feat/unborn
run push feat/x
expect "on an unborn branch, the push is refused" rc_not 0
expect "... because HEAD has no commit" has "gate-round: HEAD has no commit to push"
expect "... and neither HEAD= nor T= is printed (unborn)" no_result
git checkout -q -f feat/same

# A detached worktree, as made for a PR branch that is checked out in another
# worktree. The local feat/x stays where the remote is, so the old version
# found "Everything up-to-date" and exited 0 with HEAD= and T= (case 1 of the
# issue).
git checkout -q feat/x
git worktree add -q --detach "$W/wt" feat/x
cd "$W/wt" || exit 1

run push feat/x
expect "detached at the branch's own commit: the push succeeds" rc_is 0
expect "... with T= (nothing new to send)" has '^T=20'
expect "... and no note about the local branch, which is the same commit" hasnt "stays at"

echo d > d.txt && git add d.txt && git commit -q -m "fix: d"
DET_SHA="$(git rev-parse HEAD)"

run push
expect "detached, without a branch name: refused" rc_not 0
expect "... and says to pass one" has "gate-round: detached HEAD: pass a branch name"
expect "... and neither HEAD= nor T= is printed (no name)" no_result

run push feat/x --dry-run
expect "detached --dry-run succeeds" rc_is 0
expect "... names HEAD as what goes out, without -u" has_line "+ git push origin HEAD:refs/heads/feat/x"
expect "... prints HEAD as not pushed" has_line "HEAD=${DET_SHA:0:7} (not pushed: dry run)"
expect "... and pushes nothing" remote_is feat/x "$X2_SHA"

run push feat/x
expect "detached: push <branch> succeeds" rc_is 0
expect "... the remote branch is now the detached HEAD" remote_is feat/x "$DET_SHA"
expect "... HEAD= is the commit that was pushed" has_line "HEAD=${DET_SHA:0:7}"
expect "... T= is printed" has '^T=20'
expect "... says that HEAD is what goes out" has "gate-round: detached HEAD: pushing HEAD ${DET_SHA:0:7} to feat/x on origin"
expect "... the local branch of that name is not moved" local_is feat/x "$X2_SHA"
expect "... and says where it stays" has "gate-round: note: the local branch feat/x stays at ${X2_SHA:0:7}"

run push feat/x
expect "detached: the same HEAD pushed again still succeeds" rc_is 0
expect "... with T=" has '^T=20'

git checkout -q --detach "$X2_SHA"
run push feat/x
expect "detached at a commit the remote is ahead of: the push fails (no force)" rc_not 0
expect "... the remote keeps its commit" remote_is feat/x "$DET_SHA"
expect "... and neither HEAD= nor T= is printed (not a fast-forward)" no_result
git checkout -q --detach "$DET_SHA"

# The remote has the branch and there is no local one (case 3 of the issue,
# for a worktree made from origin/<branch> alone).
git push -q origin "$DET_SHA:refs/heads/feat/remote-only" 2>/dev/null
expect "fixture: the remote has a branch with no local one" remote_is feat/remote-only "$DET_SHA"
echo e > e.txt && git add e.txt && git commit -q -m "fix: e"
E_SHA="$(git rev-parse HEAD)"
run push feat/remote-only
expect "detached, no local branch of that name: HEAD goes to the remote branch" rc_is 0
expect "... the remote branch is HEAD (no local branch)" remote_is feat/remote-only "$E_SHA"
expect "... HEAD= is that commit (no local branch)" has_line "HEAD=${E_SHA:0:7}"
expect "... no local branch is made" no_local feat/remote-only
expect "... and there is no note about one" hasnt "stays at"

# A name the remote does not have: a typo must not create a branch. The
# remote does have a ref that ends in that name, which ls-remote answers with.
git push -q origin "$DET_SHA:refs/heads/zz/refs/heads/feat/typo" 2>/dev/null
expect "fixture: the remote has a ref that ends in the mistyped name" remote_is zz/refs/heads/feat/typo "$DET_SHA"
run push feat/typo
expect "detached, a name the remote does not have: refused" rc_not 0
expect "... and says the remote has no such branch" has "gate-round: refusing to push a detached HEAD to feat/typo: origin has no branch of that name"
expect "... the branch is not created" remote_is feat/typo ""
expect "... and neither HEAD= nor T= is printed (not on the remote)" no_result

run push feat/typo --dry-run
expect "... --dry-run refuses it too" rc_not 0
expect "... and does not say what it would push (not on the remote)" hasnt "not pushed: dry run"

FAKE_PR_LIST="5 MERGED" run push feat/typo --allow-closed-pr
expect "detached, --allow-closed-pr does not let a name the remote lacks through" rc_not 0
expect "... with the same refusal (--allow-closed-pr)" has "gate-round: refusing to push a detached HEAD to feat/typo: origin has no branch of that name"
expect "... and the branch is still not created" remote_is feat/typo ""

# The name typed in decomposed form again (not counted as a skip a second time).
# The line read is the one this script writes as it is: under the C locale the
# `+ git push` line of a dry run quotes the name ($'...').
if [ "$PRECOMPOSED" -eq 1 ]; then
	run push "$NFD" --dry-run
	expect "detached: a name typed in decomposed form is looked for on the remote as git stores it" rc_is 0
	expect "... and HEAD would go to that branch" has "gate-round: detached HEAD: pushing HEAD [0-9a-f]* to $NFC on origin"
fi

run push feat/x --remote nosuch
expect "detached, a remote that cannot be asked: refused" rc_not 0
expect "... and says which remote" has "gate-round: could not ask nosuch whether it has the branch feat/x"

# The refusals by name hold for a detached HEAD as well.
MAIN_SHA="$(remote_sha main)"
run push main
expect "detached: the default branch is still refused" rc_not 0
expect "... as the default branch" has "gate-round: refusing to push the default branch (main)"
expect "... and main is not pushed" remote_is main "$MAIN_SHA"

FAKE_PR_LIST="5 MERGED" run push feat/x
expect "detached: a merged PR still refuses the push" rc_not 0
expect "... and names the PR" has "none of its PRs is open (#5 MERGED)"
expect "... nothing is pushed for the merged PR" remote_is feat/x "$DET_SHA"

FAKE_PR_LIST="5 MERGED" run push feat/x --allow-closed-pr
expect "detached: --allow-closed-pr pushes HEAD anyway" rc_is 0
expect "... to the remote branch" remote_is feat/x "$E_SHA"

cd "$W/repo" || exit 1
git worktree remove --force "$W/wt"
git fetch -q origin
git merge -q --ff-only origin/feat/x
HEAD_SHA="$(git rev-parse HEAD)"
expect "fixture: feat/x is the remote's commit again" remote_is feat/x "$HEAD_SHA"

echo "== push: the branch is a name, never a refspec"
# feat/f is pushed and then rewritten, so a force push would show.
git checkout -q -b feat/f
echo g > g.txt && git add g.txt && git commit -q -m "feat: g"
git push -q origin feat/f 2>/dev/null
F_REMOTE="$(remote_sha feat/f)"
git commit -q --amend -m "feat: g, rewritten"

run push +feat/f
expect "a leading + (a force push) is refused" rc_not 0
expect "... as not a branch name (+)" has "gate-round: not a branch name: +feat/f (push takes the name of a branch"
expect "... and the remote keeps its commit (+)" remote_is feat/f "$F_REMOTE"

run push +feat/f --dry-run
expect "--dry-run refuses a leading + too" rc_not 0
expect "... and does not say what it would push (+)" hasnt "not pushed: dry run"

run push
expect "the rewritten branch itself is not forced either" rc_not 0
expect "... the remote keeps its commit (not forced)" remote_is feat/f "$F_REMOTE"

# HEAD is ahead of main, so `git push -u origin HEAD:main` had something to send.
run push HEAD:main
expect "a refspec that ends in main is refused" rc_not 0
expect "... as not a branch name (refspec)" has "gate-round: not a branch name: HEAD:main (push takes the name of a branch"
expect "... and main is not pushed (refspec)" remote_is main "$MAIN_SHA"

# The local main is moved ahead of the remote's for the same reason.
git branch -q -f main HEAD
run push refs/heads/main
expect "a full ref that names main is refused" rc_not 0
expect "... as not a branch name (full ref)" has "gate-round: not a branch name: refs/heads/main (push takes the name of a branch"
expect "... and main is not pushed (full ref)" remote_is main "$MAIN_SHA"
git branch -q -f main "$MAIN_SHA"

run push "feat f"
expect "a name git would not take for a branch is refused" rc_not 0
expect "... as not a branch name (space)" has_line "gate-round: not a branch name: feat f"

# With push.default=upstream, git sent `git push -u origin feat/t` to the
# upstream of feat/t. A branch made from origin/main without --no-track has
# main for that, and the check of the default branch read only the name.
git checkout -q -b feat/t --track origin/main
git config push.default upstream
echo t > t.txt && git add t.txt && git commit -q -m "feat: t"
T_SHA="$(git rev-parse HEAD)"
expect "fixture: feat/t tracks origin/main" upstream_is feat/t origin/main
run push
expect "with push.default=upstream, a branch that tracks origin/main is pushed" rc_is 0
expect "... to the branch of its own name" remote_is feat/t "$T_SHA"
expect "... and not to main" remote_is main "$MAIN_SHA"
git config --unset push.default
git push -q -f origin "$MAIN_SHA:refs/heads/main" 2>/dev/null

git checkout -q feat/x

run push --bogus
[ "$RC" -ne 0 ] && grep -q "unknown option for push" <<<"$OUT"; check "unknown push option rejected" $?

run help
grep -q -- '--allow-closed-pr' <<<"$OUT" && grep -q 'gate-round.sh publish' <<<"$OUT"; check "help prints the whole header" $?
grep -q 'set -euo pipefail' <<<"$OUT" && bad "help must stop at the end of the header" || ok "help stops at the end of the header"

echo "== publish: validation (nothing may be posted)"
export FAKE_PR_HEAD="$HEAD_SHA"
run publish abc --summary "$W/sum.md"
[ "$RC" -ne 0 ] && [ -z "$(calls)" ]; check "non-numeric PR rejected" $?

run publish 3
[ "$RC" -ne 0 ] && grep -q "summary is required" <<<"$OUT"; check "missing --summary rejected" $?

run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/nope.md"
[ "$RC" -ne 0 ] && [ -z "$(calls)" ]; check "missing reply file rejected before any post" $?

run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --hold "PRRT_b=$W/empty.md"
[ "$RC" -ne 0 ] && [ -z "$(calls)" ]; check "empty reply file rejected before any post (even for the 2nd entry)" $?

run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --hold "PRRT_a=$W/r2.md"
[ "$RC" -ne 0 ] && [ -z "$(calls)" ]; check "duplicate thread id rejected" $?

run publish 3 --summary "$W/sum.md" --done "no-equals-sign"
[ "$RC" -ne 0 ] && [ -z "$(calls)" ]; check "malformed --done rejected" $?

run publish 3 --summary "$W/sum.md" --done "PRRT_a;rm -rf=$W/r1.md"
[ "$RC" -ne 0 ] && [ -z "$(calls)" ]; check "thread id with shell metacharacters rejected" $?

run publish 3 --summary "$W/sum.md" --bogus
[ "$RC" -ne 0 ]; check "unknown option rejected" $?

FAKE_PR_HEAD="0000000000000000000000000000000000000000" run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md"
[ "$RC" -ne 0 ] && [ -z "$(calls)" ] && grep -q "push first" <<<"$OUT"; check "unpushed HEAD rejected (nothing posted)" $?
[ "$(sleeps | grep -c '^sleep 5')" -eq 12 ]; check "gave up after the 60s head budget (12 x 5s)" $?

FAKE_PR_HEAD="0000000000000000000000000000000000000000" run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --allow-unpushed
[ "$RC" -eq 0 ]; check "--allow-unpushed overrides the pushed-HEAD check" $?

echo "== publish: the PR head lags the push for a few seconds"
FAKE_PR_HEAD_LAG=2 run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md"
[ "$RC" -eq 0 ]; check "publish waits for the PR head to catch up instead of refusing" $?
[ "$(sleeps | grep -c '^sleep 5')" -eq 2 ]; check "waited 5s twice (one per stale answer)" $?
grep -q "gate-threads done 3 PRRT_a" <<<"$(calls)"; check "then posts as usual" $?
grep -q "waiting for GitHub to catch up" <<<"$OUT"; check "says what it is waiting for" $?

run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md"
[ -z "$(sleeps)" ]; check "no wait when the PR head already matches" $?

echo "== publish: order and content"
run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --hold "PRRT_b=$W/r2.md" --since 2026-09-20T00:00:00Z
[ "$RC" -eq 0 ]; check "publish succeeds" $?
EXPECT="gate-threads done 3 PRRT_a $W/r1.md
gate-threads reply 3 PRRT_b $W/r2.md
gh pr comment 3 --body-file $W/sum.md
gate-threads status 3 2026-09-20T00:00:00Z"
[ "$(calls)" = "$EXPECT" ]; check "order: done -> reply(hold) -> summary comment -> status" $?
[ "$(calls)" = "$EXPECT" ] || { echo "--- got:"; calls; echo "--- expected:"; echo "$EXPECT"; }

run publish 3 --summary "$W/sum.md"
[ "$RC" -eq 0 ] && [ "$(calls)" = "gh pr comment 3 --body-file $W/sum.md" ]; check "summary-only round posts just the comment (no gate-threads call)" $?

echo "== publish: failure midway"
FAKE_FAIL_ID=PRRT_b run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --done "PRRT_b=$W/r2.md"
[ "$RC" -ne 0 ]; check "failure at the 2nd thread exits non-zero" $?
grep -q "stopped at done PRRT_b" <<<"$OUT" ; check "names the entry it stopped at" $?
grep -q "already posted: done:PRRT_a" <<<"$OUT"; check "names what was already posted" $?
grep -q "gh pr comment" <<<"$(calls)" && bad "summary must not be posted after a failure" || ok "summary not posted after a failure"

FAKE_FAIL_COMMENT=1 run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md"
expect "summary comment failure exits non-zero" rc_not 0
grep -q "post the summary by hand" <<<"$OUT"; check "tells how to post the summary by hand" $?

echo "== dry-run"
run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --since 2026-09-20T00:00:00Z --dry-run
if rc_is 0 && no_posts; then ok "dry-run posts nothing"; else bad "dry-run posts nothing"; fi
grep -q "^+ .*done 3 PRRT_a" <<<"$OUT" && grep -q "^+ gh pr comment 3" <<<"$OUT"; check "dry-run prints the planned commands" $?

SCRIPT_ABS="$(cd "$(dirname "$SCRIPT")" && pwd)/$(basename "$SCRIPT")"
B="$W/body.md"
printf 'line one\nline two\nline three\n' > "$B"
Q="$W/it's a body.md"
cp "$B" "$Q"
printf 'line one\nline two' > "$W/body-no-eol.md"
printf 'line one\nline two\n\n\n' > "$W/body-eols.md"
printf '\n  \n\t\n' > "$W/body-blank.md"
printf 'line one\n\nline two\n' > "$W/body-gap.md"
printf '\nline one\nline two\n' > "$W/body-lead.md"
printf 'line one\r\nline two\r\n' > "$W/body-crlf.md"
printf '\377\376\n' > "$W/body-bytes.md"
CR="$(printf '\r')"

echo "== body: replace the PR body and read it back"
run body 3 "$B"
expect "body succeeds" rc_is 0
expect "body sends the file as it is" sent_as "$B"
expect "body sends with gh pr edit --body-file" calls_are "gh pr edit 3 --body-file $B"
expect "body reads the body back once" views_are "gh pr view 3 --json body --jq .body"
expect "body says it read back the same" has "read back, it is the same"

run body 3 "$Q"
expect "a path with a quote and a space is sent as it is" sent_as "$Q"
expect "... and reads back the same" rc_is 0

FAKE_BODY_STRIP=1 run body 3 "$B"
expect "GitHub dropping the trailing newline still matches" rc_is 0

run body 3 "$W/body-no-eol.md"
expect "a file without a final newline matches (--jq adds one)" rc_is 0

run body 3 "$W/body-eols.md"
expect "a file with several trailing newlines matches" rc_is 0

echo "== body: a body that reads back different"
FAKE_BODY_SED='s/^line two$/line 2/' run body 3 "$B"
expect "a changed line fails" rc_is 1
expect "says the body reads back different" has "reads back different from $B"
expect "shows the line as in the file" has_line "-line two"
expect "shows the line as on GitHub" has_line "+line 2"
expect "does not claim it is the same" hasnt "it is the same"

FAKE_BODY_SED='s/^line three$/line three /' run body 3 "$B"
expect "only newlines are ignored: a trailing space fails" rc_is 1

FAKE_BODY_SED='1d' run body 3 "$B"
expect "a missing first line fails" rc_is 1

# Only trailing newlines are ignored: blank lines elsewhere and CRs count.
run body 3 "$W/body-gap.md"
expect "a blank line in the middle reads back the same" rc_is 0
FAKE_BODY_SED='/^$/d' run body 3 "$W/body-gap.md"
expect "a blank line lost in the middle fails" rc_is 1
FAKE_BODY_SED='1d' run body 3 "$W/body-lead.md"
expect "a leading blank line lost fails" rc_is 1
run body 3 "$W/body-crlf.md"
expect "a CRLF body read back as sent matches" rc_is 0
FAKE_BODY_SED="s/$CR\$//" run body 3 "$W/body-crlf.md"
expect "a CRLF body whose CRs are lost fails" rc_is 1

# The blank-line check reads the user's file: in a UTF-8 locale, grep finds no
# text in bytes that are not UTF-8 (CLAUDE.md: LC_ALL=C on each grep).
LC_ALL=en_US.UTF-8 run body 3 "$W/body-bytes.md"
expect "a body of non-UTF-8 bytes is sent in a UTF-8 locale" rc_is 0
expect "... as it is" sent_as "$W/body-bytes.md"

echo "== body: gh fails"
FAKE_FAIL_EDIT=1 run body 3 "$B"
expect "a failed send exits 1" rc_is 1
expect "says it could not replace the body" has "could not replace the body of PR #3"
expect "does not read back after a failed send" no_views

FAKE_FAIL_VIEW_BODY=1 run body 3 "$B"
expect "a failed read-back exits 1" rc_is 1
expect "says it was sent but not read back" has "sent the body of PR #3, but could not read it back"

echo "== body: dry-run and validation (nothing may be sent)"
run body 3 "$B" --dry-run
expect "body --dry-run succeeds" rc_is 0
expect "body --dry-run sends nothing" no_posts
expect "body --dry-run reads nothing back" no_views
expect "body --dry-run prints the planned command" has "^+ gh pr edit 3 --body-file"

run body 3 "$W/nope.md"
expect "a missing body file is rejected" rc_not 0
expect "... before anything is sent" no_posts
expect "... and names the file" has "body file not found: $W/nope.md"

run body 3 "$W/empty.md"
expect "an empty body file is rejected" rc_not 0
expect "... before anything is sent (empty)" no_posts
expect "... and says it is empty" has "body file is empty: $W/empty.md"

run body 3 "$W/body-blank.md"
expect "a body file of blank lines is rejected" rc_not 0
expect "... before anything is sent (blank)" no_posts
expect "... and says why" has "only blank lines"

run body abc "$B"
expect "body: a non-numeric PR is rejected" rc_not 0
expect "... before anything is sent (PR)" no_posts
expect "... and says the PR must be a number" has "PR must be a number, got: abc"

run body 3
expect "body without a file is rejected" rc_not 0
expect "... and says a file is needed" has "body needs a file"

run body 3 "$B" "$B"
expect "body with two files is rejected" rc_not 0
expect "... before anything is sent (two files)" no_posts
expect "... and says it takes one file" has "body takes one file"

FAKE_PR_HEAD="0000000000000000000000000000000000000000" run body 3 "$B"
expect "body does not need the local HEAD to be the PR head" rc_is 0
expect "... and does not look the PR head up" no_head_lookup

echo "== publish --body"
run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --hold "PRRT_b=$W/r2.md" --body "$B" --since 2026-09-20T00:00:00Z
expect "publish --body succeeds" rc_is 0
EXPECT="gate-threads done 3 PRRT_a $W/r1.md
gate-threads reply 3 PRRT_b $W/r2.md
gh pr comment 3 --body-file $W/sum.md
gh pr edit 3 --body-file $B
gate-threads status 3 2026-09-20T00:00:00Z"
expect "order: done -> reply(hold) -> summary -> body -> status" calls_are "$EXPECT"
calls_are "$EXPECT" || { echo "--- got:"; calls; echo "--- expected:"; echo "$EXPECT"; }
expect "publish --body sends the file as it is" sent_as "$B"
expect "publish --body reads the body back" views_are "gh pr view 3 --json body --jq .body"

run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --body "$W/nope.md"
expect "publish: a missing body file is rejected" rc_not 0
expect "... before any reply or comment" no_posts
expect "... and names the body file" has "body file not found: $W/nope.md"

run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --body "$W/body-blank.md"
expect "publish: a body file of blank lines is rejected" rc_not 0
expect "... before any reply or comment (blank)" no_posts
expect "... and says why (publish)" has "only blank lines"

run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --body ""
expect "publish: an empty --body is rejected, not taken for no --body" rc_not 0
expect "... before any reply or comment (empty --body)" no_posts
expect "... and says the path is empty" has "got an empty path"

run publish 3 --summary "$W/sum.md" --body
expect "publish: --body without a file is rejected" rc_not 0
expect "... before any comment (no file)" no_posts
expect "... and says --body needs a file" has "\-\-body needs a file"

run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --body "$B" --dry-run
expect "publish --body --dry-run sends nothing" no_posts
expect "publish --body --dry-run prints the body command" has "^+ gh pr edit 3 --body-file"

echo "== publish --body: the body fails after the round is posted"
# gh finds the PR's repository from the directory it runs in, so the line
# goes to the top of the work tree first.
TOP="$(git rev-parse --show-toplevel)"
LINE="$(printf '  cd %q && %q body %q %q' "$TOP" "$SCRIPT_ABS" 3 "$Q")"
FAKE_FAIL_EDIT=1 run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --body "$Q"
expect "a failed body exits 1" rc_is 1
expect "names what was already posted" has "already posted: done:PRRT_a summary"
expect "says not to rerun publish" has "do not rerun publish"
expect "prints the line that replaces the body alone (cd to the work tree first)" has_line "$LINE"
rm -f "$LOG.body" "$LOG.pwd"
: > "$LOG"
cd "$W" || exit 1
bash -c "$LINE" > /dev/null 2>&1
LRC=$?
cd "$W/repo" || exit 1
expect "that line, pasted in another directory, succeeds" [ "$LRC" -eq 0 ]
expect "... replaces the body" sent_as "$Q"
expect "... runs gh in the work tree of the PR" [ "$(cat "$LOG.pwd" 2>/dev/null)" = "$TOP" ]
expect "... and replies to no thread" calls_are "gh pr edit 3 --body-file $Q"

# Inside .git there is no work tree to go to, but gh still finds the
# repository there: the line goes back to that directory.
LINE_GIT="$(printf '  cd %q && %q body %q %q' "$W/repo/.git" "$SCRIPT_ABS" 3 "$Q")"
cd "$W/repo/.git" || exit 1
FAKE_FAIL_EDIT=1 run publish 3 --summary "$W/sum.md" --body "$Q"
cd "$W/repo" || exit 1
expect "run inside .git, the line goes back to that directory" has_line "$LINE_GIT"

# Outside any repository gh needs GH_REPO: the line keeps it, goes back to
# where publish ran, and names a relative body file by its absolute path.
LINE_GR="$(printf '  cd %q && GH_REPO=%q %q body %q %q' "$W" "o/r" "$SCRIPT_ABS" 3 "$Q")"
cd "$W" || exit 1
GH_REPO=o/r FAKE_FAIL_EDIT=1 run publish 3 --summary sum.md --body "it's a body.md" --allow-unpushed
cd "$W/repo" || exit 1
expect "outside a work tree the line keeps GH_REPO and an absolute path" has_line "$LINE_GR"
rm -f "$LOG.body" "$LOG.ghrepo"
bash -c "$LINE_GR" > /dev/null 2>&1
LRC=$?
expect "... and pasted without GH_REPO set, succeeds" [ "$LRC" -eq 0 ]
expect "... replaces the body" sent_as "$Q"
expect "... with GH_REPO passed to gh" [ "$(cat "$LOG.ghrepo" 2>/dev/null)" = "o/r" ]

FAKE_BODY_SED='s/^line two$/line 2/' run publish 3 --summary "$W/sum.md" --body "$B"
expect "a body that reads back different fails publish" rc_is 1
expect "... names the summary as already posted" has "already posted: summary"
expect "... and shows the line that differs" has_line "+line 2"

FAKE_FAIL_ID=PRRT_b run publish 3 --summary "$W/sum.md" --done "PRRT_a=$W/r1.md" --done "PRRT_b=$W/r2.md" --body "$B"
expect "a failed reply exits 1 (with --body)" rc_is 1
expect "... and the body is not sent" no_edit
expect "... says the body is not replaced yet and to keep --body" has "the PR body is not replaced yet; keep --body $B in that rerun"

FAKE_FAIL_COMMENT=1 run publish 3 --summary "$W/sum.md" --body "$Q"
expect "a failed summary exits 1 (with --body)" rc_is 1
expect "... and nothing is read back" no_views
expect "... nor is the edit tried" calls_are "gh pr comment 3 --body-file $W/sum.md"
expect "... says the body is not replaced yet" has "the PR body is not replaced yet"
expect "... and prints the line that replaces it" has_line "$LINE"

echo "== log: one row at the end of the log table (issue #75)"
ST="$W/state/dev-cycle.md"
mkdir -p "$W/state" "$W/fakes"
# A fake `date` for a fixed moment, 2025-12-12 15:30 UTC (already the 13th in
# JST). It leaves TZ to the real one: GNU date takes -d @N, BSD date -r N.
REAL_DATE="$(command -v date)"
cat > "$W/fakes/date" <<FAKE
#!/usr/bin/env bash
at="\$(cat "$W/epoch")"
"$REAL_DATE" -d "@\$at" "\$@" 2>/dev/null || "$REAL_DATE" -r "\$at" "\$@"
FAKE
chmod +x "$W/fakes/date"
echo 1765553400 > "$W/epoch"
AT="2025-12-13 00:30"
logrun() { PATH="$W/fakes:$PATH" run log "$@"; }

state() { # the usual state file; what follows the table comes from stdin
	{
		printf '%s\n' '# dev-cycle 状態: feat/x' '- PR: 未作成' '' '## ログ' \
			'| 日時(JST) | ステップ | 内容 |' '|---|---|---|' \
			'| 2025-12-12 10:05 | 1 | 計画承認 |' '| 2025-12-12 | 2 | 実装 |'
		cat
	} > "$ST"
}
# The file is what it was, plus $2 as line $1 (line for line, and in bytes).
row_added() {
	local want="$W/want.md"
	{ head -n "$(($1 - 1))" "$W/before.md"; printf '%s\n' "$2"; tail -n "+$1" "$W/before.md"; } > "$want"
	cmp -s "$want" "$ST"
}
keep()       { cp "$ST" "$W/before.md"; }
untouched()  { cmp -s "$W/before.md" "$ST"; }
no_lock()    { [ -f "$ST" ] && [ ! -e "$ST.lock" ]; }
no_row()     { hasnt '^| '; }
# refused NAME MESSAGE ARG...: exit 1 with that message, no row, the file as it was.
refused() {
	local name="$1" msg="$2"
	shift 2
	keep
	logrun "$@"
	expect "$name: exit 1" rc_is 1
	expect "... says why ($name)" has "^gate-round: .*$msg"
	expect "... prints no row ($name)" no_row
	expect "... leaves the file as it was ($name)" untouched
	expect "... and no lock behind ($name)" no_lock
}

state </dev/null
keep
logrun "$ST" 2 'green'
expect "log exits 0" rc_is 0
expect "log prints the row it wrote, with the time in JST, and nothing else" [ "$OUT" = "| $AT | 2 | green |" ]
expect "... and adds exactly that line after the last row" row_added 9 "| $AT | 2 | green |"
expect "... and leaves no lock behind" no_lock
expect "... and calls neither gh nor gate-threads.sh" no_posts
keep
logrun "$ST" 3 'R1'
expect "the next row goes after the one before it" row_added 10 "| $AT | 3 | R1 |"

state </dev/null
keep
TZ=America/New_York logrun "$ST" 2 'tz'
expect "the TZ of the caller does not move the time" row_added 9 "| $AT | 2 | tz |"
B4="$(TZ=JST-9 "$REAL_DATE" '+%Y-%m-%d %H:%M')"
run log "$ST" 2 'now'
A4="$(TZ=JST-9 "$REAL_DATE" '+%Y-%m-%d %H:%M')"
now_row() { has_line "| $B4 | 2 | now |" || has_line "| $A4 | 2 | now |"; }
expect "with the real clock, the time is now" now_row

# The text goes in as given, apart from the |.
state </dev/null
keep
# shellcheck disable=SC2016,SC1003
logrun "$ST" '7|8' 'a|b `x|y` \| $HOME \n \t & "q" %s it'\''s \'
# shellcheck disable=SC2016
expect "every | becomes \\|, and nothing else changes" row_added 9 "| $AT | 7\\|8 | "'a\|b `x\|y` \\| $HOME \n \t & "q" %s it'\''s \ |'
state </dev/null
keep
logrun "$ST" 2 '-n'
expect "a text that looks like an option is a text" row_added 9 "| $AT | 2 | -n |"

echo "== log: where the row goes"
printf '\n## 保留\n| ID | 理由 |\n|---|---|\n| G1-1 | Low |\n' | state
keep
logrun "$ST" 7 'G1'
expect "a section after the table, with a table of its own, stays below the row" row_added 9 "| $AT | 7 | G1 |"
printf '## 次\ntext\n' | state
keep
logrun "$ST" 7 'G1'
expect "a heading right under the table ends it" row_added 9 "| $AT | 7 | G1 |"
printf '##\ntext\n' | state
keep
logrun "$ST" 7 'G1'
expect "so does a heading with no text" row_added 9 "| $AT | 7 | G1 |"
state </dev/null
LC_ALL=C sed 's/^\(## .*\)$/\1 	/' "$ST" > "$W/trail.md"
cp "$W/trail.md" "$ST"
keep
logrun "$ST" 7 'G1'
expect "a log heading with spaces after it is found" row_added 9 "| $AT | 7 | G1 |"
printf ' | 2025-12-12 | 3 | a |\n   | 2025-12-12 | 3 | b |\n' | state
keep
logrun "$ST" 7 'G1'
expect "rows indented by up to three spaces are rows" row_added 11 "| $AT | 7 | G1 |"
printf '\n### 表\n| a |\n|---|\n| b |\n' | state
keep
logrun "$ST" 7 'G1'
expect "so does a deeper heading" row_added 9 "| $AT | 7 | G1 |"
printf '\nnote\n\n## 次' | state
keep
logrun "$ST" 7 'G1'
expect "a last line without a newline, below the table, stays without one" row_added 9 "| $AT | 7 | G1 |"

printf '# t\n\n## ログ\n\n| 日時（JST） | ステップ | 内容 |\n| --- | :---: | ---: |\n' > "$ST"
keep
logrun "$ST" 1 'first'
expect "a table with no row yet, spaced and aligned, takes the first one" row_added 7 "| $AT | 1 | first |"

state </dev/null
printf '%s' "$(cat "$ST")" > "$W/nonl.md"
cp "$W/nonl.md" "$ST"
logrun "$ST" 2 'nl'
{ cat "$W/nonl.md"; printf '\n| %s | 2 | nl |\n' "$AT"; } > "$W/want.md"
expect "a last row without a newline gets one, and the row its own line" cmp -s "$W/want.md" "$ST"

printf '\n## 次\n' | state
LC_ALL=C awk '{ printf "%s\r\n", $0 }' "$ST" > "$W/crlf.md"
cp "$W/crlf.md" "$ST"
keep
logrun "$ST" 2 'crlf'
expect "a CRLF file gets a CRLF row" row_added 9 "| $AT | 2 | crlf |"$'\r'
expect "... and the row is printed without the CR" [ "$OUT" = "| $AT | 2 | crlf |" ]

# Bytes that are not UTF-8, under a locale where that stops sed (on macOS).
BADLOC=""
while read -r loc; do
	if [ "$(printf 'a\377b\n' | LC_ALL="$loc" sed 's/a.*b/X/' 2>/dev/null)" != "X" ]; then BADLOC="$loc"; break; fi
done <<<"$(locale -a 2>/dev/null | LC_ALL=C grep -i 'utf-*8')"
if [ -n "$BADLOC" ]; then
	printf '\n## \377 |\n' | state
	printf '| 2025-12-12 | 2 | \377 |\n' > "$W/badrow"
	{ head -n 8 "$ST"; cat "$W/badrow"; tail -n +9 "$ST"; } > "$W/bad.md"
	cp "$W/bad.md" "$ST"
	keep
	LC_ALL="$BADLOC" logrun "$ST" 2 'bytes'
	expect "bytes that are not UTF-8 do not stop it" row_added 10 "| $AT | 2 | bytes |"
else
	echo "  skip - no UTF-8 locale here in which a byte that is not UTF-8 stops sed"
fi

state </dev/null
# 664: a mode that a new file does not get under the usual umask.
chmod 664 "$ST"
UMASK="$(umask)"
umask 022
logrun "$ST" 2 'mode'
umask "$UMASK"
expect "the mode of the file is kept" [ -n "$(find "$ST" -perm 664)" ]
chmod 644 "$ST"

mkdir -p "$W/state/it's a=b"
state </dev/null
cp "$ST" "$W/state/it's a=b/-s.md"
cd "$W/state/it's a=b" || exit 1
keep
logrun "-s.md" 2 'path'
cp ./-s.md "$ST"
cd "$W/repo" || exit 1
expect "a relative path with a quote, a space, a = and a leading - works" row_added 9 "| $AT | 2 | path |"

echo "== log: --dry-run"
state </dev/null
keep
logrun "$ST" 2 'dry|run' --dry-run
expect "log --dry-run exits 0" rc_is 0
expect "... prints the row" has_line "| $AT | 2 | dry\\|run |"
expect "... says after which line it would go" has "dry run: nothing was written (the row would go after line 8 of "
expect "... and writes nothing" untouched
printf '# t\n\n## ログ\n\ntext\n' > "$ST"
refused "log --dry-run without a table" 'no table under' "$ST" 2 x --dry-run

echo "== log: refusals write nothing"
state </dev/null
refused "an empty text" 'the text is empty' "$ST" 2 ''
refused "a blank text" 'the text is empty' "$ST" 2 $' \t '
refused "an empty step" 'the step is empty' "$ST" '' x
refused "a text of two lines" 'the text must be one line' "$ST" 2 $'a\nb'
refused "a text with a final newline" 'the text must be one line' "$ST" 2 $'a\n'
refused "a text with a CR" 'the text must be one line' "$ST" 2 $'a\rb'
refused "a step of two lines" 'the step must be one line' "$ST" $'2\n3' x
refused "a missing text" 'log takes a state file, a step and a text .*got 2 arguments' "$ST" 2
refused "a text that was not quoted" 'got 4 arguments' "$ST" 2 a b
refused "a missing file" 'state file not found' "$W/state/none.md" 2 x
expect "... which is not made" [ ! -e "$W/state/none.md" ]
refused "a directory" 'state file not found' "$W/state" 2 x
ln -s "$ST" "$W/state/link.md"
refused "a symbolic link" 'the state file is a symbolic link' "$W/state/link.md" 2 x
expect "... which stays a link" [ -L "$W/state/link.md" ]
rm -f "$W/state/link.md"

printf '# t\n\n| 日時(JST) | ステップ | 内容 |\n|---|---|---|\n' > "$ST"
# shellcheck disable=SC2016
refused "no log heading" 'no `## ログ` heading' "$ST" 2 x
printf '# t\n\n## ログ\n\n## 次\n| 日時(JST) | ステップ | 内容 |\n|---|---|---|\n' > "$ST"
# shellcheck disable=SC2016
refused "no table under the log heading (one in the next section)" 'no table under `## ログ`' "$ST" 2 x
printf '\n## ログ\n| 日時(JST) | ステップ | 内容 |\n|---|---|---|\n' | state
# shellcheck disable=SC2016
refused "two log headings" 'a second `## ログ` in line 10 (the first is in line 4)' "$ST" 2 x
printf '\n| 2025-12-12 | 3 | R1 |\n' | state
refused "a table cut in two by a blank line" 'goes on after a blank line, in line 10 ' "$ST" 2 x
printf 'note\n' | state
refused "text right under the table" 'text right under the last row of the table, in line 9 ' "$ST" 2 x
printf '    | x | y | z |\n' | state
refused "a row indented by four spaces, right under the table" 'text right under the last row of the table, in line 9 ' "$ST" 2 x
printf '#123 is open\n' | state
refused "a line that starts with # but is no heading" 'text right under the last row of the table, in line 9 ' "$ST" 2 x
for h in '日時(UTC)' '日時'; do
	printf '## ログ\n| %s | ステップ | 内容 |\n|---|---|---|\n' "$h" > "$ST"
	refused "a time column headed $h" 'the first column in line 2 is not headed 日時(JST)' "$ST" 2 x
done
printf '## ログ\n| 日時(JST) | 内容 |\n|---|---|\n' > "$ST"
refused "a table of two columns" 'the table in line 2 does not have the three columns' "$ST" 2 x
printf '## ログ\n| 日時(JST) | ステップ | 内容 | 担当 |\n|---|---|---|---|\n' > "$ST"
refused "a table of four columns" 'the table in line 2 does not have the three columns' "$ST" 2 x
printf '## ログ\n| 日時(JST) | ステップ | 内容 ||\n|---|---|---|---|\n' > "$ST"
refused "a table with a fourth column that has no name" 'the table in line 2 does not have the three columns' "$ST" 2 x
printf '## ログ\n| 日時(JST) | ステップ | 内容 | 担当\n|---|---|---|\n' > "$ST"
refused "a table whose header does not end in |" 'the table in line 2 does not have the three columns' "$ST" 2 x
printf '## ログ\n| 日時(JST) | ステップ | 内容 |\n|---|---|---|---|\n' > "$ST"
refused "a |---| line of four columns" 'line 3 is not the |---|---|---| line' "$ST" 2 x
printf '## ログ\n| 日時(JST) | ステップ | 内容 |\n| 2025-12-12 | 1 | a |\n' > "$ST"
refused "a header without its |---| line" 'line 3 is not the |---|---|---| line' "$ST" 2 x

if [ "$(id -u)" -ne 0 ]; then
	state </dev/null
	chmod 444 "$ST"
	refused "a read-only file" 'the state file is not writable' "$ST" 2 x
	chmod 644 "$ST"
	chmod 555 "$W/state"
	refused "a read-only directory" 'could not take the lock .*nothing was written' "$ST" 2 x
	expect "... without waiting for it" [ -z "$(sleeps)" ]
	chmod 755 "$W/state"
else
	echo "  skip - running as root, for whom nothing is read-only"
fi

echo "== log: a tool that fails"
# A tool can fail with no output, after half of its output or after all of it,
# or exit 0 with half of it or none. Whichever it is, the file must stay as it was.
mkdir -p "$W/broken"
# shellcheck disable=SC2016
broken() { # TOOL MODE
	local real
	real="$(command -v "$1")"
	rm -f "$W/broken"/*
	{
		echo '#!/usr/bin/env bash'
		case "$2" in
			fail) echo 'exit 1' ;;
			half) printf 'out="$(%q "$@")"; printf "%%s" "${out:0:$((${#out} / 2))}"; exit 1\n' "$real" ;;
			cut) printf 'out="$(%q "$@")"; printf "%%s" "${out:0:$((${#out} / 2))}"\n' "$real" ;;
			late) printf '%q "$@"; exit 1\n' "$real" ;;
			silent) echo 'exit 0' ;;
		esac
	} > "$W/broken/$1"
	chmod +x "$W/broken/$1"
}
printf '\n## 次\ntext\n' | state
keep
for tool in awk date head tail cat wc sed; do
	for mode in fail half late cut silent; do
		broken "$tool" "$mode"
		PATH="$W/broken:$W/fakes:$PATH" run log "$ST" 2 'x'
		expect "$tool ($mode): exit is not 0" rc_not 0
		expect "... prints no row ($tool, $mode)" no_row
		expect "... and leaves the file as it was ($tool, $mode)" untouched
		expect "... and no lock behind ($tool, $mode)" no_lock
	done
done
for t in cp-fail cp-late cmp-fail mv-fail; do
	broken "${t%-*}" "${t#*-}"
	PATH="$W/broken:$W/fakes:$PATH" run log "$ST" 2 'x'
	expect "$t: exit is not 0" rc_not 0
	expect "... prints no row ($t)" no_row
	expect "... and leaves the file as it was ($t)" untouched
	expect "... and no lock behind ($t)" no_lock
done
broken wc fail
PATH="$W/broken:$W/fakes:$PATH" run log "$ST" 2 'x'
expect "a size that cannot be read is named as the reason" has "^gate-round: could not check the new version of "
broken cmp fail
PATH="$W/broken:$W/fakes:$PATH" run log "$ST" 2 'x'
expect "a file that something else changed meanwhile is not overwritten" has "was changed by something else in the meantime; nothing was written"
# Without the newline, the row would end up on the line of the last row.
cp "$W/nonl.md" "$ST"
keep
broken tail silent
PATH="$W/broken:$W/fakes:$PATH" run log "$ST" 2 'x'
expect "a last row whose missing newline is not seen: refused" has "the row did not get a line of its own"
expect "... and the file stays as it was" untouched

echo "== log: two at a time"
state </dev/null
keep
mkdir "$ST.lock"
logrun "$ST" 2 'x'
expect "a lock that stays: exit 1" rc_is 1
expect "... names the lock" has "^gate-round: could not take the lock $ST.lock "
expect "... after about 10 seconds of waiting" [ "$(LC_ALL=C grep -c '^sleep 0.2$' <<<"$(sleeps)")" -eq 49 ]
expect "... leaves the file as it was" untouched
expect "... and does not remove the lock of the other one" [ -d "$ST.lock" ]
rmdir "$ST.lock"
# The line that removes a lock left by a killed log, run as printed.
QD="$W/state/it's a=b"
cp "$ST" "$QD/s.md"
mkdir "$QD/s.md.lock"
touch "$QD/s.md.lock/old" "$QD/s.md.lock/row" "$QD/s.md.lock/new"
logrun "$QD/s.md" 2 'x'
LINE="$(printf '  rm -f %q %q %q && rmdir %q' "$QD/s.md.lock/old" "$QD/s.md.lock/row" "$QD/s.md.lock/new" "$QD/s.md.lock")"
expect "it prints the line that removes the lock" has_line "$LINE"
bash -c "$LINE"
expect "... which removes a lock with files in it" [ ! -e "$QD/s.md.lock" ]
expect "... and not the state file" cmp -s "$ST" "$QD/s.md"

# The first log is held right before its last step (or at its first copy); the
# second one, with the real sleep, has to wait for it. Every wait has an end.
mkdir -p "$W/held"
held() { # TOOL [after]: hold it before it does its work, or after that
	rm -f "$W/held"/* "$W/at" "$W/go"
	local real before=":" last
	real="$(command -v "$1")"
	last="exec '$real' \"\$@\""
	[ "${2:-}" != "after" ] || { before="'$real' \"\$@\" || exit"; last="exit 0"; }
	cat > "$W/held/$1" <<HELD
#!/usr/bin/env bash
$before
: > "$W/at"
n=0
while [ ! -e "$W/go" ] && [ "\$n" -lt 200 ]; do /bin/sleep 0.05; n=\$((n + 1)); done
$last
HELD
	chmod +x "$W/held/$1"
}
await() { local n=0; while [ ! -e "$1" ] && [ "$n" -lt 200 ]; do /bin/sleep 0.05; n=$((n + 1)); done; [ -e "$1" ]; }
NOSLEEP="$W/nosleep"
mkdir -p "$NOSLEEP"
printf '#!/bin/sh\nexec /bin/sleep "$@"\n' > "$NOSLEEP/sleep"
chmod +x "$NOSLEEP/sleep"

held mv
PATH="$W/held:$W/fakes:$PATH" "$SCRIPT" log "$ST" 2 'first' > "$W/o1" 2>&1 &
P1=$!
expect "the first log gets to its last step" await "$W/at"
{ PATH="$NOSLEEP:$W/fakes:$PATH" "$SCRIPT" log "$ST" 3 'second'; echo "rc=$?" > "$W/done2"; } > "$W/o2" 2>&1 &
P2=$!
/bin/sleep 1
expect "the second waits while the first holds the lock" [ ! -e "$W/done2" ]
expect "... and nothing is written yet" untouched
# A minute later: the second row gets the time at which it had the lock.
echo 1765553460 > "$W/epoch"
: > "$W/go"
wait "$P1"; R1=$?
wait "$P2"
expect "the first one succeeds" [ "$R1" -eq 0 ]
expect "the second one succeeds" [ "$(cat "$W/done2")" = "rc=0" ]
echo 1765553400 > "$W/epoch"
printf '| %s | 2 | first |\n| 2025-12-13 00:31 | 3 | second |\n' "$AT" > "$W/two"
cat "$W/before.md" "$W/two" > "$W/want.md"
expect "both rows are there, in order" cmp -s "$W/want.md" "$ST"
expect "... and no lock is left" no_lock

echo "== log: stopped by a signal, or with its output closed"
# Exit 0 means the row was written; anything else, that nothing was. The
# script is started with the default action for each signal (an ignored one is
# inherited and cannot be trapped) and in a process group of its own.
cat > "$W/fresh.py" <<'PY'
import os, signal, sys
for name in ("SIGHUP", "SIGINT", "SIGTERM", "SIGPIPE"):
    signal.signal(getattr(signal, name), signal.SIG_DFL)
os.setpgid(0, 0)
closed = sys.argv[1]
if closed != "none":
    r, w = os.pipe()
    os.close(r)
    os.dup2(w, 1)
    if closed == "both":
        os.dup2(w, 2)
os.execvp(sys.argv[2], sys.argv[2:])
PY
# stopped SIGNAL one|group [TEXT]: start a log, wait until the held tool is
# reached, send the signal, let the tool go on. Sets RC, OUT and TOOK. TEXT is
# put right under the table, for a log that refuses.
stopped() {
	printf '%s' "${3:-}" | state
	keep
	PATH="$W/held:$W/fakes:$PATH" python3 "$W/fresh.py" none "$SCRIPT" log "$ST" 2 'stopped' > "$W/o1" 2>&1 &
	local pid=$! to
	await "$W/at" || bad "the log did not get to the held tool"
	to="$pid"
	[ "$2" = "one" ] || to="-$pid"
	SECONDS=0
	kill -s "$1" -- "$to"
	/bin/sleep 0.1
	: > "$W/go"
	wait "$pid"
	RC=$?
	TOOK=$SECONDS
	OUT="$(cat "$W/o1")"
}
in_time() { [ "$TOOK" -le 5 ]; }
for t in "HUP 129" "INT 130" "TERM 143"; do
	sig="${t% *}"
	for to in one group; do
		held mkdir after
		stopped "$sig" "$to"
		expect "$sig ($to) as the lock is made: exit ${t#* }" rc_is "${t#* }"
		expect "... in time ($sig, $to, mkdir)" in_time
		expect "... leaves the file as it was ($sig, $to, mkdir)" untouched
		expect "... and no lock behind ($sig, $to, mkdir)" no_lock
	done
	held cp
	stopped "$sig" one
	expect "$sig while the new version is made: exit ${t#* }" rc_is "${t#* }"
	expect "... in time ($sig, cp)" in_time
	expect "... leaves the file as it was ($sig, cp)" untouched
	expect "... and no lock behind ($sig, cp)" no_lock
	held rm
	stopped "$sig" one 'note'
	expect "$sig during the clean-up of a refusal: exit 1, as without it" rc_is 1
	expect "... and no lock behind ($sig, rm)" no_lock
	held mv after
	stopped "$sig" group
	expect "$sig when the row is in: exit 0" rc_is 0
	expect "... prints the row ($sig, mv)" has_line "| $AT | 2 | stopped |"
	expect "... which is in the file ($sig, mv)" row_added 9 "| $AT | 2 | stopped |"
	expect "... and leaves no lock behind ($sig, mv)" no_lock
done

# A signal that comes when the clean-up has begun, but does not ignore signals
# yet. No tool runs there to be held, so a DEBUG trap, set through BASH_ENV,
# sends it at the first command of log_unlock that sees the lock.
cat > "$W/early.sh" <<'SH'
set -T
trap 'if [ "${FUNCNAME[0]:-}" = log_unlock ] && [ -n "${LOG_LOCK:-}" ] && [ ! -e "$EARLY" ]; then : > "$EARLY"; kill -TERM $$; fi' DEBUG
SH
printf 'note\n' | state
keep
rm -f "$W/early"
fresh() { # ARG...: log with the default signal actions
	PATH="$W/fakes:$PATH" python3 "$W/fresh.py" none "$SCRIPT" log "$@" > "$W/o1" 2>&1
	RC=$?
	OUT="$(cat "$W/o1")"
}
EARLY="$W/early" BASH_ENV="$W/early.sh" fresh "$ST" 2 'early'
expect "TERM as the clean-up begins: it was sent" [ -e "$W/early" ]
expect "... exit 143 (early)" rc_is 143
expect "... leaves the file as it was (early)" untouched
expect "... and no lock behind (early)" no_lock

# In bash 3.2 the child of a $(...) can run the handler of its parent. The
# moment cannot be held, so the DEBUG trap calls the handler in the child. The
# lock is removed once, by the parent: count the rmdir.
cat > "$W/child.sh" <<'SH'
set -T
trap 'if [ "$BASH_SUBSHELL" -gt 0 ] && [ -n "${LOG_LOCK:-}" ]; then : > "$EARLY"; log_stop 143; fi' DEBUG
SH
cat > "$W/fakes/rmdir" <<FAKE
#!/usr/bin/env bash
echo rmdir >> "$W/rmdirs"
exec "$(command -v rmdir)" "\$@"
FAKE
chmod +x "$W/fakes/rmdir"
state </dev/null
keep
rm -f "$W/early" "$W/rmdirs"
EARLY="$W/early" BASH_ENV="$W/child.sh" fresh "$ST" 2 'child'
expect "the handler in a child of the script: it ran" [ -e "$W/early" ]
expect "... exit is not 0 (child)" rc_not 0
expect "... leaves the file as it was (child)" untouched
expect "... and the lock is removed once, by the parent" [ "$(cat "$W/rmdirs")" = "rmdir" ]
expect "... so that none is left (child)" no_lock
rm -f "$W/fakes/rmdir"

state </dev/null
keep
broken rm fail
PATH="$W/broken:$W/fakes:$PATH" run log "$ST" 2 'no rm'
expect "a clean-up that fails after the row is in: exit 0" rc_is 0
expect "... with the row in the file (no rm)" row_added 9 "| $AT | 2 | no rm |"
/bin/rm -f "$ST.lock/old" "$ST.lock/row"
rmdir "$ST.lock"

# unread WHAT TEXT: a log whose stdout (or both outputs) nobody reads.
unread() {
	keep
	PATH="$W/fakes:$PATH" python3 "$W/fresh.py" "$1" "$SCRIPT" log "$ST" 2 "$2" > "$W/o1" 2>&1
	RC=$?
	OUT="$(cat "$W/o1")"
}
state </dev/null
unread stdout 'unread'
expect "a row that cannot be printed: exit 0, since it was written" rc_is 0
expect "... is in the file" row_added 9 "| $AT | 2 | unread |"
expect "... says so" has "^gate-round: the row was written to .*, but could not be printed"
expect "... and leaves no lock behind (stdout closed)" no_lock
unread both 'unread too'
expect "... exit 0 with stderr closed as well" rc_is 0
expect "... with the row in the file (both closed)" row_added 10 "| $AT | 2 | unread too |"
expect "... and no lock left (both closed)" no_lock
printf 'note\n' | state
unread both 'refused'
expect "a refusal that nobody can read: exit is not 0" rc_not 0
expect "... leaves the file as it was (both closed)" untouched
expect "... and no lock behind (refused, both closed)" no_lock

run help
expect "help lists the body command" has "gate-round.sh body <PR> <FILE>"
expect "help lists publish --body" has "\[--body <FILE>\]"
expect "help lists the log command" has "gate-round.sh log <STATE_FILE> <STEP> <TEXT>"

echo
echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
