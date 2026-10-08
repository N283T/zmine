//! One-pass summaries for useful PDBx/mmCIF metadata categories.
//!
//! Row inputs borrow parser-owned text. The accumulator retains only distinct
//! identifiers needed for exact aggregation; repeated category rows are never
//! materialized. Every category has an explicit `not_reported`/`reported` state so a
//! reported empty category is distinguishable from a category not present in
//! the input.

const std = @import("std");

pub const CategoryState = enum { not_reported, reported };

pub const Value = union(enum) {
    absent,
    not_applicable,
    unknown,
    present: []const u8,

    pub fn fromPresent(text: []const u8) Value {
        return .{ .present = text };
    }

    pub fn presentText(self: Value) ?[]const u8 {
        return switch (self) {
            .present => |text| if (text.len == 0) null else text,
            .absent, .not_applicable, .unknown => null,
        };
    }
};

pub const CategoryCount = struct {
    state: CategoryState = .not_reported,
    row_count: ?u64 = null,

    fn mark(self: *CategoryCount) void {
        self.state = .reported;
        if (self.row_count == null) self.row_count = 0;
    }

    fn addRow(self: *CategoryCount) void {
        self.state = .reported;
        self.row_count = (self.row_count orelse 0) + 1;
    }
};

pub const ConnType = enum { covalent, disulfide, metal_coordination, hydrogen_bond, other_or_unreported };

pub const StructConnRow = struct {
    conn_type_id: Value = .absent,
    partner1_label_asym_id: Value = .absent,
    partner2_label_asym_id: Value = .absent,
    partner3_label_asym_id: Value = .absent,
};

pub const StructConnEdge = struct {
    conn_type: ConnType,
    label_asym_id_a: []u8,
    label_asym_id_b: []u8,
    row_count: u64,
};

pub const StructConnSummary = struct {
    state: CategoryState,
    row_count: ?u64,
    covalent_row_count: u64,
    disulfide_row_count: u64,
    metal_coordination_row_count: u64,
    hydrogen_bond_row_count: u64,
    other_or_unreported_type_row_count: u64,
    complete_pair_row_count: u64,
    missing_endpoint_row_count: u64,
    partner3_row_count: u64,
    edges: []StructConnEdge,
};

pub const UnobservedRow = struct {
    occupancy_flag: Value = .absent,
    polymer_flag: Value = .absent,
};

pub const UnobservedSummary = struct {
    state: CategoryState,
    row_count: ?u64,
    unobserved_row_count: u64,
    zero_occupancy_row_count: u64,
    unknown_occupancy_flag_row_count: u64,
    polymer_row_count: u64,
    nonpolymer_row_count: u64,
    unknown_polymer_flag_row_count: u64,
};

pub const EntityType = enum { polymer, nonpolymer, macrolide, water, branched, unknown };

pub const EntityRow = struct {
    id: Value = .absent,
    entity_type: Value = .absent,
};

pub const StructAsymRow = struct {
    entity_id: Value = .absent,
};

pub const EntityTypeSummary = struct {
    state: CategoryState,
    row_count: ?u64,
    polymer_row_count: u64,
    nonpolymer_row_count: u64,
    macrolide_row_count: u64,
    water_row_count: u64,
    branched_row_count: u64,
    unknown_type_row_count: u64,
};

pub const StructAsymTypeSummary = struct {
    state: CategoryState,
    row_count: ?u64,
    polymer_row_count: u64,
    nonpolymer_row_count: u64,
    macrolide_row_count: u64,
    water_row_count: u64,
    branched_row_count: u64,
    unknown_type_row_count: u64,
    unresolved_entity_reference_row_count: u64,
};

pub const EntityPolyType = enum {
    polypeptide_d,
    polypeptide_l,
    polydeoxyribonucleotide,
    polyribonucleotide,
    dna_rna_hybrid,
    cyclic_pseudo_peptide,
    peptide_nucleic_acid,
    other_or_unreported,
};

pub const EntityPolySummary = struct {
    state: CategoryState,
    row_count: ?u64,
    polypeptide_d_row_count: u64,
    polypeptide_l_row_count: u64,
    polydeoxyribonucleotide_row_count: u64,
    polyribonucleotide_row_count: u64,
    dna_rna_hybrid_row_count: u64,
    cyclic_pseudo_peptide_row_count: u64,
    peptide_nucleic_acid_row_count: u64,
    other_or_unreported_type_row_count: u64,
};

pub const AssemblySummary = struct {
    assembly: CategoryCount,
    assembly_gen: CategoryCount,
    operator_list: CategoryCount,
};

pub const SheetOrderSense = enum { parallel, antiparallel, unknown };

pub const StructSheetOrderSummary = struct {
    state: CategoryState = .not_reported,
    row_count: ?u64 = null,
    parallel_row_count: u64 = 0,
    antiparallel_row_count: u64 = 0,
    unknown_sense_row_count: u64 = 0,
};

pub const SecondaryStructureSummary = struct {
    struct_conf: CategoryCount,
    struct_sheet: CategoryCount,
    struct_sheet_range: CategoryCount,
    struct_sheet_order: StructSheetOrderSummary,
};

pub const NonpolySummary = struct {
    entity_mapping: CategoryCount,
    scheme: CategoryCount,
    distinct_present_comp_id_count: u64,
    mapping_distinct_present_comp_id_count: u64,
    scheme_distinct_present_comp_id_count: u64,
};

pub const Result = struct {
    allocator: std.mem.Allocator,
    struct_conn: StructConnSummary,
    unobserved_residues: UnobservedSummary,
    unobserved_atoms: UnobservedSummary,
    entity: EntityTypeSummary,
    struct_asym: StructAsymTypeSummary,
    entity_poly: EntityPolySummary,
    /// Declared `_entity_poly_seq` row inventory; not a residue count.
    entity_poly_seq: CategoryCount,
    assembly: AssemblySummary,
    secondary_structure: SecondaryStructureSummary,
    nonpoly: NonpolySummary,

    pub fn deinit(self: *Result) void {
        deinitEdges(self.allocator, self.struct_conn.edges);
        self.* = undefined;
    }
};

const EdgeKey = struct {
    conn_type: ConnType,
    a: []const u8,
    b: []const u8,
};

const EdgeContext = struct {
    pub fn hash(_: EdgeContext, key: EdgeKey) u64 {
        var hasher = std.hash.Wyhash.init(0);
        const type_byte = [_]u8{@intFromEnum(key.conn_type)};
        hasher.update(&type_byte);
        hasher.update(key.a);
        const separator = [_]u8{0};
        hasher.update(&separator);
        hasher.update(key.b);
        return hasher.final();
    }

    pub fn eql(_: EdgeContext, left: EdgeKey, right: EdgeKey) bool {
        return left.conn_type == right.conn_type and
            std.mem.eql(u8, left.a, right.a) and
            std.mem.eql(u8, left.b, right.b);
    }
};

const EdgeMap = std.HashMapUnmanaged(EdgeKey, u64, EdgeContext, 80);

const StructConnAccumulator = struct {
    state: CategoryState = .not_reported,
    row_count: u64 = 0,
    type_counts: [5]u64 = @splat(0),
    complete_pair_row_count: u64 = 0,
    missing_endpoint_row_count: u64 = 0,
    partner3_row_count: u64 = 0,
    edges: EdgeMap = .empty,

    fn deinit(self: *StructConnAccumulator, allocator: std.mem.Allocator) void {
        var iterator = self.edges.keyIterator();
        while (iterator.next()) |key| {
            allocator.free(key.a);
            allocator.free(key.b);
        }
        self.edges.deinit(allocator);
        self.* = .{};
    }
};

const UnobservedAccumulator = struct {
    state: CategoryState = .not_reported,
    row_count: u64 = 0,
    unobserved_row_count: u64 = 0,
    zero_occupancy_row_count: u64 = 0,
    unknown_occupancy_flag_row_count: u64 = 0,
    polymer_row_count: u64 = 0,
    nonpolymer_row_count: u64 = 0,
    unknown_polymer_flag_row_count: u64 = 0,

    fn add(self: *UnobservedAccumulator, row: UnobservedRow) void {
        self.state = .reported;
        self.row_count += 1;
        if (matches(row.occupancy_flag, "1"))
            self.unobserved_row_count += 1
        else if (matches(row.occupancy_flag, "0"))
            self.zero_occupancy_row_count += 1
        else
            self.unknown_occupancy_flag_row_count += 1;

        if (matchesIgnoreCase(row.polymer_flag, "Y"))
            self.polymer_row_count += 1
        else if (matchesIgnoreCase(row.polymer_flag, "N"))
            self.nonpolymer_row_count += 1
        else
            self.unknown_polymer_flag_row_count += 1;
    }

    fn summary(self: UnobservedAccumulator) UnobservedSummary {
        return .{
            .state = self.state,
            .row_count = if (self.state == .reported) self.row_count else null,
            .unobserved_row_count = self.unobserved_row_count,
            .zero_occupancy_row_count = self.zero_occupancy_row_count,
            .unknown_occupancy_flag_row_count = self.unknown_occupancy_flag_row_count,
            .polymer_row_count = self.polymer_row_count,
            .nonpolymer_row_count = self.nonpolymer_row_count,
            .unknown_polymer_flag_row_count = self.unknown_polymer_flag_row_count,
        };
    }
};

const EntityAccumulator = struct {
    counts: EntityTypeSummary = emptyEntitySummary(),
    by_id: std.StringHashMapUnmanaged(EntityType) = .empty,

    fn deinit(self: *EntityAccumulator, allocator: std.mem.Allocator) void {
        var iterator = self.by_id.keyIterator();
        while (iterator.next()) |key| allocator.free(key.*);
        self.by_id.deinit(allocator);
        self.* = .{};
    }
};

const StructAsymAccumulator = struct {
    state: CategoryState = .not_reported,
    row_count: u64 = 0,
    missing_entity_reference_row_count: u64 = 0,
    entity_reference_rows: std.StringHashMapUnmanaged(u64) = .empty,

    fn deinit(self: *StructAsymAccumulator, allocator: std.mem.Allocator) void {
        var iterator = self.entity_reference_rows.keyIterator();
        while (iterator.next()) |key| allocator.free(key.*);
        self.entity_reference_rows.deinit(allocator);
        self.* = .{};
    }
};

const NonpolyAccumulator = struct {
    entity_mapping: CategoryCount = .{},
    scheme: CategoryCount = .{},
    mapping_comp_ids: std.StringHashMapUnmanaged(void) = .empty,
    scheme_comp_ids: std.StringHashMapUnmanaged(void) = .empty,

    fn deinit(self: *NonpolyAccumulator, allocator: std.mem.Allocator) void {
        deinitStringSet(allocator, &self.mapping_comp_ids);
        deinitStringSet(allocator, &self.scheme_comp_ids);
        self.* = .{};
    }
};

pub const Accumulator = struct {
    allocator: std.mem.Allocator,
    struct_conn: StructConnAccumulator = .{},
    unobserved_residues: UnobservedAccumulator = .{},
    unobserved_atoms: UnobservedAccumulator = .{},
    entity: EntityAccumulator = .{},
    struct_asym: StructAsymAccumulator = .{},
    entity_poly: EntityPolySummary = emptyEntityPolySummary(),
    entity_poly_seq: CategoryCount = .{},
    assembly: AssemblySummary = .{ .assembly = .{}, .assembly_gen = .{}, .operator_list = .{} },
    secondary_structure: SecondaryStructureSummary = .{
        .struct_conf = .{},
        .struct_sheet = .{},
        .struct_sheet_range = .{},
        .struct_sheet_order = .{},
    },
    nonpoly: NonpolyAccumulator = .{},

    pub fn init(allocator: std.mem.Allocator) Accumulator {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Accumulator) void {
        self.struct_conn.deinit(self.allocator);
        self.entity.deinit(self.allocator);
        self.struct_asym.deinit(self.allocator);
        self.nonpoly.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn markStructConn(self: *Accumulator) void {
        self.struct_conn.state = .reported;
    }

    pub fn addStructConn(self: *Accumulator, row: StructConnRow) !void {
        const conn_type = classifyConnType(row.conn_type_id);
        const a_input = row.partner1_label_asym_id.presentText();
        const b_input = row.partner2_label_asym_id.presentText();
        var lookup_key: ?EdgeKey = null;
        var edge_is_new = false;
        if (a_input != null and b_input != null) {
            const ordered = canonicalPair(a_input.?, b_input.?);
            lookup_key = .{ .conn_type = conn_type, .a = ordered[0], .b = ordered[1] };
            edge_is_new = !self.struct_conn.edges.contains(lookup_key.?);
        }

        var owned_a: ?[]u8 = if (edge_is_new) try self.allocator.dupe(u8, lookup_key.?.a) else null;
        errdefer if (owned_a) |text| self.allocator.free(text);
        var owned_b: ?[]u8 = if (edge_is_new) try self.allocator.dupe(u8, lookup_key.?.b) else null;
        errdefer if (owned_b) |text| self.allocator.free(text);
        if (edge_is_new) try self.struct_conn.edges.ensureUnusedCapacity(self.allocator, 1);

        if (lookup_key) |key| {
            if (edge_is_new) {
                self.struct_conn.edges.putAssumeCapacityNoClobber(.{
                    .conn_type = key.conn_type,
                    .a = owned_a.?,
                    .b = owned_b.?,
                }, 1);
                owned_a = null;
                owned_b = null;
            } else {
                self.struct_conn.edges.getPtr(key).?.* += 1;
            }
            self.struct_conn.complete_pair_row_count += 1;
        } else {
            self.struct_conn.missing_endpoint_row_count += 1;
        }
        if (row.partner3_label_asym_id.presentText() != null) self.struct_conn.partner3_row_count += 1;
        self.struct_conn.state = .reported;
        self.struct_conn.row_count += 1;
        self.struct_conn.type_counts[@intFromEnum(conn_type)] += 1;
    }

    pub fn markUnobservedResidues(self: *Accumulator) void {
        self.unobserved_residues.state = .reported;
    }

    pub fn addUnobservedResidue(self: *Accumulator, row: UnobservedRow) void {
        self.unobserved_residues.add(row);
    }

    pub fn markUnobservedAtoms(self: *Accumulator) void {
        self.unobserved_atoms.state = .reported;
    }

    pub fn addUnobservedAtom(self: *Accumulator, row: UnobservedRow) void {
        self.unobserved_atoms.add(row);
    }

    pub fn markEntity(self: *Accumulator) void {
        self.entity.counts.state = .reported;
        if (self.entity.counts.row_count == null) self.entity.counts.row_count = 0;
    }

    pub fn addEntity(self: *Accumulator, row: EntityRow) !void {
        const entity_type = classifyEntityType(row.entity_type);
        const id = row.id.presentText();
        const is_new = if (id) |text| !self.entity.by_id.contains(text) else false;
        var owned_id: ?[]u8 = if (is_new) try self.allocator.dupe(u8, id.?) else null;
        errdefer if (owned_id) |text| self.allocator.free(text);
        if (is_new) try self.entity.by_id.ensureUnusedCapacity(self.allocator, 1);

        if (id) |text| {
            if (is_new) {
                self.entity.by_id.putAssumeCapacityNoClobber(owned_id.?, entity_type);
                owned_id = null;
            } else if (self.entity.by_id.getPtr(text)) |stored| {
                if (stored.* != entity_type) stored.* = .unknown;
            }
        }
        self.entity.counts.state = .reported;
        self.entity.counts.row_count = (self.entity.counts.row_count orelse 0) + 1;
        incrementEntityType(&self.entity.counts, entity_type, 1);
    }

    pub fn markStructAsym(self: *Accumulator) void {
        self.struct_asym.state = .reported;
    }

    pub fn addStructAsym(self: *Accumulator, row: StructAsymRow) !void {
        const entity_id = row.entity_id.presentText();
        const is_new = if (entity_id) |text| !self.struct_asym.entity_reference_rows.contains(text) else false;
        var owned_id: ?[]u8 = if (is_new) try self.allocator.dupe(u8, entity_id.?) else null;
        errdefer if (owned_id) |text| self.allocator.free(text);
        if (is_new) try self.struct_asym.entity_reference_rows.ensureUnusedCapacity(self.allocator, 1);

        if (entity_id) |text| {
            if (is_new) {
                self.struct_asym.entity_reference_rows.putAssumeCapacityNoClobber(owned_id.?, 1);
                owned_id = null;
            } else {
                self.struct_asym.entity_reference_rows.getPtr(text).?.* += 1;
            }
        } else {
            self.struct_asym.missing_entity_reference_row_count += 1;
        }
        self.struct_asym.state = .reported;
        self.struct_asym.row_count += 1;
    }

    pub fn markEntityPoly(self: *Accumulator) void {
        self.entity_poly.state = .reported;
        if (self.entity_poly.row_count == null) self.entity_poly.row_count = 0;
    }

    pub fn addEntityPoly(self: *Accumulator, polymer_type: Value) void {
        const bucket = classifyEntityPolyType(polymer_type);
        self.entity_poly.state = .reported;
        self.entity_poly.row_count = (self.entity_poly.row_count orelse 0) + 1;
        switch (bucket) {
            .polypeptide_d => self.entity_poly.polypeptide_d_row_count += 1,
            .polypeptide_l => self.entity_poly.polypeptide_l_row_count += 1,
            .polydeoxyribonucleotide => self.entity_poly.polydeoxyribonucleotide_row_count += 1,
            .polyribonucleotide => self.entity_poly.polyribonucleotide_row_count += 1,
            .dna_rna_hybrid => self.entity_poly.dna_rna_hybrid_row_count += 1,
            .cyclic_pseudo_peptide => self.entity_poly.cyclic_pseudo_peptide_row_count += 1,
            .peptide_nucleic_acid => self.entity_poly.peptide_nucleic_acid_row_count += 1,
            .other_or_unreported => self.entity_poly.other_or_unreported_type_row_count += 1,
        }
    }

    pub fn markEntityPolySeq(self: *Accumulator) void {
        self.entity_poly_seq.mark();
    }

    /// Counts one reported `_entity_poly_seq` row without interpreting it as a
    /// distinct residue or sequence position.
    pub fn addEntityPolySeq(self: *Accumulator) void {
        self.entity_poly_seq.addRow();
    }

    pub fn markAssembly(self: *Accumulator) void {
        self.assembly.assembly.mark();
    }

    pub fn addAssembly(self: *Accumulator) void {
        self.assembly.assembly.addRow();
    }

    pub fn markAssemblyGen(self: *Accumulator) void {
        self.assembly.assembly_gen.mark();
    }

    pub fn addAssemblyGen(self: *Accumulator) void {
        self.assembly.assembly_gen.addRow();
    }

    pub fn markOperatorList(self: *Accumulator) void {
        self.assembly.operator_list.mark();
    }

    pub fn addOperator(self: *Accumulator) void {
        self.assembly.operator_list.addRow();
    }

    pub fn markStructConf(self: *Accumulator) void {
        self.secondary_structure.struct_conf.mark();
    }

    pub fn addStructConf(self: *Accumulator) void {
        self.secondary_structure.struct_conf.addRow();
    }

    pub fn markStructSheet(self: *Accumulator) void {
        self.secondary_structure.struct_sheet.mark();
    }

    pub fn addStructSheet(self: *Accumulator) void {
        self.secondary_structure.struct_sheet.addRow();
    }

    pub fn markStructSheetRange(self: *Accumulator) void {
        self.secondary_structure.struct_sheet_range.mark();
    }

    pub fn addStructSheetRange(self: *Accumulator) void {
        self.secondary_structure.struct_sheet_range.addRow();
    }

    pub fn markStructSheetOrder(self: *Accumulator) void {
        const order = &self.secondary_structure.struct_sheet_order;
        order.state = .reported;
        if (order.row_count == null) order.row_count = 0;
    }

    pub fn addStructSheetOrder(self: *Accumulator, sense: Value) void {
        const order = &self.secondary_structure.struct_sheet_order;
        order.state = .reported;
        order.row_count = (order.row_count orelse 0) + 1;
        switch (classifySheetOrderSense(sense)) {
            .parallel => order.parallel_row_count += 1,
            .antiparallel => order.antiparallel_row_count += 1,
            .unknown => order.unknown_sense_row_count += 1,
        }
    }

    pub fn markNonpolyEntityMapping(self: *Accumulator) void {
        self.nonpoly.entity_mapping.mark();
    }

    pub fn addNonpolyEntityMapping(self: *Accumulator, comp_id: Value) !void {
        try addStringSetValue(self.allocator, &self.nonpoly.mapping_comp_ids, comp_id);
        self.nonpoly.entity_mapping.addRow();
    }

    pub fn markNonpolyScheme(self: *Accumulator) void {
        self.nonpoly.scheme.mark();
    }

    pub fn addNonpolyScheme(self: *Accumulator, comp_id: Value) !void {
        try addStringSetValue(self.allocator, &self.nonpoly.scheme_comp_ids, comp_id);
        self.nonpoly.scheme.addRow();
    }

    pub fn result(self: *const Accumulator) !Result {
        const edges = try copySortedEdges(self.allocator, &self.struct_conn.edges);
        errdefer deinitEdges(self.allocator, edges);
        return .{
            .allocator = self.allocator,
            .struct_conn = .{
                .state = self.struct_conn.state,
                .row_count = if (self.struct_conn.state == .reported) self.struct_conn.row_count else null,
                .covalent_row_count = self.struct_conn.type_counts[@intFromEnum(ConnType.covalent)],
                .disulfide_row_count = self.struct_conn.type_counts[@intFromEnum(ConnType.disulfide)],
                .metal_coordination_row_count = self.struct_conn.type_counts[@intFromEnum(ConnType.metal_coordination)],
                .hydrogen_bond_row_count = self.struct_conn.type_counts[@intFromEnum(ConnType.hydrogen_bond)],
                .other_or_unreported_type_row_count = self.struct_conn.type_counts[@intFromEnum(ConnType.other_or_unreported)],
                .complete_pair_row_count = self.struct_conn.complete_pair_row_count,
                .missing_endpoint_row_count = self.struct_conn.missing_endpoint_row_count,
                .partner3_row_count = self.struct_conn.partner3_row_count,
                .edges = edges,
            },
            .unobserved_residues = self.unobserved_residues.summary(),
            .unobserved_atoms = self.unobserved_atoms.summary(),
            .entity = self.entity.counts,
            .struct_asym = structAsymSummary(self),
            .entity_poly = self.entity_poly,
            .entity_poly_seq = self.entity_poly_seq,
            .assembly = self.assembly,
            .secondary_structure = self.secondary_structure,
            .nonpoly = nonpolySummary(&self.nonpoly),
        };
    }
};

fn emptyEntitySummary() EntityTypeSummary {
    return .{
        .state = .not_reported,
        .row_count = null,
        .polymer_row_count = 0,
        .nonpolymer_row_count = 0,
        .macrolide_row_count = 0,
        .water_row_count = 0,
        .branched_row_count = 0,
        .unknown_type_row_count = 0,
    };
}

fn emptyEntityPolySummary() EntityPolySummary {
    return .{
        .state = .not_reported,
        .row_count = null,
        .polypeptide_d_row_count = 0,
        .polypeptide_l_row_count = 0,
        .polydeoxyribonucleotide_row_count = 0,
        .polyribonucleotide_row_count = 0,
        .dna_rna_hybrid_row_count = 0,
        .cyclic_pseudo_peptide_row_count = 0,
        .peptide_nucleic_acid_row_count = 0,
        .other_or_unreported_type_row_count = 0,
    };
}

fn classifyConnType(value: Value) ConnType {
    if (matchesIgnoreCase(value, "covale")) return .covalent;
    if (matchesIgnoreCase(value, "disulf")) return .disulfide;
    if (matchesIgnoreCase(value, "metalc")) return .metal_coordination;
    if (matchesIgnoreCase(value, "hydrog")) return .hydrogen_bond;
    return .other_or_unreported;
}

fn classifyEntityType(value: Value) EntityType {
    if (matchesIgnoreCase(value, "polymer")) return .polymer;
    if (matchesIgnoreCase(value, "non-polymer")) return .nonpolymer;
    if (matchesIgnoreCase(value, "macrolide")) return .macrolide;
    if (matchesIgnoreCase(value, "water")) return .water;
    if (matchesIgnoreCase(value, "branched")) return .branched;
    return .unknown;
}

fn classifySheetOrderSense(value: Value) SheetOrderSense {
    if (matchesIgnoreCase(value, "parallel")) return .parallel;
    if (matchesIgnoreCase(value, "anti-parallel")) return .antiparallel;
    return .unknown;
}

fn classifyEntityPolyType(value: Value) EntityPolyType {
    if (matchesIgnoreCase(value, "polypeptide(D)")) return .polypeptide_d;
    if (matchesIgnoreCase(value, "polypeptide(L)")) return .polypeptide_l;
    if (matchesIgnoreCase(value, "polydeoxyribonucleotide")) return .polydeoxyribonucleotide;
    if (matchesIgnoreCase(value, "polyribonucleotide")) return .polyribonucleotide;
    if (matchesIgnoreCase(value, "polydeoxyribonucleotide/polyribonucleotide hybrid")) return .dna_rna_hybrid;
    if (matchesIgnoreCase(value, "cyclic-pseudo-peptide")) return .cyclic_pseudo_peptide;
    if (matchesIgnoreCase(value, "peptide nucleic acid")) return .peptide_nucleic_acid;
    return .other_or_unreported;
}

fn incrementEntityType(summary: anytype, entity_type: EntityType, count: u64) void {
    switch (entity_type) {
        .polymer => summary.polymer_row_count += count,
        .nonpolymer => summary.nonpolymer_row_count += count,
        .macrolide => summary.macrolide_row_count += count,
        .water => summary.water_row_count += count,
        .branched => summary.branched_row_count += count,
        .unknown => summary.unknown_type_row_count += count,
    }
}

fn structAsymSummary(self: *const Accumulator) StructAsymTypeSummary {
    var summary: StructAsymTypeSummary = .{
        .state = self.struct_asym.state,
        .row_count = if (self.struct_asym.state == .reported) self.struct_asym.row_count else null,
        .polymer_row_count = 0,
        .nonpolymer_row_count = 0,
        .macrolide_row_count = 0,
        .water_row_count = 0,
        .branched_row_count = 0,
        .unknown_type_row_count = self.struct_asym.missing_entity_reference_row_count,
        .unresolved_entity_reference_row_count = self.struct_asym.missing_entity_reference_row_count,
    };
    var iterator = self.struct_asym.entity_reference_rows.iterator();
    while (iterator.next()) |entry| {
        const count = entry.value_ptr.*;
        if (self.entity.by_id.get(entry.key_ptr.*)) |entity_type| {
            incrementEntityType(&summary, entity_type, count);
        } else {
            summary.unknown_type_row_count += count;
            summary.unresolved_entity_reference_row_count += count;
        }
    }
    return summary;
}

fn nonpolySummary(self: *const NonpolyAccumulator) NonpolySummary {
    var union_count = self.mapping_comp_ids.count();
    var iterator = self.scheme_comp_ids.keyIterator();
    while (iterator.next()) |key| {
        if (!self.mapping_comp_ids.contains(key.*)) union_count += 1;
    }
    return .{
        .entity_mapping = self.entity_mapping,
        .scheme = self.scheme,
        .distinct_present_comp_id_count = @intCast(union_count),
        .mapping_distinct_present_comp_id_count = @intCast(self.mapping_comp_ids.count()),
        .scheme_distinct_present_comp_id_count = @intCast(self.scheme_comp_ids.count()),
    };
}

fn matches(value: Value, expected: []const u8) bool {
    const text = value.presentText() orelse return false;
    return std.mem.eql(u8, text, expected);
}

fn matchesIgnoreCase(value: Value, expected: []const u8) bool {
    const text = value.presentText() orelse return false;
    return std.ascii.eqlIgnoreCase(text, expected);
}

fn canonicalPair(a: []const u8, b: []const u8) [2][]const u8 {
    return if (std.mem.order(u8, a, b) == .gt) .{ b, a } else .{ a, b };
}

fn addStringSetValue(
    allocator: std.mem.Allocator,
    set: *std.StringHashMapUnmanaged(void),
    value: Value,
) !void {
    const text = value.presentText() orelse return;
    if (set.contains(text)) return;
    var owned: ?[]u8 = try allocator.dupe(u8, text);
    errdefer if (owned) |bytes| allocator.free(bytes);
    try set.ensureUnusedCapacity(allocator, 1);
    set.putAssumeCapacityNoClobber(owned.?, {});
    owned = null;
}

fn deinitStringSet(allocator: std.mem.Allocator, set: *std.StringHashMapUnmanaged(void)) void {
    var iterator = set.keyIterator();
    while (iterator.next()) |key| allocator.free(key.*);
    set.deinit(allocator);
}

fn copySortedEdges(allocator: std.mem.Allocator, source: *const EdgeMap) ![]StructConnEdge {
    const edges = try allocator.alloc(StructConnEdge, source.count());
    var initialized: usize = 0;
    errdefer {
        for (edges[0..initialized]) |edge| {
            allocator.free(edge.label_asym_id_a);
            allocator.free(edge.label_asym_id_b);
        }
        allocator.free(edges);
    }
    var iterator = source.iterator();
    while (iterator.next()) |entry| {
        var a: ?[]u8 = try allocator.dupe(u8, entry.key_ptr.a);
        errdefer if (a) |text| allocator.free(text);
        const b = try allocator.dupe(u8, entry.key_ptr.b);
        edges[initialized] = .{
            .conn_type = entry.key_ptr.conn_type,
            .label_asym_id_a = a.?,
            .label_asym_id_b = b,
            .row_count = entry.value_ptr.*,
        };
        a = null;
        initialized += 1;
    }
    std.mem.sort(StructConnEdge, edges, {}, edgeLessThan);
    return edges;
}

fn edgeLessThan(_: void, left: StructConnEdge, right: StructConnEdge) bool {
    const left_type = @intFromEnum(left.conn_type);
    const right_type = @intFromEnum(right.conn_type);
    if (left_type != right_type) return left_type < right_type;
    const a_order = std.mem.order(u8, left.label_asym_id_a, right.label_asym_id_a);
    if (a_order != .eq) return a_order == .lt;
    return std.mem.order(u8, left.label_asym_id_b, right.label_asym_id_b) == .lt;
}

fn deinitEdges(allocator: std.mem.Allocator, edges: []StructConnEdge) void {
    for (edges) |edge| {
        allocator.free(edge.label_asym_id_a);
        allocator.free(edge.label_asym_id_b);
    }
    allocator.free(edges);
}

test "category presence distinguishes not-reported from reported zero rows" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    accumulator.markStructConn();
    accumulator.markUnobservedResidues();
    accumulator.markEntity();
    accumulator.markStructAsym();
    accumulator.markEntityPoly();
    accumulator.markEntityPolySeq();
    accumulator.markAssembly();
    accumulator.markAssemblyGen();
    accumulator.markOperatorList();
    accumulator.markStructConf();
    accumulator.markStructSheet();
    accumulator.markStructSheetRange();
    accumulator.markStructSheetOrder();
    accumulator.markNonpolyEntityMapping();
    accumulator.markNonpolyScheme();

    var actual = try accumulator.result();
    defer actual.deinit();
    try std.testing.expectEqual(CategoryState.reported, actual.struct_conn.state);
    try std.testing.expectEqual(@as(u64, 0), actual.struct_conn.row_count);
    try std.testing.expectEqual(CategoryState.reported, actual.unobserved_residues.state);
    try std.testing.expectEqual(CategoryState.not_reported, actual.unobserved_atoms.state);
    try std.testing.expectEqual(CategoryState.reported, actual.entity.state);
    try std.testing.expectEqual(CategoryState.reported, actual.struct_asym.state);
    try std.testing.expectEqual(CategoryState.reported, actual.entity_poly.state);
    try std.testing.expectEqual(CategoryState.reported, actual.entity_poly_seq.state);
    try std.testing.expectEqual(CategoryState.reported, actual.assembly.assembly.state);
    try std.testing.expectEqual(CategoryState.reported, actual.secondary_structure.struct_sheet_order.state);
    try std.testing.expectEqual(CategoryState.reported, actual.nonpoly.scheme.state);
}

test "sheet-order sense buckets partition reported rows" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();

    accumulator.addStructSheetOrder(Value.fromPresent("parallel"));
    accumulator.addStructSheetOrder(Value.fromPresent("anti-parallel"));
    accumulator.addStructSheetOrder(Value.fromPresent("Anti-Parallel"));
    // The dictionary spells the value with a hyphen; anything else is not
    // guessed at.
    accumulator.addStructSheetOrder(Value.fromPresent("antiparallel"));
    accumulator.addStructSheetOrder(Value.fromPresent(""));
    accumulator.addStructSheetOrder(.unknown);
    accumulator.addStructSheetOrder(.not_applicable);
    accumulator.addStructSheetOrder(.absent);

    var actual = try accumulator.result();
    defer actual.deinit();
    const order = actual.secondary_structure.struct_sheet_order;
    try std.testing.expectEqual(CategoryState.reported, order.state);
    try std.testing.expectEqual(@as(u64, 8), order.row_count.?);
    try std.testing.expectEqual(@as(u64, 1), order.parallel_row_count);
    try std.testing.expectEqual(@as(u64, 2), order.antiparallel_row_count);
    try std.testing.expectEqual(@as(u64, 5), order.unknown_sense_row_count);
}

test "struct_conn buckets and canonical edges are deterministic" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();

    try accumulator.addStructConn(.{
        .conn_type_id = Value.fromPresent("covale"),
        .partner1_label_asym_id = Value.fromPresent("B"),
        .partner2_label_asym_id = Value.fromPresent("A"),
    });
    try accumulator.addStructConn(.{
        .conn_type_id = Value.fromPresent("COVALE"),
        .partner1_label_asym_id = Value.fromPresent("A"),
        .partner2_label_asym_id = Value.fromPresent("B"),
        .partner3_label_asym_id = Value.fromPresent("C"),
    });
    try accumulator.addStructConn(.{
        .conn_type_id = Value.fromPresent("metalc"),
        .partner1_label_asym_id = Value.fromPresent("D"),
        .partner2_label_asym_id = Value.fromPresent("D"),
    });
    try accumulator.addStructConn(.{
        .conn_type_id = .unknown,
        .partner1_label_asym_id = Value.fromPresent("A"),
        .partner2_label_asym_id = .unknown,
    });

    var actual = try accumulator.result();
    defer actual.deinit();
    try std.testing.expectEqual(@as(u64, 4), actual.struct_conn.row_count);
    try std.testing.expectEqual(@as(u64, 2), actual.struct_conn.covalent_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.struct_conn.metal_coordination_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.struct_conn.other_or_unreported_type_row_count);
    try std.testing.expectEqual(@as(u64, 3), actual.struct_conn.complete_pair_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.struct_conn.missing_endpoint_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.struct_conn.partner3_row_count);
    try std.testing.expectEqual(@as(usize, 2), actual.struct_conn.edges.len);
    try std.testing.expectEqual(ConnType.covalent, actual.struct_conn.edges[0].conn_type);
    try std.testing.expectEqualStrings("A", actual.struct_conn.edges[0].label_asym_id_a);
    try std.testing.expectEqualStrings("B", actual.struct_conn.edges[0].label_asym_id_b);
    try std.testing.expectEqual(@as(u64, 2), actual.struct_conn.edges[0].row_count);
    try std.testing.expectEqual(ConnType.metal_coordination, actual.struct_conn.edges[1].conn_type);
}

test "unobserved residue and atom flags form independent row partitions" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    accumulator.addUnobservedResidue(.{ .occupancy_flag = Value.fromPresent("1"), .polymer_flag = Value.fromPresent("Y") });
    accumulator.addUnobservedResidue(.{ .occupancy_flag = Value.fromPresent("0"), .polymer_flag = Value.fromPresent("N") });
    accumulator.addUnobservedResidue(.{ .occupancy_flag = .unknown, .polymer_flag = .not_applicable });
    accumulator.addUnobservedAtom(.{ .occupancy_flag = Value.fromPresent("1"), .polymer_flag = Value.fromPresent("N") });

    var actual = try accumulator.result();
    defer actual.deinit();
    try std.testing.expectEqual(@as(u64, 3), actual.unobserved_residues.row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.unobserved_residues.unobserved_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.unobserved_residues.zero_occupancy_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.unobserved_residues.unknown_occupancy_flag_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.unobserved_residues.polymer_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.unobserved_residues.nonpolymer_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.unobserved_residues.unknown_polymer_flag_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.unobserved_atoms.unobserved_row_count);
}

test "entity to struct_asym join is independent of category order" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    try accumulator.addStructAsym(.{ .entity_id = Value.fromPresent("2") });
    try accumulator.addStructAsym(.{ .entity_id = Value.fromPresent("1") });
    try accumulator.addStructAsym(.{ .entity_id = Value.fromPresent("1") });
    try accumulator.addStructAsym(.{ .entity_id = Value.fromPresent("missing") });
    try accumulator.addStructAsym(.{ .entity_id = .unknown });
    try accumulator.addEntity(.{ .id = Value.fromPresent("1"), .entity_type = Value.fromPresent("polymer") });
    try accumulator.addEntity(.{ .id = Value.fromPresent("2"), .entity_type = Value.fromPresent("water") });

    var actual = try accumulator.result();
    defer actual.deinit();
    try std.testing.expectEqual(@as(u64, 2), actual.entity.row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.entity.polymer_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.entity.water_row_count);
    try std.testing.expectEqual(@as(u64, 5), actual.struct_asym.row_count);
    try std.testing.expectEqual(@as(u64, 2), actual.struct_asym.polymer_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.struct_asym.water_row_count);
    try std.testing.expectEqual(@as(u64, 2), actual.struct_asym.unknown_type_row_count);
    try std.testing.expectEqual(@as(u64, 2), actual.struct_asym.unresolved_entity_reference_row_count);
}

test "polymer and annotation row buckets avoid scientific over-inference" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    accumulator.addEntityPoly(Value.fromPresent("polypeptide(L)"));
    accumulator.addEntityPoly(Value.fromPresent("polyribonucleotide"));
    accumulator.addEntityPoly(Value.fromPresent("future polymer type"));
    accumulator.addEntityPolySeq();
    accumulator.addEntityPolySeq();
    accumulator.addAssembly();
    accumulator.addAssemblyGen();
    accumulator.addAssemblyGen();
    accumulator.addOperator();
    accumulator.addStructConf();
    accumulator.addStructSheet();
    accumulator.addStructSheetRange();
    accumulator.addStructSheetRange();
    accumulator.addStructSheetOrder(Value.fromPresent("anti-parallel"));

    var actual = try accumulator.result();
    defer actual.deinit();
    try std.testing.expectEqual(@as(u64, 1), actual.entity_poly.polypeptide_l_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.entity_poly.polyribonucleotide_row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.entity_poly.other_or_unreported_type_row_count);
    try std.testing.expectEqual(@as(u64, 2), actual.entity_poly_seq.row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.assembly.assembly.row_count);
    try std.testing.expectEqual(@as(u64, 2), actual.assembly.assembly_gen.row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.assembly.operator_list.row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.secondary_structure.struct_conf.row_count);
    try std.testing.expectEqual(@as(u64, 2), actual.secondary_structure.struct_sheet_range.row_count);
}

test "nonpoly mapping and scheme retain only distinct component IDs" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    try accumulator.addNonpolyEntityMapping(Value.fromPresent("ATP"));
    try accumulator.addNonpolyEntityMapping(Value.fromPresent("ATP"));
    try accumulator.addNonpolyEntityMapping(.unknown);
    try accumulator.addNonpolyScheme(Value.fromPresent("ATP"));
    try accumulator.addNonpolyScheme(Value.fromPresent("MG"));

    var actual = try accumulator.result();
    defer actual.deinit();
    try std.testing.expectEqual(@as(u64, 3), actual.nonpoly.entity_mapping.row_count);
    try std.testing.expectEqual(@as(u64, 2), actual.nonpoly.scheme.row_count);
    try std.testing.expectEqual(@as(u64, 1), actual.nonpoly.mapping_distinct_present_comp_id_count);
    try std.testing.expectEqual(@as(u64, 2), actual.nonpoly.scheme_distinct_present_comp_id_count);
    try std.testing.expectEqual(@as(u64, 2), actual.nonpoly.distinct_present_comp_id_count);
}
