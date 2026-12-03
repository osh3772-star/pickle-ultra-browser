#!/usr/bin/env node
// nl-run.mjs — one thin gate in front of a browser job.
//
//   nl-run.sh "<instruction>" --url <url> [options]
//
// The rule it implements (two lines, the caller's own words):
//   1. a site skill exists for the host  -> run that plan  (route=script)
//   2. no skill, and a model is configured -> let the model plan, run the plan
//                                            (route=llm)
//   3. otherwise                          -> the default chain (route=chain)
//
// "Configured" means three things the caller sets outside this tree, never in
// it: a base URL, a model name, and an environment variable NAME that holds the
// key (so the key itself stays in the environment or in the git-ignored
// config.env). Nothing here prints, logs or stores the key; a request body and
// a key never reach stdout.
//
// The model is a JUDGE, not a driver: it sees the page text and a compact
// outline, and may only answer with steps that pass bin/nl-plan.mjs — six
// commands the harness already had, same origin, no sign-in/checkout paths,
// no click/type unless --allow-actions. A refused plan is named (F-PLAN), not
// repaired by guessing.
//
// Output (stdout): a `route=` line, then the step results, then ONE verdict
// line in the tree's style, then the JSON object when --json is given.
//   %%NL%% status=ok|fail code=<F-*> route=<..> steps=<n> replans=<n>
//          read=<l0|l1>:<code> read_ms= plan_ms= exec_ms= total_ms=
import { spawn } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  buildPrompt, parsePlan, validatePlan, stepArgv, describeStep, SYSTEM_PROMPT,
  DEFAULT_MAX_STEPS, MAX_ANSWER,
} from './nl-plan.mjs';
import { maskUrl } from './url-mask.mjs';

// A URL printed or stored by this gate never carries a credential query value
// (the tree's own rule, bin/url-mask.mjs); execution uses the real one.
const shown = (u) => maskUrl(u).url;

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = dirname(HERE);
const TMP = process.env.TMPDIR || tmpdir();
const T0 = Date.now();
const VERSION = 1;

const cfg = (k, d = '') => String(process.env[k] ?? d).trim();
const int = (v, d) => {
  const n = Number.parseInt(String(v ?? ''), 10);
  return Number.isFinite(n) && n > 0 ? n : d;
};

const USAGE = `nl-run — one gate before a browser job: skill, model plan, or chain

usage:
  bin/nl-run.sh "<instruction>" --url <url> [options]

options:
  --url URL              the page the instruction is about (required)
  --skills-dir DIR       where site skills live (default: $PICKLE_ULTRA_SKILLS_DIR or ./skills)
  --skill-id ID          use this skill instead of detecting one from the host
  --no-llm               never call a model (skill or chain only)
  --allow-actions        let a plan click and type (default: read-only steps)
  --max-steps N          plan size limit for the model (default ${DEFAULT_MAX_STEPS})
  --max-page-chars N     page text sent to the model (default $PU_LLM_MAX_PAGE_CHARS or 6000)
  --timeout-ms N         one model call (default $PU_LLM_TIMEOUT_MS or 90000)
  --dry-run              print the route decision only; nothing runs
  --json                 print the result as one JSON object
  --timing               add the timing fields (always on in the %%NL%% line)
  --help

A model is configured by three settings in the environment or config.env:
  PU_LLM_BASE_URL     OpenAI-compatible base, e.g. https://host/v1
  PU_LLM_MODEL        model name the endpoint accepts
  PU_LLM_KEY_ENV      NAME of the environment variable that holds the key
                      (default PU_LLM_KEY). The key itself is never written here.

route=script  a site skill (skills/<host>/skill.json) ran; route=llm  a model
planned and the steps ran; route=chain  bin/chain.sh read ran. Exit codes:
0 ok, 2 usage, 3/4/5 the chain's hand-over codes, 10 F-PLAN, 11 F-LLM,
12 F-READ, 1 other failure.`;

function usage(code = 2) {
  (code === 0 ? process.stdout : process.stderr).write(USAGE + '\n');
  process.exit(code);
}

function parseArgs(argv) {
  const o = {
    instruction: '', url: '', skillsDir: '', skillId: '', noLlm: false,
    allowActions: false, dryRun: false, json: false, timing: false,
    maxSteps: DEFAULT_MAX_STEPS, maxPageChars: int(cfg('PU_LLM_MAX_PAGE_CHARS'), 6000),
    timeoutMs: int(cfg('PU_LLM_TIMEOUT_MS'), 90000),
  };
  const takesValue = { '--url': 'url', '--skills-dir': 'skillsDir', '--skill-id': 'skillId' };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--help' || a === '-h') usage(0);
    else if (a === '--no-llm') o.noLlm = true;
    else if (a === '--allow-actions') o.allowActions = true;
    else if (a === '--dry-run') o.dryRun = true;
    else if (a === '--json') o.json = true;
    else if (a === '--timing') o.timing = true;
    else if (a === '--max-steps') o.maxSteps = int(argv[++i], DEFAULT_MAX_STEPS);
    else if (a === '--max-page-chars') o.maxPageChars = int(argv[++i], 8000);
    else if (a === '--timeout-ms') o.timeoutMs = int(argv[++i], 30000);
    else if (Object.prototype.hasOwnProperty.call(takesValue, a)) o[takesValue[a]] = argv[++i] ?? '';
    else if (a.startsWith('-')) { process.stderr.write('nl-run: unknown option ' + a + '\n'); usage(2); }
    else if (!o.instruction) o.instruction = a;
    else { process.stderr.write('nl-run: unexpected argument ' + a + '\n'); usage(2); }
  }
  if (!o.url) usage(2);
  if (!/^https?:\/\//i.test(o.url)) { process.stderr.write('nl-run: --url must be http(s)\n'); usage(2); }
  return o;
}

// ---- config: what the caller set, never what this tree holds ---------------
// A key may sit in the environment, or in a file the caller names — one place
// the key already lives (a shell profile, a bootstrap .env), so the gate does
// not ask anyone to copy it into a second one. Only the named variable is read,
// it stays in memory, and neither its value nor the file's contents are ever
// printed.
function keyFromEnvFile(file, name) {
  if (!file) return '';
  let text = '';
  try { text = readFileSync(file, { encoding: 'utf8' }); } catch { return ''; }
  const want = String(name);
  for (const raw of text.split('\n')) {
    const line = raw.replace(/\r$/, '').trim();
    if (!line || line.startsWith('#')) continue;
    const m = /^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$/.exec(line);
    if (!m || m[1] !== want) continue;
    let v = m[2].trim();
    if ((v.startsWith('"') && v.endsWith('"')) || (v.startsWith("'") && v.endsWith("'"))) v = v.slice(1, -1);
    return v;
  }
  return '';
}

function llmConfig() {
  const baseUrl = cfg('PU_LLM_BASE_URL').replace(/\/+$/, '');
  const model = cfg('PU_LLM_MODEL');
  const keyEnv = cfg('PU_LLM_KEY_ENV') || 'PU_LLM_KEY';
  const key = process.env[keyEnv] || keyFromEnvFile(cfg('PU_LLM_KEY_ENV_FILE'), keyEnv);
  const missing = [];
  if (!baseUrl) missing.push('PU_LLM_BASE_URL');
  if (!model) missing.push('PU_LLM_MODEL');
  if (!key) missing.push(keyEnv);
  return { baseUrl, model, keyEnv, key, ready: missing.length === 0, missing };
}

// ---- small process helper --------------------------------------------------
function runProcess(exe, args, opts = {}) {
  return new Promise((resolve) => {
    const started = Date.now();
    let stdout = '';
    let stderr = '';
    let child;
    try {
      child = spawn(exe, args, { stdio: ['ignore', 'pipe', 'pipe'], env: process.env });
    } catch (e) {
      resolve({ code: 1, stdout: '', stderr: String(e && e.message || e), ms: 0, timedOut: false });
      return;
    }
    const cap = opts.cap || 4 * 1024 * 1024;
    const timer = setTimeout(() => {
      timedOut = true;
      try { child.kill('SIGKILL'); } catch { /* gone */ }
    }, opts.timeout || 120000);
    let timedOut = false;
    child.stdout.on('data', (b) => { if (stdout.length < cap) stdout += b.toString('utf8'); });
    child.stderr.on('data', (b) => { if (stderr.length < cap) stderr += b.toString('utf8'); });
    child.on('error', (e) => {
      clearTimeout(timer);
      resolve({ code: 1, stdout, stderr: stderr + String(e && e.message || e), ms: Date.now() - started, timedOut });
    });
    child.on('close', (code) => {
      clearTimeout(timer);
      resolve({ code: code === null ? 1 : code, stdout, stderr, ms: Date.now() - started, timedOut });
    });
  });
}

const VERDICT_RE = /^%%(?:CHAIN|NL)%%\s/;
function verdictOf(stdout) {
  const lines = String(stdout || '').split('\n').filter(Boolean);
  for (let i = lines.length - 1; i >= 0; i--) {
    if (VERDICT_RE.test(lines[i])) return lines[i];
  }
  return '';
}
const fieldOf = (line, name) => {
  const m = new RegExp('(?:^|\\s)' + name + '=([^\\s]*)').exec(line || '');
  return m ? m[1] : '';
};
const bodyOf = (stdout) => String(stdout || '').split('\n').filter((l) => l && !VERDICT_RE.test(l)).join('\n');

// ---- route decision --------------------------------------------------------
function skillDirectory(dir, id) {
  const candidate = join(dir, id, 'skill.json');
  return existsSync(candidate) ? join(dir, id) : null;
}

function findSkill(host, dir) {
  const ids = [host, host.replace(/^www\./, '')];
  for (const id of ids) {
    const d = skillDirectory(dir, id);
    if (d) return { id, dir: d };
  }
  return null;
}

// ---- page read: L0 first (no browser), L1 only when L0 could not read ------
async function readPage(url, opt) {
  const dir = mkdtempSync(join(TMP, 'nl-'));
  const htmlFile = join(dir, 'page.html');
  const l0 = await runProcess('bash', [join(HERE, 'fetch.sh'), url, '--html-out', htmlFile],
    { timeout: 60000, cap: 8 * 1024 * 1024 });
  const v0 = verdictOf(l0.stdout);
  const code0 = fieldOf(v0, 'code') || (l0.code === 0 ? '-' : 'F-NET');
  const ok0 = l0.code === 0 && fieldOf(v0, 'status') === 'ok';
  const base = { lane: 'l0', code: code0, ms: l0.ms, htmlFile: null, dir, text: '', chars: 0 };
  if (ok0) {
    base.text = bodyOf(l0.stdout).trim();
    base.chars = base.text.length;
    base.htmlFile = existsSync(htmlFile) ? htmlFile : null;
    // The same document, read the same way as the element list: text inside
    // nav/header/footer is left out here too, so the planner is not shown a
    // menu in the prose that the element list says is not there. The L0 text
    // stays as the fallback when this cannot run.
    const contentText = await contentTextOf(base.htmlFile);
    if (contentText.length >= 80) { base.text = contentText; base.chars = contentText.length; }
    return base;
  }
  // The tree hands a blocked (F-BOT/F-IP) or sign-in (F-AUTH) page to the
  // caller's own browser; the judge does not walk around that. An empty or
  // transport-failed L0 may still be a page a real browser can read.
  if (['F-AUTH', 'F-BOT', 'F-IP'].includes(code0)) {
    return { ...base, why: code0 };
  }
  const l1 = await runProcess('bash', [join(HERE, 'run.sh'), 'read', url],
    { timeout: 120000, cap: 8 * 1024 * 1024 });
  const v1 = verdictOf(l1.stdout);
  const code1 = fieldOf(v1, 'code') || (l1.code === 0 ? '-' : 'F-NET');
  const ok1 = l1.code === 0 && fieldOf(v1, 'status') === 'ok';
  const text = bodyOf(l1.stdout).trim();
  return {
    lane: 'l1', code: code1, ms: l0.ms + l1.ms, htmlFile: null, dir,
    text, chars: text.length, why: ok1 ? '' : code1, l0: code0,
  };
}

async function contentTextOf(htmlFile) {
  if (!htmlFile) return '';
  let html;
  try { html = readFileSync(htmlFile, { encoding: 'utf8' }); } catch { return ''; }
  return new Promise((resolve) => {
    let out = '';
    let child;
    try {
      child = spawn('python3', [join(HERE, 'page-outline.py'), '--text'], { stdio: ['pipe', 'pipe', 'ignore'] });
    } catch { resolve(''); return; }
    const timer = setTimeout(() => { try { child.kill('SIGKILL'); } catch { /* gone */ } resolve(out); }, 20000);
    child.stdout.on('data', (b) => { if (out.length < 400000) out += b.toString('utf8'); });
    child.on('error', () => { clearTimeout(timer); resolve(''); });
    child.on('close', () => { clearTimeout(timer); resolve(out.trim()); });
    try { child.stdin.end(html.slice(0, 3 * 1024 * 1024)); } catch { /* closed */ }
  });
}

async function outlineOf(htmlFile) {
  if (!htmlFile) return '';
  let html;
  try { html = readFileSync(htmlFile, { encoding: 'utf8' }); } catch { return ''; }
  if (!html) return '';
  return new Promise((resolve) => {
    let out = '';
    let child;
    try {
      child = spawn('python3', [join(HERE, 'page-outline.py'), '--max-lines', '200', '--keep-chrome'], { stdio: ['pipe', 'pipe', 'ignore'] });
    } catch { resolve(''); return; }
    const timer = setTimeout(() => { try { child.kill('SIGKILL'); } catch { /* gone */ } resolve(out); }, 20000);
    child.stdout.on('data', (b) => { if (out.length < 200000) out += b.toString('utf8'); });
    child.on('error', () => { clearTimeout(timer); resolve(''); });
    child.on('close', () => { clearTimeout(timer); resolve(out.trim()); });
    try { child.stdin.end(html.slice(0, 3 * 1024 * 1024)); } catch { /* closed */ }
  });
}

// ---- the model call --------------------------------------------------------
function endpointOf(baseUrl) {
  return /\/chat\/completions$/.test(baseUrl) ? baseUrl : baseUrl + '/chat/completions';
}

async function callModel(prompt, llm, opt) {
  const started = Date.now();
  const body = JSON.stringify({
    model: llm.model,
    messages: [
      { role: 'system', content: SYSTEM_PROMPT(maxStepsOf(opt)) },
      { role: 'user', content: prompt },
    ],
    temperature: 0,
    max_tokens: int(cfg('PU_LLM_MAX_TOKENS'), 1500),
    stream: false,
  });
  let last = { ok: false, status: 0, error: 'not_called', content: '', ms: 0, usage: null };
  for (let attempt = 0; attempt < 2; attempt++) {
    let res;
    try {
      res = await fetch(endpointOf(llm.baseUrl), {
        method: 'POST',
        headers: { 'content-type': 'application/json', authorization: 'Bearer ' + llm.key },
        body,
        signal: AbortSignal.timeout(opt.timeoutMs),
      });
    } catch (e) {
      last = { ok: false, status: 0, error: (e && e.name === 'TimeoutError') ? 'timeout' : 'network', content: '', ms: Date.now() - started, usage: null };
      if (attempt === 0) continue;
      return last;
    }
    const text = await res.text().catch(() => '');
    if (res.ok) {
      let data = null;
      try { data = JSON.parse(text); } catch { /* kept below */ }
      const choice = data && Array.isArray(data.choices) ? data.choices[0] : null;
      const content = choice && choice.message ? String(choice.message.content ?? '') : '';
      const refusal = choice && choice.message ? String(choice.message.refusal ?? '') : '';
      if (!content) {
        // A reply that used its whole budget thinking and never reached the
        // answer is named as such: it is not an empty page or a bad endpoint,
        // and retrying the same size would spend the same budget again.
        const why = choice && choice.finish_reason === 'length' ? 'truncated' : 'empty_reply';
        last = { ok: false, status: res.status, error: why + (refusal ? ':' + refusal.slice(0, 120) : ''), content: '', ms: Date.now() - started, usage: data ? data.usage : null };
        return last;
      }
      return { ok: true, status: res.status, error: '', content, ms: Date.now() - started, usage: data ? data.usage : null };
    }
    last = { ok: false, status: res.status, error: 'http_' + res.status, content: '', ms: Date.now() - started, usage: null, detail: text.slice(0, 300) };
    // One retry, and only for the two answers that mean "later": a rate limit
    // or a server-side fault. A 400 (bad model name) is not retried.
    if (!(res.status === 429 || res.status >= 500) || attempt === 1) return last;
    const ra = Number.parseInt(res.headers.get('retry-after') || '', 10);
    await new Promise((r) => setTimeout(r, Math.min(Number.isFinite(ra) && ra > 0 ? ra * 1000 : 800, 3000)));
  }
  return last;
}

// The system prompt names the plan-size limit; the module keeps the text.
function maxStepsOf(opt) { return Math.min(opt.maxSteps, 12); }

// ---- one step, through bin/run.sh ------------------------------------------
function extractRows(stdout) {
  const text = bodyOf(stdout).trim();
  const start = text.indexOf('[');
  const end = text.lastIndexOf(']');
  if (start < 0 || end <= start) return null;
  try {
    const rows = JSON.parse(text.slice(start, end + 1));
    return Array.isArray(rows) ? rows : null;
  } catch { return null; }
}

function stepResult(step, out) {
  const verdict = verdictOf(out.stdout);
  // No verdict line at all is only legitimate for a test executor (PU_NL_EXECUTOR);
  // then exit 0 is the whole answer. The real bin/run.sh always prints one.
  const ok = out.code === 0 && (!verdict || fieldOf(verdict, 'status') === 'ok');
  const row = { cmd: step.cmd, ok, code: fieldOf(verdict, 'code') || (ok ? '-' : 'F-STEP'), ms: out.ms };
  if (out.timedOut) row.code = 'F-TIMEOUT';
  if (step.cmd === 'extract') {
    let rows = ok ? extractRows(out.stdout) : null;
    if (Array.isArray(rows) && step.contains) {
      const needle = step.contains.toLowerCase();
      rows = rows.filter((r) => String((r && (r.text || r.href)) || '').toLowerCase().includes(needle));
    }
    row.rows = Array.isArray(rows) ? rows.length : 0;
    row.data = (rows || []).slice(0, 50);
  } else if (step.cmd === 'read' || step.cmd === 'open') {
    const text = bodyOf(out.stdout).trim();
    row.chars = text.length;
    if (step.cmd === 'read') row.text = text.slice(0, 2000);
  } else if (!ok && out.stderr) {
    row.detail = String(out.stderr).trim().split('\n').slice(-2).join(' ').slice(0, 200);
  }
  if (!ok && !row.detail) row.detail = verdict.slice(0, 200) || ('exit ' + out.code);
  return row;
}

async function runStep(step, opt) {
  const exe = process.env.PU_NL_EXECUTOR || join(HERE, 'run.sh');
  const out = await runProcess(exe, stepArgv(step), { timeout: 150000, cap: 8 * 1024 * 1024 });
  return stepResult(step, out);
}

// ---- verdict line ----------------------------------------------------------
function printVerdict(f) {
  const bits = ['status=' + (f.ok ? 'ok' : 'fail'), 'code=' + (f.code || '-'), 'route=' + f.route];
  for (const [k, v] of Object.entries(f.extra || {})) if (v !== '' && v !== undefined) bits.push(k + '=' + v);
  bits.push('total_ms=' + (Date.now() - T0));
  console.log('%%NL%% ' + bits.join(' '));
}

function finish(o) {
  if (o.json) console.log(JSON.stringify(o.result));
  process.exit(o.code);
}

// ---- main ------------------------------------------------------------------
const opt = parseArgs(process.argv.slice(2));
const url = opt.url;
const host = (() => { try { return new URL(url).host; } catch { return ''; } })();
const skillsDir = opt.skillsDir || cfg('PICKLE_ULTRA_SKILLS_DIR') || join(ROOT, 'skills');
const llm = llmConfig();

let skill = null;
if (opt.skillId) {
  const d = skillDirectory(skillsDir, opt.skillId);
  skill = d ? { id: opt.skillId, dir: d } : null;
} else if (host) {
  skill = findSkill(host, skillsDir);
}

let route;
let reason;
if (skill) { route = 'script'; reason = 'skill'; }
else if (!opt.noLlm && llm.ready) { route = 'llm'; reason = 'model'; }
else {
  route = 'chain';
  reason = opt.noLlm ? 'no_llm_requested' : (llm.missing.includes(cfg('PU_LLM_KEY_ENV') || 'PU_LLM_KEY') ? 'no_key' : 'no_model_config');
}

console.log('route=' + route + ' reason=' + reason + (skill ? ' skill=' + skill.id : '') + ' url=' + shown(url));

if (opt.dryRun) {
  printVerdict({ ok: true, code: '-', route, extra: { reason, planned: 0 } });
  finish({ code: 0, json: opt.json, result: { ok: true, route, reason, skill: skill ? skill.id : null, llm_ready: llm.ready } });
}

// ---- route=script ----------------------------------------------------------
if (route === 'script') {
  const args = [join(HERE, 'plan-replay.mjs'), skill.id, '--skills-dir', skillsDir];
  const out = await runProcess(process.execPath, args, { timeout: 240000, cap: 8 * 1024 * 1024 });
  const text = out.stdout.trim();
  if (text) console.log(text);
  if (out.stderr.trim()) process.stderr.write(out.stderr);
  let parsed = null;
  try { parsed = JSON.parse(text.split('\n').filter(Boolean).pop()); } catch { /* below */ }
  const ok = Boolean(parsed && parsed.ok) && out.code === 0;
  const failure = parsed && parsed.failure ? String(parsed.failure) : '';
  // A skill that fails its own pre-flight is not a judgement the model should
  // paper over silently; it is reported, and the model route is offered only
  // when the caller configured one.
  const unusable = !ok && /^(precondition_failed|skill_|plan_)/.test(failure);
  if (unusable && !opt.noLlm && llm.ready) {
    console.log('route=llm reason=skill_unusable skill=' + skill.id + ' failure=' + failure);
    route = 'llm';
  } else {
    printVerdict({ ok, code: ok ? '-' : (unusable ? 'F-SKILL' : 'F-STEP'), route: 'script', extra: { skill: skill.id, elapsed: out.ms } });
    finish({ code: ok ? 0 : 1, json: opt.json, result: { ok, route: 'script', skill: skill.id, failure, result: parsed } });
  }
}

// ---- route=chain -----------------------------------------------------------
if (route === 'chain') {
  const out = await runProcess('bash', [join(HERE, 'chain.sh'), 'read', url], { timeout: 240000, cap: 8 * 1024 * 1024 });
  process.stdout.write(out.stdout);
  if (out.stderr.trim()) process.stderr.write(out.stderr);
  const verdict = verdictOf(out.stdout);
  const ok = fieldOf(verdict, 'status') === 'ok';
  printVerdict({ ok, code: fieldOf(verdict, 'code') || '-', route: 'chain', extra: { next: fieldOf(verdict, 'next') || '' } });
  finish({ code: out.code, json: opt.json, result: { ok, route: 'chain', code: fieldOf(verdict, 'code'), next: fieldOf(verdict, 'next') } });
}

// ---- route=llm -------------------------------------------------------------
const metrics = { readMs: 0, planMs: 0, execMs: 0 };
const page = await readPage(url, opt);
metrics.readMs = page.ms;
const readOk = page.text.length > 0 && !['F-AUTH', 'F-BOT', 'F-IP'].includes(page.code);
if (!readOk) {
  printVerdict({ ok: false, code: page.code || 'F-READ', route: 'llm', extra: { read: page.lane + ':' + page.code } });
  finish({
    code: 12, json: opt.json,
    result: { ok: false, route: 'llm', code: page.code || 'F-READ', stage: 'read', lane: page.lane, url: shown(url) },
  });
}

const outline = await outlineOf(page.htmlFile);
const textCut = page.text.length > opt.maxPageChars;
const promptBase = {
  url: shown(url), instruction: opt.instruction || '(no instruction: describe the page)',
  title: (outline.match(/^title\t(.*)$/m) || [, ''])[1],
  text: page.text, textCut, outline,
  maxPageChars: opt.maxPageChars, maxOutlineChars: 4000, maxSteps: maxStepsOf(opt), allowActions: opt.allowActions,
};

let plan = { steps: [], answer: '', reason: '' };
let planErrors = [];
let replans = 0;
let lastFailure = '';

for (let turn = 0; turn < 2; turn++) {
  const prompt = turn === 0 ? buildPrompt(promptBase)
    : buildPrompt(promptBase) + '\n\nYOUR PREVIOUS PLAN WAS REFUSED OR FAILED\n' + lastFailure +
      '\nReturn a corrected plan under the same rules.';
  const call = await callModel(prompt, llm, opt);
  metrics.planMs += call.ms;
  if (!call.ok) {
    printVerdict({ ok: false, code: 'F-LLM', route: 'llm', extra: { http: call.status, why: call.error } });
    finish({
      code: 11, json: opt.json,
      result: { ok: false, route: 'llm', code: 'F-LLM', stage: 'plan', http: call.status, why: call.error, url: shown(url), metrics },
    });
  }
  const parsed = parsePlan(call.content);
  if (parsed.error) {
    lastFailure = 'The reply was not one JSON object (' + parsed.error + '). Reply with JSON only.';
    if (turn === 0) { planErrors = [parsed.error]; replans++; continue; }
    printVerdict({ ok: false, code: 'F-PLAN', route: 'llm', extra: { why: parsed.error } });
    finish({ code: 10, json: opt.json, result: { ok: false, route: 'llm', code: 'F-PLAN', stage: 'plan', why: parsed.error, url: shown(url), metrics } });
  }
  const checked = validatePlan(parsed.plan, { url, maxSteps: opt.maxSteps, allowActions: opt.allowActions });
  if (checked.errors.length) {
    planErrors = checked.errors;
    lastFailure = 'Refused: ' + checked.errors.slice(0, 6).join(', ');
    if (turn === 0) { replans++; continue; }
    printVerdict({ ok: false, code: 'F-PLAN', route: 'llm', extra: { why: planErrors.slice(0, 3).join(',') } });
    finish({
      code: 10, json: opt.json,
      result: { ok: false, route: 'llm', code: 'F-PLAN', stage: 'plan', errors: planErrors, url: shown(url), metrics: { ...metrics, totalMs: Date.now() - T0 } },
    });
  }
  plan = { steps: checked.steps, answer: String(parsed.plan.answer || '').slice(0, MAX_ANSWER), reason: String(parsed.plan.reason || '').slice(0, 300) };
  break;
}

const results = [];
let failed = null;
for (const step of plan.steps) {
  const r = await runStep(step, opt);
  metrics.execMs += r.ms;
  results.push(r);
  console.log('step=' + results.length + ' ' + describeStep(step) + ' status=' + (r.ok ? 'ok' : 'fail') +
    (r.rows !== undefined && step.cmd === 'extract' ? ' rows=' + r.rows : '') + ' ms=' + r.ms);
  if (!r.ok) { failed = { index: results.length - 1, step, result: r }; break; }
}

if (failed) {
  // One re-plan with the failing step and its verdict line. If the second plan
  // fails too, the gate says so: a model that cannot state a working plan is a
  // fact about the site, not something to retry until it looks right.
  replans++;
  const feedback = 'Step ' + (failed.index + 1) + ' (' + describeStep(failed.step) + ') failed: ' + String(failed.result.detail || failed.result.code).slice(0, 200);
  const prompt = buildPrompt(promptBase) + '\n\nYOUR PREVIOUS PLAN FAILED\n' + feedback + '\nReturn a corrected plan under the same rules.';
  const call = await callModel(prompt, llm, opt);
  metrics.planMs += call.ms;
  let repaired = null;
  if (call.ok) {
    const parsed = parsePlan(call.content);
    if (!parsed.error) {
      const checked = validatePlan(parsed.plan, { url, maxSteps: opt.maxSteps, allowActions: opt.allowActions });
      if (!checked.errors.length) repaired = { steps: checked.steps, answer: String(parsed.plan.answer || '').slice(0, MAX_ANSWER) };
      else lastFailure = checked.errors.join(', ');
    } else lastFailure = parsed.error;
  }
  if (!repaired) {
    printVerdict({ ok: false, code: 'F-PLAN', route: 'llm', extra: { step: failed.index + 1, why: lastFailure || failed.result.code } });
    finish({
      code: 10, json: opt.json,
      result: {
        ok: false, route: 'llm', code: 'F-PLAN', stage: 'exec', replans,
        failed_step: failed.index + 1, why: feedback, results, url: shown(url),
        metrics: { ...metrics, totalMs: Date.now() - T0 },
      },
    });
  }
  plan = { steps: repaired.steps, answer: repaired.answer || plan.answer };
  const rows = [];
  let second = null;
  for (const step of plan.steps) {
    const r = await runStep(step, opt);
    metrics.execMs += r.ms;
    rows.push(r);
    console.log('replan step=' + rows.length + ' ' + describeStep(step) + ' status=' + (r.ok ? 'ok' : 'fail') +
      (r.rows !== undefined && step.cmd === 'extract' ? ' rows=' + r.rows : ''));
    if (!r.ok) { second = { step, result: r }; break; }
  }
  results.length = 0;
  results.push(...rows);
  if (second) {
    printVerdict({ ok: false, code: 'F-PLAN', route: 'llm', extra: { replans, why: 'second_plan_failed' } });
    finish({
      code: 10, json: opt.json,
      result: {
        ok: false, route: 'llm', code: 'F-PLAN', stage: 'exec', replans, results,
        why: describeStep(second.step) + ' ' + String(second.result.detail || second.result.code).slice(0, 200),
        url: shown(url), metrics: { ...metrics, totalMs: Date.now() - T0 },
      },
    });
  }
}

// What the caller gets is the fields, not the page: a row per step, plus the
// model's own answer when it gave one.
const data = results.filter((r) => Array.isArray(r.data) && r.data.length).map((r) => r.data);
const ok = results.every((r) => r.ok);
const result = {
  ok,
  route: 'llm',
  code: ok ? '-' : 'F-STEP',
  url: shown(url),
  answer: plan.answer || undefined,
  reason: plan.reason || undefined,
  steps: results.map((r) => ({ cmd: r.cmd, ok: r.ok, rows: r.rows, chars: r.chars, text: r.text })),
  data: data.length ? (data.length === 1 ? data[0] : data) : undefined,
  read: { lane: page.lane, code: page.code, chars: page.chars, cut: textCut, outline: outline ? outline.split('\n').length : 0 },
  plan: { steps: results.length, replans, model_turns: 1 + replans },
  metrics: { ...metrics, totalMs: Date.now() - T0 },
};
if (plan.answer) console.log('answer: ' + plan.answer.replace(/\s+/g, ' ').slice(0, 500));
printVerdict({
  ok, code: result.code, route: 'llm',
  extra: {
    steps: results.length, replans, read: page.lane + ':' + page.code, chars: page.chars,
    read_ms: metrics.readMs, plan_ms: metrics.planMs, exec_ms: metrics.execMs,
  },
});
try { rmSync(page.dir, { recursive: true, force: true }); } catch { /* tmp */ }
finish({ code: ok ? 0 : 1, json: opt.json, result });
