#!/usr/bin/env bash
# Scenario tests for extract-report.js and extract-details.js on a minimal fake DOM (needs node; no npm
# packages, no browser, no network). Each file is evaluated the way javascript_tool runs it: its body
# as an async function, with `document` and `location` supplied. Waits are made short by rewriting
# the TIMEOUT_MS / POLL_MS constants in the loaded source.
# Usage: bash test-extract.sh [path/to/extract-report.js] [path/to/extract-details.js]
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPORT="${1:-$HERE/extract-report.js}"
DETAILS="${2:-$HERE/extract-details.js}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; printf '%s\n' "$OUT" | sed 's/^/         | /' | head -10; }

command -v node >/dev/null 2>&1 || { echo "node is required"; exit 1; }

cat >"$W/harness.mjs" <<'EOF'
// node harness.mjs SCRIPT SCENARIO [NAME=VALUE ...]
// Prints one JSON line: {"ms": elapsed, "raw": the script's result, "out": raw parsed, "error": …}.
import fs from 'node:fs';

const [ , , file, scenario, ...overrides ] = process.argv;
const done = ( result ) => {
	console.log( JSON.stringify( result ) );
	process.exit( 0 );
};

let src = fs.readFileSync( file, 'utf8' );
const body = src.replace( /^await \( async/m, 'return await ( async' );
if ( body === src ) {
	done( { error: `no top-level "await ( async" in ${ file }` } );
}
src = body;
for ( const item of overrides ) {
	const at = item.indexOf( '=' );
	const name = item.slice( 0, at );
	const re = new RegExp( `const ${ name } = [^;]+;` );
	if ( ! re.test( src ) ) {
		done( { error: `no "const ${ name } = …;" to override in ${ file }` } );
	}
	src = src.replace( re, `const ${ name } = ${ item.slice( at + 1 ) };` );
}

const unexpected = ( where, sel ) => {
	throw new Error( `fake DOM: unexpected selector on ${ where }: ${ sel }` );
};

// One Lighthouse report root. spec: score, metrics {audit id: text}, rows (LCP breakdown durations),
// snippet (LCP element), audits [{id, passed, classes, display}].
const report = ( ff, spec ) => {
	const metrics = spec.metrics || {};
	const panel = {
		getAttribute: ( a ) => ( a === 'aria-labelledby' ? `${ ff }_tab` : null ),
	};
	const breakdown =
		spec.rows || spec.snippet
			? {
					querySelectorAll: ( sel ) =>
						sel === '.lh-details tbody tr'
							? ( spec.rows || [] ).map( ( t ) => ( {
									lastElementChild: { textContent: t },
							  } ) )
							: unexpected( 'breakdown', sel ),
					querySelector: ( sel ) =>
						sel === '.lh-node__snippet'
							? spec.snippet
								? { textContent: spec.snippet }
								: null
							: unexpected( 'breakdown', sel ),
			  }
			: null;
	const audits = ( spec.audits || [] ).map( ( a ) => ( {
		id: a.id,
		closest: ( sel ) =>
			sel === '.lh-clump--passed' ? ( a.passed ? {} : null ) : unexpected( 'audit', sel ),
		classList: { contains: ( c ) => ( a.classes || [] ).includes( c ) },
		querySelector: ( sel ) =>
			sel === '.lh-audit__display-text'
				? a.display
					? { textContent: a.display }
					: null
				: unexpected( 'audit', sel ),
	} ) );
	return {
		parentElement: {
			closest: ( sel ) => ( sel === '.lh-root' ? null : unexpected( 'parent', sel ) ),
		},
		closest: ( sel ) => ( sel === '[role=tabpanel]' ? panel : unexpected( 'report', sel ) ),
		querySelector: ( sel ) => {
			if ( sel === '.lh-metric .lh-metric__value' ) {
				return Object.keys( metrics ).length ? {} : null;
			}
			const m = sel.match( /^\.lh-metric#([a-z-]+) \.lh-metric__value$/ );
			if ( m ) {
				return m[ 1 ] in metrics ? { textContent: metrics[ m[ 1 ] ] } : null;
			}
			if ( sel === 'a.lh-gauge__wrapper[href="#performance"] .lh-gauge__percentage' ) {
				return spec.score === undefined ? null : { textContent: spec.score };
			}
			if ( sel === '.lh-audit#lcp-breakdown-insight' ) {
				return breakdown;
			}
			return unexpected( 'report', sel );
		},
		querySelectorAll: ( sel ) =>
			sel === '.lh-category#performance .lh-audit' ? audits : unexpected( 'report', sel ),
	};
};

const JA = {
	'first-contentful-paint': '1.1 秒',
	'largest-contentful-paint': '10.5 秒',
	'total-blocking-time': '1,260 ミリ秒',
	'cumulative-layout-shift': '0.001',
	'speed-index': '\n  2.5 秒  \n',
};
const EN = {
	'first-contentful-paint': '0.4 s',
	'largest-contentful-paint': '10.5 s',
	'total-blocking-time': '850 ms',
	'cumulative-layout-shift': '0.25',
	'speed-index': '1,200 ms',
};
const mobile = () => report( 'mobile', { score: '75', metrics: JA } );
const desktop = () => report( 'desktop', { score: '98', metrics: EN } );
const AUDITS = [
	{ id: 'render-blocking-insight', passed: true, display: 'Est savings of 300 ms' },
	{ id: 'diagnostics', classes: [ 'lh-audit--informative' ] },
	{ id: 'font-display-insight', classes: [ 'lh-audit--notapplicable' ] },
	{ id: 'image-delivery-insight', display: 'Est savings of 287 KiB' },
	{ id: 'dom-size' },
];

// Each scenario: roots(elapsed ms) and the page text.
const SCENARIOS = {
	// The page text around the two capture times, as both UIs showed them on 2026-12-15: PSI's own
	// line (to the second) comes first, Lighthouse's "Captured at" (to the minute in English) later.
	parse: {
		roots: () => [ mobile(), desktop() ],
		text: '2026/11/24 12:13:22 に作成したレポート\nCaptured at 2026年11月24日 12:13 JST\n',
	},
	'captured-en': {
		roots: () => [ mobile(), desktop() ],
		text: 'Report from Nov 24, 2026, 12:13:22 PM\nCaptured at Nov 24, 2026, 12:13 PM GMT+9\nInitial page load\n',
	},
	// Lighthouse's line comes first: still PSI's line, wherever it is on the page.
	'captured-en-order': {
		roots: () => [ mobile(), desktop() ],
		text: 'Captured at Nov 24, 2026, 12:13 PM GMT+9\nReport from Nov 24, 2026, 12:13:22 PM\n',
	},
	'captured-lighthouse-only': {
		roots: () => [ mobile(), desktop() ],
		text: 'Captured at Nov 24, 2026, 12:13 PM GMT+9\n',
	},
	// A date in the page's own text, before PSI's line, in either UI.
	'captured-site-date-en': {
		roots: () => [ mobile(), desktop() ],
		text: 'Notice 2026/11/20 09:00 updated\nReport from Nov 24, 2026, 12:13:22 PM\nCaptured at Nov 24, 2026, 12:13 PM GMT+9\n',
	},
	'captured-site-report-en': {
		roots: () => [ mobile(), desktop() ],
		text: 'Weekly Report from Nov 20, 2026, 9:00 AM published\nReport from Nov 24, 2026, 12:13:22 PM\n',
	},
	'captured-mid-line-ja': {
		roots: () => [ mobile(), desktop() ],
		text: 'お知らせ 2026/11/20 09:00 に作成したレポート\n2026/11/24 12:13:22 に作成したレポート\n',
	},
	'captured-mid-line-lighthouse': {
		roots: () => [ mobile(), desktop() ],
		text: 'Note: Captured at Nov 20, 2026, 9:00 AM GMT+9 (old)\nCaptured at Nov 24, 2026, 12:13 PM GMT+9\n',
	},
	'captured-site-date-ja': {
		roots: () => [ mobile(), desktop() ],
		text: '2026/11/20 09:00 お知らせ\n2026/11/24 12:13:22 に作成したレポート\n',
	},
	// More text after the time on PSI's line, and a narrow no-break space before PM.
	'captured-en-trailing': {
		roots: () => [ mobile(), desktop() ],
		text: 'Report from Nov 24, 2026, 12:13:22\u202fPM Copy link\n',
	},
	'captured-ja-lighthouse-only': {
		roots: () => [ mobile(), desktop() ],
		text: 'Captured at 2026年11月24日 12:13 JST\n',
	},
	'error-page': {
		roots: () => [],
		text: 'PageSpeed Insights\nLighthouse returned error: NO_FCP. The page did not paint any content.\n',
	},
	unresolved: {
		roots: () => [],
		text: 'https://example.com/ を解決できません。URL が有効かどうかを確認してください。\n',
	},
	'never-desktop': { roots: () => [ mobile() ], text: '' },
	late: { roots: ( t ) => ( t < 250 ? [] : [ mobile(), desktop() ] ), text: '' },
	// Desktop shows its score and three metrics first, the rest at 250 ms.
	'partial-then-complete': {
		roots: ( t ) => [
			mobile(),
			t < 250
				? report( 'desktop', {
						score: '98',
						metrics: {
							'first-contentful-paint': EN[ 'first-contentful-paint' ],
							'largest-contentful-paint': EN[ 'largest-contentful-paint' ],
							'speed-index': EN[ 'speed-index' ],
						},
				  } )
				: desktop(),
		],
		text: '',
	},
	// Desktop has all five metrics but never its score.
	'partial-forever': { roots: () => [ mobile(), report( 'desktop', { metrics: EN } ) ], text: '' },
	'stale-error-line': {
		roots: () => [ mobile(), desktop() ],
		text: 'Lighthouse returned error: FAILED_DOCUMENT_REQUEST (an earlier analysis)\n',
	},
	'lcp-image': {
		roots: () => [
			report( 'mobile', {
				score: '75',
				metrics: JA,
				rows: [ '20 ms', '1,200 ミリ秒', '0.5 秒', '130 ms' ],
				snippet: '<img class="hero" src="https://example.com/hero.webp" alt="">',
				audits: AUDITS,
			} ),
		],
	},
	'lcp-text': {
		roots: () => [
			report( 'mobile', {
				score: '75',
				metrics: JA,
				rows: [ '600 ms', '2,400 ms' ],
				snippet: '<h1 class="hero__title">',
			} ),
		],
	},
	'lcp-three': {
		roots: () => [ report( 'mobile', { score: '75', metrics: JA, rows: [ '600 ms', '1.2 s', '90 ms' ] } ) ],
	},
	'snippet-query': {
		roots: () => [
			report( 'mobile', {
				score: '75',
				metrics: JA,
				rows: [ '20 ms', '1,200 ms', '480 ms', '130 ms' ],
				snippet:
					'<img src="https://example.com/wp-content/uploads/hero.jpg?resize=800%2C600&amp;ssl=1" srcset="https://example.com/a.jpg?w=300 300w, https://example.com/a.jpg?w=600 600w" alt="">',
			} ),
		],
	},
	'two-reports': {
		roots: () => [
			report( 'mobile', { score: '75', metrics: JA, rows: [ '20 ms', '1 s', '2 s', '3 s' ] } ),
			report( 'desktop', { score: '98', metrics: EN, rows: [ '10 ms', '40 ms' ] } ),
		],
	},
	'not-rendered': { roots: () => [] },
	many: {
		roots: () => [
			report( 'mobile', {
				score: '75',
				metrics: JA,
				audits: Array.from( { length: 60 }, ( _, i ) => ( {
					id: `some-long-audit-identifier-${ i }`,
					display: 'Est savings of 12 KiB',
				} ) ),
			} ),
		],
	},
};

const sc = SCENARIOS[ scenario ];
if ( ! sc ) {
	done( { error: `unknown scenario ${ scenario }` } );
}
const started = Date.now();
const document = {
	querySelectorAll: ( sel ) =>
		sel === '.lh-root' ? sc.roots( Date.now() - started ) : unexpected( 'document', sel ),
	body: {
		get innerText() {
			return sc.text || '';
		},
	},
};
const location = { pathname: '/analysis/https-example-com/abc123' };

const AsyncFunction = ( async () => {} ).constructor;
try {
	const raw = await new AsyncFunction( 'document', 'location', src )( document, location );
	let out = null;
	try {
		out = JSON.parse( raw );
	} catch ( e ) {}
	done( { ms: Date.now() - started, raw, out, error: null } );
} catch ( e ) {
	done( { ms: Date.now() - started, error: String( e && e.message ) } );
}
EOF

# run SCRIPT SCENARIO [NAME=VALUE ...]: the harness's JSON line in $OUT.
run() { OUT="$(node "$W/harness.mjs" "$@" 2>&1)"; }
# is NAME EXPR EXPECTED: the JavaScript EXPR over d (the harness's line), as JSON, equals EXPECTED.
is() {
	local got
	got="$(node -e 'try { const d = JSON.parse(process.argv[1]); console.log(JSON.stringify(eval(process.argv[2]))); } catch (e) { console.log("error: " + e.message); }' "$OUT" "$2" 2>&1)"
	if [ "$got" = "$3" ]; then ok "$1"; else bad "$1 (got $got, expected $3)"; fi
}
# took NAME LOW HIGH: the evaluation took LOW <= ms < HIGH.
took() {
	local ms
	ms="$(node -e 'try { const d = JSON.parse(process.argv[1]); console.log(typeof d.ms === "number" ? d.ms : -1); } catch (e) { console.log(-1); }' "$OUT" 2>&1)"
	if [ "$ms" -ge "$2" ] 2>/dev/null && [ "$ms" -lt "$3" ]; then ok "$1 (${ms} ms)"; else bad "$1 (took $ms ms, expected $2 to below $3)"; fi
}

echo "extract-report.js"

run "$REPORT" parse
is "Japanese units: 秒, ミリ秒 with a thousands separator, CLS" "d.out.mobile" '{"score":75,"fcp":1100,"lcp":10500,"tbt":1260,"cls":0.001,"si":2500}'
is "English units: s, 10.5 s, ms with a thousands separator, CLS" "d.out.desktop" '{"score":98,"fcp":400,"lcp":10500,"tbt":850,"cls":0.25,"si":1200}'
is "both reports read: no error" "d.out.error" "null"
is "report path without a query string" "d.out.reportPath" '"/analysis/https-example-com/abc123"'
is "capture time from the Japanese UI" "d.out.capturedAt" '"2026/11/24 12:13:22"'
took "rendered reports are read without waiting" 0 1000

run "$REPORT" captured-en
is "capture time from the English UI, to the second" "d.out.capturedAt" '"Report from Nov 24, 2026, 12:13:22 PM"'

run "$REPORT" captured-en-order
is "PSI's own line wins over an earlier Captured at" "d.out.capturedAt" '"Report from Nov 24, 2026, 12:13:22 PM"'

run "$REPORT" captured-lighthouse-only
is "Captured at (minutes) only when there is no report line" "d.out.capturedAt" '"Captured at Nov 24, 2026, 12:13 PM GMT+9"'

run "$REPORT" captured-site-date-en
is "English UI: a date in the page text does not win over Report from" "d.out.capturedAt" '"Report from Nov 24, 2026, 12:13:22 PM"'

run "$REPORT" captured-site-report-en
is "English UI: Report from counts only at the start of a line" "d.out.capturedAt" '"Report from Nov 24, 2026, 12:13:22 PM"'

run "$REPORT" captured-mid-line-ja
is "Japanese UI: PSI's line counts only at the start of a line" "d.out.capturedAt" '"2026/11/24 12:13:22"'

run "$REPORT" captured-mid-line-lighthouse
is "Captured at counts only at the start of a line" "d.out.capturedAt" '"Captured at Nov 24, 2026, 12:13 PM GMT+9"'

run "$REPORT" captured-site-date-ja
is "Japanese UI: a date in the page text does not win over PSI's line" "d.out.capturedAt" '"2026/11/24 12:13:22"'

run "$REPORT" captured-en-trailing
# Compared in JavaScript: JSON.stringify writes U+202F as the character itself.
is "Report from stops at AM/PM (U+202F before it)" "d.out.capturedAt === 'Report from Nov 24, 2026, 12:13:22\u202fPM'" "true"

run "$REPORT" captured-ja-lighthouse-only
is "Japanese UI without PSI's line: Captured at" "d.out.capturedAt" '"Captured at 2026年11月24日 12:13 JST"'

run "$REPORT" error-page
is "Lighthouse error page is reported" "d.out.error" '"Lighthouse returned error: NO_FCP. The page did not paint any content."'
is "error page: no report values" "[d.out.mobile, d.out.desktop]" "[null,null]"
took "error page returns at once (real 40 s timeout)" 0 1000

run "$REPORT" unresolved
is "unresolvable URL is reported" "d.out.error" '"https://example.com/ を解決できません。URL が有効かどうかを確認してください。"'
took "unresolvable URL returns at once (real 40 s timeout)" 0 1000

# 1000 is not a multiple of 700, as 40000 is not of 3000: the last sleep must be cut short.
run "$REPORT" never-desktop TIMEOUT_MS=1000 POLL_MS=700
is "timeout names the missing report" "d.out.error" '"timed out after 1s waiting for: desktop"'
is "timeout keeps the report that rendered" "[d.out.mobile.score, d.out.desktop]" "[75,null]"
took "timeout returns within TIMEOUT_MS" 950 1150

run "$REPORT" late TIMEOUT_MS=3000 POLL_MS=100
is "reports that render later are waited for" "[d.out.error, d.out.mobile.score, d.out.desktop.score]" "[null,75,98]"
took "reports that render later are read on the next poll" 250 1000

run "$REPORT" partial-then-complete TIMEOUT_MS=3000 POLL_MS=100
is "a partly rendered report is waited for until complete" "[d.out.error, d.out.desktop]" '[null,{"score":98,"fcp":400,"lcp":10500,"tbt":850,"cls":0.25,"si":1200}]'
took "a partly rendered report does not end the wait" 250 1000

run "$REPORT" partial-forever TIMEOUT_MS=1000 POLL_MS=700
is "a report still partial at the timeout is an error" "d.out.error" '"timed out after 1s waiting for: desktop"'
is "a report still partial at the timeout is not read" "[d.out.mobile.score, d.out.desktop]" "[75,null]"
took "a report still partial at the timeout returns within TIMEOUT_MS" 950 1150

run "$REPORT" stale-error-line
is "an error-like line does not fail a run whose reports were read" "d.out.error" "null"
is "an error-like line: both reports still read" "[d.out.mobile.score, d.out.desktop.score]" "[75,98]"

echo "extract-details.js"

run "$DETAILS" lcp-image
is "image LCP: four subparts by name" "d.out.lcpBreakdown" '{"ttfb":20,"loadDelay":1200,"loadTime":500,"renderDelay":130}'
is "image LCP: no unnamed rows" "'lcpRows' in d.out" "false"
is "LCP element snippet" "d.out.lcpElement" '"<img class=\"hero\" src=\"https://example.com/hero.webp\" alt=\"\">"'
is "insights skip passed, informative and not applicable audits" "d.out.insights" '["image-delivery-insight 287 KiB","dom-size"]'

run "$DETAILS" lcp-text
is "text LCP: two subparts are TTFB and render delay" "d.out.lcpBreakdown" '{"ttfb":600,"renderDelay":2400}'

run "$DETAILS" lcp-three
is "other row counts: no named breakdown" "d.out.lcpBreakdown" "null"
is "other row counts: durations as lcpRows" "d.out.lcpRows" "[600,1200,90]"

run "$DETAILS" snippet-query
is "LCP element without query strings (removed before the 120-character cut)" "d.out.lcpElement" '"<img src=\"https://example.com/wp-content/uploads/hero.jpg\" srcset=\"https://example.com/a.jpg 300w, https://example.com/a"'
is "no question mark anywhere in the result" "d.raw.includes('?')" "false"

run "$DETAILS" two-reports "FORM_FACTOR='desktop'"
is "FORM_FACTOR desktop reads the desktop report" "[d.out.formFactor, d.out.lcpBreakdown]" '["desktop",{"ttfb":10,"renderDelay":40}]'

run "$DETAILS" not-rendered
is "no report yet says so" "d.out" '{"formFactor":"mobile","error":"report not rendered yet"}'

run "$DETAILS" many
is "a long result is cut to fit" "[d.raw.length <= 950, d.out.truncated, d.out.insights.length > 0]" "[true,true,true]"

echo ""
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
