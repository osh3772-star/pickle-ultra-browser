#!/usr/bin/env node
// plan-schema-cases.mjs — the plan format rule, browser-free (P-77 port, 20차)
//
//   node tests/plan-schema-cases.mjs
//
// Runs the REAL module (bin/plan-schema.mjs), not a copy. Every case is the rule
// the refusal exists for: a key this runner does not read, or a value of the
// wrong type, must be named — not dropped on the floor while the step runs with
// a default its author never chose. tests/test-plan-schema.sh also drives the
// same refusal end to end through plan-replay (no Chrome).
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { checkPlanSchema, schemaSummary } from '../bin/plan-schema.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = dirname(HERE);

let NP = 0;
let NF = 0;
const ok = (name, why) => { NP++; console.log(`PASS  ${name.padEnd(30)} ${why}`); };
const no = (name, why) => { NF++; console.log(`FAIL  ${name.padEnd(30)} ${why}`); };

const base = (over = {}) => ({
  schemaVersion: 1, planId: 'p.test', origin: 'https://example.test', riskClass: 'READ_ONLY',
  steps: [{ id: 'a', op: 'goto', url: '/' }],
  ...over,
});
const errs = (plan) => checkPlanSchema(plan).errors;
const has = (plan, frag) => errs(plan).some((e) => e.includes(frag));

// ---- 1. what this tree defines passes ---------------------------------------
{
  const good = base({
    parameters: { ids: [1, 2] },
    postconditions: [{ type: 'all_steps_ok' }],
    page_fingerprint: 'ax1-abc',
    notes: 'documentation is allowed',
    steps: [
      { id: 'g', op: 'goto', url: '/', foreach: 'ids', comment: 'ok' },
      { id: 'a', op: 'auth_check', signal: 'session' },
      { id: 'f', op: 'fetch_extract', url: '/{id}', extractor: 'page', params: { k: 'v' }, concurrency: 4 },
    ],
  });
  errs(good).length === 0 ? ok('defined-plan', 'no errors') : no('defined-plan', errs(good).join(' '));
}
{
  // The three ops this tree has, and the fields each really reads.
  const opt = (s) => errs(base({ steps: [s] }));
  const cases = [
    ['goto url foreach', { id: 'x', op: 'goto', url: '/', foreach: 'ids' }, 0],
    ['auth_check signal', { id: 'x', op: 'auth_check', signal: 'session' }, 0],
    ['fetch params+concurrency', { id: 'x', op: 'fetch_extract', url: '/', extractor: 'p', params: {}, concurrency: 2 }, 0],
  ];
  let bad = 0;
  for (const [n, s, want] of cases) {
    const got = opt(s).length;
    if (got !== want) { bad++; no('op-' + n, `${got} error(s): ${opt(s).join(' ')}`); }
  }
  if (!bad) ok('ops', 'goto · auth_check · fetch_extract all described');
}

// ---- 2. an unknown key is refused, not dropped -------------------------------
{
  has(base({ plan_stage: 1 }), 'plan_unknown_key:plan_stage')
    ? ok('plan-unknown-key', 'plan_unknown_key:plan_stage')
    : no('plan-unknown-key', errs(base({ plan_stage: 1 })).join(' '));
}
{
  // Measured shape: `limt` (a typo of a cap) ran with the default.
  has(base({ steps: [{ id: 'f', op: 'fetch_extract', url: '/', extractor: 'p', limt: 50 }] }), 'step_f_unknown_key:limt')
    ? ok('step-unknown-key', 'step_f_unknown_key:limt')
    : no('step-unknown-key', 'typo key accepted');
}
{
  // Measured shape: `signals` instead of `signal` — the signal check silently off.
  has(base({ steps: [{ id: 'a', op: 'auth_check', signals: 'session' }] }), 'step_a_unknown_key:signals')
    ? ok('typo-signal', 'step_a_unknown_key:signals')
    : no('typo-signal', 'signals accepted');
}
{
  // A key that belongs to another op is unknown for this one.
  has(base({ steps: [{ id: 'g', op: 'goto', url: '/', extractor: 'p' }] }), 'step_g_unknown_key:extractor')
    ? ok('cross-op-key', 'extractor on goto refused')
    : no('cross-op-key', 'extractor on goto accepted');
}
{
  // Documentation keys are the one exception, on the plan and on a step.
  const d = base({ description: 'd', comment: 'c', steps: [{ id: 'g', op: 'goto', url: '/', notes: 'n' }] });
  errs(d).length === 0 ? ok('doc-keys', 'notes/description/comment allowed') : no('doc-keys', errs(d).join(' '));
}

// ---- 3. a wrong type is refused, not coerced --------------------------------
{
  has(base({ schemaVersion: '1' }), 'plan_schema_version_unsupported')
    ? ok('schema-version-type', 'string "1" refused')
    : no('schema-version-type', 'schemaVersion "1" accepted');
}
{
  has(base({ schemaVersion: 2 }), 'plan_schema_version_unsupported:number:2')
    ? ok('schema-version-value', 'version 2 refused')
    : no('schema-version-value', 'version 2 accepted');
}
{
  has(base({ parameters: ['a'] }), 'plan_parameters_not_an_object')
    ? ok('parameters-type', 'array refused')
    : no('parameters-type', 'array accepted');
}
{
  // `true` is not a count: Number(true) === 1, which is what made it pass a range check.
  has(base({ steps: [{ id: 'f', op: 'fetch_extract', url: '/', extractor: 'p', concurrency: true }] }), 'concurrency_not_an_integer')
    ? ok('concurrency-bool', 'true refused')
    : no('concurrency-bool', 'true accepted');
}
{
  has(base({ steps: [{ id: 'f', op: 'fetch_extract', url: '/', extractor: 'p', concurrency: '4' }] }), 'concurrency_not_an_integer')
    ? ok('concurrency-string', '"4" refused')
    : no('concurrency-string', '"4" accepted');
}
{
  has(base({ steps: [{ id: 'g', op: 'goto', url: { a: 1 } }] }), 'url_not_a_string')
    ? ok('url-type', 'object url refused')
    : no('url-type', 'object url accepted');
}
{
  has(base({ steps: [{ id: 'f', op: 'fetch_extract', url: '/', extractor: 'p', params: [1] }] }), 'params_not_an_object')
    ? ok('params-type', 'array refused')
    : no('params-type', 'array accepted');
}
{
  has(base({ steps: [{ id: 'a', op: 'auth_check', signal: 1 }] }), 'signal_not_a_string')
    ? ok('signal-type', 'number refused')
    : no('signal-type', 'number accepted');
}

// ---- 4. foreach: a name, and only where expansion happens -------------------
{
  has(base({ steps: [{ id: 'a', op: 'auth_check', signal: 'session', foreach: 'ids' }] }), 'foreach_not_supported:auth_check')
    ? ok('foreach-op', 'auth_check refuses foreach')
    : no('foreach-op', 'foreach on auth_check accepted');
}
{
  has(base({ steps: [{ id: 'g', op: 'goto', url: '/', foreach: 42 }] }), 'foreach_not_a_name')
    ? ok('foreach-type', '42 refused')
    : no('foreach-type', '42 accepted');
}

// ---- 5. range warnings are said, not fatal ---------------------------------
{
  const r = checkPlanSchema(base({ steps: [{ id: 'f', op: 'fetch_extract', url: '/', extractor: 'p', concurrency: 99 }] }));
  (r.errors.length === 0 && r.warnings.some((w) => w.includes('concurrency_out_of_range')))
    ? ok('range-warning', '99 is a warning, not an error')
    : no('range-warning', JSON.stringify(r));
}

// ---- 6. a plan that is not an object ---------------------------------------
{
  for (const [n, v] of [['null', null], ['array', []], ['string', 'x']]) {
    checkPlanSchema(v).errors[0] === 'plan_not_an_object:' + (v === null ? 'null' : Array.isArray(v) ? 'array' : 'string')
      ? ok('not-object-' + n, 'refused with its type')
      : no('not-object-' + n, JSON.stringify(checkPlanSchema(v)));
  }
}

// ---- 7. the summary names what this build defines ---------------------------
{
  const s = schemaSummary();
  (s.includes('goto(id,op,url,foreach)') && s.includes('auth_check(id,op,signal)') && s.includes('fetch_extract(') && s.includes('page_fingerprint'))
    ? ok('summary', s.slice(0, 120))
    : no('summary', s);
}

console.log(`----\nplan-schema-cases: ${NP} PASS / ${NF} FAIL`);
process.exit(NF === 0 ? 0 : 1);
