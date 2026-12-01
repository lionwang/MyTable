# zsx — TypeScript components for zui

zsx is the TypeScript layer of zui, modeled on [nsh](https://github.com/longbridge/nsh)
(Native Shell): an app's screens are authored in TSX, executed by an embedded
QuickJS engine on a dedicated thread, and rendered by zui through a mount
protocol. The whole app can be written in TypeScript, or a TSX module can be
one screen of a larger Zig app.

```
TypeScript component ──┐
    (TSX, compiled     │
     at build time)    ▼
                 ┌──────────────────────────────────────────┐
                 │ Host  (`src/zsx/host.zig`)               │
                 │   engine thread: QuickJS (`vm.zig`)      │
                 │   + the runtime (`ts/zsx.js`):           │
                 │     signal / memo / effect / mount       │
                 └───────────┬──────────────────────────────┘
                     JSON    │   press events (handler ids)
                 snapshot    ▼
                 ┌──────────────────────────────────────────┐
                 │ bridge (`bridge.zig`)                    │
                 │   JSON tree → zui Element tree           │
                 └──────────────────────────────────────────┘
```

nsh sends incremental `MountItem`s to platforms whose retained view trees are
expensive to rebuild. zui diffs a fresh element tree every frame, so zsx
replaces the batch with a whole-tree JSON snapshot plus zui's own
reconciliation — an order of magnitude less protocol at the cost of
re-serializing the tree per commit (fine for application-scale UIs; the
incremental protocol is a later optimization).

## Layout

```
src/zsx/
  zsx.zig         library root: Host, Config, Vm
  host.zig        the engine thread: QuickJS lifecycle, the inbox (UI
                  →engine) and the snapshot (engine→UI), event routing
  vm.zig          a thin Zig wrapper over the QuickJS C API
  bridge.zig      the JSON snapshot → zui Element tree converter
  ts/
    zsx.js        the TypeScript runtime: the reactive core (a small
                  Solid-style graph), the `h` JSX factory, `mount`
    zsx.d.ts      ambient types for components (JSX included)
tests.zig         unit tests (no window, no GPU)
examples/zsx/
  app.tsx         the counter: the same example as nsh's, in TSX
  main.zig        the app: Host + zui.launch
  check.zig       the headless check (drives a click, reads the framebuffer)
examples/zui_studio/
  app.tsx         the studio UI in TSX (sidebar, SQL editor, result grid)
  engine.zig      the DuckDB worker thread and the seeded demo data
  host_ops.zig    the zsx.call handlers: tables / samples / query + the
                  FIFO that serializes them onto the single-query engine
  main.zig        Host + CallHandler + zui.launch
  check.zig       the headless check: query round trip, result grid, editor
scripts/
  build_component.mjs  TSX → JS at build time (Bun if installed, esbuild
                       from the dev dependencies otherwise)
vendor/quickjs/   QuickJS-ng C sources, compiled with MSVC's cl.exe
```

## Quick start

```sh
zig build zsx              # run the TSX counter window
zig build zsx-check        # headless check: click, re-render, readback
zig build ts-studio        # run the DuckDB data studio (TSX UI, native engine)
zig build ts-studio-check  # headless check: query round trip + editor
zig build test             # unit tests (zui's and zsx's)
```

A zui app embeds zsx with four lines:

```zig
const zsx = @import("zsx");

var host = try zsx.Host.init(std.heap.page_allocator, .{});
defer host.deinit();
try host.load(app_js);        // plain JS; TSX is compiled by the toolchain

const Root = struct {
    pub const Props = struct { host: *zsx.Host };   // not a bare pointer:
                                                    // zui boxes the root props
    pub fn render(ctx: *zui.Context, props: Props) zui.Element {
        return props.host.element(ctx);
    }
};
try zui.launch(Root, .{ .host = host });
```

`Host.init` starts the engine thread and evaluates the runtime (embedded from
`ts/zsx.js`); `host.load` evaluates component code (plain JS works with no
bundler at all — the runtime's globals are already in place). Live updates
reduce to `host.load` again; `host.loadFile` loads from disk.

## Authoring components

Components are plain ES scripts. The runtime provides `signal`, `memo`,
`effect`, `h`, `mount`, and the `View`/`Text`/`Img` intrinsics as globals; the
JSX transform emits `h(...)` calls. Types come from `zsx.d.ts`.

```tsx
/// <reference path="../../src/zsx/ts/zsx.d.ts" />

export function App() {
  // Setup runs once: this is where signals live.
  const count = signal(0);
  // The render closure re-runs whenever count changes.
  return () => (
    <View style={{ flexGrow: 1, backgroundColor: "#1e1e2e", gap: 24 }}>
      <Text style={{ color: "#eaeaea", fontSize: 64 }}>{count()}</Text>
      <View onPress={() => count.set(count() + 1)}>
        <Text>+1</Text>
      </View>
    </View>
  );
}

mount(App);
```

Stateless components (props in, vdom out) can be nested directly in JSX.
Stateful ones must own their signals at the top: the setup returns the render
closure once, and only the closure re-runs on invalidation. Re-running the
setup would build a fresh signal world and detach the handlers from the state
they mutate — the same rule components in Solid and nsh follow.

### Reactivity

A small Solid-style graph (in `ts/zsx.js`): reading a signal inside a
render/effect subscribes to it; writes notify subscribers in snapshot order.
Memos cache and propagate only on change; effects re-run and return a
disposer. Diamonds may run an effect twice (the last render wins) — batching
is a later refinement.

### Styles

The style object is the zui flexbox vocabulary in camelCase; `bridge.zig`
maps every key onto a zui `Style` field (unknown keys are ignored, so newer
runtimes degrade gracefully): `flexDirection`, `flexGrow`, `flexShrink`,
`flexBasis`, `gap`, `alignItems`, `alignSelf`, `justifyContent`, `wrap`,
`padding`, `margin`, `border`, `borderColor`, `borderRadius`, `overflow`,
`width`/`height` and the min/max variants, `backgroundColor`, `color`,
`opacity` (whole-element fade, 0..1 — multiplies down the subtree like CSS),
`fontSize`, `fontWeight`, `lineHeight`, `fontFamily`, `maxLines`, `noWrap`,
`textAlign`, `italic`, `underline`, and `scroll` (a container pinned to its
bottom, for lists).

Colors are `#RGB`, `#RRGGBB` or `#RRGGBBAA` (alpha prefixed, as Skia and zui
expect). `padding`/`margin` accept a number, `[v]`, `[v, h]`, `[l, t, r, b]`,
or `{ left, top, right, bottom }`.

### Images

`<Img src="path/to.png" />` — `src` is a path resolved by zui's image cache
(relative to the executable, as `AppConfig.icon` is).

### Input

`<Input>` is a controlled single- or multi-line text field. The editing state
(text, caret, undo history) is kept by the host's native editor
(`zsx/input.zig`, a zui component) keyed by the node's `key`, so the node
needs a stable `key` to keep that state across renders:

```tsx
<Input
    key="sql"
    value={sql()}
    onInput={(text) => setSql(text)}
    onSubmit={() => run(sql())}
    placeholder="SELECT …"
    multiline
    autofocus
/>
```

`value` is the controlled text; when it changes outside the editor (a
programmatic `setSql`) the field adopts it with the caret at the end, while
edits typed into the field are posted back through `onInput`. `onSubmit`
fires on Enter (single-line) or Ctrl+Enter / F5 (multiline).

Editing happens natively, where glyph measurement and the clipboard live:
click to place the caret, drag (or Shift + arrows / Home / End) to select,
Ctrl+A selects all, arrows / Home / End / Backspace / Delete to move and
edit, Ctrl+V pastes (replacing the selection), Ctrl+C copies the selection
(or the whole field when nothing is selected), Ctrl+X cuts, Ctrl+Z undoes,
Tab inserts spaces. Typing or pasting replaces the selection. The wheel
scrolls long content (the caret can scroll out of view, like the native
studio's editor).

Chinese input renders inline: while an IME is composing, the preedit (the
pinyin, then the chosen hanzi) shows underlined right at the caret, and the
committed characters join the text when a candidate is picked. Clicks into
the field are ignored while composing - the IME owns the interaction then.

The IME's own windows are suppressed at the Win32 level (`window.zig`'s
window-procedure subclass): `WM_IME_SETCONTEXT` drops the composition
window flag, and `WM_IME_STARTCOMPOSITION` / `WM_IME_COMPOSITION` are
handled without reaching the default procedure, so the pinyin is painted
*only* inside the editor - never a second time by the OS. The candidate
list stays with the OS, but `ime.setCaret` (called every frame from the
focused element's caret bar) pins its composition and candidate forms at
the caret bar's bottom edge - the character bottoms - in *client*
coordinates (the IMC forms' `ptCurrentPos` is window-relative per MSDN;
screen-space values double-offset the list away from the editor). The list
therefore opens right below the pinyin being typed and follows it as the
preedit grows.

When a typing session misbehaves (the candidate list drifting, or the
caret landing wrong after a commit), set `ZUI_IME_TRACE=1` and run the
app: the IME messages, every preedit change and every committed character
land in `zui_ime.log` next to the executable, which is usually enough to
see what the engine actually did.

## Host RPC

Components talk to native code through `zsx.call`, which returns a promise:

```tsx
const reply = await zsx.call("query", { sql: "SELECT 1" });
const rows = JSON.parse(reply);
```

The op name and payload cross to the engine thread as a native call
(`__zsx_host_request(op, payload, seq)` in `host.zig`), the app registers a
`CallHandler` in `Host.Config`, and replies come back through
`Host.postReply(seq, ok, json)` from any thread. The engine thread resolves
the promise, and promise reactions are pumped after every inbox message — a
host that never calls `JS_ExecutePendingJob` silently drops every `then`.

`examples/zui_studio` is the reference wiring: the app registers ops
`tables` / `samples` / `query`, the payload is `{"sql": "..."}`, and the
replies are JSON the component parses straight into the grid. `zsx.log` is
the plain logging escape hatch.

## Example: zui_studio

`examples/zui_studio` is the nsh mixed model in miniature — the whole UI is
TSX (`app.tsx`), the data engine is native: a DuckDB worker thread
(`engine.zig`) seeded with regions/products/sales tables, reached through the
host ops above. The ops layer serializes calls: DuckDB runs one query at a
time, so a FIFO of pending `(seq, sql)` jobs submits the next query when the
running one completes, and the seq is only consumed when a completion is
actually delivered (a poll that returns null must not orphan the promise).

Build and run with `zig build ts-studio`; the headless check
`zig build ts-studio-check` boots the app, waits for the table list and the
first sample query's result grid (the `avg_amount` column only exists after
the query round-tripped through DuckDB and back into the tree), then types
into the SQL editor through the input path and verifies the tree follows.

## The build-time toolchain

QuickJS evaluates plain ES, so TSX is compiled ahead of time by
`scripts/build_component.mjs`: Bun's bundler when it is on the PATH (fastest),
esbuild from the dev dependencies otherwise (`npm i` once, then offline). The
generated Zig file inlines the JS as a string literal, and the app imports it
as the `zsx_app_js` module. Plain `.js` components need no toolchain.

## Embedding QuickJS

The vendored QuickJS-ng sources are compiled with MSVC's cl.exe, exactly like
`zsk.cpp` — quickjs.c is C11 and links the dynamic CRT, so Zig's clang cannot
build it either. `build.zig` compiles the four objects (`quickjs`, `dtoa`,
`libregexp`, `libunicode`) through a batch file that calls `vcvars64.bat`; the
cl flags travel as command-line arguments (not inside the batch), so a flag
change re-hashes the step instead of reusing stale objects. `/GS-` keeps the
MSVC range-check helpers out of the objects: they would pull in `gs_report.obj`
from the static VC startup, which also defines `__report_gsfailure` and
collides with the vcruntime DLL import.

The `quickjs` module is a `translate-c` of `quickjs.h` over the MSVC/SDK
system headers (zui's `nativeIncludeDirs`); note that quickjs-ng's default
build `#define`s `JSValueConst` to plain `JSValue` (the `JS_CHECK_JSVALUE`
mode that makes it a distinct pointer type does not produce working code), so
values cross the ABI by value — see `vm.zig`.

## Testing

`zig build test` covers the bridge: tree shape, children, handler ids, the
style mapping, the color parser and the broken-node fallback. `zig build
zsx-check` is the integration check: it starts the host, mounts the TSX
counter, clicks the "+1" button programmatically (the event travels UI thread
→ inbox → engine thread → `__zsx_dispatch` → signal update → new snapshot →
reconciliation), then reads the framebuffer back and verifies the palette.
`zig build ts-studio-check` does the same for the studio: query round trip,
result grid, editor typing, external value adoption and selection editing.

Note: Zig 0.17's `std.debug.print` / `std.log` route through the debug `Io`,
which in this toolchain intermittently deadlocks and then panics while
printing the panic when the process's stderr is a pipe (how a build runner
or CI consumes the output - a hello-world program reproduces it). Every log
call under `src/zsx` therefore writes straight to the Win32 stderr handle
(`src/zsx/log.zig`), and the headless checks do the same; `zig build test`
itself still uses the runner's own output path, so run it with a console or
redirect (`zig build test > log.txt 2>&1`) when it trips the bug.

## Current scope

Windows only (zui has no other backend yet), v0.1 of the component model:
View/Text/Img/Input plus the HTML-style tags (`div`, `p`, `h1`..`h6`, `a`,
`img`, `button`, `input`, `textarea`, `ul`/`ol`/`li`, `table`/`tr`/`td`/`th`,
`hr`, `br` and the formatting runs — see [zsx.md](zsx.md)), `onPress` /
`onClick` and the input events, the style subset above, the native component
registry (`Host.Config.components`), and the host RPC. Navigation, the
incremental mount protocol, hot updates, signed packages and the sandbox
capabilities file are the obvious next steps toward nsh parity.
