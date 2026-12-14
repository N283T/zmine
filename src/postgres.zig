//! Provisional PostgreSQL sink for the database-free ingest results.
//!
//! zmine's own tables are prefixed `zmine_`. Each selected mmCIF category has
//! a table named after it, created from the catalog, with one column per
//! item. Every table that belongs to a block carries the block key: in an
//! entry layout `pdbid`, the entry key of the data block name
//! (`pdb_id.zig`); in a chem layout `block_id`, the name as written. An entry
//! layout also records each block's extended PDB ID in `zmine_block` and has
//! `zmine_pdbid(text)`, which turns either ID form into the key. Only an entry layout has the summary
//! tables. One parsed input, its
//! provenance, warnings, and every contained block are committed atomically.
//! Block and warning ordinals are zero-based positions in deterministic
//! ingest-result and warning slices.

const std = @import("std");
const pg = @import("pg");
const ingest = @import("ingest.zig");
const profile = @import("profile.zig");
const structure = @import("summary/structure.zig");
const catalog = @import("catalog.zig");
const category_rows = @import("category/rows.zig");
const Selection = @import("category/selection.zig").Selection;
const Layout = profile.Layout;
const molecule = @import("chem/molecule.zig");
const category_value = @import("category/value.zig");
const sifts = @import("sifts.zig");
const dictionary_tables = @import("dictionary_tables.zig");

/// The database layout is provisional, but every installation is explicitly
/// tagged so newer binaries never guess how to write an unknown layout.
pub const schema_version: i64 = 29;

/// Blocks are identified by their key (`ingest.BlockResult.key`). In an
/// entry layout names that differ only in letter case are one block, as CIF
/// block codes are.
pub const ConflictPolicy = enum {
    /// Preserve the existing PostgreSQL uniqueness error on a duplicate block.
    @"error",
    /// Delete and reinsert the block in one transaction.
    replace,
    /// Make the blocks that came from this input's source equal the input,
    /// in one transaction: write new blocks, replace blocks whose stored
    /// rows differ (`zmine_block.content_digest`), leave equal blocks alone,
    /// and delete the source's blocks that the input no longer has. Chem
    /// layout only, where the category rows are everything a block stores.
    sync,
};

pub const ImportProvenance = struct {
    source: []const u8,
    manifest_source: ?[]const u8 = null,
    profile_name: []const u8,
    tool: []const u8,
    tool_version: []const u8,
};

pub const WarningLocation = struct {
    line: usize,
    column: usize,
};

pub const ImportWarning = struct {
    code: []const u8,
    message: []const u8,
    location: ?WarningLocation = null,
    /// The key of the block the warning is about, as
    /// `ingest.BlockResult.key` is; null for the input as a whole.
    key: ?[]const u8 = null,
    /// The mmCIF data name the warning is about, if it is about one.
    data_name: ?[]const u8 = null,
    /// How many times the condition occurred; `location` is the first.
    occurrences: u64 = 1,
};

pub const ImportOptions = struct {
    provenance: ImportProvenance,
    on_conflict: ConflictPolicy = .@"error",
    input_ordinal: ?usize = null,
    first_block_ordinal: usize = 0,
    warnings: []const ImportWarning = &.{},
    /// The categories the results were collected with. It must equal the
    /// selection the schema was created with.
    categories: *const Selection = &Selection.none,
    /// When set, the import also records each block it writes as a change
    /// of this `zmine sync` run, in the same transaction. Entry layout only.
    sync_id: ?i64 = null,
};

pub const ImportReceipt = struct {
    run_id: i64,
    /// Blocks written: every block, except those `sync` left alone.
    blocks_loaded: usize,
    /// Blocks `sync` found equal and left alone.
    blocks_unchanged: usize = 0,
    /// Blocks of the source that `sync` deleted because the input no longer
    /// has them.
    blocks_deleted: usize = 0,
    /// Rows written to `zmine_import_warning` for this run.
    warnings: usize,
};

const create_metadata_sql =
    \\create table zmine_schema_metadata (
    \\    schema_key text primary key check (schema_key = 'zmine'),
    \\    schema_version bigint not null check (schema_version > 0),
    \\    layout text not null check (layout in ('entry', 'chem')),
    \\    categories text not null
    \\)
;

/// Replace each `marker` in `sql` with `replacement`.
fn replaceAll(comptime sql: []const u8, comptime marker: []const u8, comptime replacement: []const u8) []const u8 {
    @setEvalBranchQuota(100_000);
    comptime var out: []const u8 = "";
    comptime var rest: []const u8 = sql;
    inline while (comptime std.mem.indexOf(u8, rest, marker)) |at| {
        out = out ++ rest[0..at] ++ replacement;
        rest = rest[at + marker.len ..];
    }
    return out ++ rest;
}

/// The identifier columns of `zmine_block` after the key, which an entry
/// layout has and a chem layout does not: their definitions and their
/// names, each name preceded by a comma.
const entry_block_id_ddl =
    \\    extended_pdbid text unique check (extended_pdbid ~ '^pdb_[0-9a-z]{8}$'),
    \\    check (extended_pdbid is null or extended_pdbid in (pdbid, 'pdb_0000' || pdbid)),
    \\
;
const entry_block_id_columns = ", extended_pdbid";

/// Replace each `@key@` in `sql` with the block key column of `layout`, and
/// `@block_id_ddl@` and `@block_ids@` with the definitions and names of the
/// other identifier columns of `zmine_block` in that layout.
fn keyed(comptime layout: Layout, comptime sql: []const u8) []const u8 {
    const entry = comptime layout.summarizes();
    const with_key = comptime replaceAll(sql, "@key@", layout.keyColumn());
    const with_ddl = comptime replaceAll(with_key, "@block_id_ddl@", if (entry) entry_block_id_ddl else "");
    return comptime replaceAll(with_ddl, "@block_ids@", if (entry) entry_block_id_columns else "");
}

/// `sql` with the block key column of a layout known only at run time.
fn keyedFor(layout: Layout, comptime sql: []const u8) []const u8 {
    return switch (layout) {
        inline else => |known| comptime keyed(known, sql),
    };
}

// The derived-summary tables and their columns are named after the result
// types and fields of `summary/structure.zig`, which the inspect JSON
// document uses as well (docs/STRUCTURE_SUMMARY_CONTRACT.md).
const lifecycle_head_sql =
    \\create table if not exists zmine_profile (
    \\    profile_id bigint generated always as identity primary key,
    \\    profile_digest text not null unique check (profile_digest ~ '^[0-9a-f]{64}$'),
    \\    profile_name text not null,
    \\    resolved_profile jsonb not null,
    \\    check (jsonb_typeof(resolved_profile) = 'object'),
    \\    check (resolved_profile ? 'name'),
    \\    check (resolved_profile ->> 'name' is not null),
    \\    check (resolved_profile ->> 'name' = profile_name)
    \\);
    \\create table if not exists zmine_import_run (
    \\    run_id bigint generated always as identity primary key,
    \\    source text not null,
    \\    source_path text check (source_path like '/%'),
    \\    source_size bigint check (source_size >= 0),
    \\    source_modified_at timestamptz,
    \\    manifest_source text,
    \\    input_ordinal bigint check (input_ordinal is null or input_ordinal >= 0),
    \\    on_conflict text not null check (on_conflict in ('error', 'replace', 'sync')),
    \\    block_count bigint not null check (block_count >= 0),
    \\    profile_id bigint not null references zmine_profile(profile_id),
    \\    tool text not null,
    \\    tool_version text not null,
    \\    schema_version bigint not null check (schema_version > 0),
    \\    recorded_at timestamptz not null default transaction_timestamp(),
    \\    check ((manifest_source is null) = (input_ordinal is null)),
    \\    check (num_nulls(source_path, source_size, source_modified_at) in (0, 3))
    \\);
    \\create table if not exists zmine_block (
    \\    @key@ text primary key,
    \\@block_id_ddl@    block_name text not null,
    \\    block_ordinal bigint not null check (block_ordinal >= 0),
    \\    content_digest text not null check (content_digest ~ '^[0-9a-f]{64}$'),
    \\    current_run_id bigint not null references zmine_import_run(run_id)
    \\);
    \\create index if not exists zmine_block_current_run_id_idx
    \\    on zmine_block (current_run_id);
;

const summary_schema_sql =
    \\create table if not exists zmine_import_run_file (
    \\    run_id bigint not null references zmine_import_run(run_id) on delete cascade,
    \\    role text not null check (role in ('plus', 'validation')),
    \\    path text not null check (path like '/%'),
    \\    size bigint not null check (size >= 0),
    \\    modified_at timestamptz not null,
    \\    primary key (run_id, role, path)
    \\);
    \\create table if not exists zmine_sync_run (
    \\    sync_id bigint generated always as identity primary key,
    \\    root text not null check (root like '/%'),
    \\    started_at timestamptz not null default clock_timestamp(),
    \\    finished_at timestamptz,
    \\    cancelled boolean not null default false,
    \\    file_count bigint not null check (file_count >= 0),
    \\    unchanged bigint not null check (unchanged >= 0),
    \\    added bigint check (added >= 0),
    \\    updated bigint check (updated >= 0),
    \\    removed bigint check (removed >= 0),
    \\    failed bigint check (failed >= 0),
    \\    compare text not null default 'path,size,time,merged',
    \\    fetch_source text,
    \\    fetched_files bigint check (fetched_files >= 0),
    \\    fetched_bytes bigint check (fetched_bytes >= 0),
    \\    fetch_deleted bigint check (fetch_deleted >= 0),
    \\    check (num_nulls(fetch_source, fetched_files, fetched_bytes, fetch_deleted) in (0, 4)),
    \\    check ((finished_at is null) = (added is null)),
    \\    check (num_nulls(added, updated, removed, failed) in (0, 4))
    \\);
    \\create table if not exists zmine_sync_change (
    \\    sync_id bigint not null references zmine_sync_run(sync_id) on delete cascade,
    \\    pdbid text not null,
    \\    action text not null check (action in ('added', 'updated', 'removed', 'failed')),
    \\    source_path text,
    \\    run_id bigint,
    \\    detail text,
    \\    recorded_at timestamptz not null default clock_timestamp(),
    \\    primary key (sync_id, pdbid),
    \\    check ((run_id is not null) = (action in ('added', 'updated'))),
    \\    check ((detail is not null) = (action = 'failed'))
    \\);
    \\create index if not exists zmine_sync_change_pdbid_idx on zmine_sync_change (pdbid);
    \\create or replace function zmine_pdbid(id text) returns text
    \\language sql immutable strict parallel safe
    \\return case
    \\    when lower(btrim(id)) ~ '^pdb_0000[1-9][0-9a-z]{3}$' then substr(lower(btrim(id)), 9)
    \\    else lower(btrim(id))
    \\end;
    \\create table if not exists zmine_atom_site_summary (
    \\    pdbid text primary key references zmine_block(pdbid) on delete cascade,
    \\    row_count bigint not null check (row_count >= 0),
    \\    model_count bigint check (model_count > 0),
    \\    altloc_id_count bigint not null check (altloc_id_count >= 0),
    \\    altloc_row_count bigint not null check (altloc_row_count between 0 and row_count),
    \\    anisotrop_row_count bigint check (anisotrop_row_count >= 0),
    \\    check ((altloc_id_count > 0) = (altloc_row_count > 0) and altloc_id_count <= altloc_row_count)
    \\);
    \\create table if not exists zmine_chain_summary (
    \\    pdbid text not null references zmine_block(pdbid) on delete cascade,
    \\    label_asym_id text not null,
    \\    auth_asym_id text,
    \\    entity_id text,
    \\    atom_count bigint not null check (atom_count >= 0),
    \\    heavy_atom_count bigint not null check (heavy_atom_count between 0 and atom_count),
    \\    residue_count bigint not null check (residue_count between 0 and atom_count),
    \\    label_seq_id_min bigint,
    \\    label_seq_id_max bigint,
    \\    unobserved_residue_count bigint check (unobserved_residue_count >= 0),
    \\    zero_occupancy_residue_count bigint check (zero_occupancy_residue_count >= 0),
    \\    incomplete_residue_count bigint check (incomplete_residue_count >= 0),
    \\    altloc_atom_count bigint not null check (altloc_atom_count between 0 and atom_count),
    \\    altloc_residue_count bigint not null check (altloc_residue_count between 0 and residue_count),
    \\    partial_occupancy_atom_count bigint not null check (partial_occupancy_atom_count between 0 and atom_count),
    \\    b_iso_mean double precision
    \\        check (b_iso_mean > '-Infinity'::double precision and b_iso_mean < 'Infinity'::double precision),
    \\    trace_only boolean,
    \\    primary key (pdbid, label_asym_id),
    \\    check ((atom_count = 0) = (trace_only is null)),
    \\    check (atom_count > 0 or (auth_asym_id is null and b_iso_mean is null and label_seq_id_min is null)),
    \\    check ((label_seq_id_min is null) = (label_seq_id_max is null)),
    \\    check (label_seq_id_min <= label_seq_id_max),
    \\    check ((unobserved_residue_count is null) = (zero_occupancy_residue_count is null))
    \\);
    \\create table if not exists zmine_entity_summary (
    \\    pdbid text not null references zmine_block(pdbid) on delete cascade,
    \\    entity_id text not null,
    \\    type text,
    \\    sequence_length bigint check (sequence_length > 0),
    \\    microheterogeneous_position_count bigint
    \\        check (microheterogeneous_position_count between 0 and sequence_length),
    \\    chain_count bigint not null check (chain_count >= 0),
    \\    observed_chain_count bigint not null check (observed_chain_count between 0 and chain_count),
    \\    primary key (pdbid, entity_id),
    \\    check ((sequence_length is null) = (microheterogeneous_position_count is null))
    \\);
    \\create table if not exists zmine_assembly_summary (
    \\    pdbid text not null references zmine_block(pdbid) on delete cascade,
    \\    assembly_id text not null,
    \\    oligomeric_count bigint,
    \\    chain_count bigint check (chain_count >= 0),
    \\    polymer_chain_count bigint check (polymer_chain_count between 0 and chain_count),
    \\    atom_count bigint check (atom_count >= 0),
    \\    primary key (pdbid, assembly_id),
    \\    check ((chain_count is null) = (polymer_chain_count is null)),
    \\    check ((chain_count is null) = (atom_count is null))
    \\);
    \\create table if not exists zmine_assembly_entity (
    \\    pdbid text not null,
    \\    assembly_id text not null,
    \\    entity_id text not null,
    \\    copy_count bigint not null check (copy_count > 0),
    \\    primary key (pdbid, assembly_id, entity_id),
    \\    foreign key (pdbid, assembly_id)
    \\        references zmine_assembly_summary (pdbid, assembly_id) on delete cascade
    \\);
    \\create table if not exists zmine_atom_site_element (
    \\    pdbid text not null references zmine_block(pdbid) on delete cascade,
    \\    type_symbol text not null check (type_symbol <> '' and type_symbol = upper(type_symbol)),
    \\    atom_count bigint not null check (atom_count > 0),
    \\    primary key (pdbid, type_symbol)
    \\);
    \\create or replace view zmine_composition_summary as
    \\select pdbid,
    \\    count(*) as entity_count,
    \\    count(*) filter (where lower(type) = 'polymer') as polymer_entity_count,
    \\    count(*) filter (where lower(type) = 'non-polymer') as nonpolymer_entity_count,
    \\    count(*) filter (where lower(type) = 'branched') as branched_entity_count,
    \\    count(*) filter (where lower(type) = 'macrolide') as macrolide_entity_count,
    \\    count(*) filter (where lower(type) = 'water') as water_entity_count,
    \\    sum(chain_count)::bigint as chain_count,
    \\    coalesce(sum(chain_count) filter (where lower(type) = 'polymer'), 0)::bigint as polymer_chain_count,
    \\    coalesce(sum(chain_count) filter (where lower(type) = 'non-polymer'), 0)::bigint as nonpolymer_chain_count,
    \\    coalesce(sum(chain_count) filter (where lower(type) = 'branched'), 0)::bigint as branched_chain_count,
    \\    coalesce(sum(chain_count) filter (where lower(type) = 'macrolide'), 0)::bigint as macrolide_chain_count,
    \\    coalesce(sum(chain_count) filter (where lower(type) = 'water'), 0)::bigint as water_chain_count
    \\from zmine_entity_summary
    \\group by pdbid;
    \\create or replace view zmine_chain_completeness as
    \\select c.pdbid, c.label_asym_id, c.entity_id, c.residue_count, e.sequence_length,
    \\    c.residue_count::double precision / e.sequence_length as completeness
    \\from zmine_chain_summary c
    \\join zmine_entity_summary e on e.pdbid = c.pdbid and e.entity_id = c.entity_id
    \\where e.sequence_length is not null;
;

/// Views over category tables. Each is created with a schema whose selection
/// loads every category it reads, and dropped before the category tables.
const CategoryView = struct {
    name: []const u8,
    categories: []const []const u8,
    sql: []const u8,
};

const category_views = [_]CategoryView{
    .{
        .name = "zmine_struct_conn_summary",
        .categories = &.{"struct_conn"},
        .sql =
        \\create view zmine_struct_conn_summary as
        \\select pdbid,
        \\    count(*) as row_count,
        \\    count(*) filter (where lower(conn_type_id) = 'covale') as covalent_row_count,
        \\    count(*) filter (where lower(conn_type_id) = 'disulf') as disulfide_row_count,
        \\    count(*) filter (where lower(conn_type_id) = 'metalc') as metal_coordination_row_count,
        \\    count(*) filter (where lower(conn_type_id) = 'hydrog') as hydrogen_bond_row_count,
        \\    count(*) filter (
        \\        where conn_type_id is null
        \\            or lower(conn_type_id) not in ('covale', 'disulf', 'metalc', 'hydrog')
        \\    ) as other_or_unreported_type_row_count,
        \\    count(*) filter (where ptnr1_label_asym_id is not null and ptnr2_label_asym_id is not null)
        \\        as complete_pair_row_count,
        \\    count(*) filter (where pdbx_ptnr3_label_asym_id is not null) as partner3_row_count
        \\from struct_conn
        \\group by pdbid
        ,
    },
    .{
        .name = "zmine_struct_conn_edge",
        .categories = &.{"struct_conn"},
        .sql =
        \\create view zmine_struct_conn_edge as
        \\select pdbid,
        \\    case lower(conn_type_id)
        \\        when 'covale' then 'covalent'
        \\        when 'disulf' then 'disulfide'
        \\        when 'metalc' then 'metal_coordination'
        \\        when 'hydrog' then 'hydrogen_bond'
        \\        else 'other_or_unreported'
        \\    end as conn_type,
        \\    least(ptnr1_label_asym_id collate "C", ptnr2_label_asym_id collate "C") as label_asym_id_a,
        \\    greatest(ptnr1_label_asym_id collate "C", ptnr2_label_asym_id collate "C") as label_asym_id_b,
        \\    count(*) as row_count
        \\from struct_conn
        \\where ptnr1_label_asym_id is not null and ptnr2_label_asym_id is not null
        \\group by 1, 2, 3, 4
        ,
    },
    .{
        .name = "zmine_secondary_structure_summary",
        .categories = &.{ "struct_conf", "struct_sheet", "struct_sheet_range", "struct_sheet_order" },
        .sql =
        \\create view zmine_secondary_structure_summary as
        \\select b.pdbid,
        \\    (select count(*) from struct_conf x where x.pdbid = b.pdbid) as struct_conf_row_count,
        \\    (select count(*) from struct_sheet x where x.pdbid = b.pdbid) as struct_sheet_row_count,
        \\    (select count(*) from struct_sheet_range x where x.pdbid = b.pdbid) as struct_sheet_range_row_count,
        \\    (select count(*) from struct_sheet_order x where x.pdbid = b.pdbid) as struct_sheet_order_row_count,
        \\    (select count(*) from struct_sheet_order x where x.pdbid = b.pdbid and lower(x.sense) = 'parallel')
        \\        as struct_sheet_order_parallel_row_count,
        \\    (select count(*) from struct_sheet_order x where x.pdbid = b.pdbid and lower(x.sense) = 'anti-parallel')
        \\        as struct_sheet_order_antiparallel_row_count
        \\from zmine_block b
        ,
    },
};

fn categoryViewsSelected(view: CategoryView, selection: *const Selection) bool {
    for (view.categories) |name| {
        if (!selection.contains(catalog.findCategoryIndex(name).?)) return false;
    }
    return true;
}

const lifecycle_tail_sql =
    \\create or replace view zmine_block_source as
    \\select b.@key@@block_ids@, b.block_name,
    \\    r.source_path, r.source_size, r.source_modified_at,
    \\    r.recorded_at as loaded_at, r.run_id
    \\from zmine_block b
    \\join zmine_import_run r on r.run_id = b.current_run_id;
    \\create table if not exists zmine_import_run_block (
    \\    run_id bigint not null references zmine_import_run(run_id) on delete cascade,
    \\    source_block_ordinal bigint not null check (source_block_ordinal >= 0),
    \\    block_ordinal bigint not null check (block_ordinal >= 0),
    \\    block_name text not null,
    \\    primary key (run_id, source_block_ordinal),
    \\    unique (run_id, block_ordinal)
    \\);
    \\create table if not exists zmine_import_warning (
    \\    run_id bigint not null references zmine_import_run(run_id) on delete cascade,
    \\    ordinal bigint not null check (ordinal >= 0),
    \\    code text not null,
    \\    message text not null,
    \\    @key@ text,
    \\    data_name text,
    \\    occurrences bigint not null check (occurrences >= 1),
    \\    line_number bigint,
    \\    column_number bigint,
    \\    primary key (run_id, ordinal),
    \\    check (
    \\        (line_number is null and column_number is null)
    \\        or (line_number is not null and column_number is not null
    \\            and line_number >= 1 and column_number >= 1)
    \\    )
    \\);
;

/// The molecule of every component block, written with the block and
/// deleted with it: the canonical SMILES zchem builds from the block's
/// atoms and bonds (`chem/molecule.zig`), what its lenient reading accepted
/// in `warnings`, named as zchem's `mol_warnings` names them, and in `error`
/// why there is no SMILES. Every block with a SMILES has a row of
/// descriptors in `zmine_chem_descriptor`, computed from the same molecule;
/// a real zchem could not compute is null. `lipinski_violations` counts the
/// rule-of-five limits a component exceeds (`docs/CHEM_DOMAIN.md`).
const chem_schema_sql =
    \\create table if not exists zmine_chem_smiles (
    \\    block_id text primary key,
    \\    comp_id text,
    \\    canonical_smiles text,
    \\    warnings text[] not null,
    \\    error text,
    \\    check ((canonical_smiles is null) = (error is not null))
    \\);
    \\create index if not exists zmine_chem_smiles_comp_id_idx on zmine_chem_smiles (comp_id);
    \\create table if not exists zmine_chem_descriptor (
    \\    block_id text primary key,
    \\    comp_id text,
    \\    formula text not null,
    \\    mol_weight double precision,
    \\    exact_mass double precision,
    \\    formal_charge integer not null,
    \\    heavy_atoms integer not null,
    \\    heteroatoms integer not null,
    \\    rings integer not null,
    \\    aromatic_rings integer not null,
    \\    rotatable_bonds integer not null,
    \\    h_bond_donors integer not null,
    \\    h_bond_acceptors integer not null,
    \\    lipinski_donors integer not null,
    \\    lipinski_acceptors integer not null,
    \\    tpsa double precision,
    \\    logp double precision,
    \\    molar_refractivity double precision,
    \\    fraction_csp3 double precision,
    \\    stereocenters integer not null,
    \\    unspecified_stereocenters integer not null,
    \\    qed double precision,
    \\    sa_score double precision,
    \\    lipinski_violations integer generated always as (
    \\        (mol_weight > 500)::integer + (logp > 5)::integer
    \\        + (lipinski_donors > 5)::integer + (lipinski_acceptors > 10)::integer
    \\    ) stored
    \\);
    \\create index if not exists zmine_chem_descriptor_comp_id_idx on zmine_chem_descriptor (comp_id);
;

/// The zmine tables of a layout; the category tables are created apart.
fn schemaSql(comptime layout: Layout) []const u8 {
    return comptime keyed(layout, lifecycle_head_sql) ++
        (if (layout.summarizes()) summary_schema_sql else chem_schema_sql) ++
        keyed(layout, lifecycle_tail_sql);
}

/// One row per set of auxiliary objects: objects that depend on nothing a
/// load writes, so that they are replaced in place when the statements that
/// make them change, rather than by a rebuild. `dictionary` is the
/// dictionary tables and the comments on the category tables.
const auxiliary_sql =
    \\create table if not exists zmine_auxiliary (
    \\    auxiliary_key text primary key check (auxiliary_key in ('dictionary')),
    \\    digest text not null check (digest ~ '^[0-9a-f]{64}$')
    \\);
    \\
;

pub fn schemaSqlFor(layout: Layout) []const u8 {
    return switch (layout) {
        inline else => |known| comptime schemaSql(known),
    };
}

pub const drop_schema_sql = dictionary_tables.drop_sql ++
    \\drop table if exists zmine_auxiliary;
    \\drop table if exists zmine_chem_mol;
    \\drop table if exists zmine_chem_descriptor;
    \\drop table if exists zmine_chem_smiles;
    \\drop view if exists zmine_block_source;
    \\drop table if exists zmine_import_warning;
    \\drop table if exists zmine_import_run_block;
    \\drop view if exists zmine_chain_completeness;
    \\drop view if exists zmine_composition_summary;
    \\drop table if exists zmine_import_run_file;
    \\drop table if exists zmine_sync_change;
    \\drop table if exists zmine_sync_run;
    \\drop table if exists zmine_atom_site_element;
    \\drop table if exists zmine_assembly_entity;
    \\drop table if exists zmine_assembly_summary;
    \\drop table if exists zmine_entity_summary;
    \\drop table if exists zmine_chain_summary;
    \\drop table if exists zmine_atom_site_summary;
    \\drop table if exists zmine_block;
    \\drop function if exists zmine_pdbid(text);
    \\drop table if exists zmine_import_run;
    \\drop table if exists zmine_profile;
    \\drop table if exists zmine_schema_metadata;
;

const copy_block_sql =
    \\copy zmine_block (
    \\    @key@@block_ids@, block_name, block_ordinal, content_digest, current_run_id
    \\) from stdin binary
;

const copy_atom_site_summary_sql =
    \\copy zmine_atom_site_summary (
    \\    pdbid, row_count, model_count, altloc_id_count, altloc_row_count,
    \\    anisotrop_row_count
    \\) from stdin binary
;

const copy_chain_summary_sql =
    \\copy zmine_chain_summary (
    \\    pdbid, label_asym_id, auth_asym_id, entity_id, atom_count,
    \\    heavy_atom_count, residue_count, label_seq_id_min, label_seq_id_max,
    \\    unobserved_residue_count, zero_occupancy_residue_count,
    \\    incomplete_residue_count, altloc_atom_count, altloc_residue_count,
    \\    partial_occupancy_atom_count, b_iso_mean, trace_only
    \\) from stdin binary
;

const copy_entity_summary_sql =
    \\copy zmine_entity_summary (
    \\    pdbid, entity_id, type, sequence_length,
    \\    microheterogeneous_position_count, chain_count, observed_chain_count
    \\) from stdin binary
;

const copy_assembly_summary_sql =
    \\copy zmine_assembly_summary (
    \\    pdbid, assembly_id, oligomeric_count, chain_count,
    \\    polymer_chain_count, atom_count
    \\) from stdin binary
;

const copy_assembly_entity_sql =
    \\copy zmine_assembly_entity (
    \\    pdbid, assembly_id, entity_id, copy_count
    \\) from stdin binary
;

const copy_atom_site_element_sql =
    \\copy zmine_atom_site_element (
    \\    pdbid, type_symbol, atom_count
    \\) from stdin binary
;

const copy_import_warning_sql =
    \\copy zmine_import_warning (
    \\    run_id, ordinal, code, message, @key@, data_name, occurrences,
    \\    line_number, column_number
    \\) from stdin binary
;

const copy_import_run_block_sql =
    \\copy zmine_import_run_block (
    \\    run_id, source_block_ordinal, block_ordinal, block_name
    \\) from stdin binary
;

/// Create the zmine tables of `layout` and one table per selected category,
/// or verify that an existing schema has this version, this layout, and
/// exactly this selection. The layout and selection of a schema are fixed
/// when it is created; a category table is never added to or adopted into an
/// existing schema.
pub fn createSchema(conn: *pg.Conn, layout: Layout, selection: *const Selection) !void {
    const allocator = std.heap.page_allocator;
    const categories = try selection.textAlloc(allocator);
    defer allocator.free(categories);

    try conn.begin();
    errdefer conn.rollback() catch {};

    try pinTargetSchema(conn);
    const state = try inspectSchemaState(conn, layout, categories, selection.count());
    if (state.has_metadata) {
        try requireSchema(conn, layout, categories);
        if (!state.has_all_data_tables) return error.IncompleteSchema;
        _ = try conn.exec(schemaSqlFor(layout), .{});
        _ = try refreshDictionary(conn, selection, .existing);
    } else {
        // Refuse to assign a version to an unversioned/partially-known layout.
        // A migration must make that decision explicitly.
        if (state.has_any_data_tables) return error.SchemaVersionMissing;
        _ = try conn.exec(create_metadata_sql, .{});
        _ = try conn.exec(
            "insert into zmine_schema_metadata (schema_key, schema_version, layout, categories) values ('zmine', $1, $2, $3)",
            .{ schema_version, @as([]const u8, @tagName(layout)), @as([]const u8, categories) },
        );
        try requireSchema(conn, layout, categories);
        _ = try conn.exec(schemaSqlFor(layout), .{});
        // A plain `create table` fails if the target schema already has a
        // relation named like a selected category.
        const ddl = try categoryTablesSqlAlloc(allocator, layout, selection);
        defer allocator.free(ddl);
        if (ddl.len != 0) _ = try conn.exec(ddl, .{});
        _ = try refreshDictionary(conn, selection, .new);
        if (layout.summarizes()) for (category_views) |view| {
            if (categoryViewsSelected(view, selection)) _ = try conn.exec(view.sql, .{});
        };
        if (layout == .chem and selection.contains(catalog.findCategoryIndex("pdbx_reference_molecule").?) and
            selection.contains(catalog.findCategoryIndex("chem_comp").?))
        {
            _ = try conn.exec(prd_component_view_sql, .{});
            _ = try conn.exec(compound_view_sql, .{});
        }
    }
    try conn.commit();
}

/// Write the dictionary tables and the comments on the category tables
/// unless the schema already has the ones this executable writes, which the
/// digest in `zmine_auxiliary` tells. In an existing schema the old tables
/// and comments are removed first. Returns whether anything was written. The
/// caller holds the lock on the schema metadata row.
pub fn refreshDictionary(conn: *pg.Conn, selection: *const Selection, schema: enum { new, existing }) !bool {
    const allocator = std.heap.page_allocator;
    const fill = try dictionary_tables.fillSqlAlloc(allocator, selection);
    defer allocator.free(fill);
    const digest = dictionary_tables.digest(fill);

    _ = try conn.exec(auxiliary_sql, .{});
    if (schema == .existing) {
        var result = try conn.query(
            "select digest = $1::text from zmine_auxiliary where auxiliary_key = 'dictionary'",
            .{@as([]const u8, &digest)},
        );
        defer result.deinit();
        var current = false;
        if (try result.next()) |row| current = try row.get(bool, 0);
        if (try result.next() != null) return error.InvalidSchemaState;
        if (current) return false;
        _ = try conn.exec(dictionary_tables.drop_sql, .{});
        const clear = try dictionary_tables.clearCommentsSqlAlloc(allocator, selection);
        defer allocator.free(clear);
        if (clear.len != 0) _ = try conn.exec(clear, .{});
    }
    _ = try conn.exec(dictionary_tables.schema_sql, .{});
    _ = try conn.exec(fill, .{});
    _ = try conn.exec(
        \\insert into zmine_auxiliary (auxiliary_key, digest) values ('dictionary', $1)
        \\on conflict (auxiliary_key) do update set digest = excluded.digest
    , .{@as([]const u8, &digest)});
    return true;
}

/// Make `name` the target schema of every later statement on `conn`,
/// creating it if it does not exist. The name is quoted by the server, so it
/// may be any identifier.
pub fn useSchema(conn: *pg.Conn, name: []const u8) !void {
    const allocator = std.heap.page_allocator;
    var statements: [2][]u8 = undefined;
    {
        var result = try conn.query(
            \\select
            \\    pg_catalog.format('create schema if not exists %I', $1::text),
            \\    pg_catalog.format('set search_path to %I', $1::text)
        , .{name});
        defer result.deinit();
        const row = (try result.next()) orelse return error.MissingTargetSchema;
        statements[0] = try allocator.dupe(u8, try row.get([]const u8, 0));
        errdefer allocator.free(statements[0]);
        statements[1] = try allocator.dupe(u8, try row.get([]const u8, 1));
        if (try result.next() != null) return error.InvalidTargetSchema;
    }
    defer for (statements) |statement| allocator.free(statement);
    for (statements) |statement| _ = try conn.exec(statement, .{});
}

/// Start replacing the SIFTS tables of the target schema: drop every table
/// a SIFTS flat file can fill, and the record of the files they came from,
/// so that only the files of this import remain. The transaction stays open
/// for `importSiftsTable` and is ended by `commitSiftsImport`.
pub fn beginSiftsImport(conn: *pg.Conn) !void {
    try conn.begin();
    errdefer conn.rollback() catch {};
    try pinTargetSchema(conn);
    for (sifts.tables) |table| {
        var buffer: [128]u8 = undefined;
        const sql = std.fmt.bufPrint(&buffer, "drop table if exists {s}", .{table.name}) catch unreachable;
        _ = try conn.exec(sql, .{});
    }
    _ = try conn.exec("drop table if exists zmine_sifts_source", .{});
    _ = try conn.exec(
        \\create table zmine_sifts_source (
        \\    table_name text primary key,
        \\    source text not null,
        \\    comment text not null,
        \\    row_count bigint not null,
        \\    imported_at timestamptz not null default pg_catalog.now()
        \\)
    , .{});
}

/// Create one SIFTS table and fill it from `stream`, a file positioned at
/// its start. Returns the row count. A malformed file is reported as
/// `error.InvalidSifts` with the details left in `stream.failure`.
pub fn importSiftsTable(conn: *pg.Conn, source: []const u8, stream: *sifts.Stream) !u64 {
    const allocator = std.heap.page_allocator;
    const comment = try stream.readHeader(allocator);
    defer allocator.free(comment);
    const table = stream.table;

    const create_sql = try sifts.createSqlAlloc(allocator, table);
    defer allocator.free(create_sql);
    _ = try conn.exec(create_sql, .{});

    const copy_sql = try sifts.copySqlAlloc(allocator, table);
    defer allocator.free(copy_sql);
    var copy = try conn.copyIn(copy_sql, .{});
    defer copy.deinit();
    var tuples: std.ArrayListUnmanaged(u8) = .empty;
    defer tuples.deinit(allocator);
    while (true) {
        tuples.clearRetainingCapacity();
        if (try stream.readRows(allocator, &tuples, sifts_batch_bytes) == 0) break;
        try copy.writeTuples(tuples.items);
    }
    const copied = try copy.finish();
    if (copied != try toI64(stream.rows)) return error.UnexpectedCopyRowCount;

    const index_sql = try sifts.indexSqlAlloc(allocator, table);
    defer allocator.free(index_sql);
    var statements = std.mem.splitScalar(u8, index_sql, '\n');
    while (statements.next()) |statement| {
        if (statement.len != 0) _ = try conn.exec(statement, .{});
    }
    _ = try conn.exec(
        \\insert into zmine_sifts_source (table_name, source, comment, row_count)
        \\values ($1, $2, $3, $4)
    , .{ table.name, source, comment, copied });
    return stream.rows;
}

pub fn commitSiftsImport(conn: *pg.Conn) !void {
    try conn.commit();
}

/// Encoded rows sent to the database at a time.
const sifts_batch_bytes = 1024 * 1024;

/// Make `zmine_chem_mol` equal to the SMILES of a chem schema when the
/// zchem extension is installed in the database, in one transaction: one
/// `mol` and Morgan fingerprint per SMILES, each with a GiST index for
/// substructure and similarity search. Rows whose block or SMILES is gone
/// are deleted and missing ones added, so a call after a load touches only
/// what the load changed, and the first call after the extension is
/// installed builds everything. The extension's schema is named explicitly
/// because the sink's search path holds only the target schema. Returns the
/// row count, or null without the extension.
pub fn refreshMolecules(conn: *pg.Conn) !?usize {
    try conn.begin();
    errdefer conn.rollback() catch {};
    try pinTargetSchema(conn);
    try requireSchema(conn, .chem, null);

    const allocator = std.heap.page_allocator;
    const maybe_sql: ?[]u8 = blk: {
        var result = try conn.query(
            \\select pg_catalog.format($1, pg_catalog.quote_ident(n.nspname))
            \\from pg_catalog.pg_extension e
            \\join pg_catalog.pg_namespace n on n.oid = e.extnamespace
            \\where e.extname = 'zchem'
        , .{@as([]const u8, molecule_table_sql)});
        defer result.deinit();
        const row = (try result.next()) orelse break :blk null;
        const text = try allocator.dupe(u8, try row.get([]const u8, 0));
        if (try result.next() != null) {
            allocator.free(text);
            return error.InvalidSchemaState;
        }
        break :blk text;
    };
    const sql = maybe_sql orelse {
        try conn.commit();
        return null;
    };
    defer allocator.free(sql);
    _ = try conn.exec(sql, .{});
    const molecules: usize = blk: {
        var count = try conn.query("select count(*)::int8 from zmine_chem_mol", .{});
        defer count.deinit();
        const row = (try count.next()) orelse return error.MissingSchemaState;
        const value: usize = @intCast(try row.get(i64, 0));
        if (try count.next() != null) return error.InvalidSchemaState;
        break :blk value;
    };
    try conn.commit();
    return molecules;
}

/// `%1$s` is the extension's quoted schema name.
const molecule_table_sql =
    \\create table if not exists zmine_chem_mol (
    \\    block_id text primary key,
    \\    comp_id text,
    \\    canonical_smiles text not null,
    \\    mol %1$s.mol not null,
    \\    morgan_fp %1$s.bfp not null
    \\);
    \\create index if not exists zmine_chem_mol_mol_idx on zmine_chem_mol using gist (mol);
    \\create index if not exists zmine_chem_mol_morgan_fp_idx on zmine_chem_mol using gist (morgan_fp);
    \\create index if not exists zmine_chem_mol_comp_id_idx on zmine_chem_mol (comp_id);
    \\delete from zmine_chem_mol m
    \\where not exists (
    \\    select 1 from zmine_chem_smiles s
    \\    where s.block_id = m.block_id
    \\        and s.canonical_smiles = m.canonical_smiles
    \\        and s.comp_id is not distinct from m.comp_id
    \\);
    \\insert into zmine_chem_mol (block_id, comp_id, canonical_smiles, mol, morgan_fp)
    \\select block_id, comp_id, canonical_smiles, mol, %1$s.morganbv_fp(mol)
    \\from (
    \\    select s.block_id, s.comp_id, s.canonical_smiles,
    \\        %1$s.try_mol_from_smiles(s.canonical_smiles) as mol
    \\    from zmine_chem_smiles s
    \\    where s.canonical_smiles is not null
    \\        and not exists (select 1 from zmine_chem_mol m where m.block_id = s.block_id)
    \\) as parsed
    \\where mol is not null;
;

/// Drop the zmine tables and the category tables the schema was created with.
pub fn dropSchema(conn: *pg.Conn) !void {
    const allocator = std.heap.page_allocator;
    try conn.begin();
    errdefer conn.rollback() catch {};

    try pinTargetSchema(conn);
    try requireSchema(conn, null, null);
    const drop_categories = blk: {
        var result = try conn.query("select categories from zmine_schema_metadata where schema_key = 'zmine'", .{});
        defer result.deinit();
        const row = (try result.next()) orelse return error.SchemaVersionMissing;
        const sql = try dropCategoryTablesSqlAlloc(allocator, try row.get([]const u8, 0));
        errdefer allocator.free(sql);
        if (try result.next() != null) return error.InvalidSchemaMetadata;
        break :blk sql;
    };
    defer allocator.free(drop_categories);
    // The views depend on category tables, so they go first.
    _ = try conn.exec("drop view if exists zmine_compound", .{});
    _ = try conn.exec("drop view if exists zmine_prd_component", .{});
    for (category_views) |view| {
        var buffer: [128]u8 = undefined;
        const sql = std.fmt.bufPrint(&buffer, "drop view if exists {s}", .{view.name}) catch unreachable;
        _ = try conn.exec(sql, .{});
    }
    if (drop_categories.len != 0) _ = try conn.exec(drop_categories, .{});
    _ = try conn.exec(drop_schema_sql, .{});
    try conn.commit();
}

/// Maps every PRD to the component ids that define it: the PRDCC component,
/// whose `chem_comp.id` is the PRD id, for polymer and branched PRDs, and
/// the CCD component a single-molecule PRD names. A PRD with both has a row
/// for each. Created in a chem layout that loads both categories, with an
/// index on `chem_comp.id`, which the primary key `(block_id, id)` does not
/// serve and the PRDCC join and compound lookups need.
const prd_component_view_sql =
    \\create index chem_comp_id_idx on chem_comp (id);
    \\create view zmine_prd_component as
    \\select m.prd_id, c.id as comp_id, 'prdcc'::text as via
    \\from pdbx_reference_molecule m
    \\join chem_comp c on c.id = m.prd_id
    \\union all
    \\select m.prd_id, m.chem_comp_id, 'ccd'::text
    \\from pdbx_reference_molecule m
    \\where m.chem_comp_id is not null
;

/// One row per compound across the CCD and BIRD: every CCD component, and
/// every PRD whatever defines it. `comp_ids` are the component definitions,
/// the PRDCC one first; a PRD's SMILES is that of its first definition that
/// has one. A CCD component that defines a single-molecule PRD has a row of
/// its own as well. Created with `zmine_prd_component`.
const compound_view_sql =
    \\create view zmine_compound as
    \\select c.id as compound_id, 'ccd'::text as source, c.name, c.formula,
    \\    s.canonical_smiles, array[c.id] as comp_ids
    \\from chem_comp c
    \\left join zmine_chem_smiles s on s.block_id = c.block_id
    \\where not exists (select 1 from pdbx_reference_molecule r where r.prd_id = c.id)
    \\union all
    \\select r.prd_id, 'prd'::text, r.name, r.formula,
    \\    (
    \\        select s.canonical_smiles
    \\        from zmine_prd_component p
    \\        join zmine_chem_smiles s on s.comp_id = p.comp_id
    \\        where p.prd_id = r.prd_id
    \\        order by p.via = 'prdcc' desc
    \\        limit 1
    \\    ),
    \\    array(
    \\        select p.comp_id from zmine_prd_component p
    \\        where p.prd_id = r.prd_id
    \\        order by p.via = 'prdcc' desc, p.comp_id
    \\    )
    \\from pdbx_reference_molecule r
;

/// Categories of a chem layout whose dictionary key the reference data
/// breaks. In the CCD of 2026-02-28 the components `3PX` and `TH5` have audit
/// dates the `date` type rejects (`2011-4-27`, `11-03-24`); stored as NULL,
/// they leave the key `(comp_id, date, action_type)` incomplete.
const chem_unkeyed_categories = [_][]const u8{"pdbx_chem_comp_audit"};

/// Whether a category table gets the dictionary key as its primary key, or
/// only an index on the block key.
fn hasPrimaryKey(layout: Layout, category: *const catalog.Category) bool {
    if (!category.keyIsIndexable()) return false;
    if (layout == .chem) {
        for (chem_unkeyed_categories) |name| {
            if (std.mem.eql(u8, category.name, name)) return false;
        }
    }
    return true;
}

/// DDL for the tables of the selected categories. Every identifier comes
/// from the catalog and matches `[a-z0-9_]+`; all are quoted because a few
/// are reserved words.
///
/// A table's primary key is the block key column of the layout plus the
/// dictionary's category key, which every entry of the PDB archive
/// satisfies. A category whose key cannot be indexed, or that the
/// reference data of a chem layout breaks, has a plain index on the block key
/// instead.
///
/// The block key deliberately has no foreign key to `zmine_block`. The check it
/// adds to every inserted row doubled the load time of a 2,000-entry sample
/// with every category selected. Rows are only written together with their
/// block, and `deleteBlock` removes them with it.
pub fn categoryTablesSqlAlloc(
    allocator: std.mem.Allocator,
    layout: Layout,
    selection: *const Selection,
) ![]u8 {
    var sql: std.Io.Writer.Allocating = .init(allocator);
    defer sql.deinit();
    const writer = &sql.writer;
    const key = layout.keyColumn();
    for (catalog.categories, 0..) |category, index| {
        if (!selection.contains(index)) continue;
        writer.print(
            "create table \"{s}\" (\n    {s} text not null",
            .{ category.name, key },
        ) catch return error.OutOfMemory;
        for (category.items) |*item| {
            writer.print(",\n    \"{s}\" {s}", .{ item.storedColumn(), item.column_type.pgName() }) catch
                return error.OutOfMemory;
        }
        if (hasPrimaryKey(layout, &category)) {
            // The dictionary's category key, within one block. Its index also
            // serves lookups by block, so the table needs no other.
            writer.print(",\n    primary key ({s}", .{key}) catch return error.OutOfMemory;
            for (category.keys) |column| {
                const item = category.items[category.findColumn(column).?];
                writer.print(", \"{s}\"", .{item.storedColumn()}) catch return error.OutOfMemory;
            }
            writer.writeAll(")\n);\n") catch return error.OutOfMemory;
        } else {
            writer.print(
                "\n);\ncreate index on \"{s}\" ({s});\n",
                .{ category.name, key },
            ) catch return error.OutOfMemory;
        }
    }
    return sql.toOwnedSlice();
}

/// `drop table` statements for a stored selection text. A name that is not
/// a catalog category in its stored spelling is refused, so that nothing
/// from the database is ever spliced into SQL.
fn dropCategoryTablesSqlAlloc(allocator: std.mem.Allocator, categories: []const u8) ![]u8 {
    var sql: std.Io.Writer.Allocating = .init(allocator);
    defer sql.deinit();
    if (categories.len != 0) {
        var names = std.mem.splitScalar(u8, categories, ',');
        while (names.next()) |name| {
            const index = catalog.findCategoryIndex(name) orelse return error.InvalidSchemaMetadata;
            if (!std.mem.eql(u8, catalog.categories[index].name, name)) return error.InvalidSchemaMetadata;
            sql.writer.print("drop table if exists \"{s}\";\n", .{name}) catch return error.OutOfMemory;
        }
    }
    return sql.toOwnedSlice();
}

/// Room for the longest `copy` statement a category table can need.
const max_copy_sql_bytes = 8 * 1024;

fn categoryCopySql(buffer: []u8, layout: Layout, table: *const category_rows.Table) ![]const u8 {
    const category = catalog.categories[table.category];
    var writer: std.Io.Writer = .fixed(buffer);
    try writer.print("copy \"{s}\" ({s}", .{ category.name, layout.keyColumn() });
    for (table.items) |item| try writer.print(", \"{s}\"", .{category.items[item].storedColumn()});
    try writer.writeAll(") from stdin binary");
    return writer.buffered();
}

/// Send tuples that are already in binary COPY layout. Their column types
/// are only known at run time, so the COPY is opened without any.
fn copyTuples(conn: *pg.Conn, sql: []const u8, bytes: []const u8, row_count: u64) !void {
    var copy = try conn.copyIn(sql, .{});
    defer copy.deinit();
    try copy.writeTuples(bytes);
    try expectCopied(row_count, try copy.finish());
}

/// One COPY per category table and column list for all written blocks. A
/// block stores only the items it has, so the blocks of one table can need
/// different column lists.
fn copyCategoryTables(conn: *pg.Conn, layout: Layout, inputs: []const Written) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var groups: std.StringArrayHashMapUnmanaged(std.ArrayListUnmanaged(*const category_rows.Table)) = .empty;
    var buffer: [max_copy_sql_bytes]u8 = undefined;
    var blocks: WrittenBlocks = .{ .inputs = inputs };
    while (try blocks.next()) |written| {
        for (written.block.categories.tables) |*table| {
            if (table.row_count == 0) continue;
            const sql = categoryCopySql(&buffer, layout, table) catch return error.CopyStatementTooLong;
            const group = try groups.getOrPut(allocator, sql);
            if (!group.found_existing) {
                group.key_ptr.* = try allocator.dupe(u8, sql);
                group.value_ptr.* = .empty;
            }
            try group.value_ptr.append(allocator, table);
        }
    }
    for (groups.keys(), groups.values()) |sql, tables| {
        var copy = try conn.copyIn(sql, .{});
        defer copy.deinit();
        var rows: u64 = 0;
        for (tables.items) |table| {
            try copy.writeTuples(table.bytes);
            rows += table.row_count;
        }
        try expectCopied(rows, try copy.finish());
    }
}

/// An input that a transaction writes, with the run that records it.
const Written = struct {
    results: *const ingest.Results,
    run_id: i64,
    first_block_ordinal: usize,
    /// One flag per block; null writes every block.
    write: ?[]const bool = null,
};

const WrittenBlock = struct {
    block: *const ingest.BlockResult,
    run_id: i64,
    block_ordinal: usize,
};

/// The blocks to write of several inputs, in input and block order.
const WrittenBlocks = struct {
    inputs: []const Written,
    input: usize = 0,
    block: usize = 0,

    fn next(self: *WrittenBlocks) !?WrittenBlock {
        while (self.input < self.inputs.len) {
            const written = &self.inputs[self.input];
            if (self.block == written.results.blocks.len) {
                self.input += 1;
                self.block = 0;
                continue;
            }
            const index = self.block;
            self.block += 1;
            if (written.write) |flags| if (!flags[index]) continue;
            return .{
                .block = &written.results.blocks[index],
                .run_id = written.run_id,
                .block_ordinal = std.math.add(usize, written.first_block_ordinal, index) catch
                    return error.ValueOutOfRange,
            };
        }
        return null;
    }
};

/// A COPY that is opened at its first row, so that a table without rows
/// costs no round trip. Only one COPY can be open on a connection, so each
/// is finished before the next one gets a row.
fn LazyCopy(comptime column_types: anytype) type {
    return struct {
        conn: *pg.Conn,
        sql: []const u8,
        copy: ?pg.CopyIn(column_types) = null,
        rows: usize = 0,

        const Self = @This();

        fn writeRow(self: *Self, values: anytype) !void {
            if (self.copy == null) self.copy = try self.conn.copyIn(self.sql, column_types);
            try self.copy.?.writeRow(values);
            self.rows += 1;
        }

        fn finish(self: *Self) !void {
            if (self.copy) |*copy| try expectCopied(self.rows, try copy.finish());
        }

        fn deinit(self: *Self) void {
            if (self.copy) |*copy| copy.deinit();
        }
    };
}

fn lazyCopy(conn: *pg.Conn, sql: []const u8, comptime column_types: anytype) LazyCopy(column_types) {
    return .{ .conn = conn, .sql = sql };
}

/// Write the blocks, summaries, category rows, molecules, and run-block
/// mappings of some inputs whose runs exist, with one COPY per table.
fn writeInputs(conn: *pg.Conn, layout: Layout, inputs: []const Written) !void {
    try copyBlocks(conn, layout, inputs);
    if (layout.summarizes()) try copySummaries(conn, inputs);
    try copyCategoryTables(conn, layout, inputs);
    if (layout == .chem) try copyMolecules(conn, inputs);
    try copyImportRunBlocks(conn, inputs);
}

fn insertRunFiles(conn: *pg.Conn, layout: Layout, run_id: i64, results: *const ingest.Results) !void {
    for (results.extra_files) |extra| {
        if (layout != .entry) return error.ExtraFilesRequireEntryLayout;
        _ = try conn.exec(
            \\insert into zmine_import_run_file (run_id, role, path, size, modified_at)
            \\values ($1, $2, $3, $4, timestamptz 'epoch' + $5::bigint * interval '1 microsecond')
        , .{
            run_id,
            @as([]const u8, @tagName(extra.role)),
            @as([]const u8, extra.path),
            try toI64(extra.size),
            try microseconds(extra.modified_ns),
        });
    }
}

pub const BatchInput = struct {
    results: *const ingest.Results,
    options: ImportOptions,
};

/// Commit several parsed inputs in one transaction, each with its own
/// import run, provenance, and warnings, as `importResults` records them.
/// Rows of one table are sent in one COPY and replaced blocks are deleted
/// in one statement per table, which is what makes this faster than a
/// transaction per input. The batch is atomic as a whole: on a failure
/// nothing of it is committed, and the caller can retry the inputs one by
/// one to find out which failed. A block key that two inputs of a batch
/// share also fails the batch. Every input must use the same profile and
/// selection and the `error` or `replace` policy without a sync log.
pub fn importBatch(
    conn: *pg.Conn,
    inputs: []const BatchInput,
    receipts: []ImportReceipt,
) !void {
    std.debug.assert(inputs.len != 0 and inputs.len == receipts.len);
    const shared = inputs[0].options;
    for (inputs) |batch_input| {
        const options = batch_input.options;
        if (options.on_conflict == .sync or options.sync_id != null) return error.BatchRequiresLoadPolicy;
        if (options.on_conflict != shared.on_conflict or
            options.categories != shared.categories or
            !std.mem.eql(u8, options.provenance.profile_name, shared.provenance.profile_name))
            return error.BatchMixesOptions;
    }
    const resolved_profile_json = try profile.canonicalJsonAlloc(
        std.heap.page_allocator,
        shared.provenance.profile_name,
        shared.categories,
    );
    defer std.heap.page_allocator.free(resolved_profile_json);
    const categories = try shared.categories.textAlloc(std.heap.page_allocator);
    defer std.heap.page_allocator.free(categories);
    const layout = (try profile.resolve(shared.provenance.profile_name)).layout;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const written = try arena.allocator().alloc(Written, inputs.len);
    const warning_sources = try arena.allocator().alloc(WarningSource, inputs.len);
    var doomed: std.ArrayListUnmanaged([]const u8) = .empty;

    try conn.begin();
    errdefer conn.rollback() catch {};
    try pinTargetSchema(conn);
    try requireSchema(conn, layout, categories);
    for (inputs, written, warning_sources, receipts) |batch_input, *write, *warning_source, *receipt| {
        const results = batch_input.results;
        const run_id = try insertImportRun(conn, batch_input.options, results.file, resolved_profile_json, results.blocks.len);
        try insertRunFiles(conn, layout, run_id, results);
        write.* = .{ .results = results, .run_id = run_id, .first_block_ordinal = batch_input.options.first_block_ordinal };
        warning_source.* = .{ .run_id = run_id, .warnings = batch_input.options.warnings, .results = results };
        receipt.* = .{
            .run_id = run_id,
            .blocks_loaded = results.blocks.len,
            .warnings = importWarningCount(batch_input.options.warnings, results),
        };
        if (shared.on_conflict == .replace) {
            for (results.blocks) |*block| try doomed.append(arena.allocator(), block.key);
        }
    }
    try copyImportWarnings(conn, layout, warning_sources);
    try deleteBlocks(conn, layout, doomed.items, shared.categories);
    try writeInputs(conn, layout, written);
    try conn.commit();
}

/// Commit one parsed input, its complete resolved provenance, warnings, and all
/// result blocks as one transaction. A failure leaves no run or block changes.
pub fn importResults(
    conn: *pg.Conn,
    results: *const ingest.Results,
    options: ImportOptions,
) !ImportReceipt {
    const resolved_profile_json = try profile.canonicalJsonAlloc(
        std.heap.page_allocator,
        options.provenance.profile_name,
        options.categories,
    );
    defer std.heap.page_allocator.free(resolved_profile_json);
    const categories = try options.categories.textAlloc(std.heap.page_allocator);
    defer std.heap.page_allocator.free(categories);
    // The profile fixes the layout.
    const layout = (try profile.resolve(options.provenance.profile_name)).layout;
    try conn.begin();
    errdefer conn.rollback() catch {};

    try pinTargetSchema(conn);
    try requireSchema(conn, layout, categories);
    const run_id = try insertImportRun(conn, options, results.file, resolved_profile_json, results.blocks.len);
    try insertRunFiles(conn, layout, run_id, results);
    try copyImportWarnings(conn, layout, &.{.{ .run_id = run_id, .warnings = options.warnings, .results = results }});
    const warning_count = importWarningCount(options.warnings, results);
    var receipt: ImportReceipt = .{ .run_id = run_id, .blocks_loaded = 0, .warnings = warning_count };
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var stored: std.StringHashMapUnmanaged(StoredBlock) = .empty;
    if (options.on_conflict == .sync) {
        if (layout != .chem) return error.SyncRequiresChemLayout;
        stored = try storedBlocksAlloc(arena.allocator(), conn, options.provenance.source);
    }
    // Which blocks to write, and which stored blocks to delete first. The
    // deletes run as one statement per table, because one per block and
    // table is far too slow for an input of tens of thousands of blocks.
    const write = try arena.allocator().alloc(bool, results.blocks.len);
    @memset(write, true);
    var doomed: std.ArrayListUnmanaged([]const u8) = .empty;
    switch (options.on_conflict) {
        .@"error" => {},
        .replace => for (results.blocks) |*block| try doomed.append(arena.allocator(), block.key),
        .sync => {
            for (results.blocks, write) |*block, *wanted| {
                const existing = stored.getPtr(block.key) orelse continue;
                existing.seen = true;
                // A block last written from another source is rewritten, so
                // that it belongs to this one.
                if (existing.same_source and std.mem.eql(u8, &existing.digest, &contentDigest(block))) {
                    wanted.* = false;
                    receipt.blocks_unchanged += 1;
                } else {
                    try doomed.append(arena.allocator(), block.key);
                }
            }
            var entries = stored.iterator();
            while (entries.next()) |entry| {
                if (entry.value_ptr.same_source and !entry.value_ptr.seen) {
                    try doomed.append(arena.allocator(), entry.key_ptr.*);
                    receipt.blocks_deleted += 1;
                }
            }
        },
    }
    // A sync log entry says whether the block was new; find out before the
    // replaced blocks are deleted.
    var existing: std.StringHashMapUnmanaged(void) = .empty;
    if (options.sync_id != null) {
        if (layout != .entry) return error.SyncLogRequiresEntryLayout;
        const keys = try arena.allocator().alloc([]const u8, results.blocks.len);
        for (results.blocks, keys) |*block, *key| key.* = block.key;
        var found = try conn.query("select pdbid from zmine_block where pdbid = any ($1::text[])", .{keys});
        defer found.deinit();
        while (try found.next()) |row| {
            try existing.put(arena.allocator(), try arena.allocator().dupe(u8, try row.get([]const u8, 0)), {});
        }
    }
    try deleteBlocks(conn, layout, doomed.items, options.categories);
    try writeInputs(conn, layout, &.{.{
        .results = results,
        .run_id = run_id,
        .first_block_ordinal = options.first_block_ordinal,
        .write = write,
    }});
    for (write) |wanted| receipt.blocks_loaded += @intFromBool(wanted);
    if (options.sync_id) |sync_id| {
        for (results.blocks) |*block| {
            const existed = existing.contains(block.key);
            _ = try conn.exec(
                \\insert into zmine_sync_change (sync_id, pdbid, action, source_path, run_id)
                \\select $1, $2,
                \\    case when $3 then 'updated' else 'added' end,
                \\    $4, $5
            , .{ sync_id, @as([]const u8, block.key), existed, if (results.file) |file| @as(?[]const u8, file.path) else null, run_id });
        }
    }

    try conn.commit();
    return receipt;
}

const StoredBlock = struct {
    digest: [Sha256.digest_length * 2]u8,
    /// Whether the run that wrote the block read the same source.
    same_source: bool,
    /// Whether the input being synced has the block.
    seen: bool = false,
};

/// Every live block of a chem schema, keyed by `block_id`.
fn storedBlocksAlloc(
    allocator: std.mem.Allocator,
    conn: *pg.Conn,
    source: []const u8,
) !std.StringHashMapUnmanaged(StoredBlock) {
    var blocks: std.StringHashMapUnmanaged(StoredBlock) = .empty;
    var result = try conn.query(
        \\select b.block_id, b.content_digest, r.source = $1
        \\from zmine_block b
        \\join zmine_import_run r on r.run_id = b.current_run_id
    , .{source});
    defer result.deinit();
    while (try result.next()) |row| {
        const digest = try row.get([]const u8, 1);
        if (digest.len != Sha256.digest_length * 2) return error.InvalidSchemaState;
        var stored: StoredBlock = .{ .digest = undefined, .same_source = try row.get(bool, 2) };
        @memcpy(&stored.digest, digest);
        try blocks.put(allocator, try allocator.dupe(u8, try row.get([]const u8, 0)), stored);
    }
    return blocks;
}

const Sha256 = std.crypto.hash.sha2.Sha256;

/// Lower-case hexadecimal SHA-256 of what a block stores in its category
/// tables: its key, and for each table the category, the items, the row
/// count, and the tuples. Summaries are not part of it.
fn contentDigest(block: *const ingest.BlockResult) [Sha256.digest_length * 2]u8 {
    var hasher = Sha256.init(.{});
    var length: [8]u8 = undefined;
    std.mem.writeInt(u64, &length, block.key.len, .big);
    hasher.update(&length);
    hasher.update(block.key);
    for (block.categories.tables) |table| {
        var head: [2 + 8 + 8]u8 = undefined;
        std.mem.writeInt(u16, head[0..2], table.category, .big);
        std.mem.writeInt(u64, head[2..10], table.items.len, .big);
        std.mem.writeInt(u64, head[10..18], table.row_count, .big);
        hasher.update(&head);
        for (table.items) |item| {
            var bytes: [2]u8 = undefined;
            std.mem.writeInt(u16, &bytes, item, .big);
            hasher.update(&bytes);
        }
        std.mem.writeInt(u64, &length, table.bytes.len, .big);
        hasher.update(&length);
        hasher.update(table.bytes);
    }
    var digest: [Sha256.digest_length]u8 = undefined;
    hasher.final(&digest);
    return std.fmt.bytesToHex(digest, .lower);
}

/// A live block of an entry layout and the file its current contents were
/// read from; the file columns are null for results that had no file.
pub const StoredSource = struct {
    key: []const u8,
    path: ?[]const u8,
    size: ?i64,
    /// Microseconds since the Unix epoch.
    modified_us: ?i64,
    /// The files merged into the block, ordered by role and path.
    extras: []const StoredExtra = &.{},
};

/// A file merged into a block (`zmine_import_run_file`).
pub const StoredExtra = struct {
    role: []const u8,
    path: []const u8,
    size: i64,
    modified_us: i64,

    pub fn eql(a: StoredExtra, b: StoredExtra) bool {
        return std.mem.eql(u8, a.role, b.role) and std.mem.eql(u8, a.path, b.path) and
            a.size == b.size and a.modified_us == b.modified_us;
    }

    pub fn lessThan(_: void, a: StoredExtra, b: StoredExtra) bool {
        return switch (std.mem.order(u8, a.role, b.role)) {
            .lt => true,
            .gt => false,
            .eq => std.mem.lessThan(u8, a.path, b.path),
        };
    }
};

/// Every live block of the entry layout in the target schema, ordered by
/// key, allocated with `allocator` (an arena is expected).
pub fn storedSourcesAlloc(allocator: std.mem.Allocator, conn: *pg.Conn) ![]StoredSource {
    var list: std.ArrayListUnmanaged(StoredSource) = .empty;
    var result = try conn.query(
        \\select pdbid, source_path, source_size,
        \\    (extract(epoch from source_modified_at) * 1000000)::bigint
        \\from zmine_block_source
        \\order by pdbid collate "C"
    , .{});
    defer result.deinit();
    while (try result.next()) |row| {
        const path = try row.get(?[]const u8, 1);
        try list.append(allocator, .{
            .key = try allocator.dupe(u8, try row.get([]const u8, 0)),
            .path = if (path) |value| try allocator.dupe(u8, value) else null,
            .size = try row.get(?i64, 2),
            .modified_us = try row.get(?i64, 3),
        });
    }
    // The merged files, in the same key order.
    var files = try conn.query(
        \\select b.pdbid, f.role, f.path, f.size,
        \\    (extract(epoch from f.modified_at) * 1000000)::bigint
        \\from zmine_block b
        \\join zmine_import_run_file f on f.run_id = b.current_run_id
        \\order by b.pdbid collate "C", f.role collate "C", f.path collate "C"
    , .{});
    defer files.deinit();
    var extras: std.ArrayListUnmanaged(StoredExtra) = .empty;
    var position: usize = 0;
    var current: ?usize = null;
    while (try files.next()) |row| {
        const key = try row.get([]const u8, 0);
        if (current == null or !std.mem.eql(u8, list.items[current.?].key, key)) {
            if (current) |index| list.items[index].extras = try extras.toOwnedSlice(allocator);
            while (position < list.items.len and !std.mem.eql(u8, list.items[position].key, key)) position += 1;
            if (position == list.items.len) return error.InconsistentSourceOrder;
            current = position;
        }
        try extras.append(allocator, .{
            .role = try allocator.dupe(u8, try row.get([]const u8, 1)),
            .path = try allocator.dupe(u8, try row.get([]const u8, 2)),
            .size = try row.get(i64, 3),
            .modified_us = try row.get(i64, 4),
        });
    }
    if (current) |index| list.items[index].extras = try extras.toOwnedSlice(allocator);
    return list.toOwnedSlice(allocator);
}

/// Start a `zmine sync` log entry and return its id. `unchanged` is known
/// from the plan; the other counts are written by `finishSync`.
/// Take the session-level advisory lock that lets one sync of the target
/// schema run at a time. False when another session holds it.
pub fn tryLockSync(conn: *pg.Conn) !bool {
    var row = (try conn.row(sync_lock_sql, .{})) orelse return error.UnexpectedDBMessage;
    defer row.deinit() catch {};
    return row.get(bool, 0);
}

/// The lock `tryLockSync` takes; `zmine serve` asks whether it is held.
pub const sync_lock_key_sql = "hashtext('zmine sync'), hashtext(current_schema())";
const sync_lock_sql = "select pg_try_advisory_lock(" ++ sync_lock_key_sql ++ ")";

/// How a sync compared and what it fetched first, for its record.
pub const SyncSetup = struct {
    /// The compared properties, or `all` for a reload of every entry.
    compare: []const u8 = "path,size,time,merged",
    /// The rsync site or source; null when the sync did not fetch.
    fetch_source: ?[]const u8 = null,
    fetched_files: ?u64 = null,
    fetched_bytes: ?u64 = null,
    fetch_deleted: ?u64 = null,
};

pub fn beginSync(conn: *pg.Conn, root: []const u8, file_count: usize, unchanged: usize, setup: SyncSetup) !i64 {
    const optional = struct {
        fn of(value: ?u64) !?i64 {
            return if (value) |v| try toI64(v) else null;
        }
    };
    var result = try conn.query(
        \\insert into zmine_sync_run (root, file_count, unchanged, compare, fetch_source, fetched_files, fetched_bytes, fetch_deleted)
        \\values ($1, $2, $3, $4, $5, $6, $7, $8) returning sync_id
    , .{
        root,
        try toI64(file_count),
        try toI64(unchanged),
        setup.compare,
        setup.fetch_source,
        try optional.of(setup.fetched_files),
        try optional.of(setup.fetched_bytes),
        try optional.of(setup.fetch_deleted),
    });
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingSyncId;
    const sync_id = try row.get(i64, 0);
    if (try result.next() != null) return error.InvalidSyncId;
    return sync_id;
}

pub const SyncCounts = struct {
    added: usize = 0,
    updated: usize = 0,
    removed: usize = 0,
    failed: usize = 0,
};

pub fn finishSync(conn: *pg.Conn, sync_id: i64, counts: SyncCounts, cancelled: bool) !void {
    _ = try conn.exec(
        \\update zmine_sync_run
        \\set finished_at = clock_timestamp(), cancelled = $2,
        \\    added = $3, updated = $4, removed = $5, failed = $6
        \\where sync_id = $1
    , .{
        sync_id,
        cancelled,
        try toI64(counts.added),
        try toI64(counts.updated),
        try toI64(counts.removed),
        try toI64(counts.failed),
    });
}

/// Record a file of a sync that could not be loaded. `key` is the entry key
/// its file name gives.
pub fn recordSyncFailure(conn: *pg.Conn, sync_id: i64, key: []const u8, path: []const u8, detail: []const u8) !void {
    _ = try conn.exec(
        \\insert into zmine_sync_change (sync_id, pdbid, action, source_path, detail)
        \\values ($1, $2, 'failed', $3, $4)
        \\on conflict (sync_id, pdbid) do nothing
    , .{ sync_id, key, path, detail });
}

/// Delete the blocks with these keys, as `--on-conflict replace` deletes a
/// block, and log each as removed by the sync, in one transaction. `paths`
/// are the files the blocks were last loaded from. Returns the number of
/// blocks deleted.
pub fn removeSyncedBlocks(
    conn: *pg.Conn,
    sync_id: i64,
    categories: *const Selection,
    keys: []const []const u8,
    paths: []const []const u8,
) !usize {
    if (keys.len == 0) return 0;
    const text = try categories.textAlloc(std.heap.page_allocator);
    defer std.heap.page_allocator.free(text);
    try conn.begin();
    errdefer conn.rollback() catch {};
    try pinTargetSchema(conn);
    try requireSchema(conn, .entry, text);
    const deleted = (try conn.exec(
        \\insert into zmine_sync_change (sync_id, pdbid, action, source_path)
        \\select $1, k.pdbid, 'removed', k.source_path
        \\from unnest($2::text[], $3::text[]) as k(pdbid, source_path)
        \\join zmine_block b on b.pdbid = k.pdbid
    , .{ sync_id, keys, paths })) orelse return error.MissingDeleteCount;
    try deleteBlocks(conn, .entry, keys, categories);
    try conn.commit();
    return @intCast(deleted);
}

/// Delete the live blocks with these keys and everything they own. The
/// zmine tables follow by cascade; the category tables have no foreign key
/// and are cleared here.
fn deleteBlocks(conn: *pg.Conn, layout: Layout, keys: []const []const u8, categories: *const Selection) !void {
    if (keys.len == 0) return;
    const deleted = (try conn.exec(keyedFor(layout, "delete from zmine_block where @key@ = any ($1::text[])"), .{keys})) orelse
        return error.MissingDeleteCount;
    if (deleted == 0) return;
    if (layout == .chem) {
        _ = try conn.exec("delete from zmine_chem_smiles where block_id = any ($1::text[])", .{keys});
        _ = try conn.exec("delete from zmine_chem_descriptor where block_id = any ($1::text[])", .{keys});
    }
    if (categories.count() == 0) return;

    const allocator = std.heap.page_allocator;
    const sql = try deleteCategoryRowsSqlAlloc(allocator, layout, categories);
    defer allocator.free(sql);
    _ = try conn.exec(sql, .{keys});
}

/// One statement that deletes the rows of some blocks from every selected
/// category table; `$1` is the array of block keys.
fn deleteCategoryRowsSqlAlloc(allocator: std.mem.Allocator, layout: Layout, selection: *const Selection) ![]u8 {
    var sql: std.Io.Writer.Allocating = .init(allocator);
    defer sql.deinit();
    const writer = &sql.writer;
    var first = true;
    for (catalog.categories, 0..) |category, index| {
        if (!selection.contains(index)) continue;
        writer.print("{s} d{d} as (delete from \"{s}\" where {s} = any ($1::text[]))", .{
            if (first) "with" else ",",
            index,
            category.name,
            layout.keyColumn(),
        }) catch return error.OutOfMemory;
        first = false;
    }
    writer.writeAll(" select 1") catch return error.OutOfMemory;
    return sql.toOwnedSlice();
}

/// One COPY for the molecules of every written block that has one.
fn copyMolecules(conn: *pg.Conn, inputs: []const Written) !void {
    const allocator = std.heap.page_allocator;
    var tuples: std.ArrayListUnmanaged(u8) = .empty;
    defer tuples.deinit(allocator);
    var descriptor_tuples: std.ArrayListUnmanaged(u8) = .empty;
    defer descriptor_tuples.deinit(allocator);
    var count: usize = 0;
    var descriptor_count: usize = 0;
    var blocks: WrittenBlocks = .{ .inputs = inputs };
    while (try blocks.next()) |written| {
        const found = &(written.block.molecule orelse continue);
        try appendMoleculeTuple(allocator, &tuples, written.block.key, found);
        count += 1;
        if (found.descriptors) |*descriptors| {
            try appendDescriptorTuple(allocator, &descriptor_tuples, written.block.key, found.comp_id, descriptors);
            descriptor_count += 1;
        }
    }
    if (count != 0) try copyTuples(
        conn,
        "copy zmine_chem_smiles (block_id, comp_id, canonical_smiles, warnings, error) from stdin binary",
        tuples.items,
        count,
    );
    if (descriptor_count != 0) try copyTuples(conn, copy_descriptor_sql, descriptor_tuples.items, descriptor_count);
}

const copy_descriptor_sql =
    \\copy zmine_chem_descriptor (
    \\    block_id, comp_id, formula, mol_weight, exact_mass, formal_charge,
    \\    heavy_atoms, heteroatoms, rings, aromatic_rings, rotatable_bonds,
    \\    h_bond_donors, h_bond_acceptors, lipinski_donors, lipinski_acceptors,
    \\    tpsa, logp, molar_refractivity, fraction_csp3, stereocenters,
    \\    unspecified_stereocenters, qed, sa_score
    \\) from stdin binary
;

/// A `zmine_chem_descriptor` row as a binary COPY tuple, in the column order
/// of `copy_descriptor_sql`. A real that is not finite is written as null.
fn appendDescriptorTuple(
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u8),
    key: []const u8,
    comp_id: ?[]const u8,
    found: *const molecule.Descriptors,
) !void {
    const Real = struct {
        fn append(gpa: std.mem.Allocator, to: *std.ArrayListUnmanaged(u8), value: ?f64) !void {
            const finite = value orelse return category_value.appendNull(gpa, to);
            if (!std.math.isFinite(finite)) return category_value.appendNull(gpa, to);
            try appendInt(gpa, to, i32, 8);
            try appendInt(gpa, to, u64, @bitCast(finite));
        }
    };
    const Integer = struct {
        fn append(gpa: std.mem.Allocator, to: *std.ArrayListUnmanaged(u8), value: anytype) !void {
            try appendInt(gpa, to, i32, 4);
            try appendInt(gpa, to, i32, std.math.cast(i32, value) orelse return error.ValueOutOfRange);
        }
    };
    try appendInt(allocator, out, i16, 23);
    try category_value.appendText(allocator, out, key);
    try appendOptionalText(allocator, out, comp_id);
    try category_value.appendText(allocator, out, found.formula);
    try Real.append(allocator, out, found.mol_weight);
    try Real.append(allocator, out, found.exact_mass);
    try Integer.append(allocator, out, found.formal_charge);
    try Integer.append(allocator, out, found.heavy_atoms);
    try Integer.append(allocator, out, found.heteroatoms);
    try Integer.append(allocator, out, found.rings);
    try Integer.append(allocator, out, found.aromatic_rings);
    try Integer.append(allocator, out, found.rotatable_bonds);
    try Integer.append(allocator, out, found.h_bond_donors);
    try Integer.append(allocator, out, found.h_bond_acceptors);
    try Integer.append(allocator, out, found.lipinski_donors);
    try Integer.append(allocator, out, found.lipinski_acceptors);
    try Real.append(allocator, out, found.tpsa);
    try Real.append(allocator, out, found.logp);
    try Real.append(allocator, out, found.molar_refractivity);
    try Real.append(allocator, out, found.fraction_csp3);
    try Integer.append(allocator, out, found.stereocenters);
    try Integer.append(allocator, out, found.unspecified_stereocenters);
    try Real.append(allocator, out, found.qed);
    try Real.append(allocator, out, found.sa_score);
}

fn appendOptionalText(allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), text: ?[]const u8) !void {
    if (text) |present| try category_value.appendText(allocator, out, present) else try category_value.appendNull(allocator, out);
}

fn appendInt(allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), comptime T: type, value: T) !void {
    var bytes: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &bytes, value, .big);
    try out.appendSlice(allocator, &bytes);
}

/// A `zmine_chem_smiles` row as a binary COPY tuple.
fn appendMoleculeTuple(
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u8),
    key: []const u8,
    found: *const molecule.Molecule,
) !void {
    try appendInt(allocator, out, i16, 5);
    try category_value.appendText(allocator, out, key);
    try appendOptionalText(allocator, out, found.comp_id);
    try appendOptionalText(allocator, out, found.canonical_smiles);

    // A one-dimensional `text[]`: dimensions, null flag, element type, then
    // the length and lower bound unless it is empty, then the elements.
    const text_oid = 25;
    var names: std.ArrayListUnmanaged(u8) = .empty;
    defer names.deinit(allocator);
    var name_count: i32 = 0;
    for (molecule.warning_names, 0..) |name, index| {
        if (!molecule.hasWarning(found.warnings, index)) continue;
        try category_value.appendText(allocator, &names, name);
        name_count += 1;
    }
    const header_bytes: i32 = if (name_count == 0) 12 else 20;
    try appendInt(allocator, out, i32, header_bytes + @as(i32, @intCast(names.items.len)));
    try appendInt(allocator, out, i32, @intFromBool(name_count != 0));
    try appendInt(allocator, out, i32, 0);
    try appendInt(allocator, out, i32, text_oid);
    if (name_count != 0) {
        try appendInt(allocator, out, i32, name_count);
        try appendInt(allocator, out, i32, 1);
        try out.appendSlice(allocator, names.items);
    }
    try appendOptionalText(allocator, out, found.failure);
}

/// PostgreSQL keeps microseconds; a modification time is truncated toward
/// negative infinity to them.
pub fn microseconds(ns: i96) !i64 {
    return std.math.cast(i64, @divFloor(ns, std.time.ns_per_us)) orelse error.ValueOutOfRange;
}

fn insertImportRun(
    conn: *pg.Conn,
    options: ImportOptions,
    file: ?ingest.SourceFile,
    resolved_profile_json: []const u8,
    block_count: usize,
) !i64 {
    const modified_us: ?i64 = if (file) |known| try microseconds(known.modified_ns) else null;
    const size: ?i64 = if (file) |known| try toI64(known.size) else null;
    const path: ?[]const u8 = if (file) |known| known.path else null;
    const input_ordinal: ?i64 = if (options.input_ordinal) |ordinal|
        try toI64(ordinal)
    else
        null;
    // Each distinct resolved profile is stored once and referenced by its
    // runs. The first run with a profile inserts it; later runs find it by
    // digest. Writers are serialized, so the lookup cannot race the insert.
    const profile_digest = profile.digestHex(resolved_profile_json);
    var result = try conn.query(
        \\with new_profile as (
        \\    insert into zmine_profile (profile_digest, profile_name, resolved_profile)
        \\    values ($6, $7, $8::jsonb)
        \\    on conflict (profile_digest) do nothing
        \\    returning profile_id
        \\)
        \\insert into zmine_import_run (
        \\    source, manifest_source, input_ordinal, on_conflict, block_count,
        \\    profile_id, tool, tool_version, schema_version,
        \\    source_path, source_size, source_modified_at
        \\) values (
        \\    $1, $2, $3, $4, $5,
        \\    coalesce(
        \\        (select profile_id from new_profile),
        \\        (select profile_id from zmine_profile where profile_digest = $6)
        \\    ),
        \\    $9, $10, $11,
        \\    $12, $13, timestamptz 'epoch' + $14::bigint * interval '1 microsecond'
        \\)
        \\returning run_id
    , .{
        options.provenance.source,
        options.provenance.manifest_source,
        input_ordinal,
        conflictPolicyName(options.on_conflict),
        try toI64(block_count),
        @as([]const u8, &profile_digest),
        options.provenance.profile_name,
        resolved_profile_json,
        options.provenance.tool,
        options.provenance.tool_version,
        schema_version,
        path,
        size,
        modified_us,
    });
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingImportRunId;
    const run_id = try row.get(i64, 0);
    if (try result.next() != null) return error.InvalidImportRunId;
    return run_id;
}

const SchemaState = struct {
    has_metadata: bool,
    has_any_data_tables: bool,
    has_all_data_tables: bool,
};

/// Pin all unqualified schema SQL to the caller's current target namespace for
/// this transaction. This prevents objects from different search-path schemas
/// (or a temporary schema) from being mistaken for one zmine installation.
fn pinTargetSchema(conn: *pg.Conn) !void {
    const forbidden_target = blk: {
        var target_check = try conn.query(
            \\select coalesce(
            \\    (
            \\        pg_catalog.pg_my_temp_schema() <> 0
            \\        and pg_catalog.to_regnamespace(current_schema()) =
            \\            pg_catalog.pg_my_temp_schema()
            \\    )
            \\    or current_schema() = 'pg_catalog'
            \\    or current_schema() = 'information_schema',
            \\    false
            \\)
        , .{});
        defer target_check.deinit();
        const target_row = (try target_check.next()) orelse return error.MissingTargetSchema;
        const forbidden = try target_row.get(bool, 0);
        if (try target_check.next() != null) return error.InvalidTargetSchema;
        break :blk forbidden;
    };
    if (forbidden_target) return error.ForbiddenTargetSchema;

    var result = try conn.query(
        \\select pg_catalog.set_config(
        \\    'search_path',
        \\    pg_catalog.quote_ident(current_schema()) || ', pg_catalog, pg_temp',
        \\    true
        \\)
    ,
        .{},
    );
    defer result.deinit();

    const row = (try result.next()) orelse return error.MissingTargetSchema;
    _ = try row.get([]const u8, 0);
    if (try result.next() != null) return error.InvalidTargetSchema;

    var ownership = try conn.query(
        \\select not exists (
        \\    select 1
        \\    from unnest(array[
        \\        'zmine_schema_metadata', 'zmine_block',
        \\        'zmine_atom_site_summary', 'zmine_chain_summary',
        \\        'zmine_entity_summary', 'zmine_assembly_summary',
        \\        'zmine_assembly_entity', 'zmine_atom_site_element',
        \\        'zmine_sync_run', 'zmine_sync_change', 'zmine_import_run_file',
        \\        'zmine_profile', 'zmine_import_run',
        \\        'zmine_import_run_block', 'zmine_import_warning',
        \\        'zmine_chem_smiles', 'zmine_chem_descriptor', 'zmine_chem_mol',
        \\        'zmine_dictionary', 'zmine_dictionary_group',
        \\        'zmine_dictionary_category', 'zmine_dictionary_item',
        \\        'zmine_dictionary_link', 'zmine_auxiliary'
        \\    ]::text[]) as candidate(name)
        \\    join pg_catalog.pg_class c
        \\      on c.oid = pg_catalog.to_regclass(candidate.name)
        \\    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
        \\    where n.nspname <> current_schema()
        \\)
    , .{});
    defer ownership.deinit();
    const ownership_row = (try ownership.next()) orelse return error.MissingSchemaOwnership;
    const belongs_to_target = try ownership_row.get(bool, 0);
    if (try ownership.next() != null) return error.InvalidSchemaOwnership;
    if (!belongs_to_target) return error.SchemaNamespaceMismatch;
}

/// Every zmine data table of a layout is counted: an entry layout has the
/// five lifecycle, six summary, two sync tables, and `zmine_import_run_file`,
/// a chem layout the lifecycle tables, `zmine_chem_smiles`, and
/// `zmine_chem_descriptor`. Auxiliary
/// tables count as data only for telling whether an unversioned schema has
/// zmine tables; a versioned schema may lack them, and `refreshDictionary`
/// makes them.
fn inspectSchemaState(conn: *pg.Conn, layout: Layout, categories: []const u8, category_count: usize) !SchemaState {
    const zmine_table_count: i64 = if (layout.summarizes()) 14 else 7;
    var result = try conn.query(
        \\select
        \\    to_regclass('zmine_schema_metadata') is not null,
        \\    num_nonnulls(
        \\        to_regclass('zmine_block'),
        \\        to_regclass('zmine_atom_site_summary'),
        \\        to_regclass('zmine_chain_summary'),
        \\        to_regclass('zmine_entity_summary'),
        \\        to_regclass('zmine_assembly_summary'),
        \\        to_regclass('zmine_assembly_entity'),
        \\        to_regclass('zmine_atom_site_element'),
        \\        to_regclass('zmine_sync_run'),
        \\        to_regclass('zmine_sync_change'),
        \\        to_regclass('zmine_import_run_file'),
        \\        to_regclass('zmine_profile'),
        \\        to_regclass('zmine_import_run'),
        \\        to_regclass('zmine_import_run_block'),
        \\        to_regclass('zmine_import_warning'),
        \\        to_regclass('zmine_chem_smiles'),
        \\        to_regclass('zmine_chem_descriptor'),
        \\        to_regclass('zmine_dictionary'),
        \\        to_regclass('zmine_dictionary_group'),
        \\        to_regclass('zmine_dictionary_category'),
        \\        to_regclass('zmine_dictionary_item'),
        \\        to_regclass('zmine_dictionary_link'),
        \\        to_regclass('zmine_auxiliary')
        \\    ) > 0,
        \\    num_nonnulls(
        \\        to_regclass('zmine_block'),
        \\        to_regclass('zmine_atom_site_summary'),
        \\        to_regclass('zmine_chain_summary'),
        \\        to_regclass('zmine_entity_summary'),
        \\        to_regclass('zmine_assembly_summary'),
        \\        to_regclass('zmine_assembly_entity'),
        \\        to_regclass('zmine_atom_site_element'),
        \\        to_regclass('zmine_sync_run'),
        \\        to_regclass('zmine_sync_change'),
        \\        to_regclass('zmine_import_run_file'),
        \\        to_regclass('zmine_profile'),
        \\        to_regclass('zmine_import_run'),
        \\        to_regclass('zmine_import_run_block'),
        \\        to_regclass('zmine_import_warning'),
        \\        to_regclass('zmine_chem_smiles'),
        \\        to_regclass('zmine_chem_descriptor')
        \\    ) = $3::bigint
        \\    and (
        \\        select count(*)
        \\        from unnest(string_to_array($1::text, ',')) as wanted(name)
        \\        join pg_catalog.pg_class c on c.relname = wanted.name and c.relkind = 'r'
        \\        join pg_catalog.pg_namespace n
        \\          on n.oid = c.relnamespace and n.nspname = current_schema()
        \\    ) = $2::bigint
    , .{ categories, try toI64(category_count), zmine_table_count });
    defer result.deinit();

    const row = (try result.next()) orelse return error.MissingSchemaState;
    const state: SchemaState = .{
        .has_metadata = try row.get(bool, 0),
        .has_any_data_tables = try row.get(bool, 1),
        .has_all_data_tables = try row.get(bool, 2),
    };
    if (try result.next() != null) return error.InvalidSchemaState;
    return state;
}

/// Verifies the schema version and, when given, that the schema was created
/// with that layout and that selection text. It locks the metadata row until
/// the transaction ends, so that writers to one zmine schema run one at a
/// time.
fn requireSchema(conn: *pg.Conn, layout: ?Layout, categories: ?[]const u8) !void {
    // The layout and selection are read through the row's JSON form so that
    // a schema from before those columns existed is reported by its version.
    const layout_name: ?[]const u8 = if (layout) |known| @tagName(known) else null;
    var result = try conn.query(
        \\select
        \\    schema_version,
        \\    coalesce(to_jsonb(m) ->> 'layout' = $1::text, $1::text is null),
        \\    coalesce(to_jsonb(m) ->> 'categories' = $2::text, $2::text is null)
        \\from zmine_schema_metadata m
        \\where schema_key = 'zmine'
        \\for update
    , .{ layout_name, categories });
    defer result.deinit();

    const row = (try result.next()) orelse return error.SchemaVersionMissing;
    const actual = try row.get(i64, 0);
    const same_layout = try row.get(bool, 1);
    const same_selection = try row.get(bool, 2);
    var has_extra = false;
    while (try result.next()) |_| has_extra = true;
    if (has_extra) return error.InvalidSchemaMetadata;
    if (actual != schema_version) return error.UnsupportedSchemaVersion;
    if (!same_layout) return error.LayoutMismatch;
    if (!same_selection) return error.CategorySelectionMismatch;
}

/// Write the caller's warnings and then, block by block, one warning per
/// item whose values did not fit their column type and one per data name
/// the catalog does not define. Returns the number written.
const WarningSource = struct {
    run_id: i64,
    warnings: []const ImportWarning,
    results: *const ingest.Results,
};

/// Rows `copyImportWarnings` writes for one run.
fn importWarningCount(warnings: []const ImportWarning, results: *const ingest.Results) usize {
    var total = warnings.len;
    for (results.blocks) |*block| {
        total += block.categories.issues.len + block.categories.duplicates.len;
        for (block.categories.unknown_items, 0..) |_, index| {
            if (firstSpelling(block.categories.unknown_items, index)) total += 1;
        }
    }
    return total;
}

/// One COPY for the warnings of several runs.
fn copyImportWarnings(conn: *pg.Conn, layout: Layout, sources: []const WarningSource) !void {
    var copy = lazyCopy(
        conn,
        keyedFor(layout, copy_import_warning_sql),
        .{ i64, i64, []const u8, []const u8, ?[]const u8, ?[]const u8, i64, ?i64, ?i64 },
    );
    defer copy.deinit();
    for (sources) |source| try writeImportWarnings(&copy, source);
    try copy.finish();
}

fn writeImportWarnings(copy: anytype, source: WarningSource) !void {
    const run_id = source.run_id;
    const warnings = source.warnings;
    const results = source.results;
    var ordinal: usize = 0;
    for (warnings) |warning| {
        const line: ?i64 = if (warning.location) |location|
            try toI64(location.line)
        else
            null;
        const column: ?i64 = if (warning.location) |location|
            try toI64(location.column)
        else
            null;
        try copy.writeRow(.{
            run_id,
            try toI64(ordinal),
            warning.code,
            warning.message,
            warning.key,
            warning.data_name,
            try toI64(warning.occurrences),
            line,
            column,
        });
        ordinal += 1;
    }

    var name_buffer: [160]u8 = undefined;
    var message_buffer: [640]u8 = undefined;
    for (results.blocks) |*block| {
        for (block.categories.issues) |issue| {
            const category = catalog.categories[issue.category];
            const item = category.items[issue.item];
            const data_name = std.fmt.bufPrint(&name_buffer, "_{s}.{s}", .{ category.name, item.name }) catch
                return error.WarningTooLong;
            const message = std.fmt.bufPrint(
                &message_buffer,
                "{d} value(s) do not fit column type {s} and were stored as NULL; first: {s}",
                .{ issue.count, @tagName(item.column_type), issue.example },
            ) catch return error.WarningTooLong;
            try copy.writeRow(.{
                run_id,
                try toI64(ordinal),
                @as([]const u8, @tagName(issue.failure)),
                @as([]const u8, message),
                @as(?[]const u8, block.key),
                @as(?[]const u8, data_name),
                try toI64(issue.count),
                @as(?i64, try toI64(issue.line)),
                @as(?i64, try toI64(issue.column)),
            });
            ordinal += 1;
        }
        for (block.categories.duplicates) |duplicate| {
            const category = catalog.categories[duplicate.category];
            const message = std.fmt.bufPrint(
                &message_buffer,
                "{d} row(s) of {s} repeat an earlier row exactly and were not stored",
                .{ duplicate.count, category.name },
            ) catch return error.WarningTooLong;
            try copy.writeRow(.{
                run_id,
                try toI64(ordinal),
                @as([]const u8, duplicate_rows_code),
                @as([]const u8, message),
                @as(?[]const u8, block.key),
                @as(?[]const u8, null),
                try toI64(duplicate.count),
                @as(?i64, null),
                @as(?i64, null),
            });
            ordinal += 1;
        }
        const unknown = block.categories.unknown_items;
        for (unknown, 0..) |name, index| {
            if (!firstSpelling(unknown, index)) continue;
            var occurrences: usize = 0;
            for (unknown[index..]) |other| {
                if (std.ascii.eqlIgnoreCase(name, other)) occurrences += 1;
            }
            try copy.writeRow(.{
                run_id,
                try toI64(ordinal),
                @as([]const u8, undefined_data_name_code),
                @as([]const u8, "data name is not in the mmCIF dictionary and was not stored"),
                @as(?[]const u8, block.key),
                @as(?[]const u8, name),
                try toI64(occurrences),
                @as(?i64, null),
                @as(?i64, null),
            });
            ordinal += 1;
        }
    }
}

pub const undefined_data_name_code = "undefined_data_name";
pub const duplicate_rows_code = "duplicate_rows";

/// Whether no earlier name is the same data name, compared ASCII
/// case-insensitively.
fn firstSpelling(names: []const []u8, index: usize) bool {
    for (names[0..index]) |earlier| {
        if (std.ascii.eqlIgnoreCase(earlier, names[index])) return false;
    }
    return true;
}

/// Every block of every input, written or left alone by `sync`, is mapped
/// to its run.
fn copyImportRunBlocks(conn: *pg.Conn, inputs: []const Written) !void {
    var copy = lazyCopy(conn, copy_import_run_block_sql, .{ i64, i64, i64, []const u8 });
    defer copy.deinit();
    for (inputs) |written| {
        for (written.results.blocks, 0..) |*block, source_block_ordinal| {
            const block_ordinal = std.math.add(
                usize,
                written.first_block_ordinal,
                source_block_ordinal,
            ) catch return error.ValueOutOfRange;
            try copy.writeRow(.{
                written.run_id,
                try toI64(source_block_ordinal),
                try toI64(block_ordinal),
                @as([]const u8, block.name),
            });
        }
    }
    try copy.finish();
}

fn copyBlocks(conn: *pg.Conn, layout: Layout, inputs: []const Written) !void {
    switch (layout) {
        .entry => {
            var copy = lazyCopy(conn, keyed(.entry, copy_block_sql), .{ []const u8, ?[]const u8, []const u8, i64, []const u8, i64 });
            defer copy.deinit();
            var blocks: WrittenBlocks = .{ .inputs = inputs };
            while (try blocks.next()) |written| {
                const block = written.block;
                const digest = contentDigest(block);
                try copy.writeRow(.{
                    @as([]const u8, block.key),
                    @as(?[]const u8, block.extended_pdbid),
                    @as([]const u8, block.name),
                    try toI64(written.block_ordinal),
                    @as([]const u8, &digest),
                    written.run_id,
                });
            }
            try copy.finish();
        },
        .chem => {
            var copy = lazyCopy(conn, keyed(.chem, copy_block_sql), .{ []const u8, []const u8, i64, []const u8, i64 });
            defer copy.deinit();
            var blocks: WrittenBlocks = .{ .inputs = inputs };
            while (try blocks.next()) |written| {
                const block = written.block;
                const digest = contentDigest(block);
                try copy.writeRow(.{
                    @as([]const u8, block.key),
                    @as([]const u8, block.name),
                    try toI64(written.block_ordinal),
                    @as([]const u8, &digest),
                    written.run_id,
                });
            }
            try copy.finish();
        },
    }
}

/// One COPY per summary table for all written blocks; a table without rows
/// is skipped.
fn copySummaries(conn: *pg.Conn, inputs: []const Written) !void {
    {
        var copy = lazyCopy(conn, copy_atom_site_summary_sql, .{ []const u8, i64, ?i64, i64, i64, ?i64 });
        defer copy.deinit();
        var blocks: WrittenBlocks = .{ .inputs = inputs };
        while (try blocks.next()) |written| {
            const summary = &(written.block.summary orelse continue);
            const entry = summary.entry orelse continue;
            try copy.writeRow(.{
                @as([]const u8, written.block.key),
                try toI64(entry.row_count),
                try optionalCount(entry.model_count),
                try toI64(entry.altloc_id_count),
                try toI64(entry.altloc_row_count),
                try optionalCount(entry.anisotrop_row_count),
            });
        }
        try copy.finish();
    }
    {
        var copy = lazyCopy(conn, copy_chain_summary_sql, .{
            []const u8, []const u8, ?[]const u8, ?[]const u8,
            i64,        i64,        i64,         ?i64,
            ?i64,       ?i64,       ?i64,        ?i64,
            i64,        i64,        i64,         ?f64,
            ?bool,
        });
        defer copy.deinit();
        var blocks: WrittenBlocks = .{ .inputs = inputs };
        while (try blocks.next()) |written| {
            const summary = &(written.block.summary orelse continue);
            for (summary.chains) |chain| try copy.writeRow(.{
                @as([]const u8, written.block.key),
                chain.label_asym_id,
                chain.auth_asym_id,
                chain.entity_id,
                try toI64(chain.atom_count),
                try toI64(chain.heavy_atom_count),
                try toI64(chain.residue_count),
                chain.label_seq_id_min,
                chain.label_seq_id_max,
                try optionalCount(chain.unobserved_residue_count),
                try optionalCount(chain.zero_occupancy_residue_count),
                try optionalCount(chain.incomplete_residue_count),
                try toI64(chain.altloc_atom_count),
                try toI64(chain.altloc_residue_count),
                try toI64(chain.partial_occupancy_atom_count),
                chain.b_iso_mean,
                chain.trace_only,
            });
        }
        try copy.finish();
    }
    {
        var copy = lazyCopy(conn, copy_entity_summary_sql, .{ []const u8, []const u8, ?[]const u8, ?i64, ?i64, i64, i64 });
        defer copy.deinit();
        var blocks: WrittenBlocks = .{ .inputs = inputs };
        while (try blocks.next()) |written| {
            const summary = &(written.block.summary orelse continue);
            for (summary.entities) |entity| try copy.writeRow(.{
                @as([]const u8, written.block.key),
                entity.entity_id,
                entity.type,
                try optionalCount(entity.sequence_length),
                try optionalCount(entity.microheterogeneous_position_count),
                try toI64(entity.chain_count),
                try toI64(entity.observed_chain_count),
            });
        }
        try copy.finish();
    }
    {
        var copy = lazyCopy(conn, copy_assembly_summary_sql, .{ []const u8, []const u8, ?i64, ?i64, ?i64, ?i64 });
        defer copy.deinit();
        var blocks: WrittenBlocks = .{ .inputs = inputs };
        while (try blocks.next()) |written| {
            const summary = &(written.block.summary orelse continue);
            for (summary.assemblies) |assembly| try copy.writeRow(.{
                @as([]const u8, written.block.key),
                assembly.assembly_id,
                assembly.oligomeric_count,
                try optionalCount(assembly.chain_count),
                try optionalCount(assembly.polymer_chain_count),
                try optionalCount(assembly.atom_count),
            });
        }
        try copy.finish();
    }
    {
        var copy = lazyCopy(conn, copy_assembly_entity_sql, .{ []const u8, []const u8, []const u8, i64 });
        defer copy.deinit();
        var blocks: WrittenBlocks = .{ .inputs = inputs };
        while (try blocks.next()) |written| {
            const summary = &(written.block.summary orelse continue);
            for (summary.assemblies) |assembly| {
                for (assembly.entities) |entity| try copy.writeRow(.{
                    @as([]const u8, written.block.key),
                    assembly.assembly_id,
                    entity.entity_id,
                    try toI64(entity.copy_count),
                });
            }
        }
        try copy.finish();
    }
    {
        var copy = lazyCopy(conn, copy_atom_site_element_sql, .{ []const u8, []const u8, i64 });
        defer copy.deinit();
        var blocks: WrittenBlocks = .{ .inputs = inputs };
        while (try blocks.next()) |written| {
            const summary = &(written.block.summary orelse continue);
            for (summary.elements) |element| try copy.writeRow(.{
                @as([]const u8, written.block.key),
                element.type_symbol,
                try toI64(element.atom_count),
            });
        }
        try copy.finish();
    }
}

fn conflictPolicyName(policy: ConflictPolicy) []const u8 {
    return switch (policy) {
        .@"error" => "error",
        .replace => "replace",
        .sync => "sync",
    };
}

fn optionalCount(value: ?u64) !?i64 {
    return if (value) |count| try toI64(count) else null;
}

fn toI64(value: anytype) !i64 {
    return std.math.cast(i64, value) orelse error.ValueOutOfRange;
}

fn expectCopied(expected: usize, actual: i64) !void {
    if (actual != try toI64(expected)) return error.UnexpectedCopyRowCount;
}

test "PostgreSQL sink compiles without opening a connection" {
    var execute = false;
    std.mem.doNotOptimizeAway(&execute);
    if (execute) {
        var conn: pg.Conn = undefined;
        const results: *const ingest.Results = undefined;
        try createSchema(&conn, .entry, &Selection.none);
        _ = try importResults(&conn, results, .{ .provenance = .{
            .source = "compile-only.cif",
            .profile_name = profile.default_name,
            .tool = "zmine-test",
            .tool_version = "0.0.0",
        } });
        try dropSchema(&conn);
    }
}

test "category table DDL quotes every identifier and types each column" {
    var selection = Selection.none;
    try selection.add("pdbx_struct_assembly_gen");
    try selection.add("pdbx_dcc_density");
    const sql = try categoryTablesSqlAlloc(std.testing.allocator, .entry, &selection);
    defer std.testing.allocator.free(sql);

    try std.testing.expect(std.mem.indexOf(u8, sql,
        \\create table "pdbx_struct_assembly_gen" (
        \\    pdbid text not null,
        \\    "
    ) != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "references") == null);
    try std.testing.expect(std.mem.indexOf(u8, sql, ",\n    \"asym_id_list\" text") != null);
    // Its key has a free-text item, so it is indexed by entry only.
    try std.testing.expect(std.mem.indexOf(u8, sql, "create index on \"pdbx_struct_assembly_gen\" (pdbid);\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, ",\n    primary key (pdbid, \"pdbid_item\")\n);\n") != null);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, sql, "primary key ("));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, sql, "create index on "));
    // An item named like the entry key gets its own column name.
    try std.testing.expect(std.mem.indexOf(u8, sql, ",\n    \"pdbid_item\" text") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "\"pdbid\"") == null);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, sql, "create table "));

    const none = try categoryTablesSqlAlloc(std.testing.allocator, .entry, &Selection.none);
    defer std.testing.allocator.free(none);
    try std.testing.expectEqualStrings("", none);
}

test "a chem layout keys category tables by block_id and has no summary tables" {
    var selection = Selection.none;
    try selection.add("chem_comp_atom");
    try selection.add("pdbx_chem_comp_pcm");
    const sql = try categoryTablesSqlAlloc(std.testing.allocator, .chem, &selection);
    defer std.testing.allocator.free(sql);
    try std.testing.expect(std.mem.indexOf(u8, sql,
        \\create table "chem_comp_atom" (
        \\    block_id text not null,
    ) != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "primary key (block_id, \"comp_id\", \"atom_id\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "primary key (block_id, \"pcm_id\")") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "pdbid") == null);

    var audit = Selection.none;
    try audit.add("pdbx_chem_comp_audit");
    const chem_audit = try categoryTablesSqlAlloc(std.testing.allocator, .chem, &audit);
    defer std.testing.allocator.free(chem_audit);
    try std.testing.expect(std.mem.indexOf(u8, chem_audit, "primary key") == null);
    try std.testing.expect(std.mem.indexOf(u8, chem_audit, "create index on \"pdbx_chem_comp_audit\" (block_id);") != null);
    const entry_audit = try categoryTablesSqlAlloc(std.testing.allocator, .entry, &audit);
    defer std.testing.allocator.free(entry_audit);
    try std.testing.expect(std.mem.indexOf(u8, entry_audit, "primary key (pdbid, ") != null);

    const chem_sql = schemaSqlFor(.chem);
    try std.testing.expect(std.mem.indexOf(u8, chem_sql, "block_id text primary key") != null);
    try std.testing.expect(std.mem.indexOf(u8, chem_sql, "_summary") == null);
    try std.testing.expect(std.mem.indexOf(u8, chem_sql, "zmine_chem_smiles (") != null);
    try std.testing.expect(std.mem.indexOf(u8, chem_sql, "pdbid") == null);
    try std.testing.expect(std.mem.indexOf(u8, chem_sql, "@key@") == null);
    const entry_sql = schemaSqlFor(.entry);
    try std.testing.expect(std.mem.indexOf(u8, entry_sql, "pdbid text primary key,") != null);
    try std.testing.expect(std.mem.indexOf(u8, entry_sql, "zmine_atom_site_summary") != null);
    try std.testing.expect(std.mem.indexOf(u8, entry_sql, "block_id") == null);
    try std.testing.expect(std.mem.indexOf(u8, entry_sql, "zmine_chem_smiles") == null);
    try std.testing.expect(std.mem.indexOf(u8, keyedFor(.chem, copy_block_sql), "copy zmine_block (\n    block_id,") != null);
}

test "every category's widest copy statement fits the statement buffer" {
    var buffer: [max_copy_sql_bytes]u8 = undefined;
    var longest: usize = 0;
    for (catalog.categories, 0..) |category, index| {
        const items = try std.testing.allocator.alloc(u16, category.items.len);
        defer std.testing.allocator.free(items);
        for (items, 0..) |*item, item_index| item.* = @intCast(item_index);
        const table: category_rows.Table = .{
            .category = @intCast(index),
            .items = items,
            .row_count = 0,
            .bytes = &.{},
        };
        longest = @max(longest, (try categoryCopySql(&buffer, .entry, &table)).len);
    }
    try std.testing.expect(longest < max_copy_sql_bytes / 2);

    var items = [_]u16{ 0, 1 };
    const sql = try categoryCopySql(&buffer, .entry, &.{
        .category = @intCast(catalog.findCategoryIndex("entity").?),
        .items = &items,
        .row_count = 0,
        .bytes = &.{},
    });
    try std.testing.expect(std.mem.startsWith(u8, sql, "copy \"entity\" (pdbid, \""));
    try std.testing.expect(std.mem.endsWith(u8, sql, "\") from stdin binary"));
}

test "one statement deletes blocks from every selected category table" {
    var selection = Selection.none;
    try selection.add("entity");
    try selection.add("cell");
    const sql = try deleteCategoryRowsSqlAlloc(std.testing.allocator, .entry, &selection);
    defer std.testing.allocator.free(sql);
    var expected_buffer: [256]u8 = undefined;
    const expected = try std.fmt.bufPrint(
        &expected_buffer,
        "with d{d} as (delete from \"cell\" where pdbid = any ($1::text[])), " ++
            "d{d} as (delete from \"entity\" where pdbid = any ($1::text[])) select 1",
        .{ catalog.findCategoryIndex("cell").?, catalog.findCategoryIndex("entity").? },
    );
    try std.testing.expectEqualStrings(expected, sql);
}

test "stored selection text is validated before tables are dropped" {
    const sql = try dropCategoryTablesSqlAlloc(std.testing.allocator, "cell,entity");
    defer std.testing.allocator.free(sql);
    try std.testing.expectEqualStrings("drop table if exists \"cell\";\ndrop table if exists \"entity\";\n", sql);

    const empty = try dropCategoryTablesSqlAlloc(std.testing.allocator, "");
    defer std.testing.allocator.free(empty);
    try std.testing.expectEqualStrings("", empty);

    for ([_][]const u8{ "cell,", "Entity", "zmine_block", "cell; drop table x" }) |text| {
        try std.testing.expectError(
            error.InvalidSchemaMetadata,
            dropCategoryTablesSqlAlloc(std.testing.allocator, text),
        );
    }
}
