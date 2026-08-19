#!/usr/bin/env python3
"""Generate or verify zmine's repository-local real-entry golden JSON files.

This is an offline fixture-maintenance tool. It requires Gemmi, but normal zmine
builds and tests consume only the checked-in JSON and do not depend on Gemmi.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from collections import Counter
from pathlib import Path
import sys

import gemmi

ROOT = Path(__file__).resolve().parents[2]
FIXTURE_DIR = ROOT / "tests" / "fixtures" / "pdb"
OUTPUT_DIR = ROOT / "tests" / "fixtures" / "golden" / "real"
ENTRIES = ("1crn", "1d3z", "1ubq", "4hhb", "5pti")
GEMMI_ORACLE_VERSION = "0.7.5"
EXPECTED_ATOM_FACTS = {
    "1crn": (327, {1: 327}, {}),
    "1d3z": (12_310, {model: 1_231 for model in range(1, 11)}, {}),
    "1ubq": (660, {1: 660}, {}),
    "4hhb": (4_779, {1: 4_779}, {}),
    "5pti": (1_104, {1: 1_104}, {"A": 17, "B": 17}),
}


def value(raw: str | None, *, item_present: bool) -> dict[str, object]:
    """Convert item presence and a raw CIF token into zmine's field form."""
    if not item_present:
        return {"state": "absent"}
    if raw is None or raw == "?":
        return {"state": "unknown"}
    if raw == ".":
        return {"state": "not_applicable"}
    return {"state": "present", "value": gemmi.cif.as_string(raw)}


def singleton(
    block: gemmi.cif.Block, category: str, fields: tuple[str, ...]
) -> dict[str, object]:
    items = block.get_mmcif_category(f"_{category}.", raw=True)
    return {
        field: value(
            items[field][0] if field in items and items[field] else None,
            item_present=field in items,
        )
        for field in fields
    }


def rows(
    block: gemmi.cif.Block, category: str, fields: tuple[str, ...]
) -> list[dict[str, object]]:
    items = block.get_mmcif_category(f"_{category}.", raw=True)
    selected_items = [items[field] for field in fields if field in items]
    if not selected_items:
        return []
    row_count = len(selected_items[0])
    if any(len(item) != row_count for item in selected_items):
        raise RuntimeError(f"_{category}: selected items have unequal row counts")
    return [
        {
            field: value(
                items[field][row_index] if field in items else None,
                item_present=field in items,
            )
            for field in fields
        }
        for row_index in range(row_count)
    ]


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def generate(entry: str) -> dict[str, object]:
    source = FIXTURE_DIR / f"{entry}.cif.gz"
    document = gemmi.cif.read(str(source))
    if len(document) != 1:
        raise RuntimeError(f"{source}: expected one data block, found {len(document)}")
    block = document.sole_block()

    atom_table = block.find(
        [
            "_atom_site.id",
            "_atom_site.pdbx_PDB_model_num",
            "_atom_site.label_alt_id",
        ]
    )
    atom_rows = [(str(row[0]), str(row[1]), str(row[2])) for row in atom_table]
    models: Counter[int] = Counter()
    altlocs: Counter[str] = Counter()
    for _atom_id, model_raw, altloc_raw in atom_rows:
        if model_raw not in (".", "?"):
            model_text = gemmi.cif.as_string(model_raw)
            try:
                model = int(model_text, 10)
            except ValueError as error:
                raise RuntimeError(
                    f"{source}: invalid model number {model_text!r}"
                ) from error
            models[model] += 1
        if altloc_raw not in (".", "?"):
            altloc = gemmi.cif.as_string(altloc_raw)
            if not altloc:
                raise RuntimeError(f"{source}: empty alternate-location identifier")
            altlocs[altloc] += 1

    expected_rows, expected_models, expected_altlocs = EXPECTED_ATOM_FACTS[entry]
    observed = (len(atom_rows), dict(models), dict(altlocs))
    expected = (expected_rows, expected_models, expected_altlocs)
    if observed != expected:
        raise RuntimeError(
            f"{source}: atom oracle mismatch: expected {expected!r}, found {observed!r}"
        )

    model_count: dict[str, object]
    if models:
        model_count = {"state": "present", "value": len(models)}
    else:
        model_count = {"state": "unknown"}

    return {
        "schema_version": 1,
        "source": {
            "file": f"tests/fixtures/pdb/{source.name}",
            "sha256": sha256(source),
            "oracle": {"name": "Gemmi", "version": gemmi.__version__},
        },
        "data_block": block.name,
        "records": {
            "entry": [singleton(block, "entry", ("id",))],
            "struct": [
                singleton(block, "struct", ("entry_id", "title", "pdbx_descriptor"))
            ],
            "entity": rows(block, "entity", ("id", "type", "pdbx_description")),
            "struct_asym": rows(block, "struct_asym", ("id", "entity_id", "details")),
        },
        "atom_site_summary": {
            "row_count": len(atom_rows),
            "model_count": model_count,
            "has_altloc": bool(altlocs),
            "altloc_id_count": len(altlocs),
            "altloc_row_count": sum(altlocs.values()),
        },
        "oracle_cross_checks": {
            "model_row_counts": {str(key): models[key] for key in sorted(models)},
            "altloc_row_counts": {key: altlocs[key] for key in sorted(altlocs)},
        },
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--check",
        action="store_true",
        help="compare generated bytes with checked-in files",
    )
    args = parser.parse_args()

    if gemmi.__version__ != GEMMI_ORACLE_VERSION:
        print(
            f"error: expected Gemmi {GEMMI_ORACLE_VERSION}, found {gemmi.__version__}",
            file=sys.stderr,
        )
        return 2

    OUTPUT_DIR.mkdir(parents=True, exist_ok=True)
    failed = False
    for entry in ENTRIES:
        output = OUTPUT_DIR / f"{entry}.json"
        rendered = json.dumps(generate(entry), indent=2, ensure_ascii=False) + "\n"
        if args.check:
            if not output.exists() or output.read_text(encoding="utf-8") != rendered:
                print(f"mismatch: {output.relative_to(ROOT)}", file=sys.stderr)
                failed = True
            else:
                print(f"OK: {output.relative_to(ROOT)}")
        else:
            output.write_text(rendered, encoding="utf-8")
            print(f"wrote: {output.relative_to(ROOT)}")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
