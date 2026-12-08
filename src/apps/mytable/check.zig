//! Headless check of zui_mytable (the database manager): the docked shell
//! boots, the seeded workspace restores one query tab (and runs its SQL),
//! the catalog tree lists the local tables through its 表 / 列 folders, a
//! table click opens its tab, a table's expander loads its columns, the
//! "+" opens a query tab and its ✕ closes it, the sidebar search filters
//! the tree, the projects dock lists scripts and sources, the menus and
//! theme flips work, the connection wizard opens and closes, and a
//! right-click in the SQL editor opens the text-edit menu.
//!
//! The check seeds `%APPDATA%\MyTable\mytable_workspace.json` with one tab
//! (title 检查标签, an aggregate over sales) - the app restores and runs
//! it at startup. The file is restored afterwards, like the sources file
//! in the bin check.
//!
//!   zig build mytable-check

const std = @import("std");
const builtin = @import("builtin");
const zui = @import("zui");
const zsx = @import("zsx");
const node_mod = zui.node;
const win32 = zui.win32;

const engine_mod = @import("engine").engine;
const ops = @import("engine").host_ops;

const app_js = @import("zsx_mytable_app_js").source;

const Root = struct {
    pub const Props = struct { host: *zsx.Host };

    pub fn render(ctx: *zui.Context, props: Props) zui.Element {
        ops.deliverReplies(props.host);
        return props.host.element(ctx);
    }
};

const w32 = std.os.windows;

extern "kernel32" fn WriteFile(
    hFile: w32.HANDLE,
    lpBuffer: [*]const u8,
    nNumberOfBytesToWrite: u32,
    lpNumberOfBytesWritten: *u32,
    lpOverlapped: ?*anyopaque,
) callconv(.c) w32.BOOL;

/// Blocking wait (the caret's blink cycle is wall-clock gated).
extern "kernel32" fn Sleep(milliseconds: u32) callconv(.c) void;

fn say(msg: []const u8) void {
    if (builtin.os.tag == .windows) {
        var written: u32 = 0;
        _ = WriteFile(w32.peb().ProcessParameters.hStdError, msg.ptr, @intCast(msg.len), &written, null);
        return;
    }
    var off: usize = 0;
    while (off < msg.len) {
        const n = std.c.write(2, msg.ptr + off, msg.len - off);
        if (n <= 0) break;
        off += @intCast(n);
    }
}

fn sleepMs(ms: u32) void {
    if (builtin.os.tag == .windows) {
        _ = Sleep(ms);
        return;
    }
    var ts: std.c.timespec = .{
        .sec = @intCast(ms / 1000),
        .nsec = @intCast((ms % 1000) * 1_000_000),
    };
    _ = std.c.nanosleep(&ts, null);
}

fn sayF(comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch "FAIL: message too long\n";
    say(msg);
}

/// Recursively collect every node in the retained tree.
fn collect(n: *node_mod.Node, list: *std.ArrayList(*node_mod.Node)) !void {
    try list.append(std.heap.page_allocator, n);
    if (n.child) |c| try collect(c, list);
    for (n.children.items) |c| try collect(c, list);
}

/// The header view that contains `text_node` (the nearest rect ancestor
/// whose key matches a menu label).
fn findViewAncestor(text_node: *node_mod.Node) ?*node_mod.Node {
    var p = text_node.parent;
    while (p) |node| {
        if (node.kind == .rect and node.key != null) return node;
        p = node.parent;
    }
    return null;
}

/// True when `ancestor` is `node` or one of its parents.
fn isAncestor(ancestor: *node_mod.Node, node: *node_mod.Node) bool {
    var p: ?*node_mod.Node = node;
    while (p) |cur| {
        if (cur == ancestor) return true;
        p = cur.parent;
    }
    return false;
}

/// The x of the rail/editor split divider (the vertical 5px bar with the
/// resize cursor below the top bars), or null when it is not laid out.
fn railDividerX(application: *zui.App) ?f32 {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    collect(application.root_node, &nodes) catch return null;
    for (nodes.items) |n| {
        if (n.cursor == .hresize and n.layout.w <= 6 and n.layout.h > 200 and n.layout.y > 30) {
            return n.layout.x + n.layout.w / 2;
        }
    }
    return null;
}

/// The caret bar's absolute x (1.6 px wide, caret-blue, in the editor),
/// or null when no caret bar is on screen (blink parity off). Scoped to the
/// `mytable-editor` component: the shell now also carries thin brand-colored
/// rects (the active tab's marker), which a global color+width scan would
/// mistake for the caret.
fn caretBarX(application: *zui.App) ?f32 {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    collect(application.root_node, &nodes) catch return null;
    var editor: ?*node_mod.Node = null;
    for (nodes.items) |n| {
        if (n.kind != .component) continue;
        if (n.key == null or !std.mem.eql(u8, n.key.?, "mytable-editor")) continue;
        editor = n;
        break;
    }
    const root = editor orelse return null;
    var inside: std.ArrayList(*node_mod.Node) = .empty;
    defer inside.deinit(std.heap.page_allocator);
    collect(root, &inside) catch return null;
    for (inside.items) |n| {
        if (n.kind != .rect) continue;
        if (n.style.background != 0xFF2563EB) continue;
        const w = n.style.width orelse continue;
        if (w < 1 or w > 4) continue;
        return n.layout.x;
    }
    return null;
}

/// Pump frames (with real waits, so the caret's blink cycle flips) until
/// the bar is visible - the same blink-jitter the caret poll handles.
fn waitCaretX(application: *zui.App, max_ms: u32) !?f32 {
    var waited: u32 = 0;
    while (waited < max_ms) : (waited += 30) {
        try application.frame();
        if (caretBarX(application)) |x| return x;
        sleepMs(30);
    }
    return null;
}

/// Every text content in the tree, in document order.
fn collectTexts(root: *node_mod.Node) std.ArrayList([]const u8) {
    var list: std.ArrayList([]const u8) = .empty;
    appendTexts(root, &list) catch {};
    return list;
}

fn appendTexts(n: *node_mod.Node, list: *std.ArrayList([]const u8)) !void {
    if (n.text) |t| try list.append(std.heap.page_allocator, t);
    if (n.child) |c| try appendTexts(c, list);
    for (n.children.items) |c| try appendTexts(c, list);
}

/// Find the editor area rect (focusable, ibeam, context-menu hook) inside
/// a component subtree.
fn findEditorRect(n: *node_mod.Node) ?*node_mod.Node {
    if (n.kind == .rect and n.focusable and n.cursor == .ibeam and n.oncontextmenu != null) return n;
    if (n.child) |c| {
        if (findEditorRect(c)) |r| return r;
    }
    for (n.children.items) |c| {
        if (findEditorRect(c)) |r| return r;
    }
    return null;
}

/// Pump frames until the tree carries `needle` as some text content.
fn expectText(application: *zui.App, needle: []const u8, max_frames: usize) !void {
    var i: usize = 0;
    while (i < max_frames) : (i += 1) {
        try application.frame();
        var texts = collectTexts(application.root_node);
        defer texts.deinit(std.heap.page_allocator);
        for (texts.items) |t| {
            if (std.mem.indexOf(u8, t, needle) != null) return;
        }
        if (i == 0) {}
    }
    return error.TextMissing;
}

/// Pump frames until `needle` has vanished from the tree's texts.
fn expectGone(application: *zui.App, needle: []const u8, max_frames: usize) !void {
    var i: usize = 0;
    while (i < max_frames) : (i += 1) {
        try application.frame();
        var texts = collectTexts(application.root_node);
        defer texts.deinit(std.heap.page_allocator);
        var saw = false;
        for (texts.items) |t| {
            if (std.mem.indexOf(u8, t, needle) != null) saw = true;
        }
        if (!saw) return;
    }
    return error.TextStillThere;
}

/// The waited twin of `expectText`: the zsx engine thread commits the new
/// tree asynchronously, and the larger component bundle can need actual
/// scheduling time between frames (headless frames alone can outrun it).
fn expectTextWaited(application: *zui.App, needle: []const u8, max_ms: u32) !void {
    var waited: u32 = 0;
    while (waited < max_ms) : (waited += 30) {
        try application.frame();
        var texts = collectTexts(application.root_node);
        defer texts.deinit(std.heap.page_allocator);
        for (texts.items) |t| {
            if (std.mem.indexOf(u8, t, needle) != null) return;
        }
        sleepMs(30);
    }
    {
        var texts = collectTexts(application.root_node);
        defer texts.deinit(std.heap.page_allocator);
        for (texts.items) |t| {
            if (std.mem.indexOf(u8, t, "行/页") != null or std.mem.indexOf(u8, t, " / ") != null or
                std.mem.indexOf(u8, t, "保存") != null or std.mem.indexOf(u8, t, "已") != null or
                std.mem.indexOf(u8, t, "错误") != null or std.mem.indexOf(u8, t, "失败") != null or std.mem.indexOf(u8, t, "执行") != null or std.mem.indexOf(u8, t, "更新") != null)
                sayF("  text: '{s}'\n", .{t});
        }
    }
    sayF("FAIL: text '{s}' missing\n", .{needle});
    return error.TextMissing;
}

/// Number of text nodes exactly equal to `needle`.
fn textCount(application: *zui.App, needle: []const u8) usize {
    var texts = collectTexts(application.root_node);
    defer texts.deinit(std.heap.page_allocator);
    var count: usize = 0;
    for (texts.items) |t| {
        if (std.mem.eql(u8, t, needle)) count += 1;
    }
    return count;
}

/// Wait until exactly `want` text nodes carry `needle` (an inline editor
/// duplicates the cell value while it is open).
fn expectTextCountWaited(application: *zui.App, needle: []const u8, want: usize, max_ms: u32) !void {
    var waited: u32 = 0;
    while (waited < max_ms) : (waited += 30) {
        try application.frame();
        if (textCount(application, needle) == want) return;
        sleepMs(30);
    }
    return error.TextCountMismatch;
}

/// Pump frames for `max_ms` and fail if any of `needles` appears. Used for
/// "this must not happen" assertions (an unchanged blur must not trigger a
/// reloading state or an UPDATE status).
fn expectNeverTexts(application: *zui.App, needles: []const []const u8, max_ms: u32) !void {
    var waited: u32 = 0;
    while (waited < max_ms) : (waited += 30) {
        try application.frame();
        for (needles) |needle| {
            if (textCount(application, needle) > 0) return error.UnexpectedText;
        }
        sleepMs(30);
    }
}

/// The waited twin of `expectGone`.
fn expectGoneWaited(application: *zui.App, needle: []const u8, max_ms: u32) !void {
    var waited: u32 = 0;
    while (waited < max_ms) : (waited += 30) {
        try application.frame();
        var texts = collectTexts(application.root_node);
        defer texts.deinit(std.heap.page_allocator);
        var saw = false;
        for (texts.items) |t| {
            if (std.mem.indexOf(u8, t, needle) != null) saw = true;
        }
        if (!saw) return;
        sleepMs(30);
    }
    return error.TextStillThere;
}

/// The index (in document order) of the first text node equal to `needle`
/// (-1 when absent). `nth` selects among equal texts: clicking the right
/// ✕ or the right tab needs more than "the first match".
fn textIndex(root: *node_mod.Node, needle: []const u8, exact: bool, nth: usize) isize {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    collect(root, &nodes) catch return -1;
    var seen: usize = 0;
    for (nodes.items) |n| {
        const t = n.text orelse continue;
        const match = if (exact) std.mem.eql(u8, t, needle) else std.mem.indexOf(u8, t, needle) != null;
        if (match) {
            if (seen == nth) return @intCast(seen);
            seen += 1;
        }
    }
    return -1;
}

/// Click the element that carries `needle` as its text, the way a user
/// would: press and release at the text node's center, letting the event
/// system run the real capture / bubble / click-synthesis path.
fn clickText(application: *zui.App, needle: []const u8, exact: bool) !void {
    try clickTextNth(application, needle, 0, exact);
}

/// Click the `nth` text node equal to `needle` (document order).
fn clickTextNth(application: *zui.App, needle: []const u8, nth: usize, exact: bool) !void {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    try collect(application.root_node, &nodes);
    var seen: usize = 0;
    var target: ?*node_mod.Node = null;
    for (nodes.items) |n| {
        const t = n.text orelse continue;
        const match = if (exact) std.mem.eql(u8, t, needle) else std.mem.indexOf(u8, t, needle) != null;
        if (match) {
            if (seen == nth) {
                target = n;
                break;
            }
            seen += 1;
        }
    }
    const node = target orelse return error.ClickTargetMissing;
    const x = node.layout.x + node.layout.w / 2;
    const y = node.layout.y + node.layout.h / 2;
    const win = application.window;
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    try application.frame();
}

/// Click the topmost text node equal to `needle`: the data grid's column
/// header when the same word also names a tree column below it.
fn clickTopText(application: *zui.App, needle: []const u8) !void {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    try collect(application.root_node, &nodes);
    var target: ?*node_mod.Node = null;
    var top: f32 = std.math.inf(f32);
    for (nodes.items) |n| {
        const t = n.text orelse continue;
        if (!std.mem.eql(u8, t, needle)) continue;
        if (n.layout.y < top) {
            top = n.layout.y;
            target = n;
        }
    }
    const node = target orelse return error.ClickTargetMissing;
    const x = node.layout.x + node.layout.w / 2;
    const y = node.layout.y + node.layout.h / 2;
    const win = application.window;
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    try application.frame();
}

/// The laid-out width of the cell (the text's parent rect) carrying
/// `needle`, ignoring text left of `min_x` (the same word may label a tree
/// column on the left).
fn textCellWidth(application: *zui.App, needle: []const u8, min_x: f32) ?f32 {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    collect(application.root_node, &nodes) catch return null;
    for (nodes.items) |n| {
        const t = n.text orelse continue;
        if (!std.mem.eql(u8, t, needle)) continue;
        if (n.layout.x < min_x) continue;
        const cell = n.parent orelse continue;
        if (cell.layout.w > 0) return cell.layout.w;
    }
    return null;
}

/// Drag the border on the right edge of the header cell labelled `needle`.
/// `min_x` selects among duplicate labels (tree vs grid).
fn dragColumnBorder(application: *zui.App, needle: []const u8, min_x: f32, dx: f32) !void { // Measure the settled layout, not a frame that is still reacting to
    // fresh query rows (the header widths change when the data arrives).
    try application.frame();
    try application.frame();
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    try collect(application.root_node, &nodes);
    var cell: ?*node_mod.Node = null;
    for (nodes.items) |n| {
        const t = n.text orelse continue;
        if (!std.mem.eql(u8, t, needle)) continue;
        if (n.layout.x < min_x) continue;
        // The DataGrid header nests the name inside the name/type column;
        // climb to the marked header cell so the border is the real edge.
        var p = n.parent;
        var found: ?*node_mod.Node = null;
        while (p) |par| {
            if (par.key) |k| {
                if (std.mem.startsWith(u8, k, "dg-header-")) {
                    found = par;
                    break;
                }
            }
            p = par.parent;
        }
        cell = found orelse n.parent;
        break;
    }
    const c = cell orelse return error.ClickTargetMissing;
    const x = c.layout.x + c.layout.w - 3;
    const y = c.layout.y + c.layout.h / 2;
    const win = application.window;
    // Hovering the border must already show the horizontal resize cursor.
    win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
    try application.frame();
    if (win.cursor_shape != .hresize) return error.ResizeCursorMissing;
    // The next cell's left padding owns the other half of the separator.
    win.queue.push(.{ .cursor_move = .{ .x = x + 6, .y = y } });
    try application.frame();
    if (win.cursor_shape != .hresize) return error.ResizeCursorMissing;
    win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
    try application.frame();
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    win.queue.push(.{ .cursor_move = .{ .x = x + dx, .y = y } });
    try application.frame();
    // Captured drags keep the resize cursor even when the pointer leaves
    // the moving 8px strip.
    if (win.cursor_shape != .hresize) return error.ResizeCursorMissing;
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = x + dx, .y = y } });
    try application.frame();
    try application.frame();
}

/// Click the DataGrid header's sort or funnel glyph. The cell is found by
/// climbing from the header name text to the `dg-header-*` rect; the tools
/// sit at its right edge (sort then filter).
fn clickGridHeaderTool(
    application: *zui.App,
    needle: []const u8,
    min_x: f32,
    which: enum { sort, filter },
) !void {
    try application.frame();
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    try collect(application.root_node, &nodes);
    var cell: ?*node_mod.Node = null;
    for (nodes.items) |n| {
        const t = n.text orelse continue;
        if (!std.mem.eql(u8, t, needle)) continue;
        if (n.layout.x < min_x) continue;
        var p = n.parent;
        while (p) |par| {
            if (par.key) |k| {
                if (std.mem.startsWith(u8, k, "dg-header-")) {
                    cell = par;
                    break;
                }
            }
            p = par.parent;
        }
        if (cell != null) break;
    }
    const c = cell orelse return error.ClickTargetMissing;
    // tools = 32px wide at the right edge (5px padding): sort centre ≈ 28px
    // from the right, funnel centre ≈ 12px.
    const x = c.layout.x + c.layout.w - if (which == .sort) @as(f32, 28) else @as(f32, 12);
    const y = c.layout.y + c.layout.h / 2;
    application.window.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    application.window.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = x, .y = y } });
    try application.frame();
}

/// Click the last text node equal to `needle` (document order): the edit
/// dialog's input renders after the grid cell with the same value.
fn clickLastText(application: *zui.App, needle: []const u8) !void {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    try collect(application.root_node, &nodes);
    var target: ?*node_mod.Node = null;
    for (nodes.items) |n| {
        const t = n.text orelse continue;
        if (std.mem.eql(u8, t, needle)) target = n;
    }
    const node = target orelse return error.ClickTargetMissing;
    const x = node.layout.x + node.layout.w / 2;
    const y = node.layout.y + node.layout.h / 2;
    const win = application.window;
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    try application.frame();
}

/// Two quick clicks at the same text node: the second release synthesizes
/// the dblclick (the app's 500 ms / 4 px threshold). Both press/release
/// pairs are queued before the frame: a headless frame is slower than the
/// threshold on its own, so one-frame-per-click would never double.
fn doubleClickText(application: *zui.App, needle: []const u8, exact: bool) !void {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    try collect(application.root_node, &nodes);
    var target: ?*node_mod.Node = null;
    for (nodes.items) |n| {
        const t = n.text orelse continue;
        const match = if (exact) std.mem.eql(u8, t, needle) else std.mem.indexOf(u8, t, needle) != null;
        if (match) {
            target = n;
            break;
        }
    }
    const node = target orelse return error.ClickTargetMissing;
    const x = node.layout.x + node.layout.w / 2;
    const y = node.layout.y + node.layout.h / 2;
    const win = application.window;
    for (0..2) |_| {
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
        win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = x, .y = y } });
    }
    try application.frame();
    try application.frame();
}

/// Type one character into the focused field (the driver's keystroke). A
/// real keyboard sends the keydown before the char; the keydown also clears
/// the framework's one-char `preventDefault` suppression from an earlier
/// Escape, which a char-only synthetic event would otherwise trip over.
fn typeChar(application: *zui.App, codepoint: u21) !void {
    const win = application.window;
    win.queue.push(.{ .key = .{ .key = .unknown, .scancode = 0, .action = .press, .mods = .{} } });
    win.queue.push(.{ .char = .{ .codepoint = codepoint, .mods = .{} } });
    try application.frame();
}

/// Type an ASCII probe one character per frame (the focused field's input
/// path, not a programmatic buffer write).
fn typeText(application: *zui.App, text: []const u8) !void {
    for (text) |ch| try typeChar(application, @intCast(ch));
}

/// Press Enter on the focused control.
fn pressEnter(application: *zui.App) !void {
    const win = application.window;
    win.queue.push(.{ .key = .{ .key = .enter, .scancode = 0, .action = .press, .mods = .{} } });
    try application.frame();
}

/// The editor's text-surface rect (the SqlEditor below the 38px toolbar).
fn editorContentRect(application: *zui.App) !*node_mod.Node {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    try collect(application.root_node, &nodes);
    for (nodes.items) |n| {
        if (n.kind != .component) continue;
        if (n.key == null or !std.mem.eql(u8, n.key.?, "mytable-editor")) continue;
        return findEditorRect(n) orelse error.EditorMissing;
    }
    return error.EditorMissing;
}

/// Click inside the SQL editor by geometry (60px in, first line): focuses
/// the field regardless of its current text, so tests do not have to find
/// a transient one-character token.
fn clickEditorPane(application: *zui.App) !void {
    const ed = try editorContentRect(application);
    const x = ed.layout.x + 60;
    const y = ed.layout.y + 8;
    const win = application.window;
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    try application.frame();
}

/// Click the toolbar's 运行 (play) action: the first 24px button after the
/// header's 8px left padding, one header above the editor surface.
fn clickRunButton(application: *zui.App) !void {
    const ed = try editorContentRect(application);
    const x = ed.layout.x + 20;
    const y = ed.layout.y - 19;
    const win = application.window;
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
    win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = x, .y = y } });
    try application.frame();
    try application.frame();
}

/// Pump frames (with real waits, so time-gated paints like the caret's
/// blink cycle elapse) until a rect with `background` and a width inside
/// [min_w, max_w] exists in the tree.
fn pollRect(application: *zui.App, background: u32, min_w: f32, max_w: f32, max_ms: u32) !void {
    var waited: u32 = 0;
    while (waited < max_ms) : (waited += 30) {
        try application.frame();
        var nodes: std.ArrayList(*node_mod.Node) = .empty;
        defer nodes.deinit(std.heap.page_allocator);
        try collect(application.root_node, &nodes);
        for (nodes.items) |n| {
            if (n.kind != .rect) continue;
            if (n.style.background != background) continue;
            const w = n.style.width orelse continue;
            if (w >= min_w and w <= max_w) return;
        }
        sleepMs(30);
    }
    return error.RectMissing;
}

/// True when a laid-out rect with this background paints at least `min_w`
/// wide (the caret-line band stretches with `left`/`right`, so it has no
/// explicit `style.width`).
fn hasRectBackground(application: *zui.App, background: u32, min_w: f32) bool {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    collect(application.root_node, &nodes) catch return false;
    for (nodes.items) |n| {
        if (n.kind != .rect) continue;
        if (n.style.background != background) continue;
        if (n.layout.w >= min_w) return true;
    }
    return false;
}

/// `--startup`: verify the deferred-connection placeholder. A saved (local
/// CSV) source is seeded, the app must show 表数据需要重新加载 instead of
/// attaching, and Ctrl+R must run the reconnect chain and reveal the editor
/// with empty 连接/数据库 pickers.
fn startupCheck() !void {
    const allocator = std.heap.page_allocator;
    const sources_path = win32.appDataPath(allocator, "sources.jsonl") catch return error.NoAppData;
    defer allocator.free(sources_path);
    const ws_path = win32.appDataPath(allocator, "mytable_workspace.json") catch return error.NoAppData;
    defer allocator.free(ws_path);
    const saved_sources = win32.readFileAlloc(allocator, sources_path);
    defer if (saved_sources) |s| {
        _ = win32.writeFile(allocator, sources_path, s);
        allocator.free(s);
    } else {
        _ = win32.writeFile(allocator, sources_path, "");
    };
    const saved_ws = win32.readFileAlloc(allocator, ws_path);
    defer if (saved_ws) |s| {
        _ = win32.writeFile(allocator, ws_path, s);
        allocator.free(s);
    } else {
        _ = win32.writeFile(allocator, ws_path, "");
    };

    const dir = win32.appDataPath(allocator, "check_startup") catch return error.NoAppData;
    defer allocator.free(dir);
    win32.ensureDir(allocator, dir);
    const csv_path = try std.fmt.allocPrint(allocator, "{s}/scope.csv", .{dir});
    defer allocator.free(csv_path);
    for (csv_path) |*c| {
        if (c.* == '\\') c.* = '/';
    }
    if (!win32.writeFile(allocator, csv_path, "id,name\n1,alpha\n2,beta\n")) {
        say("FAIL: could not write the startup csv\n");
        return error.WriteFailed;
    }
    const source_line = try std.fmt.allocPrint(
        allocator,
        "{{\"kind\":\"file\",\"name\":\"check_startup\",\"alias\":\"check_startup\",\"path\":\"{s}\",\"color\":\"#2563EB\"}}\n",
        .{csv_path},
    );
    defer allocator.free(source_line);
    if (!win32.writeFile(allocator, sources_path, source_line)) {
        say("FAIL: could not seed the startup source\n");
        return error.WriteFailed;
    }
    // One restored SQL tab (never auto-run) and one restored table tab (the
    // only kind that shows the reload pane while the sources are detached).
    const ws_seed =
        "{\"tabs\":[" ++
        "{\"id\":1,\"title\":\"启动检查\",\"sql\":\"SELECT 1 AS startup_probe\",\"kind\":\"script\"}," ++
        "{\"id\":2,\"title\":\"sales\",\"sql\":\"\",\"kind\":\"table\"," ++
        "\"object\":{\"kind\":\"local\",\"title\":\"sales\",\"database\":\"memory\"," ++
        "\"schema\":\"main\",\"table\":\"sales\",\"view\":false,\"sourceName\":\"memory · main\"}," ++
        "\"objectMode\":\"data\"}]," ++
        "\"activeId\":2}";
    if (!win32.writeFile(allocator, ws_path, ws_seed)) {
        say("FAIL: could not seed the startup workspace\n");
        return error.WriteFailed;
    }

    var db_engine = try engine_mod.Engine.create(allocator);
    defer db_engine.destroy();
    var host = try zsx.Host.init(allocator, .{
        .call_handler = .{ .context = undefined, .handle = ops.handle },
    });
    defer host.deinit();
    var app_ctx: ops.Studio = .{ .alloc = allocator, .engine = db_engine };
    host.config.call_handler.?.context = &app_ctx;
    try host.load(app_js);

    var application = try zui.App.init(allocator, Root, .{ .host = host }, .{
        .title = "mytable startup check",
        .width = 1000,
        .height = 700,
        .exit_on_escape = false,
    });
    defer application.deinit();

    // The active tab is a restored **table**: it shows the reload pane.
    try expectTextWaited(&application, "表数据需要重新加载。", 10000);
    try expectTextWaited(&application, "刷新", 2000);
    try expectTextWaited(&application, "按 Ctrl+R", 2000);

    // A restored SQL tab shows its saved text immediately - no reload pane
    // and no automatic execution.
    try clickLastText(&application, "启动检查");
    try expectGoneWaited(&application, "表数据需要重新加载。", 2000);
    try expectTextWaited(&application, "startup_probe", 2000);

    // A table opened after launch loads directly; only restored table tabs
    // wait for 刷新.
    try doubleClickText(&application, "products", true);
    try expectTextWaited(&application, "p001", 5000);
    try expectGoneWaited(&application, "表数据需要重新加载。", 2000);

    // Back on the restored sales tab: its own reload pane is still there.
    try clickLastText(&application, "sales");
    try expectTextWaited(&application, "表数据需要重新加载。", 2000);

    // Ctrl+R goes to the autofocused StartupHotkey.
    application.window.queue.push(.{ .key = .{
        .key = .r,
        .scancode = 0,
        .action = .press,
        .mods = .{ .control = true },
    } });
    try application.frame();
    try expectTextWaited(&application, "已重新加载上次的连接", 10000);
    try expectGoneWaited(&application, "表数据需要重新加载。", 3000);
    // The restored table now loads its data.
    try expectTextWaited(&application, "shipped", 5000);

    // The SQL tab kept its text across the reload and still exposes the
    // execution scope.
    try clickLastText(&application, "启动检查");
    try expectTextWaited(&application, "startup_probe", 2000);
    try expectTextWaited(&application, "选择连接", 2000);
    try expectTextWaited(&application, "选择数据库", 2000);
    say("MYTABLE_STARTUP_DEFER_OK\n");
}

pub fn main() !void {
    const allocator = std.heap.page_allocator;
    // A marker file selects the startup-deferral probe; the normal check run
    // never creates it (zig 0.17's std.process no longer exposes argsAlloc).
    const startup_flag = win32.appDataPath(allocator, "startup_check.flag") catch null;
    if (startup_flag) |flag| {
        defer allocator.free(flag);
        if (win32.readFileAlloc(allocator, flag)) |content| {
            allocator.free(content);
            try startupCheck();
            return;
        }
    }

    var db_engine = try engine_mod.Engine.create(allocator);
    defer db_engine.destroy();

    // ---- the federated engine check (runs before the UI) -------------------
    // The联合查询 stack the workbench sits on: every extension MyTable relies
    // on reports installed, and a csv / xlsx / parquet / json round trip
    // joins across file formats inside one query.
    engineCheck(db_engine) catch |e| {
        sayF("FAIL: the engine check failed ({s})\n", .{@errorName(e)});
        return e;
    };

    // A small local table with a primary key, for the in-grid cell editor.
    {
        var setup = try engineRun(db_engine, &.{
            "CREATE TABLE edit_demo(id INTEGER PRIMARY KEY, name VARCHAR)",
            "INSERT INTO edit_demo VALUES (1, 'alpha'), (2, 'beta')",
        }, false);
        setup.deinit();
    }

    // ---- seed the persisted workspace (one restored query tab) ----
    // The app loads it at startup: the tab comes back with its title and
    // SQL and the query runs - the visible proof of the tab restore.
    const workspace_path = win32.appDataPath(allocator, "mytable_workspace.json") catch null;
    defer if (workspace_path) |wp| allocator.free(wp);
    var saved_workspace: ?[]u8 = null;
    if (workspace_path) |wp| {
        if (win32.appDataPath(allocator, "") catch null) |dir| {
            defer allocator.free(dir);
            win32.ensureDir(allocator, dir);
        }
        saved_workspace = win32.readFileAlloc(allocator, wp);
        const seeded =
            "{\"tabs\":[{\"id\":7,\"title\":\"检查标签\",\"sql\":\"SELECT status, COUNT(*) AS n " ++
            "FROM sales GROUP BY status ORDER BY n DESC\"}],\"activeId\":7}";
        if (!win32.writeFile(allocator, wp, seeded)) {
            say("FAIL: could not seed the workspace file\n");
            return error.WorkspaceSeedFailed;
        }
    }
    defer {
        if (workspace_path) |wp| {
            if (saved_workspace) |s| {
                _ = win32.writeFile(allocator, wp, s);
                allocator.free(s);
            } else {
                _ = win32.writeFile(allocator, wp, "");
            }
        }
    }

    // ---- isolate the source registry -----------------------------------
    // The developer's real sources.jsonl (a live MySQL, ...) must not be
    // reconnected by the headless check: it would hit external servers,
    // flood the tree with thousands of tables and make the assertions
    // timing-dependent. Back it up and start from an empty registry.
    const sources_path = win32.appDataPath(allocator, "sources.jsonl") catch null;
    defer if (sources_path) |sp| allocator.free(sp);
    var saved_sources: ?[]u8 = null;
    if (sources_path) |sp| {
        saved_sources = win32.readFileAlloc(allocator, sp);
        if (!win32.writeFile(allocator, sp, "")) {
            say("FAIL: could not clear the sources file\n");
            return error.SourcesSeedFailed;
        }
    }
    defer {
        if (sources_path) |sp| {
            if (saved_sources) |s| {
                _ = win32.writeFile(allocator, sp, s);
                allocator.free(s);
            } else {
                _ = win32.writeFile(allocator, sp, "");
            }
        }
    }

    var host = try zsx.Host.init(allocator, .{
        .call_handler = .{
            .context = undefined,
            .handle = ops.handle,
        },
    });
    defer host.deinit();
    var app_ctx: ops.Studio = .{ .alloc = allocator, .engine = db_engine };
    host.config.call_handler.?.context = &app_ctx;

    try host.load(app_js);

    var application = try zui.App.init(allocator, Root, .{ .host = host }, .{
        .title = "zui_mytable check",
        .width = 1240,
        .height = 800,
        // The app draws its own caption: the menu row carries the window
        // buttons (<WindowBar>), so the built-in bar is off here too.
        .system_menu = false,
        .title_bar = false,
        .exit_on_escape = false,
        .enable_tsf = false,
    });
    defer application.deinit();

    // ---- the shell ----------------------------------------------------
    // The mytable chrome: the menu/caption row, then the workbench panels
    // (the dock tabs and the query tab strip) directly underneath it, and
    // the status bar.
    {
        // Give the engine a few frames to mount and the first host calls
        // to come back before judging the shell.
        var warm: usize = 0;
        while (warm < 10) : (warm += 1) try application.frame();
        var texts = collectTexts(application.root_node);
        defer texts.deinit(std.heap.page_allocator);
        const needles = [_][]const u8{ "文件", "编辑", "视图", "连接", "SQL 编辑器", "工具", "帮助", "本地数据库", "结果", "＋", "项目", "名称", "数据源" };
        for (needles) |needle| {
            var saw = false;
            for (texts.items) |t| {
                if (std.mem.eql(u8, t, needle)) saw = true;
            }
            if (!saw) {
                sayF("FAIL: the shell is missing '{s}'\n", .{needle});
                return error.ShellMissing;
            }
        }
        // No global toolbar row: the rail's dock tabs and the query tab strip
        // start in the first row under the 38px menu bar, and the file dock
        // sits below the connection navigator.
        var nodes: std.ArrayList(*node_mod.Node) = .empty;
        defer nodes.deinit(std.heap.page_allocator);
        try collect(application.root_node, &nodes);
        var tab_y: f32 = -1;
        var conn_y: f32 = -1;
        var files_y: f32 = -1;
        for (nodes.items) |n| {
            const t = n.text orelse continue;
            if (std.mem.eql(u8, t, "＋")) tab_y = n.layout.y;
            if (std.mem.eql(u8, t, "连接")) conn_y = n.layout.y;
            if (std.mem.eql(u8, t, "名称")) files_y = n.layout.y;
        }
        if (tab_y < 0 or conn_y < 0 or files_y < 0) {
            say("FAIL: the workbench anchors were not laid out\n");
            return error.LayoutMissing;
        }
        if (!(tab_y < 70 and conn_y < 70)) {
            sayF("FAIL: the workbench does not start under the menubar (tab {d:.0}, conn {d:.0})\n", .{ tab_y, conn_y });
            return error.LayoutOrder;
        }
        if (!(conn_y < files_y and tab_y < files_y)) {
            sayF("FAIL: the stacked rail is out of order (tab {d:.0}, conn {d:.0}, files {d:.0})\n", .{ tab_y, conn_y, files_y });
            return error.LayoutOrder;
        }
    }
    say("MYTABLE_SHELL_OK\n");

    // ---- the rail ↔ editor divider drags left and right ------------------
    {
        const before = railDividerX(&application) orelse {
            say("FAIL: the rail/editor divider was not found\n");
            return error.RailDividerMissing;
        };
        var nodes: std.ArrayList(*node_mod.Node) = .empty;
        defer nodes.deinit(std.heap.page_allocator);
        try collect(application.root_node, &nodes);
        var y: f32 = 400;
        for (nodes.items) |n| {
            if (n.cursor == .hresize and n.layout.w <= 6 and n.layout.h > 200 and n.layout.y > 30) {
                y = n.layout.y + n.layout.h / 2;
                break;
            }
        }
        const win = application.window;
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = before, .y = y } });
        try application.frame();
        win.queue.push(.{ .cursor_move = .{ .x = before + 48, .y = y } });
        try application.frame();
        win.queue.push(.{ .cursor_move = .{ .x = before + 48, .y = y } });
        try application.frame();
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = before + 48, .y = y } });
        try application.frame();
        sleepMs(100);
        try application.frame();
        const after = railDividerX(&application) orelse {
            say("FAIL: the rail divider vanished after the drag\n");
            return error.RailDividerMissing;
        };
        if (after < before + 24) {
            sayF("FAIL: the rail divider did not follow the drag ({d:.1} -> {d:.1})\n", .{ before, after });
            return error.RailDragFailed;
        }
        // Back to the seeded width, so the remaining checks and the
        // screenshot see the standard layout.
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = after, .y = y } });
        try application.frame();
        win.queue.push(.{ .cursor_move = .{ .x = before, .y = y } });
        try application.frame();
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = before, .y = y } });
        try application.frame();
        sleepMs(100);
        try application.frame();
        const restored = railDividerX(&application) orelse before;
        if (restored < before - 4 or restored > before + 4) {
            sayF("FAIL: the rail divider did not return ({d:.1} -> {d:.1})\n", .{ before, restored });
            return error.RailDragRestoreFailed;
        }
        say("MYTABLE_RAILDRAG_OK\n");
    }

    // ---- the restored workspace tab ----------------------------------
    // The seeded tab comes back with its title and runs its SQL: the grid
    // carries the status values, the tab strip carries the title.
    // A restored SQL editor tab now shows its text without executing it:
    // run it explicitly, then the aggregate rows appear.
    try expectText(&application, "检查标签", 200);
    try clickRunButton(&application);
    try expectTextWaited(&application, "returned", 5000);
    say("MYTABLE_WORKSPACE_OK\n");

    // ---- the SQL result grid is read-only -------------------------------
    // Double-clicking a result cell used to open the inline editor. The
    // result set is a preview of an arbitrary query, so it must stay
    // read-only: the cell keeps its single text node and its value.
    {
        try expectText(&application, "returned", 300);
        try doubleClickText(&application, "returned", true);
        // An inline editor would add a second "returned" text node carrying
        // the focused field; the preview keeps exactly one and no edit box.
        try expectTextCountWaited(&application, "returned", 1, 900);
        say("MYTABLE_RESULT_READONLY_OK\n");
    }

    // ---- the catalog tree ─────────────────────────────────────────────
    try expectText(&application, "sales", 100);
    try expectText(&application, "products", 100);
    say("MYTABLE_TREE_OK\n");

    // ---- a table click opens its tab ─────────────────────────────────────
    // Clicking a table creates a tab titled after the table and runs
    // SELECT * LIMIT 100: the grid shows the products rows.
    try clickText(&application, "products", true);
    try expectTextWaited(&application, "p001", 2000);
    say("MYTABLE_TABLE_TAB_OK\n");

    // ---- 显示 SQL toggles the generated page SQL strip ------------------
    {
        try clickText(&application, "显示 SQL", true);
        try expectTextWaited(&application, "隐藏 SQL", 1200);
        try expectTextWaited(&application, "SELECT", 1200);
        try clickText(&application, "隐藏 SQL", true);
        try expectGoneWaited(&application, "隐藏 SQL", 1200);
    }

    // ---- data grid row / column selection -------------------------------
    // A cell click selects the row (the whole row washes with the selected
    // background); a header click selects the column. Clicking the header
    // again clears it so the final screenshot stays neutral.
    try clickText(&application, "p003", true);
    {
        var waited: u32 = 0;
        while (waited < 1200 and !hasRectBackground(&application, 0xFFE8F0FE, 100)) : (waited += 20) {
            try application.frame();
            sleepMs(20);
        }
        if (!hasRectBackground(&application, 0xFFE8F0FE, 100)) {
            say("FAIL: clicking a data row did not paint the selected-row background\n");
            return error.GridRowSelectMissing;
        }
    }
    say("MYTABLE_GRID_ROW_SELECT_OK\n");
    try clickTopText(&application, "product");
    {
        var waited: u32 = 0;
        while (waited < 1200 and !hasRectBackground(&application, 0xFFF3F7FE, 100)) : (waited += 20) {
            try application.frame();
            sleepMs(20);
        }
        if (!hasRectBackground(&application, 0xFFF3F7FE, 100)) {
            say("FAIL: clicking a column header did not paint the selected-column background\n");
            return error.GridColumnSelectMissing;
        }
    }
    say("MYTABLE_GRID_COL_SELECT_OK\n");
    try clickTopText(&application, "product");
    try application.frame();

    // ---- the dbx header: type line, row numbers, sort and filter --------
    // The two-line header must show the SQL type and the # gutter; the sort
    // glyph orders the server page and the funnel opens the column menu.
    {
        try expectTextWaited(&application, "varchar", 2000);
        // product / category rows are numbered from 1.
        try expectTextWaited(&application, "1", 1000);
        try clickGridHeaderTool(&application, "product", 300, .sort);
        try expectTextWaited(&application, "已按 product 升序", 4000);
        try clickGridHeaderTool(&application, "product", 300, .sort);
        try expectTextWaited(&application, "p040", 4000);
        try clickGridHeaderTool(&application, "product", 300, .sort);
        try expectTextWaited(&application, "p001", 4000);
        try clickGridHeaderTool(&application, "product", 300, .filter);
        try expectTextWaited(&application, "数据库值筛选", 1500);
        // Dismiss the overlay on an outside press.
        const win = application.window;
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = 120, .y = 420 } });
        try application.frame();
        win.queue.push(.{ .cursor_move = .{ .x = 120, .y = 420 } });
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = 120, .y = 420 } });
        try application.frame();
        try expectGoneWaited(&application, "数据库值筛选", 1200);
        say("MYTABLE_GRID_HEADER_OK\n");
    }

    // ---- the object panel's 属性 sub-tab --------------------------------
    // The table tab carries DBeaver's two views: 属性 shows the header form
    // (描述/表名/…) and the column grid; 数据 keeps the read-only data grid.
    try clickText(&application, "属性", true);
    try expectTextWaited(&application, "描述", 2000);
    try expectTextWaited(&application, "列名", 2000);
    try expectTextWaited(&application, "VARCHAR", 2000);
    say("MYTABLE_TABLE_PROPERTIES_OK\n");

    // ---- Table header borders trade width between columns ---------------
    {
        try application.frame();
        try application.frame();
        const before = textCellWidth(&application, "列名", 300) orelse {
            say("FAIL: the properties grid header was not laid out\n");
            return error.TableHeaderMissing;
        };
        try dragColumnBorder(&application, "列名", 300, 48);
        const after = textCellWidth(&application, "列名", 300) orelse before;
        if (after < before + 32) {
            sayF("FAIL: dragging the Table border did not resize the column ({d:.0} -> {d:.0})\n", .{ before, after });
            return error.TableResizeFailed;
        }
        say("MYTABLE_TABLE_RESIZE_OK\n");
        // Back to the fitted width for the remaining checks.
        try dragColumnBorder(&application, "列名", 300, -48);
    }

    try clickText(&application, "数据", true);
    try expectTextWaited(&application, "p001", 2000);

    // ---- DataGrid header borders resize the data column -----------------
    {
        try application.frame();
        try application.frame();
        // Resize the first column: the widened cell's right border stays
        // inside the viewport, so the restore drag can grab it again.
        const before = textCellWidth(&application, "product", 300) orelse {
            say("FAIL: the DataGrid header was not laid out\n");
            return error.GridHeaderMissing;
        };
        try dragColumnBorder(&application, "product", 300, 56);
        const after = textCellWidth(&application, "product", 300) orelse before;
        if (after < before + 36) {
            sayF("FAIL: dragging the DataGrid border did not resize the column ({d:.0} -> {d:.0})\n", .{ before, after });
            return error.GridResizeFailed;
        }
        say("MYTABLE_GRID_RESIZE_OK\n");
        try dragColumnBorder(&application, "product", 300, -56);
    }

    // ---- the virtualized body still scrolls to the tail ------------------
    {
        const win = application.window;
        win.queue.push(.{ .cursor_move = .{ .x = 700, .y = 420 } });
        // GLFW's positive yoffset is a scroll up; negative scrolls down.
        win.queue.push(.{ .scroll = .{ .x = 0, .y = -20 } });
        try application.frame();
        try expectTextWaited(&application, "p040", 2000);
        try expectGoneWaited(&application, "p001", 1500);
        win.queue.push(.{ .scroll = .{ .x = 0, .y = 20 } });
        try application.frame();
        try expectTextWaited(&application, "p001", 2000);
        say("MYTABLE_GRID_SCROLL_OK\n");
    }

    // ---- a table's expander loads its columns ────────────────────────────
    // The expander is a vector triangle now (it used to be the ▸ text
    // glyph), so the click is positional: the expander box sits 27px left
    // of the products label (expander 14 + icon 15 + margin 5). Toggling it
    // runs the duckdb_columns query and the depth-2 rows appear with their
    // types.
    {
        var nodes: std.ArrayList(*node_mod.Node) = .empty;
        defer nodes.deinit(std.heap.page_allocator);
        try collect(application.root_node, &nodes);
        var label: ?*node_mod.Node = null;
        for (nodes.items) |n| {
            const t = n.text orelse continue;
            if (std.mem.eql(u8, t, "products")) {
                label = n;
                break;
            }
        }
        const anchor = label orelse return error.ClickTargetMissing;
        const x = anchor.layout.x - 27;
        const y = anchor.layout.y + anchor.layout.h / 2;
        const win = application.window;
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
        try application.frame();
        win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = x, .y = y } });
        try application.frame();
        try application.frame();
    }
    try expectText(&application, "category", 300);
    try expectText(&application, "BIGINT", 300);
    say("MYTABLE_COLUMNS_OK\n");

    // ---- a tall catalog keeps its rows at full height and scrolls --------
    // The MySQL bug: a source with hundreds of tables collapsed the tree
    // rows to a few pixels (the flex column squeezed them) and the labels
    // overlapped. Build a 60-table schema, expand it, and assert the row
    // height and the scroll extent - then drop it again.
    {
        const alloc = std.heap.page_allocator;
        var stmts: std.ArrayList([]const u8) = .empty;
        defer {
            for (stmts.items) |s| alloc.free(s);
            stmts.deinit(alloc);
        }
        try stmts.append(alloc, try std.fmt.allocPrint(alloc, "CREATE SCHEMA IF NOT EXISTS zz_stress", .{}));
        var i: usize = 1;
        while (i <= 60) : (i += 1) {
            try stmts.append(alloc, try std.fmt.allocPrint(alloc, "CREATE TABLE zz_stress.t{d:0>2} (id INTEGER)", .{i}));
        }
        var setup = try engineRun(db_engine, stmts.items, false);
        setup.deinit();
        try clickText(&application, "工具", true);
        try expectTextWaited(&application, "刷新目录", 2000);
        try clickText(&application, "刷新目录", true);
        try expectTextWaited(&application, "memory.zz_stress", 3000);
        // Expand the schema group (its expander sits 27px left of the label).
        {
            var nodes: std.ArrayList(*node_mod.Node) = .empty;
            defer nodes.deinit(alloc);
            try collect(application.root_node, &nodes);
            var group_label: ?*node_mod.Node = null;
            for (nodes.items) |n| {
                const t = n.text orelse continue;
                if (std.mem.eql(u8, t, "memory.zz_stress")) {
                    group_label = n;
                    break;
                }
            }
            const gl = group_label orelse return error.ClickTargetMissing;
            const x = gl.layout.x - 27;
            const y = gl.layout.y + gl.layout.h / 2;
            const win = application.window;
            win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
            try application.frame();
            win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
            win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = x, .y = y } });
            try application.frame();
            try application.frame();
        }
        try expectTextWaited(&application, "zz_stress.t60", 3000);
        {
            var nodes: std.ArrayList(*node_mod.Node) = .empty;
            defer nodes.deinit(alloc);
            try collect(application.root_node, &nodes);
            var tail_row: ?*node_mod.Node = null;
            for (nodes.items) |n| {
                if (n.text) |t| {
                    if (std.mem.eql(u8, t, "zz_stress.t60")) {
                        // text -> label rect -> the 24px row rect
                        const label_rect = n.parent orelse continue;
                        tail_row = label_rect.parent;
                    }
                }
            }
            const row = tail_row orelse {
                say("FAIL: the stress table's row was not found\n");
                return error.TreeRowMissing;
            };
            if (row.layout.h < 23.5) {
                sayF("FAIL: a tall tree collapsed its rows (h={d:.1})\n", .{row.layout.h});
                return error.TreeRowsCollapsed;
            }
            // Two scroll viewports live in the rail (the catalog tree above,
            // the file browser below); the tree's is the one that wraps the
            // stress row. The rail width / left inset are draggable, so
            // don't key the search on fixed coordinates.
            var scroller: ?*node_mod.Node = null;
            for (nodes.items) |n| {
                if (n.style.scroll != null and isAncestor(n, row)) {
                    scroller = n;
                    break;
                }
            }
            const sc = scroller orelse {
                say("FAIL: the catalog scroll container was not found\n");
                return error.TreeNotScrollable;
            };
            if (sc.scroll) |st| {
                if (st.content_h <= st.viewport_h) {
                    sayF("FAIL: the tree did not scroll (content {d:.0} <= viewport {d:.0})\n", .{ st.content_h, st.viewport_h });
                    return error.TreeNotScrollable;
                }
            }
            say("MYTABLE_BIGTREE_OK\n");
        }
        // Drop the schema and refresh: the final screenshot stays the normal
        // three-table workbench.
        var drop = try engineRun(db_engine, &.{"DROP SCHEMA zz_stress CASCADE"}, false);
        drop.deinit();
        try clickText(&application, "工具", true);
        try expectTextWaited(&application, "刷新目录", 2000);
        try clickText(&application, "刷新目录", true);
        try expectGoneWaited(&application, "memory.zz_stress", 3000);
    }

    // ---- the "+" opens a query tab, its ✕ closes it ─────────────────────
    try clickText(&application, "＋", true);
    // Seeded id 7, products got 8: the new tab is 查询 9.
    try expectText(&application, "查询 9", 200);
    // The three tabs render three ✕ glyphs; the last one belongs to the
    // rightmost tab (查询 9).
    try clickTextNth(&application, "✕", 2, true);
    try expectGone(&application, "查询 9", 200);
    say("MYTABLE_TABS_OK\n");

    // ---- data-panel pagination + export ---------------------------------
    // sales has 3000 rows: the footer reports the filtered total, next
    // moves the page indicator, and the page-size picker rebuilds the pages.
    {
        try clickText(&application, "sales", true);
        try expectTextWaited(&application, "shipped", 3000);
        try expectTextWaited(&application, "总计 3000 行", 3000);
        try expectTextWaited(&application, "1 / 30", 2000);
        try application.frame();
        try application.frame();
        try clickText(&application, "›", true);
        try expectTextWaited(&application, "2 / 30", 4000);
        try clickText(&application, "100 行/页", true);
        try expectTextWaited(&application, "50 行/页", 1200);
        try clickText(&application, "50 行/页", true);
        try expectTextWaited(&application, "1 / 60", 4000);
        try application.frame();
        try application.frame();
        // The page-size change re-queries the page; the nav button stays
        // disabled while that request runs.
        sleepMs(400);
        try application.frame();
        try clickText(&application, "›", true);
        try expectTextWaited(&application, "2 / 60", 5000);
        // Let the page query finish before clicking again: the nav handlers
        // ignore a press while a query is still running.
        sleepMs(400);
        try application.frame();
        try clickText(&application, "«", true);
        try expectTextWaited(&application, "1 / 60", 5000);
        // The bottom bar's 刷新 is a single button: it re-queries the
        // current page in place (the grid and the page stay put).
        try clickText(&application, "刷新", true);
        try expectTextWaited(&application, "1 / 60", 5000);
        try clickText(&application, "导出数据", true);
        try expectTextWaited(&application, "导出 CSV", 1500);
        // Dismiss the export menu by clicking back into the filter field.
        try clickText(&application, "输入一个 SQL 表达式来过滤结果，回车应用", true);
        try expectGoneWaited(&application, "导出 CSV", 1500);
        // A draft row on a full page scrolls into view; rollback removes it.
        try clickText(&application, "新增行", true);
        try expectTextWaited(&application, "保存 1", 1500);
        try expectTextWaited(&application, "NULL", 2000);
        try clickText(&application, "回滚", true);
        try expectGoneWaited(&application, "NULL", 1500);
        try expectGoneWaited(&application, "保存 1", 1500);

        // Auto-refresh picker: enable 5s and immediately turn it off again
        // (the ticker itself is exercised by the component, but the test
        // should not leave a 5-second timer running for the next checks).
        try clickText(&application, "自动", true);
        try expectTextWaited(&application, "每 5 秒", 1200);
        try clickText(&application, "每 5 秒", true);
        try expectTextWaited(&application, "自动 5s", 1200);
        try clickText(&application, "自动 5s", true);
        try expectTextWaited(&application, "关闭自动刷新", 1200);
        try clickText(&application, "关闭自动刷新", true);
        try expectTextWaited(&application, "自动", 1200);
        say("MYTABLE_PAGINATION_OK\n");
        // Close the sales tab; the probe table's tab comes later.
        try clickLastText(&application, "✕");
    }

    // ---- double-click cell editing (in place) ---------------------------
    // edit_demo carries a primary key, so double-clicking its alpha cell
    // mounts the editor over the cell (selecting the value); Enter rewrites
    // the row with UPDATE and re-runs the object tab, so the grid comes
    // back with the new value. Finally the probe table is dropped and its
    // tab closed for a clean workspace.
    {
        say("CELL-A\n");
        try clickText(&application, "edit_demo", true);
        try expectTextWaited(&application, "alpha", 2500);
        say("CELL-B\n");
        try doubleClickText(&application, "alpha", true);
        // The editor duplicates the cell's value while it is open.
        try expectTextCountWaited(&application, "alpha", 2, 2000);
        // Clicking another cell blurs the editor. The value did not change,
        // so this must not UPDATE/re-query: alpha stays and the editor goes.
        try clickText(&application, "beta", true);
        try expectTextCountWaited(&application, "alpha", 1, 1500);
        // No UPDATE / re-query: no busy status and no loading pane.
        try expectNeverTexts(&application, &.{ "已更新", "正在加载…", "执行中" }, 700);
        try expectTextWaited(&application, "alpha", 1000);
        // Re-open and actually change the value.
        try doubleClickText(&application, "alpha", true);
        try expectTextCountWaited(&application, "alpha", 2, 2000);
        try typeText(&application, "gamma");
        try expectTextWaited(&application, "gamma", 1200);
        try pressEnter(&application);
        // Enter only stages the edit: the grid shows gamma locally, alpha is
        // gone, but the database is untouched until 保存.
        try expectGoneWaited(&application, "alpha", 1500);
        try expectTextWaited(&application, "gamma", 6000);
        try expectTextWaited(&application, "保存 1", 1000);
        say("CELL-C\n");
        // 刷新 with a staged edit asks before discarding it (no red error),
        // and 取消 keeps the staged value.
        clickText(&application, "刷新", true) catch |err| {
            say("FAIL: the refresh button was not found in the data panel\n");
            return err;
        };
        expectTextWaited(&application, "丢弃并刷新", 1500) catch |err| {
            say("FAIL: the refresh confirmation dialog did not open\n");
            return err;
        };
        try clickText(&application, "取消", true);
        // The dialog closes on the JS commit a frame later: wait for it to
        // leave the screen before clicking the save button underneath.
        try expectGoneWaited(&application, "丢弃并刷新", 1500);
        expectTextWaited(&application, "保存 1", 1500) catch |err| {
            say("FAIL: cancelling the refresh lost the staged edit\n");
            return err;
        };
        try clickText(&application, "保存 1", true);
        // The refresh keeps the grid mounted (no loading pane flash).
        try expectNeverTexts(&application, &.{"正在加载…"}, 400);
        // The submit-specific status is set after the refresh lands, so it
        // means both the exec and the reload have completed.
        try expectTextWaited(&application, "已保存 1 更新 / 0 新增 / 0 删除", 10000);
        try expectTextWaited(&application, "gamma", 6000);
        var check = try engineRun(db_engine, &.{"SELECT name FROM edit_demo WHERE id = 1"}, true);
        defer check.deinit();
        if (check.rows.len != 1 or !std.mem.eql(u8, check.rows[0][0] orelse "", "gamma")) {
            say("FAIL: the in-grid edit did not reach DuckDB\n");
            return error.CellEditFailed;
        }
        say("MYTABLE_CELL_EDIT_OK\n");

        // 回滚 discards a staged value without touching the database.
        try doubleClickText(&application, "beta", true);
        try expectTextCountWaited(&application, "beta", 2, 2000);
        try typeText(&application, "zzz");
        try pressEnter(&application);
        try expectTextWaited(&application, "zzz", 1200);
        try clickText(&application, "回滚", true);
        try expectGoneWaited(&application, "zzz", 1500);
        try expectTextWaited(&application, "beta", 1200);

        // 新增行 → fill id=3 / name=delta → 保存 inserts one row.
        try clickText(&application, "新增行", true);
        try expectTextWaited(&application, "保存 1", 1500);
        try doubleClickText(&application, "NULL", true);
        try typeText(&application, "3");
        try pressEnter(&application);
        try application.frame();
        try expectTextWaited(&application, "3", 1000);
        sleepMs(150);
        try application.frame();
        try doubleClickText(&application, "NULL", true);
        try application.frame();
        try typeText(&application, "delta");
        try pressEnter(&application);
        try application.frame();
        try expectTextWaited(&application, "delta", 5000);
        try clickText(&application, "保存 1", true);
        try expectTextWaited(&application, "已保存 0 更新 / 1 新增 / 0 删除", 3000);
        var inserted = try engineRun(db_engine, &.{"SELECT name FROM edit_demo WHERE id = 3"}, true);
        defer inserted.deinit();
        if (inserted.rows.len != 1 or !std.mem.eql(u8, inserted.rows[0][0] orelse "", "delta")) {
            say("FAIL: the draft row was not inserted\n");
            return error.DraftInsertFailed;
        }
        say("MYTABLE_DRAFT_INSERT_OK\n");
        // Let the post-save page reload finish: the edit handlers ignore a
        // press while the tab's query is still running.
        sleepMs(800);
        try application.frame();

        // 删除行 stages a DELETE; 保存 applies it.
        try clickText(&application, "beta", true);
        try application.frame();
        sleepMs(150);
        try application.frame();
        try clickText(&application, "删除行", true);
        try expectTextWaited(&application, "保存 1", 3000);
        try clickText(&application, "保存 1", true);
        try expectTextWaited(&application, "已保存 0 更新 / 0 新增 / 1 删除", 3000);
        var deleted = try engineRun(db_engine, &.{"SELECT name FROM edit_demo WHERE id = 2"}, true);
        defer deleted.deinit();
        if (deleted.rows.len != 0) {
            say("FAIL: the marked row was not deleted\n");
            return error.DraftDeleteFailed;
        }
        say("MYTABLE_DRAFT_DELETE_OK\n");
        sleepMs(800);
        try application.frame();

        // ---- 复制行 (the bottom button + the grid right-click menu) ------
        {
            try clickText(&application, "delta", true);
            try application.frame();
            sleepMs(100);
            try application.frame();
            try clickText(&application, "复制行", true);
            try expectTextWaited(&application, "保存 1", 3000);
            try clickText(&application, "回滚", true);
            try expectGoneWaited(&application, "保存 1", 1500);

            // Right-click a data cell: the grid's 复制 / 粘贴 / 复制行 menu.
            var nodes: std.ArrayList(*node_mod.Node) = .empty;
            defer nodes.deinit(std.heap.page_allocator);
            try collect(application.root_node, &nodes);
            var cell: ?*node_mod.Node = null;
            for (nodes.items) |n| {
                const t = n.text orelse continue;
                if (std.mem.eql(u8, t, "delta")) {
                    cell = n;
                    break;
                }
            }
            const cnode = cell orelse {
                say("FAIL: the delta cell was not found\n");
                return error.GridCellMissing;
            };
            const x = cnode.layout.x + cnode.layout.w / 2;
            const y = cnode.layout.y + cnode.layout.h / 2;
            const win = application.window;
            win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = x, .y = y } });
            try application.frame();
            win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
            win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .release, .mods = .{}, .x = x, .y = y } });
            try application.frame();
            try expectTextWaited(&application, "复制", 1500);
            try expectTextWaited(&application, "粘贴", 1500);
            // The bottom bar's 复制行 button comes first in document order;
            // the menu item is the second match.
            try clickTextNth(&application, "复制行", 1, true);
            try expectTextWaited(&application, "保存 1", 1500);
            try clickText(&application, "回滚", true);
            try expectGoneWaited(&application, "保存 1", 1500);
            say("MYTABLE_COPY_ROW_OK\n");

            // ---- grid 粘贴 into an existing cell -----------------------
            // The copy side is covered by the result-grid test; here the
            // clipboard is filled directly so the paste path is independent
            // of the (contended) system clipboard.
            // The previous menu pick closes its panel (and the catcher) on
            // a later commit: wait for it to leave before right-clicking.
            try expectGoneWaited(&application, "粘贴", 2000);
            try clickText(&application, "gamma", true);
            try application.frame();
            _ = zui.skia.clipboardSetText("ZZZ");
            // Let any lingering menu/catcher commit before the right press.
            try application.frame();
            try application.frame();
            var d: std.ArrayList(*node_mod.Node) = .empty;
            defer d.deinit(std.heap.page_allocator);
            try collect(application.root_node, &d);
            var target_cell: ?*node_mod.Node = null;
            for (d.items) |n| {
                if (n.kind != .text) continue;
                const t = n.text orelse continue;
                if (std.mem.eql(u8, t, "gamma")) {
                    target_cell = n;
                    break;
                }
            }
            const nnode = target_cell orelse {
                say("FAIL: the paste target cell was not found\n");
                return error.GridCellMissing;
            };
            const nx = nnode.layout.x + nnode.layout.w / 2;
            const ny = nnode.layout.y + nnode.layout.h / 2;
            const w2 = application.window;
            w2.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = nx, .y = ny } });
            try application.frame();
            w2.queue.push(.{ .cursor_move = .{ .x = nx, .y = ny } });
            w2.queue.push(.{ .mouse_button = .{ .button = .right, .action = .release, .mods = .{}, .x = nx, .y = ny } });
            try application.frame();
            try expectTextWaited(&application, "粘贴", 2000);
            try clickText(&application, "粘贴", true);
            try expectTextWaited(&application, "ZZZ", 2000);
            try expectTextWaited(&application, "保存 1", 1500);
            try clickText(&application, "回滚", true);
            try expectGoneWaited(&application, "保存 1", 1500);
            say("MYTABLE_GRID_PASTE_OK\n");
        }

        // Drop the probe table, refresh the tree, and close its tab.
        var drop = try engineRun(db_engine, &.{"DROP TABLE IF EXISTS edit_demo"}, false);
        drop.deinit();
        try clickText(&application, "工具", true);
        try expectTextWaited(&application, "刷新目录", 2000);
        try clickText(&application, "刷新目录", true);
        // The menu's full-window outside-click catcher stays mounted one
        // commit longer; clicking the tab before it unmounts would hit the
        // catcher instead of the ✕.
        try expectGoneWaited(&application, "刷新目录", 1500);
        try clickLastText(&application, "✕");
        try expectGoneWaited(&application, "edit_demo", 3000);
    }

    // ---- the editor takes editing ──────────────────────────────────────
    // The restored tab (bare SQL words, so the completion popup has
    // something to suggest) comes forward; clicking into its "sales" word
    // must focus the editor - the caret bar then blinks, the completion
    // popup opens for the table word, and select-all + one keystroke
    // replaces the text (the onInput round trip lands it in the tab's sql
    // and the controlled value comes back equal).
    try clickText(&application, "检查标签", true);
    // The tab switch commits on the engine thread; wait until the editor's
    // syntax span for "sales" is in the tree (the tree row is the first
    // "sales", the editor span the second).
    {
        var waited: u32 = 0;
        var found = false;
        while (waited < 2500 and !found) : (waited += 30) {
            try application.frame();
            var texts = collectTexts(application.root_node);
            defer texts.deinit(std.heap.page_allocator);
            var count: usize = 0;
            for (texts.items) |t| {
                if (std.mem.eql(u8, t, "sales")) count += 1;
            }
            found = count >= 2;
            if (!found) sleepMs(30);
        }
        if (!found) {
            say("FAIL: the editor's sales span did not appear\n");
            return error.EditorTextMissing;
        }
    }
    // "sales" is the tree's table row first, the editor's span second.
    try clickTextNth(&application, "sales", 1, true);
    // The caret bar (the focused editor's blinking caret) - poll across a
    // blink cycle (530 ms), the parity gates the paint.
    if ((try waitCaretX(&application, 900)) == null) {
        say("FAIL: the editor caret bar did not appear\n");
        return error.CaretMissing;
    }
    say("MYTABLE_CARET_OK\n");
    // The completion popup for the clicked word (a table name).
    try pollRect(&application, 0xFFFFFFFF, 100, 1000, 300);
    say("MYTABLE_POPUP_OK\n");
    {
        const win = application.window;
        win.queue.push(.{ .key = .{ .key = .a, .scancode = 0, .action = .press, .mods = .{ .control = true } } });
        try application.frame();
        try typeChar(&application, 'Z');
        try expectText(&application, "Z", 100);
    }
    say("MYTABLE_EDIT_OK\n");

    // ---- the current-line band is steady while the caret blinks ----------
    // The band marks the focused caret row with a fixed wash; only the
    // caret bar follows the 530 ms blink phase. Assert the band exists on a
    // caret-off frame (it used to vanish with the caret).
    {
        var waited: u32 = 0;
        while (waited < 400 and !hasRectBackground(&application, 0xFFEFF4FB, 200)) : (waited += 20) {
            try application.frame();
            sleepMs(20);
        }
        if (!hasRectBackground(&application, 0xFFEFF4FB, 200)) {
            say("FAIL: the focused editor paints no current-line band\n");
            return error.CaretBandMissing;
        }
        var saw_off = false;
        waited = 0;
        while (waited < 1400) : (waited += 20) {
            try application.frame();
            if (caretBarX(&application) == null) {
                saw_off = true;
                break;
            }
            sleepMs(20);
        }
        if (!saw_off) {
            say("FAIL: the caret never blinked off\n");
            return error.CaretNeverOff;
        }
        if (!hasRectBackground(&application, 0xFFEFF4FB, 200)) {
            say("FAIL: the current-line band vanished with the caret\n");
            return error.CaretBandBlinked;
        }
        say("MYTABLE_CURRENTLINE_OK\n");
    }

    // Switching tabs hands the editor back each tab's own SQL: away to the
    // products tab, then back - the restored tab still carries the probe's
    // "Z" (the edit round-tripped through the store), not the old SQL.
    try clickText(&application, "products", true);
    try clickText(&application, "检查标签", true);
    try expectText(&application, "Z", 200);
    say("MYTABLE_EDIT_RESTORE_OK\n");

    // ---- the 连接 → 数据库 scope runs the editor's query ----------------
    // The editor now requires both choices: pick 本地数据库, then main, then
    // run. Selecting the connection must not swallow the query; it sends
    // `USE memory.main` and the grid returns the probe value.
    {
        try clickText(&application, "选择连接", true);
        try expectTextWaited(&application, "本地数据库", 1500);
        // The sidebar carries the group label first; the menu item is last.
        try clickLastText(&application, "本地数据库");
        sleepMs(200);
        try application.frame();
        // The dropdown item and the sidebar group label share the text; the
        // overlay layout on Linux can put either first. Try each match until
        // the trigger label disappears.
        if (builtin.os.tag == .linux) {
            var attempt: usize = 0;
            while (textCount(&application, "选择连接") > 0 and attempt < 4) : (attempt += 1) {
                clickTextNth(&application, "本地数据库", attempt, true) catch {};
                sleepMs(120);
                try application.frame();
            }
        }
        try expectGoneWaited(&application, "选择连接", 3000);
        try application.frame();
        try application.frame();
        try clickText(&application, "选择数据库", true);
        try expectTextWaited(&application, "main", 1200);
        try clickText(&application, "main", true);
        try expectGoneWaited(&application, "选择数据库", 1500);
        try application.frame();
        try application.frame();
        try clickEditorPane(&application);
        const win = application.window;
        win.queue.push(.{ .key = .{ .key = .a, .scancode = 0, .action = .press, .mods = .{ .control = true } } });
        try application.frame();
        win.queue.push(.{ .key = .{ .key = .backspace, .scancode = 0, .action = .press, .mods = .{} } });
        try application.frame();
        try typeText(&application, "SELECT 777 AS scope_probe");
        // A real toolbar click, not just Ctrl+Enter: the old failure was
        // that picking a connection swallowed the run gesture.
        try clickRunButton(&application);
        try expectTextWaited(&application, "777", 3000);
        say("MYTABLE_CONN_SCOPE_OK\n");
    }

    // ---- the "--" + CJK comment line ———————————————————————————————
    // A line starting with "--" followed by CJK characters: arrow keys
    // walk the caret across the comment sign and each CJK glyph, and the
    // caret bar tracks the column (Skia splits a mixed-width span into
    // several rects; caretX must read the last one, not just the first).
    {
        // Re-focus the editor explicitly by clicking inside it: the tab
        // switch above can leave the keyboard focus on the strip, which
        // made the first arrow key a no-op on some runs.
        try clickEditorPane(&application);
        const win = application.window;
        win.queue.push(.{ .key = .{ .key = .a, .scancode = 0, .action = .press, .mods = .{ .control = true } } });
        try application.frame();
        try typeChar(&application, '-');
        try typeChar(&application, '-');
        try typeChar(&application, 0x4e2d); // 中
        try typeChar(&application, 0x6587); // 文
        // Wait for the caret bar (1.6px wide, caret blue) to appear - the
        // bar blinks, so pump frames until it shows (like the caret poll).
        const x_start = (try waitCaretX(&application, 1500)) orelse {
            say("FAIL: the caret bar did not appear for the CJK comment line\n");
            return error.CaretMissing;
        };
        // Two left steps: wait for the caret to actually move. A single
        // frame after the key can still paint the pre-move bar, so checking
        // the first visible bar made this flaky.
        var prev = x_start;
        var step: usize = 0;
        while (step < 2) : (step += 1) {
            win.queue.push(.{ .key = .{ .key = .left, .scancode = 0, .action = .press, .mods = .{} } });
            try application.frame();
            var moved = false;
            var waited: u32 = 0;
            while (waited < 1200 and !moved) : (waited += 30) {
                try application.frame();
                if (caretBarX(&application)) |x| {
                    if (x < prev - 5) {
                        prev = x;
                        moved = true;
                    }
                }
                if (!moved) sleepMs(30);
            }
            if (!moved) {
                sayF("FAIL: arrow left did not move the caret (step {d}, x={d:.1})\n", .{ step, prev });
                return error.CaretStuck;
            }
        }
        // Two right steps: the bar must return to (near) its start.
        while (step < 4) : (step += 1) {
            win.queue.push(.{ .key = .{ .key = .right, .scancode = 0, .action = .press, .mods = .{} } });
            try application.frame();
            var moved = false;
            var waited: u32 = 0;
            while (waited < 1200 and !moved) : (waited += 30) {
                try application.frame();
                if (caretBarX(&application)) |x| {
                    if (x > prev + 5) {
                        prev = x;
                        moved = true;
                    }
                }
                if (!moved) sleepMs(30);
            }
            if (!moved) {
                sayF("FAIL: arrow right did not move the caret (step {d}, x={d:.1})\n", .{ step, prev });
                return error.CaretStuck;
            }
        }
        if (prev < x_start - 5) {
            sayF("FAIL: the caret rounded trip ended off ({d:.1} -> {d:.1})\n", .{ x_start, prev });
            return error.CaretStuck;
        }
        sayF("MYTABLE_CJK_COMMENT_OK start={d:.1} end={d:.1}\n", .{ x_start, prev });
    }

    // ---- rapid typing: a frame batch does not drop characters -----------
    // Real typing batches several char callbacks between two frames. Every
    // one must land in the native buffer and the single coalesced post must
    // still carry the whole word to the controlled store.
    {
        try clickEditorPane(&application);
        const win = application.window;
        const probe = "fastbatchxyz";
        for (probe) |ch| {
            win.queue.push(.{ .char = .{ .codepoint = @intCast(ch), .mods = .{} } });
        }
        try application.frame();
        try expectTextWaited(&application, probe, 1200);
        // The coalesced post must also have reached the controlled store:
        // switch away and back, and the word is still in the buffer.
        try clickText(&application, "products", true);
        try clickText(&application, "检查标签", true);
        try expectTextWaited(&application, probe, 1200);
        say("MYTABLE_FASTTYPE_OK\n");
    }

    // ---- the sidebar search filters the tree ──────────────────────────────
    // Click the search box (its placeholder is the click target), type
    // "prod", and the tree keeps products while sales (and the column
    // rows) disappear.
    try clickText(&application, "搜索表、列…", true);
    try typeChar(&application, 'p');
    try typeChar(&application, 'r');
    try typeChar(&application, 'o');
    try typeChar(&application, 'd');
    try expectGone(&application, "BIGINT", 300);
    try expectText(&application, "products", 100);
    say("MYTABLE_SEARCH_OK\n");
    // Clear the filter again: the remaining interaction checks and the
    // final screenshot should show the full rail (both the connection tree
    // and the bottom file browser). Click the field's text first - the
    // tree re-render between keystrokes can leave the input unfocused - then
    // select-all + backspace.
    {
        try clickText(&application, "prod", true);
        const win = application.window;
        win.queue.push(.{ .key = .{ .key = .a, .scancode = 0, .action = .press, .mods = .{ .control = true } } });
        try application.frame();
        win.queue.push(.{ .key = .{ .key = .backspace, .scancode = 0, .action = .press, .mods = .{} } });
        try application.frame();
    }
    try expectTextWaited(&application, "sales", 1200);
    try expectTextWaited(&application, "ck_csv", 1200);

    // ---- the SQL editor's rich context menu ─────────────────────────────
    // A right-press in the editor hands the selection + pointer to TSX, which
    // opens the shadcn MenuPanel (运行 / SQL 内容助理 / 复制选中的查询 /
    // 剪切 / 复制 / 粘贴 / 全选 / 撤销 / 保存...). 全选 crosses back as the
    // native editor command and selects the buffer; the panel closes.
    {
        var nodes: std.ArrayList(*node_mod.Node) = .empty;
        defer nodes.deinit(std.heap.page_allocator);
        try collect(application.root_node, &nodes);
        var editor: ?*node_mod.Node = null;
        for (nodes.items) |n| {
            // The SQL editor is the only component with the app's key -
            // the sidebar search box is a plain Input over the same field
            // renderer (and carries the same hooks), so discriminate by the
            // component key, then walk to the marked rect inside it.
            if (n.kind != .component) continue;
            if (n.key == null or !std.mem.eql(u8, n.key.?, "mytable-editor")) continue;
            editor = findEditorRect(n);
            break;
        }
        const ed_node = editor orelse {
            say("FAIL: the editor area was not found in the tree\n");
            return error.EditorMissing;
        };
        const ex: f32 = ed_node.layout.x + ed_node.layout.w / 2;
        const ey: f32 = ed_node.layout.y + 20;
        const win = application.window;
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = ex, .y = ey } });
        try application.frame();
        try expectTextWaited(&application, "SQL 内容助理", 1200);
        try expectTextWaited(&application, "复制选中的查询", 1200);
        expectTextWaited(&application, "全选", 1200) catch |err| {
            say("FAIL: the editor context menu did not open\n");
            return err;
        };
        try clickText(&application, "全选", true);
        try expectGoneWaited(&application, "SQL 内容助理", 1200);
        say("MYTABLE_CONTEXT_MENU_OK\n");
    }

    // ---- the menu dismisses on a press outside ───────────────────────────
    // A right-click opens the menu; a left press anywhere outside the menu
    // closes it immediately - not only a pick.
    {
        var nodes: std.ArrayList(*node_mod.Node) = .empty;
        defer nodes.deinit(std.heap.page_allocator);
        try collect(application.root_node, &nodes);
        var editor: ?*node_mod.Node = null;
        for (nodes.items) |n| {
            if (n.kind != .component) continue;
            if (n.key == null or !std.mem.eql(u8, n.key.?, "mytable-editor")) continue;
            editor = findEditorRect(n);
            break;
        }
        const ed_node = editor orelse {
            say("FAIL: the editor area was not found in the tree\n");
            return error.EditorMissing;
        };
        const ex: f32 = ed_node.layout.x + ed_node.layout.w / 2;
        const ey: f32 = ed_node.layout.y + 20;
        const win = application.window;
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = ex, .y = ey } });
        try application.frame();
        try expectTextWaited(&application, "SQL 内容助理", 1200);
        // A left press on the tab strip's empty middle area (well outside
        // the menu) must close the overlay panel.
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = 800, .y = 100 } });
        try application.frame();
        win.queue.push(.{ .cursor_move = .{ .x = 800, .y = 100 } });
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = 800, .y = 100 } });
        try application.frame();
        try expectGoneWaited(&application, "SQL 内容助理", 1200);
        say("MYTABLE_CONTEXT_DISMISS_OK\n");
    }

    // ---- the white-on-blue selection ─────────────────────────────────────
    // The 全选 above left the full text of the restored tab selected. The
    // editor paints that selection as white glyphs over the blue highlight:
    // every span the selection touches carries a non-empty selection range.
    {
        var nodes: std.ArrayList(*node_mod.Node) = .empty;
        defer nodes.deinit(std.heap.page_allocator);
        try collect(application.root_node, &nodes);
        var text_with_sel: usize = 0;
        for (nodes.items) |n| {
            if (n.kind != .text) continue;
            if (n.style.selection) |sel| {
                if (sel.end > sel.start) text_with_sel += 1;
            }
        }
        if (text_with_sel == 0) {
            say("FAIL: the selected spans carry no selection range\n");
            return error.SelectionMissing;
        }
        say("MYTABLE_SELECTION_OK\n");
    }

    // ---- 运行 from the editor menu executes the selected SQL --------------
    // The DBeaver-style menu's first item must run the selection, not the
    // stale buffer or the whole tab: replace the buffer with one statement,
    // select it all, right-click, then click 运行.
    {
        try clickEditorPane(&application);
        const win = application.window;
        win.queue.push(.{ .key = .{ .key = .a, .scancode = 0, .action = .press, .mods = .{ .control = true } } });
        try application.frame();
        win.queue.push(.{ .key = .{ .key = .backspace, .scancode = 0, .action = .press, .mods = .{} } });
        try application.frame();
        try typeText(&application, "SELECT 88888 AS picked_probe");
        win.queue.push(.{ .key = .{ .key = .a, .scancode = 0, .action = .press, .mods = .{ .control = true } } });
        try application.frame();
        const ed = try editorContentRect(&application);
        const ex: f32 = ed.layout.x + ed.layout.w / 2;
        const ey: f32 = ed.layout.y + 20;
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = ex, .y = ey } });
        try application.frame();
        try expectTextWaited(&application, "运行", 1200);
        try clickText(&application, "运行", true);
        try expectTextWaited(&application, "88888", 5000);
        say("MYTABLE_RUN_SELECTION_OK\n");
    }

    // ---- 运行 uses the selected line, not the whole multi-line buffer ----
    // A selection that starts mid-buffer is the interesting case: the menu
    // must carry exactly the highlighted bytes, newline included.
    {
        try clickEditorPane(&application);
        const win = application.window;
        win.queue.push(.{ .key = .{ .key = .a, .scancode = 0, .action = .press, .mods = .{ .control = true } } });
        try application.frame();
        win.queue.push(.{ .key = .{ .key = .backspace, .scancode = 0, .action = .press, .mods = .{} } });
        try application.frame();
        try typeText(&application, "SELECT 11111 AS first_probe");
        win.queue.push(.{ .key = .{ .key = .enter, .scancode = 0, .action = .press, .mods = .{} } });
        try application.frame();
        try typeText(&application, "SELECT 22222 AS second_probe");
        // Shift+Home: from the end of line 2 back to its start.
        win.queue.push(.{ .key = .{ .key = .home, .scancode = 0, .action = .press, .mods = .{ .shift = true } } });
        try application.frame();
        const ed = try editorContentRect(&application);
        const ex: f32 = ed.layout.x + ed.layout.w / 2;
        const ey: f32 = ed.layout.y + 20;
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = ex, .y = ey } });
        try application.frame();
        try expectTextWaited(&application, "运行", 1200);
        try clickText(&application, "运行", true);
        try expectTextWaited(&application, "22222", 5000);
        say("MYTABLE_RUN_SELECTION_LINE_OK\n");
    }

    // ---- DDL / DML scripts run too --------------------------------------
    // The whole buffer is sent as one script: the engine splits it and runs
    // the statements in order (CREATE / INSERT / SELECT), not just a single
    // query. A command-only script (no result columns) reports success.
    {
        try clickEditorPane(&application);
        const win = application.window;
        win.queue.push(.{ .key = .{ .key = .a, .scancode = 0, .action = .press, .mods = .{ .control = true } } });
        try application.frame();
        win.queue.push(.{ .key = .{ .key = .backspace, .scancode = 0, .action = .press, .mods = .{} } });
        try application.frame();
        try typeText(&application, "CREATE TABLE IF NOT EXISTS script_probe(x INTEGER);");
        win.queue.push(.{ .key = .{ .key = .enter, .scancode = 0, .action = .press, .mods = .{} } });
        try application.frame();
        try typeText(&application, "INSERT INTO script_probe VALUES (1),(2),(3);");
        win.queue.push(.{ .key = .{ .key = .enter, .scancode = 0, .action = .press, .mods = .{} } });
        try application.frame();
        try typeText(&application, "SELECT count(*) AS script_rows, 42 AS answer FROM script_probe");
        // No selection: the editor menu's 运行 runs the whole buffer.
        const ed = try editorContentRect(&application);
        const ex: f32 = ed.layout.x + ed.layout.w / 2;
        const ey: f32 = ed.layout.y + 20;
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = ex, .y = ey } });
        try application.frame();
        try expectTextWaited(&application, "运行", 1200);
        try clickText(&application, "运行", true);
        try expectTextWaited(&application, "script_rows", 8000);
        // The 消息 tab carries the script summary: 3 inserted rows land in
        // one statement, plus the CREATE and the SELECT.
        try clickText(&application, "消息", true);
        try expectTextWaited(&application, "3 行变更", 3000);
        say("MYTABLE_SCRIPT_OK\n");
    }

    // ---- the result grid supports cell selection + right-click copy -----
    // The script test left the `script_rows / answer` grid on screen (the
    // message tab was active): switch back to 结果, drag across both cells
    // (the text must paint selected), then 全选 + 复制 through the menu.
    {
        try clickText(&application, "结果", true);
        expectTextWaited(&application, "script_rows", 2000) catch |err| {
            say("FAIL: script_rows vanished after switching back to 结果\n");
            return err;
        };
        // The Table measures its body from the previous frame: pump two so
        // the hit test has real geometry before the right press.
        try application.frame();
        try application.frame();
        var nodes: std.ArrayList(*node_mod.Node) = .empty;
        defer nodes.deinit(std.heap.page_allocator);
        try collect(application.root_node, &nodes);
        var header: ?*node_mod.Node = null;
        for (nodes.items) |n| {
            if (n.kind != .text) continue;
            const t = n.text orelse continue;
            if (std.mem.eql(u8, t, "script_rows")) header = n;
        }
        const h = header orelse {
            say("FAIL: the script_rows header was not found\n");
            return error.GridHeaderMissing;
        };
        var cell: ?*node_mod.Node = null;
        for (nodes.items) |n| {
            if (n.kind != .text) continue;
            const t = n.text orelse continue;
            if (!std.mem.eql(u8, t, "3")) continue;
            if (n.layout.y <= h.layout.y or n.layout.y > h.layout.y + 90) continue;
            if (n.layout.x < h.layout.x - 24 or n.layout.x > h.layout.x + h.layout.w + 48) continue;
            cell = n;
            break;
        }
        const cnode = cell orelse {
            say("FAIL: the script_rows body cell was not found\n");
            return error.GridCellMissing;
        };
        const x = cnode.layout.x + cnode.layout.w / 2;
        const y = cnode.layout.y + cnode.layout.h / 2;
        const win = application.window;
        const clipboard_ok = blk: {
            // A non-blocking probe: the clipboard can be claimed between the
            // lock check and the copy, so prove a write/read round trip.
            // The wrapper mirrors every copy into an in-process buffer, so the
            // round trip works even while a clipboard monitor holds the system one.
            _ = zui.skia.clipboardSetText("__probe__");
            var probe: [64]u8 = undefined;
            break :blk std.mem.eql(u8, zui.skia.clipboardGetText(&probe), "__probe__");
        };

        // Drag from the count cell to the `42` cell: both labels must paint
        // a selection range afterwards (the main "text can be selected" path).
        var answer: ?*node_mod.Node = null;
        for (nodes.items) |n| {
            if (n.kind != .text) continue;
            const t = n.text orelse continue;
            if (!std.mem.eql(u8, t, "42")) continue;
            if (@abs(n.layout.y - cnode.layout.y) > 6) continue;
            if (n.layout.x <= cnode.layout.x) continue;
            answer = n;
            break;
        }
        const anode = answer orelse {
            say("FAIL: the answer cell was not found\n");
            return error.GridCellMissing;
        };
        const ax = anode.layout.x + anode.layout.w / 2;
        const ay = anode.layout.y + anode.layout.h / 2;
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
        try application.frame();
        win.queue.push(.{ .cursor_move = .{ .x = ax, .y = ay } });
        try application.frame();
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = ax, .y = ay } });
        try application.frame();
        try application.frame();
        {
            var after: std.ArrayList(*node_mod.Node) = .empty;
            defer after.deinit(std.heap.page_allocator);
            try collect(application.root_node, &after);
            var sel_a = false;
            var sel_b = false;
            for (after.items) |n| {
                if (n.kind != .text or n.style.selection == null) continue;
                const t = n.text orelse continue;
                if (std.mem.eql(u8, t, "3")) sel_a = true;
                if (std.mem.eql(u8, t, "42")) sel_b = true;
            }
            if (!sel_a or !sel_b) {
                say("FAIL: the drag did not select both grid cells\n");
                return error.GridDragSelectionFailed;
            }
        }
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = x, .y = y } });
        try application.frame();
        win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .release, .mods = .{}, .x = x, .y = y } });
        try application.frame();
        expectTextWaited(&application, "全选", 1200) catch |err| {
            say("FAIL: the grid context menu did not open\n");
            return err;
        };
        try clickText(&application, "全选", true);
        try application.frame();
        try application.frame();
        // The selected cells paint with a selection range (white glyphs on
        // the blue highlight) - independent of the clipboard.
        {
            var after: std.ArrayList(*node_mod.Node) = .empty;
            defer after.deinit(std.heap.page_allocator);
            try collect(application.root_node, &after);
            var painted: usize = 0;
            for (after.items) |n| {
                if (n.kind == .text and n.style.selection != null) painted += 1;
            }
            if (painted == 0) {
                say("FAIL: the 全选 grid command painted no selection\n");
                return error.GridSelectionMissing;
            }
        }
        if (clipboard_ok) {
            // Re-open the menu on the now fully selected grid and copy.
            win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = x, .y = y } });
            try application.frame();
            win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
            win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .release, .mods = .{}, .x = x, .y = y } });
            try application.frame();
            expectTextWaited(&application, "复制", 1200) catch |err| {
                say("FAIL: the grid copy menu did not open\n");
                return err;
            };
            try clickText(&application, "复制", true);
            var clip: [4096]u8 = undefined;
            const got = zui.skia.clipboardGetText(&clip);
            if (got.len == 0) {
                // The shared clipboard can be held by another process even
                // after the non-blocking probe: the painted selection is the
                // durable assertion, the content check is best-effort.
                say("NOTE: clipboard unavailable; grid copy content skipped\n");
            } else if (!std.mem.eql(u8, got, "3\t42")) {
                sayF("FAIL: the grid selection copy was '{s}'\n", .{got});
                return error.GridCopyFailed;
            }
        }
        // A plain click on a selected cell clears the highlight instead of
        // leaving it up.
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = x, .y = y } });
        try application.frame();
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = x, .y = y } });
        try application.frame();
        try application.frame();
        {
            var after: std.ArrayList(*node_mod.Node) = .empty;
            defer after.deinit(std.heap.page_allocator);
            try collect(application.root_node, &after);
            var painted: usize = 0;
            for (after.items) |n| {
                if (n.kind == .text and n.style.selection != null) painted += 1;
            }
            if (painted > 0) {
                say("FAIL: clicking a selected grid cell did not clear it\n");
                return error.GridSelectionSticky;
            }
        }
        say("MYTABLE_GRID_SELECT_OK\n");
    }

    // ---- a command-only statement shows text, not a table --------------
    // DuckDB answers ALTER with a one-column "Success" result; the engine
    // treats every non-query statement as a command, so the dock shows the
    // success state and the server's information as plain text.
    {
        try clickEditorPane(&application);
        const win = application.window;
        win.queue.push(.{ .key = .{ .key = .a, .scancode = 0, .action = .press, .mods = .{ .control = true } } });
        try application.frame();
        win.queue.push(.{ .key = .{ .key = .backspace, .scancode = 0, .action = .press, .mods = .{} } });
        try application.frame();
        try typeText(&application, "ALTER TABLE script_probe ADD COLUMN y INTEGER");
        const ed = try editorContentRect(&application);
        const ex: f32 = ed.layout.x + ed.layout.w / 2;
        const ey: f32 = ed.layout.y + 20;
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = ex, .y = ey } });
        try application.frame();
        try expectTextWaited(&application, "运行", 1200);
        try clickText(&application, "运行", true);
        expectTextWaited(&application, "执行成功", 8000) catch |err| {
            say("FAIL: the command success state was not shown\n");
            return err;
        };
        expectTextWaited(&application, "执行完成", 3000) catch |err| {
            say("FAIL: the command result was not shown as text\n");
            return err;
        };
        say("MYTABLE_COMMAND_OK\n");
    }

    // ---- the command message itself is selectable text ------------------
    // It is a `<SelectableText>`: right-click → 全选 → 复制 puts the status
    // text on the clipboard instead of leaving a dead label.
    {
        var nodes: std.ArrayList(*node_mod.Node) = .empty;
        defer nodes.deinit(std.heap.page_allocator);
        try collect(application.root_node, &nodes);
        var message: ?*node_mod.Node = null;
        for (nodes.items) |n| {
            if (n.kind != .text) continue;
            const t = n.text orelse continue;
            if (std.mem.indexOf(u8, t, "执行完成") != null) {
                message = n;
                break;
            }
        }
        const mnode = message orelse {
            say("FAIL: the command message text was not found\n");
            return error.CommandTextMissing;
        };
        const x = mnode.layout.x + mnode.layout.w / 2;
        const y = mnode.layout.y + mnode.layout.h / 2;
        const win = application.window;
        const clipboard_ok = blk: {
            // A non-blocking probe: the clipboard can be claimed between the
            // lock check and the copy, so prove a write/read round trip.
            // The wrapper mirrors every copy into an in-process buffer, so the
            // round trip works even while a clipboard monitor holds the system one.
            _ = zui.skia.clipboardSetText("__probe__");
            var probe: [64]u8 = undefined;
            break :blk std.mem.eql(u8, zui.skia.clipboardGetText(&probe), "__probe__");
        };
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = x, .y = y } });
        try application.frame();
        win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .release, .mods = .{}, .x = x, .y = y } });
        try application.frame();
        try expectTextWaited(&application, "全选", 1200);
        try clickText(&application, "全选", true);
        try application.frame();
        try application.frame();
        // The message label carries the selection range after 全选.
        {
            var after: std.ArrayList(*node_mod.Node) = .empty;
            defer after.deinit(std.heap.page_allocator);
            try collect(application.root_node, &after);
            var painted = false;
            for (after.items) |n| {
                if (n.kind != .text) continue;
                if (n.style.selection == null) continue;
                if (n.text != null and std.mem.indexOf(u8, n.text.?, "执行完成") != null) painted = true;
            }
            if (!painted) {
                say("FAIL: the message text painted no selection\n");
                return error.MessageSelectionMissing;
            }
        }
        if (clipboard_ok) {
            win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = x, .y = y } });
            try application.frame();
            win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
            win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .release, .mods = .{}, .x = x, .y = y } });
            try application.frame();
            try expectTextWaited(&application, "复制", 1200);
            try clickText(&application, "复制", true);
            var clip: [4096]u8 = undefined;
            const got = zui.skia.clipboardGetText(&clip);
            if (got.len == 0) {
                say("NOTE: clipboard unavailable; message copy content skipped\n");
            } else if (std.mem.indexOf(u8, got, "执行完成") == null) {
                sayF("FAIL: the message copy was '{s}'\n", .{got});
                return error.CommandCopyFailed;
            }
        }
        say("MYTABLE_MESSAGE_SELECT_OK\n");
    }

    // ---- DELETE from the SQL editor -------------------------------------
    // DuckDB answers DELETE with a one-row `Count` result; a non-query
    // statement reports it as text ("影响 2 行"), never as a grid. The row
    // count probe below proves the DELETE actually reached DuckDB.
    {
        try clickEditorPane(&application);
        const win = application.window;
        win.queue.push(.{ .key = .{ .key = .a, .scancode = 0, .action = .press, .mods = .{ .control = true } } });
        try application.frame();
        win.queue.push(.{ .key = .{ .key = .backspace, .scancode = 0, .action = .press, .mods = .{} } });
        try application.frame();
        try typeText(&application, "DELETE FROM script_probe WHERE x > 1");
        const ed = try editorContentRect(&application);
        const ex: f32 = ed.layout.x + ed.layout.w / 2;
        const ey: f32 = ed.layout.y + 20;
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = ex, .y = ey } });
        try application.frame();
        try expectTextWaited(&application, "运行", 1200);
        try clickText(&application, "运行", true);
        expectTextWaited(&application, "影响 2 行", 8000) catch |err| {
            say("FAIL: DELETE did not report the affected rows as text\n");
            return err;
        };
        var left = try engineRun(db_engine, &.{"SELECT count(*) FROM script_probe"}, true);
        defer left.deinit();
        if (left.rows.len != 1 or !std.mem.eql(u8, left.rows[0][0] orelse "", "1")) {
            say("FAIL: the DELETE statement did not reach DuckDB\n");
            return error.DeleteFailed;
        }
        say("MYTABLE_DELETE_OK\n");
    }

    // ---- the light/dark theme toggle ───────────────────────────────────
    // The app defaults to the light theme; 视图 switches both palettes and
    // the whole tree re-renders. Click 视图 → 深色主题 and the sidebar flips
    // to the dark panel color; 视图 → 浅色主题 flips it back.
    {
        try clickText(&application, "视图", true);
        try expectTextWaited(&application, "深色主题", 2000);
        try clickText(&application, "深色主题", true);
        var waited: u32 = 0;
        while (waited < 150) : (waited += 30) {
            try application.frame();
            var nodes: std.ArrayList(*node_mod.Node) = .empty;
            defer nodes.deinit(std.heap.page_allocator);
            try collect(application.root_node, &nodes);
            var saw_panel = false;
            for (nodes.items) |n| {
                if (n.kind == .rect and n.style.background == 0xFF09090B) saw_panel = true;
            }
            if (saw_panel) break;
            sleepMs(30);
        }
        {
            var nodes: std.ArrayList(*node_mod.Node) = .empty;
            defer nodes.deinit(std.heap.page_allocator);
            try collect(application.root_node, &nodes);
            var saw_panel = false;
            for (nodes.items) |n| {
                if (n.kind == .rect and n.style.background == 0xFF09090B) saw_panel = true;
            }
            if (!saw_panel) {
                say("FAIL: switching to the dark theme did not re-render\n");
                return error.ThemeSwitchMissing;
            }
        }
        try clickText(&application, "视图", true);
        try expectTextWaited(&application, "浅色主题", 2000);
        try clickText(&application, "浅色主题", true);
        waited = 0;
        while (waited < 150) : (waited += 30) {
            try application.frame();
            var nodes: std.ArrayList(*node_mod.Node) = .empty;
            defer nodes.deinit(std.heap.page_allocator);
            try collect(application.root_node, &nodes);
            var saw_panel = false;
            for (nodes.items) |n| {
                if (n.kind == .rect and n.style.background == 0xFFFFFFFF) saw_panel = true;
            }
            if (saw_panel) break;
            sleepMs(30);
        }
        {
            var nodes: std.ArrayList(*node_mod.Node) = .empty;
            defer nodes.deinit(std.heap.page_allocator);
            try collect(application.root_node, &nodes);
            var saw_panel = false;
            for (nodes.items) |n| {
                if (n.kind == .rect and n.style.background == 0xFFFFFFFF) saw_panel = true;
            }
            if (!saw_panel) {
                say("FAIL: switching back to the light theme did not re-render\n");
                return error.ThemeSwitchMissing;
            }
        }
        say("MYTABLE_THEME_OK\n");
    }

    // ---- the projects dock ----------------------------------------------
    // The 项目 tab lists the open scripts, the table bookmarks and the data
    // sources; switching back to 连接 restores the connection navigator.
    {
        try clickText(&application, "项目", true);
        try expectTextWaited(&application, "脚本", 1000);
        try expectTextWaited(&application, "数据源", 1000);
        try expectTextWaited(&application, "书签", 1000);
        try clickTextNth(&application, "连接", 1, true);
        try expectText(&application, "本地数据库", 200);
        say("MYTABLE_PROJECTS_OK\n");
    }

    // ---- the tree context menu ------------------------------------------
    // A right-press on a row reports its payload + pointer to the TSX side;
    // the shared MenuPanel opens with the row's actions. Open the products
    // table through the menu.
    {
        var nodes: std.ArrayList(*node_mod.Node) = .empty;
        defer nodes.deinit(std.heap.page_allocator);
        try collect(application.root_node, &nodes);
        var label: ?*node_mod.Node = null;
        for (nodes.items) |n| {
            const t = n.text orelse continue;
            if (std.mem.eql(u8, t, "products")) {
                label = n;
                break;
            }
        }
        const anchor = label orelse return error.ClickTargetMissing;
        const x = anchor.layout.x + anchor.layout.w / 2;
        const y = anchor.layout.y + anchor.layout.h / 2;
        const win = application.window;
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .press, .mods = .{}, .x = x, .y = y } });
        try application.frame();
        win.queue.push(.{ .cursor_move = .{ .x = x, .y = y } });
        win.queue.push(.{ .mouse_button = .{ .button = .right, .action = .release, .mods = .{}, .x = x, .y = y } });
        try application.frame();
        try expectTextWaited(&application, "打开数据", 1200);
        try expectTextWaited(&application, "复制高级信息", 1200);
        // Use the non-query action: a running query would commit the tree
        // while the wizard test below types, making that input flaky.
        try clickText(&application, "复制", true);
        try expectTextWaited(&application, "已复制", 1500);
        say("MYTABLE_TREE_MENU_OK\n");
    }

    // ---- the window buttons on the menu row ─────────────────────────────
    // The app drew its own caption: the menu row's right edge carries the
    // minimize / maximize / close buttons (no separate title bar, no
    // MyTable label). This test must run BEFORE the screenshot below: the
    // exit_after_frames mechanism itself closes the window, which would
    // make a close-button assertion pass without the button.
    {
        const win = application.window;
        if (win.shouldClose()) {
            say("FAIL: the window was already closing before the caption test\n");
            return error.WindowClosingEarly;
        }
        // The drag area between the menu headers and the buttons is the
        // row's spacer: the bar must have grown into the space its parent
        // allots, or dragging the window by the menu row is impossible.
        var nodes: std.ArrayList(*node_mod.Node) = .empty;
        defer nodes.deinit(std.heap.page_allocator);
        try collect(application.root_node, &nodes);
        var drag_w: f32 = 0;
        for (nodes.items) |n| {
            if (n.onmousedown == null) continue;
            if (n.layout.y >= 38) continue; // the caption row is the top strip
            if (n.layout.w > drag_w) drag_w = n.layout.w;
        }
        if (drag_w < 400) {
            sayF("FAIL: the caption drag area is only {d:.0}px wide\n", .{drag_w});
            return error.DragAreaTooSmall;
        }
        sayF("MYTABLE_DRAGAREA_OK w={d:.0}\n", .{drag_w});
        // Clicking a header arms the menubar: hovering any header opens its
        // dropdown (the open menu switches over); clicking outside disarms
        // it - hover does nothing until the next click.
        {
            // Click the 文件 header: arms the menubar and opens its menu.
            try clickText(&application, "文件", true);
            try expectTextWaited(&application, "打开本地文件…", 3000);
            // Hovering the 工具 header switches the dropdown to 工具.
            var hdr_nodes: std.ArrayList(*node_mod.Node) = .empty;
            defer hdr_nodes.deinit(std.heap.page_allocator);
            try collect(application.root_node, &hdr_nodes);
            var tool_label: ?*node_mod.Node = null;
            var tool_view: ?*node_mod.Node = null;
            for (hdr_nodes.items) |n| {
                if (n.kind != .text) continue;
                if (n.layout.y >= 38) continue; // the menubar row
                const t = n.text orelse continue;
                if (std.mem.eql(u8, t, "工具")) {
                    tool_label = n;
                    tool_view = findViewAncestor(n);
                    break;
                }
            }
            const tool = tool_label orelse {
                say("FAIL: the 工具 menu header was not found\n");
                return error.HeaderMissing;
            };
            const w = application.window;
            _ = tool;
            // Hover over the 工具 header (cursor moves onto the header view).
            const view = tool_view orelse tool_label.?;
            const cx = view.layout.x + view.layout.w / 2;
            const cy = view.layout.y + view.layout.h / 2;
            w.queue.push(.{ .cursor_move = .{ .x = cx, .y = cy } });
            try application.frame();
            try expectTextWaited(&application, "查看执行计划 (EXPLAIN)", 3000);
            // Click outside the menu (the tab strip's empty middle): disarms
            // the hover interaction.
            w.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = 800, .y = 100 } });
            try application.frame();
            w.queue.push(.{ .cursor_move = .{ .x = 800, .y = 100 } });
            w.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = 800, .y = 100 } });
            try application.frame();
            // The dropdown is gone.
            try expectGoneWaited(&application, "查看执行计划 (EXPLAIN)", 3000);
            // Hovering the 文件 header does nothing: no fill, no dropdown.
            var file_nodes: std.ArrayList(*node_mod.Node) = .empty;
            defer file_nodes.deinit(std.heap.page_allocator);
            try collect(application.root_node, &file_nodes);
            var file_label: ?*node_mod.Node = null;
            var file_view: ?*node_mod.Node = null;
            for (file_nodes.items) |n| {
                if (n.kind != .text) continue;
                if (n.layout.y >= 38) continue; // the menubar row
                const t = n.text orelse continue;
                if (std.mem.eql(u8, t, "文件")) {
                    file_label = n;
                    file_view = findViewAncestor(n);
                    break;
                }
            }
            const file_hdr = file_label orelse {
                say("FAIL: the 文件 menu header was not found\n");
                return error.HeaderMissing;
            };
            _ = file_hdr;
            const fview = file_view orelse file_label.?;
            w.queue.push(.{ .cursor_move = .{ .x = fview.layout.x + fview.layout.w / 2, .y = fview.layout.y + fview.layout.h / 2 } });
            var waited: u32 = 0;
            var saw_fill = false;
            var saw_menu = false;
            while (waited < 400 and !saw_fill and !saw_menu) : (waited += 30) {
                try application.frame();
                var hover3_nodes: std.ArrayList(*node_mod.Node) = .empty;
                defer hover3_nodes.deinit(std.heap.page_allocator);
                try collect(application.root_node, &hover3_nodes);
                for (hover3_nodes.items) |n| {
                    if (n.kind != .rect) continue;
                    if (n.layout.y >= 38) continue;
                    // Only the header pills (58x24): the active tab in the
                    // strip below shares the same muted color in the
                    // shadcn palette.
                    if (n.layout.w > 60 or n.layout.h > 28) continue;
                    if (n.style.background == 0xFFF4F4F5) saw_fill = true;
                }
                for (hover3_nodes.items) |n| {
                    if (n.kind == .text) {
                        if (n.text) |t| {
                            if (std.mem.indexOf(u8, t, "打开本地文件") != null) saw_menu = true;
                        }
                    }
                }
                if (!saw_fill and !saw_menu) sleepMs(30);
            }
            if (saw_fill) {
                say("FAIL: the headers still carry the hover fill after disarm\n");
                return error.HeaderHoverArmed;
            }
            if (saw_menu) {
                say("FAIL: the dropdown opened on hover after disarm\n");
                return error.DropdownOpensOnHover;
            }
            say("MYTABLE_HOVER_OK\n");
        }
        // The new-connection wizard: the top-level 连接 menu opens it,
        // picking MySQL and pressing 下一步 lands on the connection form;
        // 上一步 then 取消 returns to the workbench. The wizard must be
        // closed before the final screenshot.
        {
            try clickText(&application, "连接", true);
            try expectTextWaited(&application, "新建连接…", 3000);
            try clickText(&application, "新建连接…", true);
            try expectTextWaited(&application, "选择数据库类型", 4000);
            try expectTextWaited(&application, "MySQL", 2000);
            try clickText(&application, "MySQL", true);
            sleepMs(200);
            try application.frame();
            try clickText(&application, "下一步", true);
            try expectTextWaited(&application, "连接信息", 4000);
            try expectTextWaited(&application, "保存并连接", 2000);
            // The wizard's fields are live: type a name, reveal the password
            // with the eye, then type into it.
            try clickText(&application, "连接名称，留空则自动生成", true);
            try typeChar(&application, 'd');
            try typeChar(&application, 'e');
            try typeChar(&application, 'm');
            try typeChar(&application, 'o');
            try expectTextWaited(&application, "demo", 1000);
            try clickText(&application, "显示", true);
            try expectTextWaited(&application, "隐藏", 1000);
            try clickText(&application, "可选", true);
            try typeChar(&application, 'p');
            try typeChar(&application, 'w');
            try expectTextWaited(&application, "pw", 1000);
            try clickText(&application, "上一步", true);
            try expectTextWaited(&application, "选择数据库类型", 2000);
            try clickText(&application, "取消", true);
            try expectGoneWaited(&application, "选择数据库类型", 3000);
            say("MYTABLE_CONNWIZARD_OK\n");
        }
        // The edge zone owns the cursor: at the right border (inside the
        // 5px band) the cursor is the horizontal resize shape, and it
        // returns to the node's shape back over the middle.
        {
            const w = application.window;
            const ex: i32 = @intCast(w.width - 3);
            const ey: i32 = 400;
            w.queue.push(.{ .cursor_move = .{ .x = @floatFromInt(ex), .y = @floatFromInt(ey) } });
            try application.frame();
            if (w.cursor_shape != .hresize) {
                sayF("FAIL: the right edge cursor is {s}, expected hresize\n", .{@tagName(w.cursor_shape)});
                return error.EdgeCursorMissing;
            }
            w.queue.push(.{ .cursor_move = .{ .x = @floatFromInt(@divTrunc(@as(i32, @intCast(w.width)), 2)), .y = @floatFromInt(@divTrunc(@as(i32, @intCast(w.height)), 2)) } });
            try application.frame();
        }
        // The rightmost 46px strip of the row is the close button: pressing
        // it asks the window to close.
        const x: i32 = @intCast(win.width - 23);
        const y: i32 = 15; // the menu row's center (BAR_H = 38)
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .press, .mods = .{}, .x = @floatFromInt(x), .y = @floatFromInt(y) } });
        try application.frame();
        win.queue.push(.{ .cursor_move = .{ .x = @floatFromInt(x), .y = @floatFromInt(y) } });
        win.queue.push(.{ .mouse_button = .{ .button = .left, .action = .release, .mods = .{}, .x = @floatFromInt(x), .y = @floatFromInt(y) } });
        try application.frame();
        try application.frame();
        if (!win.shouldClose()) {
            say("FAIL: the menu row's close button did not request a close\n");
            return error.CloseButtonMissing;
        }
        say("MYTABLE_WINDOWBAR_OK\n");
    }

    // ---- closing every query leaves the shortcut welcome page -------------
    {
        var guard: usize = 0;
        while (textCount(&application, "✕") > 0 and guard < 20) : (guard += 1) {
            try clickTextNth(&application, "✕", 0, true);
            try application.frame();
        }
        try expectTextWaited(&application, "新建数据库连接(C)", 2000);
        try expectTextWaited(&application, "Ctrl+Shift+N", 1500);
        try expectGoneWaited(&application, "✕", 800);
        say("MYTABLE_WELCOME_OK\n");
        // Re-open a query + table tab for the screenshot below.
        try clickText(&application, "＋", true);
        try expectTextWaited(&application, "查询", 1500);
        try doubleClickText(&application, "products", true);
        try expectTextWaited(&application, "p001", 3000);
    }

    // ---- the screenshot ────────────────────────────────────────────────
    // Bring a clean table tab forward and park the pointer in the editor:
    // the screenshot should read as the workbench at rest, not as the last
    // typing / close-button probes.
    {
        try clickTextNth(&application, "products", 1, true);
        const win = application.window;
        win.queue.push(.{ .cursor_move = .{ .x = 620, .y = 420 } });
        try application.frame();
        try application.frame();
    }

    // One final frame of the light shell, written next to the check
    // executable: the visual review of the layout (the automated checks
    // above cover the interactions).
    application.config.exit_after_frames = 1;
    application.config.on_final_frame = onFinalFrame;
    try application.frame();

    say("MYTABLE_OK\n");
}

// ---- the federated engine check ─────────────────────────────────────────────
//
// The联合查询 stack the workbench builds its UI on, exercised headless:
//   1. every extension the sources rely on reports `installed` in
//      duckdb_extensions() (statically linked into duckdb.dll);
//   2. a csv / xlsx / parquet / json round trip through COPY TO + views,
//      ending in one join across the four file formats.

/// Queue one query with a session setup and block on its completion (the
/// caller owns the returned completion).
fn engineRunSetup(engine: *engine_mod.Engine, sql: []const u8, setup: []const u8) !engine_mod.Completion {
    engine.enqueueQueryWithSetup(sql, setup);
    var waited: u32 = 0;
    while (waited < 120_000) : (waited += 20) {
        if (engine.poll()) |opt| return opt;
        sleepMs(20);
    }
    return error.EngineTimeout;
}

/// Enqueue one statement and block on the worker's completion. The check
/// runs before the UI boots, so nothing else polls the single-slot inbox.
fn engineRun(engine: *engine_mod.Engine, sqls: []const []const u8, want_rows: bool) !engine_mod.ResultSet {
    if (sqls.len == 1) {
        engine.enqueueQuery(sqls[0]);
    } else {
        engine.enqueueExec(sqls);
    }
    var waited: u32 = 0;
    while (waited < 120_000) : (waited += 20) {
        if (engine.poll()) |opt| {
            var comp = opt;
            if (!comp.ok) {
                comp.deinit();
                return error.EngineJobFailed;
            }
            // Ownership of a returned result set transfers to the caller:
            // do NOT run comp.deinit() here (it would double-free). A bare
            // completion's message is borrowed (thread-local on the worker),
            // so it is not copied into the returned set.
            if (comp.result) |r| return r;
            if (want_rows) return error.EngineNoResultSet;
            return .{ .alloc = std.heap.page_allocator, .message = "" };
        }
        sleepMs(20);
    }
    return error.EngineTimeout;
}

fn engineExpectRows(set: *engine_mod.ResultSet, min_rows: usize, what: []const u8) !void {
    if (set.failed) {
        sayF("FAIL: {s} - {s}\n", .{ what, set.message });
        return error.EngineJobFailed;
    }
    if (set.rows.len < min_rows) {
        sayF("FAIL: {s} - {d} rows, want >= {d}\n", .{ what, set.rows.len, min_rows });
        return error.EngineRowMissing;
    }
}

fn engineCheck(engine: *engine_mod.Engine) !void {
    // 1. the extension manifest: every source kind MyTable offers needs its
    //    scanner/filesystem compiled in (STATICALLY_LINKED shows installed).
    {
        var set = try engineRun(engine, &.{"SELECT extension_name FROM duckdb_extensions() WHERE extension_name IN " ++
            "('elasticsearch','mysql_scanner','postgres_scanner','httpfs','excel','json','parquet') " ++
            "AND installed = true"}, true);
        defer set.deinit();
        // The elasticsearch extension has no prebuilt DuckDB 2.0.1 Linux
        // binary and its current source targets a newer core API; Linux ships
        // the other six scanners.
        const expected: usize = if (builtin.os.tag == .linux) 6 else 7;
        try engineExpectRows(&set, expected, "extension manifest");
        say("MYTABLE_EXTENSIONS_OK\n");
    }

    // 1b. the pinned engine version (the vendored static-extension build).
    {
        var set = try engineRun(engine, &.{"SELECT version()"}, true);
        defer set.deinit();
        try engineExpectRows(&set, 1, "duckdb version");
        const version = set.rows[0][0] orelse "";
        if (std.mem.indexOf(u8, version, "v2.0.1") == null) {
            sayF("FAIL: DuckDB version is '{s}', want v2.0.1\n", .{version});
            return error.EngineVersionMismatch;
        }
        sayF("MYTABLE_DUCKDB_VERSION_OK {s}\n", .{version});
    }

    // 1c. the connection-scoped query setup: `USE memory.<schema>` runs on
    //     the worker connection before the query, so an unqualified table
    //     name resolves inside that schema for this query only.
    {
        var setup = try engineRun(engine, &.{
            "CREATE SCHEMA zz_scope",
            "CREATE TABLE zz_scope.scoped_probe(v INTEGER)",
            "INSERT INTO zz_scope.scoped_probe VALUES (7)",
        }, false);
        setup.deinit();
        var scoped = try engineRunSetup(
            engine,
            "SELECT v FROM scoped_probe",
            "USE memory; USE zz_scope",
        );
        defer scoped.deinit();
        if (!scoped.ok or scoped.result == null or scoped.result.?.rows.len != 1 or
            !std.mem.eql(u8, scoped.result.?.rows[0][0] orelse "", "7"))
        {
            say("FAIL: the connection scope did not apply to the query\n");
            return error.QueryScopeFailed;
        }
        say("MYTABLE_QUERY_SCOPE_OK\n");
        // Put the worker back on memory.main before dropping the schema:
        // the connection's current schema must not outlive the probe.
        var reset = try engineRunSetup(engine, "SELECT 1", "USE memory.main");
        reset.deinit();
        var drop = try engineRun(engine, &.{"DROP SCHEMA zz_scope CASCADE"}, false);
        drop.deinit();
    }

    // 1d. the MySQL database switch: `switchQueryDatabase` DETACHes and
    //     re-ATTACHes the source under the same alias after a query left that
    //     catalog as the connection's default. DuckDB refuses to DETACH its
    //     default catalog, so disconnectOp selects memory first; prove the
    //     detach/re-ATTACH cycle then succeeds under the same alias.
    {
        var open = try engineRun(engine, &.{
            "ATTACH ':memory:' AS zz_reattach",
            "USE zz_reattach",
        }, false);
        open.deinit();
        var detach = try engineRunSetup(engine, "DETACH zz_reattach", "USE memory");
        defer detach.deinit();
        if (detach.result == null or detach.result.?.failed) {
            const msg = if (detach.result) |r| r.message else "no result";
            sayF("FAIL: could not detach the current catalog ({s})\n", .{msg});
            return error.ReattachFailed;
        }
        var again = try engineRun(engine, &.{"ATTACH ':memory:' AS zz_reattach"}, false);
        again.deinit();
        var probe = try engineRun(engine, &.{"SELECT 1"}, true);
        defer probe.deinit();
        try engineExpectRows(&probe, 1, "reattach probe");
        var cleanup = try engineRun(engine, &.{ "USE memory", "DETACH zz_reattach" }, false);
        cleanup.deinit();
        say("MYTABLE_DB_REATTACH_OK\n");
    }

    // 1e. the MySQL-style scope: the editor sends only `USE "<catalog>"`
    //     (schema empty) because the mysql_scanner fixes the database at
    //     ATTACH. The catalog's default schema must resolve the unqualified
    //     table exactly like it does for an attached DuckDB database.
    {
        var setup = try engineRun(engine, &.{
            "ATTACH ':memory:' AS zz_cat_scope",
            "CREATE TABLE zz_cat_scope.main.cat_probe(v INTEGER)",
            "INSERT INTO zz_cat_scope.main.cat_probe VALUES (11)",
        }, false);
        setup.deinit();
        var scoped = try engineRunSetup(engine, "SELECT v FROM cat_probe", "USE \"zz_cat_scope\"");
        defer scoped.deinit();
        if (scoped.result == null or scoped.result.?.failed or
            scoped.result.?.rows.len != 1 or
            !std.mem.eql(u8, scoped.result.?.rows[0][0] orelse "", "11"))
        {
            say("FAIL: catalog-only scope did not resolve the default schema\n");
            return error.CatalogScopeFailed;
        }
        var cleanup = try engineRun(engine, &.{ "USE memory", "DETACH zz_cat_scope" }, false);
        cleanup.deinit();
        say("MYTABLE_CATALOG_SCOPE_OK\n");
    }

    // 2. the file round trip: %APPDATA%\MyTable\check_export\ carries one
    //    file per format (written by COPY, i.e. by the same readers the
    //    app's open_file flow uses), then one query joins all four.
    {
        const dir_path = win32.appDataPath(std.heap.page_allocator, "check_export") catch return error.NoAppData;
        defer std.heap.page_allocator.free(dir_path);
        win32.ensureDir(std.heap.page_allocator, dir_path);
        // SQL string paths: forward slashes, no escaping needed.
        for (dir_path) |*c| {
            if (c.* == '\\') c.* = '/';
        }

        var sqls: [16][]const u8 = undefined;
        var n: usize = 0;
        const mk = struct {
            fn sql(alloc: std.mem.Allocator, comptime fmt: []const u8, args: anytype) []const u8 {
                return std.fmt.allocPrint(alloc, fmt, args) catch unreachable;
            }
        };
        const d = dir_path;
        sqls[n] = mk.sql(std.heap.page_allocator, "COPY (SELECT 1 AS id, 'x' AS csv_only) TO '{s}/t.csv' (FORMAT CSV, HEADER, OVERWRITE TRUE)", .{d});
        n += 1;
        sqls[n] = mk.sql(std.heap.page_allocator, "COPY (SELECT 1 AS id, 's' AS xlsx_only) TO '{s}/t.xlsx' (FORMAT XLSX, HEADER true, OVERWRITE TRUE)", .{d});
        n += 1;
        sqls[n] = mk.sql(std.heap.page_allocator, "COPY (SELECT 1 AS id, 42 AS parquet_only) TO '{s}/t.parquet' (FORMAT PARQUET, OVERWRITE TRUE)", .{d});
        n += 1;
        sqls[n] = mk.sql(std.heap.page_allocator, "COPY (SELECT 1 AS id, 'j' AS json_only) TO '{s}/t.json' (FORMAT JSON, OVERWRITE TRUE)", .{d});
        n += 1;
        var exec_set = try engineRun(engine, sqls[0..n], false);
        defer exec_set.deinit();
        if (exec_set.failed) {
            sayF("FAIL: file round trip export - {s}\n", .{exec_set.message});
            return error.EngineJobFailed;
        }
        say("MYTABLE_EXPORT_OK\n");

        var views: [5][]const u8 = undefined;
        var vn: usize = 0;
        views[vn] = "CREATE SCHEMA IF NOT EXISTS \"files\"";
        vn += 1;
        views[vn] = mk.sql(std.heap.page_allocator, "CREATE OR REPLACE VIEW \"files\".\"ck_csv\" AS SELECT * FROM read_csv_auto('{s}/t.csv')", .{d});
        vn += 1;
        views[vn] = mk.sql(std.heap.page_allocator, "CREATE OR REPLACE VIEW \"files\".\"ck_xlsx\" AS SELECT * FROM read_xlsx('{s}/t.xlsx')", .{d});
        vn += 1;
        views[vn] = mk.sql(std.heap.page_allocator, "CREATE OR REPLACE VIEW \"files\".\"ck_parquet\" AS SELECT * FROM read_parquet('{s}/t.parquet')", .{d});
        vn += 1;
        views[vn] = mk.sql(std.heap.page_allocator, "CREATE OR REPLACE VIEW \"files\".\"ck_json\" AS SELECT * FROM read_json_auto('{s}/t.json')", .{d});
        vn += 1;
        var view_set = try engineRun(engine, views[0..vn], false);
        defer view_set.deinit();
        if (view_set.failed) {
            sayF("FAIL: file round trip views - {s}\n", .{view_set.message});
            return error.EngineJobFailed;
        }

        var join_set = try engineRun(engine, &.{
            "SELECT c.id, c.csv_only, x.xlsx_only, p.parquet_only, j.json_only " ++
                "FROM \"files\".\"ck_csv\" c " ++
                "JOIN \"files\".\"ck_xlsx\" x USING (id) " ++
                "JOIN \"files\".\"ck_parquet\" p USING (id) " ++
                "JOIN \"files\".\"ck_json\" j USING (id)",
        }, true);
        defer join_set.deinit();
        try engineExpectRows(&join_set, 1, "four-format join");
        // The joined row must carry one value from every format's own column.
        const row = join_set.rows[0];
        if (row[1] == null or !std.mem.eql(u8, row[1].?, "x") or
            row[2] == null or !std.mem.eql(u8, row[2].?, "s") or
            row[3] == null or !std.mem.eql(u8, row[3].?, "42") or
            row[4] == null or !std.mem.eql(u8, row[4].?, "j"))
        {
            say("FAIL: the four-format join produced unexpected cell values\n");
            return error.EngineRowMissing;
        }
        say("MYTABLE_JOIN_OK\n");
    }
}

fn onFinalFrame(buf: []const u8, w: i32, h: i32) void {
    if (!zui.skia.encodePng(buf, w, h, "screenshot_mytable.png")) {
        say("MYTABLE_SCREENSHOT_FAILED\n");
        return;
    }
    say("MYTABLE_SCREENSHOT_OK\n");
}
