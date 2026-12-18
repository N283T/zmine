// <zdepict-spin>: plays the frames that `zdepict --format spin` writes as a
// structure turning in 3D. Written by zdepict; MIT licensed like it.
//
//   <script src="zdepict-spin.js" defer></script>
//   <zdepict-spin src="4hhb-###.webp" step="5" fine="45" alt="Haemoglobin"></zdepict-spin>
//
// Attributes:
//   src     where the frames are; the run of # is the frame's angle in
//           degrees, 0 to 359, padded with zeros to as many digits
//   step    degrees between frames (default 5)
//   fine    degrees to either side of 0 that have a frame for every
//           degree (default 0): the rock and the pointer stay within them
//   idle    what it does by itself: rock (default), turn or still
//   swing   degrees to either side that it rocks (default 30)
//   period  seconds of one rock, or of one turn (default 9; 40 for turn)
//   follow  degrees it turns toward the pointer over it (default 40; 0
//           for none)
//   drag    "off" to stop a drag from turning it
//   alt     what it shows, for those who cannot see it
//
// Frame 0 is the view zdepict drew; the frames turn about the vertical
// axis. Between two frames the nearer one fades into the other, so a slow
// turn does not step. It rests on frame 0 for those who ask for reduced
// motion, and stops while it is out of sight.
(() => {
  if (customElements.get("zdepict-spin")) return;

  const number = (el, name, fallback) => {
    const v = parseFloat(el.getAttribute(name));
    return Number.isFinite(v) ? v : fallback;
  };
  const wrap = (deg) => ((deg % 360) + 360) % 360;

  class ZdepictSpin extends HTMLElement {
    connectedCallback() {
      if (this._ready) return;
      this._ready = true;
      const step = Math.min(360, Math.max(1, Math.round(number(this, "step", 5))));
      const fine = Math.min(180, Math.max(0, Math.round(number(this, "fine", 0))));
      const pattern = this.getAttribute("src") || "";
      const url = (deg) => pattern.replace(/#+/, (run) => String(deg).padStart(run.length, "0"));
      // The angles that have a frame.
      const angles = [];
      for (let d = 0; d < 360; d++) {
        if (d % step === 0 || Math.min(d, 360 - d) <= fine) angles.push(d);
      }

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
      const frames = new Map();
      const load = (deg) => {
        if (frames.has(deg)) return null;
        const img = new Image();
        img.decoding = "async";
        frames.set(deg, img);
        img.src = url(deg);
        return img;
      };
      const first = load(0);
      first.addEventListener("load", () => {
        if (!this.style.aspectRatio && first.naturalWidth) this.style.aspectRatio = `${first.naturalWidth} / ${first.naturalHeight}`;
        show(0);
      });
      const loadAll = () => {
        const order = [...angles].sort((a, b) => Math.min(a, 360 - a) - Math.min(b, 360 - b));
        let k = 0;
        const next = () => {
          for (let n = 0; n < 6 && k < order.length; n++) {
            const img = load(order[k++]);
            if (img) img.addEventListener("load", next, { once: true }), img.addEventListener("error", next, { once: true });
            else n--;
          }
        };
        next();
      };
      const loaded = (deg) => {
        const img = frames.get(deg);
        return img && img.complete && img.naturalWidth > 0;
      };
      // The loaded frames on either side of `deg`, and how far it is from
      // the first to the second.
      const around = (deg) => {
        let below = -1, above = -1, gapBelow = 0, gapAbove = 0;
        for (let d = 0; d < 360; d++) {
          if (below < 0 && loaded(wrap(Math.floor(deg) - d))) { below = wrap(Math.floor(deg) - d); gapBelow = deg - (Math.floor(deg) - d); }
          if (above < 0 && loaded(wrap(Math.floor(deg) + 1 + d))) { above = wrap(Math.floor(deg) + 1 + d); gapAbove = Math.floor(deg) + 1 + d - deg; }
          if (below >= 0 && above >= 0) break;
        }
        return { below, above, t: gapBelow / (gapBelow + gapAbove) };
      };

      const show = (deg) => {
        const { below, above, t } = around(wrap(deg));
        if (below < 0) return;
        if (back.dataset.d !== String(below)) { back.src = frames.get(below).src; back.dataset.d = below; }
        if (above !== below) {
          if (front.dataset.d !== String(above)) { front.src = frames.get(above).src; front.dataset.d = above; }
          front.style.opacity = t.toFixed(3);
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
