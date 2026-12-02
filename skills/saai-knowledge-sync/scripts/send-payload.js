// Run on a wp-admin page of the site (logged in as someone who can edit the
// knowledge posts), in two steps with javascript_tool.
//
// Step 1 (this file up to the marker): add a file input, so that file_upload
// can hand the payload to the page without retyping it.
//
// Step 2 (after file_upload put payload.json into the input): start sending.
// The loop runs in the page and is not awaited: javascript_tool gives up after
// 45 seconds, and publishing takes about 2 seconds per post. Poll with
// read-results.js until done is true. Never start it twice: the second run
// would create every new post again.

// ---- step 1 ----
(() => {
	const old = document.getElementById( 'saai-kb-payload' );
	if ( old ) {
		old.remove();
	}
	const input = document.createElement( 'input' );
	input.type = 'file';
	input.id = 'saai-kb-payload';
	input.setAttribute( 'aria-label', 'knowledge payload file' );
	input.style.cssText = 'position:fixed;top:60px;left:200px;z-index:99999;background:#fff;padding:8px;border:2px solid #2271b1';
	document.body.appendChild( input );
	return { nonce: !! ( window.wpApiSettings && window.wpApiSettings.nonce ), root: window.wpApiSettings && window.wpApiSettings.root };
})();

// ---- step 2 ----
(() => {
	if ( window.__saaiKb && ! window.__saaiKb.done ) {
		return 'already running: ' + window.__saaiKb.results.length + ' sent so far';
	}
	const input = document.getElementById( 'saai-kb-payload' );
	if ( ! input || ! input.files.length ) {
		return 'no payload file in the input';
	}
	const nonce = window.wpApiSettings.nonce;
	window.__saaiKb = { done: false, results: [] };
	( async () => {
		const items = JSON.parse( await input.files[ 0 ].text() );
		window.__saaiKb.total = items.length;
		for ( const it of items ) {
			const base = '/wp-json/wp/v2/' + it.post_type;
			try {
				const r = await fetch( it.id ? base + '/' + it.id : base, {
					method: 'POST',
					credentials: 'same-origin',
					headers: { 'Content-Type': 'application/json', 'X-WP-Nonce': nonce },
					body: JSON.stringify( it.body ),
				} );
				const j = await r.json();
				if ( ! r.ok ) {
					window.__saaiKb.results.push( { file: it.file, http: r.status, code: j.code || '' } );
					continue;
				}
				// A status-only send (publishing) carries no content to compare.
				const same = 'content' in it.body ? ( j.content && j.content.raw ) === it.body.content : null;
				window.__saaiKb.results.push( { file: it.file, id: j.id, status: j.status, same } );
			} catch ( e ) {
				window.__saaiKb.results.push( { file: it.file, error: String( e ).slice( 0, 100 ) } );
			}
		}
		window.__saaiKb.done = true;
	} )();
	return 'started';
})();
