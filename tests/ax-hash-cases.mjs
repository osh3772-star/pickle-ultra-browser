// ax-hash-cases.mjs — P-19 page-fingerprint rules, tested without a browser.
//
//   node tests/ax-hash-cases.mjs <tree>
//
// What is proven:
//   1. the page fingerprint (bin/ax-hash.mjs) is about the PAGE, not about this
//      call: refs, scope paths and a11y state tokens change nothing; a renamed
//      or inserted node changes it; the snapshot's own title:/url: header lines
//      are NOT part of it (a parameterized plan changes both);
//   2. the hash is taken over the REAL line format: the daemon's own
//      _renderSnapLine() renders the entries, twice with different refs, and the
//      two fingerprints are equal — no re-implementation of the format here;
//   3. the gate table (match / changed / absent / malformed / version / none)
//      is one function, and only --require-fingerprint refuses;
//   4. plan-replay wires that same function (no second copy of the rule).
//
// The Chrome half (a live replay against a changed page) is
// tests/test-fingerprint-live.sh — not run here.
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import * as ax from '../bin/ax-hash.mjs';

const tree = process.argv[2] || '.';
const daemonSrc = readFileSync(tree + '/bin/cdp-daemon.mjs', 'utf8');
const runSrc = readFileSync(tree + '/bin/run.sh', 'utf8');
const replaySrc = readFileSync(tree + '/bin/plan-replay.mjs', 'utf8');

let NP = 0; let NF = 0;
const ok = (name, detail) => { NP++; console.log('PASS  ' + name.padEnd(34) + ' ' + (detail || '')); };
const no = (name, detail) => { NF++; console.log('FAIL  ' + name.padEnd(34) + ' ' + (detail || '')); };
const check = (cond, name, detail) => (cond ? ok(name, detail) : no(name, detail));

// ---- 1. the real line format -----------------------------------------------
// Extracted from bin/cdp-daemon.mjs so the test hashes what the daemon prints.
const grabBody = (re, what) => {
  const m = re.exec(daemonSrc);
  if (!m) { no('extract:' + what, 'not found in bin/cdp-daemon.mjs'); return null; }
  return m[1];
};
const renderBody = grabBody(/  _renderSnapLine\(e\) \{\n([\s\S]*?)\n  \}\n/, '_renderSnapLine');
let render = null;
if (renderBody) {
  try { render = new Function('e', renderBody); } catch (e) { no('render:parse', e.message); }
}
const entry = (depth, role, name, extra) => Object.assign({ depth, role, name, states: [] }, extra || {});
if (render) {
  const page1 = [
    entry(0, 'generic', ''),
    entry(1, 'heading', 'Buy now'),
    entry(1, 'button', 'Buy now', { backendId: 12 }),
    entry(2, 'textbox', 'Search', { backendId: 13, states: ['focused'] }),
    entry(1, 'Iframe', 'Ad frame', { scope: 'iframe#ad>>body' }),
  ];
  // Same page, another call: refs renumbered, a11y state moved, scope rewritten.
  const page2 = [
    entry(0, 'generic', ''),
    entry(1, 'heading', 'Buy now'),
    entry(1, 'button', 'Buy now', { backendId: 91 }),
    entry(2, 'textbox', 'Search', { backendId: 92, states: [] }),
    entry(1, 'Iframe', 'Ad frame', { scope: 'iframe#ad2>>body' }),
  ];
  const text = (entries, title) => ['title: ' + title, 'url: https://shop.example/x?q=' + title,
    ...entries.map((e) => render(e))].join('\n');
  const t1 = text(page1, 'Shop 1');
  const t2 = text(page2, 'Shop 2');
  check(ax.fingerprint(t1) === ax.fingerprint(t2), 'fp:refs-and-states-out',
    ax.fingerprint(t1) + ' == ' + ax.fingerprint(t2));
  check(/^ax:1:[0-9a-f]{16}$/.test(ax.fingerprint(t1)), 'fp:shape', ax.fingerprint(t1));

  // A renamed control on the same page moves it.
  const changed = page2.map((e) => (e.role === 'button' ? entry(1, 'button', 'Sold out', { backendId: 91 }) : e));
  check(ax.fingerprint(text(changed, 'Shop 2')) !== ax.fingerprint(t2), 'fp:name-change',
    ax.fingerprint(ax.fingerprint(text(changed, 'Shop 2')) || ''));

  // A node added at the end changes the count even when the prefix is the same.
  const grown = [...page2, entry(1, 'link', 'Careers', { backendId: 93 })];
  check(ax.fingerprint(text(grown, 'Shop 2')) !== ax.fingerprint(t2), 'fp:node-added', 'count is hashed');

  // Depth is structure: the same two nodes nested differently are not the same page.
  const flat = [entry(0, 'list', ''), entry(1, 'listitem', 'A'), entry(1, 'listitem', 'B')];
  const nested = [entry(0, 'list', ''), entry(1, 'listitem', 'A'), entry(2, 'listitem', 'B')];
  check(ax.fingerprint(text(flat, 'L')) !== ax.fingerprint(text(nested, 'L')), 'fp:depth-is-structure', '1 vs 2');

  // Whitespace and escapes are the same label.
  check(ax.fingerprint(text([entry(0, 'button', '  Buy\n   now ')], 'x')) ===
    ax.fingerprint(text([entry(0, 'button', 'Buy now')], 'x')), 'fp:label-collapsed', 'whitespace');

  // A long paragraph cannot dominate: names are capped at 60 chars.
  const long = ax.snapshotNodes(text([entry(0, 'paragraph', 'x'.repeat(200))], 'x'));
  check(long.nodes[0].name.length === ax.NAME_MAX, 'fp:name-cap', 'len=' + long.nodes[0].name.length);

  // An empty tree has no fingerprint (no page is not a page with nothing on it).
  check(ax.fingerprint('title: empty\nurl: about:blank') === null, 'fp:empty-is-null', 'null');
  check(ax.snapshotNodes('').nodes.length === 0 && ax.snapshotNodes('').unparsed === 0, 'fp:empty-nodes', '0');
  // A line the parser does not know still counts (never silently dropped).
  const odd = ax.snapshotNodes('  generic\n  %%weird line%% [ref=4]');
  check(odd.nodes.length === 2 && odd.unparsed === 1, 'fp:unparsed-counted', JSON.stringify(odd.unparsed));
}

// ---- 2. the gate table -----------------------------------------------------
const A = ax.fingerprint('button "Buy"');
const B = ax.fingerprint('button "Sold out"');
const g = (exp, act, req) => ax.gate(exp, act, { require: req });
check(g(A, A, false).status === 'match' && g(A, A, false).ok, 'gate:match', 'match');
check(g(A, B, false).status === 'changed' && g(A, B, false).ok === true && !g(A, B, false).failure,
  'gate:changed-warns', 'ok without --require-fingerprint');
check(g(A, B, true).status === 'changed' && g(A, B, true).ok === false && g(A, B, true).failure === 'fingerprint_changed',
  'gate:changed-refuses', 'fingerprint_changed with --require-fingerprint');
check(g(undefined, A, false).status === 'absent' && g(undefined, A, false).ok, 'gate:absent-warns', 'no expected');
check(g(undefined, A, true).failure === 'fingerprint_missing', 'gate:absent-refuses', 'fingerprint_missing');
check(g('', A, false).status === 'absent' && g('', A, false).reason === 'missing', 'gate:empty-is-missing', 'reason=missing');
check(g('ax:1:nothex', A, false).reason === 'malformed' && g('ax:1:nothex', A, false).ok,
  'gate:malformed-warns', 'reason=malformed');
check(g('ax:1:nothex', A, true).failure === 'fingerprint_malformed', 'gate:malformed-refuses', 'fingerprint_malformed');
const other = A.replace(/^ax:\d+:/, 'ax:9:');
check(g(other, A, true).status === 'version' && g(other, A, true).failure === 'fingerprint_version',
  'gate:version-is-not-changed', 'version mismatch named');
check(g(A, null, false).status === 'none' && g(A, null, false).ok, 'gate:no-capture', 'nothing captured');
check(ax.parseFingerprint('ax:1:0123456789abcdef').hex === '0123456789abcdef', 'parse:hex', 'ok');
check(ax.parseFingerprint('0123456789abcdef') === null, 'parse:bare-hex-refused', 'null');

// ---- 3. the wiring (no second copy of the rule) -----------------------------
// The fingerprint must be captured and gated by plan-replay itself, from the
// snapshot of the anchor page, and the gate is the only thing that refuses.
check(/import \{[^}]*fingerprintOf as axFingerprintOf[^}]*gate as axGate[^}]*parseFingerprint[^}]*\} from '\.\/ax-hash\.mjs'/.test(replaySrc),
  'wire:replay-import', 'plan-replay imports ax-hash.mjs');
check(/axFingerprintOf\(snap\)/.test(replaySrc) && /axGate\(plan\.page_fingerprint/.test(replaySrc),
  'wire:replay-gate', 'fingerprint captured and gated');
check(/--require-fingerprint/.test(replaySrc) && /opt\.requireFingerprint = true/.test(replaySrc),
  'wire:replay-flag', '--require-fingerprint parsed');
check(/fingerprint_malformed/.test(replaySrc) && /fingerprint_missing/.test(replaySrc),
  'wire:replay-refusals', 'malformed / missing refused before Chrome');

// The daemon prints the folded text after the bracket group (`paragraph: text`)
// so the fingerprint's parser sees the same line format snaptrim does.
check(/if \(typeof e\.text === 'string' && e\.text !== ''\) line \+= ': ' \+ esc\(e\.text\)/.test(daemonSrc),
  'wire:daemon-folded-line', 'folded text rendered after the bracket');

console.log('test-ax-hash: PASS=' + NP + ' FAIL=' + NF);
process.exit(NF ? 1 : 0);
