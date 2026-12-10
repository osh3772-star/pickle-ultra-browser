#!/usr/bin/env bash
# run-tests.sh — every check in one command.
#
#   bash tests/run-tests.sh                 # all suites
#   bash tests/run-tests.sh detect chain    # named suites only
#   bash tests/run-tests.sh --list          # the suite names, one per line
#   bash tests/run-tests.sh --json [names]  # the last line is one JSON object
#
# The suite list is `ALL` below and nowhere else: `--list` prints it and the
# `suiteregistry` suite locks the two together. A hand-written copy of the list
# used to sit here too — it had to be edited for every new suite, and na9's
# counterpart had drifted to 20 names of 122 before it was removed (68차, 2026-12-06).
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

ALL="detect routecache chain bootstrap guard leak features selftest doctor intake-file intake sheetdrop detectfail vaultlogin planguard startup doctorprobe snapfold resend axhash pdf portcases check portlive typelive keepalive startlock doctorprocs selname httpstatus opendiff argguard planschema suiteregistry skillschema configschema urlmask runnergate nlroute helpexit diststamp runnerjson heredoc"
# `--list` (68차, 2026-12-06): the one place the names are kept, printed the way a
# caller wants them — one per line, in run order. `--json` (first argument, na9
# 65차 P-139) prints the same numbers as one object on the last line.
JSON=0
case "${1:-}" in
  --list|-l) printf '%s\n' $ALL; exit 0 ;;
  --json) JSON=1; shift ;;
esac
if [ $# -eq 0 ] || [ "$1" = "all" ]; then set -- $ALL; fi

run_suite() { # name -> prints "SUITE name PASS=n FAIL=n SKIP=n rc= ms="
  local name="$1" out rc pf t0 t1 ms why skipped=0 ans=1
  # Browser-heavy suites each boot their own daemon; stop the previous one so
  # the thread budget of a small container starts clean (a leftover daemon plus
  # a fresh one can exhaust ulimit -u and look like a product failure).
  case "$name" in
    guard|leak|features|selftest|detectfail|vaultlogin|startup|pdf|check|portlive|typelive|doctorprocs) bash "$TREE/bin/run.sh" stop >/dev/null 2>&1; sleep 1 ;;
  esac
  # `ms` is the suite's own time: the stop above belongs to the runner's isolation,
  # not to the row (so `total.ms` is the rows summed, never wall clock).
  t0=$(date +%s%N 2>/dev/null || date +%s)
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
    # (na9 65차 P-139 / 64차 P-137 / 68차 P-146, ported 2026-12-06): the runner's
    # per-suite numbers — `--list`, the summary counters and the `--json` line —
    # over stubs of every shape a suite prints. No node, no Chrome.
    runnerjson) out=$(bash "$HERE/test-runner-json.sh" 2>&1); rc=$? ;;
    # (na9 42차 2026-12-09, ported 2026-12-10): a comment inside a script bash
    # expands is not a command — no backtick in the body of an unquoted
    # here-document in the shell entry points (bin/run.sh's MARKJS body was
    # running six of its own comment lines).
    heredoc)   out=$(bash "$HERE/test-heredoc.sh" 2>&1); rc=$? ;;
    # The judgement gate (2026-12-03): skill -> model plan -> chain, with a local
    # fake model and stub executor, so no key and no Chrome are involved.
    nlroute)   out=$(bash "$HERE/test-nl-route.sh" 2>&1); rc=$? ;;
    # A name the runner does not know is still one the caller asked for (na9 65차
    # P-139's rule, ported 2026-12-06): it goes through the same answer path as
    # every suite, so it gets a SUITE line and a reason instead of a message on
    # stderr and a row that cannot be read. Before this the branch returned early:
    # no SUITE line at all, and the run's totals silently lost the name.
    *) out="unknown suite: $name"; rc=2 ;;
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
  # A suite that exits 2 and says SKIP did not fail: it could not run on this
  # host (the vault-intake suite without a Google connection is the usual case).
  # Counting that as `failed_suites=1` made a clean host look broken. Its own SKIP
  # lines are the count, and the row is marked `skipped` (na9 64차 P-137's rule).
  if [ "$rc" -eq 2 ] && printf '%s\n' "$out" | grep -q '^SKIP'; then
    skipped=1
    rc=0
    pf="PASS=0 FAIL=0 SKIP=$(printf '%s\n' "$out" | grep -c '^SKIP')"
  fi
  # A suite that leaves no `PASS=n FAIL=n` answer still owes the reader its last
  # sentence (na9 64차 P-137's rule, ported 2026-12-06). It was written on stderr
  # ("test-handoff: node not found") and the runner printed only the FAIL/SKIP
  # lines, so the run showed `PASS=? FAIL=?` with no reason and the reason survived
  # only in $TMPDIR/suite-<name>.log.
  [ "$pf" = "PASS=? FAIL=?" ] && ans=0
  if [ "$ans" = 0 ] && [ "$skipped" = 0 ]; then
    why="$(printf '%s\n' "$out" | grep -v '^[[:space:]]*$' | grep -vE '^(FAIL|SKIP)' | tail -1 | cut -c1-160)"
    [ -n "$why" ] || why="(no output)"
  fi
  t1=$(date +%s%N 2>/dev/null || date +%s)
  ms=$(( (${t1:-0} - ${t0:-0}) / 1000000 ))
  case "$ms" in ''|*[!0-9-]*) ms=0 ;; esac
  [ "$ms" -lt 0 ] && ms=0
  printf '%s\n' "$out" > "${TMPDIR:-/tmp}/suite-$name.log" 2>/dev/null || true
  echo "SUITE $name $pf rc=$rc ms=$ms$([ "$skipped" = 1 ] && echo ' (skipped: not runnable on this host)')"
  [ "$ans" = 0 ] && [ "$skipped" = 0 ] && printf '       ?  %s\n' "$why"
  printf '%s\n' "$out" | grep -E '^(FAIL|SKIP)' | sed 's/^/       /'
  return $rc
}

FAILED=0; ROWS=""; UNPARSED=0; SKIPPED_S=0
# The totals and the JSON rows are taken from the one line this runner wrote about
# each suite — `SUITE <name> …` — and never from the block it printed around that
# line (na9 65차 P-139, ported 2026-12-06). A suite that fails echoes its own
# evidence as `FAIL …` lines, and those quote numbers: measured on this tree with
# two stubs, `resend: PASS=3 FAIL=0` and a failing `snapfold` printing
# `FAIL totals run-tests: suites=2 PASS=99 FAIL=7` above its own `PASS=1 FAIL=1`,
# the old sum over the transcript said `PASS=103 FAIL=8` for a true 4/1.
TP=0; TF=0; TK=0; TMS=0
# A token that is not a number is the runner's own `?`: it contributes nothing.
num() { case "${1:-}" in ''|*[!0-9]*) echo 0 ;; *) echo "$1" ;; esac; }
for s in "$@"; do
  echo "RUN  $s"
  drain_before "$s"
  proc_gate "$s"
  DRAIN_T0="$(pu_host_threads 2>/dev/null || echo 0)"; DRAIN_C0="$(pu_chrome_procs 2>/dev/null || echo 0)"
  DRAIN_P0="$(pu_chrome_pids_any 2>/dev/null | tr '\n' ' ')"
  line=$(run_suite "$s"); rc=$?
  drain_after "$s" "$DRAIN_T0" "$DRAIN_C0" "$DRAIN_P0"
  echo "$line"
  sline="$(printf '%s\n' "$line" | grep -m1 '^SUITE ' || true)"
  __p=$(printf '%s\n' "$sline" | grep -oE 'PASS=[0-9?]+' | head -1 | cut -d= -f2)
  __f=$(printf '%s\n' "$sline" | grep -oE 'FAIL=[0-9?]+' | head -1 | cut -d= -f2)
  __k=$(printf '%s\n' "$sline" | grep -oE 'SKIP=[0-9]+' | head -1 | cut -d= -f2)
  __m=$(printf '%s\n' "$sline" | grep -oE 'ms=[0-9]+' | head -1 | cut -d= -f2)
  # Did this suite answer at all, and did it say it could not run? Both are read
  # from the SUITE line, so the JSON rows and the summary cannot disagree with
  # what the reader was shown.
  __a=true; case "$sline" in *'PASS=? FAIL=?'*) __a=false; UNPARSED=$((UNPARSED+1)) ;; esac
  __sk=false; case "$sline" in *'(skipped: not runnable on this host)'*) __sk=true; SKIPPED_S=$((SKIPPED_S+1)) ;; esac
  __pn=$(num "$__p"); __fn=$(num "$__f"); __kn=$(num "${__k:-0}"); __mn=$(num "${__m:-0}")
  TP=$((TP+__pn)); TF=$((TF+__fn)); TK=$((TK+__kn)); TMS=$((TMS+__mn))
  ROWS="$ROWS${ROWS:+,}{\"suite\":\"$s\",\"pass\":$__pn,\"fail\":$__fn,\"skip\":$__kn,\"rc\":$rc,\"ms\":$__mn,\"answered\":$__a,\"skipped\":$__sk}"
  [ $rc -ne 0 ] && FAILED=$((FAILED+1))
done

echo "======================================================================"
p=$TP; f=$TF; sk=$TK; tms=$TMS
SUBN="$(echo "$@" | wc -w)"; ALLN="$(echo $ALL | wc -w)"
SUBSET=false; [ "$SUBN" -lt "$ALLN" ] && SUBSET=true
echo "run-tests: suites=$SUBN$([ "$SUBSET" = true ] && echo " (subset of $ALLN)") failed_suites=$FAILED skipped_suites=$SKIPPED_S unparsed=$UNPARSED PASS=$p FAIL=$f SKIP=$sk leaks=$DRAIN_LEAKS drain_stops=$DRAIN_STOPS kills=$DRAIN_KILLS pre_stops=$PRE_STOPS pgate_waits=$PGATE_WAITS pgate_stuck=$PGATE_STUCK"
# `--json` (na9 65차 P-139, ported 2026-12-06): the same numbers as one line a
# pipeline can read. Every value is the row's own; `total.ms` is the sum of the
# rows' `ms`, so it is not wall-clock time — the gates, drains and browser starts
# between suites are in none of the rows.
if [ "$JSON" = 1 ]; then
  printf '{"suites":[%s],"total":{"pass":%s,"fail":%s,"skip":%s,"unparsed":%s,"ms":%s},"failed_suites":%s,"skipped_suites":%s,"subset":%s,"suites_total":%s}\n' \
    "$ROWS" "$p" "$f" "$sk" "$UNPARSED" "$tms" "$FAILED" "$SKIPPED_S" "$SUBSET" "$ALLN"
fi
[ "$FAILED" -eq 0 ]
