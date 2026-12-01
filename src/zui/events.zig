//! Window, input and event types used by zui.
//!
//! Two layers of events live here:
//!
//!  * The raw window events (`Event` below): what GLFW reports, drained by
//!    `Window.pollEvents` and consumed by `App.frame`.
//!  * The dispatched events (`MouseEvent`, `KeyEvent`, `WheelEvent`,
//!    `CharEvent`): the DOM-style objects handlers receive, built by
//!    `dispatch.zig`. They carry the payload plus the propagation state -
//!    the phase the dispatch is in and the `stopPropagation` /
//!    `stopImmediatePropagation` / `preventDefault` flags, Chrome-style.

pub const MouseButton = enum {
    left,
    right,
    middle,
    other,
};

pub const Action = enum {
    press,
    release,
    repeat,
};

/// Logical keys that zui widgets care about. Numeric values match GLFW.
pub const Key = enum(u32) {
    unknown = 0,
    space = 32,
    apostrophe = 39,
    comma = 44,
    minus = 45,
    period = 46,
    slash = 47,
    n0 = 48,
    n1 = 49,
    n2 = 50,
    n3 = 51,
    n4 = 52,
    n5 = 53,
    n6 = 54,
    n7 = 55,
    n8 = 56,
    n9 = 57,
    semicolon = 59,
    equal = 61,
    a = 65,
    b = 66,
    c = 67,
    d = 68,
    e = 69,
    f = 70,
    g = 71,
    h = 72,
    i = 73,
    j = 74,
    k = 75,
    l = 76,
    m = 77,
    n = 78,
    o = 79,
    p = 80,
    q = 81,
    r = 82,
    s = 83,
    t = 84,
    u = 85,
    v = 86,
    w = 87,
    x = 88,
    y = 89,
    z = 90,
    left_bracket = 91,
    backslash = 92,
    right_bracket = 93,
    grave_accent = 96,
    world_1 = 161,
    world_2 = 162,
    escape = 256,
    enter = 257,
    tab = 258,
    backspace = 259,
    insert = 260,
    delete = 261,
    right = 262,
    left = 263,
    down = 264,
    up = 265,
    page_up = 266,
    page_down = 267,
    home = 268,
    end = 269,
    caps_lock = 280,
    scroll_lock = 281,
    num_lock = 282,
    print_screen = 283,
    pause = 284,
    f1 = 290,
    f2 = 291,
    f3 = 292,
    f4 = 293,
    f5 = 294,
    f6 = 295,
    f7 = 296,
    f8 = 297,
    f9 = 298,
    f10 = 299,
    f11 = 300,
    f12 = 301,
    f13 = 302,
    f14 = 303,
    f15 = 304,
    f16 = 305,
    f17 = 306,
    f18 = 307,
    f19 = 308,
    f20 = 309,
    f21 = 310,
    f22 = 311,
    f23 = 312,
    f24 = 313,
    f25 = 314,
    kp_0 = 320,
    kp_1 = 321,
    kp_2 = 322,
    kp_3 = 323,
    kp_4 = 324,
    kp_5 = 325,
    kp_6 = 326,
    kp_7 = 327,
    kp_8 = 328,
    kp_9 = 329,
    kp_decimal = 330,
    kp_divide = 331,
    kp_multiply = 332,
    kp_subtract = 333,
    kp_add = 334,
    kp_enter = 335,
    kp_equal = 336,
    left_shift = 340,
    left_control = 341,
    left_alt = 342,
    left_super = 343,
    right_shift = 344,
    right_control = 345,
    right_alt = 346,
    right_super = 347,
    menu = 348,
    _,
};

pub const Modifier = packed struct(u8) {
    shift: bool = false,
    control: bool = false,
    alt: bool = false,
    super: bool = false,
    caps_lock: bool = false,
    num_lock: bool = false,
    _padding: u2 = 0,
};

pub const Event = union(enum) {
    resize: Resize,
    cursor_move: CursorMove,
    mouse_button: MouseButtonEvent,
    scroll: ScrollEvent,
    /// A raw GLFW key report. The dispatched DOM-style key events handlers
    /// see are `KeyEvent` / `CharEvent` at the top level of this module.
    key: RawKeyEvent,
    char: RawCharEvent,
    focus: FocusEvent,

    pub const Resize = struct { width: u32, height: u32 };
    pub const CursorMove = struct { x: f32, y: f32 };
    pub const MouseButtonEvent = struct {
        button: MouseButton,
        action: Action,
        mods: Modifier,
        x: f32,
        y: f32,
    };
    pub const ScrollEvent = struct { x: f32, y: f32 };
    pub const RawKeyEvent = struct {
        key: Key,
        scancode: i32,
        action: Action,
        mods: Modifier,
    };
    pub const RawCharEvent = struct { codepoint: u32, mods: Modifier };
    pub const FocusEvent = struct { focused: bool };
};

/// A queue of events collected between frames.
pub const EventQueue = struct {
    events: std.ArrayList(Event) = .empty,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) EventQueue {
        return .{ .events = .empty, .allocator = allocator };
    }

    pub fn deinit(self: *EventQueue) void {
        self.events.deinit(self.allocator);
    }

    pub fn push(self: *EventQueue, event: Event) void {
        // Coalesce at the source as well as in `drain`: a slow frame can
        // collect thousands of raw Win32 cursor callbacks, and appending
        // each one grows/reallocates the queue for data nobody will read.
        // Browsers keep the latest pointer position per frame, accumulate
        // wheel deltas and let the final resize win.
        if (self.events.items.len > 0) {
            const last = &self.events.items[self.events.items.len - 1];
            switch (last.*) {
                .cursor_move => {
                    switch (event) {
                        .cursor_move => {
                            last.* = event;
                            return;
                        },
                        else => {},
                    }
                },
                .scroll => {
                    switch (event) {
                        .scroll => |s| {
                            const prev = last.scroll;
                            last.* = .{ .scroll = .{ .x = prev.x + s.x, .y = prev.y + s.y } };
                            return;
                        },
                        else => {},
                    }
                },
                .resize => {
                    switch (event) {
                        .resize => {
                            last.* = event;
                            return;
                        },
                        else => {},
                    }
                },
                else => {},
            }
        }
        self.events.append(self.allocator, event) catch {};
    }

    pub fn drain(self: *EventQueue) []Event {
        const items = self.events.items;
        // Coalesce the events browsers coalesce per frame. A 1000 Hz mouse
        // otherwise queues dozens of cursor moves between two frames; each
        // one used to run a full-tree hit test and dispatch a mousemove, so
        // the backlog itself pushed the frame rate down (and starved the
        // char/key events a fast typist just produced). Chromium/Firefox
        // dispatch one coalesced pointer move per frame with the latest
        // coordinates; consecutive wheel deltas accumulate instead of being
        // dropped, and window resizes only need the final size.
        var n: usize = 0;
        for (items) |ev| {
            if (n > 0) {
                switch (items[n - 1]) {
                    .cursor_move => {
                        switch (ev) {
                            .cursor_move => |m| {
                                items[n - 1] = .{ .cursor_move = m };
                                continue;
                            },
                            else => {},
                        }
                    },
                    .scroll => {
                        switch (ev) {
                            .scroll => |s| {
                                const prev = items[n - 1].scroll;
                                items[n - 1] = .{ .scroll = .{
                                    .x = prev.x + s.x,
                                    .y = prev.y + s.y,
                                } };
                                continue;
                            },
                            else => {},
                        }
                    },
                    .resize => {
                        switch (ev) {
                            .resize => {
                                items[n - 1] = ev;
                                continue;
                            },
                            else => {},
                        }
                    },
                    else => {},
                }
            }
            items[n] = ev;
            n += 1;
        }
        // Note: `clearRetainingCapacity` would `@memset` the elements with
        // `undefined` (Zig 0.16), clobbering the slice we are about to return.
        self.events.items.len = 0;
        return items[0..n];
    }
};

// ---------------------------------------------------------------------------
// Dispatched events
//
// What element handlers receive, modeled on the browser's event objects: the
// payload plus where the dispatch currently is (phase) and the control flags
// the handlers can set (`stopPropagation`, `stopImmediatePropagation`,
// `preventDefault` - see dispatch.zig for the algorithm).
// ---------------------------------------------------------------------------

/// How far a dispatched event has traveled. Capture handlers run top-down
/// (root first), bubble handlers bottom-up (target first); the target sees
/// its capture listener before its bubble listener, mirroring the DOM.
pub const Phase = enum {
    capturing,
    bubbling,
};

/// Control flags + methods shared by every dispatched event. The fields are
/// flat in each event struct; the mixin only generates the methods.
fn PropagationMethods(comptime Self: type) type {
    return struct {
        /// Stop the event from reaching any *other* node - later nodes in
        /// the current phase and the whole remaining dispatch (Chrome's
        /// `Event.stopPropagation`).
        pub fn stopPropagation(self: *Self) void {
            self.propagation_stopped = true;
        }
        /// Same, plus no further handlers on the current node at all
        /// (Chrome's `Event.stopImmediatePropagation`; with one listener
        /// field per node it behaves like `stopPropagation` there).
        pub fn stopImmediatePropagation(self: *Self) void {
            self.immediate_stopped = true;
            self.propagation_stopped = true;
        }
        /// Let the event propagate, but suppress the framework's default
        /// action (Chrome's `Event.preventDefault`): scrolling for wheel,
        /// character insertion for char, the context menu / Escape close /
        /// window close and the click-focus change for the relevant events.
        pub fn preventDefault(self: *Self) void {
            self.default_prevented = true;
        }
    };
}

/// DOM-style mouse event (`mousedown` / `mouseup` / `mousemove` / `click` /
/// `dblclick` / `contextmenu`). Coordinates are window-logical pixels.
pub const MouseEvent = struct {
    x: f32 = 0,
    y: f32 = 0,
    button: MouseButton = .left,
    mods: Modifier = .{},
    /// 1 for a plain click, 2+ while a double/triple-click run is in
    /// progress (Chrome's `event.detail`).
    click_count: u32 = 1,

    // --- dispatch state (managed by dispatch.zig, read by handlers) -----
    /// The deepest node the event hit (as an opaque pointer: this module
    /// sits below `node.zig` in the import order). Null when the event has
    /// no target (a key dispatch without focus reaches the root only).
    target: ?*const anyopaque = null,
    phase: Phase = .bubbling,
    propagation_stopped: bool = false,
    immediate_stopped: bool = false,
    default_prevented: bool = false,

    pub const stopPropagation = PropagationMethods(MouseEvent).stopPropagation;
    pub const stopImmediatePropagation = PropagationMethods(MouseEvent).stopImmediatePropagation;
    pub const preventDefault = PropagationMethods(MouseEvent).preventDefault;
};

/// DOM-style keyboard event (`keydown` / `keyup`), delivered along the
/// focus chain.
pub const KeyEvent = struct {
    key: Key = .unknown,
    scancode: i32 = 0,
    mods: Modifier = .{},
    /// True while the key is auto-repeating (a held key re-fires keydown).
    repeat: bool = false,

    target: ?*const anyopaque = null,
    phase: Phase = .bubbling,
    propagation_stopped: bool = false,
    immediate_stopped: bool = false,
    default_prevented: bool = false,

    pub const stopPropagation = PropagationMethods(KeyEvent).stopPropagation;
    pub const stopImmediatePropagation = PropagationMethods(KeyEvent).stopImmediatePropagation;
    pub const preventDefault = PropagationMethods(KeyEvent).preventDefault;
};

/// Wheel event (`wheel`): the scroll delta in notches. The default action
/// (unless `preventDefault` runs) scrolls the nearest scroll container
/// under the cursor.
pub const WheelEvent = struct {
    x: f32 = 0,
    y: f32 = 0,
    dx: f32 = 0,
    dy: f32 = 0,
    mods: Modifier = .{},

    target: ?*const anyopaque = null,
    phase: Phase = .bubbling,
    propagation_stopped: bool = false,
    immediate_stopped: bool = false,
    default_prevented: bool = false,

    pub const stopPropagation = PropagationMethods(WheelEvent).stopPropagation;
    pub const stopImmediatePropagation = PropagationMethods(WheelEvent).stopImmediatePropagation;
    pub const preventDefault = PropagationMethods(WheelEvent).preventDefault;
};

/// Character input event: a completed text unit for the focused element
/// (the DOM's textInput). Skipped when the keydown that produced it ran
/// `preventDefault`.
pub const CharEvent = struct {
    codepoint: u32 = 0,
    mods: Modifier = .{},

    target: ?*const anyopaque = null,
    phase: Phase = .bubbling,
    propagation_stopped: bool = false,
    immediate_stopped: bool = false,
    default_prevented: bool = false,

    pub const stopPropagation = PropagationMethods(CharEvent).stopPropagation;
    pub const stopImmediatePropagation = PropagationMethods(CharEvent).stopImmediatePropagation;
    pub const preventDefault = PropagationMethods(CharEvent).preventDefault;
};

const std = @import("std");
