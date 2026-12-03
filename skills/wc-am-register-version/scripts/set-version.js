// Run with javascript_tool on the product's edit screen, only after the download
// files point at the new zip and that was read back. Fills the version and the
// last updated date of the parent's licensing tab. It saves nothing: click the
// product's Update button afterwards (#publish), wait for the page to reload,
// and run verify.js.
//
// Set the two constants first. Nothing else is touched: the requirements, the
// notices and the checkboxes stay as they are.
await (async () => {
	const VERSION = '1.2.3';
	const LAST_UPDATED = '2026-01-31'; // the day it is registered, in the site's time zone

	if ( document.querySelectorAll( '.variation-needs-update' ).length ) {
		return 'refused: the variations have unsaved changes; save them first and read them back';
	}
	if ( window.__wcAmUnsavedDownload ) {
		return 'refused: the download file (set-simple-file.js) is not saved; click Update (#publish), wait for the reload and read it back first';
	}
	document.querySelector( 'ul.product_data_tabs a[href="#licensing_product_data"]' ).click();
	await new Promise( ( r ) => setTimeout( r, 500 ) );
	const panel = document.querySelector( '#licensing_product_data' );
	const ver = panel.querySelector( '[name="_api_new_version"]' );
	const upd = panel.querySelector( '[name="_api_last_updated"]' );
	if ( ! ver || ! upd ) {
		return 'the version or the last updated field is not in the licensing tab';
	}
	const before = { versionParts: ver.value.split( '.' ).join( ' / ' ), lastUpdated: upd.value };
	ver.focus();
	ver.value = VERSION;
	window.jQuery( ver ).trigger( 'input' ).trigger( 'change' );
	upd.focus();
	upd.value = LAST_UPDATED;
	window.jQuery( upd ).trigger( 'input' ).trigger( 'change' );
	upd.blur();
	return { before, versionIsNew: ver.value === VERSION, versionParts: ver.value.split( '.' ).join( ' / ' ), lastUpdated: upd.value };
})();
