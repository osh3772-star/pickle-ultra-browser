// heredoc-cases.mjs — a comment inside a generated script is a comment, not a
// command (na9 42차 2026-12-09, ported 2026-12-10).
//
//   node tests/heredoc-cases.mjs <tree>
//
// bin/run.sh builds its listing script with an UNQUOTED here-document
// (`MARKJS=$(cat <<JSEOF … JSEOF)`), so bash expands the body: `$CSSPATHFN` and
// `$(jstr …)` are substituted on purpose (that is how a helper's JS gets in), but
// a pair of backticks in the body is a command substitution too. The body is full
// of JS comments, and a comment that names a flag in backticks ran it. Measured on
// this tree before the fix (2026-12-10): six comment lines in that one body —
//
//   // A listing that was CUT says so (`truncated=1 refs_cap=300`), because …
//   // was cut says `text_len=… text_cut=1`, and `type=`/`value_len=`/`checked=`/ …
//
// — turned their own words into commands when `open` ran. Every one of them
// happened to be an assignment (`truncated=1 refs_cap=300` exits 0), so no lane
// failed and nothing reached stderr; what was lost was the text between the
// backticks in the JS this tree emitted, which is the comment a reader of a
// generated script trusts. The shape that DOES speak is a comment holding `<`
// (a redirect) or a path (`/checked=` → "No such file or directory"), and one of
// those in the wrong place would have failed the `$( )` assignment and, under
// `set -e`, ended the command before any verdict line.
//
// What is proven here:
//   1. the scanner reads the shapes bash reads: `<<WORD`, `<<'WORD'`, `<<"WORD"`,
//      `<<\WORD`, `<<-WORD` with a tab-indented terminator, and a body that ends
//      at EOF;
//   2. a QUOTED opener is not expansion — a backtick there is text and is allowed;
//   3. every unquoted body in this tree's shell entry points carries no backtick;
//   4. the exception is real in this tree (quoted bodies exist, `<<'JSEOF'`);
//   5. the scanner is a test, not a product: the tree's own suites keep the
//      answers honest, and this one keeps the source from running again.
import { readFileSync, readdirSync, existsSync } from 'node:fs';
import { join } from 'node:path';

// A here-document opener: `<<`, an optional `-` (strip leading tabs), then the
// delimiter. The delimiter may be quoted with '…', "…" or \… — that is the
// shell's own rule for "do not expand the body" (a backslash is a prefix there,
// not a wrapping pair).
const OPENER = /<<(?!<)(-?)[ \t]*(?:'([A-Za-z_][A-Za-z0-9_]*)'|"([A-Za-z_][A-Za-z0-9_]*)"|\\([A-Za-z_][A-Za-z0-9_]*)|([A-Za-z_][A-Za-z0-9_]*))/;

// scanText(text) -> [{ line, opener, body, quote, defects: [{ line, text }] }]
// One record per here-document, so a case can ask about the body it cares about.
export function scanText(text) {
  const lines = String(text).split('\n');
  const docs = [];
  let i = 0;
  while (i < lines.length) {
    const m = lines[i].match(OPENER);
    if (!m) { i++; continue; }
    const strip = m[1] === '-';
    const word = m[2] || m[3] || m[4] || m[5];
    const quote = m[2] ? "'" : m[3] ? '"' : m[4] ? '\\' : '';
    const startLine = i + 1;
    i++;
    const body = [];
    let closed = false;
    while (i < lines.length) {
      const raw = lines[i];
      const cmp = strip ? raw.replace(/^\t+/, '') : raw;
      if (cmp === word) { closed = true; i++; break; }
      body.push({ line: i + 1, text: raw });
      i++;
    }
    docs.push({ line: startLine, word, quote, strip, closed, body, defects: [] });
  }
  for (const d of docs) {
    if (d.quote) continue;                     // '…', "…", \… : no expansion
    for (const b of d.body) {
      if (b.text.indexOf('`') >= 0) d.defects.push(b);
    }
  }
  return docs;
}

// scanFile(path) -> the documents whose body would be expanded.
export function scanFile(path) {
  return scanText(readFileSync(path, 'utf8'));
}

// The shell entry points that write code. A suite that builds its own scripts can
// keep a backtick in a quoted body; these are the files a person runs.
export function shellEntryPoints(tree) {
  const out = [];
  const bin = join(tree, 'bin');
  if (existsSync(bin)) {
    for (const n of readdirSync(bin).sort()) if (n.endsWith('.sh')) out.push(join(bin, n));
  }
  for (const n of ['pickle-bootstrap.sh']) {
    const p = join(tree, n);
    if (existsSync(p)) out.push(p);
  }
  return out;
}

const tree = process.argv[2] || '.';
let NP = 0; let NF = 0;
const ok = (name, detail) => { NP++; console.log('PASS  ' + name.padEnd(30) + ' ' + (detail || '')); };
const no = (name, detail) => { NF++; console.log('FAIL  ' + name.padEnd(30) + ' ' + (detail || '')); };
const check = (cond, name, detail) => (cond ? ok(name, detail) : no(name, detail));

// ---- 1. the scanner reads what bash reads -----------------------------------
const sample = [
  'x=$(cat <<JSEOF',                      // 1
  '  const a = 1;',                       // 2
  'JSEOF',                                // 3
  "y=$(cat <<'QSEOF'",                    // 4
  '  // a `quoted` body is the page\'s text', // 5
  'QSEOF',                                // 6
  'z=$(cat <<-TABS',                      // 7
  '\tconst b = 2;',                       // 8
  '\tTABS',                               // 9
  'w=$(cat <<"DQSEOF"',                   // 10
  '  // `also` not expanded in double quotes', // 11
  'DQSEOF',                               // 12
  'v=$(cat <<\\BSEOF',                    // 13
  '  // `backslash` quoted too',          // 14
  'BSEOF',                                // 15
  'keep',                                 // 16
].join('\n');
const docs = scanText(sample);
check(docs.length === 5, 'scan:five-docs', 'found ' + docs.length);
check(docs[0] && !docs[0].quote && docs[0].closed && docs[0].body.length === 1, 'scan:plain-body', docs[0] ? 'closed=' + docs[0].closed : 'missing');
check(docs[2] && docs[2].strip && docs[2].closed, 'scan:dash-strips-tabs', docs[2] ? 'word=' + docs[2].word : 'missing');
check(docs[1] && docs[1].defects.length === 0, 'scan:single-quote-not-expanded', docs[1] ? docs[1].defects.length + ' defects' : 'missing');
check(docs[3] && docs[3].defects.length === 0, 'scan:double-quote-not-expanded', docs[3] ? docs[3].defects.length + ' defects' : 'missing');
check(docs[4] && docs[4].defects.length === 0, 'scan:backslash-quote-not-expanded', docs[4] ? docs[4].defects.length + ' defects' : 'missing');

// A defect is found where it is, in an unquoted body, and the opener is not one.
const bad = ['run=$(cat <<JSEOF', "  // measured: `press <url> x '#nope'`", 'JSEOF'].join('\n');
const bd = scanText(bad);
check(bd.length === 1 && bd[0].defects.length === 1 && bd[0].defects[0].line === 2, 'scan:finds-the-line',
  bd[0] && bd[0].defects[0] ? 'line ' + bd[0].defects[0].line : 'not found');
// A terminator at EOF (bash allows it) still closes the body.
const eofBody = ['a=$(cat <<X', '  // `y`', 'X'].join('\n');
check(scanText(eofBody)[0].closed && scanText(eofBody)[0].defects.length === 1, 'scan:terminator-at-eof', 'ok');

// ---- 2. this tree's entries are clean --------------------------------------
const files = shellEntryPoints(tree);
check(files.length > 0, 'tree:entries-found', files.length + ' shell entries');
let expanded = 0; let defects = 0; const report = [];
for (const f of files) {
  for (const d of scanFile(f)) {
    if (d.quote) continue;
    expanded++;
    for (const b of d.defects) { defects++; report.push(f.replace(tree + '/', '') + ':' + b.line + ': ' + b.text.trim().slice(0, 80)); }
  }
}
check(defects === 0, 'tree:no-backtick-in-expanded-body',
  defects === 0 ? expanded + ' expanded bodies, 0 backticks' : defects + ' in ' + report.slice(0, 3).join(' | '));
// The exception is real: this tree keeps quoted bodies (`cat <<'USAGE'`,
// `cat <<'JSEOF'`, `<<'PYEOF'`), which are allowed to hold anything. So the rule
// cannot be "no backtick anywhere" — it is "no backtick in a body bash expands".
let quoted = 0;
for (const f of files) {
  for (const d of scanFile(f)) if (d.quote) quoted++;
}
check(quoted > 0, 'tree:quoted-bodies-exist', quoted + ' quoted bodies are not expanded');

console.log('');
console.log('heredoc-cases: ' + NP + ' PASS / ' + NF + ' FAIL');
process.exitCode = NF === 0 ? 0 : 1;
