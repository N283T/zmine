//! Provisional single-process ingestion measurement executable.
//!
//! This emits raw deterministic CSV or newline-delimited JSON records. It
//! performs no warmup, repetition, statistics, RSS capture, or performance
//! comparison; a benchmark driver must provide those contract requirements.

const std = @import("std");
const zmine = @import("zmine");
const large_cif = @import("large_cif");

const usage =
    \\usage: ingest-bench [--format csv|json] INPUT...
    \\
    \\inputs:
    \\  --fixture PATH     Ingest a plain .cif or gzip .cif.gz file
    \\  --generated ROWS   Ingest a generated fixed-width atom_site loop
    \\
    \\output fields: mode, source, compressed_bytes, uncompressed_bytes,
    \\               atom_rows, elapsed_ns, rows_per_second
    \\
;

const OutputFormat = enum { csv, json };
const Mode = enum { fixture_plain, fixture_gzip, generated };

const Spec = union(enum) {
    fixture: []const u8,
    generated: u64,
};

const Measurement = struct {
    mode: Mode,
    source: []const u8,
    compressed_bytes: ?u64,
    uncompressed_bytes: u64,
    atom_rows: u64,
    elapsed_ns: u64,

    fn rowsPerSecond(self: Measurement) ?u64 {
        if (self.elapsed_ns == 0) return null;
        const numerator = @as(u128, self.atom_rows) * std.time.ns_per_s;
        return @intCast(numerator / self.elapsed_ns);
    }
};

/// Adds byte accounting to any reader while retaining bounded buffering.
const CountingReader = struct {
    interface: std.Io.Reader,
    upstream: *std.Io.Reader,
    storage: [64 * 1024]u8,
    bytes: u64 = 0,

    fn init(self: *CountingReader, upstream: *std.Io.Reader) void {
        self.* = .{
            .interface = .{
                .vtable = &.{ .stream = stream },
                .buffer = &self.storage,
                .seek = 0,
                .end = 0,
            },
            .upstream = upstream,
            .storage = undefined,
        };
        self.interface.buffer = &self.storage;
    }

    fn stream(reader: *std.Io.Reader, _: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
        const self: *CountingReader = @alignCast(@fieldParentPtr("interface", reader));
        std.debug.assert(reader.seek == reader.end);
        reader.seek = 0;
        reader.end = 0;

        const destination = limit.slice(self.storage[0..]);
        if (destination.len == 0) return 0;
        const read = self.upstream.readSliceShort(destination) catch |err| switch (err) {
            error.ReadFailed => return error.ReadFailed,
        };
        if (read == 0) return error.EndOfStream;
        reader.end = read;
        self.bytes += read;
        return 0;
    }
};

pub fn main(init: std.process.Init) !u8 {
    var specs: [128]Spec = undefined;
    var spec_count: usize = 0;
    var format: OutputFormat = .csv;

    var args = std.process.Args.Iterator.init(init.minimal.args);
    _ = args.next();
    while (args.next()) |argument| {
        if (std.mem.eql(u8, argument, "--help") or std.mem.eql(u8, argument, "-h")) {
            try writeUsage(init.io, false);
            return 0;
        } else if (std.mem.eql(u8, argument, "--format")) {
            const value = args.next() orelse return usageError(init.io, "--format requires csv or json");
            format = if (std.mem.eql(u8, value, "csv"))
                .csv
            else if (std.mem.eql(u8, value, "json"))
                .json
            else
                return usageError(init.io, "--format requires csv or json");
        } else if (std.mem.eql(u8, argument, "--fixture")) {
            const path = args.next() orelse return usageError(init.io, "--fixture requires a path");
            if (spec_count == specs.len) return usageError(init.io, "too many inputs");
            specs[spec_count] = .{ .fixture = path };
            spec_count += 1;
        } else if (std.mem.eql(u8, argument, "--generated")) {
            const text = args.next() orelse return usageError(init.io, "--generated requires a row count");
            const rows = std.fmt.parseUnsigned(u64, text, 10) catch {
                return usageError(init.io, "invalid generated row count");
            };
            if (rows == 0 or rows > large_cif.max_row_count) {
                return usageError(init.io, "generated rows must be between 1 and 999999999999");
            }
            if (spec_count == specs.len) return usageError(init.io, "too many inputs");
            specs[spec_count] = .{ .generated = rows };
            spec_count += 1;
        } else {
            return usageError(init.io, "unknown argument");
        }
    }
    if (spec_count == 0) return usageError(init.io, "at least one input is required");

    var output_buffer: [16 * 1024]u8 = undefined;
    var output = std.Io.File.stdout().writer(init.io, &output_buffer);
    if (format == .csv) {
        try output.interface.writeAll(
            "mode,source,compressed_bytes,uncompressed_bytes,atom_rows,elapsed_ns,rows_per_second\n",
        );
    }

    for (specs[0..spec_count]) |spec| {
        const measurement = switch (spec) {
            .fixture => |path| try measureFixture(init.io, path),
            .generated => |rows| try measureGenerated(init.io, rows),
        };
        try writeMeasurement(&output.interface, format, measurement);
    }
    try output.interface.flush();
    return 0;
}

fn measureGenerated(io: std.Io, row_count: u64) !Measurement {
    var generated: large_cif.GeneratedReader = undefined;
    generated.init(row_count);

    const start = std.Io.Clock.awake.now(io).nanoseconds;
    var results = try successfulResults(try zmine.ingest.ingestReader(
        std.heap.smp_allocator,
        &generated.interface,
        "generated:atom_site",
    ));
    const finish = std.Io.Clock.awake.now(io).nanoseconds;
    defer results.deinit();

    const rows = atomRows(results);
    if (rows != row_count or generated.bytes_emitted != try large_cif.byteCount(row_count)) {
        return error.SemanticMismatch;
    }
    return .{
        .mode = .generated,
        .source = "generated:atom_site",
        .compressed_bytes = null,
        .uncompressed_bytes = generated.bytes_emitted,
        .atom_rows = rows,
        .elapsed_ns = elapsed(start, finish),
    };
}

fn measureFixture(io: std.Io, path: []const u8) !Measurement {
    const is_gzip = std.mem.endsWith(u8, path, ".gz");
    const stat = try std.Io.Dir.cwd().statFile(io, path, .{});

    const start = std.Io.Clock.awake.now(io).nanoseconds;
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    var file_open = true;
    defer if (file_open) file.close(io);
    var file_buffer: [64 * 1024]u8 = undefined;
    var file_reader = file.reader(io, &file_buffer);
    var gzip: zmine.compression.GzipReader = undefined;
    const decoded: *std.Io.Reader = if (is_gzip) decoded: {
        gzip.init(&file_reader.interface);
        break :decoded gzip.reader();
    } else &file_reader.interface;
    var counting: CountingReader = undefined;
    counting.init(decoded);

    var results = try successfulResults(try zmine.ingest.ingestReader(
        std.heap.smp_allocator,
        &counting.interface,
        path,
    ));
    defer results.deinit();
    _ = try counting.interface.discardRemaining();
    if (is_gzip and gzip.failure() != null) return error.DecompressionFailed;
    file.close(io);
    file_open = false;
    const finish = std.Io.Clock.awake.now(io).nanoseconds;

    if (!is_gzip and counting.bytes != stat.size) return error.ByteCountMismatch;
    return .{
        .mode = if (is_gzip) .fixture_gzip else .fixture_plain,
        .source = path,
        .compressed_bytes = if (is_gzip) stat.size else null,
        .uncompressed_bytes = counting.bytes,
        .atom_rows = atomRows(results),
        .elapsed_ns = elapsed(start, finish),
    };
}

fn successfulResults(outcome: zmine.ingest.Outcome) !zmine.ingest.Results {
    return switch (outcome) {
        .results => |results| results,
        .parser_diagnostic => |diagnostic| {
            std.debug.print(
                "{s}:{d}:{d}: parser error: {s}\n",
                .{ diagnostic.source, diagnostic.location.line, diagnostic.location.column, diagnostic.message },
            );
            return error.SemanticMismatch;
        },
        .summary_diagnostic => |diagnostic| {
            std.debug.print("{s}: summary error: {s}\n", .{ diagnostic.source, diagnostic.message });
            return error.SemanticMismatch;
        },
    };
}

fn atomRows(results: zmine.ingest.Results) u64 {
    var rows: u64 = 0;
    for (results.blocks) |block| {
        if (block.atom_summary) |summary| rows += summary.row_count;
    }
    return rows;
}

fn elapsed(start: i96, finish: i96) u64 {
    std.debug.assert(finish >= start);
    return @intCast(finish - start);
}

fn writeMeasurement(writer: *std.Io.Writer, format: OutputFormat, measurement: Measurement) !void {
    switch (format) {
        .csv => {
            try writer.print("{s},", .{@tagName(measurement.mode)});
            try writeCsvString(writer, measurement.source);
            try writer.writeByte(',');
            if (measurement.compressed_bytes) |bytes| try writer.print("{d}", .{bytes});
            try writer.print(",{d},{d},{d},", .{
                measurement.uncompressed_bytes,
                measurement.atom_rows,
                measurement.elapsed_ns,
            });
            if (measurement.rowsPerSecond()) |rate| try writer.print("{d}", .{rate});
            try writer.writeByte('\n');
        },
        .json => {
            try writer.writeAll("{\"mode\":");
            try std.json.Stringify.value(@tagName(measurement.mode), .{}, writer);
            try writer.writeAll(",\"source\":");
            try std.json.Stringify.value(measurement.source, .{}, writer);
            try writer.writeAll(",\"compressed_bytes\":");
            if (measurement.compressed_bytes) |bytes|
                try writer.print("{d}", .{bytes})
            else
                try writer.writeAll("null");
            try writer.print(",\"uncompressed_bytes\":{d},\"atom_rows\":{d},\"elapsed_ns\":{d},\"rows_per_second\":", .{
                measurement.uncompressed_bytes,
                measurement.atom_rows,
                measurement.elapsed_ns,
            });
            if (measurement.rowsPerSecond()) |rate|
                try writer.print("{d}", .{rate})
            else
                try writer.writeAll("null");
            try writer.writeAll("}\n");
        },
    }
}

fn writeCsvString(writer: *std.Io.Writer, value: []const u8) !void {
    try writer.writeByte('"');
    for (value) |byte| {
        if (byte == '"') try writer.writeByte('"');
        try writer.writeByte(byte);
    }
    try writer.writeByte('"');
}

fn usageError(io: std.Io, message: []const u8) !u8 {
    std.debug.print("error: {s}\n", .{message});
    try writeUsage(io, true);
    return 2;
}

fn writeUsage(io: std.Io, stderr: bool) !void {
    var buffer: [4096]u8 = undefined;
    var output = if (stderr)
        std.Io.File.stderr().writer(io, &buffer)
    else
        std.Io.File.stdout().writer(io, &buffer);
    try output.interface.writeAll(usage);
    try output.interface.flush();
}

test "CSV source escaping is deterministic" {
    var buffer: [32]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try writeCsvString(&writer, "a\"b");
    try std.testing.expectEqualStrings("\"a\"\"b\"", writer.buffered());
}
