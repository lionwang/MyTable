/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// The status bar (DBeaver's bottom strip): the live state on the left,
/// the engine / source context next to it, and the right-aligned readouts
/// (result statistics, encoding, transaction mode) in small caps. It is
/// purely a readout - every segment reflects real app state.

import { theme } from "./theme";
import { Icon as UiIcon } from "../../../ui/index";

interface StatusbarProps {
  status: string;
  message: string;
  rows: number;
  cols: number;
  ms: number;
  sourceLabel: string;
  themeName: "light" | "dark";
}

export function Statusbar(props: StatusbarProps) {
  const t = theme();
  const color =
    props.status === "错误" ? t.danger : props.status === "执行中" ? t.brand : props.status === "注意" ? t.warn : t.ok;

  const segment = (label: string, icon?: string, strong?: boolean) => (
    <View
      style={{
        height: 18,
        flexDirection: "row",
        alignItems: "center",
        gap: 4,
        flexShrink: 0,
      }}
    >
      {icon ? <UiIcon name={icon as any} size={11} color={t.faint} /> : null}
      <Text
        value={label}
        style={{ color: strong ? t.dim : t.faint, fontSize: 10, fontWeight: strong ? "medium" : "regular" }}
      />
    </View>
  );

  const divider = () => <View style={{ width: 1, height: 11, backgroundColor: t.border, flexShrink: 0 }} />;

  return (
    <View
      style={{
        height: 28,
        flexDirection: "row",
        alignItems: "center",
        paddingLeft: 18,
        paddingRight: 18,
        gap: 8,
        borderTop: 1,
        borderColor: t.border,
        backgroundColor: t.sidebar,
        flexShrink: 0,
      }}
    >
      <View
        style={{
          width: 6,
          height: 6,
          borderRadius: 3,
          backgroundColor: color,
          flexShrink: 0,
        }}
      />
      <Text
        value={props.message}
        style={{ color: t.dim, fontSize: 10.5, maxLines: 1, flexShrink: 1 }}
      />
      {divider()}
      {segment("DuckDB", "database", true)}
      {divider()}
      {segment(props.sourceLabel, "list-tree")}
      <View style={{ flexGrow: 1 }} />
      {props.rows > 0 ? (
        <View
          style={{
            height: 18,
            flexDirection: "row",
            alignItems: "center",
            gap: 4,
            flexShrink: 0,
          }}
        >
          <Text
            value={props.rows + " 行 × " + props.cols + " 列"}
            style={{ color: t.dim, fontSize: 10 }}
          />
          <Text value={"· " + props.ms + " ms"} style={{ color: t.faint, fontSize: 10 }} />
        </View>
      ) : null}
      {props.rows > 0 ? divider() : null}
      {segment("UTF-8")}
      {divider()}
      {segment("自动提交")}
      {divider()}
      {segment(props.themeName === "dark" ? "深色" : "浅色")}
    </View>
  );
}
