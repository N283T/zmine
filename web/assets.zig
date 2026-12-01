//! The browser front end of `zmine serve`, embedded in the executable. It is
//! plain HTML, CSS, and JavaScript with no build step (docs/GUI.md).

pub const File = struct {
    /// Request path.
    path: []const u8,
    content_type: []const u8,
    body: []const u8,
    /// Whether a browser may keep the file: true for files whose path names
    /// their version.
    immutable: bool = false,
};

/// The vendored Mol* (`vendor/molstar/README.md`).
pub const molstar_version = "5.13.1";

pub const files = [_]File{
    .{ .path = "/", .content_type = "text/html; charset=utf-8", .body = @embedFile("index.html") },
    .{ .path = "/app.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("app.js") },
    .{ .path = "/search.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("search.js") },
    .{ .path = "/entry.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("entry.js") },
    .{ .path = "/style.css", .content_type = "text/css; charset=utf-8", .body = @embedFile("style.css") },
    .{
        .path = "/vendor/molstar-" ++ molstar_version ++ "/molstar.js",
        .content_type = "text/javascript; charset=utf-8",
        .body = @embedFile("vendor/molstar/molstar.js"),
        .immutable = true,
    },
    .{
        .path = "/vendor/molstar-" ++ molstar_version ++ "/molstar.css",
        .content_type = "text/css; charset=utf-8",
        .body = @embedFile("vendor/molstar/molstar.css"),
        .immutable = true,
    },
};
