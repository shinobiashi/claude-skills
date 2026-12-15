// Narration recording page. Runs on this computer only (127.0.0.1) and needs node and ffmpeg.
//
// Usage: node server.cjs <script> <takes dir> [--port 8760] [--title "Overview (English)"]
//                        [--target 290] [--limit 300] [--start <group or line id>] [--gap 0.15] [--no-open]
//   <script>     a Markdown script or a JSON list of lines (see takes.cjs). It is read again on every
//                page load, so a changed line shows up without a restart.
//   <takes dir>  where the takes are saved: <id>.wav is the voice only (the silence around it and the key
//                press that stops the recording are cut off), raw/<id>.wav the take as recorded, old/ earlier takes.
//   --target, --limit   seconds the whole narration should and must fit in; the page shows the projection.
//   --start      the group (or line) the page opens on, when nothing in it is recorded yet.
// The page opens in the browser. Stop the server with Ctrl+C.
//
// POST /api/take/<id> saves a take. The page sends the text it showed in X-Line-Text (URL-encoded); when the
// script has changed that line since, nothing is saved (409) and the page shows the new text to record.
// Without the header, the take is saved with the line's text as the script has it now.
const fs = require('fs');
const http = require('http');
const path = require('path');
const { execFile } = require('child_process');
const takes = require('./takes.cjs');

const argv = process.argv.slice(2);
const option = (name, fallback) => {
  const i = argv.indexOf('--' + name);
  return i < 0 ? fallback : argv.splice(i, 2)[1];
};
const flag = (name) => {
  const i = argv.indexOf('--' + name);
  if (i >= 0) argv.splice(i, 1);
  return i >= 0;
};
const PORT = Number(option('port', 8760));
const TITLE = option('title', '');
const TARGET = Number(option('target', 0));
const LIMIT = Number(option('limit', 0));
const START = option('start', '');
const GAP = Number(option('gap', takes.GAP));
const NO_OPEN = flag('no-open');
const [SCRIPT, DIR] = argv.map((a) => path.resolve(a));
if (!SCRIPT || !DIR) {
  console.error('Usage: node server.cjs <script> <takes dir> [--port 8760] [--title T] [--target S] [--limit S] [--start G] [--gap 0.15] [--no-open]');
  process.exit(2);
}
// Fail now, not on the first page load, if the script cannot be read or holds nothing to read.
if (!takes.readLines(SCRIPT).length) {
  console.error('No narration lines in ' + SCRIPT + ' (Markdown: "> " lines under "## 1. Heading"; JSON: [{ "id", "text" }])');
  process.exit(2);
}
fs.mkdirSync(DIR, { recursive: true });

function state() {
  const lines = takes.readLines(SCRIPT);
  const s = takes.status(lines, DIR, GAP);
  // --start names a group as the script has it ("2" in a JSON script; a number also stands for the Markdown
  // group "02"), or a line id, which the page matches as it is.
  const startKey = (START && takes.resolveGroup(lines, START)) || START;
  return {
    title: TITLE || path.basename(SCRIPT), folder: DIR, unit: s.unit, measured: s.measured, perMinute: s.perMinute,
    total: s.total, target: TARGET, limit: LIMIT, start: startKey,
    lines: s.rows.map((r) => ({ id: r.id, group: r.group, groupTitle: r.groupTitle, text: r.text, unit: r.unit, count: r.count, recorded: r.recorded, stale: r.stale, length: r.length, projected: r.projected, version: r.version })),
  };
}

const send = (res, status, type, body) => {
  res.writeHead(status, { 'Content-Type': type, 'Cache-Control': 'no-store' });
  res.end(body);
};
const json = (res, status, body) => send(res, status, 'application/json; charset=utf-8', JSON.stringify(body));
// Only this recorder's own page may talk to the server: no other site, no other name for this address, and
// no other web app on this computer (another port on localhost is another origin).
const HOSTS = ['localhost', '127.0.0.1'].flatMap((h) => (PORT === 80 ? [h, h + ':80'] : [h + ':' + PORT]));
const ORIGINS = HOSTS.map((h) => 'http://' + h);
const allowed = (req) => HOSTS.includes(req.headers.host) && (req.headers.origin === undefined || ORIGINS.includes(req.headers.origin));

http
  .createServer(async (req, res) => {
    const url = new URL(req.url, 'http://localhost');
    try {
      if (!allowed(req)) return json(res, 403, { error: 'forbidden' });
      if (req.method === 'GET' && url.pathname === '/') return send(res, 200, 'text/html; charset=utf-8', fs.readFileSync(path.join(__dirname, 'index.html')));
      if (req.method === 'GET' && url.pathname === '/api/state') return json(res, 200, state());
      const audio = /^\/audio\/([A-Za-z0-9_-]+)\.wav$/.exec(url.pathname);
      if (req.method === 'GET' && audio) {
        const file = path.join(DIR, audio[1] + '.wav');
        if (!fs.existsSync(file)) return send(res, 404, 'text/plain; charset=utf-8', 'Not found');
        return send(res, 200, 'audio/wav', fs.readFileSync(file));
      }
      const take = /^\/api\/take\/([A-Za-z0-9_-]+)$/.exec(url.pathname);
      if (req.method === 'POST' && take) {
        let shown;
        try {
          shown = req.headers['x-line-text'] === undefined ? undefined : decodeURIComponent(req.headers['x-line-text']);
        } catch (e) {
          return json(res, 400, { error: 'X-Line-Text is not URL-encoded' });
        }
        const chunks = [];
        let size = 0;
        for await (const c of req) {
          size += c.length;
          if (size > 200 * 1024 * 1024) return json(res, 413, { error: 'too large' });
          chunks.push(c);
        }
        // The script as it is now, after the upload: the text saved with the take must be the text that was read.
        const line = takes.readLines(SCRIPT).find((l) => l.id === take[1]);
        if (!line) return json(res, 404, { error: 'unknown line' });
        if (shown !== undefined && shown !== line.text) return json(res, 409, { error: 'the script has changed since this line was shown: nothing was saved', text: line.text });
        fs.mkdirSync(path.join(DIR, 'raw'), { recursive: true });
        const upload = path.join(DIR, 'raw', line.id + '.upload');
        fs.writeFileSync(upload, Buffer.concat(chunks));
        try {
          return json(res, 200, takes.saveTake(DIR, line, upload));
        } finally {
          fs.rmSync(upload, { force: true });
        }
      }
      send(res, 404, 'text/plain; charset=utf-8', 'Not found');
    } catch (e) {
      json(res, 500, { error: String(e.message || e) });
    }
  })
  .on('error', (e) => {
    console.error(e.code === 'EADDRINUSE' ? 'Port ' + PORT + ' is in use: pass another one with --port' : e.message);
    process.exit(1);
  })
  .listen(PORT, '127.0.0.1', () => {
    const address = 'http://localhost:' + PORT + '/';
    console.log('Narration recorder: ' + address);
    console.log('Script: ' + SCRIPT);
    console.log('Saving to ' + DIR);
    const opener = { darwin: 'open', linux: 'xdg-open' }[process.platform];
    if (!NO_OPEN && opener) execFile(opener, [address], () => {});
  });
