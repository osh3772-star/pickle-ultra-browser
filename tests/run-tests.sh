#!/usr/bin/env bash
# run-tests.sh — every check in one command.
#
#   bash tests/run-tests.sh                 # all suites
#   bash tests/run-tests.sh detect chain    # named suites only
#
# Suites: detect routecache chain bootstrap guard leak features selftest
#         doctor intake intake-file detectfail vaultlogin planguard startup
#         snapfold resend axhash pdf portcases check portlive typelive keepalive
#         sheetdrop doctorprobe startlock doctorprocs selname httpstatus opendiff
#         argguard planschema suiteregistry skillschema configschema urlmask
#         runnergate nlroute helpexit diststamp
# Each suite prints its own PASS/FAIL lines; this runner adds one summary line
# per suite and a total. Exit 0 only when no suite failed.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
# When a suite that just ran left a browser behind, and how long to wait after
# stopping it (na9 23차, ported 2026-12-03): the rule lives in tests/drain.sh so it
# can be tested without a regression run.
. "$HERE/drain.sh"

# The Chrome processes that were already up when this run started (na9 24차,
# ported 2026-12-04). Whatever a suite grows belongs to that suite; nothing that
# was here first is ever ended, so a one-suite call cannot kill the user's daemon.
BASE_CHROME_PIDS="$(pu_chrome_pids_any 2>/dev/null | tr '\n' ' ')"
PGATE_WAITS=0
PGATE_STUCK=0

# proc_gate suite (na9 24차, ported 2026-12-04): before a suite starts, any Chrome
# process this run has grown and not ended is waited for, then named. The drain
# stops what a finished suite left; this is the other side — the next suite must
# not begin on top of a browser that was supposed to be gone (on this host
# RLIMIT_NPROC=256 and one tree is ~128 threads, so it looks like a product bug
# later). It warns, it does not abort: killing a browser this run did not grow
# would be worse, and the per-suite stop has already tried.
proc_gate() { # $1 = suite that is about to run
  [ "${PU_TEST_PROCGATE:-1}" = "0" ] && return 0
  local c mine i
  c="$(pu_chrome_procs 2>/dev/null || echo 0)"
  case "$c" in ''|*[!0-9]*) return 0 ;; esac
  mine="$(pu_pid_new "$BASE_CHROME_PIDS" "$(pu_chrome_pids_any 2>/dev/null | tr '\n' ' ')")"
  [ -n "$mine" ] || return 0
  echo "PGATE $1: chrome_procs=$c, 이 실행이 남긴 pid: $mine — 사라지기를 기다린다"
  for i in $(seq 1 40); do   # at most ~10s
    sleep 0.25
    c="$(pu_chrome_procs 2>/dev/null || echo 0)"
    mine="$(pu_pid_new "$BASE_CHROME_PIDS" "$(pu_chrome_pids_any 2>/dev/null | tr '\n' ' ')")"
    [ -z "$mine" ] && break
  done
  PGATE_WAITS=$((PGATE_WAITS+1))
  if [ -n "$mine" ]; then
    PGATE_STUCK=$((PGATE_STUCK+1))
    echo "PGATE $1: WARN chrome_procs=$c, 아직 남은 pid: $mine — 이 스위트는 그 위에서 시작한다 (PU_TEST_PROCGATE=0 으로 끌 수 있다)"
  else
    echo "PGATE $1: chrome_procs=$c (깨끗해졌다)"
  fi
  return 0
}

ALL="detect routecache chain bootstrap guard leak features selftest doctor intake-file intake sheetdrop detectfail vaultlogin planguard startup doctorprobe snapfold resend axhash pdf portcases check portlive typelive keepalive startlock doctorprocs selname httpstatus opendiff argguard planschema suiteregistry skillschema configschema urlmask runnergate nlroute helpexit diststamp"
if [ $# -eq 0 ] || [ "$1" = "all" ]; then set -- $ALL; fi

run_suite() { # name -> prints "SUITE name PASS=n FAIL=n SKIP=n rc="
  local name="$1" out rc pf
  # Browser-heavy suites each boot their own daemon; stop the previous one so
  # the thread budget of a small container starts clean (a leftover daemon plus
  # a fresh one can exhaust ulimit -u and look like a product failure).
  case "$name" in
    guard|leak|features|selftest|detectfail|vaultlogin|startup|pdf|check|portlive|typelive|doctorprocs) bash "$TREE/bin/run.sh" stop >/dev/null 2>&1; sleep 1 ;;
  esac
  case "$name" in
    detect)    out=$(python3 "$HERE/test-detect.py" 2>&1); rc=$? ;;
    routecache) out=$(bash "$HERE/test-routecache.sh" 2>&1); rc=$? ;;
    chain)     out=$(bash "$HERE/test-chain-vault.sh" 2>&1); rc=$? ;;
    bootstrap) out=$(bash "$HERE/test-bootstrap.sh" 2>&1); rc=$? ;;
    guard)     out=$(bash "$HERE/test-daemon-guard.sh" 2>&1); rc=$? ;;
    leak)      out=$(bash "$HERE/test-thread-leak.sh" 10 2>&1); rc=$? ;;
    features)  out=$(bash "$HERE/test-browser-features.sh" 2>&1); rc=$? ;;
    selftest)  out=$(bash "$TREE/bin/selftest.sh" 2>&1); rc=$? ;;
    doctor)    out=$(bash "$TREE/bin/doctor.sh" 2>&1); rc=$? ;;
    intake)    out=$(bash "$TREE/extensions/vault-intake/selftest-intake.sh" 2>&1); rc=$? ;;
    intake-file) out=$(bash "$HERE/test-intake-file.sh" 2>&1); rc=$? ;;
    detectfail) out=$(bash "$HERE/test-detect-failure.sh" 2>&1); rc=$? ;;
    vaultlogin) out=$(bash "$HERE/test-vault-login.sh" 2>&1); rc=$? ;;
    planguard) out=$(bash "$HERE/plan-guards.sh" 2>&1); rc=$? ;;
    startup)   out=$(bash "$HERE/test-startup.sh" 2>&1); rc=$? ;;
    snapfold)  out=$(bash "$HERE/test-snapfold.sh" 2>&1); rc=$? ;;
    resend)    out=$(bash "$HERE/test-resend.sh" 2>&1); rc=$? ;;
    axhash)    out=$("$(pu_node)" "$HERE/ax-hash-cases.mjs" 2>&1); rc=$? ;;
    pdf)       out=$(bash "$HERE/test-pdf.sh" 2>&1); rc=$? ;;
    portcases) out=$(bash "$HERE/test-port-cases.sh" 2>&1); rc=$? ;;
    check)     out=$(bash "$HERE/test-check.sh" 2>&1); rc=$? ;;
    portlive)  out=$(bash "$HERE/test-port-live.sh" 2>&1); rc=$? ;;
    typelive)  out=$(bash "$HERE/test-type-editable-live.sh" 2>&1); rc=$? ;;
    sheetdrop) out=$(bash "$HERE/test-sheet-drop.sh" 2>&1); rc=$? ;;
    doctorprobe) out=$(bash "$HERE/test-doctor-probe.sh" 2>&1); rc=$? ;;
    keepalive) out=$(bash "$HERE/test-keepalive.sh" 2>&1); rc=$? ;;
    startlock) out=$(bash "$HERE/test-start-lock.sh" 2>&1); rc=$? ;;
    doctorprocs) out=$(bash "$HERE/test-doctor-procs.sh" 2>&1); rc=$? ;;
    selname)   out=$(bash "$HERE/test-selname.sh" 2>&1); rc=$? ;;
    httpstatus) out=$(bash "$HERE/test-http-status.sh" 2>&1); rc=$? ;;
    opendiff)  out=$(bash "$HERE/test-open-diff.sh" 2>&1); rc=$? ;;
    argguard)  out=$(bash "$HERE/test-arg-guard.sh" 2>&1); rc=$? ;;
    planschema) out=$(bash "$HERE/test-plan-schema.sh" 2>&1); rc=$? ;;
    skillschema) out=$(bash "$HERE/test-skill-schema.sh" 2>&1); rc=$? ;;
    suiteregistry) out=$(bash "$HERE/test-suite-registry.sh" 2>&1); rc=$? ;;
    # P-85 (na9 37차, 2026-12-02): config.env — applied, or its lines named.
    configschema) out=$(bash "$HERE/test-config-schema.sh" 2>&1); rc=$? ;;
    # P-87/P-96/drain.sh (na9 23차, 2026-12-03): URL masking and the runner gate.
    urlmask)   out=$(bash "$HERE/test-url-mask.sh" 2>&1); rc=$? ;;
    runnergate) out=$(bash "$HERE/test-runner-gate.sh" 2>&1); rc=$? ;;
    # (P-108/P-106/P-112, na9 25차, ported 2026-12-04): an explicit --help is a
    # question that succeeded — every entry point answers it on stdout with exit 0
    # and the whole header, and a misuse still exits 2.
    helpexit)  out=$(bash "$HERE/test-help-exit.sh" 2>&1); rc=$? ;;
    # (P-131/P-133/P-135, na9 28차, ported 2026-12-05): a bundle is fresh when every
    # file it was BUILT from is unchanged — dist/.sources.tsv, not one mtime.
    diststamp) out=$(bash "$HERE/test-dist-stamp.sh" 2>&1); rc=$? ;;
    # The judgement gate (2026-12-03): skill -> model plan -> chain, with a local
    # fake model and stub executor, so no key and no Chrome are involved.
    nlroute)   out=$(bash "$HERE/test-nl-route.sh" 2>&1); rc=$? ;;
    *) echo "unknown suite: $name" >&2; return 2 ;;
  esac
  # unittest prints "Ran 26 tests ... OK"; the bash suites print "name: PASS=n FAIL=n [SKIP=n]".
  # Take only a LINE that ENDS in the count, and demand the suite name: a suite that
  # prints other tools' summaries (test-doctor-probe drives a fake doctor) used to
  # hand back one of those inner counts, so its own total was never reported.
  pf=$(printf '%s\n' "$out" | grep -oE '[A-Za-z0-9_.-]+: PASS=[0-9]+ FAIL=[0-9]+( SKIP=[0-9]+)?$' | tail -1 | sed 's/^[^:]*: //')
  if [ -z "$pf" ]; then
    # "<n> PASS / <m> FAIL" is the same statement in the other order.
    pf=$(printf '%s\n' "$out" | grep -oE '^[0-9]+ PASS / [0-9]+ FAIL' | tail -1 | sed 's/^\([0-9]*\) PASS \/ \([0-9]*\) FAIL/PASS=\1 FAIL=\2/')
  fi
  if [ -z "$pf" ]; then
    # A summary that keeps talking after the counts — `doctor: PASS=15 FAIL=0
    # WARN=0 SKIP=3 critical-failures=0`. The name must start the LINE, so a
    # message that merely quotes such a line (test-doctor-probe reports the
    # doctor's summary inside its own PASS text) is not mistaken for it.
    pf=$(printf '%s\n' "$out" | grep -oE '^[A-Za-z0-9_.-]+: PASS=[0-9]+ FAIL=[0-9]+( [A-Za-z_.-]+=[0-9]+)*$' | tail -1 | sed 's/^[^:]*: //')
  fi
  if [ -z "$pf" ]; then
    if printf '%s\n' "$out" | grep -qE '^OK$'; then
      n=$(printf '%s\n' "$out" | sed -n 's/^Ran \([0-9]*\) tests.*/\1/p' | tail -1)
      pf="PASS=${n:-?} FAIL=0"
    else
      pf="PASS=? FAIL=?"
    fi
  fi
  printf '%s\n' "$out" > "${TMPDIR:-/tmp}/suite-$name.log" 2>/dev/null || true
  echo "SUITE $name $pf rc=$rc"
  printf '%s\n' "$out" | grep -E '^(FAIL|SKIP)' | sed 's/^/       /'
  return $rc
}

FAILED=0; SUM=""
for s in "$@"; do
  echo "RUN  $s"
  drain_before "$s"
  proc_gate "$s"
  DRAIN_T0="$(pu_host_threads 2>/dev/null || echo 0)"; DRAIN_C0="$(pu_chrome_procs 2>/dev/null || echo 0)"
  DRAIN_P0="$(pu_chrome_pids_any 2>/dev/null | tr '\n' ' ')"
  line=$(run_suite "$s"); rc=$?
  drain_after "$s" "$DRAIN_T0" "$DRAIN_C0" "$DRAIN_P0"
  echo "$line"
  SUM="$SUM
$line"
  [ $rc -ne 0 ] && FAILED=$((FAILED+1))
done

echo "======================================================================"
sum_of() { printf '%s\n' "$SUM" | grep -oE "$1=[0-9]+" | cut -d= -f2 | awk '{s+=$1} END{print s+0}'; }
p=$(sum_of PASS); f=$(sum_of FAIL); sk=$(sum_of SKIP)
echo "run-tests: suites=$(echo "$@" | wc -w) failed_suites=$FAILED PASS=${p:-?} FAIL=${f:-?} SKIP=${sk:-0} leaks=$DRAIN_LEAKS drain_stops=$DRAIN_STOPS kills=$DRAIN_KILLS pre_stops=$PRE_STOPS pgate_waits=$PGATE_WAITS pgate_stuck=$PGATE_STUCK"
[ "$FAILED" -eq 0 ]
