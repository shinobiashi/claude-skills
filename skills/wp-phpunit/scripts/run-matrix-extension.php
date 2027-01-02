<?php
/**
 * A PHPUnit extension that run-matrix.php adds to the configuration of each
 * shard when there is more than one.
 *
 * PHPUnit leaves out a test whose dependency (the depends annotation) did not
 * run: it skips the test or warns, and still ends with 0. This writes down the
 * classes of such dependencies that are not in this shard. It uses what PHPUnit
 * says and no annotation of its own reading, because that can also be in a
 * trait, in a parent class or in a file that no test suite lists.
 *
 * The state is in the object: PHPUnit can restore static properties after a test.
 */

use PHPUnit\Runner\AfterSkippedTestHook;
use PHPUnit\Runner\AfterTestWarningHook;
use PHPUnit\Runner\BeforeTestHook;

final class Run_Matrix_Extension implements BeforeTestHook, AfterSkippedTestHook, AfterTestWarningHook {

	private $ran    = array();
	private $needed = array();

	/**
	 * @param string $configuration The configuration of this shard.
	 * @param string $result        Where to write the names of the classes.
	 */
	public function __construct( string $configuration, string $result ) {
		$pid = getmypid();
		// Not AfterLastTestHook: a test may end the process.
		register_shutdown_function(
			function () use ( $configuration, $result, $pid ) {
				if ( getmypid() === $pid ) {
					file_put_contents( $result, json_encode( $this->missing( $configuration ) ) );
				}
			}
		);
	}

	public function executeBeforeTest( string $test ): void {
		$this->ran[ strtolower( (string) strstr( $test, '::', true ) ) ] = true;
	}

	public function executeAfterSkippedTest( string $test, string $message, float $time ): void {
		$this->note( $message );
	}

	public function executeAfterTestWarning( string $test, string $message, float $time ): void {
		$this->note( $message );
	}

	private function note( string $message ) {
		// "Other_Test::test_a", or "Other_Test::class". The same words in PHPUnit 9.3 to 9.6.
		if ( preg_match( '/^This test depends on "\\\\?([^":]+)::[^"]*" (?:to pass|which does not exist)\.$/', $message, $found ) ) {
			$this->needed[ $found[1] ] = true;
		}
	}

	private function missing( string $configuration ): array {
		$files = array();
		foreach ( simplexml_load_file( $configuration )->testsuites->testsuite->file as $file ) {
			$files[ (string) $file ] = true;
		}
		$missing = array();
		foreach ( array_keys( $this->needed ) as $class ) {
			if ( isset( $this->ran[ strtolower( $class ) ] ) ) {
				continue;
			}
			// In this shard, and --filter or --group left all of it out.
			if ( class_exists( $class, false ) && isset( $files[ ( new ReflectionClass( $class ) )->getFileName() ] ) ) {
				continue;
			}
			$missing[] = $class;
		}
		return $missing;
	}
}
