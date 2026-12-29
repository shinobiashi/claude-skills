<?php
/**
 * Render one front-end page through an INACTIVE Jetpack Boost's CSS
 * concatenation and Critical CSS async loading, and print the HTML.
 *
 * Run by run.sh through `wp eval` (not `eval-file`: Studio's WP-CLI cannot read
 * files outside the site directory). run.sh strips the opening tag and
 * prepends $jbcc_config, an array with:
 *   path          Request path relative to the site root, e.g. "/shop/" or "/?p=22".
 *   boost_dir     Boost's plugin directory: absolute, or relative to WP_PLUGIN_DIR.
 *   concat        bool. Swap $wp_styles for Boost's Concatenate_CSS.
 *   critical_css  string. Dummy Critical CSS; "" leaves stylesheets untouched.
 *   css_excludes  array|null. Boost's "minify_css_excludes" (null: Boost's defaults).
 *
 * Output: "@@JBCC key=value" lines, then the HTML between "@@JBCC-HTML-BEGIN@@"
 * and "@@JBCC-HTML-END@@". A failure prints "@@JBCC error=<message>" on a line of
 * its own instead.
 *
 * Boost writes the concat paths to options (Transient::set() is update_option()),
 * and the inactive Boost's Jetpack autoloader caches the plugin paths, Boost's
 * included, with set_transient() in the "shutdown" action. So everything from
 * loading Boost to the end of the process runs inside one database transaction,
 * rolled back by a shutdown function that runs after the "shutdown" action.
 */

$jbcc_info = static function ( $key, $value ) {
	echo '@@JBCC ' . $key . '=' . str_replace( array( "\r", "\n" ), ' ', (string) $value ) . "\n";
};

// An active Boost already rewrites the page; render it normally instead. Its main
// file defines the version constant first thing; the minify helper it loads later
// stays as a second sign, in case a version does without the constant.
if ( defined( 'JETPACK_BOOST_VERSION' ) || function_exists( 'jetpack_boost_page_optimize_generate_concat_path' ) ) {
	$jbcc_info( 'error', 'Jetpack Boost is active on this site. Open the page itself instead of using this script.' );
	return;
}

$jbcc_dir = (string) $jbcc_config['boost_dir'];
if ( '' === $jbcc_dir ) {
	$jbcc_dir = 'jetpack-boost';
}
if ( '/' !== $jbcc_dir[0] ) {
	$jbcc_dir = WP_PLUGIN_DIR . '/' . $jbcc_dir;
}
foreach ( array( 'vendor/autoload_packages.php', 'app/lib/minify/functions-helpers.php' ) as $jbcc_file ) {
	if ( ! is_readable( $jbcc_dir . '/' . $jbcc_file ) ) {
		$jbcc_info( 'error', 'Jetpack Boost not found: ' . $jbcc_dir . '/' . $jbcc_file . ' is missing (pass --boost-dir).' );
		return;
	}
}

// The site-relative path (with the query) of a URL on this site: same host and port,
// any scheme, under the home path. null for a URL elsewhere.
$jbcc_home      = wp_parse_url( home_url( '/' ) );
$jbcc_site_path = static function ( $url ) use ( $jbcc_home ) {
	$parts = wp_parse_url( $url );
	if ( ! is_array( $parts ) ) {
		return null;
	}
	if ( isset( $parts['host'] ) && ( strtolower( $parts['host'] ) !== strtolower( $jbcc_home['host'] ) || ( $parts['port'] ?? null ) !== ( $jbcc_home['port'] ?? null ) ) ) {
		return null;
	}
	$base = rtrim( $jbcc_home['path'] ?? '', '/' );
	$path = $parts['path'] ?? '/';
	if ( '' !== $base ) {
		if ( $path !== $base && 0 !== strpos( $path, $base . '/' ) ) {
			return null;
		}
		$path = substr( $path, strlen( $base ) );
	}
	return ( '' === $path ? '/' : $path ) . ( isset( $parts['query'] ) ? '?' . $parts['query'] : '' );
};

// --path is relative to the site root; an absolute URL on this site (a redirect's
// destination, say) becomes its path and query.
$jbcc_path = (string) $jbcc_config['path'];
if ( preg_match( '#^([a-z][a-z0-9+.-]*:)?//#i', $jbcc_path ) ) {
	$jbcc_site = $jbcc_site_path( $jbcc_path );
	if ( null === $jbcc_site ) {
		$jbcc_info( 'error', '--path ' . $jbcc_path . ' is not on this site (' . home_url( '/' ) . '). Pass a path such as /shop/.' );
		return;
	}
	$jbcc_path = $jbcc_site;
}
$jbcc_path = '/' . ltrim( $jbcc_path, '/' );

// WordPress made its URLs while it loaded, with the scheme is_ssl() gave then (http
// unless WP-CLI's --url was https). On an https site that differs from production:
// Boost's concatenation takes only URLs that start with site_url(), scheme included,
// so root-relative core styles (/wp-includes/..., made https by home_url()) are left
// out. Setting HTTPS here would not help: the URLs made while loading stay http.
if ( 'https' === strtolower( $jbcc_home['scheme'] ?? '' ) && ! is_ssl() ) {
	$jbcc_info( 'error', 'The site is https, but WordPress was loaded without HTTPS, so Boost would concatenate other stylesheets than in production. Pass WP-CLI\'s --url, e.g. --wp "wp --url=' . home_url( '/' ) . '" (Studio: --wp "studio wp --url=' . home_url( '/' ) . '").' );
	return;
}

global $wpdb, $wp, $wp_styles;

// From here on, every database write is rolled back, up to the end of the process.
// $wpdb->query() returns false on an error (0 is a success for these statements).
if ( false === $wpdb->query( 'START TRANSACTION' ) ) {
	// Without a transaction, the "shutdown" action must not write either.
	remove_all_actions( 'shutdown' );
	$jbcc_info( 'error', 'START TRANSACTION failed (' . $wpdb->last_error . '). Nothing was loaded or rendered.' );
	return;
}

// PHP runs shutdown functions in the order they were registered, and WordPress
// registered shutdown_action_hook() (the "shutdown" action) while it loaded, so the
// ROLLBACK below comes after the whole action, where the Jetpack autoloader that
// Boost brings writes its transient. A redirect or a die() ends the request early;
// report it instead of half a page.
$GLOBALS['jbcc_state'] = array(
	'done'          => false, // The page, or an error, has been printed.
	'redirect'      => null,
	'redirect_path' => null,
	'status'        => null, // The last HTTP status the page set (status_header()).
	'ob_level'      => ob_get_level(),
);
register_shutdown_function(
	static function () use ( $jbcc_info ) {
		global $wpdb;
		$rolled_back = $wpdb->query( 'ROLLBACK' );
		$state       = $GLOBALS['jbcc_state'];
		if ( ! $state['done'] ) {
			// Print what is left of the half-rendered page, PHP's error message included.
			// WordPress's wp_ob_end_flush_all() in the "shutdown" action has usually done
			// it already. The page rarely ends with a newline.
			while ( ob_get_level() > $state['ob_level'] ) {
				if ( ! ob_end_flush() ) {
					break; // A buffer that cannot be removed.
				}
			}
			echo "\n";
			if ( ! $state['redirect'] ) {
				$jbcc_info( 'error', 'The page stopped before it finished rendering (exit, die or a fatal error).' );
			} elseif ( null === $state['redirect_path'] ) {
				$jbcc_info( 'error', 'The page redirected to another site (' . $state['redirect'] . ').' );
			} else {
				$jbcc_info( 'error', 'The page redirected (' . $state['redirect'] . '). Pass --path ' . $state['redirect_path'] . ' to render the destination.' );
			}
		}
		if ( false === $rolled_back ) {
			echo "\n";
			$jbcc_info( 'error', 'ROLLBACK failed (' . $wpdb->last_error . '). The writes made while rendering may have been committed.' );
		}
	}
);

// Boost's data-sync getter is defined by the plugin bootstrap, which does not run
// while the plugin is inactive. The minify helpers only ask it for the exclude list.
$GLOBALS['jbcc_css_excludes'] = $jbcc_config['css_excludes'];
if ( ! function_exists( 'jetpack_boost_ds_get' ) ) {
	function jetpack_boost_ds_get( $key ) {
		if ( 'minify_css_excludes' !== $key ) {
			return null;
		}
		if ( is_array( $GLOBALS['jbcc_css_excludes'] ) ) {
			return $GLOBALS['jbcc_css_excludes'];
		}
		$defaults = '\Automattic\Jetpack_Boost\Modules\Optimizations\Minify\Minify_CSS';
		return class_exists( $defaults ) && isset( $defaults::$default_excludes )
			? $defaults::$default_excludes
			: array( 'admin-bar', 'dashicons', 'elementor-app' );
	}
}

require_once $jbcc_dir . '/vendor/autoload_packages.php';
require_once $jbcc_dir . '/app/lib/minify/functions-helpers.php';

$jbcc_concat_class   = '\Automattic\Jetpack_Boost\Lib\Minify\Concatenate_CSS';
$jbcc_critical_class = '\Automattic\Jetpack_Boost\Lib\Critical_CSS\Display_Critical_CSS';
foreach ( array( $jbcc_concat_class, $jbcc_critical_class ) as $jbcc_class ) {
	if ( ! class_exists( $jbcc_class ) ) {
		$GLOBALS['jbcc_state']['done'] = true;
		$jbcc_info( 'error', 'This Boost version has no ' . $jbcc_class . ' (the script was written against Boost 4.7).' );
		return;
	}
}

$jbcc_version = get_file_data( $jbcc_dir . '/jetpack-boost.php', array( 'Version' => 'Version' ) );

// The request, as WP-CLI's --url sets it. WP::parse_request() reads REQUEST_URI and
// $_GET; QUERY_STRING is for plugins that read it. SERVER_PORT is left alone: 443
// would turn is_ssl() on halfway (see the https check above).
$_SERVER['SERVER_NAME']    = $jbcc_home['host'];
$_SERVER['HTTP_HOST']      = $jbcc_home['host'] . ( isset( $jbcc_home['port'] ) ? ':' . $jbcc_home['port'] : '' );
$_SERVER['REQUEST_METHOD'] = 'GET';
$_SERVER['REQUEST_URI']    = rtrim( $jbcc_home['path'] ?? '', '/' ) . $jbcc_path;
$_GET                      = array();
$jbcc_query                = (string) wp_parse_url( $jbcc_path, PHP_URL_QUERY );
$_SERVER['QUERY_STRING']   = $jbcc_query;
if ( '' !== $jbcc_query ) {
	parse_str( $jbcc_query, $_GET );
}

// The status the page answers with: WP::handle_404() sets 200 or 404, and a theme
// or plugin may set another (403, 503) later. WordPress passes each to this filter.
add_filter(
	'status_header',
	static function ( $status_header, $code ) {
		$GLOBALS['jbcc_state']['status'] = (int) $code;
		return $status_header;
	},
	PHP_INT_MAX,
	2
);

// WP-CLI 3 answers this filter with false, from a closure of its Runner, so that no
// wp_redirect() redirects: the destination is lost, and code that ends the request only
// when wp_redirect() returns true goes on. Take it out, to end where production does.
if ( isset( $GLOBALS['wp_filter']['wp_redirect'] ) ) {
	foreach ( $GLOBALS['wp_filter']['wp_redirect']->callbacks as $jbcc_priority => $jbcc_callbacks ) {
		foreach ( $jbcc_callbacks as $jbcc_callback ) {
			$jbcc_function = $jbcc_callback['function'];
			if ( $jbcc_function instanceof Closure && ( new ReflectionFunction( $jbcc_function ) )->getClosureThis() instanceof \WP_CLI\Runner ) {
				remove_filter( 'wp_redirect', $jbcc_function, $jbcc_priority );
			}
		}
	}
}

// The shutdown function names the destination of a redirect, and the --path for it.
// Without a location (a filter took it away), wp_redirect() does not redirect.
add_filter(
	'wp_redirect',
	static function ( $location, $status ) use ( $jbcc_site_path ) {
		if ( $location ) {
			$GLOBALS['jbcc_state']['redirect']      = $status . ' ' . $location;
			$GLOBALS['jbcc_state']['redirect_path'] = $jbcc_site_path( $location );
		}
		return $location;
	},
	PHP_INT_MAX,
	2
);

if ( $jbcc_config['concat'] ) {
	// Same as Boost's Minify_CSS::init_minify(), which runs at "init" (long past
	// under WP-CLI), so before WP::main() and its "wp" action at least.
	$wp_styles                         = new $jbcc_concat_class( wp_styles() ); // phpcs:ignore WordPress.WP.GlobalVariablesOverride.Prohibited
	$wp_styles->allow_gzip_compression = true;
}
if ( '' !== (string) $jbcc_config['critical_css'] ) {
	// Same hooks as Boost's Critical_CSS and Cloud_CSS modules, added where they add
	// them: in the "wp" action at priority 10, so that the filters other plugins add
	// in that action at another priority keep their order around Boost's. Within
	// priority 10 this callback comes after all that WordPress has registered by now,
	// while Boost registers its own at "plugins_loaded": on a site with Boost active, a
	// callback registered later (at "init", say) runs after Boost's.
	// Boost 4.7 hooks display_critical_css() at priority 0; newer versions use
	// HEAD_PRIORITY (7).
	add_action(
		'wp',
		static function () use ( $jbcc_critical_class, $jbcc_config ) {
			$display  = new $jbcc_critical_class( (string) $jbcc_config['critical_css'] );
			$priority = $jbcc_critical_class . '::HEAD_PRIORITY';
			add_filter( 'style_loader_tag', array( $display, 'asynchronize_stylesheets' ), 10, 4 );
			add_action( 'wp_head', array( $display, 'display_critical_css' ), defined( $priority ) ? constant( $priority ) : 0 );
		},
		10
	);
}

if ( ! defined( 'WP_USE_THEMES' ) ) {
	define( 'WP_USE_THEMES', true );
}
$wp->main();

ob_start();
$jbcc_ob_level = ob_get_level();
require ABSPATH . WPINC . '/template-loader.php';
// A theme or plugin may leave its own output buffer open (an HTML filter, for one).
// Flush it into ours first, so the page keeps its output and what came before it.
while ( ob_get_level() > $jbcc_ob_level ) {
	if ( ! ob_end_flush() ) {
		break; // A buffer that cannot be removed.
	}
}
$jbcc_html = ob_get_clean();

// The transaction stays open: the shutdown function rolls it back.
$GLOBALS['jbcc_state']['done'] = true;

$jbcc_info( 'boost_version', $jbcc_version['Version'] );
$jbcc_info( 'request', $_SERVER['REQUEST_URI'] );
$jbcc_info( 'status', $GLOBALS['jbcc_state']['status'] ?? ( is_404() ? 404 : 200 ) );
$jbcc_info( 'concat', $jbcc_config['concat'] ? 'on' : 'off' );
$jbcc_info( 'critical_css', '' !== (string) $jbcc_config['critical_css'] ? 'on' : 'off' );
echo "@@JBCC-HTML-BEGIN@@\n" . $jbcc_html . "\n@@JBCC-HTML-END@@\n"; // phpcs:ignore WordPress.Security.EscapeOutput.OutputNotEscaped
