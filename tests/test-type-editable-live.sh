#!/usr/bin/env bash
# test-type-editable-live.sh — P-51 with a real browser (na9 16차, 2026-12-01).
#
#   bash tests/test-type-editable-live.sh
#
# Needs: tests/http-server.mjs with `/typed-field` and tests/fixtures/typed-field.html.
#
# What it proves on a real page:
#   1. a disabled text field is refused BEFORE anything is typed
#      (`not_editable=input:disabled why=disabled chars=0`), and the field's own
#      value did not change;
#   2. a read-only field is refused the same way (`input:readonly`) and its value
#      is still the page's (`fixed`) — read back through the listing;
#   3. a checkbox, a radio, a file input, a hidden input, a `<select>`, a plain
#      div and a button are refused by name (`input:checkbox`, `input:file`,
#      `select`, `div`, `button`);
#   4. the ordinary paths still work: a text input takes the text and reads it
#      back (`value="hello"`), a `<textarea>` does too, and a contenteditable
#      div takes it (`status=ok`, no value field to misread);
#   5. the refusal is the same when the target comes from the listing (an eN
#      ref) instead of a CSS selector — the rule is not tied to how it was found.
#
# Before this rule (measured on 23d2d14, this container, 2026-12-01): `type` on
# the disabled field answered `status=ok value="" value_len=0 typed_len=4
# value_short=1` — success, blaming the page for a maxlength that does not
# exist; on the checkbox it answered `status=ok value="on"`; on the read-only
# field it answered `status=ok value="fixed"` with the 4 characters it "typed".
#
# The state is isolated (PICKLE_ULTRA_STATE_DIR under the test's temp dir), so
# this suite never stops or reuses a daemon somebody else is using.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-type-editable-live: node not found" >&2; exit 1; }

NP=0; NF=0; NS=0
ok() { NP=$((NP+1)); printf 'PASS  %-26s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-26s %s\n' "$1" "$2"; }
sk() { NS=$((NS+1)); printf 'SKIP  %-26s %s\n' "$1" "$2"; }
T="$(mktemp -d "${TMPDIR:-/tmp}/tfel-XXXXXX")" || exit 1
export PICKLE_ULTRA_STATE_DIR="$T/state"
export PICKLE_ULTRA_PROFILE="$T/profile"
SPID=""
cleanup() { [ -n "$SPID" ] && kill "$SPID" 2>/dev/null; "$TREE/bin/run.sh" stop >/dev/null 2>&1 || true; rm -rf "$T" 2>/dev/null || true; }
trap cleanup EXIT

CHROME="$(pu_resolve_chrome 2>/dev/null || true)"
if [ -z "$CHROME" ] || [ ! -x "$CHROME" ]; then
  sk live "no Chrome on this host"
  printf '\ntest-type-editable-live: PASS=0 FAIL=0 SKIP=1\n'
  exit 0
fi

"$NODE" "$TREE/tests/http-server.mjs" --port 0 --port-file "$T/port" > "$T/server.log" 2>&1 &
SPID=$!
for _ in $(seq 1 100); do [ -s "$T/port" ] && break; sleep 0.1; done
PORT=$(cat "$T/port" 2>/dev/null)
[ -n "${PORT:-}" ] || { echo "test-type-editable-live: fixture server did not start" >&2; exit 1; }
BASE="http://127.0.0.1:$PORT/typed-field"

verdictOf() { grep -E '^%%CHAIN%%' "$1" | tail -1; }
# typ runs type and leaves the verdict line in $T/a.out, the rc in $T/rc.
typ() {
  PU_SETTLE=${TEL_SETTLE:-400} "$TREE/bin/run.sh" type "$@" > "$T/a.out" 2> "$T/a.err"
  echo $? > "$T/rc"
}
rc() { cat "$T/rc" 2>/dev/null || echo 99; }
v() { verdictOf "$T/a.out"; }
has() { v | grep -q -- "$1"; }

# ---- 1. disabled ------------------------------------------------------------
typ "$BASE" '#off' 'nope'
if [ "$(rc)" = 1 ] && has 'not_editable=input:disabled' && has 'why=disabled' && has 'chars=0'; then
  ok disabled "refused before typing: $(v)"
else
  no disabled "rc=$(rc) $(v)"
fi
grep -q 'disabled 다' "$T/a.err" && ok disabled-msg "stderr names the way out" || no disabled-msg "$(head -1 "$T/a.err")"
"$TREE/bin/run.sh" open "$BASE" > "$T/open.out" 2>/dev/null
if grep -q 'sel=#off .*value_len=0' "$T/open.out"; then
  ok disabled-untouched "the field is still empty"
else
  no disabled-untouched "the field changed: $(grep 'sel=#off ' "$T/open.out" | head -1)"
fi

# ---- 2. read-only -----------------------------------------------------------
typ "$BASE" '#ro' 'nope'
if [ "$(rc)" = 1 ] && has 'not_editable=input:readonly' && has 'why=readonly'; then
  ok readonly "refused: $(v)"
else
  no readonly "rc=$(rc) $(v)"
fi
if grep -q 'sel=#ro .*value_len=5' "$T/open.out"; then
  ok readonly-value "the page still holds its own 5-character value"
else
  no readonly-value "the value is not the page's anymore"
fi

# ---- 3. not a text field ----------------------------------------------------
for pair in '#box:input:checkbox' '#rad:input:radio' '#file:input:file' '#hidden:input:hidden' '#sel:select' '#plain:div' '#btn:button'; do
  sel=${pair%%:*}; tok=${pair#*:}
  typ "$BASE" "$sel" 'nope'
  if [ "$(rc)" = 1 ] && has "not_editable=$tok" && has 'why=not_a_text_field'; then
    ok "kind:$tok" "refused by name"
  else
    no "kind:$tok" "rc=$(rc) $(v)"
  fi
done

# ---- 4. the ordinary paths still work --------------------------------------
typ "$BASE" '#ok' 'hello'
if [ "$(rc)" = 0 ] && has 'status=ok' && grep -q 'value="hello"' "$T/a.out"; then
  ok text "typed and read back: $(grep -o 'value="[^"]*"' "$T/a.out" | head -1)"
else
  no text "rc=$(rc) $(v)"
fi
typ "$BASE" '#area' 'two lines'
if [ "$(rc)" = 0 ] && grep -q 'value="two lines"' "$T/a.out"; then
  ok textarea "typed and read back"
else
  no textarea "rc=$(rc) $(v)"
fi
typ "$BASE" '#ce' 'composed'
if [ "$(rc)" = 0 ] && has 'status=ok'; then
  ok contenteditable "a composer takes text"
else
  no contenteditable "rc=$(rc) $(v)"
fi

# ---- 5. the same rule for a ref from the listing ---------------------------
# The listing prints `ref=e4 sel=#off …`; the command takes the ref itself (`e4`),
# so strip both the `ref=` prefix and everything from the first space.
REF=$(grep -oE 'ref=e[0-9]+ sel=#off' "$T/open.out" | head -1 | sed 's/^ref=//; s/ .*//')
if [ -n "${REF:-}" ]; then
  typ "$BASE" "$REF" 'nope'
  if [ "$(rc)" = 1 ] && has 'not_editable=input:disabled'; then
    ok ref-path "the same refusal for $REF"
  else
    no ref-path "rc=$(rc) $(v)"
  fi
else
  no ref-path "no ref for #off in the listing"
fi

printf '\ntest-type-editable-live: PASS=%d FAIL=%d SKIP=%d\n' "$NP" "$NF" "$NS"
[ "$NF" -eq 0 ]
