//! A file URL as the path the archive can open. Nanoui's drops arrive as
//! the URLs another app offered (Finder, Explorer, a browser); an attachment
//! needs the file behind the `file://` one, and nothing else.
const std = @import("std");

/// The local path `url` names, or null when it is not a `file://` URL.
///
/// Caller frees the result. `file:///C:/a%20b.txt` becomes `C:/a b.txt`;
/// the UNC form `file://server/share/x` keeps its two leading slashes.
pub fn path(a: std.mem.Allocator, url: []const u8) !?[]u8 {
    if (url.len <= 7 or !std.ascii.eqlIgnoreCase(url[0..7], "file://")) return null;
    const rest = url[7..];

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    // A URL with an authority is a UNC path; `file:///C:/…` has none.
    if (!std.mem.startsWith(u8, rest, "/")) try out.appendSlice(a, "//");
    try out.ensureTotalCapacity(a, rest.len + 2);

    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const ch = rest[i];
        if (ch == '%' and i + 2 < rest.len) {
            if (hex(rest[i + 1])) |hi| {
                if (hex(rest[i + 2])) |lo| {
                    try out.append(a, hi << 4 | lo);
                    i += 2;
                    continue;
                }
            }
        }
        try out.append(a, ch);
    }

    // `file:///C:/Users/…` is a drive path, not a folder called `C:` at
    // the root; Windows paths in a URL keep their leading slash.
    var start: usize = 0;
    if (out.items.len >= 3 and out.items[0] == '/' and std.ascii.isAlphabetic(out.items[1]) and out.items[2] == ':')
        start = 1;
    if (start == out.items.len) return null;
    return try a.dupe(u8, out.items[start..]);
}

fn hex(ch: u8) ?u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => null,
    };
}
