<?php
/**
 * The parts of run-matrix.py that need PHP: PHPUnit's own reading of its
 * configuration, and a MySQL connection (there may be no mysql client).
 *
 *   php run-matrix.php split <autoload> <config> <shards> <testsuites> <result> [<dir>]
 *   php run-matrix.php db-check
 *   php run-matrix.php db-create <name>
 *   php run-matrix.php db-drop <name>...
 *
 * split writes its result (JSON) to the file <result>, and with <dir> one
 * configuration per shard (<dir>/shard-<n>.xml). The db commands connect with
 * RUN_MATRIX_DB_HOST, RUN_MATRIX_DB_USER and RUN_MATRIX_DB_PASS. Exit: 0 done,
 * 3 the database exists already (db-create), 1 anything else, with the reason
 * on stderr.
 */

function fail( $message, $code = 1 ) {
	fwrite( STDERR, $message . PHP_EOL );
	exit( $code );
}

set_error_handler(
	static function ( $severity, $message, $file, $line ) {
		if ( ! ( error_reporting() & $severity ) || in_array( $severity, array( E_DEPRECATED, E_USER_DEPRECATED ), true ) ) {
			return true;
		}
		fail( "$message ($file:$line)" );
	}
);

/**
 * The test files, in the order in which PHPUnit runs them.
 *
 * The same steps as PHPUnit 9's TestSuiteMapper::map(), which cannot be called
 * here: it loads the files, and they need WordPress.
 */
function find_test_files( $configuration, array $wanted ) {
	$files = array();
	$names = array();
	foreach ( $configuration->testSuite() as $suite ) {
		$names[] = $suite->name();
		if ( $wanted && ! in_array( $suite->name(), $wanted, true ) ) {
			continue;
		}
		$exclude = array();
		foreach ( $suite->exclude()->asArray() as $file ) {
			$exclude[] = $file->path();
		}
		foreach ( $suite->directories() as $directory ) {
			if ( ! version_compare( PHP_VERSION, $directory->phpVersion(), $directory->phpVersionOperator()->asString() ) ) {
				continue;
			}
			$found = ( new SebastianBergmann\FileIterator\Facade() )->getFilesAsArray( $directory->path(), $directory->suffix(), $directory->prefix(), $exclude );
			if ( ! $found && false === strpos( $directory->path(), '*' ) && ! is_dir( $directory->path() ) ) {
				fail( 'the test directory ' . $directory->path() . ' does not exist' );
			}
			foreach ( $found as $file ) {
				$files[ $file ] = true;
			}
		}
		foreach ( $suite->files() as $file ) {
			if ( ! is_file( $file->path() ) ) {
				fail( 'the test file ' . $file->path() . ' does not exist' );
			}
			if ( version_compare( PHP_VERSION, $file->phpVersion(), $file->phpVersionOperator()->asString() ) ) {
				$files[ realpath( $file->path() ) ] = true;
			}
		}
	}
	foreach ( array_diff( $wanted, $names ) as $name ) {
		fail( "there is no test suite \"$name\" (there is: " . implode( ', ', $names ) . ')' );
	}
	return array_keys( $files );
}

/**
 * Files that must stay together: PHPUnit does not run a test that depends on a
 * test in a file that it has not loaded ("@depends Other_Test::test_a"). An
 * annotation in a trait or a parent class is not seen here; run-matrix-extension.php
 * finds out which tests did not run for it.
 * Returns the number of its group for each file.
 */
function group_files( array $texts ) {
	$groups = array_keys( $texts );
	$owners = array();
	foreach ( $texts as $i => $text ) {
		preg_match_all( '/\bclass\s+([^\s{]+)/i', $text, $found );
		foreach ( $found[1] as $class ) {
			$owners[ strtolower( $class ) ][] = $i;
		}
	}
	foreach ( $texts as $i => $text ) {
		preg_match_all( '/@depends\s+(?:!?(?:clone|shallowClone)\s+)?([^\s:]+)::/', $text, $found );
		foreach ( $found[1] as $class ) {
			// The name alone, without a namespace: two files too many together do no harm.
			$class = strtolower( substr( strrchr( '\\' . $class, '\\' ), 1 ) );
			foreach ( $owners[ $class ] ?? array() as $owner ) {
				foreach ( array_keys( $groups, $groups[ $owner ], true ) as $member ) {
					$groups[ $member ] = $groups[ $i ];
				}
			}
		}
	}
	return $groups;
}

/**
 * Divide the files: the heaviest group first, each to the lightest shard so far.
 * Within a shard the files keep the order of the whole run.
 */
function divide( array $files, $shards ) {
	$texts   = array_map( 'file_get_contents', $files );
	$members = array();
	$weights = array();
	foreach ( group_files( $texts ) as $i => $group ) {
		$members[ $group ][] = $i;
		$weights[ $group ]   = ( $weights[ $group ] ?? 0 ) + max( 1, preg_match_all( '/\bfunction\s+test|@test\b/i', $texts[ $i ] ) );
	}
	$order = array_keys( $members );
	usort(
		$order,
		static function ( $a, $b ) use ( $weights ) {
			return $weights[ $b ] - $weights[ $a ] ?: $a - $b;
		}
	);
	$shards = min( $shards, count( $members ) );
	$load   = array_fill( 0, $shards, 0 );
	$lists  = array_fill( 0, $shards, array() );
	foreach ( $order as $group ) {
		$shard           = array_search( min( $load ), $load, true );
		$load[ $shard ] += $weights[ $group ];
		foreach ( $members[ $group ] as $i ) {
			$lists[ $shard ][ $i ] = $files[ $i ];
		}
	}
	foreach ( $lists as &$list ) {
		ksort( $list );
		$list = array_values( $list );
	}
	return array( $lists, $load );
}

/**
 * Write one configuration per shard: the plugin's own one, with other test
 * suites and run-matrix-bootstrap.php before its bootstrap. It is saved in
 * another directory, so relative paths become absolute.
 */
function write_configurations( $source, array $lists, $dir ) {
	$document = new DOMDocument();
	$document->load( $source );
	// As PHPUnit does.
	$document->xinclude();
	$xpath    = new DOMXPath( $document );
	$root     = $document->documentElement;
	$notes    = array();
	$absolute = static function ( $path ) use ( $source ) {
		$path = trim( $path );
		return '' === $path || '/' === $path[0] || false !== strpos( $path, '://' ) ? $path : dirname( $source ) . '/' . $path;
	};

	$root->setAttribute( 'bootstrap', __DIR__ . '/run-matrix-bootstrap.php' );
	foreach ( array( 'printerFile', 'testSuiteLoaderFile', 'extensionsDirectory' ) as $name ) {
		if ( $root->hasAttribute( $name ) ) {
			$root->setAttribute( $name, $absolute( $root->getAttribute( $name ) ) );
		}
	}
	foreach ( $xpath->query( '/phpunit/extensions/extension[@file] | /phpunit/listeners/listener[@file]' ) as $node ) {
		$file = $absolute( $node->getAttribute( 'file' ) );
		// PHPUnit looks for these in the include_path too; leave such a name as it is.
		if ( is_file( $file ) ) {
			$node->setAttribute( 'file', $file );
		}
	}
	foreach ( $xpath->query( '/phpunit/php/includePath | /phpunit/extensions//arguments//directory | /phpunit/extensions//arguments//file | /phpunit/listeners//arguments//directory | /phpunit/listeners//arguments//file' ) as $node ) {
		$path              = $absolute( $node->textContent );
		$node->textContent = '';
		$node->appendChild( $document->createTextNode( $path ) );
	}

	// PHPUnit defines these before the bootstrap: the tests would use that database.
	$constants = array();
	foreach ( iterator_to_array( $xpath->query( '/phpunit/php/const' ) ) as $node ) {
		if ( in_array( $node->getAttribute( 'name' ), array( 'WP_TESTS_CONFIG_FILE_PATH', 'ABSPATH', 'DB_NAME', 'DB_USER', 'DB_PASSWORD', 'DB_HOST', 'DB_CHARSET', 'DB_COLLATE' ), true ) ) {
			$constants[] = $node->getAttribute( 'name' );
			$node->parentNode->removeChild( $node );
		}
	}
	if ( $constants ) {
		$notes[] = 'not taken from ' . basename( $source ) . ', because each shard has its own: ' . implode( ', ', $constants );
	}

	// The shards would write over each other's reports.
	if ( $xpath->query( '/phpunit/logging/* | /phpunit/coverage/report/*' )->length ) {
		$notes[] = 'the log and coverage reports of ' . basename( $source ) . ' are not written: each shard runs only a part of the tests';
	}
	foreach ( iterator_to_array( $xpath->query( '/phpunit/logging | /phpunit/coverage | /phpunit/filter | /phpunit/testsuites | /phpunit/testsuite' ) ) as $node ) {
		$node->parentNode->removeChild( $node );
	}
	// An empty shard is judged by run-matrix.py: --filter may leave one empty.
	$root->removeAttribute( 'failOnEmptyTestSuite' );
	$root->removeAttribute( 'defaultTestSuite' );

	$extensions = $xpath->query( '/phpunit/extensions' )->item( 0 );
	if ( ! $extensions && count( $lists ) > 1 ) {
		$extensions = $root->appendChild( $document->createElement( 'extensions' ) );
	}
	foreach ( $lists as $i => $list ) {
		$number = $i + 1;
		$suites = $document->createElement( 'testsuites' );
		$suite  = $suites->appendChild( $document->createElement( 'testsuite' ) );
		$suite->setAttribute( 'name', "shard-$number" );
		foreach ( $list as $file ) {
			$suite->appendChild( $document->createElement( 'file' ) )->appendChild( $document->createTextNode( $file ) );
		}
		$root->setAttribute( 'cacheResultFile', "$dir/shard-$number.result.cache" );
		$root->appendChild( $suites );
		if ( count( $lists ) > 1 ) {
			$extension = $extensions->appendChild( $document->createElement( 'extension' ) );
			$extension->setAttribute( 'class', 'Run_Matrix_Extension' );
			$extension->setAttribute( 'file', __DIR__ . '/run-matrix-extension.php' );
			$arguments = $extension->appendChild( $document->createElement( 'arguments' ) );
			foreach ( array( "$dir/shard-$number.xml", "$dir/shard-$number.missing.json" ) as $argument ) {
				$arguments->appendChild( $document->createElement( 'string' ) )->appendChild( $document->createTextNode( $argument ) );
			}
		}
		$document->save( "$dir/shard-$number.xml" );
		$root->removeChild( $suites );
		if ( isset( $extension ) ) {
			$extensions->removeChild( $extension );
		}
	}
	return $notes;
}

/** The files that PHPUnit will find in the configurations just written. */
function read_back( $dir, $shards ) {
	$lists = array();
	for ( $number = 1; $number <= $shards; $number++ ) {
		$configuration = ( new PHPUnit\TextUI\XmlConfiguration\Loader() )->load( "$dir/shard-$number.xml" );
		$lists[]       = find_test_files( $configuration, array() );
	}
	return $lists;
}

function split_tests( $autoload, $config, $shards, $suites, $result, $dir = '' ) {
	require $autoload;
	$version = class_exists( 'PHPUnit\Runner\Version' ) ? PHPUnit\Runner\Version::id() : '(not found)';
	if ( version_compare( $version, '9.3', '<' ) || version_compare( $version, '10', '>=' ) ) {
		fail( "PHPUnit is $version, and this needs 9.3 to 9.6 (the WordPress test library runs on 9)" );
	}
	$configuration = ( new PHPUnit\TextUI\XmlConfiguration\Loader() )->load( $config );
	if ( '' === $suites && $configuration->phpunit()->hasDefaultTestSuite() ) {
		$suites = $configuration->phpunit()->defaultTestSuite();
	}
	$bootstrap = $configuration->phpunit()->hasBootstrap() ? $configuration->phpunit()->bootstrap() : '';
	if ( '' !== $bootstrap && ! is_file( $bootstrap ) ) {
		fail( "the bootstrap $bootstrap does not exist" );
	}
	$files = find_test_files( $configuration, '' === $suites ? array() : explode( ',', $suites ) );
	if ( ! $files ) {
		fail( "no test files were found through $config" );
	}
	list( $lists, $weights ) = divide( $files, (int) $shards );
	$notes                   = '' === $dir ? array() : write_configurations( $config, $lists, $dir );
	$planned                 = '' === $dir ? $lists : read_back( $dir, count( $lists ) );
	file_put_contents( $result, json_encode( compact( 'files', 'planned', 'weights', 'notes', 'bootstrap' ), JSON_THROW_ON_ERROR ) );
}

function connect() {
	mysqli_report( MYSQLI_REPORT_OFF );
	$host   = getenv( 'RUN_MATRIX_DB_HOST' );
	$port   = null;
	$socket = null;
	// host, host:port or host:/path/to/socket, as in wp-config.php.
	if ( preg_match( '#^(\[[^]]+\]|[^:]*)(?::(\d+))?(?::(/.+))?$#', $host, $part ) ) {
		$host   = trim( $part[1], '[]' );
		$port   = isset( $part[2] ) && '' !== $part[2] ? (int) $part[2] : null;
		$socket = $part[3] ?? null;
	}
	$link = mysqli_init();
	$link->options( MYSQLI_OPT_CONNECT_TIMEOUT, 10 );
	if ( ! @$link->real_connect( $host, getenv( 'RUN_MATRIX_DB_USER' ), (string) getenv( 'RUN_MATRIX_DB_PASS' ), null, $port, $socket ) ) {
		fail( 'could not connect to MySQL at ' . getenv( 'RUN_MATRIX_DB_HOST' ) . ' as ' . getenv( 'RUN_MATRIX_DB_USER' ) . ': ' . mysqli_connect_error() );
	}
	return $link;
}

function check_name( $name ) {
	if ( ! preg_match( '/^wpmatrix_[0-9a-f]{12}_[0-9]+$/', $name ) ) {
		fail( "$name is not the name of a database of run-matrix.py" );
	}
}

$arguments = array_slice( $argv, 2 );
switch ( $argv[1] ?? '' ) {
	case 'split':
		split_tests( ...$arguments );
		break;
	case 'db-check':
		connect();
		break;
	case 'db-create':
		check_name( $arguments[0] );
		$link = connect();
		if ( ! $link->query( "CREATE DATABASE `{$arguments[0]}`" ) ) {
			fail( "could not create the database {$arguments[0]}: {$link->error}", 1007 === $link->errno ? 3 : 1 );
		}
		break;
	case 'db-drop':
		array_map( 'check_name', $arguments );
		$link   = connect();
		$failed = array();
		foreach ( $arguments as $name ) {
			if ( ! $link->query( "DROP DATABASE IF EXISTS `$name`" ) ) {
				$failed[] = "$name: {$link->error}";
			}
		}
		if ( $failed ) {
			fail( 'could not drop ' . implode( ', ', $failed ) );
		}
		break;
	default:
		fail( 'unknown command' );
}
