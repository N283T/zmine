#!/usr/bin/env python3
"""Generate the zmine category catalog from the PDBx/mmCIF dictionary.

Input is the mmJSON rendering of ``mmcif_pdbx.dic`` that PDBj publishes as
``mmcif_pdbx.json.gz``. The output is a Zig source file listing every
category with its key items and every item with its dictionary type code and
the column type zmine stores it as. The generator is a maintenance tool: the
committed output is what the build uses.

    python3 tools/catalog/generate_catalog.py DICTIONARY.json.gz \
        [EXTENSION.json.gz ...] > src/catalog/generated.zig

An extension dictionary, such as ``mmcif_pdbx_vrpt.dic`` for the validation
reports, adds the categories that the main dictionary does not define. Its
definitions of categories the main dictionary has are ignored.
"""

from __future__ import annotations

import gzip
import hashlib
import json
import re
import sys
from pathlib import Path

# Dictionary type code -> zmine column type. Codes not listed are stored as
# text. Ranges ("int-range", "float-range") are text because a value may be a
# single number or "low-high". The two date-time codes are text until their
# conversion is defined.
COLUMN_TYPES = {
    "int": "integer",
    "positive_int": "integer",
    "float": "float",
    "yyyy-mm-dd": "date",
    "boolean": "boolean",
}


def column_name(item_name: str) -> str:
    """Column name for an item: usable in SQL without quoting.

    Lower case, matrix brackets dropped as Mine does (``aniso_B[1][1]`` ->
    ``aniso_b11``), and any other character outside ``[a-z0-9_]`` replaced by
    an underscore (``space_group_name_H-M`` -> ``space_group_name_h_m``).
    """
    name = item_name.lower().replace("[", "").replace("]", "")
    return re.sub(r"[^a-z0-9_]", "_", name)


def zig_string(text: str) -> str:
    escaped = text.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def load(path: Path) -> tuple[dict, str]:
    raw = path.read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    text = gzip.decompress(raw) if path.suffix == ".gz" else raw
    document = json.loads(text)
    if len(document) != 1:
        raise SystemExit(f"expected one data block, found {len(document)}")
    return next(iter(document.values())), digest


def build(block: dict) -> tuple[list[dict], dict]:
    categories: dict[str, dict] = {}
    declared_types: dict[tuple[str, str], str] = {}
    listed: dict[tuple[str, str], dict] = {}
    order: list[tuple[str, str]] = []
    # Child item -> parent item, from every frame's item_linked list. A child
    # without a type of its own takes its parent's.
    parents: dict[tuple[str, str], tuple[str, str]] = {}

    def item_key(name: str) -> tuple[str, str]:
        category_id, item_name = name.lstrip("_").split(".", 1)
        return category_id.lower(), item_name.lower()

    for frame_name, frame in block.items():
        if not frame_name.startswith("save_"):
            continue
        if "category" in frame:
            category_id = frame["category"]["id"][0]
            keys = [
                name.split(".", 1)[1]
                for name in frame.get("category_key", {}).get("name", [])
            ]
            categories[category_id.lower()] = {
                "name": category_id,
                "keys": keys,
                "items": [],
            }
            continue
        item = frame.get("item")
        if item is None:
            continue
        own_name = frame_name[len("save_") :]
        type_code = frame.get("item_type", {}).get("code", [None])[0]
        # A frame that defines a single item may leave its name to the
        # frame name (mmcif_pdbx_vrpt.dic does).
        names = item.get("name") or [own_name]
        # Some frames omit category_id; the item name always carries it.
        category_ids = item.get("category_id") or [
            name.lstrip("_").split(".", 1)[0] for name in names
        ]
        mandatory = item["mandatory_code"]
        linked = frame.get("item_linked", {})
        for child, parent in zip(
            linked.get("child_name", []), linked.get("parent_name", [])
        ):
            parents.setdefault(item_key(child), item_key(parent))
        for name, category_id, mandatory_code in zip(names, category_ids, mandatory):
            key = (category_id.lower(), name.split(".", 1)[1].lower())
            if key not in listed:
                listed[key] = {
                    "category": category_id,
                    "name": name.split(".", 1)[1],
                    "mandatory": mandatory_code == "yes",
                    "parent_type": None,
                }
                order.append(key)
            if name.lower() == own_name.lower():
                # The frame that defines the item states its own type.
                listed[key]["name"] = name.split(".", 1)[1]
                listed[key]["mandatory"] = mandatory_code == "yes"
                if type_code is not None:
                    declared_types[key] = type_code
            elif type_code is not None and listed[key]["parent_type"] is None:
                # A child listed in its parent's frame inherits the type
                # unless its own frame declares one.
                listed[key]["parent_type"] = type_code

    untyped = 0
    for key in order:
        entry = listed[key]
        category = categories.get(key[0])
        if category is None:
            raise SystemExit(f"item in undeclared category: {entry}")
        type_code = declared_types.get(key) or entry["parent_type"]
        ancestor = key
        seen_ancestors = {key}
        while type_code is None and ancestor in parents:
            ancestor = parents[ancestor]
            if ancestor in seen_ancestors:
                break
            seen_ancestors.add(ancestor)
            type_code = declared_types.get(ancestor)
        if type_code is None:
            untyped += 1
            type_code = "text"
        category["items"].append(
            {
                "name": entry["name"],
                "type_code": type_code,
                "column_type": COLUMN_TYPES.get(type_code, "text"),
                "mandatory": entry["mandatory"],
            }
        )

    result = sorted(categories.values(), key=lambda category: category["name"].lower())
    for category in result:
        seen: set[str] = set()
        for item in category["items"]:
            item["column"] = column_name(item["name"])
            if item["column"] in seen:
                raise SystemExit(
                    f"duplicate column {category['name']}.{item['column']}"
                )
            if (
                not re.fullmatch(r"[a-z0-9_]+", item["column"])
                or len(item["column"]) > 63
            ):
                raise SystemExit(
                    f"unusable column name {category['name']}.{item['column']}"
                )
            seen.add(item["column"])
        if (
            not re.fullmatch(r"[a-z0-9_]+", category["name"].lower())
            or len(category["name"]) > 63
        ):
            raise SystemExit(f"unusable table name {category['name']}")
        columns = {item["name"].lower(): item["column"] for item in category["items"]}
        for key in category["keys"]:
            if key.lower() not in columns:
                raise SystemExit(f"key {category['name']}.{key} is not an item")
        category["key_columns"] = [columns[key.lower()] for key in category["keys"]]
    stats = {
        "categories": len(result),
        "items": sum(len(category["items"]) for category in result),
        "untyped": untyped,
    }
    return result, stats


def emit(
    block: dict,
    digest: str,
    source_name: str,
    extensions: list[tuple[dict, str, str]],
    categories: list[dict],
    stats: dict,
) -> str:
    dictionary = block["dictionary"]
    lines = [
        "//! Generated by tools/catalog/generate_catalog.py. Do not edit.",
        "//!",
        f"//! Source: {source_name}",
        f"//! SHA-256: {digest}",
    ]
    for _, extension_digest, extension_name in extensions:
        lines.append(f"//! Extension: {extension_name}")
        lines.append(f"//! SHA-256: {extension_digest}")
    lines += [
        "",
        'const catalog = @import("../catalog.zig");',
        "",
        f"pub const dictionary_title = {zig_string(dictionary['title'][0])};",
        f"pub const dictionary_version = {zig_string(dictionary['version'][0])};",
        f"pub const source_sha256 = {zig_string(digest)};",
        "/// Extension dictionaries and their versions; they add only categories",
        "/// the main dictionary does not define.",
        "pub const extensions = [_]catalog.Extension{",
        *[
            f"    .{{ .title = {zig_string(extension['dictionary']['title'][0])}, "
            f".version = {zig_string(extension['dictionary']['version'][0])}, "
            f".source_sha256 = {zig_string(extension_digest)} }},"
            for extension, extension_digest, _ in extensions
        ],
        "};",
        f"pub const category_count = {stats['categories']};",
        f"pub const item_count = {stats['items']};",
        "",
        "/// Categories in ASCII case-insensitive name order.",
        "pub const categories = [_]catalog.Category{",
    ]
    for category in categories:
        keys = ", ".join(zig_string(key) for key in category["key_columns"])
        if len(category["key_columns"]) > 1:
            # zig fmt pads a multi-element initializer with spaces.
            keys = f" {keys} "
        lines.append("    .{")
        lines.append(f"        .name = {zig_string(category['name'].lower())},")
        lines.append(f"        .keys = &.{{{keys}}},")
        lines.append("        .items = &.{")
        for item in category["items"]:
            lines.append(
                "            .{ "
                f".name = {zig_string(item['name'])}, "
                f".column = {zig_string(item['column'])}, "
                f".type_code = {zig_string(item['type_code'])}, "
                f".column_type = .{item['column_type']}, "
                f".mandatory = {'true' if item['mandatory'] else 'false'}"
                " },"
            )
        lines.append("        },")
        lines.append("    },")
    lines.append("};")
    return "\n".join(lines) + "\n"


def main() -> None:
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    path = Path(sys.argv[1])
    block, digest = load(path)
    categories, stats = build(block)
    extensions = []
    known = {category["name"].lower() for category in categories}
    for extension_path in map(Path, sys.argv[2:]):
        extension, extension_digest = load(extension_path)
        extension_categories, _ = build(extension)
        added = [c for c in extension_categories if c["name"].lower() not in known]
        known.update(category["name"].lower() for category in added)
        categories.extend(added)
        extensions.append((extension, extension_digest, extension_path.name))
    categories.sort(key=lambda category: category["name"].lower())
    stats["categories"] = len(categories)
    stats["items"] = sum(len(category["items"]) for category in categories)
    sys.stdout.write(emit(block, digest, path.name, extensions, categories, stats))
    print(
        f"{stats['categories']} categories, {stats['items']} items, "
        f"{stats['untyped']} items without a declared type",
        file=sys.stderr,
    )


if __name__ == "__main__":
    main()
