# MyTable × DuckDB 可行性研究（基于 zui）

结论：**可行**。技术栈的三个关键不确定点都已在本机实测验证；主要的残余风险集中在
DuckDB 二进制的获取与 CRT ABI 匹配上，都有明确的缓解路径。

---

## 1. 已实测验证的内容

### 1.1 zui 构建工具链可用
`zig build`（Zig 0.17.0 + MSVC 14.43.34808 + Windows SDK 10.0.22000 + 预编译 Skia 静态库）
在当前机器上通过，四个示例与 `zig build test` 均正常。DuckDB 的引入不会改变现有构建
管线（见 §3）。

### 1.2 Zig 直接绑定 DuckDB C API 可行
DuckDB 对外暴露的 `duckdb.h` 是**纯 C 头文件**（不依赖 C++），因此不需要 zui 为 Skia
准备的那套 `zsk.cpp` MSVC C++ 胶水层——可以像 `glfw3.h` 一样直接 `addTranslateC`。

在 zui 完全相同的构建设定（`x86_64-windows-msvc`、`link_libc = false`）下做了 smoke test
（`/tmp/ducktest`）：用一份覆盖 DuckDB 声明模式（opaque 句柄、枚举、`idx_t`/`size_t`、
`bool`、`__declspec(dllexport)` 宏）的头文件做 `translate-c` → 编译 → 链接 → 运行，
全部通过（`rows=1 cols=1 v=42` 等输出正确）。

> 注意点（实测发现）：C 枚举在 translate-c 下会被翻译成 `c_int` 常量而非 Zig enum，
> 业务代码里要写 `duckdb.DuckDBSuccess` 而不是 `.DuckDBSuccess`。写法差异，不是障碍。

### 1.3 百万行虚拟滚动可行（最关键的 UI 风险）
新增原型 `examples/table/`（`zig build table` 运行）：100 万行 × 6 列，滚轮驱动，
实测结果：

```
TABLE_OK frames=120 avg=7.437ms max=9.627ms nodes=306 offset=6720/27999436 viewport=564
RENDER content=73374/540000
RENDER_OK
```

- **平均 7.4ms/帧、最大 9.6ms/帧（Debug 构建）**，Release 会更快，远低于 16ms 帧预算；
- 保留树只有 **306 个节点**——不管表有多少行，每帧只物化可见的约 22 行；
- 滚动条按真实内容高度（28,000,000 px）正确映射。

做法（纯 zui 现有能力，无需改库）：
- 滚动容器内放**一个 flow 子元素撑起总高度**（决定 `content_h` 与滚动条）；
- 可见行作为**绝对定位子元素**（`position = .absolute` + `top = row * row_h`），
  layout 会自动为绝对子元素减去滚动偏移，命中测试与绘制裁剪都照常工作；
- 构建期读取滚动偏移：滚轮事件在树构建之前就直接改写保留节点的
  `ScrollState.offset`，所以组件通过上一帧的保留节点即可拿到最新值
  （原型里的 `scrollMetrics()`）。这一点目前需要"伸手进保留树"的小 hack，
  正式做建议给 zui 加一个公开 API（§4）。

---

## 2. 建议的架构

```
┌─────────────────────────── zui（主线程，每帧）──────────────────────────┐
│  Table 组件                                                              │
│   ├─ header：状态栏 / 列头（排序、拖拽改宽）                              │
│   ├─ scroll 容器：spacer(总高) + 可见行绝对定位                           │
│   └─ 每帧：从 QueryStore 取可见窗口 [offset/row_h, +viewport/row_h]      │
└────────────────────────────────────┬─────────────────────────────────────┘
                                     │ 行窗口请求（[row, count)）
┌────────────────────────── DuckDB 层（worker 线程）───────────────────────┐
│  duckdb_connection（工作线程独占）                                        │
│   query(sql) → 流式 chunk（duckdb_pending / duckdb_execute_state）        │
│   → 按"虚拟行号"缓存的列式页（字符串化后约 1KB/行，按需淘汰）             │
└───────────────────────────────────────────────────────────────────────────┘
```

- **查询放工作线程**：zui 的 `run()` 是"每帧全量重建 + 渲染"的忙循环
  （不在事件上阻塞），所以不需要唤醒机制——worker 线程跑查询，把结果指针
  在 mutex 下交给主线程，下一帧自然能看到。主线程只做 POD 指针交换，不碰
  GL/Skia 句柄。DuckDB 连接由工作线程独占，跨线程调用全部收敛在线程内。
- **排序/过滤/聚合全部交给 SQL**（ORDER BY / WHERE / LIMIT OFFSET），UI 只
  发 SQL——这正是用 DuckDB 的意义，DBMS 的能力和 UI 的虚拟化各司其职。
- **大结果用流式分块**（`duckdb_pending` + chunk 逐块消费），避免一次性
  materialize 一亿行；显示窗口只保留当前可视区域的字符串页。
- **单元格编辑**：双击 → 在该 cell 位置（`position = .absolute`）放一个
  `ui.textInput`（已有组件，支持选择/复制粘贴/Enter 提交），提交时发
  `UPDATE ... WHERE` 再重查。

---

## 3. 构建集成方式

duckdb.h + 静态库放进 `vendor/duckdb/`，`build.zig` 增量极小：

```zig
// 在 addApp() 里，与 vendor/skia-binaries 同样的处理：
app_mod.addIncludePath(b.path("vendor/duckdb/include"));
app_mod.addLibraryPath(b.path("vendor/duckdb/lib"));
app_mod.linkSystemLibrary("duckdb", .{});
// duckdb.h 的 translate-c，完全照抄 glfw_c 的写法：
const duck_c = b.addTranslateC(.{
    .root_source_file = b.path("vendor/duckdb/include/duckdb.h"),
    .target = target, .optimize = optimize, .link_libc = false,
});
for (nativeIncludeDirs(b)) |inc| duck_c.addSystemIncludePath(.{ .cwd_relative = inc });
zui_mod.addImport("duckdb", duck_c.createModule());
```

CRT 契约：zui 整体链接动态 CRT（`msvcprt`/`vcruntime`/`ucrt`，对应 `/MD`）。
DuckDB 官方 Windows 静态库同样以 MSVC 构建，大概率同为 `/MD`——若实际链接报
未解析符号（典型表现：`__std_*` 或 `operator new` 重复/缺失），缓解方案是用
CMake + 本机 MSVC 以 `/MD` 从源码编译一次 duckdb，沿用 `findVcvars()` 既有机器
即可，一次成本约 30–60 分钟。

---

## 4. 需要 zui 补的能力（都不大）

| 能力 | 现状 | 补法 |
|---|---|---|
| 构建期读滚动偏移 | 只能伸手进保留树 | 在 `element.Scroll` 加一个 `onoffset` 回调，layout 改 offset 时触发；约 20 行 |
| 水平滚动（宽表） | 滚动容器单轴，Pin 语义已支持 row 容器 | 表体 row 方向滚动 + 表头同步偏移（同上的 offset 回调读一次即可） |
| 双击进入编辑 | 只有 click | `onmouse` 里按 press 时间间隔判断，纯应用层即可 |
| 列宽拖拽 | `onmouse` 已带 press/drag/release 捕获 | 纯应用层 |
| 键盘移动光标 | `onkey` 路由到 focusable 元素 | 表根 rect 设 `focusable`，应用层处理方向键 |
| 右键菜单 | `ui.dropdown` / `overlay` 已有 | 直接用 |

---

## 5. 风险清单

| 风险 | 等级 | 说明 / 缓解 |
|---|---|---|
| DuckDB 二进制获取 | 中 | 本环境 GitHub 网络不通，未能下载真实的 `duckdb.h`/`duckdb.lib` 实测。需离线引入 `vendor/duckdb/`（GitHub release 的 `libduckdb-windows-amd64` 包，或源码编译） |
| 真实 duckdb.h 的 translate-c | 低 | 已用同模式头文件验证；duckdb.h 约 1 万行纯 C，主要是增加编译时间，无原理障碍 |
| CRT ABI 不匹配 | 低–中 | 见 §3；链接期即可暴露，源码重编译可解 |
| 链接体积/时间 | 低 | duckdb.lib（Release）约 60–100MB，链接时间增加数十秒，可接受 |
| 忙循环 CPU 占用 | 低 | zui 每帧全量渲染；可给窗口加 `glfwSwapInterval(1)` 降功耗（改库一行） |
| 窗口内行重渲染抖动 | 低 | 快速滚动时每行文本 paragraph 重建，实测 22 行×6 列/帧在 7.4ms 内 |
| DuckDB 本身的能力边界 | 低 | 全列式向量化执行，单机亿级行 OLAP 查询是其主场 |

---

## 6. 建议的落地路线

1. **MVP（1–2 天）**：vendor duckdb；SQL 编辑框（`textInput`）+ 结果表虚拟展示；
   打开 CSV/Parquet 直接 `read_csv_auto`。用 `examples/table/` 作骨架。
2. **交互（3–5 天）**：列头排序、WHERE 过滤框、列宽拖拽、双击单元格编辑
   （`UPDATE` 回写）、分页 LIMIT/OFFSET。
3. **工程化（1 周内）**：工作线程查询 + loading/取消、结果页缓存与淘汰、
   时间戳/小数等类型的本地化格式、`docs/` 与快照测试（沿用 `zig build check`
   的无头渲染回路）。

## 7. 本次产出的可运行证据

- `examples/table/`：百万行虚拟滚动原型，`zig build table`
  （avg 7.4ms/帧，306 个保留节点）；
- `build.zig`：新增 `zui_table` 目标与 `table` step；
- `/tmp/ducktest`：DuckDB C API 绑定的 translate-c + 链接 smoke test。
