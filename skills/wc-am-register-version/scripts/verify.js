// Run with javascript_tool on the product's edit screen after it was updated and
// reloaded. Reads back what customers will get:
//   - the parent's version and last updated date
//   - each variation: its download file, the version its licensing fields show,
//     and whether it overrides the parent's API data
//   - the status of the zip's URL without the login (403 or 404 is right: the
//     file must not be fetched by its URL)
//
// Set the two constants first.
await (async () => {
	const VERSION = '1.2.3';
	const NEW_URL = 'https://example.com/wp-content/uploads/woocommerce_uploads/2019/08/my-plugin-1.2.3-abcdef.zip';

	const panel = document.querySelector( '#licensing_product_data' );
	const ver = panel && panel.querySelector( '[name="_api_new_version"]' );
	const upd = panel && panel.querySelector( '[name="_api_last_updated"]' );
	const parent = { versionIsNew: ver ? ver.value === VERSION : null, lastUpdated: upd ? upd.value : null };

	let variations = [];
	const tab = document.querySelector( 'ul.product_data_tabs a[href="#variable_product_options"]' );
	if ( tab && /variable/.test( document.querySelector( '#product-type' ).value ) ) {
		tab.click();
		await new Promise( ( r ) => setTimeout( r, 4000 ) );
		variations = [ ...document.querySelectorAll( '#variable_product_options .woocommerce_variation' ) ].map( ( v ) => {
			const get = ( part ) => v.querySelector( '[name*="' + part + '"]' );
			const vVer = get( '[_api_new_version]' );
			const url = get( '_wc_variation_file_urls' );
			return {
				id: v.querySelector( 'input[name^="variable_post_id"]' ).value,
				overridesParent: get( '_api_data_is_global_override' ) ? get( '_api_data_is_global_override' ).checked : null,
				versionIsNew: vVer ? vVer.value === VERSION : null,
				fileName: get( '_wc_variation_file_names' ) ? get( '_wc_variation_file_names' ).value : null,
				fileIsNew: url ? url.value === NEW_URL : null,
			};
		} );
	}
	const publicFetch = await fetch( NEW_URL, { method: 'HEAD', credentials: 'omit' } )
		.then( ( r ) => ( { status: r.status, type: r.headers.get( 'content-type' ) } ) )
		.catch( ( e ) => ( { error: String( e ).slice( 0, 80 ) } ) );
	return { parent, variations, publicFetch };
})();
