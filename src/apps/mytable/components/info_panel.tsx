/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// A read-only info tab (会话管理 / 系统信息 / 用户权限): the remote
/// statement's result shown as a grid, without the SQL editor. The tab is
/// opened by double-clicking the tree leaf; the header carries a refresh
/// button and the row count.

import { theme } from "./theme";
import { alpha, Button as UiButton, Icon as UiIcon } from "../../../ui/index";
import { type QueryResult } from "./result_panel";

export interface InfoPanelProps {
  title: string;
  context?: string;
  result: QueryResult | null;
  running: boolean;
  onRefresh: () => void;
}

const HEADER_H = 36;

export function InfoPanel(props: InfoPanelProps) {
  const t = theme();
  const r = props.result;
  const hasGrid = !!(r && r.columns.length > 0);
  const failed = !!(r && r.failed);
  const message = r ? r.message : "";

  let body: any;
  if (props.running) {
    body = (
      <View style={{ flexGrow: 1, alignItems: "center", justifyContent: "center", gap: 10 }}>
        <UiIcon name="loader" size={18} color={t.brand} spin />
        <Text value="正在读取会话信息…" style={{ color: t.dim, fontSize: 12 }} />
      </View>
    );
  } else if (failed && r) {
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
            borderColor: alpha(t.danger, 0.32),
            backgroundColor: alpha(t.danger, 0.06),
          }}
        >
          <UiIcon name="alert-circle" size={16} color={t.danger} />
          <View style={{ flexDirection: "column", gap: 4, flexGrow: 1 }}>
            <Text value="读取失败" style={{ color: t.danger, fontSize: 12, fontWeight: "semibold" }} />
            <SelectableText value={r.message} style={{ color: t.dim, fontSize: 11.5, lineHeight: 1.5 }} />
          </View>
        </View>
      </View>
    );
  } else if (hasGrid && r) {
    body = (
      <Table
        columns={r.columns.map((col) => ({ name: col.name }))}
        rows={r.rows.slice(0, 200)}
        maxRows={200}
        selectable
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
      <View style={{ flexGrow: 1, alignItems: "center", justifyContent: "center", gap: 8 }}>
        <UiIcon name="table" size={22} color={t.dim} />
        <Text value="暂无会话信息" style={{ color: t.text, fontSize: 12.5, fontWeight: "medium" }} />
        <Text value="点击右上角刷新重新读取" style={{ color: t.dim, fontSize: 11 }} />
      </View>
    );
  }

  const stats = hasGrid && r ? r.total + " 行 × " + r.columns.length + " 列 · " + r.ms + " ms" : "";

  return (
    <View style={{ flexGrow: 1, flexDirection: "column", overflow: "hidden", backgroundColor: t.bg }}>
      <View
        style={{
          height: HEADER_H,
          flexDirection: "row",
          alignItems: "center",
          paddingLeft: 12,
          paddingRight: 8,
          backgroundColor: t.bg,
          borderBottom: 1,
          borderColor: t.border,
          flexShrink: 0,
        }}
      >
        <UiIcon name="list-tree" size={14} color={t.dim} />
        <Text value={props.title} style={{ color: t.text, fontSize: 12, fontWeight: "semibold", marginLeft: 6 }} />
        {props.context ? (
          <Text value={props.context} style={{ color: t.faint, fontSize: 10.5, marginLeft: 8 }} />
        ) : null}
        <View style={{ flexGrow: 1 }} />
        {stats.length > 0 ? (
          <Text value={stats} style={{ color: t.faint, fontSize: 10.5, marginRight: 8 }} />
        ) : null}
        <UiButton
          variant="outline"
          size="xs"
          icon="refresh"
          disabled={props.running}
          onClick={props.onRefresh}
          style={{ height: 24, fontSize: 10.5, padding: { left: 7, right: 8 } }}
        >
          <Text value="刷新" />
        </UiButton>
      </View>
      {body}
    </View>
  );
}