#!/usr/bin/env node
// daemon-busy.mjs — "is someone working in the daemon right now?"
//
// The daily restart in daemon-keepalive.sh is `run.sh stop` + `run.sh warm`: it
// closes every page. If a question is being answered at that moment — an ai-gw
// `ask`, a `run.sh read`, anything that is holding a page — the answer is gone
// and the caller is left with a dead socket. So the restart asks this file
// first, and waits when the answer is "yes" (external audit UB-01, 2026-12-01).
//
// Two independent sources, because either can be silent while the other speaks:
//
//   1. The daemon's own task spaces. `{"type":"status"}` lists every live space
//      with a page count, and this file then asks each space which of its pages
//      a running script is holding (`PUPage.busy`, the flag `acquirePage` sets
//      and `finish` clears).
//
//      Why the page flag and not just "the spaces array is not empty": a warm
//      daemon keeps a tab on purpose. `run.sh warm` ends with
//      `finish({keep:[page]})`, so its `pu-main` space stays in the status
//      listing with one idle page for as long as the daemon lives. Treating a
//      non-empty `spaces` array as "busy" would therefore never restart again.
//
//   2. ai-gw's run lock. pickle-ai-gw/lib/lock.mjs takes one lock file per
//      browser profile for the length of one answer and writes JSON into it:
//      {pid, host, started_at, expires_at, state_dir, command}. A lock whose
//      pid is alive, whose host is this one, and whose window has not expired is
//      a run in progress. `--lock-dir` points at the gateway's lock directory
//      ($AI_GW_LOCK_DIR, default <ai-gw>/.run/locks); with no directory there is
//      nothing to read and no lock can be missed silently — the gateway is not
//      on this host or not configured.
//
// Exit codes
//   0  free   — nothing to preserve (any diagnostic lines go to stderr)
//   1  busy   — one reason per line on stdout
//   2  the check itself could not run (daemon unreachable, bad arguments)
//
// It writes nothing, starts nothing and stops nothing: one status question, one
// question per live space, and reads of the lock directory.

import { connect } from 'node:net';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { hostname } from 'node:os';
import { join } from 'node:path';

// The gateway gives an empty lock file a moment before calling it a crash
// (lock.mjs MALFORMED_GRACE_MS); the same grace applies here.
const MALFORMED_GRACE_MS = 3000;

const argv = process.argv.slice(2);
function arg(name, dflt = '') {
  const i = argv.indexOf('--' + name);
  return i >= 0 && i + 1 < argv.length ? argv[i + 1] : dflt;
}

const sockPath = arg('sock');
const lockDir = arg('lock-dir', process.env.AI_GW_LOCK_DIR || '');
const timeoutMs = Number(arg('timeout-ms', '2500')) || 2500;

if (!sockPath) {
  process.stderr.write('daemon-busy: --sock <cdp-daemon.sock> is required\n');
  process.exit(2);
}

// One request/response turn with the daemon, matching its ndjson protocol:
// send one JSON line, collect {type:"out"|"err",text} frames until {type:"done"}.
function request(msg) {
  return new Promise((resolve, reject) => {
    const sock = connect(sockPath);
    let buf = '';
    let stdout = '';
    let settled = false;
    const fin = (fn, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try { sock.destroy(); } catch {}
      fn(value);
    };
    const timer = setTimeout(() => fin(reject, new Error('timeout after ' + timeoutMs + 'ms')), timeoutMs);
    sock.on('connect', () => {
      try { sock.write(JSON.stringify(msg) + '\n'); } catch (e) { fin(reject, e); }
    });
    sock.on('data', (chunk) => {
      buf += chunk.toString('utf8');
      let nl;
      while ((nl = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, nl);
        buf = buf.slice(nl + 1);
        if (!line.trim()) continue;
        let m;
        try { m = JSON.parse(line); } catch { continue; }
        if (m.type === 'out') stdout += String(m.text ?? '');
        else if (m.type === 'done') fin(resolve, { code: Number(m.code || 0), stdout });
      }
    });
    sock.on('error', (e) => fin(reject, e));
    sock.on('close', () => fin(reject, new Error('connection closed without done')));
  });
}

function lastJsonLine(text) {
  const line = String(text || '').split('\n').map((s) => s.trim()).filter(Boolean).pop() || '';
  try { return JSON.parse(line); } catch { return null; }
}

// True when a entered pid exists. EPERM means "exists, owned by someone else",
// which is still alive.
function pidAlive(pid) {
  const n = Number(pid);
  if (!Number.isInteger(n) || n <= 0) return false;
  try {
    process.kill(n, 0);
    return true;
  } catch (e) {
    return !!(e && e.code === 'EPERM');
  }
}

// Which pages of one space are held by a running script. Returns an array, or
// null when the space could not be asked — the caller treats that as unknown.
async function busyPages(name) {
  const script = [
    `const s = await claimTaskSpace(${JSON.stringify(String(name))});`,
    'console.log(JSON.stringify([...s.pages.values()].map(p => ({ label: String(p.label), busy: !!p.busy }))));',
  ].join('\n');
  let res;
  try { res = await request({ type: 'run', script }); } catch { return null; }
  if (res.code !== 0) return null;
  const parsed = lastJsonLine(res.stdout);
  return Array.isArray(parsed) ? parsed : null;
}

async function spaceReasons() {
  let res;
  try { res = await request({ type: 'status' }); } catch (e) {
    throw new Error('daemon did not answer: ' + String((e && e.message) || e));
  }
  const st = lastJsonLine(res.stdout);
  if (!st || st.daemon !== 'up') throw new Error('status did not say daemon=up');
  const spaces = Array.isArray(st.spaces) ? st.spaces : [];
  const reasons = [];
  for (const s of spaces) {
    const name = String(s && s.name != null ? s.name : '?');
    // A daemon that reports work per space answers directly.
    if (typeof s.busy === 'number' && Number.isFinite(s.busy)) {
      if (s.busy > 0) reasons.push(`space ${name} busy=${s.busy}`);
      continue;
    }
    const pages = await busyPages(name);
    if (pages === null) {
      // Cannot tell. Say so and let the restart wait: killing an answer costs
      // more than a restart happening a day late.
      reasons.push(`space ${name} state unknown (page busy flag unreadable)`);
      continue;
    }
    const held = pages.filter((p) => p.busy);
    if (held.length) reasons.push(`space ${name} page ${held.map((p) => p.label).join(',')} held by a running script`);
  }
  return reasons;
}

function lockReasons() {
  if (!lockDir) return [];
  let names = [];
  try {
    names = readdirSync(lockDir);
  } catch (e) {
    if (e && e.code === 'ENOENT') return [];
    return [`ai-gw lock dir ${lockDir} unreadable (${(e && e.code) || e})`];
  }
  const reasons = [];
  for (const name of names) {
    if (!name.endsWith('.lock')) continue;
    const path = join(lockDir, name);
    let raw = '';
    let ageMs = 0;
    try {
      raw = readFileSync(path, 'utf8');
      ageMs = Date.now() - statSync(path).mtimeMs;
    } catch {
      continue; // gone between readdir and read: it was released, which is free
    }
    let info = null;
    try { info = JSON.parse(raw); } catch { info = null; }
    if (!info || !info.pid) {
      if (ageMs > MALFORMED_GRACE_MS) continue; // an abandoned empty file, not a writer
      reasons.push(`ai-gw lock ${name} is being written`);
      continue;
    }
    const expires = Number(info.expires_at) || 0;
    if (expires && expires < Date.now()) continue; // the gateway reclaims this itself
    const host = String(info.host || '');
    if (host && host !== hostname()) {
      // A shared lock directory: the owner is on another machine, so its pid
      // cannot be checked here. A lock that has not expired is still a run.
      reasons.push(`ai-gw run on ${host} pid ${info.pid} holds ${name}`);
      continue;
    }
    if (!pidAlive(info.pid)) continue; // owner is gone: a stale lock, free to restart past
    reasons.push(`ai-gw run pid ${info.pid}${info.command ? ' (' + String(info.command).slice(0, 60) + ')' : ''} holds ${name}`);
  }
  return reasons;
}

const reasons = [];
reasons.push(...lockReasons());

if (!reasons.length) {
  try {
    reasons.push(...(await spaceReasons()));
  } catch (e) {
    // A daemon that does not answer has no page to lose; the keepalive probe
    // reports that separately. Nothing here should block a restart on it.
    process.stderr.write('daemon-busy: ' + String((e && e.message) || e) + '\n');
  }
}

if (reasons.length) {
  process.stdout.write(reasons.join('\n') + '\n');
  process.exit(1);
}
process.exit(0);
