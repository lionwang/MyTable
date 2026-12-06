# MyTable

A data-table / SQL workbench built as a **Zig multi-module project**: a Skia
UI framework, a TSX component runtime, and the apps that compose them.

## zsx: HTML-style markup and basic components

zui ships a set of **basic components modeled on HTML's tags**
(`src/zui/widgets/html`, one category per file) with the browser default
semantics — block flow, the heading scale, list indents, link styling — all
overridable through `style`. They are callable from Zig as `ui.html.*` and
from the markup layer as plain tags, so a `.zsx` file reads like HTML:

```tsx
export function App() {
  const count = signal(0);
  return () => (
    <div style={{ flexGrow: 1, backgroundColor: "#1e1e2e", padding: 28 }}>
      <h1 style={{ color: "#cdd6f4" }}>zsx</h1>
      <p style={{ color: "#a6adc8" }}>
        Rendered by <em>zui</em>, scripted with <code>QuickJS</code>.
      </p>
      <button variant="primary" onClick={() => count.set(count() + 1)}>
        clicked {count()} times
      </button>
      <stat-card label="Clicks" value={String(count())} />  {/* native */}
    </div>
  );
}
```

`<stat-card>` is the third way to call a component: the app registers
native Zig renderers in `Host.Config.components` and the markup drops them
in by tag name (the built-in tags, user TSX components and native ones
compose freely). Text styles cascade down the tree like CSS; every element
kind carries the mouse events, and `opacity` (0..1) fades a whole subtree.

```sh
zig build zsx         # the markup demo: tags + user + native components
```

See [docs/zsx.md](docs/zsx.md) for the tag table, attributes and limits.

## Layout

```
MyTable/
  build.zig            the whole module graph, wired in one place
  src/
    zui/               the UI framework (root.zig): Skia/GLFW window, flexbox
                       element diffing, widgets, the Skia C++ wrapper
                       (`zsk.cpp`, compiled with cl.exe) and GLFW
    zsx/               the TSX runtime (root.zig): a QuickJS engine thread, a
                       Solid-style reactive core, and the JSON snapshot →
                       zui bridge. Depends on: zui, components
    components/        shared components above zui (root.zig), used by zsx
                       and native apps alike: the editor model
                       (editor.zig), the text field (input/textarea
                       state + rendering + controlled sync),
                       button / image / canvas / p / span, scroll,
                       form, table, the SQL editor (highlighting +
                       completion), split panels, charts - and the
                       registry that maps TSX node types onto them
                       (ui.zig)
    engine/            the shared DuckDB engine (root.zig): the in-memory
                       database on its own worker thread + the `zsx.call`
                       host ops ("tables" / "query" / "samples")
    apps/
      zsx/             the markup example (tags + user + native components)
      gallery/         the shadcn/ui-style component gallery (tags + variants)
      mytable/         the DBeaver-style database manager (TSX UI, docked
                       navigator, query tabs, editor + result dock)
  vendor/              prebuilt Skia/DuckDB (fetched, not committed), GLFW
                       and QuickJS-ng sources, vendor.lock.json
  scripts/             build_component.mjs (TSX → JS), vendor.mjs (fetch and
                       verify the pinned prebuilt binaries)
  docs/                zsx.md (the TSX runtime), design notes
```

### Why the split

- `zui` is a pure framework: it never imports `zsx` or `components`, so any
  app can use it alone.
- `zsx` consumes zui's public module and adds the TypeScript world on top.
  Its `bridge.zig` / `input.zig` are intrinsic to it - they are the zsx side
  of the boundary, so no extra shim sits between zsx and zui.
- `components` exists because the editor's text model (lines, caret,
  selection, UTF-16 conversion, undo) was duplicated verbatim between the
  zsx `<Input>` bridge and the SQL editor. It is a sibling
  of `zsx` above zui, not a zsx↔zui bridge: `zsx/input.zig` and
  `components/sql_editor.zig` both build on `components.editor`, which
  keeps TSX-driven and native editors identical in behavior.

## Build & run

Two targets are supported:

- **Windows** uses the MSVC ABI (the prebuilt Skia libraries and the
  cl.exe-compiled wrapper require Visual Studio's "Desktop development with
  C++" workload).
- **Ubuntu 26.04 Wayland** builds natively and deliberately has **no X11
  backend**: GLFW is compiled with `_GLFW_WAYLAND` only, and zui sets the
  Wayland platform hint explicitly. Xorg / Xwayland is never used. See
  [docs/linux-wayland.md](docs/linux-wayland.md) for the Linux details.

The build needs prebuilt binaries that are **not committed** to the
repository: Skia's static libraries / ICU data, and DuckDB with MyTable's
extension set (MySQL, PostgreSQL, httpfs, Excel, JSON; Elasticsearch on
Windows). Their exact versions, download locations and SHA-256 checksums are
pinned in `vendor/vendor.lock.json`. Fetch and verify them once after
cloning:

```sh
npm i                          # esbuild for the .zsx → JS build step (Bun also works)
node scripts/vendor.mjs fetch  # or: zig build vendor
```

- Skia 0.81.0 comes from the `rust-skia/skia-binaries` release: MSVC
  `...-x86_64-pc-windows-msvc-d3d-gl-textlayout` on Windows and
  `...-x86_64-unknown-linux-gnu-gl-textlayout` on Linux.
- On Linux, DuckDB 2.0.1 is the official `libduckdb.so` plus pinned
  loadable extensions (`httpfs`, `mysql_scanner`, `postgres_scanner`,
  `excel`) downloaded by the vendor script. `docs/duckdb-2.0.md` documents
  the pins.
- The Windows DuckDB archive is attached to this repository's
  `vendor-duckdb-2.0.1` release.
- `node scripts/vendor.mjs check` verifies the worktree against the lock;
  `node scripts/vendor.mjs pack` rebuilds the Windows DuckDB archive.
  Offline: pass `--skia-archive <file>` / `--duckdb-archive <file>`.

```sh
zig build mytable           # the MyTable database manager (DBeaver-style workbench)
zig build zsx           # the zsx markup example
zig build gallery       # the shadcn/ui-style component gallery
```

### Ubuntu 26.04 (Wayland)

```sh
sudo apt install build-essential cmake ninja-build pkg-config \
  libwayland-dev wayland-protocols libxkbcommon-dev libdecor-0-dev \
  libfontconfig1-dev libfreetype-dev libharfbuzz-dev libexpat1-dev \
  libpng-dev libjpeg-dev libdbus-1-dev libcurl4-openssl-dev \
  libgl1-mesa-dev libegl1-mesa-dev
npm i
node scripts/vendor.mjs fetch
zig build mytable
./packaging/linux/build_deb.sh     # zig-out/deb/mytable_<version>_amd64.deb
```

`build_deb.sh` performs a ReleaseSafe build and installs the binary as
`/usr/bin/mytable`, with `libzsk.so`, `libduckdb.so` and the pinned DuckDB
extensions under `/usr/lib/mytable/`. The desktop entry and hicolor icons are
installed so GNOME can show the app icon and group windows by `mytable`.

Headless checks (drive the window through an event queue and assert on the
retained tree / framebuffer):

```sh
zig build mytable-check     # mytable: shell + docked rail, workspace tab
                          # restore, table tabs, column tree, projects dock,
                          # sidebar search, editor caret / popup / typing,
                          # menus, wizard, window buttons
```

Unit tests: `zig build test` (zui, components, zsx).

## The mytable app

`src/apps/mytable` is a **database manager modelled on DBeaver's layout** —
the menu/caption row directly over the docked navigator rail
(连接 / 项目 over a 文件 browser), the query tabs with the SQL editor and
the result dock, and the status bar — built on the same stack as the
workbench (TSX over zsx, the shared DuckDB engine behind `zsx.call`). The
chrome follows the shadcn neutral theme; the native SQL editor keeps its
VSCode palette.

- **顶部菜单行** — 文件 / 编辑 / 视图 / 连接 / SQL 编辑器 / 工具 / 帮助
  share one caption row with the minimize / maximize / close buttons
  (`<WindowBar>`); the empty stretch drags the window and a double press
  maximizes it (`AppConfig.center`). There is no separate action toolbar:
  the dock tabs and query tab strip start directly under this row, so the
  workbench gains the full vertical space. Global commands live in the
  menus, while the editor's SQL action bar carries the frequent ones.
- **左侧双面板（DBeaver 式 dock）** — the 连接 / 项目 dock tabs sit on a
  segmented shadcn strip; one search box filters both. Local and file
  sources nest connection → 表 → table → 列 → typed columns. MySQL / Doris
  connections follow DBeaver's object navigator: connection → 数据库 /
  用户 / 管理员 / 系统信息. 数据库 expands to the live database list
  (database → 表 / 视图 / 索引 / 存储过程 / 触发器 / 事件 → table, then the
  table's own detail groups 列 / 约束 / 外键 / 引用 / 索引 / 触发器 / 分区;
  views expose 列); 用户 lists the server accounts from `mysql.user`
  (double-click one for its `SHOW GRANTS`); 管理员 → 会话管理 and the
  系统信息 categories (会话状态 / 全局状态 / 会话变量 / 全局变量 / 引擎 /
  字符集 / 用户权限 / 插件) open a read-only result tab on double-click -
  a grid with 刷新, without the SQL editor. Expanding
  — or double-clicking — the connection loads the database list immediately;
  while the ATTACH runs the tree shows
  「正在连接…」, then 「正在加载数据库…」, then the database rows (an empty
  list is never shown mid-load). Every level is lazy: a group runs its
  `information_schema` query the first time it is opened and caches the
  rows (the trailing count appears afterwards). The metadata is fetched
  through DuckDB's `mysql_query('<attached-alias>', '<remote SQL>')`;
  opening a remote table runs a `mysql_query` SELECT limited on the MySQL
  side. Right-click a remote table for the DBeaver-style menu: 查看表
  (`SHOW CREATE TABLE`), 编辑数据, 生成 SQL (SELECT / DDL), 在 SQL 控制台
  中读取数据, 导出数据 (CSV / Parquet / Excel), 复制, 复制高级信息, 删除 /
  重命名 (confirmed, executed through `mysql_execute`), 刷新. Local tables
  offer 打开数据, 生成 SQL, 在 SQL 控制台中读取数据, 导出数据, 复制,
  复制高级信息 and 刷新. Connection rows keep 新建查询, 新建 / 编辑连接,
  从这里浏览, 重新连接, 断开连接, 复制名称, 复制高级信息, 刷新 and
  删除连接. The 项目 tab lists open scripts, local-table bookmarks and the
  data sources; the bottom 文件 dock is the two-column 名称 / 数据源
  browser for file views. Both docks collapse, and the whole rail collapses
  to an icon strip.
- **多查询标签页** — rounded table/script tabs (table tabs carry a grid
  mark, SQL scripts a clean code-file mark); the active tab lifts onto the
  editor surface with a hairline border, soft shadow and a brand-colored
  icon. The "+" opens a tab, each closes with its ✕, and the trash action
  closes all. Open tabs persist through `workspace_save` /
  `workspace_load` (`%APPDATA%\MyTable\mytable_workspace.json`) and restore
  — SQL included — on the next start. A restored SQL tab simply shows its
  saved text (no reload pane, no automatic execution); a restored **table**
  tab shows the reload pane until its source re-attaches, while a table
  opened after startup loads immediately.
- **表对象面板** — single- or double-clicking a table opens DBeaver's
  object tab (one tab per table) with **属性 / 数据** sub-tabs. 属性 shows
  the header form (MySQL: 引擎 / 排序规则 / 字符集 / 描述 / 自增 / 已分区 /
  行数; local: 类型 / 数据库 / Schema / 列数 / 估算行数 / 索引数), a category
  rail (MySQL: 列 / 约束 / 外键 / 引用 / 索引 / 触发器 / 分区 / DDL;
  local: 列 / DDL) and the selected category's grid. 数据 follows DBeaver's
  three-band table page: the top bar carries 显示 SQL (an on-demand generated
  SQL strip), the SQL-expression filter field and the 自动刷新 picker
  (5 / 10 / 30 s); the grid fills the middle; the bottom action bar has the
  刷新, the explicit 保存 / 回滚 pair, 新增行 / 删除行 / 复制行, the
  CSV / Parquet export menu, per-page size (50 / 100 / 200 / 500),
  first/prev/next/last navigation and the filtered-total status. Its
  scrollbars sit on the panel edges (the
  header stays pinned); clicking a row selects it and clicking a header
  selects the column. The header follows dbx: two lines (column name over
  its source type — MySQL's `COLUMN_TYPE`, e.g. `varchar(50)`), a fixed `#`
  row-number gutter that does not scroll horizontally, and ⇅ / funnel
  glyphs at the right edge. The sort glyph orders the server page through
  `ORDER BY`; the funnel (or a header right-click) opens 升序 / 降序 /
  本地值筛选 / 数据库值筛选 / 清除, where the value filters rewrite the
  WHERE expression. Both sides of a header separator carry an invisible
  10px resize strip: hovering either side shows the horizontal resize
  cursor, the separator itself keeps its normal border (no hover fill), and
  a captured drag keeps the resize cursor for the whole gesture.
  Double-clicking a cell edits it in place with the real text field
  (selection, clipboard, IME); Enter / Tab stages the value, Escape cancels,
  and leaving the cell stages it too — **nothing reaches the database until
  保存**. 回滚 drops every staged update, delete mark and draft row. 新增行
  appends an empty draft row (only filled columns enter the INSERT); 删除行
  marks the selected row for DELETE; 复制行 duplicates the selected row into
  a draft (all displayed values, ready for a key edit); 保存 applies
  updates/deletes by primary key and inserts the drafts in one exec, then
  refreshes the page in place. Right-clicking a cell opens 复制 / 粘贴 /
  复制行: 粘贴 reads the clipboard and stages the pasted value(s) — a TSV
  block fills several cells — through the same edit pipeline, never writing
  directly. Clicking away without changing the text is a no-op. Tables without a
  primary key reject updates/deletes but still accept inserts; views are
  read-only. Rows are virtualized to the visible window while the
  scrollbars keep the full extent.
- **编辑器 + 结果 dock** — the editor header is a DBeaver-style SQL action
  bar: 运行 / 执行计划 / 格式化 / 保存 / 导出 CSV·Parquet / 新建 / 清空
  and the A−/A+ font size control, with tooltips on the icon actions. On
  the right are DBeaver's execution-scope controls **in order**: 选择连接
  then 选择数据库, plus 设为默认. 运行 is disabled until both are chosen
  (local-only sessions fall back to memory.main). The chosen database becomes
  the execution scope: MySQL / Doris re-attach the source with
  `database="<chosen>"` (the scanner fixes its default database at ATTACH
  time and offers no `USE <schema>` switch), then run `USE "<alias>"`;
  Postgres runs `USE "<alias>"; USE "<database>"`, ES / S3 / file branches
  `USE memory; USE "<schema>"`, and the local database `USE memory; USE main`;
  choosing a detached saved connection re-attaches it first. On a
  MySQL / Doris scope the editor keeps reads on the attached catalog but
  routes write statements (INSERT / UPDATE / DELETE / CREATE / ALTER / DROP)
  through `mysql_execute` — the DuckDB scanner itself is read-only. New tabs
  inherit the active (or 设为默认) pair, and the choice is persisted in the
  workspace. Table-object tabs always query the local catalog. The
  native editor keeps completion against the catalog, Ctrl+Enter / F5
  运行, selection (drag / Shift+arrows / Ctrl+A), the steady current-line
  band and keyword-aware 格式化. Right-clicking the editor (with or without
  a selection) opens the DBeaver-style rich menu: 运行 (selected SQL when
  there is a selection, the whole buffer otherwise), 文件 / 格式 / 面板 /
  布局 submenus, SQL 上下文信息, 复制为源代码 / 复制选中的查询 / 用选中
  文本搜索, 剪切 / 复制 / 粘贴 / 全选, 撤销 / 保存 and 首选项. Clipboard
  edits and undo run against the native editor state; the panel closes on
  an outside press. The result dock has 结果 / 消息 tabs, row × column and
  duration statistics, CSV / Parquet export and the native grid (errors,
  running and empty states included). Its header borders resize columns;
  the grid is a read-only preview — unlike the table data panel, a
  double-click never opens the inline editor. Re-running the query is the
  only way the result changes. The grid's cell text is selectable: drag a
  range and right-click for 复制 / 全选 (the selection copies as TSV); the
  status and error messages are read-only selectable text with the same
  right-click menu. A non-query statement (CREATE / ALTER / INSERT /
  UPDATE / DELETE / ...) is reported as text — its affected rows and
  duration in the success state — never as a one-column grid, and on a
  MySQL / Doris scope those writes go to the server through
  `mysql_execute`.
- **连接管理** — 连接 → 新建连接… opens the two-step wizard (type cards
  with categories/search → connection info), with URL parsing, per-
  connection colors, password reveal, 保存密码, test connection, and
  TLS/SSL + advanced tabs for the host databases. 文件 handles local and
  remote files. Sources still persist as JSONL in
  `%APPDATA%\MyTable\sources.jsonl`, but a restart does **not** attach them
  automatically: a restored **table** tab shows DBeaver's 表数据需要重新加载
  pane until 刷新 (or Ctrl+R) runs the reconnect chain. A restored SQL editor
  tab shows its script without running it — the editor may hold several
  statements, including DDL / updates rather than a query. Tabs opened after
  startup are never deferred — double-clicking a table (or
  its right-click 查看表 / 编辑数据) attaches what it needs and loads its data
  directly, without refreshing the whole session. Local-only sessions keep
  loading directly. 断开连接 keeps the saved
  branch; expanding/selecting it later re-ATTACHes the source before any
  `mysql_query` runs instead of querying a missing catalog.
- **状态栏** — status + DuckDB + active source on the left; result rows ×
  columns, duration, UTF-8, transaction mode and theme on the right.
- **主题** — 视图 → 浅色主题 / 深色主题 flips the shadcn tokens and the
  native editor palette together.

```sh
zig build mytable         # run the window
zig build mytable-check   # headless check (seeds and restores the workspace)
```

## UI components (`src/ui`)

A shadcn/ui-flavoured TSX design system on top of zui, shared by the apps:

- **Form**: Button, Input, Textarea, Label, Checkbox, Switch, RadioGroup,
  Slider, Select, Combobox, InputOTP, Form, Toggle, ToggleGroup.
- **Display**: Card, Badge, Avatar, Alert, Separator, Skeleton, Progress,
  Table, DataTable, Typography, AspectRatio.
- **Navigation**: Tabs, Accordion, Collapsible, Breadcrumb, Pagination,
  Command, DropdownMenu, ContextMenu, Menubar, NavigationMenu, Sidebar.
- **Overlays**: Dialog, AlertDialog, Sheet, Drawer, Popover, Tooltip,
  HoverCard, Command palette, Toast / Sonner.
- **Data**: Calendar, DatePicker, Carousel, Resizable, ScrollArea, Chart.

The shadcn semantic tokens (background / foreground / card / popover /
primary / secondary / muted / accent / destructive / border / input / ring)
live in `src/ui/theme.ts`; both apps and components read the same signal.
mytable's palette is an adapter over it, so one theme toggle flips the whole
shell. The mytable editor action bar, connection wizard controls, sidebar,
result panel, status bar and menubar use the library; the menus are the
library `Menubar` and render
through the shared `<OverlayHost>`.

Under the hood zui grew what the components required: row flex-wrap and
box-model margins, box-shadow and focus rings, hover / focus / active style
states, anchor-positioned overlays that flip or clamp inside the viewport
(plus pointer-transparent layer boxes), a vector icon registry, disabled
Inputs and letter-spacing.

```sh
zig build gallery         # component gallery (light/dark)
zig build gallery-check   # headless check + screenshot_gallery.png
```

The native `<Table>` supports `resizable` header borders (the two adjacent
columns trade width) and `editable` body cells: a double-click mounts the
regular text field over the cell (`autofocus_force` claims the keyboard
once), Enter / Tab commit, Escape cancels, focus loss commits, and
`onCellEdit` receives `{"row","col","value","tag"}`. The two-axis
`<DataGrid>` has the same border drag and inline editor. Both grids
materialize only the rows in the scroll viewport (with spacers preserving
the full scroll extent), so column dragging and scrolling stay light even
on a 200-row result; a captured drag keeps the resize cursor even when the
pointer leaves the 8px border strip.

Known simplifications: no CSS transitions/animations, no focus trap or full
keyboard navigation, overlays are anchored in-tree (keep them outside
clipped scroll parents), toasts dismiss manually, and
Calendar/Carousel/InputOTP are functional subsets. The heavy renderers
(SqlEditor, native Table, two-axis DataGrid, Tree, Split, Chart, Input,
Slider) stay native and are wrapped from TSX.

Two base components came out of it: `ui.tree` (`zui/widgets/tree.zig` —
the expandable tree, driven controlled-style from TSX: the app passes the
visible items and receives `onSelect` / `onToggle` as label payloads) and
its zsx adapters `<Tree>` / `<Tabs>` (`components/tree.zig`, `tabs.zig`,
registered in the components registry like `Button` / `Split`), plus
`<WindowBar>` for apps that draw their own caption row.
`scripts/build_component.mjs` bundles multi-file components (bun stages
the `.zsx` entry next to the source; esbuild uses `build --bundle`).

## Data sources and cross-source SQL

mytable treats every data source the same way — a row in one catalog tree —
so joins across them are plain SQL. The vendored DuckDB build
(`vendor/duckdb`, **v2.0.1**) statically links **elasticsearch**,
**mysql_scanner**, **postgres_scanner**, **httpfs**（S3/HTTP）, **excel**
and **json** extensions; `libmariadb` and `libcurl` sit next to the
executable as runtime DLLs（工具菜单「扩展状态」可随时核对加载情况）.

| 来源 | 管理 | 下推 |
| --- | --- | --- |
| 本地表 | 引擎启动时植入的演示数据集（`sales` / `products` / `regions`） | 本地 |
| 本地文件 | 「打开本地文件…」: csv / tsv / parquet / xlsx / json 经 `read_csv_auto` / `read_parquet` / `read_xlsx` / `read_json_auto` 注册为 `files` schema 下的视图 | parquet 走行组裁剪 + 列裁剪，csv/xlsx 整表扫描 |
| 远程文件 | 「文件 → 打开远程文件…」（向导的远程文件类型）: `https://` 或 `s3://` 地址，格式按扩展名 | 同本地文件（httpfs 范围读） |
| MySQL | 「新建连接…」向导: `ATTACH 'host=.. port=.. user=.. password=.. database=..' AS 别名 (TYPE mysql)`，可带 `ssl_mode` / `ssl_ca` / `ssl_cert` / `ssl_key`；连接树再通过 `mysql_query(别名, …)` 读取该账号可见的全部数据库及其表/视图/索引/存储过程/触发器/事件 | ATTACH 库内的 SQL 仍可 filter / projection / limit 下推（EXPLAIN 可见）；目录树里跨库打开的表走 `mysql_query`（远端 `LIMIT 100`，其余过滤在本地 DuckDB）。编辑器的数据库选择会先 `USE memory` 再 `DETACH` + 以 `database=<所选库>` 重新 `ATTACH`（scanner 在 ATTACH 时固定默认库，不能靠 `USE` 切换） |
| PostgreSQL | 「新建连接…」向导: 同上，`TYPE postgres`（libpq dsn，数据库名走 `dbname=`），可带 `sslmode` / `sslrootcert` / `sslcert` / `sslkey` / `connect_timeout` | 同 mysql_scanner |
| Doris | 「新建连接…」向导: 走 MySQL 协议（FE 查询端口默认 9030），复用 mysql_scanner 与同一套 TLS 参数；对象树与 MySQL 相同 | 同 mysql_scanner（目录树跨库表走 mysql_query） |
| Elasticsearch | 「新建连接…」向导: 每连接一个 schema、每索引一个 `elasticsearch_query(...)` 视图（「列出索引」走 WinHTTP） | filter / projection / limit 下推（翻译成 Query DSL） |
| S3 / 对象存储 | 「新建连接…」向导: `CREATE SECRET (TYPE S3)` + 每个对象一个视图（「列出对象」用 `glob('s3://…')` 浏览 bucket）；MinIO 等自建端点填 endpoint + path URL 样式 | 同 parquet / csv |

连接、文件与认证信息以 JSONL 形式持久化在 `%APPDATA%\MyTable\sources.jsonl`，
下次启动自动重连；未勾选「保存密码」的连接不落盘密码，重连失败时会带着
已保存字段重新打开向导。顶部的 连接 →「断开 <名称>」只执行
`DETACH` / `DROP SCHEMA CASCADE` + `DROP SECRET` / `DROP VIEW` 并保留
记录；连接树的右键菜单提供「重新连接」和「删除连接」（删除才移除
`sources.jsonl` 记录）。

联合查询 = 直接在编辑器里写跨来源的 SQL，例如本地 CSV 与 PostgreSQL、
S3 上的 Parquet、Doris 拉平的指标表四方 JOIN；工具菜单的「查看执行计划
(EXPLAIN)」会打出物理计划，下推是否发生看远端扫描算子（`MYSQL_SCAN` /
`PG_SCAN` / `SEQ_SCAN` 上的 filter 注记等）。导出 CSV / Parquet / XLSX 走
`COPY (<查询>) TO '<文件>'`，与网格预览互不影响。

目录树的三段限定名（`<catalog>.<schema>.<table>`）就是查询键: 点击任
意表生成 `SELECT * FROM "memory"."main"."sales" LIMIT 100`，工具菜单
「生成 Join 示例」自动取第一个本地表和第一个其它来源生成 JOIN 模板
（有同名列时给等值连接，否则 CROSS JOIN 加注释）。

```sql
-- 本地表 x 本地表（products 与 sales 共享 product 列，等值连接）
SELECT l.*, r.region, r.amount
FROM "memory"."main"."products" AS l
JOIN "memory"."main"."sales" AS r
  ON l.product = r.product
LIMIT 20
```

连接失败会把 DuckDB 引擎的原始错误回显（无 MySQL / ES 服务器时很有
用）。无头验证见 `src/apps/mytable/check.zig`
（`zig build mytable-check`)：目录分组、文件源重连、连接失败回显、限定名
查询、跨源 JOIN、连接树右键菜单全程断言。

## Custom context menus

zui wires a right-click event through the whole stack. Any rect can carry
`oncontextmenu` (`ui.rect(.{ .oncontextmenu = ... })`; reconcile carries it
onto the retained node), and `App` turns a right-press into a
`MouseEvent{ .button = .right, .action = .press }` that bubbles up the hit
chain, deepest handler first.

TSX apps use the shadcn/ui **`<ContextMenu>`** component
(`src/ui/nav.tsx`): it wraps the content, receives that bubbled press, saves
the pointer, and registers the same `MenuList` / `MenuPanel` popover the
menubar uses through the overlay host. Icons, shortcuts, separators,
nested flyouts and the outside-click catcher are therefore one shared
implementation. MyTable wraps both the navigator tree and the SQL editor in
this component; the native tree/editor only report the row payload or the
selected SQL text, which feeds the menu items.

Native-only widgets (plain text fields, the gallery) can still call
`zui.widgets.openContextMenu(x, y, items)` with `ContextItem` rows; `App.frame`
appends that floating layer above the main tree. That primitive is the
fallback behind the shadcn component, not a second workbench menu.

## The event model

zui dispatches keyboard and mouse events the browser way — capture → target
→ bubble, `stopPropagation` / `stopImmediatePropagation` / `preventDefault`,
implicit pointer capture (a `mousedown` handler owns the gesture until
`mouseup`), click synthesized on the nearest common ancestor, dblclick from
the 500 ms / 4 px thresholds, and wheel keydown-gated char. The default
actions (wheel scrolls the nearest scroller, keydown gates char and Escape,
mousedown moves focus) only run when the event was not canceled.

Like Chromium / Firefox, input is coalesced per frame: consecutive pointer
moves keep only the latest coordinates (at enqueue and at drain), duplicate
positions are skipped, wheel deltas accumulate and a resize burst keeps the
final size. TSX signal writes inside one native event run through a `batch`
so a handler that touches several signals renders the component tree once.
The SQL editor keeps its live text outside the reactive tab list: typing
updates the native buffer and a non-reactive store, so no component render
or JSON commit happens per keystroke (run / format / save read the live
text). Undo snapshots coalesce per typing run, workspace writes are
throttled, and the run loop uses an 8 ms budget while input is recent
(display-paced) before backing off to ~30 Hz when idle. See
[docs/event-model.md](docs/event-model.md) for the full reference and the
old-handler migration table (`zig build test` covers it with dedicated
dispatch tests).

## Fonts

zui's text stack supports the full `element.Style` font surface: family,
size, weight, italic, letter spacing, line height, color, and underline /
strikethrough. System fonts (DirectWrite on Windows, FontConfig on Linux) resolve by name,
e.g. `"Consolas"` or `"Microsoft YaHei"`.

An app can also bundle its own TTFs - no system-wide install:

```zig
const zui = @import("zui");

// Fonts to load at startup, referenced by family name afterwards.
const fonts = [_]zui.App.FontSpec{
    .{ .name = "editor", .path = "fonts/JetBrainsMono-Regular.ttf" },
};

try zui.launchConfigured(Root, props, .{ .title = "app", .fonts = &fonts });
// or at runtime: application.loadFont("editor", "fonts/....ttf");
```

Then any style with `font_family = "editor"` - zui styles, or
`fontFamily: "editor"` in TSX - renders with the bundled typeface.
Load fonts during setup: the paragraph builders get their own copy of
the font collection each frame.

In TSX, the text components take font props through `style`
(`fontSize`, `color`, `fontWeight`, `fontFamily`, `letterSpacing`),
and `<Input>`, `<SqlEditor>` and `<Table>` accept a `fontFamily` prop
on top of it.
## The TSX toolchain

QuickJS evaluates plain ES, so TSX is compiled ahead of time by
`scripts/build_component.mjs` (Bun when on the PATH, esbuild from the dev
dependencies otherwise - `npm i` once, then offline). Plain `.js` components
need no toolchain. See [docs/zsx.md](docs/zsx.md) for the full runtime,
host-RPC and embedding documentation.

## Notes

- Logging in `src/zsx` and the headless checks writes straight to the Win32
  stderr handle (fd 2 on Linux): Zig 0.17's `std.debug.print` / `std.log`
  route through the debug `Io`, which intermittently deadlocks and then
  panics while printing the panic when the process's stderr is a pipe (a
  hello-world program reproduces it). `zig build test` uses the test runner's own output path,
  so run it with a console or redirect (`zig build test > log.txt 2>&1`) if
  it trips that. See `src/zsx/log.zig`.
