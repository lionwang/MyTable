//! Form tags: `input`, the themed single-line text field over
//! `ui.textInput`.
//!
//! `<textarea>` has no native widget here (zui's stock editor is
//! single-line); the zsx bridge maps it onto the zsh host's multi-line
//! editor instead, which is where controlled editing state lives anyway.

const element = @import("../../element.zig");
const context = @import("../../context.zig");
const theme = @import("../theme.zig");
const widgets = @import("../widgets.zig");

pub const InputArgs = struct {
    style: element.Style = .{},
    /// Shown while the field is empty and unfocused.
    placeholder: []const u8 = "",
    /// The editable content - a hook of the enclosing component
    /// (`ctx.useState(ui.InputBuffer, .{})`).
    buffer: context.State(widgets.InputBuffer),
    /// Fired on Enter.
    onsubmit: ?element.Handler = null,
    /// Claim the focus as soon as the field appears.
    autofocus: bool = false,
    /// Keep the focus through clicks on non-focusable content.
    sticky_focus: bool = true,
    key: ?[]const u8 = null,
};

/// `<input type="text">`: the themed field - surface background, 1px
/// border, 6px radius, a content-sized box at least 32px tall.
pub fn input(ctx: *context.Context, args: InputArgs) element.Element {
    var style = args.style;
    if (style.padding.horizontal() == 0 and style.padding.vertical() == 0) {
        style.padding = .{ .left = 10, .right = 10, .top = 5, .bottom = 5 };
    }
    if (style.background == 0) style.background = theme.active.surface;
    if (style.border.horizontal() == 0 and style.border.vertical() == 0) style.border = .all(1);
    if (style.border_color == 0) style.border_color = theme.active.border;
    if (style.border_radius == 0) style.border_radius = 6;
    if (style.min_height == null) style.min_height = 32;
    return widgets.textInput(ctx, .{
        .style = style,
        .placeholder = args.placeholder,
        .buffer = args.buffer,
        .onsubmit = args.onsubmit,
        .autofocus = args.autofocus,
        .sticky_focus = args.sticky_focus,
        .key = args.key,
    });
}
