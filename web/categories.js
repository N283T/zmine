// The mmCIF categories this database loaded, with what the PDBx/mmCIF
// dictionary says about them and their items: a list to browse or search by
// name or meaning, and a page per category with its items, from which an
// item can be searched on or added to the results table. Loaded before
// app.js, whose helpers it uses at call time.
"use strict";

let schemaTables = null;

async function loadSchemaTables() {
  if (!schemaTables) {
    const schema = await api("/api/schema");
    schemaTables = new Map(schema.tables.map((t) => [t.name, t]));
  }
  return schemaTables;
}

// The loaded categories, from the attribute listing: [name, items, keys].
function loadedCategories() {
  return catalogCategories.map(([name, items, keys]) => ({ name, items, keys: keys || [] }));
}

function bytes(n) {
  if (!present(n)) return null;
  const units = ["B", "KB", "MB", "GB", "TB"];
  let v = Number(n);
  let i = 0;
  while (v >= 1000 && i < units.length - 1) { v /= 1000; i += 1; }
  return `${v.toFixed(i === 0 ? 0 : 1)} ${units[i]}`;
}

// A category group by a readable name: "em_group" reads "EM".
function dictionaryGroupLabel(id) {
  return titleCase(id.replace(/_group$/, "").replace(/_/g, " "));
}

// The groups of a category worth showing; every category is in the
// inclusive group.
function shownGroups(groups) {
  return (groups || []).filter((g) => g !== "inclusive_group");
}

function groupTags(groups) {
  const shown = shownGroups(groups);
  if (!shown.length) return null;
  return h("div", { class: "tags" }, shown.map((g) => h("a", {
    class: "tag", href: "#/categories?group=" + encodeURIComponent(g),
    title: (dictionaryGroups[g] && dictionaryGroups[g].description) || g,
  }, dictionaryGroupLabel(g))));
}

// SQL that joins a child category to its parent on the dictionary link and
// on the entry.
function joinSql(child, parent, link) {
  const on = [`p.pdbid = c.pdbid`, ...link.columns.map((column, i) => `p.${quoteIdent(link.parent_columns[i])} = c.${quoteIdent(column)}`)];
  return `select c.*, p.*\nfrom ${quoteIdent(child)} c\njoin ${quoteIdent(parent)} p\n  on ${on.join("\n and ")}\nlimit 100`;
}

// A description that may run long: three lines, and the rest on request.
function longText(text) {
  if (!text) return h("p", { class: "muted" }, "The dictionary has no description.");
  const p = h("p", { class: "clamped" }, text);
  const more = h("button", { type: "button", class: "link small", hidden: true, onclick: () => {
    const open = p.classList.toggle("clamped");
    more.textContent = open ? "Show all" : "Show less";
  } }, "Show all");
  requestAnimationFrame(() => { more.hidden = p.scrollHeight <= p.clientHeight + 1; });
  return h("div", { class: "long-text" }, p, more);
}

function firstSentence(text) {
  const t = String(text || "");
  const end = t.search(/\.\s/);
  return end > 0 ? t.slice(0, end + 1) : t;
}

async function renderCategories(params) {
  const query = params.get("q") || "";
  const sort = params.get("sort") || "name";
  const group = params.get("group") || "";
  show(h("p", { class: "muted" }, "Loading the dictionary…"));
  let tables;
  try {
    [tables] = await Promise.all([loadSchemaTables(), loadDictionary()]);
  } catch (error) {
    return showError(error);
  }
  const categories = loadedCategories().map((c) => {
    const d = (dictionary && dictionary[c.name]) || { description: "", items: {} };
    const t = tables.get(c.name) || {};
    return {
      ...c, description: d.description, dict: d.items, groups: d.groups || [], rows: t.estimated_rows, bytes: t.bytes,
      links: (d.parents || []).length + (d.children || []).length,
    };
  });
  const go = (q, s, g = group) => {
    const p = new URLSearchParams();
    if (q) p.set("q", q);
    if (s && s !== "name") p.set("sort", s);
    if (g) p.set("group", g);
    const hash = "#/categories" + (p.toString() ? "?" + p : "");
    if (location.hash !== hash) location.hash = hash;
  };
  const input = h("input", {
    type: "search", class: "search-input", value: query,
    placeholder: "Find a category or item by name or meaning: resolution, crystal, ligand, author…",
    "aria-label": "Find a category or item",
  });
  let timer = null;
  input.addEventListener("input", () => { clearTimeout(timer); timer = setTimeout(() => go(input.value.trim(), sort), 250); });
  const terms = query.toLowerCase().split(/\s+/).filter(Boolean);
  const matches = (text) => terms.every((t) => text.includes(t));
  const inGroup = group ? categories.filter((c) => c.groups.includes(group)) : categories;
  const shownCategories = terms.length
    ? inGroup.filter((c) => matches(`${c.name.replace(/_/g, " ")} ${c.name} ${c.description}`.toLowerCase()))
    : inGroup;
  const groupCounts = new Map();
  for (const c of categories) for (const g of shownGroups(c.groups)) groupCounts.set(g, (groupCounts.get(g) || 0) + 1);
  const groupChoice = h("select", { "aria-label": "Group", onchange: (e) => go(query, sort, e.target.value) },
    h("option", { value: "" }, "All groups"),
    [...groupCounts].sort((a, b) => dictionaryGroupLabel(a[0]).localeCompare(dictionaryGroupLabel(b[0])))
      .map(([g, n]) => h("option", { value: g, selected: g === group, title: (dictionaryGroups[g] || {}).description || "" }, `${dictionaryGroupLabel(g)} (${n})`)));
  shownCategories.sort((a, b) => sort === "rows" ? (b.rows || 0) - (a.rows || 0)
    : sort === "size" ? (b.bytes || 0) - (a.bytes || 0) : a.name.localeCompare(b.name));
  const items = terms.length
    ? categories.flatMap((c) => c.items.map(([column, kind]) => ({ category: c.name, column, kind, d: c.dict[column] || {} })))
      .filter((it) => matches(`${it.category} ${it.column.replace(/_/g, " ")} ${it.column} ${attributeLabel(`${it.category}.${it.column}`)} ${it.d.description || ""}`.toLowerCase()))
    : [];
  const link = (name) => h("a", { class: "mono", href: "#/categories/" + encodeURIComponent(name) }, name);
  show(
    h("h1", {}, "mmCIF Categories"),
    h("p", { class: "sub" }, `${categories.length} categories loaded`,
      help("Each category is a table of the same name. Descriptions come from the PDBx/mmCIF dictionary; rows and sizes are PostgreSQL's estimates.")),
    h("form", { class: "search-box", onsubmit: (e) => { e.preventDefault(); go(input.value.trim(), sort); } },
      h("div", { class: "search-row" }, input)),
    items.length ? section(`Items (${items.length.toLocaleString()})`,
      grid(items.slice(0, 60), [
        ["Item", (it) => h("span", {}, link(it.category), h("span", { class: "mono" }, "." + it.column))],
        ["Kind", (it) => it.kind],
        ["Description", (it) => h("span", { class: "small" }, firstSentence(it.d.description))],
      ]),
      items.length > 60 ? h("p", { class: "muted small" }, `${items.length - 60} more; add a word to narrow.`) : null) : null,
    section(`Categories (${shownCategories.length})`,
      h("div", { class: "results-head" },
        h("label", { class: "muted small" }, "Group ", groupChoice),
        group && dictionaryGroups[group] ? h("span", { class: "muted small" }, dictionaryGroups[group].description) : null,
        h("span", { class: "spacer" }),
        h("label", { class: "muted small" }, "Sort by ",
          h("select", { onchange: (e) => go(query, e.target.value) },
            [["name", "Name"], ["rows", "Rows"], ["size", "Size"]].map(([v, l]) => h("option", { value: v, selected: v === sort }, l))))),
      grid(shownCategories, [
        ["Category", (c) => link(c.name)],
        ["Description", (c) => h("span", { class: "small" }, firstSentence(c.description))],
        ["Items", (c) => c.items.length, true],
        ["Links", (c) => c.links || "", true],
        ["Rows", (c) => count(c.rows), true],
        ["Size", (c) => bytes(c.bytes), true],
      ])));
  document.title = "Categories · zmine";
  if (query) { input.focus(); input.setSelectionRange(query.length, query.length); }
}

async function renderCategoryInfo(name) {
  show(h("p", { class: "muted" }, "Loading…"));
  let tables;
  try {
    [tables] = await Promise.all([loadSchemaTables(), loadDictionary()]);
  } catch (error) {
    return showError(error);
  }
  const c = loadedCategories().find((x) => x.name === name);
  if (!c) return showError(new Error(`The category ${name} is not loaded in this database.`));
  const d = (dictionary && dictionary[name]) || { description: "", items: {} };
  const t = tables.get(name) || {};
  const one = c.items.length && c.items[0][2];
  // An advanced search for entries that have the item, to refine from there.
  const searchItem = (column) => {
    location.hash = searchHash({ page: "advanced", advanced: { logic: "and", rows: [{ attribute: `${name}.${column}`, operator: "exists" }] } });
  };
  const addColumn = (column) => {
    location.hash = searchHash({ page: "search", view: "table", columns: [...defaultColumns, `${name}.${column}`] });
  };
  show(
    h("p", { class: "small" }, h("a", { href: "#/categories" }, "← All categories")),
    h("h1", { class: "mono" }, name),
    longText(d.description),
    groupTags(d.groups),
    h("div", { class: "content-stats" },
      stat("Items", c.items.length),
      stat("Rows (estimate)", count(t.estimated_rows)),
      stat("Size", bytes(t.bytes)),
      stat("Rows per entry", one ? "one at most" : "any number")),
    h("div", { class: "entry-links" },
      h("a", {
        href: "#/sql",
        onclick: () => { pendingSql = `select *\nfrom "${name}"\nlimit 100`; },
      }, "Open in the SQL console")),
    relatedCategories(name, c, d),
    section("Items",
      grid(c.items.map(([column, kind]) => ({ column, kind, d: d.items[column] || {} })), [
        ["Item", (it) => h("span", {},
          h("span", { class: "mono" }, it.column),
          c.keys.includes(it.column) ? h("span", { class: "tag key-tag", title: "Part of the category's key" }, "key") : null,
          attributeLabel(`${name}.${it.column}`) !== `${name}.${it.column}` ? h("div", { class: "muted small" }, attributeLabel(`${name}.${it.column}`)) : null)],
        ["Kind", (it) => h("span", { class: "small" }, it.kind, it.d.units ? h("div", { class: "muted" }, it.d.units) : null)],
        ["Description", (it) => h("div", { class: "small" },
          it.d.description || h("span", { class: "muted" }, "—"),
          it.d.values ? h("details", {}, h("summary", { class: "small" }, `${it.d.values.length} allowed values`),
            h("div", { class: "tags" }, it.d.values.map((v) => h("span", { class: "tag" }, v)))) : null)],
        ["", (it) => h("div", { class: "item-actions" },
          h("button", { type: "button", class: "link", onclick: () => searchItem(it.column) }, "Find entries"),
          h("button", { type: "button", class: "link", onclick: () => addColumn(it.column) }, "Show as column"))],
      ])));
  document.title = `${name} · zmine`;
}

// The categories this one points to and those that point to it, as the
// dictionary links them: parents on the left, children on the right, each
// with the columns that join them and a join to try in the SQL console.
function relatedCategories(name, c, d) {
  const parents = d.parents || [];
  const children = d.children || [];
  if (!parents.length && !children.length) return null;
  const loaded = new Set(loadedCategories().map((x) => x.name));
  const describeCategory = (other) => ((dictionary && dictionary[other]) || dictionaryOthers[other] || {}).description || "";
  const node = (other, link, side) => {
    const isLoaded = loaded.has(other);
    const pairs = link.columns.map((column, i) => side === "parent"
      ? `${column} → ${other}.${link.parent_columns[i]}`
      : `${other}.${column} → ${link.parent_columns[i]}`);
    return h("li", { class: `related-node ${isLoaded ? "" : "unloaded"}`.trim(), title: firstSentence(describeCategory(other)) },
      h("div", { class: "related-name" },
        isLoaded ? h("a", { class: "mono", href: "#/categories/" + encodeURIComponent(other) }, other) : h("span", { class: "mono" }, other),
        isLoaded ? null : h("span", { class: "tag muted-tag" }, "not loaded"),
        isLoaded && other !== name ? iconButton("code", "Join in the SQL console", () => {
          pendingSql = side === "parent" ? joinSql(name, other, link) : joinSql(other, name, link);
          location.hash = "#/sql";
        }, { class: "small-tool" }) : null),
      h("div", { class: "related-on mono small muted" }, pairs.length > 3 ? `${pairs.slice(0, 2).join(", ")}, + ${pairs.length - 2} more` : pairs.join(", ")));
  };
  // Loaded categories first, then by name; long lists fold.
  const column = (links, side, title, note) => {
    const sorted = [...links].sort((a, b) => (loaded.has(b.category) - loaded.has(a.category)) || a.category.localeCompare(b.category));
    const limit = 12;
    const list = h("ul", { class: "related-list" }, sorted.slice(0, limit).map((l) => node(l.category, l, side)));
    const more = sorted.length > limit ? h("button", {
      type: "button", class: "link small", onclick: (e) => {
        list.append(...sorted.slice(limit).map((l) => node(l.category, l, side)));
        e.target.remove();
      },
    }, `+ ${sorted.length - limit} more`) : null;
    return h("div", { class: `related-side ${side}` },
      h("h3", {}, title, h("span", { class: "muted" }, ` ${links.length}`)),
      h("p", { class: "muted small" }, note),
      links.length ? list : h("p", { class: "muted small" }, "None."), more);
  };
  return section("Related categories",
    h("p", { class: "muted small" }, "Links from the PDBx/mmCIF dictionary: a child category's columns hold the values of its parent's key. Rows of one entry join on them.",
      help("Every table also has the entry key pdbid, so a join matches on pdbid as well. The code button opens such a join in the SQL console.")),
    h("div", { class: "related" },
      column(parents, "parent", "Refers to", "Parents whose rows this category points to"),
      h("div", { class: "related-center" },
        h("div", { class: "related-self mono" }, name),
        c.keys.length ? h("div", { class: "muted small" }, "key: ", h("span", { class: "mono" }, c.keys.join(", "))) : null),
      column(children, "child", "Referred to by", "Children whose rows point to this category")));
}
