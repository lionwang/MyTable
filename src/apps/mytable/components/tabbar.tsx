/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// The query tab strip (DBeaver's editor tabs): one compact, rounded tab
/// per open query with its object icon and close button, the "+" that opens
/// a new one, and a quiet count / close-all pair on the right. Table tabs
/// carry a grid mark, SQL scripts a clean code-file mark; the active tab
/// lifts onto the editor surface with a hairline border, a soft shadow and
/// the brand-colored icon - no extra marker line next to the icon.
///
/// Structure note: the tab row itself has no click handler - the label area
/// selects, the ✕ closes - so a click on ✕ cannot also select the tab it is
/// removing.

import { theme } from "./theme";
import { Icon as UiIcon } from "../../../ui/index";

export interface QueryTabInfo {
  id: number;
  title: string;
  /// "table" for a catalog tab, "script" for a query script.
  kind?: "table" | "script";
}

interface TabStripProps {
  tabs: QueryTabInfo[];
  activeId: number;
  onSelect: (id: number) => void;
  onClose: (id: number) => void;
  onAdd: () => void;
  onCloseAll?: () => void;
}

const BAR_H = 38;
const TAB_H = 30;
const TAB_MAX = 190;

export function TabStrip(props: TabStripProps) {
  const t = theme();

  const tabs = props.tabs.map((tab) => {
    const active = tab.id === props.activeId;
    return (
      <View
        key={"tab-" + tab.id}
        style={{
          height: TAB_H,
          maxWidth: TAB_MAX,
          minWidth: 62,
          flexDirection: "row",
          alignItems: "center",
          flexShrink: 1,
          backgroundColor: active ? t.bg : "transparent",
          border: active ? 1 : 0,
          borderColor: t.border,
          borderRadius: 6,
          shadow: active ? { x: 0, y: 1, blur: 2, spread: 0, color: "#0D000000" } : undefined,
          hover: { backgroundColor: active ? t.bg : t.sidebarAccent },
        }}
      >
        <View
          style={{
            flexGrow: 1,
            flexShrink: 1,
            height: TAB_H,
            flexDirection: "row",
            alignItems: "center",
            gap: 6,
            paddingLeft: 9,
            paddingRight: 3,
            overflow: "hidden",
          }}
          onClick={() => props.onSelect(tab.id)}
        >
          <View
            style={{
              width: 16,
              height: 16,
              alignItems: "center",
              justifyContent: "center",
              flexShrink: 0,
            }}
          >
            <UiIcon
              name={tab.kind === "table" ? "table" : "file-code"}
              size={13}
              color={active ? t.brand : t.dim}
            />
          </View>
          <Text
            value={tab.title}
            style={{
              color: active ? t.text : t.dim,
              fontSize: 11.5,
              fontWeight: active ? "semibold" : "regular",
              lineHeight: 1.15,
              maxLines: 1,
              flexShrink: 1,
            }}
          />
        </View>
        <View
          style={{
            width: 20,
            height: 20,
            borderRadius: 4,
            alignItems: "center",
            justifyContent: "center",
            flexShrink: 0,
            marginRight: 4,
            hover: { backgroundColor: t.panelAlt },
          }}
          onClick={() => props.onClose(tab.id)}
        >
          <Text value="✕" style={{ color: active ? t.dim : t.faint, fontSize: 9.5 }} />
        </View>
      </View>
    );
  });

  return (
    <View
      style={{
        height: BAR_H,
        flexDirection: "row",
        alignItems: "center",
        gap: 3,
        paddingLeft: 8,
        paddingRight: 8,
        backgroundColor: t.tabBar,
        borderBottom: 1,
        borderColor: t.border,
        flexShrink: 0,
        overflow: "hidden",
      }}
    >
      {tabs}
      <View
        style={{
          width: 26,
          height: 26,
          borderRadius: 5,
          alignItems: "center",
          justifyContent: "center",
          flexShrink: 0,
          marginLeft: 2,
          hover: { backgroundColor: t.sidebarAccent },
        }}
        onClick={props.onAdd}
      >
        <Text value="＋" style={{ color: t.dim, fontSize: 14 }} />
      </View>
      <View style={{ flexGrow: 1 }} />
      <Text
        value={props.tabs.length + " 个脚本"}
        style={{ color: t.faint, fontSize: 10.5, marginRight: 4 }}
      />
      {props.onCloseAll && props.tabs.length > 0 ? (
        <View
          style={{
            width: 24,
            height: 24,
            borderRadius: 5,
            alignItems: "center",
            justifyContent: "center",
            flexShrink: 0,
            hover: { backgroundColor: t.sidebarAccent },
          }}
          onClick={props.onCloseAll}
        >
          <UiIcon name="trash" size={13} color={t.faint} />
        </View>
      ) : null}
    </View>
  );
}
