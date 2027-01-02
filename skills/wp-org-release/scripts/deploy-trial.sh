#!/usr/bin/env bash
# deploy-trial.sh — check a trial run of a workflow that deploys to WordPress.org with
# 10up/action-wordpress-plugin-deploy. See ../SKILL.md ("Trial-run a changed deploy workflow").
#
# The action's deploy.sh stops before `svn commit` when tags/<version>/ is already in SVN, so a dispatch
# with a published version runs the workflow to its last step and publishes nothing. This script checks
# the two sides of that run. It only reads: it starts no workflow and writes nothing to SVN or GitHub.
#
#   deploy-trial.sh pre <slug> <version>
#   deploy-trial.sh check <run-id> --rev N [--slug SLUG] [--version VERSION] [--ref BRANCH]
#                         [--secrets-only-in JOB]... [--forbid 'JOB=ERE']... [--expect 'JOB=ERE']...
#                         [--same ERE]...
#
# pre: right before the run. tags/<version>/ must answer 200; a 404 means that the run WOULD PUBLISH the
#   version (exit 1, no REV= line). Prints trunk's Stable tag, and REV=<n>, the last changed revision of
#   the plugin's SVN directory, for check --rev.
#
# check: after the run, in the repository of the workflow (or with GH_REPO=OWNER/REPO). One line per item:
#   - the run was started by workflow_dispatch and succeeded, and so did each job that was not skipped;
#     with --ref, it ran that branch's tip
#   - each job's GITHUB_TOKEN permissions (printed, not judged)
#   - deploy.sh's "already published" line is there exactly once (with --version / --slug: for those),
#     and no "Committed revision" line is
#   - no job has an annotation of the level warning or failure
#   - the last changed revision is still --rev (the slug comes from --slug, or from deploy.sh's "SLUG is")
#   --secrets-only-in JOB: the env lines of SVN_USERNAME and SVN_PASSWORD are both in the log of JOB, and
#     neither is in that of another job (give it once per job that has them). Credentials under other names are not seen.
#   --forbid 'JOB=ERE': no line of JOB's log matches. The source of `run:` steps, which the runner prints
#     before running it, counts here: a command on a later line of a script is seen nowhere else.
#   --expect 'JOB=ERE': a line of JOB's log matches. The printed source does not count: it is not output.
#     The "##[group]Run ..." headings do.
#   --same ERE: ERE has one group, and its value is the same on every line that matches (printed source
#     left out), in two jobs or more.
#   The patterns are matched line by line by bash's [[ =~ ]], without the time stamp and the colours; a
#   carriage return ends a line too (progress output). One that matches an empty line is refused (--expect
#   would always hold). The names of steps are not in the log, only their headings. Jobs of the same name
#   are read as one. Of a run that was re-run, only the last attempt is read.
#   The log comes from the API, job by job. `gh run view --log` does not do: gh 2.102 prints the escape
#   sequences that mark the source of a step as other characters, and drops the rest of a job's log after a
#   line of more than 64 KB, with exit status 0.
#
# Each item is OK, FAIL or UNKNOWN (it could not be judged: no log, no such job or branch, GitHub or SVN
# did not answer), and the last line is DONE, FAIL or UNKNOWN.
# Exit: 0 DONE (pre: published already) / 1 an item FAILed (pre: the version would be published) /
#       2 nothing FAILed but something is UNKNOWN, a usage error, or an unexpected failure.
set -Eeuo pipefail

SELF_NAME=deploy-trial
SVN_ROOT=https://plugins.svn.wordpress.org
WORK=

cleanup() {
	[ "$BASH_SUBSHELL" -ne 0 ] || [ -z "$WORK" ] || rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 2' INT TERM HUP PIPE
# In a $(...) the trap only ends the subshell: the command it is part of decides (bash 3.2 runs the trap
# there even when that command handles the failure).
trap '[ "$BASH_SUBSHELL" -ne 0 ] || echo "${SELF_NAME}: unexpected failure (line ${LINENO})" >&2; exit 2' ERR

usage() {
	cat >&2 <<'USAGE'
usage: deploy-trial.sh pre <slug> <version>
       deploy-trial.sh check <run-id> --rev N [--slug SLUG] [--version VERSION] [--ref BRANCH]
                             [--secrets-only-in JOB]... [--forbid 'JOB=ERE']... [--expect 'JOB=ERE']...
                             [--same ERE]...
USAGE
	exit 2
}
die() {
	echo "${SELF_NAME}: $*" >&2
	exit 2
}

FAILS=0
UNKNOWNS=0
say() { printf '%-7s %s\n' "$1" "$2"; }
ok() { say OK "$1"; }
fail() {
	FAILS=$((FAILS + 1))
	say FAIL "$1"
}
unknown() {
	UNKNOWNS=$((UNKNOWNS + 1))
	say UNKNOWN "$1"
}

# True when $1 is a name of ASCII letters, digits and the characters in $2, and starts with a letter or a
# digit. It goes into a URL: an empty version would ask for tags/ itself, which always answers 200. (tr and
# not a pattern: in a UTF-8 locale [a-z] may match other letters. The x keeps a trailing line break.)
plain_name() {
	local rest first
	first=$(printf '%s' "${1:0:1}" | LC_ALL=C tr -d 'A-Za-z0-9')
	rest=$(
		printf '%s' "$1" | LC_ALL=C tr -d "A-Za-z0-9$2"
		echo x
	)
	[ -n "$1" ] && [ -z "$first" ] && [ "$rest" = x ]
}
need_slug() { plain_name "$1" '_-' || die "not a plugin slug: '$1' (letters, digits, '-', '_')"; }
need_version() { plain_name "$1" '._-' || die "not a version: '$1' (letters, digits, '.', '-', '_'; as in tags/)"; }

# The first line of a file, for a message.
first_line() { LC_ALL=C sed -n '1p' "$1"; }

# The status code of a GET, in CODE; the body goes to $2. No redirect is followed. Fails when curl does.
# -q: no ~/.curlrc, whose options (-L, -f) would change the answer.
CODE=
http_get() {
	CODE=
	CODE=$(curl -q -sS --max-time 60 -o "$2" -w '%{http_code}' "$1" 2>"$WORK/err" </dev/null) || return 1
	[[ $CODE =~ ^[0-9][0-9][0-9]$ ]]
}

# The last changed revision of the plugin's directory, in REVISION.
REVISION=
last_changed() {
	REVISION=
	REVISION=$(svn info --non-interactive --show-item last-changed-revision "$SVN_ROOT/$1/" 2>"$WORK/err" </dev/null) || return 1
	REVISION=${REVISION//[[:space:]]/}
	[[ $REVISION =~ ^[0-9]+$ ]]
}

need_tools() {
	local tool
	for tool in "$@"; do
		command -v "$tool" >/dev/null 2>&1 || die "${tool} is required"
	done
	WORK=$(mktemp -d)
}

# ---- pre -----------------------------------------------------------------------------------------
cmd_pre() {
	[ $# -eq 2 ] || usage
	local slug=$1 version=$2 stable
	need_slug "$slug"
	need_version "$version"
	need_tools curl svn

	http_get "$SVN_ROOT/$slug/tags/$version/" "$WORK/tag" ||
		die "could not ask SVN for tags/${version}/: $(first_line "$WORK/err")"
	case "$CODE" in
		200) ok "tags/${version}/ is in SVN: deploy.sh stops before svn commit" ;;
		404)
			fail "tags/${version}/ is not in SVN (HTTP 404): a run with this version WOULD PUBLISH it"
			echo "${SELF_NAME}: do not start the run; take a version that ${SVN_ROOT}/${slug}/tags/ lists" >&2
			exit 1
			;;
		*) die "SVN answered HTTP ${CODE} for tags/${version}/; whether it is published is not known" ;;
	esac

	# The header as WordPress.org reads it: any case, the first one counts. [[:space:]] takes a CR as well.
	stable=
	if http_get "$SVN_ROOT/$slug/trunk/readme.txt" "$WORK/readme" && [ "$CODE" = 200 ]; then
		stable=$(LC_ALL=C sed -n -e '/^[^[:alnum:]]*[Ss][Tt][Aa][Bb][Ll][Ee] [Tt][Aa][Gg][[:space:]]*:/{' \
			-e 's/^[^:]*:[[:space:]]*//' -e 's/[[:space:]]*$//' -e p -e q -e '}' "$WORK/readme")
	fi
	if [ -z "$stable" ]; then
		say NOTE "trunk's Stable tag could not be read (${SVN_ROOT}/${slug}/trunk/readme.txt)"
	elif [ "$stable" = "$version" ]; then
		say INFO "trunk's Stable tag: ${stable}"
	else
		say NOTE "trunk's Stable tag is ${stable}, not ${version}: with the latest version, trunk would stay the same even if the run went too far"
	fi

	last_changed "$slug" || die "could not read the last changed revision of ${slug}: $(first_line "$WORK/err")"
	say INFO "after the run: check <run-id> --rev ${REVISION} --slug ${slug} --version ${version}"
	echo "REV=${REVISION}"
}

# ---- check ---------------------------------------------------------------------------------------
# Reads run.json, and with "log" each job's raw.<job id>. Writes to WORK:
#   run        one "name<TAB>value" line per field
#   jobs       "index<TAB>job id<TAB>conclusion<TAB>name"; jobs of the same name share the first's index
#   log.<i>    the job's log without time stamps and colours, "S" (source of a run: step) or "O" first
#   facts      what the fixed items look for
# The bytes are made valid UTF-8, so that bash matches the patterns by character. A BOM starts the log, in
# front of the first time stamp.
# shellcheck disable=SC2016  # Python, not shell
READ_RUN='
import json, os, re, sys

work, with_log = sys.argv[1], sys.argv[2] == "log"
with open(work + "/run.json", encoding="utf-8") as fh:
    run = json.load(fh)


def clean(value):
    return " ".join(str(value).split()) or "-"


jobs = run["jobs"]
index = {}
for i, job in enumerate(jobs):
    index.setdefault(job["name"], i)

if not with_log:
    with open(work + "/run", "w", encoding="utf-8") as fh:
        for key in ("status", "conclusion", "event", "headSha", "headBranch", "attempt", "url"):
            fh.write("%s\t%s\n" % (key, clean(run[key])))
    with open(work + "/jobs", "w", encoding="utf-8") as fh:
        for i, job in enumerate(jobs):
            fh.write("%d\t%d\t%s\t%s\n" % (index[job["name"]], job["databaseId"], clean(job["conclusion"]), job["name"]))
    sys.exit(0)

STAMP = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z ?")
CSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
PUBLISHED = re.compile("\u2139\ufe0e Version (.+) of plugin (.+) was already published")
VALUE = re.compile("\u2139\ufe0e (SLUG|VERSION) is (.+)")
COMMITTED = re.compile(r"Committed revision \d")
SECRET = re.compile(r"\s+(SVN_(?:USERNAME|PASSWORD)):")

logs = {i: [] for i in index.values()}
facts = []
permissions = {}
for job in jobs:
    i = index[job["name"]]
    raw = "%s/raw.%d" % (work, job["databaseId"])
    if not os.path.exists(raw):
        continue
    with open(raw, "rb") as fh:
        text = fh.read().decode("utf-8", "replace").lstrip("\ufeff")
    reading = False
    for line in text.split("\n"):
        line = STAMP.sub("", line, count=1) if STAMP.match(line) else line
        source = line.startswith("\x1b[36;1m")
        for part in CSI.sub("", line).split("\r"):
            if not part:
                continue
            logs[i].append(("S" if source else "O") + part)
            if source:
                continue
            if part == "##[group]GITHUB_TOKEN Permissions":
                permissions[i] = []
                reading = True
            elif part.startswith("##["):
                reading = False
            elif reading:
                permissions[i].append(part.strip())
            found = PUBLISHED.fullmatch(part)
            if found:
                facts.append(("published", clean(found.group(1)), clean(found.group(2))))
            found = VALUE.fullmatch(part)
            if found:
                facts.append((found.group(1), clean(found.group(2)), "-"))
            if COMMITTED.search(part):
                facts.append(("committed", str(i), clean(part)))
            found = SECRET.match(part)
            if found:
                facts.append((found.group(1), str(i), "-"))
for i, lines in logs.items():
    with open("%s/log.%d" % (work, i), "w", encoding="utf-8") as fh:
        fh.write("".join(entry + "\n" for entry in lines))
    if i in permissions:
        facts.append(("permissions", str(i), ", ".join(permissions[i]) or "none"))
with open(work + "/facts", "w", encoding="utf-8") as fh:
    fh.write("".join("\t".join(fact) + "\n" for fact in facts))
'
read_run() { python3 -I -c "$READ_RUN" "$WORK" "$1" </dev/null 2>"$WORK/err"; }

run_field() { LC_ALL=C awk -F '\t' -v key="$1" '$1 == key { print $2 }' "$WORK/run"; }
# The second (or third) column of the facts of one kind.
facts_of() { LC_ALL=C awk -F '\t' -v kind="$1" -v col="${2:-2}" '$1 == kind { print $col }' "$WORK/facts"; }
count_lines() { if [ -z "$1" ]; then echo 0; else LC_ALL=C awk 'END { print NR }' <<<"$1"; fi; }

# The jobs, one entry per name.
JOB_INDEX=()
JOB_NAME=()
JOB_SKIPPED=()
JOB_LIST=
load_jobs() {
	local i id conclusion name n
	while IFS=$'\t' read -r i id conclusion name; do
		for n in ${JOB_INDEX[@]+"${!JOB_INDEX[@]}"}; do
			if [ "${JOB_INDEX[$n]}" = "$i" ]; then
				[ "$conclusion" = skipped ] || JOB_SKIPPED[n]=0
				continue 2
			fi
		done
		JOB_INDEX+=("$i")
		JOB_NAME+=("$name")
		if [ "$conclusion" = skipped ]; then JOB_SKIPPED+=(1); else JOB_SKIPPED+=(0); fi
		JOB_LIST="${JOB_LIST:+${JOB_LIST}, }'${name}'"
	done <"$WORK/jobs"
}
name_of() {
	local n
	for n in "${!JOB_INDEX[@]}"; do
		[ "${JOB_INDEX[$n]}" != "$1" ] || printf '%s' "${JOB_NAME[$n]}"
	done
}

# Splits JOB=ERE of the option $1 into FOUND (an entry of JOB_NAME, or empty when the run has no such job)
# and ERE. A job's name may hold "=" itself (a matrix job), so the longest name that fits is taken.
FOUND=
ERE=
split_spec() {
	local n
	FOUND=
	ERE=${2#*=}
	for n in "${!JOB_NAME[@]}"; do
		case "$2" in
			"${JOB_NAME[$n]}="*)
				if [ -z "$FOUND" ] || [ "${#JOB_NAME[$n]}" -gt "${#JOB_NAME[$FOUND]}" ]; then
					FOUND=$n
					ERE=${2#"${JOB_NAME[$n]}="}
				fi
				;;
		esac
	done
	need_ere "$1" "$ERE"
}
# bash 5 prints an error of its own for a broken pattern.
matches_empty() { [[ "" =~ $1 ]]; } 2>/dev/null
need_ere() {
	local rc=0
	[ -n "$2" ] || die "$1: the pattern is empty"
	matches_empty "$2" || rc=$?
	[ "$rc" -ne 2 ] || die "$1: not a valid extended regular expression: $2"
	[ "$rc" -ne 0 ] || die "$1: the pattern matches an empty line, so it says nothing: $2"
}
# The number of groups of a pattern: "^$|" in front makes it match the empty string, and bash sets one
# entry of BASH_REMATCH per group, matched or not.
groups_of() {
	local re="^\$|$1"
	[[ "" =~ $re ]]
	echo $((${#BASH_REMATCH[@]} - 1))
}

# The first line of a job's log that matches, in MATCH. $3 = source: the printed source counts too.
MATCH=
find_line() {
	local line
	MATCH=
	while IFS= read -r line; do
		[ "$3" = source ] || [ "${line:0:1}" = O ] || continue
		if [[ ${line:1} =~ $2 ]]; then
			MATCH=${line:1}
			return 0
		fi
	done <"$WORK/log.$1"
	return 1
}

LOG_COMPLETE=0
# An item that holds as far as the log was read.
ok_in_log() {
	if [ "$LOG_COMPLETE" = 1 ]; then ok "$1"; else unknown "$1, but the log is not complete"; fi
}

check_run() {
	local url event conclusion sha branch attempt tip
	url=$(run_field url)
	say INFO "$url"
	conclusion=$(run_field conclusion)
	if [ "$conclusion" = success ]; then ok "conclusion: success"; else fail "conclusion: ${conclusion}"; fi
	event=$(run_field event)
	if [ "$event" = workflow_dispatch ]; then ok "event: workflow_dispatch"; else fail "event: ${event}, not workflow_dispatch"; fi
	attempt=$(run_field attempt)
	[ "$attempt" = 1 ] || say NOTE "attempt ${attempt}: the log and the annotations of earlier attempts are not read"
	sha=$(run_field headSha)
	branch=$(run_field headBranch)
	if [ -z "$REF" ]; then
		say INFO "ran ${sha} (${branch})"
		return 0
	fi
	# shellcheck disable=SC2016  # GraphQL variables
	if ! tip=$(gh api graphql -F owner='{owner}' -F name='{repo}' -f ref="refs/heads/$REF" \
		-f query='query($owner: String!, $name: String!, $ref: String!) { repository(owner: $owner, name: $name) { ref(qualifiedName: $ref) { target { oid } } } }' \
		--jq '.data.repository.ref.target.oid // "none"' 2>"$WORK/err" </dev/null); then
		unknown "the tip of ${REF} could not be read: $(first_line "$WORK/err")"
	elif [ "$tip" = none ]; then
		unknown "there is no branch ${REF} on GitHub (the run has ${sha}, ${branch})"
	elif ! [[ $tip =~ ^[0-9a-f]+$ ]]; then
		unknown "the tip of ${REF} could not be read"
	elif [ "$tip" = "$sha" ]; then
		ok "ran the tip of ${REF}: ${sha}"
	else
		fail "ran ${sha}, but the tip of ${REF} is ${tip}: the trial is of another commit"
	fi
}

check_annotations() {
	local id i conclusion name rows pages level message bad=0 unread=0
	while IFS=$'\t' read -r i id conclusion name; do
		# A "page" line tells a job without annotations from an answer that did not come.
		if ! rows=$(gh api --paginate "repos/{owner}/{repo}/check-runs/${id}/annotations" \
			--jq '"page", (.[] | [.annotation_level, .message] | @tsv)' 2>"$WORK/err" </dev/null); then
			unknown "the annotations of '${name}' could not be read: $(first_line "$WORK/err")"
			unread=1
			continue
		fi
		pages=0
		while IFS=$'\t' read -r level message; do
			case "$level" in
				page) pages=$((pages + 1)) ;;
				'') ;;
				warning | failure)
					fail "annotation (${level}) in '${name}': ${message}"
					bad=1
					;;
				*) say NOTE "annotation (${level}) in '${name}': ${message}" ;;
			esac
		done <<<"$rows"
		if [ "$pages" -eq 0 ]; then
			unknown "the annotations of '${name}' could not be read: no answer"
			unread=1
		fi
	done <"$WORK/jobs"
	[ "$bad" = 1 ] || [ "$unread" = 1 ] || ok "no annotation (warning, failure) in any job"
}

# The log of the job $1. gh 2.97 and later refuse a log with escape sequences without the option; older ones
# do not know it.
job_log() {
	local path="repos/{owner}/{repo}/actions/jobs/$1/logs"
	gh api --allow-escape-sequences "$path" >"$WORK/raw.$1" 2>"$WORK/err" </dev/null && return 0
	LC_ALL=C grep -q '^unknown flag: --allow-escape-sequences' "$WORK/err" || return 1
	gh api "$path" >"$WORK/raw.$1" 2>"$WORK/err" </dev/null
}
# Fetches and reads the logs. Fails when they cannot be read at all.
load_log() {
	local i id conclusion name
	LOG_COMPLETE=1
	while IFS=$'\t' read -r i id conclusion name; do
		case "$conclusion" in
			skipped) continue ;; # it has no log
			success) ;;
			*) fail "'${name}' ended with: ${conclusion}" ;; # the run can succeed all the same (continue-on-error)
		esac
		if ! job_log "$id"; then
			unknown "the log of '${name}' could not be read: $(first_line "$WORK/err")"
			rm -f "$WORK/raw.$id" # part of it, or the error itself
			LOG_COMPLETE=0
		elif [ ! -s "$WORK/raw.$id" ]; then
			unknown "the log of '${name}' is empty"
			LOG_COMPLETE=0
		fi
	done <"$WORK/jobs"
	if ! read_run log; then
		unknown "the log could not be read: $(LC_ALL=C sed -n '$p' "$WORK/err")"
		return 1
	fi
}

check_log() {
	local i text lines n slug version committed permissions
	permissions=$(facts_of permissions) # not in the <<<, where a failure would go unseen
	while IFS= read -r i; do
		[ -n "$i" ] || continue
		text=$(LC_ALL=C awk -F '\t' -v i="$i" '$1 == "permissions" && $2 == i { print $3 }' "$WORK/facts")
		say INFO "GITHUB_TOKEN permissions of '$(name_of "$i")': ${text}"
	done <<<"$permissions"

	lines=$(facts_of published)
	n=$(count_lines "$lines")
	if [ "$n" -eq 1 ]; then
		version=$lines
		slug=$(facts_of published 3)
		if [ -n "$VERSION" ] && [ "$version" != "$VERSION" ]; then
			fail "already published: version ${version}, not ${VERSION}: the run took another version than pre checked"
		elif [ -n "$SLUG" ] && [ "$slug" != "$SLUG" ]; then
			fail "already published: plugin ${slug}, not ${SLUG}"
		else
			ok_in_log "already published: version ${version} of ${slug}, once"
		fi
	elif [ "$n" -eq 0 ] && [ "$LOG_COMPLETE" = 0 ]; then
		unknown "no \"already published\" line, but the log is not complete"
	else
		version=$(facts_of VERSION)
		fail "already published: ${n} lines, not 1 (deploy.sh's VERSION: ${version:-not in the log})"
	fi

	committed=$(facts_of committed 3)
	if [ -z "$committed" ]; then
		ok_in_log "no \"Committed revision\" line"
	else
		fail "SVN was written to: $(LC_ALL=C sed -n '1p' <<<"$committed") ($(count_lines "$committed") line(s))"
	fi
}

check_revision() {
	local slug=$SLUG
	if [ -z "$slug" ] && [ -f "$WORK/facts" ]; then
		slug=$(facts_of SLUG | LC_ALL=C sort -u)
	fi
	if [ -z "$slug" ] || ! plain_name "$slug" '_-'; then
		unknown "the SVN revision: the log does not name one plugin; pass --slug"
	elif ! last_changed "$slug"; then
		unknown "the last changed revision of ${slug} could not be read: $(first_line "$WORK/err")"
	elif [ "$REVISION" = "$REV" ]; then
		ok "the last changed revision of ${slug} is still ${REV}"
	else
		fail "the last changed revision of ${slug} is ${REVISION}, it was ${REV}: something was committed since pre"
	fi
}

check_secrets() {
	local spec n job with='' without='' named='' allowed users passwords missing
	users=$(facts_of SVN_USERNAME)
	passwords=$(facts_of SVN_PASSWORD)
	[ "${#SECRETS[@]}" -gt 0 ] || return 0
	for spec in "${SECRETS[@]}"; do
		allowed=0
		for job in "${JOB_NAME[@]}"; do
			[ "$job" != "$spec" ] || allowed=1
		done
		if [ "$allowed" = 0 ]; then
			unknown "--secrets-only-in: the run has no job '${spec}' (its jobs: ${JOB_LIST})"
			return 0
		fi
		named="${named:+${named}, }'${spec}'"
	done
	for n in "${!JOB_NAME[@]}"; do
		job=${JOB_NAME[$n]}
		allowed=0
		for spec in "${SECRETS[@]}"; do
			[ "$spec" != "$job" ] || allowed=1
		done
		missing=
		grep -qxF -- "${JOB_INDEX[$n]}" <<<"$users" || missing=SVN_USERNAME
		grep -qxF -- "${JOB_INDEX[$n]}" <<<"$passwords" || missing="${missing:+${missing}, }SVN_PASSWORD"
		if [ "$allowed" = 1 ]; then
			[ -z "$missing" ] || without="${without:+${without}, }'${job}' (${missing})"
		elif [ "$missing" != 'SVN_USERNAME, SVN_PASSWORD' ]; then
			with="${with:+${with}, }'${job}'"
		fi
	done
	[ -z "$with" ] || fail "the SVN credentials are also in the env of ${with}"
	if [ -n "$without" ] && [ "$LOG_COMPLETE" = 0 ]; then
		unknown "the SVN credentials are not all in the env of these jobs (what is missing): ${without}, but the log is not complete"
	elif [ -n "$without" ]; then
		fail "the SVN credentials are not all in the env of these jobs (what is missing): ${without}"
	fi
	[ -n "$with$without" ] || ok_in_log "the SVN credentials are only in the env of ${named}"
}

# $1: --forbid or --expect, $2: JOB=ERE
check_pattern() {
	local job
	split_spec "$1" "$2"
	if [ -z "$FOUND" ]; then
		unknown "$1: the run has no job for '$2' (its jobs: ${JOB_LIST})"
		return 0
	fi
	job=${JOB_NAME[$FOUND]}
	if [ "${JOB_SKIPPED[$FOUND]}" = 1 ]; then
		fail "$1: '${job}' was skipped, so it says nothing about: ${ERE}"
	elif [ "$1" = --forbid ]; then
		if find_line "${JOB_INDEX[$FOUND]}" "$ERE" source; then
			fail "'${job}' has a line for ${ERE}: ${MATCH}"
		else
			ok_in_log "'${job}' has no line for ${ERE}"
		fi
	elif find_line "${JOB_INDEX[$FOUND]}" "$ERE" output; then
		ok "'${job}' has a line for ${ERE}: ${MATCH}"
	elif [ "$LOG_COMPLETE" = 1 ]; then
		fail "'${job}' has no line for ${ERE}"
	else
		unknown "'${job}' has no line for ${ERE}, but the log is not complete"
	fi
}

check_same() {
	local re=$1 n line value='' first='' jobs='' count=0 differs=0 here
	for n in "${!JOB_NAME[@]}"; do
		here=0
		while IFS= read -r line; do
			[ "${line:0:1}" = O ] && [[ ${line:1} =~ $re ]] || continue
			value=${BASH_REMATCH[1]}
			[ "$count$here" != 00 ] || first=$value
			[ "$value" = "$first" ] && [ -n "$value" ] || differs=1
			if [ "$here" = 0 ] || [ "$differs" = 1 ]; then jobs="${jobs:+${jobs}, }'${JOB_NAME[$n]}' ${value:-(empty)}"; fi
			here=1
			[ "$differs" = 0 ] || break 2
		done <"$WORK/log.${JOB_INDEX[$n]}"
		count=$((count + here))
	done
	if [ "$differs" = 1 ]; then
		fail "not the same for ${re}: ${jobs}"
	elif [ "$count" -ge 2 ]; then
		ok_in_log "the same in ${count} jobs for ${re}: ${first}"
	elif [ "$LOG_COMPLETE" = 1 ]; then
		fail "${count} job(s) have a line for ${re}: nothing was compared"
	else
		unknown "${count} job(s) have a line for ${re}, but the log is not complete"
	fi
}

RUN_ID=
REV=
SLUG=
VERSION=
REF=
SECRETS=()
FORBID=()
EXPECT=()
SAME=()
cmd_check() {
	local status spec groups
	[ $# -ge 1 ] || usage
	RUN_ID=$1
	shift
	[[ $RUN_ID =~ ^[0-9]+$ ]] || die "not a run id: '${RUN_ID}' (the number in the run's URL)"
	while [ $# -gt 0 ]; do
		case "$1" in
			--rev | --slug | --version | --ref | --secrets-only-in | --forbid | --expect | --same) ;;
			*) usage ;;
		esac
		[ $# -ge 2 ] && [ -n "$2" ] || die "$1 needs a value"
		case "$1" in
			--rev) REV=$2 ;;
			--slug) SLUG=$2 ;;
			--version) VERSION=$2 ;;
			--ref) REF=$2 ;;
			--secrets-only-in) SECRETS+=("$2") ;;
			--forbid | --expect)
				case "$2" in
					?*=?*) ;;
					*) die "$1 takes 'JOB=ERE': $2" ;;
				esac
				if [ "$1" = --forbid ]; then FORBID+=("$2"); else EXPECT+=("$2"); fi
				;;
			--same)
				need_ere --same "$2"
				groups=$(groups_of "$2")
				[ "$groups" = 1 ] || die "--same takes a pattern with one group, this one has ${groups}: $2"
				SAME+=("$2")
				;;
		esac
		shift 2
	done
	[[ $REV =~ ^[0-9]+$ ]] || die "--rev takes the number that pre printed as REV="
	[ -z "$SLUG" ] || need_slug "$SLUG"
	[ -z "$VERSION" ] || need_version "$VERSION"
	need_tools gh svn python3

	gh run view "$RUN_ID" --json attempt,conclusion,event,headBranch,headSha,jobs,status,url >"$WORK/run.json" 2>"$WORK/err" </dev/null ||
		die "the run ${RUN_ID} could not be read: $(first_line "$WORK/err")"
	read_run run || die "the run ${RUN_ID} could not be read: $(LC_ALL=C sed -n '$p' "$WORK/err")"
	status=$(run_field status)
	[ "$status" = completed ] || die "the run ${RUN_ID} is not finished (${status}): gh run watch ${RUN_ID}"
	load_jobs
	[ "${#JOB_NAME[@]}" -gt 0 ] || die "the run ${RUN_ID} has no jobs"
	# A pattern that cannot be used stops here, before the items are printed.
	for spec in ${FORBID[@]+"${FORBID[@]}"}; do split_spec --forbid "$spec"; done
	for spec in ${EXPECT[@]+"${EXPECT[@]}"}; do split_spec --expect "$spec"; done

	check_run
	check_annotations
	if load_log; then
		check_log
		check_secrets
		for spec in ${FORBID[@]+"${FORBID[@]}"}; do check_pattern --forbid "$spec"; done
		for spec in ${EXPECT[@]+"${EXPECT[@]}"}; do check_pattern --expect "$spec"; done
		for spec in ${SAME[@]+"${SAME[@]}"}; do check_same "$spec"; done
	fi
	check_revision

	if [ "$FAILS" -gt 0 ]; then
		echo "FAIL (${FAILS} failed, ${UNKNOWNS} unknown)"
		exit 1
	elif [ "$UNKNOWNS" -gt 0 ]; then
		echo "UNKNOWN (${UNKNOWNS} could not be judged)"
		exit 2
	fi
	echo DONE
}

case "${1:-}" in
	pre)
		shift
		cmd_pre "$@"
		;;
	check)
		shift
		cmd_check "$@"
		;;
	*) usage ;;
esac
