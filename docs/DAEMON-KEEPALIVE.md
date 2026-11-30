# Keeping the daemon warm (health check + daily restart)

A warm daemon is what makes the second read of the hour as cheap as the first
(see README › "Start-up: what a cold read costs and why"). But a daemon is a
process: it can die on OOM, when a sandbox is recycled, or when a profile keeps a
`SingletonLock` from an earlier hard kill — and a stale `cdp-daemon.sock` left
behind makes every subsequent call end at `F-NET`. Something has to look at it
on a schedule. That is `examples/keepalive/daemon-keepalive.sh`.

## The policy

| when | what | why |
|---|---|---|
| every hour | a real socket round-trip (`{"type":"status"}`), then `run.sh warm` **if it did not answer** | a socket *file* proves nothing; only an answer does. This is the check that catches the stale-socket case. |
| every day at **00:00** local | `run.sh stop`, then `run.sh warm` | bounds uptime, so renderer threads and a wedged tab cannot accumulate; a stop also clears a `SingletonLock`/stale socket that a hard kill left behind. |
| on first adoption | `run.sh keep` (unless `--no-keep`) | `run.sh warm` arms the idle watchdog (auto-stop after 10 quiet minutes), which is the opposite of "always warm". `keep` is the tree's own switch for that. |

**00:00 is the default, not a product constant.** This repository ships the
public default at midnight; a deployment that shares a host with other nightly
jobs should move it (`--daily-at 04:10`, for example) and keep the interval at
one hour. The schedule is an operational decision — the script takes it as an
argument and writes it into the log line so the effective value is never a guess.

## Install

### cron (one-shot modes)

```cron
# every hour: is it answering? warm it if not
0 * * * * /opt/pickle-ultra-browser/examples/keepalive/daemon-keepalive.sh ensure  >>/opt/pickle-ultra-browser/.state/keepalive.cron.log 2>&1
# every day at 00:00: one deliberate restart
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
(`.state/keepalive.lock`, reclaimed when its owner is gone or older than two
hours), so an accidental second loop exits 75 instead of racing the first.

## The four verbs

```bash
K=/opt/pickle-ultra-browser/examples/keepalive/daemon-keepalive.sh

$K check      # answering?  exit 0 up / 3 down — starts nothing, changes nothing
$K ensure     # check, and warm it when it is down (idempotent; safe from cron)
$K restart    # stop + warm; also records today's daily restart
$K loop       # ensure every --interval, restart once a day at --daily-at
```

Options: `--tree <dir>`, `--state <dir>`, `--interval <sec>` (3600),
`--tick <sec>` (60 — how closely the daily restart follows `--daily-at`),
`--daily-at HH:MM` (00:00), `--log <file>` (`<state>/keepalive.log`),
`--no-keep` (leave the idle watchdog alone), `--dry-run`.

## What it writes

One line per decision, to stdout and to `<state>/keepalive.log` (mode 0600):

```
2026-11-30T00:00:02+0900 keepalive[restart] daily restart (--daily-at 00:00)
2026-11-30T00:00:02+0900 keepalive[restart] run.sh stop → exit=0
2026-11-30T00:00:04+0900 keepalive[restart] run.sh warm → exit=0
2026-11-30T00:00:04+0900 keepalive[restart] daemon=up after restart
2026-11-30T01:00:01+0900 keepalive[loop] daemon=up socket=/opt/pickle-ultra-browser/.state/cdp-daemon.sock
```

`.state/keepalive.last-restart` holds the date of the last daily restart, so a
restarting supervisor does not restart the daemon twice on the same day.

## What it does not do

- **`check` never starts anything.** If it is down it says down — that is the
  point of a check.
- No login, no credential, no profile deletion, no `config.env` edit. The only
  state it touches is `<state>/keepalive.*` and the `keep` flag.
- It does not talk to Chrome directly; every start/stop goes through
  `bin/run.sh warm|stop`, so the tree's own profile, lock and watchdog rules
  still apply.
- It does not retry in a tight loop: one `warm` per tick, then the next tick
  (one hour later, or 60 s in loop mode only if still down at the next check).

## Troubleshooting

| symptom | look at | likely fix |
|---|---|---|
| `daemon still down after warm` | `.state/cdp-daemon.log`, `bin/run.sh doctor` | missing Chromium or shared libs (`pickle-bootstrap.sh`), or a `SingletonLock` — `bin/run.sh stop` then `warm` |
| `daemon=down` although a process exists | `ls -l .state/cdp-daemon.sock` | stale socket: `bin/run.sh stop` clears it; the next `ensure` warms |
| restarts more often than once a day | `cat .state/keepalive.last-restart` | another supervisor is also restarting it — keep one owner |

## 한국어 요약

`examples/keepalive/daemon-keepalive.sh`는 ① 1시간마다 소켓에 실제로 물어(`{"type":"status"}`) 살아
있는지 확인하고, 죽어 있으면 `run.sh warm`으로 다시 띄우고, ② 하루 한 번 `00:00`(기본값, `--daily-at`로
변경)에 `stop`→`warm`으로 재시작합니다. 처음 한 번 `run.sh keep`을 걸어 유휴 자동 종료를 끕니다 —
안 그러면 10분 조용할 때 스스로 꺼집니다. `check`는 아무것도 켜지 않고 상태만 말하며(0=up, 3=down),
`ensure`는 cron에, `restart`는 매일 00:00에, `loop`는 systemd에 그대로 걸면 됩니다. 개인 경로나
자격증명은 쓰지 않고, 트리 밖에서는 `<state>/keepalive.*`만 만집니다.
