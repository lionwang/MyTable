/// <reference path="../zsx/ts/zsx.d.ts" />
///
/// The display/form primitives: Button, Badge, Card, Alert, Avatar,
/// Separator, Skeleton, Progress, Label, Typography, AspectRatio. All are
/// pure functions over zui elements; colors come from the shared theme.

import { theme, Theme } from "./theme";
import { alpha, cn, mix } from "./utils";
import { Icon, IconName } from "./icons";

function ring(t: Theme): InteractionStyle {
  return {
    borderColor: t.ring,
    shadow: { x: 0, y: 0, blur: 0, spread: 2, color: alpha(t.ring, 0.3) },
  };
}

export type ButtonVariant = "default" | "destructive" | "outline" | "secondary" | "ghost" | "link";
/** `xs` / `icon-sm` are the dense toolbar sizes the workbench uses. */
export type ButtonSize = "default" | "sm" | "lg" | "icon" | "xs" | "icon-sm";

export interface ButtonProps {
  variant?: ButtonVariant;
  size?: ButtonSize;
  disabled?: boolean;
  loading?: boolean;
  onClick?: () => void;
  style?: Style;
  children?: Child[];
  /** Optional leading icon (colored like the variant's foreground). */
  icon?: IconName;
}

export function Button(props: ButtonProps) {
  const t = theme();
  const variant = props.variant || "default";
  const size = props.size || "default";
  const height = size === "xs" ? 26 : size === "sm" ? 32 : size === "lg" ? 40 : size === "icon-sm" ? 26 : 36;
  const padX = size === "icon" || size === "icon-sm" ? 0 : size === "xs" ? 8 : size === "sm" ? 12 : size === "lg" ? 24 : 16;
  const fs = size === "xs" ? 12 : size === "sm" ? 13 : 14;
  const width = size === "icon" ? (props.style && props.style.width ? props.style.width : 36) : size === "icon-sm" ? (props.style && props.style.width ? props.style.width : 26) : undefined;

  let bg = t.primary;
  let fg = t.primaryForeground;
  let border = 1;
  let borderColor = t.primary;
  // The hover step (shadcn's variant:hover recipe): a mix toward the
  // variant's foreground keeps the lightening/darkening clearly visible in
  // both themes - the official `/90` and `/80` opacity tints vanish on the
  // near-white secondary color and in the dark palette.
  let hoverBg = mix(t.primary, t.primaryForeground, 0.16);
  let hoverFg: string | undefined;
  if (variant === "secondary") {
    bg = t.secondary;
    fg = t.secondaryForeground;
    borderColor = t.secondary;
    hoverBg = mix(t.secondary, t.secondaryForeground, 0.12);
  } else if (variant === "outline") {
    bg = t.background;
    fg = t.foreground;
    borderColor = t.input;
    hoverBg = t.accent;
    hoverFg = t.accentForeground;
  } else if (variant === "ghost") {
    bg = "transparent";
    fg = t.foreground;
    border = 0;
    borderColor = "transparent";
    hoverBg = t.accent;
    hoverFg = t.accentForeground;
  } else if (variant === "destructive") {
    bg = t.destructive;
    fg = t.destructiveForeground;
    borderColor = t.destructive;
    hoverBg = mix(t.destructive, t.destructiveForeground, 0.16);
  } else if (variant === "link") {
    bg = "transparent";
    fg = t.primary;
    border = 0;
    borderColor = "transparent";
    hoverBg = "transparent";
  }

  const disabled = props.disabled || props.loading;
  const base: Style = {
    height: variant === "link" ? undefined : height,
    width: width,
    padding: variant === "link" ? 0 : { left: padX, right: padX },
    borderRadius: 6,
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "center",
    gap: 8,
    flexShrink: 0,
    backgroundColor: bg,
    color: fg,
    fontSize: fs,
    fontWeight: "medium",
    border: border,
    borderColor: borderColor,
    opacity: disabled ? 0.5 : 1,
  };
  const hover: InteractionStyle | undefined = disabled
    ? undefined
    : {
        backgroundColor: hoverBg,
        color: hoverFg,
        borderColor: variant === "outline" ? alpha(t.ring, 0.6) : undefined,
        // The link variant underlines on hover (shadcn's official recipe);
        // the underline cascades to the label text.
        underline: variant === "link" ? true : undefined,
      };

  const icon = props.icon || props.loading ? (props.loading ? "loader" : props.icon) : undefined;
  return (
    <View
      style={cn(base, props.style)}
      onClick={disabled ? undefined : props.onClick}
      hover={hover}
      active={disabled ? undefined : { backgroundColor: alpha(bg === "transparent" ? t.accent : bg, 0.95) }}
      focus={disabled ? undefined : ring(t)}
    >
      {icon ? <Icon name={icon as IconName} size={size === "xs" || size === "icon-sm" ? 14 : 16} color={fg} spin={props.loading} /> : null}
      {props.children || []}
    </View>
  );
}

export type BadgeVariant = "default" | "secondary" | "destructive" | "outline";

export function Badge(props: { variant?: BadgeVariant; style?: Style; children?: Child[] }) {
  const t = theme();
  const variant = props.variant || "default";
  let bg = t.primary;
  let fg = t.primaryForeground;
  let borderColor = t.primary;
  let border = 1;
  // The same variant:hover steps the buttons use: a badge is a small chip
  // and reads as a button in dense demos, so it answers the pointer.
  let hoverBg = mix(t.primary, t.primaryForeground, 0.16);
  if (variant === "secondary") {
    bg = t.secondary;
    fg = t.secondaryForeground;
    borderColor = t.secondary;
    hoverBg = mix(t.secondary, t.secondaryForeground, 0.12);
  } else if (variant === "destructive") {
    bg = t.destructive;
    fg = t.destructiveForeground;
    borderColor = t.destructive;
    hoverBg = mix(t.destructive, t.destructiveForeground, 0.16);
  } else if (variant === "outline") {
    bg = "transparent";
    fg = t.foreground;
    borderColor = t.border;
    hoverBg = t.accent;
  }
  return (
    <View
      hover={{ backgroundColor: hoverBg }}
      style={cn(
        {
          height: 22,
          padding: { left: 8, right: 8 },
          borderRadius: 11,
          flexDirection: "row",
          alignItems: "center",
          flexShrink: 0,
          backgroundColor: bg,
          color: fg,
          fontSize: 12,
          fontWeight: "medium",
          border: border,
          borderColor: borderColor,
        },
        props.style,
      )}
    >
      {props.children || []}
    </View>
  );
}

export function Card(props: { style?: Style; children?: Child[] }) {
  const t = theme();
  return (
    <View
      style={cn(
        {
          backgroundColor: t.card,
          color: t.cardForeground,
          border: 1,
          borderColor: t.border,
          borderRadius: t.radius,
          shadow: t.shadowSm,
          flexDirection: "column",
          flexShrink: 0,
        },
        props.style,
      )}
    >
      {props.children || []}
    </View>
  );
}

export function CardHeader(props: { style?: Style; children?: Child[] }) {
  return (
    <View style={cn({ padding: { left: 24, right: 24, top: 24, bottom: 8 }, flexDirection: "column", gap: 6 }, props.style)}>
      {props.children || []}
    </View>
  );
}

export function CardTitle(props: { style?: Style; children?: Child[] }) {
  const t = theme();
  return (
    <View style={cn({ color: t.foreground, fontSize: 17, fontWeight: "semibold" }, props.style)}>
      {props.children || []}
    </View>
  );
}

export function CardDescription(props: { style?: Style; children?: Child[] }) {
  const t = theme();
  return (
    <View style={cn({ color: t.mutedForeground, fontSize: 13.5, lineHeight: 1.5 }, props.style)}>
      {props.children || []}
    </View>
  );
}

export function CardContent(props: { style?: Style; children?: Child[] }) {
  return <View style={cn({ padding: 24, flexDirection: "column", gap: 12 }, props.style)}>{props.children || []}</View>;
}

export function CardFooter(props: { style?: Style; children?: Child[] }) {
  return (
    <View
      style={cn(
        { padding: { left: 24, right: 24, top: 8, bottom: 24 }, flexDirection: "row", alignItems: "center", gap: 8 },
        props.style,
      )}
    >
      {props.children || []}
    </View>
  );
}

export function Separator(props?: { vertical?: boolean; style?: Style }) {
  const t = theme();
  const vertical = props && props.vertical;
  return (
    <View
      style={cn(
        vertical
          ? { width: 1, alignSelf: "stretch", backgroundColor: t.border, flexShrink: 0 }
          : { height: 1, backgroundColor: t.border, flexShrink: 0 },
        props ? props.style : undefined,
      )}
    />
  );
}

export function Skeleton(props?: { width?: number; height?: number; style?: Style }) {
  const t = theme();
  return (
    <View
      style={cn(
        {
          width: props && props.width !== undefined ? props.width : 120,
          height: props && props.height !== undefined ? props.height : 16,
          borderRadius: 6,
          backgroundColor: t.muted,
          flexShrink: 0,
        },
        props ? props.style : undefined,
      )}
    />
  );
}

export function Avatar(props: { fallback: string; src?: string; size?: number; style?: Style }) {
  const t = theme();
  const size = props.size || 40;
  return (
    <View
      style={cn(
        {
          width: size,
          height: size,
          borderRadius: size / 2,
          backgroundColor: t.muted,
          color: t.mutedForeground,
          alignItems: "center",
          justifyContent: "center",
          flexShrink: 0,
          overflow: "hidden",
          fontSize: size * 0.36,
          fontWeight: "semibold",
        },
        props.style,
      )}
    >
      {props.src ? (
        h("Image", { src: props.src, width: size, height: size, fit: "cover" })
      ) : (
        <Text value={props.fallback} />
      )}
    </View>
  );
}

export function Alert(props: { variant?: "default" | "destructive"; icon?: IconName; style?: Style; children?: Child[] }) {
  const t = theme();
  const destructive = props.variant === "destructive";
  const fg = destructive ? t.destructive : t.foreground;
  return (
    <View
      style={cn(
        {
          backgroundColor: destructive ? alpha(t.destructive, 0.08) : t.card,
          border: 1,
          borderColor: destructive ? alpha(t.destructive, 0.4) : t.border,
          borderRadius: t.radius,
          padding: 16,
          flexDirection: "row",
          alignItems: "flex-start",
          gap: 12,
          color: fg,
          fontSize: 14,
          flexShrink: 0,
        },
        props.style,
      )}
    >
      {props.icon ? <Icon name={props.icon} size={18} color={destructive ? t.destructive : t.foreground} /> : null}
      <View style={{ flexGrow: 1, flexDirection: "column", gap: 4 }}>{props.children || []}</View>
    </View>
  );
}

export function AlertTitle(props: { children?: Child[] }) {
  return <View style={{ fontSize: 14, fontWeight: "semibold" }}>{props.children || []}</View>;
}

export function AlertDescription(props: { children?: Child[] }) {
  const t = theme();
  return <View style={{ color: t.mutedForeground, fontSize: 13 }}>{props.children || []}</View>;
}

export function Progress(props: { value: number; width?: number; style?: Style }) {
  const t = theme();
  const width = props.width || 240;
  const pct = Math.max(0, Math.min(100, props.value));
  const fill = (pct / 100) * (width - 4);
  return (
    <View
      style={cn(
        {
          width: width,
          height: 8,
          borderRadius: 4,
          backgroundColor: t.secondary,
          overflow: "hidden",
          flexShrink: 0,
          padding: 1,
          flexDirection: "row",
          alignItems: "center",
        },
        props.style,
      )}
    >
      <View style={{ width: fill, height: 6, borderRadius: 3, backgroundColor: t.primary }} />
    </View>
  );
}

export function Label(props: { children?: Child[]; style?: Style }) {
  const t = theme();
  return (
    <View
      style={cn(
        { color: t.foreground, fontSize: 13.5, fontWeight: "medium", flexDirection: "row", alignItems: "center", gap: 6 },
        props.style,
      )}
    >
      {props.children || []}
    </View>
  );
}

export function AspectRatio(props: { ratio?: number; width: number; style?: Style; children?: Child[] }) {
  const ratio = props.ratio || 16 / 9;
  return (
    <View
      style={cn(
        {
          width: props.width,
          height: props.width / ratio,
          borderRadius: 6,
          overflow: "hidden",
          backgroundColor: theme().muted,
          alignItems: "center",
          justifyContent: "center",
          flexShrink: 0,
        },
        props.style,
      )}
    >
      {props.children || []}
    </View>
  );
}

// --- typography -----------------------------------------------------------

function Typo(props: { size: number; weight?: "light" | "medium" | "semibold" | "bold"; color?: string; line?: number; style?: Style; children?: Child[] }) {
  const t = theme();
  return (
    <View
      style={cn(
        {
          fontSize: props.size,
          fontWeight: props.weight || "regular",
          color: props.color || t.foreground,
          lineHeight: props.line || 1.4,
          flexDirection: "column",
        },
        props.style,
      )}
    >
      {props.children || []}
    </View>
  );
}

export function H1(props: { children?: Child[] }) { return <Typo size={32} weight="bold" line={1.2}>{props.children}</Typo>; }
export function H2(props: { children?: Child[] }) { return <Typo size={26} weight="semibold" line={1.25}>{props.children}</Typo>; }
export function H3(props: { children?: Child[] }) { return <Typo size={21} weight="semibold">{props.children}</Typo>; }
export function H4(props: { children?: Child[] }) { return <Typo size={18} weight="semibold">{props.children}</Typo>; }
export function H5(props: { children?: Child[] }) { return <Typo size={16} weight="semibold">{props.children}</Typo>; }
export function H6(props: { children?: Child[] }) { return <Typo size={14} weight="semibold">{props.children}</Typo>; }
export function P(props: { children?: Child[]; style?: Style }) { return <Typo size={14} line={1.55} style={props.style}>{props.children}</Typo>; }
export function Lead(props: { children?: Child[] }) {
  const t = theme();
  return <Typo size={18} line={1.5} color={t.mutedForeground}>{props.children}</Typo>;
}
export function Small(props: { children?: Child[] }) { return <Typo size={12.5}>{props.children}</Typo>; }
export function Muted(props: { children?: Child[] }) {
  const t = theme();
  return <Typo size={13} color={t.mutedForeground}>{props.children}</Typo>;
}
export function Blockquote(props: { children?: Child[] }) {
  const t = theme();
  return (
    <View
      style={{
        border: { left: 2 },
        borderColor: t.border,
        padding: { left: 12 },
        flexDirection: "column",
        fontSize: 14,
        italic: true,
        color: t.mutedForeground,
      }}
    >
      {props.children || []}
    </View>
  );
}
export function InlineCode(props: { children?: Child[] }) {
  const t = theme();
  return (
    <View
      style={{
        backgroundColor: t.muted,
        color: t.foreground,
        borderRadius: 4,
        padding: { left: 5, right: 5, top: 2, bottom: 2 },
        fontSize: 12.5,
        fontFamily: "Consolas",
      }}
    >
      {props.children || []}
    </View>
  );
}
