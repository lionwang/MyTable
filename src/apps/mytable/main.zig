//! zui_mytable — the database manager (the DBeaver-style workbench).
//!
//! A DBeaver-style database manager built on the same stack as the
//! workbench: the interface is `app.zsx` (TSX, bundled at build time with
//! its split-out component files, evaluated by the zsx engine thread); the
//! data side stays native — the shared DuckDB in-memory database (`src/
//! engine`, on its own worker thread), reached from TSX through host calls:
//!
//!   zsx.call("catalog")            => every source's tables
//!   zsx.call("query", {sql})       => {"columns":[..],"rows":[[..]],..}
//!   zsx.call("workspace_load")     => the saved query tabs
//!
//!   zig build mytable         run the window
//!   zig build mytable-check   headless check: the docked shell, the
//!                         catalog tree with columns, query tabs, restore

const std = @import("std");
const zui = @import("zui");
const zsx = @import("zsx");

const engine_mod = @import("engine").engine;
const ops = @import("engine").host_ops;

/// The TSX app, transpiled at build time and embedded as a string.
const app_js = @import("zsx_mytable_app_js").source;

/// The app root: renders the TSX tree and pumps DuckDB completions into
/// their waiting promises (see `ops.deliverReplies`).
const Root = struct {
    /// A struct, not a bare pointer: zui boxes the root props as a
    /// `*anyopaque`, and Zig does not implicitly cast double pointers.
    pub const Props = struct {
        host: *zsx.Host,
    };

    pub fn render(ctx: *zui.Context, props: Props) zui.Element {
        // Deliver finished queries before the frame's tree is built, so a
        // completion that landed while the app idled shows up this frame.
        ops.deliverReplies(props.host);
        return props.host.element(ctx);
    }
};

pub fn main() !void {
    const allocator = std.heap.page_allocator;

    var db_engine = try engine_mod.Engine.create(allocator);
    defer db_engine.destroy();

    var host = try zsx.Host.init(allocator, .{
        .call_handler = .{
            .context = undefined,
            .handle = ops.handle,
        },
    });
    defer host.deinit();
    // The handler needs the app context, which could not be built before
    // the host (the handler is registered in the config): stitch it up now.
    var app_ctx: ops.Studio = .{ .alloc = allocator, .engine = db_engine };
    host.config.call_handler.?.context = &app_ctx;

    try host.load(app_js);

    const props: Root.Props = .{ .host = host };
    // Frameless with the app's own caption: the menu bar row carries the
    // window buttons (<WindowBar>), so the built-in title bar is off and
    // the whole height is content. The window opens centered on the
    // primary monitor's work area.
    try zui.launchConfigured(Root, props, .{
        .title = "MyTable",
        .width = 1240,
        .height = 800,
        .background = 0xFFFFFFFF,
        .system_menu = false,
        .title_bar = false,
        .center = true,
        // The mytable icon (installed next to the exe by build.zig): the
        // title bar, Alt+Tab and the taskbar all take it.
        .icon = "mytable.ico",
        // The TSF store bridge (zui/tsf.zig): sink refs + cookies fixed.
        .enable_tsf = true,
    });
}
