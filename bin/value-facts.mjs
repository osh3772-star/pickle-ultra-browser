import { readFileSync } from 'node:fs';

// value-facts.mjs — what the page holds after `type`, and how much of it we print.
//
// P-48 (2026-11-30, 15th build loop). Before this module, `type` printed
// `value="…"` cut at 80 characters in *five* places (four `slice(0, 80)` copies
// in bin/run.sh plus the top document's own readback), and said nothing when it
// cut. So a page that clamps the value with `maxlength` and a value we merely
// stopped printing looked the same on the only line this command offers:
//
//   maxlength=5, sent "abcdefghij"  ->  value="abcde"
//   textarea, sent 120 chars        ->  value="AAAA…" (80 chars, no word about it)
//
// Measured in a real browser (2026-11-30, /value-form): both lines were
// identical in shape. The rule now lives here, once:
//
//   value      first 80 UTF-16 units, never splitting a surrogate pair
//   value_len  the true length of the value (UTF-16 units, like `maxlength`)
//   value_cut  the print was cut (value_len > 80)
//   typed_len  the length of what we sent
//   value_short  the page keeps less than we sent — `maxlength`, or a mask, or
//                the field's own normalisation. The page did that, not us.
//
// Units: `.length` on purpose. HTML `maxlength` counts UTF-16 units, so a value
// that is 40 emoji is 80 units and is exactly at the cap — comparing code points
// would call that "short" when the browser did not clamp anything. Both numbers
// are measured in the page, by this one function, so the shell never counts.
//
// Why the value is still printed (and only cut): the caller reads it to decide
// the next step, and this line has done that since the first version; moving it
// behind an opt-in would break every caller. What was wrong was the silence, not
// the printing. Secret fields never reach here at all — `type` refuses password,
// card and PIN fields before typing (F-AUTH / refused=password_field).
//
// The print cannot leave its own line (na9 94차 P-174 + 41차, ported 2026-12-10).
// `value="…"` holds the value the FIELD answers with — a page handler may rewrite
// it after the insert, and a `<textarea>` keeps the newlines it was given — and it
// used to be copied between the quotes as-is. Measured on this tree 2026-12-10:
//
//   sent "Hello\nWorld" into a <textarea>
//     http://…/form (chars=53) value="Hello
//     World" value_len=11 typed_len=11        ← one verdict, two lines
//   sent `Say "hi" now`
//     … value="Say "hi" now" …                ← `value="Say "` to every [^"]* reader
//   a page handler wrote  x" disabled=1 value_len=99 checked=1 typed_len=0 x="
//     … value="x" disabled=1 value_len=99 …   ← the page stating this module's fields
//
// The line is the whole answer for `type`, so the value may not split it, may not
// end at its own first quote, and may not state a field this module owns. Two
// rules, both applied AFTER the 80-unit cut (so `value_len=` and `value_cut=1`
// still count the field, never the print):
//   * a control character (C0, DEL, C1) becomes one space — 1:1, so the printed
//     width is the field's width unless something was escaped. U+2028/U+2029 fold
//     with them (na9 41차): they are not C0, but a reader that treats them as a
//     line break (Python's str.splitlines, JSON readers, some terminals) showed a
//     two-line verdict again;
//   * `\` and `"` are escaped as `\\` and `\"` — the two characters a reader undoes.
// A value with no control character, backslash or quote is printed byte-for-byte
// as it always was. The escaping can make the print wider than 80 units, which is
// why `value_len=` stays the number to trust.
//
// This same source runs inside the page (`pageScript` pastes `capValueAt`), so the
// five readbacks and this rule cannot answer differently.

export const VALUE_CAP = 80;

// Pure. `cap` is passed explicitly so this exact source can run inside the page
// too (see pageScript) — the page must not carry a second copy of 80.
export function capValueAt(v, sent, cap) {
  const n = cap > 0 ? cap : VALUE_CAP;
  const s = (v === null || v === undefined) ? null : String(v);
  const t = (sent === null || sent === undefined) ? '' : String(sent);
  if (s === null) return { value: null, len: null, cut: 0, typed: t.length, short: 0 };
  let shown = s;
  let cut = 0;
  if (s.length > n) {
    shown = s.slice(0, n);
    // A cut inside a surrogate pair prints a lone half (mojibake, and not the
    // character that is in the field). Drop it: 79 units of whole characters
    // beat 80 units with a broken one.
    if (/[\uD800-\uDBFF]$/.test(shown)) shown = shown.slice(0, n - 1);
    cut = 1;
  }
  // One line, one pair of quotes (P-174): a control character becomes one space
  // (1:1, so the width is unchanged), U+2028/U+2029 with them (na9 41차 — they are
  // not C0, but a reader that calls them a line break split the verdict), and the
  // two characters a reader undoes are escaped. Done after the cut, so len/cut
  // keep counting the field's value.
  shown = shown
    .replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/g, ' ')
    .replace(/\\/g, '\\\\')
    .replace(/"/g, '\\"');
  // `.length` of the value vs `.length` of what was sent: both are UTF-16 units,
  // which is what `maxlength` counts.
  const short = s.length < t.length ? 1 : 0;
  return { value: shown, len: s.length, cut, typed: t.length, short };
}

export function capValue(v, sent) {
  return capValueAt(v, sent, VALUE_CAP);
}

// The page-side binding run.sh injects into the `type` script: one function, so
// all five readbacks answer the same way. No template literals here — the source
// is pasted into a shell heredoc.
export function pageScript() {
  return [
    `const __puCap = ${VALUE_CAP};`,
    `const __puVal = (v, sent) => (${capValueAt.toString().replace(/VALUE_CAP/g, String(VALUE_CAP))})(v, sent, __puCap);`,
    'const __puSetValue = (v, sent, extra) => {',
    '  const m = __puVal(v, sent);',
    '  extra.value = m.value; extra.valueLen = m.len; extra.typedLen = m.typed;',
    '  if (m.cut) extra.valueCut = 1;',
    '  if (m.short) extra.valueShort = 1;',
    '};',
  ].join('\n');
}

// One sentence for stderr, only when the caller would otherwise be surprised:
// the page kept less than we sent (it clamped), or we cut the print.
export function valueNote(m) {
  if (!m) return '';
  const parts = [];
  if (Number(m.short) === 1) {
    parts.push(`페이지가 값을 ${Number(m.len)}자로 줄였다 (보낸 ${Number(m.typed)}자) — maxlength 등 페이지 쪽 규칙이 자른 것이고 우리가 잃은 것이 아니다`);
  }
  if (Number(m.cut) === 1 && Number(m.len) > VALUE_CAP) {
    parts.push(`값이 ${VALUE_CAP}자에서 잘렸다 (전체 ${Number(m.len)}자) — value_len= 이 실제 길이다`);
  }
  return parts.join(' / ');
}

// ------------------------------------------------------------------ CLI (tests)
//   node bin/value-facts.mjs --js                 page-side binding for run.sh
//   node bin/value-facts.mjs --val <value> [--sent <text>]   capValue as JSON
//   node bin/value-facts.mjs --note <json>        the sentence for a JSON meta
//   node bin/value-facts.mjs --cap                the print cap
// The guard compares the file NAME, not import.meta.url: a bundled copy (esbuild
// rewrites import.meta) made the url comparison true inside the daemon once
// (12th loop, P-45's sibling defect) and a CLI guard must never fire there.
if (process.argv[1] && process.argv[1].endsWith('value-facts.mjs')) {
  const a = process.argv.slice(2);
  const opt = (name) => {
    const i = a.indexOf(name);
    return i >= 0 ? a[i + 1] : undefined;
  };
  if (a.includes('--js')) {
    process.stdout.write(pageScript() + '\n');
  } else if (a.includes('--cap')) {
    process.stdout.write(String(VALUE_CAP) + '\n');
  } else if (a.includes('--val')) {
    const m = capValue(opt('--val') ?? '', opt('--sent') ?? '');
    process.stdout.write(JSON.stringify(m) + '\n');
  } else if (a.includes('--meta')) {
    // A run.sh META file: the fields as they were written, nothing re-derived.
    let d = {};
    try { d = JSON.parse(readFileSync(opt('--meta') || '', 'utf8')); } catch { d = {}; }
    const m = d && typeof d === 'object' ? { len: d.valueLen ?? null, cut: d.valueCut, typed: d.typedLen, short: d.valueShort } : null;
    process.stdout.write(valueNote(m) + '\n');
  } else if (a.includes('--note')) {
    let m = null;
    try { m = JSON.parse(opt('--note') || 'null'); } catch { m = null; }
    process.stdout.write(valueNote(m) + '\n');
  } else {
    process.stderr.write('usage: value-facts.mjs --js | --cap | --val <v> [--sent <s>] | --note <json>\n');
    process.exit(2);
  }
}
