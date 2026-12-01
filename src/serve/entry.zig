//! The entry page of `zmine serve`: one JSON document per entry, shaped
//! after the sections of an RCSB PDB structure page (docs/GUI.md).
//!
//! Each field reads one or a few categories. A field whose categories are not
//! all in the schema's selection is `null`, so that the page can tell "not
//! loaded" from "none"; a loaded list with no rows is `[]`. Fields select
//! named columns rather than whole rows, so that the document stays small
//! for categories such as `refine` with a hundred items.
//!
//! The SQL is built once at startup from the selection. It has one
//! parameter, the PDB ID in either form, and returns one row of one text
//! column, or no row when the entry is not loaded.

const std = @import("std");
const zmine = @import("zmine");
const catalog = zmine.catalog;
const Selection = zmine.category.Selection;

const Field = struct {
    key: []const u8,
    /// Categories that must all be loaded.
    requires: []const []const u8 = &.{},
    /// A scalar subquery or expression over the block `b`.
    sql: []const u8,
};

const Group = struct {
    key: []const u8,
    fields: []const Field,
};

/// `select coalesce(json_agg(...), '[]')` over the rows of a category for
/// the entry.
fn list(comptime table: []const u8, comptime object: []const u8, comptime order: []const u8) []const u8 {
    return "(select coalesce(json_agg(json_build_object(" ++ object ++ ") order by " ++ order ++
        "), '[]'::json) from \"" ++ table ++ "\" x where x.pdbid = b.pdbid)";
}

/// The first row of a category for the entry as an object, or null.
fn one(comptime table: []const u8, comptime object: []const u8, comptime order: []const u8) []const u8 {
    return "(select json_build_object(" ++ object ++ ") from \"" ++ table ++
        "\" x where x.pdbid = b.pdbid order by " ++ order ++ " limit 1)";
}

/// Orders text keys such as entity IDs numerically where they are numbers.
fn natural(comptime column: []const u8) []const u8 {
    return "length(x." ++ column ++ "::text), x." ++ column;
}

const groups = [_]Group{
    .{ .key = "entry", .fields = &.{
        .{ .key = "struct", .requires = &.{"struct"}, .sql = one("struct", "'title', x.title, 'descriptor', x.pdbx_descriptor", "x.entry_id") },
        .{ .key = "keywords", .requires = &.{"struct_keywords"}, .sql = one("struct_keywords", "'classification', x.pdbx_keywords, 'text', x.text", "x.entry_id") },
        .{
            .key = "doi",
            .requires = &.{"database_2"},
            .sql = "(select x.pdbx_doi from database_2 x where x.pdbid = b.pdbid and upper(x.database_id) = 'PDB' and x.pdbx_doi is not null limit 1)",
        },
        .{ .key = "status", .requires = &.{"pdbx_database_status"}, .sql = one("pdbx_database_status", "'status_code', x.status_code, 'deposited', x.recvd_initial_deposition_date", "x.entry_id") },
        .{ .key = "authors", .requires = &.{"audit_author"}, .sql = list("audit_author", "'name', x.name, 'orcid', x.identifier_orcid", "x.pdbx_ordinal") },
        .{
            .key = "funding",
            .requires = &.{"pdbx_audit_support"},
            .sql = list("pdbx_audit_support", "'organization', x.funding_organization, 'country', x.country, 'grant_number', x.grant_number", "x.ordinal"),
        },
        .{
            .key = "revisions",
            .requires = &.{"pdbx_audit_revision_history"},
            .sql = list(
                "pdbx_audit_revision_history",
                "'ordinal', x.ordinal, 'data_content_type', x.data_content_type, 'major', x.major_revision, 'minor', x.minor_revision, 'date', x.revision_date",
                "x.ordinal, x.data_content_type",
            ),
        },
        .{
            .key = "revision_details",
            .requires = &.{"pdbx_audit_revision_details"},
            .sql = list(
                "pdbx_audit_revision_details",
                "'revision_ordinal', x.revision_ordinal, 'data_content_type', x.data_content_type, 'provider', x.provider, 'type', x.type, 'description', x.description",
                "x.ordinal",
            ),
        },
        .{
            .key = "revision_groups",
            .requires = &.{"pdbx_audit_revision_group"},
            .sql = list("pdbx_audit_revision_group", "'revision_ordinal', x.revision_ordinal, 'data_content_type', x.data_content_type, 'group', x.\"group\"", "x.ordinal"),
        },
        .{
            .key = "citations",
            .requires = &.{"citation"},
            .sql = list(
                "citation",
                "'id', x.id, 'title', x.title, 'journal', x.journal_abbrev, 'volume', x.journal_volume, 'page_first', x.page_first, 'page_last', x.page_last, 'year', x.year, 'doi', x.pdbx_database_id_doi, 'pubmed', x.pdbx_database_id_pubmed, 'unpublished', x.unpublished_flag",
                "x.id <> 'primary', " ++ natural("id"),
            ),
        },
        .{
            .key = "citation_authors",
            .requires = &.{"citation_author"},
            .sql = list("citation_author", "'citation_id', x.citation_id, 'name', x.name, 'orcid', x.identifier_orcid", "x.citation_id, x.ordinal"),
        },
        .{
            .key = "related",
            .requires = &.{"pdbx_database_related"},
            .sql = list("pdbx_database_related", "'db_name', x.db_name, 'db_id', x.db_id, 'content_type', x.content_type, 'details', x.details", "x.db_name, x.db_id"),
        },
    } },
    .{ .key = "experiment", .fields = &.{
        .{ .key = "methods", .requires = &.{"exptl"}, .sql = "(select coalesce(json_agg(x.method order by x.method), '[]'::json) from exptl x where x.pdbid = b.pdbid)" },
        .{
            .key = "refine",
            .requires = &.{"refine"},
            .sql = list(
                "refine",
                "'method', x.pdbx_refine_id, 'resolution_high', x.ls_d_res_high, 'resolution_low', x.ls_d_res_low, 'r_work', x.ls_r_factor_r_work, 'r_free', x.ls_r_factor_r_free, 'r_observed', x.ls_r_factor_obs, 'reflections', x.ls_number_reflns_obs, 'percent_free', x.ls_percent_reflns_r_free, 'b_mean', x.b_iso_mean, 'phasing', x.pdbx_method_to_determine_struct",
                "x.pdbx_refine_id",
            ),
        },
        .{
            .key = "reflns",
            .requires = &.{"reflns"},
            .sql = list(
                "reflns",
                "'resolution_high', x.d_resolution_high, 'resolution_low', x.d_resolution_low, 'completeness', x.percent_possible_obs, 'redundancy', x.pdbx_redundancy, 'i_over_sigma', x.pdbx_neti_over_sigmai, 'r_merge', x.pdbx_rmerge_i_obs, 'cc_half', x.pdbx_cc_half, 'reflections', x.number_obs, 'wilson_b', x.b_iso_wilson_estimate",
                "x.pdbx_ordinal",
            ),
        },
        .{ .key = "space_group", .requires = &.{"symmetry"}, .sql = "(select x.space_group_name_h_m from symmetry x where x.pdbid = b.pdbid limit 1)" },
        .{
            .key = "cell",
            .requires = &.{"cell"},
            .sql = one("cell", "'a', x.length_a, 'b', x.length_b, 'c', x.length_c, 'alpha', x.angle_alpha, 'beta', x.angle_beta, 'gamma', x.angle_gamma, 'z', x.z_pdb", "x.entry_id"),
        },
        .{
            .key = "crystal_growth",
            .requires = &.{"exptl_crystal_grow"},
            .sql = list("exptl_crystal_grow", "'method', x.method, 'ph', x.ph, 'temperature', x.temp, 'details', x.pdbx_details", natural("crystal_id")),
        },
        .{ .key = "diffraction", .requires = &.{"diffrn"}, .sql = list("diffrn", "'id', x.id, 'temperature', x.ambient_temp", natural("id")) },
        .{
            .key = "sources",
            .requires = &.{"diffrn_source"},
            .sql = list(
                "diffrn_source",
                "'diffrn_id', x.diffrn_id, 'source', x.source, 'type', x.type, 'site', x.pdbx_synchrotron_site, 'beamline', x.pdbx_synchrotron_beamline, 'wavelengths', coalesce(x.pdbx_wavelength_list, x.pdbx_wavelength)",
                natural("diffrn_id"),
            ),
        },
        .{
            .key = "detectors",
            .requires = &.{"diffrn_detector"},
            .sql = list("diffrn_detector", "'diffrn_id', x.diffrn_id, 'detector', x.detector, 'type', x.type, 'date', x.pdbx_collection_date", natural("diffrn_id")),
        },
        .{
            .key = "software",
            .requires = &.{"software"},
            .sql = list("software", "'name', x.name, 'version', x.version, 'classification', x.classification", "x.pdbx_ordinal"),
        },
        .{
            .key = "initial_models",
            .requires = &.{"pdbx_initial_refinement_model"},
            .sql = list("pdbx_initial_refinement_model", "'type', x.type, 'source', x.source_name, 'accession', x.accession_code, 'details', x.details", natural("id")),
        },
        .{
            .key = "em_experiment",
            .requires = &.{"em_experiment"},
            .sql = one("em_experiment", "'aggregation_state', x.aggregation_state, 'reconstruction_method', x.reconstruction_method, 'specimen_type', x.specimen_type", "x.id"),
        },
        .{
            .key = "em_reconstruction",
            .requires = &.{"em_3d_reconstruction"},
            .sql = list(
                "em_3d_reconstruction",
                "'resolution', x.resolution, 'resolution_method', x.resolution_method, 'particles', x.num_particles, 'symmetry', x.symmetry_type, 'algorithm', x.algorithm, 'refinement_type', x.refinement_type",
                natural("id"),
            ),
        },
        .{
            .key = "em_imaging",
            .requires = &.{"em_imaging"},
            .sql = list(
                "em_imaging",
                "'microscope', x.microscope_model, 'voltage', x.accelerating_voltage, 'source', x.electron_source, 'illumination', x.illumination_mode, 'mode', x.mode, 'defocus_min', x.nominal_defocus_min, 'defocus_max', x.nominal_defocus_max",
                natural("id"),
            ),
        },
        .{
            .key = "em_recording",
            .requires = &.{"em_image_recording"},
            .sql = list("em_image_recording", "'detector', x.film_or_detector_model, 'dose', x.avg_electron_dose_per_image", natural("id")),
        },
        .{
            .key = "em_vitrification",
            .requires = &.{"em_vitrification"},
            .sql = list("em_vitrification", "'instrument', x.instrument, 'cryogen', x.cryogen_name, 'humidity', x.humidity, 'temperature', x.temp", natural("id")),
        },
        .{
            .key = "em_software",
            .requires = &.{"em_software"},
            .sql = list("em_software", "'category', x.category, 'name', x.name, 'version', x.version", natural("id")),
        },
        .{
            .key = "nmr_ensemble",
            .requires = &.{"pdbx_nmr_ensemble"},
            .sql = one(
                "pdbx_nmr_ensemble",
                "'calculated', x.conformers_calculated_total_number, 'submitted', x.conformers_submitted_total_number, 'criteria', x.conformer_selection_criteria",
                "x.entry_id",
            ),
        },
        .{
            .key = "nmr_representative",
            .requires = &.{"pdbx_nmr_representative"},
            .sql = one("pdbx_nmr_representative", "'model', x.conformer_id, 'criteria', x.selection_criteria", "x.entry_id"),
        },
        .{
            .key = "nmr_experiments",
            .requires = &.{"pdbx_nmr_exptl"},
            .sql = list("pdbx_nmr_exptl", "'type', x.type, 'sample_state', x.sample_state", natural("experiment_id")),
        },
        .{
            .key = "nmr_spectrometers",
            .requires = &.{"pdbx_nmr_spectrometer"},
            .sql = list("pdbx_nmr_spectrometer", "'manufacturer', x.manufacturer, 'model', x.model, 'field_strength', x.field_strength", natural("spectrometer_id")),
        },
        .{
            .key = "nmr_refinement",
            .requires = &.{"pdbx_nmr_refine"},
            .sql = list("pdbx_nmr_refine", "'method', x.method, 'details', x.details", "x.software_ordinal"),
        },
    } },
    .{ .key = "molecules", .fields = &.{
        .{
            .key = "entities",
            .requires = &.{"entity"},
            .sql = list(
                "entity",
                "'id', x.id, 'type', x.type, 'description', x.pdbx_description, 'formula_weight', x.formula_weight, 'count', x.pdbx_number_of_molecules, 'mutation', x.pdbx_mutation, 'fragment', x.pdbx_fragment, 'ec', x.pdbx_ec, 'src_method', x.src_method, 'details', x.details",
                natural("id"),
            ),
        },
        .{
            .key = "polymers",
            .requires = &.{"entity_poly"},
            .sql = list(
                "entity_poly",
                "'entity_id', x.entity_id, 'type', x.type, 'strand_ids', x.pdbx_strand_id, 'sequence', x.pdbx_seq_one_letter_code_can",
                natural("entity_id"),
            ),
        },
        .{ .key = "names", .requires = &.{"entity_name_com"}, .sql = list("entity_name_com", "'entity_id', x.entity_id, 'name', x.name", natural("entity_id")) },
        .{
            .key = "src_gen",
            .requires = &.{"entity_src_gen"},
            .sql = list(
                "entity_src_gen",
                "'entity_id', x.entity_id, 'organism', x.pdbx_gene_src_scientific_name, 'taxonomy_id', x.pdbx_gene_src_ncbi_taxonomy_id, 'gene', x.pdbx_gene_src_gene, 'host', x.pdbx_host_org_scientific_name, 'host_taxonomy_id', x.pdbx_host_org_ncbi_taxonomy_id",
                natural("entity_id") ++ ", x.pdbx_src_id",
            ),
        },
        .{
            .key = "src_nat",
            .requires = &.{"entity_src_nat"},
            .sql = list("entity_src_nat", "'entity_id', x.entity_id, 'organism', x.pdbx_organism_scientific, 'taxonomy_id', x.pdbx_ncbi_taxonomy_id", natural("entity_id") ++ ", x.pdbx_src_id"),
        },
        .{
            .key = "src_syn",
            .requires = &.{"pdbx_entity_src_syn"},
            .sql = list("pdbx_entity_src_syn", "'entity_id', x.entity_id, 'organism', x.organism_scientific, 'taxonomy_id', x.ncbi_taxonomy_id", natural("entity_id") ++ ", x.pdbx_src_id"),
        },
        .{
            .key = "references",
            .requires = &.{"struct_ref"},
            .sql = list("struct_ref", "'entity_id', x.entity_id, 'db_name', x.db_name, 'db_code', x.db_code, 'accession', x.pdbx_db_accession", natural("entity_id") ++ ", " ++ natural("id")),
        },
        .{
            .key = "nonpolymers",
            .requires = &.{"pdbx_entity_nonpoly"},
            .sql = list("pdbx_entity_nonpoly", "'entity_id', x.entity_id, 'comp_id', x.comp_id, 'name', x.name", natural("entity_id")),
        },
        .{
            .key = "components",
            .requires = &.{"chem_comp"},
            .sql = list("chem_comp", "'id', x.id, 'name', x.name, 'formula', x.formula, 'formula_weight', x.formula_weight, 'type', x.type, 'synonyms', x.pdbx_synonyms", "x.id"),
        },
        .{ .key = "branches", .requires = &.{"pdbx_entity_branch"}, .sql = list("pdbx_entity_branch", "'entity_id', x.entity_id, 'type', x.type", natural("entity_id")) },
        .{
            .key = "branch_descriptors",
            .requires = &.{"pdbx_entity_branch_descriptor"},
            .sql = list("pdbx_entity_branch_descriptor", "'entity_id', x.entity_id, 'descriptor', x.descriptor, 'type', x.type, 'program', x.program", natural("entity_id") ++ ", x.ordinal"),
        },
        .{
            .key = "modified_residues",
            .requires = &.{"pdbx_struct_mod_residue"},
            .sql =
            \\(select coalesce(json_agg(json_build_object('comp_id', m.comp_id, 'parent', m.parent, 'details', m.details, 'chains', m.chains) order by m.comp_id), '[]'::json)
            \\    from (select x.label_comp_id as comp_id, min(x.parent_comp_id) as parent, min(x.details) as details,
            \\            array_agg(distinct x.auth_asym_id order by x.auth_asym_id) as chains
            \\        from pdbx_struct_mod_residue x where x.pdbid = b.pdbid group by x.label_comp_id) m)
            ,
        },
        .{
            .key = "prds",
            .requires = &.{"pdbx_molecule_features"},
            .sql = list("pdbx_molecule_features", "'prd_id', x.prd_id, 'name', x.name, 'class', x.class, 'type', x.type, 'details', x.details", "x.prd_id"),
        },
        .{
            .key = "prd_instances",
            .requires = &.{"pdbx_molecule"},
            .sql = list("pdbx_molecule", "'prd_id', x.prd_id, 'asym_id', x.asym_id", "x.prd_id, x.instance_id, x.asym_id"),
        },
        .{
            .key = "assemblies",
            .requires = &.{"pdbx_struct_assembly"},
            .sql = list(
                "pdbx_struct_assembly",
                "'id', x.id, 'details', x.details, 'method', x.method_details, 'oligomeric_details', x.oligomeric_details, 'oligomeric_count', x.oligomeric_count",
                natural("id"),
            ),
        },
        .{
            .key = "assembly_evidence",
            .requires = &.{"pdbx_struct_assembly_auth_evidence"},
            .sql = list("pdbx_struct_assembly_auth_evidence", "'assembly_id', x.assembly_id, 'evidence', x.experimental_support, 'details', x.details", natural("assembly_id") ++ ", " ++ natural("id")),
        },
    } },
    .{ .key = "validation", .fields = &.{
        .{
            .key = "percentiles",
            .requires = &.{ "pdbx_vrpt_percentile_conditions", "pdbx_vrpt_percentile_list", "pdbx_vrpt_percentile_type" },
            .sql =
            \\(select coalesce(json_agg(json_build_object('type', t.type, 'method', l.exp_method, 'range', l.range,
            \\        'rank', x.rank, 'entries', x.number_entries_total, 'resolution_high', x.res_high, 'resolution_low', x.res_low)
            \\        order by t.id, l.id), '[]'::json)
            \\    from pdbx_vrpt_percentile_conditions x
            \\    join pdbx_vrpt_percentile_list l on l.pdbid = x.pdbid and l.id = x.percentile_list_id
            \\    join pdbx_vrpt_percentile_type t on t.pdbid = x.pdbid and t.id = x.type_id
            \\    where x.pdbid = b.pdbid)
            ,
        },
        .{
            .key = "summary",
            .requires = &.{"pdbx_vrpt_summary"},
            .sql = one("pdbx_vrpt_summary", "'created', x.report_creation_date, 'revision', x.pdb_revision_number, 'revision_date', x.pdb_revision_date", "x.entry_id"),
        },
        .{
            .key = "geometry",
            .requires = &.{"pdbx_vrpt_summary_geometry"},
            .sql = one(
                "pdbx_vrpt_summary_geometry",
                "'clashscore', x.clashscore, 'ramachandran_outliers', x.percent_ramachandran_outliers, 'rotamer_outliers', x.percent_rotamer_outliers, 'bonds_rmsz', x.bonds_rmsz, 'angles_rmsz', x.angles_rmsz",
                "x.ordinal",
            ),
        },
        .{
            .key = "diffraction",
            .requires = &.{"pdbx_vrpt_summary_diffraction"},
            .sql = one(
                "pdbx_vrpt_summary_diffraction",
                "'rsrz_outliers', x.percent_rsrz_outliers, 'r', x.dcc_r, 'r_free', x.dcc_rfree, 'completeness', x.data_completeness, 'wilson_b', x.wilson_b_estimate, 'q_score', x.q_score",
                "x.ordinal",
            ),
        },
        .{
            .key = "em",
            .requires = &.{"pdbx_vrpt_summary_em"},
            .sql = one(
                "pdbx_vrpt_summary_em",
                "'q_score', x.q_score, 'atom_inclusion_backbone', x.atom_inclusion_backbone, 'atom_inclusion_all', x.atom_inclusion_all_atoms, 'fsc_resolution', x.calculated_fsc_resolution_by_cutoff_pt_143, 'emdb_resolution', x.emdb_resolution",
                "x.ordinal",
            ),
        },
        .{
            .key = "nmr",
            .requires = &.{"pdbx_vrpt_summary_nmr"},
            .sql = one("pdbx_vrpt_summary_nmr", "'chemical_shift_completeness', x.chemical_shift_completeness, 'medoid_model', x.medoid_model, 'clusters', x.nmrclust_number_of_clusters", "x.ordinal"),
        },
    } },
};

fn loaded(selection: *const Selection, names: []const []const u8) bool {
    for (names) |name| {
        const index = catalog.findCategoryIndex(name) orelse return false;
        if (!selection.contains(index)) return false;
    }
    return true;
}

/// Write the groups of fields as `'group', json_build_object(...)` pairs,
/// each preceded by a comma, for the select list of the entry query.
pub fn writeGroups(writer: *std.Io.Writer, selection: *const Selection) !void {
    for (groups) |group| {
        try writer.print(",\n    '{s}', json_build_object(", .{group.key});
        for (group.fields, 0..) |field, index| {
            try writer.print("{s}\n        '{s}', ", .{ if (index == 0) "" else ",", field.key });
            if (loaded(selection, field.requires)) {
                try writer.writeAll(field.sql);
            } else {
                try writer.writeAll("null");
            }
        }
        try writer.writeAll("\n    )");
    }
}

test "every field names categories of the catalog" {
    for (groups) |group| {
        // json_build_object takes at most 100 arguments.
        try std.testing.expect(group.fields.len <= 50);
        for (group.fields) |field| {
            for (field.requires) |name| {
                if (catalog.findCategoryIndex(name) == null) {
                    std.debug.print("{s}.{s}: unknown category {s}\n", .{ group.key, field.key, name });
                    return error.TestUnexpectedResult;
                }
            }
        }
    }
}

test "fields of unloaded categories are null" {
    var selection: Selection = .none;
    try selection.add("struct");
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try writeGroups(&out.writer, &selection);
    const sql = out.written();
    try std.testing.expect(std.mem.indexOf(u8, sql, "'struct', (select json_build_object('title'") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "'keywords', null") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "'percentiles', null") != null);
}
