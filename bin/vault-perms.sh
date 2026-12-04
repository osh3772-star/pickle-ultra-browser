# vault-perms.sh — what a mode MEANS for agent-vault (P-43, 2026-11-30)
#
# Sourced by doctor.sh. Pure: it is handed mode strings (`stat -c %a`), never a
# path, and never reads a byte of the vault. A mode answers two questions:
#
#   exposure  — may anyone but the owner read (or use) the thing?
#   usability — can the owner do with it what the vault needs?
#
# 0400 on a file is *stricter* than 0600, not a fault: the vault only reads the
# key and the entries. Reporting it as "readable by others" was a false
# critical alarm (P-43, from Muse `d3eb4282`'s `vault-perms`, which accepts
# 600|400). 0440 is NOT accepted — group read is exposure, and "owner-only"
# keeps its meaning.
#
# 0500 on a directory is not "safer" either: without `w` the vault cannot write
# a new entry, so it is broken rather than strict.
#
#   kind   accepted     owner needs   verdicts
#   key    600 | 400    read          ok | exposed | unreadable | odd
#   data   600 | 400    read          ok | exposed | unreadable | odd
#   dir    700          rwx           ok | exposed | not_writable | odd
#
# `odd` is "owner-only, but not one of the values above" (0500, 0700 on a file,
# a sticky bit on a directory): it is not exposure and not a broken vault, so
# callers report it as a note rather than a failure. `unknown` means the string
# was not an octal mode at all — a failure to answer, which is never a pass.
#
# pu_perm_verdict <mode> <key|data|dir> -> ok|exposed|unreadable|not_writable|odd|unknown
# shellcheck shell=bash
pu_perm_verdict() {
  local m="${1:-}" kind="${2:-data}" bits
  case "$m" in ''|*[!0-7]*) printf 'unknown\n'; return 0 ;; esac
  bits=$(( 8#$m )) 2>/dev/null || { printf 'unknown\n'; return 0; }
  # Any group or other bit at all: someone else can read, write or traverse.
  if [ $(( bits & 8#077 )) -ne 0 ]; then printf 'exposed\n'; return 0; fi
  case "$kind" in
    dir)
      [ $(( bits & 8#700 )) -eq $(( 8#700 )) ] || { printf 'not_writable\n'; return 0; }
      [ "$bits" -eq $(( 8#700 )) ] && { printf 'ok\n'; return 0; }
      printf 'odd\n' ;;
    key|data)
      [ $(( bits & 8#400 )) -ne 0 ] || { printf 'unreadable\n'; return 0; }
      if [ "$bits" -eq $(( 8#600 )) ] || [ "$bits" -eq $(( 8#400 )) ]; then
        printf 'ok\n'
      else
        printf 'odd\n'
      fi ;;
    *) printf 'unknown\n' ;;
  esac
}

# Run directly: `bin/vault-perms.sh 400 key` (the test drives this too).
# (P-108, na9 25차, ported 2026-12-04) `-h|--help` is a question that succeeded:
# this file's header — the manual for the argument (what a mode means, which values
# each kind accepts) — goes to stdout with exit 0. Running it with no mode is still
# a usage error on stderr with exit 2, and a bad mode is still `unknown` on stdout.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    '') echo "usage: vault-perms.sh <octal-mode> [key|data|dir]" >&2; exit 2 ;;
    -h|--help)
      sed -n '1,/^# shellcheck/{/^# shellcheck/d;p}' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0 ;;
  esac
  pu_perm_verdict "$1" "${2:-data}"
fi
