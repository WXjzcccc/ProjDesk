//! The app's tests. Each file owns one kind of question: the storage and
//! migrations (store, v3), the archive (archive, archive_unit), the canvas's
//! geometry (layout), its pointer work (canvas), the window's own title bar
//! (chrome), what the shell does with the state (actions), the panels (views)
//! and the end-to-end round trips (app). One file a question, in src/tests/.
const std = @import("std");

test {
    _ = @import("tests/store.zig");
    _ = @import("tests/v3.zig");
    _ = @import("tests/model.zig");
    _ = @import("tests/archive.zig");
    _ = @import("tests/archive_unit.zig");
    _ = @import("tests/layout.zig");
    _ = @import("tests/chrome.zig");
    _ = @import("tests/canvas.zig");
    _ = @import("tests/preview.zig");
    _ = @import("tests/polish.zig");
    _ = @import("tests/projects.zig");
    _ = @import("tests/drop.zig");
    _ = @import("tests/actions.zig");
    _ = @import("tests/views.zig");
    _ = @import("tests/app.zig");
    _ = @import("tests/settings.zig");
    _ = @import("tests/hints.zig");
}
