#!/usr/bin/env bash
# plugin-check-zip.sh — run wordpress.org's Plugin Check on a plugin's distribution ZIP in wp-env and
# count the findings by code. See ../SKILL.md ("Run Plugin Check on the ZIP").
#
# Run from the directory that holds .wp-env.json:
#   plugin-check-zip.sh --zip FILE [--slug SLUG] [--build CMD] [--env cli|tests-cli] [--ignore-codes CODES]
#                       [--verbose] [--keep] [-- <wp plugin check options>]
#   plugin-check-zip.sh --summarize FILE [--verbose]
#
# 1. --build CMD (optional) runs CMD with bash in this directory first, then insists that it (re)wrote --zip,
#    so a stale ZIP is never checked.
# 2. The ZIP must hold exactly one top-level directory (the slug; --slug must match it when given), no
#    absolute, `..` or backslash names and no symbolic links, and a top-level PHP file with a
#    `Plugin Name:` header.
# 3. It is extracted on the host into a fresh <wp-env install path>/WordPress/plugin-check-zip.XXXXXX/plugin/
#    (tests-WordPress/ for --env tests-cli). wp-env mounts that directory at /var/www/html, so the container
#    reads it without a copy and nothing is renamed across file systems. It is not under wp-content/plugins/,
#    where the plugin under development is mounted with the same slug. An .htaccess denies HTTP to it.
# 4. In the container: `wp plugin check <that directory> --slug=<slug> --format=strict-json` (Plugin Check
#    takes a path, and --slug is the expected text domain, so no TextDomainMismatch comes from a folder
#    name). The results go to a file next to the extracted plugin (wp-env's own output is never parsed).
#    Anything either command prints on stderr stops the run: the results may be incomplete. Plugin Check 1.6.0 or later is
#    required (strict-json); --categories needs 2.2.0, which rejects an unknown category.
# 5. Findings are counted by type and code; every ERROR is listed (--verbose lists the WARNINGs too).
#    The work directory is removed at the end, also on failure, Ctrl-C, TERM, HUP and a closed output pipe
#    (--keep keeps it). A signal stops the host-side processes at once; a command already running in the
#    container runs until it ends (stopping docker's client does not stop it), its results discarded.
#    --summarize re-reads saved results (strict-json) without running anything.
#
# --ignore-codes is passed to Plugin Check and always printed (for example no_plugin_readme for a
# plugin not distributed on wordpress.org). After --, only options that select checks are passed:
# --checks=..., --categories=..., --include-experimental, --mode=new|update; they are printed as
# "not the default full run". Options that hide or filter findings (--ignore-errors, --severity,
# --exclude-*, --use-pcpignore, ...), --ai and options this script sets are refused.
#
# Exit: 0 no ERROR / 1 ERRORs, or the check could not be run or read / 2 usage error.
set -euo pipefail

SELF_NAME=plugin-check-zip
CONTAINER_ROOT=/var/www/html
NOT_VISIBLE_MARK='plugin-check-zip: WORK DIRECTORY NOT VISIBLE'
PC_MIN=1.6.0
PC_MIN_CATEGORIES=2.2.0

ZIP=
SLUG=
BUILD=
HAVE_BUILD=0
ENV_NAME=cli
IGNORE_CODES=
VERBOSE=0
KEEP=0
SUMMARIZE=
EXTRA=()
MAIN_OPTS=0
WORK=
KEPT_SHOWN=0
CHILD=

usage() {
	cat >&2 <<'EOF'
usage: plugin-check-zip.sh --zip FILE [--slug SLUG] [--build CMD] [--env cli|tests-cli] [--ignore-codes CODES]
                           [--verbose] [--keep] [-- <wp plugin check options>]
       plugin-check-zip.sh --summarize FILE [--verbose]
Run it from the directory that holds .wp-env.json.
EOF
	exit 2
}
usage_error() {
	echo "${SELF_NAME}: $*" >&2
	exit 2
}
die() {
	echo "${SELF_NAME}: $*" >&2
	exit 1
}
# A relative path is read from the directory the script was run in.
abs_path() {
	case "$1" in
		/*) printf '%s\n' "$1" ;;
		*) printf '%s\n' "${PWD}/$1" ;;
	esac
}
# The option's value: present and not empty.
value_of() {
	[ $# -ge 2 ] || usage
	[ -n "$2" ] || usage_error "$1 needs a value"
	printf '%s\n' "$2"
}

# True when version $1 is at least $2 (x.y.z). Each part is read up to its first non-digit, so a suffix
# such as -beta1 or -rc7 is not read as more digits (1.5-rc7 is 1.5, not 1.57).
version_at_least() {
	local have want i h w
	IFS=. read -r -a have <<<"$1"
	IFS=. read -r -a want <<<"$2"
	for i in 0 1 2; do
		h=${have[i]:-0}
		w=${want[i]:-0}
		h=${h%%[!0-9]*}
		[ "${h:-0}" -gt "$w" ] && return 0
		[ "${h:-0}" -lt "$w" ] && return 1
	done
	return 0
}
# Runs a command in the background and waits for it, so that a signal runs its trap at once (bash runs a
# trap only after a foreground child ends); the trap stops the command and everything it started (see
# on_signal). The command stays in the terminal's process group, so a build may still use the terminal (a
# process group of its own would be stopped, unseen, as soon as it read /dev/tty or ran stty or a pager).
run_child() {
	local rc=0
	"$@" &
	CHILD=$!
	wait "$CHILD" || rc=$?
	CHILD=
	return "$rc"
}

# The pids of the processes started by $1, at any depth, from ps (none if ps cannot list them). A background
# command ignores Ctrl-C (no job control), so its children are stopped by pid, not by the terminal.
# shellcheck disable=SC2329  # called from on_signal
descendants() {
	local table pids=" $1 " out='' more=1 pid ppid
	if table=$(ps -A -o pid= -o ppid= 2>/dev/null); then :; else return 0; fi
	while [ "$more" = 1 ]; do
		more=0
		while read -r pid ppid; do
			case "$pids" in
				*" $pid "*) ;;
				*" $ppid "*)
					pids="$pids$pid "
					out="$out $pid"
					more=1
					;;
			esac
		done <<<"$table"
	done
	printf '%s\n' "$out"
}

while [ $# -gt 0 ]; do
	case "$1" in
		--zip)
			ZIP=$(value_of "$@") || exit $?
			MAIN_OPTS=1
			shift
			;;
		--slug)
			SLUG=$(value_of "$@") || exit $?
			MAIN_OPTS=1
			shift
			;;
		--build)
			BUILD=$(value_of "$@") || exit $?
			HAVE_BUILD=1
			MAIN_OPTS=1
			shift
			;;
		--env)
			ENV_NAME=$(value_of "$@") || exit $?
			MAIN_OPTS=1
			shift
			;;
		--ignore-codes)
			IGNORE_CODES=$(value_of "$@") || exit $?
			MAIN_OPTS=1
			shift
			;;
		--summarize)
			SUMMARIZE=$(value_of "$@") || exit $?
			shift
			;;
		--verbose) VERBOSE=1 ;;
		--keep)
			KEEP=1
			MAIN_OPTS=1
			;;
		-h | --help) usage ;;
		--)
			shift
			EXTRA=("$@")
			MAIN_OPTS=1
			break
			;;
		*) usage ;;
	esac
	shift
done

command -v jq >/dev/null 2>&1 || die "jq is required"

# Reads a results file and counts it. Plugin Check prints a "Success: ..." line instead of JSON when it
# finds nothing (the text after "Success: " is translated, so only the prefix is matched); otherwise a
# strict-json array of {file, line, column, type, code, message} ("[]" when --ignore-codes removed every
# finding). Any other shape, or a type other than ERROR / WARNING, stops: it cannot be confirmed (fail closed).
# Returns 1 when there is an ERROR.
summarize() {
	local file=$1
	local content errors warnings unknown rows filter
	[ -f "$file" ] || die "results file not found: ${file}"
	if content=$(cat "$file"); then :; else die "could not read ${file}"; fi

	case "$content" in
		*$'\n'*) ;;
		'Success: '*)
			echo "ERROR 0 / WARNING 0"
			echo "${SELF_NAME}: no errors"
			return 0
			;;
	esac

	# Exactly one JSON document (jq would read each of several on its own and count them apart).
	if ! jq -s -e 'length == 1 and (.[0] | if type == "array" then all(.[]; type == "object" and (.file | type) == "string" and (.type | type) == "string" and (.code | type) == "string" and (.message | type) == "string") else false end)' "$file" >/dev/null 2>&1; then
		die "could not read the Plugin Check results in ${file} (expected one strict-json array or a 'Success: ' line). It starts with: $(head -c 200 "$file" | tr '\n' ' ')"
	fi
	if unknown=$(jq -r '[.[] | select(.type != "ERROR" and .type != "WARNING") | .type] | unique | join(", ")' "$file"); then :; else die "could not read ${file}"; fi
	[ -z "$unknown" ] || die "unknown result type(s) in ${file}: ${unknown} (expected ERROR or WARNING)"

	if errors=$(jq '[.[] | select(.type == "ERROR")] | length' "$file"); then :; else die "could not count the errors in ${file}"; fi
	if warnings=$(jq '[.[] | select(.type == "WARNING")] | length' "$file"); then :; else die "could not count the warnings in ${file}"; fi
	[[ $errors =~ ^[0-9]+$ ]] && [[ $warnings =~ ^[0-9]+$ ]] || die "could not count the results in ${file} (errors: ${errors}, warnings: ${warnings})"
	echo "ERROR ${errors} / WARNING ${warnings}"

	# Counts per type and code: ERROR first, then the most frequent first.
	if rows=$(jq -r 'group_by([.type, .code]) | map({ type: .[0].type, code: .[0].code, n: length }) | sort_by(.type, -.n, .code) | .[] | "\(.n)\t\(.type)\t\(.code)"' "$file"); then :; else die "could not group the results in ${file}"; fi
	if [ -n "$rows" ]; then
		printf '%s\n' "$rows" | while IFS=$'\t' read -r n type code; do
			printf '  %5d  %-7s  %s\n' "$n" "$type" "$code"
		done
	fi

	# Every ERROR, one per line; --verbose lists the WARNINGs too. A finding about a whole file (no readme,
	# for one) has line 0, so it gets no line number.
	if [ "$VERBOSE" = 1 ]; then
		filter='.[]'
	else
		filter='.[] | select(.type == "ERROR")'
	fi
	if rows=$(jq -r "${filter}"' | "  \(.type)  \(.file)\(if (.line | type) == "number" and .line > 0 then ":\(.line)" else "" end)  \(.code)  \(.message)"' "$file"); then :; else die "could not list the results in ${file}"; fi
	[ -z "$rows" ] || printf '%s\n' "$rows"

	if [ "$errors" -gt 0 ]; then
		echo "${SELF_NAME}: ${errors} error(s); fix them before releasing" >&2
		return 1
	fi
	echo "${SELF_NAME}: no errors"
	return 0
}

if [ -n "$SUMMARIZE" ]; then
	[ "$MAIN_OPTS" = 0 ] || usage_error "--summarize takes no other option than --verbose"
	SUMMARIZE=$(abs_path "$SUMMARIZE")
	echo "${SELF_NAME}: ${SUMMARIZE}"
	rc=0
	summarize "$SUMMARIZE" || rc=$?
	exit "$rc"
fi

# ---- arguments of a run ------------------------------------------------------------------------
[ -n "$ZIP" ] || usage_error "--zip is required (the distribution ZIP; --build CMD can write it first)"
case "$ENV_NAME" in
	cli) SITE_SUB=WordPress ;;
	tests-cli) SITE_SUB=tests-WordPress ;;
	*) usage_error "unknown env: ${ENV_NAME} (expected cli or tests-cli)" ;;
esac
code_re='^[A-Za-z0-9_.-]+(,[A-Za-z0-9_.-]+)*$'
if [ -n "$IGNORE_CODES" ] && ! [[ $IGNORE_CODES =~ $code_re ]]; then
	usage_error "--ignore-codes takes comma-separated result codes (for example no_plugin_readme,plugin_updater_detected): ${IGNORE_CODES}"
fi
slug_re='^[A-Za-z0-9][A-Za-z0-9_.-]*$'
if [ -n "$SLUG" ] && ! [[ $SLUG =~ $slug_re ]]; then
	usage_error "--slug must be a plugin directory name (letters, digits, '.', '_', '-'): ${SLUG}"
fi
# After --, only options that select which checks run. Everything else is refused, so an option that hides
# findings (including one a later Plugin Check adds) never makes a run look clean.
for arg in ${EXTRA[@]+"${EXTRA[@]}"}; do
	case "$arg" in
		--checks=?* | --categories=?* | --include-experimental | --mode=new | --mode=update) ;;
		--ignore-codes | --ignore-codes=*)
			usage_error "pass --ignore-codes before --, not after it"
			;;
		--format | --format=* | --fields | --fields=* | --slug | --slug=*)
			usage_error "${arg} is set by this script; pass only options that select checks after --"
			;;
		--*)
			usage_error "${arg} is not passed to wp plugin check: after -- only --checks=..., --categories=..., --include-experimental and --mode=new|update are (options that hide or filter findings, such as --ignore-errors, --severity, --exclude-*, --use-pcpignore, and --ai are refused)"
			;;
		*)
			usage_error "${arg}: pass wp plugin check options as --name=value after --"
			;;
	esac
done

for tool in unzip npx find mktemp cksum; do
	command -v "$tool" >/dev/null 2>&1 || die "${tool} is required"
done
[ -f .wp-env.json ] || die "run this from the directory that holds .wp-env.json (none in ${PWD})"
ZIP=$(abs_path "$ZIP")
case "$ZIP" in
	"${PWD}"/*) zip_display=${ZIP#"${PWD}"/} ;;
	*) zip_display=$ZIP ;;
esac

# ---- the wp-env site on the host -----------------------------------------------------------------
# This directory's wp-env instance (~/.wp-env/<hash>): `wp-env install-path` (wp-env 10), or `installPath`
# of `wp-env status --json` (wp-env 11 has no install-path command: it prints its usage and exits 0).
# Only an absolute path counts (the same lookup as wporg-screenshots/scripts/capture.sh).
wpenv_install_path() {
	local p status
	if p=$(npx wp-env install-path 2>/dev/null </dev/null); then :; else p=; fi
	p=$(printf '%s\n' "$p" | tr -d '\r' | sed -n '$p')
	case "$p" in /*) ;; *) p= ;; esac
	if [ -z "$p" ]; then
		if status=$(npx wp-env status --json 2>/dev/null </dev/null); then :; else status=; fi
		# The JSON is the last line (wp-env may print notices before it).
		if p=$(printf '%s\n' "$status" | tr -d '\r' | sed -n '$p' | jq -r 'if type == "object" and (.installPath | type) == "string" then .installPath else empty end' 2>/dev/null); then :; else p=; fi
		case "$p" in /*) ;; *) p= ;; esac
	fi
	printf '%s\n' "$p"
}
INSTALL=$(wpenv_install_path)
[ -n "$INSTALL" ] || die "could not find this directory's wp-env install path (neither 'npx wp-env install-path' nor 'npx wp-env status --json' named one; is wp-env installed and started here? npx wp-env start)"
SITE="${INSTALL}/${SITE_SUB}"
[ -d "$SITE" ] || die "the wp-env install path ${INSTALL} has no ${SITE_SUB}/ directory (npx wp-env start)"

# ---- the work directory --------------------------------------------------------------------------
# A directory of this run only, so two runs (two plugins, or dev and tests) never remove each other's
# files. It is removed at the end, also on failure and on Ctrl-C / TERM (--keep keeps it); a run that
# cannot remove it does not report success. Directories left by an interrupted earlier run are named,
# not removed: another run may be using them.
if ! WORK=$(mktemp -d "${SITE}/plugin-check-zip.XXXXXX") || [ -z "$WORK" ] || [ ! -d "$WORK" ]; then
	WORK=
	die "could not create a work directory under ${SITE}"
fi
WORK_NAME=${WORK##*/}
# shellcheck disable=SC2329  # called from the EXIT trap
cleanup() {
	local rc=$?
	# A second Ctrl-C must not stop the clean-up half way.
	trap '' INT TERM HUP PIPE
	if [ -z "$WORK" ] || [ ! -e "$WORK" ]; then
		exit "$rc"
	fi
	if [ "$KEEP" = 1 ]; then
		[ "$KEPT_SHOWN" = 1 ] || echo "${SELF_NAME}: kept ${WORK} (stopped before the end)" >&2
		exit "$rc"
	fi
	case "$WORK" in
		"${SITE}"/plugin-check-zip.*) rm -rf "$WORK" || true ;;
	esac
	if [ -e "$WORK" ]; then
		echo "${SELF_NAME}: could not remove ${WORK}; remove it by hand" >&2
		exit 1
	fi
	exit "$rc"
}
# shellcheck disable=SC2329  # called from the signal traps
on_signal() {
	trap '' INT TERM HUP PIPE
	if [ -n "$CHILD" ]; then
		# Listed before the child is stopped: its children are re-parented once it is gone.
		read -r -a tree <<<"$(descendants "$CHILD")"
		kill -TERM "$CHILD" ${tree[@]+"${tree[@]}"} 2>/dev/null || true
	fi
	exit "$1"
}
trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
trap 'on_signal 129' HUP
# Output piped into `head` that has exited: clean up too (a plain SIGPIPE would end the script without it).
trap 'on_signal 141' PIPE
printf 'Require all denied\n' >"${WORK}/.htaccess"
if others=$(find "$SITE" -mindepth 1 -maxdepth 1 -type d -name 'plugin-check-zip.*' ! -path "$WORK" | sort | tr '\n' ' '); then :; else others=; fi
[ -z "$others" ] || echo "${SELF_NAME}: note: other work directories exist (an interrupted earlier run, or a run in progress; remove them by hand when no run is active): ${others}"

# ---- build ---------------------------------------------------------------------------------------
# The ZIP counts as written by the build when it did not exist before, is newer than the start of the
# build, or changed. Otherwise the build wrote somewhere else, and the old ZIP would be checked.
if [ "$HAVE_BUILD" = 1 ]; then
	zip_existed=0
	sum_before=
	if [ -e "$ZIP" ]; then
		zip_existed=1
		if sum_before=$(cksum <"$ZIP"); then :; else die "could not read ${zip_display}"; fi
	fi
	: >"${WORK}/build.stamp"
	echo "${SELF_NAME}: building: ${BUILD}"
	if run_child bash -c "$BUILD" </dev/null; then :; else
		die "the build command failed (exit $?): ${BUILD}"
	fi
	[ -f "$ZIP" ] || die "the build command did not write ${zip_display} (pass --zip the path it writes)"
	if [ "$zip_existed" = 1 ]; then
		if newer=$(find "$ZIP" -newer "${WORK}/build.stamp"); then :; else die "could not compare the time of ${zip_display}"; fi
		if [ -z "$newer" ]; then
			if sum_after=$(cksum <"$ZIP"); then :; else die "could not read ${zip_display}"; fi
			[ "$sum_after" != "$sum_before" ] || die "the build command did not rewrite ${zip_display} (it is older than the build and unchanged; pass --zip the path the build writes)"
		fi
	fi
fi
[ -f "$ZIP" ] || die "zip not found: ${zip_display}"
# From here on the ZIP exists: show it without `..` (relative to this directory when it is under it).
if zip_dir=$(cd "$(dirname "$ZIP")" && pwd); then ZIP="${zip_dir}/${ZIP##*/}"; fi
case "$ZIP" in
	"${PWD}"/*) zip_display=${ZIP#"${PWD}"/} ;;
	*) zip_display=$ZIP ;;
esac

# ---- the ZIP's entries -------------------------------------------------------------------------
# No name may leave the extraction directory (an absolute path or a `..` element: unzip skips those, but a
# ZIP with skipped entries is not the ZIP that was checked), and no backslash (a Windows separator unzip
# rewrites). Exactly one top-level directory: the slug.
if entries=$(unzip -Z1 "$ZIP" 2>/dev/null) && [ -n "$entries" ]; then :; else die "could not list ${zip_display} (is it a zip?)"; fi
if bad=$(grep -E -- '^/|(^|/)\.\.(/|$)|[\\]' <<<"$entries"); then
	die "${zip_display} has entries outside its own directory or with backslashes: $(printf '%s\n' "$bad" | head -n 3 | tr '\n' ' ')"
else
	rc=$?
	[ "$rc" = 1 ] || die "could not scan the entries of ${zip_display} (grep exit ${rc})"
fi
top=$(cut -d/ -f1 <<<"$entries" | sort -u)
if [ -z "$SLUG" ]; then
	case "$top" in
		*$'\n'*) die "${zip_display} must contain exactly one top-level directory (found: $(printf '%s\n' "$top" | tr '\n' ' '))" ;;
	esac
	[[ $top =~ $slug_re ]] || die "the top-level directory of ${zip_display} is not a plugin directory name: ${top}"
	SLUG=$top
	slug_source="the ZIP's top-level directory"
else
	[ "$top" = "$SLUG" ] || die "${zip_display} must contain exactly one top-level directory '${SLUG}/' (found: $(printf '%s\n' "$top" | tr '\n' ' '))"
	slug_source="--slug"
fi
grep -qxF -- "${SLUG}/" <<<"$entries" || grep -q -- "^${SLUG}/." <<<"$entries" || die "${zip_display} has a top-level file '${SLUG}', not a directory"
nfiles=$(grep -c -v '/$' <<<"$entries" || true)
# Two entries with the same name, or names that differ only in case (one file on a case-insensitive file
# system: macOS, Windows): unzip would ask whether to overwrite, and the checked files would not be the ZIP's.
if dups=$(grep -v '/$' <<<"$entries" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C sort | uniq -d); then :; else dups=; fi
[ -z "$dups" ] || die "${zip_display} has entries with the same name (or names that differ only in case): $(printf '%s\n' "$dups" | head -n 3 | tr '\n' ' ')"
# Symbolic links could make Plugin Check read files outside the ZIP. They are refused from the listing
# (zipinfo marks them with an 'l' mode), before extracting: unzip may fail on some of them (macOS's
# refuses a link to an absolute path), and that is not the reason to report.
if zipinfo=$(unzip -Z "$ZIP" 2>/dev/null); then :; else die "could not list the entries of ${zip_display} with their modes"; fi
if links=$(grep '^l' <<<"$zipinfo"); then
	die "${zip_display} contains symbolic links: $(printf '%s\n' "$links" | sed -E 's/^([^ ]+ +){8}//' | head -n 3 | tr '\n' ' ')"
else
	rc=$?
	[ "$rc" = 1 ] || die "could not scan the entries of ${zip_display} for symbolic links (grep exit ${rc})"
fi

# ---- extract -------------------------------------------------------------------------------------
mkdir "${WORK}/plugin"
# stdin is /dev/null: unzip never waits for an answer (it would ask about overwriting, unseen inside $(...)).
if unzip_out=$(unzip -q "$ZIP" -d "${WORK}/plugin" 2>&1 </dev/null); then :; else
	printf '%s\n' "$unzip_out" >&2
	die "could not extract ${zip_display}"
fi
if extracted=$(find "${WORK}/plugin" -type f | wc -l | tr -d ' '); then :; else die "could not count the files extracted from ${zip_display}"; fi
[ "$extracted" = "$nfiles" ] || die "${zip_display} lists ${nfiles} files, but ${extracted} were extracted"
# And once more on disk, whatever the listing said.
if links=$(find "${WORK}/plugin" -type l); then :; else die "could not scan ${zip_display} for symbolic links"; fi
[ -z "$links" ] || die "${zip_display} contains symbolic links: $(printf '%s\n' "$links" | sed "s#^${WORK}/plugin/##" | head -n 3 | tr '\n' ' ')"
# The main plugin file: a top-level PHP file whose first 8 KB carry a `Plugin Name:` header (what WordPress reads).
main=
for f in "${WORK}/plugin/${SLUG}"/*.php; do
	[ -f "$f" ] || continue
	if head8k=$(head -c 8192 "$f" | tr -d '\000'); then :; else die "could not read ${f##*/} in ${zip_display}"; fi
	if LC_ALL=C grep -aqiE '^([[:blank:]]*<\?php)?[[:blank:]/*#@]*Plugin Name:[[:blank:]]*[^[:space:]]' <<<"$head8k"; then
		main=${f##*/}
		break
	fi
done
[ -n "$main" ] || die "${zip_display} has no main plugin file: no ${SLUG}/*.php with a 'Plugin Name:' header"

# ---- run Plugin Check in the container ----------------------------------------------------------
# The command run in the container. It first enters the work directory by its container path: when that
# fails, wp-env does not mount the install path's ${SITE_SUB}/ at ${CONTAINER_ROOT} (a local "core" in
# .wp-env.json, or a runtime other than docker), which is not the same as wp-env not running.
# The results go to files in the work directory; paths and extra options are quoted with printf %q.
extra_q=
for arg in ${EXTRA[@]+"${EXTRA[@]}"}; do
	extra_q="${extra_q} $(printf '%q' "$arg")"
done
ignore_q=
[ -z "$IGNORE_CODES" ] || ignore_q=" --ignore-codes=${IGNORE_CODES}"
cwork_q=$(printf '%q' "${CONTAINER_ROOT}/${WORK_NAME}")
cplugin_q=$(printf '%q' "${CONTAINER_ROOT}/${WORK_NAME}/plugin/${SLUG}")
slug_q=$(printf '%q' "$SLUG")
mark_q=$(printf '%q' "$NOT_VISIBLE_MARK")
inner="set -euo pipefail
cd ${cwork_q} 2>/dev/null || { echo ${mark_q}; exit 3; }
wp plugin get plugin-check --field=version > version.txt 2> stderr.txt
wp plugin check ${cplugin_q} --slug=${slug_q} --format=strict-json --fields=file,line,column,type,code,message${ignore_q}${extra_q} > results.json 2>> stderr.txt
"
if run_child npx wp-env run "$ENV_NAME" -- bash -c "$inner" >"${WORK}/run.log" 2>&1 </dev/null; then run_rc=0; else run_rc=$?; fi
if run_out=$(tr -d '\r' <"${WORK}/run.log"); then :; else run_out=; fi
if grep -qxF -- "$NOT_VISIBLE_MARK" <<<"$run_out"; then
	die "the work directory ${WORK} is not visible in the ${ENV_NAME} container as ${CONTAINER_ROOT}/${WORK_NAME}: wp-env does not mount ${INSTALL}/${SITE_SUB} at ${CONTAINER_ROOT} here (a local \"core\" in .wp-env.json, or a runtime other than docker)"
fi
# The version is read first (it is written before the check runs): an old Plugin Check fails on
# --format=strict-json, and that is the reason to report, not "did not finish".
version_re='^[0-9][0-9A-Za-z.+-]*$'
pc_version=
if v=$(tr -d '[:space:]' <"${WORK}/version.txt" 2>/dev/null) && [[ $v =~ $version_re ]]; then pc_version=$v; fi
if [ -n "$pc_version" ]; then
	version_at_least "$pc_version" "$PC_MIN" || die "Plugin Check ${pc_version} is older than ${PC_MIN}, the first with --format=strict-json; update it (wp plugin update plugin-check, or the plugins of .wp-env.json)"
	for arg in ${EXTRA[@]+"${EXTRA[@]}"}; do
		case "$arg" in
			--categories=*)
				version_at_least "$pc_version" "$PC_MIN_CATEGORIES" || die "Plugin Check ${pc_version} does not reject an unknown category (${PC_MIN_CATEGORIES} does): a misspelt --categories would run no check and report no errors; update it or leave --categories out"
				;;
		esac
	done
fi
if [ "$run_rc" != 0 ]; then
	printf '%s\n' "$run_out" >&2
	[ ! -s "${WORK}/stderr.txt" ] || cat "${WORK}/stderr.txt" >&2
	die "wp plugin check did not finish in the ${ENV_NAME} container (exit ${run_rc}; is wp-env running, with Plugin Check ${PC_MIN} or later active? npx wp-env start)"
fi
# A WP-CLI or PHP warning means the check may have stopped part way (use --keep to look at the files).
if [ -s "${WORK}/stderr.txt" ]; then
	cat "${WORK}/stderr.txt" >&2
	die "wp plugin get or wp plugin check printed warnings (above); the results may be incomplete"
fi
[ -n "$pc_version" ] || die "could not read the Plugin Check version (${WORK}/version.txt: $(head -c 200 "${WORK}/version.txt" 2>/dev/null | tr '\n' ' '))"

echo "${SELF_NAME}: ${zip_display} (${nfiles} files, main file ${SLUG}/${main}) checked as ${SLUG} (from ${slug_source}) with Plugin Check ${pc_version} on wp-env ${ENV_NAME}"
[ -z "$IGNORE_CODES" ] || echo "${SELF_NAME}: ignored codes: ${IGNORE_CODES} (findings with these codes are not counted)"
[ -z "$extra_q" ] || echo "${SELF_NAME}: extra wp plugin check options:${extra_q} (not the default full run)"
rc=0
summarize "${WORK}/results.json" || rc=$?
if [ "$KEEP" = 1 ]; then
	echo "${SELF_NAME}: kept ${WORK} (plugin/${SLUG}, results.json, stderr.txt, version.txt, run.log)"
	KEPT_SHOWN=1
fi
exit "$rc"
