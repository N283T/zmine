#!/usr/bin/env python3
"""Generate what the dictionaries say about categories and items.

Input is the same mmJSON dictionaries as ``generate_catalog.py``. The output
is a JSON document with

- ``groups``: the category groups, each with its parent group and
  description;
- ``categories``: per category, its description, its groups, its links to
  parent categories, and per item (keyed by column name, as the catalog
  stores it) a description, units, and the enumerated values.

A link is one entry of the dictionary's ``pdbx_item_linked_group_list``: the
child category's columns that hold the values of the parent category's
columns, which together may be a composite key.

``zmine load`` writes it into the dictionary tables of every schema, and
``zmine serve`` shows it in the advanced search and the category pages. The
generator is a maintenance tool: the committed output is what the build
embeds.

    python3 tools/catalog/generate_dictionary.py DICTIONARY.json.gz \
        [EXTENSION.json.gz ...] > src/catalog/dictionary.json
"""

from __future__ import annotations

import gzip
import json
import re
import sys
from pathlib import Path

# Enumerations longer than this are left out; they are not choices to show.
MAX_ENUMERATION = 80


def column_name(item_name: str) -> str:
    """As ``generate_catalog.column_name``."""
    name = item_name.lower().replace("[", "").replace("]", "")
    return re.sub(r"[^a-z0-9_]", "_", name)


def tidy(text: str) -> str:
    return re.sub(r"\s+", " ", text).strip()


def load(path: Path) -> dict:
    raw = path.read_bytes()
    text = gzip.decompress(raw) if path.suffix == ".gz" else raw
    document = json.loads(text)
    return next(iter(document.values()))


def first(values) -> str | None:
    return values[0] if values else None


def split_item(name: str) -> tuple[str, str]:
    category, item = name.lstrip("_").split(".", 1)
    return category.lower(), column_name(item)


def present(value: str | None) -> str | None:
    return None if value in (None, ".", "?") else value


def build(blocks: list[dict]) -> dict:
    groups: dict[str, dict] = {}
    categories: dict[str, dict] = {}
    for block in blocks:
        listed = block.get("category_group_list", {})
        for index, group in enumerate(listed.get("id", [])):
            if group in groups:
                continue
            entry: dict = {}
            parent = present(listed.get("parent_id", [None] * (index + 1))[index])
            if parent:
                entry["parent"] = parent
            entry["description"] = tidy(
                listed.get("description", [""] * (index + 1))[index] or ""
            )
            groups[group] = entry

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
                "groups": sorted(frame.get("category_group", {}).get("id", [])),
                "links": [],
                "items": {},
            }
        for frame_name, frame in block.items():
            if not frame_name.startswith("save__") or not isinstance(frame, dict):
                continue
            item = frame.get("item")
            names = (item or {}).get("name") or [frame_name[len("save_") :]]
            own = frame_name[len("save_") :]
            name = next((n for n in names if n.lower() == own.lower()), names[0])
            category, item_column = split_item(name)
            if category not in defined_here:
                continue
            short = first(frame.get("pdbx_item_description", {}).get("description", []))
            long = first(frame.get("item_description", {}).get("description", []))
            entry = {"description": tidy(short or long or "")}
            units = first(frame.get("item_units", {}).get("code", []))
            if units:
                entry["units"] = units
            values = frame.get("item_enumeration", {}).get("value", [])
            if 0 < len(values) <= MAX_ENUMERATION:
                entry["values"] = values
            categories[category]["items"][item_column] = entry

        linked = block.get("pdbx_item_linked_group_list", {})
        links: dict[tuple[str, str], dict] = {}
        for child_category, group, child, parent, parent_category in zip(
            linked.get("child_category_id", []),
            linked.get("link_group_id", []),
            linked.get("child_name", []),
            linked.get("parent_name", []),
            linked.get("parent_category_id", []),
        ):
            child_category = child_category.lower()
            if child_category not in defined_here:
                continue
            link = links.setdefault(
                (child_category, group),
                {
                    "parent": parent_category.lower(),
                    "columns": [],
                    "parent_columns": [],
                },
            )
            link["columns"].append(split_item(child)[1])
            link["parent_columns"].append(split_item(parent)[1])
        for (child_category, _), link in links.items():
            categories[child_category]["links"].append(link)

    for entry in categories.values():
        entry["links"].sort(
            key=lambda link: (link["parent"], link["columns"], link["parent_columns"])
        )
        # A list of identical links is one link.
        unique = []
        for link in entry["links"]:
            if link not in unique:
                unique.append(link)
        entry["links"] = unique
    return {
        "groups": {name: groups[name] for name in sorted(groups)},
        "categories": {name: categories[name] for name in sorted(categories)},
    }


def main() -> None:
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    blocks = [load(Path(argument)) for argument in sys.argv[1:]]
    json.dump(build(blocks), sys.stdout, ensure_ascii=False, separators=(",", ":"))
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
