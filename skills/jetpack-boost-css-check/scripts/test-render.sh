#!/usr/bin/env bash
# Scenario tests that run render.php for real: run.sh builds the `wp eval` code from it,
# and a fake WP-CLI runs that code under plain php against a fake $wpdb that records
# the queries, stubbed WordPress (hooks, the "shutdown" action, the template loader)
# and a stub Boost (no WordPress, no network).
# Usage: bash test-render.sh [path/to/render.php] [path/to/run.sh]
# head-report.py is taken from run.sh's directory.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
RENDER="${1:-$HERE/render.php}"
RUN="${2:-$HERE/run.sh}"
# Without php nothing here runs: exit 77 (the usual "skipped" code), not 0, so that a
# caller does not read it as passed.
if ! command -v php >/dev/null 2>&1; then
    echo "test-render.sh: SKIPPED, not passed: php is not installed, so render.php was not run"
    exit 77
fi
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the
# writer with SIGPIPE, and a match reads as none (hasnt would pass).
has() { if grep -qE -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line matching '$2')"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
hasnt() { if grep -qE -- "$2" <<<"$OUT"; then bad "$1 (unexpected line matching '$2')"; printf '%s\n' "$OUT" | sed 's/^/         | /'; else ok "$1"; fi }
# What WP-CLI printed (render.php's own output), before run.sh read it.
raw_has() { if grep -qE -- "$2" "$W/raw.txt" 2>/dev/null; then ok "$1"; else bad "$1 (no line matching '$2' in the WP-CLI output)"; sed 's/^/         | /' "$W/raw.txt" 2>/dev/null; fi }
raw_hasnt() { if grep -qE -- "$2" "$W/raw.txt" 2>/dev/null; then bad "$1 (unexpected line matching '$2' in the WP-CLI output)"; sed 's/^/         | /' "$W/raw.txt"; else ok "$1"; fi }
# The queries the fake $wpdb received, in order.
queries() {
    local got
    got="$(cat "$W/sql.log" 2>/dev/null)"
    if [ "$got" = "$2" ]; then
        ok "$1"
    else
        bad "$1"
        echo "         queries:"; printf '%s\n' "$got" | sed 's/^/         | /'
        echo "         expected:"; printf '%s\n' "$2" | sed 's/^/         | /'
    fi
}
run() { rm -f "$W/sql.log" "$W/raw.txt"; OUT="$(bash "$W/skill/run.sh" --wp "$W/fake-wp" "$@" 2>&1)"; RC=$?; }

# run.sh reads render.php and head-report.py from its own directory.
mkdir -p "$W/skill" "$W/wp/wp-includes" "$W/plugins"
cp "$RUN" "$W/skill/run.sh"
cp "$RENDER" "$W/skill/render.php"
cp "$(dirname "$RUN")/head-report.py" "$W/skill/head-report.py"

# The fake WP-CLI: `wp eval CODE` runs CODE in the stubbed WordPress.
cat >"$W/fake-wp" <<'FAKE'
#!/usr/bin/env bash
W="$(cd "$(dirname "$0")" && pwd)"
[ "$1" = eval ] || { echo "fake-wp: expected eval, got $1"; exit 1; }
printf '%s' "$2" >"$W/code.php"
php -n -d display_errors=1 -d log_errors=0 -d error_reporting=-1 "$W/harness.php" "$W/code.php" >"$W/raw.txt" 2>&1
rc=$?
cat "$W/raw.txt"
exit "$rc"
FAKE
chmod +x "$W/fake-wp"

# WordPress as WP-CLI has loaded it, just enough for render.php.
cat >"$W/harness.php" <<'PHP'
<?php
define( 'ABSPATH', __DIR__ . '/wp/' );
define( 'WPINC', 'wp-includes' );
define( 'WP_PLUGIN_DIR', __DIR__ . '/plugins' );

$GLOBALS['jbcc_test_hooks'] = array();
function add_filter( $hook, $callback, $priority = 10, $accepted_args = 1 ) {
	$GLOBALS['jbcc_test_hooks'][ $hook ][ $priority ][] = array( $callback, $accepted_args );
	return true;
}
function add_action( $hook, $callback, $priority = 10, $accepted_args = 1 ) {
	return add_filter( $hook, $callback, $priority, $accepted_args );
}
function jbcc_test_callbacks( $hook ) {
	$by_priority = isset( $GLOBALS['jbcc_test_hooks'][ $hook ] ) ? $GLOBALS['jbcc_test_hooks'][ $hook ] : array();
	ksort( $by_priority );
	return $by_priority ? array_merge( ...array_values( $by_priority ) ) : array();
}
function apply_filters( $hook, ...$args ) {
	foreach ( jbcc_test_callbacks( $hook ) as $entry ) {
		$args[0] = call_user_func_array( $entry[0], array_slice( $args, 0, $entry[1] ) );
	}
	return $args[0];
}
function remove_filter( $hook, $callback, $priority = 10 ) {
	foreach ( $GLOBALS['jbcc_test_hooks'][ $hook ][ $priority ] ?? array() as $i => $entry ) {
		if ( $entry[0] === $callback ) {
			unset( $GLOBALS['jbcc_test_hooks'][ $hook ][ $priority ][ $i ] );
			return true;
		}
	}
	return false;
}
function remove_all_actions( $hook ) {
	unset( $GLOBALS['jbcc_test_hooks'][ $hook ] );
	return true;
}
function do_action( $hook, ...$args ) {
	foreach ( jbcc_test_callbacks( $hook ) as $entry ) {
		call_user_func_array( $entry[0], array_slice( $args, 0, $entry[1] ) );
	}
}

// The fake $wpdb appends every query to sql.log, so the log survives exit and fatal
// errors. Like wpdb::query(), it returns false on an error (FAKE_FAIL_SQL) and the
// number of affected rows otherwise (0 for START TRANSACTION and ROLLBACK).
class Jbcc_Test_Wpdb {
	public $last_error = '';
	public function query( $sql ) {
		file_put_contents( __DIR__ . '/sql.log', $sql . "\n", FILE_APPEND );
		if ( getenv( 'FAKE_FAIL_SQL' ) === $sql ) {
			$this->last_error = 'fake: ' . $sql . ' refused';
			return false;
		}
		return 0 === strpos( $sql, 'UPDATE' ) ? 1 : 0;
	}
}
function jbcc_test_write( $name, $value = '1' ) {
	$GLOBALS['wpdb']->query( "UPDATE wp_options SET option_value = '{$value}' WHERE option_name = '{$name}'" );
}
function set_transient( $transient, $value ) {
	jbcc_test_write( '_transient_' . $transient, implode( ',', (array) $value ) );
	return true;
}

// wp-settings.php registers shutdown_action_hook() while WordPress loads, and
// default-filters.php hooks wp_ob_end_flush_all() to "shutdown" at priority 1.
function shutdown_action_hook() {
	do_action( 'shutdown' );
}
function wp_ob_end_flush_all() {
	$levels = ob_get_level();
	for ( $i = 0; $i < $levels; $i++ ) {
		ob_end_flush();
	}
}
register_shutdown_function( 'shutdown_action_hook' );
if ( ! getenv( 'FAKE_NO_FLUSH' ) ) {
	add_action( 'shutdown', 'wp_ob_end_flush_all', 1 );
}
// Another plugin that writes to the database at the end of every request (or fails).
add_action(
	'shutdown',
	static function () {
		if ( getenv( 'FAKE_SHUTDOWN_FATAL' ) ) {
			jbcc_test_shutdown_failure();
		}
		if ( getenv( 'FAKE_SHUTDOWN_ECHO' ) ) {
			echo 'printed by a shutdown hook without a newline';
		}
		jbcc_test_write( 'written_at_shutdown' );
	},
	PHP_INT_MAX
);
// A theme style printed early in wp_head.
add_action(
	'wp_head',
	static function () {
		echo "<style id='early-inline-css'>.e{}</style>\n";
	},
	5
);

class WP_Styles {}
// WP::main() ends with handle_404(), which sets the status, and the "wp" action.
class Jbcc_Test_WP {
	public function main() {
		jbcc_test_write( 'written_by_wp_main' );
		if ( ! getenv( 'FAKE_NO_STATUS' ) ) {
			status_header( getenv( 'FAKE_404' ) ? 404 : 200 );
		}
		do_action( 'wp', $this );
	}
}
// What $wp_styles is when the "wp" action runs (Boost swaps it at "init", before).
add_action(
	'wp',
	static function () {
		$GLOBALS['jbcc_test_styles_at_wp'] = is_object( $GLOBALS['wp_styles'] ) ? get_class( $GLOBALS['wp_styles'] ) : 'none';
	}
);
// A plugin that adds its own style_loader_tag filter in the "wp" action, after Boost
// (priority 20): it sees the tags Boost has already made async.
if ( getenv( 'FAKE_LATE_FILTER' ) ) {
	add_action(
		'wp',
		static function () {
			add_filter(
				'style_loader_tag',
				static function ( $html ) {
					return $html . '<!-- late filter saw: ' . ( false !== strpos( $html, "media='not all'" ) ? 'async' : 'sync' ) . " -->\n";
				}
			);
		},
		20
	);
}
function wp_styles() {
	global $wp_styles;
	if ( ! ( $wp_styles instanceof WP_Styles ) ) {
		$wp_styles = new WP_Styles();
	}
	return $wp_styles;
}
function home_url( $path = '' ) {
	$home = getenv( 'FAKE_HOME' ) ? getenv( 'FAKE_HOME' ) : 'http://localhost:8881';
	return rtrim( $home, '/' ) . '/' . ltrim( $path, '/' );
}
function wp_parse_url( $url, $component = -1 ) {
	return parse_url( $url, $component );
}
function get_file_data( $file, $headers ) {
	$text = (string) file_get_contents( $file );
	$data = array();
	foreach ( $headers as $key => $name ) {
		$data[ $key ] = preg_match( '/^[\s\/*#@]*' . preg_quote( $name, '/' ) . ':(.*)$/mi', $text, $m ) ? trim( $m[1] ) : '';
	}
	return $data;
}
function is_404() {
	return (bool) getenv( 'FAKE_404' );
}
// Like WordPress's wp_redirect(): no redirect without a location.
function wp_redirect( $location, $status = 302 ) {
	return (bool) apply_filters( 'wp_redirect', $location, $status );
}
// Like WordPress's status_header(), which passes the code to the filter.
function status_header( $code ) {
	apply_filters( 'status_header', "HTTP/1.1 {$code} Fake", $code, 'Fake', 'HTTP/1.1' );
}
function is_ssl() {
	return isset( $_SERVER['HTTPS'] ) && ( 'on' === strtolower( $_SERVER['HTTPS'] ) || '1' === (string) $_SERVER['HTTPS'] );
}
// WP-CLI's --url=https://... sets HTTPS before WordPress loads.
if ( getenv( 'FAKE_SSL' ) ) {
	$_SERVER['HTTPS'] = 'on';
}
if ( 'constant' === getenv( 'FAKE_ACTIVE' ) ) {
	// Defined by an active Boost's main file, whichever modules are on.
	define( 'JETPACK_BOOST_VERSION', '4.7.0' );
} elseif ( getenv( 'FAKE_ACTIVE' ) ) {
	// Defined by an active Boost's minify helpers.
	function jetpack_boost_page_optimize_generate_concat_path() {}
}

// WP-CLI 3 answers the "wp_redirect" filter with false, from a closure of its Runner, and a
// plugin may do the same to call a redirect off (from a closure of its own).
class Jbcc_Test_Plugin {
	public function init() {
		return function () {
			return false;
		};
	}
}
eval( 'namespace WP_CLI; class Runner extends \Jbcc_Test_Plugin {}' );
if ( getenv( 'FAKE_WP_CLI_3' ) ) {
	add_filter( 'wp_redirect', ( new \WP_CLI\Runner() )->init() );
}
// Callbacks that are not closures: a method, and WP-CLI 2's function; both leave the location.
class Jbcc_Test_Redirects {
	public function keep( $location ) {
		return $location;
	}
}
function jbcc_test_redirect_handler( $location ) {
	return $location;
}
if ( getenv( 'FAKE_REDIRECT_FILTERS' ) ) {
	add_filter( 'wp_redirect', array( new Jbcc_Test_Redirects(), 'keep' ) );
	add_filter( 'wp_redirect', 'jbcc_test_redirect_handler' );
}
if ( getenv( 'FAKE_NO_REDIRECT' ) ) {
	add_filter( 'wp_redirect', ( new Jbcc_Test_Plugin() )->init() );
}
// The part of $wp_filter that render.php reads: each callback under its hook and priority.
$wp_filter = array();
foreach ( $GLOBALS['jbcc_test_hooks']['wp_redirect'] ?? array() as $jbcc_test_priority => $jbcc_test_entries ) {
	foreach ( $jbcc_test_entries as $jbcc_test_entry ) {
		$wp_filter['wp_redirect'] = $wp_filter['wp_redirect'] ?? (object) array( 'callbacks' => array() );
		$wp_filter['wp_redirect']->callbacks[ $jbcc_test_priority ][] = array( 'function' => $jbcc_test_entry[0] );
	}
}

$wpdb      = new Jbcc_Test_Wpdb();
$wp        = new Jbcc_Test_WP();
$wp_styles = null;

// WP-CLI's `wp eval` runs the code inside a method, so its variables are local.
function jbcc_test_eval( $code ) {
	eval( $code );
}
jbcc_test_eval( (string) file_get_contents( $argv[1] ) );
PHP

# The template loader prints the stylesheets through the same hooks as WordPress,
# then ends the way FAKE_PAGE says.
cat >"$W/wp/wp-includes/template-loader.php" <<'PHP'
<?php
global $wp_styles;
// Boost writes the concat paths to an option while the page renders.
jbcc_test_write( 'written_while_rendering' );
$jbcc_test_link = static function ( $id, $handle, $href ) {
	echo apply_filters( 'style_loader_tag', "<link rel='stylesheet' id='{$id}' href='{$href}' media='all' />\n", $handle, $href, 'all' );
};
if ( getenv( 'FAKE_MINIFY' ) ) {
	ob_start(
		static function ( $html ) {
			return str_replace( "\n", ' ', $html );
		}
	);
}
echo "<!DOCTYPE html><html><head>\n";
do_action( 'wp_head' );
if ( $wp_styles instanceof \Automattic\Jetpack_Boost\Lib\Minify\Concatenate_CSS && $wp_styles->allow_gzip_compression ) {
	$jbcc_test_link( 'all-css-0', 'all-css-0', 'http://localhost:8881/_jb_static/??/a.css,/b.css' );
}
if ( getenv( 'FAKE_REWRITE' ) ) {
	// A plugin's HTML filter, started mid-page and left open.
	ob_start(
		static function ( $html ) {
			return str_replace( 'theme-css', 'rewritten-css', $html );
		}
	);
}
$jbcc_test_link( 'theme-css', 'theme', 'http://localhost:8881/theme.css' );
echo "<style id='global-styles-inline-css'>:root{}</style>\n";
echo '<!-- excludes: ' . json_encode( jetpack_boost_ds_get( 'minify_css_excludes' ) ) . ' other: ' . json_encode( jetpack_boost_ds_get( 'minify_js_excludes' ) ) . " -->\n";
echo '<!-- host: ' . $_SERVER['HTTP_HOST'] . ' name: ' . $_SERVER['SERVER_NAME'] . ' get: ' . json_encode( $_GET ) . " -->\n";
echo '<!-- qs: ' . ( $_SERVER['QUERY_STRING'] ?? '(unset)' ) . " -->\n";
echo '<!-- styles at wp: ' . ( $GLOBALS['jbcc_test_styles_at_wp'] ?? '(no wp action)' ) . " -->\n";
if ( getenv( 'FAKE_STATUS' ) ) {
	// A theme or plugin that answers with another status (a maintenance page, say).
	status_header( (int) getenv( 'FAKE_STATUS' ) );
}
echo '</head><body><footer>';
switch ( getenv( 'FAKE_PAGE' ) ) {
	case 'redirect':
		wp_redirect( getenv( 'FAKE_REDIRECT' ) ? getenv( 'FAKE_REDIRECT' ) : home_url( '/cart/?step=1' ), 302 );
		exit;
	case 'redirect-if':
		// Code that ends the request only when wp_redirect() has redirected.
		if ( wp_redirect( home_url( '/cart/?step=1' ), 302 ) ) {
			exit;
		}
		break;
	case 'exit':
		exit;
	case 'fatal':
		jbcc_test_undefined_function();
}
echo "</footer></body></html>\n";
PHP

# A stub Boost: the two classes render.php uses (same behaviour as Boost 4.7 for one
# <link>), the default exclude list, and the Jetpack autoloader's shutdown handler,
# which caches the plugin paths, the inactive Boost's included.
mkdir -p "$W/plugins/jetpack-boost/vendor" "$W/plugins/jetpack-boost/app/lib/minify"
printf '<?php\n/**\n * Plugin Name: Jetpack Boost\n * Version: 4.7.0\n */\n' >"$W/plugins/jetpack-boost/jetpack-boost.php"
printf '<?php\n' >"$W/plugins/jetpack-boost/app/lib/minify/functions-helpers.php"
cat >"$W/plugins/jetpack-boost/vendor/autoload_packages.php" <<'PHP'
<?php
namespace Automattic\Jetpack_Boost\Lib\Minify {
	class Concatenate_CSS extends \WP_Styles {
		public $allow_gzip_compression = false;
		public function __construct( $styles ) {}
	}
}
namespace Automattic\Jetpack_Boost\Lib\Critical_CSS {
	class Jbcc_Test_Display_Critical_CSS {
		private $css;
		public function __construct( $css ) {
			$this->css = $css;
		}
		public function asynchronize_stylesheets( $html, $handle, $href, $media ) {
			$async = str_replace( "media='{$media}'", "media='not all' data-media='{$media}' onload='this.media=this.dataset.media'", $html );
			return '<noscript>' . $html . '</noscript>' . $async;
		}
		public function display_critical_css() {
			echo '<style id="jetpack-boost-critical-css">' . $this->css . "</style>\n";
		}
	}
	// Boost 4.7 has no HEAD_PRIORITY (it hooks wp_head at 0); newer versions use 7.
	if ( getenv( 'FAKE_HEAD_PRIORITY' ) ) {
		class Display_Critical_CSS extends Jbcc_Test_Display_Critical_CSS {
			const HEAD_PRIORITY = 7;
		}
	} else {
		class Display_Critical_CSS extends Jbcc_Test_Display_Critical_CSS {}
	}
}
namespace Automattic\Jetpack_Boost\Modules\Optimizations\Minify {
	if ( ! getenv( 'FAKE_NO_DEFAULT_EXCLUDES' ) ) {
		class Minify_CSS {
			public static $default_excludes = array( 'boost-default' );
		}
	}
}
namespace {
	add_action(
		'shutdown',
		static function () {
			set_transient( 'jetpack_autoloader_plugin_paths', array( '{{WP_PLUGIN_DIR}}/jetpack-boost' ) );
		}
	);
}
PHP
# A Boost without the classes; its autoloader still hooks "shutdown".
mkdir -p "$W/plugins/old-boost/vendor" "$W/plugins/old-boost/app/lib/minify"
cp "$W/plugins/jetpack-boost/jetpack-boost.php" "$W/plugins/old-boost/jetpack-boost.php"
cp "$W/plugins/jetpack-boost/app/lib/minify/functions-helpers.php" "$W/plugins/old-boost/app/lib/minify/"
cat >"$W/plugins/old-boost/vendor/autoload_packages.php" <<'PHP'
<?php
add_action(
	'shutdown',
	static function () {
		set_transient( 'jetpack_autoloader_plugin_paths', array( '{{WP_PLUGIN_DIR}}/old-boost' ) );
	}
);
PHP

write() { printf "UPDATE wp_options SET option_value = '%s' WHERE option_name = '%s'" "${2:-1}" "$1"; }
PLUGIN_AT_SHUTDOWN="$(write written_at_shutdown)"
# Everything render.php leads to, from WP::main() to the end of the "shutdown" action,
# between one START TRANSACTION and the ROLLBACK.
RENDERED="START TRANSACTION
$(write written_by_wp_main)
$(write written_while_rendering)
$(write _transient_jetpack_autoloader_plugin_paths '{{WP_PLUGIN_DIR}}/jetpack-boost')
$PLUGIN_AT_SHUTDOWN
ROLLBACK"

echo "render.php: a page"
run --after 'all-css-*:theme-css' --present jetpack-boost-critical-css --async 'all-css-*' --async theme-css
status "a rendered page with passing checks exits 0" 0
has "concatenates and loads the CSS asynchronously like Boost" '^4/4 checks passed$'
has "reports Boost's version" '^boost_version: 4\.7\.0$'
raw_has "prints the start marker run.sh looks for" '^@@JBCC-HTML-BEGIN@@$'
raw_has "prints the end marker run.sh looks for" '^@@JBCC-HTML-END@@$'
raw_hasnt "no PHP warning, notice or error" '(Warning|Notice|Deprecated|Fatal error)'
queries "starts the transaction before rendering and rolls it back after the shutdown action" "$RENDERED"
raw_has "jetpack_boost_ds_get() returns Boost's default exclude list" 'excludes: \["boost-default"\]'
raw_has "jetpack_boost_ds_get() returns nothing for another key" 'other: null'

run --no-critical --no-concat --css-excludes "a, b" --absent jetpack-boost-critical-css --absent 'all-css-*' --not-async theme-css
status "--no-critical --no-concat renders" 0
has "leaves the stylesheets alone" '^3/3 checks passed$'
raw_has "jetpack_boost_ds_get() returns --css-excludes" 'excludes: \["a","b"\]'
queries "still rolls everything back" "$RENDERED"

run --css-excludes ""
raw_has "jetpack_boost_ds_get() returns an empty --css-excludes as is" 'excludes: \[\]'

FAKE_NO_DEFAULT_EXCLUDES=1 run
raw_has "jetpack_boost_ds_get() falls back to Boost 4.7's defaults without Minify_CSS" 'excludes: \["admin-bar","dashicons","elementor-app"\]'

FAKE_HOME="http://example.test:8080/sub/" run --path 'shop/?orderby=price&x=1'
has "requests the path under the site's home" '^request: /sub/shop/\?orderby=price&x=1$'
raw_has "sets the host and the query" 'host: example\.test:8080 name: example\.test get: \{"orderby":"price","x":"1"\}'
raw_has "sets QUERY_STRING like WP-CLI's --url" '<!-- qs: orderby=price&x=1 -->'
run
raw_has "sets an empty QUERY_STRING for a path without a query" '<!-- qs:  -->'

FAKE_HOME="http://example.test:8080/sub/" run --path 'HTTPS://Example.test:8080/sub/shop/?orderby=price&x=1'
has "an absolute --path on this site becomes its path and query" '^request: /sub/shop/\?orderby=price&x=1$'
raw_has "an absolute --path on this site sets the query" 'get: \{"orderby":"price","x":"1"\}'

run --path 'http://other.example/cart/'
status "an absolute --path on another host exits 2" 2
has "says the --path is not on this site" '^run\.sh: --path http://other\.example/cart/ is not on this site \(http://localhost:8881/\)'
queries "an absolute --path on another host: no transaction, nothing rendered" "$PLUGIN_AT_SHUTDOWN"
run --path 'http://localhost:9999/cart/'
status "an absolute --path on another port exits 2" 2
FAKE_HOME="http://example.test/sub/" run --path 'http://example.test/other/'
status "an absolute --path outside the home path exits 2" 2

FAKE_404=1 run
has "reports a 404" '^status: 404$'
has "run.sh warns about the 404" 'WARNING: the page is a 404'

run
has "reports the 200 that WP::handle_404() set" '^status: 200$'
hasnt "no warning for a 200" 'WARNING'
FAKE_STATUS=503 run --present theme-css
status "a page that answers 503 still renders" 0
has "reports the status the page set last" '^status: 503$'
has "run.sh warns about a status other than 200" 'WARNING: the page answered with status 503, not 200'
FAKE_NO_STATUS=1 FAKE_404=1 run
has "without a status from WordPress, falls back to is_404()" '^status: 404$'

FAKE_REWRITE=1 run --present rewritten-css --absent theme-css --present jetpack-boost-critical-css
status "a buffer left open by a plugin: keeps its output and the page before it" 0

run --after 'jetpack-boost-critical-css:early-inline-css'
status "Boost 4.7: prints the Critical CSS at wp_head priority 0" 0
FAKE_HEAD_PRIORITY=1 run --after 'early-inline-css:jetpack-boost-critical-css'
status "a newer Boost: prints the Critical CSS at Display_Critical_CSS::HEAD_PRIORITY" 0

FAKE_LATE_FILTER=1 run --async theme-css
status "a filter another plugin adds in the wp action after Boost: renders" 0
raw_has "hooks Boost's filters in the wp action, so a later plugin's filter runs after them" 'late filter saw: async'
raw_hasnt "the later plugin's filter does not run before Boost's" 'late filter saw: sync'
run
raw_has "swaps \$wp_styles before the wp action, as Boost does at init" 'styles at wp: .*Concatenate_CSS'
run --no-concat
raw_hasnt "--no-concat leaves \$wp_styles alone" 'styles at wp: .*Concatenate_CSS'

echo "render.php: a page that does not finish"
FAKE_PAGE=redirect run
status "a redirect exits 2" 2
has "names the destination and the --path for it" '^run\.sh: The page redirected \(302 http://localhost:8881/cart/\?step=1\)\. Pass --path /cart/\?step=1 to render the destination\.$'
raw_has "prints the error on a line of its own after the half page WordPress flushed" '^@@JBCC error=The page redirected'
queries "a redirect: the render and the shutdown action are rolled back" "$RENDERED"

FAKE_HOME="http://example.test:8080/sub/" FAKE_PAGE=redirect run
has "a redirect under a home path: the --path is relative to the home" 'Pass --path /cart/\?step=1 to render the destination\.$'
FAKE_REDIRECT="https://other.example/login/" FAKE_PAGE=redirect run
has "a redirect to another site says so" '^run\.sh: The page redirected to another site \(302 https://other\.example/login/\)\.$'

FAKE_WP_CLI_3=1 FAKE_PAGE=redirect run
status "WP-CLI 3, which calls every redirect off: a redirect exits 2" 2
has "WP-CLI 3: names the destination and the --path for it" '^run\.sh: The page redirected \(302 http://localhost:8881/cart/\?step=1\)\. Pass --path /cart/\?step=1 to render the destination\.$'
FAKE_WP_CLI_3=1 FAKE_PAGE=redirect-if run
status "WP-CLI 3: code that ends the request when wp_redirect() returns true ends it" 2
has "WP-CLI 3: names the destination there too" '^run\.sh: The page redirected \(302 http://localhost:8881/cart/\?step=1\)'
FAKE_REDIRECT_FILTERS=1 run --present theme-css
status "a method and a function on the wp_redirect filter: a page renders" 0
FAKE_REDIRECT_FILTERS=1 FAKE_PAGE=redirect run
has "a method and a function on the wp_redirect filter: a redirect names the destination" '^run\.sh: The page redirected \(302 http://localhost:8881/cart/\?step=1\)'
FAKE_NO_REDIRECT=1 FAKE_PAGE=redirect-if run --present theme-css
status "a redirect that a plugin calls off: the page renders" 0
FAKE_NO_REDIRECT=1 FAKE_PAGE=redirect run
status "a redirect that a plugin calls off, then an exit: exits 2" 2
has "a redirect that a plugin calls off, then an exit: says the page stopped" '^run\.sh: The page stopped before it finished rendering'
hasnt "a redirect that a plugin calls off, then an exit: names no destination" 'The page redirected'

FAKE_PAGE="exit" run
status "an exit exits 2" 2
has "an exit: says the page stopped" '^run\.sh: The page stopped before it finished rendering'
queries "an exit: the render and the shutdown action are rolled back" "$RENDERED"

FAKE_PAGE=fatal run
status "a fatal error exits 2" 2
has "a fatal error: says the page stopped" '^run\.sh: The page stopped before it finished rendering'
has "shows PHP's fatal error" 'Call to undefined function jbcc_test_undefined_function\(\)'
queries "a fatal error: the render and the shutdown action are rolled back" "$RENDERED"

# Without wp_ob_end_flush_all(), render.php empties the buffers itself, a plugin's
# output filter (here a minifier that joins the lines) included.
FAKE_PAGE=fatal FAKE_NO_FLUSH=1 FAKE_MINIFY=1 run
has "unflushed buffers: shows PHP's fatal error" 'Call to undefined function jbcc_test_undefined_function\(\)'
if tail -n 1 "$W/raw.txt" | grep -q '^@@JBCC error=The page stopped'; then
    ok "unflushed buffers: the error comes last, on a line of its own"
else
    bad "unflushed buffers: the error comes last, on a line of its own"; sed 's/^/         | /' "$W/raw.txt"
fi

FAKE_SHUTDOWN_FATAL=1 run --present theme-css
status "a fatal error in the shutdown action after the page exits 2" 2
has "says WP-CLI failed after the page" '^run\.sh: WP-CLI failed \(exit 255\) after printing the page'
has "shows the shutdown action's fatal error" 'Call to undefined function jbcc_test_shutdown_failure\(\)'

echo "render.php: the transaction fails"
FAKE_FAIL_SQL="START TRANSACTION" run
status "a failed START TRANSACTION exits 2" 2
has "names the database error" '^run\.sh: START TRANSACTION failed \(fake: START TRANSACTION refused\)'
queries "a failed START TRANSACTION: no write at all, not even in the shutdown action" "START TRANSACTION"
raw_hasnt "a failed START TRANSACTION: no page" '@@JBCC-HTML-BEGIN@@'

FAKE_FAIL_SQL=ROLLBACK FAKE_SHUTDOWN_ECHO=1 run --present theme-css
status "a failed ROLLBACK after the page exits 2" 2
has "says the ROLLBACK failed" '^run\.sh: ROLLBACK failed \(fake: ROLLBACK refused\)\. The writes made while rendering may have been committed\.$'
raw_has "prints the ROLLBACK error after the page, on a line of its own" '^@@JBCC error=ROLLBACK failed'

FAKE_PAGE="exit" FAKE_FAIL_SQL=ROLLBACK run
status "a failed ROLLBACK after an exit exits 2" 2
has "reports the exit" '^run\.sh: The page stopped before it finished rendering'
has "and the failed ROLLBACK" '^run\.sh: ROLLBACK failed'

echo "render.php: an https site"
FAKE_HOME="https://example.test/" run
status "an https site loaded without HTTPS exits 2" 2
has "says to pass WP-CLI's --url" "^run\\.sh: The site is https, but WordPress was loaded without HTTPS.*Pass WP-CLI's --url, e\\.g\\. --wp \"wp --url=https://example\\.test/\""
queries "an https site without HTTPS: no transaction, nothing rendered" "$PLUGIN_AT_SHUTDOWN"
raw_hasnt "an https site without HTTPS: no page" '@@JBCC-HTML-BEGIN@@'
FAKE_HOME="https://example.test/" FAKE_SSL=1 run --present theme-css
status "an https site loaded with HTTPS (WP-CLI's --url) renders" 0
queries "an https site with HTTPS: rendered and rolled back" "$RENDERED"

echo "render.php: Boost missing, active or too old"
FAKE_ACTIVE=1 run
status "an active Boost exits 2" 2
has "says Boost is active" '^run\.sh: Jetpack Boost is active on this site'
queries "an active Boost: no transaction, nothing rendered" "$PLUGIN_AT_SHUTDOWN"
raw_hasnt "an active Boost: no page" '@@JBCC-HTML-BEGIN@@'
FAKE_ACTIVE=constant run
status "an active Boost known by JETPACK_BOOST_VERSION alone exits 2" 2
has "JETPACK_BOOST_VERSION: says Boost is active" '^run\.sh: Jetpack Boost is active on this site'
queries "JETPACK_BOOST_VERSION: no transaction, nothing rendered" "$PLUGIN_AT_SHUTDOWN"

run --boost-dir "$W/nowhere"
status "a missing Boost exits 2" 2
has "names the missing file" 'Jetpack Boost not found: .*/nowhere/vendor/autoload_packages\.php is missing'
queries "a missing Boost: no transaction, nothing rendered" "$PLUGIN_AT_SHUTDOWN"

run --boost-dir old-boost
status "a Boost without the classes exits 2" 2
has "names the missing class" 'This Boost version has no .*Concatenate_CSS'
raw_hasnt "reports only the missing class" '@@JBCC error=The page stopped'
queries "a Boost without the classes: its autoloader's shutdown write is rolled back" "START TRANSACTION
$(write _transient_jetpack_autoloader_plugin_paths '{{WP_PLUGIN_DIR}}/old-boost')
$PLUGIN_AT_SHUTDOWN
ROLLBACK"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
