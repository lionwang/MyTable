/// <reference path="../zsx/ts/zsx.d.ts" />
///
/// The overlay host: the no-portal portal. Anchored popovers / selects /
/// dropdowns / tooltips register a panel renderer per id; the host (rendered
/// last by the app, outside any clipping ancestor) draws the open panels.
/// Panels position themselves with zui's `anchor` style against a named
/// trigger rect.

import { theme } from "./theme";

/// id -> latest panel renderer. Re-registered on every render of the owning
/// component, so the host always draws the newest closure (and subscribes to
/// the signals it reads).
const renderers: { [id: string]: (() => VNode) | null } = {};
/// Whether an open panel needs the full-screen outside-click catcher. Hover
/// panels (tooltips / hover cards) don't: their layer stays zero-sized so
/// clicks reach the content and the trigger underneath.
const catchers: { [id: string]: boolean } = {};
/// The y where a panel's outside-click catcher starts (0 = the whole
/// window). A menubar whose trigger row must stay hoverable passes its bar
/// height, so the catcher covers everything below the trigger row and the
/// headers can still switch menus on hover.
const catcherTops: { [id: string]: number } = {};

/// The ids whose panels are open, in paint order.
export const openPanels = signal<string[]>([]);

export function registerPanel(id: string, render: () => VNode) {
  renderers[id] = render;
}

export function openPanel(id: string, catcher?: boolean, catcherTop?: number) {
  catchers[id] = catcher !== false;
  catcherTops[id] = catcherTop || 0;
  const current = openPanels();
  if (current.indexOf(id) >= 0) return;
  openPanels.set(current.concat([id]));
}

export function closePanel(id: string) {
  const current = openPanels();
  // Menus call closePanel for every *candidate* submenu on each row hover.
  // Setting the signal unconditionally would schedule a full app re-render
  // for ids that were never open - the context menu then feels seconds
  // behind the pointer. Only a genuinely open panel touches the signal.
  if (current.indexOf(id) < 0) return;
  const next = current.filter((x) => x !== id);
  openPanels.set(next);
  renderers[id] = null;
  delete catchers[id];
  delete catcherTops[id];
}

export function closeAllPanels() {
  for (const id in renderers) renderers[id] = null;
  for (const id in catchers) delete catchers[id];
  for (const id in catcherTops) delete catcherTops[id];
  if (openPanels().length > 0) openPanels.set([]);
}

export function overlayOpen(id: string): boolean {
  return openPanels().indexOf(id) >= 0;
}

/// Anchor key convention: a trigger publishes `<id>-trigger`; panels point
/// at the same key.
export function anchorKey(id: string): string {
  return id + "-trigger";
}

/// Render the open overlay panels. Put it as the **last** child of the app
/// root (the window-sized box) so panels paint above everything and are not
/// clipped by a scroll container.
export function OverlayHost() {
  const ids = openPanels();
  if (ids.length === 0) return <View style={{ flexGrow: 0 }} />;
  const t = theme();
  let hasCatcher = false;
  let catcherTop: number = 0;
  let sawCatcherTop = false;
  for (let i = 0; i < ids.length; i++) {
    if (catchers[ids[i]] !== false) {
      hasCatcher = true;
      const top = catcherTops[ids[i]] || 0;
      if (!sawCatcherTop || top < catcherTop) {
        catcherTop = top;
        sawCatcherTop = true;
      }
    }
  }
  const panels: VNode[] = [];
  for (let i = 0; i < ids.length; i++) {
    const render = renderers[ids[i]];
    if (!render) continue;
    const node = render();
    if (node) panels.push(node);
  }
  // The layer spans the window for measurement (auto-sized panels see the
  // window width) but is pointer-transparent itself: clicks outside the
  // panels fall through to the app content unless a click-menu is open,
  // in which case the catcher child handles them. Hover panels therefore
  // never block their own trigger.
  const layer: Style = {
    position: "absolute",
    left: 0,
    top: 0,
    right: 0,
    bottom: 0,
    pointerEvents: false,
  };
  return (
    <View style={layer}>
      {hasCatcher ? (
        <View
          style={{ position: "absolute", left: 0, top: catcherTop, right: 0, bottom: 0, pointerEvents: true }}
          onClick={() => closeAllPanels()}
        />
      ) : null}
      {panels}
    </View>
  );
}
