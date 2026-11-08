//! PDB entry identifiers in their two forms.
//!
//! wwPDB is extending the four-character PDB ID (`1abc`) to `pdb_` and eight
//! characters (`pdb_00001abc`). Every existing ID has an extended form with
//! `0000` in front; IDs issued after the four-character space runs out have
//! only the extended form. The PDB beta archive names its files, data
//! blocks, and `entry_id` items with the extended form, while the current
//! archive uses the four-character one.
//!
//! zmine keys an entry by its four-character ID when it has one and by its
//! extended ID otherwise, so that the same entry gets the same key from
//! either archive, and records the extended ID beside it. Both are lower
//! case. A block name that is neither form is not a PDB ID: its key is the
//! name in lower case and it has no extended ID.

const std = @import("std");

pub const extended_prefix = "pdb_";
/// Length of an extended ID, `pdb_` included.
pub const extended_len = extended_prefix.len + 8;
/// What a four-character ID is prefixed with in its extended form.
const legacy_padding = "0000";

pub const Ids = struct {
    /// The entry key: the four-character ID if there is one, else the
    /// extended ID, else the name in lower case.
    key: []u8,
    /// The extended ID; null when the name is not a PDB ID.
    extended: ?[]u8,

    pub fn deinit(self: *Ids, allocator: std.mem.Allocator) void {
        if (self.extended) |extended| allocator.free(extended);
        allocator.free(self.key);
        self.* = undefined;
    }
};

/// A four-character PDB ID: a digit 1-9 followed by three letters or
/// digits, in either case.
pub fn isLegacy(text: []const u8) bool {
    if (text.len != 4) return false;
    if (text[0] < '1' or text[0] > '9') return false;
    for (text[1..]) |byte| if (!std.ascii.isAlphanumeric(byte)) return false;
    return true;
}

/// An extended PDB ID: `pdb_` followed by eight letters or digits, in
/// either case.
pub fn isExtended(text: []const u8) bool {
    if (text.len != extended_len) return false;
    if (!std.ascii.startsWithIgnoreCase(text, extended_prefix)) return false;
    for (text[extended_prefix.len..]) |byte| if (!std.ascii.isAlphanumeric(byte)) return false;
    return true;
}

/// The four-character ID inside an extended one, when it is `0000` and a
/// four-character ID; borrowed from `extended`.
pub fn legacyOfExtended(extended: []const u8) ?[]const u8 {
    if (!isExtended(extended)) return null;
    const body = extended[extended_prefix.len..];
    if (!std.mem.eql(u8, body[0..legacy_padding.len], legacy_padding)) return null;
    const legacy = body[legacy_padding.len..];
    return if (isLegacy(legacy)) legacy else null;
}

/// The key and extended ID of a data block name, owned by the caller.
pub fn fromName(allocator: std.mem.Allocator, name: []const u8) std.mem.Allocator.Error!Ids {
    if (isLegacy(name)) {
        const key = try std.ascii.allocLowerString(allocator, name);
        errdefer allocator.free(key);
        const extended = try std.mem.concat(allocator, u8, &.{ extended_prefix, legacy_padding, key });
        return .{ .key = key, .extended = extended };
    }
    if (isExtended(name)) {
        const extended = try std.ascii.allocLowerString(allocator, name);
        errdefer allocator.free(extended);
        const key = try allocator.dupe(u8, legacyOfExtended(extended) orelse extended);
        return .{ .key = key, .extended = extended };
    }
    return .{ .key = try std.ascii.allocLowerString(allocator, name), .extended = null };
}

fn expectIds(name: []const u8, key: []const u8, extended: ?[]const u8) !void {
    var ids = try fromName(std.testing.allocator, name);
    defer ids.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings(key, ids.key);
    if (extended) |want| {
        try std.testing.expectEqualStrings(want, ids.extended.?);
    } else {
        try std.testing.expect(ids.extended == null);
    }
}

test "both forms of an existing entry give the same key" {
    try expectIds("1CRN", "1crn", "pdb_00001crn");
    try expectIds("1crn", "1crn", "pdb_00001crn");
    try expectIds("pdb_00001crn", "1crn", "pdb_00001crn");
    try expectIds("PDB_00001CRN", "1crn", "pdb_00001crn");
}

test "an entry without a four-character ID is keyed by its extended ID" {
    try expectIds("pdb_00011abc", "pdb_00011abc", "pdb_00011abc");
    try expectIds("PDB_1000ABCD", "pdb_1000abcd", "pdb_1000abcd");
    // `0000` followed by something that is not a four-character ID.
    try expectIds("pdb_00000abc", "pdb_00000abc", "pdb_00000abc");
}

test "other names are not PDB IDs" {
    try expectIds("ONE", "one", null);
    try expectIds("0abc", "0abc", null);
    try expectIds("1ab", "1ab", null);
    try expectIds("1abcd", "1abcd", null);
    try expectIds("pdb_0001crn", "pdb_0001crn", null);
    try expectIds("pdb-00001crn", "pdb-00001crn", null);
    try expectIds("1a-c", "1a-c", null);
    // Only ASCII letters are folded.
    try expectIds("1AbC_Z9\xc3\x89", "1abc_z9\xc3\x89", null);
}
