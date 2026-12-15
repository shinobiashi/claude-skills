// PageSpeed Insights diagnostics for one form factor (Claude in Chrome).
//
// Paste this whole file into `javascript_tool` on a pagespeed.web.dev
// analysis tab whose reports have finished rendering (run extract-report.js
// first). Change FORM_FACTOR on the next line to 'desktop' for the other
// report. It evaluates to one short line of JSON:
//
//   {"formFactor":"mobile","lcpBreakdown":{"ttfb":20,"loadDelay":1200,
//    "loadTime":480,"renderDelay":130},"lcpElement":"<img …",
//    "insights":["image-delivery-insight 287 KiB","unused-css-rules 270 KiB",…]}
//
// `lcpBreakdown` has four subparts for an image LCP element and only two
// (ttfb, renderDelay) for a text one, which has nothing to load. With any
// other number of rows the durations come back unnamed, in table order, as
// `lcpRows` instead. `lcpElement` is the element's HTML with query strings
// removed (javascript_tool blocks results that contain one).
//
// `insights` lists the audits in the performance category that are neither
// passed nor informative, by audit id plus the displayed savings. Output is
// capped at about 950 characters because javascript_tool truncates longer
// results.
//
// Durations are read in the Japanese and the English UI only: a UI with a
// decimal comma ("1,2 s") would be read as 12 seconds without an error, so
// open the report with "&hl=en" (or "&hl=ja") in such a browser.

// Wrapped in an async function so that running it twice on the same page
// does not redeclare top-level constants in the REPL.
await ( async () => {
	const FORM_FACTOR = 'mobile';
	const LIMIT = 950;

	const report = [ ...document.querySelectorAll( '.lh-root' ) ]
		.filter( ( el ) => ! el.parentElement.closest( '.lh-root' ) )
		.find( ( el ) => {
			const panel = el.closest( '[role=tabpanel]' );
			return (
				panel &&
				( panel.getAttribute( 'aria-labelledby' ) || '' ).startsWith(
					FORM_FACTOR
				)
			);
		} );

	const toMs = ( text ) => {
		const m = ( text || '' ).replace( /,/g, '' ).match( /([\d.]+)\s*(ミリ秒|ms|秒|s)?/ );
		if ( ! m ) {
			return null;
		}
		const value = parseFloat( m[ 1 ] );
		return /ミリ秒|ms/.test( m[ 2 ] || '' )
			? Math.round( value )
			: Math.round( value * 1000 );
	};

	let out;
	if ( ! report ) {
		out = { formFactor: FORM_FACTOR, error: 'report not rendered yet' };
	} else {
		const breakdown = report.querySelector( '.lh-audit#lcp-breakdown-insight' );
		// Rows are TTFB, load delay, load time, render delay for an image, and
		// TTFB, render delay for text. The rows are not labelled by id, so the
		// count decides which.
		const ms = breakdown
			? [ ...breakdown.querySelectorAll( '.lh-details tbody tr' ) ].map( ( tr ) =>
					toMs( tr.lastElementChild ? tr.lastElementChild.textContent : '' )
			  )
			: [];
		const node = breakdown && breakdown.querySelector( '.lh-node__snippet' );
		let lcpBreakdown = null;
		if ( ms.length === 4 ) {
			lcpBreakdown = {
				ttfb: ms[ 0 ],
				loadDelay: ms[ 1 ],
				loadTime: ms[ 2 ],
				renderDelay: ms[ 3 ],
			};
		} else if ( ms.length === 2 ) {
			lcpBreakdown = { ttfb: ms[ 0 ], renderDelay: ms[ 1 ] };
		}
		const insights = [
			...report.querySelectorAll( '.lh-category#performance .lh-audit' ),
		]
			.filter(
				( a ) =>
					! a.closest( '.lh-clump--passed' ) &&
					! a.classList.contains( 'lh-audit--informative' ) &&
					! a.classList.contains( 'lh-audit--notapplicable' )
			)
			.map( ( a ) => {
				const display = (
					( a.querySelector( '.lh-audit__display-text' ) || {} ).textContent ||
					''
				)
					.replace( /^[^\d]*/, '' )
					.trim();
				return display ? `${ a.id } ${ display }` : a.id;
			} );
		out = { formFactor: FORM_FACTOR, lcpBreakdown };
		if ( ! lcpBreakdown && ms.length ) {
			out.lcpRows = ms;
		}
		// Drop every query string (src, srcset) before cutting the snippet.
		out.lcpElement = node
			? node.textContent.trim().replace( /\?[^"'\s<>]*/g, '' ).slice( 0, 120 )
			: null;
		out.insights = insights;
	}

	// Drop insights from the end until the line fits.
	let line = JSON.stringify( out );
	while ( line.length > LIMIT && out.insights && out.insights.length ) {
		out.insights.pop();
		out.truncated = true;
		line = JSON.stringify( out );
	}
	return line;
} )();
