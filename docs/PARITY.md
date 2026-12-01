# Feature parity with na9's drops (10차 2026-11-29, 13차 2026-11-30, 14·15차 2026-11-30, 16차 2026-12-01)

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

## 14차·15차 drop (2026-11-30): seven items — six fixes and the `check` command

Their 15차 patch is 2.9 MB over 220 files and 189 of those files are
byte-identical to 14차 (the fork's own machinery this tree never took). The pure
15차 delta was four items, all of them **measured as the same defect here**, and
14차's port had already selected three more. Seven items were ported into
`f69a607`; the patch is `1,965+/43−` over 19 files.

| id | feature | where | how it was verified (2026-11-30) |
|---|---|---|---|
| A1 P-43 | doctor's vault permission verdict: a **stricter** mode (0400) was called a critical failure with `chmod 600` as the fix; 0500 dirs, 0750 and 0640 were not told apart | `bin/vault-perms.sh` (new), `bin/doctor.sh` | `tests/test-doctor-perms.sh` 51 PASS (0400 PASS, 0440 critical, 0500 dir FAIL, 0640 data WARN, fix text says "400 also accepted"); before the port: 11 PASS / 40 FAIL |
| A2 P-45 | `extract` stopped at 200 rows **silently** — `count=200` with no total | `bin/extract-facts.mjs` (new, +`refAttr` for this tree's `data-pu-id` refs), `bin/run.sh` `extract` block, `--limit` | `tests/extract-port-cases.mjs` 17 PASS; live: `--limit 3` → `extract=3 total=320 truncated=1 limit=3` + "317건이 빠졌다", default → `extract=200 total=320`, `--limit 5000`/`abc` → exit 2 |
| P-46 | the element listing cut at 300 said nothing (this tree had no `%%REFS%%` line at all) | `bin/refs-line.mjs` (new; their `ref_gen`/`prev_gen` **not** ported — this tree has no ref-generation registry and a `0` would claim one), `bin/cdp-daemon.mjs` (`cap:` in the snapshot), `bin/run.sh` (`%%REFS%%` line, verdict fields, stderr sentence) | `tests/refs-cap-port-cases.mjs` 14 PASS; live: 320 controls → `%%REFS%% refs=300 truncated=1 refs_cap=300` + 300 `%%MARK%%` lines + stderr; a page under the cap → `refs=4` with 4 MARK lines and no truncation field |
| P-47 | `scroll` measured `scrollY` and **printed it nowhere**: a walk that moved and one that did not gave the same answer | `bin/scroll-facts.mjs` (new, upstream verbatim), `bin/run.sh` `scroll` block (per-step `[y0,y1]`, `docH`/`innerH`) | `tests/scroll-cases.mjs` 19 PASS (upstream file, unmodified); live: `/tall` 3 → `scrolls=3 moved=3 y=1461 doc_h=2118 vp_h=657 at_end=1`, a short document → `moved=0 fits=1` + stderr sentence |
| P-48 | `type` cut its `value=` print at 80 units and could not tell that cut from a page-side `maxlength` clamp | `bin/value-facts.mjs` (new, upstream verbatim), `bin/run.sh` `type` block (`__puSetValue`, `value_len`/`value_cut`/`typed_len`/`value_short`) | `tests/value-cases.mjs` 39 + `tests/type-value-port-cases.mjs` 21 PASS; live: `maxlength=5` on 10 typed → `value="abcde" value_len=5 typed_len=10 value_short=1`, 120 typed → 80 units printed + `value_len=120 value_cut=1`, `"a"+😀×41` (83 units) → **79 whole units**, no split surrogate |
| P-49 | `%%MARK%%` cut names at 60 characters and **dropped** the `type`/`checked`/`disabled`/value-presence the daemon had already measured | `bin/mark-line.mjs` (new, upstream verbatim), `bin/cdp-daemon.mjs` (`textLen`/`labelLen`/`placeholderLen`/`valueLen`, select included), `bin/run.sh` (one line per element) | `tests/mark-line-cases.mjs` 17 PASS (+upstream `mark-cases.mjs` 23/1, the one failure being their ref fingerprint); live on the settings fixture: `text_len=113 text_cut=1`, `type=email value_len=14`, empty field `value_len=0`, `checked=1`/`checked=0`, `disabled=1`, select `value_len=2`, and a password line that carries `type=password` and **no** `value_len` (its marker string appears nowhere in the output) |
| A3 P-40 | no way to put a checkbox in a state: `click` always toggles, so a retry flips a correct box wrong | `bin/check-plan.mjs` (new; ref lookup adapted to `data-pu-id`), `bin/cdp-daemon.mjs` (`checkFacts()`, `docState()`), `bin/run.sh` `check <url> <ref|css> [--off] [--wait-ms N]` | `tests/check-cases.mjs` 67 PASS + `tests/test-check.sh` 21 PASS (offline 9, live 12): off→on one press, already-on `clicks=0`, repeat is a no-op, `--off` unchecks, radio select, radio `--off` refused with `clicks=0`, disabled/hidden/not-checkable named refusals, aria switch driven through the page, `pushState` not reported as `nav=1` |

Sizes: 739 lines of new `bin/` modules, `run.sh` +126/−28, `cdp-daemon.mjs` +24/−7,
`doctor.sh` +30/−6, `README` +15, tests 1,034 lines / 178 assertions in
`tests/test-port-cases.sh`, plus the two suites added for `check` and for the live
half. `dist/cdp-daemon.mjs` rebuilt with the tree's own esbuild cache
(`/workspace/.cache/pu-esbuild`, 0.25.0 → the other six bundles came out
**byte-identical**; a newer esbuild rewrites the `__esm` helper in
`dist/vault-intake.mjs`, which is why the canonical cache is used).

Deviations from upstream, all deliberate: `ref_gen`/`prev_gen` are not printed
(no generation registry here — a measured `0` would be a claim), `extract-facts`
takes a `refAttr` option (this tree's ref is the `data-pu-id` attribute; without
it every row's `ref` would be null), and `check-plan`'s ref lookup uses that same
attribute instead of their `window.__puRefs` array. The `plan-replay` boundary is
unchanged: its three ops are still READ_ONLY only, so `check` — which presses —
cannot enter a plan.

One defect in the ported patch itself was found and fixed here: a backtick in the
`extract` block's comment (`` `open` ``) was expanded by the unquoted heredoc and
ran `open` as a command, putting `line 782: open: command not found` on stderr of
every `extract` call.

### 14차·15차 — deliberately not taken

| item | why not |
|---|---|
| `skills/agent-vault/SKILL{,.ko}.md` (+308 lines) | This tree has no `skills/` directory; that is their skill-distribution format for the vault's trust model. |
| their `bin/build-dist.mjs` and README command examples (`state`, `upload`, `select`, `shot --full`, …) | They document commands this tree does not have. |
| `P-50` click stability, `commit_missing` branch | 15차 carried design notes only; 16차 brought code for `commit_missing` too, but the signal it rules on does not exist in this tree — see the 16차 section below. |
| `P-25` R0 routing (plan A) | Still waiting on the user's decision. |
| their four live suites (`test-refs-cap-live`, `test-scroll-facts-live`, `test-mark-line-live`, `test-value-facts-live`) | Not taken as files (they boot their fixtures and their runner), but their **subject** is covered here by `tests/test-port-live.sh` against this tree's own fixtures. |

## 16차 drop (2026-12-01): three items taken, two held

The 16차 patch is again cumulative from `11ebd44` (233 files, +52,513 −1,424) and
does not apply to this tree as a whole: `git apply --check` against `23d2d14`
refuses 69 of the 233 files outright, and `git apply --reject` (measured on a
clean `23d2d14` copy) takes the rest in but leaves 34 files with 170 rejected
hunks — a partial application would mix their code into ours (this tree's
`run.sh` is 1,122 lines against their 4,091,
`cdp-daemon.mjs` 1,672 against 7,583, and their new commands sit on machinery —
shadow roots, `--scope`, `nav-diag`, `starve-marker`, `--renderer-process-limit`
— this tree deliberately does not have; see 13차 above). What was taken is below;
every line of it is wired by hand, runs in this tree's own suites, and was
measured here on 2026-12-01.

| id | feature | where | how it was verified |
|---|---|---|---|
| P-51 | `type` used to type into anything: Blink drops an insert into a disabled or read-only field (and into a non-text control) with no error, so the call ended `status=ok` with whatever the page already held — measured on `23d2d14`: `#off` → `status=ok value="" value_short=1` (blaming a `maxlength` the page never declared), `#box` → `ok value="on"`, `#ro` → `ok value="fixed"` | `bin/type-field.mjs` (new, upstream file: which `<input type>` holds text, contenteditable, unknown-is-not-a-refusal), `bin/run.sh` `type` block (the page facts now carry `tag`/`disabled`/`readOnly`/`contentEditable` in the same round trip as the password check; refusal → `F-SELECTOR not_editable=<tag>:<why> chars=0` + a stderr sentence) | `tests/type-field-cases.mjs` 70 PASS (upstream file, unmodified); live `tests/test-type-editable-live.sh` **16/0**: disabled/readonly/checkbox/radio/file/hidden/select/div/button all refused by name, the disabled field still `value_len=0` and the read-only one still `value_len=5`, text/textarea/contenteditable still type and read back, and a ref from the listing refuses the same way |
| P-52 | a link target cut at 300 characters said nothing, and a cut URL still parses — so a caller that copied `href=` opened a different page | `bin/mark-line.mjs` (`HREF_CAP`, `hrefPrefix()`, `markNote()` counts href cuts), `bin/cdp-daemon.mjs` (`hrefLen` = the true length; the 300-char payload cut stays), `bin/run.sh` (`href=` moved out of its prefix builder — one place owns the width) | `tests/mark-line-cases.mjs` 22 PASS (up from 17: cut says `href_len=`, a fitting link prints its old bytes, the older-daemon listing cannot invent a length, the stderr sentence names the count and the widest); live `test-port-live.sh` p52-href: a 441-character address → `href_len=441` + the sentence, the short link unchanged |
| P-53 | the keepalive supervisor — **already here, and ahead**: `1b49ad6` added `examples/keepalive/daemon-keepalive.sh` (their 15차 script); `23d2d14` then hardened it under the external audit UB-01~04 | — | their 16차 file is the 265-line script this tree had at `1b49ad6`; `23d2d14` is 465 lines + `daemon-busy.mjs`. Nothing to take. Their own note says registering it as an always-on loop is an operations decision, not code. |

### 16차 — deliberately not taken

| item | why not |
|---|---|
| `commit_missing` branch (`recover=`/`recover_reason=`/`eagain_delta=`/`rlimit_mode=ttl`) | The smallest piece of it is `bin/recover-plan.mjs` (a pure rule), but the signal it rules on comes from `nav-diag` capture, `starve-marker` and `_withSessionRetry` — none of which exist here (13차 "not taken"). It is also unproven on their side: 4 rounds of their own repro rig reproduced `commit_missing` **0 times**; the rule is advisory (“자문안”), and `rlimit_mode=ttl` stays off by default for the same reason. Porting a rule whose trigger this tree cannot produce would add a field that always prints `no_signal`. |
| `ai-gw` Gemini adapter fixes (`447eae8`) | Another repository (`pickle-ai-gw`), not this tree. |
| the invalid-CSS-selector observation (`div[[` → `F-NET`, should be `F-SELECTOR reason=invalid_selector`) | True here too (this tree answers `F-NET` for the same reason: the page script throws and the client exits non-zero). Filed as a next-round candidate, not taken in this port. |
| their `dist/`, `skills/`, `port-queue.md`/`notes.md`, their four new suites as files | Always rebuilt / not this tree's format / runner internals. |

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
