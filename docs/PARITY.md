# Feature parity with na9's 10차 drop (2026-11-29)

This tree is not na9's fork: it is a much smaller tree (`bin/run.sh` 684 lines
vs their 2,662, `bin/cdp-daemon.mjs` 1,560 vs 6,513 before this port), and a
patch from that drop does not apply as a whole. What follows is the record of
what was taken from it, feature by feature, and why the rest was not — so the
next person does not re-litigate it, and so nothing below is claimed that the
code does not do.

Ported in this commit (A tier, all self-contained, none touches the Chrome
launch path):

| id | feature | where | how it was verified |
|---|---|---|---|
| P-08 | snapshot compaction `--compact` / `--depth N` | `bin/snapfold.mjs` (new), `bin/cdp-daemon.mjs` `snapshot()`/`_renderSnapLine()`, `bin/snaptrim.py` (folded-line grammar), `bin/run.sh` (`open`/`read` flags, `snap=` on the verdict line) | `tests/test-snapfold.sh` 15 PASS |
| P-16 | `pdf` CLI + unreachable-URL guard | `bin/run.sh` `pdf`, `bin/cdp-daemon.mjs` `pdf()` (margin/scale) | `tests/test-pdf.sh` 9 PASS / 1 SKIP (`pdfinfo` absent) |
| P-19 | page fingerprint `ax-hash` + `--require-fingerprint` | `bin/ax-hash.mjs` (new), `bin/plan-replay.mjs` | `tests/ax-hash-cases.mjs` 27 PASS |
| P-09 | no re-send of a mutating command whose answer was lost | `bin/resend-policy.sh` (new), `bin/cdp-client.mjs`, `bin/run.sh` `run_client` + `outcome_unknown=1` / `resent=1` | `tests/test-resend.sh` 18 PASS |

## Deliberately not taken

| id | item | why not |
|---|---|---|
| P-14 | `state save/load` | Purpose already met by the persistent profile plus `vault-login --otp` / `PU_AUTH_HOLD_MS`, and the state file carries HttpOnly cookies — a credential file at rest, which this tree's rule ("no plaintext credential path") does not want. Revisit only to hand a session to a remote browser. |
| P-13 | `remote-cdp` | The structural exit for the Korean-IP sites (NAVER, MUSINSA) when H255's Chrome has a debug port and a tunnel. Nothing to attach to yet. |
| P-15 | `extract --schema` | Overlaps the plan's `fetch_extract` extractors; revisit with a second site. |
| P-17 | `stale_ref` / `--require-fresh-ref` | This tree's `click()` re-lists elements and finds the target by `data-pu-id` on every call, so a stale ref cannot occur. |
| P-18 | `(did not answer)` frame ledger | No frame enumeration in this daemon. |
| P-20 | `wait_for --state` | Needs the `waitForCondition` engine this tree does not have. |
| `--scope` budget chunks / closed shadow roots | No shadow-root enumeration base here. |
| `recoverTab`, `close_wait_ms`, `--no-nav`, `--lean`/`--fp`, `--record`, `skill-manifest`, batch ledger | Either built on the larger fork's machinery or a different product decision; `--lean` in particular trades the page's own body for speed and would hide exactly what a caller asked for. |
| their `skills/` docs and `dist/` bundles | Those documents describe commands this tree does not have, and their bundles overwrite this tree's code. `dist/` is always rebuilt here with `bin/build-dist.mjs`. |

## Upstream duplicates (do not re-port)

na9's 11차 queue item "merge upstream `8872d77e` / `3b63cb88`" is already in this
tree's history (`8872d77`, `3b63cb8`, `892b796`); they stopped at `11ebd44` and
saw those two commits as new.
