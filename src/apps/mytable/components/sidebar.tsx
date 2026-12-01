/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// MyTable's left rail, modelled on DBeaver's docked navigator:
///
///   [ 连接 | 项目 ]  ⟳  «           the dock tab strip (two panels)
///   [ search ……………………… ]          one filter for both panels
///   ▾ 本地数据库             3       connections → "表" folder → tables
///      ▾ 表 (3)                     → "列" folder → typed columns
///         ▸ products
///   [ 7 张表 · 0 个连接 ]            footer statistics
///   [ 文件 4 ]                      the object/file browser dock
///   名称                  数据源
///   ck_csv                本地
///
/// The rail is a draggable vertical split (connection navigator over the
/// file browser) inside a draggable horizontal split (rail against the
/// editor). The 项目 tab lists the open scripts, bookmark shortcuts and the
/// data sources, the way DBeaver's Projects panel does.
///
/// Controlled: the app owns the catalog, expansion/selection state and
/// handlers. Rows report a unique `payload` (labels may repeat - every
/// connection has a "表" folder), and table payloads are their row labels
/// so the app can resolve them back to catalog rows.

import { theme } from "./theme";
import {
  ContextMenu,
  MenuItemDef,
  Icon as UiIcon,
  Input as UiInput,
  ScrollArea as UiScrollArea,
  closePanel,
  openPanel,
  overlayOpen,
  registerPanel,
  stateFor,
} from "../../../ui/index";
import {
  MYSQL_SYS_INFO,
  MysqlColumnState,
  MysqlDbState,
  MysqlObject,
  MysqlObjectState,
  MysqlUserState,
  dbKey,
  mysqlFolderKey,
  mysqlInfoKey,
  mysqlUserKey,
  objKey,
  objectKey,
  sourceAlias,
  tableItemKey,
  tableKey,
  tableMetaKey,
  tableObjects,
} from "./mysql";

/// One row of the `catalog` op: a table/view in some database and schema.
export interface CatalogRow {
  database: string;
  schema: string;
  table: string;
  /// "TABLE" / "VIEW" (the host's catalog op reports it).
  kind?: string;
}

/// A persisted connection / file source (the `sources` op rows).
export interface SourceEntry {
  kind: "mysql" | "es" | "file" | "postgres" | "doris" | "s3";
  name: string;
  /// The DuckDB identifier the host derives from `name` (or the file
  /// name): the catalog schema (es / s3) or attached database
  /// (mysql / doris / postgres) name.
  alias?: string;
  detail?: string;
  /// The connection color picked in the new-connection wizard; older
  /// records have none and fall back to the palette order.
  color?: string;
}

/// One column of an expanded table (the app's duckdb_columns() rows).
export interface ColumnInfo {
  name: string;
  type: string;
}

export type SidebarTab = "connections" | "projects";

interface TreeItem {
  label: string;
  depth: number;
  hasChildren: boolean;
  expanded: boolean;
  icon: string;
  iconColor?: string;
  /// A trailing status dot (green = the source is attached).
  dotColor?: string;
  /// Opt this row into the row-wide hover card (the connection rows).
  hoverCard?: boolean;
  id: number;
  note: string;
  payload: string;
}

/// A row's tree label: unique per catalog (schema-qualified except for the
/// local database's default schema, which is what users query bare).
export function rowLabel(r: CatalogRow): string {
  if (r.database === "memory" && r.schema === "main") return r.table;
  if (r.database === "memory") return r.schema + "." + r.table;
  return r.database + "." + r.table;
}

/// The quoted three-part reference the SQL editor needs: catalog, schema,
/// table - works for every source kind in DuckDB.
export function rowQualified(r: CatalogRow): string {
  return '"' + r.database + '"."' + r.schema + '"."' + r.table + '"';
}

/// The columns cache key for a catalog row (the app's `columns` map).
export function columnsKey(r: CatalogRow): string {
  return r.database + "|" + r.schema + "|" + r.table;
}

/// The expandable "表" folder under one connection group.
export function tablesKey(groupLabel: string): string {
  return "__tables__" + groupLabel;
}

/// The expandable "列" folder under one table.
export function columnsFolderKey(label: string): string {
  return "__columns__" + label;
}

interface SidebarProps {
  catalog: CatalogRow[];
  sources: SourceEntry[];
  tab: SidebarTab;
  collapsed: boolean;
  selected: string;
  expanded: { [key: string]: boolean };
  columns: { [key: string]: ColumnInfo[] };
  filter: string;
  /// The toolbar's connection scope ("全部连接" shows every group).
  sourceFilter: string;
  /// The open query tabs and their titles (the 项目 → 脚本 tree).
  tabs: { id: number; title: string }[];
  activeTabId: number;
  filesCollapsed: boolean;
  /// The MySQL/Doris metadata caches (databases, objects, columns) keyed by
  /// the shared helpers in `mysql.ts`.
  mysqlDatabases: { [alias: string]: MysqlDbState };
  mysqlObjects: { [key: string]: MysqlObjectState };
  mysqlColumns: { [key: string]: MysqlColumnState };
  /// The 用户 folder's account list per source.
  mysqlUsers: { [alias: string]: MysqlUserState };
  /// Source group label → attached. The group row shows a green status dot.
  connectedGroups: { [label: string]: boolean };
  onTab: (tab: SidebarTab) => void;
  onSelect: (payload: string) => void;
  onToggle: (payload: string) => void;
  onFilter: (text: string) => void;
  onCollapse: () => void;
  onExpand: () => void;
  onRefresh: () => void;
  onToggleFiles: () => void;
  onFocusSource: (groupLabel: string) => void;
  /// A row was right-pressed: `payload \n x \n y` from the native tree.
  onNodeMenu: (encoded: string) => void;
  /// The shadcn <ContextMenu> items for the last pressed row. The tree is
  /// wrapped in the library ContextMenu, so the overlay/outside-click
  /// behaviour is the same component the editor uses.
  treeMenuItems: MenuItemDef[];
  /// A row was double-clicked (table rows open their object panel).
  onNodeDoubleClick: (payload: string) => void;
}

interface Group {
  label: string;
  icon: string;
  color: string;
  rows: CatalogRow[];
  /// The saved source behind this branch (MySQL/Doris branches use it to
  /// resolve their attached alias; other sources use it for context menus).
  source?: SourceEntry;
}

/// Order the catalog rows into source branches. Local first, then the saved
/// sources in the order the user added them (which is also the order the
/// catalog rows come back in, but the sources list is the stable anchor: a
/// connection still showing nothing stays visible).
export function groupsFor(catalog: CatalogRow[], sources: SourceEntry[]): Group[] {
  const groups: Group[] = [];
  const push = (
    label: string,
    icon: string,
    color: string,
    pred: (r: CatalogRow) => boolean,
    source?: SourceEntry,
    keepEmpty?: boolean,
  ) => {
    const rows = catalog.filter(pred);
    if (rows.length === 0 && !keepEmpty) return;
    groups.push({ label, icon, color, rows, source });
  };
  push("本地数据库", "database", theme().brand, (r) => r.database === "memory" && r.schema === "main");
  push("文件", "file", theme().conn[3], (r) => r.database === "memory" && r.schema === "files");
  let connIndex = 0;
  for (let i = 0; i < sources.length; i++) {
    const s = sources[i];
    const alias = sourceAlias(s);
    if (s.kind === "mysql" || s.kind === "doris" || s.kind === "postgres") {
      const tag = s.kind === "mysql" ? "MySQL" : s.kind === "doris" ? "Doris" : "PostgreSQL";
      // MySQL / Doris keep their branch even before metadata arrives (and
      // while the database navigator is loading); other host databases
      // still appear only once the catalog has rows.
      push(
        tag + " · " + s.name,
        s.kind === "mysql" || s.kind === "doris" ? "dolphin" : "database",
        s.color || theme().conn[connIndex % theme().conn.length],
        (r) => r.database === alias,
        s,
        s.kind === "mysql" || s.kind === "doris",
      );
      connIndex++;
    } else if (s.kind === "es" || s.kind === "s3") {
      const tag = s.kind === "es" ? "ES" : "S3";
      push(
        tag + " · " + s.name,
        s.kind === "es" ? "zap" : "folder",
        s.color || theme().conn[connIndex % theme().conn.length],
        (r) => r.database === "memory" && r.schema === alias,
        s,
      );
      connIndex++;
    } else if (s.kind === "file") {
      push(
        "文件 · " + s.name,
        "file",
        theme().conn[3],
        (r) => r.database === "memory" && r.schema === alias,
        s,
      );
      connIndex++;
    }
  }
  // Anything the sources list does not explain (an ES schema whose source
  // record vanished, an attach done by hand): still show the rows.
  const explained = (r: CatalogRow) =>
    (r.database === "memory" && (r.schema === "main" || r.schema === "files")) ||
    sources.some(
      (s) =>
        ((s.kind === "mysql" || s.kind === "doris" || s.kind === "postgres") &&
          r.database === sourceAlias(s)) ||
        ((s.kind === "es" || s.kind === "s3" || s.kind === "file") &&
          r.database === "memory" &&
          r.schema === sourceAlias(s)),
    );
  const rest = catalog.filter((r) => !explained(r));
  const seen: { [key: string]: boolean } = {};
  for (let i = 0; i < rest.length; i++) {
    const key = rest[i].database + "." + rest[i].schema;
    if (seen[key]) continue;
    seen[key] = true;
    push(key, "database", theme().conn[connIndex % theme().conn.length], (r) => r.database === rest[i].database && r.schema === rest[i].schema);
    connIndex++;
  }
  return groups;
}

// --- small chrome pieces ---------------------------------------------------

/// A compact icon action (refresh, collapse, ...) with a hover wash.
function IconAction(props: {
  icon?: string;
  glyph?: string;
  color: string;
  hover: string;
  size?: number;
  onClick?: () => void;
}) {
  const size = props.size || 22;
  return (
    <View
      onClick={props.onClick}
      style={{
        width: size,
        height: size,
        borderRadius: 5,
        alignItems: "center",
        justifyContent: "center",
        flexShrink: 0,
        hover: props.onClick ? { backgroundColor: props.hover } : undefined,
      }}
    >
      {props.icon ? (
        <UiIcon name={props.icon as any} size={13} color={props.color} />
      ) : (
        <Text value={props.glyph || ""} style={{ color: props.color, fontSize: 12.5 }} />
      )}
    </View>
  );
}

/// One dock tab in the rail's segmented strip (shadcn tabs, pill variant).
function DockTab(props: {
  label: string;
  count: number;
  active: boolean;
  icon: string;
  onClick: () => void;
}) {
  const t = theme();
  return (
    <View
      onClick={props.onClick}
      style={{
        height: 24,
        flexDirection: "row",
        alignItems: "center",
        gap: 5,
        padding: { left: 8, right: 8 },
        borderRadius: 5,
        flexShrink: 0,
        backgroundColor: props.active ? t.panel : "transparent",
        border: props.active ? 1 : 0,
        borderColor: t.border,
        shadow: props.active ? { x: 0, y: 1, blur: 2, spread: 0, color: "#10000000" } : undefined,
      }}
    >
      <UiIcon name={props.icon as any} size={12.5} color={props.active ? t.text : t.dim} />
      <Text
        value={props.label}
        style={{
          color: props.active ? t.text : t.dim,
          fontSize: 11.5,
          fontWeight: props.active ? "semibold" : "medium",
        }}
      />
      <Text value={String(props.count)} style={{ color: t.faint, fontSize: 10 }} />
    </View>
  );
}

/// The rail's panel header (DBeaver's dock title bar).
function PanelHeader(props: {
  icon: string;
  label: string;
  count: number;
  onRefresh?: () => void;
  onCollapse?: () => void;
  collapseIcon?: string;
}) {
  const t = theme();
  return (
    <View
      style={{
        height: 32,
        flexDirection: "row",
        alignItems: "center",
        gap: 6,
        paddingLeft: 10,
        paddingRight: 10,
        borderBottom: 1,
        borderColor: t.border,
        backgroundColor: t.sidebar,
        flexShrink: 0,
      }}
    >
      <UiIcon name={props.icon as any} size={13} color={t.dim} />
      <Text value={props.label} style={{ color: t.text, fontSize: 11.5, fontWeight: "semibold" }} />
      <View
        style={{
          height: 16,
          minWidth: 16,
          padding: { left: 4, right: 4 },
          borderRadius: 8,
          backgroundColor: t.panelAlt,
          alignItems: "center",
          justifyContent: "center",
          flexShrink: 0,
        }}
      >
        <Text value={String(props.count)} style={{ color: t.dim, fontSize: 9.5 }} />
      </View>
      <View style={{ flexGrow: 1 }} />
      {props.onRefresh ? (
        <IconAction icon="refresh" color={t.dim} hover={t.hover} onClick={props.onRefresh} />
      ) : null}
      {props.onCollapse ? (
        <IconAction
          icon={props.collapseIcon || "chevron-down"}
          color={t.dim}
          hover={t.hover}
          onClick={props.onCollapse}
        />
      ) : null}
    </View>
  );
}

/// A header row for the two-column file browser (名称 / 数据源).
function FileColumnHeader() {
  const t = theme();
  return (
    <View
      style={{
        height: 24,
        flexDirection: "row",
        alignItems: "center",
        paddingLeft: 10,
        paddingRight: 10,
        borderBottom: 1,
        borderColor: t.border,
        backgroundColor: t.panel,
        flexShrink: 0,
      }}
    >
      <Text value="名称" style={{ color: t.faint, fontSize: 10, letterSpacing: 0.4, flexGrow: 1 }} />
      <Text value="数据源" style={{ color: t.faint, fontSize: 10, letterSpacing: 0.4 }} />
    </View>
  );
}

// --- the connection navigator tree ----------------------------------------

function shortNote(s: string, max: number): string {
  return s.length > max ? s.slice(0, max - 1) + "…" : s;
}

function objectNote(kind: string, obj: MysqlObject): string {
  if (kind === "indexes") {
    // The database-level folder shows the owning table; the table-level
    // folder shows the index columns.
    const detail = obj.table
      ? (obj.unique ? "唯一 · " : "") + obj.table
      : (obj.unique ? "唯一 · " : "") + (obj.columns || "");
    return shortNote(detail, 40);
  }
  if (kind === "constraints") {
    return shortNote((obj.type || "") + (obj.columns ? " · " + obj.columns : ""), 40);
  }
  if (kind === "foreignkeys") return shortNote(obj.detail || "", 40);
  if (kind === "references") {
    return shortNote((obj.table || "") + "." + (obj.columns || "") + " " + (obj.detail || ""), 40);
  }
  if (kind === "partitions") return shortNote(obj.detail || "", 40);
  if (kind === "procedures") return shortNote(obj.detail || "", 34);
  if (kind === "triggers") {
    if (!obj.table) return shortNote(obj.detail || "", 40);
    return shortNote((obj.detail || "") + (obj.table ? " · " + obj.table : ""), 34);
  }
  if (kind === "events") return shortNote(obj.detail || "", 34);
  return "";
}

function objectIcon(kind: string): string {
  if (kind === "indexes") return "key";
  if (kind === "constraints") return "key";
  if (kind === "foreignkeys") return "key";
  if (kind === "references") return "list-tree";
  if (kind === "triggers") return "trigger";
  if (kind === "partitions") return "folder";
  if (kind === "procedures") return "procedure";
  if (kind === "events") return "event";
  return "table";
}

/// The detail folders under one expanded MySQL table (DBeaver order:
/// 列 / 约束 / 外键 / 引用 / 索引 / 触发器 / 分区). Views only have columns.
function tableFolderSpecs(view: boolean): { label: string; kind: string; icon: string }[] {
  if (view) return [{ label: "列", kind: "columns", icon: "column" }];
  return [
    { label: "列", kind: "columns", icon: "column" },
    { label: "约束", kind: "constraints", icon: "key" },
    { label: "外键", kind: "foreignkeys", icon: "key" },
    { label: "引用", kind: "references", icon: "list-tree" },
    { label: "索引", kind: "indexes", icon: "index" },
    { label: "触发器", kind: "triggers", icon: "trigger" },
    { label: "分区", kind: "partitions", icon: "folder" },
  ];
}

/// The right-hand count of a detail folder: the row count once loaded, an
/// ellipsis while a query is in flight, `!` on failure.
function stateNote(st: { state: string } | undefined, count: number): string {
  if (!st) return "";
  if (st.state === "ok") return String(count);
  if (st.state === "loading" || st.state === "idle") return "…";
  if (st.state === "error") return "!";
  return "";
}

/// The DBeaver-style MySQL/Doris branch: connection → database → 表 / 视图 /
/// 索引 / 存储过程 / 触发器 / 事件 → object → typed columns. The database row
/// is the first level under the connection (no extra 数据库 folder): expanding
/// or double-clicking the connection shows every database right away.
/// The tree is controlled like every other row: expansion keys are the
/// unique payloads, and the app loads the metadata when one is opened.
function mysqlDatabaseItems(
  props: SidebarProps,
  group: Group,
  alias: string,
  dbRows: string[],
  dbState: MysqlDbState | undefined,
  t: ReturnType<typeof theme>,
  startId: number,
): { items: TreeItem[]; nextId: number } {
  const items: TreeItem[] = [];
  let nextId = startId;

  // ATTACH is a separate phase from the metadata query: show it explicitly
  // so a slow server never looks like an empty database list.
  if (dbState && dbState.state === "connecting") {
    items.push({
      label: "加载中",
      depth: 1,
      hasChildren: false,
      expanded: false,
      icon: "loader",
      iconColor: t.brand,
      id: nextId++,
      note: "",
      payload: group.label,
    });
    return { items, nextId };
  }
  if (!dbState || dbState.state === "idle" || dbState.state === "loading") {
    items.push({
      label: "加载中",
      depth: 1,
      hasChildren: false,
      expanded: false,
      icon: "loader",
      iconColor: t.dim,
      id: nextId++,
      note: "",
      payload: group.label,
    });
    return { items, nextId };
  }
  if (dbState.state === "error") {
    items.push({
      label: "加载失败",
      depth: 1,
      hasChildren: false,
      expanded: false,
      icon: "",
      id: nextId++,
      note: shortNote(dbState.error, 30),
      payload: group.label,
    });
    return { items, nextId };
  }
  if (dbRows.length === 0) {
    items.push({
      label: "无数据库",
      depth: 1,
      hasChildren: false,
      expanded: false,
      icon: "",
      id: nextId++,
      note: "",
      payload: group.label,
    });
    return { items, nextId };
  }

  const folderSpecs: { label: string; kind: string; cacheKind: string }[] = [
    { label: "表", kind: "tables", cacheKind: "tables" },
    { label: "视图", kind: "views", cacheKind: "tables" },
    { label: "索引", kind: "indexes", cacheKind: "indexes" },
    { label: "存储过程", kind: "procedures", cacheKind: "procedures" },
    { label: "触发器", kind: "triggers", cacheKind: "triggers" },
    { label: "事件", kind: "events", cacheKind: "events" },
  ];

  for (let i = 0; i < dbRows.length; i++) {
    const db = dbRows[i];
    const dk = dbKey(alias, db);
    const dbOpen = !!props.expanded[dk];
    items.push({
      label: db,
      depth: 1,
      hasChildren: true,
      expanded: dbOpen,
      icon: "database",
      iconColor: group.color,
      id: nextId++,
      note: "",
      payload: dk,
    });
    if (!dbOpen) continue;

    for (let f = 0; f < folderSpecs.length; f++) {
      const spec = folderSpecs[f];
      const st = props.mysqlObjects[objKey(alias, db, spec.cacheKind)];
      let count = 0;
      if (spec.cacheKind === "tables") {
        const split = tableObjects(st);
        count = spec.kind === "views" ? split.views.length : split.tables.length;
      } else if (st && st.state === "ok") {
        count = st.rows.length;
      }
      const note = st
        ? st.state === "ok"
          ? String(count)
          : st.state === "loading"
            ? "…"
            : st.state === "error"
              ? "!"
              : ""
        : "";
      const foldKey = objKey(alias, db, spec.kind);
      const foldOpen = !!props.expanded[foldKey];
      items.push({
        label: spec.label,
        depth: 2,
        hasChildren: true,
        expanded: foldOpen,
        icon: "folder",
        iconColor: t.dim,
        id: nextId++,
        note,
        payload: foldKey,
      });
      if (!foldOpen) continue;

      if (!st || st.state === "idle" || st.state === "loading") {
        items.push({
          label: "加载中…",
          depth: 3,
          hasChildren: false,
          expanded: false,
          icon: "",
          id: nextId++,
          note: "",
          payload: foldKey,
        });
        continue;
      }
      if (st.state === "error") {
        items.push({
          label: "加载失败",
          depth: 3,
          hasChildren: false,
          expanded: false,
          icon: "",
          id: nextId++,
          note: shortNote(st.error, 30),
          payload: foldKey,
        });
        continue;
      }

      let rows: MysqlObject[] = st.rows;
      if (spec.cacheKind === "tables") {
        const split = tableObjects(st);
        rows = spec.kind === "views" ? split.views : split.tables;
      }
      if (rows.length === 0) {
        items.push({
          label: "无对象",
          depth: 3,
          hasChildren: false,
          expanded: false,
          icon: "",
          id: nextId++,
          note: "",
          payload: foldKey,
        });
        continue;
      }

      for (let r = 0; r < rows.length; r++) {
        const obj = rows[r];
        if (spec.kind === "tables" || spec.kind === "views") {
          const tk = tableKey(alias, db, obj.name);
          const tableOpen = !!props.expanded[tk];
          items.push({
            label: obj.name,
            depth: 3,
            hasChildren: true,
            expanded: tableOpen,
            icon: spec.kind === "views" ? "file" : "table",
            iconColor: t.dim,
            id: nextId++,
            note: spec.kind === "views" ? "VIEW" : "",
            payload: tk,
          });
          if (!tableOpen) continue;
          // DBeaver-style detail groups: 列 / 约束 / 外键 / 引用 / 索引 /
          // 触发器 / 分区. Each group loads its metadata the first time it
          // is opened (the count appears in the trailing note afterwards).
          const folders = tableFolderSpecs(spec.kind === "views");
          for (let f = 0; f < folders.length; f++) {
            const fs = folders[f];
            const fk = tableMetaKey(alias, db, obj.name, fs.kind);
            const fOpen = !!props.expanded[fk];
            let note = "";
            let count = 0;
            let cs: MysqlColumnState | undefined;
            let ms: MysqlObjectState | undefined;
            if (fs.kind === "columns") {
              cs = props.mysqlColumns[tk];
              count = cs && cs.state === "ok" ? cs.rows.length : 0;
              note = stateNote(cs, count);
            } else {
              ms = props.mysqlObjects[fk];
              count = ms && ms.state === "ok" ? ms.rows.length : 0;
              note = stateNote(ms, count);
            }
            items.push({
              label: fs.label,
              depth: 4,
              hasChildren: true,
              expanded: fOpen,
              icon: fs.icon,
              iconColor: t.dim,
              id: nextId++,
              note,
              payload: fk,
            });
            if (!fOpen) continue;

            const stState = cs ? cs.state : ms ? ms.state : "idle";
            if (stState === "idle" || stState === "loading") {
              items.push({
                label: "加载中…",
                depth: 5,
                hasChildren: false,
                expanded: false,
                icon: "",
                id: nextId++,
                note: "",
                payload: fk,
              });
              continue;
            }
            if (stState === "error") {
              const err = (cs ? cs.error : ms ? ms.error : "") || "";
              items.push({
                label: "加载失败",
                depth: 5,
                hasChildren: false,
                expanded: false,
                icon: "",
                id: nextId++,
                note: shortNote(err, 30),
                payload: fk,
              });
              continue;
            }
            if (count === 0) {
              items.push({
                label: "无对象",
                depth: 5,
                hasChildren: false,
                expanded: false,
                icon: "",
                id: nextId++,
                note: "",
                payload: fk,
              });
              continue;
            }
            if (fs.kind === "columns" && cs) {
              for (let c = 0; c < cs.rows.length; c++) {
                const col = cs.rows[c];
                const key = col.key === "PRI" ? " · PK" : col.key === "UNI" ? " · UQ" : "";
                items.push({
                  label: col.name,
                  depth: 5,
                  hasChildren: false,
                  expanded: false,
                  icon: "column",
                  iconColor: t.faint,
                  id: nextId++,
                  note: shortNote(col.type + key, 34),
                  payload: "mysql:col|" + alias + "|" + db + "|" + obj.name + "|" + col.name,
                });
              }
            } else if (ms) {
              for (let m = 0; m < ms.rows.length; m++) {
                const detail = ms.rows[m];
                items.push({
                  label: detail.name,
                  depth: 5,
                  hasChildren: false,
                  expanded: false,
                  icon: objectIcon(fs.kind),
                  iconColor: t.faint,
                  id: nextId++,
                  note: objectNote(fs.kind, detail),
                  payload: tableItemKey(alias, db, obj.name, fs.kind, detail.name),
                });
              }
            }
          }
        } else {
          items.push({
            label: obj.name,
            depth: 3,
            hasChildren: false,
            expanded: false,
            icon: objectIcon(spec.kind),
            iconColor: t.dim,
            id: nextId++,
            note: objectNote(spec.kind, obj),
            payload: objectKey(alias, db, spec.kind, obj.name),
          });
        }
      }
    }
  }
  return { items, nextId };
}

export function mysqlGroupItems(
  props: SidebarProps,
  group: Group,
  filtering: boolean,
  needle: string,
  startId: number,
): { items: TreeItem[]; nextId: number } {
  const t = theme();
  const src = group.source;
  const items: TreeItem[] = [];
  let nextId = startId;
  if (!src) return { items, nextId };
  const alias = sourceAlias(src);
  const dbState = props.mysqlDatabases[alias];
  const dbRows = dbState && dbState.state === "ok" ? dbState.rows : [];
  // The connection row carries the type icon + green attached dot; the
  // host:port endpoint was removed from the tree (it lives in the hover
  // card instead).
  const groupNote = "";

  if (filtering) {
    // The match set is flat, like the generic table filter: databases and
    // the already-loaded tables/views whose names match.
    const matches: TreeItem[] = [];
    for (let i = 0; i < dbRows.length; i++) {
      const db = dbRows[i];
      const dbMatch = db.toLowerCase().indexOf(needle) >= 0;
      if (dbMatch) {
        matches.push({
          label: db,
          depth: 1,
          hasChildren: false,
          expanded: false,
          icon: "database",
          iconColor: group.color,
          id: nextId++,
          note: "",
          payload: dbKey(alias, db),
        });
      }
      const st = props.mysqlObjects[objKey(alias, db, "tables")];
      if (st && st.state === "ok") {
        for (let j = 0; j < st.rows.length; j++) {
          const obj = st.rows[j];
          if (obj.name.toLowerCase().indexOf(needle) < 0) continue;
          matches.push({
            label: db + "." + obj.name,
            depth: 1,
            hasChildren: false,
            expanded: false,
            icon: obj.type === "VIEW" ? "file" : "table",
            iconColor: t.dim,
            id: nextId++,
            note: obj.type === "VIEW" ? "VIEW" : "",
            payload: tableKey(alias, db, obj.name),
          });
        }
      }
    }
    if (matches.length === 0) return { items, nextId };
    items.push({
      label: group.label,
      depth: 0,
      hasChildren: true,
      expanded: true,
      icon: group.icon,
      iconColor: group.color,
      id: nextId++,
      note: groupNote,
      dotColor: props.connectedGroups[group.label] ? t.ok : undefined,
      hoverCard: true,
      payload: group.label,
    });
    for (let i = 0; i < matches.length; i++) items.push(matches[i]);
    return { items, nextId };
  }

  const open = !!props.expanded[group.label];
  items.push({
    label: group.label,
    depth: 0,
    hasChildren: true,
    expanded: open,
    icon: group.icon,
    iconColor: group.color,
    id: nextId++,
    note: groupNote,
    dotColor: props.connectedGroups[group.label] ? t.ok : undefined,
    hoverCard: true,
    payload: group.label,
  });
  if (!open) return { items, nextId };

  // DBeaver-style connection branch: 数据库 / 用户 / 管理员 / 系统信息.
  const folderRow = (label: string, icon: string, note: string, key: string) => {
    items.push({
      label,
      depth: 1,
      hasChildren: true,
      expanded: !!props.expanded[key],
      icon,
      iconColor: t.dim,
      id: nextId++,
      note,
      payload: key,
    });
  };

  const dbFolderKey = mysqlFolderKey(alias, "数据库");
  folderRow(
    "数据库",
    "database",
    dbState && dbState.state === "ok"
      ? String(dbRows.length)
      : dbState && (dbState.state === "loading" || dbState.state === "connecting")
        ? "…"
        : "",
    dbFolderKey,
  );
  if (props.expanded[dbFolderKey]) {
    // The database subtree keeps its historical depths (db 1 → item 5);
    // shift it one level down under the folder row.
    const sub = mysqlDatabaseItems(props, group, alias, dbRows, dbState, t, nextId);
    nextId = sub.nextId;
    for (let i = 0; i < sub.items.length; i++) {
      items.push({ ...sub.items[i], depth: sub.items[i].depth + 1 });
    }
  }

  const usersFolderKey = mysqlFolderKey(alias, "用户");
  const userState = props.mysqlUsers ? props.mysqlUsers[alias] : undefined;
  folderRow(
    "用户",
    "user",
    userState && userState.state === "ok" ? String(userState.rows.length) : "",
    usersFolderKey,
  );
  if (props.expanded[usersFolderKey]) {
    if (!userState || userState.state === "idle" || userState.state === "loading") {
      items.push({ label: "加载中…", depth: 2, hasChildren: false, expanded: false, icon: "", id: nextId++, note: "", payload: usersFolderKey });
    } else if (userState.state === "error") {
      items.push({ label: "加载失败", depth: 2, hasChildren: false, expanded: false, icon: "", id: nextId++, note: shortNote(userState.error, 30), payload: usersFolderKey });
    } else if (userState.rows.length === 0) {
      items.push({ label: "无用户", depth: 2, hasChildren: false, expanded: false, icon: "", id: nextId++, note: "", payload: usersFolderKey });
    } else {
      for (let i = 0; i < userState.rows.length; i++) {
        const u = userState.rows[i];
        items.push({
          label: u.user + "@" + u.host,
          depth: 2,
          hasChildren: false,
          expanded: false,
          icon: "user",
          iconColor: t.dim,
          id: nextId++,
          note: "",
          payload: mysqlUserKey(alias, u.user, u.host),
        });
      }
    }
  }

  const adminFolderKey = mysqlFolderKey(alias, "管理员");
  folderRow("管理员", "settings", "", adminFolderKey);
  if (props.expanded[adminFolderKey]) {
    items.push({
      label: "会话管理",
      depth: 2,
      hasChildren: false,
      expanded: false,
      icon: "list-tree",
      iconColor: t.dim,
      id: nextId++,
      note: "",
      payload: mysqlInfoKey(alias, "processlist"),
    });
  }

  const sysFolderKey = mysqlFolderKey(alias, "系统信息");
  folderRow("系统信息", "info", "", sysFolderKey);
  if (props.expanded[sysFolderKey]) {
    for (let i = 0; i < MYSQL_SYS_INFO.length; i++) {
      const info = MYSQL_SYS_INFO[i];
      items.push({
        label: info.label,
        depth: 2,
        hasChildren: false,
        expanded: false,
        icon: "info",
        iconColor: t.dim,
        id: nextId++,
        note: "",
        payload: mysqlInfoKey(alias, info.key),
      });
    }
  }

  return { items, nextId };
}

function connectionItems(
  props: SidebarProps,
  groups: Group[],
  filtering: boolean,
  needle: string,
  startId: number,
): { items: TreeItem[]; nextId: number; count: number } {
  const t = theme();
  const items: TreeItem[] = [];
  let nextId = startId;
  for (let g = 0; g < groups.length; g++) {
    const group = groups[g];
    // MySQL / Doris use the DBeaver object hierarchy (databases → object
    // folders → tables/columns); every other source keeps the generic
    // connection → 表 → table → 列 branch.
    if (group.source && (group.source.kind === "mysql" || group.source.kind === "doris")) {
      const mine = mysqlGroupItems(props, group, filtering, needle, nextId);
      if (filtering && mine.items.length === 0) continue;
      for (let i = 0; i < mine.items.length; i++) items.push(mine.items[i]);
      nextId = mine.nextId;
      continue;
    }
    const rows = filtering
      ? group.rows.filter((r) => rowLabel(r).toLowerCase().indexOf(needle) >= 0)
      : group.rows;
    if (filtering && rows.length === 0) continue;
    const open = filtering || !!props.expanded[group.label];
    items.push({
      label: group.label,
      depth: 0,
      hasChildren: true,
      expanded: open,
      icon: group.icon,
      iconColor: group.color,
      id: nextId++,
      note: String(group.rows.length),
      dotColor: props.connectedGroups[group.label] ? t.ok : undefined,
      // Only saved sources have an info card; the local group has none.
      hoverCard: !!group.source,
      payload: group.label,
    });
    if (!open) continue;
    if (filtering) {
      // The match set is flat: groups → tables, no folders or columns.
      for (let i = 0; i < rows.length; i++) {
        const row = rows[i];
        const label = rowLabel(row);
        items.push({
          label,
          depth: 1,
          hasChildren: false,
          expanded: false,
          icon: (row.kind || "").toUpperCase() === "VIEW" ? "file" : "table",
          iconColor: t.dim,
          id: nextId++,
          note: (row.kind || "").toUpperCase() === "VIEW" ? "VIEW" : "",
          payload: label,
        });
      }
      continue;
    }
    // The DBeaver "表" folder under the connection.
    const folderKey = tablesKey(group.label);
    const folderOpen = !!props.expanded[folderKey];
    items.push({
      label: "表",
      depth: 1,
      hasChildren: true,
      expanded: folderOpen,
      icon: "folder",
      iconColor: t.dim,
      id: nextId++,
      note: String(group.rows.length),
      payload: folderKey,
    });
    if (!folderOpen) continue;
    for (let i = 0; i < rows.length; i++) {
      const row = rows[i];
      const label = rowLabel(row);
      const isView = (row.kind || "").toUpperCase() === "VIEW";
      const tableOpen = !!props.expanded[label];
      items.push({
        label,
        depth: 2,
        hasChildren: true,
        expanded: tableOpen,
        icon: isView ? "file" : "table",
        iconColor: t.dim,
        id: nextId++,
        note: isView ? "VIEW" : "",
        payload: label,
      });
      if (!tableOpen) continue;
      const cols = props.columns[columnsKey(row)] || [];
      // The table's object groups start with 列 (the useful one here);
      // 索引 / 约束 appear only when the engine reports any.
      const colsKey = columnsFolderKey(label);
      const colsOpen = props.expanded[colsKey] !== false;
      items.push({
        label: "列",
        depth: 3,
        hasChildren: true,
        expanded: colsOpen,
        icon: "column",
        iconColor: t.dim,
        id: nextId++,
        note: String(cols.length),
        payload: colsKey,
      });
      if (!colsOpen) continue;
      for (let c = 0; c < cols.length; c++) {
        items.push({
          label: cols[c].name,
          depth: 4,
          hasChildren: false,
          expanded: false,
          icon: "column",
          iconColor: t.faint,
          id: nextId++,
          note: cols[c].type,
          payload: "col:" + label + ":" + cols[c].name,
        });
      }
    }
  }
  return { items, nextId, count: groups.length };
}

function projectItems(
  props: SidebarProps,
  groups: Group[],
  needle: string,
): { items: TreeItem[]; nextId: number } {
  const t = theme();
  const items: TreeItem[] = [];
  let nextId = 1;
  const filtering = needle.length > 0;
  const folder = (label: string, count: number, icon: string, openKey: string, open: boolean) => {
    const isOpen = filtering || open;
    items.push({
      label,
      depth: 0,
      hasChildren: true,
      expanded: isOpen,
      icon,
      iconColor: t.dim,
      id: nextId++,
      note: String(count),
      payload: openKey,
    });
    return isOpen;
  };

  // 脚本: one row per open query tab.
  const scripts = props.tabs.filter((tab) => !filtering || tab.title.toLowerCase().indexOf(needle) >= 0);
  if (!filtering || scripts.length > 0) {
    const scriptsOpen = folder("脚本", props.tabs.length, "file-code", "proj:scripts", !!props.expanded["proj:scripts"]);
    if (scriptsOpen) {
      for (let i = 0; i < scripts.length; i++) {
        items.push({
          label: scripts[i].title,
          depth: 1,
          hasChildren: false,
          expanded: false,
          icon: "file-code",
          iconColor: scripts[i].id === props.activeTabId ? t.brand : t.dim,
          id: nextId++,
          note: "SQL",
          payload: "proj:tab:" + scripts[i].id,
        });
      }
    }
  }

  // 书签: local tables as one-click shortcuts.
  const local = props.catalog.filter((r) => r.database === "memory" && r.schema === "main");
  const bookmarks = local.filter((r) => !filtering || rowLabel(r).toLowerCase().indexOf(needle) >= 0);
  if (!filtering || bookmarks.length > 0) {
    const bookmarksOpen = folder("书签", local.length, "bookmark", "proj:bookmarks", !!props.expanded["proj:bookmarks"]);
    if (bookmarksOpen) {
      for (let i = 0; i < bookmarks.length; i++) {
        items.push({
          label: rowLabel(bookmarks[i]),
          depth: 1,
          hasChildren: false,
          expanded: false,
          icon: "table",
          iconColor: t.dim,
          id: nextId++,
          note: "",
          payload: rowLabel(bookmarks[i]),
        });
      }
    }
  }

  // 数据源: the saved connections and file sources.
  const sourceGroups = groups.filter(
    (g) => g.label !== "文件" && (!filtering || g.label.toLowerCase().indexOf(needle) >= 0),
  );
  if (!filtering || sourceGroups.length > 0) {
    const sourcesOpen = folder("数据源", sourceGroups.length, "list-tree", "proj:sources", !!props.expanded["proj:sources"]);
    if (sourcesOpen) {
      for (let i = 0; i < sourceGroups.length; i++) {
        items.push({
          label: sourceGroups[i].label,
          depth: 1,
          hasChildren: false,
          expanded: false,
          icon: sourceGroups[i].icon,
          iconColor: sourceGroups[i].color,
          id: nextId++,
          note: String(sourceGroups[i].rows.length),
          hoverCard: !!sourceGroups[i].source,
          payload: "proj:group:" + sourceGroups[i].label,
        });
      }
    }
  }
  return { items, nextId };
}

const TREE_MENU_ID = "mytable-tree-menu";

export function Sidebar(props: SidebarProps) {
  const t = theme();

  if (props.collapsed) {
    return (
      <View
        style={{
          width: 46,
          flexShrink: 0,
          backgroundColor: t.sidebar,
          border: { right: 1 },
          borderColor: t.border,
          flexDirection: "column",
          alignItems: "center",
          paddingTop: 8,
          gap: 4,
        }}
      >
        <IconAction
          icon="database"
          color={t.dim}
          hover={t.hover}
          size={30}
          onClick={() => {
            props.onTab("connections");
            props.onExpand();
          }}
        />
        <IconAction
          icon="bookmark"
          color={t.dim}
          hover={t.hover}
          size={30}
          onClick={() => {
            props.onTab("projects");
            props.onExpand();
          }}
        />
        <IconAction
          icon="folder"
          color={t.dim}
          hover={t.hover}
          size={30}
          onClick={props.onExpand}
        />
        <View style={{ flexGrow: 1 }} />
        <IconAction
          icon="chevrons-right"
          color={t.dim}
          hover={t.hover}
          size={30}
          onClick={props.onExpand}
        />
        <View style={{ height: 6 }} />
      </View>
    );
  }

  const filtering = props.filter.trim().length > 0;
  const needle = props.filter.trim().toLowerCase();
  const allGroups = groupsFor(props.catalog, props.sources);
  const groups =
    props.sourceFilter && props.sourceFilter !== "全部连接"
      ? allGroups.filter((g) => g.label === props.sourceFilter)
      : allGroups;
  const connGroups = groups.filter((g) => g.label !== "文件");

  const conn = connectionItems(props, connGroups, filtering, needle, 1);
  const project = projectItems(props, allGroups, needle);
  const tree = props.tab === "connections" ? conn : project;
  const selectedIndex = tree.items.findIndex((item) => item.payload === props.selected);

  // The bottom file browser: every file view (local files and file-kind
  // sources), reference-style two columns.
  const allFiles = props.catalog.filter(
    (r) =>
      (r.database === "memory" && r.schema === "files") ||
      props.sources.some((s) => s.kind === "file" && r.schema === (s.alias || s.name)),
  );
  const fileRows = filtering
    ? allFiles.filter((r) => rowLabel(r).toLowerCase().indexOf(needle) >= 0)
    : allFiles;

  // ---- connection info hover card -------------------------------------
  // The native tree reports row hover with the row payload + pointer, so the
  // card opens anywhere over the connection row (not just its leading icon);
  // it lives in the shared overlay host so the scroll clipping never cuts it
  // off. It is a shadcn-style tooltip surface: it opens once per trigger,
  // stays where it opened (following the pointer would re-render the whole
  // app on every mouse move) and never installs the outside-click catcher -
  // that layer would sit under the pointer and steal the hover from the row.
  const tipId = "tree-source-tip";
  const hoverTip = stateFor<{ x: number; y: number; label: string } | null>(
    tipId + "-state",
    null,
  );
  // The projects tab's source rows carry a namespaced payload
  // ("proj:group:<label>"); the card resolves a group by its plain label,
  // so both tabs share one lookup.
  const cardLabel = (raw: string) =>
    raw.indexOf("proj:group:") === 0 ? raw.slice("proj:group:".length) : raw;
  const hideSourceTip = (payload?: string) => {
    const shown = hoverTip();
    const label = payload ? cardLabel(payload) : "";
    // A leave from the row we just left must not close the card another
    // source row has already opened.
    if (label && shown && shown.label !== label) return;
    if (!shown && !overlayOpen(tipId)) return;
    hoverTip.set(null);
    closePanel(tipId);
  };
  const sourceTipEnter = (encoded: string) => {
    const first = encoded.indexOf("\n");
    const second = first >= 0 ? encoded.indexOf("\n", first + 1) : -1;
    if (first < 0 || second < 0) return;
    const label = cardLabel(encoded.slice(0, first));
    const x = parseFloat(encoded.slice(first + 1, second));
    const y = parseFloat(encoded.slice(second + 1));
    if (isNaN(x) || isNaN(y)) return;
    // Already showing this source: keep the card anchored where it opened
    // instead of tracking the pointer (one full app commit per move). Check
    // this before the group lookup: the common case is a move inside the
    // row whose card is already up.
    const shown = hoverTip();
    if (shown && shown.label === label && overlayOpen(tipId)) return;
    const group = allGroups.find((g) => g.label === label && !!g.source);
    if (!group) {
      hideSourceTip(label);
      return;
    }
    hoverTip.set({ x: x + 12, y: y + 10, label: label });
    openPanel(tipId, false);
  };
  registerPanel(tipId, () => {
    const tip = hoverTip();
    if (!overlayOpen(tipId) || !tip) return null;
    const group = allGroups.find((g) => g.label === tip.label && !!g.source);
    const src = group ? group.source : null;
    if (!src) return null;
    const rec = src as Record<string, any>;
    const kind =
      src.kind === "mysql"
        ? "MySQL"
        : src.kind === "doris"
          ? "Doris"
          : src.kind === "postgres"
            ? "PostgreSQL"
            : src.kind === "es"
              ? "Elasticsearch"
              : src.kind === "s3"
                ? "S3"
                : src.kind === "file"
                  ? "文件"
                  : src.kind;
    const scheme = src.kind === "postgres" ? "postgresql" : src.kind;
    const endpoint =
      src.kind === "es"
        ? rec.url || ""
        : src.kind === "s3"
          ? rec.endpoint || ""
          : src.kind === "file"
            ? rec.path || ""
            : (rec.host || "") + (rec.port ? ":" + rec.port : "");
    const url = endpoint
      ? src.kind === "file"
        ? endpoint
        : scheme + "://" + (rec.user ? rec.user + "@" : "") + endpoint
      : "";
    const dbState = props.mysqlDatabases[sourceAlias(src)];
    const dbCount =
      dbState && dbState.state === "ok" ? String(dbState.rows.length) : "—";
    const rows: [string, string][] = [
      ["名称", src.name],
      ["URL", url || "—"],
      ["主机", rec.host || "—"],
      ["Port", rec.port ? String(rec.port) : "—"],
      ["用户名", rec.user || "—"],
      ["类型", kind],
      ["可见数据库", dbCount],
    ];
    return (
      <View
        style={{
          position: "absolute",
          left: tip.x,
          top: tip.y,
          width: 248,
          padding: 12,
          borderRadius: 8,
          border: 1,
          borderColor: t.border,
          // shadcn's popover surface: opaque, so the tree never shows
          // through the card (an undefined token paints nothing at all).
          backgroundColor: t.popover,
          color: t.popoverForeground,
          shadow: t.shadowMd,
          flexDirection: "column",
          gap: 6,
          // A read-only tip: clicks fall through to the row underneath.
          pointerEvents: false,
          flexShrink: 0,
        }}
      >
        {rows.map(([label, value], i) => (
          <View
            key={"src-tip-" + i}
            style={{ flexDirection: "row", alignItems: "flex-start", gap: 8 }}
          >
            <Text
              value={label}
              style={{ width: 64, color: t.mutedForeground, fontSize: 10, maxLines: 1, flexShrink: 0 }}
            />
            <Text
              value={value}
              style={{ flexGrow: 1, color: t.foreground, fontSize: 10.5, maxLines: 2 }}
            />
          </View>
        ))}
      </View>
    );
  });

  const filesPanel = (
    <View
      style={{
        flexGrow: props.filesCollapsed ? 0 : 1,
        flexDirection: "column",
        overflow: "hidden",
        backgroundColor: t.sidebar,
        // Inset the whole dock (header included) from the sidebar edges.
        margin: { left: 8, right: 8 },
      }}
    >
      <PanelHeader
        icon="folder"
        label="文件"
        count={allFiles.length}
        onRefresh={props.onRefresh}
        onCollapse={props.onToggleFiles}
        collapseIcon={props.filesCollapsed ? "chevron-up" : "chevron-down"}
      />
      {props.filesCollapsed ? null : (
        <View
          style={{
            flexGrow: 1,
            flexDirection: "column",
            overflow: "hidden",
          }}
        >
          <FileColumnHeader />
          <UiScrollArea direction="vertical" style={{ flexGrow: 1 }}>
            {fileRows.length > 0 ? (
              fileRows.map((row) => {
                const label = rowLabel(row);
                const selected = label === props.selected;
                return (
                  <View
                    key={"file-" + label}
                    style={{
                      height: 24,
                      flexDirection: "row",
                      alignItems: "center",
                      gap: 6,
                      paddingLeft: 10,
                      paddingRight: 10,
                      flexShrink: 0,
                      backgroundColor: selected ? t.brandSoft : 0,
                      hover: { backgroundColor: selected ? t.brandSoft : t.sidebarAccent },
                    }}
                    onClick={() => props.onSelect(label)}
                  >
                    <UiIcon name="file" size={12} color={selected ? t.brand : t.dim} />
                    <Text
                      value={row.table}
                      style={{
                        color: selected ? t.brand : t.text,
                        fontSize: 11.5,
                        flexGrow: 1,
                        maxLines: 1,
                      }}
                    />
                    <Text value="本地" style={{ color: t.faint, fontSize: 10 }} />
                  </View>
                );
              })
            ) : (
              <View style={{ paddingLeft: 12, paddingTop: 10 }}>
                <Text
                  value={filtering ? "无匹配文件" : "暂无文件视图"}
                  style={{ color: t.faint, fontSize: 11 }}
                />
              </View>
            )}
          </UiScrollArea>
        </View>
      )}
    </View>
  );

  const navigator = (
    <View
      style={{
        flexGrow: 1,
        flexDirection: "column",
        overflow: "hidden",
        backgroundColor: t.sidebar,
        // Match the file dock: the whole 连接 / 项目 pane keeps an 8px
        // gutter from the sidebar edges.
        margin: { left: 8, right: 8 },
      }}
    >
      <View
        style={{
          height: 38,
          flexDirection: "row",
          alignItems: "center",
          gap: 3,
          paddingLeft: 0,
          paddingRight: 0,
          borderBottom: 1,
          borderColor: t.border,
          flexShrink: 0,
        }}
      >
        <View
          style={{
            flexDirection: "row",
            alignItems: "center",
            gap: 2,
            padding: 2,
            borderRadius: 7,
            backgroundColor: t.panelAlt,
          }}
        >
          <DockTab
            label="连接"
            count={connGroups.length}
            active={props.tab === "connections"}
            icon="database"
            onClick={() => props.onTab("connections")}
          />
          <DockTab
            label="项目"
            count={props.tabs.length}
            active={props.tab === "projects"}
            icon="bookmark"
            onClick={() => props.onTab("projects")}
          />
        </View>
        <View style={{ flexGrow: 1 }} />
        <IconAction icon="refresh" color={t.dim} hover={t.hover} onClick={props.onRefresh} />
        <IconAction icon="panel-left" color={t.dim} hover={t.hover} onClick={props.onCollapse} />
      </View>

      <View style={{ padding: { left: 0, right: 0, top: 8, bottom: 6 }, flexShrink: 0 }}>
        <View style={{ position: "relative" }}>
          <UiInput
            id="mytable-filter"
            value={props.filter}
            onInput={props.onFilter}
            placeholder="搜索表、列…"
            style={{
              height: 30,
              backgroundColor: t.panel,
              color: t.text,
              fontSize: 11.5,
              padding: { left: 27, top: 3, bottom: 3, right: 24 },
              borderRadius: 6,
              border: 1,
              borderColor: t.border,
              // A plain border focus for the rail search: no glowing ring.
              focus: {
                borderColor: t.brand,
                shadow: { x: 0, y: 0, blur: 0, spread: 0, color: "#00000000" },
              },
            }}
          />
          <UiIcon
            name="search"
            size={13}
            color={t.faint}
            style={{ position: "absolute", left: 8, top: 8, pointerEvents: false }}
          />
          {filtering ? (
            <View
              onClick={() => props.onFilter("")}
              style={{
                position: "absolute",
                right: 5,
                top: 5,
                width: 20,
                height: 20,
                borderRadius: 4,
                alignItems: "center",
                justifyContent: "center",
                hover: { backgroundColor: t.sidebarAccent },
              }}
            >
              <UiIcon name="x" size={11} color={t.dim} />
            </View>
          ) : null}
        </View>
      </View>

      <UiScrollArea direction="vertical" style={{ flexGrow: 1 }}>
        {tree.items.length > 0 ? (
          <ContextMenu id={TREE_MENU_ID} items={props.treeMenuItems} width={236}>
            <Tree
              items={tree.items}
              selectedId={selectedIndex >= 0 ? tree.items[selectedIndex].id : -1}
              onSelect={props.onSelect}
              onToggle={props.onToggle}
              onNodeContextMenu={props.onNodeMenu}
              onNodeDoubleClick={props.onNodeDoubleClick}
              onRowMove={sourceTipEnter}
              onRowLeave={hideSourceTip}
              rowHeight={24}
              fontSize={11.5}
              textColor={t.text}
              mutedColor={t.dim}
              selectedBackground={t.brandSoft}
              selectedTextColor={t.brand}
              iconColor={t.dim}
              hoverBackground={t.sidebarAccent}
              borderColor={t.border}
            />
          </ContextMenu>
        ) : (
          <View style={{ paddingLeft: 10, paddingTop: 12, flexDirection: "column", gap: 4 }}>
            <Text
              value={filtering ? "没有匹配的对象" : props.tab === "connections" ? "暂无数据表" : "还没有项目对象"}
              style={{ color: t.dim, fontSize: 11.5 }}
            />
            <Text
              value={filtering ? "换一个关键字试试" : "打开一张表或新建查询后会出现在这里"}
              style={{ color: t.faint, fontSize: 10.5 }}
            />
          </View>
        )}
      </UiScrollArea>

      <View
        style={{
          height: 28,
          flexDirection: "row",
          alignItems: "center",
          paddingLeft: 10,
          paddingRight: 10,
          borderTop: 1,
          borderColor: t.border,
          flexShrink: 0,
        }}
      >
        <Text
          value={props.catalog.length + " 个对象 · " + props.sources.length + " 个连接"}
          style={{ color: t.faint, fontSize: 10.5, flexGrow: 1 }}
        />
        {filtering ? (
          <View
            style={{
              height: 16,
              padding: { left: 5, right: 5 },
              borderRadius: 8,
              border: 1,
              borderColor: t.border,
              alignItems: "center",
              justifyContent: "center",
            }}
          >
            <Text value="过滤中" style={{ color: t.warn, fontSize: 9.5 }} />
          </View>
        ) : null}
      </View>
    </View>
  );

  return (
    <View
      style={{
        flexGrow: 1,
        flexBasis: 0,
        flexShrink: 1,
        backgroundColor: t.sidebar,
        flexDirection: "column",
        overflow: "hidden",
      }}
    >
      {props.filesCollapsed ? (
        <View style={{ flexGrow: 1, flexDirection: "column", overflow: "hidden" }}>
          {navigator}
          {filesPanel}
        </View>
      ) : (
        <Split
          key="sidebar-split"
          direction="column"
          ratio={0.3}
          min={0.16}
          divider={6}
          dividerBackground={t.sidebar}
          handleColor={t.border}
          borderColor={t.border}
          style={{ flexGrow: 1, overflow: "hidden" }}
        >
          {navigator}
          {filesPanel}
        </Split>
      )}
    </View>
  );
}
