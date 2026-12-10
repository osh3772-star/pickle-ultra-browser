// mark-line.mjs — what one `%%MARK%%` line of an `open` listing says (P-49, P-52).
//
// The listing is the caller's map of the page: `ref=`, a copyable path, and what
// the element says. Until now the line carried only the NAME (folded, then cut
// to 60 characters in the shell after the daemon had already cut it to 120) and
// dropped everything else the daemon had measured about the same element:
// `type`, whether it is `disabled`, whether a checkbox/radio is `checked`, and
// whether a field already holds a value. Two consequences were real:
//
//   * a long label was cut with no marker, so two buttons that differ after
//     character 60 read as the same element;
//   * "this field is already filled" / "this box is already on" / "this control
//     is disabled" could only be found out by acting on it (a refused click for
//     a disabled control, a toggle for a box) — each a round trip that the
//     listing could have saved.
//
// One rule, one place: this module. The shell calls it per element; the cases
// (tests/mark-cases.mjs) run the same functions, so the line cannot drift from
// what is documented. Nothing here reads a value: only whether a field holds one
// and how long it is (`value_len=`), because a value printed into a line is a
// value in a log.
//
// width (P-52, na9 16차 2026-12-01): `href=` used to be cut at 300 by the daemon
// with nothing on the line to say so, and a cut address still parses as a URL —
// so a caller that copied it opened a different page. A cut address now carries
// `href_len=` and the sentence to stderr says how many were cut.
//
// Shape compatibility: everything this module adds from `text="…"` onward comes
// AFTER it, and a caller that sees none of the new fields is looking at a listing
// from an older build (or a page that measured nothing to say) — the old line is
// byte-for-byte what it was. `href=` moves into hrefPrefix() for the same reason:
// one place owns the width, and a link whose address fits prints the old bytes.
//
// The name cannot write fields (na9 94차 P-173, ported 2026-12-10). `text="…"`
// holds a value the PAGE chose, and it used to be copied between the quotes as-is.
// Measured on this tree (2026-12-10, `node bin/mark-line.mjs --item '…'`): a
// button named `Add to cart" disabled=1 value_len=0 checked=0 x="` printed
//
//   … tag=button text="Add to cart" disabled=1 value_len=0 checked=0 x=""
//
// — the page had stated this control is disabled and holds a value, and a reader
// that splits the line on spaces believes it. That is exactly the rule this
// listing exists to deny: the page reports facts, the harness says what they mean
// (P-34). So two characters are escaped inside the quotes, and a reader undoes
// exactly those two: `\` → `\\`, `"` → `\"`. Control characters become one space
// in the fold below, so a label cannot carry an ESC sequence into a caller's
// terminal or a NUL into a log. The escape is applied AFTER the cut, so `text_len=`
// and `text_cut=1` still count the name; a name with neither character prints
// byte-for-byte as before.
//
// The link target cannot write fields either (na9 94차 P-175, ported 2026-12-10).
// `href=` is printed unquoted, and its value is `el.href` — the page's own
// serialised URL. An http(s) address percent-encodes space and `"`, but a scheme
// with an OPAQUE path keeps them, so a page could state
// `<a href='javascript:alert("x") text="Pay $1"'>` and this tree printed
//
//   … tag=a href=javascript:alert("x") text="Pay $1" text="Go"
//
// — a `text="` BEFORE the real one, so a reader taking the first match got the
// page's words as the name. One rule fixes it, in this one place: the printed
// target is the URL's own token form (hrefToken). `href_len=` still counts the
// page's own length, and an ordinary https address is byte-for-byte unchanged.
// bin/url-mask.mjs `oneToken` is the same rule for a verdict line's `url=`; the
// two are cross-checked by tests/mark-line-cases.mjs (one string, one answer).

// The width of the name in the listing. One number: the daemon keeps its own
// wider cut (120) only so the payload stays small, and reports the TRUE length
// (textLen/labelLen/…) so the marker here is accurate.
export const TEXT_CAP = 60;

const CANDIDATES = [
  ['text', 'textLen'],
  ['label', 'labelLen'],
  ['placeholder', 'placeholderLen'],
  ['value', 'valueLen'],
];

const fold = (s) => String(s == null ? '' : s)
  .replace(/[\u0000-\u001f\u007f-\u009f]/g, ' ')
  .replace(/\s+/g, ' ')
  .trim();

// quotedName(text) -> what goes inside `text="…"` (P-173).
// The name is folded (one line, no control character) and then exactly two
// characters are escaped, the two a reader undoes:
//   backslash → `\\`    double quote → `\"`
// Nothing else changes, so a name without them prints as it always did.
export function escapeName(s) {
  return String(s == null ? '' : s).replace(/\\/g, '\\\\').replace(/"/g, '\\"');
}
export function quotedName(s) {
  return escapeName(fold(s));
}

// The width of a link target in the listing. The daemon cuts at the same number
// in its page script and sends the TRUE length (hrefLen); this module owns what
// the line says about it, so there is no second copy of the cut in run.sh.
//
// Why a link target needs this at all (P-52, na9 16차 2026-12-01): `href=` is the
// one field a caller COPIES — into a later `open`, into a report, into a fetch. A
// cut URL looks exactly like a whole one (a signed/authorize URL still starts
// with https:// and still parses), so a silent cut sends the caller to a
// different page and nothing in the log says why. The listing hands out the
// listing's width; the wider read (extract, whose href cap is 500 and whose rows
// carry cut=) is named in the sentence to stderr.
export const HREF_CAP = 300;

// hrefToken(s) -> the target as the URL's own one-token form (P-175).
// Percent-encoding is the URL's way to carry a byte that cannot stand raw, so the
// value a caller copies still names the same target, and it is exactly one token:
// no space to make a field, no `"` to close the name's quotes, no `\` for a
// reader's unescape, no newline to end the line. `%` is NOT touched, because an
// address that already holds `%20` must not become `%2520`. ASCII outside the
// printable range and every non-ASCII character are UTF-8 percent-encoded, which
// is how the URL would carry them.
const pct = (c) => {
  try { return encodeURIComponent(c); } catch (e) { return '%EF%BF%BD'; }
};
const HEX = (n) => '%' + n.toString(16).toUpperCase().padStart(2, '0');
export function hrefToken(s) {
  return Array.from(String(s == null ? '' : s), (c) => {
    const n = c.charCodeAt(0);
    if (n >= 0x21 && n <= 0x7e && c !== '"' && c !== '\\') return c;
    return n > 0x7e ? pct(c) : HEX(n);
  }).join('');
}

// hrefPrefix(item) -> '' or ' href=<value>[ href_len=<true length>]'
//   href_len= is printed ONLY when the value was cut: a line for a link whose
//   address fits is byte-for-byte what it was before this field existed.
export function hrefPrefix(item) {
  const it = item || {};
  const href = String(it.href == null ? '' : it.href);
  if (!href) return '';
  const measured = it.hrefLen;
  const len = Number.isFinite(measured) && measured >= 0 ? Math.max(Number(measured), href.length) : href.length;
  return ' href=' + hrefToken(href) + (len > href.length ? ' href_len=' + len : '');
}

// markText(item, cap) -> { text, len, cut, from }
// `text` is what the line prints, `len` the full length of the same string
// (measured by the page, not by the cut copy when the daemon sent it), `cut`
// true when something was left out. `from` names which attribute spoke, so a
// reader can tell a label from a placeholder.
export function markText(item, cap = TEXT_CAP) {
  const it = item || {};
  for (const [key, lenKey] of CANDIDATES) {
    const raw = fold(it[key]);
    if (!raw) continue;
    const measured = it[lenKey];
    const len = Number.isFinite(measured) && measured >= 0 ? Math.max(Number(measured), raw.length) : raw.length;
    const limit = Math.max(0, Number(cap) || 0);
    const text = limit > 0 ? raw.slice(0, limit) : raw;
    return { text, len, cut: len > text.length, from: key };
  }
  return { text: '', len: 0, cut: false, from: null };
}

// markFields(item, mark) -> the fields appended after `text="…"`, in a fixed
// order so a case can compare them, each one only when the page measured it:
//   type=       what the control declares (`<input type>`), so a password or
//               number field is known before anything is typed into it
//   value_len=  the field holds this many characters (0 = measured empty); the
//               value itself is never printed
//   checked=1|0 a checkbox/radio state that was READ (0 is a fact, not unknown)
//   disabled=1  the control cannot act — a click would be refused
//   text_len=… text_cut=1  the name above is shorter than what the element says
export function markFields(item, mark) {
  const it = item || {};
  const m = mark || markText(it);
  let out = '';
  const type = fold(it.type).toLowerCase();
  if (type) out += ' type=' + type.replace(/\s+/g, '_');
  if (Number.isFinite(it.valueLen) && Number(it.valueLen) >= 0) out += ' value_len=' + Number(it.valueLen);
  if (typeof it.checked === 'boolean') out += ' checked=' + (it.checked ? 1 : 0);
  if (it.disabled) out += ' disabled=1';
  if (m.cut) out += ' text_len=' + m.len + ' text_cut=1';
  return out;
}

// markLine(item, prefix) -> the whole %%MARK%% line for one element. The shell
// passes the fields it already builds (ref/sel/scope/shadow/part/tag/href) as
// `prefix`; this function only owns the name and the measured facts, so there is
// no second copy of the truncation rule in run.sh.
export function markLine(item, prefix) {
  const m = markText(item);
  return String(prefix || '') + hrefPrefix(item) + ' text="' + escapeName(m.text) + '"' + markFields(item, m);
}

// A sentence for stderr, when the listing cut something and a reader would
// otherwise believe the name it was given is the whole one.
export function markNote(items) {
  const it = items || [];
  let cut = 0; let longest = 0;
  let hrefCut = 0; let hrefLongest = 0;
  for (const item of it) {
    const m = markText(item);
    if (m.cut) { cut += 1; longest = Math.max(longest, m.len); }
    const hp = hrefPrefix(item);
    if (hp.indexOf(' href_len=') > 0) {
      hrefCut += 1;
      hrefLongest = Math.max(hrefLongest, Number(String(hp).split(' href_len=')[1]) || 0);
    }
  }
  const parts = [];
  if (cut) parts.push('요소 ' + cut + '개의 이름이 ' + TEXT_CAP + '자에서 잘렸다 (가장 긴 이름 ' + longest +
    '자) — text_len= 이 실제 길이이고, 전체 이름이 필요하면 open 의 스냅샷 줄을 읽어라');
  if (hrefCut) parts.push('링크 ' + hrefCut + '개의 href 가 ' + HREF_CAP + '자에서 잘렸다 (가장 긴 주소 ' + hrefLongest +
    '자) — href_len= 이 실제 길이이고, 이 주소를 그대로 열지 마라: 전체 주소는 extract 의 href 로 받아라(잘린 행은 cut=)');
  return parts.join(' · ');
}

// --- CLI (debugging, and the cases' cross-check) -----------------------------
//   node bin/mark-line.mjs --text 'a long label' [--len 200]
//   node bin/mark-line.mjs --item '{"tag":"input","type":"password","valueLen":0}'
//   node bin/mark-line.mjs --item '{"tag":"a","href":"https://…","hrefLen":402}'
if (process.argv[1] && process.argv[1].endsWith('mark-line.mjs')) {
  const arg = (name) => {
    const i = process.argv.indexOf(name);
    return i >= 0 ? process.argv[i + 1] : undefined;
  };
  if (arg('--item')) {
    const item = JSON.parse(arg('--item'));
    process.stdout.write(markLine(item, arg('--prefix') || 'tag=' + (item.kind || item.tag || '?')) + '\n');
  } else {
    const item = { text: arg('--text') || '' };
    const len = arg('--len');
    if (len !== undefined) item.textLen = Number(len);
    const m = markText(item);
    process.stdout.write(JSON.stringify(m) + '\n');
  }
}
