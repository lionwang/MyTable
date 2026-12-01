//! zsx unit tests: the JSON bridge (tree shape, children, handlers), the
//! style mapping (flex, box, text, colors) and the placeholder views. No
//! window and no GPU: the bridge turns snapshots into elements directly.

const std = @import("std");
const zui = @import("zui");
const bridge = @import("bridge.zig");

const Element = zui.Element;
const Style = zui.element.Style;

/// A fake render context: the bridge only uses its arena, so a hand-made
/// context against a temporary arena is all the setup it needs. The bridge
/// takes a pointer, so the context lives in the caller's frame.
fn testCtx(arena: std.mem.Allocator, storage: *zui.Context) *zui.Context {
    storage.* = .{
        .arena = arena,
        .node = undefined,
    };
    return storage;
}

test "bridge: a bare text node" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(undefined, ctx,
        \\{"type":"Text","style":{"color":"#eaeaea","fontSize":18},"text":"hello"}
    );
    try std.testing.expect(el == .text);
    try std.testing.expectEqualStrings("hello", el.text.content);
    try std.testing.expectEqual(@as(u32, 0xFFEAEAEA), el.text.style.color);
    try std.testing.expectEqual(@as(f32, 18), el.text.style.font_size);
}

test "bridge: a view with flex and padding" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(undefined, ctx,
        \\{"type":"View","style":{"flexGrow":1,"backgroundColor":"#1e1e2e","padding":24,"justifyContent":"center"},"children":[]}
    );
    try std.testing.expect(el == .rect);
    try std.testing.expectEqual(@as(f32, 1), el.rect.style.flex_grow);
    try std.testing.expectEqual(@as(u32, 0xFF1E1E2E), el.rect.style.background);
    try std.testing.expectEqual(@as(f32, 24), el.rect.style.padding.left);
    try std.testing.expectEqual(zui.element.Justify.center, el.rect.style.justify_content);
}

test "bridge: nested children keep their styles" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(undefined, ctx,
        \\{"type":"View","style":{"flexDirection":"row","gap":12},
        \\ "children":[
        \\   {"type":"Text","style":{"color":"#ffffff"},"text":"a"},
        \\   {"type":"Text","style":{"color":"#000000"},"text":"b"}
        \\ ]}
    );
    try std.testing.expectEqual(@as(usize, 2), el.rect.children.len);
    try std.testing.expect(el.rect.children[0] == .text);
    try std.testing.expectEqualStrings("b", el.rect.children[1].text.content);
    try std.testing.expectEqual(zui.element.Direction.row, el.rect.style.direction);
    try std.testing.expectEqual(@as(f32, 12), el.rect.style.gap);
}

test "bridge: colors in the three hex widths" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(undefined, ctx,
        \\{"type":"View","style":{"backgroundColor":"#abc","color":"#11223344","borderColor":"#ff8800"},"children":[]}
    );
    try std.testing.expectEqual(@as(u32, 0xFFAABBCC), el.rect.style.background);
    try std.testing.expectEqual(@as(u32, 0x11223344), el.rect.style.color);
    try std.testing.expectEqual(@as(u32, 0xFFFF8800), el.rect.style.border_color);
}

test "bridge: uppercase hex letters are 10..15, not 0..5" {
    // A regression: the parser once looked each digit up in
    // "0123456789abcdefABCDEF" and took index % 16, which mapped
    // A..F to 0..5 - so "#FFFFFF" parsed as 0xFF555555 (gray) and
    // "#2563EB" as 0xFF256341 (brown).
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(undefined, ctx,
        \\{"type":"View","style":{"backgroundColor":"#FFFFFF","color":"#2563EB"},"children":[]}
    );
    try std.testing.expectEqual(@as(u32, 0xFFFFFFFF), el.rect.style.background);
    try std.testing.expectEqual(@as(u32, 0xFF2563EB), el.rect.style.color);
}

test "bridge: edges as array and object" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(undefined, ctx,
        \\{"type":"View","style":{"margin":[12,8],"padding":{"left":4,"top":2},"border":1},"children":[]}
    );
    try std.testing.expectEqual(@as(f32, 12), el.rect.style.margin.top);
    try std.testing.expectEqual(@as(f32, 8), el.rect.style.margin.right);
    try std.testing.expectEqual(@as(f32, 4), el.rect.style.padding.left);
    try std.testing.expectEqual(@as(f32, 2), el.rect.style.padding.top);
    try std.testing.expectEqual(@as(f32, 1), el.rect.style.border.left);
}

test "bridge: a snapshot broken midway still builds the rest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    // The second child is not an object: it is skipped, the first survives.
    const el = try bridge.buildElement(undefined, ctx,
        \\{"type":"View","style":null,"children":[
        \\  {"type":"Text","style":null,"text":"survivor"},
        \\  "not-a-node"
        \\ ]}
    );
    try std.testing.expectEqual(@as(usize, 1), el.rect.children.len);
    try std.testing.expectEqualStrings("survivor", el.rect.children[0].text.content);
}

test "bridge: invalid JSON fails the build" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    try std.testing.expectError(
        error.InvalidSnapshot,
        bridge.buildElement(undefined, ctx, "{not json"),
    );
}

// The HTML-style tags (zsx markup) and the native component registry
// ----------------------------------------------------------------------

const Host = @import("host.zig").Host;
const skia = zui.skia;

/// A host good enough for the bridge to build handler boxes and input
/// state against: only the config, the handler arenas and the input
/// registry are touched.
fn fakeHost(storage: *Host) *Host {
    storage.* = .{
        .alloc = std.testing.allocator,
        .config = .{},
    };
    storage.handler_arenas = .{
        std.heap.ArenaAllocator.init(std.testing.allocator),
        std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    return storage;
}

fn deinitFakeHost(host: *Host) void {
    host.handler_arenas[0].deinit();
    host.handler_arenas[1].deinit();
    host.inputs.deinit(std.testing.allocator);
}

test "bridge: an h1 gets the browser scale and bolds its text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(null, ctx,
        \\{"type":"h1","text":"Title"}
    );
    try std.testing.expect(el == .rect);
    try std.testing.expectEqual(@as(f32, 32), el.rect.style.font_size);
    try std.testing.expectEqual(skia.FontWeight.bold, el.rect.style.font_weight.?);
    // 0.67em around the box.
    try std.testing.expect(el.rect.style.margin.top > 20 and el.rect.style.margin.top < 23);
    // The text child carries the resolved text styles.
    try std.testing.expect(el.rect.children[0] == .text);
    try std.testing.expectEqualStrings("Title", el.rect.children[0].text.content);
    try std.testing.expectEqual(@as(f32, 32), el.rect.children[0].text.style.font_size);
    try std.testing.expectEqual(skia.FontWeight.bold, el.rect.children[0].text.style.font_weight.?);
}

test "bridge: a p inherits its color onto the text and gets margins" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(null, ctx,
        \\{"type":"p","style":{"color":"#f38ba8"},"text":"hello"}
    );
    try std.testing.expect(el == .rect);
    try std.testing.expectEqual(@as(f32, 32), el.rect.style.margin.vertical());
    try std.testing.expect(el.rect.children[0] == .text);
    try std.testing.expectEqual(@as(u32, 0xFFF38BA8), el.rect.children[0].text.style.color);
}

test "bridge: text styles cascade down the tree" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(null, ctx,
        \\{"type":"div","style":{"color":"#a6e3a1","fontSize":20},"children":[
        \\  {"type":"p","children":[ {"type":"Text","text":"deep"} ]}
        \\]}
    );
    const p = el.rect.children[0];
    const text = p.rect.children[0];
    try std.testing.expectEqual(@as(u32, 0xFFA6E3A1), text.text.style.color);
    try std.testing.expectEqual(@as(f32, 20), text.text.style.font_size);
}

test "bridge: ol numbers its li items, ul bullets them" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(null, ctx,
        \\{"type":"ol","children":[
        \\  {"type":"li","text":"one"},
        \\  {"type":"li","text":"two"},
        \\  {"type":"div","text":"not an item"}
        \\]}
    );
    try std.testing.expect(el == .rect);
    try std.testing.expectEqual(@as(usize, 3), el.rect.children.len);
    const li1 = el.rect.children[0];
    try std.testing.expect(li1 == .rect);
    try std.testing.expectEqualStrings("1.", li1.rect.children[0].text.content);
    const li2 = el.rect.children[1];
    try std.testing.expectEqualStrings("2.", li2.rect.children[0].text.content);
    // The non-li child passes through unmarked.
    try std.testing.expect(el.rect.children[2] == .rect);

    const ul = try bridge.buildElement(null, ctx,
        \\{"type":"ul","children":[{"type":"li","text":"x"}]}
    );
    try std.testing.expectEqualStrings("•", ul.rect.children[0].rect.children[0].text.content);
}

test "bridge: a span lays its children out inline" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(null, ctx,
        \\{"type":"span","children":[{"type":"Text","text":"a"},{"type":"Text","text":"b"}]}
    );
    try std.testing.expect(el == .rect);
    try std.testing.expectEqual(zui.element.Direction.row, el.rect.style.direction);
    try std.testing.expect(el.rect.style.wrap);
}

test "bridge: table rows and cells" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(null, ctx,
        \\{"type":"table","children":[
        \\  {"type":"tr","children":[
        \\    {"type":"th","text":"A"},
        \\    {"type":"td","text":"B"}
        \\  ]}
        \\]}
    );
    try std.testing.expect(el == .rect);
    try std.testing.expectEqual(zui.element.Direction.column, el.rect.style.direction);
    const tr = el.rect.children[0];
    try std.testing.expectEqual(zui.element.Direction.row, tr.rect.style.direction);
    const th = tr.rect.children[0];
    try std.testing.expectEqual(skia.FontWeight.bold, th.rect.style.font_weight.?);
    try std.testing.expect(th.rect.style.border.bottom == 1);
    const td = tr.rect.children[1];
    try std.testing.expectEqual(@as(f32, 1), td.rect.style.flex_grow);
    try std.testing.expectEqualStrings("B", td.rect.children[0].text.content);
}

test "bridge: a link is underlined with a click handler" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    var host_storage: Host = undefined;
    const host = fakeHost(&host_storage);
    defer deinitFakeHost(host);
    const el = try bridge.buildElement(host, ctx,
        \\{"type":"a","href":"https://example.com","onClick":7,"text":"click"}
    );
    // `a` is a hook component (the click opens `href` between frames), so
    // the link styling lives in its render; the build carries the args.
    try std.testing.expect(el == .component);
    try std.testing.expectEqualStrings("htmlA", el.component.name);
    const args: *zui.widgets.html.LinkArgs = @ptrCast(@alignCast(el.component.props.?));
    try std.testing.expectEqualStrings("https://example.com", args.href);
    try std.testing.expect(args.onclick != null);
    try std.testing.expectEqualStrings("click", args.content);
}

test "bridge: button takes its label from the text children and the variant" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(null, ctx,
        \\{"type":"button","variant":"primary","children":[{"type":"Text","text":"Click me"}]}
    );
    try std.testing.expect(el == .component);
    try std.testing.expectEqualStrings("button", el.component.name);
    const args: *zui.widgets.ButtonArgs = @ptrCast(@alignCast(el.component.props.?));
    try std.testing.expectEqualStrings("Click me", args.label);
    try std.testing.expectEqual(zui.widgets.ButtonVariant.primary, args.variant);
}

test "bridge: a textarea is a multiline input keyed by id" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    var host_storage: Host = undefined;
    const host = fakeHost(&host_storage);
    defer deinitFakeHost(host);
    const el = try bridge.buildElement(host, ctx,
        \\{"type":"textarea","id":"note","text":""}
    );
    try std.testing.expect(el == .component);
    try std.testing.expectEqualStrings("zsxInput", el.component.name);
    const st = host.inputs.map.get("note").?;
    try std.testing.expect(st.field.multiline);
}

fn noopComponent(ctx: *zui.Context, node: std.json.Value) zui.Element {
    _ = ctx;
    _ = node;
    return .{ .none = {} };
}

test "bridge: a registered native component takes its tag" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    var host_storage: Host = undefined;
    const host = fakeHost(&host_storage);
    defer deinitFakeHost(host);
    host.config = .{ .components = &.{
        .{ .name = "data-grid", .render = noopComponent },
    } };
    const el = try bridge.buildElement(host, ctx,
        \\{"type":"data-grid","label":"x"}
    );
    try std.testing.expect(el == .component);
    try std.testing.expectEqualStrings("data-grid", el.component.name);
}

test "bridge: an unknown tag is still a container" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(null, ctx,
        \\{"type":"FancyWidget","style":{"padding":4},"children":[{"type":"Text","text":"x"}]}
    );
    try std.testing.expect(el == .rect);
    try std.testing.expectEqual(@as(f32, 4), el.rect.style.padding.left);
}

test "bridge: opacity maps onto the style" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    const el = try bridge.buildElement(null, ctx,
        \\{"type":"View","style":{"opacity":0.4}}
    );
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), el.rect.style.opacity, 0.001);
    // Out-of-range values clamp.
    const el2 = try bridge.buildElement(null, ctx,
        \\{"type":"View","style":{"opacity":9}}
    );
    try std.testing.expectEqual(@as(f32, 1), el2.rect.style.opacity);
}

test "bridge: a text node carries its own click handler" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var ctx_storage: zui.Context = undefined;
    const ctx = testCtx(arena.allocator(), &ctx_storage);
    var host_storage: Host = undefined;
    const host = fakeHost(&host_storage);
    defer deinitFakeHost(host);
    const el = try bridge.buildElement(host, ctx,
        \\{"type":"Text","text":"tap","onClick":3}
    );
    try std.testing.expect(el == .text);
    try std.testing.expect(el.text.onclick != null);
    try std.testing.expect(el.text.cursor == .hand);
}

