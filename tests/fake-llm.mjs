#!/usr/bin/env node
// fake-llm.mjs — an OpenAI-compatible endpoint for tests, on localhost only.
//
//   node tests/fake-llm.mjs --port-file F --replies FILE --count FILE
//
// Every POST /chat/completions answers 200 with the next line of --replies
// (a file of JSON strings, one per line, each the message content), and the
// last line repeats. --count is overwritten after each call with the number of
// calls so far, so a test can assert "the gate asked once" or "it re-planned".
// A reply line that starts with `http:` is served as that status instead
// (`http:429`), which is how the retry rule is exercised without a real server.
// It binds 127.0.0.1 and exits on SIGTERM/SIGINT; nothing is logged.
import { createServer } from 'node:http';
import { readFileSync, writeFileSync } from 'node:fs';

const argv = process.argv.slice(2);
const opt = (n, d) => { const i = argv.indexOf(n); return i >= 0 ? argv[i + 1] : d; };
const PORT_FILE = opt('--port-file', '');
const REPLIES = opt('--replies', '');
const COUNT_FILE = opt('--count', '');
const PORT = Number(opt('--port', 0));

let calls = 0;
const reply = () => {
  let lines = [];
  try { lines = readFileSync(REPLIES, 'utf8').split('\n').filter((l) => l !== ''); } catch { lines = ['{}']; }
  const line = lines[Math.min(calls - 1, lines.length - 1)] ?? '{}';
  return line;
};

const server = createServer((req, res) => {
  if (req.method === 'GET' && req.url === '/reset') {
    // A test case owns its own reply sequence: the reply index is the call
    // number, so without this one case would start in the middle of the next
    // case's file and the plan it asserted would never be the one sent.
    calls = 0;
    if (COUNT_FILE) { try { writeFileSync(COUNT_FILE, '0'); } catch { /* tmp */ } }
    res.writeHead(200); res.end('reset'); return;
  }
  if (req.method === 'GET') { res.writeHead(200); res.end('ok'); return; }
  if (req.method !== 'POST') { res.writeHead(405); res.end(); return; }
  let body = '';
  req.on('data', (b) => { body += b; });
  req.on('end', () => {
    calls += 1;
    if (COUNT_FILE) { try { writeFileSync(COUNT_FILE, String(calls)); } catch { /* tmp */ } }
    let parsed = null;
    try { parsed = JSON.parse(body); } catch { parsed = null; }
    if (!parsed || !Array.isArray(parsed.messages) || !parsed.model) {
      res.writeHead(400, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ error: { message: 'bad request' } }));
      return;
    }
    const line = reply();
    if (line.startsWith('http:')) {
      const status = Number(line.slice(5)) || 500;
      res.writeHead(status, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ error: { message: 'refused' } }));
      return;
    }
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({
      id: 'fake', object: 'chat.completion', model: parsed.model,
      choices: [{ index: 0, finish_reason: 'stop', message: { role: 'assistant', content: line } }],
      usage: { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 },
    }));
  });
});

server.listen(PORT, '127.0.0.1', () => {
  const a = server.address();
  if (PORT_FILE) {
    try { writeFileSync(PORT_FILE, String(a.port)); } catch { /* tmp */ }
  }
  process.stdout.write('listening ' + a.port + '\n');
});

for (const sig of ['SIGTERM', 'SIGINT']) process.on(sig, () => { server.close(() => process.exit(0)); });
