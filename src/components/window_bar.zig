//! The zsx adapter behind a TSX `<WindowBar>` node: the caption buttons
//! (minimize / maximize / close) plus the drag-to-move strip, drawn inside
//! the app's own title row - a menu bar that carries the window buttons -
//! instead of the built-in title bar (the app opts out with
//! `AppConfig.title_bar = false`).
//!
//! The window comes from the render context; the colors and the size flow
//! through props:
//!
//! ```tsx
//! <WindowBar height={30} iconColor="#8A94A6" hoverColor="#2A3040" />
//! ```
//!
//! The element is a row: [drag area (grows)][min][max][close]. Give it
//! `flexGrow` in the parent row so the drag area becomes the spacer
//! between the app's own content (menu headers) and the buttons.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const u = @import("ui.zig");

/// `{ type: "WindowBar", height?, backgroundColor?, iconColor?,
/// hoverColor?, closeHoverColor?, buttonWidth?, ...style }`.
pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    _ = sink;
    const w = ctx.window orelse return .{ .none = {} };
    return zui.widgets.windowBar(ctx, .{
        .window = w,
        .height = if (u.num(obj, "height")) |h| h else 30,
        // Transparent: the app's row paints the background (glass included).
        .background = u.color(obj, "backgroundColor", 0),
        .title = "",
        .title_color = u.color(obj, "titleColor", 0xFF5A5A5A),
        .icon_color = u.color(obj, "iconColor", 0xFF8A94A6),
        .hover_color = u.color(obj, "hoverColor", 0xFF2A3040),
        .close_hover_color = u.color(obj, "closeHoverColor", 0xFFC42B1C),
        .idle_hover_icon = if (u.colorOpt(obj, "idleHoverIcon")) |ic| ic else null,
        .button_width = if (u.num(obj, "buttonWidth")) |bw| bw else 46,
        // The style (flexGrow especially): without it the bar hugs its
        // content and the drag area collapses to nothing.
        .style = u.style(obj),
    });
}
