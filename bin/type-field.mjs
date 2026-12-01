// type-field.mjs — can `type` put text into this element at all? (P-51, 2026-11-30)
//
// Why this file exists
//   `run.sh type` reaches an element four ways, and three of them already refuse
//   a target that cannot take text:
//     * a cross-origin frame ref      — the frame's own facts: editable/disabled/readOnly
//     * a scoped selector (a >> b)    — cdp-daemon.typeScoped  -> not_editable
//     * a shadow path / closed root   — cdp-daemon._shadowType -> not_editable
//   The fourth way — an ordinary ref or CSS selector in the top document — had no
//   check at all: it focused the element and dispatched Input.insertText. Blink
//   drops an insert into a disabled or read-only field, and into anything that is
//   not a text control, without an error, so the call ended `status=ok` with the
//   value the page already had. The skill already promises the refusal ("disabled=1
//   means the control cannot act: ... and type/select refuse it too"), and select
//   (select_disabled) and check (check_disabled) keep that promise. This module is
//   the same rule for type, in one place, so the shell does not grow a fifth copy.
//
// What a refusal is
//   facts = what the page says about the element, read before anything is typed:
//     { tag, type, disabled, readOnly, contentEditable }
//   `typeTarget(facts)` returns either { ok: true } or
//     { ok: false, reason, token }
//   reason  disabled | readonly | not_a_text_field
//   token   what to print after not_editable= — `<tag>:disabled`, `<tag>:readonly`,
//           or `<tag>` / `<tag>:<type>` for a control that does not take text.
//   The token carries no value, no name and no text from the page: a refusal is
//   printed to stdout and lands in logs.
//
// What is deliberately NOT a refusal
//   * a target whose facts are missing (no tag): an unknown element is not called
//     uneditable — being wrong quietly is worse than not knowing;
//   * aria-disabled: the click guard reports it (F-OCCLUDED reason=disabled) because
//     a press is a page event, but text insertion is not gated by it here — the same
//     choice the three existing paths make;
//   * a password field: run.sh refuses that earlier, as F-AUTH, and never reaches
//     this module (the type list below still names password so the two rules cannot
//     disagree about what a text input is).
//
// The list of input types is the set that holds a text or a native value in
// Chromium — the same set Playwright's fill() accepts and refuses the rest of
// ("Input of type "checkbox" cannot be filled"). `hidden` is not fillable, `file`
// is upload's job, and checkbox/radio/button/submit/reset/image are not text.
export const TEXT_INPUT_TYPES = new Set([
  'text', 'search', 'url', 'tel', 'email', 'password', 'number',
  'date', 'datetime-local', 'month', 'week', 'time', 'color', 'range',
]);

export const REASONS = ['disabled', 'readonly', 'not_a_text_field'];

const low = (v) => String(v == null ? '' : v).toLowerCase().trim();

export function typeTarget(facts) {
  const f = facts && typeof facts === 'object' ? facts : {};
  const tag = low(f.tag);
  if (!tag) return { ok: true, unmeasured: 1 };
  if (f.disabled === true || f.disabled === 1) return { ok: false, reason: 'disabled', token: tag + ':disabled' };
  if (f.readOnly === true || f.readOnly === 1) return { ok: false, reason: 'readonly', token: tag + ':readonly' };
  if (f.contentEditable === true || f.contentEditable === 1) return { ok: true, contentEditable: 1 };
  if (tag === 'textarea') return { ok: true };
  if (tag === 'input') {
    const t = low(f.type) || 'text';
    if (TEXT_INPUT_TYPES.has(t)) return { ok: true };
    return { ok: false, reason: 'not_a_text_field', token: 'input:' + t };
  }
  return { ok: false, reason: 'not_a_text_field', token: tag };
}

// typeNote(result): the one line stderr gets, in the language the rest of the
// shell speaks. A refusal that only appears on stdout with a token is easy to
// miss; this says what to do instead. Never quotes the page.
export function typeNote(result) {
  if (!result || result.ok) return '';
  if (result.reason === 'disabled') return '입력할 수 없는 필드 (' + result.token + ') — disabled 다: 활성화되기를 wait_for로 기다리거나, 그 칸을 채우는 다른 조작을 찾으라';
  if (result.reason === 'readonly') return '입력할 수 없는 필드 (' + result.token + ') — 읽기 전용이다: 값은 페이지가 정한다. 값을 바꾸려면 그 칸을 여는 조작(click)을 쓰라';
  return '입력할 수 없는 필드 (' + result.token + ') — 글자를 받는 칸이 아니다: <select>는 select, 체크박스·라디오는 check, 링크·버튼은 click';
}
