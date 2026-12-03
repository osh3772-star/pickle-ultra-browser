#!/usr/bin/env bash
# nl-run.sh — the judgement gate's entry point: settings first, then the runner.
#
#   bin/nl-run.sh "<instruction>" --url <url> [options]
#   bin/nl-run.sh --help
#
# The runner (bin/nl-run.mjs) is Node, and Node does not source config.env. This
# wrapper does exactly that — through bin/pu-config.sh, the tree's one place
# that decides whether the file is applied, and which line is refused — and then
# execs the runner with the caller's arguments untouched. So the three settings
# the gate reads (PU_LLM_BASE_URL, PU_LLM_MODEL, PU_LLM_KEY_ENV) work from the
# environment or from the git-ignored config.env, with no second parser here.
# The key itself stays in the environment variable its name points at.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/pu-config.sh"
NODE="$(pu_node || true)"
if [ -z "$NODE" ]; then
  echo "nl-run: node not found — run pickle-bootstrap.sh first ($PU_TOOLS/node/bin)" >&2
  exit 1
fi
exec "$NODE" "$HERE/nl-run.mjs" "$@"
