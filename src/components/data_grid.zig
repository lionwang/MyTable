//! A two-axis data grid for the table object panel.
//!
//! Unlike `Table` (whose body owns a vertical zui scroll and whose width is
//! the viewport width), this grid draws both scrollbars at the panel edges:
//!
//!   ┌──────────────────────────────┬─┐
//!   │ header (fixed vertically)    │▓│  vertical bar: body rows
//!   ├──────────────────────────────┤▓│
//!   │ body rows (x/y scrolled)     │▓│
//!   ├──────────────────────────────┴─┤
//!   │ horizontal bar                 │
//!   └────────────────────────────────┘
//!
//! The header stays pinned while rows scroll vertically; both the header and
//! the rows share the horizontal offset, so wide tables never hide columns
//! behind an unreachable edge. Clicking a row selects it, clicking a header
//! cell selects the column.
//!
//! TSX: `{ type: "DataGrid", columns: [{ name, width? }], rows, maxRows?,
//! selectedRow?, selectedColumn?, onRowSelect?, onColumnSelect?, ... }`.
//!
//! `editable` double-click editing mounts the shared cell field over the
//! cell; `resizable` makes the header borders drag. The body materializes
//! only the visible row window (spacers hold the scroll extent), which keeps
//! both scrolling and column-resize drags cheap on long previews.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const node_mod = zui.node;
const ui = zui.widgets;
const u = @import("ui.zig");
const field_mod = @import("field.zig");
const cell_edit = @import("cell_edit.zig");
const icon_mod = @import("icon.zig");

pub const Column = struct {
    name: []const u8,
    /// The SQL type shown on the header's second line (varchar(50), …).
    type: ?[]const u8 = null,
    width: f32 = 150,
};

pub const Cell = ?[]const u8;

pub const Args = struct {
    columns: []const Column,
    rows: []const []const Cell,
    max_rows: usize = 100,
    row_height: f32 = 24,
    header_height: f32 = 44,
    bar_size: f32 = 10,
    text_color: u32 = 0xFF1E2430,
    dim_color: u32 = 0xFF6A727F,
    header_bg: u32 = 0xFFF1F3F7,
    /// The selected header: dbx paints it brand-blue with white text.
    header_selected_bg: u32 = 0xFF3B82F6,
    header_selected_text: u32 = 0xFFFFFFFF,
    zebra_bg: u32 = 0xFFFAFBFC,
    selected_bg: u32 = 0xFFE8F0FE,
    selected_col_bg: u32 = 0xFFF1F6FE,
    border_color: u32 = 0xFFE3E7ED,
    track_color: u32 = 0xFFF4F5F7,
    thumb_color: u32 = 0x66000000,
    cell_font: f32 = 11.5,
    cell_family: ?[]const u8 = null,
    selected_row: ?usize = null,
    selected_column: ?usize = null,
    /// Per-row / per-column click handlers (TSX selection payloads).
    on_row: []const ?element_mod.MouseListener = &.{},
    on_col: []const ?element_mod.MouseListener = &.{},
    /// Header affordances: the sort glyph posts the column index, the filter
    /// glyph posts `index\nx\ny` so the app can anchor its column menu.
    on_sort: []const ?element_mod.MouseListener = &.{},
    on_filter: []const ?element_mod.MouseListener = &.{},
    sort_column: i32 = -1,
    sort_desc: bool = false,
    /// The dbx-style row-number gutter. It stays fixed while the data
    /// columns scroll horizontally.
    row_numbers: bool = false,
    row_number_width: f32 = 34,
    row_number_bg: u32 = 0xFFF7F8FA,
    /// Double-clicking a body cell posts "row,col" to the app (the dialog
    /// path; ignored when `editable` mounts the inline editor instead).
    cell_dbl_id: u32 = 0,
    /// Right-press on a body cell posts "row\ncol\nx\ny": the app opens its
    /// shadcn context menu (复制 / 粘贴 / 复制行) and knows the cell.
    cell_context_id: u32 = 0,
    /// Double-click a body cell to edit it in place; commits through
    /// `cell_edit_id` / `sink`.
    editable: bool = false,
    cell_edit_id: u32 = 0,
    /// Echoed with the commit (MyTable sends the tab id).
    edit_tag: ?[]const u8 = null,
    /// Row appearance overrides for staged deletes / inserts and per-cell
    /// dirty marks (encoded `row * 1024 + col`).
    deleted_rows: []const bool = &.{},
    new_rows: []const bool = &.{},
    dirty_cells: []const u32 = &.{},
    /// One-shot scroll target (a newly added draft row).
    scroll_to_row: i32 = -1,
    /// Header borders drag to resize a column (the horizontal bar follows).
    resizable: bool = true,
    sink: ?u.Sink = null,
    style: element_mod.Style = .{},
    key: ?[]const u8 = null,
};

const DragAxis = enum { none, vertical, horizontal };

const ResizeHandle = struct {
    state: *State,
    col: usize,
};

const State = struct {
    scroll_x: f32 = 0,
    scroll_y: f32 = 0,
    view_w: f32 = 0,
    view_h: f32 = 0,
    content_w: f32 = 0,
    content_h: f32 = 0,
    max_x: f32 = 0,
    max_y: f32 = 0,
    drag: DragAxis = .none,
    drag_start: f32 = 0,
    drag_scroll: f32 = 0,
    drag_scale: f32 = 1,
    /// Manual column widths (the first drag snapshots the laid-out ones).
    user_w: [128]f32 = @splat(0),
    current_w: [128]f32 = @splat(0),
    sized: bool = false,
    cols_sig: u64 = 0,
    drag_col: i32 = -1,
    drag_start_x: f32 = 0,
    drag_start_w: f32 = 0,
    handles: [128]ResizeHandle = undefined,
    last_scroll_row: i32 = -1,

    // --- inline editor -------------------------------------------------
    alloc: std.mem.Allocator = undefined,
    inited: bool = false,
    field: field_mod.State = undefined,
    field_ready: bool = false,
    edit_row: i32 = -1,
    edit_col: i32 = -1,
    edit_seq: u32 = 0,
    edit_was_focused: bool = false,
    sink: ?u.Sink = null,
    cell_edit_id: u32 = 0,
    current_tag: [64]u8 = undefined,
    current_tag_len: usize = 0,
    edit_tag: [64]u8 = undefined,
    edit_tag_len: usize = 0,
    shown: usize = 0,
    row_height: f32 = 24,
    dim_color: u32 = 0,
};

pub fn grid(ctx: *zui.Context, args: Args) element_mod.Element {
    var el = ctx.componentProps("datagrid", args, render);
    // The key belongs to the component node, not just the root rect: it
    // keeps the scroll offsets / column widths attached to this table when
    // a sibling re-render shifts the positional layout.
    if (el == .component) {
        if (args.key) |k| el.component.key = k;
    }
    return el;
}

fn findKey(n: *node_mod.Node, key: []const u8) ?*node_mod.Node {
    if (n.key) |k| {
        if (std.mem.eql(u8, k, key)) return n;
    }
    switch (n.kind) {
        .component => if (n.child) |c| return findKey(c, key),
        .rect => {
            for (n.children.items) |c| {
                if (findKey(c, key)) |hit| return hit;
            }
        },
        else => {},
    }
    return null;
}

fn thumbLen(viewport: f32, content: f32) f32 {
    if (viewport <= 0 or content <= viewport) return 0;
    return @max(viewport * viewport / content, 24);
}

fn maxOffset(content: f32, viewport: f32) f32 {
    return @max(0, content - viewport);
}

fn onWheel(p: *anyopaque, ev: *zui.events.WheelEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    var dx = ev.dx;
    var dy = ev.dy;
    if (ev.mods.shift and dx == 0) {
        dx = dy;
        dy = 0;
    }
    if (dy != 0) st.scroll_y = std.math.clamp(st.scroll_y - dy * 56, 0, st.max_y);
    if (dx != 0) st.scroll_x = std.math.clamp(st.scroll_x - dx * 56, 0, st.max_x);
    ev.preventDefault();
}

fn onVThumbDown(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    const thumb = thumbLen(st.view_h, st.content_h);
    const track = @max(st.view_h - thumb, 1);
    st.drag = .vertical;
    st.drag_start = ev.y;
    st.drag_scroll = st.scroll_y;
    st.drag_scale = st.max_y / track;
    ev.preventDefault();
}

fn onHThumbDown(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    const thumb = thumbLen(st.view_w, st.content_w);
    const track = @max(st.view_w - thumb, 1);
    st.drag = .horizontal;
    st.drag_start = ev.x;
    st.drag_scroll = st.scroll_x;
    st.drag_scale = st.max_x / track;
    ev.preventDefault();
}

fn onDragMove(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    switch (st.drag) {
        .vertical => st.scroll_y = std.math.clamp(
            st.drag_scroll + (ev.y - st.drag_start) * st.drag_scale,
            0,
            st.max_y,
        ),
        .horizontal => st.scroll_x = std.math.clamp(
            st.drag_scroll + (ev.x - st.drag_start) * st.drag_scale,
            0,
            st.max_x,
        ),
        .none => {},
    }
}

fn onDragUp(p: *anyopaque, _: *zui.events.MouseEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    st.drag = .none;
}

/// One double-click listener per cell: the cell already knows its row and
/// column, so the handler needs no scroll/body geometry (which is not
/// cheap to recover from the event alone).
const CellDblCtx = struct {
    state: *State,
    sink: ?u.Sink,
    id: u32,
    row: usize,
    col: usize,
    editable: bool,
};

fn firstText(n: *node_mod.Node) ?*node_mod.Node {
    if (n.kind == .text) return n;
    if (n.child) |c| if (firstText(c)) |hit| return hit;
    for (n.children.items) |c| if (firstText(c)) |hit| return hit;
    return null;
}

/// One right-click listener per cell: posts `row\ncol\nx\ny` so the app can
/// open its context menu for that cell (and paste into it).
const CellCtx = struct {
    sink: u.Sink,
    id: u32,
    row: usize,
    col: usize,
};

fn postCellPoint(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const c: *CellCtx = @ptrCast(@alignCast(p));
    if (c.id == 0) return;
    var buf: [96]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "{d}\n{d}\n{d:.1}\n{d:.1}", .{ c.row, c.col, ev.x, ev.y }) catch return;
    c.sink.postText(c.sink.ctx, c.id, msg);
}

fn onCellDbl(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const c: *CellDblCtx = @ptrCast(@alignCast(p));
    if (c.editable) {
        var value: []const u8 = "";
        if (ev.target) |raw| {
            const n: *node_mod.Node = @ptrCast(@alignCast(@constCast(raw)));
            if (firstText(n)) |t| {
                const text = t.text orelse "";
                if (t.style.color == c.state.dim_color and std.mem.eql(u8, text, "NULL")) {
                    value = "";
                } else {
                    value = text;
                }
            }
        }
        beginEdit(c.state, c.row, c.col, value);
        return;
    }
    if (c.id == 0) return;
    const sink = c.sink orelse return;
    var buf: [64]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "{d},{d}", .{ c.row, c.col }) catch return;
    sink.postText(sink.ctx, c.id, msg);
}

fn ensureField(s: *State) void {
    if (s.field_ready) return;
    s.field_ready = true;
    s.field = field_mod.State.init(s.alloc);
    s.field.hooks.ctx = s;
    s.field.hooks.on_submit = editSubmitted;
    s.field.multiline = false;
}

fn editSubmitted(data: *anyopaque, _: *field_mod.State) void {
    const s: *State = @ptrCast(@alignCast(data));
    commitEdit(s);
}

fn commitEdit(s: *State) void {
    if (s.edit_row < 0 or s.edit_col < 0) return;
    const row: usize = @intCast(s.edit_row);
    const col: usize = @intCast(s.edit_col);
    const value = s.field.buf.items;
    s.edit_row = -1;
    s.edit_col = -1;
    s.edit_was_focused = false;
    cell_edit.post(
        s.alloc,
        s.sink,
        s.cell_edit_id,
        null,
        row,
        col,
        value,
        s.edit_tag[0..s.edit_tag_len],
    );
}

fn cancelEdit(s: *State) void {
    s.edit_row = -1;
    s.edit_col = -1;
    s.edit_was_focused = false;
}

fn beginEdit(s: *State, row: usize, col: usize, value: []const u8) void {
    if (s.edit_row == @as(i32, @intCast(row)) and s.edit_col == @as(i32, @intCast(col))) {
        commitEdit(s);
        return;
    }
    if (s.edit_row >= 0) commitEdit(s);
    ensureField(s);
    s.edit_seq +%= 1;
    s.field.adopt(value);
    s.field.selectAll();
    s.field.typing_run = false;
    s.edit_row = @intCast(row);
    s.edit_col = @intCast(col);
    s.edit_was_focused = false;
    s.edit_tag_len = s.current_tag_len;
    @memcpy(s.edit_tag[0..s.edit_tag_len], s.current_tag[0..s.current_tag_len]);
}

fn onRootKey(p: *anyopaque, ev: *zui.events.KeyEvent) void {
    const s: *State = @ptrCast(@alignCast(p));
    if (s.edit_row < 0) return;
    switch (ev.key) {
        .escape => {
            cancelEdit(s);
            ev.preventDefault();
            ev.stopPropagation();
        },
        .tab => {
            commitEdit(s);
            ev.preventDefault();
        },
        else => {},
    }
}

fn findEditor(n: *node_mod.Node) ?*node_mod.Node {
    if (n.key) |k| {
        if (std.mem.startsWith(u8, k, "dg-cell-editor")) return n;
    }
    switch (n.kind) {
        .component => if (n.child) |c| return findEditor(c),
        .rect => {
            for (n.children.items) |c| {
                if (findEditor(c)) |hit| return hit;
            }
        },
        else => {},
    }
    return null;
}

fn subtreeFocused(n: *node_mod.Node) bool {
    if (n.focused) return true;
    if (n.child) |c| if (subtreeFocused(c)) return true;
    for (n.children.items) |c| if (subtreeFocused(c)) return true;
    return false;
}

fn box(
    ctx: *zui.Context,
    style: element_mod.Style,
    children: []const element_mod.Element,
) element_mod.Element {
    const copied = ctx.arena.dupe(element_mod.Element, children) catch &.{};
    return .{ .rect = .{ .style = style, .children = copied } };
}

fn textBox(
    ctx: *zui.Context,
    style: element_mod.Style,
    content: []const u8,
    text_style: element_mod.Style,
) element_mod.Element {
    return box(ctx, style, &.{ui.text(text_style, content)});
}

fn cellBox(
    ctx: *zui.Context,
    width: f32,
    height: f32,
    content: []const u8,
    text_color: u32,
    font_size: f32,
    font_family: ?[]const u8,
    bold: bool,
    background: u32,
    border_color: u32,
) element_mod.Element {
    const style: element_mod.Style = .{
        .width = width,
        .height = height,
        .flex_shrink = 0,
        .direction = .row,
        .align_items = .center,
        .padding = .{ .left = 10, .right = 10 },
        .overflow = .hidden,
        .background = background,
        .border = .{ .right = 1 },
        .border_color = border_color,
    };
    const ts: element_mod.Style = .{
        .color = text_color,
        .font_size = font_size,
        .font_family = font_family,
        .font_weight = if (bold) .bold else .normal,
        .no_wrap = true,
        .max_lines = 1,
        .overflow = .hidden,
    };
    return textBox(ctx, style, content, ts);
}

fn isDirtyCell(cells: []const u32, row: usize, col: usize) bool {
    const key: u32 = @intCast(row * 1024 + col);
    for (cells) |k| {
        if (k == key) return true;
    }
    return false;
}

/// One header cell in the dbx shape: the column name over its SQL type,
/// with the sort and filter affordances pinned to the right edge. The whole
/// cell still selects the column; the two glyphs have their own hit areas.
fn headerCell(
    ctx: *zui.Context,
    width: f32,
    height: f32,
    col: Column,
    args: Args,
    selected: bool,
    sorted: bool,
    desc: bool,
    sort_listener: ?element_mod.MouseListener,
    filter_listener: ?element_mod.MouseListener,
) element_mod.Element {
    const bg = if (selected) args.header_selected_bg else args.header_bg;
    const fg = if (selected) args.header_selected_text else args.text_color;
    var sub_fg = args.dim_color;
    var icon_fg = args.dim_color;
    if (selected) {
        sub_fg = 0xFFDCE7FF;
        icon_fg = 0xFFFFFFFF;
    } else if (sorted) {
        icon_fg = args.header_selected_bg;
    }

    const name_el = ui.text(.{
        .color = fg,
        .font_size = args.cell_font,
        .font_family = args.cell_family,
        .font_weight = .semibold,
        .no_wrap = true,
        .max_lines = 1,
        .overflow = .hidden,
    }, col.name);
    const text_children: []const element_mod.Element = if (col.type) |ty| blk: {
        const type_el = ui.text(.{
            .color = sub_fg,
            .font_size = @max(args.cell_font - 2.5, 8),
            .font_family = args.cell_family,
            .no_wrap = true,
            .max_lines = 1,
            .overflow = .hidden,
        }, ty);
        break :blk &.{ name_el, type_el };
    } else &.{name_el};
    const text_col = box(ctx, .{
        .direction = .column,
        .justify_content = .center,
        .flex_grow = 1,
        .overflow = .hidden,
        .gap = 1,
    }, text_children);

    // Sort: ⇅ when unsorted, then ↑/↓ for the active direction. Filter:
    // the funnel. Both are 16px hit boxes so a click never misses.
    const sort_name: []const u8 = if (!sorted) "sort" else if (desc) "chevron-down" else "chevron-up";
    const sort_glyph = icon_mod.shapeNamed(sort_name, 11, icon_fg, 2) orelse element_mod.Element{ .none = {} };
    var sort_el = box(ctx, .{
        .width = 15,
        .height = 15,
        .align_items = .center,
        .justify_content = .center,
        .flex_shrink = 0,
        .border_radius = 3,
    }, &.{sort_glyph});
    if (sort_listener) |l| sort_el.rect.onclick = l;

    const filter_glyph = icon_mod.shapeNamed("filter", 11, icon_fg, 2) orelse element_mod.Element{ .none = {} };
    var filter_el = box(ctx, .{
        .width = 15,
        .height = 15,
        .align_items = .center,
        .justify_content = .center,
        .flex_shrink = 0,
        .border_radius = 3,
    }, &.{filter_glyph});
    if (filter_listener) |l| filter_el.rect.onclick = l;

    const tools = box(ctx, .{
        .direction = .row,
        .align_items = .center,
        .justify_content = .flex_end,
        .gap = 1,
        .flex_shrink = 0,
        .width = 32,
    }, &.{ sort_el, filter_el });

    const cell = box(ctx, .{
        .width = width,
        .height = height,
        .direction = .row,
        .align_items = .center,
        .padding = .{ .left = 9, .right = 5 },
        .overflow = .hidden,
        .background = bg,
        .border = .{ .right = 1 },
        .border_color = args.border_color,
    }, &.{ text_col, tools });
    return cell;
}

fn rowNumberHeader(ctx: *zui.Context, width: f32, height: f32, args: Args) element_mod.Element {
    return textBox(ctx, .{
        .width = width,
        .height = height,
        .flex_shrink = 0,
        .align_items = .center,
        .justify_content = .center,
        .overflow = .hidden,
        .background = args.header_bg,
        .border = .{ .right = 1 },
        .border_color = args.border_color,
    }, "#", .{
        .color = args.dim_color,
        .font_size = @max(args.cell_font - 1, 8.5),
        .font_weight = .medium,
        .no_wrap = true,
        .max_lines = 1,
    });
}

fn rowNumberCell(
    ctx: *zui.Context,
    width: f32,
    height: f32,
    index: usize,
    args: Args,
    selected: bool,
    deleted: bool,
    is_new: bool,
    zebra: bool,
) element_mod.Element {
    const bg: u32 = if (selected)
        args.selected_bg
    else if (deleted)
        0x24EF4444
    else if (is_new)
        0x2410B981
    else if (zebra)
        args.zebra_bg
    else
        args.row_number_bg;
    const label = std.fmt.allocPrint(ctx.arena, "{d}", .{index + 1}) catch "?";
    return textBox(ctx, .{
        .width = width,
        .height = height,
        .flex_shrink = 0,
        .align_items = .center,
        .justify_content = .center,
        .overflow = .hidden,
        .background = bg,
        .border = .{ .right = 1 },
        .border_color = args.border_color,
    }, label, .{
        .color = if (selected) args.header_selected_bg else args.dim_color,
        .font_size = @max(args.cell_font - 1, 8.5),
        .font_family = args.cell_family,
        .no_wrap = true,
        .max_lines = 1,
    });
}

fn columnsSig(args: Args) u64 {
    var h: u64 = 1469598103934665603;
    for (args.columns) |col| {
        for (col.name) |b| h = (h ^ b) *% 1099511628211;
        h = (h ^ @as(u64, @as(u32, @bitCast(col.width)))) *% 1099511628211;
    }
    return h;
}

fn onColResizeDown(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const h: *ResizeHandle = @ptrCast(@alignCast(p));
    const s = h.state;
    if (!s.sized) {
        for (0..s.current_w.len) |i| s.user_w[i] = s.current_w[i];
        s.sized = true;
    }
    s.drag_col = @intCast(h.col);
    s.drag_start_x = ev.x;
    s.drag_start_w = s.user_w[h.col];
}

fn onColResizeMove(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const h: *ResizeHandle = @ptrCast(@alignCast(p));
    const s = h.state;
    if (s.drag_col != @as(i32, @intCast(h.col))) return;
    const w = @max(24, s.drag_start_w + (ev.x - s.drag_start_x));
    s.user_w[h.col] = w;
}

fn onColResizeUp(p: *anyopaque, _: *zui.events.MouseEvent) void {
    const h: *ResizeHandle = @ptrCast(@alignCast(p));
    h.state.drag_col = -1;
}

const HandleSide = enum { left, right };

fn resizeHandleAt(
    ctx: *zui.Context,
    s: *State,
    boundary_col: usize,
    side: HandleSide,
) element_mod.Element {
    s.handles[boundary_col] = .{ .state = s, .col = boundary_col };
    var style: element_mod.Style = .{
        .position = .absolute,
        .top = 0,
        .bottom = 0,
        // Fill the cell's 10px padding on that side: the whole strip up to
        // the visible border shows the horizontal resize cursor. The handle
        // paints nothing, so the separator keeps its normal look.
        .width = 10,
        .background = 0,
    };
    if (side == .left) style.left = -10 else style.right = -10;
    var handle = box(ctx, style, &.{});
    handle.rect.cursor = .hresize;
    handle.rect.onmousedown = .{ .func = onColResizeDown, .data = &s.handles[boundary_col] };
    handle.rect.onmousemove = .{ .func = onColResizeMove, .data = &s.handles[boundary_col] };
    handle.rect.onmouseup = .{ .func = onColResizeUp, .data = &s.handles[boundary_col] };
    return handle;
}

fn withResizeHandle(
    ctx: *zui.Context,
    s: *State,
    el: element_mod.Element,
    index: usize,
    count: usize,
) element_mod.Element {
    var handles: [2]element_mod.Element = undefined;
    var handle_n: usize = 0;
    // Both sides of the visible separator carry the resize hit strip.
    if (index > 0 and index - 1 < s.handles.len) {
        handles[handle_n] = resizeHandleAt(ctx, s, index - 1, .left);
        handle_n += 1;
    }
    if (index + 1 < count and index < s.handles.len) {
        handles[handle_n] = resizeHandleAt(ctx, s, index, .right);
        handle_n += 1;
    }
    var out = el;
    if (out == .rect) {
        // The header cell now carries the name/type column AND the sort /
        // filter tools: keep every child, then append the invisible resize
        // strips. (Dropping all but the first silently removed the icons.)
        const base = out.rect.children;
        const kids = ctx.arena.alloc(element_mod.Element, base.len + handle_n) catch return out;
        @memcpy(kids[0..base.len], base);
        @memcpy(kids[base.len..], handles[0..handle_n]);
        out.rect.children = kids;
    }
    return out;
}

fn render(ctx: *zui.Context, args: Args) element_mod.Element {
    const st = ctx.useState(State, .{});
    const s = st.ptr;
    if (!s.inited) {
        s.inited = true;
        s.alloc = ctx.node.allocator;
    }
    s.sink = args.sink;
    s.cell_edit_id = args.cell_edit_id;
    s.dim_color = args.dim_color;
    s.row_height = args.row_height;
    const tag = args.edit_tag orelse "";
    s.current_tag_len = @min(tag.len, s.current_tag.len);
    @memcpy(s.current_tag[0..s.current_tag_len], tag[0..s.current_tag_len]);

    // The previous frame's measured viewports: thumb sizes and clamping use
    // them (the first frame has no geometry yet and simply shows no bars).
    if (findKey(ctx.node, "dg-body")) |n| {
        s.view_w = n.layout.w;
        s.view_h = n.layout.h;
    }

    // Commit when focus leaves the inline editor.
    if (s.edit_row >= 0) {
        if (findEditor(ctx.node)) |ed| {
            if (subtreeFocused(ed)) {
                s.edit_was_focused = true;
            } else if (s.edit_was_focused) {
                commitEdit(s);
            }
        } else {
            s.edit_was_focused = true;
        }
    }

    const shown = @min(args.rows.len, args.max_rows);
    s.shown = shown;
    if (s.edit_row >= 0 and (s.edit_row >= @as(i32, @intCast(shown)) or s.edit_col < 0 or
        s.edit_col >= @as(i32, @intCast(args.columns.len))))
    {
        cancelEdit(s);
    }
    const widths = ctx.arena.alloc(f32, args.columns.len) catch return .{ .none = {} };
    var content_w: f32 = 0;

    // A different column set (another query / table in the same tab) drops
    // the manual widths; the first border drag snapshots the auto layout.
    const sig = columnsSig(args);
    if (sig != s.cols_sig) {
        s.cols_sig = sig;
        s.sized = false;
        s.drag_col = -1;
        cancelEdit(s);
    }

    if (s.sized) {
        for (args.columns, 0..) |_, i| {
            const w = if (i < s.user_w.len) @max(s.user_w[i], 24) else @max(args.columns[i].width, 24);
            widths[i] = w;
            content_w += w;
        }
    } else {
        var raw_w: f32 = 0;
        for (args.columns) |col| raw_w += @max(col.width, 24);
        // Few columns fill the panel instead of leaving a blank strip next
        // to the outer scrollbar; a wide table keeps its fitted widths and
        // gets the horizontal bar.
        const fill = s.view_w > 0 and raw_w < s.view_w;
        const scale: f32 = if (fill) s.view_w / @max(raw_w, 1) else 1;
        for (args.columns, 0..) |col, i| {
            widths[i] = @max(col.width, 24) * scale;
            content_w += widths[i];
        }
    }
    for (args.columns, 0..) |_, i| {
        if (i < s.current_w.len) s.current_w[i] = widths[i];
    }
    const content_h: f32 = @as(f32, @floatFromInt(shown)) * args.row_height;
    s.content_w = content_w;
    s.content_h = content_h;
    s.max_x = maxOffset(content_w, s.view_w);
    s.max_y = maxOffset(content_h, s.view_h);
    s.scroll_x = std.math.clamp(s.scroll_x, 0, s.max_x);
    s.scroll_y = std.math.clamp(s.scroll_y, 0, s.max_y);
    // A newly added draft row asks to be brought into view once.
    if (args.scroll_to_row >= 0 and args.scroll_to_row != s.last_scroll_row) {
        s.last_scroll_row = args.scroll_to_row;
        const target = @as(f32, @floatFromInt(args.scroll_to_row)) * args.row_height;
        s.scroll_y = std.math.clamp(
            target - s.view_h + args.row_height * 2,
            0,
            s.max_y,
        );
    }

    const vbar_w: f32 = if (s.max_y > 0) args.bar_size else 0;
    const hbar_h: f32 = if (s.max_x > 0) args.bar_size else 0;
    const num_w: f32 = if (args.row_numbers) @max(args.row_number_width, 18) else 0;

    // ---- header ------------------------------------------------------
    const header_cells = ctx.arena.alloc(element_mod.Element, args.columns.len) catch
        return .{ .none = {} };
    for (args.columns, 0..) |col, i| {
        const selected = args.selected_column != null and args.selected_column.? == i;
        const sorted = args.sort_column == @as(i32, @intCast(i));
        var el = headerCell(
            ctx,
            widths[i],
            args.header_height,
            col,
            args,
            selected,
            sorted,
            args.sort_desc,
            if (i < args.on_sort.len) args.on_sort[i] else null,
            if (i < args.on_filter.len) args.on_filter[i] else null,
        );
        if (i < args.on_col.len) {
            if (args.on_col[i]) |handler| el.rect.onclick = handler;
        }
        if (i < args.on_filter.len) {
            // Right-clicking the header opens the same column menu as the
            // funnel glyph (dbx gesture).
            if (args.on_filter[i]) |handler| el.rect.oncontextmenu = handler;
        }
        // A stable marker for the header cell (the tests measure the border
        // from its text node; the two-line header nests that text deeper).
        el.rect.key = std.fmt.allocPrint(ctx.arena, "dg-header-{d}", .{i}) catch null;
        if (args.resizable and i < s.handles.len) {
            el = withResizeHandle(ctx, s, el, i, args.columns.len);
        }
        header_cells[i] = el;
    }
    const header_content = box(ctx, .{
        .position = .absolute,
        .left = -s.scroll_x,
        .top = 0,
        .width = content_w,
        .height = args.header_height,
        .direction = .row,
        .flex_shrink = 0,
    }, header_cells);
    const header_viewport = box(ctx, .{
        .flex_grow = 1,
        .height = args.header_height,
        .overflow = .hidden,
        .background = args.header_bg,
    }, &.{header_content});

    // ---- body --------------------------------------------------------
    // Virtualize to the visible window: only the rows in (and just around)
    // the viewport are materialized, with spacers preserving the scroll
    // extent. A column-resize drag then re-lays out a couple dozen rows,
    // not the whole preview.
    const row_h = @max(args.row_height, 1);
    var first: usize = 0;
    var last: usize = shown;
    if (s.view_h > 0 and shown > 0) {
        const total_h: f32 = @as(f32, @floatFromInt(shown)) * row_h;
        const start = std.math.clamp(s.scroll_y - row_h * 2, 0, total_h);
        const end = std.math.clamp(s.scroll_y + s.view_h + row_h * 2, 0, total_h);
        first = @min(@as(usize, @intFromFloat(start / row_h)), shown);
        last = @min(@as(usize, @intFromFloat(@ceil(end / row_h))), shown);
        if (last < first) last = first;
    }

    const rows = ctx.arena.alloc(element_mod.Element, last - first) catch return .{ .none = {} };
    const number_cells: []element_mod.Element = if (num_w > 0)
        (ctx.arena.alloc(element_mod.Element, last - first) catch return .{ .none = {} })
    else
        &.{};
    var ri: usize = first;
    while (ri < last) : (ri += 1) {
        const row = args.rows[ri];
        const selected_row = args.selected_row != null and args.selected_row.? == ri;
        const deleted = ri < args.deleted_rows.len and args.deleted_rows[ri];
        const is_new = ri < args.new_rows.len and args.new_rows[ri];
        const zebra = args.zebra_bg != 0 and @mod(ri, 2) == 1;
        const row_bg: u32 = if (selected_row)
            args.selected_bg
        else if (deleted)
            0x24EF4444
        else if (is_new)
            0x2410B981
        else if (zebra)
            args.zebra_bg
        else
            0;
        const cells = ctx.arena.alloc(element_mod.Element, args.columns.len) catch
            return .{ .none = {} };
        for (0..args.columns.len) |ci| {
            const cell: Cell = if (ci < row.len) row[ci] else null;
            const col_selected = args.selected_column != null and args.selected_column.? == ci;
            const dirty = isDirtyCell(args.dirty_cells, ri, ci);
            const cell_bg: u32 = if (dirty)
                0x2FF59E0B
            else if (selected_row)
                0
            else if (col_selected)
                args.selected_col_bg
            else
                0;
            var cell_el = cellBox(
                ctx,
                widths[ci],
                args.row_height,
                cell orelse "NULL",
                if (cell == null) args.dim_color else args.text_color,
                args.cell_font,
                args.cell_family,
                false,
                cell_bg,
                args.border_color,
            );
            if (args.editable or args.cell_dbl_id != 0) {
                if (args.sink) |sink| {
                    // The listener outlives this render's arena, so its
                    // context comes from the tree arena (same as the row /
                    // column selection contexts).
                    const c = sink.alloc(sink.ctx).create(CellDblCtx) catch return .{ .none = {} };
                    c.* = .{
                        .state = s,
                        .sink = sink,
                        .id = args.cell_dbl_id,
                        .row = ri,
                        .col = ci,
                        .editable = args.editable,
                    };
                    cell_el.rect.ondblclick = .{ .func = onCellDbl, .data = c };
                }
            }
            if (args.cell_context_id != 0) {
                if (args.sink) |sink| {
                    const cc = sink.alloc(sink.ctx).create(CellCtx) catch return .{ .none = {} };
                    cc.* = .{ .sink = sink, .id = args.cell_context_id, .row = ri, .col = ci };
                    cell_el.rect.oncontextmenu = .{ .func = postCellPoint, .data = cc };
                }
            }
            cells[ci] = cell_el;
        }
        var row_el = box(ctx, .{
            .height = args.row_height,
            .direction = .row,
            .flex_shrink = 0,
            .background = row_bg,
            .border = .{ .bottom = 1 },
            .border_color = args.border_color,
        }, cells);
        if (ri < args.on_row.len) {
            if (args.on_row[ri]) |handler| {
                row_el.rect.onclick = handler;
            }
        }
        rows[ri - first] = row_el;
        if (num_w > 0) {
            var num_el = rowNumberCell(
                ctx,
                num_w,
                args.row_height,
                ri,
                args,
                selected_row,
                deleted,
                is_new,
                zebra,
            );
            if (ri < args.on_row.len) {
                if (args.on_row[ri]) |handler| num_el.rect.onclick = handler;
            }
            number_cells[ri - first] = num_el;
        }
    }

    // ---- the inline editor, over the cell inside the scrolled content ---
    const editor_count: usize = if (s.edit_row >= 0 and s.edit_col >= 0 and
        s.edit_row < @as(i32, @intCast(shown)) and
        s.edit_col < @as(i32, @intCast(args.columns.len))) 1 else 0;
    const body_children = ctx.arena.alloc(
        element_mod.Element,
        rows.len + @as(usize, if (first > 0) 1 else 0) +
            @as(usize, if (last < shown) 1 else 0) + editor_count,
    ) catch return .{ .none = {} };
    var bn: usize = 0;
    if (first > 0) {
        body_children[bn] = box(ctx, .{
            .height = @as(f32, @floatFromInt(first)) * row_h,
            .flex_shrink = 0,
        }, &.{});
        bn += 1;
    }
    @memcpy(body_children[bn .. bn + rows.len], rows);
    bn += rows.len;
    if (last < shown) {
        body_children[bn] = box(ctx, .{
            .height = @as(f32, @floatFromInt(shown - last)) * row_h,
            .flex_shrink = 0,
        }, &.{});
        bn += 1;
    }
    if (editor_count == 1) {
        const row: usize = @intCast(s.edit_row);
        const col: usize = @intCast(s.edit_col);
        var left: f32 = 0;
        for (0..col) |i| left += widths[i];
        const props = cell_edit.EditorProps{
            .state = &s.field,
            .style = .{
                .position = .absolute,
                .left = left,
                .top = @as(f32, @floatFromInt(row)) * args.row_height,
                .width = @max(widths[col], 40),
                .height = args.row_height,
                .background = args.header_bg,
                .color = args.text_color,
                .font_size = args.cell_font,
                .font_family = args.cell_family,
                .border = .all(2),
                .border_color = 0xFF3B82F6,
                .border_radius = 3,
                .padding = .{ .left = 5, .right = 5, .top = 1, .bottom = 1 },
                .overflow = .hidden,
            },
        };
        var editor = ctx.componentProps("dg-cell-editor", props, cell_edit.renderEditor);
        if (editor == .component) {
            editor.component.key = std.fmt.allocPrint(
                ctx.arena,
                "dg-cell-editor-{d}",
                .{s.edit_seq},
            ) catch "dg-cell-editor";
        }
        body_children[bn] = editor;
        bn += 1;
    }

    const body_content = box(ctx, .{
        .position = .absolute,
        .left = -s.scroll_x,
        .top = -s.scroll_y,
        .width = content_w,
        // An absolute box with no height collapses to 0 for hit testing,
        // even though its rows paint at the scrolled offsets.
        .height = content_h,
        .direction = .column,
        .flex_shrink = 0,
    }, body_children);

    // The row-number gutter shares the vertical scroll but not the
    // horizontal one: it is a second, narrow viewport beside the body.
    var number_content: ?element_mod.Element = null;
    if (num_w > 0) {
        const n_children = ctx.arena.alloc(
            element_mod.Element,
            number_cells.len + @as(usize, if (first > 0) 1 else 0) +
                @as(usize, if (last < shown) 1 else 0),
        ) catch return .{ .none = {} };
        var nn: usize = 0;
        if (first > 0) {
            n_children[nn] = box(ctx, .{
                .height = @as(f32, @floatFromInt(first)) * row_h,
                .flex_shrink = 0,
            }, &.{});
            nn += 1;
        }
        @memcpy(n_children[nn .. nn + number_cells.len], number_cells);
        nn += number_cells.len;
        if (last < shown) {
            n_children[nn] = box(ctx, .{
                .height = @as(f32, @floatFromInt(shown - last)) * row_h,
                .flex_shrink = 0,
            }, &.{});
            nn += 1;
        }
        number_content = box(ctx, .{
            .position = .absolute,
            .left = 0,
            .top = -s.scroll_y,
            .width = num_w,
            .height = content_h,
            .direction = .column,
            .flex_shrink = 0,
        }, n_children[0..nn]);
    }
    var body_viewport = box(ctx, .{
        .flex_grow = 1,
        .overflow = .hidden,
    }, &.{body_content});
    body_viewport.rect.key = "dg-body";

    // ---- vertical bar ------------------------------------------------
    const vthumb_h = thumbLen(s.view_h, content_h);
    const vtrack_h = @max(s.view_h - vthumb_h, 0);
    const vtop = if (s.max_y > 0) vtrack_h * (s.scroll_y / s.max_y) else 0;
    var vthumb = box(ctx, .{
        .position = .absolute,
        .left = 1,
        .top = vtop,
        .width = @max(args.bar_size - 2, 2),
        .height = vthumb_h,
        .border_radius = 5,
        .background = args.thumb_color,
    }, &.{});
    vthumb.rect.onmousedown = .{ .func = onVThumbDown, .data = s };
    vthumb.rect.onmousemove = .{ .func = onDragMove, .data = s };
    vthumb.rect.onmouseup = .{ .func = onDragUp, .data = s };
    const vbar = box(ctx, .{
        .width = vbar_w,
        .flex_shrink = 0,
        .background = args.track_color,
        .overflow = .hidden,
        .direction = .column,
    }, if (vbar_w > 0) &.{vthumb} else &.{});

    // ---- horizontal bar ----------------------------------------------
    const hthumb_w = thumbLen(s.view_w, content_w);
    const htrack_w = @max(s.view_w - hthumb_w, 0);
    const hleft = if (s.max_x > 0) htrack_w * (s.scroll_x / s.max_x) else 0;
    var hthumb = box(ctx, .{
        .position = .absolute,
        .left = hleft,
        .top = 1,
        .width = hthumb_w,
        .height = @max(args.bar_size - 2, 2),
        .border_radius = 5,
        .background = args.thumb_color,
    }, &.{});
    hthumb.rect.onmousedown = .{ .func = onHThumbDown, .data = s };
    hthumb.rect.onmousemove = .{ .func = onDragMove, .data = s };
    hthumb.rect.onmouseup = .{ .func = onDragUp, .data = s };
    const hbar = box(ctx, .{
        .flex_grow = 1,
        .background = args.track_color,
        .overflow = .hidden,
    }, if (hbar_h > 0) &.{hthumb} else &.{});

    const header_spacer = box(ctx, .{ .width = vbar_w, .height = args.header_height, .flex_shrink = 0 }, &.{});
    var header_children: [3]element_mod.Element = undefined;
    var hc: usize = 0;
    if (num_w > 0) {
        header_children[hc] = rowNumberHeader(ctx, num_w, args.header_height, args);
        hc += 1;
    }
    header_children[hc] = header_viewport;
    hc += 1;
    header_children[hc] = header_spacer;
    hc += 1;
    const header_row = box(ctx, .{
        .height = args.header_height,
        .direction = .row,
        .flex_shrink = 0,
    }, header_children[0..hc]);

    const number_viewport = if (num_w > 0) box(ctx, .{
        .width = num_w,
        .flex_shrink = 0,
        .overflow = .hidden,
        .background = args.row_number_bg,
    }, &.{number_content.?}) else null;

    var body_children_row: [3]element_mod.Element = undefined;
    var bc: usize = 0;
    if (number_viewport) |nv| {
        body_children_row[bc] = nv;
        bc += 1;
    }
    body_children_row[bc] = body_viewport;
    bc += 1;
    body_children_row[bc] = vbar;
    bc += 1;
    const body_row = box(ctx, .{
        .flex_grow = 1,
        .direction = .row,
        .overflow = .hidden,
    }, body_children_row[0..bc]);

    var hbar_children: [3]element_mod.Element = undefined;
    var hr: usize = 0;
    if (num_w > 0) {
        hbar_children[hr] = box(ctx, .{ .width = num_w, .background = args.track_color, .flex_shrink = 0 }, &.{});
        hr += 1;
    }
    hbar_children[hr] = hbar;
    hr += 1;
    hbar_children[hr] = box(ctx, .{ .width = vbar_w, .background = args.track_color, .flex_shrink = 0 }, &.{});
    hr += 1;
    const hbar_row = box(ctx, .{
        .height = hbar_h,
        .direction = .row,
        .flex_shrink = 0,
    }, hbar_children[0..hr]);

    var style = args.style;
    if (style.flex_grow == 0 and style.height == null) style.flex_grow = 1;
    style.direction = .column;
    style.overflow = .hidden;

    const root_children: []const element_mod.Element = if (hbar_h > 0)
        &.{ header_row, body_row, hbar_row }
    else
        &.{ header_row, body_row };
    var root = box(ctx, style, root_children);
    root.rect.key = args.key;
    root.rect.onwheel = .{ .func = onWheel, .data = s };
    if (args.editable) root.rect.onkeydown = .{ .func = onRootKey, .data = s };
    return root;
}

// ----------------------------------------------------------------------
// TSX adapter
// ----------------------------------------------------------------------

const SelectCtx = struct {
    sink: u.Sink,
    id: u32,
    index: usize,
};

fn postIndex(p: *anyopaque, _: *zui.events.MouseEvent) void {
    const sc: *SelectCtx = @ptrCast(@alignCast(p));
    if (sc.id == 0) return;
    var buf: [32]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "{d}", .{sc.index}) catch return;
    sc.sink.postText(sc.sink.ctx, sc.id, msg);
}

/// The filter glyph also reports the pointer so the TSX column menu can
/// open at the header instead of at a guessed position.
const HeaderCtx = struct {
    sink: u.Sink,
    id: u32,
    index: usize,
};

fn postHeaderPoint(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const hc: *HeaderCtx = @ptrCast(@alignCast(p));
    if (hc.id == 0) return;
    var buf: [64]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "{d}\n{d:.1}\n{d:.1}", .{ hc.index, ev.x, ev.y }) catch return;
    hc.sink.postText(hc.sink.ctx, hc.id, msg);
}

fn handlerId(v: ?std.json.Value) u32 {
    const val = v orelse return 0;
    return switch (val) {
        .integer => |i| @intCast(i),
        .float => |f| @intFromFloat(f),
        else => 0,
    };
}

fn num(v: ?std.json.Value) ?f32 {
    const val = v orelse return null;
    return switch (val) {
        .integer => |i| @floatFromInt(i),
        .float => |f| @floatCast(f),
        else => null,
    };
}

/// Turn an array of row indices into a per-row flag array.
fn rowFlags(ctx: *zui.Context, v: ?std.json.Value, count: usize) []const bool {
    const out = ctx.arena.alloc(bool, count) catch return &.{};
    @memset(out, false);
    const val = v orelse return out;
    if (val != .array) return out;
    for (val.array.items) |item| {
        const n: usize = switch (item) {
            .integer => |i| if (i >= 0) @intCast(i) else continue,
            .float => |f| if (f >= 0) @intFromFloat(f) else continue,
            else => continue,
        };
        if (n < count) out[n] = true;
    }
    return out;
}

fn u32List(ctx: *zui.Context, v: ?std.json.Value) []const u32 {
    const val = v orelse return &.{};
    if (val != .array) return &.{};
    const out = ctx.arena.alloc(u32, val.array.items.len) catch return &.{};
    var n: usize = 0;
    for (val.array.items) |item| {
        switch (item) {
            .integer => |i| {
                if (i >= 0) {
                    out[n] = @intCast(i);
                    n += 1;
                }
            },
            .float => |f| {
                if (f >= 0) {
                    out[n] = @intFromFloat(f);
                    n += 1;
                }
            },
            else => {},
        }
    }
    return out[0..n];
}

pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    var columns: std.ArrayList(Column) = .empty;
    if (obj.get("columns")) |v| {
        if (v == .array) {
            for (v.array.items) |cv| {
                if (cv != .object) continue;
                const co = cv.object;
                const name = u.str(co, "name") orelse "";
                columns.append(ctx.arena, .{
                    .name = name,
                    .type = u.str(co, "type"),
                    .width = if (u.num(co, "width")) |w| w else 150,
                }) catch {};
            }
        }
    }

    var rows: std.ArrayList([]const Cell) = .empty;
    if (obj.get("rows")) |v| {
        if (v == .array) {
            for (v.array.items) |rv| {
                if (rv != .array) continue;
                const cells = ctx.arena.alloc(Cell, rv.array.items.len) catch continue;
                for (rv.array.items, 0..) |cell, i| {
                    cells[i] = switch (cell) {
                        .string => |s| s,
                        .null => null,
                        .integer => |n| std.fmt.allocPrint(ctx.arena, "{d}", .{n}) catch null,
                        .float => |f| std.fmt.allocPrint(ctx.arena, "{d}", .{f}) catch null,
                        .bool => |b| if (b) "true" else "false",
                        else => null,
                    };
                }
                rows.append(ctx.arena, cells) catch {};
            }
        }
    }

    const deleted_rows = rowFlags(ctx, obj.get("deletedRows"), rows.items.len);
    const new_rows = rowFlags(ctx, obj.get("newRows"), rows.items.len);
    const dirty_cells = u32List(ctx, obj.get("dirtyCells"));
    const row_id = handlerId(obj.get("onRowSelect"));
    const col_id = handlerId(obj.get("onColumnSelect"));
    const alloc = sink.alloc(sink.ctx);

    const row_handlers = ctx.arena.alloc(?element_mod.MouseListener, rows.items.len) catch
        return .{ .none = {} };
    for (row_handlers, 0..) |*slot, i| {
        slot.* = null;
        if (row_id == 0) continue;
        const sc = alloc.create(SelectCtx) catch continue;
        sc.* = .{ .sink = sink, .id = row_id, .index = i };
        slot.* = .{ .func = postIndex, .data = sc };
    }
    const col_handlers = ctx.arena.alloc(?element_mod.MouseListener, columns.items.len) catch
        return .{ .none = {} };
    for (col_handlers, 0..) |*slot, i| {
        slot.* = null;
        if (col_id == 0) continue;
        const sc = alloc.create(SelectCtx) catch continue;
        sc.* = .{ .sink = sink, .id = col_id, .index = i };
        slot.* = .{ .func = postIndex, .data = sc };
    }
    const sort_id = handlerId(obj.get("onSort"));
    const filter_id = handlerId(obj.get("onHeaderFilter"));
    const sort_handlers = ctx.arena.alloc(?element_mod.MouseListener, columns.items.len) catch
        return .{ .none = {} };
    const filter_handlers = ctx.arena.alloc(?element_mod.MouseListener, columns.items.len) catch
        return .{ .none = {} };
    for (sort_handlers, 0..) |*slot, i| {
        slot.* = null;
        if (sort_id == 0) continue;
        const sc = alloc.create(SelectCtx) catch continue;
        sc.* = .{ .sink = sink, .id = sort_id, .index = i };
        slot.* = .{ .func = postIndex, .data = sc };
    }
    for (filter_handlers, 0..) |*slot, i| {
        slot.* = null;
        if (filter_id == 0) continue;
        const hc = alloc.create(HeaderCtx) catch continue;
        hc.* = .{ .sink = sink, .id = filter_id, .index = i };
        slot.* = .{ .func = postHeaderPoint, .data = hc };
    }

    const selected_row: ?usize = if (num(obj.get("selectedRow"))) |n|
        (if (n >= 0) @intFromFloat(n) else null)
    else
        null;
    const selected_col: ?usize = if (num(obj.get("selectedColumn"))) |n|
        (if (n >= 0) @intFromFloat(n) else null)
    else
        null;

    return grid(ctx, .{
        .columns = columns.items,
        .rows = rows.items,
        .max_rows = if (u.num(obj, "maxRows")) |m| @intFromFloat(m) else 100,
        .row_height = if (u.num(obj, "rowHeight")) |h| h else 24,
        .header_height = if (u.num(obj, "headerHeight")) |h| h else 44,
        .bar_size = if (u.num(obj, "barSize")) |h| h else 10,
        .text_color = u.color(obj, "textColor", 0xFF1E2430),
        .dim_color = u.color(obj, "dimColor", 0xFF6A727F),
        .header_bg = u.color(obj, "headerBackground", 0xFFF1F3F7),
        .header_selected_bg = u.color(obj, "headerSelectedBackground", 0xFF3B82F6),
        .header_selected_text = u.color(obj, "headerSelectedTextColor", 0xFFFFFFFF),
        .zebra_bg = u.color(obj, "zebraBackground", 0xFFFAFBFC),
        .selected_bg = u.color(obj, "selectedBackground", 0xFFE8F0FE),
        .selected_col_bg = u.color(obj, "selectedColumnBackground", 0xFFF1F6FE),
        .border_color = u.color(obj, "borderColor", 0xFFE3E7ED),
        .track_color = u.color(obj, "trackColor", 0xFFF4F5F7),
        .thumb_color = u.color(obj, "thumbColor", 0x66000000),
        .cell_font = if (u.num(obj, "fontSize")) |f| f else 11.5,
        .cell_family = u.str(obj, "fontFamily"),
        .selected_row = selected_row,
        .selected_column = selected_col,
        .on_row = row_handlers,
        .on_col = col_handlers,
        .on_sort = sort_handlers,
        .on_filter = filter_handlers,
        .sort_column = if (num(obj.get("sortColumn"))) |c| @intFromFloat(c) else -1,
        .sort_desc = u.boolean(obj, "sortDesc"),
        .row_numbers = u.boolean(obj, "rowNumbers"),
        .row_number_width = if (u.num(obj, "rowNumberWidth")) |w| w else 34,
        .row_number_bg = u.color(obj, "rowNumberBackground", 0xFFF7F8FA),
        .cell_dbl_id = handlerId(obj.get("onCellDoubleClick")),
        .cell_context_id = handlerId(obj.get("onCellContext")),
        .editable = u.boolean(obj, "editable"),
        .cell_edit_id = handlerId(obj.get("onCellEdit")),
        .edit_tag = u.str(obj, "editTag"),
        .deleted_rows = deleted_rows,
        .new_rows = new_rows,
        .dirty_cells = dirty_cells,
        .scroll_to_row = if (u.num(obj, "scrollToRow")) |r| @intFromFloat(r) else -1,
        // Resizing is the default for the object data grid; an explicit
        // `resizable: false` opts out.
        .resizable = if (obj.get("resizable")) |v| switch (v) {
            .bool => |b| b,
            else => true,
        } else true,
        .sink = sink,
        .style = u.style(obj),
        .key = u.str(obj, "key"),
    });
}
