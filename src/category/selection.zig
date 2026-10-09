//! The set of mmCIF categories whose rows are kept.

const std = @import("std");
const catalog = @import("../catalog.zig");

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
};

test "everything selects each category except the summarized ones" {
    const selection = Selection.everything();
    try std.testing.expectEqual(catalog.categories.len - summarized_only.len, selection.count());
    try std.testing.expect(selection.contains(catalog.findCategoryIndex("entity").?));
    try std.testing.expect(!selection.contains(catalog.findCategoryIndex("atom_site").?));
    try std.testing.expect(selection.contains(catalog.findCategoryIndex("atom_site_anisotrop").?));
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
