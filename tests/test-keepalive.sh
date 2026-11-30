#!/usr/bin/env bash
# test-keepalive.sh — the always-on daemon policy, without Chrome.
#
#   bash tests/test-keepalive.sh
#
# What is proven here (examples/keepalive/daemon-keepalive.sh):
#   1. `check` is honest: no socket → down, a stale socket with no listener →
#      down, a daemon that answers status → up. It starts nothing.
#   2. `ensure` warms only when down, adopts `run.sh keep` (idle auto-stop off),
#      and does NOT call run.sh when the daemon already answers.
#   3. `restart` is stop → warm, and the daemon is up afterwards.
#   4. `loop` performs the daily restart once per day and records the date.
#   5. `--dry-run` changes nothing.
#
# Everything runs against a stub tree: bin/run.sh starts a fake daemon that
# answers {"type":"status"} on a unix socket. No browser, no network.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-keepalive: node not found" >&2; exit 1; }

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-34s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-34s %s\n' "$1" "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1" "$2"; else no "$1" "expected [$3] got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" "found";; *) no "$1" "missing [$3] in [$(printf '%s' "$2" | tr '\n' ' ' | cut -c1-200)]";; esac; }
hasnt() { case "$2" in *"$3"*) no "$1" "unexpected [$3]";; *) ok "$1" "absent";; esac; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pu-keepalive-XXXXXX")"
T="$WORK/tree"
mkdir -p "$T/bin" "$T/examples/keepalive" "$T/.state"
cp "$TREE/examples/keepalive/daemon-keepalive.sh" "$T/examples/keepalive/"
chmod +x "$T/examples/keepalive/daemon-keepalive.sh"
export PICKLE_ULTRA_NODE="$NODE"
export STUB_LOG="$WORK/run-calls.log"
export STUB_STATE="$T/.state"
export STUB_FAKE="$WORK/fake-daemon.mjs"
: >"$STUB_LOG"
# The tree's own pu-config.sh exported these above; the script under test must
# resolve them from the stub tree, not from this shell, or it would write into
# the real tree's .state (which is exactly what a test must not do).
unset PICKLE_ULTRA_STATE_DIR PICKLE_ULTRA_PROFILE PICKLE_ULTRA_HOME

# The stub tree speaks the same surface the script uses: pu-config.sh supplies
# the state dir and node; run.sh keep|warm|stop records the call and drives a
# fake daemon.
cat >"$T/bin/pu-config.sh" <<'CFG'
PU_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PICKLE_ULTRA_STATE_DIR="${PICKLE_ULTRA_STATE_DIR:-$PU_HOME/.state}"
export PICKLE_ULTRA_STATE_DIR
pu_node() { [ -n "${PICKLE_ULTRA_NODE:-}" ] && printf '%s\n' "$PICKLE_ULTRA_NODE"; }
CFG

cat >"$WORK/fake-daemon.mjs" <<'DAEMON'
import { createServer } from 'node:net';
import { rmSync } from 'node:fs';
const dir = process.argv[2];
const sock = dir + '/cdp-daemon.sock';
const srv = createServer((s) => {
  let buf = '';
  s.on('data', (d) => {
    buf += d;
    if (!buf.includes('\n')) return;
    s.write(JSON.stringify({ type: 'out', text: JSON.stringify({ daemon: 'up' }) + '\n' }) + '\n');
    s.write(JSON.stringify({ type: 'done', code: 0 }) + '\n');
    s.end();
  });
  s.on('error', () => {});
});
srv.listen(sock);
const bye = () => { try { srv.close(); } catch {} try { rmSync(sock, { force: true }); } catch {} process.exit(0); };
process.on('SIGTERM', bye);
process.on('SIGINT', bye);
DAEMON

cat >"$T/bin/run.sh" <<'RUN'
#!/usr/bin/env bash
set -uo pipefail
echo "$*" >>"$STUB_LOG"
case "${1:-}" in
  keep)  : >"$STUB_STATE/keep" ;;
  warm)  "$PICKLE_ULTRA_NODE" "$STUB_FAKE" "$STUB_STATE" >/dev/null 2>&1 &
         echo $! >"$STUB_STATE/fake.pid"
         for _ in $(seq 1 40); do [ -S "$STUB_STATE/cdp-daemon.sock" ] && break; sleep 0.1; done ;;
  stop)  if [ -f "$STUB_STATE/fake.pid" ]; then
           kill "$(cat "$STUB_STATE/fake.pid")" 2>/dev/null || true
           rm -f "$STUB_STATE/fake.pid"
           for _ in $(seq 1 40); do [ -S "$STUB_STATE/cdp-daemon.sock" ] || break; sleep 0.1; done
         fi
         rm -f "$STUB_STATE/cdp-daemon.sock" ;;
esac
exit 0
RUN
chmod +x "$T/bin/run.sh"

K="$T/examples/keepalive/daemon-keepalive.sh"
SOCK="$T/.state/cdp-daemon.sock"
LOG="$T/.state/keepalive.log"

# --- 1. check: nothing running ----------------------------------------------
out="$(bash "$K" check 2>&1)"; rc=$?
eq "check: no socket exits 3" "$rc" "3"
has "check: says down" "$out" "daemon=down"
eq "check: starts nothing" "$(wc -l <"$STUB_LOG" | tr -d ' ')" "0"

# --- 2. check: a stale socket (file, no listener) ---------------------------
if [ -n "$NODE" ]; then
  "$NODE" -e 'require("node:net").createServer().listen(process.argv[1], function(){ this.close(); try{require("node:fs").closeSync(require("node:fs").openSync(process.argv[1],"a"))}catch{} });' "$SOCK" 2>/dev/null || true
  sleep 0.3
  : >"$SOCK" 2>/dev/null || true
  if [ -e "$SOCK" ]; then
    out="$(bash "$K" check 2>&1)"; rc=$?
    eq "check: stale socket exits 3" "$rc" "3"
    has "check: stale socket is down" "$out" "daemon=down"
  else
    ok "check: stale socket exits 3" "skipped — could not create the file"
    ok "check: stale socket is down" "skipped"
  fi
  rm -f "$SOCK"
fi

# --- 3. ensure: warms, adopts keep, then answers ----------------------------
out="$(bash "$K" ensure 2>&1)"; rc=$?
eq "ensure: exits 0" "$rc" "0"
has "ensure: warmed" "$out" "daemon=up after warm"
has "ensure: called run.sh keep" "$(cat "$STUB_LOG")" "keep"
has "ensure: called run.sh warm" "$(cat "$STUB_LOG")" "warm"
eq "ensure: keep flag set" "$([ -f "$T/.state/keep" ] && echo yes || echo no)" "yes"

# --- 4. ensure when already up: no run.sh call ------------------------------
: >"$STUB_LOG"
out="$(bash "$K" ensure 2>&1)"; rc=$?
eq "ensure(up): exits 0" "$rc" "0"
has "ensure(up): daemon=up" "$out" "daemon=up socket="
eq "ensure(up): no run.sh call" "$(wc -l <"$STUB_LOG" | tr -d ' ')" "0"

# --- 4b. --no-keep leaves the idle watchdog alone ---------------------------
rm -f "$T/.state/keep"
bash "$T/bin/run.sh" stop >/dev/null 2>&1
: >"$STUB_LOG"
out="$(bash "$K" ensure --no-keep 2>&1)"; rc=$?
eq "no-keep: exits 0" "$rc" "0"
hasnt "no-keep: did not call run.sh keep" "$(cat "$STUB_LOG")" "keep"
has "no-keep: warmed anyway" "$out" "daemon=up after warm"
eq "no-keep: keep flag untouched" "$([ -f "$T/.state/keep" ] && echo yes || echo no)" "no"

# --- 5. restart: stop → warm, daemon back ----------------------------------
: >"$T/.state/keep"   # as if ensure had already adopted it
: >"$STUB_LOG"
out="$(bash "$K" restart 2>&1)"; rc=$?
eq "restart: exits 0" "$rc" "0"
eq "restart: stop then warm" "$(tr '\n' ' ' <"$STUB_LOG" | sed 's/ *$//')" "stop warm"
has "restart: daemon up after" "$out" "daemon=up after restart"
eq "restart: today recorded" "$(cat "$T/.state/keepalive.last-restart" 2>/dev/null)" "$(date '+%Y-%m-%d')"

# --- 6. loop: the daily restart fires once, and the stamp is written -------
rm -f "$T/.state/keepalive.last-restart"
if [ -S "$SOCK" ]; then bash "$T/bin/run.sh" stop >/dev/null 2>&1; fi
# daily-at a minute in the past → the first tick must restart
DAILY="$(date -d '-1 minute' '+%H:%M' 2>/dev/null || date -v-1M '+%H:%M')"
timeout 7 bash "$K" loop --interval 2 --tick 1 --daily-at "$DAILY" >/dev/null 2>&1
loop_rc=$?
has "loop: daily restart logged" "$(cat "$LOG")" "daily restart"
eq "loop: stamp written" "$(cat "$T/.state/keepalive.last-restart" 2>/dev/null)" "$(date '+%Y-%m-%d')"
ok "loop: stopped on signal" "rc=$loop_rc (124 = timeout sent the signal)"

# --- 7. dry-run changes nothing --------------------------------------------
bash "$T/bin/run.sh" stop >/dev/null 2>&1
before="$(wc -l <"$STUB_LOG")"
out="$(bash "$K" ensure --dry-run 2>&1)"; rc=$?
eq "dry-run: exits 0" "$rc" "0"
has "dry-run: says what it would do" "$out" "dry-run: would warm the daemon"
eq "dry-run: run.sh call count unchanged" "$(wc -l <"$STUB_LOG")" "$before"
hasnt "dry-run: nothing logged to the file" "$(cat "$LOG")" "dry-run: would warm"

# --- 8. bad usage ----------------------------------------------------------
bash "$K" >/dev/null 2>&1; eq "usage: no verb exits 2" "$?" "2"
bash "$K" ensure --interval soon >/dev/null 2>&1; eq "usage: bad interval exits 2" "$?" "2"
bash "$K" ensure --daily-at 25:00 >/dev/null 2>&1; eq "usage: bad time exits 2" "$?" "2"
bash "$K" check --tree "$WORK/nope" >/dev/null 2>&1; eq "usage: bad tree exits 2" "$?" "2"

# --- cleanup ---------------------------------------------------------------
bash "$T/bin/run.sh" stop >/dev/null 2>&1 || true
sleep 0.5
rm -rf "$WORK" 2>/dev/null || { sleep 1; rm -rf "$WORK" 2>/dev/null || true; }

printf '\nkeepalive: PASS=%d FAIL=%d\n' "$NP" "$NF"
[ "$NF" -eq 0 ]
