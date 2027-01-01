# WooCommerce Testing Patterns

Patterns for writing PHPUnit tests for WooCommerce extensions with `WP_UnitTestCase` and WooCommerce's own CRUD classes.

---

## Base class: `WP_UnitTestCase`

Once the bootstrap has loaded WooCommerce (`setup.md`, "WooCommerce extension"), `WP_UnitTestCase` is all a test needs.

Don't extend `WC_Unit_Test_Case` or call `WC_Helper_Order`, `WC_Helper_Product` and the like. They belong to WooCommerce
core's own test suite (`plugins/woocommerce/tests/legacy/` in its GitHub repository). The plugin ZIP from WordPress.org
does not contain them, and the Composer package `woocommerce/woocommerce` stopped at 5.9.1, so a test that uses them
fails with `Class "WC_Unit_Test_Case" not found`.

---

## Creating test data

Keep the objects most tests need in one helper of your own, for example `tests/helpers/class-my-plugin-fixtures.php`:

```php
<?php
class My_Plugin_Fixtures {

    public static function product( array $props = [] ): WC_Product_Simple {
        $product = new WC_Product_Simple();
        $product->set_props( array_merge(
            [
                'name'          => 'Test product',
                'regular_price' => '10',
            ],
            $props
        ) );
        $product->save();

        return $product;
    }

    public static function order( int $customer_id = 0 ): WC_Order {
        $order = wc_create_order( [ 'customer_id' => $customer_id ] );
        $order->add_product( self::product(), 2 );
        $order->calculate_totals();

        return $order;
    }

    public static function customer( array $props = [] ): WC_Customer {
        $name     = uniqid( 'customer' );
        $customer = new WC_Customer();
        $customer->set_props( array_merge(
            [
                'username'        => $name,
                'password'        => 'password',
                'email'           => $name . '@example.com',
                'billing_country' => 'JP',
            ],
            $props
        ) );
        $customer->save();

        return $customer;
    }
}
```

Load it at the end of `tests/bootstrap.php`:

```php
require_once __DIR__ . '/helpers/class-my-plugin-fixtures.php';
```

There is nothing to delete afterwards: `WP_UnitTestCase` rolls the database back after each test, WooCommerce's own tables
included. What WooCommerce keeps in memory stays. `WC()->session`, `WC()->customer` and `WC()->cart` are ready to use, but
notices and cart items are still there in the next test: call `wc_clear_notices()` and `WC()->cart->empty_cart()` in
`setUp()` of the tests that depend on them.

### Products

```php
<?php
class My_Plugin_Product_Test extends WP_UnitTestCase {

    public function test_simple_product(): void {
        $product = My_Plugin_Fixtures::product( [
            'regular_price' => '19.99',
            'sale_price'    => '14.99',
            'sku'           => 'TEST-SKU-001',
        ] );

        $this->assertSame( 'simple', $product->get_type() );
        $this->assertSame( '14.99', $product->get_price() );
        $this->assertSame( $product->get_id(), wc_get_product_id_by_sku( 'TEST-SKU-001' ) );
    }

    public function test_variable_product(): void {
        $attribute = new WC_Product_Attribute();
        $attribute->set_name( 'Size' );
        $attribute->set_options( [ 'S', 'M' ] );
        $attribute->set_variation( true );

        $variable = new WC_Product_Variable();
        $variable->set_name( 'Test variable product' );
        $variable->set_attributes( [ $attribute ] );
        $variable->save();

        $variation = new WC_Product_Variation();
        $variation->set_parent_id( $variable->get_id() );
        $variation->set_attributes( [ 'size' => 'S' ] );
        $variation->set_regular_price( '10' );
        $variation->save();

        WC_Product_Variable::sync( $variable->get_id() );

        $variable = wc_get_product( $variable->get_id() );
        $this->assertSame( [ $variation->get_id() ], $variable->get_children() );
        $this->assertSame( '10.00', $variable->get_variation_price() );
    }
}
```

### Orders

```php
<?php
class My_Plugin_Order_Test extends WP_UnitTestCase {

    public function test_order_for_a_guest(): void {
        $order = My_Plugin_Fixtures::order();

        $this->assertSame( 'pending', $order->get_status() );
        $this->assertSame( '20.00', $order->get_total() );

        $items = $order->get_items();
        $this->assertCount( 1, $items );
        $this->assertInstanceOf( WC_Order_Item_Product::class, reset( $items ) );
    }

    public function test_order_for_a_customer(): void {
        $customer = My_Plugin_Fixtures::customer();
        $order    = My_Plugin_Fixtures::order( $customer->get_id() );

        $this->assertSame( $customer->get_id(), $order->get_customer_id() );
    }
}
```

These tests run with HPOS off: WooCommerce turns it on at `admin_init`, which they never reach. (`_handleAjax()` of
`WP_Ajax_UnitTestCase` does fire `admin_init`, so HPOS can come on in the middle of such a test.) To run them on HPOS, set
the option in the bootstrap, in the `muplugins_loaded` callback, before WooCommerce is loaded:

```php
update_option( 'woocommerce_custom_orders_table_enabled', 'yes' );
```

Run them both ways if your plugin reads or writes order data: with HPOS off, a leftover `get_post_meta()` on an order
still works, so the tests pass.

### Customers

```php
public function test_customer(): void {
    $id = My_Plugin_Fixtures::customer( [ 'first_name' => 'Hanako' ] )->get_id();

    // Load it again to confirm persistence.
    $customer = new WC_Customer( $id );
    $this->assertSame( 'Hanako', $customer->get_first_name() );
    $this->assertSame( 'JP', $customer->get_billing_country() );
}
```

---

## Testing payment gateways

### Basic gateway class test

```php
<?php
class My_Gateway_Test extends WP_UnitTestCase {

    private My_Payment_Gateway $gateway;

    protected function setUp(): void {
        parent::setUp();
        // Ensure WooCommerce payment gateways are initialized.
        WC()->payment_gateways()->init();
        $this->gateway = new My_Payment_Gateway();
    }

    public function test_gateway_id(): void {
        $this->assertSame( 'my_gateway', $this->gateway->id );
    }

    public function test_gateway_is_available(): void {
        $this->gateway->enabled = 'yes';
        $this->assertTrue( $this->gateway->is_available() );
    }

    public function test_gateway_disabled(): void {
        $this->gateway->enabled = 'no';
        $this->assertFalse( $this->gateway->is_available() );
    }

    public function test_process_payment_returns_success(): void {
        $order  = My_Plugin_Fixtures::order();
        $result = $this->gateway->process_payment( $order->get_id() );

        $this->assertIsArray( $result );
        $this->assertSame( 'success', $result['result'] );
        $this->assertArrayHasKey( 'redirect', $result );
    }

    public function test_process_payment_on_invalid_order_returns_failure(): void {
        $result = $this->gateway->process_payment( 999999 );

        $this->assertIsArray( $result );
        $this->assertSame( 'failure', $result['result'] );
    }
}
```

### Mocking gateway API calls

Use the `pre_http_request` filter (see `wp-testcase-patterns.md`) to intercept calls
to the payment API:

```php
protected function setUp(): void {
    parent::setUp();
    add_filter( 'pre_http_request', [ $this, 'mock_payment_api' ], 10, 3 );
}

public function mock_payment_api( $preempt, array $args, string $url ) {
    if ( str_contains( $url, 'api.mypayment.com/charges' ) ) {
        return [
            'response' => [ 'code' => 200, 'message' => 'OK' ],
            'body'     => wp_json_encode( [
                'id'     => 'ch_test_123',
                'status' => 'succeeded',
                'amount' => 1000,
            ] ),
            'headers'  => [ 'content-type' => 'application/json' ],
        ];
    }
    return $preempt;
}
```

---

## Testing WooCommerce hooks

### `woocommerce_payment_complete`

```php
public function test_payment_complete_triggers_fulfillment(): void {
    $order   = My_Plugin_Fixtures::order();
    $fired   = false;

    add_action( 'woocommerce_payment_complete', function( $order_id ) use ( &$fired ) {
        $fired = true;
    } );

    $order->payment_complete();

    $this->assertTrue( $fired );
    $this->assertSame( 'processing', $order->get_status() );
}
```

### `woocommerce_order_status_changed`

```php
public function test_order_status_change_hook(): void {
    $order       = My_Plugin_Fixtures::order();
    $from_status = null;
    $to_status   = null;

    add_action(
        'woocommerce_order_status_changed',
        function( $order_id, $from, $to ) use ( &$from_status, &$to_status ) {
            $from_status = $from;
            $to_status   = $to;
        },
        10,
        3
    );

    $order->update_status( 'completed' );

    $this->assertSame( 'pending', $from_status );
    $this->assertSame( 'completed', $to_status );
}
```

### `woocommerce_checkout_order_created`

```php
public function test_plugin_reacts_to_new_order(): void {
    $order = My_Plugin_Fixtures::order();

    // Simulate checkout firing the hook.
    do_action( 'woocommerce_checkout_order_created', $order );

    // Read order meta through the order. get_post_meta() finds nothing when HPOS is on.
    $loaded = wc_get_order( $order->get_id() );
    $this->assertSame( '1', $loaded->get_meta( '_my_plugin_processed' ) );
}
```

---

## Testing product meta and custom order meta

### Custom product meta

```php
public function test_save_and_read_product_meta(): void {
    $product = My_Plugin_Fixtures::product();

    $product->update_meta_data( '_my_plugin_data', 'test_value' );
    $product->save();

    // Re-load product to confirm persistence.
    $loaded = wc_get_product( $product->get_id() );
    $meta   = $loaded->get_meta( '_my_plugin_data' );

    $this->assertSame( 'test_value', $meta );
}
```

### Custom order meta

```php
public function test_order_meta_stored_after_payment(): void {
    $order = My_Plugin_Fixtures::order();

    // Simulate the gateway storing a transaction ID.
    $order->update_meta_data( '_my_gateway_transaction_id', 'txn_abc123' );
    $order->save();

    $loaded = wc_get_order( $order->get_id() );
    $this->assertSame( 'txn_abc123', $loaded->get_meta( '_my_gateway_transaction_id' ) );
}
```

---

## Database assertions

Sometimes you need to confirm data was written directly to WooCommerce tables.

```php
public function test_order_item_meta_in_database(): void {
    global $wpdb;

    $order = My_Plugin_Fixtures::order();
    $items = $order->get_items();
    $item  = reset( $items );

    // Assert the order item exists in wp_woocommerce_order_items.
    $row = $wpdb->get_row( $wpdb->prepare(
        "SELECT * FROM {$wpdb->prefix}woocommerce_order_items WHERE order_item_id = %d",
        $item->get_id()
    ) );

    $this->assertNotNull( $row );
    $this->assertSame( (string) $order->get_id(), (string) $row->order_id );
}
```

---

## WooCommerce Subscriptions (WCS)

WCS is not in the bootstrap above. When you have a copy, load its main file there, after WooCommerce. Its ZIP has no
test helpers either (there is no `WCS_Helper_Subscription` in it), so use its public functions:

```php
private function create_subscription(): WC_Subscription {
    if ( ! class_exists( 'WC_Subscriptions' ) ) {
        $this->markTestSkipped( 'WooCommerce Subscriptions not available.' );
    }

    $subscription = wcs_create_subscription( [
        'customer_id'      => My_Plugin_Fixtures::customer()->get_id(), // Required: a guest can't have one.
        'billing_period'   => 'month',
        'billing_interval' => 1,
    ] );
    $this->assertNotWPError( $subscription );

    $subscription->add_product( My_Plugin_Fixtures::product() );
    $subscription->calculate_totals();

    return $subscription;
}

public function test_subscription_created(): void {
    $this->assertSame( 'pending', $this->create_subscription()->get_status() );
}

public function test_renewal_order_created(): void {
    $subscription  = $this->create_subscription();
    $renewal_order = wcs_create_renewal_order( $subscription );

    $this->assertInstanceOf( WC_Order::class, $renewal_order );
    $this->assertSame(
        $subscription->get_id(),
        (int) $renewal_order->get_meta( '_subscription_renewal' )
    );
}
```

Use `$this->markTestSkipped()` to gracefully skip WCS tests when the plugin is absent,
rather than failing with a fatal error.

---

## Setting up the WooCommerce test environment

The bootstrap in `setup.md` needs the WordPress test library and WooCommerce:

```bash
export WP_TESTS_DIR=/tmp/wordpress-tests-lib
export WC_DIR=/path/to/woocommerce          # not needed when WooCommerce is next to your plugin in wp-content/plugins
```

For wp-env, run inside the container. `WP_TESTS_DIR` is already set there, and a WooCommerce from `.wp-env.json` is next to
your plugin. Set `WORDPRESS_TABLE_PREFIX` in `phpunit.xml.dist` first, or the run wipes the site (`setup.md`, "wp-env
integration"):

```bash
npx wp-env run tests-cli --env-cwd='wp-content/plugins/my-wc-plugin' vendor/bin/phpunit
```

---

## Common assertion helpers

```php
public function test_common_assertions(): void {
    $order   = My_Plugin_Fixtures::order();
    $product = My_Plugin_Fixtures::product( [ 'regular_price' => '9.99' ] );

    // An order is in a specific status.
    $this->assertSame( 'pending', $order->get_status() );

    // An order has a specific number of line items.
    $this->assertCount( 1, $order->get_items() );

    // A product's price.
    $this->assertSame( '9.99', $product->get_price() );

    // A notice was added. Notices are kept in the session, so clear them first.
    wc_clear_notices();
    wc_add_notice( 'Card declined.', 'error' );
    $this->assertSame( 1, wc_notice_count( 'error' ) );
}
```
