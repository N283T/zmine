//! Structure files of a compound for `zmine serve`: zchem builds the
//! molecule of its first definition from the stored `chem_comp_atom` and
//! `chem_comp_bond` rows, as the chem load does, and writes it as SDF,
//! molfile, MOL2, PDB, or XYZ with the ideal, model, or a drawn 2D set of
//! coordinates. Nothing is stored; see docs/GUI.md.

const std = @import("std");
const zchem = @import("zchem");

pub const Format = enum {
    sdf,
    mol,
    mol2,
    pdb,
    xyz,

    pub fn extension(self: Format) []const u8 {
        return @tagName(self);
    }

    pub fn contentType(self: Format) []const u8 {
        return switch (self) {
            .sdf => "chemical/x-mdl-sdfile",
            .mol => "chemical/x-mdl-molfile",
            .mol2 => "chemical/x-mol2",
            .pdb => "chemical/x-pdb",
            .xyz => "chemical/x-xyz",
        };
    }
};

pub const Coordinates = enum {
    ideal,
    model,
    /// A 2D layout drawn by zchem, with stereo from the 3D coordinates.
    @"2d",
};

pub const Request = struct {
    format: Format = .sdf,
    coordinates: Coordinates = .ideal,
    /// The hydrogens the definition lists; by default kept in 3D and left
    /// out in 2D.
    hydrogens: ?bool = null,
};

pub const File = struct {
    body: []const u8,
    /// `{comp_id}_{coordinates}.{format}`.
    name: []const u8,
};

pub const Result = union(enum) {
    file: File,
    /// Why there is no file, for a 404 or 422.
    missing: []const u8,
};

/// The SQL of the atoms and bonds of a compound's first definition that has
/// a `chem_comp` row, the PRDCC one first: one text column of JSON, no row
/// when the compound does not exist. `$1` is the compound ID in upper case.
/// Atoms and bonds keep the order of `pdbx_ordinal`, then their names.
pub fn sqlAlloc(arena: std.mem.Allocator, chem: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena,
        \\with d as (
        \\    select x.block_id, x.id, x.name
        \\    from {0s}.zmine_compound c
        \\    cross join lateral unnest(c.comp_ids) with ordinality as u(id, n)
        \\    join {0s}.chem_comp x on x.id = u.id
        \\    where c.compound_id = $1::text
        \\    order by u.n, x.block_id
        \\    limit 1
        \\), a as (
        \\    select a.* from {0s}.chem_comp_atom a join d on a.block_id = d.block_id and a.comp_id = d.id
        \\), b as (
        \\    select b.* from {0s}.chem_comp_bond b join d on b.block_id = d.block_id and b.comp_id = d.id
        \\)
        \\select json_build_object(
        \\    'comp_id', d.id, 'name', d.name,
        \\    'atom_id', coalesce((select json_agg(atom_id order by pdbx_ordinal, atom_id) from a), '[]'),
        \\    'type_symbol', coalesce((select json_agg(type_symbol order by pdbx_ordinal, atom_id) from a), '[]'),
        \\    'charge', coalesce((select json_agg(charge order by pdbx_ordinal, atom_id) from a), '[]'),
        \\    'ideal', coalesce((select json_agg(json_build_array(pdbx_model_cartn_x_ideal, pdbx_model_cartn_y_ideal,
        \\        pdbx_model_cartn_z_ideal) order by pdbx_ordinal, atom_id) from a), '[]'),
        \\    'model', coalesce((select json_agg(json_build_array(model_cartn_x, model_cartn_y, model_cartn_z)
        \\        order by pdbx_ordinal, atom_id) from a), '[]'),
        \\    'bonds', coalesce((select json_agg(json_build_array(atom_id_1, atom_id_2, value_order)
        \\        order by pdbx_ordinal, atom_id_1, atom_id_2) from b), '[]')
        \\)::text
        \\from d
    , .{chem});
}

const Stored = struct {
    comp_id: []const u8,
    name: ?[]const u8 = null,
    atom_id: []const []const u8,
    type_symbol: []const ?[]const u8,
    charge: []const ?i64,
    ideal: []const [3]?f64,
    model: []const [3]?f64,
    bonds: []const [3]?[]const u8,
};

fn axes(arena: std.mem.Allocator, rows: []const [3]?f64) ![3][]const ?f64 {
    var out: [3][]?f64 = undefined;
    for (&out) |*axis| axis.* = try arena.alloc(?f64, rows.len);
    for (rows, 0..) |row, index| {
        for (row, 0..) |value, axis| out[axis][index] = value;
    }
    return out;
}

fn complete(rows: []const [3]?f64) bool {
    for (rows) |row| {
        for (row) |value| if (value == null) return false;
    }
    return rows.len != 0;
}

/// Write the file a request asks for from the JSON `sqlAlloc` returned.
/// Everything is allocated from `arena`.
pub fn write(arena: std.mem.Allocator, json: []const u8, request: Request) !Result {
    const stored = std.json.parseFromSliceLeaky(Stored, arena, json, .{}) catch return error.InvalidStructureJson;
    if (stored.atom_id.len == 0) return .{ .missing = "the definition has no atoms" };
    const source: ?zchem.ccd.CoordSource = switch (request.coordinates) {
        .ideal => blk: {
            if (!complete(stored.ideal)) return .{ .missing = "the definition has no complete set of ideal coordinates" };
            break :blk .ideal;
        },
        .model => blk: {
            if (!complete(stored.model)) return .{ .missing = "the definition has no complete set of model coordinates" };
            break :blk .model;
        },
        // Stereo from whichever 3D set covers more, then a 2D layout.
        .@"2d" => null,
    };

    const symbols = try arena.alloc([]const u8, stored.type_symbol.len);
    for (stored.type_symbol, symbols) |value, *symbol| symbol.* = value orelse "?";
    const charges = try arena.alloc(?i32, stored.charge.len);
    for (stored.charge, charges) |value, *charge| {
        charge.* = if (value) |given| std.math.cast(i32, given) orelse return .{ .missing = "a formal charge is out of range" } else null;
    }
    const first = try arena.alloc([]const u8, stored.bonds.len);
    const second = try arena.alloc([]const u8, stored.bonds.len);
    const orders = try arena.alloc([]const u8, stored.bonds.len);
    for (stored.bonds, first, second, orders) |bond, *a, *b, *order| {
        a.* = bond[0] orelse "?";
        b.* = bond[1] orelse "?";
        order.* = bond[2] orelse "?";
    }
    var component = zchem.ccd.fromColumns(arena, .{
        .id = stored.comp_id,
        .atom_id = stored.atom_id,
        .type_symbol = symbols,
        .charge = charges,
        .ideal = try axes(arena, stored.ideal),
        .model = try axes(arena, stored.model),
        .bond_atom_1 = first,
        .bond_atom_2 = second,
        .value_order = orders,
    }, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .missing = "zchem cannot read the definition's atoms and bonds" },
    };
    const hydrogens = request.hydrogens orelse (request.coordinates != .@"2d");
    var mol = component.toMol(arena, .{ .coords = source, .remove_hs = !hydrogens, .lenient = true }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .missing = "zchem cannot build a molecule from the definition" },
    };
    if (request.coordinates == .@"2d") _ = try zchem.compute2DCoords(arena, &mol, .{});

    const title = stored.comp_id;
    const body: []const u8 = switch (request.format) {
        .sdf => blk: {
            var out: std.Io.Writer.Allocating = .init(arena);
            var writer = zchem.SdfWriter.init(arena, &out.writer);
            writer.generate_coords = false;
            const fields = [_]zchem.SdfField{
                .{ .name = "ID", .value = stored.comp_id },
                .{ .name = "NAME", .value = stored.name orelse "" },
                .{ .name = "COORDINATES", .value = @tagName(request.coordinates) },
            };
            writer.write(&mol, title, &fields) catch |err| switch (err) {
                error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
                else => return .{ .missing = "zchem cannot write the molecule as SDF" },
            };
            break :blk out.written();
        },
        .mol => zchem.writeMolfile(arena, &mol, .{ .name = title, .generate_coords = false }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{ .missing = "zchem cannot write the molecule as a molfile" },
        },
        .mol2 => try zchem.mol2.writeAlloc(arena, &mol, .{ .name = title, .generate_coords = false }),
        .pdb => zchem.pdb.writeAlloc(arena, &mol, title) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{ .missing = "zchem cannot write the molecule as PDB" },
        },
        .xyz => zchem.xyz.writeAlloc(arena, &mol, title) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{ .missing = "zchem cannot write the molecule as XYZ" },
        },
    };
    return .{ .file = .{
        .body = body,
        .name = try std.fmt.allocPrint(arena, "{s}_{s}.{s}", .{ stored.comp_id, @tagName(request.coordinates), request.format.extension() }),
    } };
}

const ala_json =
    \\{"comp_id":"ALA","name":"ALANINE","atom_id":["N","CA","C","O","CB","OXT","H","H2","HA","HB1","HB2","HB3","HXT"],
    \\"type_symbol":["N","C","C","O","C","O","H","H","H","H","H","H","H"],"charge":[0,0,0,0,0,0,0,0,0,0,0,0,0],
    \\"ideal":[[-0.966,0.493,1.500],[0.257,0.418,0.692],[-0.094,0.017,-0.716],[-1.056,-0.682,-0.923],[1.204,-0.620,1.296],
    \\[0.661,0.439,-1.742],[-1.383,-0.425,1.482],[-0.676,0.661,2.452],[0.746,1.392,0.682],[1.459,-0.330,2.316],
    \\[0.715,-1.594,1.307],[2.113,-0.676,0.697],[0.435,0.182,-2.647]],
    \\"model":[[2.281,26.213,12.804],[1.169,26.942,13.411],[1.539,28.344,13.874],[2.709,28.647,14.114],[0.601,26.143,14.574],
    \\[0.523,29.204,13.976],[2.033,25.273,12.493],[3.080,26.184,13.436],[0.399,27.067,12.657],[-0.247,26.689,15.012],
    \\[0.308,25.169,14.180],[1.370,26.011,15.335],[0.795,30.063,14.273]],
    \\"bonds":[["N","CA","SING"],["N","H","SING"],["N","H2","SING"],["CA","C","SING"],["CA","CB","SING"],["CA","HA","SING"],
    \\["C","O","DOUB"],["C","OXT","SING"],["CB","HB1","SING"],["CB","HB2","SING"],["CB","HB3","SING"],["OXT","HXT","SING"]]}
;

test "a definition's atoms become a structure file in each format" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const sdf = (try write(allocator, ala_json, .{})).file;
    try std.testing.expectEqualStrings("ALA_ideal.sdf", sdf.name);
    try std.testing.expect(std.mem.startsWith(u8, sdf.body, "ALA\n"));
    try std.testing.expect(std.mem.indexOf(u8, sdf.body, " 13 12  0  0  1  0") != null);
    try std.testing.expect(std.mem.indexOf(u8, sdf.body, ">  <NAME>\nALANINE\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, sdf.body, "$$$$\n"));
    try std.testing.expect(std.mem.indexOf(u8, sdf.body, "   -0.9660    0.4930    1.5000 N") != null);

    const model = (try write(allocator, ala_json, .{ .format = .pdb, .coordinates = .model })).file;
    try std.testing.expectEqualStrings("ALA_model.pdb", model.name);
    try std.testing.expect(std.mem.indexOf(u8, model.body, "2.281") != null);

    const flat = (try write(allocator, ala_json, .{ .format = .mol, .coordinates = .@"2d" })).file;
    try std.testing.expect(std.mem.indexOf(u8, flat.body, "2D") != null);
    try std.testing.expect(std.mem.indexOf(u8, flat.body, "  6  5  0  0  1  0") != null);

    const xyz = (try write(allocator, ala_json, .{ .format = .xyz, .hydrogens = false })).file;
    try std.testing.expect(std.mem.startsWith(u8, xyz.body, "6\n"));
    _ = (try write(allocator, ala_json, .{ .format = .mol2 })).file;
}

test "a missing coordinate set is named" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const json =
        \\{"comp_id":"X","atom_id":["C1"],"type_symbol":["C"],"charge":[null],"ideal":[[null,null,null]],
        \\"model":[[1,2,3]],"bonds":[]}
    ;
    try std.testing.expectEqualStrings(
        "the definition has no complete set of ideal coordinates",
        (try write(arena.allocator(), json, .{})).missing,
    );
    _ = (try write(arena.allocator(), json, .{ .coordinates = .model })).file;
}
