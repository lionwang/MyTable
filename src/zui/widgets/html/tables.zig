//! Table tags: `table` (a column of rows), `tr` (a row) and the
//! equal-width cells `td` / `th`.
//!
//! zui has no grid layout, so this is the flex approximation: every cell
//! grows equally (`flex_grow = 1`), which lines columns up as long as the
//! rows are one line tall or their contents are of comparable length.
//! `thead` / `tbody` carry no semantics here (the zsx bridge renders them
//! as plain containers).

const element = @import("../../element.zig");
const context = @import("../../context.zig");
const theme = @import("../theme.zig");
const util = @import("../util.zig");
const internal = @import("internal.zig");

pub const TableArgs = struct {
    style: element.Style = .{},
    /// The `tr` rows.
    children: []const element.Element = &.{},
    /// The box margins. `null` = the tag's default (half-em vertical);
    /// an explicit value - zero included - wins.
    margin: ?element.Edges = null,
    key: ?[]const u8 = null,
};

/// `<table>`: a column of rows with a paragraph-ish margin.
pub fn table(ctx: *context.Context, args: TableArgs) element.Element {
    var style = args.style;
    style.direction = .column;
    if (args.margin) |m| {
        style.margin = m;
    } else if (style.margin.vertical() == 0) {
        style.margin = .axis(style.font_size / 2, false);
    }
    return element.Element{ .rect = .{
        .key = args.key,
        .style = style,
        .children = util.dupElements(ctx.arena, args.children) catch
            @panic("zui: out of memory while building the element tree"),
    } };
}

pub const RowArgs = struct {
    style: element.Style = .{},
    /// The `td` / `th` cells.
    children: []const element.Element = &.{},
    key: ?[]const u8 = null,
};

/// `<tr>`: a row of cells.
pub fn tr(ctx: *context.Context, args: RowArgs) element.Element {
    var style = args.style;
    style.direction = .row;
    return element.Element{ .rect = .{
        .key = args.key,
        .style = style,
        .children = util.dupElements(ctx.arena, args.children) catch
            @panic("zui: out of memory while building the element tree"),
    } };
}

pub const CellArgs = struct {
    style: element.Style = .{},
    /// The cell text (the `<td>value</td>` case).
    content: []const u8 = "",
    children: []const element.Element = &.{},
    key: ?[]const u8 = null,
};

fn cell(ctx: *context.Context, args: CellArgs, header: bool) element.Element {
    var style = args.style;
    style.direction = .column;
    if (style.flex_grow == 0) style.flex_grow = 1;
    if (style.padding.horizontal() == 0 and style.padding.vertical() == 0) {
        style.padding = .{ .left = 12, .right = 12, .top = 8, .bottom = 8 };
    }
    if (header) {
        if (style.font_weight == null) style.font_weight = .bold;
        if (style.border.bottom == 0) {
            style.border.bottom = 1;
            if (style.border_color == 0) style.border_color = theme.active.border;
        }
    }

    const kids = ctx.arena.alloc(element.Element, 1) catch
        @panic("zui: out of memory while building the element tree");
    kids[0] = internal.run(ctx, style, .{
        .content = args.content,
        .children = args.children,
    });
    return element.Element{ .rect = .{
        .key = args.key,
        .style = style,
        .children = kids,
    } };
}

/// `<td>`: a body cell.
pub fn td(ctx: *context.Context, args: CellArgs) element.Element {
    return cell(ctx, args, false);
}

/// `<th>`: a header cell - bold, with a rule along the bottom.
pub fn th(ctx: *context.Context, args: CellArgs) element.Element {
    return cell(ctx, args, true);
}
