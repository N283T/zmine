// The entry pages of the zmine front end, laid out after the structure pages
// of RCSB PDB so that people who know those find their way here. Loaded
// before app.js, whose helpers (h, api, show, value, table, ...) it uses at
// call time. Everything comes from GET /api/entries/{id} (docs/GUI.md).
"use strict";

// ---- Mol* ------------------------------------------------------------------

// The vendored Mol* (web/vendor/molstar/README.md), loaded the first time a
// structure is shown.
const molstarBase = "/vendor/molstar-5.13.1/";
let molstarLoading = null;
let currentViewer = null;

function loadMolstar() {
  if (!molstarLoading) {
    molstarLoading = new Promise((resolve, reject) => {
      document.head.append(h("link", { rel: "stylesheet", href: molstarBase + "molstar.css" }));
      const script = h("script", { src: molstarBase + "molstar.js" });
      script.addEventListener("load", () => resolve(window.molstar));
      script.addEventListener("error", () => { molstarLoading = null; reject(new Error("Mol* could not be loaded")); });
      document.head.append(script);
    });
  }
  return molstarLoading;
}

function disposeViewer() {
  if (currentViewer) {
    try { currentViewer.plugin.dispose(); } catch { /* already gone */ }
    currentViewer = null;
  }
}

function fileUrl(entry) {
  return `/api/entries/${encodeURIComponent(entry.pdbid)}/file`;
}

function viewerBox(entry) {
  const box = h("div", { class: "viewer-box" });
  if (!entry.source || !entry.source.source_path) {
    box.append(h("p", { class: "muted" }, "The file this entry was loaded from is not recorded, so it cannot be shown in 3D."));
    return box;
  }
  const start = async () => {
    button.disabled = true;
    button.textContent = "Loading the viewer…";
    const host = h("div", { class: "viewer" });
    try {
      const molstar = await loadMolstar();
      box.replaceChildren(host);
      disposeViewer();
      currentViewer = await molstar.Viewer.create(host, {
        layoutIsExpanded: false,
        layoutShowControls: false,
        layoutShowRemoteState: false,
        layoutShowSequence: true,
        layoutShowLog: false,
        layoutShowLeftPanel: false,
        viewportShowExpand: true,
        viewportShowSelectionMode: false,
        viewportShowAnimation: false,
        collapseLeftPanel: true,
        pdbProvider: "rcsb",
        emdbProvider: "rcsb",
      });
      await currentViewer.loadStructureFromUrl(fileUrl(entry), "mmcif", false, { label: entry.pdbid.toUpperCase() });
    } catch (error) {
      box.replaceChildren(h("p", { class: "error" }, String(error.message || error)));
    }
  };
  const button = h("button", { type: "button", class: "primary", onclick: start }, "Show in 3D");
  box.append(h("div", { class: "viewer-placeholder" },
    button,
    h("span", { class: "muted small" }, "The deposited model in Mol*")));
  return box;
}

// ---- Formatting ------------------------------------------------------------

function present(v) {
  return v !== null && v !== undefined && v !== "" && !(Array.isArray(v) && v.length === 0);
}

function num(v, digits) {
  if (!present(v)) return null;
  const n = Number(v);
  return Number.isFinite(n) ? n.toFixed(digits) : String(v);
}

function count(v) {
  return present(v) ? Number(v).toLocaleString() : null;
}

function unique(values) {
  return [...new Set(values.filter(present))];
}

function external(href, text) {
  return h("a", { href, target: "_blank", rel: "noopener noreferrer", class: "external" }, text);
}

// A list of facts, each [label, value]; facts without a value are left out.
function facts(pairs, wide) {
  const rows = pairs.filter(([, v]) => present(v));
  if (!rows.length) return null;
  return h("dl", { class: wide ? "facts wide" : "facts" },
    rows.map(([k, v]) => [h("dt", {}, k), h("dd", {}, v instanceof Node || Array.isArray(v) ? v : String(v))]));
}

function section(title, ...content) {
  const body = content.flat(Infinity).filter((n) => n !== null && n !== undefined && n !== false);
  if (!body.length) return null;
  return h("section", { class: "entry-section" }, h("h2", {}, title), body);
}

// A simple table: `columns` is a list of [label, (row) => cell, numeric?].
function grid(rows, columns) {
  if (!rows.length) return null;
  return h("div", { class: "scroll" }, h("table", { class: "entry-table" },
    h("thead", {}, h("tr", {}, columns.map(([label, , n]) => h("th", { class: n ? "num" : null }, label)))),
    h("tbody", {}, rows.map((row) => h("tr", {}, columns.map(([, cell, n]) => {
      const v = cell(row);
      return h("td", { class: n ? "num" : null }, present(v) ? v : h("span", { class: "null" }, "—"));
    }))))));
}

function joined(nodes, separator = ", ") {
  const out = [];
  nodes.forEach((n, i) => { if (i) out.push(separator); out.push(n); });
  return out;
}

function lower(v) {
  return present(v) ? String(v).toLowerCase() : "";
}

// ---- The entry, combined ---------------------------------------------------

const polymerTypes = {
  "polypeptide(l)": "Protein",
  "polypeptide(d)": "Protein (D)",
  "polydeoxyribonucleotide": "DNA",
  "polyribonucleotide": "RNA",
  "polydeoxyribonucleotide/polyribonucleotide hybrid": "DNA/RNA hybrid",
  "cyclic-pseudo-peptide": "Cyclic pseudo-peptide",
  "peptide nucleic acid": "Peptide nucleic acid",
};

const waterIds = new Set(["HOH", "DOD"]);

// Joins the fields of the API into one object per entity.
function combine(e) {
  const m = e.molecules || {};
  const entities = new Map();
  const ensure = (id) => {
    if (!entities.has(id)) entities.set(id, { id, organisms: [], hosts: [], genes: [], uniprot: [], refs: [], chains: [], asyms: [], names: [] });
    return entities.get(id);
  };
  for (const x of m.entities || []) Object.assign(ensure(x.id), x);
  for (const x of e.entity_summary || []) ensure(x.entity_id).summary = x;
  for (const x of m.polymers || []) ensure(x.entity_id).polymer = x;
  for (const x of m.names || []) ensure(x.entity_id).names.push(x.name);
  for (const x of [...(m.src_gen || []), ...(m.src_nat || []), ...(m.src_syn || [])]) {
    const t = ensure(x.entity_id);
    if (present(x.organism)) t.organisms.push({ name: x.organism, taxonomy_id: x.taxonomy_id });
    if (present(x.host)) t.hosts.push({ name: x.host, taxonomy_id: x.host_taxonomy_id });
    if (present(x.gene)) t.genes.push(...String(x.gene).split(/,\s*/));
  }
  for (const x of m.references || []) {
    const t = ensure(x.entity_id);
    if (x.db_name === "UNP" && present(x.accession)) t.uniprot.push(x.accession);
    else if (present(x.accession) || present(x.db_code)) t.refs.push(x);
  }
  for (const x of e.chains || []) {
    const t = ensure(x.entity_id);
    t.chains.push(x.auth_asym_id);
    t.asyms.push(x);
  }
  for (const x of m.nonpolymers || []) Object.assign(ensure(x.entity_id), { comp_id: x.comp_id, comp_name: x.name });
  for (const x of m.branches || []) ensure(x.entity_id).branch = x;
  for (const x of m.branch_descriptors || []) {
    const t = ensure(x.entity_id);
    (t.descriptors ||= []).push(x);
  }
  for (const t of entities.values()) {
    t.organisms = dedupe(t.organisms);
    t.hosts = dedupe(t.hosts);
    t.genes = unique(t.genes);
    t.uniprot = unique(t.uniprot);
    t.chains = unique(t.chains);
    if (!t.chains.length && t.polymer && present(t.polymer.strand_ids)) t.chains = t.polymer.strand_ids.split(",");
  }
  const components = new Map((m.components || []).map((c) => [c.id, c]));
  const asymToAuth = new Map((e.chains || []).map((c) => [c.label_asym_id, c.auth_asym_id]));
  return { entities: [...entities.values()], components, asymToAuth };
}

function dedupe(organisms) {
  const seen = new Map();
  for (const o of organisms) if (!seen.has(o.name)) seen.set(o.name, o);
  return [...seen.values()];
}

function organismLinks(list) {
  return joined(list.map((o) => present(o.taxonomy_id)
    ? external(`https://www.ncbi.nlm.nih.gov/Taxonomy/Browser/wwwtax.cgi?id=${encodeURIComponent(o.taxonomy_id)}`, organismName(o.name))
    : h("span", {}, organismName(o.name))));
}

function isPolymer(t) {
  return t.type === "polymer";
}

function polymerKind(t) {
  const type = lower(t.polymer && t.polymer.type);
  return polymerTypes[type] || (t.polymer && t.polymer.type) || "Polymer";
}

function releaseDate(e) {
  const revisions = (e.entry && e.entry.revisions) || [];
  const first = revisions.find((r) => r.ordinal === 1) || revisions[0];
  return first ? first.date : (e.overview || {})["zmine.initial_release_date"];
}

function primaryCitation(e) {
  const citations = (e.entry && e.entry.citations) || [];
  return citations.find((c) => c.id === "primary") || citations[0] || null;
}

function citationAuthors(e, id) {
  return ((e.entry && e.entry.citation_authors) || []).filter((a) => a.citation_id === id).map((a) => a.name);
}

// "A2B2"-style composition of the polymer entities in an assembly, letters
// given in order of copy number and then entity, as RCSB does.
function stoichiometry(assembly, byId) {
  const parts = (assembly.entities || [])
    .filter((x) => byId.has(x.entity_id) && isPolymer(byId.get(x.entity_id)))
    .sort((a, b) => b.copy_count - a.copy_count || a.entity_id.length - b.entity_id.length || a.entity_id.localeCompare(b.entity_id));
  if (!parts.length) return null;
  const total = parts.reduce((s, x) => s + x.copy_count, 0);
  const formula = parts.map((x, i) => letter(i) + (x.copy_count > 1 ? x.copy_count : "")).join("");
  const kind = total === 1 ? "Monomer" : `${parts.length === 1 ? "Homo" : "Hetero"} ${total}-mer`;
  return `${kind} – ${formula}`;
}

function letter(i) {
  let s = "";
  let n = i;
  do { s = String.fromCharCode(65 + (n % 26)) + s; n = Math.floor(n / 26) - 1; } while (n >= 0);
  return s;
}

const assemblyMethods = {
  author_defined_assembly: "Author defined",
  software_defined_assembly: "Software defined",
  author_and_software_defined_assembly: "Author and software defined",
};

// ---- Header ----------------------------------------------------------------

function entryHeader(e, c) {
  const entry = e.entry || {};
  const o = e.overview || {};
  const id = e.pdbid.toUpperCase();
  const title = (entry.struct && entry.struct.title) || o["struct.title"] || "";
  const polymers = c.entities.filter(isPolymer);
  const organisms = dedupe(polymers.flatMap((t) => t.organisms));
  const hosts = dedupe(polymers.flatMap((t) => t.hosts));
  const mutation = e.molecules && e.molecules.entities
    ? (polymers.some((t) => present(t.mutation)) ? "Yes" : "No") : null;
  const classification = entry.keywords && entry.keywords.classification;
  const funding = (entry.funding || []).map((f) => f.country ? `${f.organization} (${f.country})` : f.organization);
  return h("header", { class: "entry-head" },
    h("div", {},
      h("div", { class: "entry-id" }, h("span", { class: "mono" }, id),
        present(e.extended_pdbid) ? h("span", { class: "muted mono small" }, e.extended_pdbid) : null),
      h("h1", { class: "entry-title" }, title),
      facts([
        ["PDB DOI", present(entry.doi) ? external("https://doi.org/" + entry.doi, entry.doi) : null],
        ["Classification", present(classification)
          ? h("a", { href: "#/", onclick: (ev) => { ev.preventDefault(); findEntriesWith("struct_keywords.pdbx_keywords", classification); } }, titleCase(classification))
          : null],
        ["Organisms", organisms.length ? organismLinks(organisms) : null],
        ["Expression System", hosts.length ? organismLinks(hosts) : null],
        ["Mutations", mutation],
        ["Deposited", entry.status && entry.status.deposited],
        ["Released", releaseDate(e)],
        ["Authors", shortList((entry.authors || []).map((a) => a.name), 12, ", ")],
        ["Funding", shortList(unique(funding), 2)],
      ]),
      entryActions(e)),
    h("aside", { class: "entry-side" }, snapshot(e), validationSlider(e)));
}

// A list that shows its first `limit` items and the rest on a click. With a
// separator the items run on as text; without one each is on its own line.
function shortList(items, limit, separator) {
  if (!items.length) return null;
  const render = (list) => separator ? list.join(separator) : list.map((x) => h("div", {}, x));
  if (items.length <= limit + 1) return h("div", {}, render(items));
  const box = h("div", {}, render(items.slice(0, limit)));
  const more = h("button", { type: "button", class: "link more" }, `+ ${items.length - limit} more`);
  more.addEventListener("click", () => box.replaceChildren(render(items)));
  if (separator) box.append(" ", more); else box.append(more);
  return box;
}

// What can be done with the entry, as one row of buttons, and the same entry
// at the other PDB sites.
function entryActions(e) {
  const id = e.pdbid.toUpperCase();
  const pid = encodeURIComponent(e.pdbid);
  return h("div", { class: "entry-actions" },
    h("a", { class: "tool-button", href: fileUrl(e), download: "", title: "Download the mmCIF file" }, icon("download", 16), "mmCIF"),
    e.source && e.source.source_path
      ? h("button", { type: "button", class: "tool-button", title: `Copy the file path: ${e.source.source_path}`, onclick: () => copyText(e.source.source_path, "the file path") }, icon("copy", 16), "Path")
      : null,
    openInMenu(e),
    h("span", { class: "spacer" }),
    h("span", { class: "elsewhere" },
      h("span", { class: "muted small" }, "Also at"),
      external(`https://www.rcsb.org/structure/${id}`, "RCSB PDB"),
      external(`https://pdbj.org/mine/summary/${pid}`, "PDBj"),
      external(`https://www.ebi.ac.uk/pdbe/entry/pdb/${pid}`, "PDBe")));
}

// A value the PDB writes as an all-capital term ("SUBTOMOGRAM AVERAGING"),
// in title case; mixed case and names are left alone by the callers.
function term(v) {
  if (!present(v)) return v;
  const text = String(v);
  return /[a-z]/.test(text) ? text : titleCase(text);
}

// The "Experimental Data Snapshot" box.
function snapshot(e) {
  const x = e.experiment || {};
  const o = e.overview || {};
  const methods = x.methods || o["exptl.method"] || [];
  const refine = x.refine || [];
  const rows = [["Method", methods.length ? methods.map(titleCase).join(", ") : null]];
  const xray = refine.find((r) => /X-RAY|NEUTRON|ELECTRON CRYSTALLOGRAPHY|FIBER|POWDER/i.test(r.method || "")) || null;
  const em = (x.em_reconstruction || [])[0];
  if (xray) {
    rows.push(
      ["Resolution", present(xray.resolution_high) ? `${num(xray.resolution_high, 2)} Å` : null],
      ["R-Value Free", num(xray.r_free, 3)],
      ["R-Value Work", num(xray.r_work, 3)],
      ["R-Value Observed", num(xray.r_observed, 3)]);
  } else if (em) {
    rows.push(
      ["Resolution", present(em.resolution) ? `${num(em.resolution, 2)} Å` : null],
      ["Aggregation State", x.em_experiment && term(x.em_experiment.aggregation_state)],
      ["Reconstruction", x.em_experiment && term(x.em_experiment.reconstruction_method)]);
  } else if (x.nmr_ensemble) {
    rows.push(
      ["Conformers Calculated", x.nmr_ensemble.calculated],
      ["Conformers Submitted", x.nmr_ensemble.submitted],
      ["Selection Criteria", x.nmr_ensemble.criteria]);
  } else if (present(o["zmine.resolution"])) {
    rows.push(["Resolution", `${num(o["zmine.resolution"], 2)} Å`]);
  }
  return h("div", { class: "panel snapshot" }, h("h3", {}, "Experimental Data Snapshot"), facts(rows, true));
}

// ---- Validation ------------------------------------------------------------

// Percentile metrics of the wwPDB validation report, in RCSB's order. Each
// names where its raw value is.
const validationMetrics = [
  { types: ["PDB-Rfree", "R_free"], label: "Rfree", raw: (v) => v.diffraction && num(v.diffraction.r_free, 3) },
  { types: ["all_atom_clashscore", "clashscore"], label: "Clashscore", raw: (v) => v.geometry && num(v.geometry.clashscore, 0) },
  { types: ["Ramachandran_outlier_percent", "percent-rama-outliers"], label: "Ramachandran outliers", raw: (v) => v.geometry && present(v.geometry.ramachandran_outliers) ? `${num(v.geometry.ramachandran_outliers, 1)}%` : null },
  { types: ["rotamer_outliers_percent", "percent-rota-outliers"], label: "Sidechain outliers", raw: (v) => v.geometry && present(v.geometry.rotamer_outliers) ? `${num(v.geometry.rotamer_outliers, 1)}%` : null },
  { types: ["RSRZ_outliers_percent", "percent-RSRZ-outliers"], label: "RSRZ outliers", raw: (v) => v.diffraction && present(v.diffraction.rsrz_outliers) ? `${num(v.diffraction.rsrz_outliers, 1)}%` : null },
  { types: ["RNAsuiteness", "RNA_suiteness"], label: "RNA backbone", raw: () => null },
  { types: ["Q_score", "Q-score", "q_relative"], label: "Q-score", raw: (v) => v.em && num(v.em.q_score, 3) },
];

function metricFor(type) {
  return validationMetrics.find((m) => m.types.some((t) => t.toLowerCase() === String(type).toLowerCase()));
}

function validationReportUrl(pdbid) {
  const id = pdbid.toLowerCase();
  return `https://files.wwpdb.org/pub/pdb/validation_reports/${id.slice(1, 3)}/${id}/${id}_full_validation.pdf.gz`;
}

// The percentile slider of the wwPDB validation report: per metric, the
// entry's rank among all entries (filled marker) and among entries of
// similar resolution (open marker). Higher is better.
function validationSlider(e) {
  const v = e.validation || {};
  if (!v.percentiles) return null;
  const head = h("h3", {}, "wwPDB Validation");
  if (!v.percentiles.length) {
    return h("div", { class: "panel" }, head, h("p", { class: "muted small" }, "No validation report was loaded for this entry."));
  }
  const byType = new Map();
  for (const p of v.percentiles) {
    if (!byType.has(p.type)) byType.set(p.type, []);
    byType.get(p.type).push(p);
  }
  const rows = [];
  let similarRange = null;
  for (const metric of validationMetrics) {
    const type = [...byType.keys()].find((t) => metric.types.some((m) => m.toLowerCase() === t.toLowerCase()));
    if (!type) continue;
    const ranks = byType.get(type);
    const all = ranks.find((p) => p.range === "all");
    const similar = ranks.find((p) => p.range !== "all");
    if (similar) similarRange = similar;
    rows.push(sliderRow(metric.label, metric.raw(v), all, similar));
  }
  for (const [type, ranks] of byType) {
    if (metricFor(type)) continue;
    rows.push(sliderRow(type.replace(/_/g, " "), null, ranks.find((p) => p.range === "all"), ranks.find((p) => p.range !== "all")));
  }
  return h("div", { class: "panel validation" }, head,
    h("div", { class: "slider-scale small muted" }, h("span", {}, "Worse"), h("span", {}, "Percentile ranks"), h("span", {}, "Better")),
    rows,
    h("div", { class: "slider-legend small muted" },
      h("span", {}, h("span", { class: "legend-chip" }, h("span", { class: "mark all" })), "All structures"),
      h("span", { title: similarRange && present(similarRange.resolution_high) ? `${num(similarRange.resolution_high, 2)}–${num(similarRange.resolution_low, 2)} Å` : null },
        h("span", { class: "legend-chip" }, h("span", { class: "mark similar" })), similarRange && present(similarRange.resolution_high) ? "Similar resolution" : "Similar structures")),
    h("p", { class: "small report-link" }, external(validationReportUrl(e.pdbid), "Full report (PDF)")));
}

function sliderRow(label, raw, all, similar) {
  const marker = (p, cls) => p && present(p.rank)
    ? h("span", { class: "mark " + cls, style: `left: ${Math.max(0, Math.min(100, Number(p.rank)))}%`, title: `${num(p.rank, 1)} percentile of ${count(p.entries)} entries` })
    : null;
  return h("div", { class: "slider-row" },
    h("div", { class: "slider-label" }, label, present(raw) ? h("span", { class: "muted" }, " ", raw) : null),
    h("div", { class: "slider-track" }, marker(all, "all"), marker(similar, "similar")));
}

// ---- Summary tab -----------------------------------------------------------

function literature(e) {
  const c = primaryCitation(e);
  if (!c) return null;
  const authors = citationAuthors(e, c.id);
  const journal = lower(c.journal) === "to be published" ? "To be published"
    : [c.journal, present(c.volume) ? c.volume : null].filter(present).join(" ")
      + (present(c.page_first) ? `: ${c.page_first}${present(c.page_last) ? "–" + c.page_last : ""}` : "");
  const others = ((e.entry && e.entry.citations) || []).filter((x) => x !== c);
  return section("Literature",
    h("div", { class: "citation" },
      h("p", { class: "citation-title" }, c.title || "(no title)"),
      authors.length ? h("p", { class: "muted" }, authors.join(", ")) : null,
      h("p", {}, journal, present(c.year) ? ` (${c.year})` : ""),
      h("p", { class: "entry-links" },
        present(c.pubmed) ? external(`https://pubmed.ncbi.nlm.nih.gov/${encodeURIComponent(c.pubmed)}/`, `PubMed ${c.pubmed}`) : null,
        present(c.doi) ? external(`https://doi.org/${c.doi}`, `DOI ${c.doi}`) : null)),
    others.length ? h("details", {}, h("summary", {}, `Other citations (${others.length})`),
      others.map((x) => h("p", { class: "small" }, x.title || "(no title)", " — ", [x.journal, x.volume, x.year].filter(present).join(" "),
        present(x.doi) ? [" ", external(`https://doi.org/${x.doi}`, "DOI")] : null))) : null);
}

function macromoleculeContent(e, c) {
  const polymers = c.entities.filter(isPolymer);
  const polymerIds = new Set(polymers.map((t) => t.id));
  const weight = c.entities.filter((t) => t.type !== "water" && present(t.formula_weight))
    .reduce((s, t) => s + Number(t.formula_weight) * Number(t.count || t.summary?.chain_count || 1), 0);
  const chains = e.chains || [];
  const modeled = chains.filter((x) => polymerIds.has(x.entity_id)).reduce((s, x) => s + (x.residue_count || 0), 0);
  const deposited = polymers.reduce((s, t) => s + (t.summary ? (t.summary.sequence_length || 0) * (t.summary.chain_count || 0) : 0), 0);
  const atoms = chains.reduce((s, x) => s + (x.atom_count || 0), 0);
  return h("div", { class: "content-stats" },
    stat("Total Structure Weight", weight ? `${(weight / 1000).toFixed(2)} kDa` : null),
    stat("Atom Count", count(atoms || (e.atom_site || {}).row_count)),
    stat("Modeled Residue Count", count(modeled)),
    stat("Deposited Residue Count", count(deposited)),
    stat("Unique Protein Chains", count(polymers.filter((t) => polymerKind(t).startsWith("Protein")).length)));
}

function stat(label, v) {
  return h("div", { class: "stat" }, h("div", { class: "k" }, label), h("div", { class: "v" }, value(v)));
}

function chainList(t) {
  return t.chains.length ? h("span", { class: "mono" }, t.chains.join(", ")) : null;
}

function macromolecules(e, c) {
  const polymers = c.entities.filter(isPolymer);
  if (!polymers.length) return null;
  const kinds = new Map();
  for (const t of polymers) {
    const kind = polymerKind(t);
    if (!kinds.has(kind)) kinds.set(kind, []);
    kinds.get(kind).push(t);
  }
  return section("Macromolecules",
    macromoleculeContent(e, c),
    [...kinds].map(([kind, list]) => [
      h("h3", {}, `${kind} (${list.length} ${list.length === 1 ? "entity" : "entities"})`),
      grid(list, [
        ["Entity", (t) => t.id],
        ["Molecule", (t) => h("div", {},
          h("div", { class: "molecule" }, t.description || t.names[0] || "—"),
          t.names.length && t.description ? h("div", { class: "muted small" }, t.names.join("; ")) : null)],
        ["Chains", chainList],
        ["Length", (t) => count(t.summary && t.summary.sequence_length), true],
        ["Organism", (t) => t.organisms.length ? organismLinks(t.organisms) : null],
        ["Details", (t) => polymerDetails(t)],
        ["", (t) => t.polymer && present(t.polymer.sequence) ? sequenceToggle(e, t) : null],
      ]),
    ]));
}

// A button that opens the entity's sequence in a row of its own under the
// entity's row, across the whole table, so that the columns keep their
// widths and the sequence has the room of the page.
function sequenceToggle(e, t) {
  let row = null;
  const button = h("button", { type: "button", class: "tool-button small-tool", "aria-expanded": "false", title: "Show the sequence" }, icon("sequence", 16), "Sequence");
  button.addEventListener("click", () => {
    const tr = button.closest("tr");
    if (row) {
      row.remove();
      row = null;
    } else {
      row = h("tr", { class: "seq-row" }, h("td", { colspan: String(tr.children.length) }, sequenceViewer(e, t)));
      tr.after(row);
    }
    tr.classList.toggle("open", Boolean(row));
    button.setAttribute("aria-expanded", String(Boolean(row)));
    button.title = row ? "Hide the sequence" : "Show the sequence";
  });
  return button;
}

// ---- Sequences -------------------------------------------------------------

// Residue classes for colouring, by one-letter code: proteins by side-chain
// property, nucleic acids by base.
const residueClass = {
  protein: {
    A: "hyd", V: "hyd", L: "hyd", I: "hyd", M: "hyd", F: "aro", W: "aro", Y: "aro", C: "cys",
    S: "pol", T: "pol", N: "pol", Q: "pol", G: "gly", P: "pro",
    K: "pos", R: "pos", H: "pos", D: "neg", E: "neg",
  },
  nucleic: { A: "na-a", C: "na-c", G: "na-g", U: "na-u", T: "na-t" },
};

const residueLegend = {
  protein: [["hyd", "hydrophobic"], ["aro", "aromatic"], ["pol", "polar"], ["pos", "positive"], ["neg", "negative"], ["gly", "Gly"], ["pro", "Pro"], ["cys", "Cys"]],
  nucleic: [["na-a", "A"], ["na-c", "C"], ["na-g", "G"], ["na-u", "U"], ["na-t", "T"]],
};

function cleanSequence(seq) {
  return String(seq || "").replace(/\s+/g, "");
}

function fasta(e, t) {
  const organisms = t.organisms.map((o) => o.taxonomy_id ? `${o.name} (${o.taxonomy_id})` : o.name).join(", ");
  const header = [`${e.pdbid.toUpperCase()}_${t.id}`, `Chains ${t.chains.join(", ")}`, t.description || "", organisms]
    .filter(present).join("|");
  const seq = cleanSequence(t.polymer.sequence);
  const lines = [];
  for (let i = 0; i < seq.length; i += 80) lines.push(seq.slice(i, i + 80));
  return `>${header}\n${lines.join("\n")}\n`;
}

let sequenceColours = pref("sequenceColours", true);

// One polymer entity's sequence in blocks of ten, as many blocks to a line
// as the width holds, numbered per line, coloured by residue class, with
// buttons to copy it or save it as FASTA.
function sequenceViewer(e, t) {
  const seq = cleanSequence(t.polymer.sequence);
  const kind = /polypeptide|peptide/i.test(t.polymer.type || "") ? "protein" : "nucleic";
  const classes = residueClass[kind];
  const box = h("div", { class: "seq-view" });
  let perLine = 0;
  const draw = () => {
    const probe = h("span", { class: "seq-probe" }, "0000000000");
    box.append(probe);
    const ten = probe.getBoundingClientRect().width || 90;
    probe.remove();
    const room = box.clientWidth - ten * 0.8;
    const blocks = Math.max(1, Math.min(10, Math.floor(room / (ten * 1.12))));
    perLine = blocks * 10;
    const lines = [];
    for (let i = 0; i < seq.length; i += perLine) {
      const parts = [];
      for (let j = i; j < Math.min(i + perLine, seq.length); j += 10) {
        const chunk = seq.slice(j, Math.min(j + 10, seq.length));
        parts.push(h("span", { class: "seq-block" }, sequenceColours
          ? [...chunk].map((r, k) => h("span", { class: "res " + (classes[r] || "other"), title: `${r}${j + k + 1}` }, r))
          : chunk));
      }
      lines.push(h("div", { class: "seq-line" }, h("span", { class: "seq-num" }, String(i + 1)), parts));
    }
    box.replaceChildren(...lines);
  };
  const legend = h("span", { class: "seq-legend small" }, residueLegend[kind].map(([cls, label]) =>
    h("span", {}, h("span", { class: "res-chip res " + cls }), label)));
  legend.hidden = !sequenceColours;
  const colour = iconButton("palette", "Colour by residue class", () => {
    sequenceColours = !sequenceColours;
    setPref("sequenceColours", sequenceColours);
    colour.classList.toggle("on", sequenceColours);
    colour.setAttribute("aria-pressed", String(sequenceColours));
    legend.hidden = !sequenceColours;
    draw();
  }, { class: sequenceColours ? "on" : "" });
  colour.setAttribute("aria-pressed", String(sequenceColours));
  const name = `${e.pdbid.toUpperCase()}_${t.id}`;
  const panel = h("div", { class: "seq-panel" },
    h("div", { class: "seq-tools" },
      h("span", { class: "seq-length mono small" }, `${seq.length.toLocaleString()} ${kind === "protein" ? "aa" : "nt"}`),
      iconButton("copy", "Copy the sequence", () => copyText(seq, "the sequence"), { text: "Copy" }),
      iconButton("copy", "Copy as FASTA", () => copyText(fasta(e, t), "FASTA"), { text: "FASTA" }),
      iconButton("download", "Save as a FASTA file", () => saveBlob(new Blob([fasta(e, t)], { type: "text/plain" }), `${name}.fasta`), { text: ".fasta" }),
      colour, legend),
    box);
  // Drawn once it is in the page and has a width, and again when the width
  // changes the number of blocks a line holds.
  requestAnimationFrame(draw);
  if (window.ResizeObserver) {
    let width = 0;
    new ResizeObserver(() => {
      if (Math.abs(box.clientWidth - width) < 4) return;
      width = box.clientWidth;
      draw();
    }).observe(box);
  }
  return panel;
}

function sequenceTab(e, c) {
  const polymers = c.entities.filter((t) => isPolymer(t) && t.polymer && present(t.polymer.sequence));
  if (!polymers.length) return [h("p", { class: "muted" }, "No polymer sequences were loaded for this entry.")];
  const all = polymers.map((t) => fasta(e, t)).join("");
  return [
    h("div", { class: "seq-tools" },
      h("span", { class: "muted small" }, `${polymers.length} ${polymers.length === 1 ? "sequence" : "sequences"}`),
      iconButton("copy", "Copy every sequence as FASTA", () => copyText(all, "every sequence as FASTA"), { text: "All as FASTA" }),
      iconButton("download", "Save every sequence as one FASTA file", () => saveBlob(new Blob([all], { type: "text/plain" }), `${e.pdbid.toUpperCase()}.fasta`), { text: `${e.pdbid.toUpperCase()}.fasta` })),
    polymers.map((t) => section(`Entity ${t.id}: ${t.description || polymerKind(t)}`,
      h("p", { class: "muted small" }, [polymerKind(t), `Chains ${t.chains.join(", ")}`, t.organisms.map((o) => organismName(o.name)).join(", ")].filter(present).join(" · ")),
      sequenceViewer(e, t))),
  ];
}

// ---- The mmCIF file --------------------------------------------------------

// The file the entry was loaded from, as text, split into its categories at
// the "#" lines that separate them in PDB files. Fetched when asked for:
// the browser decompresses it, and a large structure is many megabytes.
const fileCache = { id: null, lines: null, blocks: null };
const fileLinesShown = 2000;

function splitCif(text) {
  const lines = text.split(/\r?\n/);
  const blocks = [];
  let start = 0;
  const close = (end) => {
    if (end <= start) return;
    const body = lines.slice(start, end);
    const tag = body.find((l) => l.startsWith("_"));
    const name = tag ? tag.slice(1, tag.indexOf(".") > 0 ? tag.indexOf(".") : undefined) : (body[0].startsWith("data_") ? body[0] : "(other)");
    const loop = body.some((l) => l.startsWith("loop_"));
    const items = body.filter((l) => l.startsWith("_")).length;
    const rows = loop ? body.filter((l) => l.trim() && !l.startsWith("_") && !l.startsWith("loop_")).length : 1;
    blocks.push({ name, lines: body, start, loop, items, rows });
  };
  lines.forEach((line, i) => {
    if (line.trimEnd() === "#") { close(i); start = i + 1; }
  });
  close(lines.length);
  return { lines, blocks };
}

// The entry's file as lines and as one block per category, read once per
// entry and kept for the tab and the file window.
async function loadFile(e) {
  if (fileCache.id !== e.pdbid) {
    const response = await fetch(fileUrl(e));
    if (!response.ok) throw new Error(`the server answered ${response.status}`);
    const { lines, blocks } = splitCif(await response.text());
    Object.assign(fileCache, { id: e.pdbid, lines, blocks });
  }
  return fileCache;
}

// The file window shows one entry's file; a later "Open in a window"
// replaces what it shows. Category pages tell it which category they show.
const fileWindowName = "zmine-file";
const fileChannel = "BroadcastChannel" in window ? new BroadcastChannel("zmine-file") : null;

function openFileWindow(pdbid, category) {
  const url = `${location.pathname}#/file/${encodeURIComponent(pdbid)}${category ? "?c=" + encodeURIComponent(category) : ""}`;
  const opened = window.open(url, fileWindowName, "popup,width=1000,height=900");
  if (opened) opened.focus();
}

function cifText(lines) {
  return lines.map((line) => {
    if (line.startsWith("_")) {
      const space = line.search(/\s/);
      const tag = space < 0 ? line : line.slice(0, space);
      return [h("span", { class: "cif-tag" }, tag), space < 0 ? "" : line.slice(space), "\n"];
    }
    if (line.startsWith("loop_") || line.startsWith("data_")) return [h("span", { class: "cif-key" }, line), "\n"];
    return line + "\n";
  });
}

function fileTab(e) {
  const box = h("div", { class: "file-view" });
  const s = e.source || {};
  if (!s.source_path) return [h("p", { class: "muted" }, "The file this entry was loaded from is not recorded.")];
  const load = async () => {
    box.replaceChildren(h("p", { class: "muted" }, "Reading the file…"));
    try {
      drawFile(box, e, (await loadFile(e)).blocks);
    } catch (error) {
      box.replaceChildren(h("p", { class: "error" }, `The file could not be read: ${error.message}`));
    }
  };
  const size = Number(s.source_size || 0);
  if (fileCache.id === e.pdbid || size < 5e6) {
    load();
  } else {
    box.append(h("div", { class: "viewer-placeholder" },
      h("p", { class: "muted" }, `The file is ${(size / 1e6).toFixed(1)} MB compressed and may be large to show.`),
      h("button", { type: "button", class: "primary", onclick: load }, "Read the file")));
  }
  return [
    h("p", { class: "muted small" }, h("span", { class: "mono" }, s.source_path), " ",
      h("button", { type: "button", class: "link", onclick: () => copyText(s.source_path, "the file path") }, "Copy path"), " · ",
      h("a", { href: fileUrl(e), download: "" }, "Download"), " · ",
      h("button", { type: "button", class: "link", onclick: () => openFileWindow(e.pdbid) }, "Open in a window")),
    box,
  ];
}

// ---- File window ---------------------------------------------------------------

// The whole file in a window of its own, to read beside the entry page: every
// line from the first to the last, with line numbers, a list of the
// categories to jump to, and a find box. Only the lines in view are drawn, so
// files of a million lines scroll as smoothly as small ones. Browsers cap an
// element's height near 33 million pixels, so a longer file maps its scroll
// position onto its lines in proportion instead of a line per 20 pixels.
const fileLineHeight = 20;
const fileMaxHeight = 15e6;

async function renderFileWindow(id, params) {
  show(h("p", { class: "muted file-window-note" }, "Reading " + id.toUpperCase() + "…"));
  let e;
  let file;
  try {
    e = await loadEntry(id);
    if (!e.source || !e.source.source_path) throw new Error("the file this entry was loaded from is not recorded");
    file = await loadFile(e);
  } catch (error) {
    return show(h("p", { class: "error file-window-note" }, `The file could not be read: ${error.message || error}`));
  }
  const { lines, blocks } = file;
  const loaded = new Set((e.categories || []).map((x) => x.name));
  const title = ((e.entry || {}).struct || {}).title || "";
  const digits = String(lines.length).length;

  const scroller = h("div", { class: "file-scroll", tabindex: "0" });
  const sizer = h("div", { class: "file-sizer" });
  const view = h("div", { class: "file-lines" });
  sizer.append(view);
  scroller.append(sizer);
  const list = h("ul", { class: "file-list" });
  const filter = h("input", { type: "search", placeholder: "Filter categories", "aria-label": "Filter categories" });
  const findInput = h("input", { type: "search", placeholder: "Find in the file", "aria-label": "Find in the file" });
  const findCount = h("span", { class: "muted small nowrap" });
  const tableLink = h("span", {});
  let current = null;
  let hits = [];
  let hitQuery = "";
  let hit = -1;

  const blockAt = (line) => {
    let low = 0;
    let high = blocks.length - 1;
    while (low < high) {
      const mid = (low + high + 1) >> 1;
      if (blocks[mid].start <= line) low = mid; else high = mid - 1;
    }
    return blocks[low];
  };
  const lineNode = (index) => {
    const node = h("div", { class: index === hits[hit] ? "ln hit" : "ln" },
      h("span", { class: "no" }, String(index + 1).padStart(digits)), ...cifText([lines[index]]).flat());
    return node;
  };
  // The line at the top of the view, with its fraction: the scroll position
  // in proportion to how far it can go. Unscaled, a line per 20 pixels.
  const lastTop = () => Math.max(0, lines.length - scroller.clientHeight / fileLineHeight);
  const height = Math.min(lines.length * fileLineHeight, fileMaxHeight);
  sizer.style.height = `${height}px`;
  const scrollRange = () => Math.max(1, height - scroller.clientHeight);
  const topLine = () => (scroller.scrollTop / scrollRange()) * lastTop();
  let frame = 0;
  const draw = () => {
    frame = 0;
    const top = topLine();
    const first = Math.max(0, Math.floor(top) - 40);
    const last = Math.min(lines.length, Math.ceil(top + scroller.clientHeight / fileLineHeight) + 40);
    view.style.top = `${scroller.scrollTop - (top - first) * fileLineHeight}px`;
    const nodes = [];
    for (let i = first; i < last; i++) nodes.push(lineNode(i));
    view.replaceChildren(...nodes);
    drawCurrent(blockAt(Math.floor(top) + 1));
  };
  const drawCurrent = (block) => {
    if (block !== current) {
      current = block;
      drawList(true);
      const name = current.name.toLowerCase();
      tableLink.replaceChildren(loaded.has(name) ? h("button", {
        type: "button", class: "link", title: "Show this category as a table in the main window",
        onclick: () => showInMain(`#/entry/${encodeURIComponent(e.pdbid)}/category/${name}`),
      }, `${current.name} as a table`) : "");
      const url = new URL(location.href);
      url.hash = `#/file/${encodeURIComponent(e.pdbid)}?c=${encodeURIComponent(name)}`;
      history.replaceState(null, "", url);
    }
  };
  scroller.addEventListener("scroll", () => { if (!frame) frame = requestAnimationFrame(draw); });
  new ResizeObserver(() => { if (!frame) frame = requestAnimationFrame(draw); }).observe(scroller);

  const goToLine = (index, where = 0) => {
    const top = Math.min(lastTop(), Math.max(0, index - where * scroller.clientHeight / fileLineHeight));
    // Rounded up, so that a scaled position never shows the line above.
    scroller.scrollTop = lastTop() ? Math.ceil((top / lastTop()) * scrollRange()) : 0;
    draw();
  };
  const goToCategory = (name) => {
    const block = blocks.find((b) => b.name.toLowerCase() === String(name).toLowerCase());
    if (block) goToLine(block.start);
  };
  function drawList(follow) {
    const f = filter.value.toLowerCase();
    list.replaceChildren(...blocks.filter((b) => b.name.toLowerCase().includes(f)).map((b) => {
      const button = h("button", {
        type: "button", class: b === current ? "on" : null,
        onclick: () => goToLine(b.start),
      }, h("span", { class: "mono" }, b.name), h("span", { class: "muted" }, b.loop ? b.rows.toLocaleString() : ""));
      return h("li", {}, button);
    }));
    if (follow) {
      const on = list.querySelector("button.on");
      if (on) on.scrollIntoView({ block: "nearest" });
    }
  }
  filter.addEventListener("input", () => drawList(false));

  // Enter finds the next line with the text, Shift+Enter the one before.
  findInput.addEventListener("keydown", (event) => {
    if (event.key !== "Enter") return;
    event.preventDefault();
    const query = findInput.value.trim().toLowerCase();
    if (!query) { hits = []; hit = -1; findCount.textContent = ""; draw(); return; }
    if (query !== hitQuery) {
      hitQuery = query;
      hits = [];
      for (let i = 0; i < lines.length; i++) if (lines[i].toLowerCase().includes(query)) hits.push(i);
      const here = Math.floor(topLine());
      hit = hits.findIndex((i) => i >= here) - 1;
      if (hit < -1) hit = -1;
    }
    if (!hits.length) { findCount.textContent = "no match"; draw(); return; }
    hit = (hit + (event.shiftKey ? -1 : 1) + hits.length) % hits.length;
    findCount.textContent = `${(hit + 1).toLocaleString()} of ${hits.length.toLocaleString()}`;
    goToLine(hits[hit], 1 / 3);
  });

  show(h("div", { class: "file-window" },
    h("header", { class: "file-window-head" },
      h("button", {
        type: "button", class: "link mono strong", title: "Show the entry in the main window",
        onclick: () => showInMain(`#/entry/${encodeURIComponent(e.pdbid)}`),
      }, e.pdbid.toUpperCase()),
      h("span", { class: "file-window-title", title }, title),
      h("span", { class: "muted small nowrap" }, `${lines.length.toLocaleString()} lines · ${blocks.length.toLocaleString()} categories`),
      h("span", { class: "spacer" }),
      tableLink,
      findInput, findCount,
      iconButton("copy", "Copy the file path", () => copyText(e.source.source_path, "the file path")),
      h("a", { class: "icon-button", href: fileUrl(e), download: "", title: "Download the file", "aria-label": "Download the file" }, icon("download"))),
    h("div", { class: "file-window-body" },
      h("div", { class: "file-side" }, filter, list),
      scroller)));
  document.title = `${e.pdbid.toUpperCase()} mmCIF · zmine`;
  draw();
  if (params.get("c")) goToCategory(params.get("c"));
  if (fileChannel) {
    fileChannel.onmessage = (message) => {
      const data = message.data || {};
      if (String(data.pdbid).toLowerCase() === e.pdbid.toLowerCase() && data.category) goToCategory(data.category);
    };
  }
  scroller.focus();
}

// Show `hash` in the window that opened this one, or here when there is none.
function showInMain(hash) {
  const main = window.opener && !window.opener.closed ? window.opener : null;
  if (!main) { location.hash = hash; return; }
  main.location.hash = hash;
  main.focus();
}

function drawFile(box, e, blocks) {
  const filter = h("input", { type: "search", placeholder: "Filter categories", "aria-label": "Filter categories" });
  const list = h("ul", { class: "file-list" });
  const text = h("pre", { class: "cif" });
  const head = h("div", { class: "file-head" });
  let current = blocks.find((b) => b.name === "struct") || blocks[1] || blocks[0];
  let shown = fileLinesShown;
  const loaded = new Set((e.categories || []).map((x) => x.name));
  const drawText = () => {
    const lines = current.lines;
    head.replaceChildren(...[
      h("strong", { class: "mono" }, current.name),
      h("span", { class: "muted small" }, ` ${current.loop ? `${current.rows.toLocaleString()} rows` : "one row"} · ${current.items} items · ${lines.length.toLocaleString()} lines`),
      h("span", { class: "spacer" }),
      loaded.has(current.name.toLowerCase())
        ? h("a", { class: "small", href: `#/entry/${encodeURIComponent(e.pdbid)}/category/${current.name.toLowerCase()}` }, "As a table")
        : null,
      h("button", { type: "button", class: "link", onclick: () => copyText(current.lines.join("\n"), current.name) }, "Copy"),
    ].filter(Boolean));
    text.replaceChildren(...cifText(lines.slice(0, shown)).flat());
    if (lines.length > shown) {
      text.append(h("button", { type: "button", class: "more", onclick: () => { shown += fileLinesShown; drawText(); } },
        `Show ${Math.min(fileLinesShown, lines.length - shown).toLocaleString()} more lines of ${(lines.length - shown).toLocaleString()}`));
    }
  };
  const drawList = () => {
    const f = filter.value.toLowerCase();
    list.replaceChildren(...blocks.filter((b) => b.name.toLowerCase().includes(f)).map((b) => h("li", {},
      h("button", {
        type: "button", class: b === current ? "on" : null,
        onclick: () => { current = b; shown = fileLinesShown; drawList(); drawText(); },
      }, h("span", { class: "mono" }, b.name), h("span", { class: "muted" }, b.loop ? b.rows.toLocaleString() : "")))));
  };
  filter.addEventListener("input", drawList);
  drawList();
  drawText();
  box.replaceChildren(h("div", { class: "file-layout" },
    h("div", { class: "file-side" }, filter, list),
    h("div", { class: "file-main" }, head, text)));
}

function polymerDetails(t) {
  const parts = [];
  if (t.genes.length) parts.push(h("div", {}, h("span", { class: "muted" }, "Gene: "), t.genes.join(", ")));
  if (t.uniprot.length) {
    parts.push(h("div", {}, h("span", { class: "muted" }, "UniProt: "),
      joined(t.uniprot.map((a) => external(`https://www.uniprot.org/uniprotkb/${encodeURIComponent(a)}/entry`, a)))));
  }
  for (const r of t.refs) parts.push(h("div", {}, h("span", { class: "muted" }, `${r.db_name}: `), r.accession || r.db_code));
  if (present(t.mutation)) parts.push(h("div", {}, h("span", { class: "muted" }, "Mutation: "), t.mutation));
  if (present(t.ec)) parts.push(h("div", {}, h("span", { class: "muted" }, "EC: "), t.ec));
  if (present(t.fragment)) parts.push(h("div", {}, h("span", { class: "muted" }, "Fragment: "), t.fragment));
  return parts.length ? h("div", { class: "small" }, parts) : null;
}

function oligosaccharides(c) {
  const branched = c.entities.filter((t) => t.type === "branched");
  if (!branched.length) return null;
  return section("Oligosaccharides",
    grid(branched, [
      ["Entity", (t) => t.id],
      ["Molecule", (t) => h("div", {}, h("div", { class: "molecule" }, t.description || "—"),
        t.descriptors && t.descriptors.length ? h("details", {}, h("summary", {}, "Descriptors"),
          t.descriptors.map((d) => h("div", { class: "small" }, h("span", { class: "muted" }, `${d.type}: `), h("span", { class: "mono" }, d.descriptor)))) : null)],
      ["Chains", chainList],
      ["Type", (t) => t.branch && t.branch.type],
    ]));
}

function compoundCell(id) {
  if (!present(id)) return null;
  return info.chem_schema ? h("a", { class: "mono", href: "#/compound/" + encodeURIComponent(id) }, id) : h("span", { class: "mono" }, id);
}

// A component's drawing; nothing when the chem schema has no structure for it.
function compoundImage(id) {
  if (!info.chem_schema) return null;
  const img = h("img", { class: "structure", src: structureUrl(id), alt: id, loading: "lazy" });
  const box = h("div", { class: "ligand-image" }, img);
  img.addEventListener("error", () => box.replaceChildren());
  return box;
}

function ligands(c) {
  const list = c.entities.filter((t) => t.type === "non-polymer" && !waterIds.has(t.comp_id));
  if (!list.length) return null;
  const imageColumn = info.chem_schema ? [["", (t) => compoundImage(t.comp_id)]] : [];
  return section("Small Molecules",
    h("h3", {}, `Ligands (${list.length} unique)`),
    grid(list, [
      ...imageColumn,
      ["ID", (t) => h("div", {}, compoundCell(t.comp_id),
        h("div", {}, h("a", { href: "#/", class: "small", onclick: (ev) => { ev.preventDefault(); findEntriesWith("pdbx_entity_nonpoly.comp_id", t.comp_id); } }, "Entries")))],
      ["Chains", chainList],
      ["Name / Formula / Weight", (t) => {
        const comp = c.components.get(t.comp_id) || {};
        return h("div", {},
          h("div", { class: "molecule" }, comp.name || t.comp_name || t.description || "—"),
          present(comp.formula) ? h("div", { class: "mono small" }, comp.formula) : null,
          present(comp.formula_weight) ? h("div", { class: "small muted" }, `${num(comp.formula_weight, 2)} g/mol`) : null);
      }],
    ]));
}

function modifiedResidues(e, c) {
  const list = (e.molecules && e.molecules.modified_residues) || [];
  if (!list.length) return null;
  return section("Modified Residues",
    grid(list, [
      ["ID", (r) => compoundCell(r.comp_id)],
      ["Chains", (r) => h("span", { class: "mono" }, (r.chains || []).join(", "))],
      ["Type", (r) => (c.components.get(r.comp_id) || {}).type],
      ["Formula", (r) => { const f = (c.components.get(r.comp_id) || {}).formula; return present(f) ? h("span", { class: "mono" }, f) : null; }],
      ["Parent", (r) => compoundCell(r.parent)],
    ]));
}

function prds(e, c) {
  const list = (e.molecules && e.molecules.prds) || [];
  if (!list.length) return null;
  const instances = (e.molecules && e.molecules.prd_instances) || [];
  return section("Biologically Interesting Molecules (BIRD)",
    grid(list, [
      ["ID", (p) => compoundCell(p.prd_id)],
      ["Chains", (p) => h("span", { class: "mono" }, unique(instances.filter((i) => i.prd_id === p.prd_id).map((i) => c.asymToAuth.get(i.asym_id) || i.asym_id)).join(", "))],
      ["Name", (p) => p.name],
      ["Class", (p) => p.class],
      ["Type", (p) => p.type],
    ]));
}

function assemblies(e, c) {
  const summaries = e.assembly_summary || [];
  const declared = new Map(((e.molecules && e.molecules.assemblies) || []).map((a) => [a.id, a]));
  if (!summaries.length && !declared.size) return null;
  const byId = new Map(c.entities.map((t) => [t.id, t]));
  const evidence = (e.molecules && e.molecules.assembly_evidence) || [];
  const ids = unique([...summaries.map((s) => s.assembly_id), ...declared.keys()]);
  return section("Biological Assemblies",
    h("div", { class: "cards assemblies" }, ids.map((id) => {
      const s = summaries.find((x) => x.assembly_id === id) || {};
      const a = declared.get(id) || {};
      return h("div", { class: "panel" },
        h("h3", {}, `Assembly ${id}`),
        facts([
          ["Oligomeric State", a.oligomeric_details || (present(s.oligomeric_count) ? `${s.oligomeric_count}-meric` : null)],
          ["Stoichiometry", stoichiometry(s, byId)],
          ["Defined By", assemblyMethods[a.details] || a.details],
          ["Method", a.method],
          ["Evidence", unique(evidence.filter((x) => x.assembly_id === id).map((x) => x.evidence)).join(", ")],
          ["Polymer Chains", count(s.polymer_chain_count)],
          ["Atoms", count(s.atom_count)],
        ], true));
    })));
}

function relatedEntries(e) {
  const list = (e.entry && e.entry.related) || [];
  if (!list.length) return null;
  const link = (r) => {
    const db = String(r.db_name || "").toUpperCase();
    const id = String(r.db_id || "");
    if (db === "PDB") return h("a", { class: "mono", href: "#/entry/" + encodeURIComponent(id.toLowerCase()) }, id.toUpperCase());
    if (db === "EMDB") return external(`https://www.ebi.ac.uk/emdb/${id.startsWith("EMD-") ? id : "EMD-" + id}`, id);
    if (db === "BMRB") return external(`https://bmrb.io/data_library/summary/index.php?bmrbId=${encodeURIComponent(id)}`, id);
    return id;
  };
  return section("Related Entries",
    grid(list, [
      ["Database", (r) => r.db_name],
      ["ID", link],
      ["Relation", (r) => r.content_type],
      ["Details", (r) => r.details],
    ]));
}

function summaryTab(e, c) {
  return [
    section("3D View", viewerBox(e)),
    literature(e),
    macromolecules(e, c),
    oligosaccharides(c),
    ligands(c),
    modifiedResidues(e, c),
    prds(e, c),
    assemblies(e, c),
    relatedEntries(e),
  ];
}

// ---- Experiment tab --------------------------------------------------------

function experimentTab(e) {
  const x = e.experiment || {};
  const v = e.validation || {};
  const blocks = [];
  for (const r of x.refine || []) {
    blocks.push(section(`Refinement (${term(r.method) || "unknown method"})`, facts([
      ["Resolution", present(r.resolution_high) ? `${num(r.resolution_high, 2)}${present(r.resolution_low) ? " – " + num(r.resolution_low, 2) : ""} Å` : null],
      ["R-Value Free", num(r.r_free, 3)],
      ["R-Value Work", num(r.r_work, 3)],
      ["R-Value Observed", num(r.r_observed, 3)],
      ["Reflections", count(r.reflections)],
      ["Free Set", present(r.percent_free) ? `${num(r.percent_free, 1)}%` : null],
      ["Mean B", num(r.b_mean, 1)],
      ["Structure Solution", r.phasing],
    ], true)));
  }
  // EM and NMR entries carry a placeholder cell (1 Å, P 1).
  const crystal = (x.methods || []).some((m) => /DIFFRACTION|CRYSTALLOGRAPHY/i.test(m));
  const cell = x.cell;
  if (crystal && (present(x.space_group) || cell)) {
    blocks.push(section("Crystal", facts([
      ["Space Group", x.space_group],
      ["Unit Cell a, b, c", cell && present(cell.a) ? `${num(cell.a, 2)}, ${num(cell.b, 2)}, ${num(cell.c, 2)} Å` : null],
      ["Unit Cell α, β, γ", cell && present(cell.alpha) ? `${num(cell.alpha, 2)}°, ${num(cell.beta, 2)}°, ${num(cell.gamma, 2)}°` : null],
      ["Z", cell && cell.z],
    ], true)));
  }
  if ((x.crystal_growth || []).length) {
    blocks.push(section("Crystallization", grid(x.crystal_growth, [
      ["Method", (g) => term(g.method)], ["pH", (g) => num(g.ph, 1), true], ["Temperature (K)", (g) => num(g.temperature, 0), true], ["Details", (g) => g.details],
    ])));
  }
  if ((x.sources || []).length || (x.detectors || []).length) {
    const detectors = x.detectors || [];
    const temperatures = new Map((x.diffraction || []).map((d) => [d.id, d.temperature]));
    blocks.push(section("Data Collection", grid(x.sources || [], [
      ["Source", (s) => [term(s.source), s.type].filter(present).join(" · ")],
      ["Site / Beamline", (s) => [s.site, s.beamline].filter(present).join(" ")],
      ["Wavelength (Å)", (s) => s.wavelengths],
      ["Detector", (s) => { const d = detectors.find((y) => y.diffrn_id === s.diffrn_id); return d ? [d.type, d.detector].filter(present).join(" · ") : null; }],
      ["Date", (s) => { const d = detectors.find((y) => y.diffrn_id === s.diffrn_id); return d && d.date; }],
      ["Temperature (K)", (s) => num(temperatures.get(s.diffrn_id), 0), true],
    ])));
  }
  if ((x.reflns || []).length) {
    blocks.push(section("Data Processing", grid(x.reflns, [
      ["Resolution (Å)", (r) => present(r.resolution_high) ? `${num(r.resolution_high, 2)} – ${num(r.resolution_low, 2)}` : null],
      ["Completeness (%)", (r) => num(r.completeness, 1), true],
      ["Redundancy", (r) => num(r.redundancy, 1), true],
      ["I/σ(I)", (r) => num(r.i_over_sigma, 1), true],
      ["Rmerge", (r) => num(r.r_merge, 3), true],
      ["CC½", (r) => num(r.cc_half, 3), true],
      ["Reflections", (r) => count(r.reflections), true],
      ["Wilson B", (r) => num(r.wilson_b, 1), true],
    ])));
  }
  if (x.em_experiment || (x.em_reconstruction || []).length) {
    const ex = x.em_experiment || {};
    blocks.push(section("Electron Microscopy",
      facts([
        ["Aggregation State", term(ex.aggregation_state)],
        ["Reconstruction Method", term(ex.reconstruction_method)],
        ["Specimen Type", term(ex.specimen_type)],
      ], true),
      (x.em_reconstruction || []).length ? h("h3", {}, "Reconstruction") : null,
      grid(x.em_reconstruction || [], [
        ["Resolution (Å)", (r) => num(r.resolution, 2), true],
        ["Resolution Method", (r) => term(r.resolution_method)],
        ["Particles", (r) => count(r.particles), true],
        ["Symmetry", (r) => term(r.symmetry)],
        ["Algorithm", (r) => r.algorithm],
      ]),
      (x.em_imaging || []).length ? h("h3", {}, "Imaging") : null,
      grid(x.em_imaging || [], [
        ["Microscope", (r) => r.microscope],
        ["Voltage (kV)", (r) => r.voltage, true],
        ["Source", (r) => term(r.source)],
        ["Mode", (r) => [term(r.illumination), term(r.mode)].filter(present).join(" · ")],
        ["Defocus (nm)", (r) => present(r.defocus_min) ? `${r.defocus_min} – ${r.defocus_max}` : null],
      ]),
      (x.em_recording || []).length ? h("h3", {}, "Image Recording") : null,
      grid(x.em_recording || [], [["Detector", (r) => r.detector], ["Dose (e⁻/Å²)", (r) => num(r.dose, 1), true]]),
      (x.em_vitrification || []).length ? h("h3", {}, "Vitrification") : null,
      grid(x.em_vitrification || [], [["Instrument", (r) => r.instrument], ["Cryogen", (r) => term(r.cryogen)], ["Humidity (%)", (r) => r.humidity, true], ["Temperature (K)", (r) => r.temperature, true]])));
  }
  if (x.nmr_ensemble || (x.nmr_experiments || []).length) {
    blocks.push(section("NMR",
      facts([
        ["Conformers Calculated", x.nmr_ensemble && x.nmr_ensemble.calculated],
        ["Conformers Submitted", x.nmr_ensemble && x.nmr_ensemble.submitted],
        ["Selection Criteria", x.nmr_ensemble && x.nmr_ensemble.criteria],
        ["Representative Model", x.nmr_representative && x.nmr_representative.model],
        ["Refinement", (x.nmr_refinement || []).map((r) => r.method).filter(present).join(", ")],
      ], true),
      (x.nmr_experiments || []).length ? h("h3", {}, "Experiments") : null,
      grid(x.nmr_experiments || [], [["Experiment", (r) => r.type], ["Sample State", (r) => term(r.sample_state)]]),
      (x.nmr_spectrometers || []).length ? h("h3", {}, "Spectrometers") : null,
      grid(x.nmr_spectrometers || [], [["Manufacturer", (r) => r.manufacturer], ["Model", (r) => r.model], ["Field (MHz)", (r) => r.field_strength, true]])));
  }
  const software = [...(x.software || []), ...(x.em_software || []).map((s) => ({ name: s.name, version: s.version, classification: s.category }))]
    .filter((s) => present(s.name));
  if (software.length) {
    blocks.push(section("Software", grid(software, [["Name", (s) => s.name], ["Version", (s) => s.version], ["Purpose", (s) => term(s.classification)]])));
  }
  if ((x.initial_models || []).length) {
    blocks.push(section("Starting Model", grid(x.initial_models, [
      ["Type", (m) => m.type], ["Source", (m) => m.source],
      ["Accession", (m) => lower(m.source) === "pdb" && present(m.accession) ? entryLink(m.accession.toLowerCase()) : m.accession],
      ["Details", (m) => m.details],
    ])));
  }
  if (v.percentiles && v.percentiles.length) {
    blocks.push(section("Validation Report", facts([
      ["Clashscore", v.geometry && num(v.geometry.clashscore, 1)],
      ["Ramachandran Outliers", v.geometry && present(v.geometry.ramachandran_outliers) ? `${num(v.geometry.ramachandran_outliers, 2)}%` : null],
      ["Sidechain Outliers", v.geometry && present(v.geometry.rotamer_outliers) ? `${num(v.geometry.rotamer_outliers, 2)}%` : null],
      ["Bond Length RMSZ", v.geometry && num(v.geometry.bonds_rmsz, 2)],
      ["Bond Angle RMSZ", v.geometry && num(v.geometry.angles_rmsz, 2)],
      ["RSRZ Outliers", v.diffraction && present(v.diffraction.rsrz_outliers) ? `${num(v.diffraction.rsrz_outliers, 2)}%` : null],
      ["R / Rfree (DCC)", v.diffraction && present(v.diffraction.r) ? `${num(v.diffraction.r, 3)} / ${num(v.diffraction.r_free, 3)}` : null],
      ["Q-score", (v.em && num(v.em.q_score, 3)) || (v.diffraction && num(v.diffraction.q_score, 3))],
      ["Atom Inclusion (backbone)", v.em && num(v.em.atom_inclusion_backbone, 2)],
      ["FSC Resolution (0.143)", v.em && present(v.em.fsc_resolution) ? `${num(v.em.fsc_resolution, 2)} Å` : null],
      ["Chemical Shift Completeness", v.nmr && present(v.nmr.chemical_shift_completeness) ? `${num(v.nmr.chemical_shift_completeness, 1)}%` : null],
      ["Report Created", v.summary && v.summary.created],
      ["Report", external(validationReportUrl(e.pdbid), "Full validation report (PDF)")],
    ], true)));
  }
  if (!blocks.filter(Boolean).length) return [h("p", { class: "muted" }, "No experimental details were loaded for this entry.")];
  return blocks;
}

// ---- Versions tab ----------------------------------------------------------

function versionsTab(e) {
  const entry = e.entry || {};
  const revisions = entry.revisions || [];
  if (!revisions.length) return [h("p", { class: "muted" }, "No revision history was loaded for this entry.")];
  const groups = entry.revision_groups || [];
  const details = entry.revision_details || [];
  const changes = (r) => {
    const g = unique(groups.filter((x) => x.revision_ordinal === r.ordinal && x.data_content_type === r.data_content_type).map((x) => x.group));
    const d = details.filter((x) => x.revision_ordinal === r.ordinal && x.data_content_type === r.data_content_type);
    return h("div", {},
      d.map((x) => h("div", {}, [x.type, x.description].filter(present).join(": "))),
      g.length ? h("div", { class: "muted small" }, g.join(", ")) : null);
  };
  return [section("Revision History", grid([...revisions].reverse(), [
    ["Version", (r) => `${r.major}.${r.minor}`],
    ["Date", (r) => h("span", { class: "nowrap" }, r.date)],
    ["Content", (r) => r.data_content_type],
    ["Changes", changes],
  ]))];
}

// ---- All data tab ----------------------------------------------------------

function dataTab(e) {
  const a = e.atom_site || {};
  const s = e.source || {};
  return [
    h("p", { class: "muted" }, "This entry as loaded", help("zmine's summaries computed from the coordinates, and every mmCIF category with rows.")),
    section("Coordinates", h("div", { class: "grid" },
      stat("atom_site rows", count(a.row_count)),
      stat("Models", a.model_count),
      stat("Alternate locations", a.altloc_id_count),
      stat("Import warnings", e.warning_count))),
    section("Entities", table(e.entity_summary || [], [
      ["entity_id", "Entity"], ["type", "Type"], ["sequence_length", "Length", true],
      ["chain_count", "Chains", true], ["observed_chain_count", "Observed", true],
      ["microheterogeneous_position_count", "Microhet.", true],
    ])),
    section("Chains", table(e.chains || [], [
      ["label_asym_id", "Chain"], ["auth_asym_id", "Author"], ["entity_id", "Entity"],
      ["residue_count", "Residues", true], ["atom_count", "Atoms", true],
      ["unobserved_residue_count", "Unobserved", true], ["incomplete_residue_count", "Incomplete", true],
      ["altloc_atom_count", "Altloc atoms", true], ["b_iso_mean", "Mean B", true],
    ], (key, v) => key === "b_iso_mean" && v !== null ? Number(v).toFixed(1) : value(v))),
    section("Assemblies", table(e.assembly_summary || [], [
      ["assembly_id", "Assembly"], ["oligomeric_count", "Oligomeric", true],
      ["chain_count", "Chains", true], ["polymer_chain_count", "Polymer chains", true],
      ["atom_count", "Atoms", true], ["entities", "Entities × copies"],
    ], (key, v) => key === "entities" ? v.map((x) => `${x.entity_id}×${x.copy_count}`).join(", ") : value(v))),
    section("Elements", h("div", { class: "tags" }, (e.elements || []).map((x) => h("span", { class: "tag" }, `${x.type_symbol} ${x.atom_count}`)))),
    section("mmCIF Categories", h("div", { class: "tags" }, (e.categories || []).map((x) =>
      h("a", { class: "tag", href: `#/entry/${encodeURIComponent(e.pdbid)}/category/${x.name}` }, `${x.name} (${x.rows})`)))),
    section("Source File", h("p", { class: "mono muted" }, s.source_path || "unknown",
      s.loaded_at ? ` · loaded ${s.loaded_at} · run ${s.run_id}` : "")),
  ];
}

// ---- The page --------------------------------------------------------------

const entryTabs = [
  ["summary", "Structure Summary"],
  ["sequence", "Sequence"],
  ["experiment", "Experiment"],
  ["versions", "Versions"],
  ["file", "mmCIF File"],
  ["data", "All Data"],
];

const entryCache = { id: null, data: null };

async function loadEntry(id) {
  const key = id.toLowerCase();
  if (entryCache.id !== key) {
    entryCache.data = await api("/api/entries/" + encodeURIComponent(id));
    entryCache.id = key;
  }
  return entryCache.data;
}

async function renderEntry(id, tab) {
  const current = entryTabs.some(([t]) => t === tab) ? tab : "summary";
  if (entryCache.id !== id.toLowerCase()) show(h("p", { class: "muted" }, "Loading " + id.toUpperCase() + "…"));
  let e;
  try {
    e = await loadEntry(id);
  } catch (error) {
    return showError(error);
  }
  const c = combine(e);
  const body = current === "sequence" ? sequenceTab(e, c)
    : current === "file" ? fileTab(e)
    : current === "experiment" ? experimentTab(e)
    : current === "versions" ? versionsTab(e)
      : current === "data" ? dataTab(e)
        : summaryTab(e, c);
  show(
    entryHeader(e, c),
    h("nav", { class: "tabs" }, entryTabs.map(([t, label]) =>
      h("a", { href: `#/entry/${encodeURIComponent(e.pdbid)}${t === "summary" ? "" : "/" + t}`, class: t === current ? "active" : null }, label))),
    body);
  document.title = `${e.pdbid.toUpperCase()}: ${((e.entry || {}).struct || {}).title || ""} · zmine`;
}

// ---- Category page ---------------------------------------------------------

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
  // An open file window follows to the same category.
  if (fileChannel) fileChannel.postMessage({ pdbid: id, category: data.category });
  show(
    h("h1", {}, h("a", { href: `#/entry/${encodeURIComponent(id)}/data`, class: "mono" }, id.toUpperCase()), " ", h("span", { class: "mono" }, data.category)),
    h("div", { class: "pager" },
      `${data.rows.length.toLocaleString()} of ${data.total.toLocaleString()} rows`,
      h("a", {
        href: "#/sql",
        onclick: () => { pendingSql = `select *\nfrom "${data.category}"\nwhere pdbid = zmine_pdbid('${id.replace(/'/g, "''")}')`; },
      }, "Open in SQL console"),
      h("button", { type: "button", class: "link", onclick: () => openFileWindow(id, data.category) }, "In the file"),
      h("span", { class: "spacer" }),
      h("label", { class: "muted" },
        h("input", { type: "checkbox", onchange: (e) => { all = e.target.checked; draw(); } }),
        ` show the ${data.columns.length - filled.length} empty columns`)),
    box);
  document.title = `${id.toUpperCase()} ${data.category} · zmine`;
}
