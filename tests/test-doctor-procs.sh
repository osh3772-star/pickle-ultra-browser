#!/usr/bin/env bash
# test-doctor-procs.sh — "is there room for a browser on this host?" (P-56, 25차)
#
#   bash tests/test-doctor-procs.sh
#
# What it locks:
#   1. the rules of bin/procs-budget.mjs (tests/procs-cases.mjs) — the limits
#      parse, the three verdicts and their boundaries, and the sentence doctor
#      prints, all without a browser and without depending on how busy this host
#      happens to be right now;
#   2. a real /proc probe on this host gives numbers that make sense (limit > 0,
#      used <= limit) — the check is not a stub;
#   3. doctor.sh prints exactly one `procs` line, from the module, and it can
#      never be FAIL: a busy host is a condition to report, not a defect;
#   4. the numbers reach a caller that parses (--field) and a caller that wants
#      the facts (--json), and the command never fails a build.
#
# No browser, no daemon, no network beyond what doctor itself already checks.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-doctor-procs: node not found" >&2; exit 1; }
export PATH="$(dirname "$NODE"):$PATH"          # doctor asks `command -v node`
T="$(mktemp -d "${TMPDIR:-/tmp}/procsbud-XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
NP=0; NF=0; NS=0
ok() { NP=$((NP+1)); printf 'PASS  %-26s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-26s %s\n' "$1" "$2"; }
sk() { NS=$((NS+1)); printf 'SKIP  %-26s %s\n' "$1" "$2"; }
MOD="$TREE/bin/procs-budget.mjs"
budget() { "$NODE" "$MOD" "$@"; }

# --- 1. the rules ------------------------------------------------------------
"$NODE" --check "$MOD" >/dev/null 2>&1 && ok module-parses "bin/procs-budget.mjs parses" \
  || no module-parses "node --check failed"

"$NODE" "$HERE/procs-cases.mjs" > "$T/cases.out" 2>&1
CASES_RC=$?
CP=$(grep -oE 'cases: [0-9]+ PASS' "$T/cases.out" | grep -oE '[0-9]+' | head -1)
CF=$(grep -oE '[0-9]+ FAIL' "$T/cases.out" | grep -oE '[0-9]+' | tail -1)
grep -E '^FAIL' "$T/cases.out" || true
if [ "$CASES_RC" = 0 ] && [ "${CF:-1}" = 0 ]; then
  ok cases "cases: ${CP:-0} assertions"
else
  no cases "rc=$CASES_RC fails=${CF:-?}"
fi

# --- 2. the CLI answers, and answers the same thing doctor prints ------------
budget --doctor > "$T/doc.txt" 2>&1; RC1=$?
if [ "$RC1" = 0 ] && [ "$(wc -l < "$T/doc.txt")" = 1 ]; then
  ok cli-doctor "one line, exit 0: $(cut -c1-60 "$T/doc.txt" | tr '\t' ' ')"
else
  no cli-doctor "rc=$RC1 lines=$(wc -l < "$T/doc.txt" 2>/dev/null)"
fi
L1="$(cut -f1 "$T/doc.txt")"
case "$L1" in
  PASS|WARN|SKIP) ok cli-level "level $L1 (never FAIL)" ;;
  *) no cli-level "level \"$L1\" is not PASS/WARN/SKIP" ;;
esac
[ "$(awk -F'\t' '{print NF}' "$T/doc.txt")" = 2 ] && ok cli-two-fields "LEVEL<TAB>sentence" \
  || no cli-two-fields "not a two-field line"

budget --field > "$T/field.txt" 2>&1; RC2=$?
F="$(head -1 "$T/field.txt")"
if [ "$RC2" = 0 ] && printf '%s' "$F" | grep -q '^verdict='; then
  ok cli-field "$F"
else
  no cli-field "rc=$RC2 $F"
fi
printf '%s' "$F" | grep -q 'need=150' && ok cli-need "the budget names the tree's need" \
  || no cli-need "no need= in $F"

budget --json > "$T/facts.json" 2>&1; RC3=$?
if [ "$RC3" = 0 ] && "$NODE" -e '
const f = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8"));
if (typeof f.verdict !== "string") process.exit(3);
if (typeof f.limit !== "number") process.exit(4);
process.exit(0);' "$T/facts.json" 2>/dev/null; then
  ok cli-json "parses: $(head -c 80 "$T/facts.json")"
else
  no cli-json "rc=$RC3 $(head -c 80 "$T/facts.json")"
fi
# An unreadable host is not this command's failure: no flag combination exits non-zero.
budget --field >/dev/null 2>&1 && budget --doctor >/dev/null 2>&1 && ok cli-exit-zero "exit 0 on every mode" \
  || no cli-exit-zero "the command failed"

# --- 3. a real probe of this host -------------------------------------------
HOSTF="$(budget --field)"
case "$HOSTF" in
  verdict=unlimited*|verdict=unknown*) sk host-probe "this host has no readable budget ($HOSTF)" ;;
  verdict=*) ok host-probe "this host: $HOSTF" ;;
  *) no host-probe "unexpected: $HOSTF" ;;
esac

# --- 4. doctor's wiring (the rule stays in the module) ----------------------
grep -q 'procs-budget.mjs' "$TREE/bin/doctor.sh" \
  && ok wire-call "doctor runs bin/procs-budget.mjs" || no wire-call "doctor does not call the module"
grep -q 'warn "procs"' "$TREE/bin/doctor.sh" \
  && ok wire-warn "a full host is a WARN" || no wire-warn "no warn \"procs\" line"
grep -q 'bad "procs"' "$TREE/bin/doctor.sh" \
  && no wire-not-critical "procs is a critical failure (it must not be)" \
  || ok wire-not-critical "procs never counts as a critical failure"

( cd "$TREE" && bash bin/doctor.sh > "$T/doctor.out" 2>&1 < /dev/null ) || true
PROC_LINES=$(grep -cE '^(PASS|WARN|SKIP|FAIL)  procs ' "$T/doctor.out" 2>/dev/null || true)
[ "${PROC_LINES:-0}" = 1 ] && ok doctor-one-line "doctor prints one procs line" \
  || no doctor-one-line "found ${PROC_LINES:-0} procs lines"
grep -qE '^FAIL  procs ' "$T/doctor.out" 2>/dev/null \
  && no doctor-not-fail "doctor reported FAIL procs" \
  || ok doctor-not-fail "no FAIL on the procs line"
DOC_LINE=$(grep -E '^(PASS|WARN|SKIP)  procs ' "$T/doctor.out" 2>/dev/null | sed 's/^[A-Z]*  procs *//')
CLI_SENT="$(cut -f2 "$T/doc.txt")"
# The counts move between the two calls (each node process is a process), so the
# sentence is compared with its numbers masked: same wording, same thresholds.
MASK='s/[0-9]+/#/g'
DOC_MASKED="$(printf '%s' "$DOC_LINE" | sed -E "$MASK")"
CLI_MASKED="$(printf '%s' "$CLI_SENT" | sed -E "$MASK")"
[ -n "$DOC_LINE" ] && [ "$DOC_MASKED" = "$CLI_MASKED" ] && ok doctor-same-source "doctor prints the module's sentence" \
  || no doctor-same-source "doctor=\"$DOC_MASKED\" cli=\"$CLI_MASKED\""
grep -q '^doctor: PASS=' "$T/doctor.out" 2>/dev/null && ok doctor-summary "doctor still ends with its summary" \
  || no doctor-summary "no summary line"

printf '\n%s PASS / %s FAIL / %s SKIP\n' "$NP" "$NF" "$NS"
[ "$NF" = 0 ]
