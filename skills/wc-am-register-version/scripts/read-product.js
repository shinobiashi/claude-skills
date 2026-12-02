// Run with javascript_tool on the product's edit screen (wp-admin/post.php?post=<ID>&action=edit).
// Reads what is registered now, without changing anything:
//   - the fields of the licensing tab of the parent (version, last updated, requirements, notices)
//   - for a variable product, each variation's download and whether it overrides the parent's API data
// Key-like values are masked. Versions come back split ("3 / 5 / 1"): the tool
// hides strings like 3.5.1 as if they were tokens.
await (async () => {
	const mask = ( v ) => ( /^[A-Za-z0-9_-]{24,}$/.test( v ) ? '(masked)' : v );
	const value = ( el ) => {
		if ( ! el ) {
			return null;
		}
		if ( el.type === 'checkbox' ) {
			return String( el.checked );
		}
		if ( el.tagName === 'SELECT' ) {
			return el.selectedOptions[ 0 ] ? el.selectedOptions[ 0 ].textContent.trim() : '';
		}
		const text = mask( el.value || '' ).slice( 0, 80 );
		// A dotted number (7.1.5) is hidden by the tool as if it were a token.
		return /^[0-9]+(\.[0-9]+)+$/.test( text ) ? text.split( '.' ).join( ' / ' ) : text;
	};
	const panel = document.querySelector( '#licensing_product_data' );
	const pick = ( name ) => value( panel && panel.querySelector( '[name="' + name + '"]' ) );
	const parent = {
		isApi: value( document.querySelector( '[name="_is_api"]' ) ),
		versionParts: pick( '_api_new_version' ),
		lastUpdated: pick( '_api_last_updated' ),
		upgradeNotice: pick( '_api_upgrade_notice' ),
		requiresWp: pick( '_api_version_required' ),
		testedWp: pick( '_api_tested_up_to' ),
		requiresPhp: pick( '_api_requires_php' ),
		wcRequires: pick( '_api_wc_requires_at_least' ),
		wcTested: pick( '_api_wc_tested_up_to' ),
		extractFromFile: pick( '_api_extract_metadata_from_file' ),
		changelogFromFile: pick( '_api_extract_changelog_from_file' ),
	};
	const productType = value( document.querySelector( '#product-type' ) );
	const postId = document.querySelector( '#post_ID' ) ? document.querySelector( '#post_ID' ).value : null;
	const nonce = window.wpApiSettings && window.wpApiSettings.nonce;
	const strip = ( url ) => String( url ).split( '?' )[ 0 ].replace( /^https?:\/\//, '' );
	let downloads = 'no REST nonce on this page';
	if ( nonce && postId ) {
		const isVariable = !! document.querySelector( '.product_data_tabs a[href="#variable_product_options"]' ) && /variable/.test( document.querySelector( '#product-type' ).value );
		const url = isVariable ? '/wp-json/wc/v3/products/' + postId + '/variations?per_page=100' : '/wp-json/wc/v3/products/' + postId;
		const r = await fetch( url, { headers: { 'X-WP-Nonce': nonce }, credentials: 'same-origin' } );
		if ( r.ok ) {
			const data = await r.json();
			downloads = ( Array.isArray( data ) ? data : [ data ] ).map( ( p ) => ( {
				id: p.id,
				attributes: ( p.attributes || [] ).map( ( a ) => a.option ).filter( Boolean ).join( ' / ' ),
				downloadable: p.downloadable,
				// One string per file: the tool cuts objects nested this deep.
				files: ( p.downloads || [] ).map( ( d ) => d.name + ' -> ' + strip( d.file ) ),
			} ) );
		} else {
			downloads = 'HTTP ' + r.status;
		}
	}
	return { postId, productType, parent, downloads };
})();
