#!/usr/bin/env python3
"""Generate the dictionary descriptions that `zmine serve` shows.

Input is the same mmJSON dictionaries as ``generate_catalog.py``. The output
is a JSON document with, per category, its description and, per item (keyed
by column name, as the catalog stores it), a description, units, and the
enumerated values. The advanced search uses it to find items by what they
mean rather than by name, and to offer the enumerated values. The generator
is a maintenance tool: the committed output is what the build embeds.

    python3 tools/catalog/generate_descriptions.py DICTIONARY.json.gz \
        [EXTENSION.json.gz ...] > src/catalog/descriptions.json
"""

from __future__ import annotations

import gzip
import json
import re
import sys
from pathlib import Path

# Long descriptions are cut at a sentence end before this many characters.
MAX_DESCRIPTION = 400
# Enumerations longer than this are left out; they are not choices to show.
MAX_ENUMERATION = 80


def column_name(item_name: str) -> str:
    """As ``generate_catalog.column_name``."""
    name = item_name.lower().replace("[", "").replace("]", "")
    return re.sub(r"[^a-z0-9_]", "_", name)


def tidy(text: str) -> str:
    text = re.sub(r"\s+", " ", text).strip()
    if len(text) <= MAX_DESCRIPTION:
        return text
    cut = text[:MAX_DESCRIPTION]
    end = cut.rfind(". ")
    return cut[: end + 1] if end > 80 else cut.rstrip() + "…"


def load(path: Path) -> dict:
    raw = path.read_bytes()
    text = gzip.decompress(raw) if path.suffix == ".gz" else raw
    document = json.loads(text)
    return next(iter(document.values()))


def first(values) -> str | None:
    return values[0] if values else None


def build(blocks: list[dict]) -> dict:
    categories: dict[str, dict] = {}
    for block in blocks:
        # The first dictionary to define a category wins, as in the catalog.
        defined_here: set[str] = set()
        for frame in block.values():
            if not isinstance(frame, dict) or "category" not in frame:
                continue
            name = frame["category"]["id"][0].lower()
            if name in categories:
                continue
            defined_here.add(name)
            categories[name] = {
                "description": tidy(
                    first(frame["category"].get("description", [])) or ""
                ),
                "items": {},
            }
        for frame_name, frame in block.items():
            if not frame_name.startswith("save__") or not isinstance(frame, dict):
                continue
            item = frame.get("item")
            names = (item or {}).get("name") or [frame_name[len("save_") :]]
            own = frame_name[len("save_") :]
            name = next((n for n in names if n.lower() == own.lower()), names[0])
            category, item_name = name.lstrip("_").split(".", 1)
            category = category.lower()
            if category not in defined_here:
                continue
            short = first(frame.get("pdbx_item_description", {}).get("description", []))
            long = first(frame.get("item_description", {}).get("description", []))
            entry: dict = {"description": tidy(short or long or "")}
            units = first(frame.get("item_units", {}).get("code", []))
            if units:
                entry["units"] = units
            values = frame.get("item_enumeration", {}).get("value", [])
            if 0 < len(values) <= MAX_ENUMERATION:
                entry["values"] = values
            categories[category]["items"][column_name(item_name)] = entry
    return {name: categories[name] for name in sorted(categories)}


def main() -> None:
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    blocks = [load(Path(argument)) for argument in sys.argv[1:]]
    json.dump(
        build(blocks),
        sys.stdout,
        ensure_ascii=False,
        separators=(",", ":"),
        sort_keys=False,
    )
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
