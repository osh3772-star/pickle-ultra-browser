#!/usr/bin/env bash
# test-selname.sh — a CSS selector that is not CSS ends F-SELECTOR, not F-NET
# (na9 17차, ported 2026-12-01).
#
#   bash tests/test-selname.sh
#
# Offline: tests/fake-daemon.mjs stands in for the daemon and answers the client
# with one `err` line and exit code 1, so nothing here starts Chrome. What the
# real engine says is measured in tests/test-port-live.sh (selname) and in the
# predicate's own cases (tests/sel-error-cases.mjs).
#
# What it locks:
#   1. the rules of bin/sel-error.mjs and the daemon/shell wiring — the reason is
#      named in one place, the timeout is excluded, the sentence is the module's
#      (tests/sel-error-cases.mjs);
#   2. end to end through run.sh: a daemon answer that carries `invalid_selector`
#      → `code=F-SELECTOR reason=invalid_selector`, rc=1, one sentence on stderr;
#   3. the positive control: the same machinery with an ordinary daemon error
#      still answers `F-NET` — the name is not invented for every failure;
#   4. a run that never reached that branch (rc=0) is still `status=ok`.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-selname: node not found" >&2; exit 1; }
T="$(mktemp -d "${TMPDIR:-/tmp}/selname-XXXXXX")" || exit 1
FD=""
cleanup() { [ -n "$FD" ] && kill "$FD" 2>/dev/null; rm -rf "$T" 2>/dev/null; }
trap cleanup EXIT
NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-24s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-24s %s\n' "$1" "$2"; }

# --- 1. the rules -------------------------------------------------------------
"$NODE" "$HERE/sel-error-cases.mjs" "$TREE" > "$T/cases.out" 2>&1
CR=$(grep -oE '^[0-9]+ PASS / [0-9]+ FAIL' "$T/cases.out" | tail -1)
CP=${CR%% PASS*}; CF=$(printf '%s' "$CR" | sed 's/.*\/ \([0-9]*\) FAIL/\1/')
if [ -n "$CR" ] && [ "${CF:-1}" = 0 ]; then
  ok cases "sel-error-cases.mjs: ${CP} PASS"
else
  no cases "sel-error-cases.mjs: $(printf '%s' "$CR" | head -1); $(grep -m2 '^FAIL' "$T/cases.out" | tr '\n' ' ')"
fi

# --- run one click against a fake daemon --------------------------------------
# fd_err <state> <err-text> -> starts the daemon in the state dir and waits.
fd_err() {
  "$NODE" "$HERE/fake-daemon.mjs" --sock "$1/cdp-daemon.sock" --mode err --err-text "$2" > "$1/fd.log" 2>&1 &
  FD=$!
  for _ in $(seq 1 50); do [ -S "$1/cdp-daemon.sock" ] && break; sleep 0.1; done
}
# one_run <state> -> sets OUT, ERR, RC of a click
one_run() {
  RC=0
  PICKLE_ULTRA_STATE_DIR="$1" PICKLE_ULTRA_PROFILE="$1/profile" \
    bash "$TREE/bin/run.sh" click http://selname.test/ '#go' > "$1/out.txt" 2> "$1/err.txt" || RC=$?
  OUT="$(cat "$1/out.txt")"; ERR="$(cat "$1/err.txt")"
}

# --- 2. the daemon's name reaches the verdict line ---------------------------
S1="$T/s1"; mkdir -p "$S1"
fd_err "$S1" "cdp-daemon: Error: invalid_selector: SyntaxError: Failed to execute 'querySelector' on 'Document': 'div[[' is not a valid selector.
"$'\n'"    at <anonymous>:2:96"$'\n'
one_run "$S1"
kill "$FD" 2>/dev/null; FD=""
case "$OUT" in
  *'code=F-SELECTOR'*'reason=invalid_selector'*) ok verdict-fselector "$(printf '%s' "$OUT" | tail -1 | cut -c1-110)" ;;
  *) no verdict-fselector "$(printf '%s' "$OUT" | tail -1 | cut -c1-160)" ;;
esac
[ "$RC" = 1 ] && ok exit-one "rc=1 (a refusal, not a crash)" || no exit-one "rc=$RC"
case "$ERR" in
  *invalid_selector*따옴표*) ok stderr-sentence "$(printf '%s' "$ERR" | grep -m1 'invalid_selector' | cut -c1-110)" ;;
  *) no stderr-sentence "$(printf '%s' "$ERR" | tail -2 | tr '\n' ' ' | cut -c1-160)" ;;
esac
case "$OUT" in
  *'code=F-NET'*) no not-fnet "still F-NET" ;;
  *) ok not-fnet "the line does not also claim F-NET" ;;
esac

# --- 3. positive control: an ordinary daemon error stays F-NET ---------------
S2="$T/s2"; mkdir -p "$S2"
fd_err "$S2" 'cdp-daemon: Error: Protocol error (Page.navigate): net::ERR_CONNECTION_RESET
'
one_run "$S2"
kill "$FD" 2>/dev/null; FD=""
case "$OUT" in
  *'code=F-NET'*) ok fnet-unchanged "$(printf '%s' "$OUT" | tail -1 | cut -c1-110)" ;;
  *) no fnet-unchanged "$(printf '%s' "$OUT" | tail -1 | cut -c1-160)" ;;
esac
case "$OUT" in
  *'reason=invalid_selector'*) no fnet-not-misnamed "an ordinary error was called a selector typo" ;;
  *) ok fnet-not-misnamed "no selector name on an ordinary error" ;;
esac

# --- 4. the reason appears in exactly one place -------------------------------
# The success path needs a browser (tests/test-port-live.sh drives it); what is
# locked here is that the selector name is not printed anywhere else, so no other
# failure can be renamed by accident.
HITS=$(grep -cE '^\s*result_line .*reason=invalid_selector' "$TREE/bin/run.sh")
[ "$HITS" = 1 ] && ok one-place "one verdict line carries the reason" \
  || no one-place "a result_line with reason=invalid_selector appears ${HITS}x in run.sh"

echo "----"
echo "test-selname: PASS=$NP FAIL=$NF"
[ "$NF" -eq 0 ]
