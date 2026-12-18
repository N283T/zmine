// <zdepict-spin>: plays the frames that `zdepict --format spin` writes as a
// structure turning in 3D. Written by zdepict; MIT licensed like it.
//
//   <script src="zdepict-spin.js" defer></script>
//   <zdepict-spin src="4hhb-##.webp" count="72" alt="Haemoglobin"></zdepict-spin>
//
// Attributes:
//   src     where the frames are; the run of # is the frame number,
//           counted from 1 and padded with zeros to as many digits
//   count   how many frames there are; they go once around, evenly
//   idle    what it does by itself: rock (default), turn or still
//   swing   degrees to either side that it rocks (default 30)
//   period  seconds of one rock, or of one turn (default 9; 40 for turn)
//   follow  degrees it turns toward the pointer over it (default 40; 0
//           for none)
//   drag    "off" to stop a drag from turning it
//   alt     what it shows, for those who cannot see it
//
// Frame 1 is the view zdepict drew; the frames turn about the vertical
// axis. Neighbouring frames dissolve into each other, so a slow turn does
// not step.
// It rests on frame 1 for those who ask for reduced motion, and stops
// while it is out of sight.
(() => {
  if (customElements.get("zdepict-spin")) return;

  const number = (el, name, fallback) => {
    const v = parseFloat(el.getAttribute(name));
    return Number.isFinite(v) ? v : fallback;
  };

  class ZdepictSpin extends HTMLElement {
    connectedCallback() {
      if (this._ready) return;
      this._ready = true;
      const count = Math.max(1, Math.round(number(this, "count", 72)));
      const pattern = this.getAttribute("src") || "";
      const url = (i) => pattern.replace(/#+/, (run) => String(i + 1).padStart(run.length, "0"));

      this.setAttribute("role", "img");
      if (this.hasAttribute("alt")) this.setAttribute("aria-label", this.getAttribute("alt"));
      Object.assign(this.style, { position: "relative", display: this.style.display || "block", touchAction: "pan-y", userSelect: "none" });
      const layer = (opacity) => {
        const img = document.createElement("img");
        img.alt = "";
        img.draggable = false;
        img.decoding = "async";
        Object.assign(img.style, { position: "absolute", inset: "0", width: "100%", height: "100%", objectFit: "contain", opacity, pointerEvents: "none" });
        this.append(img);
        return img;
      };
      const back = layer("1"), front = layer("0");

      // Frames are fetched nearest to the first view first, once in sight.
      const frames = new Array(count).fill(null);
      const load = (i) => {
        if (frames[i]) return;
        const img = new Image();
        img.decoding = "async";
        frames[i] = img;
        img.src = url(i);
        return img;
      };
      const first = load(0);
      first.addEventListener("load", () => {
        if (!this.style.aspectRatio && first.naturalWidth) this.style.aspectRatio = `${first.naturalWidth} / ${first.naturalHeight}`;
        show(0);
      });
      const loadAll = () => {
        const order = [...Array(count).keys()].sort((a, b) => Math.min(a, count - a) - Math.min(b, count - b));
        let k = 0;
        const next = () => {
          for (let n = 0; n < 4 && k < order.length; n++) {
            const img = load(order[k++]);
            if (img) img.addEventListener("load", next, { once: true }), img.addEventListener("error", next, { once: true });
          }
        };
        next();
      };
      const loaded = (i) => frames[i] && frames[i].complete && frames[i].naturalWidth > 0;
      // The loaded frame nearest to `i`, while the rest are still coming.
      const nearest = (i) => {
        for (let d = 0; d < count; d++) {
          if (loaded((i + d) % count)) return (i + d) % count;
          if (loaded((i - d + count) % count)) return (i - d + count) % count;
        }
        return -1;
      };

      const step = 360 / count;
      const show = (deg) => {
        const p = (((deg % 360) + 360) % 360) / step;
        const i = Math.floor(p) % count, j = (i + 1) % count;
        const a = nearest(i), b = nearest(j);
        if (a < 0) return;
        if (back.dataset.i !== String(a)) { back.src = frames[a].src; back.dataset.i = a; }
        if (b !== a) {
          if (front.dataset.i !== String(b)) { front.src = frames[b].src; front.dataset.i = b; }
          // Each frame is shown whole for most of its step and dissolves
          // into the next near the middle: a long blend of two views
          // shows both outlines at once.
          const f = Math.min(1, Math.max(0, (p - Math.floor(p) - 0.3) / 0.4));
          front.style.opacity = (f * f * (3 - 2 * f)).toFixed(3);
        } else front.style.opacity = "0";
      };

      const still = matchMedia("(prefers-reduced-motion: reduce)");
      const idle = this.getAttribute("idle") || "rock";
      const swing = number(this, "swing", 30);
      const period = Math.max(0.5, number(this, "period", idle === "turn" ? 40 : 9));
      const follow = number(this, "follow", 40);
      const canDrag = this.getAttribute("drag") !== "off";

      let angle = 0, velocity = 0, pointer = null, drag = null, clock = 0, last = 0, frame = 0, seen = false;
      const wrapNear = (from, to) => from + ((((to - from) % 360) + 540) % 360 - 180);

      this.addEventListener("pointermove", (e) => {
        if (e.pointerType === "mouse") {
          const r = this.getBoundingClientRect();
          pointer = Math.max(-1, Math.min(1, ((e.clientX - r.left) / r.width - 0.5) * 2));
        }
        if (!drag) return;
        const dx = e.clientX - drag.x, dt = Math.max(1, e.timeStamp - drag.t);
        const turn = (dx / this.getBoundingClientRect().width) * 180;
        angle += turn;
        velocity = (turn / dt) * 16;
        drag.x = e.clientX;
        drag.t = e.timeStamp;
        wake();
      });
      this.addEventListener("pointerleave", () => { pointer = null; });
      if (canDrag) {
        this.style.cursor = "grab";
        this.addEventListener("pointerdown", (e) => {
          drag = { x: e.clientX, t: e.timeStamp };
          velocity = 0;
          this.style.cursor = "grabbing";
          this.setPointerCapture(e.pointerId);
        });
        const release = () => { drag = null; this.style.cursor = "grab"; };
        this.addEventListener("pointerup", release);
        this.addEventListener("pointercancel", release);
      }

      const tick = (now) => {
        frame = 0;
        const dt = last ? Math.min(64, now - last) : 16;
        last = now;
        const moving = !still.matches;
        if (moving) clock += dt / 1000;
        if (!drag) {
          if (Math.abs(velocity) > 0.02) {
            angle += (velocity * dt) / 16;
            velocity *= Math.pow(0.94, dt / 16);
          } else {
            velocity = 0;
            let rest = 0;
            if (pointer !== null && follow) rest = pointer * follow;
            else if (moving && idle === "rock") rest = swing * Math.sin((clock * 2 * Math.PI) / period);
            if (moving && idle === "turn" && pointer === null) angle += (360 * dt) / 1000 / period;
            else angle += (wrapNear(angle, rest) - angle) * (1 - Math.pow(0.9, dt / 16));
          }
        }
        show(angle);
        if (seen && !document.hidden && (moving || drag || velocity || pointer !== null || Math.abs(wrapNear(angle, 0) - angle) > 0.05)) wake();
      };
      const wake = () => {
        if (!frame && seen) frame = requestAnimationFrame(tick);
      };
      this.addEventListener("pointerenter", wake);
      still.addEventListener?.("change", wake);
      document.addEventListener("visibilitychange", () => { last = 0; wake(); });
      new IntersectionObserver((entries) => {
        seen = entries.some((e) => e.isIntersecting);
        if (seen) { loadAll(); last = 0; wake(); }
      }).observe(this);
    }
  }
  customElements.define("zdepict-spin", ZdepictSpin);
})();
