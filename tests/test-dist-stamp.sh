#!/usr/bin/env bash
# test-dist-stamp.sh — a bundle in dist/ is fresh when every file it was BUILT
# from is unchanged, and doctor's claim is the same list (na9 28차 P-131/P-133/
# P-135, ported 2026-12-05)
#
#   bash tests/test-dist-stamp.sh
#
# The defect this locks (measured on THIS tree, 2026-12-05, before the port):
#
#   * doctor compared ONE entry file per bundle, by mtime, for three of the six
#     bundles — `vault-sheet.mjs`, `vault-form.mjs` and `intake-all.mjs` were in
#     neither list — while its verdict line said "6 bundles present and newer
#     than their sources". A stale `dist/vault-sheet.mjs` read as PASS.
#   * a bundle is not one file: `dist/vault-intake.mjs` is the four tools plus
#     lib.mjs and `dist/cdp-daemon.mjs` the modules it imports. Changing one of
#     the others left the old code in the bundle and the check green.
#   * mtime cannot answer for a committed dist/: a checkout or a tar sets both
#     times, and a source restored from an older copy looks fresh.
#   * a file in dist/ that no build wrote (a copy of an old bundle, a `.bak`) was
#     printed by the build as its own output, chmod'ed 0755, and was outside every
#     check.
#
# What is asserted:
#   1. the table `pu_dist_pairs` and the bundles `bin/build-dist.mjs` writes are
#      the same six — neither can gain a program the other does not name;
#   2. this tree's committed stamp is `# pu-dist-stamp 1`, names every table
#      bundle, points only at files that exist, and says every bundle is fresh
#      (so a source edited without a rebuild fails HERE);
#   3. the rule itself, on a small tree built for the purpose: changed → stale
#      with the file named, deleted → missing, an untouched bundle → fresh, a
#      bundle with no stamp row → named rather than assumed fresh;
#   4. no stamp → `#mode entry` and the answer says only the entry files were
#      checked; a stamp in another format → `#mode badstamp` and nothing fresh;
#   5. a file in dist/ the table does not name is named by `pu_dist_extra` (the
#      stamp itself is not);
#   6. doctor reads that rule instead of a hand-copied pair list, and its count
#      comes from the table;
#   7. the suite is registered in the runner.
#
# No browser, no network, no esbuild: the stamp and the rule are files and shell.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
T="${PICKLE_ULTRA_TEST_TMP:-/tmp}/pudist-$$"
rm -rf "$T"; mkdir -p "$T" || exit 1
trap 'rm -rf "$T"' EXIT

NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-34s %s\n' "$1" "${2:-}"; }
no() { NF=$((NF+1)); printf 'FAIL  %-34s %s\n' "$1" "${2:-}"; }
is() { if [ "$2" = "$3" ]; then ok "$1" "$3"; else no "$1" "got '$3' want '$2'"; fi; }

# ---- 1. one table, and the build writes what it names -------------------------
# The build names its six programs in three shapes (one dispatcher, a [src,out]
# list, a [daemon, client] loop), so the check is: every bundle the table names is
# named by the builder, and — below — the stamp the builder writes names exactly
# the table's bundles.
TABLE="$(pu_dist_pairs | cut -d: -f1 | sort -u)"
MISSB=""
for b in $TABLE; do
  grep -qF "$b" "$TREE/bin/build-dist.mjs" || MISSB="$MISSB $b"
done
if [ -z "$MISSB" ]; then ok 'table/build-agree' "the builder names every table bundle"
else no 'table/build-agree' "not in build-dist.mjs:$MISSB"; fi
N="$(printf '%s\n' "$TABLE" | wc -l | tr -d ' ')"
is 'table/count' 6 "$N"
MISS=""
for pair in $(pu_dist_pairs); do
  src="${pair#*:}"
  [ -f "$TREE/$src" ] || MISS="$MISS $src"
done
if [ -z "$MISS" ]; then ok 'table/sources-exist' 'every source the table names is in the tree'
else no 'table/sources-exist' "missing:$MISS"; fi

# ---- 2. this tree's stamp, and the claim it supports --------------------------
STAMP="$(pu_dist_stamp "$TREE")"
is 'stamp/path' "$TREE/dist/.sources.tsv" "$STAMP"
if [ -f "$STAMP" ]; then
  HEADL="$(head -1 "$STAMP")"
  is 'stamp/header' '# pu-dist-stamp 1' "$HEADL"
  ROWB="$(tail -n +2 "$STAMP" | cut -f1 | sort -u)"
  MISSB=""
  for b in $TABLE; do
    case "$ROWB" in *"$b"*) ;; *) MISSB="$MISSB $b" ;; esac
  done
  if [ -z "$MISSB" ]; then ok 'stamp/every-bundle' "every table bundle has a row"
  else no 'stamp/every-bundle' "no row for:$MISSB"; fi
  EXTRA_B="$(comm -13 <(printf '%s\n' "$TABLE") <(printf '%s\n' "$ROWB") | tr '\n' ' ')"
  if [ -z "$EXTRA_B" ]; then ok 'stamp/no-extra-bundle' 'the stamp names no bundle the table does not'
  else no 'stamp/no-extra-bundle' "only in stamp:$EXTRA_B"; fi
  MISSP=""
  while IFS=$'\t' read -r b p s; do
    case "$b" in ''|'#'*) continue ;; esac
    [ -f "$TREE/$p" ] || MISSP="$MISSP $p"
    case "$s" in *[!0-9a-f]*|'') MISSP="$MISSP bad-sha:$p" ;; esac
  done < "$STAMP"
  if [ -z "$MISSP" ]; then ok 'stamp/files-and-sha' 'every row names a file that exists, with a sha256'
  else no 'stamp/files-and-sha' "bad:$MISSP"; fi
  DS="$(pu_dist_stale "$TREE")"      # once: piping a printf into head closes it early
  MODE="$(printf '%s\n' "$DS" | sed -n '1s/^#mode.//p')"
  STALEN="$(printf '%s\n' "$DS" | sed -n '2,$p')"
  is 'stamp/mode' 'stamp' "$MODE"
  if [ -z "$STALEN" ]; then ok 'stamp/tree-is-fresh' 'no bundle is stale (a source edited without a rebuild fails here)'
  else no 'stamp/tree-is-fresh' "$(printf '%s' "$STALEN" | tr '\n' ';')"; fi
else
  no 'stamp/header' "no $STAMP — rebuild: node bin/build-dist.mjs"
  no 'stamp/tree-is-fresh' 'no stamp'; no 'stamp/every-bundle' 'no stamp'; no 'stamp/files-and-sha' 'no stamp'; no 'stamp/mode' 'no stamp'
fi

# ---- 3. the rule, on a small tree ---------------------------------------------
SMALL="$T/tree"; mkdir -p "$SMALL/dist" "$SMALL/src"
printf 'a\n' > "$SMALL/src/a.mjs"
printf 'b\n' > "$SMALL/src/b.mjs"
printf 'x\n' > "$SMALL/dist/one.mjs"
printf 'y\n' > "$SMALL/dist/two.mjs"
sha() { pu_sha256 "$1"; }
{
  printf '# pu-dist-stamp 1\n'
  printf 'one.mjs\tsrc/a.mjs\t%s\n' "$(sha "$SMALL/src/a.mjs")"
  printf 'one.mjs\tsrc/b.mjs\t%s\n' "$(sha "$SMALL/src/b.mjs")"
  printf 'two.mjs\tsrc/b.mjs\t%s\n' "$(sha "$SMALL/src/b.mjs")"
} > "$SMALL/dist/.sources.tsv"
# a table for the small tree: the rule only reads the rows and this table
pu_dist_pairs() { printf '%s\n' 'one.mjs:src/a.mjs' 'two.mjs:src/b.mjs' 'three.mjs:src/a.mjs'; }
OUT="$(pu_dist_stale "$SMALL")"
is 'rule/mode' '#mode	stamp' "$(sed -n '1p' <<< "$OUT")"
FIRST="$(sed -n '2p' <<< "$OUT")"
case "$FIRST" in
  three.mjs*) ok 'rule/no-row-named' 'a bundle with no stamp row is named, not assumed fresh' ;;
  *) no 'rule/no-row-named' "${FIRST:-nothing}" ;;
esac
is 'rule/ghost-only-stale' 2 "$(printf '%s\n' "$OUT" | grep -c .)"
printf 'a2\n' > "$SMALL/src/a.mjs"
OUT="$(pu_dist_stale "$SMALL" | tail -n +2)"
case "$OUT" in
  *'one.mjs	changed: src/a.mjs'*) ok 'rule/changed' 'the changed file is named, and one.mjs is stale' ;;
  *) no 'rule/changed' "$(printf '%s' "$OUT" | tr '\n' ';')" ;;
esac
case "$OUT" in
  *two.mjs*) no 'rule/untouched-stays-fresh' 'two.mjs was called stale without a change' ;;
  *) ok 'rule/untouched-stays-fresh' 'two.mjs (same file b) is still fresh' ;;
esac
rm -f "$SMALL/src/b.mjs"
OUT="$(pu_dist_stale "$SMALL" | tail -n +2)"
case "$OUT" in
  *'missing: src/b.mjs'*) ok 'rule/missing' 'a deleted source is named as missing' ;;
  *) no 'rule/missing' "$(printf '%s' "$OUT" | tr '\n' ';')" ;;
esac

# ---- 4. no stamp / a stamp in another format ---------------------------------
rm -f "$SMALL/dist/.sources.tsv"
OUT="$(pu_dist_stale "$SMALL")"
is 'nostamp/mode' '#mode	entry' "$(printf '%s\n' "$OUT" | head -1)"
touch -d '2001-01-01' "$SMALL/dist/one.mjs" 2>/dev/null || touch -t 200101010000 "$SMALL/dist/one.mjs"
OUT="$(pu_dist_stale "$SMALL")"
case "$OUT" in
  *'one.mjs	entry file is newer: src/a.mjs'*) ok 'nostamp/entry-only' 'it says only the entry file was compared' ;;
  *) no 'nostamp/entry-only' "$(printf '%s' "$OUT" | tr '\n' ';')" ;;
esac
printf 'not a stamp\n' > "$SMALL/dist/.sources.tsv"
OUT="$(pu_dist_stale "$SMALL")"
is 'badstamp/mode' '#mode	badstamp' "$(printf '%s\n' "$OUT" | head -1)"
is 'badstamp/claims-nothing' 1 "$(printf '%s\n' "$OUT" | grep -c . )"

# ---- 5. a file in dist/ no build wrote ---------------------------------------
printf 'old\n' > "$SMALL/dist/one-old.mjs"
EX="$(pu_dist_extra "$SMALL")"
is 'extra/named' 'one-old.mjs' "$EX"
case "$EX" in
  *.sources.tsv*) no 'extra/stamp-not-a-bundle' 'the stamp was named as a stray file' ;;
  *) ok 'extra/stamp-not-a-bundle' 'the stamp is data, not a bundle' ;;
esac
# the real table again for the real tree (the small-tree table above is a stand-in)
. "$TREE/bin/pu-config.sh"
if pu_dist_extra "$TREE" | grep -qx 'vault-sheet.mjs\|cdp-daemon.mjs'; then
  no 'extra/table-not-stray' 'a table bundle was called a stray file'
else ok 'extra/table-not-stray' 'no table bundle is reported as stray in this tree'; fi

# ---- 6. doctor reads the rule, not a second list -----------------------------
grep -q 'pu_dist_stale' "$TREE/bin/doctor.sh" && ok 'doctor/reads-the-rule' 'dist_scan uses pu_dist_stale' \
  || no 'doctor/reads-the-rule' 'doctor does not call pu_dist_stale'
grep -q 'DIST_ENTRIES="$(pu_dist_pairs' "$TREE/bin/doctor.sh" && ok 'doctor/count-from-table' 'the count comes from the table' \
  || no 'doctor/count-from-table' 'DIST_ENTRIES is a hand-copied list'
if grep -q '"cdp-daemon.mjs:bin/cdp-daemon.mjs"' "$TREE/bin/doctor.sh"; then
  no 'doctor/no-second-pair-list' 'a pair list is still copied into doctor.sh'
else ok 'doctor/no-second-pair-list' 'no pair list in doctor.sh'; fi

# ---- 7. registered -----------------------------------------------------------
RT="$TREE/tests/run-tests.sh"
bash -n "$RT" 2>/dev/null && ok 'runner/parses' 'bash -n' || no 'runner/parses' 'syntax error'
grep -q 'diststamp' "$RT" && ok 'runner/registered' 'diststamp' || no 'runner/registered' 'not in ALL'
grep -q 'diststamp)[[:space:]]*out=' "$RT" && ok 'runner/dispatched' 'case label' || no 'runner/dispatched' 'no case label'

echo
echo "test-dist-stamp: $NP PASS / $NF FAIL"
printf 'diststamp: PASS=%d FAIL=%d\n' "$NP" "$NF"
[ "$NF" -eq 0 ]
