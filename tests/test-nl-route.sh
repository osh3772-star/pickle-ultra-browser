#!/usr/bin/env bash
# test-nl-route.sh — the judgement gate: route decision, plan gate, execution.
#
#   bash tests/test-nl-route.sh
#
# No real model and no Chrome: a local OpenAI-compatible fixture
# (tests/fake-llm.mjs) answers with the plan each case needs, and a stub
# executor (PU_NL_EXECUTOR) speaks run.sh's CLI. What is asserted is the part
# this tree owns — that the route is decided by facts (skill? key? neither?),
# that a plan outside bin/nl-plan.mjs's rules is REFUSED before anything runs,
# that a re-plan happens once and a second failure is reported as F-PLAN, and
# that the page read is L0 unless L0 could not read it.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-nl-route: node not found" >&2; exit 1; }

T="$(mktemp -d "${TMPDIR:-/tmp}/nlroute-XXXXXX")" || exit 1
PIDS=""
cleanup() {
  for p in $PIDS; do kill "$p" 2>/dev/null || true; done
  rm -rf "$T"
}
trap cleanup EXIT

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-30s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-30s %s\n' "$1" "$2"; }
has() { printf '%s' "$1" | grep -qF -- "$2"; }

# ---- 0. the module's own cases ---------------------------------------------
OUT="$("$NODE" "$HERE/nl-plan-cases.mjs" 2>&1)"; RC=$?
PASSES=$(printf '%s\n' "$OUT" | sed -n 's/^nl-plan-cases: \([0-9]*\) PASS \/ \([0-9]*\) FAIL$/\1 \2/p')
if [ -n "$PASSES" ]; then
  P=${PASSES% *}; F=${PASSES#* }
  NP=$((NP+P)); NF=$((NF+F))
  [ "$F" -eq 0 ] && ok cases "$P PASS / $F FAIL (module)" || { no cases "$P PASS / $F FAIL"; printf '%s\n' "$OUT" | grep '^FAIL' | head -6 | sed 's/^/       /'; }
else
  no cases "no summary (rc=$RC): $(printf '%s' "$OUT" | tail -2 | tr '\n' ' ')"
fi

# ---- 1. fixtures: one static page server, one fake model --------------------
"$NODE" "$HERE/http-server.mjs" --port-file "$T/port" --fixtures "$HERE/fixtures" >"$T/http.log" 2>&1 &
PIDS="$PIDS $!"
# The fake model starts later, after its reply file has its first line.
"$NODE" "$HERE/fake-llm.mjs" --port-file "$T/lport" --replies "$T/replies" --count "$T/count" >"$T/llm.log" 2>&1 &
PIDS="$PIDS $!"
for _ in $(seq 1 50); do [ -s "$T/port" ] && [ -s "$T/lport" ] && break; sleep 0.1; done
PORT="$(cat "$T/port" 2>/dev/null || true)"
LPORT="$(cat "$T/lport" 2>/dev/null || true)"
if [ -z "$PORT" ] || [ -z "$LPORT" ]; then
  no fixtures "servers did not start (http=$(cat "$T/port" 2>/dev/null) llm=$(cat "$T/lport" 2>/dev/null))"
  echo; echo "nl-route: PASS=$NP FAIL=$NF"; exit 1
fi
ok fixtures "http :$PORT · model :$LPORT"
BASEURL="http://127.0.0.1:$PORT"

# The stub executor prints what bin/run.sh prints for `extract`; its mode file
# decides whether it succeeds or fails.
cat > "$T/exec.sh" <<'EXEC'
#!/usr/bin/env bash
echo "$*" >> "__ARGS__"
mode="$(cat "__MODE__" 2>/dev/null || echo ok)"
if [ "$mode" = fail ]; then
  echo '%%CHAIN%% lane=L1 mode=extract status=fail code=F-SELECTOR chars=0 elapsed_s=0.1 next=none'
  exit 1
fi
printf '[{"i":0,"ref":"e1","sel":"a","text":"Alpha link","href":"/a"},{"i":1,"ref":"e2","sel":"a","text":"Beta link","href":"/b"}]'
echo
echo '%%CHAIN%% lane=L1 mode=extract status=ok code=- elapsed_s=0.1 extract=2 total=2'
echo '{"i":2}'
EXEC
sed -i "s|__ARGS__|$T/exec-args|; s|__MODE__|$T/exec-mode|" "$T/exec.sh"
chmod +x "$T/exec.sh"
echo ok > "$T/exec-mode"

export PU_TOOLS PU_ROOT
export PU_NL_EXECUTOR="$T/exec.sh"

calls_since() { # baseline -> number of model calls made after that baseline
  local now; now=$(cat "$T/count" 2>/dev/null || echo 0)
  echo $(( now - ${1:-0} ))
}
run_gate() { # env is already set by the caller; args -> stdout, rc in $?
  "$NODE" "$TREE/bin/nl-run.mjs" "$@"
}
llm_env_on() {
  export PU_LLM_BASE_URL="http://127.0.0.1:$LPORT/v1"
  export PU_LLM_MODEL="fake-model"
  export PU_LLM_KEY_ENV="NL_TEST_KEY"
  export NL_TEST_KEY="test-key-not-a-secret"
}
llm_env_off() {
  unset PU_LLM_BASE_URL PU_LLM_MODEL PU_LLM_KEY_ENV NL_TEST_KEY PU_LLM_KEY
}

# ---- 2. route decisions (dry-run: nothing runs) -----------------------------
llm_env_off
OUT="$(env -u PU_LLM_BASE_URL -u PU_LLM_MODEL -u PU_LLM_KEY_ENV -u NL_TEST_KEY -u PU_LLM_KEY \
  "$NODE" "$TREE/bin/nl-run.mjs" "read it" --url "$BASEURL/normal" --dry-run 2>&1)"
has "$OUT" "route=chain" && ok route-no-key "no key -> chain" || no route-no-key "$OUT"

llm_env_on
OUT="$(run_gate "read it" --url "$BASEURL/normal" --dry-run 2>&1)"
has "$OUT" "route=llm reason=model" && ok route-with-key "key + model -> llm" || no route-with-key "$OUT"

OUT="$(run_gate "read it" --url "$BASEURL/normal" --dry-run --no-llm 2>&1)"
has "$OUT" "route=chain" && ok route-no-llm " --no-llm -> chain" || no route-no-llm "$OUT"

SKILL_ID="127.0.0.1:$PORT"
mkdir -p "$T/skills/$SKILL_ID"
printf '%s\n' "{\"skillId\":\"$SKILL_ID\",\"origins\":[\"http://127.0.0.1:$PORT\"],\"riskClass\":\"READ_ONLY\",\"plan\":\"plan.json\",\"extractors\":\"\"}" > "$T/skills/$SKILL_ID/skill.json"
printf '%s\n' "{\"schemaVersion\":1,\"planId\":\"p.t\",\"origin\":\"http://127.0.0.1:$PORT\",\"riskClass\":\"READ_ONLY\",\"steps\":[{\"id\":\"g\",\"op\":\"goto\",\"url\":\"/\"}]}" > "$T/skills/$SKILL_ID/plan.json"
OUT="$(run_gate "read it" --url "$BASEURL/normal" --dry-run --skills-dir "$T/skills" 2>&1)"
has "$OUT" "route=script" && ok route-skill "site skill -> script" || no route-skill "$OUT"

# No key, but the model is configured: the key is the missing half.
llm_env_on; unset NL_TEST_KEY
OUT="$(run_gate "read it" --url "$BASEURL/normal" --dry-run 2>&1)"
has "$OUT" "reason=no_key" && ok route-missing-key "model set, key missing -> chain(no_key)" || no route-missing-key "$OUT"
llm_env_on

# ---- 3. end to end against the fake model ----------------------------------
# 3a. a good plan runs, and `contains` filters what the executor returned.
printf '%s\n' '{"steps":[{"cmd":"extract","url":"/normal","selector":"a","limit":10,"contains":"Beta"}]}' > "$T/replies"
curl -s "http://127.0.0.1:$LPORT/reset" >/dev/null 2>&1; C0=0; : > "$T/exec-args"
OUT="$(run_gate "뽑아라" --url "$BASEURL/normal" --json 2>&1)"; RC=$?
ROWS=$(printf '%s\n' "$OUT" | sed -n 's/.*"rows":\([0-9]*\).*/\1/p' | head -1)
[ $RC -eq 0 ] && has "$OUT" '"route":"llm"' && [ "$ROWS" = 1 ] && ok exec-ok "route=llm, one row after contains (rc=0)" \
  || no exec-ok "rc=$RC rows=${ROWS:-?} :: $(printf '%s' "$OUT" | tail -1 | cut -c1-160)"
[ "$(calls_since "$C0")" = 1 ] && ok single-plan-call "one model call" || no single-plan-call "calls=$(calls_since "$C0")"
has "$(cat "$T/exec-args")" "extract $BASEURL/normal a --limit 10" && ok exec-argv "run.sh CLI, same origin" || no exec-argv "$(cat "$T/exec-args")"

# 3b. a plan that leaves the origin is refused, then re-planned, then refused.
printf '%s\n' '{"steps":[{"cmd":"read","url":"https://elsewhere.test/x"}]}' > "$T/replies"
curl -s "http://127.0.0.1:$LPORT/reset" >/dev/null 2>&1; C0=0; : > "$T/exec-args"
OUT="$(run_gate "뽑아라" --url "$BASEURL/normal" --json 2>&1)"; RC=$?
[ $RC -eq 10 ] && has "$OUT" '"code":"F-PLAN"' && has "$OUT" "cross_origin" && ok cross-origin "F-PLAN, named, exit 10" \
  || no cross-origin "rc=$RC :: $(printf '%s' "$OUT" | tail -1 | cut -c1-160)"
[ "$(calls_since "$C0")" = 2 ] && ok cross-origin-replan "planned exactly twice" || no cross-origin-replan "calls=$(calls_since "$C0")"
[ -s "$T/exec-args" ] && no cross-origin-no-exec "executor ran: $(cat "$T/exec-args")" || ok cross-origin-no-exec "nothing executed"

# 3c. a click plan without --allow-actions is refused; with it, it runs.
printf '%s\n' '{"steps":[{"cmd":"click","url":"/normal","selector":"#go"}]}' > "$T/replies"
curl -s "http://127.0.0.1:$LPORT/reset" >/dev/null 2>&1; C0=0
OUT="$(run_gate "눌러" --url "$BASEURL/normal" --json 2>&1)"; RC=$?
[ $RC -eq 10 ] && has "$OUT" "action_not_allowed:click" && ok action-gate "click refused without --allow-actions" \
  || no action-gate "rc=$RC :: $(printf '%s' "$OUT" | tail -1 | cut -c1-160)"
OUT="$(run_gate "눌러" --url "$BASEURL/normal" --json --allow-actions 2>&1)"; RC=$?
[ $RC -eq 0 ] && ok action-allowed "click runs with --allow-actions" || no action-allowed "rc=$RC :: $(printf '%s' "$OUT" | tail -1 | cut -c1-160)"

# 3d. invalid JSON once, a good plan second: one re-plan and success.
printf '%s\n' 'I will think about it.' '{"answer":"done","steps":[]}' > "$T/replies"
curl -s "http://127.0.0.1:$LPORT/reset" >/dev/null 2>&1; C0=0
OUT="$(run_gate "뽑아라" --url "$BASEURL/normal" --json 2>&1)"; RC=$?
[ $RC -eq 0 ] && has "$OUT" '"replans":1' && has "$OUT" '"answer":"done"' && ok replan-on-bad-json "re-planned once, then ok" \
  || no replan-on-bad-json "rc=$RC :: $(printf '%s' "$OUT" | tail -1 | cut -c1-160)"

# 3e. the step fails, the second plan works: one re-plan after execution.
echo fail > "$T/exec-mode"
printf '%s\n' '{"steps":[{"cmd":"extract","url":"/normal","selector":"a","limit":5}]}' > "$T/replies"
curl -s "http://127.0.0.1:$LPORT/reset" >/dev/null 2>&1; C0=0
OUT="$(run_gate "뽑아라" --url "$BASEURL/normal" --json 2>&1)"; RC=$?
# First plan executes and fails; the retry executes against the same stub and
# fails too, so this is the "second plan failed" path with TWO model calls.
[ $RC -eq 10 ] && has "$OUT" '"stage":"exec"' && ok exec-failure "failed step -> F-PLAN (exit 10)" \
  || no exec-failure "rc=$RC :: $(printf '%s' "$OUT" | tail -1 | cut -c1-160)"
[ "$(calls_since "$C0")" = 2 ] && ok exec-failure-replan "planned twice" || no exec-failure-replan "calls=$(calls_since "$C0")"
echo ok > "$T/exec-mode"

# 3f. the endpoint refuses twice: F-LLM after one retry.
printf '%s\n' 'http:500' > "$T/replies"
curl -s "http://127.0.0.1:$LPORT/reset" >/dev/null 2>&1; C0=0
OUT="$(run_gate "뽑아라" --url "$BASEURL/normal" --json --timeout-ms 5000 2>&1)"; RC=$?
[ $RC -eq 11 ] && has "$OUT" '"code":"F-LLM"' && ok model-error "500 -> F-LLM (exit 11)" \
  || no model-error "rc=$RC :: $(printf '%s' "$OUT" | tail -1 | cut -c1-160)"
[ "$(calls_since "$C0")" = 2 ] && ok model-retry "one retry on 5xx" || no model-retry "calls=$(calls_since "$C0")"

# 3g. a page L0 cannot read (403 challenge) is not handed to the model.
printf '%s\n' '{"answer":"x","steps":[]}' > "$T/replies"
curl -s "http://127.0.0.1:$LPORT/reset" >/dev/null 2>&1; C0=0
OUT="$(run_gate "뽑아라" --url "$BASEURL/forbidden" --json 2>&1)"; RC=$?
[ $RC -eq 12 ] && has "$OUT" '"stage":"read"' && ok read-refused "403 -> F-BOT/F-IP, no plan" \
  || no read-refused "rc=$RC :: $(printf '%s' "$OUT" | tail -1 | cut -c1-160)"
[ "$(calls_since "$C0")" = 0 ] && ok read-no-model "model never called" || no read-no-model "calls=$(calls_since "$C0")"

# ---- 4. fetch.sh --html-out ------------------------------------------------
rm -f "$T/kept.html"
bash "$TREE/bin/fetch.sh" "$BASEURL/normal" --html-out "$T/kept.html" >/dev/null 2>&1
[ -s "$T/kept.html" ] && has "$(cat "$T/kept.html")" "<html" && ok keep-html "raw HTML kept on a readable answer" || no keep-html "not written"
rm -f "$T/kept2.html"
bash "$TREE/bin/fetch.sh" "$BASEURL/forbidden" --html-out "$T/kept2.html" >/dev/null 2>&1
[ -e "$T/kept2.html" ] && no keep-html-refused "a blocked page was kept" || ok keep-html-refused "nothing kept for a blocked page"

# ---- 5. page-outline.py ----------------------------------------------------
cat > "$T/page.html" <<'HTML'
<html><head><title>Test Page</title></head><body>
<nav><a href="/menu">Menu Item</a></nav>
<h1>Heading One</h1>
<h2>Section</h2>
<p>Some text <a href="/docs">Docs</a> and <a href="javascript:void(0)">JS</a>.</p>
<input name="q" type="search">
<a href="#top">Top</a>
</body></html>
HTML
OUT="$(python3 "$TREE/bin/page-outline.py" < "$T/page.html" 2>&1)"
has "$OUT" $'title\tTest Page' && ok outline-title "title line" || no outline-title "$OUT"
has "$OUT" 'sel=a[href="/docs"]' && ok outline-selector "attribute selector hint" || no outline-selector "$OUT"
has "$OUT" 'sel=input[name="q"]' && ok outline-input "input name selector" || no outline-input "$OUT"
has "$OUT" 'count	h1=1 h2=1' && ok outline-count "per-tag count" || no outline-count "$OUT"
has "$OUT" 'Menu Item' && no outline-chrome "nav link listed" || ok outline-chrome "nav/header/footer left out"
has "$OUT" 'javascript:void' && no outline-js "javascript: href listed" || ok outline-js "javascript:/# links left out"
has "$OUT" 'note	content area only' && ok outline-note "the omission is said in the data" || no outline-note "$OUT"

echo
echo "nl-route: PASS=$NP FAIL=$NF"
[ "$NF" -eq 0 ]
