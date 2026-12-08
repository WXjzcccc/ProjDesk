//! ProjDesk: one 1440×900 window showing the project desk in `src/app/state.zig`.
const builtin = @import("builtin");
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const app_view = @import("app/state.zig");
const shell = @import("views/shell.zig");

pub const panic = nanoui.panic;
pub const std_options = nanoui.std_options;
pub const std_options_debug_threaded_io = nanoui.std_options_debug_threaded_io;

/// The mark: a rounded blue tile with a three-node tree. The container is the
/// platform's own (ICO on Windows, PNG for the others).
const window_icon: ?[]const u8 = if (builtin.os.tag == .windows)
    @embedFile("assets/appicon.ico")
else if (builtin.os.tag == .macos or builtin.os.tag == .linux)
    @embedFile("assets/appicon.png")
else
    null;

pub fn main(init: nanoui.Init) void {
    if (comptime builtin.os.tag == .wasi) {
        var state: app_view.State = app_view.State.init(std.heap.wasm_allocator);
        defer state.deinit();
        _ = nanoui.web.registerBundledFonts();
        _ = nanoui.web.mount(.init(&state, shell.build), .{}) catch return;
        nanoui.web.run();
    } else {
        const app = nanoui.App.create(init, .{ .name = "ProjDesk" }) catch return;
        defer app.destroy();
        // `PROJDESK_DB` and `PROJDESK_CACHE` send the app — and `nui snapshot
        // --script`, which presses real buttons — to a throwaway library. The
        // one a person uses stays untouched by a verification run.
        var state: app_view.State = if (init.environ_map.get("PROJDESK_DB")) |path|
            app_view.State.initAt(app.gpa, path, init.environ_map.get("PROJDESK_CACHE")) catch
                app_view.State.init(app.gpa)
        else
            app_view.State.init(app.gpa);
        defer state.deinit();
        // The view draws the title bar (`view_chrome`), so the window hides its
        // own. `decorations` stays on: the system keeps the resize grips, the
        // shadow and Windows 11's rounded corners, and hands the caption band
        // to the view. `title` is still set — the task bar reads it.
        const win = app.newWindow(.{
            .title = "ProjDesk · 项目台",
            .width = 1440,
            .height = 900,
            .min_width = 1100,
            .min_height = 700,
            .theme = ui.Theme.dark_theme,
            .icon = window_icon,
            .title_bar = .hidden,
            .content = .{ .view = .init(&state, shell.build) },
        }) catch return;
        state.win = win;
        app.run() catch return;
    }
}
