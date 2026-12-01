//! The zsx example app: HTML-style markup (`.zsx`), a user component and
//! a native component, evaluated by QuickJS and rendered by zui.
//!
//!   zig build zsx          run the window. Escape quits.
//!
//! The flow is the zsx example's, plus one thing: `Host.Config.components`
//! registers a native Zig component that the markup can drop in as
//! `<stat-card>` - the bridge hands it the raw JSON node as its props.

const std = @import("std");
const zui = @import("zui");
const zsx = @import("zsx");
const ui = zui.widgets;

/// The transpiled component script (build.zig embeds `app.zsx` as this).
const app_js = @import("zsx_app_js").source;

/// The native `<stat-card>` the markup uses: a small card with a label and
/// a value. Its props are the committed JSON node - attributes as parsed
/// JSON values - so it reads what it needs and ignores the rest.
const StatCard = struct {
    fn attr(node: std.json.Value, name: []const u8) []const u8 {
        const obj = switch (node) {
            .object => |o| o,
            else => return "",
        };
        const v = obj.get(name) orelse return "";
        // The markup passes strings (String(count()) on the JS side); other
        // JSON types are simply not read.
        return switch (v) {
            .string => |s| s,
            else => "",
        };
    }

    fn render(ctx: *zui.Context, node: std.json.Value) zui.Element {
        const label = attr(node, "label");
        const value = attr(node, "value");
        return ui.html.div(ctx, .{
            .style = .{
                .flex_grow = 1,
                .background = 0xFF181825,
                .border_radius = 10,
                .padding = .all(14),
                .gap = 2,
            },
            .children = &.{
                ui.text(.{ .color = 0xFF9399B2, .font_size = 12 }, label),
                ui.text(.{
                    .color = 0xFF89B4FA,
                    .font_size = 22,
                    .font_weight = .semibold,
                    .no_wrap = true,
                }, value),
            },
        });
    }
};

const Root = struct {
    /// A struct, not a bare pointer: zui boxes the root props as a
    /// `*anyopaque`, and Zig does not implicitly cast double pointers.
    pub const Props = struct { host: *zsx.Host };

    pub fn render(ctx: *zui.Context, props: Props) zui.Element {
        return props.host.element(ctx);
    }
};

pub fn main(init: std.process.Init) !void {
    _ = init;
    // The page allocator is what zui's own examples use; the host owns the
    // engine thread and the snapshot buffers, all freed in deinit.
    const allocator = std.heap.page_allocator;

    var host = try zsx.Host.init(allocator, .{
        .components = &.{
            .{ .name = "stat-card", .render = StatCard.render },
        },
    });
    defer host.deinit();

    try host.load(app_js);

    const props: Root.Props = .{ .host = host };
    try zui.launch(Root, props);
}
