// The mmCIF categories this database loaded, with what the PDBx/mmCIF
// dictionary says about them and their items: a list to browse or search by
// name or meaning, and a page per category with its items, from which an
// item can be searched on or added to the results table. Loaded before
// app.js, whose helpers it uses at call time.
"use strict";

let schemaTables = null;

async function loadSchemaTables() {
  if (!schemaTables) {
    const schema = await api("/api/schema");
    schemaTables = new Map(schema.tables.map((t) => [t.name, t]));
  }
  return schemaTables;
}

// The loaded categories, from the attribute listing: [name, items, keys].
function loadedCategories() {
  return catalogCategories.map(([name, items, keys]) => ({ name, items, keys: keys || [] }));
}

function bytes(n) {
  if (!present(n)) return null;
  const units = ["B", "KB", "MB", "GB", "TB"];
  let v = Number(n);
  let i = 0;
  while (v >= 1000 && i < units.length - 1) { v /= 1000; i += 1; }
  return `${v.toFixed(i === 0 ? 0 : 1)} ${units[i]}`;
}

function firstSentence(text) {
  const t = String(text || "");
  const end = t.search(/\.\s/);
  return end > 0 ? t.slice(0, end + 1) : t;
}

async function renderCategories(params) {
  const query = params.get("q") || "";
  const sort = params.get("sort") || "name";
  show(h("p", { class: "muted" }, "Loading the dictionary…"));
  let tables;
  try {
    [tables] = await Promise.all([loadSchemaTables(), loadDictionary()]);
  } catch (error) {
    return showError(error);
  }
  const categories = loadedCategories().map((c) => {
    const d = (dictionary && dictionary[c.name]) || { description: "", items: {} };
    const t = tables.get(c.name) || {};
    return { ...c, description: d.description, dict: d.items, rows: t.estimated_rows, bytes: t.bytes };
  });
  const go = (q, s) => {
    const p = new URLSearchParams();
    if (q) p.set("q", q);
    if (s && s !== "name") p.set("sort", s);
    const hash = "#/categories" + (p.toString() ? "?" + p : "");
    if (location.hash !== hash) location.hash = hash;
  };
  const input = h("input", {
    type: "search", class: "search-input", value: query,
    placeholder: "Find a category or item by name or meaning: resolution, crystal, ligand, author…",
    "aria-label": "Find a category or item",
  });
  let timer = null;
  input.addEventListener("input", () => { clearTimeout(timer); timer = setTimeout(() => go(input.value.trim(), sort), 250); });
  const terms = query.toLowerCase().split(/\s+/).filter(Boolean);
  const matches = (text) => terms.every((t) => text.includes(t));
  const shownCategories = terms.length
    ? categories.filter((c) => matches(`${c.name.replace(/_/g, " ")} ${c.name} ${c.description}`.toLowerCase()))
    : categories;
  shownCategories.sort((a, b) => sort === "rows" ? (b.rows || 0) - (a.rows || 0)
    : sort === "size" ? (b.bytes || 0) - (a.bytes || 0) : a.name.localeCompare(b.name));
  const items = terms.length
    ? categories.flatMap((c) => c.items.map(([column, kind]) => ({ category: c.name, column, kind, d: c.dict[column] || {} })))
      .filter((it) => matches(`${it.category} ${it.column.replace(/_/g, " ")} ${it.column} ${attributeLabel(`${it.category}.${it.column}`)} ${it.d.description || ""}`.toLowerCase()))
    : [];
  const link = (name) => h("a", { class: "mono", href: "#/categories/" + encodeURIComponent(name) }, name);
  show(
    h("h1", {}, "mmCIF Categories"),
    h("p", { class: "sub" }, `${categories.length} categories loaded`,
      help("Each category is a table of the same name. Descriptions come from the PDBx/mmCIF dictionary; rows and sizes are PostgreSQL's estimates.")),
    h("form", { class: "search-box", onsubmit: (e) => { e.preventDefault(); go(input.value.trim(), sort); } },
      h("div", { class: "search-row" }, input)),
    items.length ? section(`Items (${items.length.toLocaleString()})`,
      grid(items.slice(0, 60), [
        ["Item", (it) => h("span", {}, link(it.category), h("span", { class: "mono" }, "." + it.column))],
        ["Kind", (it) => it.kind],
        ["Description", (it) => h("span", { class: "small" }, firstSentence(it.d.description))],
      ]),
      items.length > 60 ? h("p", { class: "muted small" }, `${items.length - 60} more; add a word to narrow.`) : null) : null,
    section(`Categories (${shownCategories.length})`,
      h("div", { class: "results-head" }, h("span", { class: "spacer" }),
        h("label", { class: "muted small" }, "Sort by ",
          h("select", { onchange: (e) => go(query, e.target.value) },
            [["name", "Name"], ["rows", "Rows"], ["size", "Size"]].map(([v, l]) => h("option", { value: v, selected: v === sort }, l))))),
      grid(shownCategories, [
        ["Category", (c) => link(c.name)],
        ["Description", (c) => h("span", { class: "small" }, firstSentence(c.description))],
        ["Items", (c) => c.items.length, true],
        ["Rows", (c) => count(c.rows), true],
        ["Size", (c) => bytes(c.bytes), true],
      ])));
  document.title = "Categories · zmine";
  if (query) { input.focus(); input.setSelectionRange(query.length, query.length); }
}

async function renderCategoryInfo(name) {
  show(h("p", { class: "muted" }, "Loading…"));
  let tables;
  try {
    [tables] = await Promise.all([loadSchemaTables(), loadDictionary()]);
  } catch (error) {
    return showError(error);
  }
  const c = loadedCategories().find((x) => x.name === name);
  if (!c) return showError(new Error(`The category ${name} is not loaded in this database.`));
  const d = (dictionary && dictionary[name]) || { description: "", items: {} };
  const t = tables.get(name) || {};
  const one = c.items.length && c.items[0][2];
  // An advanced search for entries that have the item, to refine from there.
  const searchItem = (column) => {
    location.hash = searchHash({ page: "advanced", advanced: { logic: "and", rows: [{ attribute: `${name}.${column}`, operator: "exists" }] } });
  };
  const addColumn = (column) => {
    location.hash = searchHash({ page: "search", view: "table", columns: [...defaultColumns, `${name}.${column}`] });
  };
  show(
    h("p", { class: "small" }, h("a", { href: "#/categories" }, "← All categories")),
    h("h1", { class: "mono" }, name),
    h("p", {}, d.description || h("span", { class: "muted" }, "The dictionary has no description.")),
    h("div", { class: "content-stats" },
      stat("Items", c.items.length),
      stat("Rows (estimate)", count(t.estimated_rows)),
      stat("Size", bytes(t.bytes)),
      stat("Rows per entry", one ? "one at most" : "any number")),
    h("div", { class: "entry-links" },
      h("a", {
        href: "#/sql",
        onclick: () => { pendingSql = `select *\nfrom "${name}"\nlimit 100`; },
      }, "Open in the SQL console")),
    section("Items",
      grid(c.items.map(([column, kind]) => ({ column, kind, d: d.items[column] || {} })), [
        ["Item", (it) => h("span", {},
          h("span", { class: "mono" }, it.column),
          c.keys.includes(it.column) ? h("span", { class: "tag key-tag", title: "Part of the category's key" }, "key") : null,
          attributeLabel(`${name}.${it.column}`) !== `${name}.${it.column}` ? h("div", { class: "muted small" }, attributeLabel(`${name}.${it.column}`)) : null)],
        ["Kind", (it) => h("span", { class: "small" }, it.kind, it.d.units ? h("div", { class: "muted" }, it.d.units) : null)],
        ["Description", (it) => h("div", { class: "small" },
          it.d.description || h("span", { class: "muted" }, "—"),
          it.d.values ? h("details", {}, h("summary", { class: "small" }, `${it.d.values.length} allowed values`),
            h("div", { class: "tags" }, it.d.values.map((v) => h("span", { class: "tag" }, v)))) : null)],
        ["", (it) => h("div", { class: "item-actions" },
          h("button", { type: "button", class: "link", onclick: () => searchItem(it.column) }, "Find entries"),
          h("button", { type: "button", class: "link", onclick: () => addColumn(it.column) }, "Show as column"))],
      ])));
  document.title = `${name} · zmine`;
}
