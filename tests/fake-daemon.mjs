#!/usr/bin/env node
// fake-daemon.mjs — a stand-in for cdp-daemon that answers the client protocol without
// a browser (P-09 tests).
//
//   node tests/fake-daemon.mjs --sock /tmp/x/cdp-daemon.sock --mode ok|drop|partial
//
// It is not a CDP server: it speaks the one line of the daemon's own protocol the client
// uses ({type:"run",script} -> {type:"out"|"err"|"done"}). That is enough to prove how the
// CLIENT reports a lost answer, which is what the resend policy keys on.
//
//   ok       answer out + done(0)
//   drop     read the request, then destroy the socket without a done  (the answer was lost)
//   partial  answer one out line, then destroy the socket              (same, mid-answer)
//
// Every accepted connection is appended to <sock-dir>/connections.log, so a test can prove
// that a mutating command was NOT re-sent (one line, not two).
import { createServer } from 'node:net';
import { appendFileSync, rmSync, writeFileSync } from 'node:fs';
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
    send({ type: 'out', text: 'fake-daemon ran the script\n' });
    send({ type: 'done', code: 0 });
    sock.end();
  });
  sock.on('error', () => {});
});
server.listen(SOCK, () => process.stdout.write('fake-daemon ' + SOCK + ' mode=' + MODE + '\n'));
process.on('SIGTERM', () => process.exit(0));
process.on('SIGINT', () => process.exit(0));
