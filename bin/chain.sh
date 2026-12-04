#!/usr/bin/env bash
# chain.sh — Pickle Ultra Browser 3-lane routing.
#   chain.sh read <url>   L0(curl) → L1(raw CDP)
#   chain.sh open <url>   L1만
#
# 진입 분류(먼저): 로그인·주문·결제 **전용 경로**면 레인을 아예 타지 않는다.
#   → %%CHAIN%% lane=none status=skip code=F-AUTH chars=0 elapsed_s=0 next=builtin-browser-vault
# 서비스 루트(대학 LMS, 포털, 쇼핑몰 도메인 등)는 여기서 막지 않는다:
# 프로필에 쿠키 세션이 살아 있으면 L1이 그대로 통과하고, 로그인벽이면 F-AUTH로
# 판정해 아래 인계 규칙을 탄다. (2026-11-29: 도메인 단위 skip이 세션 생존 사이트를
# 통째로 내장 브라우저로 넘기던 문제 수정)
# 그 외에는 L0 → L1 순서로 시도하고, 결과는 항상 한 줄, 마지막 필드가 next= 다.
#   next=none                   성공
#   next=builtin-browser        차단(F-BOT/F-IP)·빈 본문 — 내장 browser_* 툴로
#   next=builtin-browser-vault  로그인벽(F-AUTH)이고 볼트에 그 도메인 자격증명이 없음
#   next=ultra-vault-login      로그인벽(F-AUTH)인데 볼트에 자격증명이 있음 — 내장
#                               브라우저로 넘기지 않고 이 하네스에서 bin/vault-login.mjs로
#                               로그인을 잇는다(vault=<entry> 동봉). PU_AUTO_LOGIN=1이면
#                               인계 전에 자동으로 시도하고 L1을 다시 판정한다.
# 자격증명 보유 판정은 bin/vault-match.py가 메타데이터(이름·용도)만 보고 한다.
# L2는 이 빌드에 구현하지 않는다(내장 브라우저 툴은 셸에서 호출되지 않는다).
# 종료코드: 0 ok / 3 브라우저 인계 / 4 볼트 인계 / 5 울트라+볼트 인계 / 1 그 외 실패
# handoff_completed=false: next= 는 "인계가 필요하다"이지 "인계가 이미 끝났다"가
# 아니다. 인계를 지시하는 모든 줄(exit 3/4/5) 끝에 이 필드를 붙여, next=만 읽는
# 소비자도 두 뜻을 구분하게 한다. 필드는 항상 줄 끝에 붙는다(기존 파서는 앞
# 필드만 읽으므로 깨지지 않는다).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Public tree and the older ub-* tree differ only in this file's name.
if [ -f "$HERE/pu-config.sh" ]; then . "$HERE/pu-config.sh"; else . "$HERE/ub-config.sh"; fi

# (P-108, na9 25차, ported 2026-12-04) `--help` fell into the argument contract
# below and was answered "인자가 모자란다" with exit 2 — a wrong sentence to a
# caller who asked a correct question. The help text is this file's own header
# (the lane order, what each next= means, the exit codes), cut at
# `set -uo pipefail` so it cannot drift from the header, printed on stdout with
# exit 0. Anything that is not a help request still goes through the contract
# unchanged.
case "${1:-}" in
  -h|--help|help)
    sed -n '2,/^set -uo pipefail/{/^set -uo pipefail/d;p}' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0 ;;
esac

# ---------------------------------------------------------------- 인자 계약
# The chain takes <mode> <url> and NOTHING else (P-69/P-71 port, na9 19차
# 2026-12-02). Before this guard `chain.sh read <url> --lean` read the page with
# the filter off and said nothing, and an extra argument was simply dropped. The
# chain answers with the UNFILTERED page by design — a caller who wants
# --lean/--fp/--no-nav/--fail-http calls run.sh directly, and the sentence says so.
# Every refusal is exit 2 before the first lane: no request, no daemon, no socket.
if [ $# -lt 2 ]; then
  echo "chain.sh: 인자가 모자란다 — usage: chain.sh read|open <url>" >&2; exit 2
fi
MODE="$1"; URL="${2:-}"
case "$MODE" in
  read|open) ;;
  -*) echo "chain.sh: 알 수 없는 옵션 '$MODE' — 첫 인자는 read 또는 open 이다 (필터 옵션은 run.sh read <url> … 으로)" >&2; exit 2 ;;
  *) echo "chain.sh: unknown mode '$MODE' (expected read or open)" >&2; exit 2 ;;
esac
case "$URL" in
  '') echo "chain.sh: URL 이 비었다 — usage: chain.sh read|open <url>" >&2; exit 2 ;;
  -*) echo "chain.sh: 알 수 없는 옵션 $URL — chain 은 <mode> <url> 만 받는다. '-' 로 시작하는 인자는 URL 이 아니다 (필터 옵션은 run.sh read <url> … 으로)" >&2; exit 2 ;;
esac
if [ $# -gt 2 ]; then
  case "${3:-}" in
    -*) echo "chain.sh: 알 수 없는 옵션 ${3} — chain 은 <mode> <url> 만 받는다 (필터 옵션은 run.sh read <url> … 으로)" >&2; exit 2 ;;
  esac
  echo "chain.sh: 인자가 너무 많다 ($#) — usage: chain.sh read|open <url> (옵션은 run.sh read <url> … 으로)" >&2; exit 2
fi
START=$(date +%s.%N)
elapsed() { awk -v s="$START" -v e="$(date +%s.%N)" 'BEGIN{printf "%.1f", e-s}'; }

T0=$(mktemp "${TMPDIR:-/tmp}/chain-l0-XXXXXX.txt")
T1=$(mktemp "${TMPDIR:-/tmp}/chain-l1-XXXXXX.txt")
trap 'rm -f "$T0" "$T1"' EXIT
# Only the verdict line carries these fields. Reading every line let a page that
# happens to contain " status=..." (or a reflected query string) supply the
# value, and tail -1 then preferred that line over the verdict.
field() { sed -n "/^%%CHAIN%%/s/.* $2=\([^ ]*\).*/\1/p" "$1" | tail -1; }
body() { grep -v '^%%CHAIN%%' "$1"; }
cache_set() { python3 "$HERE/routecache.py" set "$DOMAIN" l1 "$1" 2>/dev/null || true; }

emit_ok()     { echo "%%CHAIN%% lane=$1 status=ok code=- chars=$2 elapsed_s=$(elapsed) path=$3 next=none"; exit 0; }
emit_hand()   { echo "%%CHAIN%% lane=$1 status=fail code=$2 chars=$3 elapsed_s=$(elapsed) path=$4 reason=$2 next=builtin-browser handoff_completed=false"; exit 3; }
emit_hard()   { echo "%%CHAIN%% lane=$1 status=fail code=$2 chars=$3 elapsed_s=$(elapsed) path=$4 reason=$2 next=none"; exit 1; }

# ---------------------------------------------------------------- 진입 분류
DOMAIN=$(python3 -c 'import sys; from urllib.parse import urlparse; print((urlparse(sys.argv[1]).hostname or "").lower())' "$URL")
PATHQ=$(python3 -c 'import sys; from urllib.parse import urlparse
u=urlparse(sys.argv[1]); print((u.path or "/").lower() + (("?" + u.query.lower()) if u.query else ""))' "$URL")

# 로그인벽 인계: 볼트에 이 도메인의 자격증명이 있으면 내장 브라우저로 넘기지 않고
# 이 하네스에서 로그인을 잇는다(exit 5, next=ultra-vault-login). 없으면 exit 4.
VAULT_ENTRY=""
if VAULT_MATCH=$(python3 "$HERE/vault-match.py" "$DOMAIN" 2>/dev/null) && [ -n "$VAULT_MATCH" ]; then
  VAULT_ENTRY="$VAULT_MATCH"
fi

# Skip list: only paths that exist to sign in or pay — a service root is never
# skipped, because the profile may still hold a live cookie session and L1 is
# the cheapest way to find out. Add host/path or */path entries in config.env
# (AUTH_SKIP_HOSTS) or per call (PU_AUTH_SKIP / UB_AUTH_SKIP).
# Format: host, host/path-prefix, or */path-prefix for any host; comma separated.
SKIP="${PU_AUTH_SKIP:-${UB_AUTH_SKIP:-${AUTH_SKIP_HOSTS:-*/login,*/signin,*/sign-in,*/order,*/orderform,*/checkout,*/payment}}}"
for e in ${SKIP//,/ }; do
  eh=${e%%/*}; ep=""
  case "$e" in */*) ep="/${e#*/}" ;; esac
  if [ "$eh" = "*" ]; then
    :                                     # any host
  else
    case "$DOMAIN" in
      "$eh"|*."$eh") ;;
      *) continue ;;
    esac
  fi
  if [ -z "$ep" ] || [ "${PATHQ#"$ep"}" != "$PATHQ" ]; then
    if [ -n "$VAULT_ENTRY" ]; then
      # 볼트에 자격증명이 있다: 프로필에 살아 있는 세션이면 L1이 그냥 통과할 수
      # 있으므로 레인을 건너뛰지 않는다. 그래도 F-AUTH면 emit_vault가 인계한다.
      echo "chain: 로그인·결제 흐름(${e}) — 볼트 자격증명($VAULT_ENTRY) 보유, L1 시도" >&2
    else
      echo "chain: 로그인·결제 흐름(${e}) — 레인 시도 없음, 내장 브라우저+vault로" >&2
      echo "%%CHAIN%% lane=none status=skip code=F-AUTH chars=0 elapsed_s=0 next=builtin-browser-vault handoff_completed=false"
      exit 4
    fi
  fi
done

# ---------------------------------------------------------------- inbox L1
run_l1() {
  local out="$1"
  "$HERE/run.sh" "$MODE" "$URL" > "$out" 2>/dev/null
}

# PU_AUTO_LOGIN=1 (alias UB_AUTO_LOGIN): instead of only pointing at
# next=ultra-vault-login, run bin/vault-login.mjs with the matching entry and
# re-judge L1 once. The caller still gets the same verdict line, with
# path=…>L1:vault-login when the retry happened.
AUTO_LOGIN="${PU_AUTO_LOGIN:-${UB_AUTO_LOGIN:-0}}"
AUTO_TRIED=0
vault_login_node() {
  if command -v node >/dev/null 2>&1; then command -v node; return 0; fi
  if command -v pu_node >/dev/null 2>&1 && pu_node >/dev/null 2>&1; then pu_node; return 0; fi
  printf '%s\n' "${PU_TOOLS:-$HERE/../.tools}/node/bin/node"
}
try_vault_login() { # $1 = entry -> 0 when the harness reports a session
  local entry="$1" node out
  node=$(vault_login_node) || return 1
  [ -x "$node" ] || return 1
  out=$(timeout "${PU_AUTO_LOGIN_TIMEOUT:-150}" "$node" "$HERE/vault-login.mjs" "$URL" "$entry" \
    --shot "${TMPDIR:-/tmp}/ultra-vault-login-shot.png" 2>/dev/null) || true
  case "$out" in
    *'"status":"logged_in"'*|*'"status":"already_signed_in"') return 0 ;;
    *) return 1 ;;
  esac
}

emit_vault() { # lane chars path
  local lane="$1" chars="$2" path="$3"
  if [ -n "$VAULT_ENTRY" ]; then
    if [ "$AUTO_LOGIN" = "1" ] && [ "$AUTO_TRIED" = "0" ]; then
      AUTO_TRIED=1
      echo "chain: F-AUTH — 볼트 자격증명($VAULT_ENTRY)으로 vault-login 시도" >&2
      if try_vault_login "$VAULT_ENTRY"; then
        cache_set ok
        run_l1 "$T1"
        judge_l1 "$T1" "${path}>L1:vault-login"
      fi
    fi
    echo "%%CHAIN%% lane=$lane status=skip code=F-AUTH chars=$chars elapsed_s=$(elapsed) path=$path next=ultra-vault-login vault=$VAULT_ENTRY handoff_completed=false"
    exit 5
  fi
  echo "%%CHAIN%% lane=$lane status=skip code=F-AUTH chars=$chars elapsed_s=$(elapsed) path=$path next=builtin-browser-vault handoff_completed=false"
  exit 4
}

judge_l1() { # file path -> emits and exits
  local f="$1" st code chars
  st=$(field "$f" status); code=$(field "$f" code); chars=$(field "$f" chars)
  [ -n "${chars:-}" ] || chars=0
  if [ "$st" = "ok" ]; then cache_set ok; body "$f"; emit_ok L1 "$chars" "$2"; fi
  case "$code" in
    F-AUTH) cache_set F-AUTH; emit_vault L1 "$chars" "$2" ;;
    F-BOT|F-IP|F-EMPTY|F-RATE) cache_set "$code"; emit_hand L1 "${code}" "$chars" "$2" ;;
    *) cache_set "${code:-F-NET}"; emit_hard L1 "${code:-F-NET}" "$chars" "$2" ;;
  esac
}

if [ "$MODE" = "open" ]; then
  run_l1 "$T1"
  judge_l1 "$T1" "L1:?"
fi

# ---------------------------------------------------------------- read: L0 → L1
"$HERE/fetch.sh" "$URL" > "$T0" 2>/dev/null
ST=$(field "$T0" status); CODE=$(field "$T0" code); CH=$(field "$T0" chars)
[ -n "${CH:-}" ] || CH=0
if [ "$ST" = "ok" ]; then
  body "$T0"; emit_ok L0 "$CH" "L0:ok"
fi
if [ "$CODE" = "F-AUTH" ] && [ -z "$VAULT_ENTRY" ]; then
  emit_vault L0 "$CH" "L0:F-AUTH"
fi
PATHREC="L0:${CODE:-F-NET}"

run_l1 "$T1"
ST=$(field "$T1" status); CODE1=$(field "$T1" code); CH1=$(field "$T1" chars)
[ -n "${CH1:-}" ] || CH1=0
if [ "$ST" = "ok" ]; then
  cache_set ok
  body "$T1"
  emit_ok L1 "$CH1" "${PATHREC}>L1:ok"
fi
case "$CODE1" in
  F-AUTH) cache_set F-AUTH; emit_vault L1 "$CH1" "${PATHREC}>L1:F-AUTH" ;;
  F-BOT|F-IP|F-EMPTY|F-RATE) cache_set "$CODE1"; emit_hand L1 "$CODE1" "$CH1" "${PATHREC}>L1:${CODE1}" ;;
  *) cache_set "${CODE1:-F-NET}"; emit_hard L1 "${CODE1:-F-NET}" "$CH1" "${PATHREC}>L1:${CODE1:-F-NET}" ;;
esac
