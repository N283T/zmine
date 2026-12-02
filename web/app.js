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
    h("p", { class: "sub" }, "Chemical components and BIRD molecules",
      help(`From the ${info.chem_schema} schema.` + (info.structure_search ? " Search by name or ID, or by structure as SMILES or SMARTS." : " Structure search needs the zchem extension in the database."))),
    form, resultsBox);
  if (compoundState.query.trim()) run();
  else {
    resultsBox.replaceChildren(h("div", { class: "empty-help" },
      h("p", { class: "muted" }, "Search by name or ID, or by structure written as SMILES or SMARTS. Try one:"),
      h("ul", {}, compoundModes.filter(([mode]) => mode === "text" || info.structure_search).map(([mode, label, example]) =>
        h("li", {}, h("button", { type: "button", class: "link", onclick: () => { compoundState.mode = mode; compoundState.query = example.split(",")[0].trim(); renderCompounds(); } },
          label), h("span", { class: "mono muted small" }, "  ", example))))));
  }
}

// The release status codes of the Chemical Component Dictionary.
const releaseStatus = { REL: "Released", OBS: "Obsolete", HOLD: "On hold", HPUB: "On hold until publication", REF_ONLY: "Reference only", WAIT: "Waiting" };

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
  const entryAttribute = c.source === "prd" ? "pdbx_molecule.prd_id" : "chem_comp.id";
  const smiles = c.canonical_smiles || (data.smiles.find((x) => x.canonical_smiles) || {}).canonical_smiles;
  show(
    h("header", { class: "entry-head compound-page" },
      h("div", {},
        h("div", { class: "entry-id" }, h("span", { class: "mono" }, c.compound_id), h("span", { class: "tag" }, c.source.toUpperCase())),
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
        h("div", { class: "entry-actions" },
          data.entries_known && data.entry_count
            ? h("button", { type: "button", class: "tool-button", onclick: () => findEntriesWith(entryAttribute, c.compound_id) },
              icon("search", 16), `${data.entry_count.toLocaleString()} ${data.entry_count === 1 ? "entry" : "entries"}`)
            : null,
          smiles ? h("button", { type: "button", class: "tool-button", onclick: () => copyText(smiles, "the SMILES") }, icon("copy", 16), "SMILES") : null,
          h("span", { class: "spacer" }),
          c.source === "prd" ? null : h("span", { class: "elsewhere" },
            h("span", { class: "muted small" }, "Also at"),
            external(`https://www.rcsb.org/ligand/${encodeURIComponent(c.compound_id)}`, "RCSB PDB"),
            external(`https://www.ebi.ac.uk/pdbe-srv/pdbechem/chemicalCompound/show/${encodeURIComponent(c.compound_id)}`, "PDBe")))),
      h("aside", { class: "entry-side" },
        c.canonical_smiles ? h("div", { class: "panel compound-picture" }, structureImage(structureUrl(c.compound_id), c.compound_id, true)) : null)),
    section("SMILES",
      grid(data.smiles, [["Block", (r) => r.block_id], ["Canonical SMILES", (r) => present(r.canonical_smiles) ? h("span", { class: "mono" }, r.canonical_smiles) : null],
        ["Warnings", (r) => r.warnings], ["Error", (r) => r.error]])),
    data.descriptors.length ? section("Descriptors",
      grid(data.descriptors, [["Component", (r) => r.comp_id], ["Type", (r) => r.type], ["Program", (r) => r.program],
        ["Descriptor", (r) => h("span", { class: "mono descriptor" }, r.descriptor)]])) : null,
    section("Entries",
      data.entries_known
        ? [h("p", { class: "muted small" }, `${data.entry_count.toLocaleString()} ${data.entry_count === 1 ? "entry contains" : "entries contain"} ${c.compound_id}` +
            (data.entry_count > data.entries.length ? `; the first ${data.entries.length.toLocaleString()} are listed` : "")),
          h("div", { class: "tags" }, data.entries.map((pdbid) => h("a", { class: "tag mono", href: "#/entry/" + pdbid }, pdbid.toUpperCase())))]
        : h("p", { class: "muted" }, "The entry schema does not load chem_comp or pdbx_molecule.")),
  );
  document.title = `${c.compound_id} · zmine`;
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
        h("span", {}, "Mirror ", h("span", { class: "mono" }, job.root)),
        h("span", { class: "spacer" }),
        h("button", {
          class: "primary", disabled: running || data.database.lock_held,
          onclick: async () => {
            if (!confirm(`Sync the database with ${job.root}? New and changed entries are loaded and removed ones deleted.`)) return;
            try { await api("/api/sync", {}); } catch (error) { alert(error.message); }
            loadSync();
          },
        }, "Start sync"),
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
  disposeViewer();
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
  document.body.classList.toggle("bare", parts[0] === "file");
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
  if (parts[0] === "compound" && parts[1] && info.chem_schema) return renderCompound(parts[1]);
  if (parts[0] === "file" && parts[1]) return renderFileWindow(parts[1], new URLSearchParams(query));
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
