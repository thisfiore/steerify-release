#!/usr/bin/env node
// Extra demo content for the landing clips, added to a staged copy of the Tiny Todo board (never the frozen demo):
//   node scripts/clips/demo-extra.mjs <board folder> deck     a decision deck "Nonna's own list": one page with two
//                                                             real Tiny Todo variants, two pages with logic schemes.
// The option pictures are the real demo app (demo/tiny-todo) rendered in headless Chrome with a "Nonna" list.
// The deck is added through the app's own MCP (ask_deck), so it is checked like any deck Claude makes.
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname), '../..');
const [board, ...what] = process.argv.slice(2);
if (!board || !fs.existsSync(path.join(board, 'board.json'))) { console.error('usage: demo-extra.mjs <board folder> deck'); process.exit(1); }
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

// The demo app with a fourth list (Nonna) and a week of todos, rendered to a picture.
function appShot(out, { search = '', extra = [] }) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'tt-'));
  for (const f of ['index.html', 'style.css']) fs.copyFileSync(path.join(ROOT, 'demo/tiny-todo', f), path.join(dir, f));
  const js = fs.readFileSync(path.join(ROOT, 'demo/tiny-todo/app.js'), 'utf8')
    .replace("work: ['Work', '#6b7fd7'] };", "work: ['Work', '#6b7fd7'], nonna: ['Nonna', '#c2528b'] };");
  fs.writeFileSync(path.join(dir, 'app.js'), js);
  const d = (n) => { const x = new Date(); x.setDate(x.getDate() + n); return x.toISOString().slice(0, 10); };
  const todos = [
    { text: 'Book the dentist', done: false, due: d(-1), list: 'home' },
    { text: 'Water the basil', done: false, due: d(0), list: 'home' },
    { text: 'Pick up her pills at the pharmacy', done: false, due: d(0), list: 'nonna' },
    { text: 'Call nonna back (she called 3 times)', done: false, due: d(1), list: 'nonna' },
    { text: 'Fix the bike light', done: false, due: d(3), list: 'errands' },
    { text: 'Print the photos of the kids', done: false, due: d(4), list: 'nonna' },
    { text: 'Send the invoice to Ada', done: true, due: null, list: 'work' },
    ...extra,
  ];
  const html = fs.readFileSync(path.join(dir, 'index.html'), 'utf8')
    .replace('<script src="app.js">', `<script>localStorage.setItem('tiny-todo', ${JSON.stringify(JSON.stringify(todos))})</script><script src="app.js">`);
  fs.writeFileSync(path.join(dir, 'index.html'), html);
  execFileSync(CHROME, ['--headless=new', '--disable-gpu', '--hide-scrollbars', '--force-device-scale-factor=2', '--window-size=1060,740',
    `--user-data-dir=${path.join(dir, 'chrome')}`, '--allow-file-access-from-files', `--screenshot=${out}`, `file://${dir}/index.html${search}`], { stdio: 'ignore' });
  fs.rmSync(dir, { recursive: true, force: true });
}

// One MCP call through the built app (as scripts/deck-test.sh does).
function mcp(name, args) {
  const app = fs.readdirSync(path.join(ROOT, 'build')).find((f) => /^Steerify.*\.app$/.test(f) && f.includes('Dev')) || 'Steerify.app';
  const exe = fs.readdirSync(path.join(ROOT, 'build', app, 'Contents/MacOS'))[0];
  const req = JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: args } }) + '\n';
  const out = execFileSync(path.join(ROOT, 'build', app, 'Contents/MacOS', exe), ['--mcp'], { input: req, env: { ...process.env, STEERIFY_BOARD: board, STEERIFY_ITEM: 'request:demo-nonna' } }).toString();
  const r = JSON.parse(out.trim().split('\n').find((l) => l.includes('"id":1'))).result;
  if (r.isError) throw new Error(r.content[0].text);
  return r.content[0].text;
}

if (what.includes('deck')) {
  const img = path.join(board, 'img/choices'); fs.mkdirSync(img, { recursive: true });
  appShot(path.join(img, 'nonna-list-A.png'), { search: '?list=nonna' });
  appShot(path.join(img, 'nonna-list-B.png'), { search: '?layout=chips' });
  const o = (id, label, extra) => ({ id, label, ...extra });
  const deck = {
    id: 'nonna', title: "Nonna's own list",
    why: 'From your request "Nonna needs her own list". Three things to decide, one deck: pick each page, then Send.',
    pages: [
      { topic: 'The list', title: "Where do Nonna's todos go?", why: 'She calls about the same five things every week.', options: [
        o('A', 'Her own list', { rec: true, shot: 'img/choices/nonna-list-A.png', pros: ['One tap shows only hers'], cons: ['One more list'] }),
        o('B', 'Mixed in, with a dot', { shot: 'img/choices/nonna-list-B.png', pros: ['Nothing new to learn'], cons: ['Hers get lost'] }),
      ] },
      { topic: 'Sharing', title: 'How does Nonna see her list?', why: 'She has a phone with WhatsApp, no app store password.', options: [
        o('A', 'A link on WhatsApp', { rec: true, pros: ['Nothing to install', 'Works on her phone'], cons: ['Anyone with the link sees it'],
          scheme: { nodes: [{ id: 'g', label: 'Giulia shares', who: 'you' }, { id: 'l', label: 'Private link', sub: 'read-only page', who: 'server' }, { id: 'n', label: 'Nonna opens it', sub: 'on WhatsApp', who: 'phone' }],
            edges: [['g', 'l', 'creates'], ['l', 'n', 'sent by message']], key: 'l', note: 'She taps a link; the page always shows the current list.' } }),
        o('B', 'She installs Tiny Todo', { pros: ['She can add todos too'], cons: ['Needs an account', 'Someone sets it up'],
          scheme: { nodes: [{ id: 'n', label: 'Nonna installs', sub: 'App Store', who: 'phone' }, { id: 'a', label: 'Her account', who: 'server' }, { id: 'g', label: 'Giulia invites her', who: 'you' }, { id: 'l', label: 'Shared list', who: 'board' }],
            edges: [['g', 'a', 'invite'], ['n', 'a', 'signs in'], ['a', 'l', 'opens']], key: 'n', note: 'A real account: more power, more setup on her phone.' } }),
      ] },
      { topic: 'Sharing', title: 'Who hears when she ticks one off?', why: 'Giulia wants to know the pills were picked up.', options: [
        o('A', 'Giulia gets a ping', { rec: true, pros: ['Peace of mind'], cons: ['One more notification'],
          scheme: { nodes: [{ id: 'n', label: 'Nonna ticks', sub: 'pills picked up', who: 'phone' }, { id: 's', label: 'Tiny Todo', who: 'server' }, { id: 'g', label: "Giulia's phone", sub: 'ping', who: 'you' }],
            edges: [['n', 's', 'done'], ['s', 'g', 'notifies']], key: 's' } }),
        o('B', 'Nobody, it just updates', { pros: ['Quiet'], cons: ['Giulia must look'],
          scheme: { nodes: [{ id: 'n', label: 'Nonna ticks', who: 'phone' }, { id: 's', label: 'Tiny Todo', who: 'server' }, { id: 'l', label: 'List updated', who: 'board' }],
            edges: [['n', 's', 'done'], ['s', 'l']], key: 'l' } }),
      ] },
    ],
  };
  console.log(mcp('ask_deck', { deck }).split('\n')[0]);
}
