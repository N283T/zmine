// Entry search, after RCSB PDB's. The search page has one box for free text,
// conditions on any item of the loaded categories, found by name or by what
// the dictionary says it means, and refinements beside the results. It shows
// results as cards or as a table
// whose columns can be chosen and sorted. Loaded before app.js, whose
// helpers it uses at call time. A search lives in the URL, so it can be
// bookmarked and shared.
"use strict";

let pageSize = Number(setting("pageSize")) || 25;

// ---- Attributes ------------------------------------------------------------

// Every searchable attribute by name: the labeled ones, then every item of
// the loaded categories as `category.column`.
const attributeIndex = new Map();
let operatorsByKind = {};
// The loaded categories as /api/attributes lists them: [name, items, keys].
let catalogCategories = [];
// /api/dictionary: the loaded categories by name, the linked categories
// that were not loaded (`dictionaryOthers`), and the category groups.
let dictionary = null;
let dictionaryOthers = {};
let dictionaryGroups = {};
let dictionaryLoading = null;

function indexAttributes(data) {
  attributes = data.attributes;
  operatorsByKind = data.operators || {};
  catalogCategories = data.categories || [];
  for (const a of data.attributes) attributeIndex.set(a.name, a);
  for (const [category, items] of data.categories || []) {
    for (const [column, kind, single] of items) {
      const name = `${category}.${column}`;
      if (attributeIndex.has(name)) continue;
      attributeIndex.set(name, {
        name, label: "", group: "", description: "", kind, single, available: true,
        operators: operatorsByKind[kind] || [],
      });
    }
  }
}

function attributeInfo(name) {
  return attributeIndex.get(name) || null;
}

function isAvailable(name) {
  const a = attributeInfo(name);
  return Boolean(a && a.available);
}

function attributeLabel(name) {
  const a = attributeInfo(name);
  return a && a.label ? a.label : name;
}

// The dictionary's description, units, and values of an item, once loaded.
function itemDictionary(name) {
  if (!dictionary) return null;
  const dot = name.indexOf(".");
  const category = dictionary[name.slice(0, dot)];
  return category ? category.items[name.slice(dot + 1)] || null : null;
}

function loadDictionary() {
  if (!dictionaryLoading) {
    dictionaryLoading = api("/api/dictionary").then((d) => {
      dictionary = d.categories;
      dictionaryOthers = d.others || {};
      dictionaryGroups = d.groups || {};
      return dictionary;
    })
      .catch(() => { dictionaryLoading = null; return null; });
  }
  return dictionaryLoading;
}

function describe(name) {
  const a = attributeInfo(name);
  const d = itemDictionary(name);
  return (a && a.description) || (d && d.description) || "";
}

// ---- State in the URL --------------------------------------------------------

const sortOptions = [
  ["relevance", "Relevance", "struct.title", "desc"],
  ["newest", "Newest release", "zmine.initial_release_date", "desc"],
  ["oldest", "Oldest release", "zmine.initial_release_date", "asc"],
  ["resolution", "Best resolution", "zmine.resolution", "asc"],
  ["id", "PDB ID", "pdbid", "asc"],
];

const defaultColumns = ["struct.title", "exptl.method", "zmine.resolution", "zmine.initial_release_date", "zmine.organism"];

// state: {page: "search" | "advanced" (the conditions open), text, refinements, advanced, sort, offset, view, columns}
// `sort` is a key of sortOptions or "attribute:asc|desc"; empty is the
// default: relevance for a free-text search, otherwise the setting.
function searchHash(state) {
  const params = new URLSearchParams();
  if (state.text) params.set("q", state.text);
  if (state.refinements && state.refinements.length) {
    params.set("f", JSON.stringify(state.refinements.map((r) => [r.kind, r.attribute, r.value])));
  }
  if (state.advanced && state.advanced.rows.some(rowUsed)) params.set("a", JSON.stringify(state.advanced));
  if (state.sort && state.sort !== defaultSort(state)) params.set("sort", state.sort);
  if (state.offset) params.set("page", String(Math.floor(state.offset / pageSize) + 1));
  if (state.view && state.view !== setting("view")) params.set("view", state.view);
  if (state.columns && state.columns.join() !== defaultColumns.join()) params.set("cols", state.columns.join(","));
  if (state.hidden && state.hidden.length) params.set("hide", state.hidden.join(","));
  if (state.view === "chart" && state.chart) params.set("chart", state.chart);
  if (state.view === "chart" && state.bins && state.bins !== 20) params.set("bins", String(state.bins));
  if (state.view === "stats") {
    if (state.by && state.by !== statsDefaults.by) params.set("by", state.by);
    if (state.by2 !== undefined && state.by2 !== statsDefaults.by2) params.set("by2", state.by2);
    if (state.measure && state.measure !== "count") params.set("measure", state.measure);
  }
  const query = params.toString();
  // `#/advanced` opens the conditions of a search that has none yet.
  const path = state.page === "advanced" && !(state.advanced && state.advanced.rows.some(rowUsed)) ? "advanced" : "search";
  return `#/${path}` + (query ? "?" + query : "");
}

function parseState(params, page) {
  const json = (key, fallback) => {
    try { return params.has(key) ? JSON.parse(params.get(key)) : fallback; } catch { return fallback; }
  };
  const refinements = json("f", []).filter(Array.isArray).map(([kind, attribute, value]) => ({ kind, attribute, value: String(value) }));
  const advanced = json("a", null);
  const sort = params.get("sort") || "";
  return {
    page,
    text: params.get("q") || "",
    refinements,
    advanced: advanced && Array.isArray(advanced.rows) ? advanced : null,
    sort: sortOptions.some(([key]) => key === sort) || /^[\w.]+:(asc|desc)$/.test(sort) ? sort : "",
    offset: Math.max(0, (parseInt(params.get("page"), 10) || 1) - 1) * pageSize,
    view: ["table", "chart", "stats"].includes(params.get("view") || setting("view")) ? (params.get("view") || setting("view")) : "cards",
    by: params.get("by") || statsDefaults.by,
    by2: params.has("by2") ? params.get("by2") : statsDefaults.by2,
    measure: params.get("measure") || "count",
    chart: params.get("chart") || "",
    bins: Number(params.get("bins")) || 20,
    columns: params.has("cols") ? params.get("cols").split(",").filter((c) => attributeInfo(c)) : [...defaultColumns],
    hidden: params.has("hide") ? params.get("hide").split(",") : [],
  };
}

function defaultSort(state) {
  return state.text && words(state.text).length ? "relevance" : (setting("sort") || "newest");
}

// The sort in effect: the chosen one, or the default. Relevance needs words
// to rank by; without them it is the newest first.
function currentSort(state) {
  const sort = state.sort || defaultSort(state);
  return sort === "relevance" && !(state.text && words(state.text).length) ? "newest" : sort;
}

function sortOf(state) {
  const sort = currentSort(state);
  if (sort === "relevance") return { attribute: "relevance", direction: "desc", terms: words(state.text) };
  const named = sortOptions.find(([key]) => key === sort);
  const [attribute, direction] = named ? [named[2], named[3]] : sort.split(":");
  return isAvailable(attribute) ? { attribute, direction } : { attribute: "pdbid", direction: "asc" };
}

// Opens a search for entries whose attribute has the value, as a refinement.
function findEntriesWith(attribute, value) {
  location.hash = searchHash({ page: "search", refinements: [{ kind: "is", attribute, value: String(value) }] });
}

// ---- Free text -----------------------------------------------------------------

// Free text matches an entry when every word is found in at least one of
// these, as RCSB's basic search does across its fields.
const textAttributes = [
  "struct.title", "struct_keywords.text", "entity.pdbx_description",
  "zmine.organism", "audit_author.name",
];

function wordNodes(word) {
  const nodes = textAttributes.filter(isAvailable)
    .map((attribute) => ({ type: "terminal", attribute, operator: "contains_phrase", value: word }));
  const exact = (attribute) => isAvailable(attribute) && nodes.push({ type: "terminal", attribute, operator: "exact_match", value: word });
  if (/^([0-9][a-z0-9]{3}|pdb_[0-9a-z]{8})$/i.test(word)) exact("pdbid");
  if (/^[a-z0-9]{1,5}$/i.test(word)) exact("pdbx_entity_nonpoly.comp_id");
  if (/^[OPQ][0-9][A-Z0-9]{3}[0-9]$|^[A-NR-Z][0-9]([A-Z][A-Z0-9]{2}[0-9]){1,2}$/i.test(word)) exact("struct_ref.pdbx_db_accession");
  if (/^PRD_[0-9]+$/i.test(word)) exact("pdbx_molecule.prd_id");
  return { type: "group", logical_operator: "or", nodes };
}

// Words, with "quoted phrases" kept together; at most six.
function words(text) {
  const out = [];
  const re = /"([^"]+)"|(\S+)/g;
  let m;
  while ((m = re.exec(text)) && out.length < 6) out.push((m[1] || m[2]).trim());
  return out.filter(Boolean);
}

// ---- Refinements ---------------------------------------------------------------

const resolutionBins = [1.5, 2, 2.5, 3, 4];

function binLabel(i) {
  const n = Number(i);
  if (n === 0) return `< ${resolutionBins[0].toFixed(1)} Å`;
  if (n >= resolutionBins.length) return `≥ ${resolutionBins[resolutionBins.length - 1].toFixed(1)} Å`;
  return `${resolutionBins[n - 1].toFixed(1)} – ${resolutionBins[n].toFixed(1)} Å`;
}

const facetPanels = [
  { attribute: "exptl.method", title: "Experimental Method", kind: "is", label: titleCase },
  { attribute: "zmine.resolution", title: "Resolution", kind: "bin", label: binLabel },
  { attribute: "zmine.organism", title: "Organism", kind: "is", label: organismName },
  { attribute: "entity_poly.type", title: "Polymer Type", kind: "is", label: (v) => polymerTypes[String(v).toLowerCase()] || v },
  { attribute: "struct_keywords.pdbx_keywords", title: "Classification", kind: "is", label: titleCase },
  { attribute: "zmine.initial_release_date", title: "Release Year", kind: "year", label: (v) => String(v) },
];

// Words that stay in capitals when a value written in capitals is shown in
// title case: "SOLUTION NMR" is "Solution NMR", not "Solution Nmr".
const keptCapitals = new Set(["NMR", "DNA", "RNA", "TRNA", "MRNA", "RRNA", "ATP", "ADP", "GTP", "NAD", "NADP", "FAD", "HIV", "SARS", "MHC", "ABC", "II", "III", "IV", "FSC", "EM", "CCD", "CMOS", "FEG", "NMR", "ATPASE", "GTPASE"]);
const keptSpellings = { TRNA: "tRNA", MRNA: "mRNA", RRNA: "rRNA", ATPASE: "ATPase", GTPASE: "GTPase" };

// An organism written all in capitals, as older entries have it, in the
// usual spelling: "ESCHERICHIA COLI" is "Escherichia coli". Mixed case is
// kept as written.
function organismName(v) {
  const t = String(v);
  return /[a-z]/.test(t) ? t : t.charAt(0) + t.slice(1).toLowerCase();
}

function titleCase(v) {
  return String(v).toLowerCase()
    .replace(/(^|[\s(/-])([a-z])/g, (_, a, b) => a + b.toUpperCase())
    .replace(/[A-Za-z]+/g, (word) => {
      const upper = word.toUpperCase();
      return keptCapitals.has(upper) ? (keptSpellings[upper] || upper) : word;
    });
}

function refinementLabel(r) {
  const panel = facetPanels.find((p) => p.attribute === r.attribute && p.kind === r.kind);
  if (panel) return `${panel.title}: ${panel.label(r.value)}`;
  if (r.kind === "range") {
    const [lo, hi] = r.value.split("..").map((x) => (x ? String(Number(Number(x).toPrecision(3))) : ""));
    return `${attributeLabel(r.attribute)}: ${lo && hi ? `${lo}–${hi}` : lo ? `≥ ${lo}` : `< ${hi}`}`;
  }
  if (r.kind === "year") return `${attributeLabel(r.attribute)}: ${r.value}`;
  return `${attributeLabel(r.attribute)}: ${r.value}`;
}

function refinementNodes(r) {
  if (r.kind === "year") {
    return [
      { type: "terminal", attribute: r.attribute, operator: "greater_or_equal", value: `${r.value}-01-01` },
      { type: "terminal", attribute: r.attribute, operator: "less_or_equal", value: `${r.value}-12-31` },
    ];
  }
  if (r.kind === "range") {
    const [lo, hi] = r.value.split("..");
    const nodes = [];
    if (lo) nodes.push({ type: "terminal", attribute: r.attribute, operator: "greater_or_equal", value: lo });
    if (hi) nodes.push({ type: "terminal", attribute: r.attribute, operator: "less", value: hi });
    return nodes;
  }
  if (r.kind === "bin") {
    const i = Number(r.value);
    const nodes = [];
    if (i > 0) nodes.push({ type: "terminal", attribute: r.attribute, operator: "greater_or_equal", value: String(resolutionBins[i - 1]) });
    if (i < resolutionBins.length) nodes.push({ type: "terminal", attribute: r.attribute, operator: "less", value: String(resolutionBins[i]) });
    return nodes;
  }
  return [{ type: "terminal", attribute: r.attribute, operator: "exact_match", value: r.value }];
}

// ---- The query -----------------------------------------------------------------

function rowUsed(row) {
  return row.operator === "exists" || String(row.value || "").trim() !== "";
}

// Attributes every result row has (search.zig, result_columns).
const resultColumnNames = new Set([
  "pdbid", "struct.title", "exptl.method", "zmine.resolution", "zmine.initial_release_date",
  "struct_keywords.pdbx_keywords", "audit_author.name", "zmine.organism", "entity.pdbx_description",
  "pdbx_entity_nonpoly.comp_id",
]);

function searchBody(state) {
  const all = [];
  for (const word of words(state.text)) {
    const group = wordNodes(word);
    if (group.nodes.length) all.push(group);
  }
  if (state.advanced) {
    const nodes = state.advanced.rows.filter(rowUsed).map((row) => {
      const node = { type: "terminal", attribute: row.attribute, operator: row.operator };
      if (row.operator === "in") node.value = Array.isArray(row.value) ? row.value : splitList(row.value);
      else if (row.operator !== "exists") node.value = String(row.value).trim();
      if (row.negation) node.negation = true;
      return node;
    });
    if (nodes.length) all.push({ type: "group", logical_operator: state.advanced.logic === "or" ? "or" : "and", nodes });
  }
  // Refinements of one attribute are alternatives; of different ones, all apply.
  const byAttribute = new Map();
  for (const r of state.refinements) {
    if (!isAvailable(r.attribute)) continue;
    if (!byAttribute.has(r.attribute)) byAttribute.set(r.attribute, []);
    byAttribute.get(r.attribute).push({ type: "group", logical_operator: "and", nodes: refinementNodes(r) });
  }
  for (const nodes of byAttribute.values()) all.push({ type: "group", logical_operator: "or", nodes });
  const { sent } = requestedColumns(state);
  const body = { sort: sortOf(state), offset: state.offset, limit: pageSize, facets: true };
  if (sent.length) body.columns = sent;
  if (all.length) body.query = { type: "group", logical_operator: "and", nodes: all };
  return body;
}

// The attributes of the advanced conditions, shown with the results so that
// what was searched on can be seen: as columns of the table and as rows of
// the cards. One hidden from the table stays hidden for this search.
function searchedAttributes(state) {
  if (!state.advanced) return [];
  return unique(state.advanced.rows.filter(rowUsed).map((r) => r.attribute))
    .filter((a) => a !== "pdbid" && isAvailable(a));
}

// Columns switched off in the Columns menu are kept in the URL (`hide`), so
// that they can be switched on again.
function isHidden(state, name) {
  return (state.hidden || []).includes(name);
}

function conditionColumns(state) {
  return searchedAttributes(state).filter((a) => !isHidden(state, a));
}

// Every column the table can show: the chosen ones, then those searched on.
function allColumns(state) {
  const chosen = state.columns.filter((c) => attributeInfo(c));
  return [...chosen, ...searchedAttributes(state).filter((c) => !chosen.includes(c))];
}

function tableColumns(state) {
  return allColumns(state).filter((c) => !isHidden(state, c));
}

// Columns to ask the server for beyond those every row has, at most its
// limit of 12; `dropped` are those beyond it.
const maxExtraColumns = 12;

function requestedColumns(state) {
  const wanted = (state.view === "table" ? tableColumns(state) : conditionColumns(state))
    .filter((c) => !resultColumnNames.has(c) && isAvailable(c));
  return { sent: wanted.slice(0, maxExtraColumns), dropped: wanted.slice(maxExtraColumns) };
}

// ---- Per-viewer preferences ---------------------------------------------------

function pref(key, fallback) {
  try {
    const v = localStorage.getItem("zmine." + key);
    return v === null ? fallback : JSON.parse(v);
  } catch {
    return fallback;
  }
}

function setPref(key, value) {
  try { localStorage.setItem("zmine." + key, JSON.stringify(value)); } catch { /* not kept */ }
}

// The results with the refinements beside them; the refinements can be
// hidden, and stay so on this browser.
function searchLayout(facetsBox, resultsBox) {
  return sidePanel(h("div", { class: "search-layout" }, facetsBox, resultsBox), "facets", {
    width: 240, label: "the refinements", folded: pref("facetsHidden", false),
  });
}

// The button beside the result count that folds the refinements, as the
// one on the panel's edge does.
function facetsToggle(resultsBox) {
  const label = (folded) => (folded ? "Show the refinements" : "Hide the refinements");
  const folded = () => Boolean(resultsBox.parentElement && resultsBox.parentElement.panel && resultsBox.parentElement.panel.folded());
  const button = h("button", {
    type: "button", class: "facets-toggle small",
    onclick: () => {
      resultsBox.parentElement.panel.toggle();
      button.title = label(folded());
      button.setAttribute("aria-label", button.title);
      button.setAttribute("aria-expanded", String(!folded()));
    },
  }, icon("panel"));
  requestAnimationFrame(() => {
    button.title = label(folded());
    button.setAttribute("aria-label", button.title);
    button.setAttribute("aria-expanded", String(!folded()));
  });
  return button;
}

// ---- Attribute picker ------------------------------------------------------------

const groupOrder = ["Entry", "Publication", "Experiment", "Molecules", "Ligands", "Validation", "Counts"];

// A button that opens a searchable list of attributes: the labeled ones by
// group, and, when searching, every item of the loaded categories, matched
// by label, name, and dictionary description. `filter` limits the choice.
function attributePicker(current, onPick, options = {}) {
  const known = current ? attributeInfo(current) : null;
  const button = h("button", { type: "button", class: "picker-button", title: current ? describe(current) || current : "" },
    current ? attributeLabel(current) : (options.placeholder || "Choose an attribute…"),
    known && known.label ? h("span", { class: "mono muted small" }, " ", current) : null);
  let popover = null;
  const close = () => {
    if (popover) { popover.remove(); popover = null; document.removeEventListener("mousedown", outside, true); }
  };
  const outside = (e) => { if (popover && !popover.contains(e.target) && !button.contains(e.target)) close(); };
  button.addEventListener("click", () => {
    if (popover) return close();
    const input = h("input", { type: "search", placeholder: "Search by name or meaning: resolution, organism, pH…", "aria-label": "Search attributes" });
    const list = h("div", { class: "picker-list" });
    const filter = options.filter || (() => true);
    const choose = (name) => { close(); onPick(name); };
    const item = (a) => h("button", { type: "button", class: "picker-item", onclick: () => choose(a.name) },
      h("span", { class: "picker-label" }, a.label || a.name, a.label ? h("span", { class: "mono muted" }, " ", a.name) : null),
      describe(a.name) ? h("span", { class: "picker-desc" }, describe(a.name)) : null);
    const draw = () => {
      const terms = input.value.toLowerCase().split(/\s+/).filter(Boolean);
      const all = [...attributeIndex.values()].filter((a) => a.available && filter(a));
      if (!terms.length) {
        const labeled = all.filter((a) => a.label);
        list.replaceChildren(...groupOrder.flatMap((g) => {
          const members = labeled.filter((a) => a.group === g);
          return members.length ? [h("div", { class: "picker-group" }, g), ...members.map(item)] : [];
        }), h("div", { class: "picker-group" }, "All mmCIF items"),
        h("p", { class: "muted small picker-note" }, `${all.filter((a) => !a.label).length.toLocaleString()} more items of the loaded categories. Type to search them by name or by their dictionary description.`));
        return;
      }
      // Terms match at the start of a word, names split at _ and . too.
      const starts = terms.map((t) => new RegExp("(^|[^a-z0-9])" + t.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")));
      const score = (a) => {
        const name = a.name.toLowerCase();
        const label = (a.label || "").toLowerCase();
        const text = `${label} ${name.replace(/[_.]/g, " ")} ${describe(a.name).toLowerCase()}`;
        if (!starts.every((re) => re.test(text))) return -1;
        let s = a.label ? 10 : 0;
        for (const t of terms) {
          if (label.includes(t)) s += 6;
          if (name.includes(t)) s += 4;
        }
        return s;
      };
      const hits = all.map((a) => [score(a), a]).filter(([s]) => s >= 0)
        .sort((x, y) => y[0] - x[0] || x[1].name.localeCompare(y[1].name));
      list.replaceChildren(...(hits.length
        ? [...hits.slice(0, 100).map(([, a]) => item(a)), hits.length > 100 ? h("p", { class: "muted small picker-note" }, `${hits.length - 100} more; type more to narrow.`) : null].filter(Boolean)
        : [h("p", { class: "muted small picker-note" }, "Nothing matches.")]));
    };
    input.addEventListener("input", draw);
    input.addEventListener("keydown", (e) => { if (e.key === "Escape") close(); });
    popover = h("div", { class: "picker" }, input, list);
    button.after(popover);
    document.addEventListener("mousedown", outside, true);
    draw();
    input.focus();
    loadDictionary().then(() => { if (popover) draw(); });
  });
  return button;
}

// ---- Advanced search ---------------------------------------------------------------

const operatorLabels = {
  contains_phrase: "contains",
  exact_match: "is",
  equals: "=",
  less: "<",
  less_or_equal: "≤",
  greater: ">",
  greater_or_equal: "≥",
  exists: "has a value",
  in: "is one of",
};

function placeholder(attribute) {
  switch (attribute.kind) {
    case "date": return "YYYY-MM-DD";
    case "number": return "number";
    default: return "value";
  }
}

let datalistCount = 0;

function builderRow(advanced, row, index, rerender) {
  const attribute = attributeInfo(row.attribute) || attributeInfo("struct.title");
  const picker = attributePicker(attribute.name, (name) => {
    row.attribute = name;
    const next = attributeInfo(name);
    if (!next.operators.includes(row.operator)) row.operator = next.operators[0];
    rerender();
  });
  const opSelect = h("select", {
    "aria-label": "Operator",
    onchange: (e) => { row.operator = e.target.value; rerender(); },
  }, attribute.operators.map((op) => h("option", { value: op, selected: op === row.operator }, operatorLabels[op] || op)));
  const notBox = h("label", { class: "muted small" },
    h("input", { type: "checkbox", checked: row.negation, onchange: (e) => { row.negation = e.target.checked; } }), " not");
  const dict = itemDictionary(attribute.name);
  let input = null;
  let options = null;
  if (row.operator !== "exists") {
    const listId = dict && dict.values ? `values-${++datalistCount}` : null;
    input = h("input", {
      class: "value", value: Array.isArray(row.value) ? row.value.join(" ") : (row.value || ""),
      placeholder: row.operator === "in" ? "values separated by spaces or commas" : placeholder(attribute), "aria-label": "Value",
      type: attribute.kind === "date" ? "date" : "text", list: listId,
      oninput: (e) => { row.value = e.target.value; },
    });
    if (listId) options = h("datalist", { id: listId }, dict.values.map((v) => h("option", { value: v })));
  }
  const remove = h("button", {
    type: "button", class: "icon", title: "Remove condition", "aria-label": "Remove condition",
    disabled: advanced.rows.length === 1,
    onclick: () => { advanced.rows.splice(index, 1); rerender(); },
  }, "×");
  const about = describe(attribute.name);
  return h("div", { class: "condition" },
    h("div", { class: "row" }, h("div", { class: "picker-host" }, picker), notBox, opSelect, input, options, remove),
    about || (dict && dict.units) ? h("div", { class: "muted small condition-about" }, about, dict && dict.units ? ` Units: ${dict.units}.` : "") : null);
}

// ---- Search page --------------------------------------------------------------------

const searchExamples = ["hemoglobin", "kinase Homo sapiens", "HEM", "P69905", "\"spike glycoprotein\"", "4HHB"];

// The one search page: a box for free text and, below it, conditions on any
// item of the loaded categories, which fold away until they are wanted.
// Words, conditions, and the refinements beside the results all apply
// together. `#/advanced` is the same page with the conditions open.
function renderSearch(params, options = {}) {
  const state = parseState(params, "search");
  const go = (next) => { location.hash = searchHash({ ...next, page: "search" }); };
  const advanced = state.advanced
    ? JSON.parse(JSON.stringify(state.advanced))
    : { logic: "and", rows: [{ attribute: "struct.title", operator: "contains_phrase", value: "" }] };
  let open = Boolean(state.advanced) || Boolean(options.conditions);

  const input = h("input", {
    class: "search-input", type: "search", name: "q", value: state.text,
    placeholder: "Search by PDB ID, title, molecule name, organism, author, ligand ID, or UniProt accession",
    "aria-label": "Search entries", autocomplete: "off", spellcheck: "false",
  });
  // Both Search buttons send the words and the conditions as they stand.
  const submit = (e) => {
    e.preventDefault();
    go({ ...state, text: input.value.trim(), advanced: open || state.advanced ? advanced : null, offset: 0 });
  };

  const builder = h("form", { class: "builder", onsubmit: submit });
  function drawBuilder() {
    builder.replaceChildren(...[
      h("div", { class: "logic" }, "Match",
        h("select", { "aria-label": "Combine conditions", onchange: (e) => { advanced.logic = e.target.value; } },
          h("option", { value: "and", selected: advanced.logic === "and" }, "all"),
          h("option", { value: "or", selected: advanced.logic === "or" }, "any")),
        "of these conditions"),
      advanced.rows.map((row, i) => builderRow(advanced, row, i, drawBuilder)),
      h("div", { class: "actions" },
        h("button", {
          type: "button",
          onclick: () => { advanced.rows.push({ attribute: "zmine.resolution", operator: "less_or_equal", value: "" }); drawBuilder(); },
        }, "+ Condition"),
        h("span", { class: "spacer" }),
        state.advanced ? h("button", {
          type: "button", class: "link",
          onclick: () => { location.hash = searchHash({ ...state, advanced: null, offset: 0, page: "advanced" }); },
        }, "Clear conditions") : null,
        h("button", { class: "primary", type: "submit" }, "Search")),
    ].flat(Infinity).filter(Boolean));
  }
  drawBuilder();
  // Descriptions and value lists come with the dictionary.
  if (!dictionary) loadDictionary().then(() => { if (builder.isConnected) drawBuilder(); });

  // The same search as SQL, to read, change, and run: for those who know a
  // little SQL or are learning it. Changes to the SQL stay there.
  const sqlBox = h("div", { class: "sql-view", hidden: true });
  const modeSwitch = h("div", { class: "view-toggle mode-toggle", role: "group", "aria-label": "Edit as" },
    ["Builder", "SQL"].map((label) => h("button", {
      type: "button", class: label === "Builder" ? "on" : null,
      onclick: (e) => {
        for (const b of modeSwitch.children) b.classList.toggle("on", b === e.currentTarget);
        const sql = label === "SQL";
        builder.hidden = sql;
        sqlBox.hidden = !sql;
        if (sql) showSearchSql(sqlBox, { ...state, text: input.value.trim(), advanced, offset: 0 });
      },
    }, label)));
  const used = state.advanced ? state.advanced.rows.filter(rowUsed).length : 0;
  const conditions = h("section", { class: "conditions panel", hidden: !open },
    h("div", { class: "conditions-head" },
      h("strong", {}, "Conditions"),
      help("Conditions on any item of the loaded categories. Pick an attribute by its name or by what it means; the labeled ones come first. They apply together with the words above. Switch to SQL to see, and edit, the query the whole search makes."),
      h("span", { class: "spacer" }), modeSwitch),
    builder, sqlBox);
  const toggle = h("button", {
    type: "button", class: "link conditions-toggle", "aria-expanded": String(open),
    onclick: () => {
      open = !open;
      conditions.hidden = !open;
      toggle.setAttribute("aria-expanded", String(open));
      toggle.replaceChildren(toggleLabel());
    },
  });
  const toggleLabel = () => (open ? "Hide conditions" : used ? `Conditions (${used})` : "+ Conditions on any item");
  toggle.replaceChildren(toggleLabel());

  const box = h("form", { class: "search-box", onsubmit: submit },
    h("div", { class: "search-row" }, input, h("button", { class: "primary", type: "submit" }, "Search")),
    h("div", { class: "examples small" }, h("span", { class: "muted" }, "Try:"),
      searchExamples.map((x) => h("a", { href: searchHash({ page: "search", text: x }) }, x)),
      h("span", { class: "spacer" }), toggle));

  const resultsBox = h("div", { class: "search-results" });
  const facetsBox = h("aside", { class: "facets" });
  const blank = !state.text && !state.refinements.length && !state.advanced;
  show(
    blank && !open ? h("div", { class: "hero" },
      h("h1", {}, "Search the ", h("span", { class: "accent" }, "PDB"),
        help("Search by any word, then narrow the results with the refinements on the left. Add conditions to search on any item.")),
      (() => { const overviewBox = h("div", {}); overview(overviewBox); return overviewBox; })()) : null,
    blank && open ? h("div", { class: "page-head" }, h("h1", {}, "Search")) : null,
    box, conditions,
    activeRefinements(state, go),
    blank && open ? null : searchLayout(facetsBox, resultsBox));
  document.title = state.text ? `${state.text} · zmine` : blank && open ? "Search · zmine" : "zmine";
  if (!(blank && open)) runSearch(state, go, resultsBox, facetsBox);
}

function activeRefinements(state, go) {
  if (!state.refinements.length) return null;
  const chips = state.refinements.map((r, i) => h("button", {
    type: "button", class: "chip", title: "Remove this refinement",
    onclick: () => go({ ...state, refinements: state.refinements.filter((_, j) => j !== i), offset: 0 }),
  }, refinementLabel(r), " ×"));
  return h("div", { class: "active-refinements" }, chips,
    h("button", { type: "button", class: "link", onclick: () => go({ ...state, refinements: [], offset: 0 }) }, "Clear refinements"));
}

// ---- Results ----------------------------------------------------------------------

let lastFacets = { key: null, facets: null };

async function runSearch(state, go, resultsBox, facetsBox) {
  resultsBox.replaceChildren(h("p", { class: "muted" }, "Searching…"));
  let data;
  const started = performance.now();
  // The facets count the hits, which a page, a sort, or a view does not
  // change: ask for them only when the condition does.
  const body = searchBody(state);
  const facetKey = JSON.stringify(body.query || null);
  if (lastFacets.key === facetKey) body.facets = false;
  try {
    data = await api("/api/entries/search", body);
  } catch (error) {
    resultsBox.replaceChildren(h("p", { class: "error" }, error.message));
    return;
  }
  if (data.facets) lastFacets = { key: facetKey, facets: data.facets };
  else data.facets = lastFacets.facets;
  const ms = Math.round(performance.now() - started);
  if (state.offset === 0) recordHistory(state, data.total);
  facetsBox.replaceChildren(...facetList(state, data.facets || {}, go));
  const first = data.total === 0 ? 0 : state.offset + 1;
  const last = state.offset + data.entries.length;
  const pages = Math.max(1, Math.ceil(data.total / pageSize));
  const pager = () => h("div", { class: "pager" },
    h("button", { disabled: state.offset === 0, onclick: () => go({ ...state, offset: state.offset - pageSize }) }, "Previous"),
    h("span", {}, `Page ${Math.floor(state.offset / pageSize) + 1} of ${pages.toLocaleString()}`),
    h("button", { disabled: last >= data.total, onclick: () => go({ ...state, offset: state.offset + pageSize }) }, "Next"));
  const sort = currentSort(state);
  const named = sortOptions.some(([key]) => key === sort);
  const missingBox = h("div", {});
  const chartBox = h("div", {});
  missingIds(state, missingBox);
  if (state.view === "chart" && data.total) chartView(state, go, chartBox);
  if (state.view === "stats" && data.total) statsView(state, go, chartBox);
  resultsBox.replaceChildren(...[
    h("div", { class: "results-head" },
      facetsToggle(resultsBox),
      h("strong", {}, `${data.total.toLocaleString()} ${data.total === 1 ? "entry" : "entries"}`),
      data.total ? h("span", { class: "muted" }, ` · showing ${first}–${last} · ${ms} ms`) : null,
      h("span", { class: "spacer" }),
      h("label", { class: "sort-control", title: "Sort by" }, icon("sort"),
        h("select", { "aria-label": "Sort by", onchange: (e) => go({ ...state, sort: e.target.value, offset: 0 }) },
          named ? null : h("option", { value: sort, selected: true }, sortLabel(sort)),
          sortOptions.filter(([key, , a]) => isAvailable(a) && (key !== "relevance" || words(state.text).length))
            .map(([key, label]) => h("option", { value: key, selected: key === sort }, label)))),
      iconButton("code", "The SQL of this search, in the SQL page", async () => {
        try { pendingSql = await searchSql(state); location.hash = "#/sql"; } catch (error) { toast(error.message); }
      }),
      savedMenu(state),
      exportMenu(state, data.total),
      h("div", { class: "view-toggle", role: "group", "aria-label": "Show results as" },
        [["cards", "Cards"], ["table", "Table"], ["chart", "Chart: how one attribute is distributed"], ["stats", "Stats: the results grouped by one or two attributes"]].map(([v, label]) => h("button", {
          type: "button", class: state.view === v ? "on" : null, "aria-pressed": String(state.view === v), title: label, "aria-label": label,
          onclick: () => go({ ...state, view: v }),
        }, icon(v), h("span", { class: "toggle-text" }, label.split(":")[0]))))),
    missingBox,
    data.total === 0
      ? h("div", { class: "panel" }, h("p", {}, "No entries match."),
        h("p", { class: "muted small" }, "Free text matches words in titles, keywords, molecule names, organisms, and authors. Try fewer words, or remove a refinement or condition."))
      : state.view === "chart" || state.view === "stats" ? chartBox
        : [state.view === "table" ? entriesTable(state, data.entries, go) : data.entries.map((e) => resultCard(e, state)), data.total > pageSize ? pager() : null],
  ].flat(Infinity).filter(Boolean));
}

// Download every hit, up to the server's 50,000, with the table's columns
// (or the default ones from the cards), as CSV or TSV.
const maxExport = 50000;

function exportMenu(state, total) {
  const columns = state.view === "table" ? tableColumns(state) : [...defaultColumns, ...conditionColumns(state).filter((c) => !defaultColumns.includes(c))];
  const run = async (format, button) => {
    const body = { ...searchBody(state), format, columns: columns.filter(isAvailable).slice(0, 40) };
    delete body.offset; delete body.limit; delete body.facets;
    button.disabled = true;
    try {
      const response = await fetch("/api/entries/export", {
        method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body),
      });
      if (!response.ok) {
        const data = await response.json().catch(() => null);
        throw new Error((data && data.error && data.error.message) || response.statusText);
      }
      const stamp = new Date().toISOString().slice(0, 10);
      saveBlob(await response.blob(), `zmine-entries-${stamp}.${format}`);
      if (total > maxExport) toast(`Saved the first ${maxExport.toLocaleString()} of ${total.toLocaleString()} entries`);
    } catch (error) {
      toast(`Download failed: ${error.message}`);
    } finally {
      button.disabled = false;
    }
  };
  const item = (format, label) => {
    const button = h("button", { type: "button", onclick: () => run(format, button) }, label);
    return button;
  };
  return h("details", { class: "menu export-menu" },
    h("summary", { title: "Download the results", "aria-label": "Download the results" }, icon("download")),
    h("div", { class: "menu-panel" },
      item("csv", "CSV"), item("tsv", "TSV"),
      h("p", { class: "muted small" }, `${state.view === "table" ? "The table's" : "The default"} columns, ${Math.min(total, maxExport).toLocaleString()} rows${total > maxExport ? " (the first)" : ""}.`)));
}

// The SQL of a search, from the server, with its values written in.
// `brief` selects only the title and the attributes searched on, which
// reads better than every column of the table.
async function searchSql(state, brief) {
  const columns = brief ? ["struct.title", ...searchedAttributes(state)]
    : state.view === "table" ? tableColumns(state) : [...defaultColumns, ...conditionColumns(state).filter((c) => !defaultColumns.includes(c))];
  const body = { ...searchBody(state), columns: columns.filter(isAvailable).slice(0, 40) };
  delete body.facets;
  return (await api("/api/entries/sql", body)).sql;
}

async function showSearchSql(box, state) {
  box.replaceChildren(h("p", { class: "muted" }, "Writing the SQL…"));
  let sql;
  try {
    sql = await searchSql(state, true);
  } catch (error) {
    box.replaceChildren(h("p", { class: "error" }, error.message));
    return;
  }
  const editor = h("textarea", { class: "sql-editor", spellcheck: "false", "aria-label": "SQL of the search" });
  editor.value = sql;
  editor.style.minHeight = `${Math.min(36, sql.split("\n").length + 2) * 1.5}em`;
  const status = h("span", { class: "muted small" });
  const output = h("div", {});
  const run = async () => {
    status.textContent = "Running…";
    try {
      const response = await fetch("/api/sql", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ sql: editor.value, format: "json" }) });
      const data = await response.json();
      if (!response.ok) throw new Error([data.error.message, data.error.detail].filter(Boolean).join(": "));
      status.textContent = `${data.row_count.toLocaleString()} rows · ${data.elapsed_ms} ms`;
      output.replaceChildren(resultTable(data));
    } catch (error) {
      status.textContent = "";
      output.replaceChildren(h("p", { class: "error sql-error" }, error.message));
    }
  };
  editor.addEventListener("keydown", (e) => { if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) { e.preventDefault(); run(); } });
  box.replaceChildren(
    h("p", { class: "muted small" }, "Each condition is an ", h("span", { class: "mono" }, "exists"), " subquery on its category's table, joined by entry (",
      h("span", { class: "mono" }, "pdbid"), "). Change it freely and run it here, or take it to the SQL console; changes do not go back to the builder."),
    editor,
    h("div", { class: "sql-bar" },
      h("button", { type: "button", class: "primary", onclick: run }, "Run"),
      h("button", { type: "button", onclick: () => copyText(editor.value, "the SQL") }, "Copy"),
      h("a", { href: "#/sql", onclick: () => { pendingSql = editor.value; } }, "Open in the SQL console"),
      h("span", { class: "spacer" }), status),
    output);
}

function sortLabel(sort) {
  const [attribute, direction] = sort.split(":");
  return `${attributeLabel(attribute)} (${direction === "desc" ? "descending" : "ascending"})`;
}

function facetList(state, facets, go) {
  const out = [];
  for (const panel of facetPanels) {
    const values = facets[panel.attribute];
    if (!values || !values.length) continue;
    const chosen = (v) => state.refinements.some((r) => r.attribute === panel.attribute && r.kind === panel.kind && r.value === String(v));
    const toggle = (v) => {
      const key = String(v);
      const refinements = chosen(v)
        ? state.refinements.filter((r) => !(r.attribute === panel.attribute && r.kind === panel.kind && r.value === key))
        : [...state.refinements, { kind: panel.kind, attribute: panel.attribute, value: key }];
      go({ ...state, refinements, offset: 0 });
    };
    const items = values.map((f) => h("li", {},
      h("button", { type: "button", class: chosen(f.value) ? "facet on" : "facet", onclick: () => toggle(f.value) },
        h("span", { class: "facet-label" }, panel.label(f.value)),
        h("span", { class: "facet-count" }, f.count.toLocaleString()))));
    const shown = 8;
    const closed = pref("closedFacets", []);
    out.push(h("details", {
      class: "facet-panel", open: closed.includes(panel.attribute) ? null : true,
      ontoggle: (e) => {
        const now = new Set(pref("closedFacets", []));
        if (e.currentTarget.open) now.delete(panel.attribute); else now.add(panel.attribute);
        setPref("closedFacets", [...now]);
      },
    },
    h("summary", {}, h("h3", {}, panel.title)),
    h("ul", {}, items.slice(0, shown)),
    items.length > shown ? h("details", {}, h("summary", { class: "small" }, `${items.length - shown} more`), h("ul", {}, items.slice(shown))) : null));
  }
  return out;
}

function resultCard(e, state) {
  const searched = conditionColumns(state);
  const shownSearched = searched.slice(0, 3);
  const id = e.pdbid;
  const authors = e["audit_author.name"] || [];
  const molecules = e["entity.pdbx_description"] || [];
  const ligands = (e["pdbx_entity_nonpoly.comp_id"] || []).filter((c) => !waterIds.has(c));
  const organisms = e["zmine.organism"] || [];
  const method = (e["exptl.method"] || []).map(titleCase).join(", ");
  const resolution = present(e["zmine.resolution"]) ? `${Number(e["zmine.resolution"]).toFixed(2)} Å` : null;
  const href = "#/entry/" + encodeURIComponent(id);
  return h("article", { class: "result-card" },
    h("a", { href, class: "result-picture", tabindex: "-1", "aria-hidden": "true" }, entryPicture(id, "thumb")),
    h("div", { class: "result-body" },
    h("div", { class: "result-id" }, selectBox(id), h("a", { href, class: "mono" }, id.toUpperCase()),
      present(e["struct_keywords.pdbx_keywords"]) ? h("span", { class: "tag" }, titleCase(e["struct_keywords.pdbx_keywords"])) : null),
    h("a", { href, class: "result-title" }, e["struct.title"] || "(no title)"),
    authors.length ? h("div", { class: "muted small" }, authors.slice(0, 4).join(", ") + (authors.length > 4 ? ", et al." : "")) : null,
    facts([
      ["Released", e["zmine.initial_release_date"]],
      ["Method", [method, resolution].filter(present).join(" · ")],
      ["Organism", organisms.slice(0, 3).map(organismName).join(", ") + (organisms.length > 3 ? ` and ${organisms.length - 3} more` : "")],
      ["Macromolecule", molecules.slice(0, 3).join("; ") + (molecules.length > 3 ? ` and ${molecules.length - 3} more` : "")],
      ["Ligands", ligands.length ? joined(ligands.slice(0, 12).map((c) => compoundCell(c))) : null],
    ], true),
    searched.length ? h("dl", { class: "facts wide searched" },
      shownSearched.map((c) => [h("dt", { title: c }, attributeLabel(c)), h("dd", {}, cellValue(c, e[c]))]),
      searched.length > shownSearched.length
        ? [h("dt", {}, ""), h("dd", { class: "muted small" }, `+${searched.length - shownSearched.length} more searched attributes; see the Table view`)]
        : null) : null));
}

// Values the archive writes in capitals, shown in the usual spelling.
const displayCase = { "exptl.method": titleCase, "struct_keywords.pdbx_keywords": titleCase, "zmine.organism": organismName };

function cellValue(name, v) {
  if (name === "pdbx_entity_nonpoly.comp_id" && Array.isArray(v)) v = v.filter((c) => !waterIds.has(c));
  if (!present(v)) return h("span", { class: "null" }, "—");
  const shape = displayCase[name] || String;
  if (Array.isArray(v)) {
    const shown = v.slice(0, 4).map((x) => shape(x));
    return shown.join(", ") + (v.length > 4 ? ` +${v.length - 4}` : "");
  }
  if (displayCase[name]) return shape(v);
  if (name === "zmine.resolution") return Number(v).toFixed(2);
  if (typeof v === "number" && !Number.isInteger(v)) return String(Number(v.toPrecision(6)));
  return String(v);
}

// The Columns menu: every column with a switch, so that a column switched
// off can be switched on again; an added column can also be taken off the
// list. It stays open while it is used, across the redraws its switches
// cause.
let columnsMenuOpen = false;

// An open menu closes on a click outside it.
document.addEventListener("mousedown", (e) => {
  for (const menu of document.querySelectorAll(".columns-menu[open], details.menu[open]")) {
    if (!menu.contains(e.target)) menu.open = false;
  }
});

function columnsMenu(state, go) {
  const all = allColumns(state);
  const searched = new Set(searchedAttributes(state));
  const shown = all.filter((c) => !isHidden(state, c)).length;
  const toggle = (name, on) => {
    const hidden = (state.hidden || []).filter((c) => c !== name);
    go({ ...state, hidden: on ? hidden : [...hidden, name] });
  };
  const adder = attributePicker(null, (name) => {
    go({ ...state, columns: [...state.columns.filter((c) => c !== name), name], hidden: (state.hidden || []).filter((c) => c !== name) });
  }, { placeholder: "+ Add a column", filter: (a) => a.name !== "pdbid" && !all.includes(a.name) });
  return h("details", {
    class: "columns-menu", open: columnsMenuOpen ? true : null,
    ontoggle: (e) => { columnsMenuOpen = e.currentTarget.open; },
  },
  h("summary", {}, `Columns (${shown} of ${all.length})`),
  h("div", { class: "columns-panel" },
    h("ul", {}, all.map((name) => h("li", {},
      h("label", { title: describe(name) || name },
        h("input", { type: "checkbox", checked: !isHidden(state, name), onchange: (e) => toggle(name, e.target.checked) }),
        " ", attributeLabel(name),
        searched.has(name) ? h("span", { class: "searched-key", title: "Searched on" }) : null),
      state.columns.includes(name) && !defaultColumns.includes(name)
        ? h("button", {
          type: "button", class: "link", title: "Take this column off the list",
          onclick: () => go({ ...state, columns: state.columns.filter((c) => c !== name), hidden: (state.hidden || []).filter((c) => c !== name) }),
        }, "remove")
        : null))),
    h("div", { class: "picker-host" }, adder),
    h("button", { type: "button", class: "link", onclick: () => go({ ...state, columns: [...defaultColumns], hidden: [] }) }, "Reset to the default columns"),
    tableTemplates(state, go)));
}

// A wide table in a frame that scrolls both ways, with a horizontal scroll
// bar of its own that sticks to the bottom of the window while the table is
// in view: the frame's own bar is at the frame's bottom, often below the
// window, and macOS hides scroll bars until one scrolls.
function framed(table) {
  const frame = h("div", { class: "table-frame" }, table);
  const inner = h("div", { class: "hscroll-inner" });
  const bar = h("div", { class: "hscroll", "aria-hidden": "true" }, inner);
  bar.addEventListener("scroll", () => { if (frame.scrollLeft !== bar.scrollLeft) frame.scrollLeft = bar.scrollLeft; });
  frame.addEventListener("scroll", () => { if (bar.scrollLeft !== frame.scrollLeft) bar.scrollLeft = frame.scrollLeft; });
  const fit = () => {
    inner.style.width = frame.scrollWidth + "px";
    bar.hidden = frame.scrollWidth <= frame.clientWidth + 1;
  };
  requestAnimationFrame(fit);
  if (window.ResizeObserver) new ResizeObserver(fit).observe(frame);
  return h("div", { class: "table-wrap" }, frame, bar);
}

// Results as a table: PDB ID and the columns of the Columns menu. A column
// of one value per entry sorts by clicking its heading. The table scrolls
// inside a frame of the window's height, so that its horizontal scroll bar
// is always in view, with the heading row and the PDB IDs kept in place.
function entriesTable(state, entries, go) {
  const { attribute: sortAttribute, direction } = sortOf(state);
  const heading = (name) => {
    const a = attributeInfo(name);
    const sortable = a && a.single && a.available;
    const active = sortAttribute === name;
    const label = attributeLabel(name);
    const next = active && direction === "asc" ? "desc" : "asc";
    const searched = conditionColumns(state).includes(name);
    return h("th", {
      class: [a && a.kind === "number" ? "num" : "", searched ? "searched" : ""].join(" ").trim() || null,
      title: (searched ? "Searched on. " : "") + (describe(name) || name),
    },
      sortable
        ? h("button", { type: "button", class: active ? "sort on" : "sort", onclick: () => go({ ...state, sort: `${name}:${next}`, offset: 0 }) },
          label, active ? (direction === "asc" ? " ▲" : " ▼") : "")
        : label);
  };
  const columns = tableColumns(state);
  const { dropped } = requestedColumns(state);
  return h("div", {},
    h("div", { class: "table-tools" },
      columnsMenu(state, go),
      searchedAttributes(state).length ? h("span", { class: "muted small" }, h("span", { class: "searched-key" }), " searched on") : null,
      dropped.length ? h("span", { class: "muted small" }, `${dropped.length} more ${dropped.length === 1 ? "column" : "columns"} not shown (at most ${maxExtraColumns} beyond the standard ones): ${dropped.map(attributeLabel).join(", ")}`) : null),
    framed(h("table", { class: "results-table" },
      h("thead", {}, h("tr", {}, heading("pdbid"), columns.map(heading))),
      h("tbody", {}, entries.map((e) => h("tr", {},
        h("td", { class: "id" }, selectBox(e.pdbid), " ", h("a", { href: "#/entry/" + encodeURIComponent(e.pdbid) }, e.pdbid.toUpperCase())),
        columns.map((c) => {
          const a = attributeInfo(c);
          if (dropped.includes(c)) return h("td", { class: "null" }, "…");
          return h("td", { class: a && a.kind === "number" ? "num" : (c === "struct.title" ? "title-cell" : null) }, cellValue(c, e[c]));
        })))))));
}
