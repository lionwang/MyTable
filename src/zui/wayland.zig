//! The Linux/Wayland side of zui: thin bindings to the C helpers in
//! wl_extras.c plus the GLFW native accessors. Everything runs on the UI
//! thread, inside GLFW's normal wl_display dispatch.

const std = @import("std");
const builtin = @import("builtin");

const wl = builtin.os.tag == .linux;

// Opaque Wayland objects (only passed back to C).
const Opaque = ?*anyopaque;

extern fn glfwGetWaylandDisplay() callconv(.c) Opaque;
extern fn glfwWaylandGetSeat() callconv(.c) Opaque;
extern fn glfwWaylandGetSerial() callconv(.c) u32;

extern fn zui_wl_init(display: Opaque, seat: Opaque) c_int;
extern fn zui_wl_shutdown() void;
extern fn zui_wl_text_available() c_int;
extern fn zui_wl_set_text_focus(focused: c_int, multiline: c_int) void;
extern fn zui_wl_set_cursor_rect(x: c_int, y: c_int, w: c_int, h: c_int) void;
extern fn zui_wl_composing() c_int;
extern fn zui_wl_preedit(out: [*]u8, cap: usize, cursor_begin: *c_int, cursor_end: *c_int) usize;
extern fn zui_wl_take_commit(out: [*]u8, cap: usize) usize;
extern fn zui_wl_pending_commit() c_int;
extern fn zui_wl_clipboard_set(utf8: [*]const u8, len: usize, serial: u32) c_int;
extern fn zui_wl_clipboard_get(out: [*]u8, cap: usize, serial: u32) usize;

var initialized = false;
var text_available = false;
var preedit_buf: [4096]u8 = undefined;
var preedit_len: usize = 0;
var preedit_cursor_units: usize = 0;
var commit_buf: [4096]u8 = undefined;
var commit_len: usize = 0;

/// Attach to GLFW's existing Wayland display and seat. Called once after
/// the window exists (GLFW has created its seat by then).
pub fn init() void {
    if (!wl or initialized) return;
    initialized = true;
    const display = glfwGetWaylandDisplay() orelse return;
    const seat = glfwWaylandGetSeat() orelse return;
    text_available = zui_wl_init(display, seat) != 0;
}

pub fn deinit() void {
    if (!wl or !initialized) return;
    zui_wl_shutdown();
    initialized = false;
    text_available = false;
}

pub fn textInputAvailable() bool {
    return wl and text_available;
}

/// Tell the compositor whether a text field owns the focus. `multiline`
/// only influences the content hint (OSK / input method behaviour).
pub fn setTextFocus(focused: bool, multiline: bool) void {
    if (!wl) return;
    zui_wl_set_text_focus(if (focused) 1 else 0, if (multiline) 1 else 0);
}

pub fn setCursorRect(x: f32, y: f32, w: f32, h: f32) void {
    if (!wl) return;
    zui_wl_set_cursor_rect(
        @intFromFloat(x),
        @intFromFloat(y),
        @intFromFloat(@max(w, 1)),
        @intFromFloat(@max(h, 1)),
    );
}

pub fn isComposing() bool {
    if (!wl) return false;
    return zui_wl_composing() != 0;
}

/// The current preedit string, copied into the module buffer. The editors
/// read this while rendering; it is valid until the next call.
pub fn preedit() ?[]const u8 {
    if (!wl) return null;
    var begin: c_int = -1;
    var end: c_int = -1;
    const n = zui_wl_preedit(&preedit_buf, preedit_buf.len, &begin, &end);
    preedit_len = n;
    preedit_cursor_units = if (begin >= 0)
        utf16Units(preedit_buf[0..@intCast(@min(@as(usize, @intCast(begin)), n))])
    else
        utf16Units(preedit_buf[0..n]);
    if (n == 0) return null;
    return preedit_buf[0..n];
}

pub fn preeditCursor() usize {
    return preedit_cursor_units;
}

/// Pop one committed string from the text-input queue (empty when none).
pub fn pendingCommits() usize {
    if (!wl) return 0;
    return @intCast(@max(zui_wl_pending_commit(), 0));
}

pub fn takeCommit() []const u8 {
    if (!wl) return &.{};
    const n = zui_wl_take_commit(&commit_buf, commit_buf.len);
    commit_len = n;
    return commit_buf[0..n];
}

pub fn clipboardSet(text: []const u8) bool {
    if (!wl) return false;
    return zui_wl_clipboard_set(text.ptr, text.len, glfwWaylandGetSerial()) != 0;
}

pub fn clipboardGet(buf: []u8) []const u8 {
    if (!wl or buf.len == 0) return &.{};
    const n = zui_wl_clipboard_get(buf.ptr, buf.len, glfwWaylandGetSerial());
    return buf[0..@intCast(n)];
}

pub fn clipboardLocked() bool {
    return false;
}

fn utf16Units(utf8: []const u8) usize {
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
