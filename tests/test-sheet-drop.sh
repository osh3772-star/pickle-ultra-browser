#!/usr/bin/env bash
# test-sheet-drop.sh — the sheet FILE delete rule (P-29).
#
#   bash tests/test-sheet-drop.sh
#
# What is asserted (each line is the rule, not an implementation detail):
#   1. every row stored + --delete-sheet -> deleted=yes, and the delete command
#      carried --permanent (a trashed file keeps its version history).
#   2. one row still waiting -> deleted=no reason=rows-remaining, no delete call.
#   3. a row that failed to store -> deleted=no reason=rows-remaining, no delete.
#   4. sheet_created=no (a sheet the user already had) -> user-sheet, no delete.
#   5. sheet_created missing (an older config: provenance unknown) -> user-sheet.
#   6. no --delete-sheet -> the file is untouched (drive never called).
#   7. the delete command failing -> deleted=no reason=delete-failed, and the
#      intake still exits 0 (the values are in the vault).
#   8. --drop-sheet deletes without an intake; --dry-run only says what it would do.
# No network, no Google: a stand-in `gog` (PU_GOG) records its arguments, keeps a
# sheet whose cells clear on `sheets clear`, and answers `drive delete` from a
# fixture exit code.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-sheet-drop: node not found" >&2; exit 1; }

T="$(mktemp -d "$TMPDIR/sheetdrop-XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
export PICKLE_ULTRA_HOME="$T/home"
export PU_VAULT_DIR="$T/vault"
export PU_CONFIG_DIR="$T/config"
mkdir -p "$PICKLE_ULTRA_HOME" "$PU_VAULT_DIR" "$PU_CONFIG_DIR"
python3 "$TREE/agent-vault/vault.py" init >/dev/null 2>&1 || { echo "test-sheet-drop: vault init failed" >&2; exit 1; }

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-22s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-22s %s\n' "$1" "$2"; }
has() { case "$2" in *"$3"*) ok "$1" "$4" ;; *) no "$1" "missing '$3' in: $(printf '%s' "$2" | tr '\n' '|' | cut -c1-220)" ;; esac; }

# ---------------------------------------------------------------- fake gog
cat > "$T/gog" <<'SH'
#!/usr/bin/env python3
import json, os, re, sys
args = sys.argv[1:]
with open(os.environ["GOG_TEST_LOG"], "a") as f:
    f.write(" ".join(args) + "\n")
statefile = os.environ["GOG_TEST_STATE"]
st = {"cleared": []}
if os.path.exists(statefile):
    st = json.load(open(statefile))
def save():
    json.dump(st, open(statefile, "w"))
def rows():
    return json.load(open(os.environ["GOG_TEST_ROWS"]))["values"]
if "sheets" in args and "get" in args:
    rng = args[-1]
    m = re.search(r"!([A-Z]+)(\d+)", rng)
    if not m or ":" in rng:
        data = rows()
        out = []
        for i, r in enumerate(data):
            cells = list(r)
            while len(cells) < 3:
                cells.append("")
            for c, idx in (("A", 0), ("B", 1), ("C", 2)):
                if "%d:%s" % (i + 2, c) in st["cleared"]:
                    cells[idx] = ""
            out.append(cells)
        print(json.dumps({"ok": True, "values": out}))
        sys.exit(0)
    col, row = m.group(1), int(m.group(2))
    idx = {"A": 0, "B": 1, "C": 2}.get(col, 0)
    val = ""
    data = rows()
    if 0 <= row - 2 < len(data) and idx < len(data[row - 2]):
        val = data[row - 2][idx]
    if "%d:%s" % (row, col) in st["cleared"]:
        val = ""
    print(json.dumps({"ok": True, "values": [[val]]}))
    sys.exit(0)
if "sheets" in args and "clear" in args:
    m = re.search(r"!([A-Z]+)(\d+)", args[-1])
    if m:
        st["cleared"].append("%s:%s" % (m.group(2), m.group(1)))
        save()
    print(json.dumps({"ok": True}))
    sys.exit(0)
if "drive" in args and "delete" in args:
    rc = 0
    if os.path.exists(os.environ["GOG_TEST_DRIVE_RC"]):
        rc = int(open(os.environ["GOG_TEST_DRIVE_RC"]).read().strip() or "0")
    if rc:
        print(json.dumps({"ok": False, "code": "failed"}))
        sys.exit(rc)
    print(json.dumps({"ok": True, "deleted": True, "trashed": False}))
    sys.exit(0)
print(json.dumps({"ok": True}))
SH
chmod +x "$T/gog"
export PU_GOG="$T/gog"
export GOG_TEST_LOG="$T/gog.log"
export GOG_TEST_ROWS="$T/rows.json"
export GOG_TEST_STATE="$T/state.json"
export GOG_TEST_DRIVE_RC="$T/drive.rc"
: > "$T/gog.log"

INTAKE="$TREE/extensions/vault-intake/intake.sh"

write_cfg() { # $1 = sheet_created value, "" writes a config without the field
  python3 - "$PU_CONFIG_DIR/config.json" "$1" <<'PY'
import json, sys
p, created = sys.argv[1], sys.argv[2]
cfg = {"sheet_id": "sheetABC123456", "sheet_tab": "in", "sheet_range": "in!A2:C200", "sheet_title": "t"}
if created:
    cfg["sheet_created"] = created
open(p, "w", encoding="utf-8").write(json.dumps(cfg))
PY
}
rows() { printf '{"ok":true,"values":%s}\n' "$1" > "$T/rows.json"; }
reset() { : > "$T/gog.log"; rm -f "$T/drive.rc" "$T/state.json"; }

# ---------------------------------------------------------------- 1. clean intake deletes
write_cfg yes
rows '[["one.test","u1","pw-one"]]'
reset
OUT=$(bash "$INTAKE" --source sheet --delete-sheet 2>&1); RC=$?
has delete-yes "$OUT" "deleted=yes" "the file is deleted after a clean intake"
has delete-ok-row "$OUT" "ok site=one.test row=2 cleared=yes" "the row was stored and cleared first"
grep -q -- "--permanent" "$T/gog.log" && ok delete-permanent "--permanent was passed" || no delete-permanent "$(tr '\n' '|' < "$T/gog.log")"
grep -q -- "--force" "$T/gog.log" && ok delete-force "--force (non-interactive)" || no delete-force "no --force"
grep -q "drive delete sheetABC123456" "$T/gog.log" && ok delete-target "deleted the configured id" || no delete-target "$(tr '\n' '|' < "$T/gog.log")"
[ "$RC" = 0 ] && ok delete-rc "exit 0" || no delete-rc "exit $RC"
grep -q sheetABC123456 "$PU_CONFIG_DIR/config.json" && no delete-cfg "sheet_id still in the config" || ok delete-cfg "config forgot the sheet"
OUT=$(bash "$TREE/extensions/vault-intake/vault-sheet-status.sh" 2>/dev/null)
case "$OUT" in *"source=sheet"*) no status-after "still points at a sheet: $OUT" ;;
  *) ok status-after "the config no longer names a sheet ($(printf %s "$OUT" | cut -c1-40))" ;; esac
if printf '%s' "$OUT" | grep -q "pw-one"; then no delete-nosecret "a value appeared"; else ok delete-nosecret "no value in any output"; fi

# ---------------------------------------------------------------- 2. a waiting row blocks it
write_cfg yes
rows '[["one.test","u1","pw-two"],["two.test","u2",""]]'
reset
OUT=$(bash "$INTAKE" --source sheet --delete-sheet 2>&1); RC=$?
has wait-block "$OUT" "reason=rows-remaining" "a row still waiting blocks the delete"
grep -q "drive delete" "$T/gog.log" && no wait-nocall "drive was called" || ok wait-nocall "drive was not called"
[ "$RC" = 0 ] && ok wait-rc "the intake itself still exits 0" || no wait-rc "exit $RC"

# ---------------------------------------------------------------- 3. a failed store blocks it
write_cfg yes
rows '[["one.test","u1","pw-three"],["","u2","pw-four"]]'
reset
OUT=$(bash "$INTAKE" --source sheet --delete-sheet 2>&1); RC=$?
has fail-row "$OUT" "fail code=incomplete" "a row that cannot be stored is reported"
has fail-reason "$OUT" "reason=rows-remaining" "a failed row blocks the delete"
grep -q "drive delete" "$T/gog.log" && no fail-nocall "drive was called" || ok fail-nocall "drive was not called"
[ "$RC" = 1 ] && ok fail-rc "exit 1 (a row failed)" || no fail-rc "exit $RC"

# ---------------------------------------------------------------- 4/5. not ours
write_cfg no
rows '[["one.test","u1","pw-five"]]'
reset
OUT=$(bash "$INTAKE" --source sheet --delete-sheet 2>&1)
has user-sheet "$OUT" "reason=user-sheet" "an adopted sheet is refused"
grep -q "drive delete" "$T/gog.log" && no user-nocall "drive was called" || ok user-nocall "drive was not called"

write_cfg ""
rows '[["one.test","u1","pw-six"]]'
reset
OUT=$(bash "$INTAKE" --source sheet --delete-sheet 2>&1)
has unknown-provenance "$OUT" "reason=user-sheet" "an old config (no sheet_created) is refused too"
grep -q "drive delete" "$T/gog.log" && no old-nocall "drive was called" || ok old-nocall "drive was not called"

# ---------------------------------------------------------------- 6. opt-in only
write_cfg yes
rows '[["one.test","u1","pw-seven"]]'
reset
OUT=$(bash "$INTAKE" --source sheet 2>&1); RC=$?
case "$OUT" in *"sheet deleted="*) no optin-silent "a delete line appeared without the flag" ;; *) ok optin-silent "no delete without the flag" ;; esac
grep -q "drive" "$T/gog.log" && no optin-nocall "drive was called" || ok optin-nocall "drive was not called"
[ "$RC" = 0 ] && ok optin-rc "exit 0" || no optin-rc "exit $RC"

# ---------------------------------------------------------------- 7. delete fails
write_cfg yes
rows '[["one.test","u1","pw-eight"]]'
reset
echo 1 > "$T/drive.rc"
OUT=$(bash "$INTAKE" --source sheet --delete-sheet 2>&1); RC=$?
has delete-failed "$OUT" "reason=delete-failed" "a failing delete is reported"
[ "$RC" = 0 ] && ok delete-failed-rc "intake still exits 0 (the value is stored)" || no delete-failed-rc "exit $RC"
grep -q sheetABC123456 "$PU_CONFIG_DIR/config.json" && ok delete-failed-keep "the config still names the sheet" || no delete-failed-keep "config lost the id after a failed delete"

# ---------------------------------------------------------------- 8. drop + dry run
write_cfg yes
reset
OUT=$(bash "$INTAKE" --drop-sheet --dry-run 2>&1); RC=$?
has dry-run "$OUT" "would=delete-sheet" "a dry run says what it would do"
has dry-run-guard "$OUT" "guard=ok" "and that the guard allows it"
grep -q "drive delete" "$T/gog.log" && no dry-nocall "drive was called in a dry run" || ok dry-nocall "nothing was deleted"
[ "$RC" = 0 ] && ok dry-rc "exit 0" || no dry-rc "exit $RC"

write_cfg yes
rows '[["one.test","u1","pw-nine"]]'
reset
OUT=$(bash "$INTAKE" --drop-sheet 2>&1); RC=$?
has drop-yes "$OUT" "deleted=yes" "drop deletes without an intake"
case "$OUT" in *"ok site="*) no drop-no-intake "a row was stored during drop" ;; *) ok drop-no-intake "no intake ran" ;; esac
[ "$RC" = 0 ] && ok drop-rc "exit 0" || no drop-rc "exit $RC"

rm -f "$PU_CONFIG_DIR/config.json"
OUT=$(bash "$INTAKE" --drop-sheet 2>&1); RC=$?
has drop-none "$OUT" "reason=no-sheet-configured" "nothing configured is named as such"
[ "$RC" = 1 ] && ok drop-none-rc "exit 1" || no drop-none-rc "exit $RC"

printf '\n%s PASS / %s FAIL\n' "$NP" "$NF"
[ "$NF" = 0 ]
