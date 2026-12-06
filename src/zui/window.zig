//! A GLFW window with an OpenGL context, plus input event collection.
const std = @import("std");
const builtin = @import("builtin");
const events = @import("events.zig");

const glfw = @import("glfw");

const win32 = @import("win32.zig");
const ime = if (builtin.os.tag == .windows) @import("ime.zig") else @import("ime_wayland.zig");
const tsf = if (builtin.os.tag == .windows) @import("tsf.zig") else @import("tsf_stub.zig");

/// GLFW's native accessor; compiled into the win32 backend sources.
extern fn glfwGetWin32Window(handle: ?*glfw.GLFWwindow) callconv(.c) win32.HWND;

// The Wayland helpers added by the port's small GLFW patch (vendor/glfw).
extern fn glfwWaylandGetSerial() callconv(.c) u32;
extern fn glfwWaylandStartInteractiveMove(handle: ?*glfw.GLFWwindow) callconv(.c) void;
extern fn glfwWaylandStartInteractiveResize(handle: ?*glfw.GLFWwindow, edges: u32) callconv(.c) void;

pub const CursorShape = enum { arrow, hand, ibeam, vresize, hresize, nwresize, nesresize };
/// The window edge the cursor is over, for frameless-window resizing.
pub const ResizeEdge = enum {
    left,
    right,
    top,
    bottom,
    topleft,
    topright,
    bottomleft,
    bottomright,

    /// The cursor shape the edge's resize gesture uses.
    pub fn cursorShape(self: ResizeEdge) CursorShape {
        return switch (self) {
            .left, .right => .hresize,
            .top, .bottom => .vresize,
            .topleft, .bottomright => .nwresize,
            .topright, .bottomleft => .nesresize,
        };
    }
};

/// How many logical pixels from the window's edge count as a resize zone.
pub const resize_band: f32 = 5.0;
pub const Window = struct {
    handle: *glfw.GLFWwindow,
    width: u32,
    height: u32,
    framebuffer_width: u32,
    framebuffer_height: u32,
    scale: f32,
    queue: *events.EventQueue,
    title: []const u8,
    /// Notified by GLFW when the window must repaint outside the frame loop
    /// (Win32 repaints during the modal resizing loop).
    refresh_fn: ?*const fn (*anyopaque) void = null,
    refresh_user: ?*anyopaque = null,
    cursors: [7]?*glfw.GLFWcursor = .{ null, null, null, null, null, null, null },
    /// The shape `setCursor` last applied (what the hover pass requested).
    cursor_shape: CursorShape = .arrow,
    /// Live cursor position in logical pixels, updated by the cursor-move
    /// callback. Widgets read it while rendering (chart tooltips follow the
    /// mouse without capturing a press).
    cursor_x: f32 = 0,
    cursor_y: f32 = 0,
    /// Wayland caption drag arm state (see beginDrag).
    drag_armed: bool = false,
    drag_start_x: f32 = 0,
    drag_start_y: f32 = 0,
    /// The icon loaded from `Config.icon` (owned: destroyed in deinit).
    /// Null when the window was given no icon path.
    icon: ?win32.Icon = null,

    pub const Config = struct {
        title: []const u8 = "zui app",
        width: u32 = 800,
        height: u32 = 600,
        /// Center the window on the primary monitor's work area (the screen
        /// minus the taskbar) at creation instead of the OS default, which
        /// cascades new windows to the top-left corner. Best effort: a
        /// missing monitor or a window larger than the work area keeps
        /// GLFW's default position.
        center: bool = true,
        /// Force a specific window scale (content scale). 0 = detect from monitor.
        scale: f32 = 0,
        /// Keep the native window chrome: the title bar with the system menu
        /// (title-bar icon, Alt+Space popup) and its minimize / maximize /
        /// close buttons. Setting this false makes the window frameless -
        /// no caption, no system menu, no OS buttons, and Alt+F4 is gone
        /// with the menu - so the app must draw its own title bar; `App`
        /// renders one automatically (see `AppConfig.system_menu`).
        /// Windows only; ignored on other platforms.
        system_menu: bool = true,
        /// UTF-8 path to an .ico file (embed a 16 and a 32 px size in it) to
        /// use as the app icon: the title-bar icon, Alt+Tab and the taskbar
        /// (Windows' equivalent of a dock icon) all take it. Loaded with
        /// LoadImageW, so .ico only - PNG / other formats fail with
        /// `error.IconLoadFailed`. Windows only.
        icon: ?[]const u8 = null,
    };

    pub fn init(allocator: std.mem.Allocator, config: Config) !*Window {
        const queue = try allocator.create(events.EventQueue);
        queue.* = events.EventQueue.init(allocator);

        if (builtin.os.tag == .linux) {
            // Wayland only: never let GLFW pick X11/Xwayland, even when
            // DISPLAY is set alongside WAYLAND_DISPLAY.
            glfw.glfwInitHint(glfw.GLFW_PLATFORM, glfw.GLFW_PLATFORM_WAYLAND);
            glfw.glfwInitHint(
                glfw.GLFW_WAYLAND_LIBDECOR,
                if (config.system_menu) glfw.GLFW_WAYLAND_PREFER_LIBDECOR else glfw.GLFW_WAYLAND_DISABLE_LIBDECOR,
            );
        }
        if (glfw.glfwInit() == 0) return error.GlfwInitFailed;
        errdefer glfw.glfwTerminate();

        glfw.glfwWindowHint(glfw.GLFW_CLIENT_API, glfw.GLFW_OPENGL_API);
        glfw.glfwWindowHint(glfw.GLFW_CONTEXT_VERSION_MAJOR, 3);
        glfw.glfwWindowHint(glfw.GLFW_CONTEXT_VERSION_MINOR, 3);
        glfw.glfwWindowHint(glfw.GLFW_SCALE_TO_MONITOR, 1);
        glfw.glfwWindowHint(glfw.GLFW_VISIBLE, 1);
        glfw.glfwWindowHint(glfw.GLFW_DECORATED, if (config.system_menu) 1 else 0);
        if (builtin.os.tag == .linux) {
            glfw.glfwWindowHintString(glfw.GLFW_WAYLAND_APP_ID, "mytable");
        }

        const title_z = try allocator.allocSentinel(u8, config.title.len, 0);
        @memcpy(title_z[0..config.title.len], config.title);

        const handle = glfw.glfwCreateWindow(
            @intCast(config.width),
            @intCast(config.height),
            title_z.ptr,
            null,
            null,
        ) orelse return error.WindowCreationFailed;

        const self = try allocator.create(Window);
        self.* = Window{
            .handle = handle,
            .width = config.width,
            .height = config.height,
            .framebuffer_width = 0,
            .framebuffer_height = 0,
            .scale = if (config.scale > 0) config.scale else 1.0,
            .queue = queue,
            .title = config.title,
        };

        glfw.glfwSetWindowUserPointer(handle, @ptrCast(self));
        glfw.glfwMakeContextCurrent(handle);
        // V-sync: the swap blocks until vblank instead of running as fast as
        // the GPU can, so a window that just sits there does not spin a core.
        glfw.glfwSwapInterval(1);

        if (!config.system_menu) framelessWindow(handle);
        // Windows 11: the DWM rounds frameless windows' corners for us - the
        // app paints square and the compositor clips, the Win11 look without
        // any app-side corner painting. Note glfwGetWin32Window is the
        // native handle; the GLFWwindow pointer is not a HWND, so it cannot
        // be passed to DWM directly.
        if (builtin.os.tag == .windows and !config.system_menu) {
            if (glfwGetWin32Window(handle)) |hwnd| win32.roundCorners(hwnd);
        }
        hookIme(handle);

        if (config.icon != null and builtin.os.tag == .windows) {
            const path = config.icon.?;
            // A missing icon is not fatal: the window just keeps the default
            // (GLFW) icon rather than taking the app down.
            self.icon = win32.Icon.loadFile(allocator, path) catch |err| blk: {
                std.debug.print(
                    "zui: could not load the window icon from {s} ({s}); using the default\n",
                    .{ path, @errorName(err) },
                );
                break :blk null;
            };
            if (self.icon) |icon| self.setIcon(icon);
        }

        // Synchronize window / framebuffer sizes and scale.
        var fb_w: c_int = 0;
        var fb_h: c_int = 0;
        glfw.glfwGetFramebufferSize(handle, &fb_w, &fb_h);
        self.framebuffer_width = @intCast(fb_w);
        self.framebuffer_height = @intCast(fb_h);

        var win_w: c_int = 0;
        var win_h: c_int = 0;
        glfw.glfwGetWindowSize(handle, &win_w, &win_h);
        self.width = @intCast(win_w);
        self.height = @intCast(win_h);

        if (config.scale <= 0) {
            var sx: f32 = 1.0;
            var sy: f32 = 1.0;
            glfw.glfwGetWindowContentScale(handle, &sx, &sy);
            self.scale = @max(sx, sy);
            if (self.scale <= 0) self.scale = 1.0;
        }

        if (config.center and builtin.os.tag == .windows) centerOnPrimary(handle, config.width, config.height);

        _ = glfw.glfwSetFramebufferSizeCallback(handle, framebufferSizeCallback);
        _ = glfw.glfwSetWindowSizeCallback(handle, windowSizeCallback);
        _ = glfw.glfwSetCursorPosCallback(handle, cursorPosCallback);
        _ = glfw.glfwSetMouseButtonCallback(handle, mouseButtonCallback);
        _ = glfw.glfwSetScrollCallback(handle, scrollCallback);
        _ = glfw.glfwSetKeyCallback(handle, keyCallback);
        _ = glfw.glfwSetCharModsCallback(handle, charModsCallback);
        _ = glfw.glfwSetWindowFocusCallback(handle, windowFocusCallback);
        _ = glfw.glfwSetWindowRefreshCallback(handle, refreshCallback);

        return self;
    }

    /// Place the window in the middle of the primary monitor's work area,
    /// the way a normally-launched app does (see `Config.center`).
    fn centerOnPrimary(handle: *glfw.GLFWwindow, width: u32, height: u32) void {
        const monitor = glfw.glfwGetPrimaryMonitor() orelse return;
        var mx: c_int = 0;
        var my: c_int = 0;
        var mw: c_int = 0;
        var mh: c_int = 0;
        glfw.glfwGetMonitorWorkarea(monitor, &mx, &my, &mw, &mh);
        if (mw <= 0 or mh <= 0) return;
        const w: c_int = @intCast(width);
        const h: c_int = @intCast(height);
        if (w > mw or h > mh) return;
        glfw.glfwSetWindowPos(handle, mx + @divTrunc(mw - w, 2), my + @divTrunc(mh - h, 2));
    }

    pub fn deinit(self: *Window, allocator: std.mem.Allocator) void {
        for (self.cursors) |maybe| {
            if (maybe) |cur| glfw.glfwDestroyCursor(cur);
        }
        if (self.icon) |*icon| icon.destroy();
        self.queue.deinit();
        allocator.destroy(self.queue);
        glfw.glfwDestroyWindow(self.handle);
        glfw.glfwTerminate();
    }

    /// Set the mouse cursor shape, caching the platform cursors. The last
    /// shape is remembered in `cursor_shape` (tests assert on it).
    pub fn setCursor(self: *Window, shape: CursorShape) void {
        const idx: usize = @backingInt(shape);
        if (self.cursors[idx] == null) {
            self.cursors[idx] = glfw.glfwCreateStandardCursor(switch (shape) {
                .arrow => glfw.GLFW_ARROW_CURSOR,
                .hand => glfw.GLFW_HAND_CURSOR,
                .ibeam => glfw.GLFW_IBEAM_CURSOR,
                .vresize => glfw.GLFW_VRESIZE_CURSOR,
                .hresize => glfw.GLFW_HRESIZE_CURSOR,
                .nwresize => glfw.GLFW_RESIZE_NWSE_CURSOR,
                .nesresize => glfw.GLFW_RESIZE_NESW_CURSOR,
            });
        }
        self.cursor_shape = shape;
        glfw.glfwSetCursor(self.handle, self.cursors[idx]);
    }

    /// Which window edge `x`/`y` (window coordinates) is on, when within
    /// `resize_band` of it - the resize zones of a frameless window. Corners
    /// win over the single edges.
    pub fn resizeEdgeAt(self: *Window, x: f32, y: f32) ?ResizeEdge {
        const w: f32 = @floatFromInt(self.width);
        const h: f32 = @floatFromInt(self.height);
        if (x < 0 or y < 0 or x >= w or y >= h) return null;
        const l = x < resize_band;
        const r = x >= w - resize_band;
        const t = y < resize_band;
        const b = y >= h - resize_band;
        if (t and l) return .topleft;
        if (t and r) return .topright;
        if (b and l) return .bottomleft;
        if (b and r) return .bottomright;
        if (l) return .left;
        if (r) return .right;
        if (t) return .top;
        if (b) return .bottom;
        return null;
    }

    /// Start the native modal resize, as if the press had landed on a real
    /// window border: `PostMessage` runs DefWindowProc's sizing loop, which
    /// handles edge snapping, the minimum size and the cursor. On Wayland it
    /// sends `xdg_toplevel.resize` with the button-press serial.
    pub fn startResize(self: *Window, edge: ResizeEdge) void {
        if (builtin.os.tag == .linux) {
            const edges: u32 = switch (edge) {
                .left => 1, // XDG_TOPLEVEL_RESIZE_EDGE_LEFT
                .bottom => 2,
                .right => 4,
                .top => 8,
                .topleft => 1 | 8,
                .bottomleft => 1 | 2,
                .topright => 4 | 8,
                .bottomright => 4 | 2,
            };
            glfwWaylandStartInteractiveResize(self.handle, edges);
            return;
        }
        if (builtin.os.tag != .windows) return;
        const hwnd = glfwGetWin32Window(self.handle) orelse return;
        _ = win32.ReleaseCapture();
        const ht: usize = switch (edge) {
            .left => win32.HTLEFT,
            .right => win32.HTRIGHT,
            .top => win32.HTTOP,
            .bottom => win32.HTBOTTOM,
            .topleft => win32.HTTOPLEFT,
            .topright => win32.HTTOPRIGHT,
            .bottomleft => win32.HTBOTTOMLEFT,
            .bottomright => win32.HTBOTTOMRIGHT,
        };
        _ = win32.PostMessageW(hwnd, win32.WM_NCLBUTTONDOWN, ht, win32.GetMessagePos());
    }

    pub fn shouldClose(self: Window) bool {
        return glfw.glfwWindowShouldClose(self.handle) != 0;
    }

    pub fn swapBuffers(self: Window) void {
        glfw.glfwSwapBuffers(self.handle);
    }

    pub fn pollEvents(self: *Window) []events.Event {
        glfw.glfwPollEvents();
        return self.queue.drain();
    }

    /// Park until input arrives or `seconds` elapses, processing whatever
    /// comes in. The render loop's idle throttle: it wakes on the first
    /// event, so interaction latency is unaffected, while a frame that
    /// finished early does not spin.
    pub fn waitEventsTimeout(self: Window, seconds: f64) void {
        _ = self;
        glfw.glfwWaitEventsTimeout(seconds);
    }

    /// Programmatically resize the window (screen coordinates).
    pub fn setSize(self: *Window, width: u32, height: u32) void {
        glfw.glfwSetWindowSize(self.handle, @intCast(width), @intCast(height));
    }

    pub fn requestClose(self: Window) void {
        glfw.glfwSetWindowShouldClose(self.handle, 1);
    }

    /// Minimize to the taskbar.
    pub fn minimize(self: Window) void {
        glfw.glfwIconifyWindow(self.handle);
    }

    /// Maximize over the work area of the monitor.
    pub fn maximize(self: Window) void {
        glfw.glfwMaximizeWindow(self.handle);
    }

    /// Undo a minimize or maximize.
    pub fn restore(self: Window) void {
        glfw.glfwRestoreWindow(self.handle);
    }

    /// Maximized right now (what the toggle button should show).
    pub fn maximized(self: Window) bool {
        return glfw.glfwGetWindowAttrib(self.handle, glfw.GLFW_MAXIMIZED) != 0;
    }

    pub fn toggleMaximize(self: Window) void {
        if (self.maximized()) self.restore() else self.maximize();
    }

    /// Arm a caption drag. Windows starts its native move loop immediately;
    /// Wayland waits for the first few pixels of motion so a quick second
    /// press can be recognized as a double-click (once xdg_toplevel.move is
    /// sent the compositor owns the pointer and no second click arrives).
    pub fn beginDrag(self: *Window, x: f32, y: f32) void {
        if (builtin.os.tag == .windows) {
            self.startDrag();
            return;
        }
        self.drag_armed = true;
        self.drag_start_x = x;
        self.drag_start_y = y;
    }

    pub fn dragMotion(self: *Window, x: f32, y: f32) void {
        if (!self.drag_armed) return;
        if (@abs(x - self.drag_start_x) < 4 and @abs(y - self.drag_start_y) < 4) return;
        self.drag_armed = false;
        if (builtin.os.tag == .linux) glfwWaylandStartInteractiveMove(self.handle);
    }

    pub fn endDrag(self: *Window) void {
        self.drag_armed = false;
    }

    /// Start the native modal drag, as if the press had landed on a real
    /// caption: `PostMessage` runs DefWindowProc's move loop, which handles
    /// edge snapping and cancels itself on release. Call from the custom
    /// title bar's press handler. On Wayland it sends
    /// `xdg_toplevel.move` with the button-press serial.
    pub fn startDrag(self: Window) void {
        if (builtin.os.tag == .linux) {
            glfwWaylandStartInteractiveMove(self.handle);
            return;
        }
        if (builtin.os.tag != .windows) return;
        const hwnd = glfwGetWin32Window(self.handle) orelse return;
        _ = win32.ReleaseCapture();
        _ = win32.PostMessageW(hwnd, win32.WM_NCLBUTTONDOWN, win32.HTCAPTION, win32.GetMessagePos());
    }

    /// Set the app icon (title bar, Alt+Tab and the taskbar - the Windows
    /// stand-in for a dock icon). The window takes no ownership: `icon` (and
    /// the handles it loaded) stays the caller's, so replace it and destroy
    /// the old one when changing the icon at runtime.
    pub fn setIcon(self: *Window, icon: win32.Icon) void {
        if (builtin.os.tag != .windows) return;
        const hwnd = glfwGetWin32Window(self.handle) orelse return;
        if (icon.big) |h| _ = win32.SendMessageW(hwnd, win32.WM_SETICON, win32.ICON_BIG, @bitCast(@as(usize, @intFromPtr(h))));
        if (icon.small) |h| _ = win32.SendMessageW(hwnd, win32.WM_SETICON, win32.ICON_SMALL, @bitCast(@as(usize, @intFromPtr(h))));
    }

    /// The backing native window handle (HWND); null on non-Windows
    /// platforms and when the GLFW win32 backend is unavailable.
    pub fn nativeHandle(self: Window) win32.HWND {
        if (builtin.os.tag != .windows) return null;
        return glfwGetWin32Window(self.handle);
    }

    /// Hide the window entirely (not in the taskbar either) - e.g. when
    /// minimizing to a tray icon.
    pub fn hide(self: Window) void {
        if (builtin.os.tag == .linux) {
            glfw.glfwHideWindow(self.handle);
            return;
        }
        if (builtin.os.tag != .windows) return;
        const hwnd = glfwGetWin32Window(self.handle) orelse return;
        _ = win32.ShowWindow(hwnd, win32.SW_HIDE);
    }

    /// Undo `hide`.
    pub fn show(self: Window) void {
        if (builtin.os.tag == .linux) {
            glfw.glfwShowWindow(self.handle);
            return;
        }
        if (builtin.os.tag != .windows) return;
        const hwnd = glfwGetWin32Window(self.handle) orelse return;
        _ = win32.ShowWindow(hwnd, win32.SW_SHOW);
    }

    /// Bring the window to the foreground - the restore side of the
    /// minimize-to-tray pattern (calls `restore` first if it was
    /// minimized). Uses `xdg-activation` on Wayland.
    pub fn focus(self: *Window) void {
        if (builtin.os.tag == .linux) {
            self.restore();
            glfw.glfwFocusWindow(self.handle);
            return;
        }
        if (builtin.os.tag != .windows) return;
        const hwnd = glfwGetWin32Window(self.handle) orelse return;
        self.restore();
        _ = win32.SetForegroundWindow(hwnd);
    }

    /// Install a repaint hook. GLFW calls it through glfwSetWindowRefreshCallback,
    /// which on Windows fires from inside the modal move/size loop, where
    /// glfwPollEvents does not return until the user finishes dragging.
    pub fn setRefreshCallback(self: *Window, user: *anyopaque, callback: *const fn (*anyopaque) void) void {
        self.refresh_user = user;
        self.refresh_fn = callback;
    }

    // ------------------------------------------------------------------
    // GLFW callbacks
    // ------------------------------------------------------------------

    fn fromHandle(handle: ?*glfw.GLFWwindow) *Window {
        return @ptrCast(@alignCast(glfw.glfwGetWindowUserPointer(handle).?));
    }

    fn framebufferSizeCallback(handle: ?*glfw.GLFWwindow, w: c_int, h: c_int) callconv(.c) void {
        const self = fromHandle(handle);
        self.framebuffer_width = @intCast(w);
        self.framebuffer_height = @intCast(h);
        self.queue.push(.{ .resize = .{ .width = @intCast(w), .height = @intCast(h) } });
    }

    fn windowSizeCallback(handle: ?*glfw.GLFWwindow, w: c_int, h: c_int) callconv(.c) void {
        const self = fromHandle(handle);
        self.width = @intCast(w);
        self.height = @intCast(h);
    }

    fn cursorPosCallback(handle: ?*glfw.GLFWwindow, x: f64, y: f64) callconv(.c) void {
        const self = fromHandle(handle);
        // Tracked live so widgets (chart tooltips) can read the cursor
        // position during a render, not only through event dispatch.
        self.cursor_x = @as(f32, @floatCast(x));
        self.cursor_y = @as(f32, @floatCast(y));
        self.queue.push(.{ .cursor_move = .{
            .x = self.cursor_x,
            .y = self.cursor_y,
        } });
    }

    fn mouseButtonCallback(handle: ?*glfw.GLFWwindow, button: c_int, action: c_int, mods: c_int) callconv(.c) void {
        const self = fromHandle(handle);
        var x: f64 = 0;
        var y: f64 = 0;
        glfw.glfwGetCursorPos(handle, &x, &y);
        self.queue.push(.{ .mouse_button = .{
            .button = switch (button) {
                glfw.GLFW_MOUSE_BUTTON_LEFT => .left,
                glfw.GLFW_MOUSE_BUTTON_RIGHT => .right,
                glfw.GLFW_MOUSE_BUTTON_MIDDLE => .middle,
                else => .other,
            },
            .action = switch (action) {
                glfw.GLFW_PRESS => .press,
                glfw.GLFW_REPEAT => .repeat,
                else => .release,
            },
            .mods = modsFromGlfw(mods),
            .x = @as(f32, @floatCast(x)),
            .y = @as(f32, @floatCast(y)),
        } });
    }

    fn scrollCallback(handle: ?*glfw.GLFWwindow, x: f64, y: f64) callconv(.c) void {
        const self = fromHandle(handle);
        self.queue.push(.{ .scroll = .{
            .x = @as(f32, @floatCast(x)),
            .y = @as(f32, @floatCast(y)),
        } });
    }

    fn keyCallback(handle: ?*glfw.GLFWwindow, key: c_int, scancode: c_int, action: c_int, mods: c_int) callconv(.c) void {
        const self = fromHandle(handle);
        // GLFW maps unmapped virtual keys to -1 (GLFW_KEY_UNKNOWN): the key
        // enum is non-exhaustive, but the cast itself must not panic on
        // negative values.
        const key_enum: events.Key = if (key < 0)
            .unknown
        else
            @fromBackingInt(@intCast(@as(u32, @intCast(key))));
        self.queue.push(.{ .key = .{
            .key = key_enum,
            .scancode = scancode,
            .action = switch (action) {
                glfw.GLFW_PRESS => .press,
                glfw.GLFW_REPEAT => .repeat,
                else => .release,
            },
            .mods = modsFromGlfw(mods),
        } });
    }

    fn charModsCallback(handle: ?*glfw.GLFWwindow, codepoint: c_uint, mods: c_int) callconv(.c) void {
        const self = fromHandle(handle);
        self.queue.push(.{ .char = .{
            .codepoint = codepoint,
            .mods = modsFromGlfw(mods),
        } });
    }

    fn windowFocusCallback(handle: ?*glfw.GLFWwindow, focused: c_int) callconv(.c) void {
        const self = fromHandle(handle);
        self.queue.push(.{ .focus = .{ .focused = focused != 0 } });
    }

    fn refreshCallback(handle: ?*glfw.GLFWwindow) callconv(.c) void {
        const self = fromHandle(handle);
        if (self.refresh_fn) |f| f(self.refresh_user.?);
    }

    /// Layout space is measured in logical pixels; the framebuffer is in
    /// physical pixels. Events are reported in logical pixels.
    pub fn contentScale(self: Window) f32 {
        const fw: f32 = @floatFromInt(self.framebuffer_width);
        const w: f32 = @floatFromInt(self.width);
        if (w > 0 and fw > 0) return fw / w;
        return 1.0;
    }
};

/// The window procedure the subclass installed by `framelessWindow`
/// replaced, plus the window it belongs to. One slot is enough: a zui app
/// owns a single window, and a second frameless one keeps the stock proc
/// (accepting the stock frame) rather than borrowing the first window's.
var frameless_orig_hwnd: ?win32.HWND = null;
var frameless_orig_proc: ?win32.WndProc = null;

/// `WM_NCCALCSIZE`/`WM_NCHITTEST` handler that makes a `WS_THICKFRAME`
/// frameless window draw no frame *at all*. See `framelessWindow`.
fn framelessProc(
    hwnd: win32.HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) callconv(.c) isize {
    const orig = frameless_orig_proc orelse
        return win32.DefWindowProcW(hwnd, msg, wparam, lparam);

    if (msg == win32.WM_NCCALCSIZE) {
        // With `wParam` TRUE, `lParam` is NCCALCSIZE_PARAMS whose `rgrc[0]`
        // holds the proposed window rect; returning 0 while leaving it
        // untouched declares the *whole* window rect client area. (FALSE is
        // the same idea over a plain RECT.) No non-client rect left means
        // nothing for DWM to paint the light-theme white of.
        return 0;
    }

    if (msg == win32.WM_NCHITTEST) {
        // With no frame region left, the default answer is HTCLIENT
        // everywhere; hand back a thin invisible edge zone so the borders
        // still resize and sized cursors show. Anything the app already
        // claims (caption drag, its own buttons) keeps priority.
        const hit = win32.CallWindowProcW(orig, hwnd, msg, wparam, lparam);
        if (@as(usize, @bitCast(hit)) != win32.HTCLIENT) return hit;
        if (win32.IsZoomed(hwnd) != 0) return hit; // no sizing while maximized
        var r: win32.RECT = .{};
        if (win32.GetWindowRect(hwnd, &r) == 0) return hit;
        // GET_X/Y_LPARAM: screen points can be negative on other monitors.
        const lu: u64 = @bitCast(lparam);
        const x: i32 = @intCast(@as(i16, @bitCast(@as(u16, @truncate(lu)))));
        const y: i32 = @intCast(@as(i16, @bitCast(@as(u16, @truncate(lu >> 16)))));
        const e: i32 = 4;
        const on_left = x < r.left + e;
        const on_right = x >= r.right - e;
        const on_top = y < r.top + e;
        const on_bottom = y >= r.bottom - e;
        if (on_top and on_left) return @bitCast(win32.HTTOPLEFT);
        if (on_top and on_right) return @bitCast(win32.HTTOPRIGHT);
        if (on_bottom and on_left) return @bitCast(win32.HTBOTTOMLEFT);
        if (on_bottom and on_right) return @bitCast(win32.HTBOTTOMRIGHT);
        if (on_left) return @bitCast(win32.HTLEFT);
        if (on_right) return @bitCast(win32.HTRIGHT);
        if (on_top) return @bitCast(win32.HTTOP);
        if (on_bottom) return @bitCast(win32.HTBOTTOM);
        return hit;
    }

    return win32.CallWindowProcW(orig, hwnd, msg, wparam, lparam);
}

/// Turn an undecorated (`GLFW_DECORATED = 0`) window into a frameless but
/// still resizable one: drop `WS_SYSMENU` (the system menu, the Alt+Space
/// popup and, with no caption to draw them in, the OS buttons) and add
/// `WS_THICKFRAME` so the edges keep their sizing hit area, plus
/// `WS_MAXIMIZEBOX` so `ShowWindow(SW_MAXIMIZE)` (what a maximize request
/// uses on a visible window) does not get silently ignored.
/// `WS_THICKFRAME` would also carve a ~7px non-client border out of the
/// client area for its sizing hit area, and DWM paints that border white in
/// a light theme - a bright band around the app. The window is therefore
/// also subclassed: `WM_NCCALCSIZE` pulls the client area back over the
/// whole window rect and `WM_NCHITTEST` re-adds a 4px sizing zone, so the
/// resize behavior survives while the app's pixels reach the window edge.
/// `SetWindowPos` with `SWP_FRAMECHANGED` makes Win32 rebuild the non-client
/// area for the new style (through the subclass); without it the old layout
/// sticks until something else forces a frame change.
fn framelessWindow(handle: *glfw.GLFWwindow) void {
    if (builtin.os.tag != .windows) return;

    const hwnd = glfwGetWin32Window(handle) orelse return;
    const style = win32.GetWindowLongPtrW(hwnd, win32.GWL_STYLE);
    var new_style = style & ~@as(isize, @intCast(win32.WS_SYSMENU));
    new_style |= @as(isize, @intCast(win32.WS_THICKFRAME | win32.WS_MAXIMIZEBOX));
    _ = win32.SetWindowLongPtrW(hwnd, win32.GWL_STYLE, new_style);
    if (frameless_orig_hwnd == null) {
        const prev = win32.SetWindowLongPtrW(
            hwnd,
            win32.GWLP_WNDPROC,
            @bitCast(@intFromPtr(&framelessProc)),
        );
        // 0 means the swap failed: the window then keeps the stock proc and
        // the visible frame, which is a cosmetic step back, not a broken one.
        if (prev != 0) {
            frameless_orig_hwnd = hwnd;
            frameless_orig_proc = @as(win32.WndProc, @ptrFromInt(@as(usize, @bitCast(prev))));
        }
    }
    _ = win32.SetWindowPos(
        hwnd,
        null,
        0,
        0,
        0,
        0,
        win32.SWP_NOMOVE | win32.SWP_NOSIZE | win32.SWP_NOZORDER | win32.SWP_FRAMECHANGED,
    );
}

/// `WM_IME_SETCONTEXT`'s lParam flags: which IME UI the system draws.
const WM_IME_SETCONTEXT: u32 = 0x0281;
const ISC_SHOWUICANDIDATEWINDOW: usize = 0x0000_0001;
/// The floating window that draws the composition string (the pinyin).
const ISC_SHOWUICOMPOSITIONWINDOW: usize = 0x8000_0000;

/// The composition lifecycle. `STARTCOMPOSITION` opens the IME's own
/// preedit window, `COMPOSITION` updates it, `ENDCOMPOSITION` closes it.
const WM_IME_STARTCOMPOSITION: u32 = 0x010D;
const WM_IME_ENDCOMPOSITION: u32 = 0x010E;
const WM_IME_COMPOSITION: u32 = 0x010F;
/// What the COMPOSITION lParam carries: the in-progress string, the caret
/// inside it, or the finalized (committed) text.
const GCS_COMPSTR: isize = 0x0008;
const GCS_CURSORPOS: isize = 0x0080;
const GCS_RESULTSTR: isize = 0x0800;

/// The IME asks the app where its text is (`WM_IME_REQUEST`). Answering is
/// what positions the candidate list for TSF engines that ignore
/// `ImmSetCandidateWindow`: they query instead, and an app that never
/// answers gets the engine's default placement - far from the text.
const WM_IME_REQUEST: u32 = 0x0288;
/// "Where is the composition's first character?" lParam points at an
/// `IMECHARPOSITION`; the IME opens its candidate list below it.
const IMR_QUERYCHARPOSITION: usize = 0x0002;
/// "Where should the candidate list go?" lParam points at a CANDIDATEFORM.
const IMR_CANDIDATEFORM: usize = 0x0006;

/// `IMECHARPOSITION`, exactly as Win32 declares it: `dwSize` must carry
/// `sizeof` (the caller rejects the answer otherwise - a struct without it
/// writes garbage there and the position is silently ignored), and
/// `pt` / `rcDocument` are *screen* coordinates of the composition first
/// character and of the document area.
const IMECHARPOSITION = extern struct {
    dwSize: u32 = 0,
    dwCharPos: u32 = 0,
    pt: win32.POINT = .{},
    rcDocument: ime.RECT = .{},
};

/// The window procedure `hookIme` installed (outermost, so it sees the
/// message first and forwards to the frameless subclass or GLFW's own).
var ime_orig_proc: ?win32.WndProc = null;

const WM_KEYDOWN: u32 = 0x0100;
const WM_KEYUP: u32 = 0x0101;
const WM_SYSKEYDOWN: u32 = 0x0104;
const WM_SYSKEYUP: u32 = 0x0105;

fn imeProc(
    hwnd: win32.HWND,
    msg: u32,
    wparam: usize,
    lparam: isize,
) callconv(.c) isize {
    const orig = ime_orig_proc orelse
        return win32.DefWindowProcW(hwnd, msg, wparam, lparam);
    if (ime.traceOn() and (msg == 0x0100 or msg == 0x0101 or msg == 0x0102 or msg == 0x0007 or msg == 0x0008 or msg == 0x0281 or msg == 0x0282 or msg == 0x0286)) {
        ime.trace("ime: msg={x} wp={x}", .{ msg, wparam });
    }
    // The TSF bridge: keys the input method eats never reach the app (the
    // composition is delivered through the text store instead). The thread
    // focus needs no handling here: `tsf.activate` bound the window to the
    // bridge's document manager with ITfThreadMgr::AssociateFocus, so TSF
    // itself routes the focus there whenever the window is activated - the
    // explicit ITfThreadMgr::SetFocus this handler used to call crashes
    // inside MSCTF once the window has been minimized and restored.
    if (msg == WM_KEYDOWN or msg == WM_SYSKEYDOWN) {
        if (tsf.active and tsf.keyDown(wparam, lparam)) return 0;
    } else if (msg == WM_KEYUP or msg == WM_SYSKEYUP) {
        if (tsf.active and tsf.keyUp(wparam, lparam)) return 0;
    }
    if (msg == WM_IME_REQUEST and ime.last_anchor_rect != null) {
        // Answer from the glyph band the focused editor pinned through
        // `ime.setCaret` - the composition starts at its top-left and the
        // candidate list belongs below its bottom-left.
        const band = ime.last_anchor_rect.?;

        if (wparam == IMR_QUERYCHARPOSITION) {
            const pos: *IMECHARPOSITION = @ptrFromInt(@as(usize, @bitCast(lparam)));
            // Screen coordinates (the char position the IME anchors on)
            // and a document rect covering the glyph band: the panel
            // belongs right below it.
            const o = ime.clientOrigin(hwnd);
            pos.* = .{
                .dwSize = @sizeOf(IMECHARPOSITION),
                .dwCharPos = 0,
                .pt = .{ .x = o.x + band.left, .y = o.y + band.top },
                .rcDocument = .{
                    .left = o.x + band.left,
                    .top = o.y + band.top,
                    .right = o.x + band.right,
                    .bottom = o.y + band.bottom,
                },
            };
            ime.trace("ime: REQUEST QUERYCHARPOS -> ({d},{d})\n", .{ band.left, band.top });
            return 1;
        }
        if (wparam == IMR_CANDIDATEFORM) {
            const form: *ime.CANDIDATEFORM = @ptrFromInt(@as(usize, @bitCast(lparam)));
            form.dwStyle = ime.CFS_CANDIDATEPOS;
            form.ptCurrentPos = .{ .x = band.left, .y = band.bottom };
            form.rcArea = band;
            ime.trace("ime: REQUEST CANDIDATEFORM -> ({d},{d})\n", .{ band.left, band.bottom });
            return 1;
        }
    }
    if (msg == WM_IME_SETCONTEXT) {
        // zui draws the composition string itself: the focused editor
        // renders the preedit inline, underlined at the caret. Drop the
        // system's floating composition window (it would show the pinyin a
        // second time) but keep the candidate list, which the OS pops at
        // the caret `ime.setCaret` pins.
        const masked: isize = @bitCast(@as(usize, @bitCast(lparam)) & ~ISC_SHOWUICOMPOSITIONWINDOW);
        ime.trace("ime: SETCONTEXT l={x} -> {x}\n", .{ lparam, masked });
        return win32.CallWindowProcW(orig, hwnd, msg, wparam, masked);
    }
    if (msg == WM_IME_STARTCOMPOSITION or msg == WM_IME_ENDCOMPOSITION) {
        // Never let the IME open its own preedit window at all: the app
        // draws the composition inline (the ISC mask above asks nicely,
        // but refusing the lifecycle messages is what actually kills the
        // floating window on engines that paint regardless of the flags).
        // The committed characters still arrive as WM_CHAR (GLFW's char
        // callback), so the text path is untouched.
        ime.trace("ime: {s}\n", .{if (msg == WM_IME_STARTCOMPOSITION) "STARTCOMPOSITION" else "ENDCOMPOSITION"});
        return 0;
    }
    if (msg == WM_IME_COMPOSITION and (lparam & GCS_RESULTSTR) == 0 and
        (lparam & (GCS_COMPSTR | GCS_CURSORPOS)) != 0)
    {
        // A preedit update only: `ime.updatePreedit` polls the composition
        // string and caret out of the input context every frame, so the
        // app already knows. Swallow the notification so the engine does
        // not sync a composition window that never opened - the pinyin is
        // never drawn anywhere but inside the editor. Messages that carry
        // the result string (the commit) always go through the original
        // procedure: that is the path which turns the committed characters
        // into WM_CHAR, and some engines set the result and composition
        // flags together on the final message.
        ime.trace("ime: COMPOSITION l={x} (preedit only, swallowed)\n", .{lparam});
        return 0;
    }
    if (msg == WM_IME_COMPOSITION) ime.trace("ime: COMPOSITION l={x} (result, passed through)\n", .{lparam});
    return win32.CallWindowProcW(orig, hwnd, msg, wparam, lparam);
}

/// Subclass the window for IME handling. Installed after any frameless
/// subclass, and forces the IME to re-send its context message, so the
/// mask applies to this session even though the window was created (and
/// shown) before the subclass went in.
fn hookIme(handle: *glfw.GLFWwindow) void {
    if (builtin.os.tag != .windows) return;
    const hwnd = glfwGetWin32Window(handle) orelse return;
    if (ime_orig_proc != null) return;
    const prev = win32.SetWindowLongPtrW(
        hwnd,
        win32.GWLP_WNDPROC,
        @bitCast(@intFromPtr(&imeProc)),
    );
    // 0 means the swap failed: the window then keeps the stock composition
    // window - the preedit shows twice, cosmetic, not broken.
    if (prev == 0) return;
    ime_orig_proc = @as(win32.WndProc, @ptrFromInt(@as(usize, @bitCast(prev))));
    // Detach and re-attach the input context: the re-attach re-sends
    // WM_IME_SETCONTEXT through the new procedure.
    const old = ime.ImmAssociateContext(hwnd, null);
    _ = ime.ImmAssociateContext(hwnd, old);
}

fn modsFromGlfw(mods: c_int) events.Modifier {
    return .{
        .shift = (mods & glfw.GLFW_MOD_SHIFT) != 0,
        .control = (mods & glfw.GLFW_MOD_CONTROL) != 0,
        .alt = (mods & glfw.GLFW_MOD_ALT) != 0,
        .super = (mods & glfw.GLFW_MOD_SUPER) != 0,
        .caps_lock = (mods & glfw.GLFW_MOD_CAPS_LOCK) != 0,
        .num_lock = (mods & glfw.GLFW_MOD_NUM_LOCK) != 0,
    };
}
