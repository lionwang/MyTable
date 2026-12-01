//! The zsx adapter behind a TSX `<Tree>` node: the data-source panel's
//! hierarchy (connections, tables, columns).
//!
//! Controlled and stateless: the TSX side owns the expansion and selection
//! signals and passes the *visible* item list (a flattened walk of the
//! expanded branches) plus `selectedId`. Clicks cross back as text
//! payloads - the item's `payload` when it carries one, else its label -
//! through the sink's `postText`, which the TSX runtime delivers to the
//! `onSelect` / `onToggle` handlers. The payload lets a displayed label
//! repeat ("表" under every connection) while the handler still receives a
//! unique key.
//!
//! ```tsx
//! <Tree items={visible} selectedId={sel()}
//!       onSelect={(payload) => openTable(payload)}
//!       onToggle={(payload) => toggleBranch(payload)} />
//! ```

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;
const u = @import("ui.zig");

/// One click context: which item, and where to report it. Lives in the
/// parsed-tree arena (the sink's alloc), so the handlers baked into the
/// retained tree stay valid until the next commit frees it.
const ItemCtx = struct {
    sink: u.Sink,
    select_id: u32,
    toggle_id: u32,
    context_id: u32,
    double_id: u32,
    icon_move_id: u32,
    icon_leave_id: u32,
    row_move_id: u32,
    row_leave_id: u32,
    label: []const u8,
};

/// Moving over a row (anywhere in it, not just the icon): deliver
/// `payload \n x \n y` for the info card. The first move opens it; the
/// TSX side ignores later moves for the same row, so this stays cheap.
fn rowMove(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const ic: *ItemCtx = @ptrCast(@alignCast(p));
    if (ic.row_move_id == 0) return;
    var buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "{s}\n{d:.1}\n{d:.1}", .{ ic.label, ev.x, ev.y }) catch ic.label;
    ic.sink.postText(ic.sink.ctx, ic.row_move_id, msg);
}

fn rowLeave(p: *anyopaque) void {
    const ic: *ItemCtx = @ptrCast(@alignCast(p));
    if (ic.row_leave_id == 0) return;
    ic.sink.postText(ic.sink.ctx, ic.row_leave_id, ic.label);
}

/// Moving over the leading icon: deliver `payload \n x \n y` for the info
/// card (the first move opens it, later moves keep it under the pointer).
fn iconMove(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const ic: *ItemCtx = @ptrCast(@alignCast(p));
    if (ic.icon_move_id == 0) return;
    var buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "{s}\n{d:.1}\n{d:.1}", .{ ic.label, ev.x, ev.y }) catch ic.label;
    ic.sink.postText(ic.sink.ctx, ic.icon_move_id, msg);
}

fn iconLeave(p: *anyopaque) void {
    const ic: *ItemCtx = @ptrCast(@alignCast(p));
    if (ic.icon_leave_id != 0) ic.sink.postText(ic.sink.ctx, ic.icon_leave_id, ic.label);
}

/// Double-click on a row: the same payload as a click; the app uses it to
/// open the table object panel (DBeaver's double-click gesture).
fn rowDoubleClick(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    _ = ev;
    const ic: *ItemCtx = @ptrCast(@alignCast(p));
    if (ic.double_id != 0) ic.sink.postText(ic.sink.ctx, ic.double_id, ic.label);
}

fn rowClick(p: *anyopaque) void {
    const ic: *ItemCtx = @ptrCast(@alignCast(p));
    if (ic.select_id != 0) ic.sink.postText(ic.sink.ctx, ic.select_id, ic.label);
}

fn toggleClick(p: *anyopaque) void {
    const ic: *ItemCtx = @ptrCast(@alignCast(p));
    if (ic.toggle_id != 0) ic.sink.postText(ic.sink.ctx, ic.toggle_id, ic.label);
}

/// Right-press on a row: deliver `payload \n x \n y` so the TSX side can
/// open a context menu at the pointer and know the row.
fn contextClick(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const ic: *ItemCtx = @ptrCast(@alignCast(p));
    if (ic.context_id == 0) return;
    var buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "{s}\n{d:.1}\n{d:.1}", .{ ic.label, ev.x, ev.y }) catch ic.label;
    ic.sink.postText(ic.sink.ctx, ic.context_id, msg);
}

pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    const items_val = obj.get("items") orelse return .{ .none = {} };
    const arr = switch (items_val) {
        .array => |a| a.items,
        else => return .{ .none = {} },
    };
    const alloc = sink.alloc(sink.ctx);
    const select_id: u32 = if (u.num(obj, "onSelect")) |n| @intFromFloat(n) else 0;
    const toggle_id: u32 = if (u.num(obj, "onToggle")) |n| @intFromFloat(n) else 0;
    const context_id: u32 = if (u.num(obj, "onNodeContextMenu")) |n| @intFromFloat(n) else 0;
    const double_id: u32 = if (u.num(obj, "onNodeDoubleClick")) |n| @intFromFloat(n) else 0;
    const icon_move_id: u32 = if (u.num(obj, "onIconMove")) |n| @intFromFloat(n) else 0;
    const icon_leave_id: u32 = if (u.num(obj, "onIconLeave")) |n| @intFromFloat(n) else 0;
    const row_move_id: u32 = if (u.num(obj, "onRowMove")) |n| @intFromFloat(n) else 0;
    const row_leave_id: u32 = if (u.num(obj, "onRowLeave")) |n| @intFromFloat(n) else 0;
    const selected_id = obj.get("selectedId") orelse std.json.Value{ .integer = -1 };
    const selected_num: i64 = switch (selected_id) {
        .integer => |i| i,
        else => -1,
    };

    const items = ctx.arena.alloc(ui.TreeItem, arr.len) catch return .{ .none = {} };
    const boxes = alloc.alloc(ItemCtx, arr.len) catch return .{ .none = {} };
    const row_handlers = ctx.arena.alloc(?element_mod.MouseListener, arr.len) catch return .{ .none = {} };
    const toggle_handlers = ctx.arena.alloc(?element_mod.MouseListener, arr.len) catch return .{ .none = {} };
    const context_handlers = ctx.arena.alloc(?element_mod.MouseListener, arr.len) catch return .{ .none = {} };
    const double_handlers = ctx.arena.alloc(?element_mod.MouseListener, arr.len) catch return .{ .none = {} };

    for (arr, 0..) |iv, i| {
        const io = switch (iv) {
            .object => |o| o,
            else => continue,
        };
        const label = u.str(io, "label") orelse "";
        // The click payload: `payload` when present (unique keys while the
        // visible label can repeat), else the label itself.
        const payload = u.str(io, "payload") orelse label;
        boxes[i] = .{
            .sink = sink,
            .select_id = select_id,
            .toggle_id = toggle_id,
            .context_id = context_id,
            .double_id = double_id,
            .icon_move_id = icon_move_id,
            .icon_leave_id = icon_leave_id,
            .row_move_id = row_move_id,
            .row_leave_id = row_leave_id,
            // The payload outlives this frame: the parsed tree arena (the
            // sink's alloc) dies with the next commit, and the handlers
            // baked into the retained tree must survive that long.
            .label = alloc.dupe(u8, payload) catch payload,
        };
        row_handlers[i] = element_mod.MouseListener{ .func = struct {
            fn f(p: *anyopaque, ev: *zui.events.MouseEvent) void {
                _ = ev;
                rowClick(p);
            }
        }.f, .data = &boxes[i] };
        toggle_handlers[i] = element_mod.MouseListener{ .func = struct {
            fn f(p: *anyopaque, ev: *zui.events.MouseEvent) void {
                // The arrow owns the click: stop it before the row's select
                // handler runs (a folder that toggles on select would
                // expand and collapse again in the same click).
                ev.stopPropagation();
                toggleClick(p);
            }
        }.f, .data = &boxes[i] };
        context_handlers[i] = element_mod.MouseListener{ .func = contextClick, .data = &boxes[i] };
        double_handlers[i] = element_mod.MouseListener{ .func = rowDoubleClick, .data = &boxes[i] };

        const id_num: i64 = if (u.num(io, "id")) |n| @intFromFloat(n) else -1;
        // The per-row icon color: absent (0 / unparseable) falls back to the
        // tree-level `iconColor`, which itself falls back to the widget's
        // default - the light workbench keeps its blue marks.
        const item_icon_color = u.color(io, "iconColor", 0);
        const note = u.str(io, "note");
        const hover_card = u.boolean(io, "hoverCard");
        items[i] = .{
            .label = label,
            .depth = if (u.num(io, "depth")) |d| @intFromFloat(d) else 0,
            .has_children = u.boolean(io, "hasChildren"),
            .expanded = u.boolean(io, "expanded"),
            .icon = u.str(io, "icon"),
            .icon_color = if (item_icon_color != 0) item_icon_color else null,
            .selected = id_num == selected_num,
            // An empty note is no note: the tree would otherwise allocate
            // an empty text element (and its margin) for every table row.
            .note = if (note) |n| (if (n.len > 0) n else null) else null,
            .dot_color = blk: {
                const c = u.color(io, "dotColor", 0);
                break :blk if (c != 0) c else null;
            },
            .hover_card = hover_card,
        };
        if (icon_move_id != 0) {
            items[i].icon_move = .{ .func = iconMove, .data = &boxes[i] };
        }
        if (icon_leave_id != 0) {
            items[i].icon_leave = .{ .func = iconLeave, .data = &boxes[i] };
        }
        if (row_move_id != 0 and hover_card) {
            items[i].row_move = .{ .func = rowMove, .data = &boxes[i] };
        }
        if (row_leave_id != 0 and hover_card) {
            items[i].row_leave = .{ .func = rowLeave, .data = &boxes[i] };
        }
    }

    return ui.tree(ctx, .{
        .items = items,
        .on_item = row_handlers,
        .ontoggle = toggle_handlers,
        .on_context = context_handlers,
        .on_double = double_handlers,
        .style = u.style(obj),
        // Theme overrides: every field stays optional (0 = the widget's
        // default) so the light apps render exactly as before.
        .row_height = if (u.num(obj, "rowHeight")) |h| h else 26,
        .text_color = u.color(obj, "textColor", 0xFF1E2430),
        .muted_color = u.color(obj, "mutedColor", 0xFF6A727F),
        .selected_bg = u.color(obj, "selectedBackground", 0xFFE0EAFF),
        .selected_text = u.color(obj, "selectedTextColor", 0xFF1D4ED8),
        .icon_color = u.color(obj, "iconColor", 0xFF3B82F6),
        .border_color = u.color(obj, "borderColor", 0xFFE3E7ED),
        .hover_bg = u.color(obj, "hoverBackground", 0xFFF1F5F9),
        .font_size = if (u.num(obj, "fontSize")) |fs| fs else 12.5,
    });
}
