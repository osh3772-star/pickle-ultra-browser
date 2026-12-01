#!/usr/bin/env bash
# test-open-diff.sh — `open --diff`: the change since the last listing (P-63, 2026-12-01)
#
#   bash tests/test-open-diff.sh
#
# No browser. The comparing rule runs in tests/snap-diff-cases.mjs; this file
# locks what the command does around it:
#   1. syntax of the rule module, the daemon, the generated script's shell and
#      the cases;
#   2. the rule (cases) — run here so one suite carries both;
#   3. the argument refusals, BEFORE a browser or a state directory exists:
#      `--diff` without `--no-nav`, `--diff` on `read`, and `--diff=<value>`;
#   4. the wiring against a stand-in daemon: the generated script asks for
#      `diff: true` and does NOT ask for the element listing, and the verdict
#      line carries the module's fields for each body shape (a diff, a
#      no-baseline tree, another document's tree, a body with no summary at all);
#   5. the sentence goes to stderr only where a reader could misread the body;
#   6. a plain `open` keeps its line and its listing (the flag changes nothing
#      when it is not given);
#   7. snaptrim passes a diff body through byte for byte (the +/~/− markers and
#      the indentation are the body);
#   8. the suite is registered in tests/run-tests.sh.
#
# The live half (a real page, a click, the diff of what it changed) belongs to a
# round that has Chrome: tests/test-open-diff-live.sh.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-open-diff: node not found" >&2; exit 1; }
# run.sh looks for node on PATH itself; fake-daemon and the rule module do too.
PATH="$(dirname "$NODE"):$PATH"; export PATH
# A small host (RLIMIT_NPROC 256) aborts node on its own (rc=134 "Aborted") when a
# suite starts a dozen clients back to back — measured 2026-12-01 in this very
# suite when it ran after another one, and fixed the same way test-state-check
# and test-dialog-policy do it: one thread pool, one V8 worker.
export NODE_OPTIONS="${NODE_OPTIONS:---v8-pool-size=0}" UV_THREADPOOL_SIZE="${UV_THREADPOOL_SIZE:-1}"

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-26s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-26s %s\n' "$1" "$2"; }
T="$(mktemp -d "${TMPDIR:-/tmp}/odiff-XXXXXX")" || exit 1
PIDS=()
cleanup() { for p in "${PIDS[@]:-}"; do kill "$p" 2>/dev/null || true; done; sleep 0.2; rm -rf "$T" 2>/dev/null || true; }
trap cleanup EXIT

# ---- 1. syntax ---------------------------------------------------------------
BAD=""
"$NODE" --check "$TREE/bin/snap-diff.mjs" >/dev/null 2>&1 || BAD="$BAD snap-diff.mjs"
"$NODE" --check "$TREE/bin/cdp-daemon.mjs" >/dev/null 2>&1 || BAD="$BAD cdp-daemon.mjs"
"$NODE" --check "$HERE/snap-diff-cases.mjs" >/dev/null 2>&1 || BAD="$BAD snap-diff-cases.mjs"
"$NODE" --check "$HERE/fake-daemon.mjs" >/dev/null 2>&1 || BAD="$BAD fake-daemon.mjs"
bash -n "$TREE/bin/run.sh" 2>/dev/null || BAD="$BAD run.sh"
[ -z "$BAD" ] && ok syntax "all five parse" || no syntax "bad:$BAD"

# ---- 2. the rule -------------------------------------------------------------
CASE="$("$NODE" "$HERE/snap-diff-cases.mjs" "$TREE" 2>&1)"
if printf '%s' "$CASE" | tail -1 | grep -q '^[0-9]* PASS / 0 FAIL$'; then
  ok rule "$(printf '%s' "$CASE" | tail -1)"
else
  no rule "$(printf '%s' "$CASE" | grep FAIL | head -3 | tr '\n' ' ')"
fi

# ---- 3. the refusals (no daemon, no browser) --------------------------------
S="$T/state"; mkdir -p "$S"
refuse() { # $1 = name, $2 = expected stderr word, rest = args
  local name="$1" word="$2"; shift 2
  local out err rc=0
  out=$(PICKLE_ULTRA_STATE_DIR="$S" bash "$TREE/bin/run.sh" "$@" 2> "$T/err.txt"); rc=$?
  err=$(cat "$T/err.txt" 2>/dev/null || true)
  if [ "$rc" = 2 ] && printf '%s' "$err" | grep -q -- "$word" && ! printf '%s' "$out" | grep -q '%%CHAIN%%'; then
    ok "$name" "rc=2, sentence, no verdict line"
  else
    no "$name" "rc=$rc err=$(printf '%s' "$err" | head -1)"
  fi
}
refuse diff-needs-nonav 'no-nav' open --diff http://example.test/
refuse diff-not-on-read 'read' read --diff --no-nav http://example.test/
refuse diff-takes-no-value '값을 받지' open --diff=1 --no-nav http://example.test/
[ ! -e "$S/cdp-daemon.sock" ] && ok refuse-no-daemon "no socket was opened" || no refuse-no-daemon "a daemon socket exists"

# ---- 4. the wiring against a stand-in daemon --------------------------------
# A diff body, exactly the shape bin/snap-diff.mjs renders for the daemon.
cat > "$T/body-diff.txt" <<'BODY'
title: Shop
url: http://example.test/item/9
snapshot-diff: +2 -1 ~0
~   heading "Cart" [ref=3]
+   button "Saved" [ref=12 disabled]
-   link "Add" [ref=7]
BODY
cat > "$T/body-none.txt" <<'BODY'
title: Shop
url: http://example.test/item/9
snapshot-diff: no baseline yet — full tree below
  heading "Cart"
  button "Buy"
BODY
cat > "$T/body-doc.txt" <<'BODY'
title: Other
url: http://example.test/other
snapshot-diff: different document — full tree below (baseline was 8f3a19c2)
  heading "Other"
BODY
cat > "$T/body-plain.txt" <<'BODY'
title: Shop
url: http://example.test/item/9
  heading "Cart"
  button "Buy"
BODY

S2="$T/state2"; mkdir -p "$S2"; touch "$S2/keep"     # no idle watchdog in a test
cp "$T/body-diff.txt" "$T/body-now.txt"
"$NODE" "$HERE/fake-daemon.mjs" --sock "$S2/cdp-daemon.sock" --mode ok \
  --out "$T/body-now.txt" --save-script "$T/script.js" > "$T/fd.log" 2>&1 &
FD=$!; PIDS+=("$FD")
for _ in $(seq 1 50); do [ -S "$S2/cdp-daemon.sock" ] && break; sleep 0.1; done
[ -S "$S2/cdp-daemon.sock" ] && ok stand-in "fake daemon listening" || no stand-in "no socket"

run_open() { # $1 = body file, rest = open args ; sets OUT/RR/ERR
  cp "$1" "$T/body-now.txt"
  RR=0
  OUT=$(PICKLE_ULTRA_STATE_DIR="$S2" bash "$TREE/bin/run.sh" "${@:2}" 2> "$T/err.txt") || RR=$?
  ERR=$(cat "$T/err.txt" 2>/dev/null || true)
}
CHAIN_OF() { printf '%s' "$OUT" | grep -m1 '^%%CHAIN%%' || true; }

run_open "$T/body-diff.txt" open --diff --no-nav http://example.test/item/9
LINE=$(CHAIN_OF)
case "$LINE" in
  *'diff=1 baseline=1 added=2 removed=1 changed=0'*) ok line-diff "diff=1 baseline=1 added=2 removed=1 changed=0" ;;
  *) no line-diff "$LINE" ;;
esac
printf '%s' "$OUT" | grep -q '^+   button "Saved" \[ref=12 disabled\]$' \
  && ok body-keeps-markers 'the + line is printed as it came' || no body-keeps-markers "body lost its markers"
printf '%s' "$OUT" | grep -q '^%%MARK%%' && no body-no-marks "a listing was printed" || ok body-no-marks 'no %%MARK%% lines'
printf '%s' "$OUT" | grep -q '^%%REFS%%' && no body-no-refs "a refs line was printed" || ok body-no-refs 'no %%REFS%% line'
grep -q 'diff: true' "$T/script.js" 2>/dev/null && ok script-asks-diff 'the script asks for diff: true' || no script-asks-diff "$(grep -c 'snapshot' "$T/script.js" 2>/dev/null)"
grep -q 'p.elements(' "$T/script.js" 2>/dev/null && no script-no-elements 'the listing was still walked' || ok script-no-elements 'no elements() walk'
printf '%s' "$ERR" | grep -qF -- '내지 않는다' && ok err-says-no-list 'stderr says no listing' || no err-says-no-list "$(printf '%s' "$ERR" | head -1)"
printf '%s' "$ERR" | grep -q '이전 목록이 없다\|문서가 바뀌었다\|찾지 못했다' && no err-quiet "a note that does not apply" || ok err-quiet 'no note for an ordinary diff'

# Second call on the same stand-in: the body is the baseline's successor. What
# the line says must follow the body, not a memory of the first call.
run_open "$T/body-none.txt" open --diff --no-nav http://example.test/item/9
case "$(CHAIN_OF)" in
  *'diff=1 baseline=0'*) ok line-no-baseline 'baseline=0' ;;
  *) no line-no-baseline "$(CHAIN_OF)" ;;
esac
case "$(CHAIN_OF)" in
  *'doc_changed=1'*) no line-no-baseline-clean 'doc_changed on a no-baseline body' ;;
  *) ok line-no-baseline-clean 'no doc_changed' ;;
esac
printf '%s' "$ERR" | grep -q '이전 목록이 없다' && ok note-no-baseline 'stderr explains the full tree' || no note-no-baseline "$(printf '%s' "$ERR" | head -1)"

run_open "$T/body-doc.txt" open --diff --no-nav http://example.test/item/9
case "$(CHAIN_OF)" in
  *'diff=1 baseline=0 doc_changed=1'*) ok line-doc-changed 'baseline=0 doc_changed=1' ;;
  *) no line-doc-changed "$(CHAIN_OF)" ;;
esac
printf '%s' "$ERR" | grep -q '문서가 바뀌었다' && ok note-doc-changed 'stderr says the document changed' || no note-doc-changed "$(printf '%s' "$ERR" | head -1)"

run_open "$T/body-plain.txt" open --diff --no-nav http://example.test/item/9
case "$(CHAIN_OF)" in
  *'diff=1 diff_missing=1'*) ok line-missing 'diff_missing=1' ;;
  *) no line-missing "$(CHAIN_OF)" ;;
esac
printf '%s' "$ERR" | grep -q 'snapshot-diff 줄이 없다' && ok note-missing 'stderr names the reason' || no note-missing "$(printf '%s' "$ERR" | head -1)"

# ---- 5. without --diff nothing changes --------------------------------------
run_open "$T/body-plain.txt" open --no-nav http://example.test/item/9
case "$(CHAIN_OF)" in
  *'diff='*) no plain-no-diff-field "a diff field appeared without --diff" ;;
  *) ok plain-no-diff-field 'no diff= field' ;;
esac
grep -q 'p.elements(' "$T/script.js" 2>/dev/null && ok plain-lists 'a plain open still walks the listing' || no plain-lists 'the listing vanished'
# The marks themselves are the script's own output (a stand-in daemon replaces
# the body), so the proof that a plain open lists is the mark prefix in the
# generated script: only the --diff call builds none.
grep -qF "'%%MARK%% ref=" "$T/script.js" 2>/dev/null && ok plain-marks 'the mark prefix is in the script' || no plain-marks 'no mark prefix in the script'

kill "$FD" 2>/dev/null; wait "$FD" 2>/dev/null; PIDS=()

# ---- 6. snaptrim passes a diff body through ---------------------------------
cp "$T/body-diff.txt" "$T/trim-in.txt"
python3 "$TREE/bin/snaptrim.py" trim < "$T/trim-in.txt" > "$T/trim-out.txt" 2>/dev/null
if cmp -s "$T/trim-in.txt" "$T/trim-out.txt"; then
  ok trim-passthrough 'trim leaves the diff body byte for byte'
else
  no trim-passthrough "trim changed the body: $(diff "$T/trim-in.txt" "$T/trim-out.txt" 2>/dev/null | head -4 | tr '\n' ' ')"
fi

# ---- 7. the suite is registered --------------------------------------------
# The suite list is one literal (this tree's run-tests.sh), so the name has to be
# in the ALL= line itself and in the dispatch.
if grep -q 'opendiff' "$HERE/run-tests.sh"; then
  N_ALL=$(grep -E '^ALL=' "$HERE/run-tests.sh" | grep -c 'opendiff' || true)
  N_DIS=$(grep -cE '^    opendiff\)  *out=' "$HERE/run-tests.sh" || true)
  [ "${N_ALL:-0}" -ge 1 ] && [ "${N_DIS:-0}" -ge 1 ] && ok registered "ALL=$N_ALL dispatch=$N_DIS" \
    || no registered "ALL=$N_ALL dispatch=$N_DIS"
else
  no registered 'not in tests/run-tests.sh'
fi

echo "open-diff: $NP PASS / $NF FAIL"
# This tree's runner reads a `<name>: PASS=n FAIL=n` line.
echo "opendiff: PASS=$NP FAIL=$NF"
[ "$NF" -eq 0 ]
