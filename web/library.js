// Saved searches, table templates, and the search history, kept in this
// browser (localStorage) and moved between browsers and people as a JSON
// file. The server stays read-only. Loaded before app.js; uses the helpers
// of app.js and search.js at call time.
"use strict";

const libraryKey = "zmine.library";
const historyLimit = 200;

function emptyLibrary() {
  return { version: 1, searches: [], tables: [], history: [], queries: [], sqlHistory: [] };
}

function loadLibrary() {
  try {
    const raw = localStorage.getItem(libraryKey);
    const data = raw ? JSON.parse(raw) : null;
    if (data && Array.isArray(data.searches)) return { ...emptyLibrary(), ...data };
  } catch { /* fall through */ }
  return emptyLibrary();
}

function saveLibrary(library) {
  try {
    localStorage.setItem(libraryKey, JSON.stringify(library));
    return true;
  } catch {
    toast("This browser did not keep it (private window or full storage)");
    return false;
  }
}

function newId() {
  return Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
}

// A one-line description of a search for lists.
function describeSearch(state) {
  const parts = [];
  if (state.text) parts.push(`“${state.text}”`);
  for (const r of state.refinements || []) parts.push(refinementLabel(r));
  if (state.advanced) {
    const rows = state.advanced.rows.filter(rowUsed);
    const join = state.advanced.logic === "or" ? " or " : " and ";
    parts.push(rows.map((row) => `${row.negation ? "not " : ""}${attributeLabel(row.attribute)} ${operatorLabels[row.operator] || row.operator}${row.operator === "exists" ? "" : " " + row.value}`).join(join));
  }
  return parts.join(" · ") || "Every entry";
}

// The parts of a search worth keeping: what it finds and how it shows it.
function searchKey(state) {
  return searchHash({ ...state, offset: 0 });
}

// Called after each search runs.
function recordHistory(state, total) {
  const library = loadLibrary();
  const hash = searchKey(state);
  library.history = library.history.filter((h) => h.hash !== hash);
  library.history.unshift({ hash, label: describeSearch(state), page: state.page, total, at: new Date().toISOString() });
  library.history.length = Math.min(library.history.length, historyLimit);
  try { localStorage.setItem(libraryKey, JSON.stringify(library)); } catch { /* history is a convenience */ }
}

// The "Saved" menu beside results: save this search, open a saved one.
function savedMenu(state) {
  const library = loadLibrary();
  const name = h("input", { type: "text", placeholder: "Name this search", value: describeSearch(state).slice(0, 60), "aria-label": "Name of the saved search" });
  const save = () => {
    const lib = loadLibrary();
    lib.searches.unshift({ id: newId(), name: name.value.trim() || describeSearch(state), hash: searchKey(state), page: state.page, label: describeSearch(state), at: new Date().toISOString() });
    if (saveLibrary(lib)) toast("Saved the search");
    name.closest("details").open = false;
  };
  name.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); save(); } });
  return h("details", { class: "menu saved-menu" },
    h("summary", { title: "Save this search, or open a saved one", "aria-label": "Saved searches" }, icon("bookmark")),
    h("div", { class: "menu-panel wide" },
      h("div", { class: "row-form" }, name, h("button", { type: "button", class: "primary", onclick: save }, "Save")),
      library.searches.length ? h("ul", { class: "menu-list" }, library.searches.slice(0, 12).map((s) =>
        h("li", {}, h("a", { href: s.hash, title: s.label }, s.name)))) : h("p", { class: "muted small" }, "No saved searches yet."),
      h("a", { class: "small", href: "#/library" }, "All saved searches, templates, and history →")));
}

// Table templates in the Columns menu: save the columns, apply one.
function tableTemplates(state, go) {
  const library = loadLibrary();
  const name = h("input", { type: "text", placeholder: "Template name", "aria-label": "Name of the table template" });
  const save = () => {
    const lib = loadLibrary();
    lib.tables.unshift({ id: newId(), name: name.value.trim() || `${state.columns.length} columns`, columns: [...state.columns], hidden: [...(state.hidden || [])], at: new Date().toISOString() });
    if (saveLibrary(lib)) toast("Saved the table template");
    go({ ...state });
  };
  name.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); save(); } });
  return h("div", { class: "templates" },
    h("div", { class: "muted small" }, "Table templates"),
    library.tables.length ? h("ul", { class: "menu-list" }, library.tables.map((t) => h("li", {},
      h("button", { type: "button", class: "link", title: t.columns.map(attributeLabel).join(", "), onclick: () => go({ ...state, columns: t.columns.filter((c) => attributeInfo(c)), hidden: t.hidden || [] }) }, t.name)))) : null,
    h("div", { class: "row-form" }, name, h("button", { type: "button", onclick: save }, "Save columns")));
}

// ---- The Library page ------------------------------------------------------

function when(iso) {
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? "" : d.toLocaleString();
}

function renderLibrary() {
  const library = loadLibrary();
  const redraw = () => renderLibrary();
  const update = (change) => { const lib = loadLibrary(); change(lib); saveLibrary(lib); redraw(); };
  const fileInput = h("input", { type: "file", accept: "application/json,.json", hidden: true });
  fileInput.addEventListener("change", async () => {
    const file = fileInput.files[0];
    if (!file) return;
    try {
      const data = JSON.parse(await file.text());
      if (!data || !Array.isArray(data.searches)) throw new Error("not a zmine library file");
      update((lib) => {
        const known = new Set(lib.searches.map((s) => s.hash + s.name));
        for (const s of data.searches) if (!known.has(s.hash + s.name)) lib.searches.push({ ...s, id: newId() });
        const tables = new Set(lib.tables.map((t) => t.name + t.columns.join()));
        for (const t of data.tables || []) if (!tables.has(t.name + t.columns.join())) lib.tables.push({ ...t, id: newId() });
        const queries = new Set(lib.queries.map((q) => q.name + q.sql));
        for (const q of data.queries || []) if (!queries.has(q.name + q.sql)) lib.queries.push({ ...q, id: newId() });
      });
      // Settings come along only where none were set here.
      if (data.settings && localStorage.getItem(settingsKey) === null) storeSettings({ ...loadSettings(), ...data.settings });
      toast(`Imported ${data.searches.length} searches, ${(data.tables || []).length} templates, and ${(data.queries || []).length} queries`);
    } catch (error) {
      toast(`Could not import: ${error.message}`);
    }
  });
  const exportFile = () => {
    const { searches, tables, queries } = loadLibrary();
    saveBlob(new Blob([JSON.stringify({ version: 1, kind: "zmine library", exported: new Date().toISOString(), searches, tables, queries, settings: loadSettings() }, null, 2)], { type: "application/json" }),
      `zmine-library-${new Date().toISOString().slice(0, 10)}.json`);
  };
  const asSql = async (hash) => {
    const [path, query = ""] = hash.replace(/^#\/?/, "").split("?");
    try {
      pendingSql = await searchSql(parseState(new URLSearchParams(query), path), path === "advanced");
      location.hash = "#/sql";
    } catch (error) {
      toast(error.message);
    }
  };
  const rename = (id) => {
    const s = loadLibrary().searches.find((x) => x.id === id);
    const name = window.prompt("Name", s ? s.name : "");
    if (name !== null) update((lib) => { const x = lib.searches.find((y) => y.id === id); if (x) x.name = name.trim() || x.name; });
  };
  show(
    h("div", { class: "page-head" }, h("h1", {}, "Library"), h("span", { class: "spacer" }),
      h("button", { type: "button", onclick: exportFile }, "Export as JSON"),
      h("button", { type: "button", onclick: () => fileInput.click() }, "Import JSON"), fileInput),
    h("p", { class: "sub" }, "Kept in this browser",
      help("Saved searches, table templates, SQL queries, and your history live in this browser only. Export them as a JSON file to keep them or share them; importing adds to what is here.")),
    section(`Saved searches (${library.searches.length})`,
      library.searches.length ? grid(library.searches, [
        ["Name", (s) => h("a", { href: s.hash }, s.name)],
        ["Search", (s) => h("span", { class: "small muted" }, s.label)],
        ["Saved", (s) => h("span", { class: "small nowrap" }, when(s.at))],
        ["", (s) => h("div", { class: "item-actions" },
          h("button", { type: "button", class: "link", onclick: () => asSql(s.hash) }, "As SQL"),
          h("button", { type: "button", class: "link", onclick: () => rename(s.id) }, "Rename"),
          h("button", { type: "button", class: "link", onclick: () => update((lib) => { lib.searches = lib.searches.filter((x) => x.id !== s.id); }) }, "Delete"))],
      ]) : h("p", { class: "muted" }, "Save a search with the Saved menu beside its results.")),
    section(`Table templates (${library.tables.length})`,
      library.tables.length ? grid(library.tables, [
        ["Name", (t) => t.name],
        ["Columns", (t) => h("span", { class: "small" }, t.columns.map(attributeLabel).join(", "))],
        ["", (t) => h("div", { class: "item-actions" },
          h("a", { href: searchHash({ page: "search", view: "table", columns: t.columns, hidden: t.hidden }) }, "Use"),
          h("button", { type: "button", class: "link", onclick: () => update((lib) => { lib.tables = lib.tables.filter((x) => x.id !== t.id); }) }, "Delete"))],
      ]) : h("p", { class: "muted" }, "Save the columns of a results table from its Columns menu.")),
    section(`SQL queries (${library.queries.length})`,
      library.queries.length ? grid(library.queries, [
        ["Name", (q) => h("a", { href: "#/sql", onclick: () => { pendingSql = q.sql; } }, q.name)],
        ["SQL", (q) => h("span", { class: "mono small" }, q.sql.replace(/\s+/g, " ").slice(0, 120))],
        ["Saved", (q) => h("span", { class: "small nowrap" }, when(q.at))],
        ["", (q) => h("div", { class: "item-actions" },
          h("button", { type: "button", class: "link", onclick: () => update((lib) => { lib.queries = lib.queries.filter((x) => x.id !== q.id); }) }, "Delete"))],
      ]) : h("p", { class: "muted" }, "Save a query from the Saved menu of the SQL page.")),
    section(`SQL history (${library.sqlHistory.length})`,
      library.sqlHistory.length ? [
        h("p", {}, h("button", { type: "button", class: "link", onclick: () => update((lib) => { lib.sqlHistory = []; }) }, "Clear the SQL history")),
        grid(library.sqlHistory, [
          ["When", (x) => h("span", { class: "small nowrap" }, when(x.at))],
          ["SQL", (x) => h("a", { href: "#/sql", class: "mono small", onclick: () => { pendingSql = x.sql; } }, x.sql.replace(/\s+/g, " ").slice(0, 120))],
          ["Rows", (x) => count(x.rows), true],
          ["ms", (x) => count(x.ms), true],
        ]),
      ] : h("p", { class: "muted" }, "Statements you run on the SQL page are listed here, the last 100.")),
    section(`History (${library.history.length})`,
      library.history.length ? [
        h("p", {}, h("button", { type: "button", class: "link", onclick: () => update((lib) => { lib.history = []; }) }, "Clear the history")),
        grid(library.history, [
          ["When", (x) => h("span", { class: "small nowrap" }, when(x.at))],
          ["Search", (x) => h("a", { href: x.hash }, x.label)],
          ["Page", (x) => x.page === "advanced" ? "Advanced" : "Search"],
          ["Entries", (x) => count(x.total), true],
        ]),
      ] : h("p", { class: "muted" }, "Searches you run are listed here, the last 200.")));
  document.title = "Library · zmine";
}
