// url-mask.mjs — what a judgment line may show of a URL (P-87, na9 39차, ported 2026-12-03).
//
// Every verdict line carries the document's real address (`location.href`) as `url=`.
// That line is the one README tells a caller to copy into its log, and the `state`
// family already refuses to print a cookie's name, value or domain. The URL was the
// one field outside that rule, and the site decides what goes in it: a magic link
// (`?code=`), an OAuth redirect (`?access_token=`), a password reset (`?token=`),
// a signed download (`?sig=`). Measured on this tree before the rule (2026-12-03, a
// local page served at `/auth?code=SECRETVALUE123&state=xyz`): the verdict line
// printed `url=http://127.0.0.1:PORT/auth?code=SECRETVALUE123&state=xyz` whole.
//
// What is kept, and why that is the hard half:
//   * scheme, host, port, path and the ORDER of query parameters stay. The line is
//     still the answer to "where did I land", and `landed_elsewhere=`/host checks are
//     computed from the raw value, never from this.
//   * a query value becomes `<masked>` only when its NAME is a credential name
//     (VOCAB / SUFFIXES). Names are compared after lowercasing and dropping
//     non-alphanumerics, so `access_token`, `accessToken` and `access-token` are one
//     name. `code`, `key`, `sig` and `auth` match EXACTLY: as suffixes they would mask
//     `postcode=`, `monkey=` and pagination noise.
//   * userinfo becomes `…@`. A fragment becomes `#<masked>` when it carries `=` or is
//     long enough to be a token; `#section-2` stays, because an anchor is a place, not
//     a secret.
//   * `masked=N` is appended ONCE when N values were replaced, so a line never looks
//     complete while a value is hidden. A URL with nothing to hide is returned
//     byte-identical — that is what keeps every existing test and caller unchanged.
//
// Field list: this build prints `url=` today; URL_FIELDS also names the spellings a
// later port (state load, popup lines, a stale-document report) would add, so the rule
// is already right when they land. `href=` is deliberately NOT here: it is a link the
// page offers, not where the caller landed.
//
// Not covered, deliberately: a secret inside the path (`/reset/<token>/`) — the tree
// has no evidence for that shape and guessing names there would cost real addresses.
//
// Pure: no browser, no filesystem. tests/url-mask-cases.mjs runs it; bin/pu-config.sh
// owns the shell entry (pu_url_fields) so a new verdict line cannot skip the rule.
import { pathToFileURL } from 'node:url';

// Exact names (already normalized: lowercase, alphanumerics only).
export const VOCAB = new Set([
  'token', 'auth', 'authorization', 'bearer', 'code', 'credential', 'credentials',
  'key', 'apikey', 'appkey', 'clientkey',
  'password', 'passwd', 'pwd', 'pass',
  'secret', 'clientsecret', 'appsecret',
  'signature', 'sig',
  'session', 'sessionid', 'sessionkey', 'sid', 'jsessionid', 'phpsessid',
  'ticket', 'otp', 'onetimepassword', 'magic', 'magiclink',
]);

// A name that ENDS with one of these is a credential whatever its prefix
// (`csrf_token`, `user_password`, `client_secret`, `oauth`).
export const SUFFIXES = ['token', 'secret', 'password', 'passwd', 'signature', 'session', 'ticket', 'otp', 'auth'];

// Field names whose value is a URL, in the order they must be tried (longest first
// so `prev_url` is not read as `url`).
export const URL_FIELDS = [
  'prev_url', 'doc_url', 'next_url', 'target_url', 'landing_url', 'popup_url',
  'entry_url', 'navUrl', 'nav_url', 'url', 'left', 'from',
];

const FIELD_RE = new RegExp('(^|\\s)(' + URL_FIELDS.join('|') + ')=([^\\s]+)', 'g');
const ABS_RE = /^([A-Za-z][A-Za-z0-9+.-]*:\/\/)([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/;

export function normName(raw) {
  let s = String(raw == null ? '' : raw);
  try { s = decodeURIComponent(s); } catch (_e) { /* keep the typed spelling */ }
  return s.toLowerCase().replace(/[^a-z0-9]/g, '');
}

export function sensitiveName(raw) {
  const n = normName(raw);
  if (!n) return false;
  if (VOCAB.has(n)) return true;
  return SUFFIXES.some((suf) => n.length > suf.length && n.endsWith(suf));
}

// maskUrl(raw) -> {url, masked}
//   masked = how many values were replaced. 0 means the input came back unchanged
//   (byte for byte), which is what most URLs do.
export function maskUrl(raw) {
  const s = raw == null ? '' : String(raw);
  if (!s || s === 'unknown' || s === '-') return { url: s, masked: 0 };
  const m = s.match(ABS_RE);
  if (!m) return { url: s, masked: 0 }; // a placeholder or a bare path — not an address
  let [, proto, authority, path, query, frag] = m;
  let masked = 0;

  if (authority.includes('@')) {
    authority = '…@' + authority.slice(authority.lastIndexOf('@') + 1);
    masked += 1;
  }
  if (query) {
    const pairs = query.slice(1).split('&').map((pair) => {
      const eq = pair.indexOf('=');
      if (eq < 0) return pair;
      const name = pair.slice(0, eq);
      const value = pair.slice(eq + 1);
      if (value === '' || value === '<masked>' || !sensitiveName(name)) return pair;
      masked += 1;
      return name + '=<masked>';
    });
    query = '?' + pairs.join('&');
  }
  if (frag && frag.length > 1) {
    const body = frag.slice(1);
    if (body.includes('=') || body.length >= 20) {
      frag = '#<masked>';
      masked += 1;
    }
  }
  return { url: proto + authority + path + (query || '') + (frag || ''), masked };
}

// maskFields(text) -> {text, masked}
//   Rewrites every URL-valued field inside a judgment line's tail, and appends
//   ` masked=N` when anything was hidden. Text with nothing to hide is unchanged.
export function maskFields(text) {
  const s = text == null ? '' : String(text);
  let total = 0;
  const out = s.replace(FIELD_RE, (all, pre, name, value) => {
    const r = maskUrl(value);
    if (r.masked === 0) return all;
    total += r.masked;
    return pre + name + '=' + r.url;
  });
  return { text: total > 0 ? out + ' masked=' + total : out, masked: total };
}

// oneToken(raw) -> the address as ONE `name=value` token (na9 99차 P-181, ported
// 2026-12-10)
//
// A verdict line is read as `name=value` pairs separated by whitespace, so a
// space, tab or newline inside the page's address ends the field. Measured on
// this tree at the masking entry point (2026-12-10):
//
//   pu_url_fields "url=http://e.com/a b?token=SECRETVALUE123&x=1"
//     → url=http://e.com/a b?token=SECRETVALUE123&x=1     (masked=0)
//
// — the caller read `url=http://e.com/a` (a page that never loaded) and the rest
// arrived as a nameless token IN THE CLEAR, because the masker had already run
// over the part before the space. The rule here is the URL's own: a byte a URL
// cannot carry raw (whitespace, `"`, `\`, C0/DEL/C1, non-ASCII) is printed as the
// percent-escape it carries, `%` is left alone (an address that already says
// `%20` is not encoded twice), and nothing else changes — so an ordinary address
// is byte-for-byte what it was. This is the same answer as mark-line.mjs
// hrefToken for the same string; tests/mark-line-cases cross-checks the two.
const PCT = (c) => {
  try { return encodeURIComponent(c); } catch (e) { return '%EF%BF%BD'; }
};
const HEX2 = (n) => '%' + n.toString(16).toUpperCase().padStart(2, '0');
export function oneToken(raw) {
  const s = raw == null ? '' : String(raw);
  if (!s) return s;
  let changed = false;
  const out = Array.from(s, (c) => {
    const n = c.charCodeAt(0);
    if (n >= 0x21 && n <= 0x7e && c !== '"' && c !== '\\') return c;
    changed = true;
    return n > 0x7e ? PCT(c) : HEX2(n);
  }).join('');
  return changed ? out : s;
}

// ---------------------------------------------------------------- CLI
// node bin/url-mask.mjs --url <u>      masked URL only
// node bin/url-mask.mjs --count <u>    how many values would be hidden
// node bin/url-mask.mjs --fields       stdin -> masked line tail (bin/pu-config.sh pu_url_fields)
// node bin/url-mask.mjs --lines        stdin -> each line masked on its own (pu_url_lines)
// node bin/url-mask.mjs --names <name> 0|1  (does this query name count as a credential?)
// node bin/url-mask.mjs --token        stdin -> the address as one token (pu_url_token)
const __self = (() => {
  try { return pathToFileURL(process.argv[1]).href; } catch (_e) { return ''; }
})();
if (__self && import.meta.url === __self) {
  const argv = process.argv.slice(2);
  const val = (n) => (argv.indexOf(n) >= 0 ? argv[argv.indexOf(n) + 1] : undefined);
  if (argv.includes('--url')) {
    process.stdout.write(maskUrl(val('--url')).url);
  } else if (argv.includes('--count')) {
    process.stdout.write(String(maskUrl(val('--count')).masked));
  } else if (argv.includes('--names')) {
    process.stdout.write(sensitiveName(val('--names')) ? '1' : '0');
  } else if (argv.includes('--token')) {
    let buf = '';
    process.stdin.on('data', (d) => { buf += d; });
    process.stdin.on('end', () => { process.stdout.write(oneToken(buf.replace(/\n$/, ''))); });
  } else {
    const perLine = argv.includes('--lines');
    let buf = '';
    process.stdin.on('data', (d) => { buf += d; });
    process.stdin.on('end', () => {
      if (!perLine) { process.stdout.write(maskFields(buf.replace(/\n$/, '')).text); return; }
      // Split/join keeps the trailing newline (and every line without one) intact.
      process.stdout.write(buf.split('\n').map((l) => maskFields(l).text).join('\n'));
    });
  }
}
