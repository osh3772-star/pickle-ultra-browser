// value-cases.mjs — the rule behind `type`'s value= line (P-48), and its page copy.
//
// The rule and the page must answer the same way: run.sh pastes pageScript() into
// the browser, so a divergence between the two would be invisible offline. Here
// both are run over the same inputs.
import {
  VALUE_CAP, capValueAt, capValue, pageScript, valueNote,
} from '../bin/value-facts.mjs';

let P = 0, F = 0;
function ok(name, cond, detail) {
  if (cond) { P++; console.log('PASS  ' + name + (detail ? '  ' + detail : '')); }
  else { F++; console.log('FAIL  ' + name + (detail ? '  ' + detail : '')); }
}
function eq(name, got, want) {
  const g = JSON.stringify(got), w = JSON.stringify(want);
  ok(name, g === w, g === w ? '' : 'got ' + g + ' want ' + w);
}
const lone = (s) => /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?:^|[^\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(String(s));

// ---- 1. a value inside the cap is untouched --------------------------------
{
  const m = capValue('hello', 'hello');
  eq('short:value', m.value, 'hello');
  eq('short:len', m.len, 5);
  eq('short:cut', m.cut, 0);
  eq('short:typed', m.typed, 5);
  eq('short:short', m.short, 0);
}

// ---- 2. the print is cut, and says so --------------------------------------
{
  const s = 'A'.repeat(120);
  const m = capValue(s, s);
  eq('cut:len', m.len, 120);
  eq('cut:cut', m.cut, 1);
  eq('cut:printed-units', m.value.length, VALUE_CAP);
  eq('cut:short', m.short, 0);
}

// ---- 3. the page clamped it: value_short, not value_cut --------------------
{
  const m = capValue('abcde', 'abcdefghij');
  eq('clamp:len', m.len, 5);
  eq('clamp:typed', m.typed, 10);
  eq('clamp:short', m.short, 1);
  eq('clamp:cut', m.cut, 0);
}

// ---- 4. Korean is counted in UTF-16 units, like maxlength ------------------
{
  const s = '가나다라마바사아자차'.repeat(4); // 40 units, 40 code points
  const m = capValue(s, s);
  eq('korean:len', m.len, 40);
  eq('korean:cut', m.cut, 0);
  eq('korean:short', m.short, 0);
}

// ---- 5. astral characters: a cut must not split a pair --------------------
{
  const s = 'a' + '😀'.repeat(41); // 83 units, 42 code points
  const m = capValue(s, s);
  eq('emoji:len', m.len, 83);
  eq('emoji:cut', m.cut, 1);
  ok('emoji:no-lone-surrogate', !lone(m.value), JSON.stringify(m.value.slice(-2)));
  eq('emoji:printed-units', m.value.length, 79);
  eq('emoji:code-points', [...m.value].length, 40); // 'a' + 39 emoji
  const edge = capValue('😀'.repeat(40), '😀'.repeat(40)); // exactly 80 units
  eq('emoji:at-cap', edge.cut, 0);
}

// ---- 6. no value read is not an empty value --------------------------------
{
  const m = capValue(null, 'x');
  eq('null:value', m.value, null);
  eq('null:len', m.len, null);
  eq('null:cut', m.cut, 0);
  eq('null:short', m.short, 0);
}

// ---- 7. the page copy answers the same way --------------------------------
{
  const src = pageScript();
  ok('page:no-cap-name', src.indexOf('VALUE_CAP') < 0, 'cap is a literal in the pasted code');
  ok('page:binding', src.indexOf('const __puVal') >= 0 && src.indexOf('const __puSetValue') >= 0);
  const make = new Function(src + '\nreturn { val: __puVal, set: __puSetValue };');
  const page = make();
  const same = (v, s) => JSON.stringify(page.val(v, s)) === JSON.stringify(capValue(v, s));
  ok('page:short', same('hello', 'hello'));
  ok('page:clamp', same('abcde', 'abcdefghij'));
  ok('page:cut', same('A'.repeat(120), 'A'.repeat(120)));
  ok('page:emoji', same('a' + '😀'.repeat(41), 'a' + '😀'.repeat(41)));
  ok('page:null', same(null, 'x'));
  const extra = {};
  page.set('abcde', 'abcdefghij', extra);
  eq('page:set-fields', extra, { value: 'abcde', valueLen: 5, typedLen: 10, valueShort: 1 });
  const extra2 = {};
  page.set('A'.repeat(120), 'A'.repeat(120), extra2);
  ok('page:set-cut', extra2.valueCut === 1 && extra2.valueShort === undefined && extra2.valueLen === 120);
}

// ---- 8. the sentence says which side cut it --------------------------------
{
  eq('note:none', valueNote({ len: 5, cut: 0, typed: 5, short: 0 }), '');
  const clamped = valueNote({ len: 5, cut: 0, typed: 10, short: 1 });
  ok('note:clamp', clamped.indexOf('줄였다') >= 0 && clamped.indexOf('잘렸다') < 0, clamped.slice(0, 40));
  const cut = valueNote({ len: 120, cut: 1, typed: 120, short: 0 });
  ok('note:cut', cut.indexOf('잘렸다') >= 0 && cut.indexOf('value_len=') >= 0, cut.slice(0, 40));
  eq('note:inconsistent-cut', valueNote({ len: 5, cut: 1, typed: 5, short: 0 }), '');
}

// ---- 9. the print is one line and one pair of quotes (P-174, na9 94·41차) ---
// The value is the page's, so it may carry a newline, a quote or a field name.
// Measured 2026-12-10: `value="Hello` \n `World"` split one verdict into two
// lines, and a value with `"` ended at its first quote. Both are impossible now;
// the escapes are the two a reader undoes, and everything else is byte-identical.
{
  eq('one-line:newline', capValue('Hello\nWorld', 'Hello\nWorld').value, 'Hello World');
  eq('one-line:crlf', capValue('a\r\nb', 'a').value, 'a  b');
  eq('one-line:esc', capValue('a\u001b[31mb', 'a').value, 'a [31mb');
  eq('one-line:u2028', capValue('abc\u2028def', 'abc').value, 'abc def');
  eq('one-line:u2029', capValue('abc\u2029def', 'abc').value, 'abc def');
  eq('one-line:quote', capValue('Say "hi"', 'Say "hi"').value, 'Say \\"hi\\"');
  eq('one-line:backslash', capValue('a\\b', 'a\\b').value, 'a\\\\b');
  eq('one-line:hostile', capValue('x" disabled=1 value_len=99', 'x').value, 'x\\" disabled=1 value_len=99');
  eq('one-line:plain-untouched', capValue('plain value', 'plain value').value, 'plain value');
  // The length fields count the FIELD, never the wider print.
  const h = capValue('x" disabled=1', 'x" disabled=1');
  eq('one-line:len-field', h.len, 13);
  // After the cut: 80 units of the value, then the escaping (so it may be wider
  // than 80 units on the line — `value_len=` is the number to trust).
  const c = capValue('"'.repeat(90), '"' * 1);
  eq('one-line:cut-still-80', c.value.length, 160);
  eq('one-line:cut-len', c.len, 90);
  eq('one-line:cut-flag', c.cut, 1);
  // The page copy answers the same way as the module (one source, pasted).
  const page = new Function(pageScript() + '\nreturn { val: __puVal };')();
  eq('one-line:page-same', page.val('a\u2028b"c', 'a').value, capValue('a\u2028b"c', 'a').value);
}

console.log('\nvalue-cases: ' + P + ' PASS / ' + F + ' FAIL');
process.exit(F === 0 ? 0 : 1);
