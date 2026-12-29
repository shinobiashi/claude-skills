#!/usr/bin/env bash
# Run every test suite of this repository and check that the counts add up. (test-all.sh)
#
# Usage:
#   bash test-all.sh                         # every suite
#   bash test-all.sh <skill>...              # the suites of these skills only
#   bash test-all.sh --matrix [<skill>...]   # in two environments: bash and python3 as in PATH, then
#                                            # /bin/bash and /usr/bin/python3
#   bash test-all.sh --bash /bin/bash        # one environment, with another bash
#   bash test-all.sh --python /usr/bin/python3   # one environment, with another python3
#   bash test-all.sh --jobs 4                # suites at the same time (default: CPUs - 2, 1 to 8)
#   bash test-all.sh --all-checks [<skill>...]   # the suites, then the checks that are not suites
#   bash test-all.sh --all-checks --base <ref>   # compared with the merge-base of <ref> and HEAD
#                                            # (default: origin/main)
#   bash test-all.sh --record <file>         # also write the results to <file>, for a script to read
#
# The suites are test-*.sh at the top of the git working tree of the current directory (test-all.sh is
# left out) and skills/*/scripts/test-*.sh there. A name must be a directory directly under skills/,
# spelled as it is there (case included; one trailing slash is dropped), not a symbolic link, with a
# suite in it. Each suite runs without arguments, from the top, with nothing on stdin.
#
# A suite passes when all of these hold; otherwise it is reported with the reasons:
#   - its exit status is 0 (77 means that the whole suite was skipped: nothing was checked)
#   - it has a result line: "passed: N, failed: M", "passed: N  failed: M", "N passed, M failed" or
#     "passed=N failed=M", and nothing else on the line (the last such line counts)
#   - failed is 0, and passed is not 0
#   - it printed as many "  ok   - " lines as passed says, and as many "  FAIL - " lines as failed
#     says (a check in a subshell is printed, but its count is lost)
# Checks that a suite skipped ("  skip - ...") do not make it fail; they are listed. With --matrix, a
# suite that passed a different number of checks in the two environments is named too.
#
# Suites run at the same time. One that failed runs again, alone: whether it "failed only in parallel"
# or "failed again alone" is printed, and it counts as failed either way. (Not with --jobs 1, nor when
# there is only one run: it was alone.)
#
# --bash and --python put a link named bash (python3) first in PATH, and set TEST_BASH (PYTHON), which
# some suites read. A suite that sets PATH itself, or names an interpreter by its path, does not follow
# them: the versions printed are the ones that PATH gives, not a record of what ran.
#
# --all-checks runs these after the suites, one after the other. Each fails if its exit status is not 0,
# so also when it could not check (shellcheck is not installed). "The old version" is the merge-base.
#   - shellcheck-diff.sh of the tree, for the skills that are named, or else for those with a file that
#     differs from the old version. It reads skills/ only, not the scripts at the top.
#   - placeholder-diff.py of the tree, for every *.md that differs from the old version.
#   - git diff --check against the old version, for the whole tree, untracked files too.
#   - the syntax of the *.py files that git tracks or would track, of the skills that are named or else
#     of the whole tree, with the python3 of each environment. Nothing is run.
# None of them looks into an untracked repository in the tree (without a commit, git diff --check fails).
# Files with lines that differ in white space only are named in a NOTE, and do not fail anything (only if
# git cannot compare them, that counts as a check that failed).
# A skill without a suite cannot be named here either: run the checks by hand for it.
#
# --record writes lines of fields with a TAB between them, once the suites have ended (the file is
# complete if this script exits with 0 or 1). The number is that of the environment; "-" is none.
#   suite  <number>  <path of the suite>  PASS|FAIL  <passed>|-  <failed>|-  <reasons>|-
#   FAIL   <number>  <path of the suite>  <name of the check>       (one for each "  FAIL - " line)
#   skip   <number>  <path of the suite>  <the line>                (one for each skipped check)
# They are the results of the first run of a suite, not of the one alone after it failed.
#
# The last lines name the commit, and say whether the working tree had uncommitted changes and whether
# HEAD or the changes (untracked files too) moved during the run: write the output to a file outside the
# working tree, or it is one of them. A suite that git ignores is listed with the changes.
#
# Exit status:
#   0  every suite passed
#   1  a suite failed, or a check of --all-checks
#   2  usage error, nothing to run, or anything else failed (never 1 for a failure of this script)
#   129, 130, 131, 141, 143  stopped by SIGHUP, SIGINT, SIGQUIT, SIGPIPE, SIGTERM (the suites are stopped
#      too; after a SIGKILL of this script they run on to their own end)

set -euo pipefail
# A command that fails unexpectedly ends the script with 2, not with its own status: that is often 1,
# which would read as "a suite failed". -E: in functions and subshells too.
set -E
SELF_NAME="test-all.sh"
# 141 is a command that wrote to a closed pipe (`| head`), as in the trap for PIPE.
# In a subshell it says nothing: this shell does, if it does not expect the failure.
trap 'if [ "$?" -eq 141 ]; then exit 141; fi; [ "$BASH_SUBSHELL" -gt 0 ] || echo "${SELF_NAME}: a command failed on line ${LINENO}" >&2; exit 2' ERR
unset CDPATH

SELF="${BASH_SOURCE[0]}"
JOBS=
WANT_BASH=
WANT_PYTHON=
MATRIX=0
ALL_CHECKS=0
BASE=
RECORD=
RAW=()
NAMES=()
WORK=

# The leading comment block, without the shebang.
usage() { LC_ALL=C awk 'NR == 1 { next } /^#/ { print; next } { exit }' "$SELF"; }
die() {
	echo "${SELF_NAME}: $*" >&2
	exit 2
}

while [ $# -gt 0 ]; do
	case "$1" in
		--jobs | --bash | --python | --base | --record)
			if [ $# -lt 2 ] || [ -z "$2" ]; then die "$1 needs a value (see --help)"; fi
			case "$1" in
				--jobs) JOBS="$2" ;;
				--bash) WANT_BASH="$2" ;;
				--python) WANT_PYTHON="$2" ;;
				--base) BASE="$2" ;;
				--record) RECORD="$2" ;;
			esac
			shift
			;;
		--matrix) MATRIX=1 ;;
		--all-checks) ALL_CHECKS=1 ;;
		-h | --help)
			usage
			exit 0
			;;
		--)
			shift
			while [ $# -gt 0 ]; do
				RAW+=("$1")
				shift
			done
			break
			;;
		-*) die "unknown option: $1 (see --help)" ;;
		*) RAW+=("$1") ;;
	esac
	shift
done

if [ -n "$JOBS" ]; then
	case "$JOBS" in
		0* | *[!0-9]* | ????*) die "--jobs needs a number from 1 to 999, not '${JOBS}'" ;;
	esac
else
	cpus="$(getconf _NPROCESSORS_ONLN 2>/dev/null)" || cpus=
	case "$cpus" in '' | *[!0-9]*) cpus=2 ;; esac
	JOBS=$((cpus - 2))
	if [ "$JOBS" -lt 1 ]; then JOBS=1; fi
	if [ "$JOBS" -gt 8 ]; then JOBS=8; fi
fi
if [ "$MATRIX" -eq 1 ] && [ -n "${WANT_BASH}${WANT_PYTHON}" ]; then
	die "--matrix chooses the interpreters itself: leave out --bash and --python"
fi
if [ "$ALL_CHECKS" -eq 0 ] && [ -n "$BASE" ]; then die "--base goes with --all-checks"; fi
BASE="${BASE:-origin/main}"
case "$BASE" in -*) die "--base needs a ref, not '${BASE}'" ;; esac

if ! TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || [ -z "$TOP" ]; then
	die "not in a git working tree (run it inside the repository to test)"
fi
# A copy or a link of this script under another name like test-*.sh would run itself without end.
if [ "${TEST_ALL_TOP:-}" = "$TOP" ]; then die "started by a suite of ${TOP} that it is running"; fi
# Looked up at the top, where the suites run: PATH may have relative entries.
LAUNCHER="$(cd "$TOP" && command -v python3)" || die "python3 is not installed (or only in a relative entry of PATH)"
if ! HEAD_SHA="$(git -C "$TOP" rev-parse --verify --quiet 'HEAD^{commit}')"; then
	die "no commit yet in ${TOP}"
fi
OLD=
if [ "$ALL_CHECKS" -eq 1 ]; then
	for f in shellcheck-diff.sh placeholder-diff.py; do
		[ -f "${TOP}/${f}" ] || die "--all-checks: no ${f} at the top of ${TOP}"
	done
	if ! OLD="$(git -C "$TOP" rev-parse --verify --quiet "${BASE}^{commit}")"; then die "not a commit: ${BASE}"; fi
	if ! OLD="$(git -C "$TOP" merge-base "$OLD" HEAD)"; then die "${BASE} and HEAD have no common ancestor"; fi
fi

# The suites -------------------------------------------------------------------------------------

# in_skills NAME: NAME is an entry of skills/ as it is spelled there. A file system that ignores case
# finds skills/Alpha for skills/alpha.
in_skills() {
	local d
	for d in "${TOP}/skills/"* "${TOP}/skills/".[!.]*; do
		[ "${d##*/}" = "$1" ] && return 0
	done
	return 1
}

# add_suites DIR: the suites directly in DIR (relative to the top, with its slash; empty for the top)
# go into FOUND.
add_suites() {
	local f
	for f in "${TOP}/$1"test-*.sh; do
		[ -f "$f" ] || continue
		# This script, also when a copy of it elsewhere (another worktree) is the one that runs.
		if [ "$f" = "${TOP}/${SELF_NAME}" ]; then continue; fi
		FOUND+=("${f#"${TOP}/"}")
	done
}

FOUND=()
if [ "${#RAW[@]}" -eq 0 ]; then
	add_suites ""
	for dir in "${TOP}/skills/"* "${TOP}/skills/".[!.]*; do
		[ -d "$dir" ] || continue
		before="${#FOUND[@]}"
		add_suites "skills/${dir##*/}/scripts/"
		if { [ -L "$dir" ] || [ -L "${dir}/scripts" ]; } && [ "${#FOUND[@]}" -gt "$before" ]; then
			die "skills/${dir##*/} or its scripts/ is a symbolic link: its suites may be run twice, or not be of this tree (nothing was run)"
		fi
	done
	[ "${#FOUND[@]}" -gt 0 ] || die "no test-*.sh at the top or in skills/*/scripts/ of ${TOP}"
else
	bad=()
	for arg in "${RAW[@]}"; do
		name="${arg%/}"
		why=
		case "$name" in
			'' | . | .. | */*) why="not the name of a directory" ;;
			*)
				if ! in_skills "$name" || [ ! -d "${TOP}/skills/${name}" ]; then
					why="no such directory in skills/ (names are case-sensitive)"
				elif [ -L "${TOP}/skills/${name}" ] || [ -L "${TOP}/skills/${name}/scripts" ]; then
					why="a symbolic link, or its scripts/ is one"
				else
					seen=0
					for n in ${NAMES[@]+"${NAMES[@]}"}; do
						if [ "$n" = "$name" ]; then seen=1; fi
					done
					[ "$seen" -eq 0 ] || continue
					NAMES+=("$name")
					before="${#FOUND[@]}"
					add_suites "skills/${name}/scripts/"
					if [ "${#FOUND[@]}" -eq "$before" ]; then why="no scripts/test-*.sh in it"; fi
				fi
				;;
		esac
		if [ -n "$why" ]; then bad+=("'${arg}': ${why}"); fi
	done
	if [ "${#bad[@]}" -gt 0 ]; then
		echo "${SELF_NAME}: not a skill to test in ${TOP}/skills/ (nothing was run):" >&2
		for arg in "${bad[@]}"; do echo "  ${arg}" >&2; done
		exit 2
	fi
fi

# Stopping and cleaning up -----------------------------------------------------------------------

# stop_children: stop the suites that are still running, with TERM, and with KILL what is left after
# about 5 seconds. A suite is the leader of a process group (see LAUNCH): what it started is found by
# the group, also after its parent has gone, and by its parent if it made a group of its own. Nothing
# else is touched: this script may have children that it did not start (`exec` in the shell that called
# it). Zombies count as gone. A group without a process is dropped, since its number can be used again.
stop_children() {
	local groups known=" " round=0 alive pid ps_pid
	groups=" $(jobs -p | LC_ALL=C tr '\n' ' ')"
	while [ -n "${groups// /}${known// /}" ]; do
		LC_ALL=C ps -A -o pid= -o ppid= -o pgid= -o stat= >"${WORK}/ps" 2>/dev/null &
		ps_pid=$!
		if ! wait "$ps_pid" 2>/dev/null; then
			for pid in $groups; do kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null; done
			echo "${SELF_NAME}: ps failed: processes of the suites may be left" >&2
			return 0
		fi
		LC_ALL=C awk -v groups="$groups" -v known="$known" '
			$4 !~ /^Z/ { parent[$1] = $2; group[$1] = $3 }
			END {
				n = split(groups, g, " ")
				for (i = 1; i <= n; i++) ours[g[i]] = 1
				n = split(known, k, " ")
				for (i = 1; i <= n; i++) if (k[i] in parent) hit[k[i]] = 1
				for (p in parent) if ((p in ours) || (group[p] in ours)) hit[p] = 1
				do {
					more = 0
					for (p in parent) if (!(p in hit) && (parent[p] in hit)) { hit[p] = 1; more = 1 }
				} while (more)
				for (p in hit) { printf "%s ", p; if (p in ours) left[p] = 1; if (group[p] in ours) left[group[p]] = 1 }
				print ""
				for (i in left) printf "%s ", i
				print ""
			}' "${WORK}/ps" >"${WORK}/alive"
		{ IFS= read -r alive; IFS= read -r groups; } <"${WORK}/alive"
		for pid in $alive; do
			if [ "$round" -ge 50 ]; then
				kill -KILL "$pid" 2>/dev/null
			else
				case "$known" in *" $pid "*) ;; *) kill -TERM "$pid" 2>/dev/null ;; esac
			fi
		done
		[ "$round" -lt 50 ] || return 0
		known=" $alive"
		round=$((round + 1))
		sleep 0.1
	done
}
# shellcheck disable=SC2329  # called from the EXIT trap
cleanup() {
	local rc=$?
	trap '' INT QUIT TERM HUP PIPE
	trap - ERR
	set +e
	if [ -n "$WORK" ]; then
		stop_children
		case "$WORK" in
			*/test-all.*) rm -rf "$WORK" 2>/dev/null ;;
		esac
		if [ -e "$WORK" ]; then echo "${SELF_NAME}: could not remove ${WORK}; remove it by hand" >&2; fi
	fi
	exit "$rc"
}
# shellcheck disable=SC2329  # called from the signal traps
on_signal() {
	trap '' INT QUIT TERM HUP PIPE
	exit "$1"
}
trap cleanup EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 131' QUIT
# Output piped into `head` that has exited: clean up too (a plain SIGPIPE would end the script without it).
trap 'on_signal 141' PIPE
trap 'on_signal 143' TERM

TMP_ROOT="${TMPDIR:-/tmp}"
if ! WORK="$(mktemp -d "${TMP_ROOT%/}/test-all.XXXXXX")" || [ -z "$WORK" ] || [ ! -d "$WORK" ]; then
	WORK=
	die "could not create a temporary directory"
fi
# TMPDIR may be a relative path, and the suites run in another directory.
WORK="$(cd "$WORK" && pwd)"

if [ -n "$RECORD" ]; then
	: >"$RECORD" || die "cannot write ${RECORD}"
	: >"${WORK}/record"
fi

# The environments -------------------------------------------------------------------------------

ENV_BIN=()    # a directory to put first in PATH, or empty
ENV_BASH=()   # what TEST_BASH is set to, or empty
ENV_PYTHON=() # what PYTHON is set to, or empty
ENV_VERSIONS=()
ENV_TEXT=()

# program WHAT PATH: PATH as an absolute path, if it is a program.
program() {
	local p
	p="$(command -v -- "$2" 2>/dev/null)" || p=
	case "$p" in
		/*) ;;
		*/*) p="$(cd "$(dirname "$p")" && pwd)/${p##*/}" ;;
		*) p= ;;
	esac
	if [ -z "$p" ] || [ ! -f "$p" ] || [ ! -x "$p" ]; then die "$1: not a program: $2"; fi
	printf '%s\n' "$p"
}

# add_env BASH PYTHON: an environment with these interpreters (empty: the one that PATH gives).
add_env() {
	local n="${#ENV_BIN[@]}" bin="" b="" p="" path="$PATH" bv pv quote="'\\''"
	if [ -n "$1$2" ]; then
		bin="${WORK}/bin${n}"
		mkdir "$bin"
		path="${bin}:${PATH}"
	fi
	if [ -n "$1" ]; then
		b="$(program --bash "$1")"
		ln -s "$b" "${bin}/bash"
	fi
	if [ -n "$2" ]; then
		p="$(program --python "$2")"
		# Not a link: a python3 of a venv finds its packages by the path it is started with.
		printf '#!/bin/sh\nexec '\''%s'\'' "$@"\n' "${p//\'/$quote}" >"${bin}/python3"
		chmod +x "${bin}/python3"
	fi
	# Asked at the top, where the suites run: PATH may have relative entries.
	# shellcheck disable=SC2016  # expanded by the bash that is asked
	bv="$(cd "$TOP" && PATH="$path" bash -c 'echo "$BASH_VERSION"' 2>/dev/null)" || bv=
	pv="$(cd "$TOP" && PATH="$path" python3 -c 'import platform; print(platform.python_version())' 2>/dev/null)" || pv=
	if [ -z "$bv" ]; then die "cannot run ${b:-bash} (not a bash?)"; fi
	if [ -z "$pv" ]; then die "cannot run ${p:-python3} (not a python3?)"; fi
	ENV_BIN+=("$bin")
	ENV_BASH+=("$b")
	ENV_PYTHON+=("$p")
	ENV_VERSIONS+=("${bv} ${pv}")
	ENV_TEXT+=("bash ${bv%%(*}${b:+ ($b)}, python3 ${pv}${p:+ ($p)}")
}

if [ "$MATRIX" -eq 1 ]; then
	add_env "" ""
	add_env /bin/bash /usr/bin/python3
else
	add_env "$WANT_BASH" "$WANT_PYTHON"
fi

# The suites that git ignores, NUL-separated: they are in no commit, and `git status` does not list them.
# (Not in a command substitution: bash 3.2 runs the ERR trap there also when the failure is expected.)
rc=0
printf '%s\0' "${FOUND[@]}" >"${WORK}/found"
git -C "$TOP" check-ignore -z --stdin <"${WORK}/found" >"${WORK}/ignored" || rc=$?
if [ "$rc" -gt 1 ]; then die "git check-ignore failed in ${TOP}"; fi

# state FILE: into FILE, what identifies the version under test: HEAD, the paths with changes, the
# changes of tracked files, and the target and checksum of each untracked file and ignored suite.
state() {
	local f
	git -C "$TOP" ls-files -z --others --exclude-standard --full-name >"${WORK}/untracked" ||
		die "git could not list the untracked files of ${TOP}"
	{
		git -C "$TOP" rev-parse HEAD
		git --no-optional-locks -C "$TOP" status --porcelain --untracked-files=all
		git --no-optional-locks -C "$TOP" diff HEAD --no-ext-diff --no-textconv --binary
		cat "${WORK}/untracked" "${WORK}/ignored" >"${WORK}/files"
		while IFS= read -r -d '' f; do
			if [ -L "${TOP}/${f}" ]; then readlink "${TOP}/${f}" || echo "not readable"; fi
			if [ -f "${TOP}/${f}" ]; then
				cksum <"${TOP}/${f}" 2>/dev/null || echo "not readable"
			fi
		done <"${WORK}/files"
	} >"$1" || die "git could not tell the state of ${TOP}"
}
state "${WORK}/before"
CHANGES="$(git --no-optional-locks -C "$TOP" status --porcelain --untracked-files=all)" || die "git status failed in ${TOP}"
while IFS= read -r -d '' f; do
	CHANGES="${CHANGES}${CHANGES:+
}!! ${f} (a suite that git ignores)"
done <"${WORK}/ignored"

# Running ----------------------------------------------------------------------------------------

# One run is a suite in an environment. They are numbered in the order of the report.
RUN_SUITE=()
RUN_ENV=()
RUN_RC=()
RUN_SECS=()
RUN_WHY=()
RUN_PASSED=()
for suite in "${FOUND[@]}"; do
	e=0
	while [ "$e" -lt "${#ENV_BIN[@]}" ]; do
		RUN_SUITE+=("$suite")
		RUN_ENV+=("$e")
		RUN_RC+=("")
		RUN_SECS+=("")
		RUN_WHY+=("")
		RUN_PASSED+=("")
		e=$((e + 1))
	done
done

# What starts a suite (or another check): python3, which becomes its bash (the same process).
# - In a session of its own, so also a process group. Ctrl-C goes to the whole group in front of the
#   terminal: the suite would end at once, and what it had started with & (which ignores INT) would stay,
#   with nothing to find it by. Without a terminal, reading /dev/tty fails; it cannot stop the suite.
# - A child started with & ignores INT and QUIT and passes that on, and a suite that sends itself an INT
#   then fails. bash 3.2 cannot set them back. python3 itself starts with PIPE and XFSZ ignored.
# - With the PATH that it is given: a python3 that is a shim (pyenv) puts its own directory first.
LAUNCH='import os, signal, sys
if os.getpgrp() != os.getpid():
    os.setsid()
for name in ("SIGINT", "SIGQUIT", "SIGPIPE", "SIGXFSZ"):
    signal.signal(getattr(signal, name), signal.SIG_DFL)
os.environ["PATH"] = sys.argv[1]
os.execvp(sys.argv[2], sys.argv[2:])'

# launch ENV LOG COMMAND...: start COMMAND in the background, in an environment, with its output in LOG.
launch() {
	local e="$1" log="$2"
	shift 2
	(
		unset PYTHON TEST_BASH
		if [ -n "${ENV_BIN[$e]}" ]; then export PATH="${ENV_BIN[$e]}:${PATH}"; fi
		if [ -n "${ENV_BASH[$e]}" ]; then export TEST_BASH="${ENV_BASH[$e]}"; fi
		if [ -n "${ENV_PYTHON[$e]}" ]; then export PYTHON="${ENV_PYTHON[$e]}"; fi
		export TEST_ALL_TOP="$TOP"
		cd "$TOP" || exit 126
		exec "$LAUNCHER" -I -c "$LAUNCH" "$PATH" "$@"
	) </dev/null >"$log" 2>&1 &
}

# judge RUN LOG: read the output of a finished run; set WHY (empty: it passed), PASSED (empty: no result
# line), COUNTS, SKIPS and FAILED_COUNT. The checks that failed or were skipped go into
# WORK/names, as "FAIL<TAB>name" and "skip<TAB>line".
judge() {
	local rc="${RUN_RC[$1]}" ok fail skip found failed
	: >"${WORK}/names"
	# The awk of macOS ends a line at a NUL byte: a FAIL line after one would not be seen.
	LC_ALL=C tr -d '\000' <"$2" | LC_ALL=C awk -v names="${WORK}/names" '
		/^  ok +- / { ok++ }
		/^  FAIL +- / { fail++; name = $0; sub(/^  FAIL +- /, "", name); print "FAIL\t" name >names }
		/^ +\(?[Ss][Kk][Ii][Pp]([Pp][Ee][Dd])?[ :]/ {
			skip++; name = $0; sub(/^ +/, "", name); print "skip\t" name >names
		}
		/^passed: [0-9]+, failed: [0-9]+$/ || /^passed: [0-9]+  failed: [0-9]+$/ ||
		/^[0-9]+ passed, [0-9]+ failed$/ || /^passed=[0-9]+ failed=[0-9]+$/ {
			line = $0
			gsub(/[^0-9]+/, " ", line)
			split(line, n, " ")
			found = 1
		}
		END { print ok + 0, fail + 0, skip + 0, found + 0, n[1] + 0, n[2] + 0 }' >"${WORK}/counts"
	read -r ok fail skip found PASSED failed <"${WORK}/counts"
	WHY=
	if [ "$rc" -eq 77 ]; then
		WHY="; the whole suite was skipped (exit 77)"
	elif [ "$rc" -ne 0 ]; then
		WHY="; exit ${rc}"
	fi
	if [ "$found" -eq 0 ]; then
		PASSED=
		if [ "$rc" -ne 77 ]; then WHY="${WHY}; no result line"; fi
		COUNTS="ok=${ok} FAIL=${fail}"
	else
		if [ "$failed" -ne 0 ]; then WHY="${WHY}; failed is ${failed}"; fi
		if [ "$PASSED" -eq 0 ]; then WHY="${WHY}; no check passed"; fi
		if [ "$ok" -ne "$PASSED" ]; then WHY="${WHY}; ${ok} ok lines, but passed is ${PASSED}"; fi
		if [ "$fail" -ne "$failed" ]; then WHY="${WHY}; ${fail} FAIL lines, but failed is ${failed}"; fi
		COUNTS="passed=${PASSED} failed=${failed}"
	fi
	WHY="${WHY#; }"
	SKIPS="$skip"
	FAILED_COUNT="$failed"
}

# label RUN: the suite, with the number of its environment if there are two.
label() {
	if [ "${#ENV_BIN[@]}" -gt 1 ]; then
		printf '[%s] %s' "$((RUN_ENV[$1] + 1))" "${RUN_SUITE[$1]}"
	else
		printf '%s' "${RUN_SUITE[$1]}"
	fi
}

# record RUN VERDICT: the lines of --record for a run that judge has just read.
record() {
	local at failed="-" kind text
	at="$((RUN_ENV[$1] + 1))"$'\t'"${RUN_SUITE[$1]}"
	if [ -n "$PASSED" ]; then failed="$FAILED_COUNT"; fi
	{
		printf 'suite\t%s\t%s\t%s\t%s\t%s\n' "$at" "$2" \
			"${PASSED:--}" "$failed" "${WHY:--}"
		while IFS= read -r text; do
			kind="${text%%$'\t'*}"
			printf '%s\t%s\t%s\n' "$kind" "$at" "${text#*$'\t'}"
		done <"${WORK}/names"
	} >>"${WORK}/record"
}

# report RUN: the line of a finished run, with the checks that it skipped.
SKIP_LINES=0
report() {
	local log="${WORK}/$1.log" verdict=PASS
	judge "$1" "$log"
	RUN_WHY[$1]="$WHY"
	RUN_PASSED[$1]="$PASSED"
	if [ -n "$WHY" ]; then verdict=FAIL; fi
	if [ -n "$RECORD" ]; then record "$1" "$verdict"; fi
	echo "${verdict}  $(label "$1")  ${COUNTS}  ${RUN_SECS[$1]}s${WHY:+  <- ${WHY}}"
	if [ "$SKIPS" -gt 0 ]; then
		SKIP_LINES=$((SKIP_LINES + SKIPS))
		LC_ALL=C awk '/^skip\t/ { sub(/^skip\t/, ""); print "        " $0 }' "${WORK}/names"
	fi
}

# run_all LIMIT SUFFIX RUN...: run these, at most LIMIT at the same time, each with its output in
# RUN.SUFFIX. With the suffix "log", report each one as soon as all those before it are reported.
NEXT=0
run_all() {
	local limit="$1" suffix="$2" live i k rc
	shift 2
	local pids=() runs=() since=() keep_pids keep_runs keep_since
	while [ $# -gt 0 ] || [ "${#pids[@]}" -gt 0 ]; do
		while [ $# -gt 0 ] && [ "${#pids[@]}" -lt "$limit" ]; do
			launch "${RUN_ENV[$1]}" "${WORK}/$1.${suffix}" bash "${RUN_SUITE[$1]}"
			pids+=("$!")
			runs+=("$1")
			since+=("$SECONDS")
			shift
		done
		sleep 0.1
		live=" $(jobs -rp | LC_ALL=C tr '\n' ' ')"
		keep_pids=() keep_runs=() keep_since=()
		k=0
		while [ "$k" -lt "${#pids[@]}" ]; do
			i="${runs[$k]}"
			case "$live" in
				*" ${pids[$k]} "*)
					keep_pids+=("${pids[$k]}")
					keep_runs+=("$i")
					keep_since+=("${since[$k]}")
					;;
				*)
					rc=0
					wait "${pids[$k]}" 2>/dev/null || rc=$?
					RUN_RC[i]="$rc"
					RUN_SECS[i]=$((SECONDS - since[k]))
					;;
			esac
			k=$((k + 1))
		done
		pids=(${keep_pids[@]+"${keep_pids[@]}"})
		runs=(${keep_runs[@]+"${keep_runs[@]}"})
		since=(${keep_since[@]+"${keep_since[@]}"})
		if [ "$suffix" = log ]; then
			while [ "$NEXT" -lt "${#RUN_SUITE[@]}" ] && [ -n "${RUN_RC[$NEXT]}" ]; do
				report "$NEXT"
				NEXT=$((NEXT + 1))
			done
		fi
	done
}

# The order to start in: a long suite that starts last keeps all the others waiting. The size of the
# file stands for its time; the suites at the top come first (test-install-grid.sh is short and slow).
i=0
: >"${WORK}/sizes"
while [ "$i" -lt "${#RUN_SUITE[@]}" ]; do
	size="$(LC_ALL=C wc -c <"${TOP}/${RUN_SUITE[$i]}")"
	case "${RUN_SUITE[$i]}" in */*) first=0 ;; *) first=1 ;; esac
	echo "$first $((size)) $i" >>"${WORK}/sizes"
	i=$((i + 1))
done
LC_ALL=C sort -k1,1nr -k2,2nr -k3,3n "${WORK}/sizes" >"${WORK}/order"
ORDER=()
while read -r _ _ i; do ORDER+=("$i"); done <"${WORK}/order"

echo "${SELF_NAME}: ${TOP}"
e=0
while [ "$e" -lt "${#ENV_BIN[@]}" ]; do
	if [ "${#ENV_BIN[@]}" -gt 1 ]; then echo "  [$((e + 1))] ${ENV_TEXT[$e]}"; else echo "  ${ENV_TEXT[$e]}"; fi
	e=$((e + 1))
done
echo "  ${#FOUND[@]} suites, ${#RUN_SUITE[@]} runs, up to ${JOBS} at the same time"
if [ "$MATRIX" -eq 1 ] && [ "${ENV_VERSIONS[0]}" = "${ENV_VERSIONS[1]}" ]; then
	echo "NOTE: both environments have the same versions"
fi
echo
run_all "$JOBS" log "${ORDER[@]}"

# Once more, alone: load can make a suite fail.
FAILED=()
i=0
while [ "$i" -lt "${#RUN_SUITE[@]}" ]; do
	if [ -n "${RUN_WHY[$i]}" ]; then FAILED+=("$i"); fi
	i=$((i + 1))
done

# show LOG: the output of a run, without its ok lines (but with those near the end: a suite that broke
# off stopped after the last one).
show() {
	local total
	total="$(LC_ALL=C awk 'END { print NR }' "$1")"
	LC_ALL=C awk -v total="$total" '
		/^  ok +- / && NR <= total - 5 { left++; next }
		{ print "    | " $0 }
		END { if (left) print "    (" left " ok lines left out)" }' "$1"
}

NOTES=()
for i in ${FAILED[@]+"${FAILED[@]}"}; do
	echo
	echo "=== $(label "$i"): ${RUN_WHY[$i]}"
	log="${WORK}/${i}.log"
	NOTES[i]=
	if [ "$JOBS" -gt 1 ] && [ "${#RUN_SUITE[@]}" -gt 1 ]; then
		run_all 1 again "$i"
		judge "$i" "${WORK}/${i}.again"
		if [ -n "$WHY" ]; then
			NOTES[i]="failed again alone"
			echo "    failed again alone: ${WHY} (the output of that run)"
			log="${WORK}/${i}.again"
		else
			NOTES[i]="failed only in parallel"
			echo "    failed only in parallel: it passed alone (the output of the run that failed)"
		fi
	fi
	show "$log"
done
if [ -n "$RECORD" ]; then cat "${WORK}/record" >"$RECORD" || die "cannot write ${RECORD}"; fi

# The other checks -------------------------------------------------------------------------------

CHECKS=0
FAILED_CHECKS=()
# failed_check NAME STATUS LOG: count a check that failed, and print its output.
failed_check() {
	FAILED_CHECKS+=("$1: exit $2")
	LC_ALL=C awk '{ print "    | " $0 }' "$3"
}
# check NAME ENV COMMAND...: run COMMAND from the top, in an environment. It passes with exit status 0.
check() {
	local name="$1" e="$2" rc=0 began="$SECONDS" log
	shift 2
	CHECKS=$((CHECKS + 1))
	log="${WORK}/check${CHECKS}.log"
	launch "$e" "$log" "$@"
	wait "$!" || rc=$?
	if [ "$rc" -eq 0 ]; then
		echo "PASS  ${name}  $((SECONDS - began))s"
	else
		echo "FAIL  ${name}  $((SECONDS - began))s  <- exit ${rc}"
		failed_check "$name" "$rc" "$log"
	fi
}

# git_list FILE ARGS...: the output of git with these arguments, at the top, into FILE.
git_list() {
	local out="$1"
	shift
	git --no-optional-locks --literal-pathspecs -C "$TOP" "$@" >"$out" || die "git $1 failed in ${TOP}"
}

SYNTAX='import sys
bad = 0
with open(sys.argv[1], "rb") as f:
    paths = [p for p in f.read().split(b"\0") if p]
for path in paths:
    try:
        with open(path, "rb") as f:
            compile(f.read(), path, "exec", dont_inherit=True)
    except (OSError, SyntaxError, ValueError, RecursionError) as e:
        bad = 1
        print("%s: %s: %s" % (path.decode("utf-8", "backslashreplace"), type(e).__name__, e))
sys.exit(bad)'

if [ "$ALL_CHECKS" -eq 1 ]; then
	echo
	echo "Other checks (old version: $(git -C "$TOP" rev-parse --short "$OLD"), from ${BASE})"

	SKILLS=(${NAMES[@]+"${NAMES[@]}"})
	if [ "${#SKILLS[@]}" -eq 0 ]; then
		git_list "${WORK}/changed" diff -z --name-only --no-renames --no-ext-diff "$OLD" -- skills
		git_list "${WORK}/new" ls-files -z --others --exclude-standard --full-name -- skills
		cat "${WORK}/new" >>"${WORK}/changed"
		while IFS= read -r -d '' f; do
			f="${f#skills/}"
			f="${f%%/*}"
			# One that is gone, is spelled in another way now, or is a link or a file, has no script to check.
			if ! in_skills "$f" || [ ! -d "${TOP}/skills/${f}" ] || [ -L "${TOP}/skills/${f}" ]; then continue; fi
			seen=0
			for n in ${SKILLS[@]+"${SKILLS[@]}"}; do
				if [ "$n" = "$f" ]; then seen=1; fi
			done
			if [ "$seen" -eq 0 ]; then SKILLS+=("$f"); fi
		done <"${WORK}/changed"
	fi
	if [ "${#SKILLS[@]}" -eq 0 ]; then
		echo "----  shellcheck-diff.sh: not run, no skill differs from the old version"
	else
		check "shellcheck-diff.sh (${SKILLS[*]})" 0 bash shellcheck-diff.sh --base "$OLD" -- "${SKILLS[@]}"
	fi

	check "placeholder-diff.py" 0 python3 placeholder-diff.py --base "$OLD"

	# A copy of the index, where the untracked files are known: git diff leaves them out otherwise.
	INDEX="$(git -C "$TOP" rev-parse --path-format=absolute --git-path index)"
	if [ -f "$INDEX" ]; then cp "$INDEX" "${WORK}/index"; fi
	# shellcheck disable=SC2016  # expanded by the bash that is started
	check "git diff --check" 0 env GIT_INDEX_FILE="${WORK}/index" bash -c '
		git -c advice.addEmbeddedRepo=false add --intent-to-add -- . || exit
		exec git --no-optional-locks diff --no-color --no-ext-diff --no-textconv --check "$1"' _ "$OLD"

	files=()
	if [ "${#NAMES[@]}" -gt 0 ]; then
		for n in "${NAMES[@]}"; do files+=("skills/${n}"); done
	fi
	git_list "${WORK}/tracked" ls-files -z --cached --others --exclude-standard --full-name \
		-- ${files[@]+"${files[@]}"}
	: >"${WORK}/python"
	count=0
	while IFS= read -r -d '' f; do
		case "$f" in *.py) ;; *) continue ;; esac
		if [ -f "${TOP}/${f}" ] && [ ! -L "${TOP}/${f}" ]; then
			printf '%s\0' "$f" >>"${WORK}/python"
			count=$((count + 1))
		fi
	done <"${WORK}/tracked"
	e=0
	while [ "$e" -lt "${#ENV_BIN[@]}" ]; do
		check "Python syntax (${count} files, python3 ${ENV_VERSIONS[$e]##* })" "$e" \
			python3 -I -B -W ignore -c "$SYNTAX" "${WORK}/python"
		e=$((e + 1))
	done

	# Renames stay renames: as two files, all their lines would differ with and without -w.
	for f in "" -w; do
		rc=0
		GIT_INDEX_FILE="${WORK}/index" git --no-optional-locks -C "$TOP" diff --no-color --no-ext-diff \
			--no-textconv --find-renames --numstat ${f:+"$f"} "$OLD" >"${WORK}/numstat${f}" 2>"${WORK}/numstat.err" || rc=$?
		if [ "$rc" -ne 0 ]; then
			CHECKS=$((CHECKS + 1))
			echo "FAIL  lines that differ in white space only  <- exit ${rc}"
			failed_check "lines that differ in white space only" "$rc" "${WORK}/numstat.err"
			: >"${WORK}/numstat"
			: >"${WORK}/numstat-w"
			break
		fi
	done
	LC_ALL=C awk '
		FILENAME == ARGV[1] { same[$0] = 1; next }
		!($0 in same) { sub(/^[^\t]*\t[^\t]*\t/, ""); print "NOTE: lines that differ in white space only: " $0 }
	' "${WORK}/numstat-w" "${WORK}/numstat"
fi

# The summary ------------------------------------------------------------------------------------

echo
total=0
i=0
while [ "$i" -lt "${#RUN_SUITE[@]}" ]; do
	total=$((total + ${RUN_PASSED[$i]:-0}))
	i=$((i + 1))
done
if [ "$MATRIX" -eq 1 ]; then
	i=0
	while [ "$i" -lt "${#RUN_SUITE[@]}" ]; do
		if [ "${RUN_PASSED[$i]:-none}" != "${RUN_PASSED[$((i + 1))]:-none}" ]; then
			echo "NOTE: ${RUN_SUITE[$i]} passed ${RUN_PASSED[$i]:-no} checks in [1] and ${RUN_PASSED[$((i + 1))]:-no} in [2]"
		fi
		i=$((i + 2))
	done
fi
for i in ${FAILED[@]+"${FAILED[@]}"}; do
	echo "FAILED: $(label "$i"): ${RUN_WHY[$i]}${NOTES[$i]:+ (${NOTES[$i]})}"
done
for f in ${FAILED_CHECKS[@]+"${FAILED_CHECKS[@]}"}; do echo "FAILED: ${f}"; done
echo "runs: $((${#RUN_SUITE[@]} - ${#FAILED[@]})) passed, ${#FAILED[@]} failed; checks: ${total} passed; skip lines: ${SKIP_LINES}; ${SECONDS}s"
if [ "$ALL_CHECKS" -eq 1 ]; then
	echo "other checks: $((CHECKS - ${#FAILED_CHECKS[@]})) passed, ${#FAILED_CHECKS[@]} failed"
fi
if [ -z "$CHANGES" ]; then
	echo "commit: ${HEAD_SHA} (no uncommitted changes)"
else
	echo "commit: ${HEAD_SHA} with uncommitted changes:"
	LC_ALL=C awk '{ print "    " $0 }' <<<"$CHANGES"
fi
state "${WORK}/after"
if ! cmp -s "${WORK}/before" "${WORK}/after"; then
	echo "WARNING: HEAD or the uncommitted changes moved during the run: these counts are of no single version"
fi
if [ "${#FAILED[@]}" -gt 0 ] || [ "${#FAILED_CHECKS[@]}" -gt 0 ]; then exit 1; fi
