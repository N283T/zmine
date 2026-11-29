# Open design decisions

No decision below should be made solely to mimic `pdb-mine-builder`.

## D1. PostgreSQL transport

Initial decision: use `N283T/pg.zig`, pinned to commit
`74679620a169ae90e0ef4c3779185b9ca37ebea9`, for the first vertical slice.
The focused spike verified:

- PostgreSQL 18 connection over the Pixi test cluster's Unix socket;
- streaming binary `COPY FROM STDIN` for all five initial tables;
- nullable values and the primitive types required by the first schema;
- atomic transactions for all blocks in one parsed input, with manifest inputs
  committed serially;
- constraint-error rollback without losing an earlier committed manifest
  input; and
- reuse of the connection after rollback.

On 2026-11-29 the client was vendored into `src/pg/`, copied from
`N283T/pg.zig` at `e41ad975e51ef7d3c24a6b4531e01c0d1d94e705`, and trimmed to
what zmine uses: `Pool`, `Listener`, metrics, URI parsing, and TLS were
removed, and `buffer.zig` was folded in, so zmine has no package dependency
for PostgreSQL. The `N283T/pg.zig` fork is left unchanged. Remote servers that
require TLS are reached through an SSH tunnel; native TLS, if needed later,
should use `std.crypto.tls.Client`. `src/pg/README.md` lists the changes.

This selects the initial implementation transport, not an irrevocable public
dependency. TLS/authentication targets and long-term maintenance are reviewed
again before release targets are stabilized.

The pin was moved from `dd8759a42697a845021091cf85baa28530dd78e9` for one
fix: an error raised while a parameterized query executed (for example a lock
timeout) could be parsed from an already overwritten read buffer and abort
the process. The writer-lock integration test exercises that path.

Previous candidates considered were:

Candidates:

- a Zig-native PostgreSQL client such as the local `N283T/pg.zig`
- another maintained Zig-native client
- `libpq`
- a small purpose-built protocol/COPY layer

Evaluation criteria:

- COPY FROM STDIN support
- binary versus text COPY
- cancellation and error recovery
- TLS/authentication requirements
- cross-platform distribution
- maintenance cost
- backpressure and allocator control

The committed integration test is the spike deliverable; a future
comparison should measure zmine's own workload rather than compare libraries
in the abstract.

## D2. Parser surface

**Initial decision:** use a layered pull interface. The tokenizer exposes
streaming lexical values internally, the structural parser emits events, and
the ingestion layer projects loop columns before rows are transformed. This
surface is provisional, but category rejection and non-retaining row handling
are required properties.

Decide whether the first parser exposes:

- low-level tokens,
- structured events,
- category/row callbacks, or
- a combination with layered APIs.

The ingestion path needs category rejection and row streaming. A convenient
materialized document API may exist later but must not dictate the hot path.

## D3. Compression

**Initial decision:** use the Zig standard-library gzip reader behind a
compression-agnostic input interface. Plain and gzip forms share the same
parser; gzip is detected by suffix or magic bytes. The canonical five-entry
corpus, malformed/truncated tests, and end-of-stream validation are the initial
correctness evidence. Revisit only if broader corpus or measurements expose a
correctness or performance problem.

Determine whether Zig standard-library gzip support meets correctness,
streaming, and performance requirements for the supported Zig version. Keep the
reader interface compression-agnostic.

## D4. Configuration format

**Initial decision:** start CLI-first. The provisional commands accept an
explicit input path and standard PostgreSQL environment variables. No legacy
YAML compatibility or implicit configuration discovery is promised. Profiles
and a general persisted configuration format remain open until the schema and
batch-loading requirements are better understood.

Category selection is decided: a file of signed directives, one per line,
applied to a default set and passed explicitly with `--categories`
([`CLI_CONTRACT.md`](CLI_CONTRACT.md#category-selection)). A line format was
chosen over TOML or YAML because the content is a list of names, the manifest
already uses one path per line, and Zig's standard library parses neither.

Manifest operation remains script-first: optional progress is typed JSONL in
manifest order, without elapsed-time or worker-order fields. POSIX cancellation
is observed at safe input boundaries so a load never interrupts its own
transaction. These are provisional CLI behaviors, not a configuration-file
commitment.

Options include a new TOML configuration, compatibility with existing YAML, or
CLI-first configuration. Prefer clarity for a new project over accidental
compatibility, while keeping profiles and category selection easy to audit.

## D5. Default schema

The first provisional data schema contains a block table, four selected
source-record tables (entry, struct, entity, and struct_asym), typed
derived-summary tables, and schema metadata plus import-run/run-block/warning
lifecycle tables. Every selected CIF field stores
an explicit state (`absent`, `present`, `not_applicable`, or `unknown`) alongside
its nullable text value. Record ordinals preserve deterministic source order.

This schema is an integration surface, not the first stable public schema.
Further fields and constraints remain open until real-corpus queries are
reviewed.

Schema version 6 stores the version-5 facts under one naming rule, recorded
in [`POSTGRES_LIFECYCLE.md`](POSTGRES_LIFECYCLE.md#summary-table-and-column-names):
summary tables and columns follow the group and field names already exported
by the Zig summary types and the inspect JSON document. The atom-site summary
and the non-polymer inventory have their own tables, so `zmine_block` holds
only identity and provenance. A committed import run remains the provenance
parent of every live block and retains historical run/block mappings across
replacement. Earlier versions are rejected rather than upgraded: schema
changes are applied by rebuilding the database from its inputs, and no
migration system is planned until rebuilding becomes too slow or the database
holds data that cannot be reproduced. The policy and its revisit conditions
are in [`POSTGRES_LIFECYCLE.md`](POSTGRES_LIFECYCLE.md#schema-changes).

Schema version 12 removed the four source-record tables and their state
columns. Source rows are stored in the tables of the selected categories,
where an absent item, `.`, and `?` are all SQL NULL.

Schema version 21 replaced the summary tables after the summary review with
the owner (2026-11-08, [`STRUCTURE_SUMMARY_CONTRACT.md`](STRUCTURE_SUMMARY_CONTRACT.md)).
Ingest computes only what the database cannot: summaries of `atom_site` and
of the categories excluded from the default set, and the expansion of
assembly operator expressions. They are stored per chain, entity, assembly,
and element. The category inventories that a `count(*)` over a category
table gives are views.

`zmine sync` (schema version 24, [`SYNC.md`](SYNC.md)) was built on
2026-11-09 while the owner was away, on the owner's request for a sync that
non-engineers can follow and that records what changed when. Decided then,
open to review: zmine syncs a database with a local mirror folder and
leaves downloading to `rsync`; a file is compared by path, size, and
modification time, not by content; the beta-archive file wins when both
archives hold an entry; entries loaded from outside the folder are never
removed; and a run that would remove more than a twentieth of the folder's
entries stops unless told otherwise.

Validation reports (schema version 25,
[`VALIDATION_REPORTS.md`](VALIDATION_REPORTS.md)) were added the same night.
Decided then, open to review: the `pdbx_vrpt_*` categories come from
`mmcif_pdbx_vrpt.dic` as a catalog extension and are merged into the
entry's block and schema, not a schema of their own as in Mine; the
default set gains the 25 per-entry, per-model, and per-entity report
categories.

Initial identity decision: a block is identified by its CIF data block name,
compared ASCII case-insensitively, and nothing else. Since schema version 15
that identity is stored as `pdbid`, the name in lower case, which is the
entry key of every table. Since schema version 22 the key is the
four-character PDB ID for both the four-character and the extended
(`pdb_00001abc`) form of a block name, so that an entry from the current
archive and from the wwPDB beta archive is one block; the extended ID is
stored beside it, and `zmine_pdbid` maps either form to the key. The owner
chose on 2026-11-08 to support both forms because users will keep using
the four-character IDs for a long time. `_entry.id` is a stored source
value, and no other identifier normalization is applied. Replacement is
unconditional last-commit-wins, and writers to one schema are serialized. The
details are in [`POSTGRES_LIFECYCLE.md`](POSTGRES_LIFECYCLE.md#block-identity).

Define the minimum useful records before implementing broad schemas. Decide:

- what constitutes the canonical entry identity,
- which source categories are preserved directly,
- which data is derived,
- whether raw `atom_site` is optional or absent initially,
- how missing and unknown CIF values map to SQL,
- how provenance and parse warnings are stored.

## D6. Profile semantics

Initial semantic decision: profiles resolve to a versioned, auditable feature
record and select records, summaries, retention, indexes, and enrichments
without redefining scientific behavior. The current implicit selection is
documented as `core-summary-v6` in
[`PROFILE_CONTRACT.md`](PROFILE_CONTRACT.md). A serialization/config-file
format remains deliberately undecided.

The executable resolver exposes `core-summary-v6` and `chem-v1`; unknown names
fail before file or database access. PostgreSQL schema-version, replacement,
and provenance behavior is recorded in
[`POSTGRES_LIFECYCLE.md`](POSTGRES_LIFECYCLE.md).

Decide whether profiles select:

- source categories,
- target tables,
- derived summaries,
- indexes,
- enrichment modules,
- raw-data retention.

Profiles must be inspectable after database creation so users can tell exactly
what a database contains.

## D7. Chemical model

Before unifying CC-related data into `chem`, write an identity and provenance
model. Defer RDKit and molecular conversion choices until the core ingestion
path is stable. `CHEM_DOMAIN.md` surveys the data and records the direction
decided with the owner on 2026-10-28: one `chem` layout with shared
CCD/PRDCC component tables, and SMILES from `ccd2rdmol` in a separate
Python step rather than in the Zig path. On 2026-11-29 the owner replaced
that step with zchem, their Zig cheminformatics library: the load computes
the SMILES itself, and search uses the zchem PostgreSQL extension instead
of the RDKit cartridge. zmine no longer depends on Python or RDKit for
chemistry.

## D8. Supported Zig version and release targets

Initial decision: Zig 0.16.0 was the development baseline, matching the installed
toolchain and `zsasa`. On 2026-11-26 the baseline moved to Zig 0.17.1, together
with the `N283T/pg.zig` fork that zmine then depended on. macOS ARM64 and Linux x86-64 are represented in the Pixi
lock. Public binary release targets remain undecided.

Choose the Zig version deliberately and align it with sibling ZBioKit projects
where practical. Define initial OS/architecture targets only after the native
dependency strategy is known.

## D9. PostgreSQL integration-test environment

Decision: the default local integration-test path will use PostgreSQL binaries
installed by Pixi and an ephemeral local database cluster, not a container.

Rationale:

- Docker Desktop introduces a VM boundary on macOS and can distort filesystem,
  networking, startup, and performance behavior.
- Pixi already provides a reproducible cross-platform development environment
  for the supported macOS and Linux targets.
- A local temporary cluster keeps PostgreSQL behavior real without making a
  container runtime a test prerequisite.

The test harness should:

- install plain PostgreSQL through the Pixi test/development environment;
- create `PGDATA` and the Unix socket directory below an OS temporary
  directory, never inside the repository;
- use trust authentication only for the isolated ephemeral cluster;
- disable TCP and use a unique Unix socket directory so the fixed internal
  port cannot collide across parallel or stale developer sessions;
- start from `initdb`, create the test database, run integration tests, and stop
  the server through a cleanup trap even after failures;
- create a separate test-only PostgreSQL schema per integration-test group and
  fail closed if it already exists, so direct runs never drop public zmine
  tables;
- expose the generated connection information to tests explicitly; and
- retain logs on failure long enough to diagnose startup or SQL errors.

An explicitly supplied external PostgreSQL connection may remain available for
special environments. Container-based testing may be added as an optional CI
job later, but it is not the canonical developer workflow. This decision is
about the test harness and does not select the production PostgreSQL client or
COPY transport in D1.
