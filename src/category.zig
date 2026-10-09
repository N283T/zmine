//! Typed rows of user-selected mmCIF categories.

pub const rows = @import("category/rows.zig");
pub const selection = @import("category/selection.zig");
pub const value = @import("category/value.zig");

pub const Selection = selection.Selection;

test {
    _ = rows;
    _ = selection;
    _ = value;
}
