/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// The table object panel: DBeaver's object editor. One tab holds two
/// sub-views:
///
///   属性  the table header form (name / engine / collation / charset /
///         comment / ...), a category rail (列 / 约束 / 外键 / 引用 / 索引 /
///         触发器 / 分区 / DDL) and the selected category's grid.
///   数据  a WHERE filter bar over the native data grid, with refresh and
///         CSV / Parquet export. Cells edit in place when the object is a
///         table with a primary key; views are read-only.
///
/// The panel is controlled: the app owns the table reference, the loaded
/// metadata caches, the data result and every handler.

import { theme } from "./theme";
import {
  alpha,
  Button as UiButton,
  ContextMenu,
  DropdownMenu,
  Icon as UiIcon,
  Input as UiInput,
  MenuList,
  ScrollArea as UiScrollArea,
  closeAllPanels,
  openPanel,
  overlayOpen,
  registerPanel,
  stateFor,
  type IconName,
  type MenuItemDef,
} from "../../../ui/index";
import { type QueryResult } from "./result_panel";

export type TableObjectKind = "mysql" | "local";

export interface TableObjectRef {
  kind: TableObjectKind;
  title: string;
  /// MySQL / Doris.
  alias?: string;
  db?: string;
  table?: string;
  /// Local DuckDB catalog.
  database?: string;
  schema?: string;
  /// A view (SHOW CREATE / DROP VIEW semantics).
  view?: boolean;
  /// The connection name shown in the header/status.
  sourceName?: string;
}

export interface TableInfoField {
  label: string;
  value: string;
}

export type ObjectLoadState = "idle" | "loading" | "ok" | "error";

export interface TableInfoView {
  state: ObjectLoadState;
  fields: TableInfoField[];
  description: string;
  error: string;
}

export interface TableGridView {
  state: ObjectLoadState;
  columns: string[];
  rows: (string | null)[][];
  error: string;
}

export interface TableDdlView {
  state: ObjectLoadState;
  text: string;
  error: string;
}

export interface ObjectCategory {
  key: string;
  label: string;
  icon: IconName;
}

export const MYSQL_OBJECT_CATEGORIES: ObjectCategory[] = [
  { key: "columns", label: "列", icon: "columns" },
  { key: "constraints", label: "约束", icon: "key-round" },
  { key: "foreignkeys", label: "外键", icon: "key-round" },
  { key: "references", label: "引用", icon: "list-tree" },
  { key: "indexes", label: "索引", icon: "list-tree" },
  { key: "triggers", label: "触发器", icon: "zap" },
  { key: "partitions", label: "分区", icon: "folder" },
  { key: "ddl", label: "DDL", icon: "file-code" },
];

export const LOCAL_OBJECT_CATEGORIES: ObjectCategory[] = [
  { key: "columns", label: "列", icon: "columns" },
  { key: "ddl", label: "DDL", icon: "file-code" },
];

const SUBTAB_H = 36;
const FORM_LABEL_W = 48;
const CATEGORY_W = 112;

interface TablePanelProps {
  object: TableObjectRef;
  mode: "properties" | "data";
  onMode: (mode: "properties" | "data") => void;

  // 数据
  result: QueryResult | null;
  running: boolean;
  /// Source column metadata (`varchar(50)`, …) keyed by name. The generic
  /// result type is only VARCHAR; MySQL's information_schema carries the
  /// length/precision the dbx header shows.
  columnTypes?: { [name: string]: string };
  /// The generated page SQL, shown on demand by 显示 SQL.
  sqlText: string;
  filter: string;
  onFilter: (text: string) => void;
  onApplyFilter: () => void;
  onRefresh: () => void;
  onExportCsv: () => void;
  onExportParquet: () => void;
  selectedRow: number;
  selectedColumn: number;
  onSelectRow: (index: number) => void;
  onSelectColumn: (index: number) => void;
  /// Server-side ordering (the header's sort glyph) and the value filter
  /// picked from the header's funnel menu.
  sortColumn: string;
  sortDesc: boolean;
  onSortColumn: (index: number, desc: boolean | null) => void;
  onFilterColumn: (index: number, value: string | null) => void;
  onClearColumnState: () => void;
  /// Committed inline edit (JSON row/col/value/tag); staged, not written.
  onCellEdit: (edit: string) => void;
  /// Right-press on a data cell (`row\ncol\nx\ny`): the app records the cell
  /// its context menu belongs to.
  onCellContext: (encoded: string) => void;
  /// The data grid's shadcn context menu items (复制 / 粘贴 / 复制行).
  gridMenuItems: MenuItemDef[];
  /// Echoed in the commit so a late edit finds its tab.
  editTag: string;

  // staged edits / drafts
  dataRows: (string | null)[][];
  deletedRows: number[];
  newRows: number[];
  dirtyCells: number[];
  dirtyCount: number;
  scrollRow: number;
  onNewRow: () => void;
  onDeleteRow: () => void;
  /// Duplicate the selected row as a new draft row.
  onCopyRow: () => void;
  onSubmit: () => void;
  onRollback: () => void;

  // pagination / auto-refresh
  page: number;
  pageSize: number;
  pageCount: number;
  totalRows: number;
  onPage: (page: number) => void;
  onPageSize: (size: number) => void;
  autoRefresh: number;
  onAutoRefresh: (seconds: number) => void;
  onAutoTick: () => void;

  // 属性
  onRefreshProperties: () => void;
  info: TableInfoView | null;
  category: string;
  categories: ObjectCategory[];
  onCategory: (key: string) => void;
  grid: TableGridView;
  ddl: TableDdlView | null;
}

function Field(props: {
  label: string;
  value: string;
  multiline?: boolean;
  height?: number;
}) {
  const t = theme();
  return (
    <View style={{ flexDirection: "row", alignItems: "flex-start", gap: 7, flexShrink: 0 }}>
      <View style={{ width: FORM_LABEL_W, paddingTop: props.multiline ? 6 : 5, alignItems: "flex-end" }}>
        <Text value={props.label} style={{ color: t.dim, fontSize: 10.5 }} />
      </View>
      <View
        style={{
          flexGrow: 1,
          height: props.height || 26,
          borderRadius: 4,
          border: 1,
          borderColor: t.border,
          backgroundColor: t.panel,
          padding: { left: 8, right: 8, top: props.multiline ? 5 : 0 },
          justifyContent: props.multiline ? "flex-start" : "center",
          overflow: "hidden",
        }}
      >
        <Text
          value={props.value.length > 0 ? props.value : "-"}
          style={{
            color: props.value.length > 0 ? t.text : t.faint,
            fontSize: 11,
            lineHeight: props.multiline ? 1.55 : 1.2,
            maxLines: props.multiline ? 3 : 1,
          }}
        />
      </View>
    </View>
  );
}

function StateView(props: {
  state: ObjectLoadState;
  error: string;
  empty: string;
  children?: Child[];
}) {
  const t = theme();
  if (props.state === "loading" || props.state === "idle") {
    return (
      <View style={{ flexGrow: 1, alignItems: "center", justifyContent: "center", gap: 8 }}>
        <UiIcon name="loader" size={17} color={t.brand} spin />
        <Text value="正在加载…" style={{ color: t.dim, fontSize: 11.5 }} />
      </View>
    );
  }
  if (props.state === "error") {
    return (
      <View style={{ flexGrow: 1, alignItems: "center", justifyContent: "center", padding: 24 }}>
        <View
          style={{
            maxWidth: 560,
            flexDirection: "row",
            alignItems: "flex-start",
            gap: 9,
            padding: 13,
            borderRadius: 8,
            border: 1,
            borderColor: "#33EF4444",
            backgroundColor: "#0DEF4444",
          }}
        >
          <UiIcon name="alert-circle" size={15} color={t.danger} />
          <Text value={props.error || "加载失败"} style={{ color: t.dim, fontSize: 11.5, lineHeight: 1.5 }} />
        </View>
      </View>
    );
  }
  const children = (props.children || []).filter((c) => c !== null && c !== undefined);
  if (children.length > 0) {
    return <View style={{ flexGrow: 1, flexDirection: "column", overflow: "hidden" }}>{children}</View>;
  }
  return (
    <View style={{ flexGrow: 1, alignItems: "center", justifyContent: "center" }}>
      <Text value={props.empty} style={{ color: t.faint, fontSize: 11.5 }} />
    </View>
  );
}

function PaneTab(props: {
  label: string;
  icon: IconName;
  active: boolean;
  onClick: () => void;
}) {
  const t = theme();
  return (
    <View
      onClick={props.onClick}
      style={{
        height: SUBTAB_H,
        flexDirection: "row",
        alignItems: "center",
        gap: 5,
        padding: { left: 13, right: 13 },
        flexShrink: 0,
        border: { bottom: 2 },
        borderColor: props.active ? t.brand : "transparent",
        color: props.active ? t.text : t.dim,
        hover: { backgroundColor: props.active ? "transparent" : "#0A000000" },
      }}
    >
      <UiIcon name={props.icon} size={13} color={props.active ? t.brand : t.faint} />
      <Text
        value={props.label}
        style={{
          color: props.active ? t.text : t.dim,
          fontSize: 11.5,
          fontWeight: props.active ? "semibold" : "medium",
        }}
      />
    </View>
  );
}

/// An approximate painted width: CJK/full-width glyphs are twice an ASCII
/// character at this font size.
function textWidth(s: string): number {
  let w = 0;
  for (let i = 0; i < s.length; i++) w += s.charCodeAt(i) > 255 ? 11.5 : 6.4;
  return w;
}

/// The native grid inside a horizontal scroller: columns auto-fit their
/// header/sample values (capped), so a wide table scrolls instead of
/// squeezing the trailing columns out of the viewport.
function GridTable(props: {
  columns: string[];
  rows: (string | null)[][];
  maxRows?: number;
}) {
  const t = theme();
  const maxRows = props.maxRows || 500;
  const rows = props.rows.slice(0, maxRows);
  const widths = props.columns.map((name, i) => {
    let w = textWidth(name);
    const sample = Math.min(rows.length, 30);
    for (let r = 0; r < sample; r++) {
      const value = rows[r][i];
      if (value) w = Math.max(w, textWidth(value));
    }
    return Math.max(56, Math.min(320, Math.ceil(w + 24)));
  });
  let total = 0;
  for (let i = 0; i < widths.length; i++) total += widths[i];
  // A narrow table grows its columns over the panel (no pointless blank
  // strip); a wide one keeps fitted widths and scrolls horizontally.
  if (total < 860) {
    return (
      <Table
        columns={props.columns.map((name) => ({ name }))}
        resizable
        rows={rows}
        maxRows={maxRows}
        fontSize={11.5}
        textColor={t.gridText}
        dimColor={t.faint}
        headerBackground={t.gridHeader}
        zebraBackground={t.gridZebra}
        borderColor={t.gridBorder}
        style={{ flexGrow: 1, backgroundColor: t.bg }}
      />
    );
  }
  return (
    <UiScrollArea direction="horizontal" style={{ flexGrow: 1, backgroundColor: t.bg }}>
      <Table
        columns={props.columns.map((name, i) => ({ name, width: widths[i] }))}
        resizable
        rows={rows}
        maxRows={maxRows}
        fontSize={11.5}
        textColor={t.gridText}
        dimColor={t.faint}
        headerBackground={t.gridHeader}
        zebraBackground={t.gridZebra}
        borderColor={t.gridBorder}
        style={{ width: total, flexGrow: 0, backgroundColor: t.bg }}
      />
    </UiScrollArea>
  );
}

export function TablePanel(props: TablePanelProps) {
  const t = theme();
  const obj = props.object;
  const info = props.info;
  const source = obj.sourceName || (obj.kind === "mysql" ? obj.alias || "" : obj.database || "");
  const categoryLabel = (() => {
    for (let i = 0; i < props.categories.length; i++) {
      if (props.categories[i].key === props.category) return props.categories[i].label;
    }
    return "";
  })();

  const dataColumns = (props.result ? props.result.columns : []).map((col, i) => {
    let w = textWidth(col.name);
    const sample = Math.min(props.dataRows.length, 30);
    for (let r = 0; r < sample; r++) {
      const value = props.dataRows[r][i];
      if (value) w = Math.max(w, textWidth(value));
    }
    return {
      name: col.name,
      type: (props.columnTypes && props.columnTypes[col.name]) || (col.type ? col.type.toLowerCase() : undefined),
      width: Math.max(56, Math.min(320, Math.ceil(w + 24))),
    };
  });
  const sortIndex = (() => {
    if (!props.result || !props.sortColumn) return -1;
    for (let i = 0; i < props.result.columns.length; i++) {
      if (props.result.columns[i].name === props.sortColumn) return i;
    }
    return -1;
  })();

  // ---- the header's funnel menu ---------------------------------------
  // The native DataGrid posts `index\nx\ny`; the shared overlay host draws
  // the same MenuPanel the tree / editor use, anchored at the header.
  const menuId = "tp-colmenu-" + obj.kind + "-" + obj.title;
  const colMenu = stateFor<{ index: number; x: number; y: number } | null>(
    menuId + "-state",
    null,
  );
  const openColumnMenu = (encoded: string) => {
    const first = encoded.indexOf("\n");
    const second = first >= 0 ? encoded.indexOf("\n", first + 1) : -1;
    if (first < 0 || second < 0) return;
    const index = parseInt(encoded.slice(0, first), 10);
    const x = parseFloat(encoded.slice(first + 1, second));
    const y = parseFloat(encoded.slice(second + 1));
    if (isNaN(index) || isNaN(x) || isNaN(y)) return;
    colMenu.set({ index: index, x: x, y: y });
    openPanel(menuId);
  };
  let columnMenuItems: MenuItemDef[] = [];
  const menuAt = colMenu();
  if (menuAt && props.result) {
    const col = props.result.columns[menuAt.index];
    if (col) {
      const sorted = props.sortColumn === col.name;
      // Distinct values from the loaded page: enough for dbx's value
      // filters without another round-trip.
      const values: (string | null)[] = [];
      const seen: { [key: string]: boolean } = {};
      for (let r = 0; r < props.dataRows.length && values.length < 40; r++) {
        const v = props.dataRows[r][menuAt.index];
        const key = v === null ? "\u0000NULL" : "v:" + v;
        if (seen[key]) continue;
        seen[key] = true;
        values.push(v);
      }
      const valueItems: MenuItemDef[] = [];
      for (let i = 0; i < values.length; i++) {
        const v = values[i];
        valueItems.push({
          label: v === null ? "(NULL)" : v === "" ? "(空字符串)" : v,
          onClick: () => props.onFilterColumn(menuAt.index, v),
        });
      }
      if (valueItems.length === 0) {
        valueItems.push({
          label: "当前页无值",
          icon: "info",
          iconColor: t.faint,
          disabled: true,
          onClick: () => {},
        });
      }
      const selectedValue = (() => {
        if (props.selectedColumn !== menuAt.index || props.selectedRow < 0) return undefined;
        const row = props.dataRows[props.selectedRow];
        return row ? row[menuAt.index] : undefined;
      })();
      columnMenuItems = [
        {
          label: "升序",
          icon: "chevron-up",
          checked: sorted && !props.sortDesc,
          onClick: () => props.onSortColumn(menuAt.index, false),
        },
        {
          label: "降序",
          icon: "chevron-down",
          checked: sorted && props.sortDesc,
          onClick: () => props.onSortColumn(menuAt.index, true),
        },
        {
          label: "清除排序",
          icon: "x",
          disabled: !sorted,
          onClick: () => props.onSortColumn(menuAt.index, null),
        },
        { separator: true },
        {
          label: "本地值筛选",
          icon: "filter",
          iconColor: t.brand,
          disabled: selectedValue === undefined,
          onClick: () => props.onFilterColumn(menuAt.index, selectedValue === undefined ? null : selectedValue),
        },
        {
          label: "数据库值筛选",
          icon: "database",
          children: valueItems,
        },
        { separator: true },
        {
          label: "清除",
          icon: "trash",
          iconColor: t.danger,
          onClick: props.onClearColumnState,
        },
      ];
    }
  }
  registerPanel(menuId, () =>
    overlayOpen(menuId) && menuAt ? (
      <MenuList
        id={menuId}
        items={columnMenuItems}
        width={190}
        rowHeight={26}
        at={{ x: menuAt.x, y: menuAt.y }}
      />
    ) : null,
  );
  const sumLabel = (() => {
    if (props.selectedColumn < 0) return "Σ 求和: 0";
    let sum = 0;
    let any = false;
    for (let r = 0; r < props.dataRows.length; r++) {
      const v = props.dataRows[r][props.selectedColumn];
      if (v === null || v === "") continue;
      const n = Number(v);
      if (!isNaN(n)) {
        sum += n;
        any = true;
      }
    }
    return "Σ 求和: " + (any ? String(Math.round(sum * 100) / 100) : "0");
  })();
  const statusLine =
    props.result && props.result.columns.length > 0
      ? sumLabel +
        " · 共 " +
        props.result.total +
        " 行（总计 " +
        (props.totalRows >= 0 ? props.totalRows : "?") +
        " 行） · " +
        props.result.columns.length +
        " 列 · " +
        props.result.ms +
        " ms"
      : sumLabel + " · 0 行";

  const showSql = stateFor<boolean>("tp-show-sql-" + obj.kind + "-" + obj.title, false);

  const dataPane = (
    <View style={{ flexGrow: 1, flexDirection: "column", overflow: "hidden" }}>
      <Ticker interval={props.autoRefresh * 1000} onTick={props.onAutoTick} />
      <View
        style={{
          height: 38,
          flexDirection: "row",
          alignItems: "center",
          gap: 6,
          padding: { left: 10, right: 10 },
          borderBottom: 1,
          borderColor: t.border,
          backgroundColor: t.panel,
          flexShrink: 0,
        }}
      >
        <UiButton
          variant="outline"
          size="xs"
          icon="file-code"
          style={{ height: 24, borderRadius: 5 }}
          onClick={() => showSql.set(!showSql())}
        >
          <Text value={showSql() ? "隐藏 SQL" : "显示 SQL"} />
        </UiButton>
        <UiButton
          variant="ghost"
          size="icon-sm"
          icon="filter"
          style={{ width: 24, height: 24 }}
          onClick={props.onApplyFilter}
        />
        <View style={{ flexGrow: 1 }}>
          <UiInput
            id={"tp-filter-" + obj.title}
            value={props.filter}
            onInput={props.onFilter}
            onSubmit={props.onApplyFilter}
            placeholder="输入一个 SQL 表达式来过滤结果，回车应用"
            style={{
              height: 26,
              backgroundColor: t.bg,
              color: t.text,
              fontSize: 11,
              padding: { left: 8, top: 2, bottom: 2, right: 8 },
              borderRadius: 5,
              border: 1,
              borderColor: t.border,
              focus: {
                borderColor: t.brand,
                shadow: { x: 0, y: 0, blur: 0, spread: 0, color: "#00000000" },
              },
            }}
          />
        </View>
        <DropdownMenu
          id={"tp-auto-" + obj.title}
          label={props.autoRefresh > 0 ? "自动 " + props.autoRefresh + "s" : "自动"}
          width={118}
          items={[
            {
              label: "关闭自动刷新",
              checked: props.autoRefresh === 0,
              onClick: () => props.onAutoRefresh(0),
            },
            {
              label: "每 5 秒",
              checked: props.autoRefresh === 5,
              onClick: () => props.onAutoRefresh(5),
            },
            {
              label: "每 10 秒",
              checked: props.autoRefresh === 10,
              onClick: () => props.onAutoRefresh(10),
            },
            {
              label: "每 30 秒",
              checked: props.autoRefresh === 30,
              onClick: () => props.onAutoRefresh(30),
            },
          ]}
          triggerStyle={{
            height: 24,
            padding: { left: 7, right: 7 },
            border: 1,
            borderColor: t.border,
            backgroundColor: t.bg,
            fontSize: 10.5,
            gap: 4,
          }}
        />
      </View>

      {showSql() ? (
        <UiScrollArea
          direction="vertical"
          style={{
            height: 62,
            flexShrink: 0,
            backgroundColor: t.panelAlt,
            borderBottom: 1,
            borderColor: t.border,
          }}
        >
          <View style={{ padding: { left: 11, right: 11, top: 8, bottom: 8 } }}>
            <Text
              value={props.sqlText}
              style={{
                color: t.dim,
                fontSize: 10.5,
                fontFamily: "Consolas",
                lineHeight: 1.5,
              }}
            />
          </View>
        </UiScrollArea>
      ) : null}

      {props.running && !props.result ? (
        <StateView state="loading" error="" empty="" />
      ) : props.result && props.result.columns.length > 0 ? (
        <ContextMenu
          id={"tp-grid-menu-" + obj.title}
          items={props.gridMenuItems}
          width={168}
          style={{ flexGrow: 1 }}
        >
          <DataGrid
            key={"dg-" + obj.title}
            columns={dataColumns}
            rows={props.dataRows}
            maxRows={props.dataRows.length}
            selectedRow={props.selectedRow}
            selectedColumn={props.selectedColumn}
            onRowSelect={props.onSelectRow}
            onColumnSelect={props.onSelectColumn}
            sortColumn={sortIndex}
            sortDesc={props.sortDesc}
            onSort={(index: number) => {
              if (!props.result) return;
              const col = props.result.columns[index];
              if (!col) return;
              if (props.sortColumn !== col.name) props.onSortColumn(index, false);
              else if (!props.sortDesc) props.onSortColumn(index, true);
              else props.onSortColumn(index, null);
            }}
            onHeaderFilter={openColumnMenu}
            rowNumbers
            editable={!obj.view && !props.running}
            onCellEdit={props.onCellEdit}
            onCellContext={props.onCellContext}
            editTag={props.editTag}
            deletedRows={props.deletedRows}
            newRows={props.newRows}
            dirtyCells={props.dirtyCells}
            scrollToRow={props.scrollRow}
            textColor={t.gridText}
            dimColor={t.faint}
            headerBackground={t.gridHeader}
            headerSelectedBackground={t.brand}
            headerSelectedTextColor="#FFFFFF"
            zebraBackground={t.gridZebra}
            selectedBackground={t.gridSelected}
            selectedColumnBackground={t.gridSelectedColumn}
            rowNumberBackground={t.gridHeader}
            borderColor={t.gridBorder}
            trackColor={t.panelAlt}
            thumbColor={alpha(t.gridText, 0.28)}
            fontSize={11.5}
            style={{ flexGrow: 1, backgroundColor: t.bg }}
          />
        </ContextMenu>
      ) : props.result && props.result.message ? (
        <StateView state="error" error={props.result.message} empty="" />
      ) : (
        <View style={{ flexGrow: 1, alignItems: "center", justifyContent: "center" }}>
          <Text value="暂无数据，点击刷新加载" style={{ color: t.faint, fontSize: 11.5 }} />
        </View>
      )}

      <View
        style={{
          height: 34,
          flexDirection: "row",
          alignItems: "center",
          gap: 5,
          padding: { left: 8, right: 8 },
          borderTop: 1,
          borderColor: t.border,
          backgroundColor: t.panel,
          flexShrink: 0,
          overflow: "hidden",
        }}
      >
        {/* DBeaver's bottom action row: refresh/save/cancel + row edits on
            the left, then export / page size / navigation / status. All
            controls keep their shadcn styling. */}
        <UiButton
          variant="outline"
          size="xs"
          icon="refresh"
          style={{ height: 24, borderRadius: 5 }}
          disabled={props.running}
          onClick={props.onRefresh}
        >
          <Text value="刷新" />
        </UiButton>
        <UiButton
          variant="outline"
          size="xs"
          style={{
            height: 24,
            borderRadius: 5,
            padding: { left: 10, right: 11 },
            backgroundColor: props.dirtyCount > 0 ? t.brandSoft : t.panelAlt,
            color: props.dirtyCount > 0 ? t.brand : t.faint,
            borderColor: props.dirtyCount > 0 ? t.brand : t.border,
          }}
          disabled={props.dirtyCount === 0 || props.running}
          onClick={props.onSubmit}
        >
          <Text value={props.dirtyCount > 0 ? "保存 " + props.dirtyCount : "保存"} />
        </UiButton>
        <UiButton
          variant="outline"
          size="xs"
          style={{ height: 24, borderRadius: 5 }}
          disabled={props.dirtyCount === 0 || props.running}
          onClick={props.onRollback}
        >
          <Text value="回滚" />
        </UiButton>
        <View style={{ width: 1, height: 16, backgroundColor: t.border, flexShrink: 0 }} />
        <UiButton
          variant="outline"
          size="xs"
          icon="plus"
          style={{ height: 24, borderRadius: 5 }}
          disabled={obj.view || props.running}
          onClick={props.onNewRow}
        >
          <Text value="新增行" />
        </UiButton>
        <UiButton
          variant="outline"
          size="xs"
          icon="trash"
          style={{ height: 24, borderRadius: 5 }}
          disabled={obj.view || props.running || props.selectedRow < 0}
          onClick={props.onDeleteRow}
        >
          <Text value="删除行" />
        </UiButton>
        <UiButton
          variant="outline"
          size="xs"
          icon="copy"
          style={{ height: 24, borderRadius: 5 }}
          disabled={obj.view || props.running || props.selectedRow < 0}
          onClick={props.onCopyRow}
        >
          <Text value="复制行" />
        </UiButton>

        <View style={{ flexGrow: 1 }} />

        <DropdownMenu
          id={"tp-export-" + obj.title}
          label="导出数据"
          icon="download"
          width={136}
          align="end"
          items={[
            { label: "导出 CSV", icon: "download", onClick: props.onExportCsv },
            { label: "导出 Parquet", icon: "save", onClick: props.onExportParquet },
          ]}
          triggerStyle={{
            height: 24,
            padding: { left: 6, right: 6 },
            border: 1,
            borderColor: t.border,
            backgroundColor: t.bg,
            fontSize: 10,
            gap: 3,
          }}
        />
        <DropdownMenu
          id={"tp-size-" + obj.title}
          label={props.pageSize + " 行/页"}
          width={110}
          align="end"
          items={[50, 100, 200, 500].map((n) => ({
            label: n + " 行/页",
            checked: props.pageSize === n,
            onClick: () => props.onPageSize(n),
          }))}
          triggerStyle={{
            height: 24,
            padding: { left: 5, right: 5 },
            border: 1,
            borderColor: t.border,
            backgroundColor: t.bg,
            fontSize: 9.5,
            gap: 3,
          }}
        />
        {[
          { label: "«", page: 0, disabled: props.page <= 0 },
          { label: "‹", page: props.page - 1, disabled: props.page <= 0 },
        ].map((b, i) => (
          <UiButton
            key={"pg-prev-" + i}
            variant="ghost"
            size="icon-sm"
            disabled={b.disabled || props.running || props.dirtyCount > 0}
            onClick={() => props.onPage(b.page)}
            style={{ width: 20, height: 20 }}
          >
            <Text value={b.label} style={{ fontSize: 11 }} />
          </UiButton>
        ))}
        <View
          style={{
            minWidth: 44,
            height: 20,
            padding: { left: 5, right: 5 },
            border: 1,
            borderColor: t.border,
            borderRadius: 4,
            backgroundColor: t.bg,
            alignItems: "center",
            justifyContent: "center",
            flexShrink: 0,
          }}
        >
          <Text
            value={String(props.page + 1) + " / " + props.pageCount}
            style={{ color: t.text, fontSize: 10 }}
          />
        </View>
        {[
          { label: "›", page: props.page + 1, disabled: props.page >= props.pageCount - 1 },
          { label: "»", page: props.pageCount - 1, disabled: props.page >= props.pageCount - 1 },
        ].map((b, i) => (
          <UiButton
            key={"pg-next-" + i}
            variant="ghost"
            size="icon-sm"
            disabled={b.disabled || props.running || props.dirtyCount > 0}
            onClick={() => props.onPage(b.page)}
            style={{ width: 20, height: 20 }}
          >
            <Text value={b.label} style={{ fontSize: 11 }} />
          </UiButton>
        ))}
        <View style={{ width: 1, height: 16, backgroundColor: t.border, flexShrink: 0 }} />
        <Text
          value={statusLine}
          style={{
            color: t.dim,
            fontSize: 9.5,
            flexShrink: 1,
            noWrap: true,
            maxLines: 1,
            overflow: "hidden",
          }}
        />
      </View>
    </View>
  );

  const grid = props.grid;
  const isDdl = props.category === "ddl";
  const ddl = props.ddl;
  const propertiesBody = isDdl ? (
    ddl && ddl.state === "ok" && ddl.text.length > 0 ? (
      <UiScrollArea direction="vertical" style={{ flexGrow: 1, backgroundColor: t.bg }}>
        <View style={{ padding: 12 }}>
          <Text
            value={ddl.text}
            style={{
              color: t.text,
              fontSize: 11.5,
              fontFamily: "Consolas",
              lineHeight: 1.55,
            }}
          />
        </View>
      </UiScrollArea>
    ) : (
      <StateView
        state={ddl ? ddl.state : "idle"}
        error={ddl ? ddl.error : ""}
        empty="暂无 DDL"
      />
    )
  ) : grid.state === "ok" && grid.columns.length > 0 ? (
    <GridTable columns={grid.columns} rows={grid.rows} />
  ) : (
    <StateView state={grid.state} error={grid.error} empty="暂无数据" />
  );

  const fields = info ? info.fields : [];
  const nameField = fields.length > 0 ? fields[0] : { label: "表名", value: obj.title };
  const rightFields = fields.length > 1 ? fields.slice(1) : [];
  const rightMid = Math.ceil(rightFields.length / 2);
  const infoState = info ? info.state : "loading";

  const propertiesPane = (
    <View style={{ flexGrow: 1, flexDirection: "column", overflow: "hidden" }}>
      <View
        style={{
          flexDirection: "row",
          gap: 24,
          padding: { left: 14, right: 14, top: 10, bottom: 12 },
          borderBottom: 1,
          borderColor: t.border,
          backgroundColor: t.panel,
          flexShrink: 0,
        }}
      >
        <View style={{ flexGrow: 1, flexDirection: "column", gap: 6, minWidth: 280 }}>
          <Field label={nameField.label} value={nameField.value} />
          <Field
            label="描述"
            value={info ? info.description : ""}
            multiline
            height={54}
          />
          {infoState === "error" ? (
            <Text
              value={info ? info.error : ""}
              style={{ color: t.danger, fontSize: 10.5, marginLeft: FORM_LABEL_W + 7 }}
            />
          ) : null}
        </View>
        <View style={{ width: 540, flexDirection: "row", gap: 20, flexShrink: 0 }}>
          <View style={{ flexGrow: 1, flexDirection: "column", gap: 6 }}>
            {rightFields.slice(0, rightMid).map((f, i) => (
              <Field key={"rf-a-" + i} label={f.label} value={f.value} />
            ))}
          </View>
          <View style={{ flexGrow: 1, flexDirection: "column", gap: 6 }}>
            {rightFields.slice(rightMid).map((f, i) => (
              <Field key={"rf-b-" + i} label={f.label} value={f.value} />
            ))}
          </View>
        </View>
      </View>

      <View style={{ flexGrow: 1, flexDirection: "row", overflow: "hidden" }}>
        <View
          style={{
            width: CATEGORY_W,
            flexGrow: 0,
            flexShrink: 0,
            backgroundColor: t.panel,
            flexDirection: "column",
          }}
        >
          <View style={{ padding: { left: 6, right: 6, top: 6, bottom: 6 }, flexDirection: "column", gap: 1 }}>
            {props.categories.map((cat) => {
              const on = cat.key === props.category;
              return (
                <View
                  key={cat.key}
                  onClick={() => props.onCategory(cat.key)}
                  style={{
                    height: 26,
                    flexDirection: "row",
                    alignItems: "center",
                    gap: 6,
                    padding: { left: 7, right: 7 },
                    borderRadius: 4,
                    backgroundColor: on ? t.brandSoft : "transparent",
                    color: on ? t.brand : t.dim,
                    hover: { backgroundColor: on ? t.brandSoft : t.hover },
                  }}
                >
                  <UiIcon name={cat.icon} size={12} color={on ? t.brand : t.faint} />
                  <Text
                    value={cat.label}
                    style={{
                      color: on ? t.brand : t.dim,
                      fontSize: 11,
                      fontWeight: on ? "semibold" : "regular",
                    }}
                  />
                </View>
              );
            })}
          </View>
        </View>
        <View style={{ flexGrow: 1, flexDirection: "column", overflow: "hidden", borderLeft: 1, borderColor: t.border }}>
          {propertiesBody}
          <View
            style={{
              height: 26,
              flexDirection: "row",
              alignItems: "center",
              padding: { left: 10, right: 10 },
              borderTop: 1,
              borderColor: t.border,
              backgroundColor: t.panel,
              flexShrink: 0,
            }}
          >
            <Text
              value={
                isDdl
                  ? "DDL"
                  : categoryLabel +
                    (grid.state === "ok" ? " · " + grid.rows.length + " 项" : "")
              }
              style={{ color: t.faint, fontSize: 10.5, flexGrow: 1 }}
            />
            <Text value={source} style={{ color: t.faint, fontSize: 10.5 }} />
          </View>
        </View>
      </View>
    </View>
  );

  return (
    <View
      style={{
        flexGrow: 1,
        flexBasis: 0,
        flexShrink: 1,
        flexDirection: "column",
        overflow: "hidden",
        backgroundColor: t.bg,
      }}
    >
      <View
        style={{
          height: SUBTAB_H,
          flexDirection: "row",
          alignItems: "center",
          borderBottom: 1,
          borderColor: t.border,
          backgroundColor: t.bg,
          flexShrink: 0,
          paddingLeft: 4,
        }}
      >
        <PaneTab
          label="属性"
          icon="table"
          active={props.mode === "properties"}
          onClick={() => props.onMode("properties")}
        />
        <PaneTab
          label="数据"
          icon="columns"
          active={props.mode === "data"}
          onClick={() => props.onMode("data")}
        />
        <View style={{ flexGrow: 1 }} />
        <UiButton
          variant="ghost"
          size="icon-sm"
          icon="refresh"
          onClick={props.onRefreshProperties}
        />
        <View style={{ width: 6 }} />
        <Text value={obj.title} style={{ color: t.faint, fontSize: 10.5, marginRight: 12 }} />
      </View>
      {props.mode === "data" ? dataPane : propertiesPane}
    </View>
  );
}
