//! The application runtime: owns the window, the Skia context and the retained
//! element tree, and drives the per-frame pipeline:
//!
//!   poll events -> build virtual DOM -> reconcile -> layout -> paint -> flush
//!
//! This is Freya's event loop layer (winit + dioxus + the renderer) collapsed
//! into one small loop.

const std = @import("std");
const builtin = @import("builtin");
const element = @import("element.zig");
const context_mod = @import("context.zig");
const node = @import("node.zig");
const reconcile = @import("reconcile.zig");
const dispatch = @import("dispatch.zig");
const layout = @import("layout/layout.zig");
const paint = @import("paint.zig");
const window_mod = @import("window.zig");
const skia = @import("skia.zig");
const events = @import("events.zig");
const widgets = @import("widgets/widgets.zig");

const glfw = @import("glfw");
const ime = if (builtin.os.tag == .windows) @import("ime.zig") else @import("ime_wayland.zig");
const win32 = @import("win32.zig");
const tsf = if (builtin.os.tag == .windows) @import("tsf.zig") else @import("tsf_stub.zig");
const wayland = @import("wayland.zig");

/// Configuration for `App.init`.
// A font file to bundle with an app: loaded at startup and registered
// under `name`, so any style with `font_family = name` uses it (see also
// `App.loadFont` for loading at runtime).
pub const FontSpec = struct {
    name: []const u8,
    path: [:0]const u8,
};

pub const AppConfig = struct {
    title: []const u8 = "zui app",
    width: u32 = 800,
    height: u32 = 600,
    /// Center the window on the primary monitor's work area at launch
    /// instead of the OS top-left cascade (see `Window.Config.center`).
    center: bool = true,
    background: u32 = 0xFF1E1E2E,
    /// Close the window when Escape is pressed.
    exit_on_escape: bool = true,
    /// Become a TSF application: the candidate window then anchors on the
    /// app's own text store, Chrome-style. The headless checks turn this
    /// off - their synthetic IME flows run through IMM32.
    enable_tsf: bool = true,
    /// Keep the native window chrome (title bar + system menu with its
    /// minimize / maximize / close buttons). False makes the window
    /// frameless and `App` renders a custom title bar instead - drag it,
    /// double-click to maximize, use its window buttons (see
    /// `Window.Config.system_menu`).
    system_menu: bool = true,
    /// Render the built-in custom title bar for frameless windows (still
    /// drawn full width at the top). Set it false to keep the chrome inside
    /// your component tree instead - e.g. a title bar to the right of a
    /// full-height sidebar, as WeChat does. Components reach the window
    /// through `ctx.window` then.
    title_bar: bool = true,
    /// Height of the custom title bar when `system_menu` is false.
    title_bar_height: f32 = 32,
    /// Background of the custom title bar; usually the color of the content
    /// it floats over, so the bar blends in.
    title_bar_color: u32 = 0xFFF3F3F3,
    /// The title label's color and the window-button glyphs' color. A dark
    /// app tints its title bar dark and lightens both (the defaults are the
    /// light-theme grays).
    title_bar_text_color: u32 = 0xFF5A5A5A,
    title_bar_icon_color: u32 = 0xFF5A5A5A,
    /// UTF-8 path to an .ico file (embed a 16 and a 32 px size in it) to use
    /// as the app icon: the window's title-bar icon, Alt+Tab and the taskbar
    /// (Windows' equivalent of a dock icon) all take it. Windows only.
    icon: ?[]const u8 = null,
    // Font files (TTF / OTF / ...) to load at startup: styles reference them
    // by family name, no system install needed.
    fonts: []const FontSpec = &.{},
    /// If > 0, exit after this many frames (used by automated render checks).
    exit_after_frames: u32 = 0,
    /// Called with a copy of the framebuffer (RGBA, top-to-bottom) on the
    /// final frame, when exit_after_frames is set.
    on_final_frame: ?*const fn ([]const u8, i32, i32) void = null,
};

/// The props type of the root component (`void` when it declares none).
fn RootProps(comptime Root: type) type {
    return if (@hasDecl(Root, "Props")) Root.Props else void;
}

/// The render entry point generated for the root component.
fn rootRender(comptime Root: type) *const fn (*anyopaque, *anyopaque) element.Element {
    const Props = RootProps(Root);
    return struct {
        fn run(ctx: *anyopaque, p: *anyopaque) element.Element {
            const typed: *context_mod.Context = @as(*context_mod.Context, @ptrCast(@alignCast(ctx)));
            return Root.render(typed, @as(*Props, @ptrCast(@alignCast(p))).*);
        }
    }.run;
}

pub const App = struct {
    allocator: std.mem.Allocator,
    config: AppConfig,
    window: *window_mod.Window,
    skia_ctx: skia.Context,
    surface: skia.Surface,
    font_collection: skia.FontCollection,
    fill_paint: skia.Paint,
    stroke_paint: skia.Paint,
    root_node: *node.Node,
    /// Size the Skia surface was created for, in framebuffer pixels.
    surface_w: i32 = 0,
    surface_h: i32 = 0,
    root_props: *anyopaque,
    root_render: *const fn (*anyopaque, *anyopaque) element.Element,
    cursor_x: f32 = 0,
    cursor_y: f32 = 0,
    /// Last cursor position delivered to `onmousemove` (not the raw queue
    /// position): duplicate moves are dropped before dispatch/hit testing.
    last_move_x: f32 = -1,
    last_move_y: f32 = -1,
    /// Wall-clock time of the last polled input event. The run loop keeps a
    /// high refresh cadence while the user is interacting (Chromium/Firefox
    /// style: active frames are display-paced, idle frames back off).
    last_input_ms: u64 = 0,
    hover_node: ?*node.Node = null,
    /// Owner of the keyboard focus (the element that receives char / key
    /// events), set by clicking a focusable element.
    focus_node: ?*node.Node = null,
    /// True between a left press and its release.
    left_down: bool = false,
    /// The implicit pointer-capture target: the deepest node with an
    /// `onmousedown` listener in the press's hit chain. It receives the
    /// whole press / drag / release run even when the cursor leaves its
    /// box (the dispatcher then walks *its* chain, not the hit's).
    press_target: ?*node.Node = null,
    /// The deepest node the current press landed on (the click's down
    /// half): a click dispatches on the common inclusive ancestor of this
    /// and the release hit, Chrome-style.
    press_node: ?*node.Node = null,
    /// The node whose ancestor chain carries `active` (CSS :active),
    /// cleared on release.
    active_node: ?*node.Node = null,
    /// Double-click detection: the last synthesized click's time and spot.
    last_click_ms: u64 = 0,
    last_click_x: f32 = 0,
    last_click_y: f32 = 0,
    /// True when the keydown of the current poll ran `preventDefault`: the
    /// char event that follows it in the same batch is then swallowed (the
    /// DOM's keydown-default-action gate). Cleared by the next keydown
    /// (prevented or not) and by each consumed char.
    suppress_next_char: bool = false,
    /// A scrollbar thumb being dragged: the scroll container it belongs to
    /// and where inside the thumb the press landed, so that point stays
    /// under the cursor for the whole gesture.
    scroll_drag: ?ScrollDrag = null,
    frame_count: u32 = 0,
    /// True when the previous frame's poll ended with an active IME
    /// composition. The key that commits or cancels the composition (Enter,
    /// Space, Escape ...) arrives *after* the IME already cleared it, so
    /// `isComposing` alone would let it through - and an app that inserts a
    /// newline on Enter would break the line right behind the committed text.
    was_composing: bool = false,

    /// State of a scrollbar thumb drag.
    pub const ScrollDrag = struct {
        node: *node.Node,
        grab_y: f32,
    };

    /// Windows' double-click settings, approximated (the OS values are
    /// configurable and not worth a SPI lookup for this).
    const dblclick_ms: u64 = 500;
    const dblclick_px: f32 = 4;

    /// Create an application whose root component is `Root`.
    ///
    /// `Root` is a struct with:
    ///   * an optional `pub const Props = ...` (defaults to `void`)
    ///   * `pub fn render(ctx: *Context, props: Props) Element`
    pub fn init(
        allocator: std.mem.Allocator,
        comptime Root: type,
        args: RootProps(Root),
        config: AppConfig,
    ) !App {
        const Props = RootProps(Root);
        // Zig's entry point does not run the MSVC CRT startup, so replay the
        // parts Skia depends on (onexit table + static initializers) first.
        skia.initCrt();

        const win = try window_mod.Window.init(allocator, .{
            .title = config.title,
            .width = config.width,
            .height = config.height,
            .center = config.center,
            .system_menu = config.system_menu,
            .icon = config.icon,
        });
        errdefer win.deinit(allocator);
        if (builtin.os.tag == .windows) {
            // The editors render the IME preedit inline; they read the input
            // context through this module-global window handle.
            ime.setWindow(win.nativeHandle());
            // Become a TSF application (the Chrome-style IME integration).
            if (config.enable_tsf) tsf.activate(win.nativeHandle());
        } else {
            // Wayland text-input-v3 + clipboard bind to GLFW's existing
            // wl_display/wl_seat.
            wayland.init();
        }

        var skia_ctx = try skia.Context.createGl();
        errdefer skia_ctx.destroy();

        const fb_w: i32 = @intCast(win.framebuffer_width);
        const fb_h: i32 = @intCast(win.framebuffer_height);
        var surface = try skia.Surface.wrapGl(skia_ctx, fb_w, fb_h, 0, 0, 0);
        errdefer surface.destroy();

        const surface_w: i32 = fb_w;
        const surface_h: i32 = fb_h;

        var fc = try skia.FontCollection.create();
        // Bundled fonts load before the first frame, so every paragraph
        // builder the frames hand the collection to already sees them.
        for (config.fonts) |f| _ = try fc.loadFont(allocator, f.name, f.path);
        errdefer fc.destroy(allocator);

        var fill_paint = try skia.Paint.create();
        errdefer fill_paint.destroy();
        fill_paint.setAntiAlias(true);

        var stroke_paint = try skia.Paint.create();
        errdefer stroke_paint.destroy();
        stroke_paint.setAntiAlias(true);

        const root_node = try allocator.create(node.Node);
        root_node.* = .{ .allocator = allocator, .kind = .rect };
        errdefer root_node.destroy();

        const props_box = try allocator.create(Props);
        props_box.* = args;

        return .{
            .allocator = allocator,
            .config = config,
            .window = win,
            .skia_ctx = skia_ctx,
            .surface = surface,
            .surface_w = surface_w,
            .surface_h = surface_h,
            .font_collection = fc,
            .fill_paint = fill_paint,
            .stroke_paint = stroke_paint,
            .root_node = root_node,
            .root_props = props_box,
            .root_render = rootRender(Root),
        };
    }

    pub fn deinit(self: *App) void {
        if (builtin.os.tag == .windows) tsf.deactivate() else wayland.deinit();
        const alloc = self.allocator;
        self.root_node.destroy();
        self.stroke_paint.destroy();
        self.fill_paint.destroy();
        self.font_collection.destroy(self.allocator);
        self.surface.destroy();
        self.skia_ctx.destroy();
        self.window.deinit(alloc);
    }

    /// Run until the window is closed.
    pub fn run(self: *App) !void {
        // Repaint immediately when GLFW asks (Win32 repaints during its modal
        // move/size loop, where pollEvents does not return until the drag ends).
        self.window.setRefreshCallback(@ptrCast(self), refreshThunk);
        // The loop is throttled, not free-spinning: v-sync makes the swap
        // block at vblank, and a frame that still finishes early parks on
        // `waitEventsTimeout` until input arrives or the idle budget elapses.
        // The budget must stay small enough for the time-driven widgets
        // (caret blink, toasts, spinners) to stay smooth, while turning a
        // stationary window's full-core spin into short blips.
        while (!self.window.shouldClose()) {
            const frame_start = skia.millis();
            try self.frame();
            const elapsed = skia.millis() - frame_start;
            const now = skia.millis();
            // Interaction gets a display-paced budget (8 ms leaves room for
            // a 144 Hz vblank); once the pointer/keyboard has been quiet for
            // a moment, back off to ~30 Hz so a stationary workbench does
            // not burn a full core painting identical frames.
            const recently_active = self.last_input_ms != 0 and now -| self.last_input_ms < 250;
            const budget_ms: u64 = if (recently_active) 8 else 33;
            if (elapsed < budget_ms) {
                const remaining_ms = budget_ms - elapsed;
                self.window.waitEventsTimeout(@as(f64, @floatFromInt(remaining_ms)) / 1000.0);
            }
        }
    }

    fn refreshThunk(user: *anyopaque) void {
        const self: *App = @ptrCast(@alignCast(user));
        self.present() catch {};
    }

    /// Load a font file (TTF / OTF / ...) and register it under a family
    /// name: any style that uses `font_family = name` (zui styles, or
    /// `fontFamily` in TSX) then renders with the bundled font instead of
    /// a system one. Call during setup, before the first frame: paragraph
    /// builders get their own copy of the collection each frame.
    ///
    /// Returns the family name the font file itself declares (free with
    /// the app's allocator when you keep it).
    pub fn loadFont(self: *App, name: []const u8, path: [:0]const u8) ![]const u8 {
        return self.font_collection.loadFont(self.allocator, name, path);
    }

    /// Poll input and render a single frame. `run` calls this in a loop;
    /// it is public so applications with custom event loops can drive it.
    pub fn frame(self: *App) !void {
        // ---- events ---------------------------------------------------
        //
        // Raw window events are turned into DOM-style dispatched events and
        // handed to `dispatch.zig`, which walks the retained tree from the
        // previous frame - exactly what is on screen right now - capture
        // first, then bubble. Default actions (scrolling, Escape close,
        // window close, char gating) run after the dispatch, keyed on
        // `default_prevented`.
        //
        // Snapshot the IME composition state from the previous poll: the key
        // that commits or cancels a composition arrives with the composition
        // already cleared, so `isComposing` alone would let it through.
        const was_composing = self.was_composing;
        const polled = self.window.pollEvents();
        // text-input-v3 commit and GLFW's synthesized char for the same key
        // arrive in the same poll batch. When a commit is queued, drop the
        // raw char; synthetic test events (no compositor commit) still flow
        // through the normal path.
        const text_commit_pending = builtin.os.tag == .linux and wayland.pendingCommits() > 0;
        if (polled.len > 0) self.last_input_ms = skia.millis();
        for (polled) |event| {
            switch (event) {
                .resize => {}, // handled in present() by comparing sizes
                .key => |k| {
                    // While an IME is composing, the input method owns the
                    // keyboard: its backspace shortens the preedit, its
                    // arrows walk the candidates, its escape cancels. Letting
                    // those keys reach the app would edit the committed text
                    // instead - and an `exit_on_escape` app would close on
                    // the very Escape that merely cancels the composition.
                    // The *committing* key arrives with the composition
                    // already cleared, so `was_composing` drops it too.
                    if (self.imeComposing() or was_composing) continue;
                    const is_up = k.action == .release;
                    var ev = events.KeyEvent{
                        .key = k.key,
                        .scancode = k.scancode,
                        .mods = k.mods,
                        .repeat = k.action == .repeat,
                    };
                    const focus = self.focusValid();
                    ev.target = @ptrCast(focus);
                    if (is_up) {
                        dispatch.dispatchKey("onkeyup", self.root_node, focus, &ev);
                    } else {
                        // A fresh keydown starts a fresh default action: a
                        // prevented key only swallows the char that follows
                        // it in the same batch, never one from a later
                        // keystroke.
                        self.suppress_next_char = false;
                        dispatch.dispatchKey("onkeydown", self.root_node, focus, &ev);
                        if (ev.default_prevented) {
                            // A prevented keydown swallows the char that
                            // follows it in this batch (the text it would
                            // insert is the event's default action).
                            self.suppress_next_char = true;
                            continue;
                        }
                        // Default actions for keydown, Chrome-style: the
                        // context menu's Escape close, then the window's
                        // Escape close. A handler that wants the key but
                        // not the defaults just runs preventDefault.
                        if (k.key == .escape) {
                            if (widgets.contextMenuOpen()) {
                                widgets.closeContextMenu();
                            } else if (self.config.exit_on_escape) {
                                self.window.requestClose();
                            }
                        }
                    }
                },
                .char => |c| {
                    if (text_commit_pending) continue;
                    if (self.suppress_next_char) {
                        self.suppress_next_char = false;
                        continue;
                    }
                    const focus = self.focusValid();
                    var ev = events.CharEvent{ .codepoint = c.codepoint, .mods = c.mods };
                    ev.target = @ptrCast(focus);
                    dispatch.dispatchChar(self.root_node, focus, &ev);
                },
                .cursor_move => |c| {
                    self.cursor_x = c.x;
                    self.cursor_y = c.y;
                    // Browsers suppress a pointermove that does not change
                    // position. Hover is re-evaluated every frame anyway;
                    // dragging/scroll capture at an identical position has
                    // no delta to deliver.
                    if (c.x == self.last_move_x and c.y == self.last_move_y) continue;
                    self.last_move_x = c.x;
                    self.last_move_y = c.y;
                    self.window.dragMotion(c.x, c.y);
                    if (self.scroll_drag != null) {
                        self.moveScrollDrag(c.y);
                        continue;
                    }
                    var ev = events.MouseEvent{ .x = c.x, .y = c.y, .button = .left };
                    // During a press gesture the capture target owns the
                    // moves (a drag keeps flowing into the node that took
                    // the mousedown, even off its box); without one the
                    // move goes to whatever is under the cursor.
                    const start: ?*node.Node = if (self.left_down and self.pressValid() != null)
                        self.press_target
                    else
                        dispatch.hitTest(self.root_node, c.x, c.y);
                    ev.target = @ptrCast(start);
                    dispatch.dispatchMouse("onmousemove", self.root_node, start, &ev);
                },
                .mouse_button => |mb| {
                    switch (mb.action) {
                        .press => {
                            // A frameless window's edge zone starts the
                            // native modal resize (width/height/diagonal):
                            // the press never reaches the tree.
                            if (!self.config.system_menu and mb.button == .left) {
                                if (self.window.resizeEdgeAt(mb.x, mb.y)) |edge| {
                                    self.window.startResize(edge);
                                    continue;
                                }
                            }
                            if (mb.button == .right) {
                                // The custom context menu: any open menu
                                // closes first (a right-press elsewhere
                                // re-opens at the new spot), then the
                                // `oncontextmenu` event dispatches along
                                // the hit chain - the deepest handler wins
                                // through bubbling.
                                widgets.closeContextMenu();
                                const target = dispatch.hitTest(self.root_node, mb.x, mb.y);
                                var ev = events.MouseEvent{
                                    .x = mb.x,
                                    .y = mb.y,
                                    .button = .right,
                                    .mods = mb.mods,
                                };
                                ev.target = @ptrCast(target);
                                dispatch.dispatchMouse("oncontextmenu", self.root_node, target, &ev);
                                continue;
                            }
                            if (mb.button != .left) continue;
                            // A left press anywhere outside the context
                            // menu dismisses it; a press on a menu row must
                            // survive the press so the release can synthesize
                            // the click that picks the row (the row's own
                            // pick handler closes the menu).
                            if (widgets.contextMenuOpen()) {
                                const target_pre = dispatch.hitTest(self.root_node, mb.x, mb.y);
                                if (target_pre == null or !self.isInContextMenu(target_pre.?)) {
                                    widgets.closeContextMenu();
                                }
                            }
                            self.left_down = true;
                            // A press on a scrollbar thumb begins a thumb
                            // drag instead of a click, so neither the click
                            // handlers nor the mouse capture see it.
                            if (self.beginScrollDrag(mb.x, mb.y)) continue;
                            const target = dispatch.hitTest(self.root_node, mb.x, mb.y);
                            self.press_node = target;
                            // :active applies along the chain while the
                            // button stays down.
                            if (self.active_node) |old_active| {
                                if (dispatch.contains(self.root_node, old_active)) {
                                    markActiveChain(old_active, false);
                                }
                            }
                            self.active_node = target;
                            markActiveChain(target, true);
                            var ev = events.MouseEvent{
                                .x = mb.x,
                                .y = mb.y,
                                .button = .left,
                                .mods = mb.mods,
                            };
                            ev.target = @ptrCast(target);
                            dispatch.dispatchMouse("onmousedown", self.root_node, target, &ev);
                            // Implicit pointer capture: the deepest node in
                            // the hit chain with an onmousedown listener owns
                            // the whole gesture.
                            self.press_target = dispatch.findPointerCapture(self.root_node, target);
                            // Focusing on press is mousedown's default
                            // action; a handler that prevented it keeps the
                            // focus where it is (useful for popovers that
                            // must not steal the field's focus).
                            if (!ev.default_prevented) self.assignFocus(mb.x, mb.y);
                        },
                        .release => {
                            self.left_down = false;
                            self.window.endDrag();
                            self.scroll_drag = null;
                            if (self.active_node) |a| {
                                if (dispatch.contains(self.root_node, a)) {
                                    markActiveChain(a, false);
                                }
                                self.active_node = null;
                            }
                            const release_node = dispatch.hitTest(self.root_node, mb.x, mb.y);
                            const up_start: ?*node.Node = if (self.pressValid()) |p|
                                (if (dispatch.contains(self.root_node, p)) p else release_node)
                            else
                                release_node;
                            var ev = events.MouseEvent{
                                .x = mb.x,
                                .y = mb.y,
                                .button = mb.button,
                                .mods = mb.mods,
                            };
                            ev.target = @ptrCast(up_start);
                            dispatch.dispatchMouse("onmouseup", self.root_node, up_start, &ev);
                            self.press_target = null;

                            // Synthesize click (and a dblclick on a fast
                            // second one) on the common inclusive ancestor
                            // of the press and release hits, like the DOM.
                            const click_node = dispatch.commonAncestor(self.root_node, self.press_node, release_node);
                            self.press_node = null;
                            var click_ev = events.MouseEvent{
                                .x = mb.x,
                                .y = mb.y,
                                .button = mb.button,
                                .mods = mb.mods,
                                .click_count = self.countClicks(mb.x, mb.y),
                            };
                            click_ev.target = @ptrCast(click_node);
                            dispatch.dispatchMouse("onclick", self.root_node, click_node, &click_ev);
                            if (click_ev.click_count == 2 and !click_ev.propagation_stopped) {
                                var dbl_ev = events.MouseEvent{
                                    .x = mb.x,
                                    .y = mb.y,
                                    .button = mb.button,
                                    .mods = mb.mods,
                                    .click_count = 2,
                                };
                                dbl_ev.target = @ptrCast(click_node);
                                dispatch.dispatchMouse("ondblclick", self.root_node, click_node, &dbl_ev);
                            }
                        },
                        else => {},
                    }
                },
                .scroll => |sc| {
                    const target = dispatch.hitTest(self.root_node, self.cursor_x, self.cursor_y);
                    var ev = events.WheelEvent{
                        .x = self.cursor_x,
                        .y = self.cursor_y,
                        .dx = sc.x,
                        .dy = sc.y,
                    };
                    ev.target = @ptrCast(target);
                    dispatch.dispatchWheel(self.root_node, target, &ev);
                    // The framework's default action: scroll the nearest
                    // container under the cursor, unless a handler ran
                    // preventDefault (or stopped the event entirely).
                    if (!ev.default_prevented) self.dispatchScrollDefault(sc.y);
                },
                else => {},
            }
        }

        // Widgets read the live cursor while rendering (chart tooltips), so
        // the position the event loop last saw must reach the window before
        // the tree is built, including injected (synthetic) cursor moves.
        self.window.cursor_x = self.cursor_x;
        self.window.cursor_y = self.cursor_y;
        // Remember the composition state for the next poll (see the key
        // dispatch above).
        // Remember the composition state for the next poll (see the key
        // dispatch above), and snapshot the preedit itself: the editors
        // render it inline at the caret while building this frame's tree.
        self.was_composing = self.imeComposing();
        ime.updatePreedit();
        // Apply text-input-v3 commits in arrival order. The C glue buffers
        // them until this point so the UI thread owns tree mutation.
        if (builtin.os.tag == .linux) {
            while (true) {
                const commit = wayland.takeCommit();
                if (commit.len == 0) break;
                self.dispatchCommittedText(commit);
            }
        }
        try self.present();
    }

    /// Render one frame: re-create the surface when the window was resized,
    /// reconcile the fresh element tree and paint it.
    fn present(self: *App) !void {
        // ---- surface ---------------------------------------------------
        const fb_w = self.window.framebuffer_width;
        const fb_h = self.window.framebuffer_height;
        if (fb_w == 0 or fb_h == 0) { // minimized
            std.log.debug("zui: present skipped fb={d}x{d}\n", .{ fb_w, fb_h });
            return;
        }
        if (fb_w != self.surface_w or fb_h != self.surface_h) {
            self.surface.destroy();
            self.surface = try skia.Surface.wrapGl(
                self.skia_ctx,
                @intCast(fb_w),
                @intCast(fb_h),
                0,
                0,
                0,
            );
            self.surface_w = @intCast(fb_w);
            self.surface_h = @intCast(fb_h);
        }

        // ---- build + reconcile ---------------------------------------
        // The root component is wrapped in a viewport-sized rect so that
        // children using `flex_grow` can fill the window.
        const scale = self.window.contentScale();
        const fw: f32 = @as(f32, @floatFromInt(self.window.framebuffer_width)) / scale;
        const fh: f32 = @as(f32, @floatFromInt(self.window.framebuffer_height)) / scale;

        var frame_arena = std.heap.ArenaAllocator.init(self.allocator);
        defer frame_arena.deinit();
        const arena = frame_arena.allocator();

        const root_component: element.Element = .{ .component = .{
            .name = "root",
            .render = self.root_render,
            .props = self.root_props,
        } };
        // A frameless window gets the custom title bar above the root
        // component unless the app opted out to render its own chrome inside
        // the component tree; the wrapper is fixed-size so the root can
        // `flex_grow`.
        const builtin_bar = !self.config.system_menu and self.config.title_bar;
        const root_children: []const element.Element = if (!builtin_bar)
            &.{root_component}
        else blk: {
            const bar = widgets.titleBarElement(arena, .{
                .window = self.window,
                .height = self.config.title_bar_height,
                .background = self.config.title_bar_color,
                .title = self.config.title,
                .title_color = self.config.title_bar_text_color,
                .icon_color = self.config.title_bar_icon_color,
            });
            const children = try arena.alloc(element.Element, 2);
            children[0] = bar;
            children[1] = root_component;
            break :blk children;
        };
        // The custom context menu rides on top of whatever the app drew:
        // appended last, so paint order and hit testing visit it first.
        // A frame-sized wrapper makes the menu's absolute position
        // window-relative.
        var root_children_live = root_children;
        if (widgets.contextMenuOpen()) {
            var menu_ctx = context_mod.Context{ .arena = arena, .node = undefined };
            const kids = try arena.alloc(element.Element, root_children.len + 1);
            @memcpy(kids[0..root_children.len], root_children);
            // The wrapper's children must live in the arena: a stack literal
            // would dangle the moment this block ends, and reconciliation
            // walks the tree afterwards.
            const wrap_kids = try arena.alloc(element.Element, 1);
            wrap_kids[0] = widgets.contextMenuElement(&menu_ctx, fw, fh) orelse .{ .none = {} };
            kids[kids.len - 1] = .{
                .rect = .{
                    // The menu layer floats over the whole window: as a plain
                    // flow child it would be laid out *after* the app's content
                    // (pushed to the bottom edge, out of the hit chain's reach),
                    // so it is pinned as an absolute overlay instead.
                    .style = .{ .position = .absolute, .left = 0, .top = 0, .width = fw, .height = fh },
                    .children = wrap_kids,
                },
            };
            root_children_live = kids;
        }
        if (ime_debug_overlay) root_children_live = try imeDebugLayer(
            self,
            arena,
            root_children_live,
        );
        const root_el: element.Element = .{ .rect = .{
            .style = .{ .width = fw, .height = fh },
            .children = root_children_live,
        } };
        // `self.window` is null in the pure layout tests.
        _ = try reconcile.reconcile(self.allocator, arena, self.root_node, root_el, self.window, 1);

        // ---- layout ---------------------------------------------------
        try layout.layout(self.root_node, .{
            .font_collection = self.font_collection,
            .arena = arena,
        }, fw, fh);

        // ---- focus -----------------------------------------------------
        // A node that appears with `autofocus_force` claims the focus once,
        // even if another control currently has it: an inline grid editor
        // opened by a double-click must accept typing immediately. The
        // claim is remembered, so moving the focus away later is not undone.
        if (findFocusClaim(self.root_node)) |n| {
            n.autofocus_claimed = true;
            self.setFocus(n);
        }
        // Nothing focused yet (or the focused node left the tree): hand the
        // focus to the first element that asked for it (an input that should
        // accept typing right away, a modal scrim that owns the keys while
        // the dialog is open).
        if (self.focusValid() == null) {
            self.setFocus(findAutofocus(self.root_node));
        }

        // ---- hover -----------------------------------------------------
        self.updateHover();

        // ---- IME caret --------------------------------------------------
        // Point the input method's composition and candidate windows at the
        // caret of the focused text element (the app draws its own caret, so
        // without this the IME has no position at all).
        if (builtin.os.tag == .linux) {
            const focused = self.focusValid();
            ime.setTextFocus(focused != null and focused.?.onchar != null, false);
        }
        self.updateImeCaret();

        // ---- paint ----------------------------------------------------
        const canvas = self.surface.canvas();
        canvas.clear(self.config.background);
        // Layout is logical; the framebuffer is physical. On Wayland the
        // content scale can be fractional (125%, 150%, ...), so every draw
        // call has to be scaled onto the actual surface.
        canvas.save();
        if (scale != 1.0) canvas.scale(scale, scale);

        var pctx: paint.PaintContext = .{
            .canvas = canvas,
            .font_collection = self.font_collection,
            .arena = arena,
            .fill = self.fill_paint,
            .stroke = self.stroke_paint,
        };
        try paint.paint(&pctx, self.root_node);
        canvas.restore();

        self.surface.flushAndSubmit();

        if (self.config.exit_after_frames > 0) {
            self.frame_count += 1;
            if (self.frame_count == self.config.exit_after_frames) {
                if (self.config.on_final_frame) |cb| {
                    self.captureFrame(cb);
                }
                self.window.requestClose();
            }
        }

        self.window.swapBuffers();
    }

    /// Read the whole framebuffer back and hand it to cb. Reading from the
    /// GPU-backed surface can be denied for a frame (still-pending GL work),
    /// so the read is retried after a flush.
    fn captureFrame(self: *App, cb: *const fn ([]const u8, i32, i32) void) void {
        const w: i32 = @intCast(self.window.framebuffer_width);
        h: {
            const h: i32 = @intCast(self.window.framebuffer_height);
            if (w == 0 or h == 0) break :h;
            const buf = self.allocator.alloc(u8, @as(usize, @intCast(w * h)) * 4) catch return;
            defer self.allocator.free(buf);
            var tries: u8 = 0;
            while (tries < 5) : (tries += 1) {
                if (self.surface.readPixels(buf, w, h)) {
                    cb(buf, w, h);
                    break;
                }
                self.surface.flushAndSubmit();
            }
        }
    }

    /// Whether `target` is inside the context-menu overlay layer. The
    /// overlay wrapper is the last child of the root (appended by `present`)
    /// and spans the whole window, so a contains-check on it matches every
    /// press - the menu's own layer (the wrapper's only child) is checked
    /// instead. `false` when the menu is closed (no wrapper exists).
    fn isInContextMenu(self: *App, target: *node.Node) bool {
        const kids = self.root_node.children.items;
        if (kids.len == 0) return false;
        const wrapper = kids[kids.len - 1];
        for (wrapper.children.items) |c| {
            if (dispatch.contains(c, target)) return true;
        }
        return false;
    }

    /// mousedown's default action: the focus moves to the nearest focusable
    /// ancestor of the hit - but only when there is one. With no focusable
    /// target the press blurs a regular field: a search box clicked by
    /// mistake should lose the focus (and show its placeholder again) once
    /// the user clicks elsewhere. A *sticky* input is exempt: a chat
    /// composer must keep accepting typing while the user clicks sessions,
    /// messages and window chrome around it. Skipped when the `onmousedown`
    /// dispatch ran `preventDefault` (the DOM's mousedown-default gate).
    /// Also invalidates every text selection made so far: a new press is a
    /// new selection run.
    fn assignFocus(self: *App, x: f32, y: f32) void {
        widgets.click_generation += 1;
        var focus: ?*node.Node = null;
        var current = dispatch.hitTest(self.root_node, x, y);
        while (current) |n| {
            if (n.focusable) {
                focus = n;
                break;
            }
            current = n.parent;
        }
        if (focus != null) {
            self.setFocus(focus);
            return;
        }
        if (self.focusValid()) |cur| if (cur.focus_sticky) return;
        self.setFocus(null);
    }

    /// Chrome's `detail`: 1 for a fresh click, 2 when it lands close enough
    /// in time and space to the previous one to be a double.
    fn countClicks(self: *App, x: f32, y: f32) u32 {
        const now = skia.millis();
        const near = now - self.last_click_ms <= dblclick_ms and
            @abs(x - self.last_click_x) <= dblclick_px and
            @abs(y - self.last_click_y) <= dblclick_px;
        self.last_click_ms = now;
        self.last_click_x = x;
        self.last_click_y = y;
        return if (near) 2 else 1;
    }

    /// Move the focus (and the `Node.focused` markers widgets render with)
    /// to `n`, or nowhere for null. Nodes that reconciliation pruned between
    /// frames are skipped rather than written through a dangling pointer.
    fn setFocus(self: *App, n: ?*node.Node) void {
        if (self.focus_node) |old| {
            if (old != n and dispatch.contains(self.root_node, old)) old.focused = false;
        }
        self.focus_node = n;
        if (n) |new| new.focused = true;
    }

    /// The capture target, but only while it is still part of the tree
    /// (reconciliation may have pruned it mid-gesture).
    fn pressValid(self: *App) ?*node.Node {
        const n = self.press_target orelse return null;
        if (dispatch.contains(self.root_node, n)) return n;
        self.press_target = null;
        return null;
    }

    /// Move the nearest scroll container under the cursor by one wheel notch.
    /// The wheel's default action: move the nearest scroll container under
    /// the cursor by one wheel notch. Runs only when the `onwheel` dispatch
    /// was not prevented.
    fn dispatchScrollDefault(self: *App, y: f32) void {
        var current = dispatch.hitTest(self.root_node, self.cursor_x, self.cursor_y);
        while (current) |n| {
            if (n.scroll) |*st| {
                if (!st.spec.wheel) return; // the page scrolls instead
                // One wheel notch moves the content by about one line-group.
                const step: f32 = 56;
                st.offset = @max(st.offset - y * step, 0);
                return;
            }
            current = n.parent;
        }
    }

    /// A press lands on a scroll container's scrollbar thumb when it sits in
    /// the strip the thumb is painted in (a touch wider than the 5px of ink,
    /// so the thin strip is still grabbable). The thumb geometry mirrors
    /// `paintScrollbar`.
    fn beginScrollDrag(self: *App, x: f32, y: f32) bool {
        var current = dispatch.hitTest(self.root_node, x, y);
        while (current) |n| {
            if (n.scroll) |st| {
                const max = st.maxOffset();
                if (max > 0) {
                    const b = n.bounds();
                    const thumb_h = @max(b.height() * b.height() / st.content_h, 24);
                    const track_h = b.height() - thumb_h;
                    const thumb_top = b.top + track_h * (st.offset / max);
                    if (x >= b.right - 8 and x <= b.right and
                        y >= thumb_top and y <= thumb_top + thumb_h)
                    {
                        self.scroll_drag = .{ .node = n, .grab_y = y - thumb_top };
                        return true;
                    }
                }
                // The press is inside this container but not on its thumb:
                // a nested container may still own the point, keep walking.
            }
            current = n.parent;
        }
        return false;
    }

    /// Move the dragged thumb so the grabbed point follows the cursor: the
    /// thumb's position maps linearly onto the scroll offset.
    fn moveScrollDrag(self: *App, y: f32) void {
        const drag = &(self.scroll_drag orelse return);
        if (!dispatch.contains(self.root_node, drag.node)) {
            self.scroll_drag = null;
            return;
        }
        if (drag.node.scroll) |*st| {
            const max = st.maxOffset();
            if (max <= 0) return;
            const b = drag.node.bounds();
            const thumb_h = @max(b.height() * b.height() / st.content_h, 24);
            const track_h = b.height() - thumb_h;
            if (track_h <= 0) return;
            const desired = y - drag.grab_y - b.top;
            st.offset = std.math.clamp(max * desired / track_h, 0, max);
        } else {
            self.scroll_drag = null;
        }
    }

    /// True while an IME composition is active. Windows polls the IMM/TSF
    /// context; Wayland keeps the state in the text-input glue.
    fn imeComposing(self: *App) bool {
        if (builtin.os.tag == .windows) return ime.isComposing(self.window.nativeHandle());
        return ime.isComposing();
    }

    /// Insert an IME-committed string into the focused editor through the
    /// normal character path (one codepoint at a time, matching the editors'
    /// existing insertion and undo grouping).
    fn dispatchCommittedText(self: *App, text: []const u8) void {
        const focus = self.focusValid();
        var view = std.unicode.Utf8View.init(text) catch return;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            var ev = events.CharEvent{ .codepoint = cp, .mods = .{} };
            ev.target = @ptrCast(focus);
            dispatch.dispatchChar(self.root_node, focus, &ev);
        }
    }

    /// The focus node, but only if it is still part of the tree (reconciliation
    /// may have pruned it between frames).
    fn focusValid(self: *App) ?*node.Node {
        const n = self.focus_node orelse return null;
        if (dispatch.contains(self.root_node, n)) return n;
        self.focus_node = null;
        return null;
    }

    /// Temporary on-screen diagnostic for the IME anchoring (set
    /// `ime_debug_overlay` to false once the candidate list sits right): while
    /// composing, paint what the app computed and where the engine actually
    /// opened its list - blue frame: the glyph band the editor anchored on;
    /// red bar: the pin sent to the IME; green bar: the real candidate list's
    /// top. The gap between red and green is precisely the error left to fix.
    fn imeDebugLayer(self: *App, arena: std.mem.Allocator, children: []const element.Element) ![]const element.Element {
        const band = ime.last_anchor_rect orelse return children;
        const hwnd = self.window.nativeHandle() orelse return children;
        if (!ime.isComposing(hwnd)) return children;

        const scale = self.window.contentScale();
        const bl: f32 = @as(f32, @floatFromInt(band.left)) / scale;
        const bt: f32 = @as(f32, @floatFromInt(band.top)) / scale;
        const bw: f32 = @as(f32, @floatFromInt(band.right - band.left)) / scale;
        const bh: f32 = @as(f32, @floatFromInt(band.bottom - band.top)) / scale;

        const bars = try arena.alloc(element.Element, if (ime.last_measured_rect != null) 3 else 2);
        bars[0] = .{ .rect = .{
            .style = .{
                .position = .absolute,
                .left = bl,
                .top = bt,
                .width = @max(bw, 6),
                .height = @max(bh, 4),
                .border = .all(1),
                .border_color = 0xFF0000CC,
                .flex_shrink = 0,
            },
        } };
        // The pin: the glyph band's bottom (what we told the IME).
        const py = bt + bh;
        bars[1] = .{ .rect = .{
            .style = .{
                .position = .absolute,
                .left = bl,
                .top = py,
                .width = 40,
                .height = 3,
                .background = 0xFFCC0000,
                .flex_shrink = 0,
            },
        } };
        if (ime.last_measured_rect) |mr| {
            bars[2] = .{ .rect = .{
                .style = .{
                    .position = .absolute,
                    .left = @as(f32, @floatFromInt(mr.left)) / scale,
                    .top = @as(f32, @floatFromInt(mr.top)) / scale,
                    .width = 40,
                    .height = 3,
                    .background = 0xFF00AA00,
                    .flex_shrink = 0,
                },
            } };
        }

        const out = try arena.alloc(element.Element, children.len + 1);
        @memcpy(out[0..children.len], children);
        out[children.len] = .{ .rect = .{
            .style = .{ .position = .absolute, .left = 0, .top = 0, .width = @as(f32, @floatFromInt(self.window.width)), .height = @as(f32, @floatFromInt(self.window.height)) },
            .children = bars,
        } };
        return out;
    }

    /// Paint the IME debug overlay (see `imeDebugLayer`)? Set to false once
    /// the candidate list follows the pinyin.
    const ime_debug_overlay = false;

    /// Point the active IME at the caret of the focused text element. An
    /// `ime_anchor` marker (see `element.Rect.ime_anchor`) wins when the
    /// focused subtree carries one - the field plants it at the pinyin's
    /// left edge, character bottoms, so the candidate window opens directly
    /// below the composition string while the caret bar itself rides the
    /// composition cursor. Without a marker the caret bar's bottom-left is
    /// the anchor.
    fn updateImeCaret(self: *App) void {
        if (builtin.os.tag == .linux) {
            const focus = self.focusValid() orelse return;
            const anchor = findImeAnchor(focus) orelse findCaretRect(focus) orelse return;
            // text-input-v3 set_cursor_rectangle is in surface-local
            // (logical) coordinates, unlike the Win32 screen-pixel forms.
            ime.setCursorRect(anchor.layout.x, anchor.layout.y, anchor.layout.w, anchor.layout.h);
            return;
        }
        // TSF mode: the anchor comes from the focused field's render
        // (zui.tsf.setAnchor) - the marker/caret-bar tree scan below goes
        // stale across newline/blink/scroll and must not override it.
        if (tsf.active) return;
        const focus = self.focusValid() orelse return;
        const anchor = findImeAnchor(focus) orelse findCaretRect(focus) orelse return;
        const hwnd = self.window.nativeHandle() orelse return;
        const scale = self.window.contentScale();
        // The anchor's box IS the glyph band of the composition's first
        // character. In TSF mode this is what the text store answers
        // GetTextExt with (the candidate window anchors on it); in the
        // legacy IMM32 mode `setCaret` declares it the exclusion area.
        const band = win32.RECT{
            .left = @intFromFloat(anchor.layout.x * scale),
            .top = @intFromFloat(anchor.layout.y * scale),
            .right = @intFromFloat((anchor.layout.x + anchor.layout.w) * scale),
            .bottom = @intFromFloat((anchor.layout.y + anchor.layout.h) * scale),
        };
        ime.last_anchor_rect = .{ .left = band.left, .top = band.top, .right = band.right, .bottom = band.bottom };
        // The hidden system caret must track the composition band in BOTH
        // modes: WeaselTSF's enhanced positioning reads it via GetCaretPos
        // (a dead caret puts the candidate window at the window corner).
        _ = ime.createCaretAt(hwnd, band.left, band.top, band.right - band.left, band.bottom - band.top);
        if (tsf.active) return;
        ime.setCaret(
            hwnd,
            band.left,
            band.top,
            band.right - band.left,
            band.bottom - band.top,
        );
        // Diagnostics only (no-op without ZUI_IME_TRACE=1): logs the pin
        // and the real IME UI window rects, so the pin math can be tuned
        // against the actual gap.
        ime.traceCandidateUI(hwnd);
        // The closed loop: while composing, measure the real candidate
        // window and lift the pins until the list hugs the glyph band.
        if (ime.isComposing(hwnd)) ime.measureCandidateWindow(hwnd);
    }

    /// Re-evaluate which node is under the cursor, firing enter / leave
    /// handlers and updating the mouse cursor shape.
    ///
    /// Hover works on ancestor chains rather than the single hit node, so a
    /// container learns about the cursor entering any of its descendants:
    /// a tooltip wrapper around a button, for instance. Common ancestors
    /// stay hovered while the cursor moves between siblings, so handlers
    /// (a tooltip's delay timer) don't flicker.
    fn updateHover(self: *App) void {
        // A frameless window's edge zone owns the cursor: the resize shape
        // wins over whatever node is under the cursor there.
        if (!self.config.system_menu) {
            if (self.window.resizeEdgeAt(self.cursor_x, self.cursor_y)) |edge| {
                self.window.setCursor(edge.cursorShape());
                return;
            }
        }
        const hit = dispatch.hitTest(self.root_node, self.cursor_x, self.cursor_y);
        // During a press gesture the captured node owns the pointer and the
        // cursor: a column-border drag stays a resize cursor even when the
        // pointer outruns the moving border into a cell/text underneath.
        const cursor_node: ?*node.Node = if (self.left_down)
            (self.pressValid() orelse hit)
        else
            hit;
        // Reconciliation may have pruned the hovered node since the last
        // frame; its pointer is stale and must not be dereferenced.
        var old_chain: [chain_cap]?*node.Node = undefined;
        for (&old_chain) |*slot| slot.* = null;
        const old: ?*node.Node = if (self.hover_node) |o|
            (if (dispatch.contains(self.root_node, o)) o else null)
        else
            null;
        if (old == null) self.hover_node = null;
        if (hit == self.hover_node) {
            if (cursor_node) |n| self.applyCursor(n);
            return;
        }
        const old_len = chain(old, &old_chain, self.root_node);

        var new_chain: [chain_cap]?*node.Node = undefined;
        for (&new_chain) |*slot| slot.* = null;
        const new_len = chain(hit, &new_chain, self.root_node);

        // Generic :hover state (Style.hover): every ancestor of the hit is
        // hovered. Clearing then setting is cheap and keeps reconcile-new
        // nodes honest.
        markHoverChain(old, false);
        markHoverChain(hit, true);

        // Nodes leaving the chain run leave (deepest first).
        var i: usize = 0;
        while (i < old_len) : (i += 1) {
            const o = old_chain[i].?;
            if (containsChain(&new_chain, new_len, o)) continue;
            if (o.onmouseleave) |h| h.func(h.data);
        }
        // Nodes joining the chain run enter (deepest first).
        i = 0;
        while (i < new_len) : (i += 1) {
            const n = new_chain[i].?;
            if (containsChain(&old_chain, old_len, n)) continue;
            if (n.onmouseenter) |h| h.func(h.data);
        }
        if (cursor_node) |n| self.applyCursor(n);
        self.hover_node = hit;
    }

    /// Set or clear `Node.hovered` along an ancestor chain (CSS :hover
    /// applies to every ancestor of the pointer target).
    fn markHoverChain(n: ?*node.Node, value: bool) void {
        var cur = n;
        while (cur) |nd| : (cur = nd.parent) nd.hovered = value;
    }

    /// Set or clear `Node.active` along the press chain (CSS :active).
    fn markActiveChain(n: ?*node.Node, value: bool) void {
        var cur = n;
        while (cur) |nd| : (cur = nd.parent) nd.active = value;
    }

    fn applyCursor(self: *App, n: *node.Node) void { // Nothing up the chain declares a cursor: fall back to the default
        // arrow. Returning without setting anything would keep the previous
        // shape, leaking an I-beam out of a text field into the title bar -
        // and into the window drag started from it.
        var cursor: element.Cursor = .arrow;
        var current: ?*node.Node = n;
        while (current) |c| {
            if (c.cursor) |cur| {
                cursor = cur;
                break;
            }
            current = c.parent;
        }
        self.window.setCursor(switch (cursor) {
            .arrow => .arrow,
            .hand => .hand,
            .ibeam => .ibeam,
            .vresize => .vresize,
            .hresize => .hresize,
        });
    }
};

/// Maximum depth of a hover chain (root ... hit node) tracked in `updateHover`.
const chain_cap = dispatch.chain_cap;

/// The chain of nodes from `start` up to (and including) `root`, filled
/// deepest first. Returns 0 when `start` is not reachable from `root`
/// (the node left the tree), so stale pointers are detected cheaply.
fn chain(start: ?*node.Node, out: *[chain_cap]?*node.Node, root: *node.Node) usize {
    var len: usize = 0;
    var current = start;
    while (current) |n| : (current = n.parent) {
        if (len >= out.len) return 0; // deeper than the buffer: unusable
        out[len] = n;
        len += 1;
        if (n == root) return len;
    }
    return 0;
}

/// Is `target` a member of `c` (the tail of a chain buffer)?
fn containsChain(c: *[chain_cap]?*node.Node, len: usize, target: *node.Node) bool {
    var i: usize = 0;
    while (i < len) : (i += 1) {
        if (c[i] == target) return true;
    }
    return false;
}

/// The first node in tree order that appeared with `autofocus_force` and
/// has not claimed the focus yet.
fn findFocusClaim(n: *node.Node) ?*node.Node {
    if (n.autofocus_force and !n.autofocus_claimed) return n;
    if (n.child) |c| {
        if (findFocusClaim(c)) |f| return f;
    }
    for (n.children.items) |c| {
        if (findFocusClaim(c)) |f| return f;
    }
    return null;
}

/// The first node in tree order asking for the initial keyboard focus.
fn findAutofocus(n: *node.Node) ?*node.Node {
    if (n.autofocus) return n;
    if (n.child) |c| {
        if (findAutofocus(c)) |f| return f;
    }
    for (n.children.items) |c| {
        if (findAutofocus(c)) |f| return f;
    }
    return null;
}

/// The caret bar under `n`: a narrow filled rect (1-4 px wide) - what a
/// `textInput` renders as its caret and what the studio's editor renders as
/// its own. Digging with `isCaretRect` rather than a marker keeps this
/// working for any caret painted the same way.
fn findCaretRect(n: *node.Node) ?*node.Node {
    if (isCaretRect(n)) return n;
    if (n.child) |c| {
        if (findCaretRect(c)) |f| return f;
    }
    for (n.children.items) |c| {
        if (findCaretRect(c)) |f| return f;
    }
    return null;
}

/// The IME anchor marker under `n` (see `element.Rect.ime_anchor`).
fn findImeAnchor(n: *node.Node) ?*node.Node {
    if (n.ime_anchor) return n;
    if (n.child) |c| {
        if (findImeAnchor(c)) |f| return f;
    }
    for (n.children.items) |c| {
        if (findImeAnchor(c)) |f| return f;
    }
    return null;
}

fn isCaretRect(n: *node.Node) bool {
    if (n.kind != .rect) return false;
    const w = n.style.width orelse return false;
    return w >= 1 and w <= 4 and n.style.background != 0;
}
