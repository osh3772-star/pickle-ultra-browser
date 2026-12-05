#!/usr/bin/env bash
# vault-sheet-init.sh — create (or top up) the user's private intake sheet.
#
# Run ONCE after install, with the installing agent's own user:
#   bash extensions/vault-intake/vault-sheet-init.sh                 # read the agent's vault login list
#   bash extensions/vault-intake/vault-sheet-init.sh --new           # force a fresh sheet
#   bash extensions/vault-intake/vault-sheet-init.sh --from-json f   # offline/test source
#
# What ends up in the sheet:
#   tab "in"   A: 사이트   B: 아이디 (prefilled from the vault)   C: 비밀번호 (empty, user fills)
#   E1/F1      sites that sign in with a social account instead of a password
#
# No password or TOTP value is read or printed at any point; the vault CLI
# exposes metadata only.
#
# This entry point runs `vault-sheet.mjs init`; `vault-sheet-status.sh` is the
# `status` half. Options (init's own): --gog CMD · --json · --from-json FILE ·
#   --agent-name NAME · --new · --dry-run · --no-format
#
# Exit codes: 0 ok/skip · 1 fail (see the one-line result) or fail code=node when
#   node was not found · 2 an option it does not know (every code but the node one
#   is vault-sheet.mjs's own answer)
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
exec "$NODE" "$HERE/vault-sheet.mjs" init "$@"
