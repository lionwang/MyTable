/// <reference path="../zsx/ts/zsx.d.ts" />
///
/// Data & complex components: Table primitives, DataTable, Calendar,
/// DatePicker, Carousel, Resizable (native Split), ScrollArea (native
/// Scroll), Chart (native Chart) and a manual-dismiss toast stack.

import { theme } from "./theme";
import { addDays, addMonths, alpha, cn, daysInMonth, isoDate, monthLabel, parseDate, sameDay, stateFor } from "./utils";
import { Icon } from "./icons";
import { Pagination } from "./nav";

// --- table primitives -----------------------------------------------------

export function Table(props: { style?: Style; children?: Child[] }) {
  const t = theme();
  return (
    <View style={cn({ flexGrow: 1, flexDirection: "column", backgroundColor: t.card }, props.style)}>
      {props.children || []}
    </View>
  );
}

export function TableHeader(props: { children?: Child[] }) {
  const t = theme();
  return <View style={{ flexDirection: "column", backgroundColor: t.muted, borderRadius: 6 }}>{props.children || []}</View>;
}

export function TableBody(props: { children?: Child[] }) {
  return <View style={{ flexDirection: "column" }}>{props.children || []}</View>;
}

export function TableRow(props: { children?: Child[]; style?: Style }) {
  const t = theme();
  return (
    <View
      style={cn(
        {
          flexDirection: "row",
          alignItems: "center",
          borderBottom: 1,
          borderColor: t.border,
          flexShrink: 0,
          hover: { backgroundColor: t.muted },
        },
        props.style,
      )}
    >
      {props.children || []}
    </View>
  );
}

export function TableHead(props: { children?: Child[]; width?: number; grow?: number; style?: Style }) {
  const t = theme();
  return (
    <View
      style={cn(
        {
          width: props.width,
          flexGrow: props.grow !== undefined ? props.grow : props.width === undefined ? 1 : 0,
          height: 34,
          padding: { left: 10, right: 10 },
          alignItems: "center",
          flexDirection: "row",
          flexShrink: props.width !== undefined ? 0 : 1,
          color: t.mutedForeground,
          fontSize: 12.5,
          fontWeight: "medium",
        },
        props.style,
      )}
    >
      {props.children || []}
    </View>
  );
}

export function TableCell(props: { children?: Child[]; width?: number; grow?: number; style?: Style }) {
  const t = theme();
  return (
    <View
      style={cn(
        {
          width: props.width,
          flexGrow: props.grow !== undefined ? props.grow : props.width === undefined ? 1 : 0,
          height: 34,
          padding: { left: 10, right: 10 },
          alignItems: "center",
          flexDirection: "row",
          flexShrink: props.width !== undefined ? 0 : 1,
          color: t.foreground,
          fontSize: 13,
        },
        props.style,
      )}
    >
      {props.children || []}
    </View>
  );
}

export function TableCaption(props: { children?: Child[] }) {
  const t = theme();
  return <View style={{ padding: 8, color: t.mutedForeground, fontSize: 12 }}>{props.children || []}</View>;
}

// --- DataTable ------------------------------------------------------------

export interface DataColumn {
  key: string;
  title: string;
  width?: number;
  sortable?: boolean;
  /** Override the table's `editable` for this column. */
  editable?: boolean;
}

export interface DataTableProps {
  id: string;
  columns: DataColumn[];
  rows: { [key: string]: string | number }[];
  pageSize?: number;
  /** Click a cell to edit its value in place (Enter ends the edit). The
   *  columns can opt out with `editable: false`. */
  editable?: boolean;
  /** Fired with the row's index in the *original* `rows` array whenever a
   *  cell's text changes. */
  onCellChange?: (rowIndex: number, key: string, value: string) => void;
  /** Draggable header dividers resize the columns (default true). */
  resizable?: boolean;
  style?: Style;
}

/// Drag bookkeeping for the column dividers, keyed by table id. It lives
/// outside the component because a drag spans many rerenders (each width
/// update re-commits the tree) and the component's locals are recreated.
const colDrags: { [id: string]: { key: string; x: number; w: number } | null } = {};
/// `Date.now()` until which a header click must not sort: the click
/// synthesized at the end of a divider drag must not also toggle the sort.
const sortGuards: { [id: string]: number } = {};

const colMinWidth = 60;
const colMaxWidth = 800;

export function DataTable(props: DataTableProps) {
  const t = theme();
  const pageSize = props.pageSize || 8;
  const sortKey = stateFor(props.id + "-sortKey", "");
  const sortDir = stateFor(props.id + "-sortDir", 1);
  const page = stateFor(props.id + "-page", 1);
  // Edited cell texts, keyed "rowIndex|columnKey" (rowIndex in `rows`).
  const edits = stateFor(props.id + "-edits", {} as { [cell: string]: string });
  // The cell being edited, "rowIndex|columnKey"; "" when none.
  const editing = stateFor(props.id + "-editing", "");
  // Column widths chosen by dragging a divider, keyed by column key.
  const widths = stateFor(props.id + "-widths", {} as { [key: string]: number });

  const colWidth = (c: DataColumn): number | undefined => {
    const stored = widths()[c.key];
    return stored !== undefined ? stored : c.width;
  };
  const cellSlot = (rowIndex: number, key: string) => rowIndex + "|" + key;
  const cellValue = (row: { [key: string]: string | number }, rowIndex: number, key: string): string => {
    const edit = edits()[cellSlot(rowIndex, key)];
    if (edit !== undefined) return edit;
    const v = row[key];
    return v !== undefined && v !== null ? String(v) : "";
  };
  const setCell = (rowIndex: number, key: string, value: string) => {
    edits.set({ ...edits(), [cellSlot(rowIndex, key)]: value });
    if (props.onCellChange) props.onCellChange(rowIndex, key, value);
  };
  const editableCol = (c: DataColumn) => (c.editable !== undefined ? c.editable : !!props.editable);
  const resizable = props.resizable !== false;

  // A divider drag starts from the column's current width. Fixed columns
  // know it; for a flexible one the laid-out width is not visible here, so
  // it is approximated from the table's declared width (the renderer then
  // switches that column to the dragged fixed width).
  const dragStartWidth = (c: DataColumn): number => {
    const known = colWidth(c);
    if (known !== undefined) return known;
    const tableW = props.style && typeof props.style.width === "number" ? props.style.width : 0;
    if (tableW > 0) {
      let fixed = 2; // the table's own 1px border on each side
      let flexible = 0;
      for (let i = 0; i < props.columns.length; i++) {
        const w = colWidth(props.columns[i]);
        if (w !== undefined) fixed += w;
        else flexible += 1;
      }
      return Math.max(colMinWidth, (tableW - fixed) / Math.max(flexible, 1));
    }
    return 160;
  };

  // Row order: sort over the displayed (edited) values, so an edit never
  // leaves a row under a stale sort position.
  const rowIndex = new Map<{ [key: string]: string | number }, number>();
  for (let i = 0; i < props.rows.length; i++) rowIndex.set(props.rows[i], i);
  let data = props.rows.slice();
  const sk = sortKey();
  if (sk.length > 0) {
    const dir = sortDir();
    data.sort((a, b) => {
      const av = cellValue(a, rowIndex.get(a) || 0, sk);
      const bv = cellValue(b, rowIndex.get(b) || 0, sk);
      const an = Number(av);
      const bn = Number(bv);
      if (av.length > 0 && bv.length > 0 && !isNaN(an) && !isNaN(bn)) return (an - bn) * dir;
      return av.localeCompare(bv) * dir;
    });
  }
  const pageCount = Math.max(1, Math.ceil(data.length / pageSize));
  const current = Math.min(Math.max(1, page()), pageCount);
  const slice = data.slice((current - 1) * pageSize, current * pageSize);

  const headers = props.columns.map((c) => {
    const w = colWidth(c);
    return (
      <View
        key={"h-" + c.key}
        onClick={() => {
          if (!c.sortable) return;
          // The click synthesized by a divider drag must not sort.
          if ((sortGuards[props.id] || 0) > Date.now()) return;
          if (sortKey() === c.key) sortDir.set(-sortDir());
          else {
            sortKey.set(c.key);
            sortDir.set(1);
          }
          page.set(1);
        }}
        style={{
          width: w,
          flexGrow: w === undefined ? 1 : 0,
          height: 34,
          flexDirection: "row",
          alignItems: "center",
          flexShrink: w === undefined ? 1 : 0,
          color: t.mutedForeground,
          fontSize: 12.5,
          fontWeight: "medium",
          hover: c.sortable ? { color: t.foreground } : undefined,
        }}
      >
        {/* The label keeps the cell's padding so the divider can sit on the
            column boundary (an absolute child is placed against the content
            box, which excludes the padding). */}
        <View style={{ flexGrow: 1, flexDirection: "row", alignItems: "center", gap: 4, padding: { left: 10, right: 10 } }}>
          <Text value={c.title} />
          {c.sortable ? <Icon name="sort" size={12} color={sortKey() === c.key ? t.foreground : t.mutedForeground} /> : null}
        </View>
        {resizable ? (
          <View
            key={"d-" + c.key}
            cursor="hresize"
            onMouseDown={(x: number) => {
              colDrags[props.id] = { key: c.key, x: x, w: dragStartWidth(c) };
            }}
            onMouseMove={(x: number) => {
              const d = colDrags[props.id];
              if (!d || d.key !== c.key) return;
              const next = Math.round(Math.min(Math.max(d.w + (x - d.x), colMinWidth), colMaxWidth));
              const cur = widths();
              if (cur[c.key] !== next) widths.set({ ...cur, [c.key]: next });
            }}
            onMouseUp={() => {
              const d = colDrags[props.id];
              if (!d || d.key !== c.key) return;
              colDrags[props.id] = null;
              // A press+release on the divider still synthesizes a click on
              // the header; keep it from sorting.
              sortGuards[props.id] = Date.now() + 250;
            }}
            style={{
              position: "absolute",
              right: 0,
              top: 0,
              width: 5,
              height: 34,
              hover: { backgroundColor: alpha(t.ring, 0.35) },
            }}
          >
            <View style={{ width: 1, height: 34, margin: { left: 4 }, backgroundColor: t.border }} />
          </View>
        ) : null}
      </View>
    );
  });

  const body = slice.map((row, ri) => {
    const orig = rowIndex.get(row) || 0;
    const cells = props.columns.map((c) => {
      const w = colWidth(c);
      const slot = cellSlot(orig, c.key);
      const isEditing = editing() === slot;
      const editable = editableCol(c);
      let content: Child;
      if (isEditing) {
        content = h("Input", {
          key: props.id + "-cell-editor",
          value: cellValue(row, orig, c.key),
          autofocus: true,
          onInput: (text: string) => setCell(orig, c.key, text),
          onSubmit: () => editing.set(""),
          style: {
            flexGrow: 1,
            height: 26,
            fontSize: 13,
            padding: { left: 6, right: 6 },
            border: 1,
            borderColor: t.ring,
            borderRadius: 4,
            backgroundColor: t.background,
          },
        });
      } else {
        content = <Text value={cellValue(row, orig, c.key)} style={{ maxLines: 1 }} />;
      }
      return (
        <View
          key={"c-" + c.key}
          onClick={editable ? () => editing.set(slot) : undefined}
          style={{
            width: w,
            flexGrow: w === undefined ? 1 : 0,
            height: 34,
            padding: isEditing ? { left: 3, right: 3 } : { left: 10, right: 10 },
            alignItems: "center",
            flexDirection: "row",
            flexShrink: w === undefined ? 1 : 0,
            color: t.foreground,
            fontSize: 13,
            hover: editable ? { backgroundColor: alpha(t.accent, 0.7) } : undefined,
          }}
        >
          {content}
        </View>
      );
    });
    return (
      <View key={"r-" + (current * pageSize + ri)} style={{ flexDirection: "row", borderBottom: 1, borderColor: t.border, hover: { backgroundColor: t.muted } }}>
        {cells}
      </View>
    );
  });

  return (
    <View style={cn({ flexDirection: "column", gap: 10, flexShrink: 0 }, props.style)}>
      <View style={{ borderRadius: 6, border: 1, borderColor: t.border, overflow: "hidden", flexDirection: "column" }}>
        <View style={{ flexDirection: "row", backgroundColor: t.muted, borderBottom: 1, borderColor: t.border }}>{headers}</View>
        {body}
        {slice.length === 0 ? <Text value="没有数据" style={{ color: t.mutedForeground, fontSize: 12.5, padding: 12 }} /> : null}
      </View>
      <View style={{ flexDirection: "row", alignItems: "center" }}>
        <Text value={data.length + " 行"} style={{ color: t.mutedForeground, fontSize: 12, flexGrow: 1 }} />
        <Pagination page={current} pageCount={pageCount} onPageChange={(p) => page.set(p)} />
      </View>
    </View>
  );
}

// --- Calendar / DatePicker ------------------------------------------------

export function Calendar(props: {
  id: string;
  value?: string;
  onValueChange?: (value: string) => void;
  width?: number;
  style?: Style;
}) {
  const t = theme();
  const width = props.width || 280;
  const month = stateFor(props.id + "-month", isoDate(startOfCurrentMonth()));
  const stored = stateFor(props.id + "-value", props.value || "");
  const value = props.value !== undefined ? props.value : stored();
  const selected = parseDate(value);
  const base = parseDate(month()) || new Date();
  const first = new Date(base.getFullYear(), base.getMonth(), 1);
  const offset = (first.getDay() + 6) % 7; // Monday-first
  const total = daysInMonth(base);
  // Inner width: the box width minus the 10px padding on both sides and the
  // 1px border on both sides, then six 4px gaps across the seven cells. The
  // border matters: leaving it out made the row 2px too wide and wrapped the
  // grid into six columns, misaligned with the weekday header.
  const cellW = (width - 20 - 2 - 6 * 4) / 7;
  const weekdays = ["一", "二", "三", "四", "五", "六", "日"];
  const labels = weekdays.map((w, i) => (
    <View key={"wd-" + i} style={{ width: cellW, height: 24, alignItems: "center", justifyContent: "center" }}>
      <Text value={w} style={{ color: t.mutedForeground, fontSize: 11 }} />
    </View>
  ));
  const cells: VNode[] = [];
  for (let i = 0; i < offset; i++) {
    cells.push(<View key={"blank-" + i} style={{ width: cellW, height: 32 }} />);
  }
  const today = new Date();
  for (let d = 1; d <= total; d++) {
    const date = new Date(base.getFullYear(), base.getMonth(), d);
    const iso = isoDate(date);
    const active = selected !== null && sameDay(selected, date);
    const isToday = sameDay(today, date);
    cells.push(
      <View
        key={"day-" + d}
        onClick={() => {
          if (props.onValueChange) props.onValueChange(iso);
          else stored.set(iso);
        }}
        style={{
          width: cellW,
          height: 32,
          borderRadius: 6,
          alignItems: "center",
          justifyContent: "center",
          backgroundColor: active ? t.primary : "transparent",
          color: active ? t.primaryForeground : isToday ? t.foreground : t.foreground,
          fontSize: 12.5,
          fontWeight: active || isToday ? "medium" : "regular",
          border: isToday && !active ? 1 : 0,
          borderColor: t.ring,
          hover: active ? undefined : { backgroundColor: t.accent, color: t.accentForeground },
        }}
      >
        <Text value={String(d)} />
      </View>,
    );
  }
  return (
    <View
      style={cn(
        { width: width, padding: 10, borderRadius: 8, border: 1, borderColor: t.border, backgroundColor: t.popover, flexDirection: "column", gap: 6, flexShrink: 0 },
        props.style,
      )}
    >
      <View style={{ flexDirection: "row", alignItems: "center", height: 30 }}>
        <View
          onClick={() => month.set(isoDate(addMonths(base, -1)))}
          style={{ width: 28, height: 28, borderRadius: 5, alignItems: "center", justifyContent: "center", hover: { backgroundColor: t.accent } }}
        >
          <Icon name="chevron-left" size={15} color={t.foreground} />
        </View>
        <Text value={monthLabel(base)} style={{ flexGrow: 1, textAlign: "center", fontSize: 13.5, fontWeight: "semibold", color: t.foreground }} />
        <View
          onClick={() => month.set(isoDate(addMonths(base, 1)))}
          style={{ width: 28, height: 28, borderRadius: 5, alignItems: "center", justifyContent: "center", hover: { backgroundColor: t.accent } }}
        >
          <Icon name="chevron-right" size={15} color={t.foreground} />
        </View>
      </View>
      <View style={{ flexDirection: "row", gap: 4 }}>{labels}</View>
      <View style={{ flexDirection: "row", wrap: true, gap: 4 }}>{cells}</View>
    </View>
  );
}

function startOfCurrentMonth(): Date {
  const d = new Date();
  return new Date(d.getFullYear(), d.getMonth(), 1);
}

export function DatePicker(props: {
  id: string;
  value?: string;
  onValueChange?: (value: string) => void;
  placeholder?: string;
  width?: number;
  style?: Style;
}) {
  const t = theme();
  const open = stateFor(props.id + "-open", false);
  const width = props.width || 280;
  return (
    <View style={cn({ flexDirection: "column", width: width, flexShrink: 0 }, props.style)}>
      <View
        onClick={() => open.set(!open())}
        style={{
          height: 36,
          padding: { left: 10, right: 10 },
          borderRadius: 6,
          border: 1,
          borderColor: t.input,
          flexDirection: "row",
          alignItems: "center",
          gap: 8,
          hover: { backgroundColor: t.accent },
        }}
      >
        <Icon name="calendar" size={15} color={t.mutedForeground} />
        <Text
          value={props.value && props.value.length > 0 ? props.value : props.placeholder || "选择日期"}
          style={{ color: props.value ? t.foreground : t.mutedForeground, fontSize: 13.5, flexGrow: 1 }}
        />
      </View>
      {open() ? (
        <View style={{ padding: { top: 6 } }}>
          <Calendar
            id={props.id + "-cal"}
            value={props.value}
            onValueChange={(v: string) => {
              if (props.onValueChange) props.onValueChange(v);
              open.set(false);
            }}
            width={width}
          />
        </View>
      ) : null}
    </View>
  );
}

// --- Carousel -------------------------------------------------------------

export function Carousel(props: {
  id: string;
  slides: Child[][];
  width?: number;
  height?: number;
  style?: Style;
}) {
  const t = theme();
  const width = props.width || 420;
  const height = props.height || 180;
  const index = stateFor(props.id, 0);
  const count = props.slides.length;
  const i = count > 0 ? Math.min(Math.max(0, index()), count - 1) : 0;
  const dots: VNode[] = [];
  for (let d = 0; d < count; d++) {
    dots.push(
      <View
        key={"dot-" + d}
        onClick={() => index.set(d)}
        style={{ width: 8, height: 8, borderRadius: 4, backgroundColor: d === i ? t.primary : t.border, hover: { backgroundColor: t.ring } }}
      />,
    );
  }
  return (
    <View style={cn({ width: width, flexDirection: "column", gap: 8, flexShrink: 0 }, props.style)}>
      <View style={{ width: width, height: height, borderRadius: 8, border: 1, borderColor: t.border, backgroundColor: t.card, overflow: "hidden", flexDirection: "column" }}>
        {count > 0 ? props.slides[i] : <View style={{ flexGrow: 1 }} />}
      </View>
      <View style={{ flexDirection: "row", alignItems: "center", gap: 6 }}>
        <View
          onClick={() => index.set((i - 1 + count) % Math.max(count, 1))}
          style={{ width: 28, height: 28, borderRadius: 14, border: 1, borderColor: t.border, alignItems: "center", justifyContent: "center", hover: { backgroundColor: t.accent } }}
        >
          <Icon name="chevron-left" size={14} color={t.foreground} />
        </View>
        <View style={{ flexGrow: 1, flexDirection: "row", justifyContent: "center", gap: 6 }}>{dots}</View>
        <View
          onClick={() => index.set((i + 1) % Math.max(count, 1))}
          style={{ width: 28, height: 28, borderRadius: 14, border: 1, borderColor: t.border, alignItems: "center", justifyContent: "center", hover: { backgroundColor: t.accent } }}
        >
          <Icon name="chevron-right" size={14} color={t.foreground} />
        </View>
      </View>
    </View>
  );
}

// --- native-backed wrappers ----------------------------------------------

export function Resizable(props: {
  direction?: "row" | "column";
  width?: number;
  height?: number;
  ratio?: number;
  style?: Style;
  children?: Child[];
}) {
  return h(
    "Split",
    {
      direction: props.direction || "row",
      ratio: props.ratio || 0.5,
      style: cn({ width: props.width, height: props.height }, props.style),
    },
    ...(props.children || []),
  );
}

export function ScrollArea(props: { direction?: "vertical" | "horizontal"; height?: number; style?: Style; children?: Child[] }) {
  return h(
    "Scroll",
    {
      direction: props.direction || "vertical",
      style: cn({ flexGrow: 1, height: props.height }, props.style),
    },
    ...(props.children || []),
  );
}

export function Chart(props: {
  chart?: "line" | "bar" | "pie";
  series?: { name?: string; values: number[]; color?: string | number; area?: boolean; smooth?: boolean }[];
  labels?: string[];
  height?: number;
  hideLegend?: boolean;
  style?: Style;
}) {
  return h("Chart", {
    chart: props.chart || "line",
    series: props.series || [],
    labels: props.labels || [],
    hideLegend: props.hideLegend,
    style: cn({ height: props.height || 220 }, props.style),
  });
}

// --- toasts ---------------------------------------------------------------

interface ToastEntry {
  id: number;
  title: string;
  description?: string;
  variant?: "default" | "destructive";
}

const toastList = signal<ToastEntry[]>([]);
let toastSeq = 0;

export function toast(title: string, description?: string, variant?: "default" | "destructive") {
  toastSeq += 1;
  const entry: ToastEntry = { id: toastSeq, title: title, description: description, variant: variant };
  const next = toastList().concat([entry]);
  toastList.set(next.length > 4 ? next.slice(next.length - 4) : next);
}

export function dismissToast(id: number) {
  toastList.set(toastList().filter((x) => x.id !== id));
}

/// Render the toast stack (bottom-right). Place it at the app root, above
/// the content; toasts are dismissed manually (the runtime has no timers).
export function Toaster() {
  const t = theme();
  const items = toastList();
  if (items.length === 0) return <View style={{ flexGrow: 0 }} />;
  const cards = items.map((item) => {
    const destructive = item.variant === "destructive";
    return (
      <View
        key={"toast-" + item.id}
        style={{
          width: 320,
          padding: 14,
          borderRadius: 8,
          border: 1,
          borderColor: destructive ? t.destructive : t.border,
          backgroundColor: t.popover,
          color: t.popoverForeground,
          shadow: t.shadowLg,
          flexDirection: "row",
          alignItems: "flex-start",
          gap: 10,
          flexShrink: 0,
        }}
      >
        {destructive ? <Icon name="alert-circle" size={18} color={t.destructive} /> : <Icon name="check-circle" size={18} color={t.ok} />}
        <View style={{ flexGrow: 1, flexDirection: "column", gap: 2 }}>
          <Text value={item.title} style={{ fontSize: 13.5, fontWeight: "semibold", color: t.foreground }} />
          {item.description ? <Text value={item.description} style={{ fontSize: 12.5, color: t.mutedForeground }} /> : null}
        </View>
        <View
          onClick={() => dismissToast(item.id)}
          style={{ width: 22, height: 22, borderRadius: 5, alignItems: "center", justifyContent: "center", hover: { backgroundColor: t.accent } }}
        >
          <Icon name="x" size={13} color={t.mutedForeground} />
        </View>
      </View>
    );
  });
  return (
    <View
      style={{
        position: "absolute",
        right: 16,
        bottom: 16,
        flexDirection: "column",
        gap: 8,
        alignItems: "flex-end",
      }}
    >
      {cards}
    </View>
  );
}

export const Sonner = Toaster;
export const Toast = Toaster;
