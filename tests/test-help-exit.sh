#!/usr/bin/env bash
# test-help-exit.sh — an explicit `--help` is a question that succeeded (P-108, na9 25차)
#
#   bash tests/test-help-exit.sh
#
# The defect this locks (measured on THIS tree, 2026-12-04, before the port):
#
#   bin/batch.sh --help   → "steps file not found: --help"  rc=1   (help read as a file name)
#   bin/chain.sh --help   → "인자가 모자란다"                  rc=2   (help read as a missing mode)
#   bin/fetch.sh --help   → "알 수 없는 옵션 --help"            rc=2   (help read as a scraped URL)
#   bin/vault-perms.sh --help → usage on stderr, rc=2
#   bin/doctor.sh --help  → usage on stderr, rc=2
#   bin/idle-stop.sh --help → the watchdog STARTED and slept (still running at 60 s)
#   bin/selftest.sh --help → rc=0, but `sed -n '2,25p'` — a fixed range: it showed the
#                            code below the header and, once the header grew, stopped
#                            before its last lines (P-106's shape: a help text that
#                            goes stale without anyone editing it)
#
# A caller that checks `cmd --help && use-it` read every one of those as "this command
# is broken". What is locked here:
#   1. every shell entry point answers `--help` on stdout with exit 0;
#   2. what it prints is the file's WHOLE header — compared with the header read
#      independently here, so a fixed line range and a truncated header both fail
#      (P-106);
#   3. nothing goes to stderr on that path, and `-h` is the same answer;
#   4. a missing argument / an unknown option still exits 2 (the help path did not
#      eat the argument contract), and a missing steps file is still 1;
#   5. `run.sh --help` states the exit codes it can return (P-112's useful half: the
#      status is the one answer a caller reads without parsing, and no document in
#      this tree held it);
#   6. the suite is registered in the runner.
#
# No browser, no daemon, no network: every case stops at argument parsing.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
T="${PICKLE_ULTRA_TEST_TMP:-/tmp}/puhelp-$$"
rm -rf "$T"; mkdir -p "$T/home" "$T/state" || exit 1
trap 'rm -rf "$T"' EXIT

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-30s %s\n' "$1" "${2:-}"; }
no() { NF=$((NF+1)); printf 'FAIL  %-30s %s\n' "$1" "${2:-}"; }
is() { if [ "$2" = "$3" ]; then ok "$1" "$3"; else no "$1" "got '$3' want '$2'"; fi; }

# run <cmd…> → OUT, ERR, RC (its own state dir, nothing inherited from the tree)
run() {
  OUT="$(cd "$TREE" && HOME="$T/home" PICKLE_ULTRA_STATE_DIR="$T/state" TMPDIR="$T" \
        timeout 20 "$@" 2>"$T/err.txt")"; RC=$?
  ERR="$(cat "$T/err.txt" 2>/dev/null || true)"
}

# HDR FILE — the comment block the file opens with, uncommented, one line per line.
# Read here independently of the script's own `sed` range: that is the whole point
# (a range that stops early, or late, disagrees with this). `# shellcheck` is a
# linter directive, not help text, so it is the one comment line left out.
HDR() {
  local f="$1" n=0 ln
  while IFS= read -r ln; do
    n=$((n+1))
    if [ "$n" -eq 1 ]; then
      case "$ln" in '#!'*) continue ;; esac
    fi
    case "$ln" in
      '# shellcheck'*) continue ;;
      '#') printf '\n' ;;
      '#'*) printf '%s\n' "${ln#\#}" | sed 's/^ //' ;;
      *) break ;;
    esac
  done < "$f"
}

# ---- 1–3. every entry point: rc, the whole header, quiet stderr, -h is the same --
# run.sh is not in this list on purpose: its help is the USAGE heredoc it prints
# (the manual a caller reads), not the comment header, and it is asserted in §5.
ENTRIES="batch chain fetch selftest vault-perms doctor idle-stop"
for e in $ENTRIES; do
  F="$TREE/bin/$e.sh"
  if [ ! -f "$F" ]; then no "exists-$e" "bin/$e.sh is missing"; continue; fi
  WANT="$(HDR "$F")"
  NL="$(printf '%s\n' "$WANT" | wc -l | tr -d ' ')"
  run bash "bin/$e.sh" --help
  if [ "$RC" = 0 ]; then ok "rc-$e" "--help rc=0"; else no "rc-$e" "--help rc=$RC ($(printf '%s' "$ERR" | head -1))"; fi
  if [ "$OUT" = "$WANT" ]; then ok "header-$e" "all $NL header lines, byte for byte"
  else
    printf '%s\n' "$OUT" > "$T/got"
    no "header-$e" "first difference: $(printf '%s\n' "$WANT" | diff - "$T/got" 2>/dev/null | sed -n 1p)"
  fi
  if [ -z "$ERR" ]; then ok "quiet-$e" "nothing on stderr"; else no "quiet-$e" "$(printf '%s' "$ERR" | head -1)"; fi
  run bash "bin/$e.sh" -h
  if [ "$RC" = 0 ] && [ "$OUT" = "$WANT" ]; then ok "short-$e" "-h is the same answer"
  else no "short-$e" "-h rc=$RC, $(printf '%s\n' "$OUT" | wc -l | tr -d ' ') lines"; fi
done

# the defect in its own words: the help path must not be answered as a file or an option
run bash bin/batch.sh --help
case "$OUT$ERR" in
  *'steps file not found'*) no 'batch/not-a-filename' 'help still read as a steps file' ;;
  *) ok 'batch/not-a-filename' 'not answered as a missing file' ;;
esac
run bash bin/chain.sh --help
case "$ERR" in
  *'인자가 모자란다'*|*'알 수 없는 옵션'*) no 'chain/not-a-usage-error' 'help still answered as an argument error' ;;
  *) ok 'chain/not-a-usage-error' 'not answered as an argument error' ;;
esac

# a header that grows cannot make the answer stale (P-106): the printed text ends
# where the header ends, not where a line number said
case "$(HDR "$TREE/bin/selftest.sh" | tail -1)" in
  *'SKIPped'*|*'mode=l0-only'*) ok 'selftest/whole-header' 'the SKIP paragraph is in it' ;;
  *) no 'selftest/whole-header' "tail: $(HDR "$TREE/bin/selftest.sh" | tail -1)" ;;
esac
run bash bin/selftest.sh --help
case "$OUT" in
  *'set -uo pipefail'*|*'HERE='*) no 'selftest/no-code' 'the help text walked into the code' ;;
  *) ok 'selftest/no-code' 'header only, no code lines' ;;
esac

# ---- 4. the argument contract is still the argument contract -------------------
run bash bin/batch.sh
is 'arg/batch-no-file' 2 "$RC"
run bash bin/batch.sh "$T/no-such-steps.txt"
is 'arg/batch-missing-file' 1 "$RC"
run bash bin/chain.sh read
is 'arg/chain-no-url' 2 "$RC"
run bash bin/fetch.sh
is 'arg/fetch-no-url' 2 "$RC"
run bash bin/vault-perms.sh
is 'arg/vault-no-mode' 2 "$RC"
run bash bin/doctor.sh --nope
is 'arg/doctor-unknown' 2 "$RC"
run bash bin/selftest.sh --nope
is 'arg/selftest-unknown' 2 "$RC"
run bash bin/run.sh --nope
is 'arg/run-unknown' 2 "$RC"
run bash bin/run.sh open --depth
case "$ERR" in
  *'--depth'*) ok 'arg/run-value-missing' 'names --depth' ;;
  *) no 'arg/run-value-missing' "err=$(printf '%s' "$ERR" | head -1)" ;;
esac

# ---- 5. the exit status is documented where a caller looks (P-112, useful half) --
run bash bin/run.sh --help
is 'rc-run' 0 "$RC"
if [ -z "$ERR" ]; then ok 'quiet-run' 'nothing on stderr'; else no 'quiet-run' "$(printf '%s' "$ERR" | head -1)"; fi
run bash bin/run.sh -h
[ "$RC" = 0 ] && ok 'short-run' '-h rc=0' || no 'short-run' "-h rc=$RC"
run bash bin/run.sh --help
case "$OUT" in
  *'종료 코드: 0 정상'*) ok 'run/exit-0-named' '0 정상' ;;
  *) no 'run/exit-0-named' 'no exit-code sentence in run.sh --help' ;;
esac
case "$OUT" in
  *'1 실행했지만 실패'*'2 사용 오류'*) ok 'run/exit-1-2-named' '1 failed / 2 usage' ;;
  *) no 'run/exit-1-2-named' 'one of the codes is not named' ;;
esac
case "$OUT" in
  *'chain.sh'*) ok 'run/handout-owner' 'says 3/4/5 belong to chain.sh' ;;
  *) no 'run/handout-owner' 'does not say where the handout codes live' ;;
esac
# and it is true here: run.sh never returns 3/4/5, chain.sh does
if grep -qE '(^|[;&|[:space:]])exit[[:space:]]+[345]([[:space:]]|;|$)' "$TREE/bin/run.sh"; then
  no 'run/no-handout-codes' 'run.sh does exit 3/4/5 — the sentence would be wrong'
else ok 'run/no-handout-codes' 'run.sh has no exit 3/4/5'; fi
MISS=""
for c in 3 4 5; do grep -qE "(^|[;&|[:space:]])exit[[:space:]]+$c([[:space:]]|;|$)" "$TREE/bin/chain.sh" || MISS="$MISS $c"; done
if [ -z "$MISS" ]; then ok 'chain/handout-codes' 'chain.sh emits 3, 4 and 5'; else no 'chain/handout-codes' "missing:$MISS"; fi
# chain.sh's own header says the same set a caller reads there
case "$(HDR "$TREE/bin/chain.sh")" in
  *'종료코드: 0 ok'*) ok 'chain/header-codes' 'the header names its exit codes' ;;
  *) no 'chain/header-codes' 'no exit codes in chain.sh header' ;;
esac

# ---- 5b. a word after --help answers about that command (P-110/P-113) ---------
run bash bin/run.sh --help commands
is 'routes/list-rc' 0 "$RC"
NAMES="$(printf '%s\n' "$OUT")"
NLN="$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"
if [ "$NLN" -ge 10 ]; then ok 'routes/list-length' "$NLN commands"; else no 'routes/list-length' "$NLN lines"; fi
for want in open read click type check scroll shot pdf extract batch doctor; do
  case "$(printf '%s\n' "$NAMES" | tr '\n' ' ')" in
    *" $want "*|*" $want "*|"$want "*) ok "routes/list-has-$want" 'named' ;;
    *) no "routes/list-has-$want" "missing from --help commands" ;;
  esac
done
# the list and the sections come from ONE rule: every name it prints has a section
MISS=""
while IFS= read -r n; do
  [ -n "$n" ] || continue
  run bash bin/run.sh --help "$n"
  [ "$RC" = 0 ] && [ -n "$OUT" ] || MISS="$MISS $n"
done <<< "$NAMES"
if [ -z "$MISS" ]; then ok 'routes/every-name-resolves' 'each printed name answers its own section'
else no 'routes/every-name-resolves' "no section for:$MISS"; fi

run bash bin/run.sh --help open
is 'routes/open-rc' 0 "$RC"
case "$OUT" in
  *'--diff'*) ok 'routes/open-has-its-flags' 'the open-only flags are in it' ;;
  *) no 'routes/open-has-its-flags' 'flags missing' ;;
esac
case "$OUT" in
  *'batch <steps.txt>'*) no 'routes/open-is-one-command' 'other commands leaked in' ;;
  *) ok 'routes/open-is-one-command' 'one command only' ;;
esac
run bash bin/run.sh --help batch
is 'routes/batch-one-line' 1 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"
run bash bin/run.sh --help 'status'
case "$OUT" in
  *'status | warm | stop'*) ok 'routes/status-section' 'the combined line is one section' ;;
  *) no 'routes/status-section' "$(printf '%s' "$OUT" | head -1)" ;;
esac
run bash bin/run.sh --help -f
is 'routes/dash-f' 0 "$RC"
run bash bin/run.sh --help nosuch
is 'routes/unknown-rc' 2 "$RC"
is 'routes/unknown-quiet-stdout' '' "$OUT"
case "$ERR" in
  *'그런 명령이 없다'*'nosuch'*) ok 'routes/unknown-named' 'the word is named' ;;
  *) no 'routes/unknown-named' "$(printf '%s' "$ERR" | head -1)" ;;
esac
case "$ERR" in
  *'명령 목록'*) ok 'routes/unknown-lists' 'and the list follows' ;;
  *) no 'routes/unknown-lists' 'no list' ;;
esac
run bash bin/run.sh --help open read
is 'routes/two-words' 2 "$RC"


RT="$TREE/tests/run-tests.sh"
if bash -n "$RT" 2>/dev/null; then ok 'runner/parses' 'bash -n'; else no 'runner/parses' 'syntax error'; fi
grep -q 'helpexit' "$RT" && ok 'runner/registered' 'helpexit' || no 'runner/registered' 'not in ALL'
grep -q 'helpexit)[[:space:]]*out=' "$RT" && ok 'runner/dispatched' 'case label' || no 'runner/dispatched' 'no case label'
for f in "$TREE/tests/drain.sh" "$RT"; do
  if bash -n "$f" 2>/dev/null; then ok "parses/$(basename "$f")" 'bash -n'; else no "parses/$(basename "$f")" 'syntax error'; fi
done

echo
echo "test-help-exit: $NP PASS / $NF FAIL"
printf 'helpexit: PASS=%d FAIL=%d\n' "$NP" "$NF"
[ "$NF" -eq 0 ]
