// extract-port-cases.mjs — P-45 in THIS tree: the `extract` block run.sh builds,
// driven end to end with a fake page, no browser.
//
//   node tests/extract-port-cases.mjs <tree>
//
// What is proven:
//   1. the real `extract)` ACTIONJS (read out of bin/run.sh, not re-implemented)
//      returns 200 rows of 350, and the meta it writes says extract=200
//      total=350 truncated=1 limit=200;
//   2. a selector that matches 3 rows says extract=3 total=3 and no truncated=;
//   3. a row whose text is longer than 200 chars is counted as cut=;
//   4. the ref a row carries is the data-pu-id elements() wrote (this tree has no
//      window.__puRefs registry);
//   5. --limit N reaches the page (N rows returned, truncated=1 limit=N) and a
//      bad value is refused before any browser work by the module's CLI;
//   6. the shell has no second copy of the row cap.
import { readFileSync, writeFileSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { spawnSync } from 'node:child_process';

const tree = process.argv[2] || '.';
const NODE = process.execPath;
const shell = readFileSync(tree + '/bin/run.sh', 'utf8');

let NP = 0; let NF = 0;
const ok = (n, d) => { NP++; console.log('PASS  ' + n.padEnd(28) + ' ' + (d || '')); };
const no = (n, d) => { NF++; console.log('FAIL  ' + n.padEnd(28) + ' ' + (d || '')); };
const check = (c, n, d) => (c ? ok(n, d) : no(n, d));

// ---- the block run.sh builds -------------------------------------------------
const m = /^      extract\)\n([\s\S]*?)^JSEOF$/m.exec(shell);
if (!m) { no('extract:block', 'extract) … JSEOF not found in bin/run.sh'); process.exit(1); }
ok('extract:block', 'found in bin/run.sh');
const block = m[1];
const body = block.slice(block.indexOf('cat <<JSEOF') + 'cat <<JSEOF'.length);

const run = (rows, textLen, limit) => {
  const dir = mkdtempSync(join(tmpdir(), 'excas-'));
  const items = dir + '/items.json';
  writeFileSync(items, '[]');
  const code = body
    .replace(/\$\{SELJSON\}/g, JSON.stringify('.row'))
    .replace(/\$\{EXFACTSJS\}/g, JSON.stringify(pathToFileURL(tree + '/bin/extract-facts.mjs').href))
    .replace(/\$\{XLIM\}/g, String(limit || 200))
    .replace(/\$\{ITEMJSON\}/g, JSON.stringify(items));
  const script = `import vm from 'node:vm';
import fs from 'node:fs';
const N = ${rows}; const TL = ${textLen};
const ELS = [];
for (let i = 0; i < N; i++) ELS.push({
  tagName: 'DIV', nodeType: 1, id: '', className: 'row',
  innerText: 'row ' + (i + 1) + 'x'.repeat(TL), textContent: '',
  attrs: {}, children: [], parentElement: null,
  getAttribute(n) { return this.attrs[n] != null ? String(this.attrs[n]) : null; },
  setAttribute(n, v) { this.attrs[n] = String(v); },
});
const CTX = vm.createContext({ document: { querySelectorAll: () => ELS }, window: {}, CSS: { escape: (s) => s }, location: { href: 'http://x.test/' } });
let __EXTRA__ = {};
const p = {
  async elements() { let i = 0; for (const el of ELS) { i += 1; el.setAttribute('data-pu-id', 'e' + i); } return { elements: [] }; },
  async evaluate(expr) { return vm.runInContext(String(expr), CTX); },
};
${code}
console.log(JSON.stringify({ extra: __EXTRA__, items: JSON.parse(fs.readFileSync(${JSON.stringify(items)}, 'utf8')) }));
`;
  const f = join(dir, 'case.mjs');
  writeFileSync(f, script);
  const r = spawnSync(NODE, [f], { encoding: 'utf8' });
  let got = null;
  try { got = JSON.parse(r.stdout.trim().split('\n').pop()); } catch (e) { /* reported by caller */ }
  return { got, err: (r.stderr || '').trim(), status: r.status };
};

// ---- 1. 350 rows, limit 200 -------------------------------------------------
{
  const r = run(350, 0, 0);
  if (!r.got) { no('350/200:parse', (r.err || 'no output').slice(0, 200)); } else {
    const { extra, items } = r.got;
    check(extra.exFields === 'extract=200 total=350 truncated=1 limit=200', '350/200:fields', extra.exFields);
    check(extra.count === 200, '350/200:count', 'count=' + extra.count);
    check(items.length === 200, '350/200:items', 'len=' + items.length);
    check(items[0].ref === 'e1', '350/200:ref-from-attr', 'ref=' + items[0].ref);
    check(typeof items[0].sel === 'string' && items[0].sel.length > 0, '350/200:sel', items[0].sel);
    check(/150건이 빠졌다/.test(extra.exNote || ''), '350/200:note', (extra.exNote || '').slice(0, 70));
  }
}

// ---- 2. a list that fits ----------------------------------------------------
{
  const r = run(3, 0, 0);
  const extra = (r.got && r.got.extra) || {};
  check(extra.exFields === 'extract=3 total=3', '3/3:fields', extra.exFields || r.err);
  check(!/truncated/.test(extra.exFields || ''), '3/3:no-truncated', 'ok');
}

// ---- 3. a row whose text was trimmed ----------------------------------------
{
  const r = run(2, 260, 0);
  const extra = (r.got && r.got.extra) || {};
  check(/cut=2/.test(extra.exFields || ''), 'cut:text', extra.exFields || r.err);
}

// ---- 4. --limit N ------------------------------------------------------------
{
  const r = run(350, 0, 50);
  const extra = (r.got && r.got.extra) || {};
  check(extra.exFields === 'extract=50 total=350 truncated=1 limit=50', 'limit:50', extra.exFields || r.err);
}

// ---- 5. the CLI refuses a bad --limit before any browser ---------------------
{
  const bad = spawnSync(NODE, [tree + '/bin/extract-facts.mjs', '--limit', '5000'], { encoding: 'utf8' });
  check(bad.status === 2 && /limit_too_large/.test(bad.stderr), 'cli:too-large', 'rc=' + bad.status);
  const nan = spawnSync(NODE, [tree + '/bin/extract-facts.mjs', '--limit', 'abc'], { encoding: 'utf8' });
  check(nan.status === 2 && /limit_not_a_number/.test(nan.stderr), 'cli:not-number', 'rc=' + nan.status);
  const good = spawnSync(NODE, [tree + '/bin/extract-facts.mjs', '--limit', '500'], { encoding: 'utf8' });
  check(good.status === 0 && good.stdout.trim() === '500', 'cli:500', good.stdout.trim());
}

// ---- 6. wiring: one author of the row shape --------------------------------
{
  check(!/slice\(0, 200\)/.test(block), 'wire:no-inline-cap', /slice\(0, 200\)/.test(block) ? 'the block still caps by hand' : 'the module owns it');
  check(/extract-facts\.mjs/.test(block), 'wire:module', 'block imports bin/extract-facts.mjs');
  check(/exFields/.test(shell), 'wire:verdict', 'run.sh prints exFields on the line');
}

console.log('\n' + NP + ' PASS / ' + NF + ' FAIL');
process.exit(NF ? 1 : 0);
