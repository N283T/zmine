//! The molecule of a chemical component block, as a canonical SMILES.
//!
//! `Collector` receives the parser events of one block at a time and keeps
//! the columns of `chem_comp_atom` and `chem_comp_bond` that a molecule is
//! built from. `finish` hands them to zchem, which builds the molecule the
//! way `zchem ccd --lenient` does: hydrogens as listed, stereo from the
//! ideal coordinates (the model ones when the ideal set is incomplete), and
//! what the valence and aromaticity checks reject kept as written and named
//! in `Molecule.warnings`. The same molecule gives the descriptors of
//! `Molecule.descriptors`. See `docs/CHEM_DOMAIN.md`.

const std = @import("std");
const zchem = @import("zchem");
const cif = @import("../cif/parser.zig");

pub const Warnings = zchem.mol.AtomWarnings;

/// The names of the warnings zchem can attach to a molecule, in bit order.
pub const warning_names = blk: {
    var names: []const []const u8 = &.{};
    const info = @typeInfo(Warnings).@"struct";
    for (info.field_names, info.field_types) |name, field_type| {
        if (field_type == bool) names = names ++ .{@as([]const u8, name)};
    }
    break :blk names;
};

/// Whether warning `index` of `warning_names` is set.
pub fn hasWarning(warnings: Warnings, index: usize) bool {
    inline for (warning_names, 0..) |name, at| {
        if (at == index) return @field(warnings, name);
    }
    unreachable;
}

/// What zchem computes from a molecule, as RDKit's functions of the same
/// meaning do (`docs/CHEM_DOMAIN.md` names them). A value zchem cannot
/// compute is NaN for a real and null for the SA score.
pub const Descriptors = struct {
    formula: []u8,
    mol_weight: f64,
    exact_mass: f64,
    formal_charge: i32,
    heavy_atoms: u32,
    heteroatoms: u32,
    rings: u32,
    aromatic_rings: u32,
    rotatable_bonds: u32,
    h_bond_donors: u32,
    h_bond_acceptors: u32,
    lipinski_donors: u32,
    lipinski_acceptors: u32,
    tpsa: f64,
    logp: f64,
    molar_refractivity: f64,
    fraction_csp3: f64,
    stereocenters: u32,
    unspecified_stereocenters: u32,
    qed: f64,
    sa_score: ?f64,
};

pub const Molecule = struct {
    /// `chem_comp.id` as written; null when the block does not give one.
    comp_id: ?[]u8,
    /// Null when no molecule could be built; `failure` then says why.
    canonical_smiles: ?[]u8,
    warnings: Warnings,
    failure: ?[]u8,
    /// Null exactly when `canonical_smiles` is.
    descriptors: ?Descriptors = null,

    pub fn deinit(self: *Molecule, allocator: std.mem.Allocator) void {
        if (self.comp_id) |text| allocator.free(text);
        if (self.canonical_smiles) |text| allocator.free(text);
        if (self.failure) |text| allocator.free(text);
        if (self.descriptors) |found| allocator.free(found.formula);
        self.* = undefined;
    }
};

/// The models the descriptors need, built once and kept for every block.
const Models = struct {
    crippen: zchem.crippen.Model,
    qed: zchem.qed.Model,
    sascore: zchem.sascore.Model,

    fn init(allocator: std.mem.Allocator) !Models {
        var crippen = try zchem.crippen.Model.init(allocator);
        errdefer crippen.deinit();
        var qed = try zchem.qed.Model.init(allocator);
        errdefer qed.deinit();
        return .{ .crippen = crippen, .qed = qed, .sascore = try zchem.sascore.Model.init(allocator) };
    }

    fn deinit(self: *Models) void {
        self.sascore.deinit();
        self.qed.deinit();
        self.crippen.deinit();
        self.* = undefined;
    }

    /// The descriptors of `mol`, the formula in `arena`.
    fn compute(self: *const Models, arena: std.mem.Allocator, mol: *zchem.Mol) !Descriptors {
        const basic = try zchem.descriptors.calcAll(arena, mol);
        const crippen = try self.crippen.calc(arena, mol);
        return .{
            .formula = basic.formula,
            .mol_weight = basic.mol_weight,
            .exact_mass = basic.exact_mass,
            .formal_charge = basic.formal_charge,
            .heavy_atoms = basic.heavy_atoms,
            .heteroatoms = basic.heteroatoms,
            .rings = basic.rings,
            .aromatic_rings = basic.aromatic_rings,
            .rotatable_bonds = basic.rotatable_bonds,
            .h_bond_donors = basic.h_bond_donors,
            .h_bond_acceptors = basic.h_bond_acceptors,
            .lipinski_donors = basic.lipinski_donors,
            .lipinski_acceptors = basic.lipinski_acceptors,
            .tpsa = basic.tpsa,
            .logp = crippen.logp,
            .molar_refractivity = crippen.mr,
            .fraction_csp3 = basic.fraction_csp3,
            .stereocenters = basic.stereocenters,
            .unspecified_stereocenters = basic.unspecified_stereocenters,
            .qed = try self.qed.calc(arena, mol, &self.crippen, zchem.qed.weights_mean),
            .sa_score = try self.sascore.calc(arena, mol),
        };
    }
};

const AtomItem = enum {
    atom_id,
    type_symbol,
    charge,
    pdbx_model_Cartn_x_ideal,
    pdbx_model_Cartn_y_ideal,
    pdbx_model_Cartn_z_ideal,
    model_Cartn_x,
    model_Cartn_y,
    model_Cartn_z,
};

const BondItem = enum { atom_id_1, atom_id_2, value_order };

const atom_prefix = "_chem_comp_atom.";
const bond_prefix = "_chem_comp_bond.";
const comp_id_name = "_chem_comp.id";

/// The values of one category by column; null is a CIF `.` or `?`. Every
/// column a row did not set holds null for it.
fn Table(comptime Item: type) type {
    return struct {
        const Self = @This();
        const width = @typeInfo(Item).@"enum".field_names.len;

        columns: [width]std.ArrayListUnmanaged(?[]const u8) = @splat(.empty),
        seen: [width]bool = @splat(false),
        rows: usize = 0,

        fn slot(name: []const u8) ?u8 {
            const info = @typeInfo(Item).@"enum";
            inline for (info.field_names, info.field_values) |field_name, value| {
                if (std.ascii.eqlIgnoreCase(name, field_name)) return value;
            }
            return null;
        }

        fn addRow(self: *Self, arena: std.mem.Allocator) !void {
            for (&self.columns) |*column| try column.append(arena, null);
            self.rows += 1;
        }

        fn set(self: *Self, arena: std.mem.Allocator, index: u8, value: cif.Value) !void {
            self.seen[index] = true;
            self.columns[index].items[self.rows - 1] = switch (value.state) {
                .present => try arena.dupe(u8, value.text),
                .not_applicable, .unknown => null,
            };
        }

        fn values(self: *const Self, item: Item) ?[]const ?[]const u8 {
            const index = @backingInt(item);
            return if (self.seen[index]) self.columns[index].items else null;
        }
    };
}

const Route = struct {
    table: enum { atom, bond },
    slot: u8,
    /// Whether this is the first routed column of its table, where a new
    /// row starts.
    starts_row: bool,
};

pub const Collector = struct {
    /// Everything of the current block; reset at each block.
    arena: std.heap.ArenaAllocator,
    atoms: Table(AtomItem) = .{},
    bonds: Table(BondItem) = .{},
    comp_id: ?[]const u8 = null,
    /// Whether the block names a component or lists atoms.
    is_component: bool = false,
    /// One entry per header of the current loop. It outlives the blocks.
    routes: std.ArrayListUnmanaged(?Route) = .empty,
    /// Built at the first molecule.
    models: ?Models = null,
    gpa: std.mem.Allocator,

    pub fn init(gpa: std.mem.Allocator) Collector {
        return .{ .arena = .init(gpa), .gpa = gpa };
    }

    pub fn deinit(self: *Collector) void {
        if (self.models) |*models| models.deinit();
        self.routes.deinit(self.gpa);
        self.arena.deinit();
        self.* = undefined;
    }

    /// Forget the current block.
    pub fn reset(self: *Collector) void {
        _ = self.arena.reset(.retain_capacity);
        self.atoms = .{};
        self.bonds = .{};
        self.comp_id = null;
        self.is_component = false;
        self.routes.clearRetainingCapacity();
    }

    /// Routes the columns of a new loop and marks the ones it needs in
    /// `selected`, which has one entry per header. A data name repeated
    /// within the loop keeps its first column.
    pub fn configureLoop(self: *Collector, headers: []const cif.Header, selected: []bool) !void {
        std.debug.assert(headers.len == selected.len);
        self.routes.clearRetainingCapacity();
        try self.routes.ensureTotalCapacity(self.gpa, headers.len);
        var atom_started = false;
        var bond_started = false;
        var atom_taken: [Table(AtomItem).width]bool = @splat(false);
        var bond_taken: [Table(BondItem).width]bool = @splat(false);
        for (headers, selected) |header, *is_selected| {
            const route: ?Route = if (std.ascii.startsWithIgnoreCase(header.name, atom_prefix)) blk: {
                const slot = Table(AtomItem).slot(header.name[atom_prefix.len..]) orelse break :blk null;
                if (atom_taken[slot]) break :blk null;
                atom_taken[slot] = true;
                defer atom_started = true;
                break :blk .{ .table = .atom, .slot = slot, .starts_row = !atom_started };
            } else if (std.ascii.startsWithIgnoreCase(header.name, bond_prefix)) blk: {
                const slot = Table(BondItem).slot(header.name[bond_prefix.len..]) orelse break :blk null;
                if (bond_taken[slot]) break :blk null;
                bond_taken[slot] = true;
                defer bond_started = true;
                break :blk .{ .table = .bond, .slot = slot, .starts_row = !bond_started };
            } else null;
            self.routes.appendAssumeCapacity(route);
            if (route != null) is_selected.* = true;
        }
    }

    pub fn acceptLoopValue(self: *Collector, loop_value: cif.LoopValue) !void {
        const route = self.routes.items[loop_value.column_index] orelse return;
        const arena = self.arena.allocator();
        switch (route.table) {
            .atom => {
                if (route.starts_row) try self.atoms.addRow(arena);
                try self.atoms.set(arena, route.slot, loop_value.value);
                self.is_component = true;
            },
            .bond => {
                if (route.starts_row) try self.bonds.addRow(arena);
                try self.bonds.set(arena, route.slot, loop_value.value);
            },
        }
    }

    /// Scalar items of a category form its one row. A data name repeated
    /// within the block keeps its first value.
    pub fn acceptScalar(self: *Collector, item: cif.ScalarItem) !void {
        const arena = self.arena.allocator();
        if (std.ascii.eqlIgnoreCase(item.name, comp_id_name)) {
            self.is_component = true;
            if (self.comp_id == null and item.value.state == .present) {
                self.comp_id = try arena.dupe(u8, item.value.text);
            }
        } else if (std.ascii.startsWithIgnoreCase(item.name, atom_prefix)) {
            const slot = Table(AtomItem).slot(item.name[atom_prefix.len..]) orelse return;
            if (self.atoms.rows == 0) try self.atoms.addRow(arena);
            if (self.atoms.rows != 1 or self.atoms.seen[slot]) return;
            try self.atoms.set(arena, slot, item.value);
            self.is_component = true;
        } else if (std.ascii.startsWithIgnoreCase(item.name, bond_prefix)) {
            const slot = Table(BondItem).slot(item.name[bond_prefix.len..]) orelse return;
            if (self.bonds.rows == 0) try self.bonds.addRow(arena);
            if (self.bonds.rows != 1 or self.bonds.seen[slot]) return;
            try self.bonds.set(arena, slot, item.value);
        }
    }

    /// The molecule of the current block, owned by `allocator`; null for a
    /// block that is not a component, which neither names one in
    /// `chem_comp.id` nor has `chem_comp_atom` rows.
    pub fn finish(self: *Collector, allocator: std.mem.Allocator) error{OutOfMemory}!?Molecule {
        if (!self.is_component) return null;
        const comp_id = if (self.comp_id) |text| try allocator.dupe(u8, text) else null;
        errdefer if (comp_id) |text| allocator.free(text);
        var molecule: Molecule = .{ .comp_id = comp_id, .canonical_smiles = null, .warnings = .{}, .failure = null };
        var failure: Failure = .{};
        if (self.build(&failure)) |built| {
            molecule.canonical_smiles = try allocator.dupe(u8, built.smiles);
            errdefer allocator.free(molecule.canonical_smiles.?);
            molecule.warnings = built.warnings;
            var descriptors = built.descriptors;
            descriptors.formula = try allocator.dupe(u8, built.descriptors.formula);
            molecule.descriptors = descriptors;
        } else |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NoMolecule => molecule.failure = try failure.textAlloc(allocator),
        }
        return molecule;
    }

    const Built = struct { smiles: []const u8, warnings: Warnings, descriptors: Descriptors };

    /// Why no molecule was built: a message, and the value or the atom it
    /// is about when there is one.
    const Failure = struct {
        message: []const u8 = "",
        value: []const u8 = "",
        atom: []const u8 = "",

        fn textAlloc(self: Failure, allocator: std.mem.Allocator) ![]u8 {
            if (self.value.len != 0) return std.fmt.allocPrint(allocator, "{s} '{s}'", .{ self.message, self.value });
            if (self.atom.len != 0) return std.fmt.allocPrint(allocator, "{s} (atom {s})", .{ self.message, self.atom });
            return allocator.dupe(u8, self.message);
        }
    };

    fn fail(failure: *Failure, message: []const u8, value: []const u8) error{NoMolecule} {
        failure.* = .{ .message = message, .value = value };
        return error.NoMolecule;
    }

    /// The texts of a column as zchem reads them from a file, where a
    /// missing value is the `?` that stood for it.
    fn texts(arena: std.mem.Allocator, column: []const ?[]const u8) ![]const []const u8 {
        const out = try arena.alloc([]const u8, column.len);
        for (column, out) |value, *text| text.* = value orelse "?";
        return out;
    }

    fn coordinates(
        self: *const Collector,
        arena: std.mem.Allocator,
        items: [3]AtomItem,
        failure: *Failure,
    ) error{ OutOfMemory, NoMolecule }!?[3][]const ?f64 {
        var out: [3][]const ?f64 = undefined;
        for (items, &out) |item, *axis| {
            const column = self.atoms.values(item) orelse return null;
            const values = try arena.alloc(?f64, column.len);
            for (column, values) |maybe_text, *value| {
                const text = maybe_text orelse {
                    value.* = null;
                    continue;
                };
                const number = std.fmt.parseFloat(f64, text) catch return fail(failure, "invalid coordinate", text);
                if (!std.math.isFinite(number)) return fail(failure, "invalid coordinate", text);
                value.* = number;
            }
            axis.* = values;
        }
        return out;
    }

    fn build(self: *Collector, failure: *Failure) error{ OutOfMemory, NoMolecule }!Built {
        const arena = self.arena.allocator();
        if (self.atoms.rows == 0) return fail(failure, "chem_comp_atom has no rows", "");
        const atom_ids = self.atoms.values(.atom_id) orelse return fail(failure, "no chem_comp_atom.atom_id", "");
        const symbols = self.atoms.values(.type_symbol) orelse return fail(failure, "no chem_comp_atom.type_symbol", "");
        var columns: zchem.ccd.Columns = .{
            .id = self.comp_id orelse "",
            .atom_id = try texts(arena, atom_ids),
            .type_symbol = try texts(arena, symbols),
        };
        if (self.atoms.values(.charge)) |column| {
            const charges = try arena.alloc(?i32, column.len);
            for (column, charges) |maybe_text, *charge| {
                charge.* = if (maybe_text) |text|
                    std.fmt.parseInt(i8, text, 10) catch return fail(failure, "invalid formal charge", text)
                else
                    null;
            }
            columns.charge = charges;
        }
        columns.ideal = try self.coordinates(arena, .{
            .pdbx_model_Cartn_x_ideal,
            .pdbx_model_Cartn_y_ideal,
            .pdbx_model_Cartn_z_ideal,
        }, failure);
        columns.model = try self.coordinates(arena, .{ .model_Cartn_x, .model_Cartn_y, .model_Cartn_z }, failure);
        if (self.bonds.rows != 0) {
            const first = self.bonds.values(.atom_id_1) orelse return fail(failure, "no chem_comp_bond.atom_id_1", "");
            const second = self.bonds.values(.atom_id_2) orelse return fail(failure, "no chem_comp_bond.atom_id_2", "");
            const orders = self.bonds.values(.value_order) orelse return fail(failure, "no chem_comp_bond.value_order", "");
            columns.bond_atom_1 = try texts(arena, first);
            columns.bond_atom_2 = try texts(arena, second);
            columns.value_order = try texts(arena, orders);
        }

        var table_diagnostic: zchem.ccd.Diagnostic = .{};
        var component = zchem.ccd.fromColumns(arena, columns, &table_diagnostic) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return fail(
                failure,
                if (table_diagnostic.message.len != 0) table_diagnostic.message else @errorName(err),
                table_diagnostic.value,
            ),
        };
        var build_diagnostic: zchem.builder.Diagnostic = .{};
        var mol = component.toMol(arena, .{ .lenient = true, .diagnostic = &build_diagnostic }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                failure.* = .{
                    .message = if (build_diagnostic.message.len != 0) build_diagnostic.message else @errorName(err),
                    .atom = if (build_diagnostic.atom) |atom| component.atoms[atom].name else "",
                };
                return error.NoMolecule;
            },
        };
        const smiles = try zchem.writeSmiles(arena, &mol, .{});
        if (self.models == null) self.models = try Models.init(self.gpa);
        return .{ .smiles = smiles, .warnings = mol.warnings(), .descriptors = try self.models.?.compute(arena, &mol) };
    }
};

const Parser = cif.Parser;

/// Feed every event of `text` to a collector and return the molecule of
/// each block.
fn collect(text: []const u8) ![]?Molecule {
    const allocator = std.testing.allocator;
    var reader = std.Io.Reader.fixed(text);
    var parser = Parser.init(allocator, &reader, "test.cif");
    defer parser.deinit();
    var collector = Collector.init(allocator);
    defer collector.deinit();
    var molecules: std.ArrayListUnmanaged(?Molecule) = .empty;
    errdefer freeMolecules(molecules.items);
    errdefer molecules.deinit(allocator);
    while (try parser.next()) |event| switch (event) {
        .block_start => collector.reset(),
        .scalar_item => |item| try collector.acceptScalar(item),
        .loop_start => |start| {
            const selected = try allocator.alloc(bool, start.headers.len);
            defer allocator.free(selected);
            @memset(selected, false);
            try collector.configureLoop(start.headers, selected);
            try parser.setProjection(selected);
        },
        .loop_value => |value| try collector.acceptLoopValue(value),
        .block_end => try molecules.append(allocator, try collector.finish(allocator)),
        .document_end => break,
        else => {},
    };
    return molecules.toOwnedSlice(allocator);
}

fn freeMolecules(molecules: []?Molecule) void {
    for (molecules) |*molecule| if (molecule.*) |*owned| owned.deinit(std.testing.allocator);
}

test "a component's atoms and bonds give its canonical SMILES with stereo from the coordinates" {
    const text = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        "tests/fixtures/chem/components.cif",
        std.testing.allocator,
        .limited(4 * 1024 * 1024),
    );
    defer std.testing.allocator.free(text);
    const molecules = try collect(text);
    defer std.testing.allocator.free(molecules);
    defer freeMolecules(molecules);

    var found = false;
    for (molecules) |maybe| {
        const molecule = maybe.?;
        try std.testing.expectEqual(null, molecule.failure);
        try std.testing.expectEqual(Warnings{}, molecule.warnings);
        if (std.mem.eql(u8, molecule.comp_id.?, "ALA")) {
            found = true;
            try std.testing.expectEqualStrings("C[C@H](N)C(=O)O", molecule.canonical_smiles.?);
        }
    }
    try std.testing.expect(found);
}

test "scalar items form a one-atom component and other blocks are not components" {
    const text =
        \\data_NA
        \\_chem_comp.id NA
        \\_chem_comp_atom.comp_id NA
        \\_chem_comp_atom.atom_id NA
        \\_chem_comp_atom.type_symbol NA
        \\_chem_comp_atom.charge 1
        \\data_PRD_000001
        \\_pdbx_reference_molecule.prd_id PRD_000001
        \\data_EMPTY
        \\_chem_comp.id EMPTY
        \\data_BAD
        \\_chem_comp.id BAD
        \\loop_
        \\_chem_comp_atom.atom_id
        \\_chem_comp_atom.type_symbol
        \\_chem_comp_atom.charge
        \\C1 C 0
        \\X1 Qq 0
        \\data_OVER
        \\loop_
        \\_chem_comp_atom.atom_id
        \\_chem_comp_atom.type_symbol
        \\C1 C
        \\C2 C
        \\C3 C
        \\C4 C
        \\C5 C
        \\C6 C
        \\loop_
        \\_chem_comp_bond.atom_id_1
        \\_chem_comp_bond.atom_id_2
        \\_chem_comp_bond.value_order
        \\C1 C2 SING
        \\C1 C3 SING
        \\C1 C4 SING
        \\C1 C5 SING
        \\C1 C6 SING
        \\
    ;
    const molecules = try collect(text);
    defer std.testing.allocator.free(molecules);
    defer freeMolecules(molecules);

    try std.testing.expectEqual(5, molecules.len);
    try std.testing.expectEqualStrings("NA", molecules[0].?.comp_id.?);
    try std.testing.expectEqualStrings("[Na+]", molecules[0].?.canonical_smiles.?);
    try std.testing.expectEqual(null, molecules[1]);
    try std.testing.expectEqual(null, molecules[2].?.canonical_smiles);
    try std.testing.expectEqualStrings("chem_comp_atom has no rows", molecules[2].?.failure.?);
    try std.testing.expectEqual(null, molecules[3].?.canonical_smiles);
    try std.testing.expectEqualStrings("unknown element symbol 'Qq'", molecules[3].?.failure.?);
    // Five bonds on a carbon: kept as written and marked. A component
    // lists its hydrogens, so none are added to the others.
    try std.testing.expectEqual(null, molecules[4].?.comp_id);
    try std.testing.expectEqualStrings("[C]C([C])([C])([C])[C]", molecules[4].?.canonical_smiles.?);
    try std.testing.expect(molecules[4].?.warnings.over_valence);
    try std.testing.expectEqualStrings("over_valence", warning_names[0]);
    try std.testing.expect(hasWarning(molecules[4].?.warnings, 0));
    try std.testing.expect(!hasWarning(molecules[4].?.warnings, 1));
}
