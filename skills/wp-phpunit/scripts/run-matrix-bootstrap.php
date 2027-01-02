<?php
/**
 * The bootstrap of every shard of run-matrix.py. It loads the plugin's own one.
 *
 * 1. Names the config file of this shard first, so that the WordPress test
 *    library connects to the shard's own database even when the plugin's
 *    bootstrap names another config or loads another copy of the library.
 *    PHPUnit loads the bootstrap again for a test that runs in a process of its
 *    own, so this holds there too.
 * 2. When the main process ends, writes down what it really loaded, because
 *    every plugin's bootstrap has its own way to find WordPress and WooCommerce.
 */

( static function () {
	$config = getenv( 'RUN_MATRIX_CONFIG' );
	if ( ! $config || ! is_file( $config ) ) {
		echo 'RUN_MATRIX_CONFIG does not name the config file of a shard.' . PHP_EOL;
		exit( 1 );
	}
	define( 'WP_TESTS_CONFIG_FILE_PATH', $config );

	$report = getenv( 'RUN_MATRIX_REPORT' );
	if ( ! $report ) {
		return;
	}
	// Only the main process reports, not the ones that it starts for a test.
	putenv( 'RUN_MATRIX_REPORT' );
	unset( $_ENV['RUN_MATRIX_REPORT'], $_SERVER['RUN_MATRIX_REPORT'] );
	$pid = getmypid();

	register_shutdown_function(
		static function () use ( $report, $pid ) {
			if ( getmypid() !== $pid ) {
				return;
			}
			$loaded = array(
				'wp_version'  => null,
				'core'        => null,
				'library'     => null,
				'db_name'     => defined( 'DB_NAME' ) ? DB_NAME : null,
				'wc_version'  => null,
				'woocommerce' => null,
			);
			if ( defined( 'ABSPATH' ) && in_array( realpath( ABSPATH . 'wp-settings.php' ), get_included_files(), true ) ) {
				// From the file and not from the global, which a test may have changed.
				$loaded['wp_version'] = ( static function () {
					$wp_version = null;
					include ABSPATH . 'wp-includes/version.php';
					return $wp_version;
				} )();
				$loaded['core']       = realpath( ABSPATH );
			}
			if ( function_exists( 'tests_add_filter' ) ) {
				$function          = new ReflectionFunction( 'tests_add_filter' );
				$loaded['library'] = dirname( realpath( $function->getFileName() ), 2 );
			}
			if ( class_exists( 'WooCommerce', false ) ) {
				$class                 = new ReflectionClass( 'WooCommerce' );
				$loaded['wc_version']  = defined( 'WC_VERSION' ) ? WC_VERSION : '(no WC_VERSION)';
				$loaded['woocommerce'] = dirname( realpath( $class->getFileName() ), 2 );
			}
			file_put_contents( $report, json_encode( $loaded ) );
		}
	);
} )();

// At file level: the variables of the plugin's bootstrap must reach PHPUnit.
if ( getenv( 'RUN_MATRIX_BOOTSTRAP' ) ) {
	require getenv( 'RUN_MATRIX_BOOTSTRAP' );
}
