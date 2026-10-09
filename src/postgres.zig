//! Provisional PostgreSQL sink for the database-free ingest results.
//!
//! zmine's own tables are prefixed `zmine_`. Each selected mmCIF category has
//! a table named after it, created from the catalog, with the entry
//! identifier in `pdbid` and one column per item. One parsed input, its
//! provenance, warnings, and every contained block are committed atomically.
//! Record ordinals are zero-based positions in deterministic ingest-result
//! slices.

const std = @import("std");
const pg = @import("pg");
const ingest = @import("ingest.zig");
const profile = @import("profile.zig");
const atom_site = @import("summary/atom_site.zig");
const metadata = @import("summary/metadata.zig");
const catalog = @import("catalog.zig");
const category_rows = @import("category/rows.zig");
const Selection = @import("category/selection.zig").Selection;

/// The database layout is provisional, but every installation is explicitly
/// tagged so newer binaries never guess how to write an unknown layout.
pub const schema_version: i64 = 11;

/// Blocks are identified by their data block name compared ASCII
/// case-insensitively, as CIF block codes are.
pub const ConflictPolicy = enum {
    /// Preserve the existing PostgreSQL uniqueness error on a duplicate block.
    @"error",
    /// Delete and reinsert the named block in one transaction.
    replace,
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
};

pub const ImportReceipt = struct {
    run_id: i64,
    blocks_loaded: usize,
};

const create_metadata_sql =
    \\create table zmine_schema_metadata (
    \\    schema_key text primary key check (schema_key = 'zmine'),
    \\    schema_version bigint not null check (schema_version > 0),
    \\    categories text not null
    \\)
;

// Naming rules for the derived-summary tables:
// - one table per summary domain, named `zmine_<domain>_summary`;
// - a table holding one summary group uses that group's field names directly;
// - a table holding several groups prefixes each field with its group name;
// - a category's row count is always `row_count` and its state `state`.
// Group and field names are the ones exported by `summary/atom_site.zig`,
// `summary/metadata.zig`, and the inspect JSON document.
pub const create_schema_sql =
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
    \\    manifest_source text,
    \\    input_ordinal bigint check (input_ordinal is null or input_ordinal >= 0),
    \\    on_conflict text not null check (on_conflict in ('error', 'replace')),
    \\    block_count bigint not null check (block_count >= 0),
    \\    profile_id bigint not null references zmine_profile(profile_id),
    \\    tool text not null,
    \\    tool_version text not null,
    \\    schema_version bigint not null check (schema_version > 0),
    \\    recorded_at timestamptz not null default transaction_timestamp(),
    \\    check ((manifest_source is null) = (input_ordinal is null))
    \\);
    \\create table if not exists zmine_block (
    \\    block_name text primary key,
    \\    block_ordinal bigint not null check (block_ordinal >= 0),
    \\    current_run_id bigint not null references zmine_import_run(run_id)
    \\);
    \\create index if not exists zmine_block_current_run_id_idx
    \\    on zmine_block (current_run_id);
    \\create unique index if not exists zmine_block_name_ci_key
    \\    on zmine_block (lower(block_name collate "C"));
    \\create table if not exists zmine_atom_site_summary (
    \\    block_name text primary key references zmine_block(block_name) on delete cascade,
    \\    row_count bigint not null check (row_count >= 0),
    \\    model_count_state text not null check (model_count_state in ('present', 'unknown')),
    \\    model_count bigint,
    \\    has_altloc boolean not null,
    \\    altloc_id_count bigint not null check (altloc_id_count >= 0),
    \\    altloc_row_count bigint not null check (altloc_row_count >= 0),
    \\    occupancy_state text not null check (occupancy_state in ('present', 'unknown')),
    \\    occupancy_value_count bigint not null check (occupancy_value_count >= 0),
    \\    occupancy_minimum double precision,
    \\    occupancy_maximum double precision,
    \\    occupancy_out_of_range_row_count bigint not null,
    \\    b_iso_or_equiv_state text not null check (b_iso_or_equiv_state in ('present', 'unknown')),
    \\    b_iso_or_equiv_value_count bigint not null check (b_iso_or_equiv_value_count >= 0),
    \\    b_iso_or_equiv_minimum double precision,
    \\    b_iso_or_equiv_maximum double precision,
    \\    b_iso_or_equiv_mean double precision,
    \\    b_iso_or_equiv_negative_row_count bigint not null,
    \\    cartn_bounds_state text not null check (cartn_bounds_state in ('present', 'unknown')),
    \\    cartn_point_count bigint not null check (cartn_point_count >= 0),
    \\    cartn_x_minimum double precision,
    \\    cartn_x_maximum double precision,
    \\    cartn_y_minimum double precision,
    \\    cartn_y_maximum double precision,
    \\    cartn_z_minimum double precision,
    \\    cartn_z_maximum double precision,
    \\    cartn_missing_row_count bigint not null check (cartn_missing_row_count >= 0),
    \\    pdb_ins_code_state text not null check (pdb_ins_code_state in ('present', 'none', 'unknown')),
    \\    has_pdb_ins_code boolean not null,
    \\    pdb_ins_code_row_count bigint not null check (pdb_ins_code_row_count >= 0),
    \\    pdb_ins_code_unreported_row_count bigint not null check (pdb_ins_code_unreported_row_count >= 0),
    \\    group_pdb_atom_row_count bigint not null check (group_pdb_atom_row_count >= 0),
    \\    group_pdb_hetatm_row_count bigint not null check (group_pdb_hetatm_row_count >= 0),
    \\    group_pdb_unknown_row_count bigint not null check (group_pdb_unknown_row_count >= 0),
    \\    element_hydrogen_row_count bigint not null check (element_hydrogen_row_count >= 0),
    \\    element_deuterium_row_count bigint not null check (element_deuterium_row_count >= 0),
    \\    element_heavy_atom_row_count bigint not null check (element_heavy_atom_row_count >= 0),
    \\    element_unknown_type_symbol_row_count bigint not null check (element_unknown_type_symbol_row_count >= 0),
    \\    label_asym_id_count_state text not null check (label_asym_id_count_state in ('present', 'unknown')),
    \\    label_asym_id_count bigint,
    \\    auth_asym_id_count_state text not null check (auth_asym_id_count_state in ('present', 'unknown')),
    \\    auth_asym_id_count bigint,
    \\    check (
    \\        (model_count_state = 'present' and model_count is not null and model_count >= 0)
    \\        or (model_count_state = 'unknown' and model_count is null)
    \\    ),
    \\    check (
    \\        has_altloc = (altloc_row_count > 0)
    \\        and (altloc_id_count > 0) = (altloc_row_count > 0)
    \\        and altloc_id_count <= altloc_row_count
    \\        and altloc_row_count <= row_count
    \\    ),
    \\    check (
    \\        occupancy_value_count <= row_count
    \\        and occupancy_out_of_range_row_count between 0 and occupancy_value_count
    \\        and (
    \\            (occupancy_state = 'unknown' and occupancy_value_count = 0
    \\                and occupancy_minimum is null and occupancy_maximum is null)
    \\            or (occupancy_state = 'present' and occupancy_value_count > 0
    \\                and occupancy_minimum is not null and occupancy_maximum is not null
    \\                and occupancy_minimum > '-Infinity'::double precision
    \\                and occupancy_minimum < 'Infinity'::double precision
    \\                and occupancy_maximum > '-Infinity'::double precision
    \\                and occupancy_maximum < 'Infinity'::double precision
    \\                and occupancy_minimum <= occupancy_maximum)
    \\        )
    \\    ),
    \\    check (
    \\        b_iso_or_equiv_value_count <= row_count
    \\        and b_iso_or_equiv_negative_row_count between 0 and b_iso_or_equiv_value_count
    \\        and (
    \\            (b_iso_or_equiv_state = 'unknown' and b_iso_or_equiv_value_count = 0
    \\                and b_iso_or_equiv_minimum is null and b_iso_or_equiv_maximum is null
    \\                and b_iso_or_equiv_mean is null)
    \\            or (b_iso_or_equiv_state = 'present' and b_iso_or_equiv_value_count > 0
    \\                and b_iso_or_equiv_minimum is not null and b_iso_or_equiv_maximum is not null
    \\                and b_iso_or_equiv_mean is not null
    \\                and b_iso_or_equiv_minimum > '-Infinity'::double precision
    \\                and b_iso_or_equiv_minimum < 'Infinity'::double precision
    \\                and b_iso_or_equiv_maximum > '-Infinity'::double precision
    \\                and b_iso_or_equiv_maximum < 'Infinity'::double precision
    \\                and b_iso_or_equiv_mean >= b_iso_or_equiv_minimum
    \\                and b_iso_or_equiv_mean <= b_iso_or_equiv_maximum)
    \\        )
    \\    ),
    \\    check (
    \\        cartn_point_count + cartn_missing_row_count = row_count
    \\        and (
    \\            (cartn_bounds_state = 'unknown' and cartn_point_count = 0
    \\                and cartn_x_minimum is null and cartn_x_maximum is null
    \\                and cartn_y_minimum is null and cartn_y_maximum is null
    \\                and cartn_z_minimum is null and cartn_z_maximum is null)
    \\            or (cartn_bounds_state = 'present' and cartn_point_count > 0
    \\                and cartn_x_minimum is not null and cartn_x_maximum is not null
    \\                and cartn_y_minimum is not null and cartn_y_maximum is not null
    \\                and cartn_z_minimum is not null and cartn_z_maximum is not null
    \\                and cartn_x_minimum > '-Infinity'::double precision
    \\                and cartn_x_minimum < 'Infinity'::double precision
    \\                and cartn_x_maximum > '-Infinity'::double precision
    \\                and cartn_x_maximum < 'Infinity'::double precision
    \\                and cartn_y_minimum > '-Infinity'::double precision
    \\                and cartn_y_minimum < 'Infinity'::double precision
    \\                and cartn_y_maximum > '-Infinity'::double precision
    \\                and cartn_y_maximum < 'Infinity'::double precision
    \\                and cartn_z_minimum > '-Infinity'::double precision
    \\                and cartn_z_minimum < 'Infinity'::double precision
    \\                and cartn_z_maximum > '-Infinity'::double precision
    \\                and cartn_z_maximum < 'Infinity'::double precision
    \\                and cartn_x_minimum <= cartn_x_maximum
    \\                and cartn_y_minimum <= cartn_y_maximum
    \\                and cartn_z_minimum <= cartn_z_maximum)
    \\        )
    \\    ),
    \\    check (
    \\        pdb_ins_code_row_count + pdb_ins_code_unreported_row_count <= row_count
    \\        and has_pdb_ins_code = (pdb_ins_code_row_count > 0)
    \\        and (
    \\            (pdb_ins_code_state = 'present' and pdb_ins_code_row_count > 0)
    \\            or (pdb_ins_code_state = 'none' and pdb_ins_code_row_count = 0
    \\                and pdb_ins_code_unreported_row_count = 0 and row_count > 0)
    \\            or (pdb_ins_code_state = 'unknown' and pdb_ins_code_row_count = 0
    \\                and (pdb_ins_code_unreported_row_count > 0 or row_count = 0))
    \\        )
    \\    ),
    \\    check (
    \\        group_pdb_atom_row_count + group_pdb_hetatm_row_count
    \\            + group_pdb_unknown_row_count = row_count
    \\    ),
    \\    check (
    \\        element_hydrogen_row_count + element_deuterium_row_count
    \\            + element_heavy_atom_row_count + element_unknown_type_symbol_row_count
    \\            = row_count
    \\    ),
    \\    check (
    \\        (label_asym_id_count_state = 'present' and label_asym_id_count is not null
    \\            and label_asym_id_count > 0 and label_asym_id_count <= row_count)
    \\        or (label_asym_id_count_state = 'unknown' and label_asym_id_count is null)
    \\    ),
    \\    check (
    \\        (auth_asym_id_count_state = 'present' and auth_asym_id_count is not null
    \\            and auth_asym_id_count > 0 and auth_asym_id_count <= row_count)
    \\        or (auth_asym_id_count_state = 'unknown' and auth_asym_id_count is null)
    \\    )
    \\);
    \\create table if not exists zmine_struct_conn_summary (
    \\    block_name text primary key references zmine_block(block_name) on delete cascade,
    \\    state text not null check (state in ('not_reported', 'reported')),
    \\    row_count bigint check (row_count >= 0),
    \\    covalent_row_count bigint not null check (covalent_row_count >= 0),
    \\    disulfide_row_count bigint not null check (disulfide_row_count >= 0),
    \\    metal_coordination_row_count bigint not null check (metal_coordination_row_count >= 0),
    \\    hydrogen_bond_row_count bigint not null check (hydrogen_bond_row_count >= 0),
    \\    other_or_unreported_type_row_count bigint not null check (other_or_unreported_type_row_count >= 0),
    \\    complete_pair_row_count bigint not null check (complete_pair_row_count >= 0),
    \\    missing_endpoint_row_count bigint not null check (missing_endpoint_row_count >= 0),
    \\    partner3_row_count bigint not null check (partner3_row_count >= 0),
    \\    check ((state = 'reported') = (row_count is not null)),
    \\    check (
    \\        covalent_row_count + disulfide_row_count + metal_coordination_row_count
    \\            + hydrogen_bond_row_count + other_or_unreported_type_row_count
    \\            = coalesce(row_count, 0)
    \\    ),
    \\    check (complete_pair_row_count + missing_endpoint_row_count = coalesce(row_count, 0)),
    \\    check (partner3_row_count <= coalesce(row_count, 0))
    \\);
    \\create table if not exists zmine_struct_conn_edge (
    \\    block_name text not null references zmine_block(block_name) on delete cascade,
    \\    conn_type text not null check (conn_type in (
    \\        'covalent', 'disulfide', 'metal_coordination',
    \\        'hydrogen_bond', 'other_or_unreported'
    \\    )),
    \\    label_asym_id_a text not null,
    \\    label_asym_id_b text not null,
    \\    row_count bigint not null check (row_count > 0),
    \\    primary key (block_name, conn_type, label_asym_id_a, label_asym_id_b),
    \\    check (label_asym_id_a <= label_asym_id_b)
    \\);
    \\create table if not exists zmine_unobserved_summary (
    \\    block_name text primary key references zmine_block(block_name) on delete cascade,
    \\    residue_state text not null check (residue_state in ('not_reported', 'reported')),
    \\    residue_row_count bigint check (residue_row_count >= 0),
    \\    residue_unobserved_row_count bigint not null check (residue_unobserved_row_count >= 0),
    \\    residue_zero_occupancy_row_count bigint not null check (residue_zero_occupancy_row_count >= 0),
    \\    residue_unknown_occupancy_flag_row_count bigint not null check (residue_unknown_occupancy_flag_row_count >= 0),
    \\    residue_polymer_row_count bigint not null check (residue_polymer_row_count >= 0),
    \\    residue_nonpolymer_row_count bigint not null check (residue_nonpolymer_row_count >= 0),
    \\    residue_unknown_polymer_flag_row_count bigint not null check (residue_unknown_polymer_flag_row_count >= 0),
    \\    atom_state text not null check (atom_state in ('not_reported', 'reported')),
    \\    atom_row_count bigint check (atom_row_count >= 0),
    \\    atom_unobserved_row_count bigint not null check (atom_unobserved_row_count >= 0),
    \\    atom_zero_occupancy_row_count bigint not null check (atom_zero_occupancy_row_count >= 0),
    \\    atom_unknown_occupancy_flag_row_count bigint not null check (atom_unknown_occupancy_flag_row_count >= 0),
    \\    atom_polymer_row_count bigint not null check (atom_polymer_row_count >= 0),
    \\    atom_nonpolymer_row_count bigint not null check (atom_nonpolymer_row_count >= 0),
    \\    atom_unknown_polymer_flag_row_count bigint not null check (atom_unknown_polymer_flag_row_count >= 0),
    \\    check ((residue_state = 'reported') = (residue_row_count is not null)),
    \\    check ((atom_state = 'reported') = (atom_row_count is not null)),
    \\    check (
    \\        residue_unobserved_row_count + residue_zero_occupancy_row_count
    \\            + residue_unknown_occupancy_flag_row_count = coalesce(residue_row_count, 0)
    \\    ),
    \\    check (
    \\        residue_polymer_row_count + residue_nonpolymer_row_count
    \\            + residue_unknown_polymer_flag_row_count = coalesce(residue_row_count, 0)
    \\    ),
    \\    check (
    \\        atom_unobserved_row_count + atom_zero_occupancy_row_count
    \\            + atom_unknown_occupancy_flag_row_count = coalesce(atom_row_count, 0)
    \\    ),
    \\    check (
    \\        atom_polymer_row_count + atom_nonpolymer_row_count
    \\            + atom_unknown_polymer_flag_row_count = coalesce(atom_row_count, 0)
    \\    )
    \\);
    \\create table if not exists zmine_composition_summary (
    \\    block_name text primary key references zmine_block(block_name) on delete cascade,
    \\    entity_state text not null check (entity_state in ('not_reported', 'reported')),
    \\    entity_row_count bigint check (entity_row_count >= 0),
    \\    entity_polymer_row_count bigint not null check (entity_polymer_row_count >= 0),
    \\    entity_nonpolymer_row_count bigint not null check (entity_nonpolymer_row_count >= 0),
    \\    entity_macrolide_row_count bigint not null check (entity_macrolide_row_count >= 0),
    \\    entity_water_row_count bigint not null check (entity_water_row_count >= 0),
    \\    entity_branched_row_count bigint not null check (entity_branched_row_count >= 0),
    \\    entity_unknown_type_row_count bigint not null check (entity_unknown_type_row_count >= 0),
    \\    struct_asym_state text not null check (struct_asym_state in ('not_reported', 'reported')),
    \\    struct_asym_row_count bigint check (struct_asym_row_count >= 0),
    \\    struct_asym_polymer_row_count bigint not null check (struct_asym_polymer_row_count >= 0),
    \\    struct_asym_nonpolymer_row_count bigint not null check (struct_asym_nonpolymer_row_count >= 0),
    \\    struct_asym_macrolide_row_count bigint not null check (struct_asym_macrolide_row_count >= 0),
    \\    struct_asym_water_row_count bigint not null check (struct_asym_water_row_count >= 0),
    \\    struct_asym_branched_row_count bigint not null check (struct_asym_branched_row_count >= 0),
    \\    struct_asym_unknown_type_row_count bigint not null check (struct_asym_unknown_type_row_count >= 0),
    \\    struct_asym_unresolved_entity_reference_row_count bigint not null check (struct_asym_unresolved_entity_reference_row_count >= 0),
    \\    entity_poly_state text not null check (entity_poly_state in ('not_reported', 'reported')),
    \\    entity_poly_row_count bigint check (entity_poly_row_count >= 0),
    \\    entity_poly_polypeptide_d_row_count bigint not null check (entity_poly_polypeptide_d_row_count >= 0),
    \\    entity_poly_polypeptide_l_row_count bigint not null check (entity_poly_polypeptide_l_row_count >= 0),
    \\    entity_poly_polydeoxyribonucleotide_row_count bigint not null check (entity_poly_polydeoxyribonucleotide_row_count >= 0),
    \\    entity_poly_polyribonucleotide_row_count bigint not null check (entity_poly_polyribonucleotide_row_count >= 0),
    \\    entity_poly_dna_rna_hybrid_row_count bigint not null check (entity_poly_dna_rna_hybrid_row_count >= 0),
    \\    entity_poly_cyclic_pseudo_peptide_row_count bigint not null check (entity_poly_cyclic_pseudo_peptide_row_count >= 0),
    \\    entity_poly_peptide_nucleic_acid_row_count bigint not null check (entity_poly_peptide_nucleic_acid_row_count >= 0),
    \\    entity_poly_other_or_unreported_type_row_count bigint not null check (entity_poly_other_or_unreported_type_row_count >= 0),
    \\    entity_poly_seq_state text not null check (entity_poly_seq_state in ('not_reported', 'reported')),
    \\    entity_poly_seq_row_count bigint check (entity_poly_seq_row_count >= 0),
    \\    check ((entity_state = 'reported') = (entity_row_count is not null)),
    \\    check ((struct_asym_state = 'reported') = (struct_asym_row_count is not null)),
    \\    check ((entity_poly_state = 'reported') = (entity_poly_row_count is not null)),
    \\    check ((entity_poly_seq_state = 'reported') = (entity_poly_seq_row_count is not null)),
    \\    check (
    \\        entity_polymer_row_count + entity_nonpolymer_row_count
    \\            + entity_macrolide_row_count + entity_water_row_count
    \\            + entity_branched_row_count + entity_unknown_type_row_count
    \\            = coalesce(entity_row_count, 0)
    \\    ),
    \\    check (
    \\        struct_asym_polymer_row_count + struct_asym_nonpolymer_row_count
    \\            + struct_asym_macrolide_row_count + struct_asym_water_row_count
    \\            + struct_asym_branched_row_count + struct_asym_unknown_type_row_count
    \\            = coalesce(struct_asym_row_count, 0)
    \\    ),
    \\    check (
    \\        struct_asym_unresolved_entity_reference_row_count
    \\            <= struct_asym_unknown_type_row_count
    \\    ),
    \\    check (
    \\        entity_poly_polypeptide_d_row_count + entity_poly_polypeptide_l_row_count
    \\            + entity_poly_polydeoxyribonucleotide_row_count
    \\            + entity_poly_polyribonucleotide_row_count
    \\            + entity_poly_dna_rna_hybrid_row_count
    \\            + entity_poly_cyclic_pseudo_peptide_row_count
    \\            + entity_poly_peptide_nucleic_acid_row_count
    \\            + entity_poly_other_or_unreported_type_row_count
    \\            = coalesce(entity_poly_row_count, 0)
    \\    )
    \\);
    \\create table if not exists zmine_nonpoly_summary (
    \\    block_name text primary key references zmine_block(block_name) on delete cascade,
    \\    entity_mapping_state text not null check (entity_mapping_state in ('not_reported', 'reported')),
    \\    entity_mapping_row_count bigint check (entity_mapping_row_count >= 0),
    \\    scheme_state text not null check (scheme_state in ('not_reported', 'reported')),
    \\    scheme_row_count bigint check (scheme_row_count >= 0),
    \\    distinct_present_comp_id_count bigint not null check (distinct_present_comp_id_count >= 0),
    \\    mapping_distinct_present_comp_id_count bigint not null check (mapping_distinct_present_comp_id_count >= 0),
    \\    scheme_distinct_present_comp_id_count bigint not null check (scheme_distinct_present_comp_id_count >= 0),
    \\    check ((entity_mapping_state = 'reported') = (entity_mapping_row_count is not null)),
    \\    check ((scheme_state = 'reported') = (scheme_row_count is not null)),
    \\    check (mapping_distinct_present_comp_id_count <= coalesce(entity_mapping_row_count, 0)),
    \\    check (scheme_distinct_present_comp_id_count <= coalesce(scheme_row_count, 0)),
    \\    check (
    \\        distinct_present_comp_id_count >= greatest(
    \\            mapping_distinct_present_comp_id_count,
    \\            scheme_distinct_present_comp_id_count
    \\        )
    \\        and distinct_present_comp_id_count
    \\            <= mapping_distinct_present_comp_id_count
    \\                + scheme_distinct_present_comp_id_count
    \\    )
    \\);
    \\create table if not exists zmine_assembly_summary (
    \\    block_name text primary key references zmine_block(block_name) on delete cascade,
    \\    assembly_state text not null check (assembly_state in ('not_reported', 'reported')),
    \\    assembly_row_count bigint check (assembly_row_count >= 0),
    \\    assembly_gen_state text not null check (assembly_gen_state in ('not_reported', 'reported')),
    \\    assembly_gen_row_count bigint check (assembly_gen_row_count >= 0),
    \\    operator_list_state text not null check (operator_list_state in ('not_reported', 'reported')),
    \\    operator_list_row_count bigint check (operator_list_row_count >= 0),
    \\    check ((assembly_state = 'reported') = (assembly_row_count is not null)),
    \\    check ((assembly_gen_state = 'reported') = (assembly_gen_row_count is not null)),
    \\    check ((operator_list_state = 'reported') = (operator_list_row_count is not null))
    \\);
    \\create table if not exists zmine_secondary_structure_summary (
    \\    block_name text primary key references zmine_block(block_name) on delete cascade,
    \\    struct_conf_state text not null check (struct_conf_state in ('not_reported', 'reported')),
    \\    struct_conf_row_count bigint check (struct_conf_row_count >= 0),
    \\    struct_sheet_state text not null check (struct_sheet_state in ('not_reported', 'reported')),
    \\    struct_sheet_row_count bigint check (struct_sheet_row_count >= 0),
    \\    struct_sheet_range_state text not null check (struct_sheet_range_state in ('not_reported', 'reported')),
    \\    struct_sheet_range_row_count bigint check (struct_sheet_range_row_count >= 0),
    \\    struct_sheet_order_state text not null check (struct_sheet_order_state in ('not_reported', 'reported')),
    \\    struct_sheet_order_row_count bigint check (struct_sheet_order_row_count >= 0),
    \\    struct_sheet_order_parallel_row_count bigint not null check (struct_sheet_order_parallel_row_count >= 0),
    \\    struct_sheet_order_antiparallel_row_count bigint not null check (struct_sheet_order_antiparallel_row_count >= 0),
    \\    struct_sheet_order_unknown_sense_row_count bigint not null check (struct_sheet_order_unknown_sense_row_count >= 0),
    \\    check ((struct_conf_state = 'reported') = (struct_conf_row_count is not null)),
    \\    check ((struct_sheet_state = 'reported') = (struct_sheet_row_count is not null)),
    \\    check ((struct_sheet_range_state = 'reported') = (struct_sheet_range_row_count is not null)),
    \\    check ((struct_sheet_order_state = 'reported') = (struct_sheet_order_row_count is not null)),
    \\    check (
    \\        struct_sheet_order_parallel_row_count
    \\            + struct_sheet_order_antiparallel_row_count
    \\            + struct_sheet_order_unknown_sense_row_count
    \\            = coalesce(struct_sheet_order_row_count, 0)
    \\    )
    \\);
    \\create table if not exists zmine_entry (
    \\    block_name text not null references zmine_block(block_name) on delete cascade,
    \\    ordinal bigint not null check (ordinal >= 0),
    \\    id_state text not null check (id_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    id_value text,
    \\    primary key (block_name, ordinal),
    \\    check ((id_state = 'present') = (id_value is not null))
    \\);
    \\create table if not exists zmine_struct (
    \\    block_name text not null references zmine_block(block_name) on delete cascade,
    \\    ordinal bigint not null check (ordinal >= 0),
    \\    entry_id_state text not null check (entry_id_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    entry_id_value text,
    \\    title_state text not null check (title_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    title_value text,
    \\    pdbx_descriptor_state text not null check (pdbx_descriptor_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    pdbx_descriptor_value text,
    \\    primary key (block_name, ordinal),
    \\    check ((entry_id_state = 'present') = (entry_id_value is not null)),
    \\    check ((title_state = 'present') = (title_value is not null)),
    \\    check ((pdbx_descriptor_state = 'present') = (pdbx_descriptor_value is not null))
    \\);
    \\create table if not exists zmine_entity (
    \\    block_name text not null references zmine_block(block_name) on delete cascade,
    \\    ordinal bigint not null check (ordinal >= 0),
    \\    id_state text not null check (id_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    id_value text,
    \\    type_state text not null check (type_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    type_value text,
    \\    pdbx_description_state text not null check (pdbx_description_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    pdbx_description_value text,
    \\    primary key (block_name, ordinal),
    \\    check ((id_state = 'present') = (id_value is not null)),
    \\    check ((type_state = 'present') = (type_value is not null)),
    \\    check ((pdbx_description_state = 'present') = (pdbx_description_value is not null))
    \\);
    \\create table if not exists zmine_struct_asym (
    \\    block_name text not null references zmine_block(block_name) on delete cascade,
    \\    ordinal bigint not null check (ordinal >= 0),
    \\    id_state text not null check (id_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    id_value text,
    \\    entity_id_state text not null check (entity_id_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    entity_id_value text,
    \\    details_state text not null check (details_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    details_value text,
    \\    primary key (block_name, ordinal),
    \\    check ((id_state = 'present') = (id_value is not null)),
    \\    check ((entity_id_state = 'present') = (entity_id_value is not null)),
    \\    check ((details_state = 'present') = (details_value is not null))
    \\);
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

pub const drop_schema_sql =
    \\drop table if exists zmine_import_warning;
    \\drop table if exists zmine_import_run_block;
    \\drop table if exists zmine_secondary_structure_summary;
    \\drop table if exists zmine_assembly_summary;
    \\drop table if exists zmine_nonpoly_summary;
    \\drop table if exists zmine_composition_summary;
    \\drop table if exists zmine_unobserved_summary;
    \\drop table if exists zmine_struct_conn_edge;
    \\drop table if exists zmine_struct_conn_summary;
    \\drop table if exists zmine_struct_asym;
    \\drop table if exists zmine_entity;
    \\drop table if exists zmine_struct;
    \\drop table if exists zmine_entry;
    \\drop table if exists zmine_atom_site_summary;
    \\drop table if exists zmine_block;
    \\drop table if exists zmine_import_run;
    \\drop table if exists zmine_profile;
    \\drop table if exists zmine_schema_metadata;
;

const copy_block_sql =
    \\copy zmine_block (
    \\    block_name, block_ordinal, current_run_id
    \\) from stdin binary
;

const copy_atom_site_summary_sql =
    \\copy zmine_atom_site_summary (
    \\    block_name, row_count,
    \\    model_count_state, model_count, has_altloc, altloc_id_count,
    \\    altloc_row_count,
    \\    occupancy_state, occupancy_value_count, occupancy_minimum,
    \\    occupancy_maximum, occupancy_out_of_range_row_count,
    \\    b_iso_or_equiv_state, b_iso_or_equiv_value_count,
    \\    b_iso_or_equiv_minimum, b_iso_or_equiv_maximum,
    \\    b_iso_or_equiv_mean, b_iso_or_equiv_negative_row_count,
    \\    cartn_bounds_state, cartn_point_count,
    \\    cartn_x_minimum, cartn_x_maximum,
    \\    cartn_y_minimum, cartn_y_maximum,
    \\    cartn_z_minimum, cartn_z_maximum, cartn_missing_row_count,
    \\    pdb_ins_code_state, has_pdb_ins_code, pdb_ins_code_row_count,
    \\    pdb_ins_code_unreported_row_count,
    \\    group_pdb_atom_row_count, group_pdb_hetatm_row_count,
    \\    group_pdb_unknown_row_count,
    \\    element_hydrogen_row_count, element_deuterium_row_count,
    \\    element_heavy_atom_row_count, element_unknown_type_symbol_row_count,
    \\    label_asym_id_count_state, label_asym_id_count,
    \\    auth_asym_id_count_state, auth_asym_id_count
    \\) from stdin binary
;

const copy_entry_sql =
    \\copy zmine_entry (
    \\    block_name, ordinal, id_state, id_value
    \\) from stdin binary
;

const copy_struct_conn_summary_sql =
    \\copy zmine_struct_conn_summary (
    \\    block_name, state, row_count, covalent_row_count, disulfide_row_count,
    \\    metal_coordination_row_count, hydrogen_bond_row_count,
    \\    other_or_unreported_type_row_count, complete_pair_row_count,
    \\    missing_endpoint_row_count, partner3_row_count
    \\) from stdin binary
;

const copy_struct_conn_edge_sql =
    \\copy zmine_struct_conn_edge (
    \\    block_name, conn_type, label_asym_id_a, label_asym_id_b, row_count
    \\) from stdin binary
;

const copy_unobserved_summary_sql =
    \\copy zmine_unobserved_summary (
    \\    block_name,
    \\    residue_state, residue_row_count, residue_unobserved_row_count,
    \\    residue_zero_occupancy_row_count, residue_unknown_occupancy_flag_row_count,
    \\    residue_polymer_row_count, residue_nonpolymer_row_count,
    \\    residue_unknown_polymer_flag_row_count,
    \\    atom_state, atom_row_count, atom_unobserved_row_count,
    \\    atom_zero_occupancy_row_count, atom_unknown_occupancy_flag_row_count,
    \\    atom_polymer_row_count, atom_nonpolymer_row_count,
    \\    atom_unknown_polymer_flag_row_count
    \\) from stdin binary
;

const copy_composition_summary_sql =
    \\copy zmine_composition_summary (
    \\    block_name, entity_state, entity_row_count,
    \\    entity_polymer_row_count, entity_nonpolymer_row_count,
    \\    entity_macrolide_row_count, entity_water_row_count,
    \\    entity_branched_row_count, entity_unknown_type_row_count,
    \\    struct_asym_state, struct_asym_row_count,
    \\    struct_asym_polymer_row_count, struct_asym_nonpolymer_row_count,
    \\    struct_asym_macrolide_row_count, struct_asym_water_row_count,
    \\    struct_asym_branched_row_count, struct_asym_unknown_type_row_count,
    \\    struct_asym_unresolved_entity_reference_row_count,
    \\    entity_poly_state, entity_poly_row_count,
    \\    entity_poly_polypeptide_d_row_count, entity_poly_polypeptide_l_row_count,
    \\    entity_poly_polydeoxyribonucleotide_row_count,
    \\    entity_poly_polyribonucleotide_row_count,
    \\    entity_poly_dna_rna_hybrid_row_count,
    \\    entity_poly_cyclic_pseudo_peptide_row_count,
    \\    entity_poly_peptide_nucleic_acid_row_count,
    \\    entity_poly_other_or_unreported_type_row_count,
    \\    entity_poly_seq_state, entity_poly_seq_row_count
    \\) from stdin binary
;

const copy_nonpoly_summary_sql =
    \\copy zmine_nonpoly_summary (
    \\    block_name, entity_mapping_state, entity_mapping_row_count,
    \\    scheme_state, scheme_row_count,
    \\    distinct_present_comp_id_count,
    \\    mapping_distinct_present_comp_id_count,
    \\    scheme_distinct_present_comp_id_count
    \\) from stdin binary
;

const copy_assembly_summary_sql =
    \\copy zmine_assembly_summary (
    \\    block_name, assembly_state, assembly_row_count,
    \\    assembly_gen_state, assembly_gen_row_count,
    \\    operator_list_state, operator_list_row_count
    \\) from stdin binary
;

const copy_secondary_structure_summary_sql =
    \\copy zmine_secondary_structure_summary (
    \\    block_name, struct_conf_state, struct_conf_row_count,
    \\    struct_sheet_state, struct_sheet_row_count,
    \\    struct_sheet_range_state, struct_sheet_range_row_count,
    \\    struct_sheet_order_state, struct_sheet_order_row_count,
    \\    struct_sheet_order_parallel_row_count,
    \\    struct_sheet_order_antiparallel_row_count,
    \\    struct_sheet_order_unknown_sense_row_count
    \\) from stdin binary
;

const copy_struct_sql =
    \\copy zmine_struct (
    \\    block_name, ordinal, entry_id_state, entry_id_value,
    \\    title_state, title_value, pdbx_descriptor_state,
    \\    pdbx_descriptor_value
    \\) from stdin binary
;

const copy_entity_sql =
    \\copy zmine_entity (
    \\    block_name, ordinal, id_state, id_value, type_state, type_value,
    \\    pdbx_description_state, pdbx_description_value
    \\) from stdin binary
;

const copy_struct_asym_sql =
    \\copy zmine_struct_asym (
    \\    block_name, ordinal, id_state, id_value, entity_id_state,
    \\    entity_id_value, details_state, details_value
    \\) from stdin binary
;

const copy_import_warning_sql =
    \\copy zmine_import_warning (
    \\    run_id, ordinal, code, message, line_number, column_number
    \\) from stdin binary
;

const copy_import_run_block_sql =
    \\copy zmine_import_run_block (
    \\    run_id, source_block_ordinal, block_ordinal, block_name
    \\) from stdin binary
;

/// Create the zmine tables and one table per selected category, or verify
/// that an existing layout has this version and exactly this selection. The
/// selection of a schema is fixed when it is created; a category table is
/// never added to or adopted into an existing layout.
pub fn createSchema(conn: *pg.Conn, selection: *const Selection) !void {
    const allocator = std.heap.page_allocator;
    const categories = try selection.textAlloc(allocator);
    defer allocator.free(categories);

    try conn.begin();
    errdefer conn.rollback() catch {};

    try pinTargetSchema(conn);
    const state = try inspectSchemaState(conn, categories, selection.count());
    if (state.has_metadata) {
        try requireSchema(conn, categories);
        if (!state.has_all_data_tables) return error.IncompleteSchema;
        _ = try conn.exec(create_schema_sql, .{});
    } else {
        // Refuse to assign a version to an unversioned/partially-known layout.
        // A migration must make that decision explicitly.
        if (state.has_any_data_tables) return error.SchemaVersionMissing;
        _ = try conn.exec(create_metadata_sql, .{});
        _ = try conn.exec(
            "insert into zmine_schema_metadata (schema_key, schema_version, categories) values ('zmine', $1, $2)",
            .{ schema_version, @as([]const u8, categories) },
        );
        try requireSchema(conn, categories);
        _ = try conn.exec(create_schema_sql, .{});
        // A plain `create table` fails if the target schema already has a
        // relation named like a selected category.
        const ddl = try categoryTablesSqlAlloc(allocator, selection);
        defer allocator.free(ddl);
        if (ddl.len != 0) _ = try conn.exec(ddl, .{});
    }
    try conn.commit();
}

/// Drop the zmine tables and the category tables the schema was created with.
pub fn dropSchema(conn: *pg.Conn) !void {
    const allocator = std.heap.page_allocator;
    try conn.begin();
    errdefer conn.rollback() catch {};

    try pinTargetSchema(conn);
    try requireSchema(conn, null);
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
    if (drop_categories.len != 0) _ = try conn.exec(drop_categories, .{});
    _ = try conn.exec(drop_schema_sql, .{});
    try conn.commit();
}

fn pgTypeName(column_type: catalog.ColumnType) []const u8 {
    return switch (column_type) {
        .text => "text",
        .integer => "bigint",
        .float => "double precision",
        .date => "date",
        .boolean => "boolean",
    };
}

/// DDL for the tables of the selected categories. Every identifier comes
/// from the catalog and matches `[a-z0-9_]+`; all are quoted because a few
/// are reserved words.
///
/// `pdbid` deliberately has no foreign key to `zmine_block`. The check it
/// adds to every inserted row doubled the load time of a 2,000-entry sample
/// with every category selected. Rows are only written together with their
/// block, and `deleteBlock` removes them with it.
pub fn categoryTablesSqlAlloc(allocator: std.mem.Allocator, selection: *const Selection) ![]u8 {
    var sql: std.Io.Writer.Allocating = .init(allocator);
    defer sql.deinit();
    const writer = &sql.writer;
    for (catalog.categories, 0..) |category, index| {
        if (!selection.contains(index)) continue;
        writer.print(
            "create table \"{s}\" (\n    " ++ catalog.entry_key_column ++ " text not null",
            .{category.name},
        ) catch return error.OutOfMemory;
        for (category.items) |*item| {
            writer.print(",\n    \"{s}\" {s}", .{ item.storedColumn(), pgTypeName(item.column_type) }) catch
                return error.OutOfMemory;
        }
        writer.print(
            "\n);\ncreate index on \"{s}\" (" ++ catalog.entry_key_column ++ ");\n",
            .{category.name},
        ) catch return error.OutOfMemory;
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
const copy_chunk_bytes = 64 * 1024;

fn categoryCopySql(buffer: []u8, table: *const category_rows.Table) ![]const u8 {
    const category = catalog.categories[table.category];
    var writer: std.Io.Writer = .fixed(buffer);
    try writer.print("copy \"{s}\" (" ++ catalog.entry_key_column, .{category.name});
    for (table.items) |item| try writer.print(", \"{s}\"", .{category.items[item].storedColumn()});
    try writer.writeAll(") from stdin binary");
    return writer.buffered();
}

/// Send tuples that are already in binary COPY layout.
fn copyTuples(conn: *pg.Conn, sql: []const u8, bytes: []const u8, row_count: u64) !void {
    // pg.zig encodes rows from column types fixed at compile time. Rows of a
    // catalog table are encoded while parsing, so open a COPY with no column
    // types and append the tuples to its buffer, after the header it wrote.
    var copy = try conn.copyIn(sql, .{});
    defer copy.deinit();
    var rest = bytes;
    while (rest.len != 0) {
        const chunk = rest[0..@min(rest.len, copy_chunk_bytes)];
        rest = rest[chunk.len..];
        try copy._buf.write(chunk);
        try copy.flush();
    }
    try expectCopied(row_count, try copy.finish());
}

fn copyCategoryTables(conn: *pg.Conn, block: *const ingest.BlockResult) !void {
    var buffer: [max_copy_sql_bytes]u8 = undefined;
    for (block.categories.tables) |*table| {
        if (table.row_count == 0) continue;
        const sql = categoryCopySql(&buffer, table) catch return error.CopyStatementTooLong;
        try copyTuples(conn, sql, table.bytes, table.row_count);
    }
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
    try conn.begin();
    errdefer conn.rollback() catch {};

    try pinTargetSchema(conn);
    try requireSchema(conn, categories);
    const run_id = try insertImportRun(conn, options, resolved_profile_json, results.blocks.len);
    try copyImportWarnings(conn, run_id, options.warnings);
    for (results.blocks, 0..) |*block, source_block_ordinal| {
        const block_ordinal = std.math.add(
            usize,
            options.first_block_ordinal,
            source_block_ordinal,
        ) catch return error.ValueOutOfRange;
        if (options.on_conflict == .replace) try deleteBlock(conn, block.name, options.categories);
        try copyBlockRecords(conn, block, block_ordinal, run_id);
    }
    try copyImportRunBlocks(conn, run_id, results, options.first_block_ordinal);

    try conn.commit();
    return .{ .run_id = run_id, .blocks_loaded = results.blocks.len };
}

/// Delete the live block with this name, compared ASCII case-insensitively,
/// and everything it owns. The zmine tables follow by cascade; the category
/// tables have no foreign key and are cleared here, by the name the block
/// was stored under.
fn deleteBlock(conn: *pg.Conn, name: []const u8, categories: *const Selection) !void {
    const allocator = std.heap.page_allocator;
    const stored_name = blk: {
        var result = try conn.query(
            \\delete from zmine_block
            \\where lower(block_name collate "C") = lower($1::text collate "C")
            \\returning block_name
        , .{name});
        defer result.deinit();
        const row = (try result.next()) orelse return;
        const copy = try allocator.dupe(u8, try row.get([]const u8, 0));
        errdefer allocator.free(copy);
        // The case-insensitive unique index allows one such block at most.
        if (try result.next() != null) return error.InvalidBlockIdentity;
        break :blk copy;
    };
    defer allocator.free(stored_name);
    if (categories.count() == 0) return;

    const sql = try deleteCategoryRowsSqlAlloc(allocator, categories);
    defer allocator.free(sql);
    _ = try conn.exec(sql, .{@as([]const u8, stored_name)});
}

/// One statement that deletes an entry's rows from every selected category
/// table; `$1` is the entry identifier.
fn deleteCategoryRowsSqlAlloc(allocator: std.mem.Allocator, selection: *const Selection) ![]u8 {
    var sql: std.Io.Writer.Allocating = .init(allocator);
    defer sql.deinit();
    const writer = &sql.writer;
    var first = true;
    for (catalog.categories, 0..) |category, index| {
        if (!selection.contains(index)) continue;
        writer.print("{s} d{d} as (delete from \"{s}\" where " ++ catalog.entry_key_column ++ " = $1)", .{
            if (first) "with" else ",",
            index,
            category.name,
        }) catch return error.OutOfMemory;
        first = false;
    }
    writer.writeAll(" select 1") catch return error.OutOfMemory;
    return sql.toOwnedSlice();
}

fn copyBlockRecords(
    conn: *pg.Conn,
    block: *const ingest.BlockResult,
    block_ordinal: usize,
    run_id: i64,
) !void {
    try copyBlock(conn, block, block_ordinal, run_id);
    try copyAtomSiteSummary(conn, block);
    try copyMetadataSummaries(conn, block);
    try copyEntries(conn, block);
    try copyStructs(conn, block);
    try copyEntities(conn, block);
    try copyStructAsym(conn, block);
    try copyCategoryTables(conn, block);
}

fn insertImportRun(
    conn: *pg.Conn,
    options: ImportOptions,
    resolved_profile_json: []const u8,
    block_count: usize,
) !i64 {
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
        \\    profile_id, tool, tool_version, schema_version
        \\) values (
        \\    $1, $2, $3, $4, $5,
        \\    coalesce(
        \\        (select profile_id from new_profile),
        \\        (select profile_id from zmine_profile where profile_digest = $6)
        \\    ),
        \\    $9, $10, $11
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
        \\        'zmine_atom_site_summary', 'zmine_entry',
        \\        'zmine_struct', 'zmine_entity', 'zmine_struct_asym',
        \\        'zmine_struct_conn_summary', 'zmine_struct_conn_edge',
        \\        'zmine_unobserved_summary', 'zmine_composition_summary',
        \\        'zmine_nonpoly_summary', 'zmine_assembly_summary',
        \\        'zmine_secondary_structure_summary',
        \\        'zmine_profile', 'zmine_import_run',
        \\        'zmine_import_run_block', 'zmine_import_warning'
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

fn inspectSchemaState(conn: *pg.Conn, categories: []const u8, category_count: usize) !SchemaState {
    var result = try conn.query(
        \\select
        \\    to_regclass('zmine_schema_metadata') is not null,
        \\    num_nonnulls(
        \\        to_regclass('zmine_block'),
        \\        to_regclass('zmine_atom_site_summary'),
        \\        to_regclass('zmine_entry'),
        \\        to_regclass('zmine_struct'),
        \\        to_regclass('zmine_entity'),
        \\        to_regclass('zmine_struct_asym'),
        \\        to_regclass('zmine_struct_conn_summary'),
        \\        to_regclass('zmine_struct_conn_edge'),
        \\        to_regclass('zmine_unobserved_summary'),
        \\        to_regclass('zmine_composition_summary'),
        \\        to_regclass('zmine_nonpoly_summary'),
        \\        to_regclass('zmine_assembly_summary'),
        \\        to_regclass('zmine_secondary_structure_summary'),
        \\        to_regclass('zmine_profile'),
        \\        to_regclass('zmine_import_run'),
        \\        to_regclass('zmine_import_run_block'),
        \\        to_regclass('zmine_import_warning')
        \\    ) > 0,
        \\    num_nonnulls(
        \\        to_regclass('zmine_block'),
        \\        to_regclass('zmine_atom_site_summary'),
        \\        to_regclass('zmine_entry'),
        \\        to_regclass('zmine_struct'),
        \\        to_regclass('zmine_entity'),
        \\        to_regclass('zmine_struct_asym'),
        \\        to_regclass('zmine_struct_conn_summary'),
        \\        to_regclass('zmine_struct_conn_edge'),
        \\        to_regclass('zmine_unobserved_summary'),
        \\        to_regclass('zmine_composition_summary'),
        \\        to_regclass('zmine_nonpoly_summary'),
        \\        to_regclass('zmine_assembly_summary'),
        \\        to_regclass('zmine_secondary_structure_summary'),
        \\        to_regclass('zmine_profile'),
        \\        to_regclass('zmine_import_run'),
        \\        to_regclass('zmine_import_run_block'),
        \\        to_regclass('zmine_import_warning')
        \\    ) = 17
        \\    and (
        \\        select count(*)
        \\        from unnest(string_to_array($1::text, ',')) as wanted(name)
        \\        join pg_catalog.pg_class c on c.relname = wanted.name and c.relkind = 'r'
        \\        join pg_catalog.pg_namespace n
        \\          on n.oid = c.relnamespace and n.nspname = current_schema()
        \\    ) = $2::bigint
    , .{ categories, try toI64(category_count) });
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

/// Verifies the schema version and, when `categories` is given, that the
/// schema was created with that selection text. It locks the metadata row
/// until the transaction ends, so that writers to one zmine schema run one
/// at a time.
fn requireSchema(conn: *pg.Conn, categories: ?[]const u8) !void {
    // The selection is read through the row's JSON form so that a layout
    // from before the column existed is reported by its version.
    var result = try conn.query(
        \\select
        \\    schema_version,
        \\    coalesce(to_jsonb(m) ->> 'categories' = $1::text, $1::text is null)
        \\from zmine_schema_metadata m
        \\where schema_key = 'zmine'
        \\for update
    , .{categories});
    defer result.deinit();

    const row = (try result.next()) orelse return error.SchemaVersionMissing;
    const actual = try row.get(i64, 0);
    const same_selection = try row.get(bool, 1);
    var has_extra = false;
    while (try result.next()) |_| has_extra = true;
    if (has_extra) return error.InvalidSchemaMetadata;
    if (actual != schema_version) return error.UnsupportedSchemaVersion;
    if (!same_selection) return error.CategorySelectionMismatch;
}

fn copyImportWarnings(conn: *pg.Conn, run_id: i64, warnings: []const ImportWarning) !void {
    if (warnings.len == 0) return;
    var copy = try conn.copyIn(
        copy_import_warning_sql,
        .{ i64, i64, []const u8, []const u8, ?i64, ?i64 },
    );
    defer copy.deinit();
    for (warnings, 0..) |warning, ordinal| {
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
            line,
            column,
        });
    }
    try expectCopied(warnings.len, try copy.finish());
}

fn copyImportRunBlocks(
    conn: *pg.Conn,
    run_id: i64,
    results: *const ingest.Results,
    first_block_ordinal: usize,
) !void {
    if (results.blocks.len == 0) return;
    var copy = try conn.copyIn(
        copy_import_run_block_sql,
        .{ i64, i64, i64, []const u8 },
    );
    defer copy.deinit();
    for (results.blocks, 0..) |*block, source_block_ordinal| {
        const block_ordinal = std.math.add(
            usize,
            first_block_ordinal,
            source_block_ordinal,
        ) catch return error.ValueOutOfRange;
        try copy.writeRow(.{
            run_id,
            try toI64(source_block_ordinal),
            try toI64(block_ordinal),
            @as([]const u8, block.name),
        });
    }
    try expectCopied(results.blocks.len, try copy.finish());
}

fn copyBlock(
    conn: *pg.Conn,
    block: *const ingest.BlockResult,
    block_ordinal: usize,
    run_id: i64,
) !void {
    var copy = try conn.copyIn(copy_block_sql, .{ []const u8, i64, i64 });
    defer copy.deinit();
    try copy.writeRow(.{
        @as([]const u8, block.name),
        try toI64(block_ordinal),
        run_id,
    });
    try expectCopied(1, try copy.finish());
}

const CountColumns = struct {
    state: []const u8,
    value: ?i64,
};

fn countColumns(count: anytype) !CountColumns {
    return switch (count) {
        .unknown => .{ .state = "unknown", .value = null },
        .present => |value| .{ .state = "present", .value = try toI64(value) },
    };
}

/// A block that does not report `atom_site` has no row in this table.
fn copyAtomSiteSummary(conn: *pg.Conn, block: *const ingest.BlockResult) !void {
    const summary = block.atom_summary orelse return;
    const model_count = try countColumns(summary.model_count);
    const label_asym_id_count = try countColumns(summary.label_asym_id_count);
    const auth_asym_id_count = try countColumns(summary.auth_asym_id_count);
    const minimum = summary.cartn_bounds.minimum;
    const maximum = summary.cartn_bounds.maximum;

    var copy = try conn.copyIn(
        copy_atom_site_summary_sql,
        .{
            []const u8,
            i64,
            []const u8,
            ?i64,
            bool,
            i64,
            i64,
            []const u8,
            i64,
            ?f64,
            ?f64,
            i64,
            []const u8,
            i64,
            ?f64,
            ?f64,
            ?f64,
            i64,
            []const u8,
            i64,
            ?f64,
            ?f64,
            ?f64,
            ?f64,
            ?f64,
            ?f64,
            i64,
            []const u8,
            bool,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            []const u8,
            ?i64,
            []const u8,
            ?i64,
        },
    );
    defer copy.deinit();
    try copy.writeRow(.{
        @as([]const u8, block.name),
        try toI64(summary.row_count),
        model_count.state,
        model_count.value,
        summary.has_altloc,
        try toI64(summary.altloc_id_count),
        try toI64(summary.altloc_row_count),
        numericStateName(summary.occupancy.state),
        try toI64(summary.occupancy.value_count),
        summary.occupancy.minimum,
        summary.occupancy.maximum,
        try toI64(summary.occupancy.out_of_range_row_count),
        numericStateName(summary.b_iso_or_equiv.state),
        try toI64(summary.b_iso_or_equiv.value_count),
        summary.b_iso_or_equiv.minimum,
        summary.b_iso_or_equiv.maximum,
        summary.b_iso_or_equiv.mean,
        try toI64(summary.b_iso_or_equiv.negative_row_count),
        numericStateName(summary.cartn_bounds.state),
        try toI64(summary.cartn_bounds.point_count),
        if (minimum) |point| @as(?f64, point.x) else null,
        if (maximum) |point| @as(?f64, point.x) else null,
        if (minimum) |point| @as(?f64, point.y) else null,
        if (maximum) |point| @as(?f64, point.y) else null,
        if (minimum) |point| @as(?f64, point.z) else null,
        if (maximum) |point| @as(?f64, point.z) else null,
        try toI64(summary.cartn_bounds.missing_row_count),
        insertionCodeStateName(summary.insertion_code.state),
        summary.insertion_code.has_pdb_ins_code,
        try toI64(summary.insertion_code.pdb_ins_code_row_count),
        try toI64(summary.insertion_code.unreported_row_count),
        try toI64(summary.group_pdb.atom_row_count),
        try toI64(summary.group_pdb.hetatm_row_count),
        try toI64(summary.group_pdb.unknown_row_count),
        try toI64(summary.element.hydrogen_row_count),
        try toI64(summary.element.deuterium_row_count),
        try toI64(summary.element.heavy_atom_row_count),
        try toI64(summary.element.unknown_type_symbol_row_count),
        label_asym_id_count.state,
        label_asym_id_count.value,
        auth_asym_id_count.state,
        auth_asym_id_count.value,
    });
    try expectCopied(1, try copy.finish());
}

fn conflictPolicyName(policy: ConflictPolicy) []const u8 {
    return switch (policy) {
        .@"error" => "error",
        .replace => "replace",
    };
}

fn numericStateName(state: atom_site.NumericState) []const u8 {
    return switch (state) {
        .unknown => "unknown",
        .present => "present",
    };
}

fn insertionCodeStateName(state: atom_site.InsertionCodeState) []const u8 {
    return switch (state) {
        .unknown => "unknown",
        .none => "none",
        .present => "present",
    };
}

fn metadataStateName(state: metadata.CategoryState) []const u8 {
    return switch (state) {
        .not_reported => "not_reported",
        .reported => "reported",
    };
}

fn optionalCount(value: ?u64) !?i64 {
    return if (value) |count| try toI64(count) else null;
}

fn connTypeName(conn_type: metadata.ConnType) []const u8 {
    return switch (conn_type) {
        .covalent => "covalent",
        .disulfide => "disulfide",
        .metal_coordination => "metal_coordination",
        .hydrogen_bond => "hydrogen_bond",
        .other_or_unreported => "other_or_unreported",
    };
}

fn copyMetadataSummaries(conn: *pg.Conn, block: *const ingest.BlockResult) !void {
    const summary = &block.metadata_summary;
    {
        var copy = try conn.copyIn(copy_struct_conn_summary_sql, .{
            []const u8, []const u8, ?i64,
            i64,        i64,        i64,
            i64,        i64,        i64,
            i64,        i64,
        });
        defer copy.deinit();
        try copy.writeRow(.{
            @as([]const u8, block.name),
            metadataStateName(summary.struct_conn.state),
            try optionalCount(summary.struct_conn.row_count),
            try toI64(summary.struct_conn.covalent_row_count),
            try toI64(summary.struct_conn.disulfide_row_count),
            try toI64(summary.struct_conn.metal_coordination_row_count),
            try toI64(summary.struct_conn.hydrogen_bond_row_count),
            try toI64(summary.struct_conn.other_or_unreported_type_row_count),
            try toI64(summary.struct_conn.complete_pair_row_count),
            try toI64(summary.struct_conn.missing_endpoint_row_count),
            try toI64(summary.struct_conn.partner3_row_count),
        });
        try expectCopied(1, try copy.finish());
    }
    if (summary.struct_conn.edges.len != 0) {
        var copy = try conn.copyIn(copy_struct_conn_edge_sql, .{
            []const u8, []const u8, []const u8, []const u8, i64,
        });
        defer copy.deinit();
        for (summary.struct_conn.edges) |edge| try copy.writeRow(.{
            @as([]const u8, block.name),
            connTypeName(edge.conn_type),
            @as([]const u8, edge.label_asym_id_a),
            @as([]const u8, edge.label_asym_id_b),
            try toI64(edge.row_count),
        });
        try expectCopied(summary.struct_conn.edges.len, try copy.finish());
    }
    {
        const residues = summary.unobserved_residues;
        const atoms = summary.unobserved_atoms;
        var copy = try conn.copyIn(copy_unobserved_summary_sql, .{
            []const u8,
            []const u8,
            ?i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            []const u8,
            ?i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
        });
        defer copy.deinit();
        try copy.writeRow(.{
            @as([]const u8, block.name),
            metadataStateName(residues.state),
            try optionalCount(residues.row_count),
            try toI64(residues.unobserved_row_count),
            try toI64(residues.zero_occupancy_row_count),
            try toI64(residues.unknown_occupancy_flag_row_count),
            try toI64(residues.polymer_row_count),
            try toI64(residues.nonpolymer_row_count),
            try toI64(residues.unknown_polymer_flag_row_count),
            metadataStateName(atoms.state),
            try optionalCount(atoms.row_count),
            try toI64(atoms.unobserved_row_count),
            try toI64(atoms.zero_occupancy_row_count),
            try toI64(atoms.unknown_occupancy_flag_row_count),
            try toI64(atoms.polymer_row_count),
            try toI64(atoms.nonpolymer_row_count),
            try toI64(atoms.unknown_polymer_flag_row_count),
        });
        try expectCopied(1, try copy.finish());
    }
    {
        const entity = summary.entity;
        const asym = summary.struct_asym;
        const polymer = summary.entity_poly;
        var copy = try conn.copyIn(copy_composition_summary_sql, .{
            []const u8,
            []const u8,
            ?i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            []const u8,
            ?i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            []const u8,
            ?i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            i64,
            []const u8,
            ?i64,
        });
        defer copy.deinit();
        try copy.writeRow(.{
            @as([]const u8, block.name),
            metadataStateName(entity.state),
            try optionalCount(entity.row_count),
            try toI64(entity.polymer_row_count),
            try toI64(entity.nonpolymer_row_count),
            try toI64(entity.macrolide_row_count),
            try toI64(entity.water_row_count),
            try toI64(entity.branched_row_count),
            try toI64(entity.unknown_type_row_count),
            metadataStateName(asym.state),
            try optionalCount(asym.row_count),
            try toI64(asym.polymer_row_count),
            try toI64(asym.nonpolymer_row_count),
            try toI64(asym.macrolide_row_count),
            try toI64(asym.water_row_count),
            try toI64(asym.branched_row_count),
            try toI64(asym.unknown_type_row_count),
            try toI64(asym.unresolved_entity_reference_row_count),
            metadataStateName(polymer.state),
            try optionalCount(polymer.row_count),
            try toI64(polymer.polypeptide_d_row_count),
            try toI64(polymer.polypeptide_l_row_count),
            try toI64(polymer.polydeoxyribonucleotide_row_count),
            try toI64(polymer.polyribonucleotide_row_count),
            try toI64(polymer.dna_rna_hybrid_row_count),
            try toI64(polymer.cyclic_pseudo_peptide_row_count),
            try toI64(polymer.peptide_nucleic_acid_row_count),
            try toI64(polymer.other_or_unreported_type_row_count),
            metadataStateName(summary.entity_poly_seq.state),
            try optionalCount(summary.entity_poly_seq.row_count),
        });
        try expectCopied(1, try copy.finish());
    }
    {
        const nonpoly = summary.nonpoly;
        var copy = try conn.copyIn(copy_nonpoly_summary_sql, .{
            []const u8, []const u8, ?i64, []const u8, ?i64, i64, i64, i64,
        });
        defer copy.deinit();
        try copy.writeRow(.{
            @as([]const u8, block.name),
            metadataStateName(nonpoly.entity_mapping.state),
            try optionalCount(nonpoly.entity_mapping.row_count),
            metadataStateName(nonpoly.scheme.state),
            try optionalCount(nonpoly.scheme.row_count),
            try toI64(nonpoly.distinct_present_comp_id_count),
            try toI64(nonpoly.mapping_distinct_present_comp_id_count),
            try toI64(nonpoly.scheme_distinct_present_comp_id_count),
        });
        try expectCopied(1, try copy.finish());
    }
    {
        const assembly = summary.assembly;
        var copy = try conn.copyIn(copy_assembly_summary_sql, .{
            []const u8, []const u8, ?i64, []const u8, ?i64, []const u8, ?i64,
        });
        defer copy.deinit();
        try copy.writeRow(.{
            @as([]const u8, block.name),
            metadataStateName(assembly.assembly.state),
            try optionalCount(assembly.assembly.row_count),
            metadataStateName(assembly.assembly_gen.state),
            try optionalCount(assembly.assembly_gen.row_count),
            metadataStateName(assembly.operator_list.state),
            try optionalCount(assembly.operator_list.row_count),
        });
        try expectCopied(1, try copy.finish());
    }
    {
        const secondary = summary.secondary_structure;
        var copy = try conn.copyIn(copy_secondary_structure_summary_sql, .{
            []const u8,
            []const u8,
            ?i64,
            []const u8,
            ?i64,
            []const u8,
            ?i64,
            []const u8,
            ?i64,
            i64,
            i64,
            i64,
        });
        defer copy.deinit();
        try copy.writeRow(.{
            @as([]const u8, block.name),
            metadataStateName(secondary.struct_conf.state),
            try optionalCount(secondary.struct_conf.row_count),
            metadataStateName(secondary.struct_sheet.state),
            try optionalCount(secondary.struct_sheet.row_count),
            metadataStateName(secondary.struct_sheet_range.state),
            try optionalCount(secondary.struct_sheet_range.row_count),
            metadataStateName(secondary.struct_sheet_order.state),
            try optionalCount(secondary.struct_sheet_order.row_count),
            try toI64(secondary.struct_sheet_order.parallel_row_count),
            try toI64(secondary.struct_sheet_order.antiparallel_row_count),
            try toI64(secondary.struct_sheet_order.unknown_sense_row_count),
        });
        try expectCopied(1, try copy.finish());
    }
}

fn copyEntries(conn: *pg.Conn, block: *const ingest.BlockResult) !void {
    if (block.entries.len == 0) return;
    var copy = try conn.copyIn(
        copy_entry_sql,
        .{ []const u8, i64, []const u8, ?[]const u8 },
    );
    defer copy.deinit();
    for (block.entries, 0..) |*record, ordinal| {
        try copy.writeRow(.{
            @as([]const u8, block.name),
            try toI64(ordinal),
            fieldState(&record.id),
            fieldValue(&record.id),
        });
    }
    try expectCopied(block.entries.len, try copy.finish());
}

fn copyStructs(conn: *pg.Conn, block: *const ingest.BlockResult) !void {
    if (block.structs.len == 0) return;
    var copy = try conn.copyIn(
        copy_struct_sql,
        .{
            []const u8,
            i64,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
        },
    );
    defer copy.deinit();
    for (block.structs, 0..) |*record, ordinal| {
        try copy.writeRow(.{
            @as([]const u8, block.name),
            try toI64(ordinal),
            fieldState(&record.entry_id),
            fieldValue(&record.entry_id),
            fieldState(&record.title),
            fieldValue(&record.title),
            fieldState(&record.pdbx_descriptor),
            fieldValue(&record.pdbx_descriptor),
        });
    }
    try expectCopied(block.structs.len, try copy.finish());
}

fn copyEntities(conn: *pg.Conn, block: *const ingest.BlockResult) !void {
    if (block.entities.len == 0) return;
    var copy = try conn.copyIn(
        copy_entity_sql,
        .{
            []const u8,
            i64,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
        },
    );
    defer copy.deinit();
    for (block.entities, 0..) |*record, ordinal| {
        try copy.writeRow(.{
            @as([]const u8, block.name),
            try toI64(ordinal),
            fieldState(&record.id),
            fieldValue(&record.id),
            fieldState(&record.type),
            fieldValue(&record.type),
            fieldState(&record.pdbx_description),
            fieldValue(&record.pdbx_description),
        });
    }
    try expectCopied(block.entities.len, try copy.finish());
}

fn copyStructAsym(conn: *pg.Conn, block: *const ingest.BlockResult) !void {
    if (block.struct_asym.len == 0) return;
    var copy = try conn.copyIn(
        copy_struct_asym_sql,
        .{
            []const u8,
            i64,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
        },
    );
    defer copy.deinit();
    for (block.struct_asym, 0..) |*record, ordinal| {
        try copy.writeRow(.{
            @as([]const u8, block.name),
            try toI64(ordinal),
            fieldState(&record.id),
            fieldValue(&record.id),
            fieldState(&record.entity_id),
            fieldValue(&record.entity_id),
            fieldState(&record.details),
            fieldValue(&record.details),
        });
    }
    try expectCopied(block.struct_asym.len, try copy.finish());
}

fn fieldState(field: *const ingest.Field) []const u8 {
    return switch (field.*) {
        .absent => "absent",
        .present => "present",
        .not_applicable => "not_applicable",
        .unknown => "unknown",
    };
}

fn fieldValue(field: *const ingest.Field) ?[]const u8 {
    return switch (field.*) {
        .present => |value| value,
        .absent, .not_applicable, .unknown => null,
    };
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
        try createSchema(&conn, &Selection.none);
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
    const sql = try categoryTablesSqlAlloc(std.testing.allocator, &selection);
    defer std.testing.allocator.free(sql);

    try std.testing.expect(std.mem.indexOf(u8, sql,
        \\create table "pdbx_struct_assembly_gen" (
        \\    pdbid text not null,
        \\    "
    ) != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "references") == null);
    try std.testing.expect(std.mem.indexOf(u8, sql, ",\n    \"asym_id_list\" text") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "create index on \"pdbx_struct_assembly_gen\" (pdbid);\n") != null);
    // An item named like the entry key gets its own column name.
    try std.testing.expect(std.mem.indexOf(u8, sql, ",\n    \"pdbid_item\" text") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "\"pdbid\"") == null);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, sql, "create table "));

    const none = try categoryTablesSqlAlloc(std.testing.allocator, &Selection.none);
    defer std.testing.allocator.free(none);
    try std.testing.expectEqualStrings("", none);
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
        longest = @max(longest, (try categoryCopySql(&buffer, &table)).len);
    }
    try std.testing.expect(longest < max_copy_sql_bytes / 2);

    var items = [_]u16{ 0, 1 };
    const sql = try categoryCopySql(&buffer, &.{
        .category = @intCast(catalog.findCategoryIndex("entity").?),
        .items = &items,
        .row_count = 0,
        .bytes = &.{},
    });
    try std.testing.expect(std.mem.startsWith(u8, sql, "copy \"entity\" (pdbid, \""));
    try std.testing.expect(std.mem.endsWith(u8, sql, "\") from stdin binary"));
}

test "one statement deletes an entry from every selected category table" {
    var selection = Selection.none;
    try selection.add("entity");
    try selection.add("cell");
    const sql = try deleteCategoryRowsSqlAlloc(std.testing.allocator, &selection);
    defer std.testing.allocator.free(sql);
    var expected_buffer: [256]u8 = undefined;
    const expected = try std.fmt.bufPrint(
        &expected_buffer,
        "with d{d} as (delete from \"cell\" where pdbid = $1), d{d} as (delete from \"entity\" where pdbid = $1) select 1",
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
