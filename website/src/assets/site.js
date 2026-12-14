(() => {
  const root = document.documentElement;

  // Theme toggle. The initial theme is applied by an inline script in <head>.
  document.querySelector("[data-theme-toggle]")?.addEventListener("click", () => {
    const current = root.dataset.theme || "dark";
    const next = current === "dark" ? "light" : "dark";
    root.dataset.theme = next;
    try {
      localStorage.setItem("zmine-theme", next);
    } catch {}
  });

  // Tabs.
  for (const el of document.querySelectorAll("[data-tabs]")) {
    const tabs = [...el.querySelectorAll(":scope > .tabs__list > [role=tab]")];
    const panels = [...el.querySelectorAll(":scope > .tabs__panel")];
    const select = (i, focus) => {
      tabs.forEach((t, k) => {
        t.setAttribute("aria-selected", String(k === i));
        t.tabIndex = k === i ? 0 : -1;
      });
      panels.forEach((p, k) => (p.hidden = k !== i));
      if (focus) tabs[i].focus();
    };
    tabs.forEach((t, i) => {
      t.addEventListener("click", () => select(i));
      t.addEventListener("keydown", (e) => {
        if (e.key === "ArrowRight") select((i + 1) % tabs.length, true);
        if (e.key === "ArrowLeft") select((i - 1 + tabs.length) % tabs.length, true);
      });
    });
  }

  // Copy buttons.
  for (const btn of document.querySelectorAll("[data-copy]")) {
    btn.addEventListener("click", async () => {
      const pre = btn.closest(".code")?.querySelector("pre");
      if (!pre) return;
      try {
        await navigator.clipboard.writeText(pre.innerText.replace(/\n$/, ""));
        btn.textContent = "Copied";
      } catch {
        btn.textContent = "Failed";
      }
      setTimeout(() => (btn.textContent = "Copy"), 1400);
    });
  }

  // Docs: a picture opens larger over the page instead of leaving it.
  const zoom = document.getElementById("zoom");
  if (zoom && zoom.showModal) {
    const shots = [...document.querySelectorAll(".prose img")].filter((img) => !img.closest("a"));
    const big = zoom.querySelector("[data-zoom-img]");
    const cap = zoom.querySelector("[data-zoom-cap]");
    let at = 0;
    const open = (i) => {
      at = (i + shots.length) % shots.length;
      const img = shots[at];
      big.src = img.currentSrc || img.src;
      big.alt = img.alt;
      cap.textContent = img.alt;
      if (!zoom.open) zoom.showModal();
    };
    shots.forEach((img, i) => {
      img.classList.add("zoomable");
      img.addEventListener("click", () => open(i));
    });
    zoom.addEventListener("click", (e) => {
      if (e.target !== big && !e.target.closest("figcaption")) zoom.close();
    });
    zoom.addEventListener("keydown", (e) => {
      if (e.key === "ArrowLeft") open(at - 1);
      if (e.key === "ArrowRight") open(at + 1);
    });
  }

  // Docs: mobile sidebar.
  const menu = document.querySelector("[data-menu]");
  menu?.addEventListener("click", () => {
    const open = document.body.classList.toggle("menu-open");
    menu.setAttribute("aria-expanded", String(open));
  });

  // Docs: table-of-contents scroll spy.
  const links = [...document.querySelectorAll(".toc a")];
  if (links.length) {
    const heads = links.map((a) => document.getElementById(decodeURIComponent(a.hash.slice(1))));
    const spy = () => {
      let on = 0;
      heads.forEach((h, i) => {
        if (h && h.getBoundingClientRect().top < 120) on = i;
      });
      links.forEach((a, i) => a.classList.toggle("on", i === on));
    };
    document.addEventListener("scroll", spy, { passive: true });
    spy();
  }
})();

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
