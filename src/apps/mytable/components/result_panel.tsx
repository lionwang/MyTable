/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// The result dock under the editor (DBeaver's data grid panel): a compact
/// tab strip (结果 / 消息), the query statistics and the export actions on
/// the right, then the native grid - or the running / error / empty state.
///
/// The grid stays the native `<Table>` (virtualized enough for the preview
/// window); everything around it is the shadcn surface: hairline borders,
/// the muted header wash, no zebra stripes.

import { theme } from "./theme";
import {
  alpha,
  Button as UiButton,
  Icon as UiIcon,
  ScrollArea as UiScrollArea,
} from "../../../ui/index";

export interface QueryResult {
  columns: { name: string; type: string }[];
  rows: (string | null)[][];
  total: number;
  truncated: boolean;
  ms: number;
  message: string;
  /// Set by the app on the rejection path. A resolved reply with zero
  /// columns is a successful command (CREATE / ALTER / DELETE / ...), not an
  /// error - only this flag marks a failed execution.
  failed?: boolean;
}

export type ResultTab = "results" | "messages";

interface ResultPanelProps {
  result: QueryResult | null;
  running: boolean;
  tab: ResultTab;
  onTab: (tab: ResultTab) => void;
  onExport: () => void;
  onExportParquet: () => void;
}

const HEADER_H = 36;

export function ResultPanel(props: ResultPanelProps) {
  const t = theme();
  const r = props.result;
  const hasGrid = !!(r && r.columns.length > 0);
  const error = !!(r && r.failed && !props.running);
  // A zero-column success: CREATE / ALTER / DROP / INSERT / UPDATE / DELETE
  // and friends. The engine reports the statement count and row changes in
  // the message; the dock shows it as a success state, not a failure.
  const command = !!(r && !r.failed && r.columns.length === 0 && r.message && !props.running);
  const message = r ? r.message : "";
  const active = props.tab;

  const tabTrigger = (key: ResultTab, label: string, badge?: string, tone?: string) => {
    const on = active === key;
    return (
      <View
        key={key}
        onClick={() => props.onTab(key)}
        style={{
          height: HEADER_H,
          flexDirection: "row",
          alignItems: "center",
          gap: 5,
          padding: { left: 14, right: 14 },
          flexShrink: 0,
          border: { bottom: 2 },
          borderColor: on ? t.brand : "transparent",
          backgroundColor: "transparent",
          hover: { backgroundColor: on ? "transparent" : alpha(t.foreground, 0.04) },
        }}
      >
        <Text
          value={label}
          style={{
            color: on ? t.text : t.dim,
            fontSize: 11.5,
            fontWeight: on ? "semibold" : "medium",
          }}
        />
        {badge ? (
          <Text
            value={badge}
            style={{
              color: tone || (on ? t.brand : t.faint),
              fontSize: 9.5,
              fontWeight: on ? "semibold" : "regular",
            }}
          />
        ) : null}
      </View>
    );
  };

  let body: any;
  if (active === "messages") {
    body = (
      <UiScrollArea direction="vertical" style={{ flexGrow: 1, backgroundColor: t.bg }}>
        <View style={{ padding: 12 }}>
          {message.length > 0 ? (
            <SelectableText
              value={message}
              style={{
                color: error ? t.danger : t.dim,
                fontSize: 11.5,
                fontFamily: "Consolas",
                lineHeight: 1.6,
              }}
            />
          ) : (
            <Text value="暂无消息" style={{ color: t.faint, fontSize: 11.5 }} />
          )}
        </View>
      </UiScrollArea>
    );
  } else if (props.running) {
    body = (
      <View style={{ flexGrow: 1, alignItems: "center", justifyContent: "center", gap: 10 }}>
        <UiIcon name="loader" size={18} color={t.brand} spin />
        <Text value="正在执行查询…" style={{ color: t.dim, fontSize: 12 }} />
        <View style={{ flexDirection: "column", gap: 5, marginTop: 4 }}>
          <View style={{ width: 260, height: 7, borderRadius: 4, backgroundColor: t.panelAlt }} />
          <View style={{ width: 210, height: 7, borderRadius: 4, backgroundColor: t.panelAlt }} />
          <View style={{ width: 170, height: 7, borderRadius: 4, backgroundColor: t.panelAlt }} />
        </View>
      </View>
    );
  } else if (error && r) {
    body = (
      <View style={{ flexGrow: 1, alignItems: "center", justifyContent: "center", padding: 24 }}>
        <View
          style={{
            maxWidth: 560,
            flexDirection: "row",
            alignItems: "flex-start",
            gap: 10,
            padding: 14,
            borderRadius: 8,
            border: 1,
            borderColor: "#33EF4444",
            backgroundColor: "#0DEF4444",
          }}
        >
          <UiIcon name="alert-circle" size={16} color={t.danger} />
          <View style={{ flexDirection: "column", gap: 4, flexGrow: 1 }}>
            <Text value="查询失败" style={{ color: t.danger, fontSize: 12, fontWeight: "semibold" }} />
            <SelectableText value={r.message} style={{ color: t.dim, fontSize: 11.5, lineHeight: 1.5 }} />
          </View>
        </View>
      </View>
    );
  } else if (command && r) {
    body = (
      <View style={{ flexGrow: 1, alignItems: "center", justifyContent: "center", padding: 24 }}>
        <View
          style={{
            maxWidth: 560,
            flexDirection: "row",
            alignItems: "flex-start",
            gap: 10,
            padding: 14,
            borderRadius: 8,
            border: 1,
            borderColor: alpha(t.ok, 0.32),
            backgroundColor: alpha(t.ok, 0.06),
          }}
        >
          <UiIcon name="check-circle" size={16} color={t.ok} />
          <View style={{ flexDirection: "column", gap: 4, flexGrow: 1 }}>
            <Text value="执行成功" style={{ color: t.ok, fontSize: 12, fontWeight: "semibold" }} />
            <SelectableText value={r.message} style={{ color: t.dim, fontSize: 11.5, lineHeight: 1.5 }} />
          </View>
        </View>
      </View>
    );
  } else if (hasGrid && r) {
    body = (
      <Table
        columns={r.columns.map((col) => ({ name: col.name }))}
        resizable
        // Query results are a read-only preview: unlike the table data
        // panel, double-clicking a cell must never open the inline editor.
        // `selectable` turns the grid text into a drag selection with a
        // right-click 复制 / 全选 menu.
        selectable
        rows={r.rows.slice(0, 200)}
        maxRows={200}
        fontSize={11.5}
        textColor={t.gridText}
        dimColor={t.faint}
        headerBackground={t.gridHeader}
        zebraBackground={t.gridZebra}
        borderColor={t.gridBorder}
        style={{ flexGrow: 1, backgroundColor: t.bg }}
      />
    );
  } else {
    body = (
      <View style={{ flexGrow: 1, alignItems: "center", justifyContent: "center" }}>
        <View
          style={{
            width: 48,
            height: 48,
            borderRadius: 14,
            backgroundColor: t.panelAlt,
            alignItems: "center",
            justifyContent: "center",
            marginBottom: 12,
          }}
        >
          <UiIcon name="table" size={22} color={t.dim} />
        </View>
        <Text value="还没有查询结果" style={{ color: t.text, fontSize: 12.5, fontWeight: "medium" }} />
        <Text value="按 Ctrl+Enter 或点击「运行」执行当前 SQL" style={{ color: t.dim, fontSize: 11, marginTop: 5 }} />
        <Text value="在左侧选择一张表，或直接在编辑器中输入查询" style={{ color: t.faint, fontSize: 10.5, marginTop: 3 }} />
      </View>
    );
  }

  const stats = hasGrid && r
    ? r.total + " 行 × " + r.columns.length + " 列 · " + r.ms + " ms" + (r.truncated ? " · 已截断" : "")
    : "";

  return (
    <View
      style={{
        flexGrow: 1,
        flexDirection: "column",
        overflow: "hidden",
        backgroundColor: t.bg,
        borderTop: 1,
        borderColor: t.border,
      }}
    >
        <View
          style={{
            height: HEADER_H,
            flexDirection: "row",
            alignItems: "center",
            paddingLeft: 8,
            paddingRight: 8,
            backgroundColor: t.bg,
            borderBottom: 1,
            borderColor: t.border,
            flexShrink: 0,
          }}
        >
          {tabTrigger("results", "结果", hasGrid ? String(r.total) : undefined)}
          {tabTrigger("messages", "消息", error ? "!" : undefined, error ? t.danger : undefined)}
          <View style={{ flexGrow: 1 }} />
        {hasGrid && r && r.truncated ? (
          <View
            style={{
              height: 17,
              padding: { left: 6, right: 6 },
              borderRadius: 5,
              backgroundColor: "#1AF59E0B",
              alignItems: "center",
              justifyContent: "center",
              marginRight: 8,
            }}
          >
            <Text value="预览截断" style={{ color: t.warn, fontSize: 9.5 }} />
          </View>
        ) : null}
        {stats.length > 0 ? (
          <Text value={stats} style={{ color: t.faint, fontSize: 10.5, marginRight: 10 }} />
        ) : null}
        <UiButton
          variant="outline"
          size="xs"
          icon="download"
          disabled={!hasGrid}
          onClick={props.onExport}
          style={{ height: 24, fontSize: 10.5, padding: { left: 7, right: 8 } }}
        >
          <Text value="CSV" />
        </UiButton>
        <View style={{ width: 4 }} />
        <UiButton
          variant="outline"
          size="xs"
          icon="save"
          disabled={!hasGrid}
          onClick={props.onExportParquet}
          style={{ height: 24, fontSize: 10.5, padding: { left: 7, right: 8 } }}
        >
          <Text value="Parquet" />
        </UiButton>
      </View>
      {body}
    </View>
  );
}
