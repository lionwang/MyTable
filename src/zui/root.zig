//! zui - a Skia based declarative UI library for Zig, inspired by Freya.
//!
//! This file is the module's aggregation root and its export surface: the
//! build wires the `zui` module here (`src/zui/root.zig`), and everything a
//! consumer may touch is re-exported below - when the module is packaged or
//! exported as a shared library, this is the contract that ships. zui never
//! imports the modules above it (`components`, `zsx`): the dependency runs
//! one way.
//!
//! Freya's stack maps onto zui like this:
//!   * dioxus (components + hooks) -> `element` + `context`
//!   * signals                  -> `signal` / `Context.useState`
//!   * skia                     -> `skia` (thin Zig bindings over the `zsk` C ABI)
//!   * taffy (flexbox)          -> `layout`
//!   * winit                    -> `window` (GLFW)
//!   * the renderer             -> `paint`
//!   * the event loop           -> `app`
//!
//! A zui app is a component: a struct with a `render` function that returns an
//! `Element` tree and reads/writes state through hooks.
//!
//! ```zig
//! const zui = @import("zui");
//! const ui = zui.widgets;
//!
//! pub const Counter = struct {
//!     pub fn render(ctx: *zui.Context, props: void) zui.Element {
//!         var count = ctx.useState(i32, 0);
//!         return ui.column(ctx, .{
//!             .style = .{ .gap = 12, .align_items = .center },
//!             .children = &.{
//!                 ui.text(.{ .font_size = 32 }, try std.fmt.allocPrint(ctx.arena, "{d}", .{count.get()})),
//!                 ui.button(ctx, .{ .label = "+1", .onclick = count.handler(...) }),
//!             },
//!         });
//!     }
//! };
//!
//! pub fn main() !void {
//!     try zui.launch(Counter, .{});
//! }
//! ```

const std = @import("std");
const builtin = @import("builtin");

/// The module version, bumped with breaking changes to the export surface.
pub const version = "0.1.0";

pub const skia = @import("skia.zig");
pub const window = @import("window.zig");
pub const events = @import("events.zig");
/// The DOM-style event dispatcher: capture / bubble phases, implicit
/// pointer capture, click synthesis, hit testing. See the module docs.
pub const dispatch = @import("dispatch.zig");
pub const element = @import("element.zig");
pub const context = @import("context.zig");
pub const signal = @import("signal.zig");
pub const node = @import("node.zig");
pub const reconcile = @import("reconcile.zig");
pub const layout = @import("layout/layout.zig");
pub const paint = @import("paint.zig");
pub const app = @import("app.zig");
pub const widgets = @import("widgets/widgets.zig");
pub const tray = @import("tray.zig");
/// The input-method facade: IMM/TSF on Windows, text-input-v3 on Wayland.
pub const ime = if (builtin.os.tag == .windows) @import("ime.zig") else @import("ime_wayland.zig");
pub const tsf = if (builtin.os.tag == .windows) @import("tsf.zig") else @import("tsf_stub.zig");
/// Wayland text-input and clipboard glue (no-op / unused on Windows).
pub const wayland = @import("wayland.zig");
/// Platform system services. On Windows this is the raw Win32 binding set
/// (handles, icons, dialogs, HTTP); on Linux the same names are backed by
/// POSIX / XDG-portal / libcurl implementations.
pub const win32 = @import("win32.zig");

pub const Window = window.Window;
pub const Element = element.Element;
pub const Style = element.Style;
pub const Edges = element.Edges;
pub const Handler = element.Handler;
pub const Context = context.Context;
pub const State = context.State;
pub const App = app.App;
pub const AppConfig = app.AppConfig;
pub const Tray = tray.Tray;
pub const MenuItem = tray.MenuItem;

/// Ergonomic element constructors (`ui.column`, `ui.text`, ...).
pub const ui = widgets;

/// Launch an application whose root component is `Root`.
///
/// `Root` is a struct with an optional `pub const Props` and a
/// `pub fn render(ctx: *Context, props: Props) Element`.
pub fn launch(comptime Root: anytype, args: anytype) !void {
    // Normalize the props: `void` roots are called with `launch(Root, .{})`.
    const Props = if (@hasDecl(Root, "Props")) Root.Props else void;
    const props: Props = if (Props == void) {} else args;
    var application = try App.init(std.heap.page_allocator, Root, props, .{});
    defer application.deinit();
    try application.run();
}

/// Like `launch`, but with an `AppConfig`: the window title / size, the
/// background, the frameless title bar, and bundled fonts (`config.fonts`).
pub fn launchConfigured(comptime Root: anytype, args: anytype, config: AppConfig) !void {
    const Props = if (@hasDecl(Root, "Props")) Root.Props else void;
    const props: Props = if (Props == void) {} else args;
    var application = try App.init(std.heap.page_allocator, Root, props, config);
    defer application.deinit();
    try application.run();
}
