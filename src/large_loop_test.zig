//! Executable evidence that fixed-width `atom_site` rows are not retained.
//!
//! The input reader generates bytes on demand. Every case uses the same
//! requested-live-allocation cap; the backing allocator is only used to make
//! ordinary frees observable, rather than relying on RSS or allocator reuse.

const std = @import("std");
const zmine = @import("zmine");
const large_cif = @import("large_cif");

// Budget derivation (requested bytes, not allocator implementation overhead):
// - tokenizer's longest fixed-width token buffer: less than 64 bytes;
// - eleven copied loop headers and projection/column arrays: less than 8 KiB;
// - four fixed-cardinality model/altloc/asym hash maps: less than 4 KiB;
// - one block/result and bounded transient row fields: less than 4 KiB.
// 64 KiB deliberately leaves substantial constant headroom while remaining
// independent of the row count. The GeneratedReader's 4 KiB byte buffer is
// stack storage and is therefore not part of this allocation budget.
const allocation_budget = 64 * 1024;
const row_counts = [_]u64{ 1_000, 10_000, 100_000, 1_000_000 };

const Snapshot = struct {
    peak_live_bytes: usize,
    allocation_calls: usize,
};

const BudgetAllocator = struct {
    backing: std.mem.Allocator,
    budget: usize,
    live_bytes: usize = 0,
    peak_live_bytes: usize = 0,
    allocation_calls: usize = 0,

    fn init(backing: std.mem.Allocator, budget: usize) BudgetAllocator {
        return .{ .backing = backing, .budget = budget };
    }

    fn allocator(self: *BudgetAllocator) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{
            .alloc = alloc,
            .resize = resize,
            .remap = remap,
            .free = free,
        } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *BudgetAllocator = @ptrCast(@alignCast(context));
        if (len > self.budget - self.live_bytes) return null;
        const memory = self.backing.rawAlloc(len, alignment, ret_addr) orelse return null;
        self.live_bytes += len;
        self.peak_live_bytes = @max(self.peak_live_bytes, self.live_bytes);
        self.allocation_calls += 1;
        return memory;
    }

    fn resize(
        context: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        new_len: usize,
        ret_addr: usize,
    ) bool {
        const self: *BudgetAllocator = @ptrCast(@alignCast(context));
        if (new_len > memory.len and new_len - memory.len > self.budget - self.live_bytes) {
            return false;
        }
        if (!self.backing.rawResize(memory, alignment, new_len, ret_addr)) return false;
        self.accountResize(memory.len, new_len);
        return true;
    }

    fn remap(
        context: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        new_len: usize,
        ret_addr: usize,
    ) ?[*]u8 {
        const self: *BudgetAllocator = @ptrCast(@alignCast(context));
        if (new_len > memory.len and new_len - memory.len > self.budget - self.live_bytes) {
            return null;
        }
        const result = self.backing.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        self.accountResize(memory.len, new_len);
        return result;
    }

    fn free(
        context: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        ret_addr: usize,
    ) void {
        const self: *BudgetAllocator = @ptrCast(@alignCast(context));
        std.debug.assert(memory.len <= self.live_bytes);
        self.live_bytes -= memory.len;
        self.backing.rawFree(memory, alignment, ret_addr);
    }

    fn accountResize(self: *BudgetAllocator, old_len: usize, new_len: usize) void {
        if (new_len >= old_len) {
            self.live_bytes += new_len - old_len;
            self.peak_live_bytes = @max(self.peak_live_bytes, self.live_bytes);
        } else {
            self.live_bytes -= old_len - new_len;
        }
    }
};

fn selectedSummary(row_count: u64) !Snapshot {
    // The budget wrapper performs the leak/live-byte assertion. Using the
    // SMP allocator avoids a test allocator retaining per-call diagnostics
    // for the millions of deliberately transient token/field allocations.
    var limited = BudgetAllocator.init(std.heap.smp_allocator, allocation_budget);
    var generated: large_cif.GeneratedReader = undefined;
    generated.init(row_count);

    const outcome = try zmine.ingest.ingestReader(
        limited.allocator(),
        &generated.interface,
        "generated:atom_site",
    );
    var results = switch (outcome) {
        .results => |value| value,
        .parser_diagnostic => |diagnostic| {
            std.debug.print("unexpected parser diagnostic: {s}\n", .{diagnostic.message});
            return error.TestUnexpectedResult;
        },
        .summary_diagnostic => |diagnostic| {
            std.debug.print("unexpected summary diagnostic: {s}\n", .{diagnostic.message});
            return error.TestUnexpectedResult;
        },
    };

    try std.testing.expectEqual(1, results.blocks.len);
    const summary = results.blocks[0].atom_summary orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(row_count, summary.row_count);
    switch (summary.model_count) {
        .present => |count| try std.testing.expectEqual(2, count),
        .unknown => return error.TestUnexpectedResult,
    }
    try std.testing.expect(summary.has_altloc);
    try std.testing.expectEqual(2, summary.altloc_id_count);
    try std.testing.expectEqual(large_cif.expectedAltlocRows(row_count), summary.altloc_row_count);
    try std.testing.expectEqual(row_count, summary.occupancy.value_count);
    try std.testing.expectEqual(@as(f64, 1), summary.occupancy.minimum.?);
    try std.testing.expectEqual(row_count, summary.b_iso_or_equiv.value_count);
    try std.testing.expectEqual(@as(f64, 20), summary.b_iso_or_equiv.mean.?);
    try std.testing.expectEqual(row_count, summary.cartn_bounds.point_count);
    try std.testing.expectEqual(0, summary.cartn_bounds.missing_row_count);
    try std.testing.expectEqual(@as(f64, 1), summary.cartn_bounds.minimum.?.x);
    try std.testing.expectEqual(@as(f64, 3), summary.cartn_bounds.maximum.?.z);
    try std.testing.expectEqual(row_count, summary.group_pdb.unknown_row_count);
    try std.testing.expectEqual(row_count, summary.element.heavy_atom_row_count);
    switch (summary.label_asym_id_count) {
        .present => |count| try std.testing.expectEqual(1, count),
        .unknown => return error.TestUnexpectedResult,
    }
    switch (summary.auth_asym_id_count) {
        .present => |count| try std.testing.expectEqual(1, count),
        .unknown => return error.TestUnexpectedResult,
    }
    try std.testing.expectEqual(try large_cif.byteCount(row_count), generated.bytes_emitted);

    results.deinit();
    try std.testing.expectEqual(0, limited.live_bytes);
    return .{
        .peak_live_bytes = limited.peak_live_bytes,
        .allocation_calls = limited.allocation_calls,
    };
}

fn rejectedProjection(row_count: u64) !Snapshot {
    var limited = BudgetAllocator.init(std.heap.smp_allocator, allocation_budget);
    var generated: large_cif.GeneratedReader = undefined;
    generated.init(row_count);
    var parser = zmine.cif.parser.Parser.init(
        limited.allocator(),
        &generated.interface,
        "generated:rejected-atom_site",
    );

    var rows: u64 = 0;
    var values: u64 = 0;
    while (try parser.next()) |event| switch (event) {
        .loop_start => |loop| {
            try std.testing.expectEqual(11, loop.headers.len);
            try parser.setProjection(&.{ false, false, false, false, false, false, false, false, false, false, false });
        },
        .loop_value => values += 1,
        .loop_row_end => rows += 1,
        else => {},
    };
    try std.testing.expectEqual(row_count, rows);
    try std.testing.expectEqual(0, values);
    try std.testing.expectEqual(try large_cif.byteCount(row_count), generated.bytes_emitted);
    try std.testing.expectEqual(null, parser.diagnostic());

    parser.deinit();
    try std.testing.expectEqual(0, limited.live_bytes);
    return .{
        .peak_live_bytes = limited.peak_live_bytes,
        .allocation_calls = limited.allocation_calls,
    };
}

test "selected atom summary stays within one row-independent allocation bound" {
    var expected_peak: ?usize = null;
    for (row_counts) |row_count| {
        const snapshot = try selectedSummary(row_count);
        try std.testing.expect(snapshot.peak_live_bytes <= allocation_budget);
        if (expected_peak) |peak| {
            // Equal maximum token widths and fixed summary cardinalities mean
            // retained/high-water storage is exactly row-count independent.
            try std.testing.expectEqual(peak, snapshot.peak_live_bytes);
        } else {
            expected_peak = snapshot.peak_live_bytes;
        }
        // Transient allocation activity is expected to scale: the assertion
        // concerns simultaneously live/retained storage, not total calls.
        try std.testing.expect(snapshot.allocation_calls > 0);
    }
}

test "fully rejected atom loop stays within one row-independent allocation bound" {
    var expected_peak: ?usize = null;
    for (row_counts) |row_count| {
        const snapshot = try rejectedProjection(row_count);
        try std.testing.expect(snapshot.peak_live_bytes <= allocation_budget);
        if (expected_peak) |peak| {
            try std.testing.expectEqual(peak, snapshot.peak_live_bytes);
        } else {
            expected_peak = snapshot.peak_live_bytes;
        }
    }
}
