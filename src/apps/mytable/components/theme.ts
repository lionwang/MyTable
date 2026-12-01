/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// The MyTable palette: a thin adapter over the shared shadcn-style design
/// tokens (`src/ui/theme.ts`). Components read the semantic names directly;
/// the historical aliases (bg / panel / dim / ...) stay for the dense
/// workbench pieces (tree, grid, dialogs) and give them the same values as
/// the UI library, so one `setTheme` flips the whole shell.

import {
  theme as uiTheme,
  setThemeMode,
  currentThemeMode,
  Theme as UiTheme,
} from "../../../ui/theme";
import { alpha } from "../../../ui/utils";

export interface Theme {
  // The shadcn semantic names, passed through from the shared tokens. The
  // aliases below are the historical workbench vocabulary; both name the
  // same colors, so a component can use either without a missing token
  // (an undefined color silently paints nothing - a transparent panel).
  background: string;
  foreground: string;
  card: string;
  cardForeground: string;
  popover: string;
  popoverForeground: string;
  mutedForeground: string;
  /** Elevation recipes (same objects as the shared tokens). */
  shadowSm: ShadowStyle;
  shadowMd: ShadowStyle;
  shadowLg: ShadowStyle;
  bg: string;
  panel: string;
  panelAlt: string;
  hover: string;
  border: string;
  borderStrong: string;
  text: string;
  dim: string;
  faint: string;
  accent: string;
  accentSoft: string;
  accentText: string;
  brand: string;
  brandSoft: string;
  brandForeground: string;
  sidebar: string;
  sidebarBorder: string;
  sidebarAccent: string;
  tabBar: string;
  gridHeader: string;
  gridHover: string;
  teal: string;
  danger: string;
  ok: string;
  warn: string;
  conn: string[];
  dialogScrim: string;
  dialogBorder: string;
  menuBorder: string;
  gridText: string;
  gridZebra: string;
  gridBorder: string;
  gridSelected: string;
  gridSelectedColumn: string;
  logoBg: string;
  logoGlyph: string;
}

function mapTheme(u: UiTheme): Theme {
  return {
    background: u.background,
    foreground: u.foreground,
    card: u.card,
    cardForeground: u.cardForeground,
    popover: u.popover,
    popoverForeground: u.popoverForeground,
    mutedForeground: u.mutedForeground,
    shadowSm: u.shadowSm,
    shadowMd: u.shadowMd,
    shadowLg: u.shadowLg,
    bg: u.background,
    panel: u.card,
    panelAlt: u.muted,
    hover: u.accent,
    border: u.border,
    borderStrong: u.input,
    text: u.foreground,
    dim: u.mutedForeground,
    faint: alpha(u.mutedForeground, 0.72),
    accent: u.primary,
    accentSoft: u.secondary,
    accentText: u.foreground,
    brand: u.brand,
    brandSoft: alpha(u.brand, 0.1),
    brandForeground: u.brandForeground,
    sidebar: u.sidebar,
    sidebarBorder: u.sidebarBorder,
    sidebarAccent: u.sidebarAccent,
    tabBar: u.tabBar,
    gridHeader: u.gridHeader,
    gridHover: u.gridHover,
    teal: u.teal,
    danger: u.destructive,
    ok: u.success,
    warn: u.warning,
    conn: u.conn,
    dialogScrim: u.scrim,
    dialogBorder: u.border,
    menuBorder: u.border,
    gridText: u.gridText,
    gridZebra: u.gridZebra,
    gridBorder: u.gridBorder,
    gridSelected: currentThemeMode() === "dark" ? "#1E2A3A" : "#E8F0FE",
    gridSelectedColumn: currentThemeMode() === "dark" ? "#18212E" : "#F3F7FE",
    logoBg: u.logoBg,
    logoGlyph: u.logoGlyph,
  };
}

export type ThemeName = "dark" | "light";

/// The active palette, derived from the shared shadcn tokens.
export const theme = memo<Theme>(() => mapTheme(uiTheme()));

export function currentThemeName(): ThemeName {
  return currentThemeMode();
}

export function setTheme(name: ThemeName) {
  setThemeMode(name);
}
