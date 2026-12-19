# zmine website

The site at <https://n283t.github.io/zmine/> is built from this directory by a small Python script, as the zsasa and zdepict sites are. There is no Node toolchain.

| Path | Contents |
| --- | --- |
| `docs/*.md` | The documentation pages, in Markdown |
| `docs/img/` | Screenshots of the GUI the pages show (WebP) |
| `src/index.html`, `src/download.html`, `src/404.html` | Hand-written landing, download and error pages; `download.html` names the files of the latest release, so update it with each one |
| `src/assets/` | Stylesheet and script (`site.css`, `site.js`), taken from the zdepict site |
| `templates/` | Shared page chrome and the docs page template |
| `static/` | Files copied to the site root as they are; `static/img/` has the zmine logos of the ZBioKit brand (`zbiokit-projects/brand/logos/zmine`, commit 7204083), unchanged |
| `static/demo/` | The demo: its start page, service worker and bar; the recording itself is fetched (see Demo) |
| `scripts/check_site.py` | Checks the built site for broken links and missing pictures |
| `build.py` | The builder |

## Build and preview

```bash
uv run website/build.py
uv run website/scripts/check_site.py
```

The site lives under `/zmine/` on GitHub Pages and every link in it is relative; to preview it under the same path:

```bash
mkdir -p .cache/serve && ln -sfn ../../website/dist .cache/serve/zmine
python3 -m http.server 4321 --directory .cache/serve
# http://localhost:4321/zmine/
```

The build fails on broken links and missing heading anchors. The sidebar order is the `NAV` list at the top of `build.py`; a new page must be added there.

## Pages

The pages are written as if they were in the repository's `docs/`: `sync.md` links another page, `img/gui-search.webp` a picture, and a link to any other repository file (`DESIGN_DECISIONS.md`, `../scripts/make-dump.sh`) goes to GitHub. Keep them short: tables and lists, the facts a user needs. Design records, measurements and contracts stay in `docs/`.

## Screenshots

`docs/img/gui-*.webp` are screenshots of `zmine serve` over a full database, 1440 x 900, taken with headless Chrome and converted with `cwebp -q 80`:

```bash
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --hide-scrollbars \
  --window-size=1440,900 --virtual-time-budget=15000 --screenshot=search.png \
  "http://127.0.0.1:8080/#/search?q=kinase%20Homo%20sapiens"
cwebp -q 80 search.png -o website/docs/img/gui-search.webp
```

The others are `#/entry/4hhb`, `#/compound/HEM`, and `#/search?q=&view=stats`.

## Demo

`/demo/` is the GUI of `zmine serve` over the full database, recorded: a service worker (`static/demo/sw.js`) answers each request the GUI makes from what the real server answered. Searches, entries, compounds, statistics and SQL examples that were visited while recording work; anything else says it is not in the demo.

The recording (about 150 MB) is not in git. It is `zmine-demo.tar.gz` on the `demo-recording` prerelease, which `scripts/demo-fetch.sh` unpacks into `static/demo/` before a build, as the Pages workflow does.

To record it again, start the recorder in front of a running `zmine serve`, walk the GUI through it in a browser, then compact and upload:

```bash
website/scripts/demo-record.py --upstream http://127.0.0.1:8766 --listen 8791 --mirror-root /path/of/the/mirror
# visit http://127.0.0.1:8791/ ...
website/scripts/demo-record.py --compact
website/scripts/demo-pack.sh
```

The recorder rewrites root paths (`/api/`, `/vendor/`) to start at `/zmine/demo/`, writes the mirror's folder as `/data/pdb`, and adds `static/demo/demo.js`, the demo's bar, to the GUI's page. A service worker needs a real browser: the Claude app's own browser pane cannot run it.

## Deploying

`.github/workflows/pages.yml` builds and checks the site on pull requests that touch it, and on pushes to `main` also deploys it to GitHub Pages (Settings, Pages, Source: GitHub Actions).
