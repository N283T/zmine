//! Provisional command-line parsing and machine-readable inspect output.
//!
//! This surface is deliberately kept internal while the ingestion and schema
//! contracts are still evolving.

const std = @import("std");
const zmine = @import("zmine");

pub const Command = union(enum) {
    help,
    version,
    inspect: []const u8,
    load: []const u8,
};

pub const ArgumentFailure = struct {
    kind: enum {
        unknown_argument,
        unknown_command,
        missing_path,
        extra_argument,
    },
    value: ?[]const u8 = null,
};

pub const ParseResult = union(enum) {
    command: Command,
    failure: ArgumentFailure,
};

/// Parse arguments after argv[0]. No allocation or configuration discovery is
/// performed here, making the provisional grammar straightforward to test.
pub fn parse(args: []const []const u8) ParseResult {
    if (args.len == 0) return .{ .command = .help };

    const first = args[0];
    if (std.mem.eql(u8, first, "--help") or std.mem.eql(u8, first, "-h")) {
        if (args.len != 1) return .{ .failure = .{ .kind = .extra_argument, .value = args[1] } };
        return .{ .command = .help };
    }
    if (std.mem.eql(u8, first, "--version") or std.mem.eql(u8, first, "-V")) {
        if (args.len != 1) return .{ .failure = .{ .kind = .extra_argument, .value = args[1] } };
        return .{ .command = .version };
    }
    if (std.mem.startsWith(u8, first, "-")) {
        return .{ .failure = .{ .kind = .unknown_argument, .value = first } };
    }

    const command: enum { inspect, load } = if (std.mem.eql(u8, first, "inspect"))
        .inspect
    else if (std.mem.eql(u8, first, "load"))
        .load
    else
        return .{ .failure = .{ .kind = .unknown_command, .value = first } };

    if (args.len == 1) return .{ .failure = .{ .kind = .missing_path } };
    if (args.len != 2) return .{ .failure = .{ .kind = .extra_argument, .value = args[2] } };
    return .{ .command = switch (command) {
        .inspect => .{ .inspect = args[1] },
        .load => .{ .load = args[1] },
    } };
}

const RecordCounts = struct {
    entry: usize,
    @"struct": usize,
    entity: usize,
    struct_asym: usize,
};

const ModelCount = struct {
    state: []const u8,
    value: ?usize,
};

const AtomSummary = struct {
    row_count: u64,
    model_count: ModelCount,
    has_altloc: bool,
    altloc_id_count: usize,
    altloc_row_count: u64,
};

const InspectBlock = struct {
    name: []const u8,
    record_counts: RecordCounts,
    atom_site_summary: ?AtomSummary,
};

const InspectDocument = struct {
    schema_version: u8 = 1,
    source: []const u8,
    blocks: []const InspectBlock,
};

/// Serialize the current selected-record counts and atom summaries as one
/// compact JSON document. The returned bytes do not include a trailing newline.
pub fn inspectJson(
    allocator: std.mem.Allocator,
    source: []const u8,
    results: *const zmine.ingest.Results,
) ![]u8 {
    const blocks = try allocator.alloc(InspectBlock, results.blocks.len);
    defer allocator.free(blocks);

    for (results.blocks, blocks) |*result, *output| {
        const summary: ?AtomSummary = if (result.atom_summary) |atom| .{
            .row_count = atom.row_count,
            .model_count = switch (atom.model_count) {
                .present => |count| .{ .state = "present", .value = count },
                .unknown => .{ .state = "unknown", .value = null },
            },
            .has_altloc = atom.has_altloc,
            .altloc_id_count = atom.altloc_id_count,
            .altloc_row_count = atom.altloc_row_count,
        } else null;
        output.* = .{
            .name = result.name,
            .record_counts = .{
                .entry = result.entries.len,
                .@"struct" = result.structs.len,
                .entity = result.entities.len,
                .struct_asym = result.struct_asym.len,
            },
            .atom_site_summary = summary,
        };
    }

    return std.json.Stringify.valueAlloc(allocator, InspectDocument{
        .source = source,
        .blocks = blocks,
    }, .{});
}

test "argument parser accepts operational commands" {
    const inspect_args = [_][]const u8{ "inspect", "entry.cif.gz" };
    const inspect = parse(&inspect_args);
    try std.testing.expectEqualStrings("entry.cif.gz", inspect.command.inspect);

    const load_args = [_][]const u8{ "load", "entry.cif" };
    const load = parse(&load_args);
    try std.testing.expectEqualStrings("entry.cif", load.command.load);
}

test "argument parser reports missing and extra paths" {
    const missing_args = [_][]const u8{"inspect"};
    try std.testing.expectEqual(.missing_path, parse(&missing_args).failure.kind);

    const extra_args = [_][]const u8{ "load", "one.cif", "two.cif" };
    const extra = parse(&extra_args).failure;
    try std.testing.expectEqual(.extra_argument, extra.kind);
    try std.testing.expectEqualStrings("two.cif", extra.value.?);
}

test "inspect JSON is compact and deterministic" {
    var reader = std.Io.Reader.fixed(
        "data_demo\n_entry.id DEMO\nloop_\n" ++
            "_atom_site.id\n_atom_site.pdbx_PDB_model_num\n" ++
            "_atom_site.label_alt_id\n1 1 .\n2 2 A\n",
    );
    const outcome = try zmine.ingest.ingestReader(std.testing.allocator, &reader, "demo.cif");
    var results = switch (outcome) {
        .results => |value| value,
        else => return error.UnexpectedDiagnostic,
    };
    defer results.deinit();

    const json = try inspectJson(std.testing.allocator, "demo.cif", &results);
    defer std.testing.allocator.free(json);
    try std.testing.expectEqualStrings(
        "{\"schema_version\":1,\"source\":\"demo.cif\",\"blocks\":[{\"name\":\"demo\",\"record_counts\":{\"entry\":1,\"struct\":0,\"entity\":0,\"struct_asym\":0},\"atom_site_summary\":{\"row_count\":2,\"model_count\":{\"state\":\"present\",\"value\":2},\"has_altloc\":true,\"altloc_id_count\":1,\"altloc_row_count\":1}}]}",
        json,
    );
}
