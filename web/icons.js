// Line icons for buttons that are clearer as a symbol than as words, drawn
// for zmine on a 24-unit grid with square ends, like the rest of the look.
// Every icon button keeps its words as its accessible name and tooltip.
// `help` folds an explanation into a "?" that shows it on hover or focus.
// Loaded first; uses `h` of app.js at call time.
"use strict";

const iconPaths = {
  download: "M12 3v12M6.5 9.5 12 15l5.5-5.5M4 20h16",
  copy: "M9 9h11v11H9zM5 15H4V4h11v1",
  code: "M8.5 7 3.5 12l5 5M15.5 7l5 5-5 5M13.5 4.5l-3 15",
  bookmark: "M6 3h12v18l-6-4.5L6 21z",
  external: "M14 4h6v6M20 4l-9 9M18 14v6H4V6h6",
  settings: "M4 6h9M17 6h3M4 12h3M11 12h9M4 18h11M19 18h1M15 4v4M9 10v4M17 16v4",
  sun: "M12 8a4 4 0 1 0 0 8 4 4 0 1 0 0-8M12 2v2.5M12 19.5V22M2 12h2.5M19.5 12H22M4.9 4.9l1.8 1.8M17.3 17.3l1.8 1.8M4.9 19.1l1.8-1.8M17.3 6.7l1.8-1.8",
  moon: "M20 14.5A8 8 0 0 1 9.5 4 8 8 0 1 0 20 14.5z",
  auto: "M12 3a9 9 0 1 0 0 18zM12 3a9 9 0 0 1 0 18",
  play: "M7 4.5v15l12-7.5z",
  plan: "M4 4h7v4H4zM8 8v4h4M12 10h8v4h-8zM8 12v6h4M12 16h8v4h-8z",
  cards: "M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z",
  table: "M3 5h18v14H3zM3 10h18M3 15h18M9 5v14",
  chart: "M4 20V10M10 20V4M16 20v-7M21 20H3",
  stats: "M3 4h18v16H3zM3 9h18M9 4v16M13 13h4M13 16h2",
  plus: "M12 5v14M5 12h14",
  close: "M6 6l12 12M18 6 6 18",
  panel: "M3 4h18v16H3zM9 4v16",
  columns: "M4 4h4v16H4zM10 4h4v16h-4zM16 4h4v16h-4z",
  save: "M5 3h11l3 3v15H5zM8 3v5h7V3M8 14h8v7H8z",
  history: "M4 12a8 8 0 1 0 2.4-5.7M4 4v4h4M12 8v4l3 2",
  open: "M4 8V4h4M20 8V4h-4M4 16v4h4M20 16v4h-4M9 9h6v6H9z",
  link: "M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1",
  sequence: "M3 7h4M9 7h4M15 7h6M3 12h7M12 12h4M18 12h3M3 17h3M8 17h6M16 17h5",
  palette: "M12 3 6.3 11.5a6.8 6.8 0 1 0 11.4 0z",
  sort: "M7 4v16M3.5 16.5 7 20l3.5-3.5M17 20V4M13.5 7.5 17 4l3.5 3.5",
  search: "M10.5 4a6.5 6.5 0 1 0 0 13 6.5 6.5 0 1 0 0-13M15.5 15.5 21 21",
};

function icon(name, size = 18) {
  const ns = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(ns, "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("width", String(size));
  svg.setAttribute("height", String(size));
  svg.setAttribute("class", "glyph");
  svg.setAttribute("aria-hidden", "true");
  const path = document.createElementNS(ns, "path");
  path.setAttribute("d", iconPaths[name] || "");
  svg.append(path);
  return svg;
}

// A button that shows an icon, and its label only as its name and tooltip
// unless `text` is set.
function iconButton(name, label, onclick, options = {}) {
  return h("button", {
    type: "button", class: `icon-button ${options.class || ""}`.trim(), title: options.title || label, "aria-label": label,
    onclick, disabled: options.disabled,
  }, icon(name), options.text ? h("span", {}, options.text) : null);
}

// An explanation behind a "?": shown on hover, on keyboard focus, and on a
// tap, so that pages lead with what to do and keep the details a step away.
function help(...content) {
  const tip = h("span", { class: "help-tip", role: "tooltip" }, ...content);
  const button = h("button", { type: "button", class: "help", "aria-label": "More about this" }, "?");
  const wrap = h("span", { class: "help-wrap" }, button, tip);
  button.addEventListener("click", (e) => { e.preventDefault(); e.stopPropagation(); wrap.classList.toggle("open"); });
  return wrap;
}

// A tap elsewhere closes an open explanation.
document.addEventListener("mousedown", (e) => {
  for (const open of document.querySelectorAll(".help-wrap.open")) if (!open.contains(e.target)) open.classList.remove("open");
});
