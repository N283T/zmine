//! Deterministic CLI scaffold for zmine.

const std = @import("std");
const zmine = @import("zmine");
const build_options = @import("build_options");

const usage =
    \\zmine - Zig-native PDBx/mmCIF ingestion
    \\
    \\usage: zmine [--help | --version]
    \\
    \\options:
    \\  -h, --help       Show this help
    \\  -V, --version    Show the version
    \\
;

fn writeStdout(io: std.Io, bytes: []const u8) !void {
    var buffer: [1024]u8 = undefined;
    var file_writer = std.Io.File.stdout().writer(io, &buffer);
    try file_writer.interface.writeAll(bytes);
    try file_writer.interface.flush();
}

pub fn main(init: std.process.Init) !u8 {
    _ = zmine;

    var args = std.process.Args.Iterator.init(init.minimal.args);
    _ = args.next();

    const argument = args.next() orelse {
        try writeStdout(init.io, usage);
        return 0;
    };

    if (args.next() != null) {
        std.debug.print("error: expected at most one argument\n", .{});
        return 2;
    }

    if (std.mem.eql(u8, argument, "--help") or std.mem.eql(u8, argument, "-h")) {
        try writeStdout(init.io, usage);
        return 0;
    }
    if (std.mem.eql(u8, argument, "--version") or std.mem.eql(u8, argument, "-V")) {
        try writeStdout(init.io, "zmine " ++ build_options.version ++ "\n");
        return 0;
    }

    std.debug.print("error: unknown argument '{s}'\n", .{argument});
    return 2;
}

test "usage identifies the program" {
    try std.testing.expect(std.mem.startsWith(u8, usage, "zmine "));
}
