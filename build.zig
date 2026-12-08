//! MyTable - a Zig multi-module project.
//!
//! The module graph (everything defined here, no external packages):
//!
//! ```text
//!   zui          src/zui/root.zig         the Skia/GLFW UI framework
//!   components   src/components/         shared components (the editor
//!                root.zig                model), used by zsx and by apps
//!   zsx          src/zsx/root.zig         the TSX runtime (QuickJS +
//!                depends on: zui         reactive core + the JSON bridge),
//!                        components      depends on: zui, components
//!   apps/*       the applications, each importing what it needs
//! ```
//!
//! The three libraries are registered with `b.addModule` (not the private
//! `createModule`): they are the package's named exports, ready to be
//! consumed through `b.dependency` / a build.zig.zon when MyTable is
//! packaged or exported as a shared library. Each module's entry file is
//! `root.zig` - the aggregation root that defines its export surface.
//!
//! `zui` never imports `zsx`: the dependency runs one way. `components`
//! holds what both TSX apps and native apps used to duplicate (the editor
//! text model); it is not a zsx<->zui shim - zsx consumes zui's public
//! module directly, and its `bridge.zig` / `input.zig` are intrinsic to it.
//!
//! The prebuilt Skia static libraries (and the C++ / C wrappers compiled
//! with cl.exe) use the MSVC ABI, so the whole project targets
//! windows-msvc even though Zig's native default on Windows is mingw.

const std = @import("std");
const builtin = @import("builtin");

const is_linux = builtin.os.tag == .linux;

const SkiaLibs = [_][]const u8{
    "skia", "skparagraph", "skshaper", "skunicode_core", "skunicode_icu",
};

const SystemLibs = [_][]const u8{
    "opengl32", "user32", "gdi32",    "dwmapi",    "imm32",
    "shell32",  "ole32",  "advapi32", "d3d12",     "d3dcompiler",
    "dxgi",
    // uuid.lib provides IID_IUnknown (referenced by Skia's DirectWrite font manager).
        "uuid",
    // Dynamic CRT: import libraries for MSVCP140 / VCRUNTIME140 / ucrtbase.
      "msvcprt",  "vcruntime", "ucrt",
    // Static CRT pieces that are never exported from the DLLs: the VCStartup
    // objects (operator new/delete, _Init_thread_*, atexit) live in msvcrt.lib
    // and the compiler support routines (security cookie, GS handlers, _setjmp)
    // live in libvcruntime.lib. They are listed *after* the import libraries so
    // that DLL-exported symbols are preferred where both exist.
    "msvcrt",
};

const GlfwSources = [_][]const u8{
    "context.c",      "init.c",           "input.c",         "monitor.c",
    "platform.c",     "vulkan.c",         "window.c",        "wgl_context.c",
    "egl_context.c",  "osmesa_context.c", "win32_init.c",    "win32_joystick.c",
    "win32_module.c", "win32_monitor.c",  "win32_thread.c",  "win32_time.c",
    "win32_window.c", "null_init.c",      "null_joystick.c", "null_monitor.c",
    "null_window.c",
};

/// GLFW's Wayland-only source set. X11 is deliberately not compiled: the
/// port targets Ubuntu 26.04's Wayland session and must never fall back to
/// Xwayland.
const GlfwSourcesLinux = [_][]const u8{
    "context.c",        "init.c",           "input.c",        "monitor.c",
    "platform.c",       "vulkan.c",         "window.c",       "egl_context.c",
    "osmesa_context.c", "wl_init.c",        "wl_monitor.c",   "wl_window.c",
    "xkb_unicode.c",    "linux_joystick.c", "posix_module.c", "posix_thread.c",
    "posix_time.c",     "posix_poll.c",     "null_init.c",    "null_joystick.c",
    "null_monitor.c",   "null_window.c",
};

const SkiaLibsLinux = [_][]const u8{
    "skia", "skparagraph", "skshaper", "skunicode_core", "skunicode_icu",
};

const SkiaSystemLibsLinux = [_][]const u8{
    "fontconfig", "freetype", "harfbuzz", "expat",   "png",  "jpeg",
    "gcc_s",      "m",        "dl",       "pthread", "curl", "dbus-1",
};

const WaylandLibsLinux = [_][]const u8{
    "wayland-client", "wayland-cursor", "wayland-egl", "xkbcommon",
};

pub fn build(b: *std.Build) void {
    // Windows keeps its MSVC ABI (the prebuilt Skia libs and the C++
    // wrapper's CRT depend on it). Linux builds natively for the host
    // (x86_64-linux-gnu), which is the only target the port supports.
    const target = b.standardTargetOptions(.{
        .default_target = if (is_linux)
            .{}
        else
            .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .msvc },
    });
    const linux = target.result.os.tag == .linux;
    const optimize = b.standardOptimizeOption(.{});

    // ---- C headers, translated at build time (0.17 removed @cImport) ----
    // `window.zig` / `app.zig` use `@import("glfw")`, `skia.zig` uses
    // `@import("zsk")`. `link_libc` stays off: the apps link the MSVC CRT
    // manually and need Zig's own entry point (`wWinMainCRTStartup`), not
    // the CRT's `main` (which would require a WinMain for the GUI subsystem).
    const glfw_c = b.addTranslateC(.{
        .root_source_file = b.path("vendor/glfw/include/GLFW/glfw3.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = linux,
    });
    glfw_c.addIncludePath(b.path("vendor/glfw/include"));
    // clang needs the MSVC / Windows SDK system headers for <GL/gl.h> etc.
    if (!linux) for (nativeIncludeDirs(b)) |inc| glfw_c.addSystemIncludePath(.{ .cwd_relative = inc });

    // zui's Skia wrapper: the C++ half is compiled with cl.exe (its ABI must
    // match the prebuilt Skia static libraries), the Zig half imports the
    // translate-c module over its own header.
    const zsk_c = b.addTranslateC(.{
        .root_source_file = b.path("src/zui/zsk.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = linux,
    });
    if (!linux) for (nativeIncludeDirs(b)) |inc| zsk_c.addSystemIncludePath(.{ .cwd_relative = inc });
    const zsk_obj = if (linux)
        compileGnuCpp(b, "src/zui/zsk.cpp", "zsk.o", &.{"vendor/skia"})
    else
        compileMsvcCpp(b, "src/zui/zsk.cpp", "zsk.obj", &.{"vendor/skia"});
    // On Linux the C++ half is linked into its own shared object: the
    // prebuilt Skia archives use system libstdc++, which Zig's bundled
    // libc++ cannot satisfy. Keeping the C++ ABI inside libzsk.so leaves
    // the Zig executable a plain C consumer.
    const zsk_link = if (linux) linkGnuZsk(b, zsk_obj) else zsk_obj;
    if (linux) {
        const zsk_install = b.addInstallFileWithDir(zsk_link, .bin, "libzsk.so");
        b.getInstallStep().dependOn(&zsk_install.step);
    }

    // ---- the zui module (the UI framework) ------------------------------
    const zui_mod = b.addModule("zui", .{
        .root_source_file = b.path("src/zui/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    zui_mod.addIncludePath(b.path("src"));
    zui_mod.addIncludePath(b.path("vendor/glfw/include"));
    if (!linux) addNativeIncludes(b, zui_mod);
    zui_mod.addImport("glfw", glfw_c.createModule());
    zui_mod.addImport("zsk", zsk_c.createModule());
    if (linux) zui_mod.addIncludePath(b.path("src"));

    // ---- the components module (shared components above zui) ----
    const components_mod = b.addModule("components", .{
        .root_source_file = b.path("src/components/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    // The components render zui elements: they sit ABOVE zui, one way.
    components_mod.addImport("zui", zui_mod);

    // ---- the zsx module (the TSX runtime) -------------------------------
    //
    // QuickJS-ng is vendored as C sources and compiled with cl.exe (it is
    // C11 and links the dynamic CRT, exactly like the Skia wrapper), so
    // the zsx module gets its objects plus a translate-c module over
    // `quickjs.h`.
    const quickjs_objs = if (linux) &[_]std.Build.LazyPath{} else compileQuickjs(b);
    const quickjs_c = b.addTranslateC(.{
        .root_source_file = b.path("vendor/quickjs/quickjs.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = linux,
    });
    quickjs_c.addIncludePath(b.path("vendor/quickjs"));
    if (!linux) for (nativeIncludeDirs(b)) |inc| quickjs_c.addSystemIncludePath(.{ .cwd_relative = inc });
    const zsx_mod = b.addModule("zsx", .{
        .root_source_file = b.path("src/zsx/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = linux,
    });
    zsx_mod.addImport("zui", zui_mod);
    zsx_mod.addImport("components", components_mod);
    zsx_mod.addImport("quickjs", quickjs_c.createModule());
    if (linux) {
        addLinuxQuickjsSources(b, zsx_mod);
    } else {
        for (quickjs_objs) |obj| zsx_mod.addObjectFile(obj);
    }

    // The shared DuckDB engine module: the worker-thread database plus the
    // host ops, imported by every app that links DuckDB (the `duckdb`
    // flag below adds the import together with the library linkage).
    const engine_mod = b.addModule("engine", .{
        .root_source_file = b.path("src/engine/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    engine_mod.addImport("zui", zui_mod);
    engine_mod.addImport("zsx", zsx_mod);

    // ---- apps -----------------------------------------------------------
    //
    // ---- zsx: the markup example - HTML-style tags in a .zsx file, plus
    // a user component and a native one (<stat-card> registered below) ----
    const zsx_app_zig = buildComponentBundle(b, "src/apps/zsx/app.zsx");
    const zsx_demo_exe = addZshAppFrom(b, "zui_zsx", "src/apps/zsx/main.zig", zsx_app_zig, "zsx_app_js", zui_mod, components_mod, zsx_mod, target, optimize, zsk_link, true, false, engine_mod);

    // ---- mytable: the database manager (the DBeaver-style workbench), same
    // engine, its own UI components and a persisted query-tab workspace ----
    const mytable_app_zig = buildComponentBundle(b, "src/apps/mytable/app.zsx");
    const mytable_exe = addZshAppFrom(b, "zui_mytable", "src/apps/mytable/main.zig", mytable_app_zig, "zsx_mytable_app_js", zui_mod, components_mod, zsx_mod, target, optimize, zsk_link, true, true, engine_mod);
    const mytable_check_exe = addZshAppFrom(b, "zui_mytable_check", "src/apps/mytable/check.zig", mytable_app_zig, "zsx_mytable_app_js", zui_mod, components_mod, zsx_mod, target, optimize, zsk_link, false, true, engine_mod);

    // ---- gallery: the shadcn/ui-style TSX component library showcase ----
    const gallery_app_zig = buildComponentBundle(b, "src/apps/gallery/app.zsx");
    const gallery_exe = addZshAppFrom(b, "zui_gallery", "src/apps/gallery/main.zig", gallery_app_zig, "zsx_gallery_app_js", zui_mod, components_mod, zsx_mod, target, optimize, zsk_link, true, false, engine_mod);
    const gallery_check_exe = addZshAppFrom(b, "zui_gallery_check", "src/apps/gallery/check.zig", gallery_app_zig, "zsx_gallery_app_js", zui_mod, components_mod, zsx_mod, target, optimize, zsk_link, false, false, engine_mod);

    // ---- vendor: the pinned prebuilt binaries (Skia, DuckDB) --------------
    //
    // They are not committed; `vendor/vendor.lock.json` pins the versions and
    // SHA-256 checksums and scripts/vendor.mjs fetches/verifies them. This is
    // a separate step on purpose: configuring or building should not touch
    // the network. Run `zig build vendor` once after cloning.
    const vendor_fetch = b.addSystemCommand(&.{ "node", "scripts/vendor.mjs", "fetch" });
    const vendor_step = b.step("vendor", "Fetch and verify the pinned vendor binaries (Skia, DuckDB)");
    vendor_step.dependOn(&vendor_fetch.step);

    const vendor_check = b.addSystemCommand(&.{ "node", "scripts/vendor.mjs", "check" });
    const vendor_check_step = b.step("vendor-check", "Verify the vendor binaries against vendor.lock.json");
    vendor_check_step.dependOn(&vendor_check.step);

    // Copy the ICU data file next to the executable; Skia needs it for text
    // shaping and looks it up next to the module / in the working directory.
    if (!linux) {
        const icu = b.addInstallFileWithDir(b.path("vendor/skia-binaries/icudtl.dat"), .bin, "icudtl.dat");
        b.getInstallStep().dependOn(&icu.step);
    }

    // The mytable icon: `AppConfig.icon = "mytable.ico"` is resolved
    // relative to the executable directory, so install it next to the exe.
    // Regenerate with `node src/apps/mytable/assets/make_icon.mjs`.
    if (linux) {
        addLinuxDesktopAssets(b);
        addLinuxDuckdbAssets(b);
    } else {
        const mytable_icon = b.addInstallFileWithDir(b.path("src/apps/mytable/assets/icon.ico"), .bin, "mytable.ico");
        b.getInstallStep().dependOn(&mytable_icon.step);
    }

    const run_zsx = b.addRunArtifact(zsx_demo_exe);
    run_zsx.step.dependOn(b.getInstallStep());
    run_zsx.addPassthruArgs();
    const zsx_step = b.step("zsx", "Run the zsx markup example");
    zsx_step.dependOn(&run_zsx.step);

    const run_mytable = b.addRunArtifact(mytable_exe);
    run_mytable.step.dependOn(b.getInstallStep());
    run_mytable.addPassthruArgs();
    const mytable_step = b.step("mytable", "Run the mytable app (DBeaver-style workbench)");
    mytable_step.dependOn(&run_mytable.step);

    const run_mytable_check = b.addRunArtifact(mytable_check_exe);
    run_mytable_check.step.dependOn(b.getInstallStep());
    const mytable_check_step = b.step("mytable-check", "Run the mytable headless check");
    mytable_check_step.dependOn(&run_mytable_check.step);

    const run_gallery = b.addRunArtifact(gallery_exe);
    run_gallery.step.dependOn(b.getInstallStep());
    run_gallery.addPassthruArgs();
    const gallery_step = b.step("gallery", "Run the shadcn/ui TSX component gallery");
    gallery_step.dependOn(&run_gallery.step);

    const run_gallery_check = b.addRunArtifact(gallery_check_exe);
    run_gallery_check.step.dependOn(b.getInstallStep());
    const gallery_check_step = b.step("gallery-check", "Run the gallery headless check");
    gallery_check_step.dependOn(&run_gallery_check.step);

    // ---- unit tests ----
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/zui/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    // The tests compile the library sources directly through file imports,
    // so the translate-c modules behind `@import("glfw")` / `@import("zsk")`
    // must be reachable from the test module too.
    test_mod.addImport("glfw", glfw_c.createModule());
    test_mod.addImport("zsk", zsk_c.createModule());
    if (!linux) addNativeIncludes(b, test_mod);
    test_mod.addCSourceFile(.{
        .file = b.path("src/zui/test_stubs.c"),
        .flags = &.{},
    });

    const tests = b.addTest(.{
        .root_module = test_mod,
    });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run library unit tests");
    test_step.dependOn(&run_tests.step);

    // ---- components unit tests (the editor model + the form collection) ----
    const components_test_mod = b.createModule(.{
        .root_source_file = b.path("src/components/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    // The components' tests touch field.State, which renders: the test
    // module needs the zui import just like the library module does.
    components_test_mod.addImport("zui", zui_mod);
    const components_tests = b.addTest(.{
        .root_module = components_test_mod,
    });
    const run_components_tests = b.addRunArtifact(components_tests);
    test_step.dependOn(&run_components_tests.step);

    // ---- zsx unit tests (the bridge, the style mapping, the color parser) ----
    const zsx_test_mod = b.createModule(.{
        .root_source_file = b.path("src/zsx/tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = linux,
    });
    zsx_test_mod.addImport("zui", zui_mod);
    zsx_test_mod.addImport("components", components_mod);
    zsx_test_mod.addImport("quickjs", quickjs_c.createModule());
    if (linux) addLinuxWaylandExtras(b, zsx_test_mod) else addNativeIncludes(b, zsx_test_mod);
    // The tests drive the component registry (the bridge renders every
    // tag), which reaches the window ops through the WindowBar adapter -
    // so the test binary compiles GLFW like the apps do.
    addGlfwSources(b, zsx_test_mod, target);
    if (linux) {
        addLinuxQuickjsSources(b, zsx_test_mod);
    } else {
        for (quickjs_objs) |obj| zsx_test_mod.addObjectFile(obj);
    }
    // zui's skia wrapper (the Input caret's blink timer lives there) pulls
    // zsk_millis out of the wrapper, which in turn needs the Skia libraries.
    addZuiLinkage(b, zsx_test_mod, zsk_link, target);
    if (linux) zsx_test_mod.addRPath(zsk_link.dirname());

    const zsx_tests = b.addTest(.{
        .root_module = zsx_test_mod,
    });
    const run_zsx_tests = b.addRunArtifact(zsx_tests);
    test_step.dependOn(&run_zsx_tests.step);
}

/// Compile GLFW for the target. Windows keeps its Win32 backend; Linux
/// compiles the Wayland backend only (no X11, no Xwayland fallback).
fn addGlfwSources(b: *std.Build, mod: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    mod.addIncludePath(b.path("vendor/glfw/include"));
    if (target.result.os.tag == .linux) {
        mod.addIncludePath(b.path("vendor/glfw/src"));
        mod.addIncludePath(b.path("vendor/glfw/src/wayland-generated"));
        for (GlfwSourcesLinux) |src| {
            mod.addCSourceFile(.{
                .file = b.path(b.fmt("vendor/glfw/src/{s}", .{src})),
                .flags = &.{ "-D_GLFW_WAYLAND", "-D_GNU_SOURCE", "-DHAVE_MEMFD_CREATE" },
            });
        }
    } else {
        for (GlfwSources) |src| {
            mod.addCSourceFile(.{
                .file = b.path(b.fmt("vendor/glfw/src/{s}", .{src})),
                .flags = &.{ "-D_GLFW_WIN32", "-D_CRT_SECURE_NO_WARNINGS" },
            });
        }
    }
}

/// The Wayland helper C source (text-input-v3 + clipboard) belongs to every
/// executable module: it references GLFW's Wayland internals.
fn addLinuxWaylandExtras(b: *std.Build, mod: *std.Build.Module) void {
    mod.addIncludePath(b.path("vendor/glfw/src"));
    mod.addIncludePath(b.path("vendor/glfw/src/wayland-generated"));
    mod.addIncludePath(b.path("vendor/wayland-protocols"));
    mod.addCSourceFile(.{
        .file = b.path("src/zui/wl_extras.c"),
        .flags = &.{ "-std=c11", "-D_GNU_SOURCE" },
    });
    mod.addCSourceFile(.{
        .file = b.path("src/zui/linux_services.c"),
        .flags = &.{ "-std=c11", "-D_GNU_SOURCE" },
    });
    mod.addCSourceFile(.{
        .file = b.path("vendor/wayland-protocols/text-input-unstable-v3-protocol.c"),
        .flags = &.{"-std=c11"},
    });
}

/// Link one executable module against the zsk wrapper and the platform's
/// Skia / window / system libraries.
fn addZuiLinkage(
    b: *std.Build,
    mod: *std.Build.Module,
    zsk_link: std.Build.LazyPath,
    target: std.Build.ResolvedTarget,
) void {
    if (target.result.os.tag == .linux) {
        // A directly linked shared object: it carries the Skia/C++ half and
        // its libstdc++ dependency, so the Zig linker never needs libc++.
        mod.addObjectFile(zsk_link);
        for (SkiaSystemLibsLinux) |lib| mod.linkSystemLibrary(lib, .{});
        for (WaylandLibsLinux) |lib| mod.linkSystemLibrary(lib, .{});
    } else {
        mod.addObjectFile(zsk_link);
        mod.addLibraryPath(b.path("vendor/skia-binaries"));
        addWindowsKitsLibPath(b, mod);
        addMsvcLibPath(b, mod);
        for (SkiaLibs) |lib| mod.linkSystemLibrary(lib, .{});
        for (SystemLibs) |lib| mod.linkSystemLibrary(lib, .{});
        addNativeIncludes(b, mod);
    }
}

/// QuickJS-ng is plain C; Linux compiles it with Zig's C compiler. Windows
/// keeps the cl.exe objects (dynamic MSVC CRT).
fn addLinuxQuickjsSources(b: *std.Build, mod: *std.Build.Module) void {
    mod.addIncludePath(b.path("vendor/quickjs"));
    const sources = [_][]const u8{ "quickjs", "dtoa", "libregexp", "libunicode" };
    for (sources) |src| {
        mod.addCSourceFile(.{
            .file = b.path(b.fmt("vendor/quickjs/{s}.c", .{src})),
            .flags = &.{ "-std=c11", "-D_GNU_SOURCE", "-D_CRT_SECURE_NO_WARNINGS" },
        });
    }
}

/// Compile one C++ translation unit with the system g++ on Linux. The
/// prebuilt Skia archives are libstdc++ binaries, so their C++ half must use
/// the same ABI (Zig's bundled libc++ would not match).
fn linkGnuZsk(b: *std.Build, zsk_obj: std.Build.LazyPath) std.Build.LazyPath {
    const run = b.addSystemCommand(&.{ "g++", "-shared", "-Wl,-soname,libzsk.so", "-o" });
    const out = run.addOutputFileArg("libzsk.so");
    run.addFileArg(zsk_obj);
    run.addArgs(&.{ "-L", "vendor/skia-binaries", "-Wl,--start-group" });
    for (SkiaLibsLinux) |lib| run.addArg(b.fmt("-l{s}", .{lib}));
    run.addArg("-Wl,--end-group");
    const system = [_][]const u8{ "fontconfig", "freetype", "harfbuzz", "expat", "png16", "jpeg", "m", "dl", "pthread" };
    for (system) |lib| run.addArg(b.fmt("-l{s}", .{lib}));
    return out;
}

fn compileGnuCpp(
    b: *std.Build,
    src: []const u8,
    obj_name: []const u8,
    include_dirs: []const []const u8,
) std.Build.LazyPath {
    const run = b.addSystemCommand(&.{ "g++", "-std=c++17", "-fPIC", "-O2", "-c" });
    for (include_dirs) |inc| {
        run.addArg("-I");
        run.addArg(inc);
    }
    run.addFileArg(b.path(src));
    run.addArg("-o");
    return run.addOutputFileArg(obj_name);
}

/// The Linux desktop entry + icon. The window cannot set its icon on
/// Wayland; the icon comes from the installed .desktop file.
fn addLinuxDesktopAssets(b: *std.Build) void {
    const desktop = b.addInstallFileWithDir(
        b.path("packaging/linux/mytable.desktop"),
        .{ .custom = "share/applications" },
        "mytable.desktop",
    );
    b.getInstallStep().dependOn(&desktop.step);
    const sizes = [_][]const u8{ "16", "32", "48", "64", "128", "256", "512" };
    for (sizes) |size| {
        const icon = b.addInstallFileWithDir(
            b.path(b.fmt("packaging/linux/icons/{s}x{s}/apps/mytable.png", .{ size, size })),
            .{ .custom = b.fmt("share/icons/hicolor/{s}x{s}/apps", .{ size, size }) },
            "mytable.png",
        );
        b.getInstallStep().dependOn(&icon.step);
    }
}

fn addLinuxDuckdbAssets(b: *std.Build) void {
    const lib = b.addInstallFileWithDir(b.path("vendor/duckdb/libduckdb.so"), .bin, "libduckdb.so");
    b.getInstallStep().dependOn(&lib.step);
    const ext_root = "bin/extensions/v2.0.1/linux_amd64";
    const names = [_][]const u8{
        "httpfs", "mysql_scanner", "postgres_scanner", "excel", "elasticsearch",
    };
    for (names) |name| {
        const rel = b.fmt("vendor/duckdb/extensions/v2.0.1/linux_amd64/{s}.duckdb_extension", .{name});
        const path = linuxFilePath(b, rel) orelse continue;
        const file = b.addInstallFileWithDir(
            path,
            .{ .custom = ext_root },
            b.fmt("{s}.duckdb_extension", .{name}),
        );
        b.getInstallStep().dependOn(&file.step);
    }
}

fn linuxFilePath(b: *std.Build, path: []const u8) ?std.Build.LazyPath {
    std.Io.Dir.access(.cwd(), b.graph.io, path, .{}) catch return null;
    return b.path(path);
}

/// Build one zui application executable: a Zig root module plus the GLFW
/// win32 sources, the MSVC-compiled zsk wrapper and the Skia libraries.
/// Every app gets the `components` module; it is lazily analyzed, so apps
/// that never `@import("components")` pay nothing for it.
/// `gui` links it as a Windows GUI subsystem app: opening the executable
/// then shows no console window (the check driver stays a console app so
/// its diagnostics still print).
fn addApp(
    b: *std.Build,
    name: []const u8,
    root: []const u8,
    zui_mod: *std.Build.Module,
    components_mod: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    zsk_link: std.Build.LazyPath,
    gui: bool,
) *std.Build.Step.Compile {
    const app_mod = b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
        .link_libc = target.result.os.tag == .linux,
    });
    app_mod.addImport("zui", zui_mod);
    app_mod.addImport("components", components_mod);
    if (target.result.os.tag == .linux) addLinuxWaylandExtras(b, app_mod) else addNativeIncludes(b, app_mod);
    addGlfwSources(b, app_mod, target);
    addZuiLinkage(b, app_mod, zsk_link, target);

    const app_exe = b.addExecutable(.{
        .name = name,
        .root_module = app_mod,
    });
    if (gui and target.result.os.tag == .windows) app_exe.subsystem = .windows;
    if (target.result.os.tag == .linux) {
        app_exe.root_module.addRPathSpecial("$ORIGIN");
        app_exe.root_module.addRPathSpecial("$ORIGIN/../lib/mytable");
    }
    b.installArtifact(app_exe);
    return app_exe;
}

/// Build a zsx app: a root module that imports `zui`, `components`, `zsx`
/// and the embedded component bundle, linked against the same window /
/// Skia stack as every other zui app. `duckdb` apps additionally link the
/// DuckDB import library and install its DLL next to the executable.
fn addZshAppFrom(
    b: *std.Build,
    name: []const u8,
    root: []const u8,
    app_zig: std.Build.LazyPath,
    js_module_name: []const u8,
    zui_mod: *std.Build.Module,
    components_mod: *std.Build.Module,
    zsx_mod: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    zsk_link: std.Build.LazyPath,
    gui: bool,
    duckdb: bool,
    engine_mod: *std.Build.Module,
) *std.Build.Step.Compile {
    const app_mod = b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
        .link_libc = target.result.os.tag == .linux,
    });
    app_mod.addImport("zui", zui_mod);
    app_mod.addImport("components", components_mod);
    app_mod.addImport("zsx", zsx_mod);
    app_mod.addImport(js_module_name, b.createModule(.{
        .root_source_file = app_zig,
        .target = target,
        .optimize = optimize,
    }));
    if (target.result.os.tag == .linux) addLinuxWaylandExtras(b, app_mod) else addNativeIncludes(b, app_mod);
    addGlfwSources(b, app_mod, target);
    addZuiLinkage(b, app_mod, zsk_link, target);
    if (duckdb) {
        app_mod.addLibraryPath(b.path("vendor/duckdb"));
        app_mod.linkSystemLibrary("duckdb", .{});
        if (target.result.os.tag != .linux) {
            // The engine's data-source layer: the native file picker
            // (comdlg32) and the Elasticsearch REST client (winhttp).
            app_mod.linkSystemLibrary("comdlg32", .{});
            app_mod.linkSystemLibrary("winhttp", .{});
        }
        app_mod.addImport("engine", engine_mod);
    }
    const app_exe = b.addExecutable(.{
        .name = name,
        .root_module = app_mod,
    });
    if (gui and target.result.os.tag == .windows) app_exe.subsystem = .windows;
    if (target.result.os.tag == .linux) {
        app_exe.root_module.addRPathSpecial("$ORIGIN");
        app_exe.root_module.addRPathSpecial("$ORIGIN/../lib/mytable");
    }
    b.installArtifact(app_exe);

    if (duckdb) {
        if (target.result.os.tag != .linux) {
            // The DuckDB runtime must sit next to the executable - and so must
            // the two extension runtime DLLs: the statically linked
            // mysql_scanner links libmariadb, elasticsearch links libcurl.
            const dll = b.addInstallFileWithDir(b.path("vendor/duckdb/bin/duckdb.dll"), .bin, "duckdb.dll");
            b.getInstallStep().dependOn(&dll.step);
            const mariadb = b.addInstallFileWithDir(b.path("vendor/duckdb/bin/libmariadb.dll"), .bin, "libmariadb.dll");
            b.getInstallStep().dependOn(&mariadb.step);
            const curl = b.addInstallFileWithDir(b.path("vendor/duckdb/bin/libcurl.dll"), .bin, "libcurl.dll");
            b.getInstallStep().dependOn(&curl.step);
        }
    }
    return app_exe;
}

/// Compile the vendored QuickJS-ng C sources with MSVC's cl.exe (the .obj
/// files link the dynamic CRT, which the zsx module then links against -
/// the same pattern as `compileMsvcCpp`). quickjs-ng is C11, not C++.
///
/// The cl flags travel in the command line (through the batch file's `%*`),
/// not inside the batch: a builder generated like that is invisible to the
/// build cache, so changing a flag would keep the stale objects. `/GS-`
/// keeps the range-check helpers out of the objects: they pull in
/// `gs_report.obj` from the static VC startup, which also defines
/// `__report_gsfailure` and collides with the vcruntime DLL import.
fn compileQuickjs(b: *std.Build) []const std.Build.LazyPath {
    const vcvars = findVcvars(b) orelse @panic(
        \\MyTable build error: could not locate the MSVC build environment.
        \\Install Visual Studio with the "Desktop development with C++"
        \\workload (any 2019/2022 edition).
    );

    const bat_path = ".compile_cl_c.bat";
    const bat = std.fmt.allocPrint(
        b.allocator,
        "@echo off\r\n" ++
            "call \"{s}\" >nul 2>&1\r\n" ++
            "cl /nologo %*\r\n",
        .{vcvars},
    ) catch @panic("OOM");
    std.Io.Dir.cwd().writeFile(b.graph.io, .{ .sub_path = bat_path, .data = bat }) catch
        @panic("failed to write build script");

    // The flags are arguments to the batch (hence to cl), so a flag change
    // re-hashes the step instead of silently reusing stale objects.
    const cl_flags = [_][]const u8{
        "/c", "/std:c11",        "/MD", "/GS-", "/utf-8", "/D_CRT_SECURE_NO_WARNINGS",
        "/I", "vendor\\quickjs",
    };

    const sources = [_][]const u8{ "quickjs", "dtoa", "libregexp", "libunicode" };
    var objs: std.ArrayList(std.Build.LazyPath) = .empty;
    for (sources) |src| {
        const run = b.addSystemCommand(&.{ "cmd", "/c", bat_path });
        for (cl_flags) |flag| run.addArg(flag);
        run.addArg(b.fmt("vendor\\quickjs\\{s}.c", .{src}));
        const obj = run.addPrefixedOutputFileArg("/Fo:", b.fmt("{s}.obj", .{src}));
        objs.append(b.allocator, obj) catch @panic("OOM");
    }
    return objs.items;
}

/// Transpile a TSX component file to plain JS with the toolchain the
/// developer has available - Bun if it is on the PATH, esbuild from the
/// dev dependencies otherwise (the runtime's globals are expected in the
/// output, so this is a transform, not a bundle). The generated Zig file
/// inlines the JS as a string literal; importing it as `zsx_app_js` is how
/// the app carries the component source into the executable.
fn buildComponentBundle(b: *std.Build, src: []const u8) std.Build.LazyPath {
    const run = b.addSystemCommand(&.{ "node", "--experimental-strip-types" });
    run.addFileArg(b.path("scripts/build_component.mjs"));
    // The source must be a file argument: a plain string argument would not
    // invalidate the step when the component changes.
    run.addFileArg(b.path(src));
    // The components the source imports (it bundles them through esbuild),
    // registered as step inputs so an edit to any of them re-runs the
    // compile - without these only `src` itself is tracked.
    // The component files the source bundles: file arguments so the step
    // re-runs when any of them changes (a change to only `src` would
    // otherwise be missed).
    // The component files live in the app's `components` subdirectory.
    const components_dir = std.fs.path.dirname(src) orelse "";
    const components = [_][]const u8{
        "components/theme.ts",
        "components/sidebar.tsx",
        "components/tabbar.tsx",
        "components/result_panel.tsx",
        "components/statusbar.tsx",
        "components/menubar.tsx",
        "components/editor_pane.tsx",
        "components/info_panel.tsx",
        "components/table_panel.tsx",
        "components/mysql.ts",
        "components/about_dialog.tsx",
        "components/dialogs.tsx",
    };
    for (components) |name| {
        const arg = std.fmt.allocPrint(b.graph.arena, "{s}/{s}", .{ components_dir, name }) catch continue;
        // Only register files that exist (the app may not use every helper).
        std.Io.Dir.access(.cwd(), b.graph.io, arg, .{}) catch continue;
        run.addFileArg(b.graph.cwdRelativePath(arg));
    }
    // The shared TSX design system (src/ui/**). Every app may import it, so
    // every bundle tracks the files: editing a component re-bundles the
    // gallery / mytable instead of serving a stale app.zig.
    const ui_files = [_][]const u8{
        "src/ui/theme.ts",
        "src/ui/utils.ts",
        "src/ui/icons.tsx",
        "src/ui/overlay_host.tsx",
        "src/ui/primitives.tsx",
        "src/ui/forms.tsx",
        "src/ui/nav.tsx",
        "src/ui/overlays.tsx",
        "src/ui/data.tsx",
        "src/ui/index.ts",
    };
    for (ui_files) |path| {
        std.Io.Dir.access(.cwd(), b.graph.io, path, .{}) catch continue;
        run.addFileArg(b.graph.cwdRelativePath(path));
    }
    return run.addOutputFileArg("app.zig");
}

/// Compile a single C++ translation unit with MSVC's cl.exe and return the
/// produced object file. Zig's bundled clang cannot compile C++ against the
/// MSVC STL (its own libc++ headers conflict), so we delegate to cl.exe, whose
/// ABI matches the prebuilt Skia static libraries.
fn compileMsvcCpp(
    b: *std.Build,
    src: []const u8,
    obj_name: []const u8,
    include_dirs: []const []const u8,
) std.Build.LazyPath {
    const vcvars = findVcvars(b) orelse @panic(
        \\MyTable build error: could not locate the MSVC build environment.
        \\Install Visual Studio with the "Desktop development with C++"
        \\workload (any 2019/2022 edition).
    );

    const bat_path = ".compile_cl.bat";

    var includes: std.ArrayList(u8) = .empty;
    for (include_dirs) |inc| {
        includes.appendSlice(b.allocator, " /I \"") catch @panic("OOM");
        includes.appendSlice(b.allocator, inc) catch @panic("OOM");
        includes.append(b.allocator, '"') catch @panic("OOM");
    }

    const bat = std.fmt.allocPrint(
        b.allocator,
        "@echo off\r\n" ++
            "call \"{s}\" >nul 2>&1\r\n" ++
            "cl /nologo /c /EHsc /MD /std:c++17 /utf-8{s} %*\r\n",
        .{ vcvars, includes.items },
    ) catch @panic("OOM");
    std.Io.Dir.cwd().writeFile(b.graph.io, .{ .sub_path = bat_path, .data = bat }) catch @panic("failed to write build script");

    const run = b.addSystemCommand(&.{ "cmd", "/c", bat_path });
    run.addFileArg(b.path(src));
    return run.addPrefixedOutputFileArg("/Fo:", obj_name);
}

/// Add the include directories that cl.exe would use (MSVC + Windows SDK).
///
/// Zig's build system does not always propagate the locally detected MSVC /
/// Windows SDK include paths to embedded C compilations, so we add them
/// explicitly, mirroring what vcvars64.bat puts into INCLUDE.
fn addNativeIncludes(b: *std.Build, mod: *std.Build.Module) void {
    for (nativeIncludeDirs(b)) |inc| {
        mod.addIncludePath(.{ .cwd_relative = inc });
    }
}

fn nativeIncludeDirs(b: *std.Build) []const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    const alloc = b.allocator;

    // MSVC headers: <vsroot>\VC\Tools\MSVC\<ver>\{include, atlmfc\include}
    if (findVcvars(b)) |vcvars| {
        const d1 = std.fs.path.dirname(vcvars) orelse return list.items;
        const d2 = std.fs.path.dirname(d1) orelse return list.items;
        const vc_root = std.fs.path.dirname(d2) orelse return list.items;
        const tools = std.fs.path.join(alloc, &.{ vc_root, "Tools", "MSVC" }) catch return list.items;
        var tools_dir = std.Io.Dir.openDirAbsolute(b.graph.io, tools, .{ .iterate = true }) catch return list.items;
        defer tools_dir.close(b.graph.io);
        var it = tools_dir.iterateAssumeFirstIteration();
        var best: ?[]const u8 = null;
        while (true) {
            const entry = it.next(b.graph.io) catch break;
            const e = entry orelse break;
            if (e.kind != .directory) continue;
            const full = std.fs.path.join(alloc, &.{ tools, e.name }) catch continue;
            const inc = std.fs.path.join(alloc, &.{ full, "include" }) catch continue;
            std.Io.Dir.accessAbsolute(b.graph.io, inc, .{}) catch continue;
            if (best == null or std.mem.order(u8, e.name, std.fs.path.basename(best.?)) == .gt) {
                best = full;
            }
        }
        if (best) |ver_dir| {
            if (std.fs.path.join(alloc, &.{ ver_dir, "include" })) |inc| {
                list.append(alloc, inc) catch {};
            } else |_| {}
            const atlmfc = std.fs.path.join(alloc, &.{ ver_dir, "atlmfc", "include" }) catch null;
            if (atlmfc) |a| {
                std.Io.Dir.accessAbsolute(b.graph.io, a, .{}) catch {
                    list.append(alloc, a) catch {};
                };
            }
        }
    }

    // Windows SDK headers: <kits>\10\Include\<ver>\{ucrt, um, shared}
    if (findWindowsKitsInclude(b)) |sdk_inc| {
        for ([_][]const u8{ "ucrt", "um", "shared" }) |sub| {
            list.append(alloc, std.fs.path.join(alloc, &.{ sdk_inc, sub }) catch continue) catch {};
        }
    }

    return list.items;
}

fn findWindowsKitsInclude(b: *std.Build) ?[]const u8 {
    const alloc = b.allocator;
    const drives = [_][]const u8{ "C:", "D:", "E:", "F:", "G:" };
    const dirs = [_][]const u8{ "Program Files (x86)", "Program Files", "" };
    var best: ?[]const u8 = null;
    for (drives) |drive| for (dirs) |dir| {
        const kits = std.fmt.allocPrint(alloc, "{s}\\{s}\\Windows Kits\\10\\Include", .{ drive, dir }) catch continue;
        var iterate_dir = std.Io.Dir.openDirAbsolute(b.graph.io, kits, .{ .iterate = true }) catch continue;
        defer iterate_dir.close(b.graph.io);
        var it = iterate_dir.iterateAssumeFirstIteration();
        while (true) {
            const entry = it.next(b.graph.io) catch break;
            const e = entry orelse break;
            const full = std.fs.path.join(alloc, &.{ kits, e.name }) catch continue;
            const ucrt = std.fs.path.join(alloc, &.{ full, "ucrt" }) catch continue;
            std.Io.Dir.accessAbsolute(b.graph.io, ucrt, .{}) catch continue;
            if (best == null or std.mem.order(u8, e.name, std.fs.path.basename(best.?)) == .gt) {
                best = full;
            }
        }
    };
    return best;
}
fn addWindowsKitsLibPath(b: *std.Build, mod: *std.Build.Module) void {
    const alloc = b.allocator;
    const drives = [_][]const u8{ "C:", "D:", "E:", "F:", "G:" };
    const dirs = [_][]const u8{ "Program Files (x86)", "Program Files", "" };
    var best: ?[]const u8 = null;
    for (drives) |drive| for (dirs) |dir| {
        const libs = std.fmt.allocPrint(alloc, "{s}\\{s}\\Windows Kits\\10\\Lib", .{ drive, dir }) catch continue;
        var iterate_dir = std.Io.Dir.openDirAbsolute(b.graph.io, libs, .{ .iterate = true }) catch continue;
        defer iterate_dir.close(b.graph.io);
        var it = iterate_dir.iterateAssumeFirstIteration();
        while (true) {
            const entry = it.next(b.graph.io) catch break;
            const e = entry orelse break;
            const full = std.fs.path.join(alloc, &.{ libs, e.name }) catch continue;
            const ucrt = std.fs.path.join(alloc, &.{ full, "ucrt", "x64" }) catch continue;
            std.Io.Dir.accessAbsolute(b.graph.io, ucrt, .{}) catch continue;
            if (best == null or std.mem.order(u8, e.name, std.fs.path.basename(best.?)) == .gt) {
                best = ucrt;
            }
        }
    };
    if (best) |lib_dir| {
        mod.addLibraryPath(.{ .cwd_relative = lib_dir });
        // The um/x64 directory holds the OS import libraries (uuid.lib et al.).
        const ver_dir = std.fs.path.dirname(std.fs.path.dirname(lib_dir) orelse lib_dir) orelse lib_dir;
        const um = std.fs.path.join(alloc, &.{ ver_dir, "um", "x64" }) catch lib_dir;
        std.Io.Dir.accessAbsolute(b.graph.io, um, .{}) catch return;
        mod.addLibraryPath(.{ .cwd_relative = um });
    }
}

/// Add the MSVC tools lib directory (lib\x64) so the C/C++ runtime import
/// libraries (msvcprt.lib, vcruntime.lib, msvcrt.lib) can be found by the linker.
fn addMsvcLibPath(b: *std.Build, mod: *std.Build.Module) void {
    const vcvars = findVcvars(b) orelse return;
    const d1 = std.fs.path.dirname(vcvars) orelse return;
    const d2 = std.fs.path.dirname(d1) orelse return;
    const vc_root = std.fs.path.dirname(d2) orelse return;
    const tools = std.fs.path.join(b.allocator, &.{ vc_root, "Tools", "MSVC" }) catch return;
    var tools_dir = std.Io.Dir.openDirAbsolute(b.graph.io, tools, .{ .iterate = true }) catch return;
    defer tools_dir.close(b.graph.io);
    var it = tools_dir.iterateAssumeFirstIteration();
    var best: ?[]const u8 = null;
    while (true) {
        const entry = it.next(b.graph.io) catch break;
        const e = entry orelse break;
        if (e.kind != .directory) continue;
        const lib = std.fs.path.join(b.allocator, &.{ tools, e.name, "lib", "x64" }) catch continue;
        std.Io.Dir.accessAbsolute(b.graph.io, lib, .{}) catch continue;
        if (best == null or std.mem.order(u8, e.name, std.fs.path.basename(best.?)) == .gt) {
            best = lib;
        }
    }
    if (best) |lib_dir| {
        mod.addLibraryPath(.{ .cwd_relative = lib_dir });
    }
}
/// Locate the Visual Studio build environment by scanning the usual paths.
fn findVcvars(b: *std.Build) ?[]const u8 {
    const alloc = b.allocator;
    const editions = [_][]const u8{ "2022", "2019" };
    const flavors = [_][]const u8{ "Community", "Professional", "Enterprise", "BuildTools" };
    const dirs = [_][]const u8{ "Program Files", "Program Files (x86)" };
    const drives = [_][]const u8{ "C:", "D:", "E:", "F:", "G:" };
    for (drives) |drive| for (dirs) |dir| for (editions) |ed| for (flavors) |fl| {
        const out = std.fmt.allocPrint(
            alloc,
            "{s}\\{s}\\Microsoft Visual Studio\\{s}\\{s}\\VC\\Auxiliary\\Build\\vcvars64.bat",
            .{ drive, dir, ed, fl },
        ) catch continue;
        std.Io.Dir.accessAbsolute(b.graph.io, out, .{}) catch continue;
        return out;
    };
    return null;
}
