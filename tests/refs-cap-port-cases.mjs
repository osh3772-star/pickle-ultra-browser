// refs-cap-port-cases.mjs — P-46 in THIS tree: a listing that stopped at the cap
// says so. Driven against a document stand-in; no browser.
//
//   node tests/refs-cap-port-cases.mjs <tree>
//
// What is proven:
//   1. the real SNAPSHOT_SCRIPT stops at MAX_SNAPSHOT_ELEMENTS (300) and carries
//      the cap it used, so run.sh has no second copy of 300;
//   2. a listing that fits is not marked cut;
//   3. bin/refs-line.mjs puts `truncated=1 refs_cap=<n>` on a cut listing and
//      leaves a complete line as just `refs=<n>`, so existing readers keep working;
//   4. the %%REFS%% line run.sh prints comes from that module and the sentence a
//      reader gets names the cap;
//   5. the verdict line of `open` carries the fields;
//   6. P-58 (na9 17차, 2026-12-01): the listing counts what it left out
//      (`notShown`, and an <input type="hidden"> is not counted) and the sel=
//      addresses it cannot promise are unique (`selCounts`: an id used twice,
//      a path stopped at the 6-level cap); each is omitted when zero, so every
//      older line keeps its bytes, and the sentence names each fact.
import { readFileSync, writeFileSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { spawnSync } from 'node:child_process';

const tree = process.argv[2] || '.';
const NODE = process.execPath;
const daemonSrc = readFileSync(tree + '/bin/cdp-daemon.mjs', 'utf8');
const shell = readFileSync(tree + '/bin/run.sh', 'utf8');

let NP = 0; let NF = 0;
const ok = (n, d) => { NP++; console.log('PASS  ' + n.padEnd(28) + ' ' + (d || '')); };
const no = (n, d) => { NF++; console.log('FAIL  ' + n.padEnd(28) + ' ' + (d || '')); };
const check = (c, n, d) => (c ? ok(n, d) : no(n, d));

// ---- 1. the listing itself ---------------------------------------------------
const snapM = /const SNAPSHOT_SCRIPT = `([\s\S]*?)`;\n/.exec(daemonSrc);
if (!snapM) { no('daemon:snapshot', 'SNAPSHOT_SCRIPT not found'); process.exit(1); }
const neutral = snapM[1].replace(/\$\{/g, '\\${');
const snapSrc = new Function('return `' + neutral + '`;')()
  .replace(/\$\{MAX_SNAPSHOT_ELEMENTS\}/g, '300')
  .replace(/\$\{ELEMENT_ID_ATTR\}/g, 'data-pu-id');

const ctrl = () => ({
  tagName: 'BUTTON', nodeType: 1, id: '', className: '', innerText: 'b', textContent: '', href: undefined,
  attrs: {},
  getBoundingClientRect() { return { x: 0, y: 0, width: 10, height: 10 }; },
  getAttribute(n) { return this.attrs[n] != null ? String(this.attrs[n]) : null; },
  setAttribute(n, v) { this.attrs[n] = String(v); },
  removeAttribute(n) { delete this.attrs[n]; },
});
// `spec`: { tag, attrs, hidden: 'none'|'invisible'|'nobox' } — the three ways a
// control that matched the selector is not on screen.
const ctrlOf = (spec) => {
  const c = ctrl();
  const s = spec || {};
  if (s.tag) c.tagName = s.tag;
  c.attrs = s.attrs || {};
  c.__hidden = s.hidden || '';
  c.getBoundingClientRect = () => (s.hidden === 'nobox'
  ? { x: 0, y: 0, width: 0, height: 0 }
  : { x: 0, y: 0, width: 10, height: 10 });
  return c;
};
const listOf = (n) => {
  const els = Array.from({ length: n }, ctrl);
  const run = new Function('document', 'window', 'location', 'return ' + snapSrc);
  return run(
    { querySelectorAll: () => els, title: 't' },
    { getComputedStyle: () => ({ display: 'block', visibility: 'visible' }) },
    { href: 'http://x.test/' },
  );
};
// The listing against a page whose controls answer for themselves: the style and
// the box come from the element, as they do on a real page.
const listSpecs = (specs) => {
  const els = specs.map(ctrlOf);
  const run = new Function('document', 'window', 'location', 'return ' + snapSrc);
  return run(
    { querySelectorAll: () => els, title: 't' },
    {
      getComputedStyle: (el) => ({
        display: el && el.__hidden === 'none' ? 'none' : 'block',
        visibility: el && el.__hidden === 'invisible' ? 'hidden' : 'visible',
      }),
    },
    { href: 'http://x.test/' },
  );
};
{
  const r320 = listOf(320);
  check(r320.elements.length === 300, 'snap:stops-at-cap', 'len=' + r320.elements.length);
  check(r320.truncated === true, 'snap:truncated', 'truncated=' + r320.truncated);
  check(r320.cap === 300, 'snap:cap-carried', 'cap=' + r320.cap);
  check(r320.notShown === 0, 'snap:nothing-left-out', 'notShown=' + r320.notShown);
  const r3 = listOf(3);
  check(r3.elements.length === 3 && r3.truncated === false, 'snap:fits', 'len=' + r3.elements.length + ' truncated=' + r3.truncated);
}
// P-58: what the listing left out. A control that matched the selector but is
// display:none, visibility:hidden or has no box is not listed — and its absence
// used to be silent, so "no line" read as "not on the page".
{
  const r = listSpecs([
    {},                                              // listed
    { hidden: 'none' },                              // a control in a closed <details>
    { hidden: 'invisible' },                         // visibility:hidden
    { hidden: 'nobox' },                             // collapsed, or not laid out yet
    { tag: 'INPUT', attrs: { type: 'hidden' }, hidden: 'none' }, // never on screen by design — not counted
    {},                                              // listed
  ]);
  check(r.elements.length === 2, 'snap:hidden-not-listed', 'len=' + r.elements.length);
  check(r.notShown === 3, 'snap:counts-what-it-dropped', 'notShown=' + r.notShown);
  check(r.elements.every((e) => /^e\d+$/.test(String(e.id))), 'snap:ids-still-sequential', 'ids=' + r.elements.map((e) => e.id).join(','));
}

// ---- 3. the fields -----------------------------------------------------------
{
  const mod = await import(pathToFileURL(resolve(tree, 'bin/refs-line.mjs')).href);
  check(mod.refsFields({ elements: [{}, {}] }) === 'refs=2', 'fields:complete', mod.refsFields({ elements: [{}, {}] }));
  const cut = mod.refsFields({ elements: Array.from({ length: 300 }, () => ({})), truncated: true, cap: 300 });
  check(cut === 'refs=300 truncated=1 refs_cap=300', 'fields:cut', cut);
  const noCap = mod.refsFields({ elements: [{}], truncated: true });
  check(noCap === 'refs=1 truncated=1 refs_cap=0', 'fields:cut-no-cap', noCap);
  const note = mod.refsNote(cut);
  check(/300개에서 잘렸다/.test(note) && note.split('\n').length === 1, 'fields:note', note.slice(0, 50));
  check(mod.refsNote('refs=2') === '', 'fields:no-note', 'ok');
  // P-58: each new fact, alone and together, and nothing invented for zero or
  // for a value that is not a count.
  check(mod.refsFields({ elements: [{}, {}], notShown: 3 }) === 'refs=2 not_shown=3', 'fields:not-shown',
    mod.refsFields({ elements: [{}, {}], notShown: 3 }));
  const addr = mod.refsFields({ elements: [{}, {}], selDup: 2, selCut: 1 });
  check(addr === 'refs=2 sel_dup=2 sel_cut=1', 'fields:addresses', addr);
  const all4 = mod.refsFields({ elements: [{}], truncated: true, cap: 300, notShown: 3, selDup: 2, selCut: 1 });
  check(all4 === 'refs=1 truncated=1 refs_cap=300 not_shown=3 sel_dup=2 sel_cut=1', 'fields:order', all4);
  const zero = mod.refsFields({ elements: [], notShown: 0, selDup: '0', selCut: -1 });
  check(zero === 'refs=0', 'fields:zero-is-silent', zero);
  const nHidden = mod.refsNote('refs=2 not_shown=3');
  check(/3개/.test(nHidden) && /보이지 않아/.test(nHidden) && !/[\r\n]/.test(nHidden), 'fields:note-not-shown', nHidden.slice(0, 60));
  const nAddr = mod.refsNote('refs=9 sel_dup=2 sel_cut=1');
  check(/유일하지 않다/.test(nAddr) && /6단계/.test(nAddr) && !/[\r\n]/.test(nAddr), 'fields:note-addresses', nAddr.slice(0, 60));
  // The rule for the two sel= facts: an id used twice is ambiguous, a path that
  // stopped at the cap is anchored nowhere, and neither is counted when absent.
  const sc = mod.selCounts([{ id: 'go', cut: false }, { id: 'go', cut: false }, { id: '', cut: true }, { id: 'x', cut: false }], { go: 2, x: 1 });
  check(sc.selDup === 2 && sc.selCut === 1, 'sel:counts', JSON.stringify(sc));
  const sc0 = mod.selCounts([{ id: 'x', cut: false }], { x: 1 });
  check(sc0.selDup === 0 && sc0.selCut === 0, 'sel:quiet', JSON.stringify(sc0));
  check(mod.selCounts(null, null).selDup === 0 && mod.selCounts(null, null).selCut === 0, 'sel:garbage', 'null in, zeros out');
}

// ---- 4. the %%REFS%% line run.sh prints --------------------------------------
{
  const markM = /MARKJS=\$\(cat <<JSEOF\n([\s\S]*?)\nJSEOF\n\)/.exec(shell);
  const cssM = /\nCSSPATHFN=\$\(cat <<'?JSEOF'?\n([\s\S]*?)\nJSEOF\n\)/.exec(shell);
  if (!markM || !cssM) { no('shell:markjs', 'block not found'); } else {
    const body = markM[1].replace(/\$CSSPATHFN/g, cssM[1])
      .replace(/\$\(jstr "file:\/\/\$HERE\/mark-line\.mjs"\)/g, JSON.stringify(pathToFileURL(resolve(tree, 'bin/mark-line.mjs')).href))
      .replace(/\$\(jstr "file:\/\/\$HERE\/refs-line\.mjs"\)/g, JSON.stringify(pathToFileURL(resolve(tree, 'bin/refs-line.mjs')).href));
    const dir = mkdtempSync(join(tmpdir(), 'rc-'));
    const script = `const ELS = Array.from({ length: 320 }, (_, i) => ({ id: 'e' + (i + 1), kind: 'button', text: 'b', attrs: {},
  getAttribute(n) { return this.attrs[n] != null ? String(this.attrs[n]) : null; },
  setAttribute(n, v) { this.attrs[n] = String(v); } }));
const TRUNC = ELS.length > 300;
const ELS2 = TRUNC ? ELS.slice(0, 300) : ELS;
const lines = [];
const errs = [];
const __out = console.log.bind(console);
globalThis.console = { log: (s) => lines.push(String(s)), error: (s) => errs.push(String(s)), warn: (s) => errs.push(String(s)) };
globalThis.document = { querySelectorAll: () => ELS2 };
const p = {
  async elements() { return { elements: ELS2, truncated: TRUNC, cap: 300 }; },
  async evaluate(fn) { return typeof fn === 'function' ? fn() : null; },
};
${body}
__out(JSON.stringify({ lines, errs }));
`;
    const f = join(dir, 'rc.mjs');
    writeFileSync(f, script);
    const r = spawnSync(NODE, [f], { encoding: 'utf8' });
    let got = null;
    try { got = JSON.parse(r.stdout.trim().split('\n').pop()); } catch (e) { got = null; }
    if (!got) { no('shell:run', (r.stderr || 'no output').slice(0, 200)); } else {
      if (!got.lines.some((l) => l.startsWith('%%REFS%%'))) console.log('   (errs: ' + JSON.stringify(got.errs).slice(0, 240) + ')');
      const refs = got.lines.filter((l) => l.startsWith('%%REFS%%'));
      check(refs.length === 1, 'shell:refs-line', 'n=' + refs.length);
      check(refs[0] === '%%REFS%% refs=300 truncated=1 refs_cap=300', 'shell:refs-fields', refs[0]);
    }
  }
}

// ---- 4b. the two sel= facts ride the same line (P-58) -----------------------
{
  const markM = /MARKJS=\$\(cat <<JSEOF\n([\s\S]*?)\nJSEOF\n\)/.exec(shell);
  const cssM = /\nCSSPATHFN=\$\(cat <<'?JSEOF'?\n([\s\S]*?)\nJSEOF\n\)/.exec(shell);
  if (!markM || !cssM) { no('shell:sel-markjs', 'block not found'); } else {
    const body = markM[1].replace(/\$CSSPATHFN/g, cssM[1])
      .replace(/\$\(jstr "file:\/\/\$HERE\/mark-line\.mjs"\)/g, JSON.stringify(pathToFileURL(resolve(tree, 'bin/mark-line.mjs')).href))
      .replace(/\$\(jstr "file:\/\/\$HERE\/refs-line\.mjs"\)/g, JSON.stringify(pathToFileURL(resolve(tree, 'bin/refs-line.mjs')).href));
    const dir = mkdtempSync(join(tmpdir(), 'rc2-'));
    // Two controls sharing an id ('dup') and one at the bottom of a seven-deep
    // chain with no id anywhere. The page code walks them itself; nothing here
    // re-implements its counting.
    const script = `const mkEl = (tag, id, puid, parent) => {
  const el = { tagName: tag, id: id || '', className: '', nodeType: 1, children: [], parentElement: parent || null,
    attrs: { 'data-pu-id': puid } };
  el.getAttribute = (n) => (el.attrs[n] != null ? String(el.attrs[n]) : null);
  if (parent) parent.children.push(el);
  return el;
};
const TOP = mkEl('DIV', '', '', null);
const E1 = mkEl('BUTTON', 'dup', 'e1', TOP);
const E2 = mkEl('BUTTON', 'dup', 'e2', TOP);
let cur = TOP;
for (let i = 0; i < 7; i++) cur = mkEl('DIV', '', '', cur);
const E3 = mkEl('BUTTON', '', 'e3', cur);
const WITH_ID = [E1, E2];
const lines = [];
const errs = [];
const __out = console.log.bind(console);
globalThis.console = { log: (s) => lines.push(String(s)), error: (s) => errs.push(String(s)), warn: (s) => errs.push(String(s)) };
globalThis.CSS = { escape: (s) => String(s) };
globalThis.document = {
  querySelectorAll: (sel) => {
    if (sel === '[id]') return WITH_ID;
    if (sel === '[data-pu-id]') return [E1, E2, E3];
    return [];
  },
};
// The listing's items are what the daemon hands back (id/kind/text), not the DOM
// elements: run.sh looks the DOM up by data-pu-id to build sel=.
const ITEMS = [{ id: 'e1', kind: 'button', text: 'one' }, { id: 'e2', kind: 'button', text: 'two' }, { id: 'e3', kind: 'button', text: 'deep' }];
const p = {
  async elements() { return { elements: ITEMS, truncated: false, cap: 300, notShown: 2 }; },
  async evaluate(fn) { return typeof fn === 'function' ? fn() : null; },
};
${body}
__out(JSON.stringify({ lines, errs }));
`;
    const f = join(dir, 'rc2.mjs');
    writeFileSync(f, script);
    const r = spawnSync(NODE, [f], { encoding: 'utf8' });
    let got = null;
    try { got = JSON.parse(r.stdout.trim().split('\n').pop()); } catch (e) { got = null; }
    if (!got) { no('shell:sel-run', (r.stderr || 'no output').slice(0, 200)); } else {
      const refs = got.lines.filter((l) => l.startsWith('%%REFS%%'));
      check(refs.length === 1, 'shell:sel-refs-line', 'n=' + refs.length);
      check(refs[0] === '%%REFS%% refs=3 not_shown=2 sel_dup=2 sel_cut=1', 'shell:sel-fields', refs[0] || '');
      // The copyable addresses still say what they said: the column did not change.
      const marks = got.lines.filter((l) => l.startsWith('%%MARK%%'));
      check(marks.some((l) => / sel=#dup tag=button/.test(l)), 'shell:sel-unchanged', marks.slice(0, 1).join('').slice(0, 70));
    }
  }
}

// ---- 5. the verdict line carries the fields ---------------------------------
{
  check(/REFSLINE/.test(shell), 'shell:reads-line', 'run.sh greps %%REFS%%');
  check(/\$\{REFSLINE:\+ \$REFSLINE\}/.test(shell), 'shell:verdict', 'fields ride on the verdict line');
  check(/refs-line\.mjs" --note/.test(shell), 'shell:note', 'the sentence comes from the module');
}

console.log('\n' + NP + ' PASS / ' + NF + ' FAIL');
process.exit(NF ? 1 : 0);
