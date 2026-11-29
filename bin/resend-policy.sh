#!/usr/bin/env bash
# resend-policy.sh — "may this request be sent again?" (P-09)
#
# Sourced by bin/run.sh; pure functions, no side effects, so it can be tested on its
# own (tests/test-resend.sh). The rule it encodes:
#
#   * Nothing listened on the socket  → the request was never delivered. Retrying is
#     safe for every command, mutating or not. This is the old automatic retry, kept.
#   * The request was written but no `done` came back  → the daemon may or may not have
#     run it. A read may be repeated (idempotent); a click/type/press may NOT, because
#     the page would see it twice (two orders, two messages, two submissions). Such a
#     run ends as F-NET with outcome_unknown=1 — "it may have happened" — instead of
#     pretending either way.
#   * A client timeout (124) is not a lost response: the daemon is wedged and the next
#     command runs on a fresh one (wedge_recover), so no resend here.
#
# The distinction comes from bin/cdp-client.mjs, which prints:
#   connect-failed … request not delivered      before the write (ECONNREFUSED/ENOENT)
#   response-lost outcome_unknown=1 …           after the write, socket gone without done
#
# Why a lost response is possible at all: the daemon executes a script in its own
# process and answers on a unix socket. If it dies, is killed by the idle watchdog, or
# the caller's `timeout` fires between execution and the answer, the work is done and
# the answer is gone. Before this, run.sh re-sent every command in that window — so a
# click that opened an order was sent twice.

# pu_resend_decision <readonly|mutating> <rc> <stderr-text>
#   prints: done | retry:not_delivered | retry:readonly_lost |
#           no-retry:outcome_unknown | no-retry:timeout | no-retry:error
pu_resend_decision() {
  local mode="${1:-readonly}" rc="${2:-0}" text="${3:-}"
  if [ "$rc" -eq 0 ]; then printf 'done'; return 0; fi
  case "$text" in
    *outcome_unknown*|*response-lost*)
      if [ "$mode" = readonly ]; then printf 'retry:readonly_lost'; else printf 'no-retry:outcome_unknown'; fi
      return 0 ;;
  esac
  if [ "$rc" -eq 124 ]; then printf 'no-retry:timeout'; return 0; fi
  if printf '%s' "$text" | grep -qiE 'connect-failed|daemon\.sock|ECONNREFUSED|ENOENT|socket hang up'; then
    # No listener: nothing was executed, so even a mutating command may be sent once more.
    printf 'retry:not_delivered'; return 0
  fi
  printf 'no-retry:error'
}

# pu_outcome_unknown <stderr-text> -> prints outcome_unknown=1 or nothing
pu_outcome_note() {
  case "${1:-}" in
    *outcome_unknown*|*response-lost*) printf 'outcome_unknown=1' ;;
  esac
}
