// type-field-cases.mjs — the rule for "can text go into this element" (P-51).
//
//   node tests/type-field-cases.mjs
//
// What is proven, without a browser:
//   1. every element that HOLDS text is accepted — an <input> of each text-ish
//      type, a <textarea>, and a contenteditable (the composer case: a div);
//   2. every element that cannot hold text is refused with a reason and a token —
//      a disabled or read-only field first (that is the page's state, not its
//      kind), then the kinds: checkbox, radio, file, hidden, button, submit,
//      an <select>, a plain <div>;
//   3. the token is printable: one field, no space, no quote, no value and no
//      page text — a refusal goes to stdout and to logs;
//   4. an element whose facts were not measured is NOT refused (unknown is not
//      "uneditable" — the three older paths call not_editable from the frame's
//      own read, and a missing read is not a decision);
//   5. the note the shell prints names the way out, and is empty for an accepted
//      target (so a success never carries a refusal sentence).
import { typeTarget, typeNote, TEXT_INPUT_TYPES, REASONS } from '../bin/type-field.mjs';

let NP = 0; let NF = 0;
const ok = (name, detail) => { NP++; console.log('PASS  ' + String(name).padEnd(34) + ' ' + (detail || '')); };
const no = (name, detail) => { NF++; console.log('FAIL  ' + String(name).padEnd(34) + ' ' + (detail || '')); };
const check = (cond, name, detail) => (cond ? ok(name, detail) : no(name, detail));
const eq = (a, b, name) => check(a === b, name, 'got ' + JSON.stringify(a) + ' want ' + JSON.stringify(b));

// ---- 1. accepted ------------------------------------------------------------
for (const t of ['text', 'search', 'email', 'url', 'tel', 'number', 'date', 'datetime-local', 'month', 'week', 'time', 'color', 'range', 'password']) {
  const r = typeTarget({ tag: 'input', type: t });
  check(r.ok === true, 'accept:input:' + t, '');
}
eq(TEXT_INPUT_TYPES.size, 14, 'type-list-size');
check(typeTarget({ tag: 'input' }).ok === true, 'accept:input-no-type', 'a bare <input> is text');
check(typeTarget({ tag: 'input', type: 'TEXT' }).ok === true, 'accept:upper-type', 'type is compared case-insensitively');
check(typeTarget({ tag: 'TEXTAREA' }).ok === true, 'accept:upper-tag', 'tag is compared case-insensitively');
check(typeTarget({ tag: 'textarea', readOnly: false, disabled: false }).ok === true, 'accept:textarea-explicit-false', '');
check(typeTarget({ tag: 'div', contentEditable: true }).ok === true, 'accept:contenteditable-div', 'a composer is a div');
check(typeTarget({ tag: 'div', contentEditable: 1 }).ok === true, 'accept:contenteditable-num', 'the page script may send 1');
check(typeTarget({ tag: 'p', contentEditable: true, disabled: false }).ok === true, 'accept:contenteditable-p', '');
check(typeTarget({ tag: 'textarea', contentEditable: true }).ok === true, 'accept:both', 'contenteditable wins over the tag');

// ---- 2. refused, by reason --------------------------------------------------
eq(typeTarget({ tag: 'input', type: 'text', disabled: true }).reason, 'disabled', 'refuse:disabled');
eq(typeTarget({ tag: 'input', type: 'text', disabled: true }).token, 'input:disabled', 'token:disabled');
eq(typeTarget({ tag: 'input', type: 'text', disabled: 1 }).reason, 'disabled', 'refuse:disabled-num');
check(typeTarget({ tag: 'input', type: 'text', disabled: true, readOnly: true }).reason === 'disabled', 'disabled-before-readonly', 'a field both ways says disabled');
eq(typeTarget({ tag: 'input', type: 'text', readOnly: true }).reason, 'readonly', 'refuse:readonly');
eq(typeTarget({ tag: 'input', type: 'text', readOnly: true }).token, 'input:readonly', 'token:readonly');
eq(typeTarget({ tag: 'textarea', readOnly: true }).token, 'textarea:readonly', 'token:readonly-textarea');
eq(typeTarget({ tag: 'textarea', disabled: true }).token, 'textarea:disabled', 'token:disabled-textarea');
for (const t of ['checkbox', 'radio', 'file', 'hidden', 'button', 'submit', 'reset', 'image']) {
  const r = typeTarget({ tag: 'input', type: t });
  check(r.ok === false && r.reason === 'not_a_text_field', 'refuse:input:' + t, '');
  eq(r.token, 'input:' + t, 'token:input:' + t);
}
eq(typeTarget({ tag: 'select' }).reason, 'not_a_text_field', 'refuse:select');
eq(typeTarget({ tag: 'select' }).token, 'select', 'token:select');
eq(typeTarget({ tag: 'div' }).token, 'div', 'token:div');
eq(typeTarget({ tag: 'span' }).reason, 'not_a_text_field', 'refuse:span');
eq(typeTarget({ tag: 'a' }).token, 'a', 'token:a');
check(typeTarget({ tag: 'div', contentEditable: false }).ok === false, 'refuse:div-not-editable', 'false is not true');

// ---- 3. the token is printable ---------------------------------------------
for (const r of [typeTarget({ tag: 'input', type: 'text', readOnly: true }), typeTarget({ tag: 'input', type: 'checkbox' }), typeTarget({ tag: 'div' })]) {
  check(/^[a-z0-9:._-]+$/.test(r.token), 'token:clean:' + r.token, 'one field, no space/quote');
}

// ---- 4. unknown is not a refusal -------------------------------------------
check(typeTarget({}).ok === true, 'unknown:empty', '');
check(typeTarget().ok === true, 'unknown:undefined', '');
check(typeTarget(null).ok === true, 'unknown:null', '');
check(typeTarget({ type: 'text' }).ok === true, 'unknown:no-tag', 'facts without a tag decide nothing');
check(typeTarget({ tag: '' }).ok === true, 'unknown:empty-tag', '');

// ---- 5. the note -----------------------------------------------------------
const nd = typeNote(typeTarget({ tag: 'input', type: 'text', disabled: true }));
check(nd.indexOf('disabled') >= 0 && nd.indexOf('wait_for') >= 0, 'note:disabled', 'names the way out');
const nr = typeNote(typeTarget({ tag: 'input', type: 'text', readOnly: true }));
check(nr.indexOf('읽기 전용') >= 0, 'note:readonly', '');
const nn = typeNote(typeTarget({ tag: 'input', type: 'checkbox' }));
check(nn.indexOf('check') >= 0 && nn.indexOf('click') >= 0, 'note:not-a-text-field', 'points at check/click');
eq(typeNote({ ok: true }), '', 'note:none-on-success');
eq(typeNote(null), '', 'note:none-on-null');
for (const r of [{ reason: 'disabled', token: 'input:disabled' }, { reason: 'readonly', token: 'input:readonly' }, { reason: 'not_a_text_field', token: 'div' }]) {
  const t = typeNote(r);
  check(/\n/.test(t) === false, 'note:one-line:' + r.reason, 'no newline in a stderr sentence');
}
eq(REASONS.length, 3, 'reason-vocabulary');

// ---- answer ---------------------------------------------------------------
console.log('type-field-cases: ' + NP + ' PASS / ' + NF + ' FAIL');
process.exit(NF ? 1 : 0);
