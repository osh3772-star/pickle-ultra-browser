#!/usr/bin/env bash
# selftest-intake.sh — one command that checks the whole intake harness.
#
# Creates two throwaway profiles (10 email-style logins with 6 passwords;
# 8 student-id + social logins with 0 passwords), builds a REAL private sheet
# for each with `vault-sheet-init.sh`, re-runs it to prove idempotency, adds a
# login to prove only the new row is appended, fills two password cells the way
# the user would, runs `intake-all --source sheet`, and checks that the cells
# are cleared and the values landed in a throwaway vault.
#
# Everything it creates is removed afterwards (sheets to the trash, temp dirs
# deleted). No value is ever printed.
#
#   bash extensions/vault-intake/selftest-intake.sh
#   bash extensions/vault-intake/selftest-intake.sh --keep     # keep the temp dir
#
# Options: --keep (selftest-intake.mjs has no other)
#
# Exit codes: 0 every check passed · 1 a check failed, or fail code=node when node
#             was not found · 2 no Google access
#             (in that case use extensions/vault-intake/vault-form.sh + extensions/vault-intake/intake.sh --source file)
set -uo pipefail
# -h/--help prints this header and exits 0 before the configuration is sourced
# and before node is looked for (na9 28차 P-119, ported 2026-12-05): a help request
# used to need a config file and a node binary to answer `fail code=node`.
case "${1:-}" in
  -h|--help) sed -n '2,/^set -uo pipefail/{/^set -uo pipefail/d;p}' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../../bin/pu-config.sh"
NODE="$(pu_node)" || { echo "fail code=node reason=node-not-found"; exit 1; }
exec "$NODE" "$HERE/selftest-intake.mjs" "$@"
