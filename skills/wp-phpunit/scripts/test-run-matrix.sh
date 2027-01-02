#!/usr/bin/env bash
# Scenario tests for run-matrix.py (no network, no MySQL, no PHPUnit).
# Usage: bash test-run-matrix.sh [path/to/run-matrix.py]
# PYTHON=/usr/bin/python3 runs the script with another python3.
#
# PHP is real. curl and svn serve made-up archives, php answers the db-* commands
# itself, and vendor/ holds stand-ins for PHPUnit's configuration loader and for
# phpunit, whose output was copied from PHPUnit 9.6.31.
# The helper functions are called through expect.
# Code for PHP, Python and sh stands in single quotes.
# shellcheck disable=SC2329,SC2016
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/run-matrix.py}"
PYTHON="${PYTHON:-python3}"
if ! REAL_PHP="$(command -v php)"; then
	echo "  skip - php is not installed"
	echo "passed: 0, failed: 0"
	exit 0
fi
export REAL_PHP PYTHON
TOP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TOP"' EXIT
# Every path in the tests has a space, an apostrophe and an ampersand in it.
W="$TOP/it's a & b"
mkdir -p "$W/bin" "$W/stub/www" "$W/home" "$W/tmp"
cd "$W" || exit 2
export HOME="$W/home" STUB="$W/stub" TMPDIR="$W/tmp"
export PATH="$W/bin:$PATH"
unset XDG_CACHE_HOME WP_TESTS_DIR WP_CORE_DIR WC_DIR RUN_MATRIX_DB_PASS
CACHE="$HOME/.cache/wp-phpunit-matrix"
PLUGIN="$W/my plugin"
PASS=0
FAIL=0
RC=""
OUT=""
ERR=""

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
# expect NAME CMD...: CMD must succeed.
expect() {
	local name="$1"
	shift
	if "$@"; then ok "$name"; else
		bad "$name"
		printf '%s\n' "exit $RC" "$OUT" "$ERR" | LC_ALL=C sed 's/^/         | /'
	fi
}
not() { ! "$@"; }
status() { [ "$RC" -eq "$1" ]; }
out_has() { LC_ALL=C grep -qF -- "$1" <<<"$OUT"; }
out_line() { LC_ALL=C grep -qxF -- "$1" <<<"$OUT"; }
out_like() { LC_ALL=C grep -qE -- "$1" <<<"$OUT"; }
err_has() { LC_ALL=C grep -qF -- "$1" <<<"$ERR"; }
# refused TEXT: exit 2 with the script's own message, and no test was started.
refused() { status 2 && err_has "run-matrix.py: $1" && [ ! -s "$STUB/started" ]; }
fetched() { LC_ALL=C grep -qF -- "$1" "$STUB/urls"; }
downloads() { LC_ALL=C grep -cE '\.zip$|/tests/phpunit/' "$STUB/urls"; }
no_downloads() { [ "$(downloads)" -eq 0 ]; }
databases() { [ "$(find "$STUB/db" -type f | wc -l)" -eq "$1" ]; }
runs_left() { [ "$(find "$CACHE/runs" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)" -eq "$1" ]; }
no_leftovers() { databases 0 && runs_left 0; }
# run ARGS...: in the plugin's directory. stdout in $OUT, stderr in $ERR, the status in $RC.
run() {
	: >"$STUB/urls"; : >"$STUB/started"; : >"$STUB/dbcalls"
	(cd "$PLUGIN" && exec "$PYTHON" -B "$SCRIPT" "$@") >"$W/out" 2>"$W/err"
	RC=$?
	OUT="$(cat "$W/out")"
	ERR="$(cat "$W/err")"
}

# --- stand-ins -------------------------------------------------------------------

cat >"$W/bin/curl" <<'E'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
	case "$1" in
		-o) out="$2"; shift 2 ;;
		-w | --connect-timeout | --max-time | --retry) shift 2 ;;
		-*) shift ;;
		*) url="$1"; shift ;;
	esac
done
printf '%s\n' "$url" >>"$STUB/urls"
if [ -n "${CURL_FAIL:-}" ] && [[ "$url" == *"$CURL_FAIL"* ]]; then
	echo "curl: (18) transfer closed with outstanding read data remaining" >&2
	exit 18
fi
if [ -n "${CURL_500:-}" ] && [[ "$url" == *"$CURL_500"* ]]; then printf 500; exit 0; fi
if [ -n "${CURL_HANG:-}" ] && [[ "$url" == *"$CURL_HANG"* ]]; then
	echo $$ >"$STUB/grandchild"
	exec sleep 60
fi
# Another run is faster: it has the same version in place before this download ends.
if [ -n "${CURL_RACE:-}" ] && [[ "$url" == *.zip ]]; then cp -R "$CURL_RACE" "${CURL_RACE%.other}"; fi
file="$STUB/www/$(printf '%s' "$url" | tr -c 'A-Za-z0-9.\n-' '_')"
if [ -f "$file" ]; then cp "$file" "$out"; printf 200; else echo "404 Not Found" >"$out"; printf 404; fi
E
cat >"$W/bin/svn" <<'E'
#!/usr/bin/env bash
for last in "$@"; do before="${url:-}"; url="$last"; done
target="$url" url="$before"
printf '%s\n' "$url" >>"$STUB/urls"
if [ -n "${SVN_FAIL:-}" ] && [[ "$url" == *"$SVN_FAIL"* ]]; then
	mkdir "$target"
	echo "svn: E170013: Unable to connect to a repository" >&2
	exit 1
fi
case "$url" in
	*/includes/) cp -R "$STUB/library/includes" "$target" ;;
	*/data/) mkdir "$target" ;;
esac
E
cat >"$W/bin/cp" <<'E'
#!/usr/bin/env bash
# A file system that cannot clone.
if [ -n "${CP_NO_CLONE:-}" ]; then
	case "$1 $2" in
		*-cR* | *--reflink*) mkdir -p "${@: -1}/half"; echo "cp: clonefile failed: Not supported" >&2; exit 1 ;;
	esac
fi
exec /bin/cp "$@"
E
cat >"$W/bin/php" <<'E'
#!/usr/bin/env bash
case "${2:-}" in
	db-*)
		shift
		printf '%s|%s|%s|%s\n' "$*" "$RUN_MATRIX_DB_HOST" "$RUN_MATRIX_DB_USER" "$RUN_MATRIX_DB_PASS" >>"$STUB/dbcalls"
		command="$1"
		shift
		if [ "$command" = "${DB_FAIL:-}" ] && [[ "$*" == *"${DB_FAIL_NAME:-}" ]]; then
			echo "MySQL says no" >&2
			exit "${DB_FAIL_CODE:-1}"
		fi
		case "$command" in
			db-create)
				: >"$STUB/db/$1"
				if [ -n "${DB_LOST:-}" ]; then echo "MySQL server has gone away" >&2; exit 1; fi
				if [ -n "${DB_KILL:-}" ]; then kill -9 "$PPID"; fi
				;;
			db-drop) for name in "$@"; do rm -f "$STUB/db/$name"; done ;;
		esac
		exit 0 ;;
	split)
		"$REAL_PHP" "$@" || exit
		[ -z "${SPLIT_EDIT:-}" ] || "$PYTHON" -c 'import json,sys
d = json.load(open(sys.argv[1]))
exec(sys.argv[2])
json.dump(d, open(sys.argv[1], "w"))' "$7" "$SPLIT_EDIT"
		exit 0 ;;
esac
if [ "${1:-}" = -r ] && [ -n "${FAKE_PHP_VERSION:-}" ]; then printf '%s' "$FAKE_PHP_VERSION"; exit 0; fi
exec "$REAL_PHP" "$@"
E
chmod +x "$W/bin/"*
mkdir "$STUB/db"

# WordPress loads what tests_add_filter() registered; the test library is the
# part of the real one that finds its config.
mkdir -p "$STUB/library/includes"
cat >"$STUB/library/includes/functions.php" <<'E'
<?php
function tests_add_filter( $name, $callback ) { $GLOBALS['fake_hooks'][] = $callback; }
E
echo '<?php' >"$STUB/library/includes/install.php"
cat >"$STUB/library/includes/bootstrap.php" <<'E'
<?php
$config_file_path = defined( 'WP_TESTS_CONFIG_FILE_PATH' ) ? WP_TESTS_CONFIG_FILE_PATH : dirname( __DIR__ ) . '/wp-tests-config.php';
require_once $config_file_path;
require_once __DIR__ . '/functions.php';
require_once ABSPATH . 'wp-settings.php';
E
cat >"$STUB/wp-settings.php" <<'E'
<?php foreach ( $GLOBALS['fake_hooks'] ?? array() as $callback ) { $callback(); }
E
cat >"$STUB/class-woocommerce.php" <<'E'
<?php class WooCommerce {} define( 'WC_VERSION', strtok( '%s', '-' ) );
E
# site URL: the file that the stand-in for curl serves for URL
site() { printf '%s' "$STUB/www/$(printf '%s' "$1" | tr -c 'A-Za-z0-9.\n-' '_')"; }
# wordpress VERSION [VERSION-IN-THE-ARCHIVE]
wordpress() {
	printf "<?php\n\$wp_version = '%s-src';\n\$required_php_version = '7.4';\n" "$1" \
		>"$(site "https://develop.svn.wordpress.org/tags/$1/src/wp-includes/version.php")"
	"$PYTHON" -c 'import os, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("wordpress/wp-settings.php", open(os.environ["STUB"] + "/wp-settings.php").read())
    z.writestr("wordpress/wp-includes/version.php", "<?php\n$wp_version = \x27%s\x27;\n$required_php_version = \x277.4\x27;\n" % sys.argv[2])
    z.writestr("wordpress/wp-content/plugins/index.php", "<?php\n")' \
		"$(site "https://wordpress.org/wordpress-$1.zip")" "${2:-$1}"
}
# woocommerce VERSION REQUIRES-WP REQUIRES-PHP
woocommerce() {
	local head
	head="$(printf '<?php\n/**\n * Plugin Name: WooCommerce\n * Version: %s\n * Requires at least: %s\n * Requires PHP: %s\n */\nrequire __DIR__ . "/includes/class-woocommerce.php";\n' "$1" "$2" "$3")"
	printf '%s\n' "$head" >"$(site "https://plugins.svn.wordpress.org/woocommerce/tags/$1/woocommerce.php")"
	"$PYTHON" -c 'import os, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("woocommerce/woocommerce.php", sys.argv[3])
    z.writestr("woocommerce/includes/class-woocommerce.php", open(os.environ["STUB"] + "/class-woocommerce.php").read() % sys.argv[2])' \
		"$(site "https://downloads.wordpress.org/plugin/woocommerce.$1.zip")" "$1" "$head"
}
WP_API="$(site 'https://api.wordpress.org/core/version-check/1.7/')"
WC_API="$(site 'https://api.wordpress.org/plugins/info/1.2/?action=plugin_information&request[slug]=woocommerce&request[fields][sections]=0')"
echo '{"offers":[{"response":"upgrade","current":"7.2","version":"7.2"},{"response":"autoupdate","current":"7.1.5"}]}' >"$WP_API"
echo '{"name":"WooCommerce","slug":"woocommerce","version":"11.4.2"}' >"$WC_API"
wordpress 7.2
wordpress 7.1.5
wordpress 7.0.9
woocommerce 11.4.2 7.1 7.4
woocommerce 11.5.0-beta.1 7.1 7.4

# The stand-in for PHPUnit. What a test file "does" is written in its text.
mkdir -p "$PLUGIN/vendor/bin" "$PLUGIN/tests/Unit/deep" "$PLUGIN/tests/Other"
cat >"$PLUGIN/vendor/autoload.php" <<'E'
<?php
namespace PHPUnit\Runner {
	interface BeforeTestHook {}
	interface AfterSkippedTestHook {}
	interface AfterTestWarningHook {}
}
namespace PHPUnit\Runner { class Version { static function id() { return getenv( 'FAKE_PHPUNIT' ) ?: '9.6.31'; } } }
namespace SebastianBergmann\FileIterator {
	class Facade {
		function getFilesAsArray( $path, $suffix, $prefix, $exclude ) {
			$files = array();
			if ( is_dir( $path ) ) {
				foreach ( new \RecursiveIteratorIterator( new \RecursiveDirectoryIterator( $path, \FilesystemIterator::SKIP_DOTS ) ) as $file ) {
					$name = $file->getFilename();
					$real = $file->getRealPath();
					if ( ( '' === $prefix || 0 === strpos( $name, $prefix ) ) && substr( $name, -strlen( $suffix ) ) === $suffix
						&& ! array_filter( $exclude, function ( $e ) use ( $real ) { return 0 === strpos( $real, realpath( $e ) ); } ) ) {
						$files[] = $real;
					}
				}
			}
			sort( $files );
			return $files;
		}
	}
}
namespace PHPUnit\TextUI\XmlConfiguration {
	class Item {
		public $values;
		function __construct( array $values ) { $this->values = $values; }
		function __call( $name, $arguments ) { return $this->values[ $name ]; }
	}
	class Loader {
		function load( $file ) {
			$document = new \DOMDocument();
			$document->load( $file );
			$document->xinclude();
			$xpath    = new \DOMXPath( $document );
			$absolute = function ( $path ) use ( $file ) { return '/' === $path[0] ? $path : dirname( $file ) . '/' . $path; };
			$items    = function ( $query, $node ) use ( $xpath, $absolute ) {
				$list = array();
				foreach ( $xpath->query( $query, $node ) as $item ) {
					$list[] = new Item( array(
						'path'               => $absolute( trim( $item->textContent ) ),
						'suffix'             => $item->getAttribute( 'suffix' ) ?: 'Test.php',
						'prefix'             => $item->getAttribute( 'prefix' ),
						'phpVersion'         => $item->getAttribute( 'phpVersion' ) ?: PHP_VERSION,
						'phpVersionOperator' => new Item( array( 'asString' => $item->getAttribute( 'phpVersionOperator' ) ?: '>=' ) ),
					) );
				}
				return $list;
			};
			$suites   = array();
			foreach ( $xpath->query( '/phpunit/testsuites/testsuite' ) as $suite ) {
				$suites[] = new Item( array(
					'name'        => $suite->getAttribute( 'name' ),
					'directories' => $items( 'directory', $suite ),
					'files'       => $items( 'file', $suite ),
					'exclude'     => new Item( array( 'asArray' => $items( 'exclude', $suite ) ) ),
				) );
			}
			$root = $document->documentElement;
			return new Item( array(
				'testSuite' => $suites,
				'phpunit'   => new Item( array(
					'hasDefaultTestSuite' => $root->hasAttribute( 'defaultTestSuite' ),
					'defaultTestSuite'    => $root->getAttribute( 'defaultTestSuite' ),
					'hasBootstrap'        => $root->hasAttribute( 'bootstrap' ),
					'bootstrap'           => $absolute( $root->getAttribute( 'bootstrap' ) ?: '-' ),
				) ),
			) );
		}
	}
}
E
cat >"$PLUGIN/vendor/bin/phpunit" <<'E'
#!/usr/bin/env php
<?php
file_put_contents( getenv( 'STUB' ) . '/started', json_encode( array( 'argv' => $argv, 'cwd' => getcwd(), 'env' => getenv() ) ) . "\n", FILE_APPEND | LOCK_EX );
$config   = simplexml_load_file( $argv[ array_search( '-c', $argv, true ) + 1 ] );
$document = file_get_contents( $argv[ array_search( '-c', $argv, true ) + 1 ] );
if ( getenv( 'OTHER_CONFIG' ) ) { define( 'WP_TESTS_CONFIG_FILE_PATH', getenv( 'OTHER_CONFIG' ) ); }
if ( getenv( 'OTHER_CONSTANT' ) ) { define( getenv( 'OTHER_CONSTANT' ), 'wordpress_test' ); }
include_once (string) $config['bootstrap'];
if ( false !== getenv( 'RUN_MATRIX_REPORT' ) ) { echo "a child process would report\n"; }
if ( isset( $config['defaultTestSuite'] ) ) { echo "No tests executed!\n"; exit( 0 ); }
echo "PHPUnit 9.6.31 by Sebastian Bergmann and contributors.\n\n";
$filter = '';
foreach ( $argv as $i => $word ) {
	if ( '--filter' === $word ) { $filter = $argv[ $i + 1 ]; }
	if ( 0 === strpos( $word, '--filter=' ) ) { $filter = substr( $word, 9 ); }
}
$extension = null;
foreach ( $config->xpath( 'extensions/extension[@class="Run_Matrix_Extension"]' ) as $node ) {
	if ( getenv( 'NO_EXTENSION' ) ) { break; }
	require_once getcwd() . '/vendor/autoload.php';
	require_once (string) $node['file'];
	$extension = new Run_Matrix_Extension( (string) $node->arguments->string[0], (string) $node->arguments->string[1] );
}
$tests = 0;
$skipped = 0;
$failed = 0;
$text = '';
foreach ( $config->testsuites->testsuite->file as $file ) {
	$text = file_get_contents( (string) $file );
	if ( '' !== $filter && false === strpos( $text, $filter ) ) { continue; }
	if ( false !== strpos( $text, 'LOADED' ) ) { require_once (string) $file; }
	// What PHPUnit tells its extensions: "RUNS <test>", "SKIP <test>, <message>", "DEPENDS <test>, <message>".
	preg_match_all( '/^# (RUNS|SKIP|DEPENDS) ([^,\n]+)(?:, (.*))?$/m', $text, $events, PREG_SET_ORDER );
	foreach ( $extension ? $events : array() as $event ) {
		$extension->executeBeforeTest( $event[2] );
		if ( 'SKIP' === $event[1] ) { $extension->executeAfterSkippedTest( $event[2], $event[3], 0.0 ); }
		if ( 'DEPENDS' === $event[1] ) { $extension->executeAfterTestWarning( $event[2], $event[3], 0.0 ); }
	}
	$tests += substr_count( $text, 'function test' );
	$skipped += substr_count( $text, 'SKIP' );
	$failed += substr_count( $text, 'FAILS' );
	if ( false !== strpos( $text, 'EXIT0' ) ) { exit( 0 ); }
	if ( false !== strpos( $text, 'DIES' ) ) { posix_kill( getmypid(), 9 ); }
	if ( false !== strpos( $text, 'DEPENDS' ) ) {
		echo "Time: 00:00.006, Memory: 6.00 MB\n\nThere was 1 warning:\n\n1) Cart_Test::test_2\nThis test depends on \"Base_Test::test_a\" which does not exist.\n\nWARNINGS!\nTests: 1, Assertions: 0, Warnings: 1.\n";
		exit( 0 );
	}
	if ( false !== strpos( $text, 'JAPANESE' ) ) { echo "失敗しました\n"; exit( 1 ); }
	if ( false !== strpos( $text, 'BACKGROUND' ) ) { exec( 'sh -c \'echo $$ > "$STUB/grandchild"; exec sleep 60\' > /dev/null 2>&1 &' ); }
	if ( false !== strpos( $text, 'DEAF' ) ) { system( 'trap "" TERM; echo $$ > "$STUB/grandchild"; exec sleep 60' ); }
	if ( false !== strpos( $text, 'HANGS' ) ) {
		// A child of its own, as the test library starts install.php.
		system( 'echo $$ > "$STUB/grandchild"; exec sleep 60' );
	}
}
if ( ! $tests ) { echo "No tests executed!\n"; exit( 0 ); }
echo "Time: 00:00.006, Memory: 6.00 MB\n\n";
if ( $failed ) { echo "There was 1 failure:\n\n1) Example::test_f\nFailed asserting that false is true.\n\nFAILURES!\nTests: $tests, Assertions: " . $tests * 2 . ", Failures: $failed.\n"; exit( 1 ); }
if ( $skipped ) { echo "OK, but incomplete, skipped, or risky tests!\n\033[30;43mTests: $tests\033[0m\033[30;43m, Assertions: " . $tests * 2 . "\033[0m\033[30;43m, Skipped: $skipped\033[0m\033[30;43m.\033[0m\n"; exit( 0 ); }
echo 1 === $tests ? "OK (1 test, 2 assertions)\n" : "OK ($tests tests, " . $tests * 2 . " assertions)\n";
exit( (int) getenv( 'PHPUNIT_EXIT' ) );
E

# plugin: the plugin as it is at the start of a scenario. 5 files, 15 tests.
plugin() {
	rm -rf "$PLUGIN/tests" "$PLUGIN/phpunit.xml" "$PLUGIN/phpunit.xml.dist"
	mkdir -p "$PLUGIN/tests/Unit/deep" "$PLUGIN/tests/Other" "$PLUGIN/tests/Never"
	tests 9 "$PLUGIN/tests/Never/test-future.php"
	tests 5 "$PLUGIN/tests/Unit/test-a.php"
	tests 4 "$PLUGIN/tests/Unit/test-b.php"
	tests 3 "$PLUGIN/tests/Unit/deep/test-c.php"
	tests 2 "$PLUGIN/tests/Unit/test-d.php"
	tests 1 "$PLUGIN/tests/Other/EOtherTest.php"
	tests 9 "$PLUGIN/tests/Unit/helper.php"
	tests 9 "$PLUGIN/tests/Unit/test-excluded.php"
	cat >"$PLUGIN/phpunit.xml.dist" <<'E'
<?xml version="1.0"?>
<phpunit bootstrap="tests/bootstrap.php" colors="true" convertDeprecationsToExceptions="true" cacheResultFile=".cache/r" printerFile="tests/printer.php" testSuiteLoaderFile="tests/loader.php" extensionsDirectory="tests/ext" failOnEmptyTestSuite="true">
  <testsuites>
    <testsuite name="unit">
      <directory prefix="test-" suffix=".php">./tests/Unit/</directory>
      <directory prefix="test-" suffix=".php" phpVersion="99.0">tests/Never</directory>
      <file phpVersion="99.0">tests/Never/test-future.php</file>
      <exclude>./tests/Unit/test-excluded.php</exclude>
    </testsuite>
    <testsuite name="other"><directory>tests/Other</directory></testsuite>
  </testsuites>
  <logging><junit outputFile="junit.xml"/></logging>
  <coverage><include><directory>includes</directory></include></coverage>
  <extensions><extension class="E" file="tests/bootstrap.php"/><extension class="F" file="lib/on-include-path.php"/><extension class="G"><arguments><directory>tests/data</directory></arguments></extension></extensions>
  <listeners><listener class="L" file="tests/bootstrap.php"><arguments><file>tests/data/x</file></arguments></listener></listeners>
  <php><includePath>tests/lib</includePath><env name="KEEP_ME" value="1"/><const name="KEEP_THIS" value="1"/><const name="DB_NAME" value="wordpress_test"/><const name="DB_CHARSET" value="utf8"/><const name="WP_TESTS_CONFIG_FILE_PATH" value="/usual/wp-tests-config.php"/></php>
</phpunit>
E
	cat >"$PLUGIN/tests/bootstrap.php" <<'E'
<?php
$lib = getenv( 'OTHER_LIB' ) ?: getenv( 'WP_TESTS_DIR' );
if ( getenv( 'BOOTSTRAP_DEFINES' ) ) { define( getenv( 'BOOTSTRAP_DEFINES' ), 'wordpress_test' ); }
// WordPress without the test library, and so without its config.
if ( getenv( 'OTHER_CORE' ) ) {
	define( 'ABSPATH', getenv( 'OTHER_CORE' ) . '/' );
	define( 'DB_NAME', 'wordpress_test' );
	require ABSPATH . 'wp-settings.php';
	return;
}
require_once $lib . '/includes/functions.php';
tests_add_filter( 'muplugins_loaded', function () {
	$wc = getenv( 'OTHER_WC' ) ?: getenv( 'WC_DIR' );
	if ( $wc && ! getenv( 'NO_WC' ) ) { require $wc . '/woocommerce.php'; }
} );
if ( ! getenv( 'NO_WP' ) ) { require $lib . '/includes/bootstrap.php'; }
E
}
# tests N FILE [TEXT]: a file with N test methods (never run: they are only counted)
tests() {
	local i
	{
		echo "<?php // ${3:-}"
		for ((i = 0; i < $1; i++)); do echo "// function test_$i"; done
	} >"$2"
}
plugin

# --- versions ----------------------------------------------------------------------

echo "versions"
run --wc latest --dry-run
expect "dry run: latest becomes a number" out_has "WordPress 7.2 (latest), WooCommerce 11.4.2 (latest), PHP "
expect "dry run: exit 0" status 0
expect "dry run: no archive is downloaded" no_downloads
expect "dry run: the database is not used" [ ! -s "$STUB/dbcalls" ]
expect "dry run: no test is started" [ ! -s "$STUB/started" ]
expect "dry run: the number of files" out_like '^5 test files in [1-4] shards'
expect "dry run: a file is named from the plugin's directory" out_line "  tests/Unit/deep/test-c.php"
expect "dry run: an excluded file is not listed" not out_has test-excluded.php
expect "dry run: nothing is left behind" no_leftovers

run --wc 99.9.9
expect "a WooCommerce that does not exist" refused "there is no WooCommerce 99.9.9"
run --wp 99.9
expect "a WordPress that does not exist" refused "there is no WordPress 99.9"
run --wp 7.3-beta1
expect "a WordPress beta is refused" refused "--wp must be latest or a release such as 7.1 or 7.1.2, got 7.3-beta1"
run --wc 11.4
expect "a WooCommerce version needs three numbers" refused "--wc must be latest or a version such as"
run --wc "11.4.2/../x"
expect "a version is not a path" refused "--wc must be latest or a version such as"
run --wp 7.0.9 --wc 11.4.2 --shards 2
expect "a WordPress older than WooCommerce requires" refused "WooCommerce 11.4.2 requires WordPress 7.1 or later, and this is 7.0.9"
expect "...is refused before a download" no_downloads
expect "...and before the database is used" [ ! -s "$STUB/dbcalls" ]
FAKE_PHP_VERSION=7.3.33 run --wp 7.2
expect "a PHP older than WordPress requires" refused "WordPress 7.2 requires PHP 7.4 or later, and this is 7.3.33"
woocommerce 11.6.0 7.1 8.9
FAKE_PHP_VERSION=8.5.1 run --wp 7.2 --wc 11.6.0
expect "a PHP older than WooCommerce requires" refused "WooCommerce 11.6.0 requires PHP 8.9 or later, and this is 8.5.1"
woocommerce 11.5.9 7.2.0 7.4
run --wp 7.2 --wc 11.5.9 --dry-run
expect "7.2 is enough when 7.2.0 is required" status 0
woocommerce 11.6.1 "" 7.4
run --wp 7.2 --wc 11.6.1
expect "a requirement that cannot be read is not taken for none" refused "could not read which WordPress WooCommerce 11.6.1 requires"
cp "$WP_API" "$W/api"
echo '<html>maintenance</html>' >"$WP_API"
run --dry-run
expect "an unreadable answer about the latest version" refused "could not read the latest version of WordPress"
cp "$W/api" "$WP_API"
CURL_FAIL=api.wordpress.org run --dry-run
expect "no network" refused "could not download https://api.wordpress.org/core/version-check/1.7/: curl: (18)"
CURL_500=version.php run --wp 7.2 --dry-run
expect "a server error is not \"does not exist\"" refused "could not download https://develop.svn.wordpress.org/tags/7.2/src/wp-includes/version.php: HTTP 500"

# --- downloads -----------------------------------------------------------------------

echo "downloads"
CURL_FAIL=woocommerce.11.4.2.zip run --wc latest --shards 2
expect "a broken download" refused "could not download https://downloads.wordpress.org/plugin/woocommerce.11.4.2.zip"
expect "...leaves no half version" [ ! -e "$CACHE/woocommerce-11.4.2" ]
expect "...and no database, run or download" no_leftovers
SVN_FAIL=/data/ run --wc latest --shards 2
expect "a broken export of the test library" refused "could not export https://develop.svn.wordpress.org/tags/7.2/tests/phpunit/data/: svn: E170013"
expect "...leaves no half library" [ ! -e "$CACHE/wordpress-tests-lib-7.2" ]
echo "not a zip" >"$W/broken.zip"
cp "$(site https://wordpress.org/wordpress-7.1.5.zip)" "$W/good.zip"
cp "$W/broken.zip" "$(site https://wordpress.org/wordpress-7.1.5.zip)"
run --wp 7.1.5
expect "a damaged archive" refused "the downloaded archive is damaged"
wordpress 7.1.5 7.1.4
run --wp 7.1.5
expect "an archive with another version in it" refused "$CACHE/runs/"
expect "...names both versions" err_has "says it is version 7.1.4, not 7.1.5"
expect "...and is not kept" [ ! -e "$CACHE/wordpress-7.1.5" ]
cp "$W/good.zip" "$(site https://wordpress.org/wordpress-7.1.5.zip)"
mkdir -p "$CACHE/wordpress-tests-lib-7.1.5/includes"
run --wp 7.1.5
expect "a cached test library that is not complete" refused "the test library $CACHE/wordpress-tests-lib-7.1.5 has no includes/bootstrap.php. Delete it"
rmdir "$CACHE/wordpress-tests-lib-7.1.5/includes" "$CACHE/wordpress-tests-lib-7.1.5"
mv "$CACHE/wordpress-7.1.5" "$W/race.other"
mv "$W/race.other" "$CACHE/wordpress-7.1.5.other"
CURL_RACE="$CACHE/wordpress-7.1.5.other" run --wp 7.1.5 --shards 1
expect "another run that downloads the same version first" status 0
mv "$CACHE/wordpress-7.1.5.other" "$W/race.other"

# --- a run that passes -----------------------------------------------------------------

echo "a run"
RUN_MATRIX_DB_PASS='pa"ss'"'"'\word' run --wc latest --shards 3 --db-host 127.0.0.1:10104 --db-user tester
expect "passes" status 0
expect "says which versions were loaded" out_line "PASSED. Every shard loaded WordPress 7.2 and WooCommerce 11.4.2."
expect "adds up the shards" out_like '^Total: 15 tests, 30 assertions, 0 skipped in 3 shards, '
expect "the files of the shards add up" out_has "5 test files in 3 shards ("
expect "notes the reports that are not written" out_has "NOTE: the log and coverage reports of phpunit.xml.dist are not written"
expect "the test library is the one of the WordPress version" fetched "https://develop.svn.wordpress.org/tags/7.2/tests/phpunit/includes/"
expect "...and the constants that each shard has of its own" out_line "NOTE: not taken from phpunit.xml.dist, because each shard has its own: DB_NAME, DB_CHARSET, WP_TESTS_CONFIG_FILE_PATH"
expect "three databases are created" [ "$(grep -c '^db-create wpmatrix_' "$STUB/dbcalls")" -eq 3 ]
expect "with the given host, user and password" grep -qF "|127.0.0.1:10104|tester|pa\"ss'\\word" "$STUB/dbcalls"
expect "nothing is left behind" no_leftovers
expect "the password is not printed" not grep -qF 'pa"ss' "$W/out" "$W/err"
seen() {
	"$PYTHON" - "$STUB/started" "$PLUGIN" <<'E'
import json, os, sys
runs = [json.loads(line) for line in open(sys.argv[1])]
env = [run["env"] for run in runs]
assert len(runs) == 3
for name in ("WP_CORE_DIR", "WP_TESTS_DIR", "WC_DIR", "TMPDIR"):
    assert len({e[name] for e in env}) == 3, name
assert all(os.path.realpath(run["cwd"]) == os.path.realpath(sys.argv[2]) for run in runs)
E
}
expect "every shard has its own directories and runs in the plugin" seen
run --wc latest --shards 2
expect "the second run passes" status 0
expect "...and downloads no archive again" no_downloads
run --wp 7.2.0 --wc 11.4.2 --shards 1
expect "7.2.0 is 7.2" out_line "PASSED. Every shard loaded WordPress 7.2 and WooCommerce 11.4.2."
expect "cached versions need no network" [ ! -s "$STUB/urls" ]
run --wp 7.2 --wc 11.5.0-beta.1 --shards 2
expect "a WooCommerce beta" out_line "PASSED. Every shard loaded WordPress 7.2 and WooCommerce 11.5.0-beta.1."
run --wp 7.1.5 --shards 2
expect "without --wc" out_line "PASSED. Every shard loaded WordPress 7.1.5 and no WooCommerce."
run --wp 7.2 --shards 16
expect "no more shards than files" out_has "5 test files in 5 shards (1 + 1 + 1 + 1 + 1)"
echo "<?php \$wp_version = '7.2'; // changed" >"$W/v"
cp "$CACHE/wordpress-7.2/wp-includes/version.php" "$W/v.good"
sed 's/7\.2/7.1/' "$W/v.good" >"$CACHE/wordpress-7.2/wp-includes/version.php"
run --wp 7.2
expect "a cached copy that was changed" refused "$CACHE/wordpress-7.2 says it is version 7.1, not 7.2. Delete it"
cp "$W/v.good" "$CACHE/wordpress-7.2/wp-includes/version.php"

# --- the shards -------------------------------------------------------------------------

echo "shards"
run --wp 7.2 --shards 2 --keep
expect "--keep: passes" status 0
KEPT="$(sed -n 's/^Kept: //p' "$W/out")"
ID="$(basename "$KEPT")"
expect "--keep: the directory is there" [ -d "$KEPT/core2" ]
expect "--keep: only its owner can read it" [ -n "$(find "$KEPT" -prune -perm 700)" ]
expect "--keep: so are the databases" databases 2
config() {
	"$PYTHON" - "$KEPT" "$PLUGIN" <<'E'
import os, sys
import xml.etree.ElementTree as ET
kept, plugin = sys.argv[1:]
files = []
for n in (1, 2):
    root = ET.parse("%s/shard-%d.xml" % (kept, n)).getroot()
    assert root.get("convertDeprecationsToExceptions") == "true"
    assert root.get("cacheResultFile") == "%s/shard-%d.result.cache" % (kept, n)
    assert root.get("printerFile") == plugin + "/tests/printer.php", root.get("printerFile")
    assert root.get("testSuiteLoaderFile") == plugin + "/tests/loader.php"
    assert root.get("extensionsDirectory") == plugin + "/tests/ext"
    assert root.find("listeners/listener").get("file") == plugin + "/tests/bootstrap.php"
    assert root.find("listeners/listener/arguments/file").text == plugin + "/tests/data/x"
    assert root.find("extensions/extension/arguments/directory").text == plugin + "/tests/data"
    assert [e.get("name") for e in root.iter("const")] == ["KEEP_THIS"]
    assert root.get("bootstrap").endswith("/run-matrix-bootstrap.php")
    assert root.get("failOnEmptyTestSuite") is None
    assert root.find("logging") is None and root.find("coverage") is None
    *own, added = root.iter("extension")
    assert [e.get("file") for e in own] == [plugin + "/tests/bootstrap.php", "lib/on-include-path.php", None]
    assert added.get("file").endswith("/run-matrix-extension.php")
    assert [e.text for e in added.iter("string")] == ["%s/shard-%d.%s" % (kept, n, end) for end in ("xml", "missing.json")]
    assert root.find("php/includePath").text == plugin + "/tests/lib"
    assert root.find("php/env").get("name") == "KEEP_ME"
    assert len(root.findall("testsuites")) == 1
    files += [e.text for e in root.findall("testsuites/testsuite/file")]
names = sorted(os.path.relpath(f, plugin) for f in files)
assert names == ["tests/Other/EOtherTest.php", "tests/Unit/deep/test-c.php", "tests/Unit/test-a.php",
                 "tests/Unit/test-b.php", "tests/Unit/test-d.php"], names
E
}
expect "the configuration is the plugin's own one, with absolute paths" config
balanced() { LC_ALL=C grep -qE 'OK \((7|8) tests' <<<"$OUT" && ! LC_ALL=C grep -qE 'OK \((9|1[0-9]) tests' <<<"$OUT"; }
expect "the tests are divided evenly" balanced
constants() {
	"$REAL_PHP" -r 'include $argv[1]; exit( DB_NAME === $argv[2] && ABSPATH === $argv[3] && DB_PASSWORD === "" && $table_prefix === "wptests_" ? 0 : 1 );' \
		"$KEPT/lib2/wp-tests-config.php" "wpmatrix_${ID}_2" "$KEPT/core2/"
}
expect "the config of a shard names its own database and WordPress" constants
php_binary() { [ "$("$REAL_PHP" -r 'include $argv[1]; echo shell_exec( WP_PHP_BINARY . " -r \"echo 42;\"" );' "$KEPT/lib2/wp-tests-config.php")" = 42 ]; }
expect "...and a PHP that the test library can start from a shell" php_binary
expect "...and the work directory is gone" [ ! -e "$KEPT/work" ]
expect "only the main process reports" not grep -q 'would report' "$KEPT/shard-1.log"
AGAIN="$(grep -A1 '^Shard 2 again:' "$W/out" | tail -n 1)"
OUT="$(bash -c "$AGAIN" 2>&1)"
RC=$?
expect "the printed command runs the shard again" out_like '^OK \([78] tests'
CLEAN="$(grep -A1 '^Remove it' "$W/out" | tail -n 1)"
echo precious >"$W/precious"
mv "$KEPT/lock" "$W/saved"
ln -s "$W/precious" "$KEPT/lock"
run --clean "$ID"
expect "--clean: a lock that is a link" refused "could not open $KEPT/lock"
expect "...does not empty what it points to" grep -qx precious "$W/precious"
mv -f "$W/saved" "$KEPT/lock"
mv "$KEPT/databases" "$W/saved"
echo wpmatrix_0123456789ab_1 >"$KEPT/databases"
run --clean "$ID"
expect "--clean: the database of another run" refused "$KEPT/databases names wpmatrix_0123456789ab_1, which is not a database of this run"
mv -f "$W/saved" "$KEPT/databases"
mv "$KEPT/server.json" "$W/saved"
run --clean "$ID"
expect "--clean: a run that does not say where its databases are" refused "$KEPT/server.json does not say on which server"
mv "$W/saved" "$KEPT/server.json"
run --clean "$ID" --db-host elsewhere
expect "--clean takes no other server" refused "--clean uses the server and the user of the run itself"
expect "...and nothing was removed by any of these" databases 2
mkdir "$W/linked"
touch "$W/linked/precious"
ln -s "$W/linked" "$CACHE/runs/0123456789ab"
run --clean 0123456789ab
expect "--clean: a link is not a run" refused "there is no run 0123456789ab"
expect "...and what it points to stays" [ -e "$W/linked/precious" ]
unlink "$CACHE/runs/0123456789ab"
DB_FAIL=db-drop run --clean "$ID"
expect "--clean: a failed drop" refused "the run $ID was left as it is"
expect "...leaves the directory" [ -d "$KEPT/core2" ]
OUT="$(bash -c "$CLEAN" 2>&1)"
RC=$?
expect "the printed command removes the run" out_has "Removed the run $ID (databases: wpmatrix_${ID}_1 wpmatrix_${ID}_2)."
expect "...all of it" no_leftovers
PASSWORD="it's \\"
RUN_MATRIX_DB_PASS="$PASSWORD" run --wp 7.2 --shards 1 --keep --db-host 127.0.0.1:10104 --db-user tester
KEPT="$(sed -n 's/^Kept: //p' "$W/out")"
ID="$(basename "$KEPT")"
expect "the config holds the password as it is" "$REAL_PHP" -r 'include $argv[1]; exit( DB_PASSWORD === $argv[2] && DB_USER === "tester" ? 0 : 1 );' "$KEPT/lib1/wp-tests-config.php" "$PASSWORD"
run --clean "$ID"
expect "--clean connects to the server of the run" grep -qE "^db-drop wpmatrix_${ID}_1\|127.0.0.1:10104\|tester\|" "$STUB/dbcalls"
CP_NO_CLONE=1 run --wp 7.2 --shards 1
expect "a file system that cannot clone" status 0
run --clean "$ID"
expect "--clean: a run that is not there" refused "there is no run $ID"
run --clean ..
expect "--clean: not a run" refused "--clean needs the 12 characters of a run"

run --wp 7.2 --shards 1 --dry-run
ORDER="$(LC_ALL=C grep '^  tests/' <<<"$OUT" | tr -d '\n')"
expect "one shard runs the files in PHPUnit's order" [ "$ORDER" = "  tests/Unit/deep/test-c.php  tests/Unit/test-a.php  tests/Unit/test-b.php  tests/Unit/test-d.php  tests/Other/EOtherTest.php" ]
run --wp 7.2 --testsuite other --shards 2
expect "--testsuite" out_has "1 test files in 1 shards (1)"
cp "$PLUGIN/phpunit.xml.dist" "$W/dist"
echo '<?xml version="1.0"?><testsuites><testsuite name="other"><directory>tests/Other</directory></testsuite></testsuites>' >"$PLUGIN/suites.xml"
echo '<?xml version="1.0"?><phpunit bootstrap="tests/bootstrap.php" defaultTestSuite="other"><xi:include xmlns:xi="http://www.w3.org/2001/XInclude" href="suites.xml"/></phpunit>' >"$PLUGIN/phpunit.xml.dist"
run --wp 7.2
expect "a configuration that includes another file" out_like '^Total: 1 tests, '
sed 's#<file phpVersion="99.0">tests/Never/test-future.php#<file>tests/Never/gone.php#' "$W/dist" >"$PLUGIN/phpunit.xml.dist"
run --wp 7.2
expect "a test file that is not there" refused "could not divide the tests: the test file $PLUGIN/tests/Never/gone.php does not exist"
cp "$W/dist" "$PLUGIN/phpunit.xml.dist"
# Without the annotation the two would be in different shards: they are the heaviest.
together() {
	"$PYTHON" - "$W/out" <<'E'
import sys
shards = open(sys.argv[1]).read().split("\nshard ")[1:]
assert len(shards) == 4, len(shards)
assert any("test-a.php" in s and "test-b.php" in s for s in shards), shards
E
}
for annotation in '@depends A_Test::test_1' '@depends clone \Name\Space\A_Test::test_1' '@depends !shallowClone a_test::class'; do
	tests 5 "$PLUGIN/tests/Unit/test-a.php" "
namespace N; /** A. */ final class A_Test extends Base {"
	tests 4 "$PLUGIN/tests/Unit/test-b.php" "$annotation"
	run --wp 7.2 --shards 5 --dry-run
	expect "files stay together: $annotation" together
done
plugin
# The last file is the heaviest: in the order of the files it would come on top of two others.
for file in Unit/test-a Unit/test-b Unit/deep/test-c Unit/test-d; do tests 1 "$PLUGIN/tests/$file.php"; done
tests 6 "$PLUGIN/tests/Other/EOtherTest.php"
run --wp 7.2 --shards 2 --dry-run
expect "the heaviest file is placed first" out_line "shard 1: 1 files, 6"
plugin
# What PHPUnit says about a test whose dependency did not run is in the text of the test file.
needs() { tests 4 "$PLUGIN/tests/Unit/test-b.php" "$1"; }
missing="a test was not run because it depends on Login_Test, which is not in this shard: use --shards 1 ==="
clean_failed() { run --clean "$(basename "$(find "$CACHE/runs" -mindepth 1 -maxdepth 1)")"; }

needs '
# DEPENDS Cart_Test::test_2, This test depends on "Login_Test::test_1" which does not exist.'
run --wp 7.2 --shards 2
expect "a test that misses its dependency fails the run" out_has "$missing"
expect "...with exit 1" status 1
clean_failed
expect "--clean removes the log of a failed shard too" no_leftovers
run --wp 7.2 --shards 1
expect "...but in one shard it is the plugin's own matter" status 0
expect "...and the warnings are counted" out_like '^Total: 1 tests, 0 assertions, 0 skipped, 1 warnings in 1 shards, '
for target in Login_Test::test_1 Login_Test::class '\Login_Test::test_1'; do
	needs "
# SKIP Cart_Test::test_2, This test depends on \"$target\" to pass."
	run --wp 7.2 --shards 2
	expect "a test that is skipped for its dependency fails the run: $target" out_has "$missing"
	expect "...with exit 1" status 1
	clean_failed
done
run --wp 7.2 --shards 1
expect "...but not in one shard" status 0
needs '
# SKIP Cart_Test::test_2, This test depends on "" to pass.
# SKIP Cart_Test::test_3, The shop needs "Login_Test::test_1" to pass.'
run --wp 7.2 --shards 2
expect "a test skipped for another reason" status 0
# The class of the dependency ran here: it was skipped or failed, or is in a file that no test suite lists.
needs '
# RUNS Login_Test::test_1 with data set "a"
# SKIP Cart_Test::test_2, This test depends on "LOGIN_Test::test_1" to pass.'
run --wp 7.2 --shards 2
expect "a dependency that ran in the same shard" status 0
# Login_Test is in a file of this shard, and --filter left it out.
needs 'LOADED
class Login_Test {}
# SKIP Cart_Test::test_2, This test depends on "Login_Test::test_1" to pass.'
run --wp 7.2 --shards 2
expect "a dependency that --filter left out" status 0
# Its file was only loaded, and is not one of this shard.
echo '<?php class Login_Test {}' >"$PLUGIN/tests/Unit/login.php"
needs 'LOADED
require_once __DIR__ . "/login.php";
# SKIP Cart_Test::test_2, This test depends on "Login_Test::test_1" to pass.'
run --wp 7.2 --shards 2
expect "a dependency that was loaded and did not run" out_has "$missing"
clean_failed
plugin
NO_EXTENSION=1 run --wp 7.2 --shards 2
expect "the extension of the script did not run" out_has "could not see whether PHPUnit left out a test"
expect "...with exit 1" status 1
clean_failed
NO_EXTENSION=1 run --wp 7.2 --shards 1
expect "...and one shard does not need it" status 0
plugin
run --wp 7.2 --testsuite unit,nope
expect "--testsuite: an unknown name" refused 'could not divide the tests: there is no test suite "nope" (there is: unit, other)'
sed -i.bak 's/<phpunit /<phpunit defaultTestSuite="other" /' "$PLUGIN/phpunit.xml.dist"
run --wp 7.2 --dry-run
expect "the default test suite of the configuration" out_has "1 test files in 1 shards"
cp "$PLUGIN/phpunit.xml.dist.bak" "$PLUGIN/phpunit.xml"
run --wp 7.2 --dry-run
expect "phpunit.xml comes before phpunit.xml.dist" out_has "5 test files"
SPLIT_EDIT='d["planned"][0].pop()' run --wp 7.2 --shards 2
expect "a file that no shard runs" refused "the shards hold 4 test files, and there are 5"
SPLIT_EDIT='d["planned"][0].append(d["planned"][1][0])' run --wp 7.2 --shards 2
expect "a file that two shards run" refused "the shards hold 6 test files, and there are 5"
for version in 9.2.6 10.5.63; do
	FAKE_PHPUNIT=$version run --wp 7.2
	expect "PHPUnit $version" refused "could not divide the tests: PHPUnit is $version, and this needs 9.3 to 9.6"
done
rm "$PLUGIN/phpunit.xml"
sed 's#tests/Other#tests/Gone#' "$PLUGIN/phpunit.xml.dist.bak" >"$PLUGIN/phpunit.xml.dist"
run --wp 7.2
expect "a test directory that is not there" refused "could not divide the tests: the test directory $PLUGIN/tests/Gone does not exist"
sed 's#tests/bootstrap.php" colors#tests/gone.php" colors#' "$PLUGIN/phpunit.xml.dist.bak" >"$PLUGIN/phpunit.xml.dist"
run --wp 7.2
expect "a bootstrap that is not there" refused "could not divide the tests: the bootstrap $PLUGIN/tests/gone.php does not exist"
rm "$PLUGIN/phpunit.xml.dist"
run --wp 7.2
expect "no configuration" refused "there is no PHPUnit configuration at $PLUGIN/phpunit.xml.dist"
plugin
run --wp 7.2 --phpunit "$W/nowhere/bin/phpunit"
expect "no PHPUnit" refused "$W/nowhere/bin/phpunit is missing"
run --wp 7.2 --cache "$W/bin/curl/cache"
expect "a cache that cannot be made is not a failed test" refused "[Errno "
SPLIT_EDIT='del d["files"]' run --wp 7.2
expect "an unexpected error is not a failed test" status 2
expect "...and leaves nothing behind" no_leftovers
for n in 0 17; do
	run --wp 7.2 --shards $n
	expect "--shards $n" refused "--shards must be 1 to 16, got $n"
done

# --- results ------------------------------------------------------------------------------

echo "results"
tests 4 "$PLUGIN/tests/Unit/test-b.php" FAILS
run --wp 7.2 --shards 5
expect "one shard fails: exit 1" status 1
expect "...and is named" out_like '^FAILED: 1 of 5 shards \([0-9]\)$'
expect "...with the end of its log" out_line "1) Example::test_f"
expect "...and its reason" out_like '^=== shard [0-9]: exit 1 ===$'
expect "...while the others are counted" out_like '^Total: 15 tests, 30 assertions'
expect "...and no database is left" databases 0
LOG="$(sed -n 's/^Full logs: //p' "$W/out")"
full_log() { bash -c "grep -q '^FAILURES!' $LOG" && [ "$(find "$CACHE/runs" -type f | wc -l)" -eq 1 ]; }
expect "...only the log of the failed shard is kept" full_log
rm -r "$CACHE/runs"
tests 4 "$PLUGIN/tests/Unit/test-b.php" EXIT0
run --wp 7.2 --shards 5
expect "a test that calls exit( 0 ) fails the run" status 1
expect "...because there is no result" out_like '^=== shard [0-9]: no result line ===$'
tests 4 "$PLUGIN/tests/Unit/test-b.php" DIES
run --wp 7.2 --shards 5
expect "a process that is killed" out_like '^=== shard [0-9]: killed by signal 9; no result line; could not confirm which WordPress was loaded ===$'
tests 4 "$PLUGIN/tests/Unit/test-b.php"
PHPUNIT_EXIT=3 run --wp 7.2 --shards 1
expect "an OK with another exit status" out_line "=== shard 1: exit 3 ==="
expect "...fails" status 1
tests 4 "$PLUGIN/tests/Unit/test-b.php" JAPANESE
PYTHONIOENCODING=ascii run --wp 7.2 --shards 2
expect "a log that the output cannot show" status 1
expect "...is shown escaped" out_has '\u5931\u6557'
plugin
(cd "$PLUGIN" && "$PYTHON" -B "$SCRIPT" --wp 7.2 --shards 2 0<&- >&- 2>&-)
RC=$?
expect "closed standard streams do not change the result" status 0
tests 2 "$PLUGIN/tests/Unit/test-d.php" SKIP
run --wp 7.2 --shards 2
expect "skipped tests are counted, in colour too" out_like '^Total: 15 tests, 30 assertions, 1 skipped in 2 shards'
expect "...and pass" status 0
rm -rf "$CACHE/runs"

plugin
tests 4 "$PLUGIN/tests/Unit/test-b.php" ONLY_ME
run --wp 7.2 --shards 3 -- --filter ONLY_ME --stop-on-failure
expect "--filter: shards without a match are fine" status 0
expect "...and say so" out_has "No tests executed!"
expect "...and the match is counted" out_like '^Total: 4 tests, '
run --wp 7.2 --shards 3 -- --filter=NOBODY
expect "--filter: no match at all fails" status 1
expect "...and says so" out_line "FAILED: no test ran"
for option in "-c x.xml" "--configuration=x.xml" "--testsuite unit" "tests/Unit/test-a.php" "--log-junit x.xml" "--coverage-text" "--bootstrap x.php" "--list-tests"; do
	# shellcheck disable=SC2086
	run --wp 7.2 -- $option
	expect "refuses $option" refused "${option%%[ =]*}"
done
run --wp 7.2 -- --group
expect "an option without its value" refused "--group needs a value"

# --- what was loaded -------------------------------------------------------------------------

echo "what was loaded"
run --wp 7.2 --wc 11.5.0-beta.1 --dry-run
mkdir -p "$W/usual"
cp -R "$CACHE/woocommerce-11.4.2" "$W/usual/woocommerce"
cp -R "$CACHE/woocommerce-11.5.0-beta.1" "$W/usual/same"
OTHER_WC="$W/usual/woocommerce" run --wp 7.2 --wc 11.5.0-beta.1 --shards 2
expect "another WooCommerce fails the run" status 1
expect "...and names both" out_has "loaded WooCommerce 11.4.2 from $W/usual/woocommerce, not 11.5.0-beta.1 from $CACHE/runs/"
OTHER_WC="$W/usual/same" run --wp 7.2 --wc 11.5.0-beta.1 --shards 1
expect "the same version from elsewhere fails too" out_has "loaded WooCommerce 11.5.0-beta.1 from $W/usual/same, not"
NO_WC=1 run --wp 7.2 --wc 11.4.2 --shards 1
expect "WooCommerce is not loaded at all" out_has "=== shard 1: loaded no WooCommerce, not 11.4.2 from "
OTHER_WC="$W/usual/woocommerce" run --wp 7.2 --shards 1
expect "WooCommerce without --wc" out_has "loaded WooCommerce 11.4.2 from $W/usual/woocommerce, not none (--wc was not given)"
cp -R "$CACHE/wordpress-7.1.5" "$W/usual/old"
cp -R "$CACHE/wordpress-7.2" "$W/usual/core"
OTHER_CORE="$W/usual/old" run --wp 7.2 --shards 1
expect "another WordPress" out_has "loaded WordPress 7.1.5 from $W/usual/old, not 7.2 from $CACHE/runs/"
OTHER_CORE="$W/usual/core" run --wp 7.2 --shards 1
expect "the same WordPress from elsewhere" out_has "loaded WordPress 7.2 from $W/usual/core, not 7.2 from $CACHE/runs/"
expect "...and another database" out_has "used the database wordpress_test, not wpmatrix_"
for constant in ABSPATH DB_NAME DB_USER DB_PASSWORD DB_HOST; do
	BOOTSTRAP_DEFINES=$constant run --wp 7.2 --shards 1
	expect "a bootstrap that defines $constant is stopped" out_line "$constant is defined already: the tests would use another database or WordPress."
	expect "...before a test runs, with exit 1" out_like '^Total: 0 tests'
done
expect "...and it fails" status 1
# PHPUnit gives the constants of the main process to the one of an isolated test.
run --wp 7.2 --shards 1 --keep
KEPT="$(sed -n 's/^Kept: //p' "$W/out")"
same_constants() {
	"$REAL_PHP" -d display_errors=0 -r 'foreach ( array( "ABSPATH" => $argv[2] . "/core1/", "DB_NAME" => $argv[3] ) as $name => $value ) { define( $name, $value ); } include $argv[1]; echo "went on";' \
		"$KEPT/lib1/wp-tests-config.php" "$KEPT" "wpmatrix_$(basename "$KEPT")_1" | grep -q 'went on'
}
expect "the config goes on when the constants are its own" same_constants
run --clean "$(basename "$KEPT")"
NO_WP=1 run --wp 7.2 --shards 1
expect "WordPress is not loaded" out_has "=== shard 1: loaded no WordPress, not 7.2 from "
mkdir "$W/usual/lib"
cp -R "$CACHE/wordpress-tests-lib-7.2/." "$W/usual/lib"
echo "<?php file_put_contents( getenv( 'STUB' ) . '/usual-database', 'touched' );" >"$W/usual/lib/wp-tests-config.php"
OTHER_LIB="$W/usual/lib" run --wp 7.2 --shards 1
expect "another test library fails the run" out_has "=== shard 1: loaded the test library from $W/usual/lib, not from $CACHE/runs/"
expect "...but its config, and so its database, is never used" [ ! -e "$STUB/usual-database" ]
run --wp 7.2 --wc 11.4.2 --shards 1 --env OTHER_WC='{core}/wp-content/plugins/woocommerce' --env PLAIN='a=b {lib}'
expect "--env" status 0
expect "...takes a value with = in it" grep -qE '"PLAIN":"a=b [^"]*lib1"' "$STUB/started"
run --wp 7.2 --env RUN_MATRIX_CONFIG=/usual/wp-tests-config.php
expect "--env does not replace the config of the shard" refused "--env cannot set RUN_MATRIX_CONFIG"
OTHER_CONFIG=/usual/wp-tests-config.php run --wp 7.2 --shards 1
expect "another config that is named before the bootstrap stops it" out_line "WP_TESTS_CONFIG_FILE_PATH is /usual/wp-tests-config.php already: the tests would use another database."
expect "...exit 1" status 1
for constant in DB_NAME DB_HOST ABSPATH; do
	OTHER_CONSTANT=$constant run --wp 7.2 --shards 1
	expect "...and so does $constant" out_line "$constant is defined already: the tests would use another database or WordPress."
done
run --wp 7.2 --env NOVALUE
expect "--env without =" refused "--env needs NAME=VALUE, got NOVALUE"
run --wp 7.2 --env A='{wc}'
expect "--env with {wc} but no --wc" refused "--env A={wc} uses {wc}, but --wc was not given"
WRAPPER="$(dirname "$SCRIPT")/run-matrix-bootstrap.php"
OUT="$(env -u RUN_MATRIX_CONFIG "$REAL_PHP" "$WRAPPER" 2>&1)"
RC=$?
expect "the bootstrap stops without a config" status 1
expect "...and says why" out_has "RUN_MATRIX_CONFIG does not name the config file of a shard."
rm -rf "$CACHE/runs"

# --- the database --------------------------------------------------------------------------------

echo "the database"
rm -rf "$CACHE/woocommerce-11.4.2"
DB_FAIL=db-check run --wp 7.2 --wc 11.4.2
expect "no connection" refused "MySQL says no"
expect "...is noticed before a download" no_downloads
DB_FAIL=db-create DB_FAIL_NAME=_2 run --wp 7.2 --shards 3
expect "the second database cannot be created" refused "MySQL says no"
expect "...the first is dropped" no_leftovers
DB_FAIL=db-create DB_FAIL_NAME=_2 DB_FAIL_CODE=3 run --wp 7.2 --shards 3
expect "a database that exists already" refused "MySQL says no"
not_dropped() { grep -q '^db-drop .*_1|' "$STUB/dbcalls" && ! grep -qE '^db-drop .*_2[ |]' "$STUB/dbcalls"; }
expect "...is not dropped" not_dropped
DB_LOST=1 run --wp 7.2 --shards 2
expect "a database whose creation was not confirmed" refused "MySQL server has gone away"
expect "...is dropped too" no_leftovers
DB_KILL=1 run --wp 7.2 --shards 2
expect "kill -9 while a database is created" databases 1
run --clean "$(basename "$(find "$CACHE/runs" -mindepth 1 -maxdepth 1)")"
expect "...--clean finds it" no_leftovers
HELPER="$(dirname "$SCRIPT")/run-matrix.php"
# This is the real PHP. Should the check be missing, the name is nobody's and no server is there.
for command in db-create db-drop; do
	OUT="$(RUN_MATRIX_DB_HOST=127.0.0.1:1 RUN_MATRIX_DB_USER=nobody RUN_MATRIX_DB_PASS='' "$REAL_PHP" "$HELPER" $command run_matrix_test_bad_name 2>&1)"
	RC=$?
	expect "$command: another name is refused before a connection" [ "$RC$OUT" = "1run_matrix_test_bad_name is not the name of a database of run-matrix.py" ]
done
DB_FAIL=db-drop run --wp 7.2 --shards 2
expect "a failed drop does not change the result" status 0
expect "...but is reported" err_has "may be left: MySQL says no"
LEFT="$(basename "$(find "$CACHE/runs" -mindepth 1 -maxdepth 1)")"
run --clean "$LEFT"
expect "...and --clean removes the rest" no_leftovers

# --- signals -----------------------------------------------------------------------------------------

echo "signals"
# signalled NAME FILE ENV... -- ARGS...: start, wait for FILE, send the signal.
# The signals are set to their default first: a suite that runs in the background
# would start the script with SIGINT ignored.
cat >"$W/signalled.py" <<'E'
import os, signal, subprocess, sys, time
name, wait_for, twice, script = sys.argv[1:5]
number = getattr(signal, name)
def default():
    if twice == "closed":
        os.closerange(0, 3)
    for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
        signal.signal(s, signal.SIG_DFL)
p = subprocess.Popen([sys.executable, "-B", script] + sys.argv[5:], preexec_fn=default)
limit = time.monotonic() + 30
while os.path.getsize(wait_for) < 2:
    if p.poll() is not None or time.monotonic() > limit:
        sys.exit("never got to " + wait_for)
    time.sleep(0.02)
begun = time.monotonic()
p.send_signal(number)
if twice == "twice":
    time.sleep(0.05)
    p.send_signal(number)
try:
    p.wait(timeout=20)
except subprocess.TimeoutExpired:
    p.kill()
    sys.exit("did not stop")
if time.monotonic() - begun > 15:
    sys.exit("took too long")
sys.exit(p.returncode if p.returncode >= 0 else 250)
E
signalled() {
	: >"$STUB/urls"; : >"$STUB/started"; : >"$STUB/dbcalls"
	: >"$STUB/grandchild"
	(cd "$PLUGIN" && exec "$PYTHON" -B "$W/signalled.py" "$1" "$2" "$3" "$SCRIPT" "${@:4}") >"$W/out" 2>"$W/err"
	RC=$?
	OUT="$(cat "$W/out")"
	ERR="$(cat "$W/err")"
}
# gone: the process that the test started is not running any more
gone() {
	local state
	[ -s "$STUB/grandchild" ] || return 1
	state="$(ps -o stat= -p "$(cat "$STUB/grandchild")")"
	[ -z "$state" ] || [ "${state#Z}" != "$state" ]
}
tests 2 "$PLUGIN/tests/Unit/test-d.php" HANGS
for pair in SIGINT:130 SIGTERM:143 SIGHUP:129 SIGQUIT:131; do
	signalled "${pair%:*}" "$STUB/grandchild" once --wp 7.2 --shards 3
	expect "${pair%:*} while the tests run: exit ${pair#*:}" status "${pair#*:}"
	expect "${pair%:*}: says so" err_has "run-matrix.py: stopped by ${pair%:*}"
	expect "${pair%:*}: the databases were created, and are dropped" [ "$(grep -c '^db-create' "$STUB/dbcalls")" -eq 3 ]
	expect "${pair%:*}: nothing is left" no_leftovers
	expect "${pair%:*}: the child of a test is stopped" gone
done
signalled SIGINT "$STUB/grandchild" twice --wp 7.2 --shards 3
expect "a second Ctrl-C does not stop the clean-up" no_leftovers
expect "...exit 130" status 130
signalled SIGTERM "$STUB/grandchild" once --wp 7.2 --shards 3 --keep
expect "--keep does not keep a stopped run" no_leftovers
signalled SIGKILL "$STUB/grandchild" once --wp 7.2 --shards 3
ID="$(basename "$(find "$CACHE/runs" -mindepth 1 -maxdepth 1)")"
run --clean "$ID"
expect "kill -9: --clean refuses while the tests go on" refused "the run $ID is still going on, or something that it started is. To see what: lsof "
expect "...and leaves the databases" databases 3
kill "$(cat "$STUB/grandchild")"
for _ in 1 2 3 4 5 6 7 8 9 10; do
	run --clean "$ID"
	[ "$RC" -eq 0 ] && break
	sleep 0.3
done
expect "...and removes all of it after they ended" no_leftovers
# The lock must not get the number of a closed stream: a child's own stream would replace it.
signalled SIGKILL "$STUB/grandchild" closed --wp 7.2 --shards 1
run --clean "$(basename "$(find "$CACHE/runs" -mindepth 1 -maxdepth 1)")"
expect "kill -9 of a run without standard streams: --clean refuses too" refused "the run "
kill "$(cat "$STUB/grandchild")"
for _ in 1 2 3 4 5 6 7 8 9 10; do
	run --clean "$(basename "$(find "$CACHE/runs" -mindepth 1 -maxdepth 1)")"
	[ "$RC" -eq 0 ] && break
	sleep 0.3
done
expect "...and removes all of it afterwards" no_leftovers
tests 2 "$PLUGIN/tests/Unit/test-d.php" DEAF
signalled SIGTERM "$STUB/grandchild" once --wp 7.2 --shards 1
expect "a process that ignores SIGTERM is killed" gone
tests 2 "$PLUGIN/tests/Unit/test-d.php" BACKGROUND
: >"$STUB/grandchild"
run --wp 7.2 --shards 1
expect "what a test leaves in the background" status 0
expect "...is stopped" gone
plugin
CURL_HANG=woocommerce.11.4.2.zip signalled SIGTERM "$STUB/grandchild" once --wp 7.2 --wc 11.4.2
expect "SIGTERM during a download: exit 143" status 143
expect "...curl is stopped" gone
expect "...nothing is left" no_leftovers
expect "...and no half version" [ ! -e "$CACHE/woocommerce-11.4.2" ]
plugin
(cd "$PLUGIN" && { "$PYTHON" -B "$SCRIPT" --wp 7.2 --shards 2 2>/dev/null; echo $? >"$W/status"; } | true)
RC="$(cat "$W/status")"
expect "a reader that went away does not change the result" status 0
expect "...and nothing is left behind" no_leftovers

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
