//! The component registry: one dispatch point from a JSON node (the TSX
//! world) to the native components, plus the callback interface that lets
//! components below zsx talk back to their host without importing it.
//!
//! `zsx/bridge.zig` handles the framework built-ins (View / Text / Img /
//! Input) and delegates everything else here; `render` dispatches on the
//! node's `type` and returns null for types no component claims, so the
//! bridge can fall back to a plain rect.
//!
//! Interactive props cross the language boundary as handler ids (closures
//! cannot): the TSX runtime registers every `on*` function prop and puts
//! `{onClick: 17, ...}` on the node. Components turn ids into real zui
//! handlers through the `Sink`.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const basic = @import("basic.zig");
const icon_mod = @import("icon.zig");
const slider_mod = @import("slider.zig");
const canvas_mod = @import("canvas.zig");
const chart_mod = @import("chart.zig");
const split_mod = @import("split.zig");
const sql_editor = @import("sql_editor.zig");
const text_mod = @import("text.zig");
const selectable_text_mod = @import("selectable_text.zig");
const scroll_mod = @import("scroll.zig");
const table_mod = @import("table.zig");
const data_grid_mod = @import("data_grid.zig");
const ticker_mod = @import("ticker.zig");
const startup_hotkey_mod = @import("startup_hotkey.zig");
const form_mod = @import("form.zig");
const tree_mod = @import("tree.zig");
const tabs_mod = @import("tabs.zig");
const window_bar_mod = @import("window_bar.zig");
const otp_mod = @import("otp.zig");

/// The host callbacks a TSX-driven component may need. zsx's bridge builds
/// one over its `Host`; native apps pass a stub (their components are
/// driven directly, not through handler ids).
pub const Sink = struct {
    ctx: *anyopaque,
    /// Wrap a TSX handler id into a real zui handler (posts the id back to
    /// the engine thread on fire).
    handler: *const fn (*anyopaque, id: u32) element_mod.MouseListener,
    /// Deliver a field's new text to the TSX store (the `onInput` id).
    postText: *const fn (*anyopaque, id: u32, text: []const u8) void,
    /// Render a JSON `children` array into elements (the bridge's own
    /// recursive build - components compose children without knowing the
    /// bridge).
    children: *const fn (*anyopaque, ctx: *zui.Context, kids: std.json.Value) []const element_mod.Element,
    /// The per-revision arena the parsed tree lives in - for components
    /// that must edit the committed JSON (the form rewires its children
    /// submit handlers; the edit dies with the next revision, no leak).
    alloc: *const fn (*anyopaque) std.mem.Allocator,
};

/// Render a JSON node as a registered component. Returns null when `type`
/// names no component (the caller decides the fallback).
///
/// Components that hold state (`SqlEditor`, `Split`) are wrapped in a
/// component element instead of being rendered inline: the registry is
/// called while the bridge *builds* the tree, when `ctx.node` is still the
/// host's root node - a hook taken there would land on the root's slot
/// list (shared with every other stateful component, a type-confusion
/// accident waiting to happen) and `ctx.node.child` would walk the app's
/// tree, not the component's own expansion. The thunk below runs at
/// reconcile time, when `ctx.node` is the component's own retained node:
/// its hooks are its own and its retained children are the previous
/// frame's expansion (what `scrollRect` / the drag handlers read). The
/// boxed JSON node lives in the host's tree arena, which outlives the
/// frame (it is reset only on the next commit).
pub fn render(ctx: *zui.Context, obj: std.json.ObjectMap, sink: Sink) ?element_mod.Element {
    const kind = str(obj, "type") orelse return null;

    if (std.mem.eql(u8, kind, "Button")) return basic.renderButton(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "Icon")) return icon_mod.renderTsx(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "Slider")) return slider_mod.renderTsx(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "InputOTP")) return otp_mod.renderTsx(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "Image")) return basic.renderImage(ctx, obj);
    if (std.mem.eql(u8, kind, "Canvas")) return canvas_mod.render(ctx, obj);
    if (std.mem.eql(u8, kind, "SqlEditor")) {
        const props = ctx.arena.create(SqlEditorProps) catch return null;
        props.* = .{ .obj = obj, .sink = sink };
        return .{ .component = .{
            .name = "SqlEditor",
            .key = str(obj, "key"),
            .render = sqlEditorThunk,
            .props = props,
        } };
    }
    if (std.mem.eql(u8, kind, "Split")) {
        const props = ctx.arena.create(SplitProps) catch return null;
        props.* = .{ .obj = obj, .sink = sink };
        return .{ .component = .{
            .name = "Split",
            .key = str(obj, "key"),
            .render = splitThunk,
            .props = props,
        } };
    }
    if (std.mem.eql(u8, kind, "Chart")) return chart_mod.render(ctx, obj);
    if (std.mem.eql(u8, kind, "P")) return text_mod.renderP(ctx, obj);
    if (std.mem.eql(u8, kind, "Span")) return text_mod.renderSpan(ctx, obj);
    if (std.mem.eql(u8, kind, "SelectableText")) {
        // The selection hook is state: it must be taken at reconcile time
        // (the component's own node), like the editor components.
        const props = ctx.arena.create(SelectableTextProps) catch return null;
        props.* = .{ .obj = obj };
        return .{ .component = .{
            .name = "SelectableText",
            .key = str(obj, "key"),
            .render = selectableTextThunk,
            .props = props,
        } };
    }
    if (std.mem.eql(u8, kind, "Scroll")) return scroll_mod.renderTsx(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "Table")) return table_mod.renderTsx(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "DataGrid")) return data_grid_mod.renderTsx(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "Ticker")) return ticker_mod.renderTsx(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "StartupHotkey")) return startup_hotkey_mod.renderTsx(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "Form")) return form_mod.renderTsx(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "Tree")) return tree_mod.renderTsx(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "Tabs")) return tabs_mod.renderTsx(ctx, obj, sink);
    if (std.mem.eql(u8, kind, "WindowBar")) {
        // Like SqlEditor / Split: the bar needs the render-time context's
        // window (the bridge's build context has none - the window only
        // exists when zui reconciles the component).
        const props = ctx.arena.create(WindowBarProps) catch return null;
        props.* = .{ .obj = obj, .sink = sink };
        return .{ .component = .{
            .name = "WindowBar",
            .key = str(obj, "key"),
            .render = windowBarThunk,
            .props = props,
        } };
    }
    return null;
}

const WindowBarProps = struct {
    obj: std.json.ObjectMap,
    sink: Sink,
};

fn windowBarThunk(ctx_ptr: *anyopaque, props_ptr: *anyopaque) element_mod.Element {
    const c: *zui.Context = @ptrCast(@alignCast(ctx_ptr));
    const props: *WindowBarProps = @ptrCast(@alignCast(props_ptr));
    return window_bar_mod.renderTsx(c, props.obj, props.sink);
}

const SqlEditorProps = struct {
    obj: std.json.ObjectMap,
    sink: Sink,
};

fn sqlEditorThunk(ctx_ptr: *anyopaque, props_ptr: *anyopaque) element_mod.Element {
    const c: *zui.Context = @ptrCast(@alignCast(ctx_ptr));
    const props: *SqlEditorProps = @ptrCast(@alignCast(props_ptr));
    return sql_editor.renderTsx(c, props.obj, props.sink);
}

const SelectableTextProps = struct {
    obj: std.json.ObjectMap,
};

fn selectableTextThunk(ctx_ptr: *anyopaque, props_ptr: *anyopaque) element_mod.Element {
    const c: *zui.Context = @ptrCast(@alignCast(ctx_ptr));
    const props: *SelectableTextProps = @ptrCast(@alignCast(props_ptr));
    return selectable_text_mod.renderTsx(c, props.obj);
}

const SplitProps = struct {
    obj: std.json.ObjectMap,
    sink: Sink,
};

fn splitThunk(ctx_ptr: *anyopaque, props_ptr: *anyopaque) element_mod.Element {
    const c: *zui.Context = @ptrCast(@alignCast(ctx_ptr));
    const props: *SplitProps = @ptrCast(@alignCast(props_ptr));
    return split_mod.renderTsx(c, props.obj, props.sink);
}

// ----------------------------------------------------------------------
// JSON property helpers (camelCase, CSS-flavored, like the bridge's)
// ----------------------------------------------------------------------

pub fn str(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

pub fn num(obj: std.json.ObjectMap, key: []const u8) ?f32 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| @floatCast(f),
        else => null,
    };
}

pub fn boolean(obj: std.json.ObjectMap, key: []const u8) bool {
    const v = obj.get(key) orelse return false;
    return switch (v) {
        .bool => |b| b,
        else => false,
    };
}

/// `#RGB` / `#RRGGBB` / `#RRGGBBAA` (alpha first, as Skia expects) or an
/// integer ARGB. Null when the key is absent (for optional colors).
pub fn colorOpt(obj: std.json.ObjectMap, key: []const u8) ?u32 {
    const v = obj.get(key) orelse return null;
    switch (v) {
        .integer => |i| return @truncate(@as(u64, @bitCast(i))),
        .string => |s| {
            if (s.len == 0 or s[0] != '#') return null;
            const hex = s[1..];
            var buf: [8]u8 = undefined;
            const n: usize = switch (hex.len) {
                3 => blk: {
                    buf[0] = hex[0];
                    buf[1] = hex[0];
                    buf[2] = hex[1];
                    buf[3] = hex[1];
                    buf[4] = hex[2];
                    buf[5] = hex[2];
                    break :blk 6;
                },
                6 => blk: {
                    @memcpy(buf[0..6], hex[0..6]);
                    break :blk 6;
                },
                8 => blk: {
                    @memcpy(buf[0..8], hex[0..8]);
                    break :blk 8;
                },
                else => return null,
            };
            var out: u32 = 0;
            var i: usize = 0;
            while (i < n) : (i += 1) {
                const d: u8 = switch (buf[i]) {
                    '0'...'9' => buf[i] - '0',
                    'a'...'f' => buf[i] - 'a' + 10,
                    'A'...'F' => buf[i] - 'A' + 10,
                    else => return null,
                };
                out = (out << 4) | @as(u32, d);
            }
            if (n == 6) out |= 0xFF000000;
            return out;
        },
        else => return null,
    }
}

/// `#RGB` / `#RRGGBB` / `#RRGGBBAA` (alpha first, as Skia expects) or an
/// integer ARGB.
pub fn color(obj: std.json.ObjectMap, key: []const u8, fallback: u32) u32 {
    return colorOpt(obj, key) orelse fallback;
}

/// Map a JSON style object onto a zui `Style` - the subset the components
/// share (the bridge has the full mapping for framework nodes).
pub fn style(obj: std.json.ObjectMap) element_mod.Style {
    var s = element_mod.Style{};
    const o = obj.get("style") orelse return s;
    const so = switch (o) {
        .object => |x| x,
        else => return s,
    };
    s.gap = num(so, "gap") orelse s.gap;
    s.flex_grow = num(so, "flexGrow") orelse s.flex_grow;
    s.flex_shrink = num(so, "flexShrink") orelse s.flex_shrink;
    s.width = num(so, "width");
    s.height = num(so, "height");
    s.min_height = num(so, "minHeight");
    s.border_radius = num(so, "borderRadius") orelse s.border_radius;
    s.background = color(so, "backgroundColor", s.background);
    s.color = color(so, "color", s.color);
    s.border_color = color(so, "borderColor", s.border_color);
    if (num(so, "fontSize")) |fs| s.font_size = fs;
    if (so.get("padding")) |p| s.padding = edges(p);
    if (so.get("border")) |b| s.border = edges(b);
    // Positioning: components that build their own element (the Icon
    // wrapper, for one) still need the caller's absolute placement / hit
    // transparency.
    if (so.contains("position")) {
        s.position = if (std.mem.eql(u8, str(so, "position") orelse "", "absolute")) .absolute else .relative;
    }
    if (num(so, "left")) |v| s.left = v;
    if (num(so, "top")) |v| s.top = v;
    if (num(so, "right")) |v| s.right = v;
    if (num(so, "bottom")) |v| s.bottom = v;
    if (so.contains("pointerEvents")) s.pointer_events = boolean(so, "pointerEvents");
    return s;
}

fn edges(v: std.json.Value) element_mod.Edges {
    switch (v) {
        .integer, .float, .number_string => {
            const all = numFromValue(v) orelse return .{};
            return .all(all);
        },
        .object => |o| {
            return .{
                .left = numFromValue(o.get("left") orelse return .{}) orelse 0,
                .top = numFromValue(o.get("top") orelse return .{}) orelse 0,
                .right = numFromValue(o.get("right") orelse return .{}) orelse 0,
                .bottom = numFromValue(o.get("bottom") orelse return .{}) orelse 0,
            };
        },
        else => return .{},
    }
}

fn numFromValue(v: std.json.Value) ?f32 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| @floatCast(f),
        else => null,
    };
}
