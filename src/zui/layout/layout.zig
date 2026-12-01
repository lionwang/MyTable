//! A small flexbox layout engine (a subset of what Freya gets from taffy).
//!
//! Supported features: column / row direction, gap, padding, margin, border,
//! fixed width / height, min / max size, flex-grow / flex-shrink / flex-basis,
//! align-items / align-self, justify-content and text measurement through
//! Skia's paragraph layout. Flex-wrap is not (yet) implemented.
//!
//! Layout runs in two passes over the retained `node.Node` tree:
//!   * `compute` - bottom-up: "how big does this node want to be?" given the
//!     space its parent can offer.
//!   * `arrange` - top-down: assign the final box and position the children.

const std = @import("std");
const node = @import("../node.zig");
const element = @import("../element.zig");
const skia = @import("../skia.zig");

pub const LayoutContext = struct {
    font_collection: skia.FontCollection,
    arena: std.mem.Allocator,
    /// `Style.anchor_key` -> node, built per layout pass. Anchored absolute
    /// nodes are placed against these rects (popovers, menus, tooltips).
    anchors: ?*const std.StringHashMapUnmanaged(*node.Node) = null,
    /// The window/viewport the tree is laid out in; anchored overlays flip
    /// to the other side or clamp so they stay inside it.
    viewport_w: f32 = 0,
    viewport_h: f32 = 0,
};

const Size = struct { w: f32, h: f32 };

/// The style a child should be laid out with. A component node is
/// transparent for layout: it forwards its box to the single element it
/// expands to, so its own (empty) style must not be the one consulted for
/// flex, alignment or clamps - otherwise a component root's `flex_grow`
/// would silently never apply.
fn nodeStyle(n: *node.Node) element.Style {
    var current = n;
    while (current.kind == .component) {
        current = current.child orelse break;
    }
    return current.style;
}

/// Lay out `root` to fill `width` x `height` logical pixels.
pub fn layout(root: *node.Node, lctx: LayoutContext, width: f32, height: f32) !void {
    var anchors: std.StringHashMapUnmanaged(*node.Node) = .empty;
    defer anchors.deinit(lctx.arena);
    try collectAnchors(root, &anchors, lctx.arena);

    var ctx = lctx;
    ctx.anchors = &anchors;
    ctx.viewport_w = @max(width, 0);
    ctx.viewport_h = @max(height, 0);
    const size = try compute(root, ctx, @max(width, 0), @max(height, 0));
    try arrange(root, ctx, 0, 0, @max(size.w, 0), @max(size.h, 0));
}

fn collectAnchors(n: *node.Node, map: *std.StringHashMapUnmanaged(*node.Node), alloc: std.mem.Allocator) !void {
    if (n.style.anchor_key) |key| try map.put(alloc, key, n);
    if (n.child) |c| try collectAnchors(c, map, alloc);
    for (n.children.items) |c| try collectAnchors(c, map, alloc);
}

fn anchorAlign(alignment: element.AnchorAlign, target: f32, self: f32) f32 {
    return switch (alignment) {
        .start => 0,
        .center => (target - self) * 0.5,
        .end => target - self,
    };
}

fn clampSize(style: anytype, w: f32, h: f32) Size {
    var sw = w;
    var sh = h;
    if (style.min_width) |v| sw = @max(sw, v);
    if (style.max_width) |v| sw = @min(sw, v);
    if (style.min_height) |v| sh = @max(sh, v);
    if (style.max_height) |v| sh = @min(sh, v);
    return .{ .w = @max(sw, 0), .h = @max(sh, 0) };
}

/// Bottom-up measurement pass.
fn compute(n: *node.Node, lctx: LayoutContext, avail_w: f32, avail_h: f32) !Size {
    const s = n.style;

    switch (n.kind) {
        .text => {
            var para = try n.paragraphFor(lctx.font_collection, lctx.arena);
            const max_intrinsic = para.maxIntrinsicWidth();
            // `no_wrap` lays the text out at its full intrinsic width:
            // one long line (explicit '\n' still breaks) for single-line
            // inputs and horizontally scrolling labels.
            // The intrinsic width is an estimate that is slightly *smaller*
            // than the width the laid-out line actually needs: laying the
            // paragraph out at exactly `max_intrinsic` made Skia break at
            // every opportunity (the chat time pills, measured at their own
            // intrinsic width, wrapped into two lines and overflowed their
            // 22px boxes). The slack feeds only the line breaker, and the
            // measured box is clamped back below, because `width()` reports
            // the layout constraint rather than the glyph extent.
            const slack: f32 = if (s.no_wrap) 8 else 4;
            // A box that was content-sized from this very measurement gives
            // the arrange pass `avail_w == max_intrinsic` (down to float
            // noise), so equal counts as fitting: a strict `>` would send it
            // through the wrap branch and round-wrap the line again.
            const fit = avail_w >= max_intrinsic - 0.5;
            const wrap_width = if (s.no_wrap or fit)
                max_intrinsic + slack
            else
                avail_w;
            para.layout(@max(wrap_width, 0));
            var w: f32 = para.width();
            var h: f32 = para.height();
            // `width()` is the layout constraint (max_intrinsic + slack
            // here), not the glyph extent: a paragraph that fits never
            // wraps, so its widest line is exactly the intrinsic width.
            if (fit) w = @max(max_intrinsic, 0);
            if (s.width) |cw| w = cw;
            if (s.height) |ch| h = ch;
            return clampSize(s, w, h);
        },
        .image => {
            var w: f32 = 0;
            var h: f32 = 0;
            if (n.image) |im| {
                const sz = im.size();
                w = @floatFromInt(sz.width);
                h = @floatFromInt(sz.height);
            }
            if (s.width) |cw| w = cw;
            if (s.height) |ch| h = ch;
            return clampSize(s, w, h);
        },
        .shape => {
            // A shape draws in a `view x view` coordinate space scaled to the
            // element box, so its natural size is whatever the style declares
            // (24 by default, the common icon viewBox).
            const w = s.width orelse 24;
            const h = s.height orelse 24;
            return clampSize(s, w, h);
        },
        .component => {
            if (n.child) |c| return compute(c, lctx, avail_w, avail_h);
            return clampSize(s, 0, 0);
        },
        .rect => {
            // Children are measured against the space this box can *actually*
            // offer: the box's own max constraints shrink the incoming
            // available space, otherwise an auto-width bubble's text would
            // lay out at the full viewport width and then overflow the bubble.
            // An explicit `width` wins too - a fixed-width box (a 280px
            // calendar, a 180px select trigger) must measure its content at
            // that width, or wrapping content reports a wrong height.
            const eff_w = if (s.max_width) |mw| @min(avail_w, mw) else avail_w;
            const eff_h = if (s.max_height) |mh| @min(avail_h, mh) else avail_h;
            var own_w = s.width orelse eff_w;
            if (s.max_width) |mw| own_w = @min(own_w, mw);
            if (s.min_width) |mw| own_w = @max(own_w, mw);
            const inner_w = @max(own_w - s.padding.horizontal() - s.border.horizontal(), 0);
            const inner_h = @max(eff_h - s.padding.vertical() - s.border.vertical(), 0);
            const row = s.direction == .row;
            const scrollable = s.scroll != null;
            // Wrapped rows pack children into lines of `inner_w`; scroll
            // containers keep the single-line model (their axis is fixed).
            const wrap = row and s.wrap and !scrollable;
            // A fixed-width wrap row packs against its own content width,
            // not the parent's available width (an explicit width wins).
            const wrap_limit: f32 = if (wrap)
                (if (s.width) |cw|
                    @max(@min(inner_w, cw - s.padding.horizontal() - s.border.horizontal()), 0)
                else
                    inner_w)
            else
                inner_w;
            var main_total: f32 = 0;
            var cross_max: f32 = 0;
            var flow_count: usize = 0;
            var wrap_line_w: f32 = 0;
            var wrap_line_h: f32 = 0;
            var wrap_max_w: f32 = 0;
            var wrap_total_h: f32 = 0;
            var wrap_lines: usize = 0;
            for (n.children.items) |c| {
                const cs = try compute(c, lctx, if (wrap) wrap_limit else inner_w, inner_h);
                const cstyle = nodeStyle(c);
                if (cstyle.position == .absolute) continue;
                flow_count += 1;
                const outer_w = cs.w + cstyle.margin.horizontal();
                const outer_h = cs.h + cstyle.margin.vertical();
                if (wrap) {
                    if (wrap_lines > 0 and wrap_line_w + s.gap + outer_w > wrap_limit) {
                        wrap_max_w = @max(wrap_max_w, wrap_line_w);
                        wrap_total_h += wrap_line_h + s.gap;
                        wrap_line_w = outer_w;
                        wrap_line_h = outer_h;
                    } else {
                        wrap_line_w += (if (wrap_lines > 0) s.gap else 0) + outer_w;
                        wrap_line_h = @max(wrap_line_h, outer_h);
                    }
                    wrap_lines += 1;
                } else if (row) {
                    main_total += outer_w;
                    cross_max = @max(cross_max, outer_h);
                } else {
                    main_total += outer_h;
                    cross_max = @max(cross_max, outer_w);
                }
            }
            if (wrap) {
                if (wrap_lines > 0) {
                    wrap_max_w = @max(wrap_max_w, wrap_line_w);
                    wrap_total_h += wrap_line_h;
                }
                main_total = wrap_max_w;
                cross_max = wrap_total_h;
            } else if (flow_count > 0) {
                main_total += s.gap * @as(f32, @floatFromInt(flow_count - 1));
            }

            // A scroll container reports no content along the main axis: it is
            // sized by whatever the parent allocates it and the content is
            // reached by scrolling.
            const main = if (scrollable) 0 else main_total;
            const box_w = s.width orelse (if (row)
                main + s.padding.horizontal() + s.border.horizontal()
            else
                cross_max + s.padding.horizontal() + s.border.horizontal());
            const box_h = s.height orelse (if (row)
                cross_max + s.padding.vertical() + s.border.vertical()
            else
                main + s.padding.vertical() + s.border.vertical());
            return clampSize(s, box_w, box_h);
        },
    }
}

/// Top-down placement pass.
fn arrange(n: *node.Node, lctx: LayoutContext, x: f32, y: f32, w: f32, h: f32) anyerror!void {
    const s = n.style;
    var px = x;
    var py = y;
    // Anchored overlays: place the absolute node against another node's
    // laid-out rect. The anchor must appear earlier in tree order (overlays
    // render after their triggers), which is also what keeps them on top.
    if (s.position == .absolute) {
        if (s.anchor) |key| {
            if (lctx.anchors) |map| {
                if (map.get(key)) |target| {
                    const a = target.layout;
                    if (a.w > 0 or a.h > 0) {
                        const vw = lctx.viewport_w;
                        const vh = lctx.viewport_h;
                        switch (s.anchor_side) {
                            .bottom => {
                                var yy = a.y + a.h + s.anchor_offset;
                                if (vh > 0 and yy + h > vh and a.y - h - s.anchor_offset >= 0) {
                                    yy = a.y - h - s.anchor_offset;
                                }
                                py = yy;
                                px = a.x + anchorAlign(s.anchor_align, a.w, w);
                            },
                            .top => {
                                var yy = a.y - h - s.anchor_offset;
                                if (yy < 0 and (vh <= 0 or a.y + a.h + s.anchor_offset + h <= vh)) {
                                    yy = a.y + a.h + s.anchor_offset;
                                }
                                py = yy;
                                px = a.x + anchorAlign(s.anchor_align, a.w, w);
                            },
                            .right => {
                                var xx = a.x + a.w + s.anchor_offset;
                                if (vw > 0 and xx + w > vw and a.x - w - s.anchor_offset >= 0) {
                                    xx = a.x - w - s.anchor_offset;
                                }
                                px = xx;
                                py = a.y + anchorAlign(s.anchor_align, a.h, h);
                            },
                            .left => {
                                var xx = a.x - w - s.anchor_offset;
                                if (xx < 0 and (vw <= 0 or a.x + a.w + s.anchor_offset + w <= vw)) {
                                    xx = a.x + a.w + s.anchor_offset;
                                }
                                px = xx;
                                py = a.y + anchorAlign(s.anchor_align, a.h, h);
                            },
                        }
                        // Final guard: never hang a panel off the viewport.
                        if (vw > 0) px = @max(@min(px, @max(vw - w, 0)), 0);
                        if (vh > 0) py = @max(@min(py, @max(vh - h, 0)), 0);
                    }
                }
            }
        }
    }
    n.layout = .{
        .x = px,
        .y = py,
        .w = w,
        .h = h,
        .cx = px + s.padding.left + s.border.left,
        .cy = py + s.padding.top + s.border.top,
    };

    // Components forward their box to the expanded child.
    if (n.kind == .component) {
        if (n.child) |c| try arrange(c, lctx, x, y, w, h);
        return;
    }
    if (n.kind != .rect) return;

    const inner_w = @max(w - s.padding.horizontal() - s.border.horizontal(), 0);
    const inner_h = @max(h - s.padding.vertical() - s.border.vertical(), 0);
    const children = n.children.items;
    if (children.len == 0) return;

    const row = s.direction == .row;
    const main_avail = if (row) inner_w else inner_h;
    const cross_avail = if (row) inner_h else inner_w;
    const alloc = lctx.arena;

    const sizes = try alloc.alloc(Size, children.len);
    defer alloc.free(sizes);
    const main_sizes = try alloc.alloc(f32, children.len);
    defer alloc.free(main_sizes);

    var main_total: f32 = 0;
    var flow_count: usize = 0;
    for (children, 0..) |c, i| {
        sizes[i] = try compute(c, lctx, inner_w, inner_h);
        const cstyle = nodeStyle(c);
        if (cstyle.position == .absolute) continue;
        flow_count += 1;
        const basis = cstyle.flex_basis orelse (if (row) sizes[i].w else sizes[i].h);
        main_sizes[i] = basis;
        main_total += basis + (if (row) cstyle.margin.horizontal() else cstyle.margin.vertical());
    }
    if (flow_count > 0) main_total += s.gap * @as(f32, @floatFromInt(flow_count - 1));

    // Wrapped rows place their children in lines, then absolutes as usual.
    if (row and s.wrap and s.scroll == null) {
        try arrangeWrapRow(n, lctx, children, sizes, inner_w);
        try arrangeAbsoluteChildren(n, lctx, children, sizes, inner_w, inner_h);
        return;
    }

    var free = main_avail - main_total;

    // Scroll containers keep every child at its natural size: the content is
    // meant to overflow and be reached by scrolling, never to be squeezed
    // into the viewport.
    if (s.scroll == null) {
        // Grow: distribute the surplus among flexible children.
        if (free > 0) {
            var grow_sum: f32 = 0;
            for (children) |c| {
                if (nodeStyle(c).position == .absolute) continue;
                grow_sum += nodeStyle(c).flex_grow;
            }
            if (grow_sum > 0) {
                for (children, 0..) |c, i| {
                    if (nodeStyle(c).position == .absolute) continue;
                    const grow = nodeStyle(c).flex_grow;
                    if (grow > 0) {
                        main_sizes[i] += free * (grow / grow_sum);
                    }
                }
                free = 0;
            }
        } else if (free < 0) {
            // Shrink: take the deficit back from shrinkable children, weighted by
            // shrink factor * current size.
            var shrink_sum: f32 = 0;
            for (children, 0..) |c, i| {
                if (nodeStyle(c).position == .absolute) continue;
                shrink_sum += nodeStyle(c).flex_shrink * @max(main_sizes[i], 0.0001);
            }
            if (shrink_sum > 0) {
                for (children, 0..) |c, i| {
                    if (nodeStyle(c).position == .absolute) continue;
                    const weight = nodeStyle(c).flex_shrink * @max(main_sizes[i], 0.0001);
                    if (weight > 0) {
                        main_sizes[i] += free * (weight / shrink_sum);
                    }
                }
                free = 0;
            }
        }
    }

    // Justification along the main axis.
    var pos: f32 = 0;
    var between: f32 = s.gap;
    switch (s.justify_content) {
        .flex_start => {},
        .center => pos = @max(free, 0) / 2,
        .flex_end => pos = @max(free, 0),
        .space_between => {
            if (flow_count > 1) {
                between = s.gap + @max(free, 0) / @as(f32, @floatFromInt(flow_count - 1));
            }
        },
        .space_evenly => {
            const even = @max(free, 0) / @as(f32, @floatFromInt(flow_count + 1));
            pos = even;
            between = s.gap + even;
        },
    }

    // Scroll: re-pin the offset when the anchor changed, clamp it against the
    // content extent, then shift the whole run backwards. Baking the offset
    // into the children's layout boxes keeps hit testing consistent for free.
    if (s.scroll != null) {
        if (n.scroll) |*st| {
            var content: f32 = 0;
            for (children, 0..) |c, i| {
                if (nodeStyle(c).position == .absolute) continue;
                const mm = nodeStyle(c).margin;
                content += @max(main_sizes[i], 0) + (if (row) mm.horizontal() else mm.vertical());
            }
            if (children.len > 0) content += s.gap * @as(f32, @floatFromInt(children.len - 1));
            const pad_main = if (row) s.padding.horizontal() else s.padding.vertical();
            st.content_h = content + pad_main;
            st.viewport_h = if (row) w else h;
            if (st.spec.anchor != st.pinned_for) {
                st.offset = switch (st.spec.pin) {
                    .top => 0,
                    .bottom => st.maxOffset(),
                };
                st.pinned_for = st.spec.anchor;
            }
            const max = st.maxOffset();
            if (st.offset > max) st.offset = max;
            if (st.offset < 0) st.offset = 0;
            pos -= st.offset;
        }
    }

    for (children, 0..) |c, i| {
        if (nodeStyle(c).position == .absolute) continue;
        var ms = @max(main_sizes[i], 0);
        // Clamp the distributed main size to the child's own min/max.
        const cs = nodeStyle(c);
        if (cs.min_width) |v| {
            if (!row) ms = @max(ms, v);
        }
        if (cs.max_width) |v| {
            if (!row) ms = @min(ms, v);
        }
        if (cs.min_height) |v| {
            if (row) ms = @max(ms, v);
        }
        if (cs.max_height) |v| {
            if (row) ms = @min(ms, v);
        }

        const m = cs.margin;
        const measured_cross = if (row) sizes[i].h else sizes[i].w;
        const cross_avail_inner = @max(cross_avail - (if (row) m.vertical() else m.horizontal()), 0);
        const align_mode = cs.align_self orelse s.align_items;
        var cross_size: f32 = measured_cross;
        var cross_pos: f32 = 0;
        switch (align_mode) {
            .stretch => {
                // Stretch fills the cross axis only for content-sized boxes:
                // an explicit cross size (a 260px slider, a 420px form
                // column) wins, the way CSS flexbox treats a fixed width /
                // height. `cs` is the expansion's style, so a component
                // node's inner box is consulted too.
                const fixed_cross: ?f32 = if (row) cs.height else cs.width;
                cross_size = fixed_cross orelse cross_avail_inner;
                cross_pos = 0;
            },
            .flex_start => {},
            .center => cross_pos = (cross_avail_inner - measured_cross) / 2,
            .flex_end => cross_pos = cross_avail_inner - measured_cross,
        }

        if (row) {
            try arrange(c, lctx, n.layout.cx + pos + m.left, n.layout.cy + m.top + cross_pos, ms, cross_size);
            pos += ms + m.horizontal() + between;
        } else {
            try arrange(c, lctx, n.layout.cx + m.left + cross_pos, n.layout.cy + pos + m.top, cross_size, ms);
            pos += ms + m.vertical() + between;
        }
    }

    // Absolute children: pinned to the content box, out of the flex flow.
    // `left`+`top` anchor them, `right`/`bottom` either stretch the box
    // (when the opposite edge is also set) or anchor that side. Inside a
    // scroll container they move with the content, like flow children.
    try arrangeAbsoluteChildren(n, lctx, children, sizes, inner_w, inner_h);
}

fn arrangeAbsoluteChildren(
    n: *node.Node,
    lctx: LayoutContext,
    children: []const *node.Node,
    sizes: []const Size,
    inner_w: f32,
    inner_h: f32,
) anyerror!void {
    const s = n.style;
    const row = s.direction == .row;
    for (children, 0..) |c, i| {
        const cs = nodeStyle(c);
        if (cs.position != .absolute) continue;

        var cw = sizes[i].w;
        var ch = sizes[i].h;
        var ax = n.layout.cx;
        var ay = n.layout.cy;

        if (cs.left) |l| ax += l;
        if (cs.top) |t| ay += t;
        if (cs.right) |r| {
            if (cs.left != null) {
                if (cs.width == null) cw = @max(inner_w - cs.left.? - r, 0);
            } else {
                ax += inner_w - r - cw;
            }
        }
        if (cs.bottom) |b| {
            if (cs.top != null) {
                if (cs.height == null) ch = @max(inner_h - cs.top.? - b, 0);
            } else {
                ay += inner_h - b - ch;
            }
        }
        if (s.scroll != null) {
            if (n.scroll) |*st| {
                if (row) ax -= st.offset else ay -= st.offset;
            }
        }
        const clamped = clampSize(cs, cw, ch);
        try arrange(c, lctx, ax, ay, clamped.w, clamped.h);
    }
}

/// Place a wrapped row's flow children line by line. Each line gets its own
/// justify-content and cross alignment; absolute children are left to
/// `arrangeAbsoluteChildren`.
fn arrangeWrapRow(
    n: *node.Node,
    lctx: LayoutContext,
    children: []const *node.Node,
    sizes: []const Size,
    inner_w: f32,
) anyerror!void {
    const s = n.style;
    const gap = s.gap;
    var line_start: usize = 0;
    var line_y = n.layout.cy;
    while (line_start < children.len) {
        var line_end = line_start;
        var line_w: f32 = 0;
        var line_h: f32 = 0;
        var line_count: usize = 0;
        while (line_end < children.len) {
            const cs = nodeStyle(children[line_end]);
            if (cs.position == .absolute) {
                line_end += 1;
                continue;
            }
            const cw = sizes[line_end].w + cs.margin.horizontal();
            if (line_count > 0 and line_w + gap + cw > inner_w) break;
            line_w += (if (line_count > 0) gap else 0) + cw;
            line_h = @max(line_h, sizes[line_end].h + cs.margin.vertical());
            line_count += 1;
            line_end += 1;
        }
        if (line_count == 0) {
            line_start = line_end + 1;
            continue;
        }

        const free = @max(inner_w - line_w, 0);
        var pos = n.layout.cx;
        var between = gap;
        switch (s.justify_content) {
            .flex_start => {},
            .center => pos += free / 2,
            .flex_end => pos += free,
            .space_between => {
                if (line_count > 1) {
                    between = gap + free / @as(f32, @floatFromInt(line_count - 1));
                }
            },
            .space_evenly => {
                const even = free / @as(f32, @floatFromInt(line_count + 1));
                pos += even;
                between = gap + even;
            },
        }

        var j = line_start;
        while (j < line_end) : (j += 1) {
            const cs = nodeStyle(children[j]);
            if (cs.position == .absolute) continue;
            var cw = sizes[j].w;
            var ch = sizes[j].h;
            if (cs.min_width) |v| cw = @max(cw, v);
            if (cs.max_width) |v| cw = @min(cw, v);
            if (cs.min_height) |v| ch = @max(ch, v);
            if (cs.max_height) |v| ch = @min(ch, v);

            const m = cs.margin;
            const line_cross = @max(line_h - m.vertical(), 0);
            const align_mode = cs.align_self orelse s.align_items;
            var cross_size = ch;
            var cross_pos: f32 = 0;
            switch (align_mode) {
                .stretch => cross_size = line_cross,
                .flex_start => {},
                .center => cross_pos = (line_cross - ch) / 2,
                .flex_end => cross_pos = line_cross - ch,
            }
            try arrange(children[j], lctx, pos + m.left, line_y + m.top + cross_pos, cw, cross_size);
            pos += cw + m.horizontal() + between;
        }
        line_y += line_h + gap;
        line_start = line_end;
    }
}
