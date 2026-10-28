#!/usr/bin/env python3
"""Copy named data blocks of a (gzip) CIF file byte for byte, in file order.

usage: extract_cif_blocks.py SOURCE OUTPUT NAME...

A block runs from its `data_NAME` line to the next `data_` line or the end
of the file. Every NAME must occur exactly once.
"""

import gzip
import sys


def main(source, output, names):
    wanted = set(names)
    found = []
    opener = gzip.open if source.endswith(".gz") else open
    keep = False
    with opener(source, "rb") as reader, open(output, "wb") as writer:
        for line in reader:
            if line.startswith(b"data_"):
                name = line[5:].strip().decode()
                keep = name in wanted
                if keep:
                    found.append(name)
            if keep:
                writer.write(line)
    missing = wanted - set(found)
    duplicated = {name for name in found if found.count(name) > 1}
    if missing or duplicated:
        sys.exit(f"missing: {sorted(missing)}; duplicated: {sorted(duplicated)}")


if __name__ == "__main__":
    if len(sys.argv) < 4:
        sys.exit("usage: extract_cif_blocks.py SOURCE OUTPUT NAME...")
    main(sys.argv[1], sys.argv[2], sys.argv[3:])
