// The zmine browser front end. Plain JavaScript, no build step; every page
// is built from the JSON API of `zmine serve` (docs/GUI.md).
"use strict";

const main = document.getElementById("main");
let attributes = null;
let info = null;

// Element builder. Strings become text nodes, so nothing from the database
// is ever parsed as HTML.
function h(tag, props, ...children) {
  const el = document.createElement(tag);
  for (const [key, value] of Object.entries(props || {})) {
    if (value === undefined || value === null || value === false) continue;
    if (key.startsWith("on")) el.addEventListener(key.slice(2), value);
    else if (key === "class") el.className = value;
    else el.setAttribute(key, value === true ? "" : value);
  }
  for (const child of children.flat(Infinity)) {
    if (child === null || child === undefined || child === false) continue;
    el.append(child instanceof Node ? child : String(child));
  }
  return el;
}

async function api(path, body) {
  const options = body === undefined ? {} : {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  };
  const response = await fetch(path, options);
  const data = await response.json().catch(() => null);
  if (!response.ok) {
    const error = (data && data.error) || { message: response.statusText };
    throw new Error(error.message + (error.subject ? ": " + error.subject : ""));
  }
  return data;
}

function show(...nodes) {
  main.replaceChildren(...nodes.flat(Infinity).filter((n) => n !== null && n !== undefined && n !== false));
}

function showError(error) {
  show(h("p", { class: "error" }, String(error.message || error)));
}

function value(v) {
  if (v === null || v === undefined) return h("span", { class: "null" }, "—");
  if (Array.isArray(v)) return v.length ? v.join(", ") : h("span", { class: "null" }, "—");
  if (typeof v === "object") return JSON.stringify(v);
  return String(v);
}

function entryLink(id) {
  return h("a", { href: "#/entry/" + encodeURIComponent(id) }, id);
}

// A table of objects; `columns` is a list of [key, label, numeric?].
function table(rows, columns, cell) {
  return h("div", { class: "scroll" }, h("table", {},
    h("thead", {}, h("tr", {}, columns.map(([, label, num]) => h("th", { class: num ? "num" : null }, label)))),
    h("tbody", {}, rows.map((row) => h("tr", {}, columns.map(([key, , num]) =>
      h("td", { class: num ? "num" : null }, cell ? cell(key, row[key], row) : value(row[key]))))))));
}

// ---- Search ----------------------------------------------------------------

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

const searchState = {
  logic: "and",
  rows: [{ attribute: "struct.title", operator: "contains_phrase", value: "" }],
  sort: "pdbid",
  direction: "asc",
  offset: 0,
  limit: 25,
};

function usableAttributes() {
  return attributes.filter((a) => a.available);
}

function buildQuery() {
  const nodes = [];
  for (const row of searchState.rows) {
    if (row.operator !== "exists" && row.value.trim() === "") continue;
    const node = { type: "terminal", attribute: row.attribute, operator: row.operator };
    if (row.operator !== "exists") node.value = row.value.trim();
    if (row.negation) node.negation = true;
    nodes.push(node);
  }
  const body = {
    sort: { attribute: searchState.sort, direction: searchState.direction },
    offset: searchState.offset,
    limit: searchState.limit,
  };
  if (nodes.length) body.query = { type: "group", logical_operator: searchState.logic, nodes };
  return body;
}

function placeholder(attribute) {
  switch (attribute.kind) {
    case "date": return "YYYY-MM-DD";
    case "number": return "number";
    default: return "value";
  }
}

function builderRow(row, index, rerender) {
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
    class: "value", value: row.value, placeholder: placeholder(attribute), "aria-label": "Value",
    type: attribute.kind === "date" ? "date" : "text",
    oninput: (e) => { row.value = e.target.value; },
  });
  const remove = h("button", {
    type: "button", class: "icon", title: "Remove condition", "aria-label": "Remove condition",
    disabled: searchState.rows.length === 1,
    onclick: () => { searchState.rows.splice(index, 1); rerender(); },
  }, "×");
  return h("div", { class: "row" }, attrSelect, notBox, opSelect, input, remove);
}

function renderSearch() {
  const resultsBox = h("div", {});
  const form = h("form", { class: "builder panel", onsubmit: (e) => { e.preventDefault(); searchState.offset = 0; run(); } });
  const sortable = usableAttributes().filter((a) => a.single);

  function rerender() {
    form.replaceChildren(
      h("div", { class: "logic" }, "Match",
        h("select", { "aria-label": "Combine conditions", onchange: (e) => { searchState.logic = e.target.value; } },
          h("option", { value: "and", selected: searchState.logic === "and" }, "all"),
          h("option", { value: "or", selected: searchState.logic === "or" }, "any")),
        "of these conditions"),
      ...searchState.rows.map((row, i) => builderRow(row, i, rerender)),
      h("div", { class: "actions" },
        h("button", {
          type: "button",
          onclick: () => { searchState.rows.push({ attribute: "zmine.resolution", operator: "less_or_equal", value: "" }); rerender(); },
        }, "+ Condition"),
        h("span", { class: "spacer" }),
        h("label", { class: "muted" }, "Sort ",
          h("select", { "aria-label": "Sort by", onchange: (e) => { searchState.sort = e.target.value; } },
            sortable.map((a) => h("option", { value: a.name, selected: a.name === searchState.sort }, a.name)))),
        h("select", { "aria-label": "Sort direction", onchange: (e) => { searchState.direction = e.target.value; } },
          h("option", { value: "asc", selected: searchState.direction === "asc" }, "ascending"),
          h("option", { value: "desc", selected: searchState.direction === "desc" }, "descending")),
        h("button", { class: "primary", type: "submit" }, "Search")));
  }

  async function run() {
    resultsBox.replaceChildren(h("p", { class: "muted" }, "Searching…"));
    try {
      const started = performance.now();
      const data = await api("/api/entries/search", buildQuery());
      const ms = Math.round(performance.now() - started);
      resultsBox.replaceChildren(results(data, ms, run));
    } catch (error) {
      resultsBox.replaceChildren(h("p", { class: "error" }, error.message));
    }
  }

  rerender();
  show(h("h1", {}, "Search entries"),
    h("p", { class: "sub" }, "Conditions over the loaded categories and zmine's summaries."),
    form, resultsBox);
  run();
}

function results(data, ms, rerun) {
  const first = data.total === 0 ? 0 : searchState.offset + 1;
  const last = searchState.offset + data.entries.length;
  const pager = h("div", { class: "pager" },
    `${first}–${last} of ${data.total.toLocaleString()} entries`,
    h("span", { class: "muted" }, ` (${ms} ms)`),
    h("span", { class: "spacer" }),
    h("button", {
      disabled: searchState.offset === 0,
      onclick: () => { searchState.offset = Math.max(0, searchState.offset - searchState.limit); rerun(); },
    }, "Previous"),
    h("button", {
      disabled: last >= data.total,
      onclick: () => { searchState.offset += searchState.limit; rerun(); },
    }, "Next"));
  const columns = [
    ["pdbid", "PDB ID"],
    ["struct.title", "Title"],
    ["exptl.method", "Method"],
    ["zmine.resolution", "Resolution (Å)", true],
    ["zmine.initial_release_date", "Released"],
  ];
  return h("div", {}, pager, table(data.entries, columns, (key, v) => {
    if (key === "pdbid") return h("span", { class: "id" }, entryLink(v));
    if (key === "zmine.resolution" && v !== null) return Number(v).toFixed(2);
    if (key === "zmine.initial_release_date") return h("span", { class: "nowrap" }, value(v));
    return value(v);
  }));
}

// ---- Entry -----------------------------------------------------------------

function stat(label, v) {
  return h("div", { class: "stat" }, h("div", { class: "k" }, label), h("div", { class: "v" }, value(v)));
}

async function renderEntry(id) {
  show(h("p", { class: "muted" }, "Loading " + id + "…"));
  let entry;
  try {
    entry = await api("/api/entries/" + encodeURIComponent(id));
  } catch (error) {
    return showError(error);
  }
  const o = entry.overview || {};
  const a = entry.atom_site || {};
  const s = entry.source || {};
  const ids = entry.extended_pdbid ? `${entry.pdbid} · ${entry.extended_pdbid}` : entry.pdbid;
  show(
    h("h1", {}, h("span", { class: "mono" }, entry.pdbid.toUpperCase()), " ", o["struct.title"] || ""),
    h("p", { class: "sub" }, ids),
    h("div", { class: "grid" },
      stat("Method", o["exptl.method"]),
      stat("Resolution (Å)", o["zmine.resolution"] === null ? null : Number(o["zmine.resolution"]).toFixed(2)),
      stat("Released", o["zmine.initial_release_date"]),
      stat("Models", a.model_count),
      stat("atom_site rows", a.row_count),
      stat("Alternate locations", a.altloc_id_count),
      stat("Entities", entry.entities.length),
      stat("Chains", entry.chains.length),
      stat("Assemblies", entry.assemblies.length),
      stat("Import warnings", entry.warning_count)),
    h("h2", {}, "Entities"),
    table(entry.entities, [
      ["entity_id", "Entity"], ["type", "Type"], ["sequence_length", "Length", true],
      ["chain_count", "Chains", true], ["observed_chain_count", "Observed", true],
      ["microheterogeneous_position_count", "Microhet.", true],
    ]),
    h("h2", {}, "Chains"),
    table(entry.chains, [
      ["label_asym_id", "Chain"], ["auth_asym_id", "Author"], ["entity_id", "Entity"],
      ["residue_count", "Residues", true], ["atom_count", "Atoms", true],
      ["unobserved_residue_count", "Unobserved", true], ["incomplete_residue_count", "Incomplete", true],
      ["altloc_atom_count", "Altloc atoms", true], ["b_iso_mean", "Mean B", true],
    ], (key, v) => key === "b_iso_mean" && v !== null ? Number(v).toFixed(1) : value(v)),
    h("h2", {}, "Assemblies"),
    table(entry.assemblies, [
      ["assembly_id", "Assembly"], ["oligomeric_count", "Oligomeric", true],
      ["chain_count", "Chains", true], ["polymer_chain_count", "Polymer chains", true],
      ["atom_count", "Atoms", true], ["entities", "Entities × copies"],
    ], (key, v) => key === "entities" ? v.map((e) => `${e.entity_id}×${e.copy_count}`).join(", ") : value(v)),
    h("h2", {}, "Elements"),
    h("div", { class: "tags" }, entry.elements.map((e) => h("span", { class: "tag" }, `${e.type_symbol} ${e.atom_count}`))),
    h("h2", {}, "Categories"),
    h("div", { class: "tags" }, entry.categories.map((c) =>
      h("a", { class: "tag", href: `#/entry/${encodeURIComponent(entry.pdbid)}/category/${c.name}` }, `${c.name} (${c.rows})`))),
    h("h2", {}, "Source"),
    h("p", { class: "mono muted" }, s.source_path || "unknown",
      s.loaded_at ? ` · loaded ${s.loaded_at} · run ${s.run_id}` : ""),
  );
  document.title = `${entry.pdbid.toUpperCase()} · zmine`;
}

async function renderCategory(id, name) {
  show(h("p", { class: "muted" }, "Loading…"));
  let data;
  try {
    data = await api(`/api/entries/${encodeURIComponent(id)}/categories/${encodeURIComponent(name)}`);
  } catch (error) {
    return showError(error);
  }
  // Columns with no value in any row are hidden unless asked for.
  const filled = data.columns.filter((c) => data.rows.some((r) => r[c] !== null));
  let all = false;
  const box = h("div", {});
  // Component and PRD ids open their compound page.
  const linked = info.chem_schema ? {
    chem_comp: ["id"], pdbx_entity_nonpoly: ["comp_id"], pdbx_molecule: ["prd_id"],
  }[data.category] || [] : [];
  function draw() {
    const columns = (all ? data.columns : filled).map((c) => [c, c]);
    box.replaceChildren(table(data.rows, columns, (key, v) =>
      linked.includes(key) && v ? h("a", { class: "mono", href: "#/compound/" + encodeURIComponent(v) }, v) : value(v)));
  }
  draw();
  show(
    h("h1", {}, h("a", { href: "#/entry/" + encodeURIComponent(id), class: "mono" }, id.toUpperCase()), " ", h("span", { class: "mono" }, data.category)),
    h("div", { class: "pager" },
      `${data.rows.length.toLocaleString()} of ${data.total.toLocaleString()} rows`,
      h("a", {
        href: "#/sql",
        onclick: () => { pendingSql = `select *\nfrom "${data.category}"\nwhere pdbid = zmine_pdbid('${id.replace(/'/g, "''")}')`; },
      }, "Open in SQL console"),
      h("span", { class: "spacer" }),
      h("label", { class: "muted" },
        h("input", { type: "checkbox", onchange: (e) => { all = e.target.checked; draw(); } }),
        ` show the ${data.columns.length - filled.length} empty columns`)),
    box);
  document.title = `${id.toUpperCase()} ${data.category} · zmine`;
}

// ---- Compounds --------------------------------------------------------------

const compoundState = { mode: "text", query: "", threshold: "0.5", offset: 0, limit: 24 };

const compoundModes = [
  ["text", "Name or ID", "heme, HEM, PRD_000001"],
  ["substructure", "Substructure (SMILES)", "c1ccc2ccccc2c1"],
  ["smarts", "Substructure (SMARTS)", "[SX4](=O)(=O)[OH]"],
  ["similarity", "Similar (SMILES)", "CC(=O)Oc1ccccc1C(=O)O"],
];

function structureUrl(id, highlight, kind) {
  let url = `/api/compounds/${encodeURIComponent(id)}/image.svg`;
  if (highlight) url += `?highlight=${encodeURIComponent(highlight)}&kind=${kind}`;
  return url;
}

function structureImage(src, alt, large) {
  const img = h("img", { class: large ? "structure large" : "structure", src, alt, loading: "lazy" });
  img.addEventListener("error", () => img.replaceWith(h("div", { class: "structure muted", role: "img", "aria-label": alt }, "")));
  return img;
}

function findEntriesWith(attribute, value) {
  searchState.logic = "and";
  searchState.rows = [{ attribute, operator: "exact_match", value }];
  searchState.offset = 0;
  location.hash = "#/";
}

function renderCompounds() {
  const structural = () => compoundState.mode !== "text";
  const resultsBox = h("div", {});
  const preview = h("div", { class: "preview" });
  const form = h("form", { class: "panel", onsubmit: (e) => { e.preventDefault(); compoundState.offset = 0; run(); } });

  function drawForm() {
    const mode = compoundModes.find((m) => m[0] === compoundState.mode);
    const input = h("input", {
      class: "query", value: compoundState.query, placeholder: mode[2], "aria-label": "Query",
      spellcheck: "false", autocomplete: "off",
      oninput: (e) => { compoundState.query = e.target.value; updatePreview(); },
    });
    form.replaceChildren(
      h("div", { class: "compound-form" },
        h("select", {
          "aria-label": "Search by",
          onchange: (e) => { compoundState.mode = e.target.value; drawForm(); updatePreview(); },
        }, compoundModes.map(([value, label]) => {
          const disabled = value !== "text" && !info.structure_search;
          return h("option", { value, selected: value === compoundState.mode, disabled }, label + (disabled ? " (needs zchem)" : ""));
        })),
        input,
        compoundState.mode === "similarity" ? h("label", { class: "muted" }, "Tanimoto ≥ ",
          h("input", {
            class: "threshold", type: "number", min: "0", max: "1", step: "0.05", value: compoundState.threshold,
            "aria-label": "Similarity threshold",
            oninput: (e) => { compoundState.threshold = e.target.value; },
          })) : null,
        h("button", { class: "primary", type: "submit" }, "Search")),
      preview);
  }

  let previewTimer = null;
  function updatePreview() {
    clearTimeout(previewTimer);
    const smiles = compoundState.query.trim();
    if (!["substructure", "similarity"].includes(compoundState.mode) || !smiles) {
      preview.replaceChildren();
      return;
    }
    previewTimer = setTimeout(() => {
      preview.replaceChildren(structureImage(`/api/depict.svg?smiles=${encodeURIComponent(smiles)}`, "Query structure"));
    }, 300);
  }

  async function run() {
    if (!compoundState.query.trim()) return;
    resultsBox.replaceChildren(h("p", { class: "muted" }, "Searching…"));
    const body = {
      mode: compoundState.mode, query: compoundState.query,
      offset: compoundState.offset, limit: compoundState.limit,
    };
    if (compoundState.mode === "similarity") body.threshold = compoundState.threshold;
    try {
      const started = performance.now();
      const data = await api("/api/compounds/search", body);
      resultsBox.replaceChildren(compoundResults(data, Math.round(performance.now() - started), run));
    } catch (error) {
      resultsBox.replaceChildren(h("p", { class: "error" }, error.message));
    }
  }

  function compoundResults(data, ms, rerun) {
    const first = data.total === 0 ? 0 : compoundState.offset + 1;
    const last = compoundState.offset + data.compounds.length;
    const highlight = structural() && compoundState.mode !== "similarity" ? compoundState.query.trim() : null;
    const kind = compoundState.mode === "smarts" ? "smarts" : "smiles";
    return h("div", {},
      h("div", { class: "pager" },
        `${first}–${last} of ${data.total.toLocaleString()} compounds`,
        h("span", { class: "muted" }, ` (${ms} ms)`),
        h("span", { class: "spacer" }),
        h("button", { disabled: compoundState.offset === 0, onclick: () => { compoundState.offset = Math.max(0, compoundState.offset - compoundState.limit); rerun(); } }, "Previous"),
        h("button", { disabled: last >= data.total, onclick: () => { compoundState.offset += compoundState.limit; rerun(); } }, "Next")),
      h("div", { class: "cards" }, data.compounds.map((c) => h("div", { class: "card" },
        h("a", { href: "#/compound/" + encodeURIComponent(c.compound_id) },
          c.canonical_smiles ? structureImage(structureUrl(c.compound_id, highlight, kind), c.compound_id) : h("div", { class: "structure" })),
        h("div", { class: "meta" },
          h("a", { class: "mono", href: "#/compound/" + encodeURIComponent(c.compound_id) }, c.compound_id),
          c.similarity !== null ? h("span", {}, c.similarity.toFixed(2)) : h("span", {}, c.source.toUpperCase())),
        h("div", { class: "name", title: c.name || "" }, c.name || "—"),
        h("div", { class: "meta" },
          h("span", { class: "mono" }, c.formula || ""),
          c.entries !== null && c.entries !== undefined ? h("span", {}, `${c.entries.toLocaleString()} entries`) : null)))));
  }

  drawForm();
  updatePreview();
  show(h("h1", {}, "Compounds"),
    h("p", { class: "sub" }, `Chemical components and BIRD molecules in ${info.chem_schema}.` +
      (info.structure_search ? "" : " Structure search needs the zchem extension in the database.")),
    form, resultsBox);
  if (compoundState.query.trim()) run();
}

async function renderCompound(id) {
  show(h("p", { class: "muted" }, "Loading " + id + "…"));
  let data;
  try {
    data = await api("/api/compounds/" + encodeURIComponent(id));
  } catch (error) {
    return showError(error);
  }
  const c = data.compound;
  const cc = data.chem_comp || {};
  const facts = [
    ["Source", c.source.toUpperCase()],
    ["Formula", c.formula],
    ["Formula weight", cc.formula_weight],
    ["Type", cc.type],
    ["Status", cc.pdbx_release_status],
    ["Released", cc.pdbx_initial_date],
    ["Modified", cc.pdbx_modified_date],
    ["Definitions", c.comp_ids.join(", ")],
  ];
  const entryAttribute = c.source === "prd" ? "pdbx_molecule.prd_id" : "chem_comp.id";
  show(
    h("h1", {}, h("span", { class: "mono" }, c.compound_id), " ", c.name || ""),
    h("div", { class: "compound-head" },
      c.canonical_smiles ? structureImage(structureUrl(c.compound_id), c.compound_id, true) : h("p", { class: "muted" }, "No structure."),
      h("div", { class: "kv" }, facts.filter(([, v]) => v !== null && v !== undefined && v !== "")
        .flatMap(([k, v]) => [h("div", { class: "k" }, k), h("div", { class: "v" }, String(v))]))),
    h("h2", {}, "SMILES"),
    table(data.smiles, [["block_id", "Block"], ["canonical_smiles", "Canonical SMILES"], ["warnings", "Warnings"], ["error", "Error"]],
      (key, v) => key === "canonical_smiles" && v ? h("span", { class: "mono" }, v) : value(v)),
    data.descriptors.length ? [h("h2", {}, "Descriptors"),
      table(data.descriptors, [["comp_id", "Component"], ["type", "Type"], ["program", "Program"], ["descriptor", "Descriptor"]],
        (key, v) => key === "descriptor" ? h("span", { class: "mono" }, v) : value(v))] : null,
    h("h2", {}, "Entries"),
    data.entries_known
      ? h("div", {},
        h("div", { class: "pager" },
          `${data.entry_count.toLocaleString()} entries contain ${c.compound_id}` +
            (data.entry_count > data.entries.length ? `; the first ${data.entries.length.toLocaleString()} are listed` : ""),
          h("span", { class: "spacer" }),
          data.entry_count ? h("button", { onclick: () => findEntriesWith(entryAttribute, c.compound_id) }, "Search these entries") : null),
        h("div", { class: "tags" }, data.entries.map((pdbid) => h("a", { class: "tag mono", href: "#/entry/" + pdbid }, pdbid))))
      : h("p", { class: "muted" }, "The entry schema does not load chem_comp or pdbx_molecule."),
  );
  document.title = `${c.compound_id} · zmine`;
}

// ---- SQL console -------------------------------------------------------------

const sqlExamples = [
  ["Entries per method", "select method, count(*) as entries\nfrom exptl\ngroup by method\norder by entries desc"],
  ["Best resolution", "select pdbid, ls_d_res_high\nfrom refine\nwhere ls_d_res_high is not null\norder by ls_d_res_high\nlimit 20"],
  ["Largest assemblies", "select pdbid, assembly_id, chain_count, atom_count\nfrom zmine_assembly_summary\norder by atom_count desc nulls last\nlimit 20"],
  ["Tables", "select table_name\nfrom information_schema.tables\nwhere table_schema = current_schema()\norder by table_name"],
];

function loadSql() {
  try { return localStorage.getItem("zmine.sql"); } catch { return null; }
}

function saveSql(text) {
  try { localStorage.setItem("zmine.sql", text); } catch { /* storage unavailable */ }
}

let pendingSql = null;

function renderSql() {
  const editor = h("textarea", {
    class: "sql-editor", spellcheck: "false", "aria-label": "SQL statement",
    placeholder: "select pdbid, title from struct limit 10",
  });
  editor.value = pendingSql || loadSql() || sqlExamples[0][1];
  pendingSql = null;
  const status = h("span", { class: "muted" });
  const output = h("div", {});
  const runButton = h("button", { class: "primary", type: "button", onclick: () => run() }, "Run");
  const csvButton = h("button", { type: "button", onclick: () => download() }, "Download CSV");

  editor.addEventListener("keydown", (e) => {
    if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) { e.preventDefault(); run(); }
    if (e.key === "Tab" && !e.shiftKey) {
      e.preventDefault();
      editor.setRangeText("    ", editor.selectionStart, editor.selectionEnd, "end");
    }
  });

  function showSqlError(error) {
    const lines = [error.message];
    if (error.position) {
      // Point at the position PostgreSQL reported, on its line.
      const text = editor.value;
      const at = Math.min(error.position - 1, text.length);
      const start = text.lastIndexOf("\n", at - 1) + 1;
      const end = text.indexOf("\n", at);
      const line = text.slice(start, end === -1 ? text.length : end);
      lines.push("", line, " ".repeat(at - start) + "^");
      editor.focus();
      editor.setSelectionRange(at, at);
    }
    if (error.hint) lines.push("", "Hint: " + error.hint);
    output.replaceChildren(h("p", { class: "error sql-error" }, lines.join("\n")));
  }

  async function post(format) {
    saveSql(editor.value);
    const response = await fetch("/api/sql", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ sql: editor.value, format }),
    });
    if (!response.ok) {
      const data = await response.json().catch(() => null);
      const error = (data && data.error) || { message: response.statusText };
      throw error;
    }
    return response;
  }

  async function run() {
    runButton.disabled = true;
    status.textContent = "Running…";
    try {
      const data = await (await post("json")).json();
      const cut = data.truncated ? ` (the first ${data.max_rows.toLocaleString()} rows; download CSV for all)` : "";
      status.textContent = `${data.row_count.toLocaleString()} rows${cut} · ${data.elapsed_ms} ms`;
      output.replaceChildren(resultTable(data));
    } catch (error) {
      status.textContent = "";
      showSqlError(error);
    } finally {
      runButton.disabled = false;
    }
  }

  async function download() {
    csvButton.disabled = true;
    status.textContent = "Preparing CSV…";
    try {
      const blob = await (await post("csv")).blob();
      const link = h("a", { href: URL.createObjectURL(blob), download: "zmine.csv" });
      document.body.append(link);
      link.click();
      link.remove();
      setTimeout(() => URL.revokeObjectURL(link.href), 10000);
      status.textContent = `CSV downloaded (${(blob.size / 1024).toFixed(1)} KiB)`;
    } catch (error) {
      status.textContent = "";
      showSqlError(error);
    } finally {
      csvButton.disabled = false;
    }
  }

  show(
    h("h1", {}, "SQL console"),
    h("p", { class: "sub" }, `One read-only statement against ${info.schema || "the current schema"}. ⌘/Ctrl+Enter runs it.`),
    h("div", { class: "examples" }, sqlExamples.map(([label, text]) =>
      h("button", { type: "button", onclick: () => { editor.value = text; editor.focus(); } }, label))),
    editor,
    h("div", { class: "sql-bar" }, runButton, csvButton, h("span", { class: "spacer" }), status),
    output);
  editor.focus();
}

function resultTable(data) {
  if (data.columns.length === 0) return h("p", { class: "muted" }, "The statement returned no columns.");
  return h("div", { class: "scroll" }, h("table", {},
    h("thead", {}, h("tr", {}, data.columns.map((c) =>
      h("th", { class: isNumeric(c.type) ? "num" : null, title: c.type }, c.name)))),
    h("tbody", {}, data.rows.map((row) => h("tr", {}, row.map((v, i) => {
      const cell = h("td", { class: isNumeric(data.columns[i].type) ? "num cell" : "cell" }, value(v));
      if (typeof v === "string" && v.length > 60) cell.title = v;
      return cell;
    }))))));
}

function isNumeric(type) {
  return /^(smallint|integer|bigint|real|double precision|numeric|oid)/.test(type);
}

// ---- Routing ---------------------------------------------------------------

function route() {
  const parts = location.hash.replace(/^#\/?/, "").split("/").map(decodeURIComponent);
  document.title = "zmine";
  const section = parts[0] === "sql" ? "sql" : parts[0] === "compounds" || parts[0] === "compound" ? "compounds" : "search";
  for (const link of document.querySelectorAll("[data-nav]")) {
    link.classList.toggle("active", link.dataset.nav === section && parts[0] !== "entry");
  }
  if (parts[0] === "sql") return renderSql();
  if (parts[0] === "compounds" && info.chem_schema) return renderCompounds();
  if (parts[0] === "compound" && parts[1] && info.chem_schema) return renderCompound(parts[1]);
  if (parts[0] === "entry" && parts[1]) {
    if (parts[2] === "category" && parts[3]) return renderCategory(parts[1], parts[3]);
    return renderEntry(parts[1]);
  }
  return renderSearch();
}

document.getElementById("quick").addEventListener("submit", (e) => {
  e.preventDefault();
  const input = document.getElementById("quick-id");
  const id = input.value.trim();
  if (id) location.hash = "#/entry/" + encodeURIComponent(id);
  input.value = "";
});

window.addEventListener("hashchange", route);

(async function start() {
  try {
    [info, { attributes }] = await Promise.all([api("/api/info"), api("/api/attributes")]);
    if (info.chem_schema) document.querySelector('[data-nav="compounds"]').hidden = false;
    document.getElementById("info").textContent =
      `${info.schema || "default schema"} · ${info.entries.toLocaleString()} entries · schema v${info.schema_version} · zmine ${info.zmine_version}`;
    route();
  } catch (error) {
    showError(error);
  }
})();
