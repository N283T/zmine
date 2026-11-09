//! The set of mmCIF categories whose rows are kept.

const std = @import("std");
const catalog = @import("../catalog.zig");
const default_set = @import("default_set.zig");

/// Categories that are never kept as rows. `atom_site` is read as a stream
/// and summarized, because an entry's atom rows do not fit a bounded buffer.
pub const summarized_only = [_][]const u8{"atom_site"};

pub const Selection = struct {
    included: Set = Set.initEmpty(),

    pub const Set = std.StaticBitSet(catalog.categories.len);
    pub const Error = error{ UnknownCategory, SummarizedOnly };

    pub const none: Selection = .{};

    /// Every category of the catalog that can be kept as rows.
    pub fn everything() Selection {
        var selection: Selection = .{ .included = Set.initFull() };
        for (summarized_only) |name| {
            selection.included.unset(catalog.findCategoryIndex(name).?);
        }
        return selection;
    }

    /// Adds a category by name, compared ASCII case-insensitively.
    pub fn add(self: *Selection, name: []const u8) Error!void {
        const index = catalog.findCategoryIndex(name) orelse return error.UnknownCategory;
        for (summarized_only) |excluded| {
            if (std.mem.eql(u8, catalog.categories[index].name, excluded)) return error.SummarizedOnly;
        }
        self.included.set(index);
    }

    /// Removes a category by name. Removing one that is not selected is not
    /// an error.
    pub fn remove(self: *Selection, name: []const u8) Error!void {
        const index = catalog.findCategoryIndex(name) orelse return error.UnknownCategory;
        self.included.unset(index);
    }

    /// Whether the category at this index of `catalog.categories` is selected.
    pub fn contains(self: *const Selection, index: usize) bool {
        return self.included.isSet(index);
    }

    pub fn count(self: *const Selection) usize {
        return self.included.count();
    }

    pub fn eql(self: *const Selection, other: *const Selection) bool {
        return self.included.eql(other.included);
    }

    /// Names of the selected categories in catalog order. The names are
    /// borrowed from the catalog; the caller frees the slice.
    pub fn namesAlloc(self: *const Selection, allocator: std.mem.Allocator) ![]const []const u8 {
        const names = try allocator.alloc([]const u8, self.count());
        var iterator = self.included.iterator(.{});
        var index: usize = 0;
        while (iterator.next()) |category| : (index += 1) names[index] = catalog.categories[category].name;
        return names;
    }

    /// The selected names in catalog order, separated by commas. Two
    /// selections are equal exactly when these texts are.
    pub fn textAlloc(self: *const Selection, allocator: std.mem.Allocator) ![]u8 {
        const names = try self.namesAlloc(allocator);
        defer allocator.free(names);
        return std.mem.join(allocator, ",", names);
    }

    pub const ParseFailure = struct {
        /// One-based line of the directive.
        line: usize,
        reason: enum { missing_sign, missing_name, unknown_category, summarized_only },
        /// The directive as written, borrowed from the parsed text.
        text: []const u8,
    };

    pub const ParseResult = union(enum) {
        selection: Selection,
        failure: ParseFailure,
    };

    /// Reads a selection file. Each line is one directive, applied in order
    /// to the default set: `+NAME` adds a category, `-NAME` removes one,
    /// and `+*` and `-*` add and remove every category. Surrounding spaces
    /// and tabs are ignored, as are empty lines and lines starting with `#`.
    pub fn parse(text: []const u8) ParseResult {
        var selection = default;
        var lines = std.mem.splitScalar(u8, text, '\n');
        var line_number: usize = 0;
        while (lines.next()) |raw_line| {
            line_number += 1;
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            if (line[0] != '+' and line[0] != '-') {
                return .{ .failure = .{ .line = line_number, .reason = .missing_sign, .text = line } };
            }
            const adding = line[0] == '+';
            const name = std.mem.trim(u8, line[1..], " \t");
            if (name.len == 0) {
                return .{ .failure = .{ .line = line_number, .reason = .missing_name, .text = line } };
            }
            if (std.mem.eql(u8, name, "*")) {
                selection = if (adding) everything() else none;
                continue;
            }
            (if (adding) selection.add(name) else selection.remove(name)) catch |err| {
                return .{ .failure = .{
                    .line = line_number,
                    .reason = switch (err) {
                        error.UnknownCategory => .unknown_category,
                        error.SummarizedOnly => .summarized_only,
                    },
                    .text = line,
                } };
            };
        }
        return .{ .selection = selection };
    }

    /// Categories selected when no selection file is given, and the set a
    /// selection file starts from: the categories that occur in the PDB
    /// archive, without the per-atom and per-residue listings and the
    /// per-entry copies of chemical components. The list is generated from
    /// a survey; see `default_set.zig`.
    ///
    /// It also has the validation-report categories whose rows are per
    /// entry, model, or entity (`validation_default`); the report's
    /// per-residue, per-outlier, per-shift, and graph-point listings are
    /// loaded on request, as the archive's per-residue listings are.
    pub const default: Selection = blk: {
        @setEvalBranchQuota(1_000_000);
        var selection: Selection = none;
        for (default_set.names) |name| selection.add(name) catch unreachable;
        for (validation_default) |name| selection.add(name) catch unreachable;
        break :blk selection;
    };

    /// Whether any validation-report category is selected.
    pub fn hasValidation(self: *const Selection) bool {
        for (catalog.categories, 0..) |category, index| {
            if (self.contains(index) and catalog.isValidationCategory(category.name)) return true;
        }
        return false;
    }

    /// This selection without the categories that are not validation-report
    /// categories.
    pub fn validationOnly(self: *const Selection) Selection {
        var result = self.*;
        for (catalog.categories, 0..) |category, index| {
            if (!catalog.isValidationCategory(category.name)) result.included.unset(index);
        }
        return result;
    }
};

/// The validation-report categories of the default set, in name order.
/// Handwritten: the validation reports were not part of the survey that
/// `default_set.zig` was generated from.
pub const validation_default = [_][]const u8{
    "pdbx_vrpt_asym",
    "pdbx_vrpt_database",
    "pdbx_vrpt_dihedralangle_violation_ensemble_summary",
    "pdbx_vrpt_dihedralangle_violation_model_summary",
    "pdbx_vrpt_dihedralangle_violations_summary",
    "pdbx_vrpt_distance_violation_model_summary",
    "pdbx_vrpt_distance_violation_summary",
    "pdbx_vrpt_distance_violations_ensemble_summary",
    "pdbx_vrpt_em_details",
    "pdbx_vrpt_entity",
    "pdbx_vrpt_exptl",
    "pdbx_vrpt_model_list",
    "pdbx_vrpt_percentile_conditions",
    "pdbx_vrpt_percentile_entity_view",
    "pdbx_vrpt_percentile_list",
    "pdbx_vrpt_percentile_type",
    "pdbx_vrpt_restraint_summary",
    "pdbx_vrpt_software",
    "pdbx_vrpt_summary",
    "pdbx_vrpt_summary_diffraction",
    "pdbx_vrpt_summary_em",
    "pdbx_vrpt_summary_entity_fit_to_map",
    "pdbx_vrpt_summary_entity_geometry",
    "pdbx_vrpt_summary_geometry",
    "pdbx_vrpt_summary_nmr",
};

test "the validation part of the default set" {
    for (validation_default, 0..) |name, position| {
        try std.testing.expect(catalog.isValidationCategory(name));
        try std.testing.expect(Selection.default.contains(catalog.findCategoryIndex(name).?));
        if (position != 0) {
            try std.testing.expectEqual(std.math.Order.lt, std.mem.order(u8, validation_default[position - 1], name));
        }
    }
    try std.testing.expect(!Selection.default.contains(catalog.findCategoryIndex("pdbx_vrpt_model_instance").?));
    try std.testing.expect(Selection.default.hasValidation());
    try std.testing.expect(!Selection.none.hasValidation());
    const only = Selection.default.validationOnly();
    try std.testing.expectEqual(validation_default.len, only.count());
    try std.testing.expect(!only.contains(catalog.findCategoryIndex("entity").?));
}

test "everything selects each category except the summarized ones" {
    const selection = Selection.everything();
    try std.testing.expectEqual(catalog.categories.len - summarized_only.len, selection.count());
    try std.testing.expect(selection.contains(catalog.findCategoryIndex("entity").?));
    try std.testing.expect(!selection.contains(catalog.findCategoryIndex("atom_site").?));
    try std.testing.expect(selection.contains(catalog.findCategoryIndex("atom_site_anisotrop").?));
}

test "the default set is the surveyed categories without the excluded ones" {
    try std.testing.expectEqual(default_set.names.len + validation_default.len, Selection.default.count());
    try std.testing.expectEqual(default_set.occurring_count, default_set.names.len + default_set.excluded.len);
    try std.testing.expectEqualStrings(catalog.dictionary_version, default_set.dictionary_version);
    for (default_set.excluded) |name| {
        const index = catalog.findCategoryIndex(name).?;
        try std.testing.expectEqualStrings(name, catalog.categories[index].name);
        try std.testing.expect(!Selection.default.contains(index));
    }
    for (default_set.names, 0..) |name, position| {
        try std.testing.expectEqualStrings(name, catalog.categories[catalog.findCategoryIndex(name).?].name);
        if (position != 0) {
            try std.testing.expectEqual(std.math.Order.lt, std.mem.order(u8, default_set.names[position - 1], name));
        }
    }
    for ([_][]const u8{ "entry", "struct", "entity", "entity_poly", "struct_asym", "struct_conn", "cell" }) |name| {
        try std.testing.expect(Selection.default.contains(catalog.findCategoryIndex(name).?));
    }
    try std.testing.expect(!Selection.default.contains(catalog.findCategoryIndex("atom_site").?));
}

test "selection text lists names in catalog order" {
    var selection = Selection.none;
    const empty = try selection.textAlloc(std.testing.allocator);
    defer std.testing.allocator.free(empty);
    try std.testing.expectEqualStrings("", empty);

    try selection.add("struct");
    try selection.add("entity");
    try selection.add("cell");
    const text = try selection.textAlloc(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("cell,entity,struct", text);

    var other = Selection.none;
    try other.add("cell");
    try std.testing.expect(!selection.eql(&other));
    try other.add("ENTITY");
    try other.add("Struct");
    try std.testing.expect(selection.eql(&other));
}

test "a selection file applies signed directives in order" {
    const parsed = Selection.parse(
        \\# comment
        \\-*
        \\
        \\  +Entity
        \\+ entity_poly
        \\-entity
        \\-cell
        \\
    ).selection;
    try std.testing.expectEqual(@as(usize, 1), parsed.count());
    try std.testing.expect(parsed.contains(catalog.findCategoryIndex("entity_poly").?));

    // Directives start from the default set.
    const extended = Selection.parse("+pdbx_poly_seq_scheme\n-struct_conn\n").selection;
    try std.testing.expectEqual(Selection.default.count(), extended.count());
    try std.testing.expect(extended.contains(catalog.findCategoryIndex("pdbx_poly_seq_scheme").?));
    try std.testing.expect(!extended.contains(catalog.findCategoryIndex("struct_conn").?));

    const all_but_one = Selection.parse("+*\r\n-atom_site_anisotrop\r\n").selection;
    try std.testing.expectEqual(Selection.everything().count() - 1, all_but_one.count());
    // Removing the summarized category is allowed and changes nothing.
    try std.testing.expect(Selection.parse("+*\n-atom_site\n").selection.eql(&Selection.everything()));
    try std.testing.expect(Selection.parse("+entity\n-*\n").selection.eql(&Selection.none));
    try std.testing.expect(Selection.parse("").selection.eql(&Selection.default));
}

test "a selection file reports the first bad directive" {
    const cases = [_]struct { text: []const u8, line: usize, reason: []const u8, directive: []const u8 }{
        .{ .text = "+entity\nentity_poly\n", .line = 2, .reason = "missing_sign", .directive = "entity_poly" },
        .{ .text = "\n\n+ \n", .line = 3, .reason = "missing_name", .directive = "+" },
        .{ .text = "-no_such\n", .line = 1, .reason = "unknown_category", .directive = "-no_such" },
        .{ .text = "# x\n+atom_site\n", .line = 2, .reason = "summarized_only", .directive = "+atom_site" },
        .{ .text = "+entity extra\n", .line = 1, .reason = "unknown_category", .directive = "+entity extra" },
    };
    for (cases) |case| {
        const failure = Selection.parse(case.text).failure;
        try std.testing.expectEqual(case.line, failure.line);
        try std.testing.expectEqualStrings(case.reason, @tagName(failure.reason));
        try std.testing.expectEqualStrings(case.directive, failure.text);
    }
}

test "categories are added and removed by case-insensitive name" {
    var selection = Selection.none;
    try std.testing.expectEqual(@as(usize, 0), selection.count());
    try selection.add("Entity_Poly");
    try selection.add("entity_poly");
    try std.testing.expectEqual(@as(usize, 1), selection.count());
    try std.testing.expect(selection.contains(catalog.findCategoryIndex("entity_poly").?));

    try std.testing.expectError(error.UnknownCategory, selection.add("no_such_category"));
    try std.testing.expectError(error.SummarizedOnly, selection.add("ATOM_SITE"));
    try std.testing.expectError(error.UnknownCategory, selection.remove("no_such_category"));

    try selection.remove("entity");
    try selection.remove("ENTITY_POLY");
    try std.testing.expectEqual(@as(usize, 0), selection.count());
}
