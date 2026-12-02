#!/usr/bin/env bash
# test-plan-schema.sh — plan.json says only what the runner defines (P-77 port,
# na9 20차, 2026-12-02)
#
#   bash tests/test-plan-schema.sh
#
# The module's cases (tests/plan-schema-cases.mjs) are pure. This suite adds the
# end the caller actually sees: a plan with an unknown key is refused by
# plan-replay as `precondition_failed` BEFORE Chrome is opened, and the same plan
# without the key still reaches the next check (a different error, so the schema
# cannot be passing everything). No browser, no site skill, no network: each case
# writes a throwaway skill folder under a temp dir with a reserved-TLD origin.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-plan-schema: node not found" >&2; exit 1; }

T="$(mktemp -d "${TMPDIR:-/tmp}/planschema-XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
ORIGIN="https://example.test"
NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-26s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-26s %s\n' "$1" "$2"; }

# ---- 1. the module's own cases ----------------------------------------------
OUT="$("$NODE" "$HERE/plan-schema-cases.mjs" 2>&1)"; RC=$?
PASSES=$(printf '%s\n' "$OUT" | sed -n 's/^plan-schema-cases: \([0-9]*\) PASS \/ \([0-9]*\) FAIL$/\1 \2/p')
if [ -n "$PASSES" ]; then
  P=${PASSES% *}; F=${PASSES#* }
  NP=$((NP+P)); NF=$((NF+F))
  [ "$F" -eq 0 ] && ok cases "$P PASS / $F FAIL (module)" || { no cases "$P PASS / $F FAIL"; printf '%s\n' "$OUT" | grep '^FAIL' | head -6 | sed 's/^/       /'; }
else
  no cases "no summary (rc=$RC): $(printf '%s' "$OUT" | tail -2 | tr '\n' ' ')"
fi

# ---- 2. syntax ---------------------------------------------------------------
BAD=""
for f in bin/plan-schema.mjs bin/plan-replay.mjs; do
  "$NODE" --check "$TREE/$f" 2>/dev/null || BAD="$BAD $f"
done
bash -n "$HERE/test-plan-schema.sh" 2>/dev/null || BAD="$BAD this-suite"
[ -z "$BAD" ] && ok syntax 'plan-schema · plan-replay · this suite parse' || no syntax "bad:$BAD"

# ---- 3. end to end through plan-replay (no Chrome) --------------------------
# write_skill <dir> <plan-json>
write_skill() {
  local dir="$1" plan="$2"
  mkdir -p "$dir"
  cat > "$dir/skill.json" <<EOF
{"schemaVersion":1,"skillId":"test.schema","version":"1.0.0","origins":["$ORIGIN"],"riskClass":"READ_ONLY","scope":{"paths":["/"],"methods":["GET"],"writes":false},"auth":{"loginUrl":"$ORIGIN/login"}}
EOF
  printf '%s\n' "$plan" > "$dir/plan.json"
  cat > "$dir/extractors.mjs" <<'EOF'
export const page = (html) => ({ title: (html.match(/<title>([^<]*)/) || [])[1] || '' });
EOF
}
# expect <label> <plan> <want-fragment> [want-exit]
expect() {
  local label="$1" plan="$2" want="$3" wantrc="${4:-1}" dir out code
  dir="$T/case-$(printf '%s' "$label" | tr -c 'A-Za-z0-9' '_')-$RANDOM"
  write_skill "$dir" "$plan"
  out="$("$NODE" "$TREE/bin/plan-replay.mjs" "$dir" --no-login 2>&1)"; code=$?
  if [ "$code" = "$wantrc" ] && case "$out" in *"$want"*) true ;; *) false ;; esac; then
    ok "$label" "exit=$code, $want"
  else
    no "$label" "exit=$code (want $wantrc): ${out:0:220}"
  fi
}

GOOD='{"schemaVersion":1,"planId":"test.schema","origin":"'"$ORIGIN"'","riskClass":"READ_ONLY","steps":[{"id":"x","op":"fetch_extract","url":"/","extractor":"page"}]}'
expect good-plan "$GOOD" 'fetch_without_prior_goto'
expect plan-unknown-key '{"schemaVersion":1,"planId":"test.schema","origin":"'"$ORIGIN"'","riskClass":"READ_ONLY","plan_stage":1,"steps":[{"id":"x","op":"fetch_extract","url":"/","extractor":"page"}]}' 'plan_unknown_key:plan_stage'
expect step-unknown-key '{"schemaVersion":1,"planId":"test.schema","origin":"'"$ORIGIN"'","riskClass":"READ_ONLY","steps":[{"id":"x","op":"fetch_extract","url":"/","extractor":"page","limt":50}]}' 'step_x_unknown_key:limt'
expect wrong-type '{"schemaVersion":1,"planId":"test.schema","origin":"'"$ORIGIN"'","riskClass":"READ_ONLY","steps":[{"id":"x","op":"fetch_extract","url":"/","extractor":"page","concurrency":true}]}' 'concurrency_not_an_integer'
expect typo-signal '{"schemaVersion":1,"planId":"test.schema","origin":"'"$ORIGIN"'","riskClass":"READ_ONLY","steps":[{"id":"a","op":"auth_check","signals":"session"}]}' 'step_a_unknown_key:signals'

# ---- 4. the refusal is a pre-flight one: no daemon socket appears -----------
S="$T/state"
dir="$T/case-socket"
write_skill "$dir" '{"schemaVersion":1,"planId":"test.schema","origin":"'"$ORIGIN"'","riskClass":"READ_ONLY","nope":1,"steps":[{"id":"x","op":"goto","url":"/"}]}'
PICKLE_ULTRA_STATE_DIR="$S" "$NODE" "$TREE/bin/plan-replay.mjs" "$dir" --no-login >/dev/null 2>&1
[ ! -S "$S/cdp-daemon.sock" ] && ok no-socket 'refused before a daemon or socket' || no no-socket 'a socket was created'

echo "----"
echo "plan-schema: PASS=$NP FAIL=$NF"
[ "$NF" -eq 0 ]
