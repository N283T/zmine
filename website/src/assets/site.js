// zmine site: the scripts that are zmine's own. The shared ones are in zbiokit.js.
// Home: the query lights entries of the floor one after another.
(() => {
  const floor = document.querySelector("[data-floor]");
  if (!floor || matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  const tiles = [...floor.children];
  let last = [];
  setInterval(() => {
    last.forEach((t) => t.classList.remove("is-hit"));
    last = [];
    for (let k = 0; k < 3; k++) {
      const t = tiles[Math.floor(Math.random() * tiles.length)];
      t.classList.add("is-hit");
      last.push(t);
    }
  }, 1400);
})();
