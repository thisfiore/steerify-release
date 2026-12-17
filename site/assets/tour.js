// The tour (#real): <div data-tour> with <li class="ts" data-step> steps and a sticky stage of <img data-for>.
// The step nearest the middle of the screen lights up and its picture shows; the bar says how far along you are.
// Phones: the stage is hidden by CSS and each step shows its own picture inline.
(function () {
  document.querySelectorAll('[data-tour]').forEach((tour) => {
    const steps = [...tour.querySelectorAll('.ts')];
    // looked up each time: clips.js swaps the pictures for videos once the page has loaded
    const media = () => [...tour.querySelectorAll('.tour-win img, .tour-win video')];
    const bar = tour.querySelector('.tour-bar i');
    let cur = -1;
    const show = (i) => {
      if (i === cur || i < 0) return;
      cur = i;
      steps.forEach((s, j) => s.classList.toggle('on', j === i));
      media().forEach((im) => { im.classList.toggle('on', im.dataset.for === steps[i].dataset.step); if (im.tagName === 'VIDEO' && window.SteerClips) { if (im.classList.contains('on')) im.currentTime = 0; window.SteerClips.sync(im); } });
      if (bar) bar.style.width = ((i + 1) / steps.length) * 100 + '%';
    };
    // The first picture loads with the section; the others as soon as the tour is near.
    if ('IntersectionObserver' in window) {
      new IntersectionObserver((es, o) => {
        if (es.some((e) => e.isIntersecting)) { media().forEach((im) => { if (im.tagName === 'IMG') im.loading = 'eager'; }); o.disconnect(); }
      }, { rootMargin: '600px 0px' }).observe(tour);
    }
    let ticking = false;
    const pick = () => {
      ticking = false;
      const mid = window.innerHeight * 0.45;
      let best = 0, dist = Infinity;
      steps.forEach((s, j) => {
        const r = s.getBoundingClientRect();
        const d = r.top <= mid && r.bottom >= mid ? 0 : Math.min(Math.abs(r.top - mid), Math.abs(r.bottom - mid));
        if (d < dist) { dist = d; best = j; }
      });
      show(best);
    };
    window.addEventListener('scroll', () => { if (!ticking) { ticking = true; requestAnimationFrame(pick); } }, { passive: true });
    window.addEventListener('resize', pick);
    steps.forEach((s, j) => s.addEventListener('click', () => show(j)));
    pick();
  });
})();
