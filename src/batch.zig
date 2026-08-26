//! Provisional manifest-driven batch parsing support for the CLI.
//!
//! A window contains at most `jobs` complete ingest results. The caller must
//! consume and release a window before starting another one, which provides a
//! simple bounded backpressure boundary for the serialized database sink.

const std = @import("std");
const input = @import("input.zig");

pub const default_jobs: usize = 4;
pub const max_jobs: usize = 32;
pub const max_manifest_bytes: usize = 16 * 1024 * 1024;
pub const max_manifest_entries: usize = 100_000;
pub const max_expanded_path_bytes: usize = 64 * 1024 * 1024;

pub const Entry = struct {
    ordinal: usize,
    line: usize,
    path: []u8,
};

pub const Manifest = struct {
    allocator: std.mem.Allocator,
    source: []u8,
    entries: []Entry,

    pub fn deinit(self: *Manifest) void {
        for (self.entries) |entry| self.allocator.free(entry.path);
        self.allocator.free(self.entries);
        self.allocator.free(self.source);
        self.* = undefined;
    }
};

/// Read an explicit one-path-per-line manifest. Relative entry paths are
/// resolved against the manifest's directory, not the process working
/// directory. Duplicate paths remain distinct ordinal entries.
pub fn readManifest(
    allocator: std.mem.Allocator,
    io: std.Io,
    manifest_path: []const u8,
) !Manifest {
    const text = try std.Io.Dir.cwd().readFileAlloc(
        io,
        manifest_path,
        allocator,
        .limited(max_manifest_bytes),
    );
    defer allocator.free(text);
    return parseManifestText(allocator, manifest_path, text);
}

pub fn parseManifestText(
    allocator: std.mem.Allocator,
    manifest_path: []const u8,
    text: []const u8,
) !Manifest {
    const source = try allocator.dupe(u8, manifest_path);
    errdefer allocator.free(source);
    var entries: std.ArrayListUnmanaged(Entry) = .empty;
    errdefer {
        for (entries.items) |entry| allocator.free(entry.path);
        entries.deinit(allocator);
    }

    const base = std.fs.path.dirname(manifest_path) orelse ".";
    var expanded_path_bytes: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var line_number: usize = 0;
    while (lines.next()) |raw_line| {
        line_number += 1;
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.indexOfScalar(u8, line, 0) != null) return error.InvalidManifestPath;
        if (entries.items.len == max_manifest_entries) return error.TooManyManifestEntries;

        const path = if (std.fs.path.isAbsolute(line))
            try allocator.dupe(u8, line)
        else
            try std.fs.path.join(allocator, &.{ base, line });
        errdefer allocator.free(path);
        expanded_path_bytes = std.math.add(usize, expanded_path_bytes, path.len) catch
            return error.ManifestPathsTooLarge;
        if (expanded_path_bytes > max_expanded_path_bytes) return error.ManifestPathsTooLarge;
        try entries.append(allocator, .{
            .ordinal = entries.items.len,
            .line = line_number,
            .path = path,
        });
    }

    if (entries.items.len == 0) return error.EmptyManifest;

    return .{
        .allocator = allocator,
        .source = source,
        .entries = try entries.toOwnedSlice(allocator),
    };
}

pub const Window = struct {
    allocator: std.mem.Allocator,
    results: []input.Result,

    pub fn deinit(self: *Window) void {
        for (self.results) |*item| switch (item.*) {
            .outcome => |*outcome| switch (outcome.*) {
                .results => |*results| results.deinit(),
                .parser_diagnostic, .summary_diagnostic => {},
            },
            .failure => {},
        };
        self.allocator.free(self.results);
        self.* = undefined;
    }
};

const WorkerContext = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    output: *input.Result,
};

fn parseOne(context: *const WorkerContext) void {
    context.output.* = input.ingestPath(context.allocator, context.io, context.path);
}

/// Parse one already-bounded manifest window concurrently. Results always use
/// the same indices as `entries`, regardless of worker completion order.
pub fn parseWindow(
    allocator: std.mem.Allocator,
    io: std.Io,
    entries: []const Entry,
) !Window {
    const results = try allocator.alloc(input.Result, entries.len);
    errdefer allocator.free(results);
    const contexts = try allocator.alloc(WorkerContext, entries.len);
    defer allocator.free(contexts);
    const threads = try allocator.alloc(std.Thread, entries.len);
    defer allocator.free(threads);

    var spawned: usize = 0;
    var synchronous_from: usize = entries.len;
    for (entries, 0..) |entry, index| {
        contexts[index] = .{
            .allocator = allocator,
            .io = io,
            .path = entry.path,
            .output = &results[index],
        };
        threads[spawned] = std.Thread.spawn(.{}, parseOne, .{&contexts[index]}) catch {
            synchronous_from = index;
            break;
        };
        spawned += 1;
    }

    // Thread creation failure degrades deterministically to synchronous work;
    // already-created workers continue filling their disjoint result slots.
    if (synchronous_from != entries.len) {
        for (
            contexts[synchronous_from..],
            entries[synchronous_from..],
            synchronous_from..,
        ) |*context, entry, index| {
            context.* = .{
                .allocator = allocator,
                .io = io,
                .path = entry.path,
                .output = &results[index],
            };
            parseOne(context);
        }
    }
    for (threads[0..spawned]) |thread| thread.join();

    return .{ .allocator = allocator, .results = results };
}

pub const Summary = struct {
    schema_version: u8 = 1,
    type: []const u8 = "batch_summary",
    command: []const u8,
    manifest: []const u8,
    profile: []const u8,
    on_conflict: ?[]const u8,
    jobs: usize,
    total: usize,
    completed: usize,
    manifest_failed: bool,
    cancelled: bool,
    cancel_signal: ?[]const u8,
    succeeded: usize,
    input_failed: usize,
    data_failed: usize,
    database_failed: usize,
    internal_failed: usize,
    blocks_processed: usize,
};

pub const Progress = struct {
    schema_version: u8 = 1,
    type: []const u8 = "progress",
    command: []const u8,
    manifest: []const u8,
    completed: usize,
    total: usize,
    succeeded: usize,
    input_failed: usize,
    data_failed: usize,
    database_failed: usize,
    internal_failed: usize,
    blocks_processed: usize,
};

pub fn summaryJson(allocator: std.mem.Allocator, summary: Summary) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, summary, .{});
}

pub fn progressJson(allocator: std.mem.Allocator, summary: Summary) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, Progress{
        .command = summary.command,
        .manifest = summary.manifest,
        .completed = summary.completed,
        .total = summary.total,
        .succeeded = summary.succeeded,
        .input_failed = summary.input_failed,
        .data_failed = summary.data_failed,
        .database_failed = summary.database_failed,
        .internal_failed = summary.internal_failed,
        .blocks_processed = summary.blocks_processed,
    }, .{});
}

test "manifest parsing resolves relative paths and preserves duplicates" {
    var manifest = try parseManifestText(
        std.testing.allocator,
        "lists/corpus.txt",
        "  # comment\n\n ../a.cif \r\n/absolute/b.cif\n../a.cif\n",
    );
    defer manifest.deinit();

    try std.testing.expectEqual(3, manifest.entries.len);
    try std.testing.expectEqualStrings("lists/../a.cif", manifest.entries[0].path);
    try std.testing.expectEqualStrings("/absolute/b.cif", manifest.entries[1].path);
    try std.testing.expectEqualStrings("lists/../a.cif", manifest.entries[2].path);
    try std.testing.expectEqual(@as(usize, 3), manifest.entries[0].line);
    try std.testing.expectEqual(@as(usize, 0), manifest.entries[0].ordinal);
    try std.testing.expectEqual(@as(usize, 2), manifest.entries[2].ordinal);
}

test "empty manifest is rejected" {
    try std.testing.expectError(
        error.EmptyManifest,
        parseManifestText(std.testing.allocator, "empty.txt", " # comments only\n\n"),
    );
}

test "batch summary JSON is deterministic" {
    const json = try summaryJson(std.testing.allocator, .{
        .command = "inspect",
        .manifest = "corpus.txt",
        .profile = "core-summary-v1",
        .on_conflict = null,
        .jobs = 2,
        .total = 3,
        .completed = 3,
        .manifest_failed = false,
        .cancelled = false,
        .cancel_signal = null,
        .succeeded = 2,
        .input_failed = 1,
        .data_failed = 0,
        .database_failed = 0,
        .internal_failed = 0,
        .blocks_processed = 2,
    });
    defer std.testing.allocator.free(json);
    try std.testing.expectEqualStrings(
        "{\"schema_version\":1,\"type\":\"batch_summary\",\"command\":\"inspect\",\"manifest\":\"corpus.txt\",\"profile\":\"core-summary-v1\",\"on_conflict\":null,\"jobs\":2,\"total\":3,\"completed\":3,\"manifest_failed\":false,\"cancelled\":false,\"cancel_signal\":null,\"succeeded\":2,\"input_failed\":1,\"data_failed\":0,\"database_failed\":0,\"internal_failed\":0,\"blocks_processed\":2}",
        json,
    );
}

test "progress JSON is a deterministic summary snapshot" {
    const json = try progressJson(std.testing.allocator, .{
        .command = "load",
        .manifest = "corpus.txt",
        .profile = "core-summary-v1",
        .on_conflict = "replace",
        .jobs = 4,
        .total = 9,
        .completed = 2,
        .manifest_failed = false,
        .cancelled = false,
        .cancel_signal = null,
        .succeeded = 1,
        .input_failed = 0,
        .data_failed = 0,
        .database_failed = 1,
        .internal_failed = 0,
        .blocks_processed = 1,
    });
    defer std.testing.allocator.free(json);
    try std.testing.expectEqualStrings(
        "{\"schema_version\":1,\"type\":\"progress\",\"command\":\"load\",\"manifest\":\"corpus.txt\",\"completed\":2,\"total\":9,\"succeeded\":1,\"input_failed\":0,\"data_failed\":0,\"database_failed\":1,\"internal_failed\":0,\"blocks_processed\":1}",
        json,
    );
}

test "concurrent parse window retains manifest result order" {
    const entries = [_]Entry{
        .{
            .ordinal = 8,
            .line = 10,
            .path = @constCast("tests/fixtures/synthetic/valid/scalars.cif"),
        },
        .{
            .ordinal = 9,
            .line = 11,
            .path = @constCast("tests/fixtures/synthetic/valid/atom_summary.cif"),
        },
    };
    var window = try parseWindow(std.testing.allocator, std.testing.io, &entries);
    defer window.deinit();

    const first = switch (window.results[0]) {
        .outcome => |outcome| switch (outcome) {
            .results => |results| results.blocks[0].name,
            else => return error.UnexpectedDiagnostic,
        },
        .failure => return error.UnexpectedInputFailure,
    };
    const second = switch (window.results[1]) {
        .outcome => |outcome| switch (outcome) {
            .results => |results| results.blocks[0].name,
            else => return error.UnexpectedDiagnostic,
        },
        .failure => return error.UnexpectedInputFailure,
    };
    try std.testing.expectEqualStrings("scalars", first);
    try std.testing.expectEqualStrings("atom_summary", second);
}
