# zmine website

The site at <https://n283t.github.io/zmine/> is built from this directory by a small Python script, as the zsasa and zdepict sites are. There is no Node toolchain.

| Path | Contents |
| --- | --- |
| `docs/*.md` | The documentation pages, in Markdown |
| `docs/img/` | Screenshots of the GUI the pages show (WebP) |
| `src/index.html`, `src/404.html` | Hand-written landing and error pages |
| `src/assets/` | Stylesheet and script (`site.css`, `site.js`), taken from the zdepict site |
| `templates/` | Shared page chrome and the docs page template |
| `static/` | Files copied to the site root as they are; `static/img/` has the zmine logos of the ZBioKit brand (`zbiokit-projects/brand/logos/zmine`, commit 7204083), unchanged |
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

## Deploying

`.github/workflows/pages.yml` builds and checks the site on pull requests that touch it, and on pushes to `main` also deploys it to GitHub Pages (Settings, Pages, Source: GitHub Actions).
