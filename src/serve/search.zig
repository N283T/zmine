//! Entry search for `zmine serve`: the searchable attributes, the JSON query
//! a client sends, and the SQL it becomes.
//!
//! The query follows the shape of the RCSB PDB Search API: a tree of `group`
//! nodes (`and`/`or`) over `terminal` nodes, each naming an attribute, an
//! operator, and a value. A terminal matches an entry when any of the
//! entry's values of the attribute satisfies it, as in RCSB's search of
//! multi-valued attributes.
//!
//! Nothing the client sends is spliced into SQL: attribute names select
//! fixed SQL from the table below, operators select fixed SQL fragments, and
//! values are bound as text parameters and cast by the server.

const std = @import("std");
const zmine = @import("zmine");
const catalog = zmine.catalog;
const Selection = zmine.category.Selection;

pub const Kind = enum {
    /// Free text: `contains_phrase`, `exact_match`, `exists`.
    text,
    /// A code compared case-insensitively: `exact_match`, `exists`.
    keyword,
    /// `equals`, `less`, `less_or_equal`, `greater`, `greater_or_equal`, `exists`.
    number,
    /// As `number`, with values written `YYYY-MM-DD`.
    date,
};

/// SQL producing the column `v` of an entry's values of an attribute. It
/// refers to the entry being tested as `b.pdbid`.
const Source = struct {
    /// Category the SQL reads; null for zmine's own tables, which every
    /// entry schema has.
    category: ?[]const u8,
    sql: []const u8,
};

pub const Attribute = struct {
    /// Name in queries: an mmCIF `category.item`, or `zmine.NAME` for a
    /// value zmine derives.
    name: []const u8,
    /// Name for people, such as "Resolution (Å)".
    label: []const u8,
    /// Group the advanced search lists the attribute under.
    group: []const u8,
    description: []const u8,
    kind: Kind,
    /// Whether an entry has at most one value, so that the attribute can be
    /// shown in a result row and sorted by.
    single: bool,
    /// One source, or several combined as `combine` says, of those whose
    /// category is selected. An attribute with none of its categories
    /// selected is unavailable.
    sources: []const Source,
    combine: Combine = .least,
    /// For a multi-valued attribute: whether its values keep the order of
    /// the source, such as authors, rather than being sorted and made
    /// distinct in a result row.
    ordered: bool = false,
};

pub const Combine = enum {
    /// The entry's value is the least of the sources' values.
    least,
    /// The entry's values are those of every source.
    @"union",
};

/// One source reading a column of a category for the entry.
fn column(comptime category: []const u8, comptime name: []const u8) []const Source {
    return &[_]Source{.{ .category = category, .sql = "select x.\"" ++ name ++ "\" as v from \"" ++ category ++ "\" x where x.pdbid = b.pdbid" }};
}

/// One source, the least value of a column for the entry: one value per
/// entry even where a category has several rows, such as joint refinements.
fn least(comptime category: []const u8, comptime name: []const u8) []const Source {
    return &[_]Source{.{ .category = category, .sql = "select min(x.\"" ++ name ++ "\") as v from \"" ++ category ++ "\" x where x.pdbid = b.pdbid" }};
}

/// A column of the entry's primary citation.
fn primary(comptime name: []const u8) []const Source {
    return &[_]Source{.{ .category = "citation", .sql = "select x.\"" ++ name ++ "\" as v from citation x where x.pdbid = b.pdbid and x.id = 'primary'" }};
}

/// Attributes with a label for people, in the groups the advanced search
/// shows them in. Any other item of a selected category is an attribute too,
/// named `category.item` (`resolve`).
pub const attributes = [_]Attribute{
    // Entry
    .{ .name = "pdbid", .label = "PDB ID", .group = "Entry", .description = "PDB ID, either the four-character or the extended form", .kind = .keyword, .single = true, .sources = &.{.{ .category = null, .sql = "select b.pdbid as v" }} },
    .{ .name = "struct.title", .label = "Title", .group = "Entry", .description = "Title of the entry", .kind = .text, .single = true, .sources = column("struct", "title") },
    .{ .name = "struct_keywords.pdbx_keywords", .label = "Classification", .group = "Entry", .description = "Classification of the entry, as one terse term such as HYDROLASE", .kind = .text, .single = true, .sources = column("struct_keywords", "pdbx_keywords") },
    .{ .name = "struct_keywords.text", .label = "Keywords", .group = "Entry", .description = "Keywords of the entry, as free text", .kind = .text, .single = true, .sources = column("struct_keywords", "text") },
    .{ .name = "audit_author.name", .label = "Deposition author", .group = "Entry", .description = "Deposition author, written Family, G.", .kind = .text, .single = false, .ordered = true, .sources = &.{.{ .category = "audit_author", .sql = "select x.name as v from audit_author x where x.pdbid = b.pdbid order by x.pdbx_ordinal" }} },
    .{
        .name = "zmine.initial_release_date",
        .label = "Release date",
        .group = "Entry",
        .description = "Date of the first release: the earliest pdbx_audit_revision_history.revision_date",
        .kind = .date,
        .single = true,
        .sources = &.{.{ .category = "pdbx_audit_revision_history", .sql = "select min(x.revision_date) as v from pdbx_audit_revision_history x where x.pdbid = b.pdbid" }},
    },
    .{ .name = "pdbx_database_status.recvd_initial_deposition_date", .label = "Deposition date", .group = "Entry", .description = "Date the entry was first deposited", .kind = .date, .single = true, .sources = column("pdbx_database_status", "recvd_initial_deposition_date") },
    .{ .name = "pdbx_audit_support.funding_organization", .label = "Funding organization", .group = "Entry", .description = "Organization that funded the work", .kind = .text, .single = false, .sources = column("pdbx_audit_support", "funding_organization") },
    .{ .name = "pdbx_database_related.db_id", .label = "Related entry ID", .group = "Entry", .description = "ID of a related entry in another database, such as an EMDB map or a BMRB entry", .kind = .keyword, .single = false, .sources = column("pdbx_database_related", "db_id") },
    // Publication
    .{ .name = "zmine.citation_title", .label = "Primary citation title", .group = "Publication", .description = "Title of the primary citation", .kind = .text, .single = true, .sources = primary("title") },
    .{ .name = "zmine.citation_journal", .label = "Journal", .group = "Publication", .description = "Journal of the primary citation, abbreviated", .kind = .text, .single = true, .sources = primary("journal_abbrev") },
    .{ .name = "zmine.citation_year", .label = "Publication year", .group = "Publication", .description = "Year of the primary citation", .kind = .number, .single = true, .sources = primary("year") },
    .{ .name = "zmine.citation_pubmed", .label = "PubMed ID", .group = "Publication", .description = "PubMed ID of the primary citation", .kind = .number, .single = true, .sources = primary("pdbx_database_id_pubmed") },
    .{ .name = "zmine.citation_doi", .label = "Citation DOI", .group = "Publication", .description = "DOI of the primary citation", .kind = .keyword, .single = true, .sources = primary("pdbx_database_id_doi") },
    .{ .name = "citation_author.name", .label = "Citation author", .group = "Publication", .description = "Author of any citation of the entry", .kind = .text, .single = false, .sources = column("citation_author", "name") },
    // Experiment
    .{ .name = "exptl.method", .label = "Experimental method", .group = "Experiment", .description = "Experimental method, such as X-RAY DIFFRACTION or ELECTRON MICROSCOPY", .kind = .keyword, .single = false, .sources = column("exptl", "method") },
    .{
        .name = "zmine.resolution",
        .label = "Resolution (Å)",
        .group = "Experiment",
        .description = "Resolution in angstroms: the least of refine.ls_d_res_high and em_3d_reconstruction.resolution",
        .kind = .number,
        .single = true,
        .sources = &.{
            .{ .category = "refine", .sql = "select min(x.ls_d_res_high) from refine x where x.pdbid = b.pdbid" },
            .{ .category = "em_3d_reconstruction", .sql = "select min(x.resolution) from em_3d_reconstruction x where x.pdbid = b.pdbid" },
        },
    },
    .{ .name = "refine.ls_r_factor_r_free", .label = "R-free", .group = "Experiment", .description = "R-free of the refinement; the least where there are several", .kind = .number, .single = true, .sources = least("refine", "ls_r_factor_r_free") },
    .{ .name = "refine.ls_r_factor_r_work", .label = "R-work", .group = "Experiment", .description = "R-work of the refinement; the least where there are several", .kind = .number, .single = true, .sources = least("refine", "ls_r_factor_r_work") },
    .{ .name = "symmetry.space_group_name_h_m", .label = "Space group", .group = "Experiment", .description = "Hermann-Mauguin space-group symbol, such as P 21 21 21", .kind = .text, .single = true, .sources = column("symmetry", "space_group_name_h_m") },
    .{ .name = "exptl_crystal_grow.method", .label = "Crystallization method", .group = "Experiment", .description = "Method of crystal growth, such as VAPOR DIFFUSION, HANGING DROP", .kind = .text, .single = false, .sources = column("exptl_crystal_grow", "method") },
    .{ .name = "exptl_crystal_grow.ph", .label = "Crystallization pH", .group = "Experiment", .description = "pH at which the crystal was grown", .kind = .number, .single = false, .sources = column("exptl_crystal_grow", "ph") },
    .{ .name = "exptl_crystal_grow.temp", .label = "Crystallization temperature (K)", .group = "Experiment", .description = "Temperature in kelvins at which the crystal was grown", .kind = .number, .single = false, .sources = column("exptl_crystal_grow", "temp") },
    .{ .name = "diffrn_source.pdbx_synchrotron_site", .label = "Synchrotron site", .group = "Experiment", .description = "Synchrotron where the data were collected, such as SPRING-8", .kind = .text, .single = false, .sources = column("diffrn_source", "pdbx_synchrotron_site") },
    .{ .name = "diffrn_source.pdbx_synchrotron_beamline", .label = "Beamline", .group = "Experiment", .description = "Beamline where the data were collected, such as BL41XU", .kind = .text, .single = false, .sources = column("diffrn_source", "pdbx_synchrotron_beamline") },
    .{ .name = "em_experiment.aggregation_state", .label = "EM aggregation state", .group = "Experiment", .description = "Aggregation state of the EM specimen, such as PARTICLE or FILAMENT", .kind = .keyword, .single = false, .sources = column("em_experiment", "aggregation_state") },
    .{ .name = "em_experiment.reconstruction_method", .label = "EM reconstruction method", .group = "Experiment", .description = "EM reconstruction method, such as SINGLE PARTICLE or HELICAL", .kind = .keyword, .single = false, .sources = column("em_experiment", "reconstruction_method") },
    .{ .name = "em_3d_reconstruction.num_particles", .label = "EM particles", .group = "Experiment", .description = "Number of particles in the EM reconstruction", .kind = .number, .single = false, .sources = column("em_3d_reconstruction", "num_particles") },
    .{ .name = "em_imaging.microscope_model", .label = "Microscope", .group = "Experiment", .description = "Electron microscope, such as TFS KRIOS", .kind = .text, .single = false, .sources = column("em_imaging", "microscope_model") },
    .{ .name = "em_image_recording.film_or_detector_model", .label = "EM detector", .group = "Experiment", .description = "Detector of the EM images, such as GATAN K3", .kind = .text, .single = false, .sources = column("em_image_recording", "film_or_detector_model") },
    .{ .name = "pdbx_nmr_spectrometer.field_strength", .label = "NMR field strength (MHz)", .group = "Experiment", .description = "Field strength of the NMR spectrometer in MHz", .kind = .number, .single = false, .sources = column("pdbx_nmr_spectrometer", "field_strength") },
    .{ .name = "software.name", .label = "Software", .group = "Experiment", .description = "Software used, such as PHENIX or RELION", .kind = .text, .single = false, .sources = column("software", "name") },
    // Molecules
    .{ .name = "entity.pdbx_description", .label = "Macromolecule name", .group = "Molecules", .description = "Name of a polymer entity, such as Hemoglobin subunit alpha", .kind = .text, .single = false, .sources = &.{.{ .category = "entity", .sql = "select x.pdbx_description as v from entity x where x.pdbid = b.pdbid and x.type = 'polymer'" }} },
    .{ .name = "entity_name_com.name", .label = "Macromolecule synonym", .group = "Molecules", .description = "Common name of an entity", .kind = .text, .single = false, .sources = column("entity_name_com", "name") },
    .{
        .name = "zmine.organism",
        .label = "Source organism",
        .group = "Molecules",
        .description = "Source organism of an entity, by scientific name: entity_src_gen, entity_src_nat, and pdbx_entity_src_syn together",
        .kind = .text,
        .single = false,
        .combine = .@"union",
        .sources = &.{
            .{ .category = "entity_src_gen", .sql = "select x.pdbx_gene_src_scientific_name as v from entity_src_gen x where x.pdbid = b.pdbid" },
            .{ .category = "entity_src_nat", .sql = "select x.pdbx_organism_scientific as v from entity_src_nat x where x.pdbid = b.pdbid" },
            .{ .category = "pdbx_entity_src_syn", .sql = "select x.organism_scientific as v from pdbx_entity_src_syn x where x.pdbid = b.pdbid" },
        },
    },
    .{
        .name = "zmine.taxonomy_id",
        .label = "Source taxonomy ID",
        .group = "Molecules",
        .description = "NCBI taxonomy ID of an entity's source organism, such as 9606",
        .kind = .keyword,
        .single = false,
        .combine = .@"union",
        .sources = &.{
            .{ .category = "entity_src_gen", .sql = "select x.pdbx_gene_src_ncbi_taxonomy_id as v from entity_src_gen x where x.pdbid = b.pdbid" },
            .{ .category = "entity_src_nat", .sql = "select x.pdbx_ncbi_taxonomy_id as v from entity_src_nat x where x.pdbid = b.pdbid" },
            .{ .category = "pdbx_entity_src_syn", .sql = "select x.ncbi_taxonomy_id as v from pdbx_entity_src_syn x where x.pdbid = b.pdbid" },
        },
    },
    .{ .name = "entity_src_gen.pdbx_host_org_scientific_name", .label = "Expression system", .group = "Molecules", .description = "Expression system of an entity, by scientific name", .kind = .text, .single = false, .sources = column("entity_src_gen", "pdbx_host_org_scientific_name") },
    .{ .name = "entity_src_gen.pdbx_gene_src_gene", .label = "Gene name", .group = "Molecules", .description = "Gene of an entity, such as HBB", .kind = .text, .single = false, .sources = column("entity_src_gen", "pdbx_gene_src_gene") },
    .{ .name = "struct_ref.pdbx_db_accession", .label = "Sequence accession (UniProt)", .group = "Molecules", .description = "Sequence database accession of an entity, such as the UniProt accession P69905", .kind = .keyword, .single = false, .sources = column("struct_ref", "pdbx_db_accession") },
    .{ .name = "entity.pdbx_ec", .label = "EC number", .group = "Molecules", .description = "Enzyme Commission number of an entity, such as 3.4.21.4", .kind = .text, .single = false, .sources = column("entity", "pdbx_ec") },
    .{ .name = "entity.pdbx_mutation", .label = "Mutation", .group = "Molecules", .description = "Mutations of an entity as the depositors describe them, such as G12C", .kind = .text, .single = false, .sources = column("entity", "pdbx_mutation") },
    .{ .name = "entity_poly.type", .label = "Polymer type", .group = "Molecules", .description = "Type of a polymer entity, such as polypeptide(L)", .kind = .keyword, .single = false, .sources = column("entity_poly", "type") },
    .{ .name = "entity_poly.pdbx_seq_one_letter_code_can", .label = "Sequence (one-letter)", .group = "Molecules", .description = "Sequence of a polymer entity in one-letter codes; contains finds a motif", .kind = .text, .single = false, .sources = column("entity_poly", "pdbx_seq_one_letter_code_can") },
    .{ .name = "zmine.sequence_length", .label = "Polymer sequence length", .group = "Molecules", .description = "Sequence length of a polymer entity", .kind = .number, .single = false, .sources = &.{.{ .category = null, .sql = "select x.sequence_length as v from zmine_entity_summary x where x.pdbid = b.pdbid and x.type = 'polymer'" }} },
    .{ .name = "pdbx_struct_assembly.oligomeric_details", .label = "Oligomeric state", .group = "Molecules", .description = "Oligomeric state of an assembly, such as tetrameric", .kind = .text, .single = false, .sources = column("pdbx_struct_assembly", "oligomeric_details") },
    .{ .name = "pdbx_struct_assembly.oligomeric_count", .label = "Oligomeric count", .group = "Molecules", .description = "Number of polymer chains in an assembly", .kind = .number, .single = false, .sources = column("pdbx_struct_assembly", "oligomeric_count") },
    // Ligands
    .{ .name = "pdbx_entity_nonpoly.comp_id", .label = "Ligand ID", .group = "Ligands", .description = "Chemical component of a non-polymer entity, such as HEM", .kind = .keyword, .single = false, .sources = column("pdbx_entity_nonpoly", "comp_id") },
    .{ .name = "pdbx_entity_nonpoly.name", .label = "Ligand name", .group = "Ligands", .description = "Name of a non-polymer entity, such as PROTOPORPHYRIN IX CONTAINING FE", .kind = .text, .single = false, .sources = column("pdbx_entity_nonpoly", "name") },
    .{ .name = "chem_comp.id", .label = "Any component ID", .group = "Ligands", .description = "Chemical component anywhere in the entry, polymer residues included, such as ALA or HEM", .kind = .keyword, .single = false, .sources = column("chem_comp", "id") },
    .{ .name = "pdbx_struct_mod_residue.label_comp_id", .label = "Modified residue", .group = "Ligands", .description = "Modified residue in a polymer, such as MSE", .kind = .keyword, .single = false, .sources = column("pdbx_struct_mod_residue", "label_comp_id") },
    .{ .name = "pdbx_molecule.prd_id", .label = "BIRD ID", .group = "Ligands", .description = "BIRD reference molecule in the entry, such as PRD_000001", .kind = .keyword, .single = false, .sources = column("pdbx_molecule", "prd_id") },
    // Validation
    .{ .name = "pdbx_vrpt_summary_geometry.clashscore", .label = "Clashscore", .group = "Validation", .description = "Clashscore of the wwPDB validation report", .kind = .number, .single = true, .sources = least("pdbx_vrpt_summary_geometry", "clashscore") },
    .{ .name = "pdbx_vrpt_summary_geometry.percent_ramachandran_outliers", .label = "Ramachandran outliers (%)", .group = "Validation", .description = "Percentage of Ramachandran outliers in the wwPDB validation report", .kind = .number, .single = true, .sources = least("pdbx_vrpt_summary_geometry", "percent_ramachandran_outliers") },
    .{ .name = "pdbx_vrpt_summary_geometry.percent_rotamer_outliers", .label = "Sidechain outliers (%)", .group = "Validation", .description = "Percentage of side-chain rotamer outliers in the wwPDB validation report", .kind = .number, .single = true, .sources = least("pdbx_vrpt_summary_geometry", "percent_rotamer_outliers") },
    .{ .name = "pdbx_vrpt_summary_diffraction.percent_rsrz_outliers", .label = "RSRZ outliers (%)", .group = "Validation", .description = "Percentage of RSRZ outliers in the wwPDB validation report", .kind = .number, .single = true, .sources = least("pdbx_vrpt_summary_diffraction", "percent_rsrz_outliers") },
    .{ .name = "pdbx_vrpt_summary_em.q_score", .label = "Q-score (EM)", .group = "Validation", .description = "Q-score of the model in its map, from the wwPDB validation report", .kind = .number, .single = true, .sources = least("pdbx_vrpt_summary_em", "q_score") },
    // Counts
    .{ .name = "zmine.entity_count", .label = "Number of entities", .group = "Counts", .description = "Number of entities", .kind = .number, .single = true, .sources = &.{.{ .category = null, .sql = "select count(*) as v from zmine_entity_summary x where x.pdbid = b.pdbid" }} },
    .{ .name = "zmine.polymer_entity_count", .label = "Number of polymer entities", .group = "Counts", .description = "Number of polymer entities", .kind = .number, .single = true, .sources = &.{.{ .category = null, .sql = "select count(*) as v from zmine_entity_summary x where x.pdbid = b.pdbid and x.type = 'polymer'" }} },
    .{ .name = "zmine.chain_count", .label = "Number of chains", .group = "Counts", .description = "Number of chains (struct_asym) in the deposited model", .kind = .number, .single = true, .sources = &.{.{ .category = null, .sql = "select count(*) as v from zmine_chain_summary x where x.pdbid = b.pdbid" }} },
    .{ .name = "zmine.assembly_count", .label = "Number of assemblies", .group = "Counts", .description = "Number of assemblies", .kind = .number, .single = true, .sources = &.{.{ .category = null, .sql = "select count(*) as v from zmine_assembly_summary x where x.pdbid = b.pdbid" }} },
    .{ .name = "zmine.model_count", .label = "Number of models", .group = "Counts", .description = "Number of models in atom_site", .kind = .number, .single = true, .sources = &.{.{ .category = null, .sql = "select x.model_count as v from zmine_atom_site_summary x where x.pdbid = b.pdbid" }} },
    .{ .name = "zmine.atom_site_count", .label = "Number of atoms", .group = "Counts", .description = "Number of atom_site rows", .kind = .number, .single = true, .sources = &.{.{ .category = null, .sql = "select x.row_count as v from zmine_atom_site_summary x where x.pdbid = b.pdbid" }} },
};

/// Attributes shown in every result row, in this order.
pub const result_columns = [_][]const u8{
    "struct.title",
    "exptl.method",
    "zmine.resolution",
    "zmine.initial_release_date",
    "struct_keywords.pdbx_keywords",
    "audit_author.name",
    "zmine.organism",
    "entity.pdbx_description",
    "pdbx_entity_nonpoly.comp_id",
};

/// Counts of the hits by value, for refining a search, as RCSB's search
/// shows beside its results.
const Facet = struct {
    attribute: []const u8,
    kind: enum {
        /// The most frequent values, each entry counted once per value.
        values,
        /// The year of a date.
        year,
        /// Resolution ranges: the index of the range in `resolution_bins`.
        bins,
    },
    limit: usize = 15,
};

const facets = [_]Facet{
    .{ .attribute = "exptl.method", .kind = .values },
    .{ .attribute = "zmine.resolution", .kind = .bins },
    .{ .attribute = "zmine.organism", .kind = .values },
    .{ .attribute = "entity_poly.type", .kind = .values },
    .{ .attribute = "struct_keywords.pdbx_keywords", .kind = .values },
    .{ .attribute = "zmine.initial_release_date", .kind = .year, .limit = 100 },
};

/// Upper bounds of the resolution facet's ranges, in angstroms; a last range
/// holds everything above.
pub const resolution_bins = "1.5,2,2.5,3,4";

/// The attribute of a name: a labeled one, or else any item of the
/// catalog, named `category.column`, whose attribute is allocated with
/// `allocator`. Null for a name that is neither.
pub fn resolve(allocator: std.mem.Allocator, name: []const u8) !?*const Attribute {
    if (findAttribute(name)) |attribute| return attribute;
    const dot = std.mem.indexOfScalar(u8, name, '.') orelse return null;
    const category = catalog.findCategory(name[0..dot]) orelse return null;
    const item = &category.items[category.findColumn(name[dot + 1 ..]) orelse return null];
    const sources = try allocator.alloc(Source, 1);
    sources[0] = .{
        .category = category.name,
        .sql = try std.fmt.allocPrint(allocator, "select x.\"{s}\" as v from \"{s}\" x where x.pdbid = b.pdbid", .{ item.storedColumn(), category.name }),
    };
    const attribute = try allocator.create(Attribute);
    attribute.* = .{
        .name = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ category.name, item.column }),
        .label = "",
        .group = "",
        .description = "",
        .kind = itemKind(item),
        .single = oneRowPerEntry(category),
        .sources = sources,
    };
    return attribute;
}

fn itemKind(item: *const catalog.Item) Kind {
    return switch (item.column_type) {
        .integer, .float => .number,
        .date => .date,
        .text, .boolean => .text,
    };
}

/// Whether a category has at most one row per entry: its key is the entry.
fn oneRowPerEntry(category: *const catalog.Category) bool {
    return category.keys.len == 1 and std.mem.eql(u8, category.keys[0], "entry_id");
}

pub fn findAttribute(name: []const u8) ?*const Attribute {
    for (&attributes) |*attribute| {
        if (std.mem.eql(u8, attribute.name, name)) return attribute;
    }
    return null;
}

fn sourceAvailable(source: Source, selection: *const Selection) bool {
    const name = source.category orelse return true;
    return selection.contains(catalog.findCategoryIndex(name).?);
}

pub fn available(attribute: *const Attribute, selection: *const Selection) bool {
    for (attribute.sources) |source| {
        if (sourceAvailable(source, selection)) return true;
    }
    return false;
}

/// A source's values for every entry at once, as `(pdbid, v)` rows: the
/// source's SQL with its correlation to the entry `b` taken out. A
/// condition then finds its entries with one scan and a join instead of a
/// lookup per entry, which on the full archive is the difference between
/// 0.1 s and 3 s. Null for a source whose values cannot be read so, such as
/// a count, which is 0 for an entry without rows.
fn sourceSet(allocator: std.mem.Allocator, sql: []const u8) !?[]const u8 {
    if (std.mem.eql(u8, sql, "select b.pdbid as v")) return "select b.pdbid, b.pdbid as v from zmine_block b";
    const marker = " where x.pdbid = b.pdbid";
    const at = std.mem.indexOf(u8, sql, marker) orelse return null;
    const head = sql[0..at];
    const rest = sql[at + marker.len ..];
    if (!std.mem.startsWith(u8, head, "select ")) return null;
    const from = std.mem.indexOf(u8, head, " from ") orelse return null;
    const list = head["select ".len..from];
    if (std.mem.startsWith(u8, list, "count(")) return null;
    const aggregate = std.mem.startsWith(u8, list, "min(");
    if (aggregate and std.mem.indexOf(u8, rest, "order by") != null) return null;
    return try std.fmt.allocPrint(allocator, "select x.pdbid, {s}{s}{s} where true{s}{s}", .{
        list,
        if (std.mem.endsWith(u8, list, " as v")) "" else " as v",
        head[from..],
        rest,
        if (aggregate) " group by x.pdbid" else "",
    });
}

/// An available attribute's values for every entry, as `(pdbid, v)` rows,
/// or null where a source has no such form.
fn valueSet(allocator: std.mem.Allocator, attribute: *const Attribute, selection: *const Selection) !?[]const u8 {
    var parts: std.ArrayListUnmanaged([]const u8) = .empty;
    for (attribute.sources) |source| {
        if (!sourceAvailable(source, selection)) continue;
        try parts.append(allocator, (try sourceSet(allocator, source.sql)) orelse return null);
    }
    if (parts.items.len == 1) return parts.items[0];
    var out: std.Io.Writer.Allocating = .init(allocator);
    try out.writer.writeAll(if (attribute.combine == .least) "select u.pdbid, min(u.v) as v from (" else "select u.pdbid, u.v from (");
    for (parts.items, 0..) |part, index| {
        if (index != 0) try out.writer.writeAll(" union all ");
        try out.writer.print("({s})", .{part});
    }
    try out.writer.writeAll(if (attribute.combine == .least) ") u group by u.pdbid" else ") u");
    return out.written();
}

/// Write the SQL of an available attribute's values, a subquery with the
/// column `v`.
fn writeValues(writer: *std.Io.Writer, attribute: *const Attribute, selection: *const Selection) !void {
    if (attribute.sources.len == 1) return writer.writeAll(attribute.sources[0].sql);
    if (attribute.combine == .@"union") {
        try writer.writeAll("select u.v from (");
        var first = true;
        for (attribute.sources) |source| {
            if (!sourceAvailable(source, selection)) continue;
            if (!first) try writer.writeAll(" union all ");
            first = false;
            try writer.print("({s})", .{source.sql});
        }
        return writer.writeAll(") u");
    }
    try writer.writeAll("select least(");
    var first = true;
    for (attribute.sources) |source| {
        if (!sourceAvailable(source, selection)) continue;
        if (!first) try writer.writeAll(", ");
        first = false;
        try writer.print("({s})", .{source.sql});
    }
    try writer.writeAll(") as v");
}

pub const Operator = enum {
    exact_match,
    contains_phrase,
    equals,
    less,
    less_or_equal,
    greater,
    greater_or_equal,
    exists,
    /// Any of a list of values, given as a JSON array: a list of PDB IDs or
    /// accessions pasted in. Compared as `exact_match` is.
    in,

    fn allowed(operator: Operator, kind: Kind) bool {
        return switch (operator) {
            .exists => true,
            .exact_match, .in => kind == .text or kind == .keyword,
            .contains_phrase => kind == .text,
            .equals, .less, .less_or_equal, .greater, .greater_or_equal => kind == .number or kind == .date,
        };
    }

    fn comparison(operator: Operator) []const u8 {
        return switch (operator) {
            .equals => "=",
            .less => "<",
            .less_or_equal => "<=",
            .greater => ">",
            .greater_or_equal => ">=",
            else => unreachable,
        };
    }
};

pub const Sort = struct {
    attribute: *const Attribute,
    descending: bool = false,
    /// Words of a free-text search, for `"attribute": "relevance"`: entries
    /// are ranked by where the words occur, then by release, newest first.
    terms: []const []const u8 = &.{},
};

const max_relevance_terms = 10;
const max_relevance_term_bytes = 100;

/// Where a word of a free-text search counts toward an entry's relevance:
/// as the start of a word of the value, or anywhere in it.
const relevance_fields = [_]struct { attribute: []const u8, word: u8, anywhere: u8 }{
    .{ .attribute = "struct.title", .word = 8, .anywhere = 3 },
    .{ .attribute = "entity.pdbx_description", .word = 6, .anywhere = 2 },
    .{ .attribute = "struct_keywords.pdbx_keywords", .word = 3, .anywhere = 1 },
    .{ .attribute = "struct_keywords.text", .word = 2, .anywhere = 0 },
    .{ .attribute = "zmine.organism", .word = 2, .anywhere = 0 },
    .{ .attribute = "pdbx_entity_nonpoly.comp_id", .word = 6, .anywhere = 0 },
};

/// A text as an SQL string literal.
fn writeLiteral(writer: *std.Io.Writer, prefix: []const u8, text: []const u8, suffix: []const u8, comptime escape: []const u8) !void {
    try writer.writeAll("'");
    try writer.writeAll(prefix);
    for (text) |byte| {
        if (byte == '\'') try writer.writeByte('\'');
        if (std.mem.indexOfScalar(u8, escape, byte) != null) try writer.writeByte('\\');
        try writer.writeByte(byte);
    }
    try writer.writeAll(suffix);
    try writer.writeAll("'");
}

/// For a relevance sort, a join that gives each entry with a word of the
/// search its `r.score`, computed over each field's rows at once: a word
/// that starts a word of the value counts more than one inside a word, and
/// a field counts once per word however many of its values hold it.
fn writeRelevanceJoin(allocator: std.mem.Allocator, writer: *std.Io.Writer, sort: Sort, selection: *const Selection) !void {
    if (sort.terms.len == 0) return;
    try writer.writeAll("\n    left join (select t.pdbid, sum(t.score) as score from (");
    var first = true;
    for (sort.terms) |term| {
        // An entry the word names outranks every other.
        if (!first) try writer.writeAll("\n        union all ");
        first = false;
        try writer.writeAll("select lower(");
        try writeLiteral(writer, "", term, "", "");
        try writer.writeAll(") as pdbid, 100 as score");
        for (relevance_fields) |field| {
            const attribute = findAttribute(field.attribute) orelse continue;
            if (!available(attribute, selection)) continue;
            const set = (try valueSet(allocator, attribute, selection)) orelse continue;
            try writer.writeAll("\n        union all select q.pdbid, max(case when q.v::text ~* ");
            // \m is the start of a word; the term is matched literally.
            try writeLiteral(writer, "\\m", term, "", ".^$*+?()[]{}|\\");
            try writer.print(" then {d} else {d} end) from ({s}) q where q.v::text ilike ", .{ field.word, field.anywhere, set });
            try writeLiteral(writer, "%", term, "%", "%_\\");
            try writer.writeAll(" group by q.pdbid");
        }
    }
    try writer.writeAll(") t group by t.pdbid) r on r.pdbid = b.pdbid");
}

/// The ORDER BY of a search, without the keyword, for rows of `zmine_block b`
/// joined as `writeRelevanceJoin` joins them.
fn writeOrder(writer: *std.Io.Writer, sort: Sort, selection: *const Selection) !void {
    const pdbid = findAttribute("pdbid").?;
    if (sort.terms.len != 0) {
        try writer.writeAll("coalesce(r.score, 0) desc, ");
        if (findAttribute("zmine.initial_release_date")) |release| {
            if (available(release, selection)) {
                try writer.writeAll("(");
                try writeValues(writer, release, selection);
                try writer.writeAll(") desc nulls last, ");
            }
        }
        return writer.writeAll("b.pdbid asc");
    }
    if (sort.attribute != pdbid) {
        try writer.writeAll("(");
        try writeValues(writer, sort.attribute, selection);
        try writer.print(") {s} nulls last, ", .{if (sort.descending) "desc" else "asc"});
    }
    try writer.print("b.pdbid {s}", .{if (sort.descending and sort.attribute == pdbid) "desc" else "asc"});
}

pub const Request = struct {
    sql: []const u8,
    params: []const []const u8,
    /// The attributes of each row in the order a table of them shows: the
    /// PDB ID, then `columns` as requested.
    columns: []const []const u8 = &.{},
    /// For an export: the file format asked for.
    format: ExportFormat = .csv,
    /// For a page with facets: the SQL of the facets alone, one text column
    /// holding the facets object, and a key naming the hits it counts (the
    /// condition with its values), under which the facets can be kept.
    facets_sql: ?[]const u8 = null,
    facets_key: []const u8 = "",
};

pub const ExportFormat = enum { csv, tsv };

/// What a request is for: a page of results, every hit as a file, the SQL
/// of a page for people to read and run with the values written in, or the
/// distribution of one attribute over the hits.
pub const Mode = enum { page, export_rows, sql_text, aggregate };

/// The most rows an export returns.
pub const max_export = 50_000;

/// Why a query was refused. `detail` is a static description; `subject`, if
/// any, borrows from the request.
pub const Refusal = struct {
    message: []const u8,
    subject: ?[]const u8 = null,
};

pub const max_limit = 100;
pub const max_columns = 12;
pub const max_export_columns = 40;
pub const default_limit = 25;
const max_nodes = 64;
const max_depth = 8;
const max_value_bytes = 256;
const max_list_values = 10_000;

pub const Result = union(enum) {
    request: Request,
    refusal: Refusal,
};

const Builder = struct {
    allocator: std.mem.Allocator,
    selection: *const Selection,
    where: std.Io.Writer.Allocating,
    params: std.ArrayListUnmanaged([]const u8) = .empty,
    nodes: usize = 0,
    refusal: ?Refusal = null,

    fn refuse(self: *Builder, message: []const u8, subject: ?[]const u8) error{Refused} {
        self.refusal = .{ .message = message, .subject = subject };
        return error.Refused;
    }

    fn param(self: *Builder, value: []const u8) !usize {
        try self.params.append(self.allocator, value);
        return self.params.items.len;
    }

    fn node(self: *Builder, value: std.json.Value, depth: usize) anyerror!void {
        self.nodes += 1;
        if (self.nodes > max_nodes) return self.refuse("the query has too many nodes", null);
        if (depth > max_depth) return self.refuse("the query is nested too deeply", null);
        const object = switch (value) {
            .object => |object| object,
            else => return self.refuse("a query node must be an object", null),
        };
        const node_type = try self.string(object, "type", true) orelse unreachable;
        if (std.mem.eql(u8, node_type, "group")) return self.group(object, depth);
        if (std.mem.eql(u8, node_type, "terminal")) return self.terminal(object);
        return self.refuse("unknown node type", node_type);
    }

    fn string(self: *Builder, object: std.json.ObjectMap, key: []const u8, required: bool) !?[]const u8 {
        const value = object.get(key) orelse {
            if (required) return self.refuse("a query node lacks a member", key);
            return null;
        };
        return switch (value) {
            .string => |text| text,
            else => self.refuse("a query member must be a string", key),
        };
    }

    fn group(self: *Builder, object: std.json.ObjectMap, depth: usize) !void {
        const logical = try self.string(object, "logical_operator", true) orelse unreachable;
        const joiner = if (std.mem.eql(u8, logical, "and"))
            " and "
        else if (std.mem.eql(u8, logical, "or"))
            " or "
        else
            return self.refuse("logical_operator must be and or or", logical);
        const nodes = switch (object.get("nodes") orelse return self.refuse("a group lacks nodes", null)) {
            .array => |array| array.items,
            else => return self.refuse("nodes must be an array", null),
        };
        if (nodes.len == 0) return self.refuse("a group must have at least one node", null);
        // One condition per line, indented by depth, so that the SQL shown
        // to people reads as the tree it came from.
        const writer = &self.where.writer;
        try writer.writeByte('(');
        for (nodes, 0..) |child, index| {
            try writer.writeByte('\n');
            try writer.splatByteAll(' ', 4 * depth);
            if (index != 0) try writer.writeAll(joiner[1..]);
            try self.node(child, depth + 1);
        }
        try writer.writeByte('\n');
        try writer.splatByteAll(' ', 4 * (depth - 1));
        try writer.writeByte(')');
    }

    fn terminal(self: *Builder, object: std.json.ObjectMap) !void {
        const name = try self.string(object, "attribute", true) orelse unreachable;
        const attribute = try resolve(self.allocator, name) orelse return self.refuse("unknown attribute", name);
        if (!available(attribute, self.selection))
            return self.refuse("the categories this attribute reads are not loaded", name);
        const operator_name = try self.string(object, "operator", true) orelse unreachable;
        const operator = std.meta.stringToEnum(Operator, operator_name) orelse
            return self.refuse("unknown operator", operator_name);
        if (!operator.allowed(attribute.kind))
            return self.refuse("the operator does not apply to this attribute", operator_name);
        const negated = switch (object.get("negation") orelse std.json.Value{ .bool = false }) {
            .bool => |flag| flag,
            else => return self.refuse("negation must be true or false", null),
        };

        const writer = &self.where.writer;
        if (try valueSet(self.allocator, attribute, self.selection)) |set| {
            try writer.print("b.pdbid {s}in (select q.pdbid from ({s}) q where ", .{ if (negated) "not " else "", set });
        } else {
            if (negated) try writer.writeAll("not ");
            try writer.writeAll("exists (select 1 from (");
            try writeValues(writer, attribute, self.selection);
            try writer.writeAll(") q where ");
        }
        if (operator == .exists) {
            if (object.get("value") != null) return self.refuse("exists takes no value", null);
            try writer.writeAll("q.v is not null)");
            return;
        }
        if (operator == .in) {
            const list = switch (object.get("value") orelse return self.refuse("in takes a list of values", null)) {
                .array => |array| array.items,
                else => return self.refuse("in takes a list of values", null),
            };
            if (list.len == 0) return self.refuse("the list of values is empty", null);
            if (list.len > max_list_values) return self.refuse("the list has more than 10000 values", null);
            var joined: std.Io.Writer.Allocating = .init(self.allocator);
            for (list, 0..) |item, index| {
                const text = switch (item) {
                    .string => |text| text,
                    else => return self.refuse("the values of a list must be strings", null),
                };
                if (text.len > max_value_bytes) return self.refuse("a value is too long", null);
                if (std.mem.indexOfAny(u8, text, "\n\r") != null) return self.refuse("a value holds a line break", null);
                if (index != 0) try joined.writer.writeByte('\n');
                try joined.writer.writeAll(text);
            }
            const index = try self.param(joined.written());
            const values = "unnest(string_to_array($";
            if (std.mem.eql(u8, attribute.name, "pdbid")) {
                try writer.print("q.v in (select zmine_pdbid(x) from " ++ values ++ "{d}::text, E'\\n')) x))", .{index});
            } else if (attribute.kind == .keyword) {
                try writer.print("upper(q.v) in (select upper(x) from " ++ values ++ "{d}::text, E'\\n')) x))", .{index});
            } else {
                try writer.print("lower(q.v) in (select lower(x) from " ++ values ++ "{d}::text, E'\\n')) x))", .{index});
            }
            return;
        }
        const text = try self.string(object, "value", true) orelse unreachable;
        if (text.len > max_value_bytes) return self.refuse("the value is too long", null);
        switch (attribute.kind) {
            .text => {
                if (operator == .contains_phrase) {
                    const index = try self.param(try likePattern(self.allocator, text));
                    try writer.print("q.v ilike ${d}::text)", .{index});
                } else {
                    const index = try self.param(text);
                    try writer.print("lower(q.v) = lower(${d}::text))", .{index});
                }
            },
            .keyword => {
                const index = try self.param(text);
                if (std.mem.eql(u8, attribute.name, "pdbid")) {
                    try writer.print("q.v = zmine_pdbid(${d}::text))", .{index});
                } else {
                    try writer.print("upper(q.v) = upper(${d}::text))", .{index});
                }
            },
            .number => {
                if (!isDecimal(text)) return self.refuse("the value is not a number", text);
                const index = try self.param(text);
                try writer.print("q.v {s} ${d}::text::double precision)", .{ operator.comparison(), index });
            },
            .date => {
                if (!isDate(text)) return self.refuse("the value is not a date written YYYY-MM-DD", text);
                const index = try self.param(text);
                try writer.print("q.v {s} ${d}::text::date)", .{ operator.comparison(), index });
            },
        }
    }
};

/// An ILIKE pattern matching `text` anywhere, with the pattern characters
/// of `text` escaped.
fn likePattern(allocator: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.append(allocator, '%');
    for (text) |byte| {
        if (byte == '\\' or byte == '%' or byte == '_') try out.append(allocator, '\\');
        try out.append(allocator, byte);
    }
    try out.append(allocator, '%');
    return out.toOwnedSlice(allocator);
}

/// A decimal number as PostgreSQL's `double precision` input reads it,
/// without its words for infinity and NaN: `-1`, `2.5`, `1e-3`.
fn isDecimal(text: []const u8) bool {
    var index: usize = 0;
    if (index < text.len and (text[index] == '+' or text[index] == '-')) index += 1;
    var digits: usize = 0;
    while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) digits += 1;
    if (index < text.len and text[index] == '.') {
        index += 1;
        while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) digits += 1;
    }
    if (digits == 0) return false;
    if (index < text.len and (text[index] == 'e' or text[index] == 'E')) {
        index += 1;
        if (index < text.len and (text[index] == '+' or text[index] == '-')) index += 1;
        const start = index;
        while (index < text.len and std.ascii.isDigit(text[index])) index += 1;
        if (index == start) return false;
    }
    return index == text.len;
}

fn isDate(text: []const u8) bool {
    if (text.len != 10 or text[4] != '-' or text[7] != '-') return false;
    for (text, 0..) |byte, index| {
        if (index == 4 or index == 7) continue;
        if (!std.ascii.isDigit(byte)) return false;
    }
    const month = std.fmt.parseInt(u8, text[5..7], 10) catch return false;
    const day = std.fmt.parseInt(u8, text[8..10], 10) catch return false;
    return month >= 1 and month <= 12 and day >= 1 and day <= 31;
}

/// Build the SQL of a search request body:
///
/// ```json
/// {"query": NODE, "sort": {"attribute": NAME, "direction": "asc"|"desc"},
///  "offset": 0, "limit": 25}
/// ```
///
/// `query` may be omitted to list every entry. The SQL returns one text
/// column holding `{"total": N, "entries": [...]}`. Everything returned is
/// allocated with `allocator`, which should be an arena.
pub fn build(allocator: std.mem.Allocator, body: []const u8, selection: *const Selection) !Result {
    return buildFor(allocator, body, selection, .page);
}

/// As `build`. For `export_rows`, `limit` may be up to `max_export` and
/// defaults to it, `format` is "csv" or "tsv", and facets are not counted.
pub fn buildFor(allocator: std.mem.Allocator, body: []const u8, selection: *const Selection, mode: Mode) !Result {
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, allocator, body, .{}) catch
        return .{ .refusal = .{ .message = "the request body is not JSON" } };
    const root = switch (parsed) {
        .object => |object| object,
        else => return .{ .refusal = .{ .message = "the request body must be an object" } },
    };
    var builder: Builder = .{
        .allocator = allocator,
        .selection = selection,
        .where = .init(allocator),
    };
    var iterator = root.iterator();
    while (iterator.next()) |member| {
        const known = [_][]const u8{ "query", "sort", "offset", "limit", "facets", "columns" };
        for (known) |name| {
            if (std.mem.eql(u8, member.key_ptr.*, name)) break;
        } else if (!(mode == .export_rows and std.mem.eql(u8, member.key_ptr.*, "format")) and
            !(mode == .aggregate and std.mem.eql(u8, member.key_ptr.*, "aggregate")) and
            !((mode == .aggregate or mode == .sql_text) and std.mem.eql(u8, member.key_ptr.*, "pivot")))
        {
            return .{ .refusal = .{ .message = "unknown request member", .subject = member.key_ptr.* } };
        }
    }

    if (root.get("query")) |query| {
        builder.node(query, 1) catch |err| switch (err) {
            error.Refused => return .{ .refusal = builder.refusal.? },
            else => return err,
        };
    } else {
        try builder.where.writer.writeAll("true");
    }

    const offset = integerMember(root, "offset", 0, std.math.maxInt(i32)) orelse
        return .{ .refusal = .{ .message = "offset must be a non-negative integer" } };
    const limit = switch (mode) {
        .page => integerMember(root, "limit", default_limit, max_limit) orelse
            return .{ .refusal = .{ .message = "limit must be an integer from 0 to 100" } },
        .export_rows => integerMember(root, "limit", max_export, max_export) orelse
            return .{ .refusal = .{ .message = "limit must be an integer from 0 to 50000" } },
        .sql_text => integerMember(root, "limit", default_limit, max_export) orelse
            return .{ .refusal = .{ .message = "limit must be an integer from 0 to 50000" } },
        .aggregate => 0,
    };
    var format: ExportFormat = .csv;
    if (root.get("format")) |value| {
        const text = switch (value) {
            .string => |text| text,
            else => return .{ .refusal = .{ .message = "format must be csv or tsv" } },
        };
        format = std.meta.stringToEnum(ExportFormat, text) orelse
            return .{ .refusal = .{ .message = "format must be csv or tsv", .subject = text } };
    }

    var sort: Sort = .{ .attribute = findAttribute("pdbid").? };
    if (root.get("sort")) |value| {
        const object = switch (value) {
            .object => |object| object,
            else => return .{ .refusal = .{ .message = "sort must be an object" } },
        };
        const name = switch (object.get("attribute") orelse return .{ .refusal = .{ .message = "sort lacks an attribute" } }) {
            .string => |text| text,
            else => return .{ .refusal = .{ .message = "the sort attribute must be a string" } },
        };
        if (std.mem.eql(u8, name, "relevance")) {
            const list = switch (object.get("terms") orelse return .{ .refusal = .{ .message = "a relevance sort needs terms" } }) {
                .array => |array| array.items,
                else => return .{ .refusal = .{ .message = "terms must be an array of words" } },
            };
            if (list.len == 0 or list.len > max_relevance_terms) return .{ .refusal = .{ .message = "a relevance sort takes 1 to 10 terms" } };
            const terms = try allocator.alloc([]const u8, list.len);
            for (list, terms) |item, *term| {
                term.* = switch (item) {
                    .string => |text| text,
                    else => return .{ .refusal = .{ .message = "terms must be an array of words" } },
                };
                if (term.len == 0 or term.len > max_relevance_term_bytes or !std.unicode.utf8ValidateSlice(term.*))
                    return .{ .refusal = .{ .message = "a term must be 1 to 100 bytes of text", .subject = term.* } };
            }
            sort.terms = terms;
        } else {
            const attribute = try resolve(allocator, name) orelse
                return .{ .refusal = .{ .message = "unknown attribute", .subject = name } };
            if (!attribute.single) return .{ .refusal = .{ .message = "an attribute with several values per entry cannot be sorted by", .subject = name } };
            if (!available(attribute, selection))
                return .{ .refusal = .{ .message = "the categories this attribute reads are not loaded", .subject = name } };
            sort.attribute = attribute;
            if (object.get("direction")) |direction| {
                const text = switch (direction) {
                    .string => |text| text,
                    else => return .{ .refusal = .{ .message = "the sort direction must be asc or desc" } },
                };
                if (std.mem.eql(u8, text, "desc")) {
                    sort.descending = true;
                } else if (!std.mem.eql(u8, text, "asc")) {
                    return .{ .refusal = .{ .message = "the sort direction must be asc or desc", .subject = text } };
                }
            }
        }
    }

    // Further attributes to return per entry, for a table of results.
    var columns: std.ArrayListUnmanaged(*const Attribute) = .empty;
    if (root.get("columns")) |value| {
        const list = switch (value) {
            .array => |array| array.items,
            else => return .{ .refusal = .{ .message = "columns must be an array of attribute names" } },
        };
        if (list.len > @as(usize, if (mode == .export_rows) max_export_columns else max_columns)) return .{ .refusal = .{ .message = "too many columns" } };
        for (list) |item| {
            const name = switch (item) {
                .string => |text| text,
                else => return .{ .refusal = .{ .message = "columns must be an array of attribute names" } },
            };
            const attribute = try resolve(allocator, name) orelse
                return .{ .refusal = .{ .message = "unknown attribute", .subject = name } };
            if (!available(attribute, selection))
                return .{ .refusal = .{ .message = "the categories this attribute reads are not loaded", .subject = name } };
            try columns.append(allocator, attribute);
        }
    }

    const want_facets = mode == .page and switch (root.get("facets") orelse std.json.Value{ .bool = false }) {
        .bool => |flag| flag,
        else => return .{ .refusal = .{ .message = "facets must be true or false" } },
    };
    var names: std.ArrayListUnmanaged([]const u8) = .empty;
    try names.append(allocator, "pdbid");
    for (columns.items) |attribute| {
        for (names.items) |earlier| {
            if (std.mem.eql(u8, earlier, attribute.name)) break;
        } else try names.append(allocator, attribute.name);
    }

    if (root.get("pivot")) |pivot| {
        if (root.get("aggregate") != null) return .{ .refusal = .{ .message = "a request is an aggregate or a pivot, not both" } };
        const result = try pivotSql(allocator, pivot, selection, &builder, if (mode == .sql_text) .table else .json);
        return switch (result) {
            .refusal => result,
            .request => |request| if (mode == .sql_text)
                .{ .request = .{ .sql = try inlineParams(allocator, request.sql, request.params), .params = &.{}, .columns = &.{} } }
            else
                result,
        };
    }

    if (mode == .sql_text) {
        var text: std.Io.Writer.Allocating = .init(allocator);
        const out = &text.writer;
        try out.writeAll("-- An entry search of zmine as SQL: one row per entry, in the current schema.\nselect b.pdbid");
        for (names.items[1..]) |name| try writeColumn(out, (try resolve(allocator, name)).?, selection);
        try out.writeAll("\nfrom zmine_block b");
        try writeRelevanceJoin(allocator, out, sort, selection);
        try out.print("\nwhere {s}\norder by ", .{builder.where.written()});
        try writeOrder(out, sort, selection);
        try out.print("\nlimit {d} offset {d};\n", .{ limit, offset });
        return .{ .request = .{ .sql = try inlineParams(allocator, text.written(), builder.params.items), .params = &.{}, .columns = names.items } };
    }

    if (mode == .aggregate) return aggregateSql(allocator, root, selection, &builder);

    var sql: std.Io.Writer.Allocating = .init(allocator);
    const writer = &sql.writer;
    try writer.print(
        \\with hits as materialized (
        \\    select b.pdbid from zmine_block b where {s}
        \\), page as (
        \\    select b.pdbid from hits b
    , .{builder.where.written()});
    try writeRelevanceJoin(allocator, writer, sort, selection);
    try writer.writeAll("\n    order by ");
    try writeOrder(writer, sort, selection);
    try writer.print("\n    offset {d} limit {d}\n)\n", .{ offset, limit });
    try writer.writeAll("select json_build_object('total', (select count(*) from hits), 'entries', coalesce((select json_agg(e) from (\n    select b.pdbid");
    try writeResultColumns(writer, selection);
    for (columns.items, 0..) |attribute, index| {
        // Every row has the standard columns already, and each column once.
        if (isResultColumn(attribute.name)) continue;
        for (columns.items[0..index]) |earlier| {
            if (std.mem.eql(u8, earlier.name, attribute.name)) break;
        } else try writeColumn(writer, attribute, selection);
    }
    try writer.writeAll("\n    from page b\n) e), '[]'::json)");
    try writer.writeAll(")::text");
    var facets_sql: ?[]const u8 = null;
    var facets_key: []const u8 = "";
    if (want_facets) {
        var text: std.Io.Writer.Allocating = .init(allocator);
        try text.writer.print("with hits as materialized (select b.pdbid from zmine_block b where {s})\nselect json_build_object(", .{builder.where.written()});
        try writeFacets(allocator, &text.writer, selection);
        try text.writer.writeAll(")::text");
        facets_sql = text.written();
        var key: std.Io.Writer.Allocating = .init(allocator);
        try key.writer.writeAll(builder.where.written());
        for (builder.params.items) |param| {
            try key.writer.writeByte(0);
            try key.writer.writeAll(param);
        }
        facets_key = key.written();
    }
    return .{ .request = .{ .sql = sql.written(), .params = builder.params.items, .columns = names.items, .format = format, .facets_sql = facets_sql, .facets_key = facets_key } };
}

/// The distribution of one attribute over the hits, as
/// `{"total": N, "attribute": NAME, "kind": K, "entries_with_value": N,
/// "min": X, "max": X, "buckets": [{"value": V, "count": N}, ...]}`: for a
/// number, `bins` equal ranges from the least to the greatest value (bucket
/// 1 to `bins`); for a date, one bucket per year; for text, the `top` most
/// frequent values, those differing only in case together. Each entry
/// counts once per distinct value.
fn aggregateSql(allocator: std.mem.Allocator, root: std.json.ObjectMap, selection: *const Selection, builder: *Builder) !Result {
    const spec = switch (root.get("aggregate") orelse return .{ .refusal = .{ .message = "aggregate names an attribute" } }) {
        .object => |object| object,
        else => return .{ .refusal = .{ .message = "aggregate must be an object" } },
    };
    const name = switch (spec.get("attribute") orelse return .{ .refusal = .{ .message = "aggregate names an attribute" } }) {
        .string => |text| text,
        else => return .{ .refusal = .{ .message = "the aggregate attribute must be a string" } },
    };
    const attribute = try resolve(allocator, name) orelse return .{ .refusal = .{ .message = "unknown attribute", .subject = name } };
    if (!available(attribute, selection))
        return .{ .refusal = .{ .message = "the categories this attribute reads are not loaded", .subject = name } };
    const bins = integerMember(spec, "bins", 20, 100) orelse return .{ .refusal = .{ .message = "bins must be an integer up to 100" } };
    const top = integerMember(spec, "top", 30, 200) orelse return .{ .refusal = .{ .message = "top must be an integer up to 200" } };
    if (bins == 0 or top == 0) return .{ .refusal = .{ .message = "bins and top must be at least 1" } };
    // The range of a histogram: given, or the 1st to 99th percentile, so
    // that a few outliers do not squeeze every value into one bin. Values
    // beyond it count in the first and last bins.
    var range: [2]?f64 = .{ null, null };
    for ([_][]const u8{ "min", "max" }, 0..) |key, index| {
        if (spec.get(key)) |value| range[index] = switch (value) {
            .integer => |number| @floatFromInt(number),
            .float => |number| number,
            else => return .{ .refusal = .{ .message = "min and max must be numbers" } },
        };
    }

    var sql: std.Io.Writer.Allocating = .init(allocator);
    const writer = &sql.writer;
    try writer.print("with hits as materialized (select b.pdbid from zmine_block b where {s}),\nvals as (", .{builder.where.written()});
    // One row per entry and distinct value; text values differing only in
    // case are one.
    if (try valueSet(allocator, attribute, selection)) |set| {
        try writer.writeAll(switch (attribute.kind) {
            .number => "select distinct q.pdbid, q.v::double precision as v",
            .date => "select distinct q.pdbid, extract(year from q.v)::int as v",
            .text, .keyword => "select distinct on (q.pdbid, lower(q.v::text)) q.pdbid, q.v::text as v",
        });
        try writer.print(" from ({s}) q join hits h on h.pdbid = q.pdbid where q.v is not null)", .{set});
    } else {
        try writer.writeAll(switch (attribute.kind) {
            .number => "select b.pdbid, q.v::double precision as v",
            .date => "select b.pdbid, extract(year from q.v)::int as v",
            .text, .keyword => "select b.pdbid, q.v",
        });
        try writer.writeAll(" from hits b cross join lateral (select distinct ");
        try writer.writeAll(if (attribute.kind == .text or attribute.kind == .keyword) "on (lower(s.v::text)) s.v::text as v" else "s.v");
        try writer.writeAll(" from (");
        try writeValues(writer, attribute, selection);
        try writer.writeAll(") s where s.v is not null) q)");
    }
    if (attribute.kind == .number) {
        try writer.writeAll(",\nr0 as (select ");
        if (range[0]) |value| try writer.print("min({d}::double precision)", .{value}) else try writer.writeAll("percentile_cont(0.01) within group (order by v)");
        try writer.writeAll(" as lo, ");
        if (range[1]) |value| try writer.print("min({d}::double precision)", .{value}) else try writer.writeAll("percentile_cont(0.99) within group (order by v)");
        try writer.writeAll(" as hi from vals),\nr as (select lo, case when hi > lo then hi else lo + 1 end as hi from r0)");
    }
    try writer.writeAll("\nselect json_build_object('total', (select count(*) from hits), 'attribute', ");
    try writer.print("'{s}', 'kind', '{s}', 'entries_with_value', (select count(distinct pdbid) from vals)", .{ attribute.name, switch (attribute.kind) {
        .number => "histogram",
        .date => "year",
        .text, .keyword => "values",
    } });
    switch (attribute.kind) {
        .number => try writer.print(
            \\, 'min', (select min(v) from vals), 'max', (select max(v) from vals),
            \\ 'range_min', (select lo from r), 'range_max', (select hi from r), 'bins', {d},
            \\ 'buckets', (select coalesce(json_agg(json_build_object('value', x.k, 'count', x.n) order by x.k), '[]'::json) from (
            \\    select greatest(1, least(width_bucket(v, r.lo, r.hi, {d}), {d})) as k, count(*) as n
            \\    from vals, r group by 1) x)
        , .{ bins, bins, bins }),
        .date => try writer.writeAll(
            \\, 'min', (select min(v) from vals), 'max', (select max(v) from vals),
            \\ 'buckets', (select coalesce(json_agg(json_build_object('value', x.v, 'count', x.n) order by x.v), '[]'::json) from (
            \\    select v, count(*) as n from vals group by v) x)
        ),
        .text, .keyword => try writer.print(
            \\, 'distinct_values', (select count(distinct lower(v)) from vals),
            \\ 'buckets', (select coalesce(json_agg(json_build_object('value', x.v, 'count', x.n) order by x.n desc, x.v), '[]'::json) from (
            \\    select mode() within group (order by v) as v, count(*) as n from vals group by lower(v) order by n desc, 1 limit {d}) x)
        , .{top}),
    }
    try writer.writeAll(")::text");
    return .{ .request = .{ .sql = sql.written(), .params = builder.params.items } };
}

/// The most groups a pivot's rows, and its columns, may have.
pub const max_pivot_rows = 50;
pub const max_pivot_columns = 20;

const PivotOp = enum { count, mean, median, min, max };

const PivotDimension = struct {
    attribute: *const Attribute,
    /// Histogram bins of a number; groups kept of a text, the rest are
    /// "other".
    bins: i64,
    top: i64,
};

fn pivotDimension(allocator: std.mem.Allocator, value: std.json.Value, selection: *const Selection, max_top: i64) !union(enum) { dimension: PivotDimension, refusal: Refusal } {
    const object = switch (value) {
        .object => |object| object,
        else => return .{ .refusal = .{ .message = "a pivot dimension must be an object" } },
    };
    const name = switch (object.get("attribute") orelse return .{ .refusal = .{ .message = "a pivot dimension names an attribute" } }) {
        .string => |text| text,
        else => return .{ .refusal = .{ .message = "a pivot dimension names an attribute" } },
    };
    const attribute = try resolve(allocator, name) orelse return .{ .refusal = .{ .message = "unknown attribute", .subject = name } };
    if (!available(attribute, selection))
        return .{ .refusal = .{ .message = "the categories this attribute reads are not loaded", .subject = name } };
    const bins = integerMember(object, "bins", 10, 50) orelse return .{ .refusal = .{ .message = "bins must be an integer from 1 to 50" } };
    const top = integerMember(object, "top", @min(12, max_top), max_top) orelse return .{ .refusal = .{ .message = "top is too large" } };
    if (bins == 0 or top == 0) return .{ .refusal = .{ .message = "bins and top must be at least 1" } };
    return .{ .dimension = .{ .attribute = attribute, .bins = bins, .top = top } };
}

/// The entries of the hits with their values of an attribute, one row per
/// entry and distinct value, as `select pdbid, v`.
fn writeHitValues(allocator: std.mem.Allocator, writer: *std.Io.Writer, attribute: *const Attribute, selection: *const Selection) !void {
    if (try valueSet(allocator, attribute, selection)) |set| {
        try writer.print("select distinct q.pdbid, q.v from ({s}) q join hits h on h.pdbid = q.pdbid where q.v is not null", .{set});
    } else {
        try writer.writeAll("select b.pdbid, q.v from hits b cross join lateral (select distinct s.v from (");
        try writeValues(writer, attribute, selection);
        try writer.writeAll(") s where s.v is not null) q");
    }
}

/// CTEs `z{n}` (the values), for a number `r{n}` (its range), `v{n}` (each
/// entry's group keys as text, with the value as written for a text), and
/// `g{n}` (the groups kept: key, label, entries). Entries of a text value
/// outside the kept groups are in the group with the key '' ("other").
fn writePivotDimension(allocator: std.mem.Allocator, writer: *std.Io.Writer, n: u8, d: PivotDimension, selection: *const Selection) !void {
    try writer.print(",\nz{d} as (", .{n});
    try writeHitValues(allocator, writer, d.attribute, selection);
    try writer.writeAll(")");
    switch (d.attribute.kind) {
        .number => {
            try writer.print(
                \\,
                \\r{d} as (select lo, case when hi > lo then hi else lo + 1 end as hi from (
                \\    select percentile_cont(0.01) within group (order by v::double precision) as lo,
                \\           percentile_cont(0.99) within group (order by v::double precision) as hi from z{d}) x),
                \\v{d} as (select distinct z.pdbid, greatest(1, least(width_bucket(z.v::double precision, r.lo, r.hi, {d}), {d}))::text as k from z{d} z, r{d} r),
                \\g{d} as (select k, k as label, count(*) as n from v{d} group by k)
            , .{ n, n, n, d.bins, d.bins, n, n, n, n });
        },
        .date => try writer.print(
            \\,
            \\v{d} as (select distinct z.pdbid, extract(year from z.v)::int::text as k from z{d} z),
            \\g{d} as (select k, k as label, count(*) as n from v{d} group by k)
        , .{ n, n, n, n }),
        .text, .keyword => try writer.print(
            \\,
            \\w{d} as (select distinct on (z.pdbid, lower(z.v::text)) z.pdbid, lower(z.v::text) as k, z.v::text as raw from z{d} z),
            \\t{d} as (select k, mode() within group (order by raw) as label, count(*) as n from w{d} group by k order by n desc, k limit {d}),
            \\v{d} as (select distinct w.pdbid, coalesce(t.k, '') as k from w{d} w left join t{d} t on t.k = w.k),
            \\g{d} as (select k, coalesce((select t.label from t{d} t where t.k = v.k), 'Other') as label, count(*) as n from v{d} v group by k)
        , .{ n, n, n, n, d.top, n, n, n, n, n, n }),
    }
}

/// A pivot of the hits: entries grouped by one attribute (`rows`) and
/// optionally a second (`columns`), counted, or a measure of a numeric
/// attribute with one value per entry over each group's entries. A number
/// is grouped into bins over its 1st to 99th percentile, a date by year,
/// and a text by value (case folded) with the less frequent ones as
/// "other". An entry with several values is in each of their groups.
fn pivotSql(allocator: std.mem.Allocator, value: std.json.Value, selection: *const Selection, builder: *Builder, output: enum { json, table }) !Result {
    const spec = switch (value) {
        .object => |object| object,
        else => return .{ .refusal = .{ .message = "pivot must be an object" } },
    };
    var keys = spec.iterator();
    while (keys.next()) |member| {
        for ([_][]const u8{ "rows", "columns", "measure" }) |name| {
            if (std.mem.eql(u8, member.key_ptr.*, name)) break;
        } else return .{ .refusal = .{ .message = "unknown pivot member", .subject = member.key_ptr.* } };
    }
    const rows = switch (try pivotDimension(allocator, spec.get("rows") orelse return .{ .refusal = .{ .message = "a pivot needs rows" } }, selection, max_pivot_rows)) {
        .dimension => |d| d,
        .refusal => |r| return .{ .refusal = r },
    };
    var columns: ?PivotDimension = null;
    if (spec.get("columns")) |c| if (c != .null) {
        columns = switch (try pivotDimension(allocator, c, selection, max_pivot_columns)) {
            .dimension => |d| d,
            .refusal => |r| return .{ .refusal = r },
        };
    };
    var op: PivotOp = .count;
    var measured: ?*const Attribute = null;
    if (spec.get("measure")) |m| if (m != .null) {
        const object = switch (m) {
            .object => |object| object,
            else => return .{ .refusal = .{ .message = "measure must be an object" } },
        };
        const op_text = switch (object.get("op") orelse std.json.Value{ .string = "count" }) {
            .string => |text| text,
            else => return .{ .refusal = .{ .message = "the measure op must be count, mean, median, min, or max" } },
        };
        op = std.meta.stringToEnum(PivotOp, op_text) orelse
            return .{ .refusal = .{ .message = "the measure op must be count, mean, median, min, or max", .subject = op_text } };
        if (op != .count) {
            const name = switch (object.get("attribute") orelse return .{ .refusal = .{ .message = "the measure names a numeric attribute" } }) {
                .string => |text| text,
                else => return .{ .refusal = .{ .message = "the measure names a numeric attribute" } },
            };
            const attribute = try resolve(allocator, name) orelse return .{ .refusal = .{ .message = "unknown attribute", .subject = name } };
            if (attribute.kind != .number) return .{ .refusal = .{ .message = "the measure names a numeric attribute", .subject = name } };
            if (!attribute.single) return .{ .refusal = .{ .message = "the measure needs an attribute with one value per entry", .subject = name } };
            if (!available(attribute, selection))
                return .{ .refusal = .{ .message = "the categories this attribute reads are not loaded", .subject = name } };
            measured = attribute;
        }
    };

    var sql: std.Io.Writer.Allocating = .init(allocator);
    const writer = &sql.writer;
    if (output == .table) try writer.writeAll("-- A pivot of an entry search of zmine as SQL, in the current schema.\n");
    try writer.print("with hits as materialized (select b.pdbid from zmine_block b where {s})", .{builder.where.written()});
    try writePivotDimension(allocator, writer, 1, rows, selection);
    if (columns) |c| try writePivotDimension(allocator, writer, 2, c, selection);
    if (measured) |attribute| {
        try writer.writeAll(",\nm as (select z.pdbid, z.v::double precision as v from (");
        try writeHitValues(allocator, writer, attribute, selection);
        try writer.writeAll(") z)");
    }
    try writer.writeAll(if (columns != null)
        ",\nc as (select v1.k as k1, v2.k as k2, v1.pdbid from v1 join v2 on v2.pdbid = v1.pdbid)"
    else
        ",\nc as (select v1.k as k1, ''::text as k2, v1.pdbid from v1)");
    try writer.writeAll(",\ncells as (select c.k1, c.k2, count(*) as n");
    if (measured != null) try writer.writeAll(switch (op) {
        .count => "",
        .mean => ", avg(m.v) as value",
        .median => ", percentile_cont(0.5) within group (order by m.v) as value",
        .min => ", min(m.v) as value",
        .max => ", max(m.v) as value",
    });
    try writer.writeAll(" from c");
    if (measured != null) try writer.writeAll(" left join m on m.pdbid = c.pdbid");
    try writer.writeAll(" group by c.k1, c.k2)");

    if (output == .table) {
        try writer.writeAll("\nselect g1.label as rows");
        if (columns != null) try writer.writeAll(", g2.label as columns");
        try writer.writeAll(", cells.n as entries");
        if (measured != null) try writer.writeAll(", cells.value");
        try writer.writeAll("\nfrom cells join g1 on g1.k = cells.k1");
        if (columns != null) try writer.writeAll(" join g2 on g2.k = cells.k2");
        try writer.writeAll("\norder by g1.n desc, g1.label");
        if (columns != null) try writer.writeAll(", g2.n desc, g2.label");
        try writer.writeAll(";\n");
        return .{ .request = .{ .sql = sql.written(), .params = builder.params.items } };
    }

    try writer.writeAll("\nselect json_build_object('total', (select count(*) from hits)");
    try writer.writeAll(", 'entries_with_value', (select count(distinct pdbid) from c)");
    try writer.print(", 'op', '{s}'", .{@tagName(op)});
    for ([_]?PivotDimension{ rows, columns }, [_][]const u8{ "rows", "columns" }, 1..) |dimension, key, n| {
        const d = dimension orelse {
            try writer.print(", '{s}', null", .{key});
            continue;
        };
        try writer.print(", '{s}', json_build_object('attribute', '{s}', 'kind', '{s}'", .{ key, d.attribute.name, switch (d.attribute.kind) {
            .number => "histogram",
            .date => "year",
            .text, .keyword => "values",
        } });
        if (d.attribute.kind == .number) try writer.print(", 'range_min', (select lo from r{d}), 'range_max', (select hi from r{d}), 'bins', {d}", .{ n, n, d.bins });
        try writer.print(", 'groups', (select coalesce(json_agg(json_build_object('key', k, 'label', label, 'count', n) order by ", .{});
        try writer.writeAll(if (d.attribute.kind == .text or d.attribute.kind == .keyword) "k = '', n desc, label" else "k::int");
        try writer.print("), '[]'::json) from g{d}))", .{n});
    }
    try writer.writeAll(", 'cells', (select coalesce(json_agg(json_build_array(k1, k2, n");
    if (measured != null) try writer.writeAll(", value");
    try writer.writeAll(")), '[]'::json) from cells))::text");
    return .{ .request = .{ .sql = sql.written(), .params = builder.params.items } };
}

/// The SQL with each `$N` replaced by its value as a quoted literal.
fn inlineParams(allocator: std.mem.Allocator, sql: []const u8, params: []const []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    var index: usize = 0;
    while (index < sql.len) {
        if (sql[index] == '$' and index + 1 < sql.len and std.ascii.isDigit(sql[index + 1])) {
            var end = index + 1;
            while (end < sql.len and std.ascii.isDigit(sql[end])) end += 1;
            const number = try std.fmt.parseInt(usize, sql[index + 1 .. end], 10);
            try out.writer.writeByte('\'');
            for (params[number - 1]) |byte| {
                if (byte == '\'') try out.writer.writeByte('\'');
                try out.writer.writeByte(byte);
            }
            try out.writer.writeByte('\'');
            index = end;
        } else {
            try out.writer.writeByte(sql[index]);
            index += 1;
        }
    }
    return out.written();
}

/// Write the entries of a search answer (`{"entries": [...]}`) as CSV or
/// TSV with a header row of the column names: an array as its values joined
/// by "; ", null as nothing. TSV has no quoting, so tabs and line breaks in
/// a value become spaces.
pub fn writeExport(allocator: std.mem.Allocator, writer: *std.Io.Writer, answer: std.json.Value, columns: []const []const u8, format: ExportFormat) !void {
    const separator: u8 = if (format == .csv) ',' else '\t';
    for (columns, 0..) |name, index| {
        if (index != 0) try writer.writeByte(separator);
        try writeField(writer, name, format);
    }
    try writer.writeAll(if (format == .csv) "\r\n" else "\n");
    const entries = answer.object.get("entries").?.array.items;
    var buffer: std.Io.Writer.Allocating = .init(allocator);
    defer buffer.deinit();
    for (entries) |entry| {
        for (columns, 0..) |name, index| {
            if (index != 0) try writer.writeByte(separator);
            buffer.clearRetainingCapacity();
            try writeValueText(&buffer.writer, entry.object.get(name) orelse .null);
            try writeField(writer, buffer.written(), format);
        }
        try writer.writeAll(if (format == .csv) "\r\n" else "\n");
    }
}

fn writeValueText(writer: *std.Io.Writer, value: std.json.Value) !void {
    switch (value) {
        .null => {},
        .string => |text| try writer.writeAll(text),
        .number_string => |text| try writer.writeAll(text),
        .integer => |number| try writer.print("{d}", .{number}),
        .float => |number| try writer.print("{d}", .{number}),
        .bool => |flag| try writer.writeAll(if (flag) "true" else "false"),
        .array => |array| for (array.items, 0..) |item, index| {
            if (index != 0) try writer.writeAll("; ");
            try writeValueText(writer, item);
        },
        .object => try std.json.Stringify.value(value, .{}, writer),
    }
}

fn writeField(writer: *std.Io.Writer, text: []const u8, format: ExportFormat) !void {
    switch (format) {
        .csv => {
            const needs_quotes = std.mem.indexOfAny(u8, text, ",\"\r\n") != null;
            if (!needs_quotes) return writer.writeAll(text);
            try writer.writeByte('"');
            for (text) |byte| {
                if (byte == '"') try writer.writeByte('"');
                try writer.writeByte(byte);
            }
            try writer.writeByte('"');
        },
        .tsv => for (text) |byte| try writer.writeByte(switch (byte) {
            '\t', '\r', '\n' => ' ',
            else => byte,
        }),
    }
}

/// The facets object's members, `'attribute', [{"value": V, "count": N}, ...]`, over the
/// hits, with the facets whose attribute is available. Each entry counts
/// once per value.
/// The members of the facets object: `'attribute', [...]` pairs.
fn writeFacets(allocator: std.mem.Allocator, writer: *std.Io.Writer, selection: *const Selection) !void {
    var first = true;
    for (facets) |facet| {
        const attribute = findAttribute(facet.attribute).?;
        if (!available(attribute, selection)) continue;
        if (!first) try writer.writeAll(",");
        first = false;
        try writer.print("\n    '{s}', (select coalesce(json_agg(json_build_object('value', f.v, 'count', f.n) order by ", .{facet.attribute});
        try writer.writeAll(switch (facet.kind) {
            .values => "f.n desc, f.v",
            .year => "f.v desc",
            .bins => "f.v",
        });
        // Values differing only in case are counted together, as the search
        // compares them, under their most common spelling.
        if (try valueSet(allocator, attribute, selection)) |set| {
            try writer.writeAll(switch (facet.kind) {
                .values => "), '[]'::json) from (select mode() within group (order by q.v) as v, count(distinct q.pdbid) as n",
                .year => "), '[]'::json) from (select extract(year from q.v)::int as v, count(distinct q.pdbid) as n",
                .bins => "), '[]'::json) from (select width_bucket(q.v, array[" ++ resolution_bins ++ "]::double precision[]) as v, count(distinct q.pdbid) as n",
            });
            try writer.print(" from ({s}) q join hits h on h.pdbid = q.pdbid where q.v is not null group by {s} order by n desc, 1 limit {d}) f)", .{
                set,
                if (facet.kind == .values) "lower(q.v)" else "1",
                facet.limit,
            });
            continue;
        }
        try writer.writeAll(switch (facet.kind) {
            .values => "), '[]'::json) from (select mode() within group (order by q.v) as v, count(*) as n from hits b cross join lateral (select distinct on (lower(s.v)) ",
            else => "), '[]'::json) from (select q.v, count(*) as n from hits b cross join lateral (select distinct ",
        });
        try writer.writeAll(switch (facet.kind) {
            .values => "s.v",
            .year => "extract(year from s.v)::int as v",
            .bins => "width_bucket(s.v, array[" ++ resolution_bins ++ "]::double precision[]) as v",
        });
        try writer.writeAll(" from (");
        try writeValues(writer, attribute, selection);
        try writer.print(") s where s.v is not null) q group by {s} order by n desc, 1 limit {d}) f)", .{
            if (facet.kind == .values) "lower(q.v)" else "q.v",
            facet.limit,
        });
    }
}

/// The result columns of an entry `b`, each prefixed with a comma, null
/// where the attribute is unavailable. A multi-valued attribute is an array.
fn isResultColumn(name: []const u8) bool {
    if (std.mem.eql(u8, name, "pdbid")) return true;
    for (result_columns) |standard| {
        if (std.mem.eql(u8, standard, name)) return true;
    }
    return false;
}

pub fn writeResultColumns(writer: *std.Io.Writer, selection: *const Selection) !void {
    for (result_columns) |name| try writeColumn(writer, findAttribute(name).?, selection);
}

/// One result column, prefixed with a comma and named after the attribute:
/// null where the attribute is unavailable, an array for a multi-valued one.
fn writeColumn(writer: *std.Io.Writer, attribute: *const Attribute, selection: *const Selection) !void {
    const name = attribute.name;
    try writer.writeAll(",\n        ");
    if (!available(attribute, selection)) {
        try writer.print("null as \"{s}\"", .{name});
    } else if (attribute.single) {
        try writer.writeAll("(");
        try writeValues(writer, attribute, selection);
        try writer.print(") as \"{s}\"", .{name});
    } else if (attribute.ordered) {
        try writer.writeAll("(select coalesce(json_agg(q.v), '[]'::json) from (");
        try writeValues(writer, attribute, selection);
        try writer.print(") q where q.v is not null) as \"{s}\"", .{name});
    } else {
        try writer.writeAll("(select coalesce(json_agg(distinct q.v order by q.v), '[]'::json) from (");
        try writeValues(writer, attribute, selection);
        try writer.print(") q where q.v is not null) as \"{s}\"", .{name});
    }
}

/// `{"attributes": [...]}` describing every attribute and whether it can be
/// used with this selection.
pub fn writeAttributes(writer: *std.Io.Writer, selection: *const Selection) !void {
    var stringify: std.json.Stringify = .{ .writer = writer };
    try stringify.beginObject();
    try stringify.objectField("attributes");
    try stringify.beginArray();
    for (&attributes) |*attribute| {
        try stringify.beginObject();
        try stringify.objectField("name");
        try stringify.write(attribute.name);
        try stringify.objectField("label");
        try stringify.write(attribute.label);
        try stringify.objectField("group");
        try stringify.write(attribute.group);
        try stringify.objectField("description");
        try stringify.write(attribute.description);
        try stringify.objectField("kind");
        try stringify.write(@tagName(attribute.kind));
        try stringify.objectField("single");
        try stringify.write(attribute.single);
        try stringify.objectField("available");
        try stringify.write(available(attribute, selection));
        try stringify.objectField("operators");
        try stringify.beginArray();
        for (std.enums.values(Operator)) |operator| {
            if (operator.allowed(attribute.kind)) try stringify.write(@tagName(operator));
        }
        try stringify.endArray();
        try stringify.endObject();
    }
    try stringify.endArray();
    // Every selected category as [name, [[column, kind, single], ...], key
    // columns]; the operators of a kind are in "operators".
    try stringify.objectField("categories");
    try stringify.beginArray();
    var iterator = selection.included.iterator(.{});
    while (iterator.next()) |index| {
        const category = &catalog.categories[index];
        try stringify.beginArray();
        try stringify.write(category.name);
        try stringify.beginArray();
        for (category.items) |*item| {
            try stringify.beginArray();
            try stringify.write(item.column);
            try stringify.write(@tagName(itemKind(item)));
            try stringify.write(oneRowPerEntry(category));
            try stringify.endArray();
        }
        try stringify.endArray();
        try stringify.write(category.keys);
        try stringify.endArray();
    }
    try stringify.endArray();
    try stringify.objectField("operators");
    try stringify.beginObject();
    for (std.enums.values(Kind)) |kind| {
        try stringify.objectField(@tagName(kind));
        try stringify.beginArray();
        for (std.enums.values(Operator)) |operator| {
            if (operator.allowed(kind)) try stringify.write(@tagName(operator));
        }
        try stringify.endArray();
    }
    try stringify.endObject();
    try stringify.endObject();
}

fn integerMember(object: std.json.ObjectMap, key: []const u8, default: i64, max: i64) ?i64 {
    const value = object.get(key) orelse return default;
    return switch (value) {
        .integer => |number| if (number >= 0 and number <= max) number else null,
        else => null,
    };
}

test "every attribute source names a catalog category" {
    for (&attributes) |*attribute| {
        try std.testing.expect(attribute.sources.len > 0);
        // The least of several values needs an order; a union, values that
        // may be several.
        try std.testing.expect(attribute.sources.len == 1 or switch (attribute.combine) {
            .least => attribute.kind == .number,
            .@"union" => !attribute.single,
        });
        for (attribute.sources) |source| {
            if (source.category) |name| try std.testing.expect(catalog.findCategoryIndex(name) != null);
        }
    }
    for (result_columns) |name| try std.testing.expect(findAttribute(name) != null);
    for (facets) |facet| try std.testing.expect(findAttribute(facet.attribute) != null);
}

fn defaultSelection() Selection {
    var selection: Selection = .none;
    for ([_][]const u8{ "struct", "struct_keywords", "exptl", "refine", "em_3d_reconstruction", "pdbx_audit_revision_history", "entity_poly", "pdbx_entity_nonpoly" }) |name| {
        selection.add(name) catch unreachable;
    }
    return selection;
}

test "a query becomes parameterized SQL" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const selection = defaultSelection();
    const result = try build(arena.allocator(),
        \\{"query": {"type": "group", "logical_operator": "and", "nodes": [
        \\  {"type": "terminal", "attribute": "struct.title", "operator": "contains_phrase", "value": "50%_x"},
        \\  {"type": "terminal", "attribute": "zmine.resolution", "operator": "less_or_equal", "value": "2.0"},
        \\  {"type": "terminal", "attribute": "pdbx_entity_nonpoly.comp_id", "operator": "exact_match", "value": "hem", "negation": true}
        \\]}, "sort": {"attribute": "zmine.resolution", "direction": "desc"}, "limit": 10}
    , &selection);
    const request = result.request;
    try std.testing.expectEqual(@as(usize, 3), request.params.len);
    try std.testing.expectEqualStrings("%50\\%\\_x%", request.params[0]);
    try std.testing.expectEqualStrings("2.0", request.params[1]);
    try std.testing.expectEqualStrings("hem", request.params[2]);
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "q.v ilike $1::text") != null);
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "q.v <= $2::text::double precision") != null);
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "b.pdbid not in (select q.pdbid from (select x.pdbid, x.\"comp_id\" as v from \"pdbx_entity_nonpoly\" x where true) q where upper(q.v) = upper($3::text))") != null);
    // A least of several sources becomes the least per entry.
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "b.pdbid in (select q.pdbid from (select u.pdbid, min(u.v) as v from ((select x.pdbid, min(x.ls_d_res_high) as v from refine x where true group by x.pdbid) union all (select x.pdbid, min(x.resolution) as v from em_3d_reconstruction x where true group by x.pdbid)) u group by u.pdbid) q where q.v <= $2::text::double precision)") != null);
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "desc nulls last, b.pdbid asc") != null);
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "offset 0 limit 10") != null);
    // No value reaches the SQL text.
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "50") == null);
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "hem") == null);
}

test "a combined attribute reads only the selected categories" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var selection: Selection = .none;
    try selection.add("refine");
    const result = try build(arena.allocator(),
        \\{"query": {"type": "terminal", "attribute": "zmine.resolution", "operator": "less", "value": "3"}}
    , &selection);
    try std.testing.expect(std.mem.indexOf(u8, result.request.sql, "em_3d_reconstruction") == null);
    try std.testing.expect(std.mem.indexOf(u8, result.request.sql, "from refine x") != null);
    // The title column is null without struct.
    try std.testing.expect(std.mem.indexOf(u8, result.request.sql, "null as \"struct.title\"") != null);
}

test "a union attribute and facets" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var selection: Selection = .none;
    try selection.add("entity_src_gen");
    try selection.add("pdbx_entity_src_syn");
    try selection.add("exptl");
    const result = try build(arena.allocator(),
        \\{"query": {"type": "terminal", "attribute": "zmine.organism", "operator": "exact_match", "value": "Homo sapiens"}, "facets": true}
    , &selection);
    const sql = result.request.sql;
    try std.testing.expect(std.mem.indexOf(u8, sql, "select u.v from ((select x.pdbx_gene_src_scientific_name as v from entity_src_gen x where x.pdbid = b.pdbid) union all (select x.organism_scientific") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "entity_src_nat") == null);
    // Facets are their own query, kept under the condition and its values.
    const facets_sql = result.request.facets_sql.?;
    try std.testing.expect(std.mem.indexOf(u8, sql, "'facets'") == null);
    try std.testing.expect(std.mem.indexOf(u8, facets_sql, "with hits as materialized") != null);
    try std.testing.expect(std.mem.indexOf(u8, facets_sql, "'exptl.method', (select coalesce(") != null);
    try std.testing.expect(std.mem.indexOf(u8, facets_sql, "'zmine.organism', (select coalesce(") != null);
    try std.testing.expect(std.mem.endsWith(u8, result.request.facets_key, "\x00Homo sapiens"));
    // Facets of unavailable attributes are left out.
    try std.testing.expect(std.mem.indexOf(u8, facets_sql, "'zmine.resolution', (select") == null);
    const plain = try build(arena.allocator(), "{}", &selection);
    try std.testing.expect(plain.request.facets_sql == null);
    try std.testing.expect((try build(arena.allocator(), "{\"facets\": 1}", &selection)) == .refusal);
}

test "any item of the catalog is an attribute" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var selection: Selection = .none;
    try selection.add("refine");
    try selection.add("cell");
    const result = try build(allocator,
        \\{"query": {"type": "terminal", "attribute": "refine.ls_number_reflns_obs", "operator": "greater", "value": "1000"},
        \\ "sort": {"attribute": "cell.length_a", "direction": "desc"}, "columns": ["refine.pdbx_refine_id", "cell.volume"]}
    , &selection);
    const sql = result.request.sql;
    try std.testing.expect(std.mem.indexOf(u8, sql, "b.pdbid in (select q.pdbid from (select x.pdbid, x.\"ls_number_reflns_obs\" as v from \"refine\" x where true) q where") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "q.v > $1::text::double precision") != null);
    // cell has one row per entry, so it can be sorted by and is one value.
    try std.testing.expect(std.mem.indexOf(u8, sql, "(select x.\"length_a\" as v from \"cell\" x where x.pdbid = b.pdbid) desc nulls last") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "(select x.\"volume\" as v from \"cell\" x where x.pdbid = b.pdbid) as \"cell.volume\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "json_agg(distinct q.v order by q.v), '[]'::json) from (select x.\"pdbx_refine_id\"") != null);
    // refine has a row per method: not sortable.
    try std.testing.expect((try build(allocator, "{\"sort\": {\"attribute\": \"refine.ls_d_res_low\"}}", &selection)) == .refusal);
    // Unloaded and unknown items are refused.
    try std.testing.expect((try build(allocator, "{\"columns\": [\"exptl.method\"]}", &selection)) == .refusal);
    try std.testing.expect((try build(allocator, "{\"columns\": [\"refine.no_such_item\"]}", &selection)) == .refusal);
    try std.testing.expect((try build(allocator, "{\"columns\": [\"refine\\\"; drop\"]}", &selection)) == .refusal);
}

test "an export writes every row as CSV or TSV" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const selection = defaultSelection();
    const result = try buildFor(allocator,
        \\{"format": "tsv", "columns": ["struct.title", "exptl.method"], "facets": true}
    , &selection, .export_rows);
    const request = result.request;
    try std.testing.expectEqual(ExportFormat.tsv, request.format);
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "limit 50000") != null);
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "'facets'") == null);
    try std.testing.expectEqualStrings("exptl.method", request.columns[2]);
    // A page has no format.
    try std.testing.expect((try build(allocator, "{\"format\": \"csv\"}", &selection)) == .refusal);

    const answer = try std.json.parseFromSliceLeaky(std.json.Value, allocator,
        \\{"entries": [{"pdbid": "1abc", "struct.title": "A, \"quoted\"\ttitle", "exptl.method": ["X", "Y"]}, {"pdbid": "2def", "struct.title": null, "exptl.method": []}]}
    , .{});
    var csv: std.Io.Writer.Allocating = .init(allocator);
    try writeExport(allocator, &csv.writer, answer, request.columns, .csv);
    try std.testing.expectEqualStrings("pdbid,struct.title,exptl.method\r\n1abc,\"A, \"\"quoted\"\"\ttitle\",X; Y\r\n2def,,\r\n", csv.written());
    var tsv: std.Io.Writer.Allocating = .init(allocator);
    try writeExport(allocator, &tsv.writer, answer, request.columns, .tsv);
    try std.testing.expectEqualStrings("pdbid\tstruct.title\texptl.method\n1abc\tA, \"quoted\" title\tX; Y\n2def\t\t\n", tsv.written());
}

test "a search as SQL to read and run" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const selection = defaultSelection();
    const result = try buildFor(arena.allocator(),
        \\{"query": {"type": "group", "logical_operator": "and", "nodes": [
        \\  {"type": "terminal", "attribute": "struct.title", "operator": "contains_phrase", "value": "it's"},
        \\  {"type": "terminal", "attribute": "zmine.resolution", "operator": "less", "value": "2"}]},
        \\ "columns": ["struct.title"], "facets": true, "limit": 10}
    , &selection, .sql_text);
    const sql = result.request.sql;
    try std.testing.expect(std.mem.startsWith(u8, sql, "-- An entry search of zmine as SQL"));
    try std.testing.expect(std.mem.indexOf(u8, sql, "q.v ilike '%it''s%'::text") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "q.v < '2'::text::double precision") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "\n    and b.pdbid in (select q.pdbid") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "as \"struct.title\"\nfrom zmine_block b\nwhere (") != null);
    try std.testing.expect(std.mem.endsWith(u8, sql, "b.pdbid asc\nlimit 10 offset 0;\n"));
    try std.testing.expect(std.mem.indexOf(u8, sql, "$") == null);
}

test "a free-text search ranks by relevance" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const selection = defaultSelection();
    const body =
        \\{"query": {"type": "terminal", "attribute": "struct.title", "operator": "contains_phrase", "value": "it's"},
        \\ "sort": {"attribute": "relevance", "terms": ["it's", "a.b"]}, "limit": 10}
    ;
    const page = (try build(arena.allocator(), body, &selection)).request.sql;
    try std.testing.expect(std.mem.indexOf(u8, page, "select b.pdbid from hits b\n    left join (select t.pdbid, sum(t.score) as score from (select lower('it''s') as pdbid, 100 as score") != null);
    // Words are matched literally: quotes doubled, regex and LIKE characters escaped.
    try std.testing.expect(std.mem.indexOf(u8, page, "~* '\\mit''s' then 8 else 3 end") != null);
    try std.testing.expect(std.mem.indexOf(u8, page, "~* '\\ma\\.b'") != null);
    try std.testing.expect(std.mem.indexOf(u8, page, "ilike '%it''s%' group by q.pdbid") != null);
    try std.testing.expect(std.mem.indexOf(u8, page, ") r on r.pdbid = b.pdbid\n    order by coalesce(r.score, 0) desc, (") != null);
    try std.testing.expect(std.mem.indexOf(u8, page, "desc nulls last, b.pdbid asc\n    offset 0 limit 10") != null);

    const text = (try buildFor(arena.allocator(), body, &selection, .sql_text)).request.sql;
    try std.testing.expect(std.mem.indexOf(u8, text, "\nfrom zmine_block b\n    left join (select t.pdbid") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "order by coalesce(r.score, 0) desc") != null);
}

test "a pivot groups the hits by one or two attributes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const selection = defaultSelection();
    const body =
        \\{"query": {"type": "terminal", "attribute": "zmine.resolution", "operator": "less", "value": "3"},
        \\ "pivot": {"rows": {"attribute": "zmine.initial_release_date"}, "columns": {"attribute": "exptl.method", "top": 4},
        \\            "measure": {"op": "median", "attribute": "zmine.resolution"}}}
    ;
    const json = (try buildFor(allocator, body, &selection, .aggregate)).request;
    try std.testing.expectEqual(@as(usize, 1), json.params.len);
    try std.testing.expect(std.mem.indexOf(u8, json.sql, "v1 as (select distinct z.pdbid, extract(year from z.v)::int::text as k from z1 z)") != null);
    try std.testing.expect(std.mem.indexOf(u8, json.sql, "order by n desc, k limit 4)") != null);
    try std.testing.expect(std.mem.indexOf(u8, json.sql, "percentile_cont(0.5) within group (order by m.v) as value") != null);
    try std.testing.expect(std.mem.endsWith(u8, json.sql, "from cells))::text"));

    const table = (try buildFor(allocator, body, &selection, .sql_text)).request;
    try std.testing.expect(std.mem.startsWith(u8, table.sql, "-- A pivot of an entry search"));
    try std.testing.expect(std.mem.indexOf(u8, table.sql, "'3'::text") != null);
    try std.testing.expect(std.mem.endsWith(u8, table.sql, "order by g1.n desc, g1.label, g2.n desc, g2.label;\n"));

    const number = (try buildFor(allocator, "{\"pivot\": {\"rows\": {\"attribute\": \"zmine.resolution\", \"bins\": 8}}}", &selection, .aggregate)).request.sql;
    try std.testing.expect(std.mem.indexOf(u8, number, "width_bucket(z.v::double precision, r.lo, r.hi, 8), 8))::text") != null);
    try std.testing.expect(std.mem.indexOf(u8, number, "'columns', null") != null);

    const refused = [_]struct { body: []const u8, message: []const u8 }{
        .{ .body = "{\"pivot\": {}}", .message = "a pivot needs rows" },
        .{ .body = "{\"pivot\": {\"rows\": {\"attribute\": \"exptl.method\"}, \"x\": 1}}", .message = "unknown pivot member" },
        .{ .body = "{\"pivot\": {\"rows\": {\"attribute\": \"exptl.method\", \"top\": 51}}}", .message = "top is too large" },
        .{ .body = "{\"pivot\": {\"rows\": {\"attribute\": \"exptl.method\"}, \"measure\": {\"op\": \"mean\", \"attribute\": \"exptl.method\"}}}", .message = "the measure names a numeric attribute" },
        .{ .body = "{\"pivot\": {\"rows\": {\"attribute\": \"exptl.method\"}, \"measure\": {\"op\": \"sum\"}}}", .message = "the measure op must be count, mean, median, min, or max" },
        .{ .body = "{\"pivot\": {\"rows\": {\"attribute\": \"exptl.method\"}}, \"aggregate\": {\"attribute\": \"exptl.method\"}}", .message = "a request is an aggregate or a pivot, not both" },
    };
    for (refused) |case| {
        const result = try buildFor(allocator, case.body, &selection, .aggregate);
        try std.testing.expectEqualStrings(case.message, result.refusal.message);
    }
    // Only an aggregate or its SQL takes a pivot.
    try std.testing.expect((try build(allocator, "{\"pivot\": {\"rows\": {\"attribute\": \"exptl.method\"}}}", &selection)) == .refusal);
}

test "values that a set cannot hold stay a lookup per entry" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    // A count is 0 for an entry with no rows, which a set of rows lacks.
    try std.testing.expectEqual(@as(?[]const u8, null), try sourceSet(allocator, "select count(*) as v from zmine_chain_summary x where x.pdbid = b.pdbid"));
    try std.testing.expectEqualStrings(
        "select x.pdbid, x.name as v from audit_author x where true order by x.pdbx_ordinal",
        (try sourceSet(allocator, "select x.name as v from audit_author x where x.pdbid = b.pdbid order by x.pdbx_ordinal")).?,
    );
    const selection = defaultSelection();
    const result = try build(allocator,
        \\{"query": {"type": "terminal", "attribute": "zmine.chain_count", "operator": "equals", "value": "0"}}
    , &selection);
    try std.testing.expect(std.mem.indexOf(u8, result.request.sql, "exists (select 1 from (select count(*) as v from zmine_chain_summary") != null);
}

test "lists and aggregates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const selection = defaultSelection();
    const listed = try build(allocator,
        \\{"query": {"type": "terminal", "attribute": "pdbid", "operator": "in", "value": ["1CRN", "pdb_00004hhb"]}}
    , &selection);
    try std.testing.expectEqualStrings("1CRN\npdb_00004hhb", listed.request.params[0]);
    try std.testing.expect(std.mem.indexOf(u8, listed.request.sql, "q.v in (select zmine_pdbid(x) from unnest(string_to_array($1::text, E'\\n')) x)") != null);
    try std.testing.expect((try build(allocator, "{\"query\": {\"type\": \"terminal\", \"attribute\": \"pdbid\", \"operator\": \"in\", \"value\": \"1crn\"}}", &selection)) == .refusal);
    try std.testing.expect((try build(allocator, "{\"query\": {\"type\": \"terminal\", \"attribute\": \"zmine.resolution\", \"operator\": \"in\", \"value\": [\"1\"]}}", &selection)) == .refusal);

    const histogram = try buildFor(allocator, "{\"aggregate\": {\"attribute\": \"zmine.resolution\", \"bins\": 10}}", &selection, .aggregate);
    try std.testing.expect(std.mem.indexOf(u8, histogram.request.sql, "width_bucket(v, r.lo, r.hi, 10)") != null);
    const years = try buildFor(allocator, "{\"aggregate\": {\"attribute\": \"zmine.initial_release_date\"}}", &selection, .aggregate);
    try std.testing.expect(std.mem.indexOf(u8, years.request.sql, "'kind', 'year'") != null);
    const values = try buildFor(allocator, "{\"aggregate\": {\"attribute\": \"exptl.method\", \"top\": 5}}", &selection, .aggregate);
    try std.testing.expect(std.mem.indexOf(u8, values.request.sql, "limit 5) x)") != null);
    try std.testing.expect((try buildFor(allocator, "{}", &selection, .aggregate)) == .refusal);
    try std.testing.expect((try build(allocator, "{\"aggregate\": {}}", &selection)) == .refusal);
}

test "bad queries are refused with a reason" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const selection = defaultSelection();
    const cases = [_]struct { body: []const u8, message: []const u8 }{
        .{ .body = "nope", .message = "the request body is not JSON" },
        .{ .body = "[]", .message = "the request body must be an object" },
        .{ .body = "{\"bogus\": 1}", .message = "unknown request member" },
        .{ .body = "{\"query\": {\"type\": \"terminal\", \"attribute\": \"x.y\", \"operator\": \"exists\"}}", .message = "unknown attribute" },
        .{ .body = "{\"query\": {\"type\": \"terminal\", \"attribute\": \"zmine.resolution\", \"operator\": \"contains_phrase\", \"value\": \"1\"}}", .message = "the operator does not apply to this attribute" },
        .{ .body = "{\"query\": {\"type\": \"terminal\", \"attribute\": \"zmine.resolution\", \"operator\": \"less\", \"value\": \"one\"}}", .message = "the value is not a number" },
        .{ .body = "{\"query\": {\"type\": \"terminal\", \"attribute\": \"zmine.resolution\", \"operator\": \"less\", \"value\": \"nan\"}}", .message = "the value is not a number" },
        .{ .body = "{\"query\": {\"type\": \"terminal\", \"attribute\": \"zmine.resolution\", \"operator\": \"less\", \"value\": \"0x10\"}}", .message = "the value is not a number" },
        .{ .body = "{\"query\": {\"type\": \"terminal\", \"attribute\": \"zmine.initial_release_date\", \"operator\": \"less\", \"value\": \"2020-13-01\"}}", .message = "the value is not a date written YYYY-MM-DD" },
        .{ .body = "{\"query\": {\"type\": \"group\", \"logical_operator\": \"xor\", \"nodes\": []}}", .message = "logical_operator must be and or or" },
        .{ .body = "{\"query\": {\"type\": \"group\", \"logical_operator\": \"and\", \"nodes\": []}}", .message = "a group must have at least one node" },
        .{ .body = "{\"limit\": 101}", .message = "limit must be an integer from 0 to 100" },
        .{ .body = "{\"sort\": {\"attribute\": \"exptl.method\"}}", .message = "an attribute with several values per entry cannot be sorted by" },
        .{ .body = "{\"sort\": {\"attribute\": \"relevance\"}}", .message = "a relevance sort needs terms" },
        .{ .body = "{\"sort\": {\"attribute\": \"relevance\", \"terms\": []}}", .message = "a relevance sort takes 1 to 10 terms" },
        .{ .body = "{\"sort\": {\"attribute\": \"relevance\", \"terms\": [\"\"]}}", .message = "a term must be 1 to 100 bytes of text" },
        .{ .body = "{\"query\": {\"type\": \"terminal\", \"attribute\": \"pdbid\", \"operator\": \"exists\", \"value\": \"1abc\"}}", .message = "exists takes no value" },
    };
    for (cases) |case| {
        const result = try build(allocator, case.body, &selection);
        try std.testing.expectEqualStrings(case.message, result.refusal.message);
    }
    const none: Selection = .none;
    const missing = try build(allocator, "{\"query\": {\"type\": \"terminal\", \"attribute\": \"struct.title\", \"operator\": \"exists\"}}", &none);
    try std.testing.expectEqualStrings("the categories this attribute reads are not loaded", missing.refusal.message);
}

test "deep queries are refused" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const selection = defaultSelection();
    var body: std.Io.Writer.Allocating = .init(arena.allocator());
    try body.writer.writeAll("{\"query\": ");
    for (0..10) |_| try body.writer.writeAll("{\"type\": \"group\", \"logical_operator\": \"and\", \"nodes\": [");
    try body.writer.writeAll("{\"type\": \"terminal\", \"attribute\": \"pdbid\", \"operator\": \"exists\"}");
    for (0..10) |_| try body.writer.writeAll("]}");
    try body.writer.writeAll("}");
    const result = try build(arena.allocator(), body.written(), &selection);
    try std.testing.expectEqualStrings("the query is nested too deeply", result.refusal.message);
}
