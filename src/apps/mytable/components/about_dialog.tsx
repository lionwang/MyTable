/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// 帮助 → 关于 MyTable: a shadcn dialog with the product mark, the runtime
/// facts (DuckDB / zui / QuickJS) and the keyboard shortcuts the editor
/// really implements. Both 关于 and 键盘快捷键 open this panel - one honest
/// place for the product and its keys.

import { theme } from "./theme";
import {
  Dialog,
  DialogDescription,
  DialogHeader,
  DialogTitle,
  Button as UiButton,
  Icon as UiIcon,
} from "../../../ui/index";

interface AboutDialogProps {
  open: boolean;
  onClose: () => void;
}

const SHORTCUTS: { keys: string; action: string }[] = [
  { keys: "Ctrl+Enter", action: "运行当前查询" },
  { keys: "F5", action: "运行当前查询" },
  { keys: "Tab", action: "接受补全建议" },
  { keys: "右键", action: "剪切 / 复制 / 粘贴 / 全选" },
];

export function AboutDialog(props: AboutDialogProps) {
  const t = theme();
  const rows = SHORTCUTS.map((item, i) => (
    <View
      key={"shortcut-" + i}
      style={{
        height: 30,
        flexDirection: "row",
        alignItems: "center",
        borderBottom: i === SHORTCUTS.length - 1 ? 0 : 1,
        borderColor: t.border,
        flexShrink: 0,
      }}
    >
      <Text value={item.action} style={{ color: t.text, fontSize: 11.5, flexGrow: 1 }} />
      <View
        style={{
          height: 20,
          padding: { left: 6, right: 6 },
          borderRadius: 4,
          border: 1,
          borderColor: t.border,
          backgroundColor: t.panelAlt,
          alignItems: "center",
          justifyContent: "center",
        }}
      >
        <Text value={item.keys} style={{ color: t.dim, fontSize: 10, fontFamily: "Consolas" }} />
      </View>
    </View>
  ));

  return (
    <Dialog open={props.open} onOpenChange={(open: boolean) => { if (!open) props.onClose(); }} width={440}>
      <DialogHeader>
        <View style={{ flexDirection: "row", alignItems: "center", gap: 12 }}>
          <View
            style={{
              width: 40,
              height: 40,
              borderRadius: 12,
              backgroundColor: t.brand,
              alignItems: "center",
              justifyContent: "center",
              flexShrink: 0,
            }}
          >
            <UiIcon name="database" size={22} color={t.brandForeground} strokeWidth={2.1} />
          </View>
          <View style={{ flexDirection: "column", gap: 2 }}>
            <DialogTitle>关于 MyTable</DialogTitle>
            <DialogDescription>DuckDB 驱动的数据工作台</DialogDescription>
          </View>
        </View>
      </DialogHeader>

      <View
        style={{
          border: 1,
          borderColor: t.border,
          borderRadius: 8,
          backgroundColor: t.panel,
          padding: { left: 12, right: 12, top: 2, bottom: 2 },
          flexDirection: "column",
        }}
      >
        {[
          ["版本", "1.0.0"],
          ["查询引擎", "DuckDB 2.0 · 列式内存库"],
          ["界面", "zui · shadcn/ui 组件体系"],
          ["脚本运行时", "QuickJS · TSX 组件"],
        ].map((row, i) => (
          <View
            key={"fact-" + i}
            style={{
              height: 30,
              flexDirection: "row",
              alignItems: "center",
              borderBottom: i === 3 ? 0 : 1,
              borderColor: t.border,
            }}
          >
            <Text value={row[0]} style={{ color: t.dim, fontSize: 11.5, width: 84 }} />
            <Text value={row[1]} style={{ color: t.text, fontSize: 11.5 }} />
          </View>
        ))}
      </View>

      <View style={{ flexDirection: "column", gap: 4 }}>
        <Text value="键盘快捷键" style={{ color: t.dim, fontSize: 10, fontWeight: "semibold", letterSpacing: 0.4 }} />
        <View
          style={{
            border: 1,
            borderColor: t.border,
            borderRadius: 8,
            backgroundColor: t.panel,
            padding: { left: 12, right: 12 },
            flexDirection: "column",
          }}
        >
          {rows}
        </View>
      </View>

      <View style={{ flexDirection: "row", justifyContent: "flex-end" }}>
        <UiButton onClick={props.onClose}>
          <Text value="关闭" />
        </UiButton>
      </View>
    </Dialog>
  );
}
