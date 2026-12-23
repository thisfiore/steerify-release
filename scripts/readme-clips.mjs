#!/usr/bin/env node
// Moving pictures of the real app for the README (docs/img/), made from the landing itself:
//   loop.gif      the hero loop (request → choose → build → refine → test → ship, on three projects), filmed in headless Chrome
//   sessions.gif  the recorded sessions grid (site/assets/clips/tour-build.mp4)
//   node scripts/readme-clips.mjs [site url]     (default http://127.0.0.1:18780: python3 -m http.server 18780 -d site)
// Needs Chrome and ffmpeg. Nothing opens on screen.
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
if (typeof WebSocket === 'undefined') {   // Node 20
  const c = spawn(process.execPath, ['--experimental-websocket', ...process.argv.slice(1)], { stdio: 'inherit' });
  process.exit(await new Promise((r) => c.on('exit', r)));
}
const root = fileURLToPath(new URL('..', import.meta.url)), out = root + 'docs/img/';
const base = (process.argv[2] || 'http://127.0.0.1:18780').replace(/\/$/, '');
const W = 960, FPS = 12, sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'steerify-readme-'));
fs.mkdirSync(out, { recursive: true });

function gif(input, name, filters, extra = []) {
  const r = spawnSync('ffmpeg', ['-y', '-loglevel', 'error', ...extra, '-i', input, '-vf',
    `${filters},split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle`, '-loop', '0', out + name]);
  if (r.status !== 0) throw new Error(String(r.stderr));
  console.log(`docs/img/${name}  ${(fs.statSync(out + name).size / 1e6).toFixed(1)} MB`);
}

// ---- the hero loop: one full round (7 phases ≈ 15.3 s), frames from Chrome's screencast, cropped to the loop
const port = 9500 + (process.pid % 400);
const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', '--hide-scrollbars', '--mute-audio',
  `--remote-debugging-port=${port}`, `--user-data-dir=${tmp}/chrome`, 'about:blank'], { stdio: 'ignore' });
try {
  let page; for (let i = 0; i < 50 && !page; i++) { await sleep(200); page = await fetch(`http://127.0.0.1:${port}/json`).then((r) => r.json()).then((l) => l.find((x) => x.type === 'page')).catch(() => null); }
  const ws = new WebSocket(page.webSocketDebuggerUrl); await new Promise((r) => { ws.onopen = r; });
  let id = 0; const wait = new Map(), frames = [];
  const send = (method, params = {}) => new Promise((r) => { wait.set(++id, r); ws.send(JSON.stringify({ id, method, params })); });
  ws.onmessage = (m) => {
    const d = JSON.parse(m.data);
    if (wait.has(d.id)) { wait.get(d.id)(d.result); wait.delete(d.id); }
    if (d.method === 'Page.screencastFrame') { frames.push({ t: d.params.metadata.timestamp, data: d.params.data }); send('Page.screencastFrameAck', { sessionId: d.params.sessionId }); }
  };
  await send('Page.enable');
  await send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 900, deviceScaleFactor: 2, mobile: false });
  await send('Page.navigate', { url: base + '/' }); await sleep(4000);
  const { result } = await send('Runtime.evaluate', { returnByValue: true, expression:
    `(()=>{const f=document.querySelector('[data-loop]');document.querySelectorAll('header,.nav,nav').forEach(e=>{if(getComputedStyle(e).position.match(/fixed|sticky/))e.style.display='none'});scrollTo({top:f.getBoundingClientRect().top+scrollY-80,behavior:'instant'});return 1})()` });
  await sleep(1200);
  const b = (await send('Runtime.evaluate', { returnByValue: true, expression:   // measured once the page stands still, in device pixels
    `(()=>{const b=document.querySelector('[data-loop]').getBoundingClientRect(),k=devicePixelRatio;return {x:(b.left-10)*k,y:(b.top-30)*k,w:(b.width+20)*k,h:(b.height+40)*k}})()` })).result.value;
  await send('Page.startScreencast', { format: 'png', everyNthFrame: 1, maxWidth: 2880, maxHeight: 1800 });
  await sleep(15600);
  await send('Page.stopScreencast');
  const list = [];
  frames.forEach((f, i) => { const p = `${tmp}/f${String(i).padStart(4, '0')}.png`; fs.writeFileSync(p, Buffer.from(f.data, 'base64')); list.push(`file '${p}'`, `duration ${((frames[i + 1]?.t ?? f.t + 0.1) - f.t).toFixed(3)}`); });
  fs.writeFileSync(`${tmp}/list.txt`, list.join('\n') + '\n');
  console.log(`loop: ${frames.length} frames, ${Math.round(b.w)}×${Math.round(b.h)}`);
  gif(`${tmp}/list.txt`, 'loop.gif', `fps=${FPS},crop=iw*${(b.w / 2880).toFixed(5)}:ih*${(b.h / 1800).toFixed(5)}:iw*${(b.x / 2880).toFixed(5)}:ih*${(b.y / 1800).toFixed(5)},scale=${W}:-1:flags=lanczos`, ['-f', 'concat', '-safe', '0']);
} finally { const gone = new Promise((r) => chrome.on('exit', r)); chrome.kill(); await gone; }

// ---- the sessions grid, as recorded for the landing
gif(root + 'site/assets/clips/tour-build.mp4', 'sessions.gif', `fps=${FPS},scale=${W}:-1:flags=lanczos`);
fs.rmSync(tmp, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
