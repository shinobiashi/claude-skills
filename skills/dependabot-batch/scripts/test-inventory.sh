#!/usr/bin/env bash
# Scenario tests for inventory.py with a fake gh (no network). The fixtures keep the shapes that
# `gh pr view --json` and the Actions REST API returned for saai-inventory's PRs #43-#55.
# Usage: bash test-inventory.sh [path/to/inventory.py]
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/inventory.py}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; printf '%s\n' "${OUT:-}" | sed 's/^/         | /'; }
run() { OUT="$(python3 "$SCRIPT" "$@" 2>&1)"; RC=$?; }
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the
# writer with SIGPIPE, and a match reads as none (a check for an absent line would pass).
has() { if grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; fi; }
hasnt() { if grep -qF -- "$2" <<<"$OUT"; then bad "$1 (unexpected line: $2)"; else ok "$1"; fi; }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; fi; }

FX="$W/fx"
mkdir -p "$W/bin" "$FX"

# Answers from $FX/<key>, where the key is the arguments with every odd character made a dash.
cat >"$W/bin/gh" <<'EOF'
#!/bin/sh
[ -z "${GH_FAIL:-}" ] || { echo "gh: authentication required" >&2; exit 1; }
key="$(printf '%s' "$*" | tr -c 'A-Za-z0-9._-' '-')"
if [ -f "$FX/$key" ]; then
    cat "$FX/$key"
    exit 0
fi
echo "no fixture: $key ($*)" >>"$FX/.misses"
exit 1
EOF
chmod +x "$W/bin/gh"
export PATH="$W/bin:$PATH" FX

fx() { # fx "gh args" < content
    local key
    key="$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '-')"
    cat >"$FX/$key"
}

python3 - "$FX" <<'PY'
import json, re, sys
fx = sys.argv[1]
BOT = [{"login": "dependabot[bot]", "name": "dependabot[bot]"}]
HUMAN = [{"login": "maintainer", "name": "A Maintainer"}]
FIELDS = "number,title,author,state,headRefName,headRefOid,mergeable,mergeStateStatus,additions,deletions,files,commits,body,createdAt,reviews"

def key(args):
    return re.sub(r"[^A-Za-z0-9._-]", "-", args)

def put(args, value):
    with open(f"{fx}/{key(args)}", "w") as handle:
        handle.write(value if isinstance(value, str) else json.dumps(value))

def meta(*deps):
    lines = ["Bump", "", "---", "updated-dependencies:"]
    for name, version, kind, update, *group in deps:
        lines += [f"- dependency-name: {json.dumps(name)}", f"  dependency-version: {version}",
                  f"  dependency-type: direct:{kind}", f"  update-type: version-update:semver-{update}"]
        if group:
            lines.append(f"  dependency-group: {group[0]}")
    return "\n".join(lines + ["...", "", "Signed-off-by: dependabot[bot] <support@github.com>"])

def pr(n, title, branch, commits, files=("package.json",), body="", head=None, created="2999-01-01T00:00:00Z", reviews=()):
    head = head or f"{n:040d}"
    put(f"pr view {n} --json {FIELDS}", {
        "number": n, "title": title, "author": {"login": "app/dependabot"}, "state": "OPEN", "headRefName": branch,
        "headRefOid": head, "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN", "additions": 1, "deletions": 1,
        "createdAt": created, "reviews": [{"author": {"login": who}} for who in reviews],
        "files": [{"path": f} for f in files], "commits": commits, "body": body,
    })
    return head

def bot(message, oid="b" * 40, headline="bump"):
    return {"oid": oid, "authors": BOT, "messageHeadline": headline, "messageBody": message}

def run(rid, branch, head, conclusion="success", attempt=1, path=".github/workflows/ci.yml", status="completed", created="2026-11-05T00:00:00Z"):
    return {"id": rid, "path": path, "head_sha": head, "conclusion": conclusion, "run_attempt": attempt, "status": status, "created_at": created}

def runs(branch, *items):
    put(f"api repos/o/r/actions/runs?branch={branch}&per_page=50", {"workflow_runs": list(items)})

def steps(*items):
    return [{"name": name, "conclusion": conclusion} for name, conclusion in items]

def jobs(rid, *items, attempt=None):
    path = f"api repos/o/r/actions/runs/{rid}/" + (f"attempts/{attempt}/jobs?per_page=100" if attempt else "jobs?filter=latest&per_page=100")
    put(path, {"jobs": [{"name": name, "conclusion": conclusion, "steps": stps} for name, conclusion, stps in items]})

GREEN_E2E = steps(("Set up job", "success"), ("Run E2E tests", "success"), ("Upload Playwright report", "skipped"), ("Notify on failure", "skipped"), ("Post Checkout", "success"), ("Complete job", "success"))
GREEN_JS = steps(("ESLint", "success"), ("Jest (unit)", "success"), ("Build", "success"))
FLAKE_LOG = (
    "JS\tJest (unit)\t2026-11-05T00:47:36.8753707Z   \x1b[1m● PoList › shows an error notice\x1b[22m\n"
    "JS\tJest (unit)\t2026-11-05T00:47:37.8796830Z ##[error]Error: Found multiple elements with the text: Nope\n"
    "JS\tJest (unit)\t2026-11-05T00:47:37.8796999Z ##[error]Process completed with exit code 1.\n"
    "JS\tJest (unit)\t2026-11-05T00:47:37.8908937Z Tests:       1 failed, 238 passed, 239 total\n"
)

put("repo view --json nameWithOwner", {"nameWithOwner": "o/r"})
put("api repos/o/r/actions/workflows?per_page=100", {"workflows": [
    {"path": ".github/workflows/ci.yml", "state": "active"},
    {"path": ".github/workflows/release.yml", "state": "active"},
    {"path": ".github/workflows/old.yml", "state": "disabled_manually"},
    {"path": "dynamic/dependabot/dependabot-updates", "state": "active"},
]})
put("pr list --state open --author app/dependabot --limit 100 --json number", [{"number": n} for n in (7, 1, 2, 3, 4, 5, 6)])

# #1: an action that only a failure-only step uses. CI cannot have run it.
b1 = "dependabot/github_actions/actions/upload-artifact-7"
h1 = pr(1, "ci: bump actions/upload-artifact from 4 to 7", b1,
        [bot(meta(("actions/upload-artifact", "'7'", "production", "major")))], files=(".github/workflows/ci.yml",))
runs(b1, run(11, b1, h1))
# PHP is made up: no run seen so far gives Set up job or Complete job the conclusion skipped, and
# without the step filter a skipped one would be a conditional step. (Failed ones: #15 to #18.)
SETUP_SKIPPED = steps(("Set up job", "skipped"), ("PHPCS", "success"), ("Complete job", "skipped"))
jobs(11, ("JS", "success", GREEN_JS), ("E2E", "success", GREEN_E2E), ("PHP", "success", SETUP_SKIPPED))
workflow = """name: CI
jobs:
  e2e:
    name: E2E
    steps:
      - name: Run E2E tests
        run: npm run test:e2e

      - name: Upload Playwright report
        uses: actions/upload-artifact@v7
        if: failure()
        with:
          name: playwright-report
          path: playwright-report/
"""
put(f"api -H Accept: application/vnd.github.raw repos/o/r/contents/.github/workflows/ci.yml?ref={h1}", workflow)

# #2: runtime major, green only on the second attempt.
b2 = "dependabot/npm_and_yarn/wordpress/url-5.0.0"
h2 = pr(2, "chore(deps): bump @wordpress/url from 4.53.0 to 5.0.0", b2,
        [bot(meta(("@wordpress/url", "5.0.0", "production", "major")))],
        body="Bumps [@wordpress/url](https://github.com/WordPress/gutenberg) from 4.53.0 to 5.0.0.")
runs(b2, run(21, b2, h2, attempt=2))
jobs(21, ("JS", "success", GREEN_JS))
jobs(21, ("JS", "failure", steps(("ESLint", "success"), ("Jest (unit)", "failure"), ("Build", "skipped"), ("Post Set up Node", "skipped"))), attempt=1)
put("run view 21 --attempt 1 --log-failed", FLAKE_LOG)

# #3: tool major that is red now, with steps it never reached, and the same failure as #2.
b3 = "dependabot/npm_and_yarn/wordpress/scripts-37.0.0"
h3 = pr(3, "chore(deps-dev): bump @wordpress/scripts from 30.27.0 to 37.0.0", b3,
        [bot(meta(("@wordpress/scripts", "37.0.0", "development", "major")))])
runs(b3, run(31, b3, h3, conclusion="failure"))
jobs(31, ("JS", "failure", steps(("ESLint", "failure"), ("Stylelint", "skipped"), ("Jest (unit)", "skipped"), ("Post Set up Node", "skipped"))))
put("run view 31 --attempt 1 --log-failed", FLAKE_LOG + "JS\tESLint\t2026-11-05T00:51:09.3168208Z ##[error]  172:6  error  Replace `··` with `↹`  prettier/prettier\n")

# #4: edited by a person, stacked on another Dependabot commit, red on its older head.
b4 = "dependabot/npm_and_yarn/wordpress/i18n-7.0.0"
h4 = pr(4, "chore(deps): bump @wordpress/i18n from 5.26.0 to 7.0.0", b4, [
    bot(meta(("@wordpress/date", "6.0.0", "production", "major")), oid="c" * 40),
    bot(meta(("@wordpress/i18n", "7.0.0", "production", "major")), oid="d" * 40),
    {"oid": "e" * 40, "authors": HUMAN, "messageHeadline": "fix: typed sprintf", "messageBody": ""},
    {"oid": "f" * 40, "authors": HUMAN + BOT[:0], "messageHeadline": "Merge main", "messageBody": ""},
])
runs(b4, run(41, b4, h4, created="2026-11-07T00:00:00Z"), run(42, b4, "9" * 40, conclusion="failure", created="2026-11-05T00:00:00Z"))
jobs(41, ("JS", "success", GREEN_JS))
jobs(42, ("JS", "failure", steps(("TypeScript", "failure"), ("Jest (unit)", "skipped"), ("Build", "skipped"))))

# #5: a group of minors, with no run at all on its head and logs that have expired.
b5 = "dependabot/composer/composer-dev-c8c4aeca27"
h5 = pr(5, "chore(deps-dev): bump the composer-dev group with 2 updates", b5, [bot(meta(
    ("phpunit/phpunit", "9.6.38", "development", "patch", "composer-dev"),
    ("smalot/pdfparser", "2.13.1", "development", "minor", "composer-dev")))],
    body="Updates `phpunit/phpunit` from 9.6.36 to 9.6.38\nUpdates `smalot/pdfparser` from 2.12.5 to 2.13.1\n",
    created="2020-01-01T00:00:00Z")
runs(b5)

# #6: a major of something that runs the suites, not a linter.
b6 = "dependabot/npm_and_yarn/wordpress/e2e-test-utils-playwright-3.2.0"
h6 = pr(6, "chore(deps-dev): bump @wordpress/e2e-test-utils-playwright from 1.53.0 to 3.2.0", b6,
        [bot(meta(("@wordpress/e2e-test-utils-playwright", "3.2.0", "development", "major")))])
runs(b6, run(61, b6, h6))
jobs(61, ("JS", "success", GREEN_JS))

# #7: a person's own PR in the batch, and a run still going.
b7 = "fix/flaky-test"
h7 = pr(7, "test: stop the live region from failing queries", b7,
        [{"oid": "a" * 40, "authors": HUMAN, "messageHeadline": "test: fix", "messageBody": ""}],
        reviews=("copilot-pull-request-reviewer",))
runs(b7, run(71, b7, h7, conclusion=None, status="in_progress"))
jobs(71, ("JS", None, steps(("ESLint", None))))

# #8: an action that a tag-only job uses (the job is skipped as a whole, with no steps), and a
# matrix step whose name the run shows with the value filled in.
b8 = "dependabot/github_actions/softprops/action-gh-release-3"
h8 = pr(8, "ci: bump softprops/action-gh-release from 2 to 3", b8,
        [bot(meta(("softprops/action-gh-release", "'3'", "production", "major")))], files=(".github/workflows/ci.yml",))
runs(b8, run(81, b8, h8))
jobs(81, ("php (8.3)", "success", steps(("Notes on 8.3", "success"), ("Upload notes (8.3)", "skipped"))),
     ("release", "skipped", []))
put(f"api -H Accept: application/vnd.github.raw repos/o/r/contents/.github/workflows/ci.yml?ref={h8}", """name: CI
jobs:
  php:
    strategy:
      matrix:
        php: ['8.3']
    steps:
      - name: Notes on ${{ matrix.php }}
        uses: softprops/action-gh-release@v3
      - name: Upload notes (${{ matrix.php }})
        if: failure()
        uses: softprops/action-gh-release@v3
  release:
    if: startsWith(github.ref, 'refs/tags/')
    steps:
      - name: Publish the release
        uses: softprops/action-gh-release@v3
      - name: ${{ matrix.label }}
        uses: softprops/action-gh-release@v3
""")

# #9: jobs that `needs:` a failed job never start, so they have no steps at all.
b9 = "dependabot/npm_and_yarn/lodash-5.0.0"
h9 = pr(9, "chore(deps): bump lodash from 4.17.21 to 5.0.0", b9, [bot(meta(("lodash", "5.0.0", "production", "major")))])
runs(b9, run(91, b9, h9, conclusion="failure"))
jobs(91, ("lint", "failure", steps(("ESLint", "failure"))), ("test", "skipped", []), ("build", "skipped", []))
put("run view 91 --attempt 1 --log-failed", "")

# #10: `on: [push, pull_request]` runs the workflow twice on one head; the red one counts.
b10 = "dependabot/npm_and_yarn/foo-2.0.0"
h10 = pr(10, "chore(deps-dev): bump foo from 1.0.0 to 2.0.0", b10, [bot(meta(("foo", "2.0.0", "development", "major")))])
runs(b10, dict(run(101, b10, h10, conclusion="failure"), event="push"),
     dict(run(102, b10, h10, created="2026-11-05T00:01:00Z"), event="pull_request"))
jobs(101, ("JS", "failure", steps(("ESLint", "failure"), ("Build", "skipped"))))
jobs(102, ("JS", "success", GREEN_JS))
put("run view 101 --attempt 1 --log-failed", "")

# #11: a Babel major writes what ships, like any build tool.
b11 = "dependabot/npm_and_yarn/babel/preset-react-8.0.0"
h11 = pr(11, "chore(deps-dev): bump @babel/preset-react from 7.27.1 to 8.0.0", b11,
         [bot(meta(("@babel/preset-react", "8.0.0", "development", "major")))])
runs(b11, run(111, b11, h11))
jobs(111, ("JS", "success", GREEN_JS))

# #12: both events share a concurrency group, so one run is cancelled; the other passed.
b12 = "dependabot/npm_and_yarn/bar-2.0.0"
h12 = pr(12, "chore(deps-dev): bump bar from 1.0.0 to 2.0.0", b12, [bot(meta(("bar", "2.0.0", "development", "major")))])
runs(b12, dict(run(121, b12, h12, conclusion="cancelled"), event="push"),
     dict(run(122, b12, h12, created="2026-11-05T00:01:00Z"), event="pull_request"))
jobs(121, ("JS", "cancelled", steps(("ESLint", "success"), ("Jest (unit)", "cancelled"), ("Build", "skipped"))))
jobs(122, ("JS", "success", GREEN_JS))

# #13: an npm update in a green run whose only unproved parts are conditional steps.
b13 = "dependabot/npm_and_yarn/baz-2.0.0"
h13 = pr(13, "chore(deps-dev): bump baz from 1.0.0 to 2.0.0", b13, [bot(meta(("baz", "2.0.0", "development", "major")))])
runs(b13, run(131, b13, h13))
jobs(131, ("E2E", "success", GREEN_E2E))

# #14: two jobs with a step of the same name. The one that ran uses another action; the bumped
# action's step was skipped in its own job.
b14 = "dependabot/github_actions/actions/upload-artifact-8"
h14 = pr(14, "ci: bump actions/upload-artifact from 7 to 8", b14,
         [bot(meta(("actions/upload-artifact", "'8'", "production", "major")))], files=(".github/workflows/ci.yml",))
runs(b14, run(141, b14, h14))
jobs(141, ("docs", "success", steps(("Upload artifact", "success"))),
     ("End to end", "success", steps(("Run E2E tests", "success"), ("Upload artifact", "skipped"))))
put(f"api -H Accept: application/vnd.github.raw repos/o/r/contents/.github/workflows/ci.yml?ref={h14}", """name: CI
jobs:
  docs:
    steps:
      - name: Upload artifact
        uses: actions/upload-pages-artifact@v3

  e2e:

    name: End to end
    steps:
      - name: Run E2E tests
        run: npm run test:e2e
      - name: Upload artifact
        if: failure()
        uses: actions/upload-artifact@v8
""")

# #15: the bumped action cannot be resolved, so the job ends in Set up job. The job's steps and the
# log lines are those of a public run (tt-a1i/tokenmeter, run 52360250199): the API lists no step
# after Set up job, and the log does not name the step. The workflow's step names and the Release
# job, which fails in Complete job, are made up.
SETUP_FAILED = steps(("Set up job", "failure"))
b15 = "dependabot/github_actions/aquasecurity/trivy-action-0.28.0"
h15 = pr(15, "ci: bump aquasecurity/trivy-action from 0.27.0 to 0.28.0", b15,
         [bot(meta(("aquasecurity/trivy-action", "0.28.0", "production", "minor")))], files=(".github/workflows/ci.yml",))
runs(b15, run(151, b15, h15, conclusion="failure"))
jobs(151, ("Filesystem", "failure", SETUP_FAILED),
     ("Release", "failure", steps(("Set up job", "success"), ("Complete job", "failure"))))
put("run view 151 --attempt 1 --log-failed",
    "Filesystem\tUNKNOWN STEP\t2026-12-28T18:40:01.6606407Z Prepare all required actions\n"
    "Filesystem\tUNKNOWN STEP\t2026-12-28T18:40:01.6654123Z Getting action download info\n"
    "Filesystem\tUNKNOWN STEP\t2026-12-28T18:40:02.0867028Z ##[error]Unable to resolve action `aquasecurity/trivy-action@0.28.0`, unable to find version `0.28.0`\n")
put(f"api -H Accept: application/vnd.github.raw repos/o/r/contents/.github/workflows/ci.yml?ref={h15}", """name: CI
jobs:
  filesystem:
    name: Filesystem
    steps:
      - name: Set up ${{ env.SCANNER }}
        uses: aquasecurity/trivy-action@0.28.0
  release:
    name: Release
    steps:
      - name: Complete ${{ env.TARGET }}
        uses: aquasecurity/trivy-action@0.28.0
""")

# #16: made up from the same job: the first attempt ended in Set up job, the second passed, and the
# older head ended there too.
b16 = "dependabot/npm_and_yarn/qux-2.0.0"
h16 = pr(16, "chore(deps-dev): bump qux from 1.0.0 to 2.0.0", b16, [bot(meta(("qux", "2.0.0", "development", "major")))])
runs(b16, run(161, b16, h16, attempt=2), run(162, b16, "8" * 40, conclusion="failure", created="2026-11-04T00:00:00Z"))
jobs(161, ("JS", "success", GREEN_JS))
jobs(161, ("JS", "failure", SETUP_FAILED), attempt=1)
jobs(162, ("JS", "failure", SETUP_FAILED))
put("run view 161 --attempt 1 --log-failed", "")

# #17: made up, no run seen so far has these: steps listed as skipped after a failed Set up job,
# a failed Complete job, and a Set up job that timed out.
b17 = "dependabot/npm_and_yarn/quux-2.0.0"
h17 = pr(17, "chore(deps-dev): bump quux from 1.0.0 to 2.0.0", b17, [bot(meta(("quux", "2.0.0", "development", "major")))])
runs(b17, run(171, b17, h17, conclusion="failure"))
jobs(171, ("Lint", "failure", steps(("Set up job", "failure"), ("Stylelint", "skipped"), ("Complete job", "skipped"))),
     ("Docs", "failure", steps(("Set up job", "success"), ("Build the docs", "success"), ("Complete job", "failure"))),
     ("Slow", "timed_out", steps(("Set up job", "timed_out"))))
put("run view 171 --attempt 1 --log-failed", "")

# #18: cancelled while it was being set up. The shape is that of cancelled jobs in WordPress/gutenberg.
b18 = "dependabot/npm_and_yarn/corge-2.0.0"
h18 = pr(18, "chore(deps-dev): bump corge from 1.0.0 to 2.0.0", b18, [bot(meta(("corge", "2.0.0", "development", "major")))])
runs(b18, run(181, b18, h18, conclusion="cancelled"))
jobs(181, ("E2E", "cancelled", steps(("Set up job", "cancelled"))))
put("run view 181 --attempt 1 --log-failed", "")
PY

echo "inventory.py"

run 1 2 3 4 5 6 7
status "reads the batch" 0
if [ -f "$FX/.misses" ]; then echo "  (unexpected gh calls)"; sed 's/^/    /' "$FX/.misses"; fi

echo "== the table"
has "an action bump" "| #1 | actions | ci | actions/upload-artifact 4 -> 7 | major | pass | - | CLEAN |"
has "a retried run does not read as plain green" "pass (after a retry)"
has "old versions come from the PR text" "@wordpress/url 4.53.0 -> 5.0.0"
has "a tool major is marked" "major (tool)"
has "a red PR reads as failed" "| fail |"
has "a group reads as a group" "2 updates (composer-dev)"
has "a group takes its highest update" "| minor | none |"
has "no run reads as none" "| none |"
has "a run in progress reads as pending" "| pending |"
has "one person's commit reads singular" "| 1 commit |"
has "two people's commits read plural" "| 2 commits |"
has "a stacked PR shows its own update only" "| #4 | npm | runtime | @wordpress/i18n 5.26.0 -> 7.0.0 |"
has "a person's PR has no ecosystem" "| #7 | - | - |"

echo "== failures"
has "the failed attempt behind a green run" "#2 attempt 1 failed, a retry passed: JS / Jest (unit)"
has "the failing test from the log, without colour codes" "● PoList › shows an error notice"
has "the error line" "Error: Found multiple elements with the text: Nope"
hasnt "the exit code line is noise" "Process completed"
has "a red PR with what CI never reached" "#3 failed: JS / ESLint -> never reached: Stylelint, Jest (unit)"
hasnt "Post steps are not steps anyone wrote" "Post Set up Node"
has "the older head's failure" "#4 failed on the older head 9999999: JS / TypeScript -> never reached: Jest (unit), Build"
has "an ESLint error line" "172:6  error  Replace"

echo "== the same failure elsewhere"
has "a shared failure is pointed out" "#2 #3: ● PoList › shows an error notice"

echo "== what CI did not prove"
has "a conditional step no bumped action uses is only for information" "for information, conditional steps that use none of the bumped actions: Notify on failure"
hasnt "setup steps are not reported" "Set up job"
hasnt "completion steps are not reported" "Complete job"
if grep -qF 'Upload Playwright report' <<<"$(grep -F 'for information' <<<"$OUT")"; then
    bad "a step an update touches is not repeated as information"
else
    ok "a step an update touches is not repeated as information"
fi
has "a workflow with no run" "workflow with no run on the head: .github/workflows/release.yml"
hasnt "a disabled workflow is not reported" "old.yml"
hasnt "a dynamic workflow is not reported" "dependabot-updates"
has "a bumped action that never ran" '#1 actions/upload-artifact: step "Upload Playwright report" in .github/workflows/ci.yml: skipped'

echo "== what comes next"
has "tool majors" "tool majors, check the effective rules: #3"
has "a test environment major is not sent to the rule diff" "test environment majors, check the suites they run: #6"
has "and reads so in the table" "major (test env)"
has "reviews are pointed out" "reviews to read: #7 (copilot-pull-request-reviewer)"
has "runtime majors" "runtime majors, check what ships: #2 #4"
has "a build tool major is sent to the shipped files too" "build tool majors, check what ships too: #3"
has "PRs that Dependabot leaves alone" "PRs Dependabot will not rebase: #4 #7"
has "an old PR that Dependabot stopped rebasing" "older than 30 days, no automatic rebase (ask with \`@dependabot rebase\`): #5"

echo "== what a skipped job hides"
run 8 9 10 11 12 14
status "reads the second batch" 0
if [ -f "$FX/.misses" ]; then echo "  (unexpected gh calls)"; sed 's/^/    /' "$FX/.misses"; fi
has "an action in a job skipped as a whole is not proved" \
    '#8 softprops/action-gh-release: step "Publish the release" in .github/workflows/ci.yml: not seen in the run'
# shellcheck disable=SC2016  # the literal ${{ }} of a workflow file
hasnt "a matrix step matches the name the run shows" 'step "Notes on ${{ matrix.php }}"'
has "a job a condition skipped is listed" "jobs a condition skipped as a whole: release (.github/workflows/ci.yml)"
has "jobs skipped after a failure are reported, with both possible reasons" "#9 jobs skipped after the failure (\`needs:\` on the failed job, or a condition of their own): test, build"
hasnt "and are not read as skipped by a condition" "test (.github/workflows/ci.yml)"
has "a red push run is not hidden by a green pull_request run" "| #10 | npm | dev | foo 1.0.0 -> 2.0.0 | major | fail |"
has "and its failure shows" "#10 failed: JS / ESLint -> never reached: Build"
# shellcheck disable=SC2016  # the literal ${{ }} of a workflow file
has "a step named by an expression alone matches nothing, so it is not proved" \
    'step "${{ matrix.label }}" in .github/workflows/ci.yml: not seen in the run'
# shellcheck disable=SC2016  # the literal ${{ }} of a workflow file
has "a conditional matrix step a bumped action uses is reported" 'step "Upload notes (${{ matrix.php }})" in .github/workflows/ci.yml: skipped'
hasnt "and is not also listed as using none of them" "Upload notes (8.3)"
has "a Babel major is a build tool major" "build tool majors, check what ships too: #11"
has "a cancelled run beside a passing one of the same workflow is no failure" "| #12 | npm | dev | bar 1.0.0 -> 2.0.0 | major | pass |"
hasnt "and its cancelled step is not a failure" "#12 failed"
has "a step is matched in its own job, not in another job with a step of the same name" \
    '#14 actions/upload-artifact: step "Upload artifact" in .github/workflows/ci.yml: skipped'

echo "== a job that ends in the runner's own steps"
run 15 16 17 18
status "reads the third batch" 0
if [ -f "$FX/.misses" ]; then echo "  (unexpected gh calls)"; sed 's/^/    /' "$FX/.misses"; fi
has "a job that failed in Set up job is reported" "- #15 failed: Filesystem / Set up job"
has "with the line that says why" "    Unable to resolve action \`aquasecurity/trivy-action@0.28.0\`, unable to find version \`0.28.0\`"
# shellcheck disable=SC2016  # the literal ${{ }} of a workflow file
has "a step whose name could match Set up job is still not proved" \
    '- #15 aquasecurity/trivy-action: step "Set up ${{ env.SCANNER }}" in .github/workflows/ci.yml: not seen in the run (its job was skipped or ended before it'
# shellcheck disable=SC2016  # the literal ${{ }} of a workflow file
has "nor is one whose name could match Complete job" \
    '- #15 aquasecurity/trivy-action: step "Complete ${{ env.TARGET }}" in .github/workflows/ci.yml: not seen in the run'
has "an attempt that failed in Set up job is reported behind a green run" "- #16 attempt 1 failed, a retry passed: JS / Set up job"
has "and so is one on an older head" "- #16 failed on the older head 8888888: JS / Set up job"
has "steps listed after a failed Set up job were never reached" "- #17 failed: Lint / Set up job -> never reached: Stylelint"
hasnt "and are not read as skipped by a condition" "for information, conditional steps"
has "a failed Complete job is reported" "- #17 failed: Docs / Complete job"
has "a Set up job that timed out is reported" "- #17 failed: Slow / Set up job"
has "a job cancelled in Set up job reads like one cancelled in any other step" "- #18 failed: E2E / Set up job"

echo "== no finding, but steps CI did not run"
WF_KEY="$(printf '%s' "api repos/o/r/actions/workflows?per_page=100" | tr -c 'A-Za-z0-9._-' '-')"
cp "$FX/$WF_KEY" "$W/workflows.json"
fx "api repos/o/r/actions/workflows?per_page=100" <<<'{"workflows":[{"path":".github/workflows/ci.yml","state":"active"}]}'
run 13
hasnt "the conditional steps below are not called nothing" "- nothing found"
has "the line says what is not there" "- nothing tied to a bumped action or a workflow with no run"
has "and the steps follow" "for information, conditional steps that use none of the bumped actions: Notify on failure, Upload Playwright report"
cp "$W/workflows.json" "$FX/$WF_KEY"

echo "== default selection"
run
status "no argument means the open Dependabot PRs" 0
has "says how many" "o/r · 7 PRs"

echo "== json"
run --json 2
if printf '%s' "$OUT" | python3 -c 'import json,sys; d=json.load(sys.stdin); p=d["prs"][0]; sys.exit(0 if p["ci"]["retried"][0]["attempt"]==1 and p["updates"][0]["kind"]=="major" else 1)'; then
    ok "--json holds the same facts"
else
    bad "--json holds the same facts"
fi

echo "== expired logs"
rm -f "$FX/run-view-21---attempt-1---log-failed"
run 2
status "a log that is gone does not stop the run" 0
has "the failed step still shows" "#2 attempt 1 failed, a retry passed: JS / Jest (unit)"

echo "== errors"
OUT="$(GH_FAIL=1 python3 "$SCRIPT" 2>&1)"
RC=$?
status "a gh failure exits 2" 2
has "and says why" "authentication required"

printf '[]' >"$FX/pr-list---state-open---author-app-dependabot---limit-100---json-number"
run
status "no open PRs is not an error" 0
has "says so" "no open Dependabot PRs"

run --help
status "--help exits 0" 0
has "--help shows the usage" "inventory.py [PR ...]"

echo "== helpers"
if python3 - "$(dirname "$SCRIPT")" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
sys.dont_write_bytecode = True
from inventory import enclosing_step_name, parse_metadata, semver_of, versions_from_text

fail = []
def check(label, got, want):
    if got != want:
        fail.append(f"{label}: {got!r} != {want!r}")

doc = """      - name: Named
        uses: a/b@v1
        with:
          name: not-the-step
      - uses: c/d@v1
        with:
          name: not-the-step-either
      - uses: e/f@v1
        name: Named after
        if: failure()
      - name: 'Quoted'   # comment
        uses: g/h@v1
""".splitlines()
check("named step", enclosing_step_name(doc, 1), "Named")
check("with: name is not the step", enclosing_step_name(doc, 4), None)
check("name after uses", enclosing_step_name(doc, 7), "Named after")
check("quoted name and comment", enclosing_step_name(doc, 11), "Quoted")

check("major", semver_of("4", "7"), "major")
check("minor", semver_of("1.2.0", "1.3.0"), "minor")
check("patch", semver_of("1.2.0", "1.2.1"), "patch")
check("0.x minor counts as major", semver_of("0.2.0", "0.3.0"), "major")
check("0.x patch", semver_of("0.2.0", "0.2.1"), "patch")
check("no digits", semver_of("abc", "def"), "unknown")

meta = parse_metadata('x\n---\nupdated-dependencies:\n- dependency-name: "@a/b"\n  dependency-version: 1.0.0\n  dependency-type: direct:production\n  update-type: version-update:semver-major\n- dependency-name: c\n  dependency-group: g\n...\n')
check("two entries", [m["name"] for m in meta], ["@a/b", "c"])
check("a quoted name", meta[0]["update-type"], "version-update:semver-major")
check("the group", meta[1]["dependency-group"], "g")

check("Updates line", versions_from_text("Updates `a/b` from 1.0 to 2.0"), {"a/b": "1.0"})
check("Bumps line", versions_from_text("Bumps [a](http://x) from 1.0 to 2.0."), {"a": "1.0"})
check("title", versions_from_text("chore: bump a from 3 to 4"), {"a": "3"})
print("\n".join(fail))
sys.exit(1 if fail else 0)
PY
then ok "the parsing helpers"; else bad "the parsing helpers"; fi

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
