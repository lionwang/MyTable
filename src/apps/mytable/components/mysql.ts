/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// MySQL / Doris object navigation: the metadata shapes, the tree key
/// conventions and the SQL that reaches the live server through DuckDB's
/// `mysql_query('<attached-alias>', '<remote SQL>')` table function. The
/// attached alias is the same one `connect` creates, so no extra connection
/// handling is needed; `information_schema` / `SHOW` queries give us the
/// databases and their objects without attaching every database.

/// The subset of a saved source the MySQL helpers need.
export interface MysqlSource {
  name: string;
  alias?: string;
  kind: string;
  database?: string;
}

/// The DuckDB ATTACH alias for a source. The record's stored `alias` is the
/// stable identity: renaming the display name must not detach the catalog,
/// so a present alias always wins. Legacy records without one fall back to
/// deriving it from the name the way creation did.
export function sourceAlias(s: MysqlSource): string {
  if (s.alias && s.alias.length > 0) return s.alias;
  let out = "";
  for (let i = 0; i < s.name.length; i++) {
    const ch = s.name.charCodeAt(i);
    if ((ch >= 48 && ch <= 57) || (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122) || ch === 95) {
      out += String.fromCharCode(ch);
    } else if (ch !== 32) {
      out += "_";
    }
  }
  if (out.length === 0) return "source";
  const c0 = out.charCodeAt(0);
  if (c0 >= 48 && c0 <= 57) out = "t" + out;
  return out;
}

export function isMysqlKind(kind: string): boolean {
  return kind === "mysql" || kind === "doris";
}

// --- metadata state --------------------------------------------------------

export type MysqlLoadState = "idle" | "loading" | "ok" | "error";

export interface MysqlDbState {
  /// `connecting` is the ATTACH phase before the database list query runs;
  /// the tree shows "正在连接…" instead of an empty database list.
  state: MysqlLoadState | "connecting";
  rows: string[];
  error: string;
}

export interface MysqlObject {
  name: string;
  /// TABLE / VIEW for the table folders; free-form for the other kinds.
  type?: string;
  /// The table an index / trigger belongs to.
  table?: string;
  /// Index columns, join of the ordinal positions.
  columns?: string;
  unique?: boolean;
  /// A one-line secondary detail (trigger timing, event interval, ...).
  detail?: string;
}

export interface MysqlObjectState {
  state: MysqlLoadState;
  rows: MysqlObject[];
  error: string;
}

export interface MysqlColumn {
  name: string;
  type: string;
  nullable?: string;
  key?: string;
  extra?: string;
}

export interface MysqlColumnState {
  state: MysqlLoadState;
  rows: MysqlColumn[];
  error: string;
}

export type MysqlObjectKind = "tables" | "indexes" | "procedures" | "triggers" | "events";

/// The per-table detail groups DBeaver shows under an expanded table
/// (列 / 约束 / 外键 / 引用 / 索引 / 触发器 / 分区). Columns reuse the
/// dedicated `mysqlColumns` cache; the other kinds share `mysqlObjects`
/// under `tableMetaKey`.
export type MysqlTableMetaKind =
  | "constraints"
  | "foreignkeys"
  | "references"
  | "indexes"
  | "triggers"
  | "partitions";

export const MYSQL_TABLE_META_KINDS: MysqlTableMetaKind[] = [
  "constraints",
  "foreignkeys",
  "references",
  "indexes",
  "triggers",
  "partitions",
];

// --- tree keys -------------------------------------------------------------
//
// The `|` separator matches the app's existing columns cache convention;
// identifiers containing a literal pipe are rare and handled as opaque text
// on display (the navigation keys are not SQL).

export function dbsKey(alias: string): string {
  return "mysql:dbs|" + alias;
}

export function dbKey(alias: string, db: string): string {
  return "mysql:db|" + alias + "|" + db;
}

/// A DBeaver-style branch folder under a connection: 数据库 / 用户 /
/// 管理员 / 系统信息.
export function mysqlFolderKey(alias: string, label: string): string {
  return "mysql:folder|" + alias + "|" + label;
}

/// A leaf that opens an information query in a new script tab (会话管理 and
/// the 系统信息 categories).
export function mysqlInfoKey(alias: string, key: string): string {
  return "mysql:info|" + alias + "|" + key;
}

/// One account row under 用户: `user@host`.
export function mysqlUserKey(alias: string, user: string, host: string): string {
  return "mysql:user|" + alias + "|" + user + "@" + host;
}

/// 系统信息 categories (DBeaver's MySQL admin tree). Each one opens a new
/// script tab with the remote statement wrapped in `mysql_query`.
export interface MysqlSysInfo {
  key: string;
  label: string;
  sql: string;
}

export const MYSQL_SYS_INFO: MysqlSysInfo[] = [
  { key: "session_status", label: "会话状态", sql: "SHOW SESSION STATUS" },
  { key: "global_status", label: "全局状态", sql: "SHOW GLOBAL STATUS" },
  { key: "session_variables", label: "会话变量", sql: "SHOW SESSION VARIABLES" },
  { key: "global_variables", label: "全局变量", sql: "SHOW GLOBAL VARIABLES" },
  { key: "engines", label: "引擎", sql: "SHOW ENGINES" },
  { key: "charset", label: "字符集", sql: "SHOW CHARACTER SET" },
  { key: "grants", label: "用户权限", sql: "SHOW GRANTS" },
  { key: "plugins", label: "插件", sql: "SELECT * FROM information_schema.PLUGINS" },
];

/// 管理员 → 会话管理: the server's process list.
export const MYSQL_PROCESSLIST_SQL = "SHOW PROCESSLIST";

/// The 用户 folder's cached account list.
export interface MysqlUserState {
  state: "idle" | "loading" | "ok" | "error";
  rows: { user: string; host: string }[];
  error: string;
}

/// 用户 → one account's privileges. MySQL wants `'user'@'host'` as two
/// quoted parts (one `'user@host'` string would bind the host to the
/// default `%`).
export function mysqlUserGrantsSql(user: string, host: string): string {
  const q = (v: string) => "'" + v.replace(/'/g, "''") + "'";
  return "SHOW GRANTS FOR " + q(user) + "@" + q(host);
}

export function objKey(alias: string, db: string, kind: string): string {
  return "mysql:objs|" + alias + "|" + db + "|" + kind;
}

export function tableKey(alias: string, db: string, table: string): string {
  return "mysql:table|" + alias + "|" + db + "|" + table;
}

export function objectKey(alias: string, db: string, kind: string, name: string): string {
  return "mysql:object|" + alias + "|" + db + "|" + kind + "|" + name;
}

/// The expansion / cache key of one table detail group (列 uses the
/// `tableKey` columns cache, everything else uses this key in
/// `mysqlObjects`).
export function tableMetaKey(alias: string, db: string, table: string, kind: string): string {
  return "mysql:tmeta|" + alias + "|" + db + "|" + table + "|" + kind;
}

/// One row inside a table detail group (index / constraint / trigger / ...).
export function tableItemKey(
  alias: string,
  db: string,
  table: string,
  kind: string,
  name: string,
): string {
  return "mysql:titem|" + alias + "|" + db + "|" + table + "|" + kind + "|" + name;
}

export interface MysqlRef {
  kind: "dbs" | "db" | "objs" | "table" | "object" | "tmeta" | "titem";
  alias: string;
  db?: string;
  /// The owning table for `tmeta` / `titem` refs.
  table?: string;
  objectKind?: string;
  name?: string;
}

export function parseMysqlRef(payload: string): MysqlRef | null {
  if (payload.indexOf("mysql:") !== 0) return null;
  const parts = payload.split("|");
  const head = parts[0];
  if (head === "mysql:dbs" && parts.length >= 2) {
    return { kind: "dbs", alias: parts[1] };
  }
  if (head === "mysql:db" && parts.length >= 3) {
    return { kind: "db", alias: parts[1], db: parts[2] };
  }
  if (head === "mysql:objs" && parts.length >= 4) {
    return { kind: "objs", alias: parts[1], db: parts[2], objectKind: parts[3] };
  }
  if (head === "mysql:table" && parts.length >= 4) {
    return { kind: "table", alias: parts[1], db: parts[2], name: parts[3] };
  }
  if (head === "mysql:object" && parts.length >= 5) {
    return { kind: "object", alias: parts[1], db: parts[2], objectKind: parts[3], name: parts[4] };
  }
  if (head === "mysql:tmeta" && parts.length >= 5) {
    return {
      kind: "tmeta",
      alias: parts[1],
      db: parts[2],
      table: parts[3],
      objectKind: parts[4],
    };
  }
  if (head === "mysql:titem" && parts.length >= 6) {
    return {
      kind: "titem",
      alias: parts[1],
      db: parts[2],
      table: parts[3],
      objectKind: parts[4],
      name: parts[5],
    };
  }
  return null;
}

// --- SQL builders ----------------------------------------------------------

function quote(v: string): string {
  return "'" + v.replace(/'/g, "''") + "'";
}

function ident(v: string): string {
  return "`" + v.replace(/`/g, "``") + "`";
}

/// Wrap a remote read query in DuckDB's mysql_query table function.
export function mysqlQuerySql(alias: string, remoteSql: string): string {
  return "SELECT * FROM mysql_query(" + quote(alias) + ", " + quote(remoteSql) + ")";
}

export function databasesSql(alias: string): string {
  return mysqlQuerySql(alias, "SHOW DATABASES");
}

export function objectsSql(alias: string, db: string, kind: MysqlObjectKind): string {
  const schema = quote(db);
  if (kind === "tables") {
    return mysqlQuerySql(
      alias,
      "SELECT TABLE_NAME, TABLE_TYPE FROM information_schema.TABLES " +
        "WHERE TABLE_SCHEMA = " + schema + " ORDER BY TABLE_NAME",
    );
  }
  if (kind === "indexes") {
    return mysqlQuerySql(
      alias,
      "SELECT TABLE_NAME, INDEX_NAME, COLUMN_NAME, NON_UNIQUE FROM information_schema.STATISTICS " +
        "WHERE TABLE_SCHEMA = " + schema + " ORDER BY TABLE_NAME, INDEX_NAME, SEQ_IN_INDEX",
    );
  }
  if (kind === "procedures") {
    return mysqlQuerySql(
      alias,
      "SELECT ROUTINE_NAME, DTD_IDENTIFIER FROM information_schema.ROUTINES " +
        "WHERE ROUTINE_SCHEMA = " + schema + " AND ROUTINE_TYPE = 'PROCEDURE' ORDER BY ROUTINE_NAME",
    );
  }
  if (kind === "triggers") {
    return mysqlQuerySql(
      alias,
      "SELECT TRIGGER_NAME, EVENT_MANIPULATION, EVENT_OBJECT_TABLE, ACTION_TIMING " +
        "FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = " + schema + " ORDER BY TRIGGER_NAME",
    );
  }
  return mysqlQuerySql(
    alias,
    "SELECT EVENT_NAME, STATUS, INTERVAL_VALUE, INTERVAL_FIELD FROM information_schema.EVENTS " +
      "WHERE EVENT_SCHEMA = " + schema + " ORDER BY EVENT_NAME",
  );
}

export function columnsSql(alias: string, db: string, table: string): string {
  return mysqlQuerySql(
    alias,
    "SELECT COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_KEY, COLUMN_DEFAULT, EXTRA " +
      "FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = " + quote(db) +
      " AND TABLE_NAME = " + quote(table) + " ORDER BY ORDINAL_POSITION",
  );
}

/// The 属性 → 列 grid: the full column record DBeaver shows (ordinal,
/// type, nullability, key, default, extra, comment).
export function tableDetailColumnsSql(alias: string, db: string, table: string): string {
  return mysqlQuerySql(
    alias,
    "SELECT ORDINAL_POSITION, COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_DEFAULT, " +
      "COLUMN_KEY, EXTRA, COLUMN_COMMENT FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = " +
      quote(db) + " AND TABLE_NAME = " + quote(table) + " ORDER BY ORDINAL_POSITION",
  );
}

/// One table detail group. Every query is scoped to a single table and the
/// result rows are folded by `parseTableMeta` (one row per column/partition).
export function tableMetaSql(
  alias: string,
  db: string,
  table: string,
  kind: MysqlTableMetaKind,
): string {
  const schema = quote(db);
  const name = quote(table);
  if (kind === "constraints") {
    return mysqlQuerySql(
      alias,
      "SELECT tc.CONSTRAINT_NAME, tc.CONSTRAINT_TYPE, kcu.COLUMN_NAME " +
        "FROM information_schema.TABLE_CONSTRAINTS tc " +
        "LEFT JOIN information_schema.KEY_COLUMN_USAGE kcu " +
        "  ON kcu.CONSTRAINT_SCHEMA = tc.CONSTRAINT_SCHEMA " +
        " AND kcu.TABLE_NAME = tc.TABLE_NAME " +
        " AND kcu.CONSTRAINT_NAME = tc.CONSTRAINT_NAME " +
        "WHERE tc.TABLE_SCHEMA = " + schema + " AND tc.TABLE_NAME = " + name +
        " ORDER BY tc.CONSTRAINT_NAME, kcu.ORDINAL_POSITION",
    );
  }
  if (kind === "foreignkeys") {
    return mysqlQuerySql(
      alias,
      "SELECT kcu.CONSTRAINT_NAME, kcu.COLUMN_NAME, kcu.REFERENCED_TABLE_SCHEMA, " +
        "kcu.REFERENCED_TABLE_NAME, kcu.REFERENCED_COLUMN_NAME, rc.DELETE_RULE, rc.UPDATE_RULE " +
        "FROM information_schema.KEY_COLUMN_USAGE kcu " +
        "LEFT JOIN information_schema.REFERENTIAL_CONSTRAINTS rc " +
        "  ON rc.CONSTRAINT_SCHEMA = kcu.CONSTRAINT_SCHEMA " +
        " AND rc.TABLE_NAME = kcu.TABLE_NAME " +
        " AND rc.CONSTRAINT_NAME = kcu.CONSTRAINT_NAME " +
        "WHERE kcu.TABLE_SCHEMA = " + schema + " AND kcu.TABLE_NAME = " + name +
        " AND kcu.REFERENCED_TABLE_NAME IS NOT NULL " +
        "ORDER BY kcu.CONSTRAINT_NAME, kcu.ORDINAL_POSITION",
    );
  }
  if (kind === "references") {
    return mysqlQuerySql(
      alias,
      "SELECT kcu.CONSTRAINT_NAME, kcu.TABLE_SCHEMA, kcu.TABLE_NAME, " +
        "kcu.COLUMN_NAME, kcu.REFERENCED_COLUMN_NAME " +
        "FROM information_schema.KEY_COLUMN_USAGE kcu " +
        "WHERE kcu.REFERENCED_TABLE_SCHEMA = " + schema +
        " AND kcu.REFERENCED_TABLE_NAME = " + name +
        " ORDER BY kcu.TABLE_SCHEMA, kcu.TABLE_NAME, kcu.CONSTRAINT_NAME, kcu.ORDINAL_POSITION",
    );
  }
  if (kind === "indexes") {
    return mysqlQuerySql(
      alias,
      "SELECT INDEX_NAME, COLUMN_NAME, NON_UNIQUE FROM information_schema.STATISTICS " +
        "WHERE TABLE_SCHEMA = " + schema + " AND TABLE_NAME = " + name +
        " ORDER BY INDEX_NAME, SEQ_IN_INDEX",
    );
  }
  if (kind === "triggers") {
    return mysqlQuerySql(
      alias,
      "SELECT TRIGGER_NAME, ACTION_TIMING, EVENT_MANIPULATION " +
        "FROM information_schema.TRIGGERS " +
        "WHERE TRIGGER_SCHEMA = " + schema + " AND EVENT_OBJECT_TABLE = " + name +
        " ORDER BY TRIGGER_NAME",
    );
  }
  return mysqlQuerySql(
    alias,
    "SELECT PARTITION_NAME, PARTITION_METHOD, PARTITION_EXPRESSION, TABLE_ROWS " +
      "FROM information_schema.PARTITIONS " +
      "WHERE TABLE_SCHEMA = " + schema + " AND TABLE_NAME = " + name +
      " AND PARTITION_NAME IS NOT NULL ORDER BY PARTITION_ORDINAL_POSITION",
  );
}

/// `SHOW CREATE TABLE` through mysql_query: the table structure tab.
export function showCreateTableSql(alias: string, db: string, table: string): string {
  return mysqlQuerySql(alias, "SHOW CREATE TABLE " + ident(db) + "." + ident(table));
}

/// `mysql_execute` is the write-side counterpart of mysql_query (the
/// extension registers both); MyTable only uses it for the explicit
/// rename / drop confirmations. The extension's own tests use CALL, which
/// is the statement form (SELECT * would also work but implies a result).
export function mysqlExecuteSql(alias: string, remoteSql: string): string {
  return "CALL mysql_execute(" + quote(alias) + ", " + quote(remoteSql) + ")";
}

export function renameTableSql(db: string, from: string, to: string): string {
  return "ALTER TABLE " + ident(db) + "." + ident(from) + " RENAME TO " + ident(db) + "." + ident(to);
}

/// Views are renamed with RENAME TABLE (ALTER TABLE ... RENAME does not
/// accept a view on MySQL / MariaDB).
export function renameViewSql(db: string, from: string, to: string): string {
  return "RENAME TABLE " + ident(db) + "." + ident(from) + " TO " + ident(db) + "." + ident(to);
}

export function dropTableSql(db: string, table: string): string {
  return "DROP TABLE " + ident(db) + "." + ident(table);
}

export function dropViewSql(db: string, view: string): string {
  return "DROP VIEW " + ident(db) + "." + ident(view);
}

/// The SQL a table / view tab runs: the remote SELECT is limited on the
/// MySQL side, then DuckDB reads it through mysql_query.
export function tableSelectSql(alias: string, db: string, table: string): string {
  const remote = "SELECT * FROM " + ident(db) + "." + ident(table) + " LIMIT 100";
  return mysqlQuerySql(alias, remote);
}

/// The unbounded SELECT behind 导出数据 (the preview caps at 100 rows, the
/// exported file should get the whole table).
export function tableExportSql(alias: string, db: string, table: string): string {
  return mysqlQuerySql(alias, "SELECT * FROM " + ident(db) + "." + ident(table));
}

export function tableQualified(db: string, table: string): string {
  return db + "." + table;
}

// --- result parsing --------------------------------------------------------

interface RowsResult {
  rows: (string | null)[][];
}

const SYSTEM_DATABASES: { [name: string]: boolean } = {
  information_schema: true,
  mysql: true,
  performance_schema: true,
  sys: true,
};

export function parseDatabases(result: RowsResult): string[] {
  const out: string[] = [];
  for (let i = 0; i < result.rows.length; i++) {
    const name = String(result.rows[i][0] ?? "");
    if (name.length === 0 || SYSTEM_DATABASES[name]) continue;
    out.push(name);
  }
  return out;
}

export function parseObjects(kind: MysqlObjectKind, result: RowsResult): MysqlObject[] {
  const rows = result.rows;
  const out: MysqlObject[] = [];
  if (kind === "tables") {
    for (let i = 0; i < rows.length; i++) {
      const name = String(rows[i][0] ?? "");
      if (name.length === 0) continue;
      const type = String(rows[i][1] ?? "TABLE");
      out.push({ name, type: type.toUpperCase().indexOf("VIEW") >= 0 ? "VIEW" : "TABLE" });
    }
    return out;
  }
  if (kind === "indexes") {
    // One row per index: fold the per-column rows together.
    const byKey: { [key: string]: MysqlObject } = {};
    const order: string[] = [];
    for (let i = 0; i < rows.length; i++) {
      const table = String(rows[i][0] ?? "");
      const name = String(rows[i][1] ?? "");
      const column = String(rows[i][2] ?? "");
      const nonUnique = String(rows[i][3] ?? "1");
      if (name.length === 0) continue;
      const key = table + "|" + name;
      let item = byKey[key];
      if (!item) {
        item = { name, table, columns: "", unique: nonUnique === "0" };
        byKey[key] = item;
        order.push(key);
      }
      item.columns = item.columns && item.columns.length > 0 ? item.columns + ", " + column : column;
    }
    for (let i = 0; i < order.length; i++) out.push(byKey[order[i]]);
    return out;
  }
  if (kind === "procedures") {
    for (let i = 0; i < rows.length; i++) {
      const name = String(rows[i][0] ?? "");
      if (name.length === 0) continue;
      out.push({ name, type: "PROCEDURE", detail: String(rows[i][1] ?? "") });
    }
    return out;
  }
  if (kind === "triggers") {
    for (let i = 0; i < rows.length; i++) {
      const name = String(rows[i][0] ?? "");
      if (name.length === 0) continue;
      out.push({
        name,
        type: "TRIGGER",
        detail: (String(rows[i][3] ?? "") + " " + String(rows[i][1] ?? "")).trim(),
        table: String(rows[i][2] ?? ""),
      });
    }
    return out;
  }
  for (let i = 0; i < rows.length; i++) {
    const name = String(rows[i][0] ?? "");
    if (name.length === 0) continue;
    const interval = String(rows[i][2] ?? "");
    const field = String(rows[i][3] ?? "");
    out.push({
      name,
      type: "EVENT",
      detail: (String(rows[i][1] ?? "") + (interval ? " · " + interval + " " + field : "")).trim(),
    });
  }
  return out;
}

/// Fold the per-column rows of a table detail group into one node per
/// index / constraint / foreign key / reference. Triggers and partitions
/// already come one row per object.
export function parseTableMeta(kind: MysqlTableMetaKind, result: RowsResult): MysqlObject[] {
  const rows = result.rows;
  const out: MysqlObject[] = [];
  if (kind === "triggers") {
    for (let i = 0; i < rows.length; i++) {
      const name = String(rows[i][0] ?? "");
      if (name.length === 0) continue;
      const timing = String(rows[i][1] ?? "").trim();
      const event = String(rows[i][2] ?? "").trim();
      out.push({ name, type: "TRIGGER", detail: (timing + " " + event).trim() });
    }
    return out;
  }
  if (kind === "partitions") {
    for (let i = 0; i < rows.length; i++) {
      const name = String(rows[i][0] ?? "");
      if (name.length === 0) continue;
      const method = String(rows[i][1] ?? "").trim();
      const expr = String(rows[i][2] ?? "").trim();
      const rowCount = String(rows[i][3] ?? "").trim();
      let detail = method + (expr ? "(" + expr + ")" : "");
      if (rowCount && rowCount !== "0") detail += " · " + rowCount + " 行";
      out.push({ name, type: "PARTITION", detail });
    }
    return out;
  }

  const byKey: { [key: string]: MysqlObject } = {};
  const order: string[] = [];
  const refColumns: { [key: string]: string } = {};
  const rules: { [key: string]: string } = {};
  const append = (key: string, value: string) => {
    if (value.length === 0) return;
    const item = byKey[key];
    item.columns = item.columns && item.columns.length > 0 ? item.columns + ", " + value : value;
  };
  for (let i = 0; i < rows.length; i++) {
    let key = "";
    let item: MysqlObject | null = null;
    if (kind === "indexes") {
      const name = String(rows[i][0] ?? "");
      if (name.length === 0) continue;
      key = name;
      item = byKey[key];
      if (!item) {
        item = { name, columns: "", unique: String(rows[i][2] ?? "1") === "0" };
        byKey[key] = item;
        order.push(key);
      }
      append(key, String(rows[i][1] ?? ""));
      continue;
    }
    if (kind === "constraints") {
      const name = String(rows[i][0] ?? "");
      if (name.length === 0) continue;
      key = name;
      item = byKey[key];
      if (!item) {
        item = { name, type: String(rows[i][1] ?? ""), columns: "" };
        byKey[key] = item;
        order.push(key);
      }
      append(key, String(rows[i][2] ?? ""));
      continue;
    }
    if (kind === "foreignkeys") {
      const name = String(rows[i][0] ?? "");
      if (name.length === 0) continue;
      key = name;
      item = byKey[key];
      if (!item) {
        const refSchema = String(rows[i][2] ?? "");
        const refTable = String(rows[i][3] ?? "");
        item = {
          name,
          type: "FOREIGN KEY",
          columns: "",
          table: refSchema.length > 0 ? refSchema + "." + refTable : refTable,
        };
        byKey[key] = item;
        order.push(key);
      }
      append(key, String(rows[i][1] ?? ""));
      const ref = String(rows[i][4] ?? "");
      if (ref.length > 0) {
        refColumns[key] = refColumns[key] ? refColumns[key] + ", " + ref : ref;
      }
      const deleteRule = String(rows[i][5] ?? "").toUpperCase();
      const updateRule = String(rows[i][6] ?? "").toUpperCase();
      if (deleteRule && deleteRule !== "NO ACTION" && deleteRule !== "RESTRICT") {
        rules[key] = (rules[key] ? rules[key] + " · " : "") + "ON DELETE " + deleteRule;
      }
      if (updateRule && updateRule !== "NO ACTION" && updateRule !== "RESTRICT") {
        rules[key] = (rules[key] ? rules[key] + " · " : "") + "ON UPDATE " + updateRule;
      }
      continue;
    }
    // references: an incoming FK, one row per referencing column.
    const name = String(rows[i][0] ?? "");
    if (name.length === 0) continue;
    const schema = String(rows[i][1] ?? "");
    const table = String(rows[i][2] ?? "");
    key = schema + "|" + table + "|" + name;
    item = byKey[key];
    if (!item) {
      item = {
        name,
        type: "REFERENCE",
        columns: "",
        table: schema.length > 0 ? schema + "." + table : table,
      };
      byKey[key] = item;
      order.push(key);
    }
    append(key, String(rows[i][3] ?? ""));
    const ref = String(rows[i][4] ?? "");
    if (ref.length > 0) {
      refColumns[key] = refColumns[key] ? refColumns[key] + ", " + ref : ref;
    }
  }
  for (let i = 0; i < order.length; i++) {
    const key = order[i];
    const item = byKey[key];
    if (kind === "foreignkeys") {
      item.detail = "→ " + (item.table || "") + "(" + (refColumns[key] || "") + ")" + (rules[key] ? " · " + rules[key] : "");
    } else if (kind === "references") {
      item.detail = "→ " + (refColumns[key] || "");
    }
    out.push(item);
  }
  return out;
}

export function parseColumns(result: RowsResult): MysqlColumn[] {
  const out: MysqlColumn[] = [];
  for (let i = 0; i < result.rows.length; i++) {
    const name = String(result.rows[i][0] ?? "");
    if (name.length === 0) continue;
    out.push({
      name,
      type: String(result.rows[i][1] ?? ""),
      nullable: String(result.rows[i][2] ?? ""),
      key: String(result.rows[i][3] ?? ""),
      extra: String(result.rows[i][5] ?? ""),
    });
  }
  return out;
}

export function tableObjects(state: MysqlObjectState | undefined): { tables: MysqlObject[]; views: MysqlObject[] } {
  const rows = state && state.state === "ok" ? state.rows : [];
  const tables: MysqlObject[] = [];
  const views: MysqlObject[] = [];
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].type === "VIEW") views.push(rows[i]);
    else tables.push(rows[i]);
  }
  return { tables, views };
}
