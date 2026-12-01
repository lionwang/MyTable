//! The chart panel: TSX-friendly wrappers over zui's chart widgets.
//!
//! `{ type: "Chart", chart: "line"|"bar"|"pie", series, labels?, ... }`
//! with `series` as `[{ name, values: [n...], color?, area?, smooth? }]`
//! (`area` / `smooth` are line-only; a pie takes a single series whose
//! values are the slice sizes and uses `labels` as the slice names).
//! Colors are `#RRGGBB` strings or ARGB integers; an omitted color picks
//! the chart palette in order.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;
const u = @import("ui.zig");

pub fn render(ctx: *zui.Context, obj: std.json.ObjectMap) element_mod.Element {
    const kind = u.str(obj, "chart") orelse "line";
    var style = u.style(obj);
    if (style.flex_grow == 0 and style.height == null) style.height = 220;

    const series_json = obj.get("series");
    if (std.mem.eql(u8, kind, "pie")) {
        return ui.pieChart(ctx, .{
            .style = style,
            .slices = pieSlices(ctx, series_json, obj),
            .key = u.str(obj, "key"),
        });
    }

    const labels = strList(ctx, obj.get("labels"));
    if (std.mem.eql(u8, kind, "bar")) {
        return ui.barChart(ctx, .{
            .style = style,
            .series = barSeries(ctx, series_json),
            .x_labels = labels,
            .show_legend = !u.boolean(obj, "hideLegend"),
            .key = u.str(obj, "key"),
        });
    }

    return ui.lineChart(ctx, .{
        .style = style,
        .series = lineSeries(ctx, series_json),
        .x_labels = labels,
        .show_legend = !u.boolean(obj, "hideLegend"),
        .key = u.str(obj, "key"),
    });
}

// --- series parsing -------------------------------------------------------

fn lineSeries(ctx: *zui.Context, v: ?std.json.Value) []const ui.LineSeries {
    const arr = switch (v orelse return &.{}) {
        .array => |a| a,
        else => return &.{},
    };
    const out = ctx.arena.alloc(ui.LineSeries, arr.items.len) catch return &.{};
    var n: usize = 0;
    for (arr.items) |item| {
        if (item != .object) continue;
        const s = item.object;
        out[n] = .{
            .name = u.str(s, "name") orelse "",
            .values = f32List(ctx, s.get("values")),
            .color = u.color(s, "color", 0),
            .area = u.boolean(s, "area"),
            .smooth = u.boolean(s, "smooth"),
        };
        n += 1;
    }
    return out[0..n];
}

fn barSeries(ctx: *zui.Context, v: ?std.json.Value) []const ui.BarSeries {
    const arr = switch (v orelse return &.{}) {
        .array => |a| a,
        else => return &.{},
    };
    const out = ctx.arena.alloc(ui.BarSeries, arr.items.len) catch return &.{};
    var n: usize = 0;
    for (arr.items) |item| {
        if (item != .object) continue;
        const s = item.object;
        out[n] = .{
            .name = u.str(s, "name") orelse "",
            .values = f32List(ctx, s.get("values")),
            .color = u.color(s, "color", 0),
        };
        n += 1;
    }
    return out[0..n];
}

fn pieSlices(ctx: *zui.Context, v: ?std.json.Value, obj: std.json.ObjectMap) []const ui.PieSlice {
    const labels = strList(ctx, obj.get("labels"));
    const arr = switch (v orelse return &.{}) {
        .array => |a| a.items,
        else => return &.{},
    };
    // A pie takes one series; its values are the slice sizes and the
    // labels are the slice names.
    const values = if (arr.len > 0 and arr[0] == .object)
        f32List(ctx, arr[0].object.get("values"))
    else
        f32List(ctx, obj.get("values"));
    const out = ctx.arena.alloc(ui.PieSlice, values.len) catch return &.{};
    for (values, 0..) |v2, i| {
        out[i] = .{
            .name = if (i < labels.len) labels[i] else "",
            .value = v2,
        };
    }
    return out;
}

// --- value lists ----------------------------------------------------------

fn f32List(ctx: *zui.Context, v: ?std.json.Value) []const f32 {
    const arr = switch (v orelse return &.{}) {
        .array => |a| a,
        else => return &.{},
    };
    const out = ctx.arena.alloc(f32, arr.items.len) catch return &.{};
    var n: usize = 0;
    for (arr.items) |item| {
        const f: f32 = switch (item) {
            .integer => |i| @floatFromInt(i),
            .float => |f| @floatCast(f),
            else => continue,
        };
        out[n] = f;
        n += 1;
    }
    return out[0..n];
}

fn strList(ctx: *zui.Context, v: ?std.json.Value) []const []const u8 {
    const arr = switch (v orelse return &.{}) {
        .array => |a| a,
        else => return &.{},
    };
    const out = ctx.arena.alloc([]const u8, arr.items.len) catch return &.{};
    var n: usize = 0;
    for (arr.items) |item| {
        if (item == .string) {
            out[n] = item.string;
            n += 1;
        }
    }
    return out[0..n];
}
