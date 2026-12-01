//! The scroll container: a measured box that shows part of its content and
//! hands the rest to the wheel.
//!
//! TSX: `{ type: "Scroll", direction?: "vertical"|"horizontal",
//! pin?: "top"|"bottom", anchor?, wheel?, children }` - `pin: "bottom"`
//! is the chat / log semantics (a new item bumps `anchor` and the view
//! snaps to the end); the default is a plain scrollable list. When the
//! container has neither an explicit height nor a grow, it grows to fill
//! its parent (a bare `<Scroll>` with no sizing leaks nothing).
//!
//! Native apps call `scrollContainer` directly.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const u = @import("ui.zig");

pub const Direction = enum { vertical, horizontal };

pub const Args = struct {
    style: element_mod.Style = .{},
    direction: Direction = .vertical,
    pin: ?element_mod.Pin = null,
    anchor: u32 = 0,
    wheel: bool = true,
    /// The scrolled content (native entry).
    children: []const element_mod.Element = &.{},
};

/// Native entry point.
pub fn scrollContainer(ctx: *zui.Context, args: Args) element_mod.Element {
    return ctx.componentProps("scroll", args, render);
}

fn render(ctx: *zui.Context, args: Args) element_mod.Element {
    return renderInner(ctx, args, args.children);
}

/// Registry entry.
pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    var children: []const element_mod.Element = &.{};
    if (obj.get("children")) |kids| {
        if (kids == .array) children = sink.children(sink.ctx, ctx, kids);
    }
    return renderInner(ctx, .{
        .style = u.style(obj),
        .direction = if (std.mem.eql(u8, u.str(obj, "direction") orelse "vertical", "horizontal"))
            .horizontal
        else
            .vertical,
        .pin = if (std.mem.eql(u8, u.str(obj, "pin") orelse "top", "bottom")) .bottom else .top,
        .anchor = if (obj.get("anchor")) |v| (switch (v) {
            .integer => |i| @intCast(i),
            .float => |f| @intFromFloat(f),
            else => 0,
        }) else 0,
        .wheel = !u.boolean(obj, "noWheel"),
        .children = children,
    }, children);
}

fn renderInner(ctx: *zui.Context, args: Args, children: []const element_mod.Element) element_mod.Element {
    _ = ctx;
    var style = args.style;
    // A scroll box that is neither sized nor grown would collapse to zero -
    // fill the parent instead.
    if (style.flex_grow == 0 and style.height == null) style.flex_grow = 1;
    style.scroll = .{
        .pin = args.pin orelse .top,
        .anchor = args.anchor,
        .wheel = args.wheel,
    };
    const row = args.direction == .horizontal;
    if (row and style.direction == .column) style.direction = .row;
    return .{ .rect = .{
        .style = style,
        .children = children,
    } };
}
