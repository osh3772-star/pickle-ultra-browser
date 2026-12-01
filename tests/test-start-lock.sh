#!/usr/bin/env bash
# test-start-lock.sh — P-54: a client that is STARTING the daemon keeps its start
# lock fresh, so a second client cannot read a live start as stale and start a
# second daemon on the same socket and profile.
#
# Offline: no Chrome and no real daemon. tests/cdp-client.mjs is copied into a
# stub tree whose cdp-daemon.mjs binds the socket only after a delay, so the
# start-lock window can be made long on purpose; the stub answers one request
# and exits. Nothing here touches the caller's state directory.
#
# What it proves:
#   1. while a client starts the daemon it HOLDS the lock (a second client is
#      made to wait, not to start);
#   2. the lock's age never reaches the 15s stale rule while it is held — the
#      mtime is refreshed (heartbeat), measured over a 5s start;
#   3. the lock is removed when the client is done, and exactly one daemon was
#      started;
#   4. a lock left by a DEAD starter (mtime 20s old, no process) is still taken
#      — the heartbeat must not make an abandoned lock un-stealable;
#   5. two clients asking at once still produce one start;
#   6. both files that take daemon.start.lock keep it fresh (source lock, so the
#      two do not drift apart again).
#
# Port note (na9 17차 review): upstream's comment names its own 13차 round for
# vault-login's heartbeat; in this tree the refresh arrived with the same file
# (bin/vault-login.mjs, `i % 4 === 0`), so case 6 compares the two files here.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-start-lock: node not found" >&2; exit 1; }

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-24s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-24s %s\n' "$1" "$2"; }
T="$(mktemp -d "${TMPDIR:-/tmp}/lockstart-XXXXXX")" || exit 1
PIDS=""
cleanup() {
  for p in $PIDS; do kill "$p" 2>/dev/null; done
  rm -rf "$T" 2>/dev/null
}
trap cleanup EXIT

STUBDIR="$T/tree/bin"
mkdir -p "$STUBDIR"
cp "$TREE/bin/cdp-client.mjs" "$STUBDIR/cdp-client.mjs"
cat > "$STUBDIR/cdp-daemon.mjs" <<'STUB'
// Stub daemon for test-start-lock.sh: binds the socket after STUB_DELAY_MS,
// appends one line per START to STUB_LOG, answers one request, exits.
import { createServer } from 'node:net';
import { appendFileSync } from 'node:fs';
const STATE = process.env.PICKLE_ULTRA_STATE_DIR;
const LOG = process.env.STUB_LOG;
const SOCK = STATE + '/cdp-daemon.sock';
appendFileSync(LOG, 'SPAWN\n');
setTimeout(() => {
  const srv = createServer((s) => {
    s.on('error', () => {});
    let buf = '';
    s.on('data', (c) => {
      buf += c;
      if (buf.indexOf('\n') < 0) return;
      s.write(JSON.stringify({ type: 'out', text: 'stub ok\n' }) + '\n');
      s.write(JSON.stringify({ type: 'done', code: 0 }) + '\n');
      s.end();
    });
  });
  srv.on('error', (e) => {
    appendFileSync(LOG, 'BINDERR ' + String((e && e.code) || e) + '\n');
    process.exit(1);
  });
  srv.listen(SOCK, () => {
    // Serve a second client that is still waiting, then leave: the client probes
    // the socket with connect-then-destroy, so the listener must outlive the
    // first answer or the waiter would look like a starter again.
    setTimeout(() => process.exit(0), 6000);
  });
}, Number(process.env.STUB_DELAY_MS || 6000));
STUB
printf 'console.log("probe")\n' > "$T/probe.js"

# bg_client <state> <log> <out> <err> -> starts a client in the background and
# remembers its pid (LAST_PID); the caller waits on that pid.
bg_client() {
  PICKLE_ULTRA_STATE_DIR="$1" STUB_LOG="$2" "$NODE" "$STUBDIR/cdp-client.mjs" \
    < "$T/probe.js" > "$3" 2> "$4" &
  LAST_PID=$!
  PIDS="$PIDS $LAST_PID"
}
# fg_client <state> <log> <out> <err> -> runs one client to completion (LAST_RC).
fg_client() {
  PICKLE_ULTRA_STATE_DIR="$1" STUB_LOG="$2" "$NODE" "$STUBDIR/cdp-client.mjs" \
    < "$T/probe.js" > "$3" 2> "$4"
  LAST_RC=$?
}
# spawns <log> -> how many daemons the stub tree started
spawns() { local n; n="$(grep -c '^SPAWN$' "$1" 2>/dev/null || true)"; printf '%s' "${n:-0}"; }

# ---------------------------------------------------------------- 1-3: one slow start
S1="$T/s1"; L1="$T/l1.log"
export STUB_DELAY_MS=6000
bg_client "$S1" "$L1" "$T/c1.out" "$T/c1.err"
P1="$LAST_PID"
for _ in $(seq 1 40); do [ -d "$S1/daemon.start.lock" ] && break; sleep 0.1; done
if [ -d "$S1/daemon.start.lock" ]; then
  ok lock-held "the lock exists while the daemon is starting"
else
  no lock-held "never saw the lock; err=$(head -c 200 "$T/c1.err")"
fi
MAXAGE=$(
python3 - "$S1/daemon.start.lock" <<'PY'
import os, sys, time
p = sys.argv[1]
mx = 0.0
for _ in range(26):
    try:
        st = os.stat(p)
    except OSError:
        break
    mx = max(mx, time.time() - st.st_mtime)
    time.sleep(0.2)
print(int(mx * 1000))
PY
)
if [ "${MAXAGE:-99999}" -lt 3500 ]; then
  ok lock-fresh "the held lock was never older than ${MAXAGE}ms (stale rule is 15000ms)"
else
  no lock-fresh "the held lock reached ${MAXAGE}ms of age — a second client would steal it at 15000ms"
fi
wait "$P1"; RC1=$?
if [ "$RC1" = 0 ] && grep -q 'stub ok' "$T/c1.out"; then
  ok client-ok "the client finished its request after a slow start"
else
  no client-ok "rc=$RC1 out=$(head -c 200 "$T/c1.out") err=$(head -c 200 "$T/c1.err")"
fi
N1="$(spawns "$L1")"
if [ "$N1" = 1 ] && [ ! -d "$S1/daemon.start.lock" ]; then
  ok one-start-lock-gone "one daemon started and the lock was removed"
else
  no one-start-lock-gone "spawns=$N1 lock=$( [ -d "$S1/daemon.start.lock" ] && echo left || echo gone ) log=$(tr '\n' ' ' < "$L1" 2>/dev/null | head -c 200)"
fi

# ---------------------------------------------------------------- 4: a dead starter's lock is still stale
S2="$T/s2"; L2="$T/l2.log"
mkdir -p "$S2/daemon.start.lock"
python3 - "$S2/daemon.start.lock" <<'PY'
import os, sys, time
t = time.time() - 20
os.utime(sys.argv[1], (t, t))
PY
STUB_DELAY_MS=200 fg_client "$S2" "$L2" "$T/c2.out" "$T/c2.err"
RC2="$LAST_RC"
N2="$(spawns "$L2")"
if [ "$RC2" = 0 ] && [ "$N2" = 1 ] && [ ! -d "$S2/daemon.start.lock" ]; then
  ok stale-taken "a 20s-old lock from a dead starter was taken and cleaned up"
else
  no stale-taken "rc=$RC2 spawns=$N2 lock=$( [ -d "$S2/daemon.start.lock" ] && echo left || echo gone ) err=$(head -c 200 "$T/c2.err")"
fi

# ---------------------------------------------------------------- 5: two clients, one start
S3="$T/s3"; L3="$T/l3.log"
export STUB_DELAY_MS=2000
bg_client "$S3" "$L3" "$T/c3.out" "$T/c3.err"
P3="$LAST_PID"
sleep 0.4
bg_client "$S3" "$L3" "$T/c4.out" "$T/c4.err"
P4="$LAST_PID"
wait "$P3"; RC3=$?
wait "$P4"; RC4=$?
N3="$(spawns "$L3")"
if [ "$RC3" = 0 ] && [ "$RC4" = 0 ] && [ "$N3" = 1 ]; then
  ok two-clients-one-start "two clients, one daemon start"
else
  no two-clients-one-start "rc=$RC3/$RC4 spawns=$N3 log=$(tr '\n' ' ' < "$L3" 2>/dev/null | head -c 200)"
fi

# ---------------------------------------------------------------- 6: both lock holders refresh (source lock)
HB_C="$(grep -c 'utimesSync' "$TREE/bin/cdp-client.mjs" 2>/dev/null || true)"; HB_C="${HB_C:-0}"
HB_V="$(grep -c 'utimesSync' "$TREE/bin/vault-login.mjs" 2>/dev/null || true)"; HB_V="${HB_V:-0}"
if [ "${HB_C:-0}" -ge 1 ] && [ "${HB_V:-0}" -ge 1 ]; then
  ok lock-parity "both holders refresh the lock: cdp-client=$HB_C vault-login=$HB_V"
else
  no lock-parity "a holder does not refresh: cdp-client=$HB_C vault-login=$HB_V"
fi

echo "----"
echo "test-start-lock: PASS=$NP FAIL=$NF"
[ "$NF" -eq 0 ]
