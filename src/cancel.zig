//! Process-local cooperative cancellation for manifest commands.
//!
//! Signal handlers only publish the first received signal through a lock-free
//! atomic. Batch orchestration observes it at safe input boundaries, so a
//! PostgreSQL input transaction is never interrupted halfway by application
//! cancellation logic.

const std = @import("std");

var requested_signal = std.atomic.Value(u32).init(0);

pub const Request = struct {
    signal_name: []const u8,
    exit_code: u8,
};

pub const Guard = struct {
    previous_int: std.posix.Sigaction,
    previous_term: std.posix.Sigaction,

    pub fn install() Guard {
        requested_signal.store(0, .release);
        const action: std.posix.Sigaction = .{
            .handler = .{ .handler = handleSignal },
            .mask = std.posix.sigemptyset(),
            .flags = std.posix.SA.RESTART,
        };
        var previous_int: std.posix.Sigaction = undefined;
        var previous_term: std.posix.Sigaction = undefined;
        std.posix.sigaction(.INT, &action, &previous_int);
        std.posix.sigaction(.TERM, &action, &previous_term);
        return .{
            .previous_int = previous_int,
            .previous_term = previous_term,
        };
    }

    pub fn deinit(self: *Guard) void {
        std.posix.sigaction(.INT, &self.previous_int, null);
        std.posix.sigaction(.TERM, &self.previous_term, null);
        requested_signal.store(0, .release);
        self.* = undefined;
    }
};

pub fn poll() ?Request {
    return requestForRaw(requested_signal.load(.acquire));
}

fn handleSignal(signal: std.posix.SIG) callconv(.c) void {
    _ = requested_signal.cmpxchgStrong(
        0,
        @intFromEnum(signal),
        .monotonic,
        .monotonic,
    );
}

fn requestForRaw(raw: u32) ?Request {
    if (raw == @intFromEnum(std.posix.SIG.INT)) {
        return .{ .signal_name = "SIGINT", .exit_code = 128 + 2 };
    }
    if (raw == @intFromEnum(std.posix.SIG.TERM)) {
        return .{ .signal_name = "SIGTERM", .exit_code = 128 + 15 };
    }
    return null;
}

test "cancellation request maps supported signals to shell exit codes" {
    try std.testing.expectEqual(null, requestForRaw(0));
    const interrupt = requestForRaw(@intFromEnum(std.posix.SIG.INT)).?;
    try std.testing.expectEqualStrings("SIGINT", interrupt.signal_name);
    try std.testing.expectEqual(@as(u8, 130), interrupt.exit_code);
    const terminate = requestForRaw(@intFromEnum(std.posix.SIG.TERM)).?;
    try std.testing.expectEqualStrings("SIGTERM", terminate.signal_name);
    try std.testing.expectEqual(@as(u8, 143), terminate.exit_code);
}
