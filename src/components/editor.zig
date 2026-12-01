//! The text model behind the project's editors.
//!
//! A buffer is plain UTF-8 text with '\n' line separators. The caret is a
//! (row, byte-offset-in-line) pair; a selection is a byte-offset range with
//! a fixed anchor. UTF-16 code-unit conversions exist because Skia (and so
//! the glyph indexing every caret measurement goes through) counts in
//! those.
//!
//! This is the union of what the zsx `<Input>` bridge and the native data
//! studio's editor each used to implement on their own; the op set is the
//! shared part, so both editors stay identical in behavior.

const std = @import("std");

/// A position in the text: the row and the byte offset inside that row.
pub const Caret = struct {
    row: usize = 0,
    /// Byte offset of the caret inside the current line.
    col: usize = 0,
};

/// A byte-offset range `[start, end)` plus the fixed end it grew from.
/// `active` is false while the range is empty (nothing selected).
pub const Selection = struct {
    anchor: usize = 0,
    start: usize = 0,
    end: usize = 0,
    active: bool = false,

    /// The selected bytes of `text` (empty when nothing is selected).
    pub fn slice(self: Selection, text: []const u8) []const u8 {
        if (!self.active) return &.{};
        return text[self.start..self.end];
    }

    pub fn isEmpty(self: Selection) bool {
        return !self.active or self.start == self.end;
    }
};

/// One line of the buffer, as a byte range (no trailing '\n').
pub const LineRange = struct {
    start: usize,
    end: usize,

    pub fn len(self: LineRange) usize {
        return self.end - self.start;
    }
};

/// Bounded stack of text snapshots, one per mutating op (undo).
pub const History = struct {
    alloc: std.mem.Allocator,
    stack: std.ArrayList([]u8) = .empty,
    const max_depth: usize = 64;

    pub fn init(alloc: std.mem.Allocator) History {
        return .{ .alloc = alloc };
    }

    pub fn deinit(self: *History) void {
        for (self.stack.items) |s| self.alloc.free(s);
        self.stack.deinit(self.alloc);
    }

    /// Push a snapshot of the given text (the oldest is dropped past the
    /// bound: the near past is what undo actually needs).
    pub fn push(self: *History, text: []const u8) void {
        if (self.stack.items.len >= max_depth) {
            const oldest = self.stack.orderedRemove(0);
            self.alloc.free(oldest);
        }
        const copy = self.alloc.dupe(u8, text) catch return;
        self.stack.append(self.alloc, copy) catch self.alloc.free(copy);
    }

    /// Pop the last snapshot (null when the history is empty); the caller
    /// owns (and frees) it.
    pub fn pop(self: *History) ?[]u8 {
        return self.stack.pop();
    }
};

// ----------------------------------------------------------------------
// Line geometry
// ----------------------------------------------------------------------

/// The bytes of line `row` (between newlines; no trailing '\n'). Rows past
/// the end collapse to an empty range at the buffer's end.
pub fn lineRange(text: []const u8, row: usize) LineRange {
    var line: usize = 0;
    var i: usize = 0;
    var line_start: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\n') {
            if (line == row) return .{ .start = line_start, .end = i };
            line += 1;
            line_start = i + 1;
        }
    }
    if (line == row) return .{ .start = line_start, .end = text.len };
    return .{ .start = text.len, .end = text.len };
}

pub fn lineCount(text: []const u8) usize {
    var n: usize = 1;
    for (text) |b| if (b == '\n') {
        n += 1;
    };
    return n;
}

pub fn lineLen(text: []const u8, row: usize) usize {
    return lineRange(text, row).len();
}

/// The caret for "end of content": the last line's end.
pub fn endCaret(text: []const u8) Caret {
    const row = lineCount(text) - 1;
    return .{ .row = row, .col = lineLen(text, row) };
}

/// Keep the caret inside the text after a buffer change.
pub fn clampCaret(text: []const u8, caret: *Caret) void {
    const total = lineCount(text);
    if (caret.row >= total) caret.row = total - 1;
    caret.col = @min(caret.col, lineLen(text, caret.row));
}

// ----------------------------------------------------------------------
// Caret <-> byte offset
// ----------------------------------------------------------------------

/// The caret's byte offset into the text (clamped to its line's end).
pub fn caretOffset(text: []const u8, caret: Caret) usize {
    const r = lineRange(text, caret.row);
    return r.start + @min(caret.col, r.len());
}

/// The caret for a byte offset (clamped to the buffer's ends).
pub fn caretForOffset(text: []const u8, offset: usize) Caret {
    const at = @min(offset, text.len);
    var row: usize = 0;
    var line_start: usize = 0;
    var i: usize = 0;
    while (i < at) : (i += 1) {
        if (text[i] == '\n') {
            row += 1;
            line_start = i + 1;
        }
    }
    return .{ .row = row, .col = at - line_start };
}

// ----------------------------------------------------------------------
// UTF-16 code units (Skia's glyph indexing)
// ----------------------------------------------------------------------

/// The UTF-16 code-unit count of a UTF-8 string.
pub fn utf16Len(utf8: []const u8) usize {
    var i: usize = 0;
    var units: usize = 0;
    while (i < utf8.len) {
        const n = std.unicode.utf8ByteSequenceLength(utf8[i]) catch {
            i += 1;
            units += 1;
            continue;
        };
        if (i + n > utf8.len) break;
        const cp = std.unicode.utf8Decode(utf8[i .. i + n]) catch {
            i += 1;
            units += 1;
            continue;
        };
        units += if (cp > 0xFFFF) 2 else 1;
        i += n;
    }
    return units;
}

/// The byte offset inside `utf8` of the given UTF-16 code-unit index.
pub fn utf8AtUtf16(utf8: []const u8, target: usize) usize {
    var i: usize = 0;
    var units: usize = 0;
    while (i < utf8.len) {
        if (units >= target) return i;
        const n = std.unicode.utf8ByteSequenceLength(utf8[i]) catch return i;
        if (i + n > utf8.len) return i;
        const cp = std.unicode.utf8Decode(utf8[i .. i + n]) catch return i;
        units += if (cp > 0xFFFF) 2 else 1;
        i += n;
    }
    return utf8.len;
}

// ----------------------------------------------------------------------
// Codepoint navigation
// ----------------------------------------------------------------------

pub fn codepointBefore(text: []const u8, at: usize) usize {
    var i = at;
    while (i > 0 and (text[i - 1] & 0xC0) == 0x80) i -= 1;
    if (i > 0) i -= 1;
    return i;
}

pub fn codepointAfter(text: []const u8, at: usize) usize {
    // Defensive snap: a caller holding a mid-character column (vertical
    // movement used to produce those) would otherwise skip the whole
    // character on the next Right press.
    const boundary = snapToCodepoint(text, at);
    var i = @min(boundary + 1, text.len);
    while (i < text.len and (text[i] & 0xC0) == 0x80) i += 1;
    return i;
}

/// Snap a byte column onto a UTF-8 codepoint boundary: while the byte at
/// `col` is a continuation byte, back up to the sequence's head. Vertical
/// movement preserves the raw byte column across lines whose codepoint
/// boundaries differ, which would otherwise leave the caret mid-character -
/// and from there `codepointAfter` skips the whole character on the very
/// next Right press.
pub fn snapToCodepoint(text: []const u8, col: usize) usize {
    var c = @min(col, text.len);
    while (c > 0 and c < text.len and (text[c] & 0xC0) == 0x80) c -= 1;
    return c;
}

// ----------------------------------------------------------------------
// Buffer edits
// ----------------------------------------------------------------------

/// Remove the byte range `[from, to)` from the buffer.
pub fn deleteBytes(buf: *std.ArrayList(u8), from: usize, to: usize) void {
    const s = buf.items;
    if (from >= to or to > s.len) return;
    std.mem.copyForwards(u8, s[from..], s[to..]);
    buf.shrinkRetainingCapacity(s.len - (to - from));
}

/// Insert `bytes` at the caret, advancing the caret past them.
pub fn insertAt(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, caret: *Caret, bytes: []const u8) void {
    const r = lineRange(buf.items, caret.row);
    const at = r.start + @min(caret.col, r.len());
    buf.insertSlice(alloc, at, bytes) catch return;
    caret.col += bytes.len;
}

/// Delete the codepoint before the caret, or join with the line above when
/// at a line start.
pub fn backspace(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, caret: *Caret) void {
    _ = alloc;
    const r = lineRange(buf.items, caret.row);
    if (caret.col > 0) {
        const i = codepointBefore(buf.items[r.start..r.end], caret.col);
        deleteBytes(buf, r.start + i, r.start + caret.col);
        caret.col = i;
    } else if (caret.row > 0) {
        const prev = lineRange(buf.items, caret.row - 1);
        deleteBytes(buf, prev.end, prev.end + 1); // join with the line above
        caret.row -= 1;
        caret.col = prev.len();
    }
}

/// Delete the codepoint after the caret, or pull the next line up when at
/// a line end.
pub fn deleteForward(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, caret: *Caret) void {
    _ = alloc;
    const r = lineRange(buf.items, caret.row);
    if (caret.col < r.len()) {
        const i = codepointAfter(buf.items[r.start..r.end], caret.col);
        deleteBytes(buf, r.start + caret.col, r.start + i);
    } else if (r.end < buf.items.len) {
        deleteBytes(buf, r.end, r.end + 1); // pull the next line up
    }
}

// ----------------------------------------------------------------------
// Selection
// ----------------------------------------------------------------------

/// Recompute the ordered range `[start, end)` from the anchor and the
/// caret's byte offset: with an inactive selection the range collapses to
/// the caret.
pub fn syncSelection(sel: *Selection, caret_offset: usize) void {
    if (!sel.active) {
        sel.start = caret_offset;
        sel.end = caret_offset;
        return;
    }
    if (sel.anchor <= caret_offset) {
        sel.start = sel.anchor;
        sel.end = caret_offset;
    } else {
        sel.start = caret_offset;
        sel.end = sel.anchor;
    }
}

/// Delete the selected range, clear the selection, and return the caret
/// position at the cut.
pub fn deleteSelection(buf: *std.ArrayList(u8), sel: *Selection) Caret {
    if (!sel.active) return .{};
    deleteBytes(buf, sel.start, sel.end);
    sel.active = false;
    const at = sel.start;
    sel.start = at;
    sel.end = at;
    return caretForOffset(buf.items, at);
}
