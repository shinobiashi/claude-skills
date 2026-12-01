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
// `insights` lists the audits in the performance category that are neither
// passed nor informative, by audit id plus the displayed savings. Output is
// capped at about 950 characters because javascript_tool truncates longer
// results.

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
		// Rows are TTFB, load delay, load time, render delay, in that order.
		const ms = breakdown
			? [ ...breakdown.querySelectorAll( '.lh-details tbody tr' ) ].map( ( tr ) =>
					toMs( tr.lastElementChild ? tr.lastElementChild.textContent : '' )
			  )
			: [];
		const node = breakdown && breakdown.querySelector( '.lh-node__snippet' );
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
		out = {
			formFactor: FORM_FACTOR,
			lcpBreakdown: ms.length
				? {
						ttfb: ms[ 0 ],
						loadDelay: ms[ 1 ],
						loadTime: ms[ 2 ],
						renderDelay: ms[ 3 ],
				  }
				: null,
			lcpElement: node ? node.textContent.trim().slice( 0, 120 ) : null,
			insights,
		};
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
