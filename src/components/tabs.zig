//! The zsx adapter behind a TSX `<Tabs>` node: DuckQuery's query tabs.
//!
//! Controlled: `selected` is the active index (a number prop from the TSX
//! store) and `onSelect(label)` reports clicks. One pane per label is
//! rendered beneath the bar; only the selected pane is built.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;
const u = @import("ui.zig");

const TabCtx = struct {
    sink: u.Sink,
    select_id: u32,
    label: []const u8,
};

fn tabClick(p: *anyopaque) void {
    const tc: *TabCtx = @ptrCast(@alignCast(p));
    if (tc.select_id != 0) tc.sink.postText(tc.sink.ctx, tc.select_id, tc.label);
}

pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    const labels_val = obj.get("labels") orelse return .{ .none = {} };
    const labels = switch (labels_val) {
        .array => |a| a.items,
        else => return .{ .none = {} },
    };
    const alloc = sink.alloc(sink.ctx);
    const select_id: u32 = if (u.num(obj, "onSelect")) |n| @intFromFloat(n) else 0;
    const selected: usize = if (u.num(obj, "selected")) |n|
        @min(@as(usize, @intFromFloat(@max(n, 0))), @max(labels.len, 1) - 1)
    else
        0;

    const theme = struct {
        const bar_h: f32 = 34;
        const active: u32 = 0xFF2563EB;
        const text: u32 = 0xFF334155;
        const muted: u32 = 0xFF94A3B8;
        const hover: u32 = 0xFFF1F5F9;
    };

    // The tab bar: one label per entry, underline on the active one.
    const bar = ctx.arena.alloc(element_mod.Element, labels.len) catch return .{ .none = {} };
    const boxes = alloc.alloc(TabCtx, labels.len) catch return .{ .none = {} };
    const handlers = ctx.arena.alloc(?element_mod.MouseListener, labels.len) catch return .{ .none = {} };
    for (labels, 0..) |lv, i| {
        const label = switch (lv) {
            .string => |s| s,
            else => continue,
        };
        const active_tab = i == selected;
        boxes[i] = .{
            .sink = sink,
            .select_id = select_id,
            .label = alloc.dupe(u8, label) catch label,
        };
        handlers[i] = element_mod.MouseListener{ .func = struct {
            fn f(p: *anyopaque, ev: *zui.events.MouseEvent) void {
                _ = ev;
                tabClick(p);
            }
        }.f, .data = &boxes[i] };
        bar[i] = ui.rect(ctx, .{
            .style = .{
                .height = theme.bar_h,
                .align_items = .center,
                .padding = .{ .left = 14, .right = 14 },
                .background = if (active_tab) 0 else theme.hover,
                .flex_shrink = 0,
            },
            .children = &.{
                ui.rect(ctx, .{ .style = .{
                    .height = theme.bar_h,
                    .align_items = .center,
                    .flex_shrink = 0,
                }, .children = &.{ui.text(.{
                    .color = if (active_tab) theme.active else theme.text,
                    .font_size = 12.5,
                    .font_weight = if (active_tab) .semibold else null,
                }, label)} }),
                // The active tab's underline.
                ui.rect(ctx, .{ .style = .{
                    .position = .absolute,
                    .left = 8,
                    .right = 8,
                    .bottom = 0,
                    .height = 2,
                    .background = if (active_tab) theme.active else 0,
                } }),
            },
            .onclick = handlers[i],
        });
    }

    // The selected pane: the children array indexes 1:1 with the labels.
    var pane: []const element_mod.Element = &.{};
    if (obj.get("children")) |kids| {
        const built = sink.children(sink.ctx, ctx, kids);
        if (selected < built.len) {
            const one = ctx.arena.alloc(element_mod.Element, 1) catch return .{ .none = {} };
            one[0] = built[selected];
            pane = one;
        }
    }

    var root_style = u.style(obj);
    root_style.direction = .column;
    root_style.overflow = .hidden;

    return ui.rect(ctx, .{
        .style = root_style,
        .children = &.{
            ui.rect(ctx, .{
                .style = .{
                    .direction = .row,
                    .height = theme.bar_h,
                    .align_items = .center,
                    .border = .{ .bottom = 1 },
                    .border_color = 0xFFE2E8F0,
                    .background = 0xFFFBFCFE,
                },
                .children = bar,
            }),
            ui.rect(ctx, .{
                .style = .{ .flex_grow = 1, .overflow = .hidden },
                .children = pane,
            }),
        },
    });
}
