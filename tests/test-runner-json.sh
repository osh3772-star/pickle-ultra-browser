#!/usr/bin/env bash
# test-runner-json.sh — the runner's per-suite numbers, `--list` and `--json`,
# locked from end to end
#
#   bash tests/test-runner-json.sh
#
# Ported from na9's 65차 `P-139`, 64차 `P-137` and 68차 `P-146` (2026-12-06).
# Why each half exists, measured HERE before the port:
#
#   * The totals were re-read from the transcript the runner had just printed, so
#     a failing suite's own evidence was counted as a result. Two stubs — one
#     answering `resend: PASS=3 FAIL=0`, one failing and printing
#     `FAIL totals run-tests: suites=2 PASS=99 FAIL=7` above its own
#     `PASS=1 FAIL=1` — made the summary say `PASS=103 FAIL=8` for a true 4/1.
#   * A suite that died with its reason on stderr printed a bare
#     `SUITE <name> PASS=? FAIL=?` and nothing else: the reason survived only in
#     `$TMPDIR/suite-<name>.log`.
#   * An unknown name returned before writing anything: no SUITE line, the message
#     only on stderr, and the run's totals silently lost it.
#   * The header carried a second copy of the suite list that had to be edited for
#     every new suite (na9's had drifted to 20 names of 122). `--list` did not
#     exist here, so the list had no single printed home.
#
# What is asserted, driving the REAL runner in a synthetic tree whose suites are
# stubs — one per shape a real suite prints — and reading the line with python3:
#   A. `--list` is the registry: exactly the `ALL` line, same order, one per line;
#   B. the `--json` line is valid JSON with exactly the documented keys and types;
#   C. the totals are the rows summed, and the three counters are the rows' flags;
#   D. a quoted `PASS=99 FAIL=7` in a failing suite changes nothing;
#   E. a suite with no answer keeps its row and its last sentence as a `?` line;
#   F. `SKIP` + exit 2 is a skipped row, not a failure;
#   G. an unknown name is a row too, and the line is still one valid JSON object;
#   H. the human summary says the same numbers the JSON does;
#   I. README documents that same shape, its `suites_total` is `--list`, and it says
#      `total.ms` is the rows summed, not wall-clock time.
#
# No node, no Chrome, no daemon: the stubs are a few lines of shell.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
T="$(mktemp -d "${PICKLE_ULTRA_TEST_TMP:-${TMPDIR:-/tmp}}/rj-XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
NP=0; NF=0
ok() { NP=$((NP+1)); printf 'PASS  %-28s %s\n' "$1" "${2:-}"; }
no() { NF=$((NF+1)); printf 'FAIL  %-28s %s\n' "$1" "${2:-}"; }
is() { if [ "$2" = "$3" ]; then ok "$1" "$3"; else no "$1" "got '$3' want '$2'"; fi; }
has() { case "$3" in *"$2"*) ok "$1" "$2" ;; *) no "$1" "no '$2' in: $(printf '%s' "$3" | tr '\n' '|')" ;; esac; }
lacks() { case "$3" in *"$2"*) no "$1" "unexpected '$2'" ;; *) ok "$1" "without '$2'" ;; esac; }

if ! command -v python3 >/dev/null 2>&1; then
  printf 'SKIP  runner-json: python3 not found — the line cannot be parsed here\n'
  echo
  echo "runner-json: 0 PASS / 0 FAIL (skipped)"
  exit 2
fi

# ---- 0. a tree the runner can run: the real runner, stubbed suites -----------
mkdir -p "$T/tree/bin" "$T/tree/tests" "$T/tmp"
cp "$TREE/bin/pu-config.sh" "$T/tree/bin/" || exit 2
cp "$HERE/run-tests.sh" "$HERE/drain.sh" "$T/tree/tests/" || exit 2
RH="$T/tree/tests/run-tests.sh"
# The files this tree was built from are the runner's OWN `. "$HERE/…"` /
# `. "$TREE/…"` lines — the useful half of na9's 67차 `P-145`: five suites there
# copied the list by hand and the copies drifted (a rule file was missing, so the
# tree was not the runner and a `SKIP` + `exit 3` suite read as a FAILURE). Here
# one builder exists, and this assertion is what keeps its list from drifting.
MISSING=""
while read -r rel; do
  [ -e "$T/tree/$rel" ] || MISSING="$MISSING $rel"
done <<EOF
$(sed -n -e 's/^\. "\$HERE\/\([^"]*\)".*/tests\/\1/p' -e 's/^\. "\$TREE\/\([^"]*\)".*/\1/p' "$RH" | sort -u)
EOF
is tree/sources-present '' "$(printf '%s' "$MISSING" | sed 's/^ //')"
# green, answers 3/0
printf 'printf "stub: PASS=3 FAIL=0\\n"\n' > "$T/tree/tests/test-resend.sh"
# fails, and quotes the numbers it saw — the shape that used to corrupt the totals
printf 'printf "FAIL  totals   run-tests: suites=2 PASS=99 FAIL=7\\n"\nprintf "stub: PASS=1 FAIL=1\\n"\nexit 1\n' > "$T/tree/tests/test-snapfold.sh"
# dies with its reason on stderr and no answer at all
printf 'printf "stub: node not found\\n" >&2\nexit 1\n' > "$T/tree/tests/test-selname.sh"
# cannot run: SKIP line + exit 2
printf 'printf "SKIP  stub: no node here\\n"\nexit 2\n' > "$T/tree/tests/test-url-mask.sh"
# green and says nothing at all
printf 'exit 0\n' > "$T/tree/tests/test-arg-guard.sh"
SIX="resend snapfold selname urlmask argguard"
run() { TMPDIR="$T/tmp" bash "$RH" "$@" 2>&1; }

bash -n "$RH" 2>/dev/null && ok syntax 'runner parses' || no syntax 'bash -n failed'
bash -n "$HERE/test-runner-json.sh" 2>/dev/null && ok syntax-self 'this suite parses' || no syntax-self 'bash -n failed'

# ---- A. --list is the one registry ------------------------------------------
LIST="$(run --list)"
ALLNAMES="$(python3 - "$RH" <<'PY'
import io, re, sys
names = []
for ln in io.open(sys.argv[1], encoding="utf-8").read().splitlines():
    m = re.match(r'^ALL="([^"]*)"\s*$', ln)
    if m and not m.group(1).startswith("$ALL"):
        names += m.group(1).split()
print(" ".join(names))
PY
)"
is list/matches-all "$(printf '%s' "$ALLNAMES" | wc -w | tr -d ' ')" "$(printf '%s\n' "$LIST" | wc -l | tr -d ' ')"
is list/order "$ALLNAMES" "$(printf '%s' "$LIST" | tr '\n' ' ' | sed 's/ $//')"
case " $ALLNAMES " in *" runnerjson "*) ok list/locked 'runnerjson is in ALL (this suite runs)' ;; *) no list/locked 'not registered' ;; esac
case "$(printf '%s\n' "$LIST")" in *' '*|'') no list/one-per-line 'a line carries more than a name' ;; *) ok list/one-per-line "$(printf '%s\n' "$LIST" | wc -l | tr -d ' ') names" ;; esac
# the header keeps no second list (68차)
HDR_HAND=$(grep -nE '^#[[:space:]]*Suites:[[:space:]]*[a-z]' "$RH" || true)
is header/no-hand-list '' "$HDR_HAND"

# ---- the reader: one python call per question -------------------------------
reader() { # <mode> <json> [<transcript>]
  python3 - "$1" "$2" "${3:-}" <<'PY' 2>/dev/null
import json, re, sys
mode, raw, text = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    d = json.loads(raw)
except Exception as e:
    print('bad not-json: %s' % e); raise SystemExit(0)
TOP = ["suites", "total", "failed_suites", "skipped_suites", "subset", "suites_total"]
TOT = ["pass", "fail", "skip", "unparsed", "ms"]
ROW = ["suite", "pass", "fail", "skip", "rc", "ms", "answered", "skipped"]
rows = d.get("suites", [])

if mode == "shape":
    if list(d.keys()) != TOP:
        print("bad top-keys %s" % ",".join(d.keys())); raise SystemExit(0)
    if list(d.get("total", {}).keys()) != TOT:
        print("bad total-keys %s" % ",".join(d.get("total", {}).keys())); raise SystemExit(0)
    bad = []
    for r in rows:
        if list(r.keys()) != ROW:
            bad.append("row-keys:%s" % r.get("suite"))
        for k in ("pass", "fail", "skip", "rc", "ms"):
            if not isinstance(r.get(k), int) or isinstance(r.get(k), bool):
                bad.append("%s.%s" % (r.get("suite"), k))
        for k in ("answered", "skipped"):
            if not isinstance(r.get(k), bool):
                bad.append("%s.%s" % (r.get("suite"), k))
    for k in TOT:
        if not isinstance(d["total"].get(k), int):
            bad.append("total." + k)
    for k in ("failed_suites", "skipped_suites", "suites_total"):
        if not isinstance(d.get(k), int):
            bad.append(k)
    if not isinstance(d.get("subset"), bool):
        bad.append("subset")
    print(("bad types %s" % ",".join(bad)) if bad else "ok rows=%d" % len(rows))
    raise SystemExit(0)

if mode == "sums":
    bad = []
    for k in ("pass", "fail", "skip", "ms"):
        want = sum(r[k] for r in rows)
        if d["total"][k] != want:
            bad.append("total.%s=%d!=%d" % (k, d["total"][k], want))
    if d["failed_suites"] != sum(1 for r in rows if r["rc"] != 0):
        bad.append("failed_suites")
    if d["skipped_suites"] != sum(1 for r in rows if r["skipped"]):
        bad.append("skipped_suites")
    if d["total"]["unparsed"] != sum(1 for r in rows if not r["answered"]):
        bad.append("total.unparsed")
    print(("bad " + ",".join(bad)) if bad else "ok")
    raise SystemExit(0)

if mode == "table":
    for r in rows:
        print("%s pass=%d fail=%d skip=%d rc=%d answered=%s skipped=%s" % (
            r["suite"], r["pass"], r["fail"], r["skip"], r["rc"],
            "true" if r["answered"] else "false", "true" if r["skipped"] else "false"))
    raise SystemExit(0)

if mode == "get":
    print(d["total"]["pass"], d["total"]["fail"], d["total"]["skip"],
          d["total"]["unparsed"], d["failed_suites"], d["skipped_suites"],
          d["subset"], d["suites_total"])
    raise SystemExit(0)

if mode == "agree":
    seen = []
    for ln in text.splitlines():
        m = re.match(r'^SUITE (\S+) PASS=(\S+) FAIL=(\S+)(?: SKIP=(\d+))? rc=(\d+) ms=(\d+)', ln)
        if m:
            seen.append(m.groups())
    if len(seen) != len(rows):
        print("bad suite-lines=%d rows=%d" % (len(seen), len(rows))); raise SystemExit(0)
    bad = []
    for (name, p, f, k, rc, ms), r in zip(seen, rows):
        n = (lambda v: 0 if v == "?" else int(v))
        if (name != r["suite"] or n(p) != r["pass"] or n(f) != r["fail"]
                or int(k or 0) != r["skip"] or int(rc) != r["rc"] or int(ms) != r["ms"]):
            bad.append(name)
        if (p == "?") == r["answered"]:
            bad.append(name + ".answered")
    print(("bad " + ",".join(bad)) if bad else "ok lines=%d" % len(seen))
    raise SystemExit(0)

if mode == "human":
    # the summary line's own counters, as the reader sees them
    m = None
    for ln in text.splitlines():
        if ln.startswith('run-tests: '):
            m = ln
    vals = dict(re.findall(r'(\w+)=(\d+)', m or ''))
    print(" ".join(vals.get(k, "MISSING") for k in
                   ("failed_suites", "skipped_suites", "unparsed", "PASS", "FAIL", "SKIP")))
    raise SystemExit(0)
print("bad mode")
PY
}
js() { printf '%s\n' "$1" | tail -1; }

# ---- B, C, D. six shapes in one run ----------------------------------------
OUT="$(run --json $SIX)"; RC=$?
J="$(js "$OUT")"
is six/rc 1 "$RC"
SH="$(reader shape "$J")"
case "$SH" in 'ok rows=5') ok six/shape "$SH" ;; *) no six/shape "$SH" ;; esac
SM="$(reader sums "$J")"
is six/sums ok "$SM"
# the numbers: 3 + 1 pass, 1 fail, 1 skip, two suites with no answer, two failures
GET="$(reader get "$J")"
set -- $GET
is six/pass 4 "${1:-?}"; is six/fail 1 "${2:-?}"; is six/skip 1 "${3:-?}"
is six/unparsed 2 "${4:-?}"; is six/failed 2 "${5:-?}"; is six/skipped-suites 1 "${6:-?}"
is six/subset True "${7:-?}"
is six/suites-total "$(printf '%s\n' "$LIST" | wc -l | tr -d ' ')" "${8:-?}"
TAB="$(reader table "$J")"
has quote/row 'snapfold pass=1 fail=1 skip=0 rc=1' "$TAB"
lacks quote/not-counted 'pass=99' "$(printf '%s' "$TAB" | tr '\n' ' ')"
lacks quote/not-counted-fail 'fail=7' "$(printf '%s' "$TAB" | tr '\n' ' ')"
AG="$(reader agree "$J" "$OUT")"
is six/agree "ok lines=5" "$AG"
# the human summary says the same six numbers
HU="$(reader human "$J" "$OUT")"
is six/human "2 1 2 4 1 1" "$HU"
has six/human-line 'failed_suites=2 skipped_suites=1 unparsed=2 PASS=4 FAIL=1 SKIP=1' "$OUT"

# ---- E. no answer: the row, the reason, the count ---------------------------
has silent/row 'selname pass=0 fail=0 skip=0 rc=1 answered=false skipped=false' "$TAB"
has silent/quiet-row 'argguard pass=0 fail=0 skip=0 rc=0 answered=false skipped=false' "$TAB"
has silent/reason '       ?  stub: node not found' "$OUT"
has silent/empty-reason '       ?  (no output)' "$OUT"
has silent/suite-line-kept 'SUITE selname PASS=? FAIL=? rc=1' "$OUT"

# ---- F. SKIP + exit 2 is a skip, not a failure ------------------------------
has skip/row 'urlmask pass=0 fail=0 skip=1 rc=0 answered=true skipped=true' "$TAB"
has skip/means 'skipped: not runnable on this host' "$OUT"

# ---- G. a name the runner does not know ------------------------------------
OUT2="$(run --json resend qoute)"; RC2=$?
J2="$(js "$OUT2")"
is unknown/rc 1 "$RC2"
SH2="$(reader shape "$J2")"
case "$SH2" in 'ok rows=2') ok unknown/valid-json "$SH2" ;; *) no unknown/valid-json "$SH2" ;; esac
TAB2="$(reader table "$J2")"
has unknown/row 'qoute pass=0 fail=0 skip=0 rc=2 answered=false skipped=false' "$TAB2"
has unknown/line '       ?  unknown suite: qoute' "$OUT2"
has unknown/counted 'failed_suites=1 skipped_suites=0 unparsed=1' "$OUT2"
has unknown/named '"suite":"qoute"' "$J2"
has unknown/known-row 'resend pass=3 fail=0 skip=0 rc=0' "$TAB2"

# ---- H, I. the document and the program say the same thing ------------------
LIC="$(python3 - "$TREE/README.md" <<'PY'
import io, re, sys
src = io.open(sys.argv[1], encoding="utf-8").read()
line = row = None
for ln in src.splitlines():
    if '"suites":[' in ln and line is None:
        line = ln
    if '"suite":"<name>"' in ln and row is None:
        row = ln
if line is None:
    print("MISSING"); raise SystemExit(0)
flat = re.sub(r'"total":\{[^}]*\}', '"total":{}', line)
print("TOP\t" + ",".join(re.findall(r'"([a-z_]+)":', flat)))
m = re.search(r'"total":\{([^}]*)\}', line)
print("TOTAL\t" + (",".join(re.findall(r'"([a-z_]+)":', m.group(1))) if m else "MISSING"))
print("COUNT\t" + (re.search(r'"suites_total":(\d+)', line).group(1) if re.search(r'"suites_total":(\d+)', line) else "MISSING"))
print("ROW\t" + (",".join(re.findall(r'"([a-z_]+)":', row)) if row else "MISSING"))
PY
)"
dtop=$(printf '%s\n' "$LIC" | sed -n 's/^TOP\t//p')
dtot=$(printf '%s\n' "$LIC" | sed -n 's/^TOTAL\t//p')
dcnt=$(printf '%s\n' "$LIC" | sed -n 's/^COUNT\t//p')
drow=$(printf '%s\n' "$LIC" | sed -n 's/^ROW\t//p')
is doc/top-keys 'suites,total,failed_suites,skipped_suites,subset,suites_total' "$dtop"
is doc/total-keys 'pass,fail,skip,unparsed,ms' "$dtot"
is doc/row-keys 'suite,pass,fail,skip,rc,ms,answered,skipped' "$drow"
is doc/suites-total "$(printf '%s\n' "$LIST" | wc -l | tr -d ' ')" "$dcnt"
grep -q 'not wall-clock time' "$TREE/README.md" && ok doc/ms-semantics 'README: total.ms is the rows summed' \
  || no doc/ms-semantics 'README does not say total.ms is not wall-clock time'
grep -q -- '--json' "$TREE/README.md" && ok doc/json-documented 'README names --json' \
  || no doc/json-documented 'README has no --json paragraph'

printf '\ntest-runner-json: PASS=%s FAIL=%s\n' "$NP" "$NF"
[ "$NF" -eq 0 ]
