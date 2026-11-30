# Answer notes — one rule, one implementation

This tree is a browser harness: commands print a verdict line
(`%%CHAIN%% …`) and write non-Markdown artifacts — `shot` (PNG), `pdf`,
`extract` (JSON), `plan-replay --out` (JSON). **It does not write Markdown answer
files.** So this document is a rule this tree follows when a Markdown answer is
produced *for* it, not a description of a code path inside it.

The rule and its only implementation live in the ask gateway,
[`pickle-ai-gw`](https://github.com/osh3772-star/pickle-ai-gw):

| what | where |
|---|---|
| note format, slug, frontmatter, tags | `lib/notes.mjs` (`slugify`, `writeNote`, `renderNote`, `parseNote`) |
| month MOC + `notes.manifest.json` | `lib/notes.mjs` (`rebuildIndex`), `lib/notes-cli.mjs` |
| search | `ai-gw notes search "<질의>" [--tag]…` |
| reuse before waking a browser | `findReusableNote` behind `ai-gw ask --reuse` |
| the format's tests | `tests/notes.test.mjs` in that repo |

Nothing here re-implements any of it. If a future command in this tree ever
writes a Markdown answer, it must do one of two things — never a third:

1. **Delegate**: call `bin/ai-gw ask …` and let the gateway write the note; or
2. **Reference**: use that module's exported functions (or a verbatim port of
   them) and keep the field names and folder layout below unchanged.

A second note format, a second index file, or a second slug rule is the failure
this document exists to prevent.

## The rule

**File**

```
<vault>/notes/<YYYY-MM-DD>/<HHMMSS>-<provider>-<slug>.md
```

- `slug`: the first part of the prompt — lowercase, whitespace → `-`, only
  letters/digits/`_`/`-` kept (Korean letters are letters, so they stay), capped
  at 40 characters, `note` when there is nothing usable.
- Same second, same prompt: `-2`, `-3` … — a note is never overwritten.

**Frontmatter** (one line per scalar; values with `:` `"` newline are
JSON-quoted so they round-trip exactly)

```yaml
---
id: 211501-gemini-lms-강의-자동-재생-스크립트에서-재생-속도-고정하는-법-예제로
type: note
date: 2026-11-30T21:15:01+09:00      # local time WITH its offset
provider: gemini
model: 4-neon
reasoning: high
ms: 8456
chars: 5321
status: ok
prompt: "LMS 강의 자동 재생 스크립트에서 재생 속도 고정하는 법: 예제로"
tags: [gemini, 4-neon, high, lms, 강의, 자동]
source: ai-gw
schema: note/1
---
```

**Finished vs failed — two trees, never mixed**

| kind | path | indexed? |
|---|---|---|
| finished answer | `<vault>/notes/…` | yes |
| a run that died (timeout partial, error leftovers) | `<vault>/failed/…partial.md` | **no** — never in a note, a MOC, a manifest or a search result |

A scan of the answer vault must never have to tell a finished answer from
debris; that is why the split is a directory boundary and not a suffix.

**Index — derived, never authored**

- `<vault>/index/<YYYY-MM>.md` — a table-of-contents note per month:
  `- [[<note file name>]] — <first 60 characters of the prompt>`, ordered by
  date then name, byte-identical when rebuilt.
- `<vault>/index/notes.manifest.json` — `{id, path, date, provider, model,
  reasoning, status, chars, tags, prompt, prompt_short}` per note. `path` is
  relative to the vault, so an embedding index added later reads `path`, opens
  the note and keeps its vectors keyed by `id` — no file moves, no note rewrite.
  `prompt` is the question with whitespace collapsed and its **case kept**
  (`version` 2; a version-1 manifest stored it lowercased, so a reader that meets
  one compares against the notes instead).
- Every vault write (`note`, manifest, MOC) is a temp file + `rename(2)`: a
  concurrent reader — another ask, a search, an indexer, Obsidian — sees the old
  bytes or the new ones, never half of either.
- Rebuilt from the notes at any time: `ai-gw-notes rebuild` (or
  `ai-gw notes rebuild`). A month whose notes are gone loses its MOC.

**Search** — `ai-gw notes search "<query>" [--tag t]… [--limit N]` prints, per
hit, the relative `path`, a frontmatter summary and up to three matching lines
(body lines before frontmatter lines), then one `status=ok hits=… scanned=…`
line. Words match with their case (`SELECT` is not `select`); tags are labels and
are compared folded. Quiet text on purpose: a model can quote it as-is.

**Reuse** — `ai-gw ask` consults the vault *before* the lock and the socket. A
note with the same prompt (**whitespace collapsed, case kept** — `SELECT * FROM t`
and `select * from t` are different questions), the same provider, model and
reasoning, `status: ok`, inside the age window (24 h by default) is returned as
the answer: `status=ok reused=<note path> turns=0`, no daemon, no browser, no
duplicate note. `--max-age` moves the window, `--no-reuse` forces a fresh ask.

## Why this tree does not carry the vault itself

It has no answer-writing verb to attach the rule to, and a browser harness that
grew a second Markdown store would be two places to keep honest. The gateway
owns the vault because it owns the answers. When this tree gains a verb that
produces an answer, route it through the gateway or port `lib/notes.mjs` — and
run that repo's `tests/notes.test.mjs` against the port.

## 한국어 요약

이 하네스는 판정 줄·PNG/PDF/JSON만 쓰고 **MD 답변 파일을 만들지 않습니다.** 그래서 노트 규칙은
문서로만 두고, 구현은 하나 — `pickle-ai-gw`의 `lib/notes.mjs`(+`bin/ai-gw-notes`)입니다.
규칙: `notes/<날짜>/<HHMMSS>-<provider>-<slug>.md`, frontmatter(date·provider·model·reasoning·ms·
chars·status·prompt·tags·source), 실패·부분 답변은 `failed/`에만(색인·검색에 안 들어감), 목차
`index/<YYYY-MM>.md`와 `notes.manifest.json`은 notes에서 재생성. 나중에 이 트리에서 MD 답변을 쓰는
명령이 생기면 ①게이트웨이에 위임하거나 ②그 모듈을 그대로 포팅하고, 인덱스 생성기를 새로 만들지 마세요.
