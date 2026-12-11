#!/usr/bin/env node
// check-cases.mjs — the checkbox rule and the page code that reports it (P-40)
//
//   node tests/check-cases.mjs <tree>
//
// What is proven here, with no browser and no daemon:
//   1. the decision table (bin/check-plan.mjs `checkPlan`): a box already in the
//      wanted state is not pressed; anything else is pressed once; a radio is
//      never "unchecked"; an indeterminate box is not "checked"; a control that
//      is not a box, or is disabled, or has no box on screen, is refused by name;
//   2. `checkVerify`: the answer comes from the page's second read, and "the
//      element left the document" is its own answer, not "unchanged";
//   3. the page code the module builds (`checkFactsScript`) run against a
//      stand-in element: native checkbox/radio (`checked`, `indeterminate`,
//      `disabled`), the ARIA shapes Playwright counts as checkable
//      (`role` + `aria-checked`, `mixed`, a missing attribute), the follow-label
//      rule (<label for> and a wrapping <label>), a ref from window.__puRefs, and
//      the "no box / hidden" verdict a disabled-from-layout control gets.
//
// Tree adaptation (1 place): a ref is the `data-pu-id` attribute `open` printed
// (cdp-daemon ELEMENT_ID_ATTR), not an index into `window.__puRefs` — this tree
// keeps no such registry. The ref cases below therefore key the stand-in
// document by `[data-pu-id="e2"]`, which is the same lookup click/rectOf do.
//
// The protocol half (run.sh against a stand-in daemon: read → press only if
// needed → read again, and a refusal never pressing) is tests/test-check.sh.
import { checkPlan, checkVerify, checkableKind, stateWord, checkFactsScript, checkFields, checkSummary }
  from '../bin/check-plan.mjs';

let PASS = 0; let FAIL = 0;
function ok(name, cond, extra = '') {
  if (cond) { PASS++; console.log(`PASS  ${name}${extra ? '  ' + extra : ''}`); }
  else { FAIL++; console.log(`FAIL  ${name}${extra ? '  ' + extra : ''}`); }
}
const eq = (got, want, name) => ok(name, JSON.stringify(got) === JSON.stringify(want),
  JSON.stringify(got) === JSON.stringify(want) ? '' : `got ${JSON.stringify(got)} want ${JSON.stringify(want)}`);

// ---- a facts object shaped exactly like checkFactsScript's output --------------
function factsOf(spec = {}) {
  const native = spec.native === undefined ? (spec.tag === undefined || spec.tag === 'input') : spec.native;
  return {
    found: spec.found === undefined ? 1 : spec.found,
    tag: spec.tag || 'input', type: spec.type === undefined ? 'checkbox' : spec.type,
    role: spec.role || '', name: spec.name || '', id: spec.id || '',
    labelled: spec.labelled ? 1 : 0, disabled: spec.disabled ? 1 : 0,
    native: native ? 1 : 0, aria: spec.aria ? 1 : 0,
    checked: spec.checked ? 1 : 0, mixed: spec.mixed ? 1 : 0,
    ariaMissing: spec.ariaMissing ? 1 : 0, hidden: spec.hidden ? 1 : 0,
  };
}

// ---- 1. the decision table ------------------------------------------------------
eq(checkPlan(factsOf({ checked: 0 }), 'on').action, 'click', 'off→on: one press');
eq(checkPlan(factsOf({ checked: 0 }), 'on').was, 'off', 'off→on: was=off');
eq(checkPlan(factsOf({ checked: 1 }), 'on').action, 'none', 'on→on: nothing to do');
eq(checkPlan(factsOf({ checked: 1 }), 'on').already, 1, 'on→on: already=1');
eq(checkPlan(factsOf({ checked: 1 }), 'off').action, 'click', 'on→off: one press');
eq(checkPlan(factsOf({ checked: 0 }), 'off').action, 'none', 'off→off: nothing to do');
eq(checkPlan(factsOf({ checked: 0, mixed: 1 }), 'on').was, 'mixed', 'mixed→on: was=mixed');
eq(checkPlan(factsOf({ checked: 0, mixed: 1 }), 'on').action, 'click', 'mixed→on: one press clears it');
eq(checkPlan(factsOf({ checked: 0, mixed: 1 }), 'off').action, 'none', 'mixed→off: not checked, so no press');
eq(checkPlan(factsOf({ checked: 0, mixed: 1 }), 'off').was, 'mixed', 'mixed→off: was=mixed');
eq(checkPlan(factsOf({ type: 'radio', checked: 1 }), 'off').reason, 'radio_cannot_uncheck', 'radio→off: refused before the page');
eq(checkPlan(factsOf({ type: 'radio', checked: 0 }), 'off').reason, 'radio_cannot_uncheck', 'radio(off)→off: still refused (no click to spend)');
eq(checkPlan(factsOf({ type: 'radio' }), 'on').kind, 'radio', 'radio→on: kind=radio');
eq(checkPlan(factsOf({ type: 'text' }), 'on').reason, 'not_checkable', 'text field: not_checkable');
eq(checkPlan(factsOf({ type: 'text' }), 'on').type, 'text', 'text field: names the type');
eq(checkPlan(factsOf({ tag: 'select', type: '' }), 'on').reason, 'not_checkable', 'select: not_checkable');
eq(checkPlan(factsOf({ tag: 'a', type: '', role: 'link' }), 'on').role, 'link', 'a[role=link]: names the role');
eq(checkPlan(factsOf({ disabled: 1 }), 'on').reason, 'check_disabled', 'disabled: refused');
eq(checkPlan(factsOf({ hidden: 1 }), 'on').reason, 'check_hidden', 'no box: refused as hidden');
eq(checkPlan(factsOf({ found: 0 }), 'on').reason, 'element_not_found', 'missing element: element_not_found');
eq(checkPlan(factsOf({ tag: 'div', type: '', role: 'checkbox', aria: 1, checked: 1 }), 'on').action, 'none',
  'aria checkbox already on: nothing to do');
eq(checkPlan(factsOf({ tag: 'div', type: '', role: 'switch', aria: 1, checked: 0 }), 'on').action, 'click',
  'aria switch off→on: one press');
eq(checkPlan(factsOf({ tag: 'div', type: '', role: 'switch', aria: 1, checked: 0 }), 'on').kind, 'switch',
  'aria switch: kind=switch');
eq(checkPlan(factsOf({ tag: 'div', type: '', role: 'radio', aria: 1, checked: 1 }), 'off').reason,
  'radio_cannot_uncheck', 'aria radio→off: refused');
eq(checkPlan(factsOf({ tag: 'div', type: '', role: 'menuitemcheckbox', aria: 1 }), 'on').kind,
  'menuitemcheckbox', 'menuitemcheckbox: its own kind');
eq(checkPlan(factsOf({ tag: 'div', type: '', role: 'menuitemradio', aria: 1 }), 'on').kind, 'radio',
  'menuitemradio: counted as a radio');
eq(checkPlan(factsOf({ tag: 'div', type: '', role: 'checkbox', aria: 1, ariaMissing: 1 }), 'off').action,
  'none', 'aria-checked missing: treated as unchecked (Playwright rule), so --off is a no-op');
eq(checkPlan(factsOf({ tag: 'div', type: '', role: 'checkbox', aria: 1, ariaMissing: 1 }), 'off').ariaMissing,
  1, 'aria-checked missing: the line says so');
eq(checkPlan(factsOf({}), 'x').want, 'on', 'an unknown want falls back to on (run.sh only passes on|off)');

// ---- 2. verify: the page's second read answers ---------------------------------
eq(checkVerify(factsOf({ checked: 1 }), 'on').ok, 1, 'verify: on landed');
eq(checkVerify(factsOf({ checked: 0 }), 'on').ok, 0, 'verify: still off is not a success');
eq(checkVerify(factsOf({ checked: 1 }), 'off').ok, 0, 'verify: still on is not a success');
eq(checkVerify(factsOf({ checked: 0 }), 'off').ok, 1, 'verify: off landed');
eq(checkVerify(factsOf({ checked: 0, mixed: 1 }), 'off').state, 'mixed', 'verify: mixed is reported as mixed');
eq(checkVerify({ found: 0 }, 'on').reason, 'verify_gone', 'verify: gone is its own answer');
eq(stateWord(factsOf({ checked: 1 })), 'on', 'stateWord: on');
eq(stateWord(factsOf({ checked: 0, mixed: 1 })), 'mixed', 'stateWord: mixed');
eq(stateWord(null), 'gone', 'stateWord: gone');
// na9 49차 P-195 (ported 2026-12-11): a control that was never found has no state
// to report — `off` was a reading that did not happen.
eq(stateWord({ found: 0 }), 'none', 'stateWord: nothing read is none, not off');
eq(checkableKind(factsOf({})), 'checkbox', 'kind: native checkbox');
eq(checkableKind(factsOf({ tag: 'div', type: '', role: 'alert' })), '', 'kind: a loud div is not a box');

// ---- 3. the page code, against stand-in elements -------------------------------
const styleOf = (spec) => ({ visibility: spec.visibility || 'visible', display: spec.display || 'block' });
function makeBox(spec = {}) {
  const el = {
    tagName: String(spec.tag || 'INPUT').toUpperCase(),
    type: spec.type === undefined ? 'checkbox' : spec.type,
    checked: !!spec.checked, indeterminate: !!spec.mixed, disabled: !!spec.disabled,
    offsetWidth: spec.noBox ? 0 : 12, offsetHeight: spec.noBox ? 0 : 12,
    getClientRects() { return spec.noBox ? [] : [{ width: 12, height: 12 }]; },
    _attrs: { name: spec.name || '', id: spec.id || '', role: spec.role || '', 'aria-checked': spec.ariaChecked },
    getAttribute(n) { return Object.prototype.hasOwnProperty.call(el._attrs, n) && el._attrs[n] !== undefined ? el._attrs[n] : null; },
  };
  el.ownerDocument = { defaultView: { getComputedStyle: () => styleOf(spec) }, getElementById: (i) => (spec.ids && spec.ids[i]) || null };
  return el;
}
function runPage(script, { els = {} } = {}) {
  const document = { querySelector: (s) => els[s] || null, getElementById: (i) => (els['#' + i] || null) };
  // eslint-disable-next-line no-new-func
  return new Function('document', 'return ' + script)(document);
}

const cb = makeBox({ id: 'agree', name: 'agree', checked: 1 });
let f = runPage(checkFactsScript('#agree'), { els: { '#agree': cb } });
eq([f.found, f.native, f.checked, f.mixed, f.disabled, f.hidden], [1, 1, 1, 0, 0, 0], 'page: native checked box');
eq([f.tag, f.type, f.name, f.id], ['input', 'checkbox', 'agree', 'agree'], 'page: native facts');
eq(f.labelled, 0, 'page: no label involved');

const mixed = makeBox({ mixed: 1 });
f = runPage(checkFactsScript('#m'), { els: { '#m': mixed } });
eq([f.checked, f.mixed], [0, 1], 'page: indeterminate');

const radio = makeBox({ type: 'radio' });
eq(runPage(checkFactsScript('#r'), { els: { '#r': radio } }).type, 'radio', 'page: radio type');

const off = makeBox({ disabled: 1 });
eq(runPage(checkFactsScript('#d'), { els: { '#d': off } }).disabled, 1, 'page: disabled');

// A ref (e2) is the data-pu-id attribute, as every other ref-taking command.
eq(runPage(checkFactsScript('e2'), { els: { '[data-pu-id="e2"]': makeBox({ checked: 1 }) } }).checked, 1, 'page: ref lookup');
eq(runPage(checkFactsScript('e2'), { els: {} }).found, 0, 'page: a ref that is not on the page is found=0');
eq(runPage(checkFactsScript({ selector: '#agree' }), { els: { '#agree': cb } }).checked, 1, 'page: {selector} lookup');
eq(runPage(checkFactsScript({ id: 'agree' }), { els: { '[data-pu-id="agree"]': cb } }).checked, 1, 'page: {id} lookup is the same attribute');

// <label for=agree> and a wrapping <label> both name their control.
const labelFor = { tagName: 'LABEL', htmlFor: 'agree', ownerDocument: { getElementById: (i) => (i === 'agree' ? cb : null) } };
f = runPage(checkFactsScript('#lbl'), { els: { '#lbl': labelFor } });
eq([f.found, f.labelled, f.checked], [1, 1, 1], 'page: label[for] follows to the box');
const labelWrap = { tagName: 'LABEL', control: cb };
eq(runPage(checkFactsScript('#lbl'), { els: { '#lbl': labelWrap } }).labelled, 1, 'page: wrapping label (control)');

// ARIA shapes: the role list and aria-checked are what make a div a box.
const ariaBox = makeBox({ tag: 'div', type: '', role: 'checkbox', ariaChecked: 'true' });
f = runPage(checkFactsScript('#a'), { els: { '#a': ariaBox } });
eq([f.native, f.aria, f.checked, f.mixed, f.role], [0, 1, 1, 0, 'checkbox'], 'page: aria checkbox');
eq(runPage(checkFactsScript('#a'), { els: { '#a': makeBox({ tag: 'div', type: '', role: 'checkbox', ariaChecked: 'mixed' }) } }).mixed,
  1, 'page: aria-checked=mixed');
eq(runPage(checkFactsScript('#a'), { els: { '#a': makeBox({ tag: 'div', type: '', role: 'switch', ariaChecked: 'false' }) } }).checked,
  0, 'page: aria-checked=false');
eq(runPage(checkFactsScript('#a'), { els: { '#a': makeBox({ tag: 'div', type: '', role: 'checkbox' }) } }).ariaMissing,
  1, 'page: aria-checked absent is named');
eq(runPage(checkFactsScript('#a'), { els: { '#a': makeBox({ tag: 'div', type: '', role: 'alert' }) } }).aria,
  0, 'page: a role outside the list is not aria-checkable');

// Not a box at all: the page still answers, and the refusal names what it is.
const text = makeBox({ type: 'text' });
f = runPage(checkFactsScript('#t'), { els: { '#t': text } });
eq([f.found, f.native, f.type], [1, 0, 'text'], 'page: text input is reported, not checkable');

// No box on screen, and a compute-style that says hidden.
eq(runPage(checkFactsScript('#h'), { els: { '#h': makeBox({ noBox: 1 }) } }).hidden, 1, 'page: zero-size is hidden');
eq(runPage(checkFactsScript('#h'), { els: { '#h': makeBox({ visibility: 'hidden' }) } }).hidden, 1, 'page: visibility:hidden');
eq(runPage(checkFactsScript('#h'), { els: { '#h': makeBox({ display: 'none' }) } }).hidden, 1, 'page: display:none');
eq(runPage(checkFactsScript('#nope'), { els: {} }).found, 0, 'page: missing element');

// ---- 4. the verdict fields ------------------------------------------------------
{
  const plan = checkPlan(factsOf({ checked: 0 }), 'on');
  const fields = checkFields(plan, factsOf({ checked: 1 }), 1);
  eq([fields.check, fields.want, fields.changed, fields.clicks, fields.was, fields.kind],
    ['on', 'on', 1, 1, 'off', 'checkbox'], 'fields: a press that landed');
  ok('summary: says pressed once', checkSummary(fields).indexOf('pressed once') >= 0, checkSummary(fields));
  const none = checkPlan(factsOf({ checked: 1 }), 'on');
  const f2 = checkFields(none, factsOf({ checked: 1 }), 0);
  eq([f2.changed, f2.clicks], [0, 0], 'fields: nothing pressed, nothing changed');
  ok('summary: says already in that state', checkSummary(f2).indexOf('already in that state') >= 0, checkSummary(f2));
  const failed = checkFields(checkPlan(factsOf({ checked: 0 }), 'on'), factsOf({ checked: 0 }), 1);
  eq([failed.check, failed.changed, failed.clicks], ['off', 0, 1], 'fields: a press that did not land is changed=0');
  // A refusal before any press: nothing was left in a state, so check= says none
  // (was= still carries what the facts named).
  const refused = checkFields(checkPlan({ found: 0 }, 'on'), { found: 0 }, 0);
  eq([refused.check, refused.clicks, refused.was], ['none', 0, ''], 'fields: a refusal before pressing says check=none');
  const dis = checkFields(checkPlan(factsOf({ disabled: 1 }), 'on'), factsOf({ disabled: 1 }), 0);
  eq([dis.check, dis.was], ['none', 'off'], 'fields: a disabled box is check=none with was=off');
}

console.log(`\ncheck cases: ${PASS} PASS / ${FAIL} FAIL`);
process.exit(FAIL === 0 ? 0 : 1);
