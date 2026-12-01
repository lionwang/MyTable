//! Unit tests for the layout engine and the reconciler.
//!
//! These run without a window (`zig build test`); only rect elements are used
//! so that no font collection / GPU context is needed.

const std = @import("std");
const zui = @import("root.zig");

const element = zui.element;
const node_mod = zui.node;
const reconcile = zui.reconcile;
const layout = zui.layout;
const context_mod = zui.context;
const tsf = zui.tsf;

const Allocator = std.mem.Allocator;

/// Counter for the hook test (cannot be a captured local).
var hook_render_count: i32 = 0;

/// A font collection that is never dereferenced: rect-only trees never shape
/// text, so a zeroed sentinel is enough.
fn dummyFontCollection() zui.skia.FontCollection {
    return .{ .handle = undefined };
}

fn freshRoot(alloc: Allocator) !*node_mod.Node {
    const root = try alloc.create(node_mod.Node);
    root.* = .{ .allocator = alloc, .kind = .rect };
    return root;
}

/// Reconcile `el` into `root` and lay it out in a `width` x `height` box.
fn render(root: *node_mod.Node, alloc: Allocator, el: element.Element, width: f32, height: f32) !void {
    var frame_arena = std.heap.ArenaAllocator.init(alloc);
    defer frame_arena.deinit();
    _ = try reconcile.reconcile(alloc, frame_arena.allocator(), root, el, null, 1);
    try layout.layout(root, .{
        .font_collection = dummyFontCollection(),
        .arena = frame_arena.allocator(),
    }, width, height);
}

test "column stacks children along the vertical axis" {
    const alloc = std.testing.allocator;

    const tree = element.Element{ .rect = .{
        .style = .{ .direction = .column, .padding = .all(5), .gap = 10 },
        .children = &.{
            .{ .rect = .{ .style = .{ .width = 30, .height = 20 } } },
            .{ .rect = .{ .style = .{ .width = 30, .height = 40 } } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 200, 200);

    // height = 20 + 40 + gap 10 + padding 10 = 80, width = 30 + padding 10 = 40
    try std.testing.expectApproxEqAbs(@as(f32, 40), root.layout.w, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 80), root.layout.h, 0.01);

    const kids = root.children.items;
    try std.testing.expectEqual(@as(usize, 2), kids.len);
    try std.testing.expectApproxEqAbs(@as(f32, 5), kids[0].layout.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 5), kids[0].layout.y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 35), kids[1].layout.y, 0.01);
}

test "row lays children out horizontally" {
    const alloc = std.testing.allocator;

    const tree = element.Element{ .rect = .{
        .style = .{ .direction = .row, .gap = 10 },
        .children = &.{
            .{ .rect = .{ .style = .{ .width = 20, .height = 30 } } },
            .{ .rect = .{ .style = .{ .width = 50, .height = 30 } } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 200, 200);

    try std.testing.expectApproxEqAbs(@as(f32, 80), root.layout.w, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 30), root.layout.h, 0.01);

    const kids = root.children.items;
    try std.testing.expectApproxEqAbs(@as(f32, 0), kids[0].layout.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 30), kids[1].layout.x, 0.01);
}

test "flex_grow distributes free space" {
    const alloc = std.testing.allocator;

    const tree = element.Element{ .rect = .{
        .style = .{ .direction = .row, .width = 100, .height = 10 },
        .children = &.{
            .{ .rect = .{ .style = .{ .width = 20, .flex_grow = 1 } } },
            .{ .rect = .{ .style = .{ .width = 20, .flex_grow = 3 } } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 200, 200);

    const kids = root.children.items;
    // 60 free px split 1:3 -> 15 and 45.
    try std.testing.expectApproxEqAbs(@as(f32, 35), kids[0].layout.w, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 65), kids[1].layout.w, 0.01);
}

test "border offsets the content box" {
    const alloc = std.testing.allocator;

    const tree = element.Element{ .rect = .{
        .style = .{ .padding = .all(4), .border = .all(2), .width = 30, .height = 30 },
        .children = &.{
            .{ .rect = .{ .style = .{ .width = 10, .height = 10 } } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 200, 200);

    // Content origin = padding(4) + border(2) = 6.
    try std.testing.expectApproxEqAbs(@as(f32, 6), root.layout.cx, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 6), root.layout.cy, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 6), root.children.items[0].layout.x, 0.01);
}

test "justify_content center centers a row" {
    const alloc = std.testing.allocator;

    const tree = element.Element{ .rect = .{
        .style = .{ .direction = .row, .width = 100, .height = 10, .justify_content = .center },
        .children = &.{
            .{ .rect = .{ .style = .{ .width = 20, .height = 10 } } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 200, 200);

    // 80 free px -> the child starts at 40.
    try std.testing.expectApproxEqAbs(@as(f32, 40), root.children.items[0].layout.x, 0.01);
}

test "absolute children pin to the content box and stay out of the flow" {
    const alloc = std.testing.allocator;

    const tree = element.Element{ .rect = .{
        .style = .{ .direction = .column, .width = 100, .height = 100, .padding = .all(10), .align_items = .flex_start },
        .children = &.{
            .{ .rect = .{ .style = .{ .width = 20, .height = 20 } } },
            .{ .rect = .{ .style = .{
                .position = .absolute,
                .left = 5,
                .top = 15,
                .width = 30,
                .height = 8,
            } } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 200, 200);

    const kids = root.children.items;
    try std.testing.expectEqual(@as(usize, 2), kids.len);
    // The flow child sits at the content origin and is unaffected by the
    // absolute one (no gap, no shared free space).
    try std.testing.expectApproxEqAbs(@as(f32, 10), kids[0].layout.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 10), kids[0].layout.y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 20), kids[0].layout.w, 0.01);

    // The absolute child is pinned relative to the content origin (10,10).
    try std.testing.expectApproxEqAbs(@as(f32, 15), kids[1].layout.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 25), kids[1].layout.y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 30), kids[1].layout.w, 0.01);
}

test "left + right stretches an absolute child to the content box" {
    const alloc = std.testing.allocator;

    const tree = element.Element{ .rect = .{
        .style = .{ .direction = .column, .width = 100, .height = 100 },
        .children = &.{
            .{ .rect = .{ .style = .{ .position = .absolute, .left = 10, .right = 20, .top = 4, .bottom = 6 } } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 200, 200);

    const abs = root.children.items[0];
    try std.testing.expectApproxEqAbs(@as(f32, 10), abs.layout.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 100 - 10 - 20), abs.layout.w, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 100 - 4 - 6), abs.layout.h, 0.01);
}

test "hook state survives reconciliation" {
    const alloc = std.testing.allocator;

    const S = struct {
        fn render(ctx: *context_mod.Context) element.Element {
            var count = ctx.useState(i32, 100);
            hook_render_count += 1;
            if (hook_render_count == 1) {
                count.set(42);
            }
            return .{ .rect = .{ .style = .{ .width = 1, .height = 1 } } };
        }
    };

    const root = try freshRoot(alloc);
    defer root.destroy();

    // Two "frames": each one builds a fresh element tree and reconciles it.
    for (0..2) |_| {
        var frame_arena = std.heap.ArenaAllocator.init(alloc);
        defer frame_arena.deinit();
        const el = context_mod.makeComponent("counter", S.render);
        _ = try reconcile.reconcile(alloc, frame_arena.allocator(), root, el, null, 1);
    }

    // The component node expanded into its rect child.
    try std.testing.expect(root.child != null);
    // The hook slot must hold the value written during the first frame.
    const slot: *i32 = @as(*i32, @ptrCast(@alignCast(root.hooks.items[0].ptr)));
    try std.testing.expectEqual(@as(i32, 42), slot.*);
}
test "reconcile: a text node keeps its mouse events" {
    const alloc = std.testing.allocator;
    const tree = element.Element{ .rect = .{
        .children = &.{.{ .text = .{
            .style = .{},
            .content = "clickable",
            .onclick = .{ .func = noopMouseHandler, .data = @ptrCast(&hook_render_count) },
            .onmouseenter = .{ .func = noopHandler, .data = @ptrCast(&hook_render_count) },
            .cursor = .hand,
        } }},
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    // Reconcile only: the text node shapes glyphs at layout/paint time,
    // which needs a real font collection these tests do not have.
    var frame_arena = std.heap.ArenaAllocator.init(alloc);
    defer frame_arena.deinit();
    _ = try reconcile.reconcile(alloc, frame_arena.allocator(), root, tree, null, 1);

    const text = root.children.items[0];
    try std.testing.expect(text.kind == .text);
    try std.testing.expect(text.onclick != null);
    try std.testing.expect(text.onmouseenter != null);
    try std.testing.expect(text.onmouseleave == null);
    try std.testing.expect(text.cursor == .hand);
}

test "reconcile: the ime_anchor marker reaches the node" {
    const alloc = std.testing.allocator;
    const tree = element.Element{ .rect = .{
        .children = &.{
            .{ .rect = .{ .style = .{} } },
            .{ .rect = .{
                .style = .{ .position = .absolute, .left = 12, .top = 16 },
                .ime_anchor = true,
            } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    var frame_arena = std.heap.ArenaAllocator.init(alloc);
    defer frame_arena.deinit();
    _ = try reconcile.reconcile(alloc, frame_arena.allocator(), root, tree, null, 1);

    // The marker node carries the flag at its laid-out spot; the sibling
    // (a plain rect) does not.
    const marker = root.children.items[1];
    try std.testing.expect(marker.ime_anchor);
    try std.testing.expect(!root.children.items[0].ime_anchor);
}

test "reconcile: opacity multiplies down the subtree" {
    const alloc = std.testing.allocator;
    const tree = element.Element{ .rect = .{
        .style = .{ .opacity = 0.5 },
        .children = &.{
            .{ .rect = .{ .style = .{ .opacity = 0.5 } } },
            .{ .rect = .{ .style = .{} } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 200, 200);

    try std.testing.expectApproxEqAbs(@as(f32, 0.5), root.alpha, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), root.children.items[0].alpha, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), root.children.items[1].alpha, 0.001);
}

test "element: withAlphaF scales only the alpha channel" {
    try std.testing.expectEqual(@as(u32, 0xFF3366AA), element.withAlphaF(0xFF3366AA, 1));
    try std.testing.expectEqual(@as(u32, 0x003366AA), element.withAlphaF(0xFF3366AA, 0));
    try std.testing.expectEqual(@as(u32, 0x803366AA), element.withAlphaF(0xFF3366AA, 0.502));
    try std.testing.expectEqual(@as(u32, 0x403366AA), element.withAlphaF(0x803366AA, 0.5));
}

test "tsf: the bridge exposes no explicit thread-focus handover" {
    // The window proc's WM_SETFOCUS used to call ITfThreadMgr::SetFocus
    // itself, which crashes inside MSCTF after the window is minimized and
    // restored. The focus routing now lives entirely in `tsf.activate`'s
    // ITfThreadMgr::AssociateFocus binding (TSF itself routes the thread
    // focus to the bound document whenever the window is activated), so a
    // `focus`/`requestFocus`/`applyPendingFocus` entry point must not come
    // back - see the note in window.imeProc before re-adding one.
    try std.testing.expect(!@hasDecl(tsf, "focus"));
    try std.testing.expect(!@hasDecl(tsf, "requestFocus"));
    try std.testing.expect(!@hasDecl(tsf, "applyPendingFocus"));
    try std.testing.expect(!@hasDecl(tsf, "cancelFocus"));
}

fn noopHandler(_: *anyopaque) void {}
fn noopMouseHandler(_: *anyopaque, _: *zui.events.MouseEvent) void {}

// ---------------------------------------------------------------------------
// The DOM-style dispatcher (dispatch.zig). The tests build small retained
// trees by hand - no reconciliation involved.
// ---------------------------------------------------------------------------

const dispatch_mod = zui.dispatch;
const node = zui.node;

/// A mutable log of handler runs, shared through a static pointer (Zig test
/// handlers have no closure over locals).
var dispatch_log: *std.ArrayList([]const u8) = undefined;
var dispatch_alloc: Allocator = undefined;

fn log(name: []const u8) void {
    dispatch_log.append(dispatch_alloc, name) catch unreachable;
}

/// Build a rect node without the element/reconcile machinery.
fn rectNode(alloc: Allocator) !*node.Node {
    const n = try alloc.create(node.Node);
    n.* = .{ .allocator = alloc, .kind = .rect };
    return n;
}

/// root -> a -> b chain with parents wired up.
fn chainTree(alloc: Allocator) !struct { root: *node.Node, a: *node.Node, b: *node.Node } {
    const root = try rectNode(alloc);
    errdefer root.destroy();
    const a = try rectNode(alloc);
    errdefer a.destroy();
    const b = try rectNode(alloc);
    errdefer b.destroy();
    try root.children.append(alloc, a);
    try a.children.append(alloc, b);
    a.parent = root;
    b.parent = a;
    return .{ .root = root, .a = a, .b = b };
}

test "dispatch: bubble runs deepest first, capture runs root first" {
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    var log_list: std.ArrayList([]const u8) = .empty;
    defer log_list.deinit(alloc);
    dispatch_log = &log_list;
    dispatch_alloc = alloc;

    const t = try chainTree(alloc);
    defer t.root.destroy();

    t.root.onmousedown = .{ .func = struct {
        fn f(_: *anyopaque, _: *zui.events.MouseEvent) void {
            log("root");
        }
    }.f, .data = t.root };
    t.b.onmousedown = .{ .func = struct {
        fn f(_: *anyopaque, _: *zui.events.MouseEvent) void {
            log("b");
        }
    }.f, .data = t.b };

    var ev = zui.events.MouseEvent{};
    dispatch_mod.dispatchMouse("onmousedown", t.root, t.b, &ev);
    // Bubble only (no capture listeners): b first, then root.
    try std.testing.expectEqual(@as(usize, 2), log_list.items.len);
    try std.testing.expectEqualStrings("b", log_list.items[0]);
    try std.testing.expectEqualStrings("root", log_list.items[1]);
    try std.testing.expectEqual(zui.events.Phase.bubbling, ev.phase);
}

test "dispatch: stopPropagation keeps deeper bubbles from running" {
    const alloc = std.testing.allocator;
    var log_list: std.ArrayList([]const u8) = .empty;
    defer log_list.deinit(alloc);
    dispatch_log = &log_list;
    dispatch_alloc = alloc;

    const t = try chainTree(alloc);
    defer t.root.destroy();

    t.b.onmousedown = .{ .func = struct {
        fn f(_: *anyopaque, ev: *zui.events.MouseEvent) void {
            log("b");
            ev.stopPropagation();
        }
    }.f, .data = t.b };
    t.a.onmousedown = .{ .func = struct {
        fn f(_: *anyopaque, _: *zui.events.MouseEvent) void {
            log("a");
        }
    }.f, .data = t.a };
    t.root.onmousedown = .{ .func = struct {
        fn f(_: *anyopaque, _: *zui.events.MouseEvent) void {
            log("root");
        }
    }.f, .data = t.root };

    var ev = zui.events.MouseEvent{};
    dispatch_mod.dispatchMouse("onmousedown", t.root, t.b, &ev);
    try std.testing.expectEqual(@as(usize, 1), log_list.items.len);
    try std.testing.expectEqualStrings("b", log_list.items[0]);
    try std.testing.expect(ev.propagation_stopped);
}

test "dispatch: capture listeners see the event before bubble ones" {
    const alloc = std.testing.allocator;
    var log_list: std.ArrayList([]const u8) = .empty;
    defer log_list.deinit(alloc);
    dispatch_log = &log_list;
    dispatch_alloc = alloc;

    const t = try chainTree(alloc);
    defer t.root.destroy();

    t.root.onmousedown = .{ .func = struct {
        fn f(_: *anyopaque, _: *zui.events.MouseEvent) void {
            log("root-capture");
        }
    }.f, .data = t.root, .capture = true };
    // The target carries one listener field per event; give the node a
    // capture listener and the middle node a bubble one.
    t.b.onmousedown = .{ .func = struct {
        fn f(_: *anyopaque, _: *zui.events.MouseEvent) void {
            log("b-capture");
        }
    }.f, .data = t.b, .capture = true };
    t.a.onmousedown = .{ .func = struct {
        fn f(_: *anyopaque, _: *zui.events.MouseEvent) void {
            log("a-bubble");
        }
    }.f, .data = t.a };

    var ev = zui.events.MouseEvent{};
    dispatch_mod.dispatchMouse("onmousedown", t.root, t.b, &ev);
    // Capture: root, then the target's capture listener. Bubble: a, then
    // back up (b already delivered its capture-phase listener).
    try std.testing.expectEqual(@as(usize, 3), log_list.items.len);
    try std.testing.expectEqualStrings("root-capture", log_list.items[0]);
    try std.testing.expectEqualStrings("b-capture", log_list.items[1]);
    try std.testing.expectEqualStrings("a-bubble", log_list.items[2]);
    try std.testing.expectEqual(zui.events.Phase.bubbling, ev.phase);
}

test "dispatch: a stale pointer dispatches to the root alone" {
    const alloc = std.testing.allocator;
    var log_list: std.ArrayList([]const u8) = .empty;
    defer log_list.deinit(alloc);
    dispatch_log = &log_list;
    dispatch_alloc = alloc;

    const t = try chainTree(alloc);
    defer t.root.destroy();

    t.root.onkeydown = .{ .func = struct {
        fn f(_: *anyopaque, _: *zui.events.KeyEvent) void {
            log("root-key");
        }
    }.f, .data = t.root };

    // `b2` is a node that is not part of the tree (pruned between frames).
    const b2 = try rectNode(alloc);
    defer b2.destroy();

    var ev = zui.events.KeyEvent{ .key = .escape };
    dispatch_mod.dispatchKey("onkeydown", t.root, b2, &ev);
    try std.testing.expectEqual(@as(usize, 1), log_list.items.len);
    try std.testing.expectEqualStrings("root-key", log_list.items[0]);
}

test "dispatch: preventDefault is visible to the app after the run" {
    const alloc = std.testing.allocator;
    const t = try chainTree(alloc);
    defer t.root.destroy();

    t.b.onwheel = .{ .func = struct {
        fn f(_: *anyopaque, ev: *zui.events.WheelEvent) void {
            ev.preventDefault();
        }
    }.f, .data = t.b };

    var ev = zui.events.WheelEvent{ .dy = 3 };
    dispatch_mod.dispatchWheel(t.root, t.b, &ev);
    try std.testing.expect(ev.default_prevented);
}

test "dispatch: commonAncestor finds the shared parent" {
    const alloc = std.testing.allocator;
    const t = try chainTree(alloc);
    defer t.root.destroy();
    // c1/c2 join the tree, so t.root.destroy() frees them - no own defers.
    const c1 = try rectNode(alloc);
    const c2 = try rectNode(alloc);
    try t.a.children.append(alloc, c1);
    try t.a.children.append(alloc, c2);
    c1.parent = t.a;
    c2.parent = t.a;

    try std.testing.expectEqual(t.a, dispatch_mod.commonAncestor(t.root, c1, c2).?);
    // The same node is its own common ancestor (inclusive).
    try std.testing.expectEqual(c1, dispatch_mod.commonAncestor(t.root, c1, c1).?);
    // Unrelated nodes: null.
    const stray = try rectNode(alloc);
    defer stray.destroy();
    try std.testing.expectEqual(@as(?*node.Node, null), dispatch_mod.commonAncestor(t.root, c1, stray));
}

test "dispatch: findPointerCapture takes the deepest mousedown listener" {
    const alloc = std.testing.allocator;
    const t = try chainTree(alloc);
    defer t.root.destroy();

    try std.testing.expectEqual(@as(?*node.Node, null), dispatch_mod.findPointerCapture(t.root, t.b));

    t.a.onmousedown = .{ .func = noopMouseHandler, .data = t.a };
    t.b.onmousedown = .{ .func = noopMouseHandler, .data = t.b };
    try std.testing.expectEqual(t.b, dispatch_mod.findPointerCapture(t.root, t.b).?);
}

test "row wrap packs children into lines" {
    const alloc = std.testing.allocator;
    const tree = element.Element{ .rect = .{
        .style = .{ .direction = .row, .wrap = true, .width = 150, .gap = 5 },
        .children = &.{
            .{ .rect = .{ .style = .{ .width = 60, .height = 20 } } },
            .{ .rect = .{ .style = .{ .width = 60, .height = 20 } } },
            .{ .rect = .{ .style = .{ .width = 60, .height = 20 } } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 300, 300);

    // Two lines: [60, 60] and [60]; height 20 + gap 5 + 20 = 45.
    try std.testing.expectApproxEqAbs(@as(f32, 45), root.layout.h, 0.01);
    const kids = root.children.items;
    try std.testing.expectApproxEqAbs(@as(f32, 0), kids[0].layout.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0), kids[0].layout.y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 65), kids[1].layout.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0), kids[1].layout.y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0), kids[2].layout.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 25), kids[2].layout.y, 0.01);
}

test "anchored absolute nodes track the anchor rect" {
    const alloc = std.testing.allocator;
    const tree = element.Element{ .rect = .{
        .style = .{ .width = 300, .height = 300, .direction = .column },
        .children = &.{
            .{ .rect = .{ .style = .{
                .position = .absolute,
                .left = 20,
                .top = 30,
                .width = 40,
                .height = 10,
                .anchor_key = "trigger",
            } } },
            .{ .rect = .{ .style = .{
                .position = .absolute,
                .width = 80,
                .height = 50,
                .anchor = "trigger",
                .anchor_side = .bottom,
                .anchor_align = .start,
                .anchor_offset = 4,
            } } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 300, 300);

    const panel = root.children.items[1];
    try std.testing.expectApproxEqAbs(@as(f32, 20), panel.layout.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 44), panel.layout.y, 0.01);
}

test "margins offset children and grow the container" {
    const alloc = std.testing.allocator;
    const tree = element.Element{ .rect = .{
        .style = .{ .direction = .row, .width = 200, .gap = 4 },
        .children = &.{
            .{ .rect = .{ .style = .{
                .width = 50,
                .height = 20,
                .margin = .{ .left = 10, .top = 5, .right = 6, .bottom = 7 },
            } } },
            .{ .rect = .{ .style = .{ .width = 50, .height = 20 } } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 300, 300);

    // The row's auto height includes the first child's vertical margins.
    try std.testing.expectApproxEqAbs(@as(f32, 32), root.layout.h, 0.01);
    const first = root.children.items[0];
    const second = root.children.items[1];
    try std.testing.expectApproxEqAbs(@as(f32, 10), first.layout.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 5), first.layout.y, 0.01);
    // 10 + 50 + 6 (right) + 4 (gap)
    try std.testing.expectApproxEqAbs(@as(f32, 70), second.layout.x, 0.01);
}

test "anchored overlays flip or clamp inside the viewport" {
    const alloc = std.testing.allocator;
    const tree = element.Element{ .rect = .{
        .style = .{ .width = 300, .height = 300 },
        .children = &.{
            // Near the bottom: a bottom panel would overflow -> flips top.
            .{ .rect = .{ .style = .{
                .position = .absolute,
                .left = 20,
                .top = 250,
                .width = 40,
                .height = 20,
                .anchor_key = "low",
            } } },
            .{ .rect = .{ .style = .{
                .position = .absolute,
                .width = 80,
                .height = 80,
                .anchor = "low",
                .anchor_side = .bottom,
                .anchor_align = .start,
                .anchor_offset = 4,
            } } },
            // Near the right with a too-wide panel: flipping left would
            // still overflow, so the final guard clamps it to x=0.
            .{ .rect = .{ .style = .{
                .position = .absolute,
                .left = 280,
                .top = 100,
                .width = 20,
                .height = 20,
                .anchor_key = "right",
            } } },
            .{ .rect = .{ .style = .{
                .position = .absolute,
                .width = 400,
                .height = 40,
                .anchor = "right",
                .anchor_side = .right,
                .anchor_align = .start,
                .anchor_offset = 4,
            } } },
        },
    } };

    const root = try freshRoot(alloc);
    defer root.destroy();
    try render(root, alloc, tree, 300, 300);

    const flipped = root.children.items[1];
    try std.testing.expectApproxEqAbs(@as(f32, 166), flipped.layout.y, 0.01);
    const clamped = root.children.items[3];
    try std.testing.expectApproxEqAbs(@as(f32, 0), clamped.layout.x, 0.01);
}

test "event queue coalesces consecutive pointer moves, wheel deltas and resizes" {
    const events = zui.events;
    var q = events.EventQueue.init(std.testing.allocator);
    defer q.deinit();

    q.push(.{ .cursor_move = .{ .x = 1, .y = 2 } });
    q.push(.{ .cursor_move = .{ .x = 3, .y = 4 } });
    q.push(.{ .scroll = .{ .x = 0, .y = 10 } });
    q.push(.{ .scroll = .{ .x = 0, .y = 20 } });
    q.push(.{ .resize = .{ .width = 100, .height = 200 } });
    q.push(.{ .resize = .{ .width = 300, .height = 400 } });
    q.push(.{ .cursor_move = .{ .x = 5, .y = 6 } });

    const got = q.drain();
    try std.testing.expectEqual(@as(usize, 4), got.len);
    try std.testing.expectEqual(@as(f32, 3), got[0].cursor_move.x);
    try std.testing.expectEqual(@as(f32, 4), got[0].cursor_move.y);
    try std.testing.expectEqual(@as(f32, 30), got[1].scroll.y);
    try std.testing.expectEqual(@as(u32, 300), got[2].resize.width);
    try std.testing.expectEqual(@as(u32, 400), got[2].resize.height);
    try std.testing.expectEqual(@as(f32, 5), got[3].cursor_move.x);
}

test "event queue keeps a move before a click and one after it" {
    const events = zui.events;
    var q = events.EventQueue.init(std.testing.allocator);
    defer q.deinit();

    q.push(.{ .cursor_move = .{ .x = 1, .y = 1 } });
    q.push(.{ .mouse_button = .{
        .button = .left,
        .action = .press,
        .mods = .{},
        .x = 1,
        .y = 1,
    } });
    q.push(.{ .cursor_move = .{ .x = 2, .y = 2 } });

    const got = q.drain();
    try std.testing.expectEqual(@as(usize, 3), got.len);
    try std.testing.expectEqual(events.Event.cursor_move, std.meta.activeTag(got[0]));
    try std.testing.expectEqual(events.Event.mouse_button, std.meta.activeTag(got[1]));
    try std.testing.expectEqual(events.Event.cursor_move, std.meta.activeTag(got[2]));
}
