// scroll-facts.mjs — what `scroll` actually did to the window.
//
//   node bin/scroll-facts.mjs --meta <meta.json>     # fields line, then the note line
//   node bin/scroll-facts.mjs --note '<fields line>' # just the sentence
//
// `scroll <url> [n]` walks the window down n viewports with a pause between the
// steps. Until now the verdict line said nothing about the walk: a page that was
// already at its end, or not taller than the window at all, answered the same
// `url=<url> chars=<n>` as a page that really moved. The action even measured
// `scrollY` and nobody printed it — the same class of dead field as the element
// listing's `truncated` (P-46, 2026-11-30).
//
// Why it matters to an agent: the usual reason to scroll is lazy content. When
// the scroll never happened, the body after it is the body before it, and
// "nothing more came" reads exactly like "there is nothing more". The fields
// below let a caller tell those apart without a second command.
//
//   scrolls=3 moved=2 y=1840 doc_h=2400 vp_h=800
//   scrolls=3 moved=3 y=1800 doc_h=1800 vp_h=800 at_end=1
//   scrolls=5 moved=0 y=0 doc_h=700 vp_h=800 fits=1
//
//   scrolls=  steps walked (what the caller asked for, after the numeric check)
//   moved=    steps whose scrollY actually changed
//   y=        where the window stopped (CSS px from the top)
//   doc_h=    the document's scrollHeight, vp_h= the window's innerHeight
//   at_end=1  the window cannot go further down (y + viewport >= doc_h - 2)
//   fits=1   there was nothing to scroll in this window (doc_h <= viewport + 2)
//
// `at_end`/`fits` are facts about THIS window, not a claim that the page has no
// content below: a page that scrolls an inner container does not move here, and
// the note says so. Nothing here decides that the caller should scroll more or
// less — it reports the walk.

import { readFileSync } from 'node:fs';

const num = (v) => {
  const n = Number(v);
  return Number.isFinite(n) ? Math.round(n) : null;
};

// The walk, reduced to the four numbers a line can carry. Kept here (not in the
// page script) so the browser-free cases run the same arithmetic the verdict
// line uses.
export function scrollFacts(meta) {
  const m = meta && typeof meta === 'object' ? meta : {};
  const steps = Array.isArray(m.scrollSteps) ? m.scrollSteps : [];
  let moved = 0;
  for (const s of steps) {
    const y0 = Array.isArray(s) ? num(s[0]) : num(s && s.y0);
    const y1 = Array.isArray(s) ? num(s[1]) : num(s && s.y1);
    // A step that went backwards is not "movement down"; count only forward
    // moves, because that is what the walk was for.
    if (y0 !== null && y1 !== null && y1 > y0) moved += 1;
  }
  const asked = num(m.scrolls);
  const y = num(m.scrollY);
  const docH = num(m.docH);
  const innerH = num(m.innerH);
  const known = y !== null && docH !== null && innerH !== null && docH > 0 && innerH > 0;
  return {
    scrolls: steps.length || (asked !== null && asked > 0 ? asked : 0),
    moved: moved,
    y: y === null ? 0 : y,
    docH: docH === null ? 0 : docH,
    innerH: innerH === null ? 0 : innerH,
    known: known,
    atEnd: known && docH > innerH + 2 && y + innerH >= docH - 2,
    fits: known && docH <= innerH + 2,
  };
}

export function scrollFields(meta) {
  const f = scrollFacts(meta);
  const out = ['scrolls=' + f.scrolls, 'moved=' + f.moved, 'y=' + f.y];
  // Without a measurement there is nothing true to say about the document, so
  // the size fields stay off rather than printing zeros as if they were read.
  if (f.known) {
    out.push('doc_h=' + f.docH, 'vp_h=' + f.innerH);
    if (f.atEnd) out.push('at_end=1');
    if (f.fits) out.push('fits=1');
  }
  return out.join(' ');
}

// The sentence a caller gets on stderr, parsed from the line that was printed —
// one source for both, so the words cannot describe numbers the line does not
// carry. Empty when the walk did what was asked and there is nothing to add.
export function scrollNote(line) {
  const s = String(line || '');
  const get = (k) => {
    const m = new RegExp('(?:^| )' + k + '=([0-9]+)').exec(s);
    return m ? Number(m[1]) : null;
  };
  const scrolls = get('scrolls');
  const moved = get('moved');
  const y = get('y');
  const docH = get('doc_h');
  const vp = get('vp_h');
  if (scrolls === null || moved === null || y === null || docH === null || vp === null) return '';
  if (/(?:^| )fits=1/.test(s)) {
    return '이 창은 스크롤할 것이 없다 — 문서가 뷰포트보다 길지 않다 (doc_h=' + docH + ' vp_h=' + vp +
      '). 내부 컨테이너가 스크롤하는 페이지라면 움직이지 않는 것이 맞다';
  }
  if (/(?:^| )at_end=1/.test(s) && moved < scrolls) {
    return '스크롤 ' + scrolls + '회 중 ' + moved + '회만 움직였다 — 문서 끝에 닿았다 (y=' + y +
      ' doc_h=' + docH + ' vp_h=' + vp + '). 더 내려갈 곳이 없다';
  }
  return '';
}

if (process.argv[1] && process.argv[1].endsWith('scroll-facts.mjs')) {
  const argv = process.argv.slice(2);
  const at = argv.indexOf('--meta');
  if (at >= 0 && argv[at + 1]) {
    let meta = {};
    try {
      meta = JSON.parse(readFileSync(argv[at + 1], 'utf8'));
    } catch (e) {
      meta = {};
    }
    const line = scrollFields(meta);
    process.stdout.write(line + '\n' + scrollNote(line) + '\n');
  } else if (argv.includes('--note') && argv[argv.indexOf('--note') + 1]) {
    process.stdout.write(scrollNote(argv[argv.indexOf('--note') + 1]) + '\n');
  } else {
    const arg = (name, dflt) => {
      const i = argv.indexOf('--' + name);
      return i >= 0 ? argv[i + 1] : dflt;
    };
    // A synthetic walk for a human asking "what would the line say": n steps of
    // one viewport, the first `moved` of them really moving.
    const n = Number(arg('scrolls', '0')) || 0;
    const mvd = Number(arg('moved', '0')) || 0;
    const vp = Number(arg('vp_h', '800')) || 800;
    const docH = Number(arg('doc_h', '0')) || 0;
    const steps = [];
    for (let i = 0; i < n; i++) {
      const y0 = i * vp;
      steps.push([y0, i < mvd ? y0 + vp : y0]);
    }
    const meta = { scrolls: n, scrollSteps: steps, scrollY: mvd * vp, docH: docH, innerH: vp };
    process.stdout.write(scrollFields(meta) + '\n');
  }
}
