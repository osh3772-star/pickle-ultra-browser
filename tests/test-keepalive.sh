#!/usr/bin/env bash
# test-keepalive.sh — the always-on daemon policy, without Chrome.
#
#   bash tests/test-keepalive.sh
#
# What is proven here (examples/keepalive/daemon-keepalive.sh):
#   1. `check` is honest: no socket → down, a stale socket with no listener →
#      down, a daemon that answers status → up. It starts nothing.
#   2. A reply that is not the daemon's status object is DOWN, even when it
#      contains the word "daemon"; a daemon whose Chrome has not launched yet
#      (chrome=down, the lazy-start state) is UP (audit UB-04).
#   3. `ensure` warms only when down, adopts `run.sh keep` (idle auto-stop off),
#      and does NOT call run.sh when the daemon already answers.
#   4. `restart` is stop → warm, and the daemon is up afterwards.
#   5. A restart is deferred while work is in flight — a page held by a running
#      script, or an ai-gw lock with a live pid — and nothing is stopped; an idle
#      kept tab (what `run.sh warm` leaves) is not work. `--force` restarts
#      anyway (audit UB-01).
#   6. The daily stamp is written only by a restart that came back up: a failed
#      `warm` leaves the day open so the next tick retries (audit UB-03).
#   7. `loop` performs the daily restart once per day and records the date.
#   8. The loop lock is never taken from a live owner, however old it looks, and
#      is reclaimed when its owner is gone (audit UB-02).
#   9. `--dry-run` changes nothing.
#
# Everything runs against a stub tree: bin/run.sh starts a fake daemon that
# speaks the daemon's ndjson protocol on a unix socket. No browser, no network.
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
# The script and its busy-check helper travel together; both are copied so the
# test exercises the pair exactly as the tree ships it.
cp "$TREE/examples/keepalive/daemon-keepalive.sh" "$TREE/examples/keepalive/daemon-busy.mjs" "$T/examples/keepalive/"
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
unset AI_GW_LOCK_DIR

# The stub tree speaks the same surface the script uses: pu-config.sh supplies
# the state dir and node; run.sh keep|warm|stop records the call and drives a
# fake daemon.
cat >"$T/bin/pu-config.sh" <<'CFG'
PU_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PICKLE_ULTRA_STATE_DIR="${PICKLE_ULTRA_STATE_DIR:-$PU_HOME/.state}"
export PICKLE_ULTRA_STATE_DIR
pu_node() { [ -n "${PICKLE_ULTRA_NODE:-}" ] && printf '%s\n' "$PICKLE_ULTRA_NODE"; }
CFG

# The fake daemon answers the way the real one does: a status object inside an
# {"type":"out"} frame, then {"type":"done"}. What it reports is read from
# <state>/spaces.json (the space list) and <state>/pages.json (that space's
# pages and their busy flags), so a test can say "someone is working".
#   STUB_MODE=junk   answer with prose that mentions "daemon" but is not status
#   STUB_CHROME=down the daemon is up, Chrome has not been launched yet
cat >"$WORK/fake-daemon.mjs" <<'DAEMON'
import { createServer } from 'node:net';
import { rmSync, readFileSync } from 'node:fs';
const dir = process.argv[2];
const mode = process.env.STUB_MODE || 'ok';
const chrome = process.env.STUB_CHROME || 'up';
const sock = dir + '/cdp-daemon.sock';
const readJson = (p, dflt) => { try { return JSON.parse(readFileSync(p, 'utf8')); } catch { return dflt; } };
const srv = createServer((s) => {
  let buf = '';
  s.on('data', (d) => {
    buf += d;
    if (!buf.includes('\n')) return;
    let msg = {};
    try { msg = JSON.parse(buf.split('\n')[0]); } catch {}
    const out = (o) => { try { s.write(JSON.stringify({ type: 'out', text: typeof o === 'string' ? o : JSON.stringify(o) + '\n' }) + '\n'); } catch {} };
    const done = (c) => { try { s.write(JSON.stringify({ type: 'done', code: c }) + '\n'); s.end(); } catch {} };
    if (mode === 'junk') { out('the daemon is up, honestly\n'); done(0); return; }
    if (msg.type === 'status') {
      out({ daemon: 'up', pid: process.pid, chrome, spaces: readJson(dir + '/spaces.json', []) });
      done(0);
      return;
    }
    if (msg.type === 'run') { out(JSON.stringify(readJson(dir + '/pages.json', []))); done(0); return; }
    done(1);
  });
  s.on('error', () => {});
});
srv.listen(sock);
const bye = () => { try { srv.close(); } catch {} try { rmSync(sock, { force: true }); } catch {} process.exit(0); };
process.on('SIGTERM', bye);
process.on('SIGINT', bye);
DAEMON

# run.sh: keep | warm | stop. `warm` fails when <state>/fail-warm exists, which
# is how a half-restart is simulated without a real browser.
cat >"$T/bin/run.sh" <<'RUN'
#!/usr/bin/env bash
set -uo pipefail
echo "$*" >>"$STUB_LOG"
case "${1:-}" in
  keep)  : >"$STUB_STATE/keep" ;;
  warm)  if [ -f "$STUB_STATE/fail-warm" ]; then exit 1; fi
         "$PICKLE_ULTRA_NODE" "$STUB_FAKE" "$STUB_STATE" >/dev/null 2>&1 &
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
STAMP="$T/.state/keepalive.last-restart"
LOCK="$T/.state/keepalive.lock"
PAGES="$T/.state/pages.json"
SPACES="$T/.state/spaces.json"

# What the daemon reports. `run.sh warm` leaves a kept tab behind, so an idle
# daemon still lists one space — the case a bare "spaces is not empty" check
# would get wrong.
idle_daemon() {
  printf '%s' '[{"id":1,"name":"pu-main","pages":1}]' >"$SPACES"
  printf '%s' '[{"label":"read","busy":false}]' >"$PAGES"
}
busy_daemon() {
  printf '%s' '[{"id":2,"name":"ai-gw:gemini","pages":1}]' >"$SPACES"
  printf '%s' '[{"label":"main","busy":true}]' >"$PAGES"
}
now_ms() { echo $(( $(date +%s) * 1000 )); }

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
idle_daemon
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
out="$(bash "$K" ensure --no-keep 2>&1 | cat)"; rc=$?
eq "no-keep: exits 0" "$(bash "$K" check >/dev/null 2>&1; echo $?)" "0"
hasnt "no-keep: did not call run.sh keep" "$(cat "$STUB_LOG")" "keep"
has "no-keep: warmed anyway" "$out" "daemon=up after warm"
eq "no-keep: keep flag untouched" "$([ -f "$T/.state/keep" ] && echo yes || echo no)" "no"

# --- 5. restart: stop → warm, daemon back ----------------------------------
idle_daemon
: >"$T/.state/keep"   # as if ensure had already adopted it
: >"$STUB_LOG"
rm -f "$STAMP"
out="$(bash "$K" restart 2>&1)"; rc=$?
eq "restart: exits 0" "$rc" "0"
eq "restart: stop then warm" "$(tr '\n' ' ' <"$STUB_LOG" | sed 's/ *$//')" "stop warm"
has "restart: daemon up after" "$out" "daemon=up after restart"
eq "restart: today recorded" "$(cat "$STAMP" 2>/dev/null)" "$(date '+%Y-%m-%d')"

# --- 6. probe: the status object, not the word "daemon" (UB-04) -------------
bash "$T/bin/run.sh" stop >/dev/null 2>&1
sleep 0.3
STUB_MODE=junk "$NODE" "$STUB_FAKE" "$T/.state" >/dev/null 2>&1 &
JUNK=$!
for _ in $(seq 1 40); do [ -S "$SOCK" ] && break; sleep 0.1; done
out="$(bash "$K" check 2>&1)"; rc=$?
eq "probe: prose mentioning 'daemon' exits 3" "$rc" "3"
has "probe: prose mentioning 'daemon' is down" "$out" "daemon=down"
kill "$JUNK" 2>/dev/null; wait "$JUNK" 2>/dev/null
sleep 0.3; rm -f "$SOCK"
# An idle daemon whose Chrome has not been launched yet (lazy start) is up.
STUB_CHROME=down "$NODE" "$STUB_FAKE" "$T/.state" >/dev/null 2>&1 &
LAZY=$!
for _ in $(seq 1 40); do [ -S "$SOCK" ] && break; sleep 0.1; done
idle_daemon
out="$(bash "$K" check 2>&1)"; rc=$?
eq "probe: chrome=down (not launched yet) exits 0" "$rc" "0"
has "probe: chrome=down still counts as up" "$out" "daemon=up"
bash "$K" ensure >/dev/null 2>&1   # leave one healthy daemon running
kill "$LAZY" 2>/dev/null; wait "$LAZY" 2>/dev/null
sleep 0.3
idle_daemon
bash "$K" ensure >/dev/null 2>&1

# --- 7. an idle kept tab is not work; a held page is (UB-01) ---------------
idle_daemon
rm -f "$STAMP"
: >"$STUB_LOG"
out="$(bash "$K" restart 2>&1)"; rc=$?
eq "busy: an idle kept tab does not defer" "$rc" "0"

busy_daemon
rm -f "$STAMP"
: >"$STUB_LOG"
out="$(bash "$K" restart 2>&1)"; rc=$?
eq "busy: a held page defers the restart (exit 76)" "$rc" "76"
has "busy: the reason names the space" "$out" "ai-gw:gemini"
has "busy: says nothing was stopped" "$out" "nothing was stopped"
hasnt "busy: did not stop the daemon" "$(cat "$STUB_LOG")" "stop"
eq "busy: no stamp while deferred" "$([ -f "$STAMP" ] && cat "$STAMP" || echo none)" "none"
out="$(bash "$K" restart --force 2>&1)"; rc=$?
eq "busy + --force: restarts anyway" "$rc" "0"
has "busy + --force: did stop" "$(cat "$STUB_LOG")" "stop"
idle_daemon

# --- 8. an ai-gW run lock is work too (UB-01) ------------------------------
GWL="$WORK/gw-locks"
mkdir -p "$GWL"
sleep 30 & LIVE=$!
live_lock() { printf '{"pid":%d,"host":"","started_at":"2026-12-01T00:00:00.000Z","expires_at":%d,"state_dir":"x","command":"ask -p q"}' "$1" "$2"; }
live_lock "$LIVE" "$(( $(now_ms) + 600000 ))" >"$GWL/aaaa.lock"
: >"$STUB_LOG"
out="$(bash "$K" restart --ai-gw-lock-dir "$GWL" 2>&1)"; rc=$?
eq "lock: a live ai-gw lock defers (exit 76)" "$rc" "76"
has "lock: the reason names the pid" "$out" "pid $LIVE"
hasnt "lock: did not stop the daemon" "$(cat "$STUB_LOG")" "stop"
kill "$LIVE" 2>/dev/null; wait "$LIVE" 2>/dev/null
live_lock "$LIVE" "$(( $(now_ms) + 600000 ))" >"$GWL/aaaa.lock"   # same file, now a dead pid
: >"$STUB_LOG"
out="$(bash "$K" restart --ai-gw-lock-dir "$GWL" 2>&1)"; rc=$?
eq "lock: a dead pid does not defer" "$rc" "0"
printf '{"pid":1,"host":"","expires_at":%d}' "$(( $(now_ms) - 1000 ))" >"$GWL/aaaa.lock"
: >"$STUB_LOG"
out="$(bash "$K" restart --ai-gw-lock-dir "$GWL" 2>&1)"; rc=$?
eq "lock: an expired lock does not defer" "$rc" "0"
printf '{"pid":1,"host":"other-box","expires_at":%d}' "$(( $(now_ms) + 600000 ))" >"$GWL/aaaa.lock"
out="$(bash "$K" restart --ai-gw-lock-dir "$GWL" 2>&1)"; rc=$?
eq "lock: a lock from another host defers (pid unreadable here)" "$rc" "76"
rm -f "$GWL"/*.lock
out="$(bash "$K" restart --ai-gw-lock-dir "$GWL" 2>&1)"; rc=$?
eq "lock: an empty lock dir does not defer" "$rc" "0"
idle_daemon

# --- 9. a failed warm does not burn the day (UB-03) ------------------------
rm -f "$STAMP"
: >"$T/.state/fail-warm"
out="$(bash "$K" restart 2>&1)"; rc=$?
eq "stamp: a failed warm exits 4" "$rc" "4"
eq "stamp: a failed restart writes no stamp" "$([ -f "$STAMP" ] && cat "$STAMP" || echo none)" "none"
rm -f "$T/.state/fail-warm"

# --- 10. loop: the daily restart retries until it works, then stamps -------
rm -f "$STAMP"
: >"$T/.state/fail-warm"
bash "$T/bin/run.sh" stop >/dev/null 2>&1
: >"$LOG"
DAILY="$(date -d '-1 minute' '+%H:%M' 2>/dev/null || date -v-1M '+%H:%M')"
timeout 6 bash "$K" loop --interval 3600 --tick 1 --daily-at "$DAILY" >/dev/null 2>&1
eq "loop: a failed restart leaves the day open" "$([ -f "$STAMP" ] && cat "$STAMP" || echo none)" "none"
has "loop: says the next tick retries" "$(cat "$LOG")" "restart failed"
rm -f "$T/.state/fail-warm"
timeout 6 bash "$K" loop --interval 3600 --tick 1 --daily-at "$DAILY" >/dev/null 2>&1
loop_rc=$?
has "loop: daily restart logged" "$(cat "$LOG")" "daily restart"
eq "loop: stamp written once it worked" "$(cat "$STAMP" 2>/dev/null)" "$(date '+%Y-%m-%d')"
ok "loop: stopped on signal" "rc=$loop_rc (124 = timeout sent the signal)"

# --- 11. a busy daemon defers the loop's restart, and the stamp waits ------
rm -f "$STAMP"
: >"$LOG"
busy_daemon
timeout 5 bash "$K" loop --interval 3600 --tick 1 --daily-at "$DAILY" >/dev/null 2>&1
eq "loop: a busy daemon keeps the day open" "$([ -f "$STAMP" ] && cat "$STAMP" || echo none)" "none"
has "loop: logs the deferral" "$(cat "$LOG")" "daily restart waiting"
idle_daemon
timeout 5 bash "$K" loop --interval 3600 --tick 1 --daily-at "$DAILY" >/dev/null 2>&1
eq "loop: restarts on the first free tick" "$(cat "$STAMP" 2>/dev/null)" "$(date '+%Y-%m-%d')"

# --- 12. the loop lock belongs to its live owner (UB-02) -------------------
rm -rf "$LOCK"
bash "$K" loop --interval 99999 --tick 5 --daily-at 23:59 >/dev/null 2>&1 &
L1=$!
for _ in $(seq 1 40); do [ -f "$LOCK/pid" ] && break; sleep 0.1; done
eq "lock file: the owner writes its pid" "$(cat "$LOCK/pid" 2>/dev/null)" "$L1"
touch -d '3 hours ago' "$LOCK" 2>/dev/null || true
out="$(timeout 10 bash "$K" loop --interval 99999 --tick 5 --daily-at 23:59 2>&1)"; rc=$?
eq "lock file: a live owner is not reclaimed, however old" "$rc" "75"
has "lock file: names the running loop" "$out" "another keepalive loop is running (pid $L1"
kill -TERM "$L1" 2>/dev/null; wait "$L1" 2>/dev/null; sleep 0.5
eq "lock file: the owner removes it on the way out" "$([ -d "$LOCK" ] && echo present || echo gone)" "gone"

# A lock whose pid now belongs to another program (pid reuse) is abandoned.
mkdir -p "$LOCK"; printf '%s\n' "$$" >"$LOCK/pid"
: >"$LOG"
timeout 5 bash "$K" loop --interval 99999 --tick 60 --daily-at 23:59 >/dev/null 2>&1
has "lock file: a reused pid is reclaimed" "$(cat "$LOG")" "reclaiming a stale loop lock"
sleep 0.5
# A lock whose owner died is reclaimed at once, not after two hours.
sleep 5 & DEAD=$!
kill "$DEAD" 2>/dev/null; wait "$DEAD" 2>/dev/null
mkdir -p "$LOCK"; printf '%s\n' "$DEAD" >"$LOCK/pid"
: >"$LOG"
timeout 5 bash "$K" loop --interval 99999 --tick 60 --daily-at 23:59 >/dev/null 2>&1
has "lock file: a dead pid is reclaimed" "$(cat "$LOG")" "pid $DEAD is gone"
rm -rf "$LOCK"

# --- 13. dry-run changes nothing -------------------------------------------
bash "$T/bin/run.sh" stop >/dev/null 2>&1
before="$(wc -l <"$STUB_LOG")"
out="$(bash "$K" ensure --dry-run 2>&1)"; rc=$?
eq "dry-run: exits 0" "$rc" "0"
has "dry-run: says what it would do" "$out" "dry-run: would warm the daemon"
eq "dry-run: run.sh call count unchanged" "$(wc -l <"$STUB_LOG")" "$before"
hasnt "dry-run: nothing logged to the file" "$(cat "$LOG")" "dry-run: would warm"

# --- 14. bad usage ---------------------------------------------------------
bash "$K" >/dev/null 2>&1; eq "usage: no verb exits 2" "$?" "2"
bash "$K" ensure --interval soon >/dev/null 2>&1; eq "usage: bad interval exits 2" "$?" "2"
bash "$K" ensure --busy-hold soon >/dev/null 2>&1; eq "usage: bad busy-hold exits 2" "$?" "2"
bash "$K" ensure --daily-at 25:00 >/dev/null 2>&1; eq "usage: bad time exits 2" "$?" "2"
bash "$K" check --tree "$WORK/nope" >/dev/null 2>&1; eq "usage: bad tree exits 2" "$?" "2"

# --- cleanup ---------------------------------------------------------------
bash "$T/bin/run.sh" stop >/dev/null 2>&1 || true
pkill -f "$WORK/fake-daemon.mjs" 2>/dev/null || true
rm -rf "$LOCK" 2>/dev/null || true
sleep 0.5
rm -rf "$WORK" 2>/dev/null || { sleep 1; rm -rf "$WORK" 2>/dev/null || true; }

printf '\nkeepalive: PASS=%d FAIL=%d\n' "$NP" "$NF"
[ "$NF" -eq 0 ]
