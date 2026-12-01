//! The canvas: a fixed-size drawing surface driven by draw primitives.
//!
//! `{ type: "Canvas", width, height, background?, draw: [...] }` - each
//! item is one of:
//!
//!   { op: "rect",   x, y, w, h, color?, radius? }
//!   { op: "circle", cx, cy, r, color?, fill? }       (filled by default)
//!   { op: "line",   x1, y1, x2, y2, color?, width? } (h/v lines; a
//!                                                     diagonal renders as
//!                                                     its bounding rect)
//!   { op: "text",   x, y, text, size?, color? }
//!
//! Everything is positioned in pixels relative to the canvas box and
//! becomes absolute zui elements (rects for shapes, text nodes for text),
//! so every primitive keeps its own color and the coordinates stay exact.
//! Free-form vector drawing (diagonal lines, bezier curves) is the shape
//! element's job; this component is for charts-in-miniature, badges and
//! layout ornaments drawn from TSX.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const u = @import("ui.zig");

pub fn render(ctx: *zui.Context, obj: std.json.ObjectMap) element_mod.Element {
    const w = u.num(obj, "width") orelse 200;
    const h = u.num(obj, "height") orelse 120;
    const bg = u.color(obj, "background", 0);

    var style = element_mod.Style{
        .width = w,
        .height = h,
        .background = bg,
        .overflow = .hidden,
        .flex_shrink = 0,
    };
    if (u.num(obj, "radius")) |r| style.border_radius = r;

    var kids: std.ArrayList(element_mod.Element) = .empty;

    if (obj.get("draw")) |draws| {
        if (draws == .array) {
            for (draws.array.items) |item| {
                if (item != .object) continue;
                const d = item.object;
                const op = u.str(d, "op") orelse continue;
                if (std.mem.eql(u8, op, "rect")) {
                    kids.append(ctx.arena, rectItem(ctx, d)) catch {};
                } else if (std.mem.eql(u8, op, "circle")) {
                    kids.append(ctx.arena, circleItem(ctx, d)) catch {};
                } else if (std.mem.eql(u8, op, "line")) {
                    kids.append(ctx.arena, lineItem(ctx, d)) catch {};
                } else if (std.mem.eql(u8, op, "text")) {
                    kids.append(ctx.arena, textItem(ctx, d)) catch {};
                }
            }
        }
    }

    return .{ .rect = .{
        .style = style,
        .children = kids.items,
    } };
}

fn rectItem(ctx: *zui.Context, d: std.json.ObjectMap) element_mod.Element {
    _ = ctx;
    return .{ .rect = .{
        .style = .{
            .position = .absolute,
            .left = u.num(d, "x") orelse 0,
            .top = u.num(d, "y") orelse 0,
            .width = u.num(d, "w") orelse 1,
            .height = u.num(d, "h") orelse 1,
            .background = u.color(d, "color", 0xFF60A5FA),
            .border_radius = u.num(d, "radius") orelse 0,
        },
    } };
}

/// A filled circle: a square rect with a full border radius (zui rects are
/// anti-aliased rounded rects, which at radius = size / 2 is a circle).
fn circleItem(ctx: *zui.Context, d: std.json.ObjectMap) element_mod.Element {
    _ = ctx;
    const r = u.num(d, "r") orelse 4;
    const filled = u.boolean(d, "fill") or !d.contains("fill");
    var s = element_mod.Style{
        .position = .absolute,
        .left = (u.num(d, "cx") orelse 0) - r,
        .top = (u.num(d, "cy") orelse 0) - r,
        .width = r * 2,
        .height = r * 2,
        .border_radius = r,
        .flex_shrink = 0,
    };
    if (filled) {
        s.background = u.color(d, "color", 0xFF60A5FA);
    } else {
        s.border = .all(1.5);
        s.border_color = u.color(d, "color", 0xFF60A5FA);
    }
    return .{ .rect = .{ .style = s } };
}

/// An axis-aligned line as a thin rect; a diagonal line renders as its
/// bounding rect (documented - real diagonals are shape-element work).
fn lineItem(ctx: *zui.Context, d: std.json.ObjectMap) element_mod.Element {
    _ = ctx;
    const x1 = u.num(d, "x1") orelse 0;
    const y1 = u.num(d, "y1") orelse 0;
    const x2 = u.num(d, "x2") orelse 0;
    const y2 = u.num(d, "y2") orelse 0;
    const width = u.num(d, "width") orelse 1;

    const left = @min(x1, x2);
    const top = @min(y1, y2);
    var w = @abs(x2 - x1);
    var h = @abs(y2 - y1);
    if (w == 0) w = width; // vertical
    if (h == 0) h = width; // horizontal

    return .{ .rect = .{
        .style = .{
            .position = .absolute,
            .left = left,
            .top = top,
            .width = w,
            .height = h,
            .background = u.color(d, "color", 0xFF60A5FA),
            .border_radius = width / 2,
        },
    } };
}

fn textItem(ctx: *zui.Context, d: std.json.ObjectMap) element_mod.Element {
    _ = ctx;
    const size = u.num(d, "size") orelse 12;
    return .{ .text = .{
        .style = .{
            .position = .absolute,
            .left = u.num(d, "x") orelse 0,
            .top = u.num(d, "y") orelse 0,
            .font_size = size,
            .color = u.color(d, "color", 0xFF20242C),
        },
        .content = u.str(d, "text") orelse "",
    } };
}
