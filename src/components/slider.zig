//! The TSX `<Slider>` adapter: the native zui drag slider (press/drag maps
//! the pointer onto the track) with shadcn colors and a controlled value
//! bridge. The value changes are posted to JS as text via the sink, so the
//! TSX `onValueChange` receives the new number as a string.
//!
//! Dragging is latency-sensitive, so the bridge is careful in two ways:
//!
//!  - the store's committed `value` is an *echo* of our own posts, a frame
//!    or two behind the pointer. Adopting it (the naive controlled-value
//!    update) snapped the thumb back on every commit - the drag jitter. The
//!    pending ring below recognizes those echoes and leaves the live drag
//!    position alone; only a genuinely external value is adopted.
//!  - posts are coalesced to ~20 per second. Every post makes the JS store
//!    re-commit and the host rebuild its whole tree, and doing that on each
//!    frame of a drag is what made the motion feel choppy. The native value
//!    keeps tracking the pointer every frame; the store catches up within
//!    one throttle window (the final value included).

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;
const u = @import("ui.zig");

/// How many of our own posts may be in flight at once. The store drains
/// them quickly; a handful covers commit lag while dragging.
const pending_slots = 8;
/// The window between two posts to the store, in milliseconds.
const post_interval_ms: u64 = 50;

/// The values posted to the store whose echo has not come back yet.
const Pending = struct {
    values: [pending_slots]f32 = @splat(0),
    head: usize = 0,
    count: usize = 0,

    fn push(self: *Pending, v: f32) void {
        if (self.count == pending_slots) {
            self.head = (self.head + 1) % pending_slots;
            self.count -= 1;
        }
        self.values[(self.head + self.count) % pending_slots] = v;
        self.count += 1;
    }

    /// Consume every pending value up to and including `v`. True when `v`
    /// was one of our own posts (an echo, possibly out of order).
    fn consume(self: *Pending, v: f32) bool {
        var i: usize = 0;
        while (i < self.count) : (i += 1) {
            const idx = (self.head + i) % pending_slots;
            if (self.values[idx] == v) {
                self.head = (self.head + i + 1) % pending_slots;
                self.count -= i + 1;
                return true;
            }
        }
        return false;
    }
};

const SliderProps = struct {
    obj: std.json.ObjectMap,
    sink: u.Sink,
};

pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    const props = ctx.arena.create(SliderProps) catch return .{ .none = {} };
    props.* = .{ .obj = obj, .sink = sink };
    return .{ .component = .{
        .name = "Slider",
        .key = u.str(obj, "key"),
        .render = sliderThunk,
        .props = props,
    } };
}

fn sliderThunk(ctx_ptr: *anyopaque, raw: *anyopaque) element_mod.Element {
    const ctx: *zui.Context = @ptrCast(@alignCast(ctx_ptr));
    const props: *SliderProps = @ptrCast(@alignCast(raw));
    const obj = props.obj;
    const min = u.num(obj, "min") orelse 0;
    const max = u.num(obj, "max") orelse 100;
    const step = u.num(obj, "step") orelse 0;
    const disabled = u.boolean(obj, "disabled");
    const value = u.num(obj, "value") orelse min;
    const handler: u32 = if (u.num(obj, "onValueChange")) |n| @intFromFloat(n) else 0;

    // Hook order is fixed: the live value, the last controlled prop, the
    // last value posted to JS, the echo ring, the last post time.
    const state = ctx.useState(f32, value);
    const last_prop = ctx.useState(f32, value);
    const last_posted = ctx.useState(f32, value);
    const sync = ctx.useState(Pending, .{});
    const last_post_ms = ctx.useState(u64, 0);

    if (value != last_prop.get()) {
        last_prop.set(value);
        // Our own edit coming home (the committed store value lags the
        // pointer): keep the live drag position, do not snap the thumb back.
        if (!sync.ptr.consume(value)) {
            // A genuine external change (a reset, a preset): adopt it.
            state.set(value);
            last_posted.set(value);
        }
    } else if (state.get() != last_posted.get()) {
        // The drag moved the value. Coalesce: one post per window instead
        // of one per frame (each one rebuilds the whole committed tree).
        const now = zui.skia.millis();
        if (now -% last_post_ms.get() >= post_interval_ms) {
            last_post_ms.set(now);
            const v = state.get();
            last_posted.set(v);
            sync.ptr.push(v);
            if (handler != 0) {
                var buf: [32]u8 = undefined;
                const text = std.fmt.bufPrint(&buf, "{d}", .{v}) catch "";
                props.sink.postText(props.sink.ctx, handler, text);
            }
        }
    }

    return ui.slider(ctx, .{
        .value = state,
        .min = min,
        .max = max,
        .step = step,
        .disabled = disabled,
        .track_color = u.color(obj, "trackColor", 0),
        .range_color = u.color(obj, "rangeColor", 0),
        .thumb_color = u.color(obj, "thumbColor", 0),
        .thumb_border_color = u.color(obj, "thumbBorderColor", 0),
        .style = u.style(obj),
        .key = u.str(obj, "key"),
    });
}
