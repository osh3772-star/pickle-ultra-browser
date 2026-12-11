# Feature parity with na9's drops (10차 2026-11-29, 13차 2026-11-30, 14·15차 2026-11-30, 16차 2026-12-01, 17차 2026-12-01, 20차 2026-12-02, 21차 2026-12-02, 22차 2026-12-03, 23차 2026-12-03, 24·25차 2026-12-04, 26·27·28차 2026-12-05, 29·30차 2026-12-06, 42·94·99차 2026-12-10, 46·47·48차 2026-12-11)

This tree is not na9's fork: it is a much smaller tree (`bin/run.sh` 684 lines
vs their 2,662, `bin/cdp-daemon.mjs` 1,560 vs 6,513 before this port), and a
patch from that drop does not apply as a whole. What follows is the record of
what was taken from it, feature by feature, and why the rest was not — so the
next person does not re-litigate it, and so nothing below is claimed that the
code does not do. The 17차 comparison (2026-12-01) is at the bottom:
their patch is again cumulative from `11ebd44`, its pure delta over 16차 is
28 files (+2,681 −172), and `git apply --check` against `4d4b50d` refuses
34 files outright (39 more already exist here).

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
| the invalid-CSS-selector observation (`div[[` → `F-NET`, should be `F-SELECTOR reason=invalid_selector`) | True here too (this tree answers `F-NET` for the same reason: the page script throws and the client exits non-zero). ~~Filed as a next-round candidate, not taken in this port.~~ **Taken in the 17차 port (2026-12-01)** — see below. |
| their `dist/`, `skills/`, `port-queue.md`/`notes.md`, their four new suites as files | Always rebuilt / not this tree's format / runner internals. |

## 17차 drop (2026-12-01): five items — four taken, one held

The pure 17차 delta (their tree minus their 16차) is 28 files, +2,681 −172;
`dist/` accounts for 2 files of it and their own runner internals for the rest.
`git apply --check` of `17차-changes.patch` against `4d4b50d` refuses 34 files
(`patch does not apply`) and 39 more `already exist`, so — as in every round —
the items were wired by hand into this tree and re-verified here.

| id | feature | where | how it was verified (2026-12-01) |
|---|---|---|---|
| P-54 | the daemon-start lock could be read as stale mid-start: the winner waits up to 15s for the socket without touching the lock, and the stale rule is exactly 15s — a second client could steal the lock and spawn a second daemon on the same socket and profile. `bin/vault-login.mjs` already refreshed its hold; `bin/cdp-client.mjs` was the file that missed it | `bin/cdp-client.mjs` (`utimesSync` heartbeat every ~2s inside the wait loop; one import) | `tests/test-start-lock.sh` (upstream file, verbatim) **7/0** here — including `lock-fresh` (max observed age 2,016ms over a 6s start vs the 15,000ms rule) and `lock-parity` (both holders refresh). On the UNPORTED tree the same suite runs **5/2** (`lock-fresh` measured 5,047ms, `lock-parity` cdp-client=0), i.e. the defect reproduces here |
| P-56 | nothing answered "will a browser launch work right now?" before one was tried; a host out of process slots dies with `pthread_create EAGAIN` / `Cannot fork`, which the command reports as F-NET/F-JS — the same class of wrong name this tree keeps removing | `bin/procs-budget.mjs` (new; thresholds NEED=150 one Chrome tree, SPARE=40 daemon+suite), `bin/doctor.sh` (a `procs` check that can WARN but never FAIL) | `tests/test-doctor-procs.sh` (upstream, verbatim) **17/0**; `tests/procs-cases.mjs` **56/0**. Measured live on this host (RLIMIT_NPROC=256 confirmed): idle `verdict=ok used=23 free=233`, with daemon+Chrome alive `used=166 free=90` → `WARN starve` — the check sees the real condition and names `bin/run.sh stop` as the lever |
| P-58 | the element listing said nothing about what it left out or about the addresses it offers: a control hidden behind a collapsed section was simply absent, and a `sel=` pasted from the list could resolve to a different element (an id used twice, a path cut at the 6-level cap) | `bin/refs-line.mjs` (`not_shown=`/`sel_dup=`/`sel_cut=`, zero-omitted; the count rule `selCounts()` — upstream counts in the daemon walk, this tree builds `sel=` in the shell's page script, so the RULE is shared instead of the walk), `bin/cdp-daemon.mjs` (`notShown` in SNAPSHOT_SCRIPT, `<input type=hidden>` not counted), `bin/run.sh` (`__csspi` returns {path,id,cut}, id-use census, verdict fields, stderr sentence) | `tests/refs-cap-port-cases.mjs` **30/0** (up from 14: hidden-not-listed 3 + not-counted hidden input, order preserved so older parsers keep their bytes, selCounts rule, the %%REFS%% line end-to-end with `refs=3 not_shown=2 sel_dup=2 sel_cut=1`). Live on a fixture with 2 hidden + 2 dup-id + 1 deep-cut controls: `%%REFS%% refs=5 not_shown=2 sel_dup=2 sel_cut=1` + the sentence, every `sel=` column unchanged, warm `elapsed_s=4.8` before vs `4.8` after |
| P-59+57 | `--help`/usage did not name the listing's fields or the new facts, so the note's advice pointed at flags a reader could not find | `bin/run.sh` usage (the `%%REFS%%` line names all five fields; `type` names `F-SELECTOR reason=invalid_selector`) | grep-locked by `tests/refs-cap-port-cases.mjs` (`shell:verdict`, the note paths) and `tests/sel-error-cases.mjs` |
| sel-name | a selector that is not CSS (`div[[`) threw inside `evaluate` and reached run.sh as a bare non-zero exit → `code=F-NET` (filed as a next-round candidate in the 16차 table) | `bin/sel-error.mjs` (new; the predicate + the sentence, one author), `bin/cdp-daemon.mjs` (`evaluate` names the throw `invalid_selector:`), `bin/run.sh` (the mutating failure branch answers `F-SELECTOR reason=invalid_selector`; rc=124 stays F-TIMEOUT) | `tests/sel-error-cases.mjs` **19/0** (both Chrome spellings, page errors and network errors NOT named, one call site); `tests/test-selname.sh` **8/0** end-to-end through run.sh with a fake daemon (`fake-daemon.mjs` gained `--mode err --err-text`), including the positive control (an ordinary daemon error still answers `F-NET`). Live on `4d4b50d` before the port: `click … 'div[['` → `code=F-NET elapsed_s=6.6` (reproduced); after: `code=F-SELECTOR reason=invalid_selector elapsed_s=4.8` + the sentence; `click '#ok-btn'` still `status=ok` |

### 18차 — taken (P-61, P-63)

| item | what this tree was missing (measured) | what was taken | tests |
|---|---|---|---|
| P-61 `http=` / `--fail-http` | The curl lane has always printed `http=<code>` (`bin/fetch.sh`), but the browser lane never did: the probe had no `http` at all, so `bin/detect-page.py`'s 403/429 rules could not fire at L1 either, and a 500 error page with real text read as `status=ok`. Live on `077bbc3`+port: `open /error` → `status=ok chars=316 http=500` + one stderr sentence. | The rule in `bin/pu-config.sh` (`pu_http_status/_fields/_code/_fails/_mode_ok`), `http` on the probe from `navigation.responseStatus`, `http=` on the line only for >= 400, `--fail-http[=4xx|5xx|all]` → `F-NOTFOUND`/`F-SERVER` with `reason=status_<n>`, refused (exit 2, no browser) when the mode is unknown. | `tests/test-http-status.sh` **65/0**. Live, one session: `/error` + `--fail-http` → `code=F-SERVER reason=status_500 http=500`; `/missing` → `code=F-NOTFOUND reason=status_404` (and `read` answers `F-NOTFOUND`, not `F-EMPTY`); `/forbidden` → `F-IP http=403`; `/normal` 2xx line unchanged. |
| P-63 `open --diff` (+ `--no-nav`) | The daemon has rendered `p.snapshot({diff:true})` since 2026-11-27, but only from `-f` — the raw-script escape that skips the credential guard and the resend rule. A CLI caller confirming an action paid for the whole tree every time. | New `bin/snap-diff.mjs` (the comparing rule: `diffTree/diffBody/diffFacts/diffFields/diffNote`), the daemon now **uses** that module and stores the document's `loaderId` with each baseline (`doc_changed=1` when the tab replaced the document without a listing in between), `--diff` on `open` only and only with `--no-nav`, `--no-nav` skips the navigation and the settle loop, `%%MARK%%` is not walked for a diff, and `tests/fake-daemon.mjs` gained `--out` so a body can be swapped. | `tests/snap-diff-cases.mjs` **56/0** (run inside `tests/test-open-diff.sh` **27/0**). Live, one session: no change → `diff=1 baseline=1 added=0 removed=0 changed=0 (no changes)`; a DOM mutation in the same tab → `added=3 removed=1 changed=0`; a script navigation → `baseline=0 doc_changed=1`. |

`dist/cdp-daemon.mjs` was rebuilt with `bin/build-dist.mjs` (esbuild 0.24.0,
`PU_ESBUILD_DIR`); `dist/cdp-client.mjs` is unchanged.

### 18차 — deliberately not taken

| item | why not |
|---|---|
| P-65 keepalive busy grace (`examples/keepalive/daemon-busy.mjs`, `daemon-keepalive.sh`, `docs/DAEMON-KEEPALIVE.md`, `tests/test-keepalive.sh`) | Already here: all four files are **byte-identical** to their 18차 tree (`23d2d14`, committed before this round), and `test-keepalive.sh` is the same 374-line suite. Nothing to take, and nothing of theirs is ahead. |
| P-67 `state save` loss report (`ls_dropped=` / `--no-ls`, `bin/state-file.mjs`) | Its premise — `state save/load/check` (`bin/state-file.mjs`, 403 lines, three suites) — is not in this tree (13차 "not taken", P-14/P-33). Porting the report alone would be a field about a store that does not exist. |
| `bin/png-tile.mjs` rewrite (row-wise unfilter + 64 KiB IDAT streaming) and `--tile N` | Both ride on `shot --full` band capture (`bin/shot-bands.mjs`, the band loop in their daemon), which this tree does not have — `shot` here is viewport only (13차/17차 "not taken", P-39). Their own report lists `--tile` as needing `--full/--clip/--ref`. Revisit only together with `shot --full`. |
| `commit_missing` work | Research and documentation, no code change in 18차: a 10-round repro rig (`repro-commit-missing-18.sh`), evidence folders, and README wording. Their 19차 queue (count EAGAIN on client stderr too, `stop_reload` when `dresp>0·dhttp=200·dcommit=0`) is not shipped code — a future candidate, not something to port. |
| their `dist/` bundles, their new suites as files, `port-queue.md` | Always rebuilt here / re-hosted in this tree's runner / not this tree's format. |

### 17차 — deliberately not taken

| item | why not |
|---|---|
| P-60 `click --file` (`files_ignored=` / `files_why=`, `bin/click-files.mjs`, the live suite `clickfileslive`) | This tree has no `--file` flag and no form-post click path: `click` dispatches CDP `Input.*` mouse events and never submits a form, so there are no bytes to attach and nothing for `files_ignored=` to report. The flag was 13차 "not taken" (`upload`, same reasoning) and nothing has changed. Porting it would add a module that answers a question no command here can ask. |
| `shot --full` band upgrade (`bin/shot-bands.mjs`, `fixed_hidden=`/`grow=`/`late_imgs=`/`mut=`) | This tree has no `shot --full` (13차 "not taken": viewport evidence is enough for CAPTCHA/receipt shots). The band work is an upgrade **on top of** that command — the 17차 diff for it is `bin/shot-bands.mjs` + a 167-line rewrite of the band loop in their `cdp-daemon.mjs`, machinery this tree does not have. Their `bin/png-tile.mjs` rework is itself deferred to their 18차, so even upstream does not ship the memory streaming yet. Revisit together with P-39 `shot --full/--clip/--ref` if tall-page evidence ever becomes a real need. |
| `ai-gw` `reask` (`lib/reask.mjs`, push `e436f0c`) | Another repository (`pickle-ai-gw`), not this tree — and already in ours (`pickle-ai-gw` is ahead: our `c536ecc` contains their `e436f0c`). |
| their `dist/` bundles, their four new suites as files, `port-queue.md`/`notes.md` | Always rebuilt here (`bin/build-dist.mjs`, esbuild 0.24.0 — 0.28 output differs, see below) / re-hosted in this tree's runner / not this tree's format. |

A note on esbuild: their 17차 built `dist/` with esbuild 0.28; rebuilding this
tree's six bundles with 0.28 produces a `__esm` wrapper change in every bundle
(same semantics). The tree's bundles stay on esbuild 0.24.0 output, which is
what `f985b0b` shipped; only `dist/cdp-daemon.mjs` and `dist/cdp-client.mjs`
carry this port's code (+33/−3 and +9/−1). Both were run live: the dist daemon
answers `notShown=2` from the fixture and names `invalid_selector` the same way
the `bin/` daemon does.

## 19차 drop (2026-12-02): three guard items taken, the rest held

The 19차 delta is na9's build-loop round, and their `19차-changes.patch` is the
whole fork against `11ebd44` (259 files, +60,016 −1,425): applying it wholesale
is what this tree never does. Every item below was judged against `693f74e`
first, and only the ones that answer a defect that exists **here** were wired in
by hand.

### 19차 — taken (P-69, P-71, P-72: an argument is refused, not dropped)

| id | what this tree was missing (measured) | what was taken | tests |
|---|---|---|---|
| P-69 | `run.sh read <url> --leann` read the page and said nothing (`*) ARGS+=("${1:-}")` swallowed it); `run.sh read --leann <url>` made `--leann` the URL and navigated to it; `shot <url> o.png --full` saved a viewport PNG that reads like the tall page; `scroll <url> --down` scrolled 5 times. `check`/`extract`/`pdf` already refused | `opt_refuse`/`refuse_extra` in `bin/run.sh` (one sentence, exit 2, before a browser, a state directory or a socket), `--` = the rest of the arguments are positional, a second positional refused, read/open name the options they do take, `shot` says `--full/--clip/--ref/--tile` are not in this build, a scroll count that is not a number is refused instead of read as 5 | `tests/test-arg-guard.sh` **28/0** (refusals after and before the URL, extra positional, shot flags, click/type/scroll, no socket, no verdict line, no PNG); the `known-option` case proves `--depth`'s own integer check still answers |
| P-71 | `chain.sh read <url> --lean` answered with the unfiltered page (the chain takes `<mode> <url>` by design but said nothing about the extra); `bin/fetch.sh "-K<file>"` made curl read that file as its configuration — measured here: the request came from the file and the lane answered normally | the chain's argument contract (`$#` exactly 2, mode `read|open`, a dash-leading mode/URL refused, an empty URL refused, the sentence points a filtered caller at `run.sh`), `--` before `$URL` in both curl calls, `fetch.sh` refuses a dash-leading URL | `tests/test-arg-guard.sh` (8 chain refusals: none starts a lane, no socket) |
| P-72 | `batch.sh` ran `warm extra`, dropped the second argument of `js a b`, and gave `read` with no URL a run.sh usage text under a step header that did not say what it expected | per-step grammar in `bin/batch.sh` (session steps 0 arguments, `js` exactly 1 file, `read`/`open` a URL; a broken step is a failed step) | `tests/test-arg-guard.sh` (`steps=4 ok=0 fail=4`, rc=1, two sentences) |

No `dist/` rebuild: none of the three touches `bin/cdp-daemon.mjs` or
`bin/cdp-client.mjs`. Live, one session (local fixture server): `run.sh open
http://127.0.0.1:<port>/form.html` → `status=ok chars=134`, i.e. the ordinary
path is unchanged; daemon stopped afterwards, 0 Chrome processes left.

### 19차 — deliberately not taken

| item | why not |
|---|---|
| P-70 `state check` loss report (`ls_dropped=`/`ls_skipped=`) | Same premise as P-67: `state save/load/check` (`bin/state-file.mjs`) is still not here (13차 P-14/P-33). The 19차 patch only adds the report to a store this tree does not have. |
| `recover=` rule rewrite (`commit_missing` → `stop_reload`, `request_aborted`/`crash` → `new_tab`), `eagain_src=` (client stderr counted too), `diag=` always on, `recover=none/unreached`, `bin/nav-facts.mjs`, `recoverFields` | The signal it rules on does not exist here: no `nav-diag` capture, no `starve-marker`, no `_withSessionRetry`, no `recover=` field at all (13차/18차 "not taken"). Their own measurement says the pressure band that produces `commit_missing` also kills the recovery client (`recover=none/unreached` 3/3), so what shipped is a vocabulary, not a path. |
| `--tile N` clamp (`tile_clamped=1` is their own 20차 candidate) and the `late_imgs=`/`mut=` band fields | Both ride on `shot --full` band capture (`bin/shot-bands.mjs`), which this tree does not have (P-39, 13차/17차). Their report itself notes `--tile` cannot exceed the viewport height and that the line does not say so. |
| P-73 `dist/` entry guard (`bin/entry-guard-cases.mjs`, `test-entry-guard.sh`) | The defect class it prevents — a module in the daemon's bundle graph guarding with `import.meta.url === pathToFileURL(argv[1])` — is **not present here**: every guard in this tree's bundle graph (`snap-diff.mjs`, `sel-error.mjs`, `snapfold`-side helpers) is name-based (`split('/').pop()` / `endsWith`). The one upstream fix in that patch (bundling `selftest-intake.mjs`) is already covered here: `dist/vault-intake.mjs` inlines it and `selftest` resolves. |
| `.gitignore` `browser/` (CAPTCHA/2FA screenshots) | Already here since `11ebd44`, same comment. |
| their `dist/` bundles, their new suites as files, `port-queue.md` | Always rebuilt here / re-hosted in this tree's runner / not this tree's format. |
| ai-gw `APP_ERROR_RE` fix (app error card saved as `status=ok`) | Another repository — `pickle-ai-gw`, and already in it: `ec4f470` pulled on 2026-12-02, `tests/run-tests.sh` **794 PASS / 0 FAIL**. |

## 20차 drop (2026-12-02): three items taken (P-74, P-77, P-75), the rest held

The 20차 patch is again cumulative from `11ebd44` (276 files, +61,658 −1,429),
and its own report lists six finished items (`P-74`, `P-75`, `P-77`, `P-80`,
`P-81`, `P-82`) plus the `--tile` clamp. Their tree carries eleven ops and a
`state save/load` store; this one has three ops and no store, so the items were
judged one by one against `562ce7c` and wired by hand where the defect exists
here. Measured on `562ce7c` before the port: **17 of the new argument assertions
fail**, an unknown key in `plan.json` reaches Chrome, and two written suites are
never run (see below).

### 20차 — taken

| id | what this tree was missing (measured 2026-12-02) | what was taken | tests |
|---|---|---|---|
| P-74 + P-82 | a **missing value or positional** was not an argument error. `run.sh read <url> --depth` ended rc=1 with empty stderr (the `shift 2` failing under `set -e`), and `${1:?usage: …}` printed the shell's `line 743: 1: usage: …` with rc=1 — the code this tree's page failures use, so a typo read as a site that refused. Twelve `${N:?}` sites in `run.sh`, four value options (`--depth`, pdf `--paper/--margin/--scale`), `batch.sh`'s steps file and `fetch.sh`'s URL had it. P-82 is the three lanes their sweep left (`waitstate`/`check`/`select`); only `check` exists here | `opt_value`/`need_arg` in `bin/run.sh` (one sentence, exit 2, before a browser, socket or request — the same place `opt_refuse` refuses an unknown option), applied to all twelve `${N:?}` sites this tree had (incl. `-f`, checked before `arm_idle`) and the four value options, plus `batch.sh`/`fetch.sh` in their own words | `tests/test-arg-guard.sh` **47/0** (was 28/0): 15 new assertions — value-option-with-none (silent rc=1 before), each lane's missing positional (shell text + rc=1 before), `-- -5` still expressible, no verdict line, no socket, no file. On `562ce7c` the same 15 are **17 FAIL** in the suite (the two lane scripts included) |
| P-77 | an unknown key in `plan.json` was **dropped, not refused**: `"limt": 50` on `fetch_extract` ran with the default cap, `"signals"` instead of `"signal"` turned the `auth_check` signal off (the check is guarded by `s.signal !== undefined`), and `"concurrency": true` passes as 1 because `Number(true)` is 1. Nothing compared the plan's keys to the runner's | `bin/plan-schema.mjs` (new, pure: the plan keys and the step keys of THIS tree's three ops — `params`/`concurrency` are real `fetch_extract` keys here — plus `foreach` only where expansion happens, and type checks that do not coerce), called once from `validatePlan()` so the refusal stays pre-flight; range warnings are printed as `plan_schema_warning=` unless `--quiet` | `tests/plan-schema-cases.mjs` **22/0** + `tests/test-plan-schema.sh` **30/0** (module cases, syntax, five end-to-end refusals through `plan-replay`, no socket); on `562ce7c` the same suite is **1 PASS / 7 FAIL** and the unknown-key plan **starts a daemon** |
| P-75 | `ALL` and the `case` labels are two lists that can disagree, and a suite can be written, measured by hand and never run again. Measured here: `tests/test-rate-limit.sh` (143 lines) and `tests/test-vault-route.sh` (118 lines) are named nowhere in `run-tests.sh` and not run by any suite it dispatches | `tests/test-suite-registry.sh` (new): `bash -n` of the three files, ALL parses and is unique, the `Suites:` comment names the same set, ALL ↔ labels both ways, every dispatched script exists, this suite is registered, and every `tests/test-*.sh` is dispatched directly or by a dispatched suite (one level — `portcases` runs `test-doctor-perms.sh`) or sits in `KNOWN_UNREGISTERED` with its reason; a stale row fails | `tests/test-suite-registry.sh` **10/0**; it reports `test-doctor-perms.sh(test-port-cases.sh)` as indirect and the two orphans as `not dispatched (by decision)` |

### 20차 — deliberately not taken

| item | why not |
|---|---|
| `--tile` clamp (`tile_capped=1 tile_req=`, `tileClamp`/`tileNote`, `shot-plan` fields) | It clamps a `shot --full --tile N` band capture against the window height. `shot` here is viewport only and `--tile` is refused by name (P-69 row); the band loop, `band_px=` and `tile_req=` sit on machinery this tree never took (13차/17차/19차 “not taken”, P-39). Nothing to clamp until `shot --full` exists — and their own report keeps `mut=` sample work open. |
| P-80 `doccli` (usage↔`skills/pickle-ultra-browser/SKILL*.md` both ways) | Their document pair is a `skills/` tree this repo does not have; the comparison would have to be rewritten against `README.md`. The defect it locks — help promising a flag the parser refuses — was checked by hand here: the README's only mentions of `--full/--tile/--leann` are the P-69 note that they are refused. Candidate, not a port. |
| P-80 `state load --no-verify` documentation, P-81 (`ls_dropped=`/`ls_skipped=` on load) | Both ride on `state save/load/check` (`bin/state-file.mjs`), which this tree has never had (13차 P-14/P-33, 18차 P-67, 19차 P-70). A report about a store that is not here would be a field with no referent. |
| P-76, P-78, P-79 | Not in the 20차 report and not in its patch (`grep P-76/P-78/P-79` = 0 hits): their queue, not their work. Nothing to judge. |
| `commit_missing` A/B samples (§3), the regression totals (§5), `ai-gw` `c0307a7` (§7) | Research on their fork's diagnostics, numbers for their 276-file tree, and another repository (`pickle-ai-gw`, already ahead here). No code to take. |
| their `dist/`, their new suites as files, `install-logs/`, `port-queue.md` | Always rebuilt here / re-hosted in this tree's runner / not source / not this tree's format. |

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
| `nav-diag`, `drain_after`, framespop group split, `fake-cdp` extensions | Their fork's diagnostics and runner internals; this runner uses stop-before instead. (`drain_after` revisited in 23차: taken as `tests/drain.sh` — see below — after `guard`/`selftest` were measured leaving 11 Chrome processes behind.) |
| `doc-bundle-14` | Documents commands this tree does not have. |
| their `dist/` bundles | Always rebuilt here with `bin/build-dist.mjs` (6 bundles). |

## Upstream duplicates (do not re-port)

na9's 11차 queue item "merge upstream `8872d77e` / `3b63cb88`" is already in this
tree's history (`8872d77`, `3b63cb8`, `892b796`); they stopped at `11ebd44` and
saw those two commits as new.

## 21차 drop (2026-12-02): one item taken

Their patch is cumulative from `11ebd44` again (296 files, +62,168 −840); the pure
21차 delta is the four items below. Measured on this tree before each decision.

### 21차 — taken

| id | what this tree was missing (measured 2026-12-02) | what was taken | tests |
|---|---|---|---|
| P-83 | `skill.json` was checked by nothing but "is a JSON object". Measured here: `"writes":"true"` (string) passed the gate — `skill.scope?.writes === true` is false, so a folder that declared writes was read as read-only; `"methods":"POST"` passed and fell back to `['GET']`; `"typo_key":1` was ignored; and `"plan":"../outside/plan.json"` was opened (`plan-replay: ../outside/plan.json is not valid JSON: /tmp/skt/outside/plan.json`) | `bin/skill-schema.mjs` (new, pure: the keys this runner reads — `skillId, origins, riskClass, scope{paths,methods,writes}, plan, extractors, auth{loginUrl,selectors,vaultSite,sessionSignal}`, plus `notes`/`version`/`schemaVersion:1` as the metadata this tree's fixtures already write; a wrong type is named, not coerced; `scope.interactions` gets its own refusal because this build has no interaction ops), called from `loadFolder()` in `bin/plan-replay.mjs` so its refusals join `validatePlan()`'s before Chrome; `plan`/`extractors` must be one file-name segment in the folder and are refused with rc=2 before the file is read. `--compile <dir>` (new, small) runs that gate alone and prints the same one-JSON shape | `tests/skill-schema-cases.mjs` **49/0**; `tests/test-skill-schema.sh` **16/0** (seven folders through `--compile`: the fixture shape and a folder-carried `plan:"flow.json"` compile, string `writes`/`methods`, an unknown key, an origin with a path, a relative path and `interactions` are each refused with the token that names them, an outside plan is named before it is read and its marker appears nowhere, no socket, no Chrome, `--help` states the rule, the suite is registered). Before the port there is no `--compile` and no schema: the same folders reach the daemon with those holes |

### 21차 — deliberately not taken

| item | why not |
|---|---|
| P-84 (`manifest.yaml` table fields: `verified_by:`, `sources: [123]`, `scope_limits: none`) | The whole feature — `bin/skill-manifest.mjs`, `--manifest`/`--check-manifest`, the `domain-skill-manifest.md` format — has never been in this tree, and there is no `manifest.yaml` anywhere in it (`git grep manifest.yaml` = 0). The rule locks a document this build does not write or read; P-84 is 4 files +123 −5 inside that module. Nothing to hang it on until the manifest feature is ported. |
| `PUPage.goto()` daemon-internal recovery (21차's core: `_recoverInProcess`, `_rebuildTab` close-first, empty-tab reload skip, `_lastNavRecover`, `daemonRecoverAllowed`, `%%NAVRECINT%%` in `run.sh`) | The trigger for it does not exist here. This tree's `goto()` waits on the load event with a 15s timeout and has no loaderId/commit check; there is no `nav-diag`, no `starve-marker`, no `_withSessionRetry`, no `recover-plan.mjs` and no `recover=` field (13차/16차/18차/19차/20차 "not taken", unchanged). `_rebuildTab` close-first is an ordering inside a recovery path this daemon does not have, and `%%NAVRECINT%%` is a new field on a verdict line that never prints `recover=`. Porting the vocabulary without the signal would ship a field that always says nothing — the same reason 19·20차 were held. Their own report is honest that the success sample is one: what changed is the path, not a proof that the path is reached. |
| `--tile` `mut=` samples (§4), `ai-gw` `9a37ab4` round trips and the Gemini consults (§5), the regression totals (§6) | Samples from their fork's `shot --full --tile` (this tree's `shot` is viewport only and refuses `--tile` by name, P-39), and another repository (`pickle-ai-gw`, already ahead here). No code to take. |
| Upstream `562ce7c` commits (§3: `78e0c82`, `f4e9d66`, `2e04bf5`, `dd8f93f`, `562ce7c`) | Verified here, not taken because already deeper: P-69 unknown option (`run.sh` `opt_refuse`, `argguard` 47), P-71 `chain.sh` two arguments and `fetch.sh` one (`test-chain-vault.sh`), P-72 `batch.sh` step grammar (`tests/test-arg-guard.sh` §7: a broken step is a failed step, `steps=4 ok=0 fail=4`). `dd8f93f`'s `test-arg-guard.sh` asserts that `shot` does **not** accept `--full/--clip/--ref/--tile` — in this tree those are refused too, but the file also pins their wording and their extra assertions are written against a larger parser; taken as-is it would pin another tree's contract. `562ce7c` is docs. |
| their `dist/`, `skills/` tree, `install-logs/`, `port-queue.md`, new suites as files | Always rebuilt here (and `plan-replay` is not bundled), documents for commands this tree lacks, not source, not this tree's format, and re-hosted in this runner's style. |

## 22차 drop (2026-12-03): one item taken

Their patch is cumulative from `11ebd44` again (272 files, +63,820 −804); the
pure 22차 delta is four things — two `ready` patches from their 37·38차
(`P-85` config.env, `P-86` state-file `_pickle` meta), a return to the 21차
recovery order in the daemon's navigate, an `ai-gw` upstream merge, and their
own regression numbers. Measured on this tree before each decision.

### 22차 — taken

| id | what this tree was missing (measured 2026-12-03) | what was taken | tests |
|---|---|---|---|
| P-85 | `config.env` is the one file this tree *sources*, and it was applied with no witness. Measured here: `PICKLE_ULTRA_HEADLESS = 1` (spaces around `=`) → `run.sh` dies rc=127 before any command (bash ran a command with that name under `set -e`); `PICKLE_ULTRA_EPHEMERAL=1` with a CRLF → value `1\r`, every `= "1"` reads it off; `PICKLE_ULTRA_EPHEMERAL=true` → off; `PICKLE_ULTRA_HEADLES=0` → exported and read by nobody, no note | `bin/config-schema.mjs` (new, pure: a line is `not-assignment`/`bad-key`/`extra-words`/`unbalanced-quote`, a value is `bad-value` for the typed keys, a repeated key with a different value is `duplicate`, a Windows ending is `crlf`, an unknown `PU_*`/`PICKLE_ULTRA_*` key is `unknown-key` with a nearest-name suggestion, and a foreign variable is left alone. The vocabulary is read from `bin/*.sh|mjs|py`, not written twice; `TYPED` is exactly the 8 keys `config.env.example` documents, and the suite compares them both ways). `pu-config.sh` gains the runtime witness: a line that is not `KEY=VALUE` is named on stderr, a file `bash -n` refuses is **not sourced at all**, and `set -e` is suspended for the source only (`PU_CONFIG_SKIP_CHECK=1` restores the old path). `doctor.sh` prints `config-values` (PASS/WARN) and `config-syntax` (FAIL, never critical) | `tests/test-config-schema.sh` **62/0** — the module's judgements, the `TYPED`↔example lock, the runtime A/B (before: the same file is rc=127; after: rc=0, the line is named, the rest applies), and doctor's three lines on a fake tree. Suite registered as `configschema` |

### 22차 — deliberately not taken

| item | why not |
|---|---|
| P-86 (`_pickle` block of a `state save` file read through `readMeta()`: closed key set, version named, landing URL limited to absolute `http(s)` without credentials) | The store it describes is not in this tree: no `bin/state-file.mjs`, no `state save/load/check` command, no `_pickle` key anywhere (`git grep _pickle` = 0). The only `--state-file` here is `vault-login`'s **output** record (written, never read back), which has no `_pickle` block. Same premise as P-14/P-33/P-67/P-70, held since 10·13·19·20차. The rule would sit in front of a reader that does not exist. |
| `commit_missing` → reload-first recovery (`reloadStepPlan`, `PU_NAV_RECOVER_RELOAD=skip`, `reload_failed=1` + one more navigate, removal of the weight-based skip) | Two reasons. The mechanism is absent: this `goto()` is a load waiter with a 15s timeout and no loaderId/commit check, there is no `nav-diag`, no `recover-plan.mjs`, no `recover=` field (13·16·18·19·20·21차, unchanged), so `reload_failed=1` would print on a line that never prints `recover=`. And their own 22차 measurement **refuted** the hypothesis this item started from — skip-first gave `recover_ok=0` 2/2 (556·576ms) while reload recovered in 473ms — so the item's net change is a return to 21차's order plus one fallback inside a path this tree does not have. Porting the vocabulary without the signal would ship the same empty field 19·20차 refused. |
| `ai-gw` upstream `c43c480` (`b1d67cc` + three chat-cleanup fixes) and its live round trips, the Gemini consults, the leftover-conversation report | Another repository (`pickle-ai-gw`, already ahead here), and their account state — no code for this tree. |
| Their regression totals (103 suites / 2,100 PASS, framespop 107, `dist/` rebuild, doctor 20) | Their tree's numbers, not a claim about this one. |
| `tests/run-tests.sh` thread gate / `drain_after` leak stop (the 23차 candidate: stop + sleep after `leaks=1`) | This runner is a different, smaller runner and already stops the previous daemon before each browser suite; the gate and `drain_after` are their fork's internals, recorded "not taken" in 13차 (`nav-diag`, `drain_after`, framespop group split). Their §4 also shows the leak path is still open on their side — it is a 23차 item for them, not a fix to take. *(Revisited when 23차 arrived: `guard`/`selftest` were measured leaving 11 Chrome processes behind in this tree too, so this line is superseded by the `test isolation` row of the 23차 table below.)* |
| `.gitignore` `browser/`, `skills/` documents, `dist/` bundles, new suite files, `port-queue.md` | `browser/` is already ignored here; the skill documents describe commands this tree does not have; `dist/` is always rebuilt here with `bin/build-dist.mjs`; suites are re-hosted in this runner's style (as in every earlier drop). |
## 23차 drop (2026-12-03): three items taken

Their patch is cumulative from `11ebd44` again (287 files, +69,527 −807); the pure
23차 delta is the ten `ready` pages of rounds 39~46 (`P-87`, `P-90`~`P-97`), the
test-isolation work (`tests/drain.sh`), the `rebuild=tab` recovery step and the
blank-tab sentence. Measured on this tree before each decision.

### 23차 — taken

| id | what this tree was missing (measured 2026-12-03) | what was taken | tests |
|---|---|---|---|
| P-87 | A verdict line printed `url=` = `location.href` whole. Measured here against a local fixture: landing on `/auth?code=SECRETVALUE123&state=xyz` printed the code, and README tells a caller to copy that line into its log. The masking sites in this build: `result_line()`, the bare `type`/`check`/`scroll` address line, `batch-urls`' re-print and its skipped-URL warning | `bin/url-mask.mjs` (new, pure: scheme/host/path and parameter order kept; a query value becomes `<masked>` only when its NAME is a credential name — exact `VOCAB` plus `SUFFIXES`, `code`/`key`/`sig`/`auth` exact so `postcode=`/`monkey=` stay; userinfo `…@`; token-shaped fragment `#<masked>`; `masked=N` once; a URL with nothing to hide byte-identical), `bin/pu-config.sh` `pu_url_fields`/`pu_url_value`/`pu_url_lines` (one shell entry, falls back to the input when node is missing, skips the process for a URL with no `?`/`#`/`@`), wired at the four sites | `tests/url-mask-cases.mjs` **75/0** (rule edges incl. idempotence and five line shapes); `tests/test-url-mask.sh` **17/0** (three syntax checks, rule, three helpers, four wiring locks, residue count, registration) |
| P-96 (contract half) | The engine's stdout was described in prose only; `PU_DETECT_ENGINE` (used by `tests/test-detect-failure.sh`) swaps the engine, and nothing pinned the key set or the type of each value a replacement has to keep. The F-RATE half of P-96 was already here (commit `3052098`) | `class Contract` in `tests/test-detect.py`: `sorted(keys) == [code, engine, reason, score, signals]`, every `code` in the engine's set, `engine`/`reason` str, `score` int, `signals` dict | `detect` **30/0** (28 → 30) |
| test isolation (`tests/drain.sh`) | `guard` ended with 11 Chrome processes / 127 threads and `selftest` 11 / 126; a single-suite invocation kept them for good, because the old runner stopped the previous daemon only before a hardcoded list and waited a flat `sleep 1`. On this host (`RLIMIT_NPROC=256`, ~128 threads per tree) that is a quarter of the budget for the next suite — the same failure na9 measured as `navrecover` 3/6 bundled vs 9/0 alone | `tests/drain.sh` (policy: a leak is **only** "more Chrome processes than the suite started with"; unreadable probes are noise; `drain_stop` polls until the tree is gone, floor 1 s / budget 6 s; `drain_before` only after a leak seen in this run, so a one-suite call cannot kill the user's own daemon), wired into `tests/run-tests.sh` around every suite, summary `leaks=`/`drain_stops=`/`pre_stops=`, `PU_TEST_DRAIN=0`/`PU_TEST_PRESTOP=0`. This revisits the 13차 "not taken" line above | `tests/test-runner-gate.sh` **46/0** (ten rule cases against the measured numbers, floor/settle, five pre-stop cases, seven runner-wiring locks, both ends executed with stubbed probes); a real `guard` run ends 0 procs with `leaks=1 drain_stops=1` |

### 23차 — deliberately not taken

| item | why not |
|---|---|
| P-89 doctor table (`bin/doctor-checks.mjs`, `doctortable`) | The defect class is real here (a renamed check, a flipped `critical` flag, or a new undocumented check is invisible; this tree's `doctor` suite already prints 16 labels and three suites assert only some of them), but the port is a table of every check + `--markdown` + README markers + a ~250-line lock suite — a round of its own. Held for a dedicated pass; the measured gaps are `python3`, `chromium-libs`, `state-dir`, `tmp-dir` (no test names them) and the `critical` flag of every check except `vault`/`procs`. |
| P-91 environment-variable table (`bin/env-vars.mjs`, `envvars`) | Same class, bigger: this tree reads **63** `PU_`/`PICKLE_ULTRA_`/`UB_` names in `bin/*` and the bootstrap, and README names **13** (measured 2026-12-03). The automated half (`--check-source`, the set comparison) is the useful part; the table itself is 63 hand-written audience/description rows for THIS tree and would be guessing if generated mechanically. Their 579-line table is written for their 132-name fork. |
| P-90, P-92, P-94, P-95, P-97 verdict-field table (`bin/chain-fields.mjs`, `chainfields`) | The whole feature — a table of every field a verdict line may carry, `--check-groups --find`, the `helper_fields` count — does not exist in this tree and neither does the P-90 table it extends. Porting the extensions without the table would ship a checker with nothing to check; P-90 itself (1,220 lines) is a round of its own. |
| P-93 `reload_fallback` comment correction (`bin/reload-nav.mjs`) | `reload-nav.mjs` is not in this tree, and neither is the reload vocabulary the comment is about (`reload=`, `reload_failed=`). A comment in a file that does not exist here. |
| `rebuild=tab` (`bin/cdp-daemon.mjs` `_recoverInProcess`/`_rebuildTab`), the blank-tab sentence (`reload=skipped reload_why=blank`), `bin/recover-plan.mjs` | This daemon has no in-process recovery, no `nav-diag`, no `recover=`/`reload=` fields and no `recover-plan.mjs` (13차~22차 "not taken", unchanged). Their item changes the *path* inside a subsystem this tree does not have; the vocabulary without the signal would print a field that always says nothing. Their own report says the evidence is a fake browser only. |
| `ai-gw` `9cfd410` (rows wait + open this run's conversation URL), the Gemini consult, the regression totals, `--tile` `late_imgs`/band-boundary samples | Another repository (`pickle-ai-gw`), their account state, their fork's suite totals, and `shot --full --tile` (this tree's `shot` is viewport-only and refuses `--tile` by name, P-39). §4 of their report lists the band-boundary duplicate and the `late_imgs` meaning as unresolved for their own 24차 — samples, not code. |
| their `dist/`, `skills/`, `port-queue.md`, new suites as files | Always rebuilt here, documents for commands this tree lacks, not source, and re-hosted in this runner's style. |

## 24·25차 drop (2026-12-04): two items taken

Both patches are cumulative from `11ebd44` again (24차 315 files, 25차 319), so the
pure 24차 delta was measured against their own 23차 tree (`diff -ruN` of the two
applied trees: **20 files**) and 25차 against 24차 (**17 files**). Almost all of it
lands in modules this tree has never had — the banded `shot --full` walk
(`bin/shot-bands.mjs`, `bin/png-tile.mjs`), the verdict-field table
(`bin/chain-fields.mjs`) and the 25차 help/exit-code index (`bin/exit-codes.mjs`).
Two findings did apply, and both were real defects here.

### 24·25차 — taken

| id | what this tree was missing (measured 2026-12-04) | what was taken | tests |
|---|---|---|---|
| 24차 test isolation, pid identity + pre-suite gate | The 23차 drain could only count Chrome processes **of this tree** (`--user-data-dir=<state>/profile`). Five suites here boot their own temporary state, and `run.sh stop` cannot reach those browsers, so the tree-scoped count reads 0 and the leak stays invisible while it holds ~128 of the 256 threads this host allows. Measured: `argguard` and `guard` each end with 11–14 Chrome processes and ~197 threads | `tests/drain.sh`: `pu_chrome_pids_any` (every Chrome of this uid), `pu_pid_new` (what appeared while the suite ran — the only identity a state directory cannot give), `drain_kill_cmd` (TERM, then KILL after the settle budget), `drain_stop label c0 [pids]` (`ended="…"`, `(KILL)` on the line), and both ends of the runner now pass the pid set (`drain_after` 4th arg, `drain_before` against `BASE_CHROME_PIDS`); a suite whose leak only the pid set sees is still a leak. `tests/run-tests.sh`: `BASE_CHROME_PIDS` at run start, `proc_gate` before each suite (waits ≤10 s for pids this run grew, then names them — a warning, never an abort), summary `kills=`/`pgate_waits=`/`pgate_stuck=`, `PU_TEST_PROCGATE=0`. The 23차 switch semantics are unchanged, and a caller that passes no pid set keeps the old rule | `tests/test-runner-gate.sh` **46 → 81** (six `pu_pid_new` cases, TERM/KILL order, a hidden leak found by pid only, a pre-existing browser spared, no-p0 = no guessing, pre-suite stop on a pid-only leak, nine runner-wiring locks, and the gate's own text run with stubbed probes) |
| 25차 P-108 (+P-106, +P-112's useful half) | `--help` was answered as a failure by five entry points: `batch.sh --help` → "steps file not found" rc=1, `chain.sh --help` → "인자가 모자란다" rc=2, `fetch.sh --help` → "알 수 없는 옵션" rc=2, `vault-perms.sh`/`doctor.sh --help` → usage on stderr rc=2, and `idle-stop.sh --help` **started the watchdog** (still running at 60 s). A caller checking `cmd --help && use-it` read every one as broken. `selftest.sh --help` exited 0 but printed `sed -n '2,25p'` — a fixed range that walked into the code and, once the header grew, stopped before its last lines (P-106) | every `-h|--help` is the file's **own header**, cut at `set -uo pipefail` (not a line number), on stdout, exit 0 — `batch.sh`, `chain.sh`, `fetch.sh`, `selftest.sh`, `vault-perms.sh`, `doctor.sh`, `idle-stop.sh`; argument contracts unchanged (no steps file 2, missing steps file 1, missing mode/URL 2, unknown option 2). Also `run.sh` states its exit codes for the first time (0 ok / 1 ran and failed / 2 usage · browser not touched / `batch` passes its child's 0/1/2 · 3/4/5 belong to `chain.sh`), and a dash-leading word that is not `-f` is refused with exit 2 **before** the state dir or a browser — it used to fall through to the inline-JS branch and be eval'ed (`run.sh --nope` → daemon boot, `ReferenceError: nope is not defined`, rc=1) | `tests/test-help-exit.sh` (new suite `helpexit`) **80/0**: rc + the whole header byte-for-byte against an independent read of the file, quiet stderr, `-h` identical, the two old failure sentences gone, eight argument-contract cases, the exit-code sentence and its two facts (`run.sh` has no `exit 3/4/5`, `chain.sh` has all three), the help routing, registry |
| 25차 P-110/P-113 help routing | A word after `--help` was ignored: `run.sh --help state` printed the whole 41-line manual and exited 0, so a caller could not ask about one command, and a typo in a plan cost the whole manual to catch | `run.sh --help <cmd>` prints that command's lines — a usage line starts with exactly two spaces, its continuations with more, and the column ends at the first run of two spaces (this manual puts the description on the same line); `--help commands` prints the 18 names one per line; an unknown word is refused (exit 2, the list on stderr) instead of answered with everything; two words are refused. A name may carry a second one (`open|read`, `keep | resume`), which the manual writes both ways | the same suite — the list, twelve names present, **every name the list prints answers its own section** (one rule for the list, the match and the print), `--help open` has `--diff` and no other command, `--help batch` is one line, unknown word 2 + list, two words 2 |

Measured after the port: 40 suites, **1,252 PASS / 1 FAIL / 5 SKIP** in chunks
(`detect`…`helpexit`), plus `intake` which cannot run in this sandbox (it drives
the `gog` Sheets skill; exited 2 with no suite line, before this port too). The one
FAIL is `features` — `scroll` (F-TIMEOUT 60.1 s) when it runs right after `leak`,
`extract` or `concurrent` (F-NET) on other runs, and **17/0 alone**; it reproduces
with `PU_TEST_DRAIN=0 PU_TEST_PROCGATE=0` (the new isolation off) and the failing
case changes between runs, so it is this host's browser flake, not this port. A
bundled run now ends `leaks=1 drain_stops=1 kills=1` with 0 Chrome processes left.

### 24·25차 — deliberately not taken

| item | why not |
|---|---|
| 24차 `P-99`, `P-100`, `P-102` (chain-fields `call`/`lift`/`outside` shapes, the `%%GROW%%` re-splice rule) | `bin/chain-fields.mjs` does not exist here and neither does the 139-field/24-group table it extends — this tree prints verdict lines and documents them in README §2, with no generator to lock (13차~23차, unchanged). `%%GROW%%` itself: this build has no `--grow-watch`. |
| 24차 `--tile` seam dedupe (`bandOverlap`, `minRun`/`minDistinct`/periodic guard), `fixed_late=`, `band_dup=`, `late_imgs`/`below_cap_imgs` split, the `/band-shift` fixture, the 4 Neon consult | All of it lives in the banded `shot --full` walk this tree does not have: `bin/shot-bands.mjs`, `bin/png-tile.mjs` and a daemon band loop are absent (`shot` is viewport-only and refuses `--tile` by name, noted in 23차). The Gemini answer was a rule for reading `capped=`/`grow_px=` on a band line that is never printed here. |
| 25차 `P-106`'s flag-completeness half (`--race`, `--reuse-report`, `--reuse-check` in `batch.sh --help`) | This `batch.sh` has no option loop at all — it takes the steps file positionally and nothing else, so there is no accepted-but-undocumented flag to find. The header-completeness half (a fixed `sed` range) was taken and is locked by `helpexit`. |
| 25차 `P-112` whole exit-code table (`bin/exit-codes.mjs`, 484 lines, 30 rows over 8 entry points) | The defect it fixed in their tree — a skill claiming `run.sh` returns 3/4/5 — does not exist here (`README` and `chain.sh`'s header both attribute 3/4/5 to `chain.sh` correctly; measured `grep` on `run.sh`: no `exit 3/4/5`). The table would have to be re-derived for this tree's seven entry points and their ~30 exit sites, and it is a documentation artifact, not a behaviour. The **useful half** (a caller reading `--help` gets the codes) was taken into `run.sh`'s usage and locked by `helpexit`. |
| their `P-113` `helproute` | **Not in either delivered patch** (`grep -c helproute` = 0 in both, measured). Their 25차 help work is `helpindex` (P-110), which was taken; `helproute` is a later round's item and cannot be selected from this input. |
| 25차 `ai-gw` `ef09de8` (`trackChatSettled`, multi-pass `cleanupChats`), `batch --race` samples, `dist/` freshness, their suite totals | Another repository (`pickle-ai-gw`), their fork's measurements, and their build. Their own report says the ai-gw commits are local and unpushed pending a decision — not this repo's to carry. |

## Judgement gate (2026-12-03): `route=script | llm | chain`

Not a na9 drop — this one is the tree's own answer to a caller's rule: "if there is a
script for the site, use it; if there is none and a model is configured, let the model
decide from natural language; if there is no key, scripts only."

| id | feature | where | how it was verified |
|---|---|---|---|
| NL-1 | one gate decides the route by fact, not by a domain table: `skills/<host>/skill.json` → `route=script` (its plan runs through `plan-replay`), else a configured model → `route=llm`, else the default chain → `route=chain` | `bin/nl-run.sh` (settings + config.env), `bin/nl-run.mjs` (route, read, plan, execute) | `tests/test-nl-route.sh` — route cases with and without each setting, an on-disk skill, `--no-llm`; `route=script` live against the installed `skills/lms.kyonggi.ac.kr` |
| NL-2 | the model's plan is untrusted input and is held to a rulebook before anything runs: six commands, typed/length-checked arguments, same origin, no `user:pass@`, no sign-in/checkout/payment/order path, `click`/`type` only with `--allow-actions`, password fields refused | `bin/nl-plan.mjs` (`parsePlan`, `validatePlan`, `stepArgv`), `tests/nl-plan-cases.mjs` | 56 module cases (0 FAIL) plus end-to-end refusals: cross-origin → `F-PLAN` with nothing executed, click without permission → refused, both after exactly one re-plan |
| NL-3 | the page is read by L0 first and the model is shown text + a content-area element outline (selectors, hrefs, per-tag counts); L1 only when L0 could not read, and never for `F-AUTH`/`F-BOT`/`F-IP` | `bin/nl-run.mjs` `readPage`/`outlineOf`, `bin/page-outline.py` (new), `bin/fetch.sh` `--html-out FILE` | outline cases (nav skipped, `javascript:`/`#` links dropped, selector hints, omission note); `--html-out` writes only on `status=ok` — a 403 page leaves no file |
| NL-4 | a failed step is re-planned once with the failing line; a second failure is `F-PLAN` (exit 10), an endpoint failure `F-LLM` (exit 11, one retry on 429/5xx), an unreadable page `F-READ` (exit 12) | `bin/nl-run.mjs`, verdict line `%%NL%%` | stub-executor and fake-endpoint cases: bad JSON → one re-plan → ok; step failure → two calls → `F-PLAN stage=exec`; `http:500` → two calls → `F-LLM`; 403 page → zero model calls |

Deliberately not built: a second daemon or service for judging (the gate is one process
that exits), a learned cache of plans (a plan that works twice is a site skill — that is
what `skills/` is for), and any provider-specific request field (the endpoint contract is
the OpenAI-compatible `chat/completions`; a key is named by an environment variable, never
stored here).

## 26·27·28차 drop (2026-12-05): two items taken, both real defects here

The three delivered patches are cumulative from `11ebd44` again (26차 296 files at
that round's own upload, 28차 306 files, 4.56 MB), so the 26~28차 delta was measured
against their own 25차 tree: `11ebd44` + 25차 patch and `11ebd44` + 28차 patch, applied
into two directories, then `diff -ruN` (**44 changed files, 6 new: `bin/batch-fields.mjs`,
`bin/ref-paths.mjs`, `bin/procs-budget.mjs`, `tests/fp-ledger.sh`,
`tests/test-frame-resume.sh`, `tests/test-frames-progress.sh`, `tests/test-dist-stamp.sh`,
`dist/.sources.tsv`**). Almost all of it lands in modules this tree has never had, or in
their framespop lane (this tree has no `test-frames-popups.sh`). Two findings did apply,
and both were measured defects here before the port.

### 26·27·28차 — taken

| id | what this tree was missing (measured 2026-12-05) | what was taken | tests |
|---|---|---|---|
| 28차 P-131/P-133/P-135 bundle freshness | `doctor` compared **one entry file per bundle, by mtime, for three of six** bundles (`vault-sheet.mjs`, `vault-form.mjs`, `intake-all.mjs` were in neither list) while its verdict said "6 bundles present and newer than their sources"; a bundle is built from more than its entry (`dist/vault-intake.mjs` = four tools + `lib.mjs`, `dist/cdp-daemon.mjs` = its imports); and `dist/` is committed here, so mtime cannot answer at all. Measured: a stale `dist/vault-sheet.mjs` read PASS | `bin/build-dist.mjs` writes **`dist/.sources.tsv`** (`# pu-dist-stamp 1`, every file esbuild read per bundle with its sha256, 23 rows) using the metafile; prints and `chmod`s only what it wrote and names leftovers; `bin/pu-config.sh` gains `pu_dist_pairs` (the one six-row table), `pu_dist_stale` (`#mode stamp|entry|badstamp` + `<bundle>\t<why>`), `pu_dist_extra`, `pu_sha256`; `doctor`'s `dist` answer reads that rule (`stale bundle(s): … changed: …`, `no build stamp — entry files only`, `build stamp not understood`, stray file → WARN), its count comes from the table, and `--rebuild-dist` reports the new stamp | new suite `diststamp` **29/0**: table vs builder, this tree's stamp (header, every bundle, files + sha), a changed source names the bundle **and** the dependent bundle, a deleted one says `missing:`, an untouched bundle stays fresh, a bundle with no stamp row is named, `entry`/`badstamp` fallbacks, stray file ≠ stamp, doctor wiring (no second pair list) |
| 28차 P-119/P-127/P-129/P-130 entry-point `--help` and `--json` | `bin/vault-login.mjs --help` → rc=2 usage on stderr; `vault-sheet.mjs --help` → rc=2; `vault-sheet.mjs status --from-json F` → `unrecognized arguments` for an option its own usage line advertised; the six `extensions/vault-intake/*.sh` answered `--help` only after sourcing the config and finding node (`PU_TOOLS=<empty> bash … --help` → `fail code=node`, rc=1); `vault-intake-route.sh --help` printed its header **plus six code lines** (`sed -n '2,40p'`); its `--json` line was a `python3 -c` in a file that already requires node (no python3 → no line, exit 0 unchanged) | every one of the six `.sh` files: header grown (pass-through options, `fail code=node`, `2 unknown option`) and a `-h|--help` case right after `set -uo pipefail`, before `pu-config.sh` and `pu_node`; `vault-login.mjs` one `USAGE` constant printed on `--help` (stdout, 0) and on the missing-argument path (stderr, 2); `vault-sheet.mjs` `USAGE_INIT`/`USAGE_STATUS` per subcommand, `--help` → both, `status` refuses init's five options with `error: --from-json belongs to init`; `vault-intake-route.sh` header cut at `set -uo pipefail` (not a line number), `--help` answered before config/node **anywhere in the argument list**, and `json_out` in node with the same separators/key order | `helpexit` **80 → 119** (rc / whole header / quiet stderr / `-h` for six extension entry points **with no node on any path**; route.sh prints no code line; `vault-login` and `vault-sheet` help, status option ownership, no-argument rc=2; the `--json` line parses and carries the same key order; no `python3` invocation left in the route) |

Measured after the port: see README's suite table and the round's regression line. The
`dist/` rebuild is byte-identical for the five bundles it did not change (checked with
`cmp` against the committed copies before the vault-sheet edit), so the stamp adds data,
not new bundle bytes; `vault-intake.mjs`/`vault-sheet.mjs` changed because
`vault-sheet.mjs` did.

### 26·27·28차 — deliberately not taken

| item | why not |
|---|---|
| 28차 `armAutoAttach` `filter:[{type:'page'}]`, `--popup-via-target` pausing for scoped refs, the popup line's `autoattach=skipped` field, `repro-oopif-popup.sh` | This daemon has **no popup-adoption machinery at all**: no `--popup-via-target`, no `--popup-autoattach`, no `Target.setAutoAttach`/`waitForDebuggerOnStart`, no `autoAttachNeeded`/`popupAutoAttachAdopt` (`grep autoattach bin/cdp-daemon.mjs bin/run.sh` = 0). It reports a popup as a browser-level `Target.targetCreated` signal with `openerId`; the 28차 change edits a page-script judgment this tree never runs, and the fixture it is measured on (`pvt-oopif-adopt`) is a case in their popup3 group |
| 26차 framespop group progress (`GROUP framespop/<g>` on stderr, per-group append log), 27차 `popup2`/`popup3` split, `tests/fp-ledger.sh` resume ledger, `frameprog`/`fpresume` suites, the 220 s popup3 budget | Their framespop lane (`tests/test-frames-popups.sh`, 942→966 lines, 8→9 groups) does not exist here, and neither does the runner branch it feeds. Both are answers to a suite that outlives the 300 s call cap; this tree's runner (41 suites) has no such lane, and adding one would mean porting the popup subsystem first |
| 27차 P-121 `bin/env-vars.mjs` scan boundary extended to `tests/`, P-119's `exit-codes` ENTRIES rows, P-124 `refpaths`, `batchfields`, `proc-budget` binary, 28차 P-127/P-128's `exit-codes` scanner (`process.exitCode`) | `bin/env-vars.mjs`, `bin/exit-codes.mjs`, `bin/ref-paths.mjs`, `bin/batch-fields.mjs` do not exist in this tree (the 25차 round declined the exit-code table for the same reason: it would have to be re-derived for this tree's seven entry points), and this `batch.sh` has no option loop or `%%BATCH-ADAPT%%` line for the `_src`/`unknown=` fields to sit on |
| 27차 P-126 doc (`한 호출 = 한 묶음`) | **Already here**: `docs/DAEMON-KEEPALIVE.md` gained that section in `fc509d3` (2026-12-04) from the same upstream measurement |
| 27차 P-113 follow-up — `run.sh --help chain` names `bin/chain.sh` (one routing table, `pu_help_routes_raw`) | Judged and not taken this round: the sibling entry points are documented by path in README §"Three lanes"/§"Self-test" and INSTALL, so the table would add a second list of programs to keep true (and a lock for each row) without a measured failure behind it. Their own table also names programs this tree lacks (`env-vars`, `chain-fields`, `reload-nav`) |
| 26차 `--help \| grep -q` SIGPIPE sweep (`schema`, `pdf`, `planschema`, `skillschema`) | Those four suites are not in this tree; the piped-`--help` shape was already removed from every suite here that had it (25차 port, and `helpexit` compares whole text, not a pipe) |
| 28차 `tests/` env-var table (140→154 rows), the `PU_TFP_*` rows, `PU_TOOLS` fix in `exitcodes`, their `dist/.sources.tsv` contents, their suite totals (116 suites, 2,690 PASS) | No env table here; no framespop runner switches to publish; their suite counts are their tree's |
| `ai-gw` local commits (`c0acb61`, `0604cb0`, `eadf538`), the 4 Neon consult, the old consult conversations, the `intake` sheet in their Drive trash | Another repository, their account state, and a user decision about their own Drive |

## 29·30차 drop (2026-12-06): the runner's own numbers taken, four halves of four items

The 30차 patch is cumulative from `11ebd44` again (313 files, 83,718 lines, 4.68 MB),
and the 29차 round was canceled with no report, so the delta was measured the only
way it can be: `11ebd44` + the 28차 patch and `11ebd44` + the 30차 patch applied into
two directories, then `diff -ruN` — **45 changed files, 2,699 lines**. About a third
of it is their framespop lane (`fp-ledger`, `frame-groups`, `frame-resume`), a third
their node resolver and suite-answer rule files, and the rest the runner itself. Two
real defects reproduced here, and both are in the runner this tree runs every time.

### 29·30차 — taken

| id | what this tree was missing (measured 2026-12-06) | what was taken | tests |
|---|---|---|---|
| 65차 P-139 runner totals + `--json` | The summary's totals were re-read from the transcript the runner had just printed (`sum_of` over `$SUM`). A failing suite echoes its evidence as `FAIL …` lines and those quote numbers: two stubs — `resend: PASS=3 FAIL=0` and a failing `snapfold` printing `FAIL totals run-tests: suites=2 PASS=99 FAIL=7` above its own `PASS=1 FAIL=1` — made the summary say **`PASS=103 FAIL=8` for a true 4/1**. There was no `--json` at all, and an unknown name returned before writing a SUITE line (`echo … >&2; return 2`), so the totals silently lost it | `tests/run-tests.sh`: every total is the `SUITE <name> PASS=<n\|?> FAIL=<n\|?> [SKIP=<n>] rc=<code> ms=<ms>` line the runner wrote for that suite (`head -1` per token, `?`→0, no re-reading of the block); per-suite `ms` measured around the suite; unknown name becomes `out="unknown suite: <name>"; rc=2` and goes through the same answer path; `--json [names]` (first argument) prints one line — `suites[]` rows `{suite,pass,fail,skip,rc,ms,answered,skipped}`, `total{pass,fail,skip,unparsed,ms}`, `failed_suites`, `skipped_suites`, `subset`, `suites_total` | new suite **`runnerjson` 45/0**: `--list` = `ALL` in order, the line parses with `python3`, key sets and types, totals = rows summed, the quoted `99/7` absent from every row and from the totals, each row equal to its own SUITE line, the summary's six counters equal to the JSON's, README's documented shape and `suites_total` equal to `--list`, and `total.ms` documented as not wall-clock |
| 64차 P-137 half: the reason a silent suite owes | A suite that died with its reason on stderr printed a bare `SUITE <name> PASS=? FAIL=?` and the reason survived only in `$TMPDIR/suite-<name>.log` (this is how the 26~28차 port found `helpexit` failing in the install tree: the reason had to be dug out). There was no `unparsed=` and no notion of a skipped suite in the totals | the runner prints the suite's last non-`FAIL`/`SKIP` sentence as `       ?  <text>` (160 chars) under the SUITE line, counts it in `unparsed=`, counts `SKIP`-with-exit-2 suites in `skipped_suites=` and marks their row `skipped:true` (`(skipped: not runnable on this host)`), and `answered:false` distinguishes "ran and passed nothing" from "did not answer" | `runnerjson`: a silent failure keeps its row and prints its sentence, a silent green suite says `(no output)`, a `SKIP`+2 stub is a skipped row and not a failure |
| 68차 P-146 half: one list | The runner's header carried a second copy of the suite list (`# Suites: …`), edited by hand for every new suite; na9's counterpart had drifted to **20 names of 122**. This tree had no `--list`, so the list had no printed home either | the header points at `--list` and keeps no names; `--list`/`-l` prints `ALL` one per line in run order; `tests/test-suite-registry.sh` asserts the header holds no `# Suites:` block, that the header names `--list`, and keeps the existing ALL↔`--list` order check | `suiteregistry` **10 → 11** (`header/no-hand-list`, `header/points-at-list`), `runnerjson` `list/*` |
| 67차 P-145 half: a synthetic tree from the runner's list | – (not a defect here yet: this tree has one suite that builds a synthetic tree, not five) | `runnerjson` reads the files its tree must contain from the runner's own `. "$HERE/…"` / `. "$TREE/…"` lines and names any that are missing, so a rule file the runner gains cannot be silently absent from the tree it is tested in | `runnerjson` `tree/sources-present` |
| 63차 P-136 half: which node | `tests/test-help-exit.sh` read `command -v node` first and `pu_node` only as a fallback — the reverse of the product, where `pu-config.sh` prepends `<tools>/node/bin` to PATH and `pu_node` is PU_NODE → PICKLE_ULTRA_NODE → PATH → `.tools/node`. With two different Node versions that measures a runtime the product would not use | the probe asks `pu_node` first (PATH is already inside it), PATH second | `helpexit` unchanged in count (119/0); the node cases now run against the tree's node |

### 29·30차 — deliberately not taken

| item | why not |
|---|---|
| 67차 `P-143`/`P-144` — `fp-ledger` `ver=2` (rows carry `skip=`), the `old_version` refusal, and the fingerprint taken over **every file the runner sources** | `tests/fp-ledger.sh` and the whole framespop lane do not exist here: no `test-frames-popups.sh`, no group ledger, no `PU_TFP_*` switches. The ledger's rules are answers to reusing a cut 9-group run; this tree's runner has no such branch |
| 66차 `P-141` `framegroups` (`test-frame-groups.sh`, `GROUP … answered=0`, `unanswered=`) | Same lane. The rule it applies to a *group* — a group's numbers are its own answer line — is the rule P-139 applies to a *suite*, and that half was taken |
| 67차 `tests/suite-tree.sh` + `suitetree` (32 assertions) and 64차 `tests/suite-answer.sh` + `suiteanswer` (50) | Both exist because **five** suites there build a synthetic runner tree and **eight** suites there declare a skip with `exit 3`. This tree has one builder, whose list is asserted inline in `runnerjson`, and **no** suite declares `SKIP` with exit 3 (measured: no `tests/*.sh` prints a line starting with `SKIP`), so the skip rule (exit 2) stays inside the runner and is locked by the same suite instead of becoming a second file with one caller |
| 63차 `tests/lib/node.sh` (76 lines) + `noderesolve` (21) | Twenty suites here already answer "which node?" the one way — `NODE="$(pu_node || true)"` from `pu-config.sh`; only `helpexit`'s probe read PATH first, and it was fixed in place. A shared resolver for one call site would be a second answer to a question that already has one |
| 29차 `--popup-autoattach` documentation (README one place, `skills/pickle-ultra-browser/SKILL.md` EN 3 / KO 3) | This daemon has no popup-adoption machinery (28차's exclusion, unchanged): `grep autoattach bin/` = 0. The sentences document a flag that does not exist here |
| their `config.env` (22 deleted lines), their README suite/environment totals (122 suites, 2,760 PASS), the `framespop`/`PU_TFP_*` rows | A user's own settings file, and their tree's measurements. This tree's numbers are its own, printed by its runner (`--json`) |
| the `ai-gw` local commits and the two old consult conversations | Another repository and their account state, still a user decision |

## 42·94·99차 drop (2026-12-10, `595d7e0`): four line-shape defects

Recorded here after the fact (the commit shipped without a PARITY row): the
`heredoc` suite (a backtick in an expanded heredoc body ran as a command — six
comment lines in `MARKJS`), `text="…"`/`href=` escaping in the listing (a page's
own words wrote `disabled=1`), `value="…"` escaping (a textarea's newline split
the verdict line), and `url=` as one token (`bin/url-mask.mjs` `oneToken`,
`pu_url_token`). Their patch is cumulative from `11ebd44` (5.17 MB); the four
items were hand-wired, and each one is locked by a suite here: `heredoc` 6,
`markline` 31, `typevalue` 35, `urlmask` + `portcases`.

## 46~48차 drop (2026-12-10): one rule taken — the press says what it reached

The three patches are cumulative from `11ebd44` again (46차 343 files +90,335
−1,505; 47차 343 files +90,791; 48차 347 files +91,567 −1,505), so the per-round
delta was read from the rounds' own item lists rather than by diffing patches
against each other: 46차 executed P-184/P-185 and extended `judgment-vars`, 47차
executed P-186 and reversed one `judgment-vars` rule, 48차 executed P-189 and
fixed two defects its own live fixtures found. Every one of those items lands in
a module **this tree does not have** — measured 2026-12-11: `bin/run.sh` is
1,557 lines here against their four thousand and more; `judgment-vars.mjs`, `detail-cut.mjs`,
`url-cut.mjs`, `click-files.mjs`, `hit-label.mjs`, a `select` command, a
ref-generation registry, and any frame/popup code (`grep frame_not_found bin/`
= 0) are absent. What did apply is the defect class all three rounds circle: a
press whose point is not the target, and the line that called that success.

### 46~48차 — taken (measured on this tree before the change)

| the class | what this tree did (2026-12-11) | what was taken | tests |
|---|---|---|---|
| a target with no box | `click '#hiddenlink'` (display:none) and `click '#zero'` (0×0) both ended **`status=ok`**: `getBoundingClientRect` is all zeros, so the press went to `(0,0)` | the point and its owner are read in ONE page round trip (`buildHitScript`); no box, or a centre outside the viewport, refuses with `not_visible` → run.sh `F-SELECTOR not_visible=1` and a sentence saying nothing was pressed. `rectOf`/`focus` refuse the same way, so `-f` scripts get it too | `features` click-no-box / click-zero; `portcases` typefield 80 (cases, offline) |
| a point another element owns | `click '#under'` (a link under `div#cover`) ended **`status=ok`** and the cover's own handler ran else nothing — the caller could not tell | `document.elementFromPoint` at the centre; the target owns the point when the top element is the target, a descendant, a `<label>`/ancestor that owns it. Otherwise `click_blocked: covered covering=<tag#id[role]>` → run.sh **`F-OCCLUDED covering=`** (a new code, and the one `type-field.mjs` already named in its rationale). `--force-click` presses the point anyway (`click` and `check`) | `features` click-covered / click-force; `check` live-occluded / live-occluded-force |
| a target that leaves the page mid-press | the daemon's `element_not_found` came out of the client as **`code=F-NET`** with 20 lines of raw engine text — a page fact reported as a network failure | the action's press is wrapped: `click_blocked` / `not_visible` / `element_not_found` each become their own named answer before anything else is judged | `check` generated-script + the live cases above |
| a field that cannot take focus | `type '#hiddenfield' HELLO` on a display:none input ended **`status=ok value="" value_len=0 typed_len=5 value_short=1`** with the sentence \"페이지가 값을 0자로 줄였다 … 페이지 쪽 규칙이 잘랐고 우리가 잃은 것이 아니다\" — the page had cut nothing | `type`'s facts read carries `box`; `bin/type-field.mjs` refuses `box === 0` as `no_box` (`not_editable=input:no_box why=no_box`) BEFORE anything is typed, and keeps `<input type=hidden>` on its own answer (`input:hidden`) so the two cannot be confused | `portcases` typefield 80; `typelive` 16 (its `#hidden` is a real `type=hidden` field, and still says `input:hidden`) |

The name in `covering=` is built in the daemon (`elName`, the escaping rule of
na9 46차 P-176 / `hit-label.mjs`, re-written here in ~15 lines): whitespace,
`"`, `\`, `=`, `%`, `[`/`]`, C0/DEL/C1 and astral characters are percent-encoded,
so a page's own `id`/`role` cannot write a field or a second line. A cover with
`pointer-events:none` is not a cover (the element behind it owns the point), and
a closed shadow root / cross-origin frame — paths this tree has never had — is
not judged by this rule.

### 46~48차 — deliberately not taken

| item | why not |
|---|---|
| 46차 P-184 (`tests/test-url-token.sh`, the click notes reached through `fake-daemon`) | The two notes it exercises are a popup target that never showed a document and `frame_not_ready: <url>` — this tree has neither. Its URL-token rule itself was already ported in 99차 (`595d7e0`), and its source locks pass here as they are: no raw `url=$URL` site (the four are `$URLT`), `pu_url_token` in `pu-config.sh`, `oneToken` in `url-mask.mjs`, `urlmask` + `portcases` green |
| 46차 P-185 (`covering=` multi-character cut, `frame_not_ready` advice, the 80-character `entry_url` cap) | `detail-cut.mjs` / `url-cut.mjs` do not exist here, and nothing in this tree printed `covering=` before this round. The one `covering=` added here is a whole escaped name, never cut, so `detail_cut=`/`detail_cut_at=`/`detail_len=` would have nothing to declare; `entry_url=` is only a name in `url-mask.mjs`'s field list (never printed), and there are no frames to advise about |
| 46차 `judgment-vars` extension, 47차 its reversal (“a declaration is not a value”) | `bin/judgment-vars.mjs` does not exist here. The rule it locks is right (`set -u` asks for a VALUE, not a bound name — measured in bash 5.2), so it was applied as a check instead of as a module: every `${VAR}` use in every `bin/*.sh` and `tests/*.sh` was compared with the assignments in that file, and nothing but env/sourced variables came out (`PICKLE_ULTRA_*`, `PU_*`, `TMPDIR`, `PWD`). No instance, so no linter |
| 47차 P-186 (`fake-daemon` stand-ins for `partDiag`, `refState`, `extractScoped`, `clickFilesWhy`) | A stand-in for a branch this tree does not have is test-only growth: `shadowPartDiagnosis`, `refState`, `extractScoped` and `click-files.mjs` are absent (`grep` = 0). The three refusals it makes runnable are refusals of the larger fork |
| 47차 `frame_not_found` two causes + the `press` branch | No frames (`grep frame_not_found bin/` = 0) and no `press` command in this tree (actions are `click`/`type`/`scroll`/`shot`/`extract`/`check`). The class it fixed — a page fact surfacing as `F-DETECT` with `url=` empty — is the third row of the table above, fixed in this tree's own action path |
| 48차 P-189 (select/check ref guard, occluded detail) and 48차's own `atNow` / `ref_stale=detached` fixes | `select` does not exist here, and the ref-generation registry was declined in the 10차 round (P-17: “a stale ref cannot occur — `click()` re-lists and finds the target by `data-pu-id`”). This tree's ref IS the DOM lookup (`document.querySelector('[data-pu-id="e3"]')`), so there is no caller generation to compare with the tab's. The `check_hidden`-for-a-detached-node defect cannot happen here either: a node the page removed is not found at all → `checkPlan`'s `element_not_found`; `check_hidden` is only reachable for a node that IS in the document with no box, which is the truth |
| 48차's `check` detail double-space fix, `chain-fields`/`dist`/`SKILL.md` upkeep | This tree's check line carries no detail field (`detail_cut` family absent), there is no `chain-fields.mjs` here (README field tables are hand-written and the `markline`/`urlmask` suites lock the lines that exist), and `dist/` is always rebuilt here with `bin/build-dist.mjs` (done for this round; `doctor` says all six bundles match) |

## 49차 drop (2026-12-11): the pressed point must reach the element, and `check` stops claiming a state it did not read

The 49차 patch is cumulative from `11ebd44` again (352 files, +92,835 −1,508), so the
round's items were read from its report and then measured here one at a time. It
executed two queue items — P-191 (`bin/hit-point.mjs`, the point a press presses) and
P-195 (`select`/`check` refusals, `tests/test-select-refusals.sh`) — plus a follow-up
P-191 found in real Chrome (a `::shadow` ref refused as `covered`), a `starved()`
widening in five live suites, and a settled “no” on putting `at=` on the click line.
Both taken items are defect classes this tree had, measured in its own Chrome before
the change; the shadow-root half and `select` are answered below.

### 49차 — taken (measured on this tree 2026-12-11, before the change)

| the class | what this tree did (measured) | what was taken | tests |
|---|---|---|---|
| a press whose point is not the element's | `click '/point' '#wrapped'` — a link laid out on two lines, box union 199×36, centre (110,360) where `document.elementFromPoint` answers `p#wrapP`. The 48차 rule allowed any **ancestor** of the target, so the press went to the paragraph and the line said `status=ok`, `url=…/point`: a false success of exactly the kind the guard exists to prevent. The same rule refused the other side of the same question: `click '#agree'` and `check '#agree'` — a checkbox its own `<label for=…>` paints over — ended `F-OCCLUDED covering=label#labelfor`, although pressing that label operates the box | the centre is tried first and counts only when what is painted there is the element, its content, or the control its own `<label>` operates (`el.labels`, which is not containment); 'ancestor' is gone as a pass; when the centre does not reach it the element's OWN line boxes (`getClientRects`, ≤8) are tried in order and the first point that reaches it is the point pressed; a shadow host that holds the element's root paints the element's own content; when no own point reaches it the refusal is what it was and `covering=` names what is painted at the centre | `features` **24/0** (+`click-wrapped`: the press moves onto the link's first line and the tab lands on `/hit-wrapped`); `check` **25/0** (+`live-under-label`: `check=on want=on changed=1 clicks=1`); the refusals stay locked by `click-covered`, `live-occluded`, `live-occluded-force` |
| `check` claiming a state nobody read | `check '/point' '#nope'` ended `check=off … was=gone` with `run.sh: check — element_not_found: 페이지가 요청한 상태를 쥐고 있지 않다 (element_not_found, kind= was=)` — a state claimed for a control that does not exist, in a sentence about a state with two empty fields | `check=` says what the page HOLDS after the command: `none` when a refusal came before any press (`was=` still carries what the facts named), `gone` when the node left the document during the re-read; `element_not_found` and `verify_gone` speak their own sentences (“아무것도 가리키지 않는다 — 새 ref를 받아라”), the generic one stays for the four reasons it fits | `check-cases` **70/0** (+3: `stateWord` none, a refusal is `none`, a disabled box is `check=none was=off`); `check` **25/0** (+`live-notfound`: `code=F-SELECTOR`, `check=none`, the sentence on stderr) |

`bin/cdp-daemon.mjs`'s `buildHitScript` keeps one round trip (the point, its owner and
the line-box search are read in the same page call, so a page that moves between reads
cannot be judged from one and pressed from another), and the daemon still presses the
point it returned — `--force-click` presses the centre it was refused at. The click
line's fields do not change: `at=center|lineN` is computed and not printed, which is
also what 49차 decided (their own consult answered “leave it out”, and this tree has no
`chain-fields` table to move).

### 49차 — deliberately not taken

| item | why not |
|---|---|
| P-191's shadow-root half: `ShadowRoot.elementFromPoint` for a veil painted over an element INSIDE the same root, and the `::shadow` ref repair it needed in their `bin/hit-point.mjs` | Measured here: this tree cannot name an element inside a shadow root — refs are the top document's `data-pu-id` attribute (`SNAPSHOT_SCRIPT` walks `document.querySelectorAll`) and every selector path is `document.querySelector`. Their defect (`#host ::shadow button#inner` refused as covered) needs their shadow-ref syntax, which does not exist here. What the reachable shapes do, measured: `document.elementFromPoint` answers the **host** for content a root paints (`x-heart#heart`, root method → `button#inner`) so a host press passes as `hit === el`, and a light-DOM link in a `<slot>` answers as itself (`a#slotted`), so the shadow-host clause is only the composed-ancestor pass and the tree's `README` already states that a closed root is not judged by this rule |
| 49차's `tests/hit-point-cases.mjs` (57 cases, document stand-in), `tests/test-hit-point.sh`, `tests/fixtures/reach.html` | The stand-in's `elementFromPoint` passes through shadow trees where real Chrome answers the host — 49차 itself records that this difference hid a regression from them until real Chrome caught it — and 40 of the 57 cases are the shadow paths this tree does not have. The rules that do apply are locked where they run (real Chrome: `features`, `check`) and offline in `check-cases` for the `check` half; adding a module (`bin/hit-point.mjs`) for one page script that lives in `cdp-daemon.mjs` would be a second home for the same rule |
| P-195's `select` half: the `select` command, its eleven reason words, `F-SELECT`, `apply_failed`, `option_moved`, `tests/test-select-refusals.sh` (310 lines) | There is no `select` command in this tree (actions are `click`/`type`/`scroll`/`shot`/`extract`/`check`), and a suite that drives a command the tree does not have is test-only growth. The `check` half of P-195 is taken above |
| 49차's `starved()` widening (`fork: retry: Resource temporarily unavailable`, five live suites) | This tree has one `starved()` (`tests/test-startup.sh`, matching `pthread_create|Resource temporarily`) and the five suites they widened (`test-batch`, `test-browser-features`, `test-cdp-leak`, `test-click-guard`, `test-frames-popups`) do not exist here in that shape; the live suites here already retry a transport hiccup (`runv`: `code=F-NET`/`code=F-TIMEOUT`, three attempts) and the cause 49차 saw was their own build loop's Chrome sharing the host, not a rule this tree runs |
| P-192~P-194 (shadow-inner occlusion design), P-196 (dropped), and the decision-pending queue (P-190 권고 A, stderr masking, `at=` on the line, `check --force-click` ref contract, P-187 `committed=`, P-188 press `not_visible`) | 49차 did not execute them either: its own report leaves them as “결정 대기 그대로”. A decision that is the user's stays theirs; nothing here measured a defect behind them |
| the 108차 `P-197` `select`/`check` item the brief named | Not in the delivered material: `grep -n "P-197" 49차-changes.patch` = 0 and the report's queue names only P-190~P-196. Nothing to judge, so nothing taken — if 108차's exploration lands later, it is its own round |
| 49차's `dist/` bytes, their `port-queue.md` (not in the patch), the Gemini consult conversations, `ai-gw` | Their tree's bundles (rebuilt here with the tree's own esbuild 0.25.0 cache — the five bundles this round did not change came out byte-identical), their queue file, and their account state |
