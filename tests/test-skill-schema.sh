#!/usr/bin/env bash
# test-skill-schema.sh — a skill.json that says what the runner does not define is
# refused before Chrome (na9 21차 P-83, 2026-12-02)
#
#   bash tests/test-skill-schema.sh
#
# No browser: the pre-flight gate runs in `plan-replay --compile`, which is the
# same validatePlan() a replay calls before it opens anything.
#
# What is proven here:
#   0. syntax of the module and the runner;
#   1. the rule itself (tests/skill-schema-cases.mjs): unknown keys, wrong types,
#      bare origins, and the file-name rule;
#   2. the gate a folder goes through: the fixture shape compiles; a string
#      `writes`/`methods`, an unknown key and an origin with a path are each
#      refused with the token that names them (rc=1, preconditions failed);
#   3. a `plan` that leaves the folder is refused BEFORE it is read (rc=2, the
#      outside file is never opened — its marker string appears nowhere);
#   4. `skill.plan` naming a file the folder carries still works;
#   5. the refusal happens with no socket and no Chrome;
#   6. the format rule is in `--help`;
#   7. the suite is registered in tests/run-tests.sh.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-skill-schema: node not found" >&2; exit 1; }
export NODE_OPTIONS="${NODE_OPTIONS:---v8-pool-size=0}" UV_THREADPOOL_SIZE="${UV_THREADPOOL_SIZE:-1}"

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-30s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-30s %s\n' "$1" "$2"; }
T="${TMPDIR:-/tmp}/sksch-$$"
rm -rf "$T"; mkdir -p "$T" || exit 1
trap 'rm -rf "$T"' EXIT
ORIGIN="https://example.test"

# ---- 0. syntax -------------------------------------------------------------
BAD=""
"$NODE" --check "$TREE/bin/skill-schema.mjs" >/dev/null 2>&1 || BAD="$BAD skill-schema.mjs"
"$NODE" --check "$TREE/bin/plan-replay.mjs" >/dev/null 2>&1 || BAD="$BAD plan-replay.mjs"
bash -n "$HERE/test-skill-schema.sh" 2>/dev/null || BAD="$BAD this-suite"
[ -z "$BAD" ] && ok syntax 'module · runner · this suite parse' || no syntax "bad:$BAD"

# ---- 1. the rule -----------------------------------------------------------
if "$NODE" "$HERE/skill-schema-cases.mjs" > "$T/cases.out" 2>&1; then
  ok rule "$(tail -1 "$T/cases.out")"
else
  no rule 'see below'
  sed 's/^/      /' "$T/cases.out" | tail -20
fi

# ---- 2. a folder through the gate ------------------------------------------
PLAN='{"schemaVersion":1,"planId":"t.read","origin":"'"$ORIGIN"'","riskClass":"READ_ONLY","parameters":{},"steps":[{"id":"g1","op":"goto","url":"/"},{"id":"f1","op":"fetch_extract","url":"/","extractor":"page"}],"postconditions":[{"type":"all_steps_ok"}]}'
SKILL_OK='{"schemaVersion":1,"skillId":"t.schema","version":"1.0.0","origins":["'"$ORIGIN"'"],"riskClass":"READ_ONLY","scope":{"paths":["/"],"methods":["GET"],"writes":false},"auth":{"loginUrl":"'"$ORIGIN"'/login"},"notes":"hand written"}'

# write_folder <dir> <skill.json body> [plan file name] [plan body]
write_folder() {
  local dir="$1" skill="$2" name="${3:-plan.json}" body="${4:-$PLAN}"
  mkdir -p "$dir"
  printf '%s\n' "$skill" > "$dir/skill.json"
  printf '%s\n' "$body" > "$dir/$name"
  printf 'export const page = (html) => ({ title: "" });\n' > "$dir/extractors.mjs"
}
compile() { # <name> <dir> -> rc; output in $T/out-<name>.json, stderr in $T/err-<name>.txt
  PICKLE_ULTRA_STATE_DIR="$T/state-$1" timeout 60 "$NODE" "$TREE/bin/plan-replay.mjs" --compile "$2" > "$T/out-$1.json" 2> "$T/err-$1.txt"
  echo $?
}

write_folder "$T/sk-ok" "$SKILL_OK"
RC=$(compile ok "$T/sk-ok")
if [ "$RC" = 0 ] && grep -q '"ok":true' "$T/out-ok.json"; then
  ok compile-recorded 'rc=0, ok:true'
else
  no compile-recorded "rc=$RC $(head -c 200 "$T/out-ok.json")"
fi

# refuse <name> <mutated skill.json> <token>
refuse_skill() {
  local name="$1" body="$2" token="$3" rc
  write_folder "$T/sk-$name" "$body"
  rc=$(compile "$name" "$T/sk-$name")
  if [ "$rc" = 1 ] && grep -qF -- "$token" "$T/out-$name.json"; then
    ok "$name" "rc=1, $token"
  else
    no "$name" "rc=$rc $(grep -o '"errors":\[[^]]*\]' "$T/out-$name.json" 2>/dev/null | head -c 220)"
  fi
}
refuse_skill writes-string '{"schemaVersion":1,"skillId":"t.schema","origins":["'"$ORIGIN"'"],"riskClass":"READ_ONLY","scope":{"paths":["/"],"methods":["GET"],"writes":"true"}}' 'scope_writes_not_a_boolean:string'
refuse_skill methods-string '{"schemaVersion":1,"skillId":"t.schema","origins":["'"$ORIGIN"'"],"riskClass":"READ_ONLY","scope":{"paths":["/"],"methods":"POST","writes":false}}' 'scope_methods_not_an_array:string'
refuse_skill unknown-key '{"schemaVersion":1,"skillId":"t.schema","origins":["'"$ORIGIN"'"],"riskClass":"READ_ONLY","write":true,"scope":{"paths":["/"],"methods":["GET"],"writes":false}}' 'skill_unknown_key:write'
refuse_skill origin-path '{"schemaVersion":1,"skillId":"t.schema","origins":["'"$ORIGIN"'/shop"],"riskClass":"READ_ONLY","scope":{"paths":["/"],"methods":["GET"],"writes":false}}' 'skill_origin_not_an_origin:'
refuse_skill path-relative '{"schemaVersion":1,"skillId":"t.schema","origins":["'"$ORIGIN"'"],"riskClass":"READ_ONLY","scope":{"paths":["shop"],"methods":["GET"],"writes":false}}' 'scope_path_not_absolute:shop'
refuse_skill interactions '{"schemaVersion":1,"skillId":"t.schema","origins":["'"$ORIGIN"'"],"riskClass":"READ_ONLY","scope":{"paths":["/"],"methods":["GET"],"writes":false,"interactions":true}}' 'scope_interactions_not_supported:boolean'

# ---- 3. a plan outside the folder is never read ----------------------------
mkdir -p "$T/outside"
OUTSIDE='{"schemaVersion":1,"planId":"t.read","origin":"'"$ORIGIN"'","riskClass":"READ_ONLY","parameters":{},"steps":[{"id":"g1","op":"goto","url":"/"}],"postconditions":[{"type":"all_steps_ok"}],"notes":"MARKER-OUTSIDE-PLAN"}'
write_folder "$T/sk-escape" '{"schemaVersion":1,"skillId":"t.schema","origins":["'"$ORIGIN"'"],"riskClass":"READ_ONLY","plan":"../outside/plan.json","scope":{"paths":["/"],"methods":["GET"],"writes":false}}'
printf '%s\n' "$OUTSIDE" > "$T/outside/plan.json"
RC=$(compile escape "$T/sk-escape")
if [ "$RC" = 2 ] && grep -qF 'skill_plan_not_a_file_name:../outside/plan.json' "$T/err-escape.txt"; then
  ok plan-escape "rc=2, named before reading"
else
  no plan-escape "rc=$RC $(head -c 200 "$T/err-escape.txt")"
fi
if ! grep -rqF 'MARKER-OUTSIDE-PLAN' "$T/out-escape.json" "$T/err-escape.txt"; then
  ok outside-not-read 'the outside file’s marker appears nowhere'
else
  no outside-not-read 'the outside plan was read'
fi

# ---- 4. a file the folder carries still works ------------------------------
write_folder "$T/sk-alt" '{"schemaVersion":1,"skillId":"t.schema","origins":["'"$ORIGIN"'"],"riskClass":"READ_ONLY","plan":"flow.json","scope":{"paths":["/"],"methods":["GET"],"writes":false}}' flow.json
RC=$(compile alt "$T/sk-alt")
if [ "$RC" = 0 ] && grep -q '"ok":true' "$T/out-alt.json"; then
  ok plan-in-folder 'rc=0, plan:"flow.json"'
else
  no plan-in-folder "rc=$RC $(head -c 200 "$T/out-alt.json")"
fi

# ---- 5. no socket, no Chrome ----------------------------------------------
SOCK=$(ls -1 "$T"/state-*/cdp-daemon.sock 2>/dev/null | head -1)
[ -z "$SOCK" ] && ok no-socket 'no daemon socket in any run’s state dir' || no no-socket "found $SOCK"
PGREP=$(pgrep -fc "chrome.*state-$(basename "$T")" 2>/dev/null || true)
[ "${PGREP:-0}" = 0 ] && ok no-chrome 'no Chrome for this suite’s state dir' || no no-chrome "chrome processes: $PGREP"

# ---- 6. the rule is in --help ---------------------------------------------
"$NODE" "$TREE/bin/plan-replay.mjs" --help 2>/dev/null | grep -q 'skill_unknown_key' \
  && ok help-documents '`--help` states the format rule' \
  || no help-documents 'skill_unknown_key not in --help'

# ---- 7. registered ---------------------------------------------------------
if grep -qF 'skillschema' "$HERE/run-tests.sh"; then
  N_ALL=$(sed -n 's/^ALL="\(.*\)"$/\1/p' "$HERE/run-tests.sh" | tr ' ' '\n' | grep -cx 'skillschema' || true)
  N_DIS=$(grep -c '^    skillschema) out=' "$HERE/run-tests.sh" || true)
  [ "${N_ALL:-0}" -ge 1 ] && [ "${N_DIS:-0}" -ge 1 ] && ok registered "ALL=$N_ALL dispatch=$N_DIS" \
    || no registered "ALL=$N_ALL dispatch=$N_DIS"
else
  no registered 'not in tests/run-tests.sh'
fi

echo
echo "skill-schema: PASS=$NP FAIL=$NF"
[ "$NF" -eq 0 ]
