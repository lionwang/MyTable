//! zui_gallery_check — headless smoke test for the component gallery:
//! the shell renders, the theme toggle switches light/dark, and the final
//! frame is written to screenshot_gallery.png.
//!
//!   zig build gallery-check

const std = @import("std");
const builtin = @import("builtin");
const zui = @import("zui");
const zsx = @import("zsx");

const node_mod = zui.node;

const app_js = @import("zsx_gallery_app_js").source;

const Root = struct {
    pub const Props = struct {
        host: *zsx.Host,
    };

    pub fn render(ctx: *zui.Context, props: Props) zui.Element {
        return props.host.element(ctx);
    }
};

extern "kernel32" fn Sleep(milliseconds: u32) callconv(.c) void;

const w32 = std.os.windows;

extern "kernel32" fn WriteFile(
    hFile: w32.HANDLE,
    lpBuffer: [*]const u8,
    nNumberOfBytesToWrite: u32,
    lpNumberOfBytesWritten: *u32,
    lpOverlapped: ?*anyopaque,
) callconv(.c) w32.BOOL;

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
    const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
    say(s);
}

fn collect(node: *node_mod.Node, out: *std.ArrayList(*node_mod.Node)) !void {
    try out.append(std.heap.page_allocator, node);
    if (node.child) |c| try collect(c, out);
    for (node.children.items) |c| try collect(c, out);
}

fn hasText(application: *zui.App, needle: []const u8) bool {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    collect(application.root_node, &nodes) catch return false;
    for (nodes.items) |n| {
        const t = n.text orelse continue;
        if (std.mem.eql(u8, t, needle)) return true;
    }
    return false;
}

fn pump(application: *zui.App, frames: usize) !void {
    var i: usize = 0;
    while (i < frames) : (i += 1) try application.frame();
}

fn waitText(application: *zui.App, needle: []const u8, max_ms: u32) !void {
    var waited: u32 = 0;
    while (waited < max_ms) : (waited += 30) {
        try application.frame();
        if (hasText(application, needle)) return;
        sleepMs(30);
    }
    return error.TextMissing;
}

fn clickText(application: *zui.App, needle: []const u8) !void {
    var nodes: std.ArrayList(*node_mod.Node) = .empty;
    defer nodes.deinit(std.heap.page_allocator);
    try collect(application.root_node, &nodes);
    var target: ?*node_mod.Node = null;
    for (nodes.items) |n| {
        const t = n.text orelse continue;
        if (std.mem.eql(u8, t, needle)) {
            target = n;
            break;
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

fn onFinalFrame(buf: []const u8, w: i32, h: i32) void {
    if (!zui.skia.encodePng(buf, w, h, "screenshot_gallery.png")) {
        say("GALLERY_SCREENSHOT_FAILED\n");
        return;
    }
    say("GALLERY_SCREENSHOT_OK\n");
}

pub fn main() !void {
    const allocator = std.heap.page_allocator;

    var host = try zsx.Host.init(allocator, .{});
    defer host.deinit();
    try host.load(app_js);

    var application = try zui.App.init(allocator, Root, .{ .host = host }, .{
        .title = "zui gallery check",
        .width = 1120,
        .height = 820,
        .exit_on_escape = false,
    });
    defer application.deinit();

    // Let the engine thread mount the tree and the first commit land.
    try pump(&application, 20);
    sleepMs(200);
    try pump(&application, 10);

    if (!hasText(&application, "shadcn/ui, rendered by zui")) {
        say("FAIL: the gallery title is missing\n");
        return error.GalleryMissing;
    }
    if (!hasText(&application, "Button") or !hasText(&application, "表单") or !hasText(&application, "浮层与菜单")) {
        say("FAIL: a gallery section is missing\n");
        return error.SectionMissing;
    }
    try waitText(&application, "Light", 2000);

    // Theme toggle: the header button switches to dark, then back.
    try clickText(&application, "切换主题");
    try waitText(&application, "Dark", 2000);
    try clickText(&application, "切换主题");
    try waitText(&application, "Light", 2000);
    say("GALLERY_THEME_OK\n");

    application.config.exit_after_frames = 1;
    application.config.on_final_frame = onFinalFrame;
    try application.frame();

    say("GALLERY_OK\n");
}
