#!/usr/bin/env node
// Landing clips: renders scripts/clips/clips.json into silent looping mp4s (site/assets/clips/<name>.mp4) and writes
// each clip's first frame as its poster (site/assets/shots/crops/<name>.jpg) so the still and the clip match.
// Real app screenshots only (run scripts/demo-shots.sh first); the stage (scripts/clips/stage.html) adds the camera,
// the cursor and the crossfades. Needs Chrome, ffmpeg and ImageMagick.
//   node scripts/landing-clips.mjs [name…]        (default: every clip)
import { spawn, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

if (typeof WebSocket === 'undefined') {   // Node 20: WebSocket is behind a flag
  const r = spawn(process.execPath, ['--experimental-websocket', '--no-warnings', ...process.argv.slice(1)], { stdio: 'inherit' });
  r.on('exit', (c) => process.exit(c ?? 1));
} else await main();

async function main() {
  const ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..');
  const SPEC = JSON.parse(fs.readFileSync(path.join(ROOT, 'scripts/clips/clips.json'), 'utf8'));
  const SHOTS = path.join(ROOT, 'site/assets/shots/demo');
  const OUT = path.join(ROOT, 'site/assets/clips'), CROPS = path.join(ROOT, 'site/assets/shots/crops');
  const TMP = fs.mkdtempSync(path.join(os.tmpdir(), 'clips-'));
  fs.mkdirSync(OUT, { recursive: true });
  const only = process.argv.slice(2);
  const [W, H] = SPEC.size, FPS = SPEC.fps;

  // @board-sessions: the board + the session column side by side, without the (covered) terminal between them
  const special = {
    'board-sessions': () => {
      const src = path.join(SHOTS, 'sessions.png'), out = path.join(TMP, 'board-sessions.png');
      const w = 3000, h = 1956, hh = Math.round(h * 0.66), l = Math.round(w * 0.553), r0 = Math.round(w * 0.874);
      execFileSync('magick', ['(', src, '-crop', `${l}x${hh}+0+0`, '+repage', ')', '(', src, '-crop', `${w - r0}x${hh}+${r0}+0`, '+repage', ')', '+append', out]);
      return out;
    },
  };
  // A recording from scripts/landing-record.sh: build/clips/<name>/f*.jpg, each frame's moment from frames.txt.
  const recFrames = (name) => {
    const dir = path.join(ROOT, 'build/clips', name), list = fs.readFileSync(path.join(dir, 'frames.txt'), 'utf8').split('\n');
    const out = []; let t = 0;
    for (let i = 0; i < list.length; i++) {
      const f = list[i].match(/^file '(.+)'$/); if (!f) continue;
      const d = (list[i + 1] || '').match(/^duration ([\d.]+)/);
      if (!out.some((x) => x.src.endsWith('/' + f[1]))) out.push({ src: 'file://' + path.join(dir, f[1]), t });
      if (d) t += +d[1];
    }
    return out;
  };
  // @first:<recording> = that recording's first frame (a still to loop back into)
  const img = (n) => n.startsWith('@first:') ? path.join(ROOT, 'build/clips', n.slice(7), 'f0000.jpg')
    : n.startsWith('@') ? special[n.slice(1)]() : path.join(SHOTS, n + '.png');

  const port = 9400 + Math.floor(Math.random() * 400);
  const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', `--remote-debugging-port=${port}`,
    '--hide-scrollbars', '--allow-file-access-from-files', `--user-data-dir=${path.join(TMP, 'chrome')}`, `--window-size=${W},${H}`, 'about:blank'], { stdio: 'ignore' });
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  try {
    for (const [name, shots] of Object.entries(SPEC.clips)) {
      if (only.length && !only.includes(name)) continue;
      const clip = { size: [W, H], shots: shots.map((s) => s.rec ? { ...s, frames: recFrames(s.rec) } : { ...s, img: 'file://' + img(s.img) }) };
      // a fresh tab per clip
      let tab; for (let i = 0; i < 50 && !tab; i++) { try { tab = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json(); } catch { await sleep(200); } }
      const ws = new WebSocket(tab.webSocketDebuggerUrl); await new Promise((r) => ws.addEventListener('open', r));
      let id = 0; const pend = {};
      ws.addEventListener('message', (e) => { const m = JSON.parse(e.data); if (m.id && pend[m.id]) { pend[m.id](m); delete pend[m.id]; } });
      const send = (method, params = {}) => new Promise((r) => { const i = ++id; pend[i] = r; ws.send(JSON.stringify({ id: i, method, params })); });
      const ev = async (expr) => { const m = await send('Runtime.evaluate', { expression: expr, awaitPromise: true, returnByValue: true }); if (m.result?.exceptionDetails) throw new Error(JSON.stringify(m.result.exceptionDetails)); return m.result?.result?.value; };
      await send('Emulation.setDeviceMetricsOverride', { width: W, height: H, deviceScaleFactor: 1, mobile: false });
      await send('Page.enable');
      await send('Page.navigate', { url: 'file://' + path.join(ROOT, 'scripts/clips/stage.html') });
      for (let i = 0; i < 50 && !(await ev('typeof window.setup')).startsWith('f'); i++) await sleep(100);
      const total = await ev(`setup(${JSON.stringify(clip)})`);
      const n = Math.round(total * FPS), dir = path.join(TMP, name); fs.mkdirSync(dir);
      for (let f = 0; f < n; f++) {
        await ev(`frame(${f / FPS})`);
        const s = await send('Page.captureScreenshot', { format: 'png', clip: { x: 0, y: 0, width: W, height: H, scale: 1 } });
        fs.writeFileSync(path.join(dir, `f${String(f).padStart(4, '0')}.png`), Buffer.from(s.result.data, 'base64'));
      }
      ws.close();
      const mp4 = path.join(OUT, name + '.mp4');
      execFileSync('ffmpeg', ['-y', '-loglevel', 'error', '-framerate', String(FPS), '-i', path.join(dir, 'f%04d.png'),
        '-c:v', 'libx264', '-preset', 'slow', '-crf', '32', '-tune', 'animation', '-pix_fmt', 'yuv420p', '-profile:v', 'high', '-movflags', '+faststart', '-an', mp4]);
      // the poster is the clip's first frame
      execFileSync('magick', [path.join(dir, 'f0000.png'), '-strip', '-quality', '80', path.join(CROPS, name + '.jpg')]);
      console.log(`${name.padEnd(11)} ${total.toFixed(1)} s · ${n} frames · ${Math.round(fs.statSync(mp4).size / 1024)} KB`);
    }
  } finally { chrome.kill(); fs.rmSync(TMP, { recursive: true, force: true }); }
}
