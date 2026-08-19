# Open design decisions

No decision below should be made solely to mimic `pdb-mine-builder`.

## D1. PostgreSQL transport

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

Deliverable: a time-boxed spike loading representative batches, not an abstract
library comparison.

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

Choose the Zig version deliberately and align it with sibling ZBioKit projects
where practical. Define initial OS/architecture targets only after the native
dependency strategy is known.

