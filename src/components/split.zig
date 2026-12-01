//! The split panel: two panes separated by a draggable divider that
//! reallocates the space between them.
//!
//! TSX: `{ type: "Split", direction: "column"|"row", ratio?, divider?,
//! colors... }` with exactly two children (first pane, second pane); the
//! drag state lives in the component's zui hook, so it survives
//! re-renders without a round trip through the TSX store - the `ratio`
//! prop only seeds the initial split. Native apps call `pane` directly
//! with their own elements.
//!
//! The drag math needs the container's own size, which only exists *after*
//! layout - but mouse events are dispatched between frames, against the
//! previous frame's tree. The component therefore keeps a pointer to its
//! own node (`host`): at dispatch time that node carries the previous
//! frame's layout box.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;
const u = @import("ui.zig");

const default_divider: f32 = 6;
const default_min: f32 = 0.08;

/// Orientation of the divider: a `column` split stacks the panes
/// vertically (the divider moves up / down); a `row` split puts them side
/// by side.
pub const Direction = enum { column, row };

pub const PaneArgs = struct {
    // The container style (grow is forced to 1 by the renderer).
    style: element_mod.Style = .{},
    first: element_mod.Element,
    second: element_mod.Element,
    direction: Direction = .column,
    /// The second pane's share of the space, 0..1 (seeds the drag state).
    ratio: f32 = 0.45,
    /// Clamp so neither pane can shrink below this share while dragging.
    min: f32 = default_min,
    /// Divider thickness in px.
    divider: f32 = default_divider,
    /// Colors (defaults follow the dark studio palette).
    border_color: u32 = 0xFF2E3442,
    divider_bg: u32 = 0xFF16181D,
    handle_color: u32 = 0xFF3A4354,
};

/// Native entry point: render a split from two already-built elements.
pub fn pane(ctx: *zui.Context, args: PaneArgs) element_mod.Element {
    return ctx.componentProps("split", args, render);
}

/// TSX entry point: the two children come from the node's JSON `children`
/// through the bridge's own builder (via the sink).
pub fn renderTsx(ctx: *zui.Context, obj: std.json.ObjectMap, sink: u.Sink) element_mod.Element {
    var kids: [2]element_mod.Element = .{ .{ .none = {} }, .{ .none = {} } };
    var n: usize = 0;
    if (obj.get("children")) |c| {
        if (c == .array) {
            const built = sink.children(sink.ctx, ctx, c);
            for (built) |el| {
                if (n >= 2) break;
                kids[n] = el;
                n += 1;
            }
        }
    }
    return pane(ctx, .{
        .style = u.style(obj),
        .first = kids[0],
        .second = kids[1],
        .direction = if (std.mem.eql(u8, u.str(obj, "direction") orelse "column", "row"))
            .row
        else
            .column,
        .ratio = u.num(obj, "ratio") orelse 0.45,
        .min = u.num(obj, "min") orelse default_min,
        .divider = u.num(obj, "divider") orelse default_divider,
        .border_color = u.color(obj, "borderColor", 0xFF2E3442),
        .divider_bg = u.color(obj, "dividerBackground", 0xFF16181D),
        .handle_color = u.color(obj, "handleColor", 0xFF3A4354),
    });
}

// --- the component ----------------------------------------------------------

const State = struct {
    host: ?*zui.node.Node = null,
    /// The second pane's share of the space, 0..1.
    ratio: f32 = 0.45,
    min: f32 = default_min,
    divider: f32 = default_divider,
    direction: Direction = .column,
    dragging: bool = false,
    /// The `ratio` prop only seeds the state once; afterwards the user's
    /// drags win (re-applying the prop every commit would snap the split
    /// back on every re-render).
    seeded: bool = false,
};

fn onMouseDown(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    if (ev.button == .left) st.dragging = true;
}

fn onMouseUp(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    if (ev.button == .left) st.dragging = false;
}

fn onMouseMove(p: *anyopaque, ev: *zui.events.MouseEvent) void {
    const st: *State = @ptrCast(@alignCast(p));
    {
            if (!st.dragging) return;            const host = st.host orelse return;
            // The event coordinate and the layout box share the window
            // relative logical space. The second pane takes what is past
            // the cursor, so dragging the divider toward it grows it.
            const span: f32 = switch (st.direction) {
                .column => host.layout.h,
                .row => host.layout.w,
            };
            if (span <= 0) return;
            const d = st.divider;
            const past: f32 = switch (st.direction) {
                .column => host.layout.y + span - ev.y - d / 2,
                .row => host.layout.x + span - ev.x - d / 2,
            };
            st.ratio = std.math.clamp(past / span, st.min, 1 - st.min);
    }
}

fn divider(ctx: *zui.Context, st: *State, args: PaneArgs) element_mod.Element {
    var dstyle = element_mod.Style{
        .flex_shrink = 0,
        .background = args.divider_bg,
        .border = if (st.direction == .column)
            .{ .top = 1, .bottom = 1 }
        else
            .{ .left = 1, .right = 1 },
        .border_color = args.border_color,
        .align_items = .center,
        .justify_content = .center,
    };
    // A column split's divider moves vertically, a row split's
    // horizontally: pick the matching resize cursor.
    const cursor: element_mod.Cursor = if (st.direction == .column) .vresize else .hresize;
    if (st.direction == .column) dstyle.height = st.divider else dstyle.width = st.divider;

    const handle_len: f32 = 36;
    // The children tuple is materialized on the arena: the caller
    // reconciles it only after this render has returned.
    const kids = ctx.arena.dupe(element_mod.Element, &.{ui.rect(ctx, .{
        .style = .{
            .width = if (st.direction == .column) handle_len else st.divider - 2,
            .height = if (st.direction == .column) st.divider - 2 else handle_len,
            .background = args.handle_color,
            .border_radius = 1,
            .flex_shrink = 0,
        },
    })}) catch return .{ .none = {} };
    return ui.rect(ctx, .{
        .style = dstyle,
        .cursor = cursor,
        .onmousedown = .{ .func = onMouseDown, .data = st },
        .onmousemove = .{ .func = onMouseMove, .data = st },
        .onmouseup = .{ .func = onMouseUp, .data = st },
        .children = kids,
    });
}

fn render(ctx: *zui.Context, args: PaneArgs) element_mod.Element {
    var st = ctx.useState(State, .{});
    st.ptr.host = ctx.node;
    st.ptr.min = args.min;
    st.ptr.divider = args.divider;
    st.ptr.direction = args.direction;
    if (!st.ptr.seeded) {
        st.ptr.ratio = args.ratio;
        st.ptr.seeded = true;
    }

    const vertical = st.ptr.direction == .column;
    const pane_style = element_mod.Style{
        .flex_basis = 0,
        // Zero basis: the whole space is distributed by the grow factors,
        // so the dragged divider tracks the cursor 1:1 instead of being
        // damped by the panes' intrinsic content heights.
        .direction = if (vertical) .column else .row,
    };

    var first_style = pane_style;
    first_style.flex_grow = 1 - st.ptr.ratio;
    var second_style = pane_style;
    second_style.flex_grow = st.ptr.ratio;

    const first_kids = ctx.arena.dupe(element_mod.Element, &.{args.first}) catch
        return .{ .none = {} };
    const second_kids = ctx.arena.dupe(element_mod.Element, &.{args.second}) catch
        return .{ .none = {} };

    // A wider invisible strip over the divider: the divider itself is only
    // `divider` px thick, easy to miss with the mouse. The strip (the
    // previous frame's laid-out divider position, one frame behind - a drag
    // keeps the cursor inside the band regardless) carries the drag cursor
    // and the drag, and being the root's LAST child the hit test - which
    // walks topmost first - prefers it over the pane content it overlaps.
    // Its orientation follows the split: a horizontal band for a column
    // split, a vertical band for a row split (a horizontal strip would
    // cover the top of the panes and capture their clicks).
    const band: f32 = 7;
    var strip: element_mod.Element = .{ .none = {} };
    if (st.ptr.host) |host| {
        if (host.child) |exp| {
            const kids = exp.children.items;
            if (kids.len >= 3 and vertical and kids[1].layout.h > 0) {
                strip = ui.rect(ctx, .{
                    .style = .{
                        .position = .absolute,
                        .left = 0,
                        .right = 0,
                        .top = kids[1].layout.y - exp.layout.y - band,
                        .height = st.ptr.divider + 2 * band,
                    },
                    .cursor = .vresize,
                    .onmousedown = .{ .func = onMouseDown, .data = st.ptr },
                    .onmousemove = .{ .func = onMouseMove, .data = st.ptr },
                    .onmouseup = .{ .func = onMouseUp, .data = st.ptr },
                });
            } else if (kids.len >= 3 and !vertical and kids[1].layout.w > 0) {
                strip = ui.rect(ctx, .{
                    .style = .{
                        .position = .absolute,
                        .top = 0,
                        .bottom = 0,
                        .left = kids[1].layout.x - exp.layout.x - band,
                        .width = st.ptr.divider + 2 * band,
                    },
                    .cursor = .hresize,
                    .onmousedown = .{ .func = onMouseDown, .data = st.ptr },
                    .onmousemove = .{ .func = onMouseMove, .data = st.ptr },
                    .onmouseup = .{ .func = onMouseUp, .data = st.ptr },
                });
            }
        }
    }

    // Same rule as the divider: the panes and the root children are runtime
    // elements reconciled after this render returns.
    const root_kids = ctx.arena.dupe(element_mod.Element, &.{
        ui.rect(ctx, .{ .style = first_style, .children = first_kids }),
        divider(ctx, st.ptr, args),
        ui.rect(ctx, .{ .style = second_style, .children = second_kids }),
        strip,
    }) catch return .{ .none = {} };

    return ui.rect(ctx, .{
        .style = blk: {
            var s = args.style;
            s.flex_grow = 1;
            s.direction = if (vertical) .column else .row;
            break :blk s;
        },
        .children = root_kids,
    });
}
