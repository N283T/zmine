const std = @import("std");
const lib = @import("lib.zig");

const builtin = @import("builtin");
const posix = std.posix;

const Conn = lib.Conn;
const Allocator = std.mem.Allocator;
const Io = std.Io;

const DEFAULT_HOST = "127.0.0.1";

pub const Stream = struct {
    socket: posix.socket_t,
    io: Io,
    net_stream: Io.net.Stream,

    pub fn connect(opts: Conn.Opts) !Stream {
        const io = opts.io;
        const net_stream = blk: {
            const host = opts.host orelse DEFAULT_HOST;
            if (host.len > 0 and host[0] == '/') {
                if (comptime Io.net.has_unix_sockets == false) {
                    return error.UnixPathNotSupported;
                }
                const addr = try Io.net.UnixAddress.init(host);
                break :blk try addr.connect(io);
            }
            const port = opts.port orelse 5432;
            if (Io.net.IpAddress.parse(host, port)) |addr| {
                break :blk try addr.connect(io, .{ .mode = .stream });
            } else |_| {
                const hostname = try Io.net.HostName.init(host);
                break :blk try hostname.connect(io, port, .{ .mode = .stream });
            }
        };
        errdefer net_stream.close(io);

        return .{
            .socket = net_stream.socket.handle,
            .io = io,
            .net_stream = net_stream,
        };
    }

    pub fn close(self: *const Stream) void {
        self.net_stream.close(self.io);
    }

    pub fn shutdown(self: *const Stream) void {
        self.net_stream.shutdown(self.io, .both) catch {};
    }

    pub fn writeAll(self: *const Stream, data: []const u8) !void {
        return writeStream(self.io, self.net_stream, data);
    }

    pub fn read(self: *const Stream, buf: []u8) !usize {
        return readStream(self.io, self.net_stream, buf);
    }
};

fn readStream(io: Io, stream: Io.net.Stream, buf: []u8) !usize {
    if (comptime builtin.os.tag == .windows) {
        var reader_buf: [1024]u8 = undefined;
        var reader = stream.reader(io, &reader_buf);
        return reader.interface.readSliceShort(buf) catch |err| switch (err) {
            error.ReadFailed => reader.err orelse error.Unexpected,
        };
    } else {
        if (buf.len == 0) return 0;
        while (true) {
            const rc = posix.system.read(stream.socket.handle, buf.ptr, buf.len);
            switch (posix.errno(rc)) {
                .SUCCESS => return @intCast(rc),
                .INTR => continue,
                .BADF => return 0,
                .AGAIN => return error.WouldBlock,
                .CONNRESET => return error.ConnectionResetByPeer,
                .NOTCONN => return error.SocketUnconnected,
                else => return error.Unexpected,
            }
        }
    }
}

fn writeStream(io: Io, stream: Io.net.Stream, data: []const u8) !void {
    if (comptime builtin.os.tag == .windows) {
        var writer_buf: [1024]u8 = undefined;
        var writer = stream.writer(io, &writer_buf);
        writer.interface.writeAll(data) catch |err| switch (err) {
            error.WriteFailed => return writer.err orelse error.WriteFailed,
        };
        return writer.interface.flush() catch |err| switch (err) {
            error.WriteFailed => return writer.err orelse error.WriteFailed,
        };
    } else {
        var pos: usize = 0;
        while (pos < data.len) {
            const rc = posix.system.write(stream.socket.handle, data[pos..].ptr, data.len - pos);
            switch (posix.errno(rc)) {
                .SUCCESS => pos += @intCast(rc),
                .INTR => continue,
                .BADF => return error.SocketUnconnected,
                .AGAIN => return error.WouldBlock,
                .CONNRESET => return error.ConnectionResetByPeer,
                .PIPE => return error.SocketUnconnected,
                .NOTCONN => return error.SocketUnconnected,
                else => return error.WriteFailed,
            }
        }
    }
}

fn isHostName(host: []const u8) bool {
    if (std.mem.findScalar(u8, host, ':') != null) {
        // IPv6
        return false;
    }
    return std.mem.findNone(u8, host, "0123456789.") != null;
}
