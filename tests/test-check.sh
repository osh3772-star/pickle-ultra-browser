#!/usr/bin/env bash
# test-check.sh — `run.sh check` (P-40): read the state, press only if it must.
#
#   bash tests/test-check.sh
#
# Offline (always): the argument contract (unknown option, non-integer
# --wait-ms and a missing target are refused with exit 2 before any browser
# work), the GENERATED script parses and carries the wiring (`p.checkFacts`,
# `checkPlan`, `checkVerify`, `docState`), the rule is not copied into the shell,
# and tests/check-cases.mjs (67 cases: the decision table, the verify rule and the
# page code against stand-in elements) passes.
# With Chrome: the fixture /check-form — an unchecked box is pressed once, a box
# already in the wanted state is NOT pressed (the page's own click counter stays
# put, which is what "converges instead of toggling" means), a repeated `check`
# is a no-op, `--off` unchecks, a radio `--off` is refused without a press, a
# disabled/hidden/non-checkable target is refused by name, an aria switch is
# driven through the page's own handler, and a same-document pushState does not
# report nav=1.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-check: node not found" >&2; exit 1; }

T="$(mktemp -d "${TMPDIR:-/tmp}/check-XXXXXX")" || exit 1
export PICKLE_ULTRA_STATE_DIR="$T/state"
export PICKLE_ULTRA_PROFILE="$T/state/profile"
mkdir -p "$PICKLE_ULTRA_STATE_DIR"; touch "$PICKLE_ULTRA_STATE_DIR/keep"
SRV_PID=""
cleanup() {
  "$TREE/bin/run.sh" stop >/dev/null 2>&1 || true
  [ -n "$SRV_PID" ] && kill "$SRV_PID" 2>/dev/null || true
  [ -n "$SRV_PID" ] && wait "$SRV_PID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

NP=0; NF=0; NS=0
ok() { NP=$((NP+1)); printf 'PASS  %-24s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-24s %s\n' "$1" "$2"; }
sk() { NS=$((NS+1)); printf 'SKIP  %-24s %s\n' "$1" "$2"; }
line_of() { printf '%s\n' "$1" | grep '^%%CHAIN%%' | tail -1; }

# ---- offline: the argument contract ---------------------------------------
B="http://127.0.0.1:9/"
OUT=$(bash "$TREE/bin/run.sh" check "$B" '#x' --bogus 2>&1); RC=$?
[ "$RC" = 2 ] && ok option-refused "unknown option exits 2" || no option-refused "rc=$RC out=$OUT"
OUT=$(bash "$TREE/bin/run.sh" check "$B" '#x' --wait-ms abc 2>&1); RC=$?
[ "$RC" = 2 ] && ok waitms-refused "non-integer --wait-ms exits 2" || no waitms-refused "rc=$RC out=$OUT"
OUT=$(bash "$TREE/bin/run.sh" check "$B" 2>&1); RC=$?
# P-74/P-82 (na9 20차, 2026-12-02): this used to assert exit 1 — the shell's
# `${1:?usage: …}` and the page-failure code. A missing target is an ARGUMENT
# error: exit 2, one sentence, before a browser.
[ "$RC" = 2 ] && printf '%s' "$OUT" | grep -q 'usage: run.sh check' && ok target-required "missing target exits 2 with usage" || no target-required "rc=$RC out=$OUT"
bash "$TREE/bin/run.sh" --help 2>&1 | grep -q 'check <url> <ref|css>' && ok usage "usage lists check" || no usage "usage does not mention check"

# The rule lives in the module, not in the shell: a second copy is how two
# answers to "may I press this" start to disagree.
COPIES=$(grep -cE "'(radio_cannot_uncheck|not_checkable|check_disabled|check_hidden)'" "$TREE/bin/run.sh" 2>/dev/null || true)
[ "${COPIES:-0}" = 0 ] && ok rule-one-copy "bin/run.sh carries no copy of the rule" || no rule-one-copy "run.sh mentions the refusal names ${COPIES}x"

# ---- offline: the GENERATED script parses and is wired ---------------------
FS="$T/faked"; mkdir -p "$FS"; touch "$FS/keep"
"$NODE" "$HERE/fake-daemon.mjs" --sock "$FS/cdp-daemon.sock" --mode ok --save-script "$T/check.mjs" > "$T/fd.log" 2>&1 &
FD=$!
for i in $(seq 1 50); do [ -S "$FS/cdp-daemon.sock" ] && break; sleep 0.1; done
PICKLE_ULTRA_STATE_DIR="$FS" PICKLE_ULTRA_PROFILE="$FS/profile" bash "$TREE/bin/run.sh" check "$B" '#agree' --off --wait-ms 150 >/dev/null 2>&1 || true
if [ -s "$T/check.mjs" ] && "$NODE" --check "$T/check.mjs" > "$T/chk.txt" 2>&1; then
  ok generated-script "the script run.sh sends parses (node --check)"
else
  no generated-script "$(head -3 "$T/chk.txt" 2>/dev/null | tr '\n' ' ') script=$([ -s "$T/check.mjs" ] && echo yes || echo missing)"
fi
WANTED="p.checkFacts:p.checkPlan:checkPlan:checkVerify:docState:checkLine"
MISS=""
for w in p.checkFacts checkPlan checkVerify docState checkLine; do
  grep -q "$w" "$T/check.mjs" 2>/dev/null || MISS="$MISS $w"
done
[ -z "$MISS" ] && ok generated-wiring "facts, plan, verify, docState and the line reached the script" || no generated-wiring "missing:$MISS"
grep -q 'want: "off"\|want: \\"off\\"' "$T/check.mjs" 2>/dev/null && ok generated-want "--off reached the script" || no generated-want "$(grep -m1 'want' "$T/check.mjs" 2>/dev/null | head -c 120)"
kill "$FD" 2>/dev/null; wait "$FD" 2>/dev/null

# ---- offline: the module's own cases --------------------------------------
CC=$("$NODE" "$HERE/check-cases.mjs" "$TREE" 2>&1); CRC=$?
SUM=$(printf '%s\n' "$CC" | sed -n 's/^check cases: \(.*\)$/\1/p' | tail -1)
if [ "$CRC" = 0 ] && printf '%s' "$SUM" | grep -q ' 0 FAIL'; then
  ok cases "check-cases: $SUM"
else
  no cases "rc=$CRC $SUM $(printf '%s\n' "$CC" | grep '^FAIL' | head -3 | tr '\n' ' ')"
fi

# ---- live (needs Chrome) --------------------------------------------------
CHROME="$(pu_resolve_chrome 2>/dev/null || true)"
if [ -z "$CHROME" ] || [ ! -x "$CHROME" ]; then
  sk live "no Chrome on this host"
  echo "test-check: PASS=$NP FAIL=$NF SKIP=$NS"
  [ "$NF" -eq 0 ] || exit 1
  exit 0
fi

"$NODE" "$HERE/http-server.mjs" --port 0 --port-file "$T/port" > "$T/server.log" 2>&1 &
SRV_PID=$!
for i in $(seq 1 50); do [ -s "$T/port" ] && break; sleep 0.1; done
BASE="http://127.0.0.1:$(cat "$T/port" 2>/dev/null)"
U="$BASE/check-form"
ck() { PU_SETTLE=${CK_SETTLE:-300} timeout 120 bash "$TREE/bin/run.sh" check "$@" 2> "$T/err.txt"; }

# 1. off → on: exactly one press, and the line says the page moved.
OUT=$(ck "$U" '#terms'); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 0 ] && [ "$(printf '%s' "$L")" != "" ] && printf '%s' "$L" | grep -q 'status=ok' && printf '%s' "$L" | grep -q 'check=on want=on changed=1 clicks=1 kind=checkbox was=off'; then
  ok live-off-on "one press, page holds on"
else
  no live-off-on "rc=$RC line=$L err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
fi

# 2. already on: nothing pressed (the page's own counter proves it).
OUT=$(ck "$U" '#agree'); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 0 ] && printf '%s' "$L" | grep -q 'check=on want=on changed=0 clicks=0'; then
  ok live-noop "a box already on is not pressed"
else
  no live-noop "rc=$RC line=$L err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
fi
# Running `check` again is the same question, and #agree's default is checked:
# every invocation re-navigates, so this is the "already in that state" path
# being taken twice on the same page state — it must never become a press.
OUT=$(ck "$U" '#agree'); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 0 ] && printf '%s' "$L" | grep -q 'changed=0 clicks=0'; then
  ok live-idempotent "asking again presses nothing"
else
  no live-idempotent "rc=$RC line=$L"
fi

# 4. --off unchecks a native box that the page has checked by default.
OUT=$(ck "$U" '#agree' --off); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 0 ] && printf '%s' "$L" | grep -q 'check=off want=off changed=1 clicks=1'; then
  ok live-off "one press, page holds off"
else
  no live-off "rc=$RC line=$L"
fi

# 5. a radio group: selecting a sibling is a press; --off is refused BEFORE any
#    press (the page's counter for the selected radio must stay put).
OUT=$(ck "$U" '#plan-b'); RC=$?; L=$(line_of "$OUT")
printf '%s' "$L" | grep -q 'kind=radio' && printf '%s' "$L" | grep -q 'changed=1 clicks=1' && ok live-radio "selecting a radio is a press" || no live-radio "rc=$RC line=$L"
OUT=$(ck "$U" '#plan-p' --off); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 1 ] && printf '%s' "$L" | grep -q 'code=F-CHECK' && printf '%s' "$T/err.txt" >/dev/null && grep -q 'radio_cannot_uncheck' "$T/err.txt"; then
  ok live-radio-off "radio --off is refused by name"
else
  no live-radio-off "rc=$RC line=$L err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
fi
printf '%s' "$L" | grep -q 'clicks=0' && ok live-radio-nopress "the refusal line says it did not press (clicks=0)" || no live-radio-nopress "line=$L"

# 6. refusals name what is wrong, and each is its own answer.
for spec in '#dis:check_disabled' '#hid:check_hidden' '#name:not_checkable'; do
  TGT=${spec%%:*}; WHY=${spec##*:}
  OUT=$(ck "$U" "$TGT"); RC=$?; L=$(line_of "$OUT")
  if [ "$RC" = 1 ] && printf '%s' "$L" | grep -q 'code=F-CHECK' && grep -q "$WHY" "$T/err.txt"; then
    ok "live-$(printf '%s' "$WHY" | tr '_' '-')" "refused: $WHY"
  else
    no "live-$(printf '%s' "$WHY" | tr '_' '-')" "rc=$RC line=$L err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
  fi
done

# 7. an aria switch has no checked property: the page's own handler must be what
#    moves it, and the re-read is what says it moved.
OUT=$(ck "$U" '#sw'); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 0 ] && printf '%s' "$L" | grep -q 'kind=switch' && printf '%s' "$L" | grep -q 'aria=1' && printf '%s' "$L" | grep -q 'changed=1 clicks=1'; then
  ok live-aria-switch "aria switch driven through the page"
else
  no live-aria-switch "rc=$RC line=$L err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
fi

# 8. a same-document move (pushState) is not a new document: no nav=1.
OUT=$(ck "$U" '#pushed'); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 0 ] && printf '%s' "$L" | grep -q 'check=on' && ! printf '%s' "$L" | grep -q 'nav=1'; then
  ok live-same-doc "pushState does not report nav=1"
else
  no live-same-doc "rc=$RC line=$L"
fi

# 9. a box whose point another element owns (na9 48차, ported 2026-12-11). The
#    press is refused and the cover is named; nothing is claimed as pressed, and
#    the state is not reported as if the page had refused it. --force-click is
#    the explicit way past it (the press then lands on the cover, so the state
#    really did not change — and the line says clicks=1, not "not_changed" by
#    accident).
P="$BASE/point"
OUT=$(ck "$P" '#cbcover'); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 1 ] && printf '%s' "$L" | grep -q 'code=F-OCCLUDED' && printf '%s' "$L" | grep -q 'covering=button#cover' && printf '%s' "$L" | grep -q 'clicks=0'; then
  ok live-occluded "a covered box is refused, named, and not pressed"
else
  no live-occluded "rc=$RC line=$L err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
fi
OUT=$(ck "$P" '#cbcover' --force-click); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 1 ] && ! printf '%s' "$L" | grep -q 'code=F-OCCLUDED' && printf '%s' "$L" | grep -q 'clicks=1'; then
  ok live-occluded-force "--force-click presses the point anyway (clicks=1)"
else
  no live-occluded-force "rc=$RC line=$L"
fi

# 10. The box's own <label for=…> is NOT a cover (na9 49차 P-191, ported
#     2026-12-11): pressing the label operates the box, so the press reaches it.
#     Measured before the rule: refused as F-OCCLUDED covering=label#labelfor.
OUT=$(ck "$P" '#agree'); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 0 ] && printf '%s' "$L" | grep -q 'check=on want=on changed=1 clicks=1'; then
  ok live-under-label "a box under its own label is pressed through the label"
else
  no live-under-label "rc=$RC line=$L err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
fi

# 11. A target that names nothing (na9 49차 P-195, ported 2026-12-11): the line
#     used to claim `check=off` for a control that does not exist, and the
#     sentence talked about a state instead of the missing target.
OUT=$(ck "$U" '#nope'); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 1 ] && printf '%s' "$L" | grep -q 'code=F-SELECTOR' && printf '%s' "$L" | grep -q 'check=none' \
   && grep -q '아무것도 가리키지 않는다' "$T/err.txt"; then
  ok live-notfound "nothing matched: F-SELECTOR, check=none, the sentence says so"
else
  no live-notfound "rc=$RC line=$L err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
fi

echo "test-check: PASS=$NP FAIL=$NF SKIP=$NS"
[ "$NF" -eq 0 ] || exit 1
exit 0
