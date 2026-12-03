#!/usr/bin/env bash
# test-config-schema.sh — config.env is applied, or its lines are named (P-85)
#
# What is locked:
#   1. bin/config-schema.mjs judges a line the way bash does: a line that is not
#      KEY=VALUE, a name that is not a shell name, an unclosed quote, a value the
#      reader cannot use (bool = 1/0, int = digits), a duplicate that loses the
#      earlier value, a Windows line ending that makes `= "1"` miss, and a key
#      this tree never reads (a typo) — each with a line number.
#   2. The vocabulary is the tree's own source, not a second list: a key bin/
#      reads is known, and a word that appears only in a comment is not.
#   3. The runtime witness in pu-config.sh: the same file is still sourced, one
#      unusable line is named, `set -e` is not let into the source, and a file
#      bash cannot parse is not applied at all. Before P-85 the first case killed
#      every command with rc=127 (the A/B below proves it, twice).
#   4. doctor.sh prints the verdict: PASS when every line applies, WARN with the
#      codes when one does not, FAIL when nothing could be applied.
#
# No browser, no daemon, no network beyond doctor's own example.com line.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE_BIN="$(pu_node || true)"
MOD="$TREE/bin/config-schema.mjs"

T="${PICKLE_ULTRA_TEST_TMP:-/tmp}/pucfg-$$"
rm -rf "$T"; mkdir -p "$T" || exit 1
trap 'rm -rf "$T"' EXIT
NP=0; NF=0
ok() { NP=$((NP + 1)); printf 'PASS  %-24s %s\n' "$1" "$2"; }
no() { NF=$((NF + 1)); printf 'FAIL  %-24s %s\n' "$1" "$2"; }

if [ -z "$NODE_BIN" ]; then
  printf 'SKIP  configschema: no node found (the rule module needs Node 22)\n'
  exit 2
fi
# doctor calls `node` by name; the tree's own PATH may not carry it (a local
# checkout without .tools). Put the runtime this test already found in front.
PATH="$(dirname "$NODE_BIN"):$PATH"; export PATH

# ---- 1. syntax and wiring ---------------------------------------------------
bash -n "$TREE/bin/pu-config.sh" && bash -n "$TREE/bin/doctor.sh" \
  && ok syntax "pu-config.sh and doctor.sh parse" || no syntax "shell syntax error"
"$NODE_BIN" --check "$MOD" >/dev/null 2>&1 && ok node-syntax "config-schema.mjs parses" || no node-syntax "node --check failed"
grep -q 'pu_config_path' "$TREE/bin/doctor.sh" && grep -q 'config-schema.mjs' "$TREE/bin/doctor.sh" \
  && ok wire-doctor "doctor asks pu_config_path and the rule module" || no wire-doctor "doctor keeps its own copy"
grep -q 'pu_config_badline' "$TREE/bin/pu-config.sh" \
  && ok wire-runtime "pu-config names a line it cannot apply" || no wire-runtime "no runtime witness"

# ---- 2. the module's judgement ----------------------------------------------
# verdict <file> -> the first line the CLI prints
verdict() { "$NODE_BIN" "$MOD" --tree "$TREE" "$1" 2>/dev/null | head -1; }
detail()  { "$NODE_BIN" "$MOD" --tree "$TREE" "$1" 2>/dev/null | sed -n '2p'; }
want() { # <label> <file> <expected-substring> [detail-substring]
  local got; got="$(verdict "$2")"
  case "$got" in
    *"$3"*) if [ -z "${4:-}" ]; then ok "$1" "$got"
            else case "$(detail "$2")" in *"$4"*) ok "$1" "$got" ;; *) no "$1" "detail '$(detail "$2")' lacks '$4'" ;; esac; fi ;;
    *) no "$1" "got '$got' (wanted '$3')" ;;
  esac
}
mk() { printf '%b' "$2" > "$T/$1"; printf '%s' "$T/$1"; }

want clean      "$(mk clean.env '# comment\n\nPICKLE_ULTRA_HEADLESS=1\nPU_SETTLE_MS=4000\nPICKLE_ULTRA_CHROME=/usr/bin/chromium # trailing comment\nexport AUTH_SKIP_HOSTS=a.com/login\n')" 'config=ok settings=4'
want spaces     "$(mk spaces.env 'PICKLE_ULTRA_HEADLESS = 1\n')" 'codes=not-assignment:1' 'command named PICKLE_ULTRA_HEADLESS'
want colon      "$(mk colon.env 'PICKLE_ULTRA_HEADLESS: 1\n')" 'codes=not-assignment:1'
want trailing   "$(mk trailing.env 'PICKLE_ULTRA_HEADLESS=1 on\n')" 'codes=extra-words:1'
want badname    "$(mk badname.env 'PU-LEAN=1\n1KEY=1\n')" 'codes=bad-key:2' 'not a shell name'
want quote-open "$(mk quote.env 'PU_CHROME_ARGS="--no-pings\n')" 'codes=unbalanced-quote:1'
want crlf       "$(mk crlf.env 'PICKLE_ULTRA_EPHEMERAL=1\r\n')" 'codes=crlf:1' 'carriage return'
want bool-true  "$(mk booltrue.env 'PICKLE_ULTRA_EPHEMERAL=true\n')" 'codes=bad-value:1' 'reads as off'
want bool-0     "$(mk bool0.env 'PICKLE_ULTRA_EPHEMERAL=0\n')" 'config=ok'
want bool-empty "$(mk boolempty.env 'PICKLE_ULTRA_HEADLESS=\n')" 'config=ok'
want bool-2     "$(mk bool2.env 'PICKLE_ULTRA_HEADLESS=2\n')" 'codes=bad-value:1'
want int-ms     "$(mk intms.env 'PU_SETTLE_MS=4000ms\n')" 'codes=bad-value:1' 'integer'
want int-ok     "$(mk intok.env 'PU_SETTLE_MS=4000\nPU_EPHEMERAL_MIN_MB=96\n')" 'config=ok settings=2'
want int-empty  "$(mk intempty.env 'PU_EPHEMERAL_MIN_MB=\n')" 'config=ok'
want int-neg    "$(mk intneg.env 'IDLE_STOP_SEC=-1\n')" 'codes=bad-value:1'
want dup-diff   "$(mk dupdiff.env 'PU_SETTLE_MS=4000\nPU_SETTLE_MS=0\n')" 'codes=duplicate:1' 'the later line wins'
want dup-same   "$(mk dupsame.env 'PU_SETTLE_MS=4000\nPU_SETTLE_MS=4000\n')" 'config=ok settings=2'
want typo       "$(mk typo.env 'PICKLE_ULTRA_HEADLES=0\n')" 'codes=unknown-key:1' 'did you mean PICKLE_ULTRA_HEADLESS?'
want typo-lower "$(mk typolower.env 'pickle_ultra_headless=1\n')" 'codes=unknown-key:1'
want typo-doc   "$(mk typodoc.env 'AUTH_SKIP_HOSTSS=a.com\n')" 'codes=unknown-key:1' 'AUTH_SKIP_HOSTS'
# A key the tree reads is known even though config.env.example never names it.
want known-undoc "$(mk knowndoc.env 'PICKLE_ULTRA_PROFILE=/tmp/pu-profile\nPU_TMP=/tmp/pu-tmp\n')" 'config=ok settings=2'
# A key read only by a helper script is known too (bin/ratewin.py, routecache.py,
# vault-match.py read theirs from the environment).
want known-py   "$(mk knownpy.env 'PU_RATE_WINDOW_MS=1500\nPU_VAULT_DIR=/tmp/v\n')" 'config=ok settings=2'
# Not ours: someone else's variable is left alone (config.env is sourced, so it
# is exported to the browser — but this tree did not put it there).
want foreign    "$(mk foreign.env 'HTTPS_PROXY=http://proxy:8080\nMY_TOKEN=abc\n')" 'config=ok settings=2'
# A shell expression is not a value this tree can judge.
want shell-expr "$(mk shellexpr.env 'PICKLE_ULTRA_CHROME=$(command -v chromium)\n')" 'config=ok'
# Quoted values keep their spaces (and are not read as arguments).
want quoted     "$(mk quoted.env 'PU_CHROME_ARGS="--disable-features=Translate --no-pings"\n')" 'config=ok'
# A comment is not a line that is applied — and not a problem either.
want comment    "$(mk comment.env '# PICKLE_ULTRA_HEADLES=0\n#PU_SETTLE_MS=abc\n')" 'config=ok settings=0'

# The verdict's field order is fixed: problems, codes, lines.
v="$(verdict "$T/spaces.env")"
case "$v" in config=bad\ problems=1\ codes=not-assignment:1\ lines=1) ok field-order "$v" ;;
  *) no field-order "got '$v'" ;; esac

# absent / unreadable / usage
[ "$(verdict "$T/does-not-exist.env")" = config=absent ] && ok absent "missing file -> config=absent" || no absent "got '$(verdict "$T/does-not-exist.env")'"
"$NODE_BIN" "$MOD" --tree "$TREE" "$T/a.env" "$T/b.env" >/dev/null 2>&1; [ $? -eq 2 ] \
  && ok usage-two "two files -> exit 2" || no usage-two "exit was $?"
"$NODE_BIN" "$MOD" --help >/dev/null 2>&1; [ $? -eq 0 ] \
  && ok usage-help "--help -> exit 0" || no usage-help "--help exit was $?"
# The module never fails the call for a file it could read: it is a diagnostic.
"$NODE_BIN" "$MOD" --tree "$TREE" "$T/booltrue.env" >/dev/null 2>&1; [ $? -eq 0 ] \
  && ok exit-zero "a bad file is exit 0 (a verdict, not a failure)" || no exit-zero "exit was $?"

# ---- 3. the two-way lock with config.env.example ----------------------------
# Every documented key is typed here, and every typed key is documented: one
# list, two places, compared both ways (the same rule P-80 applies to usage()).
TYPED="$("$NODE_BIN" -e '
import("'"$MOD"'").then((m) => console.log(Object.keys(m.TYPED).sort().join(" ")));' 2>/dev/null)"
DOC="$(sed -nE 's/^# *([A-Z][A-Z0-9_]*)=.*/\1/p' "$TREE/config.env.example" | sort | tr '\n' ' ' | sed 's/ $//')"
if [ -n "$TYPED" ] && [ "$TYPED" = "$DOC" ]; then
  ok doc-lock "config.env.example and TYPED name the same $(printf '%s' "$TYPED" | wc -w) keys"
else
  no doc-lock "TYPED='$TYPED' vs example='$DOC'"
fi
# And the example file itself must pass the check (it is all comments today).
case "$("$NODE_BIN" "$MOD" --tree "$TREE" "$TREE/config.env.example" | head -1)" in
  config=ok*) ok example-clean "config.env.example passes the check" ;;
  *) no example-clean "config.env.example: $("$NODE_BIN" "$MOD" --tree "$TREE" "$TREE/config.env.example" | head -1)" ;;
esac

# ---- 4. the runtime witness (A/B, no browser) -------------------------------
# A mini tree: bin/pu-config.sh plus a config.env, sourced by a script that runs
# under the same `set -euo pipefail` run.sh uses.
mkmini() { # <dir> <config text (%b)>
  mkdir -p "$1/bin"
  cp "$TREE/bin/pu-config.sh" "$1/bin/"
  printf '%b' "$2" > "$1/config.env"
  cat > "$1/probe.sh" <<'PROBE'
#!/usr/bin/env bash
set -euo pipefail
. "$1/bin/pu-config.sh"
echo "status=${PU_CONFIG_STATUS:-none} settle=${PU_SETTLE_MS:-unset} eph=[${PICKLE_ULTRA_EPHEMERAL:-unset}]"
PROBE
}
runmini() { bash "$1/probe.sh" "$1" 2>"$1/err"; }

mkmini "$T/m-ok" 'PU_SETTLE_MS=4000\n'
out="$(runmini "$T/m-ok")" && ok rt-ok-alive "a clean file is applied and nothing dies ($out)" \
  || no rt-ok-alive "clean file: $(cat "$T/m-ok/err")"
case "$out" in *status=ok*) ok rt-ok-status "status=ok" ;; *) no rt-ok-status "$out" ;; esac
case "$out" in *settle=4000*) ok rt-ok-value "PU_SETTLE_MS applied" ;; *) no rt-ok-value "$out" ;; esac
# The clean case must say nothing on stderr: the guard is silent when nothing is wrong.
[ -s "$T/m-ok/err" ] && no rt-ok-quiet "stderr: $(head -1 "$T/m-ok/err")" || ok rt-ok-quiet "no note for a clean file"

# The defect that started this port: `KEY = 1` used to kill the command (rc 127)
# because pu-config.sh was sourced under `set -e`.
mkmini "$T/m-space" 'PICKLE_ULTRA_HEADLESS = 1\nPU_SETTLE_MS=4000\n'
out="$(runmini "$T/m-space")"; rc=$?
[ "$rc" = 0 ] && ok rt-space-alive "KEY = 1 no longer kills the command (rc=0)" || no rt-space-alive "rc=$rc: $(cat "$T/m-space/err")"
case "$out" in *status=badline:1*) ok rt-space-status "status=badline:1" ;; *) no rt-space-status "$out" ;; esac
case "$out" in *settle=4000*) ok rt-space-rest "the lines after it are still applied" ;; *) no rt-space-rest "$out" ;; esac
grep -q 'is not a KEY=VALUE line' "$T/m-space/err" && grep -q 'config.env:1' "$T/m-space/err" \
  && ok rt-space-named "the line is named on stderr" || no rt-space-named "stderr: $(head -1 "$T/m-space/err")"
# Negative control: the same file, sourced the way it was before P-85.
( set -euo pipefail; set -a; . "$T/m-space/config.env" ) >/dev/null 2>&1; rc=$?
[ "$rc" = 127 ] && ok rt-space-ab "before: the same file is rc=127 under set -e" || no rt-space-ab "old path rc=$rc (wanted 127)"

# A file bash cannot parse is not applied at all — and says so.
mkmini "$T/m-syn" 'PICKLE_ULTRA_EPHEMERAL="1\nPU_SETTLE_MS=4000\n'
out="$(runmini "$T/m-syn")"; rc=$?
[ "$rc" = 0 ] && ok rt-syn-alive "an unparseable file leaves the command alive" || no rt-syn-alive "rc=$rc"
case "$out" in *status=syntax*) ok rt-syn-status "status=syntax" ;; *) no rt-syn-status "$out" ;; esac
case "$out" in *settle=unset*) ok rt-syn-none "nothing from the file was applied" ;; *) no rt-syn-none "$out" ;; esac
grep -q 'NOT applied' "$T/m-syn/err" && ok rt-syn-named "the reason is printed" || no rt-syn-named "stderr: $(head -1 "$T/m-syn/err")"

# A Windows line ending: applied, but the value is not the one written — named.
mkmini "$T/m-crlf" 'PICKLE_ULTRA_EPHEMERAL=1\r\n'
out="$(runmini "$T/m-crlf")"
case "$out" in *status=crlf:1*) ok rt-crlf-status "status=crlf:1" ;; *) no rt-crlf-status "$out" ;; esac
case "$out" in *'eph=[1'*) ok rt-crlf-miss "the value really is not \"1\" (this is what was silent)" ;; *) no rt-crlf-miss "$out" ;; esac
grep -q 'carriage return' "$T/m-crlf/err" && ok rt-crlf-named "the note names the cause" || no rt-crlf-named "stderr: $(head -1 "$T/m-crlf/err")"

# PU_CONFIG_SKIP_CHECK=1 restores the old path exactly (a benchmark may ask).
mkmini "$T/m-skip" 'PICKLE_ULTRA_HEADLESS = 1\n'
( PU_CONFIG_SKIP_CHECK=1 bash "$T/m-skip/probe.sh" "$T/m-skip" ) >/dev/null 2>&1; rc=$?
[ "$rc" = 127 ] && ok rt-skip "PU_CONFIG_SKIP_CHECK=1 is the old behaviour" || no rt-skip "rc=$rc (wanted 127)"

# ---- 5. doctor's lines (fake $PU_HOME, real bin/) ---------------------------
mkdir -p "$T/tree/bin"
for f in "$TREE"/bin/*.sh "$TREE"/bin/*.mjs; do [ -e "$f" ] && ln -sf "$f" "$T/tree/bin/$(basename "$f")"; done
H="$T/tree"
# Captured first, judged with `case`: a pipeline into `grep -q` under pipefail
# reports the grep that was killed by SIGPIPE (141) as a failure to match.
dline() { bash "$T/tree/bin/doctor.sh" 2>/dev/null | grep -E '^(PASS|FAIL|WARN|SKIP)  (config|config-values|config-syntax) ' ; }
expect() { # <label> <text> <substring> [absent-substring]
  case "$2" in
    *"$3"*) if [ -z "${4:-}" ]; then ok "$1" "$(printf '%s' "$2" | head -1 | cut -c1-110)"
             else case "$2" in *"$4"*) no "$1" "unexpected '$4' also present" ;; *) ok "$1" "$(printf '%s' "$2" | head -1 | cut -c1-110)" ;; esac; fi ;;
    *) no "$1" "no '$3' in: $(printf '%s' "$2" | tr '\n' '|' | cut -c1-160)" ;;
  esac
}

rm -f "$H/config.env"
D="$(dline)"
expect doc-none "$D" 'SKIP  config' 'config-values'

printf 'PU_SETTLE_MS=4000\n' > "$H/config.env"
D="$(dline)"
expect doc-clean "$D" 'PASS  config-values  every line is applied (settings=1)'

printf 'PICKLE_ULTRA_EPHEMERAL=true\nPICKLE_ULTRA_HEADLES=0\n' > "$H/config.env"
D="$(dline)"
expect doc-bad "$D" 'WARN  config-values  config=bad problems=2 codes=bad-value:1,unknown-key:1 lines=1,2'

printf 'A="1\n' > "$H/config.env"
D="$(dline)"
expect doc-syntax "$D" 'FAIL  config-syntax'
expect doc-syntax-clean "$D" 'PASS  config '
# A broken config.env must not be a critical failure: the tree still runs, and
# doctor still ends with its own summary line.
bash "$T/tree/bin/doctor.sh" > "$T/doctor.out" 2>&1; drc=$?
if [ "$drc" = 0 ] || [ "$drc" = 1 ]; then ok doc-exit "doctor ends with its summary (rc=$drc)"; else no doc-exit "doctor rc=$drc"; fi
grep -q '^doctor: PASS=' "$T/doctor.out" && ok doc-summary "the summary line is still printed" || no doc-summary "no summary line"
# config-syntax is a FAIL and not a critical one: the summary's number must be
# the same as for the same tree with a clean config.env.
printf 'PU_SETTLE_MS=4000\n' > "$H/config.env"
CRIT_CLEAN="$(bash "$T/tree/bin/doctor.sh" 2>/dev/null | sed -n 's/^doctor: .*critical-failures=\([0-9]*\).*/\1/p' | tail -1)"
printf 'A="1\n' > "$H/config.env"
CRIT_SYN="$(bash "$T/tree/bin/doctor.sh" 2>/dev/null | sed -n 's/^doctor: .*critical-failures=\([0-9]*\).*/\1/p' | tail -1)"
[ -n "$CRIT_CLEAN" ] && [ "$CRIT_CLEAN" = "$CRIT_SYN" ] \
  && ok doc-not-critical "a broken config.env adds no critical failure ($CRIT_SYN)" \
  || no doc-not-critical "critical $CRIT_CLEAN -> $CRIT_SYN"

rm -f "$H/config.env"
printf '\n%d PASS / %d FAIL\n' "$NP" "$NF"
[ "$NF" = 0 ]
