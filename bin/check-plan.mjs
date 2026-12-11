#!/usr/bin/env node
// check-plan.mjs — put a checkbox/radio in the state the caller wants, and say
// what the page holds afterwards (P-40, 2026-11-30).
//
// The gap this answers (measured in this tree): `grep -rn "isChecked\|setChecked\|uncheck"
// bin/` finds nothing. `open`'s %%MARK%% line now prints `checked=` (P-49) so a
// caller can READ the state — but the only way to change it is `click`, and a
// click TOGGLES. A caller that is not certain of the current state (a form an
// earlier step already touched, a list that re-rendered, a retry after a lost
// answer, a page whose default differs from the one last seen) either flips a
// correct box wrong or clicks twice and lands back where it started. "Agree to
// the terms" is the shape where that mistake is expensive.
// So this is the state-ensuring command Playwright has (`check`/`uncheck`) and an
// agent-first browser needs: read first, click only if it must, re-read, and
// report what the page holds — not what the command meant to do.
//
// Source of the rule (read 2026-11-30, code copied 0): `microsoft/playwright`
// **Apache-2.0**
//   - `packages/playwright-core/src/server/dom.ts:840` `check()`, `:845`
//     `uncheck()`, `:850` `_setChecked()` — read the state, return when it already
//     matches, refuse to uncheck a radio (a radio is cleared only by selecting a
//     sibling), click, re-read, and fail with "Clicking the checkbox did not
//     change its state" when it did not move;
//   - `packages/injected/src/injectedScript.ts:830` `elementState('checked')` and
//     `roleUtils.ts:1123` `getCheckedWithoutMixed()` — which elements count as
//     checkable: `input[type=checkbox|radio]`, or a `role` in
//     `roleUtils.ts:1113` with `aria-checked` (`true` is the only checked value;
//     `mixed` is indeterminate).
//
// Division of labour is this tree's own: the PAGE reports facts (is this
// checkable, what does it hold now, is it disabled or gone from the layout), this
// module decides, `run.sh check` presses only when it must and asks the page
// again. The module also builds the page code, so tests/check-cases.mjs runs the
// same expression against a stand-in element with no browser.
//
// Tree adaptation (1 place, recorded in docs/PARITY.md): a ref here is the
// `data-pu-id` attribute `open` printed (cdp-daemon `ELEMENT_ID_ATTR`), not an
// index into a `window.__puRefs` array — this daemon keeps no such registry. So
// `lookupFor('e7')` becomes `document.querySelector('[data-pu-id="e7"]')`, the
// same lookup `click`/`rectOf`/`focus` do.
//
// What this deliberately does NOT do:
//   - submit, press Enter, or navigate. A box may carry a handler that submits by
//     itself; the verdict line's `nav=` says whether this command moved the
//     document, and submitting for the caller stays click/press's job.
//   - `-f`'s job. Nothing here evaluates caller text: the target is a ref or a
//     CSS selector, and the only page code is the two expressions below.
//   - frames and shadow roots: this tree has one document path (top document),
//     and the same refusal applies as elsewhere — the module names the target
//     instead of saying "element not found".
//   - "check every box in this group". A radio group's members are separate
//     targets; selecting a different radio is `check` on that radio.
//
// Two decisions worth stating because a caller can be surprised by either:
//   1. `--off` on a radio is refused (`radio_cannot_uncheck`) BEFORE the page is
//      touched. Playwright clicks and then reports the state did not change; the
//      click already ran by then, and a radio click is not free (it may fire a
//      form's change handler).
//   2. An indeterminate native checkbox (`mixed`) is not checked: `check` on it
//      clicks once (that is what a browser's own click does — `checked=true`,
//      indeterminate cleared), and `check --off` on it does nothing and reports
//      `was=mixed` so the caller knows why it was not clicked.
//
// Re-running `check` is always safe: it reads before it presses, so a command
// repeated because its answer was lost (P-09) converges instead of toggling.

// The attribute `open` prints a ref as (cdp-daemon.mjs ELEMENT_ID_ATTR).
export const ELEMENT_ID_ATTR = 'data-pu-id';

// A target is an `e7` ref, a CSS selector, or {id}/{selector} — the same three
// shapes `parseRef` accepts in the daemon.
function lookupFor(target) {
  let id = ''; let sel = '';
  if (target && typeof target === 'object') {
    id = target.id ? String(target.id) : '';
    sel = target.selector ? String(target.selector) : '';
  } else {
    const t = String(target == null ? '' : target);
    if (/^e\d+$/.test(t)) id = t; else sel = t;
  }
  if (id) return `document.querySelector('[${ELEMENT_ID_ATTR}="' + ${JSON.stringify(id)} + '"]')`;
  return `document.querySelector(${JSON.stringify(sel)})`;
}
export function followLabelJs(name = '__puSelectControl') {
  return `
  const ${name} = (n) => {
    if (!n || !n.tagName || String(n.tagName).toLowerCase() !== 'label') return n;
    const doc = n.ownerDocument || document;
    const c = n.control || (n.htmlFor && doc && doc.getElementById ? doc.getElementById(String(n.htmlFor)) : null);
    return c || n;
  };`;
}

export const CHECK_WANTS = ['on', 'off'];

// roleUtils.ts:1113 (Playwright, Apache-2.0).
export const ARIA_CHECKED_ROLES = ['checkbox', 'menuitemcheckbox', 'option', 'radio', 'switch', 'menuitemradio', 'treeitem'];

// Which kind of control this is, or '' when it is not checkable at all. The
// answer is what the refusal names, and what the verdict line reports.
export function checkableKind(facts) {
  if (!facts || !facts.found) return '';
  // The page decides `native` (it is the one that can see the tag and type), but
  // the kind is re-derived from the facts here: a caller that hands this function
  // a hand-built facts object must not get "checkbox" for an <input type=text>.
  const tag = String(facts.tag || '').toLowerCase();
  const type = String(facts.type || '').toLowerCase();
  if (facts.native && tag === 'input' && (type === 'checkbox' || type === 'radio')) return type;
  const role = String(facts.role || '').toLowerCase();
  if (ARIA_CHECKED_ROLES.indexOf(role) >= 0) return role === 'radio' || role === 'menuitemradio' ? 'radio' : role;
  return '';
}

// The state the page reports, in the same words the verdict line uses.
//   'none' — nothing was read back: a refusal before any press (na9 49차 P-195,
//            measured here 2026-12-11: `check '#nope'` printed `check=off` for a
//            control that does not exist, a state nobody read).
//   'gone' — the node left the document (a null read).
export function stateWord(facts) {
  if (!facts) return 'gone';
  if (facts.found === 0) return 'none';
  if (facts.checked) return 'on';
  if (facts.mixed) return 'mixed';
  return 'off';
}

// checkPlan(facts, want) — 'on' or 'off'.
//   { ok:1, action:'none',  already:1, was }         nothing to do
//   { ok:1, action:'click', already:0, was }         one press, then verify
//   { ok:0, reason, kind, ... }                      refused before any press
export function checkPlan(facts, want) {
  const w = want === 'off' ? 'off' : 'on';
  if (!facts || !facts.found) return { ok: 0, reason: 'element_not_found', want: w };
  const kind = checkableKind(facts);
  const base = {
    want: w, kind,
    tag: String(facts.tag || ''), type: String(facts.type || ''), role: String(facts.role || ''),
    native: facts.native ? 1 : 0, aria: facts.aria ? 1 : 0,
    mixed: facts.mixed ? 1 : 0, ariaMissing: facts.ariaMissing ? 1 : 0,
    was: stateWord(facts),
  };
  if (!kind) return { ok: 0, reason: 'not_checkable', ...base };
  if (facts.disabled) return { ok: 0, reason: 'check_disabled', ...base };
  if (facts.hidden) return { ok: 0, reason: 'check_hidden', ...base };
  if (w === 'off' && kind === 'radio') return { ok: 0, reason: 'radio_cannot_uncheck', ...base };
  const now = facts.checked ? 'on' : 'off';
  if (now === w) return { ok: 1, action: 'none', already: 1, ...base };
  return { ok: 1, action: 'click', already: 0, ...base };
}

// checkVerify(after, want) — did the press land? Reads the page again; nothing
// is inferred from the intent. `gone` is its own answer: the element left the
// document between the press and the read, which is not the same as "unchanged".
export function checkVerify(after, want) {
  const w = want === 'off' ? 'off' : 'on';
  if (!after || !after.found) return { ok: 0, reason: 'verify_gone', state: 'gone' };
  const now = stateWord(after);
  if (w === 'on') return { ok: after.checked ? 1 : 0, state: now };
  return { ok: after.checked ? 0 : 1, state: now };
}

// The page's answer to "what are you, and what do you hold" — the only page code
// this command runs besides the press itself (which is the daemon's existing
// click path, with its hit test and ref guard).
export function checkFactsScript(target) {
  return `(() => {
  const __puCheckFacts = 1;
  const el0 = ${lookupFor(target)};
  if (!el0) return { found: 0 };${followLabelJs('__puCheckControl')}
  const el = __puCheckControl(el0);
  const tag = String(el.tagName || '').toLowerCase();
  const attr = (n) => String((el.getAttribute && el.getAttribute(n)) || '');
  const type = tag === 'input' ? String(el.type || '').toLowerCase() : '';
  const role = attr('role').toLowerCase();
  const out = { found: 1, tag: tag, type: type, role: role,
    name: attr('name').slice(0, 60), id: attr('id').slice(0, 60),
    labelled: el !== el0 ? 1 : 0, disabled: el.disabled ? 1 : 0,
    native: 0, aria: 0, checked: 0, mixed: 0, ariaMissing: 0, hidden: 0 };
  if (tag === 'input' && (type === 'checkbox' || type === 'radio')) {
    out.native = 1;
    out.checked = el.checked ? 1 : 0;
    out.mixed = el.indeterminate ? 1 : 0;
  } else if (${JSON.stringify(ARIA_CHECKED_ROLES)}.indexOf(role) >= 0) {
    out.aria = 1;
    const ac = attr('aria-checked').toLowerCase();
    if (!ac) out.ariaMissing = 1;
    out.checked = ac === 'true' ? 1 : 0;
    out.mixed = ac === 'mixed' ? 1 : 0;
  }
  // Is it in the layout at all? A control with no box cannot be pressed at its
  // centre, and saying "not on screen" is more use than letting the press fail
  // with a rect of 0x0.
  try {
    const view = el.ownerDocument && el.ownerDocument.defaultView;
    const cs = view && view.getComputedStyle ? view.getComputedStyle(el) : null;
    const rects = el.getClientRects ? el.getClientRects() : null;
    const hasBox = (rects && rects.length) || el.offsetWidth || el.offsetHeight;
    if (!hasBox) out.hidden = 1;
    else if (cs && (cs.visibility === 'hidden' || cs.display === 'none')) out.hidden = 1;
  } catch (e) { out.hidden = 0; }
  return out;
})()`;
}

// The verdict line's fields, built from what the page last reported.
//   check=<on|off|mixed|none|gone> want=<on|off> changed=<0|1> clicks=<n> was=…
//   kind=<checkbox|radio|switch|…> native=<0|1> mixed=<0|1> aria=<0|1>
// `check=` says what the page HOLDS after the command. A refusal before any press
// read no state of a control to report (`none`); `was=` still carries what was
// read. See stateWord().
export function checkFields(plan, after, clicks) {
  // A refusal before any press read no state of a control to report, even when
  // the facts did name one (`was=` still carries it): `check=` is what the
  // command left the page holding.
  const state = (plan && plan.ok === 0) ? 'none' : stateWord(after);
  const changed = plan && plan.already ? 0 : (clicks > 0 && (state === plan.want) ? 1 : 0);
  const f = {
    check: state, want: (plan && plan.want) || '',
    changed, clicks: Number(clicks) || 0,
    was: (plan && plan.was) || '', kind: (plan && plan.kind) || '',
    native: plan && plan.native ? 1 : 0, aria: plan && plan.aria ? 1 : 0,
    mixed: after && after.mixed ? 1 : 0,
  };
  return f;
}

// The verdict line's `key=value` string (run.sh prints it after `check=`...).
export function checkLine(f) {
  const parts = [
    `check=${f.check || 'gone'}`, `want=${f.want}`, `changed=${f.changed}`,
    `clicks=${f.clicks}`, `kind=${f.kind || 'control'}`,
    `was=${f.was || 'gone'}`,
    `native=${f.native}`, `aria=${f.aria}`, `mixed=${f.mixed}`,
  ];
  return parts.join(' ');
}

// One line for a human (run.sh prints this on stderr when it refused or when the
// press did not land the state — the verdict line's fields are for the caller).
export function checkSummary(f) {
  const parts = [];
  const word = f.check === 'on' ? 'checked' : (f.check === 'mixed' ? 'indeterminate'
    : (f.check === 'off' ? 'unchecked' : 'no state was read'));
  parts.push(word);
  if (!f.clicks) parts.push(f.check === 'on' || f.check === 'mixed' || f.check === 'off' ? 'already in that state' : '');
  else parts.push('pressed once');
  const tail = parts.filter(Boolean).join(', ');
  return `${f.kind || 'control'} ${tail}` + (f.was && f.was !== f.check ? ` (was ${f.was})` : '');
}
