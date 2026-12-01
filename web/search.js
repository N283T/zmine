// Entry search, after RCSB PDB's: one box for free text, refinements by
// method, resolution, organism, and so on beside the results, and the
// condition builder of the first version as "Advanced search". Loaded before
// app.js, whose helpers it uses at call time. The whole search lives in the
// URL (#/search?q=...&f=...&a=...&sort=...&page=...), so that a search can
// be bookmarked and shared.
"use strict";

const pageSize = 25;

// ---- State in the URL --------------------------------------------------------

const sortOptions = [
  ["newest", "Newest release", "zmine.initial_release_date", "desc"],
  ["oldest", "Oldest release", "zmine.initial_release_date", "asc"],
  ["resolution", "Best resolution", "zmine.resolution", "asc"],
  ["id", "PDB ID", "pdbid", "asc"],
];

// state: {text, refinements: [{kind, attribute, value}], advanced: {logic, rows} | null, sort, page}
function searchHash(state) {
  const params = new URLSearchParams();
  if (state.text) params.set("q", state.text);
  if (state.refinements && state.refinements.length) {
    params.set("f", JSON.stringify(state.refinements.map((r) => [r.kind, r.attribute, r.value])));
  }
  if (state.advanced && state.advanced.rows.some(rowUsed)) params.set("a", JSON.stringify(state.advanced));
  if (state.sort && state.sort !== "newest") params.set("sort", state.sort);
  if (state.page) params.set("page", String(state.page + 1));
  const query = params.toString();
  return "#/search" + (query ? "?" + query : "");
}

function parseState(params) {
  const json = (key, fallback) => {
    try { return params.has(key) ? JSON.parse(params.get(key)) : fallback; } catch { return fallback; }
  };
  const refinements = json("f", []).filter(Array.isArray).map(([kind, attribute, value]) => ({ kind, attribute, value: String(value) }));
  const advanced = json("a", null);
  return {
    text: params.get("q") || "",
    refinements,
    advanced: advanced && Array.isArray(advanced.rows) ? advanced : null,
    sort: sortOptions.some(([key]) => key === params.get("sort")) ? params.get("sort") : "newest",
    page: Math.max(0, (parseInt(params.get("page"), 10) || 1) - 1),
  };
}

// Opens a search for entries whose attribute has the value, as a refinement.
function findEntriesWith(attribute, value) {
  location.hash = searchHash({ refinements: [{ kind: "is", attribute, value: String(value) }] });
}

// ---- Free text -----------------------------------------------------------------

// Free text matches an entry when every word is found in at least one of
// these, as RCSB's basic search does across its fields.
const textAttributes = [
  "struct.title", "struct_keywords.text", "entity.pdbx_description",
  "zmine.organism", "audit_author.name",
];

function isAvailable(name) {
  const a = attributes.find((x) => x.name === name);
  return a && a.available;
}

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
  { attribute: "zmine.organism", title: "Organism", kind: "is", label: (v) => v },
  { attribute: "entity_poly.type", title: "Polymer Type", kind: "is", label: (v) => polymerTypes[String(v).toLowerCase()] || v },
  { attribute: "struct_keywords.pdbx_keywords", title: "Classification", kind: "is", label: titleCase },
  { attribute: "zmine.initial_release_date", title: "Release Year", kind: "year", label: (v) => String(v) },
];

function titleCase(v) {
  return String(v).toLowerCase().replace(/(^|[\s(/-])([a-z])/g, (_, a, b) => a + b.toUpperCase());
}

function refinementLabel(r) {
  const panel = facetPanels.find((p) => p.attribute === r.attribute && p.kind === r.kind);
  if (panel) return `${panel.title}: ${panel.label(r.value)}`;
  const names = {
    "chem_comp.id": "Component", "pdbx_entity_nonpoly.comp_id": "Ligand", "pdbx_molecule.prd_id": "BIRD",
  };
  return `${names[r.attribute] || r.attribute}: ${r.value}`;
}

function refinementNodes(r) {
  if (r.kind === "year") {
    return [
      { type: "terminal", attribute: r.attribute, operator: "greater_or_equal", value: `${r.value}-01-01` },
      { type: "terminal", attribute: r.attribute, operator: "less_or_equal", value: `${r.value}-12-31` },
    ];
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

function searchBody(state) {
  const all = [];
  for (const word of words(state.text)) {
    const group = wordNodes(word);
    if (group.nodes.length) all.push(group);
  }
  // Refinements of one attribute are alternatives; of different ones, all apply.
  const byAttribute = new Map();
  for (const r of state.refinements) {
    if (!isAvailable(r.attribute)) continue;
    if (!byAttribute.has(r.attribute)) byAttribute.set(r.attribute, []);
    byAttribute.get(r.attribute).push({ type: "group", logical_operator: "and", nodes: refinementNodes(r) });
  }
  for (const nodes of byAttribute.values()) all.push({ type: "group", logical_operator: "or", nodes });
  if (state.advanced) {
    const nodes = state.advanced.rows.filter(rowUsed).map((row) => {
      const node = { type: "terminal", attribute: row.attribute, operator: row.operator };
      if (row.operator !== "exists") node.value = String(row.value).trim();
      if (row.negation) node.negation = true;
      return node;
    });
    if (nodes.length) all.push({ type: "group", logical_operator: state.advanced.logic === "or" ? "or" : "and", nodes });
  }
  const [, , attribute, direction] = sortOptions.find(([key]) => key === state.sort) || sortOptions[0];
  const body = {
    sort: isAvailable(attribute) ? { attribute, direction } : { attribute: "pdbid", direction: "asc" },
    offset: state.page * pageSize,
    limit: pageSize,
    facets: true,
  };
  if (all.length) body.query = { type: "group", logical_operator: "and", nodes: all };
  return body;
}

// ---- Advanced search -------------------------------------------------------------

const operatorLabels = {
  contains_phrase: "contains",
  exact_match: "is",
  equals: "=",
  less: "<",
  less_or_equal: "≤",
  greater: ">",
  greater_or_equal: "≥",
  exists: "has a value",
};

function usableAttributes() {
  return attributes.filter((a) => a.available);
}

function placeholder(attribute) {
  switch (attribute.kind) {
    case "date": return "YYYY-MM-DD";
    case "number": return "number";
    default: return "value";
  }
}

function builderRow(advanced, row, index, rerender) {
  const attribute = attributes.find((a) => a.name === row.attribute) || usableAttributes()[0];
  const attrSelect = h("select", {
    class: "attr", "aria-label": "Attribute",
    onchange: (e) => {
      row.attribute = e.target.value;
      const next = attributes.find((a) => a.name === row.attribute);
      if (!next.operators.includes(row.operator)) row.operator = next.operators[0];
      rerender();
    },
  }, usableAttributes().map((a) => h("option", { value: a.name, selected: a.name === attribute.name, title: a.description }, a.name)));
  const opSelect = h("select", {
    "aria-label": "Operator",
    onchange: (e) => { row.operator = e.target.value; rerender(); },
  }, attribute.operators.map((op) => h("option", { value: op, selected: op === row.operator }, operatorLabels[op] || op)));
  const notBox = h("label", { class: "muted" },
    h("input", { type: "checkbox", checked: row.negation, onchange: (e) => { row.negation = e.target.checked; } }), " not");
  const input = row.operator === "exists" ? null : h("input", {
    class: "value", value: row.value || "", placeholder: placeholder(attribute), "aria-label": "Value",
    type: attribute.kind === "date" ? "date" : "text",
    oninput: (e) => { row.value = e.target.value; },
  });
  const remove = h("button", {
    type: "button", class: "icon", title: "Remove condition", "aria-label": "Remove condition",
    disabled: advanced.rows.length === 1,
    onclick: () => { advanced.rows.splice(index, 1); rerender(); },
  }, "×");
  return h("div", { class: "row" }, attrSelect, notBox, opSelect, input, remove);
}

function advancedPanel(state, submit) {
  const advanced = state.advanced
    ? JSON.parse(JSON.stringify(state.advanced))
    : { logic: "and", rows: [{ attribute: "zmine.resolution", operator: "less_or_equal", value: "" }] };
  const form = h("form", { class: "builder panel", onsubmit: (e) => { e.preventDefault(); submit(advanced); } });
  function rerender() {
    form.replaceChildren(...[
      h("div", { class: "logic" }, "Match",
        h("select", { "aria-label": "Combine conditions", onchange: (e) => { advanced.logic = e.target.value; } },
          h("option", { value: "and", selected: advanced.logic === "and" }, "all"),
          h("option", { value: "or", selected: advanced.logic === "or" }, "any")),
        "of these conditions, together with the search text and refinements"),
      advanced.rows.map((row, i) => builderRow(advanced, row, i, rerender)),
      h("div", { class: "actions" },
        h("button", {
          type: "button",
          onclick: () => { advanced.rows.push({ attribute: "struct.title", operator: "contains_phrase", value: "" }); rerender(); },
        }, "+ Condition"),
        h("span", { class: "spacer" }),
        state.advanced ? h("button", { type: "button", onclick: () => submit(null) }, "Clear") : null,
        h("button", { class: "primary", type: "submit" }, "Apply")),
    ].flat(Infinity).filter(Boolean));
  }
  rerender();
  return h("details", { class: "advanced", open: state.advanced ? true : null },
    h("summary", {}, "Advanced search"),
    h("p", { class: "muted small" }, "Conditions on any attribute of the loaded categories and zmine's summaries."),
    form);
}

// ---- Page --------------------------------------------------------------------------

const searchExamples = ["hemoglobin", "kinase Homo sapiens", "HEM", "P69905", "\"spike glycoprotein\"", "4HHB"];

function searchBox(state, go) {
  const input = h("input", {
    class: "search-input", type: "search", name: "q", value: state.text,
    placeholder: "Search by PDB ID, title, molecule name, organism, author, ligand ID, or UniProt accession",
    "aria-label": "Search entries", autocomplete: "off", spellcheck: "false",
  });
  return h("form", {
    class: "search-box",
    onsubmit: (e) => { e.preventDefault(); go({ ...state, text: input.value.trim(), page: 0 }); },
  },
  h("div", { class: "search-row" }, input, h("button", { class: "primary", type: "submit" }, "Search")),
  h("div", { class: "examples small" }, h("span", { class: "muted" }, "Try:"),
    searchExamples.map((x) => h("a", { href: searchHash({ text: x }) }, x))));
}

function renderSearch(params) {
  const state = parseState(params);
  const go = (next) => { location.hash = searchHash(next); };
  const resultsBox = h("div", { class: "search-results" }, h("p", { class: "muted" }, "Searching…"));
  const facetsBox = h("aside", { class: "facets" });
  const blank = !state.text && !state.refinements.length && !state.advanced;

  show(
    blank ? h("div", { class: "hero" },
      h("h1", {}, "Search the PDB"),
      h("p", { class: "sub" }, `${info.entries.toLocaleString()} entries in this database. Search, then narrow the results with the refinements on the left.`)) : null,
    searchBox(state, go),
    activeRefinements(state, go),
    advancedPanel(state, (advanced) => go({ ...state, advanced, page: 0 })),
    h("div", { class: "search-layout" }, facetsBox, resultsBox));
  document.title = state.text ? `${state.text} · zmine` : "zmine";
  runSearch(state, go, resultsBox, facetsBox);
}

function activeRefinements(state, go) {
  if (!state.refinements.length && !state.advanced) return null;
  const chips = state.refinements.map((r, i) => h("button", {
    type: "button", class: "chip", title: "Remove this refinement",
    onclick: () => go({ ...state, refinements: state.refinements.filter((_, j) => j !== i), page: 0 }),
  }, refinementLabel(r), " ×"));
  if (state.advanced) {
    chips.push(h("button", { type: "button", class: "chip", onclick: () => go({ ...state, advanced: null, page: 0 }) }, "Advanced conditions ×"));
  }
  return h("div", { class: "active-refinements" }, chips,
    h("button", { type: "button", class: "link", onclick: () => go({ text: state.text }) }, "Clear all"));
}

async function runSearch(state, go, resultsBox, facetsBox) {
  let data;
  const started = performance.now();
  try {
    data = await api("/api/entries/search", searchBody(state));
  } catch (error) {
    resultsBox.replaceChildren(h("p", { class: "error" }, error.message));
    return;
  }
  const ms = Math.round(performance.now() - started);
  facetsBox.replaceChildren(...facetList(state, data.facets || {}, go));
  const first = data.total === 0 ? 0 : state.page * pageSize + 1;
  const last = state.page * pageSize + data.entries.length;
  const pages = Math.max(1, Math.ceil(data.total / pageSize));
  const pager = () => h("div", { class: "pager" },
    h("button", { disabled: state.page === 0, onclick: () => go({ ...state, page: state.page - 1 }) }, "Previous"),
    h("span", {}, `Page ${state.page + 1} of ${pages.toLocaleString()}`),
    h("button", { disabled: last >= data.total, onclick: () => go({ ...state, page: state.page + 1 }) }, "Next"));
  resultsBox.replaceChildren(...[
    h("div", { class: "results-head" },
      h("strong", {}, `${data.total.toLocaleString()} ${data.total === 1 ? "entry" : "entries"}`),
      data.total ? h("span", { class: "muted" }, ` · showing ${first}–${last} · ${ms} ms`) : null,
      h("span", { class: "spacer" }),
      h("label", { class: "muted small" }, "Sort by ",
        h("select", { onchange: (e) => go({ ...state, sort: e.target.value, page: 0 }) },
          sortOptions.filter(([, , a]) => isAvailable(a)).map(([key, label]) => h("option", { value: key, selected: key === state.sort }, label))))),
    data.total === 0
      ? h("div", { class: "panel" }, h("p", {}, "No entries match."),
        h("p", { class: "muted small" }, "Free text matches words in titles, keywords, molecule names, organisms, and authors. Try fewer words, or remove a refinement."))
      : [data.entries.map(resultCard), data.total > pageSize ? pager() : null],
  ].flat(Infinity).filter(Boolean));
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
      go({ ...state, refinements, page: 0 });
    };
    const items = values.map((f) => h("li", {},
      h("button", { type: "button", class: chosen(f.value) ? "facet on" : "facet", onclick: () => toggle(f.value) },
        h("span", { class: "facet-label" }, panel.label(f.value)),
        h("span", { class: "facet-count" }, f.count.toLocaleString()))));
    const shown = 8;
    out.push(h("div", { class: "facet-panel" },
      h("h3", {}, panel.title),
      h("ul", {}, items.slice(0, shown)),
      items.length > shown ? h("details", {}, h("summary", { class: "small" }, `${items.length - shown} more`), h("ul", {}, items.slice(shown))) : null));
  }
  return out;
}

function resultCard(e) {
  const id = e.pdbid;
  const authors = e["audit_author.name"] || [];
  const molecules = e["entity.pdbx_description"] || [];
  const ligands = (e["pdbx_entity_nonpoly.comp_id"] || []).filter((c) => !waterIds.has(c));
  const organisms = e["zmine.organism"] || [];
  const method = (e["exptl.method"] || []).map(titleCase).join(", ");
  const resolution = present(e["zmine.resolution"]) ? `${Number(e["zmine.resolution"]).toFixed(2)} Å` : null;
  const href = "#/entry/" + encodeURIComponent(id);
  return h("article", { class: "result-card" },
    h("div", { class: "result-id" }, h("a", { href, class: "mono" }, id.toUpperCase()),
      present(e["struct_keywords.pdbx_keywords"]) ? h("span", { class: "tag" }, titleCase(e["struct_keywords.pdbx_keywords"])) : null),
    h("a", { href, class: "result-title" }, e["struct.title"] || "(no title)"),
    authors.length ? h("div", { class: "muted small" }, authors.slice(0, 4).join(", ") + (authors.length > 4 ? ", et al." : "")) : null,
    facts([
      ["Released", e["zmine.initial_release_date"]],
      ["Method", [method, resolution].filter(present).join(" · ")],
      ["Organism", organisms.slice(0, 3).join(", ") + (organisms.length > 3 ? ` and ${organisms.length - 3} more` : "")],
      ["Macromolecule", molecules.slice(0, 3).join("; ") + (molecules.length > 3 ? ` and ${molecules.length - 3} more` : "")],
      ["Ligands", ligands.length ? joined(ligands.slice(0, 12).map((c) => compoundCell(c))) : null],
    ], true));
}
