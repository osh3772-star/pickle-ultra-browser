#!/usr/bin/env bash
# test-http-status.sh — P-61: the browser lane says the document's HTTP status.
#
#   bash tests/test-http-status.sh
#
# No browser, no daemon. Three layers:
#   1. the rule (pu_http_status / pu_http_fields / pu_http_code / pu_http_fails
#      in bin/pu-config.sh): a status is a status only in 100..599; the field is
#      shown only for a site's error answer (>= 400); 404/410 name F-NOTFOUND and
#      the rest of 4xx/5xx name F-SERVER; a broken probe is "not known", never a
#      verdict about the site;
#   2. the wiring of the L1 lane (bin/run.sh) by reading the source — the line
#      itself needs a page, so it is the live suite's half (README §5);
#   3. the argument check end to end: `--fail-http` with a mode this lane does
#      not know is refused (exit 2) before anything reaches a browser.
#
# What this suite cannot prove on its own: that a real 404 page's line carries
# `http=404`. That is one live assertion (README §5, /reload-missing).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"

T="$(mktemp -d "${TMPDIR:-/tmp}/httpst-XXXXXX")" || exit 1
cleanup() { rm -rf "$T"; }
trap cleanup EXIT

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-34s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-34s %s\n' "$1" "$2"; }
eqw() { # got want name
  if [ "$1" = "$2" ]; then ok "$3" "${1:-<empty>}"; else no "$3" "got '${1}' want '${2}'"; fi
}
# A probe file holding one `http` value: probe <name> <json-literal>
probe() { printf '{"url":"http://h/x","text":"...","textChars":210,"http":%s}' "$2" > "$T/$1.json"; printf '%s' "$T/$1.json"; }
g() { grep -qF -- "$1" "$2"; }

# ---- 1. syntax --------------------------------------------------------------
BAD=""
bash -n "$TREE/bin/run.sh" 2>/dev/null || BAD="run.sh"
bash -n "$TREE/bin/pu-config.sh" 2>/dev/null || BAD="$BAD pu-config.sh"
if [ -z "$BAD" ]; then ok syntax "run.sh and pu-config.sh parse"; else no syntax "$BAD"; fi

# ---- 2. the field: only a site's error answer -------------------------------
eqw "$(pu_http_fields "$(probe ok200 200)")" '' '200:silent'
eqw "$(pu_http_fields "$(probe ok204 204)")" '' '204:silent'
eqw "$(pu_http_fields "$(probe cached 304)")" '' '304:silent (not the site saying no)'
eqw "$(pu_http_fields "$(probe unknown 0)")" '' '0:silent (not known)'
eqw "$(pu_http_fields "$(probe missing "")")" '' 'blank:silent'
eqw "$(pu_http_fields "$(probe nan "\"abc\"")")" '' 'text:silent'
eqw "$(pu_http_fields "$(probe nullv null)")" '' 'null:silent'
eqw "$(pu_http_fields "$(probe low 99)")" '' '99:not a status'
eqw "$(pu_http_fields "$(probe high 600)")" '' '600:not a status'
eqw "$(pu_http_fields "$(probe neg -1)")" '' '-1:not a status'
eqw "$(pu_http_fields "$(probe nf 404)")" ' http=404' '404:said'
eqw "$(pu_http_fields "$(probe gone 410)")" ' http=410' '410:said'
eqw "$(pu_http_fields "$(probe srv 500)")" ' http=500' '500:said'
eqw "$(pu_http_fields "$(probe unavail 503)")" ' http=503' '503:said'
eqw "$(pu_http_fields "$(probe thr 429)")" ' http=429' '429:said (its code is F-RATE separately)'
eqw "$(pu_http_fields "$(probe edge 599)")" ' http=599' '599:said'
eqw "$(pu_http_fields "$(probe strnum "\"404\"")")" ' http=404' 'a numeric string is still the number'
# A probe that is absent or broken is "not known" — never a page verdict, and
# never an error the caller has to handle (the lane runs with set -e).
: > "$T/empty.json"
eqw "$(pu_http_fields "$T/empty.json")" '' 'empty-file:silent'
printf 'not json at all\n' > "$T/junk.json"
eqw "$(pu_http_fields "$T/junk.json")" '' 'junk:silent'
printf '[404]\n' > "$T/arr.json"
eqw "$(pu_http_fields "$T/arr.json")" '' 'array:silent'
printf '{"text":"x"}\n' > "$T/nokey.json"
eqw "$(pu_http_fields "$T/nokey.json")" '' 'no-http-key:silent'
eqw "$(pu_http_fields "$T/absent.json")" '' 'no-file:silent'
eqw "$(pu_http_status "$T/junk.json")" '0' 'status:junk-is-zero'

# ---- 3. the codes the skill already documents ------------------------------
eqw "$(pu_http_code 404)" 'F-NOTFOUND' 'code:404'
eqw "$(pu_http_code 410)" 'F-NOTFOUND' 'code:410'
eqw "$(pu_http_code 400)" 'F-SERVER' 'code:400 (the site answered; reason= names it)'
eqw "$(pu_http_code 500)" 'F-SERVER' 'code:500'
eqw "$(pu_http_code 503)" 'F-SERVER' 'code:503'
eqw "$(pu_http_code 200)" '' 'code:200-none'
eqw "$(pu_http_code 0)" '' 'code:0-none'
eqw "$(pu_http_code 'abc')" '' 'code:garbage-none'

# ---- 4. the opt-in: which statuses a caller asked to fail on ---------------
fails() { pu_http_fails "$1" "$2" && printf 'y' || printf 'n'; }
eqw "$(fails 404 off)" 'n' 'mode:off-404'
eqw "$(fails 500 off)" 'n' 'mode:off-500'
eqw "$(fails 404 4xx)" 'y' 'mode:4xx-404'
eqw "$(fails 400 4xx)" 'y' 'mode:4xx-400'
eqw "$(fails 500 4xx)" 'n' 'mode:4xx-500'
eqw "$(fails 500 5xx)" 'y' 'mode:5xx-500'
eqw "$(fails 404 5xx)" 'n' 'mode:5xx-404'
eqw "$(fails 503 all)" 'y' 'mode:all-503'
eqw "$(fails 410 all)" 'y' 'mode:all-410'
eqw "$(fails 200 all)" 'n' 'mode:all-200'
eqw "$(fails 0 all)" 'n' 'mode:all-unknown'
eqw "$(fails 302 all)" 'n' 'mode:all-redirect'
pu_http_mode_ok off && ok mode:known-off "off" || no mode:known-off "off refused"
pu_http_mode_ok 4xx && ok mode:known-4xx "4xx" || no mode:known-4xx "4xx refused"
pu_http_mode_ok 5xx && ok mode:known-5xx "5xx" || no mode:known-5xx "5xx refused"
pu_http_mode_ok all && ok mode:known-all "all" || no mode:known-all "all refused"
pu_http_mode_ok bogus && no mode:unknown-refused "bogus accepted" || ok mode:unknown-refused "bogus refused"
pu_http_mode_ok '' && no mode:empty-refused "blank accepted" || ok mode:empty-refused "blank refused"

# ---- 5. the wiring (run.sh, read by source) --------------------------------
RUN="$TREE/bin/run.sh"
CONF="$TREE/bin/pu-config.sh"
# The rule is in one place: the threshold and the field shape live in pu-config.
case "$(grep -c 'printf . http=%s.' "$CONF")" in
  1) ok wire:rule-one-place "the field is built in pu-config.sh only" ;;
  *) no wire:rule-one-place "$(grep -c 'printf . http=%s.' "$CONF") copies" ;;
esac
if g 'HTTPF=$(pu_http_fields "$PROBE")' "$RUN"; then ok wire:run-asks "run.sh asks the rule"; else no wire:run-asks "run.sh does not call pu_http_fields"; fi
case "$(grep -c 'HTTPF=$(pu_http_fields' "$RUN")" in
  1) ok wire:run-once "asked once per attempt" ;;
  *) no wire:run-once "$(grep -c 'HTTPF=$(pu_http_fields' "$RUN")" ;;
esac
# Success line: the field rides on the read/open verdict (EXTRA).
if g '$RLANDED${HTTPF}${DIFFF' "$RUN"; then ok wire:ok-line "on the success verdict line"; else no wire:ok-line "not on the success line"; fi
# Failure lines: the generic one carries the field and, with --fail-http, the
# exact number as reason= (the code alone is one word for two very different
# pages: a 404 and a 500 are both "not the page you asked for").
if g '"$HTTPIN$HTTPWHY"' "$RUN"; then ok wire:fail-line "on the failure verdict line"; else no wire:fail-line "not on the failure line"; fi
if g 'builtin-browser "$HTTPIN"' "$RUN"; then ok wire:empty-line "on the F-EMPTY line"; else no wire:empty-line "not on the F-EMPTY line"; fi
if g 'HTTPWHY=" reason=status_${HTTPST}"' "$RUN"; then ok wire:reason "reason= names the number"; else no wire:reason "no reason field"; fi
# A more specific verdict keeps its code: --fail-http only turns a page that
# would otherwise read as content into a failure.
if g 'if [ "$CODE" = "-" ] && pu_http_fails' "$RUN"; then ok wire:specific-wins "only a would-be ok is changed"; else no wire:specific-wins "would override F-IP/F-RATE"; fi
if g 'CODE=$(pu_http_code "$HTTPST")' "$RUN"; then ok wire:code "the code comes from the rule"; else no wire:code "no code mapping"; fi
# The stderr sentence says once what the number means (a retry loop must not
# repeat it for every attempt).
if g 'HTTP_NOTED' "$RUN"; then ok wire:note-once "the note is said once"; else no wire:note-once "no one-shot guard"; fi
# Usage says what the field is and how to make it fatal.
if g '--fail-http[=4xx|5xx|all]' "$RUN" && g 'http=<n>' "$RUN"; then ok wire:usage "usage names both"; else no wire:usage "usage missing"; fi

# ---- 6. the argument check, end to end (no browser) ------------------------
# A mode this lane does not know is refused before any browser work: exit 2,
# one sentence, and no verdict line (nothing was attempted).
export PICKLE_ULTRA_STATE_DIR="$T/state"
mkdir -p "$PICKLE_ULTRA_STATE_DIR"
OUT=$(bash "$RUN" open --fail-http=bogus 'http://127.0.0.1:1/x' 2>&1); RC=$?
case "$RC" in
  2) ok arg:exit "unknown mode → exit 2" ;;
  *) no arg:exit "exit $RC" ;;
esac
case "$OUT" in
  *'--fail-http'*) ok arg:says "the sentence names the flag" ;;
  *) no arg:says "$(printf '%s' "$OUT" | head -1)" ;;
esac
case "$OUT" in
  *'%%CHAIN%%'*) no arg:no-verdict "a verdict line was printed" ;;
  *) ok arg:no-verdict "no verdict line" ;;
esac
# Nothing reached the daemon stage: no socket, no pid file, no Chrome directory.
# `chrome-version` is the only thing a refused call may leave — run.sh probes the
# binary's version cache on every call, before it parses the flags (pu-config.sh
# `pu_chrome_full_version`), so on a host with Chrome installed it appears even
# when the call exits 2 without touching a browser. (18차: the empty-dir form
# failed on every host that has Chrome — the same fix clickfiles took in 17차.)
LEFT="$(ls -A "$PICKLE_ULTRA_STATE_DIR" 2>/dev/null | grep -vx 'chrome-version' | tr '\n' ' ')"
case "$LEFT" in
  '') ok arg:no-state "no daemon or socket was started" ;;
  *) no arg:no-state "$LEFT" ;;
esac

printf '\n%d PASS / %d FAIL\n' "$NP" "$NF"
[ "$NF" = 0 ]
