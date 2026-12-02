// The file window: one entry's whole mmCIF file in a window of its own, to
// read beside the entry page, from the first category to the last. It opens
// as a table: every loop in aligned columns under its item names and every
// other category as items beside their values. The text as written is a
// switch away. Both colour each item and its values alike, after Rainbow
// mmCIF, and read the file through one small tokenizer. Only the rows in
// view are drawn. Loaded before app.js; uses the helpers of app.js,
// search.js, and entry.js at call time.
"use strict";

// ---- Tokens ------------------------------------------------------------------

// The tokens of one line as [start, end, kind], kind one of "tag", "loop",
// "data", "value", and "comment". A quoted value ends at its quote followed
// by white space or the end of the line, as CIF 1.1 has it.
function cifLineTokens(line) {
  const out = [];
  const n = line.length;
  let i = 0;
  while (i < n) {
    const c = line.charCodeAt(i);
    if (c === 32 || c === 9) { i++; continue; }
    if (c === 35) { out.push([i, n, "comment"]); break; }
    let end;
    if (c === 39 || c === 34) {
      end = i + 1;
      while (end < n && !(line.charCodeAt(end) === c && (end + 1 === n || line.charCodeAt(end + 1) === 32 || line.charCodeAt(end + 1) === 9))) end++;
      end = Math.min(n, end + 1);
      out.push([i, end, "value"]);
    } else {
      end = i;
      while (end < n && line.charCodeAt(end) !== 32 && line.charCodeAt(end) !== 9) end++;
      const kind = c === 95 ? "tag"
        : end - i === 5 && line.slice(i, end).toLowerCase() === "loop_" ? "loop"
          : line.startsWith("data_", i) ? "data" : "value";
      out.push([i, end, kind]);
    }
    i = end;
  }
  return out;
}

function cifUnquote(text) {
  const c = text[0];
  return (c === "'" || c === "\"") && text.length > 1 && text[text.length - 1] === c ? text.slice(1, -1) : text;
}

// A file item name as the column that stores it (CATALOG.md#names).
function cifColumnName(item) {
  return item.toLowerCase().replace(/[[\]]/g, "").replace(/[^a-z0-9_]/g, "_");
}

// One category block as a table: its item names and up to `maxRows` rows.
// A text field (lines between two lines that start with ";") is one value.
function cifTable(block, maxRows) {
  const columns = [];
  const rows = [];
  let category = block.name;
  let loop = false;
  let row = [];
  let complete = true;
  const lines = block.lines;
  // Whether one more value would start a row beyond `maxRows`.
  const full = () => loop && rows.length >= maxRows && !row.length;
  const add = (text) => {
    if (loop) {
      row.push(text);
      if (row.length === columns.length) { rows.push(row); row = []; }
    } else {
      if (!rows.length) rows.push([]);
      rows[0].push(text);
    }
  };
  outer:
  for (let li = 0; li < lines.length; li++) {
    const line = lines[li];
    if (line.startsWith(";")) {
      if (full()) { complete = false; break; }
      const parts = [line.slice(1)];
      for (li++; li < lines.length && !lines[li].startsWith(";"); li++) parts.push(lines[li]);
      add(parts.join("\n").trim());
      continue;
    }
    for (const [start, end, kind] of cifLineTokens(line)) {
      const text = line.slice(start, end);
      if (kind === "loop") loop = true;
      else if (kind === "tag") {
        const dot = text.indexOf(".");
        category = dot > 0 ? text.slice(1, dot) : category;
        columns.push(dot > 0 ? text.slice(dot + 1) : text.slice(1));
      } else if (kind === "value") {
        if (full()) {
          complete = false;
          break outer;
        }
        add(cifUnquote(text));
      }
    }
  }
  return { category, columns, rows, loop, complete };
}

// For the coloured text: per line of a block, the tags and the values
// before it, so that any line in view can be coloured without reading the
// block from its start. Kept on the block once made.
function cifColumnMap(block) {
  if (block.columnMap) return block.columnMap;
  const lines = block.lines;
  const tagsBefore = new Int32Array(lines.length);
  const valuesBefore = new Int32Array(lines.length);
  const inField = new Uint8Array(lines.length);
  const names = [];
  let category = block.name;
  let loop = false;
  let tags = 0;
  let values = 0;
  let firstValue = -1;
  for (let li = 0; li < lines.length; li++) {
    tagsBefore[li] = tags;
    valuesBefore[li] = values;
    const line = lines[li];
    if (line.startsWith(";")) {
      const first = values;
      if (firstValue < 0) firstValue = li;
      inField[li] = 1;
      for (li++; li < lines.length; li++) {
        tagsBefore[li] = tags;
        valuesBefore[li] = first;
        inField[li] = 1;
        if (lines[li].startsWith(";")) break;
      }
      values++;
      continue;
    }
    for (const [start, end, kind] of cifLineTokens(line)) {
      if (kind === "loop") loop = true;
      else if (kind === "tag") {
        tags++;
        const text = line.slice(start, end);
        const dot = text.indexOf(".");
        if (dot > 0) category = text.slice(1, dot);
        names.push(dot > 0 ? text.slice(dot + 1) : text.slice(1));
      } else if (kind === "value") {
        if (firstValue < 0) firstValue = li;
        values++;
      }
    }
  }
  if (firstValue < 0) firstValue = lines.length;
  block.columnMap = { tagsBefore, valuesBefore, inField, names, category, loop, tags, values, firstValue };
  return block.columnMap;
}

// What the dictionary says about the categories `/api/dictionary` leaves
// out, those this schema did not load, fetched one category at a time.
const cifCategoryText = new Map();

function loadCategoryText(category) {
  const name = category.toLowerCase();
  if ((dictionary && dictionary[name]) || cifCategoryText.has(name)) return Promise.resolve(false);
  const request = api("/api/dictionary/" + encodeURIComponent(name)).catch(() => null);
  cifCategoryText.set(name, request);
  return request.then((text) => { cifCategoryText.set(name, text); return Boolean(text); });
}

// The dictionary's words on one item, once they are here.
function cifItemText(category, item) {
  const name = category.toLowerCase();
  const fetched = cifCategoryText.get(name);
  const column = cifColumnName(item);
  return itemDictionary(`${name}.${column}`) || (fetched && fetched.items ? fetched.items[column] || null : null);
}

// ---- The hover card ------------------------------------------------------------

// One card for the window: pointing at an item, or at a value in the text
// or a table, shows the item's name, the dictionary's description and units,
// and its allowed values with the one pointed at marked. It opens at once,
// unlike a browser tooltip, and fetches the words of an unloaded category.
const cifCard = { node: null, timer: 0, key: "" };

function showCifCard(anchor, category, item, value) {
  clearTimeout(cifCard.timer);
  const key = `${category}.${item}.${value ?? ""}`;
  cifCard.timer = setTimeout(() => {
    cifCard.key = key;
    drawCifCard(anchor, category, item, value);
    loadCategoryText(category).then((fresh) => {
      if (fresh && cifCard.key === key && anchor.isConnected) drawCifCard(anchor, category, item, value);
    });
  }, 120);
}

function hideCifCard() {
  clearTimeout(cifCard.timer);
  cifCard.key = "";
  if (cifCard.node) cifCard.node.hidden = true;
}

function drawCifCard(anchor, category, item, value) {
  if (!cifCard.node) {
    cifCard.node = h("div", { class: "cif-card", role: "tooltip" });
    document.body.append(cifCard.node);
  }
  const d = cifItemText(category, item);
  const empty = value === "?" ? "? : the value is not known." : value === "." ? ". : the item does not apply here." : null;
  const values = d && d.values ? d.values : [];
  const shown = values.length > 16 ? values.slice(0, 16) : values;
  cifCard.node.replaceChildren(...[
    h("div", { class: "cif-card-name mono" }, `_${category}.${item}`),
    d && d.description ? h("p", { class: "cif-card-text" }, d.description) : h("p", { class: "muted" }, d ? "The dictionary has no description." : "Reading the dictionary…"),
    d && d.units ? h("p", { class: "small" }, h("span", { class: "muted" }, "Units: "), d.units) : null,
    empty ? h("p", { class: "small muted" }, empty) : null,
    shown.length ? h("div", { class: "cif-card-values" },
      h("span", { class: "muted small" }, "Allowed values"),
      h("div", {}, shown.map((v) => h("span", { class: v === value ? "chip on mono" : "chip mono" }, v)),
        values.length > shown.length ? h("span", { class: "muted small" }, ` +${values.length - shown.length} more`) : null)) : null,
  ].filter(Boolean));
  const card = cifCard.node;
  card.hidden = false;
  const r = anchor.getBoundingClientRect();
  const width = card.offsetWidth;
  const height = card.offsetHeight;
  const left = Math.max(8, Math.min(r.left, window.innerWidth - width - 8));
  const below = r.bottom + 6;
  const top = below + height > window.innerHeight - 8 ? Math.max(8, r.top - height - 6) : below;
  card.style.left = `${left}px`;
  card.style.top = `${top}px`;
}

const cifPalette = 8;

// The category of a block as its tags name it; the block's name otherwise.
function cifColumnMapCategory(block) {
  const tag = block.lines.find((l) => l.startsWith("_"));
  const dot = tag ? tag.indexOf(".") : -1;
  return dot > 0 ? tag.slice(1, dot) : block.name;
}

// ---- The window --------------------------------------------------------------

const fileLineHeight = 20;
// Browsers cap an element's height near 33 million pixels, so a longer list
// maps its scroll position onto its rows in proportion instead.
const fileMaxHeight = 15e6;
// A column is as wide as its longest name or value in the first rows, up to
// this many characters; a longer value ends in an ellipsis.
const fileColumnSample = 500;
const fileColumnMax = 40;

// A scrolling list of `count` rows of one height that draws only those in
// view. `row(i)` makes row i; `atTop(i)` hears which row is at the top;
// `pinned(i)` may return a row to keep at the top, such as a loop's heading.
function virtualRows(count, row, atTop, pinned) {
  const box = h("div", { class: "file-scroll", tabindex: "0" });
  const sizer = h("div", { class: "file-sizer" });
  const view = h("div", { class: "file-lines" });
  const pin = h("div", { class: "file-lines file-pin", hidden: true });
  sizer.append(view, pin);
  box.append(sizer);
  const height = Math.min(count * fileLineHeight, fileMaxHeight);
  sizer.style.height = `${height}px`;
  const lastTop = () => Math.max(0, count - box.clientHeight / fileLineHeight);
  const range = () => Math.max(1, height - box.clientHeight);
  const top = () => (box.scrollTop / range()) * lastTop();
  let frame = 0;
  let marked = -1;
  const draw = () => {
    frame = 0;
    if (box.hidden) return;
    const at = top();
    const first = Math.max(0, Math.floor(at) - 40);
    const last = Math.min(count, Math.ceil(at + box.clientHeight / fileLineHeight) + 40);
    view.style.top = `${box.scrollTop - (at - first) * fileLineHeight}px`;
    const nodes = [];
    for (let i = first; i < last; i++) {
      const node = row(i);
      if (i === marked) node.classList.add("hit");
      nodes.push(node);
    }
    view.replaceChildren(...nodes);
    const kept = pinned ? pinned(Math.floor(at)) : null;
    pin.hidden = !kept;
    if (kept) {
      pin.style.top = `${box.scrollTop}px`;
      pin.replaceChildren(kept);
    }
    atTop(Math.min(count - 1, Math.floor(at) + 1));
  };
  const later = () => { if (!frame) frame = requestAnimationFrame(draw); };
  box.addEventListener("scroll", () => { hideCifCard(); later(); });
  new ResizeObserver(later).observe(box);
  return {
    box, view: sizer, draw, top,
    mark(i) { marked = i; },
    goTo(i, where = 0) {
      const wanted = Math.min(lastTop(), Math.max(0, i - where * box.clientHeight / fileLineHeight));
      // Rounded up, so that a scaled position never shows the row above.
      box.scrollTop = lastTop() ? Math.ceil((wanted / lastTop()) * range()) : 0;
      draw();
    },
  };
}

// One loop row: its values, read from the line where its first value is,
// across lines and text fields as needed.
function cifLoopRow(block, map, index) {
  const want = index * map.tags;
  const values = map.valuesBefore;
  let low = map.firstValue;
  let high = block.lines.length - 1;
  while (low < high) {
    const mid = (low + high + 1) >> 1;
    if (values[mid] <= want) low = mid; else high = mid - 1;
  }
  // The first of the lines that start at that value: a text field's first.
  while (low > map.firstValue && values[low - 1] === values[low]) low--;
  const out = [];
  let skip = want - values[low];
  for (let li = low; li < block.lines.length && out.length < map.tags; li++) {
    const line = block.lines[li];
    if (line.startsWith(";")) {
      const parts = [line.slice(1)];
      for (li++; li < block.lines.length && !block.lines[li].startsWith(";"); li++) parts.push(block.lines[li]);
      if (skip > 0) skip--; else out.push(parts.join("\n").trim());
      continue;
    }
    for (const [start, end, kind] of cifLineTokens(line)) {
      if (kind !== "value") continue;
      if (skip > 0) { skip--; continue; }
      out.push(cifUnquote(line.slice(start, end)));
      if (out.length === map.tags) break;
    }
  }
  return out;
}

async function renderFileWindow(id, params) {
  show(h("p", { class: "muted file-window-note" }, "Reading " + id.toUpperCase() + "…"));
  let e;
  let file;
  try {
    [e] = await Promise.all([loadEntry(id), loadDictionary()]);
    if (!e.source || !e.source.source_path) throw new Error("the file this entry was loaded from is not recorded");
    file = await loadFile(e);
  } catch (error) {
    return show(h("p", { class: "error file-window-note" }, `The file could not be read: ${error.message || error}`));
  }
  const { lines, blocks } = file;
  const loaded = new Set((e.categories || []).map((x) => x.name));
  const title = ((e.entry || {}).struct || {}).title || "";
  let mode = params.get("v") === "text" ? "text" : "table";
  let current = null;

  // Where each block starts among the table's rows: a heading row with the
  // category's name, then for a loop a row of item names and one row per
  // row, and for any other category one row per item.
  let tableRows = 0;
  blocks.forEach((block, index) => {
    block.index = index;
    const map = cifColumnMap(block);
    if (block.loop) block.rows = map.tags ? Math.floor(map.values / map.tags) : 0;
    block.tableStart = tableRows;
    block.tableRows = block.name.startsWith("data_") ? 1 : 1 + (block.loop ? 1 + block.rows : map.tags);
    tableRows += block.tableRows;
  });
  const blockAtLine = (line) => blockAt(line, "start");
  const blockAtRow = (row) => blockAt(row, "tableStart");
  function blockAt(position, field) {
    let low = 0;
    let high = blocks.length - 1;
    while (low < high) {
      const mid = (low + high + 1) >> 1;
      if (blocks[mid][field] <= position) low = mid; else high = mid - 1;
    }
    return blocks[low];
  }

  const list = h("ul", { class: "file-list" });
  const filter = h("input", { type: "search", placeholder: "Filter categories", "aria-label": "Filter categories" });
  const dbLink = h("span", {});
  const setCurrent = (block) => {
    if (!block || block === current) return;
    current = block;
    drawList(true);
    const name = current.name.toLowerCase();
    dbLink.replaceChildren(loaded.has(name) ? h("button", {
      type: "button", class: "link", title: "Show this category as a table in the main window",
      onclick: () => showInMain(`#/entry/${encodeURIComponent(e.pdbid)}/category/${name}`),
    }, `${current.name} in the database`) : "");
    remember();
  };
  const remember = () => {
    const url = new URL(location.href);
    const query = new URLSearchParams();
    if (current) query.set("c", current.name.toLowerCase());
    if (mode === "text") query.set("v", "text");
    url.hash = `#/file/${encodeURIComponent(e.pdbid)}?${query}`;
    history.replaceState(null, "", url);
  };
  function drawList(follow) {
    const f = filter.value.toLowerCase();
    list.replaceChildren(...blocks.filter((b) => b.name.toLowerCase().includes(f)).map((b) => h("li", {},
      h("button", { type: "button", class: b === current ? "on" : null, onclick: () => goToBlock(b) },
        h("span", { class: "mono" }, b.name), h("span", { class: "muted" }, b.loop ? b.rows.toLocaleString() : "")))));
    if (follow) {
      const on = list.querySelector("button.on");
      if (on) on.scrollIntoView({ block: "nearest" });
    }
  }
  filter.addEventListener("input", () => drawList(false));

  // A coloured piece of a row: an item's name or one of its values.
  const piece = (block, column, text, options = {}) => {
    const node = h("span", { class: `rb${((column % cifPalette) + cifPalette) % cifPalette}${options.class ? " " + options.class : ""}` }, text);
    node.dataset.block = String(block.index);
    node.dataset.column = String(column);
    if (options.value) node.dataset.value = "1";
    if (options.width) node.style.width = `${options.width}ch`;
    return node;
  };
  // A text field's lines are joined into one, to fit the row.
  const shownValue = (v) => (v === "?" || v === "." ? h("span", { class: "null" }, v) : v.replace(/\s*\n\s*/g, " "));

  // ---- The table -----------------------------------------------------------

  // A loop's columns are as wide as their names and the values of its first
  // rows, so that a column stays put while the rows scroll by.
  const widths = (block) => {
    if (block.widths) return block.widths;
    const map = cifColumnMap(block);
    const out = map.names.map((name) => name.length);
    for (let r = 0; r < Math.min(block.rows, fileColumnSample); r++) {
      cifLoopRow(block, map, r).forEach((v, c) => { out[c] = Math.max(out[c], v.length); });
    }
    block.widths = out.map((w) => Math.min(w, fileColumnMax) + 2);
    return block.widths;
  };
  const pairs = (block) => {
    if (!block.pairs) block.pairs = cifTable(block, 1).rows[0] || [];
    return block.pairs;
  };
  const gutter = (text) => h("span", { class: "no" }, text);
  const digits = Math.max(String(lines.length).length, 7);
  const headingRow = (block) => h("div", { class: "ln file-heading" }, gutter("".padStart(digits)),
    h("span", { class: "file-heading-name" }, block.name),
    h("span", { class: "muted" }, block.name.startsWith("data_") ? "" : block.loop
      ? `  ${block.rows.toLocaleString()} rows · ${cifColumnMap(block).tags} items` : `  ${cifColumnMap(block).tags} items`));
  const namesRow = (block) => {
    const map = cifColumnMap(block);
    const w = widths(block);
    return h("div", { class: "ln file-names" }, gutter("".padStart(digits)),
      map.names.map((name, c) => piece(block, c, name, { class: "cell", width: w[c] })));
  };
  const tableRow = (i) => {
    const block = blockAtRow(i);
    const local = i - block.tableStart;
    if (local === 0) return headingRow(block);
    const map = cifColumnMap(block);
    if (block.loop) {
      if (local === 1) return namesRow(block);
      const r = local - 2;
      const w = widths(block);
      const values = cifLoopRow(block, map, r);
      return h("div", { class: "ln" }, gutter(String(r + 1).padStart(digits)),
        values.map((v, c) => piece(block, c, shownValue(v), { class: "cell", width: w[c], value: true })));
    }
    const c = local - 1;
    const width = Math.min(fileColumnMax, Math.max(...map.names.map((n) => n.length))) + 2;
    return h("div", { class: "ln" }, gutter("".padStart(digits)),
      piece(block, c, map.names[c], { class: "cell", width }),
      piece(block, c, shownValue(pairs(block)[c] ?? ""), { value: true }));
  };
  const table = virtualRows(tableRows, tableRow, (i) => setCurrent(blockAtRow(i)), (i) => {
    const block = blockAtRow(i);
    return block.loop && i - block.tableStart >= 2 ? namesRow(block) : null;
  });

  // ---- The text --------------------------------------------------------------

  const textRow = (index) => {
    const line = lines[index];
    const number = gutter(String(index + 1).padStart(digits));
    const block = blockAtLine(index);
    const local = index - block.start;
    if (local < 0 || local >= block.lines.length) return h("div", { class: "ln" }, number, h("span", { class: "cif-key" }, line));
    const map = cifColumnMap(block);
    if (map.inField[local]) {
      const column = map.loop ? map.valuesBefore[local] % Math.max(1, map.tags) : map.tagsBefore[local] - 1;
      return h("div", { class: "ln" }, number, piece(block, column, line, { value: true }));
    }
    const nodes = [];
    let tags = map.tagsBefore[local];
    let values = map.valuesBefore[local];
    let at = 0;
    for (const [start, end, kind] of cifLineTokens(line)) {
      if (start > at) nodes.push(line.slice(at, start));
      const part = line.slice(start, end);
      if (kind === "tag") {
        const dot = part.indexOf(".");
        const node = piece(block, tags, "");
        node.append(h("span", { class: "cif-category" }, dot > 0 ? part.slice(0, dot + 1) : part), dot > 0 ? part.slice(dot + 1) : "");
        nodes.push(node);
        tags++;
      } else if (kind === "value") {
        nodes.push(piece(block, map.loop ? values % Math.max(1, map.tags) : tags - 1, part, { value: true }));
        values++;
      } else nodes.push(h("span", { class: kind === "comment" ? "muted" : "cif-key" }, part));
      at = end;
    }
    if (at < line.length) nodes.push(line.slice(at));
    return h("div", { class: "ln" }, number, ...nodes);
  };
  const text = virtualRows(lines.length, textRow, (i) => setCurrent(blockAtLine(i)));

  // ---- Pointing ------------------------------------------------------------

  // Pointing at an item or a value marks its column and opens the item's card.
  for (const v of [table, text]) {
    let pointed = "";
    const clear = () => {
      pointed = "";
      for (const node of v.view.querySelectorAll(".col-on")) node.classList.remove("col-on");
    };
    v.view.addEventListener("mouseover", (event) => {
      const target = event.target.closest("[data-column]");
      if (!target) { hideCifCard(); clear(); return; }
      const block = blocks[Number(target.dataset.block)];
      const column = Number(target.dataset.column);
      const map = cifColumnMap(block);
      if (map.names[column] !== undefined) {
        showCifCard(target, map.category, map.names[column], target.dataset.value ? cifUnquote(target.textContent) : undefined);
      }
      const key = `${block.index}:${column}`;
      if (key === pointed) return;
      clear();
      pointed = key;
      for (const node of v.view.querySelectorAll(`[data-block="${block.index}"][data-column="${column}"]`)) node.classList.add("col-on");
    });
    v.view.addEventListener("mouseleave", () => { hideCifCard(); clear(); });
  }

  // ---- Finding -------------------------------------------------------------

  // Enter finds the next line with the text, Shift+Enter the one before; the
  // table shows the row that holds it.
  const find = h("input", { type: "search", placeholder: "Find in the file", "aria-label": "Find in the file" });
  const count = h("span", { class: "muted small nowrap" });
  let hits = [];
  let hitQuery = "";
  let hit = -1;
  const rowOfLine = (line) => {
    const block = blockAtLine(line);
    const local = Math.max(0, line - block.start);
    const map = cifColumnMap(block);
    if (block.name.startsWith("data_")) return block.tableStart;
    if (block.loop) {
      if (local < map.firstValue) return block.tableStart + 1;
      return block.tableStart + 2 + Math.min(block.rows - 1, Math.floor(map.valuesBefore[local] / Math.max(1, map.tags)));
    }
    const tag = block.lines[local].startsWith("_") ? map.tagsBefore[local] : map.tagsBefore[local] - 1;
    return block.tableStart + 1 + Math.max(0, tag);
  };
  const showHit = () => {
    const line = hits[hit];
    text.mark(line);
    table.mark(rowOfLine(line));
    if (mode === "text") text.goTo(line, 1 / 3); else table.goTo(rowOfLine(line), 1 / 3);
  };
  find.addEventListener("keydown", (event) => {
    if (event.key !== "Enter") return;
    event.preventDefault();
    const query = find.value.trim().toLowerCase();
    if (!query) { hits = []; hit = -1; count.textContent = ""; text.mark(-1); table.mark(-1); (mode === "text" ? text : table).draw(); return; }
    if (query !== hitQuery) {
      hitQuery = query;
      hits = [];
      for (let i = 0; i < lines.length; i++) if (lines[i].toLowerCase().includes(query)) hits.push(i);
      const here = current ? current.start : 0;
      hit = hits.findIndex((i) => i >= here) - 1;
      if (hit < -1) hit = -1;
    }
    if (!hits.length) { count.textContent = "no match"; return; }
    hit = (hit + (event.shiftKey ? -1 : 1) + hits.length) % hits.length;
    count.textContent = `${(hit + 1).toLocaleString()} of ${hits.length.toLocaleString()}`;
    showHit();
  });

  // ---- Putting it together ---------------------------------------------------

  const goToBlock = (block) => {
    if (mode === "text") text.goTo(block.start); else table.goTo(block.tableStart);
    setCurrent(block);
  };
  const goToCategory = (name) => {
    const block = blocks.find((b) => b.name.toLowerCase() === String(name).toLowerCase());
    if (block) goToBlock(block);
  };
  const setMode = (value) => {
    const here = current;
    mode = value;
    for (const b of modeSwitch.children) b.classList.toggle("on", b.dataset.mode === mode);
    table.box.hidden = mode !== "table";
    text.box.hidden = mode !== "text";
    if (here) goToBlock(here); else (mode === "text" ? text : table).draw();
    remember();
  };
  const modeSwitch = h("div", { class: "view-toggle mode-toggle", role: "group", "aria-label": "Show the file as" },
    [["table", "Table"], ["text", "Text"]].map(([value, label]) => {
      const button = h("button", { type: "button", class: value === mode ? "on" : null, onclick: () => { if (mode !== value) setMode(value); } }, label);
      button.dataset.mode = value;
      return button;
    }));
  table.box.hidden = mode !== "table";
  text.box.hidden = mode !== "text";

  show(h("div", { class: "file-window" },
    h("header", { class: "file-window-head" },
      h("button", {
        type: "button", class: "link mono strong", title: "Show the entry in the main window",
        onclick: () => showInMain(`#/entry/${encodeURIComponent(e.pdbid)}`),
      }, e.pdbid.toUpperCase()),
      h("span", { class: "file-window-title", title }, title),
      h("span", { class: "muted small nowrap" }, `${lines.length.toLocaleString()} lines · ${blocks.length.toLocaleString()} categories`),
      h("span", { class: "spacer" }),
      dbLink, find, count, modeSwitch,
      iconButton("copy", "Copy the file path", () => copyText(e.source.source_path, "the file path")),
      h("a", { class: "icon-button", href: fileUrl(e), download: "", title: "Download the file", "aria-label": "Download the file" }, icon("download"))),
    h("div", { class: "file-window-body" },
      h("div", { class: "file-side" }, filter, list),
      table.box, text.box)));
  document.title = `${e.pdbid.toUpperCase()} mmCIF · zmine`;
  drawList(false);
  if (params.get("c")) goToCategory(params.get("c"));
  else (mode === "text" ? text : table).draw();
  if (fileChannel) {
    fileChannel.onmessage = (message) => {
      const data = message.data || {};
      if (String(data.pdbid).toLowerCase() === e.pdbid.toLowerCase() && data.category) goToCategory(data.category);
    };
  }
  (mode === "text" ? text : table).box.focus();
}
