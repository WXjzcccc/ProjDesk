const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const portable = b.option(bool, "portable", "Use portable text and CPU rendering") orelse false;
    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names contain this") orelse &.{};

    const nanoui_pkg = @import("nanoui");
    const os = target.result.os.tag;
    const is_wasi = os == .wasi;
    const nanoui_dep = b.dependency("nanoui", .{
        .target = target,
        .optimize = optimize,
        .portable = if (is_wasi) true else portable,
    });
    const nanoui = nanoui_dep.module("nanoui");

    // SQLite comes from zig-sqlite: it compiles the amalgamation for the
    // target at hand and binds its C API, so the app carries one source of
    // SQLite to every platform instead of a Windows DLL it has to find.
    const sqlite_dep = b.dependency("sqlite", .{ .target = target, .optimize = optimize });
    const sqlite = sqlite_dep.module("sqlite");

    const root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .single_threaded = if (is_wasi) true else null,
        .imports = &.{
            .{ .name = "nanoui", .module = nanoui },
            .{ .name = "sqlite", .module = sqlite },
        },
    });

    if (os == .ios) {
        const exe = b.addExecutable(.{ .name = "ProjDesk", .root_module = root_module });
        const opts: nanoui_pkg.ios.Options = .{ .name = "ProjDesk", .id = "dev.nanoui.myproj" };
        const bundle = nanoui_pkg.ios.app(b, exe, opts);
        b.getInstallStep().dependOn(&b.addInstallDirectory(.{
            .source_dir = bundle,
            .install_dir = .prefix,
            .install_subdir = "ios/ProjDesk.app",
        }).step);
        const step = b.step("run", "Run ProjDesk in the booted iOS Simulator");
        if (target.result.abi == .simulator) {
            const run = nanoui_pkg.ios.runInSimulator(b, bundle, opts, nanoui_dep.path("."));
            run.addPassthruArgs();
            step.dependOn(&run.step);
        } else {
            step.dependOn(&b.addFail("install on a device from Xcode or with `xcrun devicectl`").step);
        }
        return;
    }

    if (target.result.abi.isAndroid()) {
        const lib = nanoui_pkg.android.library(b, .{
            .name = "ProjDesk",
            .root_module = root_module,
            .nanoui = nanoui,
        });
        const opts: nanoui_pkg.android.Options = .{ .name = "ProjDesk", .id = "dev.nanoui.myproj" };
        const apk = nanoui_pkg.android.apk(b, lib, opts);
        b.getInstallStep().dependOn(&b.addInstallFileWithDir(apk, .prefix, "android/ProjDesk.apk").step);
        const run = nanoui_pkg.android.runOnDevice(b, apk, opts, nanoui_dep.path("."));
        run.addPassthruArgs();
        b.step("run", "Run ProjDesk on the Android device adb sees").dependOn(&run.step);
        return;
    }

    const exe = b.addExecutable(.{ .name = "ProjDesk", .root_module = root_module });
    if (is_wasi) {
        b.getInstallStep().dependOn(nanoui_pkg.web.install(b, exe, nanoui_dep.path(".")));
        return;
    }

    // A window of its own on Windows, without a console window beside it.
    if (os == .windows) {
        exe.subsystem = .windows;
        // The icon Explorer and the task bar read before the app runs. The
        // runtime `Options.icon` sets the same picture on the window itself.
        exe.root_module.addWin32ResourceFile(.{ .file = b.path("src/assets/app.rc") });
    }
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run ProjDesk (opens its window)").dependOn(&run.step);

    // Tests render the view offscreen with ui.Tester: no window opens.
    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "nanoui", .module = nanoui },
                .{ .name = "sqlite", .module = sqlite },
            },
        }),
        .filters = filters,
    });
    b.step("test", "Run the tests").dependOn(&b.addRunArtifact(tests).step);
}
