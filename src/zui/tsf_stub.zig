//! Linux stand-in for the Windows TSF bridge. text-input-v3 replaces TSF on
//! Wayland, so the TSF hooks the field registers are no-ops here.

const win32 = @import("win32.zig");

const LONG = i32;

pub const active = false;

pub const Host = struct {
    ctx: *anyopaque,
    docLen16: *const fn (*anyopaque) LONG,
    copyText16: *const fn (*anyopaque, LONG, LONG, [*]u16, usize) usize,
    replace16: *const fn (*anyopaque, LONG, LONG, []const u16) void,
    caret16: *const fn (*anyopaque) LONG,
    setCaret16: *const fn (*anyopaque, LONG) void,
};

pub fn setHost(_: ?Host) void {}
pub fn setAnchor(_: win32.RECT) void {}
pub fn activate(_: win32.HWND) void {}
pub fn deactivate() void {}
pub fn keyDown(_: usize, _: isize) bool {
    return false;
}
pub fn keyUp(_: usize, _: isize) bool {
    return false;
}
