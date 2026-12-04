#!/usr/bin/env bash
# test-runner-gate.sh — the runner's isolation between suites (na9 23차 ported 2026-12-03,
# 24차 pid identity ported 2026-12-04)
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

# ---- 8. a browser another state directory hides (na9 24차, ported 2026-12-04) ---
# The 23차 rule could only count Chrome processes of THIS tree. Five suites here
# boot their own temporary state, and `run.sh stop` cannot reach those browsers:
# the count then reads 0 and the leak is invisible while it holds a quarter of the
# thread budget. The identity that fixes it is the pid set: what appeared while the
# suite ran is that suite's.
is 'pid/new-only'          '7' "$(pu_pid_new '1 2 3' '1 2 3 7')"
is 'pid/none'              '' "$(pu_pid_new '1 2 3' '1 2 3')"
is 'pid/all-new'           '4 5' "$(pu_pid_new '' '4 5')"
is 'pid/unreadable-before' '' "$(pu_pid_new 'x' '4 5')"
is 'pid/junk-in-now'       '5' "$(pu_pid_new '4' '4 x 5')"
is 'pid/empty-now'         '' "$(pu_pid_new '4 5' '')"

# the stop ends the pids it is given — politely first, and says so on its line
KILL_ONE="$(
  DRAIN_FLOOR_MS=0 DRAIN_SETTLE_MS=200 bash -c '
    . "$1"
    FAKE_C=2
    pu_chrome_procs(){ echo "$FAKE_C"; }
    drain_stop_cmd(){ FAKE_C=0; }
    SIGS=""
    drain_kill_cmd(){ SIG=$1; shift; SIGS="$SIGS $SIG:$*"; }
    drain_stop leaky 0 "11 12"
    echo "RESULT sigs=\"$SIGS\" kills=$DRAIN_KILLS"
  ' _ "$HERE/drain.sh"
)"
has 'pid/stop-ends-them' 'TERM:11 12' "$KILL_ONE"
has 'pid/stop-names-them' 'ended="11 12"' "$KILL_ONE"
has 'pid/stop-counted' 'kills=1' "$KILL_ONE"
lacks 'pid/stop-no-kill-when-gone' 'KILL' "$KILL_ONE"

# still there after the settle budget: the polite signal was not enough
KILL_TWO="$(
  DRAIN_FLOOR_MS=0 DRAIN_SETTLE_MS=150 bash -c '
    . "$1"
    pu_chrome_procs(){ echo 11; }
    drain_stop_cmd(){ :; }
    SIGS=""
    drain_kill_cmd(){ SIGS="$SIGS $1"; }
    drain_stop leaky 0 "11 12"
    echo "RESULT sigs=\"$SIGS\""
  ' _ "$HERE/drain.sh"
)"
has 'pid/kill-after-term' 'sigs=" TERM KILL"' "$KILL_TWO"
has 'pid/kill-named' '(KILL)' "$KILL_TWO"

# a suite whose leak the tree-scoped count cannot see is still a leak
HIDDEN="$(
  DRAIN_FLOOR_MS=0 DRAIN_SETTLE_MS=150 bash -c '
    . "$1"
    pu_host_threads(){ echo 0; }
    pu_chrome_procs(){ echo 0; }
    pu_chrome_pids_any(){ echo 4242; }
    drain_stop_cmd(){ :; }
    SIGS=""
    drain_kill_cmd(){ sig=$1; shift; SIGS="$SIGS $sig:$*"; }
    drain_after suite 0 0 "1 2 3"
    echo "RESULT leaks=$DRAIN_LEAKS stops=$DRAIN_STOPS sigs=\"$SIGS\""
  ' _ "$HERE/drain.sh"
)"
has 'pid/hidden-leak-named' 'new_pids="4242"' "$HIDDEN"
has 'pid/hidden-leak-counted' 'leaks=1 stops=1' "$HIDDEN"
has 'pid/hidden-leak-ended' 'TERM:4242' "$HIDDEN"

# a browser that was already up when the suite started is not this suite's
NOT_MINE="$(
  DRAIN_FLOOR_MS=0 DRAIN_SETTLE_MS=150 bash -c '
    . "$1"
    pu_host_threads(){ echo 0; }
    pu_chrome_procs(){ echo 0; }
    pu_chrome_pids_any(){ echo 4242; }
    drain_stop_cmd(){ :; }
    drain_kill_cmd(){ echo "KILLED $*"; }
    drain_after suite 0 0 "4242"
    echo "RESULT leaks=$DRAIN_LEAKS"
  ' _ "$HERE/drain.sh"
)"
lacks 'pid/pre-existing-spared' 'DRAIN' "$NOT_MINE"
has 'pid/pre-existing-not-a-leak' 'leaks=0' "$NOT_MINE"

# no pids given (an older caller) keeps the 23차 rule: nothing is guessed
NO_P0="$(
  DRAIN_FLOOR_MS=0 DRAIN_SETTLE_MS=150 bash -c '
    . "$1"
    pu_host_threads(){ echo 0; }; pu_chrome_procs(){ echo 0; }
    pu_chrome_pids_any(){ echo 4242; }
    drain_after suite 0 0
    echo "RESULT leaks=$DRAIN_LEAKS"
  ' _ "$HERE/drain.sh"
)"
has 'pid/no-p0-no-guess' 'leaks=0' "$NO_P0"

# before the next suite: a leak this run grew is stopped even when the tree count
# is back to 0 (the leftover lives in another state directory)
PRE_HIDDEN="$(
  DRAIN_FLOOR_MS=0 DRAIN_SETTLE_MS=150 BASE_CHROME_PIDS="9" bash -c '
    . "$1"; DRAIN_LEAKED=1
    pu_host_threads(){ echo 0; }; pu_chrome_procs(){ echo 0; }
    pu_chrome_pids_any(){ echo 9 4242; }
    drain_stop_cmd(){ :; }
    SIGS=""
    drain_kill_cmd(){ sig=$1; shift; SIGS="$SIGS $sig:$*"; }
    drain_before next-suite
    echo "RESULT pre=$PRE_STOPS sigs=\"$SIGS\""
  ' _ "$HERE/drain.sh"
)"
has 'pre/pid-only-fires' 'PRE  next-suite' "$PRE_HIDDEN"
has 'pre/pid-only-ended' 'TERM:4242' "$PRE_HIDDEN"
lacks 'pre/pid-base-spared' 'TERM:9 4242' "$PRE_HIDDEN"

# ---- 9. the runner wires the pid identity and the pre-suite gate ---------------
RT2="$TREE/tests/run-tests.sh"
grep -q 'BASE_CHROME_PIDS=' "$RT2" && ok 'gate/base-pids' 'BASE_CHROME_PIDS' || no 'gate/base-pids' 'no baseline taken'
grep -q 'pu_chrome_pids_any' "$RT2" && ok 'gate/probe' 'pu_chrome_pids_any' || no 'gate/probe' 'probe missing'
grep -q 'DRAIN_P0=' "$RT2" && ok 'gate/per-suite-p0' 'pids before each suite' || no 'gate/per-suite-p0' 'not taken'
grep -q 'drain_after "\$s" "\$DRAIN_T0" "\$DRAIN_C0" "\$DRAIN_P0"' "$RT2" && ok 'gate/pids-passed' 'pids reach drain_after' || no 'gate/pids-passed' 'not passed'
grep -q 'proc_gate "\$s"' "$RT2" && ok 'gate/proc-gate-called' 'proc_gate in the loop' || no 'gate/proc-gate-called' 'not called'
grep -q 'PU_TEST_PROCGATE' "$RT2" && ok 'gate/proc-gate-switch' 'PU_TEST_PROCGATE' || no 'gate/proc-gate-switch' 'no switch'
grep -q 'kills=\$DRAIN_KILLS' "$RT2" && ok 'gate/reports-kills' 'kills=' || no 'gate/reports-kills' 'not in summary'
grep -q 'pgate_waits=\$PGATE_WAITS' "$RT2" && ok 'gate/reports-pgate' 'pgate_waits=' || no 'gate/reports-pgate' 'not in summary'
grep -q 'pgate_stuck=\$PGATE_STUCK' "$RT2" && ok 'gate/reports-stuck' 'pgate_stuck=' || no 'gate/reports-stuck' 'not in summary'
# the gate must run before the suite, not after it
pg=$(python3 - "$RT2" <<'PY'
import sys
src = open(sys.argv[1], encoding='utf-8').read().split('\n')
g = r = None
for i, line in enumerate(src):
    if line.startswith('for s in "$@"; do'):
        for j in range(i, len(src)):
            if g is None and 'proc_gate "$s"' in src[j]: g = j
            if r is None and 'run_suite "$s"' in src[j]: r = j
        break
print('yes' if g is not None and r is not None and g < r else f'gate={g} run={r}')
PY
)
if [ "$pg" = yes ]; then ok 'gate/before-suite' 'proc_gate precedes run_suite'
else no 'gate/before-suite' "$pg"; fi

# and it is a warning, never an abort: a browser it did not grow is left alone.
# The function lives in the runner, so its own text is taken out of the runner and
# run here — sourcing run-tests.sh would run every suite.
GATE_SRC="$(python3 - "$RT2" <<'PY'
import sys
src = open(sys.argv[1], encoding='utf-8').read().split('\n')
out, inside = [], False
for line in src:
    if line.startswith('proc_gate() {'):
        inside = True
    elif inside and line == '}':
        out.append(line)
        break
    if inside:
        out.append(line)
print('\n'.join(out))
PY
)"
if [ -n "$GATE_SRC" ]; then ok 'gate/read-from-runner' "$(printf '%s\n' "$GATE_SRC" | wc -l | tr -d ' ') lines"; else no 'gate/read-from-runner' 'function not found'; fi
GATE_OUT="$(
  BASE_CHROME_PIDS="9" PROC_GATE_SRC="$GATE_SRC" bash -c '
    . "$1"
    pu_chrome_procs(){ echo 3; }; pu_chrome_pids_any(){ echo 9; }
    PGATE_WAITS=0; PGATE_STUCK=0
    eval "$PROC_GATE_SRC"
    proc_gate suite
    echo "RESULT waits=$PGATE_WAITS stuck=$PGATE_STUCK"
  ' _ "$HERE/drain.sh"
)"
has 'gate/quiet-when-clean' 'waits=0 stuck=0' "$GATE_OUT"
lacks 'gate/quiet-when-clean-no-line' 'PGATE' "$GATE_OUT"
grep -q '^proc_gate() {' "$RT2" && ok 'gate/defined' 'proc_gate() {' || no 'gate/defined' 'definition missing'

echo
echo "test-runner-gate: $NP PASS / $NF FAIL"
printf 'runnergate: PASS=%d FAIL=%d\n' "$NP" "$NF"
[ "$NF" -eq 0 ]
