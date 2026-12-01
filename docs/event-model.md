# zui 事件模型

zui 的事件分发按浏览器（Chrome / DOM）的语义实现：事件沿节点链传播，
分**捕获**与**冒泡**两段，处理器可以随时停止传播或取消默认动作。旧的
`onmouse` / `onkey` / `onchar` 零散回调已彻底移除。

## 阶段与合成

- **捕获段**（capturing）：从根节点向目标节点逐层向下，只触发注册时
  `capture: true` 的处理器。
- **目标段**：在目标节点上先跑捕获处理器、再跑冒泡处理器。
- **冒泡段**（bubbling）：从目标节点逐层向根，触发普通（冒泡）处理器。
  `mouseenter` / `mouseleave` 是例外：它们不冒泡，仍然只在命中的节点上
  触发。

冒泡是 zui 的默认行为，这覆盖了最常见的用例——“点子里面的任意元素，
外层容器都要响应”。需要精细控制时，把链上的处理器注册成捕获型即可。

```zig
const zui = @import("zui");

var listener = zui.element.MouseListener{
    .func = onClick,
    .data = ctx.ptr(),       // 处理器自己的闭包
    .capture = false,        // true = 捕获段触发
};
```

## 事件对象

每个事件对象携带 `phase`（capturing / bubbling）、`target`（命中的不透明
指针）、以及三个状态位和对应方法：

| 方法 | 行为 |
| --- | --- |
| `ev.stopPropagation()` | 停止向上传播（同节点上的其它处理器仍会运行） |
| `ev.stopImmediatePropagation()` | 立刻停止：连本节点剩下的处理器也不跑 |
| `ev.preventDefault()` | 取消默认动作（见下） |

`MouseEvent` 还带 `x` / `y` / `button` / `mods` / `click_count`，
`KeyEvent` 带 `key` / `scancode` / `mods` / `repeat`，`WheelEvent` 带
`dx` / `dy`，`CharEvent` 带 `codepoint`。

## 隐式指针捕获

`mousedown` 时，事件链上**带 `onmousedown` 处理器的最深节点**成为本次
手势的捕获目标：随后的 `mousemove` 无论光标走到哪里都派发给它，直到
`mouseup`。等价于 DOM 的隐式 pointer capture——拖拽（分隔条、滑块、文本
选择）因此不需要任何额外代码。手势期间鼠标光标也按捕获目标的 `cursor`
链解析，而不按指针下的节点：列宽拖到一半越过单元格文字时仍是左右箭头，
不会闪成 I-beam。

## 指针事件合并与渲染批处理

对齐 Chromium / Firefox 的 per-frame input coalescing：

- 原生 `cursorPosCallback` 产生的高频移动在**入队时**合并：连续
  `cursor_move` 只保留最后一组坐标；`drain` 再兜底合并一次，并丢弃与上次
  派发坐标完全相同的移动。
- 连续 `scroll` 的 `dx/dy` 累加为一次派发；连续 `resize` 只保留最终尺寸。
- 一个原生事件回调内的多个 signal 写入由 zsx `batch()` 合并，组件树只
  重新 render / commit 一次；`openPanels` 之类的菜单状态不再因未打开的
  panel 而触发整树重绘。
- SQL 编辑器：实时文本保存在 `tabs` signal 之外的 `tabText` 映射里，键入
  只更新原生 buffer 和该映射，**不触发组件树 render / JSON commit**；
  运行、格式化、保存等结构性动作读取 `sqlOf(tab)`。一次连续打字只压入
  一个 undo 快照（浏览器式 typing-run 合并），工作区 JSON 落盘节流到
  600 ms。
- 刷新节奏：最近 250 ms 有输入时 `run` 循环使用 8 ms 预算（跟随显示器
  vsync，高刷屏可跑到高帧率）；输入静默后回退到 33 ms（~30 Hz），避免
  静止窗口持续满帧重绘。
- 表格虚拟化：`Table` / `DataGrid` 只物化视口内（加两行 overscan）的行，
  上下用高度 spacer 维持完整滚动范围。列宽拖拽时每帧重建/布局的单元格
  从整张表降为二三十行，拖动更跟手；滚出视口的行节点会被回收。

## click 的合成与双击

`click` 不是原生事件：`mousedown` 与 `mouseup` 命中链的**最近公共祖先**
收到合成的 click。同节点两次 `click` 满足阈值（≤ 500 ms 且位移 ≤ 4 px）
合成 `dblclick`（`click_count = 2`）。DataGrid 的 `ondblclick` 挂在每个
cell 上：cell 在构建时就知道自己的 row/col，回调不需要再用滚动偏移和
布局坐标反推目标（监听器上下文分配在 tree arena，不能使用 per-frame
arena）。

## 焦点与内联编辑器

表格双击进入编辑时，编辑器节点带 `autofocus_force`：它**首次出现**时无论
当前焦点在 SQL 编辑器还是表格本身，都接管一次键盘；`autofocus_claimed`
记住这次接管，用户之后把焦点移走时不会被抢回。失去焦点后组件在下一帧从
保留节点读到 `focused == false`，据此提交编辑（Enter / Tab 也直接提交，
Escape 取消）。

`keydown` 的 `preventDefault` 只抑制**同一批事件**里紧随其后的 `char`
（DOM 的 keydown 默认动作）。每个新的 `keydown` 先清空
`suppress_next_char`，所以按 Escape 取消编辑器后，下一次键入的第一个字符
不会被吞掉。

## 默认动作（可被 preventDefault 取消）

| 手势 | 默认动作 |
| --- | --- |
| wheel | 滚动最近的可滚动祖先 |
| keydown | 派发对应的 char（以及 Escape 关菜单 / 退出，见下） |
| mousedown | 转移焦点（点击可聚焦元素） |

`keydown` 被 `preventDefault()` 后，同一批次的 char 不会派发。IME 组合中
（`ime.isComposing`）的输入始终不触发 char，保持输入法完整。

## 与旧机制的对照（迁移速查）

| 旧（已删除） | 新 |
| --- | --- |
| `onmouse(MouseHandler)` | `onmousedown` / `onmouseup` / `onmousemove`（`MouseListener`）；隐式捕获等价旧语义 |
| `onkey(KeyHandler)` | `onkeydown` / `onkeyup`（沿焦点链 capture+bubble） |
| `onchar(CharHandler)` | `onchar`（受 keydown 的 preventDefault 门控） |
| 零散的 `onclick` 实现 | 合成 click，落在公共祖先 |

所有元素（rect / text / image / shape）都支持以上字段；`reconcile` 在
diff 时同步它们。写组件时注意：处理器闭包的内存由各组件的 arena 拥有
（一次 commit 重建），跨 commit 调用旧闭包是未定义行为。

## 无头断言示例

`src/zui/tests.zig` 覆盖了：捕获先于冒泡、`stopPropagation`、
`preventDefault` 门控 char、click 落在公共祖先、dblclick 阈值、指针捕
获、陈旧指针回退。运行：

```sh
zig build test
```
