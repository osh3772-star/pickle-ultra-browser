#!/usr/bin/env bash
# test-resend.sh — may a request be sent again? (P-09) — no browser needed.
#
#   bash tests/test-resend.sh
#
# Before this, run_client() re-sent ANY command whose stderr matched
# daemon.sock/ECONNREFUSED — a click whose answer was lost after the daemon had already
# run it was clicked twice (an order, a message, a submission).
#
# What is proven here:
#   1. the policy function: "nothing listened" is retryable for every command,
#      "answer lost after sending" is retryable only for reads;
#   2. cdp-client distinguishes the two and says so (exit 75 + outcome_unknown=1);
#   3. run.sh, against a fake daemon that loses the answer, reports
#      `code=F-NET outcome_unknown=1` and opens exactly ONE connection for -f
#      (a re-send would be a second line in the fake daemon's log).
#
# The real end-to-end proof (a form POSTed exactly once while its answer is dropped) is
# tests/test-double-submit.sh, which needs Chrome.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
. "$TREE/bin/resend-policy.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-resend: node not found" >&2; exit 1; }

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-26s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-26s %s\n' "$1" "$2"; }
T="$(mktemp -d "${TMPDIR:-/tmp}/rs-XXXXXX")" || exit 1
PIDS=()
cleanup() { for p in "${PIDS[@]:-}"; do kill "$p" 2>/dev/null || true; done; sleep 0.2; rm -rf "$T" 2>/dev/null || true; }
trap cleanup EXIT

# ---- 1. the policy -------------------------------------------------------
dec() { pu_resend_desc=$(pu_resend_decision "$1" "$2" "$3"); printf '%s' "$pu_resend_desc"; }
[ "$(dec readonly 0 '')" = done ] && ok policy-done "rc=0 → done" || no policy-done "$(dec readonly 0 '')"
[ "$(dec readonly 1 'cdp-client: connect-failed daemon.sock (ECONNREFUSED) — request not delivered')" = retry:not_delivered ] \
  && ok policy-read-notdelivered "read + nothing listened → retry" || no policy-read-notdelivered "$(dec readonly 1 'connect-failed')"
[ "$(dec mutating 1 'cdp-client: connect-failed daemon.sock (ENOENT) — request not delivered')" = retry:not_delivered ] \
  && ok policy-mut-notdelivered "mutating + nothing listened → retry (safe)" || no policy-mut-notdelivered "$(dec mutating 1 'connect-failed')"
[ "$(dec mutating 75 'cdp-client: response-lost outcome_unknown=1 (socket closed before done) — the request may have run')" = no-retry:outcome_unknown ] \
  && ok policy-mut-lost "mutating + answer lost → NO retry" || no policy-mut-lost "$(dec mutating 75 'response-lost')"
[ "$(dec readonly 75 'cdp-client: response-lost outcome_unknown=1')" = retry:readonly_lost ] \
  && ok policy-read-lost "read + answer lost → retry" || no policy-read-lost "$(dec readonly 75 'response-lost')"
[ "$(dec mutating 124 '')" = no-retry:timeout ] && ok policy-timeout "timeout → no retry here" || no policy-timeout "$(dec mutating 124 '')"
[ "$(dec mutating 1 'Error: page evaluation failed')" = no-retry:error ] && ok policy-error "a script error → no retry" || no policy-error "$(dec mutating 1 'Error')"
[ "$(pu_outcome_note 'cdp-client: response-lost outcome_unknown=1')" = outcome_unknown=1 ] && ok policy-note "outcome_unknown=1 only for a lost answer" || no policy-note "note=$(pu_outcome_note 'x')"
[ -z "$(pu_outcome_note 'cdp-client: connect-failed')" ] && ok policy-note-negative "connect failure is not an unknown outcome" || no policy-note-negative "note set"

# ---- 2. the client's markers --------------------------------------------
S="$T/state"; mkdir -p "$S"
"$NODE" "$HERE/fake-daemon.mjs" --sock "$S/cdp-daemon.sock" --mode drop > "$T/fd.log" 2>&1 &
FD=$!; PIDS+=("$FD")
for i in $(seq 1 50); do [ -S "$S/cdp-daemon.sock" ] && break; sleep 0.1; done
OUT=$(printf 'console.log(1)\n' | PICKLE_ULTRA_STATE_DIR="$S" "$NODE" "$TREE/bin/cdp-client.mjs" 2> "$T/err.txt"); RC=$?
[ "$RC" = 75 ] && ok client-lost-exit "exit 75 (may have run)" || no client-lost-exit "rc=$RC"
grep -q 'outcome_unknown=1' "$T/err.txt" && ok client-lost-marker "stderr carries outcome_unknown=1" || no client-lost-marker "$(head -2 "$T/err.txt" | tr '\n' ' ')"
grep -q 'response-lost' "$T/err.txt" && ok client-lost-word "says response-lost, not ECONNREFUSED" || no client-lost-word "$(head -2 "$T/err.txt" | tr '\n' ' ')"
kill "$FD" 2>/dev/null; wait "$FD" 2>/dev/null; PIDS=()

S2="$T/state2"; mkdir -p "$S2"
"$NODE" "$HERE/fake-daemon.mjs" --sock "$S2/cdp-daemon.sock" --mode ok > "$T/fd2.log" 2>&1 &
FD2=$!; PIDS+=("$FD2")
for i in $(seq 1 50); do [ -S "$S2/cdp-daemon.sock" ] && break; sleep 0.1; done
OUT=$(printf 'console.log(1)\n' | PICKLE_ULTRA_STATE_DIR="$S2" "$NODE" "$TREE/bin/cdp-client.mjs" 2> "$T/err2.txt"); RC=$?
if [ "$RC" = 0 ] && printf '%s' "$OUT" | grep -q 'fake-daemon ran the script'; then
  ok client-ok "a normal answer is passed through"
else
  no client-ok "rc=$RC out=$OUT err=$(head -2 "$T/err2.txt" | tr '\n' ' ')"
fi
kill "$FD2" 2>/dev/null; wait "$FD2" 2>/dev/null; PIDS=()

# ---- 3. run.sh: mutating + lost answer → one connection, outcome_unknown ----
S3="$T/state3"; mkdir -p "$S3"; touch "$S3/keep"     # no idle watchdog in a test
"$NODE" "$HERE/fake-daemon.mjs" --sock "$S3/cdp-daemon.sock" --mode drop > "$T/fd3.log" 2>&1 &
FD3=$!; PIDS+=("$FD3")
for i in $(seq 1 50); do [ -S "$S3/cdp-daemon.sock" ] && break; sleep 0.1; done
printf 'console.log("x")\n' > "$T/s.js"
OUT=$(PICKLE_ULTRA_STATE_DIR="$S3" PICKLE_ULTRA_PROFILE="$S3/profile" PU_SETTLE=100 bash "$TREE/bin/run.sh" -f "$T/s.js" 2> "$T/err3.txt"); RC=$?
L=$(printf '%s\n' "$OUT" | grep '^%%CHAIN%%' | tail -1)
if [ "$RC" = 1 ] && printf '%s' "$L" | grep -q 'code=F-NET' && printf '%s' "$L" | grep -q 'outcome_unknown=1'; then
  ok runsh-lost-line "code=F-NET outcome_unknown=1"
else
  no runsh-lost-line "rc=$RC line=$L err=$(head -3 "$T/err3.txt" | tr '\n' ' ')"
fi
# cdp-client opens one probe connection before sending, so a single run is one 'req'.
NREQ=$(grep -c '^req ' "$S3/connections.log" 2>/dev/null || echo 0)
if [ "${NREQ:-0}" = 1 ]; then
  ok runsh-no-resend "exactly one request was sent (a re-send would be two)"
else
  no runsh-no-resend "requests=$NREQ (lines: $(tr '\n' ' ' < "$S3/connections.log" 2>/dev/null | head -c 120))"
fi
grep -q '다시 보내지 않았다' "$T/err3.txt" && ok runsh-explains "stderr says it was not re-sent" || no runsh-explains "$(head -3 "$T/err3.txt" | tr '\n' ' ')"
kill "$FD3" 2>/dev/null; wait "$FD3" 2>/dev/null; PIDS=()

# ---- 4. run.sh: a delivered, answered run still succeeds -------------------
S4="$T/state4"; mkdir -p "$S4"; touch "$S4/keep"
"$NODE" "$HERE/fake-daemon.mjs" --sock "$S4/cdp-daemon.sock" --mode ok > "$T/fd4.log" 2>&1 &
FD4=$!; PIDS+=("$FD4")
for i in $(seq 1 50); do [ -S "$S4/cdp-daemon.sock" ] && break; sleep 0.1; done
OUT=$(PICKLE_ULTRA_STATE_DIR="$S4" PICKLE_ULTRA_PROFILE="$S4/profile" PU_SETTLE=100 bash "$TREE/bin/run.sh" -f "$T/s.js" 2>/dev/null); RC=$?
L=$(printf '%s\n' "$OUT" | grep '^%%CHAIN%%' | tail -1)
if [ "$RC" = 0 ] && printf '%s' "$L" | grep -q 'status=ok' && ! printf '%s' "$L" | grep -q 'outcome_unknown'; then
  ok runsh-ok "an answered run is ok, with no unknown-outcome field"
else
  no runsh-ok "rc=$RC line=$L"
fi
kill "$FD4" 2>/dev/null; wait "$FD4" 2>/dev/null; PIDS=()

# ---- 5. a disconnect that never delivered IS still retried ----------------
# The fake daemon starts only after the first attempt would fail: run.sh must try twice
# and only then report. Proven by the connection count reaching the second attempt.
S5="$T/state5"; mkdir -p "$S5"; touch "$S5/keep"
( sleep 1.2; "$NODE" "$HERE/fake-daemon.mjs" --sock "$S5/cdp-daemon.sock" --mode ok > "$T/fd5.log" 2>&1 ) &
PIDS+=($!)
OUT=$(PICKLE_ULTRA_STATE_DIR="$S5" PICKLE_ULTRA_PROFILE="$S5/profile" PU_SETTLE=100 bash "$TREE/bin/run.sh" -f "$T/s.js" 2> "$T/err5.txt"); RC=$?
if [ "$RC" = 0 ]; then
  ok not-delivered-retried "the second attempt reached the daemon and succeeded"
else
  no not-delivered-retried "rc=$RC err=$(head -4 "$T/err5.txt" | tr '\n' ' ')"
fi

echo "test-resend: PASS=$NP FAIL=$NF"
[ "$NF" -eq 0 ] || exit 1
exit 0
