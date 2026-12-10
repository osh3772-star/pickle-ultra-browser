#!/usr/bin/env node
// sel-error-cases.mjs — a CSS selector the engine cannot parse is the caller's
// typo, and this tree says so instead of F-NET (na9 17차, ported 2026-12-01).
//
//   node tests/sel-error-cases.mjs <tree>
//
// What is proven, without a browser:
//   1. the predicate names Chrome's own two spellings and nothing else — a page
//      script's own failure, a network error and an ordinary message are not
//      selector errors (the positive control: no sentence, no invented name);
//   2. the daemon marks the throw with the one prefix and only there;
//   3. run.sh reads that name off the client's stderr and answers
//      `F-SELECTOR reason=invalid_selector`, while a timeout (rc=124) keeps
//      F-TIMEOUT — the name must not turn a slow page into a typo;
//   4. the sentence comes from the module, not from a second copy in the shell.
import { readFileSync } from 'node:fs';
import { isInvalidSelector, selNote, SEL_ERR_PREFIX } from '../bin/sel-error.mjs';

const tree = process.argv[2] || '.';
const daemonSrc = readFileSync(tree + '/bin/cdp-daemon.mjs', 'utf8');
const shellSrc = readFileSync(tree + '/bin/run.sh', 'utf8');

let NP = 0; let NF = 0;
const ok = (n, d) => { NP++; console.log('PASS  ' + String(n).padEnd(30) + ' ' + (d || '')); };
const no = (n, d) => { NF++; console.log('FAIL  ' + String(n).padEnd(30) + ' ' + (d || '')); };
const check = (c, n, d) => (c ? ok(n, d) : no(n, d));

// ---- 1. the predicate (the engine's own words, measured on this host) --------
const CHROME = "SyntaxError: Failed to execute 'querySelector' on 'Document': 'div[[' is not a valid selector.";
check(isInvalidSelector(CHROME), 'pred:chrome-sentence', 'the sentence measured on 2026-12-01');
check(isInvalidSelector("Failed to execute 'querySelectorAll' on 'Element': 'a[[' is not a valid selector."),
  'pred:queryselectorall', 'the *All spelling');
check(isInvalidSelector("SyntaxError: Failed to execute 'querySelectorAll' on 'Document': 'a[[' is not a valid selector."),
  'pred:both', 'both spellings together');
// Positive controls: nothing else may be named a selector error.
check(!isInvalidSelector('net::ERR_NAME_NOT_RESOLVED'), 'pred:net', 'a network failure stays a network failure');
check(!isInvalidSelector('TypeError: Cannot read properties of null (reading \'click\')'), 'pred:page-error',
  'a page script\'s own failure is not a typo');
check(!isInvalidSelector(''), 'pred:empty', '');
check(!isInvalidSelector(null) && !isInvalidSelector(undefined), 'pred:not-a-string', '');

// ---- 2. the daemon names it in exactly one place ----------------------------
check(new RegExp("import \\{ isInvalidSelector, SEL_ERR_PREFIX \\} from './sel-error.mjs'").test(daemonSrc),
  'daemon:imports-rule', 'one module owns the predicate');
check(/if \(isInvalidSelector\(msg\)\) throw new Error\(SEL_ERR_PREFIX \+ ': ' \+ String\(msg\)\.slice\(0, 400\)\);/.test(daemonSrc),
  'daemon:names-throw', 'the prefix comes from the module');
check((daemonSrc.match(/isInvalidSelector\(/g) || []).length === 1, 'daemon:one-call-site',
  'calls=' + (daemonSrc.match(/isInvalidSelector\(/g) || []).length);

// ---- 3. the shell classifies it, and only for a real failure ----------------
const branch = /run_client "\$TMPJS" mutating[\s\S]*?if \[ \$RC -ne 0 \]; then([\s\S]*?)CODE=F-NET;/.exec(shellSrc);
check(!!branch, 'shell:failure-branch', 'the mutating-action branch was found');
const b = branch ? branch[1] : '';
check(/"\$RC" -ne 124/.test(b), 'shell:timeout-excluded', 'rc=124 keeps F-TIMEOUT and is not called a typo');
check(/grep -q 'invalid_selector'/.test(b), 'shell:greps-name', 'reads the name off the client stderr');
check(/result_line "\$ACT" fail F-SELECTOR 0 none "url=\$URLT? reason=invalid_selector"/.test(b), 'shell:verdict-line',
  'F-SELECTOR reason=invalid_selector (na9 99차 P-181: the caller\'s address is printed as ONE token, URLT)');
check(/sel-error\.mjs" --note/.test(b), 'shell:sentence-from-module', 'the sentence is not a second copy');

// ---- 4. the sentence ---------------------------------------------------------
const note = selNote();
check(/invalid_selector/.test(note), 'note:names-the-reason', note);
check(/eN/.test(note), 'note:says-what-to-use-instead', 'points at the ref the listing gave');
check(!/[\r\n]/.test(note), 'note:one-line', 'len=' + note.length);
check(SEL_ERR_PREFIX === 'invalid_selector', 'prefix:stable', SEL_ERR_PREFIX);

console.log('\n' + NP + ' PASS / ' + NF + ' FAIL');
process.exit(NF ? 1 : 0);
