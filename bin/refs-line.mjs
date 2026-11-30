// refs-line.mjs — what the element listing says about itself (P-46, ported).
//
//   node bin/refs-line.mjs --refs N [--truncated 1 --cap N]
//   node bin/refs-line.mjs --note '<fields line>'
//
// The listing `open` prints is capped (MAX_SNAPSHOT_ELEMENTS in
// bin/cdp-daemon.mjs: a page with thousands of controls would otherwise be a
// megabyte of lines). The daemon knew it had stopped (`truncated`), but nothing
// in the output said so, so a listing of 300 read as "this page has 300
// elements" — the same class of silent cap P-45 fixed for `extract`.
//
// The fields are one function here so the page code that prints the line and the
// browser-free cases cannot disagree about them:
//
//   complete   refs=12
//   truncated  refs=300 truncated=1 refs_cap=300
//
// `refs=` is what the list holds. `refs_cap=` is the cap the daemon applied —
// present only when the list was cut, because on a complete list the number
// says nothing a caller can use, and the field order of an unchanged line stays
// what existing readers parse.
//
// Port note (na9 15차 review): the upstream module also printed `ref_gen=` and
// `prev_gen=` from its ref-registry stack (upstream P-17 `--require-fresh-ref`).
// This tree has no ref generation — refs are the `data-pu-id` attributes the
// listing writes — so those two fields are not printed here. Nothing else about
// the rule changed.

export function refsFields(el) {
  const e = el && typeof el === 'object' ? el : {};
  const list = Array.isArray(e.elements) ? e.elements : [];
  const cap = Number(e.cap);
  const out = ['refs=' + list.length];
  if (e.truncated) {
    out.push('truncated=1');
    // A page that says "cut" without saying where is not much better than one
    // that stays quiet: the cap goes on the line (0 when the daemon did not
    // send one — the field is still true, the number is what we have).
    out.push('refs_cap=' + (Number.isFinite(cap) && cap > 0 ? cap : 0));
  }
  return out.join(' ');
}

// The line a reader gets when the list was cut. Kept here with the fields so the
// two sentences cannot drift; run.sh only writes it to stderr.
export function refsNote(line) {
  const m = /(?:^| )refs_cap=([0-9]+)/.exec(String(line || ''));
  if (!m) return '';
  const cap = Number(m[1]) || 0;
  return '요소 목록이 ' + (cap > 0 ? cap + '개' : '상한') +
    '에서 잘렸다 — 이 문서에는 더 있다 (목록은 open --scope \'#container\' 로 그 부분만, 요소 지정은 CSS 선택자로)';
}

// CLI: the page code calls this file from the browser, where there is no
// process.argv worth reading, so the CLI exists for the tests and for a human
// asking "what would the line say".
if (process.argv[1] && process.argv[1].endsWith('refs-line.mjs')) {
  const argv = process.argv.slice(2);
  const arg = (name, dflt) => {
    const i = argv.indexOf('--' + name);
    return i >= 0 ? argv[i + 1] : dflt;
  };
  // `--note <verdict fields>`: run.sh hands the line it already printed, so the
  // sentence and the fields come from the same function.
  const given = argv.find((a) => /(?:^| )refs_cap=[0-9]+/.test(a));
  if (argv.includes('--note') && given) {
    process.stdout.write(refsNote(given) + '\n');
  } else {
    const n = Number(arg('refs', '0')) || 0;
    const el = {
      elements: Array.from({ length: n }, (_, i) => ({ id: 'e' + (i + 1) })),
      truncated: Number(arg('truncated', '0')) === 1,
      cap: Number(arg('cap', '0')) || 0,
    };
    process.stdout.write(refsFields(el) + '\n');
  }
}
