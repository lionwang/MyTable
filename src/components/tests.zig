//! Unit tests for the shared editor model.

const std = @import("std");
const editor = @import("editor.zig");
const Caret = editor.Caret;
const Selection = editor.Selection;
const History = editor.History;

test "editor: line ranges and count" {
    const text = "SELECT *\nFROM sales\nORDER BY 1";
    try std.testing.expectEqual(@as(usize, 3), editor.lineCount(text));
    try std.testing.expectEqualStrings("SELECT *", text[editor.lineRange(text, 0).start..editor.lineRange(text, 0).end]);
    try std.testing.expectEqualStrings("FROM sales", text[editor.lineRange(text, 1).start..editor.lineRange(text, 1).end]);
    try std.testing.expectEqualStrings("ORDER BY 1", text[editor.lineRange(text, 2).start..editor.lineRange(text, 2).end]);
    // Row past the end collapses to the buffer's end.
    const tail = editor.lineRange(text, 9);
    try std.testing.expectEqual(text.len, tail.start);
    try std.testing.expectEqual(text.len, tail.end);
}

test "editor: caret offset round trip" {
    const text = "ab\ncd\nef";
    // (row, col) -> offset -> (row, col)
    const cases = [_]Caret{
        .{ .row = 0, .col = 0 },
        .{ .row = 0, .col = 2 },
        .{ .row = 1, .col = 0 },
        .{ .row = 1, .col = 2 },
        .{ .row = 2, .col = 1 },
    };
    for (cases) |c| {
        const offset = editor.caretOffset(text, c);
        try std.testing.expectEqual(c, editor.caretForOffset(text, offset));
    }
    // End of content.
    try std.testing.expectEqual(text.len, editor.caretOffset(text, editor.endCaret(text)));
    // Offsets clamp to the ends.
    try std.testing.expectEqual(@as(usize, 0), editor.caretOffset(text, .{}));
}

test "editor: clampCaret" {
    const text = "one\ntwo";
    var caret: Caret = .{ .row = 7, .col = 99 };
    editor.clampCaret(text, &caret);
    try std.testing.expectEqual(@as(usize, 1), caret.row);
    try std.testing.expectEqual(@as(usize, 3), caret.col);
}

test "editor: utf16 conversions over BMP and astral codepoints" {
    // 'A' (1 unit), '中' (1 unit), an emoji (2 units).
    const text = "A中😀";
    try std.testing.expectEqual(@as(usize, 4), editor.utf16Len(text));
    // UTF-16 unit 2 is the emoji's first unit; it starts at byte 4 (after
    // 'A' and '中').
    const emoji_byte = editor.utf8AtUtf16(text, 2);
    try std.testing.expectEqual(@as(usize, 4), emoji_byte);
    // Unit 4 is past the end: clamps to the byte length.
    try std.testing.expectEqual(text.len, editor.utf8AtUtf16(text, 4));
    try std.testing.expectEqual(text.len, editor.utf8AtUtf16(text, 99));
}

test "editor: codepoint navigation" {
    const text = "中a文"; // 中 = bytes 0..3, 'a' = 3, 文 = 4..7
    try std.testing.expectEqual(@as(usize, 3), editor.codepointBefore(text, 4)); // back over 'a'
    try std.testing.expectEqual(@as(usize, 0), editor.codepointBefore(text, 3)); // back over '中'
    // From inside '中' (byte 1), the next lead byte is 'a' at 3.
    try std.testing.expectEqual(@as(usize, 3), editor.codepointAfter(text, 1));
    // From 'a' (byte 3), skipping 文's lead byte lands at the end.
    try std.testing.expectEqual(text.len, editor.codepointAfter(text, 4));
}

test "editor: buffer edits at codepoint boundaries" {
    const alloc = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);
    try buf.appendSlice(alloc, "查出\n销售"); // lines "查出"(6 bytes) and "销售"

    // Insert at the end of line 0.
    var caret: Caret = .{ .row = 0, .col = 6 };
    editor.insertAt(&buf, alloc, &caret, "额");
    try std.testing.expectEqualStrings("查出额\n销售", buf.items);
    try std.testing.expectEqual(@as(usize, 9), caret.col);

    editor.backspace(&buf, alloc, &caret); // delete '额'
    try std.testing.expectEqualStrings("查出\n销售", buf.items);
    try std.testing.expectEqual(@as(usize, 6), caret.col);

    editor.backspace(&buf, alloc, &caret); // delete '出'
    try std.testing.expectEqualStrings("查\n销售", buf.items);
    try std.testing.expectEqual(@as(usize, 3), caret.col);

    // At the end of line 0, deleteForward pulls the next line up.
    editor.deleteForward(&buf, alloc, &caret); // delete the '\n'
    try std.testing.expectEqualStrings("查销售", buf.items);

    editor.deleteForward(&buf, alloc, &caret); // delete '销'
    try std.testing.expectEqualStrings("查售", buf.items);

    editor.backspace(&buf, alloc, &caret); // delete '查' -> '售'
    try std.testing.expectEqualStrings("售", buf.items);
}

test "editor: selection ordering and slice" {
    var sel: Selection = .{};
    const text = "SELECT * FROM sales"; // '*' at 7, 'sales' at 14..19
    editor.syncSelection(&sel, 13); // inactive: collapses to the caret
    try std.testing.expect(sel.isEmpty());

    sel.active = true;
    sel.anchor = 13;
    editor.syncSelection(&sel, 7); // caret before the anchor
    try std.testing.expectEqual(@as(usize, 7), sel.start);
    try std.testing.expectEqual(@as(usize, 13), sel.end);
    try std.testing.expectEqualStrings("* FROM", sel.slice(text));

    editor.syncSelection(&sel, 19); // caret after the anchor, at the end
    try std.testing.expectEqual(@as(usize, 13), sel.start);
    try std.testing.expectEqual(text.len, sel.end);
    try std.testing.expectEqualStrings(" sales", sel.slice(text));
}

test "editor: deleteSelection cuts and clears" {
    const alloc = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);
    try buf.appendSlice(alloc, "abc123def"); // '123' = bytes 3..6

    var sel: Selection = .{ .anchor = 3, .start = 3, .end = 6, .active = true };
    const caret = editor.deleteSelection(&buf, &sel);
    try std.testing.expectEqualStrings("abcdef", buf.items);
    try std.testing.expect(!sel.active);
    try std.testing.expectEqual(@as(usize, 3), editor.caretOffset(buf.items, caret));
}

test "editor: history push and pop" {
    const alloc = std.testing.allocator;
    var hist = History.init(alloc);
    defer hist.deinit();
    hist.push("one");
    hist.push("two");

    // Each pop is freed in its own scope: a `defer` on a variable that is
    // reassigned later would free whichever value it holds at scope exit.
    if (hist.pop()) |snap| {
        defer alloc.free(snap);
        try std.testing.expectEqualStrings("two", snap);
    } else return error.HistoryEmpty;

    if (hist.pop()) |snap| {
        defer alloc.free(snap);
        try std.testing.expectEqualStrings("one", snap);
    } else return error.HistoryEmpty;

    try std.testing.expect(hist.pop() == null);
}

test "editor: history is bounded" {
    const alloc = std.testing.allocator;
    var hist = History.init(alloc);
    defer hist.deinit();
    var i: usize = 0;
    while (i < 100) : (i += 1) hist.push("x");
    try std.testing.expectEqual(@as(usize, 64), hist.stack.items.len);
}

// --- the form's value collection ------------------------------------------

test "form: collect values into JSON" {
    const alloc = std.testing.allocator;
    var user = field_mod.State.init(alloc);
    defer user.deinit();
    var note = field_mod.State.init(alloc);
    defer note.deinit();
    user.buf.appendSlice(alloc, "alice\"") catch unreachable;
    note.buf.appendSlice(alloc, "line1\nline2") catch unreachable;

    const fields = [_]form_mod.Field{
        .{ .key = "user", .state = &user },
        .{ .key = "note", .state = &note },
    };
    const json = form_mod.collectValues(&fields, alloc).?;
    defer alloc.free(json);
    try std.testing.expectEqualStrings(
        "{\"user\":\"alice\\\"\",\"note\":\"line1\\nline2\"}",
        json,
    );
}

test "form: collect empty fields" {
    const alloc = std.testing.allocator;
    var empty = field_mod.State.init(alloc);
    defer empty.deinit();
    const fields = [_]form_mod.Field{
        .{ .key = "q", .state = &empty },
    };
    const json = form_mod.collectValues(&fields, alloc).?;
    defer alloc.free(json);
    try std.testing.expectEqualStrings("{\"q\":\"\"}", json);
}

const field_mod = @import("field.zig");
const form_mod = @import("form.zig");

// --- the OTP slot model ---------------------------------------------------

const otp_mod = @import("otp.zig");

test "otp: one code point per slot, the caret advances" {
    var st = otp_mod.State{};
    st.length = 6;
    try std.testing.expect(st.insertCp('1'));
    try std.testing.expect(st.insertCp('2'));
    try std.testing.expectEqual(@as(usize, 2), st.len);
    try std.testing.expectEqual(@as(usize, 2), st.active);
    var buf: [otp_mod.MAX_VALUE]u8 = undefined;
    try std.testing.expectEqualStrings("12", st.text(&buf));
    // A slot never holds two characters: the next glyph lands in the
    // following slot, not on top of the first one.
    try std.testing.expectEqual(@as(u21, '1'), st.chars[0]);
    try std.testing.expectEqual(@as(u21, '2'), st.chars[1]);
}

test "otp: a full field drops extra characters" {
    var st = otp_mod.State{};
    st.length = 2;
    try std.testing.expect(st.insertCp('1'));
    try std.testing.expect(st.insertCp('2'));
    try std.testing.expect(!st.insertCp('3'));
    var buf: [otp_mod.MAX_VALUE]u8 = undefined;
    try std.testing.expectEqualStrings("12", st.text(&buf));
    try std.testing.expectEqual(@as(usize, 2), st.len);
}

test "otp: backspace / delete / arrows" {
    var st = otp_mod.State{};
    st.length = 4;
    st.setValue("123");
    // Backspace cuts the character left of the caret.
    try std.testing.expect(st.backspace());
    var buf: [otp_mod.MAX_VALUE]u8 = undefined;
    try std.testing.expectEqualStrings("12", st.text(&buf));
    try std.testing.expectEqual(@as(usize, 2), st.active);
    // Delete cuts the character under it.
    st.moveHome();
    try std.testing.expect(st.deleteForward());
    try std.testing.expectEqualStrings("2", st.text(&buf));
    // Left / right clamp to the filled prefix.
    st.moveRight();
    st.moveRight();
    try std.testing.expectEqual(@as(usize, 1), st.active);
    st.moveLeft();
    try std.testing.expectEqual(@as(usize, 0), st.active);
}

test "otp: a pasted code spreads across the slots" {
    var st = otp_mod.State{};
    st.length = 6;
    try std.testing.expect(st.insertText(" 12 34-56 "));
    var buf: [otp_mod.MAX_VALUE]u8 = undefined;
    try std.testing.expectEqualStrings("1234-5", st.text(&buf));
    try std.testing.expectEqual(@as(usize, 6), st.len);
    // Pasting into a field with a full selection replaces the code.
    st.selectAll();
    try std.testing.expect(st.insertText("987654"));
    try std.testing.expectEqualStrings("987654", st.text(&buf));
}

test "otp: external values are capped to the slot count" {
    var st = otp_mod.State{};
    st.length = 3;
    st.setValue("12");
    try std.testing.expectEqual(@as(usize, 2), st.active);
    st.setValue("abcdef");
    var buf: [otp_mod.MAX_VALUE]u8 = undefined;
    try std.testing.expectEqualStrings("abc", st.text(&buf));
    // Multi-byte code points still occupy one slot each.
    st.length = 4;
    st.setValue("1中😀9");
    try std.testing.expectEqualStrings("1中😀9", st.text(&buf));
    try std.testing.expectEqual(@as(usize, 4), st.len);
}

test "otp: controlled sync ignores echoes and stale commits" {
    var st = otp_mod.State{};
    st.length = 6;
    // The first commit: empty.
    st.syncIncoming("");
    // Two local edits, posted one frame at a time.
    try std.testing.expect(st.insertCp('1'));
    var buf: [otp_mod.MAX_VALUE]u8 = undefined;
    try std.testing.expectEqualStrings("1", st.takeEdit(&buf).?);
    try std.testing.expect(st.insertCp('2'));
    try std.testing.expectEqualStrings("12", st.takeEdit(&buf).?);
    // A commit from before the local edits: stale, must not clobber them.
    st.syncIncoming("");
    var out: [otp_mod.MAX_VALUE]u8 = undefined;
    try std.testing.expectEqualStrings("12", st.text(&out));
    // The older post's echo (out of order): also ignored.
    st.syncIncoming("1");
    try std.testing.expectEqualStrings("12", st.text(&out));
    // The current post's echo lands on screen unchanged.
    st.syncIncoming("12");
    try std.testing.expectEqualStrings("12", st.text(&out));
    // A genuine external change is adopted.
    st.syncIncoming("555");
    try std.testing.expectEqualStrings("555", st.text(&out));
    try std.testing.expectEqual(@as(usize, 3), st.active);
}

test "otp: typing replaces a selection" {
    var st = otp_mod.State{};
    st.length = 6;
    st.setValue("123456");
    st.selectAll();
    try std.testing.expect(st.insertCp('9'));
    var buf: [otp_mod.MAX_VALUE]u8 = undefined;
    try std.testing.expectEqualStrings("9", st.text(&buf));
    try std.testing.expectEqual(@as(usize, 1), st.active);
}

test "field sync: a repeated intermediate echo never rolls the buffer back" {
    var sync = field_mod.Sync.init(std.testing.allocator);
    defer sync.deinit();

    sync.noteSeen("a");
    sync.notePosted("ab");
    // The store committed the first character while the native buffer is
    // already at "abc". The first frame consumes the echo; the second frame
    // renders the very same intermediate value (the store hasn't committed
    // "abc" yet) and must still be ignored as stale.
    try std.testing.expect(!sync.shouldAdopt("abc", "ab"));
    try std.testing.expect(!sync.shouldAdopt("abc", "ab"));
    // A genuinely different external value is still adopted.
    try std.testing.expect(sync.shouldAdopt("abc", "external"));
}
