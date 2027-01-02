#!/usr/bin/env bash
# Scenario tests for deploy-trial.sh with a fake gh, svn and curl. No network. The logs are cut down from a
# real trial run (saai-knowledge, run 50900404491), in the bytes that the API gives: the BOM in front of the
# first time stamp, the escape sequences of the printed source and the two env blocks of the deploy step.
# The script under test runs with the bash running this file, so `/bin/bash test-deploy-trial.sh`
# exercises it under bash 3.2.
# Usage: bash test-deploy-trial.sh [path/to/deploy-trial.sh]
# shellcheck disable=SC2016  # text of a log and of jq / bash -c programs, not to be expanded here
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/deploy-trial.sh}"
case "$SCRIPT" in /*) ;; *) SCRIPT="$PWD/$SCRIPT" ;; esac
for tool in jq python3; do
	command -v "$tool" >/dev/null 2>&1 || {
		echo "test-deploy-trial: ${tool} is required" >&2
		exit 1
	}
done
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0
OUT=
RC=0

ok() {
	PASS=$((PASS + 1))
	echo "  ok   - $1"
}
bad() {
	FAIL=$((FAIL + 1))
	echo "  FAIL - $1"
	[ -z "${OUT:-}" ] || printf 'exit %s\n%s\n' "$RC" "$OUT" | LC_ALL=C sed 's/^/         | /'
}
# expect NAME CMD...: CMD must hold.
expect() {
	local name=$1
	shift
	if "$@"; then ok "$name"; else bad "$name"; fi
}
has() { LC_ALL=C grep -qF -- "$1" <<<"$OUT"; }
lacks() { ! has "$1"; }
has_line() { LC_ALL=C grep -qxF -- "$1" <<<"$OUT"; }
# The exit code, and the last line.
ends() { [ "$RC" -eq "$1" ] && [ "$(LC_ALL=C sed -n '$p' <<<"$OUT")" = "$2" ]; }
# The exit code, a line that starts with $2 and has $3 in it, and no DONE.
says() { [ "$RC" -eq "$1" ] && LC_ALL=C grep -F -- "$3" <<<"$OUT" | LC_ALL=C grep -q -- "^$2" && ! has_line DONE; }
# The exit code and the script's own message; nothing was judged.
refuses() { [ "$RC" -eq 2 ] && has "deploy-trial: $1" && ! LC_ALL=C grep -q '^OK' <<<"$OUT"; }
# Stopped in the middle, by a failure of its own tools.
refuses_late() { [ "$RC" -eq 2 ] && has 'deploy-trial: unexpected failure' && ! has_line DONE; }
refuses_usage() { [ "$RC" -eq 2 ] && has 'usage: deploy-trial.sh pre' && [ ! -s "$FAKE/calls" ]; }
# "1 failed, 0 unknown": the item named before is the only one.
only_fail() { ends 1 'FAIL (1 failed, 0 unknown)'; }
only_unknown() { ends 2 'UNKNOWN (1 could not be judged)'; }

# ---- fakes -------------------------------------------------------------------------------------
mkdir -p "$W/bin" "$W/tmp"
# trouble SITE: what FAKE_TROUBLE ("<site> fail|partial|empty") asks of this call. fail: nothing but an
# error. partial: half of the answer, then an error. empty: nothing, and success.
cat >"$W/bin/fake-lib" <<'EOS'
trouble() {
	case "${FAKE_TROUBLE:-}" in
		"$1 fail") echo "fake: no answer from $1" >&2; exit 1 ;;
		"$1 partial") head -c 40; echo "fake: $1 broke off" >&2; exit 1 ;;
		"$1 empty") exit 0 ;;
	esac
	cat
}
EOS
cat >"$W/bin/gh" <<'EOS'
#!/usr/bin/env bash
. "$(dirname "$0")/fake-lib"
printf 'gh %s\n' "$*" >>"$FAKE/calls"
case "$*" in
	'run view 4242 --json attempt,conclusion,event,headBranch,headSha,jobs,status,url') trouble run <"$FAKE/run.json" ;;
	'api --allow-escape-sequences repos/{owner}/{repo}/actions/jobs/'*/logs | 'api repos/{owner}/{repo}/actions/jobs/'*/logs)
		if [ -n "${FAKE_OLD_GH:-}" ] && [ "$2" = --allow-escape-sequences ]; then
			printf '%s\n' 'unknown flag: --allow-escape-sequences' '' 'Usage:  gh api <endpoint> [flags]' >&2
			exit 1
		elif [ -z "${FAKE_OLD_GH:-}" ] && [ "$2" != --allow-escape-sequences ]; then
			echo 'the response contains terminal escape sequences; pass --allow-escape-sequences to output it anyway' >&2
			exit 1
		fi
		id=${!#}
		id=${id#*/actions/jobs/}
		id=${id%/logs}
		[ -s "$FAKE/log.$id" ] || { printf '{"message":"Not Found"}'; echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
		{ printf '\xef\xbb\xbf'; cat "$FAKE/log.$id"; } | trouble log
		exit "${PIPESTATUS[1]}"
		;;
	'api graphql -F owner={owner} -F name={repo} -f ref='*)
		[ "$8" = "ref=refs/heads/$(cat "$FAKE/branch")" ] && ref="{\"target\":{\"oid\":\"$(cat "$FAKE/tip")\"}}" || ref=null
		jq -r "${12}" <<<"{\"data\":{\"repository\":{\"ref\":$ref}}}" | trouble ref
		exit "${PIPESTATUS[1]}"
		;;
	'api --paginate repos/{owner}/{repo}/check-runs/'*'/annotations --jq '*)
		id=${3#*check-runs/}
		jq -r "$5" "$FAKE/annotations.${id%/annotations}" | trouble annotations
		exit "${PIPESTATUS[1]}"
		;;
	*) echo "fake gh: unexpected: $*" >&2; exit 1 ;;
esac
EOS
cat >"$W/bin/svn" <<'EOS'
#!/usr/bin/env bash
. "$(dirname "$0")/fake-lib"
printf 'svn %s\n' "$*" >>"$FAKE/calls"
[ "$*" = 'info --non-interactive --show-item last-changed-revision https://plugins.svn.wordpress.org/my-plugin/' ] || {
	echo "fake svn: unexpected: $*" >&2
	exit 1
}
trouble svn <"$FAKE/revision"
EOS
cat >"$W/bin/curl" <<'EOS'
#!/usr/bin/env bash
# The body goes to -o, the code to stdout. Codes: $FAKE/code.tag and code.readme.
. "$(dirname "$0")/fake-lib"
printf 'curl %s\n' "$*" >>"$FAKE/calls"
[ "$1" = -q ] || { echo "fake curl: -q must come first" >&2; exit 2; }
while [ $# -gt 1 ]; do
	[ "$1" != -o ] || out=$2
	shift
done
case "$1" in
	https://plugins.svn.wordpress.org/my-plugin/tags/1.0.5/) site=tag ;;
	https://plugins.svn.wordpress.org/my-plugin/trunk/readme.txt) site=readme; cat "$FAKE/readme.txt" >"$out" ;;
	*) echo "fake curl: unexpected: $1" >&2; exit 2 ;;
esac
printf '%s' "$(cat "$FAKE/code.$site")" | trouble "$site"
exit "${PIPESTATUS[1]}"
EOS
# macOS's mktemp -d does not look at TMPDIR, so the work directory is put where the test can see it.
MKTEMP=$(command -v mktemp)
cat >"$W/bin/mktemp" <<EOS
#!/usr/bin/env bash
[ "\$*" = -d ] || { echo "fake mktemp: unexpected: \$*" >&2; exit 1; }
exec "$MKTEMP" -d "$W/tmp/work.XXXXXX"
EOS
chmod +x "$W/bin/gh" "$W/bin/svn" "$W/bin/curl" "$W/bin/mktemp"

BOM=$'\xef\xbb\xbf'
ESC=$'\x1b'
MARK=$'\xe2\x84\xb9\xef\xb8\x8e' # the "i" sign in front of deploy.sh's lines
SHA=75f324ffc7f53927607722bd482d7f888b613726
TIP2=07a297164c5d2ac2b50f48104cb2fd61f04ad799
ZIP1=89727501f21904487f523bb30bc4472463fc70ed42ecc715e6a2af4a6b1d984d
ZIP2=c3057b576bee8228c342cd3eca5c6a76dd0dd6d4e69581b84cb1eb7963ecd43c

# One line of a job's log. $FAKE/log holds them as JOB<TAB>TEXT; run splits it into log.<job id>.
line() { printf '%s\t2026-12-21T21:13:20.1165289Z %s\n' "$1" "$2"; }
source_line() { line "$1" "${ESC}[36;1m$2${ESC}[0m"; }

build_log() {
	line 'Build ZIP' "Current runner version: '2.338.2'"
	line 'Build ZIP' '##[group]GITHUB_TOKEN Permissions'
	line 'Build ZIP' 'Contents: read'
	line 'Build ZIP' 'Metadata: read'
	line 'Build ZIP' '##[endgroup]'
	line 'Build ZIP' 'Secret source: Actions'
	line 'Build ZIP' '##[group]Run actions/setup-node@v7'
	line 'Build ZIP' '  package-manager-cache: false'
	line 'Build ZIP' '##[endgroup]'
	line 'Build ZIP' '##[group]Run npm ci'
	source_line 'Build ZIP' 'npm ci'
	line 'Build ZIP' '##[group]Run npx wp-scripts plugin-zip'
	source_line 'Build ZIP' 'echo "my-plugin.zip SHA-256: $sha256"'
	line 'Build ZIP' "my-plugin.zip SHA-256: $ZIP1"
}
deploy_log() {
	line 'SVN Deploy' "Current runner version: '2.338.2'"
	line 'SVN Deploy' '##[group]GITHUB_TOKEN Permissions'
	line 'SVN Deploy' 'Contents: read'
	line 'SVN Deploy' '##[endgroup]'
	line 'SVN Deploy' '##[group]Run actual="$(sha256sum my-plugin.zip)"'
	source_line 'SVN Deploy' 'echo "my-plugin.zip SHA-256: $actual"'
	line 'SVN Deploy' "my-plugin.zip SHA-256: $ZIP1"
	line 'SVN Deploy' '##[group]Run 10up/action-wordpress-plugin-deploy@54bd289b8525fd23a5c365ec369185f2966529c2'
	line 'SVN Deploy' '  SVN_USERNAME: ***'
	line 'SVN Deploy' '  SVN_PASSWORD: ***'
	line 'SVN Deploy' '##[endgroup]'
	line 'SVN Deploy' '  SVN_USERNAME: ***'
	line 'SVN Deploy' '  SVN_PASSWORD: ***'
	line 'SVN Deploy' "$MARK SLUG is my-plugin"
	line 'SVN Deploy' "$MARK VERSION is 1.0.5"
	published_line
}
published_line() { line 'SVN Deploy' "$MARK Version ${1:-1.0.5} of plugin ${2:-my-plugin} was already published"; }

run_json() { # [jq filter that changes it]
	jq "${1:-.}" >"$FAKE/run.json" <<JSON
{"attempt":1,"conclusion":"success","event":"workflow_dispatch","headBranch":"feat/split","headSha":"$SHA",
"jobs":[{"databaseId":71,"name":"Build ZIP","conclusion":"success"},{"databaseId":72,"name":"SVN Deploy","conclusion":"success"}],
"status":"completed","url":"https://github.com/o/r/actions/runs/4242"}
JSON
}
# A run that went as it should; each scenario changes one thing.
N=0
scene() {
	N=$((N + 1))
	export FAKE="$W/scene$N"
	mkdir "$FAKE"
	: >"$FAKE/calls"
	run_json
	{ build_log; deploy_log; } >"$FAKE/log"
	echo '[]' >"$FAKE/annotations.71"
	echo '[]' >"$FAKE/annotations.72"
	echo feat/split >"$FAKE/branch"
	echo "$SHA" >"$FAKE/tip"
	echo 3904928 >"$FAKE/revision"
	echo 200 >"$FAKE/code.tag"
	echo 200 >"$FAKE/code.readme"
	printf '=== My Plugin ===\nContributors: me\nStable tag:         1.0.5\nRequires PHP: 8.2\n' >"$FAKE/readme.txt"
}
# Takes the lines with $1 out of the log.
drop() {
	LC_ALL=C grep -vF -- "$1" "$FAKE/log" >"$FAKE/log.new"
	mv "$FAKE/log.new" "$FAKE/log"
}
# Job ids by name: a job's lines go to the first job of that name that was not skipped.
split_log() {
	python3 -I - "$FAKE" <<'PY'
import json, sys
fake = sys.argv[1]
ids = {}
for job in json.load(open(fake + "/run.json"))["jobs"]:
    if job["conclusion"] != "skipped":
        ids.setdefault(job["name"].encode(), job["databaseId"])
logs = {}
for line in open(fake + "/log", "rb").read().split(b"\n")[:-1]:
    name, text = line.split(b"\t", 1)
    logs.setdefault(ids[name], []).append(text + b"\n")
for i, lines in logs.items():
    open("%s/log.%d" % (fake, i), "wb").write(b"".join(lines))
PY
}
run() {
	[ "${1:-}" != check ] || split_log
	if OUT=$(PATH="$W/bin:$PATH" "$BASH" "$SCRIPT" "$@" 2>&1 </dev/null); then RC=0; else RC=$?; fi
}
check() { run check 4242 --rev 3904928 "$@"; }
pre() { run pre my-plugin 1.0.5; }

# A UTF-8 locale of this machine in which bash reads one Japanese character as one, or nothing.
UTF8=
for name in C.UTF-8 en_US.UTF-8 ja_JP.UTF-8; do
	if LC_ALL=$name "$BASH" -c '[[ $1 =~ ^.$ ]]' - $'\xe6\x97\xa5' 2>/dev/null; then
		UTF8=$name
		break
	fi
done

# ---- pre ---------------------------------------------------------------------------------------
echo "pre:"
NO_STABLE="NOTE    trunk's Stable tag could not be read (https://plugins.svn.wordpress.org/my-plugin/trunk/readme.txt)"
scene; pre
expect "a published version: REV= is the last line, exit 0" ends 0 'REV=3904928'
expect "says what trunk's Stable tag is" has_line "INFO    trunk's Stable tag: 1.0.5"
expect "says how check is run" has 'check <run-id> --rev 3904928 --slug my-plugin --version 1.0.5'
expect "asks for the tag with a slash at the end (without it SVN answers 301)" grep -q "^curl -q .* https://plugins.svn.wordpress.org/my-plugin/tags/1.0.5/\$" "$FAKE/calls"

scene; echo 404 >"$FAKE/code.tag"; pre
expect "404: the version would be published, exit 1" says 1 FAIL 'WOULD PUBLISH'
no_rev() { ! has 'REV='; }
expect "404: no REV= line" no_rev
for code in 301 403 500 000; do
	scene; echo "$code" >"$FAKE/code.tag"; pre
	expect "HTTP ${code} for the tag: not known, exit 2" refuses "SVN answered HTTP ${code} for tags/1.0.5/"
done
for how in fail partial empty; do
	scene; FAKE_TROUBLE="tag $how" pre
	expect "curl for the tag, ${how}: exit 2" refuses 'could not ask SVN for tags/1.0.5/'
	scene; FAKE_TROUBLE="readme $how" pre
	expect "curl for the readme, ${how}: a NOTE" has_line "$NO_STABLE"
	expect "curl for the readme, ${how}: REV= all the same" ends 0 'REV=3904928'
done

# A name that is not one never reaches SVN: an empty version would be tags/ itself (200).
for version in '' . .. ../trunk 1.0/../.. '1.0?x' '1 0' $'1.0\n' $'\xc3\xa91.0' -1; do
	scene; run pre my-plugin "$version"
	expect "version $(printf '%q' "$version") is refused" refuses 'not a version'
	expect "version $(printf '%q' "$version"): nothing was asked" test ! -s "$FAKE/calls"
done
for slug in '' . my/plugin my.plugin 'my plugin'; do
	scene; run pre "$slug" 1.0.5
	expect "slug $(printf '%q' "$slug") is refused" refuses 'not a plugin slug'
done
scene; run pre my-plugin
expect "pre without a version: usage" refuses_usage
scene; run pre my-plugin 1.0.5 extra
expect "pre with a third name: usage" refuses_usage

scene; echo 404 >"$FAKE/code.readme"; pre
expect "no readme.txt in trunk: a NOTE" has_line "$NO_STABLE"
scene; printf 'Stable tag: 1.1.0\nStable tag: 1.0.5\n' >"$FAKE/readme.txt"; pre
expect "trunk has another version: a NOTE, exit 0" has "NOTE    trunk's Stable tag is 1.1.0, not 1.0.5"
expect "trunk has another version: REV= all the same" ends 0 'REV=3904928'
scene; printf '%s\r\n' "${BOM}=== My Plugin ===" 'STABLE TAG : 1.0.5 ' 'x' >"$FAKE/readme.txt"; pre
expect "a readme with CRLF and another case is read" has_line "INFO    trunk's Stable tag: 1.0.5"
scene; printf 'Name: caf\xe9\nStable tag: 1.0.5\n' >"$FAKE/readme.txt"; LC_ALL=${UTF8:-C} pre
expect "a readme with a byte that is not UTF-8 is read" has_line "INFO    trunk's Stable tag: 1.0.5"
for how in fail partial empty; do
	scene; FAKE_TROUBLE="svn $how" pre
	expect "svn info, ${how}: exit 2" says 2 deploy-trial 'could not read the last changed revision of my-plugin'
	expect "svn info, ${how}: no REV= line" no_rev
done

# ---- check: a run as it should be ----------------------------------------------------------------
echo "check, a good run:"
ALL=(--slug my-plugin --version 1.0.5 --ref feat/split --secrets-only-in 'SVN Deploy'
	--forbid 'SVN Deploy=npm ci|setup-node' --expect 'Build ZIP=package-manager-cache: false' --same 'SHA-256: ([0-9a-f]{64})')
scene; check "${ALL[@]}"
expect "every option: DONE, exit 0" ends 0 DONE
for text in 'conclusion: success' 'event: workflow_dispatch' "ran the tip of feat/split: $SHA" \
	'no annotation (warning, failure) in any job' 'already published: version 1.0.5 of my-plugin, once' \
	'no "Committed revision" line' "the SVN credentials are only in the env of 'SVN Deploy'" \
	"'SVN Deploy' has no line for npm ci|setup-node" \
	"'Build ZIP' has a line for package-manager-cache: false:   package-manager-cache: false" \
	"the same in 2 jobs for SHA-256: ([0-9a-f]{64}): $ZIP1" 'the last changed revision of my-plugin is still 3904928'; do
	expect "OK: ${text}" has_line "OK      $text"
done
expect "the permissions of each job are printed" has_line "INFO    GITHUB_TOKEN permissions of 'Build ZIP': Contents: read, Metadata: read"
expect "... up to the end of the list" has_line "INFO    GITHUB_TOKEN permissions of 'SVN Deploy': Contents: read"
only_reads() { ! LC_ALL=C grep -Ev '^(gh run view |gh api graphql |gh api --paginate |gh api --allow-escape-sequences repos/|svn info |curl )' "$1"; }
expect "only reading commands were run" only_reads "$FAKE/calls"
expect "the work directory is removed" test -z "$(ls -A "$W/tmp")"
scene; check
expect "no option but --rev: DONE (the slug comes from the log)" ends 0 DONE
scene; run_json '.jobs += [{"databaseId":73,"name":"Notify","conclusion":"skipped"}]'; echo '[]' >"$FAKE/annotations.73"; check
expect "a skipped job has no log, and that is no gap" ends 0 DONE
for conclusion in failure cancelled timed_out; do
	scene; run_json ".jobs[1].conclusion = \"$conclusion\""; check
	expect "a job that ended with ${conclusion} in a run that succeeded (continue-on-error)" says 1 FAIL "'SVN Deploy' ended with: ${conclusion}"
	expect "... and that is the only item" only_fail
done

# ---- check: the fixed items ----------------------------------------------------------------------
echo "check, the fixed items:"
scene; run_json '.conclusion = "failure"'; check
expect "the run failed" says 1 FAIL 'conclusion: failure'
expect "... and that is the only item" only_fail
scene; run_json '.event = "push"'; check
expect "not a dispatch" says 1 FAIL 'event: push, not workflow_dispatch'
expect "... and that is the only item" only_fail
scene; run_json '.attempt = 2'; check
expect "a second attempt is noted" has 'NOTE    attempt 2: '
expect "... and judged as usual" ends 0 DONE
scene; echo "$TIP2" >"$FAKE/tip"; check --ref feat/split
expect "the branch has moved on" says 1 FAIL "ran ${SHA}, but the tip of feat/split is ${TIP2}"
expect "... and that is the only item" only_fail
scene; check --ref gone
expect "--ref names no branch: UNKNOWN" says 2 UNKNOWN 'there is no branch gone on GitHub'
expect "... and that is the only item" only_unknown

scene; drop 'was already published'; line 'SVN Deploy' 'Committed revision 3904929.' >>"$FAKE/log"; echo 3904929 >"$FAKE/revision"; check
expect "a real deploy: no already published line" says 1 FAIL "already published: 0 lines, not 1 (deploy.sh's VERSION: 1.0.5)"
expect "a real deploy: Committed revision" says 1 FAIL 'SVN was written to: Committed revision 3904929. (1 line(s))'
expect "a real deploy: the revision" says 1 FAIL 'the last changed revision of my-plugin is 3904929, it was 3904928'
expect "a real deploy: three items" ends 1 'FAIL (3 failed, 0 unknown)'
scene; drop 'was already published'; check
expect "no already published line" says 1 FAIL 'already published: 0 lines, not 1'
expect "... and that is the only item" only_fail
scene; published_line >>"$FAKE/log"; check
expect "two already published lines" says 1 FAIL 'already published: 2 lines, not 1'
scene; drop 'was already published'; source_line 'SVN Deploy' "$MARK Version 1.0.5 of plugin my-plugin was already published" >>"$FAKE/log"; check
expect "the printed source of a step is not deploy.sh's line" says 1 FAIL 'already published: 0 lines, not 1'
scene; line 'SVN Deploy' 'Committed revision 7.' >>"$FAKE/log"; check
expect "Committed revision next to already published" says 1 FAIL 'SVN was written to: Committed revision 7.'
expect "... and that is the only item" only_fail
scene; { source_line 'SVN Deploy' 'echo "Committed revision 1"'; line 'SVN Deploy' '##[group]Run grep "Committed revision" log'; } >>"$FAKE/log"; check
expect "Committed revision in the printed source is not one" ends 0 DONE
scene; echo 3904929 >"$FAKE/revision"; check
expect "the revision changed" says 1 FAIL 'the last changed revision of my-plugin is 3904929, it was 3904928'
expect "... and that is the only item" only_fail

scene; check --version 1.0.4
expect "--version: the run took another version" says 1 FAIL 'already published: version 1.0.5, not 1.0.4'
scene; drop 'was already published'; published_line 1.0.5 other >>"$FAKE/log"; check --slug my-plugin
expect "--slug: the run was for another plugin" says 1 FAIL 'already published: plugin other, not my-plugin'
scene; drop ' SLUG is '; check
expect "no slug to be had: the revision is UNKNOWN" says 2 UNKNOWN 'the log does not name one plugin; pass --slug'
scene; line 'Build ZIP' "$MARK SLUG is other" >>"$FAKE/log"; check
expect "two slugs in the log: the revision is UNKNOWN" says 2 UNKNOWN 'the log does not name one plugin; pass --slug'

for level in warning failure; do
	scene; printf '[{"annotation_level":"%s","message":"Node.js 20\\nis deprecated"}]\n' "$level" >"$FAKE/annotations.71"; check
	expect "an annotation of the level ${level}" says 1 FAIL "annotation (${level}) in 'Build ZIP': Node.js 20\\nis deprecated"
	expect "... and that is the only item" only_fail
done
scene; echo '[{"annotation_level":"notice","message":"hello"}]' >"$FAKE/annotations.72"; check
expect "a notice is printed" has_line "NOTE    annotation (notice) in 'SVN Deploy': hello"
expect "... and does not count" ends 0 DONE
scene; echo '[{"annotation_level":"notice","message":"a"}] [{"annotation_level":"warning","message":"b"}]' >"$FAKE/annotations.72"; check
expect "an annotation on the second page counts" says 1 FAIL "annotation (warning) in 'SVN Deploy': b"

# ---- check: what could not be read ---------------------------------------------------------------
echo "check, what could not be read:"
for how in fail partial empty; do
	scene; FAKE_TROUBLE="run $how" check
	expect "the run, ${how}: exit 2, nothing judged" refuses 'the run 4242 could not be read: '
	scene; FAKE_TROUBLE="ref $how" check --ref feat/split
	expect "the branch, ${how}: UNKNOWN" says 2 UNKNOWN 'the tip of feat/split could not be read'
	expect "... and that is the only item" only_unknown
	scene; FAKE_TROUBLE="annotations $how" check
	expect "the annotations, ${how}: UNKNOWN" says 2 UNKNOWN "the annotations of 'SVN Deploy' could not be read"
	expect "... and it is no unexpected failure" lacks 'unexpected failure'
	expect "... for both jobs, and nothing else" ends 2 'UNKNOWN (2 could not be judged)'
	scene; FAKE_TROUBLE="svn $how" check
	expect "svn info, ${how}: UNKNOWN" says 2 UNKNOWN 'the last changed revision of my-plugin could not be read'
	expect "... and that is the only item" only_unknown
done
for how in fail partial empty; do
	scene; FAKE_TROUBLE="log $how" check --slug my-plugin
	text='could not be read: fake: '
	[ "$how" != empty ] || text='is empty'
	expect "the logs, ${how}: UNKNOWN" says 2 UNKNOWN "the log of 'SVN Deploy' ${text}"
	expect "the logs, ${how}: the revision is checked all the same" has_line 'OK      the last changed revision of my-plugin is still 3904928'
	expect "the logs, ${how}: both jobs and the two items of the log" ends 2 'UNKNOWN (4 could not be judged)'
done
scene; echo 3904929 >"$FAKE/revision"; FAKE_TROUBLE="log fail" check --slug my-plugin
expect "no log, and the revision changed: FAIL goes before UNKNOWN" ends 1 'FAIL (1 failed, 4 unknown)'
scene; build_log >"$FAKE/log"; check --slug my-plugin --secrets-only-in 'SVN Deploy'
for text in 'no "already published" line, but' "the SVN credentials are not all in the env of these jobs (what is missing): 'SVN Deploy' (SVN_USERNAME, SVN_PASSWORD), but"; do
	expect "the deploy job without a log: UNKNOWN: ${text}" says 2 UNKNOWN "$text the log is not complete"
done
scene; deploy_log >"$FAKE/log"; check --secrets-only-in 'SVN Deploy' --forbid 'Build ZIP=nothing' --expect 'Build ZIP=x' --expect 'Build ZIP=Not Found' --same 'SHA-256: ([0-9a-f]{64})'
expect "a job without a log: UNKNOWN" says 2 UNKNOWN "the log of 'Build ZIP' could not be read: gh: Not Found (HTTP 404)"
for text in 'already published: version 1.0.5 of my-plugin, once, but' 'no "Committed revision" line, but' \
	"the SVN credentials are only in the env of 'SVN Deploy', but" "'Build ZIP' has no line for nothing, but" \
	"'Build ZIP' has no line for x, but" "'Build ZIP' has no line for Not Found, but" '1 job(s) have a line for SHA-256: ([0-9a-f]{64}), but'; do
	expect "a gap in the log: UNKNOWN: ${text}" says 2 UNKNOWN "$text the log is not complete"
done
TWICE='.jobs += [{"databaseId":73,"name":"Build ZIP","conclusion":"success"}]'
scene; run_json "$TWICE"; echo '[]' >"$FAKE/annotations.73"; check
expect "the log of one of two jobs of the same name is gone: UNKNOWN" says 2 UNKNOWN "the log of 'Build ZIP' could not be read"
scene; FAKE_OLD_GH=1 check "${ALL[@]}"
expect "a gh that does not know --allow-escape-sequences: DONE" ends 0 DONE
scene; run_json '.status = "in_progress" | .conclusion = null'; check
expect "a run that is not finished: exit 2" refuses 'the run 4242 is not finished (in_progress)'
scene; run_json '.jobs = []'; check
expect "a run without jobs: exit 2" refuses 'the run 4242 has no jobs'

# ---- check: the options --------------------------------------------------------------------------
echo "check, --secrets-only-in:"
for name in SVN_USERNAME SVN_PASSWORD; do
	scene; line 'Build ZIP' "  ${name}: ***" >>"$FAKE/log"; check --secrets-only-in 'SVN Deploy'
	expect "${name} in another job" says 1 FAIL "the SVN credentials are also in the env of 'Build ZIP'"
	expect "... and that is the only item" only_fail
done
scene; { line 'Build ZIP' '  SVN_USERNAME: ***'; line 'Build ZIP' '  SVN_PASSWORD: ***'; } >>"$FAKE/log"; check --secrets-only-in 'SVN Deploy' --secrets-only-in 'Build ZIP'
expect "both jobs are named" has_line "OK      the SVN credentials are only in the env of 'SVN Deploy', 'Build ZIP'"
scene; drop 'SVN_USERNAME: '; drop 'SVN_PASSWORD: '; check --secrets-only-in 'SVN Deploy'
expect "no job has them" says 1 FAIL "the SVN credentials are not all in the env of these jobs (what is missing): 'SVN Deploy' (SVN_USERNAME, SVN_PASSWORD)"
for name in SVN_USERNAME SVN_PASSWORD; do
	scene; drop "${name}: "; check --secrets-only-in 'SVN Deploy'
	expect "${name} is missing, the other is there" says 1 FAIL "(what is missing): 'SVN Deploy' (${name})"
	expect "... and that is the only item" only_fail
done
scene; line 'Build ZIP' 'the log says SVN_PASSWORD: ***' >>"$FAKE/log"; check --secrets-only-in 'SVN Deploy'
expect "the name in other text is no env line" ends 0 DONE
# Twelve jobs, so that the number of one is in the number of another (1 and 11).
TWELVE='.jobs += [range(73; 83) | {databaseId: ., name: "job \(.)", conclusion: "success"}]'
scene; run_json "$TWELVE"
for id in 73 74 75 76 77 78 79 80 81 82; do line "job $id" hello >>"$FAKE/log"; echo '[]' >"$FAKE/annotations.$id"; done
{ line 'job 82' '  SVN_USERNAME: ***'; line 'job 82' '  SVN_PASSWORD: ***'; } >>"$FAKE/log"; drop 'SVN Deploy'$'\t2026-12-21T21:13:20.1165289Z   SVN_'; check --secrets-only-in 'job 82'
expect "the twelfth job has them, and the second does not" ends 0 DONE
scene; check --secrets-only-in 'svn deploy'
expect "no such job: UNKNOWN" says 2 UNKNOWN "--secrets-only-in: the run has no job 'svn deploy' (its jobs: 'Build ZIP', 'SVN Deploy')"

echo "check, --forbid:"
scene; line 'SVN Deploy' '##[group]Run npm ci' >>"$FAKE/log"; check --forbid 'SVN Deploy=npm ci|setup-node'
expect "a step that must not be there" says 1 FAIL "'SVN Deploy' has a line for npm ci|setup-node: ##[group]Run npm ci"
expect "... and that is the only item" only_fail
scene; source_line 'SVN Deploy' 'npm ci' >>"$FAKE/log"; check --forbid 'SVN Deploy=^npm ci$'
expect "a command on a later line of a script (seen only in the printed source)" says 1 FAIL "'SVN Deploy' has a line for ^npm ci\$: npm ci"
scene; check --forbid 'Deploy=x'
expect "no such job: UNKNOWN, not OK" says 2 UNKNOWN "--forbid: the run has no job for 'Deploy=x'"
scene; run_json '.jobs += [{"databaseId":73,"name":"Notify","conclusion":"skipped"}]'; echo '[]' >"$FAKE/annotations.73"; check --forbid 'Notify=x'
expect "a skipped job: FAIL, not OK" says 1 FAIL "--forbid: 'Notify' was skipped"
scene; check --forbid 'SVN Deploy=abc' --forbid 'Build ZIP=npm ci' --forbid 'SVN Deploy=def'
expect "given three times, the second counts" only_fail

scene; { line 'SVN Deploy' "$(printf '%070000d' 0)"; line 'SVN Deploy' '##[group]Run npm ci'; } >>"$FAKE/log"; check --forbid 'SVN Deploy=npm ci'
expect "what comes after a line of 70,000 characters is read" says 1 FAIL "'SVN Deploy' has a line for npm ci"
scene; line 'SVN Deploy' 'grep ^[[:space:]]*x' >>"$FAKE/log"; check --forbid 'SVN Deploy=space'
expect "^[ as text is no escape sequence" says 1 FAIL "'SVN Deploy' has a line for space: grep ^[[:space:]]*x"
SKIPPED_TWIN='.jobs = [{"databaseId":70,"name":"Build ZIP","conclusion":"skipped"}] + .jobs'
scene; run_json "$SKIPPED_TWIN"; echo '[]' >"$FAKE/annotations.70"; check --forbid 'Build ZIP=nothing'
expect "a skipped job next to one of the same name that ran" ends 0 DONE

echo "check, --expect:"
scene; drop package-manager-cache; line 'Build ZIP' '  package-manager-cache: true' >>"$FAKE/log"; check --expect 'Build ZIP=package-manager-cache: false'
expect "the line is not there" says 1 FAIL "'Build ZIP' has no line for package-manager-cache: false"
expect "... and that is the only item" only_fail
scene; check --expect 'SVN Deploy=package-manager-cache: false'
expect "the line is in another job" says 1 FAIL "'SVN Deploy' has no line for package-manager-cache: false"
scene; source_line 'Build ZIP' 'echo "all good"' >>"$FAKE/log"; check --expect 'Build ZIP=all good'
expect "only in the printed source: not output" says 1 FAIL "'Build ZIP' has no line for all good"
scene; check --expect 'Build ZIP=^##\[group\]Run npm ci$'
expect "a line without its time stamp" ends 0 DONE
scene; check --expect 'Build ZIP=^Current runner version'
expect "the first line of a log, without the BOM and the time stamp" ends 0 DONE
scene; line 'Build ZIP' $'fetching 50%\rfetched all' >>"$FAKE/log"; check --expect 'Build ZIP=^fetched all$' --expect 'Build ZIP=^fetching 50%$'
expect "a carriage return ends a line" ends 0 DONE
scene; line 'Build ZIP' "${ESC}[32mpassed${ESC}[0m" >>"$FAKE/log"; check --expect 'Build ZIP=^passed$'
expect "colours are taken out" ends 0 DONE
scene; printf 'Build ZIP\tno time stamp\twith a tab\n' >>"$FAKE/log"; check --expect $'Build ZIP=^no time stamp\twith a tab$'
expect "a line with a tab and without a time stamp is kept whole" ends 0 DONE
MATRIX='.jobs = [{"databaseId":71,"name":"test","conclusion":"success"},{"databaseId":72,"name":"test (php=8.1)","conclusion":"success"}]'
scene; run_json "$MATRIX"; { line test short; line 'test (php=8.1)' long; published_line | sed 's/^SVN Deploy/test/'; } >"$FAKE/log"
check --slug my-plugin --expect 'test (php=8.1)=^long$' --expect 'test=^short$' --forbid 'test=^long$'
expect "a job with = in its name" ends 0 DONE
NESTED='.jobs = [{"databaseId":71,"name":"test","conclusion":"success"},{"databaseId":72,"name":"test=a","conclusion":"success"}]'
scene; run_json "$NESTED"; { line test short; line 'test=a' long; published_line | sed 's/^SVN Deploy/test/'; } >"$FAKE/log"
check --slug my-plugin --expect 'test=a=^long$'
expect "a job whose name starts with another's and =: the longer name" ends 0 DONE
scene; check --expect 'Nope=x'
expect "no such job: UNKNOWN" says 2 UNKNOWN "--expect: the run has no job for 'Nope=x'"

echo "check, --same:"
SAME='SHA-256: ([0-9a-f]{64})'
scene; drop "SHA-256: $ZIP1"; line 'Build ZIP' "z SHA-256: $ZIP1" >>"$FAKE/log"; line 'SVN Deploy' "z SHA-256: $ZIP2" >>"$FAKE/log"; check --same "$SAME"
expect "two values" says 1 FAIL "not the same for ${SAME}: 'Build ZIP' ${ZIP1}, 'SVN Deploy' ${ZIP2}"
expect "... and that is the only item" only_fail
scene; line 'SVN Deploy' "z SHA-256: $ZIP2" >>"$FAKE/log"; check --same "$SAME"
expect "a second value in one job" says 1 FAIL "not the same for ${SAME}"
scene; check --same 'package-manager-cache: (.*)'
expect "only one job has the line: nothing was compared" says 1 FAIL '1 job(s) have a line for package-manager-cache: (.*): nothing was compared'
scene; check --same 'no such (line)'
expect "no job has the line: nothing was compared" says 1 FAIL '0 job(s) have a line for no such (line): nothing was compared'
scene; line 'Build ZIP' 'commit=' >>"$FAKE/log"; line 'SVN Deploy' 'commit=' >>"$FAKE/log"; check --same 'commit=(.*)'
expect "the value is empty in both: not the same" says 1 FAIL "not the same for commit=(.*): 'Build ZIP' (empty)"
scene; { source_line 'Build ZIP' 'echo total 5'; source_line 'SVN Deploy' 'echo total 5'; } >>"$FAKE/log"; check --same 'total ([0-9]+)'
expect "the printed source does not count" says 1 FAIL '0 job(s) have a line for total ([0-9]+)'

# ---- text that is not ASCII ----------------------------------------------------------------------
# A UTF-8 locale in which bash matches one Japanese character with one dot.
echo "check, text that is not ASCII:"
if [ -n "$UTF8" ]; then
	scene; { line 'Build ZIP' $'\xe6\x97\xa5'; line 'Build ZIP' $'caf\xe9 ready'; } >>"$FAKE/log"
	LC_ALL=$UTF8 check --expect $'Build ZIP=^.$' --expect 'Build ZIP=^caf. ready$'
	expect "a pattern matches by character, next to a byte that is not UTF-8" ends 0 DONE
else
	echo "  skip - no UTF-8 locale here"
fi
scene; line 'Build ZIP' $'caf\xe9 ready' >>"$FAKE/log"; LC_ALL=C check "${ALL[@]}"
expect "in the C locale: DONE" ends 0 DONE

# ---- a tool that fails -----------------------------------------------------------------------------
echo "awk fails:"
mkdir "$W/awk"
cat >"$W/awk/awk" <<EOS
#!/usr/bin/env bash
case " \$* " in *" \$FAKE_AWK "*) exit 1 ;; esac
exec "$(command -v awk)" "\$@"
EOS
chmod +x "$W/awk/awk"
for fact in kind=permissions key=url kind=published kind=committed; do
	scene; FAKE_AWK=$fact PATH="$W/awk:$PATH" check
	expect "${fact}: exit 2, not a run without it" refuses_late
done

# ---- a closed output --------------------------------------------------------------------------------
echo "the output is closed:"
scene; split_log; RC=0; OUT=$(PATH="$W/bin:$PATH" "$BASH" "$SCRIPT" check 4242 --rev 3904928 2>&1 >&- </dev/null) || RC=$?
expect "exit 2, which is no verdict" test "$RC" -eq 2

# ---- usage ---------------------------------------------------------------------------------------
echo "usage:"
scene; run
expect "no command" refuses_usage
scene; run check
expect "check without a run" refuses_usage
scene; check --verbose x
expect "an unknown option" refuses_usage
scene; run check 4242
expect "--rev is required" refuses '--rev takes the number'
for rev in '' abc 12x; do
	scene; run check 4242 --rev "$rev"
	expect "--rev '$rev' is refused" refuses '--rev '
done
scene; run check https://github.com/o/r/actions/runs/4242 --rev 1
expect "a URL is not a run id" refuses 'not a run id'
scene; check --slug my/plugin
expect "--slug is checked" refuses 'not a plugin slug'
scene; check --version 1/0
expect "--version is checked" refuses 'not a version'
scene; check --expect
expect "an option without its value" refuses '--expect needs a value'
for option in --forbid --expect; do
	for value in 'Build ZIP' '=x' 'Build ZIP='; do
		scene; check "$option" "$value"
		expect "${option} '${value}' is refused" refuses "$option takes 'JOB=ERE'"
	done
	scene; check "$option" 'Build ZIP=a('
	expect "${option}: a broken pattern stops before any item" refuses "$option: not a valid extended regular expression: a("
	expect "... and bash adds no line of its own" test "$(wc -l <<<"$OUT")" -eq 1
	scene; check "$option" 'Build ZIP=x*'
	expect "${option}: a pattern for an empty line is refused" refuses "$option: the pattern matches an empty line"
done
scene; check --same 'x('
expect "--same: a broken pattern" refuses '--same: not a valid extended regular expression'
scene; check --same 'SHA-256: [0-9a-f]+'
expect "--same without a group" refuses '--same takes a pattern with one group, this one has 0'
scene; check --same '(a|b): (c)?x'
expect "--same with two groups" refuses '--same takes a pattern with one group, this one has 2'
expect "no work directory is left by any scenario" test -z "$(ls -A "$W/tmp")"

echo
echo "passed: ${PASS}, failed: ${FAIL}"
[ "$FAIL" -eq 0 ]
