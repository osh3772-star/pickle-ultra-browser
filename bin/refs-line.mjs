// refs-line.mjs — what the element listing says about itself (P-46, P-58, ported).
//
//   node bin/refs-line.mjs --refs N [--truncated 1 --cap N]
//                          [--not-shown N] [--sel-dup N] [--sel-cut N]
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
//   left out   refs=12 not_shown=3
//   address    refs=9 sel_dup=2 sel_cut=1
//
// `refs=` is what the list holds. `refs_cap=` is the cap the daemon applied —
// present only when the list was cut, because on a complete list the number
// says nothing a caller can use, and the field order of an unchanged line stays
// what existing readers parse.
//
// P-58 (na9 17차, 2026-12-01): three more facts the listing measured but did not
// say, all about the listing rather than the page, and all invisible to a reader
// who only sees the lines:
//
//   not_shown=N  controls that matched the listing's selector and were dropped
//                because nothing on screen shows them (display:none,
//                visibility:hidden, or no box at all). A caller looking for a
//                button behind a collapsed section gets no line and no hint
//                that the element is there.
//   sel_dup=N    rows whose `sel=` anchors on an id that appears more than once
//                in the document. `sel=` is offered as the copyable address for
//                click/type/extract, and the resolver takes the FIRST match — so
//                pasting it can act on another element.
//   sel_cut=N    rows whose `sel=` stopped at the 6-level depth cap without
//                reaching an id: the printed path is anchored nowhere and can
//                match an element elsewhere in the document.
//
// Each is omitted when zero, so a listing that has none of these problems prints
// exactly the line it printed before (existing parsers keep working).
//
// Port note (na9 17차 review): upstream counts these inside its daemon snapshot
// walk. This tree builds `sel=` in the shell's page script (bin/run.sh MARKJS,
// CSSPATHFN) because its listing carries no path of its own, so only the RULE
// lives here (`selCounts`) and the page passes the rows it just walked. The
// count still has one author and the cases still run it without a browser.
//
// This tree has no ref generation (refs are the `data-pu-id` attributes the
// listing writes), so upstream's `ref_gen=`/`prev_gen=` are not printed here.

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
  // P-58: only a counted, non-zero number goes on the line. An older daemon
  // sends none of these, and a zero is not worth a field.
  const count = (v) => {
    const n = Number(v);
    return Number.isFinite(n) && n > 0 ? Math.floor(n) : 0;
  };
  const notShown = count(e.notShown);
  const selDup = count(e.selDup);
  const selCut = count(e.selCut);
  if (notShown) out.push('not_shown=' + notShown);
  if (selDup) out.push('sel_dup=' + selDup);
  if (selCut) out.push('sel_cut=' + selCut);
  return out.join(' ');
}

// selCounts(rows, idUse) -> { selDup, selCut } — the two facts about `sel=`.
// `rows` is what the path walk produced: [{ id: <anchored id or ''>, cut: bool }]
// for the elements that were listed; `idUse` maps an id to how many elements in
// the document carry it. A row with no id is not checked against idUse (it was
// anchored by the chain instead), and a cut row with an id cannot exist — a path
// that reached an id is not cut.
export function selCounts(rows, idUse) {
  const list = Array.isArray(rows) ? rows : [];
  const use = idUse && typeof idUse === 'object' ? idUse : {};
  let selDup = 0;
  let selCut = 0;
  for (const row of list) {
    const r = row && typeof row === 'object' ? row : {};
    if (r.cut) selCut += 1;
    const id = r.id == null ? '' : String(r.id);
    if (id && Number(use[id]) > 1) selDup += 1;
  }
  return { selDup, selCut };
}

// The sentence the shell prints to a human. Kept here with the fields so the two
// cannot drift; run.sh only writes it to stderr. Up to four facts, one line, and
// nothing at all when the listing has nothing to confess.
export function refsNote(line) {
  const s = String(line || '');
  const num = (name) => {
    const m = new RegExp('(?:^| )' + name + '=([0-9]+)').exec(s);
    return m ? Number(m[1]) || 0 : 0;
  };
  const parts = [];
  const cap = num('refs_cap');
  if (/refs_cap=/.test(s)) {
    parts.push('요소 목록이 ' + (cap > 0 ? cap + '개' : '상한') +
      '에서 잘렸다 — 이 문서에는 더 있다 (요소 지정은 CSS 선택자로)');
  }
  const notShown = num('not_shown');
  if (notShown) {
    parts.push('조작 요소 ' + notShown + '개는 화면에 보이지 않아 목록에서 빠졌다 (display:none·상자 없음) — ' +
      '그 요소는 있다: 탭·접힌 영역을 먼저 열고 다시 목록을 받아라');
  }
  const dup = num('sel_dup');
  if (dup) {
    parts.push('sel= 주소 ' + dup + '개가 유일하지 않다 (같은 id가 여러 번 쓰였다) — 그 주소로는 첫 번째 요소를 누른다, ' +
      'ref(eN)로 지정하라');
  }
  const cut = num('sel_cut');
  if (cut) {
    parts.push('sel= 주소 ' + cut + '개가 6단계에서 잘려 문서 다른 곳에도 맞을 수 있다 — ' +
      'ref(eN) 또는 #id 로 시작하는 더 구체적인 셀렉터로 지정하라');
  }
  return parts.join(' ');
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
  // sentence and the fields come from the same function. Any of the listed facts
  // is enough to ask for the sentence (P-58: a listing can now have something to
  // say without being cut).
  const given = argv.find((a) => /(?:^| )(refs=|refs_cap=|truncated=|not_shown=|sel_dup=|sel_cut=)/.test(a));
  if (argv.includes('--note') && given) {
    process.stdout.write(refsNote(given) + '\n');
  } else {
    const n = Number(arg('refs', '0')) || 0;
    const el = {
      elements: Array.from({ length: n }, (_, i) => ({ id: 'e' + (i + 1) })),
      truncated: Number(arg('truncated', '0')) === 1,
      cap: Number(arg('cap', '0')) || 0,
      notShown: Number(arg('not-shown', '0')) || 0,
      selDup: Number(arg('sel-dup', '0')) || 0,
      selCut: Number(arg('sel-cut', '0')) || 0,
    };
    process.stdout.write(refsFields(el) + '\n');
  }
}
