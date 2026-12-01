/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// The workbench caption: the shadcn `<Menubar>` triggers (文件 / 编辑 /
/// 视图 / 连接 / SQL 编辑器 / 工具 / 帮助) next to the native window buttons
/// and drag strip. The bar carries the app's brand mark, so no separate
/// title bar is needed (DBeaver's menu row doubles as its caption too).
///
/// The bar height is fixed at 38px (the window controls and the toolbar
/// align to it); it is also the overlay catcher's top, which keeps the
/// trigger row hoverable while a menu is open.

import { theme } from "./theme";
import {
  Menubar as UiMenubar,
  MenubarMenu,
  MenuItemDef,
} from "../../../ui/index";

export type MenuEntry = MenuItemDef;
export interface Menu {
  label: string;
  entries: MenuEntry[];
}

const BAR_H = 38;
const MENU_W = 240;

export function MenuBar(props: { menus: Menu[] }) {
  const t = theme();
  const menus: MenubarMenu[] = props.menus.map((menu) => ({
    label: menu.label,
    items: menu.entries,
    width: MENU_W,
  }));
  return (
    <View
      style={{
        height: BAR_H,
        flexDirection: "row",
        alignItems: "center",
        paddingLeft: 8,
        flexShrink: 0,
        backgroundColor: t.bg,
        borderBottom: 1,
        borderColor: t.menuBorder,
      }}
    >
      <UiMenubar
        id="mytable-menubar"
        menus={menus}
        triggerHeight={24}
        catcherTop={BAR_H}
        style={{ height: BAR_H, padding: 0 }}
      />
      {/* The window buttons share the menu row: the drag area between the
          menus and the buttons moves the window (a double press maximizes,
          like a real caption), so there is no separate title bar. */}
      <WindowBar
        height={BAR_H}
        iconColor={t.dim}
        hoverColor={t.hover}
        idleHoverIcon={t.text}
        closeHoverColor={t.danger}
        style={{ flexGrow: 1 }}
      />
    </View>
  );
}
