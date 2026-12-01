#!/usr/bin/env node
// procs-budget.mjs — does this host have process slots left for a browser?
// (P-56, na9 17차 2026-12-01; ported 2026-12-01)
//
// The failure this answers is one this tree already meets: on the runtime host
// the whole uid runs under RLIMIT_NPROC=256 (measured here 2026-12-01:
// `Max processes 256 256`, `ulimit -u` = 256, nproc 2), one Chrome tree holds
// ~140-153 threads, and the daemon plus a suite holds ~27. When the slots run
// out the symptom is never a slot message: Chromium dies with "pthread_create:
// Resource temporarily unavailable", `Cannot fork` or a bare `Aborted`, and the
// command that was running reports F-NET / F-JS, which reads like a defect of
// this tree. Several suites here already carry a SKIP branch for exactly that
// symptom (tests/test-startup.sh `starved()`, tests/test-daemon-guard.sh), so
// the condition is known — but nothing answered "will a launch work right now?"
// before one was tried, and the place a person looks before blaming the tree is
// bin/doctor.sh.
//
// Rules, in one place so they are testable without a browser:
//   1. The limit is the soft Max processes value from /proc/self/limits, which
//      is what RLIMIT_NPROC enforces. A missing file or an 'unlimited' line is
//      reported as such, never as 0 slots.
//   2. 'used' counts THREADS of this real uid, because that is what RLIMIT_NPROC
//      counts on Linux (one process with 9 threads costs 9). A pid whose status
//      cannot be read is skipped, not guessed.
//   3. The verdict is about a launch, not about the host in the abstract:
//        free < need          starve  a launch now fails with EAGAIN
//        need <= free < need+spare  tight   one tree fits, a second browser does not
//        free >= need + spare ok      a launch has room
//      'need' is one Chrome tree (150) and 'spare' is the daemon and a suite
//      (40; tests/run-tests reports max_threads=27 here).
//   4. It never fails the check: doctor's exit code is about whether this tree
//      can work at all, and a busy host is a condition to report, not a defect.
//
// What this deliberately does not do: kill anything, change the launch flags,
// decide the concurrency of a suite, or read another uid's processes.
//
// Port note (na9 17차 review): upstream's `starve` sentence advises
// `PU_RENDERER_LIMIT=1` (~133 threads). This tree has no PU_RENDERER_LIMIT
// (13차 "not taken"), so the sentence names the lever this tree does have —
// stopping the other browser with `bin/run.sh stop` — instead of advice it
// cannot honour. Nothing else about the rules changed.
//
// Pure except for probeProc(), which reads /proc. CLI at the bottom for
// bin/doctor.sh; tests/procs-cases.mjs imports the functions directly.
import { readdirSync, readFileSync, statSync } from 'node:fs';

// One Chrome tree, measured on this class of host: 140-153 threads with the
// spare renderer, 133 with --renderer-process-limit=1.
export const NEED = 150;
// The daemon plus a running suite: run-tests' own max_threads was 27 there.
export const SPARE = 40;

// parseLimits(text): the soft/hard Max processes pair from /proc/self/limits.
// The line is "Max processes   256   256   processes "; the numbers are the soft
// and hard limits, so a trailing-digit match would find nothing and call every
// host unlimited.
export function parseLimits(text) {
  const line = String(text || '').split('\n').find((l) => l.startsWith('Max processes'));
  if (!line) return null;
  const m = line.match(/\s(\d+)\s+(\d+)\s+\S+\s*$/);
  if (!m) return null;                       // e.g. "... unlimited unlimited processes"
  const soft = Number(m[1]);
  const hard = Number(m[2]);
  if (!Number.isFinite(soft) || !Number.isFinite(hard)) return null;
  return { soft, hard, line: line.trim() };
}

// budget({limit, used, need, spare}): the verdict a caller can act on.
// An unknown count is not a fault: macOS has no /proc and a container may hide
// it, so 'unknown' is a SKIP, never a pass.
export function budget(facts = {}) {
  const need = Number(facts.need || NEED);
  const spare = Number(facts.spare === undefined ? SPARE : facts.spare);
  const limit = facts.limit === undefined || facts.limit === null ? 0 : Number(facts.limit);
  const used = facts.used === undefined || facts.used === null ? null : Number(facts.used);
  if (!limit || !Number.isFinite(limit)) return { verdict: 'unlimited', limit: 0, used, free: null, need, spare, critical: 0 };
  if (used === null || !Number.isFinite(used)) return { verdict: 'unknown', limit, used: null, free: null, need, spare, critical: 0 };
  const free = Math.max(0, limit - used);
  let verdict = 'ok';
  if (free < need) verdict = 'starve';
  else if (free < need + spare) verdict = 'tight';
  return { verdict, limit, used, free, need, spare, critical: 0 };
}

// budgetFields(f): the machine half, for a caller that parses instead of reads.
//   used=41 limit=256 free=215 need=150 verdict=ok
// Unlimited hosts print the verdict alone: a limit of 0 is not a number a
// caller can compare.
export function budgetFields(facts = {}) {
  const b = facts.verdict ? facts : budget(facts);
  const put = (k, v) => (v === null || v === undefined || v === '') ? '' : ' ' + k + '=' + v;
  return 'verdict=' + b.verdict + put('used', b.used) + put('limit', b.limit || null)
    + put('free', b.free) + put('need', b.need) + put('spare', b.spare);
}

// doctorLine(facts): the one line doctor prints — LEVEL<TAB>sentence.
// doctor.sh only chooses which counter the level feeds; every sentence and every
// threshold is here, so the cases can pin them.
export function doctorLine(facts = {}) {
  const b = facts.verdict ? facts : budget(facts);
  const need = b.need;
  const spare = b.spare;
  const used = 'used=' + b.used + ' limit=' + b.limit + ' free=' + b.free;
  if (b.verdict === 'unlimited') {
    return 'SKIP\tno Max processes limit on this host (no /proc/self/limits line, or it says unlimited)';
  }
  if (b.verdict === 'unknown') {
    return 'SKIP\tMax processes ' + b.limit + ', but this uid\'s thread count could not be read (/proc/<pid>/task)';
  }
  if (b.verdict === 'starve') {
    return 'WARN\t' + b.used + '/' + b.limit + ' process slots in use, ' + b.free + ' free — a launch now fails with '
      + 'pthread_create EAGAIN; stop the other browser first (bin/run.sh stop) and launch again [' + used + ' need=' + need + ']';
  }
  if (b.verdict === 'tight') {
    return 'WARN\t' + b.used + '/' + b.limit + ' process slots in use, ' + b.free + ' free — one Chrome tree fits (~' + need
      + '), a second browser does not; whichever starts second will hit EAGAIN [' + used + ' need=' + need + ' spare=' + spare + ']';
  }
  return 'PASS\t' + b.used + '/' + b.limit + ' process slots in use, ' + b.free + ' free — room for one Chrome tree (~'
    + need + ') and the daemon (~' + spare + ') [' + used + ' need=' + need + ']';
}

// probeProc({root, uid}): the two numbers, read from a procfs. Anything that
// cannot be read stays null instead of becoming a zero someone would act on.
export function probeProc(opts = {}) {
  const root = String(opts.root || '/proc');
  const uid = opts.uid === undefined
    ? (typeof process.getuid === 'function' ? process.getuid() : null) : opts.uid;
  const out = { limit: 0, soft: 0, hard: 0, used: null, processes: 0, source: 'none', denied: 0 };
  try {
    const lim = parseLimits(readFileSync(root + '/self/limits', 'utf8'));
    if (lim) { out.limit = lim.soft; out.soft = lim.soft; out.hard = lim.hard; out.source = 'limits'; }
  } catch { /* no procfs (macOS) or no limits file: reported as unlimited */ }
  if (uid === null || uid === undefined) return out;
  let names = [];
  try { names = readdirSync(root); } catch { return out; }
  let used = 0, procs = 0, denied = 0;
  for (const name of names) {
    if (!/^\d+$/.test(name)) continue;
    try {
      if (statSync(root + '/' + name).uid !== uid) continue;
      used += readdirSync(root + '/' + name + '/task').length;
      procs++;
    } catch { denied++; }
  }
  if (procs > 0) { out.used = used; out.processes = procs; out.denied = denied; }
  return out;
}

// --- CLI ---------------------------------------------------------------------
//   node bin/procs-budget.mjs --doctor     LEVEL<TAB>sentence (doctor.sh prints it)
//   node bin/procs-budget.mjs --field      verdict=… used=… limit=… free=… need=…
//   node bin/procs-budget.mjs --json       the facts, for a script
// Exit code is 0 in every case: an unreadable host is not this command's failure.
if (process.argv[1] && process.argv[1].split('/').pop() === 'procs-budget.mjs') {
  const argv = process.argv.slice(2);
  const probe = probeProc();
  const b = budget(probe);
  if (argv.includes('--json')) {
    process.stdout.write(JSON.stringify({ ...probe, ...b }) + '\n');
  } else if (argv.includes('--field')) {
    process.stdout.write(budgetFields(b) + '\n');
  } else {
    process.stdout.write(doctorLine(b) + '\n');
  }
}
