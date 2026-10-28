//! Executable resolution for the provisional ingestion profile surface.
//!
//! Two profiles exist: one for PDB entries and one for the chemistry
//! reference data. Keeping each complete resolved record in code makes
//! explicit selection auditable without stabilizing this as a public API.
//! The categories loaded as tables are the one part a user chooses; they are
//! added to the record when it is rendered.

const std = @import("std");
const Selection = @import("category/selection.zig").Selection;

pub const default_name = "core-summary-v5";
pub const chem_name = "chem-v1";

/// What the blocks of a schema are, which fixes how they are keyed and
/// whether they are summarized.
pub const Layout = enum {
    /// PDB entries: keyed by `pdbid`, the block name in lower case, and
    /// summarized.
    entry,
    /// Chemistry reference data (CCD, PRDCC, PRD, families, component
    /// models): keyed by `block_id`, the block name as written, and not
    /// summarized.
    chem,

    /// The column every table of the layout carries its block key in.
    pub fn keyColumn(self: Layout) []const u8 {
        return switch (self) {
            .entry => "pdbid",
            .chem => "block_id",
        };
    }

    pub fn summarizes(self: Layout) bool {
        return self == .entry;
    }
};

pub const DerivedField = struct {
    name: []const u8,
    definition_version: u8,
};

pub const Resolved = struct {
    schema_version: u8 = 1,
    type: []const u8 = "resolved_profile",
    name: []const u8,
    profile_version: u8,
    layout: Layout,
    source_items: []const []const u8,
    /// Categories loaded as tables, in catalog order.
    categories: []const []const u8 = &.{},
    derived_fields: []const DerivedField,
    raw_atom_site: bool,
    optional_indexes: []const []const u8,
    enrichments: []const []const u8,
};

const core_source_items = [_][]const u8{
    "_entity.id",
    "_entity.type",
    "_struct_asym.entity_id",
    "_entity_poly.entity_id",
    "_entity_poly.type",
    "_entity_poly_seq.entity_id",
    "_entity_poly_seq.num",
    "_entity_poly_seq.mon_id",
    "_struct_conn.id",
    "_struct_conn.conn_type_id",
    "_struct_conn.ptnr1_label_asym_id",
    "_struct_conn.ptnr2_label_asym_id",
    "_struct_conn.pdbx_ptnr3_label_asym_id",
    "_pdbx_unobs_or_zero_occ_residues.id",
    "_pdbx_unobs_or_zero_occ_residues.occupancy_flag",
    "_pdbx_unobs_or_zero_occ_residues.polymer_flag",
    "_pdbx_unobs_or_zero_occ_atoms.id",
    "_pdbx_unobs_or_zero_occ_atoms.occupancy_flag",
    "_pdbx_unobs_or_zero_occ_atoms.polymer_flag",
    "_pdbx_struct_assembly.id",
    "_pdbx_struct_assembly_gen.assembly_id",
    "_pdbx_struct_oper_list.id",
    "_struct_conf.id",
    "_struct_sheet.id",
    "_struct_sheet_range.sheet_id",
    "_struct_sheet_range.id",
    "_struct_sheet_order.sheet_id",
    "_struct_sheet_order.range_id_1",
    "_struct_sheet_order.range_id_2",
    "_struct_sheet_order.sense",
    "_pdbx_entity_nonpoly.entity_id",
    "_pdbx_entity_nonpoly.comp_id",
    "_pdbx_nonpoly_scheme.asym_id",
    "_pdbx_nonpoly_scheme.entity_id",
    "_pdbx_nonpoly_scheme.mon_id",
    "_pdbx_nonpoly_scheme.ndb_seq_num",
    "_atom_site.id",
    "_atom_site.pdbx_PDB_model_num",
    "_atom_site.label_alt_id",
    "_atom_site.occupancy",
    "_atom_site.B_iso_or_equiv",
    "_atom_site.Cartn_x",
    "_atom_site.Cartn_y",
    "_atom_site.Cartn_z",
    "_atom_site.pdbx_PDB_ins_code",
    "_atom_site.group_PDB",
    "_atom_site.type_symbol",
    "_atom_site.label_asym_id",
    "_atom_site.auth_asym_id",
};

const core_derived_fields = [_]DerivedField{
    .{ .name = "atom_site.row_count", .definition_version = 1 },
    .{ .name = "atom_site.model_count_state", .definition_version = 1 },
    .{ .name = "atom_site.model_count", .definition_version = 1 },
    .{ .name = "atom_site.has_altloc", .definition_version = 1 },
    .{ .name = "atom_site.altloc_id_count", .definition_version = 1 },
    .{ .name = "atom_site.altloc_row_count", .definition_version = 1 },
    .{ .name = "atom_site.occupancy_state", .definition_version = 1 },
    .{ .name = "atom_site.occupancy_value_count", .definition_version = 1 },
    .{ .name = "atom_site.occupancy_minimum", .definition_version = 1 },
    .{ .name = "atom_site.occupancy_maximum", .definition_version = 1 },
    .{ .name = "atom_site.occupancy_out_of_range_row_count", .definition_version = 1 },
    .{ .name = "atom_site.b_iso_or_equiv_state", .definition_version = 1 },
    .{ .name = "atom_site.b_iso_or_equiv_value_count", .definition_version = 1 },
    .{ .name = "atom_site.b_iso_or_equiv_minimum", .definition_version = 1 },
    .{ .name = "atom_site.b_iso_or_equiv_maximum", .definition_version = 1 },
    .{ .name = "atom_site.b_iso_or_equiv_mean", .definition_version = 1 },
    .{ .name = "atom_site.b_iso_or_equiv_negative_row_count", .definition_version = 1 },
    .{ .name = "atom_site.cartn_bounds_state", .definition_version = 1 },
    .{ .name = "atom_site.cartn_point_count", .definition_version = 1 },
    .{ .name = "atom_site.cartn_x_minimum", .definition_version = 1 },
    .{ .name = "atom_site.cartn_x_maximum", .definition_version = 1 },
    .{ .name = "atom_site.cartn_y_minimum", .definition_version = 1 },
    .{ .name = "atom_site.cartn_y_maximum", .definition_version = 1 },
    .{ .name = "atom_site.cartn_z_minimum", .definition_version = 1 },
    .{ .name = "atom_site.cartn_z_maximum", .definition_version = 1 },
    .{ .name = "atom_site.cartn_missing_row_count", .definition_version = 1 },
    .{ .name = "atom_site.pdb_ins_code_state", .definition_version = 1 },
    .{ .name = "atom_site.has_pdb_ins_code", .definition_version = 1 },
    .{ .name = "atom_site.pdb_ins_code_row_count", .definition_version = 1 },
    .{ .name = "atom_site.pdb_ins_code_unreported_row_count", .definition_version = 1 },
    .{ .name = "atom_site.group_pdb_atom_row_count", .definition_version = 1 },
    .{ .name = "atom_site.group_pdb_hetatm_row_count", .definition_version = 1 },
    .{ .name = "atom_site.group_pdb_unknown_row_count", .definition_version = 1 },
    .{ .name = "atom_site.element_hydrogen_row_count", .definition_version = 1 },
    .{ .name = "atom_site.element_deuterium_row_count", .definition_version = 1 },
    .{ .name = "atom_site.element_heavy_atom_row_count", .definition_version = 1 },
    .{ .name = "atom_site.element_unknown_type_symbol_row_count", .definition_version = 1 },
    .{ .name = "atom_site.label_asym_id_count_state", .definition_version = 1 },
    .{ .name = "atom_site.label_asym_id_count", .definition_version = 1 },
    .{ .name = "atom_site.auth_asym_id_count_state", .definition_version = 1 },
    .{ .name = "atom_site.auth_asym_id_count", .definition_version = 1 },
    .{ .name = "metadata.struct_conn", .definition_version = 1 },
    .{ .name = "metadata.reported_label_asym_edges", .definition_version = 1 },
    .{ .name = "metadata.unobserved_residue_declarations", .definition_version = 1 },
    .{ .name = "metadata.unobserved_atom_declarations", .definition_version = 1 },
    .{ .name = "metadata.entity_composition", .definition_version = 1 },
    .{ .name = "metadata.struct_asym_composition", .definition_version = 1 },
    .{ .name = "metadata.entity_poly_composition", .definition_version = 1 },
    .{ .name = "metadata.entity_poly_seq_inventory", .definition_version = 1 },
    .{ .name = "metadata.assembly_inventory", .definition_version = 1 },
    .{ .name = "metadata.secondary_structure_inventory", .definition_version = 2 },
    .{ .name = "metadata.nonpoly_component_inventory", .definition_version = 1 },
};

const no_features = [_][]const u8{};

const core: Resolved = .{
    .name = default_name,
    .profile_version = 5,
    .layout = .entry,
    .source_items = &core_source_items,
    .derived_fields = &core_derived_fields,
    .raw_atom_site = false,
    .optional_indexes = &no_features,
    .enrichments = &no_features,
};

const chem: Resolved = .{
    .name = chem_name,
    .profile_version = 1,
    .layout = .chem,
    .source_items = &no_features,
    .derived_fields = &.{},
    .raw_atom_site = false,
    .optional_indexes = &no_features,
    .enrichments = &no_features,
};

pub const ResolveError = error{UnknownProfile};

pub fn resolve(name: []const u8) ResolveError!Resolved {
    if (std.mem.eql(u8, name, default_name)) return core;
    if (std.mem.eql(u8, name, chem_name)) return chem;
    return error.UnknownProfile;
}

/// The complete resolved record of a named profile with a category
/// selection, as compact JSON.
pub fn canonicalJsonAlloc(
    allocator: std.mem.Allocator,
    name: []const u8,
    selection: *const Selection,
) ![]u8 {
    var resolved = try resolve(name);
    const categories = try selection.namesAlloc(allocator);
    defer allocator.free(categories);
    resolved.categories = categories;
    return jsonAlloc(allocator, resolved);
}

pub fn jsonAlloc(allocator: std.mem.Allocator, resolved: Resolved) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, resolved, .{});
}

const Sha256 = std.crypto.hash.sha2.Sha256;
pub const digest_hex_length = Sha256.digest_length * 2;

/// Lowercase hexadecimal SHA-256 of a resolved profile's canonical JSON, as
/// returned by `canonicalJsonAlloc` and printed by `zmine profile show`
/// without the trailing newline. It identifies the complete resolved record
/// independently of the profile's name.
pub fn digestHex(canonical_json: []const u8) [digest_hex_length]u8 {
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(canonical_json, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

test "default profile resolves to the complete deterministic record" {
    const resolved = try resolve(default_name);
    try std.testing.expectEqualStrings(default_name, resolved.name);
    try std.testing.expectEqual(@as(usize, 49), resolved.source_items.len);
    try std.testing.expectEqual(@as(usize, 52), resolved.derived_fields.len);
    try std.testing.expect(!resolved.raw_atom_site);

    const json = try jsonAlloc(std.testing.allocator, resolved);
    defer std.testing.allocator.free(json);
    const canonical = try canonicalJsonAlloc(std.testing.allocator, default_name, &Selection.none);
    defer std.testing.allocator.free(canonical);
    try std.testing.expectEqualStrings(json, canonical);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"categories\":[],") != null);
}

test "selected categories are part of the resolved record and its digest" {
    var selection = Selection.none;
    try selection.add("struct");
    try selection.add("entity");
    const selected = try canonicalJsonAlloc(std.testing.allocator, default_name, &selection);
    defer std.testing.allocator.free(selected);
    try std.testing.expect(std.mem.indexOf(u8, selected, "\"categories\":[\"entity\",\"struct\"],") != null);

    const unselected = try canonicalJsonAlloc(std.testing.allocator, default_name, &Selection.none);
    defer std.testing.allocator.free(unselected);
    try std.testing.expect(!std.mem.eql(u8, &digestHex(selected), &digestHex(unselected)));
}

test "profile digest is the lowercase hexadecimal SHA-256 of the JSON" {
    try std.testing.expectEqualStrings(
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        &digestHex(""),
    );
    const canonical = try canonicalJsonAlloc(std.testing.allocator, default_name, &Selection.none);
    defer std.testing.allocator.free(canonical);
    const first = digestHex(canonical);
    const second = digestHex(canonical);
    try std.testing.expectEqualStrings(&first, &second);
    try std.testing.expect(!std.mem.eql(u8, &first, &digestHex("")));
}

test "chem profile keys blocks as written and derives nothing" {
    const resolved = try resolve(chem_name);
    try std.testing.expectEqual(Layout.chem, resolved.layout);
    try std.testing.expectEqualStrings("block_id", resolved.layout.keyColumn());
    try std.testing.expect(!resolved.layout.summarizes());
    try std.testing.expectEqual(@as(usize, 0), resolved.source_items.len);
    try std.testing.expectEqual(@as(usize, 0), resolved.derived_fields.len);

    const json = try jsonAlloc(std.testing.allocator, resolved);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"layout\":\"chem\"") != null);
}

test "unknown profile is rejected" {
    try std.testing.expectError(error.UnknownProfile, resolve("not-a-profile"));
}
