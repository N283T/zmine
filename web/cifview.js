// The file window: one entry's mmCIF file in a window of its own, to read
// beside the entry page. It opens as tables, one per category, with the
// large ones cut down to their key and filled columns and their first rows;
// the whole text is a switch away, coloured column by column after Rainbow
// mmCIF, so that a value can be matched to its item at a glance. Both views
// read the file through one small tokenizer. Loaded before app.js; uses the
// helpers of app.js, search.js, and entry.js at call time.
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
  for (let li = 0; li < lines.length; li++) {
    tagsBefore[li] = tags;
    valuesBefore[li] = values;
    const line = lines[li];
    if (line.startsWith(";")) {
      const first = values;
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
      } else if (kind === "value") values++;
    }
  }
  block.columnMap = { tagsBefore, valuesBefore, inField, names, category, loop, tags, values };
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
// Browsers cap an element's height near 33 million pixels, so a longer file
// maps its scroll position onto its lines in proportion instead.
const fileMaxHeight = 15e6;
// A larger file opens with only these categories unfolded.
const fileMainCategories = new Set([
  "entry", "struct", "struct_keywords", "pdbx_database_status", "exptl", "refine", "reflns",
  "em_experiment", "em_3d_reconstruction", "pdbx_nmr_ensemble", "citation", "audit_author",
  "entity", "entity_poly", "entity_src_gen", "entity_src_nat", "pdbx_entity_nonpoly",
  "struct_asym", "pdbx_struct_assembly", "pdbx_struct_assembly_gen", "cell", "symmetry",
]);
const fileTableRows = 200;
const fileTableColumns = 12;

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
  const keysOf = new Map(catalogCategories.map(([name, , keys]) => [name, keys || []]));
  const title = ((e.entry || {}).struct || {}).title || "";
  let mode = params.get("v") === "text" ? "text" : "table";
  let current = null;

  const list = h("ul", { class: "file-list" });
  const filter = h("input", { type: "search", placeholder: "Filter categories", "aria-label": "Filter categories" });
  const tableLink = h("span", {});
  const setCurrent = (block) => {
    if (!block || block === current) return;
    current = block;
    drawList(true);
    const name = current.name.toLowerCase();
    tableLink.replaceChildren(loaded.has(name) ? h("button", {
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

  const tables = tableView();
  const text = textView();
  const goToBlock = (block) => (mode === "table" ? tables.goTo(block) : text.goTo(block));
  const goToCategory = (name) => {
    const block = blocks.find((b) => b.name.toLowerCase() === String(name).toLowerCase());
    if (block) goToBlock(block);
  };

  const modeSwitch = h("div", { class: "view-toggle mode-toggle", role: "group", "aria-label": "Show the file as" },
    [["table", "Tables"], ["text", "Text"]].map(([value, label]) => h("button", {
      type: "button", class: value === mode ? "on" : null,
      onclick: (event) => {
        if (mode === value) return;
        const here = current;
        mode = value;
        for (const b of modeSwitch.children) b.classList.toggle("on", b === event.currentTarget);
        tables.box.hidden = mode !== "table";
        text.box.hidden = mode !== "text";
        text.find.hidden = mode !== "text";
        text.count.hidden = mode !== "text";
        if (here) goToBlock(here); else if (mode === "text") text.draw();
        remember();
      },
    }, label)));
  tables.box.hidden = mode !== "table";
  text.box.hidden = mode !== "text";
  text.find.hidden = mode !== "text";
  text.count.hidden = mode !== "text";

  show(h("div", { class: "file-window" },
    h("header", { class: "file-window-head" },
      h("button", {
        type: "button", class: "link mono strong", title: "Show the entry in the main window",
        onclick: () => showInMain(`#/entry/${encodeURIComponent(e.pdbid)}`),
      }, e.pdbid.toUpperCase()),
      h("span", { class: "file-window-title", title }, title),
      h("span", { class: "muted small nowrap" }, `${lines.length.toLocaleString()} lines · ${blocks.length.toLocaleString()} categories`),
      h("span", { class: "spacer" }),
      tableLink, text.find, text.count, modeSwitch,
      iconButton("copy", "Copy the file path", () => copyText(e.source.source_path, "the file path")),
      h("a", { class: "icon-button", href: fileUrl(e), download: "", title: "Download the file", "aria-label": "Download the file" }, icon("download"))),
    h("div", { class: "file-window-body" },
      h("div", { class: "file-side" }, filter, list),
      tables.box, text.box)));
  document.title = `${e.pdbid.toUpperCase()} mmCIF · zmine`;
  drawList(false);
  if (params.get("c")) goToCategory(params.get("c"));
  else if (mode === "text") text.draw();
  else setCurrent(blocks[0]);
  if (fileChannel) {
    fileChannel.onmessage = (message) => {
      const data = message.data || {};
      if (String(data.pdbid).toLowerCase() === e.pdbid.toLowerCase() && data.category) goToCategory(data.category);
    };
  }
  (mode === "table" ? tables.box : text.box).focus();

  // ---- Tables ----------------------------------------------------------------

  // One section per category. A file of up to 5,000 lines opens them all; a
  // larger one only the main categories, the rest a click away. A table of
  // more than 200 rows or 12 columns shows its first rows and its key and
  // filled columns until asked for all.
  function tableView() {
    const box = h("div", { class: "file-tables", tabindex: "0" });
    const small = lines.length <= 5000;
    const sections = blocks.map((block) => {
      const name = block.name.toLowerCase();
      // The data block's name heads the tables rather than being one.
      if (block.name.startsWith("data_")) {
        const heading = h("h2", { class: "mono file-block-name" }, block.name);
        heading.block = block;
        return heading;
      }
      const section = h("details", { class: "file-table", open: small || fileMainCategories.has(name) || block.name.startsWith("data_") });
      const body = h("div", {});
      const settings = { rows: fileTableRows, allColumns: false, built: false };
      const build = () => {
        settings.built = true;
        body.replaceChildren(categoryTable(block, settings, build));
        // Headings gain the dictionary's words once they arrive.
        loadCategoryText(cifColumnMapCategory(block)).then((fresh) => { if (fresh) body.replaceChildren(categoryTable(block, settings, build)); });
      };
      section.append(
        h("summary", {},
          h("span", { class: "mono" }, block.name),
          h("span", { class: "muted small" }, block.loop ? ` ${block.rows.toLocaleString()} rows` : "", ` · ${block.items} items`)),
        body);
      section.addEventListener("toggle", () => { if (section.open && !settings.built) build(); });
      if (section.open) build();
      section.block = block;
      section.build = () => { if (!settings.built) build(); };
      return section;
    });
    box.append(...sections);
    box.addEventListener("mouseover", (event) => {
      const target = event.target.closest("[data-item]");
      const holder = target && target.closest("[data-category]");
      if (!holder) { hideCifCard(); return; }
      showCifCard(target, holder.dataset.category, target.dataset.item, target.tagName === "TD" ? target.textContent : undefined);
    });
    box.addEventListener("mouseleave", hideCifCard);
    let frame = 0;
    box.addEventListener("scroll", () => {
      hideCifCard();
      if (frame) return;
      frame = requestAnimationFrame(() => {
        frame = 0;
        const top = box.getBoundingClientRect().top + 8;
        let found = sections[0];
        for (const section of sections) {
          if (section.getBoundingClientRect().top <= top) found = section; else break;
        }
        setCurrent(found.block);
      });
    });
    return {
      box,
      goTo(block) {
        const section = sections.find((s) => s.block === block);
        if (!section) return;
        if (section.build) { section.build(); section.open = true; }
        box.scrollTop += section.getBoundingClientRect().top - box.getBoundingClientRect().top;
        setCurrent(block);
      },
    };
  }

  function categoryTable(block, settings, rebuild) {
    const table = cifTable(block, settings.rows);
    const category = table.category;
    const empty = (v) => v === "?" || v === ".";
    const cell = (v) => (empty(v) ? h("span", { class: "null" }, v) : v);
    const head = (item) => h("span", { "data-item": item }, item);
    if (!table.loop) {
      const values = table.rows[0] || [];
      const filled = table.columns.map((c, i) => i).filter((i) => !empty(values[i]));
      const shown = settings.allColumns || filled.length === table.columns.length ? table.columns.map((c, i) => i) : filled;
      return h("div", { "data-category": category },
        h("table", { class: "file-pairs" }, h("tbody", {}, shown.map((i) => h("tr", {},
          h("th", {}, head(table.columns[i])), h("td", { class: "cell", "data-item": table.columns[i] }, cell(values[i] ?? "")))))),
        shown.length < table.columns.length || settings.allColumns ? h("p", { class: "small muted file-table-note" },
          settings.allColumns ? `All ${table.columns.length} items. ` : `${shown.length} of ${table.columns.length} items with a value. `,
          h("button", { type: "button", class: "link", onclick: () => { settings.allColumns = !settings.allColumns; rebuild(); } },
            settings.allColumns ? "Only those with a value" : "Show all items")) : null);
    }
    // Key columns first, then those with a value in any row shown.
    const keys = (keysOf.get(category.toLowerCase()) || []);
    const keyIndex = table.columns.map((c, i) => i).filter((i) => keys.includes(cifColumnName(table.columns[i])));
    const filled = table.columns.map((c, i) => i).filter((i) => !keyIndex.includes(i) && table.rows.some((r) => !empty(r[i])));
    const compact = [...keyIndex, ...filled].slice(0, Math.max(fileTableColumns, keyIndex.length));
    const cut = !settings.allColumns && table.columns.length > fileTableColumns;
    const shown = cut ? compact.sort((a, b) => a - b) : table.columns.map((c, i) => i);
    const total = table.complete ? table.rows.length : Math.max(block.rows, table.rows.length + 1);
    return h("div", { "data-category": category },
      h("div", { class: "scroll" }, h("table", { class: "file-rows" },
        h("thead", {}, h("tr", {}, shown.map((i) => h("th", { class: keyIndex.includes(i) ? "key" : null }, head(table.columns[i]))))),
        h("tbody", {}, table.rows.map((row) => h("tr", {}, shown.map((i) => h("td", { class: "cell", "data-item": table.columns[i] }, cell(row[i] ?? "")))))))),
      h("p", { class: "small muted file-table-note" },
        `${table.rows.length.toLocaleString()} of ${total.toLocaleString()} rows`,
        !table.complete ? [" · ", h("button", { type: "button", class: "link", onclick: () => { settings.rows += 1000; rebuild(); } },
          total - table.rows.length > 1000 ? "Show 1,000 more" : "Show the rest")] : null,
        " · ", `${shown.length} of ${table.columns.length} columns`,
        table.columns.length > fileTableColumns ? [" · ", h("button", { type: "button", class: "link", onclick: () => { settings.allColumns = !settings.allColumns; rebuild(); } },
          settings.allColumns ? "Key and filled columns only" : "Show all columns")] : null,
        " · ", h("button", { type: "button", class: "link", onclick: () => modeTo("text", block) }, "As text")));
  }

  function modeTo(value, block) {
    const button = [...modeSwitch.children].find((b) => b.textContent.toLowerCase().startsWith(value === "text" ? "text" : "table"));
    current = null;
    button.click();
    goToBlock(block);
  }

  // ---- Text ------------------------------------------------------------------

  // Every line with its number, only those in view drawn. Within a category
  // each item and its values share one of eight colours, and pointing at one
  // marks its whole column and names the item.
  function textView() {
    const box = h("div", { class: "file-scroll", tabindex: "0" });
    const sizer = h("div", { class: "file-sizer" });
    const view = h("div", { class: "file-lines" });
    sizer.append(view);
    box.append(sizer);
    const digits = String(lines.length).length;
    const height = Math.min(lines.length * fileLineHeight, fileMaxHeight);
    sizer.style.height = `${height}px`;
    const find = h("input", { type: "search", placeholder: "Find in the file", "aria-label": "Find in the file" });
    const count = h("span", { class: "muted small nowrap" });
    let hits = [];
    let hitQuery = "";
    let hit = -1;
    let pointed = null;

    const blockAt = (line) => {
      let low = 0;
      let high = blocks.length - 1;
      while (low < high) {
        const mid = (low + high + 1) >> 1;
        if (blocks[mid].start <= line) low = mid; else high = mid - 1;
      }
      return blocks[low];
    };
    const lastTop = () => Math.max(0, lines.length - box.clientHeight / fileLineHeight);
    const scrollRange = () => Math.max(1, height - box.clientHeight);
    const topLine = () => (box.scrollTop / scrollRange()) * lastTop();

    const lineNode = (index) => {
      const line = lines[index];
      const number = h("span", { class: "no" }, String(index + 1).padStart(digits));
      const block = blockAt(index);
      const local = index - block.start;
      if (local < 0 || local >= block.lines.length) return h("div", { class: "ln" }, number, h("span", { class: "cif-key" }, line));
      const map = cifColumnMap(block);
      const columnClass = (column) => {
        const on = pointed && pointed.block === block && pointed.column === column ? " col-on" : "";
        return `rb${((column % cifPalette) + cifPalette) % cifPalette}${on}`;
      };
      const span = (text, column) => {
        const node = h("span", { class: columnClass(column) }, text);
        node.dataset.column = String(column);
        return node;
      };
      const nodes = [];
      if (map.inField[local]) {
        const column = map.loop ? map.valuesBefore[local] % Math.max(1, map.tags) : map.tagsBefore[local] - 1;
        nodes.push(span(line, column));
      } else {
        let tags = map.tagsBefore[local];
        let values = map.valuesBefore[local];
        let at = 0;
        for (const [start, end, kind] of cifLineTokens(line)) {
          if (start > at) nodes.push(line.slice(at, start));
          const textPart = line.slice(start, end);
          if (kind === "tag") {
            const dot = textPart.indexOf(".");
            const tagNode = span("", tags);
            tagNode.append(h("span", { class: "cif-category" }, dot > 0 ? textPart.slice(0, dot + 1) : textPart), dot > 0 ? textPart.slice(dot + 1) : "");
            nodes.push(tagNode);
            tags++;
          } else if (kind === "value") {
            nodes.push(span(textPart, map.loop ? values % Math.max(1, map.tags) : tags - 1));
            values++;
          } else nodes.push(h("span", { class: kind === "comment" ? "muted" : "cif-key" }, textPart));
          at = end;
        }
        if (at < line.length) nodes.push(line.slice(at));
      }
      return h("div", { class: index === hits[hit] ? "ln hit" : "ln" }, number, ...nodes);
    };

    let frame = 0;
    const draw = () => {
      frame = 0;
      if (box.hidden) return;
      const top = topLine();
      const first = Math.max(0, Math.floor(top) - 40);
      const last = Math.min(lines.length, Math.ceil(top + box.clientHeight / fileLineHeight) + 40);
      view.style.top = `${box.scrollTop - (top - first) * fileLineHeight}px`;
      const nodes = [];
      for (let i = first; i < last; i++) nodes.push(lineNode(i));
      view.replaceChildren(...nodes);
      setCurrent(blockAt(Math.floor(top) + 1));
    };
    const later = () => { if (!frame) frame = requestAnimationFrame(draw); };
    box.addEventListener("scroll", () => { hideCifCard(); later(); });
    new ResizeObserver(later).observe(box);

    // Pointing at an item or a value marks its column and names the item.
    view.addEventListener("mouseover", (event) => {
      const target = event.target.closest("[data-column]");
      if (!target) { hideCifCard(); return; }
      const row = target.closest(".ln");
      const index = Number(row.firstChild.textContent);
      const block = blockAt(index - 1);
      const column = Number(target.dataset.column);
      const map = cifColumnMap(block);
      if (map.names[column] !== undefined) {
        const isTag = target.firstChild && target.firstChild.classList && target.firstChild.classList.contains("cif-category");
        showCifCard(target, map.category, map.names[column], isTag ? undefined : cifUnquote(target.textContent));
      }
      if (pointed && pointed.block === block && pointed.column === column) return;
      pointed = { block, column };
      for (const node of view.querySelectorAll(".col-on")) node.classList.remove("col-on");
      for (const node of view.querySelectorAll(`[data-column="${column}"]`)) {
        const other = blockAt(Number(node.closest(".ln").firstChild.textContent) - 1);
        if (other === block) node.classList.add("col-on");
      }
    });
    view.addEventListener("mouseleave", () => {
      hideCifCard();
      pointed = null;
      for (const node of view.querySelectorAll(".col-on")) node.classList.remove("col-on");
    });

    const goToLine = (index, where = 0) => {
      const top = Math.min(lastTop(), Math.max(0, index - where * box.clientHeight / fileLineHeight));
      // Rounded up, so that a scaled position never shows the line above.
      box.scrollTop = lastTop() ? Math.ceil((top / lastTop()) * scrollRange()) : 0;
      draw();
    };

    // Enter finds the next line with the text, Shift+Enter the one before.
    find.addEventListener("keydown", (event) => {
      if (event.key !== "Enter") return;
      event.preventDefault();
      const query = find.value.trim().toLowerCase();
      if (!query) { hits = []; hit = -1; count.textContent = ""; draw(); return; }
      if (query !== hitQuery) {
        hitQuery = query;
        hits = [];
        for (let i = 0; i < lines.length; i++) if (lines[i].toLowerCase().includes(query)) hits.push(i);
        const here = Math.floor(topLine());
        hit = hits.findIndex((i) => i >= here) - 1;
        if (hit < -1) hit = -1;
      }
      if (!hits.length) { count.textContent = "no match"; draw(); return; }
      hit = (hit + (event.shiftKey ? -1 : 1) + hits.length) % hits.length;
      count.textContent = `${(hit + 1).toLocaleString()} of ${hits.length.toLocaleString()}`;
      goToLine(hits[hit], 1 / 3);
    });

    return { box, find, count, draw, goTo: (block) => goToLine(block.start) };
  }
}
