//! Shared plumbing for the HTML-style tag components (the sibling files
//! under `widgets/html/`). Not part of the public API.

const std = @import("std");
const element = @import("../../element.zig");
const context = @import("../../context.zig");
const util = @import("../util.zig");

/// The argument shape of every text-level tag (`p`, the headings, the
/// formatting runs, `li` bodies): either a plain text `content` or child
/// elements that flow inline.
pub const InlineArgs = struct {
    style: element.Style = .{},
    /// The tag's text content - the common `<p>hello</p>` case.
    content: []const u8 = "",
    /// Children rendered when there is no `content`. Bare text children
    /// pick up the tag's text styles (see `inheritOnto`).
    children: []const element.Element = &.{},
    /// The box margins. `null` = the tag's default (1em for `p`, the
    /// heading scale for `h1`..`h6`); an explicit value - zero included -
    /// wins, so callers can reset the defaults (`margin: 0` in zsx).
    margin: ?element.Edges = null,
    key: ?[]const u8 = null,
};

/// Cascade a container's text styles onto a text style that only carries
/// explicit values: zui has no cascading, so the tag components do the
/// little bit of inheritance themselves ("unset" = the `Style` defaults).
pub fn inheritOnto(child: *element.Style, parent: element.Style) void {
    if (child.color == 0xFF000000) child.color = parent.color;
    if (child.font_size == 16) child.font_size = parent.font_size;
    if (child.font_weight == null) child.font_weight = parent.font_weight;
    if (child.font_family == null) child.font_family = parent.font_family;
    if (child.line_height == 1.35) child.line_height = parent.line_height;
    if (child.text_align == .left) child.text_align = parent.text_align;
    if (!child.italic) child.italic = parent.italic;
    if (!child.underline) child.underline = parent.underline;
    if (!child.strikethrough) child.strikethrough = parent.strikethrough;
    if (child.letter_spacing == 0) child.letter_spacing = parent.letter_spacing;
}

/// Render a text-level tag's body: the `content` as a text run, else the
/// children in a wrapping row. zui has no inline text flow, so mixed
/// content wraps at element boundaries - the closest an element tree can
/// get to CSS inline layout.
pub fn run(ctx: *context.Context, style: element.Style, args: InlineArgs) element.Element {
    if (args.content.len > 0 or args.children.len == 0) {
        return element.Element{ .text = .{ .style = style, .content = args.content } };
    }

    // A single text child (the `<p>hello</p>` shape the zsx runtime
    // produces) needs no wrapper box - just cascade and return it.
    if (args.children.len == 1 and args.children[0] == .text) {
        var only = args.children[0];
        inheritOnto(&only.text.style, style);
        return only;
    }

    var row_style = style;
    row_style.direction = .row;
    row_style.wrap = true;
    row_style.align_items = .flex_start;
    // The children come from the caller (their `&.{ ... }` literals dangle
    // once their render returns), so deep-copy like every container - and
    // cascade the tag's text styles onto bare text children while at it.
    const copied = ctx.arena.dupe(element.Element, args.children) catch
        @panic("zui: out of memory while building the element tree");
    for (copied) |*kid| {
        if (kid.* == .text) inheritOnto(&kid.text.style, style);
    }
    return element.Element{ .rect = .{
        .key = args.key,
        .style = row_style,
        .children = util.dupElements(ctx.arena, copied) catch
            @panic("zui: out of memory while building the element tree"),
    } };
}

/// A block box around an inline body: the paragraph / heading / cell frame.
/// The container keeps the caller's box styles, the body drops the margins
/// (they belong to the box, not the text inside it).
pub fn block(ctx: *context.Context, style: element.Style, args: InlineArgs) element.Element {
    var body_style = style;
    body_style.margin = .{};
    var box_style = style;
    box_style.direction = .column;
    const kids = ctx.arena.alloc(element.Element, 1) catch
        @panic("zui: out of memory while building the element tree");
    kids[0] = run(ctx, body_style, args);
    return element.Element{ .rect = .{
        .key = args.key,
        .style = box_style,
        .children = kids,
    } };
}
