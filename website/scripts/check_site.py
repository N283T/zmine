# /// script
# requires-python = ">=3.11"
# ///
"""Check the built site for broken links, missing pictures and missing anchors.

    uv run website/build.py
    uv run website/scripts/check_site.py

Reads every HTML page of website/dist and follows each href, src, srcset and
poster that stays on the site (relative, or under the /zmine/ base path of
the 404 page). A link to a page must find its index.html, a link with a
fragment its id on that page. Links to other sites are listed, not fetched.
Exits 1 if anything is missing.
"""

from __future__ import annotations

import re
import sys
from collections import Counter
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urldefrag, urljoin, urlparse

DIST = Path(__file__).resolve().parents[1] / "dist"
BASE = "/zmine/"
SITE = "http://site" + BASE


class Page(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.urls: list[str] = []
        self.ids: set[str] = set()

    def handle_starttag(self, tag, attrs):
        if tag == "zdepict-spin":
            # Its frames: src names them by angle with a run of #, one every
            # `step` degrees and every degree within `fine` of 0.
            given = dict(attrs)
            src = given.get("src") or ""
            step = int(given.get("step") or 5)
            fine = int(given.get("fine") or 0)
            run = re.search(r"#+", src)
            if run:
                self.urls += [
                    src[: run.start()] + str(d).zfill(len(run.group())) + src[run.end() :]
                    for d in range(360)
                    if d % step == 0 or min(d, 360 - d) <= fine
                ]
            attrs = [(n, v) for n, v in attrs if n != "src"]
        for name, value in attrs:
            if value is None:
                continue
            if name == "id":
                self.ids.add(value)
            elif name in ("href", "src", "poster"):
                self.urls.append(value)
            elif name == "srcset":
                self.urls += [part.strip().split()[0] for part in value.split(",")]


def target(url: str) -> Path:
    path = unquote(urlparse(url).path).removeprefix(BASE)
    file = DIST / path
    return file / "index.html" if path == "" or path.endswith("/") else file


def main() -> int:
    pages = {}
    for file in sorted(DIST.rglob("*.html")):
        # The demo's recording is answered by its service worker, not served
        # at the paths its pages link to.
        if file.is_relative_to(DIST / "demo" / "r"):
            continue
        parser = Page()
        parser.feed(file.read_text())
        pages[file] = parser

    problems: list[str] = []
    external: Counter[str] = Counter()
    checked = 0
    for file, page in pages.items():
        here = SITE + file.relative_to(DIST).as_posix()
        for url in page.urls:
            if re.match(r"^(mailto|data|javascript):", url):
                continue
            absolute = urljoin(here, url)
            if not absolute.startswith(SITE):
                external[urlparse(absolute).netloc] += 1
                continue
            checked += 1
            plain, frag = urldefrag(absolute)
            dest = target(plain)
            name = file.relative_to(DIST)
            if not dest.exists():
                problems.append(f"{name}: missing {url}")
            elif frag and dest.suffix == ".html":
                ids = pages[dest].ids if dest in pages else set()
                if unquote(frag) not in ids:
                    problems.append(f"{name}: no id '{frag}' for {url}")

    print(f"{len(pages)} pages, {checked} links and pictures on the site checked")
    print(
        "links to other sites: "
        + ", ".join(f"{h} ({n})" for h, n in external.most_common())
    )
    for problem in problems:
        print(problem, file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
