//! Provisional PostgreSQL sink for the database-free M0 ingest results.
//!
//! The schema is deliberately small and independent of the legacy Mine
//! schema. One parsed input, its provenance, warnings, and every contained
//! block are committed atomically. Record ordinals are zero-based positions in
//! deterministic ingest-result slices.

const std = @import("std");
const pg = @import("pg");
const ingest = @import("ingest.zig");
const profile = @import("profile.zig");
const atom_site = @import("summary/atom_site.zig");
const metadata = @import("summary/metadata.zig");

/// The database layout is provisional, but every installation is explicitly
/// tagged so newer binaries never guess how to write an unknown layout.
pub const schema_version: i64 = 5;

pub const DuplicatePolicy = enum {
    /// Preserve the existing PostgreSQL primary-key error on a duplicate block.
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
    duplicate_policy: DuplicatePolicy = .@"error",
    input_ordinal: ?usize = null,
    first_block_ordinal: usize = 0,
    warnings: []const ImportWarning = &.{},
};

pub const ImportReceipt = struct {
    run_id: i64,
    blocks_loaded: usize,
};

const create_metadata_sql =
    \\create table zmine_schema_metadata (
    \\    schema_key text primary key check (schema_key = 'zmine'),
    \\    schema_version bigint not null check (schema_version > 0)
    \\)
;

pub const create_schema_sql =
    \\create table if not exists zmine_import_run (
    \\    run_id bigint generated always as identity primary key,
    \\    source text not null,
    \\    manifest_source text,
    \\    input_ordinal bigint check (input_ordinal is null or input_ordinal >= 0),
    \\    conflict_policy text not null check (conflict_policy in ('error', 'replace')),
    \\    block_count bigint not null check (block_count >= 0),
    \\    profile_name text not null,
    \\    resolved_profile jsonb not null,
    \\    tool text not null,
    \\    tool_version text not null,
    \\    schema_version bigint not null check (schema_version > 0),
    \\    recorded_at timestamptz not null default transaction_timestamp(),
    \\    check (jsonb_typeof(resolved_profile) = 'object'),
    \\    check (resolved_profile ? 'name'),
    \\    check (resolved_profile ->> 'name' is not null),
    \\    check (resolved_profile ->> 'name' = profile_name),
    \\    check ((manifest_source is null) = (input_ordinal is null))
    \\);
    \\create table if not exists zmine_block (
    \\    block_name text primary key,
    \\    block_ordinal bigint not null check (block_ordinal >= 0),
    \\    current_import_run_id bigint not null references zmine_import_run(run_id),
    \\    atom_summary_present boolean not null,
    \\    atom_row_count bigint,
    \\    model_count_state text,
    \\    model_count bigint,
    \\    has_altloc boolean,
    \\    altloc_id_count bigint,
    \\    altloc_row_count bigint,
    \\    occupancy_state text,
    \\    occupancy_value_count bigint,
    \\    occupancy_minimum double precision,
    \\    occupancy_maximum double precision,
    \\    occupancy_out_of_range_row_count bigint,
    \\    b_iso_or_equiv_state text,
    \\    b_iso_or_equiv_value_count bigint,
    \\    b_iso_or_equiv_minimum double precision,
    \\    b_iso_or_equiv_maximum double precision,
    \\    b_iso_or_equiv_mean double precision,
    \\    b_iso_or_equiv_negative_row_count bigint,
    \\    cartn_bounds_state text,
    \\    cartn_point_count bigint,
    \\    cartn_x_minimum double precision,
    \\    cartn_x_maximum double precision,
    \\    cartn_y_minimum double precision,
    \\    cartn_y_maximum double precision,
    \\    cartn_z_minimum double precision,
    \\    cartn_z_maximum double precision,
    \\    cartn_missing_row_count bigint,
    \\    pdb_ins_code_state text,
    \\    has_pdb_ins_code boolean,
    \\    pdb_ins_code_row_count bigint,
    \\    pdb_ins_code_unreported_row_count bigint,
    \\    group_pdb_atom_row_count bigint,
    \\    group_pdb_hetatm_row_count bigint,
    \\    group_pdb_unknown_row_count bigint,
    \\    element_hydrogen_row_count bigint,
    \\    element_deuterium_row_count bigint,
    \\    element_heavy_atom_row_count bigint,
    \\    element_unknown_type_symbol_row_count bigint,
    \\    label_asym_id_count_state text,
    \\    label_asym_id_count bigint,
    \\    auth_asym_id_count_state text,
    \\    auth_asym_id_count bigint,
    \\    constraint zmine_block_atom_summary_check check (
    \\        (
    \\            not atom_summary_present
    \\            and atom_row_count is null
    \\            and model_count_state is null
    \\            and model_count is null
    \\            and has_altloc is null
    \\            and altloc_id_count is null
    \\            and altloc_row_count is null
    \\            and occupancy_state is null
    \\            and occupancy_value_count is null
    \\            and occupancy_minimum is null
    \\            and occupancy_maximum is null
    \\            and occupancy_out_of_range_row_count is null
    \\            and b_iso_or_equiv_state is null
    \\            and b_iso_or_equiv_value_count is null
    \\            and b_iso_or_equiv_minimum is null
    \\            and b_iso_or_equiv_maximum is null
    \\            and b_iso_or_equiv_mean is null
    \\            and b_iso_or_equiv_negative_row_count is null
    \\            and cartn_bounds_state is null
    \\            and cartn_point_count is null
    \\            and cartn_x_minimum is null
    \\            and cartn_x_maximum is null
    \\            and cartn_y_minimum is null
    \\            and cartn_y_maximum is null
    \\            and cartn_z_minimum is null
    \\            and cartn_z_maximum is null
    \\            and cartn_missing_row_count is null
    \\            and pdb_ins_code_state is null
    \\            and has_pdb_ins_code is null
    \\            and pdb_ins_code_row_count is null
    \\            and pdb_ins_code_unreported_row_count is null
    \\            and group_pdb_atom_row_count is null
    \\            and group_pdb_hetatm_row_count is null
    \\            and group_pdb_unknown_row_count is null
    \\            and element_hydrogen_row_count is null
    \\            and element_deuterium_row_count is null
    \\            and element_heavy_atom_row_count is null
    \\            and element_unknown_type_symbol_row_count is null
    \\            and label_asym_id_count_state is null
    \\            and label_asym_id_count is null
    \\            and auth_asym_id_count_state is null
    \\            and auth_asym_id_count is null
    \\        )
    \\        or
    \\        (
    \\            atom_summary_present
    \\            and atom_row_count is not null
    \\            and atom_row_count >= 0
    \\            and model_count_state is not null
    \\            and (
    \\                (model_count_state = 'present' and model_count is not null and model_count >= 0)
    \\                or (model_count_state = 'unknown' and model_count is null)
    \\            )
    \\            and has_altloc is not null
    \\            and altloc_id_count is not null
    \\            and altloc_id_count >= 0
    \\            and altloc_row_count is not null
    \\            and altloc_row_count >= 0
    \\            and occupancy_state in ('present', 'unknown')
    \\            and occupancy_value_count is not null and occupancy_value_count >= 0
    \\            and occupancy_value_count <= atom_row_count
    \\            and occupancy_out_of_range_row_count is not null
    \\            and occupancy_out_of_range_row_count between 0 and occupancy_value_count
    \\            and (
    \\                (occupancy_state = 'unknown' and occupancy_value_count = 0
    \\                    and occupancy_minimum is null and occupancy_maximum is null)
    \\                or (occupancy_state = 'present' and occupancy_value_count > 0
    \\                    and occupancy_minimum is not null and occupancy_maximum is not null
    \\                    and occupancy_minimum > '-Infinity'::double precision
    \\                    and occupancy_minimum < 'Infinity'::double precision
    \\                    and occupancy_maximum > '-Infinity'::double precision
    \\                    and occupancy_maximum < 'Infinity'::double precision
    \\                    and occupancy_minimum <= occupancy_maximum)
    \\            )
    \\            and b_iso_or_equiv_state in ('present', 'unknown')
    \\            and b_iso_or_equiv_value_count is not null and b_iso_or_equiv_value_count >= 0
    \\            and b_iso_or_equiv_value_count <= atom_row_count
    \\            and b_iso_or_equiv_negative_row_count is not null
    \\            and b_iso_or_equiv_negative_row_count between 0 and b_iso_or_equiv_value_count
    \\            and (
    \\                (b_iso_or_equiv_state = 'unknown' and b_iso_or_equiv_value_count = 0
    \\                    and b_iso_or_equiv_minimum is null and b_iso_or_equiv_maximum is null
    \\                    and b_iso_or_equiv_mean is null)
    \\                or (b_iso_or_equiv_state = 'present' and b_iso_or_equiv_value_count > 0
    \\                    and b_iso_or_equiv_minimum is not null and b_iso_or_equiv_maximum is not null
    \\                    and b_iso_or_equiv_mean is not null
    \\                    and b_iso_or_equiv_minimum > '-Infinity'::double precision
    \\                    and b_iso_or_equiv_minimum < 'Infinity'::double precision
    \\                    and b_iso_or_equiv_maximum > '-Infinity'::double precision
    \\                    and b_iso_or_equiv_maximum < 'Infinity'::double precision
    \\                    and b_iso_or_equiv_mean >= b_iso_or_equiv_minimum
    \\                    and b_iso_or_equiv_mean <= b_iso_or_equiv_maximum)
    \\            )
    \\            and cartn_bounds_state in ('present', 'unknown')
    \\            and cartn_point_count is not null and cartn_point_count >= 0
    \\            and cartn_point_count <= atom_row_count
    \\            and cartn_missing_row_count is not null and cartn_missing_row_count >= 0
    \\            and cartn_point_count + cartn_missing_row_count = atom_row_count
    \\            and (
    \\                (cartn_bounds_state = 'unknown' and cartn_point_count = 0
    \\                    and cartn_x_minimum is null and cartn_x_maximum is null
    \\                    and cartn_y_minimum is null and cartn_y_maximum is null
    \\                    and cartn_z_minimum is null and cartn_z_maximum is null)
    \\                or (cartn_bounds_state = 'present' and cartn_point_count > 0
    \\                    and cartn_x_minimum is not null and cartn_x_maximum is not null
    \\                    and cartn_y_minimum is not null and cartn_y_maximum is not null
    \\                    and cartn_z_minimum is not null and cartn_z_maximum is not null
    \\                    and cartn_x_minimum > '-Infinity'::double precision
    \\                    and cartn_x_minimum < 'Infinity'::double precision
    \\                    and cartn_x_maximum > '-Infinity'::double precision
    \\                    and cartn_x_maximum < 'Infinity'::double precision
    \\                    and cartn_y_minimum > '-Infinity'::double precision
    \\                    and cartn_y_minimum < 'Infinity'::double precision
    \\                    and cartn_y_maximum > '-Infinity'::double precision
    \\                    and cartn_y_maximum < 'Infinity'::double precision
    \\                    and cartn_z_minimum > '-Infinity'::double precision
    \\                    and cartn_z_minimum < 'Infinity'::double precision
    \\                    and cartn_z_maximum > '-Infinity'::double precision
    \\                    and cartn_z_maximum < 'Infinity'::double precision
    \\                    and cartn_x_minimum <= cartn_x_maximum
    \\                    and cartn_y_minimum <= cartn_y_maximum
    \\                    and cartn_z_minimum <= cartn_z_maximum)
    \\            )
    \\            and pdb_ins_code_state in ('present', 'none', 'unknown')
    \\            and has_pdb_ins_code is not null
    \\            and pdb_ins_code_row_count is not null
    \\            and pdb_ins_code_row_count between 0 and atom_row_count
    \\            and pdb_ins_code_unreported_row_count is not null
    \\            and pdb_ins_code_unreported_row_count between 0 and atom_row_count
    \\            and pdb_ins_code_row_count + pdb_ins_code_unreported_row_count <= atom_row_count
    \\            and has_pdb_ins_code = (pdb_ins_code_row_count > 0)
    \\            and (
    \\                (pdb_ins_code_state = 'present' and pdb_ins_code_row_count > 0)
    \\                or (pdb_ins_code_state = 'none' and pdb_ins_code_row_count = 0
    \\                    and pdb_ins_code_unreported_row_count = 0 and atom_row_count > 0)
    \\                or (pdb_ins_code_state = 'unknown' and pdb_ins_code_row_count = 0
    \\                    and (pdb_ins_code_unreported_row_count > 0 or atom_row_count = 0))
    \\            )
    \\            and group_pdb_atom_row_count is not null and group_pdb_atom_row_count >= 0
    \\            and group_pdb_hetatm_row_count is not null and group_pdb_hetatm_row_count >= 0
    \\            and group_pdb_unknown_row_count is not null and group_pdb_unknown_row_count >= 0
    \\            and group_pdb_atom_row_count + group_pdb_hetatm_row_count
    \\                + group_pdb_unknown_row_count = atom_row_count
    \\            and element_hydrogen_row_count is not null and element_hydrogen_row_count >= 0
    \\            and element_deuterium_row_count is not null and element_deuterium_row_count >= 0
    \\            and element_heavy_atom_row_count is not null and element_heavy_atom_row_count >= 0
    \\            and element_unknown_type_symbol_row_count is not null
    \\            and element_unknown_type_symbol_row_count >= 0
    \\            and element_hydrogen_row_count + element_deuterium_row_count
    \\                + element_heavy_atom_row_count + element_unknown_type_symbol_row_count
    \\                = atom_row_count
    \\            and label_asym_id_count_state in ('present', 'unknown')
    \\            and (
    \\                (label_asym_id_count_state = 'present' and label_asym_id_count is not null
    \\                    and label_asym_id_count > 0 and label_asym_id_count <= atom_row_count)
    \\                or (label_asym_id_count_state = 'unknown' and label_asym_id_count is null)
    \\            )
    \\            and auth_asym_id_count_state in ('present', 'unknown')
    \\            and (
    \\                (auth_asym_id_count_state = 'present' and auth_asym_id_count is not null
    \\                    and auth_asym_id_count > 0 and auth_asym_id_count <= atom_row_count)
    \\                or (auth_asym_id_count_state = 'unknown' and auth_asym_id_count is null)
    \\            )
    \\        )
    \\    )
    \\);
    \\create table if not exists zmine_struct_conn_summary (
    \\    block_name text primary key references zmine_block(block_name) on delete cascade,
    \\    state text not null check (state in ('not_reported', 'reported')),
    \\    row_count bigint,
    \\    covalent_row_count bigint not null check (covalent_row_count >= 0),
    \\    disulfide_row_count bigint not null check (disulfide_row_count >= 0),
    \\    metal_coordination_row_count bigint not null check (metal_coordination_row_count >= 0),
    \\    hydrogen_bond_row_count bigint not null check (hydrogen_bond_row_count >= 0),
    \\    other_or_unreported_type_row_count bigint not null check (other_or_unreported_type_row_count >= 0),
    \\    complete_pair_row_count bigint not null check (complete_pair_row_count >= 0),
    \\    missing_endpoint_row_count bigint not null check (missing_endpoint_row_count >= 0),
    \\    partner3_row_count bigint not null check (partner3_row_count >= 0),
    \\    check ((state = 'reported') = (row_count is not null)),
    \\    check (row_count is null or (
    \\        row_count >= 0
    \\        and covalent_row_count + disulfide_row_count + metal_coordination_row_count
    \\            + hydrogen_bond_row_count + other_or_unreported_type_row_count = row_count
    \\        and complete_pair_row_count + missing_endpoint_row_count = row_count
    \\        and partner3_row_count <= row_count
    \\    ))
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
    \\    residue_row_count bigint,
    \\    unobserved_residue_row_count bigint not null check (unobserved_residue_row_count >= 0),
    \\    zero_occupancy_residue_row_count bigint not null check (zero_occupancy_residue_row_count >= 0),
    \\    unknown_occupancy_flag_residue_row_count bigint not null check (unknown_occupancy_flag_residue_row_count >= 0),
    \\    polymer_residue_row_count bigint not null check (polymer_residue_row_count >= 0),
    \\    nonpolymer_residue_row_count bigint not null check (nonpolymer_residue_row_count >= 0),
    \\    unknown_polymer_flag_residue_row_count bigint not null check (unknown_polymer_flag_residue_row_count >= 0),
    \\    atom_state text not null check (atom_state in ('not_reported', 'reported')),
    \\    atom_row_count bigint,
    \\    unobserved_atom_row_count bigint not null check (unobserved_atom_row_count >= 0),
    \\    zero_occupancy_atom_row_count bigint not null check (zero_occupancy_atom_row_count >= 0),
    \\    unknown_occupancy_flag_atom_row_count bigint not null check (unknown_occupancy_flag_atom_row_count >= 0),
    \\    polymer_atom_row_count bigint not null check (polymer_atom_row_count >= 0),
    \\    nonpolymer_atom_row_count bigint not null check (nonpolymer_atom_row_count >= 0),
    \\    unknown_polymer_flag_atom_row_count bigint not null check (unknown_polymer_flag_atom_row_count >= 0),
    \\    check ((residue_state = 'reported') = (residue_row_count is not null)),
    \\    check ((atom_state = 'reported') = (atom_row_count is not null)),
    \\    check (residue_row_count is null or (
    \\        unobserved_residue_row_count + zero_occupancy_residue_row_count
    \\            + unknown_occupancy_flag_residue_row_count = residue_row_count
    \\        and polymer_residue_row_count + nonpolymer_residue_row_count
    \\            + unknown_polymer_flag_residue_row_count = residue_row_count
    \\    )),
    \\    check (atom_row_count is null or (
    \\        unobserved_atom_row_count + zero_occupancy_atom_row_count
    \\            + unknown_occupancy_flag_atom_row_count = atom_row_count
    \\        and polymer_atom_row_count + nonpolymer_atom_row_count
    \\            + unknown_polymer_flag_atom_row_count = atom_row_count
    \\    ))
    \\);
    \\create table if not exists zmine_composition_summary (
    \\    block_name text primary key references zmine_block(block_name) on delete cascade,
    \\    entity_state text not null,
    \\    entity_row_count bigint,
    \\    polymer_entity_row_count bigint not null,
    \\    nonpolymer_entity_row_count bigint not null,
    \\    macrolide_entity_row_count bigint not null,
    \\    water_entity_row_count bigint not null,
    \\    branched_entity_row_count bigint not null,
    \\    unknown_entity_type_row_count bigint not null,
    \\    struct_asym_state text not null,
    \\    struct_asym_row_count bigint,
    \\    polymer_struct_asym_row_count bigint not null,
    \\    nonpolymer_struct_asym_row_count bigint not null,
    \\    macrolide_struct_asym_row_count bigint not null,
    \\    water_struct_asym_row_count bigint not null,
    \\    branched_struct_asym_row_count bigint not null,
    \\    unknown_struct_asym_type_row_count bigint not null,
    \\    unresolved_entity_reference_row_count bigint not null,
    \\    entity_poly_state text not null,
    \\    entity_poly_row_count bigint,
    \\    polypeptide_d_row_count bigint not null,
    \\    polypeptide_l_row_count bigint not null,
    \\    polydeoxyribonucleotide_row_count bigint not null,
    \\    polyribonucleotide_row_count bigint not null,
    \\    dna_rna_hybrid_row_count bigint not null,
    \\    cyclic_pseudo_peptide_row_count bigint not null,
    \\    peptide_nucleic_acid_row_count bigint not null,
    \\    other_or_unreported_polymer_type_row_count bigint not null,
    \\    entity_poly_seq_state text not null,
    \\    entity_poly_seq_row_count bigint,
    \\    nonpoly_mapping_state text not null,
    \\    nonpoly_mapping_row_count bigint,
    \\    nonpoly_scheme_state text not null,
    \\    nonpoly_scheme_row_count bigint,
    \\    distinct_present_comp_id_count bigint not null check (distinct_present_comp_id_count >= 0),
    \\    mapping_distinct_present_comp_id_count bigint not null check (mapping_distinct_present_comp_id_count >= 0),
    \\    scheme_distinct_present_comp_id_count bigint not null check (scheme_distinct_present_comp_id_count >= 0),
    \\    check (entity_state in ('not_reported', 'reported')),
    \\    check (struct_asym_state in ('not_reported', 'reported')),
    \\    check (entity_poly_state in ('not_reported', 'reported')),
    \\    check (entity_poly_seq_state in ('not_reported', 'reported')),
    \\    check (nonpoly_mapping_state in ('not_reported', 'reported')),
    \\    check (nonpoly_scheme_state in ('not_reported', 'reported')),
    \\    check ((entity_state = 'reported') = (entity_row_count is not null)),
    \\    check ((struct_asym_state = 'reported') = (struct_asym_row_count is not null)),
    \\    check ((entity_poly_state = 'reported') = (entity_poly_row_count is not null)),
    \\    check ((entity_poly_seq_state = 'reported') = (entity_poly_seq_row_count is not null)),
    \\    check ((nonpoly_mapping_state = 'reported') = (nonpoly_mapping_row_count is not null)),
    \\    check ((nonpoly_scheme_state = 'reported') = (nonpoly_scheme_row_count is not null))
    \\);
    \\create table if not exists zmine_assembly_summary (
    \\    block_name text primary key references zmine_block(block_name) on delete cascade,
    \\    assembly_state text not null,
    \\    assembly_row_count bigint,
    \\    assembly_gen_state text not null,
    \\    assembly_gen_row_count bigint,
    \\    operator_state text not null,
    \\    operator_row_count bigint,
    \\    check (assembly_state in ('not_reported', 'reported')),
    \\    check (assembly_gen_state in ('not_reported', 'reported')),
    \\    check (operator_state in ('not_reported', 'reported')),
    \\    check ((assembly_state = 'reported') = (assembly_row_count is not null)),
    \\    check ((assembly_gen_state = 'reported') = (assembly_gen_row_count is not null)),
    \\    check ((operator_state = 'reported') = (operator_row_count is not null))
    \\);
    \\create table if not exists zmine_secondary_summary (
    \\    block_name text primary key references zmine_block(block_name) on delete cascade,
    \\    struct_conf_state text not null,
    \\    struct_conf_row_count bigint,
    \\    struct_sheet_state text not null,
    \\    struct_sheet_row_count bigint,
    \\    struct_sheet_range_state text not null,
    \\    struct_sheet_range_row_count bigint,
    \\    struct_sheet_order_state text not null,
    \\    struct_sheet_order_row_count bigint,
    \\    check (struct_conf_state in ('not_reported', 'reported')),
    \\    check (struct_sheet_state in ('not_reported', 'reported')),
    \\    check (struct_sheet_range_state in ('not_reported', 'reported')),
    \\    check (struct_sheet_order_state in ('not_reported', 'reported')),
    \\    check ((struct_conf_state = 'reported') = (struct_conf_row_count is not null)),
    \\    check ((struct_sheet_state = 'reported') = (struct_sheet_row_count is not null)),
    \\    check ((struct_sheet_range_state = 'reported') = (struct_sheet_range_row_count is not null)),
    \\    check ((struct_sheet_order_state = 'reported') = (struct_sheet_order_row_count is not null))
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
    \\    database_block_ordinal bigint not null check (database_block_ordinal >= 0),
    \\    block_name text not null,
    \\    primary key (run_id, source_block_ordinal),
    \\    unique (run_id, database_block_ordinal)
    \\);
    \\create table if not exists zmine_import_warning (
    \\    run_id bigint not null references zmine_import_run(run_id) on delete cascade,
    \\    ordinal bigint not null check (ordinal >= 0),
    \\    code text not null,
    \\    message text not null,
    \\    line bigint,
    \\    column_number bigint,
    \\    primary key (run_id, ordinal),
    \\    check (
    \\        (line is null and column_number is null)
    \\        or (line is not null and column_number is not null
    \\            and line >= 1 and column_number >= 1)
    \\    )
    \\);
;

pub const drop_schema_sql =
    \\drop table if exists zmine_import_warning;
    \\drop table if exists zmine_import_run_block;
    \\drop table if exists zmine_secondary_summary;
    \\drop table if exists zmine_assembly_summary;
    \\drop table if exists zmine_composition_summary;
    \\drop table if exists zmine_unobserved_summary;
    \\drop table if exists zmine_struct_conn_edge;
    \\drop table if exists zmine_struct_conn_summary;
    \\drop table if exists zmine_struct_asym;
    \\drop table if exists zmine_entity;
    \\drop table if exists zmine_struct;
    \\drop table if exists zmine_entry;
    \\drop table if exists zmine_block;
    \\drop table if exists zmine_import_run;
    \\drop table if exists zmine_schema_metadata;
;

const copy_block_sql =
    \\copy zmine_block (
    \\    block_name, block_ordinal, current_import_run_id,
    \\    atom_summary_present, atom_row_count,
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
    \\    residue_state, residue_row_count, unobserved_residue_row_count,
    \\    zero_occupancy_residue_row_count, unknown_occupancy_flag_residue_row_count,
    \\    polymer_residue_row_count, nonpolymer_residue_row_count,
    \\    unknown_polymer_flag_residue_row_count,
    \\    atom_state, atom_row_count, unobserved_atom_row_count,
    \\    zero_occupancy_atom_row_count, unknown_occupancy_flag_atom_row_count,
    \\    polymer_atom_row_count, nonpolymer_atom_row_count,
    \\    unknown_polymer_flag_atom_row_count
    \\) from stdin binary
;

const copy_composition_summary_sql =
    \\copy zmine_composition_summary (
    \\    block_name, entity_state, entity_row_count,
    \\    polymer_entity_row_count, nonpolymer_entity_row_count,
    \\    macrolide_entity_row_count, water_entity_row_count,
    \\    branched_entity_row_count, unknown_entity_type_row_count,
    \\    struct_asym_state, struct_asym_row_count,
    \\    polymer_struct_asym_row_count, nonpolymer_struct_asym_row_count,
    \\    macrolide_struct_asym_row_count, water_struct_asym_row_count,
    \\    branched_struct_asym_row_count, unknown_struct_asym_type_row_count,
    \\    unresolved_entity_reference_row_count,
    \\    entity_poly_state, entity_poly_row_count,
    \\    polypeptide_d_row_count, polypeptide_l_row_count,
    \\    polydeoxyribonucleotide_row_count, polyribonucleotide_row_count,
    \\    dna_rna_hybrid_row_count, cyclic_pseudo_peptide_row_count,
    \\    peptide_nucleic_acid_row_count,
    \\    other_or_unreported_polymer_type_row_count,
    \\    entity_poly_seq_state, entity_poly_seq_row_count,
    \\    nonpoly_mapping_state, nonpoly_mapping_row_count,
    \\    nonpoly_scheme_state, nonpoly_scheme_row_count,
    \\    distinct_present_comp_id_count,
    \\    mapping_distinct_present_comp_id_count,
    \\    scheme_distinct_present_comp_id_count
    \\) from stdin binary
;

const copy_assembly_summary_sql =
    \\copy zmine_assembly_summary (
    \\    block_name, assembly_state, assembly_row_count,
    \\    assembly_gen_state, assembly_gen_row_count,
    \\    operator_state, operator_row_count
    \\) from stdin binary
;

const copy_secondary_summary_sql =
    \\copy zmine_secondary_summary (
    \\    block_name, struct_conf_state, struct_conf_row_count,
    \\    struct_sheet_state, struct_sheet_row_count,
    \\    struct_sheet_range_state, struct_sheet_range_row_count,
    \\    struct_sheet_order_state, struct_sheet_order_row_count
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
    \\    run_id, ordinal, code, message, line, column_number
    \\) from stdin binary
;

const copy_import_run_block_sql =
    \\copy zmine_import_run_block (
    \\    run_id, source_block_ordinal, database_block_ordinal, block_name
    \\) from stdin binary
;

pub fn createSchema(conn: *pg.Conn) !void {
    try conn.begin();
    errdefer conn.rollback() catch {};

    try pinTargetSchema(conn);
    const state = try inspectSchemaState(conn);
    if (state.has_metadata) {
        try requireSchemaVersion(conn);
        if (!state.has_all_data_tables) return error.IncompleteSchema;
    } else {
        // Refuse to assign a version to an unversioned/partially-known layout.
        // A migration must make that decision explicitly.
        if (state.has_any_data_tables) return error.SchemaVersionMissing;
        _ = try conn.exec(create_metadata_sql, .{});
        _ = try conn.exec(
            "insert into zmine_schema_metadata (schema_key, schema_version) values ('zmine', $1)",
            .{schema_version},
        );
        try requireSchemaVersion(conn);
    }
    _ = try conn.exec(create_schema_sql, .{});
    try conn.commit();
}

pub fn dropSchema(conn: *pg.Conn) !void {
    try conn.begin();
    errdefer conn.rollback() catch {};

    try pinTargetSchema(conn);
    try requireSchemaVersion(conn);
    _ = try conn.exec(drop_schema_sql, .{});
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
    );
    defer std.heap.page_allocator.free(resolved_profile_json);
    try conn.begin();
    errdefer conn.rollback() catch {};

    try pinTargetSchema(conn);
    try requireSchemaVersion(conn);
    const run_id = try insertImportRun(conn, options, resolved_profile_json, results.blocks.len);
    try copyImportWarnings(conn, run_id, options.warnings);
    for (results.blocks, 0..) |*block, source_block_ordinal| {
        const database_block_ordinal = std.math.add(
            usize,
            options.first_block_ordinal,
            source_block_ordinal,
        ) catch return error.ValueOutOfRange;
        try copyBlockWithPolicy(
            conn,
            block,
            database_block_ordinal,
            run_id,
            options.duplicate_policy,
        );
    }
    try copyImportRunBlocks(conn, run_id, results, options.first_block_ordinal);

    try conn.commit();
    return .{ .run_id = run_id, .blocks_loaded = results.blocks.len };
}

fn copyBlockWithPolicy(
    conn: *pg.Conn,
    block: *const ingest.BlockResult,
    block_ordinal: usize,
    run_id: i64,
    duplicate_policy: DuplicatePolicy,
) !void {
    if (duplicate_policy == .replace) {
        _ = try conn.exec(
            "delete from zmine_block where block_name = $1",
            .{@as([]const u8, block.name)},
        );
    }
    try copyBlock(conn, block, block_ordinal, run_id);
    try copyMetadataSummaries(conn, block);
    try copyEntries(conn, block);
    try copyStructs(conn, block);
    try copyEntities(conn, block);
    try copyStructAsym(conn, block);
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
    var result = try conn.query(
        \\insert into zmine_import_run (
        \\    source, manifest_source, input_ordinal, conflict_policy, block_count,
        \\    profile_name, resolved_profile, tool, tool_version,
        \\    schema_version
        \\) values ($1, $2, $3, $4, $5, $6, $7::jsonb, $8, $9, $10)
        \\returning run_id
    , .{
        options.provenance.source,
        options.provenance.manifest_source,
        input_ordinal,
        duplicatePolicyName(options.duplicate_policy),
        try toI64(block_count),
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
        \\        'zmine_schema_metadata', 'zmine_block', 'zmine_entry',
        \\        'zmine_struct', 'zmine_entity', 'zmine_struct_asym',
        \\        'zmine_struct_conn_summary', 'zmine_struct_conn_edge',
        \\        'zmine_unobserved_summary', 'zmine_composition_summary',
        \\        'zmine_assembly_summary', 'zmine_secondary_summary',
        \\        'zmine_import_run', 'zmine_import_run_block',
        \\        'zmine_import_warning'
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

fn inspectSchemaState(conn: *pg.Conn) !SchemaState {
    var result = try conn.query(
        \\select
        \\    to_regclass('zmine_schema_metadata') is not null,
        \\    num_nonnulls(
        \\        to_regclass('zmine_block'),
        \\        to_regclass('zmine_entry'),
        \\        to_regclass('zmine_struct'),
        \\        to_regclass('zmine_entity'),
        \\        to_regclass('zmine_struct_asym'),
        \\        to_regclass('zmine_struct_conn_summary'),
        \\        to_regclass('zmine_struct_conn_edge'),
        \\        to_regclass('zmine_unobserved_summary'),
        \\        to_regclass('zmine_composition_summary'),
        \\        to_regclass('zmine_assembly_summary'),
        \\        to_regclass('zmine_secondary_summary'),
        \\        to_regclass('zmine_import_run'),
        \\        to_regclass('zmine_import_run_block'),
        \\        to_regclass('zmine_import_warning')
        \\    ) > 0,
        \\    num_nonnulls(
        \\        to_regclass('zmine_block'),
        \\        to_regclass('zmine_entry'),
        \\        to_regclass('zmine_struct'),
        \\        to_regclass('zmine_entity'),
        \\        to_regclass('zmine_struct_asym'),
        \\        to_regclass('zmine_struct_conn_summary'),
        \\        to_regclass('zmine_struct_conn_edge'),
        \\        to_regclass('zmine_unobserved_summary'),
        \\        to_regclass('zmine_composition_summary'),
        \\        to_regclass('zmine_assembly_summary'),
        \\        to_regclass('zmine_secondary_summary'),
        \\        to_regclass('zmine_import_run'),
        \\        to_regclass('zmine_import_run_block'),
        \\        to_regclass('zmine_import_warning')
        \\    ) = 14
    , .{});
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

fn requireSchemaVersion(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select schema_version
        \\from zmine_schema_metadata
        \\where schema_key = 'zmine'
    , .{});
    defer result.deinit();

    const row = (try result.next()) orelse return error.SchemaVersionMissing;
    const actual = try row.get(i64, 0);
    var has_extra = false;
    while (try result.next()) |_| has_extra = true;
    if (has_extra) return error.InvalidSchemaMetadata;
    if (actual != schema_version) return error.UnsupportedSchemaVersion;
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
        const database_block_ordinal = std.math.add(
            usize,
            first_block_ordinal,
            source_block_ordinal,
        ) catch return error.ValueOutOfRange;
        try copy.writeRow(.{
            run_id,
            try toI64(source_block_ordinal),
            try toI64(database_block_ordinal),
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
    var atom_row_count: ?i64 = null;
    var model_count_state: ?[]const u8 = null;
    var model_count: ?i64 = null;
    var has_altloc: ?bool = null;
    var altloc_id_count: ?i64 = null;
    var altloc_row_count: ?i64 = null;
    var occupancy_state: ?[]const u8 = null;
    var occupancy_value_count: ?i64 = null;
    var occupancy_minimum: ?f64 = null;
    var occupancy_maximum: ?f64 = null;
    var occupancy_out_of_range_row_count: ?i64 = null;
    var b_iso_or_equiv_state: ?[]const u8 = null;
    var b_iso_or_equiv_value_count: ?i64 = null;
    var b_iso_or_equiv_minimum: ?f64 = null;
    var b_iso_or_equiv_maximum: ?f64 = null;
    var b_iso_or_equiv_mean: ?f64 = null;
    var b_iso_or_equiv_negative_row_count: ?i64 = null;
    var cartn_bounds_state: ?[]const u8 = null;
    var cartn_point_count: ?i64 = null;
    var cartn_x_minimum: ?f64 = null;
    var cartn_x_maximum: ?f64 = null;
    var cartn_y_minimum: ?f64 = null;
    var cartn_y_maximum: ?f64 = null;
    var cartn_z_minimum: ?f64 = null;
    var cartn_z_maximum: ?f64 = null;
    var cartn_missing_row_count: ?i64 = null;
    var pdb_ins_code_state: ?[]const u8 = null;
    var has_pdb_ins_code: ?bool = null;
    var pdb_ins_code_row_count: ?i64 = null;
    var pdb_ins_code_unreported_row_count: ?i64 = null;
    var group_pdb_atom_row_count: ?i64 = null;
    var group_pdb_hetatm_row_count: ?i64 = null;
    var group_pdb_unknown_row_count: ?i64 = null;
    var element_hydrogen_row_count: ?i64 = null;
    var element_deuterium_row_count: ?i64 = null;
    var element_heavy_atom_row_count: ?i64 = null;
    var element_unknown_type_symbol_row_count: ?i64 = null;
    var label_asym_id_count_state: ?[]const u8 = null;
    var label_asym_id_count: ?i64 = null;
    var auth_asym_id_count_state: ?[]const u8 = null;
    var auth_asym_id_count: ?i64 = null;

    if (block.atom_summary) |summary| {
        atom_row_count = try toI64(summary.row_count);
        switch (summary.model_count) {
            .unknown => model_count_state = "unknown",
            .present => |count| {
                model_count_state = "present";
                model_count = try toI64(count);
            },
        }
        has_altloc = summary.has_altloc;
        altloc_id_count = try toI64(summary.altloc_id_count);
        altloc_row_count = try toI64(summary.altloc_row_count);
        occupancy_state = numericStateName(summary.occupancy.state);
        occupancy_value_count = try toI64(summary.occupancy.value_count);
        occupancy_minimum = summary.occupancy.minimum;
        occupancy_maximum = summary.occupancy.maximum;
        occupancy_out_of_range_row_count = try toI64(summary.occupancy.out_of_range_row_count);
        b_iso_or_equiv_state = numericStateName(summary.b_iso_or_equiv.state);
        b_iso_or_equiv_value_count = try toI64(summary.b_iso_or_equiv.value_count);
        b_iso_or_equiv_minimum = summary.b_iso_or_equiv.minimum;
        b_iso_or_equiv_maximum = summary.b_iso_or_equiv.maximum;
        b_iso_or_equiv_mean = summary.b_iso_or_equiv.mean;
        b_iso_or_equiv_negative_row_count = try toI64(summary.b_iso_or_equiv.negative_row_count);
        cartn_bounds_state = numericStateName(summary.cartn_bounds.state);
        cartn_point_count = try toI64(summary.cartn_bounds.point_count);
        cartn_missing_row_count = try toI64(summary.cartn_bounds.missing_row_count);
        if (summary.cartn_bounds.minimum) |point| {
            cartn_x_minimum = point.x;
            cartn_y_minimum = point.y;
            cartn_z_minimum = point.z;
        }
        if (summary.cartn_bounds.maximum) |point| {
            cartn_x_maximum = point.x;
            cartn_y_maximum = point.y;
            cartn_z_maximum = point.z;
        }
        has_pdb_ins_code = summary.insertion_code.has_pdb_ins_code;
        pdb_ins_code_state = insertionCodeStateName(summary.insertion_code.state);
        pdb_ins_code_row_count = try toI64(summary.insertion_code.pdb_ins_code_row_count);
        pdb_ins_code_unreported_row_count = try toI64(summary.insertion_code.unreported_row_count);
        group_pdb_atom_row_count = try toI64(summary.group_pdb.atom_row_count);
        group_pdb_hetatm_row_count = try toI64(summary.group_pdb.hetatm_row_count);
        group_pdb_unknown_row_count = try toI64(summary.group_pdb.unknown_row_count);
        element_hydrogen_row_count = try toI64(summary.element.hydrogen_row_count);
        element_deuterium_row_count = try toI64(summary.element.deuterium_row_count);
        element_heavy_atom_row_count = try toI64(summary.element.heavy_atom_row_count);
        element_unknown_type_symbol_row_count = try toI64(summary.element.unknown_type_symbol_row_count);
        switch (summary.label_asym_id_count) {
            .unknown => label_asym_id_count_state = "unknown",
            .present => |count| {
                label_asym_id_count_state = "present";
                label_asym_id_count = try toI64(count);
            },
        }
        switch (summary.auth_asym_id_count) {
            .unknown => auth_asym_id_count_state = "unknown",
            .present => |count| {
                auth_asym_id_count_state = "present";
                auth_asym_id_count = try toI64(count);
            },
        }
    }

    var copy = try conn.copyIn(
        copy_block_sql,
        .{
            []const u8,
            i64,
            i64,
            bool,
            ?i64,
            ?[]const u8,
            ?i64,
            ?bool,
            ?i64,
            ?i64,
            ?[]const u8,
            ?i64,
            ?f64,
            ?f64,
            ?i64,
            ?[]const u8,
            ?i64,
            ?f64,
            ?f64,
            ?f64,
            ?i64,
            ?[]const u8,
            ?i64,
            ?f64,
            ?f64,
            ?f64,
            ?f64,
            ?f64,
            ?f64,
            ?i64,
            ?[]const u8,
            ?bool,
            ?i64,
            ?i64,
            ?i64,
            ?i64,
            ?i64,
            ?i64,
            ?i64,
            ?i64,
            ?i64,
            ?[]const u8,
            ?i64,
            ?[]const u8,
            ?i64,
        },
    );
    defer copy.deinit();
    try copy.writeRow(.{
        @as([]const u8, block.name),
        try toI64(block_ordinal),
        run_id,
        block.atom_summary != null,
        atom_row_count,
        model_count_state,
        model_count,
        has_altloc,
        altloc_id_count,
        altloc_row_count,
        occupancy_state,
        occupancy_value_count,
        occupancy_minimum,
        occupancy_maximum,
        occupancy_out_of_range_row_count,
        b_iso_or_equiv_state,
        b_iso_or_equiv_value_count,
        b_iso_or_equiv_minimum,
        b_iso_or_equiv_maximum,
        b_iso_or_equiv_mean,
        b_iso_or_equiv_negative_row_count,
        cartn_bounds_state,
        cartn_point_count,
        cartn_x_minimum,
        cartn_x_maximum,
        cartn_y_minimum,
        cartn_y_maximum,
        cartn_z_minimum,
        cartn_z_maximum,
        cartn_missing_row_count,
        pdb_ins_code_state,
        has_pdb_ins_code,
        pdb_ins_code_row_count,
        pdb_ins_code_unreported_row_count,
        group_pdb_atom_row_count,
        group_pdb_hetatm_row_count,
        group_pdb_unknown_row_count,
        element_hydrogen_row_count,
        element_deuterium_row_count,
        element_heavy_atom_row_count,
        element_unknown_type_symbol_row_count,
        label_asym_id_count_state,
        label_asym_id_count,
        auth_asym_id_count_state,
        auth_asym_id_count,
    });
    try expectCopied(1, try copy.finish());
}

fn duplicatePolicyName(policy: DuplicatePolicy) []const u8 {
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
        const nonpoly = summary.nonpoly;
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
        var copy = try conn.copyIn(copy_secondary_summary_sql, .{
            []const u8,
            []const u8,
            ?i64,
            []const u8,
            ?i64,
            []const u8,
            ?i64,
            []const u8,
            ?i64,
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
        try createSchema(&conn);
        _ = try importResults(&conn, results, .{ .provenance = .{
            .source = "compile-only.cif",
            .profile_name = profile.default_name,
            .tool = "zmine-test",
            .tool_version = "0.0.0",
        } });
        try dropSchema(&conn);
    }
}
