//! Provisional pull-based structural parser for the initial PDBx/mmCIF subset.
//!
//! Event text is borrowed. Block names and row values remain valid until the
//! next `Parser.next` call. Scalar item names are copied by the parser for that
//! same lifetime. Loop headers remain valid through the `loop_end` event.

const std = @import("std");
const tokenizer = @import("tokenizer.zig");

pub const Location = tokenizer.Location;
pub const ValueState = tokenizer.ValueState;
pub const ValueForm = tokenizer.ValueForm;

pub const DiagnosticCode = enum {
    scalar_missing_value,
    loop_missing_header,
    incomplete_loop_row,
    unterminated_quoted_value,
    unterminated_multiline_value,
    invalid_multiline_delimiter,
    unsupported_save_frame,
    unsupported_global_block,
    unsupported_stop,
    expected_data_block,
    empty_data_block_name,
    duplicate_data_block_name,
    unexpected_value,
};

pub const Diagnostic = struct {
    code: DiagnosticCode,
    source: []const u8,
    location: Location,
    message: []const u8,
};

pub const Text = struct {
    bytes: []const u8,
    location: Location,
};

pub const Value = struct {
    state: ValueState,
    text: []const u8,
    form: ?ValueForm,
    location: Location,
};

pub const Header = struct {
    name: []const u8,
    location: Location,
};

pub const ScalarItem = struct {
    name: []const u8,
    name_location: Location,
    value: Value,
};

pub const LoopStart = struct {
    headers: []const Header,
    location: Location,
};

pub const LoopValue = struct {
    column_index: usize,
    value: Value,
};

pub const Event = union(enum) {
    block_start: Text,
    scalar_item: ScalarItem,
    loop_start: LoopStart,
    loop_value: LoopValue,
    loop_row_end: void,
    loop_end: void,
    block_end: void,
    document_end: void,
};

pub const Error = error{ OutOfMemory, ReadFailed, ParseFailed };
pub const ProjectionError = error{ InvalidProjectionWidth, ProjectionLocked } || std.mem.Allocator.Error;

const State = enum {
    outside_block,
    in_block,
    loop_values,
    ended,
    failed,
};

pub const Parser = struct {
    allocator: std.mem.Allocator,
    tokenizer: tokenizer.Tokenizer,
    source: []const u8,
    state: State = .outside_block,
    diagnostic_value: ?Diagnostic = null,
    pending_token: ?tokenizer.Token = null,
    eof_seen: bool = false,

    scalar_name: ?[]u8 = null,
    scalar_name_location: Location = undefined,

    loop_location: Location = undefined,
    headers: std.ArrayListUnmanaged(Header) = .empty,
    projection: std.ArrayListUnmanaged(bool) = .empty,
    loop_column: usize = 0,
    loop_has_values: bool = false,
    row_end_pending: bool = false,
    clear_loop_pending: bool = false,

    /// ASCII-lowercased names of every data block opened so far. CIF block
    /// codes are case-insensitive and must be unique within one input.
    block_names: std.StringHashMapUnmanaged(void) = .empty,

    /// `source` is borrowed and must outlive the parser because diagnostics
    /// reference it directly.
    pub fn init(
        allocator: std.mem.Allocator,
        reader: *std.Io.Reader,
        source: []const u8,
    ) Parser {
        return .{
            .allocator = allocator,
            .tokenizer = tokenizer.Tokenizer.init(allocator, reader),
            .source = source,
        };
    }

    pub fn deinit(self: *Parser) void {
        var block_names = self.block_names.keyIterator();
        while (block_names.next()) |name| self.allocator.free(name.*);
        self.block_names.deinit(self.allocator);
        self.freeScalarName();
        self.clearLoop();
        self.headers.deinit(self.allocator);
        self.projection.deinit(self.allocator);
        self.tokenizer.deinit();
        self.* = undefined;
    }

    pub fn diagnostic(self: *const Parser) ?Diagnostic {
        return self.diagnostic_value;
    }

    /// Select loop columns after receiving `loop_start` and before consuming
    /// the first row. An omitted projection emits every column. The selection
    /// is copied and remains fixed for the current loop.
    pub fn setProjection(self: *Parser, selected: []const bool) ProjectionError!void {
        if (self.state != .loop_values or self.loop_has_values) {
            return error.ProjectionLocked;
        }
        if (selected.len != self.headers.items.len) {
            return error.InvalidProjectionWidth;
        }
        // Reserve before changing the active selection so allocation failure
        // leaves the previous projection intact.
        try self.projection.ensureTotalCapacity(self.allocator, selected.len);
        self.projection.clearRetainingCapacity();
        self.projection.appendSliceAssumeCapacity(selected);
    }

    /// Return the next structural event, or null after `document_end`.
    pub fn next(self: *Parser) Error!?Event {
        self.freeScalarName();
        if (self.clear_loop_pending) {
            self.clearLoop();
            self.clear_loop_pending = false;
        }

        while (true) {
            if (self.row_end_pending) {
                self.row_end_pending = false;
                return .{ .loop_row_end = {} };
            }

            switch (self.state) {
                .ended => return null,
                .failed => return error.ParseFailed,
                .outside_block => {
                    const token = try self.takeToken() orelse {
                        self.state = .ended;
                        return .{ .document_end = {} };
                    };
                    switch (token.kind) {
                        .data_block => {
                            if (token.text.len == 0) return self.fail(
                                .empty_data_block_name,
                                token.location,
                                "data block name must not be empty",
                            );
                            if (!try self.recordBlockName(token.text)) return self.fail(
                                .duplicate_data_block_name,
                                token.location,
                                "data block name is already used in this input",
                            );
                            self.state = .in_block;
                            return .{ .block_start = .{
                                .bytes = token.text,
                                .location = token.location,
                            } };
                        },
                        .unsupported_keyword => return self.failUnsupported(token),
                        else => return self.fail(
                            .expected_data_block,
                            token.location,
                            "content must begin with a data_ block",
                        ),
                    }
                },
                .in_block => {
                    const token = try self.takeToken() orelse {
                        self.state = .outside_block;
                        return .{ .block_end = {} };
                    };
                    switch (token.kind) {
                        .data_block => {
                            self.pending_token = token;
                            self.state = .outside_block;
                            return .{ .block_end = {} };
                        },
                        .item_name => return try self.parseScalar(token),
                        .loop => return try self.beginLoop(token),
                        .unsupported_keyword => return self.failUnsupported(token),
                        .value => return self.fail(
                            .unexpected_value,
                            token.location,
                            "value is not associated with an item or loop",
                        ),
                    }
                },
                .loop_values => {
                    const token = try self.takeToken() orelse {
                        if (self.loop_column != 0) {
                            return self.fail(
                                .incomplete_loop_row,
                                self.tokenizer.position,
                                "final loop row has fewer values than headers",
                            );
                        }
                        self.state = .in_block;
                        self.clear_loop_pending = true;
                        return .{ .loop_end = {} };
                    };

                    if (token.kind != .value) {
                        if (self.loop_column != 0) {
                            return self.fail(
                                .incomplete_loop_row,
                                token.location,
                                "final loop row has fewer values than headers",
                            );
                        }
                        self.pending_token = token;
                        self.state = .in_block;
                        self.clear_loop_pending = true;
                        return .{ .loop_end = {} };
                    }

                    self.loop_has_values = true;
                    const column_index = self.loop_column;
                    self.loop_column += 1;
                    if (self.loop_column == self.headers.items.len) {
                        self.loop_column = 0;
                        self.row_end_pending = true;
                    }

                    if (self.projection.items.len == 0 or self.projection.items[column_index]) {
                        return .{ .loop_value = .{
                            .column_index = column_index,
                            .value = valueFromToken(token),
                        } };
                    }
                    // Rejected columns are still tokenized and counted, but no
                    // value event is emitted.
                    continue;
                },
            }
        }
    }

    fn parseScalar(self: *Parser, name_token: tokenizer.Token) Error!Event {
        self.scalar_name = try self.allocator.dupe(u8, name_token.text);
        self.scalar_name_location = name_token.location;

        const value_token = try self.takeToken() orelse return self.fail(
            .scalar_missing_value,
            self.tokenizer.position,
            "scalar item is missing a value",
        );
        if (value_token.kind != .value) {
            return self.fail(
                .scalar_missing_value,
                value_token.location,
                "scalar item is missing a value",
            );
        }

        return .{ .scalar_item = .{
            .name = self.scalar_name.?,
            .name_location = self.scalar_name_location,
            .value = valueFromToken(value_token),
        } };
    }

    fn beginLoop(self: *Parser, loop_token: tokenizer.Token) Error!Event {
        self.clearLoop();
        self.loop_location = loop_token.location;

        while (true) {
            const token = try self.takeToken() orelse {
                if (self.headers.items.len == 0) {
                    return self.fail(
                        .loop_missing_header,
                        self.tokenizer.position,
                        "loop_ must be followed by at least one item name",
                    );
                }
                self.state = .loop_values;
                return .{ .loop_start = .{
                    .headers = self.headers.items,
                    .location = self.loop_location,
                } };
            };

            if (token.kind != .item_name) {
                if (self.headers.items.len == 0) {
                    return self.fail(
                        .loop_missing_header,
                        token.location,
                        "loop_ must be followed by at least one item name",
                    );
                }
                self.pending_token = token;
                self.state = .loop_values;
                return .{ .loop_start = .{
                    .headers = self.headers.items,
                    .location = self.loop_location,
                } };
            }

            const name = try self.allocator.dupe(u8, token.text);
            errdefer self.allocator.free(name);
            try self.headers.append(self.allocator, .{
                .name = name,
                .location = token.location,
            });
        }
    }

    fn takeToken(self: *Parser) Error!?tokenizer.Token {
        if (self.pending_token) |token| {
            self.pending_token = null;
            return token;
        }
        if (self.eof_seen) return null;

        const token = self.tokenizer.next() catch |err| switch (err) {
            error.UnterminatedQuotedValue => return self.fail(
                .unterminated_quoted_value,
                self.tokenizer.errorLocation().?,
                "quoted value is not terminated",
            ),
            error.UnterminatedMultilineValue => return self.fail(
                .unterminated_multiline_value,
                self.tokenizer.errorLocation().?,
                "multiline value is not terminated",
            ),
            error.InvalidMultilineDelimiter => return self.fail(
                .invalid_multiline_delimiter,
                self.tokenizer.errorLocation().?,
                "semicolon must not begin a multiline content line",
            ),
            error.OutOfMemory => return error.OutOfMemory,
            error.ReadFailed => return error.ReadFailed,
        };
        return token orelse {
            self.eof_seen = true;
            return null;
        };
    }

    fn failUnsupported(self: *Parser, token: tokenizer.Token) Error {
        if (std.ascii.startsWithIgnoreCase(token.text, "save_")) {
            return self.fail(
                .unsupported_save_frame,
                token.location,
                "save frames are not supported",
            );
        }
        if (std.ascii.eqlIgnoreCase(token.text, "global_")) {
            return self.fail(
                .unsupported_global_block,
                token.location,
                "global_ blocks are not supported",
            );
        }
        return self.fail(
            .unsupported_stop,
            token.location,
            "stop_ is not supported",
        );
    }

    fn fail(
        self: *Parser,
        code: DiagnosticCode,
        location: Location,
        message: []const u8,
    ) Error {
        self.diagnostic_value = .{
            .code = code,
            .source = self.source,
            .location = location,
            .message = message,
        };
        self.state = .failed;
        return error.ParseFailed;
    }

    /// Returns false when the name, compared ASCII case-insensitively, was
    /// already opened in this input.
    fn recordBlockName(self: *Parser, name: []const u8) std.mem.Allocator.Error!bool {
        const key = try std.ascii.allocLowerString(self.allocator, name);
        errdefer self.allocator.free(key);
        const entry = try self.block_names.getOrPut(self.allocator, key);
        if (entry.found_existing) {
            self.allocator.free(key);
            return false;
        }
        return true;
    }

    fn freeScalarName(self: *Parser) void {
        if (self.scalar_name) |name| self.allocator.free(name);
        self.scalar_name = null;
    }

    fn clearLoop(self: *Parser) void {
        for (self.headers.items) |header| self.allocator.free(header.name);
        self.headers.clearRetainingCapacity();
        self.projection.clearRetainingCapacity();
        self.loop_column = 0;
        self.loop_has_values = false;
        self.row_end_pending = false;
    }
};

fn valueFromToken(token: tokenizer.Token) Value {
    return .{
        .state = token.value_state.?,
        .text = token.text,
        .form = token.value_form,
        .location = token.location,
    };
}

fn expectVoidEvent(parser: *Parser, expected: std.meta.Tag(Event)) !void {
    const event = (try parser.next()) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(expected, std.meta.activeTag(event));
}

fn expectDiagnostic(
    input: []const u8,
    source: []const u8,
    code: DiagnosticCode,
    location: Location,
    message: []const u8,
) !void {
    var reader = std.Io.Reader.fixed(input);
    var parser = Parser.init(std.testing.allocator, &reader, source);
    defer parser.deinit();

    while (true) {
        _ = parser.next() catch |err| {
            try std.testing.expectEqual(error.ParseFailed, err);
            const diagnostic = parser.diagnostic().?;
            try std.testing.expectEqual(code, diagnostic.code);
            try std.testing.expectEqual(location, diagnostic.location);
            try std.testing.expectEqualStrings(source, diagnostic.source);
            try std.testing.expectEqualStrings(message, diagnostic.message);
            return;
        } orelse return error.TestUnexpectedResult;
    }
}

test "scalar events preserve decoded text and all value states" {
    const input =
        \\data_scalars
        \\_entry.id SYNTHETIC
        \\_test.single 'single quoted value'
        \\_test.not_applicable .
        \\_test.unknown ?
        \\_test.multiline
        \\;first line
        \\second line
        \\;
        \\
    ;
    var reader = std.Io.Reader.fixed(input);
    var parser = Parser.init(std.testing.allocator, &reader, "scalars.cif");
    defer parser.deinit();

    const block = (try parser.next()).?.block_start;
    try std.testing.expectEqualStrings("scalars", block.bytes);

    const entry = (try parser.next()).?.scalar_item;
    try std.testing.expectEqualStrings("_entry.id", entry.name);
    try std.testing.expectEqualStrings("SYNTHETIC", entry.value.text);
    try std.testing.expectEqual(.present, entry.value.state);

    const quoted = (try parser.next()).?.scalar_item;
    try std.testing.expectEqualStrings("single quoted value", quoted.value.text);
    try std.testing.expectEqual(.single_quoted, quoted.value.form.?);

    const not_applicable = (try parser.next()).?.scalar_item;
    try std.testing.expectEqual(.not_applicable, not_applicable.value.state);
    const unknown = (try parser.next()).?.scalar_item;
    try std.testing.expectEqual(.unknown, unknown.value.state);
    const multiline = (try parser.next()).?.scalar_item;
    try std.testing.expectEqualStrings("first line\nsecond line", multiline.value.text);

    try expectVoidEvent(&parser, .block_end);
    try expectVoidEvent(&parser, .document_end);
    try std.testing.expectEqual(null, try parser.next());
}

test "multiple blocks and mixed-category loop headers preserve row boundaries" {
    const input =
        \\data_first
        \\loop_
        \\_entry.id
        \\_struct.entry_id
        \\FIRST FIRST
        \\data_second
        \\_entry.id SECOND
        \\
    ;
    var reader = std.Io.Reader.fixed(input);
    var parser = Parser.init(std.testing.allocator, &reader, "blocks.cif");
    defer parser.deinit();

    _ = (try parser.next()).?.block_start;
    const loop = (try parser.next()).?.loop_start;
    try std.testing.expectEqual(2, loop.headers.len);
    try std.testing.expectEqualStrings("_entry.id", loop.headers[0].name);
    try std.testing.expectEqualStrings("_struct.entry_id", loop.headers[1].name);

    const first = (try parser.next()).?.loop_value;
    const second = (try parser.next()).?.loop_value;
    try std.testing.expectEqual(0, first.column_index);
    try std.testing.expectEqual(1, second.column_index);
    try expectVoidEvent(&parser, .loop_row_end);
    try expectVoidEvent(&parser, .loop_end);
    try expectVoidEvent(&parser, .block_end);
    const second_block = (try parser.next()).?.block_start;
    try std.testing.expectEqualStrings("second", second_block.bytes);
    _ = (try parser.next()).?.scalar_item;
    try expectVoidEvent(&parser, .block_end);
    try expectVoidEvent(&parser, .document_end);
}

test "projection skips values but retains complete row boundaries" {
    const input =
        \\data_x
        \\loop_
        \\_x.a
        \\_x.b
        \\_x.c
        \\1 2 3
        \\4 5 6
        \\
    ;
    var reader = std.Io.Reader.fixed(input);
    var parser = Parser.init(std.testing.allocator, &reader, "projection.cif");
    defer parser.deinit();

    _ = try parser.next();
    _ = (try parser.next()).?.loop_start;
    try parser.setProjection(&.{ false, true, false });

    var values: usize = 0;
    var rows: usize = 0;
    while (try parser.next()) |event| switch (event) {
        .loop_value => |loop_value| {
            try std.testing.expectEqual(1, loop_value.column_index);
            values += 1;
        },
        .loop_row_end => rows += 1,
        .document_end => break,
        else => {},
    };
    try std.testing.expectEqual(2, values);
    try std.testing.expectEqual(2, rows);
}

test "projection setup remains usable after allocation failure" {
    const input =
        \\data_x
        \\loop_
        \\_x.a
        \\_x.b
        \\1 2
        \\
    ;
    var failing_allocator = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var reader = std.Io.Reader.fixed(input);
    var parser = Parser.init(failing_allocator.allocator(), &reader, "projection.cif");
    defer parser.deinit();

    _ = try parser.next();
    _ = (try parser.next()).?.loop_start;

    failing_allocator.fail_index = failing_allocator.alloc_index;
    try std.testing.expectError(
        error.OutOfMemory,
        parser.setProjection(&.{ false, true }),
    );
    try std.testing.expectEqual(0, parser.projection.items.len);

    failing_allocator.fail_index = std.math.maxInt(usize);
    try parser.setProjection(&.{ false, true });
    const selected = (try parser.next()).?.loop_value;
    try std.testing.expectEqual(1, selected.column_index);
    try std.testing.expectEqualStrings("2", selected.value.text);
}

test "checked-in valid synthetic fixtures preserve structural semantics" {
    const Expected = struct {
        path: []const u8,
        blocks: usize,
        scalars: usize,
        loops: usize,
        values: usize,
        rows: usize,
        not_applicable: usize,
        unknown: usize,
    };
    const fixtures = [_]Expected{
        .{
            .path = "tests/fixtures/synthetic/valid/scalars.cif",
            .blocks = 1,
            .scalars = 8,
            .loops = 0,
            .values = 0,
            .rows = 0,
            .not_applicable = 1,
            .unknown = 1,
        },
        .{
            .path = "tests/fixtures/synthetic/valid/loops_and_blocks.cif",
            .blocks = 2,
            .scalars = 1,
            .loops = 2,
            .values = 11,
            .rows = 4,
            .not_applicable = 1,
            .unknown = 1,
        },
        .{
            .path = "tests/fixtures/synthetic/valid/atom_summary.cif",
            .blocks = 1,
            .scalars = 0,
            .loops = 1,
            .values = 24,
            .rows = 6,
            .not_applicable = 1,
            .unknown = 1,
        },
        .{
            .path = "tests/fixtures/synthetic/valid/atom_summary_unknown_model.cif",
            .blocks = 1,
            .scalars = 0,
            .loops = 1,
            .values = 6,
            .rows = 2,
            .not_applicable = 2,
            .unknown = 2,
        },
        .{
            .path = "tests/fixtures/synthetic/valid/atom_summary_missing_model.cif",
            .blocks = 1,
            .scalars = 0,
            .loops = 1,
            .values = 4,
            .rows = 2,
            .not_applicable = 1,
            .unknown = 0,
        },
    };

    for (fixtures) |expected| {
        const input = try std.Io.Dir.cwd().readFileAlloc(
            std.testing.io,
            expected.path,
            std.testing.allocator,
            .limited(16 * 1024),
        );
        defer std.testing.allocator.free(input);

        var reader = std.Io.Reader.fixed(input);
        var parser = Parser.init(std.testing.allocator, &reader, expected.path);
        defer parser.deinit();

        var blocks: usize = 0;
        var scalars: usize = 0;
        var loops: usize = 0;
        var values: usize = 0;
        var rows: usize = 0;
        var not_applicable: usize = 0;
        var unknown: usize = 0;
        while (try parser.next()) |event| switch (event) {
            .block_start => blocks += 1,
            .scalar_item => |item| {
                scalars += 1;
                switch (item.value.state) {
                    .present => {},
                    .not_applicable => not_applicable += 1,
                    .unknown => unknown += 1,
                }
            },
            .loop_start => loops += 1,
            .loop_value => |loop_value| {
                values += 1;
                switch (loop_value.value.state) {
                    .present => {},
                    .not_applicable => not_applicable += 1,
                    .unknown => unknown += 1,
                }
            },
            .loop_row_end => rows += 1,
            else => {},
        };

        try std.testing.expectEqual(expected.blocks, blocks);
        try std.testing.expectEqual(expected.scalars, scalars);
        try std.testing.expectEqual(expected.loops, loops);
        try std.testing.expectEqual(expected.values, values);
        try std.testing.expectEqual(expected.rows, rows);
        try std.testing.expectEqual(expected.not_applicable, not_applicable);
        try std.testing.expectEqual(expected.unknown, unknown);
        try std.testing.expectEqual(null, parser.diagnostic());
    }
}

test "structural malformed inputs report M0 codes and first-knowable locations" {
    const cases = [_]struct {
        input: []const u8,
        code: DiagnosticCode,
        location: Location,
        message: []const u8,
    }{
        .{
            .input = "data_bad\n_entry.id\n",
            .code = .scalar_missing_value,
            .location = .{ .byte_offset = 19, .line = 3, .column = 1 },
            .message = "scalar item is missing a value",
        },
        .{
            .input = "data_bad\nloop_\n1\n",
            .code = .loop_missing_header,
            .location = .{ .byte_offset = 15, .line = 3, .column = 1 },
            .message = "loop_ must be followed by at least one item name",
        },
        .{
            .input = "data_bad\nloop_\n_atom_site.id\n_atom_site.pdbx_PDB_model_num\n1\n",
            .code = .incomplete_loop_row,
            .location = .{ .byte_offset = 61, .line = 6, .column = 1 },
            .message = "final loop row has fewer values than headers",
        },
        .{
            .input = "data_bad\n_entry.id 'never closes\n",
            .code = .unterminated_quoted_value,
            .location = .{ .byte_offset = 33, .line = 3, .column = 1 },
            .message = "quoted value is not terminated",
        },
        .{
            .input = "data_bad\n_struct.title\n;never closes\nand continues\n",
            .code = .unterminated_multiline_value,
            .location = .{ .byte_offset = 51, .line = 5, .column = 1 },
            .message = "multiline value is not terminated",
        },
        .{
            .input = "data_bad\n_struct.title\n;first\n;trailing\n;\n",
            .code = .invalid_multiline_delimiter,
            .location = .{ .byte_offset = 30, .line = 4, .column = 1 },
            .message = "semicolon must not begin a multiline content line",
        },
        .{
            .input = "data_\n",
            .code = .empty_data_block_name,
            .location = .{ .byte_offset = 0, .line = 1, .column = 1 },
            .message = "data block name must not be empty",
        },
        .{
            .input = "data_a\n_entry.id A\ndata_A\n",
            .code = .duplicate_data_block_name,
            .location = .{ .byte_offset = 19, .line = 3, .column = 1 },
            .message = "data block name is already used in this input",
        },
        .{
            .input = "data_bad\nsave_frame\n",
            .code = .unsupported_save_frame,
            .location = .{ .byte_offset = 9, .line = 2, .column = 1 },
            .message = "save frames are not supported",
        },
        .{
            .input = "global_\n_entry.id BAD\n",
            .code = .unsupported_global_block,
            .location = .{ .byte_offset = 0, .line = 1, .column = 1 },
            .message = "global_ blocks are not supported",
        },
        .{
            .input = "data_bad\nstop_\n",
            .code = .unsupported_stop,
            .location = .{ .byte_offset = 9, .line = 2, .column = 1 },
            .message = "stop_ is not supported",
        },
    };

    for (cases) |case| {
        try expectDiagnostic(
            case.input,
            "fixture.cif",
            case.code,
            case.location,
            case.message,
        );
    }
}

test "checked-in malformed fixtures match parser diagnostics" {
    const Expected = struct {
        path: []const u8,
        code: DiagnosticCode,
        location: Location,
        message: []const u8,
    };
    const fixtures = [_]Expected{
        .{
            .path = "tests/fixtures/synthetic/invalid/scalar_missing_value.cif",
            .code = .scalar_missing_value,
            .location = .{ .byte_offset = 19, .line = 3, .column = 1 },
            .message = "scalar item is missing a value",
        },
        .{
            .path = "tests/fixtures/synthetic/invalid/loop_missing_header.cif",
            .code = .loop_missing_header,
            .location = .{ .byte_offset = 15, .line = 3, .column = 1 },
            .message = "loop_ must be followed by at least one item name",
        },
        .{
            .path = "tests/fixtures/synthetic/invalid/incomplete_loop_row.cif",
            .code = .incomplete_loop_row,
            .location = .{ .byte_offset = 61, .line = 6, .column = 1 },
            .message = "final loop row has fewer values than headers",
        },
        .{
            .path = "tests/fixtures/synthetic/invalid/unterminated_quoted_value.cif",
            .code = .unterminated_quoted_value,
            .location = .{ .byte_offset = 33, .line = 3, .column = 1 },
            .message = "quoted value is not terminated",
        },
        .{
            .path = "tests/fixtures/synthetic/invalid/unterminated_multiline_value.cif",
            .code = .unterminated_multiline_value,
            .location = .{ .byte_offset = 51, .line = 5, .column = 1 },
            .message = "multiline value is not terminated",
        },
        .{
            .path = "tests/fixtures/synthetic/invalid/duplicate_data_block_name.cif",
            .code = .duplicate_data_block_name,
            .location = .{ .byte_offset = 19, .line = 3, .column = 1 },
            .message = "data block name is already used in this input",
        },
        .{
            .path = "tests/fixtures/synthetic/invalid/unsupported_save_frame.cif",
            .code = .unsupported_save_frame,
            .location = .{ .byte_offset = 9, .line = 2, .column = 1 },
            .message = "save frames are not supported",
        },
        .{
            .path = "tests/fixtures/synthetic/invalid/unsupported_global_block.cif",
            .code = .unsupported_global_block,
            .location = .{ .byte_offset = 0, .line = 1, .column = 1 },
            .message = "global_ blocks are not supported",
        },
        .{
            .path = "tests/fixtures/synthetic/invalid/unsupported_stop.cif",
            .code = .unsupported_stop,
            .location = .{ .byte_offset = 9, .line = 2, .column = 1 },
            .message = "stop_ is not supported",
        },
    };

    for (fixtures) |expected| {
        const input = try std.Io.Dir.cwd().readFileAlloc(
            std.testing.io,
            expected.path,
            std.testing.allocator,
            .limited(1024),
        );
        defer std.testing.allocator.free(input);
        try expectDiagnostic(
            input,
            expected.path,
            expected.code,
            expected.location,
            expected.message,
        );
    }
}

test "typed-invalid summary values remain structurally valid parser values" {
    const input =
        \\data_bad
        \\loop_
        \\_atom_site.id
        \\_atom_site.pdbx_PDB_model_num
        \\_atom_site.label_alt_id
        \\1 not-an-integer ''
        \\
    ;
    var reader = std.Io.Reader.fixed(input);
    var parser = Parser.init(std.testing.allocator, &reader, "typed.cif");
    defer parser.deinit();

    var value_count: usize = 0;
    while (try parser.next()) |event| switch (event) {
        .loop_value => value_count += 1,
        .document_end => break,
        else => {},
    };
    try std.testing.expectEqual(3, value_count);
    try std.testing.expectEqual(null, parser.diagnostic());
}
