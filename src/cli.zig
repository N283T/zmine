//! Provisional command-line parsing and machine-readable inspect output.
//!
//! This surface is deliberately kept internal while the ingestion and schema
//! contracts are still evolving.

const std = @import("std");
const zmine = @import("zmine");
const batch = @import("batch.zig");

pub const Input = union(enum) {
    path: []const u8,
    manifest: []const u8,
};

pub const Request = struct {
    input: Input,
    jobs: usize = 1,
};

pub const Command = union(enum) {
    help,
    version,
    inspect: Request,
    load: Request,
};

pub const ArgumentFailure = struct {
    kind: enum {
        unknown_argument,
        unknown_command,
        missing_path,
        extra_argument,
        missing_option_value,
        duplicate_option,
        invalid_jobs,
        jobs_require_manifest,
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

    if (!std.mem.eql(u8, args[1], "--manifest") and !std.mem.eql(u8, args[1], "--jobs")) {
        if (args.len != 2) return .{ .failure = .{ .kind = .extra_argument, .value = args[2] } };
        const request: Request = .{ .input = .{ .path = args[1] } };
        return .{ .command = switch (command) {
            .inspect => .{ .inspect = request },
            .load => .{ .load = request },
        } };
    }

    var manifest: ?[]const u8 = null;
    var jobs: ?usize = null;
    var index: usize = 1;
    while (index < args.len) {
        const option = args[index];
        if (!std.mem.eql(u8, option, "--manifest") and !std.mem.eql(u8, option, "--jobs")) {
            return .{ .failure = .{ .kind = .unknown_argument, .value = option } };
        }
        if (index + 1 == args.len) {
            return .{ .failure = .{ .kind = .missing_option_value, .value = option } };
        }
        const value = args[index + 1];
        if (std.mem.eql(u8, option, "--manifest")) {
            if (manifest != null) return .{ .failure = .{ .kind = .duplicate_option, .value = option } };
            manifest = value;
        } else {
            if (jobs != null) return .{ .failure = .{ .kind = .duplicate_option, .value = option } };
            const parsed_jobs = std.fmt.parseInt(usize, value, 10) catch {
                return .{ .failure = .{ .kind = .invalid_jobs, .value = value } };
            };
            if (parsed_jobs == 0 or parsed_jobs > batch.max_jobs) {
                return .{ .failure = .{ .kind = .invalid_jobs, .value = value } };
            }
            jobs = parsed_jobs;
        }
        index += 2;
    }
    const manifest_path = manifest orelse {
        return .{ .failure = .{ .kind = .jobs_require_manifest, .value = "--jobs" } };
    };
    const request: Request = .{
        .input = .{ .manifest = manifest_path },
        .jobs = jobs orelse batch.default_jobs,
    };
    return .{ .command = switch (command) {
        .inspect => .{ .inspect = request },
        .load => .{ .load = request },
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

const BatchInspectDocument = struct {
    schema_version: u8 = 1,
    type: []const u8 = "inspect_result",
    ordinal: usize,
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
    const blocks = try makeInspectBlocks(allocator, results);
    defer allocator.free(blocks);

    return std.json.Stringify.valueAlloc(allocator, InspectDocument{
        .source = source,
        .blocks = blocks,
    }, .{});
}

/// Serialize one manifest item as a typed JSON Lines record. The ordinal makes
/// duplicate manifest paths independently observable.
pub fn inspectBatchJson(
    allocator: std.mem.Allocator,
    ordinal: usize,
    source: []const u8,
    results: *const zmine.ingest.Results,
) ![]u8 {
    const blocks = try makeInspectBlocks(allocator, results);
    defer allocator.free(blocks);

    return std.json.Stringify.valueAlloc(allocator, BatchInspectDocument{
        .ordinal = ordinal,
        .source = source,
        .blocks = blocks,
    }, .{});
}

fn makeInspectBlocks(
    allocator: std.mem.Allocator,
    results: *const zmine.ingest.Results,
) ![]InspectBlock {
    const blocks = try allocator.alloc(InspectBlock, results.blocks.len);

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
    return blocks;
}

test "argument parser accepts operational commands" {
    const inspect_args = [_][]const u8{ "inspect", "entry.cif.gz" };
    const inspect = parse(&inspect_args);
    try std.testing.expectEqualStrings("entry.cif.gz", inspect.command.inspect.input.path);
    try std.testing.expectEqual(@as(usize, 1), inspect.command.inspect.jobs);

    const load_args = [_][]const u8{ "load", "entry.cif" };
    const load = parse(&load_args);
    try std.testing.expectEqualStrings("entry.cif", load.command.load.input.path);
}

test "argument parser accepts manifest and bounded jobs in either order" {
    const args = [_][]const u8{ "inspect", "--jobs", "7", "--manifest", "entries.txt" };
    const request = parse(&args).command.inspect;
    try std.testing.expectEqualStrings("entries.txt", request.input.manifest);
    try std.testing.expectEqual(@as(usize, 7), request.jobs);

    const defaults = [_][]const u8{ "load", "--manifest", "entries.txt" };
    try std.testing.expectEqual(batch.default_jobs, parse(&defaults).command.load.jobs);
}

test "argument parser reports missing and extra paths" {
    const missing_args = [_][]const u8{"inspect"};
    try std.testing.expectEqual(.missing_path, parse(&missing_args).failure.kind);

    const extra_args = [_][]const u8{ "load", "one.cif", "two.cif" };
    const extra = parse(&extra_args).failure;
    try std.testing.expectEqual(.extra_argument, extra.kind);
    try std.testing.expectEqualStrings("two.cif", extra.value.?);

    const zero_jobs = [_][]const u8{ "inspect", "--manifest", "entries.txt", "--jobs", "0" };
    try std.testing.expectEqual(.invalid_jobs, parse(&zero_jobs).failure.kind);

    const jobs_only = [_][]const u8{ "inspect", "--jobs", "2" };
    try std.testing.expectEqual(.jobs_require_manifest, parse(&jobs_only).failure.kind);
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
