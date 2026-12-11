# Pickle Ultra Browser · 피클 울트라 브라우저

A small headless browser harness for AI agents: a real Chromium driven over raw CDP,
one machine-readable verdict line per page, and a three-lane chain that decides
by itself whether a page is readable, blocked, or a login wall.

**Installing? Read [INSTALL.md](INSTALL.md) first — it is written for the agent, not for a human.**
After installing, the agent must read [NOTICE-TO-USER.md](NOTICE-TO-USER.md) and explain it
to its user right away.

- [Security policy](SECURITY.md) · [Contributing](CONTRIBUTING.md)

---

## What this is

- A **read / collect / light-interact** browser for a Linux or macOS sandbox where an
  agent has a shell: `read`, `open`, `click`, `type`, `scroll`, `shot`, `extract`, batch runs.
- **Raw CDP** over a Unix socket, no npm dependencies, no Playwright at runtime
  (Node ≥ 22 built-ins only). The daemon pushes events immediately instead of polling.
- **One line of truth per page.** Every command ends with a verdict line:

  ```
  %%CHAIN%% lane=L1 mode=read status=ok code=- elapsed_s=6.1 chars=912 next=none
  %%CHAIN%% lane=L1 status=fail code=F-BOT chars=128 elapsed_s=7.9 next=builtin-browser
  %%CHAIN%% lane=L0 status=skip code=F-AUTH chars=22 elapsed_s=0.3 next=builtin-browser-vault
  %%CHAIN%% lane=L1 status=skip code=F-AUTH chars=64 elapsed_s=9.2 path=L1:F-AUTH next=ultra-vault-login vault=naver.com
  ```

  `next=` is the whole contract: `none` (use the result), `builtin-browser`
  (blocked or empty — hand the URL to the host agent's own browser),
  `builtin-browser-vault` (login or checkout, and the vault has **no** credential
  for that host — the host agent's browser plus its secret-filling tool), or
  `ultra-vault-login` (login wall, but `agent-vault` already holds a credential for
  that host — the calling agent continues **in this harness**: `bin/vault-login.mjs`
  signs in with the stored value, and with `PU_AUTO_LOGIN=1` chain.sh attempts it by
  itself before re-judging L1). Exit codes: `0` ok, `3` browser hand-over, `4` vault
  hand-over, `5` ultra-vault-login hand-over, `1` failed.

  What never goes to the built-in browser first: a **service root**
  (a university LMS, a portal, a shopping site, …). Only sign-in/payment paths
  (`*/login`, `*/order`, `*/checkout`, `*/payment`) are skipped up front, so a live
  cookie session in the profile is used instead of being thrown away. The reverse — a
  job that should not touch this harness at all — is judged first; see
  [Route first (R0)](#route-first-r0-decide-before-you-chain).

  `next=` is a *signal to the calling agent*, never an automatic switch: nothing
  in this tree can call the host agent's browser tools, and it does not try.
- **Three lanes** (`bin/chain.sh`): L0 is curl + stdlib HTML→text (about a second, no
  browser). L1 is the raw-CDP read. There is deliberately no L2: when L1 is blocked the
  harness reports it and stops.
- **One verdict engine** (`bin/detect-page.py`) for both lanes. It scores independent
  evidence — HTTP status, `<title>`, challenge/block markers, page structure, and (in L1)
  the real DOM — instead of grepping the body. A long document that *discusses* "Access
  denied" stays readable; a single keyword never confirms a block. A password field is
  found by parsing attributes (any quoting, any case) at L0 and by reading the DOM at L1,
  so a field created after load is caught too, and one hidden inside a modal or
  `<template>` does not turn a public page into a login wall.
- **Warm-tab reuse**: `read`/`open`/actions reuse one tab per purpose instead of opening a
  new one per call. That is what keeps a long-lived daemon inside a small container's
  thread budget (measured: 12 reads in a row stay flat instead of adding ~12 threads each).
- **Encrypted credential vault** (`agent-vault/`): values are stored Fernet-encrypted and never
  printed. **Automatic intake** — the user fills a private Google Sheet, or a form file sent
  back in chat — is an optional plugin under `extensions/vault-intake/`; see
  [its README](extensions/vault-intake/README.md). A harness without the plugin still works,
  the vault is just filled by hand.

## Route first (R0): decide before you chain

The chain is not a ritual to walk top to bottom on every URL. Judge the job first and go
straight to the exit that fits; fall back only inside the route you chose. The ordered chain is
the default for the jobs that fit nothing below.

**Go to the host agent's own browser — do not touch this harness first**

- **Payment, security keyboards, CAPTCHA / second-factor hand-over.** This tree does not fill
  those fields and stops at `F-AUTH`; the host agent's browser and its secret-filling tool own
  that screen.
- **Live one-shot conversation.** Sending a message in a chat UI and reading the reply in the
  same turn: there is no warm tab to reuse, so browser start-up dominates. Reading a
  conversation, or collecting many messages, is still a job for this harness (`batch-urls`).
- **Sites that block datacenter or foreign IPs** (cloud challenge, "unusual location" login
  block). From a datacenter exit this ends as `F-BOT`/`F-IP` and is not worked around, so trying
  it first buys nothing.
- **Something that must stay open and playing for 20–30 minutes** (a lecture, a stream). The
  daemon lives inside one shell call; a tab cannot outlive it.

**Go to this harness — do not open the host browser**

- **Scheduled checks and repeated lookups** — `plan-replay` returns one JSON line per run.
- **Many URLs, or bulk body reading** — `batch-urls`, `extract`.
- **Vault sign-in** — `next=ultra-vault-login`, or `PU_AUTO_LOGIN=1`.
- **Static HTML** — `L0` (`fetch.sh`, 0.6–0.8 s, no browser at all).

**Default chain `L0 → L1 → host browser`** — ordinary public reads and one-off lookups.

**Let a model plan it — only when nothing above fits and one is configured**

- **A site with no skill, and a one-line instruction** — `bin/nl-run.sh "<instruction>" --url <url>`
  decides once, by fact: `skills/<host>/skill.json` exists → its plan runs (`route=script`);
  otherwise, if `PU_LLM_BASE_URL`, `PU_LLM_MODEL` and the variable named by `PU_LLM_KEY_ENV`
  are set → the model returns a few steps and `run.sh` runs them (`route=llm`); neither →
  the default chain (`route=chain`). Nothing is installed or started for this: no daemon,
  no second service.
- **The model judges, it does not drive.** Its plan may only name the commands this tree
  already had (`read`, `open`, `scroll`, `extract`; `click`/`type` only with
  `--allow-actions`), on the page's own origin, never a sign-in, checkout, payment or order
  path. A plan that breaks a rule is refused as `F-PLAN` before a browser opens and
  re-planned once; a second refusal is reported, not guessed around.
- **The key stays outside the tree.** It is read from the environment variable the caller
  names (or one variable from a file they name) and is never printed, logged or stored here.

Judge on the nature of the job, not on a domain list: a domain table can only pre-confirm a
route that measurement has already settled. Record the decision in one line when reporting, e.g.
`route=host reason=payment` / `route=harness reason=watch` / `route=script skill=<host>` /
`route=llm reason=model` / `route=chain`.

## What it is good at

A general-purpose browser tool hands the page to the model: a full accessibility
snapshot, thousands of tokens on a normal page, read again on every call. A watch that
visits the same pages every hour pays that again every hour — in tokens, in context and
in wall-clock time. This harness is built the other way round.

- **The caller reads fields, not pages (`Plan Replay`).** A site skill names the URLs and
  `extractors.mjs` decides what survives, so a whole collection comes back as one JSON
  line. Measured in the pilot: a course dashboard that took the host agent's built-in
  browser **31 calls and about four minutes** came back from `plan-replay` as **1 call,
  about 4.5 KB, 11–12 s** with a warm session. Running it again costs the same few
  kilobytes instead of a fresh snapshot per URL.
- **No browser at all when none is needed (`L0`).** A plain page is read with curl and
  stdlib HTML→text: no Chromium launch, `elapsed_s=0.6–0.7` on a static page against
  ~3.2 s for a cold browser read. Only pages that need a DOM reach L1.
- **The second read is cheap (warm tabs).** One tab per purpose is reused instead of a
  launch per call — median 1.10 s warm vs 3.18 s cold on loopback fixtures
  (`bash tests/bench.sh 20`, 2026-11-29). A long-running watch stays flat instead of
  paying the launch every time.
- **A one-off lookup starts cheaper still.** `PICKLE_ULTRA_EPHEMERAL=1` runs the browser
  out of a throwaway profile on a tmpfs instead of the persistent one: median 2.97 s cold
  on the same fixtures, because a profile outside the tree does not pay its filesystem on
  every open. Cookies and the signed-in session are not lost — they stay in the persistent
  profile, which that run does not touch and therefore starts signed out, by design.
- **A verdict instead of a guess.** One `%%CHAIN%%` line per page says usable, blocked or
  login wall, so the agent does not spend a round of tokens working out what it got.

### Which tool for the job

| the job | reach for | why |
|---|---|---|
| scheduled checks, the same pages every hour, repeated lookups | **this harness** (`chain.sh`, `plan-replay`) | one call and a few KB per run; `L0` for static pages; the warm tab keeps the next read near a second instead of a launch |
| many URLs, or structured fields out of pages | **this harness** (`batch-urls`, `extract`, `plan-replay`) | an extractor returns JSON, not page text — the model never reads the DOM |
| a screen someone must operate live: sign-in, 2FA or a security keyboard, checkout, a form that ends in payment | the host agent's built-in browser and its secret-filling tool | needs the user's real session and a hand-over path; here it is refused up front (`F-AUTH`, `next=builtin-browser-vault`) |
| a page behind a cloud challenge | the host agent's built-in browser | datacenter egress — reported as `F-BOT`/`F-IP`, not worked around |
| one message sent and its reply read in the same turn (a chat UI) | the host agent's built-in browser | no warm tab to reuse; start-up dominates, and the session is the user's |
| something that must stay open or playing for 20–30 minutes | the host agent's built-in browser | the daemon ends with the shell call; a tab cannot outlive it |
| one page, read once, maybe a click | either | `chain.sh` already picks the cheapest lane; for a single page the difference is small |
| a checkbox or radio that must end in a known state (consent, opt-in, a form an earlier step already touched) | **this harness** (`check`) | it reads the state first and presses only when it differs, so a retry converges instead of toggling; `click` cannot know which |
| a site no skill covers, with a one-line instruction ("pull the links", "which plan is this account on") | **this harness** (`nl-run`) | the model plans a few steps once, the plan is checked against the same origin and command list, and the caller gets fields instead of a page |

## What this is not

- **Not a payment or hand-over browser.** Card numbers and anything that needs the human
  (2FA approval, security keyboards, CAPTCHA) belong to the host agent's own browser and
  its `browser_fill_secret`-style tool. This harness never takes a password from the
  command line (`type` on `input[type=password]` ends in `code=F-AUTH`); the only signer-in
  is `bin/vault-login.mjs`, which reads the value from `agent-vault` inside the daemon and
  never prints it. A second-factor screen is reported as `status=verify` with a screenshot,
  not called a success.
- **Not a WAF bypass.** The exit IP is a datacenter address, so a Cloudflare Managed
  Challenge usually cannot be passed. That is reported as `F-BOT`/`F-IP`, not worked around.
- **Not a downloader / PDF printer / element-screenshot tool.** The daemon sees download
  and popup events, but delivering files and printing are the host agent's job.
- **Not a replacement for a headful user browser.** It never touches the user's own Chrome
  profile; its profile lives in `<tree>/.state/profile` (or, with
  `PICKLE_ULTRA_EPHEMERAL=1`, in a throwaway directory on `/dev/shm` or `/tmp` that is
  removed when the daemon exits).

## Quick start

```bash
# environment check (exit 0 = ready)
bash bin/doctor.sh

# read one page
bin/run.sh read https://example.com

# structure + refs, then click by ref
bin/run.sh open https://example.com
bin/run.sh click https://example.com e3

# cheapest lane first, verdict line last
bin/chain.sh read https://example.com

# offline self-test of all three lanes (local fixtures, no internet)
bin/selftest.sh

# collect a list of URLs
bin/run.sh batch-urls urls.txt

# the same page with a smaller tree / shallower tree (fewer characters to carry)
bin/run.sh open --compact https://example.com
bin/run.sh open --depth 3 https://example.com

# a page as PDF (receipts, boarding passes, government forms)
bin/run.sh pdf https://example.com receipt.pdf --paper a4

# a checkbox in the state you want — pressed only if it is not there already
bin/run.sh check https://example.com e7            # on (default)
bin/run.sh check https://example.com '#offers' --off
```

### Snapshot size controls (`--compact`, `--depth N`)

The accessibility snapshot is the most expensive thing this tool hands back, so
it has two size controls, both opt-in (the historical line format is what
`bin/snaptrim.py` and every caller's before/after diff was written against):

| flag | what it does |
|---|---|
| `--compact` | a node whose only child is a text leaf gets that text on its own line (`paragraph: Some text`) and the leaf line disappears. Not folded: a node that already has a name, a text longer than 200 characters, a leaf that carries a11y states or a frame/shadow scope, a node with two or more children |
| `--depth N` | keep nodes down to depth N (the node at the cut keeps its line); deeper ones are dropped and counted |

The verdict line carries what was cut — `compact=1 folded=12`,
`depth=2 depth_limited=1 dropped=37` — so a missing line can be read as a fold
or a depth cut instead of a missing element. A folded text node's `[ref]` goes
with its line; a ref a caller already holds still works (refs are backend node
ids). `--depth` is meant for `open` (structure); a depth that cuts the body
below 100 characters on `read` is still reported as `F-EMPTY`.

### PDF (`pdf`)

`bin/run.sh pdf <url> <out.pdf> [--paper a4|letter|a3] [--landscape] [--no-background] [--margin mm] [--scale n]`
prints the page through `Page.printToPDF` into the caller's path (the daemon
writes a copy into its state `downloads/` dir). The file is checked by its magic
bytes, not its size, and a URL that cannot be opened ends as `F-NET` with
`pdf=0` and no file: printing Chrome's own error page as a valid PDF would be a
file that exists, is well-formed, and says nothing about the page.

### Check a box, don't toggle it (`check`)

`bin/run.sh check <url> <ref|css-selector> [--off] [--wait-ms N] [--force-click]` puts a
checkbox or radio in the state the caller wants and then **says what the page
holds**: it reads the state first, presses only when it differs, and reads again
within `--wait-ms` (default 400 ms). A command re-sent because its answer was
lost therefore converges; a `click` on a box whose state is unknown either flips
a correct box wrong or clicks twice and lands back where it started — the shape
where "agree to the terms" costs something.

The verdict line carries `check=<on|off|mixed|none|gone> want= changed=<0|1> clicks=<n>
was= kind= native= aria= mixed=` and `nav=1` when the press loaded a new document
(a same-document `pushState` does not count). `check=` is what the page holds after
the command: `none` means a refusal before any press read no state to report
(`was=` still carries what was read) and `gone` means the node left the document
during the re-read. A caller that must not press —
the box already there, a radio, a disabled or hidden control — is told so:
`clicks=0` is the proof, and a refusal ends the command with a name instead:

| refusal | when |
|---|---|
| `radio_cannot_uncheck` | `--off` on a radio: only selecting a sibling clears it, and the refusal happens **before** any press |
| `not_checkable` | the target is not a checkbox/radio (`input[type=…]`, `select`, a `div` with no `role` from the checkable list) |
| `check_disabled`, `check_hidden` | the control (or the box it was labelled through) is disabled, or has no layout box / `visibility:hidden` |
| `verify_gone` | the element left the document between the read and the re-read |
| `occluded` (F-OCCLUDED) | another element owns the box's centre (`covering=` names it, `clicks=0`); `--force-click` presses the point anyway |

The rule lives in `bin/check-plan.mjs` (which elements count as checkable, what
`mixed` means, which refusals win) so `tests/check-cases.mjs` runs it with no
browser; the press itself is the daemon's ordinary `click()` (same hit test, same
ref rule). A `<label for>` or a wrapping `<label>` is followed to its control.

### A press that does not reach its target (`not_visible=1`, `covering=`, `--force-click`)

A click presses the centre of the element's box, so the element has to have a box
and has to own that point. Neither was asked before 2026-12-11, and both were
measured on this tree as `status=ok` on a press that reached something else:

```
#link is display:none          → getBoundingClientRect is all zeros, the press goes to (0,0)
#zero is a 0×0 button           → the same corner
#under is under div#cover       → the cover's own handler runs, the line says ok
```

Now the page answers both questions in the read that also gives the point, and a
refusal names the fact:

```
%%CHAIN%% lane=L1 mode=click status=fail code=F-SELECTOR … url=…/point not_visible=1 next=none
%%CHAIN%% lane=L1 mode=click status=fail code=F-OCCLUDED … url=…/point covering=button#cover next=none
```

- `not_visible=1` — the element has no box (`display:none`, a collapsed panel, a
  0×0 control) or its centre is outside the viewport. **Nothing was pressed.**
  Open the menu/panel it sits in, then take a fresh `elements()`.
- `covering=<tag#id[role]>` — another element owns the point, and that element is
  named. Close or dismiss it, then press again. `--force-click` presses the point
  anyway (for a cover the caller means to press); the page's own bytes in `id`
  and `role` are percent-encoded, so a page cannot write a field or a second line.
- The same rule covers `check`: a covered box is `F-OCCLUDED` with `covering=`
  and `clicks=0`, and `check … --force-click` presses the point anyway.
- A target that leaves the page between the two reads is `F-SELECTOR` (the
  pre-press lookup) instead of `F-NET` with the engine's raw text.

The press reaches its target when the element on top is the target, one of its
descendants (a `span` inside a button, the input inside its `<label>`) or an
ancestor that owns it (a `<label>`, a wrapper that forwards the click). A cover
with `pointer-events:none` is not a cover: the point belongs to what is behind it.

### A field that cannot take text (`type` refuses it)

`bin/run.sh type <url> <ref|css-selector> <text>` types into a field that takes
text and says what the page kept (`value_len=`, `value_cut=`, `value_short=`).
What it will not do is type into a field that **cannot** take text: Blink drops an
insert into a disabled or read-only field — and into anything that is not a text
control — without an error, so the call used to end `status=ok` with whatever the
page already held (`value="fixed"`, or `value_short=1` blaming a `maxlength` the
page never declared). The refusal is now named before anything is typed:

```
%%CHAIN%% lane=L1 mode=type status=fail code=F-SELECTOR chars=0 url=… not_editable=input:disabled why=disabled next=none
```

`not_editable=` is `<tag>:<why>` — `input:disabled`, `input:readonly`,
`input:no_box`, `input:checkbox`, `select`, `div`, `button` — and `why=` is one of
`disabled`, `readonly`, `no_box`, `not_a_text_field`. `no_box` is a field with no
layout box (`display:none`, a collapsed panel): it cannot take focus, so the text
would go nowhere (measured 2026-12-11: it ended `status=ok value="" value_short=1`
and blamed the page for cutting a value it never received). `<input type=hidden>`
keeps its own answer (`input:hidden`), because its box is missing by design.
The rule lives in `bin/type-field.mjs` (which
input types hold text, whether a contenteditable counts, what an unmeasured
element means) so `tests/type-field-cases.mjs` runs it with no browser, and the
sentence on stderr names the way out (`wait_for` the field, `check` a box,
`click` a link). A password field is still refused earlier, as `F-AUTH`.

### A link target that was cut says so (`href_len=`)

An `open` listing cuts a link target at 300 characters, because a signed or
OAuth URL can be far longer than a line. A cut URL still looks like a whole one
(it starts with `https://` and parses), so a line now says so instead of passing
the prefix off as the address: `href=… href_len=441`, with a sentence on stderr
naming how many were cut. **Do not open a `href=` that carries `href_len=`** —
read the whole address with `extract`, whose rows cap at 500 and say `cut=`.
A link that fits prints exactly the bytes it always did.

### A page's words cannot state your fields (`text="…"`, `href=`, `value="…"`)

A listing's name is the page's own text, and a verdict's `value=` is what the
field answers with — so both are printed as one token that cannot escape its
field. Inside `text="…"` a backslash and a double quote are escaped (`\\`, `\"`)
and control characters become one space, so an element named
`Add to cart" disabled=1 x="` cannot state `disabled=1` to a reader; `href=` is
printed in the URL's one-token form (see the `masked=` note), so an opaque
`javascript:` target cannot put a ` text="` before the real name; and a typed
value is printed on one line with the same two escapes, so a newline from a
`<textarea>` cannot split the verdict. `text_len=`, `href_len=`, `value_len=`
still count the page's own string, never the wider print.

### Prebuilt bundles (`dist/`)

`node bin/build-dist.mjs` (esbuild taken from `PU_ESBUILD_DIR`, never installed inside this tree) writes
`dist/vault-intake.mjs` — one file, `node dist/vault-intake.mjs sheet|form|intake|selftest …` — plus the
per-tool bundles (`vault-sheet`, `vault-form`, `intake-all`) and the `cdp-daemon`/`cdp-client` pair.
The intake bundles still use this tree's `agent-vault/vault.py`, `gog` and `.sh` wrappers; the daemon finds
`bin/chrome-wrapper.sh` one level up (or `$CHROME_PATH`) and keeps its profile under the state dir.

The build also writes **`dist/.sources.tsv`** (na9 28차 P-133, ported 2026-12-05): every file esbuild read
for each bundle, with the sha256 it read. `doctor`'s `dist` line and `tests/test-dist-stamp.sh` read that
stamp instead of comparing one entry file by mtime, so a bundle counts as fresh only when **every** file it
was built from is unchanged — and that survives a `git clone` or a tar, where mtimes say nothing. Rebuild
when the line says `stale bundle(s):`; a file in `dist/` that no build wrote is named (`WARN`) rather than
passed over. The build prints and `chmod`s only the bundles it wrote itself.

### Start-up: what a cold read costs and why (2026-11-29)

Cold read = daemon spawn + Chromium launch + navigation, measured on loopback fixtures
(`bash tests/bench.sh 20`): **3.18 s median** (`3.72 s` before the four changes below),
**2.97 s** with `PICKLE_ULTRA_EPHEMERAL=1` (same fixtures, flag set — `bench.sh` itself
always runs the persistent profile). A warm read is `1.10 s` (`1.26 s` before).

| change | what it removes |
|---|---|
| Chromium version cached in the state dir, keyed by binary path + mtime + size | a `chrome --version` process start (~140 ms) on every call, and again in the wrapper at launch; a rebuilt binary misses the cache and is asked again |
| DevTools endpoint taken from Chromium's own `DevTools listening on ws://…` stderr line, with a 30 ms poll as fallback | a flat 250 ms poll step after the first miss (measured 940 ms vs 1270 ms to the endpoint on this filesystem) |
| `PICKLE_ULTRA_EPHEMERAL=1`: throwaway profile on `/dev/shm` or `/tmp`, removed when the daemon exits | the tree filesystem in Chrome's start-up path (2.1 s vs 0.85 s to the endpoint from a fresh profile); persistent profile only when you pin `PICKLE_ULTRA_PROFILE` |
| `--disable-background-networking`, `--disable-component-update`, `--disable-sync`, `--no-pings`, `--disable-domain-reliability`, `--disable-breakpad`, `--disable-default-apps`, `--disable-component-extensions-with-background-pages` | component/variation downloads, pings and default-app unpacks before the first page (fresh profile: 2.10 s vs 1.82 s to the endpoint; no measurable change on a warm profile) |

`PU_CHROME_ARGS="--flag1 --flag2"` (config.env) adds flags of your own; they are appended
last, so they win over a default that follows. A stale `SingletonLock` left by a Chromium
that died is cleared before launch when its owner is gone — else every launch aborts with
`Failed to create a ProcessSingleton` and the endpoint never appears.

### Verdict codes

| code | meaning | `next=` |
|---|---|---|
| `-` | success | `none` |
| `F-BOT` | human-check page (Managed Challenge, Turnstile, "Just a moment") | `builtin-browser` |
| `F-IP` | IP/region block (403, 451, "Access denied", error 1020) | `builtin-browser` |
| `F-RATE` | rate limit (429/408/425, or "slow down" text): `window_ms=` carries the window the site named | `builtin-browser` |
| `F-EMPTY` | body under 100 characters | `builtin-browser` |
| `F-AUTH` | login wall / password field / checkout entry point | `builtin-browser-vault`, or `ultra-vault-login` (exit 5) when the vault holds a credential for the host |
| `F-TIMEOUT`, `F-NET` | the page never answered | `none` (retry or hand over) |
| `F-SELECTOR` | the ref or CSS selector matched nothing — or the element cannot take the action: `not_editable=<tag>:<why>` (a `type` refusal) or `not_visible=1` (no box / centre outside the viewport — nothing was pressed) | `none` |
| `F-OCCLUDED` | the press would land on another element: `covering=<tag#id[role]>` names it and nothing was pressed. Close it, or press the point deliberately with `--force-click` | `none` |
| `F-CHECK` | `check` could not leave the page in the requested state (`radio_cannot_uncheck`, `not_checkable`, `check_disabled`, `check_hidden`, `not_changed`) — the reason is on stderr and `clicks=` says whether anything was pressed | `none` (read the page, or hand the flow over) |
| `F-DETECT` | the verdict engine failed (crash, empty or invalid JSON, unknown code) | `none` (report it; the page was not judged) |

Two fields can ride on a line instead of a code: `outcome_unknown=1` means the
request was **sent** and its answer was lost (the daemon may have run it) — a
mutating command is never re-sent in that window, so a click cannot become two
orders; `resent=1` says the command was sent a second time because nothing was
listening on the socket the first time (so nothing had run).

**Where the page actually landed.** Every `url=` is the document the tab ended on,
not the one that was asked for, and where those differ by host the line says so:
`landed_elsewhere=1 from_host=… to_host=…` (a consent wall, a country redirect, a
forced `m.` site). It is a warning, never a refusal — the wall may be the normal
path. Same host, different path is not reported: that is every site's navigation.

**What a landing address may show (`masked=`).** `url=` is the site's own address, and a
site puts credentials in it — a magic link's `?code=`, an OAuth redirect's
`?access_token=`, a reset link's `?token=`, a signed download's `?sig=`. Those are the
lines a caller copies into its log, so a credential-named query value is replaced with
`<masked>` (names match after lowercasing and dropping punctuation, so `access_token`,
`accessToken` and `access-token` are one name; `code`, `key`, `sig` and `auth` match
exactly, so `postcode=` and `monkey=` are left alone). Scheme, host, path and the order of
the other parameters stay, userinfo becomes `…@`, an OAuth fragment
(`#access_token=…`, or a 20+ character fragment) becomes `#<masked>`, and the line then
carries `masked=<n>` so it never looks complete while a value is hidden. A URL with
nothing to hide is printed **byte-identically**, so an ordinary page's line is unchanged.
A line is read as `name=value` tokens separated by whitespace, so an address that
carries a space, a tab, a newline, `"` or `\` is printed in the URL's own one-token
form (those bytes percent-encoded, `%` untouched) — otherwise the field would end at
the space and the masker would never see a credential after it. The rule is one module
(`bin/url-mask.mjs`: `maskUrl`/`maskFields` and `oneToken`, the shell entry
`pu_url_token`) applied where the line is built (`result_line()`), plus the bare
`type`/`check`/`scroll` address line and `batch-urls`' re-print.

**A dialog the page opened was answered for you.** A `confirm()`, `alert()`,
`prompt()` or `beforeunload` that opens during an action is **dismissed** at once
(accepting a `confirm()` may delete something; accepting `beforeunload` throws
away what was typed). The action's line then carries `dialog=<type>
dialog_action=dismiss dialog_n=<count>`. Left open, the renderer blocks and the
rest of the call ends in `F-TIMEOUT` 60 seconds later even though the click ran.

## Plan Replay (site skills)

A **site skill** is a small folder that teaches the runner one site without
teaching it in code:

```
skills/example.test/
  skill.json       what may be touched: origins, scope.paths allowlist,
                   riskClass=READ_ONLY, auth{loginUrl, sessionSignal, selectors}
  plan.json        what to do: steps[], parameters, postconditions
  extractors.mjs   how to read a page: export const page = (html, ctx) => ({...})
```

```
node bin/plan-replay.mjs --list
node bin/plan-replay.mjs example.test --out /tmp/example.json
node bin/plan-replay.mjs --compile skills/example.test   # gate only, no browser
```

The plan is validated as a whole **before Chrome is opened**: every step URL
must be the plan's `origin` (equal to `skill.origins[0]`), its path must be in
`skill.scope.paths`, the method must be GET, and both `riskClass` values must be
`READ_ONLY`. A plan outside that envelope is refused with `precondition_failed`
and a reason (`cross_origin`, `path_not_allowlisted`, `risk_class_not_read_only`,
…), exit 1.

`skill.json` is held to the same rule as the plan (na9 21차 P-83, ported
2026-12-02): a key this runner does not read is refused (`skill_unknown_key:<key>`)
instead of ignored, and a value of the wrong type is named instead of replaced by
a default — `"writes":"true"` used to read as read-only, `"methods":"POST"` used
to fall back to GET, and `"plan": "../outside/plan.json"` used to open a file the
folder does not carry. `plan` and `extractors` are file names in the folder (no
`/`, no `..`), `scope.interactions` is refused because this build has no
interaction ops, and `--compile <dir>` answers with that whole gate and nothing
else — no daemon, no Chrome (`bin/skill-schema.mjs` is the rule).

Only three ops exist:

| op | what it does |
|---|---|
| `goto` | navigates the shared tab and checks the landing origin |
| `auth_check` | tests `skill.auth.sessionSignal` on `/` fetched with the session; when absent, runs `bin/vault-login.mjs` as a child and re-checks (values never reach the runner) |
| `fetch_extract` | fetches each target URL inside the page (parallel, `concurrency`, default 4) and returns `extractor(html, ctx)` |

A `goto` step must come before the first `fetch_extract`: the fetches run in that
tab's session, so the tab has to be on the origin already (the gate reports
`fetch_without_prior_goto` otherwise).

`plan.parameters` values can be bound into step URLs as `{name}`. A step with
`"foreach": "<key>"` repeats once per item of an array parameter and binds that
item's fields (and `{id}`); the item id labels its result. Supported
postconditions: `all_steps_ok`, `session_alive`, `no_secret_output`.

Output is one JSON line:

```
{ ok, plan{id,skill,origin,risk}, asOf, session{reused,login,loginMs},
  steps[{id,op,ms,…}], results{<stepId>:[{id,status,finalUrl,bytes,data,err}]},
  summary{steps,targets,okTargets,htmlBytes}, postconditions[],
  metrics{elapsedMs,outputBytes,toolCalls:1,…} }
```

`--max-bytes` (default 256 KiB) drops the extracted payloads, keeping the shape,
when the result would be larger. `--no-login` refuses to fill anything and
fails if the session is absent. The suite `bash tests/plan-guards.sh` proves the
gate without a browser; `tests/run-tests.sh planguard` runs it with the rest.

### Page fingerprint (`page_fingerprint`, `--require-fingerprint`)

A plan says *what* to do; `plan.page_fingerprint` says *which page* it was
recorded on (`bin/ax-hash.mjs`). It hashes the snapshot's structure — role, name
and depth of each node, in document order — and deliberately leaves out `[ref]`
(renumbers every call), `[scope]`/`[shadow]`/state tokens (move as the page is
used) and the `title:`/`url:` header (a parameterized plan changes both).

At the first `goto` the runner snapshots the page it landed on and reports
`fingerprint{status,expected,actual,value,anchor,nodes}` — `value` is the full
`ax:1:<hex>` to paste into the plan. A mismatch is **reported but
not refused** unless `--require-fingerprint` is given, and only that flag turns
`fingerprint_changed` / `fingerprint_version` / `fingerprint_missing` /
`fingerprint_malformed` into a failed run (`ok:false`, exit 1) before any later
step acts. A value that cannot be read is refused at validation time, before
Chrome, so a hand-edited plan cannot talk the gate out of comparing.

## Credential vault

`agent-vault/vault.py` keeps values **Fernet-encrypted** at rest
(`agent-vault/entries/<name>.enc`, mode 0600; key `agent-vault/keys/vault.key`, 0600).
A value enters only through **stdin or a file the user placed**, never as a command-line
argument, and `store --from-file` shreds that file as part of the same command. `use`
decrypts in memory and hands the value to a child command through its environment
(`AGENT_VAULT_VALUE` by default) or stdin. **No command prints a value**; `list` shows names,
purposes and dates only. Rotation is `store <name> --purpose … --force`; removal is
`delete <name>` (shreds the file).

## Automatic credential intake (plugin)

Getting a password from the user into that vault without a chat message is a separate, optional
piece: [`extensions/vault-intake/`](extensions/vault-intake/README.md).

```
vault logins ──► sheet created, usernames pre-filled ──► user types only the password
      (no Google account: a form file, filled on the user's phone and sent back)
                                                              │
        vault <── values stored, cells/file cleared or shredded ◄┘
```

- **Requirements:** Google path — a connected Google account with Sheets access (`gog`), nothing
  else. File path — none; a phone that can open `.tsv`, `.csv` or `.xlsx`.
- **Fallback:** sheet first; if Google is unavailable, refused, rate-limited past one retry, or the
  user declines, the table travels as a file once (TSV → CSV → XLSX, one attempt each).
- **Boundary:** values move through stdin/pipe only, are never printed, and the source is cleared
  (sheet cells) or zeroed and deleted (file, attachment copies) right after intake.
- **One command proves it:** `bash extensions/vault-intake/selftest-intake.sh` builds throwaway
  sheets for two different fake profiles, round-trips them, and trashes everything.

The plugin reads three keys from `~/.config/pickle-ultra/config.json` (mode 0600,
overridable with `PU_CONFIG_DIR`):

| key | meaning | default |
|---|---|---|
| `sheet_id` | the sheet the plugin created (plus `sheet_url`) | empty → the file path is used |
| `sheet_tab`, `sheet_range` | where rows are read and cleared | `in`, `in!A2:C200` |
| `agent_name` | appears in the sheet title `<agent> 인입 (자동 파쇄)` | `Pickle Ultra` |

## Long-running use: keep the daemon warm

A `warm` daemon is what makes the first read of the hour cheap — and a `warm`
daemon is a process that can die quietly (OOM, a recycled sandbox, a profile
`SingletonLock` left by a hard kill). A **public default** of one hourly
liveness check plus **one restart per day at 00:00** keeps both properties:

```bash
# cron — one-shot verbs, no supervisor needed
0 * * * * /opt/pickle-ultra-browser/examples/keepalive/daemon-keepalive.sh ensure
0 0 * * * /opt/pickle-ultra-browser/examples/keepalive/daemon-keepalive.sh restart

# or systemd — one loop, one owner
#   ExecStart=…/examples/keepalive/daemon-keepalive.sh loop --interval 3600 --daily-at 00:00
#   Environment=AI_GW_LOCK_DIR=/opt/pickle-ai-gw/.run/locks   # so a restart never interrupts an answer
```

`check` starts nothing (exit 0 up / 3 down) and only believes the daemon's own
status object; `ensure` warms only when down and switches idle auto-stop off
(`run.sh keep`) so the daemon stays warm; the daily `restart` bounds uptime. The
restart is **deferred while an answer is being written** — a page held by a
running script, or a `pickle-ai-gw` run lock with a live pid (`--ai-gw-lock-dir`,
`$AI_GW_LOCK_DIR`) — and the daily stamp is only written once the restart came
back up, so a busy spell or a failed warm never costs the day (`--force`
overrides; a deferred `restart` exits 76). `00:00` is the shipped default and
`--daily-at` moves it — the schedule belongs to the deployment, not to the code.
Details, log format and troubleshooting: [docs/DAEMON-KEEPALIVE.md](docs/DAEMON-KEEPALIVE.md).

## Answer artifacts: the note rule

This tree writes verdict lines, PNG/PDF and JSON — **no Markdown answer files**.
When an answer is written as a note (it is, by the ask gateway in
`pickle-ai-gw`), the format is one rule with one implementation: finished
answers under `notes/<date>/<HHMMSS>-<provider>-<slug>.md` with YAML
frontmatter, failed/partial text under `failed/` only, and the month MOC plus
`notes.manifest.json` **derived** from the notes (`ai-gw-notes rebuild`) rather
than authored here. Field list, slug rule and the search/reuse contract:
[docs/NOTES.md](docs/NOTES.md). Nothing in this tree re-implements the index.

## Layout

```
bin/          run.sh chain.sh fetch.sh detect-page.py detect-code.sh doctor.sh selftest.sh
              cdp-daemon.mjs cdp-client.mjs snaptrim.py html2text.py routecache.py
              vault-login.mjs plan-replay.mjs vault-match.py batch.sh chrome-wrapper.sh
              pu-config.sh pu-config.mjs idle-stop.sh
tests/        HTTP fixture server, fixture pages and the suites (run-tests.sh runs them all)
examples/     keepalive/ — always-on daemon: hourly socket check, 00:00 daily restart
                                    (deferred while an answer is in flight)
docs/         PARITY.md (what was ported and why not), DAEMON-KEEPALIVE.md, NOTES.md
agent-vault/  vault.py (encrypted store; keys/ and entries/ are gitignored)
extensions/   vault-intake/  optional: automatic intake (Sheet or file), + selftest-intake.sh
vendor/       fetch_chrome_deps.py (Chromium shared libraries, no root)
config.env.example
pickle-bootstrap.sh   node + chromium + libs + awk, then a smoke test
```

Every environment variable uses the `PICKLE_ULTRA_*` prefix (`PICKLE_ULTRA_CHROME`,
`PICKLE_ULTRA_STATE_DIR`, `PICKLE_ULTRA_PROFILE`, `PICKLE_ULTRA_EPHEMERAL`, …); the shorter
runtime knobs (`PU_*`, `PU_SETTLE_MS`, `PU_CHROME_ARGS`, `PU_EPHEMERAL_MIN_MB`, `PU_TOOLS`)
are documented in the scripts' headers and in `config.env.example`.
Install configuration (sheet id, agent name) lives in
`~/.config/pickle-ultra/config.json`, mode 0600. The local intake file lives at
`$PICKLE_ULTRA_HOME/inbox.tsv` (mode 0600, git-ignored).

## Limits

- **A judgment line does not print what the site wrote into the address (na9 39차
  P-87, ported 2026-12-03).** Before this port a landing on
  `/auth?code=SECRETVALUE123&state=xyz` printed the whole address, token included —
  measured on this tree against a local fixture. `url=` is `location.href`, and
  README tells a caller to copy that line into its log. Now a credential-named query
  value becomes `<masked>`, userinfo becomes `…@`, a token-shaped fragment becomes
  `#<masked>`, and the line adds `masked=<n>`; everything else about the address
  (scheme, host, path, parameter order) is unchanged, and a URL with nothing to hide
  is byte-identical. `tests/test-url-mask.sh` (`urlmask`, 17 assertions) locks the
  rule (75 cases), the shell entry and every site that builds a line.
- **The test runner stops a browser a suite left behind (na9 23차, ported
  2026-12-03).** `tests/run-tests.sh` used to stop the previous daemon only *before* a
  hardcoded list of suites, and waited a flat `sleep 1`. Measured here: `guard` ended
  with 11 Chrome processes / 127 threads, `selftest` with 11 / 126, and a single-suite
  run kept them for good — on a host with `RLIMIT_NPROC=256` and ~128 threads per
  browser tree, that is a quarter of the budget for the next suite. Now the runner
  measures Chrome processes before and after every suite (`tests/drain.sh`), stops
  what grew, waits for it to go (floor 1 s, budget 6 s), and after a leak in this run
  also stops a survivor before the next suite; the summary line carries `leaks=`,
  `drain_stops=`, `pre_stops=`. `PU_TEST_DRAIN=0` / `PU_TEST_PRESTOP=0` turn it off.
  `tests/test-runner-gate.sh` (`runnergate`, 46 assertions) locks the policy against
  the measured numbers and executes both ends with the probes stubbed.
- **A leak in another state directory is still a leak (na9 24차, ported
  2026-12-04).** The count above only sees Chrome processes of *this* tree, and five
  suites here start a browser in their own temporary state, which `run.sh stop`
  cannot reach: the count read 0 while ~128 threads stayed taken. The runner now also
  takes the pid set of every Chrome of this uid before each suite, and what appeared
  during it is that suite's — ended with TERM, then KILL after the settle budget, and
  never a process that was already up (`BASE_CHROME_PIDS`). Before a suite starts,
  `proc_gate` waits (≤10 s) for pids this run grew and names any that are still
  there; it warns, it never aborts, and `PU_TEST_PROCGATE=0` turns it off. The
  summary carries `kills=`, `pgate_waits=`, `pgate_stuck=`. `runnergate` is 81
  assertions now (pid identity, TERM→KILL, a leak only the pid set can see, a
  pre-existing browser spared).
- **`--help` is a question that succeeded (na9 25차 P-108/P-106, ported
  2026-12-04).** Measured before the port: `batch.sh --help` answered "steps file not
  found" (exit 1), `chain.sh --help` "인자가 모자란다" (2), `fetch.sh --help` "알 수
  없는 옵션" (2), `vault-perms.sh`/`doctor.sh --help` usage on stderr (2), and
  `idle-stop.sh --help` **started the watchdog**. Every entry point now prints its own
  header on stdout and exits 0, cut at `set -uo pipefail` rather than at a fixed line
  number (`selftest.sh` printed `2,25p` — into the code, and short of its last header
  lines); the argument contract is unchanged. `run.sh --help` also states the exit
  codes for the first time (0 ok / 1 ran and failed / 2 usage, browser untouched /
  `batch` passes its child's 0/1/2 / 3/4/5 belong to `chain.sh`), and a dash-leading
  word that is not `-f` is refused with exit 2 before anything starts — it used to be
  eval'ed as inline JS (`run.sh --nope` booted the daemon, rc=1). `helpexit` (80
  assertions) locks it, including the header compared byte-for-byte with the file.
- **`run.sh --help <cmd>` answers about that command (na9 25차 P-110/P-113, ported
  2026-12-04).** Before, a word after `--help` was ignored and the whole 41-line
  manual came back. Now `--help open` prints `open`'s lines (a usage line starts with
  exactly two spaces, its continuations with more, and the name column ends at the
  first run of two spaces — this manual puts the description on the same line),
  `--help commands` prints the 18 names one per line, and a word that is not a
  command is refused (exit 2, the list on stderr) rather than answered with
  everything. The list, the match and the print come from one rule, so a name that
  is listed always has a section — `helpexit` asserts exactly that, and that `--help
  open` carries `--diff` while no other command's line leaks in.
- **The extension entry points and the node tools answer `--help` too (na9 28차
  P-119/P-127/P-129/P-130, ported 2026-12-05).** The same question was still being
  answered as a failure one directory down: `bin/vault-login.mjs --help` and
  `extensions/vault-intake/vault-sheet.mjs --help` exited 2 with usage on stderr,
  `vault-sheet.mjs status --from-json F` said "unrecognized arguments" for an
  option the file's own usage line advertised (init's five options were promised to
  `status`), the six `.sh` entry points under `extensions/` answered only after
  reading the config and finding node (no node → `fail code=node`, exit 1), and
  `vault-intake-route.sh --help` printed its header **and six lines of its own
  code** (`sed -n '2,40p'`, a fixed range). Now every one prints its own header (or
  its own usage lines) on stdout with exit 0 before the config is sourced or node is
  looked for; `status` names the option's owner (`error: --from-json belongs to
  init`, exit 2) and each subcommand's usage names only its own options. The same
  file's `--json` line was a `python3` one-liner in a file that already refuses to
  run without node: on a host without python3 it printed nothing and still exited 0,
  so a caller branching on `--json` read "no facts". It is written by node now, with
  the separators and key order the line always had. `helpexit` 119 assertions.

- **A bundle is fresh when every file it was built from is unchanged (na9 28차
  P-131/P-133/P-135, ported 2026-12-05).** `doctor` compared one entry file per
  bundle, by mtime, for three of the six bundles — `vault-sheet.mjs`,
  `vault-form.mjs` and `intake-all.mjs` were in neither list — while its verdict
  read "6 bundles present and newer than their sources". A bundle is not one file
  either: `dist/vault-intake.mjs` is the four tools plus `lib.mjs`, and
  `dist/cdp-daemon.mjs` the modules it imports; and this tree commits `dist/`, so
  after a checkout or a tar every mtime is the same and a source restored from an
  older copy looks fresh. Now `bin/build-dist.mjs` records what it actually read in
  `dist/.sources.tsv` (sha256 per file per bundle, 23 rows on this tree), `doctor`
  answers from that stamp (and says `no build stamp — entry files only` when there is
  none, `not understood` when the format is not its own), and the bundle table lives
  once in `bin/pu-config.sh` (`pu_dist_pairs`) so the count in the verdict and the
  check are the same six lines. `doctor --rebuild-dist` reports what the new stamp
  says, not what the build claimed. A file in `dist/` that no build wrote used to be
  printed as the build's own output and `chmod`ed 0755; it is now named as leftover.
  `diststamp` (29 assertions) locks the table against the builder, this tree's stamp,
  changed/deleted/untouched sources, both fallbacks and the stray-file answer.
- **An argument a command does not take is refused, not dropped (na9 19차
  P-69/P-71/P-72, ported 2026-12-02).** Before this port `run.sh read <url>
  --leann` read the page with the filter off and said nothing (the caller thought
  it had a filtered answer), `run.sh read --leann <url>` made `--leann` the URL,
  `run.sh shot <url> out.png --full` saved a viewport PNG that read like the tall
  page, and `chain.sh read <url> --lean` answered with the unfiltered page. Now an
  unknown option or a second positional exits 2 with one sentence before any
  browser, socket or request; `--` makes the rest positional (`type <url> -- '#q'
  -5`, `click <url> -- e3`); `chain.sh` takes `<mode> <url>` and nothing else and
  points a filtered caller at `run.sh`; `batch.sh` fails a step that breaks its own
  shape (`warm extra`, `js a b`, `read` with no URL); `shot --full/--clip/--ref/
  --tile` says those flags are not in this build; and `fetch.sh` never hands a
  dash-leading URL to curl — measured here, `fetch.sh "-K<file>"` made curl read
  that file as its own configuration, so the request came from the file.
- **A missing value or positional is an argument error, not a page failure
  (na9 20차 P-74/P-82, ported 2026-12-02).** The same sweep's other half: `run.sh
  read <url> --depth` used to end rc=1 with empty stderr (the `shift 2` failing
  under `set -e`) and `${1:?usage: …}` printed the shell's `line 743: 1: usage: …`
  with rc=1 — the code a page failure uses, so a typo read as a site that
  refused. Now every lane's required value/positional (`--depth`, pdf
  `--paper/--margin/--scale`, the target of click/type/check/extract/shot/pdf/
  batch-urls, `-f`, `batch.sh`'s steps file, `fetch.sh`'s URL) answers exit 2 with
  one sentence naming it, before a browser, a socket or a request. `-- -5` still
  passes a dash-leading value.
- **A `plan.json` says only what the replay gate defines (na9 20차 P-77, ported
  2026-12-02).** An unknown key used to be dropped: `"limt": 50` ran with the
  default cap, `"signals"` instead of `"signal"` turned the `auth_check` signal
  off, and `"concurrency": true` counted as 1 because `Number(true)` is 1. Now
  the plan's keys and each step's keys are compared with the three ops this build
  has (`goto`, `auth_check`, `fetch_extract`) before Chrome opens; a wrong type is
  refused rather than coerced, and a count outside the expected range is printed
  as `plan_schema_warning=` (silenced by `--quiet`) — `node bin/plan-replay.mjs
  --help` lists the options, `bin/plan-schema.mjs` is the rule.
- **A `skill.json` says only what the runner reads (na9 21차 P-83, ported
  2026-12-02).** The folder's other declaration had the plan's old hole with worse
  consequences: `"writes":"true"` (the string) passed the gate as read-only,
  `"methods":"POST"` fell back to GET, an unknown key was dropped, and
  `"plan": "../outside/plan.json"` made the runner open a file outside the skill
  folder. Now `bin/skill-schema.mjs` names each of those (`skill_unknown_key:`,
  `scope_writes_not_a_boolean:string`, `scope_methods_not_an_array:string`,
  `skill_origin_not_an_origin:`), refuses `plan`/`extractors` that leave the folder
  before reading them, and `node bin/plan-replay.mjs --compile <dir>` runs that gate
  alone — no daemon, no Chrome (`tests/test-skill-schema.sh` 16/0,
  `tests/skill-schema-cases.mjs` 49/0).
- **`config.env` is applied, or its lines are named (na9 37차 P-85, ported
  2026-12-03).** It is the one settings file this tree *sources*, and it was
  applied with no witness: measured here before the port, `PICKLE_ULTRA_HEADLESS
  = 1` (spaces around `=`) made `run.sh` exit 127 before doing anything (bash ran
  a command with that name under `set -e`), a file edited on Windows left `1\r`
  so every `= "1"` read the flag as off, `PICKLE_ULTRA_EPHEMERAL=true` meant off,
  and a typo'd key was exported to nobody. Now `bin/config-schema.mjs` names each
  line that is not applied (`not-assignment`, `bad-key`, `extra-words`,
  `unbalanced-quote`, `crlf`, `bad-value`, `duplicate`, `unknown-key` with a
  suggestion), the vocabulary comes from `bin/*.sh|mjs|py` rather than a second
  list, and `pu-config.sh` stops a file bash cannot parse from being sourced at
  all (one unusable line no longer kills the command; `PU_CONFIG_SKIP_CHECK=1`
  restores the old path). `bash bin/doctor.sh` prints `config-values` (PASS/WARN)
  and `config-syntax` (FAIL, never critical) (`tests/test-config-schema.sh`
  62/0).
- **The test runner's own lists are checked (na9 20차 P-75, ported 2026-12-02).**
  `ALL` and the `case` labels are two lists that can disagree, and a suite can be
  written and then never run again by the command that claims "everything":
  `tests/test-rate-limit.sh` and `tests/test-vault-route.sh` are in that state
  today (they are named in the registry with their reason, and the suite says so
  on every run). `bash tests/test-suite-registry.sh` fails when a new suite is
  neither dispatched nor declared, and when a declared row stops being true.
- **The runner's totals are the numbers it wrote per suite, and `--json` is the
  same numbers (na9 65차 P-139 · 64차 P-137, ported 2026-12-06).** The totals used
  to be re-read from the transcript the runner had just printed, so a failing
  suite's own evidence was counted as a result: measured here with two stubs, a
  failing suite that printed `FAIL totals run-tests: suites=2 PASS=99 FAIL=7`
  above its own `PASS=1 FAIL=1` made the run say `PASS=103 FAIL=8` for a true 4/1.
  Now every total, and every `--json` row, is the
  `SUITE <name> PASS=<n|?> FAIL=<n|?> [SKIP=<n>] rc=<code> ms=<ms>` line the
  runner wrote for that suite. A suite that leaves no answer prints its last
  sentence as a `?` line under the `SUITE` line (`       ?  test-batch-fields:
  node not found`) and the summary counts it in `unparsed=`; `skipped_suites=` counts
  the suites that said `SKIP` with exit 2 (a skip is not a failure); a name the
  runner does not know is a row too (`PASS=?`, `rc=2`, `answered=false`, reason
  `unknown suite: <name>`).
  `bash tests/run-tests.sh --json [names]` ends with one JSON line whose every
  row is
  `{"suite":"<name>","pass":0,"fail":0,"skip":0,"rc":0,"ms":0,"answered":true,"skipped":false}`:
  `{"suites":[...],"total":{"pass":0,"fail":0,"skip":0,"unparsed":0,"ms":0},"failed_suites":0,"skipped_suites":0,"subset":false,"suites_total":43}`
  — the totals are the rows summed, so the line and the human summary cannot
  disagree, and `total.ms` is that sum too, **not wall-clock time**: the gates,
  drains and browser starts between suites are in none of the rows. `--list`
  prints the registry (`ALL`) in run order, that list is `suites_total`, and the
  runner's header no longer keeps a second copy of it. `tests/test-runner-json.sh`
  (`runnerjson`) drives the real runner in a synthetic tree over every shape a
  suite prints and reads the line with `python3`'s JSON parser.
- **The line says the document's own HTTP status (na9 18차 P-61, ported
  2026-12-01).** `open`/`read` now carry `http=<n>` when the site answered with
  an error page (>= 400) — before this port the browser lane measured the status
  and never printed it, so a site's 404/500 error page with real text came back
  as `status=ok` with that text as the body. `--fail-http[=4xx|5xx|all]` makes it
  fatal: `code=F-NOTFOUND` (404/410) or `code=F-SERVER` (the rest) with
  `reason=status_<n>`. A 2xx/3xx line is byte-identical to before, and a more
  specific verdict keeps its code (403 stays `F-IP`, 429 stays `F-RATE`).
- **`open --diff` asks what changed, not for the whole tree (na9 18차 P-63,
  ported 2026-12-01).** Together with `--no-nav` (read the document the tab
  already holds) it prints only the lines that differ from the previous listing
  of this document and this option set, and the verdict line carries
  `diff=1 baseline=<0|1> added= removed= changed=` (`diff_truncated=` when the
  change list was cut at 200 lines). A first diff, a different option set, or a
  document the tab replaced without a listing in between answers with the whole
  tree and says which case it is (`baseline=0`, `doc_changed=1`).
- **Every list says when it was cut.** `open`'s element listing stops at
  `MAX_SNAPSHOT_ELEMENTS` (300) and the `%%REFS%%` line then says
  `refs=300 truncated=1 refs_cap=300` (plus a sentence on stderr) — `refs=` is the
  size of the list, not of the page. `extract` returns 200 rows by default
  (`--limit` up to 2000) and the verdict line carries `extract= total=` with
  `truncated=1 limit=` when rows were left out, `cut=` when a row's text (200
  chars) or href/src (500) was trimmed. Before 2026-11-30 both stopped silently.
- **The listing says what it left out and which addresses it cannot promise
  (na9 17차 P-58, ported 2026-12-01).** The `%%REFS%%` line adds `not_shown=`
  (controls that matched the selector but are display:none, visibility:hidden or
  have no box — an `<input type=hidden>` is not counted), `sel_dup=` (rows whose
  `sel=` anchors on an id used more than once in the document) and `sel_cut=`
  (rows whose `sel=` stopped at the 6-level depth cap without an id), each only
  when non-zero, and one stderr sentence names all of them. Before this port a
  button behind a collapsed section was simply absent, and a pasted `sel=` could
  act on a different element than the row it came from.
- **A selector that is not CSS is a typo, not a network failure (na9 17차,
  ported 2026-12-01).** `click`/`type` with a selector Chrome cannot parse (say
  `div[[`) used to end `code=F-NET`; it now ends
  `code=F-SELECTOR reason=invalid_selector` with a stderr sentence pointing at
  quotes/brackets/escapes or the listing's `eN` refs. A timeout (rc=124) is
  never renamed this way.
- **`type` says what the page kept.** `value="…"` prints up to 80 UTF-16 units —
  the unit `maxlength` counts — and the line adds `value_len=` (true length),
  `value_cut=1` when the print was cut, `typed_len=` and `value_short=1` when the
  page kept less than was sent. A cut never ends inside a surrogate pair.
- **`scroll` reports the walk, not a promise.** `scrolls= moved= y= doc_h= vp_h=`
  with `at_end=1` / `fits=1`; `moved < scrolls` on stderr means those steps did
  nothing. A page that scrolls an inner container does not move the window, and
  the note says so instead of claiming the page ends there.
- **A press says which element it reached (na9 48차, ported 2026-12-11).**
  `click`/`check` read the point and the element that owns it in one round trip:
  a target with no box (or whose centre is outside the viewport) is
  `not_visible=1`, and a point another element owns is `F-OCCLUDED covering=` —
  neither was the case before, when both ended `status=ok`. The judgment is
  `document.elementFromPoint` in the page, so it is the browser's own hit test:
  a cover with `pointer-events:none` is not a cover, a child or a `<label>` of
  the target is not a cover, and a closed shadow root or a cross-origin frame —
  paths this tree does not reach — has never been judged by this rule.
  `--force-click` presses the point anyway. `type` refuses a field with no box
  (`not_editable=input:no_box why=no_box`) before any text is sent.
- **The pressed point must reach the target (na9 49차 P-191, ported
  2026-12-11).** The point tried first is the box centre, but the press counts
  as reaching the element only when the thing painted there is the element, its
  content, or the control its own `<label>` operates — being an *ancestor* of
  the target is no longer enough. When the centre does not reach it, the
  element's own line boxes are tried in order and the first point that does
  reach it is the point pressed: an inline link wrapping onto two lines used to
  be pressed in the empty space beside its second line (the `<p>` took the
  click, the tab did not move, the line said `status=ok`), and a checkbox whose
  own `<label for=…>` paints over it used to be refused as covered although a
  press on that label operates the box. When no point of the element's own
  reaches it, the refusal is what it was and `covering=` names what is painted
  at the centre.
- Datacenter egress: Cloudflare Managed Challenge and many bot walls cannot be passed.
  Reported honestly as `F-BOT`/`F-IP`.
- **Chromium sandbox**: the flag follows the host. `PU_CHROME_SANDBOX=auto` (default) uses
  the sandbox when user namespaces (or a setuid `chrome_sandbox`, or macOS seatbelt) are
  available, and otherwise launches with `--no-sandbox` **and says so** on stderr and in
  `cdp-daemon.log`. `require` refuses to launch instead; `off` accepts the risk silently.
  In a container without user namespaces the sandbox genuinely cannot start, so the
  fallback is the only way to run at all — but it is never silent.
- `.state/route-cache.json` is a **diagnostic record only** (`bin/routecache.py`): it stores
  what L1 saw, per domain, for debugging. The chain never reads it to skip a lane — a
  challenge is per path/session/edge and skipping would block working pages.
- Settling is time-based (`PU_SETTLE_MS`, default 4000) — there is no condition wait.
- Viewport screenshots only; no element screenshots, no PDF, no hand-over to a human.
- Reads are anonymous. Anything behind a login belongs to the host agent's browser.

## 한국어 요약

**피클 울트라 브라우저**는 AI 에이전트가 자기 샌드박스 안에서 페이지를 **읽고·모으고·가볍게
조작**하는 헤드리스 브라우저 하네스입니다. chromium을 raw CDP로 직접 몰고, 명령마다 판정 한 줄
(`%%CHAIN%% … next=none|builtin-browser|builtin-browser-vault|ultra-vault-login`)을 남겨 에이전트가 다음 수를
스스로 정합니다.

- **장점**: ① `Plan Replay`가 사이트 스킬 하나로 여러 페이지를 **1회 호출·수 KB JSON**으로 받습니다
  (파일럿 실측: 내장 브라우저 31회·약 4분 → 1회·4.5KB·11~12초, 웜 세션). 모델이 페이지 스냅샷 대신
  필드만 읽으니 반복 감시에서 토큰과 시간이 그대로 줄어듭니다. ② `L0`은 크로미움을 띄우지 않고
  curl로 읽어 정적 페이지 0.6~0.7초(콜드 브라우저 읽기 약 3.5초). ③ 탭 재사용으로 두 번째 읽기부터
  1.27초(콜드 3.51초, `bash tests/bench.sh`).
- **언제 무엇을 (`R0` 사전 판정)**: 체인을 순서대로 두드리기 전에 작업 성질로 먼저 가릅니다.
  ① 결제·보안 키패드·캡차/2FA 인계, 실시간 단발 대화, 데이터센터/해외 IP 차단 사이트, 20~30분 연속
  재생·유지는 **내장 브라우저 직행**. ② 정기 감시·반복 조회(`plan-replay`), 다중 URL·대량 추출
  (`batch-urls`·`extract`), 볼트 자동 로그인, 정적 HTML(`L0`)은 **이 하네스 직행**. ③ 그 외 일반 공개
  읽기·단발 조회만 `L0 → L1 → 내장` 기본 체인.
- **하는 일**: `read`/`open`/`click`/`type`/`check`/`scroll`/`shot`/`extract`/배치, 3레인(무브라우저 curl →
  raw CDP) 라우팅, 차단(F-BOT/F-IP)·빈 페이지(F-EMPTY)·로그인벽(F-AUTH) 구분.
- **하지 않는 일**: 로그인·결제·비밀번호 입력·사용자 인계·PDF. 그건 상위 에이전트의 브라우저와
  `browser_fill_secret` 몫이고, 이 하네스는 비밀번호 칸을 아예 채우지 않습니다.
- **자격증명**: `agent-vault`에 Fernet 암호문으로만 저장하고, 값은 표준입출력 파이프로만
  흐르며 출력·로그·대화에 남지 않습니다. 삭제는 `delete`, 교체는 `store --force`.
- **인입(선택 플러그인)**: `extensions/vault-intake/`가 비공개 구글 시트(또는 연동이 없으면 파일 왕복)로
  비밀번호만 받아 볼트에 넣고 원본을 지웁니다 — 자세한 것은 플러그인 README.
- **자동화**: `bin/plan-replay.mjs`가 사이트 스킬(`skills/<host>/skill.json` + `plan.json` +
  `extractors.mjs`)을 읽어, **브라우저를 열기 전에** Origin·경로·읽기전용을 검사하고 한 세션에서
  순서대로 재생합니다. 로그인은 `vault-login.mjs` 자식 프로세스 몫이라 값이 실행기로 오지 않습니다.
- **한계**: 데이터센터 IP라 Cloudflare Managed Challenge는 통과하지 못합니다(정상 동작입니다).
- **상시 운용(기본 `00:00`)**: `examples/keepalive/daemon-keepalive.sh` — 1시간마다 소켓에 실제로 물어
  상태 객체(`daemon:"up"`)로 확인하고, 죽어 있으면 `run.sh warm`으로 재기동(처음 한 번 `run.sh keep`으로
  유휴 자동 종료를 끕니다), 하루 한 번 **00:00**(`--daily-at`로 변경)에 `stop`→`warm` 재시작. 재시작 전에는
  `daemon-busy.mjs`로 **답변 생성 중인지**(붙잡힌 페이지·`pickle-ai-gw` 실행 락) 먼저 보고, 작업 중이면
  아무것도 멈추지 않고 다음 틱에 다시 시도합니다(일일 스탬프도 성공했을 때만). `check`는 아무것도 켜지
  않고 상태만 답합니다(0=up, 3=down). 자세히는 [docs/DAEMON-KEEPALIVE.md](docs/DAEMON-KEEPALIVE.md).
- **답변 노트 규칙**: 이 하네스는 MD 답변 파일을 쓰지 않고, 노트 형식(frontmatter·목차·manifest·검색·
  재사용)의 구현은 `pickle-ai-gw`의 `lib/notes.mjs` + `bin/ai-gw-notes` 하나입니다. 완성 답변은
  `notes/<날짜>/…`, 실패·부분 답변은 `failed/`에만. [docs/NOTES.md](docs/NOTES.md).

설치·검증 절차는 [INSTALL.md](INSTALL.md), 설치 직후 사용자에게 할 고지는
[NOTICE-TO-USER.md](NOTICE-TO-USER.md)에 있습니다.

## Dependencies

Nothing below is bundled in this repository: each piece is fetched or resolved at install time
and remains under its own license.

| component | how it arrives | license |
|---|---|---|
| Node.js 22 LTS | `pickle-bootstrap.sh` downloads the official tarball; skipped when `node` ≥ 22 exists | MIT |
| Chromium / Chrome for Testing | `npx playwright install chromium`, or an existing browser | BSD-3-Clause and others |
| Playwright CLI | used only for the Chromium download | Apache-2.0 |
| Python `cryptography` (Fernet) | must already be installed (`pip install cryptography`) | Apache-2.0 / BSD |
| Debian packages for Chromium's shared libraries | `vendor/fetch_chrome_deps.py` extracts `.deb` files at install time | each package's own license |
| `gog` CLI (Google Sheets/Drive) | provided by the host agent's environment; optional | its own license |

## License

MIT — see [LICENSE](LICENSE).
Not affiliated with Google, Cloudflare, or any site it reads.
