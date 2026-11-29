//! Structure drawings for `zmine serve`, made with zchem in the server, so
//! that they need no database extension.

const std = @import("std");
const zchem = @import("zchem");

pub const max_smiles_bytes = 4000;
/// Matches drawn at most, as the extension's `mol_to_svg` limits them.
const max_matches = 64;

pub const Highlight = struct {
    pattern: []const u8,
    kind: enum { smiles, smarts },
};

pub const Failure = struct {
    message: []const u8,
};

pub const Drawing = union(enum) {
    svg: []const u8,
    failure: Failure,
};

/// Draw a SMILES, marking the atoms `highlight` matches. Everything is
/// allocated from `arena`. Molecules are read leniently, as the chem load
/// writes them, so that a stored SMILES with an over-valent atom still
/// draws.
pub fn draw(arena: std.mem.Allocator, smiles: []const u8, highlight: ?Highlight) !Drawing {
    if (smiles.len > max_smiles_bytes) return .{ .failure = .{ .message = "the SMILES is too long to draw" } };
    var mol = zchem.parseSmiles(arena, smiles, .{ .lenient = true }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .failure = .{ .message = "the SMILES cannot be read" } },
    };
    var options: zchem.svg.Options = .{ .background = "#ffffff" };
    if (highlight) |given| {
        // A pattern that cannot be read draws the molecule without marks.
        const maybe_query: ?zchem.Query = switch (given.kind) {
            .smarts => zchem.parseSmarts(arena, given.pattern, .{}) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => null,
            },
            .smiles => blk: {
                var pattern = zchem.parseSmiles(arena, given.pattern, .{}) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => break :blk null,
                };
                break :blk try zchem.queryFromMol(arena, &pattern);
            },
        };
        if (maybe_query) |query| {
            const matches = try zchem.getSubstructMatches(arena, &mol, &query, .{ .max_matches = max_matches });
            options.highlight_atoms = matches.atoms;
        }
    }
    return .{ .svg = try zchem.svg.write(arena, &mol, options) };
}

test "a SMILES is drawn, with a highlighted pattern" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const plain = (try draw(arena.allocator(), "c1ccccc1O", null)).svg;
    try std.testing.expect(std.mem.startsWith(u8, plain, "<svg "));
    const marked = (try draw(arena.allocator(), "c1ccccc1O", .{ .pattern = "[OH]", .kind = .smarts })).svg;
    try std.testing.expect(!std.mem.eql(u8, plain, marked));
    const unreadable_pattern = (try draw(arena.allocator(), "c1ccccc1O", .{ .pattern = "[[", .kind = .smarts })).svg;
    try std.testing.expectEqualStrings(plain, unreadable_pattern);
    try std.testing.expectEqualStrings("the SMILES cannot be read", (try draw(arena.allocator(), "C1CC", null)).failure.message);
}
