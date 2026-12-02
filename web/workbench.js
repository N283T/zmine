// The SQL page: a small workbench for one read-only statement at a time.
// A tree of the schemas, tables, and columns the console can read; query
// tabs in a CodeMirror editor that completes table and column names; the
// result as a grid to sort and filter, with per-column statistics, a chart,
// and the execution plan; saved queries and a history in the Library. Tabs,
// saved queries, and history are kept in this browser. CodeMirror is loaded
// only on this page. Loaded before app.js; uses its helpers at call time.
"use strict";

const codemirrorBase = "/vendor/codemirror-6.0.2/";
let codemirrorLoading = null;

function loadCodeMirror() {
  if (!codemirrorLoading) {
    codemirrorLoading = new Promise((resolve, reject) => {
      const script = h("script", { src: codemirrorBase + "codemirror.js" });
      script.addEventListener("load", () => resolve(window.CM));
      script.addEventListener("error", () => { codemirrorLoading = null; reject(new Error("The editor could not be loaded")); });
      document.head.append(script);
    });
  }
  return codemirrorLoading;
}

const sqlExamples = [
  ["Entries per method", "select method, count(*) as entries\nfrom exptl\ngroup by method\norder by entries desc"],
  ["Resolution by year", "select extract(year from h.initial_release) as year,\n       count(*) as entries,\n       round(percentile_cont(0.5) within group (order by r.ls_d_res_high)::numeric, 2) as median_resolution\nfrom (select pdbid, min(revision_date) as initial_release\n      from pdbx_audit_revision_history group by pdbid) h\njoin refine r on r.pdbid = h.pdbid\ngroup by 1\norder by 1"],
  ["Largest assemblies", "select pdbid, assembly_id, chain_count, atom_count\nfrom zmine_assembly_summary\norder by atom_count desc nulls last\nlimit 20"],
  ["Most frequent ligands", "select comp_id, count(distinct pdbid) as entries\nfrom pdbx_entity_nonpoly\nwhere comp_id not in ('HOH', 'DOD')\ngroup by comp_id\norder by entries desc\nlimit 30"],
];

// ---- Tabs, kept in this browser ---------------------------------------------------

const sqlTabsKey = "zmine.sqlTabs";

function loadTabs() {
  try {
    const data = JSON.parse(localStorage.getItem(sqlTabsKey));
    if (data && Array.isArray(data.tabs) && data.tabs.length) return data;
  } catch { /* fall through */ }
  // The single statement the first console kept.
  let old = null;
  try { old = localStorage.getItem("zmine.sql"); } catch { /* none */ }
  const id = newId();
  return { active: id, tabs: [{ id, name: "Query 1", sql: old || sqlExamples[0][1] }] };
}

function storeTabs(data) {
  try { localStorage.setItem(sqlTabsKey, JSON.stringify(data)); } catch { /* storage unavailable */ }
}

function recordSqlHistory(sql, rows, ms) {
  const library = loadLibrary();
  library.sqlHistory = (library.sqlHistory || []).filter((x) => x.sql !== sql);
  library.sqlHistory.unshift({ sql, rows, ms, at: new Date().toISOString() });
  library.sqlHistory.length = Math.min(library.sqlHistory.length, 100);
  try { localStorage.setItem(libraryKey, JSON.stringify(library)); } catch { /* a convenience */ }
}

// ---- The schema tree ----------------------------------------------------------------

let sqlCatalog = null;

async function loadSqlCatalog() {
  if (!sqlCatalog) sqlCatalog = await api("/api/sql/catalog");
  return sqlCatalog;
}

function quoteIdent(name) {
  return /^[a-z_][a-z0-9_]*$/.test(name) ? name : `"${name.replace(/"/g, '""')}"`;
}

function schemaTree(catalog, actions) {
  const filter = h("input", { type: "search", class: "tree-filter", placeholder: "Filter tables and columns", "aria-label": "Filter tables and columns" });
  const list = h("div", { class: "tree-list" });
  const open = new Set();
  const draw = () => {
    const q = filter.value.trim().toLowerCase();
    list.replaceChildren(...catalog.schemas.map((schema) => {
      const current = schema.name === catalog.current;
      const tables = schema.tables.filter((t) => !q || t.name.includes(q) || t.columns.some(([c]) => c.includes(q)));
      if (!tables.length) return null;
      return h("details", { class: "tree-schema", open: current || !!q },
        h("summary", {}, h("span", { class: "mono" }, schema.name), h("span", { class: "muted small" }, ` ${tables.length}`)),
        tables.map((t) => {
          const qualified = current ? quoteIdent(t.name) : `${quoteIdent(schema.name)}.${quoteIdent(t.name)}`;
          const d = dictionary && dictionary[t.name];
          const columns = q && !t.name.includes(q) ? t.columns.filter(([c]) => c.includes(q)) : t.columns;
          const node = h("details", { class: "tree-table", open: open.has(qualified) || (!!q && !t.name.includes(q)) },
            h("summary", { title: (d && d.description) || t.description || "" },
              h("span", { class: "mono tree-name", ondblclick: (e) => { e.preventDefault(); actions.insert(qualified); } }, t.name),
              t.kind !== "table" ? h("span", { class: "tag key-tag" }, t.kind === "view" ? "view" : "mview") : null,
              h("span", { class: "muted small tree-rows" }, t.rows ? count(t.rows) : ""),
              h("button", { type: "button", class: "link small tree-action", title: `select * from ${qualified} limit 100, in a new tab`, onclick: (e) => { e.preventDefault(); actions.preview(qualified); } }, "100 rows")),
            h("ul", {}, columns.map(([name, type, key]) => h("li", {},
              h("button", { type: "button", class: "link mono", title: `Insert ${name}${(d && d.items && d.items[name] && d.items[name].description) ? "\n" + d.items[name].description : ""}`, onclick: () => actions.insert(quoteIdent(name)) }, name),
              key ? h("span", { class: "tag key-tag", title: "Part of the primary key" }, "key") : null,
              h("span", { class: "muted small mono" }, ` ${type}`)))));
          node.addEventListener("toggle", () => { if (node.open) open.add(qualified); else open.delete(qualified); });
          return node;
        }));
    }).filter(Boolean));
  };
  let timer = null;
  filter.addEventListener("input", () => { clearTimeout(timer); timer = setTimeout(draw, 150); });
  draw();
  return h("aside", { class: "sql-tree panel" }, filter, list);
}

// ---- The editor -------------------------------------------------------------------

function editorTheme(CM) {
  return [
    CM.EditorView.theme({
      "&": { backgroundColor: "var(--panel)", color: "var(--text)", fontSize: "0.9375rem", border: "1px solid var(--line-2)" },
      "&.cm-focused": { outline: "1px solid var(--accent)" },
      ".cm-content": { fontFamily: "var(--mono)", caretColor: "var(--accent)", minHeight: "180px" },
      ".cm-gutters": { backgroundColor: "var(--panel-2)", color: "var(--muted)", border: "none" },
      ".cm-activeLine, .cm-activeLineGutter": { backgroundColor: "color-mix(in srgb, var(--accent) 7%, transparent)" },
      ".cm-cursor": { borderLeftColor: "var(--accent)" },
      ".cm-selectionBackground, &.cm-focused .cm-selectionBackground, ::selection": { backgroundColor: "color-mix(in srgb, var(--accent) 30%, transparent) !important" },
      ".cm-tooltip": { backgroundColor: "var(--panel-2)", color: "var(--text)", border: "1px solid var(--line-2)" },
      ".cm-tooltip-autocomplete ul li[aria-selected]": { backgroundColor: "var(--accent)", color: "var(--on-accent)" },
      ".cm-matchingBracket": { backgroundColor: "color-mix(in srgb, var(--accent) 25%, transparent)" },
      ".cm-scroller": { maxHeight: "50vh" },
    }),
    CM.syntaxHighlighting(CM.HighlightStyle.define([
      { tag: CM.tags.keyword, color: "var(--accent-ink)", fontWeight: "600" },
      { tag: [CM.tags.string, CM.tags.special(CM.tags.string)], color: "#7bc96f" },
      { tag: [CM.tags.number, CM.tags.bool, CM.tags.null], color: "#4fa3e0" },
      { tag: [CM.tags.lineComment, CM.tags.blockComment], color: "var(--muted)", fontStyle: "italic" },
      { tag: [CM.tags.typeName, CM.tags.standard(CM.tags.name)], color: "#c77dba" },
      { tag: CM.tags.operator, color: "var(--muted)" },
    ])),
  ];
}

// The tables and columns of the catalog as lang-sql's completion schema:
// the current schema's tables unqualified, the others under their schema.
function completionSchema(catalog) {
  const schema = {};
  for (const s of catalog.schemas) {
    for (const t of s.tables) {
      const columns = t.columns.map(([name, type]) => ({ label: name, type: "property", detail: type }));
      if (s.name === catalog.current) schema[t.name] = columns;
      schema[`${s.name}.${t.name}`] = columns;
    }
  }
  return schema;
}

// ---- Results ----------------------------------------------------------------------

function cellText(v) {
  return v === null || v === undefined ? "" : typeof v === "object" ? JSON.stringify(v) : String(v);
}

function compareValues(a, b) {
  if (a === null || a === undefined) return b === null || b === undefined ? 0 : 1;
  if (b === null || b === undefined) return -1;
  if (typeof a === "number" && typeof b === "number") return a - b;
  return String(a).localeCompare(String(b), undefined, { numeric: true });
}

function resultGrid(data) {
  if (data.columns.length === 0) return h("p", { class: "muted" }, "The statement returned no columns.");
  let order = null; // [column, direction]
  let filterText = "";
  const filter = h("input", { type: "search", placeholder: "Filter the rows", "aria-label": "Filter the rows" });
  const note = h("span", { class: "muted small" });
  const box = h("div", {});
  const pdbColumn = data.columns.findIndex((c) => c.name === "pdbid");
  const draw = () => {
    let rows = data.rows;
    if (filterText) {
      const q = filterText.toLowerCase();
      rows = rows.filter((row) => row.some((v) => cellText(v).toLowerCase().includes(q)));
    }
    if (order) {
      const [i, dir] = order;
      rows = [...rows].sort((a, b) => dir * compareValues(a[i], b[i]) || (a[i] === null ? 0 : 0));
    }
    note.textContent = filterText ? `${rows.length.toLocaleString()} of ${data.rows.length.toLocaleString()} rows` : "";
    const shown = rows.slice(0, 2000);
    box.replaceChildren(framed(h("table", { class: "sql-grid" },
      h("thead", {}, h("tr", {}, data.columns.map((c, i) => h("th", { class: isNumeric(c.type) ? "num" : null, title: c.type },
        h("button", { type: "button", class: order && order[0] === i ? "sort on" : "sort", onclick: () => {
          order = order && order[0] === i ? (order[1] === 1 ? [i, -1] : null) : [i, 1];
          draw();
        } }, c.name, order && order[0] === i ? (order[1] === 1 ? " ▲" : " ▼") : ""))))),
      h("tbody", {}, shown.map((row) => h("tr", {}, row.map((v, i) => {
        const cell = h("td", { class: isNumeric(data.columns[i].type) ? "num cell" : "cell" },
          i === pdbColumn && typeof v === "string" ? entryLink(v) : value(v));
        if (typeof v === "string" && v.length > 60) cell.title = v;
        return cell;
      })))))),
    ...(rows.length > shown.length ? [h("p", { class: "muted small" }, `The first ${shown.length.toLocaleString()} rows are shown; filter or sort to see others, or download CSV.`)] : []));
  };
  let timer = null;
  filter.addEventListener("input", () => { clearTimeout(timer); timer = setTimeout(() => { filterText = filter.value.trim(); draw(); }, 150); });
  draw();
  return h("div", {}, h("div", { class: "sql-bar" }, filter, note), box);
}

// Per column, over the rows returned: values, NULLs, distinct values, and
// for numbers the least, greatest, mean, and median; for others the most
// frequent values.
function columnStats(data) {
  const stats = data.columns.map((c, i) => {
    const values = data.rows.map((r) => r[i]);
    const present = values.filter((v) => v !== null && v !== undefined);
    const counts = new Map();
    for (const v of present) { const k = cellText(v); counts.set(k, (counts.get(k) || 0) + 1); }
    const numbers = present.filter((v) => typeof v === "number").sort((a, b) => a - b);
    const numeric = numbers.length && numbers.length === present.length;
    const top = [...counts.entries()].sort((a, b) => b[1] - a[1]).slice(0, 5);
    const fmt = (x) => String(Number(Number(x).toPrecision(6)));
    return {
      name: c.name, type: c.type, values: present.length, nulls: values.length - present.length, distinct: counts.size,
      min: numeric ? fmt(numbers[0]) : null, max: numeric ? fmt(numbers[numbers.length - 1]) : null,
      mean: numeric ? fmt(numbers.reduce((a, b) => a + b, 0) / numbers.length) : null,
      median: numeric ? fmt(numbers.length % 2 ? numbers[(numbers.length - 1) / 2] : (numbers[numbers.length / 2 - 1] + numbers[numbers.length / 2]) / 2) : null,
      top: numeric ? null : top,
    };
  });
  return h("div", {},
    h("p", { class: "muted small" }, `Over the ${data.rows.length.toLocaleString()} rows returned${data.truncated ? " (the result was cut; download CSV for all)" : ""}.`),
    framed(h("table", { class: "sql-grid" },
      h("thead", {}, h("tr", {}, ["Column", "Type", "Values", "NULL", "Distinct", "Least", "Greatest", "Mean", "Median", "Most frequent"].map((x) => h("th", {}, x)))),
      h("tbody", {}, stats.map((s) => h("tr", {},
        h("td", { class: "mono" }, s.name), h("td", { class: "mono muted small" }, s.type),
        h("td", { class: "num" }, s.values.toLocaleString()), h("td", { class: "num" }, s.nulls.toLocaleString()),
        h("td", { class: "num" }, s.distinct.toLocaleString()),
        h("td", { class: "num" }, s.min ?? "—"), h("td", { class: "num" }, s.max ?? "—"),
        h("td", { class: "num" }, s.mean ?? "—"), h("td", { class: "num" }, s.median ?? "—"),
        h("td", { class: "small" }, s.top ? s.top.map(([v, n]) => `${v.slice(0, 30) || "''"} (${n})`).join(", ") : "—")))))));
}

// A chart of the result: bars of a value per label, a histogram of one
// number, a scatter of two, or a line of a number over an ordered column.
function resultChart(data) {
  const cols = data.columns.map((c, i) => ({ ...c, i, numeric: isNumeric(c.type) || data.rows.every((r) => r[i] === null || typeof r[i] === "number") }));
  const numeric = cols.filter((c) => c.numeric);
  const firstText = cols.find((c) => !c.numeric);
  let kind = firstText && numeric.length ? "bar" : numeric.length >= 2 ? "scatter" : numeric.length ? "histogram" : "bar";
  let x = (kind === "bar" ? firstText || cols[0] : numeric[0] || cols[0]).i;
  let y = kind === "bar" ? (numeric[0] ? numeric[0].i : -1) : kind === "scatter" ? numeric[1].i : -1;
  const plot = h("div", { class: "chart" });
  const pick = (label, current, options, onChange) => h("label", { class: "muted small" }, label, " ",
    h("select", { onchange: (e) => { onChange(e.target.value); draw(); } }, options.map(([v, l]) => h("option", { value: v, selected: String(v) === String(current) }, l))));
  const tools = h("div", { class: "chart-tools" });
  const ns = "http://www.w3.org/2000/svg";
  const svg = (tag, attrs, ...kids) => {
    const el = document.createElementNS(ns, tag);
    for (const [k, v] of Object.entries(attrs || {})) el.setAttribute(k, v);
    for (const kid of kids.flat()) if (kid !== null && kid !== undefined) el.append(kid instanceof Node ? kid : document.createTextNode(String(kid)));
    return el;
  };
  const fmt = (v) => String(Number(Number(v).toPrecision(4)));
  function draw() {
    tools.replaceChildren(
      pick("Chart", kind, [["bar", "Bars"], ["line", "Line"], ["histogram", "Histogram"], ["scatter", "Scatter"]], (v) => { kind = v; }),
      pick(kind === "histogram" ? "Of" : "X", x, cols.map((c) => [c.i, c.name]), (v) => { x = Number(v); }),
      kind === "histogram" ? null : pick("Y", y, [[-1, kind === "scatter" ? "—" : "Row count"], ...numeric.map((c) => [c.i, c.name])], (v) => { y = Number(v); }));
    const width = 760; const height = 300; const pad = { l: 60, r: 10, t: 10, b: 70 };
    const W = width - pad.l - pad.r; const H = height - pad.t - pad.b;
    const parts = [];
    const axisY = (lo, hi) => {
      for (let i = 0; i <= 4; i++) {
        const v = lo + ((hi - lo) * i) / 4; const py = pad.t + H * (1 - i / 4);
        parts.push(svg("line", { x1: pad.l, x2: width - pad.r, y1: py, y2: py, class: "chart-grid" }),
          svg("text", { x: pad.l - 6, y: py + 4, "text-anchor": "end", class: "chart-count" }, fmt(v)));
      }
    };
    const rows = data.rows;
    if (kind === "scatter") {
      if (y < 0) { plot.replaceChildren(h("p", { class: "muted" }, "Choose a numeric Y.")); return; }
      const pts = rows.map((r) => [r[x], r[y]]).filter(([a, b]) => typeof a === "number" && typeof b === "number");
      if (!pts.length) { plot.replaceChildren(h("p", { class: "muted" }, "No rows with both numbers.")); return; }
      const [x0, x1] = [Math.min(...pts.map((p) => p[0])), Math.max(...pts.map((p) => p[0]))];
      const [y0, y1] = [Math.min(...pts.map((p) => p[1])), Math.max(...pts.map((p) => p[1]))];
      const sx = (v) => pad.l + (x1 > x0 ? ((v - x0) / (x1 - x0)) * W : W / 2);
      const sy = (v) => pad.t + H - (y1 > y0 ? ((v - y0) / (y1 - y0)) * H : H / 2);
      axisY(y0, y1);
      for (let i = 0; i <= 4; i++) parts.push(svg("text", { x: pad.l + (W * i) / 4, y: height - pad.b + 16, "text-anchor": "middle", class: "chart-label" }, fmt(x0 + ((x1 - x0) * i) / 4)));
      for (const [a, b] of pts.slice(0, 5000)) parts.push(svg("circle", { cx: sx(a), cy: sy(b), r: 2.2, class: "dot" }, svg("title", {}, `${fmt(a)}, ${fmt(b)}`)));
    } else {
      let bars;
      if (kind === "histogram") {
        const vals = rows.map((r) => r[x]).filter((v) => typeof v === "number");
        if (!vals.length) { plot.replaceChildren(h("p", { class: "muted" }, "The column has no numbers.")); return; }
        const lo = Math.min(...vals); const hi = Math.max(...vals); const n = 20; const step = (hi - lo) / n || 1;
        bars = Array.from({ length: n }, (_, i) => ({ label: `${fmt(lo + i * step)}–${fmt(lo + (i + 1) * step)}`, v: 0 }));
        for (const v of vals) bars[Math.min(n - 1, Math.floor((v - lo) / step))].v += 1;
      } else {
        const agg = new Map();
        for (const r of rows) {
          const k = cellText(r[x]);
          if (!agg.has(k)) agg.set(k, 0);
          agg.set(k, agg.get(k) + (y < 0 ? 1 : Number(r[y]) || 0));
        }
        bars = [...agg.entries()].map(([label, v]) => ({ label, v }));
        if (kind === "bar" && bars.length > 60) bars = bars.sort((a, b) => b.v - a.v).slice(0, 60);
      }
      const max = Math.max(...bars.map((b) => b.v), 0);
      const min = Math.min(...bars.map((b) => b.v), 0);
      axisY(min, max || 1);
      const bw = W / bars.length;
      const sy = (v) => pad.t + H - ((v - min) / ((max - min) || 1)) * H;
      const every = Math.ceil(bars.length / 16);
      bars.forEach((b, i) => {
        const px = pad.l + i * bw;
        if (i % every === 0) parts.push(svg("text", { x: px + bw / 2, y: height - pad.b + 14, "text-anchor": "end", transform: `rotate(-35 ${px + bw / 2} ${height - pad.b + 14})`, class: "chart-label" }, b.label.slice(0, 20) || "''"));
        if (kind !== "line") parts.push(svg("g", { class: "bar" }, svg("title", {}, `${b.label}: ${fmt(b.v)}`), svg("rect", { x: px + 1, y: sy(Math.max(0, b.v)), width: Math.max(1, bw - 2), height: Math.abs(sy(b.v) - sy(0)) })));
      });
      if (kind === "line") {
        parts.push(svg("polyline", { points: bars.map((b, i) => `${pad.l + i * bw + bw / 2},${sy(b.v)}`).join(" "), fill: "none", class: "line" }));
        bars.forEach((b, i) => parts.push(svg("circle", { cx: pad.l + i * bw + bw / 2, cy: sy(b.v), r: 2.5, class: "dot" }, svg("title", {}, `${b.label}: ${fmt(b.v)}`))));
      }
    }
    plot.replaceChildren(svg("svg", { viewBox: `0 0 ${width} ${height}`, class: "chart-svg", role: "img", "aria-label": "Chart of the result" }, parts));
  }
  draw();
  tools.append(help(`Over the ${data.rows.length.toLocaleString()} rows returned. Bars and lines sum Y per X, or count the rows.`));
  return h("div", {}, tools, plot);
}

// The plan of EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) as a tree, the nodes
// that took the most of the time marked.
function planView(plan) {
  const root = plan[0];
  const total = root["Execution Time"] || root.Plan["Actual Total Time"] || 1;
  const node = (p, depth) => {
    const self = Math.max(0, (p["Actual Total Time"] || 0) * (p["Actual Loops"] || 1) - (p.Plans || []).reduce((s, c) => s + (c["Actual Total Time"] || 0) * (c["Actual Loops"] || 1), 0));
    const share = Math.min(1, self / total);
    const target = [p["Relation Name"] && `on ${p.Schema ? p.Schema + "." : ""}${p["Relation Name"]}`, p["Index Name"] && `using ${p["Index Name"]}`, p["Join Type"] && `${p["Join Type"]} join`].filter(Boolean).join(" ");
    const detail = [p["Hash Cond"], p["Index Cond"], p["Merge Cond"], p.Filter && `filter ${p.Filter}`, p["Rows Removed by Filter"] && `${p["Rows Removed by Filter"].toLocaleString()} rows removed`].filter(Boolean).join(" · ");
    return h("li", {},
      h("div", { class: "plan-node", style: share > 0.05 ? `background: color-mix(in srgb, var(--accent) ${Math.round(share * 45)}%, transparent)` : null },
        h("strong", {}, p["Node Type"]), target ? h("span", { class: "mono small" }, " ", target) : null,
        h("span", { class: "muted small plan-figures" },
          `  rows ${(p["Actual Rows"] ?? "?").toLocaleString()} of ${(p["Plan Rows"] ?? "?").toLocaleString()} estimated`,
          p["Actual Loops"] > 1 ? ` × ${p["Actual Loops"].toLocaleString()} loops` : "",
          ` · ${self.toFixed(1)} ms here (${Math.round(share * 100)}%)`),
        detail ? h("div", { class: "mono small muted" }, detail) : null),
      p.Plans ? h("ul", {}, p.Plans.map((c) => node(c, depth + 1))) : null);
  };
  return h("div", {},
    h("p", { class: "small" }, `Planning ${(root["Planning Time"] || 0).toFixed(1)} ms · execution ${(root["Execution Time"] || 0).toFixed(1)} ms`,
      help("The shaded steps took the most time. A big gap between a step's rows and their estimate often explains a slow plan.")),
    h("ul", { class: "plan-tree" }, node(root.Plan, 0)));
}

// ---- The page -----------------------------------------------------------------------

async function renderSql() {
  const state = loadTabs();
  if (pendingSql) {
    const id = newId();
    state.tabs.push({ id, name: `Query ${state.tabs.length + 1}`, sql: pendingSql });
    state.active = id;
    pendingSql = null;
    storeTabs(state);
  }
  show(h("p", { class: "muted" }, "Loading the editor…"));
  let CM;
  let catalog;
  try {
    [CM, catalog] = await Promise.all([loadCodeMirror(), loadSqlCatalog(), loadDictionary().catch(() => null)]);
  } catch (error) {
    return showError(error);
  }
  const tab = () => state.tabs.find((t) => t.id === state.active) || state.tabs[0];
  const results = new Map(); // tab id -> {data, plan, view}
  const status = h("span", { class: "muted small" });
  const output = h("div", { class: "sql-output" });
  const tabBar = h("div", { class: "sql-tabs", role: "tablist" });
  const editorHost = h("div", { class: "sql-editor-host" });

  const view = new CM.EditorView({
    parent: editorHost,
    state: CM.EditorState.create({
      doc: tab().sql,
      extensions: [
        CM.keymap.of([
          { key: "Mod-Enter", run: () => { run(); return true; } },
          { key: "Shift-Mod-Enter", run: () => { explain(); return true; } },
          { key: "Mod-s", run: () => { saveQuery(); return true; } },
          CM.indentWithTab,
        ]),
        CM.basicSetup,
        CM.sql({ dialect: CM.PostgreSQL, schema: completionSchema(catalog), defaultSchema: catalog.current }),
        CM.placeholder("select pdbid, title from struct limit 10"),
        editorTheme(CM),
        CM.EditorView.updateListener.of((u) => {
          if (!u.docChanged) return;
          tab().sql = u.state.doc.toString();
          storeTabs(state);
        }),
      ],
    }),
  });
  const setDoc = (text) => view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: text } });
  const insert = (text) => {
    const { from, to } = view.state.selection.main;
    view.dispatch({ changes: { from, to, insert: text }, selection: { anchor: from + text.length } });
    view.focus();
  };
  const openTab = (sql, name) => {
    const id = newId();
    state.tabs.push({ id, name: name || `Query ${state.tabs.length + 1}`, sql });
    switchTab(id);
  };
  const switchTab = (id) => {
    state.active = id;
    storeTabs(state);
    setDoc(tab().sql);
    drawTabs();
    drawOutput();
    view.focus();
  };
  const drawTabs = () => {
    tabBar.replaceChildren(...state.tabs.map((t) => h("div", { class: t.id === state.active ? "sql-tab on" : "sql-tab", role: "tab", "aria-selected": String(t.id === state.active) },
      h("button", { type: "button", class: "sql-tab-name", title: "Double-click to rename", onclick: () => switchTab(t.id), ondblclick: () => {
        const name = window.prompt("Tab name", t.name);
        if (name && name.trim()) { t.name = name.trim(); storeTabs(state); drawTabs(); }
      } }, t.name),
      state.tabs.length > 1 ? h("button", { type: "button", class: "link small", title: "Close the tab", onclick: () => {
        state.tabs = state.tabs.filter((x) => x.id !== t.id);
        results.delete(t.id);
        if (state.active === t.id) switchTab(state.tabs[Math.max(0, state.tabs.length - 1)].id); else { storeTabs(state); drawTabs(); }
      } }, "×") : null)),
    iconButton("plus", "A new tab", () => openTab(""), { class: "bare sql-tab-add" }));
  };

  const post = async (sql, format) => {
    const response = await fetch("/api/sql", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ sql, format }) });
    if (!response.ok) {
      const data = await response.json().catch(() => null);
      throw (data && data.error) || { message: response.statusText };
    }
    return response;
  };
  const errorBox = (error, sql, offset = 0) => {
    const lines = [error.message];
    if (error.position) {
      const at = Math.min(error.position - 1 - offset, sql.length);
      if (at >= 0) {
        const start = sql.lastIndexOf("\n", at - 1) + 1;
        const end = sql.indexOf("\n", at);
        lines.push("", sql.slice(start, end === -1 ? sql.length : end), " ".repeat(at - start) + "^");
        view.dispatch({ selection: { anchor: Math.min(at, view.state.doc.length) } });
      }
    }
    if (error.hint) lines.push("", "Hint: " + error.hint);
    return h("p", { class: "error sql-error" }, lines.join("\n"));
  };
  const busy = (on, text) => { for (const b of [runButton, explainButton, csvButton]) b.disabled = on; status.textContent = text || ""; };

  async function run() {
    const sql = view.state.doc.toString();
    const id = state.active;
    busy(true, "Running…");
    try {
      const data = await (await post(sql, "json")).json();
      results.set(id, { data, view: (results.get(id) || {}).view || "rows" });
      recordSqlHistory(sql, data.row_count, data.elapsed_ms);
      busy(false);
    } catch (error) {
      results.set(id, { error: errorBox(error, sql) });
      busy(false);
    }
    drawOutput();
  }
  async function explain() {
    const sql = view.state.doc.toString().trim().replace(/;+\s*$/, "");
    const id = state.active;
    const prefix = "explain (analyze, buffers, format json) ";
    busy(true, "Running with EXPLAIN ANALYZE…");
    try {
      const data = await (await post(prefix + sql, "json")).json();
      const raw = data.rows[0][0];
      const plan = typeof raw === "string" ? JSON.parse(raw) : raw;
      results.set(id, { ...(results.get(id) || {}), error: null, plan, view: "plan" });
    } catch (error) {
      results.set(id, { error: errorBox(error, sql, prefix.length) });
    }
    busy(false);
    drawOutput();
  }
  async function download() {
    busy(true, "Preparing CSV…");
    try {
      const blob = await (await post(view.state.doc.toString(), "csv")).blob();
      saveBlob(blob, `${tab().name.replace(/[^\w.-]+/g, "-") || "zmine"}.csv`);
      busy(false, `CSV downloaded (${(blob.size / 1024).toFixed(1)} KiB)`);
    } catch (error) {
      busy(false);
      results.set(state.active, { error: errorBox(error, view.state.doc.toString()) });
      drawOutput();
    }
  }
  function saveQuery() {
    const name = window.prompt("Save the query as", tab().name);
    if (!name) return;
    const lib = loadLibrary();
    lib.queries = lib.queries || [];
    lib.queries.unshift({ id: newId(), name: name.trim(), sql: view.state.doc.toString(), at: new Date().toISOString() });
    if (saveLibrary(lib)) { tab().name = name.trim(); storeTabs(state); drawTabs(); toast("Saved the query in the Library"); }
  }
  function drawOutput() {
    const r = results.get(state.active);
    if (!r) { output.replaceChildren(); return; }
    if (r.error) { output.replaceChildren(r.error); return; }
    const tabs = [["rows", "Rows", !!r.data], ["columns", "Columns", !!r.data], ["chart", "Chart", !!r.data], ["plan", "Plan", !!r.plan]].filter((t) => t[2]);
    const current = tabs.some((t) => t[0] === r.view) ? r.view : tabs[0][0];
    const head = h("div", { class: "results-head" },
      r.data ? h("strong", {}, `${r.data.row_count.toLocaleString()} rows`) : null,
      r.data ? h("span", { class: "muted small" }, `${r.data.truncated ? ` (the first ${r.data.max_rows.toLocaleString()}; download CSV for all)` : ""} · ${r.data.elapsed_ms} ms`) : null,
      h("span", { class: "spacer" }),
      h("div", { class: "view-toggle", role: "group" }, tabs.map(([key, label]) => h("button", {
        type: "button", class: key === current ? "on" : null, onclick: () => { r.view = key; drawOutput(); },
      }, label))));
    const body = current === "rows" ? resultGrid(r.data) : current === "columns" ? columnStats(r.data)
      : current === "chart" ? resultChart(r.data) : planView(r.plan);
    output.replaceChildren(head, body);
  }

  const runButton = h("button", { class: "primary icon-button", type: "button", title: "Run (⌘/Ctrl+Enter)", onclick: () => run() }, icon("play", 14), "Run");
  const explainButton = iconButton("plan", "Explain: run with EXPLAIN ANALYZE and show where the time went (⌘/Ctrl+Shift+Enter)", () => explain(), { text: "Plan" });
  const csvButton = iconButton("download", "Download every row as CSV", () => download(), { text: "CSV" });
  const library = loadLibrary();
  const savedMenu = h("details", { class: "menu" },
    h("summary", { title: "Save this query, or open a saved or recent one", "aria-label": "Saved queries" }, icon("bookmark")),
    h("div", { class: "menu-panel wide" },
      h("button", { type: "button", class: "primary", onclick: (e) => { e.currentTarget.closest("details").open = false; saveQuery(); } }, "Save this query"),
      (library.queries || []).length
        ? h("ul", { class: "menu-list" }, library.queries.slice(0, 15).map((q) => h("li", {}, h("button", { type: "button", class: "link", title: q.sql, onclick: (e) => { e.currentTarget.closest("details").open = false; openTab(q.sql, q.name); } }, q.name))))
        : h("p", { class: "muted small" }, "No saved queries yet."),
      (library.sqlHistory || []).length ? [h("div", { class: "muted small" }, "Recent"),
        h("ul", { class: "menu-list" }, library.sqlHistory.slice(0, 8).map((q) => h("li", {}, h("button", { type: "button", class: "link mono small", title: q.sql, onclick: (e) => { e.currentTarget.closest("details").open = false; openTab(q.sql); } }, q.sql.replace(/\s+/g, " ").slice(0, 60)))))] : null,
      h("a", { class: "small", href: "#/library" }, "All saved queries and history →")));
  const examples = h("details", { class: "menu" },
    h("summary", {}, "Examples"),
    h("div", { class: "menu-panel wide" }, h("ul", { class: "menu-list" }, sqlExamples.map(([label, text]) => h("li", {},
      h("button", { type: "button", class: "link", onclick: (e) => { e.currentTarget.closest("details").open = false; openTab(text, label); } }, label))))));

  drawTabs();
  drawOutput();
  show(
    h("div", { class: "page-head" }, h("h1", {}, "SQL"), h("span", { class: "spacer" }),
      h("span", { class: "muted small" }, `${catalog.current} · read-only`,
        help(`One statement at a time, read-only, against the ${catalog.current} schema; at most ${(info.max_rows || 10000).toLocaleString()} rows are shown, CSV has every row. ⌘/Ctrl+Enter runs, ⌘/Ctrl+Shift+Enter shows the plan, ⌘/Ctrl+S saves. Double-click a tab to rename it; double-click a table in the tree to insert its name.`))),
    sidePanel(h("div", { class: "sql-workbench" },
      schemaTree(catalog, {
        insert,
        preview: (qualified) => { openTab(`select *\nfrom ${qualified}\nlimit 100`, qualified.replace(/"/g, "")); run(); },
      }),
      h("div", { class: "sql-main" },
        tabBar, editorHost,
        h("div", { class: "sql-bar" }, runButton, explainButton, csvButton, savedMenu, examples, h("span", { class: "spacer" }), status),
        output)), "sql-tree", { width: 300, label: "the schema" }));
  document.title = "SQL · zmine";
  view.focus();
}
