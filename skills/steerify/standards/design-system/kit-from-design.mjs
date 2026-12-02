#!/usr/bin/env node
// Design system standard: makes the board's kit from the project's design/ folder (the single source).
//   kit/tokens.css      from design.json (colours, aliases, radii, fonts, spacing)
//   kit/components.css  copied from design.json → css (e.g. design/components.css), when set
//   kit/gallery.html    the visual gallery: one screen per group (Colours, Type, Shape, Icons, components…, Screens)
//   kit/design-img/     the reference pictures
// Usage: node kit-from-design.mjs <design.json> <board>/kit [--check]   (--check: exit 1 when the kit is out of date)
// Never edit those kit files by hand: edit design/ and run this again.
import fs from 'node:fs'; import path from 'node:path';
const args = process.argv.slice(2), check = args.includes('--check');
const [src, kitDir] = args.filter(a => a !== '--check');
if (!src || !kitDir) { console.error('usage: kit-from-design.mjs <design.json> <kit dir> [--check]'); process.exit(2); }
const d = JSON.parse(fs.readFileSync(src, 'utf8'));
const designDir = path.dirname(path.resolve(src));
const repoDir = path.dirname(designDir);
const val = v => (v && typeof v === 'object' && 'value' in v) ? v.value : v;
const esc = s => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;');

// ---------- tokens.css ----------
const lines = [];
const group = (title, entries) => { if (entries.length) lines.push(`  /* ${title} */`, '  ' + entries.join(' ')); };
group('colours', Object.entries(d.colors || {}).map(([k, v]) => `--${k}:${val(v)};`));
group('aliases', Object.entries(d.aliases || {}).map(([k, v]) => `--${k}:var(--${v});`));
group('radii', Object.entries(d.radii || {}).map(([k, v]) => `--r-${k}:${val(v)}px;`));
for (const [k, v] of Object.entries(d.fonts || {})) lines.push(`  --${k}:${val(v)};`);
group('spacing', (d.spacing || []).map(n => `--s-${n}:${n}px;`));
const rel = path.relative(path.resolve(kitDir), path.resolve(src));
// Font files (fonts.<name>.file, relative to the repo) are copied to kit/fonts and declared, so prototypes use the real face.
const fontFiles = Object.values(d.fonts || {}).filter(v => v && v.file).map(v => ({ family: String(val(v)).split(',')[0].replace(/"/g, '').trim(), from: path.resolve(repoDir, v.file), to: path.join(kitDir, 'fonts', path.basename(v.file)) }));
const faces = fontFiles.map(f => `@font-face{font-family:"${f.family}";src:url("fonts/${path.basename(f.to)}")}\n`).join('');
const tokens = `/* ${d.name || 'Design system'} tokens: GENERATED from ${rel} by kit-from-design.mjs. Edit design.json, not this file. */\n${faces}:root{\n${lines.join('\n')}\n}\n`;

// ---------- components.css ----------
const cssSrc = d.css ? path.resolve(repoDir, d.css) : null;
const components = cssSrc && fs.existsSync(cssSrc) ? fs.readFileSync(cssSrc, 'utf8') : null;

// ---------- gallery.html ----------
const tile = (stage, name, extra = '', cls = '') =>
  `<div class="g-tile ${cls}"${extra}><div class="g-stage">${stage}</div><div class="g-name">${esc(name)}</div></div>`;
const isNew = c => c.status === 'new';
const sections = [];
const section = (id, label, body, cols = 4) => sections.push(
  `<section data-v="${id}" data-label="${esc(label)}"><div class="g-page"><div class="g-head">${esc(label)}</div><div class="g-grid" style="grid-template-columns:repeat(${cols},1fr)">${body}</div></div></section>`);

// Colours: swatch + name + hex
const colors = Object.entries(d.colors || {});
section('colours', 'Colours', colors.map(([k, v]) =>
  `<div class="g-sw" title="${esc(v.use)}"><i style="background:${val(v)}"></i><b>${esc(k)}</b><span>${esc(val(v))}</span></div>`).join(''), 6);

// Type: one specimen per font
section('type', 'Type', Object.entries(d.fonts || {}).map(([k, v]) =>
  tile(`<div style="font-family:var(--${k});text-align:center"><div style="font-size:46px;color:var(--cream);line-height:1">Aa</div><div style="font-size:${k === 'pixel' ? 12 : 13}px;color:var(--ink);margin-top:10px">${k === 'pixel' ? 'TO TEST · 12' : k === 'mono' ? 'git push · v0.5' : 'Steer the board'}</div></div>`, k, ` title="${esc(v.use)}"`)).join(''), 3);

// Shape: radii + spacing
const radii = Object.entries(d.radii || {}).map(([k, v]) =>
  tile(`<div style="width:110px;height:70px;background:var(--panel2);border:1px solid var(--line2);border-radius:${val(v)}px"></div>`, `${k} · ${val(v)}`, ` title="${esc(v.use)}"`));
const spacing = (d.spacing || []).length ? [tile(`<div class="row" style="align-items:flex-end;gap:10px">${d.spacing.map(n => `<div style="text-align:center"><div style="width:${n}px;height:${n}px;background:var(--amber)"></div></div>`).join('')}</div>`, 'spacing · ' + d.spacing.join(' '))] : [];
section('shape', 'Shape', [...radii, ...spacing].join(''), 4);

// Icons: pixel maps drawn as SVG
if (d.icons?.maps) {
  const ic = d.icons, n = ic.size || 9;
  const svg = (rows, color) => `<svg width="${n * 6}" height="${n * 6}" viewBox="0 0 ${n} ${n}" shape-rendering="crispEdges">${rows.flatMap((r, y) => [...r].map((ch, x) => ch === '#' ? `<rect x="${x}" y="${y}" width="1" height="1"/>` : '')).join('')}</svg>`
    .replace('<svg', `<svg fill="var(--${color})"`);
  section('icons', 'Icons', Object.entries(ic.maps).map(([k, rows]) => tile(svg(rows, ic.colors?.[k] || 'ink'), k, '', 'g-small')).join(''), 6);
}

// Components: by group, 8 per screen
const groups = {};
for (const c of d.components || []) if (c.demo) (groups[c.group || 'Components'] ||= []).push(c);
const order = Object.keys(groups);
let page = [], pageLabel = [];
const flush = () => { if (!page.length) return; const id = pageLabel[0].toLowerCase().replace(/[^a-z0-9]+/g, '-'); section(id, pageLabel.join(' · '), page.join(''), 4); page = []; pageLabel = []; };
for (const g of order) {
  const items = groups[g];
  if (page.length + items.length > 8) flush();
  pageLabel.push(g);
  for (const c of items) page.push(tile(c.demo, c.name + (isNew(c) ? '' : ''), ` title="${esc(c.use)}"`, isNew(c) ? 'g-new' : ''));
}
flush();

// UX patterns: logic scheme on top, do / don't side by side, the name; the rule shows on hover. 6 per screen.
const pats = d.patterns || [];
const flowHtml = f => (f || []).map(x => `<span class="p-st ${x.c ? 'p-' + esc(x.c) : ''}">${esc(x.t)}</span>`).join('<span class="p-ar">→</span>');
const patTile = x => `<div class="p-tile${isNew(x) ? ' g-new' : ''}" title="${esc(x.rule)}"><div class="p-flow">${flowHtml(x.flow)}</div><div class="p-pair"><div class="p-frame p-do">${x.do || ''}</div><div class="p-frame p-dont">${x.dont || ''}</div></div><div class="g-name">${esc(x.name)}</div></div>`;
for (let i = 0; i < pats.length; i += 6) {
  const chunk = pats.slice(i, i + 6), groupsHere = [...new Set(chunk.map(x => x.group || 'Patterns'))];
  const id = 'patterns-' + groupsHere[0].toLowerCase().replace(/[^a-z0-9]+/g, '-');
  sections.push(`<section data-v="${id}" data-label="UX patterns · ${esc(groupsHere.join(' · '))}"><div class="g-page"><div class="g-head">UX patterns · ${esc(groupsHere.join(' · '))}</div><div class="g-grid" style="grid-template-columns:repeat(3,1fr)">${chunk.map(patTile).join('')}</div></div></section>`);
}

// Screens: reference pictures
const pics = (d.pictures || []).map(p => typeof p === 'string' ? { img: p } : p).filter(p => fs.existsSync(path.resolve(repoDir, p.img)));
if (pics.length) section('screens', 'Screens', pics.map(p => `<div class="g-pic"><img src="design-img/${esc(path.basename(p.img))}"><div class="g-name">${esc(p.caption || '')}</div></div>`).join(''), Math.min(pics.length, 2));

const newCount = [...(d.components || []), ...(d.patterns || [])].filter(isNew).length;
const gallery = `<!doctype html><html><head><meta charset="utf-8"><title>${esc(d.name)} · design system</title>
<!-- GENERATED from ${esc(rel)} by kit-from-design.mjs. Edit design/, not this file. -->
<link rel="stylesheet" href="tokens.css"><link rel="stylesheet" href="components.css">
<style>
.g-page{position:absolute;inset:0;padding:34px 40px;display:flex;flex-direction:column;gap:22px}
.g-head{font:16px var(--pixel,var(--mono));letter-spacing:1px;text-transform:uppercase;color:var(--amber)}
.g-grid{display:grid;gap:14px;align-content:start}
.g-tile{background:var(--panel);border:1px solid var(--line);border-radius:var(--r-card);overflow:hidden;display:flex;flex-direction:column}
.g-stage{height:200px;display:flex;align-items:center;justify-content:center;gap:8px;padding:14px;background:var(--bg);border-bottom:1px solid var(--line);position:relative}
.g-small .g-stage{height:110px}
.g-name{font:12px var(--pixel,var(--mono));letter-spacing:.6px;text-transform:uppercase;color:var(--mute);padding:9px 12px}
.g-new{outline:2px dashed var(--amber);outline-offset:-2px}
.g-new .g-name::after{content:"NEW";margin-left:8px;color:var(--amber-ink);background:var(--amber);padding:1px 5px;border-radius:3px}
.g-sw{background:var(--panel);border:1px solid var(--line);border-radius:var(--r-card);overflow:hidden;display:flex;flex-direction:column;font-size:12px}
.g-sw i{height:84px;display:block;border-bottom:1px solid var(--line)} .g-sw b{padding:8px 10px 0;color:var(--ink)} .g-sw span{padding:0 10px 8px;color:var(--mute);font-family:var(--mono)}
.p-tile{background:var(--panel);border:1px solid var(--line);border-radius:var(--r-card);overflow:hidden;display:flex;flex-direction:column}
.p-flow{display:flex;align-items:center;justify-content:center;gap:5px;padding:9px;border-bottom:1px solid var(--line);flex-wrap:nowrap}
.p-st{border:1px solid var(--line2);border-radius:var(--r-btn);padding:3px 7px;font-size:10.5px;color:var(--ink);background:var(--bg);white-space:nowrap}
.p-amber{border-color:var(--amber);color:var(--amber)} .p-green{border-color:var(--green);color:var(--green)} .p-blue{border-color:var(--blue);color:var(--blue)}
.p-ar{color:var(--mute);font-size:12px}
.p-pair{display:flex;gap:8px;padding:9px}
.p-frame{flex:1;height:128px;background:var(--bg);border-radius:8px;position:relative;overflow:hidden}
.p-frame::before{position:absolute;left:7px;top:5px;font:12px var(--pixel,var(--mono));z-index:2}
.p-do{outline:2px solid rgba(74,222,128,.5);outline-offset:-2px} .p-do::before{content:"✓ DO";color:var(--green)}
.p-dont{outline:2px solid rgba(248,113,113,.5);outline-offset:-2px} .p-dont::before{content:"✕ DON'T";color:var(--red)}
.x-c{position:absolute;inset:0;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:8px;padding-top:14px}
.g-pic{background:var(--panel);border:1px solid var(--line);border-radius:var(--r-card);overflow:hidden} .g-pic img{width:100%;display:block}
</style></head>
<body data-w="1200" data-h="750" data-new="${newCount}">
${sections.join('\n')}
<script src="proto.js"></script>
</body></html>
`;

// ---------- write / check ----------
const outs = [['tokens.css', tokens], ['gallery.html', gallery]];
if (components) outs.push(['components.css', components]);
const read = f => { const p = path.join(kitDir, f); return fs.existsSync(p) ? fs.readFileSync(p, 'utf8') : ''; };
const stale = outs.filter(([f, s]) => read(f) !== s).map(([f]) => f);
const pictureFiles = [...pics.map(p => [path.resolve(repoDir, p.img), path.join(kitDir, 'design-img', path.basename(p.img))]), ...fontFiles.filter(f => fs.existsSync(f.from)).map(f => [f.from, f.to])];
const stalePics = pictureFiles.filter(([a, b]) => !fs.existsSync(b) || !fs.readFileSync(a).equals(fs.readFileSync(b))).map(([, b]) => path.basename(b));
if (check) {
  if (stale.length || stalePics.length) { console.log('kit out of date with ' + src + ': ' + [...stale, ...stalePics].join(', ')); process.exit(1); }
  console.log('kit up to date'); process.exit(0);
}
// Every token the old kit used must still exist, or prototypes break.
const before = read('tokens.css');
const used = new Set([...before.matchAll(/--([a-z0-9-]+):/g)].map(m => m[1]));
const made = new Set([...tokens.matchAll(/--([a-z0-9-]+):/g)].map(m => m[1]));
const lost = [...used].filter(n => !made.has(n));
if (lost.length) { console.log('MISSING from design.json (kit not written): ' + lost.join(', ')); process.exit(1); }
fs.mkdirSync(kitDir, { recursive: true });
for (const [f, s] of outs) if (read(f) !== s) fs.writeFileSync(path.join(kitDir, f), s);
for (const [a, b] of pictureFiles) { fs.mkdirSync(path.dirname(b), { recursive: true }); fs.copyFileSync(a, b); }
console.log(`${stale.length || stalePics.length ? 'wrote ' + [...stale, ...stalePics].join(', ') : 'unchanged'} · ${made.size} tokens · ${(d.components || []).length} components · ${pats.length} patterns${newCount ? ` (${newCount} NEW)` : ''} · ${sections.length} gallery screens`);
