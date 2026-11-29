#!/usr/bin/env bash
# test-vault-route.sh — the deterministic intake routing rule (P-01b, 2026-11-29).
#
#   bash tests/test-vault-route.sh
#
# What is asserted (each one is the rule, not an implementation detail):
#   1. Google unavailable  -> ONE run produces the Google connection request AND
#      a ready-to-fill CSV (inbox.csv, mode 0600); it does not stop and ask.
#   2. that CSV carries the usernames (metadata) and an EMPTY password column.
#   3. --no-sheet -> form only, connect=- (the user said they do not want a sheet).
#   4. sheet available -> the sheet line, no form, next=send_sheet.
#   5. neither branch works -> exit 1 with fail code=sheet+form (not a quiet 0).
#   6. a returned form goes through `--intake FILE`: stored, shredded, and the
#      value never appears in any output.
# No network, no real vault: a throwaway vault/home, and stand-ins for the two
# branches via PU_SHEET_INIT / PU_FORM_BIN.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-vault-route: node not found" >&2; exit 1; }

T="$(mktemp -d "$TMPDIR/route-XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
export PICKLE_ULTRA_HOME="$T/home"
export PU_VAULT_DIR="$T/vault"
mkdir -p "$PICKLE_ULTRA_HOME" "$PU_VAULT_DIR"
python3 "$TREE/agent-vault/vault.py" init >/dev/null 2>&1 || { echo "test-vault-route: vault init failed"; exit 1; }
export PU_GOG="$T/gog-missing"          # no Google CLI on this host's PATH stub

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-20s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-20s %s\n' "$1" "$2"; }
has() { case "$2" in *"$3"*) ok "$1" "$4" ;; *) no "$1" "missing '$3' in: $(printf '%s' "$2" | head -2 | tr '\n' ' ' | cut -c1-200)" ;; esac; }

cat > "$T/logins.json" <<'JSON'
[{"site":"example.test","username":"me@example.test","password":true,"method":"password"},
 {"site":"second.test","username":"me2@example.test","password":false,"method":"oauth"}]
JSON

ROUTE="$TREE/extensions/vault-intake/vault-intake-route.sh"

# ---------------------------------------------------------------- 1. no Google
OUT=$(bash "$ROUTE" --from-json "$T/logins.json" 2>"$T/err1"); RC=$?
has form-branch "$OUT" "route source=file" "Google unavailable -> form branch"
has form-reason "$OUT" "reason=gog_unavailable" "the reason is named"
has form-connect "$OUT" "connect=google-drive" "the Google request travels WITH the form"
has form-next "$OUT" "next=send_form+connect" "both things to hand over are named"
FORM=$(printf '%s' "$OUT" | sed -n 's/.* form=\([^ ]*\).*/\1/p')
if [ -f "$FORM" ] && [ "$RC" = 0 ]; then ok form-exists "CSV written ($(basename "$FORM"))"; else no form-exists "rc=$RC form=$FORM"; fi
case "$FORM" in *.csv) ok form-csv "the file is a CSV the phone can open" ;; *) no form-csv "not a .csv: $FORM" ;; esac
MODE=$(stat -c %a "$FORM" 2>/dev/null)
[ "$MODE" = 600 ] && ok form-mode "0600" || no form-mode "mode=$MODE"
if grep -q 'me@example.test' "$FORM" && grep -q 'example.test' "$FORM"; then ok form-prefill "usernames pre-filled (metadata only)"; else no form-prefill "no usernames in the form"; fi
if [ $NF -gt 0 ] && grep -q "route\|form" /dev/null 2>/dev/null; then :; fi

# the password column of every data row must be empty
python3 - "$FORM" <<'PY'
import sys, csv
rows = list(csv.reader(open(sys.argv[1], encoding='utf-8-sig')))
bad = [r for r in rows[1:] if len(r) >= 3 and r[2].strip()]
sys.exit(1 if bad else 0)
PY
[ $? = 0 ] && ok form-empty-pw "password column left empty for the user" || no form-empty-pw "a value is already in the password column"

# ---------------------------------------------------------------- 2. --no-sheet
OUT=$(bash "$ROUTE" --no-sheet --from-json "$T/logins.json" 2>/dev/null); RC=$?
has no-sheet "$OUT" "reason=no_sheet" "sheet branch skipped on request"
has no-sheet-connect "$OUT" "connect=-" "no Google request when the user said so"

# ---------------------------------------------------------------- 3. sheet works
cat > "$T/sheet-ok.sh" <<'SH'
#!/usr/bin/env bash
echo "ok sheet_id=abc123 url=https://docs.example/sheet/abc123 created=yes rows=2 added=2 prefilled=2 verify=ok format=ok"
SH
chmod +x "$T/sheet-ok.sh"
OUT=$(PU_SHEET_INIT="$T/sheet-ok.sh" bash "$ROUTE" --from-json "$T/logins.json" 2>/dev/null); RC=$?
has sheet-branch "$OUT" "route source=sheet" "a working sheet is the intake surface"
has sheet-url "$OUT" "sheet_url=https://docs.example/sheet/abc123" "the link is handed over"
has sheet-next "$OUT" "next=send_sheet" "next step named"
case "$OUT" in *" form="*) no sheet-no-form "a form was built although the sheet worked" ;; *) ok sheet-no-form "no local form needed" ;; esac

# ---------------------------------------------------------------- 4. both fail
cat > "$T/sheet-bad.sh" <<'SH'
#!/usr/bin/env bash
echo "fail code=gog reason=create"
exit 1
SH
cat > "$T/form-bad.sh" <<'SH'
#!/usr/bin/env bash
echo "fail code=vault reason=read"
exit 1
SH
chmod +x "$T/sheet-bad.sh" "$T/form-bad.sh"
OUT=$(PU_SHEET_INIT="$T/sheet-bad.sh" PU_FORM_BIN="$T/form-bad.sh" bash "$ROUTE" --from-json "$T/logins.json" 2>/dev/null); RC=$?
if [ "$RC" = 1 ] && printf '%s' "$OUT" | grep -q 'fail code=sheet+form'; then ok both-fail "exit 1 and the reason is the pair"; else no both-fail "rc=$RC out=$OUT"; fi

# ---------------------------------------------------------------- 5. returned form
SECRET="route-secret-$RANDOM$RANDOM"
python3 - "$FORM" "$SECRET" <<'PY'
import sys, csv
p, secret = sys.argv[1], sys.argv[2]
rows = list(csv.reader(open(p, encoding='utf-8-sig')))
rows[1][2] = secret
with open(p, 'w', encoding='utf-8', newline='') as f:
    csv.writer(f).writerows(rows)
PY
OUT=$(bash "$ROUTE" --intake "$FORM" 2>&1); RC=$?
has intake "$OUT" "ok site=example.test" "returned form stored (exit $RC)"
has intake-cleared "$OUT" "cleared=yes" "cell cleared after storing"
if printf '%s' "$OUT" | grep -q "$SECRET"; then no intake-no-echo "the value appeared in output"; else ok intake-no-echo "value never printed"; fi
if [ -e "$FORM" ]; then no intake-shred "the form still exists"; else ok intake-shred "form shredded"; fi
python3 "$TREE/agent-vault/vault.py" list 2>/dev/null | grep -q '^example.test' && ok intake-vault "entry stored under the site" || no intake-vault "no entry in the vault"

printf '\n%d PASS / %d FAIL\n' "$NP" "$NF"
[ "$NF" = 0 ] || exit 1
exit 0
