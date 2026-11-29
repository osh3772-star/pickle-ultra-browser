#!/usr/bin/env bash
# test-pdf.sh — `run.sh pdf` (P-16).
#
#   bash tests/test-pdf.sh
#
# Offline (always): the argument contract — an unknown paper, a non-numeric
# margin and a missing output directory are refused before any browser work,
# with the exit code the other usage errors use (2) — plus the GENERATED script
# parsers (`node --check`), which is the only cheap way to catch a heredoc that
# ate a backslash.
# With Chrome: a real page prints to a real PDF (%PDF- magic, size > 0, paper/
# landscape/background/margin on the verdict line), and a URL that cannot be
# opened ends as F-NET with no file left behind — Chrome's own error page is not
# the caller's document (measured 2026-11-29: a 19KB "successful" PDF).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-pdf: node not found" >&2; exit 1; }

T="$(mktemp -d "${TMPDIR:-/tmp}/pdf-XXXXXX")" || exit 1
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

# ---- offline: the argument contract ---------------------------------------
B="http://127.0.0.1:9/"
OUT=$(bash "$TREE/bin/run.sh" pdf "$B" "$T/x.pdf" --paper b5 2>&1); RC=$?
[ "$RC" = 2 ] && ok paper-refused "unknown paper exits 2" || no paper-refused "rc=$RC out=$OUT"
OUT=$(bash "$TREE/bin/run.sh" pdf "$B" "$T/x.pdf" --margin wide 2>&1); RC=$?
[ "$RC" = 2 ] && ok margin-refused "non-numeric margin exits 2" || no margin-refused "rc=$RC out=$OUT"
OUT=$(bash "$TREE/bin/run.sh" pdf "$B" "$T/no-such-dir/x.pdf" 2>&1); RC=$?
[ "$RC" = 2 ] && ok dir-refused "missing output directory exits 2" || no dir-refused "rc=$RC out=$OUT"
bash "$TREE/bin/run.sh" --help 2>&1 | grep -q 'pdf <url> <out.pdf>' && ok usage "usage lists pdf" || no usage "usage does not mention pdf"

# ---- offline: the GENERATED script parses ---------------------------------
# The daemon runs a caller's script as AsyncFunction code, so a script that does
# not parse fails as a SyntaxError at run time. Capturing what run.sh sends and
# checking it needs no browser.
FS="$T/faked"; mkdir -p "$FS"; touch "$FS/keep"
"$NODE" "$HERE/fake-daemon.mjs" --sock "$FS/cdp-daemon.sock" --mode ok --save-script "$T/pdf.mjs" > "$T/fd.log" 2>&1 &
FD=$!
for i in $(seq 1 50); do [ -S "$FS/cdp-daemon.sock" ] && break; sleep 0.1; done
PICKLE_ULTRA_STATE_DIR="$FS" PICKLE_ULTRA_PROFILE="$FS/profile" bash "$TREE/bin/run.sh" pdf "$B" "$T/y.pdf" \
  --paper a3 --margin 5 --scale 0.8 --landscape --no-background >/dev/null 2>&1 || true
if [ -s "$T/pdf.mjs" ] && "$NODE" --check "$T/pdf.mjs" > "$T/chk.txt" 2>&1; then
  ok generated-script "the script run.sh sends parses (node --check)"
else
  no generated-script "$(head -3 "$T/chk.txt" 2>/dev/null | tr '\n' ' ') script=$([ -s "$T/pdf.mjs" ] && echo yes || echo missing)"
fi
if [ -s "$T/pdf.mjs" ] && grep -q "paperWidth: 11.69" "$T/pdf.mjs" && grep -q "margin: 0.1969" "$T/pdf.mjs" && grep -q "scale: 0.8" "$T/pdf.mjs"; then
  ok generated-options "a3 size, mm→inch margin and scale reached the print call"
else
  no generated-options "$(grep -E "paperWidth|margin:|scale:" "$T/pdf.mjs" 2>/dev/null | head -3 | tr '\n' ' ')"
fi
kill "$FD" 2>/dev/null; wait "$FD" 2>/dev/null

# ---- live (needs Chrome) --------------------------------------------------
CHROME="$(pu_resolve_chrome 2>/dev/null || true)"
if [ -z "$CHROME" ] || [ ! -x "$CHROME" ]; then
  sk live "no Chrome on this host"
  echo "test-pdf: PASS=$NP FAIL=$NF SKIP=$NS"
  [ "$NF" -eq 0 ] || exit 1
  exit 0
fi

SRV_PID=""
"$NODE" "$HERE/http-server.mjs" --port 0 --port-file "$T/port" > "$T/server.log" 2>&1 &
SRV_PID=$!
for i in $(seq 1 50); do [ -s "$T/port" ] && break; sleep 0.1; done
BASE="http://127.0.0.1:$(cat "$T/port")"

OUT=$(PU_SETTLE=800 bash "$TREE/bin/run.sh" pdf "$BASE/tall" "$T/doc.pdf" 2> "$T/err.txt"); RC=$?
L=$(printf '%s\n' "$OUT" | grep '^%%CHAIN%%' | tail -1)
MAGIC=0; [ -f "$T/doc.pdf" ] && head -c 5 "$T/doc.pdf" | grep -q '%PDF-' && MAGIC=1
BYTES=0; [ -f "$T/doc.pdf" ] && BYTES=$(python3 -c 'import os,sys; print(os.path.getsize(sys.argv[1]))' "$T/doc.pdf")
if [ "$RC" = 0 ] && [ "$MAGIC" = 1 ] && [ "${BYTES:-0}" -gt 1000 ] && printf '%s' "$L" | grep -q 'pdf='; then
  ok live "PDF written ($BYTES bytes)"
else
  no live "rc=$RC magic=$MAGIC bytes=$BYTES line=$L err=$(head -3 "$T/err.txt" | tr '\n' ' ')"
fi
if command -v pdfinfo >/dev/null 2>&1; then
  PAGES=$(pdfinfo "$T/doc.pdf" 2>/dev/null | sed -n 's/^Pages:[[:space:]]*//p' | head -1)
  [ "${PAGES:-0}" -ge 1 ] 2>/dev/null && ok pages "pdfinfo reads the file (pages=${PAGES})" || no pages "pages=${PAGES:-?}"
else
  sk pages "pdfinfo not installed"
fi
OUT=$(PU_SETTLE=800 bash "$TREE/bin/run.sh" pdf "$BASE/tall" "$T/land.pdf" --paper letter --landscape --margin 10 --no-background 2> "$T/err2.txt"); RC=$?
MAGIC2=0; [ -f "$T/land.pdf" ] && head -c 5 "$T/land.pdf" | grep -q '%PDF-' && MAGIC2=1
if [ "$RC" = 0 ] && [ "$MAGIC2" = 1 ] && printf '%s' "$(printf '%s\n' "$OUT" | grep '^%%CHAIN%%' | tail -1)" | grep -q 'paper=letter landscape=1 background=0 margin_mm=10'; then
  ok options "paper/landscape/margin/background reach the print call"
else
  no options "rc=$RC magic=$MAGIC2 line=$(printf '%s\n' "$OUT" | grep '^%%CHAIN%%' | tail -1)"
fi
# A URL that cannot be opened: Chrome shows its own error page, and a PDF of THAT
# is a file that exists, is valid, and says nothing about the caller's page.
OUT=$(PU_SETTLE=400 bash "$TREE/bin/run.sh" pdf "http://127.0.0.1:9/" "$T/dead.pdf" 2> "$T/err3.txt"); RC=$?
L3=$(printf '%s\n' "$OUT" | grep '^%%CHAIN%%' | tail -1)
if [ "$RC" = 1 ] && [ ! -s "$T/dead.pdf" ] && printf '%s' "$L3" | grep -q 'pdf=0' && printf '%s' "$L3" | grep -q 'code=F-NET'; then
  ok dead-url "an unreachable URL is F-NET, no file, pdf=0"
else
  no dead-url "rc=$RC file=$(stat -c %s "$T/dead.pdf" 2>/dev/null || echo none) line=$L3 err=$(head -2 "$T/err3.txt" | tr '\n' ' ')"
fi

echo "test-pdf: PASS=$NP FAIL=$NF SKIP=$NS"
[ "$NF" -eq 0 ] || exit 1
exit 0
