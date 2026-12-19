// zmine site: the scripts that are zmine's own. The shared ones are in zbiokit.js.
// Home: the hero's card turns, with the next entry on its back each time. The
// entry facing the reader is lit on the floor, with two others the query
// reads, and is the row under the picture.
(() => {
  const floor = document.querySelector("[data-floor]");
  const card = document.querySelector("[data-card]");
  if (!floor || !card || matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  const HALF_TURN = 3600; // ms from one entry to the next
  const tiles = [...floor.children];
  const turn = card.querySelector(".card__turn");
  const faces = [...card.querySelectorAll(".card__face")];
  const hit = (name) => document.querySelector(`[data-hit="${name}"]`);
  const row = { id: hit("id"), method: hit("method"), res: hit("res") };

  // Half turn n shows entry n; the side turned away already holds entry n + 1.
  let shown = -1;
  const show = (n) => {
    shown = n;
    const entry = faces[n % faces.length];
    const next = faces[(n + 1) % faces.length];
    for (const f of faces) {
      const side = f === entry ? n % 2 : f === next ? (n + 1) % 2 : -1;
      f.classList.toggle("is-front", side === 0);
      f.classList.toggle("is-back", side === 1);
    }
    const { id, method, res } = entry.dataset;
    row.id.textContent = id.toUpperCase();
    row.method.textContent = method;
    row.res.textContent = res;
    const lit = new Set(tiles.filter((t) => t.dataset.id === id));
    while (lit.size < 3) lit.add(tiles[Math.floor(Math.random() * tiles.length)]);
    for (const t of tiles) t.classList.toggle("is-hit", lit.has(t));
  };

  // The card lingers while a side faces the reader and is quick past its edge.
  let time = 0;
  let last = 0;
  let frame = 0;
  const step = (now) => {
    time += Math.min(now - last, 100);
    last = now;
    const t = time / HALF_TURN;
    const n = Math.round(t);
    if (n !== shown) show(n);
    const angle = 180 * (t - (0.8 * Math.sin(2 * Math.PI * t)) / (2 * Math.PI));
    turn.style.setProperty("--turn", `${angle % 360}deg`);
    frame = requestAnimationFrame(step);
  };

  // It rests while it is out of sight.
  new IntersectionObserver(([e]) => {
    cancelAnimationFrame(frame);
    if (!e.isIntersecting) return;
    last = performance.now();
    frame = requestAnimationFrame(step);
  }).observe(card);
})();
