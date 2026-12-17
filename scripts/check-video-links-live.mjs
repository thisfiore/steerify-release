#!/usr/bin/env node
// The marketing film links in a real Chrome (headless): the player is on screen, centred, and plays the film asked for.
// check-video-links.mjs only simulates the player. Run: node scripts/check-video-links-live.mjs [base url]
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
if (typeof WebSocket === 'undefined') {   // Node 20
  const c = spawn(process.execPath, ['--experimental-websocket', ...process.argv.slice(1)], { stdio: 'inherit' });
  process.exit(await new Promise((r) => c.on('exit', r)));
}
const base = (process.argv[2] || 'http://127.0.0.1:18780').replace(/\/$/, ''), port = 9400 + (process.pid % 500);
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'steerify-films-')), sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', '--mute-audio', '--autoplay-policy=no-user-gesture-required',
  `--remote-debugging-port=${port}`, `--user-data-dir=${dir}`, 'about:blank'], { stdio: 'ignore' });
let bad = 0;
try {
  let page; for (let i = 0; i < 50 && !page; i++) { await sleep(200); page = await fetch(`http://127.0.0.1:${port}/json`).then((r) => r.json()).then((l) => l.find((x) => x.type === 'page')).catch(() => null); }
  const ws = new WebSocket(page.webSocketDebuggerUrl); await new Promise((r) => { ws.onopen = r; });
  let id = 0; const wait = new Map(); ws.onmessage = (m) => { const d = JSON.parse(m.data); if (wait.has(d.id)) { wait.get(d.id)(d.result); wait.delete(d.id); } };
  const send = (method, params = {}) => new Promise((r) => { wait.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
  await send('Page.enable');
  for (const [w, h] of [[1440, 900], [390, 844]]) {
    await send('Emulation.setDeviceMetricsOverride', { width: w, height: h, deviceScaleFactor: 1, mobile: w < 800 });
    for (const [q, film] of [['?teaser', 'fast-cut'], ['#teaser', 'fast-cut'], ['?v=battle', 'battle'], ['?v=high-score', 'high-score']]) {
      await send('Page.navigate', { url: 'about:blank' }); await send('Page.navigate', { url: `${base}/${q}` }); await sleep(7000);
      const { result } = await send('Runtime.evaluate', { returnByValue: true, expression: `(()=>{const e=document.querySelector('[data-herovid]'),v=e.querySelector('video'),b=e.getBoundingClientRect();
        return {src:v.currentSrc.split('/').pop(),paused:v.paused,muted:v.muted,t:+v.currentTime.toFixed(1),off:Math.round(Math.abs(b.top+b.height/2-innerHeight/2))}})()` });
      const s = result.value, ok = s.src.replace(/(-v)?\.mp4$/, '') === film && !s.paused && !s.muted && s.t > 1 && s.off < 80;
      if (!ok) bad++; console.log(`${ok ? 'ok  ' : 'FAIL'} ${w}px ${q} ${JSON.stringify(s)}`);
    }
  }
} finally { const gone = new Promise((r) => chrome.on('exit', r)); chrome.kill(); await gone; fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); }
process.exit(bad ? 1 : 0);
