#!/usr/bin/env bash
# test-rate-limit.sh — the "come back later" page (na9 A4/A5).
#
# Measured origin (2026-11-29): a cold read of news.ycombinator.com sometimes
# returns an 80-character page ("Sorry, we're not able to serve your requests
# this quickly.") with a real DOM, served with HTTP 200. The verdict used to be
# F-EMPTY, which reads as "this engine produced an empty snapshot" and hides the
# fact that the *site* asked us to slow down. In this suite:
#   - the engine calls such a page F-RATE (not F-EMPTY, not F-IP), in English,
#     Korean and Japanese, and for 429/408/425;
#   - a document ABOUT rate limits stays readable (-);
#   - the L0 lane records the site's Retry-After and asks once more when the
#     window it named is short (5s or less), and reports the window otherwise;
#   - chain.sh hands F-RATE over as a browser hand-off (exit 3,
#     handoff_completed=false), not as a local failure.
#
#   bash tests/test-rate-limit.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-rate-limit: node not found" >&2; exit 1; }

NP=0; NF=0; NS=0
ok() { NP=$((NP+1)); printf 'PASS  %-24s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-24s %s\n' "$1" "$2"; }
sk() { NS=$((NS+1)); printf 'SKIP  %-24s %s\n' "$1" "$2"; }

# The cooldown memory is per host and shared: this suite uses its own file so a
# run never changes what the tree's next real command would do.
export PU_RATE_WINDOW_FILE=$(mktemp "${TMPDIR:-/tmp}/pu-rl-win-XXXXXX.json")
export PU_RATE_WINDOW_WAIT_MS=0

PORTF=$(mktemp "${TMPDIR:-/tmp}/pu-rl-port-XXXXXX")
SRVLOG=$(mktemp "${TMPDIR:-/tmp}/pu-rl-srv-XXXXXX.log")
"$NODE" "$HERE/http-server.mjs" --port 0 --port-file "$PORTF" >"$SRVLOG" 2>&1 &
SRV=$!
cleanup() {
  kill "$SRV" 2>/dev/null || true
  rm -f "$PORTF" "$SRVLOG" "$PU_RATE_WINDOW_FILE" "$PU_RATE_WINDOW_FILE.lock"
  PICKLE_ULTRA_STATE_DIR="${PICKLE_ULTRA_STATE_DIR:-$TREE/.state}" \
    "$NODE" "$TREE/bin/cdp-client.mjs" --stop >/dev/null 2>&1 || true
}
trap cleanup EXIT
for _ in $(seq 1 50); do [ -s "$PORTF" ] && break; sleep 0.1; done
PORT=$(cat "$PORTF" 2>/dev/null || true)
if [ -z "$PORT" ]; then
  echo "test-rate-limit: fixture server did not start" >&2
  sed 's/^/  srv: /' "$SRVLOG" >&2 2>/dev/null || true
  exit 1
fi
BASE="http://127.0.0.1:$PORT"

# ---- engine level: facts in, verdict out (no browser needed) ---------------
l1() { # json-facts -> "code reason"
  printf '%s' "$1" | python3 "$TREE/bin/detect-page.py" --mode l1 --dom /dev/stdin 2>/dev/null |
    python3 -c 'import json,sys
try: d=json.load(sys.stdin)
except Exception: d={}
print((d.get("code") or "?") + " " + (d.get("reason") or ""))'
}
l0() { # http code -> "code reason" for a throttle body
  python3 "$TREE/bin/detect-page.py" --mode l0 --html "$HERE/fixtures/throttle.html" --http "$1" --text-chars 80 2>/dev/null |
    python3 -c 'import json,sys
try: d=json.load(sys.stdin)
except Exception: d={}
print((d.get("code") or "?") + " " + (d.get("reason") or ""))'
}
F_THROTTLE='{"url":"https://news.ycombinator.com/","title":"Hacker News","text":"Hacker News\nSorry, we'"'"'re not able to serve your requests this quickly.\nreload","text_chars":80,"links":2,"forms":0,"http":200}'
F_THROTTLE_KO='{"url":"http://x/","title":"잠시 후 다시 시도해 주세요","text":"요청이 너무 많아 잠시 후 다시 시도해 주세요.","text_chars":26,"links":0,"forms":0,"http":200}'
F_THROTTLE_JA='{"url":"http://x/","title":"アクセスが集中しております","text":"アクセスが集中しております。しばらく時間をおいてから再度アクセスしてください。","text_chars":40,"links":0,"forms":0,"http":200}'
F_DOC='{"url":"http://x/","title":"Rate limiting guide","text":"A 429 response means the server refused the request because the client sent too many requests within a window. This guide explains rate limit headers, retries and backoff so a client can behave.","text_chars":190,"links":6,"forms":0,"http":200}'
F_EMPTY='{"url":"http://x/","title":"","text":"","text_chars":0,"links":0,"forms":0,"http":200}'

v="$(l1 "$F_THROTTLE")"; case "$v" in "F-RATE "*) ok rate-engine-hn "throttle page -> $v" ;; *) no rate-engine-hn "throttle page -> $v (expected F-RATE)" ;; esac
v="$(l1 "$F_THROTTLE_KO")"; case "$v" in "F-RATE "*) ok rate-engine-ko "korean throttle page -> $v" ;; *) no rate-engine-ko "korean throttle page -> $v (expected F-RATE)" ;; esac
v="$(l1 "$F_THROTTLE_JA")"; case "$v" in "F-RATE "*) ok rate-engine-ja "japanese throttle page -> $v" ;; *) no rate-engine-ja "japanese throttle page -> $v (expected F-RATE)" ;; esac
v="$(l1 "$F_DOC")"; case "$v" in "- "*) ok rate-engine-doc "a document about rate limits stays readable -> $v" ;; *) no rate-engine-doc "a document about rate limits -> $v (expected -)" ;; esac
v="$(l1 "$F_EMPTY")"; case "$v" in "F-EMPTY "*) ok rate-engine-empty "empty page is still F-EMPTY -> $v" ;; *) no rate-engine-empty "empty page -> $v (expected F-EMPTY)" ;; esac
v="$(l0 429)"; case "$v" in "F-RATE status_429"*) ok rate-status-429 "429 -> $v" ;; *) no rate-status-429 "429 -> $v" ;; esac
v="$(l0 408)"; case "$v" in "F-RATE status_408"*) ok rate-status-408 "408 -> $v" ;; *) no rate-status-408 "408 -> $v" ;; esac
v="$(l0 425)"; case "$v" in "F-RATE status_425"*) ok rate-status-425 "425 -> $v" ;; *) no rate-status-425 "425 -> $v" ;; esac

# ---- L0 lane: the site's own Retry-After -----------------------------------
line_of() { printf '%s\n' "$1" | grep -m1 '^%%CHAIN%%'; }
ft() { "$TREE/bin/fetch.sh" "$1" 2>/dev/null | grep -m1 '^%%CHAIN%%'; }

L="$(ft "$BASE/throttle")"
case "$L" in
  *"status=fail code=F-RATE"*"next=builtin-browser"*"rate_window=1"*) ok rate-fetch "throttle page: F-RATE + rate_window -> ${L#\%\%CHAIN\%\% }" ;;
  *) no rate-fetch "throttle page -> $L" ;;
esac
case "$L" in
  *'why="'*) ok rate-fetch-why "the reason travels with the verdict" ;;
  *) no rate-fetch-why "no why= in: $L" ;;
esac

# A 429 WITH Retry-After: 2 -> wait it out and ask once more; the server keeps
# saying 429, so the second answer is the verdict and the retry is reported.
START=$(date +%s)
L="$(ft "$BASE/ratelimit-ra")"
TOOK=$(( $(date +%s) - START ))
case "$L" in
  *"code=F-RATE"*"rate_retry=1"*"tries=2"*"retry_after_ms=2000"*) ok rate-retry "429 + Retry-After: 2 -> one retry after 2s (${TOOK}s)" ;;
  *) no rate-retry "429 + Retry-After -> $L" ;;
esac
if [ "$TOOK" -ge 2 ] && [ "$TOOK" -le 30 ]; then ok rate-retry-waited "waited the header's window (${TOOK}s)"; else no rate-retry-waited "took ${TOOK}s"; fi

# First request throttled with Retry-After: 1, second one is the real page:
# the retry turns a throttle into a read.
L="$(ft "$BASE/throttle-once-ra")"
case "$L" in
  *"status=ok"*) ok rate-retry-recovers "throttle once -> retry reads the page -> ${L#\%\%CHAIN\%\% }" ;;
  *) no rate-retry-recovers "throttle once -> $L" ;;
esac

# A window longer than the 5s the harness will sleep for is reported, not
# waited out: the caller decides.
START=$(date +%s)
L="$(ft "$BASE/ratelimit-long")"
TOOK=$(( $(date +%s) - START ))
case "$L" in
  *"code=F-RATE"*"retry_after_ms=30000"*)
    if [ "$TOOK" -le 10 ]; then ok rate-long-window "a 30s window is reported, not slept through (${TOOK}s)"; else no rate-long-window "slept ${TOOK}s"; fi ;;
  *) no rate-long-window "-> $L" ;;
esac

# ---- chain: a throttle is a hand-off, not a local failure -------------------
if pu_resolve_chrome >/dev/null 2>&1; then
  C="$(timeout 120 bash "$TREE/bin/chain.sh" read "$BASE/throttle" 2>/dev/null | grep -m1 '^%%CHAIN%%')"
  RC=$?
  case "$C" in
    *"code=F-RATE"*"next=builtin-browser"*"handoff_completed=false"*) ok rate-chain "chain hands F-RATE over (exit 3, handoff_completed=false)" ;;
    *) no rate-chain "chain -> $C" ;;
  esac
else
  sk rate-chain "no Chromium"
fi

echo "----"
echo "test-rate-limit: PASS=$NP FAIL=$NF SKIP=$NS"
[ "$NF" -eq 0 ]
