// mark-line.mjs — what one `%%MARK%%` line of an `open` listing says (P-49).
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
// Shape compatibility: everything this module adds comes AFTER `text="…"`, and
// a caller that sees none of the new fields is looking at a listing from an
// older build (or a page that measured nothing to say) — the old line is
// byte-for-byte what it was.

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

const fold = (s) => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();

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
  return String(prefix || '') + ' text="' + m.text + '"' + markFields(item, m);
}

// A sentence for stderr, when the listing cut something and a reader would
// otherwise believe the name it was given is the whole one.
export function markNote(items) {
  const it = items || [];
  let cut = 0; let longest = 0;
  for (const item of it) {
    const m = markText(item);
    if (m.cut) { cut += 1; longest = Math.max(longest, m.len); }
  }
  if (!cut) return '';
  return '요소 ' + cut + '개의 이름이 ' + TEXT_CAP + '자에서 잘렸다 (가장 긴 이름 ' + longest +
    '자) — text_len= 이 실제 길이이고, 전체 이름이 필요하면 open 의 스냅샷 줄을 읽어라';
}

// --- CLI (debugging, and the cases' cross-check) -----------------------------
//   node bin/mark-line.mjs --text 'a long label' [--len 200]
//   node bin/mark-line.mjs --item '{"tag":"input","type":"password","valueLen":0}'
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
