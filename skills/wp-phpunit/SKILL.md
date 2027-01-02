---
name: wp-phpunit
version: "1.0.0"
description: "Use when setting up, writing, or fixing PHPUnit tests for WordPress plugins: phpunit.xml configuration, bootstrap setup, WP_UnitTestCase patterns, tests for WooCommerce extensions (orders, products, payment gateways), factory classes, mock HTTP requests, test database isolation, and running the whole suite on chosen (for example the latest) WordPress and WooCommerce versions, in parallel (scripts/run-matrix.py)."
compatibility: "Targets PHPUnit 9.x (the version the WordPress core test suite requires) for WP/WooCommerce integration tests; WordPress 6.7+, WooCommerce 9.0+ (current stable: WP 7.1, WC 11.1.0; verified 2026-09-09). PHPUnit 10+ only works for pure unit tests that do not load the WP suite. Requires wp-env or a local WordPress install for integration tests."
---

# WP PHPUnit

## When to use

Use this skill when working on PHPUnit in a WordPress plugin codebase, for example:

- Setting up PHPUnit in a WordPress plugin for the first time
- Adding tests alongside new features
- Fixing broken test setup after dependency updates
- Writing WooCommerce-specific tests (orders, products, customers)
- Debugging test isolation issues (database rollback, hook cleanup)
- Checking that all tests pass on other WordPress / WooCommerce versions, such as the latest ones

## Inputs required

- Whether the plugin requires WooCommerce (affects the bootstrap file)
- PHP version and PHPUnit version constraint
- Test directory structure preference (`tests/` vs `test/` vs `tests/php/`)
- Whether wp-env is used as the local environment

## Procedure

### 0) Discover existing test setup

Before making any changes, check what already exists:

```bash
# Check for existing PHPUnit config
ls phpunit.xml phpunit.xml.dist 2>/dev/null

# Check composer.json for test dependencies
cat composer.json | grep -A5 '"require-dev"'

# Check for bootstrap file
find . -name "bootstrap.php" -path "*/tests/*" | head -5

# Check installed PHPUnit version
vendor/bin/phpunit --version 2>/dev/null
```

Look for:
- `phpunit/phpunit` in `composer.json` `require-dev`
- `yoast/wp-test-utils` or `brain/monkey` for unit tests without WordPress
- `tests/bootstrap.php`, `tests/php/bootstrap.php`, or `bin/install-wp-tests.sh`

### 1) Install PHPUnit and WordPress test utilities

For plugins **not** requiring WooCommerce:

```bash
composer require --dev phpunit/phpunit:"^9.6" yoast/phpunit-polyfills:"^4.0" yoast/wp-test-utils
```

For **WooCommerce extensions**:

```bash
composer require --dev phpunit/phpunit:"^9.6" yoast/phpunit-polyfills:"^4.0"
```

WooCommerce itself does not come from Composer (the package `woocommerce/woocommerce` stopped at 5.9.1). The bootstrap
loads the plugin: from `.wp-env.json`, or the ZIP from WordPress.org (`references/setup.md`, "WooCommerce extension").

> Note: The WordPress core test suite still targets **PHPUnit 9.x** (currently 9.6), so integration
> tests that boot WordPress must run on 9.x — do NOT use PHPUnit 10/11/12/13 for them. Upstream
> PHPUnit has reached 13, but that is irrelevant for WP-suite tests; reserve 10+ for pure unit tests
> that never load WordPress. Use `yoast/phpunit-polyfills:^4.0` for the forward-compat assertions the
> WP core suite depends on. If you consume the WP test library via the `wp-phpunit/wp-phpunit`
> Composer package, pin it to the WordPress version you test against (e.g. `^7.0`).

### 2) Install the WordPress test suite

**Option A — WP-CLI scaffold (recommended for new setups):**

```bash
wp scaffold plugin-tests {plugin-slug}
# Creates: phpunit.xml.dist, tests/bootstrap.php, bin/install-wp-tests.sh
```

**Option B — Manual install script:**

```bash
bash bin/install-wp-tests.sh wordpress_test root '' localhost latest
```

**Option C — wp-env (no separate install needed):**

`@wordpress/env` ships the WordPress test library in its containers and sets `WP_TESTS_DIR`
(`/wordpress-phpunit`) there. Don't set it yourself.

**Give PHPUnit its own table prefix first.** wp-env's `wp-tests-config.php` is a copy of the site's
`wp-config.php`: same database, same `wp_` prefix. The test library drops the core tables and reinstalls
WordPress on every run, so by default PHPUnit **wipes the site of the container it runs in**: the tests site
(the one E2E opens) from `tests-cli`, the development site from `cli`. One line in `phpunit.xml.dist` keeps
them apart:

```xml
<php>
  <env name="WORDPRESS_TABLE_PREFIX" value="wptests_"/>
</php>
```

Then run it from the plugin's directory:

```bash
npx wp-env run tests-cli --env-cwd='wp-content/plugins/my-plugin' vendor/bin/phpunit
```

If `.wp-env.json` has `"testsEnvironment": false`, there is no `tests-cli`: write `cli` instead, in the other wp-env commands
too. That environment has one site only, so without the prefix a run wipes the site you develop on.

See `references/setup.md` ("wp-env integration") for how to check that the site survived, what the two still
share, and what to do about a site that is already wiped.

### 3) Create `phpunit.xml.dist`

See `references/setup.md` for the full annotated version. Minimal working config:

```xml
<?xml version="1.0"?>
<phpunit
  bootstrap="tests/bootstrap.php"
  backupGlobals="false"
  colors="true"
  convertErrorsToExceptions="true"
  convertNoticesToExceptions="true"
  convertWarningsToExceptions="true"
>
  <testsuites>
    <testsuite name="unit">
      <directory suffix="Test.php">tests/unit</directory>
    </testsuite>
    <testsuite name="integration">
      <directory suffix="Test.php">tests/integration</directory>
    </testsuite>
  </testsuites>
  <coverage>
    <include>
      <directory suffix=".php">includes/</directory>
      <file>plugin-name.php</file>
    </include>
  </coverage>
  <php>
    <!-- wp-env only: keeps PHPUnit out of the site's tables (step 2, Option C) -->
    <env name="WORDPRESS_TABLE_PREFIX" value="wptests_"/>
  </php>
</phpunit>
```

### 4) Create `tests/bootstrap.php`

**For plain WordPress plugins:**

```php
<?php
/**
 * PHPUnit bootstrap for WordPress plugin tests.
 */

// Load Composer autoloader.
require_once dirname( __DIR__ ) . '/vendor/autoload.php';

// Load WP test functions.
$wp_tests_dir = getenv( 'WP_TESTS_DIR' ) ?: sys_get_temp_dir() . '/wordpress-tests-lib';

if ( ! file_exists( $wp_tests_dir . '/includes/functions.php' ) ) {
    echo "Could not find $wp_tests_dir/includes/functions.php\n";
    exit( 1 );
}

require_once $wp_tests_dir . '/includes/functions.php';

// Load the plugin under test.
tests_add_filter( 'muplugins_loaded', function() {
    require dirname( __DIR__ ) . '/plugin-name.php';
} );

require $wp_tests_dir . '/includes/bootstrap.php';
```

**For WooCommerce extensions:**

See `references/setup.md` for the WooCommerce bootstrap. The tests extend `WP_UnitTestCase` here too.

### 5) Write tests

See `references/wp-testcase-patterns.md` for `WP_UnitTestCase` patterns and
`references/wc-testing.md` for WooCommerce-specific patterns.

### 6) Add composer scripts and run

```json
{
  "scripts": {
    "test":             "vendor/bin/phpunit",
    "test:unit":        "vendor/bin/phpunit --testsuite=unit",
    "test:integration": "vendor/bin/phpunit --testsuite=integration",
    "test:coverage":    "vendor/bin/phpunit --coverage-html coverage"
  }
}
```

Run all tests:

```bash
composer test
# or directly:
vendor/bin/phpunit
```

### 7) Run the whole suite on chosen WordPress and WooCommerce versions

`scripts/run-matrix.py` downloads the versions you name, divides the test files over several processes, and gives each
process its own copy of WordPress, WooCommerce and the test library, and its own database. Your usual test environment and
its database are not used. Run it from the plugin's directory:

```bash
# Which versions "latest" is, and which shard runs which file. Needs no database.
python3 ~/.claude/skills/wp-phpunit/scripts/run-matrix.py --wc latest --dry-run

# The whole suite on the latest versions
RUN_MATRIX_DB_PASS='<password>' python3 ~/.claude/skills/wp-phpunit/scripts/run-matrix.py --wc latest --db-host '127.0.0.1:<port>'

# Chosen versions, and only some tests. What follows -- goes to phpunit.
RUN_MATRIX_DB_PASS='<password>' python3 ~/.claude/skills/wp-phpunit/scripts/run-matrix.py --wp 7.2 --wc 11.4.1 --db-host '127.0.0.1:<port>' -- --filter '<pattern>'
```

Keep the single quotes when you fill in a value, and write a `'` inside a value as `'\''`.

It needs Python 3.9+, `curl`, `svn`, PHP with mysqli, PHPUnit 9.3 to 9.6 from Composer, and a running MySQL or MariaDB whose user
may create databases (default: `root` with an empty password on `localhost`). It starts no database server. If there is none:

```bash
docker run -d --name '<plugin>-phpunit-db' -e MYSQL_ROOT_PASSWORD=root -p '127.0.0.1:<free port>:3306' mysql:8.0
```

It takes some seconds until the server accepts connections; until then the script stops with `could not connect to MySQL`.

- **Result**: exit 0 only when every shard passed and its process had loaded the versions asked for, from its own copy. Exit 1: a
  test failed, a process ended without a result, no test ran, a test was not run because it depends on one in another shard, or
  something else was loaded. Exit 2: nothing was run (a WordPress or
  PHP older than WooCommerce requires, a version that does not exist, no database), or the run broke off. All options:
  `run-matrix.py --help`.
- **"loaded WooCommerce X from …, not Y"**: the plugin's `tests/bootstrap.php` looks somewhere else. The script puts WooCommerce in
  `wp-content/plugins/woocommerce` of each copy and sets `WP_CORE_DIR`, `WP_TESTS_DIR` and `WC_DIR`. For a bootstrap that reads
  another variable, add for example `--env WC_PLUGIN_DIR='{wc}/woocommerce.php'`.
- **A test fails only here**: dividing changes which tests ran before it in the same process (constants, options, static properties
  that another file left behind). Run again with `--shards 1`: one process, the same versions, the files in PHPUnit's usual order.
  If it passes there, the test depends on another file; if it fails there too, suspect the version. The reverse also happens: a test
  that passes divided and fails in one process. CI, which runs the suite in one process, has the last word.
- **Looking closer**: a failed shard's full log stays under `~/.cache/wp-phpunit-matrix/runs/`. `--keep` also leaves the databases and
  the copies, and prints how to run one shard again and how to remove everything (`--clean`). After `kill -9`, `--clean` with the
  name of the directory under `runs/` removes what was left. While tests of that run still go on, it refuses and names the command
  that lists them; end them first.
- **Files that stay together**: a file with `@depends Other_Test::test_a` goes into the shard of `Other_Test`. The script does not see
  such a line in a trait or a parent class beforehand. PHPUnit then leaves the test out and still ends with 0; the script fails the
  run and asks for `--shards 1`.
- **The totals differ from a plain run**: a test file that loads another test file with `require` makes PHPUnit run the other one's
  tests in both shards.
- **Not isolated**: the plugin's own files. Tests that write into the plugin's directory can disturb each other.
- `WP_TESTS_CONFIG_FILE_PATH`, `ABSPATH` and `DB_*` in `<const>` elements of the configuration are left out, with a note. A
  bootstrap that defines `ABSPATH`, `DB_NAME`, `DB_USER`, `DB_PASSWORD` or `DB_HOST` itself is stopped before the library connects. A
  configuration with its own `printerClass` may end in `no result line`, because the script reads the result that PHPUnit prints.
- It does not work inside the wp-env containers. Logs and coverage reports of the configuration are not written.

## Verification

- Run `vendor/bin/phpunit --version` to confirm the correct version is installed.
- Run `composer test` and confirm all tests pass (or the expected tests fail for the right reasons).
- Check that database changes from one test do not bleed into the next (use `WP_UnitTestCase`, which wraps each test in a transaction).
- After adding WooCommerce tests, verify `WC()` returns a valid instance in the bootstrap.

## Failure modes / debugging

- **"Cannot redeclare wp_..."** — multiple bootstrap loads; ensure `bootstrap.php` is only required once and that the install script is not re-run mid-test.
- **"Class WC_... not found"** — WooCommerce is not loaded in bootstrap; check load order in `tests/bootstrap.php` and that WooCommerce is activated before the plugin.
- **"Class "WC_Unit_Test_Case" not found"**, or `WC_Helper_Order` and the like — they are in WooCommerce core's own test suite, not in the plugin ZIP. Use `WP_UnitTestCase` and the CRUD classes (`references/wc-testing.md`).
- **The wp-env site is blank, or E2E fails, after a PHPUnit run** — PHPUnit reinstalled WordPress over the site. Set `WORDPRESS_TABLE_PREFIX` (step 2, Option C), then restore the site once with the script in the `wp-e2e-playwright` skill, `references/setup.md`, "Restoring the tests site before E2E" (for the development site, pass it `cli`).
- **Tests affecting each other** — use `setUp()/tearDown()` with `$this->factory` for isolated data; avoid `static` state or global option mutations without cleanup.
- **Slow integration tests** — separate unit tests (no WP loaded, use Brain\Monkey or plain PHPUnit mocks) and integration tests (full WP + WooCommerce).
- **"Table wp_woocommerce_* does not exist"** — WooCommerce tables not installed; call `WC_Install::create_tables()` in bootstrap or ensure WooCommerce setup runs before tests.
- **PHPUnit 10/11 compatibility** — `@expectedException` annotation removed; replace with `$this->expectException( Foo::class )` method call.

## Escalation

- If the test environment requires a specific database or WP install not present in the repo, ask the user for `WP_TESTS_DIR` and database credentials before proceeding.
- If adding Composer dependencies significantly increases install time, confirm with the user first.
- If WooCommerce Subscriptions or other premium plugins are required for tests, ask whether stubs or a local copy are available.
