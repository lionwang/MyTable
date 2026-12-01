//! The text primitives: `P` (paragraph) and `Span` (inline run).
//!
//! Plain `Text` stays a framework built-in (the bridge renders it). These
//! two add the typography semantics on top:
//!
//!   * `P` - a block of prose: wraps, generous line height, a small bottom
//!     margin; composes its children (strings and nested runs) into one
//!     paragraph.
//!   * `Span` - an inline run: no wrap, no margins; meant to be composed
//!     inside rows next to other spans / widgets.
//!
//! Native apps use `paragraph` / `run` directly with an opts struct; TSX
//! goes through the registry with style props.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;
const u = @import("ui.zig");

pub const Opts = struct {
    style: element_mod.Style = .{},
    color: u32 = 0,
};

/// A paragraph: wrapping block text with a comfortable line height and a
/// small bottom margin.
pub fn paragraph(ctx: *zui.Context, content: []const u8, opts: Opts) element_mod.Element {
    _ = ctx;
    var s = opts.style;
    s.line_height = if (s.line_height == 1.35) 1.55 else s.line_height;
    if (s.margin.bottom == 0) s.margin.bottom = 6;
    s.color = if (opts.color != 0) opts.color else s.color;
    return ui.text(s, content);
}

/// An inline run: unwrapped, no margins - compose runs inside a row.
pub fn run(content: []const u8, opts: Opts) element_mod.Element {
    var s = opts.style;
    s.no_wrap = true;
    s.color = if (opts.color != 0) opts.color else s.color;
    return .{ .text = .{ .style = s, .content = content } };
}

// --- the registry entries ---------------------------------------------------

/// `{ type: "P", color?, size?, children }` - the children's text (strings
/// and nested runs) is joined into one paragraph.
pub fn renderP(ctx: *zui.Context, obj: std.json.ObjectMap) element_mod.Element {
    const joined = joinChildren(ctx, obj);
    return paragraph(ctx, joined, .{
        .style = u.style(obj),
        .color = u.color(obj, "color", 0),
    });
}

/// `{ type: "Span", color?, weight?, children }`.
pub fn renderSpan(ctx: *zui.Context, obj: std.json.ObjectMap) element_mod.Element {
    const joined = joinChildren(ctx, obj);
    var opts = u.style(obj);
    opts.font_weight = weightOf(u.str(obj, "weight"));
    return run(joined, .{
        .style = opts,
        .color = u.color(obj, "color", 0),
    });
}

fn weightOf(name: ?[]const u8) ?@import("zui").skia.FontWeight {
    const w = name orelse return null;
    if (std.mem.eql(u8, w, "bold")) return .bold;
    if (std.mem.eql(u8, w, "semibold")) return .semibold;
    if (std.mem.eql(u8, w, "medium")) return .medium;
    if (std.mem.eql(u8, w, "light")) return .light;
    return null;
}

/// Flatten the node's children into one string: text nodes contribute
/// their text, strings contribute themselves, numbers stringify.
fn joinChildren(ctx: *zui.Context, obj: std.json.ObjectMap) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    const kids = obj.get("children") orelse return "";
    if (kids != .array) return "";
    for (kids.array.items) |k| {
        switch (k) {
            .string => |s| out.appendSlice(ctx.arena, s) catch {},
            .integer => |i| {
                const t = std.fmt.allocPrint(ctx.arena, "{d}", .{i}) catch continue;
                out.appendSlice(ctx.arena, t) catch {};
            },
            .float => |f| {
                const t = std.fmt.allocPrint(ctx.arena, "{d}", .{f}) catch continue;
                out.appendSlice(ctx.arena, t) catch {};
            },
            .object => |o| {
                // A nested text node (a styled run inside the paragraph).
                if (o.get("text")) |t| {
                    if (t == .string) out.appendSlice(ctx.arena, t.string) catch {};
                }
            },
            else => {},
        }
    }
    return out.items;
}
