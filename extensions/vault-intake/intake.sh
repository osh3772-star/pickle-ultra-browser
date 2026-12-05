#!/usr/bin/env bash
# intake.sh — move the rows the user filled in into the vault.
#
#   bash extensions/vault-intake/intake.sh                          # auto: sheet if configured and readable, else the local form
#   bash extensions/vault-intake/intake.sh --source sheet           # the private Google Sheet
#   bash extensions/vault-intake/intake.sh --source file            # the local form (inbox.tsv / inbox.csv)
#   bash extensions/vault-intake/intake.sh --source file --file P   # a specific returned form
#   bash extensions/vault-intake/intake.sh --source sheet --delete-sheet
#                                                     # intake, then delete the sheet FILE
#                                                     # (a cleared cell stays in the sheet’s
#                                                     #  version history; a deleted file does not)
#   bash extensions/vault-intake/intake.sh --drop-sheet # delete the configured sheet FILE
#                                                     # without an intake (giving up)
# Only a sheet this tool created is ever deleted (config sheet_created=yes); a
# sheet passed in with --sheet-id, or an older config without that field, is
# refused with reason=user-sheet. --dry-run prints would=delete-sheet and stops.
# (There is no --test mode. tests/test-intake-file.sh builds a throwaway vault and
#  home, writes a form, fills it and runs this same command end to end.)
#
# Two sources, one rule: the values travel gog stdout / file -> vault stdin
# only, are never printed or logged, and the row is cleared once it is stored.
# With --source file and every row stored, the form and its copies under
# attachments/ are shredded and deleted (pass --attachments-dir for a chat
# attachment folder outside the default).
#
# The sheet id comes from the config file (~/.config/pickle-ultra/config.json),
# never from a constant in this script, so one checkout serves many users.
# A sheet that cannot be read falls back to the local form once — no retry loop.
#
# Every option of intake-all.mjs is accepted here and passed through:
#   --source auto|sheet|file · --file PATH · --sheet-id ID · --range RANGE ·
#   --gog CMD · --attachments-dir DIR · --delete-sheet · --drop-sheet · --dry-run
#
# Exit codes: 0 all rows stored and cleared · 1 something failed (see the lines),
#   or fail code=node when node was not found · 2 an option it does not know
#   (every code but the node one is intake-all.mjs's own answer)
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
GOG="${PU_GOG:-gog}"
exec "$NODE" "$HERE/intake-all.mjs" --gog "$GOG" "$@"
