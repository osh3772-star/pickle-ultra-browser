#!/usr/bin/env bash
# test-heredoc.sh — a comment in a generated script is not a command (na9 42차
# 2026-12-09, ported 2026-12-10)
#
#   bash tests/test-heredoc.sh
#
# bin/run.sh writes its listing script with an unquoted here-document, so bash
# expands its body: `$CSSPATHFN` and `$(jstr …)` are the point, but a backtick
# pair in a JS comment is a command substitution too. Measured on this tree
# 2026-12-10: the MARKJS body carried six comment lines with backticks
# (`truncated=1 refs_cap=300`, `text_len=… text_cut=1`, `type=`/`value_len=`/
# `checked=`/`disabled=`, `href=`, `href_len=`). Every substitution happened to be
# an assignment, so no lane failed; what was lost was the comment text in the JS
# this tree emitted. A comment holding `<` or a path executes something that can
# fail, and under `set -e` that ends the command before its verdict line.
#
# What is locked here:
#   1. syntax of the scanner and of this file;
#   2. tests/heredoc-cases.mjs: the shapes bash reads (plain, '…', "…", \…, <<-),
#      a terminator at EOF, and the defect found where it is (which is also the
#      reason a quoted body is allowed to keep its backticks);
#   3. this tree's shell entry points (bin/*.sh, pickle-bootstrap.sh) carry no
#      backtick inside an expanded body;
#   4. a copy of the real run.sh with one backtick put back is caught by line;
#   5. the suite is registered and README counts it.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-heredoc: node not found" >&2; exit 1; }

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-30s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-30s %s\n' "$1" "$2"; }

# ---- 1. syntax --------------------------------------------------------------
BAD=""
"$NODE" --check "$HERE/heredoc-cases.mjs" >/dev/null 2>&1 || BAD="$BAD heredoc-cases.mjs"
bash -n "$HERE/test-heredoc.sh" 2>/dev/null || BAD="$BAD test-heredoc.sh"
if [ -z "$BAD" ]; then ok syntax "2 files parse"; else no syntax "$BAD"; fi

T="$(mktemp -d "${TMPDIR:-/tmp}/heredoc-XXXXXX")" || exit 1
trap 'rm -rf "$T" 2>/dev/null || true' EXIT

# ---- 2. the scanner and this tree -------------------------------------------
if "$NODE" "$HERE/heredoc-cases.mjs" "$TREE" > "$T/cases.out" 2>&1; then
  PC="$(sed -n 's/^heredoc-cases: \([0-9]*\) PASS \/ \([0-9]*\) FAIL/\1 \2/p' "$T/cases.out" | tail -1)"
  if [ "${PC#* }" = "0" ] && [ "${PC%% *}" -ge 11 ] 2>/dev/null; then
    ok cases "${PC%% *} cases PASS"
  else
    no cases "$(tail -3 "$T/cases.out" | tr '\n' ' ')"
  fi
else
  no cases "$(grep '^FAIL' "$T/cases.out" | head -3 | tr '\n' ' ')"
fi
# The line this suite exists for, named on its own so a failure says which rule
# broke rather than "cases failed".
if grep -q '^PASS  tree:no-backtick-in-expanded-body' "$T/cases.out"; then
  ok no-backtick "$(grep '^PASS  tree:no-backtick-in-expanded-body' "$T/cases.out" | sed 's/.*  //')"
else
  no no-backtick "$(grep -E 'tree:no-backtick|^FAIL' "$T/cases.out" | head -2 | tr '\n' ' ')"
fi

# ---- 3. a defect is caught in a tree, not only in the sample -----------------
# A copy of the real run.sh with one comment put back the way it was: the scanner
# must find exactly that line. Without this, a scanner that answered "clean" to
# everything would pass section 2.
mkdir -p "$T/ab/bin"
cp "$TREE/bin/run.sh" "$T/ab/bin/run.sh"
# The line in MARKJS that said `truncated=1 refs_cap=300` in backticks.
sed -i "s|says so ('truncated=1 refs_cap=300')|says so (\`truncated=1 refs_cap=300\`)|" "$T/ab/bin/run.sh"
if grep -q 'says so (`truncated=1 refs_cap=300`)' "$T/ab/bin/run.sh"; then
  if "$NODE" "$HERE/heredoc-cases.mjs" "$T/ab" > "$T/ab.out" 2>&1; then
    no ab-detects "a tree with the backtick back was called clean"
  else
    AB="$(grep 'tree:no-backtick-in-expanded-body' "$T/ab.out" | head -1)"
    case "$AB" in
      *'1 in bin/run.sh'*) ok ab-detects "one backtick in bin/run.sh is found by line: $(printf '%s' "$AB" | grep -o '[0-9]* in bin/run.sh:[0-9]*' | head -1)" ;;
      *) no ab-detects "$(printf '%s' "$AB" | cut -c1-140)" ;;
    esac
  fi
else
  no ab-detects "could not put the backtick back in the copy (the comment moved)"
fi

# ---- 4. the suite is registered, and README counts it -----------------------
if bash "$TREE/tests/run-tests.sh" --list 2>/dev/null | grep -qx heredoc; then
  ok registered "run-tests --list names heredoc"
else
  no registered "heredoc is not in the suite list"
fi
TOTAL="$(bash "$TREE/tests/run-tests.sh" --list 2>/dev/null | wc -l | tr -d ' ')"
if grep -q "\"suites_total\":$TOTAL" "$TREE/README.md"; then
  ok readme-count "README says suites_total=$TOTAL"
else
  no readme-count "README does not say suites_total=$TOTAL"
fi

printf 'heredoc: PASS=%d FAIL=%d\n' "$NP" "$NF"
[ "$NF" -eq 0 ] || exit 1
exit 0
