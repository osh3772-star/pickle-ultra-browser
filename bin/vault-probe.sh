#!/usr/bin/env bash
# vault-probe.sh — "can the vault actually RUN?" (P-30, 2026-11-29)
#
# doctor.sh used to answer a different question: does agent-vault/vault.py EXIST
# (`:62~64`), and does `import cryptography` work. A vault whose imports resolve
# can still die at RUN time — a half-installed module, a missing OS package, or a
# user-site install hidden by PYTHONNOUSERSITE — and then every real use fails
# while doctor said "ready" (measured upstream in Muse f1f1529a: `vault.py list`
# died on import; doctor had only checked that the file was there). So the probe
# RUNS one command whose stdout is thrown away: `list` names entries, and nothing
# here prints them.
#
# Everything is a function so tests/test-doctor-probe.sh can source this file and
# drive it with a fake vault.py. The rule is what the test locks, not a doctor run
# in whatever environment a round happens to have.

# pu_vault_probe <python> <vault.py> [timeout-s]
#   prints: ok | ok:retried | missing:<module> | fail:<one line>
#     ok:retried  — the first run failed on an import AND PYTHONNOUSERSITE was set;
#                   the retry with that variable cleared worked. The finding is
#                   about the caller's environment, not about the vault.
#     missing:<m> — a ModuleNotFoundError names the module (that is the fix).
#     fail:<line> — anything else; the LAST stderr line only (a traceback's first
#                   lines are paths, and the tail is the reason).
pu_vault_probe() {
  local py="${1:-python3}" script="${2:-}" tmo="${3:-20}"
  [ -n "$script" ] || { printf 'fail:no-script'; return 0; }
  [ -f "$script" ] || { printf 'missing:vault.py'; return 0; }
  local errf rc retried=""
  errf="$(mktemp "${TMPDIR:-/tmp}/vaultprobe-XXXXXX" 2>/dev/null)" || { printf 'fail:no-temp'; return 0; }
  rc=0
  timeout "$tmo" "$py" "$script" list >/dev/null 2>"$errf" || rc=$?
  if [ "$rc" -ne 0 ] && [ -n "${PYTHONNOUSERSITE:-}" ] && grep -q 'ModuleNotFoundError' "$errf" 2>/dev/null; then
    rc=0
    env -u PYTHONNOUSERSITE timeout "$tmo" "$py" "$script" list >/dev/null 2>"$errf" || rc=$?
    retried=1
  fi
  if [ "$rc" -eq 0 ]; then
    rm -f "$errf"
    [ -n "$retried" ] && printf 'ok:retried' || printf 'ok'
    return 0
  fi
  local mod line
  mod="$(grep -o "No module named '[^']*'" "$errf" 2>/dev/null | head -1 | sed "s/No module named '//; s/'$//")"
  if [ -n "$mod" ]; then rm -f "$errf"; printf 'missing:%s' "$mod"; return 0; fi
  if [ "$rc" -eq 124 ]; then rm -f "$errf"; printf 'fail:timed out after %ss' "$tmo"; return 0; fi
  line="$(grep -v '^[[:space:]]*$' "$errf" 2>/dev/null | tail -1 | cut -c1-160)"
  rm -f "$errf"
  printf 'fail:%s' "${line:-exit $rc}"
}

# pu_intake_path <tree> <sheet-configured yes|no>
#   prints: A  — the sheet connector is there AND a sheet is configured (today's
#                recommended path: the user fills a private sheet)
#           B  — only the local form is usable (sheet code present but no sheet
#                configured still counts here: the form is what would be produced)
#           none — nothing to hand a password over with
pu_intake_path() {
  local tree="${1:-}" sheet="${2:-no}"
  local dir="$tree/extensions/vault-intake"
  local hasSheet=0 hasForm=0
  [ -f "$dir/vault-sheet.mjs" ] && [ -f "$dir/vault-sheet-init.sh" ] && hasSheet=1
  [ -f "$dir/vault-form.sh" ] && hasForm=1
  if [ "$hasSheet" = 1 ] && [ "$sheet" = yes ]; then printf 'A'; return 0; fi
  if [ "$hasSheet" = 1 ] || [ "$hasForm" = 1 ]; then printf 'B'; return 0; fi
  printf 'none'
}

# pu_intake_sheet_configured <config.json>
#   prints yes|no. A sheet id is not a secret but it is private, so only its
#   PRESENCE is reported — never the id, the title or the range.
pu_intake_sheet_configured() {
  local f="${1:-}"
  if [ -z "$f" ] || [ ! -f "$f" ]; then printf 'no'; return 0; fi
  python3 - "$f" 2>/dev/null <<'PY' || printf 'no'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    print("no"); raise SystemExit
print("yes" if str((d or {}).get("sheet_id") or "").strip() else "no")
PY
}
