// What a narrated video needs on YouTube, worked out from the finished scenes: the subtitles, the chapter
// times, and a check of the text to paste.
//
// Usage:
//   node youtube.cjs srt <beats dir> <scenes dir> <out.srt> [--video <joined.mp4>] [--line 42]
//       writes the subtitles. A cue is at most two lines of --line columns (a Latin letter is one column, a
//       Japanese character two: 42 letters, 21 characters).
//   node youtube.cjs chapters <scenes dir> [<script.md>] [--video <joined.mp4>]
//       prints the chapter list, one "0:00 Title" per scene, with the titles of the script's "## 1. Title".
//   node youtube.cjs check <notes.md> [--scenes <scenes dir>] [--video <joined.mp4>]
//       checks the text blocks of the notes (references/notes-template.*.md): lengths, placeholders, chapters.
//       With --scenes, every chapter time must be the start of a scene as it is now; with --video too, the last
//       chapter runs to the end of the joined video, as it does for "chapters".
//
// <scenes dir>  holds the finished scenes, 01.mp4, 02.mp4, ...: a scene starts where the ones before it end.
//               Other files (02-old.mp4, the joined video) are left alone. The voice of a scene starts with it.
// <beats dir>   holds NN.beats.json (narration-recorder's takes.cjs join): each sentence with its seconds, the
//               silence after it included. "gap" is that silence; a file without it has none to subtract.
//               A scene without a beats file has no subtitles, and still moves the ones after it.
// --video       the joined video, to measure what it adds after the last scene (an end card, a fade).
//
// Exit status: 0 fine, 1 a problem (nothing is written), 2 wrong usage.
// Needs node and ffprobe. Nothing else, and no network.
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const LINE = 42; // Columns in a line of a subtitle.
const MIN_LINE = 10;
const MIN_SHARE = 0.2; // A sentence is not split where one side would be shorter than this share of it.
const LATE = 0.1; // Seconds the narration may run past its scene (rounded beats), and a mark may be early.
const JOIN_SLACK = 0.05; // Seconds per scene by which a joined video may be shorter than the sum of its scenes.
const MOST_SLACK = 0.5; // And in all, however many scenes: the last times are wrong by as much.
const HOLD = 0.5; // Seconds a joined video must go on after its last scene to count as having a hold.
const SILENT = 2; // Seconds without a voice at the end of a scene that are worth a note.

// The limits of YouTube, as its help and API pages gave them on 2026-12-15 (SKILL.md has the links).
const LIMIT = { title: 100, description: 5000, tags: 500, hashtags: 60, chapters: 3, chapterSeconds: 10 };
const TITLE_COLUMNS = 70; // About where search results cut a title. Not a documented number.

class Problem extends Error {}
class Usage extends Error {}

const count = (text) => [...text].length;
const hashtags = (text) => (text.match(/(?<![^\s])[#＃][\p{L}\p{N}_]+/gu) || []).length;

// ---- Text -------------------------------------------------------------------------------------------------

const CJK = /[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Han}]/u;
const WIDE = /[\u1100-\u115f\u2e80-\u303e\u3041-\u33ff\u3400-\u4dbf\u4e00-\u9fff\ua000-\ua4cf\uac00-\ud7a3\uf900-\ufaff\ufe30-\ufe6f\uff00-\uff60\uffe0-\uffe6\u{1f300}-\u{1faff}\u{20000}-\u{3ffff}]/u;
// Dashes, quotes, ellipses, arrows and signs that a Japanese font draws as wide as a kanji.
const WIDE_IN_CJK = /[\u2010-\u2027\u2030-\u205e\u00b0\u00d7\u2190-\u21ff\u2460-\u24ff\u25a0-\u27bf]/;
const NO_WIDTH = /[\p{M}\u200b-\u200f\u2060\ufe00-\ufe0f]/u;

// The columns a text takes: one for a Latin letter, two for a Japanese character.
function width(text, cjk = CJK.test(text)) {
  let columns = 0;
  for (const c of text) {
    if (NO_WIDTH.test(c)) continue;
    columns += WIDE.test(c) || (cjk && WIDE_IN_CJK.test(c)) ? 2 : 1;
  }
  return columns;
}

// What a Japanese line must not start with, and what it must not end with.
const NOT_FIRST = /[、。，．！？!?,.:;：；・…‥ー～〜）」』】〕》〉\])}”’%％ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ々ゝゞヽヾ]/;
const NOT_LAST = /[（「『【〔《〈[({“‘¥￥$＄#＃]/;
const LATIN = /[A-Za-z0-9\u00c0-\u024f_@&+/'.:?!=%#~-]/;
const KATAKANA = /[\p{Script=Katakana}ー]/u;
const HIRAGANA = /[\p{Script=Hiragana}]/u;
const PARTICLE = /(?:[はがをにでともへやて]|から|まで|なら|たら|ので|れば|けど)$/;
// Words that only look as if they ended with a particle.
const NOT_PARTICLE = /(?:子ども|こども|あと|ひと|もと|そと|おと|(?<!ほ)うで|そで|ふで)$/;
// Where a phrase ends even when hiragana follows.
const PHRASE_END = /(?:を|ので|のに|ように|ために|ながら|ことが|ことも|ときは|ても)$/;
const MORAU = /ても\|ら/; // 「してもらう」 is one phrase.
const OPENING = /[（「『【〔《〈[({]/;
const CLOSING = /[）」』】〕》〉\])}]/;
// A full stop that never ends a sentence. After the others ("etc.", "Inc."), the next letter tells.
const ABBREVIATION = /(?:^|[^A-Za-z])(?:[Ee]\.g|[Ii]\.e|[Vv]s|[Aa]pprox|Mr|Mrs|Ms|Dr|Prof|St|[A-Z]\.[A-Z])\.$/;
const CONJUNCTION = /^(?:and|or|but|so|because|while|when|where|which|before|after|then|with|if|until|unless)\b/i;

// How good each place to break a text is, best first. HARD cuts through a word.
const SENTENCE = 0;
const CLAUSE = 1;
const PHRASE = 2;
const SOFT = 3;
const ROUGH = 4;
const HARD = 5;
const NEAR = 12; // Characters on either side of a break that its rank is judged by.
// What a break costs against two lines of even length, in columns. A Japanese phrase cut in two reads worse than
// two uneven lines do.
const COST = [0, 0, 5, 20, 40, 80];
const COST_CJK = [0, 2, 20, 30, 50, 80];
const COST_INSIDE = 10; // More, in brackets.

// `before` and `after` are the characters next to the break; `space` says that it is at a space.
function rankCjk(before, after, space) {
  const last = [...before].pop();
  const first = [...after][0];
  if (NOT_FIRST.test(first) || NOT_LAST.test(last)) return HARD;
  if (LATIN.test(last) && LATIN.test(first)) return space ? ROUGH : HARD;
  if (KATAKANA.test(last) && KATAKANA.test(first)) return space ? ROUGH : HARD;
  // What is quoted goes on: 「…？」と思う.
  if (/[。．！？!?][」』]$/.test(before) && HIRAGANA.test(first)) return ROUGH;
  // "!" and "?" end a sentence after a Japanese character, not in a name ("Yahoo!") or an address.
  if (/(?:[。．！？]|[^\x00-\x7f][!?]+)[」』）)]?$/.test(before)) return SENTENCE;
  if (/[、，；：]$/.test(before)) return CLAUSE;
  // A space between two Japanese words is a pause that was written down.
  if (space && CJK.test(last) && CJK.test(first)) return PHRASE;
  if (PARTICLE.test(before) && !NOT_PARTICLE.test(before) && !HIRAGANA.test(first)) return PHRASE;
  if ((PHRASE_END.test(before) && !MORAU.test(`${before}|${first}`)) || (last === 'の' && !HIRAGANA.test(first))) return SOFT;
  return ROUGH;
}

function rankSpaced(before, after) {
  if (/[.!?]["'”’)]*$/.test(before)) {
    if (ABBREVIATION.test(before) || (/\bNo\.$/.test(before) && /^\d/.test(after))) return ROUGH;
    // "Inc. in Japan": a sentence does not start with a small letter.
    return /^["'“‘(]*\p{Ll}/u.test(after) ? SOFT : SENTENCE;
  }
  if (/[,:;–—][”’"')]*$/.test(before)) return CLAUSE;
  return CONJUNCTION.test(after) ? PHRASE : SOFT;
}

// Every place a text can be broken in two: [{ before, after, rank, inside, a, b, share }]: `inside` brackets or
// not, a and b the columns of the two sides, and share that of the shorter one.
function breaks(text) {
  const cjk = CJK.test(text);
  const chars = [...text];
  const columns = [0]; // Of the text up to each character.
  for (const c of chars) columns.push(columns[columns.length - 1] + width(c, cjk));
  const total = columns[chars.length];
  const found = [];
  let brackets = 0;
  for (let i = 1; i < chars.length; i++) {
    if (OPENING.test(chars[i - 1])) brackets += 1;
    else if (CLOSING.test(chars[i - 1])) brackets = Math.max(0, brackets - 1);
    if (chars[i - 1] === ' ') continue; // Broken at the space itself.
    if (NO_WIDTH.test(chars[i])) continue; // An accent or a joiner stays with its character.
    const space = chars[i] === ' ';
    const next = space ? i + 1 : i;
    const near = chars.slice(Math.max(0, i - NEAR), i).join('');
    const after = chars.slice(next, next + NEAR).join('');
    let rank = HARD;
    if (cjk) rank = rankCjk(near, after, space);
    else if (space) rank = rankSpaced(near, after);
    // What is in brackets is better kept together.
    if (brackets && rank < ROUGH) rank += 1;
    const a = columns[i];
    const b = total - columns[next];
    found.push({ rank, inside: brackets > 0, a, b, share: Math.min(a, b) / total, get before() { return chars.slice(0, i).join(''); }, get after() { return chars.slice(next).join(''); } });
  }
  return found;
}

// One or two lines of at most `line` columns, broken no worse than `worst`: { lines, rank }, rank being that of
// the break. null when the text does not fit.
function wrap(text, line, worst) {
  if (width(text) <= line) return { cost: 0, rank: SENTENCE, lines: [text] };
  const costs = CJK.test(text) ? COST_CJK : COST;
  let best = null;
  for (const k of breaks(text)) {
    if (k.rank > worst || k.a > line || k.b > line) continue;
    const cost = Math.abs(k.a - k.b) + costs[k.rank] + (k.inside ? COST_INSIDE : 0);
    if (!best || cost < best.cost) best = { cost, rank: k.rank, lines: [k.before, k.after] };
  }
  return best;
}

// The best place to split a text into two cues: the best rank, then the nearest to the middle.
function split(text, worst, share) {
  return breaks(text)
    .filter((k) => k.rank <= worst && k.share >= share)
    .sort((x, y) => x.rank - y.rank || y.share - x.share)[0];
}

// The cues of one sentence: [{ text, lines }]. A word is cut only when nothing else fits.
function cuesOf(text, line, onCut = () => {}) {
  const both = (at, tell) => [...cuesOf(at.before, line, tell), ...cuesOf(at.after, line, tell)];
  // No split leaves a side a whole text long (share 1): two rough lines come before a cue of one word.
  for (const [worst, share] of [[SOFT, MIN_SHARE], [ROUGH, 1], [SOFT, 0], [ROUGH, 0], [HARD, 0]]) {
    const fit = wrap(text, line, worst);
    // Two sentences share a cue only when the line ends with the first: otherwise each gets its own.
    const at = split(text, fit ? SENTENCE : worst, fit ? MIN_SHARE : share);
    if (fit && (fit.rank === SENTENCE || !at)) {
      if (worst === HARD) onCut(text);
      return [{ text, lines: fit.lines }];
    }
    if (at && worst === HARD) {
      onCut(text); // Once, with the whole word: its parts are cut again without a word.
      return both(at, () => {});
    }
    if (at) return both(at, onCut);
  }
  return [{ text, lines: [text] }]; // A single character.
}

// ---- Scenes and beats -------------------------------------------------------------------------------------

function seconds(file) {
  let out;
  try {
    out = execFileSync('ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', file], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  } catch (e) {
    if (e.code === 'ENOENT') throw new Problem('ffprobe was not found (it comes with ffmpeg)');
    throw new Problem(`ffprobe could not read ${file}: ${String(e.stderr || e.message).trim()}`);
  }
  const n = Number(out.trim());
  if (!out.trim() || !Number.isFinite(n) || n <= 0) throw new Problem(`ffprobe gave no length for ${file} (${out.trim() || 'nothing'})`);
  return n;
}

function list(dir, pattern) {
  let names;
  try {
    names = fs.readdirSync(dir);
  } catch (e) {
    throw new Problem(`Cannot read the directory ${dir}: ${e.code}`);
  }
  const files = names.filter((f) => pattern.test(f)).sort().map((f) => ({ name: f, number: Number(/^\d+/.exec(f)[0]), file: path.join(dir, f) }));
  files.forEach((f, i) => {
    if (i && f.number === files[i - 1].number) throw new Problem(`${files[i - 1].name} and ${f.name} in ${dir} are the same scene`);
    // A join in name order would play 10 before 2.
    if (i && f.number < files[i - 1].number) throw new Problem(`${files[i - 1].name} sorts before ${f.name} in ${dir}: give every number the same digits (02, 10)`);
  });
  return files;
}

// The scenes in playing order: [{ number, name, start, end }].
function scenesIn(dir) {
  let at = 0;
  const scenes = list(dir, /^\d+\.mp4$/i).map((f) => {
    const start = at;
    at += seconds(f.file);
    return { number: f.number, name: f.name, start, end: at };
  });
  if (!scenes.length) throw new Problem(`No scenes (01.mp4, 02.mp4, ...) in ${dir}`);
  return scenes;
}

// The numbers missing among the scenes, as a warning: without a scene, all the times after it are too early.
function missingNote(scenes) {
  const gaps = [];
  let expected = Math.min(1, scenes[0].number); // 00.mp4 may come first.
  for (const { number } of scenes) {
    if (number > expected) gaps.push(number - 1 > expected ? `${expected} to ${number - 1}` : expected);
    expected = number + 1;
  }
  return gaps.length ? `No scene ${gaps.join(', ')}: if the video has it, every time after it is too early` : '';
}

function beatsIn(file, name) {
  let data;
  try {
    data = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (e) {
    throw new Problem(`${name} is not readable as JSON: ${e.message}`);
  }
  const { gap = 0, beats } = data || {};
  if (!Number.isFinite(gap) || gap < 0) throw new Problem(`${name}: "gap" is not a number of seconds (${JSON.stringify(gap)})`);
  if (!Array.isArray(beats) || !beats.length) throw new Problem(`${name} has no "beats"`);
  return beats.map((b, i) => {
    const where = `${name}, sentence ${i + 1}`;
    const text = typeof (b && b.text) === 'string' ? b.text.normalize('NFC').replace(/\s+/g, ' ').trim() : '';
    if (!width(text)) throw new Problem(`${where} has no text`);
    if (!Number.isFinite(b.seconds)) throw new Problem(`${where}: "seconds" is not a number (${JSON.stringify(b.seconds)})`);
    if (b.seconds <= gap) throw new Problem(`${where}: ${b.seconds} s is no longer than the gap after it (${gap} s)`);
    return { text, seconds: b.seconds, spoken: b.seconds - gap };
  });
}

// What the joined video adds after the last scene.
function tailOf(video, scenes) {
  const end = scenes[scenes.length - 1].end;
  const length = seconds(video);
  const slack = Math.min(MOST_SLACK, JOIN_SLACK * (scenes.length + 1));
  if (length < end - slack) {
    throw new Problem(`${video} is ${length.toFixed(2)} s, shorter than its ${scenes.length} scenes together (${end.toFixed(2)} s): join it again, or the scenes overlap in it and the times here do not hold`);
  }
  return { length, tail: Math.max(0, length - end) };
}

function tailNote({ tail }, scenes) {
  const last = scenes[scenes.length - 1].name;
  return tail < HOLD
    ? `The joined video ends with ${last} (${tail.toFixed(2)} s apart).`
    : `The joined video goes on for ${tail.toFixed(2)} s after ${last}: no chapter starts there and no subtitle covers it.`;
}

// ---- Subtitles --------------------------------------------------------------------------------------------

function stamp(ms) {
  const p = (n, w = 2) => String(n).padStart(w, '0');
  return `${p(Math.floor(ms / 3600000))}:${p(Math.floor(ms / 60000) % 60)}:${p(Math.floor(ms / 1000) % 60)},${p(ms % 1000, 3)}`;
}

function cuesFor(beatsDir, scenes, line, note) {
  const files = new Map(list(beatsDir, /^\d+\.beats\.json$/).map((f) => [f.number, f]));
  const cues = [];
  for (const scene of scenes) {
    const f = files.get(scene.number);
    files.delete(scene.number);
    if (!f) {
      note(`${scene.name} has no beats file: no subtitles from ${stamp(Math.round(scene.start * 1000))} to ${stamp(Math.round(scene.end * 1000))}`);
      continue;
    }
    let at = scene.start;
    let voice = at;
    for (const beat of beatsIn(f.file, f.name)) {
      const end = at + beat.spoken;
      if (end > scene.end + LATE) {
        throw new Problem(`The narration of ${f.name} runs ${(end - scene.end).toFixed(2)} s past the end of ${scene.name}: they are not from the same take. Make the scene again`);
      }
      const parts = cuesOf(beat.text, line, (word) => note(`${f.name}: no place to break, cut inside a word: ${word}`));
      const columns = parts.map((p) => width(p.text));
      const total = columns.reduce((a, b) => a + b, 0);
      let from = at;
      parts.forEach(({ lines }, i) => {
        const to = from + (beat.spoken * columns[i]) / total;
        cues.push({ start: Math.round(from * 1000), end: Math.round(Math.min(to, scene.end) * 1000), lines });
        from = to;
      });
      at += beat.seconds;
      voice = end;
    }
    if (scene.end - voice > SILENT) note(`${scene.name} goes on for ${(scene.end - voice).toFixed(2)} s after its last sentence: a hold, or ${f.name} is from another take`);
  }
  if (files.size) throw new Problem(`No scene for ${[...files.values()].map((f) => f.name).join(', ')}`);
  if (!cues.length) throw new Problem(`No beats files (01.beats.json, 02.beats.json, ...) in ${beatsDir}`);
  return cues;
}

// The last look before the file is written: whatever went wrong above must not reach it.
function verify(cues, line) {
  cues.forEach((c, i) => {
    const bad = (why) => {
      throw new Problem(`Cue ${i + 1} (${c.lines.join(' / ')}) ${why}. Nothing was written`);
    };
    if (!Number.isInteger(c.start) || !Number.isInteger(c.end)) bad('has no time');
    if (c.start >= c.end) bad('is shorter than a millisecond');
    if (i && c.start < cues[i - 1].end) bad('starts before the one before it ends');
    if (c.lines.length > 2) bad('has more than two lines');
    if (c.lines.some((l) => !l || /\n|-->/.test(l))) bad('holds text that breaks the file');
    if (c.lines.some((l) => width(l) > line)) bad(`is wider than ${line} columns`);
  });
}

function srt([beatsDir, scenesDir, out], { video, line = LINE }) {
  const notes = [];
  const scenes = scenesIn(scenesDir);
  const cues = cuesFor(beatsDir, scenes, line, (n) => notes.push(n));
  if (missingNote(scenes)) notes.push(missingNote(scenes));
  if (video) notes.push(tailNote(tailOf(video, scenes), scenes));
  verify(cues, line);
  try {
    fs.writeFileSync(out, cues.map((c, i) => `${i + 1}\n${stamp(c.start)} --> ${stamp(c.end)}\n${c.lines.join('\n')}\n`).join('\n'));
  } catch (e) {
    throw new Problem(`Cannot write ${out}: ${e.code}`);
  }
  for (const n of notes) console.error('NOTE  ' + n);
  console.log(`${out}: ${cues.length} cues, the last ends at ${stamp(cues[cues.length - 1].end)} (${scenes.length} scenes, ${stamp(Math.round(scenes[scenes.length - 1].end * 1000))})`);
  return true;
}

// ---- Chapters ---------------------------------------------------------------------------------------------

// The whole second a chapter starts at: never late (the first word would be cut), and not a second early when
// the scene starts just before a whole second.
const mark = (t) => Math.floor(t + LATE);

function clock(t) {
  const p = (n) => String(n).padStart(2, '0');
  const h = Math.floor(t / 3600);
  const m = Math.floor(t / 60) % 60;
  return h ? `${h}:${p(m)}:${p(t % 60)}` : `${m}:${p(t % 60)}`;
}

// The end of the last chapter, in whole seconds.
const endOf = (scenes, joined) => Math.floor(joined ? joined.length : scenes[scenes.length - 1].end);

// What keeps YouTube from making chapters of these times (whole seconds). `end` is the end of the video, when known.
function chapterProblems(times, end) {
  const found = [];
  if (times[0] !== 0) found.push(`the first chapter starts at ${clock(times[0])}, not at 0:00`);
  if (times.length < LIMIT.chapters) found.push(`${times.length} chapter(s): YouTube needs ${LIMIT.chapters} or more`);
  times.forEach((t, i) => {
    const next = i + 1 < times.length ? times[i + 1] : end;
    if (next === undefined) return;
    if (next <= t) found.push(`${clock(t)} is followed by ${clock(next)}: the times must go up`);
    else if (next - t < LIMIT.chapterSeconds) found.push(`the chapter at ${clock(t)} is ${next - t} s long: YouTube needs ${LIMIT.chapterSeconds} s or more`);
  });
  return found;
}

function titlesIn(file) {
  const titles = new Map();
  for (const row of read(file).split(/\r?\n/)) {
    const m = /^## (\d+)\.\s+(.+?)\s*$/.exec(row); // As narration-recorder reads a script.
    if (m) titles.set(Number(m[1]), m[2]);
  }
  if (!titles.size) throw new Problem(`No "## 1. Title" headings in ${file}`);
  return titles;
}

function chapters([scenesDir, script], { video }) {
  const titles = script ? titlesIn(script) : new Map();
  const scenes = scenesIn(scenesDir);
  const joined = video && tailOf(video, scenes);
  const times = scenes.map((s) => mark(s.start));
  // A scene without a title gets a placeholder that "check" stops at.
  scenes.forEach((s, i) => console.log(`${clock(times[i])} ${titles.get(s.number) || `[TITLE of scene ${s.number}]`}`));
  if (joined) console.error('NOTE  ' + tailNote(joined, scenes));
  if (missingNote(scenes)) console.error('NOTE  ' + missingNote(scenes));
  const problems = chapterProblems(times, endOf(scenes, joined));
  for (const n of titles.keys()) {
    if (!scenes.some((s) => s.number === n)) problems.push(`the script has a scene ${n} ("${titles.get(n)}"), ${scenesDir} has not: every time after it is too early`);
  }
  for (const p of problems) console.error('NG    ' + p);
  const short = times.map((t, i) => (i + 1 < times.length ? times[i + 1] : endOf(scenes, joined)) - t < LIMIT.chapterSeconds);
  if (short[0]) console.error('The list must start at 0:00: keep that line with the title of the first scene that matters, and leave out the other lines before 0:10.');
  if (short.slice(1).some(Boolean)) console.error('Leave out the line of a short scene: it becomes part of the chapter before it.');
  return !problems.length;
}

// ---- The notes --------------------------------------------------------------------------------------------

function read(file) {
  try {
    return fs.readFileSync(file, 'utf8').replace(/^\ufeff/, '');
  } catch (e) {
    throw new Problem(`Cannot read ${file}: ${e.code}`);
  }
}

const SECTIONS = [
  ['title', /^(?:titles?\b|タイトル)/i],
  ['description', /^(?:description\b|概要欄|説明欄)/i],
  ['tags', /^(?:tags?\b|タグ)/i],
  ['pinned comment', /^(?:pinned comment\b|固定コメント)/i],
];

// The blocks to paste: the fenced blocks marked "text" (or not marked), each under its "## " heading.
function blocksIn(file) {
  const blocks = [];
  let section = '';
  let open = null;
  read(file).split(/\r?\n/).forEach((row, i) => {
    if (open) {
      const close = /^ {0,3}(`{3,}|~{3,})\s*$/.exec(row);
      if (close && close[1][0] === open.fence[0] && close[1].length >= open.fence.length) open = null;
      else open.rows.push({ text: row, line: i + 1 });
      return;
    }
    const fence = /^ {0,3}(`{3,}|~{3,})\s*([^\s`]*)/.exec(row);
    const heading = /^## +(.+)$/.exec(row);
    if (fence) {
      open = { section, fence: fence[1], language: fence[2].toLowerCase(), line: i + 1, rows: [] };
      blocks.push(open);
    } else if (heading) {
      const known = SECTIONS.find(([, pattern]) => pattern.test(heading[1]));
      section = known ? known[0] : heading[1].trim();
    }
  });
  if (open) throw new Problem(`${file}: the block opened on line ${open.line} is never closed`);
  return blocks.filter((b) => b.language === 'text' || b.language === '');
}

// Text in brackets that asks to be filled in. "[Subtitles]" or a shortcode, "[points_link]", does not.
const TO_FILL_JA = /ここに[^]*(?:URL|リンク|タイトル|入|書|記|貼|追加)|未定/; // In 【】, which a Japanese title may well hold.
const TO_FILL = /\b(?:URL|LINK|TITLE|CHAPTERS?|PLAYLIST|INSERT|ADD|TODO|TBD|PLACEHOLDER)\b|\b(?:[Ii]nsert|[Yy]our) |ここに|未定/;
// Left over wherever it stands. "todo" in small letters is a Spanish word.
const LEFT_OVER = /\b(?:TODO|TBD|FIXME|XXX+|PLACEHOLDER)\b|[〇○●◯]{2,}|https?:\/\/(?:[\w-]+\.)*example\.[a-z.]+|[Ll]orem ipsum/g;
// May be one, may be what the text is about.
const DOUBTFUL = /\{\{.*?\}\}|\bexample\.(?:com|org|net|jp|co\.jp)\b|\b[Pp]laceholder\b|\bYYYY-MM-DD\b|\b[A-Z][A-Z_]*_URL\b|（ここに[^）]*）/g;

// The placeholders of a text: [{ level, text, row }], row counted from 0. One may run over the end of a line.
function placeholders(text) {
  const found = [];
  const add = (level, index, what) => found.push({ level, row: text.slice(0, index).split('\n').length - 1, text: what.replace(/\s*\n\s*/g, ' ') });
  const unfilled = (inner, pattern) => pattern.test(inner) || /_URL\b/.test(inner) || inner.search(LEFT_OVER) >= 0;
  const blank = (all) => all.replace(/[^\n]/g, ' ');
  // One pair of brackets may be inside another: "[PLAYLIST URL, see [1]]".
  const rest = text
    .replace(/【([^【】]{0,1000})】/g, (all, inner, index) => {
      if (!unfilled(inner, TO_FILL_JA)) return all;
      add('NG', index, `a placeholder: ${all}`);
      return blank(all);
    })
    .replace(/[[［]((?:[^[\]［］]|[[［][^[\]［］]*[\]］]){0,1000})[\]］](\([^)\s]*\))?/g, (all, inner, address, index) => {
      if (address) add('NG', index, `a Markdown link, which YouTube shows as it is: ${all}`);
      else if (unfilled(inner, TO_FILL)) add('NG', index, `a placeholder: ${all}`);
      else add('LOOK', index, `square brackets, a placeholder? ${all}`);
      return blank(all);
    });
  for (const m of rest.matchAll(LEFT_OVER)) add('NG', m.index, `a placeholder: ${m[0]}`);
  const sure = rest.replace(LEFT_OVER, (all) => ' '.repeat(all.length));
  for (const m of sure.matchAll(DOUBTFUL)) add('LOOK', m.index, `a placeholder? ${m[0]}`);
  return found.sort((x, y) => x.row - y.row);
}

// The addresses in a text, without the punctuation that follows one.
function addresses(text) {
  return (text.match(/https?:\/\/[^\s<>"「」『』（）【】［］、。，！？：；…“”‘’]+/g) || []).map((found) => {
    let url = found;
    for (;;) {
      const open = (url.match(/\(/g) || []).length;
      const shut = (url.match(/\)/g) || []).length;
      if (/[.,;:!?'\]]$/.test(url) || (url.endsWith(')') && shut > open)) url = url.slice(0, -1);
      else return url;
    }
  });
}

// The length of the tags as YouTube counts them: a separator between two, and quotes around one with a space.
function tagsLength(text) {
  const tags = text.split(/[,\n]/).map((t) => t.trim()).filter(Boolean);
  return tags.reduce((a, t) => a + count(t) + (/\s/.test(t) ? 2 : 0), 0) + Math.max(0, tags.length - 1);
}

const CHAPTER = /^\s*((?:\d+:)?\d{1,2}:\d{2})(?!\d)/;
const TITLED = /[^\s\p{P}|]/u; // More than spaces, dashes and the like after the time.
const toSeconds = (text) => text.split(':').reduce((a, n) => a * 60 + Number(n), 0);

function checkChapters(rows, scenes, joined, say) {
  const found = rows.map((r) => ({ ...r, at: (CHAPTER.exec(r.text) || [])[1] })).filter((r) => r.at);
  if (!found.length) {
    say('LOOK', 'description: no chapters (a "0:00 Title" line for each)');
    return;
  }
  for (const c of found) {
    c.time = toSeconds(c.at);
    if (c.at.split(':').slice(1).some((n) => Number(n) > 59)) say('NG', `line ${c.line}: ${c.at} is not a time`);
    if (!TITLED.test(c.text.replace(CHAPTER, ''))) say('NG', `line ${c.line}: the chapter at ${c.at} has no title`);
  }
  for (const p of chapterProblems(found.map((c) => c.time), scenes && endOf(scenes, joined))) say('NG', 'chapters: ' + p);
  if (!scenes) {
    say('LOOK', 'chapters: the times were not compared with the scenes (--scenes <dir>)');
    return;
  }
  const starts = scenes.map((s) => ({ name: s.name, time: mark(s.start) }));
  for (const c of found) {
    if (starts.some((s) => s.time === c.time)) continue;
    const near = [...starts].sort((a, b) => Math.abs(a.time - c.time) - Math.abs(b.time - c.time))[0];
    say('NG', `line ${c.line}: no scene starts at ${c.at} (the nearest, ${near.name}, starts at ${clock(near.time)})`);
  }
  for (const s of starts) {
    if (!found.some((c) => c.time === s.time)) say('LOOK', `chapters: ${s.name} (${clock(s.time)}) has no chapter of its own`);
  }
}

function check([notes], { scenes: scenesDir, video }) {
  if (video && !scenesDir) throw new Usage('--video needs --scenes');
  const blocks = blocksIn(notes);
  const scenes = scenesDir && scenesIn(scenesDir);
  const joined = video && tailOf(video, scenes);
  let problems = 0;
  const say = (level, text) => {
    if (level === 'NG') problems += 1;
    console.log(level.padEnd(6) + text);
  };
  const atMost = (what, n, limit) => say(n > limit ? 'NG' : 'ok', `${what}: ${n} of ${limit}`);
  // The rows of a section, which must be one block: what is in a second one is easily left out of the paste.
  const rowsOf = (section, needed) => {
    const own = blocks.filter((b) => b.section === section);
    if (own.length > 1) say('NG', `${section}: ${own.length} text blocks (lines ${own.map((b) => b.line).join(', ')}), there must be one`);
    const rows = own.flatMap((b) => b.rows);
    if (needed && !rows.some((r) => r.text.trim())) say('NG', `${section}: no \`\`\`text block under its "## " heading`);
    return rows;
  };
  const angles = (rows) => rows.filter((r) => /[<>]/.test(r.text)).forEach((r) => say('NG', `line ${r.line}: YouTube takes no "<" or ">" here: ${r.text.trim()}`));

  const titles = rowsOf('title', true).filter((r) => r.text.trim());
  for (const r of titles) {
    const title = r.text.trim();
    atMost(`title, "${title}"`, count(title), LIMIT.title);
    if (width(title) > TITLE_COLUMNS) say('LOOK', `title, line ${r.line}: ${width(title)} columns, search results cut at about ${TITLE_COLUMNS} (Japanese characters count two)`);
  }
  angles(titles);

  const description = rowsOf('description', true);
  const text = description.map((r) => r.text).join('\n').trim();
  if (text) {
    atMost('description', count(text), LIMIT.description);
    // Those of the video: the description's, and those of the title that has the most.
    atMost('hashtags', hashtags(text) + Math.max(0, ...titles.map((r) => hashtags(r.text))), LIMIT.hashtags);
    angles(description);
    checkChapters(description, scenes, joined, say);
    if (scenes && missingNote(scenes)) say('LOOK', missingNote(scenes));
  }

  const tags = rowsOf('tags', false).map((r) => r.text).join('\n');
  if (tags.trim()) atMost('tags', tagsLength(tags), LIMIT.tags);
  rowsOf('pinned comment', false);

  for (const b of blocks) {
    for (const p of placeholders(b.rows.map((r) => r.text).join('\n'))) say(p.level, `line ${b.rows[p.row].line}: ${p.text}`);
    if (['title', 'description'].includes(b.section)) continue; // Told about "<" above.
    for (const r of b.rows) {
      const angled = /<[^<>\s][^<>]*>/.exec(r.text);
      if (angled) say('NG', `line ${r.line}: a placeholder: ${angled[0]}`);
    }
  }
  for (const u of new Set(blocks.flatMap((b) => b.rows).flatMap((r) => addresses(r.text)))) say('URL', u);
  console.log(problems ? `RESULT: ${problems} problem(s)` : 'RESULT: no problems; open every URL and read the LOOK lines');
  return !problems;
}

// ---- Command line -----------------------------------------------------------------------------------------

const COMMANDS = {
  srt: { run: srt, least: 3, most: 3, options: ['video', 'line'] },
  chapters: { run: chapters, least: 1, most: 2, options: ['video'] },
  check: { run: check, least: 1, most: 1, options: ['scenes', 'video'] },
};

function main(argv) {
  const [name, ...rest] = argv;
  const command = Object.hasOwn(COMMANDS, name || '') ? COMMANDS[name] : null;
  if (!command) throw new Usage(name ? `Unknown command: ${name}` : 'No command');
  const args = [];
  const options = {};
  while (rest.length) {
    const word = rest.shift();
    if (!word.startsWith('--')) {
      args.push(word);
      continue;
    }
    const option = word.slice(2);
    if (!command.options.includes(option)) throw new Usage(`Unknown option for ${name}: ${word}`);
    if (!rest.length || !rest[0] || rest[0].startsWith('--')) throw new Usage(`${word} needs a value`);
    options[option] = rest.shift();
  }
  if (args.length < command.least || args.length > command.most || args.some((a) => !a)) throw new Usage(`Wrong number of arguments for ${name}`);
  if (options.line !== undefined) {
    if (!/^\d+$/.test(options.line) || Number(options.line) < MIN_LINE) throw new Usage(`--line must be a whole number of columns, ${MIN_LINE} or more`);
    options.line = Number(options.line);
  }
  // The script and the notes are Markdown: an output path in the wrong place must not replace them.
  if (name === 'srt' && !/\.srt$/i.test(args[2])) throw new Usage(`The output must be a .srt file: ${args[2]}`);
  return command.run(args, options);
}

module.exports = { width, cuesOf, verify };

if (require.main === module) {
  try {
    process.exitCode = main(process.argv.slice(2)) ? 0 : 1;
  } catch (e) {
    if (e instanceof Usage) {
      const usage = fs.readFileSync(__filename, 'utf8').split('\n').filter((l) => /^\/\/ {3}node /.test(l)).map((l) => l.slice(3));
      console.error(`youtube.cjs: ${e.message}\nUsage:\n${usage.join('\n')}`);
      process.exitCode = 2;
    } else if (e instanceof Problem) {
      console.error('youtube.cjs: ' + e.message);
      process.exitCode = 1;
    } else {
      throw e;
    }
  }
}
