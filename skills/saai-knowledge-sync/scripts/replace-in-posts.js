// Find and replace a string (an old link, after the site's URLs changed) in
// posts that have no source in the repository, such as WooCommerce product
// descriptions. Run on a wp-admin page of the site, logged in as an
// administrator, with javascript_tool: one section at a time, each from its
// marker line to the next one.
//
//   find     - which posts have the string: counts and the text around it
//   replace  - a plan of [old, new] pairs per post. APPLY = false (the
//              default) only shows what would change; APPLY = true sends it,
//              only after a dry run of the same plan on this page was read,
//              and only the posts that dry run showed, as they were then. One
//              dry run allows one apply
//   results  - the last run again (when it took longer than WAIT_MS), or the
//              bodies as they were before apply replaced them
//
// The bodies are read, replaced and compared in the page, never retyped, so
// a post changes only where the plan says. Strings are compared as stored
// (content.raw): line breaks (\r\n or \n), spaces and entities are not
// normalised. Every old string of a post has to be found exactly once, or
// the whole post is left alone.
//
// Each section starts its work in the page and waits up to WAIT_MS for it:
// javascript_tool gives up after 45 seconds, and the work goes on in the page
// when it does. While one run is going, find and replace refuse to start
// another. The endpoints are built from the REST root WordPress gives the
// page (wpApiSettings.root), so ?rest_route= sites work as well.

// ---- find ----
await ( async () => {
	const NEEDLE = ''; // the string to look for, as stored: no spaces, " , + & < > \ or %xx
	const TYPES = null; // REST bases to search, e.g. [ 'posts', 'pages', 'product' ]; null: every post type
	const WAIT_MS = 25000;

	// Post types whose REST controller is not the posts one (no search, other fields).
	const SKIP = {
		attachment: 'media: the description and caption are not searched',
		nav_menu_item: 'menu items: look at the menus (Appearance > Menus or the navigation block)',
		wp_template: 'templates: look in the site editor',
		wp_template_part: 'template parts: look in the site editor',
		wp_global_styles: 'global styles',
		wp_font_family: 'fonts',
		wp_font_face: 'fonts',
	};
	const state = ( window.__saaiReplace = window.__saaiReplace || { runs: [] } );
	const last = state.runs[ state.runs.length - 1 ];
	if ( last && ! last.done ) {
		return 'refused: the last run (' + last.kind + ') is still going; run the results section until done is true';
	}
	const api = window.wpApiSettings;
	if ( ! api || ! api.root || ! api.nonce ) {
		return 'no wpApiSettings (REST root and nonce) on this page: open another wp-admin page, such as the posts or products list';
	}
	if ( typeof NEEDLE !== 'string' || ! NEEDLE ) {
		return 'set NEEDLE to the string to look for';
	}
	// WordPress search splits the words at spaces, double quotes, commas and plus signs, and drops
	// the ones that start with "-". The REST API cleans the search (sanitize_text_field: %xx octets
	// go, and tags when there is a "<") and WP_Query strips backslashes, so a NEEDLE with these would
	// be looked for as another string and find nothing. Block attributes (serialize_block_attributes)
	// store & < > and -- as \u0026 \u003c \u003e \u002d\u002d (and " as \u0022), so a NEEDLE with
	// them would miss the copies there, such as the URL of a navigation link.
	if ( /[\s",+&<>\\]/.test( NEEDLE ) || /%[0-9a-f]{2}/i.test( NEEDLE ) || NEEDLE.includes( '--' ) || NEEDLE.startsWith( '-' ) ) {
		return 'refused: NEEDLE has a space, one of " , + & < > \\ or --, or a %xx octet, or starts with "-": WordPress search would split, change or exclude it, and block attributes store & < > -- as \\u0026 \\u003c \\u003e \\u002d\\u002d. Look for a part without them, such as the path before a percent-encoded slug';
	}
	const rest = ( path, query ) => {
		const url = new URL( api.root + path, location.href );
		Object.entries( query || {} ).forEach( ( [ k, v ] ) => url.searchParams.set( k, v ) );
		return fetch( url, { credentials: 'same-origin', headers: { 'X-WP-Nonce': api.nonce } } );
	};
	const raw = ( field ) => ( field && typeof field.raw === 'string' ? field.raw : null );
	const positions = ( s, sub ) => {
		const out = [];
		for ( let i = typeof s === 'string' ? s.indexOf( sub ) : -1; i !== -1; i = s.indexOf( sub, i + 1 ) ) {
			out.push( i );
		}
		return out;
	};
	const run = { kind: 'find', done: false, progress: 'starting' };
	state.runs.push( run );
	const work = async () => {
		const view = { kind: 'find', needle: NEEDLE, searched: [], notSearched: [], errors: [], noContent: [], posts: 0, found: 0, hits: [], elsewhere: [] };
		let bases = TYPES;
		if ( ! bases ) {
			const r = await rest( 'wp/v2/types', { context: 'edit' } );
			if ( ! r.ok ) {
				throw new Error( 'could not list the post types: HTTP ' + r.status );
			}
			bases = [];
			for ( const t of Object.values( await r.json() ) ) {
				const base = t.rest_base || t.slug;
				if ( SKIP[ t.slug ] || /^wp_font_/.test( t.slug ) ) {
					view.notSearched.push( { type: base, why: SKIP[ t.slug ] || 'fonts' } );
				} else if ( ( t.rest_namespace || 'wp/v2' ) !== 'wp/v2' ) {
					view.notSearched.push( { type: base, why: 'its REST route is under ' + t.rest_namespace + ', not wp/v2' } );
				} else {
					bases.push( base );
				}
			}
		}
		for ( const base of bases ) {
			let failed = false;
			for ( let page = 1, pages = 1; page <= pages; page++ ) {
				run.progress = base + ' page ' + page;
				// Only the raw fields: asking for "content" whole runs the_content for every post. The
				// excerpt is still rendered (WordPress builds it whenever any part of it is asked for).
				const r = await rest( 'wp/v2/' + base, { search: NEEDLE, status: 'any', context: 'edit', per_page: 100, page, _fields: 'id,slug,status,link,title.raw,content.raw,excerpt.raw' } );
				if ( ! r.ok ) {
					let code = '';
					try {
						code = ( await r.json() ).code || '';
					} catch ( e ) {}
					view.errors.push( { type: base, http: r.status, code } );
					failed = true;
					break;
				}
				pages = Number( r.headers.get( 'X-WP-TotalPages' ) ) || 1;
				for ( const p of await r.json() ) {
					view.posts++;
					const text = { content: raw( p.content ), excerpt: raw( p.excerpt ), title: raw( p.title ) };
					if ( text.content === null && ! view.noContent.includes( base ) ) {
						view.noContent.push( base );
					}
					const hit = { key: base + '/' + p.id, slug: p.slug, status: p.status, link: p.link, content: 0, excerpt: 0, title: 0, at: [] };
					for ( const field of [ 'content', 'excerpt', 'title' ] ) {
						for ( const i of positions( text[ field ], NEEDLE ) ) {
							hit[ field ]++;
							if ( hit.at.length < 10 ) {
								const s = text[ field ];
								hit.at.push( { field, before: s.slice( Math.max( 0, i - 40 ), i ), after: s.slice( i + NEEDLE.length, i + NEEDLE.length + 40 ) } );
							}
						}
					}
					const n = hit.content + hit.excerpt + hit.title;
					if ( n ) {
						view.found += n;
						view.hits.push( hit );
					} else {
						// The site's search matched (it ignores case, and a plugin may
						// widen it), but the exact string is in none of the three fields.
						view.elsewhere.push( { key: hit.key, slug: hit.slug, status: hit.status } );
					}
				}
			}
			if ( ! failed ) {
				view.searched.push( base );
			}
		}
		return view;
	};
	const job = work().then(
		( view ) => {
			run.view = view;
		},
		( e ) => {
			run.view = { kind: 'find', error: String( e ).slice( 0, 200 ) };
		}
	).finally( () => {
		run.done = true;
	} );
	await Promise.race( [ job, new Promise( ( resolve ) => setTimeout( resolve, WAIT_MS ) ) ] );
	return run.done ? Object.assign( { done: true }, run.view ) : { done: false, kind: 'find', progress: run.progress, next: 'run the results section until done is true' };
} )();

// ---- replace ----
await ( async () => {
	// { '<rest base>/<id>': [ [ old, new ], [ old, new, 'content' or 'excerpt' ] ] }. Without a field,
	// a pair is looked for in the content and the excerpt together. Keys come from find.
	const PLAN = {};
	const APPLY = false; // false: only show what would change. true: send it (after a dry run of this PLAN)
	const WAIT_MS = 25000;

	const FIELDS = [ 'content', 'excerpt' ];
	const state = ( window.__saaiReplace = window.__saaiReplace || { runs: [] } );
	const last = state.runs[ state.runs.length - 1 ];
	if ( last && ! last.done ) {
		return 'refused: the last run (' + last.kind + ') is still going; run the results section until done is true';
	}
	const api = window.wpApiSettings;
	if ( ! api || ! api.root || ! api.nonce ) {
		return 'no wpApiSettings (REST root and nonce) on this page: open another wp-admin page, such as the posts or products list';
	}
	if ( ! PLAN || typeof PLAN !== 'object' || Array.isArray( PLAN ) || ! Object.keys( PLAN ).length ) {
		return 'set PLAN to { "<rest base>/<id>": [ [ old, new ] ] } (the keys of find)';
	}
	const planText = JSON.stringify( PLAN );
	const dry = state.dryRun;
	if ( APPLY === true ) {
		if ( ! dry || dry.plan !== planText ) {
			return 'refused: run this PLAN with APPLY = false on this page first, and check every change, link text and destination (one dry run allows one apply)';
		}
		if ( ! dry.run.seen ) {
			return 'refused: the dry run of this PLAN has not been read yet: run the results section, and check every change, link text and destination';
		}
	}
	const rest = ( path, query, init ) => {
		const url = new URL( api.root + path, location.href );
		Object.entries( query || {} ).forEach( ( [ k, v ] ) => url.searchParams.set( k, v ) );
		const headers = Object.assign( { 'X-WP-Nonce': api.nonce }, init && init.headers );
		return fetch( url, Object.assign( { credentials: 'same-origin' }, init, { headers } ) );
	};
	const raw = ( field ) => ( field && typeof field.raw === 'string' ? field.raw : null );
	const positions = ( s, sub ) => {
		const out = [];
		for ( let i = typeof s === 'string' ? s.indexOf( sub ) : -1; i !== -1; i = s.indexOf( sub, i + 1 ) ) {
			out.push( i );
		}
		return out;
	};
	const short = ( s ) => JSON.stringify( s.length > 60 ? s.slice( 0, 57 ) + '...' : s );
	// The <a> element the position at is in (its tag or its text): the link text and the destination.
	const linkAt = ( s, at ) => {
		let open = -1;
		for ( const m of s.slice( 0, at ).matchAll( /<a[\s>]/gi ) ) {
			open = m.index;
		}
		const closing = /<\/a>/gi; // not toLowerCase(): it can change the length, and with it the positions
		closing.lastIndex = Math.max( open, 0 );
		const found = open < 0 ? null : closing.exec( s );
		const close = found ? found.index : -1;
		const tagEnd = open < 0 ? -1 : s.indexOf( '>', open );
		if ( close < at || tagEnd < 0 || tagEnd > close ) {
			return null;
		}
		const href = s.slice( open, tagEnd + 1 ).match( /\shref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i );
		return {
			text: s.slice( tagEnd + 1, close ).replace( /<[^>]*>/g, '' ).replace( /\s+/g, ' ' ).trim(),
			href: href ? href[ 1 ] ?? href[ 2 ] ?? href[ 3 ] : null,
		};
	};
	const sha256 = async ( s ) => {
		if ( ! ( window.crypto && crypto.subtle ) ) {
			return null; // not a secure (https) page
		}
		const d = await crypto.subtle.digest( 'SHA-256', new TextEncoder().encode( s ) );
		return Array.from( new Uint8Array( d ), ( b ) => b.toString( 16 ).padStart( 2, '0' ) ).join( '' );
	};

	// Checks one post's pairs against its stored text: the problems, or the new text.
	const plan = ( pairs, text ) => {
		const problems = [];
		const edits = { content: [], excerpt: [] };
		if ( ! Array.isArray( pairs ) || ! pairs.length ) {
			return { problems: [ 'no pairs: give [ [ old, new ] ]' ] };
		}
		pairs.forEach( ( pair, n ) => {
			const name = 'pair ' + ( n + 1 );
			if ( ! Array.isArray( pair ) || pair.length < 2 || pair.length > 3 || typeof pair[ 0 ] !== 'string' || typeof pair[ 1 ] !== 'string' ) {
				problems.push( name + ': give [ old, new ] or [ old, new, field ], with strings' );
				return;
			}
			const [ from, to, only ] = pair;
			if ( ! from ) {
				problems.push( name + ': the old string is empty' );
				return;
			}
			if ( from === to ) {
				problems.push( name + ': the old and the new string are the same' );
				return;
			}
			if ( only !== undefined && ! FIELDS.includes( only ) ) {
				problems.push( name + ': the field is ' + short( String( only ) ) + ', not content or excerpt' );
				return;
			}
			const found = [];
			for ( const field of only ? [ only ] : FIELDS ) {
				if ( text[ field ] === null ) {
					if ( only ) {
						problems.push( name + ': the post has no ' + field );
					}
					continue;
				}
				positions( text[ field ], from ).forEach( ( at ) => found.push( { field, at } ) );
			}
			if ( found.length !== 1 ) {
				const where = FIELDS.map( ( f ) => f + ' ' + found.filter( ( x ) => x.field === f ).length ).join( ', ' );
				problems.push( name + ': ' + short( from ) + ' is found ' + found.length + ' times (' + where + '), not once' );
				return;
			}
			edits[ found[ 0 ].field ].push( { pair: n + 1, at: found[ 0 ].at, end: found[ 0 ].at + from.length, from, to } );
		} );
		for ( const field of FIELDS ) {
			const list = edits[ field ].sort( ( a, b ) => a.at - b.at );
			for ( let i = 1; i < list.length; i++ ) {
				if ( list[ i ].at < list[ i - 1 ].end ) {
					problems.push( 'pairs ' + list[ i - 1 ].pair + ' and ' + list[ i ].pair + ' overlap in the ' + field );
				}
			}
		}
		if ( problems.length ) {
			return { problems };
		}
		// Build the new text by position (not String.replace, which expands $& and $1 in the new string).
		const next = {};
		const changes = [];
		for ( const field of FIELDS ) {
			if ( ! edits[ field ].length ) {
				continue;
			}
			const src = text[ field ];
			let out = '';
			let pos = 0;
			for ( const e of edits[ field ] ) {
				out += src.slice( pos, e.at );
				e.newAt = out.length;
				out += e.to;
				pos = e.end;
			}
			next[ field ] = out + src.slice( pos );
			for ( const e of edits[ field ] ) {
				const before = linkAt( src, e.at );
				const after = linkAt( next[ field ], e.newAt );
				changes.push( {
					pair: e.pair,
					field,
					was: src.slice( Math.max( 0, e.at - 40 ), e.end + 40 ),
					now: next[ field ].slice( Math.max( 0, e.newAt - 40 ), e.newAt + e.to.length + 40 ),
					linkText: after ? after.text : before ? before.text : null,
					hrefBefore: before ? before.href : null,
					hrefAfter: after ? after.href : null,
				} );
			}
		}
		changes.sort( ( a, b ) => a.pair - b.pair );
		return { next, changes };
	};
	// How many times the old strings are still in the text (what was sent, or what the site kept).
	const left = ( pairs, text ) =>
		pairs.reduce( ( n, [ from, , only ] ) => n + ( only ? [ only ] : FIELDS ).reduce( ( m, f ) => m + positions( text[ f ], from ).length, 0 ), 0 );

	const run = { kind: 'replace', apply: APPLY === true, done: false, progress: 'starting' };
	state.runs.push( run );
	// The originals of each apply carry its number on this page, so that a post sent twice has two
	// entries that can be told apart (the one with the lowest number holds the body before any apply).
	const applyNo = state.runs.filter( ( r ) => r.kind === 'replace' && r.apply ).length;
	// The bodies the dry run showed, by key. Apply sends only those posts, only as they were then.
	// A dry run allows one apply: a second one could replace again (a new string that contains its
	// old one, or a swap) without anyone seeing it first.
	const shown = run.apply ? dry.run.texts : null;
	if ( run.apply ) {
		state.dryRun = null;
	} else {
		run.texts = {};
	}
	// WordPress gives the api.w.org link relations as "wp:" CURIEs; the full URI is for a site where a
	// filter took the CURIE away.
	const UNFILTERED = [ 'wp:action-unfiltered-html', 'https://api.w.org/action-unfiltered-html' ];
	const work = async () => {
		const view = { kind: 'replace', apply: run.apply, posts: [], skipped: [] };
		if ( run.apply ) {
			Object.assign( view, { lines: [], failed: [], statusChanged: [], changedByTheSite: [], stillFound: [] } );
			run.originals = [];
		}
		for ( const [ key, pairs ] of Object.entries( PLAN ) ) {
			run.progress = key;
			const m = /^([a-z0-9_-]+)\/([1-9][0-9]*)$/i.exec( key );
			if ( ! m ) {
				view.skipped.push( { key, reasons: [ 'the key is not "<rest base>/<id>", like product/123' ] } );
				continue;
			}
			if ( shown && ! shown[ key ] ) {
				view.skipped.push( { key, reasons: [ 'the dry run did not show this post (it was skipped there): run the dry run again' ] } );
				continue;
			}
			const path = 'wp/v2/' + m[ 1 ] + '/' + m[ 2 ];
			// Read the post now, also when applying: it may have changed since the dry run. _links
			// says whether this user may save unfiltered HTML.
			const r = await rest( path, { context: 'edit', _fields: 'id,slug,status,link,content.raw,excerpt.raw,_links' } );
			if ( ! r.ok ) {
				view.skipped.push( { key, reasons: [ 'could not read the post: HTTP ' + r.status ] } );
				continue;
			}
			const p = await r.json();
			const text = { content: raw( p.content ), excerpt: raw( p.excerpt ) };
			if ( ! ( p._links && UNFILTERED.some( ( rel ) => p._links[ rel ] ) ) ) {
				// Without unfiltered_html (a multisite's site admin, DISALLOW_UNFILTERED_HTML), saving
				// runs the whole body through kses: iframes, scripts and more would go, not only the plan.
				view.skipped.push( { key, reasons: [ 'this user may not save unfiltered HTML: WordPress would filter the whole body (kses) on save. Log in as a user who has unfiltered_html, such as the administrator of a single site' ] } );
				continue;
			}
			if ( shown && ( text.content !== shown[ key ].content || text.excerpt !== shown[ key ].excerpt ) ) {
				view.skipped.push( { key, reasons: [ 'the post changed since the dry run: run the dry run again and check it' ] } );
				continue;
			}
			const checked = plan( pairs, text );
			if ( checked.problems ) {
				view.skipped.push( { key, reasons: checked.problems } );
				continue;
			}
			const stays = left( pairs, Object.assign( {}, text, checked.next ) );
			const post = { key, slug: p.slug, status: p.status, link: p.link, changes: checked.changes, leftAfter: stays };
			if ( stays ) {
				post.note = 'the old strings are still found ' + stays + ' times after the replacement (a new string contains its old one?)';
			}
			view.posts.push( post );
			if ( ! run.apply ) {
				run.texts[ key ] = text;
				continue;
			}
			// Keep the bodies as they are now before sending: an undo needs them even when the site
			// changes what it is sent.
			for ( const field of Object.keys( checked.next ) ) {
				run.originals.push( { apply: applyNo, key, field, bytes: new TextEncoder().encode( text[ field ] ).length, sha256: await sha256( text[ field ] ), text: text[ field ] } );
			}
			let w;
			let j = null;
			try {
				w = await rest( path, {}, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify( checked.next ) } );
				try {
					j = await w.json();
				} catch ( e ) {}
			} catch ( e ) {
				view.failed.push( { key, error: String( e ).slice( 0, 100 ) } );
				continue;
			}
			if ( ! w.ok || ! j ) {
				view.failed.push( { key, http: w.status, code: ( j && j.code ) || '' } );
				continue;
			}
			const saved = { content: raw( j.content ), excerpt: raw( j.excerpt ) };
			const same = Object.keys( checked.next ).every( ( f ) => saved[ f ] === checked.next[ f ] );
			const remaining = left( pairs, saved );
			const status = j.status === p.status ? j.status : p.status + '>' + j.status;
			view.lines.push( [ key, w.status, status, same, remaining ].join( '|' ) );
			if ( j.status !== p.status ) {
				view.statusChanged.push( key );
			}
			if ( ! same ) {
				view.changedByTheSite.push( key );
			}
			if ( remaining ) {
				view.stillFound.push( key );
			}
		}
		if ( ! run.apply ) {
			view.next = view.posts.length
				? 'check every change, link text and destination; then run this PLAN with APPLY = true to send ' + view.posts.length + ' posts'
				: 'nothing to send';
		}
		return view;
	};
	const job = work().then(
		( view ) => {
			run.view = view;
			if ( ! run.apply ) {
				state.dryRun = { plan: planText, run };
			}
		},
		( e ) => {
			run.view = { kind: 'replace', apply: run.apply, error: String( e ).slice( 0, 200 ) };
		}
	).finally( () => {
		run.done = true;
	} );
	await Promise.race( [ job, new Promise( ( resolve ) => setTimeout( resolve, WAIT_MS ) ) ] );
	if ( ! run.done ) {
		return { done: false, kind: 'replace', apply: run.apply, progress: run.progress, next: 'run the results section until done is true' };
	}
	run.seen = true; // its view is returned now: an apply may follow this dry run
	return Object.assign( { done: true }, run.view );
} )();

// ---- results ----
await ( async () => {
	const SHOW = 'summary'; // 'summary': the last run. 'originals': the bodies apply replaced, as they were before
	const KEY = null; // originals: only this post ('product/123'), when all of them are too long for one answer

	const state = window.__saaiReplace;
	if ( ! state || ! state.runs.length ) {
		return 'nothing has run on this page (was it reloaded?)';
	}
	const last = state.runs[ state.runs.length - 1 ];
	if ( ! last.done ) {
		// An apply that outlived WAIT_MS is still sending: its originals are not all there yet.
		return Object.assign( { done: false, kind: last.kind, progress: last.progress }, SHOW === 'originals' ? { note: 'the last run is still going, so the originals are not complete: run this again until it is done' } : {} );
	}
	if ( SHOW === 'originals' ) {
		const all = state.runs.flatMap( ( r ) => r.originals || [] ).filter( ( o ) => ! KEY || o.key === KEY );
		return all.length ? all : 'apply has not replaced anything on this page' + ( KEY ? ' for ' + KEY : '' );
	}
	last.seen = true; // a dry run read here may be applied
	return Object.assign( { done: true }, last.view );
} )();
