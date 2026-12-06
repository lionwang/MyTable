//! Logging that bypasses Zig's debug `Io`.
//!
//! `std.debug.print` and `std.log` route through `std.Options.debug_io`, and
//! in this toolchain (Zig 0.17) that path intermittently deadlocks when the
//! process's stderr is a pipe - which is exactly how `zig build` runs its
//! checks. Writing straight to the stderr file descriptor avoids the whole
//! machinery, so every zsx log call (UI thread and engine thread alike) goes
//! through here.

const std = @import("std");
const builtin = @import("builtin");

const windows = builtin.os.tag == .windows;
const w32 = std.os.windows;

extern "kernel32" fn WriteFile(
    hFile: w32.HANDLE,
    lpBuffer: [*]const u8,
    nNumberOfBytesToWrite: u32,
    lpNumberOfBytesWritten: *u32,
    lpOverlapped: ?*anyopaque,
) callconv(.c) w32.BOOL;

fn write(msg: []const u8) void {
    if (windows) {
        var written: u32 = 0;
        _ = WriteFile(w32.peb().ProcessParameters.hStdError, msg.ptr, @intCast(msg.len), &written, null);
    } else {
        var off: usize = 0;
        while (off < msg.len) {
            const n = std.c.write(2, msg.ptr + off, msg.len - off);
            if (n <= 0) return;
            off += @intCast(n);
        }
    }
}

fn emit(comptime tag: []const u8, comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "[" ++ tag ++ "] " ++ fmt ++ "\n", args) catch blk: {
        // A message this long is truncated to the tag and a note rather
        // than dropped: the log is the only diagnostic the engine thread
        // has, so losing it silently is worse than losing the tail.
        break :blk "[" ++ tag ++ "] <message too long>\n";
    };
    write(msg);
}

pub fn err(comptime fmt: []const u8, args: anytype) void {
    emit("zsx", fmt, args);
}

pub fn info(comptime fmt: []const u8, args: anytype) void {
    emit("zsx", fmt, args);
}

pub fn debug(comptime fmt: []const u8, args: anytype) void {
    emit("zsx:debug", fmt, args);
}
