//! Media tags: `img`.

const element = @import("../../element.zig");
const context = @import("../../context.zig");

pub const ImgArgs = struct {
    style: element.Style = .{},
    /// The image path (resolved relative to the executable, like the app
    /// icon) - or empty, to show `alt` as text instead.
    src: []const u8 = "",
    /// Alternative text: shown when `src` is empty.
    alt: []const u8 = "",
    fit: element.Fit = .contain,
    /// Mouse events, dispatched like a rect's (see `element.Image`).
    onclick: ?element.MouseListener = null,
    onmouseenter: ?element.Handler = null,
    onmouseleave: ?element.Handler = null,
    onmousedown: ?element.MouseListener = null,
    onmousemove: ?element.MouseListener = null,
    onmouseup: ?element.MouseListener = null,
    cursor: ?element.Cursor = null,
};

/// `<img>`: a raster image. zui has no intrinsic image size, so an
/// unspecified box is 64×64 (set `style.width` / `style.height` to change
/// it). Without a `src` the `alt` text renders instead, unsized.
pub fn img(ctx: *context.Context, args: ImgArgs) element.Element {
    if (args.src.len == 0) {
        return element.Element{ .text = .{
            .style = args.style,
            .content = args.alt,
            .onclick = args.onclick,
            .onmousedown = args.onmousedown,
            .onmousemove = args.onmousemove,
            .onmouseup = args.onmouseup,
            .onmouseenter = args.onmouseenter,
            .onmouseleave = args.onmouseleave,
            .cursor = args.cursor,
        } };
    }

    var style = args.style;
    if (style.width == null) style.width = 64;
    if (style.height == null) style.height = 64;
    // `ui.image` wants a null-terminated path; the source slice may point
    // into memory that will not outlive the frame, so copy it.
    const path = ctx.arena.allocSentinel(u8, args.src.len, 0) catch
        @panic("zui: out of memory while building the element tree");
    @memcpy(path, args.src);
    return element.Element{ .image = .{
        .style = style,
        .path = path,
        .fit = args.fit,
        .onclick = args.onclick,
        .onmousedown = args.onmousedown,
        .onmousemove = args.onmousemove,
        .onmouseup = args.onmouseup,
        .onmouseenter = args.onmouseenter,
        .onmouseleave = args.onmouseleave,
        .cursor = args.cursor,
    } };
}
