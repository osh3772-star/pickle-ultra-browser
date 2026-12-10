// type-value-port-cases.mjs — P-48 in THIS tree: the `type` block run.sh builds,
// driven end to end with a fake field, no browser.
//
//   node tests/type-value-port-cases.mjs <tree>
//
// What is proven:
//   1. the real `type)` ACTIONJS (read out of bin/run.sh) reports the value the
//      page holds, its true length, what was sent, and whether the print was cut;
//   2. a page that clamps with maxlength says value_short=1 (the page did it);
//   3. a value longer than 80 units is printed 80 units and says value_cut=1;
//   4. Korean 40 chars is neither cut nor short (UTF-16 policy, not a byte one);
//   5. a cut never ends inside a surrogate pair (79 units, not 80 with a half);
//   6. a password field is still refused before any value is read;
//   7. P-51 (na9 16차): the same block asks bin/type-field.mjs first, so a
//      disabled field is refused (`notEditable`/`notEditableWhy`) and no value
//      is read at all.
import { readFileSync, writeFileSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { spawnSync } from 'node:child_process';

const tree = process.argv[2] || '.';
const NODE = process.execPath;
const shell = readFileSync(tree + '/bin/run.sh', 'utf8');

let NP = 0; let NF = 0;
const ok = (n, d) => { NP++; console.log('PASS  ' + n.padEnd(26) + ' ' + (d || '')); };
const no = (n, d) => { NF++; console.log('FAIL  ' + n.padEnd(26) + ' ' + (d || '')); };
const check = (c, n, d) => (c ? ok(n, d) : no(n, d));

const m = /^      type\)\n([\s\S]*?)^JSEOF$/m.exec(shell);
if (!m) { no('type:block', 'type) … JSEOF not found in bin/run.sh'); process.exit(1); }
ok('type:block', 'found in bin/run.sh');
const block = m[1];
const body = block.slice(block.indexOf('cat <<JSEOF') + 'cat <<JSEOF'.length);
const pageScript = spawnSync(NODE, [tree + '/bin/value-facts.mjs', '--js'], { encoding: 'utf8' }).stdout.trim();

const run = (kind, maxlength, sent, extraField) => {
  const dir = mkdtempSync(join(tmpdir(), 'vtest-'));
  const code = body
    .replace(/\$\{REFJSON\}/g, JSON.stringify('#f'))
    .replace(/\$\{TEXTJSON\}/g, JSON.stringify(sent))
    .replace(/\$\{VALUEJS\}/g, pageScript)
    .replace(/\$\{TFJS\}/g, JSON.stringify(pathToFileURL(tree + '/bin/type-field.mjs').href));
  const script = `import vm from 'node:vm';
const FIELD = { tagName: 'INPUT', type: '${kind}', value: '', maxlength: ${maxlength}${extraField ? ', ' + extraField : ''},
  getAttribute(n) { return n === 'autocomplete' ? null : null; },
  getAttributeNames() { return []; },
  scrollIntoView() {},
};
const document = { querySelector: () => FIELD };
globalThis.document = document;
const CTX = vm.createContext({ document, window: {}, location: { href: 'http://x.test/' } });
let __EXTRA__ = {};
let __MISSING__ = null;
const p = {
  async elements() { return { elements: [] }; },
  async evaluate(expr, arg) {
    if (typeof expr === 'function') return expr(arg);           // the daemon serialises and calls it
    return vm.runInContext(String(expr), CTX);                   // a string expression
  },
  async type() { const s = String(${JSON.stringify(sent)}); FIELD.value = ${maxlength} > 0 ? s.slice(0, ${maxlength}) : s; return { chars: s.length }; },
};
${code}
console.log(JSON.stringify({ extra: __EXTRA__, missing: __MISSING__ }));
`;
  const f = join(dir, 'case.mjs');
  writeFileSync(f, script);
  const r = spawnSync(NODE, [f], { encoding: 'utf8' });
  let got = null;
  try { got = JSON.parse(r.stdout.trim().split('\n').pop()); } catch (e) { /* caller reports */ }
  return { got, err: (r.stderr || '').trim() };
};

// ---- 1. maxlength clamp -----------------------------------------------------
{
  const r = run('text', 5, 'abcdefghij');
  const e = (r.got && r.got.extra) || {};
  check(e.value === 'abcde', 'clamp:value', JSON.stringify(e.value) || r.err);
  check(e.valueLen === 5, 'clamp:value_len', 'valueLen=' + e.valueLen);
  check(e.typedLen === 10, 'clamp:typed_len', 'typedLen=' + e.typedLen);
  check(e.valueShort === 1, 'clamp:short', 'valueShort=' + e.valueShort);
  check(e.valueCut === undefined, 'clamp:no-cut', 'ok');
}

// ---- 2. a long value, no clamp ---------------------------------------------
{
  const r = run('text', 0, 'A'.repeat(120));
  const e = (r.got && r.got.extra) || {};
  check(e.valueLen === 120, 'long:value_len', 'valueLen=' + e.valueLen);
  check(e.valueCut === 1, 'long:cut', 'valueCut=' + e.valueCut);
  check(typeof e.value === 'string' && e.value.length === 80, 'long:printed-80', 'len=' + (e.value || '').length);
  check(e.valueShort === undefined, 'long:no-short', 'ok');
}

// ---- 3. Korean 40 chars ------------------------------------------------------
{
  const r = run('text', 0, '가'.repeat(40));
  const e = (r.got && r.got.extra) || {};
  check(e.valueLen === 40 && e.typedLen === 40, 'ko:len', 'len=' + e.valueLen + ' typed=' + e.typedLen);
  check(e.valueCut === undefined && e.valueShort === undefined, 'ko:no-flags', 'ok');
}

// ---- 4. astral: a cut must not split a pair ----------------------------------
{
  const sent = 'a' + '😀'.repeat(41);      // 83 UTF-16 units
  const r = run('text', 0, sent);
  const e = (r.got && r.got.extra) || {};
  const lone = /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?:^|[^\uD800-\uDBFF])[\uDC00-\uDFFF]/;
  check(e.valueLen === 83, 'astral:value_len', 'valueLen=' + e.valueLen);
  check(typeof e.value === 'string' && e.value.length === 79, 'astral:printed-79', 'len=' + (e.value || '').length);
  check(!lone.test(e.value || ''), 'astral:no-lone-half', 'ok');
}

// ---- 5. a password field is refused before a value is read ------------------
{
  const r = run('password', 0, 'hunter2');
  const e = (r.got && r.got.extra) || {};
  check(e.refused === 'password_field', 'password:refused', String(e.refused));
  check(e.value === undefined, 'password:no-value', 'ok');
}

// ---- 6. P-51: a field that cannot take text is refused before any value ------
{
  const r = run('text', 0, 'nope', 'disabled: true');
  const e = (r.got && r.got.extra) || {};
  check(e.notEditable === 'input:disabled', 'disabled:token', String(e.notEditable) + ' ' + (r.err || ''));
  check(e.notEditableWhy === 'disabled', 'disabled:why', String(e.notEditableWhy));
  check(typeof e.notEditableNote === 'string' && e.notEditableNote.length > 0, 'disabled:note', 'the sentence is the module\'s');
  check(e.value === undefined && e.valueLen === undefined, 'disabled:no-value', 'nothing was read');
}
{
  const r = run('checkbox', 0, 'nope');
  const e = (r.got && r.got.extra) || {};
  check(e.notEditable === 'input:checkbox' && e.notEditableWhy === 'not_a_text_field', 'checkbox:token', String(e.notEditable));
}

// ---- 7. the value the page answers with cannot leave its own line (P-174) ----
// The `type)` line is the whole answer for the command, so a value that carries a
// newline, a quote or a field name may not split it or end at its first quote.
// Measured in this tree 2026-12-10: `value="Hello` / `World"` was two lines.
{
  const sent = 'Hello\nWorld';
  const r = run('text', 0, sent);
  const e = (r.got && r.got.extra) || {};
  check(e.value === 'Hello World', 'hostile:newline', JSON.stringify(e.value) || r.err);
  check(typeof e.value === 'string' && e.value.indexOf('\n') < 0, 'hostile:one-line', 'no newline in the print');
  check(e.valueLen === 11, 'hostile:value_len', 'valueLen=' + e.valueLen);
}
{
  const sent = 'Say "hi" now';
  const r = run('text', 0, sent);
  const e = (r.got && r.got.extra) || {};
  check(e.value === 'Say \\"hi\\" now', 'hostile:quote', JSON.stringify(e.value) || r.err);
  check(e.valueLen === 12, 'hostile:quote-len', 'valueLen=' + e.valueLen);
}
{
  // A page that rewrites its own field to state this module's fields gets its
  // words printed as one escaped value, not as measurements.
  const sent = 'x" disabled=1 value_len=99';
  const r = run('text', 0, sent);
  const e = (r.got && r.got.extra) || {};
  check(e.value === 'x\\" disabled=1 value_len=99', 'hostile:fields-stay-words', JSON.stringify(e.value) || r.err);
  check(e.valueLen === 26 && e.typedLen === 26, 'hostile:fields-len', 'len=' + e.valueLen + ' typed=' + e.typedLen);
}

// ---- 7b. wiring --------------------------------------------------------------
{
  check(!/slice\(0, 80\)/.test(block), 'wire:no-inline-slice', /slice\(0, 80\)/.test(block) ? 'still cuts by hand' : 'the module owns the cap');
  check(/\$\{VALUEJS\}/.test(block), 'wire:injected', 'block takes the page binding from the module');
  check(/type_value_fields/.test(shell), 'wire:fields', 'run.sh prints value_len=…');
  check(/value-facts\.mjs" --meta/.test(shell), 'wire:note', 'run.sh asks the module for the sentence');
  check(/\$\{TFJS\}/.test(block) && /type-field\.mjs/.test(shell), 'wire:editable', 'the block imports bin/type-field.mjs (P-51)');
  check(/not_editable=\$NOTEDIT/.test(shell), 'wire:verdict', 'the refusal lands on the verdict line');
}

console.log('\n' + NP + ' PASS / ' + NF + ' FAIL');
process.exit(NF ? 1 : 0);
