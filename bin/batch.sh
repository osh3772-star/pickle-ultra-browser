#!/usr/bin/env bash
# batch driver — run several steps inside ONE process/session.
# Why: every separate call that (re)starts the daemon or touches a new host
# pays the cold start again; a batch keeps the daemon warm across steps.
#
# Usage: batch.sh <steps-file>
#   Steps file, one step per line (blank lines and # comments are skipped):
#     warm                              인자 없음
#     keep | resume | stop              인자 없음
#     read  <url>                       URL 하나 (나머지 옵션은 run.sh 문법)
#     open  <url>                       URL 하나
#     js    <script-file>               파일 하나
#   A step that breaks its own shape is a failed step (RC=1), not a shortened one
#   (P-72): `warm extra`, `js a b`, `read` with no URL.
#   Each step's stdout is passed through, preceded by a header line:
#     %%BATCH-STEP%% <n> <step text>
#   Final line:
#     %%BATCH%% steps=<n> ok=<n> fail=<n> elapsed_s=<s>
#   Exit code: 0 when every step succeeded, 1 otherwise (all steps still run).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/pu-config.sh"
# (P-108, na9 25차, ported 2026-12-04) `--help` used to be read as the steps-file
# name and answered "steps file not found" (exit 1) — a failure sentence to a
# caller who asked a correct question. An explicit help request is this file's own
# header, on stdout, exit 0; the header is cut at `set -uo pipefail`, not at a
# fixed line, so it cannot go stale as the header grows (P-106). Every other
# argument still goes through the contract below unchanged.
case "${1:-}" in
  -h|--help|help)
    sed -n '2,/^set -uo pipefail/{/^set -uo pipefail/d;p}' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0 ;;
esac
# P-74 (na9 20차, 2026-12-02): the steps file is a required positional — a missing
# one is an argument error (2) with one sentence, not the shell's `line: 1:
# usage: …` and exit 1 (which this tree's page failures use).
if [ -z "${1:-}" ]; then
  echo "batch.sh: steps-file 누락 (usage: batch.sh <steps-file>)" >&2
  exit 2
fi
STEPS=$1
[ -f "$STEPS" ] || { echo "batch.sh: steps file not found: $STEPS" >&2; exit 1; }

START=$(date +%s.%N)
N=0; OK=0; FAIL=0
while IFS= read -r line || [ -n "$line" ]; do
  # trim leading/trailing whitespace
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [ -z "$line" ] && continue
  case "$line" in \#*) continue ;; esac
  N=$((N+1))
  echo "%%BATCH-STEP%% $N $line"
  # word-split the step line intentionally (URLs/paths must not contain spaces)
  set -- $line
  cmd="${1:-}"; shift || true
  RC=0
  # The step's own grammar (P-72 port, na9 19차 2026-12-02): a session step takes
  # nothing, `js` one file, `read`/`open` a URL. Before this guard `warm extra`
  # ran, `js a b` dropped `b`, and `read` with no URL failed a step later with
  # run.sh's usage text under a header that said nothing about the shape.
  case "$cmd" in
    read|open)
      if [ $# -lt 1 ]; then
        echo "batch.sh: step $N: $cmd 단계는 URL 하나가 필요하다" >&2; RC=1
      else
        "$HERE/run.sh" "$cmd" "$@" || RC=$?
      fi ;;
    js)
      if [ $# -ne 1 ]; then
        echo "batch.sh: step $N: js 단계는 스크립트 파일 하나만 받는다 (받은 인자 $#)" >&2; RC=1
      else
        "$HERE/run.sh" -f "$1" || RC=$?
      fi ;;
    warm|keep|resume|stop)
      if [ $# -ne 0 ]; then
        echo "batch.sh: step $N: $cmd 단계는 인자를 받지 않는다 (받은 인자 $#: $*)" >&2; RC=1
      else
        "$HERE/run.sh" "$cmd" || RC=$?
      fi ;;
    *) echo "batch.sh: unknown step: $cmd" >&2; RC=1 ;;
  esac
  if [ $RC -eq 0 ]; then OK=$((OK+1)); else FAIL=$((FAIL+1)); fi
done < "$STEPS"
ELAPSED=$(awk -v s="$START" -v e="$(date +%s.%N)" 'BEGIN{printf "%.1f", e-s}')
echo "%%BATCH%% steps=$N ok=$OK fail=$FAIL elapsed_s=$ELAPSED"
[ $FAIL -eq 0 ]
