//! The DOM-style event dispatcher, modeled on the browser's event model.
//!
//! Every dispatched event travels two rounds through the retained node tree,
//! exactly like a browser event through the DOM:
//!
//!   1. **capture** - root down to the target; only listeners registered
//!      with `capture = true` run.
//!   2. **bubble** - target back up to the root; listeners with
//!      `capture = false` (the default) run.
//!
//! The target itself sees its capture listener before its bubble listener.
//! A handler can call `ev.stopPropagation()` to stop the event from reaching
//! any other node, `ev.stopImmediatePropagation()` to stop everything after
//! the current handler, or `ev.preventDefault()` to let the event propagate
//! but suppress the framework's default action (wheel scrolling, character
//! insertion, the Escape-close default, ...). `app.zig` runs the default
//! actions after the dispatch returns, keyed on `default_prevented`.
//!
//! A `start` node of null (or one that reconciliation pruned) dispatches to
//! the root alone: the equivalent of `window.addEventListener`, letting the
//! app observe events with no specific target.

const std = @import("std");
const node = @import("node.zig");
const element = @import("element.zig");
const events = @import("events.zig");

/// Maximum depth of a dispatch chain (root ... target), mirroring the hover
/// chain cap in `app.zig`.
pub const chain_cap = 64;

/// Build the chain from `root` down to `start` (inclusive), root first.
/// Returns the length; 0 means `start` is null or unreachable from `root`
/// (a stale pointer after reconciliation) and the caller should dispatch to
/// the root alone.
fn buildChain(root: *node.Node, start: ?*node.Node, out: *[chain_cap]?*node.Node) usize {
    const target = start orelse return 0;
    // Fill target-first, then reverse into root-first order.
    var len: usize = 0;
    var current: ?*node.Node = target;
    while (current) |n| {
        if (len >= out.len) return 0; // deeper than the buffer: unusable
        out[len] = n;
        len += 1;
        if (n == root) break;
        current = n.parent;
    } else {
        // Walked past the root without reaching it: stale pointer.
        return 0;
    }
    std.mem.reverse(?*node.Node, out[0..len]);
    return len;
}

/// Dispatch `ev` for the handler field `field` (e.g. "onmousedown") along
/// the chain root->`start`, capture first then bubble. Handlers receive the
/// phase in `ev.phase` and can stop the run through the event's control
/// methods.
pub fn dispatchEvent(
    comptime Ev: type,
    comptime field: []const u8,
    root: *node.Node,
    start: ?*node.Node,
    ev: *Ev,
) void {
    const Listener = element.Listener(Ev);
    var buf: [chain_cap]?*node.Node = undefined;
    var len = buildChain(root, start, &buf);
    if (len == 0) {
        buf[0] = root;
        len = 1;
    }

    // ---- capture phase (root -> target, capture listeners only) --------
    ev.phase = .capturing;
    var i: usize = 0;
    while (i < len) : (i += 1) {
        const n = buf[i].?;
        if (@field(n, field)) |h| {
            const listener: Listener = h;
            if (listener.capture) {
                listener.func(listener.data, ev);
                if (ev.immediate_stopped or ev.propagation_stopped) return;
            }
        }
    }

    // ---- bubble phase (target -> root, bubble listeners only) ----------
    ev.phase = .bubbling;
    i = len;
    while (i > 0) {
        i -= 1;
        const n = buf[i].?;
        if (@field(n, field)) |h| {
            const listener: Listener = h;
            if (!listener.capture) {
                listener.func(listener.data, ev);
                if (ev.immediate_stopped or ev.propagation_stopped) return;
            }
        }
    }
}

/// Dispatch one of the mouse events (`"onmousedown"`, `"onmouseup"`,
/// `"onmousemove"`, `"onclick"`, `"ondblclick"`, `"oncontextmenu"`).
pub fn dispatchMouse(
    comptime field: []const u8,
    root: *node.Node,
    start: ?*node.Node,
    ev: *events.MouseEvent,
) void {
    dispatchEvent(events.MouseEvent, field, root, start, ev);
}

pub fn dispatchKey(
    comptime field: []const u8,
    root: *node.Node,
    start: ?*node.Node,
    ev: *events.KeyEvent,
) void {
    dispatchEvent(events.KeyEvent, field, root, start, ev);
}

pub fn dispatchWheel(
    root: *node.Node,
    start: ?*node.Node,
    ev: *events.WheelEvent,
) void {
    dispatchEvent(events.WheelEvent, "onwheel", root, start, ev);
}

pub fn dispatchChar(
    root: *node.Node,
    start: ?*node.Node,
    ev: *events.CharEvent,
) void {
    dispatchEvent(events.CharEvent, "onchar", root, start, ev);
}

/// Find the deepest node in the hit chain of `start` that carries an
/// `onmousedown` listener: the implicit pointer-capture target for the
/// whole press/drag/release gesture (the replacement for the old
/// `onmouse` capture). Null when no listener is in the chain, in which
/// case moves and ups dispatch against the node under the cursor.
pub fn findPointerCapture(root: *node.Node, start: ?*node.Node) ?*node.Node {
    const target = start orelse return null;
    var current: ?*node.Node = target;
    while (current) |n| {
        if (n.onmousedown != null) return n;
        if (n == root) return null;
        current = n.parent;
    }
    return null;
}

/// The deepest common ancestor of two nodes (inclusive): where a `click`
/// dispatches when the press and the release landed on different nodes
/// (Chrome synthesizes the click on the nearest common *inclusive*
/// ancestor). Null when the nodes share nothing under `root`.
pub fn commonAncestor(root: *node.Node, a: ?*node.Node, b: ?*node.Node) ?*node.Node {
    const ca = a orelse return b;
    const cb = b orelse return ca;
    if (contains(root, ca) == false or contains(root, cb) == false) return null;
    var i: ?*node.Node = ca;
    while (i) |n| : (i = n.parent) {
        var j: ?*node.Node = cb;
        while (j) |m| : (j = m.parent) {
            if (n == m) return n;
            if (m == root) break;
        }
        if (n == root) break;
    }
    return null;
}

/// Is `target` still reachable from `root`? Retained nodes are reused across
/// frames but may be pruned when the tree reshapes, so a focus, hover or
/// press pointer found in an earlier frame can go stale.
pub fn contains(root: *node.Node, target: *node.Node) bool {
    if (root == target) return true;
    if (root.child) |c| {
        if (contains(c, target)) return true;
    }
    for (root.children.items) |c| {
        if (contains(c, target)) return true;
    }
    return false;
}

/// Find the deepest node whose box contains `(x, y)`, preferring later
/// siblings (which paint on top). Moved here from `app.zig` when the
/// dispatcher took over event delivery; `app.zig` re-exports it.
pub fn hitTest(n: *node.Node, x: f32, y: f32) ?*node.Node {
    const b = n.bounds();
    const inside = !(x < b.left or x > b.right or y < b.top or y > b.bottom);
    if (!inside) {
        // Absolutely positioned children (popovers, menus, tooltips, modal
        // layers) are laid out outside their host box and stay interactive
        // there, so a box they hang from is not skipped just because the
        // point is outside it.
        switch (n.kind) {
            .component => {
                if (n.child) |c| {
                    if (hitTest(c, x, y)) |hit| return hit;
                }
            },
            .rect => {
                const kids = n.children.items;
                var i = kids.len;
                while (i > 0) {
                    i -= 1;
                    // Flow content is confined to this box by the layout;
                    // only component subtrees and absolutely positioned
                    // layers can reach beyond it.
                    if (kids[i].kind == .component or kids[i].style.position == .absolute) {
                        if (hitTest(kids[i], x, y)) |hit| return hit;
                    }
                }
            },
            else => {},
        }
        return null;
    }

    switch (n.kind) {
        .component => {
            if (n.child) |c| {
                if (hitTest(c, x, y)) |hit| return hit;
            }
        },
        .rect => {
            const kids = n.children.items;
            var i = kids.len;
            while (i > 0) {
                i -= 1;
                // Scroll containers and overflow:hidden boxes clip their
                // children: content laid out outside the viewport is painted
                // (and must stay) invisible, so it is not interactive
                // either. The data grid's absolutely-positioned body content
                // depends on this (a scrolled-out row must not steal a
                // header click).
                if (n.scroll != null or n.style.overflow == .hidden) {
                    const cb = n.bounds();
                    const kb = kids[i].bounds();
                    if (kb.right < cb.left or kb.left > cb.right or
                        kb.bottom < cb.top or kb.top > cb.bottom) continue;
                }
                if (hitTest(kids[i], x, y)) |hit| return hit;
            }
        },
        .text, .image, .shape => {},
    }
    // Pointer-transparent boxes (the overlay layer) still hit-test their
    // children but never become the target themselves.
    if (!n.style.pointer_events) return null;
    return n;
}
