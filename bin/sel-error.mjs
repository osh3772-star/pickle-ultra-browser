// sel-error.mjs — a CSS selector the engine cannot parse is the caller's typo,
// not a network or engine fault (na9 17차 2026-12-01; ported 2026-12-01).
//
// Chrome answers a bad selector with its own sentence inside the evaluation:
//
//   SyntaxError: Failed to execute 'querySelector' on 'Document':
//   'div[[' is not a valid selector.
//
// Until this rule, that throw reached bin/cdp-daemon.mjs's evaluate() as a bare
// message and run.sh's failure branch named it `code=F-NET` — the one class this
// tree has spent several rounds removing (a wrong name over a true fact: the
// network was fine, the selector was not). Measured on this tree 2026-12-01:
// `run.sh click <url> 'div[['` → `code=F-NET elapsed_s=6.6`.
//
// The predicate is one function so the daemon names the error in exactly one
// place and nothing else has to guess. A caller-supplied CSS string is the only
// way this sentence can appear: page code that fails raises its own message.
// tests/sel-error-cases.mjs runs the samples without a browser.

// isInvalidSelector(msg) -> true when the engine refused a selector it could not
// parse. Two spellings are needed: Chrome's message ("… is not a valid
// selector") and the querySelector frame ("Failed to execute 'querySelector' on
// …"), which a minified or wrapped build can produce without the first.
export function isInvalidSelector(msg) {
  const s = String(msg || '');
  return /is not a valid selector/i.test(s)
    || /Failed to execute 'querySelector(All)?' on/i.test(s);
}

// The prefix the daemon puts on the thrown message. run.sh looks for it in the
// client's stderr, so the name the caller sees comes from one place.
export const SEL_ERR_PREFIX = 'invalid_selector';

// selNote() -> the sentence a caller gets on stderr when the command ends
// F-SELECTOR because of this. Kept with the predicate so the two cannot drift.
export function selNote() {
  return '셀렉터가 CSS로 해석되지 않는다 (invalid_selector) — 따옴표·대괄호·이스케이프를 확인하거나, '
    + 'open/elements 가 준 eN 참조를 쓰라';
}

// CLI for the shell: `node bin/sel-error.mjs --note` prints the sentence, so
// run.sh writes what this module says instead of carrying a second copy.
if (process.argv[1] && process.argv[1].split('/').pop() === 'sel-error.mjs') {
  const argv = process.argv.slice(2);
  if (argv.includes('--note')) process.stdout.write(selNote() + '\n');
  else if (argv.length) process.stdout.write(String(isInvalidSelector(argv.join(' '))) + '\n');
}
