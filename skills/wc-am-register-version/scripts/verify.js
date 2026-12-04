// Run with javascript_tool on the product's edit screen after it was updated and
// reloaded. Reads back what customers will get:
//   - the parent's version and last updated date
//   - the download files as saved (REST): every variation of a variable product
//     (all pages), or the simple product itself; allFilesNew is true only when
//     each of them delivers NEW_URL and nothing else
//   - for each variation on the panel: whether it overrides the parent's API data
//     and the version its licensing fields show. The panel shows 15 variations a
//     page: notOnPanel counts the ones whose licensing fields were not checked
//   - the status of the zip's URL without the login, by a GET of its first byte (a
//     server can answer HEAD and GET differently). public must be false: 403 or 404
//     is right, any 2xx means the paid file can be fetched by its URL
//
// Set the two constants first.
await (async () => {
	const VERSION = '1.2.3';
	const NEW_URL = 'https://example.com/wp-content/uploads/woocommerce_uploads/2019/08/my-plugin-1.2.3-abcdef.zip';

	const panel = document.querySelector( '#licensing_product_data' );
	const ver = panel && panel.querySelector( '[name="_api_new_version"]' );
	const upd = panel && panel.querySelector( '[name="_api_last_updated"]' );
	const parent = { versionIsNew: ver ? ver.value === VERSION : null, lastUpdated: upd ? upd.value : null };
	const type = document.querySelector( '#product-type' );
	const tab = document.querySelector( 'ul.product_data_tabs a[href="#variable_product_options"]' );
	const isVariable = !! tab && !! type && /variable/.test( type.value );
	const postId = document.querySelector( '#post_ID' ) ? document.querySelector( '#post_ID' ).value : null;
	const api = window.wpApiSettings;

	// The licensing fields of the variations on the panel, by variation ID.
	const fields = {};
	let notOnPanel = null;
	if ( isVariable ) {
		tab.click();
		await new Promise( ( r ) => setTimeout( r, 4000 ) );
		const list = document.querySelector( '#variable_product_options .woocommerce_variations' );
		for ( const v of list ? list.querySelectorAll( '.woocommerce_variation' ) : [] ) {
			const get = ( part ) => v.querySelector( '[name*="' + part + '"]' );
			const vVer = get( '[_api_new_version]' );
			fields[ v.querySelector( 'input[name^="variable_post_id"]' ).value ] = {
				overridesParent: get( '_api_data_is_global_override' ) ? get( '_api_data_is_global_override' ).checked : null,
				versionIsNew: vVer ? vVer.value === VERSION : null,
			};
		}
		notOnPanel = ( list ? Number( list.dataset.total ) : NaN ) - Object.keys( fields ).length;
	}

	// The download files as saved, from the REST root WordPress gives the page.
	let downloads = 'no REST root or nonce on this page';
	let allFilesNew = false;
	if ( api && api.root && api.nonce && postId ) {
		const rest = async ( path, query ) => {
			const url = new URL( api.root + path, location.href );
			Object.entries( query || {} ).forEach( ( [ k, v ] ) => url.searchParams.set( k, v ) );
			const r = await fetch( url, { headers: { 'X-WP-Nonce': api.nonce }, credentials: 'same-origin' } );
			if ( ! r.ok ) {
				throw new Error( 'HTTP ' + r.status );
			}
			return r;
		};
		try {
			let products = [];
			if ( isVariable ) {
				for ( let page = 1, pages = 1; page <= pages; page++ ) {
					const r = await rest( 'wc/v3/products/' + postId + '/variations', { per_page: 100, page } );
					pages = Number( r.headers.get( 'X-WP-TotalPages' ) ) || 1;
					products = products.concat( await r.json() );
				}
			} else {
				products = [ await ( await rest( 'wc/v3/products/' + postId ) ).json() ];
			}
			downloads = products.map( ( p ) => {
				const files = p.downloads || [];
				const row = { id: p.id, files: files.length, fileName: files.length ? files[ 0 ].name : null, fileIsNew: files.length > 0 && files.every( ( f ) => f.file === NEW_URL ) };
				return isVariable ? Object.assign( row, fields[ p.id ] || { overridesParent: null, versionIsNew: null } ) : row;
			} );
			allFilesNew = downloads.length > 0 && downloads.every( ( d ) => d.fileIsNew );
		} catch ( e ) {
			downloads = String( e.message || e ).slice( 0, 80 );
		}
	}
	const publicFetch = await fetch( NEW_URL, { method: 'GET', headers: { Range: 'bytes=0-0' }, credentials: 'omit', cache: 'no-store' } )
		.then( ( r ) => {
			if ( r.body ) {
				r.body.cancel();
			}
			return { status: r.status, public: r.ok, type: r.headers.get( 'content-type' ) };
		} )
		.catch( ( e ) => ( { error: String( e ).slice( 0, 80 ) } ) );
	return { parent, allFilesNew, downloads, notOnPanel, publicFetch };
})();
