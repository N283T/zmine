// The demo's service worker: it answers the zmine GUI's requests from a
// recording of a real `zmine serve` (website/scripts/demo-record.py), keyed
// as the recorder keyed them.
const PREFIX = "/zmine/demo";
const BASE = self.registration.scope; // https://.../zmine/demo/
let index = null;

async function loadIndex() {
  if (!index) index = fetch(BASE + "index.json", { cache: "no-cache" }).then((r) => r.json());
  return index;
}

async function sha1(text) {
  const bytes = new Uint8Array(await crypto.subtle.digest("SHA-1", new TextEncoder().encode(text)));
  return [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function missing(target) {
  const message = "This demo is a recording of a few pages of zmine serve, and this one is not in it. Install zmine to search the whole archive.";
  return new Response(JSON.stringify({ error: { message, subject: target } }), {
    status: 404,
    headers: { "content-type": "application/json" },
  });
}

async function answer(request) {
  const url = new URL(request.url);
  const path = url.pathname.startsWith(PREFIX + "/") ? url.pathname.slice(PREFIX.length) : url.pathname;
  // The demo's own files are real files of the site.
  if (/^\/(index\.html|index\.json|sw\.js|demo\.js|demo\.css|r\/)/.test(path)) return fetch(request);
  const target = path + url.search;
  const hex = (buffer) => [...new Uint8Array(buffer)].map((b) => b.toString(16).padStart(2, "0")).join("");
  const keyOf = async (body) => {
    let key = `${request.method} ${target}`;
    if (body && body.length) key += " " + hex(await crypto.subtle.digest("SHA-1", new TextEncoder().encode(body)));
    return sha1(key);
  };
  const index = await loadIndex();
  const body = request.method === "POST" ? await request.clone().text() : "";
  let found = index[await keyOf(body)];
  // The GUI leaves the counts of the refinements out of a search when it
  // has them from the page before; the recording may have the search with
  // them, which answers as well.
  if (!found && body.includes('"facets":false')) {
    try {
      const parsed = JSON.parse(body);
      parsed.facets = true;
      found = index[await keyOf(JSON.stringify(parsed))];
    } catch { /* not JSON */ }
  }
  if (!found) return path.startsWith("/api/") || request.method !== "GET" ? missing(target) : fetch(request);
  const [name, status, type] = found;
  const data = await (await fetch(BASE + "r/" + name)).arrayBuffer();
  return new Response(data, { status, headers: { "content-type": type } });
}

self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", (event) => event.waitUntil(self.clients.claim()));
self.addEventListener("fetch", (event) => {
  const url = new URL(event.request.url);
  if (url.origin !== location.origin) return;
  event.respondWith(answer(event.request));
});
