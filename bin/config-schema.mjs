#!/usr/bin/env node
// config-schema.mjs — what this tree's config.env may say (P-85, na9 37차)
//
// The tree locks the format of every file a caller hands it: plan.json (P-77),
// skill.json (P-83). config.env was the one left, and it is the one that is
// *sourced*, so a mistake in it is worse than a mistake in the others. Measured
// on this tree (2026-12-03) before this module:
//
//   * `PICKLE_ULTRA_HEADLESS = 1` (spaces around `=`) is valid shell: bash runs
//     a command named PICKLE_ULTRA_HEADLESS, which does not exist. run.sh sources
//     pu-config.sh with `set -e`, so every command died with rc=127 and one line
//     of bash's own text — the setting the author wrote never applied.
//   * `PICKLE_ULTRA_EPHEMERAL=1\r\n` (a file edited on Windows) sets the value
//     to `1\r`; every comparison in the tree is `= "1"`, so the flag was
//     silently off. Nothing anywhere said so.
//   * `PICKLE_ULTRA_EPHEMERAL=true` is the same class in a different way: the
//     value is a string the tree never reads as one of its two answers, so the
//     author's `true` meant `off`.
//   * `PICKLE_ULTRA_HEADLES=0` (a typo) was exported by `set -a` and read by
//     nobody: no error, no note, no effect.
//
// The rule here is "a line is applied, or it is named". This module is pure (no
// filesystem, no subprocess) except for the one helper that reads the tree's own
// source to learn which keys exist; the judgements live here so doctor, the
// tests and a human running this file all get the same answer.
//
// What it does NOT do: it never decides that a value is *wrong for a person*
// (a 4 MB settle budget is their business). Only shapes the tree would misread
// are problems, and only for keys whose type the tree documents.
//
//   node bin/config-schema.mjs [--tree DIR] [file]   verdict line, then one line per problem
//   node bin/config-schema.mjs --help
//
// Exit: 0 always for a file it could read (a diagnostic, like `state check`);
// 2 for a usage error. `config=absent` is not a failure — defaults apply.

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));

// --- the keys whose value the tree reads as a shape --------------------------
// Only the keys config.env.example documents, because those are the ones a
// caller is invited to write, and the ones whose reading is a comparison rather
// than a string. `AUTH_SKIP_HOSTS`/`PU_CHROME_ARGS` are strings; they are listed
// so that a documented key is never called unknown, not so that they are judged.
//   bool: the tree compares against "1" everywhere (`[ "${X:-}" = "1" ]`), so
//         `true`, `yes` and `on` are all "off". `0` and empty are off.
//   int:  read with $(( )) or `[ -lt ]`; `4000ms` is 0 or a syntax error at the
//         use site, not a number.
export const TYPED = Object.freeze({
  PICKLE_ULTRA_CHROME: 'string',   // path — resolved by pu_resolve_chrome
  PU_SETTLE_MS: 'int',
  PICKLE_ULTRA_HEADLESS: 'bool',
  IDLE_STOP_SEC: 'int',
  PICKLE_ULTRA_EPHEMERAL: 'bool',
  PU_EPHEMERAL_MIN_MB: 'int',
  PU_CHROME_ARGS: 'string',        // extra Chromium flags, quoting is the caller's
  AUTH_SKIP_HOSTS: 'string',       // comma separated host or host/path
  PU_LLM_BASE_URL: 'string',       // judgement gate: endpoint base (no trailing /)
  PU_LLM_MODEL: 'string',
  PU_LLM_KEY_ENV: 'string',        // NAME of the variable that holds the key
  PU_LLM_KEY_ENV_FILE: 'string',   // optional file to read that one variable from
  PU_LLM_TIMEOUT_MS: 'int',
  PU_LLM_MAX_TOKENS: 'int',
  PU_LLM_MAX_PAGE_CHARS: 'int',
});

// Keys that begin with one of these are ours: a name in this space that the
// tree never reads is a typo, not a foreign variable a caller meant to export
// to some other program.
const OUR_PREFIX = /^(PU_|PICKLE_ULTRA_)/i;

const KEY_RE = /^([A-Za-z_][A-Za-z0-9_]*)=(.*)$/;

// --- reading the tree's own keys --------------------------------------------
// The vocabulary must not be a second copy of the source: it is the source.
// Every key this tree reads appears as an identifier in bin/*.sh, bin/*.mjs or
// bin/*.py (the vault, route cache and rate window read a few in Python, which
// na9's tree does not), so a name that appears in none of them is read by
// nobody. Scanning the tree also gives the suggestion list for a typo
// ("PICKLE_ULTRA_HEADLES" → HEADLESS).
export function sourceIndex(home) {
  const bin = path.join(home, 'bin');
  const words = new Set();
  let files = [];
  try {
    files = fs.readdirSync(bin).filter((f) => /\.(sh|mjs|py)$/.test(f) && !f.startsWith('.'));
  } catch {
    return words;
  }
  for (const f of files) {
    let text = '';
    try { text = fs.readFileSync(path.join(bin, f), 'utf8'); } catch { continue; }
    // Whole-line comments are not code: a comment may quote a spelling this
    // tree does not read (this module's own header quotes the typo
    // `PICKLE_ULTRA_HEADLES`), and a word in a comment must not turn a typo
    // into a "known" key.
    const code = text.split('\n').filter((l) => !/^\s*(#|\/\/|\*|\/\*)/.test(l)).join('\n');
    for (const m of code.matchAll(/[A-Za-z_][A-Za-z0-9_]{2,}/g)) words.add(m[0]);
  }
  return words;
}

// --- one line ----------------------------------------------------------------
// Returns { kind, key?, value?, quoted?, problem? } — mirroring what bash does
// with the line, so "applied" and "named" can be decided per line.
export function parseLine(raw) {
  const crlf = raw.endsWith('\r');
  const line = crlf ? raw.slice(0, -1) : raw;
  const body = line.replace(/^\s+/, '');
  if (body === '') return { kind: 'blank', crlf };
  if (body.startsWith('#')) return { kind: 'comment', crlf };

  let rest = body;
  let exported = false;
  const ex = /^export\s+/.exec(rest);
  if (ex) { exported = true; rest = rest.slice(ex[0].length); }

  const m = KEY_RE.exec(rest);
  if (!m) {
    // `KEY = 1` with spaces, `KEY: 1`, `KEY 1`: bash tries to run a command
    // named KEY. When the name part is not a shell name at all (`A-B=1`,
    // `1KEY=1`, `PU LEAN=1`), bash refuses the assignment outright.
    const keyLike = /^([^\s=]+)\s*=/.exec(rest);
    if (keyLike && !/^[A-Za-z_][A-Za-z0-9_]*$/.test(keyLike[1])) {
      return { kind: 'other', exported, crlf, key: keyLike[1], code: 'bad-key' };
    }
    return { kind: 'other', exported, crlf, key: keyLike ? keyLike[1] : '', code: 'not-assignment' };
  }

  const key = m[1];
  const after = m[2];
  // A value in the tree's shell may be quoted, may be a command substitution,
  // and may be followed by a comment. Anything else after the value is an
  // argument to a command bash would run — the same fatality as `KEY = 1`.
  if (after.startsWith("'")) {
    const end = after.indexOf("'", 1);
    if (end < 0) return { kind: 'assign', key, crlf, code: 'unbalanced-quote', quoted: 'single' };
    const tail = after.slice(end + 1);
    if (!isTailOk(tail)) return { kind: 'assign', key, crlf, code: 'extra-words', value: after.slice(1, end) };
    return { kind: 'assign', key, value: after.slice(1, end), quoted: 'single', exported, crlf };
  }
  if (after.startsWith('"')) {
    let i = 1, out = '';
    for (; i < after.length; i++) {
      const c = after[i];
      if (c === '\\' && i + 1 < after.length) { out += after[i + 1]; i++; continue; }
      if (c === '"') break;
      out += c;
    }
    if (i >= after.length) return { kind: 'assign', key, crlf, code: 'unbalanced-quote', quoted: 'double' };
    const tail = after.slice(i + 1);
    if (!isTailOk(tail)) return { kind: 'assign', key, crlf, code: 'extra-words', value: out };
    return { kind: 'assign', key, value: out, quoted: 'double', exported, crlf };
  }
  const sp = after.search(/\s/);
  const value = sp < 0 ? after : after.slice(0, sp);
  const tail = sp < 0 ? '' : after.slice(sp);
  // A shell expression is not judged as a value: the tree cannot prove what
  // `$(hostname)` settles to, and neither can this file.
  const shell = /\$\(|`|\$\{/.test(value);
  if (!shell && !isTailOk(tail)) return { kind: 'assign', key, crlf, code: 'extra-words', value };
  return { kind: 'assign', key, value, quoted: null, exported, shell, crlf };
}

// Everything after a value must be whitespace or a comment.
function isTailOk(tail) {
  const t = tail.replace(/^\s+/, '');
  return t === '' || t.startsWith('#');
}

// --- the value's shape -------------------------------------------------------
// A documented key with a value its reader cannot use. No check for a key whose
// type the tree does not document: silence that is not a claim.
export function valueProblem(key, value) {
  const type = TYPED[key];
  if (!type || type === 'string') return null;
  if (type === 'bool') {
    if (value === '' || value === '0' || value === '1') return null;
    return { code: 'bad-value', detail: 'this flag is on only when it is exactly 1 (and off for 0 or empty); "' + trunc(value) + '" reads as off' };
  }
  if (type === 'int') {
    if (value === '') return null;             // "pin nothing" is the documented default
    if (/^[0-9]+$/.test(value)) return null;
    return { code: 'bad-value', detail: 'an integer is expected; "' + trunc(value) + '" is read as 0 or fails at the use site' };
  }
  return null;
}

function trunc(v, n = 32) {
  const s = String(v);
  return s.length > n ? s.slice(0, n) + '…' : s;
}

// --- edit distance, for a suggestion ----------------------------------------
export function nearest(key, candidates) {
  const k = key.toUpperCase();
  let best = '', bestD = Infinity;
  for (const c of candidates) {
    if (c === key) return { key: c, d: 0 };
    if (Math.abs(c.length - k.length) > 3) continue;
    const d = distance(k, c);
    if (d < bestD) { bestD = d; best = c; }
  }
  return bestD <= 3 ? { key: best, d: bestD } : null;
}

function distance(a, b) {
  const m = a.length, n = b.length;
  let prev = Array.from({ length: n + 1 }, (_, j) => j);
  for (let i = 1; i <= m; i++) {
    const cur = [i];
    for (let j = 1; j <= n; j++) {
      cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    }
    prev = cur;
  }
  return prev[n];
}

// --- the whole file ----------------------------------------------------------
export function checkConfig(text, opts = {}) {
  const known = opts.known instanceof Set ? opts.known : (opts.home ? sourceIndex(opts.home) : new Set());
  const problems = [];
  const settings = [];
  const firstSeen = new Map();
  const lines = String(text).split('\n');
  if (lines.length && lines[lines.length - 1] === '') lines.pop();   // trailing newline is not a line

  lines.forEach((raw, i) => {
    const n = i + 1;
    const p = parseLine(raw);
    // A comment or a blank line ending in \r is harmless; a value is not.
    if (p.crlf && p.kind === 'assign') {
      problems.push({ code: 'crlf', line: n, key: p.key, detail: 'the line ends with a carriage return, so the value keeps a trailing \\r — every comparison in the tree then misses (a file edited on Windows)' });
    }
    if (p.kind !== 'assign' && p.code) {
      problems.push({
        code: p.code, line: n, key: p.key,
        detail: p.code === 'bad-key'
          ? 'not a shell name (letters, digits and _ , not starting with a digit) — bash refuses this assignment'
          : 'bash runs this line as a command named ' + (p.key || '(none)') + ', not as a setting: nothing is assigned',
      });
      return;
    }
    if (p.kind === 'assign' && p.code) {
      problems.push({
        code: p.code, line: n, key: p.key,
        detail: p.code === 'unbalanced-quote' ? 'the opening quote is never closed — bash refuses the whole file' : 'words after the value: bash treats them as the arguments of a command',
      });
      return;
    }
    if (p.kind !== 'assign') return;

    settings.push({ line: n, key: p.key, exported: !!p.exported });
    // duplicate with a different value: the last one wins and the first is gone
    if (firstSeen.has(p.key)) {
      const prior = firstSeen.get(p.key);
      if (prior.value !== p.value) {
        problems.push({ code: 'duplicate', line: n, key: p.key, detail: 'line ' + prior.line + ' sets a different value (' + trunc(prior.value) + '); the later line wins and the earlier one is silently lost' });
      }
    } else {
      firstSeen.set(p.key, { line: n, value: p.value });
    }
    if (p.shell) return;                       // a shell expression is not judged
    const bad = valueProblem(p.key, p.value);
    if (bad) problems.push({ code: bad.code, line: n, key: p.key, detail: bad.detail });
    if (!known.size) return;                   // no source to compare against
    if (known.has(p.key)) return;
    if (!OUR_PREFIX.test(p.key)) {
      const near = nearest(p.key, [...known].filter((w) => w.length >= 6));
      if (!near) return;                       // someone else's variable: not ours to judge
      problems.push({ code: 'unknown-key', line: n, key: p.key, detail: 'no such key in this tree (did you mean ' + near.key + '?)' });
      return;
    }
    const near = nearest(p.key, [...known]);
    problems.push({ code: 'unknown-key', line: n, key: p.key, detail: 'this tree never reads this key' + (near ? ' (did you mean ' + near.key + '?)' : '') });
  });

  const codes = {};
  for (const p of problems) codes[p.code] = (codes[p.code] || 0) + 1;
  return { level: problems.length ? 'bad' : 'ok', problems, settings, codes };
}

// The line every caller parses (doctor, tests, a human). Field order is fixed.
export function verdictLine(result) {
  if (!result || result.level === 'absent') return 'config=absent';
  if (result.level === 'unreadable') return 'config=unreadable';
  if (result.level === 'ok') return 'config=ok settings=' + result.settings.length;
  const codes = Object.entries(result.codes).map(([c, n]) => c + ':' + n).join(',');
  const lines = result.problems.map((p) => p.line).join(',');
  return 'config=bad problems=' + result.problems.length + ' codes=' + codes + ' lines=' + lines;
}

export function problemText(p) {
  return 'line ' + p.line + ': ' + p.code + (p.key ? ' ' + p.key : '') + ' — ' + p.detail;
}

// --- CLI ---------------------------------------------------------------------
function main(argv) {
  const args = argv.slice(2);
  if (args[0] === '--help' || args[0] === '-h') {
    process.stdout.write('usage: node bin/config-schema.mjs [--tree DIR] [config.env]\n' +
      '\n' +
      'Says whether every line of the tree\'s config.env is applied, and names the\n' +
      'ones that are not (a line bash runs as a command, a carriage return, a value\n' +
      'the reader cannot use, a key this tree never reads). Without a path it reads\n' +
      '<tree>/config.env. Exit 0 for a readable file, 0 or 2 for usage.\n');
    return 0;
  }
  // The vocabulary is always THIS tree's source, wherever the file being
  // checked lives (a test fixture, a copy). A file's own directory says nothing
  // about which keys the tree reads.
  let home = path.join(HERE, '..');
  let rest = args.slice();
  if (rest[0] === '--tree') {
    if (!rest[1]) { process.stderr.write('config-schema: --tree needs a directory\n'); return 2; }
    home = path.resolve(rest[1]); rest = rest.slice(2);
  }
  if (rest.length > 1) { process.stderr.write('config-schema: one file at a time\n'); return 2; }
  const file = rest[0] ? path.resolve(rest[0]) : path.join(home, 'config.env');
  if (!fs.existsSync(file)) { process.stdout.write('config=absent\n'); return 0; }
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch { process.stdout.write('config=unreadable\n'); return 0; }
  const res = checkConfig(text, { home });
  process.stdout.write(verdictLine(res) + '\n');
  for (const p of res.problems) process.stdout.write(problemText(p) + '\n');
  return 0;
}

// A filename comparison, not a URL one: this file stays in bin/ and is never
// bundled, but the class P-73 caught twice is decided here the safe way.
if (process.argv[1] && process.argv[1].split('/').pop() === 'config-schema.mjs') {
  process.exit(main(process.argv));
}
