#!/usr/bin/env node
// fake-daemon.mjs — a stand-in for cdp-daemon that answers the client protocol without
// a browser (P-09 tests).
//
//   node tests/fake-daemon.mjs --sock /tmp/x/cdp-daemon.sock --mode ok|drop|partial|err [--out <path>]
//
// It is not a CDP server: it speaks the one line of the daemon's own protocol the client
// uses ({type:"run",script} -> {type:"out"|"err"|"done"}). That is enough to prove how the
// CLIENT reports a lost answer, which is what the resend policy keys on.
//
//   ok       answer out + done(0)
//   drop     read the request, then destroy the socket without a done  (the answer was lost)
//   partial  answer one out line, then destroy the socket              (same, mid-answer)
//   err      answer one err line (--err-text) then done(1)             (a daemon-side refusal,
//            e.g. na9 17차's invalid_selector; tests/test-selname.sh reads the verdict run.sh
//            builds from it)
//
// Every accepted connection is appended to <sock-dir>/connections.log, so a test can prove
// that a mutating command was NOT re-sent (one line, not two).
import { createServer } from 'node:net';
import { appendFileSync, rmSync, writeFileSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';

const argv = process.argv.slice(2);
const opt = (n, d) => { const i = argv.indexOf(n); return i >= 0 ? argv[i + 1] : d; };
const SOCK = opt('--sock', '');
const MODE = opt('--mode', 'ok');
// --save-script <path>: keep the last script a caller sent. The daemon runs caller scripts
// as AsyncFunction code, so a generated script that does not PARSE fails at run time with
// a SyntaxError instead of doing anything — capturing it lets a test run `node --check` on
// exactly what run.sh generated, with no browser.
const SAVE = opt('--save-script', '');
// --err-text: what an `err` mode daemon says. The client writes it to stderr,
// which is where run.sh looks for the daemon's name for the failure.
const ERRTEXT = opt('--err-text', 'cdp-daemon: Error: fake-daemon refused\n');
// --out <path>: the body the answer carries, read fresh on every request. A test
// that needs a verdict line built from a particular body (a snapshot diff, a
// probe) swaps the file instead of the daemon.
const OUTFILE = opt('--out', '');
if (!SOCK) { console.error('fake-daemon: --sock <path> is required'); process.exit(2); }
const LOG = join(dirname(SOCK), 'connections.log');

try { rmSync(SOCK, { force: true }); } catch {}
const server = createServer((sock) => {
  appendFileSync(LOG, MODE + ' ' + Date.now() + '\n');
  let buf = '';
  sock.on('data', (chunk) => {
    buf += chunk;
    if (buf.indexOf('\n') < 0) return;
    let msg = null;
    try { msg = JSON.parse(buf.slice(0, buf.indexOf('\n'))); } catch {}
    const send = (o) => { try { sock.write(JSON.stringify(o) + '\n'); } catch {} };
    if (!msg || msg.type !== 'run') { send({ type: 'done', code: 0 }); sock.end(); return; }
    // A separate line for a REQUEST: cdp-client opens a probe connection before it sends
    // anything, so counting connections would over-count a normal run by one.
    appendFileSync(LOG, 'req ' + Date.now() + '\n');
    if (SAVE && typeof msg.script === 'string') { try { writeFileSync(SAVE, msg.script); } catch {} }
    if (MODE === 'drop') { sock.destroy(); return; }
    if (MODE === 'partial') { send({ type: 'out', text: 'partial-line\n' }); sock.destroy(); return; }
    if (MODE === 'err') { send({ type: 'err', text: ERRTEXT }); send({ type: 'done', code: 1 }); sock.end(); return; }
    let body = 'fake-daemon ran the script\n';
    if (OUTFILE) { try { body = readFileSync(OUTFILE, 'utf8'); } catch {} }
    send({ type: 'out', text: body });
    send({ type: 'done', code: 0 });
    sock.end();
  });
  sock.on('error', () => {});
});
server.listen(SOCK, () => process.stdout.write('fake-daemon ' + SOCK + ' mode=' + MODE + '\n'));
process.on('SIGTERM', () => process.exit(0));
process.on('SIGINT', () => process.exit(0));
