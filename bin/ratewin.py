#!/usr/bin/env python3
"""ratewin.py — a short memory of "this host asked us to come back later".

Why a separate store
--------------------
`route-cache.json` records what a lane saw and is deliberately never read to
decide where to go next (DEFECT-004: a site that challenged once still has
static files, public APIs and other edges that work). This file is different in
kind, not in spirit: it is not a routing decision either, it is pacing. A site
that answered "too many requests" a second ago will answer the same way to the
next command in the same window, and the measured behaviour on
news.ycombinator.com (2026-11-29) was three throttles in a row on a cold start.
So a throttle records *when* the same host is worth asking again, and the next
read waits out the small remainder instead of spending a request it knows the
answer to — bounded, reported (`rate_cooldown=`), and cleared the moment a
request for that host succeeds.

Nothing here ever makes a lane skip a site, and nothing here is used by
chain.sh's next= decision.

  ratewin.py note <url> --ms N [--why S] [--retry-after-ms N]
  ratewin.py check <url>       -> wait_ms=<n> host=<h> hits=<n> why="..." (wait_ms=0 when clear)
  ratewin.py ok <url> [--observed N]   -> the host answered: window over; N = how long it needed
  ratewin.py suggest <url>     -> window_ms=<n> src=observed|default obs_ms=<n>
  ratewin.py forget <url>
  ratewin.py all               -> JSON (diagnostics)
  ratewin.py prune

Per-host observed window (2026-11-29)
-------------------------------------
The window a throttle leaves was the site's own `Retry-After` when it sent one,
and a single global default (15s) when it did not. The default is now learned per
host: a successful call that followed a throttle records how long the host
actually needed (`ok --observed <ms>`, an EWMA of the last few), and the next
throttle from that host without a header uses that value (x1.3, bounded) instead
of the global default. It is still pacing only — never a routing decision — and
a header always wins over the learned value.

Observations live under "_obs" in the same file, survive a cleared window (a host
that throttled today will throttle again next week), and expire after
PU_RATE_OBS_MAXAGE (default 7 days).

Env: PU_RATE_WINDOW_FILE (default <tree>/.state/rate-window.json),
     PU_RATE_WINDOW_MS (default window length 15000),
     PU_RATE_WINDOW_MAXAGE (default 300s; anything older is dropped).
"""
import json
import os
import sys
import time
from urllib.parse import urlparse

try:
    import fcntl
except ImportError:                       # non-POSIX: degrade to no locking
    fcntl = None

TREE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STORE = os.environ.get("PU_RATE_WINDOW_FILE") or os.path.join(TREE, ".state", "rate-window.json")
LOCK = STORE + ".lock"


def _num(name, default):
    try:
        v = int(str(os.environ.get(name, default)).strip())
        return v if v >= 0 else default
    except Exception:
        return default


WINDOW_MS = _num("PU_RATE_WINDOW_MS", 15000)
MAXAGE = _num("PU_RATE_WINDOW_MAXAGE", 300)
OBS_MAXAGE = _num("PU_RATE_OBS_MAXAGE", 7 * 24 * 3600)
OBS_KEY = "_obs"          # reserved: never a host name (hosts cannot start with _)


def host_of(s):
    if "://" in s:
        return (urlparse(s).hostname or s).lower()
    return s.lower().strip("/")


def path_of(s):
    if "://" in s:
        u = urlparse(s)
        return (u.path or "/")[:120]
    return "/"


def load():
    try:
        with open(STORE) as f:
            d = json.load(f)
        if isinstance(d, dict):
            return d
        raise ValueError("not an object")
    except FileNotFoundError:
        return {}
    except Exception:
        try:
            os.replace(STORE, STORE + ".corrupt")
        except OSError:
            pass
        return {}


def save(data):
    d = os.path.dirname(STORE)
    if d:
        os.makedirs(d, exist_ok=True)
        try:
            os.chmod(d, 0o700)
        except OSError:
            pass
    tmp = "%s.%d.tmp" % (STORE, os.getpid())
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, ensure_ascii=False, indent=1)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, STORE)


def prune(data, now=None):
    now = now if now is not None else time.time()
    out = {}
    for k, v in data.items():
        if not isinstance(v, dict):
            continue
        if k == OBS_KEY:
            # Observations are the learned window per host: keep them while they
            # are fresh, independent of any current window.
            keep = {h: o for h, o in v.items()
                    if isinstance(o, dict) and now - float(o.get("ts", 0)) <= OBS_MAXAGE}
            if keep:
                out[k] = keep
            continue
        if now - float(v.get("ts", 0)) > MAXAGE and float(v.get("until", 0)) / 1000.0 < now:
            continue
        out[k] = v
    return out


def observed_ms(data, host):
    """The window this host needed last time it was throttled (0 when unknown)."""
    o = (data.get(OBS_KEY) or {}).get(host) or {}
    try:
        return max(0, int(o.get("ms") or 0))
    except Exception:
        return 0


def learn(data, host, ms, now):
    """Record how long a throttled host needed before it answered again.

    EWMA on purpose: one slow recovery (a cold start) should not pin the window
    for every later call, and one fast one should not erase what the host has
    been doing."""
    try:
        ms = int(ms)
    except Exception:
        return
    if ms <= 0:
        return
    obs = data.get(OBS_KEY) or {}
    prev = obs.get(host) or {}
    try:
        old = int(prev.get("ms") or 0)
        n = int(prev.get("n") or 0)
    except Exception:
        old, n = 0, 0
    new = ms if not old else int(round(old * 0.6 + ms * 0.4))
    obs[host] = {"ms": max(1000, new), "n": n + 1, "ts": now}
    data[OBS_KEY] = obs


class _Lock:
    def __enter__(self):
        self.fh = None
        if fcntl is None:
            return self
        try:
            os.makedirs(os.path.dirname(STORE) or ".", exist_ok=True)
            self.fh = open(LOCK, "a+")
            fcntl.flock(self.fh.fileno(), fcntl.LOCK_EX)
        except OSError:
            self.fh = None
        return self

    def __exit__(self, *exc):
        if self.fh:
            try:
                fcntl.flock(self.fh.fileno(), fcntl.LOCK_UN)
            finally:
                self.fh.close()
        return False


def parse_args(argv):
    """note <url> --ms N --why S --retry-after-ms N  (flags in any order)."""
    cmd = argv[1] if len(argv) > 1 else ""
    url = ""
    opts = {}
    i = 2
    while i < len(argv):
        a = argv[i]
        if a.startswith("--"):
            k = a[2:]
            v = argv[i + 1] if i + 1 < len(argv) else ""
            opts[k] = v
            i += 2
        else:
            if not url:
                url = a
            i += 1
    return cmd, url, opts


def main():
    cmd, url, opts = parse_args(sys.argv)
    if not cmd:
        print("usage: ratewin.py note|check|ok|forget|all|prune ...", file=sys.stderr)
        return 2
    if cmd == "all":
        print(json.dumps(prune(load()), ensure_ascii=False, indent=1))
        return 0
    if cmd == "prune":
        with _Lock():
            save(prune(load()))
        return 0
    if not url:
        print("wait_ms=0 host=- hits=0 why=\"\"")
        return 0
    host = host_of(url)
    now = time.time()
    now_ms = int(now * 1000)
    if cmd == "check":
        ent = prune(load()).get(host) or {}
        until = int(ent.get("until") or 0)
        wait = max(0, until - now_ms)
        why = str(ent.get("why") or "").replace('"', "'")[:80]
        hits = int(ent.get("hits") or 0)
        winsrc = "header" if int(ent.get("retry_after_ms") or 0) > 0 else ("observed" if ent.get("learned") else "default")
        print('wait_ms=%d host=%s hits=%d why="%s" window_src=%s obs_ms=%d'
              % (wait, host, hits, why, winsrc, observed_ms(prune(load()), host)))
        return 0
    if cmd == "ok":
        try:
            obs = int(str(opts.get("observed", "0")).strip() or 0)
        except Exception:
            obs = 0
        with _Lock():
            data = prune(load())
            changed = False
            if host in data:
                data.pop(host, None)
                changed = True
            if obs > 0:
                learn(data, host, obs, now)
                changed = True
            if changed:
                save(data)
        return 0
    if cmd == "suggest":
        data = prune(load())
        obs = observed_ms(data, host)
        if obs > 0:
            # A little slack over what the host needed last time: coming back at
            # exactly that moment is the edge of the window, not inside it.
            win = max(2000, min(int(obs * 1.3), MAXAGE * 1000))
            print("window_ms=%d src=observed obs_ms=%d host=%s" % (win, obs, host))
        else:
            print("window_ms=%d src=default obs_ms=0 host=%s" % (WINDOW_MS, host))
        return 0
    if cmd == "forget":
        with _Lock():
            data = prune(load())
            data.pop(host, None)
            save(data)
        print("forgot %s" % host)
        return 0
    if cmd == "note":
        try:
            ms = int(str(opts.get("ms", WINDOW_MS)).strip())
        except Exception:
            ms = WINDOW_MS
        ms = max(1000, min(ms, MAXAGE * 1000))
        try:
            ra = int(str(opts.get("retry-after-ms", "0")).strip() or 0)
        except Exception:
            ra = 0
        with _Lock():
            data = prune(load())
            ent = data.get(host) or {}
            ent.update({
                "learned": 1 if str(opts.get("src", "")) == "observed" else 0,
                "until": now_ms + ms,
                "ms": ms,
                "path": path_of(url),
                "why": str(opts.get("why", ""))[:120],
                "retry_after_ms": ra,
                "hits": int(ent.get("hits") or 0) + 1,
                "ts": now,
            })
            data[host] = ent
            save(data)
        print("noted %s until=%dms (%dms window)" % (host, ms, ms))
        return 0
    print("unknown command: %s" % cmd, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
