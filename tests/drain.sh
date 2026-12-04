#!/usr/bin/env bash
# tests/drain.sh — what the runner does between suites so one suite's leftover
# browser cannot break the next one (na9 23차, ported 2026-12-03)
#
#   . tests/drain.sh
#   pu_drain_kind 0 0 121 11   -> leak
#
# Sourced by `tests/run-tests.sh`; kept in its own file so the policy can be
# exercised without a regression run. The numbers are measured on this host, not
# invented:
#
# * 2026-12-03 (port verification, this tree): `guard` finished with
#   chrome_procs=11 chrome_threads=127, `selftest` with 11/126 — and a single-suite
#   invocation left that tree behind for good (the old runner only stopped the
#   previous daemon *before* a hardcoded list of suites, and its `sleep 1` was the
#   whole wait).
# * The host runs under RLIMIT_NPROC=256 and one Chrome tree holds ~128 threads
#   (bin/procs-budget.mjs), so a leftover tree is a quarter of the budget — the
#   next browser suite can fail in pthread_create and look like a product bug.
# * `run.sh stop` on this tree returns only after the daemon and its Chromium are
#   gone (measured 2026-12-03: chrome_procs=0 the moment it returns). 23차's
#   upstream needed a 2 s floor because their stop returned earlier; here the floor
#   is kept at the old `sleep 1` value as a cushion for a loaded host, not because
#   the stop is asynchronous.
#
# What the rule says
#   One thing decides a leak: **more Chrome processes than the suite started
#   with**. One browser tree is ~11 processes and ~128 threads, so a process that
#   was not there before is unmistakable; a thread count is shared with everything
#   else this uid runs, so threads only describe the line.
#
# What 24차 added here (ported 2026-12-04) — the case a count could not see
#   A suite that boots its own temporary state leaves a browser `run.sh stop`
#   cannot reach, and the tree-scoped count above then reads 0: the leak is
#   invisible while it holds a quarter of the thread budget. So the runner also
#   takes the pids of **every** Chrome of this uid at the start of each suite, and
#   what appeared during it is that suite's (`pu_pid_new`) — ended with TERM, then
#   KILL if it is still there, and never anything that was already up.
#
# PU_TEST_DRAIN=0 turns both halves off; PU_TEST_PRESTOP=0 turns only the pre-suite
# stop off.

DRAIN_TREE="${DRAIN_TREE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DRAIN_WAITS=${DRAIN_WAITS:-0}
DRAIN_LEAKS=${DRAIN_LEAKS:-0}
DRAIN_STOPS=${DRAIN_STOPS:-0}
DRAIN_KILLS=${DRAIN_KILLS:-0}
PRE_STOPS=${PRE_STOPS:-0}
DRAIN_LEAKED=${DRAIN_LEAKED:-0}

# Chrome processes of THIS tree — the ones `bin/run.sh stop` is responsible for.
# They are recognised by `--user-data-dir=<state>/profile`, so a browser a suite
# started in its own temporary state is not counted here — that is what
# `pu_chrome_pids_any` + `pu_pid_new` identify instead (na9 24차, ported
# 2026-12-04). A host without python3 reports an empty count, which the rule reads
# as noise rather than as a leak.
DRAIN_STATE="${PICKLE_ULTRA_STATE_DIR:-$DRAIN_TREE/.state}"
pu_chrome_procs() {
  command -v python3 >/dev/null 2>&1 || return 0
  python3 - "$DRAIN_STATE/profile" <<'PY' 2>/dev/null
import os, sys
root = '--user-data-dir=' + sys.argv[1]
try:
    me = os.getuid()
except Exception:
    me = -1
n = 0
for pid in os.listdir('/proc'):
    if not pid.isdigit():
        continue
    try:
        if os.stat('/proc/' + pid).st_uid != me:
            continue
        cmd = open('/proc/' + pid + '/cmdline', 'rb').read().decode('utf-8', 'replace').replace('\0', ' ')
    except Exception:
        continue
    if 'chrome-linux64/chrome' in cmd and root in cmd:
        n += 1
print(n)
PY
}

# The pids of those browsers (the browser process only — its renderers go with it).
pu_chrome_pids() {
  command -v python3 >/dev/null 2>&1 || return 0
  python3 - "$DRAIN_STATE/profile" <<'PY' 2>/dev/null
import os, sys
root = '--user-data-dir=' + sys.argv[1]
try:
    me = os.getuid()
except Exception:
    me = -1
for pid in os.listdir('/proc'):
    if not pid.isdigit():
        continue
    try:
        if os.stat('/proc/' + pid).st_uid != me:
            continue
        cmd = open('/proc/' + pid + '/cmdline', 'rb').read().decode('utf-8', 'replace').replace('\0', ' ')
    except Exception:
        continue
    if 'chrome-linux64/chrome' in cmd and root in cmd:
        print(pid)
PY
}

# Every Chrome of this uid, whatever state directory it runs on (na9 24차, ported
# 2026-12-04). This is the identity a leak needs and a count cannot give: a suite
# that boots its own temporary state leaves a browser `run.sh stop` cannot reach,
# and the tree-scoped probe above then reports 0 — the leak is invisible while it
# holds a quarter of this host's thread budget (measured 2026-12-04: five suites
# here run on `$T/state`). A process that APPEARED while the suite ran is that
# suite's (`pu_pid_new`), so nothing that was already up is ever touched.
pu_chrome_pids_any() {
  command -v python3 >/dev/null 2>&1 || return 0
  python3 - <<'PY' 2>/dev/null
import os
try:
    me = os.getuid()
except Exception:
    me = -1
for pid in os.listdir('/proc'):
    if not pid.isdigit():
        continue
    try:
        if os.stat('/proc/' + pid).st_uid != me:
            continue
        cmd = open('/proc/' + pid + '/cmdline', 'rb').read().decode('utf-8', 'replace').replace('\0', ' ')
    except Exception:
        continue
    if 'chrome-linux64/chrome' in cmd and 'chrome-wrapper' not in cmd:
        print(pid)
PY
}

# pu_pid_new "before" "now" -> the pids in `now` that were not in `before`
# (one line: space separated). A state directory cannot say which browser is the
# one a suite left behind; a process that appeared while the suite ran can.
pu_pid_new() {
  local b=" ${1:-} " n="${2:-}" p out=""
  case "$b" in *[!0-9\ ]*) return 0 ;; esac
  for p in $n; do
    case "$p" in ''|*[!0-9]*) continue ;; esac
    case "$b" in *" $p "*) continue ;; esac
    out="$out $p"
  done
  printf '%s' "${out# }"
}

# drain_kill_cmd SIGNAL pids... — end the pids this run's suite left behind
# (stubbed by the test suite, so no case has to kill a real process).
drain_kill_cmd() {
  local sig="${1:-TERM}"; shift || true
  [ "$#" -gt 0 ] || return 0
  # shellcheck disable=SC2086
  kill "-$sig" $* 2>/dev/null || true
}

# Threads this uid holds — what RLIMIT_NPROC counts. One rule already exists for
# it (bin/procs-budget.mjs); this only reads the number it computed.
pu_host_threads() {
  local node used
  node="$(pu_node 2>/dev/null || true)"
  [ -n "$node" ] || { echo 0; return 0; }
  used="$("$node" "$DRAIN_TREE/bin/procs-budget.mjs" --field 2>/dev/null | sed -n 's/.* used=\([0-9]*\).*/\1/p' | head -1)"
  case "$used" in ''|*[!0-9]*) echo 0 ;; *) echo "$used" ;; esac
}

# pu_drain_extra threads_before threads_now — threads the suite kept (never <0)
pu_drain_extra() {
  local t0="${1:-0}" t1="${2:-0}" extra
  case "$t0" in ''|*[!0-9]*) t0=0 ;; esac
  case "$t1" in ''|*[!0-9]*) t1=0 ;; esac
  extra=$(( t1 - t0 ))
  [ "$extra" -lt 0 ] && extra=0
  echo "$extra"
}

# pu_drain_kind threads_before procs_before threads_now procs_now — leak | noise
# Threads are accepted (and ignored by the rule) so a caller can pass the whole
# observation without deciding anything itself; an unreadable number is noise,
# because a broken probe must not be allowed to stop a browser.
pu_drain_kind() {
  local c0="${2:-0}" c1="${4:-0}"
  case "${1:-0}" in ''|*[!0-9]*) echo noise; return 0 ;; esac
  case "$c0" in ''|*[!0-9]*) echo noise; return 0 ;; esac
  case "${3:-0}" in ''|*[!0-9]*) echo noise; return 0 ;; esac
  case "$c1" in ''|*[!0-9]*) echo noise; return 0 ;; esac
  if [ "$c1" -gt "$c0" ]; then echo leak; return 0; fi
  echo noise
}

pu_drain_floor_ms() { echo "${DRAIN_FLOOR_MS:-1000}"; }
pu_drain_settle_ms() { echo "${DRAIN_SETTLE_MS:-6000}"; }

# pu_drain_wants_prestop leaked procs_now — may the runner stop a browser before
# the next suite starts?
#   leaked    = 1 when a suite in THIS run was already found to leave its browser
#   procs_now = Chrome processes of this uid at that moment
# A browser that was already up when the run started is not answered by "stop it":
# it may be the user's own `run.sh` daemon, and a one-suite invocation must not
# kill it. A leak seen in this run is exactly the case that must not survive into
# the next suite.
pu_drain_wants_prestop() {
  [ "${1:-0}" = 1 ] || return 1
  case "${2:-0}" in ''|*[!0-9]*) return 1 ;; esac
  [ "${2:-0}" -gt 0 ] || return 1
  return 0
}

# The stop: the daemon first (it shuts its browser down cleanly). A suite that killed
# its daemon itself leaves an orphan Chromium that `run.sh stop` can no longer reach —
# measured here 2026-12-03 (`argguard` left 16 processes that survived five stop calls
# and only went away on their own a minute later). That orphan is still this tree's
# browser (same `--user-data-dir`), so it is asked to quit here, and killed if it does
# not: leaving it costs a quarter of this host's thread budget.
drain_stop_cmd() {
  bash "$DRAIN_TREE/bin/run.sh" stop >/dev/null 2>&1 || true
  local pids i
  pids="$(pu_chrome_pids 2>/dev/null | tr '\n' ' ')"
  [ -n "${pids// /}" ] || return 0
  # shellcheck disable=SC2086
  kill $pids 2>/dev/null || true
  for i in $(seq 1 8); do
    sleep 0.25
    [ -z "$(pu_chrome_pids 2>/dev/null | head -1)" ] && return 0
  done
  pids="$(pu_chrome_pids 2>/dev/null | tr '\n' ' ')"
  # shellcheck disable=SC2086
  [ -n "${pids// /}" ] && kill -9 $pids 2>/dev/null || true
  return 0
}

# drain_stop label procs-at-the-start [pids-that-appeared] — stop, then stay
# stopped until the tree is really gone: poll Chrome processes down to what the
# caller started with, and never return before the floor (or before the settle
# budget is spent). The pids are the ones the suite grew (`pu_pid_new`): `run.sh
# stop` cannot reach a browser that belongs to another state directory, so they
# are ended directly — first politely, then with KILL if they are still there,
# and only ever the ones that were not running when the suite began.
drain_stop() { # $1 = label, $2 = chrome procs the caller considers its own start, $3 = new pids
  local label="$1" c0="${2:-0}" extra="${3:-}" c i began waited floor step killed=0
  floor=$(pu_drain_floor_ms); step=$(pu_drain_settle_ms)
  drain_stop_cmd
  if [ -n "${extra// /}" ]; then
    drain_kill_cmd TERM $extra
    DRAIN_KILLS=$((DRAIN_KILLS + 1))
  fi
  began=$(date +%s%N 2>/dev/null || date +%s)
  waited=0; c="$c0"
  for i in $(seq 1 60); do
    sleep 0.25
    c="$(pu_chrome_procs 2>/dev/null || echo 1)"
    case "$c" in ''|*[!0-9]*) c=1 ;; esac
    waited=$(( ( $(date +%s%N 2>/dev/null || date +%s) - began ) / 1000000 ))
    [ "$c" -le "$c0" ] && [ "$waited" -ge "$floor" ] && break
    [ "$waited" -ge "$step" ] && break
  done
  # Still above the start count after the settle budget: the polite signal was not
  # enough. KILL the ones this run grew (never anything that was already up).
  if [ -n "${extra// /}" ] && [ "$c" -gt "$c0" ]; then
    drain_kill_cmd KILL $extra
    for i in $(seq 1 20); do
      sleep 0.15
      c="$(pu_chrome_procs 2>/dev/null || echo 1)"
      case "$c" in ''|*[!0-9]*) c=1 ;; esac
      [ "$c" -le "$c0" ] && break
    done
    killed=1
  fi
  echo "DRAIN $label: run.sh stop → chrome_procs=$c after ${waited}ms (floor ${floor}ms)$([ -n "${extra// /}" ] && echo " ended=\"$extra\"$([ "$killed" = 1 ] && echo ' (KILL)')")"
  [ "$c" -gt "$c0" ] && echo "DRAIN $label: WARN chrome_procs=$c still above $c0 — 다음 스위트가 이 트리 위에서 시작한다"
  return 0
}

# drain_after suite threads-before procs-before [pids-before] — did THAT suite let go?
drain_after() {
  [ "${PU_TEST_DRAIN:-1}" = "0" ] && return 0
  local name="$1" t0="${2:-0}" c0="${3:-0}" p0="${4:-}" have_p0="${4+1}" t c extra i waited begin kind mine
  t="$(pu_host_threads 2>/dev/null || echo 0)"
  c="$(pu_chrome_procs 2>/dev/null || echo 0)"
  # The processes this suite grew, whatever state directory they belong to. Only
  # when the caller passed a starting set: an older 3-argument caller gets the
  # 23차 rule (nothing is guessed), while an EMPTY set (`p0=""`) is a real
  # observation — nothing was running — and every pid now is new.
  mine=""
  [ -n "$have_p0" ] && mine="$(pu_pid_new "$p0" "$(pu_chrome_pids_any 2>/dev/null | tr '\n' ' ')")"
  extra=$(pu_drain_extra "$t0" "$t")
  kind="$(pu_drain_kind "$t0" "$c0" "$t" "$c")"
  [ "$kind" = "noise" ] && [ -z "$mine" ] && return 0
  # Give it a moment to close by itself before stopping it — a suite whose browser
  # is still shutting down is not the same as one that forgot to. Measured here
  # (2026-12-03): `guard` and `selftest` never close theirs (the tree was still
  # there after 5 s), so a 2 s grace is enough to tell the two cases apart without
  # taxing every leaking suite.
  begin=$(date +%s%N 2>/dev/null || date +%s)
  for i in $(seq 1 8); do
    sleep 0.25
    t="$(pu_host_threads 2>/dev/null || echo 0)"
    c="$(pu_chrome_procs 2>/dev/null || echo 0)"
    mine=""
    [ -n "$have_p0" ] && mine="$(pu_pid_new "$p0" "$(pu_chrome_pids_any 2>/dev/null | tr '\n' ' ')")"
    kind="$(pu_drain_kind "$t0" "$c0" "$t" "$c")"
    [ "$kind" = "noise" ] && [ -z "$mine" ] && break
  done
  waited=$(( ( $(date +%s%N 2>/dev/null || date +%s) - begin ) / 1000000 ))
  extra=$(pu_drain_extra "$t0" "$t")
  DRAIN_WAITS=$((DRAIN_WAITS+1))
  if [ "$kind" = "leak" ] || [ -n "$mine" ]; then
    DRAIN_LEAKS=$((DRAIN_LEAKS+1))
    DRAIN_LEAKED=1
    echo "DRAIN $name: chrome_threads_left=$extra chrome_procs_left=$c new_pids=\"${mine:-none}\" after ${waited}ms — 그 스위트의 브라우저가 살아남았다; 지금 멈춘다 (남겨 두면 다음 스위트가 pthread_create EAGAIN 으로 흔들린다)"
    drain_stop "$name" "$c0" "$mine"
    DRAIN_STOPS=$((DRAIN_STOPS+1))
  else
    echo "DRAIN $name: chrome_threads_left=$extra chrome_procs_left=$c (${waited}ms)"
  fi
  return 0
}

# drain_before suite — the same rule on the other side of the boundary. Waiting
# only AFTER a leak is not enough: once the leaked tree is there, every later
# suite starts with it already counted, so "no more than it started with" is
# satisfied while the thread budget is still gone.
drain_before() {
  [ "${PU_TEST_DRAIN:-1}" = "0" ] && return 0
  [ "${PU_TEST_PRESTOP:-1}" = "0" ] && return 0
  local name="$1" c t mine stop=0 have_base="${BASE_CHROME_PIDS+1}"
  c="$(pu_chrome_procs 2>/dev/null || echo 0)"
  mine=""
  [ -n "$have_base" ] && mine="$(pu_pid_new "${BASE_CHROME_PIDS:-}" "$(pu_chrome_pids_any 2>/dev/null | tr '\n' ' ')")"
  pu_drain_wants_prestop "$DRAIN_LEAKED" "$c" && stop=1
  # A browser this run grew is exactly what the stop must answer, even when the
  # tree-scoped count is back to 0 (a suite that ran on its own temporary state).
  [ "${DRAIN_LEAKED:-0}" = 1 ] && [ -n "$mine" ] && stop=1
  [ "$stop" = 1 ] || return 0
  t="$(pu_host_threads 2>/dev/null || echo 0)"
  echo "PRE  $name: chrome_procs=$c new_pids=\"${mine:-none}\" host_threads=$t between suites — 멈추고 기다린 뒤 시작한다"
  drain_stop "$name" 0 "$mine"
  PRE_STOPS=$((PRE_STOPS+1))
  return 0
}
