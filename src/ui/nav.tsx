/// <reference path="../zsx/ts/zsx.d.ts" />
///
/// Navigation components: Tabs, Accordion, Collapsible, Breadcrumb,
/// Pagination, Command, DropdownMenu, ContextMenu, Menubar,
/// NavigationMenu and a generic Sidebar. Menus use the overlay host so
/// they escape scrolling/clipping ancestors.

import { theme } from "./theme";
import { cn, stateFor } from "./utils";
import { Icon, IconName } from "./icons";
import { anchorKey, closeAllPanels, closePanel, openPanel, openPanels, overlayOpen, registerPanel } from "./overlay_host";

export interface TabItem {
  value: string;
  label: string;
  content?: Child[];
}

export function Tabs(props: {
  id?: string;
  value?: string;
  onValueChange?: (value: string) => void;
  items: TabItem[];
  style?: Style;
}) {
  const t = theme();
  const stored = props.id ? stateFor(props.id, props.value !== undefined ? props.value : props.items[0] ? props.items[0].value : "") : null;
  const value = props.value !== undefined ? props.value : stored ? stored() : "";
  const triggers = props.items.map((item) => {
    const active = item.value === value;
    return (
      <View
        key={item.value}
        onClick={() => {
          if (props.onValueChange) props.onValueChange(item.value);
          else if (stored) stored.set(item.value);
        }}
        style={{
          height: 34,
          padding: { left: 12, right: 12 },
          justifyContent: "center",
          alignItems: "center",
          flexShrink: 0,
          borderBottom: 2,
          borderColor: active ? t.foreground : "transparent",
          color: active ? t.foreground : t.mutedForeground,
          fontSize: 14,
          fontWeight: active ? "medium" : "regular",
          hover: { color: t.foreground },
        }}
      >
        <Text value={item.label} />
      </View>
    );
  });
  let content: Child[] = [];
  for (let i = 0; i < props.items.length; i++) {
    if (props.items[i].value === value) content = props.items[i].content || [];
  }
  return (
    <View style={cn({ flexDirection: "column", gap: 12, flexShrink: 0 }, props.style)}>
      <View style={{ flexDirection: "row", gap: 2, borderBottom: 1, borderColor: t.border, flexShrink: 0 }}>{triggers}</View>
      <View style={{ flexDirection: "column", gap: 10 }}>{content}</View>
    </View>
  );
}

export interface AccordionItem {
  value: string;
  title: string;
  content?: Child[];
}

export function Accordion(props: {
  id?: string;
  type?: "single" | "multiple";
  value?: string | string[];
  onValueChange?: (value: string | string[]) => void;
  items: AccordionItem[];
  style?: Style;
}) {
  const t = theme();
  const type = props.type || "single";
  const stored = props.id ? stateFor<any>(props.id, props.value !== undefined ? props.value : type === "single" ? "" : []) : null;
  const value = props.value !== undefined ? props.value : stored ? stored() : "";
  const isOpen = (v: string) => (type === "single" ? value === v : Array.isArray(value) && value.indexOf(v) >= 0);
  const toggle = (v: string) => {
    let next: string | string[];
    if (type === "single") next = value === v ? "" : v;
    else {
      const arr: string[] = Array.isArray(value) ? value.slice() : [];
      const at = arr.indexOf(v);
      if (at >= 0) arr.splice(at, 1);
      else arr.push(v);
      next = arr;
    }
    if (props.onValueChange) props.onValueChange(next);
    else if (stored) stored.set(next);
  };
  const rows = props.items.map((item) => {
    const open = isOpen(item.value);
    return (
      <View key={item.value} style={{ borderBottom: 1, borderColor: t.border, flexDirection: "column" }}>
        <View
          onClick={() => toggle(item.value)}
          hover={{ backgroundColor: t.accent }}
          style={{
            height: 40,
            padding: { left: 4, right: 4 },
            flexDirection: "row",
            alignItems: "center",
            gap: 8,
            flexShrink: 0,
            color: t.foreground,
            fontSize: 14,
            fontWeight: "medium",
          }}
        >
          <Text value={item.title} style={{ flexGrow: 1 }} />
          <Icon name={open ? "chevron-up" : "chevron-down"} size={15} color={t.mutedForeground} />
        </View>
        {open ? (
          <View style={{ padding: { left: 4, right: 4, bottom: 12 }, color: t.mutedForeground, fontSize: 13.5, lineHeight: 1.5 }}>
            {item.content || []}
          </View>
        ) : null}
      </View>
    );
  });
  return <View style={cn({ flexDirection: "column", flexShrink: 0 }, props.style)}>{rows}</View>;
}

export function Collapsible(props: {
  id?: string;
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  trigger: string;
  children?: Child[];
  style?: Style;
}) {
  const t = theme();
  const stored = props.id ? stateFor(props.id, !!props.open) : null;
  const open = props.open !== undefined ? props.open : stored ? stored() : false;
  const toggle = () => {
    const next = !open;
    if (props.onOpenChange) props.onOpenChange(next);
    else if (stored) stored.set(next);
  };
  return (
    <View style={cn({ flexDirection: "column", gap: 8, flexShrink: 0 }, props.style)}>
      <View
        onClick={toggle}
        style={{
          height: 32,
          padding: { left: 8, right: 8 },
          flexDirection: "row",
          alignItems: "center",
          gap: 6,
          borderRadius: 6,
          color: t.foreground,
          fontSize: 13.5,
          fontWeight: "medium",
          hover: { backgroundColor: t.accent },
        }}
      >
        <Icon name={open ? "chevron-down" : "chevron-right"} size={14} color={t.mutedForeground} />
        <Text value={props.trigger} />
      </View>
      {open ? <View style={{ padding: { left: 8 }, flexDirection: "column", gap: 8 }}>{props.children || []}</View> : null}
    </View>
  );
}

export function Breadcrumb(props: { items: { label: string; onClick?: () => void }[]; style?: Style }) {
  const t = theme();
  const parts: Child[] = [];
  for (let i = 0; i < props.items.length; i++) {
    if (i > 0) {
      parts.push(<View key={"bc-sep-" + i} style={{ padding: { left: 6, right: 6 } }}><Icon name="chevron-right" size={14} color={t.mutedForeground} /></View>);
    }
    const last = i === props.items.length - 1;
    parts.push(
      <View
        key={"bc-" + i}
        onClick={last ? undefined : props.items[i].onClick}
        style={{ flexDirection: "row", alignItems: "center", color: last ? t.foreground : t.mutedForeground, fontSize: 13.5, hover: last ? undefined : { color: t.foreground } }}
      >
        <Text value={props.items[i].label} />
      </View>,
    );
  }
  return <View style={cn({ flexDirection: "row", alignItems: "center", flexShrink: 0 }, props.style)}>{parts}</View>;
}

export function Pagination(props: {
  page: number;
  pageCount: number;
  onPageChange: (page: number) => void;
  style?: Style;
}) {
  const t = theme();
  const buttons: VNode[] = [];
  const mk = (key: string, label: string, target: number, active: boolean, disabled: boolean) => (
    <View
      key={key}
      onClick={() => {
        if (!disabled && target >= 1 && target <= props.pageCount) props.onPageChange(target);
      }}
      style={{
        minWidth: 32,
        height: 32,
        padding: { left: 8, right: 8 },
        borderRadius: 6,
        flexDirection: "row",
        alignItems: "center",
        justifyContent: "center",
        border: 1,
        borderColor: active ? t.primary : t.input,
        backgroundColor: active ? t.primary : "transparent",
        color: active ? t.primaryForeground : disabled ? t.mutedForeground : t.foreground,
        fontSize: 13,
        fontWeight: active ? "medium" : "regular",
        opacity: disabled ? 0.5 : 1,
        hover: active || disabled ? undefined : { backgroundColor: t.accent },
      }}
    >
      <Text value={label} />
    </View>
  );
  buttons.push(mk("prev", "上一页", props.page - 1, false, props.page <= 1));
  const start = Math.max(1, Math.min(props.page - 1, props.pageCount - 2));
  const end = Math.min(props.pageCount, start + 2);
  for (let p = start; p <= end; p++) buttons.push(mk("p" + p, String(p), p, p === props.page, false));
  buttons.push(mk("next", "下一页", props.page + 1, false, props.page >= props.pageCount));
  return <View style={cn({ flexDirection: "row", alignItems: "center", gap: 6, flexShrink: 0 }, props.style)}>{buttons}</View>;
}

export interface CommandItem {
  value: string;
  label: string;
  group?: string;
  icon?: IconName;
  onSelect?: () => void;
}

export function Command(props: {
  id: string;
  items: CommandItem[];
  placeholder?: string;
  onSelect?: (value: string) => void;
  width?: number;
  style?: Style;
}) {
  const t = theme();
  const query = stateFor(props.id + "-q", "");
  const needle = query().toLowerCase();
  const filtered = props.items.filter((i) => needle.length === 0 || i.label.toLowerCase().indexOf(needle) >= 0);
  const groups: string[] = [];
  for (let i = 0; i < filtered.length; i++) {
    const g = filtered[i].group || "";
    if (groups.indexOf(g) < 0) groups.push(g);
  }
  const sections = groups.map((g) => {
    const rows = filtered
      .filter((i) => (i.group || "") === g)
      .map((i) => (
        <View
          key={i.value}
          onClick={() => {
            if (props.onSelect) props.onSelect(i.value);
            if (i.onSelect) i.onSelect();
          }}
          style={{
            height: 32,
            padding: { left: 8, right: 8 },
            borderRadius: 5,
            flexDirection: "row",
            alignItems: "center",
            gap: 8,
            flexShrink: 0,
            color: t.foreground,
            fontSize: 13.5,
            hover: { backgroundColor: t.accent, color: t.accentForeground },
          }}
        >
          {i.icon ? <Icon name={i.icon} size={15} color={t.mutedForeground} /> : null}
          <Text value={i.label} />
        </View>
      ));
    return (
      <View key={"g-" + g} style={{ flexDirection: "column", gap: 2 }}>
        {g.length > 0 ? <Text value={g} style={{ color: t.mutedForeground, fontSize: 11, fontWeight: "medium", padding: { left: 8, top: 6, bottom: 2 } }} /> : null}
        {rows}
      </View>
    );
  });
  return (
    <View
      style={cn(
        {
          width: props.width || 320,
          borderRadius: 8,
          border: 1,
          borderColor: t.border,
          backgroundColor: t.popover,
          color: t.popoverForeground,
          shadow: t.shadowMd,
          padding: 6,
          flexDirection: "column",
          gap: 4,
          flexShrink: 0,
        },
        props.style,
      )}
    >
      <View style={{ flexDirection: "row", alignItems: "center", gap: 6, padding: { left: 6, right: 6 } }}>
        <Icon name="search" size={15} color={t.mutedForeground} />
        {h("Input", {
          key: props.id + "-search",
          value: query(),
          placeholder: props.placeholder || "输入命令或搜索…",
          onInput: (text: string) => query.set(text),
          style: { flexGrow: 1, height: 30, backgroundColor: "transparent", color: t.foreground, fontSize: 13, padding: 0, border: 0 },
        })}
      </View>
      <View style={{ height: 1, backgroundColor: t.border }} />
      {filtered.length > 0 ? sections : <Text value="没有匹配项" style={{ color: t.mutedForeground, fontSize: 12.5, padding: 8 }} />}
    </View>
  );
}

// --- menus ----------------------------------------------------------------

export interface MenuItemDef {
  label?: string;
  icon?: IconName;
  iconColor?: string;
  shortcut?: string;
  disabled?: boolean;
  separator?: boolean;
  checked?: boolean;
  /// Paint the label/icon/chevron in the danger color (delete, drop ...).
  danger?: boolean;
  /// A nested flyout (opened by hovering or clicking this row), e.g. the
  /// 连接 group under 文件.
  children?: MenuItemDef[];
  onClick?: () => void;
}

interface MenuListProps {
  id: string;
  items: MenuItemDef[];
  width?: number;
  /// Where the panel opens relative to its anchor: below a trigger row or
  /// to the right of a submenu row.
  side?: "bottom" | "right";
  /// The y where the outside-click catcher starts (the menubar bar height),
  /// so the menubar triggers stay hoverable while a menu is open.
  catcherTop?: number;
  /// The window-logical point a context menu opened at: the panel's
  /// top-left corner. Unset for anchored menus (triggers / submenus).
  at?: { x: number; y: number };
  /// Which edge of the trigger the panel lines up with.
  align?: "start" | "center" | "end";
  /// Compact menus (the SQL editor's long context menu) pass 26.
  rowHeight?: number;
}

/// Close the submenu panels owned by `parentId`, optionally keeping one.
function closeSubmenus(parentId: string, items: MenuItemDef[], keepId?: string) {
  for (let i = 0; i < items.length; i++) {
    if (!items[i].children || (items[i].children || []).length === 0) continue;
    const id = parentId + "-s" + i;
    if (keepId !== id) closePanel(id);
  }
}

export function MenuList(props: MenuListProps) {
  const t = theme();
  const subWidth = Math.max(180, (props.width || 200) - 20);
  const rows = props.items.map((item, i) => {
    if (item.separator) {
      return (
        <View
          key={props.id + "-sep-" + i}
          style={{
            height: 1,
            backgroundColor: t.border,
            flexShrink: 0,
            margin: { top: 3, bottom: 3 },
          }}
        />
      );
    }
    const hasChildren = item.children !== undefined && item.children.length > 0;
    const childId = props.id + "-s" + i;
    // Danger rows (delete / drop) paint their label, icon and chevron red.
    const danger =
      item.danger === true ||
      (item.iconColor !== undefined && item.iconColor === t.danger);
    if (hasChildren) {
      registerPanel(childId, () =>
        overlayOpen(childId) ? (
          <MenuList
            id={childId}
            items={item.children || []}
            width={subWidth}
            side="right"
            catcherTop={props.catcherTop}
            rowHeight={props.rowHeight}
          />
        ) : null,
      );
    }
    const open = hasChildren ? overlayOpen(childId) : false;
    return (
      <View
        key={props.id + "-item-" + i}
        style={{
          height: props.rowHeight || 26,
          padding: { left: 6, right: 6 },
          borderRadius: 4,
          flexDirection: "row",
          alignItems: "center",
          gap: 6,
          flexShrink: 0,
          // The row is the flyout's anchor when it has children.
          anchorKey: hasChildren ? anchorKey(childId) : undefined,
          color: danger ? t.danger : item.disabled ? t.mutedForeground : t.foreground,
          fontSize: 12,
          opacity: item.disabled ? 0.55 : 1,
          backgroundColor: open ? t.accent : "transparent",
          hover: item.disabled ? undefined : { backgroundColor: t.accent, color: t.accentForeground },
        }}
        onMouseEnter={
          item.disabled
            ? undefined
            : () => {
                if (hasChildren) {
                  closeSubmenus(props.id, props.items, childId);
                  openPanel(childId, true, props.catcherTop || 0);
                } else {
                  closeSubmenus(props.id, props.items);
                }
              }
        }
        onClick={
          item.disabled
            ? undefined
            : () => {
                if (hasChildren) {
                  closeSubmenus(props.id, props.items, childId);
                  openPanel(childId, true, props.catcherTop || 0);
                  return;
                }
                closeAllPanels();
                if (item.onClick) item.onClick();
              }
        }
      >
        <View style={{ width: 14, alignItems: "center", justifyContent: "center", flexShrink: 0 }}>
          {item.icon ? <Icon name={item.icon} size={13} color={danger ? t.danger : item.iconColor || t.mutedForeground} /> : null}
        </View>
        <Text value={item.label || ""} style={{ flexGrow: 1, maxLines: 1 }} />
        {item.shortcut ? (
          <View style={{ flexDirection: "row", alignItems: "center", gap: 3, flexShrink: 0 }}>
            {item.shortcut.split("+").map((key, k) => (
              <Text
                key={props.id + "-key-" + i + "-" + k}
                value={key}
                style={{ color: danger ? t.danger : t.mutedForeground, fontSize: 10, maxLines: 1 }}
              />
            ))}
          </View>
        ) : null}
        {hasChildren ? (
          <Icon name="chevron-right" size={12} color={danger ? t.danger : t.mutedForeground} />
        ) : item.checked ? (
          <Icon name="check" size={13} color={t.foreground} />
        ) : null}
      </View>
    );
  });
  // An anchored panel hangs off its trigger; a context menu is pinned to
  // the pointer (the OverlayHost layer spans the window, so its absolute
  // left/top are window coordinates).
  const placement: Style = props.at
    ? { position: "absolute", left: props.at.x, top: props.at.y }
    : {
        position: "absolute",
        anchor: anchorKey(props.id),
        anchorSide: props.side || "bottom",
        anchorAlign: props.align || "start",
        anchorOffset: props.side === "right" ? 2 : 4,
      };
  return (
    <View
      style={{
        ...placement,
        minWidth: props.width || 200,
        padding: 3,
        borderRadius: 5,
        border: 1,
        borderColor: t.border,
        backgroundColor: t.popover,
        color: t.popoverForeground,
        shadow: t.shadowMd,
        flexDirection: "column",
        gap: 0,
        flexShrink: 0,
      }}
    >
      {rows}
    </View>
  );
}

/// A floating menu panel placed at window-logical coordinates (`at`) or
/// anchored to a trigger. The app's tree context menu uses it: the panel is
/// registered with the overlay host, so the shared outside-click catcher
/// and the nested flyouts work exactly like the menubar dropdowns.
export interface MenuPanelProps {
  id: string;
  items: MenuItemDef[];
  width?: number;
  side?: "bottom" | "right";
  catcherTop?: number;
  at?: { x: number; y: number };
  align?: "start" | "center" | "end";
  rowHeight?: number;
}

export function MenuPanel(props: MenuPanelProps) {
  return MenuList(props);
}

export function DropdownMenu(props: {
  id: string;
  label: string;
  items: MenuItemDef[];
  width?: number;
  style?: Style;
  /** An optional leading icon (source pickers, SQL menus). */
  icon?: IconName;
  iconColor?: string;
  /** Compact toolbar triggers pass their own height / border recipe. */
  triggerStyle?: Style;
  /** Hide the trailing chevron (icon-only triggers). */
  chevron?: boolean;
  align?: "start" | "center" | "end";
}) {
  const t = theme();
  const key = anchorKey(props.id);
  registerPanel(props.id, () => (overlayOpen(props.id) ? <MenuList id={props.id} items={props.items} width={props.width} align={props.align} /> : null));
  return (
    <View style={cn({ position: "relative", flexDirection: "column", flexShrink: 0 }, props.style)}>
      <View
        onClick={() => {
          if (overlayOpen(props.id)) {
            closePanel(props.id);
          } else {
            closeAllPanels();
            openPanel(props.id);
          }
        }}
        style={cn(
          {
            anchorKey: key,
            height: 34,
            padding: { left: 10, right: 10 },
            borderRadius: 6,
            flexDirection: "row",
            alignItems: "center",
            gap: 6,
            flexShrink: 0,
            color: t.foreground,
            fontSize: 13.5,
            fontWeight: "medium",
            hover: { backgroundColor: t.accent, color: t.accentForeground },
          },
          props.triggerStyle,
        )}
      >
        {props.icon ? <Icon name={props.icon} size={14} color={props.iconColor || t.mutedForeground} /> : null}
        <Text value={props.label} style={{ maxLines: 1 }} />
        {props.chevron === false ? null : <Icon name="chevron-down" size={13} color={t.mutedForeground} />}
      </View>
    </View>
  );
}

export function ContextMenu(props: {
  id: string;
  items: MenuItemDef[];
  width?: number;
  rowHeight?: number;
  style?: Style;
  children?: Child[];
}) {
  const t = theme();
  // The right-press coordinates (window-logical, from the native event):
  // the panel opens with its top-left corner right at the click point.
  const at = stateFor(props.id + ":at", { x: 0, y: 0 });
  registerPanel(
    props.id,
    () =>
      overlayOpen(props.id) ? (
        <MenuList
          id={props.id}
          items={props.items}
          width={props.width}
          rowHeight={props.rowHeight}
          at={at()}
        />
      ) : null,
  );
  return (
    <View
      onContextMenu={(x: number, y: number) => {
        at.set({ x: x, y: y });
        closeAllPanels();
        openPanel(props.id);
      }}
      style={cn({ anchorKey: anchorKey(props.id), flexDirection: "column" }, props.style)}
    >
      {props.children || []}
    </View>
  );
}

export interface MenubarMenu {
  label: string;
  items: MenuItemDef[];
  /// The dropdown panel width (defaults to 200).
  width?: number;
}

/// A shadcn-style menubar: plain trigger labels in a row, each opening a
/// popover menu through the overlay host. Once a menu is open, hovering
/// another trigger switches to it (the Radix menubar behavior); outside
/// clicks close everything. Set `catcherTop` to the host bar's height so
/// the trigger row itself remains hoverable/clickable while a menu is open.
export function Menubar(props: {
  id: string;
  menus: MenubarMenu[];
  style?: Style;
  triggerHeight?: number;
  catcherTop?: number;
}) {
  const t = theme();
  const openIds = openPanels();
  let openIndex = -1;
  for (let i = 0; i < props.menus.length; i++) {
    if (openIds.indexOf(props.id + "-m" + i) >= 0) {
      openIndex = i;
      break;
    }
  }
  const armed = openIndex >= 0;
  const triggerHeight = props.triggerHeight || 24;
  const triggers = props.menus.map((menu, i) => {
    const id = props.id + "-m" + i;
    const open = openIndex === i;
    // Re-register every render so the host always renders the latest item
    // closures (sources / theme state may change while a menu is open).
    registerPanel(id, () =>
      overlayOpen(id) ? (
        <MenuList id={id} items={menu.items} width={menu.width} catcherTop={props.catcherTop} />
      ) : null,
    );
    return (
      <View
        key={id}
        style={{
          anchorKey: anchorKey(id),
          height: triggerHeight,
          padding: { left: 10, right: 10 },
          borderRadius: 6,
          flexDirection: "row",
          alignItems: "center",
          flexShrink: 0,
          backgroundColor: open ? t.accent : "transparent",
          color: open ? t.accentForeground : t.foreground,
          fontSize: 13,
          fontWeight: "medium",
        }}
        hover={armed ? { backgroundColor: t.accent, color: t.accentForeground } : undefined}
        onMouseEnter={() => {
          // Hovering the bar while a menu is open switches the dropdown;
          // while closed the bar ignores hover, like a native menubar.
          if (!armed || openIndex === i) return;
          closeAllPanels();
          openPanel(id, true, props.catcherTop || 0);
        }}
        onClick={() => {
          const wasOpen = openIndex === i;
          closeAllPanels();
          if (!wasOpen) openPanel(id, true, props.catcherTop || 0);
        }}
      >
        <Text value={menu.label} />
      </View>
    );
  });
  return (
    <View style={cn({ flexDirection: "row", alignItems: "center", gap: 2, flexShrink: 0 }, props.style)}>
      {triggers}
    </View>
  );
}

export function NavigationMenu(props: { items: { label: string; onClick?: () => void }[]; style?: Style }) {
  const t = theme();
  const links = props.items.map((item, i) => (
    <View
      key={"nav-" + i}
      onClick={item.onClick}
      style={{
        height: 34,
        padding: { left: 10, right: 10 },
        borderRadius: 6,
        alignItems: "center",
        justifyContent: "center",
        color: t.foreground,
        fontSize: 13.5,
        fontWeight: "medium",
        hover: { backgroundColor: t.accent, color: t.accentForeground },
      }}
    >
      <Text value={item.label} />
    </View>
  ));
  return <View style={cn({ flexDirection: "row", alignItems: "center", gap: 2, flexShrink: 0 }, props.style)}>{links}</View>;
}

export function Sidebar(props: { width?: number; header?: Child[]; footer?: Child[]; children?: Child[]; style?: Style }) {
  const t = theme();
  return (
    <View
      style={cn(
        {
          width: props.width || 240,
          flexDirection: "column",
          backgroundColor: t.card,
          border: { right: 1 },
          borderColor: t.border,
          flexShrink: 0,
        },
        props.style,
      )}
    >
      {props.header && props.header.length > 0 ? (
        <View style={{ padding: { left: 12, right: 12, top: 12, bottom: 8 }, flexDirection: "column", gap: 6 }}>{props.header}</View>
      ) : null}
      <View style={{ flexGrow: 1, flexDirection: "column", overflow: "hidden" }}>{props.children || []}</View>
      {props.footer && props.footer.length > 0 ? (
        <View style={{ borderTop: 1, borderColor: t.border, padding: { left: 12, right: 12, top: 8, bottom: 8 } }}>{props.footer}</View>
      ) : null}
    </View>
  );
}
