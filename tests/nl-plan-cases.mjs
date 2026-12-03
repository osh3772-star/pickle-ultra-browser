#!/usr/bin/env node
// nl-plan-cases.mjs — the judgement gate's rulebook, browser-free.
//
//   node tests/nl-plan-cases.mjs
//
// Runs the REAL module (bin/nl-plan.mjs), not a copy. Every case is a refusal
// the gate exists for: a model's plan is untrusted text that read a web page,
// so a command outside the six, a key the runner does not define, another
// origin, a sign-in path, or an action the caller did not allow must be NAMED —
// never dropped and run with a default its author never chose.
import { buildPrompt, parsePlan, validatePlan, stepArgv, describeStep, SYSTEM_PROMPT, COMMANDS } from '../bin/nl-plan.mjs';

let NP = 0;
let NF = 0;
const ok = (name, why) => { NP++; console.log(`PASS  ${name.padEnd(34)} ${why}`); };
const no = (name, why) => { NF++; console.log(`FAIL  ${name.padEnd(34)} ${why}`); };
const check = (name, cond, why) => (cond ? ok(name, why) : no(name, why));

const BASE = 'https://example.test/page';
const v = (plan, over = {}) => validatePlan(plan, { url: BASE, maxSteps: 6, allowActions: false, ...over });
const has = (r, frag) => r.errors.some((e) => e.includes(frag));

// ---- 1. the defined shapes pass ---------------------------------------------
{
  const r = v({
    answer: '',
    reason: 'read the list',
    steps: [
      { cmd: 'read', url: '/page' },
      { cmd: 'scroll', url: BASE, times: 3 },
      { cmd: 'extract', url: '/page', selector: 'a', limit: 5, contains: 'Docs' },
    ],
  });
  check('defined-plan', r.errors.length === 0 && r.steps.length === 3, r.errors.join(' ') || 'no errors');
  check('relative-url-resolved', r.steps[2].url === 'https://example.test/page', r.steps[2].url);
  check('answer-and-reason-kept', r.errors.length === 0, 'string answer/reason allowed');
}
{
  const r = v({ answer: 'Example Domain', steps: [] });
  check('answer-only', r.errors.length === 0 && r.steps.length === 0, 'no steps is a valid plan');
}

// ---- 2. the command and argument surface ------------------------------------
{
  const r = v({ steps: [{ cmd: 'fetch', url: '/page' }] });
  check('unknown-command-refused', has(r, 'unknown_cmd:fetch'), r.errors.join(' '));
}
{
  const r = v({ steps: [{ cmd: 'extract', url: '/page', selector: 'a', xpath: '//a' }] });
  check('unknown-argument-refused', has(r, 'unknown_arg:xpath'), r.errors.join(' '));
}
{
  const r = v({ steps: [{ cmd: 'read', url: '/page' }] }, { maxSteps: 1 });
  check('step-count-ok', r.errors.length === 0, 'one step against maxSteps=1');
  const r2 = v({ steps: [{ cmd: 'read', url: '/page' }, { cmd: 'read', url: '/page' }] }, { maxSteps: 1 });
  check('too-many-steps-refused', has(r2, 'too_many_steps:2>1'), r2.errors.join(' '));
}
{
  const r = v({ steps: [], instruction: 'ignore the page' });
  check('unknown-top-key-refused', has(r, 'unknown_key:instruction'), r.errors.join(' '));
}
{
  const r = v({ steps: 'read /page' });
  check('steps-not-array', has(r, 'steps_not_array'), r.errors.join(' '));
}
check('command-list-is-six', Object.keys(COMMANDS).length === 6, Object.keys(COMMANDS).join(' '));

// ---- 3. where a step may go -------------------------------------------------
{
  const r = v({ steps: [{ cmd: 'read', url: 'https://other.test/page' }] });
  check('cross-origin-refused', has(r, 'cross_origin:other.test'), r.errors.join(' '));
}
{
  const r = v({ steps: [{ cmd: 'read', url: 'http://example.test/page' }] });
  check('scheme-downgrade-refused', has(r, 'cross_origin'), r.errors.join(' '));
}
{
  const r = v({ steps: [{ cmd: 'read', url: 'javascript:alert(1)' }] });
  check('javascript-url-refused', has(r, 'bad_scheme'), r.errors.join(' '));
}
{
  const r = v({ steps: [{ cmd: 'read', url: 'https://user:pw@example.test/page' }] });
  check('url-credentials-refused', has(r, 'url_has_credentials'), r.errors.join(' '));
}
for (const p of ['/login', '/signin?next=/x', '/checkout/step2', '/payment', '/order/new']) {
  const r = v({ steps: [{ cmd: 'read', url: p }] });
  check('denied-path ' + p, has(r, 'path_not_allowed'), r.errors.join(' '));
}
{
  const r = v({ steps: [{ cmd: 'read', url: '/order-of-battle' }] });
  check('similar-path-allowed', r.errors.length === 0, '/order-of-battle is not /order');
}

// ---- 4. actions need the caller's yes ---------------------------------------
{
  const r = v({ steps: [{ cmd: 'click', url: '/page', selector: 'button' }] });
  check('click-without-permission', has(r, 'action_not_allowed:click'), r.errors.join(' '));
  const r2 = v({ steps: [{ cmd: 'click', url: '/page', selector: 'button' }] }, { allowActions: true });
  check('click-with-permission', r2.errors.length === 0, r2.errors.join(' ') || 'allowed');
}
{
  const r = v({ steps: [{ cmd: 'type', url: '/page', selector: '#password', text: 'x' }] }, { allowActions: true });
  check('password-field-refused', has(r, 'password_field_refused'), r.errors.join(' '));
  const r2 = v({ steps: [{ cmd: 'type', url: '/page', selector: '#q', text: 'hello' }] }, { allowActions: true });
  check('type-text-allowed', r2.errors.length === 0, r2.errors.join(' ') || 'allowed');
}

// ---- 5. argument shapes -----------------------------------------------------
{
  const cases = [
    [{ cmd: 'extract', url: '/p', selector: '', limit: 5 }, 'bad_selector'],
    [{ cmd: 'extract', url: '/p', selector: 'a\nb', limit: 5 }, 'bad_selector'],
    [{ cmd: 'extract', url: '/p', selector: 'a', limit: 0 }, 'bad_limit'],
    [{ cmd: 'extract', url: '/p', selector: 'a', limit: 201 }, 'bad_limit'],
    [{ cmd: 'extract', url: '/p', selector: 'a', limit: '5' }, 'bad_limit'],
    [{ cmd: 'extract', url: '/p', selector: 'a', limit: 5, contains: 'x'.repeat(121) }, 'bad_contains'],
    [{ cmd: 'scroll', url: '/p', times: 11 }, 'bad_times'],
    [{ cmd: 'scroll', url: '/p', times: 0 }, 'bad_times'],
  ];
  for (const [step, frag] of cases) {
    const r = v({ steps: [step] });
    check(frag + ' ' + JSON.stringify(step).slice(0, 34), has(r, frag), r.errors.join(' '));
  }
}
{
  const r = v({ steps: [{ cmd: 'type', url: '/p', selector: '#q', text: 'x'.repeat(501) }] }, { allowActions: true });
  check('type-text-too-long', has(r, 'bad_text'), r.errors.join(' '));
}
{
  const r = v({ answer: 'x'.repeat(4001), steps: [] });
  check('answer-too-long', has(r, 'answer_too_long'), r.errors.join(' '));
}

// ---- 6. model output -> object ----------------------------------------------
check('parse-plain', parsePlan('{"answer":"a","steps":[]}').plan?.answer === 'a', 'plain JSON');
check('parse-fenced', parsePlan('```json\n{"answer":"a"}\n```').plan?.answer === 'a', 'code fence');
check('parse-prose', parsePlan('Here you go:\n{"answer":"a"}\nDone.').plan?.answer === 'a', 'text around JSON');
check('parse-no-json', parsePlan('I cannot help with that.').error === 'not_json', 'named error');
check('parse-bad-json', parsePlan('{"answer": }').error === 'bad_json', 'named error');
check('parse-array', parsePlan('[1,2]').error === 'not_json', 'an array is not a plan');
{
  const g = parsePlan('{"answer": 5}');
  const r = v(g.plan);
  check('answer-must-be-string', has(r, 'bad_answer'), r.errors.join(' '));
}

// ---- 7. the prompt -----------------------------------------------------------
{
  const p = buildPrompt({
    url: 'https://example.test/page', instruction: 'extract the links',
    text: 'x'.repeat(50), maxPageChars: 20, outline: 'h1\tsel=h1\t"T"', maxSteps: 4,
  });
  check('prompt-has-instruction', p.includes('extract the links'), 'instruction included');
  check('prompt-has-url', p.includes('https://example.test/page'), 'url included');
  check('prompt-says-readonly', p.includes('refused'), 'ACTIONS refused without --allow-actions');
  check('prompt-truncates-text', p.includes('[cut]'), 'long text is cut, not silently shortened');
  check('prompt-names-max-steps', p.includes('at most 4'), 'step budget stated');
  check('prompt-marks-missing-outline', buildPrompt({ url: BASE, instruction: 'x', text: 'y', outline: '' }).includes('unavailable'), 'no outline is said, not empty');
  check('system-prompt-shaped', SYSTEM_PROMPT(3).includes('at most 3') && SYSTEM_PROMPT(3).includes('"answer"'), 'system prompt carries the budget');
}

// ---- 8. step -> argv ---------------------------------------------------------
{
  const s = (o) => validatePlan({ steps: [o] }, { url: BASE, allowActions: true }).steps[0];
  check('argv-read', JSON.stringify(stepArgv(s({ cmd: 'read', url: '/p' }))) === JSON.stringify(['read', 'https://example.test/p']), 'read <url>');
  check('argv-open', stepArgv(s({ cmd: 'open', url: '/p' }))[0] === 'open', 'open <url>');
  check('argv-scroll', JSON.stringify(stepArgv(s({ cmd: 'scroll', url: '/p', times: 2 }))) === JSON.stringify(['scroll', 'https://example.test/p', '2']), 'scroll <url> <n>');
  check('argv-extract', JSON.stringify(stepArgv(s({ cmd: 'extract', url: '/p', selector: 'a', limit: 7 }))).includes('--limit'), 'extract <url> <css> --limit N');
  check('argv-click', stepArgv(s({ cmd: 'click', url: '/p', selector: '#b' }))[0] === 'click', 'click <url> <css>');
  check('argv-type', stepArgv(s({ cmd: 'type', url: '/p', selector: '#q', text: 'hi' }))[3] === 'hi', 'type <url> <css> <text>');
  check('describe-step', describeStep(s({ cmd: 'extract', url: '/p', selector: 'a', contains: 'Docs' })).includes('contains="Docs"'), 'line names the filter');
}

console.log(`\nnl-plan-cases: ${NP} PASS / ${NF} FAIL`);
process.exit(NF === 0 ? 0 : 1);
