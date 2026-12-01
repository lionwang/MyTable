/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// The query editor pane: a DBeaver-style SQL action bar above the native
/// `<SqlEditor>`.
///
///   ▶ 计划 {} 保存 │ ↓CSV ⤓Parquet │ ＋ 🗑 │ A− 13 A+   …   选择连接 ▾ 选择数据库 ▾ 设为默认
///
/// The tab strip above already carries the script identity, so the action
/// bar starts directly with the SQL actions at the left edge. Every action
/// is real: run / EXPLAIN / format / save / export / new / clear and the
/// editor font size. The right pair is DBeaver's execution scope, in order:
/// pick a connection, then its database; 运行 stays disabled until both are
/// chosen. Icon-only actions carry tooltips; the editor itself keeps its
/// VSCode-flavoured palette and line gutter.

import { theme } from "./theme";
import {
  DropdownMenu,
  Icon as UiIcon,
  MenuItemDef,
  Tooltip,
} from "../../../ui/index";

export interface EditorGroup {
  label: string;
  color: string;
  count: number;
}

interface EditorPaneProps {
  running: boolean;
  text: string;
  tables: string[];
  themeName: "light" | "dark";
  fontSize: number;
  groups: EditorGroup[];
  /// The tab's chosen connection (empty = not chosen) and database/schema.
  connection: string;
  database: string;
  databases: string[];
  /// Shown when the database list is loading or the connection failed.
  databaseHint: string;
  /// Run is enabled only once both choices exist (local-only sessions may
  /// fall back to memory.main).
  canRun: boolean;
  onInput: (text: string) => void;
  onSubmit: () => void;
  /// Right-press in the editor: `x\ny\n<selected SQL>` for the rich menu.
  onContextMenu?: (encoded: string) => void;
  /// One-shot native editor command from that menu.
  command?: { seq: number; kind: string; text?: string } | null;
  /// The native editor executed the command; clear the prop.
  onCommandDone?: () => void;
  onFormat: () => void;
  onExplain: () => void;
  onSave: () => void;
  onSetDefault: () => void;
  onExportCsv: () => void;
  onExportParquet: () => void;
  onNewQuery: () => void;
  onClear: () => void;
  onFontSize: (delta: number) => void;
  onConnection: (label: string) => void;
  onDatabase: (name: string) => void;
}

const HEADER_H = 38;

export function EditorPane(props: EditorPaneProps) {
  const t = theme();
  const hasText = props.text.trim().length > 0;
  const busy = props.running;

  // The editor executes inside an explicit connection and database: there
  // is no "all connections" fallback here.
  const sourceItems: MenuItemDef[] = [];
  for (let i = 0; i < props.groups.length; i++) {
    const group = props.groups[i];
    sourceItems.push({
      label: group.label,
      icon: "database",
      iconColor: group.color,
      shortcut: String(group.count),
      checked: props.connection === group.label,
      onClick: () => props.onConnection(group.label),
    });
  }
  const databaseItems: MenuItemDef[] = [];
  if (!props.connection) {
    databaseItems.push({
      label: "先选择连接",
      icon: "info",
      iconColor: t.faint,
      disabled: true,
      onClick: () => {},
    });
  } else if (props.databases.length === 0) {
    databaseItems.push({
      label: props.databaseHint || "暂无数据库",
      icon: "info",
      iconColor: t.faint,
      disabled: true,
      onClick: () => {},
    });
  } else {
    for (let i = 0; i < props.databases.length; i++) {
      const name = props.databases[i];
      databaseItems.push({
        label: name,
        icon: "table",
        iconColor: t.dim,
        checked: props.database === name,
        onClick: () => props.onDatabase(name),
      });
    }
  }
  if (props.connection && props.database) {
    databaseItems.push({ separator: true });
    databaseItems.push({
      label: "设为默认",
      icon: "check",
      iconColor: t.brand,
      onClick: props.onSetDefault,
    });
  }

  const sep = (key: string) => (
    <View
      key={key}
      style={{
        width: 1,
        height: 16,
        backgroundColor: t.border,
        marginLeft: 4,
        marginRight: 4,
        flexShrink: 0,
      }}
    />
  );

  const action = (
    key: string,
    icon: string,
    tip: string,
    hint: string,
    disabled: boolean,
    onClick: () => void,
    color?: string,
    spin?: boolean,
  ) => (
    <Tooltip key={key} id={"ed-tip-" + key} content={tip + (hint ? "  " + hint : "")} side="bottom">
      <View
        onClick={disabled ? undefined : onClick}
        style={{
          width: 24,
          height: 24,
          borderRadius: 5,
          alignItems: "center",
          justifyContent: "center",
          flexShrink: 0,
          opacity: disabled ? 0.4 : 1,
          hover: disabled ? undefined : { backgroundColor: t.hover },
        }}
      >
        <UiIcon name={icon as any} size={14} color={color || t.dim} spin={spin} />
      </View>
    </Tooltip>
  );

  const fontStep = (key: string, label: string, delta: number, disabled: boolean) => (
    <View
      key={key}
      onClick={disabled ? undefined : () => props.onFontSize(delta)}
      style={{
        width: 24,
        height: 24,
        alignItems: "center",
        justifyContent: "center",
        flexShrink: 0,
        opacity: disabled ? 0.35 : 1,
        hover: disabled ? undefined : { backgroundColor: t.hover },
      }}
    >
      <Text value={label} style={{ color: t.dim, fontSize: 10 }} />
    </View>
  );

  return (
    <View
      style={{
        flexGrow: 1,
        flexBasis: 0,
        flexShrink: 1,
        minHeight: 120,
        flexDirection: "column",
        overflow: "hidden",
        backgroundColor: t.bg,
      }}
    >
      <View
        style={{
          height: HEADER_H,
          flexDirection: "row",
          alignItems: "center",
          gap: 2,
          paddingLeft: 8,
          paddingRight: 8,
          borderBottom: 1,
          borderColor: t.border,
          backgroundColor: t.bg,
          flexShrink: 0,
          overflow: "hidden",
        }}
      >
        {action(
          "run",
          busy ? "loader" : "play",
          busy ? "正在执行…" : !props.canRun ? "先选择连接和数据库" : "运行",
          busy ? "" : "Ctrl+Enter",
          busy || !hasText || !props.canRun,
          props.onSubmit,
          t.brand,
          busy,
        )}
        {action("explain", "list-tree", "执行计划", "", busy || !hasText, props.onExplain)}
        {action("format", "braces", "格式化 SQL", "", !hasText, props.onFormat)}
        {action("save", "save", "保存工作区", "", false, props.onSave)}

        {sep("sep-2")}
        <DropdownMenu
          id="ed-export"
          label=""
          icon="download"
          chevron={false}
          items={[
            { label: "导出 CSV", icon: "download", disabled: !hasText, onClick: props.onExportCsv },
            { label: "导出 Parquet", icon: "save", disabled: !hasText, onClick: props.onExportParquet },
          ]}
          width={160}
          triggerStyle={{
            width: 26,
            height: 24,
            padding: 0,
            border: 0,
            backgroundColor: "transparent",
            justifyContent: "center",
            gap: 0,
            opacity: hasText ? 1 : 0.4,
          }}
        />

        {sep("sep-3")}
        {action("new", "plus", "新建查询", "", false, props.onNewQuery)}
        {action("clear", "trash", "清空编辑器", "", !hasText, props.onClear, t.danger)}

        {sep("sep-4")}
        <View
          style={{
            height: 24,
            flexDirection: "row",
            alignItems: "center",
            flexShrink: 0,
            borderRadius: 5,
            border: 1,
            borderColor: t.border,
            overflow: "hidden",
          }}
        >
          {fontStep("font-minus", "A−", -1, props.fontSize <= 10)}
          <View
            style={{
              minWidth: 22,
              height: 24,
              alignItems: "center",
              justifyContent: "center",
              backgroundColor: t.panelAlt,
            }}
          >
            <Text value={String(props.fontSize)} style={{ color: t.faint, fontSize: 9 }} />
          </View>
          {fontStep("font-plus", "A+", 1, props.fontSize >= 20)}
        </View>

        <View style={{ flexGrow: 1 }} />

        {/* DBeaver's execution scope pair, in order: 连接 → 数据库. */}
        <DropdownMenu
          id="ed-connection-picker"
          label={props.connection || "选择连接"}
          icon="database"
          iconColor={props.connection ? t.brand : t.dim}
          items={sourceItems}
          width={250}
          align="end"
          triggerStyle={{
            height: 26,
            width: 140,
            padding: { left: 6, right: 6 },
            borderRadius: 5,
            border: 1,
            borderColor: props.connection ? t.border : t.warn,
            backgroundColor: t.bg,
            fontSize: 10.5,
            fontWeight: "medium",
            gap: 4,
            overflow: "hidden",
          }}
        />
        <View style={{ width: 3 }} />
        <DropdownMenu
          id="ed-database-picker"
          label={props.database || "选择数据库"}
          icon="table"
          iconColor={props.database ? t.brand : t.dim}
          items={databaseItems}
          width={210}
          align="end"
          triggerStyle={{
            height: 26,
            width: 120,
            padding: { left: 6, right: 6 },
            borderRadius: 5,
            border: 1,
            borderColor: props.database ? t.border : t.warn,
            backgroundColor: t.bg,
            fontSize: 10.5,
            fontWeight: "medium",
            gap: 4,
            overflow: "hidden",
          }}
        />
      </View>

      <SqlEditor
        key="mytable-editor"
        theme={props.themeName}
        text={props.text}
        tables={props.tables}
        fontSize={props.fontSize}
        fontFamily="Consolas"
        onInput={props.onInput}
        onSubmit={props.onSubmit}
        onContextMenu={props.onContextMenu}
        command={props.command}
        onCommandDone={props.onCommandDone}
        style={{
          flexGrow: 1,
          minHeight: 100,
        }}
      />
    </View>
  );
}
