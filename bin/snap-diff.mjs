// snap-diff.mjs — what changed since the last listing of this page (P-63, 2026-12-01).
//
// The gap this answers. The daemon has rendered accessibility-tree diffs since
// 2026-11-27 (`p.snapshot({diff:true})`), and SKILL §3/§7 already tell an agent
// to confirm an action with "the next snapshot (or `p.snapshot({diff:true})`)"
// — but the diff was reachable ONLY from `-f`, the raw-script escape that skips
// the credential guard, the P-09 resend rule and the P-31 path rule. A CLI
// caller confirming a click therefore paid for the whole tree every time, and
// the cheap confirmation the manual recommends was, for that caller, not a
// command at all. agent-browser (vercel-labs, Apache-2.0) ships the same idea as
// a first-class command — `diff snapshot`, documented there as "the primary use
// case for agents verifying that an action had the intended effect" — which is
// the evidence that a peer harness found the confirmation worth a verb.
//
// Division of labour (the same split P-15/P-34/P-46 use):
//   - the daemon renders a snapshot and owns the baseline (which page, which
//     options, which document); the comparing rule is HERE so it can be tested
//     without a browser (tests/snap-diff-cases.mjs);
//   - run.sh asks for the body and prints the facts on the verdict line
//     (`diff=1 baseline=1 added=3 removed=1 changed=2`), plus one sentence when
//     the body is not what the caller asked for.
//
// Rules this file is the only copy of:
//   1. A diff is only between the same page AND the same rendering options. The
//      daemon keys baselines by scope/interactive/compact/depth, so a caller who
//      changes an option does not diff two different renderings of one page.
//   2. A diff is only within the same DOCUMENT. A snapshot after a navigation
//      shares no node identity with the one before it: every line would read as
//      "- old / + new", which says "everything changed" about a page load. When
//      the document identity (Chrome's loaderId) differs, this returns the whole
//      tree and says which sentence applies instead.
//   3. No baseline is not "no changes". The body carries the whole tree and the
//      summary line says so; the verdict line says `baseline=0`.
//   4. The body is capped (DIFF_MAX_LINES) and a cut diff says how much it left
//      out. A truncated change list must not read as the whole change.
//   5. Line order is the current tree's order for added/changed lines, then the
//      removed ones in the order the baseline held them — stable, so two diffs
//      of the same change read the same.
//
// CLI (no browser):
//   node bin/snap-diff.mjs --fields '<summary line>'   the fields for a verdict line
//   node bin/snap-diff.mjs --fields-file <body path>   same, read from a body
//   node bin/snap-diff.mjs --note '<fields>'           one sentence for stderr, or ''
// Exit 0 with an empty answer when the text carries no diff summary (a daemon or
// a `dist/` bundle older than this file): the caller then says `diff_missing=1`
// rather than inventing a diff.
import { readFileSync } from 'node:fs';

export const DIFF_MAX_LINES = 200;

// diffTree(prev, entries, rendered, docId) -> what to print, and what it cost.
//   prev      null | { doc, lines: Map<key, renderedLine> }   the daemon's baseline
//   entries   [{ key, … }]                                    the current tree, in order
//   rendered  [line]                                          the same, rendered
//   docId     Chrome's loaderId for the document being read (null when unknown)
// kind: 'diff' (compare), 'no_baseline' (nothing to compare), 'doc_changed'
// (a baseline exists but belongs to another document).
export function diffTree(prev, entries, rendered, docId) {
  const keys = (Array.isArray(entries) ? entries : []).map((e) => (e && e.key != null ? e.key : ''));
  const lines = Array.isArray(rendered) ? rendered : [];
  const cur = new Map();
  keys.forEach((k, i) => cur.set(k, lines[i]));
  const base = prev && prev.lines instanceof Map ? prev.lines : null;
  if (!base) {
    // No baseline (first diff, a new tab, a restarted daemon, or another option
    // set): the answer is the tree. The body says which, so the caller does not
    // read a full tree as "everything was added".
    return { kind: 'no_baseline', added: 0, removed: 0, changed: 0, total: lines.length,
      lines: lines.slice(), truncated: 0, baselineDoc: '' };
  }
  if (prev.doc && docId && String(prev.doc) !== String(docId)) {
    return { kind: 'doc_changed', added: 0, removed: 0, changed: 0, total: lines.length,
      lines: lines.slice(), truncated: 0, baselineDoc: String(prev.doc) };
  }
  const out = [];
  let added = 0, removed = 0, changed = 0;
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i], line = lines[i];
    if (!base.has(k)) { out.push('+ ' + line); added++; continue; }
    if (base.get(k) !== line) { out.push('~ ' + line); changed++; }
  }
  for (const [k, line] of base) if (!cur.has(k)) { out.push('- ' + line); removed++; }
  const shown = out.slice(0, DIFF_MAX_LINES);
  return { kind: 'diff', added, removed, changed, total: out.length, lines: shown,
    truncated: out.length > DIFF_MAX_LINES ? out.length - DIFF_MAX_LINES : 0, baselineDoc: '' };
}

// diffBody(result) -> the body lines, including the summary line the shell reads.
// The two sentences are the daemon's older wording kept byte for byte (a reader
// or a test that greps them keeps working); only the doc_changed sentence is new.
export function diffBody(result) {
  const r = result || { kind: 'no_baseline', lines: [] };
  const shown = Array.isArray(r.lines) ? r.lines : [];
  if (r.kind === 'no_baseline') {
    return ['snapshot-diff: no baseline yet — full tree below'].concat(shown);
  }
  if (r.kind === 'doc_changed') {
    return ['snapshot-diff: different document — full tree below (baseline was '
      + String(r.baselineDoc || 'unknown').slice(0, 12) + ')'].concat(shown);
  }
  const out = ['snapshot-diff: +' + r.added + ' -' + r.removed + ' ~' + r.changed];
  if (!shown.length) out.push('(no changes)');
  else out.push(...shown);
  if (r.truncated) out.push('... diff truncated (' + r.truncated + ' more lines)');
  return out;
}

const SUMMARY_RE = /^snapshot-diff:\s*\+(\d+)\s+-(\d+)\s+~(\d+)\s*$/;
const TRUNC_RE = /^\.\.\.\s*diff truncated \((\d+) more lines?\)/;

// diffFacts(text) -> the fields for a verdict line, or null when the text holds
// no diff summary at all (an older daemon, a failed call, a body that never got
// one). Text may be one line or a whole body; the LAST summary wins, so a
// retried command reports the attempt whose body is printed.
export function diffFacts(text) {
  const s = String(text == null ? '' : text);
  if (!s) return null;
  let f = null;
  let truncated = 0;
  for (const line of s.split('\n')) {
    const t = line.trim();
    const m = SUMMARY_RE.exec(t);
    if (m) {
      f = { diff: 1, baseline: 1, added: Number(m[1]) || 0, removed: Number(m[2]) || 0,
        changed: Number(m[3]) || 0, truncated: 0 };
      truncated = 0;
      continue;
    }
    if (/^snapshot-diff:\s*no baseline yet/.test(t)) {
      f = { diff: 1, baseline: 0, doc_changed: 0 };
      continue;
    }
    if (/^snapshot-diff:\s*different document/.test(t)) {
      f = { diff: 1, baseline: 0, doc_changed: 1 };
      continue;
    }
    const mt = TRUNC_RE.exec(t);
    if (mt) truncated = Number(mt[1]) || 0;
  }
  if (!f) return null;
  if (f.baseline && truncated > 0) { f.truncated = truncated; }
  return f;
}

// diffFields(facts) -> the verdict-line fragment. Only true facts go on the line:
// a plain diff keeps the shape it has always had, and a full-tree answer says
// why it is one.
export function diffFields(facts) {
  const f = facts || {};
  const out = ['diff=1'];
  out.push('baseline=' + (f.baseline ? 1 : 0));
  if (!f.baseline && f.doc_changed) out.push('doc_changed=1');
  if (f.baseline) {
    out.push('added=' + (Number(f.added) || 0));
    out.push('removed=' + (Number(f.removed) || 0));
    out.push('changed=' + (Number(f.changed) || 0));
    if (Number(f.truncated) > 0) out.push('diff_truncated=' + Number(f.truncated));
  }
  return out.join(' ');
}

// diffNote(fields) -> one sentence for stderr, or '' when the line already says
// everything. The three cases below are the ones a reader can misread:
// a full tree that is not a diff, a cut change list, and "no changes" that is
// about the tree rather than about the action.
export function diffNote(text) {
  const s = String(text == null ? '' : text);
  if (!/diff=1/.test(s)) return '';
  const num = (name) => {
    const m = new RegExp('(?:^| )' + name + '=([0-9]+)').exec(s);
    return m ? Number(m[1]) || 0 : 0;
  };
  if (/baseline=0/.test(s) && /doc_changed=1/.test(s)) {
    return '문서가 바뀌었다 — 기준선은 이전 문서의 것이라 견주지 않았다. 본문은 이 문서의 전체 트리다 '
      + '(다음 확인은 이 문서에서 같은 옵션으로 --diff 를 다시 부르면 된다)';
  }
  if (/baseline=0/.test(s)) {
    return '이 문서의 이전 목록이 없다 (첫 --diff 이거나 --compact·--depth·--scope 가 달랐다) — '
      + '본문은 전체 트리이고, 이번 호출이 다음 --diff 의 기준이 된다';
  }
  if (num('diff_truncated') > 0) {
    return '변경분이 ' + num('diff_truncated') + '줄을 넘어 잘렸다 (앞 ' + DIFF_MAX_LINES
      + '줄만 인쇄) — 전부 보려면 open 으로 전체 목록을 받아라';
  }
  if (num('added') + num('removed') + num('changed') === 0) {
    return '이번 --diff 는 트리에서 변경을 찾지 못했다 — 액션이 아무것도 바꾸지 않았거나, '
      + '바꾼 것이 접근성 트리에 나타나지 않는다 (캔버스·그림·스타일, 스크롤 위치) — 확인은 shot 이나 read 로';
  }
  return '';
}

// ---- CLI ---------------------------------------------------------------------
// Guarded on import.meta.url so the daemon's import of this file runs nothing.
if (process.argv[1] && /snap-diff\.mjs$/.test(process.argv[1])) {
  const argv = process.argv.slice(2);
  const arg = (name) => {
    const i = argv.indexOf(name);
    return i >= 0 ? (argv[i + 1] === undefined ? '' : argv[i + 1]) : null;
  };
  const fFile = arg('--fields-file');
  const fLine = arg('--fields');
  const note = arg('--note');
  let text = '';
  if (fFile !== null) {
    try { text = readFileSync(fFile, 'utf8'); } catch (e) { text = ''; }
  } else if (fLine !== null) {
    text = fLine;
  }
  if (note !== null) {
    process.stdout.write(diffNote(note));
  } else if (fFile !== null || fLine !== null) {
    const f = diffFacts(text);
    process.stdout.write(f ? diffFields(f) : '');
  }
  process.stdout.write('\n');
}
