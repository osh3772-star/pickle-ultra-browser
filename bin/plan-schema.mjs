#!/usr/bin/env node
// plan-schema.mjs — what a plan.json may say (P-77 port, na9 20차, 2026-12-02)
//
// The replay gate (validatePlan in plan-replay.mjs) checks what a plan MEANS:
// the origin, the allowlisted paths, the risk class, the per-step arguments.
// What it never asked was whether the plan says things this runner does not
// define — and an unknown key is dropped, not refused:
//
//   {"op":"fetch_extract","url":"/a","extractor":"p","limt":50}
//     ran with the default cap; the author believed 50 rows.
//   {"op":"auth_check","signals":"session"}
//     `s.signal !== undefined` never fired, so a typo'd key meant "no signal".
//   {"op":"goto","url":"/a","foreach":42}
//     expanded once against a non-name and said nothing about the 42.
//
// That is the same class this tree has been closing at the CLI (P-69, P-71,
// P-72, P-74): an argument the tool does not understand must be REFUSED, not
// dropped. plan-replay calls this once, in the same pre-flight pass that
// refuses a bad origin, so the refusal happens before Chrome is opened.
//
// The rule for keys: a plan (and a step) may carry documentation (`notes`,
// `description`, `comment`) and nothing else. A key the runner does not read is
// a key its author expected to do something.
//
// Differences from na9's file, deliberate:
//  - their STEP_KEYS list names every op their fork has (type/click/wait_for/
//    extract_dom included); this tree has exactly three ops (goto, auth_check,
//    fetch_extract), so only those are described here. A plan that names one of
//    their ops is refused by plan-replay as `step_<id>_unknown_op` already.
//  - `params` and `concurrency` are real keys of this tree's fetch_extract
//    (stepFetchExtract reads both), so they belong in its set.
//
// Pure: no browser, no filesystem, no state. tests/plan-schema-cases.mjs runs it.

const DOC_KEYS = new Set(['notes', 'description', 'comment']);

export const PLAN_KEYS = new Set([
  'schemaVersion', 'planId', 'origin', 'riskClass', 'parameters', 'steps',
  'postconditions', 'page_fingerprint', ...DOC_KEYS,
]);

export const STEP_KEYS = {
  goto: new Set(['id', 'op', 'url', 'foreach', ...DOC_KEYS]),
  auth_check: new Set(['id', 'op', 'signal', ...DOC_KEYS]),
  fetch_extract: new Set(['id', 'op', 'url', 'foreach', 'extractor', 'params', 'concurrency', ...DOC_KEYS]),
};

// A `foreach` step repeats once per item of an array parameter; only the two ops
// that expand (see expand() in plan-replay.mjs) may carry it.
const FOREACH_OPS = new Set(['goto', 'fetch_extract']);

const typeName = (v) => (v === null ? 'null' : Array.isArray(v) ? 'array' : typeof v);

// An integer JSON number, and nothing that merely converts to one: `true` is not
// a count and "50" is not a number a plan should be able to rely on.
const isInt = (v) => typeof v === 'number' && Number.isInteger(v);

export function checkPlanSchema(plan) {
  const errors = [];
  const warnings = [];
  const err = (m) => errors.push(m);

  if (!plan || typeof plan !== 'object' || Array.isArray(plan)) {
    return { errors: ['plan_not_an_object:' + typeName(plan)], warnings };
  }

  for (const k of Object.keys(plan)) {
    if (!PLAN_KEYS.has(k)) err('plan_unknown_key:' + k);
  }
  if (plan.schemaVersion !== undefined && plan.schemaVersion !== 1) {
    err('plan_schema_version_unsupported:' + typeName(plan.schemaVersion) + ':' + String(plan.schemaVersion));
  }
  if (plan.parameters !== undefined) {
    const p = plan.parameters;
    if (!p || typeof p !== 'object' || Array.isArray(p)) err('plan_parameters_not_an_object:' + typeName(p));
  }

  const steps = Array.isArray(plan.steps) ? plan.steps : [];
  for (const [i, s] of steps.entries()) {
    if (!s || typeof s !== 'object' || Array.isArray(s)) continue;   // plan-replay says step_i_invalid
    const id = typeof s.id === 'string' && s.id ? s.id : 'step_' + i;
    const allowed = STEP_KEYS[s.op];
    if (!allowed) continue;                                          // plan-replay says unknown_op
    for (const k of Object.keys(s)) {
      if (!allowed.has(k)) err(`step_${id}_unknown_key:${k}`);
    }
    if (s.foreach !== undefined) {
      if (!FOREACH_OPS.has(s.op)) err(`step_${id}_foreach_not_supported:${s.op}`);
      else if (typeof s.foreach !== 'string' || !s.foreach) err(`step_${id}_foreach_not_a_name:${typeName(s.foreach)}`);
    }
    if (s.url !== undefined && typeof s.url !== 'string') {
      err(`step_${id}_url_not_a_string:${typeName(s.url)}`);
    }
    if (s.params !== undefined) {
      const p = s.params;
      if (!p || typeof p !== 'object' || Array.isArray(p)) err(`step_${id}_params_not_an_object:${typeName(p)}`);
    }
    if (s.concurrency !== undefined) {
      if (!isInt(s.concurrency)) err(`step_${id}_concurrency_not_an_integer:${typeName(s.concurrency)}`);
      else if (s.concurrency < 1 || s.concurrency > 32) warnings.push(`step_${id}_concurrency_out_of_range:${s.concurrency}`);
    }
    if (s.signal !== undefined && typeof s.signal !== 'string') {
      err(`step_${id}_signal_not_a_string:${typeName(s.signal)}`);
    }
  }
  return { errors: [...new Set(errors)], warnings };
}

// The one-line summary a caller can print: what the plan is allowed to say.
export function schemaSummary() {
  const ops = Object.keys(STEP_KEYS).map((op) => op + '(' + [...STEP_KEYS[op]].filter((k) => !DOC_KEYS.has(k)).join(',') + ')');
  return 'plan: ' + [...PLAN_KEYS].filter((k) => !DOC_KEYS.has(k)).join(',') + ' | steps: ' + ops.join(' ');
}
