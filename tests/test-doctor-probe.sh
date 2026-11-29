#!/usr/bin/env bash
# test-doctor-probe.sh — "can the vault RUN?" without a real vault (P-30, 2026-11-29)
#
# What is locked:
#   1. doctor.sh asks the execution question, not the existence question — the
#      two lines exist, and doctor still finishes with its summary line.
#   2. bin/vault-probe.sh's rule, driven by fake vault.py files:
#        exit 0                     -> ok
#        ModuleNotFoundError        -> missing:<module> (the fix is the name)
#        any other failure          -> fail:<last stderr line>
#        timeout                    -> fail:timed out
#        PYTHONNOUSERSITE hiding    -> ok:retried (the environment is the finding,
#                                      not the vault)
#   3. the intake path is a 3-way answer (A sheet / B local form / none) and the
#      config question answers yes/no WITHOUT printing the sheet id.
#
# Nothing here touches the real vault, the real config, or a browser.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
. "$TREE/bin/vault-probe.sh"

T="$(mktemp -d "${TMPDIR:-/tmp}/vprobe-XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-26s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-26s %s\n' "$1" "$2"; }
PY="$(command -v python3 || true)"      # the fake vaults are python (the real one is)
[ -n "$PY" ] || { echo "test-doctor-probe: python3 not found" >&2; exit 1; }

# ---- 1. doctor.sh wiring ----------------------------------------------------
bash -n "$TREE/bin/doctor.sh" 2>/dev/null && bash -n "$TREE/bin/vault-probe.sh" 2>/dev/null \
  && ok syntax "doctor.sh and vault-probe.sh parse" || no syntax "shell syntax error"
grep -q 'pu_vault_probe' "$TREE/bin/doctor.sh" \
  && ok wire-probe "doctor runs the vault probe" || no wire-probe "doctor never calls pu_vault_probe"
grep -q 'pu_intake_path' "$TREE/bin/doctor.sh" \
  && ok wire-intake "doctor reports the intake path" || no wire-intake "doctor has no intake line"

DOC_OUT="$T/doctor.out"
# --smoke would boot a browser-less daemon; plain doctor is checks-only. Its
# network line may WARN (no outbound HTTPS in this container) — not our subject.
bash "$TREE/bin/doctor.sh" > "$DOC_OUT" 2>&1
DRC=$?
if grep -qE '^(PASS|WARN|SKIP|FAIL)  vault-runnable' "$DOC_OUT"; then
  ok doctor-vault-runnable "$(grep -E '^(PASS|WARN|SKIP|FAIL)  vault-runnable' "$DOC_OUT" | head -1 | cut -c1-110)"
else
  no doctor-vault-runnable "no vault-runnable line in doctor output"
fi
if grep -qE '^(PASS|WARN|SKIP|FAIL)  intake' "$DOC_OUT"; then
  ok doctor-intake "$(grep -E '^(PASS|WARN|SKIP|FAIL)  intake' "$DOC_OUT" | head -1 | cut -c1-110)"
else
  no doctor-intake "no intake line in doctor output"
fi
if grep -q '^doctor: PASS=' "$DOC_OUT"; then
  ok doctor-summary "$(grep '^doctor: PASS=' "$DOC_OUT" | tail -1)"
else
  no doctor-summary "doctor printed no summary (rc=$DRC)"
fi

# ---- 2. the probe's rule, with fake vaults ---------------------------------
mk() { # name, body -> path
  local f="$T/$1"; shift; printf '%s\n' "$@" > "$f"; printf '%s' "$f"
}
V_OK="$(mk vault-ok 'import sys' 'print("site-a")')"
V_IMPORT="$(mk vault-import 'import sys' 'sys.stderr.write("Traceback (most recent call last):\n")' 'sys.stderr.write("ModuleNotFoundError: No module named '\''cryptography'\''\n")' 'sys.exit(1)')"
V_OTHER="$(mk vault-other 'import sys' 'sys.stderr.write("Traceback (most recent call last):\n")' 'sys.stderr.write("ValueError: vault meta is unreadable\n")' 'sys.exit(3)')"
V_SLOW="$(mk vault-slow 'import time' 'time.sleep(5)')"
# Succeeds only when PYTHONNOUSERSITE is NOT set (the user-site install is hidden).
V_USERSITE="$(mk vault-usersite 'import os, sys' 'if os.environ.get("PYTHONNOUSERSITE"):' '    sys.stderr.write("ModuleNotFoundError: No module named '\''cryptography'\''\n")' '    sys.exit(1)' 'print("ok")')"

case "$(pu_vault_probe "$PY" "$V_OK" 10)" in
  ok) ok probe-ok "exit 0 -> ok" ;; *) no probe-ok "got '$(pu_vault_probe "$PY" "$V_OK" 10)'" ;;
esac
case "$(pu_vault_probe "$PY" "$V_IMPORT" 10)" in
  "missing:cryptography") ok probe-missing "names the module" ;; *) no probe-missing "got '$(pu_vault_probe "$PY" "$V_IMPORT" 10)'" ;;
esac
case "$(pu_vault_probe "$PY" "$V_OTHER" 10)" in
  fail:*ValueError*) ok probe-fail "reports the last stderr line: $(pu_vault_probe "$PY" "$V_OTHER" 10 | cut -c1-60)" ;;
  *) no probe-fail "got '$(pu_vault_probe "$PY" "$V_OTHER" 10)'" ;;
esac
case "$(pu_vault_probe "$PY" "$V_SLOW" 1)" in
  "fail:timed out after 1s") ok probe-timeout "a hung vault is a failure, not a pass" ;;
  *) no probe-timeout "got '$(pu_vault_probe "$PY" "$V_SLOW" 1)'" ;;
esac
RETRIED="$(PYTHONNOUSERSITE=1 pu_vault_probe "$PY" "$V_USERSITE" 10)"
case "$RETRIED" in
  ok:retried) ok probe-usersite "the retry names the environment, not the vault" ;;
  *) no probe-usersite "got '$RETRIED'" ;;
esac
# Without the variable set, the same fake is simply ok (the retry is not invented).
case "$(pu_vault_probe "$PY" "$V_USERSITE" 10)" in
  ok) ok probe-no-retry "no retry when nothing was hidden" ;; *) no probe-no-retry "got '$(pu_vault_probe "$PY" "$V_USERSITE" 10)'" ;;
esac
# stdout is never echoed by the probe: an entry name must not reach the log.
printf 'print("SECRET-ENTRY-NAME")\n' > "$T/vault-echo.py"
if pu_vault_probe "$PY" "$T/vault-echo.py" 10 | grep -q 'SECRET-ENTRY-NAME'; then
  no probe-quiet "the probe printed the vault's stdout"
else
  ok probe-quiet "the entry list never reaches the output"
fi

# ---- 3. intake: paths and the config question ------------------------------
FAKE="$T/fake-tree/extensions/vault-intake"
mkdir -p "$FAKE"
[ "$(pu_intake_path "$T/fake-tree" no)" = none ] && ok intake-none "no plugin -> none" || no intake-none "got '$(pu_intake_path "$T/fake-tree" no)'"
: > "$FAKE/vault-form.sh"
[ "$(pu_intake_path "$T/fake-tree" no)" = B ] && ok intake-form "local form -> B" || no intake-form "got '$(pu_intake_path "$T/fake-tree" no)'"
: > "$FAKE/vault-sheet.mjs"; : > "$FAKE/vault-sheet-init.sh"
[ "$(pu_intake_path "$T/fake-tree" no)" = B ] && ok intake-sheet-unconfigured "sheet code without a sheet -> B" || no intake-sheet-unconfigured "got '$(pu_intake_path "$T/fake-tree" no)'"
[ "$(pu_intake_path "$T/fake-tree" yes)" = A ] && ok intake-sheet "sheet code + configured sheet -> A" || no intake-sheet "got '$(pu_intake_path "$T/fake-tree" yes)'"

printf '{"sheet_id":"1AbC-private-id","sheet_title":"P"}\n' > "$T/cfg.json"
[ "$(pu_intake_sheet_configured "$T/cfg.json")" = yes ] && ok cfg-yes "a sheet id is present" || no cfg-yes "got '$(pu_intake_sheet_configured "$T/cfg.json")'"
printf '{"sheet_title":"P"}\n' > "$T/cfg2.json"
[ "$(pu_intake_sheet_configured "$T/cfg2.json")" = no ] && ok cfg-no "no sheet id -> no" || no cfg-no "got '$(pu_intake_sheet_configured "$T/cfg2.json")'"
[ "$(pu_intake_sheet_configured "$T/nope.json")" = no ] && ok cfg-missing "missing file -> no" || no cfg-missing "got '$(pu_intake_sheet_configured "$T/nope.json")'"
printf 'not json\n' > "$T/cfg3.json"
[ "$(pu_intake_sheet_configured "$T/cfg3.json")" = no ] && ok cfg-broken "broken json -> no" || no cfg-broken "got '$(pu_intake_sheet_configured "$T/cfg3.json")'"
# The id itself must never be printed, only that one exists.
if pu_intake_sheet_configured "$T/cfg.json" | grep -q '1AbC-private-id'; then
  no cfg-quiet "the sheet id was printed"
else
  ok cfg-quiet "the sheet id never appears in the answer"
fi

printf '\n%d PASS / %d FAIL\n' "$NP" "$NF"
[ "$NF" = 0 ]
