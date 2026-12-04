#!/usr/bin/env bash
# fetch.sh — L0 레인: 브라우저 없이 curl + 표준 라이브러리만으로 본문만 뽑는다.
# Usage: fetch.sh <url>
#        fetch.sh <url> --html-out FILE   (also keep the raw HTML it downloaded)
# The second form exists for the judgement gate (bin/nl-run.sh): a planner can
# choose a selector only from structure, and this lane has already downloaded
# the document. The copy is written ONLY on a readable answer (`status=ok`), so
# a blocked or sign-in page cannot quietly become a kept file to work around.
# 마지막 stdout 줄은 항상 구조화 결과:
#   %%CHAIN%% lane=L0 mode=read status=ok|fail code=<F-*> elapsed_s=<n> chars=<n> http=<code> next=<..>
# 실패면 본문을 출력하지 않는다(진단은 stderr). 프록시 없음 — 이 환경은 직결.
#
# 판정은 bin/detect-page.py가 한다(HTTP 상태 + <title> + 마커 + 본문 길이·모양).
# 2026-11-27 이전에는 본문 키워드 grep만 봤기 때문에 "Access denied를 고치는
# 방법" 같은 정상 문서가 F-IP로, `type = 'password'` 표기의 입력란이 로그인벽
# 감지에서 빠지는 오판이 있었다.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# (P-108, na9 25차, ported 2026-12-04) `--help` reached the URL checks below and
# was answered "알 수 없는 옵션 --help" — the guard that exists to stop a scraped
# value from becoming an option. A help request is not that: this file's header,
# on stdout, exit 0; cut at `set -uo pipefail` so it stays the whole header. Every
# other dash-leading value is still refused exactly as before.
case "${1:-}" in
  -h|--help|help)
    sed -n '2,/^set -uo pipefail/{/^set -uo pipefail/d;p}' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0 ;;
esac
# P-74 (na9 20차): a missing URL is an argument error (2), said in this lane's
# own words. It used to be the shell's `line 14: 1: usage: fetch.sh <url>` + exit
# 1, the code a page failure uses.
if [ -z "${1:-}" ]; then
  echo "fetch.sh: URL 누락 (usage: fetch.sh <url>)" >&2
  exit 2
fi
URL=$1
# --html-out FILE: keep the raw HTML this lane downloaded. Never printed; the
# caller owns the path and it may be a relative one.
HTML_OUT=""
if [ "${2:-}" = "--html-out" ] && [ -n "${3:-}" ]; then HTML_OUT="$3"; fi
keep_html() {
  [ -n "$HTML_OUT" ] || return 0
  mkdir -p "$(dirname "$HTML_OUT")" 2>/dev/null || true
  cp "$HTML" "$HTML_OUT" 2>/dev/null || true
}
. "$HERE/pu-config.sh"
# A URL a client passes must not be read by curl as one of its own options (P-71
# port, na9 19차 2026-12-02). Measured here before this guard: `bin/fetch.sh
# "-K<file>"` made curl read that file as its configuration — the request came
# from the file, not from the caller — and the lane answered normally.
case "$URL" in
  -*) echo "fetch.sh: 알 수 없는 옵션 $URL — 이 레인은 <url> 하나만 받는다. URL 은 '-' 로 시작하지 않는다" >&2; exit 2 ;;
esac
UA='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36'
MAXTIME="${L0_TIMEOUT:-20}"
MINCHARS="${L0_MINCHARS:-100}"
START=$(date +%s.%N)
elapsed() { awk -v s="$START" -v e="$(date +%s.%N)" 'BEGIN{printf "%.1f", e-s}'; }
result() { # status code chars http next [extra]
  local ex="${6:-}"
  while [ "${ex# }" != "$ex" ]; do ex="${ex# }"; done
  echo "%%CHAIN%% lane=L0 mode=read status=$1 code=$2 elapsed_s=$(elapsed) chars=$3 http=$4 next=$5${ex:+ $ex}${LANDED:-}";
}
RATEWIN="$HERE/ratewin.py"
# A window a previous throttle left behind is waited out when it is short (the
# same site asked us to come back in a moment), and merely reported when it is
# long — pacing, not routing: the lane still runs.
RATE_WAIT_MAX=${PU_RATE_WINDOW_WAIT_MS:-5000}
case "$RATE_WAIT_MAX" in ''|*[!0-9]*) RATE_WAIT_MAX=5000 ;; esac
# The site's own Retry-After is honoured only when it is short: a longer one is
# reported (retry_after_ms=) and left to the caller, not slept through.
RATE_RETRY_MAX=${PU_RATE_RETRY_MAX_MS:-5000}
case "$RATE_RETRY_MAX" in ''|*[!0-9]*) RATE_RETRY_MAX=5000 ;; esac
WIN_FIELD=$(python3 "$RATEWIN" check "$URL" 2>/dev/null || true)
WIN_MS=$(printf '%s\n' "$WIN_FIELD" | sed -n 's/.*wait_ms=\([0-9]*\).*/\1/p' | head -1)
[ -n "${WIN_MS:-}" ] || WIN_MS=0
COOLDOWN=""
if [ "$WIN_MS" -gt 0 ]; then
  if [ "$WIN_MS" -le "$RATE_WAIT_MAX" ]; then
    echo "fetch.sh: 이 호스트는 ${WIN_MS}ms 전에 요청 제한을 냈다 — 그만큼 기다린 뒤 한 번만 묻는다" >&2
    sleep "$(awk -v ms="$WIN_MS" 'BEGIN{printf "%.3f", ms/1000}')"
    COOLDOWN="rate_cooldown=1 wait_ms=$WIN_MS"
  else
    COOLDOWN="rate_window_ms=$WIN_MS"
  fi
fi
retry_after_ms() { python3 - "$1" <<'PYEOF'
import email.utils, sys, time
# The site's own "come back in N". A delta-seconds value or an HTTP date; the
# last header wins because -L leaves one per hop and the final response is the
# one whose body we judged.
try:
    raw = open(sys.argv[1], errors='replace').read()
except Exception:
    print(0); raise SystemExit
val = ''
for line in raw.splitlines():
    if line.lower().startswith('retry-after:'):
        val = line.split(':', 1)[1].strip()
if not val:
    print(0); raise SystemExit
if val.isdigit():
    print(int(val) * 1000); raise SystemExit
try:
    dt = email.utils.parsedate_to_datetime(val)
    print(max(0, int((dt.timestamp() - time.time()) * 1000)))
except Exception:
    print(0)
PYEOF
}
# PUB-203: engine failure is F-DETECT, never "-" (a normal page).
ENGINE="${PU_DETECT_ENGINE:-$HERE/detect-page.py}"
code_of() { python3 -c 'import json,sys
raw = sys.stdin.read().strip()
if not raw:
    print("F-DETECT"); sys.exit(0)
try:
    code = json.loads(raw).get("code")
except Exception:
    print("F-DETECT"); sys.exit(0)
code = "" if code is None else str(code).strip()
if code not in {"-", "F-AUTH", "F-BOT", "F-IP", "F-EMPTY", "F-RATE",
                "F-SERVER", "F-NOTFOUND", "F-NET", "F-TIMEOUT", "F-DETECT"}:
    print("F-DETECT"); sys.exit(0)
print(code)'; }

HTML=$(mktemp "$TMPDIR/l0-XXXXXX.html")
TXT=$(mktemp "$TMPDIR/l0-XXXXXX.txt")
ERR=$(mktemp "$TMPDIR/l0-XXXXXX.err")
HDR=$(mktemp "$TMPDIR/l0-XXXXXX.hdr")
trap 'rm -f "$HTML" "$TXT" "$ERR" "$HDR"' EXIT

# `--` before the URL: curl treats an argument as an option otherwise, and this
# lane's URL comes from a caller.
CURLW=$(curl -sS -A "$UA" -L -D "$HDR" --max-time "$MAXTIME" -o "$HTML" -w '%{http_code}\t%{url_effective}' -- "$URL" 2>"$ERR")
RC=$?
HTTP=${CURLW%%"$(printf '\t')"*}
EFFURL=${CURLW#*"$(printf '\t')"}
[ "$EFFURL" = "$CURLW" ] && EFFURL=""
LANDED=$(pu_landed_fields "$URL" "${EFFURL:-$URL}")
[ -n "$LANDED" ] && echo "fetch.sh: 다른 호스트로 착지했다 — 요청 $(pu_url_host "$URL") → 착지 $(pu_url_host "${EFFURL:-$URL}") (본문은 착지한 쪽의 것이다)" >&2
if [ $RC -ne 0 ]; then
  if [ $RC -eq 28 ]; then result fail F-TIMEOUT 0 000 none "$COOLDOWN"; else result fail F-NET 0 000 none "$COOLDOWN"; fi
  cat "$ERR" >&2
  exit 1
fi
RA_MS=$(retry_after_ms "$HDR" 2>/dev/null || echo 0)
case "${RA_MS:-0}" in ''|*[!0-9]*) RA_MS=0 ;; esac
RA_FIELD=""; [ "$RA_MS" -gt 0 ] && RA_FIELD="retry_after_ms=$RA_MS ra_src=header"

python3 "$HERE/html2text.py" < "$HTML" > "$TXT" 2>/dev/null
CHARS=$(wc -m < "$TXT")

# One engine for status/title/markers/shape/password fields.
# F-EMPTY from the engine means "no body text"; the MINCHARS gate below owns
# that verdict, so an empty answer falls through to it.
ENGINE_JSON=$( { python3 "$ENGINE" --mode l0 --html "$HTML" --http "${HTTP:-0}" --text-chars "$CHARS" || true; } )
CODE=$(printf '%s\n' "$ENGINE_JSON" | code_of)
REASON=$(printf '%s\n' "$ENGINE_JSON" | python3 -c 'import json,sys
raw = sys.stdin.read().strip()
try: print(json.loads(raw).get("reason") or "")
except Exception: print("")')
[ "$CODE" = "F-EMPTY" ] && CODE=-
# A non-success status that the engine did not call a block is a transport-level
# failure (500, 404, 0). The old script mapped this with a case statement and
# the rewrite dropped it, which turned a 500 into F-EMPTY.
if [ "$CODE" = "-" ]; then
  case "${HTTP:-0}" in
    2*|3*) ;;
    *) CODE=F-NET ;;
  esac
fi
if [ "$CODE" != "-" ]; then
  case "$CODE" in
    F-RATE)
      # Remember the window (diagnostics + pacing only): the next command for
      # this host should not spend a request it knows the answer to.
      local_ms=${RA_MS:-0}
      [ "$local_ms" -gt 0 ] || local_ms=${PU_RATE_WINDOW_MS:-15000}
      python3 "$RATEWIN" note "$URL" --ms "$local_ms" --why "${REASON:-status_${HTTP}}" --retry-after-ms "$RA_MS" >/dev/null 2>&1 || true
      if [ "$RA_MS" -gt 0 ] && [ "$RA_MS" -le "$RATE_RETRY_MAX" ]; then
        # The site named a short window: wait it out and ask once more, which is
        # what the page itself asks for (a longer one is only reported).
        WAIT_MS=$RA_MS
        echo "fetch.sh: 사이트가 ${WAIT_MS}ms 뒤 다시 오라고 했다 — 기다린 뒤 한 번 더 묻는다" >&2
        sleep "$(awk -v ms="$WAIT_MS" 'BEGIN{printf "%.3f", ms/1000}')"
        CURLW=$(curl -sS -A "$UA" -L -D "$HDR" --max-time "$MAXTIME" -o "$HTML" -w '%{http_code}\t%{url_effective}' -- "$URL" 2>"$ERR")
        RC=$?
        HTTP=${CURLW%%"$(printf '\t')"*}
        EFFURL=${CURLW#*"$(printf '\t')"}
        [ "$EFFURL" = "$CURLW" ] && EFFURL=""
        LANDED=$(pu_landed_fields "$URL" "${EFFURL:-$URL}")
        if [ $RC -ne 0 ]; then
          # The re-ask itself failed: that is a transport answer, not a rate
          # refusal — F-RATE here would tell the caller to wait when the request
          # never came back.
          if [ $RC -eq 28 ]; then
            result fail F-TIMEOUT 0 000 none "rate_retry=1 tries=2 wait_ms=$WAIT_MS${COOLDOWN:+ $COOLDOWN}"
          else
            result fail F-NET 0 000 none "rate_retry=1 tries=2 wait_ms=$WAIT_MS${COOLDOWN:+ $COOLDOWN}"
          fi
          cat "$ERR" >&2
          exit 1
        fi
        python3 "$HERE/html2text.py" < "$HTML" > "$TXT" 2>/dev/null
        CHARS=$(wc -m < "$TXT")
        ENGINE_JSON=$( { python3 "$ENGINE" --mode l0 --html "$HTML" --http "${HTTP:-0}" --text-chars "$CHARS" || true; } )
        CODE=$(printf '%s\n' "$ENGINE_JSON" | code_of)
        REASON=$(printf '%s\n' "$ENGINE_JSON" | python3 -c 'import json,sys
raw = sys.stdin.read().strip()
try: print(json.loads(raw).get("reason") or "")
except Exception: print("")')
        RA_MS=$(retry_after_ms "$HDR" 2>/dev/null || echo 0)
        case "${RA_MS:-0}" in ''|*[!0-9]*) RA_MS=0 ;; esac
        RA_FIELD=""; [ "$RA_MS" -gt 0 ] && RA_FIELD="retry_after_ms=$RA_MS ra_src=header"
        [ "$CODE" = "F-EMPTY" ] && CODE=-
        # The second answer gets the same status rule as the first: a 500 the
        # engine did not name is a transport failure, not an empty page.
        if [ "$CODE" = "-" ]; then
          case "${HTTP:-0}" in
            2*|3*) ;;
            *) CODE=F-NET ;;
          esac
        fi
        if [ "$CODE" = "-" ] && [ "$CHARS" -ge "$MINCHARS" ]; then
          python3 "$RATEWIN" ok "$URL" >/dev/null 2>&1 || true
          keep_html
          cat "$TXT"; printf '\n'
          result ok - "$CHARS" "$HTTP" none "rate_retry=1 tries=2 wait_ms=$WAIT_MS${RA_FIELD:+ $RA_FIELD}${COOLDOWN:+ $COOLDOWN}"
          exit 0
        fi
        [ "$CODE" = "-" ] && CODE=F-EMPTY
        NEXT2=builtin-browser
        case "$CODE" in F-AUTH) NEXT2=builtin-browser-vault ;; F-RATE|F-IP|F-BOT|F-EMPTY) NEXT2=builtin-browser ;; *) NEXT2=none ;; esac
        result fail "$CODE" "$CHARS" "$HTTP" "$NEXT2" "rate_retry=1 tries=2 wait_ms=$WAIT_MS rate_window=1 window_ms=$local_ms${RA_FIELD:+ $RA_FIELD}${COOLDOWN:+ $COOLDOWN} why=\"${REASON:-status_${HTTP}}\""
        exit 1
      fi
      result fail "$CODE" "$CHARS" "$HTTP" builtin-browser "rate_window=1 window_ms=$local_ms${RA_FIELD:+ $RA_FIELD}${COOLDOWN:+ $COOLDOWN} why=\"${REASON:-status_${HTTP}}\""
      ;;
    F-AUTH)                 result fail "$CODE" "$CHARS" "$HTTP" builtin-browser-vault "${RA_FIELD:+$RA_FIELD}${COOLDOWN:+ $COOLDOWN}" ;;
    F-IP|F-BOT|F-EMPTY)     result fail "$CODE" "$CHARS" "$HTTP" builtin-browser "${RA_FIELD:+$RA_FIELD}${COOLDOWN:+ $COOLDOWN}" ;;
    *)                      result fail "$CODE" "$CHARS" "$HTTP" none "${RA_FIELD:+$RA_FIELD}${COOLDOWN:+ $COOLDOWN}" ;;   # F-DETECT / F-NET / F-TIMEOUT
  esac
  exit 1
fi
if [ "$CHARS" -lt "$MINCHARS" ]; then
  result fail F-EMPTY "$CHARS" "$HTTP" builtin-browser "${COOLDOWN:+$COOLDOWN}"; exit 1
fi
# The host answered: whatever window a throttle left is over.
python3 "$RATEWIN" ok "$URL" >/dev/null 2>&1 || true
keep_html
cat "$TXT"
printf '\n'
result ok - "$CHARS" "$HTTP" none "${RA_FIELD:+$RA_FIELD}${COOLDOWN:+ $COOLDOWN}"
exit 0
