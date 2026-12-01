//! The zsx host: owns the QuickJS engine thread and bridges it to zui.
//!
//! nsh (Native Shell, the Rust framework zsx follows) runs its TSX modules
//! in a sandboxed VM on a dedicated engine thread and turns component
//! renders into mount batches the platform applies. zsx mirrors that, with
//! the batch replaced by a JSON snapshot of the whole tree - the zui side
//! already diffs element trees every frame, so a snapshot plus `reconcile`
//! is the simpler equivalent of nsh's incremental `Create`/`Insert`/
//! `Remove` ops (see `bridge.zig` for the format and the trade-off).
//!
//! Threading model:
//!
//! ```text
//!   UI thread (zui frame loop)            engine thread (QuickJS)
//!   ─────────────────────────             ──────────────────────
//!   host.element(ctx)        ← snapshot ←  __zsx_commit(json)
//!      builds zui Elements       (JSON)      effect reruns
//!   onclick ─> host.postEvent(id) ─ inbox → __zsx_dispatch(id)
//! ```
//!
//! The inbox is a mutex/condition-protected queue of `Message`s; the
//! snapshot is a single JSON string under its own mutex with a revision
//! counter. Both threads only ever touch their own side of each structure:
//! the engine writes snapshots, the UI reads them; the UI posts events, the
//! engine consumes them.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const vm_mod = @import("vm.zig");
const bridge = @import("bridge.zig");
const input_mod = @import("input.zig");
const log = @import("log.zig");

const q = @import("quickjs");

/// The TypeScript runtime compiled to plain JS (`ts/zsx.js`): `signal`,
/// `memo`, `effect`, `h`, `mount` and the built-in components. The host
/// evaluates it before any component code, so components authored as plain
/// JS work with no bundler at all.
const runtime_js = @embedFile("ts/zsx.js");

/// Host configuration.
pub const Config = struct {
    /// Maximum bytes accepted for a single committed tree snapshot.
    max_snapshot_bytes: usize = 32 << 20,
    /// Maximum bytes of a component source file loaded with `loadFile`.
    max_source_bytes: usize = 32 << 20,
    /// The handler for `zsx.call` from component code (null disables host
    /// calls: `zsx.call` rejects immediately).
    call_handler: ?CallHandler = null,
    /// Native components callable from zsx markup: `<name>` in a component
    /// tree renders `render` with the raw JSON node as its props (style,
    /// attributes and children, as parsed JSON values). This is how a TSX
    /// app drops a native Zig widget into its markup:
    ///
    /// ```zig
    /// .{ .components = &.{
    ///     .{ .name = "data-grid", .render = DataGrid.render },
    /// } }
    /// ```
    components: []const ComponentBinding = &.{},
};

/// One entry of `Config.components` (see there).
pub const ComponentBinding = struct {
    /// The tag name the markup uses (`<name ...>`); case-sensitive, and it
    /// wins over the built-in tags of the same name.
    name: []const u8,
    /// Renders the component. `node` is the committed JSON node - an
    /// object carrying `type`, `style`, the attributes and `children`.
    /// Build the element with `ctx.arena` / `ctx.componentProps` like any
    /// zui render function.
    render: *const fn (ctx: *zui.Context, node: std.json.Value) zui.Element,
};

/// The engine's current state, read by the UI each frame under
/// `snapshot_mutex` (the engine thread is the only writer).
pub const Status = union(enum) {
    /// The engine thread has not finished starting yet.
    starting,
    /// The runtime is loaded; component code may or may not have been.
    ready,
    /// A script (the runtime or a component) failed to evaluate. The
    /// string is owned by the host.
    failed: []const u8,
};

/// One message destined for the engine thread. The inbox carries UI events
/// and *host replies* (both wake the engine; the replies resolve promises
/// that component code is waiting on).
const Message = union(enum) {
    /// Script source to evaluate (owned by the host; freed on the engine
    /// thread after evaluation).
    load: []const u8,
    /// An event handler invocation (the id the JS runtime assigned in the
    /// committed tree). Pointer events carry the position in window-logical
    /// pixels; non-pointer events leave it at 0, 0.
    event: struct { id: u32, x: f32 = 0, y: f32 = 0 },
    /// The new text of an `Input` node, posted by the bridge's native
    /// editor (owned by the host; freed on the engine thread).
    input_text: struct { id: u32, text: []const u8 },
    /// A reply to a host call the component made through `zsx.call`: the
    /// payload is owned by the host and freed after delivery.
    reply: Reply,
    /// Stop the engine thread.
    quit,
};

/// The answer to a `zsx.call` the engine handed to the app's call handler.
pub const Reply = struct {
    seq: u32,
    ok: bool,
    /// The JSON string the handler produced (`null` is allowed); the runtime
    /// hands it to the promise unresolved and un-parsed.
    json: []const u8,
};

/// The app's side of the host API: `zsx.call(op, payload)` from component
/// code becomes a call to `handle` *on the engine thread*. Handlers must
/// not block: do the work elsewhere (a worker thread of your own) and post
/// the reply with `Host.postReply` when it lands.
pub const CallHandler = struct {
    context: *anyopaque,
    handle: *const fn (
        context: *anyopaque,
        host: *Host,
        op: []const u8,
        payload: []const u8,
        seq: u32,
    ) void,
};

/// The connection between a zui app and the TypeScript component world.
///
/// Create one with `init`, hand it to `zui.launch` as the root component's
/// props (the root renders `host.element(ctx)`), and call `load` with
/// component source - plain JS, or TSX bundled to JS by the zsx toolchain.
pub const Host = struct {
    alloc: std.mem.Allocator,
    config: Config,

    // --- engine thread ------------------------------------------------
    thread: std.Thread = undefined,
    vm: ?vm_mod.Vm = null,

    // --- the Io the 0.17 sync primitives need (futexes, waits) ---------
    io_thread: std.Io.Threaded = undefined,
    io: std.Io = undefined,

    // --- inbox: UI -> engine ------------------------------------------
    inbox_mutex: std.Io.Mutex = .init,
    inbox_cond: std.Io.Condition = .init,
    inbox: std.ArrayList(Message) = .empty,
    quit: bool = false,

    // --- snapshot: engine -> UI ---------------------------------------
    snapshot_mutex: std.Io.Mutex = .init,
    snapshot: []u8 = &.{},
    revision: u64 = 0,
    status: Status = .starting,
    /// The TSX theme mode, pushed by `__zsx_theme`. Guarded by
    /// `snapshot_mutex` and read by `element()` before it builds the tree,
    /// where it mirrors onto zui's own palette (`zui.widgets.theme.active`)
    /// so native widgets follow the light/dark switch.
    theme_dark: bool = false,

    // --- handler boxes -------------------------------------------------
    // zui copies `Handler` structs into its retained nodes, so the data
    // pointer must outlive the per-frame arena. Boxes live in two
    // alternating host arenas: the active arena is reset only on the
    // *following* rebuild in `element()`, so the boxes the retained tree
    // still references stay alive for a full frame after they were handed
    // out (zui dispatches events at the start of a frame, before the tree
    // is rebuilt, so they are always valid when invoked).
    handler_arenas: [2]std.heap.ArenaAllocator = undefined,
    handler_slot: u1 = 0,

    // --- the built tree cache -------------------------------------------
    // The committed snapshot only changes on a commit, but `element()` is
    // called every frame: the parsed tree and the elements built from it are
    // reused wholesale until `revision` moves. Everything - the JSON parse,
    // the node build, the strings - lives in `tree_arena`, which is reset
    // only on the rebuild itself (the previous tree is reconciled from the
    // new one in the same frame, and handlers are dispatched before the
    // rebuild, so nothing reads the old allocation afterwards).
    tree_arena: std.heap.ArenaAllocator = undefined,
    built_revision: ?u64 = null,
    built: zui.Element = .{ .none = {} },

    // --- native Input editors, keyed by the node's `key` prop -----------
    inputs: input_mod.Registry = .{},

    /// Start the engine thread and evaluate the TypeScript runtime.
    /// `allocator` must outlive the host.
    pub fn init(allocator: std.mem.Allocator, config: Config) !*Host {
        const host = try allocator.create(Host);
        errdefer allocator.destroy(host);
        host.* = .{
            .alloc = allocator,
            .config = config,
        };
        host.handler_arenas = .{
            std.heap.ArenaAllocator.init(allocator),
            std.heap.ArenaAllocator.init(allocator),
        };
        host.tree_arena = std.heap.ArenaAllocator.init(allocator);
        host.io_thread = std.Io.Threaded.init(allocator, .{
            .argv0 = .empty,
            .environ = .empty,
        });
        host.io = host.io_thread.io();

        host.thread = try std.Thread.spawn(.{ .allocator = allocator }, engineMain, .{host});
        // Wait for the runtime to come up (or fail) before returning, so
        // the first frame never sees a host that has not started yet.
        host.inbox_mutex.lockUncancelable(host.io);
        while (host.statusLocked() == .starting) {
            host.inbox_cond.waitUncancelable(host.io, &host.inbox_mutex);
        }
        host.inbox_mutex.unlock(host.io);
        return host;
    }

    /// Stop the engine thread and free everything the host owns.
    pub fn deinit(self: *Host) void {
        {
            self.inbox_mutex.lockUncancelable(self.io);
            self.quit = true;
            self.inbox_cond.broadcast(self.io);
            self.inbox_mutex.unlock(self.io);
        }
        self.thread.join();
        // Drain anything the engine never consumed.
        for (self.inbox.items) |msg| switch (msg) {
            .load => |src| self.alloc.free(src),
            .input_text => |m| self.alloc.free(m.text),
            .reply => |reply| self.alloc.free(reply.json),
            else => {},
        };
        self.inbox.deinit(self.alloc);
        self.snapshot_mutex.lockUncancelable(self.io);
        if (self.snapshot.len > 0) self.alloc.free(self.snapshot);
        switch (self.status) {
            .failed => |msg| self.alloc.free(@constCast(msg)),
            else => {},
        }
        self.snapshot_mutex.unlock(self.io);
        self.inputs.deinit(self.alloc);
        self.tree_arena.deinit();
        for (&self.handler_arenas) |*a| a.deinit();
        self.io_thread.deinit();
        self.alloc.destroy(self);
    }

    /// Evaluate component source on the engine thread. The source is
    /// copied; the caller may free its slice immediately.
    pub fn load(self: *Host, source: []const u8) !void {
        const copy = try self.alloc.dupe(u8, source);
        self.post(.{ .load = copy });
    }

    /// Reload component source from a file (the hot-update step; TSX
    /// sources are recompiled by the toolchain before this is called).
    pub fn loadFile(self: *Host, path: []const u8) !void {
        var dir = std.fs.cwd();
        const file = try dir.openFile(path, .{});
        defer file.close();
        const source = try file.readToEndAlloc(self.alloc, self.config.max_source_bytes);
        defer self.alloc.free(source);
        try self.load(source);
    }

    /// Enqueue an event for the engine thread (called from zui handlers).
    pub fn postEvent(self: *Host, handler_id: u32) void {
        self.post(.{ .event = .{ .id = handler_id } });
    }

    /// Enqueue a *pointer* event: the handler closure receives the window
    /// position as well (context menus open where the click landed, etc.).
    pub fn postPointerEvent(self: *Host, handler_id: u32, x: f32, y: f32) void {
        self.post(.{ .event = .{ .id = handler_id, .x = x, .y = y } });
    }

    /// Enqueue the new text of an `Input` node: the bridge's native editor
    /// posts it so the runtime's `onInput` prop sees the edit. `text` is
    /// copied; the caller keeps its slice.
    pub fn postInputText(self: *Host, id: u32, text: []const u8) void {
        const copy = self.alloc.dupe(u8, text) catch return;
        self.post(.{ .input_text = .{ .id = id, .text = copy } });
    }

    /// Answer a `zsx.call` the engine handed to the call handler. Safe to
    /// call from *any* thread (the app's worker threads included): the reply
    /// rides the inbox, which wakes the engine to resolve the promise.
    /// `json` is copied; the caller keeps its slice.
    pub fn postReply(self: *Host, seq: u32, ok: bool, json: []const u8) void {
        const copy = self.alloc.dupe(u8, json) catch return;
        self.post(.{ .reply = .{ .seq = seq, .ok = ok, .json = copy } });
    }

    /// Render the current component tree. Called by the app's root
    /// component every frame; returns a placeholder while the engine is
    /// starting, when no component has been mounted, or when a script
    /// failed. The parsed tree is cached: the snapshot only changes on a
    /// commit, so frames between commits reuse the element tree instead of
    /// re-parsing and re-building it.
    pub fn element(self: *Host, ctx: *zui.Context) zui.Element {
        // The snapshot lock is held through the whole build: `commitSnapshot`
        // frees the previous buffer when the engine commits, so the content
        // copy below must not race it (a header-only read followed by a
        // memcpy after unlock copied freed bytes - a rare crash under commit
        // pressure). The engine's commit only contends here for the length
        // of the parse + build, which is application-scale cheap.
        self.snapshot_mutex.lockUncancelable(self.io);
        defer self.snapshot_mutex.unlock(self.io);

        // Native widgets draw from zui's own palette (the chart's panel and
        // grid, the native context menu). Mirror the TSX theme mode onto it
        // here, on the UI thread and before the tree is built/reconciled, so
        // a theme toggle re-skins them in the same frame as the TSX tree.
        zui.widgets.theme.active = if (self.theme_dark)
            zui.widgets.theme.dark
        else
            zui.widgets.theme.light;

        const status = self.status;
        const snapshot = self.snapshot;
        const revision = self.revision;

        switch (status) {
            .starting => return bridge.placeholder(ctx, "zsx: engine starting…"),
            .failed => |msg| return bridge.errorBox(ctx, msg),
            .ready => {},
        }
        if (snapshot.len == 0) {
            return bridge.placeholder(ctx, "zsx: no component mounted (call host.load)");
        }
        if (revision == self.built_revision) return self.built;

        // Rebuild. Rotate the handler arenas: the previously active one
        // keeps the boxes the retained tree still references alive (see the
        // field comment). The parse and the build both run against the
        // host's tree arena, so the cached tree outlives the frame.
        self.handler_slot +%= 1;
        _ = self.handler_arenas[self.handler_slot].reset(.free_all);
        _ = self.tree_arena.reset(.free_all);
        const tree_alloc = self.tree_arena.allocator();
        const owned = tree_alloc.dupe(u8, snapshot) catch {
            self.built_revision = null;
            return bridge.placeholder(ctx, "zsx: out of memory");
        };
        var tree_ctx = zui.Context{
            .arena = tree_alloc,
            .node = ctx.node,
        };
        const built = bridge.buildElement(self, &tree_ctx, owned) catch |err| {
            log.err("failed to build the committed tree: {t}", .{err});
            self.built_revision = null;
            return bridge.placeholder(ctx, "zsx: broken component tree");
        };
        self.built = built;
        self.built_revision = revision;
        return built;
    }

    /// Acquire a stable `Handler` for an id the JS runtime assigned. The
    /// handler's data points into the active handler arena.
    pub fn handler(self: *Host, handler_id: u32) element_mod.Handler {
        const box = self.handler_arenas[self.handler_slot].allocator().create(HandlerBox) catch
            @panic("zsx: out of memory");
        box.* = .{ .host = self, .id = handler_id };
        return .{ .func = pressThunk, .data = box };
    }

    /// The same, wrapped as a mouse listener: the click handlers the bridge
    /// wires onto elements ignore the event object - the JS side just gets
    /// its dispatched event.
    pub fn mouseHandler(self: *Host, handler_id: u32) element_mod.MouseListener {
        const box = self.handler_arenas[self.handler_slot].allocator().create(HandlerBox) catch
            @panic("zsx: out of memory");
        box.* = .{ .host = self, .id = handler_id };
        return .{ .func = mouseThunk, .data = box };
    }

    /// The registered native component for a tag name, if any (see
    /// `Config.components`).
    pub fn component(self: *Host, name: []const u8) ?*const ComponentBinding {
        for (self.config.components) |*binding| {
            if (std.mem.eql(u8, binding.name, name)) return binding;
        }
        return null;
    }

    const HandlerBox = struct {
        host: *Host,
        id: u32,
    };

    fn pressThunk(data: *anyopaque) void {
        const box: *HandlerBox = @ptrCast(@alignCast(data));
        box.host.postEvent(box.id);
    }

    fn mouseThunk(data: *anyopaque, ev: *zui.events.MouseEvent) void {
        const box: *HandlerBox = @ptrCast(@alignCast(data));
        box.host.postPointerEvent(box.id, ev.x, ev.y);
    }

    // --- internals ------------------------------------------------------

    fn post(self: *Host, msg: Message) void {
        self.inbox_mutex.lockUncancelable(self.io);
        self.inbox.append(self.alloc, msg) catch {
            // The message is lost; the payload would otherwise leak.
            switch (msg) {
                .load => |src| self.alloc.free(src),
                .input_text => |m| self.alloc.free(m.text),
                .reply => |reply| self.alloc.free(reply.json),
                else => {},
            }
            self.inbox_mutex.unlock(self.io);
            return;
        };
        self.inbox_cond.broadcast(self.io);
        self.inbox_mutex.unlock(self.io);
    }

    /// The engine thread's entry point.
    fn engineMain(host: *Host) void {
        var vm = vm_mod.Vm.init() catch {
            host.fail("zsx: could not start the QuickJS engine");
            host.signalStartup();
            return;
        };
        host.vm = vm;
        vm.setOpaque(host);
        vm.registerGlobal("__zsx_commit", nativeCommit, 1);
        vm.registerGlobal("__zsx_log", nativeLog, 1);
        vm.registerGlobal("__zsx_host_request", nativeHostRequest, 3);
        vm.registerGlobal("__zsx_theme", nativeTheme, 1);

        vm.eval(runtime_js, "zsx:runtime") catch {
            host.fail("zsx: the TypeScript runtime failed to load");
            // The loop below still drains the inbox so `load` attempts
            // surface their own errors instead of hanging.
        };
        if (host.statusLocked() != .failed) host.setStatus(.ready);
        host.signalStartup();

        while (true) {
            const msg = host.waitMessage();
            switch (msg) {
                .quit => break,
                .event => |e| {
                    _ = vm.dispatchPointerEvent("__zsx_dispatch", e.id, e.x, e.y) catch {};
                },
                .input_text => |m| {
                    defer host.alloc.free(m.text);
                    const text = q.JS_NewStringLen(vm.ctx, m.text.ptr, m.text.len);
                    defer _ = q.JS_FreeValue(vm.ctx, text);
                    var argv: [2]q.JSValue = .{
                        q.JS_NewInt32(vm.ctx, @intCast(m.id)),
                        text,
                    };
                    _ = vm.callGlobal("__zsx_input", argv[0..]) catch {};
                },
                .reply => |reply| {
                    defer host.alloc.free(reply.json);
                    const json = q.JS_NewStringLen(vm.ctx, reply.json.ptr, reply.json.len);
                    defer _ = q.JS_FreeValue(vm.ctx, json);
                    var argv: [3]q.JSValue = .{
                        q.JS_NewInt32(vm.ctx, @intCast(reply.seq)),
                        q.JS_NewInt32(vm.ctx, if (reply.ok) 1 else 0),
                        json,
                    };
                    _ = vm.callGlobal("__zsx_resolve", argv[0..]) catch {};
                },
                .load => |src| {
                    defer host.alloc.free(src);
                    vm.eval(src, "zsx:component") catch {
                        host.fail("zsx: the component script failed (see the log)");
                    };
                },
            }
            // Promise reactions (the `then` of every `zsx.call`) only run
            // as pending jobs; pump them after every message or the
            // component's continuations never happen.
            vm.runJobs();
        }
        host.vm = null;
        vm.deinit();
    }

    /// Block until the next inbox message arrives.
    fn waitMessage(self: *Host) Message {
        self.inbox_mutex.lockUncancelable(self.io);
        defer self.inbox_mutex.unlock(self.io);
        while (self.inbox.items.len == 0 and !self.quit) {
            self.inbox_cond.waitUncancelable(self.io, &self.inbox_mutex);
        }
        if (self.quit and self.inbox.items.len == 0) return .quit;
        return self.inbox.orderedRemove(0);
    }

    fn setStatus(self: *Host, status: Status) void {
        self.snapshot_mutex.lockUncancelable(self.io);
        self.status = status;
        self.snapshot_mutex.unlock(self.io);
    }

    fn statusLocked(self: *Host) Status {
        self.snapshot_mutex.lockUncancelable(self.io);
        defer self.snapshot_mutex.unlock(self.io);
        return self.status;
    }

    fn fail(self: *Host, msg: []const u8) void {
        const copy = self.alloc.dupe(u8, msg) catch return;
        self.snapshot_mutex.lockUncancelable(self.io);
        switch (self.status) {
            .failed => |old| self.alloc.free(@constCast(old)),
            else => {},
        }
        self.status = .{ .failed = copy };
        self.snapshot_mutex.unlock(self.io);
    }

    /// Wake the UI thread if it is parked in `init` waiting for startup.
    /// Reuses the inbox condition so no second one is needed.
    fn signalStartup(self: *Host) void {
        self.inbox_mutex.lockUncancelable(self.io);
        self.inbox_mutex.unlock(self.io);
        self.inbox_cond.broadcast(self.io);
    }

    /// Replace the snapshot the UI renders from (the `__zsx_commit` path).
    fn commitSnapshot(self: *Host, json: []const u8) !void {
        if (json.len > self.config.max_snapshot_bytes) return error.SnapshotTooLarge;
        const copy = try self.alloc.dupe(u8, json);
        self.snapshot_mutex.lockUncancelable(self.io);
        defer self.snapshot_mutex.unlock(self.io);
        if (self.snapshot.len > 0) self.alloc.free(self.snapshot);
        self.snapshot = copy;
        self.revision += 1;
    }
};

/// `__zsx_commit(json: string)` — the JS runtime's mount hook: replaces the
/// snapshot the UI renders from.
fn nativeCommit(
    ctx: ?*q.JSContext,
    this: q.JSValue,
    argc: c_int,
    argv: [*c]q.JSValue,
) callconv(.c) q.JSValue {
    _ = this;
    _ = argc;
    const c = ctx orelse return vm_mod.undef();
    const host: *Host = @ptrCast(@alignCast(q.JS_GetContextOpaque(c)));
    var len: usize = 0;
    const ptr = q.JS_ToCStringLen(c, &len, argv[0]);
    if (ptr == null) {
        host.fail("zsx: __zsx_commit expected a JSON string");
        return vm_mod.undef();
    }
    defer q.JS_FreeCString(c, ptr);
    const json = @as([*c]const u8, @ptrCast(ptr))[0..len];
    host.commitSnapshot(json) catch return vm_mod.undef();
    return q.JS_NewInt32(c, 0);
}

/// `__zsx_theme(mode: "light" | "dark")` — the TSX palette mode. Native
/// widgets (the chart, the native context menu) draw from zui's own
/// palette; `Host.element` mirrors this flag onto it before building the
/// tree, so switching the TSX theme re-skins them in the same frame.
fn nativeTheme(
    ctx: ?*q.JSContext,
    this: q.JSValue,
    argc: c_int,
    argv: [*c]q.JSValue,
) callconv(.c) q.JSValue {
    _ = this;
    const c = ctx orelse return vm_mod.undef();
    if (argc < 1) return q.JS_NewInt32(c, 0);
    const host: *Host = @ptrCast(@alignCast(q.JS_GetContextOpaque(c)));
    var len: usize = 0;
    const ptr = q.JS_ToCStringLen(c, &len, argv[0]);
    if (ptr == null) return vm_mod.undef();
    defer q.JS_FreeCString(c, ptr);
    const mode = @as([*c]const u8, @ptrCast(ptr))[0..len];
    host.snapshot_mutex.lockUncancelable(host.io);
    host.theme_dark = std.mem.eql(u8, mode, "dark");
    host.snapshot_mutex.unlock(host.io);
    return q.JS_NewInt32(c, 0);
}

/// `__zsx_log(message: string)` — console passthrough for component code.
fn nativeLog(
    ctx: ?*q.JSContext,
    this: q.JSValue,
    argc: c_int,
    argv: [*c]q.JSValue,
) callconv(.c) q.JSValue {
    _ = this;
    _ = argc;
    const c = ctx orelse return vm_mod.undef();
    var len: usize = 0;
    const ptr = q.JS_ToCStringLen(c, &len, argv[0]);
    if (ptr == null) return vm_mod.undef();
    defer q.JS_FreeCString(c, ptr);
    log.info("{s}", .{@as([*c]const u8, @ptrCast(ptr))[0..len]});
    return vm_mod.undef();
}

/// `__zsx_host_request(op: string, payload: string, seq: number)` — the
/// component side of the host API: routes to the app's `CallHandler`, which
/// answers later (from any thread) through `Host.postReply`. Runs on the
/// engine thread, so a handler that blocks also blocks JS.
fn nativeHostRequest(
    ctx: ?*q.JSContext,
    this: q.JSValue,
    argc: c_int,
    argv: [*c]q.JSValue,
) callconv(.c) q.JSValue {
    _ = this;
    _ = argc;
    const c = ctx orelse return vm_mod.undef();
    const host: *Host = @ptrCast(@alignCast(q.JS_GetContextOpaque(c)));

    var op_len: usize = 0;
    const op_ptr = q.JS_ToCStringLen(c, &op_len, argv[0]);
    if (op_ptr == null) return q.JS_NewInt32(c, -1);
    defer q.JS_FreeCString(c, op_ptr);
    const op = @as([*c]const u8, @ptrCast(op_ptr))[0..op_len];

    var payload_len: usize = 0;
    const payload_ptr = q.JS_ToCStringLen(c, &payload_len, argv[1]);
    if (payload_ptr == null) return q.JS_NewInt32(c, -1);
    defer q.JS_FreeCString(c, payload_ptr);
    const payload = @as([*c]const u8, @ptrCast(payload_ptr))[0..payload_len];

    var seq: i32 = 0;
    _ = q.JS_ToInt32(c, &seq, argv[2]);

    const handler = host.config.call_handler orelse {
        // No handler configured: reject immediately so callers do not hang.
        host.postReply(@intCast(seq), false, "zsx: no host call handler configured");
        return q.JS_NewInt32(c, 0);
    };

    // The slices are only valid until this native returns, so the handler
    // must copy what it keeps.
    handler.handle(handler.context, host, op, payload, @intCast(seq));
    return q.JS_NewInt32(c, 0);
}
