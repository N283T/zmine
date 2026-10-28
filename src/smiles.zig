//! The canonical SMILES records written by `tools/chem/ccd_smiles.py`.
//!
//! A file is JSON Lines: one `chem_smiles_header` record, kept as written for
//! provenance, then one `chem_smiles` record per component block. See
//! `docs/CHEM_DOMAIN.md`.

const std = @import("std");

pub const schema_version = 1;

pub const Record = struct {
    block_id: []const u8,
    comp_id: ?[]const u8,
    canonical_smiles: ?[]const u8,
    sanitized: bool,
    @"error": ?[]const u8,
};

pub const File = struct {
    arena: std.heap.ArenaAllocator,
    /// The header line as written.
    header_json: []const u8,
    records: []const Record,

    pub fn deinit(self: *File) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub const Failure = struct {
    /// One-based line of the input.
    line: usize,
    reason: enum {
        missing_header,
        invalid_header,
        unsupported_version,
        invalid_record,
        duplicate_block,
    },
};

pub const Parsed = union(enum) {
    file: File,
    failure: Failure,
};

const Header = struct {
    type: []const u8,
    schema_version: u32,
};

const Line = struct {
    type: []const u8,
    block_id: []const u8,
    comp_id: ?[]const u8,
    canonical_smiles: ?[]const u8,
    sanitized: bool,
    @"error": ?[]const u8,
};

/// Parse a whole file. The result's strings live in its arena, independent
/// of `text`.
pub fn parse(gpa: std.mem.Allocator, text: []const u8) error{OutOfMemory}!Parsed {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const allocator = arena.allocator();
    const options: std.json.ParseOptions = .{ .ignore_unknown_fields = true, .allocate = .alloc_always };

    var lines = std.mem.splitScalar(u8, text, '\n');
    const header_line = lines.next() orelse "";
    if (header_line.len == 0) return failure(&arena, 1, .missing_header);
    const header = std.json.parseFromSliceLeaky(Header, allocator, header_line, options) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return failure(&arena, 1, .invalid_header),
    };
    if (!std.mem.eql(u8, header.type, "chem_smiles_header")) return failure(&arena, 1, .invalid_header);
    if (header.schema_version != schema_version) return failure(&arena, 1, .unsupported_version);

    var records: std.ArrayListUnmanaged(Record) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var number: usize = 1;
    while (lines.next()) |line| {
        number += 1;
        if (line.len == 0) continue;
        const parsed = std.json.parseFromSliceLeaky(Line, allocator, line, options) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return failure(&arena, number, .invalid_record),
        };
        if (!std.mem.eql(u8, parsed.type, "chem_smiles")) return failure(&arena, number, .invalid_record);
        const entry = try seen.getOrPut(allocator, parsed.block_id);
        if (entry.found_existing) return failure(&arena, number, .duplicate_block);
        try records.append(allocator, .{
            .block_id = parsed.block_id,
            .comp_id = parsed.comp_id,
            .canonical_smiles = parsed.canonical_smiles,
            .sanitized = parsed.sanitized,
            .@"error" = parsed.@"error",
        });
    }
    return .{ .file = .{
        .arena = arena,
        .header_json = try allocator.dupe(u8, header_line),
        .records = records.items,
    } };
}

fn failure(arena: *std.heap.ArenaAllocator, line: usize, reason: @FieldType(Failure, "reason")) Parsed {
    arena.deinit();
    return .{ .failure = .{ .line = line, .reason = reason } };
}

test "a header and records parse into owned records" {
    const text =
        \\{"type":"chem_smiles_header","schema_version":1,"tool":"t","rdkit_version":"r"}
        \\{"type":"chem_smiles","block_id":"ALA","comp_id":"ALA","canonical_smiles":"CC(N)C(=O)O","sanitized":true,"error":null}
        \\{"type":"chem_smiles","block_id":"PRDCC_000001","comp_id":"PRD_000001","canonical_smiles":null,"sanitized":false,"error":"no molecule"}
        \\
    ;
    const parsed = try parse(std.testing.allocator, text);
    var file = parsed.file;
    defer file.deinit();
    try std.testing.expectEqual(@as(usize, 2), file.records.len);
    try std.testing.expectEqualStrings("CC(N)C(=O)O", file.records[0].canonical_smiles.?);
    try std.testing.expectEqualStrings("PRD_000001", file.records[1].comp_id.?);
    try std.testing.expectEqual(null, file.records[1].canonical_smiles);
    try std.testing.expect(!file.records[1].sanitized);
    try std.testing.expect(std.mem.startsWith(u8, file.header_json, "{\"type\":\"chem_smiles_header\""));
}

test "malformed files are reported by line" {
    const cases = [_]struct { text: []const u8, line: usize, reason: @FieldType(Failure, "reason") }{
        .{ .text = "", .line = 1, .reason = .missing_header },
        .{ .text = "{\"type\":\"other\",\"schema_version\":1}\n", .line = 1, .reason = .invalid_header },
        .{ .text = "{\"type\":\"chem_smiles_header\",\"schema_version\":2}\n", .line = 1, .reason = .unsupported_version },
        .{
            .text = "{\"type\":\"chem_smiles_header\",\"schema_version\":1}\n{\"type\":\"chem_smiles\"}\n",
            .line = 2,
            .reason = .invalid_record,
        },
        .{
            .text = "{\"type\":\"chem_smiles_header\",\"schema_version\":1}\n" ++
                "{\"type\":\"chem_smiles\",\"block_id\":\"A\",\"comp_id\":\"A\",\"canonical_smiles\":\"C\",\"sanitized\":true,\"error\":null}\n" ++
                "{\"type\":\"chem_smiles\",\"block_id\":\"A\",\"comp_id\":\"A\",\"canonical_smiles\":\"C\",\"sanitized\":true,\"error\":null}\n",
            .line = 3,
            .reason = .duplicate_block,
        },
    };
    for (cases) |case| {
        const parsed = try parse(std.testing.allocator, case.text);
        try std.testing.expectEqual(case.line, parsed.failure.line);
        try std.testing.expectEqual(case.reason, parsed.failure.reason);
    }
}
