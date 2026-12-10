#!/usr/bin/env bash
# test-url-mask.sh — P-87: a judgment line says where it landed, not what the site
#                   wrote into the address.  Offline: no browser, no network.
#
#   bash tests/test-url-mask.sh
#
# Why this exists: `url=` on a verdict line is `location.href`. A magic link
# (`?code=`), an OAuth redirect (`?access_token=`), a reset link (`?token=`) and a
# signed download (`?sig=`) all put their credential in exactly that field, and README
# tells a caller to copy that line into its log. Measured on this tree before the port
# (2026-12-03): a local page at `/auth?code=SECRETVALUE123&state=xyz` printed the code.
#
# Three layers here (the fourth, a real verdict line, is the live check in the port
# report — this suite stays offline so it can run anywhere):
#   1. syntax of what the port touches;
#   2. the rule — tests/url-mask-cases.mjs (pure);
#   3. the shell entry — bin/pu-config.sh pu_url_fields / pu_url_value / pu_url_lines
#      (and the byte-identical promise for a URL with nothing to hide), plus source
#      locks so a later edit cannot drop a masking site: result_line(), the bare
#      type/check/scroll line, batch-urls' re-print and its skipped-URL warning.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-url-mask: node not found" >&2; exit 1; }

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-32s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-32s %s\n' "$1" "$2"; }

T="$(mktemp -d "${TMPDIR:-/tmp}/urlmask-XXXXXX")"
cleanup() { rm -rf "$T"; }
trap cleanup EXIT

# ---- 0. syntax -------------------------------------------------------------
if "$NODE" --check "$TREE/bin/url-mask.mjs" > "$T/s1" 2>&1; then ok syntax-module "node --check bin/url-mask.mjs"; else no syntax-module "$(head -2 "$T/s1" | tr '\n' ' ')"; fi
if bash -n "$TREE/bin/run.sh" > "$T/s2" 2>&1; then ok syntax-run-sh "bash -n bin/run.sh"; else no syntax-run-sh "$(head -2 "$T/s2" | tr '\n' ' ')"; fi
if bash -n "$TREE/bin/pu-config.sh" > "$T/s3" 2>&1; then ok syntax-pu-config "bash -n bin/pu-config.sh"; else no syntax-pu-config "$(head -2 "$T/s3" | tr '\n' ' ')"; fi

# ---- 1. the rule -----------------------------------------------------------
CASES="$("$NODE" "$HERE/url-mask-cases.mjs" 2>&1)"
CF="$(printf '%s\n' "$CASES" | grep -cE '^FAIL ')"
if printf '%s' "$CASES" | grep -q 'ALL PASS' && [ "${CF:-0}" -eq 0 ]; then
  ok cases "$(printf '%s\n' "$CASES" | tail -1) (scheme/host/path kept, only credential values hidden)"
else
  no cases "$(printf '%s\n' "$CASES" | grep -E '^FAIL ' | head -3 | tr '\n' ' ')"
fi

# ---- 2. the shell entry ----------------------------------------------------
SECRET='https://e.com/auth?code=SECRETVALUE123&state=xyz&page=2'
GOT="$(pu_url_fields "url=$SECRET next=none")"
case "$GOT" in
  *'SECRETVALUE123'*) no helper-masks "the secret survived: $GOT" ;;
  *'url=https://e.com/auth?code=<masked>&state=xyz&page=2 next=none masked=1'*)
    ok helper-masks "one place (pu_url_fields) hides the value and says masked=1" ;;
  *) no helper-masks "$GOT" ;;
esac
CLEAN='url=https://e.com/cart?page=2 next=none'
[ "$(pu_url_fields "$CLEAN")" = "$CLEAN" ] && ok helper-clean "a URL with nothing to hide is byte-identical" || no helper-clean "$(pu_url_fields "$CLEAN")"
[ "$(pu_url_value "$SECRET")" = 'https://e.com/auth?code=<masked>&state=xyz&page=2' ] && ok helper-value "pu_url_value masks a bare address (the human line)" || no helper-value "$(pu_url_value "$SECRET")"
MULTI="$(printf 'a url=%s b\nc url=%s d\n' "$SECRET" 'https://e.com/plain')"
ML="$(printf '%s' "$MULTI" | pu_url_lines)"
case "$ML" in
  *'SECRETVALUE123'*) no helper-lines "the secret survived: $ML" ;;
  *'b masked=1'*'c url=https://e.com/plain'*) ok helper-lines "pu_url_lines masks line by line, only the line that needed it" ;;
  *) no helper-lines "$ML" ;;
esac
# A placeholder is not an address: it must not become `<masked>`.
[ "$(pu_url_fields 'reason=x prev_url=unknown')" = 'reason=x prev_url=unknown' ] && ok helper-placeholder "url=unknown is left alone" || no helper-placeholder "$(pu_url_fields 'reason=x prev_url=unknown')"
# A credential-free line is not rewritten at all (no `masked=` noise).
[ "$(pu_url_fields 'url=http://127.0.0.1:8080/x?page=2 chars=42 next=none')" = 'url=http://127.0.0.1:8080/x?page=2 chars=42 next=none' ] \
  && ok helper-plain "an ordinary verdict tail passes through unchanged" || no helper-plain "rewritten"

# ---- 3. wiring locks (source) ----------------------------------------------
# result_line() is the one place every action/read/open verdict line is built, so
# masking there covers fields this build does not have yet.
RL="$(sed -n '/^result_line() {/,/^}/p' "$TREE/bin/run.sh")"
case "$RL" in
  *'=$(pu_url_fields'*) ok wire-result-line "result_line() routes its tail through pu_url_fields" ;;
  *) no wire-result-line "result_line() does not mask" ;;
esac
# The lines that are not result_line are listed here one by one; a comment that only
# names the helper is not a wiring, each site needs the CALL.
src="$TREE/bin/run.sh"
hit() { grep -F "$1" "$src" 2>/dev/null | grep -cF "$2"; }
[ "$(hit '$(pu_url_value "$FINALURL") (chars=$NCHARS) value=' 'pu_url_value')" -ge 1 ] && ok wire-bare-line "the bare type/check line masks its address" || no wire-bare-line "the bare line prints the URL as it came"
[ "$(hit '$(pu_url_value "$FINALURL") ($NCHARS chars)' 'pu_url_value')" -ge 1 ] && ok wire-scroll-line "the bare scroll line masks its address" || no wire-scroll-line "the bare line prints the URL as it came"
[ "$(hit 'batch-urls: 공백 포함 URL 건너뜀' 'pu_url_value')" -ge 1 ] && ok wire-skip-warning "the skipped-URL warning masks its address" || no wire-skip-warning "the warning prints the URL as it came"
if grep -qF '| pu_url_lines' "$src"; then ok wire-batch-urls "batch-urls re-prints through pu_url_lines"; else no wire-batch-urls "batch-urls re-prints the caller's URLs unmasked"; fi
# No echo in run.sh may print a verdict-line URL field outside the mask. (The
# requested URL is allowed where it is quoted back as a human sentence; those use
# pu_url_value and are listed above.)
RAW="$(grep -nE 'echo .*url=\$(URL|FINALURL)' "$src" | grep -v 'pu_url_' | grep -v 'result_line' | wc -l | tr -d ' ')"
[ "${RAW:-0}" -eq 0 ] && ok raw-sites "no echo prints url= outside the mask" || no raw-sites "${RAW} echo site(s) still print url= directly"

# ---- 4. one token before the mask (P-181, na9 99차, ported 2026-12-10) -------
# A space inside the address ended its field, so the masker never saw what came
# after it. The shell entry is pu_url_token (bin/url-mask.mjs oneToken):
[ "$(pu_url_token 'http://e.com/a b')" = 'http://e.com/a%20b' ] && ok helper-token "pu_url_token prints a spaced address as one token" || no helper-token "$(pu_url_token 'http://e.com/a b')"
[ "$(pu_url_token 'https://e.com/a?x=1')" = 'https://e.com/a?x=1' ] && ok helper-token-clean "an ordinary address is byte-identical" || no helper-token-clean "$(pu_url_token 'https://e.com/a?x=1')"
SPACED="url=$(pu_url_token 'http://e.com/a b?token=SECRETVALUE123&x=1')"
case "$(pu_url_fields "$SPACED")" in
  'url=http://e.com/a%20b?token=<masked>&x=1 masked=1') ok helper-token-masked "one token, then the masker sees the credential after the space" ;;
  *) no helper-token-masked "$(pu_url_fields "$SPACED")" ;;
esac
# Every verdict-line URL field is built from the token form — counted, so a new
# site cannot print `url=$FINALURL` again.
TOK="$(grep -c 'url=\$FINALURLT\|url=\$URLT' "$src" 2>/dev/null || true)"
case "${TOK:-0}" in ''|0|*[!0-9]*) no wire-token "no url= field is built from the token form" ;; *)
  [ "${TOK}" -ge 14 ] && ok wire-token "${TOK} url= fields take the token form" || no wire-token "only ${TOK} url= fields use pu_url_token" ;; esac
if grep -q 'pu_url_token' "$TREE/bin/pu-config.sh"; then ok wire-token-helper "pu-config.sh owns pu_url_token"; else no wire-token-helper "pu_url_token is not in pu-config.sh"; fi

# ---- 4. this suite is registered -------------------------------------------
case "$(cat "$TREE/tests/run-tests.sh")" in
  *urlmask*) ok suite-registered "run-tests.sh knows urlmask" ;;
  *) no suite-registered "urlmask is not in run-tests.sh" ;;
esac

echo ""
echo "======================================================================"
printf 'urlmask: PASS=%d FAIL=%d\n' "$NP" "$NF"
[ "$NF" -eq 0 ] || exit 1
exit 0
