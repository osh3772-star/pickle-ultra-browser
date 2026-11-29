# Feature parity with na9's drops (10차 2026-11-29, 13차 2026-11-30)

This tree is not na9's fork: it is a much smaller tree (`bin/run.sh` 684 lines
vs their 2,662, `bin/cdp-daemon.mjs` 1,560 vs 6,513 before this port), and a
patch from that drop does not apply as a whole. What follows is the record of
what was taken from it, feature by feature, and why the rest was not — so the
next person does not re-litigate it, and so nothing below is claimed that the
code does not do.

## 10차 drop: four A-tier items

Ported in this commit (A tier, all self-contained, none touches the Chrome
launch path):

| id | feature | where | how it was verified |
|---|---|---|---|
| P-08 | snapshot compaction `--compact` / `--depth N` | `bin/snapfold.mjs` (new), `bin/cdp-daemon.mjs` `snapshot()`/`_renderSnapLine()`, `bin/snaptrim.py` (folded-line grammar), `bin/run.sh` (`open`/`read` flags, `snap=` on the verdict line) | `tests/test-snapfold.sh` 15 PASS |
| P-16 | `pdf` CLI + unreachable-URL guard | `bin/run.sh` `pdf`, `bin/cdp-daemon.mjs` `pdf()` (margin/scale) | `tests/test-pdf.sh` 9 PASS / 1 SKIP (`pdfinfo` absent) |
| P-19 | page fingerprint `ax-hash` + `--require-fingerprint` | `bin/ax-hash.mjs` (new), `bin/plan-replay.mjs` | `tests/ax-hash-cases.mjs` 27 PASS |
| P-09 | no re-send of a mutating command whose answer was lost | `bin/resend-policy.sh` (new), `bin/cdp-client.mjs`, `bin/run.sh` `run_client` + `outcome_unknown=1` / `resent=1` | `tests/test-resend.sh` 18 PASS |

## 10차 — deliberately not taken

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

## 13차 drop (2026-11-30): nine items, ported and measured live

The 13차 report ships a patch against `11ebd44` that is ~4x this tree in size
(`run.sh` 3,559 lines, `cdp-daemon` 7,330, 98 test files), and its 12~13차
additions are mostly **new commands** (`upload` P-31, `select` P-34,
`back`/`forward` P-36, `shot --full/--clip/--ref` P-39, `state check` P-33) on
machinery this tree does not have (shadow-root enumeration, `--scope`, the
renderer-limit knob behind `starve-marker`). Taken as-is it was 107 rejected
hunks over 27 files. Nine items were ported by handwiring instead; the rest is
recorded under "not taken" below so it is not re-litigated.

| id | feature | where | how it was verified (2026-11-30) |
|---|---|---|---|
| A1 P-32 | a JS dialog is **dismissed the moment it opens**, and the action's line says so (`dialog=<type> dialog_action=dismiss dialog_n=<n>`) | `bin/cdp-daemon.mjs` `Page.javascriptDialogOpening` + `dialogState()`, `bin/run.sh` action pre/post count, README | L1 live: `confirm()` → `dialog=confirm`, `alert()` → `dialog=alert`, `beforeunload` → `dialog=beforeunload`, each `status=ok` in 6.8~9.1s (was a 60s `F-TIMEOUT`) |
| A2 P-27 | the verdict says **where the page landed** (`landed_elsewhere=1 from_host=… to_host=…`), and `read`/action lines carry `url=` | `bin/pu-config.sh` `pu_url_host`/`pu_landed_fields`, `bin/fetch.sh` (`url_effective`), `bin/run.sh` `landed_fields()`, README | L1 live: `127.0.0.1 → 127.0.0.2` redirect → `landed_elsewhere=1 from_host=127.0.0.1 to_host=127.0.0.2` on both the L0 and the L1 read line, with the stderr warning; same-host redirect and text-rich pages: no field (0 false alarms) |
| A3 P-29 | intake sheet **file** delete (`--delete-sheet`, `--drop-sheet`), off by default, only for a sheet this tool created | `extensions/vault-intake/intake-all.mjs`, `lib.mjs` (`driveDelete`/`maskId`), `intake.sh`, `selftest-intake.mjs` (cleanup deletes permanently), README | `tests/test-sheet-drop.sh` 35 PASS — including "no flag → no delete line, drive never called" and the `rows-remaining` / `cleared-no` / `user-sheet` / `delete-failed` refusals |
| A4 | vault-login **start-lock mtime heartbeat** while waiting for a cold daemon (a live lock was deletable after 15s) | `bin/vault-login.mjs` | `tests/test-vault-login.sh` 36 PASS |
| A5 | 2FA vocabulary `기기확인`, `2fa` (Google's second-factor screen read as `logged_in` without them) | `bin/vault-login.mjs` `isVerify` | shipped regex run over 7 texts: `기기확인`/`2fa`/`2FA` match, dashboard texts do not; suite 36 PASS live |
| A6 | **L0 re-request verdict** — when the `Retry-After` retry itself failed it reported the first answer (`code=-` on a 500, or `F-RATE http=000` for a timeout) | `bin/fetch.sh` retry block | L0 live: retry-after-500 → `F-NET`, retry-timeout → `F-TIMEOUT`, success line carries `wait_ms=` |
| A7 P-30 | doctor asks whether the vault **runs** (`python3 agent-vault/vault.py list`, stdout discarded) and which **intake path** exists, without printing a sheet id | `bin/vault-probe.sh` (new), `bin/doctor.sh` | `tests/test-doctor-probe.sh` 22 PASS; `doctor` prints `PASS intake path=B …` and `SKIP vault-runnable vault not initialized` on a tree with no vault |
| A8 | the `chain` and `leak` suites left a browser behind (the next suite then started starved) | `tests/test-chain-vault.sh`, `tests/test-thread-leak.sh` `cleanup()` | suite run: no lingering Chrome/daemon after either suite (checked `/proc` by hand) |
| A9 | runner summary parsing took the last `PASS=n FAIL=n` **anywhere** in a suite's output, so a suite that echoes another tool's summary reported that tool's numbers | `tests/run-tests.sh` | `sheetdrop PASS=35 FAIL=0`, `doctorprobe PASS=22 FAIL=0`, `doctor PASS=15 FAIL=0 WARN=0 SKIP=3` |

A9 needed one more line than the 13차 patch: its `$`-anchored pattern stopped
reading `doctor.sh`'s own summary (`doctor: PASS=15 FAIL=0 WARN=0 SKIP=3
critical-failures=0`), which the previous pattern had read. The fallback added
here anchors the **name to the start of the line**, so `test-doctor-probe.sh`
reporting the doctor's summary inside its own PASS text still cannot be mistaken
for the suite's total.

### Measured in this environment (2 vCPU container, `ulimit -u` 256)

| check | result |
|---|---|
| `bin/doctor.sh` | 15 PASS / 0 FAIL / 3 SKIP (vault not initialized ×2, `--smoke` not requested) |
| `bin/doctor.sh --smoke` | 16 PASS / 0 FAIL / 2 SKIP (a real throwaway daemon round-trip) |
| `bin/selftest.sh` | 23 PASS / 0 FAIL (L0→L1 chain fixtures) |
| `tests/run-tests.sh` | 20 suites, 0 FAIL — detect 28, routecache 9, chain 15, bootstrap 11, guard 11 (+1 SKIP: `sandbox-auto` could not launch Chromium under the 256-thread cap, which the suite itself calls a host limit), leak 3, features 17, selftest 23, doctor 15, intake-file 8, sheetdrop 35, detectfail 9, vaultlogin 36, planguard 7, startup 11, doctorprobe 22, snapfold 15, resend 18, axhash 27, pdf 9 (+1 SKIP: `pdfinfo` absent) |
| `intake` suite | **not completed here**: it creates two real Google spreadsheets and permanently deletes them, and the runtime's shell cap (300s) is shorter than its runtime; the interrupted run left one sheet, which was trashed. The delete rule itself is covered by `sheetdrop` (fake `gog`). |

## 13차 — deliberately not taken

| id | item | why not |
|---|---|---|
| P-31 `upload` | A new command (~570 lines + ~1,000 lines of tests) with its own attack surface (file inputs, picker interception, path deny-list); the harness already has `browser_upload`. Revisit when a task needs to hand a file to this tree. |
| P-34 `select` | ~1,530 lines (option moving, ambiguous choice, `<datalist>`). Clicks and `batch` cover today's work. |
| P-36 `back`/`forward` | ~1,300 lines; the POST `chrome-error` false success only occurs inside that command. |
| P-39 `shot --full/--clip/--ref` | ~950 lines; viewport evidence is enough for CAPTCHA/receipt shots. |
| P-33 `state check` | Its premise, `state save/load` (P-14), is still not here. |
| shadow `::part` 2~4단, closed-root slots | This daemon has no `::part`, `shadowRoot` or `closed_shadow` code at all — nothing to hang it on. |
| `--scope` recursive splitting | No `--scope` CLI here (one internal scope only). |
| `starve-marker` | Needs `PU_RENDERER_LIMIT` (held back since 11차), does not coexist with OOPIF, and their own sample was 2/2 vs 0/2. |
| `nav-diag`, `drain_after`, framespop group split, `fake-cdp` extensions | Their fork's diagnostics and runner internals; this runner uses stop-before instead. |
| `doc-bundle-14` | Documents commands this tree does not have. |
| their `dist/` bundles | Always rebuilt here with `bin/build-dist.mjs` (6 bundles). |

## Upstream duplicates (do not re-port)

na9's 11차 queue item "merge upstream `8872d77e` / `3b63cb88`" is already in this
tree's history (`8872d77`, `3b63cb8`, `892b796`); they stopped at `11ebd44` and
saw those two commits as new.
