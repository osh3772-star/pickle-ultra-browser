#!/usr/bin/env bash
# run.sh — Pickle Ultra Browser (raw CDP, Node 22 built-ins only).
# What it replaces and what it does not: see README.md ("What this is / is not").
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/pu-config.sh"
# "May this request be sent again?" (P-09): a lost answer to a click must not
# become a second click. Pure functions, tested by tests/test-resend.sh.
. "$HERE/resend-policy.sh"
command -v node >/dev/null 2>&1 || \
  echo "run.sh: node not found — run pickle-bootstrap.sh first ($PU_TOOLS/node/bin)" >&2

usage() {
  cat <<'USAGE'
run.sh <cmd>
  open <url>                  페이지 열기: 접근성 스냅샷 + %%MARK%%(ref·selector) + 판정 줄
                              %%REFS%% refs=<n> [truncated=1 refs_cap=300] [[not_shown=<n>] [sel_dup=<n>] [sel_cut=<n>]] — 목록이 자기 자신에 대해 말한다: 잘렸는지, 화면에 없어 빠뜨렸는지, sel= 주소가 유일한지
                              %%MARK%% 줄은 잰 사실을 싣는다: tag= [href=[href_len=]] text="…" [type=] [value_len=] [checked=] [disabled=]
                              이름이 60자에서 잘렸으면 text_len= text_cut=1 (값 자체는 인쇄하지 않는다 — 길이만)
                              링크 주소가 300자에서 잘렸으면 href_len= — 그 주소를 그대로 열지 마라
  read <url>                  본문 읽기: 텍스트 + 판정 줄
  open|read ... -- <url>      '-' 로 시작하는 값은 -- 뒤에 둔다 (모르는 옵션·값 없는 옵션·빠진 인자·둘째 URL 은 exit 2, 브라우저 전)
  open|read ... --no-nav      다시 열지 않고 탭이 지금 들고 있는 문서로 답한다
  open <url> --diff --no-nav  이 문서·이 옵션의 직전 목록과 달라진 줄만 (목록은 내지 않는다)
                              판정 줄: diff=1 baseline=<0|1> [added=] [removed=] [changed=] [diff_truncated=]
  open|read ... --fail-http[=4xx|5xx|all]   사이트가 HTTP 오류(>=400)로 답한 문서를 성공으로 읽지 않는다
                              (404/410 → F-NOTFOUND, 그 밖 → F-SERVER, reason=status_<n>)
                              판정 줄: 사이트가 오류로 답했을 때만 http=<n>
  open|read ... --compact     스냅샷 접기: 자식 텍스트 하나를 부모 줄로 (`role: text`)
  open|read ... --depth N     N단계까지만 (깊은 줄은 버리고 몇 줄을 버렸는지 헤더에)
  click <url> <ref|css> [--force-click]   이동 후 클릭 (데몬 p.click: CDP Input.*), 2초 settle
                              누를 점이 대상의 것이 아니면 그렇게 말한다: 상자 없음·화면 밖 → not_visible=1 (F-SELECTOR),
                              다른 요소가 덮음 → F-OCCLUDED covering=<tag#id[role]> — --force-click 은 그 점을 그대로 누른다
  type <url> <ref|css> <txt>  일반 텍스트 입력 (p.type, 비밀번호 필드는 거부)
                              CSS로 해석되지 않는 셀렉터는 F-SELECTOR reason=invalid_selector (네트워크 실패가 아니다)
                              글자를 받지 않는 칸은 거부한다: not_editable=<tag>:<why> (F-SELECTOR)
                              value="…"(80단위) 뒤에 value_len= [value_cut=1] [typed_len=] [value_short=1]
  check <url> <ref|css> [--off] [--wait-ms N] [--force-click]   체크박스/라디오를 원하는 상태로 맞춘다 (기본 on)
                              덮인 상자는 F-OCCLUDED covering= (clicks=0) — --force-click 은 그 점을 그대로 누른다
                              지금 상태를 먼저 읽고, 다를 때만 한 번 누르고, 다시 읽어 말한다
                              판정 줄: check=<on|off|mixed> want= changed= clicks= was= kind= [nav=1]
                              라디오를 끄는 것은 거부(radio_cannot_uncheck) — 라디오는 형제를 골라야 풀린다
  scroll <url> [n]            n회 스크롤(기본 5), 지연 로딩 본문 확보
                              판정 줄이 실제로 움직인 것을 말한다: scrolls= moved= y= doc_h= vp_h=
                              [at_end=1](문서 끝) [fits=1](이 창에 스크롤할 것이 없음)
  shot <url> <out.png>        뷰포트 PNG 저장, 경로·바이트 수
  pdf <url> <out.pdf> [--paper a4|letter|a3] [--landscape] [--no-background] [--margin mm] [--scale n]
                              페이지를 PDF로 인쇄 (Page.printToPDF), 경로·바이트·쪽수
  extract <url> <css> [--limit N]   매칭 요소 [i, ref, sel, text, href] JSON (기본 200, 최대 2000)
                              판정 줄에 extract=<n> total=<전체> — 잘렸으면 truncated=1 limit=<n>, 값이 잘린 행은 cut=<n>
  batch <steps.txt>           원본 batch 드라이버(단계별 %%BATCH-STEP%%, 끝에 %%BATCH%%)
  batch-urls <url-file>       URL 목록 → steps.txt 생성 후 batch (URL마다 판정 줄)
  -f <script.js>              임의 JS (p.elements/click/type/press/snapshot/drainEvents)
  keep | resume               유휴 자동 종료 끄기 / 다시 켜기 (세션·쿠키 유지)
  status | warm | stop        데몬 상태 / 미리 기동 / 종료
  doctor                      환경 점검 (Node·Chromium·공유 라이브러리·권한) — 종료코드 0이면 정상
종료 코드: 0 정상 · 1 실행했지만 실패(판정 줄 status=fail, 또는 클라이언트가 못 돌아 판정 줄 없음) · 2 사용 오류 — 브라우저도 요청도 열지 않았다
              batch 는 자식(batch.sh)의 코드를 그대로 넘긴다(0/1/2). 인계 코드 3/4/5 는 chain.sh 것이다 (chain.sh --help)
%%CHAIN%% lane=L1 mode=<m> status=<ok|fail> code=<F-*> elapsed_s=<n> chars=<n> [url=..] [masked=<n>] next=<none|builtin-browser|builtin-browser-vault|ultra-vault-login>
프로필(쿠키·세션): <tree>/.state/profile  (PICKLE_ULTRA_PROFILE로 변경)
일회성 조회: PICKLE_ULTRA_EPHEMERAL=1 → 임시 프로필(/dev/shm 또는 /tmp), 종료 시 삭제
USAGE
}
# ---------------------------------------------------------------- help, by command (P-110/P-113, na9 25차, ported 2026-12-04)
# `run.sh --help` alone is the whole manual above, unchanged. A word after it answers
# about that one command instead of printing 41 lines: an agent checking a flag should
# not pay for the other seventeen commands, and `--help commands` is the cheapest
# way to check that a word is a command here before writing it into a plan.
#
# One rule reads the manual for all three answers (matching, printing, the list), so
# they cannot drift:
#   * a usage line is one that starts with exactly two spaces; a continuation starts
#     with more (it belongs to the line above it); column 0 is the title, the option
#     rules and the %%CHAIN%% sample, which belong to no command;
#   * the names of a line are its leading words, up to the first word that is an
#     argument (`<…`, `[…`), or an ellipsis, or an option (`--…`). A name may carry a
#     second one with `|` (`open|read`), which this manual writes both ways
#     (`keep | resume`), so `|` separates names wherever it appears.
pu_help_head() { # a usage line (without its two-space indent) → its command column
  # The column ends at the first run of two or more spaces: this manual puts the
  # description on the same line (`keep | resume               유휴 자동 종료 …`), so
  # without the cut the description's words would read as command names.
  printf '%s\n' "${1%%  *}"
}
pu_help_names_of() { # a usage line's column → the names it introduces, one per line
  local t
  for t in $(pu_help_head "$1"); do
    case "$t" in '<'*|'['*|'--'*|'...'|'…') return 0 ;; esac
    case "$t" in '|') continue ;; esac
    printf '%s\n' "$t" | tr '|' '\n'
  done
}
pu_help_names() { # every command the manual has a line for, in manual order, once each
  local line n seen=" "
  while IFS= read -r line; do
    case "$line" in
      '  '*) case "$line" in '   '*) continue ;; esac ;;
      *) continue ;;
    esac
    while IFS= read -r n; do
      case "$seen" in *" $n "*) continue ;; esac
      seen="$seen$n "
      printf '%s\n' "$n"
    done <<< "$(pu_help_names_of "${line#  }")"
  done <<< "$(usage)"
}
pu_help_section() { # $1 = a command name → the manual's lines for it (all of them); rc 1 when it has none
  local want="$1" line n printing=0 hit=0
  while IFS= read -r line; do
    case "$line" in
      '  '*) case "$line" in
               '   '*) [ $printing -eq 1 ] && printf '%s\n' "$line"; continue ;;
             esac
             printing=0
             for n in $(pu_help_names_of "${line#  }"); do
               if [ "$n" = "$want" ]; then printing=1; hit=$((hit + 1)); fi
             done
             [ $printing -eq 1 ] && printf '%s\n' "$line" ;;
      *) printing=0 ;;
    esac
  done <<< "$(usage)"
  [ $hit -gt 0 ]
}
pu_help() { # $1 = the word after --help; prints the answer, returns its rc (0 or 2)
  case "$1" in
    commands) pu_help_names; return 0 ;;
  esac
  pu_help_section "$1" && return 0
  # An unknown word is refused like an unknown option: the caller asked about
  # something this tree does not have, and the useful answer is the list.
  printf 'run.sh: --help: 그런 명령이 없다: %s\n' "$1" >&2
  printf '  명령 목록: %s\n' "$(pu_help_names | tr '\n' ' ')" >&2
  printf '  전체 설명: run.sh --help\n' >&2
  return 2
}
case "${1:-}" in
  "") usage; exit 0 ;;
  -h|--help|help)
    if [ $# -le 1 ]; then usage; exit 0; fi
    if [ $# -gt 2 ]; then
      printf 'run.sh: --help 는 한 낱말만 받는다 (받은 것: %s)\n' "$*" >&2
      printf '  예: run.sh --help open   ·   명령 목록: run.sh --help commands\n' >&2
      exit 2
    fi
    pu_help "${2:-}"
    exit $? ;;
  # (P-112, na9 25차 port, 2026-12-04) A dash-leading word that is not a command is
  # refused HERE, before the state directory is made or a browser starts. It used to
  # fall through to the inline-JS branch below and be eval'ed: measured
  # `run.sh --nope` → daemon boot, `ReferenceError: nope is not defined`,
  # `%%CHAIN%% mode=js status=fail code=F-NET`, rc=1. That is not what the option
  # rules in this manual promise ("exit 2, everything common"), and it spends a
  # browser on a typo. `-f` is the one dash word that is a command, and it keeps
  # its own `need_arg` check below.
  -f) ;;
  -*) echo "run.sh: 알 수 없는 옵션 '$1' — 사용법은 run.sh --help (--nope 같은 단어는 명령이 아니다)" >&2; exit 2 ;;
esac

export CHROME_PATH="${CHROME_PATH:-$HERE/chrome-wrapper.sh}"
if [ ! -x "$CHROME_PATH" ]; then
  echo "run.sh: CHROME_PATH 실행 불가: $CHROME_PATH" >&2; exit 1
fi
export PICKLE_ULTRA_HEADLESS="${PICKLE_ULTRA_HEADLESS:-1}"
PU_CHROME_BIN=$(pu_resolve_chrome 2>/dev/null || true)
PU_CHROME_FULL=$(pu_chrome_full_version "$PU_CHROME_BIN" 2>/dev/null || true)
PU_CHROME_MAJOR="${PU_CHROME_FULL%%.*}"
[ -n "$PU_CHROME_MAJOR" ] || PU_CHROME_MAJOR=159
[ -n "$PU_CHROME_FULL" ] || PU_CHROME_FULL=159.0.8154.6
PICKLE_ULTRA_TIMEOUT=60
STATE="$PICKLE_ULTRA_STATE_DIR"
mkdir -p "$STATE"

stop_watchdog() {
  local wf="$STATE/watchdog.pid" pid c
  [ -f "$wf" ] || return 0
  pid=$(cat "$wf" 2>/dev/null || true)
  if [ -n "${pid:-}" ]; then
    for c in $(cat "/proc/$pid/task/$pid/children" 2>/dev/null || true); do kill "$c" 2>/dev/null || true; done
    kill "$pid" 2>/dev/null || true
  fi
  rm -f "$wf"
}
arm_idle() {
  date +%s > "$STATE/last-used"
  stop_watchdog
  [ -f "$STATE/keep" ] && return 0
  IDLE_STOP_SEC="${IDLE_STOP_SEC:-600}" nohup "$HERE/idle-stop.sh" >/dev/null 2>&1 &
  echo $! > "$STATE/watchdog.pid"
  disown 2>/dev/null || true
}

case "${1:-}" in
  keep)   touch "$STATE/keep"; stop_watchdog; echo "idle auto-stop OFF (데몬 유지, 세션·쿠키 보존)"; exit 0 ;;
  doctor) shift; exec "$HERE/doctor.sh" "$@" ;;
  resume) rm -f "$STATE/keep"; arm_idle; echo "idle auto-stop ON (${IDLE_STOP_SEC:-600}s)"; exit 0 ;;
  stop)
    node "$HERE/cdp-client.mjs" --stop 2>/dev/null || true
    stop_watchdog
    rm -f "$STATE/last-used"
    # 데몬이 이미 죽었는데 소켓 파일만 남은 경우까지 정리한다 (리스너 없음 확인 후 삭제).
    sleep 1
    # The daemon gives Chrome up to 1.5s to flush its profile and itself up to
    # 4s to exit. Coming back before that leaves a half-dead daemon and a stale
    # socket that the next call can attach to (measured: the command after a
    # stop failed with F-NET until the old process was gone).
    dpid=$(cat "$STATE/cdp-daemon.pid" 2>/dev/null || true)
    if [ -n "${dpid:-}" ]; then
      for _ in $(seq 1 50); do
        [ -d "/proc/$dpid" ] || break
        sleep 0.1
      done
    fi
    if ! python3 -c 'import socket,sys
s=socket.socket(socket.AF_UNIX)
try:
    s.settimeout(1); s.connect(sys.argv[1]); sys.exit(0)
except Exception:
    sys.exit(1)' "$STATE/cdp-daemon.sock" 2>/dev/null; then
      rm -f "$STATE/cdp-daemon.sock" "$STATE/cdp-daemon.pid"
    fi
    # A daemon killed abruptly (sandbox shutdown, OOM) leaves Chromium's
    # SingletonLock in the profile, and the next launch then aborts with
    # "Failed to create a ProcessSingleton ... File exists" and every lane ends
    # F-NET. `stop` means "no browser here", so clear the lock with the daemon.
    for f in SingletonLock SingletonCookie SingletonSocket; do
      rm -f "${PICKLE_ULTRA_PROFILE:-$STATE/profile}/$f" 2>/dev/null || true
    done
    # A throwaway profile (PICKLE_ULTRA_EPHEMERAL=1) is the daemon's to remove,
    # and it does so on exit; this covers the case where it was killed without
    # getting there. The path is the daemon's own record, so nothing else is at
    # risk: it only ever names a directory the daemon created under /dev/shm,
    # /tmp or PICKLE_ULTRA_EPHEMERAL_ROOT.
    if [ -f "$STATE/ephemeral-profile" ]; then
      edir=$(head -1 "$STATE/ephemeral-profile" 2>/dev/null || true)
      case "$edir" in
        */pu-ephemeral-*) rm -rf "$edir" 2>/dev/null || true ;;
      esac
      rm -f "$STATE/ephemeral-profile" 2>/dev/null || true
    fi
    exit 0 ;;
  status) exec node "$HERE/cdp-client.mjs" --status ;;
  batch)  shift; exec "$HERE/batch.sh" "$@" ;;
  warm)
    arm_idle
    WARMJS=$(mktemp "$TMPDIR/warm-XXXXXX.js"); WARMERR=$(mktemp "$TMPDIR/warm-XXXXXX.txt")
    printf 'const t = await taskSpace("pu-main");\nconst p = await t.acquirePage("read");\nawait t.finish({keep: [p]});\nconsole.log("pu-warm");\n' > "$WARMJS"
    WRC=0
    timeout 30 node "$HERE/cdp-client.mjs" < "$WARMJS" 2> "$WARMERR" || WRC=$?
    if [ $WRC -ne 0 ] && grep -qiE 'daemon\.sock|ECONNREFUSED' "$WARMERR" 2>/dev/null; then
      sleep 1; WRC=0
      timeout 30 node "$HERE/cdp-client.mjs" < "$WARMJS" 2> "$WARMERR" || WRC=$?
    fi
    [ -s "$WARMERR" ] && cat "$WARMERR" >&2
    rm -f "$WARMJS" "$WARMERR"
    if [ $WRC -eq 0 ]; then echo "daemon warm"; else echo "warm failed rc=$WRC" >&2; exit 1; fi
    exit 0 ;;
esac

START=$(date +%s.%N)
elapsed() { awk -v s="$START" -v e="$(date +%s.%N)" 'BEGIN{printf "%.1f", e-s}'; }
result_line() { # mode status code chars next [extra]
  # P-87 (na9 39차, ported 2026-12-03): the tail's URL fields go through the one
  # masking rule (bin/url-mask.mjs, via pu_url_fields) before they reach the line.
  # One place, so a field added later cannot quietly print a site's `?token=`.
  local __tail="${6:-}"
  if [ -n "$__tail" ]; then __tail=$(pu_url_fields "$__tail"); fi
  echo "%%CHAIN%% lane=L1 mode=${1} status=${2} code=${3} elapsed_s=$(elapsed) chars=${4}${__tail:+ ${__tail}} next=${5}$(snap_extra_note)$(outcome_note)"
}
# Where the tab ended up (P-27): the verdict's url= is the landing document, so
# a caller that asked for example.com/checkout and got login.other.example reads
# it as the page it asked for. Hostnames only; same host is never reported.
landed_fields() { # requested-url landing-url [skip]
  [ "${3:-0}" = "1" ] && return 0
  [ -n "${2:-}" ] || return 0
  local l
  l=$(pu_landed_fields "$1" "$2") || return 0
  if [ -n "$l" ]; then
    echo "run.sh: 다른 호스트로 착지했다 — 요청 $(pu_url_host "$1") → 착지 $(pu_url_host "$2") (본문은 착지한 쪽의 것이다)" >&2
    printf '%s' "$l"
  fi
  return 0
}
next_for_code() {
  case "$1" in
    F-AUTH) echo builtin-browser-vault ;;
    F-BOT|F-IP|F-EMPTY|F-RATE) echo builtin-browser ;;
    *) echo none ;;
  esac
}
jget() { python3 -c 'import json,sys
try: d=json.load(open(sys.argv[1]))
except Exception: d={}
v=d.get(sys.argv[2],"")
print("" if v is None else v)' "$1" "$2"; }
jstr() { python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"; }
# What the page held after `type`, and how much of it we printed (P-48,
# 2026-11-30). The page measured it (bin/value-facts.mjs); this only prints, so a
# value longer than 80 units, or a page that clamped it, says so.
type_value_fields() { # $1 = META file
  local len cut typed short out=""
  [ -f "${1:-}" ] || { printf "%s" ""; return 0; }
  len=$(jget "$1" valueLen); cut=$(jget "$1" valueCut)
  typed=$(jget "$1" typedLen); short=$(jget "$1" valueShort)
  [ -n "$len" ] && out="$out value_len=$len"
  [ -n "$cut" ] && out="$out value_cut=1"
  [ -n "$typed" ] && out="$out typed_len=$typed"
  [ -n "$short" ] && out="$out value_short=1"
  printf "%s" "$out"
}

run_client() {
  # $2 is the resend class: readonly (default) or mutating. A read may be sent
  # again after a lost answer; a click/type/press may not — the page would see
  # it twice (two orders, two messages, two submissions). See resend-policy.sh.
  local infile="$1" mode="${2:-readonly}" errf rc=0 dec
  errf=$(mktemp "$TMPDIR/err-XXXXXX.txt")
  CLIENT_ERR=""; OUTCOME_UNKNOWN=""; RESENDED=""
  timeout $PICKLE_ULTRA_TIMEOUT node "$HERE/cdp-client.mjs" < "$infile" 2> "$errf" || rc=$?
  dec=$(pu_resend_decision "$mode" "$rc" "$(cat "$errf" 2>/dev/null || true)")
  case "$dec" in
    retry:*)
      RESENDED=1
      echo "run.sh: 데몬 연결 끊김 ($dec, mode=$mode) — 한 번 다시 보낸다" >&2
      sleep 1; rc=0
      timeout $PICKLE_ULTRA_TIMEOUT node "$HERE/cdp-client.mjs" < "$infile" 2> "$errf" || rc=$?
      dec=$(pu_resend_decision "$mode" "$rc" "$(cat "$errf" 2>/dev/null || true)")
      [ "$dec" = "no-retry:outcome_unknown" ] && OUTCOME_UNKNOWN=1
      ;;
    no-retry:outcome_unknown) OUTCOME_UNKNOWN=1 ;;
  esac
  [ -s "$errf" ] && { CLIENT_ERR="$(tail -c 4000 "$errf")"; cat "$errf" >&2; }
  rm -f "$errf"
  return $rc
}
# The request may have run and its answer was lost (P-09): the verdict line
# says so with outcome_unknown=1 instead of claiming either way, and the command
# is NOT re-sent.
outcome_note() {
  [ -n "${OUTCOME_UNKNOWN:-}" ] && printf ' outcome_unknown=1'
  return 0
}
resent_note() {
  [ -n "${RESENDED:-}" ] && printf ' resent=1'
  return 0
}
# What snapshot compaction did (P-08), for the verdict line: `compact=1
# folded=12 depth=2 depth_limited=1 dropped=37`. The counts ride here rather
# than in the body because the body is what the caller reads as the page.
snap_extra_note() {
  [ -n "${RAW:-}" ] && [ -s "${RAW:-}" ] || return 0
  local line
  line=$(grep -m1 '^snap: ' "$RAW" 2>/dev/null || true)
  [ -n "$line" ] && printf ' %s' "${line#snap: }"
  return 0
}

# User-agent strings follow the host. A macOS or arm64 install used to announce
# itself as Linux x86_64, which is the first thing a site fingerprints (and it
# made a Mac look like a headless Linux box on every request).
UA_HOST_OS="$(uname -s 2>/dev/null || echo Linux)"
UA_HOST_ARCH="$(uname -m 2>/dev/null || echo x86_64)"
case "$UA_HOST_OS" in
  Darwin)
    UA_PLATFORM="macOS"
    UA_PLATFORM_VERSION="$(sw_vers -productVersion 2>/dev/null || echo '')"
    UA_OS_TOKEN="Macintosh; Intel Mac OS X 10_15_7"   # what Chrome itself sends on macOS, Intel or ARM
    ;;
  *)
    UA_PLATFORM="Linux"
    UA_PLATFORM_VERSION=""
    case "$UA_HOST_ARCH" in
      aarch64|arm64) UA_OS_TOKEN="X11; Linux aarch64" ;;
      *)             UA_OS_TOKEN="X11; Linux x86_64" ;;
    esac
    ;;
esac
case "$UA_HOST_ARCH" in
  aarch64|arm64) UA_ARCH="arm" ;;
  *)             UA_ARCH="x86" ;;
esac

UAJS=$(cat <<JSEOF
  try { await p.cdp('Emulation.setUserAgentOverride', {
    userAgent: 'Mozilla/5.0 (${UA_OS_TOKEN}) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${PU_CHROME_MAJOR}.0.0.0 Safari/537.36',
    acceptLanguage: 'ko-KR,ko,en-US,en',
    platform: '${UA_PLATFORM}',
    userAgentMetadata: {
      brands: [{brand: 'Google Chrome', version: '${PU_CHROME_MAJOR}'}, {brand: 'Chromium', version: '${PU_CHROME_MAJOR}'}, {brand: 'Not A(Brand', version: '8'}],
      fullVersionList: [{brand: 'Google Chrome', version: '${PU_CHROME_FULL}'}, {brand: 'Chromium', version: '${PU_CHROME_FULL}'}, {brand: 'Not A(Brand', version: '8.0.0.0'}],
      fullVersion: '${PU_CHROME_FULL}',
      platform: '${UA_PLATFORM}', platformVersion: '${UA_PLATFORM_VERSION}', architecture: '${UA_ARCH}', model: '', mobile: false, bitness: '64', wow64: false
    }
  }); } catch (e) { /* 래퍼 플래그·프로필 기본값이 남는다 */ }
JSEOF
)
navjs() { # url-json settle-ms
  cat <<JSEOF
  try { await p.goto(${1}); } catch (e) { /* committed — 계속 */ }
  {
    const dl = Date.now() + ${2};
    let prev = -1, same = 0;
    while (Date.now() < dl) {
      let n = 0;
      try { n = await p.evaluate(() => (document.body ? (document.body.innerText || '').trim().length : 0)); } catch (e) {}
      if (n >= 1500) break;
      if (n >= 200 && n === prev) { if (++same >= 3) break; } else same = 0;
      prev = n;
      await new Promise(r => setTimeout(r, 150));
    }
  }
JSEOF
}
# CSS 경로 생성기 (페이지 안에서 실행). data-pu-id 가 있으면 ref로도 가리킬 수 있다.
# __csspi(el) -> { path, id, cut } (P-58, na9 17차): sel= 는 caller가 click/type/
# extract 에 그대로 붙여넣는 주소라, 걷기가 자기 자신에 대해 두 가지를 말한다.
#   id   id에 걸었으면 그 id ('' 이면 체인으로 만들었다)
#   cut  6단계 상한에서 멈추었는데 아직 부모가 있었다 — 그 경로는 어디에도
#        고정되지 않아 문서 다른 곳에도 맞을 수 있다
CSSPATHFN=$(cat <<'JSEOF'
const __csspi = (el) => {
  const parts = []; let cur = el, depth = 0;
  while (cur && cur.nodeType === 1 && depth < 6) {
    if (cur.id) {
      const head = '#' + CSS.escape(cur.id);
      return { path: parts.length ? head + ' > ' + parts.join(' > ') : head, id: String(cur.id), cut: false };
    }
    let sel = cur.tagName.toLowerCase();
    const cls = (typeof cur.className === 'string' ? cur.className : '').trim().split(/\\s+/).filter(Boolean).slice(0, 2);
    if (cls.length) sel += '.' + cls.map(c => CSS.escape(c)).join('.');
    const par = cur.parentElement;
    if (par) {
      const same = Array.from(par.children).filter(c => c.tagName === cur.tagName);
      if (same.length > 1) sel += ':nth-of-type(' + (same.indexOf(cur) + 1) + ')';
    }
    parts.unshift(sel); cur = cur.parentElement; depth++;
  }
  const cut = !!(cur && cur.nodeType === 1 && depth >= 6);
  return { path: parts.join(' > '), id: '', cut };
};
const __cssp = (el) => __csspi(el).path;
JSEOF
)
# 페이지 사실 수집기(L1 판정 입력). bin/detect-page.py가 이 JSON으로 판정한다.
# DOM을 실제로 읽으므로 동적으로 만들어진 비밀번호 입력란도 잡히고, 속성 표기
# (`type="password"`, `TYPE = 'PASSWORD'` …)에 좌우되지 않는다.
# 값(value)은 절대 담지 않는다 — 비밀번호가 결과 파일에 남지 않게 하기 위해서다.
DOMFACTSJS=$(cat <<'JSEOF'
const __pu_facts = () => {
  const vis = (el) => {
    try {
      if (el.closest('[hidden],[aria-hidden="true"],template')) return false;
      const s = getComputedStyle(el);
      if (s.display === 'none' || s.visibility === 'hidden' || s.visibility === 'collapse') return false;
      if (parseFloat(s.opacity || '1') === 0) return false;
      const r = el.getBoundingClientRect();
      if (r.width === 0 && r.height === 0) return false;
      return true;
    } catch (e) { return false; }
  };
  const txt = document.body ? (document.body.innerText || '') : '';
  // The document's own HTTP status (P-61): Chrome 109+ exposes it on the
  // navigation entry. The engine needs it to tell a 429 rate limit from a 403
  // block, and the line has to say it when the site answered with an error
  // page that otherwise reads as content.
  let http = 0;
  try {
    const nav = performance.getEntriesByType('navigation')[0];
    http = (nav && nav.responseStatus) ? nav.responseStatus : 0;
  } catch (e) { http = 0; }
  const pws = [];
  for (const el of document.querySelectorAll('input')) {
    const t = String(el.type || '').toLowerCase();
    const ac = String(el.getAttribute('autocomplete') || '').toLowerCase();
    if (t !== 'password' && ac !== 'current-password' && ac !== 'new-password') continue;
    pws.push({ visible: vis(el), inForm: !!el.form, type: t, autocomplete: ac,
      name: String(el.getAttribute('name') || el.id || '').slice(0, 40), disabled: !!el.disabled });
  }
  const html = (document.documentElement ? document.documentElement.outerHTML : '').slice(0, 400000).toLowerCase();
  const MARKERS = ['challenge-platform', 'cf_chl_opt', 'cf-chl-', 'cf-browser-verification',
    'cf-turnstile', 'challenges.cloudflare.com', '_cf_chl_', 'hcaptcha.com', 'h-captcha',
    'g-recaptcha', 'recaptcha/api.js', 'px-captcha', 'perimeterx', 'datadome',
    'captcha-delivery', '_incapsula_resource', 'sgcaptcha',
    'cf-error-details', 'cf-error-code', 'error code: 1020', 'error code: 1015',
    'cloudflare ray id', 'cf-wrapper'];
  const markers = MARKERS.filter((m) => html.indexOf(m) >= 0);
  return { url: location.href, title: document.title, text: txt.slice(0, 20000),
    textChars: txt.trim().length, http, links: document.querySelectorAll('body a[href]').length,
    forms: document.forms.length, blocks: document.querySelectorAll('p,h2,h3,h4,li,article,section,td').length,
    passwords: pws, markers };
};
JSEOF
)
# PUB-203: "-" means "the engine looked and found nothing". It must not also
# mean "the engine did not run". An empty answer, unparsable JSON, a missing
# `code` field or a code outside the documented set is F-DETECT (engine
# failure), so a broken detector can never be reported as a normal page.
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
SETTLE_MS=${PU_SETTLE_MS:-4000}
[ "${PU_SETTLE:-}" = "0" ] && SETTLE_MS=0

# An option a command does not take is REFUSED, not swallowed (P-69 port, na9
# 19차 2026-12-02). Before this guard `read <url> --leann` read the page with the
# filter off and said nothing — the caller thought it had a filtered answer —
# and `read --leann <url>` made `--leann` the URL. The refusal happens before a
# browser, a state directory or a socket, the same place --depth's integer check
# refuses.
opt_refuse() { # lane, arg, [받는 옵션 안내]
  local lane="$1" arg="$2" hint="${3:-}"
  echo "run.sh: ${lane}: 알 수 없는 옵션 ${arg}${hint:+ — 이 명령이 받는 옵션은 ${hint} 뿐이다}. '-' 로 시작하는 값은 -- 뒤에 두라" >&2
  exit 2
}
# Nothing beyond the lane's own positionals: an extra argument was silently
# dropped before this guard, and a stray flag read as "the command ran".
refuse_extra() { # lane, args...
  local lane="$1"; shift
  if [ $# -eq 0 ]; then return 0; fi
  case "${1:-}" in
    -*) opt_refuse "$lane" "$1" ;;
  esac
  echo "run.sh: ${lane}: 인자가 너무 많다 — 이 명령이 받는 것보다 많이 줬다 (usage: run.sh --help)" >&2
  exit 2
}
# The option shape's other half (P-74 port, na9 20차 2026-12-02). A value option
# with nothing after it used to end the command inside `shift 2`: under `set -e`
# that is exit 1 with no output at all (`read <url> --depth` measured: rc=1,
# empty stderr), and 1 is the code this tree's page failures use — so a typo read
# as a site that refused. A required positional had the same shape from the other
# side: `${1:?usage: …}` printed the shell's `line 743: 1: usage: …` and exited 1.
# Both are argument errors: exit 2, one sentence naming what is missing, and
# before a browser, a socket or the daemon (the same rule opt_refuse follows).
opt_value() { # lane, option, how many arguments are left (the option counts)
  [ "${3:-0}" -ge 2 ] && return 0
  echo "run.sh: ${1}: ${2} 에 값이 필요하다 (예: ${2} <값>)" >&2
  exit 2
}
need_arg() { # lane, what is missing, usage line, the value
  [ -n "${4:-}" ] && return 0
  printf 'run.sh: %s: %s 누락 (usage: %s)\n' "$1" "$2" "$3" >&2
  exit 2
}

# ---------------------------------------------------------------- read / open
if [ "${1:-}" = "open" ] || [ "${1:-}" = "read" ]; then
  MODE=$1; shift
  # --compact / --depth N (P-08): the snapshot's own size controls, accepted
  # before or after the URL. Opt-in, because the historical line format is what
  # snaptrim and every caller's before/after diff were written against.
  SNAP_COMPACT=0; SNAP_DEPTH=""; NONAV=0; DIFF=0; FAILHTTP=off; ARGS=()
  while [ $# -gt 0 ]; do
    case "${1:-}" in
      --compact) SNAP_COMPACT=1; shift ;;
      --depth) opt_value "$MODE" "$1" $#; SNAP_DEPTH=${2:-}; shift 2 ;;
      --depth=*) SNAP_DEPTH=${1#--depth=}; shift ;;
      # --no-nav (P-63 port, 18차): report the document the tab already shows
      # instead of loading the URL again. A workflow's next question (did the
      # click change anything?) is about the page as it stands; re-navigating
      # would answer about a fresh page.
      --no-nav) NONAV=1; shift ;;
      # --diff (P-63): the lines that changed since the previous listing of THIS
      # document with THESE options, instead of the whole tree. The daemon has
      # rendered that diff since 2026-11-27 (`p.snapshot({diff:true})`), but only
      # `-f` could ask for it — so confirming an action from the CLI cost the
      # whole listing. open only, and only with --no-nav: a diff of a fresh load
      # compares two documents and would say "everything changed" about a page
      # load (refused below, before a browser or a state directory is touched).
      --diff) DIFF=1; shift ;;
      --diff=*) echo "run.sh: --diff 는 값을 받지 않는다 ($1)" >&2; exit 2 ;;
      # --fail-http[=4xx|5xx|all] (P-61): the site's own error answer (an HTTP
      # status >= 400 on the document) ends this command as a failure instead of
      # being read as the page's content. Off by default: a 404 page can be the
      # thing a caller wanted to see, and its body is the answer then.
      --fail-http) FAILHTTP=all; shift ;;
      --fail-http=*) FAILHTTP=${1#--fail-http=}; shift ;;
      # `--`: everything after it is a positional value, even when it begins
      # with a dash.
      --) shift; while [ $# -gt 0 ]; do ARGS+=("${1:-}"); shift; done ;;
      # An unknown option is refused here, before the URL is read: a flag this
      # lane does not know must not become the URL (it did: goto("--leann")).
      -*) opt_refuse "$MODE" "$1" '--compact --depth N --no-nav --diff --fail-http' ;;
      *) ARGS+=("${1:-}"); shift ;;
    esac
  done
  if [ ${#ARGS[@]} -gt 0 ]; then set -- "${ARGS[@]}"; else set -- ; fi
  if [ $# -gt 1 ]; then
    echo "run.sh: ${MODE}: 인자가 너무 많다 (URL 하나만) — usage: run.sh ${MODE} [옵션] <url>" >&2
    exit 2
  fi
  need_arg "$MODE" 'URL' 'run.sh open|read [옵션] <url>' "${1:-}"; URL=$1
  if [ "$DIFF" = 1 ]; then
    # Both refusals happen before a browser, a state directory or a request: an
    # argument error must not leave a daemon behind (the same rule --fail-http
    # follows below).
    if [ "$MODE" = "read" ]; then
      echo "run.sh: read 는 본문 텍스트를 돌려준다 — 변경분은 트리에서만 뜻이 있다. 변경은 open <url> --diff --no-nav 로 보고, 본문은 read --no-nav 로 읽어라" >&2
      exit 2
    fi
    if [ "$NONAV" != 1 ]; then
      echo "run.sh: --diff 는 탭이 지금 들고 있는 문서를 견준다 — --no-nav 와 함께 써라 (새로 열면 문서가 달라 늘 '전부 변경'이 된다)" >&2
      exit 2
    fi
  fi
  # A mode this lane does not know is refused before any browser work (exit 2,
  # the same place and the same code as --depth's integer check).
  pu_http_mode_ok "${FAILHTTP:-off}" || {
    echo "run.sh: --fail-http 는 off|all|4xx|5xx 중 하나다: ${FAILHTTP}" >&2; exit 2; }
  # Snapshot options, as the inside of `p.snapshot({...})`. Empty when neither
  # flag is given, so the historical call is exactly what a caller who passes
  # nothing gets.
  SNAP_ARGS=""
  [ "$SNAP_COMPACT" = "1" ] && SNAP_ARGS="${SNAP_ARGS}compact: true, "
  # --diff rides on the same snapshot call: the daemon keeps the baseline for
  # this scope+option key and answers with the change.
  [ "$DIFF" = "1" ] && SNAP_ARGS="${SNAP_ARGS}diff: true, "
  if [ -n "$SNAP_DEPTH" ]; then
    case "$SNAP_DEPTH" in
      ''|*[!0-9]*) echo "run.sh: --depth 는 0 이상의 정수다: $SNAP_DEPTH" >&2; exit 2 ;;
    esac
    SNAP_ARGS="${SNAP_ARGS}depth: $SNAP_DEPTH, "
  fi
  arm_idle
  URLJSON=$(jstr "$URL")
  TMPJS=$(mktemp "$TMPDIR/pu-XXXXXX.js")
  RAW=$(mktemp "$TMPDIR/pu-raw-XXXXXX.txt")
  OUT=$(mktemp "$TMPDIR/pu-out-XXXXXX.txt")
  PROBE=$(mktemp "$TMPDIR/pu-probe-XXXXXX.json")
  trap 'rm -f "$TMPJS" "$RAW" "$OUT" "$PROBE"' EXIT
  # A read normally loads the URL. --no-nav asks about the document the tab
  # already holds; nothing is asked to move, so there is nothing to settle.
  if [ "$NONAV" = 1 ]; then
    READNAVJS=""
  else
    READNAVJS=$(navjs "$URLJSON" "$SETTLE_MS")
  fi
  # --diff prints the change, not a listing: %%MARK%% costs a second pass over
  # every element and its refs belong to a listing the caller did not ask for.
  if [ "$MODE" = "open" ] && [ "${PU_MARKS:-1}" != "0" ] && [ "$DIFF" != 1 ]; then
    MARKJS=$(cat <<JSEOF
  try {
$CSSPATHFN
    const __el = await p.elements();
    const __res = await p.evaluate(() => {
$CSSPATHFN
      const o = {};
      const idUse = {};
      // ids are unique per document in valid HTML; a page that reuses one makes
      // every sel= built from it ambiguous. Counted once from the document.
      document.querySelectorAll('[id]').forEach(e => { const k = e.id; if (k) idUse[k] = (idUse[k] || 0) + 1; });
      const rows = [];
      document.querySelectorAll('[data-pu-id]').forEach(e => {
        const info = __csspi(e);
        o[e.getAttribute('data-pu-id')] = info.path;
        rows.push({ id: info.id, cut: info.cut });
      });
      return { paths: o, rows, idUse };
    });
    const __paths = __res.paths;
    // The listing's own count, and whether it stopped at the cap (P-46,
    // 2026-11-30): the fields are bin/refs-line.mjs (one rule, and the cases run
    // it). A listing that was CUT says so ('truncated=1 refs_cap=300'), because
    // 'refs=300' otherwise reads as "this page has 300 elements".
    // P-58 (na9 17차, 2026-12-01): the same module owns the two facts about
    // sel= (sel_dup= an id used twice, sel_cut= a path stopped at the depth cap)
    // and the not_shown= the listing counted, so the line and the sentence
    // cannot disagree.
    const __rl = await import($(jstr "file://$HERE/refs-line.mjs"));
    const __sel = __rl.selCounts(__res.rows, __res.idUse);
    __el.selDup = __sel.selDup; __el.selCut = __sel.selCut;
    console.log('%%REFS%% ' + __rl.refsFields(__el));
    // P-49 (2026-11-30): the name's width and the facts measured about the same
    // element are bin/mark-line.mjs (one rule, and the cases run it). A name that
    // was cut says 'text_len=… text_cut=1', and 'type='/'value_len='/'checked='/
    // 'disabled=' come from the listing instead of being measured and dropped.
    // A field's VALUE is never printed — only whether it holds one and how long.
    // P-52 (na9 16차, 2026-12-01): 'href=' moved into the module for the same
    // reason — a link target cut at 300 says 'href_len=' instead of passing a
    // prefix off as the whole address.
    const __ml = await import($(jstr "file://$HERE/mark-line.mjs"));
    for (const it of (__el.elements || [])) {
      const __prefix = '%%MARK%% ref=' + it.id + ' sel=' + (__paths[it.id] || '') + ' tag=' + it.kind;
      console.log(__ml.markLine(it, __prefix));
    }
    if ((__el.elements || []).length) { const __mn = __ml.markNote(__el.elements); if (__mn) console.error(__mn); }
  } catch (e) { console.warn('marks failed: ' + e.message); }
JSEOF
)
  else
    MARKJS=''
  fi
  run_attempt() { # snapcall trimmode -> $OUT
    local snapcall="$1" trim="$2" rc=0
    cat > "$TMPJS" <<EOF
const __fs0 = await import('node:fs');
let t = null;
let __page = null;
try {
  t = await taskSpace("pu-main");
  const p = __page = await t.acquirePage("read");   // warm tab reuse — see cdp-daemon acquirePage()
$UAJS
$READNAVJS
$DOMFACTSJS
  try { __fs0.writeFileSync($(jstr "$PROBE"), JSON.stringify(await p.evaluate(__pu_facts))); } catch (e) {}
  console.log($snapcall);
$MARKJS
} finally {
  if (t) { try { await t.finish({keep: [__page]}); } catch (e) {} }
}
EOF
    run_client "$TMPJS" readonly > "$RAW" || rc=$?
    if [ $rc -eq 0 ]; then
      python3 "$HERE/snaptrim.py" "$trim" < "$RAW" > "$OUT" || cp "$RAW" "$OUT"
    fi
    return $rc
  }

  VIA=-
  SHORT_RATE=0
  # The snapshot call with the caller's compaction flags spliced in; with no
  # flags the expression is byte-for-byte the historical one.
  snap_expr() { if [ -n "$SNAP_ARGS" ] || [ -n "$1" ]; then printf 'await p.snapshot({%s%s})' "$SNAP_ARGS" "$1"; else printf 'await p.snapshot()'; fi; }
  if [ "$MODE" = "read" ]; then
    RC=0; run_attempt "$(snap_expr 'scope: "full_page", ')" text || RC=$?
    VIA=full
    CHARS=0; [ $RC -eq 0 ] && CHARS=$(wc -m < "$OUT")
    # A throttle page ("Sorry, we're not able to serve your requests this
    # quickly.") is short, served with 200 and has a real DOM, so it is not an
    # empty page. Judging it here keeps the viewport retry from spending a
    # second request on a site that just asked us to slow down (na9 A4).
    if [ $RC -eq 0 ] && [ "$CHARS" -lt 100 ] && [ -s "$PROBE" ]; then
      RATE_CHECK=$( { python3 "$ENGINE" --mode l1 --dom "$PROBE" || true; } | code_of )
      [ "$RATE_CHECK" = "F-RATE" ] && SHORT_RATE=1
    fi
    if [ "$SHORT_RATE" = 0 ] && { [ $RC -ne 0 ] || [ "$CHARS" -lt 100 ]; }; then
      RC2=0; run_attempt "$(snap_expr '')" text || RC2=$?
      CHARS2=0; [ $RC2 -eq 0 ] && CHARS2=$(wc -m < "$OUT")
      if [ $RC2 -eq 0 ] && [ "$CHARS2" -ge "$CHARS" ]; then RC=$RC2; CHARS=$CHARS2; VIA=viewport; fi
    fi
  else
    RC=0; run_attempt "$(snap_expr '')" trim || RC=$?
    CHARS=0; [ $RC -eq 0 ] && CHARS=$(wc -m < "$OUT")
  fi

  if [ $RC -ne 0 ]; then
    if [ $RC -eq 124 ]; then CODE=F-TIMEOUT; else CODE=F-NET; fi
    head -30 "$RAW" >&2
    result_line "$MODE" fail "$CODE" 0 none
    exit 1
  fi
  # 대상에 닿지 못하면 Chrome은 자체 오류 페이지를 띄운다. 그 텍스트를 본문으로
  # 돌려주면 "성공했지만 내용이 이상한" 결과가 되므로(실측: 닫힌 포트에서
  # 167자짜리 오류 페이지를 status=ok로 보고) 여기서 F-NET으로 끊는다.
  if [ -s "$PROBE" ]; then
    FINALURL=$(python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get("url") or "")
except Exception: print("")' "$PROBE")
    # P-181 (na9 99차, ported 2026-12-10): the page's address is ONE token on the line
    # — a space in it used to end `url=` and hand the rest to the reader as a nameless
    # token the masker never saw. An address without whitespace is byte-identical.
    FINALURLT=$(pu_url_token "$FINALURL")
    case "$FINALURL" in
      chrome-error:*) [ "${PU_DEBUG:-}" = 1 ] && cat "$OUT" >&2
        result_line "$MODE" fail F-NET 0 none "url=$FINALURLT"; exit 1 ;;
    esac
  fi

  # L1 판정은 DOM 사실(동적 입력란·실제 표시 여부 포함)로 한다. 사실 수집이
  # 실패했을 때만 스냅샷 텍스트 판정으로 물러난다.
  if [ -s "$PROBE" ]; then
    ENGINE_JSON=$( { python3 "$ENGINE" --mode l1 --dom "$PROBE" || true; } )
  else
    ENGINE_JSON=$( { python3 "$ENGINE" --mode text --text-file "$OUT" || true; } )
  fi
  CODE=$(printf '%s\n' "$ENGINE_JSON" | code_of)
  REASON=$(printf '%s\n' "$ENGINE_JSON" | python3 -c 'import json,sys
raw = sys.stdin.read().strip()
try: print(json.loads(raw).get("reason") or "")
except Exception: print("")')
  [ "$CODE" = "F-EMPTY" ] && CODE=-
  # P-61 (na9 18차): the document's own HTTP status. The lane measured it all
  # along (the probe's `http`) and used it only to pick a code, so a 404/500 page
  # with real text came back as `status=ok` with that text as the body. The rule
  # is in bin/pu-config.sh (pu_http_*); here it only rides on the line, and costs
  # nothing when the site answered 2xx/3xx (line unchanged).
  HTTPF=$(pu_http_fields "$PROBE")
  HTTPST=0
  case "$HTTPF" in ' http='*) HTTPST=${HTTPF# http=} ;; esac
  case "${HTTPST:-0}" in ''|*[!0-9]*) HTTPST=0 ;; esac
  HTTPIN="${HTTPF# }"      # the same fields without the separator space result_line adds
  HTTPWHY=""
  if [ "$HTTPST" -ge 400 ] && [ "${HTTP_NOTED:-0}" != 1 ]; then
    HTTP_NOTED=1
    echo "run.sh: 이 문서는 HTTP ${HTTPST}로 답했다 — 서버가 준 오류 페이지의 본문이다 (사이트의 정상 페이지가 아니다)" >&2
  fi
  # --fail-http: the caller asked for the site's error answer to end the run.
  # Only a page that would otherwise read as content is changed; a more specific
  # verdict (F-IP on 403, F-RATE on 429) keeps its code.
  if [ "$CODE" = "-" ] && pu_http_fails "$HTTPST" "${FAILHTTP:-off}"; then
    CODE=$(pu_http_code "$HTTPST")
    REASON="status_${HTTPST}"
    HTTPWHY=" reason=status_${HTTPST}"
  fi
  if [ "$CODE" != "-" ]; then
    [ "${PU_DEBUG:-}" = "1" ] && cat "$OUT" >&2
    if [ "$CODE" = "F-RATE" ]; then
      # The site named a window: remember it (pacing only, never routing) and
      # report the reason and the header instead of a bare code.
      RA_MS=$(python3 "$HERE/ratewin.py" suggest "$URL" 2>/dev/null | sed -n 's/.*window_ms=\([0-9]*\).*/\1/p' | head -1)
      [ -n "${RA_MS:-}" ] || RA_MS=${PU_RATE_WINDOW_MS:-15000}
      python3 "$HERE/ratewin.py" note "$URL" --ms "$RA_MS" --why "${REASON:-unknown}" >/dev/null 2>&1 || true
      result_line "$MODE" fail "$CODE" "$CHARS" builtin-browser "rate=1 tries=1 rate_window=1 window_ms=$RA_MS reason=\"${REASON:-unknown}\"$HTTPF"
      exit 1
    fi
    result_line "$MODE" fail "$CODE" "$CHARS" "$(next_for_code "$CODE")" "$HTTPIN$HTTPWHY"; exit 1
  fi
  if [ "$MODE" = "read" ] && [ "$CHARS" -lt 100 ]; then
    [ "${PU_DEBUG:-}" = "1" ] && cat "$OUT" >&2
    result_line "$MODE" fail F-EMPTY "$CHARS" builtin-browser "$HTTPIN"; exit 1
  fi
  cat "$OUT"
  printf '\n'
  # The listing's own count, and whether it stopped at the cap (P-46). A list
  # that was cut is said on the verdict line and on stderr: the snapshot body is
  # the caller's data path and nobody reads it for metadata. P-58 (na9 17차)
  # adds the listing's other confessions — what it left out and which sel=
  # addresses it cannot promise are unique — and the sentence comes from the
  # same module as the fields, so the two cannot drift.
  REFSLINE=$(grep -m1 '^%%REFS%%' "$RAW" 2>/dev/null | sed 's/^%%REFS%% //' || true)
  case "$REFSLINE" in
    *truncated=1*|*not_shown=*|*sel_dup=*|*sel_cut=*)
      REFSNOTE=$(node "$HERE/refs-line.mjs" --note "$REFSLINE" 2>/dev/null || true)
      [ -n "$REFSNOTE" ] && echo "run.sh: $REFSNOTE" >&2 ;;
  esac
  RLANDED=$(landed_fields "$URL" "${FINALURL:-}" 0)
  # --diff (P-63): what the daemon compared, and what it found. The body is the
  # change; the fields are bin/snap-diff.mjs's (one rule, and its cases run it).
  DIFFF=""
  if [ "$DIFF" = 1 ]; then
    DIFFF=$(node "$HERE/snap-diff.mjs" --fields-file "$OUT" 2>/dev/null || true)
    if [ -n "$DIFFF" ]; then
      DIFFNOTE=$(node "$HERE/snap-diff.mjs" --note "$DIFFF" 2>/dev/null || true)
      [ -n "$DIFFNOTE" ] && echo "run.sh: $DIFFNOTE" >&2
    else
      DIFFF="diff=1 diff_missing=1"
      echo "run.sh: --diff 를 요청했는데 본문에 snapshot-diff 줄이 없다 — 데몬·dist/ 가 이 플래그보다 오래됐을 수 있다 (dist 재빌드)" >&2
    fi
    echo "run.sh: --diff 는 목록(%%MARK%%)을 내지 않는다 — 다음 동작에 쓸 ref 는 open 으로 새로 받아라" >&2
  fi
  result_line "$MODE" ok - "$CHARS" none "${FINALURLT:+url=$FINALURLT}$RLANDED${HTTPF}${DIFFF:+ $DIFFF}${REFSLINE:+ $REFSLINE}"
  exit 0
fi

# ---------------------------------------------------------------- actions
case "${1:-}" in
  click|type|scroll|shot|extract|check)
    ACT=$1; shift
    need_arg "$ACT" 'URL' "run.sh $ACT <url> ..." "${1:-}"; URL=$1; URLT=$(pu_url_token "$URL"); shift
    arm_idle
    URLJSON=$(jstr "$URL")
    PROBE=$(mktemp "$TMPDIR/probe-XXXXXX.json")
    META=$(mktemp "$TMPDIR/meta-XXXXXX.json")
    ITEMS=$(mktemp "$TMPDIR/items-XXXXXX.json")
    TMPJS=$(mktemp "$TMPDIR/act-XXXXXX.js")
    RAW=$(mktemp "$TMPDIR/act-raw-XXXXXX.txt")
    OUTPNG=''
    # OUTPNG is the caller's file, not a temp: it must survive the exit.
    # (It used to be in this rm list, so `run.sh shot` reported the byte count
    # of a file it then deleted — found by tests/test-browser-features.sh.)
    trap 'rm -f "$PROBE" "$META" "$ITEMS" "$TMPJS" "$RAW"' EXIT
    ACTIONJS=''
    case "$ACT" in
      click)
        if [ "${1:-}" = "--" ]; then shift; fi
        need_arg click 'ref|css' 'run.sh click <url> <ref|css> [--force-click]' "${1:-}"; REF=$1
        shift
        # --force-click: press the point even when the page says another element
        # owns it (na9 46차 P-177, ported 2026-12-11). Without it a covered target
        # is refused instead of silently pressing the cover.
        FORCE=0
        while [ $# -gt 0 ]; do
          case "${1:-}" in
            --force-click) FORCE=1; shift ;;
            *) refuse_extra click "$@" ;;
          esac
        done
        REFJSON=$(jstr "$REF")
        ACTIONJS=$(cat <<JSEOF
  Object.assign(__EXTRA__, { target: ${REFJSON} });
  await p.elements().catch(() => ({}));   // data-pu-id 부여 (ref 문자열이면 그대로 쓴다)
  const __st = await p.evaluate((t) => {
    const e = /^e\\d+$/.test(t) ? document.querySelector('[data-pu-id="' + t + '"]') : document.querySelector(t);
    if (!e) return null;
    e.scrollIntoView({ block: 'center', inline: 'center' });
    return { tag: e.tagName.toLowerCase(), tagId: e.getAttribute('data-pu-id') || null };
  }, ${REFJSON});
  if (!__st) { __MISSING__ = 'selector_not_found'; }
  else {
    // P-193 (na9 48차, measured here 2026-12-11): the daemon refuses a press it
    // cannot land — no box at the point (not_visible), another element on top
    // (click_blocked), or the element left the page between the two reads
    // (element_not_found). Each is a PAGE FACT and is named as one; before
    // this the first two ended status=ok (a press at 0,0, or the cover's own
    // handler running) and the third ended code=F-NET with the raw error.
    try {
      const __r = await p.click(/^e\\d+$/.test(${REFJSON}) ? ${REFJSON} : { selector: ${REFJSON} }, { force: ${FORCE} });
      __EXTRA__.clicked = __r.clicked || __st.tag;
      await new Promise(r => setTimeout(r, 2000));
    } catch (e) {
      const m = String((e && e.message) || e);
      const mm = m.match(/^click_blocked:[^\n]*?covering=([^ \n]+)/);
      if (/^click_blocked:/.test(m)) { __EXTRA__.covered = mm ? mm[1] : 'unknown'; }
      else if (/^not_visible:/.test(m)) { __EXTRA__.notVisible = 1; }
      else if (/^element_not_found:/.test(m)) { __MISSING__ = 'element_not_found'; }
      else throw e;
    }
  }
JSEOF
        )
        ;;
      type)
        if [ "${1:-}" = "--" ]; then shift; fi
        need_arg type 'ref|css' 'run.sh type <url> <ref|css> <text>' "${1:-}"; REF=$1
        shift
        if [ "${1:-}" = "--" ]; then shift; fi
        need_arg type 'text' 'run.sh type <url> <ref|css> <text>' "${1:-}"; TEXT=$1
        shift
        refuse_extra type "$@"
        REFJSON=$(jstr "$REF"); TEXTJSON=$(jstr "$TEXT")
        # What the page holds after typing, and how much of it we print: one rule
        # for the readback (P-48). The page measures; the shell only prints.
        VALUEJS=$(node "$HERE/value-facts.mjs" --js 2>/dev/null || true)
        TFJS=$(jstr "file://$HERE/type-field.mjs")
        ACTIONJS=$(cat <<JSEOF
  Object.assign(__EXTRA__, { target: ${REFJSON} });
  ${VALUEJS}
  // The editable rule lives in bin/type-field.mjs (P-51, na9 16차 2026-12-01):
  // one file, and the cases run it. A disabled/read-only field, or a control
  // that holds no text, is refused BEFORE anything is typed — Blink drops an
  // insert into those without an error, so the call used to end status=ok with
  // whatever the page already held (measured here 2026-12-01: #off → ok,
  // value_short=1 "the page cut it to 0 of 4"; #box → ok, value="on").
  const __tf = await import(${TFJS});
  await p.elements().catch(() => ({}));
  const __f = await p.evaluate((t) => {
    const e = /^e\\d+$/.test(t) ? document.querySelector('[data-pu-id="' + t + '"]') : document.querySelector(t);
    if (!e) return null;
    e.scrollIntoView({ block: 'center' });
    // The facts the editable rule needs, read in the SAME round trip as the
    // password check: one page read, two rules, no second navigation window.
    return { type: String(e.type || '').toLowerCase(), ac: String(e.getAttribute('autocomplete') || '').toLowerCase(), tagId: e.getAttribute('data-pu-id') || null,
      tag: String(e.tagName || '').toLowerCase(), disabled: e.disabled === true, readOnly: e.readOnly === true, contentEditable: e.isContentEditable === true,
      // na9 48차 (measured here 2026-12-11): a field with no box cannot take
      // focus, so the insert goes to whatever had focus before it and the line
      // blamed the page for clamping the value. The facts carry the box, and
      // bin/type-field.mjs refuses it before anything is typed.
      box: (() => { try { const r = e.getBoundingClientRect(); return (r.width > 0 && r.height > 0) ? 1 : 0; } catch (err) { return 1; } })() };
  }, ${REFJSON});
  const __td = __f ? __tf.typeTarget(__f) : null;
  if (!__f) { __MISSING__ = 'selector_not_found'; }
  else if (__f.type === 'password' || __f.ac === 'current-password' || __f.ac === 'new-password') { __EXTRA__.refused = 'password_field'; }
  else if (__td && !__td.ok) {
    __EXTRA__.notEditable = __td.token; __EXTRA__.notEditableWhy = __td.reason;
    __EXTRA__.notEditableNote = __tf.typeNote(__td);
  }
  else {
    await p.type(/^e\\d+$/.test(${REFJSON}) ? ${REFJSON} : { selector: ${REFJSON} }, ${TEXTJSON}, { clear: true });
    await new Promise(r => setTimeout(r, 300));
    const __v = await p.evaluate((t) => {
      const e = /^e\\d+$/.test(t) ? document.querySelector('[data-pu-id=\"' + t + '\"]') : document.querySelector(t);
      return e && 'value' in e ? String(e.value) : null;
    }, ${REFJSON});
    // Printed up to 80 units; the line says when it was cut or when the page
    // kept less than we sent (maxlength) — P-48.
    __puSetValue(__v, ${TEXTJSON}, __EXTRA__);
  }
JSEOF
        )
        ;;
      check)
        # P-82 (na9 20차): the third lane P-74's sweep left behind — `check <url>`
        # used to end with the shell's `${1:?}` (exit 1, "line: 1: usage: …").
        need_arg check 'ref|css' 'run.sh check <url> <ref|css> [--off] [--wait-ms N] [--force-click]' "${1:-}"; TARGET=$1
        shift
        # The wanted state and the re-read window are read here, before any
        # browser work: a typo in a flag must not mean two things in two places.
        WANT=on; CKWAIT=400; CKFORCE=0
        while [ $# -gt 0 ]; do
          case "${1:-}" in
            --off) WANT=off; shift ;;
            --on) WANT=on; shift ;;
            --force-click) CKFORCE=1; shift ;;
            --wait-ms) [ $# -ge 2 ] || { echo "run.sh: check: --wait-ms 에 숫자가 필요하다" >&2; exit 2; }; CKWAIT=${2:-}; shift 2 ;;
            --wait-ms=*) CKWAIT=${1#--wait-ms=}; shift ;;
            *) echo "run.sh: check: 알 수 없는 옵션 $1" >&2; exit 2 ;;
          esac
        done
        case "${CKWAIT:-}" in ''|*[!0-9]*) echo "run.sh: check: --wait-ms 는 정수여야 한다" >&2; exit 2 ;; esac
        TARGETJSON=$(jstr "$TARGET"); WANTJSON=$(jstr "$WANT")
        CKJS=$(jstr "file://$HERE/check-plan.mjs")
        ACTIONJS=$(cat <<JSEOF
  // P-40 (2026-11-30): read the state, press only if it differs, read again, and
  // report what the page HOLDS. The rule (which refusals, when nothing to do) is
  // bin/check-plan.mjs; the press is the daemon's existing click(), so the hit
  // test and the ref rule are every other press's.
  Object.assign(__EXTRA__, { target: ${TARGETJSON}, want: ${WANTJSON} });
  const __cm = await import(${CKJS});
  const __ds0 = await p.docState().catch(() => null);
  await p.elements().catch(() => ({}));   // data-pu-id 부여 (ref 문자열이면 그대로 쓴다)
  const __f0 = await p.checkFacts(${TARGETJSON});
  const __plan = __cm.checkPlan(__f0, ${WANTJSON});
  __EXTRA__.ckKind = String(__plan.kind || '');
  __EXTRA__.ckWas = String(__plan.was || '');
  let __clicks = 0;
  let __f = __f0;
  if (!__plan.ok) {
    __EXTRA__.ckRefused = String(__plan.reason || 'refused');
  } else {
    if (__plan.action === 'click') {
      // na9 48차 (measured here 2026-12-11): the same three refusals click has
      // apply to this press — no box, another element on top, the box left the
      // page. Each is a page fact, kept apart from "the page did not move".
      try {
        await p.click(/^e\\d+$/.test(${TARGETJSON}) ? ${TARGETJSON} : { selector: ${TARGETJSON} }, { force: ${CKFORCE} });
        __clicks = 1;
      } catch (e) {
        const m = String((e && e.message) || e);
        const mm = m.match(/^click_blocked:[^\n]*?covering=([^ \n]+)/);
        if (/^click_blocked:/.test(m)) { __EXTRA__.ckRefused = 'occluded'; __EXTRA__.covered = mm ? mm[1] : 'unknown'; }
        else if (/^not_visible:/.test(m)) { __EXTRA__.ckRefused = 'not_visible'; __EXTRA__.notVisible = 1; }
        else if (/^element_not_found:/.test(m)) { __EXTRA__.ckRefused = 'element_not_found'; }
        else throw e;
      }
    }
    // The press may be answered by the page's own handler (a checkbox that
    // submits, an aria switch that re-renders): ask the page again, within the
    // window the caller gave, and let the answer — not the intent — decide.
    let __v = __cm.checkVerify(__f0, ${WANTJSON});
    const __dl = Date.now() + ${CKWAIT};
    while (__clicks === 1 && !__v.ok && Date.now() < __dl) {
      await new Promise(r => setTimeout(r, 50));
      let __f2 = null;
      try { __f2 = await p.checkFacts(${TARGETJSON}); } catch (e) { __f2 = null; }
      if (!__f2 || !__f2.found) { __f = null; __v = { ok: 0, reason: 'verify_gone', state: 'gone' }; break; }
      __f = __f2; __v = __cm.checkVerify(__f, ${WANTJSON});
    }
    if (__clicks === 1 && !__v.ok) __EXTRA__.ckRefused = String(__v.reason || 'not_changed');
  }
  __EXTRA__.ckLine = __cm.checkLine(__cm.checkFields(__plan, __f, __clicks));
  const __ds1 = await p.docState().catch(() => null);
  if (__ds0 && __ds1 && __ds0.loaderId && __ds1.loaderId && __ds0.loaderId !== __ds1.loaderId) __EXTRA__.nav = 1;
JSEOF
        )
        ;;
      scroll)
        if [ "${1:-}" = "--" ]; then shift; fi
        N=${1:-5}
        if [ $# -gt 0 ]; then shift; fi
        # A count this lane cannot read is refused, not quietly read as 5:
        # `scroll <url> --down` used to scroll five times and say nothing about
        # the flag (P-69).
        case "$N" in ''|*[!0-9]*) echo "run.sh: scroll: 인자는 스크롤 횟수(정수)다 — 받은 값: $N" >&2; exit 2 ;; esac
        refuse_extra scroll "$@"
        ACTIONJS=$(cat <<JSEOF
  // Every step is measured where it happens (P-47, 2026-11-30): a scroll that
  // did not move the window used to answer like one that did, and the usual
  // reason to scroll (lazy content) then read as "nothing more came".
  Object.assign(__EXTRA__, { scrolls: ${N}, scrollSteps: [] });
  for (let i = 0; i < ${N}; i++) {
    const __y0 = await p.evaluate(() => Math.round(window.scrollY));
    await p.evaluate(() => window.scrollBy(0, window.innerHeight));
    await new Promise(r => setTimeout(r, 450));
    const __y1 = await p.evaluate(() => Math.round(window.scrollY));
    __EXTRA__.scrollSteps.push([__y0, __y1]);
  }
  await new Promise(r => setTimeout(r, 600));
  // Where it stopped and how much room there was; scroll-facts.mjs turns these
  // into the verdict fields and the sentence (one author for both).
  __EXTRA__.scrollY = await p.evaluate(() => Math.round(window.scrollY));
  __EXTRA__.docH = await p.evaluate(() => Math.round(document.documentElement.scrollHeight));
  __EXTRA__.innerH = await p.evaluate(() => Math.round(window.innerHeight));
JSEOF
        )
        ;;
      shot)
        if [ "${1:-}" = "--" ]; then shift; fi
        need_arg shot 'out.png' 'run.sh shot <url> <out.png>' "${1:-}"; OUTPNG=$1
        shift
        # shot is viewport only in this build: --full/--clip/--ref/--tile were
        # never taken (P-39/P-62). A caller who asks for one must hear that, not
        # get a viewport PNG that reads like the tall page.
        case "${1:-}" in
          --full*|--clip*|--ref*|--tile*)
            echo "run.sh: shot: ${1} 은 이 빌드에 없다 — shot 은 뷰포트 한 장만 저장한다 (--full/--clip/--ref/--tile 미이식)" >&2
            exit 2 ;;
        esac
        refuse_extra shot "$@"
        case "$OUTPNG" in /*) ;; *) OUTPNG="$PWD/$OUTPNG" ;; esac
        PNGJSON=$(jstr "$OUTPNG")
        ACTIONJS=$(cat <<JSEOF
  {
    const __b64 = await p.screenshot();
    const __fs2 = await import('node:fs');
    __fs2.writeFileSync(${PNGJSON}, Buffer.from(__b64, 'base64'));
    Object.assign(__EXTRA__, { path: ${PNGJSON} });
  }
JSEOF
        )
        ;;
      extract)
        need_arg extract 'css' 'run.sh extract <url> <css> [--limit N]' "${1:-}"; SEL=$1
        shift
        # --limit (P-45): the row cap is read by the module before any browser
        # work, so a typo cannot mean two things in two places. Anything else
        # after the selector is refused rather than silently ignored.
        XLIM=200
        while [ $# -gt 0 ]; do
          case "${1:-}" in
            --limit)
              [ $# -ge 2 ] || { echo "run.sh: extract: --limit 에 숫자가 필요하다" >&2; exit 2; }
              XLIMOUT=$(node "$HERE/extract-facts.mjs" --limit "$2" 2>&1) || { echo "$XLIMOUT" >&2; exit 2; }
              XLIM=$XLIMOUT; shift 2 ;;
            --limit=*)
              XLIMOUT=$(node "$HERE/extract-facts.mjs" --limit "${1#--limit=}" 2>&1) || { echo "$XLIMOUT" >&2; exit 2; }
              XLIM=$XLIMOUT; shift ;;
            *) echo "run.sh: extract: 알 수 없는 옵션 $1" >&2; exit 2 ;;
          esac
        done
        SELJSON=$(jstr "$SEL"); ITEMJSON=$(jstr "$ITEMS")
        EXFACTSJS=$(jstr "file://$HERE/extract-facts.mjs")
        ACTIONJS=$(cat <<JSEOF
  Object.assign(__EXTRA__, { selector: ${SELJSON} });
  await p.elements().catch(() => ({}));   // data-pu-id 부여 → ref 표식
  {
  // P-45 (2026-11-30): the row cap, the item shape and the "how much was left
  // out" rule are bin/extract-facts.mjs — the same code the browser-free cases
  // run. This tree has one document path (top document); the ref a row carries
  // is the data-pu-id elements() just wrote, i.e. the same string 'open' prints.
  const __ex = await import(${EXFACTSJS});
  const __lim = ${XLIM};
  const __raw = await p.evaluate(__ex.buildCollector({ selector: ${SELJSON}, limit: __lim, list: 'page', refAttr: 'data-pu-id' }))
    .catch((e) => ({ __error: String((e && e.message) || e) }));
  if (__raw && __raw.__error) throw new Error('extract_page_failed: ' + String(__raw.__error).slice(0, 160));
  const __f = __ex.facts(__raw, { limit: __lim });
  __EXTRA__.count = __f.extracted;
  __EXTRA__.exFields = __ex.fields(__f);
  __EXTRA__.exNote = __ex.notes(__f).join(' / ');
  const __fs3 = await import('node:fs');
  __fs3.writeFileSync(${ITEMJSON}, JSON.stringify(__f.items));
  }
JSEOF
        )
        ;;
    esac

    cat > "$TMPJS" <<EOF
let t = null;
let __page = null;
let __EXTRA__ = {};
let __MISSING__ = null;
const __fs = await import('node:fs');
try {
  t = await taskSpace("pu-main");
  const p = __page = await t.acquirePage("act");   // warm tab reuse — see cdp-daemon acquirePage()
$UAJS
$(navjs "$URLJSON" "$SETTLE_MS")
  // How many JS dialogs this page had shown BEFORE the action (P-32). The daemon
  // dismisses every dialog the moment it opens; the difference after the action
  // is the only trace it leaves — a dismissed confirm() is why a click submitted
  // nothing, so the verdict names it instead of the caller reading "nothing
  // happened" as a slow page.
  const __dg0 = (typeof p.dialogState === 'function') ? await p.dialogState().catch(() => null) : null;
$ACTIONJS
  let __pr = null;
  try {
$DOMFACTSJS
    __pr = await p.evaluate(__pu_facts);
  } catch (e) { __pr = null; }
  // Dialogs answered while this action ran (P-32): count only, no queue drain.
  const __dg1 = (typeof p.dialogState === 'function') ? await p.dialogState().catch(() => null) : null;
  if (__dg1 && Number(__dg1.seq || 0) > Number((__dg0 && __dg0.seq) || 0)) {
    __EXTRA__.dialog = String((__dg1.last && __dg1.last.type) || 'unknown').slice(0, 20);
    __EXTRA__.dialogN = Number(__dg1.seq || 0) - Number((__dg0 && __dg0.seq) || 0);
  }
  const __meta = __pr
    ? Object.assign({ url: __pr.url, title: __pr.title, chars: __pr.textChars, pw: (__pr.passwords || []).length > 0 }, __EXTRA__, __MISSING__ ? { missing: __MISSING__ } : {})
    : Object.assign({ url: '', title: '', chars: 0, pw: false }, __EXTRA__, __MISSING__ ? { missing: __MISSING__ } : {});
  if (__pr) __fs.writeFileSync($(jstr "$PROBE"), JSON.stringify(__pr));
  __fs.writeFileSync($(jstr "$META"), JSON.stringify(__meta));
} finally {
  if (t) { try { await t.finish({keep: [__page]}); } catch (e) {} }
}
EOF
    # click/type change the page: a lost answer must not become a second click
    # (P-09). scroll/shot/extract are reads, but one tag for the group is the
    # conservative side — the cost is a re-run the caller would have to do by
    # hand anyway after an outcome_unknown.
    RC=0; run_client "$TMPJS" mutating > "$RAW" || RC=$?
    if [ $RC -ne 0 ]; then
      # A selector that is not CSS is the caller's typo: the daemon names it
      # `invalid_selector` (Chrome's own sentence is kept on stderr), and the
      # line must send the caller to the selector, not to the network. Until
      # na9's 17차 this ended as code=F-NET — the one class this tree has spent
      # several rounds removing (a wrong name over a true fact).
      if [ "$RC" -ne 124 ] && printf '%s' "${CLIENT_ERR:-}" | grep -q 'invalid_selector'; then
        SELNOTE=$(node "$HERE/sel-error.mjs" --note 2>/dev/null || true)
        [ -n "$SELNOTE" ] && echo "run.sh: $SELNOTE" >&2
        result_line "$ACT" fail F-SELECTOR 0 none "url=$URLT reason=invalid_selector"
        exit 1
      fi
      CODE=F-NET; [ $RC -eq 124 ] && CODE=F-TIMEOUT
      head -20 "$RAW" >&2
      [ -n "${OUTCOME_UNKNOWN:-}" ] && echo "run.sh: 이 액션은 실행됐을 수 있다 (outcome_unknown) — 다시 보내지 않았다. 페이지를 읽어 사실을 확인하라" >&2
      result_line "$ACT" fail "$CODE" 0 none "url=$URLT$(resent_note)"
      exit 1
    fi
    NCHARS=$(jget "$META" chars); [ -n "$NCHARS" ] || NCHARS=0
    FINALURL=$(jget "$META" url)
    FINALURLT=$(pu_url_token "$FINALURL")
    case "$FINALURL" in chrome-error:*) echo "run.sh: 브라우저 오류 페이지 (대상 없음/연결 실패)" >&2; result_line "$ACT" fail F-NET 0 none "url=$FINALURLT"; exit 1 ;; esac
    MISSING=$(jget "$META" missing)
    REFUSED=$(jget "$META" refused)
    if [ -s "$PROBE" ]; then
      CODE=$( { python3 "$ENGINE" --mode l1 --dom "$PROBE" || true; } | code_of )
    else
      # No DOM facts were collected: nothing was judged, so this is an engine
      # failure, not a clean "-".
      CODE=F-DETECT
    fi
    [ "$CODE" = "F-EMPTY" ] && CODE=-
    if [ -n "$REFUSED" ]; then
      echo "run.sh: 비밀번호 필드는 이 빌드가 채우지 않는다 — 내장 브라우저 + vault 몫" >&2
      result_line "$ACT" fail F-AUTH "$NCHARS" builtin-browser-vault "url=$FINALURLT"
      exit 1
    fi
    # A field that cannot take text is a refusal that NAMES itself (P-51, na9 16차
    # 2026-12-01): the rule is bin/type-field.mjs, so the vocabulary of reasons
    # lives there and not here. It is judged before the page's L1 code, because
    # "nothing was typed" is the fact the caller acted on — the page's emptiness
    # is a side effect of it.
    NOTEDIT=$(jget "$META" notEditable)
    NOTEDITWHY=$(jget "$META" notEditableWhy)
    if [ -n "$NOTEDIT" ]; then
      NOTEDITNOTE=$(jget "$META" notEditableNote)
      if [ -n "$NOTEDITNOTE" ]; then echo "run.sh: $NOTEDITNOTE" >&2
      else echo "run.sh: 입력할 수 없는 필드 ($NOTEDIT)" >&2; fi
      result_line "$ACT" fail F-SELECTOR 0 none "url=$FINALURLT not_editable=$NOTEDIT${NOTEDITWHY:+ why=$NOTEDITWHY}"
      exit 1
    fi
    if [ "$CODE" != "-" ]; then
      result_line "$ACT" fail "$CODE" "$NCHARS" "$(next_for_code "$CODE")" "url=$FINALURLT"
      exit 1
    fi
    if [ -n "$MISSING" ]; then
      result_line "$ACT" fail F-SELECTOR 0 none "url=$FINALURLT"
      exit 1
    fi
    # The press did not land, and the reason is a page fact (na9 48차, measured on
    # this tree 2026-12-11). Two answers, because they ask for different next
    # steps: something else owns the point (close it, or mean it with
    # --force-click) / the target has no point at all (open the panel it sits in).
    # Before this, the first two were `status=ok` and a press that reached the
    # wrong element, and the third was code=F-NET with the raw engine text.
    COVERED=$(jget "$META" covered)
    NOTVIS=$(jget "$META" notVisible)
    if [ -n "$COVERED" ] || [ -n "$NOTVIS" ]; then
      CKLN=$(jget "$META" ckLine)
      CKNAV2=$(jget "$META" nav)
      [ -n "$CKNAV2" ] && CKLN="$CKLN nav=$CKNAV2"
      if [ -n "$COVERED" ]; then
        echo "run.sh: 다른 요소가 누를 점을 덮고 있다 (covering=$COVERED) — 아무것도 눌리지 않았다. 덮은 것을 닫거나, 의도적으로 그 점을 누르려면 --force-click" >&2
        result_line "$ACT" fail F-OCCLUDED 0 none "url=$FINALURLT covering=$COVERED${CKLN:+ $CKLN}"
        exit 1
      fi
      echo "run.sh: 대상에게 누를 상자가 없다 (display:none·접힌 패널·0×0) — 아무것도 눌리지 않았다. 그 요소가 든 메뉴·패널을 먼저 열라" >&2
      result_line "$ACT" fail F-SELECTOR 0 none "url=$FINALURLT not_visible=1${CKLN:+ $CKLN}"
      exit 1
    fi
    # check: a refusal or a press that did not land the state is a failure that
    # NAMES its reason (P-40). The fields ride on the verdict line because they
    # are what the caller asked for; the sentence for a human goes to stderr.
    CKLN=''
    if [ "$ACT" = check ]; then
      CKREF=$(jget "$META" ckRefused)
      CKLN=$(jget "$META" ckLine)
      CKNAV=$(jget "$META" nav)
      [ -n "$CKNAV" ] && CKLN="$CKLN nav=$CKNAV"
      if [ -n "$CKREF" ]; then
        case "$CKREF" in
          element_not_found|verify_gone) CKCODE=F-SELECTOR ;;
          *) CKCODE=F-CHECK ;;
        esac
        # The two refusals that ask for fresh refs say so in their own words (na9 49차
        # P-195, measured here 2026-12-11): both used to read "페이지가 요청한 상태를
        # 쥐고 있지 않다 (element_not_found, kind= was=)" — a statement about a state,
        # with two empty fields, for a box that was not found at all.
        case "$CKREF" in
          element_not_found) echo "run.sh: check — 그 ref/셀렉터가 아무것도 가리키지 않는다 (check=none) — 새 open/elements 로 ref를 받거나 셀렉터를 고쳐라" >&2 ;;
          verify_gone) echo "run.sh: check — 확인 중에 대상이 문서에서 사라졌다 (check=gone, 클릭은 있었다) — 새 open/elements 로 ref를 받아라" >&2 ;;
          *) echo "run.sh: check — $CKREF: 페이지가 요청한 상태를 쥐고 있지 않다 ($CKREF, kind=$(jget "$META" ckKind) was=$(jget "$META" ckWas))" >&2 ;;
        esac
        result_line "$ACT" fail "$CKCODE" "$NCHARS" none "url=$FINALURLT $CKLN"
        exit 1
      fi
    fi
    # scroll says what it did to the window (P-47): fields on the verdict line,
    # the reason a short walk happened on stderr — one module writes both.
    SCF=""
    if [ "$ACT" = scroll ]; then
      SC2=$(node "$HERE/scroll-facts.mjs" --meta "$META" 2>/dev/null || true)
      if [ -n "$SC2" ]; then
        SCF=$(printf '%s\n' "$SC2" | sed -n 1p)
        SCNOTE=$(printf '%s\n' "$SC2" | sed -n 2p)
        [ -n "$SCNOTE" ] && echo "run.sh: $SCNOTE" >&2
      fi
    fi
    case "$ACT" in
      extract)
        # extract says how much of the list it returned (P-45). The fields ride on
        # the verdict line; the reason a list is short goes to stderr, because the
        # JSON array is the caller's data path and nobody reads it for metadata.
        EXF=$(jget "$META" exFields)
        EXNOTE=$(jget "$META" exNote)
        [ -n "$EXNOTE" ] && echo "run.sh: $EXNOTE" >&2
        cat "$ITEMS"; printf '\n' ;;
      type)
        VNOTE=$(node "$HERE/value-facts.mjs" --meta "$META" 2>/dev/null || true)
        [ -n "$VNOTE" ] && echo "run.sh: $VNOTE" >&2
        echo "$(pu_url_value "$FINALURL") (chars=$NCHARS) value=\"$(jget "$META" value)\"$(type_value_fields "$META")" ;;
      shot)
        BYTES=$(python3 -c 'import os,sys; print(os.path.getsize(sys.argv[1]) if os.path.exists(sys.argv[1]) else 0)' "$OUTPNG")
        if [ "${BYTES:-0}" -le 0 ]; then result_line "$ACT" fail F-EMPTY 0 none "url=$FINALURLT path=$OUTPNG"; exit 1; fi
        echo "$OUTPNG ($BYTES bytes)" ;;
      check)
        # What the page holds, in one human line; the `key=value` fields are added
        # to the verdict line below (CKLN).
        echo "$(pu_url_value "$FINALURL") (chars=$NCHARS) $CKLN" ;;
      *) echo "$(pu_url_value "$FINALURL") ($NCHARS chars)" ;;
    esac
    ALANDED=$(landed_fields "$URL" "$FINALURL" 0)
    DIALOGF=$(jget "$META" dialog)
    DLS=""
    [ -n "$DIALOGF" ] && DLS=" dialog=$DIALOGF dialog_action=dismiss dialog_n=$(jget "$META" dialogN)"
    result_line "$ACT" ok - "$NCHARS" none "url=$FINALURLT$ALANDED$DLS${EXF:+ $EXF}${SCF:+ $SCF}${CKLN:+ $CKLN}"
    exit 0 ;;
esac

# ---------------------------------------------------------------- pdf (P-16)
# `run.sh pdf <url> <out.pdf> [--paper a4|letter|a3] [--landscape]
#                  [--no-background] [--margin mm] [--scale n]`
#
# The daemon has had pdf() (Page.printToPDF) since 2026-11-27 and no command used
# it; the only way to reach it was -f. A PDF is the form a receipt, a boarding
# pass or a government form comes in, so it belongs next to shot/read.
#
# A navigation that FAILED still leaves a document in the tab: Chrome's own
# error page. Printing that as the caller's PDF is a silent lie — the file
# exists, is a valid PDF, and says nothing about the page (measured 2026-11-29:
# an unreachable URL produced a 19KB file reported as success). The same
# chrome-error: guard the read path uses ends the command as F-NET instead.
if [ "${1:-}" = "pdf" ]; then
  shift
  PAPER=a4; LAND=0; BG=1; MARGIN=""; SCALE=""; ARGS=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --paper) opt_value pdf "$1" $#; PAPER=${2:-}; shift 2 ;;
      --paper=*) PAPER=${1#--paper=}; shift ;;
      --landscape) LAND=1; shift ;;
      --no-background) BG=0; shift ;;
      --margin) opt_value pdf "$1" $#; MARGIN=${2:-}; shift 2 ;;
      --margin=*) MARGIN=${1#--margin=}; shift ;;
      --scale) opt_value pdf "$1" $#; SCALE=${2:-}; shift 2 ;;
      --scale=*) SCALE=${1#--scale=}; shift ;;
      -*) echo "run.sh: pdf: 알 수 없는 옵션 $1" >&2; exit 2 ;;
      *) ARGS+=("$1"); shift ;;
    esac
  done
  if [ ${#ARGS[@]} -gt 0 ]; then set -- "${ARGS[@]}"; else set -- ; fi
  need_arg pdf 'URL' 'run.sh pdf <url> <out.pdf> [옵션]' "${1:-}"; URL=$1; URLT=$(pu_url_token "$URL")
  need_arg pdf 'out.pdf' 'run.sh pdf <url> <out.pdf>' "${2:-}"; OUTPDF=$2
  case "$OUTPDF" in /*) ;; *) OUTPDF="$PWD/$OUTPDF" ;; esac
  PDFDIR=$(dirname "$OUTPDF")
  [ -d "$PDFDIR" ] || { echo "run.sh: pdf: 출력 디렉터리가 없다: $PDFDIR" >&2; exit 2; }
  case "$PAPER" in
    a4) PW=8.27; PH=11.69 ;;
    letter) PW=8.5; PH=11 ;;
    a3) PW=11.69; PH=16.54 ;;
    *) echo "run.sh: pdf: --paper 은 a4|letter|a3 중 하나다 (받은 값: $PAPER)" >&2; exit 2 ;;
  esac
  case "$MARGIN" in ''|*[!0-9.]*) [ -z "$MARGIN" ] || { echo "run.sh: pdf: --margin 은 mm 숫자다" >&2; exit 2; } ;; esac
  case "$SCALE" in ''|*[!0-9.]*) [ -z "$SCALE" ] || { echo "run.sh: pdf: --scale 은 0.1~2 숫자다" >&2; exit 2; } ;; esac
  # The daemon sanitises the name itself, but a name built here keeps the
  # heredoc free of a character class with backslashes (an unquoted heredoc eats
  # one and ends the regex literal early — measured: SyntaxError from the daemon).
  PDFNAME=$(printf '%s' "$(basename "$OUTPDF")" | tr -c 'A-Za-z0-9._-' '_')
  # mm -> inch (CDP wants inches); empty stays empty so Chrome's default applies
  if [ -n "$MARGIN" ]; then
    PDFMARGIN=$(python3 -c 'import sys; print(round(float(sys.argv[1]) / 25.4, 4))' "$MARGIN")
  else
    PDFMARGIN=""
  fi
  arm_idle
  TMPJS=$(mktemp "$TMPDIR/pdf-XXXXXX.js")
  RES=$(mktemp "$TMPDIR/pdf-res-XXXXXX.json")
  trap 'rm -f "$TMPJS" "$RES"' EXIT
  cat > "$TMPJS" <<EOF
const __fs = await import('node:fs');
let t = null;
let __page = null;
const __out = { ok: false };
try {
  t = await taskSpace("pu-main");
  const p = __page = await t.acquirePage("read");
$UAJS
  let __navErr = '';
  try { await p.goto($(jstr "$URL")); } catch (e) {
    const __m = String((e && e.message) || e);
    if (/browser_socket_closed|page_session_gone|target_gone/.test(__m)) throw e;
    if (/net::ERR|ERR_[A-Z_]+/.test(__m)) __navErr = __m;
  }
  // Same settle as open/read: wait for a body, then for it to stop growing.
  {
    const dl = Date.now() + $SETTLE_MS;
    let prev = -1, same = 0;
    while (Date.now() < dl) {
      let n = 0;
      try { n = await p.evaluate(() => (document.body ? (document.body.innerText || '').trim().length : 0)); } catch (e) {}
      if (n >= 1500) break;
      if (n >= 200 && n === prev) { if (++same >= 3) break; } else same = 0;
      prev = n;
      await new Promise(r => setTimeout(r, 150));
    }
  }
  let __st = null;
  try { __st = await p.evaluate(() => ({ url: location.href, title: document.title })); } catch (e) { __st = null; }
  if (!__st || !__st.url || __st.url === 'about:blank') throw new Error('pdf_no_document: 페이지가 열리지 않았다 (about:blank)');
  if (String(__st.url).indexOf('chrome-error:') === 0) __navErr = 'unreachable ' + __st.url;
  if (__navErr) throw new Error('pdf_nav_failed: ' + __navErr);
  const __r = await p.pdf({
    printBackground: $([ "$BG" = 1 ] && echo true || echo false),
    landscape: $([ "$LAND" = 1 ] && echo true || echo false),
    paperWidth: $PW, paperHeight: $PH,
    name: $(jstr "$PDFNAME"),
$([ -n "$PDFMARGIN" ] && echo "    margin: $PDFMARGIN,")
$([ -n "$SCALE" ] && echo "    scale: $SCALE,")
  });
  // The daemon writes into the state downloads dir; the caller's path is a copy
  // so the file survives the daemon (and a --stop).
  __fs.copyFileSync(__r.path, $(jstr "$OUTPDF"));
  try { __fs.chmodSync($(jstr "$OUTPDF"), 0o644); } catch (e) {}
  __out.ok = true; __out.bytes = __r.bytes; __out.from = __r.path; __out.url = __st.url;
} catch (e) {
  __out.ok = false; __out.error = String((e && e.message) || e).slice(0, 300);
} finally {
  try { __fs.writeFileSync($(jstr "$RES"), JSON.stringify(__out)); } catch (e) {}
  if (t) { try { await t.finish({keep: [__page]}); } catch (e) {} }
}
if (!__out.ok) { console.error('run.sh-pdf: ' + (__out.error || 'unknown')); process.exitCode = 1; }
EOF
  PRC=0; run_client "$TMPJS" readonly > /dev/null || PRC=$?
  PDFBYTES=0
  [ -f "$OUTPDF" ] && PDFBYTES=$(python3 -c 'import os,sys; print(os.path.getsize(sys.argv[1]))' "$OUTPDF" 2>/dev/null || echo 0)
  # A file that is not a PDF is worse than no file: check the magic bytes, not
  # the size.
  PDFMAGIC=0
  if [ "${PDFBYTES:-0}" -gt 4 ]; then
    head -c 5 "$OUTPDF" 2>/dev/null | grep -q '%PDF-' && PDFMAGIC=1
  fi
  PDFPAGES=""
  if [ "$PDFMAGIC" = 1 ] && command -v pdfinfo >/dev/null 2>&1; then
    PDFPAGES=$(pdfinfo "$OUTPDF" 2>/dev/null | sed -n 's/^Pages:[[:space:]]*//p' | head -1)
  fi
  if [ "$PDFMAGIC" != 1 ]; then
    PERRO=$(jget "$RES" error)
    echo "run.sh: PDF를 만들지 못했다 (rc=$PRC bytes=$PDFBYTES)${PERRO:+ — $PERRO}" >&2
    PDFCODE=F-EMPTY
    case "$PERRO" in *pdf_nav_failed*) PDFCODE=F-NET ;; esac
    result_line pdf fail "$PDFCODE" 0 none "url=$URLT pdf=0 path=$(basename "$OUTPDF") rc=$PRC"
    exit 1
  fi
  echo "PDF $(basename "$OUTPDF") ($PDFBYTES bytes${PDFPAGES:+, pages=$PDFPAGES}) paper=$PAPER$([ "$LAND" = 1 ] && echo ' landscape=1')$([ "$BG" = 0 ] && echo ' background=0')${MARGIN:+ margin_mm=$MARGIN}${SCALE:+ scale=$SCALE}"
  result_line pdf ok - 0 none "url=$URLT pdf=$PDFBYTES path=$(basename "$OUTPDF") paper=$PAPER$([ "$LAND" = 1 ] && echo ' landscape=1')$([ "$BG" = 0 ] && echo ' background=0')${PDFPAGES:+ pages=$PDFPAGES}${MARGIN:+ margin_mm=$MARGIN}"
  exit 0
fi

# ---------------------------------------------------------------- batch-urls
if [ "${1:-}" = "batch-urls" ]; then
  shift
  need_arg batch-urls 'url-file' 'run.sh batch-urls <url-file>' "${1:-}"; LIST=$1
  [ -f "$LIST" ] || { echo "run.sh: 목록 파일 없음: $LIST" >&2; exit 1; }
  STEPS=$(mktemp "$TMPDIR/steps-XXXXXX.txt")
  trap 'rm -f "$STEPS"' EXIT
  while IFS= read -r U || [ -n "$U" ]; do
    U=$(printf '%s' "$U" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [ -z "$U" ] && continue
    case "$U" in \#*) continue ;; esac
    case "$U" in *[[:space:]]*) echo "batch-urls: 공백 포함 URL 건너뜀: $(pu_url_value "$U")" >&2; continue ;; esac
    echo "read $U" >> "$STEPS"
  done < "$LIST"
  BOUT=$(mktemp "$TMPDIR/batch-out-XXXXXX.txt")
  BRC=0
  "$HERE/batch.sh" "$STEPS" > "$BOUT" 2>/dev/null || BRC=$?
  # 단계 헤더의 URL을 그 단계의 %%CHAIN%% 줄에 url= 로 붙인다 (URL마다 한 줄 계약).
  # P-87: the requested URL is put on the line here, outside result_line(), so it is
  # masked on the way out (pu_url_lines, one line at a time).
  python3 - "$BOUT" <<'PY' | pu_url_lines
import sys, re
cur = ""
for line in open(sys.argv[1]):
    s = line.rstrip("\n")
    m = re.match(r"%%BATCH-STEP%% \d+ (?:read|open) (\S+)", s)
    if m:
        cur = m.group(1)
    if s.startswith("%%CHAIN%%") and " url=" not in s:
        s = s.replace(" next=", " url=" + cur + " next=")
    print(s)
PY
  rm -f "$BOUT"
  exit $BRC
fi
# ---------------------------------------------------------------- raw JS
# P-74: the script is a required positional — refused before arm_idle writes the
# state directory or starts the idle watchdog (the raw escape is the last lane
# that still used `${2:?}`).
if [ "${1:-}" = "-f" ]; then
  need_arg -f 'script.js' 'run.sh -f <script.js>' "${2:-}"
fi
arm_idle
if [ "${1:-}" = "-f" ]; then
  # A script this tree did not write can do anything, so it is treated as
  # mutating: an answer lost after sending is never re-sent (P-09).
  RC=0; run_client "$2" mutating || RC=$?
  if [ $RC -eq 0 ]; then result_line js ok - 0 none; exit 0; fi
  CODE="-"; [ $RC -eq 124 ] && CODE=F-TIMEOUT
  [ "$CODE" = "-" ] && CODE=F-NET
  result_line js fail "$CODE" 0 none
  echo "run.sh: -f script failed (rc=$RC, $CODE)" >&2
  [ -n "${OUTCOME_UNKNOWN:-}" ] && echo "run.sh: 이 스크립트는 실행됐을 수 있다 (outcome_unknown) — 다시 보내지 않았다. 바뀐 것이 있는지 직접 확인하라" >&2
  exit 1
fi
if [ -n "${1:-}" ]; then
  TMPJS=$(mktemp "$TMPDIR/pu-XXXXXX.js")
  printf '%s\n' "$1" > "$TMPJS"
  RC=0; run_client "$TMPJS" mutating || RC=$?
  rm -f "$TMPJS"
  if [ $RC -eq 0 ]; then result_line js ok - 0 none; exit 0; fi
  CODE="-"; [ $RC -eq 124 ] && CODE=F-TIMEOUT
  [ "$CODE" = "-" ] && CODE=F-NET
  result_line js fail "$CODE" 0 none
  echo "run.sh: inline script failed (rc=$RC, $CODE)" >&2
  [ -n "${OUTCOME_UNKNOWN:-}" ] && echo "run.sh: 이 스크립트는 실행됐을 수 있다 (outcome_unknown) — 다시 보내지 않았다" >&2
  exit 1
fi
usage >&2
exit 2
