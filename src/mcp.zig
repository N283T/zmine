//! `zmine mcp`: a Model Context Protocol server over stdio (docs/MCP.md).
//!
//! An MCP client, such as Claude Code, starts `zmine mcp` and sends it one
//! JSON-RPC 2.0 message per line on stdin; each answer is one line on
//! stdout. The tools are the read-only routes of `zmine serve`, called in
//! the same process without HTTP, and its SQL console. Nothing here writes
//! to the database: the connection is set up as the server's are, read only
//! with a statement timeout, and is meant to be the read-only role.
//!
//! Every tool answers JSON text. A tool's own limits keep most answers
//! small; on top of those every answer is held to `max_output_bytes`, by
//! dropping rows where the answer has rows and by refusing otherwise.

const std = @import("std");
const build_options = @import("build_options");
const zmine = @import("zmine");
const serve = @import("serve.zig");
const search = @import("serve/search.zig");
const Selection = zmine.category.Selection;

/// Protocol revisions this server speaks, newest first. A client asking for
/// another is answered with the newest; it may then disconnect.
pub const protocol_versions = [_][]const u8{ "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" };

pub const default_max_rows: u32 = 1000;
pub const max_max_rows: u32 = 100_000;
pub const default_max_output_bytes: usize = 100_000;
pub const min_max_output_bytes: usize = 1000;
pub const max_max_output_bytes: usize = 10_000_000;
/// The longest message read from stdin.
pub const max_message_bytes = 1024 * 1024;

const default_search_limit = 10;
const max_search_limit = 100;
const default_category_rows = 100;
const max_category_rows = 1000;
const default_sql_rows = 100;
const compound_entries_shown = 100;
const max_matched_items = 200;
/// Words of a free-text search, as the search page takes them.
const max_words = 6;

pub const Limits = struct {
    /// The most rows `run_sql` may ask for.
    max_rows: u32 = default_max_rows,
    /// The most bytes of one tool answer.
    max_output_bytes: usize = default_max_output_bytes,
};

/// What the tools call: `serve.Local` in the program, a stand-in in tests.
pub const Backend = struct {
    context: *anyopaque,
    call_fn: *const fn (context: *anyopaque, arena: std.mem.Allocator, method: std.http.Method, target: []const u8, body: []const u8) serve.Response,
    sql_fn: *const fn (context: *anyopaque, arena: std.mem.Allocator, sql: []const u8, max_rows: u32) serve.Response,
    /// The categories the entry schema loads.
    selection: *const Selection,

    pub fn local(server: *serve.Local) Backend {
        const wrap = struct {
            fn call(context: *anyopaque, arena: std.mem.Allocator, method: std.http.Method, target: []const u8, body: []const u8) serve.Response {
                const self: *serve.Local = @ptrCast(@alignCast(context));
                return self.call(arena, method, target, body);
            }
            fn sql(context: *anyopaque, arena: std.mem.Allocator, text: []const u8, max_rows: u32) serve.Response {
                const self: *serve.Local = @ptrCast(@alignCast(context));
                return self.sql(arena, text, max_rows);
            }
        };
        return .{ .context = server, .call_fn = wrap.call, .sql_fn = wrap.sql, .selection = server.selection() };
    }

    fn get(self: Backend, arena: std.mem.Allocator, target: []const u8) serve.Response {
        return self.call_fn(self.context, arena, .GET, target, "");
    }

    fn post(self: Backend, arena: std.mem.Allocator, target: []const u8, body: []const u8) serve.Response {
        return self.call_fn(self.context, arena, .POST, target, body);
    }
};

pub const Server = struct {
    backend: Backend,
    limits: Limits = .{},

    /// The answer to one message, without its line end, or null when the
    /// message needs none (a notification or a response).
    pub fn handle(self: *Server, arena: std.mem.Allocator, line: []const u8) !?[]const u8 {
        const message = std.json.parseFromSliceLeaky(std.json.Value, arena, line, .{}) catch
            return try errorMessage(arena, .null, parse_error, "the message is not JSON");
        const object = switch (message) {
            .object => |members| members,
            .array => return try errorMessage(arena, .null, invalid_request, "batches are not supported"),
            else => return try errorMessage(arena, .null, invalid_request, "a message must be a JSON object"),
        };
        const id = object.get("id");
        const method = switch (object.get("method") orelse return null) {
            .string => |text| text,
            else => return try errorMessage(arena, id orelse .null, invalid_request, "method must be a string"),
        };
        // A notification, such as notifications/initialized, has no answer.
        const request_id = id orelse return null;
        const params: ?std.json.ObjectMap = if (object.get("params")) |value| switch (value) {
            .object => |members| members,
            else => return try errorMessage(arena, request_id, invalid_params, "params must be an object"),
        } else null;

        if (std.mem.eql(u8, method, "initialize")) return try resultMessage(arena, request_id, try initializeResult(arena, params));
        if (std.mem.eql(u8, method, "ping")) return try resultMessage(arena, request_id, "{}");
        if (std.mem.eql(u8, method, "tools/list")) return try resultMessage(arena, request_id, tools_json);
        if (std.mem.eql(u8, method, "tools/call")) {
            const given = params orelse return try errorMessage(arena, request_id, invalid_params, "tools/call needs params");
            const name = switch (given.get("name") orelse .null) {
                .string => |text| text,
                else => return try errorMessage(arena, request_id, invalid_params, "tools/call needs a tool name"),
            };
            const tool = std.meta.stringToEnum(Tool, name) orelse
                return try errorMessage(arena, request_id, invalid_params, try std.fmt.allocPrint(arena, "no tool named {s}", .{name}));
            const arguments: std.json.ObjectMap = switch (given.get("arguments") orelse .null) {
                .object => |value| value,
                .null => .empty,
                else => return try errorMessage(arena, request_id, invalid_params, "arguments must be an object"),
            };
            const outcome = try self.callTool(arena, tool, arguments);
            return try resultMessage(arena, request_id, try toolResult(arena, outcome));
        }
        return try errorMessage(arena, request_id, method_not_found, try std.fmt.allocPrint(arena, "no method {s}", .{method}));
    }

    fn callTool(self: *Server, arena: std.mem.Allocator, tool: Tool, arguments: std.json.ObjectMap) !Outcome {
        var args: Args = .{ .object = arguments };
        const outcome = switch (tool) {
            .zmine_info => self.answer(arena, self.backend.get(arena, "/api/info"), .none),
            .search_entries => try self.searchEntries(arena, &args),
            .list_attributes => try self.listAttributes(arena, &args),
            .get_entry => blk: {
                const id = try args.identifier(arena, "pdbid", true) orelse break :blk args.failure.?;
                break :blk self.answer(arena, self.backend.get(arena, try std.fmt.allocPrint(arena, "/api/entries/{s}", .{id})), .none);
            },
            .get_entry_category => blk: {
                const id = try args.identifier(arena, "pdbid", true) orelse break :blk args.failure.?;
                const category = try args.identifier(arena, "category", true) orelse break :blk args.failure.?;
                const limit = args.integer("limit", default_category_rows, 1, max_category_rows) orelse break :blk args.failure.?;
                const target = try std.fmt.allocPrint(arena, "/api/entries/{s}/categories/{s}?limit={d}", .{ id, category, limit });
                break :blk self.answer(arena, self.backend.get(arena, target), .{ .rows = "rows" });
            },
            .describe_category => blk: {
                const category = try args.identifier(arena, "category", true) orelse break :blk args.failure.?;
                break :blk self.answer(arena, self.backend.get(arena, try std.fmt.allocPrint(arena, "/api/dictionary/{s}", .{category})), .none);
            },
            .search_compounds => try self.searchCompounds(arena, &args),
            .get_compound => blk: {
                const id = try args.identifier(arena, "id", true) orelse break :blk args.failure.?;
                const response = self.backend.get(arena, try std.fmt.allocPrint(arena, "/api/compounds/{s}", .{id}));
                break :blk self.answer(arena, response, .compound);
            },
            .get_compound_structure => try self.compoundStructure(arena, &args),
            .sql_catalog => try self.sqlCatalog(arena, &args),
            .run_sql => blk: {
                const sql = args.string("sql", true) orelse break :blk args.failure.?;
                const rows = args.integer("max_rows", @min(default_sql_rows, self.limits.max_rows), 1, self.limits.max_rows) orelse break :blk args.failure.?;
                break :blk self.answer(arena, self.backend.sql_fn(self.backend.context, arena, sql.?, @intCast(rows)), .{ .rows = "rows" });
            },
        };
        if (args.unknown()) |name| return .{ .text = try std.fmt.allocPrint(arena, "unknown argument {s}", .{name}), .is_error = true };
        return outcome;
    }

    /// A route's response as a tool's answer, held to the output limit.
    fn answer(self: *Server, arena: std.mem.Allocator, response: serve.Response, fit: Fit) Outcome {
        if (response.status != .ok) return .{ .text = response.body, .is_error = true };
        return fitOutput(arena, response.body, fit, self.limits.max_output_bytes) catch
            .{ .text = "the answer could not be prepared", .is_error = true };
    }

    fn searchEntries(self: *Server, arena: std.mem.Allocator, args: *Args) !Outcome {
        const text = args.string("text", false) orelse return args.failure.?;
        const query = args.value("query");
        const sort = args.value("sort");
        const columns = args.value("columns");
        const offset = args.integer("offset", 0, 0, std.math.maxInt(i32)) orelse return args.failure.?;
        const limit = args.integer("limit", default_search_limit, 1, max_search_limit) orelse return args.failure.?;
        const facets = args.boolean("facets", false) orelse return args.failure.?;

        const words = try splitWords(arena, text orelse "");
        var out: std.Io.Writer.Allocating = .init(arena);
        var json: std.json.Stringify = .{ .writer = &out.writer };
        try json.beginObject();
        if (words.len != 0 or query != null) {
            try json.objectField("query");
            try json.beginObject();
            try json.objectField("type");
            try json.write("group");
            try json.objectField("logical_operator");
            try json.write("and");
            try json.objectField("nodes");
            try json.beginArray();
            for (words) |word| try writeWordNode(arena, &json, word, self.backend.selection);
            if (query) |given| try json.write(given);
            try json.endArray();
            try json.endObject();
        }
        try json.objectField("sort");
        if (sort) |given| switch (given) {
            .string => |name| {
                const named = namedSort(name) orelse
                    return .{ .text = "sort must be relevance, newest, oldest, resolution, or id, or an object {attribute, direction}", .is_error = true };
                if (named == .relevance) {
                    if (words.len == 0) return .{ .text = "sort relevance needs text", .is_error = true };
                    try writeRelevance(&json, words);
                } else try writeSort(&json, named);
            },
            else => try json.write(given),
        } else if (words.len != 0) try writeRelevance(&json, words) else try writeSort(&json, .newest);
        try json.objectField("offset");
        try json.write(offset);
        try json.objectField("limit");
        try json.write(limit);
        try json.objectField("facets");
        try json.write(facets);
        if (columns) |given| {
            try json.objectField("columns");
            try json.write(given);
        }
        try json.endObject();
        return self.answer(arena, self.backend.post(arena, "/api/entries/search", out.written()), .none);
    }

    fn listAttributes(self: *Server, arena: std.mem.Allocator, args: *Args) !Outcome {
        const match = args.string("match", false) orelse return args.failure.?;
        const attributes_response = self.backend.get(arena, "/api/attributes");
        if (attributes_response.status != .ok) return .{ .text = attributes_response.body, .is_error = true };
        const attributes = try std.json.parseFromSliceLeaky(std.json.Value, arena, attributes_response.body, .{});
        const words = try lowerWords(arena, match orelse "");

        var out: std.Io.Writer.Allocating = .init(arena);
        var json: std.json.Stringify = .{ .writer = &out.writer };
        try json.beginObject();
        try json.objectField("attributes");
        try json.beginArray();
        for (attributes.object.get("attributes").?.array.items) |attribute| {
            const object = attribute.object;
            if (!object.get("available").?.bool) continue;
            const name = object.get("name").?.string;
            if (!try matchesAll(arena, words, &.{ name, object.get("label").?.string, object.get("description").?.string })) continue;
            try json.beginObject();
            inline for (.{ "name", "label", "group", "description", "kind", "single", "operators" }) |field| {
                try json.objectField(field);
                try json.write(object.get(field).?);
            }
            try json.endObject();
        }
        try json.endArray();
        if (words.len != 0) {
            // Every item of the loaded categories whose name or description
            // has the words.
            const dictionary_response = self.backend.get(arena, "/api/dictionary");
            const dictionary: ?std.json.ObjectMap = if (dictionary_response.status == .ok)
                (try std.json.parseFromSliceLeaky(std.json.Value, arena, dictionary_response.body, .{})).object.get("categories").?.object
            else
                null;
            try json.objectField("items");
            try json.beginArray();
            var matched: usize = 0;
            for (attributes.object.get("categories").?.array.items) |category| {
                const category_name = category.array.items[0].string;
                const described: ?std.json.ObjectMap = if (dictionary) |categories| if (categories.get(category_name)) |found| found.object.get("items").?.object else null else null;
                for (category.array.items[1].array.items) |item| {
                    const column = item.array.items[0].string;
                    const name = try std.fmt.allocPrint(arena, "{s}.{s}", .{ category_name, column });
                    const description: []const u8 = if (described) |items| if (items.get(column)) |found| switch (found.object.get("description") orelse .null) {
                        .string => |text| text,
                        else => "",
                    } else "" else "";
                    if (!try matchesAll(arena, words, &.{ name, description })) continue;
                    matched += 1;
                    if (matched > max_matched_items) continue;
                    try json.beginObject();
                    try json.objectField("name");
                    try json.write(name);
                    try json.objectField("kind");
                    try json.write(item.array.items[1]);
                    try json.objectField("single");
                    try json.write(item.array.items[2]);
                    try json.objectField("description");
                    try json.write(description);
                    try json.endObject();
                }
            }
            try json.endArray();
            try json.objectField("items_matched");
            try json.write(matched);
        }
        try json.objectField("operators");
        try json.write(attributes.object.get("operators").?);
        try json.endObject();
        return fitOutput(arena, out.written(), .none, self.limits.max_output_bytes);
    }

    fn searchCompounds(self: *Server, arena: std.mem.Allocator, args: *Args) !Outcome {
        const mode = args.string("mode", true) orelse return args.failure.?;
        const query = args.string("query", false) orelse return args.failure.?;
        const threshold = args.value("threshold");
        const filters = args.value("filters");
        const sort = args.value("sort");
        const offset = args.integer("offset", 0, 0, std.math.maxInt(i32)) orelse return args.failure.?;
        const limit = args.integer("limit", default_search_limit, 1, max_search_limit) orelse return args.failure.?;
        var out: std.Io.Writer.Allocating = .init(arena);
        var json: std.json.Stringify = .{ .writer = &out.writer };
        try json.beginObject();
        try json.objectField("mode");
        try json.write(mode.?);
        try json.objectField("query");
        try json.write(query orelse "");
        if (threshold) |given| {
            try json.objectField("threshold");
            try json.write(given);
        }
        if (filters) |given| {
            try json.objectField("filters");
            try json.write(given);
        }
        if (sort) |given| {
            try json.objectField("sort");
            try json.write(given);
        }
        try json.objectField("offset");
        try json.write(offset);
        try json.objectField("limit");
        try json.write(limit);
        try json.endObject();
        return self.answer(arena, self.backend.post(arena, "/api/compounds/search", out.written()), .none);
    }

    fn compoundStructure(self: *Server, arena: std.mem.Allocator, args: *Args) !Outcome {
        const id = try args.identifier(arena, "id", true) orelse return args.failure.?;
        var target: std.Io.Writer.Allocating = .init(arena);
        try target.writer.print("/api/compounds/{s}/structure?", .{id});
        inline for (.{ "format", "coordinates" }) |name| {
            if (try args.identifier(arena, name, false)) |given| try target.writer.print("{s}={s}&", .{ name, given });
            if (args.failure) |failure| return failure;
        }
        if (args.object.get("hydrogens") != null) {
            const hydrogens = args.boolean("hydrogens", true) orelse return args.failure.?;
            try target.writer.print("hydrogens={s}", .{if (hydrogens) "true" else "false"});
        }
        const response = self.backend.get(arena, target.written());
        if (response.status != .ok) return .{ .text = response.body, .is_error = true };
        if (response.body.len > self.limits.max_output_bytes)
            return .{ .text = "the structure file is larger than the output limit; try without hydrogens", .is_error = true };
        return .{ .text = response.body };
    }

    fn sqlCatalog(self: *Server, arena: std.mem.Allocator, args: *Args) !Outcome {
        const schema = args.string("schema", false) orelse return args.failure.?;
        const table = args.string("table", false) orelse return args.failure.?;
        const response = self.backend.get(arena, "/api/sql/catalog");
        if (response.status != .ok) return .{ .text = response.body, .is_error = true };
        var catalog = try std.json.parseFromSliceLeaky(std.json.Value, arena, response.body, .{});
        const words = try lowerWords(arena, table orelse "");
        var kept = std.json.Array.init(arena);
        for (catalog.object.get("schemas").?.array.items) |*entry| {
            if (schema) |name| if (!std.mem.eql(u8, entry.object.get("name").?.string, name)) continue;
            var tables = std.json.Array.init(arena);
            for (entry.object.get("tables").?.array.items) |*item| {
                if (words.len != 0) {
                    const name = item.object.get("name").?.string;
                    const description = switch (item.object.get("description") orelse .null) {
                        .string => |text| text,
                        else => "",
                    };
                    if (!try matchesAll(arena, words, &.{ name, description })) continue;
                } else {
                    // Without a table, the names alone: the columns of every
                    // table are far over any output limit.
                    _ = item.object.orderedRemove("columns");
                    _ = item.object.orderedRemove("description");
                }
                try tables.append(item.*);
            }
            try entry.object.put(arena, "tables", .{ .array = tables });
            try kept.append(entry.*);
        }
        try catalog.object.put(arena, "schemas", .{ .array = kept });
        const text = try std.json.Stringify.valueAlloc(arena, catalog, .{});
        return fitOutput(arena, text, .none, self.limits.max_output_bytes);
    }
};

pub const Tool = enum {
    zmine_info,
    search_entries,
    list_attributes,
    get_entry,
    get_entry_category,
    describe_category,
    search_compounds,
    get_compound,
    get_compound_structure,
    sql_catalog,
    run_sql,
};

const Outcome = struct {
    text: []const u8,
    is_error: bool = false,
};

/// How an answer over the output limit is cut.
const Fit = union(enum) {
    /// Not at all: the answer is refused.
    none,
    /// By dropping the last rows of this member, an array.
    rows: []const u8,
    /// A compound: its entry list to `compound_entries_shown`, always.
    compound,
};

fn fitOutput(arena: std.mem.Allocator, body: []const u8, fit: Fit, max_bytes: usize) !Outcome {
    switch (fit) {
        .none => {
            if (body.len <= max_bytes) return .{ .text = body };
            return .{
                .text = try std.fmt.allocPrint(arena, "the answer has {d} bytes, more than the limit of {d}; ask for less (a lower limit, fewer columns, or a narrower match)", .{ body.len, max_bytes }),
                .is_error = true,
            };
        },
        .compound => {
            var value = try std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{});
            if (value.object.getPtr("entries")) |entries| switch (entries.*) {
                .array => |*list| if (list.items.len > compound_entries_shown) {
                    list.shrinkRetainingCapacity(compound_entries_shown);
                    try value.object.put(arena, "entries_shown", .{ .integer = compound_entries_shown });
                },
                else => {},
            };
            return fitOutput(arena, try std.json.Stringify.valueAlloc(arena, value, .{}), .none, max_bytes);
        },
        .rows => |member| {
            if (body.len <= max_bytes) return .{ .text = body };
            var value = try std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{});
            const rows = switch (value.object.get(member) orelse return fitOutput(arena, body, .none, max_bytes)) {
                .array => |list| list,
                else => return fitOutput(arena, body, .none, max_bytes),
            };
            const all = rows.items;
            try value.object.put(arena, "truncated", .{ .bool = true });
            // The most rows that fit, found by halving.
            var low: usize = 0;
            var high: usize = all.len;
            var best: ?[]const u8 = null;
            while (low < high) {
                const middle = low + (high - low + 1) / 2;
                const text = try serializeRows(arena, &value, member, all, middle);
                if (text.len <= max_bytes) {
                    low = middle;
                    best = text;
                } else high = middle - 1;
            }
            const text = best orelse try serializeRows(arena, &value, member, all, 0);
            if (text.len > max_bytes) return fitOutput(arena, body, .none, max_bytes);
            return .{ .text = text };
        },
    }
}

fn serializeRows(arena: std.mem.Allocator, value: *std.json.Value, member: []const u8, all: []std.json.Value, count: usize) ![]const u8 {
    var shown = std.json.Array.init(arena);
    try shown.appendSlice(all[0..count]);
    try value.object.put(arena, member, .{ .array = shown });
    try value.object.put(arena, "rows_shown", .{ .integer = @intCast(count) });
    return std.json.Stringify.valueAlloc(arena, value.*, .{});
}

/// A tool's arguments, read one at a time; the first bad one is kept as
/// the call's answer.
const Args = struct {
    object: std.json.ObjectMap,
    used: [16][]const u8 = undefined,
    used_count: usize = 0,
    failure: ?Outcome = null,

    fn note(self: *Args, name: []const u8) void {
        if (self.used_count < self.used.len) {
            self.used[self.used_count] = name;
            self.used_count += 1;
        }
    }

    fn fail(self: *Args, message: []const u8) void {
        if (self.failure == null) self.failure = .{ .text = message, .is_error = true };
    }

    /// The first argument given that the tool does not take.
    fn unknown(self: *const Args) ?[]const u8 {
        outer: for (self.object.keys()) |key| {
            for (self.used[0..self.used_count]) |name| if (std.mem.eql(u8, name, key)) continue :outer;
            return key;
        }
        return null;
    }

    fn value(self: *Args, name: []const u8) ?std.json.Value {
        self.note(name);
        const given = self.object.get(name) orelse return null;
        return if (given == .null) null else given;
    }

    /// `?[]const u8` inside: null when not given. The outer null is a
    /// failure.
    fn string(self: *Args, name: []const u8, required: bool) ??[]const u8 {
        const given = self.value(name) orelse {
            if (required) {
                self.fail(missing(name));
                return null;
            }
            return @as(?[]const u8, null);
        };
        return switch (given) {
            .string => |text| @as(?[]const u8, text),
            else => {
                self.fail("a text argument is not a string");
                return null;
            },
        };
    }

    /// Letters, digits, and underscores, as IDs and category names are, so
    /// that it can be put in a path.
    fn identifier(self: *Args, arena: std.mem.Allocator, name: []const u8, required: bool) !?[]const u8 {
        const text = (self.string(name, required) orelse return null) orelse return null;
        var valid = text.len != 0 and text.len <= 64;
        for (text) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '_') valid = false;
        }
        if (!valid) {
            self.fail(try std.fmt.allocPrint(arena, "{s} must be letters, digits, and underscores", .{name}));
            return null;
        }
        return text;
    }

    fn integer(self: *Args, name: []const u8, default: i64, min: i64, max: i64) ?i64 {
        const given = self.value(name) orelse return default;
        const number: i64 = switch (given) {
            .integer => |number| number,
            .float => |number| if (@floor(number) == number and @abs(number) < 1e15) @intFromFloat(number) else {
                self.fail(outOfRange(name));
                return null;
            },
            else => {
                self.fail(outOfRange(name));
                return null;
            },
        };
        if (number < min or number > max) {
            self.fail(outOfRange(name));
            return null;
        }
        return number;
    }

    fn boolean(self: *Args, name: []const u8, default: bool) ?bool {
        const given = self.value(name) orelse return default;
        return switch (given) {
            .bool => |flag| flag,
            else => {
                self.fail("a true/false argument is not a boolean");
                return null;
            },
        };
    }

    fn missing(name: []const u8) []const u8 {
        inline for (.{ "pdbid", "category", "id", "sql", "mode" }) |known| {
            if (std.mem.eql(u8, name, known)) return known ++ " is required";
        }
        return "a required argument is missing";
    }

    fn outOfRange(name: []const u8) []const u8 {
        inline for (.{ "limit", "offset", "max_rows" }) |known| {
            if (std.mem.eql(u8, name, known)) return known ++ " is not an integer in its range";
        }
        return "a number argument is out of range";
    }
};

// ---- Free text, as the search page builds it (web/search.js) -----------------

/// Words, with "quoted phrases" kept together; at most six.
fn splitWords(arena: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var words: std.ArrayList([]const u8) = .empty;
    var index: usize = 0;
    while (index < text.len and words.items.len < max_words) {
        while (index < text.len and std.ascii.isWhitespace(text[index])) index += 1;
        if (index == text.len) break;
        var word: []const u8 = undefined;
        if (text[index] == '"') {
            if (std.mem.indexOfScalarPos(u8, text, index + 1, '"')) |close| {
                word = std.mem.trim(u8, text[index + 1 .. close], " \t\r\n");
                index = close + 1;
                if (word.len != 0) try words.append(arena, word);
                continue;
            }
        }
        const start = index;
        while (index < text.len and !std.ascii.isWhitespace(text[index])) index += 1;
        word = text[start..index];
        try words.append(arena, word);
    }
    return words.items;
}

/// The attributes a word is looked for in, as RCSB's basic search does.
const text_attributes = [_][]const u8{
    "struct.title", "struct_keywords.text", "entity.pdbx_description", "zmine.organism", "audit_author.name",
};

fn isAvailable(arena: std.mem.Allocator, name: []const u8, selection: *const Selection) !bool {
    const attribute = (try search.resolve(arena, name)) orelse return false;
    return search.available(attribute, selection);
}

/// A group matching the word anywhere it may be: in the text attributes,
/// or exactly as the ID it looks like.
fn writeWordNode(arena: std.mem.Allocator, json: *std.json.Stringify, word: []const u8, selection: *const Selection) !void {
    try json.beginObject();
    try json.objectField("type");
    try json.write("group");
    try json.objectField("logical_operator");
    try json.write("or");
    try json.objectField("nodes");
    try json.beginArray();
    for (text_attributes) |name| {
        if (try isAvailable(arena, name, selection)) try writeTerminal(json, name, "contains_phrase", word);
    }
    const exact = [_]struct { name: []const u8, matches: *const fn ([]const u8) bool }{
        .{ .name = "pdbid", .matches = looksLikePdbId },
        .{ .name = "pdbx_entity_nonpoly.comp_id", .matches = looksLikeComponent },
        .{ .name = "struct_ref.pdbx_db_accession", .matches = looksLikeUniprot },
        .{ .name = "pdbx_molecule.prd_id", .matches = looksLikePrd },
    };
    for (exact) |candidate| {
        if (candidate.matches(word) and try isAvailable(arena, candidate.name, selection))
            try writeTerminal(json, candidate.name, "exact_match", word);
    }
    try json.endArray();
    try json.endObject();
}

fn writeTerminal(json: *std.json.Stringify, attribute: []const u8, operator: []const u8, value: []const u8) !void {
    try json.beginObject();
    try json.objectField("type");
    try json.write("terminal");
    try json.objectField("attribute");
    try json.write(attribute);
    try json.objectField("operator");
    try json.write(operator);
    try json.objectField("value");
    try json.write(value);
    try json.endObject();
}

fn allAlphanumeric(text: []const u8) bool {
    for (text) |byte| if (!std.ascii.isAlphanumeric(byte)) return false;
    return true;
}

fn looksLikePdbId(word: []const u8) bool {
    if (word.len == 4) return std.ascii.isDigit(word[0]) and allAlphanumeric(word);
    if (word.len == 12) return std.ascii.eqlIgnoreCase(word[0..4], "pdb_") and allAlphanumeric(word[4..]);
    return false;
}

fn looksLikeComponent(word: []const u8) bool {
    return word.len >= 1 and word.len <= 5 and allAlphanumeric(word);
}

/// A UniProt accession, as UniProt documents its form.
fn looksLikeUniprot(word: []const u8) bool {
    var upper: [10]u8 = undefined;
    if (word.len != 6 and word.len != 10) return false;
    for (word, 0..) |byte, index| upper[index] = std.ascii.toUpper(byte);
    const w = upper[0..word.len];
    if (!allAlphanumeric(w)) return false;
    if (w.len == 6 and (w[0] == 'O' or w[0] == 'P' or w[0] == 'Q'))
        return std.ascii.isDigit(w[1]) and std.ascii.isDigit(w[5]);
    if (!std.ascii.isAlphabetic(w[0]) or (w[0] >= 'O' and w[0] <= 'Q') or !std.ascii.isDigit(w[1])) return false;
    var at: usize = 2;
    while (at < w.len) : (at += 4) {
        if (!std.ascii.isAlphabetic(w[at]) or !std.ascii.isDigit(w[at + 3])) return false;
    }
    return true;
}

fn looksLikePrd(word: []const u8) bool {
    if (word.len <= 4 or !std.ascii.eqlIgnoreCase(word[0..4], "prd_")) return false;
    for (word[4..]) |byte| if (!std.ascii.isDigit(byte)) return false;
    return true;
}

const NamedSort = enum { relevance, newest, oldest, resolution, id };

fn namedSort(name: []const u8) ?NamedSort {
    return std.meta.stringToEnum(NamedSort, name);
}

fn writeSort(json: *std.json.Stringify, sort: NamedSort) !void {
    const attribute: []const u8, const direction: []const u8 = switch (sort) {
        .relevance => unreachable,
        .newest => .{ "zmine.initial_release_date", "desc" },
        .oldest => .{ "zmine.initial_release_date", "asc" },
        .resolution => .{ "zmine.resolution", "asc" },
        .id => .{ "pdbid", "asc" },
    };
    try json.write(.{ .attribute = attribute, .direction = direction });
}

fn writeRelevance(json: *std.json.Stringify, words: []const []const u8) !void {
    try json.write(.{ .attribute = "relevance", .direction = "desc", .terms = words });
}

// ---- Matching names and descriptions ----------------------------------------

fn lowerWords(arena: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var words: std.ArrayList([]const u8) = .empty;
    var iterator = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (iterator.next()) |word| try words.append(arena, try std.ascii.allocLowerString(arena, word));
    return words.items;
}

/// Whether every word is in one of the texts, ignoring case.
fn matchesAll(arena: std.mem.Allocator, words: []const []const u8, texts: []const []const u8) !bool {
    if (words.len == 0) return true;
    const joined = try std.ascii.allocLowerString(arena, try std.mem.join(arena, "\n", texts));
    for (words) |word| {
        if (std.mem.indexOf(u8, joined, word) == null) return false;
    }
    return true;
}

// ---- JSON-RPC ----------------------------------------------------------------

const parse_error = -32700;
const invalid_request = -32600;
const method_not_found = -32601;
const invalid_params = -32602;

fn resultMessage(arena: std.mem.Allocator, id: std.json.Value, result_json: []const u8) ![]const u8 {
    const id_json = try std.json.Stringify.valueAlloc(arena, id, .{});
    return std.fmt.allocPrint(arena, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}", .{ id_json, result_json });
}

fn errorMessage(arena: std.mem.Allocator, id: std.json.Value, code: i32, message: []const u8) ![]const u8 {
    return std.json.Stringify.valueAlloc(arena, .{
        .jsonrpc = "2.0",
        .id = id,
        .@"error" = .{ .code = code, .message = message },
    }, .{});
}

fn initializeResult(arena: std.mem.Allocator, params: ?std.json.ObjectMap) ![]const u8 {
    var version: []const u8 = protocol_versions[0];
    if (params) |given| if (given.get("protocolVersion")) |asked| if (asked == .string) {
        for (protocol_versions) |known| {
            if (std.mem.eql(u8, known, asked.string)) version = known;
        }
    };
    return std.json.Stringify.valueAlloc(arena, .{
        .protocolVersion = version,
        .capabilities = .{ .tools = .{ .listChanged = false } },
        .serverInfo = .{ .name = "zmine", .title = "zmine", .version = build_options.version },
        .instructions = instructions,
    }, .{});
}

fn toolResult(arena: std.mem.Allocator, outcome: Outcome) ![]const u8 {
    return std.json.Stringify.valueAlloc(arena, .{
        .content = .{.{ .type = "text", .text = outcome.text }},
        .isError = outcome.is_error,
    }, .{});
}

const instructions =
    \\zmine is a PostgreSQL copy of the PDB archive: every PDBx/mmCIF entry, read only. Tables are mmCIF categories and columns their items; every entry table has a pdbid column (lower-case 4-character ID) that joins them. With a chem schema, the CCD and PRD chemical dictionaries are searchable too.
    \\Start with search_entries (free text, or conditions on attributes that list_attributes names) or search_compounds; read details with get_entry, get_entry_category, and get_compound. For anything else, write SQL for run_sql; sql_catalog and describe_category say what the tables and columns hold. Answers are JSON and kept small: ask for fewer rows rather than more.
;

/// The tools, as `tools/list` answers them: one line, as every message is.
const tools_json = oneLine(tools_source);

fn oneLine(comptime text: []const u8) []const u8 {
    @setEvalBranchQuota(100 * text.len);
    comptime var out: [text.len]u8 = undefined;
    comptime var length: usize = 0;
    inline for (text) |byte| {
        if (byte != '\n') {
            out[length] = byte;
            length += 1;
        }
    }
    const final = out[0..length].*;
    return &final;
}

const tools_source =
    \\{"tools":[
    \\{"name":"zmine_info","title":"Database information","description":"The zmine version, the entry schema and its version, the loaded mmCIF categories, the number of entries, and whether compound and structure search are available.","inputSchema":{"type":"object","properties":{},"additionalProperties":false},"annotations":{"readOnlyHint":true,"openWorldHint":false}},
    \\{"name":"search_entries","title":"Search PDB entries","description":"Search entries by free text and/or a query tree in the shape of the RCSB Search API. Free text: every word (or \"quoted phrase\") must occur in the title, keywords, a molecule name, an organism, or an author; words shaped like a PDB ID, a component ID, a UniProt accession, or a PRD ID also match exactly. Answers {total, entries: [{pdbid, title, method, resolution, release date, organisms, molecules, ligands, ...}]}, with facets when asked.","inputSchema":{"type":"object","properties":{
    \\"text":{"type":"string","description":"Free text, at most six words."},
    \\"query":{"type":"object","description":"A query node: {\"type\":\"terminal\",\"attribute\":\"exptl.method\",\"operator\":\"exact_match\",\"value\":\"X-RAY DIFFRACTION\",\"negation\":false} or {\"type\":\"group\",\"logical_operator\":\"and\"|\"or\",\"nodes\":[...]}. Values are strings; operator in takes an array. Attributes and their operators come from list_attributes: labeled ones such as zmine.resolution, zmine.organism, pdbx_entity_nonpoly.comp_id, or any category.item of a loaded category. Combined with text by and."},
    \\"sort":{"description":"relevance (default with text), newest (default otherwise), oldest, resolution, id, or {\"attribute\": a single-valued attribute, \"direction\": \"asc\"|\"desc\"}.","oneOf":[{"type":"string","enum":["relevance","newest","oldest","resolution","id"]},{"type":"object"}]},
    \\"columns":{"type":"array","items":{"type":"string"},"maxItems":12,"description":"Further attributes to add to every result."},
    \\"offset":{"type":"integer","minimum":0,"default":0},
    \\"limit":{"type":"integer","minimum":1,"maximum":100,"default":10},
    \\"facets":{"type":"boolean","default":false,"description":"Also count the hits by method, organism, polymer type, classification, release year, and resolution range."}
    \\},"additionalProperties":false},"annotations":{"readOnlyHint":true,"openWorldHint":false}},
    \\{"name":"list_attributes","title":"List search attributes","description":"The attributes search_entries can use, with their kinds and operators. Without match: the labeled attributes. With match: also every item of the loaded categories whose name or dictionary description has all its words (at most 200).","inputSchema":{"type":"object","properties":{"match":{"type":"string","description":"Words to look for, such as \"crystal ph\"."}},"additionalProperties":false},"annotations":{"readOnlyHint":true,"openWorldHint":false}},
    \\{"name":"get_entry","title":"Read a PDB entry","description":"One entry as its page shows it: title, authors, dates, experiment (resolution, R-values, EM and NMR details), macromolecules, ligands, assemblies, citations, validation percentiles, and the loaded categories with their row counts.","inputSchema":{"type":"object","properties":{"pdbid":{"type":"string","description":"A PDB ID, such as 4hhb or pdb_00004hhb."}},"required":["pdbid"],"additionalProperties":false},"annotations":{"readOnlyHint":true,"openWorldHint":false}},
    \\{"name":"get_entry_category","title":"Read an mmCIF category of an entry","description":"The rows of one loaded mmCIF category for one entry, key columns first. Answers {category, total, keys, columns, rows}; rows beyond the limit or the output limit are left out.","inputSchema":{"type":"object","properties":{"pdbid":{"type":"string"},"category":{"type":"string","description":"An mmCIF category name, such as entity_poly or struct_conn."},"limit":{"type":"integer","minimum":1,"maximum":1000,"default":100}},"required":["pdbid","category"],"additionalProperties":false},"annotations":{"readOnlyHint":true,"openWorldHint":false}},
    \\{"name":"describe_category","title":"Describe an mmCIF category","description":"The PDBx/mmCIF dictionary's description of a category and of each of its items (units, allowed values), whether or not it is loaded.","inputSchema":{"type":"object","properties":{"category":{"type":"string"}},"required":["category"],"additionalProperties":false},"annotations":{"readOnlyHint":true,"openWorldHint":false}},
    \\{"name":"search_compounds","title":"Search chemical components","description":"Search the CCD and PRD by text (ID or name), substructure (a SMILES), SMARTS, or similarity (Tanimoto on Morgan fingerprints). Structure modes need the zchem extension (see zmine_info). Answers {total, compounds: [{compound_id, source, name, formula, canonical_smiles, similarity, properties, entries}]}.","inputSchema":{"type":"object","properties":{
    \\"mode":{"type":"string","enum":["text","substructure","smarts","similarity"]},
    \\"query":{"type":"string","description":"The text, SMILES, or SMARTS. May be empty in text mode with filters."},
    \\"threshold":{"type":"number","minimum":0,"maximum":1,"description":"Least similarity, similarity mode only; default 0.5."},
    \\"filters":{"type":"array","maxItems":24,"items":{"type":"object","properties":{"name":{"type":"string"},"min":{"type":"number"},"max":{"type":"number"}},"required":["name"]},"description":"Descriptor bounds: mol_weight, exact_mass, formal_charge, heavy_atoms, heteroatoms, rings, aromatic_rings, rotatable_bonds, h_bond_donors, h_bond_acceptors, lipinski_donors, lipinski_acceptors, tpsa, logp, molar_refractivity, fraction_csp3, stereocenters, unspecified_stereocenters, qed, sa_score, lipinski_violations."},
    \\"sort":{"type":"object","properties":{"name":{"type":"string"},"order":{"type":"string","enum":["asc","desc"]}},"description":"Order by a descriptor instead of the mode's order."},
    \\"offset":{"type":"integer","minimum":0,"default":0},
    \\"limit":{"type":"integer","minimum":1,"maximum":100,"default":10}
    \\},"required":["mode"],"additionalProperties":false},"annotations":{"readOnlyHint":true,"openWorldHint":false}},
    \\{"name":"get_compound","title":"Read a chemical component","description":"One CCD component or PRD: its chem_comp row, SMILES, descriptors, and the entries that contain it (their number and the first 100).","inputSchema":{"type":"object","properties":{"id":{"type":"string","description":"A component ID such as HEM or a PRD ID such as PRD_000001."}},"required":["id"],"additionalProperties":false},"annotations":{"readOnlyHint":true,"openWorldHint":false}},
    \\{"name":"get_compound_structure","title":"Write a compound's structure file","description":"A component's structure as file text, written from its atoms and bonds.","inputSchema":{"type":"object","properties":{"id":{"type":"string"},"format":{"type":"string","enum":["sdf","mol","mol2","pdb","xyz"],"default":"sdf"},"coordinates":{"type":"string","enum":["ideal","model","2d"],"default":"ideal"},"hydrogens":{"type":"boolean","default":true}},"required":["id"],"additionalProperties":false},"annotations":{"readOnlyHint":true,"openWorldHint":false}},
    \\{"name":"sql_catalog","title":"List tables and columns","description":"The schemas, tables, and views run_sql can read. Without table: every table's name, kind, and estimated rows. With table: the tables whose name or description has its words, with their columns as [name, type, key position or null].","inputSchema":{"type":"object","properties":{"schema":{"type":"string","description":"Only this schema."},"table":{"type":"string","description":"Words to look for in table names and descriptions."}},"additionalProperties":false},"annotations":{"readOnlyHint":true,"openWorldHint":false}},
    \\{"name":"run_sql","title":"Run read-only SQL","description":"Run one SQL statement (PostgreSQL) in a read-only transaction that is rolled back, with a 30-second timeout. The search path is the entry schema; name chem tables with their schema. No $1 parameters. Answers {columns: [{name, type}], rows: [[...]], row_count, truncated, elapsed_ms}.","inputSchema":{"type":"object","properties":{"sql":{"type":"string"},"max_rows":{"type":"integer","minimum":1,"default":100,"description":"At most the server's --max-rows."}},"required":["sql"],"additionalProperties":false},"annotations":{"readOnlyHint":true,"openWorldHint":false}}
    \\]}
;

// ---- stdio --------------------------------------------------------------------

/// Answer messages from `input` on `output` until `input` ends.
pub fn serveStream(gpa: std.mem.Allocator, server: *Server, input: *std.Io.Reader, output: *std.Io.Writer) !void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    while (true) {
        _ = arena_state.reset(.retain_capacity);
        const arena = arena_state.allocator();
        const line = input.takeDelimiter('\n') catch |err| switch (err) {
            error.StreamTooLong => {
                _ = try input.discardDelimiterInclusive('\n');
                try output.writeAll(try errorMessage(arena, .null, invalid_request, "the message is longer than 1 MiB"));
                try output.writeByte('\n');
                try output.flush();
                continue;
            },
            else => return err,
        } orelse return;
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;
        const answer = (try server.handle(arena, trimmed)) orelse continue;
        try output.writeAll(answer);
        try output.writeByte('\n');
        try output.flush();
    }
}

// ---- Tests --------------------------------------------------------------------

const Fake = struct {
    selection: Selection,
    last_target: []const u8 = "",
    last_body: []const u8 = "",
    last_rows: u32 = 0,
    answer: serve.Response = .{ .body = "{}" },

    fn call(context: *anyopaque, arena: std.mem.Allocator, method: std.http.Method, target: []const u8, body: []const u8) serve.Response {
        _ = method;
        const self: *Fake = @ptrCast(@alignCast(context));
        self.last_target = arena.dupe(u8, target) catch unreachable;
        self.last_body = arena.dupe(u8, body) catch unreachable;
        return self.answer;
    }

    fn sql(context: *anyopaque, arena: std.mem.Allocator, text: []const u8, max_rows: u32) serve.Response {
        const self: *Fake = @ptrCast(@alignCast(context));
        self.last_body = arena.dupe(u8, text) catch unreachable;
        self.last_rows = max_rows;
        return self.answer;
    }

    fn backend(self: *Fake) Backend {
        return .{ .context = self, .call_fn = call, .sql_fn = sql, .selection = &self.selection };
    }
};

fn testSelection() !Selection {
    var selection: Selection = .none;
    for ([_][]const u8{ "struct", "struct_keywords", "entity", "entity_src_gen", "audit_author", "pdbx_entity_nonpoly", "struct_ref", "exptl", "refine", "pdbx_audit_revision_history" }) |name| try selection.add(name);
    return selection;
}

fn resultOf(arena: std.mem.Allocator, answer: []const u8) !std.json.ObjectMap {
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, answer, .{});
    return parsed.object.get("result").?.object;
}

fn toolText(arena: std.mem.Allocator, answer: []const u8) !struct { text: []const u8, is_error: bool } {
    const result = try resultOf(arena, answer);
    return .{
        .text = result.get("content").?.array.items[0].object.get("text").?.string,
        .is_error = result.get("isError").?.bool,
    };
}

test "initialize answers the asked protocol version and the tools are listed" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var fake: Fake = .{ .selection = try testSelection() };
    var server: Server = .{ .backend = fake.backend() };

    const init = (try server.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"0\"}}}")).?;
    const result = try resultOf(arena, init);
    try std.testing.expectEqualStrings("2025-06-18", result.get("protocolVersion").?.string);
    try std.testing.expectEqualStrings("zmine", result.get("serverInfo").?.object.get("name").?.string);
    const unknown = try resultOf(arena, (try server.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"1999-01-01\"}}")).?);
    try std.testing.expectEqualStrings(protocol_versions[0], unknown.get("protocolVersion").?.string);

    try std.testing.expectEqual(@as(?[]const u8, null), try server.handle(arena, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"));
    try std.testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":\"p\",\"result\":{}}", (try server.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":\"p\",\"method\":\"ping\"}")).?);

    const listed = try resultOf(arena, (try server.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/list\"}")).?);
    const tools = listed.get("tools").?.array.items;
    try std.testing.expectEqual(std.enums.values(Tool).len, tools.len);
    for (tools, std.enums.values(Tool)) |tool, expected| {
        try std.testing.expectEqualStrings(@tagName(expected), tool.object.get("name").?.string);
        try std.testing.expect(tool.object.get("inputSchema").?.object.get("type") != null);
    }
}

test "malformed messages get JSON-RPC errors" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var fake: Fake = .{ .selection = try testSelection() };
    var server: Server = .{ .backend = fake.backend() };
    try std.testing.expect(std.mem.indexOf(u8, (try server.handle(arena, "not json")).?, "-32700") != null);
    try std.testing.expect(std.mem.indexOf(u8, (try server.handle(arena, "[1]")).?, "-32600") != null);
    try std.testing.expect(std.mem.indexOf(u8, (try server.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"nope\"}")).?, "-32601") != null);
    try std.testing.expect(std.mem.indexOf(u8, (try server.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"nope\"}}")).?, "-32602") != null);
    // A response from the client needs no answer.
    try std.testing.expectEqual(@as(?[]const u8, null), try server.handle(arena, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}"));
}

test "free text becomes the search page's query tree" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var fake: Fake = .{ .selection = try testSelection(), .answer = .{ .body = "{\"total\":0,\"entries\":[]}" } };
    var server: Server = .{ .backend = fake.backend() };
    const answer = (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search_entries","arguments":{"text":"4hhb \"heme binding\" P69905","limit":5}}}
    )).?;
    try std.testing.expect(!(try toolText(arena, answer)).is_error);
    try std.testing.expectEqualStrings("/api/entries/search", fake.last_target);
    const body = try std.json.parseFromSliceLeaky(std.json.Value, arena, fake.last_body, .{});
    const nodes = body.object.get("query").?.object.get("nodes").?.array.items;
    try std.testing.expectEqual(@as(usize, 3), nodes.len);
    const first = try std.json.Stringify.valueAlloc(arena, nodes[0], .{});
    try std.testing.expect(std.mem.indexOf(u8, first, "\"attribute\":\"pdbid\",\"operator\":\"exact_match\",\"value\":\"4hhb\"") != null);
    // Four letters and digits may also be a component ID, as on the page.
    try std.testing.expect(std.mem.indexOf(u8, first, "\"attribute\":\"pdbx_entity_nonpoly.comp_id\"") != null);
    const second = try std.json.Stringify.valueAlloc(arena, nodes[1], .{});
    try std.testing.expect(std.mem.indexOf(u8, second, "\"value\":\"heme binding\"") != null);
    // organism sources are not all loaded, but entity_src_gen is.
    try std.testing.expect(std.mem.indexOf(u8, second, "zmine.organism") != null);
    const third = try std.json.Stringify.valueAlloc(arena, nodes[2], .{});
    try std.testing.expect(std.mem.indexOf(u8, third, "\"attribute\":\"struct_ref.pdbx_db_accession\",\"operator\":\"exact_match\"") != null);
    const sort = body.object.get("sort").?.object;
    try std.testing.expectEqualStrings("relevance", sort.get("attribute").?.string);
    try std.testing.expectEqual(@as(i64, 5), body.object.get("limit").?.integer);

    // A query tree alone, sorted by resolution.
    _ = (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search_entries","arguments":{"query":{"type":"terminal","attribute":"exptl.method","operator":"exact_match","value":"X-RAY DIFFRACTION"},"sort":"resolution"}}}
    )).?;
    try std.testing.expect(std.mem.indexOf(u8, fake.last_body, "\"nodes\":[{\"type\":\"terminal\",\"attribute\":\"exptl.method\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, fake.last_body, "\"sort\":{\"attribute\":\"zmine.resolution\",\"direction\":\"asc\"}") != null);
    try std.testing.expect(std.mem.indexOf(u8, fake.last_body, "\"limit\":10") != null);

    // Arguments out of range or unknown are the tool's errors.
    const bad = try toolText(arena, (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"search_entries","arguments":{"limit":1000}}}
    )).?);
    try std.testing.expect(bad.is_error);
    const unknown = try toolText(arena, (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"search_entries","arguments":{"txt":"x"}}}
    )).?);
    try std.testing.expect(unknown.is_error);
    try std.testing.expectEqualStrings("unknown argument txt", unknown.text);
}

test "words split as the search page splits them" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const words = try splitWords(arena_state.allocator(), "  a \"b c\"  d e f g h ");
    try std.testing.expectEqual(@as(usize, 6), words.len);
    try std.testing.expectEqualStrings("b c", words[1]);
    try std.testing.expect(looksLikeUniprot("P69905"));
    try std.testing.expect(looksLikeUniprot("A0A022YWF9"));
    try std.testing.expect(!looksLikeUniprot("kinase"));
    try std.testing.expect(looksLikePdbId("pdb_00004hhb"));
    try std.testing.expect(!looksLikePdbId("abcd"));
    try std.testing.expect(looksLikePrd("PRD_000001"));
}

test "paths take identifiers only" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var fake: Fake = .{ .selection = try testSelection() };
    var server: Server = .{ .backend = fake.backend() };
    const bad = try toolText(arena, (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_entry_category","arguments":{"pdbid":"1crn/../x","category":"entity"}}}
    )).?);
    try std.testing.expect(bad.is_error);
    try std.testing.expectEqualStrings("", fake.last_target);
    _ = (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_entry_category","arguments":{"pdbid":"1crn","category":"entity"}}}
    )).?;
    try std.testing.expectEqualStrings("/api/entries/1crn/categories/entity?limit=100", fake.last_target);
    _ = (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_compound_structure","arguments":{"id":"HEM","format":"mol2","hydrogens":false}}}
    )).?;
    try std.testing.expectEqualStrings("/api/compounds/HEM/structure?format=mol2&hydrogens=false", fake.last_target);
}

test "a failed route is a tool error with its message" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var fake: Fake = .{ .selection = try testSelection(), .answer = .{ .status = .not_found, .body = "{\"error\":{\"code\":\"not_found\"}}" } };
    var server: Server = .{ .backend = fake.backend() };
    const outcome = try toolText(arena, (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_entry","arguments":{"pdbid":"9zzz"}}}
    )).?);
    try std.testing.expect(outcome.is_error);
    try std.testing.expectEqualStrings("{\"error\":{\"code\":\"not_found\"}}", outcome.text);
}

test "rows beyond the output limit are dropped and other answers refused" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var rows: std.Io.Writer.Allocating = .init(arena);
    try rows.writer.writeAll("{\"columns\":[{\"name\":\"n\",\"type\":\"integer\"}],\"rows\":[");
    for (0..500) |index| try rows.writer.print("{s}[{d}]", .{ if (index == 0) "" else ",", index });
    try rows.writer.writeAll("],\"row_count\":500,\"truncated\":false}");
    var fake: Fake = .{ .selection = try testSelection(), .answer = .{ .body = rows.written() } };
    var server: Server = .{ .backend = fake.backend(), .limits = .{ .max_rows = 1000, .max_output_bytes = 1000 } };

    const outcome = try toolText(arena, (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"run_sql","arguments":{"sql":"select 1","max_rows":500}}}
    )).?);
    try std.testing.expect(!outcome.is_error);
    try std.testing.expect(outcome.text.len <= 1000);
    try std.testing.expectEqual(@as(u32, 500), fake.last_rows);
    const value = try std.json.parseFromSliceLeaky(std.json.Value, arena, outcome.text, .{});
    try std.testing.expect(value.object.get("truncated").?.bool);
    const shown = value.object.get("rows_shown").?.integer;
    try std.testing.expectEqual(@as(usize, @intCast(shown)), value.object.get("rows").?.array.items.len);
    try std.testing.expect(shown > 50 and shown < 500);

    // max_rows above the server's limit is refused.
    const over = try toolText(arena, (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"run_sql","arguments":{"sql":"select 1","max_rows":1001}}}
    )).?);
    try std.testing.expect(over.is_error);

    const refused = try toolText(arena, (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_entry","arguments":{"pdbid":"1crn"}}}
    )).?);
    try std.testing.expect(refused.is_error);
    try std.testing.expect(std.mem.startsWith(u8, refused.text, "the answer has "));
}

test "a compound's entries are cut to a hundred" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var body: std.Io.Writer.Allocating = .init(arena);
    try body.writer.writeAll("{\"compound\":{},\"entry_count\":300,\"entries\":[");
    for (0..300) |index| try body.writer.print("{s}\"{d}\"", .{ if (index == 0) "" else ",", index });
    try body.writer.writeAll("]}");
    var fake: Fake = .{ .selection = try testSelection(), .answer = .{ .body = body.written() } };
    var server: Server = .{ .backend = fake.backend() };
    const outcome = try toolText(arena, (try server.handle(arena,
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_compound","arguments":{"id":"hem"}}}
    )).?);
    const value = try std.json.parseFromSliceLeaky(std.json.Value, arena, outcome.text, .{});
    try std.testing.expectEqual(@as(usize, 100), value.object.get("entries").?.array.items.len);
    try std.testing.expectEqual(@as(i64, 300), value.object.get("entry_count").?.integer);
}

test "the stream answers one line per request" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var fake: Fake = .{ .selection = try testSelection() };
    var server: Server = .{ .backend = fake.backend() };
    var input: std.Io.Reader = .fixed(
        \\{"jsonrpc":"2.0","id":1,"method":"ping"}
        \\
        \\{"jsonrpc":"2.0","method":"notifications/initialized"}
        \\{"jsonrpc":"2.0","id":2,"method":"ping"}
        \\{"jsonrpc":"2.0","id":3,"method":"tools/list"}
        \\{"jsonrpc":"2.0","id":4,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}
    );
    var output: std.Io.Writer.Allocating = .init(arena_state.allocator());
    try serveStream(std.testing.allocator, &server, &input, &output.writer);
    try std.testing.expect(std.mem.startsWith(u8, output.written(), "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}\n{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}\n"));
    // Every answer is one line.
    try std.testing.expectEqual(@as(usize, 4), std.mem.count(u8, output.written(), "\n"));
}
