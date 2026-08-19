//! Provisional deterministic operational CLI for zmine.

const std = @import("std");
const pg = @import("pg");
const zmine = @import("zmine");
const build_options = @import("build_options");
const cli = @import("cli.zig");
const input = @import("input.zig");

const usage =
    \\zmine - Zig-native PDBx/mmCIF ingestion
    \\
    \\usage:
    \\  zmine [--help | --version]
    \\  zmine inspect PATH
    \\  zmine load PATH
    \\
    \\commands:
    \\  inspect PATH     Parse PATH and write one compact JSON document
    \\  load PATH        Create the provisional schema and load PATH using PG* variables
    \\
    \\input:
    \\  Plain CIF and gzip-compressed CIF are supported. Gzip is detected by
    \\  a case-insensitive .gz suffix or by the gzip magic bytes.
    \\
    \\database environment:
    \\  PGHOST PGPORT PGUSER PGDATABASE PGPASSWORD
    \\
    \\exit codes:
    \\  0 success; 1 internal failure; 2 usage; 3 input/decompression;
    \\  4 parse/typed diagnostic; 5 database failure
    \\
    \\options:
    \\  -h, --help       Show this help
    \\  -V, --version    Show the version
    \\
;

const Exit = struct {
    const success: u8 = 0;
    const internal: u8 = 1;
    const usage_error: u8 = 2;
    const input_error: u8 = 3;
    const data_error: u8 = 4;
    const database_error: u8 = 5;
};

fn writeFile(io: std.Io, file: std.Io.File, bytes: []const u8) !void {
    // stdout/stderr may be redirected to a regular file. A fresh positional
    // File.writer starts at offset zero, so multiple calls would overwrite
    // earlier output rather than append. The streaming operation follows the
    // descriptor's shared position for regular files, pipes, and terminals.
    try file.writeStreamingAll(io, bytes);
}

fn writeStdout(io: std.Io, bytes: []const u8) !void {
    try writeFile(io, std.Io.File.stdout(), bytes);
}

fn writeStderr(io: std.Io, bytes: []const u8) !void {
    try writeFile(io, std.Io.File.stderr(), bytes);
}

pub fn main(init: std.process.Init) !u8 {
    var argv: std.ArrayListUnmanaged([]const u8) = .empty;
    defer argv.deinit(init.gpa);
    var iterator = std.process.Args.Iterator.init(init.minimal.args);
    _ = iterator.next();
    while (iterator.next()) |argument| try argv.append(init.gpa, argument);

    const parsed = cli.parse(argv.items);
    const command = switch (parsed) {
        .command => |command| command,
        .failure => |failure| {
            try writeArgumentFailure(init.io, failure);
            return Exit.usage_error;
        },
    };

    return switch (command) {
        .help => blk: {
            try writeStdout(init.io, usage);
            break :blk Exit.success;
        },
        .version => blk: {
            try writeStdout(init.io, "zmine " ++ build_options.version ++ "\n");
            break :blk Exit.success;
        },
        .inspect => |path| runInspect(init, path),
        .load => |path| runLoad(init, path),
    };
}

fn runInspect(init: std.process.Init, path: []const u8) !u8 {
    var results = switch (try tryResults(init, path)) {
        .results => |value| value,
        .exit_code => |code| return code,
    };
    defer results.deinit();

    const json = cli.inspectJson(init.gpa, path, &results) catch |err| {
        try writeInternalFailure(init.io, err);
        return Exit.internal;
    };
    defer init.gpa.free(json);
    try writeStdout(init.io, json);
    try writeStdout(init.io, "\n");
    return Exit.success;
}

fn runLoad(init: std.process.Init, path: []const u8) !u8 {
    var results = switch (try tryResults(init, path)) {
        .results => |value| value,
        .exit_code => |code| return code,
    };
    defer results.deinit();

    const connection = connectionOptions(init, path) catch |err| {
        try writeDatabaseFailure(init.io, path, err);
        return Exit.database_error;
    };
    defer if (connection.allocated_host) |host| init.gpa.free(host);

    var conn = pg.Conn.openAndAuth(init.gpa, connection.connect, connection.auth) catch |err| {
        try writeDatabaseFailure(init.io, path, err);
        return Exit.database_error;
    };
    defer conn.deinit();

    zmine.postgres.createSchema(&conn) catch |err| {
        try writeDatabaseFailure(init.io, path, err);
        return Exit.database_error;
    };
    zmine.postgres.importResults(&conn, &results) catch |err| {
        try writeDatabaseFailure(init.io, path, err);
        return Exit.database_error;
    };

    const message = std.fmt.allocPrint(
        init.gpa,
        "{{\"source\":{f},\"blocks_loaded\":{d}}}\n",
        .{ std.json.fmt(path, .{}), results.blocks.len },
    ) catch |err| {
        try writeInternalFailure(init.io, err);
        return Exit.internal;
    };
    defer init.gpa.free(message);
    try writeStdout(init.io, message);
    return Exit.success;
}

const ResultsOrExit = union(enum) {
    results: zmine.ingest.Results,
    exit_code: u8,
};

fn tryResults(init: std.process.Init, path: []const u8) !ResultsOrExit {
    const input_result = input.ingestPath(init.gpa, init.io, path);
    switch (input_result) {
        .failure => |failure| {
            switch (failure.stage) {
                .memory => {
                    try writeInternalFailure(init.io, failure.reason);
                    return .{ .exit_code = Exit.internal };
                },
                .open, .read, .decompress => {
                    const stage = switch (failure.stage) {
                        .open => "open",
                        .read => "read",
                        .decompress => "decompress",
                        .memory => unreachable,
                    };
                    const message = try std.fmt.allocPrint(
                        init.gpa,
                        "error: input: {s}: {s} failed ({s})\n",
                        .{ path, stage, @errorName(failure.reason) },
                    );
                    defer init.gpa.free(message);
                    try writeStderr(init.io, message);
                    return .{ .exit_code = Exit.input_error };
                },
            }
        },
        .outcome => |outcome| switch (outcome) {
            .results => |results| return .{ .results = results },
            .parser_diagnostic => |diagnostic| {
                const message = try std.fmt.allocPrint(
                    init.gpa,
                    "error: parse: {s}:{d}:{d}: {s}: {s}\n",
                    .{
                        diagnostic.source,
                        diagnostic.location.line,
                        diagnostic.location.column,
                        @tagName(diagnostic.code),
                        diagnostic.message,
                    },
                );
                defer init.gpa.free(message);
                try writeStderr(init.io, message);
                return .{ .exit_code = Exit.data_error };
            },
            .summary_diagnostic => |diagnostic| {
                const message = if (diagnostic.location) |location|
                    try std.fmt.allocPrint(
                        init.gpa,
                        "error: typed: {s}:{d}:{d}: {s}: {s}\n",
                        .{ diagnostic.source, location.line, location.column, @tagName(diagnostic.code), diagnostic.message },
                    )
                else
                    try std.fmt.allocPrint(
                        init.gpa,
                        "error: typed: {s}: {s}: {s}\n",
                        .{ diagnostic.source, @tagName(diagnostic.code), diagnostic.message },
                    );
                defer init.gpa.free(message);
                try writeStderr(init.io, message);
                return .{ .exit_code = Exit.data_error };
            },
        },
    }
}

const ConnectionOptions = struct {
    connect: pg.Conn.Opts,
    auth: pg.Conn.AuthOpts,
    allocated_host: ?[]u8,
};

fn connectionOptions(init: std.process.Init, path: []const u8) !ConnectionOptions {
    _ = path;
    const env = init.environ_map;
    const host = env.get("PGHOST") orelse return error.MissingPgHost;
    const port_text = env.get("PGPORT") orelse "5432";
    const username = env.get("PGUSER") orelse return error.MissingPgUser;
    const database = env.get("PGDATABASE") orelse return error.MissingPgDatabase;
    const port = std.fmt.parseInt(u16, port_text, 10) catch return error.InvalidPgPort;

    var allocated_host: ?[]u8 = null;
    errdefer if (allocated_host) |value| init.gpa.free(value);
    const connect_host: []const u8 = if (std.fs.path.isAbsolute(host)) blk: {
        const socket = try std.fmt.allocPrint(init.gpa, "{s}/.s.PGSQL.{d}", .{ host, port });
        allocated_host = socket;
        break :blk socket;
    } else host;

    return .{
        .connect = .{ .host = connect_host, .port = port, .io = init.io },
        .auth = .{
            .username = username,
            .database = database,
            .password = env.get("PGPASSWORD"),
            .application_name = "zmine",
        },
        .allocated_host = allocated_host,
    };
}

fn writeArgumentFailure(io: std.Io, failure: cli.ArgumentFailure) !void {
    var buffer: [512]u8 = undefined;
    const message = switch (failure.kind) {
        .unknown_argument => try std.fmt.bufPrint(&buffer, "error: unknown argument '{s}'\n", .{failure.value.?}),
        .unknown_command => try std.fmt.bufPrint(&buffer, "error: unknown command '{s}'\n", .{failure.value.?}),
        .missing_path => "error: command requires exactly one PATH\n",
        .extra_argument => try std.fmt.bufPrint(&buffer, "error: unexpected argument '{s}'\n", .{failure.value.?}),
    };
    try writeStderr(io, message);
}

fn writeDatabaseFailure(io: std.Io, path: []const u8, err: anyerror) !void {
    var buffer: [1024]u8 = undefined;
    const message = try std.fmt.bufPrint(
        &buffer,
        "error: database: {s}: operation failed ({s})\n",
        .{ path, @errorName(err) },
    );
    try writeStderr(io, message);
}

fn writeInternalFailure(io: std.Io, err: anyerror) !void {
    var buffer: [256]u8 = undefined;
    const message = try std.fmt.bufPrint(&buffer, "error: internal failure ({s})\n", .{@errorName(err)});
    try writeStderr(io, message);
}

test "usage identifies commands and exit codes" {
    try std.testing.expect(std.mem.startsWith(u8, usage, "zmine "));
    try std.testing.expect(std.mem.indexOf(u8, usage, "zmine inspect PATH") != null);
    try std.testing.expect(std.mem.indexOf(u8, usage, "5 database failure") != null);
}

test {
    _ = cli;
    _ = input;
}
