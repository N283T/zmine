// Added to the GUI's page in the demo: a bar that says what the demo is, with
// pages that are in it, and nothing of the operations a server's owner has.
(() => {
  sessionStorage.removeItem("zmine-demo-reloaded");
  const style = document.createElement("style");
  style.textContent = `
    .demo-bar { position: sticky; top: 0; z-index: 1000; display: flex; flex-wrap: wrap; gap: 6px 16px; align-items: center;
      padding: 8px 16px; background: #f7a41d; color: #0a0a0a; font: 600 13px/1.4 system-ui, sans-serif; }
    .demo-bar b { font-family: ui-monospace, Menlo, monospace; letter-spacing: .12em; }
    .demo-bar a { color: inherit; }
    .demo-bar nav { display: flex; flex-wrap: wrap; gap: 4px 12px; }
    .demo-bar .home { margin-left: auto; }
    [data-nav="ops"], a[href="#/ops"] { display: none !important; }`;
  document.head.append(style);
  const tries = [
    ["kinase Homo sapiens", "#/?q=kinase%20Homo%20sapiens"],
    ["4HHB", "#/entry/4hhb"],
    ["HEM", "#/compound/HEM"],
    ["Statistics", "#/?view=stats"],
    ["SQL", "#/sql"],
  ];
  const bar = document.createElement("div");
  bar.className = "demo-bar";
  bar.innerHTML = `<b>DEMO</b><span>A recording of <code>zmine serve</code> on the whole archive: these pages and the ones they link to work; other searches need your own copy.</span>`;
  const nav = document.createElement("nav");
  for (const [label, hash] of tries) {
    const a = document.createElement("a");
    a.href = hash;
    a.textContent = label;
    nav.append(a);
  }
  bar.append(nav);
  const home = document.createElement("a");
  home.className = "home";
  home.href = "/zmine/";
  home.textContent = "zmine website →";
  bar.append(home);
  document.body.prepend(bar);
})();
