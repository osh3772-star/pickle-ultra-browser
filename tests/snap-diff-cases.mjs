// snap-diff-cases.mjs — what a snapshot diff is allowed to say (P-63, 2026-12-01).
//
//   node tests/snap-diff-cases.mjs <tree>
//
// What is proven, without a browser:
//   1. the comparing rule (bin/snap-diff.mjs): added / changed / removed lines,
//      their order, and that unchanged lines are not printed;
//   2. a comparison is only between the same document: a baseline from another
//      loaderId returns the whole tree with a sentence saying so, instead of
//      every line reading as "- old / + new";
//   3. no baseline is not "no changes": the body is the tree and says which case
//      it is, and "no changes" has its own line;
//   4. the cap: a change list past DIFF_MAX_LINES is cut and says how much it left
//      out (a truncated list must not read as the whole change);
//   5. the fields on the verdict line: `diff=1 baseline=` always, the counts only
//      when there was something to compare, `doc_changed=1` for the other
//      document, and no field at all for text that carries no diff summary;
//   6. the sentence for a reader is one line, names the case, and is EMPTY for an
//      ordinary diff (a warning on every command teaches a reader to ignore it);
//   7. the agreement rule: every body this module renders parses back to the same
//      numbers — one source, not two;
//   8. the wiring in the daemon: it imports this module's rule, stores the
//      document identity with the baseline, and keeps no second copy of the
//      comparing code or of the two sentences.
import { readFileSync } from 'node:fs';
import { diffTree, diffBody, diffFacts, diffFields, diffNote, DIFF_MAX_LINES } from '../bin/snap-diff.mjs';

const tree = process.argv[2] || '.';
const daemonSrc = readFileSync(tree + '/bin/cdp-daemon.mjs', 'utf8');

let NP = 0; let NF = 0;
const ok = (name, detail) => { NP++; console.log('PASS  ' + name.padEnd(30) + ' ' + (detail || '')); };
const no = (name, detail) => { NF++; console.log('FAIL  ' + name.padEnd(30) + ' ' + (detail || '')); };
const check = (cond, name, detail) => (cond ? ok(name, detail) : no(name, detail));
const eq = (got, want, name) => check(got === want, name, got === want ? '' : 'got=' + JSON.stringify(got) + ' want=' + JSON.stringify(want));

// A tree is a list of {key, line}: the daemon's entries and rendered lines.
const treeOf = (pairs) => ({ entries: pairs.map(([key]) => ({ key })), rendered: pairs.map(([, line]) => line) });
const baselineOf = (pairs, doc = 'L1') => ({ doc, lines: new Map(pairs) });

// ---- 1. the comparing rule ------------------------------------------------
{
  const before = baselineOf([['a', 'heading "Cart"'], ['b', 'link "Add"'], ['c', 'button "Buy"']]);
  const now = treeOf([['a', 'heading "Cart"'], ['c', 'button "Buy" [disabled]'], ['d', 'button "Saved"']]);
  const r = diffTree(before, now.entries, now.rendered, 'L1');
  eq(r.kind, 'diff', 'rule:same-doc-kind');
  eq(r.added, 1, 'rule:added');
  eq(r.changed, 1, 'rule:changed');
  eq(r.removed, 1, 'rule:removed');
  eq(r.total, 3, 'rule:total');
  // Current-tree order for +/~ (the line that moved first in the tree is printed
  // first), then the removed lines in baseline order.
  eq(r.lines[0], '~ button "Buy" [disabled]', 'rule:changed-in-tree-order');
  eq(r.lines[1], '+ button "Saved"', 'rule:added-after-in-tree-order');
  eq(r.lines[2], '- link "Add"', 'rule:removed-last');
  check(!r.lines.some((l) => l.indexOf('heading') >= 0), 'rule:unchanged-not-printed', 'unchanged line stayed out');
  // Two runs of the same change read identically.
  const again = diffTree(before, now.entries, now.rendered, 'L1');
  eq(JSON.stringify(again.lines), JSON.stringify(r.lines), 'rule:stable-order');
}

// ---- 2. a comparison is only within one document --------------------------
{
  const before = baselineOf([['a', 'heading "Cart"']], 'L-old');
  const now = treeOf([['x', 'heading "Other"'], ['y', 'button "Go"']]);
  const r = diffTree(before, now.entries, now.rendered, 'L-new');
  eq(r.kind, 'doc_changed', 'doc:kind');
  eq(r.lines.length, 2, 'doc:full-tree-returned');
  eq(r.added + r.removed + r.changed, 0, 'doc:no-counts');
  const body = diffBody(r);
  check(/^snapshot-diff: different document — full tree below/.test(body[0]), 'doc:body-says-so', body[0]);
  check(body[0].indexOf('L-old') >= 0, 'doc:names-the-baseline-document', body[0]);
  eq(body.slice(1).join('\n'), 'heading "Other"\nbutton "Go"', 'doc:body-is-the-tree');
  // Same document id → compares (the ordinary case is not affected).
  eq(diffTree(before, now.entries, now.rendered, 'L-old').kind, 'diff', 'doc:same-id-compares');
  // A baseline or a reading without an id cannot tell documents apart: compare
  // rather than claim a change of document that was never measured.
  eq(diffTree({ doc: null, lines: new Map() }, now.entries, now.rendered, 'L-new').kind, 'diff', 'doc:unknown-id-compares');
  eq(diffTree(before, now.entries, now.rendered, null).kind, 'diff', 'doc:no-current-id-compares');
}

// ---- 3. no baseline is not "no changes" -----------------------------------
{
  const now = treeOf([['a', 'heading "Cart"']]);
  const r = diffTree(null, now.entries, now.rendered, 'L1');
  eq(r.kind, 'no_baseline', 'nobase:kind');
  const body = diffBody(r);
  eq(body[0], 'snapshot-diff: no baseline yet — full tree below', 'nobase:body-first-line-unchanged-wording');
  eq(body.slice(1).join('\n'), 'heading "Cart"', 'nobase:tree-below');
  // A stored baseline that is not the shape this module writes (an older daemon,
  // a hand-made object) is treated as no baseline, never as an empty one.
  eq(diffTree({ doc: 'L1', lines: null }, now.entries, now.rendered, 'L1').kind, 'no_baseline', 'nobase:bad-shape');
  // No changes has its own line rather than an empty body.
  const same = baselineOf([['a', 'heading "Cart"']]);
  const body2 = diffBody(diffTree(same, now.entries, now.rendered, 'L1'));
  eq(body2[0], 'snapshot-diff: +0 -0 ~0', 'nobase:no-change-summary');
  eq(body2[1], '(no changes)', 'nobase:no-change-line');
  eq(body2.length, 2, 'nobase:no-change-body-length');
}

// ---- 4. the cap -----------------------------------------------------------
{
  const before = baselineOf([]);
  const pairs = [];
  for (let i = 0; i < DIFF_MAX_LINES + 5; i++) pairs.push(['k' + i, 'link "row ' + i + '"']);
  const now = treeOf(pairs);
  const r = diffTree(before, now.entries, now.rendered, 'L1');
  eq(r.lines.length, DIFF_MAX_LINES, 'cap:printed');
  eq(r.truncated, 5, 'cap:left-out');
  const body = diffBody(r);
  eq(body[body.length - 1], '... diff truncated (5 more lines)', 'cap:last-line');
  eq(body[0], 'snapshot-diff: +' + (DIFF_MAX_LINES + 5) + ' -0 ~0', 'cap:summary-counts-everything');
  // Exactly at the cap: nothing is claimed to be missing.
  const exact = treeOf(pairs.slice(0, DIFF_MAX_LINES));
  eq(diffTree(before, exact.entries, exact.rendered, 'L1').truncated, 0, 'cap:exact-not-truncated');
}

// ---- 5. the fields on the verdict line ------------------------------------
{
  const f = diffFacts('snapshot-diff: +3 -1 ~2');
  eq(diffFields(f), 'diff=1 baseline=1 added=3 removed=1 changed=2', 'fields:diff');
  eq(diffFields(diffFacts('snapshot-diff: no baseline yet — full tree below')), 'diff=1 baseline=0', 'fields:no-baseline');
  eq(diffFields(diffFacts('snapshot-diff: different document — full tree below (baseline was L1)')),
    'diff=1 baseline=0 doc_changed=1', 'fields:doc-changed');
  eq(diffFields(diffFacts('title: x\nsnapshot-diff: +0 -0 ~0\n(no changes)')), 'diff=1 baseline=1 added=0 removed=0 changed=0', 'fields:no-changes');
  eq(diffFields(diffFacts('snapshot-diff: +1 -0 ~0\n+ a\n... diff truncated (7 more lines)')),
    'diff=1 baseline=1 added=1 removed=0 changed=0 diff_truncated=7', 'fields:truncated');
  // Text with no summary is nothing to report — not a zero.
  eq(diffFacts(''), null, 'fields:empty');
  eq(diffFacts('title: x\nurl: y\nbutton "Go"'), null, 'fields:no-summary');
  eq(diffFacts('snapshot-diff: something else entirely'), null, 'fields:unknown-sentence');
  // A retried command prints one body: the LAST summary is the one the line says.
  eq(diffFields(diffFacts('snapshot-diff: +9 -9 ~9\nx\nsnapshot-diff: +1 -0 ~0\ny')),
    'diff=1 baseline=1 added=1 removed=0 changed=0', 'fields:last-summary-wins');
  // The summary is matched with the spacing the daemon writes (and only that).
  eq(diffFacts('  snapshot-diff:  +2 -0 ~1  ') !== null, true, 'fields:tolerates-space-around');
  eq(diffFacts('snapshot-diff: +a -b ~c'), null, 'fields:not-numbers');
}

// ---- 6. the sentence -----------------------------------------------------
{
  eq(diffNote('diff=1 baseline=1 added=3 removed=1 changed=2'), '', 'note:ordinary-diff-is-quiet');
  const nb = diffNote('diff=1 baseline=0');
  check(/이전 목록이 없다/.test(nb) && !/\n/.test(nb), 'note:no-baseline-says-why', nb);
  const dc = diffNote('diff=1 baseline=0 doc_changed=1');
  check(/문서가 바뀌었다/.test(dc) && !/\n/.test(dc), 'note:doc-changed', dc);
  const tr = diffNote('diff=1 baseline=1 added=0 removed=0 changed=0 diff_truncated=7');
  check(tr.indexOf('7') >= 0 && tr.indexOf(String(DIFF_MAX_LINES)) >= 0 && !/\n/.test(tr), 'note:truncated', tr);
  const nc = diffNote('diff=1 baseline=1 added=0 removed=0 changed=0');
  check(/찾지 못했다/.test(nc) && !/\n/.test(nc), 'note:no-changes', nc);
  eq(diffNote(''), '', 'note:empty');
  eq(diffNote('diff=1 baseline=1 added=2 removed=0 changed=0') === '', true, 'note:added-only-is-quiet');
}

// ---- 7. the body and the line cannot disagree -----------------------------
{
  const cases = [
    [null, treeOf([['a', 'heading "A"'], ['b', 'button "B"']]), 'L1'],
    [baselineOf([['a', 'heading "A"']]), treeOf([['a', 'heading "A"'], ['b', 'button "B"']]), 'L1'],
    [baselineOf([['a', 'heading "A"']], 'old'), treeOf([['z', 'button "Z"']]), 'new'],
    [baselineOf([['a', 'heading "A"']]), treeOf([['a', 'heading "A"']]), 'L1'],
  ];
  let bad = '';
  for (const [prev, now, doc] of cases) {
    const r = diffTree(prev, now.entries, now.rendered, doc);
    const f = diffFacts(diffBody(r).join('\n'));
    if (!f) { bad = 'no facts for ' + r.kind; break; }
    if (r.kind === 'diff' && (f.added !== r.added || f.removed !== r.removed || f.changed !== r.changed)) {
      bad = 'counts disagree for ' + r.kind; break;
    }
    if (r.kind !== 'diff' && f.baseline !== 0) { bad = 'baseline claimed for ' + r.kind; break; }
    if (diffNote(diffFields(f)) === undefined) { bad = 'note undefined for ' + r.kind; break; }
  }
  check(bad === '', 'agree:body-and-line', bad || '4 bodies parse back to their own numbers');
}

// ---- 8. the wiring -------------------------------------------------------
{
  check(/import \{[^}]*diffTree[^}]*\} from '\.\/snap-diff\.mjs'/.test(daemonSrc), 'wire:daemon-imports-rule',
    'cdp-daemon imports diffTree from ./snap-diff.mjs');
  check(/_diffSnapshot\(entries, rendered, header, scopeKey = '', docId = null\)/.test(daemonSrc), 'wire:diff-gets-doc',
    'the diff call carries the document identity');
  check(/doc: docId, lines: new Map/.test(daemonSrc), 'wire:baseline-stores-doc',
    'the baseline stores {doc, lines}');
  check(/docId = \(ds && ds\.loaderId\)/.test(daemonSrc), 'wire:loaderId-read',
    'the document id is Chrome\'s loaderId');
  // No second copy of the comparing rule or of the two sentences in the daemon:
  // the shell, the daemon and the cases all read the one module.
  check(daemonSrc.indexOf("'no baseline yet") < 0, 'wire:no-second-sentence', 'the old literal lives only in the module');
  check(!/\+\s*' '\s*\+\s*line.*added\+\+/.test(daemonSrc), 'wire:no-second-rule', 'no inline "+ line" loop left in the daemon');
}

console.log(NP + ' PASS / ' + NF + ' FAIL');
process.exit(NF ? 1 : 0);
