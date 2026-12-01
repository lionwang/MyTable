//! An invisible one-shot Ctrl+R shortcut for the startup reload placeholder.
//! The component claims the keyboard focus when it appears (nothing else on
//! that screen is interactive), so the shortcut works before an editor has
//! focus.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;
const u = @import("ui.zig");

pub const Args = struct {
    on_trigger: u32 = 0,
    sink: ?u.Sink = null,
};

const State = struct {
    sink: ?u.Sink = null,
    id: u32 = 0,
};

pub fn startupHotkey(ctx: *zui.Context, args: Args) element_mod.Element {
    return ctx.componentProps("startup-hotkey", args, render);
}

fn onKey(p: *anyopaque, ev: *zui.events.KeyEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    if (ev.key != .r or !ev.mods.control) return;
    if (st.id != 0) {
        if (st.sink) |sink| sink.postText(sink.ctx, st.id, "");
    }
    ev.preventDefault();
    ev.stopPropagation();
}

fn render(ctx: *zui.Context, args: Args) element_mod.Element {
    const st = ctx.useState(State, .{});
    st.ptr.sink = args.sink;
    st.ptr.id = args.on_trigger;
    return ui.rect(ctx, .{
        .style = .{ .width = 0, .height = 0 },
        .focusable = true,
        .autofocus_force = true,
        .onkeydown = .{ .func = onKey, .data = st.ptr },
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
    return startupHotkey(ctx, .{
        .on_trigger = handlerId(obj.get("onTrigger")),
        .sink = sink,
    });
}
