// ax-hash.mjs — page fingerprint over an accessibility snapshot (P-19).
//
// The problem this answers: a recorded plan (plan-replay + skill.json/plan.json)
// says WHAT to do; today nothing in it says WHICH PAGE it was recorded against.
// A site redesign (a moved button, a renamed menu) leaves the plan pointing at a
// selector that now matches something else — and every step still "succeeds".
//
// The fingerprint is the page's structure as a human reads an accessibility
// snapshot: the role and name of each node, in document order, with its depth.
// Everything that is about *this* call rather than *this* page is dropped:
//
//   [ref=…]                     the daemon's ref (renumbers every call)
//   [scope=…] [shadow=1] …      where the node is reachable from, and a11y state
//                               tokens (focused/checked/expanded) that move as
//                               the page is used
//   title: / url:               header lines: both change with the plan's own
//                               parameters (a search term is in the URL and in
//                               the title), so they cannot be part of a
//                               match/mismatch verdict for a parameterized plan
//
// What this deliberately does NOT try to be: a cache key (stagehand's use), a
// bot-detection surface, or a claim that the page is "the same" in a semantic
// sense. Dynamic text (prices, counters, timestamps) moves the fingerprint, and
// that is why the gate is opt-in: a change is reported by default, refused only
// with --require-fingerprint.
//
// Pure: no browser, no filesystem, no dependencies. plan-replay.mjs and the
// tests both import this same module, so the rule that a replay is gated on has
// exactly one implementation.
import { createHash } from 'node:crypto';

// Bump when the normalization changes what goes into the hash. A stored
// fingerprint from another version is reported as `version`, never as `changed`:
// "recorded by a different build" and "the page moved" are different answers.
export const AX_FP_VERSION = 1;
export const AX_FP_PREFIX = 'ax';
export const MAX_FP_NODES = 2000;
export const NAME_MAX = 60;

// Header keys the snapshot writes above the tree. Kept explicit (rather than
// "anything that looks like key: value") because a node line is `role "name"`
// and a role can never contain a colon.
const HEADER_KEYS = /^(title|url|scope|shadow|frames|snapshot-diff|depth_limited|compact)\b/;

const unescapeSnap = (s) => String(s).replace(/\\(u[0-9a-fA-F]{4}|n|r|t|"|\\)/g, (m, c) => {
  if (c === 'n' || c === 'r' || c === 't') return ' ';
  if (c === '"') return '"';
  if (c === '\\') return '\\';
  const cp = parseInt(c.slice(1), 16);
  return Number.isFinite(cp) ? String.fromCharCode(cp) : m;
});

// normalizeName: the same visible label must fingerprint the same whether the
// page produced it with two spaces, a newline or a escaped quote. Length is
// capped so one long paragraph cannot dominate the hash.
export function normalizeName(raw) {
  const flat = unescapeSnap(String(raw == null ? '' : raw)).replace(/\s+/g, ' ').trim();
  return flat.length > NAME_MAX ? flat.slice(0, NAME_MAX) : flat;
}

// snapshotNodes(text) -> { nodes, unparsed, lines, headers, truncated }
//   nodes: [{ depth, role, name }] in document order
// A line the parser does not recognize still contributes (brackets stripped,
// trimmed) instead of silently disappearing from the fingerprint.
export function snapshotNodes(text) {
  const nodes = [];
  let unparsed = 0;
  let lines = 0;
  let headers = 0;
  for (const raw of String(text == null ? '' : text).split('\n')) {
    if (!raw.trim()) continue;
    lines++;
    if (!/^\s/.test(raw) && HEADER_KEYS.test(raw) && /:/.test(raw)) { headers++; continue; }
    // snapshot --diff prefixes carry the change kind, not the page.
    const body = raw.replace(/^[+~-] /, '');
    if (!/^\s/.test(body) && HEADER_KEYS.test(body) && /:/.test(body)) { headers++; continue; }
    const m = /^( *)(("[^"]*")|([^\s"[]+))(?:\s+"((?:[^"\\]|\\.)*)")?(?:\s+\[[^\]]*\])?\s*$/.exec(body);
    if (m) {
      const depth = m[1].length >> 1;
      const role = (m[3] ? m[3] : m[4]).replace(/^"|"$/g, '').toLowerCase();
      nodes.push({ depth, role, name: normalizeName(m[5] || '') });
    } else {
      unparsed++;
      nodes.push({ depth: (body.match(/^ */) || [''])[0].length >> 1, role: '?',
        name: normalizeName(body.replace(/\[[^\]]*\]\s*$/, '')) });
    }
    if (nodes.length >= MAX_FP_NODES) break;
  }
  return { nodes, unparsed, lines, headers, truncated: nodes.length >= MAX_FP_NODES };
}

// fingerprintOf(text) -> { value: 'ax:1:<16hex>', nodes, truncated, unparsed }
// The node COUNT is hashed too, so a page that grew a section differs even when
// the first MAX_FP_NODES lines are unchanged.
export function fingerprintOf(text) {
  const { nodes, truncated, unparsed } = snapshotNodes(text);
  const h = createHash('sha256');
  h.update(AX_FP_PREFIX + AX_FP_VERSION + '\n' + nodes.length + '\n');
  for (const n of nodes) h.update(n.depth + '\t' + n.role + '\t' + n.name + '\n');
  return { value: AX_FP_PREFIX + ':' + AX_FP_VERSION + ':' + h.digest('hex').slice(0, 16),
    nodes: nodes.length, truncated, unparsed };
}

// fingerprint(text) -> 'ax:1:<16hex>' | null (an empty tree has no fingerprint:
// "no page" and "a page with nothing on it" must not fingerprint alike).
export function fingerprint(text) {
  const r = fingerprintOf(text);
  return r.nodes ? r.value : null;
}

// parseFingerprint(value) -> { version, hex } | null
export function parseFingerprint(value) {
  if (typeof value !== 'string') return null;
  const m = new RegExp('^' + AX_FP_PREFIX + ':(\\d{1,3}):([0-9a-f]{16})$').exec(value.trim());
  return m ? { version: Number(m[1]), hex: m[2] } : null;
}

// gate(expected, actual, {require}) -> one verdict, no exceptions:
//   match    expected exists and the page is the same          -> ok
//   changed  expected exists and the page is not the same       -> ok unless require
//   version  expected came from another normalization version    -> ok unless require
//   absent   the plan carries no fingerprint (or carries junk)   -> ok unless require
//   none     nothing to compare (no expected, nothing captured)  -> ok
// failure is the code plan-replay refuses with (null when it does not refuse).
export function gate(expected, actual, opts = {}) {
  const need = !!(opts && opts.require);
  const exp = parseFingerprint(expected);
  const act = parseFingerprint(actual);
  if (!exp) {
    if (expected !== undefined && expected !== null && String(expected).trim() !== '') {
      // Present but not readable: a manifest/plan edited by hand. Say so
      // instead of treating it as "no fingerprint" (that would skip the gate).
      return { status: 'absent', reason: 'malformed', expected: String(expected).slice(0, 40),
        actual: act ? act.hex : null, ok: !need, failure: need ? 'fingerprint_malformed' : null };
    }
    return { status: 'absent', reason: 'missing', expected: null, actual: act ? act.hex : null,
      ok: !need, failure: need ? 'fingerprint_missing' : null };
  }
  if (!act) return { status: 'none', expected: exp.hex, actual: null, ok: !need, failure: null };
  if (exp.version !== act.version) {
    return { status: 'version', expected: exp.hex, actual: act.hex,
      expected_version: exp.version, actual_version: act.version,
      ok: !need, failure: need ? 'fingerprint_version' : null };
  }
  if (exp.hex !== act.hex) {
    return { status: 'changed', expected: exp.hex, actual: act.hex,
      ok: !need, failure: need ? 'fingerprint_changed' : null };
  }
  return { status: 'match', expected: exp.hex, actual: act.hex, ok: true, failure: null };
}
