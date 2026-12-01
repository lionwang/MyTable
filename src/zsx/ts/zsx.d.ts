// zsx — ambient types for TypeScript components.
//
// Components are plain ES scripts: the runtime (`zsx.js`) is evaluated by
// the host before any component code, so its API is a set of globals.
// Reference this file from a component (or add it to `tsconfig`'s
// `include`) to get types and JSX checking against the classic `h`
// factory:
//
//   /// <reference path="../../src/zsx/ts/zsx.d.ts" />
//   export function App() {
//     const count = signal(0);
//     return () => (
//       <View style={{ flexGrow: 1, backgroundColor: "#1e1e2e" }}>
//         <Text style={{ color: "#eaeaea", fontSize: 56 }}>{count()}</Text>
//       </View>
//     );
//   }
//   mount(App);
//
// The setup (the `signal` calls) runs once; the returned render closure
// re-runs whenever a signal it reads changes. The style keys are the zui
// flexbox vocabulary (see `bridge.zig`): every camelCase key there maps
// onto a zui `Style` field.

/** A reactive value: call it to read, `.set` / `.update` to write. */
interface Signal<T> {
  (): T;
  set(value: T): T;
  update(transform: (value: T) => T): T;
}

declare function signal<T>(initial: T): Signal<T>;
declare function memo<T>(fn: () => T): () => T;
declare function effect(fn: () => void): () => void;

/** A component: a plain function of props that returns a node. */
type Component<P = Record<string, any>> = (props: P) => VNode | null;

/**
 * Commit the app's tree to the host, and re-commit it whenever a signal
 * the tree reads changes. `root` is the app's *setup*: it runs once (create
 * signals and handlers here) and returns either a tree (a stateless app)
 * or a render closure - only the closure re-runs on invalidation, so state
 * survives updates. Stateless components can also be nested directly with
 * `h`; stateful ones must own their signals at the top.
 */
declare function mount(root: () => VNode | (() => VNode)): void;

/** The classic JSX factory. Called by the compiler, not by hand. */
declare function h(
  type: string | Component,
  props?: StyleProps | null,
  ...children: Child[]
): VNode;

/** `<Input>` carries its own props (key, value, onInput, ...). */
declare function h(type: "Input", props: InputProps, ...children: Child[]): InputVNode;

// --- the registered components (the host's components module) ------------
//
// Every `on*` function prop becomes a handler id on the node; every other
// prop passes through verbatim to the native component.

declare const Textarea: "Textarea";
declare const Button: "Button";
/** A curated vector icon: `<Icon name="check" size={16} color="#…" />`.
 *  Names: check, x, chevron-*, plus, minus, search, more-horizontal,
 *  calendar, clock, user, lock, eye, eye-off, settings, database, table,
 *  columns, refresh, play, download, upload, info, alert-*, check-circle,
 *  x-circle, sun, moon, panel-*, menu, arrow-*, external-link, copy, trash,
 *  pencil, folder, file, server, filter, sort, grip-vertical, circle, dot,
 *  loader, sparkles. */
declare function h(type: "Icon", props: IconProps, ...children: Child[]): VNode;
interface IconProps extends StyleProps {
  name: string;
  size?: number;
  color?: string;
  strokeWidth?: number;
  fill?: boolean;
  /** Rotate the glyph continuously (a loader / spinner). */
  spin?: boolean;
}
/** The native drag slider (controlled). `onValueChange` gets the new value
 *  as a string (the host's text channel). */
declare function h(type: "Slider", props: SliderProps, ...children: Child[]): VNode;
interface SliderProps extends StyleProps {
  value?: number;
  min?: number;
  max?: number;
  step?: number;
  disabled?: boolean;
  onValueChange?: (value: string) => void;
  trackColor?: string;
  rangeColor?: string;
  thumbColor?: string;
  thumbBorderColor?: string;
}
/** The one-time-code field (controlled): a row of single-character slots.
 *  `onValueChange` gets the code as a string (the host's text channel). */
declare function h(type: "InputOTP", props: InputOTPProps, ...children: Child[]): VNode;
interface InputOTPProps extends StyleProps {
  /** A stable identity for the slot state. Two OTP fields never share one. */
  key?: string;
  /** The slot count (default 6, at most 16). */
  length?: number;
  value?: string;
  /** Focus the field as soon as it appears. */
  autofocus?: boolean;
  onValueChange?: (value: string) => void;
  /** The slot box in logical px (defaults 36 x 40). */
  cellWidth?: number;
  cellHeight?: number;
  borderRadius?: number;
  fontSize?: number;
  /** Theme colors: the idle border and the focused-slot ring. */
  borderColor?: string;
  ringColor?: string;
  foreground?: string;
  caretColor?: string;
  fontFamily?: string;
}
declare const Image: "Image";
declare const Canvas: "Canvas";
declare const SqlEditor: "SqlEditor";
declare const Split: "Split";
declare const Chart: "Chart";
declare const P: "P";
declare const Span: "Span";
/** A read-only text block with mouse selection and a right-click 复制 / 全选
 *  menu (Ctrl+A / Ctrl+C too). Use it for command / error messages. */
declare const SelectableText: "SelectableText";
declare const Scroll: "Scroll";
declare const Form: "Form";
declare const Table: "Table";
declare const DataGrid: "DataGrid";
declare const Tree: "Tree";
declare const Tabs: "Tabs";
/** The caption buttons (minimize / maximize / close) plus the
 *  drag-to-move strip, for apps that draw their own title row
 *  (`AppConfig.title_bar = false`). Give it `flexGrow` so its drag area
 *  becomes the spacer; `height` / `iconColor` / `hoverColor` /
 *  `closeHoverColor` / `buttonWidth` tune the buttons. */
declare const WindowBar: "WindowBar";

/** A paragraph: wrapping block text (line height 1.55, small bottom
 *  margin); string children are joined into the paragraph. */
declare function h(type: "P", props: TextProps, ...children: Child[]): VNode;
/** An inline run: unwrapped, no margins - compose runs inside a row. */
declare function h(type: "Span", props: TextProps, ...children: Child[]): VNode;
interface TextProps extends StyleProps {
  color?: string | number;
  weight?: "light" | "medium" | "semibold" | "bold";
}

/** A scroll container: the body scrolls; `pin: "bottom"` is the chat /
 *  log semantics (bump `anchor` to snap to new content). Grows to fill
 *  the parent when unsized. */
declare function h(type: "Scroll", props: ScrollProps, ...children: Child[]): VNode;
interface ScrollProps extends StyleProps {
  direction?: "vertical" | "horizontal";
  pin?: "top" | "bottom";
  anchor?: number;
  noWheel?: boolean;
}

/** A form: wires the submit gesture of its children - every `<Input>` /
 *  `<Textarea>` inside fires the form's `onSubmit` on Enter, a
 *  `<Button submit>` fires it on press. The values stay in your store. */
declare function h(type: "Form", props: FormProps, ...children: Child[]): VNode;
interface FormProps extends StyleProps {
  onSubmit?: () => void;
}

/** A data table: header row, zebra-striped scrolling body, `null` cells
 *  paint "NULL". `maxRows` slices and reports the truncation. */
declare function h(type: "Table", props: TableProps, ...children: Child[]): VNode;
interface TableProps extends StyleProps {
  columns: { name: string; width?: number; grow?: number }[];
  rows: (string | number | null)[][];
  maxRows?: number;
  noZebra?: boolean;
  /** Header borders drag to trade width with the neighbouring column. */
  resizable?: boolean;
  /** Double-click a body cell to edit it in place. */
  editable?: boolean;
  /** The committed edit as JSON: `{"row":r,"col":c,"value":"...","tag":"..."}`. */
  onCellEdit?: (edit: string) => void;
  /** Opaque context echoed in the commit (MyTable sends its tab id). */
  editTag?: string;
  rowHeight?: number;
  textColor?: string | number;
  dimColor?: string | number;
  headerBackground?: string | number;
  zebraBackground?: string | number;
  borderColor?: string | number;
}

/** A two-axis grid for object data: fixed header, vertical/horizontal
 *  scrollbars at the panel edges, row/column selection. */
declare function h(type: "DataGrid", props: DataGridProps, ...children: Child[]): VNode;
interface DataGridProps extends StyleProps {
  columns: { name: string; width?: number }[];
  rows: (string | number | null)[][];
  maxRows?: number;
  selectedRow?: number;
  selectedColumn?: number;
  onRowSelect?: (index: number) => void;
  onColumnSelect?: (index: number) => void;
  onCellDoubleClick?: (cell: string) => void;
  /** Double-click a cell to edit it in place. */
  editable?: boolean;
  /** Committed edit JSON: `{"row":r,"col":c,"value":"...","tag":"..."}`. */
  onCellEdit?: (edit: string) => void;
  /** Echoed in the commit (MyTable sends the tab id). */
  editTag?: string;
  /** Staged-row appearance overrides (display row indices). */
  deletedRows?: number[];
  newRows?: number[];
  /** Dirty cells encoded as `row * 1024 + col`. */
  dirtyCells?: number[];
  /** One-shot scroll target (brings a new draft row into view). */
  scrollToRow?: number;
  /** Header borders drag to resize columns (default true). */
  resizable?: boolean;
  textColor?: string | number;
  dimColor?: string | number;
  headerBackground?: string | number;
  zebraBackground?: string | number;
  selectedBackground?: string | number;
  selectedColumnBackground?: string | number;
  borderColor?: string | number;
  trackColor?: string | number;
  thumbColor?: string | number;
  rowHeight?: number;
  headerHeight?: number;
  barSize?: number;
  fontSize?: number;
  fontFamily?: string;
}

/** An invisible interval timer: calls `onTick` every `interval` ms. */
declare function h(type: "Ticker", props: TickerProps, ...children: Child[]): VNode;
interface TickerProps {
  interval: number;
  onTick: () => void;
}

/** Invisible Ctrl+R shortcut used by the startup reload placeholder. */
declare function h(type: "StartupHotkey", props: { onTrigger: () => void }, ...children: Child[]): VNode;

/** A multi-line `<Textarea>` (same field as `<Input>`, Enter inserts). */
declare function h(type: "Textarea", props: InputProps, ...children: Child[]): InputVNode;

/** `<Button label variant disabled onPress />`. */
declare function h(type: "Button", props: ButtonProps, ...children: Child[]): VNode;
interface ButtonProps extends StyleProps {
  label: string;
  variant?: "default" | "primary" | "danger" | "ghost";
  disabled?: boolean;
  onPress?: () => void;
}

/** `<Image src fit width height radius />` - src is a file path, read once
 *  and cached; `data` carries encoded bytes directly. */
declare function h(type: "Image", props: ImageProps, ...children: Child[]): VNode;
interface ImageProps extends StyleProps {
  src?: string;
  data?: string;
  fit?: "contain" | "cover" | "fill" | "none";
  radius?: number;
}

/** A fixed-size drawing surface: `draw` lists primitives
 *  `{ op: "rect"|"circle"|"line"|"text", ... }` in pixel coordinates. */
declare function h(type: "Canvas", props: CanvasProps, ...children: Child[]): VNode;
interface CanvasProps extends StyleProps {
  width: number;
  height: number;
  background?: string | number;
  radius?: number;
  draw?: DrawOp[];
}
type DrawOp =
  | { op: "rect"; x: number; y: number; w: number; h: number; color?: string | number; radius?: number }
  | { op: "circle"; cx: number; cy: number; r: number; color?: string | number; fill?: boolean }
  | { op: "line"; x1: number; y1: number; x2: number; y2: number; color?: string | number; width?: number }
  | { op: "text"; x: number; y: number; text: string; size?: number; color?: string | number };

/** The SQL editor: highlighting, completion popup, line gutter. A
 *  controlled component - `text` is what the editor shows, `onInput`
 *  receives every edit, `onSubmit` fires on Ctrl+Enter / F5. */
declare function h(type: "SqlEditor", props: SqlEditorProps, ...children: Child[]): VNode;
interface SqlEditorProps extends StyleProps {
  key: string;
  text?: string;
  tables?: string[];
  /** The editor grid font: rows, gutter, caret and popup all follow
   *  it (the line height scales with the size). */
  fontFamily?: string;
  fontSize?: number;
  onInput?: (text: string) => void;
  onSubmit?: () => void;
}

/** Two panes with a draggable divider: exactly two children. The drag
 *  state lives natively - the `ratio` prop only seeds the first render. */
declare function h(type: "Split", props: SplitProps, ...children: Child[]): VNode;
interface SplitProps extends StyleProps {
  direction?: "column" | "row";
  ratio?: number;
  min?: number;
  divider?: number;
}

/** A chart panel over zui's chart widgets:
 *  `{ type: "Chart", chart: "line"|"bar"|"pie", series, labels }`. */
declare function h(type: "Chart", props: ChartProps, ...children: Child[]): VNode;
interface ChartSeries {
  name?: string;
  values: number[];
  color?: string | number;
  area?: boolean;
  smooth?: boolean;
}
interface ChartProps extends StyleProps {
  chart?: "line" | "bar" | "pie";
  series?: ChartSeries[];
  labels?: string[];
  hideLegend?: boolean;
}

declare const View: "View";
declare const Text: "Text";
declare const Img: "Img";
declare const Input: "Input";

type Child = VNode | string | number | null | false | true | Child[];

interface VNode {
  type: string;
  style: Style | null;
  children: VNode[];
  onPress?: number;
  text?: string;
  src?: string;
  key?: string;
}

interface StyleProps extends Style {
  /** Pointer handlers receive the window-logical pointer position. */
  onPress?: (x: number, y: number) => void;
  onClick?: (x: number, y: number) => void;
  onMouseEnter?: () => void;
  onMouseLeave?: () => void;
  onMouseMove?: (x: number, y: number) => void;
  /** Press / release with the pointer position. A press starts a drag (the
   *  framework captures the moves and the release onto this node). */
  onMouseDown?: (x: number, y: number) => void;
  onMouseUp?: (x: number, y: number) => void;
  /** Right press (context-menu trigger), with the click position. */
  onContextMenu?: (x: number, y: number) => void;
  /** The pointer shape over this node (dividers, drag handles). */
  cursor?: "arrow" | "hand" | "ibeam" | "vresize" | "hresize";
  text?: string;
  src?: string;
  children?: Child[];
}

/** Props of the `<Input>` element (see `InputVNode`). */
interface InputProps extends Style {
  /** A stable identity for the editing state. Two Inputs never share a key. */
  key: string;
  /** The content. The caller usually keeps it in a signal. */
  value?: string;
  /** Called with the edited text on every edit. */
  onInput?: (text: string) => void;
  /** Called on Enter (single-line) or Ctrl+Enter (multi-line). */
  onSubmit?: () => void;
  placeholder?: string;
  multiline?: boolean;
  autofocus?: boolean;
  /** Password masking: the value stays real, the field shows bullets. */
  password?: boolean;
  /** Keep the focus through clicks on non-focusable content (a chat
   *  composer). Regular fields leave it off so clicking elsewhere blurs. */
  stickyFocus?: boolean;
  /** No focus, caret, editing or context menu. */
  disabled?: boolean;
  /** The row font (the style's `fontFamily` works too). Bundled fonts
   *  load through the app config. */
  fontFamily?: string;
}

interface InputVNode extends VNode {
  type: "Input";
  key: string;
  text: string;
  placeholder?: string;
  multiline?: boolean;
  autofocus?: boolean;
  onInput?: number;
  onSubmit?: number;
}

/** The host API: `zsx.call(op, payload)` answers from the Zig side. */
declare const zsx: {
  /**
   * Ask the host to run `op` with a JSON payload. The handler runs on the
   * engine thread and must not block: it answers from anywhere (its own
   * worker threads included) and the promise settles then.
   */
  call(op: string, payload?: unknown): Promise<string>;
  log(message: string): void;
};

/** The zui flexbox subset (mapped by `bridge.zig`). */
interface Style {
  // flex
  flexDirection?: "column" | "row";
  flexGrow?: number;
  flexShrink?: number;
  flexBasis?: number;
  gap?: number;
  alignItems?: "flex-start" | "center" | "flex-end" | "stretch";
  alignSelf?: "flex-start" | "center" | "flex-end" | "stretch";
  justifyContent?: "flex-start" | "center" | "flex-end" | "space-between" | "space-evenly";
  wrap?: boolean;
  // box
  padding?: number | number[] | Edges;
  margin?: number | number[] | Edges;
  border?: number | Edges;
  borderColor?: string;
  borderRadius?: number;
  overflow?: "visible" | "hidden";
  // sizing
  width?: number;
  height?: number;
  minWidth?: number;
  minHeight?: number;
  maxWidth?: number;
  maxHeight?: number;
  // paint
  backgroundColor?: string;
  color?: string;
  /** Whole-element opacity, 0..1: multiplies down the subtree, CSS-like. */
  opacity?: number;
  // text
  fontSize?: number;
  fontWeight?: "light" | "regular" | "medium" | "semibold" | "bold" | number;
  lineHeight?: number;
  /** Tracking in logical px. */
  letterSpacing?: number;
  fontFamily?: string;
  maxLines?: number;
  noWrap?: boolean;
  textAlign?: "left" | "center" | "right";
  italic?: boolean;
  underline?: boolean;
  // scrolling: the container pins its content to the bottom (a list)
  scroll?: boolean;
  // positioning: overlays (menus, tooltips, dialogs) pin to the parent box
  position?: "relative" | "absolute";
  left?: number;
  top?: number;
  right?: number;
  bottom?: number;
  /** Publish this rect as an anchor target (popovers, tooltips, menus). */
  anchorKey?: string;
  /** Place this absolute rect against the named anchor rect. */
  anchor?: string;
  anchorSide?: "top" | "bottom" | "left" | "right";
  anchorAlign?: "start" | "center" | "end";
  anchorOffset?: number;
  /** false = the box is transparent to the pointer (children still hit). */
  pointerEvents?: boolean;
  // paint: elevation + interactive states (shadcn hover:/focus:/active:)
  shadow?: ShadowStyle;
  hover?: InteractionStyle;
  focus?: InteractionStyle;
  active?: InteractionStyle;
  // glassmorphism: true = the default frosted look, or tune it
  // (blur in CSS px, tint = the translucent wash color)
  glass?: boolean | { blur?: number; tint?: string };
}

/** A drop shadow / focus ring behind a rounded box. */
interface ShadowStyle {
  x?: number;
  y?: number;
  blur?: number;
  spread?: number;
  /** ARGB (#AARRGGBB) — alpha first, like every color here. */
  color?: string;
}

/** Interactive-state overrides resolved by the painter. */
interface InteractionStyle {
  backgroundColor?: string;
  color?: string;
  borderColor?: string;
  opacity?: number;
  shadow?: ShadowStyle;
  /** Underline the glyphs (cascades to the element's text). */
  underline?: boolean;
}

interface Edges {
  left?: number;
  top?: number;
  right?: number;
  bottom?: number;
}

/**
 * Attributes of the HTML-style tags (zsx): the markup vocabulary maps onto
 * the `ui.html.*` components (`bridge.zig`), with HTML-ish defaults -
 * block flow, the browser heading scale, list indents - all overridable
 * through `style`. Text styles cascade down the tree like CSS.
 */
interface HtmlProps extends Style {
  /** Click handler (alias of the legacy `onPress`). */
  onClick?: () => void;
  /** `<a>`: opened with the system default handler on click. */
  href?: string;
  /** `<img>`: the image path (resolved relative to the executable). */
  src?: string;
  /** `<img>`: shown as text when `src` is empty. */
  alt?: string;
  /** `<input>` type (only "text" is native; see `<textarea>`). */
  type?: string;
  /** `<input>` / `<textarea>`: the controlled value. */
  value?: string;
  placeholder?: string;
  /** `<input>`: fire `onInput` with the edited text. */
  onInput?: (text: string) => void;
  /** `<input>` / `<textarea>`: fire `onSubmit` on Enter. */
  onSubmit?: () => void;
  disabled?: boolean;
  /** `<button>`: the visual variant (the zui button's variants). */
  variant?: "default" | "primary" | "ghost" | "outline" | "danger";
  /** A stable identity (the reconcile key; `<input>` needs it). */
  id?: string;
  key?: string;
}

// JSX: the intrinsic elements are the string constants above, so TSX
// checks attributes against the same style vocabulary.
declare namespace JSX {
  interface Element {
    type: string;
  }
  interface ElementAttributesProperty {
    props: StyleProps;
  }
  interface IntrinsicElements {
    view: StyleProps;
    text: StyleProps;
    img: StyleProps;
    // HTML-style tags (zsx)
    div: HtmlProps;
    span: HtmlProps;
    p: HtmlProps;
    h1: HtmlProps;
    h2: HtmlProps;
    h3: HtmlProps;
    h4: HtmlProps;
    h5: HtmlProps;
    h6: HtmlProps;
    a: HtmlProps;
    button: HtmlProps;
    ul: HtmlProps;
    ol: HtmlProps;
    li: HtmlProps;
    table: HtmlProps;
    tr: HtmlProps;
    td: HtmlProps;
    th: HtmlProps;
    thead: HtmlProps;
    tbody: HtmlProps;
    hr: HtmlProps;
    br: HtmlProps;
    strong: HtmlProps;
    b: HtmlProps;
    em: HtmlProps;
    i: HtmlProps;
    u: HtmlProps;
    s: HtmlProps;
    code: HtmlProps;
  }
}
