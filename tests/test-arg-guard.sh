#!/usr/bin/env bash
# test-arg-guard.sh — an option a command does not take is refused, not swallowed
# (P-69/P-71/P-72 port, na9 19차, 2026-12-02)
#
#   bash tests/test-arg-guard.sh
#
# No browser and no daemon: every case below is decided before the first lane,
# before a socket, and before a state directory is used for anything.
#
# What it locks:
#   1. syntax of the four scripts and this file;
#   2. run.sh read/open refuses an unknown option — AFTER the URL (it used to
#      vanish, and the read ran with the filter off) and BEFORE it (it used to
#      become the URL), and refuses a second positional;
#   3. shot names the flags this build never took (--full/--clip/--ref/--tile)
#      instead of answering with a viewport PNG;
#   4. the action lanes refuse a trailing option/extra argument (click, type,
#      scroll); a scroll count that is not a number is refused, not read as 5;
#   5. chain.sh takes <mode> <url> and nothing else — too few, too many, an
#      option, an empty URL, each exit 2 with one sentence and no lane;
#   6. fetch.sh refuses a dash-leading URL and never hands it to curl (the
#      measured gap: `fetch.sh "-K<file>"` made curl read that file as config);
#   7. batch.sh refuses a step that breaks its own shape (warm extra, js a b,
#      read with no URL) and counts it as a failed step;
#   8. none of the refusals opens a socket or prints a verdict line;
#   9. the suite is registered in tests/run-tests.sh.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-arg-guard: node not found" >&2; exit 1; }
PATH="$(dirname "$NODE"):$PATH"; export PATH

NP=0; NG=0
ok() { NP=$((NP+1)); printf 'PASS  %-26s %s\n' "$1" "$2"; }
no() { NG=$((NG+1)); printf 'FAIL  %-26s %s\n' "$1" "$2"; }
T="$(mktemp -d "${TMPDIR:-/tmp}/argguard-XXXXXX")" || exit 1
cleanup() { rm -rf "$T" 2>/dev/null || true; }
trap cleanup EXIT

# ---- 1. syntax ---------------------------------------------------------------
BAD=""
for f in bin/run.sh bin/chain.sh bin/fetch.sh bin/batch.sh tests/test-arg-guard.sh; do
  bash -n "$TREE/$f" 2>/dev/null || BAD="$BAD $f"
done
[ -z "$BAD" ] && ok syntax 'run.sh · chain.sh · fetch.sh · batch.sh · this suite parse' || no syntax "bad:$BAD"

# ---- 2..4. run.sh: the refusal, its sentence, and its silence ----------------
# refuse <name> <word that must appear> <run.sh args...>
refuse() {
  local name="$1" word="$2"; shift 2
  local S="$T/st-$name" out err rc=0 why=""
  out=$(PICKLE_ULTRA_STATE_DIR="$S" bash "$TREE/bin/run.sh" "$@" 2> "$T/err-$name.txt"); rc=$?
  err=$(cat "$T/err-$name.txt" 2>/dev/null || true)
  [ "$rc" = 2 ] || why="$why rc=$rc"
  printf '%s' "$err" | grep -q '알 수 없는 옵션\|인자가 너무 많다\|이 빌드에 없다\|스크롤 횟수' || why="$why no-sentence"
  printf '%s' "$err" | grep -qF -- "$word" || why="$why no-token"
  printf '%s' "$out" | grep -q '^%%CHAIN%%' && why="$why verdict-line"
  [ -S "$S/cdp-daemon.sock" ] && why="$why socket"
  if [ -z "$why" ]; then ok "$name" 'rc=2 · sentence names it · no socket'
  else no "$name" "$why | $(printf '%s' "$err" | head -1)"; fi
}
refuse read-after-url   '--leann'   read "http://example.test/" --leann
refuse read-before-url  '--leann'   read --leann "http://example.test/"
refuse read-extra-arg   '너무 많다'  read "http://example.test/" extra
refuse open-typo        '--dif'     open --dif "http://example.test/"
refuse shot-no-full     '--full'    shot "http://example.test/" "$T/o.png" --full
refuse shot-no-tile     '--tile'    shot "http://example.test/" "$T/o.png" --tile 300
refuse click-typo       '--popup'   click "http://example.test/" e1 --popup
refuse type-extra       '너무 많다'  type "http://example.test/" '#q' hi extra
refuse scroll-flag      '--down'    scroll "http://example.test/" --down
[ -f "$T/o.png" ] && no shot-no-file 'a PNG was written for a refused shot' || ok shot-no-file 'no file written'

# A known option still reaches the parse (it stops at the URL requirement here:
# this suite has no browser, so the assertion is that it was NOT refused).
OUT=$(PICKLE_ULTRA_STATE_DIR="$T/st-known" bash "$TREE/bin/run.sh" read --depth x "http://example.test/" 2>&1); RC=$?
case "$OUT" in
  *'--depth 는 0 이상의 정수'*) ok known-option '--depth is still parsed (its own integer check answers)' ;;
  *) no known-option "rc=$RC $(printf '%s' "$OUT" | head -1 | cut -c1-80)" ;;
esac

# ---- 4b. P-74: a missing value or positional is an ARGUMENT error ----------
# Measured on 562ce7c before this guard (2026-12-02):
#   run.sh read <url> --depth   -> rc=1, empty stderr  (the `shift 2` failed
#                                  under set -e, and 1 is the page-failure code)
#   run.sh click                -> rc=1, `line 743: 1: usage: run.sh click …`
#   run.sh check <url>          -> rc=1, the shell's placeholder message
# arg_error <name> <word> <sentence-re> <run.sh args...>
arg_error() {
  local name="$1" word="$2" re="$3"; shift 3
  local S="$T/ae-$name" out err rc=0 why=""
  out=$(PICKLE_ULTRA_STATE_DIR="$S" bash "$TREE/bin/run.sh" "$@" 2> "$T/ae-err-$name.txt"); rc=$?
  err=$(cat "$T/ae-err-$name.txt" 2>/dev/null || true)
  [ "$rc" = 2 ] || why="$why rc=$rc"
  printf '%s' "$err" | grep -qE "$re" || why="$why no-sentence"
  printf '%s' "$err" | grep -qF -- "$word" || why="$why no-token"
  printf '%s' "$out" | grep -q '^%%CHAIN%%' && why="$why verdict-line"
  [ -S "$S/cdp-daemon.sock" ] && why="$why socket"
  if [ -z "$why" ]; then ok "$name" 'rc=2 · sentence names it · no socket'
  else no "$name" "$why | $(printf '%s' "$err" | head -1)"; fi
}
NEED='값이 필요하다|누락'
arg_error depth-no-value      '--depth'  "$NEED" read "http://example.test/" --depth
arg_error depth-no-value2     '--depth'  "$NEED" read --depth
arg_error paper-no-value      '--paper'  "$NEED" pdf "http://example.test/" "$T/o.pdf" --paper
arg_error margin-no-value     '--margin' "$NEED" pdf "http://example.test/" "$T/o.pdf" --margin
arg_error scale-no-value      '--scale'  "$NEED" pdf "http://example.test/" "$T/o.pdf" --scale
arg_error read-no-url         'URL'      "$NEED" read
arg_error click-no-url        'URL'      "$NEED" click
arg_error click-no-ref        'ref|css'  "$NEED" click "http://example.test/"
arg_error type-no-text        'text'     "$NEED" type "http://example.test/" '#q'
arg_error check-no-ref        'ref|css'  "$NEED" check "http://example.test/"
arg_error shot-no-out         'out.png'  "$NEED" shot "http://example.test/"
arg_error extract-no-css      'css'      "$NEED" extract "http://example.test/"
arg_error pdf-no-out          'out.pdf'  "$NEED" pdf "http://example.test/"
arg_error batchurls-no-file   'url-file' "$NEED" batch-urls
arg_error rawjs-no-script     'script.js' "$NEED" -f
[ -f "$T/o.pdf" ] && no arg-no-file 'a PDF was written for a refused pdf' || ok arg-no-file 'no file written'
# The two lane scripts say it in their own words, with the same code.
OUT=$(PICKLE_ULTRA_STATE_DIR="$T/fe2" bash "$TREE/bin/fetch.sh" 2>&1); RC=$?
[ "$RC" = 2 ] && printf '%s' "$OUT" | grep -q 'URL 누락' && ok fetch-no-url 'rc=2 · URL 누락' || no fetch-no-url "rc=$RC $OUT"
OUT=$(PICKLE_ULTRA_STATE_DIR="$T/ba2" bash "$TREE/bin/batch.sh" 2>&1); RC=$?
[ "$RC" = 2 ] && printf '%s' "$OUT" | grep -q 'steps-file 누락' && ok batch-no-file 'rc=2 · steps-file 누락' || no batch-no-file "rc=$RC $OUT"
# A value that starts with a dash is still expressible after `--` (the option
# rule and this one must not close that door).
OUT=$(PICKLE_ULTRA_STATE_DIR="$T/ae-dash" bash "$TREE/bin/run.sh" type "http://example.test/" '#q' -- -5 2>&1); RC=$?
case "$OUT" in
  *'누락'*) no dash-value "the text '-5' was read as missing" ;;
  *) ok dash-value "'-- -5' is not an argument error (rc=$RC)" ;;
esac

# ---- 5. chain.sh: <mode> <url> and nothing else ------------------------------
chain_refuse() { # name, expected word, args...
  local name="$1" word="$2"; shift 2
  local out err rc=0 why=""
  out=$(PICKLE_ULTRA_STATE_DIR="$T/ch-$name" bash "$TREE/bin/chain.sh" "$@" 2> "$T/cerr-$name.txt"); rc=$?
  err=$(cat "$T/cerr-$name.txt" 2>/dev/null || true)
  [ "$rc" = 2 ] || why="$why rc=$rc"
  printf '%s' "$err" | grep -qF -- "$word" || why="$why no-token"
  printf '%s' "$out" | grep -q '^%%CHAIN%%' && why="$why verdict-line"
  [ -S "$T/ch-$name/cdp-daemon.sock" ] && why="$why socket"
  if [ -z "$why" ]; then ok "$name" 'rc=2 · sentence · no lane'
  else no "$name" "$why | $(printf '%s' "$err" | head -1)"; fi
}
chain_refuse no-args      '모자란다'   ""
chain_refuse one-arg      '모자란다'   read
chain_refuse opt-after    '알 수 없는 옵션' read "http://example.test/" --lean
chain_refuse opt-before   '알 수 없는 옵션' read --lean "http://example.test/"
chain_refuse opt-as-mode  '알 수 없는 옵션' --lean "http://example.test/"
chain_refuse extra-arg    '인자가 너무 많다' read "http://example.test/" extra
chain_refuse empty-url    'URL 이 비었다' read ''

# ---- 6. fetch.sh: a dash-leading URL never reaches curl ----------------------
# The measured gap: a config file handed to curl as `-K<file>` made curl request
# the URL inside it and honour `output =`. After the guard: exit 2, and the file
# the config named is never written.
cat > "$T/cfg" <<CFG
url = "file://$TREE/README.md"
silent
output = "$T/leak.html"
CFG
OUT=$(PICKLE_ULTRA_STATE_DIR="$T/fe" bash "$TREE/bin/fetch.sh" "-K$T/cfg" 2> "$T/ferr.txt"); RC=$?
grep -q '알 수 없는 옵션' "$T/ferr.txt" && ok fetch-sentence 'says 알 수 없는 옵션' || no fetch-sentence "$(head -1 "$T/ferr.txt")"
[ "$RC" = 2 ] && ok fetch-rc 'rc=2' || no fetch-rc "rc=$RC"
[ ! -e "$T/leak.html" ] && ok fetch-no-leak "the config's output file was never written" || no fetch-no-leak 'leak.html exists'
printf '%s' "$OUT" | grep -q '%%CHAIN%%' && no fetch-no-line 'a verdict line was printed' || ok fetch-no-line 'no verdict line'

# ---- 7. batch.sh: a step that breaks its shape is a failed step --------------
cat > "$T/steps.txt" <<'STEPS'
warm extra
js a b
read
stop now
STEPS
BOUT=$(PICKLE_ULTRA_STATE_DIR="$T/ba" bash "$TREE/bin/batch.sh" "$T/steps.txt" 2>&1); BRC=$?
printf '%s\n' "$BOUT" | grep -q '^%%BATCH%% steps=4 ok=0 fail=4' \
  && ok batch-count 'steps=4 ok=0 fail=4' \
  || no batch-count "$(printf '%s' "$BOUT" | grep '^%%BATCH%%' || echo 'no summary')"
[ "$BRC" = 1 ] && ok batch-rc 'rc=1' || no batch-rc "rc=$BRC"
printf '%s\n' "$BOUT" | grep -q 'warm 단계는 인자를 받지 않는다' && ok batch-warm 'warm extra is refused' || no batch-warm 'no sentence for warm extra'
printf '%s\n' "$BOUT" | grep -q 'read 단계는 URL 하나가 필요하다' && ok batch-read 'read with no URL is refused' || no batch-read 'no sentence for bare read'

# ---- 9. registration ---------------------------------------------------------
grep -q 'argguard' "$HERE/run-tests.sh" && ok registered 'argguard is in tests/run-tests.sh' || no registered 'not registered'

echo "test-arg-guard: PASS=$NP FAIL=$NG"
[ "$NG" -eq 0 ]
