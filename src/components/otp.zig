//! The one-time-code field behind the TSX `<InputOTP>`: one focusable row
//! of single-character slots.
//!
//! Why a dedicated component instead of a row of `<Input>`s: a cell is a
//! *slot*, not a text field. Each slot holds exactly one code point, so
//! typing never packs two characters into one box; the caret advances to
//! the next slot, Backspace walks back, arrows / clicks move it, and a
//! pasted code spreads across the slots. Rendering is likewise slot-based:
//! the glyph is centered in its box and the blinking caret is centered in
//! the active box (the empty slot's stand-in for the native caret), with
//! the active slot highlighted while the row owns the focus.
//!
//! The value is controlled like every other TSX field: the slot state is
//! local (edits take effect immediately), every edit is posted to the
//! owner (`onValueChange`), and the committed `value` comes back - an echo
//! of one of our own posts is dropped (it lags a frame or two behind and
//! would undo newer typing), a stale commit is ignored, and anything else
//! is an external change that is adopted.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const node_mod = zui.node;
const skia = zui.skia;
const ui = zui.widgets;
const u = @import("ui.zig");

/// The most slots a field can hold (one code point each).
pub const MAX_CELLS = 16;
/// The encoded value of a full field: a code point is at most four bytes.
pub const MAX_VALUE = MAX_CELLS * 4;

/// The blinking caret / empty-slot caret bar.
const caret_w: f32 = 1.5;
/// Echo bookkeeping depth: how many of our own posts may be in flight
/// before the store's commit lands. Drained quickly; a burst of keystrokes
/// coalesces into one post per frame.
const pending_slots = 4;

/// The slot model: one code point per cell, the caret slot and the
/// controlled-value echo bookkeeping. Allocation-free, so the state can
/// live in a zui hook without a deinit story.
pub const State = struct {
    /// One code point per slot; `0` marks an empty slot. The value is
    /// always the filled prefix `chars[0..len]`, so a code has no holes.
    chars: [MAX_CELLS]u21 = @splat(0),
    /// The number of filled slots.
    len: usize = 0,
    /// The caret slot, in `0..len` (`len` = the next empty slot).
    active: usize = 0,
    /// Ctrl+A: the next edit replaces the whole code.
    select_all: bool = false,
    /// An edit is waiting to be posted to the owner (`onValueChange`).
    dirty: bool = false,
    /// The visible slot count, refreshed from the props every render.
    length: usize = 6,
    /// The retained root rect of the previous frame (click hit testing).
    prev_root: ?*node_mod.Node = null,

    // --- the controlled-value sync -------------------------------------
    /// The canonical value the last reconcile left on screen. A commit
    /// equal to it predates the current local edit and must not be adopted.
    last_seen: [MAX_VALUE]u8 = @splat(0),
    last_seen_len: usize = 0,
    /// Values posted to the owner whose echo has not come back yet.
    pending: [pending_slots][MAX_VALUE]u8 =
        @splat(@as([MAX_VALUE]u8, @splat(0))),
    pending_len: [pending_slots]usize = @splat(0),
    pending_head: usize = 0,
    pending_count: usize = 0,

    /// Clamp everything to the current slot count.
    pub fn clamp(self: *State) void {
        if (self.length == 0) self.length = 1;
        if (self.length > MAX_CELLS) self.length = MAX_CELLS;
        if (self.len > self.length) self.len = self.length;
        if (self.active > self.len) self.active = self.len;
        for (self.chars[self.len..]) |*c| c.* = 0;
    }

    /// Encode the code into `buf`; the returned slice is `buf[0..n]`.
    pub fn text(self: *const State, buf: *[MAX_VALUE]u8) []const u8 {
        var n: usize = 0;
        for (self.chars[0..self.len]) |cp| {
            var tmp: [4]u8 = undefined;
            const k = std.unicode.utf8Encode(cp, &tmp) catch continue;
            if (n + k > MAX_VALUE) break;
            @memcpy(buf[n..][0..k], tmp[0..k]);
            n += k;
        }
        return buf[0..n];
    }

    /// Adopt an external value: the slots are filled from it (truncated to
    /// the slot count) and the caret lands after the last character.
    pub fn setValue(self: *State, value: []const u8) void {
        for (&self.chars) |*c| c.* = 0;
        self.len = 0;
        self.active = 0;
        self.select_all = false;
        self.dirty = false;
        var i: usize = 0;
        while (i < value.len and self.len < self.length) {
            const seq = std.unicode.utf8ByteSequenceLength(value[i]) catch break;
            if (i + seq > value.len) break;
            const cp = std.unicode.utf8Decode(value[i..][0..seq]) catch break;
            self.chars[self.len] = cp;
            self.len += 1;
            i += seq;
        }
        self.active = self.len;
    }

    /// A placeholder/space/newline is not an OTP character.
    fn usable(cp: u21) bool {
        return cp > 0x20 and cp != 0x7F;
    }

    /// Type one code point into the caret slot (overwriting a filled slot
    /// there) and advance. With a full field the extra character is
    /// dropped - a slot never holds two.
    pub fn insertCp(self: *State, cp: u21) bool {
        if (!usable(cp)) return false;
        if (self.select_all) self.clear();
        if (self.active >= self.length) return false;
        self.chars[self.active] = cp;
        if (self.active == self.len) self.len += 1;
        self.active += 1;
        self.dirty = true;
        return true;
    }

    /// Insert pasted text from the caret slot on, skipping chars a code
    /// never holds (whitespace, controls). Overwrites filled slots.
    pub fn insertText(self: *State, value: []const u8) bool {
        if (self.select_all) self.clear();
        var changed = false;
        var i: usize = 0;
        while (i < value.len and self.active < self.length) {
            const seq = std.unicode.utf8ByteSequenceLength(value[i]) catch break;
            if (i + seq > value.len) break;
            const cp = std.unicode.utf8Decode(value[i..][0..seq]) catch break;
            i += seq;
            if (!usable(cp)) continue;
            self.chars[self.active] = cp;
            if (self.active == self.len) self.len += 1;
            self.active += 1;
            changed = true;
        }
        if (changed) self.dirty = true;
        return changed;
    }

    fn removeAt(self: *State, at: usize) void {
        if (at >= self.len) return;
        var i = at;
        while (i + 1 < self.len) : (i += 1) self.chars[i] = self.chars[i + 1];
        self.len -= 1;
        self.chars[self.len] = 0;
    }

    /// Backspace: cut the slot left of the caret; with a full selection the
    /// whole code goes.
    pub fn backspace(self: *State) bool {
        if (self.select_all) {
            self.clear();
            self.dirty = true;
            return true;
        }
        if (self.active == 0) return false;
        self.removeAt(self.active - 1);
        self.active -= 1;
        self.dirty = true;
        return true;
    }

    /// Delete: cut the slot under the caret.
    pub fn deleteForward(self: *State) bool {
        if (self.select_all) {
            self.clear();
            self.dirty = true;
            return true;
        }
        if (self.active >= self.len) return false;
        self.removeAt(self.active);
        self.dirty = true;
        return true;
    }

    pub fn moveLeft(self: *State) void {
        self.select_all = false;
        if (self.active > 0) self.active -= 1;
    }

    pub fn moveRight(self: *State) void {
        self.select_all = false;
        if (self.active < self.len) self.active += 1;
    }

    pub fn moveHome(self: *State) void {
        self.select_all = false;
        self.active = 0;
    }

    pub fn moveEnd(self: *State) void {
        self.select_all = false;
        self.active = self.len;
    }

    pub fn clear(self: *State) void {
        for (&self.chars) |*c| c.* = 0;
        self.len = 0;
        self.active = 0;
        self.select_all = false;
    }

    pub fn selectAll(self: *State) void {
        if (self.len > 0) self.select_all = true;
    }

    // --- the controlled-value sync -------------------------------------

    fn rememberSeen(self: *State, value: []const u8) void {
        const n = @min(value.len, MAX_VALUE);
        @memcpy(self.last_seen[0..n], value[0..n]);
        self.last_seen_len = n;
    }

    fn pushPending(self: *State, value: []const u8) void {
        if (self.pending_count == pending_slots) {
            self.pending_head = (self.pending_head + 1) % pending_slots;
            self.pending_count -= 1;
        }
        const idx = (self.pending_head + self.pending_count) % pending_slots;
        const n = @min(value.len, MAX_VALUE);
        @memcpy(self.pending[idx][0..n], value[0..n]);
        self.pending_len[idx] = n;
        self.pending_count += 1;
    }

    fn removePending(self: *State, value: []const u8) bool {
        var i: usize = 0;
        while (i < self.pending_count) : (i += 1) {
            const idx = (self.pending_head + i) % pending_slots;
            if (std.mem.eql(u8, self.pending[idx][0..self.pending_len[idx]], value)) {
                // The store consumed every post up to this echo: drop them.
                const drop = i + 1;
                self.pending_head = (self.pending_head + drop) % pending_slots;
                self.pending_count -= drop;
                return true;
            }
        }
        return false;
    }

    /// Reconcile the controlled `value` prop with the slots. Runs on every
    /// render; in the steady state it is a no-op.
    pub fn syncIncoming(self: *State, value: ?[]const u8) void {
        const incoming = value orelse return;
        var buf: [MAX_VALUE]u8 = undefined;
        const current = self.text(&buf);
        if (std.mem.eql(u8, incoming, current)) {
            self.rememberSeen(current);
            return;
        }
        // Our own edit coming home (possibly an older one, out of order).
        if (self.removePending(incoming)) return;
        // A commit from before the local edit still on screen: stale.
        if (std.mem.eql(u8, incoming, self.last_seen[0..self.last_seen_len])) return;
        // A genuine external change.
        self.setValue(incoming);
        var canonical: [MAX_VALUE]u8 = undefined;
        self.rememberSeen(self.text(&canonical));
    }

    /// Take the text to post after an edit (null when nothing changed).
    pub fn takeEdit(self: *State, buf: *[MAX_VALUE]u8) ?[]const u8 {
        if (!self.dirty) return null;
        self.dirty = false;
        const value = self.text(buf);
        self.pushPending(value);
        return value;
    }
};

// ----------------------------------------------------------------------
// Event handling
// ----------------------------------------------------------------------

fn onChar(p: *anyopaque, ev: *zui.events.CharEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    if (ev.mods.control or ev.mods.alt or ev.mods.super) return;
    const cp = ev.codepoint;
    if (cp == 0 or cp > 0x10FFFF) return;
    _ = st.insertCp(@intCast(cp));
}

fn onKey(p: *anyopaque, ev: *zui.events.KeyEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    const ctrl = ev.mods.control;
    switch (ev.key) {
        .backspace => _ = st.backspace(),
        .delete => _ = st.deleteForward(),
        .left => st.moveLeft(),
        .right => st.moveRight(),
        .home => st.moveHome(),
        .end => st.moveEnd(),
        .a => if (ctrl) st.selectAll(),
        .c => if (ctrl) {
            var buf: [MAX_VALUE]u8 = undefined;
            const value = st.text(&buf);
            if (value.len > 0) _ = skia.clipboardSetText(value);
        },
        .x => if (ctrl) {
            var buf: [MAX_VALUE]u8 = undefined;
            const value = st.text(&buf);
            if (value.len > 0) {
                _ = skia.clipboardSetText(value);
                st.clear();
                st.dirty = true;
            }
        },
        .v => if (ctrl) {
            var buf: [8192]u8 = undefined;
            const pasted = skia.clipboardGetText(&buf);
            if (pasted.len > 0) _ = st.insertText(pasted);
        },
        else => {},
    }
}

/// Click: the caret moves to the slot under the pointer (clamped to the
/// filled prefix - a code has no holes). The row is the focusable target,
/// so the press also focuses it through the framework's default action.
fn onMouseDown(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    if (ev.button != .left) return;
    const root = st.prev_root orelse return;
    for (root.children.items, 0..) |cell, i| {
        const b = cell.layout;
        if (ev.x >= b.x and ev.x < b.x + b.w and ev.y >= b.y and ev.y < b.y + b.h) {
            st.select_all = false;
            st.active = @min(i, st.len);
            return;
        }
    }
}

// ----------------------------------------------------------------------
// The TSX adapter
// ----------------------------------------------------------------------

pub const Props = struct {
    obj: std.json.ObjectMap,
    sink: u.Sink,
};

/// The component element the bridge drops into the tree.
pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    const props = ctx.arena.create(Props) catch return .{ .none = {} };
    props.* = .{ .obj = obj, .sink = sink };
    return .{ .component = .{
        .name = "InputOTP",
        .key = u.str(obj, "key"),
        .render = otpThunk,
        .props = props,
    } };
}

fn hasStyleKey(obj: std.json.ObjectMap, key: []const u8) bool {
    const v = obj.get("style") orelse return false;
    const so = switch (v) {
        .object => |o| o,
        else => return false,
    };
    return so.get(key) != null;
}

fn cellText(ctx: *zui.Context, cp: u21) []const u8 {
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(cp, &buf) catch return "";
    return ctx.arena.dupe(u8, buf[0..n]) catch "";
}

fn otpThunk(ctx_ptr: *anyopaque, raw: *anyopaque) element_mod.Element {
    const ctx: *zui.Context = @ptrCast(@alignCast(ctx_ptr));
    const props: *Props = @ptrCast(@alignCast(raw));
    const obj = props.obj;
    const sink = props.sink;

    const length_raw = u.num(obj, "length") orelse 6;
    var length: usize = if (length_raw < 1) 1 else @as(usize, @intFromFloat(length_raw));
    if (length > MAX_CELLS) length = MAX_CELLS;

    const cell_w = u.num(obj, "cellWidth") orelse 36;
    const cell_h = u.num(obj, "cellHeight") orelse 40;
    const radius = u.num(obj, "borderRadius") orelse 6;
    const font_size = u.num(obj, "fontSize") orelse 18;
    const border_color = u.color(obj, "borderColor", 0xFFE4E4E7);
    const ring_color = u.color(obj, "ringColor", 0xFFA1A1AA);
    const fg = u.color(obj, "foreground", 0xFF09090B);
    const caret_color = u.color(obj, "caretColor", fg);
    const font_family = u.str(obj, "fontFamily") orelse "Consolas";
    const on_value: u32 = if (u.num(obj, "onValueChange")) |n| @intFromFloat(n) else 0;

    const st = ctx.useState(State, .{});
    st.ptr.length = length;
    st.ptr.clamp();
    st.ptr.prev_root = ctx.node.child;
    const focused = if (ctx.node.child) |r| r.focused else false;

    // The controlled value first (an external change wins over a local edit
    // still waiting to be posted), then this frame's edit is reported.
    st.ptr.syncIncoming(u.str(obj, "value"));
    var value_buf: [MAX_VALUE]u8 = undefined;
    if (st.ptr.takeEdit(&value_buf)) |value| {
        if (on_value != 0) sink.postText(sink.ctx, on_value, value);
    }

    const blink_on = @mod(@divFloor(skia.millis(), 530), 2) == 0;
    const active_cell = @min(st.ptr.active, length - 1);
    const caret_h = @max(@min(font_size * 1.1, cell_h - 10), 8);

    const cells = ctx.arena.alloc(element_mod.Element, length) catch
        return .{ .none = {} };
    for (0..length) |i| {
        const is_active = focused and i == active_cell;
        const cp = st.ptr.chars[i];
        // The active slot carries a thicker ring border. A border (not a
        // spread shadow) keeps the highlight on the edge: the slot
        // interiors stay transparent over whatever the field sits on.
        const border_w: f32 = if (is_active) 2 else 1;
        const cell_style = element_mod.Style{
            .width = cell_w,
            .height = cell_h,
            .border_radius = radius,
            .border = .all(border_w),
            .border_color = if (is_active) ring_color else border_color,
            .direction = .row,
            .align_items = .center,
            .justify_content = .center,
            .flex_shrink = 0,
        };

        const kids = ctx.arena.alloc(element_mod.Element, 2) catch
            return .{ .none = {} };
        var kid_count: usize = 0;
        if (cp != 0) {
            // No `text_align: center` here: a text node is laid out at its
            // intrinsic width plus a few px of line-breaker slack, so
            // centering inside that wider layout would shift the glyph
            // right. The cell's `justify_content: center` centers the
            // content-sized text node itself, which is the real centering.
            var text_style = element_mod.Style{
                .color = fg,
                .font_size = font_size,
                .font_family = font_family,
                .no_wrap = true,
                .flex_shrink = 0,
            };
            if (st.ptr.select_all) text_style.selection = .{ .start = 0, .end = 1 };
            kids[kid_count] = ui.text(text_style, cellText(ctx, cp));
            kid_count += 1;
        } else if (is_active and blink_on) {
            // The fake caret of an empty slot: centered in the box (the
            // absolute children sit on the content box, which the border
            // insets by `border_w`).
            kids[kid_count] = ui.rect(ctx, .{ .style = .{
                .position = .absolute,
                .left = (cell_w - caret_w) / 2 - border_w,
                .top = (cell_h - caret_h) / 2 - border_w,
                .width = caret_w,
                .height = caret_h,
                .background = caret_color,
                .flex_shrink = 0,
            } });
            kid_count += 1;
        }

        cells[i] = ui.rect(ctx, .{
            .style = cell_style,
            .children = kids[0..kid_count],
        });
    }

    var style = u.style(obj);
    style.direction = .row;
    style.align_items = .center;
    // The field is as wide as its slots, not the column's full width: the
    // dead space beside it stays non-interactive.
    style.align_self = .flex_start;
    if (!hasStyleKey(obj, "gap")) style.gap = 8;

    return ui.rect(ctx, .{
        .key = u.str(obj, "key"),
        .style = style,
        .cursor = .ibeam,
        .focusable = true,
        .autofocus = u.boolean(obj, "autofocus"),
        .onchar = .{ .func = onChar, .data = st.ptr },
        .onkeydown = .{ .func = onKey, .data = st.ptr },
        .onmousedown = .{ .func = onMouseDown, .data = st.ptr },
        .children = cells,
    });
}
