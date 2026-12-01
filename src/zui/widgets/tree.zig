//! A tree list: the data-source panel's connection / table hierarchy.
//!
//! Controlled and stateless, like the TSX components it serves: the caller
//! decides which items are visible (a flattened walk of the expanded
//! branches) and which is selected; the tree renders rows with indentation,
//! an expander glyph and the selection highlight, and reports clicks
//! through one handler per row (`on_item`) plus one per expander
//! (`ontoggle`). Both handler arrays are indexed by item, so the caller
//! knows which node was touched without the widget holding state.

const std = @import("std");
const context = @import("../context.zig");
const element = @import("../element.zig");
const ui = @import("widgets.zig");

/// One visible row of the tree.
pub const Item = struct {
    /// The row text (a table name, a connection name, ...).
    label: []const u8,
    /// Indentation level; each level is one `indent` step.
    depth: u8 = 0,
    /// Shows the expander glyph (a folder / connection with children).
    has_children: bool = false,
    /// Expander direction: filled when the branch is open.
    expanded: bool = false,
    /// A short glyph before the label (a table / database mark).
    icon: ?[]const u8 = null,
    /// Per-row icon color (null = the tree's `icon_color`). A connection
    /// group paints its dot in the connection's color, the next one in
    /// another - the per-row value is what color-codes the sidebar.
    icon_color: ?u32 = null,
    /// The row's selected highlight.
    selected: bool = false,
    /// Dim secondary text after the label (a row count, a kind).
    note: ?[]const u8 = null,
    /// A small status dot at the row's trailing edge (the green "open"
    /// mark on a connected source).
    dot_color: ?u32 = null,
    /// Hover hooks on the leading icon (the connection-info card).
    icon_move: ?element.MouseListener = null,
    icon_leave: ?element.Handler = null,
    /// Hover hooks on the whole row: `row_move` carries the pointer, so a
    /// consumer can open a card anywhere over the row (not just its icon).
    /// `hover_card` opts one row in - only rows that carry an info card pay
    /// for the per-move native -> TSX message.
    row_move: ?element.MouseListener = null,
    row_leave: ?element.Handler = null,
    hover_card: bool = false,
};

pub const Args = struct {
    items: []const Item,
    /// One click handler per item (the row body). Null items skip.
    on_item: []const ?element.MouseListener = &.{},
    /// One handler per item's expander glyph. Null items render the glyph
    /// inert (or hidden when `has_children` is false).
    ontoggle: []const ?element.MouseListener = &.{},
    /// One right-press handler per item (the row body), for context menus.
    on_context: []const ?element.MouseListener = &.{},
    /// One double-click handler per item (the row body). The tree row still
    /// receives the ordinary click first; consumers that open on double
    /// click should make their single-click handler a selection.
    on_double: []const ?element.MouseListener = &.{},
    style: element.Style = .{},
    row_height: f32 = 26,
    indent: f32 = 16,
    text_color: u32 = 0xFF1E2430,
    muted_color: u32 = 0xFF6A727F,
    hover_bg: u32 = 0xFFF1F5F9,
    selected_bg: u32 = 0xFFE0EAFF,
    selected_text: u32 = 0xFF1D4ED8,
    /// Icon color when set (defaults to the muted color).
    icon_color: u32 = 0xFF3B82F6,
    border_color: u32 = 0xFFE3E7ED,
    font_size: f32 = 12.5,
    key: ?[]const u8 = null,
};

/// The expander glyphs, drawn as filled triangles (vector shapes render
/// in every typeface; the old text glyphs "▸ / ▾" depended on the default
/// font carrying geometric-shape codepoints and came out blank).
const expander_closed_ops: []const element.PathOp = &.{
    .{ .move_to = .{ .x = 9, .y = 6 } },
    .{ .line_to = .{ .x = 17, .y = 12 } },
    .{ .line_to = .{ .x = 9, .y = 18 } },
    .{ .close = {} },
};
const expander_open_ops: []const element.PathOp = &.{
    .{ .move_to = .{ .x = 6, .y = 9 } },
    .{ .line_to = .{ .x = 18, .y = 9 } },
    .{ .line_to = .{ .x = 12, .y = 17 } },
    .{ .close = {} },
};

// The item icons, also vector-drawn (24-unit view box, matching the shape
// convention). The TreeItem `icon` string keys into these; an unknown key
// falls back to the old text glyph so custom callers keep working.
const icon_database_ops: []const element.PathOp = &.{
    .{ .rrect = .{ .box = .{ .left = 5, .top = 6, .right = 19, .bottom = 18 }, .radius = 3 } },
    .{ .move_to = .{ .x = 5, .y = 10.5 } },
    .{ .line_to = .{ .x = 19, .y = 10.5 } },
};
const icon_user_ops: []const element.PathOp = &.{
    .{ .rrect = .{ .box = .{ .left = 7, .top = 2.5, .right = 17, .bottom = 12.5 }, .radius = 5 } },
    .{ .move_to = .{ .x = 3.5, .y = 21.5 } },
    .{ .line_to = .{ .x = 3.5, .y = 18.5 } },
    .{ .quad_to = .{ .c = .{ .x = 3.5, .y = 15.5 }, .p = .{ .x = 6.5, .y = 15.5 } } },
    .{ .line_to = .{ .x = 17.5, .y = 15.5 } },
    .{ .quad_to = .{ .c = .{ .x = 20.5, .y = 15.5 }, .p = .{ .x = 20.5, .y = 18.5 } } },
    .{ .line_to = .{ .x = 20.5, .y = 21.5 } },
};
const icon_settings_ops: []const element.PathOp = &.{
    .{ .rrect = .{ .box = .{ .left = 3, .top = 3, .right = 21, .bottom = 21 }, .radius = 9 } },
    .{ .rrect = .{ .box = .{ .left = 8, .top = 8, .right = 16, .bottom = 16 }, .radius = 4 } },
    .{ .move_to = .{ .x = 12, .y = 3 } },
    .{ .line_to = .{ .x = 12, .y = 6 } },
    .{ .move_to = .{ .x = 12, .y = 18 } },
    .{ .line_to = .{ .x = 12, .y = 21 } },
    .{ .move_to = .{ .x = 3, .y = 12 } },
    .{ .line_to = .{ .x = 6, .y = 12 } },
    .{ .move_to = .{ .x = 18, .y = 12 } },
    .{ .line_to = .{ .x = 21, .y = 12 } },
};
const icon_info_ops: []const element.PathOp = &.{
    .{ .rrect = .{ .box = .{ .left = 3, .top = 3, .right = 21, .bottom = 21 }, .radius = 9 } },
    .{ .move_to = .{ .x = 12, .y = 11 } },
    .{ .line_to = .{ .x = 12, .y = 16 } },
    .{ .move_to = .{ .x = 12, .y = 7.5 } },
    .{ .line_to = .{ .x = 12, .y = 8 } },
};
const icon_file_ops: []const element.PathOp = &.{
    .{ .rrect = .{ .box = .{ .left = 7, .top = 4, .right = 17, .bottom = 20 }, .radius = 2 } },
    .{ .move_to = .{ .x = 9.5, .y = 8 } },
    .{ .line_to = .{ .x = 14.5, .y = 8 } },
    .{ .move_to = .{ .x = 9.5, .y = 12 } },
    .{ .line_to = .{ .x = 14.5, .y = 12 } },
    .{ .move_to = .{ .x = 9.5, .y = 16 } },
    .{ .line_to = .{ .x = 14.5, .y = 16 } },
};
const icon_connection_ops: []const element.PathOp = blk: {
    // A filled disc: four quadratic segments approximate the circle.
    const cx: f32 = 12;
    const cy: f32 = 12;
    const r: f32 = 7.5;
    const k: f32 = 0.5523 * r;
    break :blk &.{
        .{ .move_to = .{ .x = cx + r, .y = cy } },
        .{ .quad_to = .{ .c = .{ .x = cx + r, .y = cy + k }, .p = .{ .x = cx + k, .y = cy + r } } },
        .{ .quad_to = .{ .c = .{ .x = cx - k, .y = cy + r }, .p = .{ .x = cx - r, .y = cy + k } } },
        .{ .quad_to = .{ .c = .{ .x = cx - r, .y = cy - k }, .p = .{ .x = cx - k, .y = cy - r } } },
        .{ .quad_to = .{ .c = .{ .x = cx + k, .y = cy - r }, .p = .{ .x = cx + r, .y = cy - k } } },
        .{ .close = {} },
    };
};
const icon_table_ops: []const element.PathOp = &.{
    .{ .rrect = .{ .box = .{ .left = 6, .top = 7, .right = 18, .bottom = 17 }, .radius = 2 } },
};
const icon_folder_ops: []const element.PathOp = &.{
    .{ .move_to = .{ .x = 3, .y = 7 } },
    .{ .line_to = .{ .x = 9, .y = 7 } },
    .{ .line_to = .{ .x = 11, .y = 9.5 } },
    .{ .line_to = .{ .x = 21, .y = 9.5 } },
    .{ .line_to = .{ .x = 21, .y = 18 } },
    .{ .line_to = .{ .x = 3, .y = 18 } },
    .{ .close = {} },
};
const icon_bookmark_ops: []const element.PathOp = &.{
    .{ .move_to = .{ .x = 6, .y = 3 } },
    .{ .line_to = .{ .x = 18, .y = 3 } },
    .{ .line_to = .{ .x = 18, .y = 21 } },
    .{ .line_to = .{ .x = 12, .y = 17 } },
    .{ .line_to = .{ .x = 6, .y = 21 } },
    .{ .close = {} },
};
const icon_list_tree_ops: []const element.PathOp = &.{
    .{ .move_to = .{ .x = 9, .y = 6 } },
    .{ .line_to = .{ .x = 21, .y = 6 } },
    .{ .move_to = .{ .x = 9, .y = 12 } },
    .{ .line_to = .{ .x = 21, .y = 12 } },
    .{ .move_to = .{ .x = 9, .y = 18 } },
    .{ .line_to = .{ .x = 21, .y = 18 } },
    .{ .rrect = .{ .box = .{ .left = 3, .top = 5, .right = 5.5, .bottom = 7.5 }, .radius = 1 } },
    .{ .rrect = .{ .box = .{ .left = 3, .top = 11, .right = 5.5, .bottom = 13.5 }, .radius = 1 } },
    .{ .rrect = .{ .box = .{ .left = 3, .top = 17, .right = 5.5, .bottom = 19.5 }, .radius = 1 } },
};
const icon_key_ops: []const element.PathOp = &.{
    .{ .rrect = .{ .box = .{ .left = 3, .top = 3, .right = 13, .bottom = 13 }, .radius = 5 } },
    .{ .move_to = .{ .x = 11, .y = 11 } },
    .{ .line_to = .{ .x = 21, .y = 21 } },
    .{ .move_to = .{ .x = 18, .y = 18 } },
    .{ .line_to = .{ .x = 21, .y = 15 } },
};
const icon_zap_ops: []const element.PathOp = &.{
    .{ .move_to = .{ .x = 13, .y = 2 } },
    .{ .line_to = .{ .x = 4, .y = 14 } },
    .{ .line_to = .{ .x = 11, .y = 14 } },
    .{ .line_to = .{ .x = 10, .y = 22 } },
    .{ .line_to = .{ .x = 20, .y = 9 } },
    .{ .line_to = .{ .x = 13, .y = 9 } },
    .{ .close = {} },
};
const icon_clock_ops: []const element.PathOp = &.{
    .{ .rrect = .{ .box = .{ .left = 3, .top = 3, .right = 21, .bottom = 21 }, .radius = 9 } },
    .{ .move_to = .{ .x = 12, .y = 7 } },
    .{ .line_to = .{ .x = 12, .y = 12 } },
    .{ .line_to = .{ .x = 16, .y = 14 } },
};
/// The in-place loading spinner: eight ticks around a hub. Static (the tree
/// is retained); the adjacent "正在连接…" label carries the state.
const icon_loader_ops: []const element.PathOp = &.{
    .{ .move_to = .{ .x = 12, .y = 6 } },
    .{ .line_to = .{ .x = 12, .y = 2 } },
    .{ .move_to = .{ .x = 16.2, .y = 7.8 } },
    .{ .line_to = .{ .x = 19.1, .y = 4.9 } },
    .{ .move_to = .{ .x = 18, .y = 12 } },
    .{ .line_to = .{ .x = 22, .y = 12 } },
    .{ .move_to = .{ .x = 16.2, .y = 16.2 } },
    .{ .line_to = .{ .x = 19.1, .y = 19.1 } },
    .{ .move_to = .{ .x = 12, .y = 18 } },
    .{ .line_to = .{ .x = 12, .y = 22 } },
    .{ .move_to = .{ .x = 7.8, .y = 16.2 } },
    .{ .line_to = .{ .x = 4.9, .y = 19.1 } },
    .{ .move_to = .{ .x = 6, .y = 12 } },
    .{ .line_to = .{ .x = 2, .y = 12 } },
    .{ .move_to = .{ .x = 7.8, .y = 7.8 } },
    .{ .line_to = .{ .x = 4.9, .y = 4.9 } },
};
/// MySQL / Doris: the leaping-dolphin mark (filled silhouette).
const icon_dolphin_ops: []const element.PathOp = &.{
    .{ .move_to = .{ .x = 4, .y = 18 } },
    .{ .cubic_to = .{ .c1 = .{ .x = 6, .y = 11 }, .c2 = .{ .x = 11, .y = 7 }, .p = .{ .x = 18, .y = 6 } } },
    .{ .cubic_to = .{ .c1 = .{ .x = 20, .y = 6 }, .c2 = .{ .x = 22, .y = 8 }, .p = .{ .x = 21, .y = 9 } } },
    .{ .cubic_to = .{ .c1 = .{ .x = 18, .y = 9 }, .c2 = .{ .x = 16, .y = 11 }, .p = .{ .x = 14, .y = 13 } } },
    .{ .cubic_to = .{ .c1 = .{ .x = 11, .y = 16 }, .c2 = .{ .x = 8, .y = 18 }, .p = .{ .x = 4, .y = 18 } } },
    .{ .close = {} },
    // Dorsal fin.
    .{ .move_to = .{ .x = 12, .y = 9 } },
    .{ .cubic_to = .{ .c1 = .{ .x = 12, .y = 6 }, .c2 = .{ .x = 11, .y = 4 }, .p = .{ .x = 9, .y = 2 } } },
    .{ .cubic_to = .{ .c1 = .{ .x = 10, .y = 6 }, .c2 = .{ .x = 10, .y = 7 }, .p = .{ .x = 10, .y = 9 } } },
    .{ .close = {} },
    // Tail fluke.
    .{ .move_to = .{ .x = 4, .y = 18 } },
    .{ .line_to = .{ .x = 1, .y = 16 } },
    .{ .line_to = .{ .x = 4, .y = 15 } },
    .{ .line_to = .{ .x = 2, .y = 12 } },
    .{ .line_to = .{ .x = 7, .y = 16 } },
    .{ .close = {} },
};
const icon_column_ops: []const element.PathOp = blk: {
    const cx: f32 = 12;
    const cy: f32 = 12;
    const r: f32 = 5.5;
    const k: f32 = 0.5523 * r;
    break :blk &.{
        .{ .move_to = .{ .x = cx + r, .y = cy } },
        .{ .quad_to = .{ .c = .{ .x = cx + r, .y = cy + k }, .p = .{ .x = cx + k, .y = cy + r } } },
        .{ .quad_to = .{ .c = .{ .x = cx - k, .y = cy + r }, .p = .{ .x = cx - r, .y = cy + k } } },
        .{ .quad_to = .{ .c = .{ .x = cx - r, .y = cy - k }, .p = .{ .x = cx - k, .y = cy - r } } },
        .{ .quad_to = .{ .c = .{ .x = cx + k, .y = cy - r }, .p = .{ .x = cx + r, .y = cy - k } } },
        .{ .close = {} },
    };
};

/// The vector icon for a TreeItem `icon` string, or null when the icon is
/// one of the glyphs the shape set does not cover (the text fallback).
fn shapeForIcon(icon: []const u8) ?struct { ops: []const element.PathOp, fill: bool, stroke_width: f32 } {
    // Named keys (new callers) and the original glyphs (old callers) both
    // resolve; an unknown key still falls back to the caller's text glyph.
    if (std.mem.eql(u8, icon, "database") or std.mem.eql(u8, icon, "▣")) return .{ .ops = icon_database_ops, .fill = false, .stroke_width = 2 };
    if (std.mem.eql(u8, icon, "user")) return .{ .ops = icon_user_ops, .fill = false, .stroke_width = 1.8 };
    if (std.mem.eql(u8, icon, "settings")) return .{ .ops = icon_settings_ops, .fill = false, .stroke_width = 1.8 };
    if (std.mem.eql(u8, icon, "info")) return .{ .ops = icon_info_ops, .fill = false, .stroke_width = 1.8 };
    if (std.mem.eql(u8, icon, "file") or std.mem.eql(u8, icon, "file-code") or std.mem.eql(u8, icon, "view") or std.mem.eql(u8, icon, "▤")) return .{ .ops = icon_file_ops, .fill = false, .stroke_width = 2 };
    if (std.mem.eql(u8, icon, "connection") or std.mem.eql(u8, icon, "●")) return .{ .ops = icon_connection_ops, .fill = true, .stroke_width = 1 };
    if (std.mem.eql(u8, icon, "table") or std.mem.eql(u8, icon, "▪")) return .{ .ops = icon_table_ops, .fill = false, .stroke_width = 1.6 };
    if (std.mem.eql(u8, icon, "column") or std.mem.eql(u8, icon, "columns") or std.mem.eql(u8, icon, "◦")) return .{ .ops = icon_column_ops, .fill = false, .stroke_width = 2 };
    if (std.mem.eql(u8, icon, "folder")) return .{ .ops = icon_folder_ops, .fill = false, .stroke_width = 1.8 };
    if (std.mem.eql(u8, icon, "bookmark")) return .{ .ops = icon_bookmark_ops, .fill = false, .stroke_width = 1.8 };
    if (std.mem.eql(u8, icon, "list-tree")) return .{ .ops = icon_list_tree_ops, .fill = false, .stroke_width = 1.8 };
    if (std.mem.eql(u8, icon, "key") or std.mem.eql(u8, icon, "index")) return .{ .ops = icon_key_ops, .fill = false, .stroke_width = 1.8 };
    if (std.mem.eql(u8, icon, "trigger") or std.mem.eql(u8, icon, "zap")) return .{ .ops = icon_zap_ops, .fill = true, .stroke_width = 1 };
    if (std.mem.eql(u8, icon, "event") or std.mem.eql(u8, icon, "clock")) return .{ .ops = icon_clock_ops, .fill = false, .stroke_width = 1.8 };
    if (std.mem.eql(u8, icon, "loader") or std.mem.eql(u8, icon, "loading")) return .{ .ops = icon_loader_ops, .fill = false, .stroke_width = 2 };
    if (std.mem.eql(u8, icon, "dolphin") or std.mem.eql(u8, icon, "mysql") or std.mem.eql(u8, icon, "doris")) return .{ .ops = icon_dolphin_ops, .fill = true, .stroke_width = 0.6 };
    if (std.mem.eql(u8, icon, "procedure")) return .{ .ops = icon_file_ops, .fill = false, .stroke_width = 2 };
    return null;
}

pub fn tree(ctx: *context.Context, args: Args) element.Element {
    const rows = ctx.arena.alloc(element.Element, args.items.len) catch
        return .{ .none = {} };
    for (args.items, 0..) |item, i| {
        const selected = item.selected;
        const text_color = if (selected) args.selected_text else args.text_color;

        // [indent][expander][icon][label][note] on one 26px row.
        var children: std.ArrayList(element.Element) = .empty;
        const indent = ctx.arena.alloc(element.Element, 1) catch return .{ .none = {} };
        indent[0] = ui.rect(ctx, .{ .style = .{
            .width = @as(f32, @floatFromInt(item.depth)) * args.indent,
            .height = 1,
            .flex_shrink = 0,
        } });
        children.append(ctx.arena, indent[0]) catch return .{ .none = {} };

        if (item.has_children) {
            const glyph_ops: []const element.PathOp = if (item.expanded) expander_open_ops else expander_closed_ops;
            const expander = ui.rect(ctx, .{
                .style = .{
                    .width = 14,
                    .height = args.row_height,
                    .align_items = .center,
                    .justify_content = .center,
                    .flex_shrink = 0,
                },
                .children = &.{.{ .shape = .{
                    .style = .{ .background = args.muted_color, .width = 11, .height = 11 },
                    .ops = glyph_ops,
                    .fill = true,
                    .view = 24,
                }}},
                .onclick = if (i < args.ontoggle.len) args.ontoggle[i] else null,
            });
            children.append(ctx.arena, expander) catch return .{ .none = {} };
        } else {
            // Keep the label column aligned with expander-bearing rows.
            const spacer = ui.rect(ctx, .{ .style = .{ .width = 14, .height = 1, .flex_shrink = 0 } });
            children.append(ctx.arena, spacer) catch return .{ .none = {} };
        }

        if (item.icon) |icon| {
            const icon_color = item.icon_color orelse args.icon_color;
            var icon_children: std.ArrayList(element.Element) = .empty;
            if (shapeForIcon(icon)) |spec| {
                icon_children.append(ctx.arena, .{ .shape = .{
                    .style = .{ .background = icon_color, .width = 13, .height = 13 },
                    .ops = spec.ops,
                    .fill = spec.fill,
                    .stroke_width = spec.stroke_width,
                    .view = 24,
                }}) catch return .{ .none = {} };
            } else {
                // Unknown icon key: the caller's glyph, as before.
                icon_children.append(ctx.arena, ui.text(.{
                    .color = icon_color,
                    .font_size = args.font_size,
                }, icon)) catch return .{ .none = {} };
            }
            const icon_el = ui.rect(ctx, .{
                .style = .{
                    .height = args.row_height,
                    .align_items = .center,
                    .justify_content = .center,
                    .flex_shrink = 0,
                    .margin = .{ .right = 5 },
                    .width = 15,
                },
                .children = icon_children.items,
                .onmousemove = item.icon_move,
                .onmouseleave = item.icon_leave,
            });
            children.append(ctx.arena, icon_el) catch return .{ .none = {} };
        }

        var label_style = element.Style{
            .color = text_color,
            .font_size = args.font_size,
            .height = args.row_height,
            // Fill the rest of the row: the label ellipsizes instead of
            // clipping at the panel edge when a catalog has long names.
            .flex_grow = 1,
            .flex_shrink = 1,
            .align_items = .flex_start,
            .justify_content = .center,
        };
        if (selected) label_style.font_weight = .semibold;
        // No click handlers here: a click on the label bubbles to the row,
        // which owns the select / double-click gesture. Registering them on
        // both fired the row handler twice (a toggle-on-select folder
        // expanded and collapsed in the same click).
        const label = ui.rect(ctx, .{
            .style = label_style,
            .children = &.{ui.text(.{
                .color = text_color,
                .font_size = args.font_size,
                .max_lines = 1,
            }, item.label)},
        });
        children.append(ctx.arena, label) catch return .{ .none = {} };

        if (item.note) |note| {
            const note_el = ui.rect(ctx, .{
                .style = .{
                    .height = args.row_height,
                    .align_items = .center,
                    .justify_content = .center,
                    .flex_shrink = 0,
                    .margin = .{ .left = 6 },
                },
                .children = &.{ui.text(.{ .color = args.muted_color, .font_size = 11 }, note)},
            });
            children.append(ctx.arena, note_el) catch return .{ .none = {} };
        }

        if (item.dot_color) |dot_color| {
            const dot = ui.rect(ctx, .{
                .style = .{
                    .width = 7,
                    .height = 7,
                    .border_radius = 4,
                    .background = dot_color,
                    .flex_shrink = 0,
                    .margin = .{ .left = 7 },
                },
            });
            children.append(ctx.arena, dot) catch return .{ .none = {} };
        }

        rows[i] = ui.rect(ctx, .{
            .style = .{
                .height = args.row_height,
                .direction = .row,
                .align_items = .center,
                // Never let a tall tree squeeze its rows: the list scrolls,
                // it does not collapse hundreds of rows into a few pixels.
                .flex_shrink = 0,
                .background = if (selected) args.selected_bg else 0,
                .hover = if (selected) null else .{ .background = args.hover_bg },
                .padding = .{ .left = 6, .right = 6 },
            },
            .children = children.items,
            .onclick = if (i < args.on_item.len) args.on_item[i] else null,
            .ondblclick = if (i < args.on_double.len) args.on_double[i] else null,
            .oncontextmenu = if (i < args.on_context.len) args.on_context[i] else null,
            // Row-wide hover: the move bubbles from the label / icon / note
            // children, so the consumer sees the pointer anywhere on the row.
            .onmousemove = if (item.hover_card) item.row_move else null,
            .onmouseleave = if (item.hover_card) item.row_leave else null,
        });
    }

    return ui.rect(ctx, .{
        .style = .{
            .direction = .column,
            .overflow = .hidden,
        },
        .children = rows,
        .key = args.key,
    });
}
