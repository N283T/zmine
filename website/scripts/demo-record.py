#!/usr/bin/env python3
"""Records a running `zmine serve` for the site's demo.

A proxy: point a browser at it, walk through the pages the demo should have,
and every request the GUI makes, its files, API calls and pictures, is kept
under website/static/demo/r/ with an index in website/static/demo/index.json.
On the site, the demo's service worker answers the same requests from there.

    website/scripts/demo-record.py --upstream http://127.0.0.1:8766 --listen 8791

What it writes is changed as it is kept:

- paths in the GUI's files and answers that start at the server's root
  ("/api/...", "/vendor/...") start at the demo's folder instead, so that the
  pages and the viewer the GUI opens stay inside the service worker's scope;
- the folder the server's mirror is in is written as /data/pdb, so no path of
  the machine that recorded it is published;
- the GUI's page gets the demo's own script, which says what the demo is.

A request is keyed by its method, its path and query, and for a POST the
SHA-1 of its body; demo/sw.js computes the same key.
"""

from __future__ import annotations

import argparse
import hashlib
import http.client
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

PREFIX = "/zmine/demo"
OUT = Path(__file__).resolve().parent.parent / "static" / "demo"
# Answers larger than this are not kept: the demo says it has not got them.
MAX_BYTES = 6_000_000

ROOT_PATH = re.compile(
    r"""(["'`(=]|url\()/(api/|assets/|vendor/|[A-Za-z]+\.(?:js|css)\b)"""
)
EXTENSIONS = {
    "application/json": "json",
    "text/javascript": "js",
    "text/css": "css",
    "text/html": "html",
    "text/plain": "txt",
    "image/svg+xml": "svg",
    "image/png": "png",
    "image/webp": "webp",
    "font/ttf": "ttf",
    "chemical/x-mdl-sdfile": "txt",
    "chemical/x-mdl-molfile": "txt",
}
TEXT = ("application/json", "text/", "image/svg+xml", "chemical/")


def key_of(method: str, target: str, body: bytes) -> str:
    key = f"{method} {target}"
    if body:
        key += " " + hashlib.sha1(body).hexdigest()
    return hashlib.sha1(key.encode()).hexdigest()


class Recorder:
    def __init__(self, upstream: str, mirror_roots: list[str]):
        parts = urlsplit(upstream)
        self.host, self.port = parts.hostname, parts.port or 80
        self.roots = mirror_roots
        self.lock = threading.Lock()
        OUT.joinpath("r").mkdir(parents=True, exist_ok=True)
        index = OUT / "index.json"
        self.index = json.loads(index.read_text()) if index.exists() else {}

    def rewrite(self, body: bytes, content_type: str, target: str) -> bytes:
        text = body.decode("utf-8")
        for root in self.roots:
            text = text.replace(root, "/data/pdb")
        if content_type.startswith(
            ("text/html", "text/javascript", "text/css", "application/json")
        ):
            text = ROOT_PATH.sub(lambda m: m.group(1) + PREFIX + "/" + m.group(2), text)
        if target == "/" and content_type.startswith("text/html"):
            text = text.replace(
                "</body>", f'<script src="{PREFIX}/demo.js"></script>\n</body>'
            )
        return text.encode("utf-8")

    def keep(
        self,
        method: str,
        target: str,
        body: bytes,
        status: int,
        content_type: str,
        data: bytes,
    ):
        if status >= 500 or len(data) > MAX_BYTES:
            return
        kind = content_type.split(";")[0].strip()
        if kind.startswith(TEXT):
            data = self.rewrite(data, content_type, target)
        key = key_of(method, target, body)
        name = f"{key}.{EXTENSIONS.get(kind, 'bin')}"
        OUT.joinpath("r", name).write_bytes(data)
        with self.lock:
            self.index[key] = [name, status, content_type, f"{method} {target}"]
            tmp = OUT / "index.json.tmp"
            tmp.write_text(json.dumps(self.index, indent=0, sort_keys=True))
            tmp.replace(OUT / "index.json")


def handler(recorder: Recorder):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def forward(self):
            length = int(self.headers.get("content-length") or 0)
            body = self.rfile.read(length) if length else b""
            conn = http.client.HTTPConnection(recorder.host, recorder.port, timeout=300)
            headers = {"accept-encoding": "identity"}
            if self.headers.get("content-type"):
                headers["content-type"] = self.headers["content-type"]
            conn.request(self.command, self.path, body=body or None, headers=headers)
            response = conn.getresponse()
            data = response.read()
            content_type = response.getheader(
                "content-type", "application/octet-stream"
            )
            conn.close()
            if self.command in ("GET", "POST"):
                recorder.keep(
                    self.command, self.path, body, response.status, content_type, data
                )
            self.send_response(response.status)
            self.send_header("content-type", content_type)
            self.send_header("content-length", str(len(data)))
            self.send_header("cache-control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        do_GET = do_POST = forward

        def log_message(self, *args):
            pass

    return Handler


def compact():
    """Turns the recorded PNG pictures into WebP, a quarter of the size; the
    index keeps the type the service worker answers with."""
    import subprocess

    index_path = OUT / "index.json"
    index = json.loads(index_path.read_text())
    for key, (name, status, content_type, request) in index.items():
        if not name.endswith(".png"):
            continue
        png = OUT / "r" / name
        webp = png.with_suffix(".webp")
        subprocess.run(
            [
                "cwebp",
                "-quiet",
                "-q",
                "85",
                "-alpha_q",
                "90",
                str(png),
                "-o",
                str(webp),
            ],
            check=True,
        )
        png.unlink()
        index[key] = [webp.name, status, "image/webp", request]
    index_path.write_text(json.dumps(index, indent=0, sort_keys=True))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument(
        "--compact",
        action="store_true",
        help="turn the recorded PNG pictures into WebP, and stop",
    )
    parser.add_argument("--upstream", default="http://127.0.0.1:8766")
    parser.add_argument("--listen", type=int, default=8791)
    parser.add_argument(
        "--mirror-root",
        action="append",
        default=[],
        help="a folder to write as /data/pdb",
    )
    args = parser.parse_args()
    if args.compact:
        return compact()
    recorder = Recorder(args.upstream, args.mirror_root)
    ThreadingHTTPServer(("127.0.0.1", args.listen), handler(recorder)).serve_forever()


if __name__ == "__main__":
    main()
