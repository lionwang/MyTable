//! The basic components: `Button` and `Image`.
//!
//! Both are thin, JSON-props adapters over the zui widgets - the registry
//! (`ui.render`) maps the TSX node onto them, and native apps call the zui
//! widgets directly when they prefer. `Image` covers the "read a picture"
//! case: `src` is a file path that zui's image cache loads and decodes
//! (PNG / JPEG / WebP / ...), `data` carries encoded bytes directly.

const std = @import("std");
const builtin = @import("builtin");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;
const u = @import("ui.zig");

// ----------------------------------------------------------------------
// Button
// ----------------------------------------------------------------------

/// A push button: `{ type: "Button", label, variant?, disabled?, onPress }`.
/// `variant` is `default` / `primary` / `danger` / `ghost`; the press
/// arrives as the usual handler id.
pub fn renderButton(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    const label = u.str(obj, "label") orelse "按钮";
    const style = u.style(obj);

    var onclick: ?element_mod.MouseListener = null;
    if (obj.get("onPress")) |v| {
        if (handlerId(v)) |id| onclick = sink.handler(sink.ctx, id);
    }

    return ui.button(ctx, .{
        .style = style,
        .label = label,
        .variant = variantOf(u.str(obj, "variant")),
        .disabled = u.boolean(obj, "disabled"),
        .onclick = onclick,
        .key = u.str(obj, "key"),
    });
}

fn variantOf(name: ?[]const u8) ui.ButtonVariant {
    const v = name orelse return .default;
    if (std.mem.eql(u8, v, "primary")) return .primary;
    if (std.mem.eql(u8, v, "danger")) return .danger;
    if (std.mem.eql(u8, v, "ghost")) return .ghost;
    return .default;
}

// ----------------------------------------------------------------------
// Image
// ----------------------------------------------------------------------

/// An image: `{ type: "Image", src?, data?, fit?, width?, height?,
/// radius? }`. `src` is a file path - it is read once and cached by the
/// path, so a re-render does not re-read the file; `data` carries encoded
/// image bytes (PNG / JPEG / WebP / ...) directly. The default fit is
/// `contain`. A `src` that cannot be read renders as an empty frame.
pub fn renderImage(ctx: *zui.Context, obj: std.json.ObjectMap) element_mod.Element {
    _ = ctx;
    var style = u.style(obj);
    if (style.width == null) style.width = 96;
    if (style.height == null) style.height = 96;
    if (u.num(obj, "radius")) |r| style.border_radius = r;

    var data: []const u8 = &.{};
    if (obj.get("data")) |v| {
        if (v == .string) data = v.string;
    } else if (u.str(obj, "src")) |src| {
        data = readCached(src) orelse &.{};
    }

    return ui.image(.{
        .style = style,
        .data = data,
        .fit = fitOf(u.str(obj, "fit")),
        .key = u.str(obj, "key"),
    });
}

fn fitOf(name: ?[]const u8) element_mod.Fit {
    const f = name orelse return .contain;
    if (std.mem.eql(u8, f, "fill")) return .fill;
    if (std.mem.eql(u8, f, "cover")) return .cover;
    if (std.mem.eql(u8, f, "none")) return .none;
    return .contain;
}

// --- the file reader -----------------------------------------------------

/// The image cache: path -> encoded bytes. Renders run on the UI thread,
/// but the registry is callable from anywhere, so the map takes a spinlock
/// (0.17 moved `std.Thread.Mutex` behind the `Io` interface; a two-line
/// atomic lock is simpler than wiring an `Io` in here). Entries live for
/// the process: images are small relative to the frame budget, and a bound
/// would evict hot avatars for no real gain.
var file_cache: std.StringHashMapUnmanaged([]const u8) = .empty;
var file_cache_lock = std.atomic.Value(bool).init(false);

fn lockCache() void {
    while (file_cache_lock.swap(true, .acquire)) std.atomic.spinLoopHint();
}

fn unlockCache() void {
    file_cache_lock.store(false, .release);
}

// 0.17 moved std.fs file IO behind the `Io` interface, which components do
// not carry: images are read through Win32 directly (the same route as the
// data studio's CSV reader).
const w32_handle = ?*anyopaque;
const w32_invalid: w32_handle = @ptrFromInt(std.math.maxInt(usize));

extern "kernel32" fn CreateFileW(
    lpFileName: [*:0]const u16,
    dwDesiredAccess: u32,
    dwShareMode: u32,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: u32,
    dwFlagsAndAttributes: u32,
    hTemplateFile: w32_handle,
) callconv(.c) w32_handle;
extern "kernel32" fn ReadFile(
    hFile: w32_handle,
    lpBuffer: [*]u8,
    nNumberOfBytesToRead: u32,
    lpNumberOfBytesRead: *u32,
    lpOverlapped: ?*anyopaque,
) callconv(.c) i32;
extern "kernel32" fn GetFileSizeEx(hFile: w32_handle, lpFileSize: *i64) callconv(.c) i32;
extern "kernel32" fn CloseHandle(hObject: w32_handle) callconv(.c) i32;

const generic_read: u32 = 0x80000000;
const open_existing: u32 = 3;

fn readImageFile(alloc: std.mem.Allocator, path: []const u8) ?[]u8 {
    if (builtin.os.tag != .windows) return readImageFilePosix(alloc, path);
    const wpath = std.unicode.utf8ToUtf16LeAllocZ(alloc, path) catch return null;
    defer alloc.free(wpath);
    const handle = CreateFileW(wpath, generic_read, 1, null, open_existing, 0, w32_invalid);
    if (handle == w32_invalid or handle == null) return null;
    defer _ = CloseHandle(handle);
    var size: i64 = 0;
    if (GetFileSizeEx(handle, &size) == 0) return null;
    if (size <= 0 or size > (64 << 20)) return null;
    const buf = alloc.alloc(u8, @intCast(size)) catch return null;
    var got: u32 = 0;
    if (ReadFile(handle, buf.ptr, @intCast(size), &got, null) == 0) {
        alloc.free(buf);
        return null;
    }
    return buf[0..got];
}

fn readImageFilePosix(alloc: std.mem.Allocator, path: []const u8) ?[]u8 {
    const path_z = alloc.allocSentinel(u8, path.len, 0) catch return null;
    defer alloc.free(path_z);
    @memcpy(path_z[0..path.len], path);
    const fd = std.c.open(path_z.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return null;
    defer _ = std.c.close(fd);
    var out: std.ArrayList(u8) = .empty;
    var tmp: [8192]u8 = undefined;
    while (true) {
        const n = std.c.read(fd, &tmp, tmp.len);
        if (n < 0) {
            out.deinit(alloc);
            return null;
        }
        if (n == 0) break;
        if (out.items.len + @as(usize, @intCast(n)) > (64 << 20)) {
            out.deinit(alloc);
            return null;
        }
        out.appendSlice(alloc, tmp[0..@intCast(n)]) catch {
            out.deinit(alloc);
            return null;
        };
    }
    return out.toOwnedSlice(alloc) catch null;
}

/// Read an image file once per path; later calls return the cached bytes.
/// A read failure returns null and is NOT cached (the file may appear).
pub fn readCached(path: []const u8) ?[]const u8 {
    lockCache();
    defer unlockCache();
    if (file_cache.get(path)) |bytes| return bytes;
    const bytes = readImageFile(std.heap.page_allocator, path) orelse return null;
    const key = std.heap.page_allocator.dupe(u8, path) catch {
        std.heap.page_allocator.free(bytes);
        return null;
    };
    file_cache.put(std.heap.page_allocator, key, bytes) catch {
        std.heap.page_allocator.free(bytes);
        std.heap.page_allocator.free(key);
        return null;
    };
    return bytes;
}

/// Handler ids the TSX runtime emits are plain integers.
pub fn handlerId(v: std.json.Value) ?u32 {
    return switch (v) {
        .integer => |i| @intCast(i),
        .float => |f| @intFromFloat(f),
        else => null,
    };
}
