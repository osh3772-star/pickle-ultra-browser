#!/usr/bin/env bash
# daemon-keepalive.sh — keep the Ultra daemon warm: hourly health check, restart
# when it is down, and one deliberate restart per day at 00:00.
#
# Why this exists
# ---------------
# A harness that starts a daemon per call pays a cold Chromium start every time.
# A supervised, always-warm daemon makes the first call of the hour as cheap as
# the second (see README › "Start-up: what a cold read costs"). But a warm
# daemon is still a process: it can die quietly on OOM, when a sandbox is
# recycled, or when its profile keeps a SingletonLock from an earlier kill. So
# something has to look at it on a schedule — that is this script.
#
# Two knobs, both boring on purpose:
#   * hourly liveness  — a real socket round-trip ({"type":"status"}), not just
#     "the socket file exists". A stale socket is exactly the failure mode that
#     leaves every call at F-NET.
#   * daily restart    — one stop+warm per day at 00:00 local time, so a long
#     uptime cannot accumulate renderer threads or a wedged tab.
#
# It never starts a browser as part of a check, never deletes a profile, and
# uses no path outside the tree and the state directory.
#
# Usage
#   daemon-keepalive.sh check     is the daemon answering?   exit 0 up / 3 down
#   daemon-keepalive.sh ensure    check, warm it if it is down
#   daemon-keepalive.sh restart   stop, then warm (also clears a stale socket)
#   daemon-keepalive.sh loop      ensure every --interval, restart once a day
#
# Options (all optional)
#   --tree <dir>        Ultra tree (default: two levels above this script)
#   --state <dir>       state dir (default: $PICKLE_ULTRA_STATE_DIR or <tree>/.state)
#   --interval <sec>    liveness period in loop mode (default 3600)
#   --tick <sec>        loop granularity; the daily restart fires within a tick
#                       of --daily-at (default 60)
#   --daily-at HH:MM    daily restart time, local (default 00:00)
#   --log <file>        log file (default: <state>/keepalive.log)
#   --no-keep           leave idle auto-stop as configured
#   --dry-run           say what would happen, change nothing
#
# Exit codes: 0 ok · 2 bad usage · 3 daemon down (check only) · 4 warm/restart
# failed · 17 no node runtime · 75 another keepalive loop is already running.
set -uo pipefail

SELF_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
TREE="${PICKLE_ULTRA_TREE:-$(cd -P "$SELF_DIR/../.." >/dev/null 2>&1 && pwd)}"
STATE_OPT=""
INTERVAL=3600
TICK=60
DAILY_AT="00:00"
LOG_OPT=""
ADOPT_KEEP=1
DRY_RUN=0
CMD=""

usage() {
  cat <<'USAGE'
usage: daemon-keepalive.sh <check|ensure|restart|loop> [options]

  check    daemon answering on cdp-daemon.sock?  exit 0 up / 3 down (starts nothing)
  ensure   check, and warm it when it is down
  restart  stop, then warm (also clears a stale socket and profile lock)
  loop     ensure every --interval, restart once a day at --daily-at

  --tree <dir>      Ultra tree (default: two levels above this script)
  --state <dir>     state dir (default: $PICKLE_ULTRA_STATE_DIR or <tree>/.state)
  --interval <sec>  liveness period in loop mode (default 3600)
  --tick <sec>      loop granularity (default 60)
  --daily-at HH:MM  daily restart time, local (default 00:00)
  --log <file>      log file (default: <state>/keepalive.log)
  --no-keep         leave idle auto-stop as configured (default: switch it off
                    on first warm, so "always warm" stays true)
  --dry-run         say what would happen, change nothing

exit: 0 ok · 2 usage · 3 down (check) · 4 warm/restart failed · 17 no node · 75 loop already running
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    check|ensure|restart|loop) CMD="$1"; shift ;;
    --tree) TREE="${2:-}"; shift 2 ;;
    --state) STATE_OPT="${2:-}"; shift 2 ;;
    --interval) INTERVAL="${2:-}"; shift 2 ;;
    --tick) TICK="${2:-}"; shift 2 ;;
    --daily-at) DAILY_AT="${2:-}"; shift 2 ;;
    --log) LOG_OPT="${2:-}"; shift 2 ;;
    --no-keep) ADOPT_KEEP=0; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "daemon-keepalive: unknown argument $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -z "$CMD" ]; then usage >&2; exit 2; fi
if [ ! -x "$TREE/bin/run.sh" ]; then
  echo "daemon-keepalive: no bin/run.sh under $TREE (use --tree)" >&2
  exit 2
fi
for n in "$INTERVAL" "$TICK"; do
  case "$n" in ''|*[!0-9]*) echo "daemon-keepalive: --interval/--tick must be seconds" >&2; exit 2 ;; esac
done
case "$DAILY_AT" in
  [0-2][0-9]:[0-5][0-9]) ;;
  *) echo "daemon-keepalive: --daily-at must be HH:MM" >&2; exit 2 ;;
esac
DAILY_MIN=$(( 10#${DAILY_AT%%:*} * 60 + 10#${DAILY_AT##*:} ))
[ "$DAILY_MIN" -lt 1440 ] || { echo "daemon-keepalive: --daily-at out of range" >&2; exit 2; }

# The tree's own path resolution (state dir, node, TMPDIR). Sourcing it is how
# every other script in this tree finds the same directories.
if [ -f "$TREE/bin/pu-config.sh" ]; then
  # shellcheck disable=SC1091
  . "$TREE/bin/pu-config.sh" >/dev/null 2>&1 || true
fi
STATE="${STATE_OPT:-${PICKLE_ULTRA_STATE_DIR:-$TREE/.state}}"
mkdir -p "$STATE" 2>/dev/null || true
LOG="${LOG_OPT:-$STATE/keepalive.log}"
SOCK="$STATE/cdp-daemon.sock"
KEEP_FLAG="$STATE/keep"
DAILY_STAMP="$STATE/keepalive.last-restart"
LOCK_DIR="$STATE/keepalive.lock"

find_node() {
  local c
  if command -v pu_node >/dev/null 2>&1; then
    c="$(pu_node 2>/dev/null || true)"
    [ -n "$c" ] && { printf '%s\n' "$c"; return 0; }
  fi
  for c in "${PICKLE_ULTRA_NODE:-}" "${PU_NODE:-}"; do
    [ -n "$c" ] && [ -x "$c" ] && { printf '%s\n' "$c"; return 0; }
  done
  c="$(command -v node 2>/dev/null || true)"
  [ -n "$c" ] && { printf '%s\n' "$c"; return 0; }
  c="$TREE/.tools/node/bin/node"
  [ -x "$c" ] && { printf '%s\n' "$c"; return 0; }
  return 1
}
NODE="$(find_node || true)"
if [ -z "$NODE" ]; then
  echo "daemon-keepalive: no node runtime (run pickle-bootstrap.sh, or set PICKLE_ULTRA_NODE)" >&2
  exit 17
fi

log() {
  local line
  line="$(date '+%Y-%m-%dT%H:%M:%S%z') keepalive[$CMD] $*"
  printf '%s\n' "$line"
  [ "$DRY_RUN" = 1 ] || { printf '%s\n' "$line" >>"$LOG" 2>/dev/null; chmod 600 "$LOG" 2>/dev/null; }
}

# A liveness probe, not a file test: connect, ask for status, and require the
# daemon's own answer. Nothing is started here — `check` must be able to say
# "down" without quietly becoming the thing that fixes it.
probe() {
  [ -S "$SOCK" ] || return 1
  "$NODE" -e '
    const net = require("node:net");
    const s = net.connect(process.argv[1]);
    let done = false;
    const fin = (ok) => { if (done) return; done = true; try { s.destroy(); } catch {} process.exit(ok ? 0 : 1); };
    const t = setTimeout(() => fin(false), 2000);
    s.on("connect", () => { try { s.write(JSON.stringify({ type: "status" }) + "\n"); } catch { fin(false); } });
    s.on("data", (d) => { clearTimeout(t); fin(String(d).includes("daemon")); });
    s.on("error", () => { clearTimeout(t); fin(false); });
  ' "$SOCK" >/dev/null 2>&1
}

run_tree() { # run.sh <verb> …  (output goes to the log, never to stdout)
  local out rc
  if [ "$DRY_RUN" = 1 ]; then log "dry-run: would run run.sh $*"; return 0; fi
  out="$("$TREE/bin/run.sh" "$@" 2>&1)"; rc=$?
  log "run.sh $* → exit=$rc ${out:+$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-300)}"
  return $rc
}

# `run.sh warm` arms the idle watchdog, which would stop the daemon after ten
# minutes of quiet — the opposite of "always warm". The tree's own switch for
# that is `run.sh keep`; adopt it once, and say so in the log.
adopt_keep() {
  if [ "$ADOPT_KEEP" = 0 ]; then
    log "idle auto-stop left as configured (--no-keep) — the daemon may stop when idle"
    return 0
  fi
  if [ ! -f "$KEEP_FLAG" ]; then
    if [ "$DRY_RUN" = 1 ]; then log "dry-run: would disable idle auto-stop (run.sh keep)"; return 0; fi
    log "idle auto-stop is off from now on (run.sh keep) — the point of a warm daemon is that it stays warm"
    run_tree keep >/dev/null 2>&1 || true
  fi
}

ensure_warm() {
  if probe; then log "daemon=up socket=$SOCK"; return 0; fi
  log "daemon=down socket=$SOCK — warming"
  adopt_keep
  if [ "$DRY_RUN" = 1 ]; then log "dry-run: would warm the daemon"; return 0; fi
  run_tree warm || { log "warm failed — leaving it to the next tick"; return 1; }
  if probe; then log "daemon=up after warm"; return 0; fi
  log "daemon still down after warm — check the log: $STATE/cdp-daemon.log"
  return 1
}

do_restart() {
  log "daily restart (--daily-at $DAILY_AT)"
  adopt_keep
  if [ "$DRY_RUN" = 1 ]; then log "dry-run: would stop and warm the daemon"; return 0; fi
  run_tree stop >/dev/null 2>&1 || true
  run_tree warm || return 1
  if probe; then log "daemon=up after restart"; return 0; fi
  log "daemon still down after restart — $STATE/cdp-daemon.log"
  return 1
}

today() { date '+%Y-%m-%d'; }
minutes_now() { local h m; h="$(date '+%H')"; m="$(date '+%M')"; echo $(( 10#$h * 60 + 10#$m )); }

case "$CMD" in
  check)
    if probe; then log "daemon=up socket=$SOCK"; exit 0; fi
    log "daemon=down socket=$SOCK"
    exit 3
    ;;
  ensure)
    ensure_warm || exit 4
    exit 0
    ;;
  restart)
    do_restart || exit 4
    [ "$DRY_RUN" = 1 ] || printf '%s\n' "$(today)" >"$DAILY_STAMP" 2>/dev/null || true
    exit 0
    ;;
  loop)
    # One loop per state dir. The directory is the lock (mkdir is atomic), and a
    # lock whose owner is gone is reclaimed rather than blocking forever.
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
      if [ -n "$(find "$LOCK_DIR" -maxdepth 0 -mmin +120 2>/dev/null)" ]; then
        log "reclaiming a stale loop lock ($LOCK_DIR)"
        rm -rf "$LOCK_DIR" 2>/dev/null || true
        mkdir "$LOCK_DIR" 2>/dev/null || { log "another keepalive loop is running"; exit 75; }
      else
        log "another keepalive loop is running ($LOCK_DIR)"
        exit 75
      fi
    fi
    printf '%s\n' "$$" >"$LOCK_DIR/pid" 2>/dev/null || true
    cleanup() { rm -rf "$LOCK_DIR" 2>/dev/null || true; log "loop stopped"; exit 0; }
    trap cleanup INT TERM
    log "loop start interval=${INTERVAL}s tick=${TICK}s daily-at=$DAILY_AT tree=$TREE"
    last_check=0
    while :; do
      now="$(date +%s)"
      if [ "$((now - last_check))" -ge "$INTERVAL" ]; then
        ensure_warm || true
        last_check="$(date +%s)"
      fi
      seen="$(cat "$DAILY_STAMP" 2>/dev/null || true)"
      if [ "$(minutes_now)" -ge "$DAILY_MIN" ] && [ "$seen" != "$(today)" ]; then
        do_restart || true
        printf '%s\n' "$(today)" >"$DAILY_STAMP" 2>/dev/null || true
        last_check="$(date +%s)"
      fi
      sleep "$TICK"
    done
    ;;
esac
