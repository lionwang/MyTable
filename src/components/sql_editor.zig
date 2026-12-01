//! The SQL editor: a multi-line editor with syntax highlighting, a
//! completion popup and a line gutter, built on `components.field` (the
//! shared editing state) - the same model the plain `input` / `textarea`
//! use, so caret, selection, undo and clipboard behave identically.
//!
//! Native apps own the state (`Props.state`) and wire `hooks.on_edit` /
//! `hooks.on_submit` themselves; TSX drives it through the registry, where
//! the state lives in the component's zui hook and the controlled-value
//! sync (`field.Sync`) keeps the TSX store and the buffer consistent.
//!
//! Selection editing works (Ctrl+A, Shift+arrows, drag): every span the
//! selection touches paints its selected range white on the blue
//! highlight (the text-node selection path), and the selected rects come
//! from the same `element.Style` default.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const node_mod = zui.node;
const skia = zui.skia;
const ui = zui.widgets;
const field_mod = @import("field.zig");
const ed = @import("editor.zig");
const u = @import("ui.zig");

// The editor is laid out on a fixed line grid; the metrics live on
// `SqlState` (set from the props each render, so `fontSize` /
// `fontFamily` props work).

// --- highlighting ---------------------------------------------------------

pub const TokenKind = enum { default, keyword, function_, string, number, comment };

/// The editor's color theme: which palette the token colors, caret,
/// gutter and popup come from. The app passes it through the `theme` prop
/// on the <SqlEditor> element (the zsx bridge reads it); the native
/// `editor()` entry uses the same palette, defaulting to light.
pub const EditorTheme = enum { dark, light };

pub const EditorPalette = struct {
    bg: u32,
    default: u32,
    keyword: u32,
    function_: u32,
    string: u32,
    number: u32,
    comment: u32,
    gutter: u32,
    caret: u32,
    caret_row: u32,
    popup_bg: u32,
    popup_border: u32,
    popup_bottom_border: u32,
    popup_selected_bg: u32,
    popup_selected_text: u32,
    popup_text: u32,
    popup_hint: u32,
};

/// The editor palette for a theme. The dark one is the VS Code GitHub
/// Dark look; the light one is a clean GitHub Light-flavoured palette.
pub fn editorPalette(theme: EditorTheme) EditorPalette {
    return switch (theme) {
        .dark => .{
            .bg = 0xFF14161A,
            .default = 0xFFD4D4D8,
            .keyword = 0xFF569CD6,
            .function_ = 0xFFDCDCAA,
            .string = 0xFFCE9178,
            .number = 0xFFB5CEA8,
            .comment = 0xFF6A9955,
            .gutter = 0xFF6B7280,
            .caret = 0xFF9FD0FF,
            .caret_row = 0xFF1F232B,
            .popup_bg = 0xFF1B1F28,
            .popup_border = 0xFF39404F,
            .popup_bottom_border = 0xFF232833,
            .popup_selected_bg = 0xFF2A3B55,
            .popup_selected_text = 0xFFE8EDF7,
            .popup_text = 0xFFC0C8D8,
            .popup_hint = 0xFF5F6B7E,
        },
        .light => .{
            .bg = 0xFFFFFFFF,
            .default = 0xFF24292F,
            .keyword = 0xFF0550AE,
            .function_ = 0xFF8250DF,
            .string = 0xFF116329,
            .number = 0xFF0F766E,
            .comment = 0xFF6E7781,
            .gutter = 0xFF8A94A6,
            .caret = 0xFF2563EB,
            .caret_row = 0xFFEFF4FB,
            .popup_bg = 0xFFFFFFFF,
            .popup_border = 0xFFDDE3EA,
            .popup_bottom_border = 0xFFE8ECF1,
            .popup_selected_bg = 0xFFE0EAFD,
            .popup_selected_text = 0xFF1D4ED8,
            .popup_text = 0xFF24292F,
            .popup_hint = 0xFF8A94A6,
        },
    };
}

fn tokenColor(kind: TokenKind, palette: EditorPalette) u32 {
    return switch (kind) {
        .default => palette.default,
        .keyword => palette.keyword,
        .function_ => palette.function_,
        .string => palette.string,
        .number => palette.number,
        .comment => palette.comment,
    };
}

const keywords = [_][]const u8{
    "SELECT",   "FROM",      "WHERE",    "AND",         "OR",         "NOT",      "NULL",     "AS",
    "JOIN",     "LEFT",      "RIGHT",    "INNER",       "OUTER",      "FULL",     "CROSS",    "ON",
    "GROUP",    "BY",        "ORDER",    "HAVING",      "LIMIT",      "OFFSET",   "INSERT",   "INTO",
    "VALUES",   "UPDATE",    "SET",      "DELETE",      "CREATE",     "TABLE",    "VIEW",     "ATTACH",
    "DETACH",   "DROP",      "UNION",    "ALL",         "DISTINCT",   "CASE",     "WHEN",     "THEN",
    "ELSE",     "END",       "BETWEEN",  "IN",          "IS",         "LIKE",     "EXISTS",   "WITH",
    "ASC",      "DESC",      "PRIMARY",  "KEY",         "FOREIGN",    "REFERENCES", "DEFAULT", "CASCADE",
    "CONSTRAINT", "USING",   "LOAD",     "PRAGMA",      "EXPLAIN",    "DESCRIBE", "SHOW",     "USE",
    "TRUE",     "FALSE",     "CAST",     "INTERVAL",    "CURRENT_DATE", "CURRENT_TIMESTAMP",
};

const functions = [_][]const u8{
    "COUNT",    "SUM",       "AVG",      "MIN",        "MAX",        "ROUND",     "ABS",       "CEIL",
    "FLOOR",    "COALESCE",  "IFNULL",   "NULLIF",     "UPPER",      "LOWER",     "LENGTH",    "SUBSTR",
    "SUBSTRING", "TRIM",     "REPLACE",  "CONCAT",     "NOW",        "STRFTIME",  "EPOCH",     "DATE",
    "YEAR",     "MONTH",     "DAY",      "HOUR",       "MINUTE",     "SECOND",    "GENERATE_SERIES",
    "READ_CSV", "READ_PARQUET", "READ_JSON", "READ_AUTO", "READ_AVRO", "DUCKDB_TABLES", "DUCKDB_VIEWS",
    "DUCKDB_COLUMNS", "UNNEST", "LIST_VALUE", "STRUCT_PACK", "RANK", "ROW_NUMBER", "MEDIAN", "MODE",
};

fn isKeyword(word: []const u8) bool {
    for (keywords) |k| {
        if (std.ascii.eqlIgnoreCase(k, word)) return true;
    }
    return false;
}

fn isFunction(word: []const u8) bool {
    for (functions) |k| {
        if (std.ascii.eqlIgnoreCase(k, word)) return true;
    }
    return false;
}

/// One styled run of a line (byte range within the line).
pub const Span = struct {
    start: usize,
    end: usize,
    kind: TokenKind,
};

const max_spans: usize = 48;

/// Word characters for the tokenizer and the completion popup: ASCII
/// alphanumerics plus '_', and any non-ASCII byte - CJK text stays one
/// run per character instead of collapsing into a punctuation span.
fn isWordChar(c: u8) bool {
    return c >= 0x80 or std.ascii.isAlphanumeric(c) or c == '_';
}

/// Split a line into styled spans. Always produces at least one span (an
/// empty default one for blank lines), so every line row has a text node
/// to measure against.
fn tokenizeLine(line: []const u8, out: *[max_spans]Span) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < line.len) {
        // Every branch below appends exactly one span; check the buffer here
        // so a long line cannot overflow it (the rest merges into the last).
        if (n >= max_spans) {
            if (n > 0) out[n - 1].end = line.len;
            break;
        }
        const c = line[i];
        if (c == '-' and i + 1 < line.len and line[i + 1] == '-') {
            out[n] = .{ .start = i, .end = line.len, .kind = .comment };
            n += 1;
            break;
        }
        if (c == '\'') {
            var j = i + 1;
            while (j < line.len and line[j] != '\'') j += 1;
            if (j < line.len) j += 1;
            out[n] = .{ .start = i, .end = j, .kind = .string };
            n += 1;
            i = j;
            continue;
        }
        if (std.ascii.isDigit(c)) {
            var j = i + 1;
            while (j < line.len and (std.ascii.isAlphanumeric(line[j]) or line[j] == '.')) j += 1;
            out[n] = .{ .start = i, .end = j, .kind = .number };
            n += 1;
            i = j;
            continue;
        }
        // Identifiers: an ASCII word-char run (keywords / functions /
        // plain identifiers).
        if (isWordChar(c) and c < 0x80) {
            var j = i + 1;
            while (j < line.len and isWordChar(line[j]) and line[j] < 0x80) j += 1;
            const word = line[i..j];
            var k = j;
            while (k < line.len and line[k] == ' ') k += 1;
            const kind: TokenKind = if (k < line.len and line[k] == '(')
                .function_
            else if (isKeyword(word))
                .keyword
            else
                .default;
            out[n] = .{ .start = i, .end = j, .kind = kind };
            n += 1;
            i = j;
            continue;
        }
        // A non-ASCII lead byte starts a single codepoint run: skip the
        // whole UTF-8 sequence so one CJK char is one span.
        if (c >= 0x80) {
            const seq_len = std.unicode.utf8ByteSequenceLength(c) catch 1;
            const j = @min(i + seq_len, line.len);
            out[n] = .{ .start = i, .end = j, .kind = .default };
            n += 1;
            i = j;
            continue;
        }
        // Punctuation / operators / whitespace: one default run.
        var j = i;
        while (j < line.len) {
            const d = line[j];
            if (isWordChar(d) or d == '\'' or (d == '-' and j + 1 < line.len and line[j + 1] == '-')) break;
            j += 1;
        }
        if (j == i) j += 1;
        out[n] = .{ .start = i, .end = j, .kind = .default };
        n += 1;
        i = j;
    }
    if (n == 0) {
        out[0] = .{ .start = 0, .end = 0, .kind = .default };
        n = 1;
    }
    return n;
}

// --- completions ----------------------------------------------------------

const Suggestion = struct {
    text: []const u8,
    hint: []const u8,
};

const max_suggestions: usize = 8;

/// Keyword / function / table candidates for `word` (prefix matches first,
/// then substring matches), capped. If `prefer_tables`, tables sort first
/// (the word follows FROM / JOIN).
fn collectSuggestions(
    arena: std.mem.Allocator,
    word: []const u8,
    tables: []const []const u8,
    prefer_tables: bool,
) []const Suggestion {
    var prefix: std.ArrayList(Suggestion) = .empty;
    defer prefix.deinit(std.heap.page_allocator);
    var substring: std.ArrayList(Suggestion) = .empty;
    defer substring.deinit(std.heap.page_allocator);

    if (prefer_tables) {
        for (tables) |t| addCandidate(&prefix, &substring, t, "表", word);
    }
    for (functions) |f| addCandidate(&prefix, &substring, f, "函数", word);
    for (keywords) |k| addCandidate(&prefix, &substring, k, "关键字", word);
    if (!prefer_tables) {
        for (tables) |t| addCandidate(&prefix, &substring, t, "表", word);
    }

    var out: std.ArrayList(Suggestion) = .empty;
    for (prefix.items) |s| {
        if (out.items.len >= max_suggestions) break;
        out.append(arena, s) catch break;
    }
    for (substring.items) |s| {
        if (out.items.len >= max_suggestions) break;
        out.append(arena, s) catch break;
    }
    return out.items;
}

/// Case-insensitive substring search.
fn indexOfIgnoreCase(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return 0;
    if (needle.len > haystack.len) return null;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return i;
    }
    return null;
}

/// Add `text` (with `hint`) to the prefix or substring list, deduped.
fn addCandidate(
    pre: *std.ArrayList(Suggestion),
    sub: *std.ArrayList(Suggestion),
    text: []const u8,
    hint: []const u8,
    word: []const u8,
) void {
    const pos = indexOfIgnoreCase(text, word) orelse return;
    const slot = if (pos == 0) pre else sub;
    for (slot.items) |it| {
        if (std.ascii.eqlIgnoreCase(it.text, text)) return;
    }
    slot.append(std.heap.page_allocator, .{ .text = text, .hint = hint }) catch return;
}

/// The word around the caret on its line: `[start, end)` byte offsets
/// within the line. Null when the caret is not touching a word.
fn wordAt(text: []const u8, caret: ed.Caret) ?struct { start: usize, end: usize } {
    const r = ed.lineRange(text, caret.row);
    const line = text[r.start..r.end];
    var s = @min(caret.col, line.len);
    while (s > 0 and isWordChar(line[s - 1])) s -= 1;
    var e = @min(caret.col, line.len);
    while (e < line.len and isWordChar(line[e])) e += 1;
    if (e == s) return null;
    return .{ .start = s, .end = e };
}

/// True when the word before `word_start` (skipping blanks) is FROM / JOIN.
fn afterFromOrJoin(line: []const u8, word_start: usize) bool {
    var i = word_start;
    while (i > 0 and (line[i - 1] == ' ' or line[i - 1] == '\t')) i -= 1;
    var j = i;
    while (j > 0 and isWordChar(line[j - 1])) j -= 1;
    if (i == j) return false;
    return std.ascii.eqlIgnoreCase(line[j..i], "FROM") or std.ascii.eqlIgnoreCase(line[j..i], "JOIN");
}

/// Table names may be qualified (`main.orders`): insert them quoted so
/// they parse as one identifier reference.
fn quoteTableName(buf: []u8, name: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, name, '.')) |dot| {
        return std.fmt.bufPrint(buf, "\"{s}\".\"{s}\"", .{ name[0..dot], name[dot + 1 ..] }) catch name;
    }
    return name;
}

// ----------------------------------------------------------------------
// Runtime state (shared by the native and TSX entries)
// ----------------------------------------------------------------------

/// Per-editor runtime cross-reference: the handlers carry it by pointer,
/// refreshed every render - the completion popup's candidates, the word
/// the popup stays closed for, and the stable per-item click slots.
/// Native apps leave `sink` null and set `onrun`; TSX sets `sink` +
/// `on_input` and a `sync`.
pub const SqlState = struct {
    field: *field_mod.State,
    tables: []const []const u8 = &.{},
    onrun: ?zui.Handler = null,
    // --- TSX wiring (null for native editors) ---
    sink: ?u.Sink = null,
    on_input: u32 = 0,
    submit_id: ?u32 = null,
    /// TSX `onContextMenu` handler: receives `x\ny\n<selected SQL>` so the
    /// app can open the rich editor menu at the pointer. 0 = keep the
    /// native minimal menu (native callers / gallery).
    context_id: u32 = 0,
    /// TSX `onCommandDone` handler: acknowledges a one-shot menu command so
    /// the app can clear the `command` prop (a remounted editor must not
    /// replay the previous command).
    command_done_id: u32 = 0,
    sync: ?*field_mod.Sync = null,
    /// This component's retained node: its subtree (from the previous
    /// frame) carries the laid-out paragraphs the caret is measured
    /// against.
    host: ?*node_mod.Node = null,
    // Font metrics (the fixed line grid): set from the props each render,
    // so the `fontSize` / `fontFamily` props work through to the rows,
    // gutter, caret and popup.
    font_family: []const u8 = "Consolas",
    font_size: f32 = 13.5,
    line_h: f32 = 21,
    gutter_w: f32 = 46,

    suggest: [max_suggestions]Suggestion = undefined,
    suggest_count: usize = 0,
    suggest_sel: usize = 0,
    /// Byte offset of the suggested word's start within the caret line.
    word_start: usize = 0,
    /// Word the popup stays closed for (Escape dismissal / just accepted).
    suppress: [48]u8 = undefined,
    suppress_len: usize = 0,
    /// Stable per-item click slots (owned by the state, so the pointers
    /// survive).
    click_slots: [max_suggestions]ItemClick = undefined,

    /// Point the field's hooks here: edits post to the TSX store (when
    /// wired), the submit gesture fires `onrun` (native) or the `onSubmit`
    /// handler (TSX).
    pub fn wire(self: *SqlState) void {
        self.field.hooks = .{
            .ctx = self,
            .on_edit = onEdited,
            .on_submit = onSubmitted,
        };
    }

    fn onEdited(ctx: *anyopaque, f: *field_mod.State) void {
        const self: *SqlState = @ptrCast(@alignCast(ctx));
        if (self.sink) |s| {
            if (self.on_input != 0) {
                // Publish every edit: the app keeps the live text outside
                // its reactive tabs signal, so this updates the run/save
                // source without re-rendering the tree.
                s.postText(s.ctx, self.on_input, f.buf.items);
                if (self.sync) |sy| sy.notePosted(f.buf.items);
            }
        }
    }

    fn onSubmitted(ctx: *anyopaque, _: *field_mod.State) void {
        const self: *SqlState = @ptrCast(@alignCast(ctx));
        if (self.onrun) |h| {
            h.func(h.data);
            return;
        }
        if (self.sink) |s| {
            if (self.on_input != 0) {
                // The submit gesture is wired through the same handler-id
                // channel: `onSubmit` rides on `on_input`'s sink.
                if (self.submit_id) |id| {
                    var h = s.handler(s.ctx, id);
                    var click_ev = zui.events.MouseEvent{};
                    h.func(h.data, &click_ev);
                }
            }
        }
    }

    pub const ItemClick = struct {
        st: *SqlState,
        index: usize,
    };

    fn acceptSuggestion(self: *SqlState, index: usize) void {
        if (index >= self.suggest_count) return;
        const item = self.suggest[index].text;
        const st = self.field;

        const r = ed.lineRange(st.buf.items, st.caret.row);
        const start = r.start + self.word_start;
        const end = r.start + st.caret.col;
        st.snapshot();
        ed.deleteBytes(&st.buf, start, end);
        st.caret.col = self.word_start;

        var quoted_buf: [256]u8 = undefined;
        const insert = quoteTableName(&quoted_buf, item);
        ed.insertAt(&st.buf, st.alloc, &st.caret, insert);

        // Keep the popup closed for this word until it changes again.
        const n = @min(item.len, self.suppress.len);
        std.mem.copyForwards(u8, self.suppress[0..n], item[0..n]);
        self.suppress_len = n;
        self.suggest_count = 0;
        self.suggest_sel = 0;
        st.edited();
    }
};

fn onPickSuggestion(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    _ = ev;
    const slot: *SqlState.ItemClick = @ptrCast(@alignCast(p));
    slot.st.acceptSuggestion(slot.index);
}

/// The key handler: the completion popup takes precedence while it is
/// open; everything else goes to the shared field handlers.
fn onKey(p: *anyopaque, ev: *zui.events.KeyEvent) void {
    const st: *SqlState = @ptrCast(@alignCast(p));
    const text = st.field.buf.items;
    const caret = &st.field.caret;

    if (st.suggest_count > 0) {
        switch (ev.key) {
            .up => {
                st.suggest_sel = (st.suggest_sel + st.suggest_count - 1) % st.suggest_count;
                return;
            },
            .down => {
                st.suggest_sel = (st.suggest_sel + 1) % st.suggest_count;
                return;
            },
            .enter => {
                if (!ev.mods.control) {
                    st.acceptSuggestion(st.suggest_sel);
                    return;
                }
            },
            .tab => {
                st.acceptSuggestion(st.suggest_sel);
                return;
            },
            .escape => {
                if (wordAt(text, caret.*)) |w| {
                    const r = ed.lineRange(text, caret.row);
                    const word = text[r.start + w.start .. r.start + w.end];
                    const n = @min(word.len, st.suppress.len);
                    std.mem.copyForwards(u8, st.suppress[0..n], word[0..n]);
                    st.suppress_len = n;
                }
                st.suggest_count = 0;
                return;
            },
            else => {},
        }
    }

    if (ev.key == .f5) {
        if (st.onrun) |h| h.func(h.data);
        return;
    }

    field_mod.State.onKey(@ptrCast(st.field), ev);
}

/// The caret placement for a mouse position over the styled spans: hit test
/// the line rows (their absolute boxes already account for the scroll
/// offset), then map the position x onto the span paragraphs. Returns the
/// absolute byte offset, or null when the point is off every row.
fn hitOffset(st: *SqlState, ev: *zui.events.MouseEvent) ?usize {
    const text = st.field.buf.items;
    const sc = st.field.prev_root orelse return null;

    for (sc.children.items) |k| {
        if (k.style.position != .absolute) continue;
        const b = k.bounds();
        if (ev.y < b.top or ev.y >= b.bottom) continue;
        const row: usize = @intFromFloat(@max(@round((k.style.top orelse 0) / st.line_h), 0));
        const r = ed.lineRange(text, row);
        const x_in_line = @max(ev.x - b.left - st.gutter_w, 0);

        var xsum: f32 = 0;
        var line_off: usize = 0;
        for (k.children.items) |child| {
            if (child.kind != .text) continue;
            const para = child.paragraph orelse break;
            const span_len = if (child.text) |t| t.len else 0;
            // Glyph extent, not the layout constraint.
            const w = para.maxIntrinsicWidth();
            if (x_in_line <= xsum + w) {
                const span_text = child.text.?[0..span_len];
                const raw = para.glyphPosition(x_in_line - xsum, 10);
                const max_units = ed.utf16Len(span_text);
                const units: usize = if (raw < 0) 0 else @min(@as(usize, @intCast(raw)), max_units);
                return r.start + line_off + ed.utf8AtUtf16(span_text, units);
            }
            xsum += w;
            line_off += span_len;
        }
        // Past the end of the line.
        return r.start + r.len();
    }
    return null;
}

/// Selection press: plant the anchor (or collapse the caret) at the clicked
/// offset - the same contract as `field.State.onMouseDown`, over this
/// renderer's own span layout.
fn onMouseDown(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *SqlState = @ptrCast(@alignCast(p));
    if (ev.button != .left) return;
    // Skipped while the IME is composing (see field.State.onMouseDown).
    if (zui.ime.preedit() != null) return;
    const pos = hitOffset(st, ev) orelse return;
    st.field.typing_run = false;
    st.field.mouse_down = true;
    st.field.sel.anchor = pos;
    st.field.sel.active = false;
    st.field.caret = ed.caretForOffset(st.field.buf.items, pos);
    ed.syncSelection(&st.field.sel, pos);
}

/// Selection drag: the dispatcher captures the moves onto this editor's
/// chain after its mousedown, so they keep flowing while the cursor leaves
/// the box.
fn onMouseMove(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *SqlState = @ptrCast(@alignCast(p));
    if (ev.button != .left) return;
    if (!st.field.mouse_down) return;
    if (zui.ime.preedit() != null) return;
    const pos = hitOffset(st, ev) orelse return;
    if (pos != st.field.sel.anchor) st.field.sel.active = true;
    st.field.caret = ed.caretForOffset(st.field.buf.items, pos);
    ed.syncSelection(&st.field.sel, pos);
}

fn onMouseUp(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *SqlState = @ptrCast(@alignCast(p));
    if (ev.button != .left) return;
    if (!st.field.mouse_down) return;
    st.field.mouse_down = false;
    st.field.sel.active = !st.field.sel.isEmpty();
}

/// The right-click menu: the standard text edits over this editor's
/// selection (the same actions the plain field offers, for this renderer).
/// The popup is the framework layer (`ui.openContextMenu`); the actions run
/// against the field state like their Ctrl+X/C/V/A twins - no edit goes
/// through until the menu has closed.
fn onContextMenu(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *SqlState = @ptrCast(@alignCast(p));
    const field = st.field;
    if (st.context_id != 0) {
        if (st.sink) |sink| {
            const alloc = sink.alloc(sink.ctx);
            const selected = field.sel.slice(field.buf.items);
            const msg = std.fmt.allocPrint(alloc, "{d:.1}\n{d:.1}\n{s}", .{ ev.x, ev.y, selected }) catch return;
            defer alloc.free(msg);
            sink.postText(sink.ctx, st.context_id, msg);
            return;
        }
    }
    zui.widgets.openContextMenu(ev.x, ev.y, &.{
        .{
            .label = "剪切",
            .disabled = field.sel.isEmpty(),
            .handler = .{ .func = struct {
                fn f(q: *anyopaque) void {
                    const s: *field_mod.State = @ptrCast(@alignCast(q));
                    const sel = s.sel.slice(s.buf.items);
                    if (sel.len == 0) return;
                    _ = zui.skia.clipboardSetText(sel);
                    s.snapshot();
                    s.cutSelection();
                    s.edited();
                }
            }.f, .data = field },
        },
        .{
            .label = "复制",
            .disabled = field.sel.isEmpty(),
            .handler = .{ .func = struct {
                fn f(q: *anyopaque) void {
                    const s: *field_mod.State = @ptrCast(@alignCast(q));
                    const sel = s.sel.slice(s.buf.items);
                    if (sel.len > 0) _ = zui.skia.clipboardSetText(sel);
                }
            }.f, .data = field },
        },
        .{
            .label = "粘贴",
            .handler = .{ .func = struct {
                fn f(q: *anyopaque) void {
                    const s: *field_mod.State = @ptrCast(@alignCast(q));
                    var buf: [16384]u8 = undefined;
                    const pasted = zui.skia.clipboardGetText(&buf);
                    if (pasted.len == 0) return;
                    s.snapshot();
                    s.cutSelection();
                    ed.insertAt(&s.buf, s.alloc, &s.caret, pasted);
                    s.edited();
                }
            }.f, .data = field },
        },
        .{ .separator = true },
        .{
            .label = "全选",
            .handler = .{ .func = struct {
                fn f(q: *anyopaque) void {
                    const s: *field_mod.State = @ptrCast(@alignCast(q));
                    s.selectAll();
                }
            }.f, .data = field },
        },
    });
}

// ----------------------------------------------------------------------
// Rendering (spans + gutter + popup)
// ----------------------------------------------------------------------

const item_h: f32 = 22;

/// Native entry point: the app owns `state` (a `field.State`) and renders
/// the SQL editor from it every frame.
pub fn editor(ctx: *zui.Context, props: Props) element_mod.Element {
    var st = ctx.useState(SqlState, .{ .field = props.state });
    st.ptr.tables = props.tables;
    st.ptr.onrun = props.onrun;
    st.ptr.host = ctx.node;
    st.ptr.font_family = props.font_family;
    st.ptr.font_size = props.font_size;
    st.ptr.line_h = @max(props.font_size * 1.55, 16);
    st.ptr.wire();
    return renderEditor(ctx, st.ptr, props.state, editorPalette(props.theme).bg, props.theme);
}

pub const Props = struct {
    state: *field_mod.State,
    /// Table names of connected sources, for the completion popup.
    tables: []const []const u8 = &.{},
    /// Fired on Ctrl+Enter / F5.
    onrun: ?zui.Handler = null,
    /// The editor color theme (the app passes it through the <SqlEditor>
    /// element's `theme` prop; defaults to light).
    theme: EditorTheme = .light,
};

fn renderEditor(ctx: *zui.Context, st: *SqlState, f: *field_mod.State, background: u32, theme: EditorTheme) element_mod.Element {
    const palette = editorPalette(theme);
    const text = f.buf.items;
    const total = ed.lineCount(text);

    // The retained scroll container of the previous frame: the focused
    // flag, the scroll offset and every glyph measurement read it. Also
    // stored on the field for the handlers - `onMouse` places the caret
    // against these laid-out rows, which run before the next render
    // rebuilds them.
    const prev = scrollRect(st.host);
    f.prev_root = prev;

    // Keep the caret row in view: typing or moving the caret past the
    // bottom (or above the top) scrolls the container along, so the caret
    // bar and the IME anchor never leave the visible slice.
    if (prev) |sc| {
        if (sc.scroll) |*s| {
            if (s.viewport_h > 0) {
                const caret_top_y = @as(f32, @floatFromInt(f.caret.row)) * st.line_h;
                const caret_bottom_y = caret_top_y + st.line_h;
                if (caret_bottom_y > s.offset + s.viewport_h) {
                    s.offset = caret_bottom_y - s.viewport_h;
                } else if (caret_top_y < s.offset) {
                    s.offset = caret_top_y;
                }
            }
        }
    }

    // Visible slice from the retained scroll container.
    var offset: f32 = 0;
    var viewport_h: f32 = 0;
    if (prev) |sc| {
        offset = sc.scroll.?.offset;
        viewport_h = sc.scroll.?.viewport_h;
    }
    const focused = if (prev) |sc| sc.focused else false;

    // The IME document host (the store edits this field's buffer like the
    // Input's) and the composition anchor under the caret.
    field_mod.registerTsf(ctx, f, prev, focused);

    const first_raw = if (viewport_h > 0) @floor(offset / st.line_h) else 0;
    var first: usize = if (first_raw < 0) 0 else @as(usize, @intFromFloat(first_raw));
    var visible: usize = if (viewport_h > 0)
        @as(usize, @intFromFloat(@ceil(viewport_h / st.line_h))) + 2
    else
        40;
    if (visible > total) visible = total;
    if (first + visible > total) first = total -| visible;

    const phase = @divFloor(skia.millis(), 530);
    // The caret blinks; the current-line band does not. Keeping them on one
    // flag made the whole line flash with the caret (the band vanished on
    // every off phase) - the band is a steady focus cue, the caret is the
    // only blinking part.
    const caret_visible = focused and @mod(phase, 2) == 0;

    // ---- completion popup state (recomputed every render) ---------------
    var popup_left: f32 = 0;
    var popup_top: f32 = 0;
    var show_popup = false;
    if (focused) {
        if (wordAt(text, f.caret)) |w| {
            const r = ed.lineRange(text, f.caret.row);
            const line = text[r.start..r.end];
            const word = line[w.start..w.end];
            const suppressed = st.suppress_len > 0 and
                std.ascii.eqlIgnoreCase(st.suppress[0..st.suppress_len], word);
            if (!suppressed and word.len >= 1) {
                const items = collectSuggestions(ctx.arena, word, st.tables, afterFromOrJoin(line, w.start));
                if (items.len > 0) {
                    const popup_h = @as(f32, @floatFromInt(items.len)) * item_h + 8;
                    const cx = caretX(st.host, f.caret.row, f.caret.col, text);
                    var top = 4 + (@as(f32, @floatFromInt(f.caret.row)) + 1) * st.line_h - offset;
                    if (top + popup_h > viewport_h and viewport_h > 0) {
                        top = 4 + @as(f32, @floatFromInt(f.caret.row)) * st.line_h - offset - popup_h;
                    }
                    if (top >= 0 and (viewport_h == 0 or top + popup_h <= viewport_h)) {
                        show_popup = true;
                        popup_left = @min(st.gutter_w + cx, @max(@as(f32, 480) - 280, st.gutter_w));
                        popup_top = top;
                        st.suggest_count = items.len;
                        st.suggest_sel = @min(st.suggest_sel, items.len - 1);
                        st.word_start = w.start;
                        for (items, 0..) |item, i| {
                            if (i >= max_suggestions) break;
                            st.suggest[i] = item;
                            st.click_slots[i] = .{ .st = st, .index = i };
                        }
                    }
                }
            }
            if (!show_popup) st.suggest_count = 0;
        } else {
            st.suggest_count = 0;
            st.suppress_len = 0;
        }
    } else {
        st.suggest_count = 0;
    }

    // ---- lines ------------------------------------------------------------
    const children = ctx.arena.alloc(element_mod.Element, visible + 1) catch return .{ .none = {} };
    children[0] = ui.rect(ctx, .{
        .style = .{ .height = @as(f32, @floatFromInt(total)) * st.line_h, .width = 0 },
    });

    var vi: usize = 0;
    while (vi < visible) : (vi += 1) {
        const row = first + vi;
        const r = ed.lineRange(text, row);
        const line = text[r.start..r.end];

        // The band belongs to the focused caret row and stays lit while the
        // editor has focus; only the caret bar follows `caret_visible`.
        const is_caret_row = focused and row == f.caret.row;
        const cx = if (is_caret_row) caretX(st.host, row, f.caret.col, text) else 0;

        // The selection highlight, clipped to this line's byte range. The
        // plain field paints it inline; this renderer draws it per token
        // span (each span gets the overlap in UTF-16 units).
        var sel_lo: usize = 0;
        var sel_hi: usize = 0;
        if (f.sel.active and !f.sel.isEmpty()) {
            sel_lo = @max(f.sel.start, r.start);
            sel_hi = @min(f.sel.end, r.end);
            if (sel_lo >= sel_hi) {
                sel_lo = 0;
                sel_hi = 0;
            }
        }

        const gutter = ui.text(.{
            .color = palette.gutter,
            .font_size = st.font_size,
            .font_family = st.font_family,
            .text_align = .right,
        }, std.fmt.allocPrint(ctx.arena, "{d}", .{row + 1}) catch "?");

        // Styled spans; each becomes its own text element in the line row.
        var spans: [max_spans]Span = undefined;
        const span_count = tokenizeLine(line, &spans);

        const line_children = ctx.arena.alloc(element_mod.Element, span_count + 2) catch return .{ .none = {} };
        line_children[0] = ui.rect(ctx, .{
            .style = .{ .width = st.gutter_w, .flex_shrink = 0 },
            .children = ctx.arena.dupe(element_mod.Element, &.{gutter}) catch return .{ .none = {} },
        });
        for (spans[0..span_count], 0..) |span, si| {
            var span_style = zui.element.Style{
                .color = tokenColor(span.kind, palette),
                .font_size = st.font_size,
                .font_family = st.font_family,
                .no_wrap = true,
                .flex_shrink = 0,
            };
            if (sel_hi > sel_lo) {
                const ov_s = @max(sel_lo, r.start + span.start);
                const ov_e = @min(sel_hi, r.start + span.end);
                if (ov_s < ov_e) {
                    span_style.selection = .{
                        .start = ed.utf16Len(line[span.start..(ov_s - r.start)]),
                        .end = ed.utf16Len(line[span.start..(ov_e - r.start)]),
                    };
                }
            }
            line_children[1 + si] = ui.text(span_style, line[span.start..span.end]);
        }
        line_children[span_count + 1] = if (is_caret_row and caret_visible)
            .{ .rect = .{
                .style = .{
                    .position = .absolute,
                    .left = st.gutter_w + cx,
                    .top = 2.5,
                    .width = 1.6,
                    .height = st.line_h - 5,
                    .background = palette.caret,
                    .flex_shrink = 0,
                },
            }}
        else
            .{ .none = {} };

        children[vi + 1] = .{ .rect = .{
            .style = .{
                .position = .absolute,
                .left = 0,
                .right = 0,
                .top = @as(f32, @floatFromInt(row)) * st.line_h,
                .height = st.line_h,
                .direction = .row,
                .align_items = .flex_start,
                .background = if (is_caret_row) palette.caret_row else 0,
            },
            .children = line_children,
        }};
    }

    const editor_area = ui.rect(ctx, .{
        .style = .{
            .flex_grow = 1,
            .scroll = .{ .pin = .top, .anchor = 0 },
            .background = background,
            .padding = .{ .top = 4, .bottom = 4 },
        },
        .focusable = true,
        .focus_sticky = true,
        .cursor = .ibeam,
        .onchar = .{ .func = field_mod.State.onChar, .data = f },
        .onkeydown = .{ .func = onKey, .data = st },
        .onmousedown = .{ .func = onMouseDown, .data = st },
        .onmousemove = .{ .func = onMouseMove, .data = st },
        .onmouseup = .{ .func = onMouseUp, .data = st },
        .oncontextmenu = .{ .func = onContextMenu, .data = st },
        .children = children,
    });

    // ---- popup ------------------------------------------------------------
    var popup: element_mod.Element = .{ .none = {} };
    if (show_popup) {
        const popup_children = ctx.arena.alloc(element_mod.Element, st.suggest_count) catch return .{ .none = {} };
        for (st.suggest[0..st.suggest_count], 0..) |item, i| {
            const selected = i == st.suggest_sel;
            popup_children[i] = ui.rect(ctx, .{
                .style = .{
                    .height = item_h,
                    .direction = .row,
                    .align_items = .center,
                    .gap = 10,
                    .padding = .{ .left = 10, .right = 10 },
                    .background = if (selected) palette.popup_selected_bg else 0,
                    .border = .{ .bottom = 1 },
                    .border_color = palette.popup_bottom_border,
                },
                .onclick = .{ .func = onPickSuggestion, .data = &st.click_slots[i] },
                .cursor = .hand,
                .children = ctx.arena.dupe(element_mod.Element, &.{
                    ui.text(.{
                        .color = if (selected) palette.popup_selected_text else palette.popup_text,
                        .font_size = 12.5,
                        .font_family = st.font_family,
                        .no_wrap = true,
                        .flex_grow = 1,
                    }, item.text),
                    ui.text(.{
                        .color = palette.popup_hint,
                        .font_size = 10.5,
                    }, item.hint),
                }) catch return .{ .none = {} },
            });
        }
        popup = .{ .rect = .{
            .style = .{
                .position = .absolute,
                .left = popup_left,
                .top = popup_top,
                .width = 280,
                .background = palette.popup_bg,
                .border = .all(1),
                .border_color = palette.popup_border,
                .border_radius = 8,
                .direction = .column,
                .overflow = .hidden,
                .padding = .{ .top = 4, .bottom = 4 },
            },
            .children = popup_children,
        }};
    }

    // The wrapper hosts the popup as an absolute sibling of the scroll
    // container, so it floats above the text and never scrolls.
    // The composition anchor rides on the same retained rows (the first
    // span of the caret row is the label the band hangs on).
    field_mod.tsfAnchor(ctx, f, prev, st.line_h, st.font_size, focused);

    return ui.column(ctx, .{
        .style = .{ .flex_grow = 1, .background = background },
        .children = ctx.arena.dupe(element_mod.Element, &.{ editor_area, popup }) catch
            return .{ .none = {} },
    });
}

// ----------------------------------------------------------------------
// TSX entry
// ----------------------------------------------------------------------

/// Per-node state for the TSX-driven editor: the field, the controlled
/// -value sync and the completion state, all in a zui hook (it survives
/// reconciliation without a registry).
const TsxState = struct {
    alloc: std.mem.Allocator = undefined,
    field: field_mod.State = undefined,
    sync: field_mod.Sync = undefined,
    sql: SqlState = undefined,
    inited: bool = false,
    /// Owned copies of the node's `tables` (the JSON strings die with the
    /// tree arena; the popup reads them between frames).
    tables: std.ArrayList([]u8) = .empty,
    tables_sig: u64 = 0,
    /// The last `command.seq` executed: the prop stays set across renders,
    /// so the sequence number makes each menu command run exactly once.
    last_command_seq: u64 = 0,

    fn ensureInit(self: *TsxState, alloc: std.mem.Allocator) void {
        if (self.inited) return;
        self.alloc = alloc;
        self.field = field_mod.State.init(alloc);
        self.sync = field_mod.Sync.init(alloc);
        self.sql = .{ .field = &self.field };
        self.inited = true;
    }
};

/// The TSX menu cannot mutate this native buffer directly, so its edit
/// items are delivered as one-shot commands through the `command` prop.
fn applyCommand(st: *TsxState, kind: []const u8, text: []const u8) void {
    const f = &st.field;
    f.typing_run = false;
    if (std.mem.eql(u8, kind, "selectAll")) {
        f.selectAll();
        return;
    }
    if (std.mem.eql(u8, kind, "cut")) {
        const selected = f.sel.slice(f.buf.items);
        if (selected.len == 0) return;
        _ = zui.skia.clipboardSetText(selected);
        f.snapshot();
        f.cutSelection();
        f.edited();
        return;
    }
    if (std.mem.eql(u8, kind, "paste")) {
        var buf: [16384]u8 = undefined;
        const pasted = zui.skia.clipboardGetText(&buf);
        if (pasted.len == 0) return;
        f.snapshot();
        f.cutSelection();
        ed.insertAt(&f.buf, f.alloc, &f.caret, pasted);
        f.edited();
        return;
    }
    if (std.mem.eql(u8, kind, "replaceSelection")) {
        f.snapshot();
        f.cutSelection();
        ed.insertAt(&f.buf, f.alloc, &f.caret, text);
        f.edited();
        return;
    }
    if (std.mem.eql(u8, kind, "undo")) {
        if (f.history.pop()) |snap| {
            f.buf.clearRetainingCapacity();
            f.buf.appendSlice(f.alloc, snap) catch {};
            f.alloc.free(snap);
            ed.clampCaret(f.buf.items, &f.caret);
            f.sel.active = false;
            f.edited();
        }
    }
}

/// Registry entry: `{ type: "SqlEditor", key, text?, tables?, onInput?,
/// onSubmit? }` - a controlled component whose buffer lives here and whose
/// edits post back through `onInput`.
pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    var st = ctx.useState(TsxState, .{});
    st.ptr.ensureInit(ctx.node.allocator);

    // Handler ids are refreshed from the committed node on every build.
    st.ptr.sql.sink = sink;
    st.ptr.sql.on_input = handlerId(obj.get("onInput"));
    st.ptr.sql.submit_id = handlerId(obj.get("onSubmit"));
    st.ptr.sql.context_id = handlerId(obj.get("onContextMenu"));
    st.ptr.sql.command_done_id = handlerId(obj.get("onCommandDone"));
    st.ptr.sql.sync = &st.ptr.sync;
    // This component's retained node: `renderEditor` finds the previous
    // frame's scroll container through it (the focused flag, the scroll
    // offset, the caret/popup measurements). The native entry sets the
    // same field; without it the editor never sees focus and never shows
    // its caret or popup.
    st.ptr.sql.host = ctx.node;

    // Tables: keep owned copies, refreshed when the JSON list changes.
    updateTables(st.ptr, obj.get("tables"));
    st.ptr.sql.tables = st.ptr.tables.items;

    // Font props (`fontSize` / `fontFamily`) - the line grid follows the
    // font size so the caret and click math stays coherent.
    st.ptr.sql.font_family = u.str(obj, "fontFamily") orelse "Consolas";
    st.ptr.sql.font_size = u.num(obj, "fontSize") orelse 13.5;
    st.ptr.sql.line_h = @max(st.ptr.sql.font_size * 1.55, 16);
    st.ptr.sql.wire();

    const value = u.str(obj, "text") orelse (u.str(obj, "value") orelse "");
    const f = &st.ptr.field;
    const adopt = st.ptr.sync.shouldAdopt(f.buf.items, value);
    if (adopt) f.adopt(value);
    // Record every reconciled value, including an echo that is behind the
    // native buffer. The store can commit one intermediate text (v2) and
    // then render that same value for several frames while the user has
    // already typed v3; the first v2 was recognized as the pending echo,
    // but the repeat would otherwise look like an external change and be
    // adopted - the character vanished, the caret rolled back, then the
    // next commit restored it. The stale-value guard needs this marker on
    // the echo path too.
    st.ptr.sync.noteSeen(value);

    // One-shot editor commands from the rich TSX context menu (cut /
    // paste / undo / ...). Run after the controlled-value sync so the
    // command is not adopted away by the same frame's stale `text` prop.
    if (obj.get("command")) |cmd_val| {
        if (cmd_val == .object) {
            const cm = cmd_val.object;
            const seq_f = u.num(cm, "seq") orelse 0;
            if (seq_f > 0) {
                const seq: u64 = @intFromFloat(seq_f);
                if (seq != st.ptr.last_command_seq) {
                    st.ptr.last_command_seq = seq;
                    applyCommand(
                        st.ptr,
                        u.str(cm, "kind") orelse "",
                        u.str(cm, "text") orelse "",
                    );
                    if (st.ptr.sql.command_done_id != 0) {
                        if (st.ptr.sql.sink) |s| {
                            s.postText(s.ctx, st.ptr.sql.command_done_id, "ok");
                        }
                    }
                }
            }
        }
    }

    var style = u.style(obj);
    const theme_name = u.str(obj, "theme") orelse "light";
    const theme: EditorTheme = if (std.mem.eql(u8, theme_name, "dark")) .dark else .light;
    if (style.background == 0) style.background = editorPalette(theme).bg;

    return renderEditor(ctx, &st.ptr.sql, f, style.background, theme);
}

fn handlerId(v: ?std.json.Value) u32 {
    const val = v orelse return 0;
    return switch (val) {
        .integer => |i| @intCast(i),
        .float => |fl| @intFromFloat(fl),
        else => 0,
    };
}

fn updateTables(st: *TsxState, v: ?std.json.Value) void {
    const arr = switch (v orelse return) {
        .array => |a| a,
        else => return,
    };
    // Rebuild the owned list when the names changed (a cheap compare first:
    // the table list rarely changes).
    var same = st.tables.items.len == arr.items.len;
    if (same) {
        for (arr.items, 0..) |item, i| {
            if (item != .string or !std.mem.eql(u8, item.string, st.tables.items[i])) {
                same = false;
                break;
            }
        }
    }
    if (same) return;
    for (st.tables.items) |t| st.alloc.free(t);
    st.tables.clearRetainingCapacity();
    for (arr.items) |item| {
        if (item == .string) {
            if (st.alloc.dupe(u8, item.string)) |copy| {
                st.tables.append(st.alloc, copy) catch st.alloc.free(copy);
            } else |_| {}
        }
    }
}

// ----------------------------------------------------------------------
// Retained-tree measurement (span-aware)
// ----------------------------------------------------------------------

/// This component's retained subtree: the editor scroll rect. Handles the
/// wrapper column shape (root column -> [editor scroll rect, popup?]).
fn scrollRect(host: ?*node_mod.Node) ?*node_mod.Node {
    const comp = host orelse return null;
    const root = comp.child orelse return null;
    if (root.scroll != null) return root;
    for (root.children.items) |c| {
        if (c.scroll != null) return c;
    }
    return null;
}

/// Walk the text children (spans) of line `row`, accumulating widths, and
/// return the caret x for byte offset `col` within the line.
fn caretX(host: ?*node_mod.Node, row: usize, col: usize, text: []const u8) f32 {
    const sc = scrollRect(host) orelse return 0;
    const kids = sc.children.items;
    const idx = row + 1; // [0] is the sizing spacer
    if (idx >= kids.len) return 0;
    const r = ed.lineRange(text, row);
    const target = r.start + col;

    var x: f32 = 0;
    var offset = r.start;
    for (kids[idx].children.items) |child| {
        if (child.kind != .text) continue; // [0] is the gutter rect
        const para = child.paragraph orelse return x;
        const span_len = if (child.text) |t| t.len else 0;
        if (offset + span_len >= target) {
            const local = target - offset;
            const units = ed.utf16Len(child.text.?[0..@min(local, span_len)]);
            // The range may split into several rects (Skia returns one per
            // glyph run - ASCII prefix vs CJK, etc.), so the buffer must hold
            // all of them; the last rect's right edge is the caret position.
            var boxes: [64]f32 = undefined;
            const got = para.rectsForRange(0, units, &boxes);
            if (got == 0) return x;
            return x + boxes[(got - 1) * 4 + 2];
        }
        // maxIntrinsicWidth is the glyph extent; `width()` reports the
        // layout constraint (intrinsic + the line-breaker slack), which
        // would drift the caret further right with every span.
        x += para.maxIntrinsicWidth();
        offset += span_len;
    }
    return x;
}
