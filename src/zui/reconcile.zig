//! Element-tree reconciliation.
//!
//! Every frame the application builds a fresh, immutable `element.Element`
//! tree in a per-frame arena. `reconcile` walks that tree and mirrors it into
//! a long-lived `node.Node` tree: matching nodes (by kind + key) are updated
//! in place so that their hook state and Skia caches (paragraphs, images)
//! survive, and unmatched nodes are destroyed.
//!
//! This is dioxus's virtual DOM diffing, pared down to what a retained-mode
//! UI needs. It lives in its own module to keep the `element -> node ->
//! context` import graph acyclic.

const std = @import("std");
const element = @import("element.zig");
const node = @import("node.zig");
const context = @import("context.zig");
const window_mod = @import("window.zig");

/// Stand-in for propless components; the wrapper never dereferences it.
var null_props_dummy: u8 = 0;

/// Update `existing` (or create a node) so that it represents `el`.
///
/// `alpha` is the accumulated subtree opacity the element paints with
/// (every ancestor's `Style.opacity`, multiplied); reconcile combines it
/// with the element's own and stores it on the node for paint.
pub fn reconcile(
    allocator: std.mem.Allocator,
    arena: std.mem.Allocator,
    existing: ?*node.Node,
    el: element.Element,
    win: ?*window_mod.Window,
    alpha: f32,
) error{OutOfMemory}!*node.Node {
    const n = existing orelse blk: {
        const created = try allocator.create(node.Node);
        created.* = .{
            .allocator = allocator,
            .kind = kindOf(el),
        };
        try created.setKey(elKey(el));
        break :blk created;
    };
    if (existing != null) {
        try n.setKey(elKey(el));
    }
    try apply(n, el, arena, win, alpha);
    return n;
}

/// Which node kind an element produces.
fn kindOf(el: element.Element) node.Kind {
    return switch (el) {
        .rect => .rect,
        .text => .text,
        .image => .image,
        .shape => .shape,
        .component => .component,
        .none => .rect,
    };
}

fn elKey(el: element.Element) ?[]const u8 {
    return switch (el) {
        .rect => |r| r.key,
        .shape => |s| s.key,
        .component => |c| c.key,
        else => null,
    };
}

/// Does `n` match the given element (same kind and key)?
fn matches(n: node.Node, el: element.Element) bool {
    return n.kind == kindOf(el) and
        std.mem.eql(u8, n.key orelse "", elKey(el) orelse "");
}

/// Update a node so it describes `el`. `alpha` is the inherited subtree
/// opacity; the node stores the combination with its own `style.opacity`.
fn apply(n: *node.Node, el: element.Element, arena: std.mem.Allocator, win: ?*window_mod.Window, alpha: f32) !void {
    n.alpha = std.math.clamp(alpha * std.math.clamp(elOpacity(el), 0, 1), 0, 1);
    switch (el) {
        .rect => |r| {
            n.image_data = null;
            n.style = r.style;
            n.onclick = r.onclick;
            n.ondblclick = r.ondblclick;
            n.onmousedown = r.onmousedown;
            n.onmouseup = r.onmouseup;
            n.onmousemove = r.onmousemove;
            n.onmouseenter = r.onmouseenter;
            n.onmouseleave = r.onmouseleave;
            n.oncontextmenu = r.oncontextmenu;
            n.onwheel = r.onwheel;
            n.onkeydown = r.onkeydown;
            n.onkeyup = r.onkeyup;
            n.onchar = r.onchar;
            n.cursor = r.cursor;
            n.focusable = r.focusable;
            n.focus_sticky = r.focus_sticky;
            n.ime_anchor = r.ime_anchor;
            n.autofocus = r.autofocus;
            n.autofocus_force = r.autofocus_force;
            try applyScroll(n, r.style.scroll);
            try n.setText(null);
            try n.setImageSignature(0);
            try n.setShapeOps(null);
            try reconcileChildren(n, r.children, arena, win, n.alpha);
        },
        .text => |t| {
            n.image_data = null;
            n.style = t.style;
            inheritTextInteraction(n, &n.style);
            // Mouse events, same dispatch paths as a rect's.
            n.onclick = t.onclick;
            n.ondblclick = t.ondblclick;
            n.onmousedown = t.onmousedown;
            n.onmouseup = t.onmouseup;
            n.onmousemove = t.onmousemove;
            n.onmouseenter = t.onmouseenter;
            n.onmouseleave = t.onmouseleave;
            n.oncontextmenu = t.oncontextmenu;
            n.onwheel = null;
            n.onkeydown = null;
            n.onkeyup = null;
            n.onchar = null;
            n.cursor = t.cursor;
            n.focusable = false;
            n.focus_sticky = false;
            n.ime_anchor = false;
            n.autofocus = false;
            n.autofocus_force = false;
            try applyScroll(n, null);
            try n.setText(t.content);
            try n.setImageSignature(0);
            try n.setShapeOps(null);
            try reconcileChildren(n, &.{}, arena, win, n.alpha);
        },
        .image => |im| {
            n.style = im.style;
            n.onclick = im.onclick;
            n.ondblclick = im.ondblclick;
            n.onmousedown = im.onmousedown;
            n.onmouseup = im.onmouseup;
            n.onmousemove = im.onmousemove;
            n.onmouseenter = im.onmouseenter;
            n.onmouseleave = im.onmouseleave;
            n.oncontextmenu = im.oncontextmenu;
            n.onwheel = null;
            n.onkeydown = null;
            n.onkeyup = null;
            n.onchar = null;
            n.cursor = im.cursor;
            n.focusable = false;
            n.focus_sticky = false;
            n.ime_anchor = false;
            n.autofocus = false;
            n.autofocus_force = false;
            try applyScroll(n, null);
            try n.setText(null);
            try n.setImageSignature(signatureImage(im));
            n.image_data = im.data;
            n.image_fit = im.fit;
            try n.setShapeOps(null);
            try reconcileChildren(n, &.{}, arena, win, n.alpha);
        },
        .shape => |s| {
            n.image_data = null;
            n.style = s.style;
            n.onclick = s.onclick;
            n.ondblclick = s.ondblclick;
            n.onmousedown = s.onmousedown;
            n.onmouseup = s.onmouseup;
            n.onmousemove = s.onmousemove;
            n.onmouseenter = s.onmouseenter;
            n.onmouseleave = s.onmouseleave;
            n.oncontextmenu = s.oncontextmenu;
            n.onwheel = null;
            n.onkeydown = null;
            n.onkeyup = null;
            n.onchar = null;
            n.cursor = s.cursor;
            n.focusable = false;
            n.focus_sticky = false;
            n.ime_anchor = false;
            n.autofocus = false;
            n.autofocus_force = false;
            try applyScroll(n, null);
            try n.setText(null);
            try n.setImageSignature(0);
            try n.setShapeOps(s.ops);
            n.shape_fill = s.fill;
            n.shape_stroke_width = s.stroke_width;
            n.shape_view = s.view;
            n.shape_angle = s.angle;
            try reconcileChildren(n, &.{}, arena, win, n.alpha);
        },
        .component => |comp| {
            var ctx = context.Context{
                .arena = arena,
                .node = n,
                .props = comp.props,
                .window = win,
            };
            const child_el = comp.render(
                @as(*anyopaque, @ptrCast(&ctx)),
                comp.props orelse @as(*anyopaque, @ptrCast(&null_props_dummy)),
            );
            if (child_el == .none) {
                // "Render nothing": drop the whole expansion, so no stale
                // geometry or paint state from the previous frame lurks in
                // the tree (a phantom box would swallow hits and paint).
                if (n.child) |c| {
                    c.destroy();
                    n.child = null;
                }
            } else {
                const child = try reconcile(n.allocator, arena, n.child, child_el, win, n.alpha);
                child.parent = n;
                n.child = child;
            }
            // A component renders exactly one element; drop any stale children.
            for (n.children.items) |c| c.destroy();
            n.children.clearRetainingCapacity();
        },
        .none => {
            n.onclick = null;
            n.ondblclick = null;
            n.onmousedown = null;
            n.onmouseup = null;
            n.onmousemove = null;
            n.onmouseenter = null;
            n.onmouseleave = null;
            n.oncontextmenu = null;
            n.onwheel = null;
            n.onkeydown = null;
            n.onkeyup = null;
            n.onchar = null;
            n.cursor = null;
            n.focusable = false;
            n.focus_sticky = false;
            n.ime_anchor = false;
            n.autofocus = false;
            n.autofocus_force = false;
            try applyScroll(n, null);
            try n.setText(null);
            try n.setImageSignature(0);
            try n.setShapeOps(null);
            try reconcileChildren(n, &.{}, arena, win, n.alpha);
        },
    }
}

/// The element's own opacity (its contribution to the subtree multiplier).
fn elOpacity(el: element.Element) f32 {
    return switch (el) {
        .rect => |r| r.style.opacity,
        .text => |t| t.style.opacity,
        .image => |im| im.style.opacity,
        .shape => |s| s.style.opacity,
        else => 1,
    };
}

/// Mirror the declarative scroll spec into the retained scroll state. The
/// offset itself is runtime state and is never touched here.
fn applyScroll(n: *node.Node, spec: ?element.Scroll) !void {
    if (spec) |s| {
        if (n.scroll == null) n.scroll = .{};
        n.scroll.?.spec = s;
    } else {
        n.scroll = null;
    }
}

/// Reconcile a list of child elements, reusing matching old nodes.
fn reconcileChildren(n: *node.Node, children: []const element.Element, arena: std.mem.Allocator, win: ?*window_mod.Window, alpha: f32) !void {
    const alloc = n.allocator;
    const old_items = n.children.items;
    var taken = try alloc.alloc(bool, old_items.len);
    defer alloc.free(taken);
    @memset(taken, false);

    var new_list: std.ArrayList(*node.Node) = .empty;
    errdefer new_list.deinit(alloc);

    for (children) |child_el| {
        if (child_el == .none) continue;
        var match: ?*node.Node = null;
        for (old_items, 0..) |old_node, i| {
            if (taken[i]) continue;
            if (matches(old_node.*, child_el)) {
                taken[i] = true;
                match = old_node;
                break;
            }
        }
        const reconciled = try reconcile(alloc, arena, match, child_el, win, alpha);
        try new_list.append(alloc, reconciled);
    }

    for (old_items, 0..) |old_node, i| {
        if (!taken[i]) old_node.destroy();
    }
    for (new_list.items) |child| child.parent = n;
    n.children.deinit(alloc);
    n.children = new_list;
}

/// The state override a node currently paints with (pressed wins over
/// focused, which wins over hovered - like `paint.resolvedStyle`).
fn stateInteraction(n: *node.Node) ?element.InteractionStyle {
    if (n.active) if (n.style.active) |a| return a;
    if (n.focused) if (n.style.focus) |f| return f;
    if (n.hovered) if (n.style.hover) |h| return h;
    return null;
}

/// Interaction styles cascade to the text inside, the way CSS `:hover {
/// color }` reaches a child label: a hovered / focused / pressed ancestor's
/// `color` and `underline` apply to the text node (the nearest ancestor
/// that sets a field wins). The flags are the previous frame's - hover
/// updates run after reconciliation - which matches what is on screen.
fn inheritTextInteraction(n: *node.Node, style: *element.Style) void {
    var want_color = true;
    var want_underline = true;
    var cur = n.parent;
    while (cur) |p| : (cur = p.parent) {
        if (stateInteraction(p)) |ov| {
            if (want_color) if (ov.color) |c| {
                style.color = c;
                want_color = false;
            };
            if (want_underline) if (ov.underline) |u| {
                style.underline = u;
                want_underline = false;
            };
        }
        if (!want_color and !want_underline) break;
    }
}

fn signatureImage(im: element.Image) u64 {
    var h: u64 = 0xcbf29ce484222325;
    for (im.data) |b| {
        h ^= b;
        h *%= 0x100000001b3;
    }
    if (im.path) |p| {
        for (p) |b| {
            h ^= b;
            h *%= 0x100000001b3;
        }
    }
    return h;
}
