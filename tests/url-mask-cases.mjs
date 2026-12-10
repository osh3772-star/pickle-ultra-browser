#!/usr/bin/env node
// url-mask-cases.mjs — P-87: what a judgment line may show of a URL.
//
//   node tests/url-mask-cases.mjs        (or: bash tests/test-url-mask.sh)
//
// The verdict line carries the document's real address, and the address carries what
// the site put in it: a magic link's `?code=`, an OAuth redirect's `?access_token=`,
// a reset link's `?token=`, a signed download's `?sig=`. Until P-87 the whole string
// was printed, and those are the lines README tells a caller to copy into its log.
// The rule is one pure function; this file proves its edges — including the one that
// matters most for every existing caller: a URL with nothing to hide comes back
// BYTE-IDENTICAL, so no line, test or script changes because of this port.
//
// The field-shape cases name lines this build does not print yet (state load, popup,
// nav_not_committed): they are the spellings URL_FIELDS declares, so the rule is already
// right when a later port adds them — they are not claims about today's output.
import * as um from '../bin/url-mask.mjs';

let P = 0, F = 0;
const ok = (name, cond, detail = '') => {
  if (cond) { P++; console.log('PASS  ' + name.padEnd(34) + ' ' + detail); }
  else { F++; console.log('FAIL  ' + name.padEnd(34) + ' ' + detail); }
};
const M = (u) => um.maskUrl(u);
const same = (u) => { const r = M(u); return r.url === u && r.masked === 0; };

// ---- 1. nothing to hide = nothing changed ----------------------------------
[
  'https://e.com/cart',
  'https://e.com/a/b/c?page=2&q=shoes',
  'http://127.0.0.1:8080/x?limit=50',
  'https://e.com/',
  'https://e.com/a#section-2',
  'https://e.com/s?q=%ED%95%9C%EA%B8%80&page=3',
].forEach((u, i) => ok('clean-' + (i + 1), same(u), u.length > 46 ? u.slice(0, 46) + '…' : u));

ok('clean-order-kept', M('https://e.com/s?b=2&a=1&c=3').url === 'https://e.com/s?b=2&a=1&c=3',
  'parameter order is part of the address');
ok('clean-encoded-kept', M('https://e.com/a%20b?q=a%2Fb').url === 'https://e.com/a%20b?q=a%2Fb',
  'encoding is not re-written');

// ---- 2. exact credential names --------------------------------------------
['token', 'code', 'key', 'sig', 'auth', 'password', 'secret', 'apikey', 'session', 'ticket', 'otp', 'passwd', 'pwd']
  .forEach((n) => {
    const r = M('https://e.com/cb?' + n + '=S3CR3T');
    ok('name-' + n, r.url === 'https://e.com/cb?' + n + '=<masked>' && r.masked === 1, n + ' is a credential name');
  });

// ---- 3. a credential name with a prefix (suffixes) ------------------------
['access_token', 'id_token', 'refresh_token', 'csrf_token', 'xsrf_token', 'client_secret',
 'user_password', 'db_passwd', 'api_signature', 'php_session', 'oauth', 'download_ticket', 'hotp']
  .forEach((n) => {
    const r = M('https://e.com/cb?' + n + '=S3CR3T&page=2');
    ok('suffix-' + n, r.url.includes(n + '=<masked>') && r.url.includes('page=2') && r.masked === 1,
      n + ' ends with a credential word');
  });

// ---- 4. names that only LOOK like one -------------------------------------
['postcode', 'zip_code', 'monkey', 'keyword', 'status', 'codec', 'keynote', 'math', 'author', 'sessions_note_x']
  .forEach((n, i) => {
    const u = 'https://e.com/s?' + n + '=1';
    const r = M(u);
    ok('not-name-' + (i + 1), r.masked === 0 && r.url === u, n + ' is not a credential');
  });

// ---- 5. mixed: only the credential value goes -----------------------------
{
  const r = M('https://api.e.com/v1/cb?next=%2Fhome&access_token=AAA&state=xyz&page=2');
  ok('mixed-shape', r.url === 'https://api.e.com/v1/cb?next=%2Fhome&access_token=<masked>&state=xyz&page=2' && r.masked === 1,
    'the other parameters keep their value and their place');
}
{
  const r = M('https://e.com/x?token=&token=AAA&empty=');
  ok('mixed-empty', r.url === 'https://e.com/x?token=&token=<masked>&empty=' && r.masked === 1,
    'an empty value hides nothing; a second occurrence is masked on its own');
}
{
  const r = M('https://e.com/x?a=1&code=Q&b=2&sig=Z');
  ok('mixed-count', r.masked === 2 && r.url.includes('a=1') && r.url.includes('code=<masked>') && r.url.includes('b=2'),
    'masked=2 for two hidden values');
}

// ---- 6. name normalization ------------------------------------------------
['accessToken', 'access-token', 'ACCESS_TOKEN', 'Access.Token', 'access%5Ftoken']
  .forEach((n) => {
    const r = M('https://e.com/x?' + n + '=S');
    ok('norm-' + n, r.masked === 1, n + ' is the same name as access_token');
  });

// ---- 7. userinfo and fragment ---------------------------------------------
ok('userinfo', M('https://user:pw@e.com/a').url === 'https://…@e.com/a' && M('https://user:pw@e.com/a').masked === 1,
  'credentials in the authority are dropped, the host stays');
ok('userinfo-user-only', M('https://user@e.com/a').masked === 1, 'a bare user name is still an identity');
ok('fragment-with-eq', M('https://e.com/a#access_token=S&token_type=bearer').url === 'https://e.com/a#<masked>',
  'an OAuth implicit fragment is a credential bag');
ok('fragment-long', M('https://e.com/a#eyJhbGciOiJIUzI1NiJ9').url === 'https://e.com/a#<masked>',
  'a 20+ character fragment is token-shaped');
ok('fragment-anchor-kept', M('https://e.com/a#section-2').url === 'https://e.com/a#section-2', 'an anchor is a place, not a secret');
ok('fragment-empty-kept', M('https://e.com/a#').url === 'https://e.com/a#', 'a bare # hides nothing');

// ---- 8. not an address: unchanged, never guessed --------------------------
['unknown', '-', '', 'about:blank', 'chrome-error://chromewebdata/', 'javascript:alert(1)', '/relative/path?token=S']
  .forEach((u, i) => ok('passthrough-' + (i + 1), same(u), JSON.stringify(u) + ' is not an absolute address'));

// ---- 9. idempotent: masking a masked line adds nothing ---------------------
{
  const once = um.maskFields('url=https://e.com/a?token=S next=none').text;
  const twice = um.maskFields(once).text;
  ok('idempotent', once === twice && once.includes('masked=1'), 'a second pass (batch re-print) cannot double-count');
}

// ---- 10. maskFields: every URL-valued field, one masked= ------------------
{
  const t = 'reason=nav_not_committed prev_url=https://e.com/auth?code=C nav_retry=1';
  const r = um.maskFields(t);
  ok('fields-prev-url', r.text === 'reason=nav_not_committed prev_url=https://e.com/auth?code=<masked> nav_retry=1 masked=1',
    'prev_url on a nav_not_committed line');
}
{
  const r = um.maskFields('url=https://e.com/a?token=S popup=2 navUrl=https://e.com/b?token=T via=target');
  ok('fields-two', r.masked === 2 && r.text.endsWith(' masked=2') &&
    r.text.includes('url=https://e.com/a?token=<masked>') && r.text.includes('navUrl=https://e.com/b?token=<masked>'),
    'a popup line masks both of its addresses and says masked=2 once');
}
{
  const r = um.maskFields('url=https://e.com/a left=https://e.com/b entry_url=unknown from=https://e.com/c?key=K');
  ok('fields-names', r.text.includes('left=https://e.com/b') && r.text.includes('entry_url=unknown') &&
    r.text.includes('from=https://e.com/c?key=<masked>') && r.masked === 1,
    'history/reload fields are covered; a placeholder is left alone');
}
{
  const t = 'url=https://e.com/cart landed_elsewhere=1 from_host=e.com to_host=example.com';
  ok('fields-clean-byte-identical', um.maskFields(t).text === t && um.maskFields(t).masked === 0,
    'a line with nothing to hide is byte-identical (no masked= noise)');
}
{
  const r = um.maskFields('doc_url=https://u:p@e.com/a?page=1');
  ok('fields-userinfo-count', r.masked === 1 && r.text.includes('doc_url=https://…@e.com/a?page=1'),
    'userinfo counts once');
}

// ---- 11. the vocabulary is a decision, and it is one list ------------------
ok('names-are-normalized', um.sensitiveName('access_token') && um.sensitiveName('accessToken') &&
  !um.sensitiveName('postcode') && !um.sensitiveName('page'), 'the predicate the rule uses');
ok('vocab-has-token', um.VOCAB.has('token') && um.SUFFIXES.includes('token'), 'the bare word and the suffix are both named');

// ---- 12. a judging line of every command shape keeps its tail shape --------
{
  // The shapes copied from the tree's own lines: nothing but the URL changes.
  const lines = [
    'url=https://e.com/p?token=S page=2 filter=lean blocked=0',
    'state=loaded cookies=1/1 ls=1/1 path=s.json url=https://e.com/p?token=S expired=0',
    'clicked=e4 nav=1 url=https://e.com/p?token=S',
    'reason=nav_not_committed prev_url=https://e.com/p?token=S nav_retry=1 tab_reset=1',
    'from=https://e.com/login?token=S reload=1 evidence=loader url=https://e.com/home',
  ];
  const leaked = lines.filter((l) => um.maskFields(l).text.includes('?token=S'));
  ok('every-shape-masked', leaked.length === 0, leaked.length ? leaked[0] : 'five line shapes, no token survives');
  const kept = lines.every((l) => {
    const out = um.maskFields(l).text;
    return out.replace(' masked=1', '') === l.replace(/\?token=S/g, '?token=<masked>');
  });
  ok('shape-only-url-changes', kept, 'no field order, separator or value was rewritten');
}

// ---- 13. one token (P-181, na9 99차, ported 2026-12-10) ---------------------
// The verdict line is `name=value` tokens separated by whitespace. An address that
// carries a space ends its own field, and the masker never sees the rest — measured
// 2026-12-10: `pu_url_fields "url=http://e.com/a b?token=SECRET&x=1"` printed the
// credential in the clear. oneToken() is the URL's own answer: what an address
// cannot carry raw becomes the escape it carries.
{
  const T = (s) => um.oneToken(s);
  [
    'https://e.com/a/b?x=1&y=2',
    'http://127.0.0.1:8080/x',
    'https://e.com/a%20b?q=%ED%95%9C',
    'javascript:alert(1)',
  ].forEach((u, i) => ok('token-unchanged-' + (i + 1), T(u) === u, u));
  ok('token-space', T('http://e.com/a b') === 'http://e.com/a%20b', T('http://e.com/a b'));
  ok('token-quote', T('javascript:alert("x")') === 'javascript:alert(%22x%22)', T('javascript:alert("x")'));
  ok('token-backslash', T('a\\b') === 'a%5Cb', T('a\\b'));
  ok('token-tab-newline', T('a\tb\nc') === 'a%09b%0Ac', T('a\tb\nc'));
  ok('token-pct-once', T('https://e.com/x%20y z') === 'https://e.com/x%20y%20z', T('https://e.com/x%20y z'));
  ok('token-nonascii', T('https://e.com/한 글') === 'https://e.com/%ED%95%9C%20%EA%B8%80', T('https://e.com/한 글'));
  ok('token-empty', T('') === '' && T(null) === '', 'a missing address stays missing');
  // The two halves together: the token is one field, and the masker now sees the
  // credential that used to sit after the space.
  const spaced = T('http://e.com/a b?token=SECRETVALUE123&x=1');
  const masked = um.maskFields('url=' + spaced);
  ok('token-then-masked', masked.text === 'url=http://e.com/a%20b?token=<masked>&x=1 masked=1', masked.text);
}

console.log('');
console.log((F === 0 ? 'ALL PASS' : 'HAS FAILURES') + ' — ' + P + ' PASS / ' + F + ' FAIL');
process.exit(F === 0 ? 0 : 1);