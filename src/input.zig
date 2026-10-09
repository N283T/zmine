//! Plain/gzip file adapter shared by the provisional CLI commands.

const std = @import("std");
const zmine = @import("zmine");

pub const Failure = struct {
    stage: enum { open, read, decompress, memory },
    reason: anyerror,
};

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
    options: zmine.ingest.Options,
) Result {
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| {
        return .{ .failure = .{ .stage = .open, .reason = err } };
    };
    defer file.close(io);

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
