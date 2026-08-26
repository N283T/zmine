//! Database-free M0 ingestion transform.
//!
//! `ingestReader` consumes parser events, copies selected record values, and
//! streams `atom_site` rows into the bounded-retention summary accumulator.
//! Returned records are owned and independent of parser/tokenizer buffers.

const std = @import("std");
const cif = @import("cif/parser.zig");
const atom_site = @import("summary/atom_site.zig");

pub const Field = union(enum) {
    absent,
    present: []u8,
    not_applicable,
    unknown,

    pub fn deinit(self: *Field, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .present => |text| allocator.free(text),
            else => {},
        }
        self.* = .absent;
    }
};

/// Reusable row-local storage for projected code values. Capacity is retained
/// across rows so exact distinct summaries do not allocate once per atom row.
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

    fn value(self: *const ScratchValue) ?atom_site.Value {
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

pub const EntryRecord = struct {
    id: Field = .absent,

    pub fn deinit(self: *EntryRecord, allocator: std.mem.Allocator) void {
        self.id.deinit(allocator);
    }
};

pub const StructRecord = struct {
    entry_id: Field = .absent,
    title: Field = .absent,
    pdbx_descriptor: Field = .absent,

    pub fn deinit(self: *StructRecord, allocator: std.mem.Allocator) void {
        self.entry_id.deinit(allocator);
        self.title.deinit(allocator);
        self.pdbx_descriptor.deinit(allocator);
    }
};

pub const EntityRecord = struct {
    id: Field = .absent,
    type: Field = .absent,
    pdbx_description: Field = .absent,

    pub fn deinit(self: *EntityRecord, allocator: std.mem.Allocator) void {
        self.id.deinit(allocator);
        self.type.deinit(allocator);
        self.pdbx_description.deinit(allocator);
    }
};

pub const StructAsymRecord = struct {
    id: Field = .absent,
    entity_id: Field = .absent,
    details: Field = .absent,

    pub fn deinit(self: *StructAsymRecord, allocator: std.mem.Allocator) void {
        self.id.deinit(allocator);
        self.entity_id.deinit(allocator);
        self.details.deinit(allocator);
    }
};

pub const BlockResult = struct {
    allocator: std.mem.Allocator,
    name: []u8,
    entries: []EntryRecord,
    structs: []StructRecord,
    entities: []EntityRecord,
    struct_asym: []StructAsymRecord,
    atom_summary: ?atom_site.Result,

    pub fn deinit(self: *BlockResult) void {
        deinitRecords(EntryRecord, self.allocator, self.entries);
        deinitRecords(StructRecord, self.allocator, self.structs);
        deinitRecords(EntityRecord, self.allocator, self.entities);
        deinitRecords(StructAsymRecord, self.allocator, self.struct_asym);
        self.allocator.free(self.name);
        self.* = undefined;
    }
};

pub const Results = struct {
    allocator: std.mem.Allocator,
    blocks: []BlockResult,

    pub fn deinit(self: *Results) void {
        for (self.blocks) |*block| block.deinit();
        self.allocator.free(self.blocks);
        self.* = undefined;
    }
};

pub const SummaryDiagnostic = struct {
    code: atom_site.DiagnosticCode,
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

const Column = enum {
    skip,
    entry_id,
    struct_entry_id,
    struct_title,
    struct_pdbx_descriptor,
    entity_id,
    entity_type,
    entity_pdbx_description,
    struct_asym_id,
    struct_asym_entity_id,
    struct_asym_details,
    atom_id,
    atom_model_num,
    atom_altloc_id,
    atom_occupancy,
    atom_b_iso_or_equiv,
    atom_cartn_x,
    atom_cartn_y,
    atom_cartn_z,
    atom_insertion_code,
    atom_group_pdb,
    atom_type_symbol,
    atom_label_asym_id,
    atom_auth_asym_id,
};

const LoopContext = struct {
    allocator: std.mem.Allocator,
    columns: std.ArrayListUnmanaged(Column) = .empty,
    has_entry: bool = false,
    has_struct: bool = false,
    has_entity: bool = false,
    has_struct_asym: bool = false,
    has_atom_site: bool = false,
    entry: EntryRecord = .{},
    struct_record: StructRecord = .{},
    entity: EntityRecord = .{},
    struct_asym: StructAsymRecord = .{},
    atom_model_num: Field = .absent,
    atom_model_num_location: ?cif.Location = null,
    atom_altloc_id: Field = .absent,
    atom_altloc_id_location: ?cif.Location = null,
    atom_occupancy: atom_site.ParsedNumeric = .absent,
    atom_b_iso_or_equiv: atom_site.ParsedNumeric = .absent,
    atom_cartn_x: atom_site.ParsedNumeric = .absent,
    atom_cartn_y: atom_site.ParsedNumeric = .absent,
    atom_cartn_z: atom_site.ParsedNumeric = .absent,
    atom_insertion_code: atom_site.InsertionCodeValue = .absent,
    atom_group_pdb: atom_site.GroupPdbValue = .absent,
    atom_type_symbol: atom_site.ElementValue = .absent,
    atom_label_asym_id: ScratchValue = .{},
    atom_auth_asym_id: ScratchValue = .{},

    fn init(allocator: std.mem.Allocator) LoopContext {
        return .{ .allocator = allocator };
    }

    fn deinit(self: *LoopContext) void {
        self.clearRow();
        self.atom_label_asym_id.deinit(self.allocator);
        self.atom_auth_asym_id.deinit(self.allocator);
        self.columns.deinit(self.allocator);
        self.* = undefined;
    }

    fn configure(self: *LoopContext, headers: []const cif.Header) ![]bool {
        self.clearLoop();
        try self.columns.resize(self.allocator, headers.len);
        const selected = try self.allocator.alloc(bool, headers.len);
        errdefer self.allocator.free(selected);

        for (headers, 0..) |header, index| {
            const column = classifyColumn(header.name);
            self.columns.items[index] = column;
            selected[index] = column != .skip and column != .atom_id;
            switch (column) {
                .entry_id => self.has_entry = true,
                .struct_entry_id, .struct_title, .struct_pdbx_descriptor => self.has_struct = true,
                .entity_id, .entity_type, .entity_pdbx_description => self.has_entity = true,
                .struct_asym_id, .struct_asym_entity_id, .struct_asym_details => self.has_struct_asym = true,
                .atom_id,
                .atom_model_num,
                .atom_altloc_id,
                .atom_occupancy,
                .atom_b_iso_or_equiv,
                .atom_cartn_x,
                .atom_cartn_y,
                .atom_cartn_z,
                .atom_insertion_code,
                .atom_group_pdb,
                .atom_type_symbol,
                .atom_label_asym_id,
                .atom_auth_asym_id,
                => self.has_atom_site = true,
                .skip => if (std.ascii.startsWithIgnoreCase(header.name, "_atom_site.")) {
                    self.has_atom_site = true;
                },
            }
        }
        return selected;
    }

    fn acceptValue(self: *LoopContext, value: cif.LoopValue) !void {
        const column = self.columns.items[value.column_index];
        switch (column) {
            .skip => {},
            .entry_id => try replaceField(self.allocator, &self.entry.id, value.value),
            .struct_entry_id => try replaceField(self.allocator, &self.struct_record.entry_id, value.value),
            .struct_title => try replaceField(self.allocator, &self.struct_record.title, value.value),
            .struct_pdbx_descriptor => try replaceField(
                self.allocator,
                &self.struct_record.pdbx_descriptor,
                value.value,
            ),
            .entity_id => try replaceField(self.allocator, &self.entity.id, value.value),
            .entity_type => try replaceField(self.allocator, &self.entity.type, value.value),
            .entity_pdbx_description => try replaceField(
                self.allocator,
                &self.entity.pdbx_description,
                value.value,
            ),
            .struct_asym_id => try replaceField(self.allocator, &self.struct_asym.id, value.value),
            .struct_asym_entity_id => try replaceField(
                self.allocator,
                &self.struct_asym.entity_id,
                value.value,
            ),
            .struct_asym_details => try replaceField(
                self.allocator,
                &self.struct_asym.details,
                value.value,
            ),
            .atom_id => {},
            .atom_model_num => {
                try replaceField(self.allocator, &self.atom_model_num, value.value);
                self.atom_model_num_location = value.value.location;
            },
            .atom_altloc_id => {
                try replaceField(self.allocator, &self.atom_altloc_id, value.value);
                self.atom_altloc_id_location = value.value.location;
            },
            .atom_occupancy => self.atom_occupancy = atom_site.ParsedNumeric.fromValue(atomValue(value.value)),
            .atom_b_iso_or_equiv => self.atom_b_iso_or_equiv = atom_site.ParsedNumeric.fromValue(atomValue(value.value)),
            .atom_cartn_x => self.atom_cartn_x = atom_site.ParsedNumeric.fromValue(atomValue(value.value)),
            .atom_cartn_y => self.atom_cartn_y = atom_site.ParsedNumeric.fromValue(atomValue(value.value)),
            .atom_cartn_z => self.atom_cartn_z = atom_site.ParsedNumeric.fromValue(atomValue(value.value)),
            .atom_insertion_code => self.atom_insertion_code = atom_site.InsertionCodeValue.fromValue(atomValue(value.value)),
            .atom_group_pdb => self.atom_group_pdb = atom_site.GroupPdbValue.fromValue(atomValue(value.value)),
            .atom_type_symbol => self.atom_type_symbol = atom_site.ElementValue.fromValue(atomValue(value.value)),
            .atom_label_asym_id => try self.atom_label_asym_id.set(self.allocator, value.value),
            .atom_auth_asym_id => try self.atom_auth_asym_id.set(self.allocator, value.value),
        }
    }

    fn clearLoop(self: *LoopContext) void {
        self.clearRow();
        self.columns.clearRetainingCapacity();
        self.has_entry = false;
        self.has_struct = false;
        self.has_entity = false;
        self.has_struct_asym = false;
        self.has_atom_site = false;
    }

    fn clearRow(self: *LoopContext) void {
        self.entry.deinit(self.allocator);
        self.struct_record.deinit(self.allocator);
        self.entity.deinit(self.allocator);
        self.struct_asym.deinit(self.allocator);
        self.atom_model_num.deinit(self.allocator);
        self.atom_model_num_location = null;
        self.atom_altloc_id.deinit(self.allocator);
        self.atom_altloc_id_location = null;
        self.atom_occupancy = .absent;
        self.atom_b_iso_or_equiv = .absent;
        self.atom_cartn_x = .absent;
        self.atom_cartn_y = .absent;
        self.atom_cartn_z = .absent;
        self.atom_insertion_code = .absent;
        self.atom_group_pdb = .absent;
        self.atom_type_symbol = .absent;
        self.atom_label_asym_id.reset();
        self.atom_auth_asym_id.reset();
        self.entry = .{};
        self.struct_record = .{};
        self.entity = .{};
        self.struct_asym = .{};
    }
};

const BlockBuilder = struct {
    allocator: std.mem.Allocator,
    name: ?[]u8,
    entries: std.ArrayListUnmanaged(EntryRecord) = .empty,
    structs: std.ArrayListUnmanaged(StructRecord) = .empty,
    entities: std.ArrayListUnmanaged(EntityRecord) = .empty,
    struct_asym: std.ArrayListUnmanaged(StructAsymRecord) = .empty,
    scalar_entry_index: ?usize = null,
    scalar_struct_index: ?usize = null,
    scalar_entity_index: ?usize = null,
    scalar_struct_asym_index: ?usize = null,
    atom_accumulator: atom_site.Accumulator,
    saw_atom_site: bool = false,
    saw_scalar_atom_site: bool = false,
    scalar_atom_model_num: Field = .absent,
    scalar_atom_model_num_location: ?cif.Location = null,
    scalar_atom_altloc_id: Field = .absent,
    scalar_atom_altloc_id_location: ?cif.Location = null,
    scalar_atom_occupancy: atom_site.ParsedNumeric = .absent,
    scalar_atom_b_iso_or_equiv: atom_site.ParsedNumeric = .absent,
    scalar_atom_cartn_x: atom_site.ParsedNumeric = .absent,
    scalar_atom_cartn_y: atom_site.ParsedNumeric = .absent,
    scalar_atom_cartn_z: atom_site.ParsedNumeric = .absent,
    scalar_atom_insertion_code: atom_site.InsertionCodeValue = .absent,
    scalar_atom_group_pdb: atom_site.GroupPdbValue = .absent,
    scalar_atom_type_symbol: atom_site.ElementValue = .absent,
    scalar_atom_label_asym_id: Field = .absent,
    scalar_atom_label_asym_id_location: ?cif.Location = null,
    scalar_atom_auth_asym_id: Field = .absent,
    scalar_atom_auth_asym_id_location: ?cif.Location = null,

    fn init(allocator: std.mem.Allocator, name: []const u8) !BlockBuilder {
        return .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, name),
            .atom_accumulator = atom_site.Accumulator.init(allocator),
        };
    }

    fn deinit(self: *BlockBuilder) void {
        if (self.name) |name| self.allocator.free(name);
        deinitUnmanagedRecords(EntryRecord, self.allocator, &self.entries);
        deinitUnmanagedRecords(StructRecord, self.allocator, &self.structs);
        deinitUnmanagedRecords(EntityRecord, self.allocator, &self.entities);
        deinitUnmanagedRecords(StructAsymRecord, self.allocator, &self.struct_asym);
        self.scalar_atom_model_num.deinit(self.allocator);
        self.scalar_atom_altloc_id.deinit(self.allocator);
        self.scalar_atom_label_asym_id.deinit(self.allocator);
        self.scalar_atom_auth_asym_id.deinit(self.allocator);
        self.atom_accumulator.deinit();
        self.* = undefined;
    }

    fn acceptScalar(self: *BlockBuilder, item: cif.ScalarItem) !void {
        const column = classifyColumn(item.name);
        if (std.ascii.startsWithIgnoreCase(item.name, "_atom_site.")) {
            self.saw_scalar_atom_site = true;
        }
        switch (column) {
            .entry_id => try replaceField(
                self.allocator,
                &((try self.scalarEntry()).id),
                item.value,
            ),
            .struct_entry_id => try replaceField(
                self.allocator,
                &((try self.scalarStruct()).entry_id),
                item.value,
            ),
            .struct_title => try replaceField(
                self.allocator,
                &((try self.scalarStruct()).title),
                item.value,
            ),
            .struct_pdbx_descriptor => try replaceField(
                self.allocator,
                &((try self.scalarStruct()).pdbx_descriptor),
                item.value,
            ),
            .entity_id => try replaceField(
                self.allocator,
                &((try self.scalarEntity()).id),
                item.value,
            ),
            .entity_type => try replaceField(
                self.allocator,
                &((try self.scalarEntity()).type),
                item.value,
            ),
            .entity_pdbx_description => try replaceField(
                self.allocator,
                &((try self.scalarEntity()).pdbx_description),
                item.value,
            ),
            .struct_asym_id => try replaceField(
                self.allocator,
                &((try self.scalarStructAsym()).id),
                item.value,
            ),
            .struct_asym_entity_id => try replaceField(
                self.allocator,
                &((try self.scalarStructAsym()).entity_id),
                item.value,
            ),
            .struct_asym_details => try replaceField(
                self.allocator,
                &((try self.scalarStructAsym()).details),
                item.value,
            ),
            .atom_model_num => {
                try replaceField(self.allocator, &self.scalar_atom_model_num, item.value);
                self.scalar_atom_model_num_location = item.value.location;
            },
            .atom_altloc_id => {
                try replaceField(self.allocator, &self.scalar_atom_altloc_id, item.value);
                self.scalar_atom_altloc_id_location = item.value.location;
            },
            .atom_occupancy => self.scalar_atom_occupancy =
                atom_site.ParsedNumeric.fromValue(atomValue(item.value)),
            .atom_b_iso_or_equiv => self.scalar_atom_b_iso_or_equiv =
                atom_site.ParsedNumeric.fromValue(atomValue(item.value)),
            .atom_cartn_x => self.scalar_atom_cartn_x =
                atom_site.ParsedNumeric.fromValue(atomValue(item.value)),
            .atom_cartn_y => self.scalar_atom_cartn_y =
                atom_site.ParsedNumeric.fromValue(atomValue(item.value)),
            .atom_cartn_z => self.scalar_atom_cartn_z =
                atom_site.ParsedNumeric.fromValue(atomValue(item.value)),
            .atom_insertion_code => self.scalar_atom_insertion_code =
                atom_site.InsertionCodeValue.fromValue(atomValue(item.value)),
            .atom_group_pdb => self.scalar_atom_group_pdb =
                atom_site.GroupPdbValue.fromValue(atomValue(item.value)),
            .atom_type_symbol => self.scalar_atom_type_symbol =
                atom_site.ElementValue.fromValue(atomValue(item.value)),
            .atom_label_asym_id => {
                try replaceField(self.allocator, &self.scalar_atom_label_asym_id, item.value);
                self.scalar_atom_label_asym_id_location = item.value.location;
            },
            .atom_auth_asym_id => {
                try replaceField(self.allocator, &self.scalar_atom_auth_asym_id, item.value);
                self.scalar_atom_auth_asym_id_location = item.value.location;
            },
            .skip, .atom_id => {},
        }
    }

    fn finishScalarAtom(self: *BlockBuilder) atom_site.Error!void {
        if (!self.saw_scalar_atom_site) return;
        self.saw_atom_site = true;
        try self.atom_accumulator.addRow(.{
            .model_num = summaryValue(
                &self.scalar_atom_model_num,
                self.scalar_atom_model_num_location,
            ),
            .altloc_id = summaryValue(
                &self.scalar_atom_altloc_id,
                self.scalar_atom_altloc_id_location,
            ),
            .occupancy = self.scalar_atom_occupancy,
            .b_iso_or_equiv = self.scalar_atom_b_iso_or_equiv,
            .cartn_x = self.scalar_atom_cartn_x,
            .cartn_y = self.scalar_atom_cartn_y,
            .cartn_z = self.scalar_atom_cartn_z,
            .insertion_code = self.scalar_atom_insertion_code,
            .group_pdb = self.scalar_atom_group_pdb,
            .type_symbol = self.scalar_atom_type_symbol,
            .label_asym_id = summaryValue(
                &self.scalar_atom_label_asym_id,
                self.scalar_atom_label_asym_id_location,
            ),
            .auth_asym_id = summaryValue(
                &self.scalar_atom_auth_asym_id,
                self.scalar_atom_auth_asym_id_location,
            ),
        });
        self.scalar_atom_model_num.deinit(self.allocator);
        self.scalar_atom_altloc_id.deinit(self.allocator);
        self.scalar_atom_model_num_location = null;
        self.scalar_atom_altloc_id_location = null;
        self.scalar_atom_occupancy = .absent;
        self.scalar_atom_b_iso_or_equiv = .absent;
        self.scalar_atom_cartn_x = .absent;
        self.scalar_atom_cartn_y = .absent;
        self.scalar_atom_cartn_z = .absent;
        self.scalar_atom_insertion_code = .absent;
        self.scalar_atom_group_pdb = .absent;
        self.scalar_atom_type_symbol = .absent;
        self.scalar_atom_label_asym_id.deinit(self.allocator);
        self.scalar_atom_label_asym_id_location = null;
        self.scalar_atom_auth_asym_id.deinit(self.allocator);
        self.scalar_atom_auth_asym_id_location = null;
        self.saw_scalar_atom_site = false;
    }

    fn finishRow(self: *BlockBuilder, loop: *LoopContext) atom_site.Error!void {
        if (loop.has_entry) {
            try self.entries.append(self.allocator, loop.entry);
            loop.entry = .{};
        }
        if (loop.has_struct) {
            try self.structs.append(self.allocator, loop.struct_record);
            loop.struct_record = .{};
        }
        if (loop.has_entity) {
            try self.entities.append(self.allocator, loop.entity);
            loop.entity = .{};
        }
        if (loop.has_struct_asym) {
            try self.struct_asym.append(self.allocator, loop.struct_asym);
            loop.struct_asym = .{};
        }
        if (loop.has_atom_site) {
            self.saw_atom_site = true;
            try self.atom_accumulator.addRow(.{
                .model_num = summaryValue(
                    &loop.atom_model_num,
                    loop.atom_model_num_location,
                ),
                .altloc_id = summaryValue(
                    &loop.atom_altloc_id,
                    loop.atom_altloc_id_location,
                ),
                .occupancy = loop.atom_occupancy,
                .b_iso_or_equiv = loop.atom_b_iso_or_equiv,
                .cartn_x = loop.atom_cartn_x,
                .cartn_y = loop.atom_cartn_y,
                .cartn_z = loop.atom_cartn_z,
                .insertion_code = loop.atom_insertion_code,
                .group_pdb = loop.atom_group_pdb,
                .type_symbol = loop.atom_type_symbol,
                .label_asym_id = loop.atom_label_asym_id.value(),
                .auth_asym_id = loop.atom_auth_asym_id.value(),
            });
        }
        loop.atom_model_num.deinit(self.allocator);
        loop.atom_model_num_location = null;
        loop.atom_altloc_id.deinit(self.allocator);
        loop.atom_altloc_id_location = null;
        loop.atom_occupancy = .absent;
        loop.atom_b_iso_or_equiv = .absent;
        loop.atom_cartn_x = .absent;
        loop.atom_cartn_y = .absent;
        loop.atom_cartn_z = .absent;
        loop.atom_insertion_code = .absent;
        loop.atom_group_pdb = .absent;
        loop.atom_type_symbol = .absent;
        loop.atom_label_asym_id.reset();
        loop.atom_auth_asym_id.reset();
    }

    fn finish(self: *BlockBuilder) !BlockResult {
        const entries = try self.entries.toOwnedSlice(self.allocator);
        errdefer deinitRecords(EntryRecord, self.allocator, entries);
        const structs = try self.structs.toOwnedSlice(self.allocator);
        errdefer deinitRecords(StructRecord, self.allocator, structs);
        const entities = try self.entities.toOwnedSlice(self.allocator);
        errdefer deinitRecords(EntityRecord, self.allocator, entities);
        const struct_asym = try self.struct_asym.toOwnedSlice(self.allocator);
        errdefer deinitRecords(StructAsymRecord, self.allocator, struct_asym);
        const name = self.name.?;
        self.name = null;

        return .{
            .allocator = self.allocator,
            .name = name,
            .entries = entries,
            .structs = structs,
            .entities = entities,
            .struct_asym = struct_asym,
            .atom_summary = if (self.saw_atom_site) self.atom_accumulator.result() else null,
        };
    }

    fn scalarEntry(self: *BlockBuilder) !*EntryRecord {
        if (self.scalar_entry_index == null) {
            try self.entries.append(self.allocator, .{});
            self.scalar_entry_index = self.entries.items.len - 1;
        }
        return &self.entries.items[self.scalar_entry_index.?];
    }

    fn scalarStruct(self: *BlockBuilder) !*StructRecord {
        if (self.scalar_struct_index == null) {
            try self.structs.append(self.allocator, .{});
            self.scalar_struct_index = self.structs.items.len - 1;
        }
        return &self.structs.items[self.scalar_struct_index.?];
    }

    fn scalarEntity(self: *BlockBuilder) !*EntityRecord {
        if (self.scalar_entity_index == null) {
            try self.entities.append(self.allocator, .{});
            self.scalar_entity_index = self.entities.items.len - 1;
        }
        return &self.entities.items[self.scalar_entity_index.?];
    }

    fn scalarStructAsym(self: *BlockBuilder) !*StructAsymRecord {
        if (self.scalar_struct_asym_index == null) {
            try self.struct_asym.append(self.allocator, .{});
            self.scalar_struct_asym_index = self.struct_asym.items.len - 1;
        }
        return &self.struct_asym.items[self.scalar_struct_asym_index.?];
    }
};

/// Parse one or more data blocks from a plain CIF reader. The source name is
/// borrowed by diagnostic outcomes; successful results own every retained
/// block name and field value.
pub fn ingestReader(
    allocator: std.mem.Allocator,
    reader: *std.Io.Reader,
    source: []const u8,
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
    var loop = LoopContext.init(allocator);
    defer loop.deinit();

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
                current = try BlockBuilder.init(allocator, block.bytes);
            },
            .scalar_item => |item| try current.?.acceptScalar(item),
            .loop_start => |start| {
                const projection = try loop.configure(start.headers);
                defer allocator.free(projection);
                parser.setProjection(projection) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.InvalidProjectionWidth, error.ProjectionLocked => unreachable,
                };
            },
            .loop_value => |value| try loop.acceptValue(value),
            .loop_row_end => current.?.finishRow(&loop) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidInteger, error.InvalidAltlocId, error.InvalidAsymId, error.InvalidFloat => {
                    const diagnostic = current.?.atom_accumulator.diagnostic().?;
                    return .{ .summary_diagnostic = .{
                        .code = diagnostic.code,
                        .source = source,
                        .location = diagnostic.location,
                        .message = diagnostic.message(),
                    } };
                },
            },
            .loop_end => loop.clearLoop(),
            .block_end => {
                current.?.finishScalarAtom() catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.InvalidInteger, error.InvalidAltlocId, error.InvalidAsymId, error.InvalidFloat => {
                        const diagnostic = current.?.atom_accumulator.diagnostic().?;
                        return .{ .summary_diagnostic = .{
                            .code = diagnostic.code,
                            .source = source,
                            .location = diagnostic.location,
                            .message = diagnostic.message(),
                        } };
                    },
                };
                var block = current orelse unreachable;
                current = null;
                defer block.deinit();
                const result = try block.finish();
                errdefer {
                    var owned = result;
                    owned.deinit();
                }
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

fn classifyColumn(name: []const u8) Column {
    const fields = .{
        .{ "_entry.id", Column.entry_id },
        .{ "_struct.entry_id", Column.struct_entry_id },
        .{ "_struct.title", Column.struct_title },
        .{ "_struct.pdbx_descriptor", Column.struct_pdbx_descriptor },
        .{ "_entity.id", Column.entity_id },
        .{ "_entity.type", Column.entity_type },
        .{ "_entity.pdbx_description", Column.entity_pdbx_description },
        .{ "_struct_asym.id", Column.struct_asym_id },
        .{ "_struct_asym.entity_id", Column.struct_asym_entity_id },
        .{ "_struct_asym.details", Column.struct_asym_details },
        .{ "_atom_site.id", Column.atom_id },
        .{ "_atom_site.pdbx_PDB_model_num", Column.atom_model_num },
        .{ "_atom_site.label_alt_id", Column.atom_altloc_id },
        .{ "_atom_site.occupancy", Column.atom_occupancy },
        .{ "_atom_site.B_iso_or_equiv", Column.atom_b_iso_or_equiv },
        .{ "_atom_site.Cartn_x", Column.atom_cartn_x },
        .{ "_atom_site.Cartn_y", Column.atom_cartn_y },
        .{ "_atom_site.Cartn_z", Column.atom_cartn_z },
        .{ "_atom_site.pdbx_PDB_ins_code", Column.atom_insertion_code },
        .{ "_atom_site.group_PDB", Column.atom_group_pdb },
        .{ "_atom_site.type_symbol", Column.atom_type_symbol },
        .{ "_atom_site.label_asym_id", Column.atom_label_asym_id },
        .{ "_atom_site.auth_asym_id", Column.atom_auth_asym_id },
    };
    inline for (fields) |field| {
        if (std.ascii.eqlIgnoreCase(name, field[0])) return field[1];
    }
    return .skip;
}

fn atomValue(value: cif.Value) atom_site.Value {
    return .{
        .state = value.state,
        .text = value.text,
        .location = value.location,
    };
}

fn replaceField(allocator: std.mem.Allocator, destination: *Field, value: cif.Value) !void {
    const replacement: Field = switch (value.state) {
        .present => .{ .present = try allocator.dupe(u8, value.text) },
        .not_applicable => .not_applicable,
        .unknown => .unknown,
    };
    destination.deinit(allocator);
    destination.* = replacement;
}

fn summaryValue(field: *const Field, location: ?cif.Location) ?atom_site.Value {
    return switch (field.*) {
        .absent => null,
        .present => |text| .{ .state = .present, .text = text, .location = location },
        .not_applicable => .{ .state = .not_applicable, .text = ".", .location = location },
        .unknown => .{ .state = .unknown, .text = "?", .location = location },
    };
}

fn deinitRecords(comptime T: type, allocator: std.mem.Allocator, records: []T) void {
    for (records) |*record| record.deinit(allocator);
    allocator.free(records);
}

fn deinitUnmanagedRecords(
    comptime T: type,
    allocator: std.mem.Allocator,
    records: *std.ArrayListUnmanaged(T),
) void {
    for (records.items) |*record| record.deinit(allocator);
    records.deinit(allocator);
}

fn expectPresent(field: Field, expected: []const u8) !void {
    switch (field) {
        .present => |actual| try std.testing.expectEqualStrings(expected, actual),
        else => return error.TestUnexpectedResult,
    }
}

fn expectResults(outcome: Outcome) !Results {
    return switch (outcome) {
        .results => |results| results,
        else => error.TestUnexpectedResult,
    };
}

test "selected scalar records preserve ownership and four transform states" {
    const input =
        \\data_owned
        \\_entry.id OWNED
        \\_struct.entry_id OWNED
        \\_struct.title 'A title'
        \\_struct.pdbx_descriptor ?
        \\_entity.id 9
        \\_entity.type .
        \\
    ;
    var reader = std.Io.Reader.fixed(input);
    var results = try expectResults(try ingestReader(std.testing.allocator, &reader, "owned.cif"));
    defer results.deinit();

    try std.testing.expectEqual(1, results.blocks.len);
    const block = &results.blocks[0];
    try std.testing.expectEqualStrings("owned", block.name);
    try std.testing.expectEqual(1, block.entries.len);
    try expectPresent(block.entries[0].id, "OWNED");
    try std.testing.expectEqual(1, block.structs.len);
    try expectPresent(block.structs[0].entry_id, "OWNED");
    try expectPresent(block.structs[0].title, "A title");
    try std.testing.expect(block.structs[0].pdbx_descriptor == .unknown);
    try std.testing.expect(block.structs[0].title == .present);
    try std.testing.expectEqual(1, block.entities.len);
    try expectPresent(block.entities[0].id, "9");
    try std.testing.expect(block.entities[0].type == .not_applicable);
    try std.testing.expect(block.entities[0].pdbx_description == .absent);
    try std.testing.expect(block.atom_summary == null);

    // The parser and tokenizer have already been destroyed. Further reader
    // activity cannot change retained results.
    _ = reader.discardRemaining() catch {};
    try expectPresent(block.entries[0].id, "OWNED");
    try std.testing.expect(block.entries[0].id != .absent);
}

test "loop records preserve multiple entity and struct_asym rows and null states" {
    const input =
        \\data_records
        \\loop_
        \\_entity.id
        \\_entity.type
        \\_entity.pdbx_description
        \\1 polymer 'first entity'
        \\2 water .
        \\loop_
        \\_struct_asym.id
        \\_struct_asym.entity_id
        \\_struct_asym.details
        \\A 1 ?
        \\B 2 .
        \\
    ;
    var reader = std.Io.Reader.fixed(input);
    var results = try expectResults(try ingestReader(std.testing.allocator, &reader, "records.cif"));
    defer results.deinit();

    const block = &results.blocks[0];
    try std.testing.expectEqual(2, block.entities.len);
    try expectPresent(block.entities[0].pdbx_description, "first entity");
    try std.testing.expect(block.entities[1].pdbx_description == .not_applicable);
    try std.testing.expectEqual(2, block.struct_asym.len);
    try std.testing.expect(block.struct_asym[0].details == .unknown);
    try std.testing.expect(block.struct_asym[1].details == .not_applicable);
    try std.testing.expect(block.entities[0].id != .absent);
    try std.testing.expect(block.entities[0].type != .absent);
}

test "synthetic atom_site rows stream into the summary accumulator" {
    const input = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        "tests/fixtures/synthetic/valid/atom_summary.cif",
        std.testing.allocator,
        .limited(16 * 1024),
    );
    defer std.testing.allocator.free(input);
    var reader = std.Io.Reader.fixed(input);
    var results = try expectResults(try ingestReader(std.testing.allocator, &reader, "atom_summary.cif"));
    defer results.deinit();

    const summary = results.blocks[0].atom_summary.?;
    try std.testing.expectEqual(6, summary.row_count);
    switch (summary.model_count) {
        .present => |count| try std.testing.expectEqual(2, count),
        .unknown => return error.TestUnexpectedResult,
    }
    try std.testing.expect(summary.has_altloc);
    try std.testing.expectEqual(3, summary.altloc_id_count);
    try std.testing.expectEqual(4, summary.altloc_row_count);
}

test "numeric atom_site fixture streams into finite envelopes" {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        "tests/fixtures/synthetic/valid/atom_numeric_summary.cif",
        std.testing.allocator,
        .limited(64 * 1024),
    );
    defer std.testing.allocator.free(bytes);
    var reader = std.Io.Reader.fixed(bytes);
    var results = try expectResults(try ingestReader(std.testing.allocator, &reader, "atom_numeric_summary.cif"));
    defer results.deinit();

    const summary = results.blocks[0].atom_summary.?;
    try std.testing.expectEqual(4, summary.occupancy.value_count);
    try std.testing.expectEqual(@as(f64, -0.1), summary.occupancy.minimum.?);
    try std.testing.expectEqual(@as(f64, 1.2), summary.occupancy.maximum.?);
    try std.testing.expectEqual(2, summary.occupancy.out_of_range_row_count);
    try std.testing.expectEqual(@as(f64, 27.25), summary.b_iso_or_equiv.mean.?);
    try std.testing.expectEqual(1, summary.b_iso_or_equiv.negative_row_count);
    try std.testing.expectEqual(4, summary.cartn_bounds.point_count);
    try std.testing.expectEqual(@as(f64, -4), summary.cartn_bounds.minimum.?.x);
    try std.testing.expectEqual(@as(f64, 20), summary.cartn_bounds.maximum.?.z);
}

test "identity atom_site fixture streams into fixed buckets and distinct asym sets" {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        "tests/fixtures/synthetic/valid/atom_identity_summary.cif",
        std.testing.allocator,
        .limited(64 * 1024),
    );
    defer std.testing.allocator.free(bytes);
    var reader = std.Io.Reader.fixed(bytes);
    var results = try expectResults(try ingestReader(std.testing.allocator, &reader, "atom_identity_summary.cif"));
    defer results.deinit();

    const summary = results.blocks[0].atom_summary.?;
    try std.testing.expectEqual(atom_site.InsertionCodeState.present, summary.insertion_code.state);
    try std.testing.expect(summary.insertion_code.has_pdb_ins_code);
    try std.testing.expectEqual(4, summary.insertion_code.pdb_ins_code_row_count);
    try std.testing.expectEqual(1, summary.insertion_code.unreported_row_count);
    try std.testing.expectEqual(2, summary.group_pdb.atom_row_count);
    try std.testing.expectEqual(2, summary.group_pdb.hetatm_row_count);
    try std.testing.expectEqual(2, summary.group_pdb.unknown_row_count);
    try std.testing.expectEqual(1, summary.element.hydrogen_row_count);
    try std.testing.expectEqual(1, summary.element.deuterium_row_count);
    try std.testing.expectEqual(2, summary.element.heavy_atom_row_count);
    try std.testing.expectEqual(2, summary.element.unknown_type_symbol_row_count);
    try std.testing.expectEqual(6, summary.cartn_bounds.missing_row_count);
    switch (summary.label_asym_id_count) {
        .present => |count| try std.testing.expectEqual(3, count),
        .unknown => return error.TestUnexpectedResult,
    }
    switch (summary.auth_asym_id_count) {
        .present => |count| try std.testing.expectEqual(2, count),
        .unknown => return error.TestUnexpectedResult,
    }
}

test "scalar atom_site form contributes one summary row" {
    const input =
        \\data_scalar_atom
        \\_atom_site.id 1
        \\_atom_site.pdbx_PDB_model_num 7
        \\_atom_site.label_alt_id A
        \\_atom_site.occupancy 0.75
        \\_atom_site.B_iso_or_equiv 12.5
        \\_atom_site.Cartn_x -1
        \\_atom_site.Cartn_y 2
        \\_atom_site.Cartn_z 3
        \\_atom_site.pdbx_PDB_ins_code B
        \\_atom_site.group_PDB HETATM
        \\_atom_site.type_symbol D
        \\_atom_site.label_asym_id L
        \\_atom_site.auth_asym_id A
        \\
    ;
    var reader = std.Io.Reader.fixed(input);
    var results = try expectResults(try ingestReader(
        std.testing.allocator,
        &reader,
        "scalar_atom.cif",
    ));
    defer results.deinit();

    const summary = results.blocks[0].atom_summary.?;
    try std.testing.expectEqual(1, summary.row_count);
    switch (summary.model_count) {
        .present => |count| try std.testing.expectEqual(1, count),
        .unknown => return error.TestUnexpectedResult,
    }
    try std.testing.expect(summary.has_altloc);
    try std.testing.expectEqual(1, summary.altloc_id_count);
    try std.testing.expectEqual(1, summary.altloc_row_count);
    try std.testing.expectEqual(@as(f64, 0.75), summary.occupancy.minimum.?);
    try std.testing.expectEqual(@as(f64, 12.5), summary.b_iso_or_equiv.mean.?);
    try std.testing.expectEqual(atom_site.Point{ .x = -1, .y = 2, .z = 3 }, summary.cartn_bounds.minimum.?);
    try std.testing.expect(summary.insertion_code.has_pdb_ins_code);
    try std.testing.expectEqual(atom_site.InsertionCodeState.present, summary.insertion_code.state);
    try std.testing.expectEqual(1, summary.group_pdb.hetatm_row_count);
    try std.testing.expectEqual(1, summary.element.deuterium_row_count);
    switch (summary.label_asym_id_count) {
        .present => |count| try std.testing.expectEqual(1, count),
        .unknown => return error.TestUnexpectedResult,
    }
    switch (summary.auth_asym_id_count) {
        .present => |count| try std.testing.expectEqual(1, count),
        .unknown => return error.TestUnexpectedResult,
    }
}

test "multiple blocks return independent owned results" {
    const input = "data_one\n_entry.id ONE\ndata_two\n_entry.id TWO\n";
    var reader = std.Io.Reader.fixed(input);
    var results = try expectResults(try ingestReader(std.testing.allocator, &reader, "blocks.cif"));
    defer results.deinit();

    try std.testing.expectEqual(2, results.blocks.len);
    try std.testing.expectEqualStrings("one", results.blocks[0].name);
    try std.testing.expectEqualStrings("two", results.blocks[1].name);
    try expectPresent(results.blocks[0].entries[0].id, "ONE");
    try expectPresent(results.blocks[1].entries[0].id, "TWO");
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
            try std.testing.expectEqual(atom_site.DiagnosticCode.invalid_integer, diagnostic.code);
            try std.testing.expectEqualStrings("typed.cif", diagnostic.source);
            try std.testing.expectEqualStrings("model number must be a valid integer", diagnostic.message);
            try std.testing.expectEqual(cif.Location{ .byte_offset = 85, .line = 6, .column = 3 }, diagnostic.location.?);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "numeric summary diagnostic fixtures preserve field and location" {
    const Case = struct {
        path: []const u8,
        code: atom_site.DiagnosticCode,
        line: usize,
        column: usize,
    };
    const cases = [_]Case{
        .{ .path = "tests/fixtures/synthetic/invalid/invalid_occupancy.cif", .code = .invalid_occupancy, .line = 5, .column = 3 },
        .{ .path = "tests/fixtures/synthetic/invalid/invalid_b_iso_or_equiv.cif", .code = .invalid_b_iso_or_equiv, .line = 5, .column = 3 },
        .{ .path = "tests/fixtures/synthetic/invalid/invalid_cartn_coordinate.cif", .code = .invalid_cartn_y, .line = 7, .column = 5 },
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
