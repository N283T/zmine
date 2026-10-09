# AGENTS.md

## Project status

zmine is in early implementation. Read `README.md`, `docs/PROJECT_PLAN.md`,
`docs/ARCHITECTURE.md`, `docs/DESIGN_DECISIONS.md`, and
`docs/SESSION_HANDOFF.md` before making architectural changes.

## What zmine is

zmine renews PDB Mine and `pdb-mine-builder`. The owner's goals, restated on
2026-10-09, are:

1. speed, by moving the ingestion path to Zig;
2. letting the user choose which mmCIF categories are loaded, because many
   Mine categories are rarely used;
3. reading the full entry, coordinates included, and adding summaries that
   the no-atom metadata never had; and
4. a GUI, later.

Earlier versions of these documents described zmine as "a new project, not a
port" with a deliberately small schema. That framing was not the owner's and
led the implementation away from goal 2. Do not rely on it.

## Core constraints

- Tables follow mmCIF category names and columns follow item names, as Mine
  does. Types and NULL handling may differ from Mine where Mine's choices
  came from old PostgreSQL versions or are otherwise unnatural.
- Category loading must be general and catalog-driven, not hand-wired per
  item, and the loaded set must be the user's choice.
- Keep `/Users/nagaet/pdb-mine-builder` unchanged unless the user explicitly
  requests otherwise. It and the original Mine schema definitions at
  `https://data.pdbj.org/pdbjplus/mine2/schemas/` are references for names,
  types, and behavior.
- A cross-language performance baseline is not a project deliverable.
- Prioritize Zig-native streaming parse -> transform -> PostgreSQL import.
- Do not add EMDB or IHM pipelines without an explicit direction change.
- Preserve standalone-first and loose-coupling principles from ZBioKit.
- Avoid materializing entire `atom_site` loops in memory.
- Document scientific definitions and edge-case behavior before optimization.

## Workflow

- Discuss unresolved design decisions with the user before locking them into
  public interfaces.
- Add representative real PDBx/mmCIF fixtures and golden tests early.
- Benchmark only after correctness contracts are defined.
- Keep generated schema/catalog code separate from handwritten code.
- Prefer deterministic, script-friendly CLI output and explicit exit behavior.
