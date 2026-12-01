#!/usr/bin/env node
// procs-cases.mjs — the process-budget rules of bin/procs-budget.mjs, without a
// browser and without depending on how busy this host happens to be (P-56,
// na9 17차 2026-12-01; ported 2026-12-01). Run by tests/test-doctor-procs.sh.
//
//   node tests/procs-cases.mjs <tree>
//
// Every case prints PASS/FAIL and the file ends with "cases: N PASS / M FAIL",
// the shape tests/run-tests.sh aggregates.
//
// Port note (na9 17차 review): upstream's starve sentence advises
// `PU_RENDERER_LIMIT=1`; this tree has no PU_RENDERER_LIMIT (13차 "not taken"),
// so the case asks for the lever this tree has (`bin/run.sh stop`) instead.
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { NEED, SPARE, budget, budgetFields, doctorLine, parseLimits, probeProc } from '../bin/procs-budget.mjs';

let np = 0, nf = 0;
const ok = (name, detail) => { np++; console.log('PASS  ' + name.padEnd(28) + ' ' + detail); };
const no = (name, detail) => { nf++; console.log('FAIL  ' + name.padEnd(28) + ' ' + detail); };
const eq = (name, got, want) => {
  const g = JSON.stringify(got), w = JSON.stringify(want);
  if (g === w) ok(name, g); else no(name, 'got ' + g + ' want ' + w);
};
const has = (name, hay, needle) => (String(hay).indexOf(needle) >= 0 ? ok(name, needle) : no(name, 'missing ' + needle));

// The real line from this class of host's /proc/self/limits (measured
// 2026-12-01: `Max processes 256 256`) and the shapes another host can answer
// with.
const HOST_LIMITS = [
  'Limit                     Soft Limit           Hard Limit           Units     ',
  'Max processes             256                  256                  processes ',
  'Max open files            1048576              1048576              files     ',
].join('\n');

// ---- parseLimits ------------------------------------------------------------
eq('limits-soft', parseLimits(HOST_LIMITS) && parseLimits(HOST_LIMITS).soft, 256);
eq('limits-hard', parseLimits(HOST_LIMITS) && parseLimits(HOST_LIMITS).hard, 256);
eq('limits-unlimited', parseLimits('Max processes             unlimited            unlimited            processes '), null);
eq('limits-missing', parseLimits('Max open files            1024                 1024                 files     '), null);
eq('limits-empty', parseLimits(''), null);
eq('limits-null', parseLimits(null), null);
eq('limits-split', parseLimits('Max processes             100                  400                  processes ').soft, 100);
eq('limits-garbage', parseLimits('Max processes             lots                 more                 processes '), null);
eq('limits-no-trailing-word', parseLimits('Max processes 256 256'), null);

// ---- budget thresholds (need=150, spare=40 on this host) ---------------------
eq('need-constant', NEED, 150);
eq('spare-constant', SPARE, 40);
eq('b-free-at-need', budget({ limit: 256, used: 106 }).verdict, 'tight');
eq('b-free-below-need', budget({ limit: 256, used: 107 }).verdict, 'starve');
eq('b-free-at-need+spare', budget({ limit: 256, used: 66 }).verdict, 'ok');
eq('b-free-just-under', budget({ limit: 256, used: 67 }).verdict, 'tight');
eq('b-free-over', budget({ limit: 256, used: 41 }).free, 215);
eq('b-used-over-limit', budget({ limit: 256, used: 300 }).free, 0);
eq('b-used-over-limit-verdict', budget({ limit: 256, used: 300 }).verdict, 'starve');
eq('b-no-limit', budget({ limit: 0, used: 10 }).verdict, 'unlimited');
eq('b-no-limit-free', budget({ limit: 0, used: 10 }).free, null);
eq('b-no-used', budget({ limit: 256, used: null }).verdict, 'unknown');
eq('b-never-critical', [budget({ limit: 256, used: 250 }), budget({ limit: 0 }), budget({ limit: 256 })]
  .map((b) => b.critical).join(','), '0,0,0');
eq('b-custom-need', budget({ limit: 300, used: 200, need: 150 }).verdict, 'starve');
eq('b-custom-need-ok', budget({ limit: 300, used: 200, need: 50, spare: 10 }).verdict, 'ok');

// ---- budgetFields -----------------------------------------------------------
eq('f-ok', budgetFields(budget({ limit: 256, used: 41 })),
  'verdict=ok used=41 limit=256 free=215 need=150 spare=40');
eq('f-starve', budgetFields(budget({ limit: 256, used: 243 })),
  'verdict=starve used=243 limit=256 free=13 need=150 spare=40');
eq('f-unlimited', budgetFields(budget({ limit: 0 })), 'verdict=unlimited need=150 spare=40');
eq('f-unknown', budgetFields(budget({ limit: 256 })), 'verdict=unknown limit=256 need=150 spare=40');

// ---- doctorLine -------------------------------------------------------------
const line = (f) => doctorLine(budget(f));
const lvl = (s) => s.split('\t')[0];
eq('d-ok-level', lvl(line({ limit: 256, used: 41 })), 'PASS');
eq('d-tight-level', lvl(line({ limit: 256, used: 90 })), 'WARN');
eq('d-starve-level', lvl(line({ limit: 256, used: 243 })), 'WARN');
eq('d-unlimited-level', lvl(line({ limit: 0 })), 'SKIP');
eq('d-unknown-level', lvl(line({ limit: 256 })), 'SKIP');
eq('d-one-tab', line({ limit: 256, used: 41 }).split('\t').length, 2);
has('d-starve-mitigation', line({ limit: 256, used: 243 }), 'bin/run.sh stop');
eq('d-starve-no-phantom-knob', line({ limit: 256, used: 243 }).indexOf('PU_RENDERER_LIMIT'), -1);
has('d-starve-signature', line({ limit: 256, used: 243 }), 'pthread_create EAGAIN');
has('d-tight-second-browser', line({ limit: 256, used: 90 }), 'a second browser does not');
has('d-ok-numbers', line({ limit: 256, used: 41 }), '41/256 process slots in use, 215 free');
has('d-unlimited-why', line({ limit: 0 }), '/proc/self/limits');
has('d-custom-need-shown', doctorLine(budget({ limit: 256, used: 41, need: 99 })), 'need=99');

// ---- probeProc (a fake procfs, then this host) ------------------------------
const root = mkdtempSync(join(tmpdir(), 'procsbud-'));
try {
  const fake = join(root, 'proc');
  mkdirSync(join(fake, 'self'), { recursive: true });
  writeFileSync(join(fake, 'self', 'limits'), HOST_LIMITS + '\n');
  for (const [pid, threads] of [['100', 3], ['101', 4], ['102', 1]]) {
    for (let i = 0; i < threads; i++) mkdirSync(join(fake, pid, 'task', String(i + 1)), { recursive: true });
  }
  writeFileSync(join(fake, 'uptime'), '1 1\n');          // a non-pid entry is skipped
  const p = probeProc({ root: fake });
  eq('p-limit', p.limit, 256);
  eq('p-used', p.used, 8);
  eq('p-processes', p.processes, 3);
  eq('p-source', p.source, 'limits');
  eq('p-uid-skip', probeProc({ root: fake, uid: 0 }).used === null || probeProc({ root: fake, uid: 0 }).used === 0, true);
  const none = probeProc({ root: join(root, 'missing') });
  eq('p-no-procfs-limit', none.limit, 0);
  eq('p-no-procfs-used', none.used, null);
  eq('p-no-procfs-verdict', budget(none).verdict, 'unlimited');
  const host = probeProc();
  eq('h-limit-positive', host.limit > 0, true);
  eq('h-used-positive', Number.isInteger(host.used) && host.used > 0, true);
  eq('h-used-under-limit', host.used <= host.limit, true);
  console.log('INFO  host budget: ' + budgetFields(budget(host)) + ' (' + host.processes + ' processes)');
} finally {
  rmSync(root, { recursive: true, force: true });
}

// ---- the CLI answers, and never fails a build -------------------------------
import { spawnSync } from 'node:child_process';
{
  const mod = new URL('../bin/procs-budget.mjs', import.meta.url).pathname;
  const doc = spawnSync(process.execPath, [mod, '--doctor'], { encoding: 'utf8' });
  const fld = spawnSync(process.execPath, [mod, '--field'], { encoding: 'utf8' });
  eq('cli-doctor-rc', doc.status, 0);
  eq('cli-field-rc', fld.status, 0);
  eq('cli-doctor-two-fields', String(doc.stdout).trim().split('\t').length, 2);
  eq('cli-field-names-need', String(fld.stdout).trim().indexOf('need=150') > 0, true);
}

console.log('cases: ' + np + ' PASS / ' + nf + ' FAIL');
process.exitCode = nf ? 1 : 0;
