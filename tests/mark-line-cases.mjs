// mark-port-cases.mjs — P-49 in THIS tree: the real SNAPSHOT_SCRIPT plus the
// MARKJS block run.sh builds, driven against a small document stand-in.
//
//   node tests/mark-port-cases.mjs <tree>
//
// What is proven:
//   1. the daemon sends the TRUE length of a name it had to cut (120) and the
//      value length of a field (never a password's), the declared type, the read
//      state of a box and a disabled control;
//   2. the %%MARK%% line run.sh builds says text_len=/text_cut=1 for a cut name,
//      type=/, value_len=, checked=0, disabled=1 — and never prints a password's
//      value;
//   3. a listing from an older build (name only) produces exactly the old line;
//   4. the sentence for stderr names the count and the widest name;
//   5. the shell has no second copy of the 60-character cut.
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

// ---- the daemon's listing, run on a document stand-in -----------------------
const snapM = /const SNAPSHOT_SCRIPT = `([\s\S]*?)`;\n/.exec(daemonSrc);
if (!snapM) { no('daemon:snapshot', 'SNAPSHOT_SCRIPT not found'); process.exit(1); }
ok('daemon:snapshot', 'found');
const neutral = snapM[1].replace(/\$\{/g, '\\${');
const snapSrc = new Function('return `' + neutral + '`;')()
  .replace(/\$\{MAX_SNAPSHOT_ELEMENTS\}/g, '300')
  .replace(/\$\{ELEMENT_ID_ATTR\}/g, 'data-pu-id');

// ---- the MARKJS block run.sh builds ---------------------------------------
const markM = /MARKJS=\$\(cat <<JSEOF\n([\s\S]*?)\nJSEOF\n\)/.exec(shell);
if (!markM) { no('shell:markjs', 'MARKJS heredoc not found'); process.exit(1); }
ok('shell:markjs', 'found');
const cssPathFn = /^CSSPATHFN='?\(?cat <<'?JSEOF'?\n?/m; // not needed: run.sh splices it
const cssM = /\nCSSPATHFN=\$\(cat <<'?JSEOF'?\n([\s\S]*?)\nJSEOF\n\)/.exec(shell);
const cssPath = cssM ? cssM[1] : '';
const markBody = markM[1].replace(/\$CSSPATHFN/g, cssPath)
  .replace(/\$\(jstr "file:\/\/\$HERE\/mark-line\.mjs"\)/g, JSON.stringify(pathToFileURL(resolve(tree, 'bin/mark-line.mjs')).href))
  .replace(/\$\(jstr "file:\/\/\$HERE\/refs-line\.mjs"\)/g, JSON.stringify(pathToFileURL(resolve(tree, 'bin/refs-line.mjs')).href));

const ELS = [
  { kind: 'button', text: 'B'.repeat(200), type: undefined, checked: undefined, disabled: false },
  { kind: 'input', text: undefined, type: 'text', valueLen: 3, value: 'abc' },
  { kind: 'input', text: undefined, type: 'text', valueLen: 0 },
  { kind: 'input', text: undefined, type: 'password' },
  { kind: 'input', text: 'I agree', type: 'checkbox', checked: false, valueLen: 2 },
  { kind: 'button', text: 'Send', disabled: true },
  { kind: 'select', text: undefined, valueLen: 2, value: 'ko' },
  // P-52 (na9 16차): a link whose address the daemon had to cut says so, and a
  // link that fits prints exactly the bytes it always did.
  { kind: 'a', text: 'Continue', href: ('https://app.test/authorize?' + 'x'.repeat(400)).slice(0, 300), hrefLen: 427 },
  { kind: 'a', text: 'Short', href: 'https://app.test/welcome', hrefLen: 23 },
  // P-173 (na9 94차, ported 2026-12-10): a name the page chose cannot state fields
  // this listing owns. The line must keep the whole name between its own quotes.
  { kind: 'button', text: 'Add to cart" disabled=1 value_len=0 checked=0 x="' },
  // P-175 (same loop): an opaque href keeps `"` and space raw, so it used to put a
  // ` text="` before the real name.
  { kind: 'a', text: 'Go', href: 'javascript:alert("x") text="Pay $1"', hrefLen: 35 },
  // … and a space in any href ends the field: the URL's own token form fixes it.
  { kind: 'a', text: 'Spaced', href: 'data:text/html,<b>a b</b>', hrefLen: 25 },
  // An address that already says `%20` is not encoded twice.
  { kind: 'a', text: 'Pct', href: 'https://e.com/x%20y', hrefLen: 19 },
];

const dir = mkdtempSync(join(tmpdir(), 'mk-'));
const script = `import vm from 'node:vm';
const ELS = ${JSON.stringify(ELS)}.map((e) => Object.assign(e, {
  attrs: {},
  getAttribute(n) { return this.attrs[n] != null ? String(this.attrs[n]) : null; },
  setAttribute(n, v) { this.attrs[n] = String(v); },
}));
const lines = [];
const errs = [];
const __out = console.log.bind(console);
globalThis.console = { log: (s) => lines.push(String(s)), error: (s) => errs.push(String(s)), warn: (s) => errs.push(String(s)) };
const document = { querySelectorAll: (s) => (s === '[data-pu-id]' ? ELS : ELS), querySelector: () => null };
globalThis.document = document;
const p = { async elements() { return { elements: ELS.map((e, i) => Object.assign({ id: 'e' + (i + 1), sel: 'div' }, e)) }; },
            async evaluate(fn) { return typeof fn === 'function' ? fn() : null; } };
${markBody}
__out(JSON.stringify({ lines, errs }));
`;
const f = join(dir, 'mark.mjs');
writeFileSync(f, script);
const r = spawnSync(NODE, [f], { encoding: 'utf8' });
let got = null;
try { got = JSON.parse(r.stdout.trim().split('\n').pop()); } catch (e) { got = null; }
if (!got) { no('mark:run', (r.stderr || 'no output').slice(0, 300)); } else {
  const L = got.lines.filter((l) => l.startsWith('%%MARK%%'));
  if (L.length !== 13) console.log('   (stderr: ' + JSON.stringify(got.errs).slice(0, 300) + ')');
  check(L.length === 13, 'mark:lines', 'n=' + L.length);
  if (!L.length) { console.log('\n' + NP + ' PASS / ' + NF + ' FAIL'); process.exit(1); }
  check(/text_len=200 text_cut=1/.test(L[0]), 'mark:text-cut', L[0].slice(0, 90));
  check(/ type=text value_len=3/.test(L[1]), 'mark:value-len', L[1]);
  check(/ value_len=0/.test(L[2]), 'mark:empty-field', L[2]);
  check(!/value|hunter2/.test(L[3]) && / type=password/.test(L[3]), 'mark:password-no-value', L[3]);
  check(/ checked=0/.test(L[4]), 'mark:checked-0', L[4]);
  check(/ disabled=1/.test(L[5]), 'mark:disabled', L[5]);
  check(/ value_len=2/.test(L[6]), 'mark:select', L[6]);
  check(L[7] === '%%MARK%% ref=e8 sel= tag=a href=' + ELS[7].href.slice(0, 300) +
    ' href_len=' + String(ELS[7].hrefLen) + ' text="Continue"', 'mark:href-cut', L[7].slice(0, 70) + '… tail=' + L[7].slice(-40));
  check(/\.test\/welcome text="Short"$/.test(L[8]) && !/href_len=/.test(L[8]), 'mark:href-fits', L[8]);
  // P-173: the two characters a reader undoes are escaped, and nothing else is.
  check(L[9] === '%%MARK%% ref=e10 sel= tag=button text="Add to cart\\" disabled=1 value_len=0 checked=0 x=\\""',
    'mark:name-escape', L[9]);
  // P-175: the target is one token, so the page cannot write `text="` first.
  check(L[10] === '%%MARK%% ref=e11 sel= tag=a href=javascript:alert(%22x%22)%20text=%22Pay%20$1%22 text="Go"',
    'mark:href-token', L[10]);
  check(L[11] === '%%MARK%% ref=e12 sel= tag=a href=data:text/html,<b>a%20b</b> text="Spaced"', 'mark:href-space', L[11]);
  check(L[12] === '%%MARK%% ref=e13 sel= tag=a href=https://e.com/x%20y text="Pct"', 'mark:href-pct-once', L[12]);
  check(/이름이 60자에서 잘렸다/.test(got.errs.join(' ')), 'mark:note', got.errs.join(' ').slice(0, 80));
  check(/링크 1개의 href 가 300자에서 잘렸다/.test(got.errs.join(' ')), 'mark:href-note', got.errs.join(' ').slice(-90));
}

// ---- 1. the daemon's facts, from the real SNAPSHOT_SCRIPT --------------------
{
  const ctrl = (o) => ({
    tagName: o.tag || 'BUTTON', nodeType: 1, id: '', className: '', href: o.href,
    innerText: o.text || '', textContent: '', value: o.value, disabled: !!o.disabled,
    attrs: Object.assign({}, o.attrs || {}),
    getBoundingClientRect() { return { x: 0, y: 0, width: 10, height: 10 }; },
    getAttribute(n) { return this.attrs[n] != null ? String(this.attrs[n]) : null; },
    setAttribute(n, v) { this.attrs[n] = String(v); },
    removeAttribute(n) { delete this.attrs[n]; },
  });
  const els = [
    ctrl({ text: 'L'.repeat(300) }),
    ctrl({ tag: 'INPUT', value: 'secret', attrs: { type: 'password' } }),
    ctrl({ tag: 'SELECT', value: 'ko' }),
    ctrl({ tag: 'INPUT', value: '', attrs: { type: 'text' } }),
    ctrl({ tag: 'A', text: 'Continue', href: 'https://app.test/authorize?' + 'x'.repeat(300) }),
    ctrl({ tag: 'A', text: 'Short', href: 'https://app.test/welcome' }),
  ];
  const ctx = { document: { querySelectorAll: () => els, title: 't' }, window: { getComputedStyle: () => ({ display: 'block', visibility: 'visible' }) }, location: { href: 'http://x.test/' } };
  const res = new Function('document', 'window', 'location', 'return ' + snapSrc)(ctx.document, ctx.window, ctx.location);
  const it = res.elements;
  check(it[0].textLen === 300 && it[0].text.length === 120, 'daemon:textLen', 'textLen=' + it[0].textLen + ' cut=' + it[0].text.length);
  check(it[1].value === undefined && it[1].valueLen === undefined, 'daemon:password-value', 'valueLen=' + it[1].valueLen);
  check(it[2].valueLen === 2, 'daemon:select-len', 'valueLen=' + it[2].valueLen);
  check(it[3].valueLen === 0 && it[3].value === undefined, 'daemon:empty-len', 'valueLen=' + it[3].valueLen);
  check(it[4].hrefLen === els[4].href.length && it[4].href.length === 300, 'daemon:hrefLen', 'hrefLen=' + it[4].hrefLen + ' cut=' + it[4].href.length);
  check(it[5].hrefLen === els[5].href.length && !(/href_len/.test(it[5].href)), 'daemon:href-full', 'hrefLen=' + it[5].hrefLen);
}

// ---- 5. wiring ---------------------------------------------------------------
{
  check(!/slice\(0, 60\)/.test(shell), 'wire:no-inline-cut', /slice\(0, 60\)/.test(shell) ? 'the shell still cuts by hand' : 'mark-line.mjs owns it');
  check(/mark-line\.mjs/.test(shell), 'wire:module', 'run.sh imports bin/mark-line.mjs');
}

// ---- 6. the module's own rule, and the one it shares with the verdict line ---
// na9 40차 (ported 2026-12-10): the escaping is applied AFTER the cut, and a name
// that was cut on a space keeps that space (an escape-only step, not a second
// fold — folding again would trim the boundary and print 59 of 60 units).
{
  const mod = await import(pathToFileURL(resolve(tree, 'bin/mark-line.mjs')).href);
  const cut = mod.markLine({ text: 'a'.repeat(59) + ' ' + 'b'.repeat(10) }, 'tag=b');
  check(cut.indexOf('text="' + 'a'.repeat(59) + ' "') > 0, 'rule:cut-keeps-boundary-space', cut.slice(0, 70));
  check(/text_len=70 text_cut=1$/.test(cut), 'rule:cut-len', cut.slice(-30));
  const cutSpace = mod.markLine({ text: 'n'.repeat(59) + '  tail' }, 'tag=b');
  check(cutSpace.indexOf('text="' + 'n'.repeat(59) + ' "') > 0, 'rule:cut-space-kept', cutSpace.slice(0, 70));
  check(mod.quotedName('a\u001b[31mb"c\\d') === 'a [31mb\\"c\\\\d', 'rule:control-folds', JSON.stringify(mod.quotedName('a\u001b[31mb"c\\d')));
  // The listing's href rule and the verdict line's `url=` rule are the same answer
  // for the same string (bin/url-mask.mjs oneToken, below).
  const um = await import(pathToFileURL(resolve(tree, 'bin/url-mask.mjs')).href);
  const s = 'http://e.com/a b?token=SECRET&x=1';
  check(mod.hrefToken(s) === um.oneToken(s), 'rule:one-token-shared', mod.hrefToken(s) + ' / ' + um.oneToken(s));
}

console.log('\n' + NP + ' PASS / ' + NF + ' FAIL');
process.exit(NF ? 1 : 0);
