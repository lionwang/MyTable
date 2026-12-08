//! zsx - TypeScript components for zui, mirroring nsh (Native Shell).
//!
//! This file is the module's aggregation root and its export surface: the
//! build wires the `zsx` module here (`src/zsx/root.zig`), and everything a
//! consumer may touch is re-exported below - when the module is packaged or
//! exported as a shared library, this is the contract that ships.
//!
//! nsh is a native UI framework written in Rust: an app's screens are
//! authored in TSX, run in a sandboxed QuickJS engine on a dedicated
//! thread, and rendered by the platform's own views (UIKit, Win32, GTK,
//! ...) through a mount protocol. zsx is the same idea on top of zui:
//!
//! ```text
//!   TypeScript component ──┐
//!       (TSX, compiled     │
//!        by the toolchain) ▼
//!                  ┌──────────────────────────────────────┐
//!                  │ Host (src/zsx/host.zig)              │
//!                  │  engine thread: QuickJS (`vm.zig`)   │
//!                  │  + the reactive runtime (`ts/zsx.js`)│
//!                  │      signal / memo / effect / mount  │
//!                  └───────────┬──────────────────────────┘
//!                      JSON    │   press events (handler ids)
//!                  snapshot    ▼
//!                  ┌──────────────────────────────────────┐
//!                  │ bridge (`bridge.zig`)                │
//!                  │  JSON tree -> zui Element tree       │
//!                  └──────────────────────────────────────┘
//! ```
//!
//! Usage from a zui app:
//!
//! ```zig
//! const zsx = @import("zsx");
//!
//! pub fn main() !void {
//!     var host = try zsx.Host.init(std.heap.page_allocator, .{});
//!     defer host.deinit();
//!     try host.load(app_js); // plain JS, or TSX bundled at build time
//!     try zui.launch(Root, .{ .host = host });
//! }
//!
//! const Root = struct {
//!     pub const Props = struct { host: *zsx.Host };
//!     pub fn render(ctx: *zui.Context, props: Props) zui.Element {
//!         return props.host.element(ctx);
//!     }
//! };
//! ```
//!
//! Layering: zsx depends on `zui` (public module) and `components` (the
//! editor model behind `<Input>`); neither imports zsx. Windows compiles
//! the QuickJS objects with MSVC's cl.exe, exactly like the Skia wrapper;
//! Linux compiles the same C sources with Zig's C compiler and links against
//! the Wayland backend.

const std = @import("std");

/// The module version, bumped with breaking changes to the export surface.
pub const version = "0.1.0";

// --- the embedding API -------------------------------------------------

/// The connection between a zui app and the TypeScript component world:
/// starts the engine thread, owns the inbox / snapshot channels and the
/// per-`<Input>` editor states.
pub const Host = @import("host.zig").Host;
/// Host configuration (`max_snapshot_bytes`, the `zsx.call` handler, ...).
pub const Config = @import("host.zig").Config;
/// The app's side of `zsx.call`: runs on the engine thread, answers from
/// any thread through `Host.postReply`.
pub const CallHandler = @import("host.zig").CallHandler;
/// The engine's lifecycle state, read by the UI each frame.
pub const Status = @import("host.zig").Status;
/// The answer to a `zsx.call`, delivered to the waiting promise.
pub const Reply = @import("host.zig").Reply;

/// A thin Zig wrapper over the QuickJS-ng C API (runtime/context lifecycle,
/// evaluation, native function registration). Exposed for embedders that
/// want their own engine thread; `Host` drives one internally.
pub const Vm = @import("vm.zig").Vm;

// --- the bridge layer ---------------------------------------------------
//
// Public because it is the zsx side of the zsx<->zui boundary: the JSON
// snapshot protocol's Zig half. Tests and alternative hosts consume these
// directly; `Host.element` is the normal entry point.

/// The JSON snapshot -> zui Element tree converter.
pub const bridge = @import("bridge.zig");
/// The native editor behind the `<Input>` node (built on
/// `components.editor`): the persistent `EditorState` / `Registry` and the
/// zui component the bridge drops into the tree.
pub const input = @import("input.zig");

/// Pipe-safe logging for zsx's own diagnostics: `std.debug.print` /
/// `std.log` deadlock on a piped stderr in this toolchain (see the module
/// docs); anything zsx logs from any thread goes through here.
pub const log = @import("log.zig");
