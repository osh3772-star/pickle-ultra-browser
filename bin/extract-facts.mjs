// extract-facts.mjs — how many rows a selector had, and whether the list was cut.
//
// 2026-11-30 (P-45). `run.sh extract <url> <css>` stopped at 200 rows and said
// nothing: the JSON array simply ended. An agent reading a price table or a
// link list could not tell "the page has 200 rows" from "the page has 350 and
// you were given the first 200" — the quiet kind of wrong answer this tree
// refuses elsewhere (`extract --schema` has reported `truncated` + an `issues`
// line since P-15, the accessibility snapshot says `truncated`, `net` and
// `console` say `truncated`). agent-browser (Apache-2.0) splits the same need
// into its own `get`/`find` commands, i.e. "how many / which one" is asked of
// the browser rather than inferred from a capped list; the least this harness
// owes the caller is the same fact on the line it already prints.
//
// This module is the ONE place that decides:
//   1. what the row cap is (default 200, `--limit` up to 2000),
//   2. how a row is built (text/href/src, whose field caps are named here),
//   3. when the answer is "cut" and how the verdict line says so.
// `bin/run.sh` (top-document selectors) and `bin/cdp-daemon.mjs`
// (shadow-root and frame-scoped selectors) both build their page code with
// buildCollector(), so the three paths cannot drift apart.
//
// Facts, never guesses:
//   total=  exact number of elements the selector matched (read from the page
//           in the same evaluation, before the cap is applied). Never inferred
//           from the returned count.
//   cut=    rows whose text (200 chars) or href/src (500 chars) were trimmed.
//           A trimmed value is still a true prefix; the count says it is not
//           the whole value.
// Nothing here reads a secret: text/href/src are page-visible values, and a
// password field's value is not one of them (this command never reads `value`).

export const EXTRACT = {
  limit: 200,       // rows returned when the caller does not ask
  maxLimit: 2000,   // the cap on --limit: past this a page is not a listing
  textChars: 200,   // per-row text, as before (the shadow/frame paths used 300)
  hrefChars: 500,   // per-row href/src
};

function intOf(v) {
  const n = Number(v);
  return Number.isFinite(n) && Math.floor(n) === n ? n : null;
}

// --limit parsing, shared by the CLI check (before any browser exists) and the
// page-code builder, so a typo cannot mean two things in two places.
export function parseLimit(v) {
  if (v === undefined || v === null || v === '') return { ok: true, limit: EXTRACT.limit, given: false };
  const n = intOf(v);
  if (n === null) return { ok: false, error: 'limit_not_a_number', limit: null, given: true, value: String(v) };
  if (n < 1) return { ok: false, error: 'limit_too_small', limit: null, given: true, value: String(v) };
  if (n > EXTRACT.maxLimit) return { ok: false, error: 'limit_too_large', max: EXTRACT.maxLimit, limit: null, given: true, value: String(v) };
  return { ok: true, limit: n, given: true };
}

// The number a caller may hand in (already-validated or not): one reader for
// run.sh's ACTIONJS and the daemon's extractShadow/extractScoped.
export function limitOf(v) {
  const p = parseLimit(v);
  return p.ok ? p.limit : EXTRACT.limit;
}

// The page half. Returns an expression string; `p.evaluate` accepts an
// expression, so the caller passes it as-is (same shape as
// schema-extract.mjs buildCollector).
//
// opts:
//   selector  the CSS selector, as the caller wrote it
//   limit     row cap (already parsed)
//   list      'page'      → document.querySelectorAll (top document)
//             'shadowAll' → __puShadowAll(sel) — the daemon injects
//                           SHADOW_Q_JS before this expression, and that
//                           helper reaches through open shadow roots
//   term      include `data-term` like the frame path always did
//   refs      fill `ref` from window.__puRefs (top document only)
//   refAttr   fill `ref` from an element attribute instead (this tree's
//             `data-pu-id`, which elements() writes); the shell passes it, so
//             the ref a row carries is the same string `open` printed
export function buildCollector(opts = {}) {
  const selector = String(opts.selector || '');
  const limit = limitOf(opts.limit);
  const list = opts.list === 'shadowAll' ? 'shadowAll' : 'page';
  const term = opts.term === true;
  const refAttr = opts.refAttr ? String(opts.refAttr) : '';
  const refs = !refAttr && opts.refs !== false && list === 'page';
  const spec = {
    sel: selector, limit,
    textChars: EXTRACT.textChars, hrefChars: EXTRACT.hrefChars,
    list, term, refs, refAttr,
  };
  // The function is named so the protocol is greppable: tests/fake-cdp.mjs
  // answers this call by name (`__puExtractRows`), the way it answers
  // `__puSelectFacts`, and a test can prove the cap the page was given.
  return '((function __puExtractRows(S) {\n' +
    ((refs || refAttr) ? cssPathSource() : '') +
    '  const __all = S.list === "shadowAll" ? __puShadowAll(S.sel) : Array.from(document.querySelectorAll(S.sel));\n' +
    '  const __reg = S.refs ? (window.__puRefs || []) : [];\n' +
    '  const out = []; let cut = 0;\n' +
    '  for (let i = 0; i < __all.length && out.length < S.limit; i++) {\n' +
    '    const el = __all[i];\n' +
    '    const raw = String(el.innerText !== undefined && el.innerText !== null ? el.innerText : (el.textContent || "")).replace(/\\s+/g, " ").trim();\n' +
    '    const item = { i: out.length + 1 };\n' +
    '    if (S.refAttr) { item.ref = (el.getAttribute && el.getAttribute(S.refAttr)) || null; item.sel = __cssp(el); }\n' +
    '    else if (S.refs) { const idx = __reg.indexOf(el); item.ref = idx >= 0 ? "e" + (idx + 1) : null; item.sel = __cssp(el); }\n' +
    '    item.text = raw.slice(0, S.textChars);\n' +
    '    let wasCut = raw.length > S.textChars;\n' +
    '    const href = el.href ? String(el.href) : "";\n' +
    '    if (href) { item.href = href.slice(0, S.hrefChars); if (href.length > S.hrefChars) wasCut = true; }\n' +
    '    const src = (el.getAttribute && el.getAttribute("src")) ? String(el.getAttribute("src")) : "";\n' +
    '    if (src) { item.src = src.slice(0, S.hrefChars); if (src.length > S.hrefChars) wasCut = true; }\n' +
    '    if (S.term) { const t = (el.getAttribute && el.getAttribute("data-term")) ? String(el.getAttribute("data-term")) : ""; if (t) item.term = t.slice(0, 80); }\n' +
    '    if (wasCut) cut++;\n' +
    '    out.push(item);\n' +
    '  }\n' +
    '  return { url: (typeof location !== "undefined" ? location.href : ""), items: out, total: __all.length, cut: cut };\n' +
    '})(' + JSON.stringify(spec) + '))';
}

// The CSS path a row is copyable as. It lived in run.sh as a bash heredoc used
// by exactly one command (extract); it moved here so the page code has one
// author. Same output as before: id → short class path → nth-of-type, 6 deep.
function cssPathSource() {
  return '  const __cssp = (el) => {\n' +
    '    const parts = []; let cur = el, depth = 0;\n' +
    '    while (cur && cur.nodeType === 1 && depth < 6) {\n' +
    '      if (cur.id) { parts.unshift("#" + CSS.escape(cur.id)); break; }\n' +
    '      let sel = cur.tagName.toLowerCase();\n' +
    '      const cls = (typeof cur.className === "string" ? cur.className : "").trim().split(/\\s+/).filter(Boolean).slice(0, 2);\n' +
    '      if (cls.length) sel += "." + cls.map((c) => CSS.escape(c)).join(".");\n' +
    '      const par = cur.parentElement;\n' +
    '      if (par) {\n' +
    '        const same = Array.from(par.children).filter((c) => c.tagName === cur.tagName);\n' +
    '        if (same.length > 1) sel += ":nth-of-type(" + (same.indexOf(cur) + 1) + ")";\n' +
    '      }\n' +
    '      parts.unshift(sel); cur = cur.parentElement; depth++;\n' +
    '    }\n' +
    '    return parts.join(" > ");\n' +
    '  };\n';
}

// The Node half: what the page answered → the items the caller gets and the
// facts the verdict line carries.
export function facts(raw, opts = {}) {
  const limit = limitOf(opts.limit);
  const items = raw && Array.isArray(raw.items) ? raw.items : [];
  const t = raw && raw.total;
  const total = Number.isFinite(Number(t)) && t !== null && t !== '' ? Number(t) : null;
  const cut = Number(raw && raw.cut) || 0;
  // A page that could not answer the count is "at least this many rows", never
  // "this is all": with no total, a full page of `limit` rows is treated as cut.
  const truncated = total === null ? items.length >= limit : total > items.length;
  return { items, extracted: items.length, total, truncated: truncated ? 1 : 0, cut, limit };
}

// The verdict fields. `total` always (it is the point), the two "cut" facts
// only when they carry news — a line that says nothing new keeps its shape.
export function fields(f) {
  let s = 'extract=' + f.extracted;
  if (f.total !== null && f.total !== undefined) s += ' total=' + f.total;
  if (f.truncated) s += ' truncated=1 limit=' + f.limit;
  if (f.cut) s += ' cut=' + f.cut;
  return s;
}

// Human lines for stderr, in the tree's voice: say what was cut and what to do.
export function notes(f, opts = {}) {
  const out = [];
  if (f.truncated) {
    const more = f.total !== null && f.total !== undefined ? (f.total - f.extracted) : null;
    out.push('셀렉터가 준 목록이 잘렸다 — ' + f.extracted + '건만 돌려줬다'
      + (more !== null ? ' (전체 ' + f.total + '건, ' + more + '건이 빠졌다)' : '')
      + '. --limit 으로 올리거나(최대 ' + EXTRACT.maxLimit + ') 셀렉터를 좁히라');
  }
  if (f.cut) {
    out.push(f.cut + '건의 text/href/src 가 잘렸다 (text ' + EXTRACT.textChars + '자, href/src '
      + EXTRACT.hrefChars + '자) — 잘린 값은 진짜 앞부분이지만 전체는 아니다 (cut=)');
  }
  return out;
}

// CLI: `node bin/extract-facts.mjs --limit 500` prints the accepted number, so
// the shell can refuse a typo before a browser starts. Anything else is an
// error with a name for the reason (`reason=limit_too_large max=2000`).
//
// The guard compares the FILE NAME, not import.meta.url: this module is inlined
// into dist/cdp-daemon.mjs, whose import.meta.url is that bundle's own path and
// equals argv[1] — comparing the two says "yes" and the daemon would run this
// CLI instead of listening (same defect select-match/history-nav had in the
// 12th loop; caught again by test-dist dist-read on 2026-11-30).
const invokedDirectly = !!(process.argv[1] && process.argv[1].split('/').pop() === 'extract-facts.mjs');
if (invokedDirectly) {
  const argv = process.argv.slice(2);
  let raw = null;
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--limit') { raw = argv[i + 1] === undefined ? '' : argv[i + 1]; i++; }
    else if (argv[i].indexOf('--limit=') === 0) raw = argv[i].slice('--limit='.length);
  }
  if (raw === null) {
    process.stderr.write('usage: extract-facts.mjs --limit <1..' + EXTRACT.maxLimit + '>\n');
    process.exit(2);
  }
  const p = parseLimit(raw);
  if (!p.ok) {
    process.stderr.write('run.sh: --limit 이 올바르지 않다 (' + p.error + (p.max ? ' max=' + p.max : '') + '): ' + p.value + '\n');
    process.exit(2);
  }
  process.stdout.write(String(p.limit) + '\n');
}
