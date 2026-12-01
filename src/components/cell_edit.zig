//! Shared plumbing for the native grids' inline cell editors.
//!
//! Both `Table` and `DataGrid` mount the regular single-line field over the
//! cell being edited and hide the commit behind the same protocol: a native
//! callback or a TSX handler receiving
//! `{"row":r,"col":c,"value":"...","tag":"..."}`. The tag is captured when
//! the edit starts, so a commit that lands after a tab switch still reaches
//! the row store the edit belonged to.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const u = @import("ui.zig");
const field_mod = @import("field.zig");
const input_field = @import("input_field.zig");

pub const Native = struct {
    data: *anyopaque = undefined,
    func: *const fn (data: *anyopaque, row: usize, col: usize, value: []const u8) void,
};

pub const EditorProps = struct {
    state: *field_mod.State,
    style: element_mod.Style,
};

/// The field mounted over the cell. It is a component of its own so
/// `field.render` sees its own retained node; the caller gives it a unique
/// reconciliation key per edit session to force a fresh autofocus claim.
pub fn renderEditor(ctx: *zui.Context, props: EditorProps) element_mod.Element {
    return input_field.input(ctx, .{
        .state = props.state,
        .style = props.style,
        .autofocus_force = true,
    });
}

fn jsonEscapedAppend(out: *std.ArrayList(u8), alloc: std.mem.Allocator, value: []const u8) !void {
    const hex = "0123456789abcdef";
    for (value) |ch| {
        switch (ch) {
            '"' => try out.appendSlice(alloc, "\\\""),
            '\\' => try out.appendSlice(alloc, "\\\\"),
            '\n' => try out.appendSlice(alloc, "\\n"),
            '\r' => try out.appendSlice(alloc, "\\r"),
            '\t' => try out.appendSlice(alloc, "\\t"),
            else => {
                if (ch < 0x20) {
                    try out.appendSlice(alloc, "\\u00");
                    try out.append(alloc, hex[(ch >> 4) & 0xF]);
                    try out.append(alloc, hex[ch & 0xF]);
                } else {
                    try out.append(alloc, ch);
                }
            },
        }
    }
}

pub fn encode(
    alloc: std.mem.Allocator,
    row: usize,
    col: usize,
    value: []const u8,
    tag: []const u8,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var num: [24]u8 = undefined;
    try out.appendSlice(alloc, "{\"row\":");
    try out.appendSlice(alloc, try std.fmt.bufPrint(&num, "{d}", .{row}));
    try out.appendSlice(alloc, ",\"col\":");
    try out.appendSlice(alloc, try std.fmt.bufPrint(&num, "{d}", .{col}));
    try out.appendSlice(alloc, ",\"value\":\"");
    try jsonEscapedAppend(&out, alloc, value);
    try out.appendSlice(alloc, "\",\"tag\":\"");
    try jsonEscapedAppend(&out, alloc, tag);
    try out.appendSlice(alloc, "\"}");
    return out.toOwnedSlice(alloc);
}

pub fn post(
    alloc: std.mem.Allocator,
    sink: ?u.Sink,
    handler_id: u32,
    native: ?Native,
    row: usize,
    col: usize,
    value: []const u8,
    tag: []const u8,
) void {
    if (handler_id != 0) {
        if (sink) |s| {
            const message = encode(alloc, row, col, value, tag) catch null;
            if (message) |m| {
                defer alloc.free(m);
                s.postText(s.ctx, handler_id, m);
            }
        }
    }
    if (native) |cb| cb.func(cb.data, row, col, value);
}
