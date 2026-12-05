#!/usr/bin/env node
// vault-login.mjs — Read credentials from agent-vault inside the daemon process,
// fill/submit login forms via raw CDP without ever printing secrets, and if a
// CAPTCHA appears, keep the page alive and save a screenshot for user review.
import { connect } from 'node:net';
import { spawn } from 'node:child_process';
import { mkdirSync, openSync, writeFileSync, readFileSync, lstatSync, chmodSync, statSync, rmSync, utimesSync } from 'node:fs';
import { join, dirname, resolve } from 'node:path';
import { homedir } from 'node:os';

const HERE = dirname(new URL(import.meta.url).pathname);
const ROOT = dirname(HERE);
const VAULT_PY = process.env.PICKLE_ULTRA_VAULT || join(ROOT, 'agent-vault', 'vault.py');
const DAEMON = join(HERE, 'cdp-daemon.mjs');
const STATE_DIR =
  process.env.PICKLE_ULTRA_STATE_DIR ||
  process.env.MUSE_ULTRA_STATE_DIR ||
  join(ROOT, '.state') ||
  join(homedir(), '.local', 'share', 'pickle-ultra');
const SOCK = join(STATE_DIR, 'cdp-daemon.sock');

// ---------------------------------------------------------------- origin gate
// PUB-302/PUB-201: credentials are only ever typed into the host named by the
// vault entry (`site`), over https. Plain http is accepted for 127.0.0.1 /
// localhost only, so local fixtures work without weakening the rule. The same
// check runs inside the page script before the first fill, after every submit
// and before a `chp=` re-entry, because a redirect can move the page elsewhere.
const LOCAL_HOSTS = new Set(['127.0.0.1', 'localhost', '::1', '[::1]']);

function normSite(s) {
  return String(s || '').toLowerCase().trim().replace(/^\.+/, '').replace(/\.+$/, '');
}

// Returns null when this URL may receive the entry's credentials, else a
// short machine-readable reason.
function checkOrigin(raw, site) {
  let u;
  try { u = new URL(String(raw)); } catch { return 'bad_url'; }
  if (u.username || u.password) return 'credentials_in_url';
  const h = String(u.hostname || '').toLowerCase();
  const local = LOCAL_HOSTS.has(h);
  if (u.protocol !== 'https:' && !(u.protocol === 'http:' && local)) return 'insecure_scheme';
  const s = normSite(site);
  if (!s) return 'missing_site';
  if (h !== s && !h.endsWith('.' + s)) return 'host_mismatch';
  return null;
}

// URL as it may appear in output or a state file: query and fragment dropped.
// They can carry tokens (?token=…, #access_token=…); decisions always use the
// raw URL.
function sanitizeUrl(raw) {
  try {
    const u = new URL(String(raw));
    u.search = '';
    u.hash = '';
    return u.toString();
  } catch { return ''; }
}

// (na9 28차 P-119, ported 2026-12-05) `--help` is a question that succeeded here
// too — the rule P-108 set for the other entry points. The text is the one the
// argument contract already printed on a missing argument, kept in one place so a
// help request and a misuse cannot describe two different tools. An agent
// following `next=ultra-vault-login` types this file directly, so it is an entry
// point.
const USAGE = [
  'usage: vault-login.mjs <url> <vault-site> [--shot <path>] [--space <name>] [--id-sel <css>] [--pw-sel <css>] [--submit-sel <css>]',
  '   or: vault-login.mjs --captcha-answer <text> --space <name> [--shot <path>] [--captcha-sel <css>] [--submit-sel <css>]',
  '   options: [--state-file <path>] [--wait-answer-file <path>] [--wait-timeout <s>] [--settle-timeout <s>]',
  '            [--otp <code> | --otp-file <path>] [--auth-hold <ms>]   (PU_AUTH_HOLD_MS, default 900000)',
].join('\n');

const args = process.argv.slice(2);
let url = null, site = null;
let idSel = null, pwSel = null, submitSel = null, captchaSel = null;
let shotPath = null, spaceName = null, captchaAnswer = null;
let waitAnswerFile = null, stateFile = null, waitTimeout = 240;
// A one-time code (SMS/push/app OTP) given up front, so a 2-step-verification
// screen is answered without a second person round-trip. The value is used once
// and then dropped; --otp-file is read and deleted.
let otpValue = null, otpFile = null;
// How long a waiting login may hold the daemon (and its browser) awake. run.sh's
// idle watchdog is off while `keep` exists, so a person answering a code does
// not lose the page they are answering on.
let authHoldMs = Math.max(0, Number(process.env.PU_AUTH_HOLD_MS || 900000) || 0);
// How long to keep watching the page for it to leave the login form after a
// submit (a slow POST → 303 → dashboard used to be judged at a fixed 4.5s and
// reported as login_failed while the dashboard was already loading).
let settleTimeout = 12;

const pos = [];
for (let i = 0; i < args.length; i++) {
  const a = args[i];
  if (a === '--help' || a === '-h') { process.stdout.write(USAGE + '\n'); process.exit(0); }
  if (a === '--id-sel') idSel = args[++i];
  else if (a === '--pw-sel') pwSel = args[++i];
  else if (a === '--submit-sel') submitSel = args[++i];
  else if (a === '--captcha-sel') captchaSel = args[++i];
  else if (a === '--shot') shotPath = args[++i];
  else if (a === '--space') spaceName = args[++i];
  else if (a === '--captcha-answer') captchaAnswer = args[++i];
  else if (a === '--wait-answer-file') waitAnswerFile = args[++i];
  else if (a === '--state-file') stateFile = args[++i];
  else if (a === '--wait-timeout') waitTimeout = Math.max(10, Number(args[++i]) || 240);
  else if (a === '--settle-timeout') settleTimeout = Math.max(2, Number(args[++i]) || 12);
  else if (a === '--otp') otpValue = String(args[++i] || '');
  else if (a === '--otp-file') otpFile = String(args[++i] || '');
  else if (a === '--auth-hold') authHoldMs = Math.max(0, Number(args[++i]) || 0);
  else pos.push(a);
}

if (!captchaAnswer) {
  url = pos[0];
  site = pos[1];
  if (!url || !site) {
    console.error(USAGE);
    process.exit(2);
  }
  const originIssue = checkOrigin(url, site);
  if (originIssue) {
    console.log(JSON.stringify({ ok: false, status: 'origin_mismatch', reason: originIssue,
      site: normSite(site), url: sanitizeUrl(url) }));
    process.exit(2);
  }
  if (!spaceName) spaceName = 'vault-login-' + site.replace(/[^a-z0-9._-]/gi, '-');
  if (!shotPath) shotPath = join('browser', `captcha-${site.replace(/[^a-z0-9._-]/gi, '-')}.png`);
} else {
  if (!spaceName) {
    console.error('error: --space <name> is required with --captcha-answer');
    process.exit(2);
  }
  if (!shotPath) shotPath = join('browser', `captcha-${spaceName}.png`);
}

const absShot = resolve(shotPath);
const absWaitAnswer = waitAnswerFile ? resolve(waitAnswerFile) : null;
const absStateFile = stateFile ? resolve(stateFile) : null;

// --otp-file: read the one-time code and remove the file, the same rule the
// answer file follows. A symlink or an over-permissive file is refused rather
// than read (the code is a secret for its lifetime).
if (otpFile) {
  const absOtp = resolve(otpFile);
  try {
    const st = lstatSync(absOtp);
    if (st.isSymbolicLink()) throw new Error('otp_file_is_symlink');
    if ((st.mode & 0o077) !== 0) throw new Error('otp_file_mode_open');
    otpValue = String(readFileSync(absOtp, 'utf8')).trim();
    try { rmSync(absOtp); } catch {}
  } catch (e) {
    console.log(JSON.stringify({ ok: false, status: 'otp_file_unreadable', reason: String((e && e.message) || e) }));
    process.exit(2);
  }
  if (!otpValue) {
    console.log(JSON.stringify({ ok: false, status: 'otp_file_empty' }));
    process.exit(2);
  }
}

// PUB-304: a symlink planted at one of these paths would make this process
// read (answer file) or overwrite (state file, screenshot) a file outside the
// intended directory. Refuse before anything is written.
function unsafePath(p) {
  try {
    const st = lstatSync(p);
    if (st.isSymbolicLink()) return 'symlink';
    if (!st.isFile()) return 'not_a_file';
  } catch (e) {
    if (e && e.code !== 'ENOENT') return 'unreadable';
  }
  return null;
}
for (const [option, p] of [['--wait-answer-file', absWaitAnswer], ['--state-file', absStateFile], ['--shot', absShot]]) {
  if (!p) continue;
  const bad = unsafePath(p);
  if (bad) {
    console.log(JSON.stringify({ ok: false, status: 'unsafe_path', option, reason: bad, path: p }));
    process.exit(2);
  }
}
mkdirSync(dirname(absShot), { recursive: true, mode: 0o700 });
if (absStateFile) mkdirSync(dirname(absStateFile), { recursive: true, mode: 0o700 });
if (absWaitAnswer) mkdirSync(dirname(absWaitAnswer), { recursive: true, mode: 0o700 });

const sleep = ms => new Promise(r => setTimeout(r, ms));
function tryConnect() {
  return new Promise((res, rej) => {
    const s = connect(SOCK);
    s.once('connect', () => res(s));
    s.once('error', rej);
  });
}

// PUB-205: one starter per state directory. Two clients that both found no
// socket used to spawn two daemons on the same socket path and profile; one
// lost the bind and callers attached to whichever won, sometimes a daemon on
// its way out. mkdirSync is atomic, so the directory is the lock: the winner
// starts the daemon, everyone else waits for the socket, a lock older than 15s
// is stale, and the lock is always removed in finally.
const START_LOCK = join(STATE_DIR, 'daemon.start.lock');
async function ensureDaemon() {
  try { const s = await tryConnect(); s.destroy(); return; } catch {}
  mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
  const deadline = Date.now() + 20000;
  let haveLock = false;
  while (Date.now() < deadline) {
    try { mkdirSync(START_LOCK, { mode: 0o700 }); haveLock = true; break; } catch (e) {
      if (e && e.code !== 'EEXIST') throw e;
      try {
        const st = statSync(START_LOCK);
        if (Date.now() - st.mtimeMs > 15000) { rmSync(START_LOCK, { recursive: true, force: true }); continue; }
      } catch {}
      await sleep(250);
      try { const s = await tryConnect(); s.destroy(); return; } catch {}
    }
  }
  if (!haveLock) throw new Error('vault-login: daemon start lock busy (another client is starting it)');
  try {
    try { const s = await tryConnect(); s.destroy(); return; } catch {}
    const logFd = openSync(join(STATE_DIR, 'cdp-daemon.log'), 'a');
    const child = spawn(process.execPath, [DAEMON], {
      detached: true, stdio: ['ignore', logFd, logFd], env: process.env,
    });
    child.unref();
    // Cold start includes Chromium; on a small container that can take longer
    // than the 15s the first version waited, and every later call then failed
    // with "cannot connect to cdp-daemon.sock".
    for (let i = 0; i < 120; i++) {
      await sleep(500);
      // Refresh the lock's mtime while we wait: the 15s stale rule above would
      // otherwise let a second client steal a lock that is still live.
      if (i % 4 === 0) { try { const now = new Date(); utimesSync(START_LOCK, now, now); } catch {} }
      try { const s = await tryConnect(); s.destroy(); return; } catch {}
    }
    throw new Error('vault-login: cannot connect to cdp-daemon.sock');
  } finally {
    try { rmSync(START_LOCK, { recursive: true, force: true }); } catch {}
  }
}

await ensureDaemon();

const DETECT_FN = `
const detectState = () => {
  // "Visible" means a human could see it: the element and every ancestor is
  // laid out, not display:none/hidden/opacity:0, and the box is inside the
  // viewport. A login drawer parked off-canvas (left:-9999px, translateX(-100%))
  // keeps a real box, so without the viewport test it made a signed-in
  // dashboard look like a login page and turned success into login_failed.
  const vis = (el) => {
    if (!el) return false;
    for (let n = el; n && n.nodeType === 1; n = n.parentElement) {
      if (n.hidden) return false;
      const cs = getComputedStyle(n);
      if (cs.display === 'none' || cs.visibility === 'hidden' || cs.visibility === 'collapse') return false;
      if (Number(cs.opacity) === 0) return false;
    }
    const r = el.getBoundingClientRect();
    if (r.width <= 1 || r.height <= 1) return false; // clip/sr-only pattern
    const vw = window.innerWidth || document.documentElement.clientWidth || 0;
    // Only horizontal off-canvas counts: a form below the fold is still a
    // visible form after scrolling, but a drawer parked at left:-9999px
    // (or translateX(-100%)) is not.
    if (r.right <= 0 || r.left >= vw) return false;
    return true;
  };
  const hasPasswordField = [...document.querySelectorAll('input[type="password"]')].some(vis);
  // Positive evidence of a session. Used only to override a stray visible
  // password field (an account settings form); a real login form never has one.
  const authedSignal = [...document.querySelectorAll('a[href*="logout" i], a[href*="log-out" i], a[href*="signout" i], a[href*="sign-out" i], button[data-action*="logout" i]')].some(vis);
  const captchaInput = [...document.querySelectorAll('input#captcha, input[name*="captcha" i], input[id*="captcha" i]')].find(vis);
  const textHead = (document.body?.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 400);
  const hasCaptchaText = /additional security verification|captcha|보안문자|자동입력방지|영수증.*(금액|위치|개수|물음)|receipt was created digitally/i.test(textHead);
  const isCaptcha = !!captchaInput || (!hasPasswordField && hasCaptchaText);
  // A second-factor screen is a hand-over, not a success: the password was
  // accepted but a human still has to approve (phone prompt, code, device
  // check). Google's "2단계 인증 / 기기 확인" page has no password field, so
  // without these patterns it was reported as logged_in.
  const isVerify = !hasPasswordField && !isCaptcha && /해외 로그인 차단|본인확인이 필요|인증번호를? 입력|verification code|overseas login|2단계 인증|2단계인증|기기 확인|기기확인|본인임을 인증|two-step verification|2-step verification|two-factor|2fa|device check|tap yes|알림에서 예를 탭/i.test(textHead);
  return { url: location.href, title: document.title, hasPasswordField, authedSignal, isCaptcha, isVerify, textHead };
};
`;

// Injected helpers for the daemon-side script (it cannot see this module's
// scope). keep in sync with checkOrigin/sanitizeUrl above.
const SAFE_FN = `
const sanitizeUrl = (raw) => {
  try {
    const u = new URL(String(raw));
    u.search = ''; u.hash = '';
    return u.toString();
  } catch { return ''; }
};
const LOCAL_HOSTS = new Set(['127.0.0.1', 'localhost', '::1', '[::1]']);
const originProblem = (raw, site) => {
  let u;
  try { u = new URL(String(raw)); } catch { return 'bad_url'; }
  if (u.username || u.password) return 'credentials_in_url';
  const h = String(u.hostname || '').toLowerCase();
  const local = LOCAL_HOSTS.has(h);
  if (u.protocol !== 'https:' && !(u.protocol === 'http:' && local)) return 'insecure_scheme';
  const s = String(site || '').toLowerCase().replace(/^\\.+/, '').replace(/\\.+$/, '');
  if (!s) return 'missing_site';
  if (h !== s && !h.endsWith('.' + s)) return 'host_mismatch';
  return null;
};
const afterProblem = (raw, site) => {
  const r = String(raw || '');
  if (/^chrome-error:\\/\\//.test(r)) return 'chrome_error';
  if (/^about:/.test(r)) return 'blank_page';
  return originProblem(r, site);
};
const pubAfter = (a) => (a && typeof a === 'object') ? Object.assign({}, a, { url: sanitizeUrl(a.url) }) : a;
`;

const code = captchaAnswer
  ? `
const fs = await import('node:fs');
const CFG = ${JSON.stringify({ spaceName, captchaAnswer, captchaSel, submitSel, absShot, shotPath })};
${DETECT_FN}
${SAFE_FN}
const saveShot = (b64) => {
  fs.writeFileSync(CFG.absShot, Buffer.from(b64, 'base64'), { mode: 0o600 });
  try { fs.chmodSync(CFG.absShot, 0o600); } catch {}
};
const space = await claimTaskSpace(CFG.spaceName);
const pages = [...space.pages.values()];
const p = pages[0];
if (!p) {
  console.log(JSON.stringify({ ok: false, status: 'session_expired', space: CFG.spaceName }));
  return;
}
const filled = await p.evaluate((sel) => {
  const vis = (el) => {
    if (!el) return false;
    const st = getComputedStyle(el);
    if (st.display === 'none' || st.visibility === 'hidden') return false;
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0;
  };
  const el = sel
    ? document.querySelector(sel)
    : ([...document.querySelectorAll('input#captcha, input[name*="captcha" i], input[id*="captcha" i], input[type="text"]')].find(vis) || null);
  if (!el) return false;
  el.value = '';
  el.focus();
  return true;
}, CFG.captchaSel);
if (!filled) {
  const b64 = await p.screenshot();
  saveShot(b64);
  console.log(JSON.stringify({ ok: false, status: 'captcha_input_not_found', space: CFG.spaceName, screenshot: CFG.shotPath }));
  return;
}
await p.cdp('Input.insertText', { text: CFG.captchaAnswer });
await new Promise(r => setTimeout(r, 300));
const clicked = await p.evaluate((sel) => {
  const vis = (el) => {
    if (!el) return false;
    const st = getComputedStyle(el);
    if (st.display === 'none' || st.visibility === 'hidden') return false;
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0;
  };
  const btn = sel
    ? document.querySelector(sel)
    : (document.getElementById('log.login') || [...document.querySelectorAll('button[type="submit"], input[type="submit"], button.btn_login, button')].find(b => vis(b) && /confirm|확인|로그인|submit|sign in/i.test((b.innerText || b.value || ''))));
  if (btn) { btn.click(); return true; }
  return false;
}, CFG.submitSel);
if (!clicked) await p.press('Enter').catch(() => {});
await new Promise(r => setTimeout(r, 4500));

const after = await p.evaluate(detectState);
if (after.isCaptcha || (after.hasPasswordField && !after.authedSignal)) {
  const b64 = await p.screenshot();
  saveShot(b64);
  console.log(JSON.stringify({ ok: false, status: after.isCaptcha ? 'captcha' : 'login_failed', space: CFG.spaceName, screenshot: CFG.shotPath, after: pubAfter(after) }));
  return;
}
await space.finish({ keep: [] }).catch(() => {});
console.log(JSON.stringify({ ok: true, status: 'logged_in', after: pubAfter(after) }));
`
  : `
const { execFileSync } = await import('node:child_process');
const fs = await import('node:fs');
const CFG = ${JSON.stringify({ url, site, vaultPy: VAULT_PY, vaultDir: process.env.PU_VAULT_DIR || process.env.PICKLE_ULTRA_VAULT_DIR || '', idSel, pwSel, submitSel, captchaSel, absShot, shotPath, spaceName, absWaitAnswer, absStateFile, waitTimeout, settleMs: settleTimeout * 1000, otpValue, authHoldMs, keepFile: join(STATE_DIR, 'keep'), lastUsedFile: join(STATE_DIR, 'last-used') })};
${DETECT_FN}
${SAFE_FN}
const saveShot = (b64) => {
  fs.writeFileSync(CFG.absShot, Buffer.from(b64, 'base64'), { mode: 0o600 });
  try { fs.chmodSync(CFG.absShot, 0o600); } catch {}
};
const handleInsecureForm = async (p) => {
  for (let i = 0; i < 2; i++) {
    const clicked = await p.evaluate(() => {
      if (document.title !== 'Form is not secure' && !/The information you.re about to submit is not secure/i.test(document.body?.innerText || '')) return false;
      const btn = document.querySelector('#proceed-button') ||
        [...document.querySelectorAll('button, a')].find(el => /send anyway/i.test(el.innerText || el.textContent || ''));
      if (btn) { btn.click(); return true; }
      return false;
    }).catch(() => false);
    if (!clicked) break;
    await new Promise(r => setTimeout(r, 3500));
  }
};
// PUB-304/PUB-305: 0600, atomic replace, and no query/fragment in URLs.
const writeState = (obj) => {
  if (!CFG.absStateFile) return;
  const safe = Object.assign({}, obj, { updatedAt: Date.now() });
  if (safe.beforeUrl) safe.beforeUrl = sanitizeUrl(safe.beforeUrl);
  if (safe.after) safe.after = pubAfter(safe.after);
  const tmp = CFG.absStateFile + '.tmp-' + process.pid;
  fs.writeFileSync(tmp, JSON.stringify(safe), { mode: 0o600 });
  try { fs.chmodSync(tmp, 0o600); } catch {}
  fs.renameSync(tmp, CFG.absStateFile);
  try { fs.chmodSync(CFG.absStateFile, 0o600); } catch {}
};
const submitCaptchaOnPage = async (p, ans) => {
  const filled = await p.evaluate((sel) => {
    const vis = (el) => {
      if (!el) return false;
      const st = getComputedStyle(el);
      if (st.display === 'none' || st.visibility === 'hidden') return false;
      const r = el.getBoundingClientRect();
      return r.width > 0 && r.height > 0;
    };
    const el = sel
      ? document.querySelector(sel)
      : ([...document.querySelectorAll('input#captcha, input[name*="captcha" i], input[id*="captcha" i], input[type="tel"], input[type="email"], input[type="number"], input[type="text"]')].find(vis) || null);
    if (!el) return false;
    el.value = '';
    el.focus();
    return true;
  }, CFG.captchaSel);
  if (!filled) return false;
  await p.cdp('Input.insertText', { text: ans });
  await new Promise(r => setTimeout(r, 300));
  const clicked = await p.evaluate((sel) => {
    const vis = (el) => {
      if (!el) return false;
      const st = getComputedStyle(el);
      if (st.display === 'none' || st.visibility === 'hidden') return false;
      const r = el.getBoundingClientRect();
      return r.width > 0 && r.height > 0;
    };
    const btn = sel
      ? document.querySelector(sel)
      : (document.getElementById('log.login') || [...document.querySelectorAll('button[type="submit"], input[type="submit"], button.btn_login, button, a[role="button"], a[class*="btn"]')].find(b => vis(b) && /confirm|확인|로그인|submit|sign in|인증/i.test((b.innerText || b.value || ''))));
    if (btn) { btn.click(); return true; }
    return false;
  }, CFG.submitSel);
  if (!clicked) await p.press('Enter').catch(() => {});
  await new Promise(r => setTimeout(r, 4500));
  return true;
};
const space = await taskSpace(CFG.spaceName);
const p = await space.newPage('main');
// After a submit the page may take seconds to navigate (POST → 303 →
// dashboard). Judging it at one fixed instant was the bug: a dashboard still
// loading looked like the login form and the run reported login_failed. Poll
// until the page has left the form, an error is on screen, or it stopped
// changing.
const loginError = (st) => /[?&](?:error|errorcode|err)=(?:[1-9]\\d*|true|yes|1)\\b/i.test(st.url || '')
  || /아이디 또는 비밀번호|비밀번호가 (?:맞지|틀렸)|invalid (?:credentials|login)|incorrect (?:password|username)|로그인에 실패/i.test(String(st.textHead || '').slice(0, 400));
const judgedLoggedIn = (st) => !afterProblem(st.url, CFG.site) && !st.isCaptcha && !st.isVerify
  && !loginError(st) && (!st.hasPasswordField || st.authedSignal === true);
const settleAfterSubmit = async (maxMs) => {
  const deadline = Date.now() + Math.max(1000, maxMs || 12000);
  let st = await p.evaluate(detectState);
  let stable = 0;
  while (Date.now() < deadline) {
    if (judgedLoggedIn(st)) return st;
    if (loginError(st) && st.hasPasswordField) return st;
    await new Promise(r => setTimeout(r, 500));
    const next = await p.evaluate(detectState);
    stable = (next.url === st.url && next.hasPasswordField === st.hasPasswordField) ? stable + 1 : 0;
    st = next;
    if (stable >= 4) return st; // stopped changing and still not signed in
  }
  return st;
};
let keepForCaptcha = false;
// --- authentication hold -----------------------------------------------------
// While a person (or a queued one-time code) is answering, the idle watchdog
// must not stop the daemon and its browser: that is what killed a real sign-in
// mid-verification. run.sh/idle-stop.sh already honour a 'keep' file in the
// state dir, so the hold is that file, refreshed for at most authHoldMs.
const hold = { on: false, until: 0 };
const holdOn = (forMs) => {
  const ms = Math.max(0, Number(forMs) || Number(CFG.authHoldMs) || 0);
  if (!ms) return 0;
  hold.until = Date.now() + ms;
  if (!hold.on) {
    hold.on = true;
    try { fs.writeFileSync(CFG.keepFile, 'vault-login hold ' + new Date().toISOString() + '\\n'); } catch (e) {}
  }
  return ms;
};
const holdOff = () => {
  if (!hold.on) return;
  hold.on = false;
  try { fs.unlinkSync(CFG.keepFile); } catch (e) {}
  try { fs.writeFileSync(CFG.lastUsedFile, String(Math.floor(Date.now() / 1000))); } catch (e) {}
};
// The answer a verification/captcha screen gets: a code given up front
// (--otp / --otp-file) first, then the answer file a person writes.
let seededAnswer = CFG.otpValue ? 1 : 0;
const takeAnswer = () => {
  if (seededAnswer) { seededAnswer = 0; return String(CFG.otpValue || ''); }
  if (!CFG.absWaitAnswer) return null;
  try {
    if (!fs.existsSync(CFG.absWaitAnswer)) return null;
    const txt = fs.readFileSync(CFG.absWaitAnswer, 'utf8').trim();
    try { fs.unlinkSync(CFG.absWaitAnswer); } catch (e) {}
    return txt || null;
  } catch (e) { return null; }
};
try {
  try {
    await p.cdp('Network.enable', {});
    await p.cdp('Network.setExtraHTTPHeaders', {
      headers: { 'Accept-Language': 'ko-KR,ko;q=0.9,en-US;q=0.6,en;q=0.5' },
    });
    await p.cdp('Emulation.setLocaleOverride', { locale: process.env.PICKLE_ULTRA_LANG || 'ko-KR' }).catch(() => {});
  } catch {}
  await p.goto(CFG.url, { waitUntil: 'domcontentloaded', timeout: 25000 }).catch(() => {});
  await new Promise(r => setTimeout(r, 2000));

  // The URL may have redirected away from the site before the form rendered:
  // check where the page actually is before the vault is opened at all.
  const landed = await p.evaluate(() => location.href).catch(() => '');
  const landIssue = afterProblem(landed, CFG.site);
  if (landIssue) {
    console.log(JSON.stringify({ ok: false,
      status: landIssue === 'chrome_error' ? 'login_failed' : 'origin_mismatch',
      reason: landIssue, site: CFG.site, url: sanitizeUrl(landed) }));
    return;
  }

  const raw = execFileSync('python3', [
    CFG.vaultPy, 'use', '--via', 'stdin', CFG.site, '--',
    process.execPath, '-e', 'process.stdin.pipe(process.stdout)'
  ], { encoding: 'utf8', env: CFG.vaultDir ? Object.assign({}, process.env, { PU_VAULT_DIR: CFG.vaultDir }) : process.env });
  let username = '', password = '';
  const trimmed = raw.replace(/\\r?\\n$/, '');
  if (trimmed.startsWith('{')) {
    let cred = JSON.parse(trimmed);
    username = String(cred.username || '');
    password = String(cred.password || '');
    cred = null;
  } else {
    const tabIdx = trimmed.indexOf('\\t');
    if (tabIdx >= 0) {
      username = trimmed.slice(0, tabIdx);
      password = trimmed.slice(tabIdx + 1);
    }
  }
  if (!username || !password) {
    console.log(JSON.stringify({ ok: false, status: 'missing_credentials', site: CFG.site }));
    return;
  }

  const fillAndSubmit = async () => {
    const focusId = await p.evaluate((c) => {
      const vis = (el) => {
        if (!el) return false;
        const st = getComputedStyle(el);
        if (st.display === 'none' || st.visibility === 'hidden') return false;
        const r = el.getBoundingClientRect();
        return r.width > 0 && r.height > 0;
      };
      const pick = (list) => list.find(vis) || null;
      const pwEl = c.pwSel ? document.querySelector(c.pwSel) : pick([...document.querySelectorAll('input[type="password"]')]);
      const idEl = c.idSel ? document.querySelector(c.idSel) : pick([
        ...document.querySelectorAll('input[type="text"], input[type="email"], input:not([type])')
      ].filter(el => el !== pwEl && !/search|query/i.test((el.name || '') + ' ' + (el.id || ''))));
      if (!pwEl) {
        // Two-step sign-in (Google, Microsoft): the identifier is asked on its
        // own screen and the password screen only appears after a submit.
        // Report which half is on screen so the caller can stage the form
        // instead of failing with login_fields_not_found.
        if (!idEl) return { ok: false, beforeUrl: location.href };
        idEl.value = ''; idEl.focus();
        return { ok: true, hasId: true, needsIdStep: true, beforeUrl: location.href };
      }
      if (idEl) { idEl.value = ''; idEl.focus(); }
      return { ok: true, hasId: !!idEl, beforeUrl: location.href };
    }, CFG);
    if (!focusId || !focusId.ok) return { ok: false, focusId };
    if (focusId.hasId) {
      await p.cdp('Input.insertText', { text: username });
      await new Promise(r => setTimeout(r, 150));
    }
    // Two-step sign-in: submit the identifier screen, then wait for the
    // password screen before typing the password. Without this the run ends
    // with login_fields_not_found on Google-style forms.
    if (focusId.needsIdStep) {
      const advanced = await p.evaluate((c) => {
        const visible = (el) => {
          if (!el) return false;
          const st = getComputedStyle(el);
          if (st.display === 'none' || st.visibility === 'hidden') return false;
          const r = el.getBoundingClientRect();
          return r.width > 0 && r.height > 0;
        };
        const idEl = c.idSel ? document.querySelector(c.idSel)
          : [...document.querySelectorAll('input[type="email"], input[type="text"], input:not([type])')].find(visible);
        // The browser's own constraint validation can refuse the submit without
        // any request being made (an <input type=email> holding a username that
        // is not an address). That is a page fact worth naming, because waiting
        // 20s for a screen that was never asked for reports the wrong bug.
        try {
          if (idEl && idEl.form && typeof idEl.form.checkValidity === 'function' && !idEl.form.checkValidity()) {
            return { ok: false, reason: 'form_validation' };
          }
        } catch (e) {}
        const sub = c.submitSel ? document.querySelector(c.submitSel) : null;
        const btn = sub || document.getElementById('identifierNext')
          || [...document.querySelectorAll('button[type="submit"], input[type="submit"], button')].find(b => visible(b) && /next|다음|계속|continue|로그인|sign in/i.test(String(b.innerText || b.value || '')))
          || [...document.querySelectorAll('button[type="submit"], input[type="submit"]')].find(visible);
        if (!btn) return { ok: false, reason: 'no_submit_control' };
        btn.click();
        return { ok: true };
      }, CFG).catch(() => ({ ok: false, reason: 'evaluate_failed' }));
      if (!advanced || !advanced.ok) {
        const st0 = await p.evaluate(detectState).catch(() => null);
        return { ok: false, stage: 'identifier_submit_blocked',
          reason: (advanced && advanced.reason) || 'identifier_step_failed',
          beforeUrl: st0 ? st0.url : '', after: st0 ? pubAfter(st0) : null };
      }
      const pwDeadline = Date.now() + 20000;
      let pwReady = false;
      while (Date.now() < pwDeadline) {
        await new Promise(r => setTimeout(r, 500));
        pwReady = await p.evaluate(() => [...document.querySelectorAll('input[type="password"]')]
          .some((el) => {
            const st = getComputedStyle(el);
            if (st.display === 'none' || st.visibility === 'hidden') return false;
            const r = el.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
          })).catch(() => false);
        if (pwReady) break;
      }
      if (!pwReady) {
        const st = await p.evaluate(detectState).catch(() => null);
        return { ok: false, status: 'password_step_not_found', beforeUrl: st ? st.url : '', after: st ? pubAfter(st) : null };
      }
    }
    await p.evaluate((c) => {
      const vis = (el) => {
        if (!el) return false;
        const st = getComputedStyle(el);
        if (st.display === 'none' || st.visibility === 'hidden') return false;
        const r = el.getBoundingClientRect();
        return r.width > 0 && r.height > 0;
      };
      const pwEl = c.pwSel ? document.querySelector(c.pwSel) : [...document.querySelectorAll('input[type="password"]')].find(vis);
      if (pwEl) { pwEl.value = ''; pwEl.focus(); }
    }, CFG);
    await p.cdp('Input.insertText', { text: password });
    await new Promise(r => setTimeout(r, 250));
    const res = await p.evaluate((c) => {
      const vis = (el) => {
        if (!el) return false;
        const st = getComputedStyle(el);
        if (st.display === 'none' || st.visibility === 'hidden') return false;
        const r = el.getBoundingClientRect();
        return r.width > 0 && r.height > 0;
      };
      const pick = (list) => list.find(vis) || null;
      const pwEl = c.pwSel ? document.querySelector(c.pwSel) : pick([...document.querySelectorAll('input[type="password"]')]);
      const subEl = c.submitSel ? document.querySelector(c.submitSel) : (
        document.getElementById('log.login') ||
        pick([...document.querySelectorAll('button[type="submit"], input[type="submit"], #loginBtn_row, button.btn_login, button[class*="login"], a[class*="login"]')])
      );
      if (subEl) subEl.click();
      else if (pwEl && pwEl.form) {
        if (typeof pwEl.form.requestSubmit === 'function') pwEl.form.requestSubmit();
        else pwEl.form.submit();
      }
      return { ok: true, beforeUrl: location.href, clickedSubmit: !!subEl };
    }, CFG);
    if (!res.clickedSubmit) await p.press('Enter').catch(() => {});
    await new Promise(r => setTimeout(r, 4500));
    await handleInsecureForm(p);
    return res;
  };

  const fillResult = await fillAndSubmit();
  if (!fillResult || !fillResult.ok) {
    password = '';
    // An identifier step the page itself refused is not "no fields on this
    // page": name it, so the caller looks at the account instead of the form.
    if (fillResult && fillResult.stage === 'identifier_submit_blocked') {
      holdOff();
      const status = 'identifier_step_failed';
      writeState({ ok: false, status, reason: fillResult.reason, stage: fillResult.stage, after: fillResult.after || null });
      console.log(JSON.stringify({ ok: false, status, reason: fillResult.reason, stage: fillResult.stage,
        site: CFG.site, beforeUrl: sanitizeUrl(fillResult.beforeUrl || ''), after: fillResult.after || null }));
      return;
    }
    // No form to fill: the saved profile may already be signed in (cookies),
    // which is the state the chain should use before any sign-in. A page with
    // no password field, no identifier field and no sign-in URL is a session.
    const st = await p.evaluate(detectState).catch(() => null);
    const stillOnForm = !st || st.hasPasswordField || st.isCaptcha || st.isVerify
      || st.authedSignal === false && /signin|ServiceLogin|identifier|passwd|로그인/i.test(String(st.url || ''));
    if (st && !stillOnForm) {
      writeState({ ok: true, status: 'already_signed_in', after: st });
      console.log(JSON.stringify({ ok: true, status: 'already_signed_in', site: CFG.site, after: pubAfter(st) }));
      return;
    }
    console.log(JSON.stringify({ ok: false, status: 'login_fields_not_found', fillResult, after: st ? pubAfter(st) : null }));
    return;
  }

  let after = await settleAfterSubmit(CFG.settleMs);
  // A submit can land on another host (SSO hop, hostile redirect). Nothing
  // more is typed until the page is back on the entry's site.
  const postIssue = afterProblem(after.url, CFG.site);
  if (postIssue && postIssue !== 'chrome_error' && postIssue !== 'blank_page') {
    password = '';
    writeState({ ok: false, status: 'origin_mismatch', reason: postIssue, after });
    console.log(JSON.stringify({ ok: false, status: 'origin_mismatch', reason: postIssue,
      site: CFG.site, beforeUrl: sanitizeUrl(fillResult.beforeUrl), after: pubAfter(after) }));
    return;
  }
  // A verification-code screen (2FA, "인증번호 입력") is not a CAPTCHA but is the
  // same kind of stop: it needs an answer and the same judgement afterwards.
  // With --otp/--otp-file that answer is already in hand, so a code screen is
  // answered in the same run instead of being handed over (na9 A1).
  if ((after.isCaptcha || after.isVerify) && (CFG.absWaitAnswer || seededAnswer)) {
    let attempt = 1;
    const holdMs = holdOn(CFG.authHoldMs);
    const deadline = Date.now() + Math.min(CFG.waitTimeout * 1000, holdMs || CFG.waitTimeout * 1000);
    while (after.isCaptcha && Date.now() < deadline) {
      const b64 = await p.screenshot();
      saveShot(b64);
      writeState({ ok: false, status: 'captcha', attempt, screenshot: CFG.shotPath, after,
        next_action: 'captcha-answer', handoff_completed: false });
      let ans = takeAnswer();
      if (!ans && !CFG.absWaitAnswer) {
        // The one code given up front is spent and the challenge is still here:
        // waiting the whole window would only delay the same verdict.
        password = '';
        holdOff();
        writeState({ ok: false, status: 'verification_rejected', screenshot: CFG.shotPath, after,
          next_action: 'human-answer', handoff_completed: false });
        console.log(JSON.stringify({ ok: false, status: 'verification_rejected', screenshot: CFG.shotPath,
          after: pubAfter(after), next_action: 'human-answer', handoff_completed: false }));
        return;
      }
      while (!ans && Date.now() < deadline) {
        await new Promise(r => setTimeout(r, 500));
        ans = takeAnswer();
      }
      if (!ans) {
        password = '';
        holdOff();
        writeState({ ok: false, status: 'captcha_timeout', screenshot: CFG.shotPath, after,
          next_action: 'captcha-answer', handoff_completed: false });
        console.log(JSON.stringify({ ok: false, status: 'captcha_timeout', screenshot: CFG.shotPath, after: pubAfter(after),
          next_action: 'captcha-answer', handoff_completed: false }));
        return;
      }
      await submitCaptchaOnPage(p, ans);
      await handleInsecureForm(p);
      after = await settleAfterSubmit(CFG.settleMs);
      // A code given up front has been spent. Still on a challenge and nobody
      // else can answer: report the rejection now instead of after the window.
      if ((after.isCaptcha || after.isVerify) && !seededAnswer && !CFG.absWaitAnswer) {
        password = '';
        holdOff();
        writeState({ ok: false, status: 'verification_rejected', screenshot: CFG.shotPath, after,
          next_action: 'human-answer', handoff_completed: false });
        console.log(JSON.stringify({ ok: false, status: 'verification_rejected', screenshot: CFG.shotPath,
          after: pubAfter(after), next_action: 'human-answer', handoff_completed: false }));
        return;
      }
      const esc1 = afterProblem(after.url, CFG.site);
      if (esc1 && esc1 !== 'chrome_error' && esc1 !== 'blank_page') {
        password = '';
        holdOff();
        writeState({ ok: false, status: 'origin_mismatch', reason: esc1, after });
        console.log(JSON.stringify({ ok: false, status: 'origin_mismatch', reason: esc1,
          site: CFG.site, after: pubAfter(after) }));
        return;
      }
      attempt += 1;
    }
    // Re-entering credentials after a chp= re-auth is only allowed on the
    // entry's own host.
    if (after.hasPasswordField && /[?&]chp=/.test(after.url) && !originProblem(after.url, CFG.site)) {
      await fillAndSubmit();
      after = await settleAfterSubmit(CFG.settleMs);
    }
    while (after.isVerify && Date.now() < deadline) {
      const b64 = await p.screenshot();
      saveShot(b64);
      writeState({ ok: false, status: 'verify', attempt, screenshot: CFG.shotPath, after,
        next_action: 'human-answer', handoff_completed: false });
      let ans = takeAnswer();
      if (!ans && !CFG.absWaitAnswer) {
        password = '';
        holdOff();
        writeState({ ok: false, status: 'verification_rejected', screenshot: CFG.shotPath, after,
          next_action: 'human-answer', handoff_completed: false });
        console.log(JSON.stringify({ ok: false, status: 'verification_rejected', screenshot: CFG.shotPath,
          after: pubAfter(after), next_action: 'human-answer', handoff_completed: false }));
        return;
      }
      while (!ans && Date.now() < deadline) {
        await new Promise(r => setTimeout(r, 500));
        ans = takeAnswer();
      }
      if (!ans) {
        password = '';
        holdOff();
        writeState({ ok: false, status: 'verify_timeout', screenshot: CFG.shotPath, after,
          next_action: 'human-answer', handoff_completed: false });
        console.log(JSON.stringify({ ok: false, status: 'verify_timeout', screenshot: CFG.shotPath, after: pubAfter(after),
          next_action: 'human-answer', handoff_completed: false }));
        return;
      }
      await submitCaptchaOnPage(p, ans);
      await handleInsecureForm(p);
      after = await settleAfterSubmit(CFG.settleMs);
      if ((after.isCaptcha || after.isVerify) && !seededAnswer && !CFG.absWaitAnswer) {
        password = '';
        holdOff();
        writeState({ ok: false, status: 'verification_rejected', screenshot: CFG.shotPath, after,
          next_action: 'human-answer', handoff_completed: false });
        console.log(JSON.stringify({ ok: false, status: 'verification_rejected', screenshot: CFG.shotPath,
          after: pubAfter(after), next_action: 'human-answer', handoff_completed: false }));
        return;
      }
      const esc2 = afterProblem(after.url, CFG.site);
      if (esc2 && esc2 !== 'chrome_error' && esc2 !== 'blank_page') {
        password = '';
        holdOff();
        writeState({ ok: false, status: 'origin_mismatch', reason: esc2, after });
        console.log(JSON.stringify({ ok: false, status: 'origin_mismatch', reason: esc2,
          site: CFG.site, after: pubAfter(after) }));
        return;
      }
      attempt += 1;
    }
    password = '';
    holdOff();
    // A screen that still wants a person is a hand-over, not a verdict.
    if (after.isVerify) {
      keepForCaptcha = true;
      const b64 = await p.screenshot();
      saveShot(b64);
      writeState({ ok: false, status: 'verify', space: CFG.spaceName, screenshot: CFG.shotPath, after });
      console.log(JSON.stringify({ ok: false, status: 'verify', space: CFG.spaceName, screenshot: CFG.shotPath, beforeUrl: sanitizeUrl(fillResult.beforeUrl), after: pubAfter(after) }));
      return;
    }
    // Success needs a positive signal: still on the entry's site, no challenge,
    // no error code, and either no password field or a visible logout link
    // (which overrides a stray password form such as account settings).
    const ok = judgedLoggedIn(after);
    writeState({ ok, status: ok ? 'logged_in' : 'login_failed', after });
    console.log(JSON.stringify({ ok, status: ok ? 'logged_in' : 'login_failed', beforeUrl: sanitizeUrl(fillResult.beforeUrl), after: pubAfter(after) }));
    return;
  }
  // Second factor (Google "2단계 인증 / 기기 확인", SMS code, device prompt).
  // With --wait-answer-file the bridge lets the user type a code; without one
  // — a phone "tap to approve" prompt — the page is kept and handed over with a
  // screenshot instead of being reported as logged_in or login_failed.
  if (after.isVerify) {
    let attempt = 1;
    const deadline = Date.now() + CFG.waitTimeout * 1000;
    while (after.isVerify && CFG.absWaitAnswer && Date.now() < deadline) {
      const b64 = await p.screenshot();
      saveShot(b64);
      writeState({ ok: false, status: 'verify', attempt, screenshot: CFG.shotPath, after });
      let ans = null;
      while (Date.now() < deadline) {
        if (fs.existsSync(CFG.absWaitAnswer)) {
          const txt = fs.readFileSync(CFG.absWaitAnswer, 'utf8').trim();
          try { fs.unlinkSync(CFG.absWaitAnswer); } catch {}
          if (txt) { ans = txt; break; }
        }
        await new Promise(r => setTimeout(r, 500));
      }
      if (!ans) {
        password = '';
        writeState({ ok: false, status: 'verify_timeout', screenshot: CFG.shotPath, after });
        console.log(JSON.stringify({ ok: false, status: 'verify_timeout', screenshot: CFG.shotPath, after: pubAfter(after) }));
        return;
      }
      await submitCaptchaOnPage(p, ans);
      await handleInsecureForm(p);
      after = await settleAfterSubmit(CFG.settleMs);
      const escV = afterProblem(after.url, CFG.site);
      if (escV && escV !== 'chrome_error' && escV !== 'blank_page') {
        password = '';
        writeState({ ok: false, status: 'origin_mismatch', reason: escV, after });
        console.log(JSON.stringify({ ok: false, status: 'origin_mismatch', reason: escV,
          site: CFG.site, after: pubAfter(after) }));
        return;
      }
      attempt += 1;
    }
    if (after.isVerify) {
      keepForCaptcha = true;
      const b64 = await p.screenshot();
      saveShot(b64);
      writeState({ ok: false, status: 'verify', space: CFG.spaceName, screenshot: CFG.shotPath, after,
        next_action: 'human-answer', handoff_completed: false });
      console.log(JSON.stringify({ ok: false, status: 'verify', space: CFG.spaceName, screenshot: CFG.shotPath, beforeUrl: sanitizeUrl(fillResult.beforeUrl), after: pubAfter(after),
        next_action: 'human-answer', handoff_completed: false }));
      return;
    }
  }
  password = '';
  if (after.isCaptcha) {
    keepForCaptcha = true;
    const b64 = await p.screenshot();
    saveShot(b64);
    writeState({ ok: false, status: 'captcha', space: CFG.spaceName, screenshot: CFG.shotPath, after,
      next_action: 'captcha-answer', handoff_completed: false });
    console.log(JSON.stringify({ ok: false, status: 'captcha', space: CFG.spaceName, screenshot: CFG.shotPath, beforeUrl: sanitizeUrl(fillResult.beforeUrl), after: pubAfter(after),
      next_action: 'captcha-answer', handoff_completed: false }));
    return;
  }
  const ok = judgedLoggedIn(after);
  writeState({ ok, status: ok ? 'logged_in' : 'login_failed', after });
  console.log(JSON.stringify({ ok, status: ok ? 'logged_in' : 'login_failed', beforeUrl: sanitizeUrl(fillResult.beforeUrl), after: pubAfter(after) }));
} finally {
  if (!keepForCaptcha) await space.finish({ keep: [] }).catch(() => {});
}
`;

const sock = await tryConnect();
const exitCode = await new Promise((resolvePromise, reject) => {
  let buf = '';
  sock.on('data', chunk => {
    buf += chunk;
    let nl;
    while ((nl = buf.indexOf('\n')) >= 0) {
      const line = buf.slice(0, nl); buf = buf.slice(nl + 1);
      if (!line) continue;
      let m; try { m = JSON.parse(line); } catch { continue; }
      if (m.type === 'out') process.stdout.write(m.text);
      else if (m.type === 'err') process.stderr.write(m.text);
      else if (m.type === 'done') { sock.end(); resolvePromise(m.code); }
    }
  });
  sock.on('error', reject);
  sock.write(JSON.stringify({ type: 'run', script: code }) + '\n');
});
process.exit(exitCode || 0);
