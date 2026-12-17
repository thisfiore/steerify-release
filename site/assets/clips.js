// Clips: <img data-clip="assets/clips/x.mp4"> becomes a silent looping video with the picture as its poster.
// It loads only near the screen and plays only while visible (in the tour: only the step on show).
// Reduced motion, Save-Data or a clip that fails to load → the still picture stays.
// Load before tour.js: the tour finds the videos in place of its pictures.
(function () {
  const still = matchMedia('(prefers-reduced-motion: reduce)').matches || (navigator.connection && navigator.connection.saveData);
  if (still || !('IntersectionObserver' in window)) return;
  const seen = new WeakMap();
  const want = (v) => seen.get(v) && (!v.closest('.tour-win') || v.classList.contains('on'));
  const sync = (v) => {
    if (want(v)) { if (v.paused) v.play().catch(() => {}); } else if (!v.paused) v.pause();
  };
  window.SteerClips = { sync };
  const io = new IntersectionObserver((es) => es.forEach((e) => { seen.set(e.target, e.isIntersecting); sync(e.target); }), { threshold: 0.35 });
  const near = new IntersectionObserver((es, o) => es.forEach((e) => {
    if (!e.isIntersecting) return;
    o.unobserve(e.target); e.target.preload = 'auto'; e.target.load();
  }), { rootMargin: '800px 0px' });
  // Clips start loading once the page itself has loaded: the stills come first.
  const go = () => document.querySelectorAll('img[data-clip]').forEach((img) => {
    const v = document.createElement('video');
    v.muted = true; v.loop = true; v.playsInline = true; v.preload = 'none';
    v.setAttribute('muted', ''); v.setAttribute('playsinline', '');
    v.poster = img.currentSrc || img.src;
    for (const a of ['class', 'width', 'height', 'data-for']) if (img.hasAttribute(a)) v.setAttribute(a, img.getAttribute(a));
    v.setAttribute('aria-label', img.alt || '');
    v.src = img.dataset.clip;
    v.addEventListener('error', () => { io.unobserve(v); v.replaceWith(img); }, { once: true });
    img.replaceWith(v);
    near.observe(v); io.observe(v);
  });
  if (document.readyState === 'complete') go(); else addEventListener('load', go, { once: true });
})();
