#!/usr/bin/env bash
# Scenario tests for replace-in-posts.js in Playwright's Chromium (no network: the admin page and the
# REST API are fakes served with page.route). Each section of the script is run the way javascript_tool
# runs it: CDP Runtime.evaluate with top-level await (replMode). Bodies with \r\n are served as JSON, so
# the line breaks reach the script as stored.
# Usage: bash test-replace-in-posts.sh [path/to/replace-in-posts.js]
# PLAYWRIGHT_DIR: the playwright package (default: ~/Dev/Japanized-for-WooCommerce/node_modules/playwright).
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/replace-in-posts.js}"
PLAYWRIGHT_DIR="${PLAYWRIGHT_DIR:-$HOME/Dev/Japanized-for-WooCommerce/node_modules/playwright}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

echo "replace-in-posts.js"
command -v node >/dev/null 2>&1 || { echo "  FAIL - node is required"; exit 1; }
if [ ! -f "$PLAYWRIGHT_DIR/package.json" ]; then
	echo "  FAIL - playwright is not found at $PLAYWRIGHT_DIR (set PLAYWRIGHT_DIR)"
	exit 1
fi
[ -f "$SCRIPT" ] || { echo "  FAIL - no script at $SCRIPT"; exit 1; }

cat >"$W/harness.cjs" <<'EOF'
// node harness.cjs PLAYWRIGHT_DIR SCRIPT
const fs = require( 'node:fs' );
const crypto = require( 'node:crypto' );
const { chromium } = require( process.argv[ 2 ] );
const SOURCE = fs.readFileSync( process.argv[ 3 ], 'utf8' );

let pass = 0;
let fail = 0;
const check = ( name, ok, detail ) => {
	if ( ok ) {
		pass++;
		console.log( '  ok   - ' + name );
	} else {
		fail++;
		console.log( '  FAIL - ' + name );
		if ( detail !== undefined ) {
			String( typeof detail === 'string' ? detail : JSON.stringify( detail, null, 1 ) )
				.split( '\n' )
				.slice( 0, 12 )
				.forEach( ( l ) => console.log( '         | ' + l ) );
		}
	}
};

// One section of the script ("find", "replace", "results"), with its settings replaced.
const section = ( name, settings ) => {
	const lines = SOURCE.split( '\n' );
	const start = lines.findIndex( ( l ) => l.trim() === '// ---- ' + name + ' ----' );
	if ( start < 0 ) {
		throw new Error( 'no "// ---- ' + name + ' ----" section in the script' );
	}
	let end = lines.findIndex( ( l, i ) => i > start && /^\/\/ ---- .* ----$/.test( l.trim() ) );
	if ( end < 0 ) {
		end = lines.length;
	}
	let src = lines.slice( start + 1, end ).join( '\n' );
	for ( const [ key, value ] of Object.entries( settings || {} ) ) {
		const re = new RegExp( '\\bconst ' + key + ' = [^;]*;' );
		if ( ! re.test( src ) ) {
			throw new Error( 'no "const ' + key + ' = …;" in the ' + name + ' section' );
		}
		src = src.replace( re, () => 'const ' + key + ' = ' + JSON.stringify( value ) + ';' );
	}
	return src;
};

const ORIGIN = 'https://example.test';
const NONCE = 'n0nce';
const TYPES = {
	post: { slug: 'post', rest_base: 'posts', rest_namespace: 'wp/v2' },
	page: { slug: 'page', rest_base: 'pages', rest_namespace: 'wp/v2' },
	attachment: { slug: 'attachment', rest_base: 'media', rest_namespace: 'wp/v2' },
	nav_menu_item: { slug: 'nav_menu_item', rest_base: 'menu-items', rest_namespace: 'wp/v2' },
	wp_block: { slug: 'wp_block', rest_base: 'blocks', rest_namespace: 'wp/v2' },
	wp_template: { slug: 'wp_template', rest_base: 'templates', rest_namespace: 'wp/v2' },
	wp_template_part: { slug: 'wp_template_part', rest_base: 'template-parts', rest_namespace: 'wp/v2' },
	wp_navigation: { slug: 'wp_navigation', rest_base: 'navigation', rest_namespace: 'wp/v2' },
	wp_font_family: { slug: 'wp_font_family', rest_base: 'font-families', rest_namespace: 'wp/v2' },
	product: { slug: 'product', rest_base: 'product', rest_namespace: 'wp/v2' },
	saai_kb: { slug: 'saai_kb', rest_base: 'saai_kb', rest_namespace: 'wp/v2' },
	myplugin_item: { slug: 'myplugin_item', rest_base: 'items', rest_namespace: 'myplugin/v1' },
};

const CLASSIC =
	'<p>See <a href="https://shop.test/kb/api-setup/">API の設定方法</a> for details.</p>\n' +
	'<p>Also read <a href="https://shop.test/kb/license/">License</a>.</p>\n';
const BLOCKS =
	'<!-- wp:paragraph -->\r\n<p>Read <a href="https://shop.test/kb/install/">インストール</a> first.</p>\r\n<!-- /wp:paragraph -->\r\n\r\n' +
	'<!-- wp:paragraph -->\r\n<p>Old page: <a href="https://shop.test/old-guide/">the guide</a></p>\r\n<!-- /wp:paragraph -->';

// posts: { base: [ post ] }; a post is { id, slug, status, title, content, excerpt } (raw strings).
const basePosts = () => ( {
	product: [
		{ id: 101, slug: 'pro', status: 'publish', title: 'Pro', content: CLASSIC, excerpt: 'Short: <a href="https://shop.test/kb/start/">docs</a>' },
		{ id: 102, slug: 'blocks', status: 'publish', title: 'Blocks', content: BLOCKS, excerpt: '' },
		{ id: 103, slug: 'draft-one', status: 'draft', title: 'Draft', content: '<p>/kb/a and /kb/b</p>', excerpt: '' },
	],
	pages: [ { id: 7, slug: 'moved', status: 'publish', title: 'Moved from /kb/', content: '<p>Nothing here.</p>', excerpt: '' } ],
	posts: [ { id: 5, slug: 'upper', status: 'publish', title: 'Upper', content: '<p>See /KB/ (upper case).</p>', excerpt: '' } ],
	saai_kb: [],
	blocks: [],
	navigation: [],
} );

// A fake site: the admin page, and the REST API over an in-memory store.
const makeSite = ( opts = {} ) => {
	const site = {
		posts: opts.posts || basePosts(),
		types: opts.types || TYPES,
		root: opts.restRoute ? ORIGIN + '/?rest_route=/' : ORIGIN + '/wp-json/',
		requests: [],
		opts,
	};
	const find = ( base, id ) => ( site.posts[ base ] || [] ).find( ( p ) => p.id === id );
	// _fields as WordPress reads it: top-level names and "field.sub"; _links only when asked for.
	const asJson = ( base, p, edit, fields ) => {
		const field = ( v ) => ( edit && ! ( opts.noRaw || [] ).includes( base ) ? { raw: v, rendered: v } : { rendered: v } );
		// WordPress compacts the api.w.org relations to "wp:" CURIEs (WP_REST_Server::get_compact_response_links).
		const self = [ { href: site.root + 'wp/v2/' + base + '/' + p.id } ];
		const links = { self };
		if ( edit && ! opts.noUnfiltered ) {
			if ( opts.fullRels ) {
				links[ 'https://api.w.org/action-unfiltered-html' ] = self;
			} else {
				links[ 'wp:action-unfiltered-html' ] = self;
				links.curies = [ { name: 'wp', href: 'https://api.w.org/{rel}', templated: true } ];
			}
		}
		const data = { id: p.id, slug: p.slug, status: p.status, link: ORIGIN + '/' + base + '/' + p.slug + '/', title: field( p.title ), content: field( p.content ), excerpt: field( p.excerpt ), _links: links };
		if ( ! fields ) {
			return data;
		}
		const out = {};
		for ( const f of fields.split( ',' ) ) {
			const [ top, sub ] = f.split( '.' );
			if ( ! ( top in data ) ) {
				continue;
			}
			if ( sub === undefined ) {
				out[ top ] = data[ top ];
			} else if ( data[ top ] && sub in data[ top ] ) {
				out[ top ] = Object.assign( out[ top ] || {}, { [ sub ]: data[ top ][ sub ] } );
			}
		}
		return out;
	};
	site.handle = async ( route ) => {
		const req = route.request();
		const url = new URL( req.url() );
		const json = ( status, body, headers ) => route.fulfill( { status, contentType: 'application/json; charset=UTF-8', headers: headers || {}, body: JSON.stringify( body ) } );
		let restPath = null;
		if ( url.pathname.startsWith( '/wp-json/' ) ) {
			restPath = url.pathname.slice( '/wp-json'.length );
		} else if ( url.searchParams.has( 'rest_route' ) ) {
			restPath = url.searchParams.get( 'rest_route' );
		}
		if ( restPath === null ) {
			const settings = opts.noSettings ? '' : '<script>var wpApiSettings = ' + JSON.stringify( { root: site.root, nonce: NONCE, versionString: 'wp/v2/' } ).replace( /\//g, '\\/' ) + ';</script>';
			return route.fulfill( { status: 200, contentType: 'text/html; charset=UTF-8', body: '<!DOCTYPE html><html><head><title>Products</title>' + settings + '</head><body class="wp-admin"><div id="wpwrap"><h1 class="wp-heading-inline">Products</h1></div></body></html>' } );
		}
		const q = Object.fromEntries( url.searchParams );
		const body = req.postData();
		site.requests.push( { method: req.method(), via: url.searchParams.has( 'rest_route' ) ? 'rest_route' : 'path', path: restPath, query: q, body: body ? JSON.parse( body ) : null } );
		if ( opts.delayMs ) {
			await new Promise( ( r ) => setTimeout( r, opts.delayMs ) );
		}
		if ( req.headers()[ 'x-wp-nonce' ] !== NONCE ) {
			return json( 403, { code: 'rest_cookie_invalid_nonce' } );
		}
		if ( restPath === '/wp/v2/types' ) {
			return json( 200, site.types );
		}
		let m = /^\/wp\/v2\/([a-z0-9_-]+)$/.exec( restPath );
		if ( m && req.method() === 'GET' ) {
			const base = m[ 1 ];
			if ( ( opts.failList || {} )[ base ] ) {
				return json( opts.failList[ base ], { code: 'internal_server_error' } );
			}
			if ( ! site.posts[ base ] ) {
				return json( 404, { code: 'rest_no_route' } );
			}
			const s = ( q.search || '' ).toLowerCase();
			const list = site.posts[ base ].filter( ( p ) => ( q.status === 'any' ? p.status !== 'trash' : p.status === 'publish' ) && ( ! s || [ p.title, p.content, p.excerpt ].some( ( v ) => v.toLowerCase().includes( s ) ) ) );
			const per = Number( q.per_page || 10 );
			const page = Number( q.page || 1 );
			const pages = Math.max( 1, Math.ceil( list.length / per ) );
			return json( 200, list.slice( ( page - 1 ) * per, page * per ).map( ( p ) => asJson( base, p, q.context === 'edit', q._fields ) ), { 'X-WP-Total': String( list.length ), 'X-WP-TotalPages': String( pages ) } );
		}
		m = /^\/wp\/v2\/([a-z0-9_-]+)\/(\d+)$/.exec( restPath );
		if ( m ) {
			const base = m[ 1 ];
			const key = base + '/' + m[ 2 ];
			const p = find( base, Number( m[ 2 ] ) );
			if ( ! p ) {
				return json( 404, { code: 'rest_post_invalid_id' } );
			}
			if ( req.method() === 'GET' ) {
				if ( ( opts.failRead || {} )[ key ] ) {
					opts.failRead[ key ]--;
					return json( 503, { code: 'service_unavailable' } );
				}
				if ( opts.beforeRead ) {
					opts.beforeRead( key, p, site );
				}
				return json( 200, asJson( base, p, q.context === 'edit', q._fields ) );
			}
			if ( ( opts.failPost || {} )[ key ] ) {
				return json( opts.failPost[ key ], { code: 'rest_cannot_edit' } );
			}
			const sent = JSON.parse( body );
			for ( const f of [ 'content', 'excerpt', 'title' ] ) {
				if ( typeof sent[ f ] === 'string' ) {
					p[ f ] = opts.normalizeCrlf ? sent[ f ].replace( /\r\n/g, '\n' ) : sent[ f ];
				}
			}
			if ( typeof sent.status === 'string' ) {
				p.status = sent.status;
			}
			if ( ( opts.statusAfter || {} )[ key ] ) {
				p.status = opts.statusAfter[ key ];
			}
			return json( 200, asJson( base, p, true ) );
		}
		return json( 404, { code: 'rest_no_route' } );
	};
	return site;
};

let browser;
const open = async ( site ) => {
	const page = await browser.newPage();
	await page.route( ORIGIN + '/**', site.handle );
	await page.goto( ORIGIN + '/wp-admin/edit.php?post_type=product' );
	const cdp = await page.context().newCDPSession( page );
	const run = async ( name, settings ) => {
		const r = await cdp.send( 'Runtime.evaluate', { expression: section( name, settings ), replMode: true, awaitPromise: true, returnByValue: true } );
		if ( r.exceptionDetails ) {
			return { thrown: r.exceptionDetails.exception ? r.exceptionDetails.exception.description : r.exceptionDetails.text };
		}
		return r.result.value;
	};
	return { page, run };
};
const posts = ( site, method ) => site.requests.filter( ( r ) => r.method === method );
const hit = ( view, key ) => ( view && view.hits ? view.hits.find( ( h ) => h.key === key ) : undefined );
const skip = ( view, key ) => ( view && view.skipped ? view.skipped.find( ( s ) => s.key === key ) : undefined );
const post = ( view, key ) => ( view && view.posts ? view.posts.find( ( p ) => p.key === key ) : undefined );
const sha = ( s ) => crypto.createHash( 'sha256' ).update( s, 'utf8' ).digest( 'hex' );

const API_OLD = 'https://shop.test/kb/api-setup/';
const API_NEW = 'https://shop.test/docs/license-activation/';
const INSTALL_OLD = 'https://shop.test/kb/install/';
const INSTALL_NEW = 'https://shop.test/docs/install/';
const GUIDE_OLD = 'https://shop.test/old-guide/';
const GUIDE_NEW = 'https://shop.test/docs/guide/';

const scenarios = {
	async find() {
		const site = makeSite();
		const { run } = await open( site );
		const v = await run( 'find', { NEEDLE: '/kb/', TYPES: [ 'product', 'pages', 'posts' ] } );
		const pro = hit( v, 'product/101' );
		check( 'find counts the string in the content and the excerpt', pro && pro.content === 2 && pro.excerpt === 1 && pro.title === 0, v );
		check( 'find gives the key as <rest base>/<id>, with the slug, status and link', pro && pro.slug === 'pro' && pro.status === 'publish' && pro.link === ORIGIN + '/product/pro/', pro );
		check(
			'find shows the text around each place',
			pro && pro.at.length === 3 && pro.at[ 0 ].field === 'content' && pro.at[ 0 ].before.endsWith( 'href="https://shop.test' ) && pro.at[ 0 ].after.startsWith( 'api-setup/">API' ) && pro.at[ 2 ].field === 'excerpt',
			pro && pro.at
		);
		check( 'find includes drafts (asks for any status)', hit( v, 'product/103' ) && hit( v, 'product/103' ).content === 2 && site.requests.filter( ( r ) => r.path === '/wp/v2/product' ).every( ( r ) => r.query.status === 'any' && r.query.context === 'edit' ), v );
		check( 'find counts the string in a title', hit( v, 'pages/7' ) && hit( v, 'pages/7' ).title === 1 && hit( v, 'pages/7' ).content === 0, v );
		check( 'find lists a post the site search matched but the exact string is not in', v && v.elsewhere.length === 1 && v.elsewhere[ 0 ].key === 'posts/5' && ! hit( v, 'posts/5' ), v && v.elsewhere );
		check( 'find adds up the posts and the places', v && v.done === true && v.found === 7 && v.hits.length === 4 && v.searched.join() === 'product,pages,posts', v && { found: v.found, hits: v.hits.length, searched: v.searched } );
		check( 'find sends nothing', posts( site, 'POST' ).length === 0 );
		const asked = site.requests.filter( ( r ) => /^\/wp\/v2\/(product|pages|posts)$/.test( r.path ) ).map( ( r ) => ( r.query._fields || '' ).split( ',' ) );
		check( 'find asks for the raw fields only (asking for content whole renders it)', asked.length === 3 && asked.every( ( f ) => f.includes( 'content.raw' ) && f.includes( 'excerpt.raw' ) && f.includes( 'title.raw' ) && ! f.includes( 'content' ) && ! f.includes( 'title' ) ), asked );
	},

	async 'find-every-type'() {
		const site = makeSite( { failList: { blocks: 500 }, noRaw: [ 'navigation' ], posts: Object.assign( basePosts(), { navigation: [ { id: 9, slug: 'nav', status: 'publish', title: 'Nav', content: '/kb/', excerpt: '' } ] } ) } );
		const { run } = await open( site );
		const v = await run( 'find', { NEEDLE: '/kb/' } );
		const skipped = ( v && v.notSearched ? v.notSearched : [] ).map( ( t ) => t.type ).sort().join();
		check( 'find searches every wp/v2 post type by default', v && v.searched.join() === 'posts,pages,navigation,product,saai_kb', v && v.searched );
		check( 'find lists the types it does not search, with the reason', skipped === 'font-families,items,media,menu-items,template-parts,templates' && v.notSearched.find( ( t ) => t.type === 'menu-items' ).why.includes( 'menu' ), v && v.notSearched );
		check( 'find reports a type that failed, not as 0 posts', v && v.errors.length === 1 && v.errors[ 0 ].type === 'blocks' && v.errors[ 0 ].http === 500, v && v.errors );
		check( 'find reports a type that gives no raw content', v && v.noContent.join() === 'navigation', v && v.noContent );
	},

	async 'find-pages'() {
		const many = [];
		for ( let i = 1; i <= 120; i++ ) {
			many.push( { id: i, slug: 'p' + i, status: i % 2 ? 'publish' : 'private', title: 'P' + i, content: '<a href="/kb/x">x</a>', excerpt: '' } );
		}
		const site = makeSite( { posts: { posts: many } } );
		const { run } = await open( site );
		const v = await run( 'find', { NEEDLE: '/kb/', TYPES: [ 'posts' ] } );
		check( 'find follows X-WP-TotalPages to the last page', v && v.hits && v.hits.length === 120 && v.posts === 120, v && { hits: v.hits && v.hits.length, posts: v.posts } );
		check( 'find asks for 100 posts a page', site.requests.filter( ( r ) => r.path === '/wp/v2/posts' ).map( ( r ) => r.query.per_page + ':' + r.query.page ).join() === '100:1,100:2' );
	},

	async 'find-rest-route'() {
		const site = makeSite( { restRoute: true } );
		const { run } = await open( site );
		const v = await run( 'find', { NEEDLE: '/kb/', TYPES: [ 'product' ] } );
		check( 'find works with a ?rest_route= REST root', v && v.hits && v.hits.length === 3 && site.requests.every( ( r ) => r.via === 'rest_route' && r.query.search === '/kb/' ), v );
		const d = await run( 'replace', { PLAN: { 'product/102': [ [ INSTALL_OLD, INSTALL_NEW ] ] } } );
		const a = await run( 'replace', { PLAN: { 'product/102': [ [ INSTALL_OLD, INSTALL_NEW ] ] }, APPLY: true } );
		check( 'replace works with a ?rest_route= REST root', d && d.posts.length === 1 && a && a.lines && a.lines.join() === 'product/102|200|publish|true|0' && site.requests.every( ( r ) => r.via === 'rest_route' ), { d, a } );
	},

	async 'find-refuses'() {
		const site = makeSite();
		const { run } = await open( site );
		const bad = [ 'href="https://shop.test/kb/', 'kb install', 'a,b', 'a+b', '-kb', '/kb/%e3%82%a4/', '/kb/%E3/', 'a\\b', 'kb/<a', 'kb/>', '?a=1&b=2', '', 'shop.test/kb--old/' ];
		const out = [];
		for ( const n of bad ) {
			out.push( await run( 'find', { NEEDLE: n, TYPES: [ 'product' ] } ) );
		}
		check( 'find refuses a string WordPress search would split or exclude', out.slice( 0, 5 ).every( ( o ) => typeof o === 'string' && o.startsWith( 'refused' ) ) && typeof out[ 11 ] === 'string' && out[ 11 ].startsWith( 'set NEEDLE' ), out );
		check( 'find refuses a string the REST API would change (%xx, a backslash, < or >)', out.slice( 5, 10 ).every( ( o ) => typeof o === 'string' && o.startsWith( 'refused' ) ), out.slice( 5, 10 ) );
		check( 'find refuses &, which block attributes store as \\u0026', typeof out[ 10 ] === 'string' && out[ 10 ].startsWith( 'refused' ) && out[ 10 ].includes( 'u0026' ), out[ 10 ] );
		check( 'find refuses --, which block attributes store as \\u002d\\u002d', typeof out[ 12 ] === 'string' && out[ 12 ].startsWith( 'refused' ) && out[ 12 ].includes( 'u002d' ), out[ 12 ] );
		check( 'find asks the site nothing for a refused string', site.requests.length === 0, site.requests );
		const fine = await run( 'find', { NEEDLE: '%/kb/', TYPES: [ 'product' ] } );
		check( 'find takes a percent sign that is not an octet', fine && fine.done === true, fine );
		const hyphen = await run( 'find', { NEEDLE: 'shop.test/kb/api-keys/', TYPES: [ 'product' ] } );
		check( 'find takes a single hyphen inside the string', hyphen && hyphen.done === true, hyphen );
	},

	async 'dry-run'() {
		const site = makeSite();
		const { run } = await open( site );
		const v = await run( 'replace', {
			PLAN: {
				'product/101': [ [ API_OLD, API_NEW ] ],
				'product/102': [ [ INSTALL_OLD, INSTALL_NEW ], [ GUIDE_OLD, GUIDE_NEW ] ],
			},
		} );
		const p = post( v, 'product/101' );
		const c = p && p.changes[ 0 ];
		check( 'a dry run sends nothing', posts( site, 'POST' ).length === 0 && v && v.done === true && v.apply === false && ! v.error && v.posts.length === 2 && ! v.lines, v );
		check( 'a dry run shows the text before and after', c && c.field === 'content' && c.was.includes( API_OLD + '">API' ) && c.now.includes( API_NEW + '">API' ) && ! c.now.includes( API_OLD ), c );
		check( 'a dry run shows the link text and both destinations', c && c.linkText === 'API の設定方法' && c.hrefBefore === API_OLD && c.hrefAfter === API_NEW, c );
		check( 'a dry run shows every pair of a post, in order', post( v, 'product/102' ) && post( v, 'product/102' ).changes.map( ( x ) => x.pair + ':' + x.linkText ).join() === '1:インストール,2:the guide', post( v, 'product/102' ) );
		check( 'a dry run says how many old strings would be left', p && p.leftAfter === 0 && ! p.note && v.skipped.length === 0, v );
		check( 'a dry run says what to do next', v && typeof v.next === 'string' && v.next.includes( 'APPLY = true' ) && v.next.includes( '2 posts' ), v && v.next );
	},

	async 'not-once'() {
		const site = makeSite();
		const { run } = await open( site );
		const v = await run( 'replace', {
			PLAN: {
				'product/103': [ [ '/kb/', '/docs/' ] ],
				'product/101': [ [ API_OLD, API_NEW ], [ 'https://shop.test/kb/missing/', '/docs/missing/' ] ],
				'product/102': [ [ INSTALL_OLD, INSTALL_NEW ] ],
			},
		} );
		const twice = skip( v, 'product/103' );
		const none = skip( v, 'product/101' );
		check( 'a post with a pair found twice is skipped, with the reason', twice && twice.reasons.length === 1 && twice.reasons[ 0 ].includes( 'found 2 times' ) && twice.reasons[ 0 ].includes( 'content 2' ), twice );
		check( 'a post with a pair found nowhere is skipped as a whole, with the reason', none && none.reasons.length === 1 && none.reasons[ 0 ].startsWith( 'pair 2' ) && none.reasons[ 0 ].includes( 'found 0 times' ) && ! post( v, 'product/101' ), v );
		check( 'the other posts of the plan go on', post( v, 'product/102' ) && v.posts.length === 1, v );
		const a = await run( 'replace', {
			PLAN: {
				'product/103': [ [ '/kb/', '/docs/' ] ],
				'product/101': [ [ API_OLD, API_NEW ], [ 'https://shop.test/kb/missing/', '/docs/missing/' ] ],
				'product/102': [ [ INSTALL_OLD, INSTALL_NEW ] ],
			},
			APPLY: true,
		} );
		const sent = posts( site, 'POST' ).map( ( r ) => r.path );
		check( 'apply sends only the posts whose every pair is found once', sent.join() === '/wp/v2/product/102' && a && a.lines.length === 1 && a.skipped.length === 2, { sent, a } );
		check( 'a skipped post is left as it was', site.posts.product[ 2 ].content === '<p>/kb/a and /kb/b</p>' && site.posts.product[ 0 ].content === CLASSIC );
	},

	async 'bad-pairs'() {
		const site = makeSite();
		const { run } = await open( site );
		const v = await run( 'replace', {
			PLAN: {
				'product/101': [ [ API_OLD, API_OLD ] ],
				'product/102': [ [ '', 'x' ] ],
				'product/103': [ [ '/kb/a', '/docs/a', 'title' ] ],
				'pages/7': [ 'just a string' ],
				'product/abc': [ [ 'a', 'b' ] ],
				'product/999': [ [ 'a', 'b' ] ],
			},
		} );
		const why = ( k ) => ( skip( v, k ) ? skip( v, k ).reasons.join( ' / ' ) : '' );
		check( 'a pair whose old and new strings are the same is refused', why( 'product/101' ).includes( 'the same' ), why( 'product/101' ) );
		check( 'an empty old string is refused', why( 'product/102' ).includes( 'empty' ), why( 'product/102' ) );
		check( 'a field other than content or excerpt is refused', why( 'product/103' ).includes( 'not content or excerpt' ), why( 'product/103' ) );
		check( 'a pair that is not [ old, new ] is refused', why( 'pages/7' ).includes( '[ old, new ]' ), why( 'pages/7' ) );
		check( 'a key that is not <rest base>/<id> is refused', why( 'product/abc' ).includes( 'product/123' ), why( 'product/abc' ) );
		check( 'a post the site cannot give is skipped with the HTTP status', why( 'product/999' ).includes( 'HTTP 404' ), why( 'product/999' ) );
		check( 'nothing of a refused plan is sent or kept', v && v.posts.length === 0 && posts( site, 'POST' ).length === 0, v );
		const overlap = await run( 'replace', { PLAN: { 'product/101': [ [ 'https://shop.test/kb/api', 'https://shop.test/docs/api' ], [ 'kb/api-setup/">API', 'docs/x/">API' ] ] } } );
		check( 'pairs that overlap are refused', skip( overlap, 'product/101' ) && skip( overlap, 'product/101' ).reasons[ 0 ].includes( 'overlap' ), overlap );
		const none = await run( 'replace', { PLAN: {} } );
		check( 'an empty plan is refused', typeof none === 'string' && none.startsWith( 'set PLAN' ), none );
	},

	async 'counts-in-the-original'() {
		// Swapping two destinations: after pair 1, pair 2's old string is there twice. Counted in the
		// post as stored, each pair is found once, and the new text is built from those positions.
		const LICENSE_OLD = 'https://shop.test/kb/license/';
		const site = makeSite();
		const { run } = await open( site );
		const plan = { 'product/101': [ [ API_OLD, LICENSE_OLD ], [ LICENSE_OLD, API_OLD ] ] };
		const v = await run( 'replace', { PLAN: plan } );
		check( 'the pairs are counted in the post as stored, not after the earlier pairs', post( v, 'product/101' ) && v.skipped.length === 0 && post( v, 'product/101' ).leftAfter === 2, v );
		const a = await run( 'replace', { PLAN: plan, APPLY: true } );
		const sent = posts( site, 'POST' )[ 0 ];
		const swapped = CLASSIC.split( API_OLD ).join( '\u0000' ).split( LICENSE_OLD ).join( API_OLD ).split( '\u0000' ).join( LICENSE_OLD );
		check( 'two links can swap their destinations', sent && sent.body.content === swapped && a.lines[ 0 ] === 'product/101|200|publish|true|2', { sent, a } );
	},

	async 'dollar'() {
		const site = makeSite();
		const { run } = await open( site );
		const plan = { 'product/102': [ [ GUIDE_OLD, 'https://shop.test/docs/?a=$&b=$1' ] ] };
		const v = await run( 'replace', { PLAN: plan } );
		const c = post( v, 'product/102' ) && post( v, 'product/102' ).changes[ 0 ];
		check( 'a new string with $& and $1 is shown as written', c && c.now.includes( 'https://shop.test/docs/?a=$&b=$1"' ), c );
		await run( 'replace', { PLAN: plan, APPLY: true } );
		const sent = posts( site, 'POST' )[ 0 ];
		check( 'a new string with $& and $1 is sent as written', sent && sent.body.content === BLOCKS.split( GUIDE_OLD ).join( 'https://shop.test/docs/?a=$&b=$1' ), sent && sent.body );
	},

	async 'link-text'() {
		// "İ" is one UTF-16 unit and lower-cases to two: positions in a lower-cased copy are off.
		const p = basePosts();
		p.pages[ 0 ].content = '<p>İSTANBUL İZMİR <a class="x"\nhref="https://shop.test/kb/tr/"><strong>Türkçe</strong>  rehber</a> and <a href="https://shop.test/kb/en/">EN</a></p>';
		const site = makeSite( { posts: p } );
		const { run } = await open( site );
		const v = await run( 'replace', { PLAN: { 'pages/7': [ [ 'https://shop.test/kb/tr/', 'https://shop.test/docs/tr/' ], [ ' and ', ' or ' ] ] } } );
		const c = post( v, 'pages/7' ) ? post( v, 'pages/7' ).changes : [];
		check( 'the link text is read from the right place after characters that change length in lower case', c.length === 2 && c[ 0 ].linkText === 'Türkçe rehber' && c[ 0 ].hrefAfter === 'https://shop.test/docs/tr/', c );
		check( 'a change outside a link has no link text', c.length === 2 && c[ 1 ].linkText === null && c[ 1 ].hrefBefore === null, c );
	},

	async 'still-found'() {
		const site = makeSite();
		const { run } = await open( site );
		const plan = { 'product/101': [ [ API_OLD, API_OLD + 'v2/' ] ] };
		const v = await run( 'replace', { PLAN: plan } );
		const p = post( v, 'product/101' );
		check( 'a dry run warns when a new string contains its old one', p && p.leftAfter === 1 && typeof p.note === 'string' && p.note.includes( 'still found 1 times' ), p );
		const a = await run( 'replace', { PLAN: plan, APPLY: true } );
		check( 'apply counts the old strings the site still has', a && a.lines[ 0 ] === 'product/101|200|publish|true|1' && a.stillFound.join() === 'product/101', a );
		const again = await run( 'replace', { PLAN: plan, APPLY: true } );
		check( 'a second apply without a new dry run is refused (it would replace again)', typeof again === 'string' && again.startsWith( 'refused' ) && posts( site, 'POST' ).length === 1 && ! site.posts.product[ 0 ].content.includes( 'v2/v2/' ), again );
	},

	async 'left-in-excerpt'() {
		// A pair with no field, found in the excerpt only: what is left is counted there too.
		const START = 'https://shop.test/kb/start/';
		const site = makeSite();
		const { run } = await open( site );
		const plan = { 'product/101': [ [ START, START + 'v2/' ] ] };
		const v = await run( 'replace', { PLAN: plan } );
		const a = await run( 'replace', { PLAN: plan, APPLY: true } );
		check( 'the old strings left are counted in the excerpt for a pair without a field', post( v, 'product/101' ) && post( v, 'product/101' ).leftAfter === 1 && a && a.lines[ 0 ] === 'product/101|200|publish|true|1', { v, a } );
	},

	async 'read-failed'() {
		const site = makeSite( { failRead: { 'product/101': 1 } } );
		const { run } = await open( site );
		const plan = { 'product/101': [ [ API_OLD, API_NEW ] ], 'product/102': [ [ INSTALL_OLD, INSTALL_NEW ] ] };
		const d = await run( 'replace', { PLAN: plan } );
		const a = await run( 'replace', { PLAN: plan, APPLY: true } );
		check( 'a post the dry run could not read is not sent by apply', skip( d, 'product/101' ) && skip( d, 'product/101' ).reasons[ 0 ].includes( 'HTTP 503' ) && skip( a, 'product/101' ) && skip( a, 'product/101' ).reasons[ 0 ].includes( 'did not show' ) && posts( site, 'POST' ).map( ( r ) => r.path ).join() === '/wp/v2/product/102', { d, a } );
	},

	async unfiltered() {
		const site = makeSite( { noUnfiltered: true } );
		const { run } = await open( site );
		const plan = { 'product/101': [ [ API_OLD, API_NEW ] ] };
		const d = await run( 'replace', { PLAN: plan } );
		const a = await run( 'replace', { PLAN: plan, APPLY: true } );
		check( 'a user who may not save unfiltered HTML is stopped at the dry run', skip( d, 'product/101' ) && skip( d, 'product/101' ).reasons[ 0 ].includes( 'unfiltered HTML' ) && d.posts.length === 0, d );
		check( 'and apply sends nothing', a && a.lines && a.lines.length === 0 && posts( site, 'POST' ).length === 0, a );
		const full = makeSite( { fullRels: true } );
		const f = await ( await open( full ) ).run( 'replace', { PLAN: plan } );
		check( 'the unfiltered_html link is also read under its full URI', f && f.posts && f.posts.length === 1 && f.skipped.length === 0, f );
	},

	async 'fields'() {
		const posts1 = basePosts();
		posts1.product[ 0 ].excerpt = 'Short: <a href="' + API_OLD + '">docs</a>';
		const site = makeSite( { posts: posts1 } );
		const { run } = await open( site );
		const both = await run( 'replace', { PLAN: { 'product/101': [ [ API_OLD, API_NEW ] ] } } );
		const why = skip( both, 'product/101' );
		check( 'a pair found once in the content and once in the excerpt counts twice', why && why.reasons[ 0 ].includes( 'found 2 times (content 1, excerpt 1)' ), both );
		const plan = { 'product/101': [ [ API_OLD, API_NEW, 'excerpt' ] ] };
		const v = await run( 'replace', { PLAN: plan } );
		check( 'a pair with a field is looked for in that field only', post( v, 'product/101' ) && post( v, 'product/101' ).changes[ 0 ].field === 'excerpt' && post( v, 'product/101' ).changes[ 0 ].linkText === 'docs', v );
		const a = await run( 'replace', { PLAN: plan, APPLY: true } );
		const sent = posts( site, 'POST' )[ 0 ];
		check( 'apply sends only the fields it changed', sent && Object.keys( sent.body ).join() === 'excerpt' && sent.body.excerpt === 'Short: <a href="' + API_NEW + '">docs</a>', sent && sent.body );
		check( 'the old string left in the other field is counted only for the fields of the pair', a && a.lines[ 0 ] === 'product/101|200|publish|true|0' && site.posts.product[ 0 ].content === CLASSIC, a );
	},

	async apply() {
		const site = makeSite();
		const { run } = await open( site );
		const plan = {
			'product/101': [ [ API_OLD, API_NEW ] ],
			'product/102': [ [ INSTALL_OLD, INSTALL_NEW ], [ GUIDE_OLD, GUIDE_NEW ] ],
		};
		const refused = await run( 'replace', { PLAN: plan, APPLY: true } );
		check( 'apply refuses a plan that had no dry run on the page', typeof refused === 'string' && refused.startsWith( 'refused' ) && site.requests.length === 0, refused );
		await run( 'replace', { PLAN: plan } );
		const other = await run( 'replace', { PLAN: { 'product/101': [ [ API_OLD, GUIDE_NEW ] ] }, APPLY: true } );
		check( 'apply refuses a plan other than the one of the last dry run', typeof other === 'string' && other.startsWith( 'refused' ) && posts( site, 'POST' ).length === 0, other );
		await run( 'replace', { PLAN: plan } );
		const a = await run( 'replace', { PLAN: plan, APPLY: true } );
		const sent = posts( site, 'POST' );
		const classic = sent.find( ( r ) => r.path === '/wp/v2/product/101' );
		const blocks = sent.find( ( r ) => r.path === '/wp/v2/product/102' );
		check( 'the classic body (\\n, no block comments) is sent changed only where the pair is', classic && classic.body.content === CLASSIC.split( API_OLD ).join( API_NEW ) && classic.body.content.includes( '</p>\n<p>' ), classic && classic.body );
		check( 'the block body keeps its \\r\\n line breaks', blocks && blocks.body.content === BLOCKS.split( INSTALL_OLD ).join( INSTALL_NEW ).split( GUIDE_OLD ).join( GUIDE_NEW ) && blocks.body.content.split( '\r\n' ).length === BLOCKS.split( '\r\n' ).length, blocks && JSON.stringify( blocks.body ) );
		check( 'apply sends no status', sent.every( ( r ) => ! ( 'status' in r.body ) ) );
		check( 'apply gives http, status, same and the old strings left for each post', a && a.done === true && a.lines.join() === 'product/101|200|publish|true|0,product/102|200|publish|true|0', a && a.lines );
		check( 'apply has nothing to warn about when the site kept everything', a && a.failed.length === 0 && a.statusChanged.length === 0 && a.changedByTheSite.length === 0 && a.stillFound.length === 0, a );
		check( 'apply reads each post with its links (to see unfiltered_html) and raw fields only', site.requests.filter( ( r ) => r.method === 'GET' && /\/\d+$/.test( r.path ) ).every( ( r ) => r.query._fields.split( ',' ).includes( '_links' ) && r.query._fields.split( ',' ).includes( 'content.raw' ) && ! r.query._fields.split( ',' ).includes( 'content' ) ) );
		const again = await run( 'replace', { PLAN: plan, APPLY: true } );
		check( 'one dry run allows one apply', typeof again === 'string' && again.startsWith( 'refused' ) && posts( site, 'POST' ).length === 2, again );
		const dry2 = await run( 'replace', { PLAN: plan } );
		check( 'a new dry run after the apply finds nothing left to send', dry2 && dry2.posts.length === 0 && dry2.skipped.length === 2 && dry2.next === 'nothing to send', dry2 );
	},

	async 'site-changes'() {
		const site = makeSite( { normalizeCrlf: true, statusAfter: { 'product/101': 'draft' }, failPost: { 'product/103': 403 } } );
		const { run } = await open( site );
		const plan = {
			'product/101': [ [ API_OLD, API_NEW ] ],
			'product/102': [ [ INSTALL_OLD, INSTALL_NEW ] ],
			'product/103': [ [ '/kb/a', '/docs/a' ] ],
		};
		await run( 'replace', { PLAN: plan } );
		const a = await run( 'replace', { PLAN: plan, APPLY: true } );
		check( 'same is false when the site changed the line breaks', a && a.lines.includes( 'product/102|200|publish|false|0' ) && a.changedByTheSite.join() === 'product/102', a );
		check( 'same stays true for a body the site kept (the line breaks were \\n)', a && a.lines.includes( 'product/101|200|publish>draft|true|0' ), a && a.lines );
		check( 'a status the site changed is reported', a && a.statusChanged.join() === 'product/101', a && a.statusChanged );
		check( 'a post the site refused is in failed, with the HTTP status', a && a.failed.length === 1 && a.failed[ 0 ].key === 'product/103' && a.failed[ 0 ].http === 403 && a.lines.length === 2, a && a.failed );
	},

	async 'changed-since-the-dry-run'() {
		let armed = false;
		const site = makeSite( {
			beforeRead: ( key, p ) => {
				if ( armed && key === 'product/101' ) {
					// The link text changes; the old string is still there once.
					p.content = p.content.replace( 'API の設定方法', 'Delete everything' );
				}
				if ( armed && key === 'product/102' ) {
					p.content = p.content + '<p>Added: <a href="' + INSTALL_OLD + '">again</a></p>';
				}
				if ( armed && key === 'pages/7' ) {
					p.excerpt = 'A new excerpt.';
				}
			},
		} );
		const { run } = await open( site );
		const plan = { 'product/101': [ [ API_OLD, API_NEW ] ], 'product/102': [ [ INSTALL_OLD, INSTALL_NEW ] ], 'pages/7': [ [ 'Nothing here', 'Something here' ] ] };
		const d = await run( 'replace', { PLAN: plan } );
		armed = true;
		const a = await run( 'replace', { PLAN: plan, APPLY: true } );
		const why = ( k ) => ( skip( a, k ) ? skip( a, k ).reasons[ 0 ] : '' );
		check( 'apply reads the post again and skips it when it changed since the dry run', d && d.posts.length === 3 && why( 'product/102' ).includes( 'changed since the dry run' ) && posts( site, 'POST' ).length === 0, { d, a } );
		check( 'a post that changed since the dry run is skipped even when the old string is still found once', why( 'product/101' ).includes( 'changed since the dry run' ), a );
		check( 'a post whose excerpt alone changed since the dry run is skipped', why( 'pages/7' ).includes( 'changed since the dry run' ), a );
	},

	async originals() {
		const site = makeSite();
		const { run } = await open( site );
		const none = await run( 'results', { SHOW: 'originals' } );
		check( 'results says when nothing has run on the page', typeof none === 'string' && none.startsWith( 'nothing has run' ), none );
		const plan = { 'product/101': [ [ API_OLD, API_NEW ] ], 'product/102': [ [ INSTALL_OLD, INSTALL_NEW ] ] };
		await run( 'replace', { PLAN: plan } );
		const before = await run( 'results', { SHOW: 'originals' } );
		check( 'a dry run keeps no originals', typeof before === 'string' && before.startsWith( 'apply has not replaced' ), before );
		await run( 'replace', { PLAN: plan, APPLY: true } );
		const o = await run( 'results', { SHOW: 'originals' } );
		check( 'originals gives the bodies as they were before apply', Array.isArray( o ) && o.length === 2 && o[ 0 ].key === 'product/101' && o[ 0 ].field === 'content' && o[ 0 ].text === CLASSIC && o[ 1 ].text === BLOCKS, o );
		check( 'originals gives the byte length and the sha256 of each body', Array.isArray( o ) && o.every( ( x ) => x.bytes === Buffer.byteLength( x.text, 'utf8' ) && x.sha256 === sha( x.text ) ), o );
		const one = await run( 'results', { SHOW: 'originals', KEY: 'product/102' } );
		check( 'originals can give one post', Array.isArray( one ) && one.length === 1 && one[ 0 ].text === BLOCKS, one );
		const s = await run( 'results' );
		check( 'results gives the last run again', s && s.done === true && s.kind === 'replace' && s.apply === true && s.lines.length === 2, s );
		const back = { 'product/101': [ [ API_NEW, API_OLD ] ] };
		await run( 'replace', { PLAN: back } );
		await run( 'replace', { PLAN: back, APPLY: true } );
		const two = await run( 'results', { SHOW: 'originals', KEY: 'product/101' } );
		check( 'the originals of a post sent twice are numbered by the apply they come from', Array.isArray( two ) && two.length === 2 && two[ 0 ].apply === 1 && two[ 0 ].text === CLASSIC && two[ 1 ].apply === 2 && two[ 1 ].text !== CLASSIC && two[ 1 ].text.includes( API_NEW ), two );
	},

	async background() {
		const site = makeSite( { delayMs: 300 } );
		const { page, run } = await open( site );
		const plan = { 'product/101': [ [ API_OLD, API_NEW ] ], 'product/102': [ [ INSTALL_OLD, INSTALL_NEW ] ] };
		const d = await run( 'replace', { PLAN: plan, WAIT_MS: 100 } );
		check( 'a run that takes longer than WAIT_MS returns done: false', d && d.done === false && d.kind === 'replace', d );
		const busy = await run( 'find', { NEEDLE: '/kb/', TYPES: [ 'product' ] } );
		const busy2 = await run( 'replace', { PLAN: plan } );
		check( 'find and replace refuse to start while a run is going', typeof busy === 'string' && busy.startsWith( 'refused' ) && typeof busy2 === 'string' && busy2.startsWith( 'refused' ), { busy, busy2 } );
		const mid = await run( 'results' );
		check( 'results shows a run that is still going', mid && mid.done === false, mid );
		await page.waitForFunction( () => window.__saaiReplace.runs[ 0 ].done, null, { timeout: 10000 } );
		const unread = await run( 'replace', { PLAN: plan, APPLY: true } );
		check( 'apply waits until the dry run has been read', typeof unread === 'string' && unread.startsWith( 'refused' ) && unread.includes( 'not been read' ), unread );
		const r = await run( 'results' );
		check( 'results reads the run once it is done', r && r.done === true && r.posts.length === 2 && posts( site, 'POST' ).length === 0, r );
		const a = await run( 'replace', { PLAN: plan, APPLY: true, WAIT_MS: 100 } );
		check( 'apply starts once the dry run was read in results', a && typeof a === 'object' && a.done === false, a );
		if ( a && a.done === false ) {
			const partial = await run( 'results', { SHOW: 'originals' } );
			check( 'originals are not given while apply is still sending', partial && typeof partial === 'object' && ! Array.isArray( partial ) && partial.done === false, partial );
			await page.waitForFunction( () => window.__saaiReplace.runs[ 1 ].done, null, { timeout: 10000 } );
		}
		const ra = await run( 'results' );
		check( 'apply goes on in the page after the section returned', a && a.done === false && ra && ra.lines && ra.lines.length === 2 && posts( site, 'POST' ).length === 2, ra );
		const all = await run( 'results', { SHOW: 'originals' } );
		check( 'originals are all there once apply is done', Array.isArray( all ) && all.length === 2, all );
	},

	async 'no-settings'() {
		const site = makeSite( { noSettings: true } );
		const { run } = await open( site );
		const f = await run( 'find', { NEEDLE: '/kb/' } );
		const r = await run( 'replace', { PLAN: { 'product/101': [ [ 'a', 'b' ] ] } } );
		check( 'a page without wpApiSettings is named, and nothing is asked', typeof f === 'string' && f.startsWith( 'no wpApiSettings' ) && typeof r === 'string' && r.startsWith( 'no wpApiSettings' ) && site.requests.length === 0, { f, r } );
	},
};

( async () => {
	browser = await chromium.launch();
	for ( const [ name, fn ] of Object.entries( scenarios ) ) {
		try {
			await fn();
		} catch ( e ) {
			check( name + ' (ran to the end)', false, e && e.stack ? e.stack : String( e ) );
		}
	}
	await browser.close();
	console.log( '' );
	console.log( pass + ' passed, ' + fail + ' failed' );
	process.exit( fail ? 1 : 0 );
} )().catch( ( e ) => {
	console.log( '  FAIL - the harness: ' + ( e && e.stack ? e.stack : e ) );
	process.exit( 1 );
} );
EOF

node "$W/harness.cjs" "$PLAYWRIGHT_DIR" "$SCRIPT"
