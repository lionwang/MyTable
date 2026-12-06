//! Linux IME facade: text-input-v3 state comes from wayland.zig, while the
//! editors use the same inline-preedit API as the Windows IMM/TSF path.

const std = @import("std");
const node = @import("node.zig");
const wayland = @import("wayland.zig");

/// The IME's preedit string, or null when idle. Valid until the next call.
pub fn preedit() ?[]const u8 {
    return wayland.preedit();
}

/// The IME's caret inside the composition string, in UTF-16 code units.
pub fn preeditCursor() usize {
    return wayland.preeditCursor();
}

/// The caret's x inside a row rendered as [before][preedit][after] text
/// labels. Mirrors the Windows implementation: measure the before segment,
/// then the preedit up to the cursor using the previous frame's paragraphs.
pub fn preeditCaretX(row: *node.Node, cursor_units: usize) f32 {
    var x: f32 = 0;
    var texts: usize = 0;
    for (row.children.items) |c| {
        if (c.kind != .text) continue;
        const para = c.paragraph orelse return x;
        switch (texts) {
            0 => x += para.maxIntrinsicWidth(),
            1 => {
                var boxes: [64]f32 = undefined;
                const units = @min(cursor_units, utf16LenOf(c.text orelse ""));
                const got = para.rectsForRange(0, units, &boxes);
                if (got == 0) return x + para.maxIntrinsicWidth();
                return x + boxes[(got - 1) * 4 + 2];
            },
            else => return x,
        }
        texts += 1;
    }
    return x;
}

pub fn isComposing() bool {
    return wayland.isComposing();
}

pub fn updatePreedit() void {
    // text-input-v3 delivers preedit updates as events; no polling needed.
}

pub fn setCompWindowHeight(_: i32) void {}

pub fn setTextFocus(focused: bool, multiline: bool) void {
    wayland.setTextFocus(focused, multiline);
}

pub fn setCursorRect(x: f32, y: f32, w: f32, h: f32) void {
    wayland.setCursorRect(x, y, w, h);
}

pub fn textInputAvailable() bool {
    return wayland.textInputAvailable();
}

fn utf16LenOf(utf8: []const u8) usize {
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
