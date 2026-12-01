#!/usr/bin/env bash
# test-port-live.sh — the four listing/reading items and the extract cap, in a
# real browser (P-46, P-49, P-47, P-48, P-45).
#
#   bash tests/test-port-live.sh
#
# The offline cases (tests/port-cases) run the same page code against a stand-in
# DOM; this suite is the other half: what Chrome and the daemon actually do.
#
#   P-46  open on a 320-control page says refs=300 truncated=1 refs_cap=300, and a
#         page under the cap says refs=<n> with no truncation.
#   P-49  %%MARK%% carries what the daemon measured: text_len/text_cut for a long
#         name, value_len for filled/empty/select fields, checked/disabled, and a
#         password line that names the field and never its value.
#   P-47  scroll says how far it moved (moved=, y=, doc_h=, vp_h=) and says
#         fits=1 when the window had nothing to scroll.
#   P-48  type says when the page clamped the value (value_short=1, typed_len=) and
#         when we cut the print (value_cut=1, value_len=), without splitting a
#         surrogate pair.
#   P-52  a link target the daemon had to cut says href_len= (na9 16차), and a
#         short one prints exactly the bytes it always did.
#   P-45  extract says how much of the list it returned (extract= total= truncated=
#         limit=), and refuses a --limit outside 1..2000 before any browser work.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-port-live: node not found" >&2; exit 1; }

T="$(mktemp -d "${TMPDIR:-/tmp}/portlive-XXXXXX")" || exit 1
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
ok() { NP=$((NP+1)); printf 'PASS  %-22s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-22s %s\n' "$1" "$2"; }
sk() { NS=$((NS+1)); printf 'SKIP  %-22s %s\n' "$1" "$2"; }
line_of() { printf '%s\n' "$1" | grep '^%%CHAIN%%' | tail -1; }
has() { printf '%s' "$1" | grep -q -- "$2"; }
# The first line that carries a given marker (the human line of an action).
human() { printf '%s\n' "$1" | grep -v '^%%' | grep -m1 -- "$2"; }

# ---- offline: extract's --limit contract (no browser) ---------------------
B="http://127.0.0.1:9/"
OUT=$(bash "$TREE/bin/run.sh" extract "$B" 'a' --limit 5000 2>&1); RC=$?
[ "$RC" = 2 ] && ok limit-max "extract --limit 5000 exits 2" || no limit-max "rc=$RC out=$(printf '%s' "$OUT" | head -2 | tr '\n' ' ')"
OUT=$(bash "$TREE/bin/run.sh" extract "$B" 'a' --limit abc 2>&1); RC=$?
[ "$RC" = 2 ] && ok limit-int "extract --limit abc exits 2" || no limit-int "rc=$RC"

CHROME="$(pu_resolve_chrome 2>/dev/null || true)"
if [ -z "$CHROME" ] || [ ! -x "$CHROME" ]; then
  sk live "no Chrome on this host"
  echo "test-port-live: PASS=$NP FAIL=$NF SKIP=$NS"
  [ "$NF" -eq 0 ] || exit 1
  exit 0
fi

"$NODE" "$HERE/http-server.mjs" --port 0 --port-file "$T/port" > "$T/server.log" 2>&1 &
SRV_PID=$!
for i in $(seq 1 50); do [ -s "$T/port" ] && break; sleep 0.1; done
BASE="http://127.0.0.1:$(cat "$T/port" 2>/dev/null)"
R() { PU_SETTLE=${PL_SETTLE:-400} timeout 150 bash "$TREE/bin/run.sh" "$@" 2> "$T/err.txt"; }

# ---- P-52: a cut link target says so (na9 16차) ---------------------------
OUT=$(R open "$BASE/href-long"); RC=$?; L=$(line_of "$OUT")
HREFCUT=$(printf '%s\n' "$OUT" | grep 'sel=#long ' | head -1)
HREFOK=$(printf '%s\n' "$OUT" | grep 'sel=#short ' | head -1)
HLEN=$(printf '%s' "$HREFCUT" | sed -n 's/.* href_len=\([0-9]*\).*/\1/p')
if [ "$RC" = 0 ] && [ -n "$HLEN" ] && [ "${HLEN:-0}" -gt 300 ] && ! has "$HREFOK" 'href_len=' && has "$(cat "$T/err.txt")" 'href 가 300자에서 잘렸다'; then
  ok p52-href "a 441-character address: href_len=$HLEN + stderr; the short one is unchanged"
else
  no p52-href "rc=$RC href_len=$HLEN cut=$(printf '%s' "$HREFCUT" | tail -c 80) err=$(head -1 "$T/err.txt")"
fi
# ---- P-46: the listing says when it stopped at the cap --------------------
OUT=$(R open "$BASE/many-controls"); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 0 ] && has "$OUT" '^%%REFS%% refs=300 truncated=1 refs_cap=300' && has "$L" 'refs=300 truncated=1 refs_cap=300' && has "$(cat "$T/err.txt")" '잘렸다'; then
  ok p46-cap "320 controls: refs=300 truncated=1 refs_cap=300 + stderr"
else
  no p46-cap "rc=$RC line=$L refs=$(printf '%s' "$OUT" | grep -m1 '^%%REFS%%') err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
fi
MARKS=$(printf '%s\n' "$OUT" | grep -c '^%%MARK%%')
[ "$MARKS" = 300 ] && ok p46-marks "300 lines listed (MARKS=$MARKS)" || no p46-marks "MARKS=$MARKS"
OUT=$(R open "$BASE/normal"); RC=$?; L=$(line_of "$OUT")
NREF=$(printf '%s' "$OUT" | sed -n 's/^%%REFS%% refs=\([0-9]*\).*/\1/p' | head -1)
NMK=$(printf '%s\n' "$OUT" | grep -c '^%%MARK%%')
if [ "$RC" = 0 ] && [ -n "$NREF" ] && [ "$NREF" = "$NMK" ] && ! has "$L" 'truncated=1'; then
  ok p46-under "a page under the cap: refs=$NREF, no truncation"
else
  no p46-under "rc=$RC refs=$NREF marks=$NMK line=$L"
fi

# ---- P-49: %%MARK%% carries the measured facts ---------------------------
OUT=$(R open "$BASE/mark-form"); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 0 ]; then
  fail=""
  has "$OUT" 'text_len=113 text_cut=1' || fail="$fail text_len"
  has "$OUT" 'type=email value_len=14' || fail="$fail email_len"
  has "$OUT" 'type=text value_len=0' || fail="$fail empty_len"
  has "$OUT" 'type=checkbox value_len=[0-9]* checked=1' || fail="$fail checked1"
  has "$OUT" 'checked=0' || fail="$fail checked0"
  has "$OUT" 'disabled=1' || fail="$fail disabled"
  has "$OUT" 'tag=select' && has "$OUT" 'tag=select text="[^"]*" value_len=2' || fail="$fail select"
  has "$OUT" 'type=password' || fail="$fail pw-line"
  printf '%s\n' "$OUT" | grep 'type=password' | grep -q 'value_len=' && fail="$fail pw-value"
  printf '%s' "$OUT" | grep -q 'SECRET-NEVER-PRINT' && fail="$fail pw-leak"
  [ -z "$fail" ] && ok p49-facts "text_len/cut, value_len, checked, disabled, select, password" || no p49-facts "missing:$fail"
else
  no p49-facts "rc=$RC line=$L err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
fi

# ---- P-47: scroll says how far it moved ---------------------------------
OUT=$(R scroll "$BASE/tall" 3); RC=$?; L=$(line_of "$OUT")
Y=$(printf '%s' "$L" | sed -n 's/.* y=\([0-9]*\).*/\1/p')
DH=$(printf '%s' "$L" | sed -n 's/.* doc_h=\([0-9]*\).*/\1/p')
VH=$(printf '%s' "$L" | sed -n 's/.* vp_h=\([0-9]*\).*/\1/p')
if [ "$RC" = 0 ] && has "$L" 'scrolls=3 moved=3' && [ "${Y:-0}" -gt 0 ] && [ "${DH:-0}" -gt "${VH:-0}" ] && has "$L" 'at_end=1'; then
  ok p47-moved "scrolls=3 moved=3 y=$Y doc_h=$DH vp_h=$VH at_end=1"
else
  no p47-moved "rc=$RC line=$L"
fi
OUT=$(R scroll "$BASE/normal" 3); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 0 ] && has "$L" 'moved=0' && has "$L" 'fits=1' && has "$(cat "$T/err.txt")" '스크롤할 것이 없다'; then
  ok p47-fits "a short document: moved=0 fits=1 + stderr"
else
  no p47-fits "rc=$RC line=$L err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
fi

# ---- P-48: type says what the page kept and how much we printed ----------
OUT=$(R type "$BASE/value-form" '#m' 'abcdefghij'); RC=$?; H=$(human "$OUT" 'value=')
if [ "$RC" = 0 ] && has "$H" 'value="abcde"' && has "$H" 'value_len=5 typed_len=10 value_short=1' && has "$(cat "$T/err.txt")" '줄였다'; then
  ok p48-clamp "maxlength=5 on 10 typed: value_short=1 typed_len=10"
else
  no p48-clamp "rc=$RC human=$H err=$(head -2 "$T/err.txt" | tr '\n' ' ')"
fi
LONG=$(python3 -c 'print("x"*120)')
OUT=$(R type "$BASE/value-form" '#t' "$LONG"); RC=$?; H=$(human "$OUT" 'value=')
PRINTED=$(printf '%s' "$H" | sed -n 's/.*value="\([^"]*\)".*/\1/p')
if [ "$RC" = 0 ] && has "$H" 'value_cut=1' && has "$H" 'value_len=120' && has "$H" 'typed_len=120' && [ "${#PRINTED}" = 80 ] && has "$(cat "$T/err.txt")" '80자에서 잘렸다'; then
  ok p48-cut "120 typed: printed 80 units, value_len=120 value_cut=1"
else
  no p48-cut "rc=$RC printed=${#PRINTED} human=$(printf '%s' "$H" | cut -c1-160)"
fi
EMOJI=$(python3 -c 'print("a" + "\U0001F600"*41)')
OUT=$(R type "$BASE/value-form" '#e' "$EMOJI"); RC=$?; H=$(human "$OUT" 'value=')
UNITS=$(python3 - "$H" <<'PY'
import re, sys
m = re.search(r'value="([^"]*)"', sys.argv[1])
v = m.group(1) if m else ''
bad = 0
b = v.encode('utf-16-le', 'surrogatepass')
for i in range(0, len(b), 2):
    u = int.from_bytes(b[i:i+2], 'little')
    if 0xD800 <= u <= 0xDBFF:
        nxt = int.from_bytes(b[i+2:i+4], 'little') if i + 2 < len(b) else 0
        if not (0xDC00 <= nxt <= 0xDFFF):
            bad = 1
    if 0xDC00 <= u <= 0xDFFF:
        prev = int.from_bytes(b[i-2:i], 'little') if i >= 2 else 0
        if not (0xD800 <= prev <= 0xDBFF):
            bad = 1
print('%d %d' % (len(v.encode('utf-16-le', 'surrogatepass')) // 2, bad))
PY
)
UNITS_N=${UNITS%% *}; LONE=${UNITS##* }
# 79 or 80 whole characters: the pair at the 80-unit boundary is dropped rather
# than printed as half a character, which is what the cap is allowed to cost.
if [ "$RC" = 0 ] && has "$H" 'value_cut=1' && has "$H" 'value_len=83' && { [ "$UNITS_N" = 79 ] || [ "$UNITS_N" = 80 ]; } && [ "$LONE" = 0 ]; then
  ok p48-surrogate "a+41 emoji (83 units): $UNITS_N whole units printed, no split pair"
else
  no p48-surrogate "rc=$RC units=$UNITS_N lone=$LONE human=$(printf '%s' "$H" | cut -c1-120)"
fi

# ---- P-45: extract says how much of the list it returned -----------------
OUT=$(R extract "$BASE/many-controls" 'button' --limit 3); RC=$?; L=$(line_of "$OUT")
ROWS=$(printf '%s\n' "$OUT" | grep -c '^\[')
REFS=$(printf '%s\n' "$OUT" | grep '^\[' | grep -o '"ref":"e[0-9]*"' | wc -l | tr -d ' ')
if [ "$RC" = 0 ] && has "$L" 'extract=3 total=320 truncated=1 limit=3' && has "$(cat "$T/err.txt")" '317건이 빠졌다' && [ "$REFS" = 3 ]; then
  ok p45-limit "--limit 3: extract=3 total=320, 3 refs, 317 left out"
else
  no p45-limit "rc=$RC line=$L refs=$REFS rows=$ROWS"
fi
OUT=$(R extract "$BASE/many-controls" 'button'); RC=$?; L=$(line_of "$OUT")
if [ "$RC" = 0 ] && has "$L" 'extract=200 total=320 truncated=1 limit=200'; then
  ok p45-default "the default cap says extract=200 total=320"
else
  no p45-default "rc=$RC line=$L"
fi

echo "test-port-live: PASS=$NP FAIL=$NF SKIP=$NS"
[ "$NF" -eq 0 ] || exit 1
exit 0
