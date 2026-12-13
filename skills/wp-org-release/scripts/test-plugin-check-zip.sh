#!/usr/bin/env bash
# Scenario tests for plugin-check-zip.sh with a fake npx (wp-env 10's install-path, wp-env 11's
# status --json, and `wp-env run`, which runs the in-container command locally with /var/www/html
# rewritten to the fake site) and a fake wp (records its arguments, prints prepared results).
# No network, no Docker. The script under test runs with the bash running this file, so
# `/bin/bash test-plugin-check-zip.sh` exercises it under bash 3.2.
# Usage: bash test-plugin-check-zip.sh [path/to/plugin-check-zip.sh]
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/plugin-check-zip.sh}"
case "$SCRIPT" in /*) ;; *) SCRIPT="$PWD/$SCRIPT" ;; esac
for tool in jq unzip python3; do
	command -v "$tool" >/dev/null 2>&1 || {
		echo "test-plugin-check-zip: ${tool} is required" >&2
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
	[ -z "${OUT:-}" ] || printf '%s\n' "$OUT" | sed 's/^/         | /' | head -30
}
check() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1"; fi; }
# stdout and stderr together; the exit code in RC.
run() {
	if OUT=$("$BASH" "$SCRIPT" "$@" 2>&1 </dev/null); then RC=0; else RC=$?; fi
}
has() { grep -qF -- "$1" <<<"$OUT"; }
has_line() { grep -qxF -- "$1" <<<"$OUT"; }
in_file() { [ -f "$2" ] && grep -qF -- "$1" "$2"; }
rc_is() { [ "$RC" -eq "$1" ]; }

# ---- fakes -------------------------------------------------------------------------------------
mkdir -p "$W/bin" "$W/wpbin" "$W/log" "$W/project" "$W/install/WordPress" "$W/install/tests-WordPress" "$W/elsewhere"
: >"$W/project/.wp-env.json"
cat >"$W/bin/npx" <<'EOF'
#!/usr/bin/env bash
# fake npx: only `npx wp-env ...`
[ "${1:-}" = wp-env ] || { echo "fake npx: unexpected: $*" >&2; exit 1; }
shift
printf '%s\n' "$*" >>"$FAKE_LOG/npx.log"
case "${1:-}" in
	install-path)
		# wp-env 10 prints the path; wp-env 11 prints its usage to stderr and exits 0.
		if [ "${FAKE_WPENV:-10}" = 10 ] && [ -z "${FAKE_NO_INSTALL:-}" ]; then printf '%s\n' "$FAKE_INSTALL"; else echo "usage: wp-env <command>" >&2; fi
		exit 0
		;;
	status)
		if [ "${FAKE_WPENV:-10}" = 11 ] && [ -z "${FAKE_NO_INSTALL:-}" ]; then
			printf 'ℹ a notice before the JSON\n{"status":"running","installPath":"%s","runtime":"docker"}\n' "$FAKE_INSTALL"
			exit 0
		fi
		echo "Unknown command: status" >&2
		exit 1
		;;
	run)
		env=$2
		shift 2
		[ "${1:-}" = -- ] && shift
		[ "$1 $2" = "bash -c" ] || { echo "fake npx: expected bash -c, got: $*" >&2; exit 1; }
		printf '%s\n' "$env" >"$FAKE_LOG/run-env"
		case "$env" in
			cli) site="$FAKE_INSTALL/WordPress" ;;
			tests-cli) site="$FAKE_INSTALL/tests-WordPress" ;;
			*) echo "fake npx: unknown container $env" >&2; exit 1 ;;
		esac
		[ -z "${FAKE_MOUNT:-}" ] || site=$FAKE_MOUNT
		# The command as the container gets it: it may name only container paths.
		printf '%s\n' "$3" >"$FAKE_LOG/inner-raw.sh"
		case "$3" in *"$FAKE_INSTALL"*) echo "fake npx: a host path in the container command" >&2; exit 1 ;; esac
		script=${3//\/var\/www\/html/$site}
		printf '%s\n' "$script" >"$FAKE_LOG/inner.sh"
		echo "ℹ Starting 'bash -c' on the $env container."
		PATH="$FAKE_WPBIN:$PATH" bash -c "$script"
		rc=$?
		echo "✔ Ran 'bash -c' in '$env'."
		exit "$rc"
		;;
esac
echo "fake npx: unexpected wp-env command: $*" >&2
exit 1
EOF
cat >"$W/wpbin/wp" <<'EOF'
#!/usr/bin/env bash
# fake wp: plugin get plugin-check --field=version / plugin check <path> ...
printf '%s\n' "$*" >>"$FAKE_LOG/wp.log"
case "$1 $2" in
	"plugin get")
		if [ -n "${FAKE_PC_MISSING:-}" ]; then echo "Error: The 'plugin-check' plugin could not be found." >&2; exit 1; fi
		[ -z "${FAKE_PC_GET_STDERR:-}" ] || printf '%s\n' "$FAKE_PC_GET_STDERR" >&2
		printf '%s\n' "${FAKE_PC_VERSION-2.2.0}"
		;;
	"plugin check")
		# What the check saw: the plugin directory and the work directory around it.
		ls -A "$3" >"$FAKE_LOG/plugin-ls" 2>&1
		ls -A "$3/../.." >"$FAKE_LOG/work-ls" 2>&1
		if [ -n "${FAKE_PC_HANG:-}" ]; then
			: >"$FAKE_LOG/started"
			i=0
			while [ ! -f "$FAKE_LOG/release" ] && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
			: >"$FAKE_LOG/wp-finished"
		fi
		[ -z "${FAKE_PC_STDERR:-}" ] || printf '%s\n' "$FAKE_PC_STDERR" >&2
		if [ -n "${FAKE_PC_FAIL:-}" ]; then echo "Error: Invalid plugin" >&2; exit 1; fi
		cat "$FAKE_PC_RESULTS"
		;;
	*) echo "fake wp: unexpected: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$W/bin/npx" "$W/wpbin/wp"
export PATH="$W/bin:$PATH" FAKE_LOG="$W/log" FAKE_INSTALL="$W/install" FAKE_WPBIN="$W/wpbin"

# Clears the logs and the fake switches before a scenario.
reset() {
	rm -f "$W"/log/*
	unset FAKE_WPENV FAKE_NO_INSTALL FAKE_MOUNT FAKE_PC_MISSING FAKE_PC_VERSION FAKE_PC_HANG FAKE_PC_STDERR FAKE_PC_GET_STDERR FAKE_PC_FAIL
	export FAKE_PC_RESULTS="$W/warnings.json"
	rm -rf "$W"/install/WordPress/plugin-check-zip.* "$W"/install/tests-WordPress/plugin-check-zip.*
}
# The work directories left in a site (none expected after a run without --keep).
left() { find "$W/install/$1" -mindepth 1 -maxdepth 1 -name 'plugin-check-zip.*' | wc -l | tr -d ' '; }

# ---- results fixtures (shapes from Plugin Check 2.2.0's strict-json; values made up) -------------
cat >"$W/warnings.json" <<'EOS'
[{"file":"includes\/Core\/Uninstaller.php","line":40,"column":5,"type":"WARNING","code":"WordPress.DB.DirectDatabaseQuery.DirectQuery","message":"Use of a direct database call is discouraged."},{"file":"includes\/Core\/Uninstaller.php","line":40,"column":5,"type":"WARNING","code":"WordPress.DB.DirectDatabaseQuery.NoCaching","message":"Direct database call without caching detected."},{"file":"includes\/Sync\/JobManager.php","line":120,"column":9,"type":"WARNING","code":"WordPress.DB.DirectDatabaseQuery.DirectQuery","message":"Use of a direct database call is discouraged."}]
EOS
cat >"$W/errors.json" <<'EOS'
[{"file":"readme.txt","line":0,"column":0,"type":"ERROR","code":"no_plugin_readme","message":"The plugin readme.txt does not exist."},{"file":"includes\/Admin\/RestController.php","line":496,"column":145,"type":"ERROR","code":"WordPress.WP.I18n.TextDomainMismatch","message":"Mismatched text domain. Expected 'a' but got 'b'."},{"file":"composer.json","line":0,"column":0,"type":"WARNING","code":"missing_composer_json_file","message":"The composer.json file is missing."}]
EOS
printf 'Success: Checks complete. No errors found.\n' >"$W/success.txt"
printf 'Success: チェックが完了しました。エラーは見つかりませんでした。\n' >"$W/success-ja.txt"
printf 'Success: Checks complete.\nWarning: something else\n' >"$W/success-two-lines.txt"
printf '[]\n' >"$W/empty-array.json"
printf '[]\n[{"file":"a.php","line":1,"column":1,"type":"ERROR","code":"x","message":"m"}]\n' >"$W/two-docs.json"
printf 'Error: Plugin with slug my-plugin is not installed.\n' >"$W/not-json.txt"
printf '[{"file":"a.php","line":1,"column":1,"type":"WARNING","message":"no code"}]\n' >"$W/no-code.json"
printf '[{"file":"a.php","line":1,"column":1,"type":"NOTICE","code":"x","message":"m"}]\n' >"$W/unknown-type.json"
printf '{"k":{"file":"a.php","line":1,"column":1,"type":"WARNING","code":"x","message":"m"}}\n' >"$W/not-array.json"
: >"$W/empty.json"

# ---- zip fixtures (python3's zipfile: `..`, absolute names and symbolic links are hard to make with zip) --
python3 - "$W" <<'PY'
import os, sys, warnings, zipfile
warnings.simplefilter('ignore')
w = sys.argv[1]
HEADER = "<?php\n/**\n * Plugin Name: My Plugin\n * Version: 1.0.0\n * Text Domain: my-plugin\n */\n"
def make(name, entries):
    with zipfile.ZipFile(os.path.join(w, name), 'w') as z:
        for n, body in entries:
            z.writestr(n, body)
make('good.zip', [('my-plugin/', ''), ('my-plugin/my-plugin.php', HEADER), ('my-plugin/readme.txt', '=== My Plugin ===\n'),
                  ('my-plugin/includes/', ''), ('my-plugin/includes/a.php', '<?php\n')])
make('good2.zip', [('my-plugin/my-plugin.php', HEADER + "// changed\n")])
make('dup.zip', [('my-plugin/my-plugin.php', HEADER), ('my-plugin/a.php', '<?php\n'), ('my-plugin/a.php', '<?php // 2\n')])
make('case.zip', [('my-plugin/my-plugin.php', HEADER), ('my-plugin/Readme.txt', 'a\n'), ('my-plugin/readme.txt', 'b\n')])
make('main-elsewhere.zip', [('my-plugin/a-helper.php', '<?php\n// no header here\n'), ('my-plugin/plugin.php', HEADER)])
make('no-header.zip', [('my-plugin/my-plugin.php', '<?php\n// Plugin: not a header\n'), ('my-plugin/sub/x.php', HEADER)])
make('wrong-top.zip', [('other-name/other-name.php', HEADER)])
make('two-tops.zip', [('my-plugin/my-plugin.php', HEADER), ('extra.txt', 'x\n')])
make('top-file.zip', [('my-plugin.php', HEADER)])
make('bad-name.zip', [('My Plugin/my-plugin.php', HEADER)])
make('slip.zip', [('my-plugin/my-plugin.php', HEADER), ('my-plugin/../evil.php', '<?php\n')])
make('absolute.zip', [('my-plugin/my-plugin.php', HEADER), ('/tmp/evil.php', '<?php\n')])
make('backslash.zip', [('my-plugin/my-plugin.php', HEADER), ('my-plugin\\..\\evil.php', '<?php\n')])
with zipfile.ZipFile(os.path.join(w, 'symlink.zip'), 'w') as z:
    z.writestr('my-plugin/my-plugin.php', HEADER)
    info = zipfile.ZipInfo('my-plugin/link')
    info.create_system = 3
    info.external_attr = 0o120777 << 16
    z.writestr(info, '/etc/passwd')
PY
printf 'not a zip\n' >"$W/not-a.zip"

echo "--summarize"
reset
run --summarize "$W/warnings.json"
rc_is 0 && has_line "ERROR 0 / WARNING 3" && has_line "      2  WARNING  WordPress.DB.DirectDatabaseQuery.DirectQuery" \
	&& has_line "      1  WARNING  WordPress.DB.DirectDatabaseQuery.NoCaching" && has_line "plugin-check-zip: no errors" \
	&& ! has "includes/Sync/JobManager.php:120"
check "warnings only: exit 0, counts by code, no per-finding lines" $?
run --summarize "$W/warnings.json" --verbose
rc_is 0 && has_line "  WARNING  includes/Sync/JobManager.php:120  WordPress.DB.DirectDatabaseQuery.DirectQuery  Use of a direct database call is discouraged."
check "--verbose lists each warning" $?
run --summarize "$W/errors.json"
rc_is 1 && has_line "ERROR 2 / WARNING 1" && has_line "      1  ERROR    WordPress.WP.I18n.TextDomainMismatch" \
	&& has_line "      1  ERROR    no_plugin_readme" && has_line "      1  WARNING  missing_composer_json_file" \
	&& has_line "  ERROR  readme.txt  no_plugin_readme  The plugin readme.txt does not exist." \
	&& has_line "  ERROR  includes/Admin/RestController.php:496  WordPress.WP.I18n.TextDomainMismatch  Mismatched text domain. Expected 'a' but got 'b'." \
	&& has_line "plugin-check-zip: 2 error(s); fix them before releasing" && ! has "composer.json  missing" && ! has "no errors"
check "errors: exit 1, every error listed (file-level without a line number), warnings not" $?
run --summarize "$W/success.txt"
rc_is 0 && has_line "ERROR 0 / WARNING 0" && has_line "plugin-check-zip: no errors"
check "the Success line counts as nothing found" $?
run --summarize "$W/success-ja.txt"
rc_is 0 && has_line "ERROR 0 / WARNING 0"
check "a translated Success line counts as nothing found" $?
run --summarize "$W/empty-array.json"
rc_is 0 && has_line "ERROR 0 / WARNING 0" && has_line "plugin-check-zip: no errors"
check "an empty array (all findings ignored) counts as nothing found" $?
for f in success-two-lines.txt not-json.txt no-code.json not-array.json empty.json two-docs.json; do
	run --summarize "$W/$f"
	rc_is 1 && has "could not read the Plugin Check results" && ! has "no errors"
	check "unreadable results stop (fail closed): $f" $?
done
run --summarize "$W/unknown-type.json"
rc_is 1 && has "unknown result type(s)" && has "NOTICE"
check "an unknown result type stops and is named" $?
run --summarize "$W/missing.json"
rc_is 1 && has "results file not found"
check "a missing results file stops" $?
(cd "$W" && "$BASH" "$SCRIPT" --summarize warnings.json >/dev/null 2>&1)
check "--summarize reads a relative path from the current directory" $?

echo "arguments"
cd "$W/project" || exit 1
run --bogus
rc_is 2
check "unknown option: usage, exit 2" $?
run
rc_is 2 && has "--zip is required"
check "no --zip: exit 2" $?
run --zip
rc_is 2
check "--zip without a value: exit 2" $?
run --zip ''
rc_is 2 && has "--zip needs a value"
check "--zip with an empty value: exit 2" $?
run --summarize "$W/warnings.json" --zip "$W/good.zip"
rc_is 2 && has "--summarize takes no other option"
check "--summarize with --zip: exit 2" $?
run --summarize "$W/warnings.json" --keep
rc_is 2 && has "--summarize takes no other option"
check "--summarize with --keep: exit 2" $?
run --summarize "$W/warnings.json" -- --checks=x
rc_is 2 && has "--summarize takes no other option"
check "--summarize with options after --: exit 2" $?
run --zip "$W/good.zip" --env web
rc_is 2 && has "unknown env: web"
check "unknown env: exit 2" $?
for codes in 'a b' 'a,,b' ',a' 'a;rm -rf x'; do
	run --zip "$W/good.zip" --ignore-codes "$codes"
	rc_is 2 && has "--ignore-codes takes comma-separated result codes"
	check "malformed --ignore-codes '$codes': exit 2" $?
done
for slug in 'a/b' '../x' '-x' '.hidden'; do
	run --zip "$W/good.zip" --slug "$slug"
	rc_is 2 && has "--slug must be a plugin directory name"
	check "malformed --slug '$slug': exit 2" $?
done
for arg in --ignore-errors --ignore-errors=false --ignore-warnings --severity=7 --error-severity=5 --warning-severity=5 \
	--exclude-checks=late_escaping --exclude-directories=vendor --exclude-files=a.php --use-pcpignore --ai --ai-model=x \
	--include-low-severity-errors --checks --categories= --mode=other --debug; do
	run --zip "$W/good.zip" -- "$arg"
	rc_is 2 && has "${arg} is not passed to wp plugin check"
	check "refused after --: $arg" $?
done
for arg in --format=json --format --fields=code --slug=x; do
	run --zip "$W/good.zip" -- "$arg"
	rc_is 2 && has "${arg} is set by this script"
	check "refused after -- (set by the script): $arg" $?
done
run --zip "$W/good.zip" -- --ignore-codes=x
rc_is 2 && has "pass --ignore-codes before --"
check "refused after --: --ignore-codes (use the script's option)" $?
run --zip "$W/good.zip" -- --include-experimental late_escaping
rc_is 2 && has "late_escaping: pass wp plugin check options as --name=value"
check "refused after --: a positional value" $?
if [ -s "$W/log/npx.log" ]; then bad "argument errors stop before wp-env is called"; else ok "argument errors stop before wp-env is called"; fi
(cd "$W" && "$BASH" "$SCRIPT" --zip "$W/good.zip" >"$W/out.txt" 2>&1)
[ $? -eq 1 ] && in_file "run this from the directory that holds .wp-env.json" "$W/out.txt"
check "no .wp-env.json in the current directory: exit 1" $?

echo "run (wp-env 10: install-path)"
reset
run --zip "$W/good.zip"
rc_is 0 && has_line "plugin-check-zip: $W/good.zip (3 files, main file my-plugin/my-plugin.php) checked as my-plugin (from the ZIP's top-level directory) with Plugin Check 2.2.0 on wp-env cli" \
	&& has_line "ERROR 0 / WARNING 3" && has_line "plugin-check-zip: no errors" && ! has "ignored codes" && ! has "extra wp plugin check options"
check "clean run: exit 0, heading with the zip, files, main file, slug, Plugin Check version and env" $?
grep -qE "^plugin check $W/install/WordPress/plugin-check-zip\.[A-Za-z0-9]{6}/plugin/my-plugin --slug=my-plugin --format=strict-json --fields=file,line,column,type,code,message\$" "$W/log/wp.log"
check "wp plugin check gets the extracted directory by path, --slug and strict-json, nothing else" $?
in_file "my-plugin.php" "$W/log/plugin-ls" && in_file "includes" "$W/log/plugin-ls" && in_file "readme.txt" "$W/log/plugin-ls"
check "the extracted plugin is in place when the check runs" $?
in_file ".htaccess" "$W/log/work-ls" && in_file "plugin" "$W/log/work-ls"
check "the work directory holds an .htaccess next to the plugin" $?
in_file "install-path" "$W/log/npx.log" && ! in_file "status" "$W/log/npx.log" && [ "$(cat "$W/log/run-env")" = cli ]
check "wp-env 10: the install path comes from install-path; the check runs in cli" $?
if [ "$(left WordPress)" = 0 ]; then ok "the work directory is removed after the run"; else bad "the work directory is removed after the run"; fi
grep -qE '^cd /var/www/html/plugin-check-zip\.[A-Za-z0-9]{6} ' "$W/log/inner-raw.sh" \
	&& grep -qE '^wp plugin check /var/www/html/plugin-check-zip\.[A-Za-z0-9]{6}/plugin/my-plugin --slug=my-plugin ' "$W/log/inner-raw.sh"
check "the container command enters the work directory and checks the plugin by their container paths" $?

echo "run (wp-env 11: status --json)"
reset
export FAKE_WPENV=11
run --zip "$W/good.zip"
rc_is 0 && has_line "ERROR 0 / WARNING 3" && in_file "status --json" "$W/log/npx.log" && [ "$(left WordPress)" = 0 ]
check "wp-env 11: the install path comes from status --json (after a notice line)" $?
reset
export FAKE_WPENV=11 FAKE_NO_INSTALL=1
run --zip "$W/good.zip"
rc_is 1 && has "could not find this directory's wp-env install path" && [ ! -f "$W/log/wp.log" ]
check "no install path from either command: exit 1 before anything runs" $?
reset
export FAKE_INSTALL="$W/elsewhere"
run --zip "$W/good.zip"
rc_is 1 && has "has no WordPress/ directory"
check "an install path without the site directory: exit 1" $?
export FAKE_INSTALL="$W/install"

echo "run: results, options and env"
reset
export FAKE_PC_RESULTS="$W/errors.json"
run --zip "$W/good.zip"
rc_is 1 && has_line "ERROR 2 / WARNING 1" && has_line "plugin-check-zip: 2 error(s); fix them before releasing" && [ "$(left WordPress)" = 0 ]
check "errors found: exit 1, work directory removed" $?
reset
export FAKE_PC_RESULTS="$W/success.txt"
run --zip "$W/good.zip"
rc_is 0 && has_line "ERROR 0 / WARNING 0"
check "nothing found (the Success line): exit 0" $?
reset
export FAKE_PC_RESULTS="$W/empty-array.json"
run --zip "$W/good.zip" --ignore-codes no_plugin_readme,plugin_updater_detected
rc_is 0 && has_line "plugin-check-zip: ignored codes: no_plugin_readme,plugin_updater_detected (findings with these codes are not counted)" \
	&& grep -q -- "--fields=file,line,column,type,code,message --ignore-codes=no_plugin_readme,plugin_updater_detected\$" "$W/log/wp.log"
check "--ignore-codes is passed to Plugin Check and printed" $?
reset
run --zip "$W/good.zip" -- --checks=late_escaping,i18n_usage --categories=security --include-experimental --mode=update
rc_is 0 && has_line "plugin-check-zip: extra wp plugin check options: --checks=late_escaping\\,i18n_usage --categories=security --include-experimental --mode=update (not the default full run)" \
	&& grep -q -- "--fields=file,line,column,type,code,message --checks=late_escaping,i18n_usage --categories=security --include-experimental --mode=update\$" "$W/log/wp.log"
check "options that select checks are passed after the fixed ones and printed" $?
reset
run --zip "$W/good.zip" --env tests-cli
rc_is 0 && [ "$(cat "$W/log/run-env")" = tests-cli ] && grep -q "^plugin check $W/install/tests-WordPress/plugin-check-zip\." "$W/log/wp.log" \
	&& has "on wp-env tests-cli" && [ "$(left tests-WordPress)" = 0 ]
check "--env tests-cli runs in tests-cli on the tests site" $?
reset
run --zip "$W/main-elsewhere.zip" --slug my-plugin
rc_is 0 && has "main file my-plugin/plugin.php" && has "(from --slug)"
check "the main file is the top-level PHP file with a Plugin Name header, whatever its name" $?
reset
run --zip ../good.zip
rc_is 0 && has "plugin-check-zip: $W/good.zip (3 files"
check "a relative --zip is read from the current directory" $?
reset
cp "$W/good.zip" "$W/project/local.zip"
run --zip local.zip
rc_is 0 && has "plugin-check-zip: local.zip (3 files"
check "a zip under the current directory is shown by its relative path" $?
rm -f "$W/project/local.zip"

echo "run: --keep"
reset
run --zip "$W/good.zip" --keep
kept=$(find "$W/install/WordPress" -mindepth 1 -maxdepth 1 -name 'plugin-check-zip.*')
rc_is 0 && [ -n "$kept" ] && has_line "plugin-check-zip: kept $kept (plugin/my-plugin, results.json, stderr.txt, version.txt, run.log)" \
	&& [ -f "$kept/results.json" ] && [ -f "$kept/plugin/my-plugin/my-plugin.php" ]
check "--keep keeps the work directory and names it" $?
run --summarize "$kept/results.json"
rc_is 0 && has_line "ERROR 0 / WARNING 3"
check "--summarize re-reads the kept results" $?
grep -c "kept " <<<"$(run --zip "$W/good.zip" --keep; printf '%s' "$OUT")" | grep -qx 1
check "--keep names the kept directory once" $?
reset
export FAKE_PC_STDERR="PHP Warning: x"
run --zip "$W/good.zip" --keep
kept=$(find "$W/install/WordPress" -mindepth 1 -maxdepth 1 -name 'plugin-check-zip.*')
rc_is 1 && [ -n "$kept" ] && has_line "plugin-check-zip: kept $kept (stopped before the end)" && [ -f "$kept/stderr.txt" ]
check "--keep with a run that stops: the directory is kept and named" $?
reset
mkdir "$W/install/WordPress/plugin-check-zip.Old123"
run --zip "$W/good.zip"
rc_is 0 && has "note: other work directories exist" && has "plugin-check-zip.Old123" && [ -d "$W/install/WordPress/plugin-check-zip.Old123" ]
check "a directory left by an earlier run is named, not removed" $?
rm -rf "$W/install/WordPress/plugin-check-zip.Old123"

echo "run: failures in the container"
reset
export FAKE_MOUNT="$W/elsewhere"
run --zip "$W/good.zip"
rc_is 1 && has "is not visible in the cli container as /var/www/html/plugin-check-zip." && has 'a local "core"' && ! has "did not finish" && [ "$(left WordPress)" = 0 ]
check "a work directory the container cannot see: its own message, exit 1, removed" $?
reset
export FAKE_PC_MISSING=1
run --zip "$W/good.zip"
rc_is 1 && has "wp plugin check did not finish in the cli container" && has "could not be found" && [ "$(left WordPress)" = 0 ]
check "Plugin Check not installed: exit 1 with wp's error, removed" $?
reset
export FAKE_PC_FAIL=1
run --zip "$W/good.zip"
rc_is 1 && has "did not finish" && has "Error: Invalid plugin" && [ "$(left WordPress)" = 0 ]
check "wp plugin check fails: exit 1 with its stderr, removed" $?
reset
export FAKE_PC_STDERR="PHP Warning: Undefined variable \$x"
run --zip "$W/good.zip"
rc_is 1 && has "printed warnings" && has "PHP Warning: Undefined variable" && ! has "no errors" && [ "$(left WordPress)" = 0 ]
check "anything on stderr stops: the results may be incomplete" $?
reset
export FAKE_PC_GET_STDERR="PHP Deprecated: from the version lookup"
run --zip "$W/good.zip"
rc_is 1 && has "printed warnings" && has "PHP Deprecated: from the version lookup" && ! has "no errors" && [ "$(left WordPress)" = 0 ]
check "a warning from the version lookup (wp plugin get) stops too" $?
reset
export FAKE_PC_RESULTS="$W/not-json.txt"
run --zip "$W/good.zip"
rc_is 1 && has "could not read the Plugin Check results" && [ "$(left WordPress)" = 0 ]
check "unreadable results from the run stop, removed" $?
reset
export FAKE_PC_VERSION=""
run --zip "$W/good.zip"
rc_is 1 && has "could not read the Plugin Check version"
check "no Plugin Check version: exit 1" $?
reset
export FAKE_PC_VERSION="Deprecated: something"
run --zip "$W/good.zip"
rc_is 1 && has "could not read the Plugin Check version"
check "a version line that is not a version: exit 1" $?
reset
export FAKE_PC_VERSION="1.5.0" FAKE_PC_FAIL=1
run --zip "$W/good.zip"
rc_is 1 && has "Plugin Check 1.5.0 is older than 1.6.0" && ! has "did not finish"
check "Plugin Check older than 1.6.0 (strict-json fails): that is the reason given" $?
reset
export FAKE_PC_VERSION="1.6.0"
run --zip "$W/good.zip"
rc_is 0 && has "with Plugin Check 1.6.0 on"
check "Plugin Check 1.6.0 is accepted" $?
reset
export FAKE_PC_VERSION="2.1.0"
run --zip "$W/good.zip" -- --categories=security
rc_is 1 && has "Plugin Check 2.1.0 does not reject an unknown category"
check "--categories with Plugin Check older than 2.2.0: exit 1" $?
reset
export FAKE_PC_VERSION="2.1.0"
run --zip "$W/good.zip" -- --checks=late_escaping
rc_is 0
check "--checks with Plugin Check 2.1.0: accepted" $?
reset
export FAKE_PC_VERSION="2.2.0-beta1"
run --zip "$W/good.zip" -- --categories=security
rc_is 0 && has "with Plugin Check 2.2.0-beta1 on"
check "a version with a suffix is compared by its numbers" $?
reset
export FAKE_PC_VERSION="1.5-rc7" FAKE_PC_FAIL=1
run --zip "$W/good.zip"
rc_is 1 && has "Plugin Check 1.5-rc7 is older than 1.6.0"
check "a suffix is not read as more digits (1.5-rc7 is older than 1.6.0)" $?

echo "zip checks"
reset
run --zip "$W/none.zip"
rc_is 1 && has "zip not found: $W/none.zip" && [ "$(left WordPress)" = 0 ]
check "a missing zip: exit 1, nothing left" $?
run --zip "$W/not-a.zip"
rc_is 1 && has "could not list" && [ "$(left WordPress)" = 0 ]
check "not a zip: exit 1" $?
run --zip "$W/wrong-top.zip" --slug my-plugin
rc_is 1 && has "must contain exactly one top-level directory 'my-plugin/'" && has "(found: other-name"
check "--slug that is not the top-level directory: exit 1" $?
run --zip "$W/two-tops.zip"
rc_is 1 && has "must contain exactly one top-level directory" && has "extra.txt"
check "two top-level entries: exit 1" $?
run --zip "$W/top-file.zip"
rc_is 1 && has "has a top-level file 'my-plugin.php', not a directory"
check "a single top-level file, no directory: exit 1" $?
run --zip "$W/bad-name.zip"
rc_is 1 && has "is not a plugin directory name: My Plugin"
check "a top-level directory that is not a slug: exit 1" $?
run --zip "$W/slip.zip"
rc_is 1 && has "has entries outside its own directory" && has "my-plugin/../evil.php"
check "a .. entry: exit 1" $?
run --zip "$W/absolute.zip"
rc_is 1 && has "has entries outside its own directory" && has "/tmp/evil.php"
check "an absolute entry: exit 1" $?
run --zip "$W/backslash.zip"
rc_is 1 && has "with backslashes"
check "a backslash entry: exit 1" $?
run --zip "$W/symlink.zip"
rc_is 1 && has "contains symbolic links" && has "my-plugin/link" && [ "$(left WordPress)" = 0 ] && [ ! -f "$W/log/wp.log" ]
check "a symbolic link: exit 1 before the check, work directory removed" $?
run --zip "$W/dup.zip"
rc_is 1 && has "has entries with the same name" && has "my-plugin/a.php" && [ ! -f "$W/log/wp.log" ] && [ "$(left WordPress)" = 0 ]
check "two entries with the same name: exit 1 before extracting" $?
run --zip "$W/case.zip"
rc_is 1 && has "has entries with the same name (or names that differ only in case)" && has "my-plugin/readme.txt"
check "names that differ only in case: exit 1" $?
run --zip "$W/no-header.zip"
rc_is 1 && has "has no main plugin file" && [ ! -f "$W/log/wp.log" ]
check "no top-level PHP file with a Plugin Name header: exit 1" $?

echo "--build"
reset
rm -f "$W/project/dist.zip"
run --build "cp '$W/good.zip' dist.zip" --zip dist.zip
rc_is 0 && has "building: cp" && has "plugin-check-zip: dist.zip (3 files" && [ "$(left WordPress)" = 0 ]
check "--build writes the zip first, then it is checked" $?
reset
run --build "cp '$W/good2.zip' dist.zip" --zip dist.zip
rc_is 0 && has "plugin-check-zip: dist.zip (1 files"
check "--build rewriting an existing zip: the new one is checked" $?
reset
run --build "cp '$W/good2.zip' dist.zip" --zip dist.zip
rc_is 0
check "--build writing the same bytes again (newer file): accepted" $?
reset
run --build "true" --zip dist.zip
rc_is 1 && has "the build command did not rewrite dist.zip" && [ ! -f "$W/log/wp.log" ] && [ "$(left WordPress)" = 0 ]
check "--build that leaves an old zip untouched: exit 1, the old zip is not checked" $?
reset
rm -f "$W/project/dist.zip"
run --build "true" --zip dist.zip
rc_is 1 && has "the build command did not write dist.zip"
check "--build that writes no zip: exit 1" $?
reset
run --build "echo building-fails; exit 3" --zip dist.zip
rc_is 1 && has "building-fails" && has "the build command failed (exit 3)" && [ ! -f "$W/log/wp.log" ] && [ "$(left WordPress)" = 0 ]
check "a failing build: exit 1, nothing checked" $?
run --build "" --zip dist.zip
rc_is 2
check "--build with an empty command: exit 2" $?

echo "signals"
reset
export FAKE_PC_HANG=1
"$BASH" "$SCRIPT" --zip "$W/good.zip" >"$W/sig-out.txt" 2>&1 </dev/null &
pid=$!
i=0
while [ ! -f "$W/log/started" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
if [ -f "$W/log/started" ] && [ "$(left WordPress)" = 1 ]; then ok "TERM: the run is in the check with its work directory in place"; else bad "TERM: the run is in the check with its work directory in place"; fi
t0=$(date +%s)
kill -TERM "$pid" 2>/dev/null
wait "$pid"
rc=$?
t1=$(date +%s)
: >"$W/log/release"
[ "$rc" -eq 143 ] && [ "$(left WordPress)" = 0 ] && ! grep -q "no errors" "$W/sig-out.txt"
check "TERM: exits 143 and removes the work directory (exit $rc)" $?
if [ $((t1 - t0)) -le 5 ]; then ok "TERM: stops without waiting for the check in the container to end ($((t1 - t0)) s)"; else bad "TERM: stops without waiting for the check in the container to end ($((t1 - t0)) s)"; fi
# Released, a check still running would finish now.
i=0
while [ ! -f "$W/log/wp-finished" ] && [ "$i" -lt 10 ]; do sleep 0.1; i=$((i + 1)); done
if [ ! -f "$W/log/wp-finished" ]; then ok "TERM: the check itself is stopped too"; else bad "TERM: the check itself is stopped too"; fi
# Ctrl-C reaches the whole process group of the terminal: start the run in a group of its own (a background
# command of a script would otherwise start with Ctrl-C ignored) and send INT to the group.
reset
export FAKE_PC_HANG=1
set -m
"$BASH" "$SCRIPT" --zip "$W/good.zip" >"$W/sig-out.txt" 2>&1 </dev/null &
pid=$!
set +m
i=0
while [ ! -f "$W/log/started" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
kill -INT -- "-$pid" 2>/dev/null
wait "$pid"
rc=$?
: >"$W/log/release"
i=0
while [ ! -f "$W/log/wp-finished" ] && [ "$i" -lt 10 ]; do sleep 0.1; i=$((i + 1)); done
name="Ctrl-C (INT to the process group): exits 130, removes the work directory and stops the check (exit $rc)"
if [ "$rc" -eq 130 ] && [ "$(left WordPress)" = 0 ] && [ ! -f "$W/log/wp-finished" ]; then ok "$name"; else bad "$name"; fi
reset
"$BASH" "$SCRIPT" --build "touch '$W/log/started'; sh -c 'sleep 2; touch \"$W/log/late\"'; true" --zip "$W/project/never.zip" >"$W/sig-out.txt" 2>&1 </dev/null &
pid=$!
i=0
while [ ! -f "$W/log/started" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
t0=$(date +%s)
kill -HUP "$pid" 2>/dev/null
wait "$pid"
rc=$?
t1=$(date +%s)
name="HUP during --build: exits 129 at once and removes the work directory (exit $rc, $((t1 - t0)) s)"
if [ "$rc" -eq 129 ] && [ "$(left WordPress)" = 0 ] && [ $((t1 - t0)) -le 5 ]; then ok "$name"; else bad "$name"; fi
i=0
while [ ! -f "$W/log/late" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if [ ! -f "$W/log/late" ]; then ok "HUP during --build: the build's own children are stopped too"; else bad "HUP during --build: the build's own children are stopped too"; fi

reset
"$BASH" "$SCRIPT" --zip "$W/good.zip" 2>/dev/null </dev/null | true
if [ "$(left WordPress)" = 0 ]; then ok "output piped into a reader that has exited (SIGPIPE): the work directory is removed"; else bad "output piped into a reader that has exited (SIGPIPE): the work directory is removed"; fi

# A build that uses the terminal (stty on /dev/tty) runs to the end when the script runs on one: it is not
# stopped (SIGTTOU) as it would be in a background process group.
reset
rm -f "$W/project/dist.zip"
if tty_rc=$(python3 - "$BASH" "$SCRIPT" "$W" <<'PTY'
import os, pty, select, sys, time
bash, script, W = sys.argv[1:4]
good = os.path.join(W, 'good.zip')
args = [bash, script, '--build', "stty -echo </dev/tty; stty echo </dev/tty; cp '%s' dist.zip" % good, '--zip', 'dist.zip']
pid, fd = pty.fork()
if pid == 0:
    os.chdir(os.path.join(W, 'project'))
    os.execvp(bash, args)
deadline = time.time() + 10
while time.time() < deadline:
    if select.select([fd], [], [], 0.1)[0]:
        try:
            os.read(fd, 4096)
        except OSError:
            pass
    done, status = os.waitpid(pid, os.WNOHANG)
    if done:
        print(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 'signal')
        sys.exit(0)
os.kill(pid, 9)
os.waitpid(pid, 0)
print('hung')
PTY
); then :; else tty_rc=error; fi
name="a build that uses the terminal is not stopped (on a pty: ${tty_rc})"
if [ "$tty_rc" = 0 ]; then ok "$name"; else bad "$name"; fi

# A signal during the clean-up of a finished run: ignored, so the clean-up ends and the exit code is the run's.
mkdir -p "$W/rmbin"
cat >"$W/rmbin/rm" <<'EOF'
#!/bin/bash
case "$*" in
	*plugin-check-zip.*)
		: >"$FAKE_LOG/rm-started"
		i=0
		while [ ! -f "$FAKE_LOG/rm-release" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
		;;
esac
exec /bin/rm "$@"
EOF
chmod +x "$W/rmbin/rm"
reset
run --zip "$W/good.zip"
want=$RC
reset
PATH="$W/rmbin:$PATH" "$BASH" "$SCRIPT" --zip "$W/good.zip" >"$W/sig-out.txt" 2>&1 </dev/null &
pid=$!
i=0
while [ ! -f "$W/log/rm-started" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
kill -TERM "$pid" 2>/dev/null
: >"$W/log/rm-release"
wait "$pid"
rc=$?
name="TERM during the clean-up of a finished run: ignored (exit $rc, the run's $want)"
if [ -f "$W/log/rm-started" ] && [ "$rc" -eq "$want" ] && [ "$(left WordPress)" = 0 ]; then ok "$name"; else bad "$name"; fi

echo ""
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
