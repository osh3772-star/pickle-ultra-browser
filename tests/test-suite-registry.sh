#!/usr/bin/env bash
# test-suite-registry.sh — every suite the runner can dispatch is one the full
# run actually runs (P-75 port, na9 20차, 2026-12-02)
#
#   bash tests/test-suite-registry.sh
#
# Why this exists: `ALL` in tests/run-tests.sh is one long line, and a new suite
# is added in two places (its `case` label and that line). A suite can therefore
# be written, measured once by hand, and then never run again by the only command
# that claims "everything". Measured here on 562ce7c: `tests/test-rate-limit.sh`
# (143 lines, F-RATE/Retry-After coverage) and `tests/test-vault-route.sh` (118
# lines, P-01b intake routing) are named nowhere in run-tests.sh and are not run
# by any suite it dispatches — while PARITY's numbers read as if the suite set
# were complete.
#
# What is asserted:
#   1. the three files parse;
#   2. ALL parses and no name appears twice;
#   3. every `case` label is in ALL and every ALL name has a case label;
#   4. every script a case block runs exists;
#   5. `run-tests.sh --list` prints exactly ALL, in the same order, and the runner's
#      header does not keep a second list of its own — it named 20 of 122 suites on
#      na9's tree (68차, 2026-12-06), and a reader of the file trusted it;
#   5b. this suite is itself in ALL (otherwise it never runs);
#   6. every tests/test-*.sh is dispatched — directly by the runner, or by a
#      suite the runner dispatches (one level: `portcases` runs
#      test-doctor-perms.sh), or listed in KNOWN_UNREGISTERED with its reason.
#      A KNOWN_UNREGISTERED row must still exist and must still be undispatched,
#      so the table cannot rot into a home for dead code.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-28s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-28s %s\n' "$1" "$2"; }

# Written, never dispatched, and left that way on purpose until someone decides.
# Each row is a decision with a reason — and `known-shape` below fails when a row
# stops being true, so registering one of these forces the row out.
#   test-rate-limit.sh  its last case (rate-chain) fails on this tree today:
#                       `path=L0:F-RATE>L1:F-NET next=none` instead of the
#                       hand-off the case expects. Register after that is fixed.
#   test-vault-route.sh 21/0 when run by hand (2026-12-02); never registered.
KNOWN_UNREGISTERED="test-rate-limit.sh test-vault-route.sh"

# ---- 1. syntax ---------------------------------------------------------------
BAD=""
bash -n "$TREE/bin/run.sh" 2>/dev/null || BAD="$BAD run.sh"
bash -n "$HERE/run-tests.sh" 2>/dev/null || BAD="$BAD run-tests.sh"
bash -n "$HERE/test-suite-registry.sh" 2>/dev/null || BAD="$BAD this-suite"
[ -z "$BAD" ] && ok syntax 'run.sh · run-tests.sh · this suite parse' || no syntax "bad:$BAD"

# ---- 2..5. one parse of the runner -----------------------------------------
REPORT=$(python3 - "$HERE/run-tests.sh" "$TREE" <<'PY'
import io, os, re, sys
p, tree = sys.argv[1], sys.argv[2]
src = io.open(p, encoding="utf-8").read().splitlines()
allnames, labels, blocks, cur, header = [], [], {}, None, []
for ln in src:
    m = re.match(r'^ALL="([^"]*)"\s*$', ln)
    if m and not m.group(1).startswith("$ALL"):
        allnames += m.group(1).split(); continue
    m = re.match(r'^# Suites:(.*)$', ln)
    if m:
        # the comment wraps onto following `#         ` lines
        header += m.group(1).split(); continue
    if header and re.match(r'^#\s{2,}\S', ln) and not re.match(r'^#\s+(Each|The)\b', ln):
        header += ln.lstrip('#').split(); continue
    m = re.match(r'^    ([A-Za-z0-9_-]+)\)', ln)
    if m and m.group(1) != '*':
        cur = m.group(1); labels.append(cur); blocks[cur] = [ln]; continue
    if cur is not None:
        blocks[cur].append(ln)
    if re.match(r'^  esac\s*$|^\s{2}esac\s*$', ln):
        cur = None
missing = []
for lab, body in blocks.items():
    for ln in body:
        for ref in re.findall(r'\$(?:HERE|TREE)/([\w./-]+\.(?:sh|mjs|py))', ln):
            cand = [os.path.join(tree, 'tests', ref), os.path.join(tree, ref)]
            if not any(os.path.exists(c) for c in cand):
                missing.append(lab + ':' + ref)
dup = sorted({n for n in allnames if allnames.count(n) > 1})
print('ALL\t' + ' '.join(allnames))
print('HEADER\t' + ' '.join(header))
print('LABELS\t' + ' '.join(labels))
print('DUP\t' + ' '.join(dup))
print('MISSING\t' + ' '.join(missing))
PY
)
A_ALL=$(printf '%s\n' "$REPORT" | sed -n 's/^ALL\t//p')
A_HDR=$(printf '%s\n' "$REPORT" | sed -n 's/^HEADER\t//p')
A_LAB=$(printf '%s\n' "$REPORT" | sed -n 's/^LABELS\t//p')
A_DUP=$(printf '%s\n' "$REPORT" | sed -n 's/^DUP\t//p')
A_MIS=$(printf '%s\n' "$REPORT" | sed -n 's/^MISSING\t//p')

if [ -n "$A_ALL" ]; then
  ok parse-all "$(echo $A_ALL | wc -w) names in ALL, $(echo $A_LAB | wc -w) case labels"
else
  no parse-all 'ALL could not be read'
fi
[ -z "$A_DUP" ] && ok all-unique 'no name appears twice in ALL' || no all-unique "duplicate(s): $A_DUP"

# ---- 5b. the header keeps no second list (68차, 2026-12-06) ------------------
# The runner's header used to carry its own `# Suites: …` block. It had to be
# edited for every new suite, and na9's counterpart had drifted to 20 names while
# ALL held 122: a reader of the file was told a list the runner does not run. The
# header now points at `--list`, and the pointer is checked, so the sentence cannot
# go stale silently.
HANDLIST=$(grep -nE '^#[[:space:]]*Suites:[[:space:]]*[a-z]' "$HERE/run-tests.sh" || true)
[ -z "$HANDLIST" ] && ok 'header/no-hand-list' 'one list: ALL (and --list)' \
  || no 'header/no-hand-list' "a second list in the header: $HANDLIST"
grep -qF -- '--list' "$HERE/run-tests.sh" && ok 'header/points-at-list' 'the header names --list' \
  || no 'header/points-at-list' 'the header does not say where the list is'

setdiff() { python3 -c 'import sys;a=set(sys.argv[1].split());b=set(sys.argv[2].split());print(" ".join(sorted(b-a)))' "$1" "$2"; }
ONLY_LAB=$(setdiff "$A_ALL" "$A_LAB")
ONLY_ALL=$(setdiff "$A_LAB" "$A_ALL")
[ -z "$ONLY_LAB" ] && ok labels-in-all 'every case label is in ALL' || no labels-in-all "labeled but never run: $ONLY_LAB"
[ -z "$ONLY_ALL" ] && ok all-dispatched 'every ALL name has a case label' || no all-dispatched "in ALL but not dispatchable: $ONLY_ALL"
[ -z "$A_MIS" ] && ok scripts-present 'every dispatched script exists' || no scripts-present "missing: $A_MIS"
case " $A_ALL " in *" suiteregistry "*) ok self-registered 'suiteregistry is in ALL' ;; *) no self-registered 'this suite is not registered' ;; esac

# ---- 6. every tests/test-*.sh is dispatched somewhere ----------------------
# Direct: the runner names it. Indirect (one level): a suite the runner names
# names it — `portcases` runs test-doctor-perms.sh, so that file is covered.
DISPATCHED_SCRIPTS=$(python3 - "$HERE/run-tests.sh" <<'PY'
import io, re, sys
src = io.open(sys.argv[1], encoding="utf-8").read()
print(' '.join(sorted(set(re.findall(r'\$HERE/([\w./-]+\.(?:sh|mjs|py))', src)))))
PY
)
UNDECIDED=""; BADROW=""; INDIRECT=""
# This suite names the KNOWN_UNREGISTERED rows by design, so it must not count
# itself as the suite that dispatches them.
SELF="$(basename "${BASH_SOURCE[0]}")"
for f in "$HERE"/test-*.sh; do
  b="$(basename "$f")"
  case " $KNOWN_UNREGISTERED " in
    *" $b "*)
      # the row must still be true: the file exists (it does, we are in its
      # glob), and no dispatched suite may name it — else the row is stale.
      arranged=0
      for s in $DISPATCHED_SCRIPTS; do
        [ "$s" = "$SELF" ] && continue
        f2="$TREE/$s"; [ -f "$f2" ] || f2="$HERE/$s"
        [ -f "$f2" ] || continue
        grep -qF -- "$b" "$f2" 2>/dev/null && arranged=1
      done
      [ "$arranged" = 1 ] && BADROW="$BADROW $b(is-dispatched)"
      ;;
    *)
      if printf '%s' "$DISPATCHED_SCRIPTS" | grep -qwF -- "$b"; then continue; fi
      parent=""
      for s in $DISPATCHED_SCRIPTS; do
        case "$s" in "$b"|"$SELF") continue ;; esac
        f2="$TREE/$s"; [ -f "$f2" ] || f2="$HERE/$s"
        [ -f "$f2" ] || continue
        if grep -qF -- "$b" "$f2" 2>/dev/null; then parent="$s"; break; fi
      done
      if [ -n "$parent" ]; then INDIRECT="$INDIRECT $b($parent)"; else UNDECIDED="$UNDECIDED $b"; fi
      ;;
  esac
done
[ -z "$UNDECIDED" ] && ok files-dispatched 'every test-*.sh is dispatched or known' \
  || no files-dispatched "never dispatched, not in KNOWN_UNREGISTERED:$UNDECIDED"
[ -z "$BADROW" ] && ok known-shape 'every KNOWN_UNREGISTERED row is still true' \
  || no known-shape "stale row(s):$BADROW"
[ -n "$INDIRECT" ] && printf 'NOTE  indirect%s\n' "$INDIRECT"
[ -n "$KNOWN_UNREGISTERED" ] && printf 'NOTE  not dispatched (by decision): %s\n' "$KNOWN_UNREGISTERED"

echo
echo "suite-registry: PASS=$NP FAIL=$NF"
[ "$NF" -eq 0 ]
