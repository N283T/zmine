//! Plain/gzip file adapter shared by the provisional CLI commands.

const std = @import("std");
const zmine = @import("zmine");

pub const Failure = struct {
    /// `plus` is any failure of the entry's plus file: reading it, a
    /// malformed document, or a category the entry already has.
    stage: enum { open, read, decompress, memory, plus },
    reason: anyerror,
};

pub const Options = struct {
    ingest: zmine.ingest.Options = .{},
    /// Directory of mmJSON plus files, `KEY-plus.json.gz`, whose selected
    /// categories are added to the block of the same key. A block without
    /// such a file is left as it is.
    plus_directory: ?[]const u8 = null,
};

/// Largest plus file read, decompressed.
const max_plus_bytes = 256 * 1024 * 1024;

pub const Result = union(enum) {
    outcome: zmine.ingest.Outcome,
    failure: Failure,
};

/// Gzip is selected when the path ends in `.gz` (case-insensitive) or the
/// stream begins with the gzip magic bytes. A successful gzip parse consumes
/// the logical end of stream so framing/truncation failures are not ignored.
pub fn ingestPath(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    options: Options,
) Result {
    var result = ingestEntry(allocator, io, path, options.ingest);
    const directory = options.plus_directory orelse return result;
    const selection = options.ingest.categories orelse return result;
    switch (result) {
        .outcome => |*outcome| switch (outcome.*) {
            .results => |*results| {
                for (results.blocks) |*block| {
                    addPlus(allocator, io, directory, selection, block) catch |err| {
                        results.deinit();
                        return .{ .failure = .{
                            .stage = if (err == error.OutOfMemory) .memory else .plus,
                            .reason = err,
                        } };
                    };
                }
            },
            else => {},
        },
        .failure => {},
    }
    return result;
}

/// Merge the plus file of one block, if it has one.
fn addPlus(
    allocator: std.mem.Allocator,
    io: std.Io,
    directory: []const u8,
    selection: *const zmine.category.Selection,
    block: *zmine.ingest.BlockResult,
) !void {
    const path = try std.fmt.allocPrint(allocator, "{s}/{s}-plus.json.gz", .{ directory, block.key });
    defer allocator.free(path);
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer file.close(io);
    var buffer: [64 * 1024]u8 = undefined;
    var file_reader = file.reader(io, &buffer);
    var gzip: zmine.compression.GzipReader = undefined;
    gzip.init(&file_reader.interface);
    const text = gzip.reader().allocRemaining(allocator, .limited(max_plus_bytes)) catch |err| switch (err) {
        error.ReadFailed => return gzip.failure() orelse err,
        else => return err,
    };
    defer allocator.free(text);
    gzip.finish() catch |err| return gzip.failure() orelse err;

    var rows = switch (try zmine.mmjson.collect(allocator, text, block.key, selection)) {
        .rows => |rows| rows,
        .failure => |failure| return switch (failure) {
            .invalid_json => error.PlusInvalidJson,
            .not_one_block => error.PlusNotOneBlock,
            .block_mismatch => error.PlusBlockMismatch,
            .invalid_category => error.PlusInvalidCategory,
            .invalid_value => error.PlusInvalidValue,
        },
    };
    errdefer rows.deinit();
    block.categories.merge(&rows) catch |err| return switch (err) {
        error.CategoryOverlap => error.PlusCategoryOverlap,
        else => err,
    };
}

fn ingestEntry(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    options: zmine.ingest.Options,
) Result {
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| {
        return .{ .failure = .{ .stage = .open, .reason = err } };
    };
    defer file.close(io);
    const stat = file.stat(io) catch |err| {
        return .{ .failure = .{ .stage = .open, .reason = err } };
    };
    const absolute = absolutePath(allocator, io, path) catch |err| {
        return .{ .failure = .{ .stage = if (err == error.OutOfMemory) .memory else .open, .reason = err } };
    };
    var result = ingestOpened(allocator, io, file, path, options);
    switch (result) {
        .outcome => |*outcome| switch (outcome.*) {
            .results => |*results| {
                results.file = .{ .path = absolute, .size = stat.size, .modified_ns = stat.mtime.nanoseconds };
                return result;
            },
            else => {},
        },
        .failure => {},
    }
    allocator.free(absolute);
    return result;
}

/// `path` made absolute against the working directory and lexically
/// normalized, without resolving symbolic links, so that a path found by
/// walking a directory tree and the same path given on the command line
/// agree.
pub fn absolutePath(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) return std.fs.path.resolve(allocator, &.{path});
    const cwd = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", allocator);
    defer allocator.free(cwd);
    return std.fs.path.resolve(allocator, &.{ cwd, path });
}

fn ingestOpened(
    allocator: std.mem.Allocator,
    io: std.Io,
    file: std.Io.File,
    path: []const u8,
    options: zmine.ingest.Options,
) Result {
    var buffer: [64 * 1024]u8 = undefined;
    var file_reader = file.reader(io, &buffer);
    const suffix_gzip = std.ascii.endsWithIgnoreCase(path, ".gz");
    const magic_gzip = if (suffix_gzip) false else detectGzipMagic(&file_reader.interface) catch |err| {
        return .{ .failure = .{ .stage = .read, .reason = err } };
    };

    if (suffix_gzip or magic_gzip) {
        var gzip: zmine.compression.GzipReader = undefined;
        gzip.init(&file_reader.interface);
        const outcome = zmine.ingest.ingestReaderWithOptions(allocator, gzip.reader(), path, options) catch |err| {
            return ingestError(err, gzip.failure());
        };
        switch (outcome) {
            .results => |results_value| {
                var results = results_value;
                gzip.finish() catch |err| {
                    results.deinit();
                    return .{ .failure = .{
                        .stage = .decompress,
                        .reason = gzip.failure() orelse err,
                    } };
                };
                return .{ .outcome = .{ .results = results } };
            },
            else => return .{ .outcome = outcome },
        }
    }

    const outcome = zmine.ingest.ingestReaderWithOptions(allocator, &file_reader.interface, path, options) catch |err| {
        return ingestError(err, null);
    };
    return .{ .outcome = outcome };
}

fn detectGzipMagic(reader: *std.Io.Reader) !bool {
    const bytes = reader.peek(2) catch |err| switch (err) {
        error.EndOfStream => return false,
        error.ReadFailed => return error.ReadFailed,
    };
    return bytes[0] == 0x1f and bytes[1] == 0x8b;
}

fn ingestError(err: zmine.ingest.Error, gzip_reason: ?anyerror) Result {
    return switch (err) {
        error.OutOfMemory => .{ .failure = .{ .stage = .memory, .reason = err } },
        error.ReadFailed => if (gzip_reason) |reason|
            .{ .failure = .{ .stage = .decompress, .reason = reason } }
        else
            .{ .failure = .{ .stage = .read, .reason = err } },
    };
}

test "gzip detection preserves bytes" {
    var reader = std.Io.Reader.fixed(&.{ 0x1f, 0x8b, 0x08 });
    try std.testing.expect(try detectGzipMagic(&reader));
    try std.testing.expectEqual(@as(u8, 0x1f), try reader.takeByte());
}

test "short input is not gzip" {
    var reader = std.Io.Reader.fixed("x");
    try std.testing.expect(!try detectGzipMagic(&reader));
    try std.testing.expectEqual(@as(u8, 'x'), try reader.takeByte());
}
