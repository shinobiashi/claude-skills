// Run with javascript_tool on the product's edit screen, after the new zip was
// uploaded through the product's own file chooser. Fills the name and the URL of
// the one download row of every variation, and marks the variations as changed.
// It saves nothing: click "Save changes" of the variations panel afterwards
// (button.save-variation-changes), then read the variations back.
//
// Set the two constants first. A variation with no row, or with more than one,
// is left alone and reported: decide by hand what its rows should be.
await (async () => {
	const NEW_NAME = 'my-plugin-1.2.3.zip'; // what customers see as the file name
	const NEW_URL = 'https://example.com/wp-content/uploads/woocommerce_uploads/2019/08/my-plugin-1.2.3-abcdef.zip';

	if ( ! /\/woocommerce_uploads\//.test( NEW_URL ) ) {
		return 'refused: the URL is not under woocommerce_uploads/ (a file in the media library can be fetched by anyone who has the URL)';
	}
	document.querySelector( 'ul.product_data_tabs a[href="#variable_product_options"]' ).click();
	await new Promise( ( r ) => setTimeout( r, 4000 ) );
	const out = [];
	for ( const v of document.querySelectorAll( '#variable_product_options .woocommerce_variation' ) ) {
		const id = v.querySelector( 'input[name^="variable_post_id"]' ).value;
		v.querySelector( 'h3' ).click();
		await new Promise( ( r ) => setTimeout( r, 400 ) );
		const rows = v.querySelectorAll( '.downloadable_files tbody tr' );
		if ( rows.length !== 1 ) {
			out.push( { id, skipped: rows.length + ' download rows' } );
			continue;
		}
		const nameEl = rows[ 0 ].querySelector( 'input[name*="_wc_variation_file_names"]' );
		const urlEl = rows[ 0 ].querySelector( 'input[name*="_wc_variation_file_urls"]' );
		const before = { name: nameEl.value, file: urlEl.value.split( '/' ).pop() };
		nameEl.value = NEW_NAME;
		urlEl.value = NEW_URL;
		window.jQuery( nameEl ).trigger( 'input' ).trigger( 'change' );
		window.jQuery( urlEl ).trigger( 'input' ).trigger( 'change' );
		out.push( { id, before, after: { name: nameEl.value, file: urlEl.value.split( '/' ).pop() }, needsUpdate: v.classList.contains( 'variation-needs-update' ) } );
	}
	return { variations: out, saveButtonDisabled: document.querySelector( 'button.save-variation-changes' ) ? document.querySelector( 'button.save-variation-changes' ).disabled : null };
})();
