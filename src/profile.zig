//! Executable resolution for the provisional ingestion profile surface.
//!
//! Only one profile exists today. Keeping its complete resolved record in code
//! makes explicit selection auditable without selecting a configuration-file
//! syntax or stabilizing this as a public API.

const std = @import("std");

pub const default_name = "core-summary-v2";

pub const DerivedField = struct {
    name: []const u8,
    definition_version: u8,
};

pub const Resolved = struct {
    schema_version: u8 = 1,
    type: []const u8 = "resolved_profile",
    name: []const u8,
    profile_version: u8,
    source_items: []const []const u8,
    derived_fields: []const DerivedField,
    raw_atom_site: bool,
    optional_indexes: []const []const u8,
    enrichments: []const []const u8,
};

const core_source_items = [_][]const u8{
    "_entry.id",
    "_struct.entry_id",
    "_struct.title",
    "_struct.pdbx_descriptor",
    "_entity.id",
    "_entity.type",
    "_entity.pdbx_description",
    "_struct_asym.id",
    "_struct_asym.entity_id",
    "_struct_asym.details",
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
};

const no_features = [_][]const u8{};

const core: Resolved = .{
    .name = default_name,
    .profile_version = 2,
    .source_items = &core_source_items,
    .derived_fields = &core_derived_fields,
    .raw_atom_site = false,
    .optional_indexes = &no_features,
    .enrichments = &no_features,
};

pub const ResolveError = error{UnknownProfile};

pub const core_json =
    "{\"schema_version\":1,\"type\":\"resolved_profile\",\"name\":\"core-summary-v2\",\"profile_version\":2,\"source_items\":[\"_entry.id\",\"_struct.entry_id\",\"_struct.title\",\"_struct.pdbx_descriptor\",\"_entity.id\",\"_entity.type\",\"_entity.pdbx_description\",\"_struct_asym.id\",\"_struct_asym.entity_id\",\"_struct_asym.details\",\"_atom_site.id\",\"_atom_site.pdbx_PDB_model_num\",\"_atom_site.label_alt_id\",\"_atom_site.occupancy\",\"_atom_site.B_iso_or_equiv\",\"_atom_site.Cartn_x\",\"_atom_site.Cartn_y\",\"_atom_site.Cartn_z\",\"_atom_site.pdbx_PDB_ins_code\",\"_atom_site.group_PDB\",\"_atom_site.type_symbol\",\"_atom_site.label_asym_id\",\"_atom_site.auth_asym_id\"],\"derived_fields\":[{\"name\":\"atom_site.row_count\",\"definition_version\":1},{\"name\":\"atom_site.model_count_state\",\"definition_version\":1},{\"name\":\"atom_site.model_count\",\"definition_version\":1},{\"name\":\"atom_site.has_altloc\",\"definition_version\":1},{\"name\":\"atom_site.altloc_id_count\",\"definition_version\":1},{\"name\":\"atom_site.altloc_row_count\",\"definition_version\":1},{\"name\":\"atom_site.occupancy_state\",\"definition_version\":1},{\"name\":\"atom_site.occupancy_value_count\",\"definition_version\":1},{\"name\":\"atom_site.occupancy_minimum\",\"definition_version\":1},{\"name\":\"atom_site.occupancy_maximum\",\"definition_version\":1},{\"name\":\"atom_site.occupancy_out_of_range_row_count\",\"definition_version\":1},{\"name\":\"atom_site.b_iso_or_equiv_state\",\"definition_version\":1},{\"name\":\"atom_site.b_iso_or_equiv_value_count\",\"definition_version\":1},{\"name\":\"atom_site.b_iso_or_equiv_minimum\",\"definition_version\":1},{\"name\":\"atom_site.b_iso_or_equiv_maximum\",\"definition_version\":1},{\"name\":\"atom_site.b_iso_or_equiv_mean\",\"definition_version\":1},{\"name\":\"atom_site.b_iso_or_equiv_negative_row_count\",\"definition_version\":1},{\"name\":\"atom_site.cartn_bounds_state\",\"definition_version\":1},{\"name\":\"atom_site.cartn_point_count\",\"definition_version\":1},{\"name\":\"atom_site.cartn_x_minimum\",\"definition_version\":1},{\"name\":\"atom_site.cartn_x_maximum\",\"definition_version\":1},{\"name\":\"atom_site.cartn_y_minimum\",\"definition_version\":1},{\"name\":\"atom_site.cartn_y_maximum\",\"definition_version\":1},{\"name\":\"atom_site.cartn_z_minimum\",\"definition_version\":1},{\"name\":\"atom_site.cartn_z_maximum\",\"definition_version\":1},{\"name\":\"atom_site.cartn_missing_row_count\",\"definition_version\":1},{\"name\":\"atom_site.pdb_ins_code_state\",\"definition_version\":1},{\"name\":\"atom_site.has_pdb_ins_code\",\"definition_version\":1},{\"name\":\"atom_site.pdb_ins_code_row_count\",\"definition_version\":1},{\"name\":\"atom_site.pdb_ins_code_unreported_row_count\",\"definition_version\":1},{\"name\":\"atom_site.group_pdb_atom_row_count\",\"definition_version\":1},{\"name\":\"atom_site.group_pdb_hetatm_row_count\",\"definition_version\":1},{\"name\":\"atom_site.group_pdb_unknown_row_count\",\"definition_version\":1},{\"name\":\"atom_site.element_hydrogen_row_count\",\"definition_version\":1},{\"name\":\"atom_site.element_deuterium_row_count\",\"definition_version\":1},{\"name\":\"atom_site.element_heavy_atom_row_count\",\"definition_version\":1},{\"name\":\"atom_site.element_unknown_type_symbol_row_count\",\"definition_version\":1},{\"name\":\"atom_site.label_asym_id_count_state\",\"definition_version\":1},{\"name\":\"atom_site.label_asym_id_count\",\"definition_version\":1},{\"name\":\"atom_site.auth_asym_id_count_state\",\"definition_version\":1},{\"name\":\"atom_site.auth_asym_id_count\",\"definition_version\":1}],\"raw_atom_site\":false,\"optional_indexes\":[],\"enrichments\":[]}";

pub fn resolve(name: []const u8) ResolveError!Resolved {
    if (std.mem.eql(u8, name, default_name)) return core;
    return error.UnknownProfile;
}

pub fn canonicalJsonForName(name: []const u8) ResolveError![]const u8 {
    _ = try resolve(name);
    return core_json;
}

pub fn jsonAlloc(allocator: std.mem.Allocator, resolved: Resolved) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, resolved, .{});
}

test "default profile resolves to the complete deterministic record" {
    const resolved = try resolve(default_name);
    try std.testing.expectEqualStrings(default_name, resolved.name);
    try std.testing.expectEqual(@as(usize, 23), resolved.source_items.len);
    try std.testing.expectEqual(@as(usize, 41), resolved.derived_fields.len);
    try std.testing.expect(!resolved.raw_atom_site);

    const json = try jsonAlloc(std.testing.allocator, resolved);
    defer std.testing.allocator.free(json);
    try std.testing.expectEqualStrings(core_json, json);
}

test "unknown profile is rejected" {
    try std.testing.expectError(error.UnknownProfile, resolve("not-a-profile"));
}
