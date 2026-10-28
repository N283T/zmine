#!/usr/bin/env python3
"""Write a canonical SMILES record for every chemical component of CCD-format files.

usage: ccd_smiles.py [--jobs N] FILE...

Each FILE (plain or gzip CIF) holds CCD-format blocks: the CCD, or the BIRD
PRDCC file. A component's molecule is built from its atoms and bonds with
ccd2rdmol and written with RDKit's canonical SMILES, exactly as
pdb-mine-builder does: sanitized, without conformers, and with the SMILES
kept even when sanitization failed. The SMILES in the files themselves are
not used, because RDKit cannot read many of them.

Output is JSON Lines on standard output: one `chem_smiles_header` record with
the tool and library versions and the inputs, then one `chem_smiles` record
per block in input order. `zmine import-smiles` loads it into a chem schema.
"""

import argparse
import hashlib
import importlib.metadata
import json
import multiprocessing
import sys

import gemmi
from ccd2rdmol import read_ccd_block
from rdkit import Chem, RDLogger, rdBase

SCHEMA_VERSION = 1
CHUNK = 256

_documents: list[gemmi.cif.Document] = []


def _load(paths: list[str]) -> None:
    RDLogger.DisableLog("rdApp.*")
    _documents.extend(gemmi.cif.read(path) for path in paths)


def _component_id(block: gemmi.cif.Block) -> str | None:
    value = block.find_value("_chem_comp.id")
    if value is None or value in (".", "?"):
        return None
    return gemmi.cif.as_string(value)


def _convert(task: tuple[int, int]) -> dict:
    document, index = task
    block = _documents[document][index]
    record = {
        "type": "chem_smiles",
        "block_id": block.name,
        "comp_id": _component_id(block),
        "canonical_smiles": None,
        "sanitized": False,
        "error": None,
    }
    try:
        result = read_ccd_block(block, sanitize_mol=True, add_conformers=False)
    except (ValueError, RuntimeError, KeyError, OSError) as error:
        record["error"] = f"{type(error).__name__}: {error}"
        return record
    record["sanitized"] = bool(result.sanitized)
    if result.mol is None:
        record["error"] = "; ".join(result.errors) or "no molecule"
        return record
    record["canonical_smiles"] = Chem.MolToSmiles(result.mol, canonical=True)
    if result.errors:
        record["error"] = "; ".join(result.errors)
    return record


def _sha256(path: str) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as file:
        for chunk in iter(lambda: file.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Write canonical SMILES records for CCD-format files."
    )
    parser.add_argument("--jobs", type=int, default=multiprocessing.cpu_count())
    parser.add_argument("files", nargs="+")
    args = parser.parse_args()

    _load(args.files)
    header = {
        "type": "chem_smiles_header",
        "schema_version": SCHEMA_VERSION,
        "tool": "zmine tools/chem/ccd_smiles.py",
        "rdkit_version": rdBase.rdkitVersion,
        "ccd2rdmol_version": importlib.metadata.version("ccd2rdmol"),
        "gemmi_version": gemmi.__version__,
        "sources": [{"path": path, "sha256": _sha256(path)} for path in args.files],
    }
    out = sys.stdout
    out.write(json.dumps(header, separators=(",", ":")) + "\n")

    tasks = [
        (document, index)
        for document, loaded in enumerate(_documents)
        for index in range(len(loaded))
    ]
    with multiprocessing.get_context("fork").Pool(args.jobs) as pool:
        for record in pool.imap(_convert, tasks, chunksize=CHUNK):
            out.write(json.dumps(record, separators=(",", ":")) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
