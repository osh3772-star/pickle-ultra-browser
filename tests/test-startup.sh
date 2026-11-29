#!/usr/bin/env bash
# test-startup.sh — the four start-up optimisations, each checked as a
# behaviour rather than a stopwatch (2026-11-29).
#
#   bash tests/test-startup.sh
#
# What is checked:
#   * Chromium version cache: the binary is asked once per (path, mtime, size)
#     and not again — a fake binary counts its own invocations — a rebuilt
#     binary (new mtime) is asked again, and a failed answer is not cached.
#   * The daemon passes the start-up flags and PU_CHROME_ARGS to Chromium: read
#     from the live process command line, not from the source.
#   * PICKLE_ULTRA_EPHEMERAL=1 uses a throwaway profile outside the tree, says
#     so in `run.sh status`, leaves no persistent profile behind, and removes
#     the directory on `run.sh stop`.
#
# A tight process limit (this container: ulimit -u 256) can make Chromium fail
# to launch with "pthread_create: Resource temporarily unavailable" while a
# previous suite's browser is still shutting down. The browser checks retry and
# report SKIP, not FAIL, when that is what happened: it is the host, not the
# code (the same rule test-daemon-guard.sh follows).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="$(dirname "$HERE")"
. "$TREE/bin/pu-config.sh"
NODE="$(pu_node || true)"
[ -n "$NODE" ] || { echo "test-startup: node not found" >&2; exit 1; }

T="$(mktemp -d "${TMPDIR:-/tmp}/startup-XXXXXX")" || exit 1
SRV_PID=""
cleanup() {
  for d in "$T"/state-*; do
    [ -d "$d" ] || continue
    PICKLE_ULTRA_STATE_DIR="$d" bash "$TREE/bin/run.sh" stop >/dev/null 2>&1
  done
  [ -n "$SRV_PID" ] && kill "$SRV_PID" 2>/dev/null || true
  [ -n "$SRV_PID" ] && wait "$SRV_PID" 2>/dev/null || true
  rm -rf "$T" || true
}
trap cleanup EXIT

NP=0; NF=0; NS=0
ok() { NP=$((NP+1)); printf 'PASS  %-26s %s\n' "$1" "$2"; }
no() { NF=$((NF+1)); printf 'FAIL  %-26s %s\n' "$1" "$2"; }
sk() { NS=$((NS+1)); printf 'SKIP  %-26s %s\n' "$1" "$2"; }

# --- 1. version cache -------------------------------------------------------
# A stand-in binary: prints a version and records every invocation.
FAKE="$T/fake-chrome"
cat > "$FAKE" <<'SH'
#!/usr/bin/env bash
echo "call" >> "$FAKE_CALLS"
echo "Chromium 159.0.8154.6 Built on Ubuntu"
SH
chmod +x "$FAKE"
export FAKE_CALLS="$T/calls.txt"
: > "$FAKE_CALLS"
CACHE_STATE="$T/state-version"
calls() { if [ -f "$FAKE_CALLS" ]; then grep -c . "$FAKE_CALLS"; else echo 0; fi; }

v1=$(PICKLE_ULTRA_STATE_DIR="$CACHE_STATE" bash -c '. "$1/bin/pu-config.sh"; pu_chrome_full_version "$2"' _ "$TREE" "$FAKE")
v2=$(PICKLE_ULTRA_STATE_DIR="$CACHE_STATE" bash -c '. "$1/bin/pu-config.sh"; pu_chrome_full_version "$2"' _ "$TREE" "$FAKE")
n=$(calls)
if [ "$v1" = "159.0.8154.6" ] && [ "$v2" = "$v1" ] && [ "$n" = "1" ]; then
  ok version-cache "asked once for two calls ($n call, $v2)"
else
  no version-cache "v1=$v1 v2=$v2 calls=$n"
fi

# a rebuilt binary (mtime changes) must be asked again
sleep 1; touch "$FAKE"
v3=$(PICKLE_ULTRA_STATE_DIR="$CACHE_STATE" bash -c '. "$1/bin/pu-config.sh"; pu_chrome_full_version "$2"' _ "$TREE" "$FAKE")
n=$(calls)
if [ "$v3" = "159.0.8154.6" ] && [ "$n" = "2" ]; then
  ok version-cache-rebuild "asked again after mtime change ($n calls)"
else
  no version-cache-rebuild "v3=$v3 calls=$n"
fi

# a failed answer is not cached as success
BROKEN="$T/broken-chrome"; printf '#!/bin/sh\nexit 1\n' > "$BROKEN"; chmod +x "$BROKEN"
b=$(PICKLE_ULTRA_STATE_DIR="$CACHE_STATE" bash -c '. "$1/bin/pu-config.sh"; pu_chrome_full_version "$2"' _ "$TREE" "$BROKEN")
[ -z "$b" ] && ok version-cache-fail "empty on failure, nothing cached" || no version-cache-fail "got '$b'"

if ! pu_resolve_chrome >/dev/null 2>&1; then
  echo "test-startup: no Chromium — skipping the profile/flag checks"
  echo "----"
  echo "test-startup: PASS=$NP FAIL=$NF SKIP=$NS"
  [ "$NF" -eq 0 ]
  exit $?
fi

"$NODE" "$HERE/http-server.mjs" --port 0 --port-file "$T/port" > "$T/server.log" 2>&1 &
SRV_PID=$!
for _ in $(seq 1 50); do [ -s "$T/port" ] && break; sleep 0.1; done
BASE="http://127.0.0.1:$(cat "$T/port")"

starved() { grep -qiE 'pthread_create|Resource temporarily' "$1/cdp-chrome.log" 2>/dev/null; }
stop_state() { PICKLE_ULTRA_STATE_DIR="$1" bash "$TREE/bin/run.sh" stop >/dev/null 2>&1; }
# read_with_retry <state> <profile> <extra env...> -> sets OUT, RC
read_with_retry() {
  local state="$1" profile="$2"; shift 2
  local i
  for i in 1 2 3; do
    # An empty profile means "not pinned": leave the variable unset so
    # pu-config/the daemon treat it as ephemeral rather than as a path "".
    if [ -n "$profile" ]; then
      OUT=$(env "$@" PICKLE_ULTRA_STATE_DIR="$state" PICKLE_ULTRA_PROFILE="$profile" \
        timeout 90 bash "$TREE/bin/run.sh" read "$BASE/normal" 2>&1); RC=$?
    else
      OUT=$(env -u PICKLE_ULTRA_PROFILE "$@" PICKLE_ULTRA_STATE_DIR="$state" \
        timeout 90 bash "$TREE/bin/run.sh" read "$BASE/normal" 2>&1); RC=$?
    fi
    [ $RC -eq 0 ] && return 0
    stop_state "$state"; sleep 2; rm -rf "$state"
  done
  return 1
}

# --- 2. start-up flags reach Chromium --------------------------------------
FLAG_STATE="$T/state-flags"
if read_with_retry "$FLAG_STATE" "$T/flags-profile" PU_CHROME_ARGS="--pu-test-flag=1"; then
  case "$OUT" in *status=ok*) ;; *) no flags-read "read ended without status=ok: $(printf '%s' "$OUT" | tail -1)" ;; esac
elif starved "$FLAG_STATE"; then
  sk flags-read "host starved chromium (EAGAIN)"
else
  no flags-read "read failed: $(printf '%s' "$OUT" | tail -1)"
fi
dpid=$(cat "$FLAG_STATE/cdp-daemon.pid" 2>/dev/null || true)
CHROME_CMDLINE=""
if [ -n "${dpid:-}" ] && [ -r "/proc/$dpid/task/$dpid/children" ]; then
  for c in $(cat "/proc/$dpid/task/$dpid/children" 2>/dev/null); do
    [ -r "/proc/$c/cmdline" ] || continue
    line=$(tr '\0' ' ' < "/proc/$c/cmdline")
    case "$line" in *--remote-debugging-port=*) CHROME_CMDLINE="$line" ;; esac
  done
fi
if [ -z "$CHROME_CMDLINE" ]; then
  sk flags-cmdline "no Chromium child of the daemon to inspect"
else
  miss=""
  for f in --disable-background-networking --disable-component-update --disable-sync --no-pings; do
    case "$CHROME_CMDLINE" in *"$f"*) ;; *) miss="$miss $f" ;; esac
  done
  [ -z "$miss" ] && ok flags-default "start-up flags on the command line" || no flags-default "missing:$miss"
  case "$CHROME_CMDLINE" in
    *--pu-test-flag=1*) ok flags-args "PU_CHROME_ARGS passed through" ;;
    *) no flags-args "PU_CHROME_ARGS not on the command line" ;;
  esac
fi
stop_state "$FLAG_STATE"

# --- 3. ephemeral profile ---------------------------------------------------
EPH_STATE="$T/state-eph"
if read_with_retry "$EPH_STATE" "" PICKLE_ULTRA_EPHEMERAL=1; then
  ok ephemeral-read "read ok with a throwaway profile"
elif starved "$EPH_STATE"; then
  sk ephemeral-read "host starved chromium (EAGAIN)"
else
  no ephemeral-read "read failed: $(printf '%s' "$OUT" | tail -1)"
fi
EPH_STATUS=$(env -u PICKLE_ULTRA_PROFILE PICKLE_ULTRA_EPHEMERAL=1 PICKLE_ULTRA_STATE_DIR="$EPH_STATE" \
  bash "$TREE/bin/run.sh" status 2>/dev/null | tail -1)
EPH_DIR=$(head -1 "$EPH_STATE/ephemeral-profile" 2>/dev/null || true)
case "$EPH_STATUS" in
  *'"ephemeral":true'*) ok ephemeral-status "status: ephemeral=true profile=$EPH_DIR" ;;
  *) no ephemeral-status "status=${EPH_STATUS:-none}" ;;
esac
case "$EPH_DIR" in
  */pu-ephemeral-*) ok ephemeral-outside-tree "profile at $EPH_DIR" ;;
  *) no ephemeral-outside-tree "unexpected profile path: ${EPH_DIR:-none}" ;;
esac
# the persistent profile is neither created nor touched by that run
if [ -d "$EPH_STATE/profile" ]; then
  no ephemeral-persistent-untouched "a persistent profile was created"
else
  ok ephemeral-persistent-untouched "no persistent profile created"
fi
stop_state "$EPH_STATE"
sleep 1
if [ -n "$EPH_DIR" ] && [ -e "$EPH_DIR" ]; then
  no ephemeral-cleanup "directory still there after stop: $EPH_DIR"
else
  ok ephemeral-cleanup "throwaway profile removed on stop"
fi
if [ -f "$EPH_STATE/ephemeral-profile" ]; then
  no ephemeral-pointer "pointer file left behind"
else
  ok ephemeral-pointer "pointer file cleared"
fi

echo "----"
echo "test-startup: PASS=$NP FAIL=$NF SKIP=$NS"
[ "$NF" -eq 0 ]
