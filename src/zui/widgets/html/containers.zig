//! Structural HTML tags: `div` (block container), `span` (inline
//! container) and `hr` (thematic break).
//!
//! These are zui's rect with HTML default semantics: a `div` is the plain
//! block box (children stack vertically), a `span` lays its content out in
//! a wrapping row (zui has no inline text flow, so mixed content wraps at
//! element boundaries), and `hr` is the theme's hairline with a small
//! margin. Every default is overridable through `style`.

const element = @import("../../element.zig");
const context = @import("../../context.zig");
const util = @import("../util.zig");
const indicators = @import("../indicators.zig");

pub const DivArgs = struct {
    style: element.Style = .{},
    children: []const element.Element = &.{},
    onclick: ?element.MouseListener = null,
    onmousemove: ?element.MouseListener = null,
    onmouseenter: ?element.Handler = null,
    onmouseleave: ?element.Handler = null,
    key: ?[]const u8 = null,
    cursor: ?element.Cursor = null,
};

/// `<div>`: the plain block container. Children stack vertically (zui's
/// default direction), the box takes its parent's width and its content's
/// height - everything else comes from `style`, `flexDirection: "row"`
/// included.
pub fn div(ctx: *context.Context, args: DivArgs) element.Element {
    return element.Element{ .rect = .{
        .key = args.key,
        .style = args.style,
        .children = util.dupElements(ctx.arena, args.children) catch
            @panic("zui: out of memory while building the element tree"),
        .onclick = args.onclick,
        .onmousemove = args.onmousemove,
        .onmouseenter = args.onmouseenter,
        .onmouseleave = args.onmouseleave,
        .cursor = args.cursor,
    } };
}

pub const SpanArgs = struct {
    style: element.Style = .{},
    /// Inline text content (the `<span>hello</span>` case).
    content: []const u8 = "",
    children: []const element.Element = &.{},
    onclick: ?element.MouseListener = null,
    key: ?[]const u8 = null,
};

/// `<span>`: the inline container. Content flows in a wrapping row; bare
/// text children inherit the span's text styles.
pub fn span(ctx: *context.Context, args: SpanArgs) element.Element {
    var style = args.style;
    style.direction = .row;
    style.wrap = true;
    style.align_items = .flex_start;

    var kids: []const element.Element = args.children;
    if (args.content.len > 0) {
        const one = ctx.arena.alloc(element.Element, 1) catch
            @panic("zui: out of memory while building the element tree");
        one[0] = .{ .text = .{ .style = style, .content = args.content } };
        kids = one;
    }
    return element.Element{ .rect = .{
        .key = args.key,
        .style = style,
        .children = util.dupElements(ctx.arena, kids) catch
            @panic("zui: out of memory while building the element tree"),
        .onclick = args.onclick,
    } };
}

pub const HrArgs = struct {
    style: element.Style = .{},
    key: ?[]const u8 = null,
};

/// `<hr>`: a thematic break - the theme's hairline divider with half-em
/// margins above and below.
pub fn hr(args: HrArgs) element.Element {
    var style = args.style;
    if (style.margin.vertical() == 0) style.margin = .axis(style.font_size / 2, false);
    return indicators.divider(.{ .style = style, .key = args.key });
}
