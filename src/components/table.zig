//! The data table: header row, body rows, zebra striping, truncation.
//!
//! TSX: `{ type: "Table", columns: [{ name, width?, grow? }], rows: [[
//! string | number | null, ...]], maxRows?, zebra?, resizable?, editable?,
//! onCellEdit? }` - the body scrolls; `null` cells paint "NULL" dimmer;
//! `maxRows` slices and reports the truncation. Native apps call `table`
//! with typed args; both paths share the same renderer.
//!
//! Column sizing: a `width` is a fixed basis, otherwise the column grows
//! (cell text never wraps - a table reads clipped, like a grid). With
//! `resizable`, the header cell borders become drag handles: the two
//! adjacent columns trade width, so the table layout stays stable.
//!
//! Editing: with `editable`, double-clicking a body cell puts a real text
//! input over the cell (selection, IME, clipboard and the caret are the
//! regular field). Enter or Tab commits, Escape cancels, and moving the
//! focus elsewhere commits. The committed value is posted through
//! `onCellEdit` as `{"row":r,"col":c,"value":"...","tag":"..."}` (`editTag`
//! is echoed from the frame the edit started in); the host owns the rows and
//! re-renders them after the callback.
//!
//! Only the rows inside the scroll viewport (plus a two-row overscan) are
//! built; spacers preserve the full scroll extent. Column-resize drags
//! therefore relayout a couple dozen rows instead of the whole preview.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const node_mod = zui.node;
const ui = zui.widgets;
const u = @import("ui.zig");
const field_mod = @import("field.zig");
const cell_edit = @import("cell_edit.zig");

/// Hard cap for the per-table width slots. Tables with more columns still
/// render; only the first `max_cols` get interactive resize handles.
const max_cols = 128;
const min_col_w = 40;

pub const Column = struct {
    name: []const u8,
    /// Fixed width in px (grows instead when null).
    width: ?f32 = null,
    /// Grow factor when no fixed width (1 splits evenly).
    grow: f32 = 1,
};

/// A row of cells; `null` is SQL NULL (rendered dimmer, as the studio
/// grid does).
pub const Cell = ?[]const u8;

/// Native commit callback: the owner updates its row store and re-renders.
pub const CellEdit = cell_edit.Native;

pub const Args = struct {
    columns: []const Column,
    rows: []const []const Cell,
    /// Rows beyond this are dropped, with a truncation note appended.
    max_rows: usize = 100,
    zebra: bool = true,
    /// Row height; the inline editor and hit-testing use the same value.
    row_height: f32 = 24,
    /// Header borders drag to trade width between adjacent columns.
    resizable: bool = false,
    /// Drag-select cell text and copy it from the right-click menu (the
    /// query-result grid). Editable tables keep their cell editor instead.
    selectable: bool = false,
    /// Identity of the row payload (the committed JSON array's address).
    /// A new value clears a selection pointing at the previous rows.
    data_id: usize = 0,
    /// Double-click a body cell to edit it in place.
    editable: bool = false,
    /// Native commit hook (the TSX path uses `sink` + `cell_edit_id`).
    on_cell_edit: ?CellEdit = null,
    /// Registry plumbing: the TSX event handler for `onCellEdit`.
    sink: ?u.Sink = null,
    cell_edit_id: u32 = 0,
    /// Opaque context echoed with a commit (MyTable sends the tab id, so a
    /// commit that lands after a tab switch still finds its own row store).
    edit_tag: ?[]const u8 = null,
    style: element_mod.Style = .{},
    text_color: u32 = 0xFF1E2430,
    dim_color: u32 = 0xFF6A727F,
    header_bg: u32 = 0xFFF1F3F7,
    zebra_bg: u32 = 0xFFFAFBFC,
    border_color: u32 = 0xFFE3E7ED,
    cell_font: f32 = 11,
    /// Cell font family (null = the system default).
    cell_family: ?[]const u8 = null,
};

const ResizeHandle = struct {
    state: *State,
    col: usize,
};

const State = struct {
    alloc: std.mem.Allocator = undefined,
    inited: bool = false,

    // --- column widths (set on the first drag, then persisted) ---------
    widths: [max_cols]f32 = @splat(0),
    /// The previous frame's actual header widths (flex columns have no
    /// explicit width, so the drag starts from what was laid out).
    visual: [max_cols]f32 = @splat(0),
    visual_count: usize = 0,
    width_count: usize = 0,
    sized: bool = false,
    sig: u64 = 0,
    drag_col: i32 = -1,
    drag_start_x: f32 = 0,
    drag_left: f32 = 0,
    drag_right: f32 = 0,
    handles: [max_cols]ResizeHandle = undefined,

    // --- hit testing ---------------------------------------------------
    body_x: f32 = 0,
    body_y: f32 = 0,
    scroll_y: f32 = 0,
    view_h: f32 = 0,
    shown: usize = 0,
    row_height: f32 = 24,
    dim_color: u32 = 0,

    // --- cell text selection (query-result grids) ----------------------
    /// Anchor / focus cell of the drag selection (-1 = none), and the
    /// `widgets.click_generation` it belongs to (a later press elsewhere
    /// invalidates it without any cleanup).
    sel_anchor_row: i32 = -1,
    sel_anchor_col: i32 = -1,
    sel_focus_row: i32 = -1,
    sel_focus_col: i32 = -1,
    sel_gen: u32 = 0,
    /// The press landed inside an existing selection: a plain click (no
    /// drag) clears it instead of leaving the old highlight up.
    sel_click_clear: bool = false,
    sel_dragged: bool = false,
    /// Between the left press and its release: only then do pointer moves
    /// extend the range (plain cursor moves carry `button = .left` too).
    sel_dragging: bool = false,
    data_id: usize = 0,
    /// The selected cells as TSV; rebuilt each frame the selection is live,
    /// so the right-click 复制 menu item reads the current rows.
    copy_buf: std.ArrayList(u8) = .empty,

    // --- inline editor -------------------------------------------------
    field: field_mod.State = undefined,
    field_ready: bool = false,
    edit_row: i32 = -1,
    edit_col: i32 = -1,
    edit_seq: u32 = 0,
    edit_was_focused: bool = false,
    sink: ?u.Sink = null,
    cell_edit_id: u32 = 0,
    native_edit: ?CellEdit = null,
    /// The current render's tag, and the tag captured when this edit began.
    current_tag: [64]u8 = undefined,
    current_tag_len: usize = 0,
    edit_tag: [64]u8 = undefined,
    edit_tag_len: usize = 0,
};

/// Native entry point.
pub fn table(ctx: *zui.Context, args: Args) element_mod.Element {
    return ctx.componentProps("table", args, render);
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

/// The live inline editor component. Its key carries `edit_seq`, so a new
/// cell edit gets a fresh node (and therefore a fresh autofocus claim).
fn findEditor(n: *node_mod.Node) ?*node_mod.Node {
    if (n.key) |k| {
        if (std.mem.startsWith(u8, k, "table-cell-editor")) return n;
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

fn firstText(n: *node_mod.Node) ?*node_mod.Node {
    if (n.kind == .text) return n;
    if (n.child) |c| if (firstText(c)) |hit| return hit;
    for (n.children.items) |c| if (firstText(c)) |hit| return hit;
    return null;
}

fn columnsSig(args: Args) u64 {
    var h: u64 = 1469598103934665603;
    for (args.columns) |col| {
        for (col.name) |b| {
            h = (h ^ b) *% 1099511628211;
        }
        h = (h ^ @as(u64, @as(u32, @bitCast(col.width orelse 0)))) *% 1099511628211;
        h = (h ^ @as(u64, @as(u32, @bitCast(col.grow)))) *% 1099511628211;
    }
    return h;
}

fn initState(s: *State, alloc: std.mem.Allocator) void {
    if (s.inited) return;
    s.inited = true;
    s.alloc = alloc;
}

/// The text buffer is only allocated on the first edit: read-only tables
/// (the metadata grids, a result with editing off) pay nothing.
fn ensureField(s: *State) void {
    if (s.field_ready) return;
    s.field_ready = true;
    s.field = field_mod.State.init(s.alloc);
    s.field.hooks.ctx = s;
    s.field.hooks.on_submit = editSubmitted;
    s.field.multiline = false;
}

fn visualWidth(s: *State, args: Args, i: usize) f32 {
    if (s.sized and i < s.width_count and s.widths[i] > 0) return s.widths[i];
    if (i < s.visual_count and s.visual[i] > 0) return s.visual[i];
    return @max(args.columns[i].width orelse 110, min_col_w);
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
    postEdit(s, row, col, value);
}

fn cancelEdit(s: *State) void {
    s.edit_row = -1;
    s.edit_col = -1;
    s.edit_was_focused = false;
}

fn beginEdit(s: *State, row: usize, col: usize, value: []const u8) void {
    // Double-clicking the cell that is already being edited commits it and
    // closes the editor (the click itself has already blurred it).
    if (s.edit_row == @as(i32, @intCast(row)) and s.edit_col == @as(i32, @intCast(col))) {
        commitEdit(s);
        return;
    }
    // A double-click on another cell while one editor is open commits the
    // previous value first.
    if (s.edit_row >= 0) commitEdit(s);
    ensureField(s);
    s.edit_seq +%= 1;
    s.field.adopt(value);
    s.field.selectAll();
    s.field.typing_run = false;
    s.edit_row = @intCast(row);
    s.edit_col = @intCast(col);
    s.edit_was_focused = false;
    // Remember the tab/context from the frame the edit started in: a tab
    // switch before Enter must not apply the value to the new tab.
    s.edit_tag_len = s.current_tag_len;
    @memcpy(s.edit_tag[0..s.edit_tag_len], s.current_tag[0..s.current_tag_len]);
}

// --- commit delivery ------------------------------------------------------

fn postEdit(s: *State, row: usize, col: usize, value: []const u8) void {
    cell_edit.post(
        s.alloc,
        s.sink,
        s.cell_edit_id,
        s.native_edit,
        row,
        col,
        value,
        s.edit_tag[0..s.edit_tag_len],
    );
}

// --- cell geometry / resize ----------------------------------------------

fn onResizeDown(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const h: *ResizeHandle = @ptrCast(@alignCast(p));
    const s = h.state;
    if (h.col + 1 >= s.width_count) return;
    if (!s.sized) {
        for (0..s.width_count) |i| {
            s.widths[i] = if (i < s.visual_count and s.visual[i] > 0) s.visual[i] else 110;
            if (s.widths[i] < min_col_w) s.widths[i] = min_col_w;
        }
        s.sized = true;
    }
    s.drag_col = @intCast(h.col);
    s.drag_start_x = ev.x;
    s.drag_left = s.widths[h.col];
    s.drag_right = s.widths[h.col + 1];
}

fn onResizeMove(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const h: *ResizeHandle = @ptrCast(@alignCast(p));
    const s = h.state;
    if (s.drag_col != @as(i32, @intCast(h.col))) return;
    var dx = ev.x - s.drag_start_x;
    // The two columns trade width: neither may drop below the minimum, so
    // dragging a border never changes the table's total width. Two columns
    // already narrower than the minimum cannot trade (no valid dx range).
    const lo = min_col_w - s.drag_left;
    const hi = s.drag_right - min_col_w;
    if (lo > hi) return;
    dx = std.math.clamp(dx, lo, hi);
    s.widths[h.col] = s.drag_left + dx;
    s.widths[h.col + 1] = s.drag_right - dx;
}

fn onResizeUp(p: *anyopaque, _: *zui.events.MouseEvent) void {
    const h: *ResizeHandle = @ptrCast(@alignCast(p));
    h.state.drag_col = -1;
}

// --- inline editor -------------------------------------------------------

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

fn onBodyDbl(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const s: *State = @ptrCast(@alignCast(p));
    if (s.row_height <= 0) return;
    const ly = ev.y - s.body_y + s.scroll_y;
    if (ly < 0) return;
    const row: usize = @intFromFloat(ly / s.row_height);
    if (row >= s.shown) return;
    const lx = ev.x - s.body_x;
    if (lx < 0) return;

    var acc: f32 = 0;
    var col: usize = 0;
    var found = false;
    while (col < s.width_count) : (col += 1) {
        const w = if (s.sized and col < s.width_count and s.widths[col] > 0)
            s.widths[col]
        else if (col < s.visual_count and s.visual[col] > 0)
            s.visual[col]
        else
            110;
        if (lx < acc + w) {
            found = true;
            break;
        }
        acc += w;
    }
    if (!found) return;

    // The clicked text node is still in the retained tree: read the current
    // value from it (the render-time rows slice is not safe after the frame).
    var value: []const u8 = "";
    if (ev.target) |raw| {
        const n: *node_mod.Node = @ptrCast(@alignCast(@constCast(raw)));
        if (firstText(n)) |t| {
            const text = t.text orelse "";
            // The table paints NULL dimmer; editing a NULL starts empty.
            if (t.style.color == s.dim_color and std.mem.eql(u8, text, "NULL")) {
                value = "";
            } else {
                value = text;
            }
        }
    }
    beginEdit(s, row, col, value);
}

// --- cell text selection --------------------------------------------------

const CellPos = struct { row: usize, col: usize };

const CellRange = struct { r0: i32, r1: i32, c0: i32, c1: i32 };

fn clearCellSelection(s: *State) void {
    s.sel_anchor_row = -1;
    s.sel_anchor_col = -1;
    s.sel_focus_row = -1;
    s.sel_focus_col = -1;
    s.sel_click_clear = false;
    s.sel_dragged = false;
    s.sel_dragging = false;
}

/// A selection paints only while it owns the current click generation: a
/// later press anywhere (another cell, the editor, an outside control)
/// invalidates it like the editor's text selection.
fn cellSelectionActive(s: *const State) bool {
    return s.sel_anchor_row >= 0 and s.sel_focus_row >= 0 and s.sel_gen == ui.click_generation;
}

fn cellSelectionRange(s: *const State) CellRange {
    return .{
        .r0 = @min(s.sel_anchor_row, s.sel_focus_row),
        .r1 = @max(s.sel_anchor_row, s.sel_focus_row),
        .c0 = @min(s.sel_anchor_col, s.sel_focus_col),
        .c1 = @max(s.sel_anchor_col, s.sel_focus_col),
    };
}

fn columnWidthAt(s: *const State, col: usize) f32 {
    if (s.sized and col < s.width_count and s.widths[col] > 0) return s.widths[col];
    if (col < s.visual_count and s.visual[col] > 0) return s.visual[col];
    return 110;
}

/// The cell under the pointer, in body content coordinates. Null outside the
/// rows / columns.
fn cellAt(s: *const State, x: f32, y: f32) ?CellPos {
    if (s.shown == 0 or s.width_count == 0 or s.row_height <= 0) return null;
    if (y < s.body_y or y >= s.body_y + s.view_h) return null;
    const ly = y - s.body_y + s.scroll_y;
    if (ly < 0) return null;
    const row: usize = @intFromFloat(ly / s.row_height);
    if (row >= s.shown) return null;
    const lx = x - s.body_x;
    if (lx < 0) return null;
    var acc: f32 = 0;
    var col: usize = 0;
    while (col < s.width_count) : (col += 1) {
        if (lx < acc + columnWidthAt(s, col)) return .{ .row = row, .col = col };
        acc += columnWidthAt(s, col);
    }
    return null;
}

/// The drag variant: the pointer may leave the body, the focus clamps to the
/// nearest row / column.
fn cellClamped(s: *const State, x: f32, y: f32) ?CellPos {
    if (s.shown == 0 or s.width_count == 0 or s.row_height <= 0) return null;
    const ly = @max(y - s.body_y + s.scroll_y, 0);
    var row: usize = @intFromFloat(ly / s.row_height);
    if (row >= s.shown) row = s.shown - 1;
    var col: usize = 0;
    const lx = x - s.body_x;
    if (lx >= 0) {
        var acc: f32 = 0;
        while (col + 1 < s.width_count and lx >= acc + columnWidthAt(s, col)) : (col += 1) {
            acc += columnWidthAt(s, col);
        }
    }
    return .{ .row = row, .col = col };
}

fn onCellDown(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const s: *State = @ptrCast(@alignCast(p));
    if (ev.button != .left) return;
    const hit = cellAt(s, ev.x, ev.y) orelse {
        clearCellSelection(s);
        return;
    };
    // A press inside the current selection may be a plain click (clear) or
    // the start of a new drag: decide on the release / the first move.
    const inside = cellSelectionActive(s) and blk: {
        const b = cellSelectionRange(s);
        const r: i32 = @intCast(hit.row);
        const c: i32 = @intCast(hit.col);
        break :blk r >= b.r0 and r <= b.r1 and c >= b.c0 and c <= b.c1;
    };
    s.sel_click_clear = inside;
    s.sel_dragged = false;
    s.sel_dragging = true;
    s.sel_anchor_row = @intCast(hit.row);
    s.sel_anchor_col = @intCast(hit.col);
    s.sel_focus_row = s.sel_anchor_row;
    s.sel_focus_col = s.sel_anchor_col;
    // App dictates the press's default action (focus) *after* the mousedown
    // dispatch: it bumps `click_generation` once more, so store the post-bump
    // value or the drag would be stale from its very first move.
    s.sel_gen = ui.click_generation +% 1;
}

fn onCellMove(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const s: *State = @ptrCast(@alignCast(p));
    // Only a held press extends the range: after the release a plain cursor
    // move (still flagged button = .left by the dispatcher) must not grow it.
    if (!s.sel_dragging) return;
    if (ev.button != .left) return;
    if (s.sel_anchor_row < 0 or s.sel_gen != ui.click_generation) return;
    const hit = cellClamped(s, ev.x, ev.y) orelse return;
    if (@as(i32, @intCast(hit.row)) != s.sel_anchor_row or
        @as(i32, @intCast(hit.col)) != s.sel_anchor_col)
    {
        s.sel_dragged = true;
    }
    s.sel_focus_row = @intCast(hit.row);
    s.sel_focus_col = @intCast(hit.col);
}

fn onCellUp(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const s: *State = @ptrCast(@alignCast(p));
    if (s.sel_dragging) onCellMove(p, ev);
    s.sel_dragging = false;
    // A click on an already-selected cell clears the highlight; a drag that
    // moved to another cell keeps the new range.
    if (s.sel_click_clear and !s.sel_dragged) clearCellSelection(s);
    s.sel_click_clear = false;
}

/// Right press: keep the selection when the cell is inside it; otherwise
/// select the pressed cell. The menu copies the TSV snapshot rebuilt by the
/// next frame (a frame always paints the menu before it can be clicked).
fn onCellContext(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const s: *State = @ptrCast(@alignCast(p));
    if (ev.button != .right) return;
    const hit = cellAt(s, ev.x, ev.y) orelse return;
    // A right press does not bump click_generation, so the selection made
    // by the previous left press is still current.
    const fresh = s.sel_anchor_row >= 0 and s.sel_focus_row >= 0 and
        s.sel_gen == ui.click_generation;
    const in_sel = fresh and blk: {
        const b = cellSelectionRange(s);
        const r: i32 = @intCast(hit.row);
        const c: i32 = @intCast(hit.col);
        break :blk r >= b.r0 and r <= b.r1 and c >= b.c0 and c <= b.c1;
    };
    if (!in_sel) {
        s.sel_anchor_row = @intCast(hit.row);
        s.sel_anchor_col = @intCast(hit.col);
        s.sel_focus_row = s.sel_anchor_row;
        s.sel_focus_col = s.sel_anchor_col;
    }
    s.sel_gen = ui.click_generation;
    ui.openContextMenu(ev.x, ev.y, &.{
        .{ .label = "复制", .handler = .{ .func = menuCopyCells, .data = s } },
        .{ .label = "全选", .handler = .{ .func = menuSelectAllCells, .data = s } },
    });
}

fn menuCopyCells(p: *anyopaque) void {
    const s: *State = @ptrCast(@alignCast(p));
    // The menu pick is itself a press (it bumps click_generation): copy the
    // TSV rebuilt by the frame that painted the menu, then keep the
    // highlight alive so the user sees what was copied.
    if (s.sel_anchor_row < 0 or s.sel_focus_row < 0) return;
    if (s.copy_buf.items.len > 0) _ = zui.skia.clipboardSetText(s.copy_buf.items);
    s.sel_gen = ui.click_generation;
}

fn menuSelectAllCells(p: *anyopaque) void {
    const s: *State = @ptrCast(@alignCast(p));
    if (s.shown == 0 or s.width_count == 0) return;
    s.sel_anchor_row = 0;
    s.sel_anchor_col = 0;
    s.sel_focus_row = @intCast(s.shown - 1);
    s.sel_focus_col = @intCast(s.width_count - 1);
    s.sel_gen = ui.click_generation;
}

/// The selected cells as TSV. Rebuilt every frame the selection is live, so
/// the copy menu item always reads the rows currently on screen (a refreshed
/// page cannot leave a stale clipboard behind).
fn rebuildCopyBuffer(s: *State, args: Args) void {
    // Keep the previous snapshot when the selection is stale: the menu
    // pick's press invalidates it one frame before the handler copies it.
    if (!args.selectable or !cellSelectionActive(s)) return;
    if (args.columns.len == 0) return;
    s.copy_buf.clearRetainingCapacity();
    const b = cellSelectionRange(s);
    if (b.r0 < 0 or b.c0 < 0) return;
    const max_row: i32 = @intCast(@min(args.rows.len, args.max_rows));
    if (b.r0 >= max_row) return;
    const r1: usize = @intCast(@min(b.r1, max_row - 1));
    const c1: usize = @intCast(@min(b.c1, @as(i32, @intCast(args.columns.len)) - 1));
    const r0: usize = @intCast(b.r0);
    const c0: usize = @intCast(b.c0);
    var r = r0;
    while (r <= r1) : (r += 1) {
        if (r > r0) s.copy_buf.append(s.alloc, '\n') catch return;
        var c = c0;
        while (c <= c1) : (c += 1) {
            if (c > c0) s.copy_buf.append(s.alloc, '\t') catch return;
            const row = args.rows[r];
            if (c >= row.len) continue;
            if (row[c]) |text| s.copy_buf.appendSlice(s.alloc, text) catch return;
        }
        if (s.copy_buf.items.len > 4 * 1024 * 1024) return;
    }
}

/// The UTF-16 length of `text` (the selection range's units, matching the
/// paragraph's glyph indexing).
fn utf16Length(text: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        const len: usize = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        const cp: u21 = if (i + len <= text.len)
            (std.unicode.utf8Decode(text[i..][0..len]) catch @as(u21, text[i]))
        else
            @as(u21, text[i]);
        n += if (cp > 0xFFFF) 2 else 1;
        i += len;
    }
    return n;
}

// --- rendering -----------------------------------------------------------

/// An empty fixed-height flex item: the virtualized rows' off-screen space.
fn spacer(height: f32) element_mod.Element {
    return .{ .rect = .{
        .style = .{ .height = height, .flex_shrink = 0 },
        .children = &.{},
    } };
}

fn cellStyle(args: Args, basis: f32, grow: f32) element_mod.Style {
    return .{
        .flex_grow = grow,
        .flex_basis = basis,
        .flex_shrink = 0,
        .color = args.text_color,
        .font_size = args.cell_font,
        .font_family = args.cell_family,
        .height = args.row_height,
        .padding = .{ .left = 10, .right = 10 },
        .no_wrap = true,
        // A cell reads clipped, like a grid: long values must not paint
        // into the neighbouring column.
        .overflow = .hidden,
    };
}

/// A cell is a clipping box around the text: the Skia text paint ignores
/// the node's layout width, so only a container with `overflow: hidden`
/// stops a long UUID from running into the next column.
fn cellElement(
    ctx: *zui.Context,
    args: Args,
    box: element_mod.Style,
    content: []const u8,
    color: u32,
    bold: bool,
    extras: []const element_mod.Element,
    selected: bool,
) element_mod.Element {
    var style = box;
    style.direction = .row;
    style.align_items = .center;
    style.overflow = .hidden;
    const text_style: element_mod.Style = .{
        .color = color,
        .font_size = args.cell_font,
        .font_family = args.cell_family,
        .font_weight = if (bold) .bold else .normal,
        .no_wrap = true,
        .max_lines = 1,
        // A selected cell paints its whole label white on the selection
        // highlight (the editor's selected-run look).
        .selection = if (selected) .{ .start = 0, .end = utf16Length(content) } else null,
    };
    const children = ctx.arena.alloc(element_mod.Element, 1 + extras.len) catch
        return .{ .none = {} };
    children[0] = ui.text(text_style, content);
    @memcpy(children[1..], extras);
    return .{ .rect = .{ .style = style, .children = children } };
}

const HandleSide = enum { left, right };

fn resizeHandle(
    ctx: *zui.Context,
    s: *State,
    col: usize,
    side: HandleSide,
) element_mod.Element {
    s.handles[col] = .{ .state = s, .col = col };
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
    return ui.rect(ctx, .{
        .style = style,
        .cursor = .hresize,
        .onmousedown = .{ .func = onResizeDown, .data = &s.handles[col] },
        .onmousemove = .{ .func = onResizeMove, .data = &s.handles[col] },
        .onmouseup = .{ .func = onResizeUp, .data = &s.handles[col] },
    });
}

fn render(ctx: *zui.Context, args: Args) element_mod.Element {
    const st = ctx.useState(State, .{});
    const s = st.ptr;
    initState(s, ctx.node.allocator);

    s.sink = args.sink;
    s.cell_edit_id = args.cell_edit_id;
    s.native_edit = args.on_cell_edit;
    s.dim_color = args.dim_color;
    s.row_height = args.row_height;
    const tag = args.edit_tag orelse "";
    s.current_tag_len = @min(tag.len, s.current_tag.len);
    @memcpy(s.current_tag[0..s.current_tag_len], tag[0..s.current_tag_len]);

    // Columns changing (a different query / table in the same component)
    // invalidates the manual widths; a resize in progress is cancelled.
    const sig = columnsSig(args);
    if (sig != s.sig) {
        s.sig = sig;
        s.sized = false;
        s.width_count = @min(args.columns.len, max_cols);
        s.drag_col = -1;
        cancelEdit(s);
    }

    // The previous frame's measurements: flex columns have no explicit
    // width, so the drag and the dblclick hit test use the laid-out widths.
    if (findKey(ctx.node, "table-header")) |hdr| {
        s.visual_count = @min(hdr.children.items.len, max_cols);
        for (0..s.visual_count) |i| s.visual[i] = hdr.children.items[i].layout.w;
    }
    if (findKey(ctx.node, "table-body")) |body| {
        s.body_x = body.layout.x;
        s.body_y = body.layout.y;
        s.view_h = body.layout.h;
        s.scroll_y = if (body.scroll) |sc| sc.offset else 0;
    }

    // Commit when focus leaves the inline editor (tab, a click on another
    // cell, an outside control, ...).
    if (s.edit_row >= 0) {
        if (findEditor(ctx.node)) |ed| {
            if (subtreeFocused(ed)) {
                s.edit_was_focused = true;
            } else if (s.edit_was_focused) {
                commitEdit(s);
            }
        } else {
            // The editor appears this frame; the autofocus claim runs after
            // layout, so treat it as focused from the next frame on.
            s.edit_was_focused = true;
        }
    }

    const shown = @min(args.rows.len, args.max_rows);
    s.shown = shown;
    s.width_count = @min(args.columns.len, max_cols);

    // A different committed rows payload invalidates the selection (and the
    // copied TSV): the old cells no longer describe what is on screen.
    if (args.selectable and args.data_id != 0 and s.data_id != args.data_id) {
        clearCellSelection(s);
    }
    s.data_id = args.data_id;
    const sel_on = args.selectable and cellSelectionActive(s);
    const sel_range = cellSelectionRange(s);
    rebuildCopyBuffer(s, args);

    if (s.edit_row >= 0 and (s.edit_row >= @as(i32, @intCast(shown)) or s.edit_col < 0 or
        s.edit_col >= @as(i32, @intCast(args.columns.len))))
    {
        cancelEdit(s);
    }

    // ---- header ----------------------------------------------------------
    const header_cells = ctx.arena.alloc(element_mod.Element, args.columns.len) catch
        return .{ .none = {} };
    for (args.columns, 0..) |col, i| {
        const sized = s.sized and i < s.width_count and s.widths[i] > 0;
        const basis = if (sized) s.widths[i] else (col.width orelse 110);
        const grow = if (sized) 0 else if (col.width == null) col.grow else 0;
        var extras: [2]element_mod.Element = undefined;
        var extra_n: usize = 0;
        if (args.resizable) {
            // Both sides of the visible separator offer the resize cursor:
            // this cell's left padding targets the previous boundary, its
            // right padding the next one.
            if (i > 0 and i - 1 < max_cols) {
                extras[extra_n] = resizeHandle(ctx, s, i - 1, .left);
                extra_n += 1;
            }
            if (i + 1 < args.columns.len and i + 1 < max_cols) {
                extras[extra_n] = resizeHandle(ctx, s, i, .right);
                extra_n += 1;
            }
        }
        header_cells[i] = cellElement(
            ctx,
            args,
            cellStyle(args, basis, grow),
            col.name,
            args.dim_color,
            true,
            extras[0..extra_n],
            false,
        );
    }

    // ---- body ------------------------------------------------------------
    // Only the rows intersecting the scroll viewport are materialized (plus
    // two rows of overscan); spacers above and below keep the scroll extent
    // and the row geometry exact. Column-resize drags therefore rebuild a
    // couple dozen rows instead of a couple hundred, which keeps them
    // smooth on the result grid.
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

    const body_count = (last - first) +
        @as(usize, if (first > 0) 1 else 0) +
        @as(usize, if (last < shown) 1 else 0) +
        @as(usize, if (args.rows.len > args.max_rows) 1 else 0) +
        1;
    const body = ctx.arena.alloc(element_mod.Element, body_count) catch return .{ .none = {} };

    var n: usize = 0;
    if (first > 0) {
        body[n] = spacer(@as(f32, @floatFromInt(first)) * row_h);
        n += 1;
    }
    var ri: usize = first;
    while (ri < last) : (ri += 1) {
        const row = args.rows[ri];
        const cells = ctx.arena.alloc(element_mod.Element, args.columns.len) catch
            return .{ .none = {} };
        for (args.columns, 0..) |col, ci| {
            const cell = if (ci < row.len) row[ci] else null;
            const sized = s.sized and ci < s.width_count and s.widths[ci] > 0;
            const basis = if (sized) s.widths[ci] else (col.width orelse 110);
            const grow = if (sized) 0 else if (col.width == null) col.grow else 0;
            const r: i32 = @intCast(ri);
            const c: i32 = @intCast(ci);
            const selected = sel_on and r >= sel_range.r0 and r <= sel_range.r1 and
                c >= sel_range.c0 and c <= sel_range.c1;
            if (cell == null) {
                cells[ci] = cellElement(
                    ctx,
                    args,
                    cellStyle(args, basis, grow),
                    "NULL",
                    args.dim_color,
                    false,
                    &.{},
                    selected,
                );
            } else {
                cells[ci] = cellElement(
                    ctx,
                    args,
                    cellStyle(args, basis, grow),
                    cell.?,
                    args.text_color,
                    false,
                    &.{},
                    selected,
                );
            }
        }
        var row_bg: u32 = 0;
        if (args.zebra and @mod(ri, 2) == 1) row_bg = args.zebra_bg;
        body[n] = .{ .rect = .{
            .style = .{
                .direction = .row,
                .background = row_bg,
                .border = .{ .bottom = 1 },
                .border_color = args.border_color,
                .flex_shrink = 0,
            },
            .children = cells,
        } };
        n += 1;
    }
    if (last < shown) {
        body[n] = spacer(@as(f32, @floatFromInt(shown - last)) * row_h);
        n += 1;
    }
    if (args.rows.len > args.max_rows) {
        body[n] = ui.text(.{
            .color = 0xFFB45309,
            .font_size = 11,
            .padding = .{ .left = 12, .top = 6, .bottom = 4 },
        }, std.fmt.allocPrint(ctx.arena, "已截断：仅显示前 {d} 行", .{args.max_rows}) catch "");
        n += 1;
    }

    // ---- the inline editor, painted over the cell inside the scroller ---
    if (s.edit_row >= 0 and s.edit_col >= 0) {
        const row: usize = @intCast(s.edit_row);
        const col: usize = @intCast(s.edit_col);
        var left: f32 = 0;
        for (0..col) |i| left += visualWidth(s, args, i);
        const props = cell_edit.EditorProps{
            .state = &s.field,
            .style = .{
                .position = .absolute,
                .left = left,
                .top = @as(f32, @floatFromInt(row)) * args.row_height,
                .width = @max(visualWidth(s, args, col), 40),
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
        var editor = ctx.componentProps("table-cell-editor", props, cell_edit.renderEditor);
        if (editor == .component) {
            editor.component.key = std.fmt.allocPrint(
                ctx.arena,
                "table-cell-editor-{d}",
                .{s.edit_seq},
            ) catch "table-cell-editor";
        }
        body[n] = editor;
        n += 1;
    }

    var style = args.style;
    if (style.flex_grow == 0 and style.height == null) style.flex_grow = 1;
    style.direction = .column;
    style.overflow = .hidden;

    const header_row = ui.rect(ctx, .{
        .key = "table-header",
        .style = .{
            .direction = .row,
            .background = args.header_bg,
            .border = .{ .bottom = 1 },
            .border_color = args.border_color,
            .flex_shrink = 0,
        },
        .children = header_cells,
    });

    const body_viewport = ui.rect(ctx, .{
        .key = "table-body",
        .style = .{
            .flex_grow = 1,
            .scroll = .{ .pin = .top, .anchor = 0 },
            .direction = .column,
            .overflow = .hidden,
        },
        // The body does not take the focus by itself: a single click on a
        // result cell should not pull the keyboard out of the SQL editor.
        // The inline editor claims it on the double-click that opens it.
        .ondblclick = if (args.editable) .{ .func = onBodyDbl, .data = s } else null,
        // Cell text selection (the read-only result grid): a drag marks a
        // cell range, the right-click menu copies it as TSV.
        .onmousedown = if (args.selectable) .{ .func = onCellDown, .data = s } else null,
        .onmousemove = if (args.selectable) .{ .func = onCellMove, .data = s } else null,
        .onmouseup = if (args.selectable) .{ .func = onCellUp, .data = s } else null,
        .oncontextmenu = if (args.selectable) .{ .func = onCellContext, .data = s } else null,
        // The result grid reads like text: the I-beam advertises the drag.
        .cursor = if (args.selectable) .ibeam else null,
        .children = body[0..n],
    });

    return ui.rect(ctx, .{
        .style = style,
        .onkeydown = if (args.editable) .{ .func = onRootKey, .data = s } else null,
        .children = &.{ header_row, body_viewport },
    });
}

// --- the registry entry ---------------------------------------------------

fn handlerId(v: ?std.json.Value) u32 {
    const val = v orelse return 0;
    return switch (val) {
        .integer => |i| @intCast(i),
        .float => |f| @intFromFloat(f),
        else => 0,
    };
}

/// `{ type: "Table", columns, rows, maxRows?, zebra?, resizable?, editable?,
/// onCellEdit?, ... }`.
pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    var columns: std.ArrayList(Column) = .empty;
    if (obj.get("columns")) |v| {
        if (v == .array) {
            for (v.array.items) |c| {
                if (c != .object) continue;
                const o = c.object;
                columns.append(ctx.arena, .{
                    .name = u.str(o, "name") orelse "",
                    .width = u.num(o, "width"),
                    .grow = u.num(o, "grow") orelse 1,
                }) catch {};
            }
        }
    }

    var rows: std.ArrayList([]const Cell) = .empty;
    if (obj.get("rows")) |v| {
        if (v == .array) {
            for (v.array.items) |r| {
                if (r != .array) continue;
                const cells = ctx.arena.alloc(Cell, r.array.items.len) catch continue;
                for (r.array.items, 0..) |c, i| {
                    cells[i] = switch (c) {
                        .string => |text| text,
                        .integer => |num| std.fmt.allocPrint(ctx.arena, "{d}", .{num}) catch null,
                        .float => |f| std.fmt.allocPrint(ctx.arena, "{d}", .{f}) catch null,
                        else => null,
                    };
                }
                rows.append(ctx.arena, cells) catch {};
            }
        }
    }

    // The committed JSON array's address: stable across frames of the same
    // commit, new after a commit. A changed value clears the cell selection.
    var data_id: usize = 0;
    if (obj.get("rows")) |v| {
        if (v == .array and v.array.items.len > 0) data_id = @intFromPtr(v.array.items.ptr);
    }

    var args = Args{
        .columns = columns.items,
        .rows = rows.items,
        .max_rows = if (u.num(obj, "maxRows")) |m| @intFromFloat(m) else 100,
        .zebra = !u.boolean(obj, "noZebra"),
        .row_height = if (u.num(obj, "rowHeight")) |m| m else 24,
        .resizable = u.boolean(obj, "resizable"),
        .selectable = u.boolean(obj, "selectable"),
        .data_id = data_id,
        .editable = u.boolean(obj, "editable"),
        .cell_font = if (u.num(obj, "fontSize")) |m| m else 11,
        .cell_family = u.str(obj, "fontFamily"),
        .sink = sink,
        .cell_edit_id = handlerId(obj.get("onCellEdit")),
        .edit_tag = u.str(obj, "editTag"),
        .style = u.style(obj),
    };
    if (u.color(obj, "textColor", 0) != 0) args.text_color = u.color(obj, "textColor", 0);
    if (u.color(obj, "dimColor", 0) != 0) args.dim_color = u.color(obj, "dimColor", 0);
    if (u.color(obj, "headerBackground", 0) != 0) args.header_bg = u.color(obj, "headerBackground", 0);
    if (u.color(obj, "zebraBackground", 0) != 0) args.zebra_bg = u.color(obj, "zebraBackground", 0);
    if (u.color(obj, "borderColor", 0) != 0) args.border_color = u.color(obj, "borderColor", 0);

    return table(ctx, args);
}
