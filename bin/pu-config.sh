# pu-config.sh — path resolution for Pickle Ultra Browser.
# Sourced by run.sh, chrome-wrapper.sh, fetch.sh, chain.sh, idle-stop.sh, doctor.sh.
# This build is a direct-egress tree: proxy, relay and NSS branches of the
# earlier harness build were removed. What is left is path resolution only —
# node / chromium / shared libraries, the state directory, and TMPDIR
# (kept inside the tree because /tmp is often a small tmpfs).
# shellcheck shell=bash

# This file lives in <tree>/bin/, and every script path is relative to it.
PU_BIN="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Tree root (<tree>/): config.env, .state/, docs/, README.md live here.
PU_HOME="$(dirname "$PU_BIN")"
# Parent of the tree. Default is the tree's parent directory.
PU_ROOT="${PU_ROOT:-$(dirname "$PU_HOME")}"
# Where node / awk / chrome-deps live (pickle-bootstrap.sh fills this in).
PU_TOOLS="${PU_TOOLS:-$PU_HOME/.tools}"

# --- config.env --------------------------------------------------------------
# The tree's one SOURCED file, and until P-85 (na9 37차, 2026-12-02) the only
# settings file applied with no witness at all. Measured on this tree
# (2026-12-03) before the change:
#
#   * `PICKLE_ULTRA_HEADLESS = 1` (spaces around `=`) is valid shell, so bash ran
#     a command named PICKLE_ULTRA_HEADLESS. run.sh sources this file under
#     `set -e`, so EVERY command died with rc=127 and one line of bash's text;
#     the line the author wrote never set anything.
#   * A file edited on Windows keeps a trailing \r, so `PICKLE_ULTRA_EPHEMERAL=1`
#     became "1\r" and every `[ "$x" = "1" ]` in the tree read it as off.
#   * A typo'd key was exported by `set -a` and read by nobody.
#
# Three rules, and each answer has exactly one home:
#   * a line that is not KEY=VALUE is NAMED here (the runtime witness) and again
#     by bin/config-schema.mjs (the full rule: value shapes, \r, duplicates, a
#     key this tree never reads). doctor and the tests read that same module.
#   * a file bash cannot parse is NOT sourced — half a file is worse than none,
#     and "nothing was applied" cannot be mistaken for "applied".
#   * otherwise it is sourced exactly as before, with `set -e` suspended for the
#     source only: one unusable line must not kill the command that merely
#     wanted its settings (before this, it did).
#
# PU_CONFIG_SKIP_CHECK=1 turns the checks off (a benchmark may not want them).
pu_config_path() { printf '%s/config.env' "$PU_HOME"; }

# The first line that is not an assignment, or nothing. Pure bash: no fork per
# line, and it works when node is missing (diagnosis must not need the runtime).
pu_config_badline() { # <file> -> "<n>" | ""
  local n=0 line rest
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line="${line%$'\r'}"
    rest="${line#"${line%%[![:space:]]*}"}"
    case "$rest" in ''|'#'*) continue ;; esac
    case "$rest" in
      export[[:space:]]*) rest="${rest#export}"; rest="${rest#"${rest%%[![:space:]]*}"}" ;;
    esac
    if ! [[ $rest =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then printf '%s\n' "$n"; return 0; fi
  done < "$1"
  return 0
}

# The first assignment line that ends with a carriage return (a file edited on
# Windows). It is applied — `= "1"` just never matches afterwards.
pu_config_crlf() { # <file> -> "<n>" | ""
  local n=0 line
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "$line" in
      *$'\r') case "${line%$'\r'}" in ''|'#'*) ;; *) printf '%s\n' "$n"; return 0 ;; esac ;;
    esac
  done < "$1"
  return 0
}

PU_CONFIG_STATUS=""
if [ -f "$PU_HOME/config.env" ] && [ "${PU_CONFIG_SKIP_CHECK:-0}" != 1 ]; then
  __pu_cfg="$(pu_config_path)"
  __pu_bad="$(pu_config_badline "$__pu_cfg")"
  __pu_crlf="$(pu_config_crlf "$__pu_cfg")"
  if ! bash -n "$__pu_cfg" 2>/dev/null; then
    # `|| true`: with pipefail on (run.sh sets it) the pipeline carries bash -n's
    # exit 2, and a failing command substitution would abort the caller here.
    __pu_why="$(bash -n "$__pu_cfg" 2>&1 >/dev/null | head -1 | sed 's/^[^:]*: //' || true)"
    PU_CONFIG_STATUS="syntax"
    export PU_CONFIG_STATUS
    printf 'pu-config: config.env is not valid shell (%s) — the file was NOT applied: every setting in it is its default. Fix it, then: bash bin/doctor.sh\n' "${__pu_why:-syntax error}" >&2
  else
    PU_CONFIG_STATUS="ok"
    if [ -n "$__pu_bad" ]; then
      PU_CONFIG_STATUS="badline:$__pu_bad"
      printf 'pu-config: config.env:%s is not a KEY=VALUE line — bash runs it as a command, so it sets nothing (the rest of the file still applies). Fix it, then: bash bin/doctor.sh\n' "$__pu_bad" >&2
    fi
    if [ -n "$__pu_crlf" ]; then
      if [ "$PU_CONFIG_STATUS" = ok ]; then PU_CONFIG_STATUS="crlf:$__pu_crlf"; fi
      printf 'pu-config: config.env:%s ends with a carriage return (a file edited on Windows) — the value keeps a trailing \\r, so comparisons like "= 1" miss it. Convert the file to LF line endings.\n' "$__pu_crlf" >&2
    fi
    export PU_CONFIG_STATUS
    __pu_had_e=0
    case "$-" in *e*) __pu_had_e=1 ;; esac
    if [ "$__pu_had_e" = 1 ]; then set +e; fi
    set -a
    . "$__pu_cfg"
    __pu_rc=$?
    set +a
    if [ "$__pu_had_e" = 1 ]; then set -e; fi
    if [ "$__pu_rc" != 0 ] && [ -z "$__pu_bad" ]; then
      printf 'pu-config: config.env: the last line applied returned status %s (see the line above) — the rest of the file was applied\n' "$__pu_rc" >&2
    fi
  fi
elif [ -f "$PU_HOME/config.env" ]; then
  set -a; . "$PU_HOME/config.env"; set +a
fi

export PATH="$PU_TOOLS/node/bin:$PU_TOOLS/bin:$PATH"
# No node warning here: run.sh warns for itself (see "node missing" there).
# The intake plugin (extensions/vault-intake/*.mjs) needs node; it asks this
# helper rather than assuming PATH, so a tree with node in $PU_TOOLS still works
# from a shell that did not inherit this PATH.
pu_node() {
  local c
  for c in "${PU_NODE:-}" "${PICKLE_ULTRA_NODE:-}"; do
    [ -n "$c" ] && [ -x "$c" ] && { printf '%s\n' "$c"; return 0; }
  done
  c="$(command -v node 2>/dev/null || true)"
  [ -n "$c" ] && [ -x "$c" ] && { printf '%s\n' "$c"; return 0; }
  c="$PU_TOOLS/node/bin/node"
  [ -x "$c" ] && { printf '%s\n' "$c"; return 0; }
  return 1
}

# awk is used for elapsed_s. Some slim images ship mawk without the awk name;
# link it into $PU_TOOLS/bin once instead of failing every timing call.
if ! command -v awk >/dev/null 2>&1; then
  if command -v mawk >/dev/null 2>&1 && mkdir -p "$PU_TOOLS/bin" 2>/dev/null; then
    [ -e "$PU_TOOLS/bin/awk" ] || ln -s "$(command -v mawk)" "$PU_TOOLS/bin/awk" 2>/dev/null || true
    command -v awk >/dev/null 2>&1 || export PATH="$PU_TOOLS/bin:$PATH"
  fi
fi

# --- ephemeral profile base ------------------------------------------------
# A one-off lookup has nothing worth keeping, and a profile outside a tmpfs
# starts Chromium much slower (measured 2026-11-29 on a virtiofs tree: 2.1s from
# launch to a live DevTools endpoint from a fresh profile, 0.85s on /tmp). Pick
# the candidate with the most free space that still clears the floor, because
# /dev/shm is usually the small one (64MB here). The daemon removes the
# directory it creates; nothing here is persistent. Defined before the
# directory block below because that block calls it while sourcing.
pu_ephemeral_root() {
  local min="${PU_EPHEMERAL_MIN_MB:-96}" best="" best_mb=0 base avail
  for base in "${PICKLE_ULTRA_EPHEMERAL_ROOT:-}" /dev/shm /tmp; do
    [ -n "$base" ] && [ -d "$base" ] && [ -w "$base" ] || continue
    avail=$(df -Pk "$base" 2>/dev/null | awk 'NR==2{print int($4/1024)}')
    [ -n "${avail:-}" ] || avail=0
    if [ "$avail" -ge "$min" ] && [ "$avail" -gt "$best_mb" ]; then best="$base"; best_mb="$avail"; fi
  done
  [ -n "$best" ] || return 1
  printf '%s\n' "$best"
}

# --- directories -----------------------------------------------------------
# State (socket, pid, logs, profile) lives in <tree>/.state/. Nothing secret
# is stored here — it is runtime output only.
PICKLE_ULTRA_STATE_DIR="${PICKLE_ULTRA_STATE_DIR:-$PU_HOME/.state}"
# Profile: the persistent one (cookies, sessions) unless the caller asks for a
# throwaway. PICKLE_ULTRA_EPHEMERAL=1 leaves PICKLE_ULTRA_PROFILE unset on
# purpose: the abstract directory is created and removed by the daemon itself
# (one per daemon, not one per shell call), so pu_ephemeral_root() only picks
# the base here. See cdp-daemon.mjs (ephemeral profile).
if [ "${PICKLE_ULTRA_EPHEMERAL:-}" = "1" ] && [ -z "${PICKLE_ULTRA_PROFILE:-}" ]; then
  PICKLE_ULTRA_EPHEMERAL_ROOT="$(pu_ephemeral_root 2>/dev/null || true)"
  [ -n "$PICKLE_ULTRA_EPHEMERAL_ROOT" ] && export PICKLE_ULTRA_EPHEMERAL_ROOT
else
  PICKLE_ULTRA_PROFILE="${PICKLE_ULTRA_PROFILE:-$PICKLE_ULTRA_STATE_DIR/profile}"
fi
PU_TMP="${PU_TMP:-$PU_HOME/.tmp}"
mkdir -p "$PICKLE_ULTRA_STATE_DIR" "$PU_TMP" 2>/dev/null || true
export TMPDIR="$PU_TMP"
export PICKLE_ULTRA_STATE_DIR PICKLE_ULTRA_PROFILE
# Tree root as the intake tooling sees it; the local intake form lives here
# (inbox.tsv / inbox.csv, mode 0600, git-ignored).
export PICKLE_ULTRA_HOME="${PICKLE_ULTRA_HOME:-$PU_HOME}"
# Chain route cache (runtime state, L1 results only).
export PU_ROUTE_CACHE="${PU_ROUTE_CACHE:-$PICKLE_ULTRA_STATE_DIR/route-cache.json}"

# --- shared libraries ------------------------------------------------------
# Chromium needs libnss3/libnspr4 and friends that a slim image may lack.
# vendor/fetch_chrome_deps.py extracts them (no root) into $PU_TOOLS/chrome-deps/lib.
if [ -d "$PU_TOOLS/chrome-deps/lib" ]; then
  export LD_LIBRARY_PATH="$PU_TOOLS/chrome-deps/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi

# --- Chromium binary -------------------------------------------------------
# PICKLE_ULTRA_CHROME (config.env) > CHROME_BIN env > Playwright cache
# (PLAYWRIGHT_BROWSERS_PATH > $HOME/.cache/ms-playwright > $PU_ROOT/.cache/ms-playwright)
# > PATH. If several exist, the newest revision wins. On failure the attempted
# paths go to stderr.
pu_resolve_chrome() {
  local c d root
  for c in "${PICKLE_ULTRA_CHROME:-}" "${CHROME_BIN:-}"; do
    if [ -n "$c" ] && [ -x "$c" ]; then printf '%s\n' "$c"; return 0; fi
  done
  local roots=()
  [ -n "${PLAYWRIGHT_BROWSERS_PATH:-}" ] && roots+=("$PLAYWRIGHT_BROWSERS_PATH")
  roots+=("$HOME/.cache/ms-playwright" "$PU_ROOT/.cache/ms-playwright")
  for root in "${roots[@]}"; do
    [ -d "$root" ] || continue
    c=$(ls -d "$root"/chromium-*/chrome-linux*/chrome 2>/dev/null | sort -V | tail -1)
    if [ -n "$c" ] && [ -x "$c" ]; then printf '%s\n' "$c"; return 0; fi
    c=$(ls -d "$root"/chromium_headless_shell-*/chrome-linux*/headless_shell 2>/dev/null | sort -V | tail -1)
    if [ -n "$c" ] && [ -x "$c" ]; then printf '%s\n' "$c"; return 0; fi
  done
  for c in google-chrome-stable google-chrome chromium chromium-browser chrome; do
    if command -v "$c" >/dev/null 2>&1; then command -v "$c"; return 0; fi
  done
  {
    echo "pu-config: no Chromium binary found. Attempted paths:"
    echo "  - \$PICKLE_ULTRA_CHROME / \$CHROME_BIN (missing or not executable)"
    echo "  - Playwright cache: ${roots[*]}"
    echo "  - PATH"
    echo "Fix: bash pickle-bootstrap.sh (or set PICKLE_ULTRA_CHROME=<path> in config.env)"
  } >&2
  return 1
}

# --- Chromium version, cached ----------------------------------------------
# `chrome --version` costs a full process start (~140ms measured 2026-11-29)
# and run.sh asked for it on every call — the wrapper asked again at launch, so
# even a warm read paid it twice (~270ms of a 1.33s read). The answer changes
# only when the binary does, so it is cached in the state dir, keyed by the
# binary's path, mtime and size. A missing/renamed/rebuilt binary misses the
# cache and is asked again; no stamp (unreadable) means no cache at all.
pu_file_stamp() { stat -c '%Y:%s' "$1" 2>/dev/null || stat -f '%m:%z' "$1" 2>/dev/null; }
pu_chrome_version_cache() { printf '%s/chrome-version' "${PICKLE_ULTRA_STATE_DIR:-$PU_HOME/.state}"; }

# Full Chromium version ("159.0.8154.6"); empty on failure.
pu_chrome_full_version() {
  local bin="${1:-}" key="" cache cv="" ck="" out tmp
  [ -n "$bin" ] || return 0
  local stamp; stamp="$(pu_file_stamp "$bin" || true)"
  [ -n "$stamp" ] && key="$bin|$stamp"
  cache="$(pu_chrome_version_cache)"
  if [ -n "$key" ] && [ -r "$cache" ]; then
    { IFS= read -r cv; IFS= read -r ck; } < "$cache" 2>/dev/null || true
    if [ -n "${cv:-}" ] && [ "${ck:-}" = "$key" ]; then printf '%s\n' "$cv"; return 0; fi
  fi
  out=$("$bin" --version 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+){3}' | head -1)
  [ -n "$out" ] || return 0
  if [ -n "$key" ] && mkdir -p "$(dirname "$cache")" 2>/dev/null; then
    tmp="$cache.$$"
    # Written to a temp name and renamed: a concurrent run.sh must never read
    # half a cache file.
    if printf '%s\n%s\n' "$out" "$key" > "$tmp" 2>/dev/null; then
      mv -f "$tmp" "$cache" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
    fi
  fi
  printf '%s\n' "$out"
}

# ---- Where did the page land? (P-27) ----------------------------------------
# A response can end on a host nobody asked for: a consent wall, a country
# redirect, a forced mobile site, a login host. pu_landed_fields() names both
# hosts when they differ. It is a WARNING, never a refusal, and same-host
# navigation is never reported.
pu_url_host() { # url -> hostname (lowercased, '' when there is none)
  python3 -c 'import sys
from urllib.parse import urlparse
try:
    print((urlparse(sys.argv[1]).hostname or "").lower())
except Exception:
    print("")' "$1"
}
pu_landed_fields() { # requested-url landing-url -> "" or " landed_elsewhere=1 from_host=… to_host=…"
  python3 -c 'import sys
from urllib.parse import urlparse
def host(u):
    try:
        return (urlparse(u).hostname or "").lower()
    except Exception:
        return ""
a, b = host(sys.argv[1]), host(sys.argv[2])
print("" if (not a or not b or a == b) else " landed_elsewhere=1 from_host=%s to_host=%s" % (a, b))' "$1" "${2:-}"
}

# ---- The document's own HTTP status (P-61, 2026-12-01) ----------------------
# The curl lane has always said `http=<code>` (bin/fetch.sh:26). The browser lane
# measured the same number — `performance.getEntriesByType('navigation')[0]
# .responseStatus`, falling back to the daemon's Network.responseReceived of the
# main document (run.sh writes it into the probe as `http`) — and then used it
# only to PICK a verdict: 403/429/451 and some 503s become F-IP/F-RATE, and
# everything else falls through. So a site that answers 404 or 500 with a real
# error page (a normal-length one, e.g. Chrome-dev fixture /reload-missing) was
# read as the page's content and the line said `status=ok` with the site's
# "not here" text in the body. The number the detector used was never shown.
#
# The rule here is one place, so the lane and the tests agree:
#   * a status is only a status when it is an integer 100..599 (0/blank/garbage
#     means "not known", never a verdict about the page);
#   * the field is shown only for a site's ERROR answer (>= 400). A 2xx/3xx
#     document line stays byte-identical to what callers already parse, which is
#     the rule every added field in this tree has kept (P-45/P-46/P-52/P-58).
#   * the code names are the two the skill has documented since the beginning and
#     that no lane raised for a page: F-NOTFOUND (404/410) and F-SERVER (the rest
#     of 4xx/5xx). They are raised only when the caller asks (--fail-http).
# An empty file, a missing file, and a JSON that is not an object are all "not
# known" — a broken probe must never turn into a verdict about the site.
pu_http_status() { # probe.json -> a status in 100..599, else 0
  [ -f "${1:-}" ] || { printf '0\n'; return 0; }
  python3 -c 'import json,sys
TRY = (ValueError, TypeError)
try:
    d = json.load(open(sys.argv[1], encoding="utf-8", errors="replace"))
except Exception:
    print(0); sys.exit(0)
if not isinstance(d, dict):
    print(0); sys.exit(0)
v = d.get("http")
try:
    n = int(v)
except TRY:
    n = 0
print(n if 100 <= n <= 599 else 0)' "$1" 2>/dev/null || printf '0\n'
}
pu_http_fields() { # probe.json -> "" or " http=<n>" (a site error answer only)
  local st
  st=$(pu_http_status "${1:-}")
  case "${st:-}" in ''|*[!0-9]*) return 0 ;; esac
  [ "$st" -ge 400 ] || return 0
  printf ' http=%s' "$st"
  return 0
}
pu_http_code() { # status -> "" | F-NOTFOUND (404/410) | F-SERVER (rest of 4xx/5xx)
  case "${1:-}" in ''|*[!0-9]*) return 0 ;; esac
  [ "$1" -ge 400 ] || return 0
  case "$1" in 404|410) printf 'F-NOTFOUND' ;; *) printf 'F-SERVER' ;; esac
  return 0
}
pu_http_fails() { # status mode(off|all|4xx|5xx) -> exit 0 when the mode covers this status
  local st="${1:-0}" mode="${2:-off}"
  case "$st" in ''|*[!0-9]*) return 1 ;; esac
  [ "$st" -ge 400 ] || return 1
  case "$mode" in
    all) return 0 ;;
    4xx) [ "$st" -ge 400 ] && [ "$st" -le 499 ] && return 0 ;;
    5xx) [ "$st" -ge 500 ] && [ "$st" -le 599 ] && return 0 ;;
  esac
  return 1
}
pu_http_mode_ok() { # the --fail-http value a caller may pass (0 = known)
  case "${1:-}" in off|all|4xx|5xx) return 0 ;; esac
  return 1
}

# --- what a judgment line may show of a URL (P-87, na9 39차, ported 2026-12-03) ---
# The verdict line's `url=` is the page's real address (location.href), so it carries
# whatever the site put in it: a magic link's `?code=`, an OAuth redirect's
# `?access_token=`, a reset link's `?token=`, a signed download's `?sig=`. That line is
# the one README tells a caller to copy into its log, and the `state` family already
# refuses to print a cookie's name, value or domain — the URL was the one field outside
# that rule. Measured on this tree before the rule (2026-12-03): a landing on
# http://127.0.0.1:<port>/auth?code=SECRETVALUE123&state=xyz printed the code.
#
# The rule itself lives in ONE module, bin/url-mask.mjs (scheme/host/path and the
# order of parameters kept; a value becomes <masked> only when its NAME is a
# credential name; `masked=N` is appended when anything was hidden; a URL with
# nothing to hide comes back byte-identical). These helpers are the only shell
# entry, so a new verdict line inherits the rule by going through result_line().
#
#   pu_url_fields "<verdict tail>"  -> that tail, masked (used by result_line)
#   pu_url_lines                    -> stdin, one report line at a time (batch re-print)
#   pu_url_value "<bare url>"       -> the masked URL (a human line, no `url=` field)
# The `?`/`#`/`@` test skips the process for the common URL (no query, no fragment,
# no userinfo cannot hide anything), and every helper falls back to its input when
# node is missing — masking must never turn a line into an error.
pu_url_fields() {
  local s="${1:-}" out node
  [ -n "$s" ] || { printf '%s' "$s"; return 0; }
  case "$s" in *'?'*|*'#'*|*'@'*) ;; *) printf '%s' "$s"; return 0 ;; esac
  node="$(pu_node 2>/dev/null || true)"
  [ -n "$node" ] || { printf '%s' "$s"; return 0; }
  if out=$(printf '%s' "$s" | "$node" "$PU_BIN/url-mask.mjs" --fields 2>/dev/null); then
    [ -n "$out" ] && { printf '%s' "$out"; return 0; }
  fi
  printf '%s' "$s"
}
pu_url_lines() { # stdin -> stdout, each line masked on its own
  local node
  node="$(pu_node 2>/dev/null || true)"
  [ -n "$node" ] || { cat; return 0; }
  "$node" "$PU_BIN/url-mask.mjs" --lines 2>/dev/null || cat
}
pu_url_value() { # a bare URL (a human line, no `url=` field) -> the masked URL
  local s="${1:-}" out node
  [ -n "$s" ] || { printf '%s' "$s"; return 0; }
  case "$s" in *'?'*|*'#'*|*'@'*) ;; *) printf '%s' "$s"; return 0 ;; esac
  node="$(pu_node 2>/dev/null || true)"
  [ -n "$node" ] || { printf '%s' "$s"; return 0; }
  out=$("$node" "$PU_BIN/url-mask.mjs" --url "$s" 2>/dev/null) || out=""
  printf '%s' "${out:-$s}"
}
pu_url_token() { # a URL that becomes a `url=` field -> ONE token (P-181, na9 99차)
  # The verdict line is `name=value` tokens separated by whitespace, so a space in
  # the page's address ended the field and the masker never saw the rest — measured
  # 2026-12-10: pu_url_fields "url=http://e.com/a b?token=SECRET&x=1" printed the
  # credential in the clear. The token form is the URL's own (percent-escape of what
  # an address cannot carry raw; `%` untouched), so an ordinary address comes back
  # byte-identical and every existing line is unchanged. The rule lives in
  # bin/url-mask.mjs oneToken, beside the masker (one place for both).
  local s="${1:-}" out node
  [ -n "$s" ] || { printf '%s' "$s"; return 0; }
  case "$s" in *' '*|*$'\t'*|*$'\n'*|*$'\r'*|*'"'*|*'\\'*) ;; *) printf '%s' "$s"; return 0 ;; esac
  node="$(pu_node 2>/dev/null || true)"
  [ -n "$node" ] || { printf '%s' "$s"; return 0; }
  if out=$(printf '%s' "$s" | "$node" "$PU_BIN/url-mask.mjs" --token 2>/dev/null); then
    [ -n "$out" ] && { printf '%s' "$out"; return 0; }
  fi
  printf '%s' "$s"
}

# --- the bundles in dist/ (na9 28차 P-131/P-133/P-135, ported 2026-12-05) ------
# One table for the six programs the tree ships built: which bundle stands for
# which source. `doctor` asked "is this bundle older than the file it was built
# from?" with a hand-copied list of three (`vault-sheet.mjs`, `vault-form.mjs` and
# `intake-all.mjs` were in neither) while its own verdict line said "6 bundles
# present and newer than their sources" — measured on this tree 2026-12-05: a
# stale `dist/vault-sheet.mjs` read as PASS. A bundle that silently runs old code
# is worse than a missing one, so the claim and the check are now the same six
# lines. `tests/test-dist-stamp.sh` locks the list against `bin/build-dist.mjs`.
#   pu_dist_pairs          -> "<bundle>:<source>", one line per bundle
#   pu_dist_stamp [tree]   -> the stamp file the build writes
#   pu_dist_stale [tree]   -> "#mode stamp|entry|badstamp" then "<bundle>\t<why>"
#   pu_dist_extra [tree]   -> files in dist/ the bundle table does not name
#   pu_sha256 <file>       -> hex digest, or nothing when no tool here computes it
pu_dist_pairs() { # <bundle>:<source> — one line per bundle in dist/
  printf '%s\n' \
    'cdp-daemon.mjs:bin/cdp-daemon.mjs' \
    'cdp-client.mjs:bin/cdp-client.mjs' \
    'vault-intake.mjs:extensions/vault-intake/lib.mjs' \
    'vault-sheet.mjs:extensions/vault-intake/vault-sheet.mjs' \
    'vault-form.mjs:extensions/vault-intake/vault-form.mjs' \
    'intake-all.mjs:extensions/vault-intake/intake-all.mjs'
}

# `pu_dist_pairs` names ONE source per bundle, and a bundle is not one file:
# `dist/cdp-daemon.mjs` is built from the modules it imports (cdp-client helpers,
# extract-facts …) and `dist/vault-intake.mjs` from the four tools plus lib.mjs,
# while the table names one each. Changing one of the others left doctor saying
# "6 bundles present and newer than their sources" with the old code still in the
# bundle; and the comparison was an mtime, so a source restored from an older copy
# (git checkout, tar — this tree's dist/ is committed) read as fresh.
# `bin/build-dist.mjs` records, in `dist/.sources.tsv`, every file esbuild read for
# each bundle with the sha256 it read — the build's own answer, not a second
# hand-written list.
#
#   pu_dist_stale [tree]   prints "#mode stamp|entry|badstamp" and then one line
#                         per stale bundle: "<bundle>\t<why>"
#     stamp     the stamp was read; a bundle is stale when any file it was built
#               from changed ("changed: a b") or is gone ("missing: a"), and a
#               bundle with no row is named instead of assumed fresh
#     entry     there is no stamp (an older install, or no build yet): only the
#               pair table's entry file is compared, by mtime, and the caller is
#               told that is all that was checked
#     badstamp  a stamp exists but its format is not this one; nothing is claimed
#               fresh (the caller warns and names the rebuild)
pu_dist_stamp() { printf '%s\n' "${1:-${PU_HOME:-$(dirname "$PU_BIN")}}/dist/.sources.tsv"; }

pu_sha256() { # <file> — hex digest, or nothing when no tool here can compute it
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" 2>/dev/null | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1
  elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$1" 2>/dev/null | sed 's/.*= //'
  fi
}

pu_dist_stale() { # [tree] — see the rule above; one line per stale bundle
  local root="${1:-${PU_HOME:-$(dirname "$PU_BIN")}}"
  local stamp; stamp="$root/dist/.sources.tsv"
  local first="" pair b f path sha why chg miss
  if [ ! -f "$stamp" ]; then
    printf '#mode\tentry\n'
    for pair in $(pu_dist_pairs); do
      b="${pair%%:*}"; f="$root/${pair#*:}"
      [ -f "$f" ] && [ -f "$root/dist/$b" ] || continue
      [ "$f" -nt "$root/dist/$b" ] && printf '%s\tentry file is newer: %s\n' "$b" "${pair#*:}"
    done
    return 0
  fi
  IFS= read -r first < "$stamp" || first=""
  case "$first" in
    '# pu-dist-stamp 1') ;;
    *) printf '#mode\tbadstamp\n'; return 0 ;;
  esac
  printf '#mode\tstamp\n'
  declare -A WANT=() SEEN=() HASH=()
  while IFS=$'\t' read -r b path sha; do
    case "$b" in ''|'#'*) continue ;; esac
    [ -n "$path" ] || continue
    WANT["$b"]="${WANT[$b]:-}$path"$'\t'"$sha"$'\n'
    SEEN["$b"]=1
  done < "$stamp"
  for pair in $(pu_dist_pairs); do
    b="${pair%%:*}"
    if [ -z "${SEEN[$b]:-}" ]; then
      printf '%s\tno stamp row (built before the stamp existed) — rebuild\n' "$b"
      continue
    fi
    chg=""; miss=""
    while IFS=$'\t' read -r path sha; do
      [ -n "$path" ] || continue
      if [ ! -f "$root/$path" ]; then miss="${miss} ${path}"; continue; fi
      if [ -z "${HASH[$path]+set}" ]; then HASH["$path"]="$(pu_sha256 "$root/$path")"; fi
      [ "${HASH[$path]}" = "$sha" ] || chg="${chg} ${path}"
    done <<< "${WANT[$b]}"
    if [ -n "$chg" ] || [ -n "$miss" ]; then
      why=""
      [ -n "$chg" ] && why="changed:${chg}"
      [ -n "$miss" ] && why="${why}${why:+ }missing:${miss}"
      printf '%s\t%s\n' "$b" "$why"
    fi
  done
  return 0
}

# A file in dist/ that the bundle table does not name was written by no build, so
# no check covers it — yet a person can run it. doctor says so (WARN) instead of
# letting "6 bundles match" be read as "this directory is fine".
pu_dist_extra() { # [tree] — files in dist/ that the bundle table does not name
  local root="${1:-${PU_HOME:-$(dirname "$PU_BIN")}}"
  local pairs=" $(pu_dist_pairs | cut -d: -f1 | tr '\n' ' ') " f b
  [ -d "$root/dist" ] || return 0
  for f in "$root"/dist/* "$root"/dist/.[!.]*; do
    [ -f "$f" ] || continue
    b="$(basename "$f")"
    case "$b" in .sources.tsv) continue ;; esac
    case "$pairs" in *" $b "*) continue ;; esac
    printf '%s\n' "$b"
  done
}
