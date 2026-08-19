# Provisional PostgreSQL lifecycle contract

Status: **implemented for schema version 1, but not a stable migration API**.

## Schema ownership and versioning

`zmine_schema_metadata` contains the single supported schema version. Every
schema creation, import, replacement, and provenance write verifies that exact
version. An existing zmine-shaped database without metadata and a database with
an unknown version both fail closed. A current-version metadata row with
missing tables is treated as an incomplete/corrupt layout rather than silently
repaired; the executable never guesses a migration.
At transaction start, the sink pins unqualified SQL to the caller's current
target schema and verifies that no resolved `zmine_*` relation comes from a
different search-path or temporary namespace. A temporary, `pg_catalog`, or
`information_schema` current target is rejected before DDL.

Version 1 remains provisional. There is currently no in-place upgrade command.
Until an ordered migration system is designed, an incompatible development
database must be rebuilt explicitly rather than silently patched.

## Duplicate blocks

The default policy is `error`: the existing `block_name` primary key rejects a
second import. The import layer also provides `replace`. Replacement deletes
the existing block and cascade-owned records, then performs the same binary
COPY insertion in one PostgreSQL transaction. Any COPY or constraint failure
rolls the transaction back and restores the complete previous block.

Replacement is whole-block replacement, not a field merge. It does not yet
define source revision precedence or concurrent-writer arbitration.

## Import provenance and warnings

`zmine_import_run` records source, resolved profile name, the complete resolved
profile as validated JSON, tool identity/version, schema version, and database
timestamp. The JSON object's `name` must match the separate indexed name. A run
row is retained even when it has zero warnings, distinguishing a checked
warning-free run from absent provenance.

The storage API accepts a profile name, resolves it through the executable
profile catalog, and writes that catalog's canonical complete JSON; callers
cannot supply an abbreviated or contradictory profile document.

`zmine_import_warning` stores ordered typed warnings with code, message, and an
optional one-based line/column pair. Run and warning rows are written together
in one transaction using binary COPY for warning batches. The current parser
and transforms primarily emit fatal diagnostics, so production warning
producers are not invented merely to populate this table.

The storage API is implemented and integration-tested. Coupling provenance to
the final CLI import transaction/status is a separate orchestration step; until
then consumers must not assume every block row has a corresponding run row.

## Tested failure behavior

- unknown schema versions reject writes without changing metadata or data;
- unversioned, incomplete, and cross-namespace layouts fail without being
  adopted or repaired;
- duplicate `error` preserves the original block;
- successful `replace` removes obsolete child records;
- failed replacement restores the previous parent and children; and
- zero-warning and located/unlocated warning records round-trip through a real
  Pixi-provided PostgreSQL server.
