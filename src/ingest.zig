//! Database-free ingestion transform.
//!
//! `ingestReader` consumes parser events and streams the items the structure
//! summaries read into `summary/structure.zig`. With a category selection it
//! also collects the rows of those categories. Returned results are owned
//! and independent of parser/tokenizer buffers.

const std = @import("std");
const cif = @import("cif/parser.zig");
const structure = @import("summary/structure.zig");
const category_rows = @import("category/rows.zig");
const molecule = @import("chem/molecule.zig");
const Selection = @import("category/selection.zig").Selection;
const Layout = @import("profile.zig").Layout;
const pdb_id = @import("pdb_id.zig");

pub const Options = struct {
    /// Categories whose rows are collected into `BlockResult.categories`.
    /// Borrowed for the duration of the call.
    categories: ?*const Selection = null,
    /// How block keys are formed.
    layout: Layout = .entry,
};

pub const BlockResult = struct {
    allocator: std.mem.Allocator,
    /// The data block name as written.
    name: []u8,
    /// The block key. In the entry layout it is the entry key of `name`
    /// (`pdb_id.zig`): the four-character PDB ID when the entry has one,
    /// else the extended ID, else `name` with ASCII letters lower-cased, the
    /// folding the parser compares block names with. In the chem layout it
    /// is `name` as written.
    key: []u8,
    /// The extended PDB ID in the entry layout when `name` is a PDB ID;
    /// null otherwise.
    extended_pdbid: ?[]u8,
    /// The structure summaries; null in a layout that does not summarize.
    summary: ?structure.Result,
    /// Rows of the selected categories; empty without a selection.
    categories: category_rows.BlockRows,
    /// The molecule of a chemical component block in the chem layout; null
    /// in the entry layout and for a block that is not a component.
    molecule: ?molecule.Molecule = null,

    pub fn deinit(self: *BlockResult) void {
        if (self.molecule) |*owned| owned.deinit(self.allocator);
        self.categories.deinit();
        if (self.summary) |*summary| summary.deinit();
        if (self.extended_pdbid) |extended| self.allocator.free(extended);
        self.allocator.free(self.key);
        self.allocator.free(self.name);
        self.* = undefined;
    }
};

/// The file results were read from, as the file adapter found it when it
/// opened the file.
pub const SourceFile = struct {
    /// Absolute and lexically normalized; symbolic links are not resolved.
    path: []u8,
    size: u64,
    /// Modification time, nanoseconds since the Unix epoch.
    modified_ns: i96,
};

/// A file whose rows a file adapter added to a block of the results.
pub const ExtraFile = struct {
    role: Role,
    /// Absolute and lexically normalized.
    path: []u8,
    size: u64,
    /// Modification time, nanoseconds since the Unix epoch.
    modified_ns: i96,

    pub const Role = enum { plus, validation };
};

pub const Results = struct {
    allocator: std.mem.Allocator,
    blocks: []BlockResult,
    /// Set by a file adapter; null for results read from memory. Owned by
    /// `allocator`.
    file: ?SourceFile = null,
    /// Files merged into the blocks, in the order they were read. Owned by
    /// `allocator`.
    extra_files: []ExtraFile = &.{},

    pub fn deinit(self: *Results) void {
        if (self.file) |file| self.allocator.free(file.path);
        for (self.extra_files) |extra| self.allocator.free(extra.path);
        self.allocator.free(self.extra_files);
        for (self.blocks) |*block| block.deinit();
        self.allocator.free(self.blocks);
        self.* = undefined;
    }
};

pub const SummaryDiagnostic = struct {
    code: structure.DiagnosticCode,
    source: []const u8,
    location: ?cif.Location,
    message: []const u8,
};

/// Syntax and typed-summary diagnostics are values with distinct tags. Only
/// allocator and reader failures use the Zig error channel.
pub const Outcome = union(enum) {
    results: Results,
    parser_diagnostic: cif.Diagnostic,
    summary_diagnostic: SummaryDiagnostic,
};

pub const Error = error{ OutOfMemory, ReadFailed };

/// The categories the summaries read. Each one's items are an enum whose tag
/// names are the item names.
const Source = enum {
    atom_site,
    atom_site_anisotrop,
    entity,
    struct_asym,
    entity_poly_seq,
    pdbx_unobs_or_zero_occ_residues,
    pdbx_unobs_or_zero_occ_atoms,
    pdbx_struct_assembly,
    pdbx_struct_assembly_gen,

    fn prefix(comptime self: Source) []const u8 {
        return "_" ++ @tagName(self) ++ ".";
    }

    fn Items(comptime self: Source) type {
        return switch (self) {
            .atom_site => AtomItem,
            .atom_site_anisotrop => enum {},
            .entity => enum { id, type },
            .struct_asym => enum { id, entity_id },
            .entity_poly_seq => enum { entity_id, num },
            .pdbx_unobs_or_zero_occ_residues, .pdbx_unobs_or_zero_occ_atoms => UnobservedItem,
            .pdbx_struct_assembly => enum { id, oligomeric_count },
            .pdbx_struct_assembly_gen => enum { assembly_id, oper_expression, asym_id_list },
        };
    }
};

const AtomItem = enum {
    pdbx_PDB_model_num,
    label_alt_id,
    label_asym_id,
    auth_asym_id,
    label_entity_id,
    label_seq_id,
    auth_seq_id,
    pdbx_PDB_ins_code,
    label_atom_id,
    type_symbol,
    occupancy,
    B_iso_or_equiv,
};

const UnobservedItem = enum {
    PDB_model_num,
    label_asym_id,
    label_seq_id,
    auth_seq_id,
    PDB_ins_code,
    occupancy_flag,
};

const max_slots = @typeInfo(AtomItem).@"enum".field_names.len;

/// The source category of a data name, compared ASCII case-insensitively.
fn sourceOf(name: []const u8) ?Source {
    inline for (@typeInfo(Source).@"enum".field_values) |value| {
        const source: Source = @fromBackingInt(@intCast(value));
        if (std.ascii.startsWithIgnoreCase(name, comptime source.prefix())) return source;
    }
    return null;
}

/// The slot of a data name of `source`, or null for an item no summary reads.
fn slotOf(source: Source, name: []const u8) ?u8 {
    switch (source) {
        inline else => |known| {
            const item = name[comptime known.prefix().len..];
            const info = @typeInfo(known.Items()).@"enum";
            inline for (info.field_names, info.field_values) |field_name, value| {
                if (std.ascii.eqlIgnoreCase(item, field_name)) return value;
            }
            return null;
        },
    }
}

/// Reusable storage for the projected values of one row. Capacity is
/// retained across rows so streaming does not allocate once per row.
const ScratchValue = struct {
    state: enum { absent, present, not_applicable, unknown } = .absent,
    text: std.ArrayListUnmanaged(u8) = .empty,
    location: ?cif.Location = null,

    fn set(self: *ScratchValue, allocator: std.mem.Allocator, input: cif.Value) !void {
        self.text.clearRetainingCapacity();
        self.location = input.location;
        self.state = switch (input.state) {
            .present => blk: {
                try self.text.appendSlice(allocator, input.text);
                break :blk .present;
            },
            .not_applicable => .not_applicable,
            .unknown => .unknown,
        };
    }

    fn value(self: *const ScratchValue) ?structure.Value {
        return switch (self.state) {
            .absent => null,
            .present => .{ .state = .present, .text = self.text.items, .location = self.location },
            .not_applicable => .{ .state = .not_applicable, .text = ".", .location = self.location },
            .unknown => .{ .state = .unknown, .text = "?", .location = self.location },
        };
    }

    fn reset(self: *ScratchValue) void {
        self.state = .absent;
        self.text.clearRetainingCapacity();
        self.location = null;
    }

    fn deinit(self: *ScratchValue, allocator: std.mem.Allocator) void {
        self.text.deinit(allocator);
        self.* = .{};
    }
};

/// The values of one row of one source category.
const Capture = struct {
    values: [max_slots]ScratchValue = @splat(.{}),

    fn get(self: *const Capture, item: anytype) ?structure.Value {
        return self.values[@backingInt(item)].value();
    }

    fn reset(self: *Capture) void {
        for (&self.values) |*slot| slot.reset();
    }

    fn deinit(self: *Capture, allocator: std.mem.Allocator) void {
        for (&self.values) |*slot| slot.deinit(allocator);
    }
};

fn markSource(accumulator: *structure.Accumulator, source: Source) void {
    switch (source) {
        .atom_site => accumulator.mark(.atom_site),
        .atom_site_anisotrop => accumulator.mark(.atom_site_anisotrop),
        .pdbx_unobs_or_zero_occ_residues => accumulator.mark(.pdbx_unobs_or_zero_occ_residues),
        .pdbx_unobs_or_zero_occ_atoms => accumulator.mark(.pdbx_unobs_or_zero_occ_atoms),
        else => {},
    }
}

/// Hand one captured row to the accumulator.
fn dispatch(accumulator: *structure.Accumulator, source: Source, row: *const Capture) structure.Error!void {
    switch (source) {
        .atom_site => try accumulator.addAtom(.{
            .model_num = row.get(AtomItem.pdbx_PDB_model_num),
            .alt_id = row.get(AtomItem.label_alt_id),
            .label_asym_id = row.get(AtomItem.label_asym_id),
            .auth_asym_id = row.get(AtomItem.auth_asym_id),
            .label_entity_id = row.get(AtomItem.label_entity_id),
            .label_seq_id = row.get(AtomItem.label_seq_id),
            .auth_seq_id = row.get(AtomItem.auth_seq_id),
            .ins_code = row.get(AtomItem.pdbx_PDB_ins_code),
            .label_atom_id = row.get(AtomItem.label_atom_id),
            .type_symbol = row.get(AtomItem.type_symbol),
            .occupancy = row.get(AtomItem.occupancy),
            .b_iso_or_equiv = row.get(AtomItem.B_iso_or_equiv),
        }),
        .atom_site_anisotrop => accumulator.addAnisotrop(),
        .entity => {
            const Item = Source.entity.Items();
            try accumulator.addEntity(.{ .id = row.get(Item.id), .type = row.get(Item.type) });
        },
        .struct_asym => {
            const Item = Source.struct_asym.Items();
            try accumulator.addStructAsym(.{ .id = row.get(Item.id), .entity_id = row.get(Item.entity_id) });
        },
        .entity_poly_seq => {
            const Item = Source.entity_poly_seq.Items();
            try accumulator.addPolySeq(.{ .entity_id = row.get(Item.entity_id), .num = row.get(Item.num) });
        },
        .pdbx_unobs_or_zero_occ_residues => try accumulator.addUnobservedResidue(unobservedRow(row)),
        .pdbx_unobs_or_zero_occ_atoms => try accumulator.addUnobservedAtom(unobservedRow(row)),
        .pdbx_struct_assembly => {
            const Item = Source.pdbx_struct_assembly.Items();
            try accumulator.addAssembly(.{
                .id = row.get(Item.id),
                .oligomeric_count = row.get(Item.oligomeric_count),
            });
        },
        .pdbx_struct_assembly_gen => {
            const Item = Source.pdbx_struct_assembly_gen.Items();
            try accumulator.addAssemblyGen(.{
                .assembly_id = row.get(Item.assembly_id),
                .oper_expression = row.get(Item.oper_expression),
                .asym_id_list = row.get(Item.asym_id_list),
            });
        },
    }
}

fn unobservedRow(row: *const Capture) structure.UnobservedRow {
    return .{
        .model_num = row.get(UnobservedItem.PDB_model_num),
        .label_asym_id = row.get(UnobservedItem.label_asym_id),
        .label_seq_id = row.get(UnobservedItem.label_seq_id),
        .auth_seq_id = row.get(UnobservedItem.auth_seq_id),
        .ins_code = row.get(UnobservedItem.PDB_ins_code),
        .occupancy_flag = row.get(UnobservedItem.occupancy_flag),
    };
}

/// The current loop. A loop holds one category; it is the category of its
/// first source header, and headers of any other category are not read.
const LoopContext = struct {
    allocator: std.mem.Allocator,
    source: ?Source = null,
    slots: std.ArrayListUnmanaged(?u8) = .empty,
    row: Capture = .{},

    fn deinit(self: *LoopContext) void {
        self.slots.deinit(self.allocator);
        self.row.deinit(self.allocator);
        self.* = undefined;
    }

    /// Returns the column projection, owned by the caller.
    fn configure(self: *LoopContext, headers: []const cif.Header) ![]bool {
        self.source = null;
        self.row.reset();
        try self.slots.resize(self.allocator, headers.len);
        const selected = try self.allocator.alloc(bool, headers.len);
        errdefer self.allocator.free(selected);
        for (headers) |header| {
            if (sourceOf(header.name)) |source| {
                self.source = source;
                break;
            }
        }
        for (headers, self.slots.items, selected) |header, *slot, *wanted| {
            slot.* = if (self.source) |source|
                if (sourceOf(header.name) == source) slotOf(source, header.name) else null
            else
                null;
            wanted.* = slot.* != null;
        }
        return selected;
    }

    fn acceptValue(self: *LoopContext, value: cif.LoopValue) !void {
        const slot = self.slots.items[value.column_index] orelse return;
        try self.row.values[slot].set(self.allocator, value.value);
    }
};

const source_count = @typeInfo(Source).@"enum".field_names.len;

const BlockBuilder = struct {
    allocator: std.mem.Allocator,
    name: ?[]u8,
    key: ?[]u8,
    extended_pdbid: ?[]u8,
    accumulator: ?structure.Accumulator,
    /// Scalar items form one row per source category, handed over when the
    /// block ends.
    scalar_rows: [source_count]Capture = @splat(.{}),
    scalar_sources: std.EnumSet(Source) = .empty,
    categories: ?category_rows.Collector,

    fn init(allocator: std.mem.Allocator, name: []const u8, options: Options) !BlockBuilder {
        const owned_name = try allocator.dupe(u8, name);
        errdefer allocator.free(owned_name);
        var ids: pdb_id.Ids = switch (options.layout) {
            .entry => try pdb_id.fromName(allocator, name),
            .chem => .{ .key = try allocator.dupe(u8, name), .extended = null },
        };
        errdefer ids.deinit(allocator);
        const key = ids.key;
        return .{
            .allocator = allocator,
            .name = owned_name,
            .key = key,
            .extended_pdbid = ids.extended,
            .accumulator = if (options.layout.summarizes()) structure.Accumulator.init(allocator) else null,
            .categories = if (options.categories) |selection|
                try category_rows.Collector.init(allocator, selection, key)
            else
                null,
        };
    }

    fn deinit(self: *BlockBuilder) void {
        if (self.categories) |*categories| categories.deinit();
        if (self.name) |name| self.allocator.free(name);
        if (self.key) |key| self.allocator.free(key);
        if (self.extended_pdbid) |extended| self.allocator.free(extended);
        for (&self.scalar_rows) |*row| row.deinit(self.allocator);
        if (self.accumulator) |*accumulator| accumulator.deinit();
        self.* = undefined;
    }

    fn acceptScalar(self: *BlockBuilder, item: cif.ScalarItem) !void {
        if (self.categories) |*categories| try categories.acceptScalar(item);
        const accumulator = &(self.accumulator orelse return);
        const source = sourceOf(item.name) orelse return;
        markSource(accumulator, source);
        self.scalar_sources.insert(source);
        const slot = slotOf(source, item.name) orelse return;
        try self.scalar_rows[@backingInt(source)].values[slot].set(self.allocator, item.value);
    }

    fn configureLoop(self: *BlockBuilder, loop: *LoopContext, headers: []const cif.Header) ![]bool {
        if (self.accumulator) |*accumulator| {
            const projection = try loop.configure(headers);
            if (loop.source) |source| markSource(accumulator, source);
            return projection;
        }
        loop.source = null;
        const projection = try self.allocator.alloc(bool, headers.len);
        @memset(projection, false);
        return projection;
    }

    fn finishRow(self: *BlockBuilder, loop: *LoopContext) structure.Error!void {
        const accumulator = &(self.accumulator orelse return);
        try dispatch(accumulator, loop.source orelse return, &loop.row);
    }

    fn finishScalars(self: *BlockBuilder) structure.Error!void {
        const accumulator = &(self.accumulator orelse return);
        var sources = self.scalar_sources.iterator();
        while (sources.next()) |source| try dispatch(accumulator, source, &self.scalar_rows[@backingInt(source)]);
    }

    fn finish(self: *BlockBuilder) !BlockResult {
        var summary: ?structure.Result = if (self.accumulator) |*accumulator| try accumulator.finish() else null;
        errdefer if (summary) |*owned| owned.deinit();
        var categories = if (self.categories) |*collector|
            try collector.finish()
        else
            category_rows.BlockRows.empty(self.allocator);
        errdefer categories.deinit();
        const name = self.name.?;
        self.name = null;
        const key = self.key.?;
        self.key = null;
        const extended_pdbid = self.extended_pdbid;
        self.extended_pdbid = null;
        return .{
            .allocator = self.allocator,
            .name = name,
            .key = key,
            .extended_pdbid = extended_pdbid,
            .summary = summary,
            .categories = categories,
        };
    }

    fn summaryDiagnostic(self: *const BlockBuilder, source: []const u8) Outcome {
        const diagnostic = self.accumulator.?.diagnostic().?;
        return .{ .summary_diagnostic = .{
            .code = diagnostic.code,
            .source = source,
            .location = diagnostic.location,
            .message = diagnostic.message(),
        } };
    }
};

/// Parse one or more data blocks from a plain CIF reader. The source name is
/// borrowed by diagnostic outcomes; successful results own everything they
/// retain.
pub fn ingestReader(
    allocator: std.mem.Allocator,
    reader: *std.Io.Reader,
    source: []const u8,
) Error!Outcome {
    return ingestReaderWithOptions(allocator, reader, source, .{});
}

pub fn ingestReaderWithOptions(
    allocator: std.mem.Allocator,
    reader: *std.Io.Reader,
    source: []const u8,
    options: Options,
) Error!Outcome {
    var parser = cif.Parser.init(allocator, reader, source);
    defer parser.deinit();

    var completed: std.ArrayListUnmanaged(BlockResult) = .empty;
    defer {
        for (completed.items) |*block| block.deinit();
        completed.deinit(allocator);
    }
    var current: ?BlockBuilder = null;
    defer if (current) |*block| block.deinit();
    var loop: LoopContext = .{ .allocator = allocator };
    defer loop.deinit();
    var components: ?molecule.Collector = if (options.layout == .chem) .init(allocator) else null;
    defer if (components) |*collector| collector.deinit();

    while (true) {
        const maybe_event = parser.next() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ReadFailed => return error.ReadFailed,
            error.ParseFailed => return .{ .parser_diagnostic = parser.diagnostic().? },
        };
        const event = maybe_event orelse break;
        switch (event) {
            .block_start => |block| {
                std.debug.assert(current == null);
                current = try BlockBuilder.init(allocator, block.bytes, options);
                if (components) |*collector| collector.reset();
            },
            .scalar_item => |item| {
                try current.?.acceptScalar(item);
                if (components) |*collector| try collector.acceptScalar(item);
            },
            .loop_start => |start| {
                const projection = try current.?.configureLoop(&loop, start.headers);
                defer allocator.free(projection);
                if (current.?.categories) |*categories| {
                    try categories.configureLoop(start.headers, projection);
                }
                if (components) |*collector| try collector.configureLoop(start.headers, projection);
                parser.setProjection(projection) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.InvalidProjectionWidth, error.ProjectionLocked => unreachable,
                };
            },
            .loop_value => |value| {
                if (loop.source != null) try loop.acceptValue(value);
                if (current.?.categories) |*categories| try categories.acceptLoopValue(value);
                if (components) |*collector| try collector.acceptLoopValue(value);
            },
            .loop_row_end => current.?.finishRow(&loop) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidInteger, error.InvalidAltlocId, error.InvalidAsymId, error.InvalidFloat => {
                    return current.?.summaryDiagnostic(source);
                },
            },
            .loop_end => loop.source = null,
            .block_end => {
                current.?.finishScalars() catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.InvalidInteger, error.InvalidAltlocId, error.InvalidAsymId, error.InvalidFloat => {
                        return current.?.summaryDiagnostic(source);
                    },
                };
                var block = current orelse unreachable;
                current = null;
                defer block.deinit();
                var result = try block.finish();
                errdefer result.deinit();
                if (components) |*collector| result.molecule = try collector.finish(allocator);
                try completed.append(allocator, result);
            },
            .document_end => break,
        }
    }

    return .{ .results = .{
        .allocator = allocator,
        .blocks = try completed.toOwnedSlice(allocator),
    } };
}

fn expectResults(outcome: Outcome) !Results {
    return switch (outcome) {
        .results => |results| results,
        else => error.TestUnexpectedResult,
    };
}

fn ingestFixture(path: []const u8) !Results {
    const input = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, std.testing.allocator, .limited(64 * 1024));
    defer std.testing.allocator.free(input);
    var reader = std.Io.Reader.fixed(input);
    return expectResults(try ingestReader(std.testing.allocator, &reader, path));
}

test "scalar entity and struct_asym items form one row each" {
    const input =
        \\data_scalar
        \\_entry.id SCALAR
        \\_entity.id 9
        \\_entity.type water
        \\_entity.pdbx_description ?
        \\_struct_asym.id A
        \\_struct_asym.entity_id 9
        \\
    ;
    var reader = std.Io.Reader.fixed(input);
    var results = try expectResults(try ingestReader(std.testing.allocator, &reader, "scalar.cif"));
    defer results.deinit();

    // The parser and tokenizer have already been destroyed. Further reader
    // activity cannot change retained results.
    _ = reader.discardRemaining() catch {};
    const block = &results.blocks[0];
    try std.testing.expectEqualStrings("scalar", block.name);
    const summary = block.summary.?;
    try std.testing.expectEqual(null, summary.entry);
    try std.testing.expectEqual(1, summary.entities.len);
    try std.testing.expectEqualStrings("water", summary.entities[0].type.?);
    try std.testing.expectEqual(@as(u64, 1), summary.entities[0].chain_count);
    try std.testing.expectEqual(1, summary.chains.len);
    try std.testing.expectEqualStrings("9", summary.chains[0].entity_id.?);
}

test "struct_asym rows are joined to entity rows at block end" {
    // The entity loop follows the rows that refer to it.
    const input =
        \\data_joined
        \\loop_
        \\_struct_asym.id
        \\_struct_asym.entity_id
        \\_struct_asym.details
        \\A 1 ?
        \\B 1 .
        \\C 2 .
        \\D ? .
        \\loop_
        \\_entity.id
        \\_entity.type
        \\1 polymer
        \\2 water
        \\
    ;
    var reader = std.Io.Reader.fixed(input);
    var results = try expectResults(try ingestReader(std.testing.allocator, &reader, "joined.cif"));
    defer results.deinit();

    const summary = results.blocks[0].summary.?;
    try std.testing.expectEqual(4, summary.chains.len);
    try std.testing.expectEqual(null, summary.chains[3].entity_id);
    try std.testing.expectEqual(@as(u64, 2), summary.entities[0].chain_count);
    try std.testing.expectEqual(@as(u64, 0), summary.entities[0].observed_chain_count);
    try std.testing.expectEqual(@as(u64, 1), summary.entities[1].chain_count);
}

test "synthetic atom_site rows give the entry counts" {
    var results = try ingestFixture("tests/fixtures/synthetic/valid/atom_summary.cif");
    defer results.deinit();

    const entry = results.blocks[0].summary.?.entry.?;
    try std.testing.expectEqual(@as(u64, 6), entry.row_count);
    try std.testing.expectEqual(@as(?u64, 2), entry.model_count);
    try std.testing.expectEqual(@as(u64, 3), entry.altloc_id_count);
    try std.testing.expectEqual(@as(u64, 4), entry.altloc_row_count);
    try std.testing.expectEqual(null, entry.anisotrop_row_count);
    // Without label_asym_id there are no chains.
    try std.testing.expectEqual(0, results.blocks[0].summary.?.chains.len);
}

test "atom_site identity items give chains and elements" {
    var results = try ingestFixture("tests/fixtures/synthetic/valid/atom_identity_summary.cif");
    defer results.deinit();

    const summary = results.blocks[0].summary.?;
    // The values of `tests/fixtures/synthetic/expected/valid.json`.
    const Want = struct { []const u8, []const u8, u64, u64, u64 };
    const want = [_]Want{ .{ "A", "X", 2, 1, 1 }, .{ "B", "X", 1, 0, 1 }, .{ "C", "Y", 2, 2, 2 } };
    try std.testing.expectEqual(want.len, summary.chains.len);
    for (want, summary.chains) |expected, chain| {
        try std.testing.expectEqualStrings(expected[0], chain.label_asym_id);
        try std.testing.expectEqualStrings(expected[1], chain.auth_asym_id.?);
        try std.testing.expectEqual(expected[2], chain.atom_count);
        try std.testing.expectEqual(expected[3], chain.heavy_atom_count);
        // Rows 4 and 5 differ only in insertion code, so chain C has two.
        try std.testing.expectEqual(expected[4], chain.residue_count);
    }
    try std.testing.expectEqual(5, summary.elements.len);
    try std.testing.expectEqualStrings("FE", summary.elements[2].type_symbol);
}

test "scalar atom_site form contributes one row" {
    const input =
        \\data_scalar_atom
        \\_atom_site.id 1
        \\_atom_site.pdbx_PDB_model_num 7
        \\_atom_site.label_alt_id A
        \\_atom_site.occupancy 0.75
        \\_atom_site.B_iso_or_equiv 12.5
        \\_atom_site.type_symbol D
        \\_atom_site.label_asym_id L
        \\_atom_site.auth_asym_id A
        \\_atom_site.label_seq_id 4
        \\
    ;
    var reader = std.Io.Reader.fixed(input);
    var results = try expectResults(try ingestReader(std.testing.allocator, &reader, "scalar_atom.cif"));
    defer results.deinit();

    const summary = results.blocks[0].summary.?;
    try std.testing.expectEqual(@as(u64, 1), summary.entry.?.row_count);
    try std.testing.expectEqual(@as(?u64, 1), summary.entry.?.model_count);
    const chain = summary.chains[0];
    try std.testing.expectEqualStrings("A", chain.auth_asym_id.?);
    try std.testing.expectEqual(@as(u64, 1), chain.altloc_atom_count);
    try std.testing.expectEqual(@as(u64, 1), chain.partial_occupancy_atom_count);
    try std.testing.expectEqual(@as(?f64, 12.5), chain.b_iso_mean);
    try std.testing.expectEqual(@as(u64, 0), chain.heavy_atom_count);
    try std.testing.expectEqual(@as(?i64, 4), chain.label_seq_id_max);
}

test "unobserved declarations and anisotropic rows are read by item name" {
    const input =
        \\data_unobserved
        \\loop_
        \\_struct_asym.id
        \\_struct_asym.entity_id
        \\A 1
        \\loop_
        \\_atom_site.id
        \\_atom_site.label_asym_id
        \\_atom_site.label_seq_id
        \\_atom_site.pdbx_PDB_model_num
        \\1 A 1 1
        \\loop_
        \\_atom_site_anisotrop.id
        \\_atom_site_anisotrop.U[1][1]
        \\1 0.1
        \\loop_
        \\_pdbx_unobs_or_zero_occ_residues.id
        \\_pdbx_unobs_or_zero_occ_residues.PDB_model_num
        \\_pdbx_unobs_or_zero_occ_residues.occupancy_flag
        \\_pdbx_unobs_or_zero_occ_residues.label_asym_id
        \\_pdbx_unobs_or_zero_occ_residues.label_seq_id
        \\1 1 1 A 2
        \\2 1 1 A 3
        \\3 2 1 A 3
        \\4 1 0 A 4
        \\loop_
        \\_pdbx_unobs_or_zero_occ_atoms.id
        \\_pdbx_unobs_or_zero_occ_atoms.PDB_model_num
        \\_pdbx_unobs_or_zero_occ_atoms.occupancy_flag
        \\_pdbx_unobs_or_zero_occ_atoms.label_asym_id
        \\_pdbx_unobs_or_zero_occ_atoms.label_seq_id
        \\1 1 1 A 1
        \\2 1 1 A 1
        \\
    ;
    var reader = std.Io.Reader.fixed(input);
    var results = try expectResults(try ingestReader(std.testing.allocator, &reader, "unobserved.cif"));
    defer results.deinit();

    const summary = results.blocks[0].summary.?;
    try std.testing.expectEqual(@as(?u64, 1), summary.entry.?.anisotrop_row_count);
    const chain = summary.chains[0];
    try std.testing.expectEqual(@as(?u64, 2), chain.unobserved_residue_count);
    try std.testing.expectEqual(@as(?u64, 1), chain.zero_occupancy_residue_count);
    try std.testing.expectEqual(@as(?u64, 1), chain.incomplete_residue_count);
}

test "entity and assembly fixture expands generation rows" {
    var results = try ingestFixture("tests/fixtures/synthetic/valid/metadata_composition_assembly.cif");
    defer results.deinit();

    const summary = results.blocks[0].summary.?;
    try std.testing.expectEqual(4, summary.entities.len);
    try std.testing.expectEqual(@as(?u64, 3), summary.entities[0].sequence_length);
    try std.testing.expectEqual(@as(?u64, 0), summary.entities[0].microheterogeneous_position_count);
    try std.testing.expectEqual(@as(u64, 2), summary.entities[0].chain_count);
    try std.testing.expectEqual(2, summary.assemblies.len);
    const first = summary.assemblies[0];
    try std.testing.expectEqual(@as(?i64, 2), first.oligomeric_count);
    // (1-2)(3,4) is four operations on A, B, and L, and 1 is one on W.
    try std.testing.expectEqual(@as(?u64, 13), first.chain_count);
    try std.testing.expectEqual(@as(?u64, 8), first.polymer_chain_count);
    try std.testing.expectEqual(@as(?u64, 0), first.atom_count);
    try std.testing.expectEqual(3, first.entities.len);
    try std.testing.expectEqual(@as(u64, 8), first.entities[0].copy_count);
    try std.testing.expectEqual(@as(u64, 4), first.entities[1].copy_count);
    try std.testing.expectEqual(@as(u64, 1), first.entities[2].copy_count);
    try std.testing.expectEqual(@as(?u64, 1), summary.assemblies[1].chain_count);
    try std.testing.expectEqual(@as(?u64, 0), summary.assemblies[1].polymer_chain_count);
}

test "multiple blocks return independent owned results" {
    const input = "data_one\n_entity.id 1\n_entity.type polymer\ndata_two\n_entity.id 1\n_entity.type water\n";
    var reader = std.Io.Reader.fixed(input);
    var results = try expectResults(try ingestReader(std.testing.allocator, &reader, "blocks.cif"));
    defer results.deinit();

    try std.testing.expectEqual(2, results.blocks.len);
    try std.testing.expectEqualStrings("one", results.blocks[0].name);
    try std.testing.expectEqualStrings("two", results.blocks[1].name);
    try std.testing.expectEqualStrings("polymer", results.blocks[0].summary.?.entities[0].type.?);
    try std.testing.expectEqualStrings("water", results.blocks[1].summary.?.entities[0].type.?);
}

test "an extended block name is keyed by its four-character ID, which category tuples carry" {
    var selection = Selection.none;
    try selection.add("entry");
    var reader = std.Io.Reader.fixed("data_pdb_00001crn\n_entry.id pdb_00001crn\ndata_1UBQ\n_entry.id 1UBQ\n");
    var results = try expectResults(try ingestReaderWithOptions(
        std.testing.allocator,
        &reader,
        "beta.cif",
        .{ .categories = &selection },
    ));
    defer results.deinit();

    try std.testing.expectEqualStrings("pdb_00001crn", results.blocks[0].name);
    try std.testing.expectEqualStrings("1crn", results.blocks[0].key);
    try std.testing.expectEqualStrings("pdb_00001crn", results.blocks[0].extended_pdbid.?);
    try std.testing.expectEqualStrings("1ubq", results.blocks[1].key);
    try std.testing.expectEqualStrings("pdb_00001ubq", results.blocks[1].extended_pdbid.?);

    var rows = results.blocks[0].categories.tables[0].reader();
    _ = rows.nextRow().?;
    try std.testing.expectEqualStrings("1crn", rows.nextField().?);
    // The item value is stored as written.
    try std.testing.expectEqualStrings("pdb_00001crn", rows.nextField().?);
}

test "the block key lower-cases ASCII letters only in the entry layout and category tuples carry it" {
    // `\xc3\x89` is U+00C9; its lower-case form would be `\xc3\xa9`.
    const input = "data_1AbC_Z9\xc3\x89\n_entity.id 1\nloop_\n_struct_asym.id\nA\nB\n";
    var selection = Selection.none;
    try selection.add("entity");
    try selection.add("struct_asym");
    var reader = std.Io.Reader.fixed(input);
    var results = try expectResults(try ingestReaderWithOptions(
        std.testing.allocator,
        &reader,
        "case.cif",
        .{ .categories = &selection },
    ));
    defer results.deinit();

    const block = &results.blocks[0];
    try std.testing.expectEqualStrings("1AbC_Z9\xc3\x89", block.name);
    try std.testing.expectEqualStrings("1abc_z9\xc3\x89", block.key);
    try std.testing.expect(block.extended_pdbid == null);

    try std.testing.expectEqual(@as(usize, 2), block.categories.tables.len);
    for (block.categories.tables) |*table| {
        var rows = table.reader();
        var row_count: u64 = 0;
        while (rows.nextRow()) |field_count| : (row_count += 1) {
            try std.testing.expectEqualStrings(block.key, rows.nextField().?);
            for (1..field_count) |_| _ = rows.nextField();
        }
        try std.testing.expectEqual(table.row_count, row_count);
    }
    // The summaries read the same rows the collector does.
    try std.testing.expectEqual(2, block.summary.?.chains.len);

    // Without a selection the key is still computed.
    var plain_reader = std.Io.Reader.fixed("data_UPPER\n_entity.id 1\n");
    var plain = try expectResults(try ingestReader(std.testing.allocator, &plain_reader, "plain.cif"));
    defer plain.deinit();
    try std.testing.expectEqualStrings("UPPER", plain.blocks[0].name);
    try std.testing.expectEqualStrings("upper", plain.blocks[0].key);

    // The chem layout keeps the name as written.
    var chem_reader = std.Io.Reader.fixed("data_PRDCC_000001\n_chem_comp.id PRD_000001\n");
    var chem = try expectResults(try ingestReaderWithOptions(
        std.testing.allocator,
        &chem_reader,
        "chem.cif",
        .{ .categories = &selection, .layout = .chem },
    ));
    defer chem.deinit();
    try std.testing.expectEqualStrings("PRDCC_000001", chem.blocks[0].key);
}

test "the chem layout collects categories without summarizing" {
    // An `atom_site` value the summary would reject is left alone in the
    // chem layout.
    const input = "data_00A\n_entity.id 1\nloop_\n_atom_site.id\n_atom_site.pdbx_PDB_model_num\n1 not-a-number\n" ++
        "loop_\n_chem_comp_atom.comp_id\n_chem_comp_atom.atom_id\n00A C1\n00A C2\n";
    var selection = Selection.none;
    try selection.add("chem_comp_atom");

    var entry_reader = std.Io.Reader.fixed(input);
    const entry = try ingestReaderWithOptions(std.testing.allocator, &entry_reader, "e.cif", .{ .categories = &selection });
    try std.testing.expect(entry == .summary_diagnostic);

    var chem_reader = std.Io.Reader.fixed(input);
    var chem = try expectResults(try ingestReaderWithOptions(
        std.testing.allocator,
        &chem_reader,
        "c.cif",
        .{ .categories = &selection, .layout = .chem },
    ));
    defer chem.deinit();
    const block = &chem.blocks[0];
    try std.testing.expectEqual(null, block.summary);
    // The molecule is built whether or not its categories are selected.
    try std.testing.expectEqualStrings("no chem_comp_atom.type_symbol", block.molecule.?.failure.?);
    try std.testing.expectEqual(@as(usize, 1), block.categories.tables.len);
    try std.testing.expectEqual(@as(u64, 2), block.categories.tables[0].row_count);
}

test "parser and typed summary diagnostics have distinct outcome tags" {
    var bad_parse_reader = std.Io.Reader.fixed("data_bad\n_entry.id\n");
    const parse_outcome = try ingestReader(std.testing.allocator, &bad_parse_reader, "parse.cif");
    switch (parse_outcome) {
        .parser_diagnostic => |diagnostic| {
            try std.testing.expectEqual(cif.DiagnosticCode.scalar_missing_value, diagnostic.code);
            try std.testing.expectEqualStrings("parse.cif", diagnostic.source);
        },
        else => return error.TestUnexpectedResult,
    }

    const typed_input =
        \\data_bad
        \\loop_
        \\_atom_site.id
        \\_atom_site.pdbx_PDB_model_num
        \\_atom_site.label_alt_id
        \\1 not-an-integer .
        \\
    ;
    var typed_reader = std.Io.Reader.fixed(typed_input);
    const typed_outcome = try ingestReader(std.testing.allocator, &typed_reader, "typed.cif");
    switch (typed_outcome) {
        .summary_diagnostic => |diagnostic| {
            try std.testing.expectEqual(structure.DiagnosticCode.invalid_integer, diagnostic.code);
            try std.testing.expectEqualStrings("typed.cif", diagnostic.source);
            try std.testing.expectEqualStrings("model number must be a valid integer", diagnostic.message);
            try std.testing.expectEqual(cif.Location{ .byte_offset = 85, .line = 6, .column = 3 }, diagnostic.location.?);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "summary diagnostic fixtures preserve field and location" {
    const Case = struct {
        path: []const u8,
        code: structure.DiagnosticCode,
        line: usize,
        column: usize,
    };
    const cases = [_]Case{
        .{ .path = "tests/fixtures/synthetic/invalid/invalid_occupancy.cif", .code = .invalid_occupancy, .line = 5, .column = 3 },
        .{ .path = "tests/fixtures/synthetic/invalid/invalid_b_iso_or_equiv.cif", .code = .invalid_b_iso_or_equiv, .line = 5, .column = 3 },
        .{ .path = "tests/fixtures/synthetic/invalid/invalid_model_number.cif", .code = .invalid_integer, .line = 6, .column = 3 },
        .{ .path = "tests/fixtures/synthetic/invalid/empty_altloc.cif", .code = .invalid_altloc_id, .line = 6, .column = 5 },
    };
    for (cases) |case| {
        const input = try std.Io.Dir.cwd().readFileAlloc(
            std.testing.io,
            case.path,
            std.testing.allocator,
            .limited(16 * 1024),
        );
        defer std.testing.allocator.free(input);
        var reader = std.Io.Reader.fixed(input);
        const outcome = try ingestReader(std.testing.allocator, &reader, case.path);
        switch (outcome) {
            .summary_diagnostic => |diagnostic| {
                try std.testing.expectEqual(case.code, diagnostic.code);
                try std.testing.expectEqualStrings(case.path, diagnostic.source);
                try std.testing.expectEqual(case.line, diagnostic.location.?.line);
                try std.testing.expectEqual(case.column, diagnostic.location.?.column);
            },
            else => return error.TestUnexpectedResult,
        }
    }
}
