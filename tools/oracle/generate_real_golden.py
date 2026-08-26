#!/usr/bin/env python3
"""Generate or verify zmine's repository-local real-entry golden JSON files.

This is an offline fixture-maintenance tool. It requires Gemmi, but normal zmine
builds and tests consume only the checked-in JSON and do not depend on Gemmi.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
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
HEAVY_ELEMENTS = {
    symbol.upper()
    for symbol in """He Li Be B C N O F Ne Na Mg Al Si P S Cl Ar K Ca Sc Ti V Cr Mn Fe Co Ni Cu Zn Ga Ge As Se Br Kr Rb Sr Y Zr Nb Mo Tc Ru Rh Pd Ag Cd In Sn Sb Te I Xe Cs Ba La Ce Pr Nd Pm Sm Eu Gd Tb Dy Ho Er Tm Yb Lu Hf Ta W Re Os Ir Pt Au Hg Tl Pb Bi Po At Rn Fr Ra Ac Th Pa U Np Pu Am Cm Bk Cf Es Fm Md No Lr Rf Db Sg Bh Hs Mt Ds Rg Cn Nh Fl Mc Lv Ts Og""".split()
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


def online_mean(values: list[float]) -> float | None:
    mean = 0.0
    for count, item in enumerate(values, 1):
        delta = item - mean
        if math.isfinite(delta):
            mean += delta / count
        else:
            mean = mean / count * (count - 1) + item / count
    return mean if values else None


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
            "_atom_site.occupancy",
            "_atom_site.B_iso_or_equiv",
            "_atom_site.Cartn_x",
            "_atom_site.Cartn_y",
            "_atom_site.Cartn_z",
            "_atom_site.pdbx_PDB_ins_code",
            "_atom_site.group_PDB",
            "_atom_site.type_symbol",
            "_atom_site.label_asym_id",
            "_atom_site.auth_asym_id",
        ]
    )
    atom_rows = [tuple(str(item) for item in row) for row in atom_table]
    models: Counter[int] = Counter()
    altlocs: Counter[str] = Counter()
    occupancies: list[float] = []
    b_iso_values: list[float] = []
    points: list[tuple[float, float, float]] = []
    ins_code_rows = 0
    ins_code_unreported_rows = 0
    group_counts: Counter[str] = Counter()
    element_counts: Counter[str] = Counter()
    label_asym_ids: set[str] = set()
    auth_asym_ids: set[str] = set()
    for (
        _atom_id,
        model_raw,
        altloc_raw,
        occupancy_raw,
        b_iso_raw,
        x_raw,
        y_raw,
        z_raw,
        ins_code_raw,
        group_raw,
        type_symbol_raw,
        label_asym_raw,
        auth_asym_raw,
    ) in atom_rows:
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
        if occupancy_raw not in (".", "?"):
            occupancy = float(gemmi.cif.as_string(occupancy_raw))
            if not math.isfinite(occupancy):
                raise RuntimeError(f"{source}: non-finite occupancy")
            occupancies.append(occupancy)
        if b_iso_raw not in (".", "?"):
            b_iso = float(gemmi.cif.as_string(b_iso_raw))
            if not math.isfinite(b_iso):
                raise RuntimeError(f"{source}: non-finite B_iso_or_equiv")
            b_iso_values.append(b_iso)
        if all(raw not in (".", "?") for raw in (x_raw, y_raw, z_raw)):
            point = tuple(float(gemmi.cif.as_string(raw)) for raw in (x_raw, y_raw, z_raw))
            if not all(math.isfinite(value) for value in point):
                raise RuntimeError(f"{source}: non-finite Cartesian coordinate")
            points.append(point)
        if ins_code_raw == "?":
            ins_code_unreported_rows += 1
        elif ins_code_raw != ".":
            if gemmi.cif.as_string(ins_code_raw):
                ins_code_rows += 1
            else:
                ins_code_unreported_rows += 1
        if group_raw not in (".", "?"):
            group = gemmi.cif.as_string(group_raw)
            group_counts[group if group in ("ATOM", "HETATM") else "unknown"] += 1
        else:
            group_counts["unknown"] += 1
        if type_symbol_raw in (".", "?"):
            element_counts["unknown"] += 1
        else:
            symbol = gemmi.cif.as_string(type_symbol_raw).upper()
            if symbol == "H":
                element_counts["hydrogen"] += 1
            elif symbol == "D":
                element_counts["deuterium"] += 1
            elif symbol in HEAVY_ELEMENTS:
                element_counts["heavy"] += 1
            else:
                element_counts["unknown"] += 1
        if label_asym_raw not in (".", "?"):
            label_asym_ids.add(gemmi.cif.as_string(label_asym_raw))
        if auth_asym_raw not in (".", "?"):
            auth_asym_ids.add(gemmi.cif.as_string(auth_asym_raw))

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
        "schema_version": 3,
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
            "occupancy": {
                "state": "present" if occupancies else "unknown",
                "value_count": len(occupancies),
                "minimum": min(occupancies) if occupancies else None,
                "maximum": max(occupancies) if occupancies else None,
                "out_of_range_row_count": sum(
                    value < 0.0 or value > 1.0 for value in occupancies
                ),
            },
            "b_iso_or_equiv": {
                "state": "present" if b_iso_values else "unknown",
                "value_count": len(b_iso_values),
                "minimum": min(b_iso_values) if b_iso_values else None,
                "maximum": max(b_iso_values) if b_iso_values else None,
                "mean": online_mean(b_iso_values),
                "negative_row_count": sum(value < 0.0 for value in b_iso_values),
            },
            "cartn_bounds": {
                "state": "present" if points else "unknown",
                "point_count": len(points),
                "missing_row_count": len(atom_rows) - len(points),
                "minimum": (
                    {"x": min(p[0] for p in points), "y": min(p[1] for p in points), "z": min(p[2] for p in points)}
                    if points
                    else None
                ),
                "maximum": (
                    {"x": max(p[0] for p in points), "y": max(p[1] for p in points), "z": max(p[2] for p in points)}
                    if points
                    else None
                ),
            },
            "pdb_ins_code_state": (
                "present"
                if ins_code_rows
                else "unknown"
                if ins_code_unreported_rows or not atom_rows
                else "none"
            ),
            "has_pdb_ins_code": ins_code_rows > 0,
            "pdb_ins_code_row_count": ins_code_rows,
            "pdb_ins_code_unreported_row_count": ins_code_unreported_rows,
            "group_pdb": {
                "atom_row_count": group_counts["ATOM"],
                "hetatm_row_count": group_counts["HETATM"],
                "unknown_row_count": group_counts["unknown"],
            },
            "element": {
                "hydrogen_row_count": element_counts["hydrogen"],
                "deuterium_row_count": element_counts["deuterium"],
                "heavy_atom_row_count": element_counts["heavy"],
                "unknown_type_symbol_row_count": element_counts["unknown"],
            },
            "label_asym_id_count": {
                "state": "present" if label_asym_ids else "unknown",
                **({"value": len(label_asym_ids)} if label_asym_ids else {}),
            },
            "auth_asym_id_count": {
                "state": "present" if auth_asym_ids else "unknown",
                **({"value": len(auth_asym_ids)} if auth_asym_ids else {}),
            },
        },
        "oracle_cross_checks": {
            "model_row_counts": {str(key): models[key] for key in sorted(models)},
            "altloc_row_counts": {key: altlocs[key] for key in sorted(altlocs)},
            "group_pdb_row_counts": dict(sorted(group_counts.items())),
            "element_row_counts": dict(sorted(element_counts.items())),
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
        rendered = json.dumps(
            generate(entry), indent=2, ensure_ascii=False, allow_nan=False
        ) + "\n"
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
