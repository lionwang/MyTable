//! An invisible timer component: posts to `onTick` every `interval` ms
//! while it is mounted. Used by the data panel's 自动刷新 picker. zui's loop
//! renders continuously, so the component only has to compare `millis()`.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;
const u = @import("ui.zig");

pub const Args = struct {
    interval_ms: u32 = 0,
    on_tick: u32 = 0,
    sink: ?u.Sink = null,
};

const State = struct {
    started: bool = false,
    last: u64 = 0,
};

pub fn ticker(ctx: *zui.Context, args: Args) element_mod.Element {
    return ctx.componentProps("ticker", args, render);
}

fn render(ctx: *zui.Context, args: Args) element_mod.Element {
    const st = ctx.useState(State, .{});
    const now = zui.skia.millis();
    if (!st.ptr.started) {
        st.ptr.started = true;
        st.ptr.last = now;
    }
    if (args.interval_ms == 0) {
        st.ptr.last = now;
    } else if (now >= st.ptr.last + args.interval_ms) {
        st.ptr.last = now;
        if (args.on_tick != 0) {
            if (args.sink) |sink| sink.postText(sink.ctx, args.on_tick, "tick");
        }
    }
    return ui.rect(ctx, .{
        .style = .{ .width = 0, .height = 0 },
        .children = &.{},
    });
}

fn handlerId(v: ?std.json.Value) u32 {
    const val = v orelse return 0;
    return switch (val) {
        .integer => |i| @intCast(i),
        .float => |f| @intFromFloat(f),
        else => 0,
    };
}

pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    return ticker(ctx, .{
        .interval_ms = if (u.num(obj, "interval")) |ms| @intFromFloat(ms) else 0,
        .on_tick = handlerId(obj.get("onTick")),
        .sink = sink,
    });
}
