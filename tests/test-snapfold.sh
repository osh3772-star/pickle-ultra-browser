#!/usr/bin/env bash
# test-snapfold.sh — P-08: snapshot line compaction (fold + depth) and the
# snaptrim grammar that consumes those lines. Needs no browser.
#
#   bash tests/test-snapfold.sh
#
# The rules under test (bin/snapfold.mjs):
#   fold   a node whose only child is a text leaf gets `: text` on its own line
#          and the leaf line disappears — but not when the node already has a
#          name, not for a long text, and not for a leaf that carries states, a
#          frame scope or a shadow marker (those are the ways to reach it).
#   depth  nodes down to N are kept (the node AT the cut keeps its line), deeper
#          ones are dropped and counted.
# And the consumer side: snaptrim must keep folded text in both modes and must
# not collapse a nameless wrapper that now holds the only copy of that text.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-snapfold: node not found" >&2; exit 1; }
PY="$(command -v python3 || true)"
[ -n "$PY" ] || { echo "test-snapfold: python3 not found" >&2; exit 1; }

T="$(mktemp -d "${TMPDIR:-/tmp}/sf-XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-24s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-24s %s\n' "$1" "$2"; }

MOD="$TREE/bin/snapfold.mjs"
if "$NODE" --check "$MOD" >/dev/null 2>&1 && "$NODE" --check "$TREE/bin/cdp-daemon.mjs" >/dev/null 2>&1; then
  ok syntax "snapfold.mjs + cdp-daemon.mjs parse"
else
  no syntax "$("$NODE" --check "$TREE/bin/cdp-daemon.mjs" 2>&1 | head -3)"
fi

# fold_case <name> <json entries> <opts json> -> prints "folded|kept|text|roles"
fold_case() {
  "$NODE" --input-type=module -e "
    import { foldEntries } from '$MOD';
    const entries = $2;
    const r = foldEntries(entries, $3);
    const kept = r.entries.map(e => e.role + (e.text ? ':' + e.text : ''));
    console.log(r.folded + '|' + kept.length + '|' + ((r.entries.find(e => e.text) || {}).text || '-') + '|' + kept.join(','));
  " 2>&1
}

E1='[{"depth":0,"role":"document","name":"","states":[]},
     {"depth":1,"role":"paragraph","name":"","states":[]},
     {"depth":2,"role":"StaticText","name":"Hello world","states":[]}]'
R="$(fold_case fold "$E1" '{}')"
[ "$R" = "1|2|Hello world|document,paragraph:Hello world" ] && ok fold "$R" || no fold "$R"

# a node that already has a name must not fold (the text would be printed twice)
E2='[{"depth":0,"role":"button","name":"Save","states":["clickable"]},
     {"depth":1,"role":"StaticText","name":"Save","states":[]}]'
R="$(fold_case named "$E2" '{}')"
[ "$R" = "0|2|-|button,StaticText" ] && ok no-fold-named "$R" || no no-fold-named "$R"

# a leaf that carries states / a frame scope / a shadow marker stays its own line
E3='[{"depth":0,"role":"generic","name":"","states":[]},
     {"depth":1,"role":"StaticText","name":"inside a frame","states":[],"scope":"iframe#f>>#x"}]'
R="$(fold_case scoped "$E3" '{}')"
[ "$R" = "0|2|-|generic,StaticText" ] && ok no-fold-scoped "$R" || no no-fold-scoped "$R"

# two children: nothing to fold onto one line
E4='[{"depth":0,"role":"list","name":"","states":[]},
     {"depth":1,"role":"StaticText","name":"a","states":[]},
     {"depth":1,"role":"StaticText","name":"b","states":[]}]'
R="$(fold_case two "$E4" '{}')"
[ "$R" = "0|3|-|list,StaticText,StaticText" ] && ok no-fold-two "$R" || no no-fold-two "$R"

# a paragraph glued onto a line is unreadable: long text is left as its own line
E5='[{"depth":0,"role":"paragraph","name":"","states":[]},
     {"depth":1,"role":"StaticText","name":"'"$(printf 'x%.0s' $(seq 1 260))"'","states":[]}]'
R="$(fold_case long "$E5" '{}' | cut -d'|' -f1,2)"
[ "$R" = "0|2" ] && ok no-fold-long "$R" || no no-fold-long "$R"

# depth: the node AT the cut keeps its line; deeper ones are counted
E6='[{"depth":0,"role":"document","name":"","states":[]},
     {"depth":1,"role":"main","name":"","states":[]},
     {"depth":2,"role":"heading","name":"T","states":[]},
     {"depth":3,"role":"StaticText","name":"deep","states":[]}]'
R="$("$NODE" --input-type=module -e "
  import { limitDepth } from '$MOD';
  const r = limitDepth($E6, 2);
  console.log(r.entries.map(e => e.depth + ':' + e.role).join(',') + '|' + r.dropped + '|' + r.limited);
" 2>&1)"
[ "$R" = "0:document,1:main,2:heading|1|true" ] && ok depth "$R" || no depth "$R"

R="$("$NODE" --input-type=module -e "
  import { limitDepth } from '$MOD';
  const r = limitDepth($E6, 9);
  console.log(r.dropped + '|' + r.limited);
" 2>&1)"
[ "$R" = "0|false" ] && ok depth-noop "$R" || no depth-noop "$R"

# nothing foldable -> the entry list is untouched (no accidental loss)
R="$("$NODE" --input-type=module -e "
  import { foldEntries } from '$MOD';
  const a = [{depth:0,role:'document',name:'',states:[]},{depth:1,role:'link',name:'X',states:['clickable']}];
  const r = foldEntries(a);
  console.log(r.folded + '|' + (JSON.stringify(r.entries) === JSON.stringify(a)));
" 2>&1)"
[ "$R" = "0|true" ] && ok identity "$R" || no identity "$R"

# ------------------------------- consumer side: snaptrim keeps folded text
cat > "$T/snap.txt" <<'SNAP'
title: Example
url: https://example.com/

document
  paragraph: Some body text that now rides on its own line
  generic
    heading "Title"
  list
    listitem: first
    listitem: second
SNAP
"$PY" "$TREE/bin/snaptrim.py" trim < "$T/snap.txt" > "$T/trim.txt" 2>"$T/trim.err"
if grep -q '^  paragraph: Some body text' "$T/trim.txt"; then ok trim-fold "folded line survives trim"; else no trim-fold "$(head -3 "$T/trim.err")"; fi
if grep -q 'generic' "$T/trim.txt"; then no trim-wrapper "an empty nameless wrapper stayed"; else ok trim-wrapper "nameless wrapper still collapsed"; fi
if grep -q 'listitem: first' "$T/trim.txt"; then ok trim-list "list items keep their text"; else no trim-list "$(cat "$T/trim.txt" | head -5)"; fi

"$PY" "$TREE/bin/snaptrim.py" text < "$T/snap.txt" > "$T/text.txt" 2>"$T/text.err"
if grep -q 'Some body text that now rides on its own line' "$T/text.txt"; then ok text-fold "folded text reaches the body"; else no text-fold "$(head -3 "$T/text.txt")"; fi
if grep -q 'first' "$T/text.txt"; then ok text-list "list text reaches the body"; else no text-list "$(head -3 "$T/text.txt")"; fi

# a nameless wrapper that holds only folded text must NOT be collapsed away
cat > "$T/snap2.txt" <<'SNAP'
document
  generic: this text exists only on the wrapper line
SNAP
"$PY" "$TREE/bin/snaptrim.py" trim < "$T/snap2.txt" > "$T/trim2.txt" 2>/dev/null
if grep -q 'this text exists only' "$T/trim2.txt"; then ok trim-keep "text on a nameless wrapper kept"; else no trim-keep "$(cat "$T/trim2.txt")"; fi

echo "test-snapfold: PASS=$NP FAIL=$NF"
[ "$NF" = 0 ]
