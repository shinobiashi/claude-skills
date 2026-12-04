// Run with javascript_tool on the product's edit screen, after the new zip was
// uploaded through the product's own file chooser. Fills the name and the URL of
// the one download row of every variation, and marks the variations as changed.
// It saves nothing: click "Save changes" of the variations panel afterwards
// (button.save-variation-changes), then read the variations back.
//
// Set the two constants first. A variation with no row, with more than one, or
// with a row that has no download ID, is left alone and reported: decide by hand
// what its rows should be.
// Variable products only (a simple product: set-simple-file.js). Nothing is
// changed unless every variation is on the panel: WooCommerce shows 15 a page.
await (async () => {
	const NEW_NAME = 'my-plugin-1.2.3.zip'; // what customers see as the file name
	const NEW_URL = 'https://example.com/wp-content/uploads/woocommerce_uploads/2019/08/my-plugin-1.2.3-abcdef.zip';

	let url;
	try {
		url = new URL( NEW_URL );
	} catch ( e ) {
		return 'refused: NEW_URL is not a URL';
	}
	// A file in the media library can be fetched by anyone who has the URL, and a file of another site is not this upload.
	if ( url.origin !== location.origin || ! /\/woocommerce_uploads\//.test( url.pathname ) ) {
		return 'refused: the URL is not under woocommerce_uploads/ of this site (' + location.origin + '); upload the zip through the product\'s own file chooser';
	}
	const tab = document.querySelector( 'ul.product_data_tabs a[href="#variable_product_options"]' );
	const type = document.querySelector( '#product-type' );
	if ( ! tab || ! type || ! /variable/.test( type.value ) ) {
		return 'refused: not a variable product (' + ( type ? type.value : 'no product type' ) + '); for a simple product use set-simple-file.js';
	}
	tab.click();
	await new Promise( ( r ) => setTimeout( r, 4000 ) );
	const list = document.querySelector( '#variable_product_options .woocommerce_variations' );
	const shown = list ? list.querySelectorAll( '.woocommerce_variation' ) : [];
	const total = list ? Number( list.dataset.total ) : NaN;
	if ( shown.length !== total ) {
		return 'refused: ' + shown.length + ' of ' + total + ' variations are on the panel, nothing was changed; if they are still loading, run it again; if the panel pages them (15 a page), change the file of each page by hand';
	}
	const out = [];
	for ( const v of shown ) {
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
		// Without its download ID, WooCommerce saves the row as a new download, and the customers' permissions
		// stay with the old one.
		const idEl = rows[ 0 ].querySelector( 'input[name*="_wc_variation_file_hashes"]' );
		if ( ! idEl || ! idEl.value ) {
			out.push( { id, skipped: 'no download ID' } );
			continue;
		}
		const before = { name: nameEl.value, file: urlEl.value.split( '/' ).pop() };
		nameEl.value = NEW_NAME;
		urlEl.value = NEW_URL;
		window.jQuery( nameEl ).trigger( 'input' ).trigger( 'change' );
		window.jQuery( urlEl ).trigger( 'input' ).trigger( 'change' );
		out.push( { id, before, after: { name: nameEl.value, file: urlEl.value.split( '/' ).pop() }, needsUpdate: v.classList.contains( 'variation-needs-update' ) } );
	}
	return { variations: out, saveButtonDisabled: document.querySelector( 'button.save-variation-changes' ) ? document.querySelector( 'button.save-variation-changes' ).disabled : null };
})();
