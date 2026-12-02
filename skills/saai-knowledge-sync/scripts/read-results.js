// Run with javascript_tool after send-payload.js (step 2) started. While done is
// false, wait and run it again. When done, save the "lines" as a text file and
// give it to `kbtool.py apply`: one "file|id|status|same" per post the site took.
// same is true when the site kept the content exactly as sent, false when it
// changed it (kses, a filter), and - for a status-only send.
(() => {
	const state = window.__saaiKb;
	if ( ! state ) {
		return 'send-payload.js has not been started on this page';
	}
	const ok = state.results.filter( ( r ) => r.id );
	return {
		done: state.done,
		sent: state.results.length,
		total: state.total || null,
		failed: state.results.filter( ( r ) => ! r.id ),
		changedByTheSite: ok.filter( ( r ) => r.same === false ).map( ( r ) => r.file ),
		lines: state.done ? ok.map( ( r ) => [ r.file, r.id, r.status, r.same === null ? '-' : String( r.same ) ].join( '|' ) ) : [],
	};
})();
