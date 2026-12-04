# Keeping the daemon warm (health check + daily restart)

A warm daemon is what makes the second read of the hour as cheap as the first
(see README › "Start-up: what a cold read costs and why"). But a daemon is a
process: it can die on OOM, when a sandbox is recycled, or when a profile keeps a
`SingletonLock` from an earlier hard kill — and a stale `cdp-daemon.sock` left
behind makes every subsequent call end at `F-NET`. Something has to look at it
on a schedule. That is `examples/keepalive/`:

| file | what it is |
|---|---|
| `daemon-keepalive.sh` | the policy: hourly check, warm when down, one restart a day |
| `daemon-busy.mjs` | "is anyone working right now?" — asked before every restart |

Keep the two together: the shell script looks for the helper beside itself and
runs it with the same node it resolved.

## The policy

| when | what | why |
|---|---|---|
| every hour | a real socket round-trip (`{"type":"status"}`), then `run.sh warm` **if it did not answer** | a socket *file* proves nothing; only the daemon's own status object (`daemon:"up"`, with a `chrome` field) does. This is the check that catches the stale-socket case — and a reply that merely contains the word "daemon" is not an answer. |
| every day at **00:00** local | `run.sh stop`, then `run.sh warm` — **unless something is being answered** | bounds uptime, so renderer threads and a wedged tab cannot accumulate; a stop also clears a `SingletonLock`/stale socket that a hard kill left behind. |
| before that restart | ask `daemon-busy.mjs` | a stop closes every page: an answer being written right now would be lost. See below. |
| on first adoption | `run.sh keep` (unless `--no-keep`) | `run.sh warm` arms the idle watchdog (auto-stop after 10 quiet minutes), which is the opposite of "always warm". `keep` is the tree's own switch for that. |

**00:00 is the default, not a product constant.** This repository ships the
public default at midnight; a deployment that shares a host with other nightly
jobs should move it (`--daily-at 04:10`, for example) and keep the interval at
one hour. The schedule is an operational decision — the script takes it as an
argument and writes it into the log line so the effective value is never a guess.

## When it does not restart: work in flight

A restart is `stop` + `warm`, and `stop` closes every page. If a question is
being generated at 00:00 — an `ai-gw ask`, a `run.sh read`, any script holding a
page — that answer would be gone and its caller left with a dead socket. So the
restart asks `daemon-busy.mjs` first, which checks two independent sources:

1. **The daemon's task spaces.** `{"type":"status"}` lists the live spaces; the
   helper asks each one which of its pages a running script is holding. A space
   that only keeps a warm tab is *idle*, not busy — `run.sh warm` ends with
   `finish({keep:[page]})`, so a warm daemon always lists a `pu-main` space with
   one idle page. Treating "the `spaces` array is not empty" as "busy" would
   never restart again, which is why the page-level flag decides.
2. **ai-gw's run lock.** `pickle-ai-gw` holds one lock file per browser profile
   for the length of one answer (`lib/lock.mjs`, JSON `{pid, host, started_at,
   expires_at, command}`). A lock whose pid is alive on this host and whose
   window has not expired is one answer in flight.

Point 2 needs the gateway's lock directory, which is the only setting you may
have to pass:

```bash
--ai-gw-lock-dir /opt/pickle-ai-gw/.run/locks     # or export AI_GW_LOCK_DIR
```

Empty (the default when `AI_GW_LOCK_DIR` is unset) means "no lock check" — the
daemon-side check still runs, so a restart is still deferred while a page is
held. If the helper cannot read a space's page state it says `state unknown` and
the restart waits: a restart happening a day late costs far less than an answer
being killed mid-sentence.

Busy means **"not now", not "failed"**:

- nothing is stopped and the daily stamp is **not** written;
- the loop asks again on its next tick (`--tick`), so the restart happens on the
  first tick after the runway is clear — a busy spell never costs the day;
- a changed reason is logged immediately, the same reason at most every 30
  minutes, and after `--busy-hold` (default 3600 s) the log says the restart is
  being held so a stuck guard is visible instead of silent;
- `--force` restarts anyway — for a person who knows what is running.

With cron (one-shot `restart`) a deferral exits **76** and the next cron run
tries again; nothing is lost. A crontab that wants a forced window can add
`--force`.

## Install

### cron (one-shot modes)

```cron
# every hour: is it answering? warm it if not
0 * * * * /opt/pickle-ultra-browser/examples/keepalive/daemon-keepalive.sh ensure  >>/opt/pickle-ultra-browser/.state/keepalive.cron.log 2>&1
# every day at 00:00: one deliberate restart (exit 76 = deferred, work in flight)
0 0 * * * /opt/pickle-ultra-browser/examples/keepalive/daemon-keepalive.sh restart >>/opt/pickle-ultra-browser/.state/keepalive.cron.log 2>&1
```

cron gives the job a bare `PATH`; the script resolves node itself (`$PICKLE_ULTRA_NODE`,
`pu_node`, `PATH`, then `<tree>/.tools/node/bin/node`), so no shell profile is needed.

### systemd (loop mode, no cron)

```ini
# /etc/systemd/system/pickle-ultra-keepalive.service
[Unit]
Description=Pickle Ultra Browser — daemon keepalive (hourly check, 00:00 restart)
After=network-online.target

[Service]
Type=simple
Environment=PICKLE_ULTRA_TREE=/opt/pickle-ultra-browser
# The ask gateway's lock directory, so a restart never interrupts an answer.
Environment=AI_GW_LOCK_DIR=/opt/pickle-ai-gw/.run/locks
ExecStart=/opt/pickle-ultra-browser/examples/keepalive/daemon-keepalive.sh loop --interval 3600 --daily-at 00:00
Restart=always
RestartSec=30

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now pickle-ultra-keepalive
journalctl -u pickle-ultra-keepalive -f
```

In loop mode the script holds one lock per state directory
(`.state/keepalive.lock`, a directory whose `pid` file names its owner). A second
loop exits **75** while that owner is alive — never taking the lock for age, so a
loop that has been running for weeks keeps it. The lock is reclaimed when the
owner is gone (dead pid), when the pid now belongs to some other program (the pid
was reused), or when a lock directory sat without a pid for more than two
minutes. The owner removes its own lock on exit and never removes someone else's.

## The four verbs

```bash
K=/opt/pickle-ultra-browser/examples/keepalive/daemon-keepalive.sh

$K check      # answering?  exit 0 up / 3 down — starts nothing, changes nothing
$K ensure     # check, and warm it when it is down (idempotent; safe from cron)
$K restart    # stop + warm; records today's restart — or waits if work is in flight (76)
$K loop       # ensure every --interval, restart once a day at --daily-at
```

Options: `--tree <dir>`, `--state <dir>`, `--interval <sec>` (3600),
`--tick <sec>` (60 — how closely the daily restart follows `--daily-at`),
`--daily-at HH:MM` (00:00), `--log <file>` (`<state>/keepalive.log`),
`--ai-gw-lock-dir <dir>` (`$AI_GW_LOCK_DIR`), `--busy-hold <sec>` (3600),
`--force`, `--no-keep`, `--dry-run`.

Exit codes: `0` ok · `2` usage · `3` down (`check`) · `4` warm/restart failed ·
`17` no node runtime · `75` another loop is running · `76` restart deferred
(work in flight).

## What it writes

One line per decision, to stdout and to `<state>/keepalive.log` (mode 0600):

```
2026-11-30T00:00:02+0900 keepalive[restart] daily restart (--daily-at 00:00)
2026-11-30T00:00:02+0900 keepalive[restart] run.sh stop → exit=0
2026-11-30T00:00:04+0900 keepalive[restart] run.sh warm → exit=0
2026-11-30T00:00:04+0900 keepalive[restart] daemon=up after restart
2026-11-30T01:00:01+0900 keepalive[loop] daemon=up socket=/opt/pickle-ultra-browser/.state/cdp-daemon.sock
2026-12-01T00:00:01+0900 keepalive[loop] daily restart waiting — work in flight: ai-gw run pid 4711 (ask -p 질문) holds 3f9c2a7e1b0c4d55.lock
2026-12-01T00:02:01+0900 keepalive[loop] daily restart (--daily-at 00:00)
```

`.state/keepalive.last-restart` holds the date of the last daily restart that
actually came back up. A restart that stopped the daemon but could not start it
again does **not** write the stamp: the next tick retries instead of waiting
until tomorrow.

## What it does not do

- **`check` never starts anything.** If it is down it says down — that is the
  point of a check.
- No login, no credential, no profile deletion, no `config.env` edit. The only
  state it touches is `<state>/keepalive.*` and the `keep` flag.
- It does not talk to Chrome directly; every start/stop goes through
  `bin/run.sh warm|stop`, so the tree's own profile, lock and watchdog rules
  still apply. The busy check only *reads*: one status question, one question per
  live space, and reads of the lock directory.
- It does not retry in a tight loop: one `warm` per tick, then the next tick
  (one hour later, or 60 s in loop mode only if still down at the next check).

## Troubleshooting

| symptom | look at | likely fix |
|---|---|---|
| `daemon still down after warm` | `.state/cdp-daemon.log`, `bin/run.sh doctor` | missing Chromium or shared libs (`pickle-bootstrap.sh`), or a `SingletonLock` — `bin/run.sh stop` then `warm` |
| `daemon=down` although a process exists | `ls -l .state/cdp-daemon.sock` | stale socket: `bin/run.sh stop` clears it; the next `ensure` warms |
| restarts more often than once a day | `cat .state/keepalive.last-restart` | another supervisor is also restarting it — keep one owner |
| `daily restart waiting — work in flight` for a long time | `node examples/keepalive/daemon-busy.mjs --sock .state/cdp-daemon.sock --lock-dir <ai-gw locks>` | it prints the reason. A stuck ai-gw lock is reclaimed by the gateway itself once `expires_at` passes (15 min); a held page means a script is still running — `--force` only if you know it is dead |
| `another keepalive loop is running` although none is | `cat .state/keepalive.lock/pid`, `ps -p <pid>` | if that pid is another program (reuse) the next start reclaims it; if it is your loop, it is right |

## Where the other side of this contract lives

- The gateway's lock format and directory: `pickle-ai-gw` — `lib/lock.mjs`,
  `AI_GW_LOCK_DIR` in its README (default `<ai-gw>/.run/locks`).
- The daemon's status shape: `bin/cdp-daemon.mjs` (`{"type":"status"}` →
  `{daemon, pid, chrome, port, profile, ephemeral, spaces:[{id,name,pages}]}`).
- The ask path that must not be interrupted: `pickle-ai-gw/lib/cli.mjs` (lock →
  bridge → note).

## 한국어 요약

`examples/keepalive/daemon-keepalive.sh`는 ① 1시간마다 소켓에 실제로 물어(`{"type":"status"}`,
응답을 JSON으로 풀어 `daemon:"up"`까지 확인) 살아 있는지 보고, 죽어 있으면 `run.sh warm`으로 다시
띄우고, ② 하루 한 번 `00:00`(기본값, `--daily-at`로 변경)에 `stop`→`warm`으로 재시작합니다. 처음 한 번
`run.sh keep`을 걸어 유휴 자동 종료를 끕니다 — 안 그러면 10분 조용할 때 스스로 꺼집니다.

재시작 전에는 `daemon-busy.mjs`에게 **지금 답을 만들고 있는지** 먼저 묻습니다: 데몬의 태스크
스페이스에서 스크립트가 붙잡고 있는 페이지(따뜻하게 남겨 둔 탭은 놀고 있는 것이라 세지 않습니다)와
`pickle-ai-gw`의 실행 락(`--ai-gw-lock-dir`, 기본 `$AI_GW_LOCK_DIR`, 살아 있는 pid + 만료 전)을 봅니다.
작업 중이면 **아무것도 멈추지 않고** 그날 스탬프도 쓰지 않으며, 다음 틱에 다시 시도합니다 — 바쁜
구간이 하루를 날리지 않고, 답변이 중간에 끊기지도 않습니다. `--force`는 그래도 재시작합니다.
`restart`가 유예되면 종료코드 **76**입니다.

일일 스탬프는 재시작이 실제로 성공(상태 확인 통과)했을 때만 씁니다 — 실패한 재시작이 그날을 닫아
버려 다음 시도를 막지 않도록. 루프 락(`.state/keepalive.lock`)은 소유자 pid가 살아 있으면 아무리
오래돼도 회수하지 않고, 소유자가 죽었거나 그 pid가 다른 프로그램 것으로 재사용됐을 때만 회수합니다.
`check`는 아무것도 켜지 않고 상태만 말하며(0=up, 3=down), `ensure`는 cron에, `restart`는 매일
`00:00`에, `loop`는 systemd에 그대로 걸면 됩니다. 개인 경로나 자격증명은 쓰지 않고, 트리 밖에서는
`<state>/keepalive.*`만 만집니다.

## 한 호출 = 한 묶음 (2026-12-04 실측)

`shell` 도구의 샌드박스는 **호출이 끝나면 그 호출의 자손 프로세스를 정리**한다. 그래서 명령을 잘게
나눠 `run.sh status`만, `vault-login`만, `run.sh read`만 하는 식으로 호출을 쪼개면 매 호출이 콜드
스타트(3.2~3.6초)와 볼트 로그인(8.4초)을 다시 물고, 데몬은 매번 죽는다 — 2026-12-04 12:47 로그에
`cleared stale SingletonLock`이 40초 사이 3회, 직후 `cdp-daemon.pid`가 dead로 남았다.

- 한 번의 `shell` 호출 안에서 **데몬 기동 → (필요하면) 볼트 로그인 → 조회 → `pdf`/스크린샷 저장 →
  `gog` 업로드**를 끝낸다. 호출 사이에 탭·쿠키를 넘겨받는 설계는 이 호스트에서 성립하지 않는다
  (예외: `vault-login --wait-answer-file`처럼 한 호출 안에서 폴링하는 브리지).
- 한 호출에 다 넣기 버거우면 **강좌·URL 3개 단위**로 쪼갠다. 각 호출이 스스로 로그인하는 8초 손해는
  감수한다. 7개를 한 호출에 밀어넣다 300초 상한에 잘리면 그쪽이 더 느리고, 어디까지 했는지도 흐려진다.
- 진단(`run.sh status`, 소켓·pid·health 확인)은 **정상 경로에 넣지 않는다.** 실패했을 때 그 호출 안에서만
  본다. 조사·문서 읽기도 첫 호출 전에 끝내고, 실행 호출에는 실행만 담는다.
