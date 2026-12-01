//! The bridge between the JSON snapshot the JS runtime commits and the
//! zui element tree.
//!
//! The format is deliberately simple - one opaque tree, re-committed on
//! every change:
//!
//! ```json
//! { "type": "View",
//!   "style": { "flexGrow": 1, "backgroundColor": "#1e1e2e", "gap": 24 },
//!   "onPress": 17,
//!   "children": [
//!     { "type": "Text", "text": "hello", "style": { "color": "#eaeaea" } },
//!     { "type": "Img", "src": "assets/icon.png" }
//!   ] }
//! ```
//!
//! nsh sends incremental `MountItem`s (`Create`/`Insert`/`Remove`/...) to
//! platforms whose retained view trees are expensive to rebuild. zui diffs
//! a fresh element tree every frame anyway, so a whole-tree snapshot plus
//! `reconcile` gives the same result with an order of magnitude less
//! protocol. The trade-off: a big tree re-serializes each commit - fine
//! for application-scale UIs, and the incremental protocol remains an
//! optimization for later.
//!
//! `onPress` carries the id the JS runtime handed to the closure (see
//! `ts/zsx.js`): the bridge wraps it in a handler that posts the id back to
//! the engine thread, where `__zsx_dispatch` runs the closure.
//!
//! Beyond the four core intrinsics (`View` / `Text` / `Img` / `Input`) the
//! bridge maps the HTML basic tags - `<div>`, `<p>`, `<h1>`..`<h6>`, `<a>`,
//! `<img>`, `<button>`, `<input>`, `<textarea>`, `<ul>`/`<ol>`/`<li>`,
//! `<table>`/`<tr>`/`<td>`/`<th>`, `<hr>`, `<br>` and the formatting runs -
//! onto the `ui.html.*` components, so zsx markup reads like HTML (see
//! `docs/zsx.md`). Text styles cascade top-down while the tree builds
//! (`TextVars`), the way CSS inheritance would. A tag name registered in
//! `Host.Config.components` wins over all of the above: that is how zsx
//! calls native Zig components.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const ui = zui.widgets;

const Host = @import("host.zig").Host;
const Config = @import("host.zig").Config;
const ComponentBinding = @import("host.zig").ComponentBinding;
const log = @import("log.zig");
const input_mod = @import("input.zig");
const cui = @import("components").ui;

// --- the component-registry sink -----------------------------------------
//
// The components module must not import zsx, so the bridge hands it a
// callback table over the host: handler ids become real zui handlers,
// field edits are posted to the engine thread, and component children are
// rendered by this bridge's own recursive builder.

fn sinkHandler(ctx: *anyopaque, id: u32) element_mod.MouseListener {
    const host: *Host = @ptrCast(@alignCast(ctx));
    return host.mouseHandler(id);
}

fn sinkPostText(ctx: *anyopaque, id: u32, text: []const u8) void {
    const host: *Host = @ptrCast(@alignCast(ctx));
    host.postInputText(id, text);
}

fn sinkAlloc(ctx: *anyopaque) std.mem.Allocator {
    const host: *Host = @ptrCast(@alignCast(ctx));
    return host.tree_arena.allocator();
}

fn sinkChildren(ctx: *anyopaque, child_ctx: *zui.Context, kids: std.json.Value) []const element_mod.Element {
    const host: *Host = @ptrCast(@alignCast(ctx));
    const arr = switch (kids) {
        .array => |a| a,
        else => return &.{},
    };
    const list = child_ctx.arena.alloc(element_mod.Element, arr.items.len) catch return &.{};
    var n: usize = 0;
    for (arr.items) |child| {
        const built = buildNode(host, child_ctx, child, TextVars{}) catch {
            log.debug("skipping a broken node", .{});
            continue;
        };
        list[n] = built;
        n += 1;
    }
    return list[0..n];
}

/// A status line shown while the engine has nothing to render yet.
pub fn placeholder(ctx: *zui.Context, message: []const u8) zui.Element {
    return ui.column(ctx, .{
        .style = .{
            .flex_grow = 1,
            .background = 0xFF1E1E2E,
            .align_items = .center,
            .justify_content = .center,
        },
        .children = &.{
            ui.text(.{
                .color = 0xFF89B4FA,
                .font_size = 22,
                .font_weight = .semibold,
            }, "zsx"),
            ui.text(.{
                .color = 0xFF6C7086,
                .font_size = 14,
            }, message),
        },
    });
}

/// An error panel for when a script failed to load (the message comes from
/// the engine thread's status).
pub fn errorBox(ctx: *zui.Context, message: []const u8) zui.Element {
    return ui.column(ctx, .{
        .style = .{
            .flex_grow = 1,
            .background = 0xFF1E1E2E,
            .padding = .all(24),
            .gap = 12,
        },
        .children = &.{
            ui.text(.{
                .color = 0xFFF38BA8,
                .font_size = 18,
                .font_weight = .bold,
            }, "zsx: script error"),
            ui.text(.{
                .color = 0xFFEAEAEA,
                .font_size = 14,
            }, message),
        },
    });
}

/// The errors building a committed tree can produce (explicit, because
/// `buildNode` and `buildChildren` recurse into each other).
const BuildError = error{ NotAnObject, MissingType, BadType, OutOfMemory, MissingHost };

/// The text styles a subtree inherits. zui has no cascading, so the bridge
/// does the little bit of CSS inheritance itself while it builds top-down:
/// each node's own style overrides the inherited values, and every text
/// node gets the resolved set applied.
const TextVars = struct {
    color: u32 = 0xFF000000,
    font_size: f32 = 16,
    font_weight: ?zui.skia.FontWeight = null,
    italic: bool = false,
    underline: bool = false,
    strikethrough: bool = false,
    line_height: f32 = 1.35,
    text_align: element_mod.TextAlign = .left,
    font_family: ?[]const u8 = null,
    letter_spacing: f32 = 0,

    /// Take `style`'s explicitly-set text fields ("unset" = the `Style`
    /// defaults, the same convention the widgets use).
    fn overlay(self: *TextVars, style: element_mod.Style) void {
        if (style.color != 0xFF000000) self.color = style.color;
        if (style.font_size != 16) self.font_size = style.font_size;
        if (style.font_weight != null) self.font_weight = style.font_weight;
        if (style.italic) self.italic = true;
        if (style.underline) self.underline = true;
        if (style.strikethrough) self.strikethrough = true;
        if (style.line_height != 1.35) self.line_height = style.line_height;
        if (style.text_align != .left) self.text_align = style.text_align;
        if (style.font_family != null) self.font_family = style.font_family;
        if (style.letter_spacing != 0) self.letter_spacing = style.letter_spacing;
    }

    /// Write the resolved values onto a text node's style.
    fn apply(self: TextVars, style: *element_mod.Style) void {
        style.color = self.color;
        style.font_size = self.font_size;
        style.font_weight = self.font_weight;
        style.italic = self.italic;
        style.underline = self.underline;
        style.strikethrough = self.strikethrough;
        style.line_height = self.line_height;
        style.text_align = self.text_align;
        style.font_family = self.font_family;
        style.letter_spacing = self.letter_spacing;
    }
};

/// Parse the committed snapshot and build the element tree it describes.
pub fn buildElement(host: ?*Host, ctx: *zui.Context, snapshot: []const u8) !zui.Element {
    const tree = std.json.parseFromSliceLeaky(
        std.json.Value,
        ctx.arena,
        snapshot,
        .{ .allocate = .alloc_always, .ignore_unknown_fields = true },
    ) catch |err| {
        log.debug("snapshot is not valid JSON: {t}", .{err});
        return error.InvalidSnapshot;
    };
    return buildNode(host, ctx, tree, TextVars{});
}

fn buildNode(host: ?*Host, ctx: *zui.Context, value: std.json.Value, inherited: TextVars) BuildError!zui.Element {
    const obj = switch (value) {
        .object => |o| o,
        else => return error.NotAnObject,
    };
    const kind = (obj.get("type") orelse return error.MissingType);
    const kind_str = switch (kind) {
        .string => |s| s,
        else => return error.BadType,
    };

    var style = styleFromJson(obj.get("style"));
    // Interaction states may also arrive as node props - the TSX Button /
    // Toggle / nav items pass `hover={{...}}` beside `style`. The style
    // object form works too; a prop wins when both are present.
    if (obj.get("hover")) |v| if (interactionFromJson(v)) |is| {
        style.hover = is;
    };
    if (obj.get("focus")) |v| if (interactionFromJson(v)) |is| {
        style.focus = is;
    };
    if (obj.get("active")) |v| if (interactionFromJson(v)) |is| {
        style.active = is;
    };
    var tv = inherited;
    tv.overlay(style);

    // A native component the app registered in `Host.Config.components`:
    // `<data-grid>` renders Zig code with the raw JSON node as its props.
    if (host) |h| {
        if (h.component(kind_str)) |binding| return buildNative(ctx, binding, value);
    }

    if (std.mem.eql(u8, kind_str, "Text")) {
        const text_val = obj.get("text") orelse (obj.get("value") orelse std.json.Value{ .string = "" });
        const content = switch (text_val) {
            .string => |s| s,
            .integer => |i| try std.fmt.allocPrint(ctx.arena, "{d}", .{i}),
            .float => |f| try std.fmt.allocPrint(ctx.arena, "{d}", .{f}),
            else => "",
        };
        var text_style = style;
        tv.apply(&text_style);
        // A text node can carry the mouse events itself (`<Text onClick>`)
        // - no wrapping View needed.
        const click = clickHandler(host, obj);
        return .{ .text = .{
            .style = text_style,
            .content = content,
            .onclick = click,
            .onmousedown = mouseDownHandler(host, obj),
            .onmouseup = mouseUpHandler(host, obj),
            .cursor = cursorFromJson(obj) orelse (if (click != null) .hand else null),
        } };
    }

    if (std.mem.eql(u8, kind_str, "Img")) {
        var img_style = style;
        if (img_style.width == null) img_style.width = 64;
        if (img_style.height == null) img_style.height = 64;
        const src = switch (obj.get("src") orelse std.json.Value{ .string = "" }) {
            .string => |s| s,
            else => "",
        };
        const path = try ctx.arena.allocSentinel(u8, src.len, 0);
        @memcpy(path, src);
        const click = clickHandler(host, obj);
        return .{ .image = .{
            .style = img_style,
            .path = path,
            .onclick = click,
            .onmousedown = mouseDownHandler(host, obj),
            .onmouseup = mouseUpHandler(host, obj),
            .cursor = cursorFromJson(obj) orelse (if (click != null) .hand else null),
        } };
    }

    if (std.mem.eql(u8, kind_str, "Input") or std.mem.eql(u8, kind_str, "input") or
        std.mem.eql(u8, kind_str, "Textarea") or std.mem.eql(u8, kind_str, "textarea"))
    {
        const key = nodeKey(obj) orelse "(default-input)";
        const text_val = obj.get("text") orelse (obj.get("value") orelse std.json.Value{ .string = "" });
        const content = switch (text_val) {
            .string => |s| s,
            else => "",
        };
        // Persistent editor state (outlives the frame; the registry frees it).
        // Persistent editor state (outlives the frame; the registry frees it).
        // Editing needs a host (the registry owns the state); a hostless
        // build - the pure tree tests - cannot provide one.
        const h = host orelse return error.MissingHost;
        const st = h.inputs.getOrCreate(h.alloc, key, h);
        st.on_input = numId(obj.get("onInput")) orelse 0;
        st.on_submit = numId(obj.get("onSubmit")) orelse 0;
        // A Textarea is the multiline flavor of the same field.
        st.field.multiline = std.mem.eql(u8, kind_str, "Textarea") or
            std.mem.eql(u8, kind_str, "textarea") or
            boolVal(obj.get("multiline") orelse .null);
        st.field.disabled = boolVal(obj.get("disabled") orelse .null);
        // Password field: the buffer keeps the real text, the display shows
        // bullets (the reveal toggle flips this flag; the layout - and the
        // placeholder - stay identical).
        st.field.mask = boolVal(obj.get("password") orelse .null);
        // A bare `fontFamily` prop folds into the style (the field honors
        // style.font_family; TSX `style` works too).
        if (obj.get("fontFamily")) |fv| if (str(fv)) |fam| {
            style.font_family = fam;
        };

        return input_mod.component(ctx, .{
            .st = st,
            .value = content,
            .style = style,
            .placeholder = if (obj.get("placeholder")) |p| (str(p) orelse "") else "",
            .autofocus = boolVal(obj.get("autofocus") orelse .null),
            .sticky_focus = boolVal(obj.get("stickyFocus") orelse .null),
        });
    }

    // The HTML tags (zsx markup), mapped onto the `ui.html.*` components.
    if (std.meta.stringToEnum(Tag, kind_str)) |tag| {
        return buildTag(host, ctx, obj, style, tv, tag, null);
    }

    // The component registry: everything the components module claims
    // (Button / Image / Canvas / SqlEditor / Split / Chart / ...). Unknown
    // kinds fall through to the plain-rect container below.
    if (host) |h| {
        if (cui.render(ctx, obj, .{
            .ctx = h,
            .handler = sinkHandler,
            .postText = sinkPostText,
            .children = sinkChildren,
            .alloc = sinkAlloc,
        })) |el| return el;
    }

    // Everything else is a container ("View"); unknown kinds are rendered
    // as plain rects so a newer runtime's nodes still show up.
    const children = try buildChildren(host, ctx, obj, tv);
    const click = clickHandler(host, obj);
    const enter = mouseEnterHandler(host, obj);
    const leave = mouseLeaveHandler(host, obj);
    const move = mouseMoveHandler(host, obj);
    const ctxmenu = contextMenuHandler(host, obj);
    const down = mouseDownHandler(host, obj);
    const up = mouseUpHandler(host, obj);

    return ui.rect(ctx, .{
        .style = style,
        .key = nodeKey(obj),
        .children = children,
        .onclick = click,
        .onmousemove = move,
        .onmousedown = down,
        .onmouseup = up,
        .onmouseenter = enter,
        .onmouseleave = leave,
        .oncontextmenu = ctxmenu,
        .cursor = cursorFromJson(obj) orelse (if (click != null) .hand else null),
    });
}

/// A handler id read from JSON: the JS runtime only ever emits integers.
fn numId(value: ?std.json.Value) ?u32 {
    const v = value orelse return null;
    return switch (v) {
        .integer => |i| @as(u32, @intCast(i)),
        .float => |f| @as(u32, @intFromFloat(f)),
        else => null,
    };
}

// ----------------------------------------------------------------------
// The HTML tags (zsx markup)
// ----------------------------------------------------------------------

/// The HTML tags the bridge maps onto the `ui.html.*` components. `thead`
/// / `tbody` render as plain containers (no grid semantics in zui).
const Tag = enum {
    div,
    span,
    p,
    h1,
    h2,
    h3,
    h4,
    h5,
    h6,
    a,
    img,
    button,
    ul,
    ol,
    li,
    table,
    tr,
    td,
    th,
    thead,
    tbody,
    hr,
    br,
    strong,
    b,
    em,
    i,
    u,
    s,
    code,
};

fn buildTag(
    host: ?*Host,
    ctx: *zui.Context,
    obj: std.json.ObjectMap,
    style: element_mod.Style,
    tv: TextVars,
    tag: Tag,
    marker: ?[]const u8,
) BuildError!zui.Element {
    const children = try buildChildren(host, ctx, obj, tv);
    const text_attr = attrStr(obj, "text") orelse "";
    const key = nodeKey(obj);
    const click = clickHandler(host, obj);
    // The tags with margin defaults only apply them when the markup did
    // not set a margin itself (`margin: 0` resets, the CSS way).
    const margin: ?element_mod.Edges = if (styleHasKey(obj, "margin")) style.margin else null;

    switch (tag) {
        .div, .thead, .tbody => return ui.html.div(ctx, .{
            .style = style,
            .children = children,
            .onclick = click,
            .onmousemove = mouseMoveHandler(host, obj),
            .onmouseenter = mouseEnterHandler(host, obj),
            .onmouseleave = mouseLeaveHandler(host, obj),
            .key = key,
            .cursor = cursorFromJson(obj) orelse (if (click != null) .hand else null),
        }),
        .span => return ui.html.span(ctx, .{
            .style = style,
            .content = text_attr,
            .children = children,
            .onclick = click,
            .key = key,
        }),
        .p => return ui.html.p(ctx, .{
            .style = style,
            .content = text_attr,
            .children = children,
            .margin = margin,
            .key = key,
        }),
        .h1 => return ui.html.h1(ctx, .{ .style = style, .content = text_attr, .children = children, .margin = margin, .key = key }),
        .h2 => return ui.html.h2(ctx, .{ .style = style, .content = text_attr, .children = children, .margin = margin, .key = key }),
        .h3 => return ui.html.h3(ctx, .{ .style = style, .content = text_attr, .children = children, .margin = margin, .key = key }),
        .h4 => return ui.html.h4(ctx, .{ .style = style, .content = text_attr, .children = children, .margin = margin, .key = key }),
        .h5 => return ui.html.h5(ctx, .{ .style = style, .content = text_attr, .children = children, .margin = margin, .key = key }),
        .h6 => return ui.html.h6(ctx, .{ .style = style, .content = text_attr, .children = children, .margin = margin, .key = key }),
        .a => return ui.html.a(ctx, .{
            .style = style,
            .content = text_attr,
            .children = children,
            .href = attrStr(obj, "href") orelse "",
            .onclick = click,
            .key = key,
        }),
        .img => return ui.html.img(ctx, .{
            .style = style,
            .src = attrStr(obj, "src") orelse "",
            .alt = attrStr(obj, "alt") orelse "",
            .onclick = click,
            .cursor = cursorFromJson(obj) orelse (if (click != null) .hand else null),
        }),
        .button => {
            // Bare text children become the label; anything richer renders
            // as children inside the button chrome.
            // The label: `label` (the widget convention) or bare `text`.
            var label: []const u8 = attrStr(obj, "label") orelse text_attr;
            var content = children;
            if (label.len == 0) {
                var all_text = children.len > 0;
                var total: usize = 0;
                for (children) |kid| {
                    switch (kid) {
                        .text => |t| total += t.content.len,
                        else => {
                            all_text = false;
                            break;
                        },
                    }
                }
                if (all_text) {
                    const buf = ctx.arena.alloc(u8, total) catch return error.OutOfMemory;
                    var at: usize = 0;
                    for (children) |kid| {
                        @memcpy(buf[at .. at + kid.text.content.len], kid.text.content);
                        at += kid.text.content.len;
                    }
                    label = buf;
                    content = &.{};
                }
            }
            return ui.button(ctx, .{
                .style = style,
                .label = label,
                .children = if (content.len > 0) content else null,
                .variant = std.meta.stringToEnum(ui.ButtonVariant, attrStr(obj, "variant") orelse "") orelse .default,
                .disabled = attrBool(obj, "disabled"),
                .onclick = click,
                .key = key,
            });
        },
        .ul => return buildList(host, ctx, obj, style, tv, false),
        .ol => return buildList(host, ctx, obj, style, tv, true),
        .li => return ui.html.li(ctx, .{
            .style = style,
            .marker = marker orelse "•",
            .content = text_attr,
            .children = children,
            .key = key,
        }),
        .table => return ui.html.table(ctx, .{ .style = style, .children = children, .margin = margin, .key = key }),
        .tr => return ui.html.tr(ctx, .{ .style = style, .children = children, .key = key }),
        .td => return ui.html.td(ctx, .{ .style = style, .content = text_attr, .children = children, .key = key }),
        .th => return ui.html.th(ctx, .{ .style = style, .content = text_attr, .children = children, .key = key }),
        .hr => return ui.html.hr(.{ .style = style, .key = key }),
        .br => return ui.html.br(style),
        .strong, .b => return ui.html.strong(ctx, .{ .style = style, .content = text_attr, .children = children, .key = key }),
        .em, .i => return ui.html.em(ctx, .{ .style = style, .content = text_attr, .children = children, .key = key }),
        .u => return ui.html.u(ctx, .{ .style = style, .content = text_attr, .children = children, .key = key }),
        .s => return ui.html.s(ctx, .{ .style = style, .content = text_attr, .children = children, .key = key }),
        .code => return ui.html.code(ctx, .{ .style = style, .content = text_attr, .children = children, .key = key }),
    }
}

/// `<ul>` / `<ol>`: like `buildChildren`, but `li` items get their marker
/// injected (a bullet, or the running number for ordered lists).
fn buildList(
    host: ?*Host,
    ctx: *zui.Context,
    obj: std.json.ObjectMap,
    style: element_mod.Style,
    tv: TextVars,
    ordered: bool,
) BuildError!zui.Element {
    var children: []const zui.Element = &.{};
    if (obj.get("children")) |kids| {
        switch (kids) {
            .array => |arr| {
                const list = try ctx.arena.alloc(zui.Element, arr.items.len);
                var n: usize = 0;
                var index: usize = 1;
                for (arr.items) |child| {
                    const child_obj = switch (child) {
                        .object => |o| o,
                        else => continue,
                    };
                    const child_kind = if (child_obj.get("type")) |t| (str(t) orelse "") else "";
                    const built = blk: {
                        if (std.mem.eql(u8, child_kind, "li")) {
                            const marker = if (ordered)
                                (std.fmt.allocPrint(ctx.arena, "{d}.", .{index}) catch "•")
                            else
                                "•";
                            index += 1;
                            const child_style = styleFromJson(child_obj.get("style"));
                            var child_tv = tv;
                            child_tv.overlay(child_style);
                            break :blk buildTag(host, ctx, child_obj, child_style, child_tv, .li, marker) catch {
                                log.debug("skipping a broken node", .{});
                                continue;
                            };
                        }
                        break :blk buildNode(host, ctx, child, tv) catch {
                            log.debug("skipping a broken node", .{});
                            continue;
                        };
                    };
                    list[n] = built;
                    n += 1;
                }
                children = list[0..n];
            },
            else => {},
        }
    }
    const margin: ?element_mod.Edges = if (styleHasKey(obj, "margin")) style.margin else null;
    return if (ordered)
        ui.html.ol(ctx, .{ .style = style, .children = children, .margin = margin })
    else
        ui.html.ul(ctx, .{ .style = style, .children = children, .margin = margin });
}

/// Build a registered native component: a zui component element whose
/// render is the app's binding, with the raw JSON node boxed as props (the
/// component renders lazily, when zui expands the tree, so it gets its own
/// hook context like every other component).
const NativeProps = struct {
    binding: *const ComponentBinding,
    node: std.json.Value,
};

fn nativeThunk(ctx_ptr: *anyopaque, props_ptr: *anyopaque) zui.Element {
    const c: *zui.Context = @ptrCast(@alignCast(ctx_ptr));
    const props: *NativeProps = @ptrCast(@alignCast(props_ptr));
    return props.binding.render(c, props.node);
}

fn buildNative(ctx: *zui.Context, binding: *const ComponentBinding, node: std.json.Value) zui.Element {
    const props = ctx.arena.create(NativeProps) catch return .{ .none = {} };
    props.* = .{ .binding = binding, .node = node };
    return .{ .component = .{
        .name = binding.name,
        .render = nativeThunk,
        .props = props,
    } };
}

fn buildChildren(host: ?*Host, ctx: *zui.Context, obj: std.json.ObjectMap, tv: TextVars) BuildError![]const zui.Element {
    const kids = obj.get("children") orelse return &.{};
    const arr = switch (kids) {
        .array => |a| a,
        else => return &.{},
    };
    const list = try ctx.arena.alloc(zui.Element, arr.items.len);
    var n: usize = 0;
    for (arr.items) |child| {
        const built = buildNode(host, ctx, child, tv) catch {
            log.debug("skipping a broken node", .{});
            continue;
        };
        list[n] = built;
        n += 1;
    }
    return list[0..n];
}

/// The reconcile key: the node's `key` prop, else its `id` (the HTML-ish
/// spelling).
fn nodeKey(obj: std.json.ObjectMap) ?[]const u8 {
    if (obj.get("key")) |k| return str(k);
    if (obj.get("id")) |k| return str(k);
    return null;
}

/// The click handler: `onClick` (the HTML-ish spelling) or the legacy
/// `onPress`. A hostless build (the pure tree tests) attaches none.
fn clickHandler(host: ?*Host, obj: std.json.ObjectMap) ?element_mod.MouseListener {
    const id = numId(obj.get("onClick")) orelse numId(obj.get("onPress")) orelse return null;
    if (id == 0) return null;
    const h = host orelse return null;
    return h.mouseHandler(id);
}

/// `onMouseMove` (drag hover tracking): wired like the click handler.
fn mouseMoveHandler(host: ?*Host, obj: std.json.ObjectMap) ?element_mod.MouseListener {
    const id = numId(obj.get("onMouseMove")) orelse return null;
    if (id == 0) return null;
    const h = host orelse return null;
    return h.mouseHandler(id);
}

/// `onMouseEnter` / `onMouseLeave` (hover styling): plain handlers, the
/// JS closure takes no event argument.
fn mouseEnterHandler(host: ?*Host, obj: std.json.ObjectMap) ?element_mod.Handler {
    const id = numId(obj.get("onMouseEnter")) orelse return null;
    if (id == 0) return null;
    const h = host orelse return null;
    return h.handler(id);
}

fn mouseLeaveHandler(host: ?*Host, obj: std.json.ObjectMap) ?element_mod.Handler {
    const id = numId(obj.get("onMouseLeave")) orelse return null;
    if (id == 0) return null;
    const h = host orelse return null;
    return h.handler(id);
}

/// `onMouseDown` / `onMouseUp`: pointer handlers with the window position
/// (a divider drag: the press starts it, the captured moves and the release
/// follow it).
fn mouseDownHandler(host: ?*Host, obj: std.json.ObjectMap) ?element_mod.MouseListener {
    const id = numId(obj.get("onMouseDown")) orelse return null;
    if (id == 0) return null;
    const h = host orelse return null;
    return h.mouseHandler(id);
}

fn mouseUpHandler(host: ?*Host, obj: std.json.ObjectMap) ?element_mod.MouseListener {
    const id = numId(obj.get("onMouseUp")) orelse return null;
    if (id == 0) return null;
    const h = host orelse return null;
    return h.mouseHandler(id);
}

/// `onContextMenu` (right press): the JS closure toggles a library menu.
fn contextMenuHandler(host: ?*Host, obj: std.json.ObjectMap) ?element_mod.MouseListener {
    const id = numId(obj.get("onContextMenu")) orelse return null;
    if (id == 0) return null;
    const h = host orelse return null;
    return h.mouseHandler(id);
}

/// `{ x, y, blur, spread, color }` (ARGB) -> the paint shadow.
fn shadowFromJson(value: ?std.json.Value) ?element_mod.Shadow {
    const v = value orelse return null;
    const o = switch (v) {
        .object => |o| o,
        else => return null,
    };
    var out = element_mod.Shadow{};
    out.offset_x = num(o.get("x")) orelse 0;
    out.offset_y = num(o.get("y")) orelse 0;
    out.blur = @max(num(o.get("blur")) orelse 0, 0);
    out.spread = num(o.get("spread")) orelse 0;
    if (o.get("color")) |c| out.color = color(c) orelse out.color;
    return out;
}

/// `{ backgroundColor?, color?, borderColor?, opacity?, shadow? }` -> a
/// hover/focus/active override.
fn interactionFromJson(value: ?std.json.Value) ?element_mod.InteractionStyle {
    const v = value orelse return null;
    const o = switch (v) {
        .object => |o| o,
        else => return null,
    };
    var out = element_mod.InteractionStyle{};
    if (o.get("backgroundColor")) |c| out.background = color(c);
    if (o.get("color")) |c| out.color = color(c);
    if (o.get("borderColor")) |c| out.border_color = color(c);
    if (num(o.get("opacity"))) |op| out.opacity = @max(@min(op, 1), 0);
    if (o.get("underline")) |u| out.underline = boolVal(u);
    out.shadow = shadowFromJson(o.get("shadow"));
    return out;
}

fn attrStr(obj: std.json.ObjectMap, name: []const u8) ?[]const u8 {
    const v = obj.get(name) orelse return null;
    return str(v);
}

fn attrBool(obj: std.json.ObjectMap, name: []const u8) bool {
    const v = obj.get(name) orelse return false;
    return boolVal(v);
}

/// Whether the node's `style` object explicitly carries a key (even with a
/// default-equivalent value - that is how `margin: 0` resets a tag's
/// margin default).
fn styleHasKey(obj: std.json.ObjectMap, key: []const u8) bool {
    const s = obj.get("style") orelse return false;
    return switch (s) {
        .object => |o| o.get(key) != null,
        else => false,
    };
}

// ----------------------------------------------------------------------
// Style mapping
// ----------------------------------------------------------------------

/// The JS style object is camelCase and CSS-flavored; the zui `Style` is
/// flexbox-native. This is the (deliberate) place the two vocabularies
/// meet: every supported key maps onto a zui field, unknown keys are
/// ignored so newer runtimes degrade gracefully.
fn styleFromJson(value: ?std.json.Value) element_mod.Style {
    var style = element_mod.Style{};
    const obj = switch (value orelse return style) {
        .object => |o| o,
        else => return style,
    };

    // --- flex ---
    if (obj.get("flexDirection")) |v| {
        style.direction = if (std.mem.eql(u8, str(v) orelse "", "row")) .row else .column;
    }
    style.gap = num(obj.get("gap")) orelse style.gap;
    style.flex_grow = num(obj.get("flexGrow")) orelse style.flex_grow;
    style.flex_shrink = num(obj.get("flexShrink")) orelse style.flex_shrink;
    style.flex_basis = num(obj.get("flexBasis"));
    if (obj.get("alignItems")) |v| style.align_items = alignValue(str(v) orelse "");
    if (obj.get("alignSelf")) |v| style.align_self = alignValue(str(v) orelse "");
    if (obj.get("justifyContent")) |v| {
        const j = str(v) orelse "";
        if (std.mem.eql(u8, j, "center")) {
            style.justify_content = .center;
        } else if (std.mem.eql(u8, j, "flex-end")) {
            style.justify_content = .flex_end;
        } else if (std.mem.eql(u8, j, "space-between")) {
            style.justify_content = .space_between;
        } else if (std.mem.eql(u8, j, "space-evenly")) {
            style.justify_content = .space_evenly;
        }
    }
    if (obj.get("wrap")) |v| if (boolVal(v)) {
        style.wrap = true;
    };

    // --- box ---
    style.padding = edges(obj.get("padding")) orelse style.padding;
    style.margin = edges(obj.get("margin")) orelse style.margin;
    if (obj.get("border")) |v| style.border = edges(v) orelse style.border;
    // The per-edge shorthands (`borderBottom: 2`): applied after the `border`
    // object so they win for their edge.
    if (num(obj.get("borderTop"))) |t| style.border.top = t;
    if (num(obj.get("borderRight"))) |r| style.border.right = r;
    if (num(obj.get("borderBottom"))) |b| style.border.bottom = b;
    if (num(obj.get("borderLeft"))) |l| style.border.left = l;
    if (obj.get("borderColor")) |v| style.border_color = color(v) orelse style.border_color;
    if (num(obj.get("borderRadius"))) |r| style.border_radius = r;
    if (obj.get("overflow")) |v| if (std.mem.eql(u8, str(v) orelse "", "hidden")) {
        style.overflow = .hidden;
    };

    // --- sizing ---
    style.width = num(obj.get("width"));
    style.height = num(obj.get("height"));
    style.min_width = num(obj.get("minWidth"));
    style.min_height = num(obj.get("minHeight"));
    style.max_width = num(obj.get("maxWidth"));
    style.max_height = num(obj.get("maxHeight"));

    // --- paint ---
    if (obj.get("backgroundColor")) |v| style.background = color(v) orelse style.background;
    if (obj.get("color")) |v| style.color = color(v) orelse style.color;
    if (obj.get("borderRadius")) |v| style.border_radius = num(v) orelse style.border_radius;
    if (num(obj.get("opacity"))) |o| style.opacity = @max(@min(o, 1), 0);
    // shadcn-style elevation and interaction states. The JS side passes
    // plain objects; unknown keys are ignored by the parsers.
    style.shadow = shadowFromJson(obj.get("shadow"));
    style.hover = interactionFromJson(obj.get("hover"));
    style.focus = interactionFromJson(obj.get("focus"));
    style.active = interactionFromJson(obj.get("active"));

    // --- text ---
    if (num(obj.get("fontSize"))) |s| style.font_size = s;
    if (obj.get("fontWeight")) |v| {
        if (str(v)) |w| {
            if (std.mem.eql(u8, w, "bold")) style.font_weight = .bold;
            if (std.mem.eql(u8, w, "semibold")) style.font_weight = .semibold;
            if (std.mem.eql(u8, w, "medium")) style.font_weight = .medium;
            if (std.mem.eql(u8, w, "light")) style.font_weight = .light;
        } else if (num(v)) |w| {
            style.font_weight = switch (@as(i32, @intFromFloat(w))) {
                100, 200, 300 => .light,
                400 => .normal,
                500 => .medium,
                600 => .semibold,
                700, 800, 900 => .bold,
                else => style.font_weight,
            };
        }
    }
    if (num(obj.get("lineHeight"))) |lh| style.line_height = lh;
    if (num(obj.get("letterSpacing"))) |ls| style.letter_spacing = ls;
    if (obj.get("fontFamily")) |v| if (str(v)) |f| {
        style.font_family = f;
    };
    if (num(obj.get("maxLines"))) |ml| style.max_lines = @intFromFloat(ml);
    if (obj.get("noWrap")) |v| if (boolVal(v)) {
        style.no_wrap = true;
    };
    if (obj.get("textAlign")) |v| {
        const t = str(v) orelse "";
        if (std.mem.eql(u8, t, "center")) {
            style.text_align = .center;
        } else if (std.mem.eql(u8, t, "right")) {
            style.text_align = .right;
        }
    }
    if (obj.get("italic")) |v| if (boolVal(v)) {
        style.italic = true;
    };
    if (obj.get("underline")) |v| if (boolVal(v)) {
        style.underline = true;
    };

    // --- scrolling ---
    if (obj.get("scroll")) |v| if (boolVal(v)) {
        style.scroll = .{ .pin = .bottom, .anchor = 0 };
    };

    // --- positioning (overlays: menus, tooltips, dialogs) ---
    if (obj.get("position")) |v| {
        style.position = if (std.mem.eql(u8, str(v) orelse "", "absolute")) .absolute else .relative;
    }
    if (num(obj.get("left"))) |v| style.left = v;
    if (num(obj.get("top"))) |v| style.top = v;
    if (num(obj.get("right"))) |v| style.right = v;
    if (num(obj.get("bottom"))) |v| style.bottom = v;
    // Anchored overlays: a named trigger rect -> side / alignment / gap.
    if (obj.get("anchorKey")) |v| if (str(v)) |s| {
        if (s.len > 0) style.anchor_key = s;
    };
    if (obj.get("anchor")) |v| if (str(v)) |s| {
        if (s.len > 0) style.anchor = s;
    };
    if (obj.get("anchorSide")) |v| {
        const side = str(v) orelse "";
        style.anchor_side = if (std.mem.eql(u8, side, "top"))
            .top
        else if (std.mem.eql(u8, side, "left"))
            .left
        else if (std.mem.eql(u8, side, "right"))
            .right
        else
            .bottom;
    }
    if (obj.get("anchorAlign")) |v| {
        const alignment = str(v) orelse "";
        style.anchor_align = if (std.mem.eql(u8, alignment, "center"))
            .center
        else if (std.mem.eql(u8, alignment, "end"))
            .end
        else
            .start;
    }
    if (num(obj.get("anchorOffset"))) |o| style.anchor_offset = o;
    if (obj.get("pointerEvents")) |v| style.pointer_events = boolVal(v);

    // --- glassmorphism ---
    // `glass: true` takes the default look; `glass: { blur, tint }` tunes
    // it (blur = CSS blur px, tint = color).
    if (obj.get("glass")) |v| {
        switch (v) {
            .bool => |b| {
                if (b) style.glass = element_mod.Glass{};
            },
            .object => |g| {
                var glass = element_mod.Glass{};
                if (num(g.get("blur"))) |b| glass.sigma = @max(b / 2, 0.5);
                if (g.get("tint")) |t| {
                    if (color(t)) |c| glass.tint = c;
                }
                style.glass = glass;
            },
            else => {},
        }
    }

    return style;
}

fn alignValue(s: []const u8) element_mod.Align {
    return if (std.mem.eql(u8, s, "center"))
        .center
    else if (std.mem.eql(u8, s, "flex-end"))
        .flex_end
    else if (std.mem.eql(u8, s, "stretch"))
        .stretch
    else
        .flex_start;
}

/// `padding: 24` (all edges), `padding: [12, 8]`? and
/// `padding: { left: .., top: .., right: .., bottom: .. }`.
fn edges(value: ?std.json.Value) ?element_mod.Edges {
    const v = value orelse return null;
    switch (v) {
        .integer, .float, .number_string => {
            const all = num(v) orelse return null;
            return .all(all);
        },
        .object => |o| {
            return .{
                .left = num(o.get("left")) orelse 0,
                .top = num(o.get("top")) orelse 0,
                .right = num(o.get("right")) orelse 0,
                .bottom = num(o.get("bottom")) orelse 0,
            };
        },
        .array => |arr| {
            // [v] = all, [v, h] = vertical/horizontal, [l, t, r, b].
            return switch (arr.items.len) {
                1 => .all(num(arr.items[0]) orelse 0),
                2 => .{
                    .top = num(arr.items[0]) orelse 0,
                    .bottom = num(arr.items[0]) orelse 0,
                    .left = num(arr.items[1]) orelse 0,
                    .right = num(arr.items[1]) orelse 0,
                },
                4 => .{
                    .left = num(arr.items[0]) orelse 0,
                    .top = num(arr.items[1]) orelse 0,
                    .right = num(arr.items[2]) orelse 0,
                    .bottom = num(arr.items[3]) orelse 0,
                },
                else => null,
            };
        },
        else => return null,
    }
}

/// Parse a color: `#RGB`, `#RRGGBB`, `#RRGGBBAA` (the alpha channel
/// prefixing, as Skia and zui expect), or an integer ARGB.
fn color(value: std.json.Value) ?u32 {
    switch (value) {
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
                // A hex digit by VALUE, not by position in the lookup table:
                // an indexOf-then-%-16 over "0..9a..fA..F" maps the uppercase
                // letters to 0..5 - turning "#FFFFFF" into 0xFF555555 gray.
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
        .integer => |i| return @as(u32, @truncate(@as(u64, @bitCast(i)))),
        else => return null,
    }
}

/// A node-level `cursor` prop: the pointer shape for elements that are not
/// plain clicks but still want one (a column divider's resize handle).
fn cursorFromJson(obj: std.json.ObjectMap) ?element_mod.Cursor {
    const v = obj.get("cursor") orelse return null;
    const name = str(v) orelse return null;
    if (std.mem.eql(u8, name, "hand")) return .hand;
    if (std.mem.eql(u8, name, "ibeam")) return .ibeam;
    if (std.mem.eql(u8, name, "hresize")) return .hresize;
    if (std.mem.eql(u8, name, "vresize")) return .vresize;
    if (std.mem.eql(u8, name, "arrow")) return .arrow;
    return null;
}

fn str(value: std.json.Value) ?[]const u8 {
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

fn num(value: ?std.json.Value) ?f32 {
    const v = value orelse return null;
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| @floatCast(f),
        else => null,
    };
}

fn boolVal(value: std.json.Value) bool {
    return switch (value) {
        .bool => |b| b,
        .integer => |i| i != 0,
        else => false,
    };
}
