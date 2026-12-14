#!/usr/bin/env bash
# Scenario tests for pii-inventory.php against a fake $wpdb and stubbed WordPress / WP-CLI
# (plain php, no WordPress, no network).
# Usage: bash test-inventory.sh [path/to/pii-inventory.php]
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/pii-inventory.php}"
W="$(mktemp -d)"
trap 'chmod -R u+w "$W" 2>/dev/null; rm -rf "$W"' EXIT
PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the
# writer with SIGPIPE, and a match reads as none (a check for an absent line would pass).
has() { if grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
hasnt() { if grep -qF -- "$2" <<<"$OUT"; then bad "$1 (unexpected: $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; else ok "$1"; fi }

mkdir -p "$W/uploads"
cat >"$W/harness.php" <<'PHP'
<?php
// argv: pii-inventory.php, uploads dir, then the script's own arguments.
$script = $argv[1];
$GLOBALS['uploads'] = $argv[2];
$args = array_slice( $argv, 3 );

class WP_CLI {
	public static function log( $m ) { echo "LOG $m\n"; }
	public static function warning( $m ) { echo "WARN $m\n"; }
	public static function success( $m ) { echo "SUCCESS $m\n"; }
	public static function error( $m ) { echo "ERROR $m\n"; exit( 1 ); }
}
function wp_get_environment_type() { return 'local'; }
function home_url() { return 'http://localhost:8881'; }
function get_users( $a ) {
	if ( isset( $a['fields'] ) && 'ID' === $a['fields'] ) {
		return array( '1' );
	}
	if ( isset( $a['fields'] ) ) {
		return array( (object) array( 'ID' => 1 ), (object) array( 'ID' => 5 ) );
	}
	return array( (object) array( 'user_email' => 'Owner@Shop.example.jp' ) );
}
function get_userdata( $id ) { return (object) array( 'roles' => 1 === (int) $id ? array( 'administrator' ) : array( 'customer' ) ); }
function get_option( $name, $default = '' ) { return 'active_plugins' === $name ? array( 'woocommerce/woocommerce.php' ) : ( 'admin_email' === $name ? 'info@shop.example.jp' : $default ); }
function wp_json_encode( $v ) { return json_encode( $v ); }
function wp_upload_dir() { return array( 'basedir' => $GLOBALS['uploads'] ); }
function is_email( $s ) { return false !== filter_var( $s, FILTER_VALIDATE_EMAIL ); }

class Fake_Wpdb {
	public $prefix = 'wp_', $users = 'wp_users', $usermeta = 'wp_usermeta', $posts = 'wp_posts', $postmeta = 'wp_postmeta';
	public $comments = 'wp_comments', $commentmeta = 'wp_commentmeta', $options = 'wp_options';
	public function get_col( $sql ) {
		return 'SHOW TABLES' === $sql ? array( 'wp_users', 'wp_wc_orders_meta', 'wp_woocommerce_order_itemmeta' ) : array();
	}
	public function get_var( $sql ) { return false !== strpos( $sql, "comment_approved = '1'" ) ? '3' : '1'; }
	public function get_results( $sql ) {
		if ( false !== strpos( $sql, 'woocommerce_order_itemmeta' ) ) {
			return array( (object) array( 'meta_key' => '_qty', 'c' => 9 ), (object) array( 'meta_key' => 'method_id', 'c' => 3 ), (object) array( 'meta_key' => 'お名前入れ', 'c' => 2 ) );
		}
		if ( false !== strpos( $sql, 'commentmeta' ) ) {
			return array( (object) array( 'meta_key' => 'rating', 'c' => 3 ), (object) array( 'meta_key' => 'spamcheck_submitted', 'c' => 1 ) );
		}
		if ( false !== strpos( $sql, 'post_type' ) && false !== strpos( $sql, 'GROUP BY post_type' ) ) {
			return array( (object) array( 'post_type' => 'product', 'c' => 4 ) );
		}
		return array();
	}
}
$wpdb = new Fake_Wpdb();
require $script;
PHP

run() { OUT="$(php -d display_errors=stdout -d error_reporting=E_ALL "$W/harness.php" "$SCRIPT" "$W/uploads" "$@" 2>&1)"; RC=$?; }

echo "pii-inventory.php"

run
if [ "$RC" -eq 0 ]; then ok "a run exits 0"; else bad "a run exits 0 (exit $RC)"; printf '%s\n' "$OUT" | tail -5 | sed 's/^/         | /'; fi
hasnt "no PHP warning or error" "Warning:"
hasnt "no PHP fatal error" "Fatal error"
has "order item meta: a customer-facing key is listed" "要確認: お名前入れ(2)"
hasnt "order item meta: WooCommerce's own keys are not" "method_id("
has "comments: approved and not approved are counted" "3 approved (bodies kept"
has "comment meta: a plugin's key is listed, the review rating is not" "comment meta 要確認: spamcheck_submitted(1)"

run "write-allow=$W/allow.txt"
has "write-allow= writes the staff and site addresses" "wrote 2 allowlisted address(es)"
if grep -qx 'owner@shop.example.jp' "$W/allow.txt" 2>/dev/null; then ok "the file holds the staff address"; else bad "the file holds the staff address"; fi

mkdir -p "$W/ro"
printf '# stale\nformer.staff@freemail.example-isp.com\n' >"$W/ro/allow.txt"
chmod 444 "$W/ro/allow.txt"
chmod 555 "$W/ro"
run "write-allow=$W/ro/allow.txt"
if [ "$RC" -ne 0 ]; then ok "an allowlist that cannot be written fails the run"; else bad "an allowlist that cannot be written fails the run (exit 0)"; fi
has "and says the older copy must not be used" "Cannot write the allowlist"
hasnt "and does not claim it was written" "== wrote"

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
