#!/usr/bin/env python3
"""Attribute the samples of a macOS `sample` report to zmine ingestion stages.

ReleaseFast inlines most of the ingest loop into
`ingest.ingestReaderWithOptions`, so a frame is assigned to the stage of the
nearest frame, from the leaf upwards, whose symbol or call-site line names
one. Waiting in `__ulock_wait*` is idle; time in `read`/`write` under the
PostgreSQL client counts as `copy` even though it is mostly spent waiting
for the server. See docs/INGEST_PROFILE.md.

usage: attribute_stages.py SAMPLE_FILE
"""

import re
import sys
from collections import Counter

LINE = re.compile(r"^(?P<indent>[ +!:|]*)(?P<count>\d+) (?P<rest>.*)$")
SYM = re.compile(r"^(?P<sym>.+?)  \(in (?P<image>[^)]+)\)")
SRC = re.compile(r"\]  (?P<file>[\w.]+):(?P<line>\d+)\s*$")

# Call sites in the ingest loop of src/ingest.zig at 8fa2522. Update them
# when that loop moves.
INGEST_LINES = {
    831: "parse",  # parser.next()
    856: "summarize",  # LoopContext.acceptValue: atom_site numeric parsing
    857: "projection",  # categories.acceptLoopValue
    859: "summarize",  # finishRow
}

PREFIXES = [
    (("__ulock_wait", "__psynch_cvwait"), "idle"),
    (("compress.flate", "compression."), "gzip"),
    (("cif.tokenizer",), "tokenize"),
    (("cif.parser",), "parse"),
    (("category.",), "projection"),
    (
        (
            "summary.",
            "ingest.MetadataRowScratch",
            "ingest.BlockBuilder.finishRow",
            "ingest.LoopContext.acceptValue",
        ),
        "summarize",
    ),
    (("postgres.", "pg."), "copy"),
    (("json.", "survey."), "output"),
]


def stage_of(sym, file, line):
    for prefixes, stage in PREFIXES:
        if sym.startswith(prefixes):
            return stage
    if sym.startswith("ingest.ingestReaderWithOptions") and file == "ingest.zig":
        return INGEST_LINES.get(line)
    return None


def attribute(path):
    """Return {thread: Counter(stage -> self samples)}."""
    threads = {}
    nodes = []  # [self samples, stage, thread]
    stack = []  # (depth, stage, node index)
    in_graph = False
    with open(path, encoding="utf-8", errors="replace") as report:
        for raw in report:
            if raw.startswith("Call graph:"):
                in_graph = True
                continue
            if not in_graph:
                continue
            if raw.startswith("Total number in stack"):
                break
            match = LINE.match(raw.rstrip("\n"))
            if not match:
                continue
            depth = len(match["indent"])
            count = int(match["count"])
            rest = match["rest"]
            while stack and stack[-1][0] >= depth:
                stack.pop()
            if not stack:
                thread = rest.split()[0]
                threads[thread] = Counter()
                nodes.append([count, None, thread])
                stack.append((depth, None, len(nodes) - 1))
                continue
            symbol = SYM.match(rest)
            source = SRC.search(rest)
            stage = stage_of(
                symbol["sym"] if symbol else rest,
                source["file"] if source else None,
                int(source["line"]) if source else 0,
            )
            parent = stack[-1][2]
            nodes[parent][0] -= count
            inherited = stage or stack[-1][1]
            nodes.append([count, inherited, nodes[parent][2]])
            stack.append((depth, inherited, len(nodes) - 1))
    for count, stage, thread in nodes:
        if count > 0:
            threads[thread][stage or "other"] += count
    return threads


def report(threads):
    total = Counter()
    for thread, stages in threads.items():
        total.update(stages)
        print(f"{thread}: {sum(stages.values())} samples")
        for stage, count in stages.most_common():
            print(f"  {stage:12s} {count:8d}")
    busy = sum(count for stage, count in total.items() if stage != "idle")
    print(f"all threads, excluding idle: {busy} samples")
    for stage, count in total.most_common():
        if stage != "idle":
            print(f"  {stage:12s} {count:8d} {100 * count / busy:5.1f}%")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: attribute_stages.py SAMPLE_FILE")
    report(attribute(sys.argv[1]))
