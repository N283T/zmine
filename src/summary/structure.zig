//! Structure summaries derived while an entry streams past.
//!
//! The accumulator receives rows of `atom_site` and of the few categories the
//! summaries join it with, and produces the entry, chain, entity, assembly,
//! and element summaries of `docs/STRUCTURE_SUMMARY_CONTRACT.md`. It retains
//! one record per chain, residue, entity, assembly, sequence position, and
//! element, never one per atom row.

const std = @import("std");
const tokenizer = @import("../cif/tokenizer.zig");

const Allocator = std.mem.Allocator;

pub const Value = struct {
    state: tokenizer.ValueState,
    /// Borrowed for the duration of the call it is passed to.
    text: []const u8,
    location: ?tokenizer.Location = null,

    pub fn present(text: []const u8) Value {
        return .{ .state = .present, .text = text };
    }

    pub fn notApplicable() Value {
        return .{ .state = .not_applicable, .text = "." };
    }

    pub fn unknown() Value {
        return .{ .state = .unknown, .text = "?" };
    }
};

/// A null field means that the source column is absent.
pub const AtomRow = struct {
    model_num: ?Value = null,
    alt_id: ?Value = null,
    label_asym_id: ?Value = null,
    auth_asym_id: ?Value = null,
    label_entity_id: ?Value = null,
    label_seq_id: ?Value = null,
    auth_seq_id: ?Value = null,
    ins_code: ?Value = null,
    label_atom_id: ?Value = null,
    type_symbol: ?Value = null,
    occupancy: ?Value = null,
    b_iso_or_equiv: ?Value = null,
};

pub const EntityRow = struct {
    id: ?Value = null,
    type: ?Value = null,
};

pub const StructAsymRow = struct {
    id: ?Value = null,
    entity_id: ?Value = null,
};

pub const PolySeqRow = struct {
    entity_id: ?Value = null,
    num: ?Value = null,
};

/// A row of `pdbx_unobs_or_zero_occ_residues` or `_atoms`.
pub const UnobservedRow = struct {
    model_num: ?Value = null,
    label_asym_id: ?Value = null,
    label_seq_id: ?Value = null,
    auth_seq_id: ?Value = null,
    ins_code: ?Value = null,
    occupancy_flag: ?Value = null,
};

pub const AssemblyRow = struct {
    id: ?Value = null,
    oligomeric_count: ?Value = null,
};

pub const AssemblyGenRow = struct {
    assembly_id: ?Value = null,
    oper_expression: ?Value = null,
    asym_id_list: ?Value = null,
};

/// Categories whose presence the summaries distinguish from absence.
pub const Category = enum {
    atom_site,
    atom_site_anisotrop,
    pdbx_unobs_or_zero_occ_residues,
    pdbx_unobs_or_zero_occ_atoms,
};

pub const DiagnosticCode = enum {
    invalid_integer,
    invalid_altloc_id,
    invalid_occupancy,
    invalid_b_iso_or_equiv,
    invalid_label_asym_id,
    invalid_auth_asym_id,
};

pub const Diagnostic = struct {
    code: DiagnosticCode,
    location: ?tokenizer.Location,

    pub fn message(self: Diagnostic) []const u8 {
        return switch (self.code) {
            .invalid_integer => "model number must be a valid integer",
            .invalid_altloc_id => "alternate-location identifier must not be empty",
            .invalid_occupancy => "occupancy must be a finite number",
            .invalid_b_iso_or_equiv => "B_iso_or_equiv must be a finite number",
            .invalid_label_asym_id => "label_asym_id must not be empty",
            .invalid_auth_asym_id => "auth_asym_id must not be empty",
        };
    }
};

pub const Error = error{
    OutOfMemory,
    InvalidInteger,
    InvalidAltlocId,
    InvalidAsymId,
    InvalidFloat,
};

/// `zmine_atom_site_summary`: every row of every model.
pub const Entry = struct {
    row_count: u64,
    model_count: ?u64,
    altloc_id_count: u64,
    altloc_row_count: u64,
    anisotrop_row_count: ?u64,
};

/// `zmine_chain_summary`: the summary model, representative rows.
pub const Chain = struct {
    label_asym_id: []const u8,
    auth_asym_id: ?[]const u8,
    entity_id: ?[]const u8,
    atom_count: u64,
    heavy_atom_count: u64,
    residue_count: u64,
    label_seq_id_min: ?i64,
    label_seq_id_max: ?i64,
    unobserved_residue_count: ?u64,
    zero_occupancy_residue_count: ?u64,
    incomplete_residue_count: ?u64,
    altloc_atom_count: u64,
    altloc_residue_count: u64,
    partial_occupancy_atom_count: u64,
    b_iso_mean: ?f64,
    trace_only: ?bool,
};

/// `zmine_entity_summary`.
pub const Entity = struct {
    entity_id: []const u8,
    type: ?[]const u8,
    sequence_length: ?u64,
    microheterogeneous_position_count: ?u64,
    chain_count: u64,
    observed_chain_count: u64,
};

/// `zmine_assembly_entity`.
pub const AssemblyEntity = struct {
    entity_id: []const u8,
    copy_count: u64,
};

/// `zmine_assembly_summary`, with its entity copies.
pub const Assembly = struct {
    assembly_id: []const u8,
    oligomeric_count: ?i64,
    chain_count: ?u64,
    polymer_chain_count: ?u64,
    atom_count: ?u64,
    entities: []const AssemblyEntity,
};

/// `zmine_atom_site_element`.
pub const Element = struct {
    type_symbol: []const u8,
    atom_count: u64,
};

/// Owns every slice and string it holds.
pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    /// Null when the block has no `atom_site`.
    entry: ?Entry,
    chains: []const Chain,
    entities: []const Entity,
    assemblies: []const Assembly,
    elements: []const Element,

    pub fn deinit(self: *Result) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

const ResidueState = struct {
    first_alt: ?[]const u8 = null,
    has_alt: bool = false,
};

const ChainState = struct {
    struct_asym_entity_id: ?[]const u8 = null,
    atom_entity_id: ?[]const u8 = null,
    auth_asym_id: ?[]const u8 = null,
    atom_count: u64 = 0,
    heavy_atom_count: u64 = 0,
    residues: std.StringHashMapUnmanaged(ResidueState) = .empty,
    seq_min: ?i64 = null,
    seq_max: ?i64 = null,
    altloc_atom_count: u64 = 0,
    partial_occupancy_atom_count: u64 = 0,
    b_count: u64 = 0,
    b_mean: f64 = 0,
    non_trace_atom: bool = false,

    fn entityId(self: *const ChainState) ?[]const u8 {
        return self.struct_asym_entity_id orelse self.atom_entity_id;
    }
};

const OccupancyFlag = enum { unobserved, zero_occupancy, other };

const Unobserved = struct {
    model: ?i64,
    label_asym_id: []const u8,
    /// The residue key; only atom declarations keep one.
    residue: ?[]const u8,
    flag: OccupancyFlag,
};

const AssemblyGen = struct {
    assembly_id: []const u8,
    oper_expression: ?[]const u8,
    asym_id_list: ?[]const u8,
};

pub const Accumulator = struct {
    gpa: Allocator,
    /// Holds every retained identifier and map until `finish`.
    arena: std.heap.ArenaAllocator,
    saw: std.EnumSet(Category) = .initEmpty(),
    row_count: u64 = 0,
    model_numbers: std.AutoHashMapUnmanaged(i64, void) = .empty,
    altloc_ids: std.StringHashMapUnmanaged(void) = .empty,
    altloc_row_count: u64 = 0,
    anisotrop_row_count: u64 = 0,
    summary_model: ?i64 = null,
    chains: std.StringArrayHashMapUnmanaged(ChainState) = .empty,
    elements: std.StringArrayHashMapUnmanaged(u64) = .empty,
    entities: std.StringArrayHashMapUnmanaged(?[]const u8) = .empty,
    /// Rows per (entity, sequence number), keyed `entity_id 0x00 num`.
    sequence_positions: std.StringHashMapUnmanaged(u32) = .empty,
    unobserved_residues: std.ArrayListUnmanaged(Unobserved) = .empty,
    unobserved_atoms: std.ArrayListUnmanaged(Unobserved) = .empty,
    assemblies: std.StringArrayHashMapUnmanaged(?i64) = .empty,
    assembly_gens: std.ArrayListUnmanaged(AssemblyGen) = .empty,
    /// Consecutive atom rows usually share a chain and a residue.
    last_chain: ?usize = null,
    last_residue: ?*ResidueState = null,
    last_residue_key: std.ArrayListUnmanaged(u8) = .empty,
    key_scratch: std.ArrayListUnmanaged(u8) = .empty,
    last_diagnostic: ?Diagnostic = null,

    pub fn init(gpa: Allocator) Accumulator {
        return .{ .gpa = gpa, .arena = .init(gpa) };
    }

    pub fn deinit(self: *Accumulator) void {
        self.last_residue_key.deinit(self.gpa);
        self.key_scratch.deinit(self.gpa);
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn diagnostic(self: *const Accumulator) ?Diagnostic {
        return self.last_diagnostic;
    }

    /// Record that a category occurs in the block, even with no rows.
    pub fn mark(self: *Accumulator, category: Category) void {
        self.saw.insert(category);
    }

    pub fn addAnisotrop(self: *Accumulator) void {
        self.saw.insert(.atom_site_anisotrop);
        self.anisotrop_row_count += 1;
    }

    /// Adds one `atom_site` row. Every check runs before any state changes,
    /// so a rejected row changes no summary.
    pub fn addAtom(self: *Accumulator, row: AtomRow) Error!void {
        self.last_diagnostic = null;
        const model: ?i64 = if (present(row.model_num)) |value|
            std.fmt.parseInt(i64, value.text, 10) catch
                return self.fail(.invalid_integer, value.location, error.InvalidInteger)
        else
            null;
        const alt: ?[]const u8 = if (present(row.alt_id)) |value| blk: {
            if (value.text.len == 0) return self.fail(.invalid_altloc_id, value.location, error.InvalidAltlocId);
            break :blk value.text;
        } else null;
        const label_asym = try self.asymCode(row.label_asym_id, .invalid_label_asym_id);
        const auth_asym = try self.asymCode(row.auth_asym_id, .invalid_auth_asym_id);
        const occupancy = try self.finiteNumber(row.occupancy, .invalid_occupancy);
        const b_iso = try self.finiteNumber(row.b_iso_or_equiv, .invalid_b_iso_or_equiv);

        const arena = self.arena.allocator();
        self.saw.insert(.atom_site);
        self.row_count += 1;
        if (model) |number| try self.model_numbers.put(arena, number, {});
        if (alt) |id| {
            self.altloc_row_count += 1;
            if (!self.altloc_ids.contains(id)) try self.altloc_ids.put(arena, try arena.dupe(u8, id), {});
        }

        if (model) |number| {
            if (self.summary_model) |summary| {
                if (number != summary) return;
            } else self.summary_model = number;
        }
        const asym = label_asym orelse return;
        const chain_index = try self.chainIndex(asym);
        const chain = &self.chains.values()[chain_index];
        const residue = try self.residueState(chain, row);
        if (alt) |id| {
            residue.has_alt = true;
            if (residue.first_alt) |first| {
                if (!std.mem.eql(u8, first, id)) return;
            } else residue.first_alt = try arena.dupe(u8, id);
        }

        if (chain.atom_count == 0) {
            if (auth_asym) |id| chain.auth_asym_id = try arena.dupe(u8, id);
            if (presentNonEmpty(row.label_entity_id)) |id| chain.atom_entity_id = try arena.dupe(u8, id);
        }
        chain.atom_count += 1;
        if (alt != null) chain.altloc_atom_count += 1;
        if (presentNonEmpty(row.label_seq_id)) |text| {
            if (std.fmt.parseInt(i64, text, 10)) |number| {
                chain.seq_min = if (chain.seq_min) |minimum| @min(minimum, number) else number;
                chain.seq_max = if (chain.seq_max) |maximum| @max(maximum, number) else number;
            } else |_| {}
        }
        const atom_name = presentNonEmpty(row.label_atom_id);
        if (atom_name == null or !(std.mem.eql(u8, atom_name.?, "CA") or std.mem.eql(u8, atom_name.?, "P"))) {
            chain.non_trace_atom = true;
        }
        if (occupancy) |value| {
            if (value < 1) chain.partial_occupancy_atom_count += 1;
        }
        if (b_iso) |value| {
            chain.b_count += 1;
            chain.b_mean = nextMean(chain.b_mean, chain.b_count, value);
        }
        if (presentNonEmpty(row.type_symbol)) |symbol| {
            if (!std.ascii.eqlIgnoreCase(symbol, "H") and !std.ascii.eqlIgnoreCase(symbol, "D")) {
                chain.heavy_atom_count += 1;
            }
            self.key_scratch.clearRetainingCapacity();
            try self.key_scratch.ensureUnusedCapacity(self.gpa, symbol.len);
            for (symbol) |byte| self.key_scratch.appendAssumeCapacity(std.ascii.toUpper(byte));
            const entry = try self.elements.getOrPut(arena, self.key_scratch.items);
            if (!entry.found_existing) {
                entry.key_ptr.* = try arena.dupe(u8, self.key_scratch.items);
                entry.value_ptr.* = 0;
            }
            entry.value_ptr.* += 1;
        }
    }

    pub fn addEntity(self: *Accumulator, row: EntityRow) Error!void {
        const id = presentNonEmpty(row.id) orelse return;
        const arena = self.arena.allocator();
        const entry = try self.entities.getOrPut(arena, id);
        if (entry.found_existing) return;
        entry.key_ptr.* = try arena.dupe(u8, id);
        entry.value_ptr.* = if (presentNonEmpty(row.type)) |text| try arena.dupe(u8, text) else null;
    }

    pub fn addStructAsym(self: *Accumulator, row: StructAsymRow) Error!void {
        const id = presentNonEmpty(row.id) orelse return;
        const index = try self.chainIndex(id);
        const chain = &self.chains.values()[index];
        if (chain.struct_asym_entity_id == null) {
            if (presentNonEmpty(row.entity_id)) |entity| {
                chain.struct_asym_entity_id = try self.arena.allocator().dupe(u8, entity);
            }
        }
    }

    pub fn addPolySeq(self: *Accumulator, row: PolySeqRow) Error!void {
        const entity = presentNonEmpty(row.entity_id) orelse return;
        const num = presentNonEmpty(row.num) orelse return;
        self.key_scratch.clearRetainingCapacity();
        try self.key_scratch.appendSlice(self.gpa, entity);
        try self.key_scratch.append(self.gpa, 0);
        try self.key_scratch.appendSlice(self.gpa, num);
        const arena = self.arena.allocator();
        const entry = try self.sequence_positions.getOrPut(arena, self.key_scratch.items);
        if (!entry.found_existing) {
            entry.key_ptr.* = try arena.dupe(u8, self.key_scratch.items);
            entry.value_ptr.* = 0;
        }
        entry.value_ptr.* +|= 1;
    }

    pub fn addUnobservedResidue(self: *Accumulator, row: UnobservedRow) Error!void {
        self.saw.insert(.pdbx_unobs_or_zero_occ_residues);
        try self.addUnobserved(&self.unobserved_residues, row, false);
    }

    pub fn addUnobservedAtom(self: *Accumulator, row: UnobservedRow) Error!void {
        self.saw.insert(.pdbx_unobs_or_zero_occ_atoms);
        try self.addUnobserved(&self.unobserved_atoms, row, true);
    }

    pub fn addAssembly(self: *Accumulator, row: AssemblyRow) Error!void {
        const id = presentNonEmpty(row.id) orelse return;
        const arena = self.arena.allocator();
        const entry = try self.assemblies.getOrPut(arena, id);
        if (entry.found_existing) return;
        entry.key_ptr.* = try arena.dupe(u8, id);
        entry.value_ptr.* = if (presentNonEmpty(row.oligomeric_count)) |text|
            std.fmt.parseInt(i64, text, 10) catch null
        else
            null;
    }

    pub fn addAssemblyGen(self: *Accumulator, row: AssemblyGenRow) Error!void {
        const id = presentNonEmpty(row.assembly_id) orelse return;
        const arena = self.arena.allocator();
        try self.assembly_gens.append(arena, .{
            .assembly_id = try arena.dupe(u8, id),
            .oper_expression = if (presentNonEmpty(row.oper_expression)) |text| try arena.dupe(u8, text) else null,
            .asym_id_list = if (presentNonEmpty(row.asym_id_list)) |text| try arena.dupe(u8, text) else null,
        });
    }

    /// Produce the summaries. The accumulator stays valid and must still be
    /// deinitialized.
    pub fn finish(self: *Accumulator) Allocator.Error!Result {
        var out = std.heap.ArenaAllocator.init(self.gpa);
        errdefer out.deinit();
        const allocator = out.allocator();
        const arena = self.arena.allocator();

        const entry: ?Entry = if (self.saw.contains(.atom_site)) .{
            .row_count = self.row_count,
            .model_count = if (self.model_numbers.count() == 0) null else self.model_numbers.count(),
            .altloc_id_count = self.altloc_ids.count(),
            .altloc_row_count = self.altloc_row_count,
            .anisotrop_row_count = if (self.saw.contains(.atom_site_anisotrop)) self.anisotrop_row_count else null,
        } else null;

        // Unobserved declarations of the summary model, per chain.
        const chain_count = self.chains.count();
        const unobserved = try arena.alloc(u64, chain_count);
        const zero_occupancy = try arena.alloc(u64, chain_count);
        const incomplete = try arena.alloc(u64, chain_count);
        @memset(unobserved, 0);
        @memset(zero_occupancy, 0);
        @memset(incomplete, 0);
        for (self.unobserved_residues.items) |declaration| {
            if (!self.inSummaryModel(declaration.model)) continue;
            const index = self.chains.getIndex(declaration.label_asym_id) orelse continue;
            switch (declaration.flag) {
                .unobserved => unobserved[index] += 1,
                .zero_occupancy => zero_occupancy[index] += 1,
                .other => {},
            }
        }
        var incomplete_residues: std.StringHashMapUnmanaged(void) = .empty;
        for (self.unobserved_atoms.items) |declaration| {
            if (declaration.flag != .unobserved or !self.inSummaryModel(declaration.model)) continue;
            const index = self.chains.getIndex(declaration.label_asym_id) orelse continue;
            self.key_scratch.clearRetainingCapacity();
            try self.key_scratch.appendSlice(self.gpa, declaration.label_asym_id);
            try self.key_scratch.append(self.gpa, 0);
            try self.key_scratch.appendSlice(self.gpa, declaration.residue.?);
            const seen = try incomplete_residues.getOrPut(arena, self.key_scratch.items);
            if (seen.found_existing) continue;
            seen.key_ptr.* = try arena.dupe(u8, self.key_scratch.items);
            incomplete[index] += 1;
        }

        const chains = try allocator.alloc(Chain, chain_count);
        for (self.chains.keys(), self.chains.values(), chains, 0..) |id, *state, *chain, index| {
            var altloc_residues: u64 = 0;
            var residues = state.residues.valueIterator();
            while (residues.next()) |residue| {
                if (residue.has_alt) altloc_residues += 1;
            }
            chain.* = .{
                .label_asym_id = try allocator.dupe(u8, id),
                .auth_asym_id = try dupeOptional(allocator, state.auth_asym_id),
                .entity_id = try dupeOptional(allocator, state.entityId()),
                .atom_count = state.atom_count,
                .heavy_atom_count = state.heavy_atom_count,
                .residue_count = state.residues.count(),
                .label_seq_id_min = state.seq_min,
                .label_seq_id_max = state.seq_max,
                .unobserved_residue_count = if (self.saw.contains(.pdbx_unobs_or_zero_occ_residues)) unobserved[index] else null,
                .zero_occupancy_residue_count = if (self.saw.contains(.pdbx_unobs_or_zero_occ_residues)) zero_occupancy[index] else null,
                .incomplete_residue_count = if (self.saw.contains(.pdbx_unobs_or_zero_occ_atoms)) incomplete[index] else null,
                .altloc_atom_count = state.altloc_atom_count,
                .altloc_residue_count = altloc_residues,
                .partial_occupancy_atom_count = state.partial_occupancy_atom_count,
                .b_iso_mean = if (state.b_count == 0) null else state.b_mean,
                .trace_only = if (state.atom_count == 0) null else !state.non_trace_atom,
            };
        }

        const entities = try allocator.alloc(Entity, self.entities.count());
        for (self.entities.keys(), self.entities.values(), entities) |id, entity_type, *entity| {
            entity.* = .{
                .entity_id = try allocator.dupe(u8, id),
                .type = try dupeOptional(allocator, entity_type),
                .sequence_length = null,
                .microheterogeneous_position_count = null,
                .chain_count = 0,
                .observed_chain_count = 0,
            };
        }
        var positions = self.sequence_positions.iterator();
        while (positions.next()) |position| {
            const separator = std.mem.indexOfScalar(u8, position.key_ptr.*, 0).?;
            const index = self.entities.getIndex(position.key_ptr.*[0..separator]) orelse continue;
            const entity = &entities[index];
            entity.sequence_length = (entity.sequence_length orelse 0) + 1;
            entity.microheterogeneous_position_count = (entity.microheterogeneous_position_count orelse 0) +
                @intFromBool(position.value_ptr.* > 1);
        }
        for (self.chains.values()) |*state| {
            const index = self.entities.getIndex(state.entityId() orelse continue) orelse continue;
            entities[index].chain_count += 1;
            if (state.atom_count != 0) entities[index].observed_chain_count += 1;
        }

        const assemblies = try allocator.alloc(Assembly, self.assemblies.count());
        for (self.assemblies.keys(), self.assemblies.values(), assemblies) |id, oligomeric_count, *assembly| {
            assembly.* = try self.expandAssembly(allocator, id, oligomeric_count);
        }

        const elements = try allocator.alloc(Element, self.elements.count());
        for (self.elements.keys(), self.elements.values(), elements) |symbol, count, *element| {
            element.* = .{ .type_symbol = try allocator.dupe(u8, symbol), .atom_count = count };
        }
        std.mem.sort(Element, elements, {}, struct {
            fn lessThan(_: void, a: Element, b: Element) bool {
                return std.mem.lessThan(u8, a.type_symbol, b.type_symbol);
            }
        }.lessThan);

        return .{
            .arena = out,
            .entry = entry,
            .chains = chains,
            .entities = entities,
            .assemblies = assemblies,
            .elements = elements,
        };
    }

    fn expandAssembly(
        self: *Accumulator,
        allocator: Allocator,
        id: []const u8,
        oligomeric_count: ?i64,
    ) Allocator.Error!Assembly {
        const copies = try self.arena.allocator().alloc(u64, self.entities.count());
        @memset(copies, 0);
        var totals: Totals = .{};
        const known = self.generate(id, copies, &totals);

        var entity_count: usize = 0;
        if (known) for (copies) |count| {
            entity_count += @intFromBool(count != 0);
        };
        const entities = try allocator.alloc(AssemblyEntity, entity_count);
        var next: usize = 0;
        if (known) for (self.entities.keys(), copies) |entity_id, count| {
            if (count == 0) continue;
            entities[next] = .{ .entity_id = try allocator.dupe(u8, entity_id), .copy_count = count };
            next += 1;
        };
        return .{
            .assembly_id = try allocator.dupe(u8, id),
            .oligomeric_count = oligomeric_count,
            .chain_count = if (known) totals.chains else null,
            .polymer_chain_count = if (known) totals.polymer_chains else null,
            .atom_count = if (known) totals.atoms else null,
            .entities = entities,
        };
    }

    const Totals = struct { chains: u64 = 0, polymer_chains: u64 = 0, atoms: u64 = 0 };

    /// Add up the generation rows of an assembly. False when it has none, or
    /// when one of them cannot be expanded.
    fn generate(self: *const Accumulator, id: []const u8, copies: []u64, totals: *Totals) bool {
        var generated = false;
        for (self.assembly_gens.items) |gen| {
            if (!std.mem.eql(u8, gen.assembly_id, id)) continue;
            generated = true;
            const operations = operationCount(gen.oper_expression orelse return false) orelse return false;
            var members = std.mem.splitScalar(u8, gen.asym_id_list orelse return false, ',');
            while (members.next()) |raw| {
                const member = std.mem.trim(u8, raw, " \t");
                if (member.len == 0) continue;
                totals.chains = std.math.add(u64, totals.chains, operations) catch return false;
                const state = self.chains.getPtr(member) orelse continue;
                const atoms = std.math.mul(u64, state.atom_count, operations) catch return false;
                totals.atoms = std.math.add(u64, totals.atoms, atoms) catch return false;
                const entity_index = self.entities.getIndex(state.entityId() orelse continue) orelse continue;
                copies[entity_index] += operations;
                const entity_type = self.entities.values()[entity_index] orelse continue;
                if (std.ascii.eqlIgnoreCase(entity_type, "polymer")) totals.polymer_chains += operations;
            }
        }
        return generated;
    }

    fn inSummaryModel(self: *const Accumulator, model: ?i64) bool {
        const summary = self.summary_model orelse return true;
        const number = model orelse return true;
        return number == summary;
    }

    fn addUnobserved(
        self: *Accumulator,
        list: *std.ArrayListUnmanaged(Unobserved),
        row: UnobservedRow,
        keep_residue: bool,
    ) Error!void {
        const asym = presentNonEmpty(row.label_asym_id) orelse return;
        const arena = self.arena.allocator();
        const flag: OccupancyFlag = if (presentNonEmpty(row.occupancy_flag)) |text|
            if (std.mem.eql(u8, text, "1")) .unobserved else if (std.mem.eql(u8, text, "0")) .zero_occupancy else .other
        else
            .other;
        const residue: ?[]const u8 = if (keep_residue) blk: {
            try residueKey(self.gpa, &self.key_scratch, row.label_seq_id, row.auth_seq_id, row.ins_code);
            break :blk try arena.dupe(u8, self.key_scratch.items);
        } else null;
        try list.append(arena, .{
            .model = if (presentNonEmpty(row.model_num)) |text| std.fmt.parseInt(i64, text, 10) catch null else null,
            .label_asym_id = try arena.dupe(u8, asym),
            .residue = residue,
            .flag = flag,
        });
    }

    fn chainIndex(self: *Accumulator, id: []const u8) Error!usize {
        if (self.last_chain) |index| {
            if (std.mem.eql(u8, self.chains.keys()[index], id)) return index;
        }
        const arena = self.arena.allocator();
        const entry = try self.chains.getOrPut(arena, id);
        if (!entry.found_existing) {
            entry.key_ptr.* = try arena.dupe(u8, id);
            entry.value_ptr.* = .{};
        }
        // A new chain may have moved every chain; residue pointers stay valid
        // because each chain's residue map is a separate allocation.
        self.last_chain = entry.index;
        self.last_residue = null;
        return entry.index;
    }

    fn residueState(self: *Accumulator, chain: *ChainState, row: AtomRow) Error!*ResidueState {
        try residueKey(self.gpa, &self.key_scratch, row.label_seq_id, row.auth_seq_id, row.ins_code);
        if (self.last_residue) |last| {
            if (std.mem.eql(u8, self.last_residue_key.items, self.key_scratch.items)) return last;
        }
        const arena = self.arena.allocator();
        const entry = try chain.residues.getOrPut(arena, self.key_scratch.items);
        if (!entry.found_existing) {
            entry.key_ptr.* = try arena.dupe(u8, self.key_scratch.items);
            entry.value_ptr.* = .{};
        }
        self.last_residue_key.clearRetainingCapacity();
        try self.last_residue_key.appendSlice(self.gpa, self.key_scratch.items);
        self.last_residue = entry.value_ptr;
        return entry.value_ptr;
    }

    fn fail(self: *Accumulator, code: DiagnosticCode, location: ?tokenizer.Location, err: Error) Error {
        self.last_diagnostic = .{ .code = code, .location = location };
        return err;
    }

    fn asymCode(self: *Accumulator, input: ?Value, diagnostic_code: DiagnosticCode) Error!?[]const u8 {
        const value = present(input) orelse return null;
        if (value.text.len == 0) return self.fail(diagnostic_code, value.location, error.InvalidAsymId);
        return value.text;
    }

    fn finiteNumber(self: *Accumulator, input: ?Value, diagnostic_code: DiagnosticCode) Error!?f64 {
        const value = present(input) orelse return null;
        const parsed = parsePdbxFloat(value.text) catch return self.fail(diagnostic_code, value.location, error.InvalidFloat);
        if (!std.math.isFinite(parsed)) return self.fail(diagnostic_code, value.location, error.InvalidFloat);
        return if (parsed == 0) 0 else parsed;
    }
};

fn present(input: ?Value) ?Value {
    const value = input orelse return null;
    return if (value.state == .present) value else null;
}

fn presentNonEmpty(input: ?Value) ?[]const u8 {
    const value = present(input) orelse return null;
    return if (value.text.len == 0) null else value.text;
}

fn dupeOptional(allocator: Allocator, text: ?[]const u8) Allocator.Error!?[]const u8 {
    return if (text) |value| try allocator.dupe(u8, value) else null;
}

/// A residue is `label_seq_id` when present, else the author number and
/// insertion code.
fn residueKey(
    gpa: Allocator,
    out: *std.ArrayListUnmanaged(u8),
    label_seq_id: ?Value,
    auth_seq_id: ?Value,
    ins_code: ?Value,
) Allocator.Error!void {
    out.clearRetainingCapacity();
    if (presentNonEmpty(label_seq_id)) |text| {
        try out.append(gpa, 'L');
        try out.appendSlice(gpa, text);
        return;
    }
    try out.append(gpa, 'A');
    if (presentNonEmpty(auth_seq_id)) |text| try out.appendSlice(gpa, text);
    try out.append(gpa, 0);
    if (presentNonEmpty(ins_code)) |text| try out.appendSlice(gpa, text);
}

/// The running mean after a `count`-th value.
fn nextMean(mean: f64, count: u64, value: f64) f64 {
    if (count == 1) return value;
    const divisor: f64 = @floatFromInt(count);
    const delta = value - mean;
    if (std.math.isFinite(delta)) return mean + delta / divisor;
    // Opposite-sign finite extremes can overflow the subtraction.
    return mean / divisor * @as(f64, @floatFromInt(count - 1)) + value / divisor;
}

/// The number of operations an `oper_expression` generates: the product of
/// its parenthesized lists, each of identifiers and numeric ranges `a-b`.
/// Null when the expression does not parse.
pub fn operationCount(expression: []const u8) ?u64 {
    const text = std.mem.trim(u8, expression, " \t");
    if (text.len == 0) return null;
    if (text[0] != '(') return listCount(text);
    var total: u64 = 1;
    var index: usize = 0;
    while (index < text.len) {
        if (text[index] != '(') return null;
        const close = std.mem.indexOfScalarPos(u8, text, index, ')') orelse return null;
        const count = listCount(text[index + 1 .. close]) orelse return null;
        total = std.math.mul(u64, total, count) catch return null;
        index = close + 1;
    }
    return total;
}

fn listCount(list: []const u8) ?u64 {
    var count: u64 = 0;
    var items = std.mem.splitScalar(u8, list, ',');
    while (items.next()) |raw| {
        const item = std.mem.trim(u8, raw, " \t");
        if (item.len == 0) return null;
        const added: u64 = if (std.mem.indexOfScalar(u8, item, '-')) |dash| blk: {
            const first = std.fmt.parseInt(u64, item[0..dash], 10) catch return null;
            const last = std.fmt.parseInt(u64, item[dash + 1 ..], 10) catch return null;
            if (last < first) return null;
            break :blk last - first + 1;
        } else 1;
        count = std.math.add(u64, count, added) catch return null;
    }
    return count;
}

/// Parses the PDBx dictionary float construct, including an optional
/// parenthesized standard uncertainty such as `1.23(4)e2`. The returned value
/// is the central value.
pub fn parsePdbxFloat(text: []const u8) !f64 {
    if (text.len == 0) return error.InvalidFloat;

    var index: usize = 0;
    if (text[index] == '-') index += 1;
    if (index == text.len) return error.InvalidFloat;

    var digits_before: usize = 0;
    while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) {
        digits_before += 1;
    }
    if (index < text.len and text[index] == '.') {
        index += 1;
        var digits_after: usize = 0;
        while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) {
            digits_after += 1;
        }
        if (digits_before == 0 and digits_after == 0) return error.InvalidFloat;
    } else if (digits_before == 0) return error.InvalidFloat;

    const mantissa_end = index;
    var uncertainty_present = false;
    if (index < text.len and text[index] == '(') {
        uncertainty_present = true;
        index += 1;
        const uncertainty_start = index;
        while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) {}
        if (index == uncertainty_start or index == text.len or text[index] != ')') {
            return error.InvalidFloat;
        }
        index += 1;
    }

    var exponent: i32 = 0;
    if (index < text.len and (text[index] == 'e' or text[index] == 'E')) {
        index += 1;
        const exponent_start = index;
        if (index < text.len and (text[index] == '+' or text[index] == '-')) index += 1;
        const exponent_digits = index;
        while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) {}
        if (index == exponent_digits) return error.InvalidFloat;
        exponent = std.fmt.parseInt(i32, text[exponent_start..index], 10) catch return error.InvalidFloat;
    }
    if (index != text.len) return error.InvalidFloat;

    if (!uncertainty_present) return std.fmt.parseFloat(f64, text);
    const mantissa = try std.fmt.parseFloat(f64, text[0..mantissa_end]);
    return mantissa * std.math.pow(f64, 10, @as(f64, @floatFromInt(exponent)));
}

// Tests

const P = Value.present;

fn atom(model: []const u8, alt: ?[]const u8, asym: []const u8, seq: []const u8, name: []const u8, symbol: []const u8) AtomRow {
    return .{
        .model_num = P(model),
        .alt_id = if (alt) |id| P(id) else Value.notApplicable(),
        .label_asym_id = P(asym),
        .auth_asym_id = P(asym),
        .label_entity_id = P("1"),
        .label_seq_id = P(seq),
        .label_atom_id = P(name),
        .type_symbol = P(symbol),
        .occupancy = P("1.00"),
        .b_iso_or_equiv = P("10"),
    };
}

test "chains count the first model and the first alternate location once" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    try accumulator.addStructAsym(.{ .id = P("A"), .entity_id = P("1") });
    try accumulator.addAtom(atom("1", null, "A", "1", "N", "N"));
    try accumulator.addAtom(atom("1", "A", "A", "1", "CA", "C"));
    try accumulator.addAtom(atom("1", "B", "A", "1", "CA", "C"));
    try accumulator.addAtom(atom("1", "B", "A", "2", "CA", "C"));
    try accumulator.addAtom(atom("1", "A", "A", "2", "CA", "C"));
    try accumulator.addAtom(atom("1", null, "A", "3", "H", "H"));
    try accumulator.addAtom(atom("2", null, "A", "1", "N", "N"));
    try accumulator.addAtom(atom("2", null, "B", "1", "N", "N"));

    var result = try accumulator.finish();
    defer result.deinit();
    try std.testing.expectEqual(@as(u64, 8), result.entry.?.row_count);
    try std.testing.expectEqual(@as(?u64, 2), result.entry.?.model_count);
    try std.testing.expectEqual(@as(u64, 2), result.entry.?.altloc_id_count);
    try std.testing.expectEqual(@as(u64, 4), result.entry.?.altloc_row_count);
    try std.testing.expectEqual(@as(?u64, null), result.entry.?.anisotrop_row_count);
    try std.testing.expectEqual(1, result.chains.len);
    const chain = result.chains[0];
    try std.testing.expectEqualStrings("A", chain.label_asym_id);
    try std.testing.expectEqualStrings("1", chain.entity_id.?);
    // N, CA(A), CA(B of residue 2, the first seen there), H.
    try std.testing.expectEqual(@as(u64, 4), chain.atom_count);
    try std.testing.expectEqual(@as(u64, 3), chain.heavy_atom_count);
    try std.testing.expectEqual(@as(u64, 3), chain.residue_count);
    try std.testing.expectEqual(@as(?i64, 1), chain.label_seq_id_min);
    try std.testing.expectEqual(@as(?i64, 3), chain.label_seq_id_max);
    try std.testing.expectEqual(@as(u64, 2), chain.altloc_atom_count);
    try std.testing.expectEqual(@as(u64, 2), chain.altloc_residue_count);
    try std.testing.expectEqual(@as(?bool, false), chain.trace_only);
    try std.testing.expectEqual(@as(?f64, 10), chain.b_iso_mean);
    try std.testing.expectEqual(@as(?u64, null), chain.unobserved_residue_count);
    try std.testing.expectEqual(3, result.elements.len);
    try std.testing.expectEqualStrings("C", result.elements[0].type_symbol);
    try std.testing.expectEqual(@as(u64, 2), result.elements[0].atom_count);
    try std.testing.expectEqualStrings("H", result.elements[1].type_symbol);
    try std.testing.expectEqualStrings("N", result.elements[2].type_symbol);
}

test "trace-only chains, partial occupancy, and non-polymer residues" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    var row = atom("1", null, "A", "1", "CA", "C");
    row.occupancy = P("0.5");
    try accumulator.addAtom(row);
    try accumulator.addAtom(atom("1", null, "A", "2", "CA", "C"));
    var water = atom("1", null, "W", ".", "O", "O");
    water.label_seq_id = Value.notApplicable();
    water.auth_seq_id = P("101");
    try accumulator.addAtom(water);
    water.auth_seq_id = P("102");
    try accumulator.addAtom(water);
    water.ins_code = P("A");
    try accumulator.addAtom(water);

    var result = try accumulator.finish();
    defer result.deinit();
    try std.testing.expectEqual(@as(?bool, true), result.chains[0].trace_only);
    try std.testing.expectEqual(@as(u64, 1), result.chains[0].partial_occupancy_atom_count);
    try std.testing.expectEqual(@as(u64, 3), result.chains[1].residue_count);
    try std.testing.expectEqual(@as(?i64, null), result.chains[1].label_seq_id_min);
}

test "unobserved declarations of the summary model are counted per chain" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    try accumulator.addStructAsym(.{ .id = P("A"), .entity_id = P("1") });
    try accumulator.addStructAsym(.{ .id = P("B"), .entity_id = P("1") });
    try accumulator.addAtom(atom("1", null, "A", "1", "N", "N"));
    const unobserved: UnobservedRow = .{ .model_num = P("1"), .label_asym_id = P("A"), .label_seq_id = P("5"), .occupancy_flag = P("1") };
    try accumulator.addUnobservedResidue(unobserved);
    var other = unobserved;
    other.model_num = P("2");
    try accumulator.addUnobservedResidue(other);
    var zero = unobserved;
    zero.occupancy_flag = P("0");
    try accumulator.addUnobservedResidue(zero);
    var whole_chain = unobserved;
    whole_chain.label_asym_id = P("B");
    try accumulator.addUnobservedResidue(whole_chain);
    try accumulator.addUnobservedAtom(unobserved);
    try accumulator.addUnobservedAtom(unobserved);
    var next = unobserved;
    next.label_seq_id = P("6");
    try accumulator.addUnobservedAtom(next);

    var result = try accumulator.finish();
    defer result.deinit();
    try std.testing.expectEqual(@as(?u64, 1), result.chains[0].unobserved_residue_count);
    try std.testing.expectEqual(@as(?u64, 1), result.chains[0].zero_occupancy_residue_count);
    try std.testing.expectEqual(@as(?u64, 2), result.chains[0].incomplete_residue_count);
    try std.testing.expectEqual(@as(?u64, 1), result.chains[1].unobserved_residue_count);
    try std.testing.expectEqual(@as(u64, 0), result.chains[1].atom_count);
    try std.testing.expectEqual(@as(?bool, null), result.chains[1].trace_only);
}

test "entities count sequence positions, microheterogeneity, and chains" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    try accumulator.addEntity(.{ .id = P("1"), .type = P("polymer") });
    try accumulator.addEntity(.{ .id = P("2"), .type = P("water") });
    for ([_][]const u8{ "1", "2", "2", "3" }) |num| try accumulator.addPolySeq(.{ .entity_id = P("1"), .num = P(num) });
    try accumulator.addStructAsym(.{ .id = P("A"), .entity_id = P("1") });
    try accumulator.addStructAsym(.{ .id = P("B"), .entity_id = P("1") });
    try accumulator.addStructAsym(.{ .id = P("C"), .entity_id = P("2") });
    try accumulator.addAtom(atom("1", null, "A", "1", "N", "N"));

    var result = try accumulator.finish();
    defer result.deinit();
    try std.testing.expectEqual(null, result.entry.?.anisotrop_row_count);
    try std.testing.expectEqual(@as(?u64, 3), result.entities[0].sequence_length);
    try std.testing.expectEqual(@as(?u64, 1), result.entities[0].microheterogeneous_position_count);
    try std.testing.expectEqual(@as(u64, 2), result.entities[0].chain_count);
    try std.testing.expectEqual(@as(u64, 1), result.entities[0].observed_chain_count);
    try std.testing.expectEqual(@as(?u64, null), result.entities[1].sequence_length);
    try std.testing.expectEqual(@as(u64, 1), result.entities[1].chain_count);
}

test "assemblies expand operator expressions over their chains" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    try accumulator.addEntity(.{ .id = P("1"), .type = P("polymer") });
    try accumulator.addEntity(.{ .id = P("2"), .type = P("non-polymer") });
    try accumulator.addStructAsym(.{ .id = P("A"), .entity_id = P("1") });
    try accumulator.addStructAsym(.{ .id = P("B"), .entity_id = P("2") });
    try accumulator.addAtom(atom("1", null, "A", "1", "N", "N"));
    try accumulator.addAtom(atom("1", null, "A", "1", "CA", "C"));
    try accumulator.addAssembly(.{ .id = P("1"), .oligomeric_count = P("60") });
    try accumulator.addAssembly(.{ .id = P("2"), .oligomeric_count = P("?") });
    try accumulator.addAssembly(.{ .id = P("3") });
    try accumulator.addAssemblyGen(.{ .assembly_id = P("1"), .oper_expression = P("(1-60)"), .asym_id_list = P("A,B") });
    try accumulator.addAssemblyGen(.{ .assembly_id = P("2"), .oper_expression = P("(1-2)(X)"), .asym_id_list = P("A") });
    try accumulator.addAssemblyGen(.{ .assembly_id = P("2"), .oper_expression = P("(a-b)"), .asym_id_list = P("B") });

    var result = try accumulator.finish();
    defer result.deinit();
    const first = result.assemblies[0];
    try std.testing.expectEqual(@as(?i64, 60), first.oligomeric_count);
    try std.testing.expectEqual(@as(?u64, 120), first.chain_count);
    try std.testing.expectEqual(@as(?u64, 60), first.polymer_chain_count);
    try std.testing.expectEqual(@as(?u64, 120), first.atom_count);
    try std.testing.expectEqual(2, first.entities.len);
    try std.testing.expectEqual(@as(u64, 60), first.entities[1].copy_count);
    // An expression that does not parse leaves the assembly unknown.
    try std.testing.expectEqual(@as(?u64, null), result.assemblies[1].chain_count);
    try std.testing.expectEqual(0, result.assemblies[1].entities.len);
    try std.testing.expectEqual(@as(?i64, null), result.assemblies[1].oligomeric_count);
    // So does an assembly without generation rows.
    try std.testing.expectEqual(@as(?u64, null), result.assemblies[2].chain_count);
}

test "operator expressions" {
    try std.testing.expectEqual(@as(?u64, 1), operationCount("1"));
    try std.testing.expectEqual(@as(?u64, 3), operationCount("1,2,3"));
    try std.testing.expectEqual(@as(?u64, 60), operationCount("(1-60)"));
    try std.testing.expectEqual(@as(?u64, 7), operationCount("(1)(2-5,7-9)"));
    try std.testing.expectEqual(@as(?u64, 10), operationCount("(X0)(1-10)"));
    try std.testing.expectEqual(@as(?u64, 2), operationCount("P, X"));
    try std.testing.expectEqual(@as(?u64, null), operationCount(""));
    try std.testing.expectEqual(@as(?u64, null), operationCount("(1"));
    try std.testing.expectEqual(@as(?u64, null), operationCount("(5-1)"));
    try std.testing.expectEqual(@as(?u64, null), operationCount("(1,,2)"));
    try std.testing.expectEqual(@as(?u64, null), operationCount("(1)x"));
}

test "invalid atom values fail before any state changes" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    var row = atom("1", null, "A", "1", "N", "N");
    row.model_num = P("one");
    try std.testing.expectError(error.InvalidInteger, accumulator.addAtom(row));
    try std.testing.expectEqual(DiagnosticCode.invalid_integer, accumulator.diagnostic().?.code);
    row = atom("1", "", "A", "1", "N", "N");
    try std.testing.expectError(error.InvalidAltlocId, accumulator.addAtom(row));
    row = atom("1", null, "", "1", "N", "N");
    try std.testing.expectError(error.InvalidAsymId, accumulator.addAtom(row));
    row = atom("1", null, "A", "1", "N", "N");
    row.occupancy = P("NaN");
    try std.testing.expectError(error.InvalidFloat, accumulator.addAtom(row));
    row.occupancy = P("1");
    row.b_iso_or_equiv = P("1e999");
    try std.testing.expectError(error.InvalidFloat, accumulator.addAtom(row));
    try std.testing.expectEqual(DiagnosticCode.invalid_b_iso_or_equiv, accumulator.diagnostic().?.code);

    var result = try accumulator.finish();
    defer result.deinit();
    try std.testing.expectEqual(null, result.entry);
    try std.testing.expectEqual(0, result.chains.len);
}

test "PDBx float grammar and central values are explicit" {
    try std.testing.expectEqual(@as(f64, 123), try parsePdbxFloat("1.23(4)e2"));
    try std.testing.expectEqual(@as(f64, -0.5), try parsePdbxFloat("-.5"));
    try std.testing.expectEqual(@as(f64, 5), try parsePdbxFloat("5."));
    for ([_][]const u8{ "", "-", ".", "1e", "1(2", "+1", "1.2.3", "inf", "nan" }) |text| {
        try std.testing.expectError(error.InvalidFloat, parsePdbxFloat(text));
    }
}
