//! List tags: `ul` and `ol` (the same indented box; the markers differ)
//! and `li` (marker + item body).
//!
//! Numbering for `<ol>` is the marker's business: the zsx bridge numbers
//! the `li` children automatically; native callers pass the `marker` they
//! want ("1.", "2.", ... or a custom scheme).

const element = @import("../../element.zig");
const context = @import("../../context.zig");
const util = @import("../util.zig");
const internal = @import("internal.zig");

pub const ListArgs = struct {
    style: element.Style = .{},
    /// The `li` items - other children render as-is, like HTML.
    children: []const element.Element = &.{},
    /// The box margins. `null` = the tag's default (1em vertical);
    /// an explicit value - zero included - wins.
    margin: ?element.Edges = null,
    key: ?[]const u8 = null,
};

fn listBox(ctx: *context.Context, args: ListArgs) element.Element {
    var style = args.style;
    style.direction = .column;
    if (style.padding.left == 0) style.padding.left = 24;
    if (args.margin) |m| {
        style.margin = m;
    } else if (style.margin.vertical() == 0) {
        style.margin = .axis(style.font_size, false);
    }
    if (style.gap == 0) style.gap = 4;
    return element.Element{ .rect = .{
        .key = args.key,
        .style = style,
        .children = util.dupElements(ctx.arena, args.children) catch
            @panic("zui: out of memory while building the element tree"),
    } };
}

/// `<ul>`: an indented list; the bullets come from the `li` markers.
pub fn ul(ctx: *context.Context, args: ListArgs) element.Element {
    return listBox(ctx, args);
}

/// `<ol>`: the same box - numbering comes from the `li` markers (the zsx
/// bridge numbers them; native callers choose their own scheme).
pub fn ol(ctx: *context.Context, args: ListArgs) element.Element {
    return listBox(ctx, args);
}

pub const LiArgs = struct {
    style: element.Style = .{},
    /// The bullet / number text ("•", "1.", ...).
    marker: []const u8 = "•",
    /// The item text (the `<li>one</li>` case).
    content: []const u8 = "",
    children: []const element.Element = &.{},
    key: ?[]const u8 = null,
};

/// `<li>`: a marker text and the item body (text or inline children).
pub fn li(ctx: *context.Context, args: LiArgs) element.Element {
    var style = args.style;
    style.direction = .row;
    if (style.gap == 0) style.gap = 8;

    const kids = ctx.arena.alloc(element.Element, 2) catch
        @panic("zui: out of memory while building the element tree");
    kids[0] = .{ .text = .{
        .style = .{
            .flex_shrink = 0,
            .no_wrap = true,
            .color = style.color,
            .font_size = style.font_size,
            .font_weight = style.font_weight,
        },
        .content = args.marker,
    } };
    kids[1] = internal.run(ctx, style, .{
        .content = args.content,
        .children = args.children,
    });
    return element.Element{ .rect = .{
        .key = args.key,
        .style = style,
        .children = kids,
    } };
}
