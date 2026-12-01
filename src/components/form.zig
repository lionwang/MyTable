//! The form: a column of labeled fields with a submit gesture.
//!
//! Native (`form`): the app owns one `field.State` per named field; the
//! form wires every field's submit hook (Ctrl+Enter, or Enter in a
//! single-line field) to collect all values into a JSON object and hand
//! them to `onsubmit`: `{"user":"alice","note":"..."}`.
//!
//! TSX (`renderTsx`): the values already live in the TSX store (the fields
//! inside are controlled `<Input>`s), so the form only wires the *submit
//! gesture*: walking the committed children, every `<Input>` / `<Textarea>`
//! gets the form's `onSubmit` id as its own, and every `<Button submit>`
//! gets it as its `onPress`. The author wires `onSubmit` once on the form
//! instead of once per field.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;
const field_mod = @import("field.zig");
const u = @import("ui.zig");

pub const Field = struct {
    /// The key in the submitted values object.
    key: []const u8,
    /// The field's state, owned by the caller.
    state: *field_mod.State,
    label: []const u8 = "",
    /// Single-line input (Enter submits); a multi-line field needs
    /// Ctrl+Enter, Enter inserts a newline.
    single_line: bool = true,
};

pub const Args = struct {
    fields: []const Field,
    style: element_mod.Style = .{},
    /// Fired with the collected values as a JSON object string
    /// (`{"key":"value",...}`), on the page allocator.
    onsubmit: ?*const fn (alloc: std.mem.Allocator, values: []const u8) void = null,
};

const Holder = struct {
    args: Args,
};

/// Native entry point.
pub fn form(ctx: *zui.Context, args: Args) element_mod.Element {
    return ctx.componentProps("form", args, render);
}

fn render(ctx: *zui.Context, args: Args) element_mod.Element {
    const holder = ctx.arena.create(Holder) catch return .{ .none = {} };
    holder.* = .{ .args = args };
    for (args.fields) |f| {
        f.state.multiline = !f.single_line;
        f.state.hooks = .{ .ctx = holder, .on_submit = submitThunk };
    }

    const field_els = ctx.arena.alloc(element_mod.Element, args.fields.len) catch
        return .{ .none = {} };
    for (args.fields, 0..) |f, i| {
        const count: usize = if (f.label.len > 0) 2 else 1;
        const kids = ctx.arena.alloc(element_mod.Element, count) catch
            return .{ .none = {} };
        var ki: usize = 0;
        if (f.label.len > 0) {
            kids[ki] = ui.text(.{
                .color = 0xFF4B5563,
                .font_size = 11.5,
                .padding = .{ .bottom = 4 },
            }, f.label);
            ki += 1;
        }
        kids[ki] = field_mod.render(ctx, f.state, .{
            .style = .{
                .background = 0xFFFFFFFF,
                .border = .all(1),
                .border_color = 0xFFD1D5DB,
                .border_radius = 6,
                .padding = .{ .left = 10, .right = 10, .top = 7, .bottom = 7 },
                .font_size = 12.5,
                .color = 0xFF1E2430,
            },
        });

        field_els[i] = .{ .rect = .{
            .style = .{ .direction = .column, .flex_shrink = 0 },
            .children = kids,
        }};
    }

    var style = args.style;
    if (style.flex_grow == 0) style.flex_grow = 1;
    style.direction = .column;
    if (style.gap == 8) style.gap = 12;
    return .{ .rect = .{
        .style = style,
        .children = field_els,
    }};
}

fn submitThunk(ctx: *anyopaque, _: *field_mod.State) void {
    const holder: *Holder = @ptrCast(@alignCast(ctx));
    const onsubmit = holder.args.onsubmit orelse return;
    // Collect on the page allocator: the values outlive the thunk.
    const page = std.heap.page_allocator;
    const json = collectValues(holder.args.fields, page) orelse return;
    defer page.free(json);
    onsubmit(page, json);
}

/// Collect the fields' buffers into a JSON object `{"key":"value",...}`,
/// escaped for quoting / backslashes / control characters. Returns null
/// only when the allocator fails; the caller owns the bytes.
pub fn collectValues(fields: []const Field, alloc: std.mem.Allocator) ?[]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);

    buf.append(alloc, '{') catch return null;
    for (fields, 0..) |f, i| {
        if (i > 0) buf.append(alloc, ',') catch return null;
        writeJsonString(&buf, alloc, f.key) catch return null;
        buf.append(alloc, ':') catch return null;
        writeJsonString(&buf, alloc, f.state.buf.items) catch return null;
    }
    buf.append(alloc, '}') catch return null;
    return buf.toOwnedSlice(alloc) catch return null;
}

fn writeJsonString(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    try buf.append(alloc, '"');
    for (s) |c| {
        switch (c) {
            '"' => try buf.appendSlice(alloc, "\\\""),
            '\\' => try buf.appendSlice(alloc, "\\\\"),
            '\n' => try buf.appendSlice(alloc, "\\n"),
            '\r' => try buf.appendSlice(alloc, "\\r"),
            '\t' => try buf.appendSlice(alloc, "\\t"),
            else => {
                if (c < 0x20) {
                    var tmp: [6]u8 = undefined;
                    const out = try std.fmt.bufPrint(&tmp, "\\u{x:0>4}", .{c});
                    try buf.appendSlice(alloc, out);
                } else {
                    try buf.append(alloc, c);
                }
            },
        }
    }
    try buf.append(alloc, '"');
}

// --- the TSX entry --------------------------------------------------------

/// `{ type: "Form", onSubmit, children }`: rewrite the submit gestures of
/// the committed children and render them in a column.
pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    const submit_id = handlerId(obj.get("onSubmit"));

    // The parsed tree is mutable: walk the children recursively and
    // rewire the submit gestures - Input/Textarea get the form's
    // `onSubmit` id, a Button with `submit: true` gets it as `onPress`.
    if (obj.get("children")) |kids| rewire(kids, submit_id, sink.alloc(sink.ctx));

    var children: []const element_mod.Element = &.{};
    if (obj.get("children")) |kids| {
        if (kids == .array) children = sink.children(sink.ctx, ctx, kids);
    }

    var style = u.style(obj);
    if (style.flex_grow == 0) style.flex_grow = 1;
    if (style.gap == 8) style.gap = 12;
    style.direction = .column;
    return .{ .rect = .{
        .style = style,
        .children = children,
    }};
}

fn rewire(kids: std.json.Value, submit_id: u32, alloc: std.mem.Allocator) void {
    if (submit_id == 0) return;
    if (kids != .array) return;
    for (kids.array.items) |k| {
        if (k != .object) continue;
        var o = k.object;
        const kind = u.str(o, "type") orelse continue;
        if (std.mem.eql(u8, kind, "Input") or std.mem.eql(u8, kind, "Textarea")) {
            o.put(alloc, "onSubmit", .{ .integer = submit_id }) catch {};
        } else if (std.mem.eql(u8, kind, "Button")) {
            if (u.boolean(o, "submit")) o.put(alloc, "onPress", .{ .integer = submit_id }) catch {};
        } else if (std.mem.eql(u8, kind, "View") or std.mem.eql(u8, kind, "Form")) {
            // A nested container: keep wiring fields deeper inside.
            if (o.get("children")) |c| rewire(c, submit_id, alloc);
        }
    }
}

fn handlerId(v: ?std.json.Value) u32 {
    const val = v orelse return 0;
    return switch (val) {
        .integer => |i| @intCast(i),
        .float => |f| @intFromFloat(f),
        else => 0,
    };
}
