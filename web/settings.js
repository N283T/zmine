// The viewer's settings, kept in this browser: display defaults.
// Loaded first; the other scripts read settings at call time.
"use strict";

const settingsKey = "zmine.settings";

const defaultSettings = {
  view: "cards",
  sort: "newest",
  pageSize: 25,
  textScale: 1,
};

function loadSettings() {
  try {
    const raw = localStorage.getItem(settingsKey);
    if (raw) return { ...defaultSettings, ...JSON.parse(raw) };
  } catch { /* defaults */ }
  return { ...defaultSettings };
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
          h("span", { class: "muted small" }, "The AUTO / DARK / LIGHT switch at the top right.")))));
  document.title = "Settings · zmine";
}
