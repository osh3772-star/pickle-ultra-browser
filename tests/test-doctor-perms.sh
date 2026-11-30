#!/usr/bin/env bash
# test-doctor-perms.sh — doctor's vault permission check, without a real vault (P-43)
#
# What is locked:
#   1. The rule (bin/vault-perms.sh): exposure is any group/other bit; a file
#      needs the owner-read bit; a directory needs owner rwx. 0400 is accepted
#      on files, 0440 is not, 0500 on a directory is broken rather than strict.
#   2. The wiring: doctor.sh asks that rule for every vault path and still ends
#      with its summary line.
#   3. The false alarm that started this port: `chmod 400 keys/vault.key` used to
#      be a critical FAIL ("readable by others"). It must PASS, and the same
#      vault with 0440/0640 must FAIL critically — the check still bites.
#   4. Nothing but modes is read: a fake entry's content never reaches the output.
#
# The fake tree is a set of symlinks into this tree's bin/, so the doctor that
# runs here is the doctor being tested; the only thing that is fake is $PU_HOME.
# No browser, no real vault, no config.env.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"

T="$(mktemp -d "${TMPDIR:-/tmp}/vperm-XXXXXX")" || exit 1
trap 'chmod -R u+rwX "$T" 2>/dev/null; rm -rf "$T"' EXIT
NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-24s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-24s %s\n' "$1" "$2"; }

. "$TREE/bin/vault-perms.sh"

# ---- 1. syntax and wiring ---------------------------------------------------
bash -n "$TREE/bin/vault-perms.sh" 2>/dev/null && bash -n "$TREE/bin/doctor.sh" 2>/dev/null \
  && ok syntax "vault-perms.sh and doctor.sh parse" || no syntax "shell syntax error"
grep -q 'vault-perms.sh' "$TREE/bin/doctor.sh" \
  && ok wire-source "doctor sources the rule module" || no wire-source "doctor never sources vault-perms.sh"
grep -q 'pu_perm_verdict' "$TREE/bin/doctor.sh" \
  && ok wire-call "doctor asks pu_perm_verdict" || no wire-call "doctor has its own rule copy"

# ---- 2. the rule, one line per mode ----------------------------------------
chk() { # <mode> <kind> <expected> <label>
  local got; got="$(pu_perm_verdict "$1" "$2")"
  [ "$got" = "$3" ] && ok "$4" "$1 $2 -> $got" || no "$4" "$1 $2 -> '$got' (wanted $3)"
}
chk 600 key  ok          mode-key-600
chk 400 key  ok          mode-key-400
chk 400 data ok          mode-data-400
chk 600 data ok          mode-data-600
chk 640 key  exposed     mode-key-640
chk 604 key  exposed     mode-key-604
chk 440 key  exposed     mode-key-440
chk 444 key  exposed     mode-key-444
chk 644 data exposed     mode-data-644
chk 000 key  unreadable  mode-key-000
chk 200 key  unreadable  mode-key-200
chk 000 data unreadable  mode-data-000
chk 500 key  odd         mode-key-500
chk 700 key  odd         mode-key-700
chk 700 dir  ok          mode-dir-700
chk 750 dir  exposed     mode-dir-750
chk 705 dir  exposed     mode-dir-705
chk 770 dir  exposed     mode-dir-770
chk 500 dir  not_writable mode-dir-500
chk 600 dir  not_writable mode-dir-600
chk 1700 dir odd         mode-dir-sticky
chk ''   key unknown     mode-empty
chk 9x9  key unknown     mode-garbage
# A directory that answers `unknown` must never read as a pass either.
chk abc  dir unknown     mode-dir-garbage

# The module is also runnable on its own (tests and humans use the same rule).
[ "$("$TREE/bin/vault-perms.sh" 400 key)" = ok ] \
  && ok cli-400 "vault-perms.sh 400 key -> ok" || no cli-400 "cli answered '$( "$TREE/bin/vault-perms.sh" 400 key )'"
"$TREE/bin/vault-perms.sh" >/dev/null 2>&1; [ $? -eq 2 ] \
  && ok cli-usage "no mode -> usage, exit 2" || no cli-usage "usage exit was $?"

# ---- 3. the real doctor, against fake vaults --------------------------------
# bin/ is symlinks: the doctor that runs is the one being tested, and $PU_HOME
# is the only fake part. Keys/entries live under $T/tree/agent-vault.
mkdir -p "$T/tree/bin"
for f in "$TREE"/bin/*.sh "$TREE"/bin/*.py; do
  [ -e "$f" ] && ln -s "$f" "$T/tree/bin/$(basename "$f")"
done
H="$T/tree"

vault_line() { # -> "<line>\t<critical-failures>" ; never empty
  local out line crit
  out="$(bash "$T/tree/bin/doctor.sh" 2>&1)"
  line="$(printf '%s\n' "$out" | grep -E '^(PASS|FAIL|WARN|SKIP)  vault ' | head -1)"
  crit="$(printf '%s\n' "$out" | sed -n 's/^doctor: .*critical-failures=\([0-9]*\).*/\1/p' | tail -1)"
  printf '%s\t%s\n' "${line:-NO-VAULT-LINE}" "${crit:-?}"
}
line_of()  { printf '%s' "${1%%$'\t'*}"; }
crit_of()  { printf '%s' "${1##*$'\t'}"; }
num() { case "${1:-}" in ''|*[!0-9]*) echo 0 ;; *) echo "$1" ;; esac; }

setup() { # <dirmode> <keymode> <metamode> <encmode>
  # A previous case may have left a directory without owner write; unlock first
  # or rm cannot empty it.
  chmod -R u+rwX "$H/agent-vault" 2>/dev/null
  rm -rf "$H/agent-vault"
  mkdir -p "$H/agent-vault/keys" "$H/agent-vault/entries"
  printf 'FAKE-KEY-BYTES\n' > "$H/agent-vault/keys/vault.key"
  printf '{"version":1}\n' > "$H/agent-vault/meta.json"
  printf 'SECRET-ENTRY-CONTENT\n' > "$H/agent-vault/entries/site.enc"
  chmod "$1" "$H/agent-vault/keys" "$H/agent-vault/entries"
  chmod "$2" "$H/agent-vault/keys/vault.key"
  chmod "$3" "$H/agent-vault/meta.json"
  chmod "$4" "$H/agent-vault/entries/site.enc"
}

# Baseline: today's recommended layout.
setup 700 600 600 600
CLEAN="$(vault_line)"; CLEAN_C="$(num "$(crit_of "$CLEAN")")"
case "$(line_of "$CLEAN")" in
  PASS\ \ vault*) ok clean "$(line_of "$CLEAN" | cut -c1-100)" ;;
  *) no clean "got '$(line_of "$CLEAN")'" ;;
esac

# The port itself: 0400 on the key is stricter, and must not be a critical FAIL.
setup 700 400 600 600
L="$(vault_line)"
case "$(line_of "$L")" in
  PASS\ \ vault*) ok key-400-passes "$(line_of "$L" | cut -c1-100)" ;;
  *) no key-400-passes "chmod 400 vault.key -> '$(line_of "$L")'" ;;
esac
[ "$(num "$(crit_of "$L")")" = "$CLEAN_C" ] && ok key-400-crit "no extra critical failure ($CLEAN_C)" \
  || no key-400-crit "critical went $CLEAN_C -> $(crit_of "$L")"

# ...while the check still bites: group read on the key is exposure.
for m in 440 640 604; do
  setup 700 "$m" 600 600
  L="$(vault_line)"
  case "$(line_of "$L")" in
    FAIL\ \ vault*vault.key=$m\(readable\ by\ others\)*)
      ok "key-$m-fails" "named as exposure" ;;
    *) no "key-$m-fails" "got '$(line_of "$L" | cut -c1-120)'" ;;
  esac
  [ "$(num "$(crit_of "$L")")" -eq $(( CLEAN_C + 1 )) ] && ok "key-$m-crit" "critical +1" \
    || no "key-$m-crit" "critical $(crit_of "$L") (wanted $(( CLEAN_C + 1 )))"
done

# A key the owner cannot read is a failure of a different kind, not "exposure".
setup 700 000 600 600
L="$(vault_line)"
case "$(line_of "$L")" in
  # `stat -c %a` prints 0 for ----, so the line names it =0, not =000.
  FAIL\ \ vault*vault.key=0*\(owner\ cannot\ read*) ok key-000 "$(line_of "$L" | cut -c1-120)" ;;
  *) no key-000 "got '$(line_of "$L" | cut -c1-120)'" ;;
esac
[ "$(num "$(crit_of "$L")")" -eq $(( CLEAN_C + 1 )) ] && ok key-000-crit "critical +1" \
  || no key-000-crit "critical $(crit_of "$L")"

# Directories: 0500 is not "safer", it stops the vault from writing an entry.
setup 500 600 600 600
L="$(vault_line)"
case "$(line_of "$L")" in
  FAIL\ \ vault*owner\ cannot\ write*) ok dir-500 "$(line_of "$L" | cut -c1-140)" ;;
  *) no dir-500 "got '$(line_of "$L" | cut -c1-140)'" ;;
esac
[ "$(num "$(crit_of "$L")")" = "$CLEAN_C" ] && ok dir-500-crit "not critical (the key is fine)" \
  || no dir-500-crit "critical $(crit_of "$L")"

setup 750 600 600 600
L="$(vault_line)"
case "$(line_of "$L")" in
  FAIL\ \ vault*readable\ by\ others*) ok dir-750 "$(line_of "$L" | cut -c1-120)" ;;
  *) no dir-750 "got '$(line_of "$L" | cut -c1-120)'" ;;
esac
[ "$(num "$(crit_of "$L")")" = "$CLEAN_C" ] && ok dir-750-crit "not critical" || no dir-750-crit "critical $(crit_of "$L")"

# Data files: 0400 is fine (no note), group read is a note, not critical.
setup 700 600 600 400
L="$(vault_line)"
case "$(line_of "$L")" in
  PASS\ \ vault*) ok enc-400-passes "$(line_of "$L" | cut -c1-100)" ;;
  *) no enc-400-passes "entries/*.enc 400 -> '$(line_of "$L" | cut -c1-120)'" ;;
esac

setup 700 600 644 600
L="$(vault_line)"
case "$(line_of "$L")" in
  WARN\ \ vault*meta.json=644*) ok meta-644-warns "$(line_of "$L" | cut -c1-120)" ;;
  *) no meta-644-warns "got '$(line_of "$L" | cut -c1-120)'" ;;
esac
[ "$(num "$(crit_of "$L")")" = "$CLEAN_C" ] && ok meta-644-crit "not critical" || no meta-644-crit "critical $(crit_of "$L")"

# Owner-only but unusual (0500 key): a note, not a failure — and not silence.
setup 700 500 600 600
L="$(vault_line)"
case "$(line_of "$L")" in
  WARN\ \ vault*owner-only,\ not\ 600/400*) ok key-500-note "$(line_of "$L" | cut -c1-120)" ;;
  *) no key-500-note "got '$(line_of "$L" | cut -c1-120)'" ;;
esac

# No vault at all is still a SKIP, not an error.
rm -rf "$H/agent-vault"
case "$(line_of "$(vault_line)")" in
  SKIP\ \ vault*) ok no-vault "uninitialized vault -> SKIP" ;;
  *) no no-vault "got '$(line_of "$(vault_line)")'" ;;
esac

# The fix hint must not send a read-only owner to the looser mode without
# saying that 0400 is accepted.
setup 700 440 600 600
OUT="$(bash "$T/tree/bin/doctor.sh" 2>&1)"
if printf '%s\n' "$OUT" | grep -q '400 is also accepted'; then
  ok hint-400 "the fix line says 400 is accepted too"
else
  no hint-400 "the fix line never mentions 0400"
fi
# Nothing but modes is read: the fake entry content stays out of the report.
if printf '%s\n' "$OUT" | grep -q 'SECRET-ENTRY-CONTENT'; then
  no quiet "a file's content reached the doctor output"
else
  ok quiet "file content never reaches the output"
fi

printf '\n%d PASS / %d FAIL\n' "$NP" "$NF"
[ "$NF" = 0 ]
