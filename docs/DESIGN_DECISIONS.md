# Open design decisions

No decision below should be made solely to mimic `pdb-mine-builder`.

## D1. PostgreSQL transport

Initial decision: use `N283T/pg.zig`, pinned to commit
`dd8759a42697a845021091cf85baa28530dd78e9`, for the first vertical slice.
The focused spike verified:

- PostgreSQL 18 connection over the Pixi test cluster's Unix socket;
- streaming binary `COPY FROM STDIN` for all five initial tables;
- nullable values and the primitive types required by the first schema;
- per-block transactions;
- constraint-error rollback without losing the earlier committed block; and
- reuse of the connection after rollback.

This selects the initial implementation transport, not an irrevocable public
dependency. TLS/authentication targets and long-term maintenance are reviewed
again before release targets are stabilized.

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

The committed integration test is the spike deliverable; future comparisons
must use the benchmark contract rather than an abstract library comparison.

## D2. Parser surface

Decide whether the first parser exposes:

- low-level tokens,
- structured events,
- category/row callbacks, or
- a combination with layered APIs.

The ingestion path needs category rejection and row streaming. A convenient
materialized document API may exist later but must not dictate the hot path.

## D3. Compression

Determine whether Zig standard-library gzip support meets correctness,
streaming, and performance requirements for the supported Zig version. Keep the
reader interface compression-agnostic.

## D4. Configuration format

Options include a new TOML configuration, compatibility with existing YAML, or
CLI-first configuration. Prefer clarity for a new project over accidental
compatibility, while keeping profiles and category selection easy to audit.

## D5. Default schema

The first provisional schema contains five independent tables: block/atom
summary, entry, struct, entity, and struct_asym. Every selected CIF field stores
an explicit state (`absent`, `present`, `not_applicable`, or `unknown`) alongside
its nullable text value. Record ordinals preserve deterministic source order.

This schema is an integration surface, not the first stable public schema.
Further fields and constraints remain open until real-corpus queries are
reviewed.

Define the minimum useful records before implementing broad schemas. Decide:

- what constitutes the canonical entry identity,
- which source categories are preserved directly,
- which data is derived,
- whether raw `atom_site` is optional or absent initially,
- how missing and unknown CIF values map to SQL,
- how provenance and parse warnings are stored.

## D6. Profile semantics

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
path is stable.

## D8. Supported Zig version and release targets

Initial decision: Zig 0.16.0 is the development baseline, matching the installed
toolchain and `zsasa`. macOS ARM64 and Linux x86-64 are represented in the Pixi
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
- avoid a fixed shared port so parallel or stale developer sessions do not
  collide;
- start from `initdb`, create the test database, run integration tests, and stop
  the server through a cleanup trap even after failures;
- expose the generated connection information to tests explicitly; and
- retain logs on failure long enough to diagnose startup or SQL errors.

An explicitly supplied external PostgreSQL connection may remain available for
special environments. Container-based testing may be added as an optional CI
job later, but it is not the canonical developer workflow. This decision is
about the test harness and does not select the production PostgreSQL client or
COPY transport in D1.
