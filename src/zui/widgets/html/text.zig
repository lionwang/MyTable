//! Text-level HTML tags: paragraphs, headings, links, line breaks and the
//! formatting runs (`strong`, `em`, `u`, `s`, `code`).
//!
//! zui has no cascading styles and no inline text flow, so these tags do
//! the little bit of inheritance themselves (bare text children pick up
//! the tag's text styles, see `internal.inheritOnto`) and mixed content
//! wraps at element boundaries. Every default mirrors the HTML
//! user-agent stylesheet and is overridable through `style` (the widget
//! "unset" convention: `color == 0xFF000000`, `font_size == 16`,
//! `font_weight == null`, ...).

const builtin = @import("builtin");
const events = @import("../../events.zig");
const element = @import("../../element.zig");
const context = @import("../../context.zig");
const theme = @import("../theme.zig");
const util = @import("../util.zig");
const win32 = @import("../../win32.zig");
const internal = @import("internal.zig");

/// The font size the HTML-ish defaults are measured against (the browser
/// default 16px).
pub const base_font_size: f32 = 16;

/// `<p>`: a block paragraph with 1em vertical margins.
pub fn p(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    var style = args.style;
    if (args.margin) |m| {
        style.margin = m;
    } else if (style.margin.vertical() == 0) {
        style.margin = .axis(style.font_size, false);
    }
    return internal.block(ctx, style, args);
}

/// The browser heading scale: `size` em and `margin` em around the box.
fn headingFactor(level: u32) struct { size: f32, margin: f32 } {
    return switch (level) {
        1 => .{ .size = 2.0, .margin = 0.67 },
        2 => .{ .size = 1.5, .margin = 0.83 },
        3 => .{ .size = 1.17, .margin = 1.0 },
        4 => .{ .size = 1.0, .margin = 1.33 },
        5 => .{ .size = 0.83, .margin = 1.67 },
        6 => .{ .size = 0.67, .margin = 2.33 },
        else => .{ .size = 1.0, .margin = 1.0 },
    };
}

/// A heading (`h1`..`h6`): the browser UA font scale and margins, bold.
pub fn heading(ctx: *context.Context, level: u32, args: internal.InlineArgs) element.Element {
    const f = headingFactor(level);
    var style = args.style;
    if (style.font_size == base_font_size) style.font_size = base_font_size * f.size;
    if (style.font_weight == null) style.font_weight = .bold;
    if (args.margin) |m| {
        style.margin = m;
    } else if (style.margin.vertical() == 0) {
        style.margin = .axis(f.margin * style.font_size, false);
    }
    return internal.block(ctx, style, args);
}

/// `<h1>` - 2em bold.
pub fn h1(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    return heading(ctx, 1, args);
}
/// `<h2>` - 1.5em bold.
pub fn h2(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    return heading(ctx, 2, args);
}
/// `<h3>` - 1.17em bold.
pub fn h3(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    return heading(ctx, 3, args);
}
/// `<h4>` - 1em bold.
pub fn h4(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    return heading(ctx, 4, args);
}
/// `<h5>` - 0.83em bold.
pub fn h5(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    return heading(ctx, 5, args);
}
/// `<h6>` - 0.67em bold.
pub fn h6(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    return heading(ctx, 6, args);
}

/// `<br>`: a line break - a text node whose content is a newline (zui's
/// text wraps by default, so the newline starts the next line).
pub fn br(style: element.Style) element.Element {
    return element.Element{ .text = .{ .style = style, .content = "\n" } };
}

pub const LinkArgs = struct {
    style: element.Style = .{},
    /// The link text (the `<a href="...">text</a>` case).
    content: []const u8 = "",
    children: []const element.Element = &.{},
    /// Opened with the system default handler on click (the browser, for
    /// http/https URLs). Empty = the click only runs `onclick`.
    href: []const u8 = "",
    /// Runs on click, after `href` opened (or alone without `href`).
    onclick: ?element.MouseListener = null,
    key: ?[]const u8 = null,
};

const LinkState = struct {
    /// The current href, re-copied from the (per-frame) props on every
    /// render: the click fires between frames, when the props' memory is
    /// long gone.
    url: [1024]u8 = undefined,
    url_len: usize = 0,
    user: ?element.MouseListener = null,
};

fn linkClick(data: *anyopaque, ev: *events.MouseEvent) void {
    const st: *LinkState = @ptrCast(@alignCast(data));
    if (st.url_len > 0 and builtin.os.tag == .windows) {
        _ = win32.openUrl(st.url[0..st.url_len]);
    }
    if (st.user) |h| h.func(h.data, ev);
}

fn linkRender(ctx: *context.Context, args: LinkArgs) element.Element {
    const st = ctx.useState(LinkState, .{});
    st.ptr.url_len = @min(args.href.len, st.ptr.url.len);
    @memcpy(st.ptr.url[0..st.ptr.url_len], args.href[0..st.ptr.url_len]);
    st.ptr.user = args.onclick;

    var style = args.style;
    if (style.color == 0xFF000000) style.color = theme.active.primary;
    style.underline = true;
    style.direction = .row;

    const kids = ctx.arena.alloc(element.Element, 1) catch
        @panic("zui: out of memory while building the element tree");
    kids[0] = internal.run(ctx, style, .{
        .content = args.content,
        .children = args.children,
    });
    return element.Element{ .rect = .{
        .key = args.key,
        .style = style,
        .children = util.dupElements(ctx.arena, kids) catch
            @panic("zui: out of memory while building the element tree"),
        .onclick = .{ .func = linkClick, .data = st.ptr },
        .cursor = .hand,
    } };
}

/// `<a>`: a link - the theme's primary color, underlined, hand cursor.
/// With `href` the click also opens the URL with the system handler.
pub fn a(ctx: *context.Context, args: LinkArgs) element.Element {
    return ctx.componentProps("htmlA", args, linkRender);
}

/// `<strong>` / `<b>`: a bold text run.
pub fn strong(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    var style = args.style;
    if (style.font_weight == null) style.font_weight = .bold;
    return internal.run(ctx, style, args);
}
pub const b = strong;

/// `<em>` / `<i>`: an italic text run.
pub fn em(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    var style = args.style;
    style.italic = true;
    return internal.run(ctx, style, args);
}
pub const i = em;

/// `<u>`: an underlined text run.
pub fn u(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    var style = args.style;
    style.underline = true;
    return internal.run(ctx, style, args);
}

/// `<s>`: a struck-through text run.
pub fn s(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    var style = args.style;
    style.strikethrough = true;
    return internal.run(ctx, style, args);
}

/// `<code>`: a monospace run on a subtle chip (the muted surface, small
/// radius and padding; the box carries the chip, the text carries the
/// font).
pub fn code(ctx: *context.Context, args: internal.InlineArgs) element.Element {
    var box = args.style;
    var label = args.style;
    if (label.font_family == null) label.font_family = "Consolas";
    if (label.font_size == base_font_size) label.font_size = base_font_size * 0.875;
    if (box.background == 0) box.background = theme.active.muted;
    if (box.border_radius == 0) box.border_radius = 4;
    if (box.padding.horizontal() == 0 and box.padding.vertical() == 0) {
        box.padding = .{ .left = 5, .right = 5, .top = 1.5, .bottom = 1.5 };
    }
    // The box fields belong to the chip; the text inside stays clean.
    label.background = 0;
    label.padding = .{};
    label.border = .{};
    label.border_radius = 0;
    box.direction = .row;

    const kids = ctx.arena.alloc(element.Element, 1) catch
        @panic("zui: out of memory while building the element tree");
    kids[0] = internal.run(ctx, label, args);
    return element.Element{ .rect = .{
        .key = args.key,
        .style = box,
        .children = kids,
    } };
}
