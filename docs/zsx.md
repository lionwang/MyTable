# zsx — HTML-style markup for zui

zsx is the markup layer of zui: the JSX vocabulary (what a `.zsx` / TSX
file writes) mapped onto a set of **basic components modeled on HTML's
tags**. A tag reads like the HTML it mirrors and renders with the same
default semantics — block flow, the browser heading scale, list indents,
the link styling — every one of them overridable through `style`.

The components live natively in zui (`src/zui/widgets/html/`, one
category per file) and are callable from Zig as `ui.html.*` — the
markup and the native calls render identically, through the same
components:

```zig
const ui = zui.widgets;      // native:  ui.html.h1(...)
const html = ui.html;        // markup:  <h1>…</h1>  (bridge.zig maps it)
```

```
.zsx markup ──h()──▶ JSON snapshot ──bridge.zig──▶ ui.html.* ──▶ zui Element tree
Zig render  ────────────────────────ui.html.* direct──────┘
```

## The tags

| tag | component | default semantics |
| --- | --- | --- |
| `div` | `containers.div` | block container; children stack vertically (`flexDirection: "row"` works — the style wins) |
| `span` | `containers.span` | inline container; a wrapping row (zui has no inline text flow, so mixed content wraps at element boundaries) |
| `p` | `text.p` | block paragraph, 1em vertical margins |
| `h1`…`h6` | `text.h1`…`h6` | the browser UA scale: 2 / 1.5 / 1.17 / 1 / 0.83 / 0.67 em, bold, em-based margins |
| `a` | `text.a` | primary color, underlined, hand cursor; `href` opens with the system handler (the browser, for URLs) |
| `img` | `media.img` | raster image, 64×64 when unsized; without `src` the `alt` text shows |
| `button` | `ui.button` | the zui button (hover / pressed / disabled); `variant` picks `default/primary/ghost/outline/danger` |
| `input` | zsx host editor | controlled single-line field (`value` / `onInput` / `onSubmit` / `placeholder`) |
| `textarea` | zsx host editor | the same editor forced multi-line (Enter newline, Ctrl+Enter submit) |
| `ul`, `ol`, `li` | `lists.*` | indented list; `ul` bullets with `•`, `ol` numbers its `li` items automatically |
| `table`, `tr`, `td`, `th` | `tables.*` | column of rows of equal-width flex cells; `th` bold with a rule (zui has no grid — a flex approximation) |
| `hr` | `containers.hr` | theme hairline with half-em margins |
| `br` | `text.br` | a newline |
| `strong`/`b`, `em`/`i`, `u`, `s`, `code` | `text.*` | bold / italic / underline / strikethrough / monospace-on-a-chip |
| `thead`, `tbody` | — | plain containers (no grid semantics) |

Unknown tag names still render as plain containers, so a newer markup
degrades gracefully on an older bridge.

## Attributes

Common attributes on every tag: `style` (the camelCase vocabulary in
`bridge.zig`), `id` (the reconcile key — `<input>` needs a stable one),
`key`, `onClick` (alias of the legacy `onPress`), `disabled`
(`button`). Per tag: `href` / `src` / `alt` / `type` / `value` /
`placeholder` / `variant` / `multiline` / `autofocus`, and the input
events `onInput(text)` / `onSubmit()`.

Text styles cascade: `color`, `fontSize`, `fontWeight`, `textAlign`,
`lineHeight`, `fontFamily`, `italic`, `underline`… set on an ancestor
flow into the text below unless the descendant sets its own — the way
CSS inheritance behaves (zui itself has no cascading; the bridge does
it while the tree builds).

Mouse events work on every kind: `<Text onClick>`, `<Img onClick>` and
the containers all dispatch like a rect (click bubbles up from the
deepest node, hover runs on ancestor chains). `opacity` (0..1) fades
the whole element — border, text, image and everything painted inside —
and multiplies down the subtree, the way CSS `opacity` nests.

## Positioning and glass

Overlays pin to the parent box, the CSS way:

```tsx
<View style={{ position: "relative" }}>
  <Text value="menu header" />
  <View style={{ position: "absolute", left: 0, top: 30, right: 0, bottom: 0 }}>
    <Text value="full-height scrim under the header" />
  </View>
</View>
```

`position: "absolute"` (default is `"relative"`) takes the element out
of the flow and pins it to the parent's content box; unset edges keep
the flow size, so `{ position: "absolute", left: 0, top: 0, right: 0,
bottom: 0 }` fills the parent and `position: "absolute"` alone overlays
the element at its flow position. Menus, dropdowns, modal scrims and
tooltips build on this — a full-bleed scrim element can both catch
clicks (close on outside press) and host the visible panel above it by
paint order (later siblings paint on top).

Glassmorphism is one style key: `glass: true` renders the element as a
frosted layer — a backdrop blur of whatever was painted behind it,
covered by a translucent tint — instead of a solid background:

```tsx
<View style={{ glass: { blur: 26, tint: "#E6FFFFFF" }, borderRadius: 8 }}>
```

`blur` is the backdrop's Gaussian sigma (CSS px), `tint` an `#RRGGBBAA`
wash. Omit either for the defaults (`blur: 14`, `tint: 0x8CFFFFFF`).
The backdrop blur makes a menu bar or dropdown read as *above* the
content while the content stays visible through it; it is canvas-only
(no window-level DWM blur), so the effect needs something painted
behind the element to be visible.

## Calling components from zsx

Three kinds of component callable from the same markup:

**1. Built-in tags** — the table above. `<h1>`, `<ul>`, `<button
variant="primary">` are bridge mappings onto `ui.html.*` / `ui.button`.

**2. User components** — plain functions, as anywhere in TSX:

```tsx
function Card(props: { title: string; children: any }) {
  return (
    <div style={{ background: "#181825", borderRadius: 12, padding: 16 }}>
      <h3 style={{ margin: 0 }}>{props.title}</h3>   {/* margin: 0 resets the default */}
      <div>{props.children}</div>
    </div>
  );
}

<Card title="Hi"><p>inside</p></Card>
```

**3. Native components** — register a Zig renderer in `Host.Config`;
the tag name then belongs to it (and wins over the built-ins):

```zig
var host = try zsx.Host.init(allocator, .{
    .components = &.{
        .{ .name = "stat-card", .render = StatCard.render },
    },
});
```

```tsx
<stat-card label="Clicks" value={String(count())} />
```

The binding receives the raw committed JSON node (`type`, `style`,
attributes, `children` as parsed values) and builds a zui element with
`ctx.arena` / `ctx.componentProps` like any render function — see
`src/apps/zsx/main.zig`.

## The native API

The same components straight from Zig (a full document page is
`ui.html.*` called natively):

```zig
const ui = zui.widgets;
const html = ui.html;

html.h1(ctx, .{ .style = .{ .color = fg }, .content = "zui html" }),
html.p(ctx, .{ .children = &.{
    ui.text(.{}, "plain, "),
    html.strong(ctx, .{ .content = "bold" }),
    html.a(ctx, .{ .href = "https://…", .content = "a link" }),
} }),
html.input(ctx, .{ .placeholder = "you@example.com", .buffer = email, .key = "email" }),
```

Stateful tags take the state from the caller like every zui widget:
`input` holds a `State(ui.InputBuffer)`. Text styles do **not**
cascade on the native path (set them per tag); the wrapper `<a>` is a
component because the click fires between frames and must read a
stable copy of `href`.

## Building

`.zsx` files ride the zsx toolchain — `scripts/build_component.mjs`
takes them like `.tsx` (Bun when installed, esbuild from the dev
dependencies otherwise):

```
zig build zsx           # run the markup demo window
```

## Scope and limits

- zui has no inline text flow: `<span>`/`<strong>`-style runs lay out
  in a wrapping row, so mixed content wraps at element boundaries.
- No grid: tables are equal-width flex rows; `thead`/`tbody` are plain
  containers.
- Form controls beyond text (`checkbox`, `radio`, `select`, `range`)
  are not mapped yet — the zui widgets exist (`ui.checkbox` etc.);
  they need a controlled-state registry like the editor's.
- The window uses GLFW: Win32 on Windows, native Wayland on Ubuntu 26.04.
