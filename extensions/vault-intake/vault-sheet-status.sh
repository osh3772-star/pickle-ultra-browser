#!/usr/bin/env bash
# vault-sheet-status.sh — should I run intake now?
#
# Prints counts only, never a value and never a username:
#   status source=sheet listed=<n> waiting=<n> unfilled=<n> checked_at=<iso>
#   status source=inbox listed=<n> waiting=<n> unfilled=<n> checked_at=<iso> path=<file>
#   skip no-form                     (nothing built yet)
#   fail code=read                   (sheet configured but unreadable -> fall back to the form)
#
#   waiting   rows with a password cell filled   -> run extensions/vault-intake/intake.sh now
#   unfilled  sites still without a password     -> nothing to do yet
#
# The run is recorded as last_status_at in the config file, so the agent can
# say when it last looked. Values never enter this path.
#
#   bash extensions/vault-intake/vault-sheet-status.sh           # one line
#   bash extensions/vault-intake/vault-sheet-status.sh --json    # same fields as JSON
#
# This entry point runs `vault-sheet.mjs status`; `vault-sheet-init.sh` is the
# `init` half. Options (status's own, and only these): --gog CMD · --json
#   The rest of vault-sheet.mjs's options belong to init: this entry point refuses
#   them (exit 2) rather than passing them on.
#
# Exit codes: 0 a line was printed (including skip no-form) · 1 fail or
#   fail code=node when node was not found · 2 an option it does not know (every
#   code but the node one is the vault's own answer)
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
exec "$NODE" "$HERE/vault-sheet.mjs" status "$@"
