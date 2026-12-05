#!/usr/bin/env bash
# vault-form.sh — write the intake form as a local file (no Google needed).
#
# Use when the agent's Google account is not connected, so the private sheet
# cannot be created or read: the same three columns (사이트 / 아이디 / 비밀번호)
# travel as a file that the user opens on their own phone, fills in the
# password column only, and sends back through chat. `extensions/vault-intake/intake.sh`
# (or `intake-all.mjs --source file`) imports it into the vault and shreds it.
#
#   bash extensions/vault-intake/vault-form.sh                       # .tsv at $PICKLE_ULTRA_HOME/inbox.tsv
#   bash extensions/vault-intake/vault-form.sh --format csv          # widest app support
#   bash extensions/vault-intake/vault-form.sh --from-json f.json    # offline/test source
#   bash extensions/vault-intake/vault-form.sh --out /path/form.tsv
#
# The usernames are pre-filled from the vault's login list (metadata only —
# no password or TOTP value is read or printed). The file is written 0600.
# Re-running keeps a value the user already typed and only appends new sites.
#
# Every option of vault-form.mjs is accepted here and passed through:
#   --from-json FILE · --format tsv|csv|xlsx · --out PATH · --vault-cli CMD ·
#   --agent-name NAME · --json
#
# Exit codes: 0 ok/skip · 1 fail (see the one-line result) or fail code=node when
#   node was not found · 2 an option it does not know (every code but the node one
#   is vault-form.mjs's own answer)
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
exec "$NODE" "$HERE/vault-form.mjs" "$@"
