# /// script
# requires-python = ">=3.12"
# dependencies = ["markdown-it-py>=3.0", "pygments>=2.17"]
# ///
"""Static site builder for the zmine website.

Renders the hand-written landing page and the Markdown docs into ``website/dist``.

    uv run website/build.py

The docs are the pages in ``website/docs/``. Their links and pictures are
read as if the pages were in the repository's ``docs/``: ``resolve`` turns a
link to another page into its URL on the site, copies the pictures under
``website/docs/img/``, and sends a link to anything else in the repository
(``DESIGN_DECISIONS.md``, ``../scripts/make-dump.sh``) to GitHub.
"""

from __future__ import annotations

import html
import posixpath
import re
import shutil
import sys
from dataclasses import dataclass, field
from pathlib import Path
from urllib.parse import quote

from markdown_it import MarkdownIt
from markdown_it.token import Token
from pygments import highlight
from pygments.formatters import HtmlFormatter
from pygments.lexers import TextLexer, get_lexer_by_name
from pygments.util import ClassNotFound

WEB = Path(__file__).resolve().parent
REPO = WEB.parent
REPO_DOCS = REPO / "docs"
WEB_DOCS = WEB / "docs"
STATIC = WEB / "static"
SRC = WEB / "src"
TEMPLATES = WEB / "templates"
DIST = WEB / "dist"

SITE_URL = "https://n283t.github.io/zmine/"
BASE_PATH = "/zmine/"  # prefix the deployed site lives under (the 404 page uses it)
GITHUB = "https://github.com/N283T/zmine"

DOWNLOAD = "download/"  # where src/download.html goes

# Sidebar: (group label, [doc id, ...]). A doc id names website/docs/<id>.md;
# "index" is the docs landing page.
NAV: list[tuple[str, list[str]]] = [
    ("Start", ["index", "release"]),
    ("Guides", ["load", "sync", "dumps", "gui", "mcp"]),
    ("Data", ["categories", "chem", "sifts", "validation"]),
    ("Reference", ["cli", "http-api"]),
]
# Line icon of each sidebar group, from the ZBioKit sprite (img/zbiokit/icons.svg).
NAV_ICONS = {
    "Start": "book",
    "Guides": "terminal",
    "Data": "database",
    "Reference": "code",
}
# Pages with an entry of their own in the top navigation; every other page
# is under Docs.
TOP_NAV = ("docs", "cli", "gui", "mcp", "download")

LABELS = {
    "index": "Getting started",
    "release": "Release and citation",
    "load": "Loading entries",
    "sync": "Keeping up to date",
    "dumps": "Database dumps",
    "gui": "The browser GUI",
    "mcp": "AI assistants (MCP)",
    "categories": "Categories",
    "chem": "Chemistry",
    "sifts": "SIFTS",
    "validation": "Validation reports",
    "cli": "Command line",
    "http-api": "HTTP API",
}

FRONTMATTER = re.compile(r"\A---\n(.*?)\n---\n", re.DOTALL)
# Inline code words up to this length never break inside; see code_inline.
INLINE_CODE_NOWRAP_MAX = 32
HEADING_ID = re.compile(r"\s*\{#([\w-]+)\}\s*$")
CODE_INCLUDE = re.compile(r"<!--code:([\w-]+)-->\n(.*?)<!--/code-->", re.DOTALL)
PLACEHOLDER = re.compile(r"\{\{([\w:/.#-]+)\}\}")
URL_ATTR = re.compile(r'\b(src|href)="([^"]*)"')
IMG_TAG = re.compile(r"<img\b(?![^>]*\bloading=)")


@dataclass
class Page:
    doc_id: str
    source: Path
    group: str
    label: str = ""
    title: str = ""
    description: str = ""
    body: str = ""
    toc: list[tuple[str, str, str]] = field(default_factory=list)
    anchors: set[str] = field(default_factory=set)
    # (target doc id, fragment, original href) for every link to a heading.
    refs: list[tuple[str, str, str]] = field(default_factory=list)

    @property
    def path(self) -> str:
        """Site-relative URL path."""
        return "docs/" if self.doc_id == "index" else f"docs/{self.doc_id}/"

    @property
    def root(self) -> str:
        return "../" * self.path.count("/")

    @property
    def repo_path(self) -> str:
        return self.source.relative_to(REPO).as_posix()


def flat_nav() -> list[tuple[str, str]]:
    """(doc id, group label) in reading order."""
    return [(doc_id, group) for group, items in NAV for doc_id in items]


def find_source(doc_id: str) -> Path:
    path = WEB_DOCS / f"{doc_id}.md"
    if path.exists():
        return path
    raise SystemExit(f"NAV lists '{doc_id}' but website/docs has no such page")


def slugify(text: str) -> str:
    """GitHub's heading slug, so the docs' own #links work on the site too."""
    return re.sub(r"[^\w\- ]", "", text.strip().lower()).replace(" ", "-")


def keep_words(highlighted: str) -> str:
    """Keep each word of highlighted code whole where the line wraps.

    The home page wraps long commands instead of scrolling them, and a browser
    would otherwise break `--height` after its hyphens.
    """
    parts = re.split(r"(<[^>]+>)", highlighted)
    return "".join(
        part
        if part.startswith("<")
        else re.sub(r"\S+", r'<span class="nw">\g<0></span>', part)
        for part in parts
    )


def render_code(code: str, lang: str, wrap: bool = False) -> str:
    try:
        lexer = get_lexer_by_name(lang)
    except ClassNotFound:
        lexer = TextLexer()
    body = highlight(code, lexer, HtmlFormatter(nowrap=True)).rstrip("\n")
    if wrap:
        body = keep_words(body)
    return (
        '<div class="code">'
        f'<div class="code__lang"><span>{html.escape(lang)}</span>'
        '<button class="copy" type="button" data-copy>Copy</button></div>'
        f"<pre><code>{body}</code></pre></div>\n"
    )


def make_markdown() -> MarkdownIt:
    md = MarkdownIt("commonmark", {"html": True}).enable(["table", "strikethrough"])

    def fence(self, tokens, idx, options, env):
        token = tokens[idx]
        return render_code(token.content, (token.info.strip().split() or ["text"])[0])

    def code_inline(self, tokens, idx, options, env):
        # Keep each option name whole (`--see-through` must not break at its
        # hyphens) and break only at spaces; a word too long for a line still
        # wraps.
        def word(match: re.Match[str]) -> str:
            text = html.escape(match.group())
            if len(match.group()) > INLINE_CODE_NOWRAP_MAX:
                return text
            return f'<span class="nw">{text}</span>'

        return f"<code>{re.sub(r'\S+', word, tokens[idx].content)}</code>"

    md.add_render_rule("fence", fence)
    md.add_render_rule("code_inline", code_inline)
    md.add_render_rule("table_open", lambda *_: '<div class="table"><table>\n')
    md.add_render_rule("table_close", lambda *_: "</table></div>\n")
    return md


def inline_text(inline: Token) -> str:
    return "".join(
        c.content for c in inline.children or [] if c.type in ("text", "code_inline")
    ).strip()


class Site:
    def __init__(self) -> None:
        self.md = make_markdown()
        self.pages: dict[str, Page] = {}
        for doc_id, group in flat_nav():
            self.pages[doc_id] = Page(doc_id, find_source(doc_id), group)
        # Each page by the path a doc links to it with: docs/<name>.md, for the
        # pages of website/docs too.
        self.by_link = {f"docs/{p.source.name}": p for p in self.pages.values()}
        listed = {p.source for p in self.pages.values()}
        for path in sorted(WEB_DOCS.glob("*.md")):
            if path not in listed:
                print(
                    f"warning: {path.relative_to(REPO)} is not in NAV and will not be built",
                    file=sys.stderr,
                )
        version = re.search(
            r'\.version = "([^"]+)"', (REPO / "build.zig.zon").read_text()
        )
        if version is None:
            raise SystemExit("build.zig.zon has no .version")
        self.version = version.group(1)
        self.errors: list[str] = []
        # Pictures of website/docs/ that pages show or link to, by their
        # path under website/ ("docs/img/search.webp").
        self.media: set[str] = set()

    # ----- links -----

    def resolve(self, href: str, page: Page, attr: str = "href") -> str:
        """Rewrite a link or picture URL of a doc to one relative to its page.

        Relative URLs are read as if the page were in the repository's docs/:
        `sync.md` is another page, `img/x.webp` a picture of website/docs/img,
        `DESIGN_DECISIONS.md` or `../scripts/make-dump.sh` a file on GitHub.
        """
        href = html.unescape(href)
        if re.match(r"^[a-z][a-z0-9+.-]*:|^//", href):
            return html.escape(href)
        target, _, frag = href.partition("#")
        anchor = f"#{frag}" if frag else ""
        if not target:
            page.refs.append((page.doc_id, frag, href))
            return html.escape(href)
        if target.startswith("/"):
            self.errors.append(f"{page.doc_id}: site-absolute link {href}")
            return html.escape(href)
        path = posixpath.normpath(posixpath.join("docs", target))
        if other := self.by_link.get(path):
            if frag:
                page.refs.append((other.doc_id, frag, href))
            return page.root + other.path + anchor
        if (WEB / path).is_file() and not path.endswith(".md"):
            self.media.add(path)
            return page.root + quote(path) + anchor
        file = REPO / path
        if file.exists() and not path.startswith(".."):
            kind = "tree" if file.is_dir() else "blob"
            return f"{GITHUB}/{kind}/main/{quote(path)}{anchor}"
        self.errors.append(f"{page.doc_id}: broken link {href}")
        return html.escape(href)

    def rewrite_urls(self, body: str, page: Page) -> str:
        def sub(m: re.Match) -> str:
            attr, url = m.groups()
            return f'{attr}="{self.resolve(url, page, attr)}"'

        body = URL_ATTR.sub(sub, body)

        # Pictures below the fold load as they come into view.
        return IMG_TAG.sub('<img loading="lazy" decoding="async"', body)

    # ----- docs -----

    def parse(self, page: Page) -> None:
        text = page.source.read_text()
        meta = m.group(1) if (m := FRONTMATTER.match(text)) else ""
        tokens = self.md.parse(FRONTMATTER.sub("", text), {})

        for i, token in enumerate(tokens):
            if token.type == "heading_open":
                inline = tokens[i + 1]
                custom = None
                if inline.children and inline.children[-1].type == "text":
                    last = inline.children[-1]
                    if m := HEADING_ID.search(last.content):
                        custom, last.content = m.group(1), last.content[: m.start()]
                text_ = inline_text(inline)
                if token.tag == "h1":
                    page.title = page.title or text_
                    continue
                slug = base = custom or slugify(text_)
                n = 0
                while slug in page.anchors:
                    n += 1
                    slug = f"{base}-{n}"
                page.anchors.add(slug)
                token.attrSet("id", slug)
                if token.tag in ("h2", "h3"):
                    page.toc.append((token.tag, slug, text_))
                link = Token("html_inline", "", 0)
                link.content = (
                    f'<a class="header-anchor" href="#{slug}" '
                    'aria-label="Link to this section">#</a>'
                )
                inline.children = [*(inline.children or []), link]
            elif token.type == "paragraph_open" and page.title and not page.description:
                page.description = inline_text(tokens[i + 1])[:200]

        body = self.md.renderer.render(tokens, self.md.options, {})
        page.body = self.rewrite_urls(body, page)
        page.anchors |= set(re.findall(r'\bid="([^"]+)"', page.body))

        if m := re.search(r"^title:\s*[\"']?(.+?)[\"']?\s*$", meta, re.MULTILINE):
            page.title = m.group(1)
        page.label = LABELS.get(page.doc_id) or page.title

    def sidebar(self, current: Page | None, root: str | None = None) -> str:
        """The list of documentation pages; `root` is for a page that is not one."""
        if root is None:
            root = current.root
        out = []
        for group, items in NAV:
            icon = (
                f'<svg class="zb-icon" aria-hidden="true">'
                f'<use href="{root}img/zbiokit/icons.svg#zb-{NAV_ICONS[group]}"/></svg>'
            )
            out.append(
                f'<div class="side__group"><span class="label">{icon}{group}</span><ul>'
            )
            for doc_id in items:
                page = self.pages[doc_id]
                cur = ' aria-current="page"' if page is current else ""
                out.append(
                    f'<li><a href="{root}{page.path}"{cur}>{html.escape(page.label)}</a></li>'
                )
            out.append("</ul></div>")
        return "\n".join(out)

    def menu_panel(self, root: str, current: Page | None = None) -> str:
        """The phone menu of a page that has no documentation sidebar."""
        return (
            '<aside class="side side--menu" aria-label="Documentation">\n'
            f"{self.sidebar(current, root)}\n</aside>"
        )

    def fill(self, template: str, values: dict[str, str], root: str) -> str:
        def sub(m: re.Match) -> str:
            key = m.group(1)
            if key.startswith("doc:"):
                doc_id, _, anchor = key[4:].partition("#")
                return root + self.pages[doc_id].path + (f"#{anchor}" if anchor else "")
            return values[key]

        return PLACEHOLDER.sub(sub, template)

    def chrome(self, values: dict[str, str], root: str) -> dict[str, str]:
        """Shared head / nav / footer partials, filled for one page."""
        return {
            name: self.fill((TEMPLATES / f"{name}.html").read_text(), values, root)
            for name in ("head", "nav", "footer")
        }

    def nav_values(self, current: str) -> dict[str, str]:
        """aria-current for the top navigation."""
        return {
            f"{key}_current": ' aria-current="page"' if key == current else ""
            for key in TOP_NAV
        }

    def write_doc(self, page: Page) -> None:
        order = [doc_id for doc_id, _ in flat_nav()]
        index = order.index(page.doc_id)
        pager = []
        for cls, word, j in (
            ("prev", "Previous", index - 1),
            ("next", "Next", index + 1),
        ):
            if 0 <= j < len(order):
                other = self.pages[order[j]]
                pager.append(
                    f'<a class="{cls}" href="{page.root}{other.path}"><span class="label">{word}</span>'
                    f"<b>{html.escape(other.label)}</b></a>"
                )

        current = page.doc_id if page.doc_id in TOP_NAV else "docs"
        values = {
            "root": page.root,
            "version": self.version,
            "title": f"{page.label} · zmine",
            "desc": html.escape(
                page.description or f"{page.title}: zmine documentation."
            ),
            "menu_panel": "",
        } | self.nav_values(current)
        values |= self.chrome(values, page.root)
        values |= {
            "crumbs": f"<span>{page.group}</span><span>{html.escape(page.label)}</span>",
            "sidebar": self.sidebar(page),
            "content": page.body,
            "toc": "\n".join(
                f'<li><a class="d{tag[1]}" href="#{anchor}">{html.escape(text)}</a></li>'
                for tag, anchor, text in page.toc
            ),
            "pager": "".join(pager),
            "edit": f"{GITHUB}/blob/main/{page.repo_path}",
        }
        out_dir = DIST / page.path
        out_dir.mkdir(parents=True, exist_ok=True)
        (out_dir / "index.html").write_text(
            self.fill((TEMPLATES / "doc.html").read_text(), values, page.root)
        )

    def write_page(
        self, src: str, path: str, title: str, desc: str, current: str = ""
    ) -> None:
        """A hand-written page of src/, written to `path` under the site's root."""
        root = "../" * path.count("/") or "./"
        out_dir = DIST / path
        out_dir.mkdir(parents=True, exist_ok=True)
        values = {
            "root": root,
            "version": self.version,
            "title": title,
            "desc": desc,
            "menu_panel": self.menu_panel(root),
        } | self.nav_values(current)
        values |= self.chrome(values, root)
        page = (SRC / src).read_text()
        page = CODE_INCLUDE.sub(
            lambda m: render_code(m.group(2), m.group(1), wrap=True), page
        )
        page = self.fill(page, values, root)
        for url in re.findall(
            r'\b(?:src|href|poster)="(?!https?:|#|mailto:)([^"#]*)', page
        ):
            if url and not (out_dir / url).exists():
                self.errors.append(f"{src}: missing {url}")
        (out_dir / "index.html").write_text(page)

    def write_extras(self) -> None:
        """404 page (absolute paths: it is served from any depth) and sitemap."""
        values = {
            "root": BASE_PATH,
            "version": self.version,
            "title": "Page not found · zmine",
            "desc": "Page not found.",
            "menu_panel": self.menu_panel(BASE_PATH),
        } | self.nav_values("")
        values |= self.chrome(values, BASE_PATH)
        page = self.fill((SRC / "404.html").read_text(), values, BASE_PATH)
        (DIST / "404.html").write_text(page)

        urls = [SITE_URL, SITE_URL + DOWNLOAD]
        urls += [SITE_URL + page.path for page in self.pages.values()]
        entries = "".join(f"<url><loc>{html.escape(url)}</loc></url>" for url in urls)
        (DIST / "sitemap.xml").write_text(
            '<?xml version="1.0" encoding="UTF-8"?>'
            f'<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">{entries}</urlset>\n'
        )

    def build(self) -> None:
        if DIST.exists():
            shutil.rmtree(DIST)
        shutil.copytree(STATIC, DIST)
        shutil.copytree(SRC / "assets", DIST / "assets", dirs_exist_ok=True)

        for page in self.pages.values():
            self.parse(page)
        for page in self.pages.values():
            for target, frag, href in page.refs:
                if frag not in self.pages[target].anchors:
                    self.errors.append(
                        f"{page.doc_id}: no heading '#{frag}' for link {href}"
                    )
        if self.errors:
            raise SystemExit("broken links:\n  " + "\n  ".join(self.errors))

        for path in sorted(self.media):
            dest = DIST / path
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(WEB / path, dest)
        for page in self.pages.values():
            self.write_doc(page)
        self.write_page(
            "download.html",
            DOWNLOAD,
            "Download · zmine",
            "Download zmine: the program, built from source, and a dump of the "
            "whole loaded database for PostgreSQL 18.",
            "download",
        )
        self.write_page(
            "index.html",
            "",
            "zmine: the PDB archive in your own PostgreSQL",
            "zmine loads every PDBx/mmCIF entry of the PDB into PostgreSQL with a "
            "Zig-native streaming pipeline, with a browser GUI, sync from a wwPDB site, "
            "database dumps, and a read-only MCP server.",
        )
        if self.errors:
            raise SystemExit("broken pages:\n  " + "\n  ".join(self.errors))
        self.write_extras()
        print(
            f"built {2 + len(self.pages)} pages, "
            f"{len(self.media)} pictures -> {DIST.relative_to(REPO)}"
        )


if __name__ == "__main__":
    Site().build()
