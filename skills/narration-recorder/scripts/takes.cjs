// Narration takes: one recording per narration line. Shared by the recording page (server.cjs) and the edit.
//
// Usage:
//   node takes.cjs lines <script> [<group>]                     the lines as JSON
//   node takes.cjs check <script> <takes dir> [<group>]         a table of the takes, with warnings; changes nothing
//   node takes.cjs retrim <script> <takes dir> [<group>]        cuts the voice out of the raw takes again
//   node takes.cjs join  <script> <takes dir> <group> <out.wav> [--gap 0.15]
//       joins the takes of one group into <out.wav> and writes <out>.beats.json next to it: the length in
//       seconds of each line, including the gap after it. A screen recording paces its steps to the beats.
//
// <script> is one of:
//   - a Markdown script: "## 2. Title" starts group 02, and each "> " line under it is one narration line
//     (ids 02-01, 02-02, ...). Headings that do not start with a number end the group.
//   - a JSON file: [{ "id": "S00", "text": "...", "group": "Intro" }, ...] ("group" is optional).
// <group> is the group's name as the script has it ("2" in a JSON script); a number also picks the Markdown
// group it stands for ("2" for "02") when no group has exactly that name.
//
// <takes dir> holds <id>.wav (the voice only, 48 kHz mono), <id>.txt (the text that was read),
// raw/<id>.wav (the take as recorded) and old/<id>-<time>.wav (earlier takes).
// Needs node, ffmpeg and ffprobe. Nothing else.
const fs = require('fs');
const path = require('path');
const { execFileSync, spawnSync } = require('child_process');

const SAMPLE_RATE = 48000;
const LEAD = 0.15; // Seconds kept before the voice.
const TAIL = 0.3; // Seconds kept after the voice.
const GAP = 0.15; // Silence added after each take when takes are joined.
const BURST = 0.1; // A sound at the very start of a recording, no longer than this, is cut off.
const TICK = 0.04; // A recording opens with such a sound by itself, no longer than this (219 of 220 real takes).
const WAVE = 0.7; // A low sound from the very start that lasts longer is not the wave a recording opens with (0.62 s at most in 220 real takes).
const VOICE_BAND = 'highpass=f=80'; // Leaves out what is too low to be a voice.
const LOW_BAND = 'highpass=f=60,highpass=f=60,lowpass=f=300'; // Where a low voice is, and the opening wave is not.
const LOW_OVER = 14; // A sound this many dB over the room noise of LOW_BAND is more than the room.
const LOW_UNDER = 40; // And one that many dB under the voice there is not heard: the noise of a room that falls silent.
const PACE = { words: 140 / 60, chars: 6.5 }; // Units per second assumed until a take has been recorded.

const round = (n, d = 2) => Math.round(n * 10 ** d) / 10 ** d;
const pad = (n) => String(n).padStart(2, '0');

// How long a text is to read: words for text written with spaces, characters for Japanese and Chinese.
function measure(text) {
  if (/[\u3040-\u30ff\u3400-\u9fff]/.test(text)) {
    return { unit: 'chars', count: text.replace(/[\s、。，．,.!?！？「」『』（）()・…ー—-]/g, '').length };
  }
  return { unit: 'words', count: text.trim().split(/\s+/).filter(Boolean).length };
}

function groupKey(group) {
  return /^\d+$/.test(String(group)) ? pad(group) : String(group);
}

// The group a name picks out of the lines: the group of exactly that name first ("2" in a JSON script), then
// the Markdown group a number stands for ("2" for "02"). null when there is none.
function resolveGroup(lines, group) {
  const name = String(group);
  if (lines.some((l) => l.group === name)) return name;
  const alias = groupKey(name);
  return lines.some((l) => l.group === alias) ? alias : null;
}

function readLines(file, group) {
  const source = fs.readFileSync(file, 'utf8');
  let lines = [];
  if (/\.json$/i.test(file)) {
    lines = JSON.parse(source).map((l) => ({ id: String(l.id), group: l.group ? String(l.group) : '', groupTitle: l.group ? String(l.group) : '', text: String(l.text || l.narration || '').trim() }));
  } else {
    let current = null;
    let n = 0;
    for (const row of source.split('\n')) {
      const heading = /^## (\d+)\.\s+(.+?)\s*$/.exec(row);
      if (heading) {
        current = { key: pad(heading[1]), title: heading[1] + '. ' + heading[2] };
        n = 0;
      } else if (/^#{1,2} /.test(row)) {
        current = null;
      } else if (current && row.startsWith('> ') && row.slice(2).trim()) {
        n += 1;
        lines.push({ id: current.key + '-' + pad(n), group: current.key, groupTitle: current.title, text: row.slice(2).trim() });
      }
    }
  }
  for (const l of lines) {
    if (!/^[A-Za-z0-9_-]+$/.test(l.id)) throw new Error('Line id "' + l.id + '" in ' + file + ' may only hold letters, digits, "-" and "_"');
  }
  // Ids name files, and a disk that ignores case (as macOS's usually does) takes A1 and a1 for one file.
  const ids = lines.map((l) => l.id.toLowerCase());
  const at = ids.findIndex((id, i) => ids.indexOf(id) !== i);
  if (at >= 0) {
    const first = lines[ids.indexOf(ids[at])].id;
    throw new Error(first === lines[at].id ? 'Line id "' + first + '" appears twice in ' + file : 'Line ids "' + first + '" and "' + lines[at].id + '" in ' + file + ' differ only in case: on most Mac disks they would share one file');
  }
  if (group === undefined || group === null || group === '') return lines;
  const key = resolveGroup(lines, group);
  if (key === null) throw new Error('No narration lines for group ' + group + ' in ' + file);
  return lines.filter((l) => l.group === key);
}

const audioLength = (file) => Number(execFileSync('ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', file], { encoding: 'utf8' }).trim());

// Loudness of each 20 ms of a file (through an ffmpeg filter, if one is given), in dB, with the level that
// separates voice from room noise.
function levels(file, filter = 'anull') {
  const RATE = 16000;
  const WIN = 320;
  const pcm = execFileSync('ffmpeg', ['-v', 'error', '-i', file, '-af', filter, '-f', 's16le', '-ac', '1', '-ar', String(RATE), '-'], { maxBuffer: 1 << 28 });
  const samples = new Int16Array(pcm.buffer, pcm.byteOffset, Math.floor(pcm.length / 2));
  const db = [];
  let peak = 0;
  for (let i = 0; i + WIN <= samples.length; i += WIN) {
    let sum = 0;
    for (let j = 0; j < WIN; j++) {
      const v = samples[i + j] / 32768;
      sum += v * v;
      peak = Math.max(peak, Math.abs(v));
    }
    db.push(10 * Math.log10(sum / WIN + 1e-12));
  }
  const sorted = [...db].sort((a, b) => a - b);
  const noise = sorted[Math.floor(sorted.length * 0.1)] ?? -90;
  const voice = sorted[Math.floor(sorted.length * 0.9)] ?? -90;
  return { db, step: WIN / RATE, seconds: samples.length / RATE, noise, voice, threshold: Math.max(noise + 6, voice - 14), peak: 20 * Math.log10(peak + 1e-9) };
}

// The stretches of a file louder than its threshold, from the given 20 ms on. A gap under 0.12 s belongs to the
// stretch around it, and a stretch under 0.06 s is left out.
function loudRuns(l, first = 0, least = 0.06) {
  const runs = [];
  let run = null;
  l.db.forEach((v, i) => {
    if (i < first || v <= l.threshold) return;
    if (run && i * l.step - run.end < 0.12) run.end = (i + 1) * l.step;
    else runs.push((run = { start: i * l.step, end: (i + 1) * l.step }));
  });
  return runs.filter((r) => r.end - r.start >= least);
}

// Where the voice starts and ends in a take. voicedTo is where a quiet low voice from the very start ends (start when
// there is none): the levels a pause is looked for in do not show it.
//
// A recording opens with a step of the signal, 3 to 12 ms in, and then a slow wave that takes half a second
// to die away. It is far below hearing but as loud as a voice in the levels (220 real takes, from three sessions
// whose voices were up to 14 dB apart: -31 to -33 dB in every one). So the start is looked for with everything below a
// voice filtered out, which leaves a tick of a few hundredths of a second. Only a sound that short, and there
// from the first moment, is dropped. Anything later or longer may be a word ("So," and a breath)
// and is kept: a noise left in a take is heard when it is played back, a word cut from it is not.
function voiceBounds(file) {
  const l = levels(file);
  const h = levels(file, VOICE_BAND);
  const base = { seconds: l.seconds, noise: l.noise, voice: l.voice, peak: l.peak };
  // A dip under 0.05 s does not end the sound: the parts of a word are not each a noise.
  let burst = h.db[0] > h.threshold ? 1 : 0;
  for (let i = burst; burst && i < h.db.length && (i - burst) * h.step < 0.05; i++) if (h.db[i] > h.threshold) burst = i + 1;
  if (burst * h.step > BURST) burst = 0;
  const head = loudRuns(h, burst);
  if (!head.length) return { ...base, start: 0, end: l.seconds, burstEnd: 0, dropped: false, lastShort: false, voicedTo: 0, found: false };
  const all = loudRuns(l);
  const long = (r) => r.end - r.start;
  const lasting = (r) => long(r) > 0.15; // As long as a word: a thump or a click is shorter.
  // A low voice from the very start can be too short to be told from the opening wave by WAVE, and too quiet beside
  // the word after it to be over a threshold. In LOW_BAND the wave is gone after 0.06 s (220 real takes), so a sound
  // that is over the room noise there for as long as a word is kept. Only the time over it counts, not the gaps.
  const v = levels(file, LOW_BAND);
  const room = { ...v, threshold: Math.max(v.noise + LOW_OVER, v.voice - LOW_UNDER) };
  const murmur = loudRuns(room).find((r) => r.start < 0.05);
  const until = murmur ? Math.min(murmur.end, head[0].start) : 0;
  const murmured = v.db.filter((x, i) => x > room.threshold && i * v.step < until).length * v.step > 0.15;
  // The start is the earlier of the two readings: a low voice under a steady higher sound can be over the
  // threshold only with its low frequencies. Without the filter, what is there from the start is the opening
  // wave, unless it is too long for that.
  const opening = all.find((r) => r.start < 0.05);
  const low = all.find((r) => (r === opening ? Math.min(r.end, head[0].start) - r.start > WAVE : lasting(r)));
  const start = Math.min(head[0].start, low ? low.start : Infinity, murmured ? murmur.start : Infinity);
  // Sounds too short to be taken for the voice, before the margin: they are cut off, but check() tells. So it
  // does of what opens the recording, if nothing that is left is as long as a word (a key press).
  const opened = opening !== undefined && opening.end < head[0].start && !low && !murmured && !head.some(lasting);
  const dropped = opened || [...loudRuns(h, burst, 0), ...loudRuns(l, 0, 0).filter((r) => r.start >= 0.05)].some((r) => r.start < start - LEAD);
  // The end is the later of the two readings: a last syllable that fades out can be under the threshold in
  // one of them. A short sound right at the end, after a pause, may be the key press that stops the recording or
  // the last word ("-masu", "-ts"): in real takes the two overlap in length and in pitch (220 last words, 67 key
  // presses that can be measured), so it is kept, and check() tells. None of those key presses was loud enough to be
  // taken for the voice. The pause before it is one in both readings,
  // without the opening wave: it can last longer than a short first word.
  const spans = [];
  const voiced = all.filter((r) => r !== opening || r === low || r.end > WAVE);
  for (const r of [...voiced, ...head, ...(murmured ? [{ start: murmur.start, end: until }] : [])].filter((r) => r.end > start).sort((a, b) => a.start - b.start)) {
    const span = spans[spans.length - 1];
    if (span && r.start - span.end < 0.12) span.end = Math.max(span.end, r.end);
    else spans.push({ start: Math.max(r.start, start), end: r.end });
  }
  const last = spans[spans.length - 1];
  const lastShort = spans.length > 1 && l.seconds - last.end < 0.2 && long(last) < 0.3 && last.start - spans[spans.length - 2].end >= 0.2;
  return { ...base, start, end: Math.max(last.end, ...all.map((r) => r.end)), burstEnd: burst * h.step, dropped, lastShort, voicedTo: murmured ? until : start, found: true };
}

// The longest quiet stretch inside the voice, in seconds. Quiet in both readings: beside a low sound (a fan), a
// quiet voice is over the threshold only with the low frequencies filtered out.
function longestPause(file, from, to) {
  const l = levels(file);
  const h = levels(file, VOICE_BAND);
  let longest = 0;
  let run = 0;
  l.db.forEach((v, i) => {
    const t = i * l.step;
    if (t < from || t > to) return;
    run = v > l.threshold || h.db[i] > h.threshold ? 0 : run + l.step;
    longest = Math.max(longest, run);
  });
  return longest;
}

// Writes a copy of a take that holds the voice only, with a short margin and soft edges.
// The take itself is never changed.
function cleanTake(source, target) {
  const b = voiceBounds(source);
  const from = Math.max(b.burstEnd + 0.02, b.start - LEAD); // Never the first 0.02 s: the step that opens a recording is there.
  const to = Math.min(b.seconds, b.end + TAIL);
  const length = Math.max(0.1, to - from);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  execFileSync('ffmpeg', ['-hide_banner', '-loglevel', 'error', '-y', '-i', source, '-af',
    `atrim=start=${from.toFixed(3)}:end=${to.toFixed(3)},asetpts=PTS-STARTPTS,afade=t=in:d=0.015,afade=t=out:st=${Math.max(0, length - 0.06).toFixed(3)}:d=0.06`,
    '-ar', String(SAMPLE_RATE), '-ac', '1', '-c:a', 'pcm_s16le', target]);
  return { ...b, from, to, length };
}

// Cuts the voice out of the takes again, from the takes as recorded (raw/). For takes saved before a change
// to the trimming, or after a change to LEAD and TAIL. A take whose raw file is not the same recording
// (a file put in place by hand) is left as it is.
function retrim(lines, dir) {
  return lines.map((line) => {
    const target = path.join(dir, line.id + '.wav');
    const raw = path.join(dir, 'raw', line.id + '.wav');
    if (!fs.existsSync(target)) return { id: line.id, done: false, why: 'no take' };
    if (!fs.existsSync(raw) || Math.abs(fs.statSync(raw).mtimeMs - fs.statSync(target).mtimeMs) > 120000) return { id: line.id, done: false, why: 'no raw take of the same recording' };
    const before = audioLength(target);
    const trimmed = path.join(dir, 'raw', line.id + '.trimmed.wav');
    const cut = cleanTake(raw, trimmed);
    if (!cut.found || cut.length < 0.3) {
      fs.rmSync(trimmed, { force: true });
      return { id: line.id, done: false, why: 'no voice found' };
    }
    const stamp = fs.statSync(target).mtime;
    fs.renameSync(trimmed, target);
    fs.utimesSync(target, stamp, stamp); // Still the same recording as the raw take.
    return { id: line.id, done: true, before: round(before), length: round(audioLength(target)) };
  });
}

// Saves a new take for a line from an uploaded audio file. The earlier take, if any, moves to old/.
function saveTake(dir, line, upload) {
  for (const d of [dir, path.join(dir, 'raw'), path.join(dir, 'old')]) fs.mkdirSync(d, { recursive: true });
  const stamp = new Date().toISOString().replace(/[-:]/g, '').replace(/\..+/, '').replace('T', '-');
  const raw = path.join(dir, 'raw', line.id + '.wav');
  const fresh = path.join(dir, 'raw', line.id + '.new.wav');
  const trimmed = path.join(dir, 'raw', line.id + '.trimmed.wav');
  const target = path.join(dir, line.id + '.wav');
  // A take that cannot be read or cut must not cost the one already there: convert and cut first, replace
  // afterwards. A failure (ffmpeg, the disk) is passed on and changes nothing.
  let cut;
  try {
    execFileSync('ffmpeg', ['-hide_banner', '-loglevel', 'error', '-y', '-i', upload, '-ar', String(SAMPLE_RATE), '-ac', '1', '-c:a', 'pcm_s16le', fresh]);
    cut = cleanTake(fresh, trimmed);
  } catch (e) {
    fs.rmSync(fresh, { force: true });
    fs.rmSync(trimmed, { force: true });
    throw e;
  }
  // Only a take with no voice found in it (or too little) is kept as recorded.
  const voiceFound = cut.found && cut.length >= 0.3;
  const rawLength = audioLength(fresh);
  // Every new file is written next to its place before anything is replaced, so that a full disk or a
  // folder that cannot be written changes nothing. What is left are renames within the takes folder.
  const textFile = path.join(dir, line.id + '.txt');
  const staged = target + '.new';
  const stagedText = textFile + '.new';
  try {
    fs.copyFileSync(voiceFound ? trimmed : fresh, staged);
    fs.writeFileSync(stagedText, line.text);
  } catch (e) {
    for (const f of [fresh, trimmed, staged, stagedText]) fs.rmSync(f, { force: true });
    throw e;
  }
  let archived = null;
  if (fs.existsSync(target)) {
    // Two takes replaced within the same second must not share a name: the second rename would overwrite the first.
    archived = path.join(dir, 'old', line.id + '-' + stamp + '.wav');
    for (let n = 2; fs.existsSync(archived); n++) archived = path.join(dir, 'old', line.id + '-' + stamp + '-' + n + '.wav');
    fs.renameSync(target, archived);
  }
  try {
    fs.renameSync(staged, target);
  } catch (e) {
    if (archived) fs.renameSync(archived, target); // The take that was there goes back.
    for (const f of [fresh, trimmed, staged, stagedText]) fs.rmSync(f, { force: true });
    throw e;
  }
  fs.renameSync(stagedText, textFile);
  fs.renameSync(fresh, raw);
  fs.rmSync(trimmed, { force: true });
  return { id: line.id, length: round(audioLength(target)), rawLength: round(rawLength), voiceFound };
}

// Every line with its take: recorded or not, its length (measured, or estimated from the pace of the
// takes recorded so far), and whether the text has changed since it was read.
function status(lines, dir, gap = GAP) {
  const rows = lines.map((line) => {
    const file = path.join(dir, line.id + '.wav');
    const textFile = path.join(dir, line.id + '.txt');
    const recorded = fs.existsSync(file);
    const m = measure(line.text);
    return {
      ...line, ...m, file, recorded,
      length: recorded ? audioLength(file) : 0,
      stale: recorded && fs.existsSync(textFile) && fs.readFileSync(textFile, 'utf8') !== line.text,
      version: recorded ? fs.statSync(file).mtimeMs : 0,
    };
  });
  const unit = rows.length && rows.filter((r) => r.unit === 'chars').length * 2 > rows.length ? 'chars' : 'words';
  const done = rows.filter((r) => r.recorded && !r.stale);
  // Units per second of voice, for words and for characters apart: a script can mix English and Japanese
  // lines, and a count of words divided by characters per second means nothing. The first takes are short,
  // so the assumed pace keeps a small weight (as if 20 words, or 60 characters, had been read at it) and
  // the projection does not jump about.
  const pace = {};
  for (const u of Object.keys(PACE)) {
    const own = done.filter((r) => r.unit === u);
    const spoken = own.reduce((a, r) => a + Math.max(0.2, r.length - LEAD - TAIL), 0);
    const count = own.reduce((a, r) => a + r.count, 0);
    const prior = u === 'chars' ? 60 : 20;
    pace[u] = (count + prior) / (spoken + prior / PACE[u]);
  }
  for (const r of rows) {
    const estimate = r.count / pace[r.unit] + LEAD + TAIL;
    if (!r.recorded) r.length = estimate;
    r.exactLength = r.length; // Unrounded, for the beats of a join.
    r.length = round(r.length);
    // What the projection counts: the take, or the estimate when there is none or it was read from an older
    // text (it is to be recorded again, from the new text). length stays the length of the take.
    r.projected = r.recorded && !r.stale ? r.length : round(estimate);
    r.estimated = !r.recorded;
  }
  const total = rows.reduce((a, r) => a + r.projected + gap, 0);
  // Words or characters a minute, of the lines in the script's main unit only (the page shows one unit).
  const main = rows.filter((r) => r.unit === unit);
  const mainSeconds = main.reduce((a, r) => a + r.projected + gap, 0);
  return { rows, unit, measured: done.length > 0, pace: round(pace[unit], 2), perMinute: Math.round((main.reduce((a, r) => a + r.count, 0) / (mainSeconds || 1)) * 60), total: round(total) };
}

function loudness(file) {
  const text = spawnSync('ffmpeg', ['-hide_banner', '-nostats', '-i', file, '-af', 'ebur128=peak=true', '-f', 'null', '-'], { encoding: 'utf8' }).stderr || '';
  const i = [...text.matchAll(/I:\s+(-?[\d.]+) LUFS/g)].pop();
  const p = [...text.matchAll(/Peak:\s+(-?[\d.]+) dBFS/g)].pop();
  return { lufs: i ? Number(i[1]) : null, peak: p ? Number(p[1]) : null };
}

// Looks at the takes without changing anything: missing, cut off, clipped, a long pause inside, much
// louder or quieter or faster or slower than the others, or read from a text that has changed since.
function check(lines, dir) {
  const rows = status(lines, dir).rows.map((r) => {
    if (!r.recorded) return { id: r.id, missing: true, flags: ['missing'] };
    const b = voiceBounds(r.file);
    const l = loudness(r.file);
    // The pace is taken from the length of the take: its voice fills it but for the margins.
    const row = { id: r.id, length: r.length, count: r.count, unit: r.unit, pace: round(r.count / Math.max(0.2, r.length - LEAD - TAIL), 1), lufs: l.lufs, peak: l.peak, pause: round(longestPause(r.file, b.voicedTo, b.end)), stale: r.stale, flags: [] };
    const old = path.join(dir, 'old');
    row.takes = (fs.existsSync(old) ? fs.readdirSync(old).filter((f) => f.startsWith(r.id + '-')).length : 0) + 1;
    const raw = path.join(dir, 'raw', r.id + '.wav');
    if (fs.existsSync(raw) && Math.abs(fs.statSync(raw).mtimeMs - r.version) < 120000) {
      const rb = voiceBounds(raw);
      row.before = round(rb.start - rb.burstEnd); // From the end of the sound cut off at the very start, if any.
      // A sound longer than the tick a recording opens with may have been the end of a syllable: the voice was
      // already on, if it goes on soon after.
      row.atOnce = row.before < (round(rb.burstEnd) > TICK ? 0.3 : 0.05);
      row.dropped = rb.dropped;
      row.lastShort = rb.lastShort;
      row.after = round(rb.seconds - rb.end);
    }
    return row;
  });
  const present = rows.filter((r) => !r.missing);
  // The medians come from the takes of the current text: a stale take's length goes with an older text, not
  // with the count of the line as it is now, and it is to be recorded again anyway.
  const current = present.filter((r) => !r.stale);
  const median = (list) => [...list].sort((a, b) => a - b)[Math.floor(list.length / 2)];
  const midLufs = median(current.map((r) => r.lufs).filter((v) => v !== null));
  // Words a second and characters a second are not comparable: each take is compared with the takes in its unit.
  const midPace = {};
  const inUnit = {};
  for (const r of current) inUnit[r.unit] = (inUnit[r.unit] || 0) + 1;
  for (const u of Object.keys(inUnit)) midPace[u] = median(current.filter((r) => r.unit === u).map((r) => r.pace));
  for (const r of present) {
    if (r.stale) r.flags.push('the text has changed since this take');
    if (r.lufs !== null && Math.abs(r.lufs - midLufs) > 2.5) r.flags.push('loudness ' + round(r.lufs - midLufs, 1) + ' dB from the median');
    if (r.peak !== null && r.peak > -1) r.flags.push('peak near full scale (clipping?)');
    if (r.after !== undefined && r.after < 0.08) r.flags.push('voice runs to the end of the take (cut off?)');
    if (r.atOnce) r.flags.push('voice starts at the very start of the take (cut off?)');
    if (r.dropped) r.flags.push('short sound before the voice was cut off (a word?)');
    if (r.lastShort) r.flags.push('short sound at the end of the take was kept (the key press?)');
    if (r.pause > 1.5) r.flags.push('pause of ' + r.pause + ' s inside');
    // A line of a few words is read faster or slower than the rest as a matter of course.
    const long = r.count >= (r.unit === 'chars' ? 20 : 6);
    const mid = midPace[r.unit];
    if (!r.stale && long && inUnit[r.unit] > 2 && (r.pace < mid * 0.75 || r.pace > mid * 1.3)) r.flags.push('pace ' + r.pace + ' ' + r.unit + '/s (median ' + mid + ')');
  }
  return { present: present.length, total: rows.length, medianLufs: midLufs, medianPace: midPace, flagged: rows.filter((r) => r.flags.length).length, rows };
}

// Joins the takes of the given lines, in order, with a gap after each, and writes the beats next to it.
function join(lines, dir, out, gap = GAP) {
  const rows = status(lines, dir, gap).rows;
  const missing = rows.filter((r) => !r.recorded).map((r) => r.id);
  if (missing.length) throw new Error('No take yet for ' + missing.join(', '));
  const stale = rows.filter((r) => r.stale).map((r) => r.id);
  if (stale.length) throw new Error('The text has changed since the take of ' + stale.join(', ') + ': record again');
  fs.mkdirSync(path.dirname(out), { recursive: true });
  const args = ['-hide_banner', '-loglevel', 'error', '-y'];
  rows.forEach((r) => args.push('-i', r.file));
  const graph = rows.map((r, i) => `[${i}:a]aresample=${SAMPLE_RATE},apad=pad_dur=${gap}[a${i}]`).join(';') + ';' + rows.map((r, i) => `[a${i}]`).join('') + `concat=n=${rows.length}:v=0:a=1[out]`;
  execFileSync('ffmpeg', [...args, '-filter_complex', graph, '-map', '[out]', '-ar', String(SAMPLE_RATE), '-ac', '1', '-c:a', 'pcm_s16le', out]);
  // Each beat runs from where its line starts in the joined file to where the next one starts. The places are
  // added up unrounded and rounded one by one, so the rounding never piles up over many lines; the last line
  // ends where the written file does.
  const written = audioLength(out);
  let at = 0;
  let previous = 0;
  const beats = rows.map((r, i) => {
    at += r.exactLength + gap;
    const end = round(i === rows.length - 1 ? written : at, 3);
    const beat = { id: r.id, text: r.text, seconds: round(end - previous, 3) };
    previous = end;
    return beat;
  });
  const file = out.replace(/\.wav$/i, '') + '.beats.json';
  fs.writeFileSync(file, JSON.stringify({ source: 'takes', gap, beats }, null, 2) + '\n');
  return { out, beats: file, seconds: round(written, 3), lines: rows.length };
}

module.exports = { GAP, LEAD, TAIL, SAMPLE_RATE, measure, resolveGroup, readLines, audioLength, voiceBounds, cleanTake, saveTake, retrim, status, check, join };

if (require.main === module) {
  const argv = process.argv.slice(2);
  const at = argv.indexOf('--gap');
  const gap = at < 0 ? GAP : Number(argv.splice(at, 2)[1]);
  const [command, script, a, b, c] = argv;
  try {
    if (command === 'lines') {
      console.log(JSON.stringify(readLines(script, a), null, 2));
    } else if (command === 'check') {
      const result = check(readLines(script, b), path.resolve(a));
      const paces = Object.entries(result.medianPace).map(([u, v]) => v + ' ' + u + '/s').join(', ') || '-';
      console.log(`${result.present} of ${result.total} takes present; median loudness ${result.medianLufs} LUFS, median pace ${paces}`);
      console.log('id            length  count  pace   LUFS   peak  pause  before  after  takes  flags');
      for (const r of result.rows) {
        if (r.missing) console.log(r.id.padEnd(12) + '  MISSING');
        else console.log([r.id.padEnd(12), String(r.length).padStart(6), String(r.count).padStart(5), String(r.pace).padStart(4), String(r.lufs).padStart(5), String(r.peak).padStart(5), String(r.pause).padStart(5), String(r.before ?? '-').padStart(6), String(r.after ?? '-').padStart(5), String(r.takes).padStart(5), r.flags.join('; ')].join('  '));
      }
      process.exitCode = result.flagged ? 1 : 0;
    } else if (command === 'retrim') {
      const result = retrim(readLines(script, b), path.resolve(a));
      for (const r of result) console.log(r.id.padEnd(12) + '  ' + (r.done ? String(r.before).padStart(6) + ' -> ' + String(r.length).padStart(6) : 'left as it is: ' + r.why));
      console.log(result.filter((r) => r.done).length + ' of ' + result.length + ' takes cut again');
    } else if (command === 'join' && c) {
      console.log(JSON.stringify(join(readLines(script, b), path.resolve(a), path.resolve(c), gap), null, 2));
    } else {
      console.error('Usage: node takes.cjs lines <script> [<group>] | check <script> <takes dir> [<group>] | retrim <script> <takes dir> [<group>] | join <script> <takes dir> <group> <out.wav> [--gap 0.15]');
      process.exitCode = 2;
    }
  } catch (e) {
    console.error(e.message);
    process.exitCode = 2;
  }
}
