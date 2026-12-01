//! zui_gallery — the TSX component gallery for the `src/ui` design system
//! (shadcn/ui flavoured). No engine; the app is a pure zsx tree.
//!
//!   zig build gallery        run the window

const std = @import("std");
const zui = @import("zui");
const zsx = @import("zsx");

/// The TSX app, transpiled at build time and embedded as a string.
const app_js = @import("zsx_gallery_app_js").source;

const Root = struct {
    pub const Props = struct {
        host: *zsx.Host,
    };

    pub fn render(ctx: *zui.Context, props: Props) zui.Element {
        return props.host.element(ctx);
    }
};

pub fn main() !void {
    const allocator = std.heap.page_allocator;

    var host = try zsx.Host.init(allocator, .{});
    defer host.deinit();

    try host.load(app_js);

    const props: Root.Props = .{ .host = host };
    try zui.launchConfigured(Root, props, .{
        .title = "zui · shadcn/ui gallery",
        .width = 1120,
        .height = 820,
        .background = 0xFFFAFAFA,
        .center = true,
    });
}
