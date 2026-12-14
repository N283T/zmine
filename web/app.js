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

// A panel beside the main part of a page: the first child of `layout`, a
// grid. Dragging its edge widens or narrows it (arrow keys too, a double
// click restores the width), and the button on the edge folds it away and
// brings it back. Both stay so on this browser, per panel. Every side panel
// of the GUI is one of these.
function sidePanel(layout, key, options = {}) {
  const { width = 240, min = 160, max = 640, label = "the panel" } = options;
  const saved = pref(`panel.${key}`, {});
  const clamp = (w) => Math.max(min, Math.min(max, Math.round(w)));
  let size = clamp(saved.width ?? width);
  let folded = saved.folded ?? options.folded ?? false;
  const fold = h("button", { type: "button", class: "side-fold" });
  const handle = h("div", {
    class: "side-handle", role: "separator", tabindex: "0", "aria-orientation": "vertical",
    "aria-label": `Resize ${label}`, title: "Drag to resize; double-click for the usual width",
  }, fold);
  const save = () => setPref(`panel.${key}`, { width: size, folded });
  const apply = () => {
    layout.style.setProperty("--side", `${size}px`);
    layout.classList.toggle("side-folded", folded);
    fold.textContent = folded ? "›" : "‹";
    fold.title = `${folded ? "Show" : "Hide"} ${label}`;
    fold.setAttribute("aria-label", fold.title);
    fold.setAttribute("aria-expanded", String(!folded));
  };
  const toggle = () => { folded = !folded; apply(); save(); if (options.onToggle) options.onToggle(folded); };
  fold.addEventListener("click", (e) => { e.stopPropagation(); toggle(); });
  handle.addEventListener("pointerdown", (e) => {
    if (folded || e.target === fold) return;
    e.preventDefault();
    const start = e.clientX;
    const from = size;
    handle.setPointerCapture(e.pointerId);
    layout.classList.add("side-dragging");
    const move = (m) => { size = clamp(from + m.clientX - start); apply(); };
    const up = () => {
      handle.removeEventListener("pointermove", move);
      layout.classList.remove("side-dragging");
      save();
    };
    handle.addEventListener("pointermove", move);
    handle.addEventListener("pointerup", up, { once: true });
    handle.addEventListener("pointercancel", up, { once: true });
  });
  handle.addEventListener("dblclick", (e) => { if (e.target !== fold && !folded) { size = clamp(width); apply(); save(); } });
  handle.addEventListener("keydown", (e) => {
    if (e.key !== "ArrowLeft" && e.key !== "ArrowRight") return;
    e.preventDefault();
    if (folded) return;
    size = clamp(size + (e.key === "ArrowLeft" ? -16 : 16));
    apply();
    save();
  });
  layout.classList.add("side-layout");
  layout.firstElementChild.classList.add("side-panel");
  layout.firstElementChild.after(handle);
  apply();
  layout.panel = { toggle, folded: () => folded };
  return layout;
}

function show(...nodes) {
  main.replaceChildren(...nodes.flat(Infinity).filter((n) => n !== null && n !== undefined && n !== false));
}

// Copy text to the clipboard, also where the page is not a secure context
// (plain http to a lab server), and say so briefly.
async function copyText(text, what) {
  let done = false;
  try {
    if (navigator.clipboard && window.isSecureContext) { await navigator.clipboard.writeText(text); done = true; }
  } catch { /* fall back below */ }
  if (!done) {
    const area = h("textarea", { style: "position:fixed;left:-9999px;top:0", readonly: true });
    area.value = text;
    document.body.append(area);
    area.select();
    try { done = document.execCommand("copy"); } catch { done = false; }
    area.remove();
  }
  toast(done ? `Copied ${what || "to the clipboard"}` : "Could not copy; select the text and copy it by hand");
  return done;
}

function toast(message) {
  const el = h("div", { class: "toast", role: "status" }, message);
  document.body.append(el);
  setTimeout(() => el.classList.add("gone"), 1600);
  setTimeout(() => el.remove(), 2100);
}

// Offer a downloaded body as a file.
function saveBlob(blob, name) {
  const url = URL.createObjectURL(blob);
  const a = h("a", { href: url, download: name });
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 10000);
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

// ---- Compounds --------------------------------------------------------------

const compoundState = { mode: "text", query: "", threshold: "0.5", offset: 0, limit: 24, filters: {}, sort: "" };

const compoundModes = [
  ["text", "Name or ID", "heme, HEM, PRD_000001"],
  ["substructure", "Substructure (SMILES)", "c1ccc2ccccc2c1"],
  ["smarts", "Substructure (SMARTS)", "[SX4](=O)(=O)[OH]"],
  ["similarity", "Similar (SMILES)", "CC(=O)Oc1ccccc1C(=O)O"],
];

// The descriptors zchem computes at load (zmine_chem_descriptor): column,
// label, unit, decimals, step for a filter, whether the filter list shows it
// before "More", and what it means.
const compoundProperties = [
  ["mol_weight", "Molecular weight", "g/mol", 2, 10, true, "Average molecular weight, from standard atomic weights."],
  ["exact_mass", "Monoisotopic mass", "Da", 4, 10, false, "Mass of the most abundant isotope of each atom."],
  ["formal_charge", "Formal charge", "", 0, 1, false, "Sum of the formal charges of the atoms."],
  ["heavy_atoms", "Heavy atoms", "", 0, 1, true, "Atoms other than hydrogen."],
  ["heteroatoms", "Heteroatoms", "", 0, 1, false, "Atoms other than carbon and hydrogen."],
  ["rings", "Rings", "", 0, 1, false, "Rings of the smallest set of smallest rings."],
  ["aromatic_rings", "Aromatic rings", "", 0, 1, true, "Rings whose atoms are all aromatic."],
  ["rotatable_bonds", "Rotatable bonds", "", 0, 1, true, "Single bonds outside rings between non-terminal heavy atoms (RDKit's strict definition)."],
  ["h_bond_donors", "H-bond donors", "", 0, 1, true, "Hydrogen-bond donors as RDKit's NumHDonors counts them."],
  ["h_bond_acceptors", "H-bond acceptors", "", 0, 1, true, "Hydrogen-bond acceptors as RDKit's NumHAcceptors counts them."],
  ["lipinski_donors", "NH and OH", "", 0, 1, false, "Hydrogens on nitrogen and oxygen: the donors of Lipinski's rule of five."],
  ["lipinski_acceptors", "N and O", "", 0, 1, false, "Nitrogen and oxygen atoms: the acceptors of Lipinski's rule of five."],
  ["tpsa", "TPSA", "Å²", 2, 10, true, "Topological polar surface area of nitrogen and oxygen (Ertl)."],
  ["logp", "logP", "", 2, 0.5, true, "Octanol–water partition coefficient, Crippen's atom contributions."],
  ["molar_refractivity", "Molar refractivity", "", 2, 5, false, "Crippen's molar refractivity."],
  ["fraction_csp3", "Fraction Csp³", "", 3, 0.05, false, "Share of the carbon atoms that are sp³."],
  ["stereocenters", "Stereocenters", "", 0, 1, false, "Atoms that are stereocenters, assigned or not."],
  ["unspecified_stereocenters", "Unassigned stereocenters", "", 0, 1, false, "Stereocenters whose configuration the definition leaves open."],
  ["qed", "QED", "", 3, 0.05, true, "Quantitative estimate of drug-likeness, 0 to 1 (Bickerton et al., mean weights)."],
  ["sa_score", "SA score", "", 2, 0.5, false, "Synthetic accessibility, 1 (easy) to 10 (hard) (Ertl and Schuffenhauer)."],
  ["lipinski_violations", "Rule-of-five violations", "", 0, 1, true, "How many of molecular weight > 500, logP > 5, NH and OH > 5, and N and O > 10 hold."],
];
const compoundProperty = Object.fromEntries(compoundProperties.map((p) => [p[0], p]));

// Common property windows, applied to the filters as a whole.
const compoundPresets = [
  ["Rule of five", "At most one of Lipinski's limits exceeded.", { lipinski_violations: { max: "1" } }],
  ["Fragment-like", "The rule of three: weight ≤ 300, logP ≤ 3, ≤ 3 donors, ≤ 3 acceptors, ≤ 3 rotatable bonds.",
    { mol_weight: { max: "300" }, logp: { max: "3" }, h_bond_donors: { max: "3" }, h_bond_acceptors: { max: "3" }, rotatable_bonds: { max: "3" } }],
  ["Lead-like", "Weight 250 to 350, logP ≤ 3.5, ≤ 7 rotatable bonds.",
    { mol_weight: { min: "250", max: "350" }, logp: { max: "3.5" }, rotatable_bonds: { max: "7" } }],
];

function propertyValue(name, value) {
  if (value === null || value === undefined) return null;
  const [, , unit, decimals] = compoundProperty[name];
  const text = decimals ? Number(value).toFixed(decimals) : String(value);
  return unit ? `${text} ${unit}` : text;
}

function activeFilters() {
  return Object.entries(compoundState.filters)
    .filter(([, f]) => (f.min ?? "").trim() !== "" || (f.max ?? "").trim() !== "")
    .map(([name, f]) => ({ name, min: (f.min ?? "").trim() || null, max: (f.max ?? "").trim() || null }));
}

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

// A compound in 3D, drawn by zdepict in the server from its coordinates
// (GET /api/compounds/{id}/picture); nothing when it has none.
function compoundPicture3d(id) {
  const make = () => {
    const img = h("img", { class: "compound-3d", src: `/api/compounds/${encodeURIComponent(id)}/picture`, alt: `${id} in 3D`, loading: "lazy" });
    img.addEventListener("error", () => img.closest(".compound-picture")?.remove(), { once: true });
    return img;
  };
  return h("figure", { class: "panel compound-picture" },
    zoomable(make, `${id} in 3D`),
    h("figcaption", { class: "muted small" }, "3D (ideal coordinates)"));
}

function renderCompounds() {
  const structural = () => compoundState.mode !== "text";
  const resultsBox = h("div", {});
  const preview = h("div", { class: "preview" });
  const filtersBox = h("div", { class: "facets compound-filters" });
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

  // One row per property: a minimum and a maximum. Typing waits a moment
  // before searching again; a preset replaces every bound.
  let filterTimer = null;
  function filtersChanged() {
    clearTimeout(filterTimer);
    filterTimer = setTimeout(() => { compoundState.offset = 0; run(); }, 400);
  }
  function drawFilters() {
    const row = ([name, label, unit, , step, , meaning]) => {
      const bound = (which) => h("input", {
        type: "number", step: String(step), value: compoundState.filters[name]?.[which] ?? "",
        placeholder: which, "aria-label": `${label}, ${which === "min" ? "at least" : "at most"}`,
        oninput: (e) => { (compoundState.filters[name] ||= {})[which] = e.target.value; filtersChanged(); },
      });
      return h("div", { class: "prop-filter" },
        h("span", { class: "prop-label", title: meaning }, label, unit ? h("span", { class: "muted small" }, ` ${unit}`) : null),
        bound("min"), h("span", { class: "muted" }, "–"), bound("max"));
    };
    const active = activeFilters().length;
    filtersBox.replaceChildren(
      h("div", { class: "facet-panel" },
        h("h3", {}, "Presets"),
        h("div", { class: "prop-presets" }, compoundPresets.map(([label, meaning, filters]) =>
          h("button", { type: "button", class: "tool-button", title: meaning,
            onclick: () => { compoundState.filters = structuredClone(filters); drawFilters(); compoundState.offset = 0; run(); } }, label)))),
      h("div", { class: "facet-panel" },
        h("h3", {}, "Properties", active ? h("button", { type: "button", class: "link small clear-filters",
          onclick: () => { compoundState.filters = {}; drawFilters(); compoundState.offset = 0; run(); } }, "Clear") : null),
        compoundProperties.filter((p) => p[5]).map(row),
        h("details", { open: activeFilters().some((f) => !compoundProperty[f.name][5]) },
          h("summary", { class: "small" }, "More"),
          compoundProperties.filter((p) => !p[5]).map(row)),
        h("p", { class: "muted small" }, "Computed by zchem from each definition's atoms and bonds, as RDKit computes them.")));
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

  let generation = 0;
  async function run() {
    const filters = activeFilters();
    // Filters alone search every compound by name or ID.
    if (!compoundState.query.trim() && !(compoundState.mode === "text" && filters.length)) {
      drawEmpty();
      return;
    }
    const mine = ++generation;
    resultsBox.replaceChildren(h("p", { class: "muted" }, "Searching…"));
    const body = {
      mode: compoundState.mode, query: compoundState.query,
      offset: compoundState.offset, limit: compoundState.limit,
    };
    if (compoundState.mode === "similarity") body.threshold = compoundState.threshold;
    if (filters.length) body.filters = filters;
    if (compoundState.sort) {
      const [name, order] = compoundState.sort.split(":");
      body.sort = { name, order };
    }
    try {
      const started = performance.now();
      const data = await api("/api/compounds/search", body);
      if (mine !== generation) return;
      resultsBox.replaceChildren(compoundResults(data, Math.round(performance.now() - started), run));
    } catch (error) {
      if (mine !== generation) return;
      resultsBox.replaceChildren(h("p", { class: "error" }, error.message));
    }
  }

  function sortSelect() {
    return h("select", {
      "aria-label": "Sort by",
      onchange: (e) => { compoundState.sort = e.target.value; compoundState.offset = 0; run(); },
    },
    h("option", { value: "", selected: !compoundState.sort }, compoundState.mode === "similarity" ? "Most similar" : "Best match"),
    compoundProperties.flatMap(([name, label]) => ["asc", "desc"].map((order) =>
      h("option", { value: `${name}:${order}`, selected: compoundState.sort === `${name}:${order}` },
        `${label}, ${order === "asc" ? "lowest" : "highest"} first`))));
  }

  // The few properties a card shows, and the one sorted by.
  function cardProperties(p) {
    if (!p) return null;
    const shown = ["mol_weight", "logp", "tpsa"];
    const sorted = compoundState.sort.split(":")[0];
    if (sorted && !shown.includes(sorted)) shown.push(sorted);
    return h("div", { class: "card-props" }, shown.map((name) =>
      h("span", { title: compoundProperty[name][6], class: name === sorted ? "sorted" : null },
        h("span", { class: "muted" }, compoundProperty[name][1].replace("Molecular weight", "MW") + " "),
        propertyValue(name, p[name]) ?? "—")));
  }

  function compoundResults(data, ms, rerun) {
    const first = data.total === 0 ? 0 : compoundState.offset + 1;
    const last = compoundState.offset + data.compounds.length;
    const highlight = structural() && compoundState.mode !== "similarity" ? compoundState.query.trim() : null;
    const kind = compoundState.mode === "smarts" ? "smarts" : "smiles";
    return h("div", {},
      h("div", { class: "pager" },
        `${first}–${last} of ${data.total.toLocaleString()} ${data.total === 1 ? "compound" : "compounds"}`,
        h("span", { class: "muted" }, ` (${ms} ms)`),
        h("span", { class: "spacer" }),
        sortSelect(),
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
          c.entries !== null && c.entries !== undefined ? h("span", {}, `${c.entries.toLocaleString()} ${c.entries === 1 ? "entry" : "entries"}`) : null),
        cardProperties(c.properties)))));
  }

  function drawEmpty() {
    resultsBox.replaceChildren(h("div", { class: "empty-help" },
      h("p", { class: "muted" }, "Search by name or ID, or by structure written as SMILES or SMARTS, or set properties at the side. Try one:"),
      h("ul", {}, compoundModes.filter(([mode]) => mode === "text" || info.structure_search).map(([mode, label, example]) =>
        h("li", {}, h("button", { type: "button", class: "link", onclick: () => { compoundState.mode = mode; compoundState.query = example.split(",")[0].trim(); renderCompounds(); } },
          label), h("span", { class: "mono muted small" }, "  ", example))))));
  }

  drawForm();
  drawFilters();
  updatePreview();
  show(h("h1", {}, "Compounds"),
    h("p", { class: "sub" }, "Chemical components and BIRD molecules",
      help(`From the ${info.chem_schema} schema.` + (info.structure_search ? " Search by name or ID, or by structure as SMILES or SMARTS." : " Structure search needs the zchem extension in the database.") +
        " The properties at the side narrow any search; set them with an empty query to search every compound.")),
    form,
    sidePanel(h("div", { class: "search-layout" }, filtersBox, resultsBox), "compound-filters", { width: 300, label: "the property filters" }));
  run();
}

// ---- Compound page ----------------------------------------------------------

// The descriptors of each definition of a compound, in groups, one card a
// group; a row's label explains itself on hover.
const compoundPropertyGroups = [
  ["Size", ["mol_weight", "exact_mass", "heavy_atoms", "heteroatoms", "formal_charge"]],
  ["Polarity", ["logp", "molar_refractivity", "tpsa", "h_bond_donors", "h_bond_acceptors", "lipinski_donors", "lipinski_acceptors"]],
  ["Shape", ["rings", "aromatic_rings", "rotatable_bonds", "fraction_csp3", "stereocenters", "unspecified_stereocenters"]],
  ["Drug-likeness", ["qed", "sa_score", "lipinski_violations"]],
];

function compoundPropertyCards(rows) {
  if (!rows || !rows.length) return null;
  const several = rows.length > 1;
  return [
    h("div", { class: "prop-groups" }, compoundPropertyGroups.map(([group, names]) =>
      h("div", { class: "panel prop-card" },
        h("h3", {}, group),
        h("table", { class: "prop-table" },
          several ? h("thead", {}, h("tr", {}, h("th", {}), rows.map((r) => h("th", { class: "num mono" }, r.comp_id)))) : null,
          h("tbody", {}, names.map((name) => h("tr", {},
            h("td", { title: compoundProperty[name][6] }, compoundProperty[name][1]),
            rows.map((r) => {
              const v = propertyValue(name, r[name]);
              return h("td", { class: "num" }, v ?? h("span", { class: "null" }, "—"));
            })))))))),
    h("p", { class: "muted small" }, "Computed by zchem from the atoms and bonds of the definition", several ? "s" : "",
      ", as RDKit computes them. Hover a name for what it means."),
  ];
}

// The release status codes of the Chemical Component Dictionary.
const releaseStatus = { REL: "Released", OBS: "Obsolete", HOLD: "On hold", HPUB: "On hold until publication", REF_ONLY: "Reference only", WAIT: "Waiting" };

const compoundTabs = [
  ["summary", "Summary"],
  ["files", "Files"],
  ["definition", "Definition"],
  ["entries", "Entries"],
];

const compoundCache = { id: null, data: null, definition: null };

async function loadCompound(id) {
  const key = id.toUpperCase();
  if (compoundCache.id !== key) {
    compoundCache.data = await api("/api/compounds/" + encodeURIComponent(id));
    compoundCache.definition = null;
    compoundCache.id = key;
  }
  return compoundCache.data;
}

async function loadDefinition(id) {
  await loadCompound(id);
  if (!compoundCache.definition) {
    const def = await api(`/api/compounds/${encodeURIComponent(id)}/definition`);
    // Rows come in key order; a category with an ordinal keeps the file's.
    for (const block of def.blocks) {
      for (const k of block.categories) {
        const key = ["pdbx_ordinal", "ordinal"].find((name) => k.rows.length && typeof k.rows[0][name] === "number");
        if (key) k.rows.sort((a, b) => a[key] - b[key]);
      }
    }
    compoundCache.definition = def;
  }
  return compoundCache.definition;
}

async function renderCompound(id, tab) {
  const current = compoundTabs.some(([t]) => t === tab) ? tab : "summary";
  if (compoundCache.id !== id.toUpperCase()) show(h("p", { class: "muted" }, "Loading " + id + "…"));
  let data;
  try {
    data = await loadCompound(id);
  } catch (error) {
    return showError(error);
  }
  const c = data.compound;
  const body = current === "files" ? compoundFiles(c)
    : current === "definition" ? compoundDefinition(c)
      : current === "entries" ? compoundEntries(data, c, Infinity)
        : compoundSummary(data, c);
  show(
    compoundHeader(data),
    h("nav", { class: "tabs" }, compoundTabs.map(([t, label]) =>
      h("a", { href: `#/compound/${encodeURIComponent(c.compound_id)}${t === "summary" ? "" : "/" + t}`, class: t === current ? "active" : null },
        t === "entries" && data.entries_known ? `${label} (${data.entry_count.toLocaleString()})` : label))),
    body);
  document.title = `${c.compound_id} · zmine`;
}

function compoundEntryAttribute(c) {
  return c.source === "prd" ? "pdbx_molecule.prd_id" : "chem_comp.id";
}

function compoundHeader(data) {
  const c = data.compound;
  const cc = data.chem_comp || {};
  const smiles = c.canonical_smiles || (data.smiles.find((x) => x.canonical_smiles) || {}).canonical_smiles;
  const inchikey = (data.descriptors.find((d) => d.type === "InChIKey") || {}).descriptor;
  const copyable = (label, value) => h("button", { type: "button", class: "copy-line", title: `Copy the ${label}`, onclick: () => copyText(value, `the ${label}`) },
    h("span", { class: "copy-label" }, label), h("span", { class: "mono" }, value), icon("copy", 14));
  return h("header", { class: "entry-head compound-page" },
    h("aside", { class: "compound-pictures" },
      c.canonical_smiles ? h("figure", { class: "panel compound-picture" },
        zoomable(() => structureImage(structureUrl(c.compound_id), `${c.compound_id} in 2D`, true), `${c.compound_id} in 2D`),
        h("figcaption", { class: "muted small" }, "2D")) : null,
      info.structure_files ? compoundPicture3d(c.compound_id) : null),
    h("div", { class: "compound-info" },
      h("div", { class: "entry-id-row" },
        h("div", { class: "entry-id" }, h("span", { class: "mono" }, c.compound_id), h("span", { class: "tag" }, c.source.toUpperCase())),
        h("div", { class: "entry-actions" },
          info.structure_files ? h("a", { class: "tool-button", href: `#/compound/${encodeURIComponent(c.compound_id)}/files` }, icon("download", 16), "Files") : null,
          compoundOpenIn(c))),
      h("h1", { class: "entry-title" }, c.name || ""),
      facts([
        ["Formula", present(c.formula) ? h("span", { class: "mono" }, c.formula) : null],
        ["Formula Weight", present(cc.formula_weight) ? `${num(cc.formula_weight, 3)} g/mol` : null],
        ["Type", term(cc.type)],
        ["Status", releaseStatus[cc.pdbx_release_status] || cc.pdbx_release_status],
        ["Released", cc.pdbx_initial_date],
        ["Modified", cc.pdbx_modified_date],
        ["Definitions", c.comp_ids.length > 1 || c.comp_ids[0] !== c.compound_id ? c.comp_ids.join(", ") : null],
      ]),
      h("div", { class: "copy-lines" },
        smiles ? copyable("SMILES", smiles) : null,
        present(inchikey) ? copyable("InChIKey", inchikey) : null),
      data.entries_known && data.entry_count
        ? h("button", { type: "button", class: "primary entries-button", onclick: () => findEntriesWith(compoundEntryAttribute(c), c.compound_id) },
          icon("search", 16), `Find the ${data.entry_count.toLocaleString()} ${data.entry_count === 1 ? "entry" : "entries"} with ${c.compound_id}`)
        : null));
}

// The compound's definition in the mmCIF viewer, the compound in zdepict's
// viewer, and the component at the other PDB sites.
function openCompoundFileWindow(id, category) {
  const url = `${location.pathname}#/compound-file/${encodeURIComponent(id)}${category ? "?c=" + encodeURIComponent(category) : ""}`;
  const opened = window.open(url, fileWindowName, "popup,width=1000,height=900");
  if (opened) opened.focus();
}

function compoundViewerUrl(id) {
  const file = `/api/compounds/${encodeURIComponent(id)}/structure?format=sdf&coordinates=ideal`;
  return `${info.viewer}#url=${encodeURIComponent(file)}`;
}

function compoundOpenIn(c) {
  const id = c.compound_id;
  const sites = c.source === "prd" ? [] : [
    external(`https://www.rcsb.org/ligand/${encodeURIComponent(id)}`, "RCSB PDB"),
    external(`https://www.ebi.ac.uk/pdbe-srv/pdbechem/chemicalCompound/show/${encodeURIComponent(id)}`, "PDBe"),
  ];
  return h("details", { class: "menu open-in" },
    h("summary", { title: "The compound in a viewer or at another PDB site" }, icon("open"), "Open in"),
    h("div", { class: "menu-panel" },
      h("button", { type: "button", onclick: (ev) => { ev.target.closest("details").open = false; openCompoundFileWindow(id); } }, "mmCIF viewer"),
      info.structure_files && info.viewer ? h("a", { href: compoundViewerUrl(id), target: "_blank", rel: "noopener" }, "3D viewer (zdepict)") : null,
      sites.length ? h("hr") : null,
      ...sites));
}

function compoundSummary(data, c) {
  return [
    section("Properties", compoundPropertyCards(data.properties)),
    info.structure_search && c.canonical_smiles ? similarCompounds(c) : null,
    section("Identifiers",
      grid(data.smiles, [["Block", (r) => r.block_id], ["Canonical SMILES (zchem)", (r) => present(r.canonical_smiles) ? h("span", { class: "mono" }, r.canonical_smiles) : null],
        ["Warnings", (r) => r.warnings], ["Error", (r) => r.error]]),
      data.descriptors.length ? grid(data.descriptors, [["Component", (r) => r.comp_id], ["Type", (r) => r.type], ["Program", (r) => [r.program, r.program_version ? ` ${r.program_version}` : ""]],
        ["Descriptor", (r) => h("span", { class: "mono" }, r.descriptor)]]) : null),
    compoundEntries(data, c, 24),
  ];
}

// Compounds like this one: a similarity search with its own SMILES, best
// first, itself left out, with a way into the full search.
function similarCompounds(c) {
  const box = h("div", { class: "cards similar-cards" }, h("p", { class: "muted" }, "Searching…"));
  const more = h("p", { class: "muted small" });
  const threshold = "0.5";
  api("/api/compounds/search", { mode: "similarity", query: c.canonical_smiles, threshold, offset: 0, limit: 13 }).then((found) => {
    const others = found.compounds.filter((x) => x.compound_id !== c.compound_id).slice(0, 12);
    if (!others.length) {
      box.replaceChildren(h("p", { class: "muted" }, "No other compound reaches a Tanimoto similarity of 0.5."));
      return;
    }
    box.replaceChildren(...others.map((x) => h("a", { class: "card similar-card", href: "#/compound/" + encodeURIComponent(x.compound_id) },
      x.canonical_smiles ? structureImage(structureUrl(x.compound_id), x.compound_id) : h("div", { class: "structure" }),
      h("div", { class: "meta" }, h("span", { class: "mono" }, x.compound_id), h("span", { class: "similarity" }, x.similarity.toFixed(2))),
      h("div", { class: "name", title: x.name || "" }, x.name || "—"))));
    more.replaceChildren(`${(found.total - 1).toLocaleString()} other ${found.total === 2 ? "compound reaches" : "compounds reach"} a Tanimoto similarity of ${threshold} on Morgan fingerprints. `,
      h("a", { href: "#/compounds", onclick: () => { Object.assign(compoundState, { mode: "similarity", query: c.canonical_smiles, threshold, offset: 0, sort: "" }); } },
        "Search them all, or with another threshold"));
  }).catch((error) => box.replaceChildren(h("p", { class: "error" }, error.message)));
  return section("Similar Compounds", more, box);
}

function compoundEntries(data, c, limit) {
  if (!data.entries_known) return section("Entries", h("p", { class: "muted" }, "The entry schema does not load chem_comp or pdbx_molecule."));
  if (!data.entry_count) return section("Entries", h("p", { class: "muted" }, `No loaded entry contains ${c.compound_id}.`));
  const shown = data.entries.slice(0, limit);
  return section("Entries",
    h("p", { class: "muted small" }, `${data.entry_count.toLocaleString()} ${data.entry_count === 1 ? "entry contains" : "entries contain"} ${c.compound_id}`,
      shown.length < data.entry_count ? `; ${shown.length === data.entries.length ? "the first" : ""} ${shown.length.toLocaleString()} shown. ` : ". ",
      h("a", { href: "#/", onclick: (ev) => { ev.preventDefault(); findEntriesWith(compoundEntryAttribute(c), c.compound_id); } }, "Search them as entries"),
      limit !== Infinity && data.entries.length > limit ? [" · ", h("a", { href: `#/compound/${encodeURIComponent(c.compound_id)}/entries` }, "List more")] : null),
    h("div", { class: "tags" }, shown.map((pdbid) => h("a", { class: "tag mono", href: "#/entry/" + pdbid }, pdbid.toUpperCase()))));
}

// ---- Files: what can be downloaded, shown before it is --------------------

const structureChoice = { format: "sdf", coordinates: "ideal", hydrogens: "" };

const structureFormats = [
  ["sdf", "SDF", "One record with ID and NAME fields. RDKit, Open Babel, most chemistry tools."],
  ["mol", "MOL", "A single molfile (V2000)."],
  ["mol2", "MOL2", "Tripos MOL2 with atom types, for docking programs."],
  ["pdb", "PDB", "HETATM records, for structure viewers."],
  ["xyz", "XYZ", "Elements and coordinates only."],
  ["cif", "mmCIF", "The dictionary definition as stored: every category of the component, rebuilt from the database."],
];

function compoundFiles(c) {
  const preview = h("pre", { class: "file-preview" }, "");
  const nameLine = h("span", { class: "mono" });
  const note = h("p", { class: "muted small" });
  const options = h("div", { class: "file-options" });
  let text = "";
  let name = "";

  const group = (label, key, choices, disabled) => h("div", { class: "file-option" },
    h("span", { class: "setting-label" }, label),
    h("div", { class: "view-toggle mode-toggle", role: "group", "aria-label": label },
      choices.map(([value, text]) => h("button", {
        type: "button", class: structureChoice[key] === value ? "on" : null, disabled,
        onclick: () => { structureChoice[key] = value; draw(); },
      }, text))));

  async function load() {
    nameLine.textContent = "";
    preview.textContent = "Loading…";
    try {
      if (structureChoice.format === "cif") {
        text = definitionCif(await loadDefinition(c.compound_id));
        name = `${c.compound_id}.cif`;
      } else {
        const params = new URLSearchParams({ format: structureChoice.format, coordinates: structureChoice.coordinates });
        if (structureChoice.hydrogens) params.set("hydrogens", structureChoice.hydrogens);
        const response = await fetch(`/api/compounds/${encodeURIComponent(c.compound_id)}/structure?${params}`);
        if (!response.ok) {
          const body = await response.json().catch(() => null);
          throw new Error(body?.error?.message || `HTTP ${response.status}`);
        }
        name = (response.headers.get("content-disposition") || "").match(/filename="([^"]+)"/)?.[1] || `${c.compound_id}.${structureChoice.format}`;
        text = await response.text();
      }
      nameLine.textContent = `${name} · ${text.split("\n").length.toLocaleString()} lines`;
      preview.textContent = text;
    } catch (error) {
      text = "";
      preview.textContent = `No file: ${error.message}`;
    }
  }

  function draw() {
    const cif = structureChoice.format === "cif";
    options.replaceChildren(
      group("Format", "format", structureFormats.map(([v, l]) => [v, l])),
      group("Coordinates", "coordinates", [["ideal", "Ideal 3D"], ["model", "Model 3D"], ["2d", "2D layout"]], cif),
      group("Hydrogens", "hydrogens", [["", "As usual"], ["true", "Keep"], ["false", "Leave out"]], cif));
    note.textContent = structureFormats.find(([v]) => v === structureChoice.format)[2] +
      (cif ? "" : " Written by zchem from the definition's atoms and bonds; hydrogens are kept in 3D and left out in 2D unless chosen.");
    load();
  }

  const download = () => {
    if (!text) return;
    const link = h("a", { href: URL.createObjectURL(new Blob([text], { type: "text/plain" })), download: name });
    document.body.append(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(link.href), 1000);
  };
  draw();
  return section("Files",
    h("div", { class: "panel file-panel" },
      options, note,
      h("div", { class: "file-bar" }, nameLine, h("span", { class: "spacer" }),
        h("button", { type: "button", class: "tool-button", title: "The definition in the mmCIF viewer", onclick: () => openCompoundFileWindow(c.compound_id) }, icon("open", 16), "mmCIF viewer"),
        info.viewer ? h("a", { class: "tool-button", href: compoundViewerUrl(c.compound_id), target: "_blank", rel: "noopener", title: "The ideal coordinates in zdepict's viewer" }, icon("open", 16), "3D viewer") : null,
        h("button", { type: "button", class: "tool-button", onclick: () => text && copyText(text, "the file") }, icon("copy", 16), "Copy"),
        h("button", { type: "button", class: "primary", onclick: download }, icon("download", 16), "Download")),
      preview));
}

// ---- Definition: the stored categories, as tables ---------------------------

function compoundDefinition(c) {
  const box = h("div", {}, h("p", { class: "muted" }, "Loading…"));
  loadDefinition(c.compound_id).then((def) => {
    box.replaceChildren(
      h("p", { class: "muted small" }, "Every category of the definition as loaded into the database. ",
        h("a", { href: `#/compound/${encodeURIComponent(c.compound_id)}/files`, onclick: () => { structureChoice.format = "cif"; } }, "See it as an mmCIF file"), " · ",
        h("button", { type: "button", class: "link", onclick: () => openCompoundFileWindow(c.compound_id) }, "Open in the mmCIF viewer")),
      ...def.blocks.flatMap((block) => [
        def.blocks.length > 1 ? h("h2", { class: "block-head mono" }, `data_${block.block}`) : null,
        h("nav", { class: "category-jump" }, block.categories.map((k) =>
          h("a", { href: "#", onclick: (ev) => { ev.preventDefault(); document.getElementById(`def-${block.block}-${k.category}`)?.scrollIntoView({ behavior: "smooth" }); } },
            k.category, h("span", { class: "muted" }, ` ${k.rows.length}`)))),
        ...block.categories.map((k) => definitionCategory(block.block, k)),
      ].filter(Boolean)));
  }).catch((error) => box.replaceChildren(h("p", { class: "error" }, error.message)));
  return box;
}

function definitionColumns(rows) {
  return Object.keys(rows[0]).filter((key) => key !== "block_id" && rows.some((r) => r[key] !== null));
}

function definitionCategory(block, k) {
  const columns = definitionColumns(k.rows);
  const cell = (v) => v === null || v === undefined ? h("span", { class: "null" }, "?") : String(v);
  const content = k.rows.length === 1
    ? h("dl", { class: "facts wide def-facts" }, columns.map((col) => [h("dt", { class: "mono" }, col), h("dd", {}, cell(k.rows[0][col]))]))
    : h("div", { class: "scroll def-table" }, h("table", { class: "entry-table" },
      h("thead", {}, h("tr", {}, columns.map((col) => h("th", { class: "mono" }, col)))),
      h("tbody", {}, k.rows.map((r) => h("tr", {}, columns.map((col) => h("td", { class: typeof r[col] === "number" ? "num" : null }, cell(r[col]))))))));
  return h("section", { class: "entry-section", id: `def-${block}-${k.category}` },
    h("h2", { class: "mono" }, k.category, h("span", { class: "muted small" }, ` ${k.rows.length.toLocaleString()} ${k.rows.length === 1 ? "row" : "rows"}`)),
    content);
}

// The definition as mmCIF text: a category of one row as name-value pairs,
// one of several as a loop. Items no row has are left out, as the
// dictionary's files leave them out; a missing value is written `?`.
function definitionCif(def) {
  const out = [];
  for (const block of def.blocks) {
    out.push(`data_${block.block}`, "#");
    for (const k of block.categories) {
      const columns = definitionColumns(k.rows);
      if (!columns.length) continue;
      const item = (col) => (k.items && k.items[col]) || col;
      if (k.rows.length === 1) {
        const width = Math.max(...columns.map((col) => k.category.length + item(col).length + 2)) + 1;
        for (const col of columns) {
          const name = `_${k.category}.${item(col)}`;
          const value = cifValue(k.rows[0][col]);
          out.push(value.startsWith("\n") ? name + value : name.padEnd(width) + value);
        }
      } else {
        out.push("loop_", ...columns.map((col) => `_${k.category}.${item(col)}`));
        for (const r of k.rows) {
          let line = "";
          for (const col of columns) {
            const value = cifValue(r[col]);
            if (value.startsWith("\n")) { if (line) out.push(line); out.push(value.slice(1)); line = ""; } else line += (line ? " " : "") + value;
          }
          if (line) out.push(line);
        }
      }
      out.push("#");
    }
  }
  return out.join("\n") + "\n";
}

function cifValue(v) {
  if (v === null || v === undefined) return "?";
  const s = typeof v === "boolean" ? (v ? "Y" : "N") : String(v);
  if (s.includes("\n")) return `\n;${s}\n;`;
  if (s === "") return "''";
  if (/^[^\s'"_#$;[\]][^\s]*$/.test(s) && !/^(data_|loop_|save_|global_|stop_)/i.test(s) && s !== "." && s !== "?") return s;
  if (!/'\s/.test(s)) return `'${s}'`;
  if (!/"\s/.test(s)) return `"${s}"`;
  return `\n;${s}\n;`;
}

// ---- Operations -------------------------------------------------------------

function formatBytes(n) {
  if (n === null || n === undefined) return "—";
  const units = ["B", "KiB", "MiB", "GiB", "TiB"];
  let i = 0;
  let v = Number(n);
  while (v >= 1024 && i < units.length - 1) { v /= 1024; i += 1; }
  return `${v.toFixed(i === 0 ? 0 : 1)} ${units[i]}`;
}

function formatTime(t) {
  if (!t) return "—";
  const d = new Date(t);
  return isNaN(d) ? String(t) : d.toLocaleString();
}

let opsTimer = null;

function renderOps() {
  const syncBox = h("div", { class: "panel" }, h("p", { class: "muted" }, "Loading…"));
  const runsBox = h("div", {});
  const syncsBox = h("div", {});
  const warningsBox = h("div", {});
  const schemaBox = h("div", {});
  let runsOffset = 0;

  async function loadSync() {
    clearTimeout(opsTimer);
    if (!location.hash.startsWith("#/ops")) return;
    try {
      const data = await api("/api/sync");
      syncBox.replaceChildren(...syncPanel(data));
      const running = (data.job && data.job.state === "running") || data.database.lock_held;
      opsTimer = setTimeout(loadSync, running ? 2000 : 15000);
      if (!running && syncBox.dataset.wasRunning === "1") { loadSyncs(); loadRuns(); }
      syncBox.dataset.wasRunning = running ? "1" : "0";
    } catch (error) {
      syncBox.replaceChildren(h("p", { class: "error" }, error.message));
    }
  }

  function syncPanel(data) {
    const job = data.job;
    const latest = data.database.latest;
    const nodes = [h("h2", { style: "margin-top:0" }, "Sync")];
    if (!data.allowed) {
      nodes.push(h("p", { class: "muted" }, "Start the server with --allow-sync DIR to sync a mirror from this page."));
    } else {
      const running = job.state === "running";
      nodes.push(h("div", { class: "sql-bar" },
        h("span", {}, "Mirror ", h("span", { class: "mono" }, job.root),
          job.fetch ? h("span", {}, ", fetched from ", h("span", { class: "mono" }, job.fetch), " first") : null),
        h("span", { class: "spacer" }),
        h("button", {
          class: "primary", disabled: running || data.database.lock_held,
          onclick: async () => {
            const first = job.fetch ? `Fetch ${job.root} from ${job.fetch} with rsync, then sync the database with it?` : `Sync the database with ${job.root}?`;
            if (!confirm(`${first} New and changed entries are loaded and removed ones deleted.`)) return;
            try { await api("/api/sync", {}); } catch (error) { alert(error.message); }
            loadSync();
          },
        }, job.fetch ? "Fetch and sync" : "Start sync"),
        h("button", {
          disabled: !running || job.cancel_requested,
          onclick: async () => {
            await fetch("/api/sync", { method: "DELETE" });
            loadSync();
          },
        }, job.cancel_requested ? "Stopping…" : "Stop")));
    }
    if (data.database.lock_held && !(job && job.state === "running")) {
      nodes.push(h("p", {}, h("span", { class: "badge" }, "running"), " A sync started elsewhere (the command line) is running."));
    }
    if (latest) {
      const toLoad = latest.file_count - latest.unchanged;
      const done = latest.finished_at === null;
      const fraction = toLoad > 0 ? Math.min(1, latest.logged / toLoad) : 1;
      nodes.push(h("p", {},
        done ? h("span", { class: "badge" }, "in progress") : h("span", { class: "muted" }, "Latest:"),
        " ", h("a", { href: `#/sync/${latest.sync_id}` }, `sync ${latest.sync_id}`),
        ` started ${formatTime(latest.started_at)}`,
        latest.finished_at ? `, finished ${formatTime(latest.finished_at)}` : "",
        latest.cancelled ? " (stopped)" : ""));
      if (done) {
        nodes.push(h("div", { class: "progress" }, h("div", { style: `width:${(fraction * 100).toFixed(1)}%` })),
          h("p", { class: "muted" }, `${latest.logged.toLocaleString()} of about ${toLoad.toLocaleString()} changes logged`));
      } else {
        nodes.push(h("p", { class: "muted" },
          `${latest.file_count.toLocaleString()} files: ${latest.added} added, ${latest.updated} updated, ${latest.removed} removed, ${latest.failed} failed, ${latest.unchanged.toLocaleString()} unchanged`));
      }
    }
    if (job && job.state !== "idle") {
      const status = job.state === "running" ? "running"
        : job.failure ? `could not start: ${job.failure}`
          : job.signal ? `ended by ${job.signal}` : `exit code ${job.exit_code}`;
      nodes.push(h("details", { open: job.state === "running" },
        h("summary", {}, `Output of the sync this server started (${status})`),
        h("pre", { class: "log" }, job.output || "")));
    }
    return nodes;
  }

  async function loadRuns() {
    try {
      const data = await api(`/api/runs?offset=${runsOffset}&limit=20`);
      const last = runsOffset + data.runs.length;
      runsBox.replaceChildren(
        h("div", { class: "pager" }, `${runsOffset + 1}–${last} of ${data.total.toLocaleString()} load runs`,
          h("span", { class: "spacer" }),
          h("button", { disabled: runsOffset === 0, onclick: () => { runsOffset = Math.max(0, runsOffset - 20); loadRuns(); } }, "Newer"),
          h("button", { disabled: last >= data.total, onclick: () => { runsOffset += 20; loadRuns(); } }, "Older")),
        table(data.runs, [
          ["run_id", "Run", true], ["recorded_at", "Recorded"], ["source_path", "Source"],
          ["block_count", "Blocks", true], ["current_blocks", "Current", true], ["warning_count", "Warnings", true],
          ["on_conflict", "On conflict"], ["tool_version", "zmine"],
        ], (key, v, row) => {
          if (key === "run_id") return h("a", { href: `#/run/${v}` }, String(v));
          if (key === "recorded_at") return h("span", { class: "nowrap" }, formatTime(v));
          if (key === "source_path") return h("span", { class: "mono" }, v || row.source);
          return value(v);
        }));
    } catch (error) {
      runsBox.replaceChildren(h("p", { class: "error" }, error.message));
    }
  }

  async function loadSyncs() {
    try {
      const data = await api("/api/syncs?limit=20");
      syncsBox.replaceChildren(data.syncs.length === 0 ? h("p", { class: "muted" }, "No sync has run.") :
        table(data.syncs, [
          ["sync_id", "Sync", true], ["started_at", "Started"], ["root", "Mirror"], ["file_count", "Files", true],
          ["added", "Added", true], ["updated", "Updated", true], ["removed", "Removed", true], ["failed", "Failed", true],
          ["cancelled", "Stopped"],
        ], (key, v) => {
          if (key === "sync_id") return h("a", { href: `#/sync/${v}` }, String(v));
          if (key === "started_at") return h("span", { class: "nowrap" }, formatTime(v));
          if (key === "root") return h("span", { class: "mono" }, v);
          if (key === "failed" && v) return h("span", { class: "badge bad" }, String(v));
          if (key === "cancelled") return v ? "yes" : "";
          return value(v);
        }));
    } catch (error) {
      syncsBox.replaceChildren(h("p", { class: "error" }, error.message));
    }
  }

  async function loadWarnings() {
    try {
      const data = await api("/api/warnings");
      warningsBox.replaceChildren(...[data.by_code.length === 0 ? h("p", { class: "muted" }, "The current entries have no import warnings.") : [
        table(data.by_code, [["code", "Code"], ["warnings", "Warnings", true], ["occurrences", "Occurrences", true], ["entries", "Entries", true]]),
        h("details", {}, h("summary", {}, `The latest ${data.latest.length} warnings`),
          table(data.latest, [["pdbid", "Entry"], ["code", "Code"], ["data_name", "Data name"], ["message", "Message"], ["occurrences", "Times", true]],
            (key, v) => key === "pdbid" && v ? entryLink(v) : value(v))),
      ]].flat(Infinity));
    } catch (error) {
      warningsBox.replaceChildren(h("p", { class: "error" }, error.message));
    }
  }

  async function loadSchema() {
    try {
      const data = await api("/api/schema");
      const tables = data.tables;
      schemaBox.replaceChildren(
        h("div", { class: "grid" },
          stat("Schema", data.schema),
          stat("Version", data.metadata.schema_version),
          stat("Layout", data.metadata.layout),
          stat("Size", formatBytes(data.total_bytes)),
          stat("Categories", info.categories.length),
          stat("Profiles", data.profiles.map((p) => p.profile_name).join(", "))),
        h("details", {}, h("summary", {}, `Tables and views (${tables.length}), largest first`),
          table(tables, [["name", "Name"], ["view", "View"], ["estimated_rows", "Rows (estimate)", true], ["bytes", "Size", true]],
            (key, v) => key === "bytes" ? formatBytes(v) : key === "view" ? (v ? "view" : "") : value(v))),
        h("details", {}, h("summary", {}, "Resolved profiles"),
          ...data.profiles.map((p) => h("pre", { class: "log" }, JSON.stringify(p.resolved_profile, null, 2)))));
    } catch (error) {
      schemaBox.replaceChildren(h("p", { class: "error" }, error.message));
    }
  }

  show(h("h1", {}, "Operations"),
    h("p", { class: "sub" }, "Loads, syncs, and warnings recorded in the schema."),
    syncBox,
    h("h2", {}, "Syncs"), syncsBox,
    h("h2", {}, "Load runs"), runsBox,
    h("h2", {}, "Import warnings"), warningsBox,
    h("h2", {}, "Schema"), schemaBox);
  loadSync();
  loadSyncs();
  loadRuns();
  loadWarnings();
  loadSchema();
}

async function renderRun(id) {
  show(h("p", { class: "muted" }, "Loading…"));
  let data;
  try { data = await api("/api/runs/" + encodeURIComponent(id)); } catch (error) { return showError(error); }
  const r = data.run;
  show(
    h("h1", {}, `Load run ${r.run_id}`),
    h("p", { class: "sub mono" }, r.source_path || r.source),
    h("div", { class: "grid" },
      stat("Recorded", formatTime(r.recorded_at)),
      stat("Profile", r.profile_name),
      stat("On conflict", r.on_conflict),
      stat("Blocks", r.block_count),
      stat("Warnings", data.warning_count),
      stat("zmine", r.tool_version),
      r.manifest_source ? stat("Manifest", `${r.manifest_source} #${r.input_ordinal}`) : null,
      r.source_size !== null ? stat("Size", formatBytes(r.source_size)) : null),
    data.files.length ? [h("h2", {}, "Files added to the entry"), table(data.files, [["role", "Role"], ["path", "Path"], ["size", "Size", true]],
      (key, v) => key === "size" ? formatBytes(v) : key === "path" ? h("span", { class: "mono" }, v) : value(v))] : null,
    h("h2", {}, `Blocks (${data.block_count.toLocaleString()})`),
    h("div", { class: "tags" }, data.blocks.map((b) => b.current
      ? h("a", { class: "tag mono", href: "#/entry/" + encodeURIComponent(b.block_name) }, b.block_name)
      : h("span", { class: "tag mono muted", title: "replaced by a later run or removed" }, b.block_name))),
    data.warning_count ? [h("h2", {}, `Warnings (${data.warning_count.toLocaleString()})`),
      table(data.warnings, [["pdbid", "Entry"], ["code", "Code"], ["data_name", "Data name"], ["message", "Message"],
        ["occurrences", "Times", true], ["line_number", "Line", true]])] : null);
  document.title = `Run ${r.run_id} · zmine`;
}

async function renderSyncDetail(id) {
  show(h("p", { class: "muted" }, "Loading…"));
  let data;
  try { data = await api("/api/syncs/" + encodeURIComponent(id)); } catch (error) { return showError(error); }
  const s = data.sync;
  show(
    h("h1", {}, `Sync ${s.sync_id}`),
    h("p", { class: "sub mono" }, s.root),
    h("div", { class: "grid" },
      stat("Started", formatTime(s.started_at)),
      stat("Finished", s.finished_at ? formatTime(s.finished_at) : "not finished"),
      stat("Files", s.file_count),
      stat("Unchanged", s.unchanged),
      stat("Added", s.added ?? data.logged.added ?? 0),
      stat("Updated", s.updated ?? data.logged.updated ?? 0),
      stat("Removed", s.removed ?? data.logged.removed ?? 0),
      stat("Failed", s.failed ?? data.logged.failed ?? 0),
      s.cancelled ? stat("Stopped", "yes") : null),
    h("p", { class: "muted" }, s.compare === "all" ? "Every entry found was loaded again (--reload-all)."
      : `Files were compared with the database by ${s.compare.split(",").join(", ")}.`),
    s.fetch_source ? h("p", {}, "Fetched first from ", h("span", { class: "mono" }, s.fetch_source), ": ",
      `${s.fetched_files.toLocaleString()} files (${formatBytes(s.fetched_bytes)}), ${s.fetch_deleted.toLocaleString()} deleted.`) : null,
    h("h2", {}, "Changes"),
    data.changes.length === 0 ? h("p", { class: "muted" }, "Nothing changed.") :
      table(data.changes, [["pdbid", "Entry"], ["action", "Action"], ["source_path", "File"], ["run_id", "Run", true], ["detail", "Detail"]],
        (key, v, row) => {
          if (key === "pdbid" && row.action !== "removed") return entryLink(v);
          if (key === "run_id" && v) return h("a", { href: `#/run/${v}` }, String(v));
          if (key === "action" && v === "failed") return h("span", { class: "badge bad" }, v);
          if (key === "source_path") return h("span", { class: "mono" }, v || "");
          return value(v);
        }));
  document.title = `Sync ${s.sync_id} · zmine`;
}

// ---- SQL console -------------------------------------------------------------

// A statement for the SQL page to open in a new tab (workbench.js).
let pendingSql = null;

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
  const [path, query = ""] = location.hash.replace(/^#\/?/, "").split("?");
  const parts = path.split("/").map(decodeURIComponent);
  document.title = "zmine";
  const section = parts[0] === "sql" ? "sql"
    : parts[0] === "compounds" || parts[0] === "compound" ? "compounds"
      : ["ops", "run", "sync"].includes(parts[0]) ? "ops"
          : parts[0] === "categories" ? "categories"
            : parts[0] === "library" ? "library"
              : parts[0] === "ids" ? "ids"
              : parts[0] === "settings" ? "settings" : "search";
  document.body.classList.toggle("bare", parts[0] === "file" || parts[0] === "compound-file");
  // The selection of entries to compare belongs to the result pages.
  document.body.classList.toggle("results-page", ["search", "ids", "compare"].includes(section) || parts[0] === "compare" || parts[0] === "");
  for (const link of document.querySelectorAll("[data-nav]")) {
    link.classList.toggle("active", link.dataset.nav === section && parts[0] !== "entry");
  }
  if (parts[0] === "sql") return renderSql();
  if (parts[0] === "advanced") return renderSearch(new URLSearchParams(query), { conditions: true });
  if (parts[0] === "library") return renderLibrary();
  if (parts[0] === "ids") return renderIdList(new URLSearchParams(query));
  if (parts[0] === "compare") return renderCompare(new URLSearchParams(query));
  if (parts[0] === "settings") return renderSettings();
  if (parts[0] === "categories") return parts[1] ? renderCategoryInfo(parts[1]) : renderCategories(new URLSearchParams(query));
  if (parts[0] === "ops") return renderOps();
  if (parts[0] === "run" && parts[1]) return renderRun(parts[1]);
  if (parts[0] === "sync" && parts[1]) return renderSyncDetail(parts[1]);
  if (parts[0] === "compounds" && info.chem_schema) return renderCompounds();
  if (parts[0] === "compound" && parts[1] && info.chem_schema) return renderCompound(parts[1], parts[2]);
  if (parts[0] === "file" && parts[1]) return renderFileWindow(parts[1], new URLSearchParams(query));
  if (parts[0] === "compound-file" && parts[1] && info.chem_schema) return renderFileWindow(parts[1], new URLSearchParams(query), "compound");
  if (parts[0] === "entry" && parts[1]) {
    if (parts[2] === "category" && parts[3]) return renderCategory(parts[1], parts[3]);
    return renderEntry(parts[1], parts[2]);
  }
  return renderSearch(new URLSearchParams(query));
}

document.getElementById("quick").addEventListener("submit", (e) => {
  e.preventDefault();
  const input = document.getElementById("quick-id");
  const text = input.value.trim();
  if (text) location.hash = searchHash({ text });
  input.value = "";
});

window.addEventListener("hashchange", route);

// The header's theme switch: the system's, dark, light, in turn.
(function themeSwitch() {
  const button = document.getElementById("theme");
  const names = { auto: "the system's", dark: "dark", light: "light" };
  const label = () => {
    const theme = document.documentElement.dataset.theme || "auto";
    button.replaceChildren(icon(theme === "dark" ? "moon" : theme === "light" ? "sun" : "auto"));
    button.title = `Theme: ${names[theme]}; click to switch`;
    button.setAttribute("aria-label", button.title);
  };
  document.querySelector(".settings-link").replaceChildren(icon("settings"));
  label();
  button.addEventListener("click", () => {
    const order = ["auto", "dark", "light"];
    const next = order[(order.indexOf(document.documentElement.dataset.theme || "auto") + 1) % order.length];
    if (next === "auto") delete document.documentElement.dataset.theme; else document.documentElement.dataset.theme = next;
    try { localStorage.setItem("zmine.theme", JSON.stringify(next)); } catch { /* not kept */ }
    label();
  });
})();

(async function start() {
  try {
    let catalogInfo;
    [info, catalogInfo] = await Promise.all([api("/api/info"), api("/api/attributes")]);
    indexAttributes(catalogInfo);
    if (info.chem_schema) document.querySelector('[data-nav="compounds"]').hidden = false;
    document.getElementById("info").textContent =
      `zmine ${info.zmine_version} · schema ${info.schema || "default"} v${info.schema_version} · ${info.entries.toLocaleString()} entries`;
    route();
    drawSelectionBar();
  } catch (error) {
    showError(error);
  }
})();
