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
//   5. the verdict line of `open` carries the fields.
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
const listOf = (n) => {
  const els = Array.from({ length: n }, ctrl);
  const run = new Function('document', 'window', 'location', 'return ' + snapSrc);
  return run(
    { querySelectorAll: () => els, title: 't' },
    { getComputedStyle: () => ({ display: 'block', visibility: 'visible' }) },
    { href: 'http://x.test/' },
  );
};
{
  const r320 = listOf(320);
  check(r320.elements.length === 300, 'snap:stops-at-cap', 'len=' + r320.elements.length);
  check(r320.truncated === true, 'snap:truncated', 'truncated=' + r320.truncated);
  check(r320.cap === 300, 'snap:cap-carried', 'cap=' + r320.cap);
  const r3 = listOf(3);
  check(r3.elements.length === 3 && r3.truncated === false, 'snap:fits', 'len=' + r3.elements.length + ' truncated=' + r3.truncated);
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

// ---- 5. the verdict line carries the fields ---------------------------------
{
  check(/REFSLINE/.test(shell), 'shell:reads-line', 'run.sh greps %%REFS%%');
  check(/\$\{REFSLINE:\+ \$REFSLINE\}/.test(shell), 'shell:verdict', 'fields ride on the verdict line');
  check(/refs-line\.mjs" --note/.test(shell), 'shell:note', 'the sentence comes from the module');
}

console.log('\n' + NP + ' PASS / ' + NF + ' FAIL');
process.exit(NF ? 1 : 0);
