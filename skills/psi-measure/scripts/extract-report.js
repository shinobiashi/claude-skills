// PageSpeed Insights report extractor for Claude in Chrome.
//
// Paste this whole file into `javascript_tool` on a pagespeed.web.dev
// analysis tab (https://pagespeed.web.dev/analysis/...). It waits until both
// the mobile and the desktop report have rendered their score and all five
// metrics (up to TIMEOUT_MS; a report still incomplete then is reported as
// "timed out … waiting for: <form factor>"), then evaluates to ONE short line
// of JSON, which psi-median.py reads:
//
//   {"reportPath":"/analysis/<site>/<id>","capturedAt":"…","error":null,
//    "mobile":{"score":75,"fcp":1100,"lcp":10500,"tbt":60,"cls":0.001,"si":2500},
//    "desktop":{…}}
//
// Times are in milliseconds, CLS is unitless. Values are parsed from the
// rendered text, so both the Japanese ("1.1 秒", "60 ミリ秒") and the English
// ("1.1 s", "60 ms") UI work. Other languages are not supported: a UI with a
// decimal comma ("1,1 s") would be read as 11 seconds without an error, so
// open the analysis with "&hl=en" (or "&hl=ja") in such a browser.
//
// Keep the output short: javascript_tool truncates results at about 1,000
// characters, and it blocks results that contain a query string (so the
// report path is returned without one). Diagnostics come from
// extract-details.js instead.

// Wrapped in an async function so that running it twice on the same page
// does not redeclare top-level constants in the REPL.
await ( async () => {
	// javascript_tool aborts an evaluation after 45 seconds, so stay below it.
	// When this times out, run the script again on the same tab.
	const TIMEOUT_MS = 40000;
	const POLL_MS = 3000;
	const FORM_FACTORS = [ 'mobile', 'desktop' ];

	const reports = () =>
		[ ...document.querySelectorAll( '.lh-root' ) ].filter(
			( el ) => ! el.parentElement.closest( '.lh-root' )
		);

	// Each report sits in a tab panel labelled by "mobile_tab" / "desktop_tab".
	const formFactorOf = ( el ) => {
		const panel = el.closest( '[role=tabpanel]' );
		const label = ( panel && panel.getAttribute( 'aria-labelledby' ) ) || '';
		return FORM_FACTORS.find( ( ff ) => label.startsWith( ff ) ) || null;
	};

	// A panel counts only once the performance score and all five metrics are
	// there. A partly rendered one would end the wait with missing values and
	// no error, and extracting the same tab again would then be a duplicate.
	const METRIC_IDS = [
		'first-contentful-paint',
		'largest-contentful-paint',
		'total-blocking-time',
		'cumulative-layout-shift',
		'speed-index',
	];
	const complete = ( el ) =>
		!! el.querySelector(
			'a.lh-gauge__wrapper[href="#performance"] .lh-gauge__percentage'
		) &&
		METRIC_IDS.every( ( id ) =>
			el.querySelector( `.lh-metric#${ id } .lh-metric__value` )
		);

	const reportFor = ( ff ) =>
		reports().find( ( el ) => formFactorOf( el ) === ff && complete( el ) ) ||
		null;

	// Lighthouse errors, and PSI failing to reach the URL ("… を解決できません。
	// URL が有効かどうかを確認してください。", seen 2026-11-26 while the site was
	// up). Without the second pattern that run only ends as "timed out".
	const pageError = () => {
		const m = document.body.innerText.match(
			/Lighthouse[^\n]{0,80}(?:error|エラー)[^\n]{0,120}|[^\n]{0,80}を解決できません[^\n]{0,60}/i
		);
		return m ? m[ 0 ].trim().slice( 0, 200 ) : null;
	};

	// The last sleep is cut short so that the whole wait stays within
	// TIMEOUT_MS (40000 is not a multiple of POLL_MS).
	const started = Date.now();
	while ( FORM_FACTORS.some( ( ff ) => ! reportFor( ff ) ) && ! pageError() ) {
		const left = TIMEOUT_MS - ( Date.now() - started );
		if ( left <= 0 ) {
			break;
		}
		await new Promise( ( resolve ) =>
			setTimeout( resolve, Math.min( POLL_MS, left ) )
		);
	}

	// "1,200 ms" / "1.1 秒" / "60 ミリ秒" / "0.001" -> number (ms for times).
	const toNumber = ( text, isTime ) => {
		if ( text === null ) {
			return null;
		}
		const m = text.replace( /,/g, '' ).match( /([\d.]+)\s*(ミリ秒|ms|秒|s)?/ );
		if ( ! m ) {
			return null;
		}
		const value = parseFloat( m[ 1 ] );
		if ( ! isTime ) {
			return value;
		}
		return /ミリ秒|ms/.test( m[ 2 ] || '' )
			? Math.round( value )
			: Math.round( value * 1000 );
	};

	const readReport = ( el ) => {
		if ( ! el ) {
			return null;
		}
		const metric = ( id, isTime ) => {
			const v = el.querySelector( `.lh-metric#${ id } .lh-metric__value` );
			return v ? toNumber( v.textContent.trim(), isTime ) : null;
		};
		const gauge = el.querySelector(
			'a.lh-gauge__wrapper[href="#performance"] .lh-gauge__percentage'
		);
		return {
			score: gauge ? parseInt( gauge.textContent, 10 ) : null,
			fcp: metric( 'first-contentful-paint', true ),
			lcp: metric( 'largest-contentful-paint', true ),
			tbt: metric( 'total-blocking-time', true ),
			cls: metric( 'cumulative-layout-shift', false ),
			si: metric( 'speed-index', true ),
		};
	};

	const missing = FORM_FACTORS.filter( ( ff ) => ! reportFor( ff ) );
	// The time PSI made the report, to the second: the line "2026/12/15
	// 11:52:16 に作成したレポート" in the Japanese UI, "Report from Dec 15,
	// 2026, 11:52:16 AM" in the English one (seen 2026-12-15). psi-median.py
	// tells a reused result from a new run by it. Each pattern is the whole
	// form of that line from its start, so a date elsewhere on the page (the
	// site's own text) is not taken for it. Lighthouse's "Captured at …" line
	// (to the minute) is read only when PSI's line is not there.
	const text = document.body.innerText;
	const captured =
		text.match(
			/^[ \t]*(\d{4}\/\d{1,2}\/\d{1,2} \d{1,2}:\d{2}(?::\d{2})?)\s*に作成したレポート/m
		) ||
		text.match(
			/^[ \t]*(Report from [A-Z][a-z]{2,8}\.? \d{1,2}, \d{4},? \d{1,2}:\d{2}(?::\d{2})?\s?[AP]M)/m
		) ||
		text.match( /^[ \t]*(Captured at [^\n]{1,40})/m );

	// When both reports were read the run is good, even if an error-like line
	// appears somewhere else on the page.
	return JSON.stringify( {
		reportPath: location.pathname,
		capturedAt: captured ? captured[ 1 ].trim() : null,
		error: missing.length
			? pageError() ||
			  `timed out after ${ TIMEOUT_MS / 1000 }s waiting for: ${ missing.join( ', ' ) }`
			: null,
		mobile: readReport( reportFor( 'mobile' ) ),
		desktop: readReport( reportFor( 'desktop' ) ),
	} );
} )();
