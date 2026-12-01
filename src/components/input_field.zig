//! The native `input` and `textarea`: single-line and multi-line text
//! fields over `components.field`. The state is the app's (a `field.State`
//! in the model or a hook), so the value survives reconciliation by
//! construction; edits flow back through the `on_change` callback.
//!
//! TSX does not go through this file - the bridge maps `<Input>` /
//! `<Textarea>` onto the zsx-side field adapter, whose controlled-value
//! sync keeps the TSX store authoritative. Same `field` model underneath.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const field_mod = @import("field.zig");

pub const Args = struct {
    /// The field's state, owned by the caller (model or hook).
    state: *field_mod.State,
    style: element_mod.Style = .{},
    placeholder: []const u8 = "",
    autofocus: bool = false,
    /// Claim the focus once on appearance, even if another control has it.
    autofocus_force: bool = false,
    /// Keep the focus through clicks on non-focusable content (a chat
    /// composer). Off for regular form fields: clicking elsewhere blurs.
    sticky_focus: bool = false,
    /// Called after every buffer mutation (the state is already updated).
    on_change: ?*const fn (*field_mod.State) void = null,
};

/// A single-line field: Enter fires the submit hook, Shift+Enter inserts a
/// newline.
pub fn input(ctx: *zui.Context, args: Args) element_mod.Element {
    return render(ctx, args, false);
}

/// A multi-line field: Enter inserts a newline, Ctrl+Enter fires the
/// submit hook.
pub fn textarea(ctx: *zui.Context, args: Args) element_mod.Element {
    return render(ctx, args, true);
}

fn render(ctx: *zui.Context, args: Args, multiline: bool) element_mod.Element {
    args.state.multiline = multiline;
    args.state.on_change = args.on_change;
    return field_mod.render(ctx, args.state, .{
        .style = args.style,
        .placeholder = args.placeholder,
        .autofocus = args.autofocus,
        .autofocus_force = args.autofocus_force,
        .sticky_focus = args.sticky_focus,
    });
}
