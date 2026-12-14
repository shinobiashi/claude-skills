#!/usr/bin/env bash
# Scenario tests for generate.py on throwaway plugin folders (no network, no WordPress).
# Usage: bash test-generate.sh [path/to/generate.py]
# The generated files are syntax-checked with php -l when php is on PATH.
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/generate.py}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
# run ARGS...: the output in $OUT, the exit status in $RC.
run() { OUT="$(python3 -I "$SCRIPT" "$@" 2>&1)"; RC=$?; }
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the
# writer with SIGPIPE, and a match reads as none (a check for an absent line would pass).
has() { if grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
contains() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (not in $2: $3)"; fi }
lacks() { if grep -qF -- "$3" "$2"; then bad "$1 (found in $2: $3)"; else ok "$1"; fi }

# plugin DIR MAIN CALL: a plugin folder whose main file creates the client with CALL.
plugin() {
	mkdir -p "$1"
	printf '<?php\n/**\n * Plugin Name: Fixture\n * Version: 1.0.0\n */\n\nadd_action(\n\t"init",\n\tfunction () {\n\t\t%s\n\t}\n);\n' "$3" >"$1/$2"
}

echo "generate.py"

# A plugin that passes null as the product ID (like jp4wc-pro) ---------------------------------

P="$W/my-plugin"
plugin "$P" my-plugin.php "new WC_AM_Client_2_12_2( __FILE__, null, 188, '1.0.0', 'plugin', 'https://shop.example.com/', 'My Plugin', 'my-plugin' );"

run --plugin-dir "$P" --out "$W/out/a.php"
status "null product ID without --product-id is refused" 2
has "the error asks for --product-id" "pass --product-id"

run --plugin-dir "$P" --product-id 188 --out "$W/out/a.php"
status "--product-id equal to the client's parent ID (a variable product) is refused" 2
has "the error asks for the variation ID" "Pass the variation ID of the internal order"
has "the error quotes the API Manager's error as its source writes it" "refused with \"No licensing resources exist\""
if [ -e "$W/out/a.php" ]; then bad "nothing is written for the parent ID"; else ok "nothing is written for the parent ID"; fi
has "the error names the way out for a product that became simple" "or --allow-parent-id"

run --plugin-dir "$P" --product-id 188 --allow-parent-id --out "$W/out/simple.php"
status "--allow-parent-id accepts the parent ID (a variable product that became simple)" 0
contains "--allow-parent-id: the product ID is the parent ID" "$W/out/simple.php" "'product_id'            => 188,"

run --plugin-dir "$P" --product-id 190 --out "$W/out/a.php"
status "null product ID with --product-id writes the file" 0
has "the summary names the parent ID" "the client's parent product ID is 188"
has "the summary names the client" "client       : WC_AM_Client_2_12_2 in my-plugin.php"
contains "plugin file is folder/main file" "$W/out/a.php" "'plugin_file'           => 'my-plugin/my-plugin.php',"
contains "product ID is the one passed" "$W/out/a.php" "'product_id'            => 190,"
contains "the client gets no product ID" "$W/out/a.php" "'client_has_product_id' => false,"
contains "API URL comes from the call" "$W/out/a.php" "'api_url'               => 'https://shop.example.com/',"
contains "key constant comes from the API host" "$W/out/a.php" "'key_constant'          => 'SHOP_EXAMPLE_INTERNAL_API_KEY',"
contains "title comes from the call" "$W/out/a.php" "'title'                 => 'My Plugin',"
contains "the usage line names the constant" "$W/out/a.php" "define( 'SHOP_EXAMPLE_INTERNAL_API_KEY',"
contains "the class name carries the template version" "$W/out/a.php" "class AW_WC_AM_Internal_License_1_2_2 {"
contains "@package is the slug" "$W/out/a.php" "@package my-plugin"
lacks "no placeholder is left" "$W/out/a.php" "{{"
if command -v php >/dev/null 2>&1; then
	has "php -l passes" "php -l: ok"
else
	echo "  skip - php -l (no php)"
fi

run --plugin-dir "$P" --product-id 190 --out "$W/out/a.php" --check
status "--check on the same settings matches" 0
has "--check reports OK" "OK: $W/out/a.php matches"

printf '// edited\n' >>"$W/out/a.php"
run --plugin-dir "$P" --product-id 190 --out "$W/out/a.php" --check
status "--check on an edited file fails" 1
has "--check shows the diff" "-// edited"

run --plugin-dir "$P" --product-id 190 --out "$W/out/missing.php" --check
status "--check on a missing file fails" 1

run --plugin-dir "$P" --product-id 190 --out "$W/out/b.php" --slug other-folder --key-constant MY_KEY
status "--slug and --key-constant override the defaults" 0
contains "--slug changes the plugin file" "$W/out/b.php" "'plugin_file'           => 'other-folder/my-plugin.php',"
contains "--key-constant is used" "$W/out/b.php" "'key_constant'          => 'MY_KEY',"

run --plugin-dir "$P" --product-id 190 --out "$W/out/v.php" --verify-mock "$W/out/0-mock.php"
status "--verify-mock writes the mock as well" 0
has "the mock is reported" "WROTE MOCK: $W/out/0-mock.php"
contains "the mock answers for the API host" "$W/out/0-mock.php" "'shop.example.com' !== wp_parse_url( \$url, PHP_URL_HOST )"
contains "the mock defines the same constant" "$W/out/0-mock.php" "define( 'SHOP_EXAMPLE_INTERNAL_API_KEY', get_option( 'wcam_mock_alt_key' ) ? WCAM_MOCK_ALT_KEY : WCAM_MOCK_KEY );"
contains "the mu-plugin does nothing on multisite" "$W/out/a.php" "if ( is_multisite() || '' === \$this->api_key()"
contains "the mock's update names the plugin file" "$W/out/0-mock.php" "'plugin'         => 'my-plugin/my-plugin.php',"
contains "the mock's package carries the product ID" "$W/out/0-mock.php" "am_download_file=190&verify=1"
lacks "no placeholder is left in the mock" "$W/out/0-mock.php" "{{"
if command -v php >/dev/null 2>&1; then
	if php -l "$W/out/0-mock.php" >/dev/null 2>&1; then ok "the mock passes php -l"; else bad "the mock passes php -l"; fi
fi

run --plugin-dir "$P" --product-id 190 --out "$W/out/v.php" --check --key-file "$W/site/key.php"
status "--key-file writes the key file next to --check" 0
has "the key file is reported" "WROTE KEY FILE: $W/site/key.php"
contains "the key file defines the constant, left empty" "$W/site/key.php" "define( 'SHOP_EXAMPLE_INTERNAL_API_KEY', '' );"
contains "the key file does not redefine a constant from wp-config.php" "$W/site/key.php" "if ( ! defined( 'SHOP_EXAMPLE_INTERNAL_API_KEY' ) ) {"
contains "the key file names the mu-plugin it serves" "$W/site/key.php" "Defines SHOP_EXAMPLE_INTERNAL_API_KEY for v.php"
contains "the key file is a mu-plugin of its own" "$W/site/key.php" "Plugin Name: My Plugin internal license key"
contains "the key file names the store" "$W/site/key.php" "internal account on shop.example.com"
lacks "no placeholder is left in the key file" "$W/site/key.php" "{{"
if command -v php >/dev/null 2>&1; then
	if php -l "$W/site/key.php" >/dev/null 2>&1; then ok "the key file passes php -l"; else bad "the key file passes php -l"; fi
	# Load the key file as WordPress would, with a constant already defined (as in wp-config.php) or not.
	keyrun() { OUT="$(php -d display_errors=1 -d error_reporting=-1 -r 'define("ABSPATH", "/"); if ($argv[2] !== "") { define("SHOP_EXAMPLE_INTERNAL_API_KEY", $argv[2]); } include $argv[1]; var_export(SHOP_EXAMPLE_INTERNAL_API_KEY);' "$W/site/key.php" "$1" 2>&1)"; }
	keyrun ""
	if [ "$OUT" = "''" ]; then ok "the empty key file defines an empty key"; else bad "the empty key file defines an empty key (got: $OUT)"; fi
	keyrun "from-wp-config"
	if [ "$OUT" = "'from-wp-config'" ]; then ok "a constant from wp-config.php wins, with no warning"; else bad "a constant from wp-config.php wins, with no warning (got: $OUT)"; fi
fi

sed -i.bak "s/'SHOP_EXAMPLE_INTERNAL_API_KEY', ''/'SHOP_EXAMPLE_INTERNAL_API_KEY', 'pasted-key'/" "$W/site/key.php" && rm -f "$W/site/key.php.bak"
run --plugin-dir "$P" --product-id 190 --out "$W/out/v.php" --key-file "$W/site/key.php"
status "an existing key file is refused" 2
has "the error says why" "it may hold a key, so it is never overwritten"
contains "the pasted key is kept" "$W/site/key.php" "'pasted-key'"

run --plugin-dir "$P" --product-id 190 --out "$W/out/v.php" --key-file "$P/tools/key.php"
status "a key file inside --plugin-dir is refused" 2
has "the error names the repository" "is inside --plugin-dir"
if [ -e "$P/tools/key.php" ]; then bad "nothing is written inside --plugin-dir"; else ok "nothing is written inside --plugin-dir"; fi

run --plugin-dir "$P" --product-id 190 --out "$W/out/c.php" --key-constant my_key
status "a lower-case key constant is refused" 2

run --plugin-dir "$P" --product-id 0 --out "$W/out/c.php"
status "product ID 0 is refused" 2

# A plugin that passes its product ID ------------------------------------------------------------

P="$W/numbered"
plugin "$P" numbered.php 'new WC_AM_Client_2_11_0( __FILE__, 1234, null, "2.0.0", "plugin", "https://www.store.example.jp/", "Numbered", "numbered" );'

run --plugin-dir "$P" --out "$W/out/n.php"
status "an integer product ID needs no --product-id" 0
contains "the client gets the product ID" "$W/out/n.php" "'client_has_product_id' => true,"
contains "the product ID comes from the call" "$W/out/n.php" "'product_id'            => 1234,"
contains "www. is dropped from the key constant" "$W/out/n.php" "'key_constant'          => 'STORE_EXAMPLE_INTERNAL_API_KEY',"

run --plugin-dir "$P" --product-id 99 --out "$W/out/n.php"
status "a --product-id different from the call is refused" 2
has "the error names both IDs" "differs from the ID the plugin passes to the client (1234)"

# Custom menu ------------------------------------------------------------------------------------

P="$W/menu-slug"
plugin "$P" menu-slug.php "new WC_AM_Client_2_12_2( __FILE__, 7, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'Menu', 'menu', array( 'menu_type' => 'add_submenu_page', 'parent_slug' => 'woocommerce', 'menu_slug' => 'menu-license' ) );"
run --plugin-dir "$P" --out "$W/out/m.php"
status "a custom menu with menu_slug is read" 0
contains "the settings page is the custom slug" "$W/out/m.php" "'settings_page'         => 'menu-license',"

P="$W/menu-noslug"
plugin "$P" menu-noslug.php "new WC_AM_Client_2_12_2( __FILE__, 7, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'Menu', 'menu', \$menu );"
run --plugin-dir "$P" --out "$W/out/m2.php"
status "a custom menu without a readable menu_slug is refused" 2
has "the error asks for --settings-page" "pass --settings-page"
run --plugin-dir "$P" --out "$W/out/m2.php" --settings-page my-license
status "--settings-page fills it in" 0
contains "the settings page is the one passed" "$W/out/m2.php" "'settings_page'         => 'my-license',"

P="$W/menu-empty"
plugin "$P" menu-empty.php "new WC_AM_Client_2_12_2( __FILE__, 7, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'Menu', 'menu', array(), false );"
run --plugin-dir "$P" --out "$W/out/m3.php"
status "an empty custom menu keeps the client default" 0
contains "the settings page is left to the client default" "$W/out/m3.php" "'settings_page'         => '',"

# Refused inputs ---------------------------------------------------------------------------------

P="$W/theme"
plugin "$P" theme.php "new WC_AM_Client_2_12_2( __FILE__, 7, null, '1.0.0', 'theme', 'https://shop.example.com/', 'Theme', 'theme' );"
run --plugin-dir "$P" --out "$W/out/t.php"
status "a theme is refused" 2

P="$W/http"
plugin "$P" http.php "new WC_AM_Client_2_12_2( __FILE__, 7, null, '1.0.0', 'plugin', 'http://shop.example.com/', 'Http', 'http' );"
run --plugin-dir "$P" --out "$W/out/h.php"
status "an http API URL is refused" 2

P="$W/const-url"
plugin "$P" const-url.php "new WC_AM_Client_2_12_2( __FILE__, 7, null, MY_VERSION, 'plugin', MY_API_URL, 'Const', 'const' );"
run --plugin-dir "$P" --out "$W/out/k.php"
status "an API URL that is not a literal is refused" 2
has "the error asks for --api-url" "pass --api-url"
run --plugin-dir "$P" --out "$W/out/k.php" --api-url https://shop.example.com/
status "--api-url fills it in" 0

P="$W/quote"
plugin "$P" quote.php "new WC_AM_Client_2_12_2( __FILE__, 7, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'Bob\\'s Plugin', 'quote' );"
run --plugin-dir "$P" --out "$W/out/q.php"
status "a title with a quote is refused" 2
run --plugin-dir "$P" --out "$W/out/q.php" --title "Bobs Plugin"
status "--title replaces it" 0

P="$W/two-mains"
plugin "$P" one.php "new WC_AM_Client_2_12_2( __FILE__, 7, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'Two', 'two' );"
plugin "$P" two.php "// nothing"
run --plugin-dir "$P" --out "$W/out/2.php"
status "two main files are refused" 2
has "the error asks for --main-file" "pass --main-file"
run --plugin-dir "$P" --main-file one.php --out "$W/out/2.php"
status "--main-file picks one" 0

P="$W/no-client"
plugin "$P" no-client.php "// nothing"
run --plugin-dir "$P" --product-id 1 --out "$W/out/x.php"
status "a plugin without the client is refused" 2

# Null product ID with the client created outside __FILE__ of the main file ----------------------

P="$W/null-sub"
plugin "$P" null-sub.php "require __DIR__ . '/includes/license.php';"
mkdir -p "$P/includes"
printf '<?php\nnew WC_AM_Client_2_12_2( __FILE__, null, 188, "1.0.0", "plugin", "https://shop.example.com/", "Sub", "sub" );\n' >"$P/includes/license.php"
run --plugin-dir "$P" --product-id 190 --out "$W/out/ns.php"
status "null product ID with the client in an included file is refused" 2
has "the error names the file" "creates the client with __FILE__ in includes/license.php"

P="$W/null-const"
plugin "$P" null-const.php "new WC_AM_Client_2_12_2( MY_MAIN_FILE, null, 188, '1.0.0', 'plugin', 'https://shop.example.com/', 'Const', 'const' );"
run --plugin-dir "$P" --product-id 190 --out "$W/out/nc.php"
status "null product ID with a constant instead of __FILE__ is refused" 2
has "the error names the argument" "creates the client with MY_MAIN_FILE in null-const.php"

# The client created in another file -------------------------------------------------------------

P="$W/elsewhere"
plugin "$P" elsewhere.php "require __DIR__ . '/includes/license.php';"
mkdir -p "$P/includes"
printf '<?php\nnew WC_AM_Client_2_12_2( MAIN_FILE, 55, null, "1.0.0", "plugin", "https://shop.example.com/", "Elsewhere", "elsewhere" );\n' >"$P/includes/license.php"
run --plugin-dir "$P" --out "$W/out/e.php"
status "the client call is found in an included file" 0
has "the summary names that file" "in includes/license.php"

# How the client's parent ID is written -----------------------------------------------------------

P="$W/quoted-parent"
plugin "$P" quoted-parent.php "new WC_AM_Client_2_12_2( __FILE__, null, '188', '1.0.0', 'plugin', 'https://shop.example.com/', 'Quoted', 'quoted-parent' );"
run --plugin-dir "$P" --product-id 188 --out "$W/out/qp.php"
status "a quoted parent ID (the client takes any numeric value) is refused too" 2
has "the quoted parent ID is named in the error" "--product-id 188 is the parent product ID"

P="$W/const-parent"
plugin "$P" const-parent.php "new WC_AM_Client_2_12_2( __FILE__, null, LICENSE_PRODUCT_ID, '1.0.0', 'plugin', 'https://shop.example.com/', 'Const', 'const-parent' );"
run --plugin-dir "$P" --product-id 501 --out "$W/out/cp.php"
status "a parent ID that is a constant is not checked" 0
has "the summary says the parent ID was not read" "the client's parent product ID is LICENSE_PRODUCT_ID, not read"
has "with a null product ID, the summary asks for the variation ID" "not read (for a variable product, pass the variation ID)"

P="$W/literal-const-parent"
plugin "$P" literal-const-parent.php "new WC_AM_Client_2_12_2( __FILE__, 190, LICENSE_PRODUCT_ID, '1.0.0', 'plugin', 'https://shop.example.com/', 'Literal', 'literal-const-parent' );"
run --plugin-dir "$P" --out "$W/out/lcp.php"
status "a literal product ID with a constant parent ID writes the file" 0
has "the summary says the constant parent ID was not read" "190 (passed to the client); the client's parent product ID is LICENSE_PRODUCT_ID, not read"
if grep -qF "pass the variation ID" <<<"$OUT"; then bad "a literal product ID is not asked to be the variation ID"; else ok "a literal product ID is not asked to be the variation ID"; fi

P="$W/null-parent"
plugin "$P" null-parent.php "new WC_AM_Client_2_12_2( __FILE__, null, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'No parent', 'null-parent' );"
run --plugin-dir "$P" --product-id 501 --out "$W/out/np.php"
status "a null parent ID writes the file" 0
if grep -qF "parent product ID" <<<"$OUT"; then bad "a null parent ID is not mentioned"; else ok "a null parent ID is not mentioned"; fi

P="$W/literal-both"
plugin "$P" literal-both.php "new WC_AM_Client_2_12_2( __FILE__, 190, 188, '1.0.0', 'plugin', 'https://shop.example.com/', 'Literal', 'literal-both' );"
run --plugin-dir "$P" --out "$W/out/lb.php"
status "a literal product ID with a parent ID writes the file" 0
has "the summary names the parent ID next to a literal product ID" "190 (passed to the client); the client's parent product ID is 188"

# A plugin with a namespace (like wcpdf-jp-v1) ---------------------------------------------------

P="$W/namespaced"
printf '<?php\n/**\n * Plugin Name: Fixture\n * Version: 1.0.0\n */\n\nnamespace Fixture;\n\nadd_action(\n\t"init",\n\tfunction () {\n\t\tnew \\WC_AM_Client_2_12_2( __FILE__, null, PRODUCT_ID, VERSION, "plugin", "https://shop.example.com/", plugin_name(), "namespaced" );\n\t}\n);\n' >"$P.php.tmp"
mkdir -p "$P" && mv "$P.php.tmp" "$P/namespaced.php"
run --plugin-dir "$P" --product-id 501 --out "$W/out/ns2.php"
status "a fully qualified call in a namespace is found, but a title that is not a literal is refused" 2
has "the error asks for --title" "pass --title"
run --plugin-dir "$P" --product-id 501 --title "Namespaced & Co" --out "$W/out/ns2.php"
status "a fully qualified call in a namespace with --title is written" 0
has "the summary names the client of the fully qualified call" "WC_AM_Client_2_12_2 in namespaced.php"
contains "the product ID is the given one" "$W/out/ns2.php" "'product_id'            => 501,"

# Only code is read: a call in a comment, a string or inline HTML is skipped (issue #14) -----------

# main DIR TEXT: a plugin folder whose main file holds TEXT after the header.
main() {
	mkdir -p "$1"
	printf '<?php\n/**\n * Plugin Name: Fixture\n */\n\n%s\n' "$2" >"$1/$(basename "$1").php"
}
REAL="new WC_AM_Client_2_12_2( __FILE__, 7, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'Real', 'real' );"
OLD="new WC_AM_Client_2_12_2( __FILE__, 999, null, '1.0.0', 'plugin', 'https://old.example.com/', 'Old', 'old' );"
# not_code NAME DESCRIPTION TEXT: TEXT holds a call that is not code; the real call comes after it.
not_code() {
	main "$W/nc-$1" "$3
$REAL"
	run --plugin-dir "$W/nc-$1" --out "$W/out/nc-$1.php"
	status "a call $2 is skipped" 0
	contains "a call $2: the product ID is the real call's" "$W/out/nc-$1.php" "'product_id'            => 7,"
}
not_code line "in a // comment" "// $OLD"
not_code hash "in a # comment" "# $OLD"
not_code block "in a /* */ comment" "/* $OLD */"
not_code docblock "in a docblock" "/**
 * Example: $OLD
 */"
not_code double "in a double-quoted string" "\$help = \"Example: $OLD\";"
not_code single "in a single-quoted string" "\$help = 'Example: new WC_AM_Client_2_12_2( __FILE__, 999 )';"
# In these, an apostrophe read as code would open a string that hides the real call; no // in them resets the line.
OLD_SHORT="new WC_AM_Client_2_12_2( __FILE__, 999 )"
not_code html "in inline HTML (with a ? and an apostrophe)" "?>
<p>Ready? Don't forget: $OLD_SHORT</p>
<?php"
not_code comment-close "in inline HTML after a // comment closed by ?>" "// leave PHP here ?>
<p>Don't forget: $OLD_SHORT</p>
<?php"
not_code heredoc "in a heredoc (with an apostrophe and a line that starts with its name)" "\$text = <<<TXT
TXTS do not end it. Don't call $OLD_SHORT
TXT;"
not_code heredoc-space "in a heredoc opened with a space (<<< TXT)" "\$text = <<< TXT
Don't call $OLD_SHORT
TXT;"
not_code heredoc-quoted "in a heredoc with a quoted name (<<<\"TXT\")" "\$text = <<<\"TXT\"
Don't call $OLD_SHORT
TXT;"
not_code nowdoc "in a nowdoc (with an apostrophe and an indented end)" "\$text = <<<'TXT'
	Don't call $OLD_SHORT
	TXT;"
not_code renew "after another word (renew)" "re$OLD"
not_code other-namespace "of a class in another namespace" "\$x = new Foo\\${OLD#new }"
not_code backtick "in a backtick string (with an apostrophe)" "\$out = \`echo Don't $OLD_SHORT\`;"
CR=$'\r'
not_code crlf-heredoc "in a heredoc with CRLF line ends (with an apostrophe)" "\$text = <<<TXT$CR
Don't call $OLD_SHORT$CR
TXT;$CR"
# The code of a {$...} in a string is read as PHP reads it, so a string nested in it ends where PHP ends it.
not_code nested-quote "in a comment after a string nested in {\$...}" "\$s = \"v: {\$o->get(\"don't\")}\";
// Don't: $OLD"
# nested NAME DESCRIPTION TEXT: the real call comes after TEXT, whose apostrophe opens no string.
nested() {
	main "$W/nested-$1" "$3
$REAL"
	run --plugin-dir "$W/nested-$1" --out "$W/out/nested-$1.php"
	status "the call after $2 is read" 0
	contains "the call after $2 gives the product ID" "$W/out/nested-$1.php" "'product_id'            => 7,"
}
nested curly "a string nested in {\$...}" "\$s = \"v: {\$a[\"it's\"]}\";"
nested dollar "a string nested in \${...}" "\$s = \"v: \${a[\"it's\"]}\";"
nested depth "a string after braces nested in {\$...}" "\$s = \"v: {\$o->{'a'}[\"it's\"]}\";"
nested brace "a brace in a string nested in {\$...}" "\$s = \"v: {\$a[\"}\"]}\";"
nested heredoc "a heredoc nested in {\$...}" "\$s = \"v: {\$a[<<<EOT
it's
EOT]}\";"
nested single "a {\$ in a single-quoted string" "\$s = '{\$a';"
# Comments in a {$...} are code's: a quote or a brace in one is not read.
not_code interp-comment "in a comment after a comment in {\$...}" "\$s = \"{\$a /* it's */}\";
// Don't use } or \" here: $OLD"
main "$W/interp-arg" "new WC_AM_Client_2_12_2( __FILE__, 7, null, \"{\$v /* it's */}\", 'plugin', 'https://shop.example.com/', 'Real', 'real' );
// Don't } \" x, 'plugin', 'https://old.example.com/', 'Old', 'old' );"
run --plugin-dir "$W/interp-arg" --out "$W/out/interp-arg.php"
status "a comment in a {\$...} of an argument: the call is read" 0
contains "a comment in a {\$...} of an argument: the API URL is the call's" "$W/out/interp-arg.php" "'api_url'               => 'https://shop.example.com/',"
# A // or # comment in a {$...} ends at the line end: a quote or a brace in it is not read.
not_code interp-line-comment "in a comment after a // comment in {\$...}" "\$s = \"{\$a // it's
}\";
// Don't use } or \" here: $OLD"
not_code interp-hash-comment "in a comment after a # comment in {\$...}" "\$s = \"{\$a # it's
}\";
// Don't use } or \" here: $OLD"
# A PHP name may hold any non-ASCII character, so a heredoc label may too, and its closing line ends only before a
# character that cannot be in a name.
not_code nonascii-label "in a heredoc with a non-ASCII label" "\$text = <<<É
Don't call $OLD_SHORT
É;"
not_code nonascii-label-interp "in a comment after a heredoc with a non-ASCII label in {\$...}" "\$s = \"{\$a[<<<É
it's
É
]}\";
// Don't use } or \" here: $OLD"
not_code label-then-nonascii "in a comment after a heredoc line that starts with its label and a non-ASCII character" "\$s = \"{\$a[<<<EOT
EOT。it's
EOT
]}\";
// Don't use } or \" here: $OLD"

main "$W/attribute" "#[Fixture] function fixture_license() { $REAL }"
run --plugin-dir "$W/attribute" --out "$W/out/attribute.php"
status "#[ starts an attribute, not a comment: the call after it on the line is read" 0
contains "the call after an attribute gives the product ID" "$W/out/attribute.php" "'product_id'            => 7,"

# The call is the last line, so a #[ read as a comment would take its closing parenthesis.
main "$W/attribute-arg" "new WC_AM_Client_2_12_2( __FILE__, 7, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'Attr', 'attr', array(), #[Fixture] fn () => false );"
run --plugin-dir "$W/attribute-arg" --out "$W/out/attribute-arg.php"
status "#[ in the arguments starts an attribute, not a comment" 0

mkdir -p "$W/upper-tag"
printf '<?PHP\n/**\n * Plugin Name: Fixture\n */\n\n%s\n' "$REAL" >"$W/upper-tag/upper-tag.php"
run --plugin-dir "$W/upper-tag" --out "$W/out/upper-tag.php"
status "an upper-case <?PHP opens PHP code" 0

main "$W/only-commented" "// $OLD"
run --plugin-dir "$W/only-commented" --product-id 1 --out "$W/out/only-commented.php"
status "a plugin whose only call is commented out is refused" 2
has "the error says the call is looked for outside comments" "call found in the plugin (outside comments and strings)"

# Comments and named arguments in the call (issue #14) -------------------------------------------

P="$W/commented-args"
plugin "$P" commented-args.php "new WC_AM_Client_2_12_2(
			__FILE__, // the main file (the options are named after its folder)
			null, /* the product ID, entered by the customer, */ 188, # the parent: a variable product, don't pass it
			'1.0#1', 'plugin', 'https://shop.example.com/', 'Commented', 'commented'
		);"
run --plugin-dir "$P" --product-id 190 --out "$W/out/ca.php"
status "comments between the arguments (with commas, quotes and parentheses) are skipped" 0
has "the parent ID between comments is read" "the client's parent product ID is 188"
contains "the arguments after a # in a string are read" "$W/out/ca.php" "'api_url'               => 'https://shop.example.com/',"

P="$W/named"
plugin "$P" named.php "new WC_AM_Client_2_12_2( __FILE__, null, software_version: '1.0.0', api_url: 'https://shop.example.com/', plugin_or_theme: 'plugin', product_parent_id: 188, software_title: 'Named', text_domain: 'named' );"
run --plugin-dir "$P" --product-id 188 --out "$W/out/na.php"
status "named arguments: the parent ID read by name is refused as --product-id" 2
has "named arguments: the error names the parent ID" "--product-id 188 is the parent product ID"
run --plugin-dir "$P" --product-id 190 --out "$W/out/na.php"
status "named arguments in another order are read by name" 0
contains "named arguments: the API URL is read by name" "$W/out/na.php" "'api_url'               => 'https://shop.example.com/',"
contains "named arguments: the title is read by name" "$W/out/na.php" "'title'                 => 'Named',"

P="$W/named-unknown"
plugin "$P" named-unknown.php "new WC_AM_Client_2_12_2( __FILE__, 7, null, '1.0.0', 'plugin', 'https://shop.example.com/', title: 'Unknown' );"
run --plugin-dir "$P" --out "$W/out/nu.php"
status "a named argument the client does not take is refused" 2
has "the error names the unknown argument" "passes the named argument title:, which the client does not take"

P="$W/named-twice"
plugin "$P" named-twice.php "new WC_AM_Client_2_12_2( __FILE__, 7, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'Twice', product_id: 8 );"
run --plugin-dir "$P" --out "$W/out/nt.php"
status "an argument passed by position and by name is refused" 2
has "the error names the argument passed twice" "passes product_id twice"

P="$W/named-first"
plugin "$P" named-first.php "new WC_AM_Client_2_12_2( file: __FILE__, 7, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'Order', 'order' );"
run --plugin-dir "$P" --out "$W/out/nf.php"
status "a positional argument after a named one is refused" 2
has "the error names the positional argument" "passes a positional argument after a named one (7)"

P="$W/class-constant-parent"
plugin "$P" class-constant-parent.php "new WC_AM_Client_2_12_2( __FILE__, null, License::PARENT_ID, '1.0.0', 'plugin', 'https://shop.example.com/', 'Static', 'static' );"
run --plugin-dir "$P" --product-id 501 --out "$W/out/cc.php"
status "a class constant (::) is not a named argument" 0
has "the summary says the class constant was not read" "the client's parent product ID is License::PARENT_ID, not read"

# Integer literals are read as PHP reads them: a leading 0 makes one octal (issue #14) -------------

P="$W/octal-parent"
plugin "$P" octal-parent.php "new WC_AM_Client_2_12_2( __FILE__, null, 0274, '1.0.0', 'plugin', 'https://shop.example.com/', 'Octal', 'octal-parent' );"
run --plugin-dir "$P" --product-id 188 --out "$W/out/op.php"
status "an octal parent ID (0274 is 188 in PHP) is refused as --product-id 188" 2
has "the error says the parent ID is octal" "--product-id 188 is the parent product ID the plugin passes to the client (written 0274, an octal literal in PHP)."
run --plugin-dir "$P" --product-id 274 --out "$W/out/op.php"
status "the octal parent ID's digits read in decimal are not the parent ID" 0
has "the summary names the octal parent ID's value" "the client's parent product ID is 188 (written 0274, an octal literal in PHP)"

P="$W/bad-octal-parent"
plugin "$P" bad-octal-parent.php "new WC_AM_Client_2_12_2( __FILE__, null, 0188, '1.0.0', 'plugin', 'https://shop.example.com/', 'Octal', 'bad-octal-parent' );"
run --plugin-dir "$P" --product-id 188 --out "$W/out/bop.php"
status "0188 (no PHP integer: 8 is not an octal digit) is not taken for 188" 0
has "the summary says 0188 was not read" "the client's parent product ID is 0188, not read"

P="$W/quoted-zero-parent"
plugin "$P" quoted-zero-parent.php "new WC_AM_Client_2_12_2( __FILE__, null, '0188', '1.0.0', 'plugin', 'https://shop.example.com/', 'Quoted', 'quoted-zero-parent' );"
run --plugin-dir "$P" --product-id 188 --out "$W/out/qzp.php"
status "a quoted parent ID with a leading 0 is read in decimal (absint) and refused" 2

P="$W/octal-id"
plugin "$P" octal-id.php "new WC_AM_Client_2_12_2( __FILE__, 0177, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'Octal', 'octal-id' );"
run --plugin-dir "$P" --out "$W/out/oi.php"
status "an octal product ID is written" 0
contains "an octal product ID is the value PHP gives it (0177 is 127)" "$W/out/oi.php" "'product_id'            => 127,"
has "the summary says the product ID is octal" "product ID   : 127 (passed to the client) (written 0177, an octal literal in PHP)"
run --plugin-dir "$P" --product-id 177 --out "$W/out/oi.php"
status "--product-id with the octal product ID's digits is refused" 2
has "the error names the value and the literal" "differs from the ID the plugin passes to the client (127) (written 0177, an octal literal in PHP)"

P="$W/zero-zero-id"
plugin "$P" zero-zero-id.php "new WC_AM_Client_2_12_2( __FILE__, 00, null, '1.0.0', 'plugin', 'https://shop.example.com/', 'Zero', 'zero-zero-id' );"
run --plugin-dir "$P" --out "$W/out/zz.php"
status "a product ID of 00 (0, empty() for the client) asks for --product-id" 2
has "the error for 00 asks for --product-id" "pass --product-id"
run --plugin-dir "$P" --product-id 5 --out "$W/out/zz.php"
status "a product ID of 00 with --product-id is written" 0
if grep -qF "written 00" <<<"$OUT"; then bad "the summary does not call the 00 that is not passed octal"; else ok "the summary does not call the 00 that is not passed octal"; fi
contains "a product ID of 00: the client gets no product ID" "$W/out/zz.php" "'client_has_product_id' => false,"

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
