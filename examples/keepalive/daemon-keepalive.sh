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
#   * hourly liveness  — a real socket round-trip ({"type":"status"}) parsed as
#     the daemon's status object, not just "the socket file exists" and not just
#     "the word daemon appeared somewhere in the reply". A stale socket is
#     exactly the failure mode that leaves every call at F-NET.
#   * daily restart    — one stop+warm per day at 00:00 local time, so a long
#     uptime cannot accumulate renderer threads or a wedged tab — but only when
#     nothing is being answered at that moment (see "When it does not restart").
#
# It never starts a browser as part of a check, never deletes a profile, and
# uses no path outside the tree and the state directory.
#
# When it does not restart (external audit UB-01, 2026-12-01)
# ----------------------------------------------------------
# A restart is `run.sh stop` + `run.sh warm`, which closes every page. If a
# question is being generated right now — an ai-gw `ask`, a `run.sh read`, any
# script holding a page — that answer would be lost. So before stopping, the
# script asks examples/keepalive/daemon-busy.mjs, which checks two things:
#
#   * the daemon's task spaces: a page held by a running script (a space that
#     merely keeps a warm tab is idle, and `run.sh warm` always leaves one);
#   * ai-gw's run locks: a lock file in --ai-gw-lock-dir ($AI_GW_LOCK_DIR) whose
#     pid is alive, on this host, and not expired is one answer in flight.
#
# Busy means "not now", not "failed": nothing is stopped, the daily stamp is not
# written, and the next tick asks again — so the restart happens on the first
# tick after the runway is clear, and a busy spell never costs the day. A
# changed reason is logged at once; the same reason at most every 30 minutes;
# after --busy-hold it says the restart is being held. --force restarts anyway.
#
# Other rules this script keeps
# ----------------------------
#   * The daily stamp is written only after a restart that actually came back up
#     (probe passes). A failed restart does not mark the day done, because that
#     would silence the retry until tomorrow (audit UB-03).
#   * The loop lock (.state/keepalive.lock) records its owner's pid, and a lock
#     whose owner is still alive is never reclaimed — not even after two hours.
#     A lock is reclaimed when its owner is gone, or when the pid belongs to
#     some other program (the pid was reused); a lock directory that exists
#     without a pid is given a short grace before it is called abandoned
#     (audit UB-02).
#
# Usage
#   daemon-keepalive.sh check     is the daemon answering?   exit 0 up / 3 down
#   daemon-keepalive.sh ensure    check, warm it if it is down
#   daemon-keepalive.sh restart   stop, then warm (also clears a stale socket)
#   daemon-keepalive.sh loop      ensure every --interval, restart once a day
#
# Options (all optional)
#   --tree <dir>            Ultra tree (default: two levels above this script)
#   --state <dir>           state dir (default: $PICKLE_ULTRA_STATE_DIR or <tree>/.state)
#   --interval <sec>        liveness period in loop mode (default 3600)
#   --tick <sec>            loop granularity; the daily restart fires within a tick
#                           of --daily-at (default 60)
#   --daily-at HH:MM        daily restart time, local (default 00:00)
#   --log <file>            log file (default: <state>/keepalive.log)
#   --ai-gw-lock-dir <dir>  ai-gw lock directory to respect before a restart
#                           (default: $AI_GW_LOCK_DIR; empty = no lock check)
#   --busy-hold <sec>       say so when a restart has been held this long by work
#                           in flight (default 3600)
#   --force                 restart even when work is in flight (a human said so)
#   --no-keep               leave idle auto-stop as configured
#   --dry-run               say what would happen, change nothing
#
# Exit codes: 0 ok · 2 bad usage · 3 daemon down (check only) · 4 warm/restart
# failed · 17 no node runtime · 75 another keepalive loop is already running ·
# 76 restart deferred because work is in flight (restart only; --force overrides).
set -uo pipefail

SELF_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
TREE="${PICKLE_ULTRA_TREE:-$(cd -P "$SELF_DIR/../.." >/dev/null 2>&1 && pwd)}"
STATE_OPT=""
INTERVAL=3600
TICK=60
DAILY_AT="00:00"
LOG_OPT=""
AI_GW_LOCK_DIR_OPT="${AI_GW_LOCK_DIR:-}"
BUSY_HOLD=3600
FORCE=0
ADOPT_KEEP=1
DRY_RUN=0
CMD=""

usage() {
  cat <<'USAGE'
usage: daemon-keepalive.sh <check|ensure|restart|loop> [options]

  check    daemon answering on cdp-daemon.sock?  exit 0 up / 3 down (starts nothing)
  ensure   check, and warm it when it is down
  restart  stop, then warm (also clears a stale socket and profile lock);
           deferred while a question is being answered — exit 76
  loop     ensure every --interval, restart once a day at --daily-at

  --tree <dir>            Ultra tree (default: two levels above this script)
  --state <dir>           state dir (default: $PICKLE_ULTRA_STATE_DIR or <tree>/.state)
  --interval <sec>        liveness period in loop mode (default 3600)
  --tick <sec>            loop granularity (default 60)
  --daily-at HH:MM        daily restart time, local (default 00:00)
  --log <file>            log file (default: <state>/keepalive.log)
  --ai-gw-lock-dir <dir>  ai-gw lock directory to respect before a restart
                          (default: $AI_GW_LOCK_DIR; empty = no lock check)
  --busy-hold <sec>       warn when a restart has been held this long (default 3600)
  --force                 restart even while work is in flight
  --no-keep               leave idle auto-stop as configured (default: switch it off
                          on first warm, so "always warm" stays true)
  --dry-run               say what would happen, change nothing

exit: 0 ok · 2 usage · 3 down (check) · 4 warm/restart failed · 17 no node ·
      75 loop already running · 76 restart deferred (work in flight)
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
    --ai-gw-lock-dir) AI_GW_LOCK_DIR_OPT="${2:-}"; shift 2 ;;
    --busy-hold) BUSY_HOLD="${2:-}"; shift 2 ;;
    --force) FORCE=1; shift ;;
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
for n in "$INTERVAL" "$TICK" "$BUSY_HOLD"; do
  case "$n" in ''|*[!0-9]*) echo "daemon-keepalive: --interval/--tick/--busy-hold must be seconds" >&2; exit 2 ;; esac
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
# The busy check lives next to this script, so the pair travels together.
BUSY_HELPER="$SELF_DIR/daemon-busy.mjs"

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
# daemon's own answer — the status object it prints, with daemon=up and a chrome
# field. Nothing is started here — `check` must be able to say "down" without
# quietly becoming the thing that fixes it.
probe_json() {
  [ -S "$SOCK" ] || return 1
  "$NODE" -e '
    const net = require("node:net");
    const s = net.connect(process.argv[1]);
    let buf = "", status = null, done = false;
    const fin = (ok) => {
      if (done) return;
      done = true;
      try { s.destroy(); } catch {}
      if (ok) { process.stdout.write(JSON.stringify(status)); process.exit(0); }
      process.exit(1);
    };
    const t = setTimeout(() => fin(false), 2000);
    const take = (line) => {
      let m; try { m = JSON.parse(line); } catch { return; }
      if (m.type === "out") {
        // The status object is the last JSON line the daemon printed.
        const last = String(m.text == null ? "" : m.text).trim().split("\n").filter(Boolean).pop() || "";
        let st = null; try { st = JSON.parse(last); } catch {}
        if (st && st.daemon === "up" && (st.chrome === "up" || st.chrome === "down")) status = st;
      } else if (m.type === "done") {
        clearTimeout(t);
        fin(Number(m.code || 0) === 0 && status !== null);
      }
    };
    s.on("connect", () => { try { s.write(JSON.stringify({ type: "status" }) + "\n"); } catch { fin(false); } });
    s.on("data", (d) => {
      buf += d;
      let i;
      while ((i = buf.indexOf("\n")) >= 0) {
        const line = buf.slice(0, i); buf = buf.slice(i + 1);
        if (line.trim()) take(line);
      }
    });
    s.on("error", () => { clearTimeout(t); fin(false); });
    s.on("close", () => { clearTimeout(t); fin(false); });
  ' "$SOCK" 2>/dev/null
}

probe() { probe_json >/dev/null 2>&1; }

# What, if anything, is being answered right now. Prints one reason per line and
# returns 0 when there is something to preserve (so `if busy_reason ...` reads as
# "when busy"); returns 1 with nothing on stdout when the runway is clear.
#
# --force answers "nothing" without asking: a human decided.
busy_reason() {
  [ "$FORCE" = 1 ] && return 1
  if [ ! -f "$BUSY_HELPER" ]; then
    printf 'daemon-keepalive: no busy check (%s missing) — the restart is unguarded\n' "$BUSY_HELPER" >&2
    return 1
  fi
  local out rc
  out="$("$NODE" "$BUSY_HELPER" --sock "$SOCK" --lock-dir "$AI_GW_LOCK_DIR_OPT" 2>&1)"; rc=$?
  out="$(printf '%s' "$out" | sed '/^[[:space:]]*$/d')"
  if [ "$rc" -eq 1 ]; then
    printf '%s\n' "$out"
    return 0
  fi
  # Anything else is a diagnostic, not work in flight: say it, do not block.
  [ -n "$out" ] && printf 'daemon-keepalive: busy check: %s\n' "$(printf '%s' "$out" | tr '\n' ';')" >&2
  return 1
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

# One deliberate restart. Three outcomes, because the callers differ:
#   0  stopped and back up   → the day is done
#   1  attempted, not up     → the next tick retries (the day is not done)
#   2  deferred, nothing stopped → work is in flight; try again after it
do_restart() {
  local why
  if why="$(busy_reason)"; then
    log "restart deferred — work in flight: $(printf '%s' "$why" | tr '\n' ';')"
    log "nothing was stopped; the next tick asks again (--force overrides)"
    return 2
  fi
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

# --- the loop lock's owner (UB-02) ------------------------------------------
# The lock is a directory (mkdir is atomic) holding the owner's pid. A lock is
# taken over only when its owner is provably gone: the pid is dead, or it now
# belongs to a process that is not this script (the pid was reused). A pid that
# is alive is never reclaimed for age — a loop may legitimately run for weeks.
lock_pid() { cat "$LOCK_DIR/pid" 2>/dev/null | tr -cd '0-9'; }

lock_owner_alive() {
  local p cmdl
  p="$(lock_pid)"
  [ -n "$p" ] || return 1
  kill -0 "$p" 2>/dev/null || return 1
  # /proc is Linux-only and is a bonus check, not a requirement: when the command
  # line can be read, it must be this script, or the pid was handed to someone else.
  if [ -r "/proc/$p/cmdline" ]; then
    cmdl="$(tr '\0' ' ' <"/proc/$p/cmdline" 2>/dev/null || true)"
    [ -n "$cmdl" ] || return 1   # a zombie: the loop is gone
    case "$cmdl" in *daemon-keepalive*) return 0 ;; *) return 1 ;; esac
  fi
  return 0
}

take_loop_lock() {
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" >"$LOCK_DIR/pid" 2>/dev/null || true
    return 0
  fi
  if lock_owner_alive; then
    log "another keepalive loop is running (pid $(lock_pid), $LOCK_DIR)"
    return 75
  fi
  local old_pid
  old_pid="$(lock_pid)"
  # No pid yet: either a loop that has just created the directory and not yet
  # written its pid (a moment), or a crash between the two. A short grace tells
  # them apart; age alone never takes a lock that has a live owner.
  if [ -z "$old_pid" ] && [ -z "$(find "$LOCK_DIR" -maxdepth 0 -mmin +2 2>/dev/null)" ]; then
    log "another keepalive loop is running ($LOCK_DIR, pid not written yet)"
    return 75
  fi
  log "reclaiming a stale loop lock ($LOCK_DIR$([ -n "$old_pid" ] && printf ', pid %s is gone' "$old_pid"))"
  rm -rf "$LOCK_DIR" 2>/dev/null || true
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" >"$LOCK_DIR/pid" 2>/dev/null || true
    return 0
  fi
  log "another keepalive loop is running"
  return 75
}

# A deferral is logged when it is news: first time, a changed reason, or 30
# minutes later — not once per tick. --busy-hold turns a long hold into a line
# an operator can act on instead of a silent wait.
DEFERRED_AT=0
DEFERRED_REASON=""
DEFERRED_LOGGED=0
note_deferred() {
  local why now_s
  why="$1"; now_s="$(date +%s)"
  [ "$DEFERRED_AT" -gt 0 ] || DEFERRED_AT="$now_s"
  if [ "$why" != "$DEFERRED_REASON" ] || [ $((now_s - DEFERRED_LOGGED)) -ge 1800 ]; then
    log "daily restart waiting — work in flight: $(printf '%s' "$why" | tr '\n' ';')"
    DEFERRED_REASON="$why"; DEFERRED_LOGGED="$now_s"
  fi
  if [ $((now_s - DEFERRED_AT)) -ge "$BUSY_HOLD" ]; then
    log "the daily restart has been held for $((now_s - DEFERRED_AT))s by work in flight (--busy-hold $BUSY_HOLD; --force restarts anyway)"
    DEFERRED_AT="$now_s"
  fi
}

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
    do_restart; rc=$?
    case "$rc" in
      0) [ "$DRY_RUN" = 1 ] || printf '%s\n' "$(today)" >"$DAILY_STAMP" 2>/dev/null || true
         exit 0 ;;
      2) exit 76 ;;
      *) exit 4 ;;
    esac
    ;;
  loop)
    # One loop per state dir. The directory is the lock (mkdir is atomic) and its
    # pid file is how a second loop tells "running" from "abandoned".
    take_loop_lock || exit $?
    cleanup() {
      # Only the owner removes the lock: a loop that lost its lock to a reclaimer
      # must not delete the new owner's directory on the way out.
      if [ "$(lock_pid)" = "$$" ]; then rm -rf "$LOCK_DIR" 2>/dev/null || true; fi
      log "loop stopped"
      exit 0
    }
    trap cleanup INT TERM
    log "loop start interval=${INTERVAL}s tick=${TICK}s daily-at=$DAILY_AT tree=$TREE ai-gw-lock-dir=${AI_GW_LOCK_DIR_OPT:-none}"
    last_check=0
    while :; do
      now="$(date +%s)"
      if [ "$((now - last_check))" -ge "$INTERVAL" ]; then
        ensure_warm || true
        last_check="$(date +%s)"
      fi
      seen="$(cat "$DAILY_STAMP" 2>/dev/null || true)"
      if [ "$(minutes_now)" -ge "$DAILY_MIN" ] && [ "$seen" != "$(today)" ]; then
        if why="$(busy_reason)"; then
          # Answering right now: wait, and leave the stamp alone so the next tick
          # asks again (a restart here would end the answer being written).
          note_deferred "$why"
        else
          do_restart; rc=$?
          if [ "$rc" -eq 0 ]; then
            printf '%s\n' "$(today)" >"$DAILY_STAMP" 2>/dev/null || true
            DEFERRED_AT=0; DEFERRED_REASON=""; DEFERRED_LOGGED=0
          elif [ "$rc" -eq 2 ]; then
            # Work started between the check and the stop; nothing was stopped.
            note_deferred "work started while the restart was being prepared"
          else
            # A failed restart must not mark the day done (UB-03): the next tick
            # tries again instead of waiting until tomorrow.
            log "restart failed — today is not marked done, the next tick retries"
          fi
          last_check="$(date +%s)"
        fi
      fi
      sleep "$TICK"
    done
    ;;
esac
