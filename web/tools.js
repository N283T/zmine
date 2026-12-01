// What a local database makes easy that a public site does not: looking up
// a pasted list of IDs, comparing chosen entries side by side, charting how
// any attribute is distributed over the results, and an overview of the
// database itself. Loaded before app.js; uses the other scripts' helpers at
// call time.
"use strict";

// ---- Selected entries --------------------------------------------------------

const selectionKey = "zmine.selected";
const maxSelected = 50;

function selectedIds() {
  try {
    const v = JSON.parse(sessionStorage.getItem(selectionKey) || "[]");
    return Array.isArray(v) ? v : [];
  } catch {
    return [];
  }
}

function setSelectedIds(ids) {
  try { sessionStorage.setItem(selectionKey, JSON.stringify(ids.slice(0, maxSelected))); } catch { /* kept for the page only */ }
  drawSelectionBar();
}

function toggleSelected(id, on) {
  const ids = selectedIds().filter((x) => x !== id);
  if (on) {
    if (ids.length >= maxSelected) { toast(`At most ${maxSelected} entries can be compared`); return false; }
    ids.push(id);
  }
  setSelectedIds(ids);
  return true;
}

function selectBox(id) {
  return h("input", {
    type: "checkbox", class: "select-entry", checked: selectedIds().includes(id), title: "Select to compare",
    "aria-label": `Select ${id.toUpperCase()}`,
    onchange: (e) => { if (!toggleSelected(id, e.target.checked)) e.target.checked = false; },
  });
}

// The bar at the bottom of the window while entries are selected.
function drawSelectionBar() {
  let bar = document.getElementById("selection-bar");
  const ids = selectedIds();
  if (!ids.length) { if (bar) bar.remove(); return; }
  if (!bar) {
    bar = h("div", { id: "selection-bar", class: "selection-bar", role: "region", "aria-label": "Selected entries" });
    document.body.append(bar);
  }
  bar.replaceChildren(
    h("strong", {}, `${ids.length} selected`),
    h("span", { class: "mono small muted selection-ids" }, ids.map((x) => x.toUpperCase()).join(" ")),
    h("span", { class: "spacer" }),
    h("a", { class: "button primary", href: `#/compare?ids=${ids.join(",")}` }, "Compare"),
    h("a", { href: listHash("pdbid", ids) }, "As a list"),
    h("button", { type: "button", class: "link", onclick: () => { setSelectedIds([]); for (const box of document.querySelectorAll(".select-entry")) box.checked = false; } }, "Clear"));
}

// ---- ID lists ------------------------------------------------------------------

const listKinds = [
  ["pdbid", "PDB IDs", "4HHB 1CRN pdb_00001ubq"],
  ["struct_ref.pdbx_db_accession", "UniProt (sequence) accessions", "P69905 P68871"],
  ["pdbx_entity_nonpoly.comp_id", "Ligand IDs", "HEM ATP NAG"],
  ["chem_comp.id", "Any component IDs", "MSE SEP"],
  ["pdbx_molecule.prd_id", "BIRD IDs", "PRD_000001"],
  ["zmine.taxonomy_id", "NCBI taxonomy IDs", "9606 10090"],
  ["entity_src_gen.pdbx_gene_src_gene", "Gene names", "HBB TP53"],
];

function splitList(text) {
  return [...new Set(String(text).split(/[\s,;]+/).map((x) => x.trim()).filter(Boolean))].slice(0, 10000);
}

// An advanced search for entries matching any value of a list, as a table.
function listHash(attribute, values) {
  return searchHash({ page: "advanced", view: "table", advanced: { logic: "and", rows: [{ attribute, operator: "in", value: values }] } });
}

function renderIdList(params) {
  const kind = listKinds.some(([a]) => a === params.get("kind")) ? params.get("kind") : "pdbid";
  const select = h("select", { "aria-label": "What the list holds" },
    listKinds.filter(([a]) => isAvailable(a)).map(([a, label]) => h("option", { value: a, selected: a === kind }, label)));
  const area = h("textarea", { class: "sql-editor list-input", spellcheck: "false", placeholder: "Paste IDs, separated by spaces, commas, or lines", "aria-label": "The list" });
  const counter = h("span", { class: "muted small" });
  const hint = h("span", { class: "muted small" });
  const update = () => {
    const n = splitList(area.value).length;
    counter.textContent = n ? `${n.toLocaleString()} distinct values` : "";
    const k = listKinds.find(([a]) => a === select.value);
    area.placeholder = `Paste ${k[1]}, separated by spaces, commas, or lines, such as ${k[2]}`;
  };
  area.addEventListener("input", update);
  select.addEventListener("change", update);
  update();
  const submit = (e) => {
    e.preventDefault();
    const values = splitList(area.value);
    if (!values.length) { hint.textContent = "The list is empty."; return; }
    location.hash = listHash(select.value, values);
  };
  show(
    h("h1", {}, "Look up a list"),
    h("p", { class: "sub" }, "Paste up to 10,000 IDs to get every entry that has any of them, as a table you can add columns to, download, or compare. For PDB IDs, the ones not in this database are listed."),
    h("form", { class: "panel list-form", onsubmit: submit },
      h("label", { class: "setting" }, h("span", { class: "setting-label" }, "The list holds"), select),
      area,
      h("div", { class: "sql-bar" }, h("button", { type: "submit", class: "primary" }, "Find entries"), counter, hint)));
  document.title = "List lookup · zmine";
  area.focus();
}

// For an advanced search over a list of PDB IDs: the IDs it did not find.
async function missingIds(state, box) {
  const row = state.advanced && state.advanced.rows.find((r) => r.attribute === "pdbid" && r.operator === "in");
  if (!row) return;
  const wanted = Array.isArray(row.value) ? row.value : splitList(row.value);
  try {
    const response = await fetch("/api/entries/export", {
      method: "POST", headers: { "content-type": "application/json" },
      body: JSON.stringify({ query: searchBody({ ...state, refinements: [] }).query, format: "tsv", columns: [] }),
    });
    const found = new Set((await response.text()).split("\n").slice(1).filter(Boolean));
    const normal = (id) => id.toLowerCase().replace(/^pdb_0000/, "");
    const missing = wanted.filter((id) => !found.has(normal(id)));
    box.replaceChildren(missing.length
      ? h("div", { class: "panel note" }, h("strong", {}, `${missing.length.toLocaleString()} of ${wanted.length.toLocaleString()} IDs are not in this database: `),
        h("span", { class: "mono small" }, missing.slice(0, 200).join(" ")), missing.length > 200 ? " …" : "",
        " ", h("button", { type: "button", class: "link", onclick: () => copyText(missing.join("\n"), "the missing IDs") }, "Copy"))
      : h("p", { class: "muted small" }, `All ${wanted.length.toLocaleString()} IDs were found.`));
  } catch { /* the note is a convenience */ }
}

// ---- Comparing entries ---------------------------------------------------------

const compareDefaults = [
  "struct.title", "struct_keywords.pdbx_keywords", "exptl.method", "zmine.resolution",
  "refine.ls_r_factor_r_free", "refine.ls_r_factor_r_work", "symmetry.space_group_name_h_m",
  "zmine.initial_release_date", "zmine.organism", "entity.pdbx_description", "pdbx_entity_nonpoly.comp_id",
  "zmine.polymer_entity_count", "zmine.chain_count", "zmine.atom_site_count",
  "pdbx_vrpt_summary_geometry.clashscore", "pdbx_vrpt_summary_geometry.percent_ramachandran_outliers",
  "audit_author.name",
];

function compareHash(ids, rows) {
  const p = new URLSearchParams({ ids: ids.join(",") });
  if (rows && rows.join() !== compareDefaults.join()) p.set("rows", rows.join(","));
  return `#/compare?${p}`;
}

async function renderCompare(params) {
  const ids = (params.get("ids") || "").split(",").filter(Boolean).slice(0, maxSelected);
  const rows = (params.get("rows") ? params.get("rows").split(",") : compareDefaults).filter((r) => isAvailable(r));
  if (!ids.length) {
    show(h("h1", {}, "Compare entries"), h("p", { class: "muted" }, "Select entries with the boxes beside search results, then choose Compare."));
    return;
  }
  show(h("p", { class: "muted" }, "Loading…"));
  const extra = rows.filter((r) => !resultColumnNames.has(r)).slice(0, 12);
  let data;
  try {
    data = await api("/api/entries/search", {
      query: { type: "terminal", attribute: "pdbid", operator: "in", value: ids },
      columns: extra, limit: maxSelected, sort: { attribute: "pdbid", direction: "asc" },
    });
  } catch (error) {
    return showError(error);
  }
  const order = new Map(ids.map((id, i) => [id.toLowerCase().replace(/^pdb_0000/, ""), i]));
  const entries = data.entries.sort((a, b) => (order.get(a.pdbid) ?? 99) - (order.get(b.pdbid) ?? 99));
  const shownRows = rows.filter((r) => resultColumnNames.has(r) || extra.includes(r));
  const text = (name, v) => (Array.isArray(v) ? v.join("; ") : present(v) ? String(v) : "");
  const adder = attributePicker(null, (name) => { location.hash = compareHash(ids, [...rows, name]); },
    { placeholder: "+ Add a row", filter: (a) => a.name !== "pdbid" && !rows.includes(a.name) });
  show(
    h("div", { class: "page-head" }, h("h1", {}, "Compare entries"), h("span", { class: "spacer" }),
      h("div", { class: "picker-host" }, adder),
      h("a", { href: compareHash(ids, compareDefaults) }, "Default rows"),
      h("a", { href: listHash("pdbid", ids) }, "As a table")),
    h("p", { class: "sub" }, "Rows whose values differ are marked. Add any attribute as a row; ", h("span", { class: "mono" }, "×"), " removes one."),
    framed(h("table", { class: "results-table compare-table" },
      h("thead", {}, h("tr", {}, h("th", {}, "Attribute"), entries.map((e) => h("th", {},
        entryLink(e.pdbid),
        h("button", { type: "button", class: "link small", title: "Remove from the comparison", onclick: () => {
          const rest = ids.filter((x) => x.toLowerCase().replace(/^pdb_0000/, "") !== e.pdbid);
          setSelectedIds(selectedIds().filter((x) => x !== e.pdbid));
          location.hash = compareHash(rest, rows);
        } }, " ×"))))),
      h("tbody", {}, shownRows.map((r) => {
        const values = entries.map((e) => text(r, e[r]));
        const differs = new Set(values).size > 1;
        return h("tr", { class: differs ? "differs" : null },
          h("th", { title: describe(r) || r }, attributeLabel(r),
            h("button", { type: "button", class: "link small", title: "Remove this row", onclick: () => { location.hash = compareHash(ids, rows.filter((x) => x !== r)); } }, " ×")),
          entries.map((e) => h("td", { class: r === "struct.title" ? "title-cell" : null }, cellValue(r, e[r]))));
      })))),
    entries.length < ids.length ? h("p", { class: "muted small" }, `${ids.length - entries.length} of the IDs are not in this database.`) : null);
  document.title = "Compare · zmine";
}

// ---- Charts ----------------------------------------------------------------------

const chartDefault = "zmine.resolution";

async function chartView(state, go, box) {
  const attribute = isAvailable(state.chart) ? state.chart : chartDefault;
  const a = attributeInfo(attribute);
  const picker = attributePicker(attribute, (name) => go({ ...state, chart: name }), { filter: (x) => x.name !== "pdbid" });
  const bins = h("select", { "aria-label": "Bins", hidden: !a || a.kind !== "number", onchange: (e) => go({ ...state, bins: Number(e.target.value) }) },
    [10, 20, 40, 60].map((n) => h("option", { value: n, selected: n === (state.bins || 20) }, `${n} bins`)));
  const plot = h("div", { class: "chart" }, h("p", { class: "muted" }, "Counting…"));
  box.replaceChildren(h("div", { class: "chart-tools" }, h("span", { class: "muted small" }, "Distribution of"), h("div", { class: "picker-host" }, picker), bins), plot);
  const body = { ...searchBody(state), aggregate: { attribute, bins: state.bins || 20, top: 40 } };
  delete body.offset; delete body.limit; delete body.facets; delete body.columns; delete body.sort;
  let data;
  try {
    data = await api("/api/entries/aggregate", body);
  } catch (error) {
    plot.replaceChildren(h("p", { class: "error" }, error.message));
    return;
  }
  plot.replaceChildren(drawChart(data, state, go));
}

function bucketLabel(data, b) {
  if (data.kind !== "histogram") return String(b.value);
  const step = (data.range_max - data.range_min) / data.bins;
  const lo = data.range_min + (b.value - 1) * step;
  const hi = lo + step;
  const f = (x) => String(Number(x.toPrecision(3)));
  if (b.value === 1 && data.min < data.range_min) return `< ${f(hi)}`;
  if (b.value === data.bins && data.max > data.range_max) return `≥ ${f(lo)}`;
  return `${f(lo)}–${f(hi)}`;
}

// A bar chart in SVG: bars for counts, values along the bottom. A bar
// refines the search to its value or range.
function drawChart(data, state, go) {
  let buckets = data.buckets;
  if (data.kind === "histogram") {
    const byIndex = new Map(buckets.map((b) => [b.value, b.count]));
    buckets = Array.from({ length: data.bins }, (_, i) => ({ value: i + 1, count: byIndex.get(i + 1) || 0 }));
  }
  if (!buckets.length) return h("p", { class: "muted" }, "No entry of the results has a value for this attribute.");
  const max = Math.max(...buckets.map((b) => b.count));
  const horizontal = data.kind === "values";
  const ns = "http://www.w3.org/2000/svg";
  const svg = (tag, attrs, ...kids) => {
    const el = document.createElementNS(ns, tag);
    for (const [k, v] of Object.entries(attrs || {})) el.setAttribute(k, v);
    for (const kid of kids.flat()) if (kid !== null && kid !== undefined) el.append(kid instanceof Node ? kid : document.createTextNode(String(kid)));
    return el;
  };
  const refine = (b) => {
    const step = data.kind === "histogram" ? (data.range_max - data.range_min) / data.bins : 0;
    let r;
    if (data.kind === "values") r = { kind: "is", attribute: data.attribute, value: String(b.value) };
    else if (data.kind === "year") r = { kind: "year", attribute: data.attribute, value: String(b.value) };
    else {
      const lo = b.value === 1 ? "" : String(data.range_min + (b.value - 1) * step);
      const hi = b.value === data.bins ? "" : String(data.range_min + b.value * step);
      r = { kind: "range", attribute: data.attribute, value: `${lo}..${hi}` };
    }
    go({ ...state, refinements: [...state.refinements, r], offset: 0 });
  };
  let chart;
  if (horizontal) {
    const rowH = 22;
    const labelW = 220;
    const width = 760;
    const height = buckets.length * rowH + 8;
    chart = svg("svg", { viewBox: `0 0 ${width} ${height}`, class: "chart-svg", role: "img", "aria-label": `Counts of ${data.attribute}` },
      buckets.map((b, i) => {
        const w = Math.max(1, (b.count / max) * (width - labelW - 70));
        const g = svg("g", { class: "bar", transform: `translate(0 ${i * rowH + 4})` },
          svg("title", {}, `${b.value}: ${b.count.toLocaleString()} entries`),
          svg("text", { x: labelW - 8, y: rowH / 2 + 4, "text-anchor": "end", class: "chart-label" }, String(b.value).slice(0, 34)),
          svg("rect", { x: labelW, y: 3, width: w, height: rowH - 6 }),
          svg("text", { x: labelW + w + 6, y: rowH / 2 + 4, class: "chart-count" }, b.count.toLocaleString()));
        g.addEventListener("click", () => refine(b));
        return g;
      }));
  } else {
    const width = 760;
    const height = 260;
    const pad = { l: 48, r: 8, t: 10, b: 54 };
    const bw = (width - pad.l - pad.r) / buckets.length;
    const ticks = 4;
    chart = svg("svg", { viewBox: `0 0 ${width} ${height}`, class: "chart-svg", role: "img", "aria-label": `Distribution of ${data.attribute}` },
      Array.from({ length: ticks + 1 }, (_, i) => {
        const v = Math.round((max * i) / ticks);
        const y = pad.t + (height - pad.t - pad.b) * (1 - i / ticks);
        return svg("g", {}, svg("line", { x1: pad.l, x2: width - pad.r, y1: y, y2: y, class: "chart-grid" }),
          svg("text", { x: pad.l - 6, y: y + 4, "text-anchor": "end", class: "chart-count" }, v.toLocaleString()));
      }),
      buckets.map((b, i) => {
        const hgt = (b.count / max) * (height - pad.t - pad.b);
        const x = pad.l + i * bw;
        const label = bucketLabel(data, b);
        const every = Math.ceil(buckets.length / 12);
        const g = svg("g", { class: "bar" },
          svg("title", {}, `${label}: ${b.count.toLocaleString()} entries`),
          svg("rect", { x: x + 1, y: height - pad.b - hgt, width: Math.max(1, bw - 2), height: hgt }),
          i % every === 0 ? svg("text", { x: x + bw / 2, y: height - pad.b + 14, "text-anchor": "end", transform: `rotate(-35 ${x + bw / 2} ${height - pad.b + 14})`, class: "chart-label" }, label) : null);
        g.addEventListener("click", () => refine(b));
        return g;
      }));
  }
  const counted = data.entries_with_value;
  return h("div", {},
    chart,
    h("p", { class: "muted small" },
      `${counted.toLocaleString()} of ${data.total.toLocaleString()} entries have a value; an entry with several values counts once for each. `,
      data.kind === "values" && data.distinct_values > buckets.length ? `The ${buckets.length} most frequent of ${data.distinct_values.toLocaleString()} values. ` : "",
      data.kind === "histogram" && (data.min < data.range_min || data.max > data.range_max) ? `Values below ${Number(data.range_min.toPrecision(3))} or above ${Number(data.range_max.toPrecision(3))} count in the end bars. ` : "",
      "Click a bar to refine the results to it."));
}

// ---- The database ----------------------------------------------------------------

async function overview(box) {
  try {
    const [schema, runs, aggregate] = await Promise.all([
      api("/api/schema"),
      api("/api/runs?limit=1"),
      api("/api/entries/aggregate", { aggregate: { attribute: "zmine.initial_release_date" } }).catch(() => null),
    ]);
    const last = runs.runs && runs.runs[0];
    box.replaceChildren(h("div", { class: "overview" },
      stat("Entries", info.entries.toLocaleString()),
      stat("Released", aggregate && aggregate.min ? `${aggregate.min}–${aggregate.max}` : null),
      stat("Categories loaded", catalogCategories.length),
      stat("Items searchable", [...attributeIndex.values()].length.toLocaleString()),
      stat("Database size", bytes(schema.total_bytes)),
      stat("Last load", last ? when(last.recorded_at) : null)),
    h("div", { class: "overview-links small" },
      h("a", { href: "#/ids" }, "Look up a list of IDs"),
      h("a", { href: "#/advanced" }, "Search any item"),
      h("a", { href: "#/categories" }, "Browse the categories"),
      h("a", { href: "#/sql" }, "Write SQL"),
      h("a", { href: "#/ops" }, "Loads and syncs")));
  } catch {
    box.replaceChildren();
  }
}
