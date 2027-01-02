#!/usr/bin/env bash
#
# release-bump.sh — the mechanical half of the release-bump skill: find the
# files that carry the plugin version, bump them, keep the readme.txt
# changelog in step with the PRs merged since the previous release, and push
# the release tag to the canonical remote.
#
# Written for bash 3.2 (macOS /bin/bash): no associative arrays, no mapfile.
# Needs git, awk, jq and gh (prs / check only).
#
# Subcommands (run from anywhere inside the plugin repository):
#
#   Global options, accepted before or after the subcommand:
#     --plugin <dir>        the plugin directory, relative to the repository
#                           root (env RELEASE_BUMP_PLUGIN_DIR). Default: the
#                           root when a root *.php has a 'Plugin Name:'
#                           header, else the one directory up to two levels
#                           down (plugins/<slug>/, <slug>/) that holds such a
#                           file and a readme.txt; more than one is refused.
#                           In a plugin directory, version lines, readme.txt,
#                           package.json, the .pot check and the PR kinds are
#                           all read inside that directory.
#     --tag-prefix <p>      release tags are <p><x.y.z> (env
#                           RELEASE_BUMP_TAG_PREFIX), e.g. v or pro-v when the
#                           deploy workflow strips it. Default: none.
#
#   detect [--version <new>]
#       Print the repository facts the skill needs, one KEY=value per line:
#       the main plugin file and its directory, the readme, the current
#       version, the tag prefix, the previous release tag, the changelog
#       heading style, the default branch, the canonical remote (upstream
#       when it exists, else origin), the GitHub repo, the release branch
#       and tag for <new>; then a
#       CARRIER line for every line that holds the version and is rewritten
#       by `bump`, and a MENTION line for every other line that contains the
#       version string and is left alone (docblock @since lines and changelog
#       headings are history and are not even listed). A docblock @version is
#       a carrier only in a PHP file that holds another carrier (the plugin
#       header, or the main class $version); elsewhere it is a class's own
#       version and is not listed either. With a plugin directory, only the
#       files in it can be carriers; the repository root's own files (root
#       package.json, CLAUDE.md) are listed as MENTION, and other directories
#       (another plugin of the monorepo) are not searched.
#       Last, a POT line for every .pot of the plugin that git tracks: the
#       file, the line and the value of its Project-Id-Version ('-' and a
#       remark when it has none or cannot be read). Its version may be an
#       older one; `bump` sets it when the value ends in a version.
#
#   prs [--since <tag>] [--changelog-ref <ref>] [--skip <n,n,...>]
#       List the PRs merged into the default branch after <since> (default:
#       the previous release tag), as TSV:
#         number  kind  merge-sha  issues  referenced  title
#       kind is docs when every changed file is documentation (docs/, *.md,
#       .claude/), ci when every file is under .github/, else code. With a
#       plugin directory only its files count, and a PR that changes nothing
#       in it is outside.
#       referenced says whether the newest changelog block of readme.txt at
#       <changelog-ref> (default: the release branch when exactly one exists
#       on the canonical remote, else the working tree) mentions #<number> or
#       one of the PR's linked issues; skip for numbers given with --skip.
#
#   bump <version> [--date <YYYY-MM-DD>] [--entries <file>]
#        [--upgrade-notice <file>] [--allow-dirty]
#       Rewrite every carrier from the current version to <version>, update
#       package.json / package-lock.json through `npm version` when they
#       exist, and insert the changelog heading `= <version> - <date> =`
#       (date: today) with the bullets of <file> at the top of == Changelog ==.
#       When the newest existing heading has no date (`= x.y.z =`), the new
#       one has none either and --date is ignored.
#       (Files are given as absolute paths, or relative to the repository root.)
#       The version at the end of the Project-Id-Version of every .pot that
#       `check` looks at is set too, also when it is not the current one (a
#       NOTE then shows the old value: the POT may be out of date, or belong to
#       a library that is shipped with the plugin). Nothing
#       else in the .pot changes: this is no regen. A value that does not end
#       in a version, and a .pot without one, are left alone with a NOTE. .po
#       and .mo files are not looked at.
#       With --upgrade-notice, `= <version> =` and the text of that file go
#       above the newest entry of the readme's Upgrade Notice; a readme
#       without that section, or whose notices have bold lines as headings
#       (they stop being headings next to a `= ... =`), is left alone with a NOTE.
#       Refuses, before anything is written, when the changelog heading (or,
#       with --upgrade-notice, the notice) already exists, the text of the
#       notice is empty, has a line that would be read as a heading or a line
#       break other than LF and CRLF, a .pot cannot be read or written, or the
#       tree is dirty.
#
#   add-entries <file> [--version <x.y.z>]
#       Append the bullets of <file> to the changelog block of <version>
#       (default: the newest heading). Lines already in the block are skipped,
#       so re-running with the same file is harmless.
#
#   check [--since <tag>] [--skip <n,n,...>]
#       What the bump PR needs before it merges, against the current checkout:
#       every carrier holds the same version (and so do the two version lines
#       of a package-lock.json that git tracks), that version has a changelog
#       heading, every code PR since <since> is referenced in it, the branch
#       is not behind the canonical default branch, and whether translation
#       calls were changed since <since> without the .pot being regenerated
#       after them (both read at HEAD, so a regen on the release branch counts;
#       a commit that changes only the header of the .pot is not a regen).
#       Warns, without changing the exit code, when the Upgrade Notice has a
#       heading for the version <since> was released at and none for this one,
#       and when the Project-Id-Version of a tracked .pot does not end in this
#       version. Exit 1 when something needs attention.
#
#   tag <version> [--remote <name>] [--dry-run]
#       Create the lightweight tag <tag-prefix><version> at HEAD and push it
#       to the canonical remote only (never to a fork). Refuses a `v` on
#       <version> itself, a dirty
#       tree, a HEAD that is not the remote's default branch tip, carriers
#       that do not hold <version>, a missing changelog heading and a tag that
#       already exists locally or on the remote.
#
# Why these rules are baked in rather than typed each time:
#   - A `v`-prefixed tag yields an empty GitHub Release body when the deploy
#     workflow extracts the changelog with `awk /^= <TAG> /` against readme.txt
#     (Japanized-for-WooCommerce v2.9.14 had to be edited by hand). A prefix
#     is only added when it is asked for (--tag-prefix), for workflows that
#     strip it (`${GITHUB_REF_NAME#v}`).
#   - A monorepo (plugins/<free>/ and plugins/<pro>/) can hold two plugins
#     at the same version: a repository-wide search would bump the other
#     plugin's constant and count its PRs (cart-bridge-jp 1.0.1 was bumped by
#     hand because the script only looked at the root).
#   - The fork has the same deploy workflow but no SVN secrets; a tag pushed
#     there only produces a failed run.
#   - `@since x.y.z` docblocks hold the version a feature shipped in and must
#     never be bumped; a plain search-and-replace of the version would hit them.
#   - A fix PR merged after the bump PR was opened has no changelog line unless
#     somebody notices (2.9.17: #228 and #230 were both added after the fact).
set -euo pipefail

# Every awk runs under LC_ALL=C, one call at a time (not exported: git, gh and
# npm keep the user's locale). In a UTF-8 locale macOS awk stops (exit 2:
# "towc: multibyte conversion failure", or "illegal byte sequence" in tolower)
# at the first regex match, tolower, or split or gsub by a regex on a line that
# is not valid UTF-8: one Latin-1 byte in readme.txt cut the changelog block
# short (prs) and left a bump with the versions rewritten and no changelog
# heading, and one in a tag name stopped previous_tag. The programs want bytes
# anyway: their non-ASCII patterns (バージョン, ：) are byte sequences, never in
# a bracket expression.

# this file, absolute: the script cds to the repository root before usage runs
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
usage() { sed -n '2,/^set -euo pipefail$/p' "$SELF" | sed '$d' | sed 's/^# \{0,1\}//'; }

die() { echo "release-bump: $*" >&2; exit 2; }

TAB="$(printf '\t')"

# --- repository facts ------------------------------------------------------

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
cd "$ROOT"

canonical_remote() {
	if git remote get-url upstream >/dev/null 2>&1; then echo upstream; else echo origin; fi
}

default_branch() { # $1 = remote
	local b
	b="$(git symbolic-ref --short "refs/remotes/$1/HEAD" 2>/dev/null || true)"
	if [ -n "$b" ]; then echo "${b#"$1"/}"; return; fi
	for b in main master; do
		if git show-ref --verify --quiet "refs/remotes/$1/$b"; then echo "$b"; return; fi
	done
	echo main
}

gh_repo() { # $1 = remote -> owner/repo
	git remote get-url "$1" 2>/dev/null \
		| sed -E 's#^(https?://[^/]+/|git@[^:]+:|ssh://git@[^/]+/)##; s#\.git$##; s#/$##'
}

# Set by the global options (or their environment variables) in main.
PLUGIN_DIR_ARG="${RELEASE_BUMP_PLUGIN_DIR:-}"
OTHER_DIRS=""
OTHER_EXCLUDES=()
POT_PATHS=()
TAG_PREFIX="${RELEASE_BUMP_TAG_PREFIX:-}"
# Set by resolve_plugin: the plugin directory ("" for the root, else "dir/"),
# the main plugin file and the readme, all relative to the repository root.
PDIR=""
PLUGIN=""
README="readme.txt"

# The first *.php directly in $1 ("" or "dir/") with a Plugin Name header.
plugin_file_in() {
	local f
	for f in "$1"*.php; do
		[ -f "$f" ] || continue
		if grep -qE '^[[:space:]]*\*?[[:space:]]*Plugin Name:' "$f"; then echo "$f"; return; fi
	done
	return 1
}

# A directory argument as a path relative to the root without ./ or a
# trailing slash ("" for the root). Refuses one that leaves the repository.
normalize_dir() {
	local d="$1" abs root
	if [ "${d#/}" != "$d" ]; then
		abs="$(cd "$d" 2>/dev/null && pwd -P)" || die "--plugin: no directory $1"
		root="$(pwd -P)"
		case "$abs" in
			"$root") d="" ;;
			"$root"/*) d="${abs#"$root"/}" ;;
			*) die "--plugin: $1 is outside the repository" ;;
		esac
	fi
	while [ "${d#./}" != "$d" ]; do d="${d#./}"; done
	while [ "${d%/}" != "$d" ]; do d="${d%/}"; done
	[ "$d" != . ] || d=""
	case "/$d/" in */../*|*/./*) die "--plugin: $1 must be a path inside the repository without . or .. parts" ;; esac
	printf '%s' "$d"
}

# Directories one or two levels down (plugins/<slug>, <slug>) that hold a
# readme.txt and a *.php with a Plugin Name header. Dependencies, tests,
# build output and dot directories (.claude/ skill templates are plugins
# too) are not candidates.
plugin_dir_candidates() {
	git ls-files -- '*.php' \
		| LC_ALL=C awk -F/ 'NF == 2 || NF == 3 { d = $1; for (i = 2; i < NF; i++) d = d "/" $i; print d }' \
		| sort -u \
		| { grep -vE '(^|/)(vendor|node_modules|tests?|dist|build)(/|$)|(^|/)\.' || true; } \
		| while IFS= read -r d; do
			[ -f "$d/readme.txt" ] || continue
			plugin_file_in "$d/" >/dev/null || continue
			echo "$d"
		done
}

# The Text Domain header of a plugin file ("" when it has none).
text_domain_of() { # $1 = plugin file
	grep -E '^[[:space:]]*\*?[[:space:]]*Text Domain:' "$1" | head -1 \
		| sed -E 's/^.*Text Domain:[[:space:]]*//; s/[[:space:]]*$//'
}

# Directories below the plugin directory that hold another plugin: a *.php
# with a Plugin Name header and a Text Domain other than this plugin's. Its
# strings go to its own POT and its version is its own, so the PR kinds, the
# carriers and the translation check leave it out (Japanized for WooCommerce
# keeps the server plugin plugins/artws-security-hub/ in the repository: its
# calls asked 3.1.0 for a POT regen and its PR for a changelog line). One
# with the same Text Domain, or none, still counts: its strings may be in
# this plugin's POT. One directory per line, with a trailing slash.
other_plugin_dirs() {
	local own f td d
	own="$(text_domain_of "$PLUGIN")"
	{ git grep -lE '^[[:space:]]*\*?[[:space:]]*Plugin Name:' -- "${PDIR}*.php" 2>/dev/null || true; } \
		| { grep -vE '(^|/)(vendor|node_modules)/' || true; } \
		| while IFS= read -r f; do
			[ "$f" != "$PLUGIN" ] || continue
			d="$(dirname "$f")/"
			[ "$d" != "${PDIR:-./}" ] || continue
			td="$(text_domain_of "$f")"
			[ -n "$td" ] && [ "$td" != "$own" ] || continue
			echo "$d"
		done | sort -u
}

# OTHER_DIRS from other_plugin_dirs(), and OTHER_EXCLUDES: pathspecs that
# leave them out (expand as ${OTHER_EXCLUDES[@]+"${OTHER_EXCLUDES[@]}"} for
# bash 3.2 with set -u).
find_other_plugins() {
	local d
	OTHER_DIRS="$(other_plugin_dirs)"
	OTHER_EXCLUDES=()
	while IFS= read -r d; do
		if [ -n "$d" ]; then OTHER_EXCLUDES+=(":(exclude)${d%/}"); fi
	done <<OTHERS
$OTHER_DIRS
OTHERS
}

# Whether a path (relative to the root) is in another plugin's directory.
in_other_plugin() { # $1 = path
	local d
	[ -n "$OTHER_DIRS" ] || return 1
	while IFS= read -r d; do
		case "$1" in "$d"*) return 0 ;; esac
	done <<OTHERS
$OTHER_DIRS
OTHERS
	return 1
}

resolve_plugin() {
	local d pd list n
	if [ -n "${RELEASE_BUMP_PLUGIN_FILE:-}" ]; then
		[ -f "$RELEASE_BUMP_PLUGIN_FILE" ] || die "RELEASE_BUMP_PLUGIN_FILE not found: $RELEASE_BUMP_PLUGIN_FILE"
		PLUGIN="${RELEASE_BUMP_PLUGIN_FILE#./}"
		d="$(dirname "$PLUGIN")"; [ "$d" != . ] || d=""
		if [ -n "$PLUGIN_DIR_ARG" ]; then
			pd="$(normalize_dir "$PLUGIN_DIR_ARG")"
			[ "$pd" = "$d" ] || die "RELEASE_BUMP_PLUGIN_FILE ($PLUGIN) is not in --plugin $PLUGIN_DIR_ARG"
		fi
		PDIR="${d:+$d/}"
	elif [ -n "$PLUGIN_DIR_ARG" ]; then
		d="$(normalize_dir "$PLUGIN_DIR_ARG")"
		[ -z "$d" ] || [ -d "$d" ] || die "--plugin: no directory $PLUGIN_DIR_ARG"
		PDIR="${d:+$d/}"
		PLUGIN="$(plugin_file_in "$PDIR")" || die "no *.php with a 'Plugin Name:' header in ${d:-the repository root}"
	elif PLUGIN="$(plugin_file_in "")"; then
		PDIR=""
	else
		list="$(plugin_dir_candidates)"
		n="$(printf '%s\n' "$list" | grep -c . || true)"
		case "$n" in
			0) die "no root *.php with a 'Plugin Name:' header and no plugins/<slug>/ with one and a readme.txt (pass --plugin <dir>)" ;;
			1) PDIR="$list/"; PLUGIN="$(plugin_file_in "$PDIR")" ;;
			*) die "more than one plugin directory, pass --plugin <dir>: $(printf '%s' "$list" | tr '\n' ' ')" ;;
		esac
	fi
	README="${PDIR}readme.txt"
	find_other_plugins
	# the .pot files of this plugin: not those of dependencies, builds and another
	# plugin below the plugin directory
	POT_PATHS=("${PDIR}*.pot" ":!${PDIR}vendor" ":!${PDIR}node_modules" ":!${PDIR}dist" ${OTHER_EXCLUDES[@]+"${OTHER_EXCLUDES[@]}"})
}

# Prints "date" when the newest changelog heading is `= x.y.z - <date> =` (or
# there is none yet) and "bare" when it is `= x.y.z =`: a new heading follows
# the readme's own style (cart-bridge-jp writes no dates).
heading_style() {
	LC_ALL=C awk '/^== Changelog ==/ { f = 1; next }
		f && /^= / { print ($0 ~ /^= [^ ]+ =[ \t]*$/) ? "bare" : "date"; done = 1; exit }
		f && /^== / { exit }
		END { if (!done) print "date" }' "$README"
}

# The release tag of a version (the prefix is only added when asked for).
tag_name() { printf '%s%s' "$TAG_PREFIX" "$1"; }

current_version() { # $1 = plugin file
	grep -E '^[[:space:]]*\*?[[:space:]]*Version:' "$1" | head -1 \
		| sed -E 's/^[[:space:]]*\*?[[:space:]]*Version:[[:space:]]*//; s/[[:space:]]*$//'
}

is_semver() { printf '%s' "$1" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.]+)?$'; }

# Versions only contain digits, dots, letters and '-'. The dot is written as
# [.] rather than \. because the pattern also travels through `awk -v`, which
# processes backslash escapes in the value.
regex_escape() { printf '%s' "$1" | sed 's/\./[.]/g'; }

# One indent step of a JSON file (package.json, composer.json, package-lock.json):
# the leading spaces or tabs of its first indented line, which is a top-level
# key. Empty when the file is missing or has no indented line. npm keeps the
# indent a file already has, so two spaces, four spaces and a tab all occur
# (payjp-for-wc indents with four: issue #83).
json_indent_unit() { # $1 = file
	[ -f "$1" ] || return 0
	LC_ALL=C awk 'match($0, /^[ \t]+[^ \t]/) { print substr($0, 1, RLENGTH - 1); exit }' "$1"
}

# The two lines of package-lock.json that hold the package's own version: the
# root "version" (one indent step) and packages[""] (three steps), the step
# read from the lock file itself (two spaces, four spaces or a tab). Found by
# where they sit, not as the first two matches: a v1 lock file has no packages
# and keeps its dependencies three steps in, and a dependency may come before
# packages[""]. at(k, s): the line is s at exactly k steps. A line that opens
# an object may end in a carriage return (a lock file with CRLF line endings).
# Prints <line> TAB <steps> TAB <version> for each one that is there (the
# version is empty when the value is not a string); nothing for a file without
# an indented line. `bump` without npm rewrites these lines and `check` reads
# them, so the two agree on where the version is. (Neither looks at a
# workspace's entry in the root lock file, packages["<dir>"], which npm does
# rewrite.) The callers compare the version in the shell, as a string: in awk
# two values that both look like numbers, a -v variable and a field, compare
# as numbers, and 1.10 equals 1.1.
lock_version_lines() { # $1 = lock file
	LC_ALL=C awk -v u="$(json_indent_unit "$1")" '
		function at(k, s,   p, i) { p = ""; for (i = 0; i < k; i++) p = p u; return index($0, p s) == 1 }
		function version(   v) {
			if (!match($0, /"version":[ \t]*"[^"]*"/)) return ""
			v = substr($0, RSTART, RLENGTH); sub(/^"version":[ \t]*"/, "", v); sub(/"$/, "", v)
			return v
		}
		BEGIN { if (u == "") exit }
		at(1, "\"") || at(1, "}") { pk = at(1, "\"packages\":") && $0 ~ /[{][ \t\r]*$/; root = 0 }
		pk && (at(2, "\"") || at(2, "}")) { root = at(2, "\"\":") && $0 ~ /[{][ \t\r]*$/ }
		at(1, "\"version\":") { print NR "\t1\t" version() }
		root && at(3, "\"version\":") { print NR "\t3\t" version() }' "$1"
}

# Highest x.y.z tag. Without a tag prefix, with or without a v: prints the tag
# as it is named, so `v2.9.14` and `2.9.16` are both found and the
# numerically highest wins. With one, only <prefix>x.y.z (a monorepo's
# `pro-v1.0.0` is not the free plugin's `v1.0.0`).
previous_tag() {
	git tag --list \
		| LC_ALL=C awk -v p="$TAG_PREFIX" '
			{
				t = $0
				if (p != "") {
					if (index(t, p) != 1) next
					n = substr(t, length(p) + 1)
					if (n !~ /^[0-9]+\.[0-9]+\.[0-9]+$/) next
				} else {
					if (t !~ /^v?[0-9]+\.[0-9]+\.[0-9]+$/) next
					n = t; sub(/^v/, "", n)
				}
				split(n, q, ".")
				key = sprintf("%06d%06d%06d", q[1], q[2], q[3])
				# an unprefixed tag beats a v-prefixed one of the same version
				if (key > best || (key == best && t !~ /^v/)) { best = key; tag = t }
			}
			END { if (tag != "") print tag }'
}

# Every line that contains the version, classified. Prints
#   CARRIER<TAB>file<TAB>line<TAB>text   (rewritten by bump)
#   MENTION<TAB>file<TAB>line<TAB>text   (left alone, shown for review)
# @since/@deprecated docblock lines and readme changelog headings are history
# and are not printed at all. A docblock `@version <version>` is a CARRIER in
# a PHP file that holds another carrier (the plugin header, or the main class
# with its $version: jp4wc-pro keeps the two in step) and is not printed
# elsewhere, where it is a class's own version that happens to be equal.
# With a plugin directory (PDIR), the rules see paths relative to it, only
# its files are searched for carriers, and the root's own files (not those of
# other directories: another plugin of a monorepo can be at the same version)
# are listed as MENTION. Another plugin below the plugin directory
# (other_plugin_dirs) is not searched either.
classify_lines() { # $1 = version, $2 = plugin file
	local v="$1" plugin="$2" ve pkg_unit composer_unit
	ve="$(regex_escape "$v")"
	pkg_unit="$(json_indent_unit "${PDIR}package.json")"
	composer_unit="$(json_indent_unit "${PDIR}composer.json")"
	{
		git grep -n -I -F -e "$v" -- "${PDIR:-.}" \
			":!${PDIR}node_modules" ":!${PDIR}vendor" ":!${PDIR}dist" ':!*.pot' ':!*.po' ':!*.mo' \
			':!*package-lock.json' ':!*composer.lock' ':!*.min.js' ':!*.map' ':!*.lock' \
			${OTHER_EXCLUDES[@]+"${OTHER_EXCLUDES[@]}"} \
			2>/dev/null || true
		# the root's own files (glob: * does not cross a /)
		[ -z "$PDIR" ] || git grep -n -I -F -e "$v" -- ':(glob)*' \
			':!*package-lock.json' ':!*composer.lock' ':!*.lock' 2>/dev/null || true
	} \
	| LC_ALL=C awk -F: -v ve="$ve" -v plugin="$plugin" -v pdir="$PDIR" \
		-v pkg_unit="$pkg_unit" -v composer_unit="$composer_unit" '
		# exactly one indent step of the file, as json_indent_unit() read it: a
		# nested "version" (deeper) belongs to something else
		function top_level_version(text, unit) {
			return substr(text, 1, length(unit)) == unit && substr(text, length(unit) + 1) ~ ("^\"version\":[ \t]*\"" ve "\"")
		}
		{
			file = $1; line = $2
			text = $0; sub(/^[^:]*:[^:]*:/, "", text)
			# the version must stand on its own (2.9.1 is not 2.9.16)
			if (text !~ ("(^|[^0-9.])" ve "([^0-9]|$)")) next
			if (text ~ /@(since|deprecated)/) next
			# rel: the path the rules below see; outside the plugin directory nothing is a carrier
			rel = file; outside = 0
			if (pdir != "") { if (substr(file, 1, length(pdir)) == pdir) rel = substr(file, length(pdir) + 1); else outside = 1 }
			if (!outside && rel == "readme.txt" && text ~ ("^= " ve "( |$)")) next
			kind = "MENTION"
			if (outside) kind = "MENTION"
			# decided in END, once the carriers of every file are known
			else if (text ~ /@version/) kind = (rel ~ /\.php$/ && rel !~ /^tests?\// && text ~ ("@version[ \t]+" ve "[ \t]*$")) ? "ATVERSION" : "SKIP"
			else if (file == plugin && text ~ ("^[ \t]*\\*?[ \t]*Version:[ \t]*" ve "[ \t]*$")) kind = "CARRIER"
			# \047 is the single quote: the program itself sits inside shell single quotes
			else if (rel ~ /\.php$/ && rel !~ /^tests?\// && text ~ ("define\\([ \t]*[\047\"][A-Za-z0-9_]*_VERSION[\047\"][ \t]*,[ \t]*[\047\"]" ve "[\047\"]")) kind = "CARRIER"
			else if (rel ~ /\.php$/ && rel !~ /^tests?\// && text ~ ("(VERSION|version)[ \t]*=[ \t]*[\047\"]" ve "[\047\"]")) kind = "CARRIER"
			# WooCommerce API Manager client: new WC_AM_Client_2_12_2( __FILE__, null, 188, 'x.y.z', ... )
			# passes the software version as a literal; a stale one makes the update check misreport
			else if (rel ~ /\.php$/ && rel !~ /^tests?\// && text ~ /WC_AM_Client[A-Za-z0-9_]*[ \t]*\(/ && text ~ ("[\047\"]" ve "[\047\"]")) kind = "CARRIER"
			else if (rel == "readme.txt" && text ~ ("^Stable tag:[ \t]*" ve "[ \t]*$")) kind = "CARRIER"
			# top level only (one indent step of the file: two spaces, four spaces or a tab)
			else if ((rel == "package.json" && top_level_version(text, pkg_unit)) || (rel == "composer.json" && top_level_version(text, composer_unit))) kind = "CARRIER"
			# CLAUDE.md: only a version declaration ("**Version**: x.y.z", "Version: x.y.z",
			# "現バージョン: x.y.z"); prose such as "stored as entered since x.y.z" is history and stays
			else if (rel == "CLAUDE.md" && (text ~ ("[Vv]ersion[*]*:[ \t]*" ve "([^0-9]|$)") || text ~ ("バージョン[*]*(:|：)[ \t]*" ve "([^0-9]|$)"))) kind = "CARRIER"
			n++; F[n] = file; L[n] = line; T[n] = text; K[n] = kind
			if (kind == "CARRIER" && file ~ /\.php$/) carrier_php[file] = 1
		}
		END {
			for (i = 1; i <= n; i++) {
				kind = K[i]
				if (kind == "SKIP") continue
				if (kind == "ATVERSION") { if (!(F[i] in carrier_php)) continue; kind = "CARRIER" }
				printf "%s\t%s\t%s\t%s\n", kind, F[i], L[i], T[i]
			}
		}'
}

changelog_file() { [ -f "$README" ] && echo "$README" || return 1; }

# The newest changelog block (bullets under the first `= x.y.z ...` heading
# after `== Changelog ==`) of the readme at a git ref.
newest_block_at() { # $1 = ref ("" = working tree)
	local content
	if [ -n "$1" ]; then content="$(git show "$1:$README" 2>/dev/null)" || return 1
	else content="$(cat "$README")"; fi
	printf '%s\n' "$content" | LC_ALL=C awk '
		/^== Changelog ==/ { inlog = 1; next }
		inlog && /^= / { if (found) exit; found = 1; print; next }
		found && /^== / { exit }
		found { print }'
}

newest_heading_version() { # from the working tree
	LC_ALL=C awk '/^== Changelog ==/ { f = 1; next } f && /^= / { v = $2; print v; exit }' "$README"
}

# The '== Changelog ==' section of the working tree's readme. A version's
# heading is looked up only there: an '== Upgrade Notice ==' entry written
# before the bump has the same '= x.y.z =' form.
changelog_section() {
	LC_ALL=C awk '/^== Changelog ==/ { f = 1; next } f && /^== / { exit } f { print }' "$README"
}

changelog_heading() { # $1 = version; its first changelog heading, empty when there is none
	changelog_section | grep -E "^= $(regex_escape "$1")( |$)" | head -1 || true
}

# How the WordPress.org readme parser reads a line, for the awk programs that
# look at the Upgrade Notice: a section starts at a line that begins with '=='
# or '##' (not '###'), and in it a line that begins with '=' or '#' is a
# heading. section(t) is the name of the section that the line t (trimmed)
# starts, "" when it starts none.
README_AWK='
	function trim(s) { gsub(/^[ \t\r]+|[ \t\r]+$/, "", s); return s }
	function title(s) { gsub(/^[#= \t]+|[#= \t]+$/, "", s); return s }
	function heading(t) { return t ~ /^[=#]/ }
	function section(t) {
		if (t !~ /^==/ && (t !~ /^##/ || t ~ /^###/)) return ""
		t = tolower(title(t)); gsub(/ /, "_", t)
		return t == "" ? "-" : t
	}'

# The headings of the readme's Upgrade Notice section, one per line without
# their markers. The parser keys the notices by the whole heading, so
# '= 1.2.3 =' is the notice of 1.2.3 and '= 1.2.3 - <date> =' is not.
# (Not read as there: a heading with another right below it, which the parser
# drops, one inside a `...` block, and bold lines as headings.)
upgrade_notice_headings() {
	LC_ALL=C awk "$README_AWK"'
		{
			t = trim($0); name = section(t)
			if (name != "") { insec = (name == "upgrade_notice"); next }
			if (insec && heading(t)) print title(t)
		}' "$README"
}

# Whether a '= x.y.z =' can be added to the Upgrade Notice: "ok", "none" (no
# such section) or "bold". The parser takes lines that are bold as a whole for
# the headings of a section that has no other; the first '=' heading would turn
# all of them, and the versions they name, into text.
upgrade_notice_state() {
	LC_ALL=C awk "$README_AWK"'
		{ t = trim($0); name = section(t) }
		name != "" { insec = (name == "upgrade_notice"); if (insec) found = 1; next }
		insec && heading(t) { headings = 1 }
		insec && t ~ /^[*][*]/ && t ~ /[*][*]$/ { bold = 1 }
		END { print !found ? "none" : (bold && !headings) ? "bold" : "ok" }' "$README"
}

# Words per readme section, as the WordPress.org readme parser counts them
# (plugin-directory/readme/class-parser.php): a section starts at a line that
# begins with '==' or '##' (not '###'); its name is the title in lower case with
# '_' for spaces (aliases: frequently_asked_questions -> faq, change_log ->
# changelog, screenshot -> screenshots); an unknown section goes to other_notes
# with its title (as <h3>), and other_notes is appended to the description. A
# word is a run of non-whitespace. Past the limit (changelog and faq 5000,
# every other section 2500; the Upgrade Notice is not limited) the parser cuts
# the section and the plugin page shows it cut, with an import warning that only
# the committers see (Japanized for WooCommerce 3.1.0: changelog 5822 words).
# Prints "<section> <words> <limit>" per section that has words.
readme_section_words() {
	LC_ALL=C awk '
		BEGIN {
			split("description installation faq screenshots changelog upgrade_notice other_notes", e, " ")
			for (i in e) expected[e[i]] = 1
			alias["frequently_asked_questions"] = "faq"; alias["change_log"] = "changelog"; alias["screenshot"] = "screenshots"
		}
		{
			t = $0; gsub(/^[ \t\r]+|[ \t\r]+$/, "", t)
			if (t == "") next
			if (!named) { named = 1; next }   # the === Plugin Name === line
			if (t ~ /^==/ || (t ~ /^##/ && t !~ /^###/)) {
				title = t; gsub(/^[#= \t]+|[#= \t]+$/, "", title)
				name = tolower(title); gsub(/ /, "_", name)
				if (name in alias) name = alias[name]
				if (!(name in expected)) { name = "other_notes"; words[name] += split(title, w, "[ \t]+") }
				insec = 1; next
			}
			if (insec) words[name] += NF
		}
		END {
			words["description"] += words["other_notes"]
			n = split("description installation faq screenshots changelog", s, " ")
			for (i = 1; i <= n; i++) {
				if (!(words[s[i]] > 0)) continue
				print s[i], words[s[i]], (s[i] == "changelog" || s[i] == "faq") ? 5000 : 2500
			}
		}' "$README"
}

# The .pot files of this plugin that git tracks, one per line (-z: without it
# git puts a name with a quote, a backslash or a tab in quotes).
tracked_pots() { git ls-files -z -- "${POT_PATHS[@]}" | LC_ALL=C tr '\0' '\n'; }

# The Project-Id-Version of a .pot in the working tree, as <line> TAB <value>:
# the line is the one its text ends on. Prints nothing when it has none. A long
# value may go on in the next lines (msgcat wraps it before the version). Only
# the header is read (the same entry as in pot_body_at): a string of the plugin
# can have such a line too. `detect`, `bump` and `check` all read it here.
pot_project_id() { # $1 = .pot
	LC_ALL=C awk '
		NR == 1 { sub(/^\357\273\277/, "") }
		header && !/^"/ { exit }
		header && (on || /^"Project-Id-Version:/) {
			on = 1; sub(/[ \t\r]+$/, ""); last = /\\n"$/
			sub(/^"/, ""); sub(/(\\n)?"$/, ""); v = v $0
			if (/[^ \t]/) line = NR
			if (last) exit
		}
		id && /^msgstr / { header = 1 }
		{ id = /^msgid ""/ }
		END {
			sub(/^Project-Id-Version:[ \t]*/, "", v); sub(/[ \t]+$/, "", v)
			if (v != "") print line "\t" v
		}' "$1"
}

# Whether a Project-Id-Version ends in this version, standing on its own
# (11.2.3 does not end in 1.2.3).
ends_in_version() { # $1 = value, $2 = version
	case "${1%"$2"}" in "$1"|*[0-9.]) return 1 ;; esac
}

# --- detect ----------------------------------------------------------------

cmd_detect() {
	local new="" remote branch version prev pot project
	while [ $# -gt 0 ]; do
		case "$1" in
			--version) new="$2"; shift 2 ;;
			*) die "detect: unknown argument $1" ;;
		esac
	done
	resolve_plugin
	version="$(current_version "$PLUGIN")"
	[ -n "$version" ] || die "no 'Version:' header in $PLUGIN"
	remote="$(canonical_remote)"
	branch="$(default_branch "$remote")"
	prev="$(previous_tag)"
	echo "PLUGIN_FILE=$PLUGIN"
	if [ -n "$PDIR" ]; then echo "PLUGIN_DIR=${PDIR%/}"; else echo "PLUGIN_DIR=."; fi
	echo "README=$README$([ -f "$README" ] || echo ' (missing)')"
	echo "VERSION=$version"
	echo "TAG_PREFIX=$TAG_PREFIX"
	echo "PREVIOUS_TAG=${prev:-none}"
	[ ! -f "$README" ] || echo "HEADING_STYLE=$(heading_style)"
	echo "DEFAULT_BRANCH=$branch"
	echo "REMOTE=$remote"
	echo "REPO=$(gh_repo "$remote")"
	if [ -n "$new" ]; then
		echo "NEW_VERSION=$new"
		echo "NEW_TAG=$(tag_name "$new")"
		echo "RELEASE_BRANCH=release/$new"
	fi
	if [ -z "$TAG_PREFIX" ] && [ -n "$prev" ] && printf '%s' "$prev" | grep -q '^v'; then
		echo "WARN=the previous tag '$prev' has a v prefix; tags are pushed without one unless --tag-prefix v (when the deploy workflow strips it)"
	fi
	if ! git ls-files --error-unmatch -- "$PLUGIN" >/dev/null 2>&1; then
		echo "WARN=$PLUGIN is not tracked by git; git grep finds no carriers in it and bump refuses"
	fi
	classify_lines "$version" "$PLUGIN"
	while IFS= read -r pot; do
		if [ -z "$pot" ] || { [ ! -f "$pot" ] && [ ! -L "$pot" ]; }; then continue; fi
		project="-${TAB}(cannot be read)"
		if [ -f "$pot" ]; then project="$(pot_project_id "$pot" 2>/dev/null)" || project="-${TAB}(cannot be read)"; fi
		printf 'POT\t%s\t%s\n' "$pot" "${project:--${TAB}(no Project-Id-Version)}"
	done <<<"$(tracked_pots)"
}

# --- prs -------------------------------------------------------------------

# Resolve the changelog ref: the single release/* branch on the canonical
# remote, else "" (= the working tree, so an entry just added is seen).
default_changelog_ref() { # $1 = remote
	local n
	n="$(git for-each-ref --format='%(refname:short)' "refs/remotes/$1/release/" | wc -l | tr -d ' ')"
	if [ "$n" = 1 ]; then git for-each-ref --format='%(refname:short)' "refs/remotes/$1/release/"; fi
}

in_list() { # $1 = item, $2 = comma list
	case ",$2," in *",$1,"*) return 0 ;; esac
	return 1
}

# With a plugin directory only the files in it count (paths relative to it),
# and a PR that changes none of them is "outside": another plugin of the
# monorepo, or the repository's own tooling. Files of another plugin below
# the plugin directory (other_plugin_dirs) do not count either.
pr_kind() { # $1 = space-separated files (relative to the root)
	local f rel docs=1 ci=1 inside=0
	[ -n "$1" ] || { echo code; return; }
	for f in $1; do
		rel="$f"
		if in_other_plugin "$f"; then continue; fi
		if [ -n "$PDIR" ]; then
			case "$f" in
				"$PDIR"*) rel="${f#"$PDIR"}" ;;
				*) continue ;;
			esac
		fi
		inside=1
		case "$rel" in
			docs/*|*.md|.claude/*|CHANGELOG*) ;;
			*) docs=0 ;;
		esac
		case "$rel" in
			.github/*) ;;
			*) ci=0 ;;
		esac
	done
	if [ $inside = 0 ]; then echo outside; elif [ $docs = 1 ]; then echo docs; elif [ $ci = 1 ]; then echo ci; else echo code; fi
}

referenced_in() { # $1 = block text, $2 = pr number, $3 = comma-separated issues
	local n
	for n in "$2" $(printf '%s' "$3" | tr ',' ' '); do
		[ -n "$n" ] || continue
		if LC_ALL=C grep -qE "#${n}([^0-9]|$)" <<<"$1"; then return 0; fi
	done
	return 1
}

# gh pr list as TSV: number  sha  issues  title  files. Empty fields are
# printed as "-": `read` with a tab IFS collapses consecutive tabs, so an
# empty field would shift the ones after it.
merged_prs_raw() { # $1 = repo, $2 = base, $3 = since-date (YYYY-MM-DD)
	gh pr list --repo "$1" --state merged --base "$2" --search "merged:>=$3" --limit 200 \
		--json number,title,mergeCommit,closingIssuesReferences,files \
		--jq '.[] | [
			(.number|tostring),
			(.mergeCommit.oid // "-"),
			([.closingIssuesReferences[]?.number|tostring] | if length == 0 then "-" else join(",") end),
			(.title | gsub("\t"; " ") | if . == "" then "-" else . end),
			([.files[]?.path] | if length == 0 then "-" else join(" ") end)
		] | @tsv'
}

list_prs() { # $1 = since-tag, $2 = changelog-ref, $3 = skip list -> TSV lines
	local remote branch repo since_date block number sha issues title files kind ref
	remote="$(canonical_remote)"
	branch="$(default_branch "$remote")"
	repo="$(gh_repo "$remote")"
	git fetch -q "$remote" "$branch" 2>/dev/null || true
	since_date="$(git log -1 --format=%cs "$1" 2>/dev/null)" || die "unknown tag or ref: $1"
	block="$(newest_block_at "$2" || true)"
	merged_prs_raw "$repo" "$branch" "$since_date" | while IFS="$(printf '\t')" read -r number sha issues title files; do
		[ -n "$sha" ] && [ "$sha" != - ] || continue
		[ "$issues" != - ] || issues=""
		[ "$files" != - ] || files=""
		# in the tag already, or not on the default branch (e.g. merged elsewhere)
		git merge-base --is-ancestor "$sha" "$1" 2>/dev/null && continue
		git merge-base --is-ancestor "$sha" "$remote/$branch" 2>/dev/null || continue
		kind="$(pr_kind "$files")"
		if in_list "$number" "$3"; then ref=skip
		elif referenced_in "$block" "$number" "$issues"; then ref=yes
		else ref=no; fi
		printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$number" "$kind" "${sha:0:7}" "${issues:--}" "$ref" "$title"
	done | sort -t "$(printf '\t')" -k1,1n
}

cmd_prs() {
	local since="" ref="" skip=""
	while [ $# -gt 0 ]; do
		case "$1" in
			--since) since="$2"; shift 2 ;;
			--changelog-ref) ref="$2"; shift 2 ;;
			--skip) skip="$2"; shift 2 ;;
			*) die "prs: unknown argument $1" ;;
		esac
	done
	resolve_plugin
	[ -n "$since" ] || since="$(previous_tag)"
	[ -n "$since" ] || die "no previous release tag${TAG_PREFIX:+ named $TAG_PREFIX<x.y.z>}; pass --since <ref>"
	[ -n "$ref" ] || ref="$(default_changelog_ref "$(canonical_remote)")"
	echo "# merged into $(default_branch "$(canonical_remote)") after $since; changelog $README read at ${ref:-the working tree}${PDIR:+; kinds for ${PDIR%/}}" >&2
	list_prs "$since" "$ref" "$skip"
}

# --- bump ------------------------------------------------------------------

rewrite_line() { # $1 = file, $2 = line number, $3 = old, $4 = new (first occurrence on that line)
	local tmp
	tmp="$(mktemp)"
	LC_ALL=C awk -v n="$2" -v old="$3" -v new="$4" '
		NR == n { i = index($0, old); if (i > 0) $0 = substr($0, 1, i - 1) new substr($0, i + length(old)) }
		{ print }' "$1" > "$tmp" && cat "$tmp" > "$1" && rm -f "$tmp"
}

insert_changelog_block() { # $1 = version, $2 = date ("" = a heading without one), $3 = entries file ("" = none)
	local tmp
	[ -z "$(changelog_heading "$1")" ] || die "$README already has a changelog heading for $1"
	grep -q '^== Changelog ==' "$README" || die "$README has no '== Changelog ==' section"
	tmp="$(mktemp)"
	LC_ALL=C awk -v v="$1" -v d="$2" -v entries="$3" '
		{ print }
		/^== Changelog ==/ && !done {
			print ""
			print "= " v (d != "" ? " - " d : "") " ="
			if (entries != "") while ((getline line < entries) > 0) if (line != "") print line
			print ""
			done = 1
			# the blank line that followed the section heading is now the one
			# printed above; keep the next line only when it is not blank
			if ((getline nxt) > 0 && nxt != "") print nxt
		}' "$README" > "$tmp" && cat "$tmp" > "$README" && rm -f "$tmp"
}

# The text of an Upgrade Notice file without a byte order mark and the blank
# lines around it, and without the carriage returns at the line ends
# (insert_upgrade_notice() writes the readme's own).
notice_text() { # $1 = file
	LC_ALL=C awk '
		NR == 1 { sub(/^\357\273\277/, "") }
		{ sub(/\r$/, "") }
		/[^ \t]/ { for (; blank > 0; blank--) print ""; print; any = 1; next }
		any { blank++ }' "$1"
}

# Whether a line of the text would be a heading, or start a section, to the
# WordPress.org parser: the rest of the notice would be lost, or worse.
notice_has_heading() { # $1 = text
	LC_ALL=C awk "$README_AWK"'heading(trim($0)) { f = 1; exit } END { exit !f }' <<<"$1"
}

# Whether the text has a line break that the parser sees (PCRE \R) and the line
# tools here do not: a lone CR, VT, FF, NEL, U+2028, U+2029. A heading could
# hide behind one.
notice_has_odd_break() { # $1 = text
	LC_ALL=C awk '/[\013\014\r]|\302\205|\342\200[\250\251]/ { f = 1; exit } END { exit !f }' <<<"$1"
}

# Puts the notice above the first heading of the Upgrade Notice section, or at
# its end when it has none yet (text before the first heading belongs to no
# version, and must not become part of the new notice). Nothing else moves,
# but blank lines at the end of a section without a heading become one.
insert_upgrade_notice() { # $1 = version, $2 = text
	local tmp
	tmp="$(mktemp)"
	NOTICE="$2" LC_ALL=C awk -v v="$1" "$README_AWK"'
		function put(s) { print s cr }
		function notice(   i, n, l) {
			put("= " v " =")
			n = split(ENVIRON["NOTICE"], l, "\n")
			for (i = 1; i <= n; i++) put(l[i])
			done = 1
		}
		function release(   i) { for (i = 1; i <= blank; i++) print held[i]; blank = 0 }
		{ t = trim($0); name = section(t) }
		insec && !done && name == "" && t == "" { held[++blank] = $0; next }
		insec && !done && name == "" && heading(t) { release(); notice(); put("") }
		insec && !done && name != "" { put(""); notice(); put("") }
		insec && !done { release() }
		name != "" { insec = (name == "upgrade_notice"); if (insec && !done) cr = ($0 ~ /\r$/) ? "\r" : "" }
		{ print }
		END { if (insec && !done) { put(""); notice() } }' "$README" > "$tmp" && cat "$tmp" > "$README" && rm -f "$tmp"
}

# The version at the end of a Project-Id-Version that is not the current one:
# the longest x.y.z (with a suffix) the value ends in, "" when there is none.
trailing_version() { # $1 = value
	LC_ALL=C awk 'match($0, /[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.]+)?$/) { print substr($0, RSTART) }' <<<"$1"
}

# Sets the version at the end of the line of a .pot header that holds the end
# of its Project-Id-Version. Not rewrite_line(), which takes the first match
# on the line: the name of the plugin may hold the same digits. Returns 1,
# with the file as it was, when the line does not end in the old version (a
# wrapped value that breaks inside it). Any other failure stops the bump here:
# the caller reads the result in a condition, where set -e does not.
rewrite_pot_version() { # $1 = .pot, $2 = line number, $3 = old, $4 = new
	local tmp rc=0 last
	tmp="$(mktemp)"
	last="$(tail -c 1 "$1" | wc -l | tr -d ' ')" # 0: the last line has no newline, and gets none
	LC_ALL=C awk -v n="$2" -v old="$3" -v new="$4" -v last="$last" '
		NR == n {
			match($0, /[ \t]*(\\n)?"[ \t\r]*$/)
			at = RSTART - length(old)
			if (RSTART == 0 || at < 1 || substr($0, at, length(old)) != old) { bad = 3; exit }
			$0 = substr($0, 1, at - 1) new substr($0, RSTART)
		}
		{ printf "%s%s", (NR > 1 ? "\n" : ""), $0 }
		END { if (bad) exit bad; if (last) print "" }' "$1" > "$tmp" || rc=$?
	if [ $rc = 0 ]; then cat "$tmp" > "$1" || rc=$?; fi
	rm -f "$tmp"
	case $rc in 0) ;; 3) return 1 ;; *) die "bump: cannot write $1 (the lines named above are written)" ;; esac
}

bump_pots() { # $1 = list of .pot files, $2 = old, $3 = new
	local pot spot line project old
	while IFS= read -r pot; do
		[ -n "$pot" ] || continue
		# before -f, which is false for a link that points nowhere or to a directory
		if [ -L "$pot" ]; then echo "NOTE $pot is a symbolic link; its Project-Id-Version is left alone"; continue; fi
		[ -f "$pot" ] || continue
		spot="$(pot_project_id "$pot")"
		if [ -z "$spot" ]; then echo "NOTE $pot has no Project-Id-Version; none is written"; continue; fi
		line="${spot%%"$TAB"*}"; project="${spot#*"$TAB"}"
		if ends_in_version "$project" "$3"; then echo "$pot:$line: Project-Id-Version is already at $3"; continue; fi
		old="$2"
		if ! ends_in_version "$project" "$old"; then old="$(trailing_version "$project")"; fi
		if [ -z "$old" ] || ! ends_in_version "$project" "$old" || ! rewrite_pot_version "$pot" "$line" "$old" "$3"; then
			echo "NOTE $pot: Project-Id-Version '$project' does not end in a version that can be replaced; left alone"
			continue
		fi
		echo "$pot:$line: $old -> $3 (Project-Id-Version)"
		if [ "$old" != "$2" ]; then
			echo "NOTE $pot: Project-Id-Version was '$project', not at $2 — is this the POT of this plugin, and up to date? Only this line was changed"
		fi
	done <<<"$1"
}

# package.json is a carrier and is rewritten with the others; this handles
# package-lock.json, which classify_lines skips. With npm, `npm version`
# rewrites both files (package.json is then left out of the carrier loop).
# With a plugin directory, its own package.json (the root's belongs to the
# repository's tooling and is left alone).
bump_package_json() { # $1 = old, $2 = new
	local pkg="${PDIR}package.json" lock="${PDIR}package-lock.json"
	[ -f "$pkg" ] || return 0
	if command -v npm >/dev/null 2>&1; then
		( cd "${PDIR:-.}" && npm version "$2" --no-git-tag-version --allow-same-version --ignore-scripts >/dev/null )
		echo "$pkg: npm version $2 (package-lock.json too when present)"
		return
	fi
	[ -f "$lock" ] || return 0
	# No npm: the lines of lock_version_lines() that hold the old version.
	local n="" spots line val
	spots="$(lock_version_lines "$lock")"
	while IFS="$(printf '\t')" read -r line _ val; do
		if [ "$val" = "$1" ]; then n="$n${n:+ }$line"; fi
	done <<<"$spots"
	for line in $n; do rewrite_line "$lock" "$line" "$1" "$2"; done
	echo "$lock: rewritten without npm (lines ${n:-none})"
}

cmd_bump() {
	local new="" date="" entries="" allow_dirty=0 version lines kind file line text style
	local notice_file="" notice="" pots pot
	while [ $# -gt 0 ]; do
		case "$1" in
			--date) date="$2"; shift 2 ;;
			--entries) entries="$2"; shift 2 ;;
			--upgrade-notice) notice_file="${2:-}"; [ -n "$notice_file" ] || die "bump: --upgrade-notice needs a file"; shift 2 ;;
			--allow-dirty) allow_dirty=1; shift ;;
			-*) die "bump: unknown option $1" ;;
			*) [ -z "$new" ] || die "bump: one version only"; new="$1"; shift ;;
		esac
	done
	[ -n "$new" ] || die "bump: version required"
	is_semver "$new" || die "bump: '$new' is not x.y.z (no v prefix)"
	[ -z "$date" ] || printf '%s' "$date" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' || die "bump: --date must be YYYY-MM-DD"
	[ -z "$entries" ] || [ -f "$entries" ] || die "bump: entries file not found: $entries"
	if [ -n "$notice_file" ]; then
		[ -f "$notice_file" ] && [ -r "$notice_file" ] || die "bump: upgrade notice file not found: $notice_file"
		notice="$(notice_text "$notice_file")"
		[ -n "$notice" ] || die "bump: the upgrade notice file is empty: $notice_file"
		if notice_has_heading "$notice"; then
			die "bump: a line of $notice_file begins with '=' or '#', which readme.txt reads as a heading (give the text only; bump writes '= $new =')"
		fi
		if notice_has_odd_break "$notice"; then die "bump: $notice_file has a line break other than LF and CRLF"; fi
	fi
	if [ $allow_dirty = 0 ] && [ -n "$(git status --porcelain)" ]; then
		die "bump: the working tree has changes (commit or stash them, or --allow-dirty)"
	fi
	resolve_plugin
	version="$(current_version "$PLUGIN")"
	[ "$version" != "$new" ] || die "bump: already at $new"
	changelog_file >/dev/null || die "bump: no $README"
	style="$(heading_style)"
	if [ "$style" = bare ]; then
		[ -z "$date" ] || echo "NOTE the changelog headings of $README have no date; --date $date is not written"
		date=""
	else
		[ -n "$date" ] || date="$(date +%Y-%m-%d)"
	fi
	# insert_changelog_block() refuses these too, but only after the versions
	# are rewritten: refuse here first, so that nothing is left half bumped
	grep -q '^== Changelog ==' "$README" || die "bump: $README has no '== Changelog ==' section"
	[ -z "$(changelog_heading "$new")" ] || die "bump: $README already has a changelog heading for $new"
	if [ -n "$notice" ]; then
		if LC_ALL=C grep -qxF -- "$new" <<<"$(upgrade_notice_headings)"; then
			die "bump: $README already has an Upgrade Notice for $new"
		fi
		case "$(upgrade_notice_state)" in
			ok) ;;
			bold)
				echo "NOTE the Upgrade Notice of $README has bold lines as headings, which a '= $new =' would turn into text; the notice is not written"
				notice="" ;;
			*)
				echo "NOTE $README has no '== Upgrade Notice ==' section; the notice is not written"
				notice="" ;;
		esac
	fi
	pots="$(tracked_pots)" || die "bump: cannot list the .pot files"
	while IFS= read -r pot; do
		[ -n "$pot" ] && [ -f "$pot" ] && [ ! -L "$pot" ] || continue
		[ -r "$pot" ] && [ -w "$pot" ] || die "bump: cannot read and write $pot"
	done <<<"$pots"

	# Take the list before rewriting anything: git grep must not see a file
	# that has already been bumped. package.json is handled by npm below, so
	# it is skipped here when npm exists.
	lines="$(classify_lines "$version" "$PLUGIN")"
	# git grep reads tracked files only: without the header among the carriers
	# the bump would write a changelog heading and no version at all
	LC_ALL=C grep -qF "CARRIER$(printf '\t')$PLUGIN$(printf '\t')" <<<"$lines" \
		|| die "bump: the 'Version:' header of $PLUGIN is not among the carriers (git grep reads tracked files only: is it committed?)"
	printf '%s\n' "$lines" | while IFS="$(printf '\t')" read -r kind file line text; do
		[ "$kind" = CARRIER ] || continue
		if [ "$file" = "${PDIR}package.json" ] && command -v npm >/dev/null 2>&1; then continue; fi
		rewrite_line "$file" "$line" "$version" "$new"
		echo "$file:$line: $version -> $new"
	done
	bump_package_json "$version" "$new"
	bump_pots "$pots" "$version" "$new"
	insert_changelog_block "$new" "$date" "$entries"
	echo "$README: added '= $new${date:+ - $date} =' with $(if [ -n "$entries" ]; then grep -c . "$entries"; else echo 0; fi) entries"
	if [ -n "$notice" ]; then
		insert_upgrade_notice "$new" "$notice"
		echo "$README: added '= $new =' to the Upgrade Notice"
	fi
	echo "DONE version=$new date=${date:-none}"
}

# --- add-entries -----------------------------------------------------------

cmd_add_entries() {
	local file="" version="" tmp added
	while [ $# -gt 0 ]; do
		case "$1" in
			--version) version="$2"; shift 2 ;;
			-*) die "add-entries: unknown option $1" ;;
			*) [ -z "$file" ] || die "add-entries: one file only"; file="$1"; shift ;;
		esac
	done
	[ -n "$file" ] && [ -f "$file" ] || die "add-entries: entries file required"
	resolve_plugin
	changelog_file >/dev/null || die "add-entries: no $README"
	[ -n "$version" ] || version="$(newest_heading_version)"
	[ -n "$version" ] || die "add-entries: $README has no changelog heading"
	[ -n "$(changelog_heading "$version")" ] || die "add-entries: no changelog heading for $version"
	tmp="$(mktemp)"
	added="$(LC_ALL=C awk -v ve="$(regex_escape "$version")" -v entries="$file" '
		BEGIN { n = 0; while ((getline line < entries) > 0) if (line != "") { n++; want[n] = line } }
		function flush(   i) {
			for (i = 1; i <= n; i++) if (!(want[i] in seen)) { print want[i]; added++ }
			flushed = 1
		}
		{
			if ($0 ~ /^== Changelog ==/) inlog = 1
			else if ($0 ~ /^== /) inlog = 0
			if (inblock && !flushed && ($0 == "" || $0 ~ /^= / || $0 ~ /^== /)) flush()
			if (inlog && $0 ~ ("^= " ve "( |$)")) inblock = 1
			else if (inblock && !flushed) seen[$0] = 1
			print
		}
		END { if (inblock && !flushed) flush(); print added + 0 > "/dev/stderr" }' "$README" 2>&1 >"$tmp" | tail -1)"
	cat "$tmp" > "$README" && rm -f "$tmp"
	echo "$README: $added new line(s) under '= $version'"
}

# --- check -----------------------------------------------------------------

# A .pot at a commit without its header (an entry whose msgid "" has the msgstr
# right below it; a long string has its text there): from the first comment below
# that entry, or the next entry. In a file without a header, from the first
# msgctxt or msgid. A byte order mark is skipped. Trailing blanks and
# carriage returns are left out: an editor that changes the line endings
# regenerates nothing. Prints nothing when the commit does not have the file.
pot_body_at() { # $1 = commit, $2 = .pot (relative to the root)
	local blob
	blob="$(git rev-parse -q --verify "$1:$2" 2>/dev/null)" || return 0
	git cat-file blob "$blob" | LC_ALL=C awk '
		NR == 1 { sub(/^\357\273\277/, "") }
		{ sub(/[ \t\r]+$/, "") }
		id { id = 0; if (/^msgstr /) header = 1; else { body = 1; print "msgid \"\"" } }
		/^(msgctxt|msgid "[^"])/ || (header && /^#/) { body = 1 }
		body { print; next }
		/^msgid ""$/ { id = 1 }'
}

# The last regens of the .pot after $1: commits that changed it outside its
# header, one per line. A bump that only sets Project-Id-Version (by hand, as
# payjp-for-wc does in every bump) says nothing about the strings: counted as a
# regen, it hid every string added without one (issue #86). The bodies are
# compared, not the changed lines searched for msgid or '#:': a longer string
# can change in a continuation line alone. From HEAD, go to the last commit
# that touched the file:
#   - a parent has the same body: only the header changed (or a merge kept that
#     parent's entries). Go on from that parent; a regen whose entries a merge
#     dropped is not found, whatever its date.
#   - a merge with a body of its own: two regens put together. Go on from every
#     parent. The merge is no regen: a string that neither side regenerated for is
#     in its history but not in the file. (So one regenerated while merging is not
#     seen: a warning too many rather than a missed string.) An entry that was lost
#     in resolving a conflict is not noticed: its regen is still in the history.
#   - else it is a regen.
# Prints nothing when there is none.
pot_regens() { # $1 = since, $2 = .pot (relative to the root)
	local since="$1" pot="$2" seen=" " tip c p parents body other same
	set -- HEAD
	while [ $# -gt 0 ]; do
		tip="$1"; shift
		c="$(git log -1 --format=%H "$since..$tip" -- "$pot")" || return 2
		[ -n "$c" ] || continue
		case "$seen" in *" $c "*) continue ;; esac
		seen="$seen$c "
		body="$(pot_body_at "$c" "$pot")" || return 2
		parents="$(git show -s --format=%P "$c")" || return 2
		same=""
		for p in $parents; do
			other="$(pot_body_at "$p" "$pot")" || return 2
			if [ "$other" = "$body" ]; then same="$p"; break; fi
		done
		if [ -n "$same" ]; then
			set -- "$same" "$@"
		else
			case "$parents" in
				*' '*) for p in $parents; do set -- "$@" "$p"; done ;;
				*) echo "$c" ;;
			esac
		fi
	done
}

cmd_check() {
	local since="" skip="" status=0 remote branch version carriers n behind cur
	local heading missing unref strings pot_changed pot_last number kind sha issues ref title
	local calls pot_commit late c sizes long sec words limit
	local lock spots top good stale said line steps val
	local prev notices pot pot_header project regen covered pot_body pot_old
	while [ $# -gt 0 ]; do
		case "$1" in
			--since) since="$2"; shift 2 ;;
			--skip) skip="$2"; shift 2 ;;
			*) die "check: unknown argument $1" ;;
		esac
	done
	resolve_plugin
	remote="$(canonical_remote)"
	branch="$(default_branch "$remote")"
	version="$(current_version "$PLUGIN")"
	[ -n "$since" ] || since="$(previous_tag)"
	[ -n "$since" ] || die "no previous release tag${TAG_PREFIX:+ named $TAG_PREFIX<x.y.z>}; pass --since <ref>"
	git rev-parse -q --verify "$since^{commit}" >/dev/null || die "unknown tag or ref: $since"
	git fetch -q "$remote" "$branch" 2>/dev/null || true

	cur="$(git branch --show-current 2>/dev/null || true)"
	[ -n "$cur" ] || cur="detached at $(git rev-parse --short HEAD)"
	echo "version:   $version (from $PLUGIN)"
	echo "previous:  $since"
	echo "branch:    $cur vs $remote/$branch"

	# 1. carriers agree with the plugin header
	carriers="$(classify_lines "$version" "$PLUGIN" | LC_ALL=C awk -F'\t' '$1 == "CARRIER" { print $2 ":" $3 }')"
	n="$(printf '%s\n' "$carriers" | grep -c . || true)"
	if [ "$n" -lt 2 ]; then
		echo "WARN     carriers: only $n line(s) hold $version — run detect and look at MENTION lines"
	else
		echo "OK       carriers: $n lines hold $version ($(printf '%s' "$carriers" | tr '\n' ' '))"
	fi
	# Stable tag must match specifically (the deploy copies readme.txt as is)
	if [ -f "$README" ] && ! grep -qE "^Stable tag:[[:space:]]*$(regex_escape "$version")[[:space:]]*$" "$README"; then
		echo "MISSING  $README 'Stable tag:' is not $version"; status=1
	fi
	# the top-level "version" (one indent step of the file), not a nested one
	if [ -f "${PDIR}package.json" ] && ! LC_ALL=C awk -v u="$(json_indent_unit "${PDIR}package.json")" -v ve="$(regex_escape "$version")" '
		substr($0, 1, length(u)) == u && substr($0, length(u) + 1) ~ ("^\"version\":[ \t]*\"" ve "\"") { found = 1; exit }
		END { exit !found }' "${PDIR}package.json"; then
		echo "MISSING  ${PDIR}package.json version is not $version"; status=1
	fi
	# package-lock.json is no carrier (classify_lines skips it): the lines bump
	# writes, read where bump finds them. Only a lock file git tracks, next to a
	# package.json (bump leaves a lock file without one alone): an ignored lock
	# file is in no commit and no tag.
	lock="${PDIR}package-lock.json"
	if [ -f "${PDIR}package.json" ] && [ -f "$lock" ] && git ls-files --error-unmatch -- "$lock" >/dev/null 2>&1; then
		spots="$(lock_version_lines "$lock")"
		top="" good="" stale=""
		# (an empty result reads as one empty line: no root version, so the warning)
		while IFS="$(printf '\t')" read -r line steps val; do
			[ "$steps" != 1 ] || top=1
			if [ "$val" = "$version" ]; then good="$good${good:+ }$line"; else stale="$stale${stale:+ }$line"; fi
		done <<<"$spots"
		if [ -z "$top" ]; then
			# a lock file on one line, or one without a version: nothing was compared
			echo "WARN     $lock: no top-level version found (not checked)"
		elif [ -n "$stale" ]; then
			case "$stale" in *' '*) said="lines $stale" ;; *) said="line $stale" ;; esac
			echo "MISSING  $lock version is not $version ($said)"; status=1
		else
			case "$good" in *' '*) said="lines $good hold" ;; *) said="line $good holds" ;; esac
			echo "OK       $lock: $said $version"
		fi
	fi

	# 2. changelog heading: `= x.y.z - YYYY-MM-DD =`, or `= x.y.z =` in a readme
	#    that writes no dates (both match the deploy workflow's '^= x.y.z ')
	if [ -f "$README" ]; then
		heading="$(changelog_heading "$version")"
		if [ -z "$heading" ]; then
			echo "MISSING  $README has no '= $version - <date> =' (or '= $version =') heading"; status=1
		elif ! printf '%s' "$heading" | grep -qE "^= $(regex_escape "$version")( - [0-9]{4}-[0-9]{2}-[0-9]{2})? =$"; then
			echo "WARN     heading '$heading' is not '= $version - YYYY-MM-DD =' or '= $version =' (the deploy workflow matches '^= $version ')"
		else
			echo "OK       heading: $heading"
		fi
	fi

	# 2a. the Upgrade Notice. Only a readme that had one for the previous release is
	#     asked for one: Japanized for WooCommerce writes a notice for some releases,
	#     and "any older heading" would ask for it in every release after the first.
	#     The previous version is read from the plugin file at <since>, which may be
	#     any ref, not from its name.
	if [ -f "$README" ]; then
		notices="$(upgrade_notice_headings)"
		prev="$(current_version <(git show "$since:$PLUGIN" 2>/dev/null) || true)"
		if LC_ALL=C grep -qxF -- "$version" <<<"$notices"; then
			echo "OK       $README Upgrade Notice has '= $version ='"
		elif [ -n "$prev" ] && LC_ALL=C grep -qxF -- "$prev" <<<"$notices"; then
			echo "WARN     $README Upgrade Notice has '= $prev =' (the previous release) and no '= $version =' — add one unless this release needs none"
		fi
	fi

	# 2b. section lengths against the WordPress.org limits. The plugin page is built
	#     from the Stable tag's readme, so a cut section stays cut until the next tag:
	#     warn from 90% (changelog 4500 words; a release adds about 500-700 there).
	if [ -f "$README" ]; then
		sizes=""; long=0
		while read -r sec words limit; do
			[ -n "$sec" ] || continue
			sizes="$sizes $sec $words/$limit"
			if [ "$words" -gt "$limit" ]; then
				long=1
				if [ "$sec" = changelog ]; then
					echo "WARN     $README changelog: $words words, past the WordPress.org limit of $limit — the plugin page cuts it off; move the oldest version blocks out (keep them where an 'Earlier versions' link points)"
				else
					echo "WARN     $README $sec: $words words, past the WordPress.org limit of $limit — the plugin page cuts it off; shorten it"
				fi
			elif [ "$words" -gt $((limit * 9 / 10)) ]; then
				long=1
				if [ "$sec" = changelog ]; then
					echo "WARN     $README changelog: $words words, near the WordPress.org limit of $limit — move the oldest version blocks out before a release passes it"
				else
					echo "WARN     $README $sec: $words words, near the WordPress.org limit of $limit — shorten it before it passes"
				fi
			fi
		done <<EOF
$(readme_section_words)
EOF
		[ $long = 1 ] || [ -z "$sizes" ] || echo "OK       readme sections within the WordPress.org word limits:$sizes"
	fi

	# 3. every code PR since the previous tag is referenced in the newest block
	missing=""; unref=""
	while IFS="$(printf '\t')" read -r number kind sha issues ref title; do
		[ -n "$number" ] || continue
		[ "$kind" = code ] || continue
		case "$ref" in
			yes|skip) ;;
			*) missing="$missing #$number"; unref="$unref
           #$number $title" ;;
		esac
	done <<EOF
$(list_prs "$since" "" "$skip")
EOF
	if [ -n "$missing" ]; then
		echo "MISSING  code PRs without a changelog reference:$missing$unref"
		echo "         (a line that describes the PR without its number counts once you pass --skip <n>)"
		status=1
	else
		echo "OK       every code PR merged after $since is referenced in the $version block (or skipped)"
	fi

	# 4. behind the canonical default branch?
	if git rev-parse --verify -q "$remote/$branch" >/dev/null; then
		behind="$(git rev-list --count "HEAD..$remote/$branch")"
		if [ "$behind" -gt 0 ]; then
			echo "BEHIND   $behind commit(s) on $remote/$branch are not in this branch (run sync)"; status=1
		else
			echo "OK       up to date with $remote/$branch"
		fi
	fi

	# 5. translation strings added since the previous tag vs the .pot, both read at HEAD: on a
	#    release branch the POT regen is a commit of that branch and not yet of the default
	#    branch (jp4wc-pro 3.2.0 was warned "no .pot change" right after its regen commit).
	#    With a plugin directory, only its sources and .pot (a pathspec `*` crosses `/`).
	#    A call may end its line at `__(`: prettier puts a long string on the next line
	#    (Japanized-for-WooCommerce #330 added two such JS strings and was not counted).
	#    Another plugin below the plugin directory has its own POT and is left out.
	calls="(__|_e|_x|_ex|_n|_nx|_n_noop|_nx_noop|esc_html__|esc_html_e|esc_html_x|esc_attr__|esc_attr_e|esc_attr_x)\\([[:space:]]*(['\"]|\$)"
	strings="$(git diff "$since..HEAD" -- "${PDIR}*.php" "${PDIR}*.js" "${PDIR}*.jsx" "${PDIR}*.ts" "${PDIR}*.tsx" ${OTHER_EXCLUDES[@]+"${OTHER_EXCLUDES[@]}"} 2>/dev/null \
		| grep -cE "^\+.*[^A-Za-z0-9_]$calls" || true)"
	if [ "${strings:-0}" -gt 0 ]; then
		# The first .pot that was regenerated. One whose body is that of <since> was not
		# (or its regen was undone); a .pot changed only in its header is named in the warning.
		pot_commit=""; pot_changed=""; pot_header=""
		while IFS= read -r pot; do
			[ -n "$pot" ] || continue
			pot_body="$(pot_body_at HEAD "$pot")" || die "check: cannot read the history of $pot"
			pot_old="$(pot_body_at "$since" "$pot")" || die "check: cannot read the history of $pot"
			if [ "$pot_body" != "$pot_old" ]; then
				pot_commit="$(pot_regens "$since" "$pot")" || die "check: cannot read the history of $pot"
				if [ -n "$pot_commit" ]; then pot_changed="$pot"; break; fi
			fi
			pot_header="$pot_header${pot_header:+, }$pot"
		done <<<"$(git -c core.quotePath=false diff --name-only --diff-filter=d "$since..HEAD" -- "${POT_PATHS[@]}" 2>/dev/null)"
		if [ -n "$pot_commit" ]; then
			# (more than one regen: a merge put them together)
			pot_last=""
			for regen in $pot_commit; do
				pot_last="$pot_last${pot_last:+, }$(git log -1 --format='%h %cs' "$regen")"
			done
			# commits that changed translation calls and are not in the history of a regen
			late=""
			for c in $(git log --format=%H -G"(^|[^A-Za-z0-9_])$calls" "$since..HEAD" -- "${PDIR}*.php" "${PDIR}*.js" "${PDIR}*.jsx" "${PDIR}*.ts" "${PDIR}*.tsx" ${OTHER_EXCLUDES[@]+"${OTHER_EXCLUDES[@]}"} 2>/dev/null); do
				covered=""
				for regen in $pot_commit; do
					if git merge-base --is-ancestor "$c" "$regen"; then covered=1; break; fi
				done
				[ -n "$covered" ] || late="$late ${c:0:7}"
			done
			if [ -z "$late" ]; then
				echo "OK       $strings added line(s) with translation calls since $since; $pot_changed was regenerated after all of them ($pot_last)"
			else
				echo "WARN     translation calls changed after $pot_changed was last regenerated ($pot_last):$late — regenerate the POT"
			fi
		else
			echo "WARN     $strings added line(s) with translation calls since $since and no .pot change${pot_header:+ outside the header of $pot_header} — a POT regen is probably needed"
		fi
	else
		echo "OK       no translation calls added since $since"
	fi

	# 6. the version in the .pot header (make-pot writes "<Plugin Name> <version>"). `bump`
	#    sets it; it stays behind after a bump by hand, a POT from another branch, or when the
	#    value ends in no version. Only a .pot git tracks, of the same ones as above.
	while IFS= read -r pot; do
		[ -n "$pot" ] && [ -f "$pot" ] || continue
		project="$(pot_project_id "$pot")"
		project="${project#*"$TAB"}"
		if ends_in_version "$project" "$version"; then
			echo "OK       $pot: Project-Id-Version ends in $version"
		elif [ -z "$project" ]; then
			echo "WARN     $pot has no Project-Id-Version (expected one that ends in $version)"
		else
			echo "WARN     $pot: Project-Id-Version '$project' does not end in $version — set that line, or regenerate the POT"
		fi
	done <<<"$(tracked_pots)"

	[ $status = 0 ] && echo "DONE" || echo "ATTENTION NEEDED"
	return $status
}

# --- tag -------------------------------------------------------------------

cmd_tag() {
	local version="" remote="" dry=0 branch head_version tag
	while [ $# -gt 0 ]; do
		case "$1" in
			--remote) remote="$2"; shift 2 ;;
			--dry-run) dry=1; shift ;;
			-*) die "tag: unknown option $1" ;;
			*) [ -z "$version" ] || die "tag: one version only"; version="$1"; shift ;;
		esac
	done
	[ -n "$version" ] || die "tag: version required"
	printf '%s' "$version" | grep -q '^v' && die "tag: no v prefix — the deploy workflow matches '= $version ' in readme.txt (a workflow that strips a prefix: --tag-prefix v)"
	is_semver "$version" || die "tag: '$version' is not x.y.z"
	tag="$(tag_name "$version")"
	git check-ref-format "refs/tags/$tag" || die "tag: '$tag' is not a valid tag name (--tag-prefix $TAG_PREFIX)"
	resolve_plugin
	[ -n "$remote" ] || remote="$(canonical_remote)"
	if [ "$remote" != "$(canonical_remote)" ]; then
		die "tag: $remote is not the canonical remote ($(canonical_remote)); a fork has no deploy secrets"
	fi
	branch="$(default_branch "$remote")"
	[ -z "$(git status --porcelain)" ] || die "tag: the working tree has changes"
	[ "$(git branch --show-current)" = "$branch" ] || die "tag: not on $branch"
	git fetch -q "$remote" "$branch" --tags 2>/dev/null || true
	[ "$(git rev-parse HEAD)" = "$(git rev-parse "$remote/$branch")" ] || die "tag: HEAD is not $remote/$branch (pull or push first)"
	head_version="$(current_version "$PLUGIN")"
	[ "$head_version" = "$version" ] || die "tag: $PLUGIN says $head_version, not $version (merge the bump PR first)"
	if [ -f "$README" ]; then
		grep -qE "^Stable tag:[[:space:]]*$(regex_escape "$version")[[:space:]]*$" "$README" || die "tag: $README Stable tag is not $version"
		case "$(changelog_heading "$version")" in
			"= $version "*) ;;
			*) die "tag: $README has no '= $version - <date> =' (or '= $version =') heading (empty release body)" ;;
		esac
	fi
	git rev-parse -q --verify "refs/tags/$tag" >/dev/null && die "tag: $tag already exists locally"
	[ -z "$(git ls-remote --tags "$remote" "refs/tags/$tag")" ] || die "tag: $tag already exists on $remote"

	echo "tag:    $tag at $(git rev-parse --short HEAD) ($branch; $PLUGIN $version)"
	echo "push:   $remote ($(gh_repo "$remote"))"
	if [ $dry = 1 ]; then echo "DRY-RUN nothing created or pushed"; return 0; fi
	git tag "$tag"
	git push "$remote" "refs/tags/$tag"
	echo "DONE pushed $tag to $remote — watch: gh run list --repo $(gh_repo "$remote") --branch $tag"
}

# --- main ------------------------------------------------------------------

# Global options may come before or after the subcommand.
ARGS=()
while [ $# -gt 0 ]; do
	case "$1" in
		--plugin) [ $# -ge 2 ] || die "--plugin needs a directory"; PLUGIN_DIR_ARG="$2"; shift 2 ;;
		--plugin=*) PLUGIN_DIR_ARG="${1#--plugin=}"; shift ;;
		--tag-prefix) [ $# -ge 2 ] || die "--tag-prefix needs a value"; TAG_PREFIX="$2"; shift 2 ;;
		--tag-prefix=*) TAG_PREFIX="${1#--tag-prefix=}"; shift ;;
		*) ARGS+=("$1"); shift ;;
	esac
done
# bash 3.2 treats "${ARGS[@]}" of an empty array as unbound under set -u
set -- ${ARGS[@]+"${ARGS[@]}"}

[ $# -gt 0 ] || { usage; exit 2; }
cmd="$1"; shift
case "$cmd" in
	detect) cmd_detect "$@" ;;
	prs) cmd_prs "$@" ;;
	bump) cmd_bump "$@" ;;
	add-entries) cmd_add_entries "$@" ;;
	check) cmd_check "$@" ;;
	tag) cmd_tag "$@" ;;
	-h|--help|help) usage ;;
	*) die "unknown subcommand: $cmd (detect | prs | bump | add-entries | check | tag)" ;;
esac
