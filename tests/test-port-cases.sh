#!/usr/bin/env bash
# test-port-cases.sh — the na9 15차 port, offline: one summary line for the runner.
#
#   bash tests/test-port-cases.sh
#
# Runs the browser-free cases that came with the port. Each case file drives the
# REAL page code run.sh / cdp-daemon.mjs builds (read out of the file, not a copy)
# against a small document stand-in; none of them starts Chrome or a daemon.
#
#   tests/test-doctor-perms.sh    doctor's vault permission verdict (P-43)
#   tests/extract-port-cases.mjs  extract's row cap and total= (P-45)
#   tests/refs-cap-port-cases.mjs the element listing says it was cut (P-46)
#   tests/scroll-cases.mjs        scroll says what moved (P-47)
#   tests/value-cases.mjs         the value rule and its page copy (P-48)
#   tests/type-value-port-cases.mjs  the `type` block end to end (P-48)
#   tests/mark-line-cases.mjs     the %%MARK%% line (P-49, P-52 href_len=)
#   tests/type-field-cases.mjs    can text go into this element (P-51, na9 16차)
#
# Exit 0 only when every one prints 0 FAIL.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-port-cases: node not found" >&2; exit 1; }

NP=0; NF=0
run() { # label command...
  local label="$1"; shift
  local out rc pf
  out=$("$@" 2>&1); rc=$?
  pf=$(printf '%s\n' "$out" | grep -oE '[0-9]+ PASS / [0-9]+ FAIL' | tail -1)
  if [ -z "$pf" ]; then
    printf 'FAIL  %-14s no summary (rc=%s)\n' "$label" "$rc"
    printf '%s\n' "$out" | tail -5 | sed 's/^/       /'
    NF=$((NF+1)); return 0
  fi
  local p f
  p=${pf%% PASS*}; f=$(printf '%s' "$pf" | sed 's/.*\/ \([0-9]*\) FAIL/\1/')
  NP=$((NP+p)); NF=$((NF+f))
  [ "$f" = "0" ] && printf 'PASS  %-14s %s\n' "$label" "$pf" \
                 || { printf 'FAIL  %-14s %s\n' "$label" "$pf"; printf '%s\n' "$out" | grep '^FAIL' | head -8 | sed 's/^/       /'; }
}

run doctorperms bash "$HERE/test-doctor-perms.sh"
run extract "$NODE" "$HERE/extract-port-cases.mjs" "$TREE"
run refscap "$NODE" "$HERE/refs-cap-port-cases.mjs" "$TREE"
run scroll "$NODE" "$HERE/scroll-cases.mjs" "$TREE"
run value "$NODE" "$HERE/value-cases.mjs"
run typevalue "$NODE" "$HERE/type-value-port-cases.mjs" "$TREE"
run markline "$NODE" "$HERE/mark-line-cases.mjs" "$TREE"
run typefield "$NODE" "$HERE/type-field-cases.mjs"

echo "portcases: PASS=$NP FAIL=$NF"
[ "$NF" -eq 0 ]
