#!/usr/bin/env bash
# test-runner-gate.sh — the runner's isolation between suites (na9 23차, ported 2026-12-03)
#
#   bash tests/test-runner-gate.sh
#
# The defect this locks (measured on THIS tree, 2026-12-03): a suite that finished
# with its browser still up left the tree behind — `guard` ended with
# chrome_procs=11 chrome_threads=127, `selftest` with 11/126 — and a one-suite
# invocation kept it for good: the old runner stopped the previous daemon only
# BEFORE a hardcoded list of suites, and its `sleep 1` was the whole wait. On this
# host (RLIMIT_NPROC=256, one Chrome tree ~128 threads) that leftover is a quarter
# of the budget, so the next browser suite can die in pthread_create and look like
# a product bug.
# PARITY.md had `drain_after` as "not taken" since 13차 ("this runner uses
# stop-before instead"); stop-before only covers the listed names, and it never
# fires for a single-suite run. This is that decision revisited with the numbers.
# The policy lives in tests/drain.sh. This suite asserts it against the measured
# numbers, then EXECUTES both ends with the host probes stubbed.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$HERE/drain.sh"

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-34s %s\n' "$1" "${2:-}"; }
no() { NF=$((NF+1)); printf 'FAIL  %-34s %s\n' "$1" "${2:-}"; }
is() { # tag expected actual
  if [ "$2" = "$3" ]; then ok "$1" "$3"; else no "$1" "got '$3' want '$2'"; fi
}
has() { # tag needle haystack
  case "$3" in *"$2"*) ok "$1" "$2" ;; *) no "$1" "no '$2' in: $(printf '%s' "$3" | tr '\n' '|')" ;; esac
}
lacks() { # tag needle haystack
  case "$3" in *"$2"*) no "$1" "unexpected '$2'" ;; *) ok "$1" "without '$2'" ;; esac
}

# ---- 1. the rule, against measured samples -----------------------------------
# the port measurement: `guard` left 127 threads and 11 Chrome procs (11/0 start)
is 'leak/observed-guard'      leak "$(pu_drain_kind 0 0 127 11)"
# and `selftest`: 11 procs, 126 threads
is 'leak/observed-selftest'   leak "$(pu_drain_kind 0 0 126 11)"
# one more process than the suite started with is already the unit that counts
is 'leak/one-process'         leak "$(pu_drain_kind 140 0 271 1)"
# a suite that started with its own browser up and kept the same count
is 'noise/same-count'         noise "$(pu_drain_kind 140 10 270 10)"
# threads up but no Chrome: another task's node process, not this suite's leak
is 'noise/threads-only'       noise "$(pu_drain_kind 100 0 231 0)"
# processes gone, thread pile still there: the thread gate's job before a launch,
# not a stop here (a suite that keeps a browser busy looks the same)
is 'noise/half-stopped'       noise "$(pu_drain_kind 0 0 130 0)"
# a suite may end with fewer threads than it started (its browser was stopped)
is 'noise/threads-fell'       noise "$(pu_drain_kind 260 0 90 0)"
# a process count that fell is never a leak
is 'noise/procs-fell'         noise "$(pu_drain_kind 260 3 90 1)"
# anything unreadable is noise, not a stop (a broken probe must not stop a browser)
is 'noise/non-numeric'        noise "$(pu_drain_kind '' x 121 11)"
is 'noise/empty'              noise "$(pu_drain_kind)"

# ---- 2. the numbers the rest of the code reads -------------------------------
is 'extra/negative-is-zero'   0 "$(pu_drain_extra 300 10)"
is 'extra/plain'              21 "$(pu_drain_extra 100 121)"
is 'floor/1000ms'             1000 "$(pu_drain_floor_ms)"
settle=$(pu_drain_settle_ms)
if [ "$settle" -ge 5000 ] 2>/dev/null; then ok 'settle/at-least-5s' "$settle"
else no 'settle/at-least-5s' "got '$settle'"; fi

# ---- 3. the pre-suite stop only answers a leak seen in this run --------------
if pu_drain_wants_prestop 1 11; then ok 'prestop/leak-and-procs' 'yes'; else no 'prestop/leak-and-procs' 'refused'; fi
if pu_drain_wants_prestop 1 0;  then no 'prestop/leak-no-procs' 'ran with nothing to stop'; else ok 'prestop/leak-no-procs' 'no'; fi
# a browser that was up when the run started may be the user's own daemon
if pu_drain_wants_prestop 0 11; then no 'prestop/no-leak-this-run' 'would kill a daemon it did not leak'; else ok 'prestop/no-leak-this-run' 'no'; fi
if pu_drain_wants_prestop 0 0;  then no 'prestop/no-procs' 'ran'; else ok 'prestop/no-procs' 'no'; fi
if pu_drain_wants_prestop 1 x;  then no 'prestop/non-numeric' 'ran'; else ok 'prestop/non-numeric' 'no'; fi

# ---- 4. the runner wires both ends, in order --------------------------------
RT="$TREE/tests/run-tests.sh"
if bash -n "$RT" 2>/dev/null; then ok 'runner/parses' 'bash -n'; else no 'runner/parses' 'syntax error'; fi
grep -q '^\. "\$HERE/drain\.sh"' "$RT" && ok 'runner/sources-drain' 'drain.sh' || no 'runner/sources-drain' 'not sourced'
grep -q 'pu_drain_kind' "$HERE/drain.sh" && ok 'rule/has-kind' 'pu_drain_kind' || no 'rule/has-kind' 'rule missing'
grep -q 'drain_stop "\$name" "\$c0"' "$HERE/drain.sh" && ok 'rule/stops-after-leak' 'drain_stop after leak' || no 'rule/stops-after-leak' 'stop missing'
grep -q 'drain_before "\$s"' "$RT" && ok 'runner/prestop-in-loop' 'drain_before in the loop' || no 'runner/prestop-in-loop' 'not called'
# the pre-suite stop must be called before the suite, not after it
ba=$(python3 - "$RT" <<'PY'
import sys
src = open(sys.argv[1], encoding='utf-8').read().split('\n')
d = r = None
for i, line in enumerate(src):
    if line.startswith('for s in "$@"; do'):
        for j in range(i, len(src)):
            if d is None and 'drain_before "$s"' in src[j]: d = j
            if r is None and 'run_suite "$s"' in src[j]: r = j
        break
print('yes' if d is not None and r is not None and d < r else f'd={d} r={r}')
PY
)
if [ "$ba" = yes ]; then ok 'runner/prestop-before-suite' 'drain_before precedes run_suite'
else no 'runner/prestop-before-suite' "$ba"; fi
grep -q 'DRAIN_STOPS=\$((DRAIN_STOPS+1))' "$HERE/drain.sh" && ok 'rule/counts-stop' 'drain_stops' || no 'rule/counts-stop' 'not counted'
grep -q 'pre_stops=\$PRE_STOPS' "$RT" && ok 'runner/reports-pre' 'pre_stops=' || no 'runner/reports-pre' 'not in summary'
grep -q 'leaks=\$DRAIN_LEAKS' "$RT" && ok 'runner/keeps-leaks' 'leaks=' || no 'runner/keeps-leaks' 'summary field dropped'
grep -q 'PU_TEST_PRESTOP' "$HERE/drain.sh" && ok 'rule/presstop-switch' 'PU_TEST_PRESTOP' || no 'rule/presstop-switch' 'no switch'
grep -q 'PU_TEST_DRAIN' "$HERE/drain.sh" && ok 'rule/drain-switch' 'PU_TEST_DRAIN' || no 'rule/drain-switch' 'no switch'
grep -q 'runnergate' "$RT" && ok 'runner/registered' 'runnergate' || no 'runner/registered' 'not in ALL'
grep -q 'runnergate) out=' "$RT" && ok 'runner/dispatched' 'case label' || no 'runner/dispatched' 'no case label'

# ---- 5. the floor is what the wait loop honours ------------------------------
fn_body() { # file function-name -> prints the function's lines
  python3 - "$1" "$2" <<'PY'
import sys
src = open(sys.argv[1], encoding='utf-8').read().split('\n')
name = sys.argv[2]
out, inside = [], False
for line in src:
    if line.startswith(name + '()'):
        inside = True
    elif inside and line.startswith('}'):
        break
    if inside:
        out.append(line)
print('\n'.join(out))
PY
}
stop_body="$(fn_body "$HERE/drain.sh" drain_stop)"
case "$stop_body" in
  *'"$floor"'*) ok 'stop/honours-floor' 'waited >= floor' ;;
  *) no 'stop/honours-floor' 'floor not checked in the loop' ;;
esac
case "$stop_body" in
  *'"$step"'*) ok 'stop/bounded' 'waited >= settle' ;;
  *) no 'stop/bounded' 'no upper bound' ;;
esac
case "$stop_body" in
  *'sleep 1'*) no 'stop/no-fixed-1s' 'fixed sleep 1 back' ;;
  *) ok 'stop/no-fixed-1s' 'gone' ;;
esac

# ---- 6. both ends, executed with the host probes stubbed --------------------
# The policy is what a regression depends on, so it is run: a fake procs/threads
# probe feeds measured numbers, `run.sh stop` is a counter, and the floor/settle
# are shortened so the case is cheap.
END_OUT="$( # leaked threads-before procs-before threads-now procs-now
  DRAIN_TREE="$TREE" DRAIN_FLOOR_MS=0 DRAIN_SETTLE_MS=300 \
  PU_TEST_DRAIN=1 PU_TEST_PRESTOP=1 \
  bash -c '
    . "$1"
    LEAKED="$2"; TB="$3"; PB="$4"; TN="$5"; PN="$6"
    FAKE_T="$TN"; FAKE_C="$PN"; STOPS=0
    pu_host_threads() { echo "$FAKE_T"; }
    pu_chrome_procs() { echo "$FAKE_C"; }
    drain_stop_cmd() { STOPS=$((STOPS+1)); FAKE_C=0; }
    DRAIN_LEAKED="$LEAKED"
    drain_before "suite"
    FAKE_T="$TN"; FAKE_C="$PN"
    drain_after "suite" "$TB" "$PB"
    echo "RESULT leaks=$DRAIN_LEAKS stops=$DRAIN_STOPS pre=$PRE_STOPS calls=$STOPS"
  ' _ "$HERE/drain.sh" 0 100 0 121 11
)"
has 'end/leak-line' 'chrome_procs_left=11' "$END_OUT"
has 'end/stop-line' 'run.sh stop → chrome_procs=0' "$END_OUT"
has 'end/leak-counted' 'leaks=1' "$END_OUT"
has 'end/stopped-once' 'stops=1' "$END_OUT"
lacks 'end/no-pre-without-leak' 'PRE ' "$END_OUT"

# a suite that ends clean does nothing
CLEAN_OUT="$(
  DRAIN_FLOOR_MS=0 DRAIN_SETTLE_MS=300 bash -c '
    . "$1"; pu_host_threads(){ echo 112; }; pu_chrome_procs(){ echo 0; }
    drain_before "clean"; drain_after "clean" 100 0
    echo "RESULT leaks=$DRAIN_LEAKS stops=$DRAIN_STOPS pre=$PRE_STOPS"
  ' _ "$HERE/drain.sh"
)"
lacks 'end/clean-silent' 'DRAIN' "$CLEAN_OUT"
has 'end/clean-nothing' 'leaks=0 stops=0 pre=0' "$CLEAN_OUT"

# after a leak in this run, a surviving browser is stopped before the next suite
PRE_OUT="$(
  DRAIN_FLOOR_MS=0 DRAIN_SETTLE_MS=300 bash -c '
    . "$1"; DRAIN_LEAKED=1
    pu_host_threads(){ echo 200; }; pu_chrome_procs(){ echo 7; }
    STOPS=0; drain_stop_cmd(){ STOPS=$((STOPS+1)); }
    drain_before "next-suite"
    echo "RESULT pre=$PRE_STOPS calls=$STOPS"
  ' _ "$HERE/drain.sh"
)"
has 'pre/fires-after-leak' 'PRE  next-suite: chrome_procs=7' "$PRE_OUT"
has 'pre/counted' 'pre=1' "$PRE_OUT"
has 'pre/stopped' 'calls=1' "$PRE_OUT"

# ---- 7. a stop that does not work is reported as still there ----------------
STUCK_OUT="$(
  DRAIN_FLOOR_MS=0 DRAIN_SETTLE_MS=250 bash -c '
    . "$1"; pu_host_threads(){ echo 121; }; pu_chrome_procs(){ echo 11; }
    drain_stop_cmd(){ :; }
    drain_stop leaky 0
  ' _ "$HERE/drain.sh"
)"
has 'stop/failed-report' 'chrome_procs=11' "$STUCK_OUT"

echo
echo "test-runner-gate: $NP PASS / $NF FAIL"
printf 'runnergate: PASS=%d FAIL=%d\n' "$NP" "$NF"
[ "$NF" -eq 0 ]
