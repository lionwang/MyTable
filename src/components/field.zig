//! The editable text field: state, key/mouse handling and rendering.
//!
//! This is the component every editor in the project is built on - the zsx
//! `<Input>` bridge and the native `input` / `textarea` here - so TSX-driven
//! and native fields behave identically. The text model itself (lines,
//! caret, selection, undo) is `components.editor`; this file adds the
//! zui-facing part: the event handlers, the focus-aware rendering (one text
//! row per line, blinking caret, selection highlight) and the controlled
//! -value sync protocol for hosts that own the text in their own store
//! (the TSX side).
//!
//! Hosts hook in through `State.hooks`: `on_edit` fires after every buffer
//! mutation (a TSX host posts the new text to its store; a native app marks
//! its model dirty), `on_submit` fires on the submit gesture (Ctrl+Enter,
//! or Enter in a single-line field).

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const node_mod = zui.node;
const skia = zui.skia;
const ui = zui.widgets;
const ed = @import("editor.zig");
/// TSF 长度类型（ACP = UTF-16 单元偏移）。
const LONG = i32;

/// One field's persistent state. Owned by the host: a zui hook, an app
/// model or a zsx registry - whatever survives reconciliation.
pub const State = struct {
    alloc: std.mem.Allocator,
    buf: std.ArrayList(u8) = .empty,
    caret: ed.Caret = .{},
    /// The selection, in byte offsets into `buf` (anchor = the fixed end a
    /// drag or a Shift-extension grew from).
    sel: ed.Selection = .{},
    /// True between the press and the release on this field (drag-select).
    mouse_down: bool = false,
    /// Enter inserts a newline (true) or submits (false).
    multiline: bool = true,
    /// A disabled field: no focus, no caret, no editing, no context menu
    /// (the library dims it; the model just stops responding).
    disabled: bool = false,
    /// Password mode: the buffer keeps the real text while the display
    /// renders one bullet per code point (single-line fields only). Clicks,
    /// the caret, selection and the IME all keep working on the real text.
    mask: bool = false,
    /// Bounded stack of text snapshots, one per mutating op (undo).
    history: ed.History,
    /// True while a run of printable characters is being typed: one undo
    /// snapshot covers the whole run instead of copying the entire buffer
    /// once per character (browsers coalesce typing runs the same way).
    typing_run: bool = false,
    /// Render-time cross-reference: the previous frame's retained
    /// expansion, whose rows carry the laid-out paragraphs the caret and
    /// clicks measure against, and the line height the rows were laid out
    /// with.
    prev_root: ?*node_mod.Node = null,
    line_h: f32 = 21,
    hooks: Hooks = .{},
    /// A direct change callback (no ctx): the simple on_change for native
    /// components. Fired after `hooks.on_edit`.
    on_change: ?*const fn (*State) void = null,

    pub const Hooks = struct {
        ctx: *anyopaque = undefined,
        /// After every buffer mutation.
        on_edit: ?*const fn (*anyopaque, *State) void = null,
        /// On the submit gesture. When null, the gesture does nothing.
        on_submit: ?*const fn (*anyopaque, *State) void = null,
    };

    pub fn init(alloc: std.mem.Allocator) State {
        return .{ .alloc = alloc, .history = ed.History.init(alloc) };
    }

    pub fn deinit(self: *State) void {
        self.buf.deinit(self.alloc);
        self.history.deinit();
    }

    pub fn edited(self: *State) void {
        if (self.hooks.on_edit) |f| f(self.hooks.ctx, self);
        if (self.on_change) |f| f(self);
    }

    fn submitted(self: *State) void {
        if (self.hooks.on_submit) |f| f(self.hooks.ctx, self);
    }

    /// External change: adopt the text wholesale, caret to the end.
    /// (The controlled-value sync that decides *when* to adopt is `Sync`.)
    pub fn adopt(self: *State, value: []const u8) void {
        self.typing_run = false;
        self.history.push(self.buf.items);
        self.buf.clearRetainingCapacity();
        self.buf.appendSlice(self.alloc, value) catch return;
        self.caret = ed.endCaret(self.buf.items);
        self.sel.active = false;
        self.mouse_down = false;
    }

    /// Apply a caret movement: with Shift the selection extends, without
    /// it the movement collapses the selection.
    fn moveTo(self: *State, row: usize, col: usize, shift: bool) void {
        self.typing_run = false;
        if (shift) {
            if (!self.sel.active) self.sel.anchor = ed.caretOffset(self.buf.items, self.caret);
            self.sel.active = true;
        } else {
            self.sel.active = false;
        }
        self.caret = .{ .row = row, .col = col };
        ed.syncSelection(&self.sel, ed.caretOffset(self.buf.items, self.caret));
    }

    /// Select every byte in the buffer (the context menu's 全选 twin).
    pub fn selectAll(self: *State) void {
        self.typing_run = false;
        self.sel.anchor = 0;
        self.sel.active = true;
        self.caret = ed.caretForOffset(self.buf.items, self.buf.items.len);
        ed.syncSelection(&self.sel, ed.caretOffset(self.buf.items, self.caret));
    }

    pub fn snapshot(self: *State) void {
        self.history.push(self.buf.items);
    }

    /// Cut the selection (if any), leaving the caret at the cut.
    pub fn cutSelection(self: *State) void {
        if (!self.sel.isEmpty()) self.caret = ed.deleteSelection(&self.buf, &self.sel);
    }

    // --- event handlers (zui signature; bind with `data = &state`) ------

    pub fn onChar(p: *anyopaque, ev: *zui.events.CharEvent) void {
        const st: *State = @ptrCast(@alignCast(p));
        // Enter and tab arrive as key events; control sequences are shortcuts.
        if (ev.codepoint == '\r' or ev.codepoint == '\n' or ev.codepoint == '\t') return;
        if (ev.mods.control or ev.mods.alt) return;
        // One undo step per typing run. A full-buffer snapshot per char
        // made fast typing O(n²) and visibly lagged on long SQL scripts.
        if (!st.typing_run) st.snapshot();
        st.typing_run = true;
        st.cutSelection(); // typed text replaces the selection
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(@intCast(ev.codepoint), &buf) catch return;
        ed.insertAt(&st.buf, st.alloc, &st.caret, buf[0..n]);
        st.edited();
    }

    pub fn onKey(p: *anyopaque, ev: *zui.events.KeyEvent) void {
        const st: *State = @ptrCast(@alignCast(p));
        const shift = ev.mods.shift;
        // End a typing run on navigation / shortcuts. Plain letter keydowns
        // (which precede the char event) must keep the run alive.
        if (ev.mods.control or ev.mods.alt or switch (ev.key) {
            .backspace, .delete, .enter, .tab, .left, .right, .up, .down, .home, .end, .escape => true,
            else => false,
        }) {
            st.typing_run = false;
        }

        switch (ev.key) {
            .backspace => {
                st.snapshot();
                if (!st.sel.isEmpty()) {
                    st.cutSelection();
                } else {
                    ed.backspace(&st.buf, st.alloc, &st.caret);
                }
                st.edited();
            },
            .delete => {
                st.snapshot();
                if (!st.sel.isEmpty()) {
                    st.cutSelection();
                } else {
                    ed.deleteForward(&st.buf, st.alloc, &st.caret);
                }
                st.edited();
            },
            .enter => {
                if (ev.mods.control or (!st.multiline and !ev.mods.shift)) {
                    st.submitted();
                    return;
                }
                if (!st.multiline) return; // Shift+Enter in a single-line field
                st.snapshot();
                st.cutSelection();
                ed.insertAt(&st.buf, st.alloc, &st.caret, "\n");
                st.caret.col = 0;
                st.caret.row += 1;
                st.edited();
            },
            .left => {
                var row = st.caret.row;
                var col = st.caret.col;
                if (col > 0) {
                    const r = ed.lineRange(st.buf.items, row);
                    col = ed.codepointBefore(st.buf.items[r.start..r.end], col);
                } else if (row > 0) {
                    row -= 1;
                    const r = ed.lineRange(st.buf.items, row);
                    col = r.len();
                }
                st.moveTo(row, col, shift);
            },
            .right => {
                var row = st.caret.row;
                var col = st.caret.col;
                const r = ed.lineRange(st.buf.items, row);
                if (col < r.len()) {
                    col = ed.codepointAfter(st.buf.items[r.start..r.end], col);
                } else if (row + 1 < ed.lineCount(st.buf.items)) {
                    row += 1;
                    col = 0;
                }
                st.moveTo(row, col, shift);
            },
            .up => {
                if (st.caret.row > 0) {
                    const row = st.caret.row - 1;
                    const r = ed.lineRange(st.buf.items, row);
                    st.moveTo(row, ed.snapToCodepoint(st.buf.items[r.start..r.end], @min(st.caret.col, r.len())), shift);
                }
            },
            .down => {
                if (st.caret.row + 1 < ed.lineCount(st.buf.items)) {
                    const row = st.caret.row + 1;
                    const r = ed.lineRange(st.buf.items, row);
                    st.moveTo(row, ed.snapToCodepoint(st.buf.items[r.start..r.end], @min(st.caret.col, r.len())), shift);
                }
            },
            .home => {
                const row = if (ev.mods.control) 0 else st.caret.row;
                st.moveTo(row, 0, shift);
            },
            .end => {
                const row = if (ev.mods.control) ed.lineCount(st.buf.items) - 1 else st.caret.row;
                const r = ed.lineRange(st.buf.items, row);
                st.moveTo(row, r.len(), shift);
            },
            .tab => {
                st.snapshot();
                st.cutSelection();
                ed.insertAt(&st.buf, st.alloc, &st.caret, "    ");
                st.edited();
            },
            .a => {
                if (ev.mods.control) st.selectAll();
            },
            .v => {
                // Paste at the caret, replacing the selection (Ctrl+V).
                if (ev.mods.control) {
                    var buf: [16384]u8 = undefined;
                    const pasted = skia.clipboardGetText(&buf);
                    if (pasted.len > 0) {
                        st.snapshot();
                        st.cutSelection();
                        ed.insertAt(&st.buf, st.alloc, &st.caret, pasted);
                        st.edited();
                    }
                }
            },
            .c => {
                // Copy: the selection, or the whole content when nothing is
                // selected (a SQL editor's usual want).
                if (ev.mods.control) {
                    const sel = st.sel.slice(st.buf.items);
                    const copy = if (sel.len > 0) sel else st.buf.items;
                    if (copy.len > 0) _ = skia.clipboardSetText(copy);
                }
            },
            .x => {
                // Cut the selection (Ctrl+X).
                if (ev.mods.control and !st.sel.isEmpty()) {
                    _ = skia.clipboardSetText(st.sel.slice(st.buf.items));
                    st.snapshot();
                    st.cutSelection();
                    st.edited();
                }
            },
            .z => {
                if (ev.mods.control) {
                    if (st.history.pop()) |snap| {
                        st.buf.clearRetainingCapacity();
                        st.buf.appendSlice(st.alloc, snap) catch {};
                        st.alloc.free(snap);
                        ed.clampCaret(st.buf.items, &st.caret);
                        st.sel.active = false;
                        st.edited();
                    }
                }
            },
            else => {},
        }
    }

    /// The byte offset in the buffer the point lands on (null when it is
    /// over no row - the empty area below short content).
    fn hitOffset(st: *State, sc: *node_mod.Node, x: f32, y: f32) ?usize {
        for (sc.children.items) |k| {
            if (k.kind != .rect or k.style.position != .absolute) continue;
            const b = k.bounds();
            if (y < b.top or y >= b.bottom) continue;
            const row: usize = @intFromFloat(@max(@round((k.style.top orelse 0) / st.line_h), 0));
            const label = firstText(k) orelse return null;
            const dx = @max(x - label.layout.x, 0);
            const col = rowColAt(k, dx);
            const r = ed.lineRange(st.buf.items, row);
            // A masked field shows bullets: map the click back onto the
            // real text (one bullet per code point).
            const real_col = if (isMasked(st)) maskRealOffset(st.buf.items[r.start..r.end], col) else col;
            return r.start + @min(real_col, r.len());
        }
        return null;
    }

    /// Text selection press: plant the selection anchor (or collapse the
    /// caret) at the clicked offset.
    pub fn onMouseDown(p: *anyopaque, ev: *zui.events.MouseEvent) void {
        const st: *State = @ptrCast(@alignCast(p));
        if (ev.button != .left) return;
        // Skipped while the IME is composing: the caret row then carries
        // the preedit labels, so the offset mapping would not match the
        // buffer, and the IME owns the interaction anyway.
        if (zui.ime.preedit() != null) return;
        const sc = st.prev_root orelse return;
        const pos = st.hitOffset(sc, ev.x, ev.y) orelse return;
        st.mouse_down = true;
        st.sel.anchor = pos;
        st.sel.active = false;
        st.caret = ed.caretForOffset(st.buf.items, pos);
        ed.syncSelection(&st.sel, pos);
    }

    /// Selection drag: the dispatcher captures the moves onto this field's
    /// chain after its mousedown, so they keep flowing while the cursor
    /// leaves the box.
    pub fn onMouseMove(p: *anyopaque, ev: *zui.events.MouseEvent) void {
        const st: *State = @ptrCast(@alignCast(p));
        if (ev.button != .left) return;
        if (!st.mouse_down) return;
        if (zui.ime.preedit() != null) return;
        const sc = st.prev_root orelse return;
        const pos = st.hitOffset(sc, ev.x, ev.y) orelse return;
        if (pos != st.sel.anchor) st.sel.active = true;
        st.caret = ed.caretForOffset(st.buf.items, pos);
        ed.syncSelection(&st.sel, pos);
    }

    pub fn onMouseUp(p: *anyopaque, ev: *zui.events.MouseEvent) void {
        const st: *State = @ptrCast(@alignCast(p));
        if (ev.button != .left) return;
        if (!st.mouse_down) return;
        st.mouse_down = false;
        st.sel.active = !st.sel.isEmpty();
    }
};

/// The controlled-value protocol for hosts that own the text in their own
/// store (the TSX side): every local edit is posted to the store, the
/// store's value comes back through a commit, and this sync decides
/// whether an incoming value must be adopted or is one of our own echoes.
pub const Sync = struct {
    alloc: std.mem.Allocator,
    /// Every text posted to the store whose echo has not come back yet.
    /// The store's commit lags the local edits, and the echoes arrive one
    /// per commit, so a value landing here is always our own text coming
    /// home - possibly out of order (a fast keystroke burst commits an
    /// earlier edit *after* a newer one) - and must never be adopted as an
    /// external change. Bounded; the store drains the posts quickly.
    pending_echoes: std.ArrayList([]u8) = .empty,
    /// The value of the last reconcile. A value equal to this one is
    /// *stale*: it predates a local edit still in flight, and adopting it
    /// would clobber the keystroke.
    last_value_seen: std.ArrayList(u8) = .empty,

    pub fn init(alloc: std.mem.Allocator) Sync {
        return .{ .alloc = alloc };
    }

    pub fn deinit(self: *Sync) void {
        self.last_value_seen.deinit(self.alloc);
        for (self.pending_echoes.items) |s| self.alloc.free(s);
        self.pending_echoes.deinit(self.alloc);
    }

    /// Call after posting a local edit to the store.
    pub fn notePosted(self: *Sync, text: []const u8) void {
        // The keyboard posts every edit while the reactive tree may not
        // commit at all (live text lives outside the signal). Keep the
        // dedup/echo window tiny and bounded: a stale full-buffer copy per
        // keystroke is O(64 x script length) memory on a long SQL file.
        if (self.pending_echoes.items.len > 0) {
            const last = self.pending_echoes.items[self.pending_echoes.items.len - 1];
            if (std.mem.eql(u8, last, text)) return;
        }
        const copy = self.alloc.dupe(u8, text) catch return;
        self.pending_echoes.append(self.alloc, copy) catch {
            self.alloc.free(copy);
            return;
        };
        if (self.pending_echoes.items.len > 8) {
            const oldest = self.pending_echoes.orderedRemove(0);
            self.alloc.free(oldest);
        }
    }

    /// True when the incoming store value is a genuine external change the
    /// field must adopt (`State.adopt`); false when it is already on
    /// screen, the echo of one of our own edits, or a commit we already
    /// reconciled. Runs on every render; the checks make it a no-op in the
    /// steady state.
    pub fn shouldAdopt(self: *Sync, current: []const u8, value: []const u8) bool {
        if (std.mem.eql(u8, value, current)) return false;
        for (self.pending_echoes.items, 0..) |posted, i| {
            if (std.mem.eql(u8, value, posted)) {
                // Our own edit coming home, possibly out of order: the
                // store has consumed every post up to this one, so drop
                // those.
                var j: usize = 0;
                while (j <= i) : (j += 1) self.alloc.free(self.pending_echoes.items[j]);
                self.pending_echoes.replaceRange(self.alloc, 0, i + 1, &.{}) catch {};
                // Remember the reconciled echo: the store may render this
                // same (now consumed) value for several frames while the
                // native buffer is already ahead. Without this marker the
                // repeat looks like a genuine external change and is
                // adopted, rolling the text/caret back.
                self.noteSeen(value);
                return false;
            }
        }
        if (std.mem.eql(u8, value, self.last_value_seen.items)) return false;
        return true;
    }

    /// Record a value as reconciled (after adopting it or observing it on
    /// screen).
    pub fn noteSeen(self: *Sync, value: []const u8) void {
        self.last_value_seen.clearRetainingCapacity();
        self.last_value_seen.appendSlice(self.alloc, value) catch {};
    }
};

// ----------------------------------------------------------------------
// Rendering
// ----------------------------------------------------------------------

/// The glyph a masked field paints for every code point.
const mask_glyph = "•";

/// True when the field displays bullets instead of the real text.
pub fn isMasked(st: *const State) bool {
    return st.mask and !st.multiline;
}

/// The display text for a masked line: one bullet per code point.
pub fn maskText(arena: std.mem.Allocator, line: []const u8) []const u8 {
    var count: usize = 0;
    var i: usize = 0;
    while (i < line.len) {
        const seq = std.unicode.utf8ByteSequenceLength(line[i]) catch 1;
        if ((i + seq) > line.len) break;
        i += seq;
        count += 1;
    }
    const out = arena.alloc(u8, count * mask_glyph.len) catch return line;
    var j: usize = 0;
    while (j < count) : (j += 1) {
        @memcpy(out[j * mask_glyph.len ..][0..mask_glyph.len], mask_glyph);
    }
    return out;
}

/// The display byte offset for a byte offset into a real (masked) line.
pub fn maskOffset(line: []const u8, real_byte: usize) usize {
    var i: usize = 0;
    var cps: usize = 0;
    while (i < line.len and i < real_byte) {
        const seq = std.unicode.utf8ByteSequenceLength(line[i]) catch 1;
        if ((i + seq) > line.len) break;
        i += seq;
        cps += 1;
    }
    return cps * mask_glyph.len;
}

/// The real byte offset for a byte offset into a masked display line.
pub fn maskRealOffset(line: []const u8, disp_byte: usize) usize {
    const wanted = disp_byte / mask_glyph.len;
    var i: usize = 0;
    var n: usize = 0;
    while (i < line.len and n < wanted) {
        const seq = std.unicode.utf8ByteSequenceLength(line[i]) catch 1;
        if ((i + seq) > line.len) break;
        i += seq;
        n += 1;
    }
    return @min(i, line.len);
}

pub const Opts = struct {
    /// The container style: background / padding / color / fontSize flow
    /// through; rows render on `Consolas` at `fontSize`.
    style: element_mod.Style = .{},
    placeholder: []const u8 = "",
    autofocus: bool = false,
    /// Claim the focus once when this field appears, even if another control
    /// currently owns it (an inline editor opened by a double-click).
    autofocus_force: bool = false,
    /// Keep the keyboard focus when the user clicks non-focusable content
    /// (chrome, blank space). Off for regular fields - clicking elsewhere
    /// must blur them - and on for a view's primary composer.
    sticky_focus: bool = false,
};

/// Render the field: one absolutely positioned row per visible line, the
/// blinking caret in the caret row and the selection highlighted. The
/// focused flag comes from the retained node (zui sets it on focus moves).
pub fn render(ctx: *zui.Context, st: *State, opts: Opts) element_mod.Element {
    // The retained expansion of the previous frame: the focused flag, the
    // scroll offset and every glyph measurement read it. Stored for the
    // handlers too (they run before the next render).
    const prev: ?*node_mod.Node = ctx.node.child;
    st.prev_root = prev;
    const focused = if (prev) |r| r.focused else false;
    registerTsf(ctx, st, prev, focused);

    // The caret and the text follow the container's color; the element
    // default (black) means "unset", which gets a dark gray so the caret
    // is visible on a light background too.
    const fg = if (opts.style.color == 0xFF000000) 0xFF20242C else opts.style.color;
    // The rows use the container's font size on a fixed width face, so the
    // glyph math the caret and clicks rely on stays coherent.
    const font_size = opts.style.font_size;
    const line_h = @max(font_size * 1.5, 15);
    st.line_h = line_h;
    // The caret bar spans the whole line (not just the glyph cell), so its
    // box is simply the row box: top 0, height line_h.
    const caret_h = line_h;
    // The caret top against the retained label's paragraph baseline: only
    // the IME anchor uses it (pinning the composition / candidate windows
    // relative to the glyphs, not the full row). Row-relative: the label
    // is centered in its row, so its offset *inside* the row counts, but
    // the row's own y must not (the marker's top is row-relative too, and
    // adding it twice would push the band a whole line below the glyphs).
    const caret_top: f32 = blk: {
        const em = font_size;
        const sc = prev orelse break :blk 0;
        const row_node = retainedRow(sc, line_h, st.caret.row) orelse break :blk 0;
        const label = firstText(row_node) orelse break :blk 0;
        const para = label.paragraph orelse break :blk 0;
        break :blk (label.layout.y - row_node.layout.y) + para.alphabeticBaseline() - 0.88 * em;
    };

    const text = st.buf.items;
    const total = ed.lineCount(text);

    // Visible slice from the retained scroll container, keeping the caret
    // row in view: typing or moving the caret past the bottom (or above the
    // top) scrolls the container along. Without this the caret row leaves
    // the visible slice - and with it the preedit, the caret bar and the
    // IME anchor stop rendering, so the input method keeps an old pin and
    // the candidate list floats far from where the user types.
    var offset: f32 = 0;
    var viewport_h: f32 = 0;
    if (prev) |r| {
        if (r.scroll) |*s| {
            if (viewport_h == 0) viewport_h = s.viewport_h;
            if (s.viewport_h > 0) {
                const caret_top_y = @as(f32, @floatFromInt(st.caret.row)) * line_h;
                const caret_bottom_y = caret_top_y + line_h;
                if (caret_bottom_y > s.offset + s.viewport_h) {
                    s.offset = caret_bottom_y - s.viewport_h;
                } else if (caret_top_y < s.offset) {
                    s.offset = caret_top_y;
                }
            }
            offset = s.offset;
            viewport_h = s.viewport_h;
        }
    }
    const first_raw = if (viewport_h > 0) @floor(offset / line_h) else 0;
    var first: usize = if (first_raw < 0) 0 else @as(usize, @intFromFloat(first_raw));
    var visible: usize = if (viewport_h > 0)
        @as(usize, @intFromFloat(@ceil(viewport_h / line_h))) + 2
    else
        40;
    if (visible > total) visible = total;
    if (first + visible > total) first = total -| visible;

    const blink_on = @mod(@divFloor(skia.millis(), 530), 2) == 0;

    // Inline IME preedit: while composing, the caret row renders as
    // [before][preedit underlined][after] and the caret rides inside the
    // preedit at the IME's own cursor. The committed characters arrive as
    // ordinary char events when the user picks a candidate.
    const preedit = zui.ime.preedit();
    const composing = focused and preedit != null;

    const rows = ctx.arena.alloc(element_mod.Element, visible + 1) catch return .{ .none = {} };
    // The spacer gives the scroll container its content height; the rows
    // themselves are absolutely positioned.
    rows[0] = ui.rect(ctx, .{
        .style = .{ .height = @as(f32, @floatFromInt(total)) * line_h, .width = 0 },
    });

    var vi: usize = 0;
    while (vi < visible) : (vi += 1) {
        const row = first + vi;
        const r = ed.lineRange(text, row);
        const line = text[r.start..r.end];
        // Password fields display bullets; every column below is a display
        // column, so the caret / selection / click math measures the shown
        // glyphs while the buffer keeps the real text.
        const password = isMasked(st);
        const shown = if (password) maskText(ctx.arena, line) else line;
        const caret_real = @min(st.caret.col, r.end - r.start);
        const caret_col = if (password) maskOffset(line, caret_real) else caret_real;

        const is_caret_row = focused and row == st.caret.row;
        const caret_splits = is_caret_row and !composing and st.sel.isEmpty();
        const is_pe_row = composing and row == st.caret.row;
        const cx = if (is_pe_row) blk: {
            // The caret rides the preedit: measured against the previous
            // frame's [before][preedit][after] labels.
            const sc = prev orelse break :blk @as(f32, 0);
            const row_node = retainedRow(sc, line_h, row) orelse break :blk @as(f32, 0);
            break :blk zui.ime.preeditCaretX(row_node, zui.ime.preeditCursor());
        } else if (is_caret_row and !caret_splits) caretX(prev, line_h, row, caret_col, shown) else 0;

        var label_style = element_mod.Style{
            .color = fg,
            .font_size = font_size,
            // The style's font family (TSX `fontFamily`) wins; fields
            // default to a monospace face so the glyph math the caret and
            // clicks rely on stays coherent.
            .font_family = opts.style.font_family orelse "Consolas",
            .no_wrap = true,
            .flex_shrink = 0,
        };
        var content: []const u8 = shown;
        if (text.len == 0) {
            // The placeholder shows only while empty and unfocused; a
            // focused empty field shows just the caret.
            content = if (focused) "" else opts.placeholder;
            if (!focused) label_style.color = placeholder_color;
        } else if (!st.sel.isEmpty() and !composing) {
            // The selection's slice of this line, as UTF-16 code units
            // (what the paragraph's glyph indexing uses).
            const lo = @max(st.sel.start, r.start);
            const hi = @min(st.sel.end, r.end);
            if (lo < hi) {
                const d_lo = if (password) maskOffset(line, lo - r.start) else lo - r.start;
                const d_hi = if (password) maskOffset(line, hi - r.start) else hi - r.start;
                label_style.selection = .{
                    .start = ed.utf16Len(shown[0..d_lo]),
                    .end = ed.utf16Len(shown[0..d_hi]),
                };
            }
        }

        // A multi-line selection paints one full-height rect per line it
        // touches (behind the glyphs), so the highlight has no vertical
        // gaps between lines: the glyph-tight `label_style.selection`
        // alone paints only the text boxes, and the row is taller than
        // those (the caret row itself demonstrates the gap).
        var sel_rect: ?element_mod.Element = null;
        if (text.len > 0 and !st.sel.isEmpty() and !composing) {
            const lo = @max(st.sel.start, r.start);
            const hi = @min(st.sel.end, r.end);
            if (lo < hi) {
                const d_lo = if (password) maskOffset(line, lo - r.start) else lo - r.start;
                const d_hi = if (password) maskOffset(line, hi - r.start) else hi - r.start;
                const x_lo: f32 = if (lo == r.start) 0 else caretX(prev, line_h, row, d_lo, shown);
                const x_hi: f32 = caretX(prev, line_h, row, d_hi, shown);
                if (x_hi > x_lo) {
                    sel_rect = ui.rect(ctx, .{ .style = .{
                        .position = .absolute,
                        .left = x_lo,
                        .top = 0,
                        .width = x_hi - x_lo,
                        .height = line_h,
                        .background = selection_color,
                        .flex_shrink = 0,
                    } });
                }
            }
        }

        if (is_pe_row) {
            // [before][preedit underlined][after] + the caret inside the
            // preedit (an absolutely positioned bar, like every row here)
            // + the IME anchor at the pinyin's left edge.
            const col = @min(caret_col, shown.len);
            var pe_style = label_style;
            pe_style.underline = true;
            const pe_text = if (password) maskText(ctx.arena, preedit.?) else preedit.?;
            const pe_children = ctx.arena.alloc(element_mod.Element, 5) catch return .{ .none = {} };
            pe_children[0] = ui.text(label_style, shown[0..col]);
            pe_children[1] = ui.text(pe_style, pe_text);
            pe_children[2] = ui.text(label_style, shown[col..]);
            pe_children[3] = ui.rect(ctx, .{ .style = .{
                .position = .absolute,
                .left = cx,
                .top = 0,
                .width = caret_w,
                .height = caret_h,
                .background = fg,
                .flex_shrink = 0,
            } });
            // The IME anchor: a zero-width, glyph-tall marker at the
            // composition string's left edge (the preedit inserts at the
            // caret, so that is the caret column measured against the
            // retained row - correct against a preedit row and a plain row
            // alike). `App.updateImeCaret` hands the marker's box to
            // `ime.setCaret`, which declares it the exclusion area
            // (`CFS_EXCLUDE`): the input method then opens its candidate
            // list just below the glyphs instead of a composition-window
            // height further down.
            pe_children[4] = .{ .rect = .{
                .style = .{
                    .position = .absolute,
                    .left = caretX(prev, line_h, row, caret_col, shown),
                    .top = caret_top,
                    .width = 0,
                    .height = font_size,
                },
                .ime_anchor = true,
            } };
            rows[vi + 1] = .{ .rect = .{
                .style = .{
                    .position = .absolute,
                    .left = 0,
                    .right = 0,
                    .top = @as(f32, @floatFromInt(row)) * line_h,
                    .height = line_h,
                    .direction = .row,
                    .align_items = .center,
                },
                .children = pe_children,
            } };
            continue;
        }

        if (caret_splits) {
            // [before][caret bar][after] in the row's flow, rather than an
            // absolutely positioned bar: the caret's x is measured by THIS
            // frame's layout pass against the text typed this frame. An
            // absolute caret must measure against the previous frame's
            // retained paragraph (reconcile + layout run after render), so
            // while typing it sits one character behind, before the letter
            // just typed. The empty-string children keep the row's
            // paragraph cache stable across blink (the bar just turns
            // transparent), so nothing rebuilds twice a second.
            const col = @min(caret_col, shown.len);
            const rc = ctx.arena.alloc(element_mod.Element, 3) catch return .{ .none = {} };
            rc[0] = ui.text(label_style, shown[0..col]);
            rc[1] = ui.rect(ctx, .{ .style = .{
                .width = caret_w,
                .height = caret_h,
                .background = if (blink_on) fg else 0,
                .flex_shrink = 0,
            } });
            rc[2] = ui.text(label_style, shown[col..]);
            rows[vi + 1] = .{ .rect = .{
                .style = .{
                    .position = .absolute,
                    .left = 0,
                    .right = 0,
                    .top = @as(f32, @floatFromInt(row)) * line_h,
                    .height = line_h,
                    .direction = .row,
                    .align_items = .center,
                },
                .children = rc,
            } };
            continue;
        }

        const row_children = ctx.arena.alloc(element_mod.Element, 3) catch return .{ .none = {} };
        var ci: usize = 0;
        if (sel_rect) |sr| {
            row_children[ci] = sr;
            ci += 1;
        }
        row_children[ci] = ui.text(label_style, content);
        ci += 1;
        row_children[ci] = if (is_caret_row)
            ui.rect(ctx, .{ .style = .{
                .position = .absolute,
                .left = cx,
                .top = 0,
                .width = caret_w,
                .height = caret_h,
                .background = if (blink_on) fg else 0,
                .flex_shrink = 0,
            } })
        else
            .{ .none = {} };
        ci += 1;

        rows[vi + 1] = .{ .rect = .{
            .style = .{
                .position = .absolute,
                .left = 0,
                .right = 0,
                .top = @as(f32, @floatFromInt(row)) * line_h,
                .height = line_h,
                .direction = .row,
                .align_items = .center,
            },
            .children = row_children[0..ci],
        } };
    }

    var input_style = opts.style;
    // The rows are pinned to the content box top (the caret / click math
    // assumes exactly that). A single-line field styled taller than its text
    // therefore centers by insetting its content: half the spare height
    // becomes top padding, so the row - and with it the text and the caret -
    // sits on the field's middle line (a 30px command input, a composer
    // bar). Multi-line fields stay top-aligned, like a textarea.
    if (!st.multiline) {
        const box_h: f32 = if (prev) |r| r.layout.h else 0;
        const content_h = box_h - opts.style.padding.vertical() - opts.style.border.vertical();
        if (content_h > line_h) input_style.padding.top += (content_h - line_h) / 2;
    }
    if (st.multiline) {
        // The offset is wheel-controlled (pin never reapplies: the anchor is
        // constant), and the rows clip at the container's edge.
        input_style.scroll = .{ .pin = .top, .anchor = 0 };
    } else {
        // A single-line field has exactly one row and never scrolls: making
        // it a scroll container only painted a scrollbar thumb whenever the
        // row plus the padding happened to exceed the styled height (a 30px
        // search box with 6px vertical padding: the bar beside the text).
        input_style.scroll = null;
        input_style.overflow = .hidden;
    }

    // The TSF anchor: the glyph band under the composition cursor, in
    // client physical pixels, computed from THIS frame's retained rows.
    // Registered directly (not via the ime_anchor marker / caret-bar scan):
    // the scan goes stale the moment the caret moves to a row whose
    // marker/caret-bar rect does not match it (blink, newline, scroll),
    // which is what left the candidate window at the old line position.
    tsfAnchor(ctx, st, prev, line_h, font_size, focused);

    return ui.rect(ctx, .{
        .style = input_style,
        .cursor = if (st.disabled) .arrow else .ibeam,
        .focusable = !st.disabled,
        .focus_sticky = opts.sticky_focus and !st.disabled,
        .autofocus = opts.autofocus and !st.disabled,
        .autofocus_force = opts.autofocus_force and !st.disabled,
        .onchar = if (st.disabled) null else .{ .func = State.onChar, .data = st },
        .onkeydown = if (st.disabled) null else .{ .func = State.onKey, .data = st },
        .onmousedown = if (st.disabled) null else .{ .func = State.onMouseDown, .data = st },
        .onmousemove = if (st.disabled) null else .{ .func = State.onMouseMove, .data = st },
        .onmouseup = if (st.disabled) null else .{ .func = State.onMouseUp, .data = st },
        .oncontextmenu = if (st.disabled) null else .{ .func = onContextMenu, .data = st },
        .children = rows,
    });
}

/// The right-click menu: the standard text edits over this field's
/// selection. The menu is the framework layer (`ui.openContextMenu`), the
/// actions run against the field state like their Ctrl+X/C/V/A twins.
fn onContextMenu(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    zui.widgets.openContextMenu(ev.x, ev.y, &.{
        .{
            .label = "剪切",
            .disabled = st.sel.isEmpty(),
            .handler = .{ .func = struct {
                fn f(q: *anyopaque) void {
                    const s: *State = @ptrCast(@alignCast(q));
                    const sel = s.sel.slice(s.buf.items);
                    if (sel.len == 0) return;
                    _ = zui.skia.clipboardSetText(sel);
                    s.snapshot();
                    s.cutSelection();
                    s.edited();
                }
            }.f, .data = st },
        },
        .{
            .label = "复制",
            .disabled = st.sel.isEmpty(),
            .handler = .{ .func = struct {
                fn f(q: *anyopaque) void {
                    const s: *State = @ptrCast(@alignCast(q));
                    const sel = s.sel.slice(s.buf.items);
                    if (sel.len > 0) _ = zui.skia.clipboardSetText(sel);
                }
            }.f, .data = st },
        },
        .{
            .label = "粘贴",
            .handler = .{ .func = struct {
                fn f(q: *anyopaque) void {
                    const s: *State = @ptrCast(@alignCast(q));
                    var buf: [16384]u8 = undefined;
                    const pasted = zui.skia.clipboardGetText(&buf);
                    if (pasted.len == 0) return;
                    s.snapshot();
                    s.cutSelection();
                    ed.insertAt(&s.buf, s.alloc, &s.caret, pasted);
                    s.edited();
                }
            }.f, .data = st },
        },
        .{ .separator = true },
        .{
            .label = "全选",
            .handler = .{ .func = struct {
                fn f(q: *anyopaque) void {
                    const s: *State = @ptrCast(@alignCast(q));
                    s.selectAll();
                }
            }.f, .data = st },
        },
    });
}

const caret_w: f32 = 1.6;
const placeholder_color: u32 = 0xFF8A8F98;
// The selection highlight: the same blue the text-node default paints the
// glyphs' backdrop with, so both paths agree.
const selection_color: u32 = (element_mod.Style{}).selection_color;

/// The first text child of a row node.
fn firstText(row: *node_mod.Node) ?*node_mod.Node {
    for (row.children.items) |c| {
        if (c.kind == .text) return c;
    }
    return null;
}

// The IME integration the two field renderers share (this Input renderer
// and the SQL editor's `renderEditor`, whose rows carry the same absolute
// layout over one State): the focused field is the store's document, the
// composition anchors on the caret's glyph band.

/// The TSF document host: the focused field is the store's document (the
/// input methods edit it through the store's SetText, and the edits flow
/// through the regular edit path). Registering every frame keeps the host
/// on the last focused field. `prev` is the retained expansion of the
/// previous frame (null on the first one).
pub fn registerTsf(ctx: *zui.Context, st: *State, prev: ?*node_mod.Node, focused: bool) void {
    if (!focused) return;
    zui.tsf.setHost(.{
        .ctx = st,
        .docLen16 = tsfDocLen,
        .copyText16 = tsfCopyText16,
        .replace16 = tsfReplace16,
        .caret16 = tsfCaret16,
        .setCaret16 = tsfSetCaret16,
    });
    // The field's visible height for the IME form positioning (the CUAS
    // composition window is sized as this rect).
    if (prev) |r| {
        if (ctx.window) |w| {
            zui.ime.setCompWindowHeight(@intFromFloat(r.layout.h * w.contentScale()));
        }
    }
}

/// The TSF anchor: the glyph band under the composition cursor, in client
/// physical pixels, computed from the retained rows. Registered directly
/// (not via the ime_anchor marker / caret-bar scan): the scan goes stale
/// the moment the caret moves to a row whose marker/caret-bar rect does
/// not match it (blink, newline, scroll), which is what left the candidate
/// window at the old line position. `line_h` / `font_size` are the row
/// grid the caller rendered with.
pub fn tsfAnchor(
    ctx: *zui.Context,
    st: *State,
    prev: ?*node_mod.Node,
    line_h: f32,
    font_size: f32,
    focused: bool,
) void {
    if (!focused or !zui.tsf.active) return;
    const sc = prev orelse return;
    const row_node = retainedRow(sc, line_h, st.caret.row) orelse return;
    const label = firstText(row_node) orelse return;
    const para = label.paragraph orelse return;
    // Absolute window-client coordinates: the label's own laid-out
    // position already carries the row/column offsets (the row scroll and
    // the editor column x).
    const top = label.layout.y +
        para.alphabeticBaseline() - 0.88 * font_size;
    const text = st.buf.items;
    const cr = ed.lineRange(text, st.caret.row);
    // A masked field shows bullets: anchor on the display column.
    const line = text[cr.start..cr.end];
    const shown = if (isMasked(st)) maskText(ctx.arena, line) else line;
    const col = if (isMasked(st)) maskOffset(line, st.caret.col) else st.caret.col;
    const x = label.layout.x + caretX(sc, line_h, st.caret.row, col, shown);
    if (ctx.window) |w| {
        const scale = w.contentScale();
        zui.tsf.setAnchor(.{
            .left = @intFromFloat(x * scale),
            .top = @intFromFloat(top * scale),
            .right = @intFromFloat((x + 2) * scale),
            .bottom = @intFromFloat((top + font_size) * scale),
        });
    }
}

/// The TSF document host: the focused field's model exposed to the text
/// store (see zui/tsf.zig). All positions are UTF-16 code unit offsets
/// into the buffer - the store's SetText applies the IME's composition
/// edits (the preedit in, the committed hanzi replacing it), and the
/// changes flow through the regular edit path (no undo entries: the IME
/// drives them).
fn tsfDocLen(ctx: *anyopaque) LONG {
    const st: *State = @ptrCast(@alignCast(ctx));
    return @intCast(ed.utf16Len(st.buf.items));
}

fn tsfCopyText16(ctx: *anyopaque, s16: LONG, e16: LONG, out: [*]u16, cap: usize) usize {
    const st: *State = @ptrCast(@alignCast(ctx));
    const text = st.buf.items;
    const s = ed.utf8AtUtf16(text, @intCast(@max(s16, 0)));
    const e = ed.utf8AtUtf16(text, @intCast(@max(e16, 0)));
    var n: usize = 0;
    var i = s;
    while (i < e and n < cap) {
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch {
            i += 1;
            continue;
        };
        if (i + len > e) break;
        const cp = std.unicode.utf8Decode(text[i .. i + len]) catch {
            i += 1;
            continue;
        };
        if (cp < 0x10000) {
            out[n] = @intCast(cp);
            n += 1;
        } else {
            if (n + 2 > cap) break;
            const v = cp - 0x10000;
            out[n] = @intCast(0xD800 + (v >> 10));
            out[n + 1] = @intCast(0xDC00 + (v & 0x3FF));
            n += 2;
        }
        i += len;
    }
    return n;
}

fn tsfReplace16(ctx: *anyopaque, s16: LONG, e16: LONG, text16: []const u16) void {
    const st: *State = @ptrCast(@alignCast(ctx));
    const text = st.buf.items;
    const start_b = ed.utf8AtUtf16(text, @intCast(@max(s16, 0)));
    const end_b = ed.utf8AtUtf16(text, @intCast(@max(e16, 0)));
    // UTF-16 in, UTF-8 out (the buffer is UTF-8).
    var utf8: std.ArrayList(u8) = .empty;
    defer utf8.deinit(st.alloc);
    var k: usize = 0;
    while (k < text16.len) {
        var cp: u21 = text16[k];
        if (cp >= 0xD800 and cp < 0xDC00 and k + 1 < text16.len and
            text16[k + 1] >= 0xDC00 and text16[k + 1] < 0xE000)
        {
            cp = 0x10000 + ((cp - 0xD800) << 10) + (text16[k + 1] - 0xDC00);
            k += 2;
        } else k += 1;
        var buf: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(cp, &buf) catch continue;
        utf8.appendSlice(st.alloc, buf[0..len]) catch return;
    }
    var caret = ed.caretForOffset(st.buf.items, start_b);
    ed.deleteBytes(&st.buf, start_b, end_b);
    ed.insertAt(&st.buf, st.alloc, &caret, utf8.items);
    st.caret = caret;
    st.sel.active = false;
    ed.clampCaret(st.buf.items, &st.caret);
    st.edited();
}

fn tsfCaret16(ctx: *anyopaque) LONG {
    const st: *State = @ptrCast(@alignCast(ctx));
    const off = ed.caretOffset(st.buf.items, st.caret);
    return @intCast(ed.utf16Len(st.buf.items[0..off]));
}

fn tsfSetCaret16(ctx: *anyopaque, off16: LONG) void {
    const st: *State = @ptrCast(@alignCast(ctx));
    const off = ed.utf8AtUtf16(st.buf.items, @intCast(@max(off16, 0)));
    st.caret = ed.caretForOffset(st.buf.items, off);
    ed.syncSelection(&st.sel, off);
}

/// The retained row node for absolute row index `row` (matched on the `top`
/// the rows are laid out with), or null when that row was not rendered last
/// frame (it is scrolled out of the visible slice).
fn retainedRow(sc: *node_mod.Node, line_h: f32, row: usize) ?*node_mod.Node {
    const target = @as(f32, @floatFromInt(row)) * line_h;
    for (sc.children.items) |k| {
        if (k.kind != .rect or k.style.position != .absolute) continue;
        const top = k.style.top orelse continue;
        if (@abs(top - target) < 0.5) return k;
    }
    return null;
}

/// The caret's x inside its row: the right edge of the glyph range for the
/// first `col` bytes of `line`, measured on the previous frame's row. The
/// caret row renders its line split around the caret bar
/// (`[before][bar][after]`), so the segments' paragraphs are walked in
/// order and the widths accumulate.
fn caretX(prev: ?*node_mod.Node, line_h: f32, row: usize, col: usize, line: []const u8) f32 {
    const sc = prev orelse return 0;
    const row_node = retainedRow(sc, line_h, row) orelse return 0;
    if (col == 0 or col > line.len) return 0;
    var units_left: usize = ed.utf16Len(line[0..col]);
    var x: f32 = 0;
    for (row_node.children.items) |c| {
        if (c.kind != .text) continue;
        const seg = c.text orelse continue;
        const para = c.paragraph orelse return x;
        const seg_units = ed.utf16Len(seg);
        const take = @min(seg_units, units_left);
        if (take > 0) {
            // The range may split into several rects (ASCII vs CJK, etc.),
            // so the buffer must hold them all.
            var boxes: [64]f32 = undefined;
            const got = para.rectsForRange(0, take, &boxes);
            if (got == 0) return x;
            x += boxes[(got - 1) * 4 + 2];
        }
        units_left -= take;
        if (units_left == 0) return x;
    }
    return x;
}

/// The byte offset into the row's line at the row-local x: the segments
/// are measured in order (the caret row splits the line around its bar),
/// the cross-segment boundary falling between the laid-out labels - the
/// bar's own 1.6px sits in that gap, so clicks land on the right character.
fn rowColAt(row_node: *node_mod.Node, dx: f32) usize {
    var texts: [4]*node_mod.Node = undefined;
    var n: usize = 0;
    for (row_node.children.items) |c| {
        if (c.kind == .text and n < texts.len) {
            texts[n] = c;
            n += 1;
        }
    }
    var col: usize = 0;
    var first_x: f32 = 0;
    for (texts[0..n], 0..) |c, i| {
        const seg = c.text orelse continue;
        if (i == 0) first_x = c.layout.x;
        const para = c.paragraph orelse {
            col += seg.len;
            continue;
        };
        // Past this segment's right edge the coordinate belongs to the next
        // one (the caret bar's 1.6px sits in that gap); the last text owns
        // everything beyond, clamping to its end.
        if (i + 1 < n and dx > c.layout.x - first_x + para.width()) {
            col += seg.len;
            continue;
        }
        const local: f32 = @max(dx - (c.layout.x - first_x), 0);
        const raw = para.glyphPosition(local, 10);
        const max_units = ed.utf16Len(seg);
        const units: usize = if (raw < 0) 0 else @min(@as(usize, @intCast(raw)), max_units);
        return col + ed.utf8AtUtf16(seg, units);
    }
    return col;
}
