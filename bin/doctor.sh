#!/usr/bin/env bash
# doctor.sh — environment check for Pickle Ultra Browser.
#
#   bash bin/doctor.sh            checks only (no browser started)
#   bash bin/doctor.sh --smoke    additionally boots a throwaway daemon with a
#                                 temp state/profile and does one eval round-trip
#
# Output: one PASS / FAIL / WARN / SKIP line per check, then a summary line:
#   doctor: PASS=<n> FAIL=<n> WARN=<n> SKIP=<n> critical-failures=<n>
# Exit code: 0 when there is no critical failure, 1 otherwise.
# Nothing here prints a credential; the vault checks look at modes only.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/pu-config.sh"

SMOKE=0
REBUILD_DIST=0
case "${1:-}" in
  --smoke) SMOKE=1 ;;
  --rebuild-dist) REBUILD_DIST=1 ;;
  --smoke-rebuild-dist|--rebuild-dist-smoke) SMOKE=1; REBUILD_DIST=1 ;;
  ""|--check) ;;
  # (P-108, na9 25차, ported 2026-12-04) an explicit help request is a question that
  # succeeded: this file's header (what each flag does, what the exit codes mean) on
  # stdout, exit 0 — not the usage error below.
  -h|--help|help)
    sed -n '2,/^set -uo pipefail/{/^set -uo pipefail/d;p}' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0 ;;
  *) echo "usage: doctor.sh [--smoke] [--rebuild-dist]  (both together allowed)" >&2; exit 2 ;;
esac
for __a in "${@:2}"; do
  case "$__a" in
    --smoke) SMOKE=1 ;;
    --rebuild-dist) REBUILD_DIST=1 ;;
  esac
done

NPASS=0; NFAIL=0; NWARN=0; NSKIP=0; NCRIT=0
ok()   { NPASS=$((NPASS+1)); printf 'PASS  %-14s %s\n' "$1" "$2"; }
bad()  { NFAIL=$((NFAIL+1)); [ "${3:-0}" = 1 ] && NCRIT=$((NCRIT+1)); printf 'FAIL  %-14s %s\n' "$1" "$2"; }
warn() { NWARN=$((NWARN+1)); printf 'WARN  %-14s %s\n' "$1" "$2"; }
skip() { NSKIP=$((NSKIP+1)); printf 'SKIP  %-14s %s\n' "$1" "$2"; }
# `info` is a note, not a check: it changes no counter and no exit code.
info() { printf 'INFO  %-14s %s\n' "$1" "$2"; }

echo "doctor: Pickle Ultra Browser — $PU_HOME"

# --- OS ---------------------------------------------------------------------
OS="$(uname -s)"; ARCH="$(uname -m)"
case "$OS" in
  Linux|Darwin) ok "os" "$OS $ARCH" ;;
  *) bad "os" "unsupported OS: $OS $ARCH (Linux or macOS expected)" 1 ;;
esac

# --- runtime tools ----------------------------------------------------------
if command -v node >/dev/null 2>&1; then
  NODE_V="$(node --version 2>/dev/null)"; NODE_MAJ="${NODE_V#v}"; NODE_MAJ="${NODE_MAJ%%.*}"
  if [ "${NODE_MAJ:-0}" -ge 22 ] 2>/dev/null; then ok "node" "$NODE_V (>= 22)"
  else bad "node" "$NODE_V — Node >= 22 is required (the daemon uses Node 22 built-ins)" 1; fi
else
  bad "node" "node not found in PATH (expected $PU_TOOLS/node/bin — run pickle-bootstrap.sh)" 1
fi

if command -v python3 >/dev/null 2>&1; then
  PY_V="$(python3 --version 2>&1)"
  ok "python3" "$PY_V"
  if python3 -c 'import cryptography' 2>/dev/null; then
    ok "crypto-lib" "python cryptography present (agent-vault encryption)"
  else
    bad "crypto-lib" "python module 'cryptography' missing — agent-vault cannot encrypt (pip install cryptography)" 0
  fi
else
  bad "python3" "python3 not found (snaptrim.py / html2text.py / routecache.py / agent-vault need it)" 1
fi

if command -v curl >/dev/null 2>&1; then ok "curl" "present (L0 fetch.sh)"
else bad "curl" "curl not found — L0 fetch.sh cannot run (L1 read is unaffected)" 0; fi

if command -v awk >/dev/null 2>&1; then ok "awk" "$(command -v awk)"
elif command -v mawk >/dev/null 2>&1; then warn "awk" "awk missing but mawk is present — pu-config links it; elapsed_s may be blank"
else bad "awk" "neither awk nor mawk — elapsed_s stays blank (bootstrap installs mawk)" 0; fi

# --- process slots (P-56, na9 17차 2026-12-01) ------------------------------
# A host that is out of process slots (RLIMIT_NPROC) fails a launch with
# "pthread_create: Resource temporarily unavailable" or "Cannot fork", and the
# command that was running answers F-NET / F-JS — which reads like a defect of
# this tree. The two numbers are this uid's thread count and the Max processes
# limit; the rule that turns them into a verdict lives in bin/procs-budget.mjs,
# so nothing here decides a threshold. Never a critical failure: a busy host is
# a condition to report, not a broken install.
if command -v node >/dev/null 2>&1 && [ -f "$HERE/procs-budget.mjs" ]; then
  PROC_LINE="$(node "$HERE/procs-budget.mjs" --doctor 2>/dev/null || true)"
  PROC_LEVEL="$(printf '%s' "$PROC_LINE" | cut -f1 || true)"
  PROC_TEXT="$(printf '%s' "$PROC_LINE" | cut -f2- || true)"
  case "${PROC_LEVEL:-}" in
    PASS) ok "procs" "${PROC_TEXT:-process slots available}" ;;
    WARN) warn "procs" "${PROC_TEXT:-this host is tight on process slots}" ;;
    SKIP) skip "procs" "${PROC_TEXT:-not measurable on this host}" ;;
    *)    skip "procs" "the process budget could not be computed (bin/procs-budget.mjs)" ;;
  esac
else
  skip "procs" "node not found — the budget is computed by bin/procs-budget.mjs"
fi

# --- Chromium ---------------------------------------------------------------
CHROME_BIN=""
if CHROME_BIN="$(pu_resolve_chrome 2>/dev/null)" && [ -n "$CHROME_BIN" ]; then
  CHROME_VER="$(pu_chrome_full_version "$CHROME_BIN" 2>/dev/null)"
  if [ -n "$CHROME_VER" ]; then
    ok "chromium" "$CHROME_BIN (version $CHROME_VER)"
  else
    # A file that answers no version is not a working browser; before this it
    # printed "(version )" and counted as a pass.
    bad "chromium" "$CHROME_BIN does not report a version (wrong file, or missing shared libraries — run: python3 vendor/fetch_chrome_deps.py)" 1
  fi
else
  bad "chromium" "no Chromium binary — run pickle-bootstrap.sh (or set PICKLE_ULTRA_CHROME in config.env)" 1
fi

if [ "$OS" = "Linux" ] && [ -n "$CHROME_BIN" ]; then
  # A failed ldd (not a dynamic binary, loader missing, path wrong) prints no
  # "not found" lines, and grep -c then reported 0 — a PASS for a question that
  # was never answered. Check the exit status and the output first.
  LDD_RC=0
  LDD_OUT="$(LD_LIBRARY_PATH="$PU_TOOLS/chrome-deps/lib" ldd "$CHROME_BIN" 2>&1)" || LDD_RC=$?
  if [ "$LDD_RC" -ne 0 ] && [ -z "$LDD_OUT" ]; then
    bad "chromium-libs" "ldd failed on $CHROME_BIN (rc=$LDD_RC) — cannot verify shared libraries" 1
  elif printf '%s\n' "$LDD_OUT" | grep -qi 'not a dynamic executable'; then
    bad "chromium-libs" "$CHROME_BIN is not a dynamic executable — wrong file?" 1
  else
    MISSING="$(printf '%s\n' "$LDD_OUT" | grep -c 'not found' || true)"
    if [ "${MISSING:-0}" -eq 0 ]; then
      ok "chromium-libs" "all shared libraries resolve"
    else
      bad "chromium-libs" "$MISSING shared libraries missing — run: python3 vendor/fetch_chrome_deps.py" 1
    fi
  fi
else
  skip "chromium-libs" "not checked on $OS"
fi

if [ -x "$HERE/chrome-wrapper.sh" ]; then ok "chrome-wrapper" "$HERE/chrome-wrapper.sh"
else bad "chrome-wrapper" "not executable: $HERE/chrome-wrapper.sh" 1; fi

# --- directories ------------------------------------------------------------
for pair in "state:$PICKLE_ULTRA_STATE_DIR" "tmp:$PU_TMP"; do
  label="${pair%%:*}"; dir="${pair#*:}"
  if mkdir -p "$dir" 2>/dev/null && [ -w "$dir" ]; then
    probe="$dir/.doctor-probe-$$"
    if touch "$probe" 2>/dev/null; then rm -f "$probe"; ok "$label-dir" "$dir"; else bad "$label-dir" "not writable: $dir" 1; fi
  else
    bad "$label-dir" "cannot create or write: $dir" 1
  fi
done

# --- config -----------------------------------------------------------------
if [ -f "$PU_HOME/config.env" ]; then ok "config" "$PU_HOME/config.env present"
else skip "config" "no config.env — defaults apply (copy config.env.example if you need overrides)"; fi
# P-85 (na9 37차, 2026-12-02): "present" is not "applied". This file is SOURCED,
# so a line bash runs as a command used to kill every command with rc=127, a
# Windows line ending made `= "1"` miss, and a typo'd key was exported to
# nobody — silently. pu-config.sh names a line it could not apply (the runtime
# witness); the full rule (value shapes, \r, duplicates, a key this tree never
# reads) is bin/config-schema.mjs, and this block keeps no second copy of it.
CFG_PATH="$(pu_config_path)"
if [ ! -f "$CFG_PATH" ]; then
  : # the line above already said so
elif [ "${PU_CONFIG_STATUS:-}" = syntax ]; then
  bad "config-syntax" "$CFG_PATH is not valid shell, so NOTHING in it was applied (every setting is its default) — see the pu-config line above; fix it, then run this check again" 0
elif command -v node >/dev/null 2>&1 && [ -f "$HERE/config-schema.mjs" ]; then
  CFG_LINE="$(node "$HERE/config-schema.mjs" --tree "$PU_HOME" "$CFG_PATH" 2>/dev/null | head -1)"
  case "$CFG_LINE" in
    config=ok*) ok "config-values" "every line is applied (${CFG_LINE#config=ok })" ;;
    config=bad*) warn "config-values" "$CFG_LINE — a line there is not applied as written; name them: node bin/config-schema.mjs (no browser, exit 0)" ;;
    *) skip "config-values" "the checker answered '${CFG_LINE:-nothing}'" ;;
  esac
else
  skip "config-values" "node not found — the rule lives in bin/config-schema.mjs"
fi

# --- dist bundles ------------------------------------------------------------
# dist/ is what an install without esbuild runs, so "are the bundles there and
# built from what is in the tree now" is a real check — and the reason it fails is
# almost always that nobody knows the rebuild command. The source set is the one
# bin/build-dist.mjs recorded in dist/.sources.tsv (na9 28차 P-133, ported
# 2026-12-05); before that this loop compared one entry file per bundle by mtime,
# which is not what a bundle is and not what this tree's committed dist/ can prove.
# esbuild is never installed in this tree, so the command is only usable with a
# directory handed in: look for one first and print the command with it filled in.
DIST_ENTRIES="$(pu_dist_pairs | cut -d: -f1 | tr '\n' ' ')"
ESB_DIR=""
for cand in "${PU_ESBUILD_DIR:-}" "$PU_HOME/.tools/esbuild" "${XDG_CACHE_HOME:-$HOME/.cache}/pu-esbuild"; do
  [ -n "$cand" ] || continue
  if [ -f "$cand/node_modules/esbuild/lib/main.js" ]; then ESB_DIR="$cand"; break; fi
done
if [ -n "$ESB_DIR" ]; then
  REBUILD="PU_ESBUILD_DIR=$ESB_DIR node bin/build-dist.mjs"
else
  REBUILD="PU_ESBUILD_DIR=<dir with node_modules/esbuild> node bin/build-dist.mjs"
fi
DIST_MISSING=""; DIST_STALE=""; DIST_WHY=""; DIST_MODE="stamp"; DIST_EXTRA=""
# A bundle is stale when a file it was BUILT FROM changed — the build's own list,
# not the one entry line pu_dist_pairs names. The rule is pu_dist_stale() in
# pu-config.sh, shared with tests/test-dist-stamp.sh.
#
# The directory can also hold something no build wrote (P-135): a copy of an older
# bundle, a `.bak`. The bundle table does not name it, so no check covers it, yet a
# person can run it. That is said out loud (WARN) instead of leaving "6 bundles
# match" to be read as "this directory is fine".
dist_scan() {
  DIST_MISSING=""; DIST_STALE=""; DIST_WHY=""; DIST_MODE="stamp"; DIST_EXTRA=""
  local f __kind __why
  for f in $DIST_ENTRIES; do
    [ -s "$PU_HOME/dist/$f" ] || DIST_MISSING="$DIST_MISSING $f"
  done
  while IFS=$'\t' read -r __kind __why; do
    case "$__kind" in
      '#mode') DIST_MODE="${__why:-stamp}" ;;
      '') ;;
      *) DIST_STALE="$DIST_STALE $__kind"; [ -n "$__why" ] && [ -z "$DIST_WHY" ] && DIST_WHY="$__why" ;;
    esac
  done <<< "$(pu_dist_stale "$PU_HOME")"
  DIST_EXTRA="$(pu_dist_extra "$PU_HOME" | tr '\n' ' ')"
  [ -n "$DIST_EXTRA" ] && DIST_EXTRA="${DIST_EXTRA% }"
}
dist_scan
PU_DIST_COUNT="$(printf '%s\n' $DIST_ENTRIES | wc -l | tr -d ' ')"
# --rebuild-dist: rebuild the bundles here instead of only naming the command.
# esbuild is never installed in this tree; the rebuild runs only when a
# directory with esbuild is available, and a missing one is reported as SKIP
# with the exact command rather than leaving stale bundles behind.
dist_rebuild() {
  if [ -z "$ESB_DIR" ]; then
    skip "dist-rebuild" "no esbuild outside the tree — install one and rebuild: $REBUILD"
    return 0
  fi
  local log; log="$(mktemp "${TMPDIR:-/tmp}/pu-dist-XXXXXX.log")"
  if PU_ESBUILD_DIR="$ESB_DIR" node "$PU_HOME/bin/build-dist.mjs" > "$log" 2>&1; then
    # The sentence reports what the new stamp says, not what the build claimed:
    # a rebuild that leaves a bundle stale is still stale.
    dist_scan
    if [ -n "$DIST_STALE" ]; then
      bad "dist-rebuild" "rebuilt $PU_DIST_COUNT bundles and the stamp still disagrees:$DIST_STALE ($DIST_WHY) — log: $log"
      return 1
    fi
    ok "dist-rebuild" "rebuilt $PU_DIST_COUNT bundles from sources (esbuild: $ESB_DIR; the tree stays clean; stamp written)"
    DIST_MISSING=""; DIST_STALE=""
  else
    bad "dist-rebuild" "build-dist.mjs failed (log: $log; last line: $(tail -1 "$log" | cut -c1-160))"
    return 1
  fi
  rm -f "$log"
  return 0
}
if [ "$REBUILD_DIST" = 1 ]; then
  dist_rebuild
fi
if [ -n "$DIST_MISSING" ]; then
  warn "dist" "bundle(s) missing:$DIST_MISSING — build them with: $REBUILD"
elif [ -n "$DIST_STALE" ]; then
  warn "dist" "stale bundle(s):$DIST_STALE — ${DIST_WHY:-a file it was built from changed}$([ "$DIST_MODE" = entry ] && echo ' (no build stamp — entry files only)'); rebuild with: $REBUILD$([ -z "$ESB_DIR" ] && echo ' (esbuild must be installed outside this tree; nothing is added to it)')"
elif [ "$DIST_MODE" = badstamp ]; then
  warn "dist" "build stamp not understood ($(pu_dist_stamp "$PU_HOME")) — freshness is unknown, not fine; rebuild with: $REBUILD"
elif [ -n "$DIST_EXTRA" ]; then
  warn "dist" "$PU_DIST_COUNT bundles match the files they were built from, but dist/ also holds file(s) this build did not write:$DIST_EXTRA — the bundle table does not name them, so no check covers them and a person can still run them; remove them or rebuild with: $REBUILD"
elif [ "$DIST_MODE" = entry ]; then
  ok "dist" "$PU_DIST_COUNT bundles present and newer than their entry files — no build stamp, so the other files in each bundle were not checked (a rebuild records them)${ESB_DIR:+ (rebuild: $REBUILD)}"
else
  ok "dist" "$PU_DIST_COUNT bundles match the files they were built from${ESB_DIR:+ (rebuild: $REBUILD)}"
  # `--smoke` checks dist freshness but never rebuilds it: a smoke check must not
  # change the tree it is checking. The rebuild is opt-in and costs under a
  # second when esbuild is present.
  [ -n "$ESB_DIR" ] && [ "$REBUILD_DIST" = 0 ] && \
    info "dist-hint" "esbuild found at $ESB_DIR — add --rebuild-dist to rebuild; --smoke stays read-only"
fi

# --- vault layout (modes only, no values) -----------------------------------
# A failed stat used to fall back to the expected value (${M:-700}), so a vault
# whose permissions could not be read was reported as a pass. Unreadable is a
# failure to answer, not an answer: it is reported below instead.
mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null; }
VROOT="$PU_HOME/agent-vault"
. "$HERE/vault-probe.sh" 2>/dev/null || true
. "$HERE/vault-perms.sh" 2>/dev/null || true
vq() {
  local v
  v="$(pu_perm_verdict "${1:-}" "${2:-data}" 2>/dev/null)"
  [ -n "$v" ] || v=unknown
  printf '%s\n' "$v"
}
if [ -d "$VROOT/keys" ] || [ -d "$VROOT/entries" ]; then
  VBAD=""; VWARN=""; VUNKNOWN=""; VCRIT=0
  for d in "$VROOT/keys" "$VROOT/entries"; do
    [ -d "$d" ] || continue
    M="$(mode_of "$d")"
    if [ -z "$M" ]; then VUNKNOWN="$VUNKNOWN $d"; continue; fi
    case "$(vq "$M" dir)" in
      ok) ;;
      exposed)      VBAD="$VBAD $d=$M(readable by others)" ;;
      not_writable) VBAD="$VBAD $d=$M(owner cannot write)" ;;
      odd)          VWARN="$VWARN $d=$M(owner-only, not 700)" ;;
      *)            VBAD="$VBAD $d=$M(no rule)" ;;
    esac
  done
  # The key decrypts every entry: readable by anyone else is critical.
  for f in "$VROOT/keys/vault.key"; do
    [ -f "$f" ] || continue
    M="$(mode_of "$f")"
    if [ -z "$M" ]; then VUNKNOWN="$VUNKNOWN $f"; VCRIT=1; continue; fi
    case "$(vq "$M" key)" in
      ok) ;;
      exposed)    VBAD="$VBAD $f=$M(readable by others)"; VCRIT=1 ;;
      unreadable) VBAD="$VBAD $f=$M(owner cannot read it)"; VCRIT=1 ;;
      odd)        VWARN="$VWARN $f=$M(owner-only, not 600/400)" ;;
      *)          VBAD="$VBAD $f=$M(no rule)"; VCRIT=1 ;;
    esac
  done
  for f in "$VROOT/meta.json" "$VROOT"/entries/*.enc; do
    [ -f "$f" ] || continue
    M="$(mode_of "$f")"
    if [ -z "$M" ]; then VUNKNOWN="$VUNKNOWN $f"; continue; fi
    case "$(vq "$M" data)" in
      ok) ;;
      exposed)    VWARN="$VWARN $f=$M(readable by others)" ;;
      unreadable) VWARN="$VWARN $f=$M(owner cannot read it)" ;;
      *)          VWARN="$VWARN $f=$M(not 600/400)" ;;
    esac
  done
  if [ -n "$VBAD" ] || [ -n "$VUNKNOWN" ]; then
    bad "vault" "wrong or unreadable permissions:${VBAD}${VUNKNOWN:+ unreadable:$VUNKNOWN}${VWARN:+ also:$VWARN} — fix: chmod 700 agent-vault/keys agent-vault/entries && chmod 600 agent-vault/keys/vault.key agent-vault/meta.json agent-vault/entries/*.enc (400 is also accepted on files — read-only is not a fault)" "$VCRIT"
  elif [ -n "$VWARN" ]; then
    warn "vault" "file modes worth a look:${VWARN} — chmod 600 agent-vault/meta.json agent-vault/entries/*.enc"
  else
    ok "vault" "keys/ and entries/ 700, key/meta/entries 600 (400 accepted)"
  fi
else
  skip "vault" "not initialized yet — python3 agent-vault/vault.py init"
fi

# --- vault RUNNABLE (P-30) ---------------------------------------------------
VSCRIPT="$PU_HOME/agent-vault/vault.py"
if [ ! -f "$VSCRIPT" ]; then
  skip "vault-runnable" "agent-vault/vault.py not present"
elif [ ! -d "$VROOT/keys" ] && [ ! -d "$VROOT/entries" ]; then
  skip "vault-runnable" "vault not initialized yet (see the vault line)"
elif ! command -v python3 >/dev/null 2>&1; then
  skip "vault-runnable" "no python3 (the vault is a python tool)"
else
  VPROBE="$(pu_vault_probe python3 "$VSCRIPT" 20)"
  case "$VPROBE" in
    ok) ok "vault-runnable" "vault.py list runs (stdout discarded — an existence check would not have caught an import that dies at run time)" ;;
    ok:retried) ok "vault-runnable" "vault.py list runs only after clearing PYTHONNOUSERSITE — a user-site install is hidden from the environment that runs the vault (unset it there)" ;;
    missing:*) bad "vault-runnable" "python module '${VPROBE#missing:}' is missing — every vault command will fail (pip install ${VPROBE#missing:})" 0 ;;
    fail:*) bad "vault-runnable" "vault.py list failed: ${VPROBE#fail:}" 0 ;;
    *) warn "vault-runnable" "vault probe answered '$VPROBE'" ;;
  esac
fi

# --- intake plugin (P-30) ---------------------------------------------------
# How a password gets here at all: a private sheet (A, the recommended path) or
# the local form (B). Counts, paths and "configured yes/no" only — never a sheet
# id, title, range or any value.
ICFG_PATH="${PU_CONFIG_FILE:-${PU_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/pickle-ultra}/config.json}"
ISHEET="$(pu_intake_sheet_configured "$ICFG_PATH" 2>/dev/null || echo no)"
IPATH="$(pu_intake_path "$PU_HOME" "$ISHEET" 2>/dev/null || echo none)"
GOG_BIN="${PU_GOG:-gog}"
GOG_STATE="none"; command -v "$GOG_BIN" >/dev/null 2>&1 && GOG_STATE="$GOG_BIN"
case "$IPATH" in
  A) ok "intake" "path=A sheet=$ISHEET connector=$GOG_STATE (a sheet id, title or value is never printed here)" ;;
  B) ok "intake" "path=B sheet=$ISHEET connector=$GOG_STATE — the local form is what a password handover uses" ;;
  *) warn "intake" "path=unset — no way to hand over a password (extensions/vault-intake is missing)" ;;
esac

# --- outbound network -------------------------------------------------------
HTTP=$(curl -sS -o /dev/null -m 10 -w '%{http_code}' https://example.com 2>/dev/null)
case "$HTTP" in
  2*|3*) ok "network" "https://example.com answered $HTTP" ;;
  "") warn "network" "no answer from example.com — read/chain tests will fail until outbound HTTPS works" ;;
  *) warn "network" "example.com answered $HTTP — outbound HTTPS is filtered here" ;;
esac

# --- optional smoke ---------------------------------------------------------
if [ "$SMOKE" = 1 ]; then
  SMOKE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pu-doctor-XXXXXX" 2>/dev/null || mktemp -d)"
  printf 'const t = await taskSpace("doctor-smoke");\nconst p = await t.newPage();\nconst v = await p.evaluate(() => 21 * 2);\nawait t.finish({ keep: [] });\nconsole.log("doctor-smoke-eval=" + v);\n' > "$SMOKE_DIR/smoke.js"
  OUT="$(PICKLE_ULTRA_STATE_DIR="$SMOKE_DIR/state" PICKLE_ULTRA_PROFILE="$SMOKE_DIR/profile" \
         timeout 90 node "$HERE/cdp-client.mjs" < "$SMOKE_DIR/smoke.js" 2> "$SMOKE_DIR/smoke.err")"
  SRC=$?
  PICKLE_ULTRA_STATE_DIR="$SMOKE_DIR/state" timeout 15 node "$HERE/cdp-client.mjs" --stop >/dev/null 2>&1 || true
  if [ "$SRC" = 0 ] && printf '%s' "$OUT" | grep -q 'doctor-smoke-eval=42'; then
    ok "smoke" "temporary daemon eval round-trip OK (42), stopped"
    # --stop returns before the daemon has unlinked its socket/pid and its
    # Chromium children have finished writing their profile; removing the tree
    # right away left "Directory not empty" behind. Wait, then retry the removal.
    for _i in $(seq 1 40); do
      [ -d "$SMOKE_DIR/state" ] && [ -e "$SMOKE_DIR/state/cdp-daemon.pid" ] || break
      sleep 0.25
    done
    for _i in $(seq 1 10); do
      rm -rf "$SMOKE_DIR" 2>/dev/null && [ ! -e "$SMOKE_DIR" ] && break
      sleep 0.5
    done
    [ -e "$SMOKE_DIR" ] && echo "doctor: left $SMOKE_DIR in place (a Chromium child may still hold it) — harmless, remove it later"
  else
    echo "--- smoke log (last 20 lines of $SMOKE_DIR/smoke.err) ---"
    tail -20 "$SMOKE_DIR/smoke.err" 2>/dev/null || true
    [ -f "$SMOKE_DIR/state/cdp-daemon.log" ] && { echo "--- daemon log ---"; tail -20 "$SMOKE_DIR/state/cdp-daemon.log"; }
    bad "smoke" "daemon round-trip failed (rc=$SRC) — logs kept under $SMOKE_DIR" 1
  fi
else
  skip "smoke" "not requested (--smoke boots a throwaway daemon)"
fi

echo "----"
echo "doctor: PASS=$NPASS FAIL=$NFAIL WARN=$NWARN SKIP=$NSKIP critical-failures=$NCRIT"
[ "$NCRIT" = 0 ]
