# zmine — renews PDB Mine and `pdb-mine-builder`: PDBx/mmCIF into PostgreSQL, in Zig

The owner's goals:

1. speed, by moving the ingestion path to Zig;
2. letting the user choose which mmCIF categories are loaded, because many
   Mine categories are rarely used;
3. reading the full entry, coordinates included, and adding summaries that
   the no-atom metadata never had; and
4. a GUI (`zmine serve`).

zmine is a renewal of Mine, not a separate small-schema project: the
user-selected category set (goal 2) is central. Read `docs/ARCHITECTURE.md`
and `docs/DESIGN_DECISIONS.md` before architectural changes.

## Checks

- `pixi run check`: format check, compile of all targets, unit tests, CLI
  tests (`scripts/test-cli.sh`).
- `pixi run test-integration`: PostgreSQL tests against a throwaway cluster
  (`scripts/with-test-postgres.sh`): load, batch load, sync, serve, MCP.
- `pixi run test-chem-search`: builds the zchem PostgreSQL extension and
  tests chem search.
- CI runs exactly these three tasks.
- `tools/oracle/generate_real_golden.py --check` (needs Gemmi 0.7.5, which it
  enforces): regenerates the golden JSON under `tests/fixtures/golden/real`
  from the committed fixtures and fails on any byte difference. Normal tests
  read only the committed JSON.

## Reference & data

- `/Users/nagaet/pdb-mine-builder` and the Mine schema definitions at
  `https://data.pdbj.org/pdbjplus/mine2/schemas/` are references for names,
  types, and behavior. Keep `pdb-mine-builder` unchanged unless the user
  explicitly asks.

## Invariants

- Tables follow mmCIF category names and columns follow item names, as Mine
  does. Types and NULL handling may differ from Mine where Mine's choices
  came from old PostgreSQL versions or are otherwise unnatural.
- Category loading is general and catalog-driven, never hand-wired per item,
  and the loaded set is the user's choice.
- Ingestion is a Zig-native stream: parse -> transform -> PostgreSQL import.
  Never materialize a whole `atom_site` loop in memory.
- Generated schema/catalog code (`tools/catalog` -> `src/catalog/generated.zig`)
  stays separate from handwritten code.
- Scientific definitions and edge cases are documented (e.g.
  `docs/STRUCTURE_SUMMARY_CONTRACT.md`) before optimization.

## Do not

- Add EMDB or IHM pipelines without an explicit direction change.
- Lock unresolved design decisions into public interfaces without
  discussing them with the user.
- Treat a cross-language performance baseline as a deliverable.
- Break ZBioKit's standalone-first, loose-coupling principles.
