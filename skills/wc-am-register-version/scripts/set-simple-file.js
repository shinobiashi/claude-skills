// Run with javascript_tool on the edit screen of a simple (not variable) product,
// after the new zip was uploaded through the product's own file chooser (the
// "Choose file" of the download row in the General tab). Fills the name and the
// URL of its one download row; the row keeps its hidden download ID
// (_wc_file_hashes[]), so the customers' download permissions point at the new
// file. It saves nothing: click the product's Update button (#publish), wait for
// the page to reload, and read the download back (read-product.js) before
// set-version.js. set-version.js refuses to run while this change is unsaved.
//
// Set the two constants first. A product with no row, with more than one, or with
// a row that has no download ID, is left alone and reported: decide by hand what
// its rows should be.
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
	const type = document.querySelector( '#product-type' );
	if ( ! type || /variable|grouped|external/.test( type.value ) ) {
		return 'refused: not a simple product (' + ( type ? type.value : 'no product type' ) + '); for a variable product use set-variation-files.js';
	}
	const downloadable = document.querySelector( '#_downloadable' );
	if ( ! downloadable || ! downloadable.checked ) {
		return 'refused: the product is not downloadable (the Downloadable box is not checked)';
	}
	document.querySelector( 'ul.product_data_tabs a[href="#general_product_data"]' ).click();
	await new Promise( ( r ) => setTimeout( r, 400 ) );
	const rows = document.querySelectorAll( '#general_product_data .downloadable_files tbody tr' );
	if ( rows.length !== 1 ) {
		return { skipped: rows.length + ' download rows' };
	}
	const nameEl = rows[ 0 ].querySelector( 'input[name="_wc_file_names[]"]' );
	const urlEl = rows[ 0 ].querySelector( 'input[name="_wc_file_urls[]"]' );
	const idEl = rows[ 0 ].querySelector( 'input[name="_wc_file_hashes[]"]' );
	if ( ! nameEl || ! urlEl ) {
		return 'the download row has no name or URL field';
	}
	// Without its download ID, WooCommerce saves the row as a new download, and the customers' permissions
	// stay with the old one.
	if ( ! idEl || ! idEl.value ) {
		return 'refused: the download row has no download ID (an unsaved row?); nothing was changed';
	}
	const before = { name: nameEl.value, file: urlEl.value.split( '/' ).pop() };
	nameEl.value = NEW_NAME;
	urlEl.value = NEW_URL;
	window.jQuery( nameEl ).trigger( 'input' ).trigger( 'change' );
	window.jQuery( urlEl ).trigger( 'input' ).trigger( 'change' );
	// Read by set-version.js; gone once the product is saved and the page reloads.
	window.__wcAmUnsavedDownload = true;
	return { before, after: { name: nameEl.value, file: urlEl.value.split( '/' ).pop() }, keepsDownloadId: idEl.value !== '' };
})();
