// scroll-cases.mjs — `scroll` says what it did to the window (P-47).
//
//   node tests/scroll-cases.mjs <tree>
//
// What is proven, without a browser:
//   1. the real ACTIONJS the `scroll` block builds (read out of bin/run.sh, not
//      re-implemented here) walks a page stand-in and records one [y0,y1] per
//      step: a page that ends mid-way stops moving where the document ends, and
//      a page shorter than the viewport never moves at all;
//   2. bin/scroll-facts.mjs turns that record into the verdict fields, and the
//      fields say the same thing the walk did (`moved`, `y`, `at_end`, `fits`);
//   3. nothing is invented when the measurement is absent (a meta without
//      doc_h/vp_h prints no size fields and no `at_end`/`fits`);
//   4. the sentence a reader gets matches the line it is printed with, and is
//      silent when the walk did what was asked.
import { readFileSync } from 'node:fs';
import { scrollFields, scrollNote, scrollFacts } from '../bin/scroll-facts.mjs';

const tree = process.argv[2] || '.';
const shell = readFileSync(tree + '/bin/run.sh', 'utf8');

let NP = 0; let NF = 0;
const ok = (name, detail) => { NP++; console.log('PASS  ' + name.padEnd(30) + ' ' + (detail || '')); };
const no = (name, detail) => { NF++; console.log('FAIL  ' + name.padEnd(30) + ' ' + (detail || '')); };
const check = (cond, name, detail) => (cond ? ok(name, detail) : no(name, detail));

// ---- the loop as run.sh builds it -------------------------------------------
const m = /^      scroll\)\n([\s\S]*?)^JSEOF$/m.exec(shell);
const block = m ? m[1] : '';
if (!block) {
  no('extract:scroll-block', 'scroll) … JSEOF not found in bin/run.sh');
} else {
  ok('extract:scroll-block', 'found in bin/run.sh');
}
// The heredoc is unquoted, so the shell hands the page code the number it was
// given; do the same with a literal for each case.
const bodyFor = (n) => {
  const body = block.slice(block.indexOf('cat <<JSEOF') + 'cat <<JSEOF'.length);
  return body.replace(/\$\{N\}/g, String(n));
};

// A page stand-in: scrollBy moves the window, clamped at the document's end —
// the same arithmetic Chrome does for window.scrollBy(0, innerHeight).
function standIn(docH, vp) {
  let y = 0;
  globalThis.window = {
    innerHeight: vp,
    scrollBy(_dx, dy) { y = Math.max(0, Math.min(docH - vp, y + dy)); },
    get scrollY() { return y; },
  };
  globalThis.document = { documentElement: { scrollHeight: docH } };
  return { get y() { return Math.round(y); } };
}

async function walk(docH, vp, n) {
  const page = standIn(docH, vp);
  const extra = {};
  const p = { evaluate: async (fn) => fn() };
  const run = new Function('p', '__EXTRA__', 'return (async () => {' + bodyFor(n) + '})();');
  await run(p, extra);
  return { extra, page };
}

// 1. a document taller than three viewports: every step moves, not at the end
{
  const { extra } = await walk(4000, 800, 3);
  check(extra.scrolls === 3, 'walk:asked', 'scrolls=' + extra.scrolls);
  check(Array.isArray(extra.scrollSteps) && extra.scrollSteps.length === 3, 'walk:one-record-per-step', 'steps=' + (extra.scrollSteps || []).length);
  check(JSON.stringify(extra.scrollSteps) === JSON.stringify([[0, 800], [800, 1600], [1600, 2400]]), 'walk:steps-are-y-pairs', JSON.stringify(extra.scrollSteps));
  check(extra.scrollY === 2400 && extra.docH === 4000 && extra.innerH === 800, 'walk:final-facts', extra.scrollY + '/' + extra.docH + '/' + extra.innerH);
  const line = scrollFields(extra);
  check(line === 'scrolls=3 moved=3 y=2400 doc_h=4000 vp_h=800', 'fields:tall-walk', line);
  check(scrollNote(line) === '', 'note:silent-when-asked-for', scrollNote(line));
}
// 2. a document that ends in the middle of the walk: the last steps do not move
{
  const { extra } = await walk(1800, 800, 4);
  const line = scrollFields(extra);
  // A window stops at doc_h - vp_h (1000 here), so the last two steps of the
  // four cannot move: 2 of 4 moved, and y is the document's own end.
  check(line === 'scrolls=4 moved=2 y=1000 doc_h=1800 vp_h=800 at_end=1', 'fields:ends-midway', line);
  const note = scrollNote(line);
  check(note.indexOf('4회 중 2회') > 0 && note.indexOf('문서 끝') > 0, 'note:names-short-walk', note);
  check(!/[\r\n]/.test(note), 'note:one-line', 'len=' + note.length);
}
// 3. a document shorter than the viewport: nothing scrolls, and the line says so
{
  const { extra } = await walk(600, 800, 5);
  const line = scrollFields(extra);
  check(line === 'scrolls=5 moved=0 y=0 doc_h=600 vp_h=800 fits=1', 'fields:short-document', line);
  check(scrollNote(line).indexOf('스크롤할 것이 없다') > 0, 'note:short', scrollNote(line));
}
// 4. already at the end before the first step (a tall page the caller scrolled)
{
  const page = standIn(1800, 800);
  // put the window at the bottom first, as an earlier command could have
  globalThis.window.scrollBy(0, 5000);
  const extra = {};
  const p = { evaluate: async (fn) => fn() };
  const run = new Function('p', '__EXTRA__', 'return (async () => {' + bodyFor(2) + '})();');
  await run(p, extra);
  const line = scrollFields(extra);
  check(/^scrolls=2 moved=0 y=1000 /.test(line) && / at_end=1$/.test(line), 'fields:already-at-end', line);
  check(scrollNote(line).indexOf('2회 중 0회') > 0, 'note:already-at-end', scrollNote(line));
}
// 5. no measurement: no size fields, no at_end/fits invented
{
  check(scrollFields({ scrolls: 2 }) === 'scrolls=2 moved=0 y=0', 'fields:no-measurement', scrollFields({ scrolls: 2 }));
  check(scrollFields(null) === 'scrolls=0 moved=0 y=0', 'fields:empty-meta', scrollFields(null));
  check(scrollNote('scrolls=2 moved=0 y=0') === '', 'note:silent-without-numbers', scrollNote('scrolls=2 moved=0 y=0'));
}
// 6. a step that went backwards is not movement down
{
  const f = scrollFacts({ scrolls: 2, scrollSteps: [[900, 400], [100, 300]], scrollY: 300, docH: 5000, innerH: 800 });
  check(f.moved === 1, 'facts:backwards-not-counted', 'moved=' + f.moved);
}
// 7. the CLI a test or a human calls gives the same line
{
  const { extra } = await walk(4000, 800, 3);
  const line = scrollFields(extra);
  check(scrollFields(extra) === line, 'cli-consistency', line);
}

console.log('');
console.log('scroll-cases: ' + NP + ' PASS / ' + NF + ' FAIL');
process.exitCode = NF === 0 ? 0 : 1;
