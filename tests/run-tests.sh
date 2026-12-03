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
#         runnergate nlroute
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

ALL="detect routecache chain bootstrap guard leak features selftest doctor intake-file intake sheetdrop detectfail vaultlogin planguard startup doctorprobe snapfold resend axhash pdf portcases check portlive typelive keepalive startlock doctorprocs selname httpstatus opendiff argguard planschema suiteregistry skillschema configschema urlmask runnergate nlroute"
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
  DRAIN_T0="$(pu_host_threads 2>/dev/null || echo 0)"; DRAIN_C0="$(pu_chrome_procs 2>/dev/null || echo 0)"
  line=$(run_suite "$s"); rc=$?
  drain_after "$s" "$DRAIN_T0" "$DRAIN_C0"
  echo "$line"
  SUM="$SUM
$line"
  [ $rc -ne 0 ] && FAILED=$((FAILED+1))
done

echo "======================================================================"
sum_of() { printf '%s\n' "$SUM" | grep -oE "$1=[0-9]+" | cut -d= -f2 | awk '{s+=$1} END{print s+0}'; }
p=$(sum_of PASS); f=$(sum_of FAIL); sk=$(sum_of SKIP)
echo "run-tests: suites=$(echo "$@" | wc -w) failed_suites=$FAILED PASS=${p:-?} FAIL=${f:-?} SKIP=${sk:-0} leaks=$DRAIN_LEAKS drain_stops=$DRAIN_STOPS pre_stops=$PRE_STOPS"
[ "$FAILED" -eq 0 ]
