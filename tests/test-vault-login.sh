#!/usr/bin/env bash
# test-vault-login.sh — regression tests for bin/vault-login.mjs (PUB-301/302/
# 304/305/307). No real account, no real vault: a throwaway fixture server
# (tests/login-server.mjs), a throwaway vault and a state dir under /tmp.
#
#   bash tests/test-vault-login.sh
#
# What it proves:
#   * the entry's site and the URL host must agree (https, except loopback) —
#     refused as origin_mismatch before anything is opened
#   * a symlink at --state-file / --wait-answer-file is refused
#   * right credentials -> status=logged_in; wrong ones -> login_failed
#   * two-step sign-in (identifier screen, then password) -> logged_in, with the
#     identifier posted alone first
#   * a profile that is already signed in (no form) -> already_signed_in
#   * a second-factor screen -> status=verify, never logged_in
#   * a dashboard that still carries an off-canvas/faded login panel is a
#     success, not login_failed — and a slow POST is waited for, not judged
#     at one fixed instant
#   * a submit that lands on another host -> origin_mismatch, not "success"
#   * the --wait-answer-file bridge drives a CAPTCHA step to completion
#   * a one-time code given up front (--otp / --otp-file) answers a verification
#     screen in the same run, a refused code fails fast as verification_rejected,
#     and the auth hold keeps the daemon (and its browser) alive while a person
#     answers (na9 A1/A2)
#   * an identifier the browser itself refuses to submit is named
#     identifier_step_failed reason=form_validation, not login_fields_not_found
#   * the password and the URL query never appear in stdout or the state file,
#     and state/screenshot files are 0600
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-vault-login: node not found" >&2; exit 1; }
VAULT_PY="$TREE/agent-vault/vault.py"

# Isolated scratch space, explicitly under /tmp: no .state, no real vault.
T="$(mktemp -d /tmp/vault-login-XXXXXX)" || exit 1
TMPDIR="$T"; export TMPDIR
VAULT="$T/vault"
STATE="$T/state"
export PICKLE_ULTRA_STATE_DIR="$STATE"
export PICKLE_ULTRA_PROFILE="$T/profile"
SRV_PID=""
cleanup() {
  [ -n "$SRV_PID" ] && kill "$SRV_PID" 2>/dev/null || true
  [ -n "$SRV_PID" ] && wait "$SRV_PID" 2>/dev/null || true
  PICKLE_ULTRA_STATE_DIR="$STATE" "$NODE" "$TREE/bin/cdp-client.mjs" --stop >/dev/null 2>&1 || true
  sleep 0.5
  rm -rf "$T" || true
}
trap cleanup EXIT

NP=0; NF=0; NS=0
ok() { NP=$((NP+1)); printf 'PASS  %-20s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-20s %s\n' "$1" "$2"; }
sk() { NS=$((NS+1)); printf 'SKIP  %-20s %s\n' "$1" "$2"; }

USER_NAME="alice"
SECRET="pw-fixture-$RANDOM$RANDOM"
TOKEN="tok-$RANDOM$RANDOM"
OUT=""; RC=0
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

"$NODE" "$HERE/login-server.mjs" --port-file "$T/port" --user "$USER_NAME" --pw "$SECRET" --captcha 1234 --otp-code 654321 \
  > "$T/server.log" 2>&1 &
SRV_PID=$!
for i in $(seq 1 50); do [ -s "$T/port" ] && break; sleep 0.1; done
PORT="$(cat "$T/port" 2>/dev/null || true)"
if [ -z "$PORT" ]; then
  echo "test-vault-login: fixture server did not start" >&2
  cat "$T/server.log" >&2
  exit 1
fi
BASE="http://127.0.0.1:$PORT"

# run_login [args...] -> $OUT (stdout), $RC
run_login() {
  OUT=$(PU_VAULT_DIR="$VAULT" timeout 150 "$NODE" "$TREE/bin/vault-login.mjs" "$@" 2>"$T/last.err")
  RC=$?
}

# ---------------------------------------------------------------- origin gate
run_login "$BASE/login" example.com
if [ "$RC" -ne 0 ] && has "$OUT" '"status":"origin_mismatch"' && has "$OUT" '"reason":"host_mismatch"'; then
  ok origin-host-mismatch "site=example.com vs host=127.0.0.1 refused before launch"
else
  no origin-host-mismatch "rc=$RC out=$OUT"
fi

run_login "http://example.com/login" example.com
if [ "$RC" -ne 0 ] && has "$OUT" '"reason":"insecure_scheme"'; then
  ok origin-plain-http "plain http to a non-loopback host refused"
else
  no origin-plain-http "rc=$RC out=$OUT"
fi

run_login "https://login.example.net/enter" example.com
if [ "$RC" -ne 0 ] && has "$OUT" '"reason":"host_mismatch"'; then
  ok origin-other-host "unrelated https host refused"
else
  no origin-other-host "rc=$RC out=$OUT"
fi

# ------------------------------------------------- symlinked output paths
mkdir -p "$T/sy"
: > "$T/sy/real-state"
ln -s "$T/sy/real-state" "$T/sy/state-link"
run_login "$BASE/login" 127.0.0.1 --state-file "$T/sy/state-link"
if [ "$RC" -ne 0 ] && has "$OUT" '"status":"unsafe_path"' && has "$OUT" '"reason":"symlink"'; then
  ok symlink-state "symlinked --state-file refused"
else
  no symlink-state "rc=$RC out=$OUT"
fi

: > "$T/sy/real-answer"
ln -s "$T/sy/real-answer" "$T/sy/answer-link"
run_login "$BASE/login" 127.0.0.1 --wait-answer-file "$T/sy/answer-link"
if [ "$RC" -ne 0 ] && has "$OUT" '"status":"unsafe_path"'; then
  ok symlink-answer "symlinked --wait-answer-file refused"
else
  no symlink-answer "rc=$RC out=$OUT"
fi

# ---------------------------------------------------------------- browser cases
if ! pu_resolve_chrome >/dev/null 2>&1; then
  sk browser-login "no Chromium — browser cases skipped"
else
  PU_VAULT_DIR="$VAULT" python3 "$VAULT_PY" init >/dev/null || {
    echo "test-vault-login: cannot initialise a throwaway vault" >&2; exit 1; }

  # A matching loopback URL passes the gate. The value has no TAB and no JSON,
  # so no username/password can be parsed -> missing_credentials: proof the
  # gate let it through and nothing was typed.
  printf '%s\n' "single-token-value" | PU_VAULT_DIR="$VAULT" python3 "$VAULT_PY" store 127.0.0.1 --purpose "gate probe" >/dev/null
  run_login "$BASE/login" 127.0.0.1
  if has "$OUT" '"status":"missing_credentials"'; then
    ok loopback-allowed "http://127.0.0.1 accepted, then missing_credentials"
  else
    no loopback-allowed "rc=$RC out=$(printf '%s' "$OUT" | head -c 300)"
  fi

  printf '%s\t%s\n' "$USER_NAME" "$SECRET" | PU_VAULT_DIR="$VAULT" python3 "$VAULT_PY" store 127.0.0.1 --force --purpose "fixture login" >/dev/null

  # --- success -------------------------------------------------------------
  run_login "$BASE/login?token=$TOKEN" 127.0.0.1 --state-file "$T/ok.json" --shot "$T/ok.png"
  if [ "$RC" -eq 0 ] && has "$OUT" '"status":"logged_in"'; then
    ok login-success "correct entry -> status=logged_in"
  else
    no login-success "rc=$RC out=$(printf '%s' "$OUT" | head -c 400)"
  fi
  if [ -f "$T/ok.json" ] && [ "$(stat -c '%a' "$T/ok.json" 2>/dev/null)" = "600" ]; then
    ok state-mode "state file is 0600"
  else
    no state-mode "mode=$(stat -c '%a' "$T/ok.json" 2>/dev/null || echo missing)"
  fi
  if ! has "$OUT" "$SECRET" && ! { [ -f "$T/ok.json" ] && grep -q "$SECRET" "$T/ok.json"; }; then
    ok secret-hidden "password never printed or written"
  else
    no secret-hidden "the fixture password appeared in output/state"
  fi
  if ! has "$OUT" "$TOKEN" && ! { [ -f "$T/ok.json" ] && grep -q "$TOKEN" "$T/ok.json"; }; then
    ok query-stripped "URL query dropped from output and state"
  else
    no query-stripped "the token appeared in output/state"
  fi

  # --- two-step sign-in (identifier screen first, then password) -----------
  # Google/Microsoft: the password field does not exist until the identifier
  # screen is submitted. Without the needsIdStep path this ended in
  # login_fields_not_found.
  curl -s "$BASE/reset" >/dev/null 2>&1 || true
  run_login "$BASE/login-two-step" 127.0.0.1 --id-sel "#identifierId" --submit-sel "#identifierNext"
  if [ "$RC" -eq 0 ] && has "$OUT" '"status":"logged_in"'; then
    ok two-step-login "identifier screen -> password screen -> logged_in"
  else
    no two-step-login "rc=$RC out=$(printf '%s' "$OUT" | head -c 400)"
  fi
  J="$(curl -s "$BASE/journal" 2>/dev/null || true)"
  STAGES=$(printf '%s' "$J" | python3 -c 'import json,sys
try:
    r=json.load(sys.stdin).get("requests",[])
except Exception:
    print("unparsed"); raise SystemExit
if len(r)!=2: print("count=%d"%len(r)); raise SystemExit
print("%s id=%s pw=%s | %s id=%s pw=%s" % (r[0]["path"], r[0]["hasId"], r[0]["hasPw"], r[1]["path"], r[1]["hasId"], r[1]["hasPw"]))' 2>/dev/null || true)
  if [ "$STAGES" = "/login-two-step id=True pw=False | /login-two-step/pw id=False pw=True" ]; then
    ok two-step-stages "id posted alone, then the password on its own screen"
  else
    no two-step-stages "stages=$STAGES"
  fi
  if ! has "$OUT" "$SECRET" && ! has "$J" "$SECRET"; then
    ok two-step-secret-hidden "password never printed"
  else
    no two-step-secret-hidden "the fixture password appeared in output/journal"
  fi

  # --- already signed in (a live profile, no form on the page) -------------
  run_login "$BASE/session" 127.0.0.1 --state-file "$T/session.json"
  if [ "$RC" -eq 0 ] && has "$OUT" '"status":"already_signed_in"'; then
    ok already-signed-in "no form + logout link -> status=already_signed_in"
  else
    no already-signed-in "rc=$RC out=$(printf '%s' "$OUT" | head -c 400)"
  fi

  # --- second factor is a hand-over, not a success -------------------------
  # The real Google run landed on "2단계 인증 / 기기 확인" and was reported as
  # logged_in: a phone-approval screen has no password field, so the old rule
  # called it a session. It must come back as verify, with the page kept.
  run_login "$BASE/login-2fa" 127.0.0.1 --shot "$T/2fa.png" --state-file "$T/2fa.json"
  if [ "$RC" -eq 0 ] && has "$OUT" '"status":"verify"' && ! has "$OUT" '"status":"logged_in"'; then
    ok second-factor "2단계 인증 screen -> status=verify (not logged_in)"
  else
    no second-factor "rc=$RC out=$(printf '%s' "$OUT" | head -c 400)"
  fi
  if [ -f "$T/2fa.png" ] && [ "$(stat -c '%a' "$T/2fa.png" 2>/dev/null)" = "600" ]; then
    ok verify-shot-mode "2FA screenshot is 0600"
  else
    no verify-shot-mode "mode=$(stat -c '%a' "$T/2fa.png" 2>/dev/null || echo missing)"
  fi

  # --- a dashboard that also carries a parked / faded login panel ----------
  # Regression: input[type=password] existed (off-canvas, opacity:0), so a
  # signed-in dashboard was reported as login_failed.
  run_login "$BASE/login-parked" 127.0.0.1 --state-file "$T/parked.json"
  if [ "$RC" -eq 0 ] && has "$OUT" '"status":"logged_in"'; then
    ok parked-login "dashboard with hidden login panel -> logged_in"
  else
    no parked-login "rc=$RC out=$(printf '%s' "$OUT" | head -c 400)"
  fi

  # --- a slow POST (regression: fixed 4.5s judgement) ---------------------
  # The form is still on screen at 4.5s while the server authenticates; the
  # runner must keep watching instead of declaring login_failed.
  run_login "$BASE/login-slow" 127.0.0.1
  if [ "$RC" -eq 0 ] && has "$OUT" '"status":"logged_in"'; then
    ok slow-login "slow POST -> waited, then logged_in"
  else
    no slow-login "rc=$RC out=$(printf '%s' "$OUT" | head -c 400)"
  fi

  # --- wrong password ------------------------------------------------------
  printf '%s\t%s\n' "$USER_NAME" "wrong-$SECRET" | PU_VAULT_DIR="$VAULT" python3 "$VAULT_PY" store 127.0.0.1 --force --purpose "fixture login (wrong)" >/dev/null
  run_login "$BASE/login" 127.0.0.1 --state-file "$T/bad.json"
  if [ "$RC" -eq 0 ] && has "$OUT" '"status":"login_failed"'; then
    ok login-failure "wrong password -> status=login_failed (not success)"
  else
    no login-failure "rc=$RC out=$(printf '%s' "$OUT" | head -c 400)"
  fi

  # --- a submit that lands on another host --------------------------------
  run_login "$BASE/escape" 127.0.0.1 --state-file "$T/esc.json"
  if [ "$RC" -eq 0 ] && has "$OUT" '"status":"origin_mismatch"' && has "$OUT" '"reason":"host_mismatch"'; then
    ok post-submit-escape "foreign host after submit -> origin_mismatch (not logged_in)"
  else
    no post-submit-escape "rc=$RC out=$(printf '%s' "$OUT" | head -c 400)"
  fi

  # --- CAPTCHA bridge ------------------------------------------------------
  printf '%s\t%s\n' "$USER_NAME" "$SECRET" | PU_VAULT_DIR="$VAULT" python3 "$VAULT_PY" store 127.0.0.1 --force --purpose "fixture login" >/dev/null
  rm -f "$T/ans.txt" "$T/cap.json" "$T/cap.png" "$T/cap.rc"
  (
    PU_VAULT_DIR="$VAULT" timeout 150 "$NODE" "$TREE/bin/vault-login.mjs" "$BASE/captcha" 127.0.0.1 \
      --wait-answer-file "$T/ans.txt" --state-file "$T/cap.json" --shot "$T/cap.png" --wait-timeout 90 \
      > "$T/cap.out" 2>"$T/cap.err"
    echo $? > "$T/cap.rc"
  ) &
  CAP_PID=$!
  CAP_SEEN=0
  for i in $(seq 1 200); do
    if [ -f "$T/cap.json" ] && grep -q '"status":"captcha"' "$T/cap.json" 2>/dev/null; then CAP_SEEN=1; break; fi
    kill -0 "$CAP_PID" 2>/dev/null || break
    sleep 0.25
  done
  if [ "$CAP_SEEN" = "1" ]; then
    ok wait-answer-wait "state file reported captcha and waited for the answer"
    # auth hold: while a person answers, the idle watchdog is off (the keep file
    # exists). Without it the daemon could stop mid-verification and the space
    # the answer was meant for would be gone.
    if [ -f "$STATE/keep" ]; then ok auth-hold "daemon held awake while waiting"; else no auth-hold "no keep file during the wait"; fi
    printf '1234\n' > "$T/ans.txt"
    wait "$CAP_PID" 2>/dev/null
    CAPOUT="$(cat "$T/cap.out" 2>/dev/null)"
    CAPRC="$(cat "$T/cap.rc" 2>/dev/null || echo 1)"
    if [ "$CAPRC" = "0" ] && has "$CAPOUT" '"status":"logged_in"'; then
      ok wait-answer-login "answer file -> status=logged_in"
    else
      no wait-answer-login "rc=$CAPRC out=$(printf '%s' "$CAPOUT" | head -c 400)"
    fi
    if [ -f "$T/cap.png" ] && [ "$(stat -c '%a' "$T/cap.png" 2>/dev/null)" = "600" ]; then
      ok shot-mode "CAPTCHA screenshot is 0600"
    else
      no shot-mode "mode=$(stat -c '%a' "$T/cap.png" 2>/dev/null || echo missing)"
    fi
    if ! has "$CAPOUT" "$SECRET" && ! { [ -f "$T/cap.json" ] && grep -q "$SECRET" "$T/cap.json"; }; then
      ok captcha-secret-hidden "password never printed during the bridge"
    else
      no captcha-secret-hidden "password appeared during the bridge"
    fi
    if [ -f "$STATE/keep" ]; then no auth-hold-release "the keep file is still there after the wait"; else ok auth-hold-release "the auth hold was released"; fi
  else
    kill "$CAP_PID" 2>/dev/null || true
    wait "$CAP_PID" 2>/dev/null
    no wait-answer-wait "no captcha state (out=$(printf '%s' "$(cat "$T/cap.out" 2>/dev/null)" | head -c 300))"
  fi

  # --- a one-time code given up front answers the verification screen ------
  # Without --otp a 2FA code screen is a hand-over (verify, above). With one
  # the same screen is answered in the same run: no second person round-trip.
  printf '%s\t%s\n' "$USER_NAME" "$SECRET" | PU_VAULT_DIR="$VAULT" python3 "$VAULT_PY" store 127.0.0.1 --force --purpose "fixture login" >/dev/null
  rm -f "$T/otp.state" "$T/otp.png"
  OTP_START=$(date +%s)
  run_login "$BASE/otp" 127.0.0.1 --otp 654321 --state-file "$T/otp.state" --shot "$T/otp.png" --wait-timeout 120
  OTP_TOOK=$(( $(date +%s) - OTP_START ))
  if [ "$RC" -eq 0 ] && has "$OUT" '"status":"logged_in"'; then
    ok otp-oneshot "--otp answered the verification screen (${OTP_TOOK}s, no wait)"
  else
    no otp-oneshot "rc=$RC took=${OTP_TOOK}s out=$(printf '%s' "$OUT" | head -c 400)"
  fi
  if [ "$OTP_TOOK" -le 60 ]; then
    ok otp-fast "no human wait window was spent (${OTP_TOOK}s)"
  else
    no otp-fast "took ${OTP_TOOK}s"
  fi
  # --otp-file: same path, code in a 0600 file that is read once and removed
  rm -f "$T/code.txt" "$T/otp2.state"
  printf '654321\n' > "$T/code.txt"; chmod 600 "$T/code.txt"
  run_login "$BASE/otp" 127.0.0.1 --otp-file "$T/code.txt" --state-file "$T/otp2.state"
  if [ "$RC" -eq 0 ] && has "$OUT" '"status":"logged_in"'; then
    ok otp-file "--otp-file answered it too"
  else
    no otp-file "rc=$RC out=$(printf '%s' "$OUT" | head -c 400)"
  fi
  if [ -e "$T/code.txt" ]; then no otp-file-gone "the code file was left behind"; else ok otp-file-gone "the code file was read once and removed"; fi
  if ! has "$OUT" "654321"; then ok otp-hidden "the code never appears in output"; else no otp-hidden "the code appeared in output"; fi
  # a code file that others can read is refused, not read
  printf '654321\n' > "$T/code-open.txt"; chmod 644 "$T/code-open.txt"
  run_login "$BASE/otp" 127.0.0.1 --otp-file "$T/code-open.txt"
  if has "$OUT" '"status":"otp_file_unreadable"' && [ -e "$T/code-open.txt" ]; then
    ok otp-file-mode "a world-readable code file is refused and kept"
  else
    no otp-file-mode "rc=$RC out=$(printf '%s' "$OUT" | head -c 300)"
  fi

  # --- a wrong code is rejected without waiting the whole window -----------
  OTP_START=$(date +%s)
  run_login "$BASE/otp" 127.0.0.1 --otp 000000 --state-file "$T/otp3.state" --wait-timeout 120
  OTP_TOOK=$(( $(date +%s) - OTP_START ))
  if has "$OUT" '"status":"verification_rejected"' && [ "$OTP_TOOK" -le 90 ]; then
    ok otp-rejected "wrong code -> verification_rejected in ${OTP_TOOK}s"
  else
    no otp-rejected "rc=$RC took=${OTP_TOOK}s out=$(printf '%s' "$OUT" | head -c 400)"
  fi
  if [ -f "$STATE/keep" ]; then no otp-rejected-hold-off "the keep file is still there after a rejection"; else ok otp-rejected-hold-off "the auth hold was released on rejection"; fi

  # --- an identifier the browser's own validation refuses -------------------
  # <input type=email required> holding "alice" cannot be submitted: no request
  # is made, so waiting 20s for a password screen reports the wrong bug.
  curl -s "$BASE/reset" >/dev/null 2>&1 || true
  run_login "$BASE/login-email" 127.0.0.1 --id-sel "#email"
  ELPOSTED=$(curl -s "$BASE/journal" 2>/dev/null | grep -o '"method":"POST"' | wc -l | tr -d ' ')
  if has "$OUT" '"status":"identifier_step_failed"' && has "$OUT" '"reason":"form_validation"' && [ "$ELPOSTED" = 0 ]; then
    ok identifier-validation "form_validation named, nothing posted ($ELPOSTED posts)"
  else
    no identifier-validation "rc=$RC posts=$ELPOSTED out=$(printf '%s' "$OUT" | head -c 400)"
  fi

  # --- two clients starting the daemon at once (PUB-205) -------------------
  # One Chrome at a time: this sandbox has ulimit -u=256 and a second browser
  # tree is itself a resource failure. So the previous daemon is stopped first
  # and the two clients race for ONE fresh daemon, which is the case the lock
  # is for.
  PICKLE_ULTRA_STATE_DIR="$STATE" "$NODE" "$TREE/bin/cdp-client.mjs" --stop >/dev/null 2>&1 || true
  sleep 1
  LOCKSTATE="$T/lock-state"
  printf 'const t = await taskSpace("lockprobe"); const p = await t.acquirePage("p"); console.log("ok"); await t.finish({keep:[p]});\n' > "$T/probe.js"
  # A separate profile as well as a separate state dir: one Chrome profile
  # cannot be open twice, and that would mask a lock failure as a profile error.
  PICKLE_ULTRA_STATE_DIR="$LOCKSTATE" PICKLE_ULTRA_PROFILE="$T/lock-profile" timeout 150 "$NODE" "$TREE/bin/cdp-client.mjs" < "$T/probe.js" > "$T/l1.out" 2>&1 &
  LA=$!
  PICKLE_ULTRA_STATE_DIR="$LOCKSTATE" PICKLE_ULTRA_PROFILE="$T/lock-profile" timeout 150 "$NODE" "$TREE/bin/cdp-client.mjs" < "$T/probe.js" > "$T/l2.out" 2>&1 &
  LB=$!
  wait "$LA"; RA=$?
  wait "$LB"; RB=$?
  LAUNCHES=$(grep -cE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T.*sandbox=' "$LOCKSTATE/cdp-daemon.log" 2>/dev/null || echo 0)
  if [ "$RA" -eq 0 ] && [ "$RB" -eq 0 ] && [ "$LAUNCHES" = "1" ] && [ ! -d "$LOCKSTATE/daemon.start.lock" ]; then
    ok concurrent-start "two clients -> one daemon launch, lock cleaned up"
  else
    no concurrent-start "rc=$RA/$RB launches=$LAUNCHES lock=$( [ -d "$LOCKSTATE/daemon.start.lock" ] && echo left || echo gone ) out=$(head -c 200 "$T/l1.out" "$T/l2.out" 2>/dev/null | tr '\n' ' ')"
  fi
  PICKLE_ULTRA_STATE_DIR="$LOCKSTATE" "$NODE" "$TREE/bin/cdp-client.mjs" --stop >/dev/null 2>&1 || true
fi

echo "----"
echo "test-vault-login: PASS=$NP FAIL=$NF SKIP=$NS"
[ "$NF" -eq 0 ]
