// The viewer's settings, kept in this browser: display defaults and the
// external viewers an entry can be opened in. A viewer is a command
// template that the page fills in and copies, since a browser cannot start
// a program: paste it into a terminal, or into the viewer's command line.
// Loaded first; the other scripts read settings at call time.
"use strict";

const settingsKey = "zmine.settings";

const viewerPresets = [
  { name: "PyMOL (terminal)", command: "pymol \"{path}\"" },
  { name: "PyMOL (command line)", command: "load {url}, {id}" },
  { name: "ChimeraX (terminal)", command: "chimerax \"{path}\"" },
  { name: "ChimeraX (command line)", command: "open {url} format mmcif" },
];

const defaultSettings = {
  view: "cards",
  sort: "newest",
  pageSize: 25,
  textScale: 1,
  viewers: viewerPresets.map((v) => ({ ...v })),
};

function loadSettings() {
  try {
    const raw = localStorage.getItem(settingsKey);
    if (raw) return { ...defaultSettings, ...JSON.parse(raw) };
  } catch { /* defaults */ }
  return { ...defaultSettings, viewers: defaultSettings.viewers.map((v) => ({ ...v })) };
}

function storeSettings(settings) {
  try {
    localStorage.setItem(settingsKey, JSON.stringify(settings));
    return true;
  } catch {
    return false;
  }
}

function setting(name) {
  return loadSettings()[name];
}

// Every text size of the stylesheet is in rem, so one root size scales them.
function applyTextScale(scale = setting("textScale")) {
  const value = Number(scale);
  document.documentElement.style.setProperty("--text-scale", String(value > 0 ? value : 1));
}
applyTextScale();

// A viewer's command for an entry. {path} is the file the entry was loaded
// from on the server, {url} the file over HTTP from this server, {id} and
// {ID} the PDB ID in lower and upper case.
function viewerCommand(template, entry) {
  const url = new URL(`/api/entries/${encodeURIComponent(entry.pdbid)}/file`, location.href).href;
  return template
    .replaceAll("{path}", (entry.source && entry.source.source_path) || "")
    .replaceAll("{url}", url)
    .replaceAll("{id}", entry.pdbid.toLowerCase())
    .replaceAll("{ID}", entry.pdbid.toUpperCase());
}

// The "Open in" menu of an entry page.
function openInMenu(entry) {
  const viewers = setting("viewers") || [];
  return h("details", { class: "menu open-in" },
    h("summary", { title: "Copy a command that opens this entry in another program" }, icon("open"), "Open in"),
    h("div", { class: "menu-panel wide" },
      viewers.length
        ? viewers.map((v) => {
          const command = viewerCommand(v.command, entry);
          return h("button", { type: "button", title: command, onclick: (e) => { copyText(command, `the ${v.name} command`); e.currentTarget.closest("details").open = false; } },
            h("span", {}, v.name), h("span", { class: "mono muted small menu-command" }, command));
        })
        : h("p", { class: "muted small" }, "No viewers are set."),
      h("p", { class: "muted small" }, "Copies the command; paste it into a terminal or the viewer. ", h("a", { href: "#/settings" }, "Set viewers"))));
}

function renderSettings() {
  const settings = loadSettings();
  const save = () => {
    applyTextScale(settings.textScale);
    if (storeSettings(settings)) { pageSize = settings.pageSize; toast("Saved"); } else toast("This browser did not keep it");
  };
  const select = (label, key, options, help) => h("label", { class: "setting" },
    h("span", { class: "setting-label" }, label),
    h("select", { onchange: (e) => { settings[key] = typeof settings[key] === "number" ? Number(e.target.value) : e.target.value; save(); } },
      options.map(([v, l]) => h("option", { value: v, selected: String(settings[key]) === String(v) }, l))),
    help ? h("span", { class: "muted small" }, help) : null);
  const viewersBox = h("div", {});
  const sample = { pdbid: "4hhb", source: { source_path: "/path/to/4hhb.cif.gz" } };
  const drawViewers = () => {
    viewersBox.replaceChildren(
      grid(settings.viewers.map((v, i) => ({ ...v, i })), [
        ["Name", (v) => h("input", { value: v.name, "aria-label": "Viewer name", onchange: (e) => { settings.viewers[v.i].name = e.target.value; save(); drawViewers(); } })],
        ["Command", (v) => h("div", {},
          h("input", { class: "mono command-input", value: v.command, "aria-label": "Command template", onchange: (e) => { settings.viewers[v.i].command = e.target.value; save(); drawViewers(); } }),
          h("div", { class: "muted small mono" }, viewerCommand(v.command, sample)))],
        ["", (v) => h("button", { type: "button", class: "link", onclick: () => { settings.viewers.splice(v.i, 1); save(); drawViewers(); } }, "Remove")],
      ]) || h("p", { class: "muted" }, "No viewers."),
      h("div", { class: "sql-bar" },
        h("button", { type: "button", onclick: () => { settings.viewers.push({ name: "New viewer", command: "viewer \"{path}\"" }); save(); drawViewers(); } }, "+ Viewer"),
        h("button", { type: "button", class: "link", onclick: () => { settings.viewers = viewerPresets.map((v) => ({ ...v })); save(); drawViewers(); } }, "Restore the presets")));
  };
  drawViewers();
  show(
    h("h1", {}, "Settings"),
    h("p", { class: "sub" }, "Kept in this browser", help("The Library page exports them with your saved searches.")),
    section("Display",
      h("div", { class: "settings" },
        select("Results as", "view", [["cards", "Cards"], ["table", "Table"]]),
        select("Sort results by", "sort", sortOptions.filter(([key]) => key !== "relevance").map(([key, label]) => [key, label])),
        select("Entries per page", "pageSize", [[10, "10"], [25, "25"], [50, "50"], [100, "100"]]),
        select("Text size", "textScale", [[0.9, "Small (90%)"], [1, "Normal"], [1.125, "Large (112%)"], [1.25, "Larger (125%)"], [1.4, "Largest (140%)"]],
          "Scales every text of the pages. The browser's zoom (Ctrl or ⌘ and +) enlarges everything instead."),
        h("label", { class: "setting" }, h("span", { class: "setting-label" }, "Theme"),
          h("span", { class: "muted small" }, "The AUTO / DARK / LIGHT switch at the top right.")))),
    section("External viewers",
      h("p", { class: "muted small" }, "Commands the entry page's Open in menu copies",
        help("Paste one into a terminal or the viewer. ",
          h("span", { class: "mono" }, "{path}"), " is the entry's file on the server (useful where the server's disks are shared), ",
          h("span", { class: "mono" }, "{url}"), " the file from this server over HTTP (PyMOL and ChimeraX open URLs), ",
          h("span", { class: "mono" }, "{id}"), " and ", h("span", { class: "mono" }, "{ID}"), " the PDB ID.")),
      viewersBox));
  document.title = "Settings · zmine";
}
