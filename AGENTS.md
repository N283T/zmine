# AGENTS.md

## Project status

zmine is currently in planning. Read `README.md`, `docs/PROJECT_PLAN.md`,
`docs/ARCHITECTURE.md`, `docs/DESIGN_DECISIONS.md`, and
`docs/SESSION_HANDOFF.md` before making architectural changes.

## Core constraints

- This is a new project, not a port or compatibility release of
  `pdb-mine-builder`.
- Keep `/Users/nagaet/pdb-mine-builder` unchanged unless the user explicitly
  requests otherwise.
- Use the Python project only as a fixture source and behavioral oracle. A
  cross-language performance baseline is not a project deliverable.
- Prioritize Zig-native streaming parse -> transform -> PostgreSQL import.
- Do not start by recreating the full legacy schema.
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
