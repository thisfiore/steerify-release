// The hero's steer loop: the real app walks one feature through Request → Choose → Build → Refine → Test → Ship
// (left), while the same loop runs on several projects at once (right). Every step you own is one click.
// Still (no animation) for reduced motion; pauses off screen and in a hidden tab.
(function () {
  const fig = document.querySelector('[data-loop]'); if (!fig) return;
  const P = { tt: ['Tiny Todo', '#ffb020'], ns: ['Nonna Says', '#f472b6'], ss: ['Steerify site', '#4ade80'] };
  const STEPS = ['request', 'choose', 'build', 'test', 'ship'];
  const TOKEN = { request: 'ASK', choose: 'PICK', build: 'CLAUDE', test: 'OK?', ship: 'SHIP' };
  const YOU = { request: 1, choose: 1, test: 1, ship: 1 };
  const $ = (s) => fig.querySelector(s);
  const shippedEl = $('[data-lp-shipped]'), sessEl = $('[data-lp-sessions]'), shipBox = shippedEl.parentElement;
  let shipped = +shippedEl.textContent;

  // ---- the board: one row per feature, five cells per row
  let rows = [];
  rows = [...fig.querySelectorAll('.lp-row')].map((el) => {
    const feats = el.dataset.f.split('|'), p = P[el.dataset.p];
    el.innerHTML = `<span class="lp-name"><i style="background:${p[1]}"></i><span></span><small>${p[0]}</small></span>` + STEPS.map(() => '<span class="lp-c"></span>').join('');
    const r = { el, feats, fi: 0, v: 1, step: +el.dataset.at || 0, mode: '', name: el.querySelector('.lp-name > span'), cells: [...el.querySelectorAll('.lp-c')], focus: el.classList.contains('focus') };
    paint(r); return r;
  });
  function label(r) { return r.feats[r.fi] + (r.v > 1 ? ' v' + r.v : ''); }
  function paint(r) {
    r.name.textContent = label(r);
    r.cells.forEach((c, i) => {
      c.className = 'lp-c' + (i < r.step ? ' done' : i === r.step ? ' now' + (r.mode ? ' ' + r.mode : STEPS[i] === 'build' ? ' cl' : '') : '');
      c.textContent = i < r.step ? '✓' : i === r.step ? (r.mode === 're' ? 'REFINE' : r.mode === 'sh' ? 'LIVE ✓' : TOKEN[STEPS[i]]) : '';
    });
    if (rows.length) sessEl.textContent = 4 + rows.reduce((n, x) => n + (x.step === 2 ? 3 : x.step === 3 ? 2 : 1), 0);
  }
  const clk = (r) => { const c = r.cells[r.step]; c.classList.remove('clk'); void c.offsetWidth; c.classList.add('clk'); };
  function ship(r) {
    r.mode = 'sh'; paint(r); shipped++; shippedEl.textContent = shipped;
    shipBox.classList.remove('pop'); void shipBox.offsetWidth; shipBox.classList.add('pop');
  }
  function again(r) {  // the next feature of that project (the focus row: the same feature, next version)
    if (r.focus) r.v++; else r.fi = (r.fi + 1) % r.feats.length;
    r.step = 0; r.mode = ''; paint(r);
  }

  const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
  if (still) return;

  // ---- time that stops while the loop is not visible
  let running = false, queue = [];
  const later = (ms, fn) => { const t = { at: performance.now() + ms, fn, left: ms }; queue.push(t); if (running) arm(t); return t; };
  function arm(t) { t.id = setTimeout(() => { queue = queue.filter((x) => x !== t); t.fn(); }, Math.max(0, t.at - performance.now())); }
  function pause() { if (!running) return; running = false; const now = performance.now(); queue.forEach((t) => { clearTimeout(t.id); t.left = t.at - now; }); }
  function resume() { if (running) return; running = true; const now = performance.now(); queue.forEach((t) => { t.at = now + t.left; arm(t); }); }

  // ---- background rows: each walks the loop at its own pace
  function tick(r) {
    const s = STEPS[r.step];
    if (r.mode === 'sh') { again(r); return later(700 + Math.random() * 600, () => tick(r)); }
    if (YOU[s]) clk(r);
    if (s === 'test' && !r.mode && Math.random() < 0.3) {          // iterate: refine, Claude again, test again
      r.mode = 're'; paint(r);
      return later(650, () => { r.step = 2; r.mode = 'cl'; paint(r); later(1300 + Math.random() * 900, () => { r.step = 3; r.mode = ''; paint(r); later(900 + Math.random() * 700, () => tick(r)); }); });
    }
    if (s === 'ship') { ship(r); return later(1100, () => tick(r)); }
    r.step++; r.mode = ''; paint(r);
    const wait = STEPS[r.step] === 'build' ? 1500 + Math.random() * 1300 : 700 + Math.random() * 900;
    later(wait, () => tick(r));
  }

  // ---- the window: one feature, every step on the real screen
  const view = $('.lp-view'), imgs = {}, cur = $('.lp-cur'), ring = $('.lp-ring'), stepEl = $('[data-lp-step]'), hintEl = $('[data-lp-hint]'), projEl = $('.lp-proj');
  view.querySelectorAll('img').forEach((im) => { imgs[im.dataset.s] = im; });
  const SEQ = [
    { s: 'request', o: [0.62, 0.957], z: 1.9, step: 'Request', hint: 'Say it in one sentence · Send', at: 0, click: 1 },
    { s: 'choose', o: [0.89, 0.21], z: 2.0, step: 'Choose', hint: 'Claude asks with pictures · 1 click', at: 1, click: 1 },
    { s: 'build', o: [0.668, 0.38], z: 1.45, step: 'Build', hint: 'Claude builds · sessions side by side', at: 2, cl: 1 },
    { s: 'test', o: [0.944, 0.29], z: 2.1, step: 'Refine', hint: 'Not quite? 1 click: To refine', at: 3, click: 1, refine: 1 },
    { s: 'build', o: [0.668, 0.38], z: 1.45, step: 'Iterate', hint: 'Claude fixes it from your note', at: 2, cl: 1 },
    { s: 'test', o: [0.842, 0.29], z: 2.1, step: 'Test', hint: 'Looks right · 1 click', at: 3, click: 1 },
    { s: 'ship', o: [0.348, 0.71], z: 1.8, step: 'Ship', hint: 'Ship · 1 click, it goes live', at: 4, click: 1, ship: 1 },
  ];
  const F = rows.find((r) => r.focus);
  let i = 0, shown = null;
  const pct = (v) => (v * 100).toFixed(2) + '%';
  function phase() {
    const k = SEQ[i], im = imgs[k.s];
    if (shown !== im) {
      if (shown) { const old = shown; old.classList.remove('on'); later(600, () => { if (old !== shown) old.style.transform = ''; }); }
      im.style.transition = 'none'; im.style.transformOrigin = pct(k.o[0]) + ' ' + pct(k.o[1]); im.style.transform = 'scale(1)';
      void im.offsetWidth; im.style.transition = ''; im.classList.add('on'); shown = im;
    } else im.style.transformOrigin = pct(k.o[0]) + ' ' + pct(k.o[1]);
    later(80, () => { im.style.transform = `scale(${k.z})`; });
    stepEl.textContent = k.step; stepEl.classList.toggle('cl', !!k.cl); hintEl.textContent = k.hint;
    projEl.lastChild.textContent = 'Tiny Todo · ' + label(F);
    F.step = k.at; F.mode = k.cl ? 'cl' : ''; paint(F);
    if (k.click) {   // the cursor comes from below-left and clicks the one button of this step
      const sx = Math.min(0.95, Math.max(0.05, k.o[0] - 0.16)), sy = Math.min(0.95, Math.max(0.05, k.o[1] + 0.2));
      cur.style.transition = 'none'; cur.style.left = pct(k.o[0] + (sx - k.o[0]) * k.z); cur.style.top = pct(k.o[1] + (sy - k.o[1]) * k.z);
      void cur.offsetWidth; cur.style.transition = ''; cur.classList.add('on');
      later(350, () => { cur.style.left = pct(k.o[0]); cur.style.top = pct(k.o[1]); });
      later(1250, () => {
        ring.style.left = pct(k.o[0]); ring.style.top = pct(k.o[1]); ring.classList.remove('go'); void ring.offsetWidth; ring.classList.add('go');
        clk(F); if (k.refine) { F.mode = 're'; paint(F); } if (k.ship) ship(F);
      });
      later(1800, () => cur.classList.remove('on'));
    } else cur.classList.remove('on');
    const dur = k.cl ? 1900 : 2300;
    later(dur, () => { if (k.ship) again(F); i = (i + 1) % SEQ.length; phase(); });
  }

  // ---- start once the screens are in; run only while on screen
  function start() {
    view.querySelectorAll('img[data-src]').forEach((im) => { im.src = im.dataset.src; im.removeAttribute('data-src'); });
    Promise.all(Object.values(imgs).map((im) => im.decode().catch(() => {}))).then(() => {
      i = 1; phase();
      rows.filter((r) => !r.focus).forEach((r, n) => later(400 + n * 350, () => tick(r)));
      let seen = false;
      const sync = () => (seen && !document.hidden ? resume() : pause());
      new IntersectionObserver((es) => { seen = es[0].isIntersecting; sync(); }, { threshold: 0.15 }).observe(fig);
      document.addEventListener('visibilitychange', sync);
    });
  }
  if (document.readyState === 'complete') start(); else addEventListener('load', start, { once: true });
})();
