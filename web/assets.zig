//! The browser front end of `zmine serve`, embedded in the executable. It is
//! plain HTML, CSS, and JavaScript with no build step (docs/GUI.md).

pub const File = struct {
    /// Request path.
    path: []const u8,
    content_type: []const u8,
    body: []const u8,
};

pub const files = [_]File{
    .{ .path = "/", .content_type = "text/html; charset=utf-8", .body = @embedFile("index.html") },
    .{ .path = "/app.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("app.js") },
    .{ .path = "/style.css", .content_type = "text/css; charset=utf-8", .body = @embedFile("style.css") },
};
