// snapfold.mjs — snapshot line compaction (P-08).
//
// Two rules, both borrowed from the ARIA snapshot work in
// microsoft/playwright (packages/injected/src/ariaSnapshot.ts, Apache-2.0 —
// rules only, no code copied) and from Steel Browser's COMMANDS.md snapshot
// format (`textbox "Name" [ref=e2]: Jun`):
//
//   1. fold: a node whose only child is a text leaf gets that text on its own
//      line as `: text`, and the child line disappears.
//   2. depth: keep nodes down to N and drop deeper ones, saying how many went.
//
// They live here, not inline in cdp-daemon.mjs, because they are the part that
// can be wrong in interesting ways (which lines may fold, what a ref is worth)
// and this way tests/test-snapfold.sh checks them without a browser.
//
// What is deliberately NOT folded (each was a way to lose information):
//   * a node that already has a name — the text would appear twice on one line
//     and the line stops being a name ("button "Save": Save");
//   * a text longer than maxTextLen — a paragraph glued onto a link line cannot
//     be scanned or diffed any more;
//   * a text leaf that carries states, a scope path or a shadow marker — those
//     are how a caller reaches an element inside a frame or shadow root, and the
//     parent line has no room for them;
//   * a node with two or more children (nothing to fold onto one line).
//
// A folded text node's [ref] disappears with its line. Refs are backend node
// ids, so a ref a caller already holds still works; the snapshot simply stops
// advertising a target nobody clicks.

export const DEFAULT_MAX_TEXT_LEN = 200;

// foldEntries(entries, opts) -> { entries, folded }
// `entries` is the daemon's flat list of {depth, role, name, backendId, key,
// states[], scope?, shadow?}. It is not modified.
export function foldEntries(entries, opts = {}) {
  const list = Array.isArray(entries) ? entries : [];
  const maxLen = Math.max(1, Number(opts.maxTextLen == null ? DEFAULT_MAX_TEXT_LEN : opts.maxTextLen));
  const out = [];
  let folded = 0;
  for (let i = 0; i < list.length; i++) {
    const e = { ...list[i] };
    // Span of this entry's descendants: everything after it that is deeper.
    let end = i + 1;
    while (end < list.length && list[end].depth > e.depth) end++;
    const span = list.slice(i + 1, end);
    const only = span.length === 1 ? span[0] : null;
    const foldable = !!only
      && only.depth === e.depth + 1
      && only.role === 'StaticText'
      && !e.name
      && !e.text
      && typeof only.name === 'string'
      && only.name.trim() !== ''
      && only.name.length <= maxLen
      && (!only.states || only.states.length === 0)
      && !only.scope && !only.shadow && !only.closedShadow;
    if (!foldable) { out.push(e); continue; }
    e.text = only.name;
    out.push(e);
    folded++;
    i = end - 1; // skip the folded leaf and (there are none) its descendants
  }
  return { entries: out, folded };
}

// limitDepth(entries, maxDepth) -> { entries, dropped, limited }
// Nodes at exactly maxDepth keep their line; only their children are dropped
// (the Playwright rule: stopping at the cut, not before it).
export function limitDepth(entries, maxDepth) {
  const list = Array.isArray(entries) ? entries : [];
  const n = Math.max(0, Math.floor(Number(maxDepth)));
  if (!Number.isFinite(n) || n < 0) return { entries: list, dropped: 0, limited: false };
  const kept = list.filter((e) => e.depth <= n);
  const dropped = list.length - kept.length;
  return { entries: kept, dropped, limited: dropped > 0 };
}

// summary(stats) -> the one-line header note the snapshot prints, so a caller
// reading the snapshot knows it is looking at a compacted tree.
export function summary({ folded = 0, depth = null } = {}) {
  const parts = [];
  if (folded) parts.push('compact: folded=' + folded + ' line(s)');
  if (depth != null) parts.push('depth=' + depth);
  return parts.join(' · ');
}
