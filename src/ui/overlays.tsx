/// <reference path="../zsx/ts/zsx.d.ts" />
///
/// Overlay components. Dialogs / sheets render inline as full-window layers
/// (put them at the app root, after the content). Popovers / tooltips /
/// hover cards use the overlay host + zui anchor positioning, so they can
/// float over the whole window.

import { theme } from "./theme";
import { cn, stateFor } from "./utils";
import { Icon } from "./icons";
import { anchorKey, closePanel, openPanel, overlayOpen, registerPanel } from "./overlay_host";

export function DialogHeader(props: { children?: Child[] }) {
  return <View style={{ flexDirection: "column", gap: 4 }}>{props.children || []}</View>;
}

export function DialogTitle(props: { children?: Child[] }) {
  const t = theme();
  return <View style={{ color: t.foreground, fontSize: 17, fontWeight: "semibold" }}>{props.children || []}</View>;
}

export function DialogDescription(props: { children?: Child[] }) {
  const t = theme();
  return <View style={{ color: t.mutedForeground, fontSize: 13.5, lineHeight: 1.5 }}>{props.children || []}</View>;
}

export function DialogFooter(props: { children?: Child[] }) {
  return <View style={{ flexDirection: "row", justifyContent: "flex-end", gap: 8, paddingTop: 6 }}>{props.children || []}</View>;
}

export function DialogCloseButton(props: { onClick?: () => void }) {
  const t = theme();
  return (
    <View
      onClick={props.onClick}
      style={{
        width: 28,
        height: 28,
        borderRadius: 6,
        alignItems: "center",
        justifyContent: "center",
        flexShrink: 0,
        hover: { backgroundColor: t.accent },
      }}
    >
      <Icon name="x" size={16} color={t.mutedForeground} />
    </View>
  );
}

export function Dialog(props: {
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  width?: number;
  closable?: boolean;
  children?: Child[];
  style?: Style;
}) {
  if (!props.open) return <View style={{ flexGrow: 0 }} />;
  const t = theme();
  const close = () => {
    if (props.onOpenChange) props.onOpenChange(false);
  };
  return (
    <View
      style={{
        position: "absolute",
        left: 0,
        top: 0,
        right: 0,
        bottom: 0,
        alignItems: "center",
        justifyContent: "center",
      }}
    >
      <View
        style={{ position: "absolute", left: 0, top: 0, right: 0, bottom: 0, backgroundColor: t.scrim }}
        onClick={props.closable === false ? undefined : close}
      />
      <View
        style={cn(
          {
            width: props.width || 480,
            maxWidth: props.width || 480,
            maxHeight: 640,
            overflow: "hidden",
            backgroundColor: t.card,
            color: t.cardForeground,
            border: 1,
            borderColor: t.border,
            borderRadius: 10,
            shadow: t.shadowLg,
            padding: 24,
            flexDirection: "column",
            gap: 14,
            flexShrink: 0,
          },
          props.style,
        )}
      >
        {props.closable === false ? null : (
          <View style={{ position: "absolute", right: 12, top: 12 }}>
            <DialogCloseButton onClick={close} />
          </View>
        )}
        {props.children || []}
      </View>
    </View>
  );
}

export function AlertDialog(props: {
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  title: string;
  description?: string;
  confirmLabel?: string;
  cancelLabel?: string;
  destructive?: boolean;
  onConfirm?: () => void;
}) {
  const t = theme();
  return (
    <Dialog open={props.open} onOpenChange={props.onOpenChange} width={420}>
      <DialogHeader>
        <DialogTitle>{props.title}</DialogTitle>
        {props.description ? <DialogDescription>{props.description}</DialogDescription> : null}
      </DialogHeader>
      <DialogFooter>
        <View
          onClick={() => props.onOpenChange && props.onOpenChange(false)}
          hover={{ backgroundColor: t.accent }}
          style={{
            height: 34,
            padding: { left: 14, right: 14 },
            borderRadius: 6,
            border: 1,
            borderColor: t.input,
            alignItems: "center",
            justifyContent: "center",
            color: t.foreground,
            fontSize: 13.5,
            fontWeight: "medium",
          }}
        >
          <Text value={props.cancelLabel || "取消"} />
        </View>
        <View
          onClick={() => {
            if (props.onConfirm) props.onConfirm();
            if (props.onOpenChange) props.onOpenChange(false);
          }}
          hover={{ opacity: 0.9 }}
          style={{
            height: 34,
            padding: { left: 14, right: 14 },
            borderRadius: 6,
            backgroundColor: props.destructive ? t.destructive : t.primary,
            color: props.destructive ? t.destructiveForeground : t.primaryForeground,
            alignItems: "center",
            justifyContent: "center",
            fontSize: 13.5,
            fontWeight: "medium",
          }}
        >
          <Text value={props.confirmLabel || "确定"} />
        </View>
      </DialogFooter>
    </Dialog>
  );
}

export function Sheet(props: {
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  side?: "left" | "right" | "top" | "bottom";
  size?: number;
  children?: Child[];
}) {
  if (!props.open) return <View style={{ flexGrow: 0 }} />;
  const t = theme();
  const side = props.side || "right";
  const size = props.size || 360;
  const close = () => {
    if (props.onOpenChange) props.onOpenChange(false);
  };
  let panel: Style = {
    backgroundColor: t.card,
    color: t.cardForeground,
    border: 1,
    borderColor: t.border,
    shadow: t.shadowLg,
    padding: 20,
    flexDirection: "column",
    gap: 14,
  };
  if (side === "right") panel = cn(panel, { position: "absolute", right: 0, top: 0, bottom: 0, width: size });
  else if (side === "left") panel = cn(panel, { position: "absolute", left: 0, top: 0, bottom: 0, width: size });
  else if (side === "bottom") panel = cn(panel, { position: "absolute", left: 0, right: 0, bottom: 0, height: size });
  else panel = cn(panel, { position: "absolute", left: 0, right: 0, top: 0, height: size });
  return (
    <View style={{ position: "absolute", left: 0, top: 0, right: 0, bottom: 0 }}>
      <View style={{ position: "absolute", left: 0, top: 0, right: 0, bottom: 0, backgroundColor: t.scrim }} onClick={close} />
      <View style={panel}>
        <View style={{ flexDirection: "row", alignItems: "center" }}>
          <View style={{ flexGrow: 1 }} />
          <DialogCloseButton onClick={close} />
        </View>
        {props.children || []}
      </View>
    </View>
  );
}

export function Drawer(props: {
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  height?: number;
  children?: Child[];
}) {
  return <Sheet open={props.open} onOpenChange={props.onOpenChange} side="bottom" size={props.height || 280}>{props.children}</Sheet>;
}

// --- anchored overlays ----------------------------------------------------

export function Popover(props: {
  id: string;
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  trigger: Child;
  children?: Child[];
  side?: "top" | "bottom" | "left" | "right";
  align?: "start" | "center" | "end";
  width?: number;
}) {
  const t = theme();
  const key = anchorKey(props.id);
  const stored = stateFor(props.id + "-open", false);
  const isOpen = () => overlayOpen(props.id);
  registerPanel(props.id, () => {
    if (!isOpen()) return null;
    return (
      <View
        style={{
          position: "absolute",
          anchor: key,
          anchorSide: props.side || "bottom",
          anchorAlign: props.align || "start",
          anchorOffset: 6,
          width: props.width,
          minWidth: props.width ? undefined : 220,
          padding: 12,
          borderRadius: 8,
          border: 1,
          borderColor: t.border,
          backgroundColor: t.popover,
          color: t.popoverForeground,
          shadow: t.shadowMd,
          flexDirection: "column",
          gap: 8,
          flexShrink: 0,
        }}
      >
        {props.children || []}
      </View>
    );
  });
  const toggle = () => {
    if (props.open !== undefined) {
      if (props.onOpenChange) props.onOpenChange(!props.open);
      if (!props.open) openPanel(props.id);
      else closePanel(props.id);
      return;
    }
    if (isOpen()) {
      closePanel(props.id);
      stored.set(false);
    } else {
      openPanel(props.id);
      stored.set(true);
    }
  };
  return (
    <View style={{ flexDirection: "column", flexShrink: 0 }}>
      <View onClick={toggle} style={{ anchorKey: key, flexDirection: "row", alignItems: "center" }}>
        {props.trigger}
      </View>
    </View>
  );
}

export function Tooltip(props: {
  id: string;
  content: string;
  side?: "top" | "bottom" | "left" | "right";
  align?: "start" | "center" | "end";
  children?: Child[];
}) {
  const t = theme();
  const key = anchorKey(props.id);
  registerPanel(props.id, () => {
    if (!overlayOpen(props.id)) return null;
    return (
      <View
        style={{
          position: "absolute",
          anchor: key,
          anchorSide: props.side || "top",
          anchorAlign: props.align || "center",
          // shadcn's `sideOffset` (4): a hair off the trigger.
          anchorOffset: 4,
          // shadcn tooltip: `px-3 py-1.5 text-xs rounded-md shadow-md`,
          // inverted `bg-foreground text-background`.
          padding: { left: 12, right: 12, top: 6, bottom: 6 },
          borderRadius: 6,
          maxWidth: 320,
          backgroundColor: t.foreground,
          color: t.background,
          fontSize: 12,
          lineHeight: 1.35,
          shadow: t.shadowMd,
          // shadcn sets `pointer-events: none` on the popup: hovering the
          // tip itself must not steal the trigger's hover.
          pointerEvents: false,
          flexShrink: 0,
        }}
      >
        <Text value={props.content} />
      </View>
    );
  });
  return (
    <View
      onMouseEnter={() => openPanel(props.id, false)}
      onMouseLeave={() => closePanel(props.id)}
      style={{ anchorKey: key, flexDirection: "row", alignItems: "center", flexShrink: 0 }}
    >
      {props.children || []}
    </View>
  );
}

export function HoverCard(props: {
  id: string;
  width?: number;
  side?: "top" | "bottom" | "left" | "right";
  children?: Child[];
  content?: Child[];
}) {
  const t = theme();
  const key = anchorKey(props.id);
  registerPanel(props.id, () => {
    if (!overlayOpen(props.id)) return null;
    return (
      <View
        style={{
          position: "absolute",
          anchor: key,
          anchorSide: props.side || "bottom",
          anchorAlign: "start",
          anchorOffset: 6,
          width: props.width || 280,
          padding: 16,
          borderRadius: 8,
          border: 1,
          borderColor: t.border,
          backgroundColor: t.popover,
          color: t.popoverForeground,
          shadow: t.shadowMd,
          flexDirection: "column",
          gap: 8,
          flexShrink: 0,
        }}
      >
        {props.content || []}
      </View>
    );
  });
  return (
    <View
      onMouseEnter={() => openPanel(props.id, false)}
      onMouseLeave={() => closePanel(props.id)}
      style={{ anchorKey: key, flexDirection: "row", alignItems: "center", flexShrink: 0 }}
    >
      {props.children || []}
    </View>
  );
}
