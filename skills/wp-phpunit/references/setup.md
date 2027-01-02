# PHPUnit Setup Reference

Complete reference for setting up PHPUnit in WordPress plugins.

---

## Directory structure

Recommended layout for a plugin with both unit and integration tests:

```
my-plugin/
├── bin/
│   └── install-wp-tests.sh      # WP test suite installer script
├── tests/
│   ├── bootstrap.php            # PHPUnit bootstrap (shared entry point)
│   ├── helpers/                 # Your own fixtures (WooCommerce extensions: see wc-testing.md)
│   ├── unit/                    # Fast tests — no WordPress loaded
│   │   ├── ExampleTest.php
│   │   └── ...
│   └── integration/             # Full WordPress (+ WooCommerce) tests
│       ├── ExampleTest.php
│       └── ...
├── phpunit.xml.dist             # Committed config template
├── phpunit.xml                  # Local overrides (git-ignored)
├── composer.json
└── my-plugin.php
```

Add `phpunit.xml` and `coverage/` to `.gitignore`.

---

## `phpunit.xml.dist` — full annotated reference

```xml
<?xml version="1.0"?>
<phpunit
  xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
  xsi:noNamespaceSchemaLocation="https://schema.phpunit.de/9.6/phpunit.xsd"
  bootstrap="tests/bootstrap.php"
  backupGlobals="false"
  colors="true"
  convertErrorsToExceptions="true"
  convertNoticesToExceptions="true"
  convertWarningsToExceptions="true"
>
  <!-- Test suites: run one with `composer test:unit` (no double hyphen in here: XML comments can't hold one) -->
  <testsuites>
    <testsuite name="unit">
      <directory suffix="Test.php">tests/unit</directory>
    </testsuite>
    <testsuite name="integration">
      <directory suffix="Test.php">tests/integration</directory>
    </testsuite>
  </testsuites>

  <!-- Code coverage: include only first-party source files -->
  <coverage>
    <include>
      <directory suffix=".php">includes/</directory>
      <directory suffix=".php">src/</directory>
      <file>my-plugin.php</file>
    </include>
    <exclude>
      <directory>vendor/</directory>
      <directory>tests/</directory>
      <directory>node_modules/</directory>
    </exclude>
  </coverage>

  <!-- Environment variables available to tests -->
  <php>
    <env name="WP_TESTS_DIR" value="/tmp/wordpress-tests-lib"/>
    <env name="WP_PHPUNIT__TESTS_CONFIG" value="tests/wp-tests-config.php"/>
    <!-- wp-env only: keeps PHPUnit from reinstalling WordPress over the site (see "wp-env integration") -->
    <env name="WORDPRESS_TABLE_PREFIX" value="wptests_"/>
  </php>
</phpunit>
```

**PHPUnit version notes:**
- The WordPress core test suite targets **PHPUnit 9.x** (9.6) — use it for any WP/WC integration test. The config above (with `convertErrorsToExceptions` etc.) is 9.x syntax.
- PHPUnit 10.x+ (removes `convertErrorsToExceptions` etc.) only applies to pure unit tests that never load WordPress. Delete those attributes and bump the schema URL if you target 10+ there.
- Schema URL changes per version: `https://schema.phpunit.de/9.6/phpunit.xsd`

---

## `tests/bootstrap.php` — plain WordPress plugin

```php
<?php
/**
 * PHPUnit bootstrap file for a plain WordPress plugin.
 *
 * Usage:
 *   WP_TESTS_DIR=/path/to/wordpress-tests-lib vendor/bin/phpunit
 */

// 1. Composer autoloader (your plugin classes, test helpers, etc.).
require_once dirname( __DIR__ ) . '/vendor/autoload.php';

// 2. Resolve WordPress test library path.
$wp_tests_dir = getenv( 'WP_TESTS_DIR' );
if ( ! $wp_tests_dir ) {
    $wp_tests_dir = rtrim( sys_get_temp_dir(), '/\\' ) . '/wordpress-tests-lib';
}

if ( ! file_exists( $wp_tests_dir . '/includes/functions.php' ) ) {
    echo "ERROR: Cannot find WordPress test library at: {$wp_tests_dir}\n";
    echo "  Set WP_TESTS_DIR or run bin/install-wp-tests.sh first.\n";
    exit( 1 );
}

// 3. Load WP test functions (must happen before bootstrap.php).
require_once $wp_tests_dir . '/includes/functions.php';

// 4. Register plugin load via muplugins_loaded to replicate real WordPress load order.
tests_add_filter( 'muplugins_loaded', static function () {
    require dirname( __DIR__ ) . '/my-plugin.php';
} );

// 5. Start the WordPress testing environment.
require $wp_tests_dir . '/includes/bootstrap.php';
```

---

## `tests/bootstrap.php` — WooCommerce extension

```php
<?php
/**
 * PHPUnit bootstrap for a WooCommerce extension.
 *
 * Looks for WooCommerce next to this plugin (wp-content/plugins/woocommerce). If it is somewhere else, set WC_DIR.
 *
 * Usage:
 *   WP_TESTS_DIR=/tmp/wordpress-tests-lib \
 *   WC_DIR=/path/to/woocommerce \
 *   vendor/bin/phpunit
 */

// 1. Composer autoloader.
require_once dirname( __DIR__ ) . '/vendor/autoload.php';

// 2. Resolve paths.
$wp_tests_dir = getenv( 'WP_TESTS_DIR' ) ?: rtrim( sys_get_temp_dir(), '/\\' ) . '/wordpress-tests-lib';
$wc_dir       = getenv( 'WC_DIR' ) ?: dirname( __DIR__, 2 ) . '/woocommerce';

if ( ! file_exists( $wp_tests_dir . '/includes/functions.php' ) ) {
    echo "ERROR: WordPress test library not found at: {$wp_tests_dir}\n";
    exit( 1 );
}

if ( ! file_exists( $wc_dir . '/woocommerce.php' ) ) {
    echo "ERROR: WooCommerce not found at: {$wc_dir}\n";
    echo "  Set WC_DIR to the directory that contains woocommerce.php.\n";
    exit( 1 );
}

// 3. Load WP test functions.
require_once $wp_tests_dir . '/includes/functions.php';

// 4. Load WooCommerce and the plugin under test.
tests_add_filter( 'muplugins_loaded', static function () use ( $wc_dir ) {
    // WooCommerce must load before your plugin.
    require $wc_dir . '/woocommerce.php';

    // Now load your plugin.
    require dirname( __DIR__ ) . '/my-wc-plugin.php';
} );

// 5. Boot WordPress test environment.
require $wp_tests_dir . '/includes/bootstrap.php';
```

Without a WooCommerce next to the plugin (in CI without wp-env, for example), unpack the ZIP from WordPress.org
(`https://downloads.wordpress.org/plugin/woocommerce.zip`, or `woocommerce.11.4.2.zip` for one version) and point `WC_DIR`
at it. Don't use the Composer package `woocommerce/woocommerce`: its last version is 5.9.1. The ZIP has no
`WC_Unit_Test_Case`; write the tests on `WP_UnitTestCase` (`wc-testing.md`).

---

## `bin/install-wp-tests.sh`

This script downloads WordPress core and the WP test library. Generated by `wp scaffold plugin-tests`, but you can create it manually.

```bash
#!/usr/bin/env bash
# Usage: bash bin/install-wp-tests.sh <db-name> <db-user> <db-pass> [db-host] [wp-version]

DB_NAME=${1}
DB_USER=${2}
DB_PASS=${3}
DB_HOST=${4:-localhost}
WP_VERSION=${5:-latest}

WP_TESTS_DIR=${WP_TESTS_DIR:-/tmp/wordpress-tests-lib}
WP_CORE_DIR=${WP_CORE_DIR:-/tmp/wordpress}

# Download WordPress
if [ ! -d "$WP_CORE_DIR" ]; then
    mkdir -p "$WP_CORE_DIR"
    wp core download --version="$WP_VERSION" --path="$WP_CORE_DIR" --force
fi

# Download WP test library
if [ ! -d "$WP_TESTS_DIR" ]; then
    mkdir -p "$WP_TESTS_DIR"
    svn co --quiet \
      "https://develop.svn.wordpress.org/tags/${WP_VERSION}/tests/phpunit/includes/" \
      "$WP_TESTS_DIR/includes"
    svn co --quiet \
      "https://develop.svn.wordpress.org/tags/${WP_VERSION}/tests/phpunit/data/" \
      "$WP_TESTS_DIR/data"
fi

# Create wp-tests-config.php
cat > "$WP_TESTS_DIR/wp-tests-config.php" <<EOF
<?php
define( 'ABSPATH',       '${WP_CORE_DIR}/' );
define( 'WP_DEBUG',      true );
define( 'DB_NAME',       '${DB_NAME}' );
define( 'DB_USER',       '${DB_USER}' );
define( 'DB_PASSWORD',   '${DB_PASS}' );
define( 'DB_HOST',       '${DB_HOST}' );
define( 'DB_CHARSET',    'utf8' );
define( 'DB_COLLATE',    '' );
\$table_prefix = 'wptests_';
EOF

# Create the test database
mysql -u "$DB_USER" -p"$DB_PASS" -h "$DB_HOST" -e "CREATE DATABASE IF NOT EXISTS $DB_NAME;"
```

---

## wp-env integration

`@wordpress/env` already has the WordPress test library in its containers, with `WP_TESTS_DIR` pointing at it.
There is nothing to install, and `bin/install-wp-tests.sh` is not needed (the database is in another container,
so its `localhost` default does not work there).

1. Start wp-env: `npx wp-env start`
2. Keep PHPUnit out of the site's tables. In `phpunit.xml.dist`:
   ```xml
   <php>
     <env name="WORDPRESS_TABLE_PREFIX" value="wptests_"/>
   </php>
   ```
3. Run PHPUnit from the plugin's directory (without `--env-cwd` the working directory is the WordPress root, and
   `vendor/bin/phpunit` is not found):
   ```bash
   npx wp-env run tests-cli --env-cwd='wp-content/plugins/my-plugin' vendor/bin/phpunit
   ```
   A WooCommerce extension needs nothing more when its WooCommerce comes from `.wp-env.json`: that puts it next to the
   plugin, where the bootstrap above looks.
4. Check once that the site survives: run this before and after step 3. A run that wipes the site leaves `Test Blog`,
   the test library's title. (If it prints `Test Blog` before step 3 too, an earlier run wiped the site: restore it first.)
   ```bash
   npx wp-env run tests-cli wp --skip-plugins option get blogname
   ```

### Why the prefix matters

wp-env generates `wp-tests-config.php` from the site's own `wp-config.php`, so both use the same database and the
same prefix (`wp_`). At the start of every run the test library's `includes/install.php` drops the core tables and
calls `wp_install()`. Without step 2, this is what a run leaves behind on the site of that container (`tests-cli`:
the tests site; `cli`: the development site):

| | After a run with the default prefix |
|---|---|
| Plugins | all inactive, WooCommerce included |
| Theme | none active (`stylesheet` is `default`, which does not exist), so front-end pages are blank |
| `permalink_structure` | not set |
| Posts, comments, terms, users, options, site title | gone; they can't be restored, only created again |
| Tables of plugins (WooCommerce's HPOS orders, for example) | kept, with their old rows |
| HPOS | off. WooCommerce, once active again, turns it on at the next wp-admin page load (`admin_init`), and the old HPOS orders are listed again. It stays off if an order was created after the wipe and before that page load, or if an active WooCommerce extension does not declare HPOS compatibility |

CI does not show it when the E2E job starts from a fresh environment. It shows up locally, when E2E runs after PHPUnit.

Step 2 works because the `wp-config.php` of the Docker image reads the prefix from the `WORDPRESS_TABLE_PREFIX`
environment variable, and the copy keeps that line. Run with wp-env 12.4.1; 10.39.0 and 11.16.0 build the file the
same way, but that was only read in their source. If step 4 shows that step 3 wiped the site, use the hook that the
wp-env README documents: define `WP_TESTS_CONFIG_FILE_PATH` in `tests/bootstrap.php`, before loading the test
library, with the path of a config file of your own that sets another `$table_prefix`. Write it as
`defined( 'WP_TESTS_CONFIG_FILE_PATH' ) || define( … )`: `scripts/run-matrix.py` defines it first, to keep the tests in its own
databases, and a second `define()` raises a warning that fails the tests that run in a process of their own.

- `<env>` does not override a variable that is already set, so
  `env WORDPRESS_TABLE_PREFIX=other_ vendor/bin/phpunit` still wins.
- Outside wp-env the line does nothing: the config written by `bin/install-wp-tests.sh` sets `wptests_` itself.
- Tables that your plugin creates on activation don't exist under the new prefix, because the test library does not
  run activation hooks. Create them in the bootstrap. (WooCommerce creates its own tables when it loads; the first
  run logs `Table 'wptests_…' doesn't exist` errors before it does.)
- Files are still shared: `wp-content/uploads` is the site's.
- With `WP_MEMORY_LIMIT` in `.wp-env.json`, the test library prints `Constant WP_MEMORY_LIMIT already defined`. The tests
  still run, but with that value as their memory limit: the library could not set its own `-1` (no limit). If a test stops
  with `Allowed memory size of … bytes exhausted`, set a larger value and run `npx wp-env start` again. Tests that load
  WooCommerce are not limited (11.4.2): its installation creates a placeholder image, and WordPress lifts the limit for that.

A site that is already wiped stays wiped after you add the prefix. Restore it once with the script in the
`wp-e2e-playwright` skill (`references/setup.md`, "Restoring the tests site before E2E"). It restores the tests site;
for a development site that was wiped from `cli`, run it with `cli` as its argument.

---

## Environment variables reference

| Variable | Default | Description |
|---|---|---|
| `WP_TESTS_DIR` | `/tmp/wordpress-tests-lib` | Path to WP test library (functions.php, bootstrap.php) |
| `WP_CORE_DIR` | `/tmp/wordpress` | Path to WordPress core installation |
| `WC_DIR` | `woocommerce` next to the plugin | Path to WooCommerce plugin |
| `RUN_MATRIX_DB_PASS` | empty | `scripts/run-matrix.py` only: the database password. The script sets `WP_TESTS_DIR`, `WP_CORE_DIR` and `WC_DIR` itself |
| `WP_PHP_BINARY` | `php` | PHP binary to use when running tests |
| `WORDPRESS_TABLE_PREFIX` | `wp_` | wp-env only: table prefix for the tests. The default is the site's own prefix; set `wptests_` |
