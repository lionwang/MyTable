//! A read-only text block whose content can be selected with the mouse and
//! copied from the right-click menu. Used by the result dock's command /
//! error messages: plain `<Text>` has no selection, and wrapping the message
//! in an editor just to read it would bring a caret and editing along.
//!
//! TSX: `<SelectableText value="..." style={{ color, fontSize, ... }} />`.
//! The drag / Ctrl+A / Ctrl+C behavior comes from zui's `textSelection`
//! widget; this component adds the right-click menu (复制 / 全选).

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;
const u = @import("ui.zig");

/// Native entry: a selectable label with `style` applied to the text.
pub fn selectableText(ctx: *zui.Context, content: []const u8, style: element_mod.Style) element_mod.Element {
    const sel = ui.textSelection(ctx, content);
    var text_style = style;
    text_style.selection = sel.state.selectionStyle();
    const label = ui.text(text_style, content);

    const kids = ctx.arena.alloc(element_mod.Element, 1) catch return .{ .none = {} };
    kids[0] = label;
    return ui.rect(ctx, .{
        .style = .{
            .direction = .row,
            .align_items = .flex_start,
            .flex_shrink = 0,
        },
        .cursor = .ibeam,
        .focusable = true,
        .onkeydown = sel.onkeydown,
        .onmousedown = sel.onmousedown,
        .onmousemove = sel.onmousemove,
        .onmouseup = sel.onmouseup,
        .oncontextmenu = .{ .func = onContextMenu, .data = sel.state },
        .children = kids,
    });
}

fn onContextMenu(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *ui.TextSelection = @ptrCast(@alignCast(p));
    // The right press bumped click_generation; keep the visual selection.
    st.keepAlive();
    ui.openContextMenu(ev.x, ev.y, &.{
        .{ .label = "复制", .disabled = !st.hasSelection(), .handler = .{ .func = copySelection, .data = st } },
        .{ .label = "全选", .handler = .{ .func = selectAll, .data = st } },
    });
}

fn copySelection(p: *anyopaque) void {
    const st: *ui.TextSelection = @ptrCast(@alignCast(p));
    // The menu pick is a press (it bumps click_generation): copy the
    // selection kept alive when the menu opened, then keep the highlight.
    if (st.start != st.end) _ = zui.skia.clipboardSetText(st.slice());
    st.keepAlive();
}

fn selectAll(p: *anyopaque) void {
    const st: *ui.TextSelection = @ptrCast(@alignCast(p));
    st.selectAll();
}

// --- the registry entry ---------------------------------------------------

/// `{ type: "SelectableText", value?, style? }` (or `text`).
pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap) element_mod.Element {
    const content = u.str(obj, "value") orelse u.str(obj, "text") orelse "";
    return selectableText(ctx, content, u.style(obj));
}
