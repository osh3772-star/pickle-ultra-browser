#!/usr/bin/env bash
# vault-intake-route.sh — the one deterministic entry point for "I'll put my
# logins into the vault / the sheet / the ultra vault" (2026-11-29).
#
# Why this file exists: the intake path has two branches (a private Google
# sheet, or a local form file), and an agent that reaches the second branch
# after failing the first tends to stop there and ASK the user to connect
# Google — leaving the user with nothing to do in the meantime. The rule this
# script enforces is the opposite: the first branch is tried once, and when it
# is unavailable the Google connection request and a ready-to-fill CSV form are
# produced in the SAME run, in one line, so both can be handed over together.
#
#   bash extensions/vault-intake/vault-intake-route.sh
#   bash extensions/vault-intake/vault-intake-route.sh --json
#   bash extensions/vault-intake/vault-intake-route.sh --no-sheet        # form only
#   bash extensions/vault-intake/vault-intake-route.sh --intake FILE     # store a returned form
#   bash extensions/vault-intake/vault-intake-route.sh --from-json F     # offline/test source
#   bash extensions/vault-intake/vault-intake-route.sh --out DIR         # where inbox.csv goes
#
# Contract (stdout is ONE line, and never carries a value):
#   route source=sheet sheet=ok created=yes|no rows=<n> sheet_url=<url> next=send_sheet
#   route source=file  reason=gog_unavailable|sheet_failed|no_sheet rows=<n> format=csv
#                      form=<path> connect=google-drive next=send_form+connect
#   route source=file  reason=... form=<path> connect=- next=send_form      (--no-sheet)
#   intake ok site=<site> cleared=yes ...                                   (--intake)
#   fail code=<sheet+form|node> reason=<...>
# Exit: 0 when something is ready to hand to the user (or the intake ran),
#       1 when neither branch produced anything.
#
# Rules that are not negotiable here (they are the boundary, not the plumbing):
#   * only METADATA is read (site, username, whether a password exists); a
#     value is never printed, echoed or stored outside the vault;
#   * the form is written 0600 by vault-form.mjs and travels as a chat file;
#   * a returned form goes to intake.sh --source file, which stores the row and
#     shreds the file — this script never prints the file's contents.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../../bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "fail code=node reason=node-not-found"; exit 1; }

# Test seams: the two branches can be pointed at stand-ins so the routing rules
# are provable without a connected Google account (tests/test-vault-route.sh).
SHEET_BIN="${PU_SHEET_INIT:-$HERE/vault-sheet-init.sh}"
FORM_BIN="${PU_FORM_BIN:-$HERE/vault-form.sh}"

JSON=0; NO_SHEET=0; INTAKE=""; FROM_JSON=""; OUTDIR=""
while [ $# -gt 0 ]; do
  case "${1:-}" in
    --json) JSON=1; shift ;;
    --no-sheet) NO_SHEET=1; shift ;;
    --intake) INTAKE=${2:?--intake needs a file}; shift 2 ;;
    --intake=*) INTAKE=${1#--intake=}; shift ;;
    --from-json) FROM_JSON=${2:?--from-json needs a file}; shift 2 ;;
    --from-json=*) FROM_JSON=${1#--from-json=}; shift ;;
    --out) OUTDIR=${2:?--out needs a directory}; shift 2 ;;
    --out=*) OUTDIR=${1#--out=}; shift ;;
    -h|--help) sed -n '2,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "fail code=usage reason=$(printf '%s' "$1" | tr -d '\n')" >&2; exit 2 ;;
  esac
done

json_out() { # key=value ... -> the same facts as JSON on one line
  python3 -c '
import json, sys
d = {}
for a in sys.argv[1:]:
    k, _, v = a.partition("=")
    d[k] = v
print(json.dumps(d, ensure_ascii=False))' "$@"
}

# ---------------------------------------------------------------- 1. intake mode
# A form the user sent back: store it and shred it. Values only travel
# file -> vault stdin inside intake-all.mjs; this script passes the path only.
if [ -n "$INTAKE" ]; then
  OUT=$(bash "$HERE/intake.sh" --source file --file "$INTAKE" 2>&1); RC=$?
  printf '%s\n' "$OUT"
  [ $JSON = 1 ] && json_out mode=intake file="$INTAKE" rc="$RC"
  exit $RC
fi

# ---------------------------------------------------------------- 2. sheet branch
SHEET_LINE=""
if [ $NO_SHEET = 0 ]; then
  SHEET_ARGS=()
  [ -n "$FROM_JSON" ] && SHEET_ARGS+=(--from-json "$FROM_JSON")
  SHEET_LINE=$(bash "$SHEET_BIN" "${SHEET_ARGS[@]:-}" 2>&1)
  SRC_RC=$?
  case "$SHEET_LINE" in
    ok\ sheet_id=*)
      # The sheet exists: that is the intake surface. No form is needed, but the
      # user is told which one line to expect.
      ROWS=$(printf '%s\n' "$SHEET_LINE" | sed -n 's/.* rows=\([0-9]*\).*/\1/p')
      URL=$(printf '%s\n' "$SHEET_LINE" | sed -n 's/.* url=\([^ ]*\).*/\1/p')
      CREATED=$(printf '%s\n' "$SHEET_LINE" | sed -n 's/.* created=\([a-z]*\).*/\1/p')
      LINE="route source=sheet sheet=ok created=${CREATED:-?} rows=${ROWS:-0} sheet_url=${URL:-?} next=send_sheet"
      [ -s "$SHEET_LINE" ] && printf '%s\n' "$SHEET_LINE" >&2
      if [ $JSON = 1 ]; then
        echo "$LINE"
        json_out mode=sheet created="${CREATED:-?}" rows="${ROWS:-0}" sheet_url="${URL:-}" next=send_sheet
      else
        echo "$LINE"
      fi
      exit 0
      ;;
    *)
      # Not connected / failed: keep the reason for the report and fall through
      # to the form in the SAME run. Never stop here waiting for Google.
      REASON=gog_unavailable
      case "$SHEET_LINE" in *code=gog*|*not*signed*in*|*code=config*) REASON=gog_unavailable ;; *) REASON=sheet_failed ;; esac
      [ -n "$SHEET_LINE" ] && printf '%s\n' "$SHEET_LINE" >&2
      ;;
  esac
else
  REASON=no_sheet
fi

# ---------------------------------------------------------------- 3. form branch
# Always reached when the sheet branch did not produce a sheet. The form is the
# artifact the user can act on right now; the Google request goes with it.
FORM_ARGS=(--format csv)
[ -n "$FROM_JSON" ] && FORM_ARGS+=(--from-json "$FROM_JSON")
# Where the CSV goes: --out DIR, else $PICKLE_ULTRA_INBOX (extension swapped
# to .csv), else <home>/inbox.csv — the same rule vault-form.mjs uses.
if [ -n "$OUTDIR" ]; then
  mkdir -p "$OUTDIR" 2>/dev/null || true
  FORM_ARGS+=(--out "$OUTDIR/inbox.csv")
else
  __base="${PICKLE_ULTRA_INBOX:-${PICKLE_ULTRA_HOME:-$PU_HOME}/inbox.csv}"
  case "$__base" in
    *.csv|*.CSV) __out="$__base" ;;
    *.*) __out="${__base%.*}.csv" ;;
    *) __out="$__base.csv" ;;
  esac
  FORM_ARGS+=(--out "$__out")
fi
FORM_LINE=$(bash "$FORM_BIN" "${FORM_ARGS[@]}" 2>&1)
FORM_RC=$?
case "$FORM_LINE" in
  ok\ form=*)
    FORM=$(printf '%s\n' "$FORM_LINE" | sed -n 's/.* form=\([^ ]*\).*/\1/p')
    ROWS=$(printf '%s\n' "$FORM_LINE" | sed -n 's/.* rows=\([0-9]*\).*/\1/p')
    printf '%s\n' "$FORM_LINE" >&2
    if [ "$REASON" = no_sheet ]; then CONNECT=-; else CONNECT=google-drive; fi
    if [ "$CONNECT" = google-drive ]; then
      LINE="route source=file reason=$REASON rows=${ROWS:-0} format=csv form=${FORM:-?} connect=google-drive next=send_form+connect"
    else
      LINE="route source=file reason=$REASON rows=${ROWS:-0} format=csv form=${FORM:-?} connect=- next=send_form"
    fi
    if [ $JSON = 1 ]; then
      echo "$LINE"
      json_out mode=file reason="$REASON" rows="${ROWS:-0}" format=csv form="${FORM:-}" connect="$CONNECT" next=send_form
    else
      echo "$LINE"
      # The two things to hand over, in words an agent can paste: the request to
      # connect Google, and the file path (the app sends it as a chat file).
      echo "attach=$FORM" >&2
      [ "$CONNECT" = google-drive ] && echo "connect=구글 드라이브/시트 연결을 함께 요청한다 (연결되면 같은 표를 시트로 만든다)" >&2
    fi
    exit 0
    ;;
  *)
    printf '%s\n' "$FORM_LINE" >&2
    echo "fail code=sheet+form reason=no_intake_surface"
    [ $JSON = 1 ] && json_out mode=none reason=no_intake_surface
    exit 1
    ;;
esac
