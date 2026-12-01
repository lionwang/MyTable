/// <reference path="../zsx/ts/zsx.d.ts" />
///
/// The design tokens: a shadcn/ui-compatible semantic palette (background /
/// foreground / card / popover / primary / secondary / muted / accent /
/// destructive / border / input / ring) plus the app-specific extras the
/// MyTable shell needs (connection colors, grid, brand mark).
///
/// One module-level signal is the source of truth: flip it and every
/// component that reads `theme()` re-renders.

export interface Theme {
  background: string;
  foreground: string;
  card: string;
  cardForeground: string;
  popover: string;
  popoverForeground: string;
  primary: string;
  primaryForeground: string;
  secondary: string;
  secondaryForeground: string;
  muted: string;
  mutedForeground: string;
  accent: string;
  accentForeground: string;
  destructive: string;
  destructiveForeground: string;
  border: string;
  input: string;
  ring: string;
  /** The base corner radius used by the components. */
  radius: number;
  /** Elevation recipes (`Style.shadow`). */
  shadowSm: ShadowStyle;
  shadowMd: ShadowStyle;
  shadowLg: ShadowStyle;
  /** The overlay scrim behind dialogs / sheets. */
  scrim: string;
  // --- the workbench chrome (shadcn's sidebar tokens) --------------------
  /** The navigator rail surface: a hair off `background`, like shadcn's
   *  sidebar (light: near-white, dark: near-black). */
  sidebar: string;
  sidebarForeground: string;
  sidebarBorder: string;
  /** Hover / active row wash inside the rail. */
  sidebarAccent: string;
  sidebarAccentForeground: string;
  /** The workbench's one chromatic accent: active tabs, selections,
   *  connection dots, the primary "run" action. */
  brand: string;
  brandForeground: string;
  /** Semantic status tones shared by the status bar and toasts. */
  success: string;
  warning: string;
  info: string;
  /** The query editor's tab strip surface. */
  tabBar: string;
  /** The data grid: header wash and hover row. */
  gridHeader: string;
  gridHover: string;
  // --- the MyTable extras ------------------------------------------------
  conn: string[];
  gridText: string;
  gridZebra: string;
  gridBorder: string;
  logoBg: string;
  logoGlyph: string;
  teal: string;
  ok: string;
  warn: string;
}

export const lightTheme: Theme = {
  background: "#FFFFFF",
  foreground: "#09090B",
  card: "#FFFFFF",
  cardForeground: "#09090B",
  popover: "#FFFFFF",
  popoverForeground: "#09090B",
  primary: "#18181B",
  primaryForeground: "#FAFAFA",
  secondary: "#F4F4F5",
  secondaryForeground: "#18181B",
  muted: "#F4F4F5",
  mutedForeground: "#71717A",
  accent: "#F4F4F5",
  accentForeground: "#18181B",
  destructive: "#EF4444",
  destructiveForeground: "#FAFAFA",
  border: "#E4E4E7",
  input: "#E4E4E7",
  ring: "#A1A1AA",
  radius: 8,
  shadowSm: { x: 0, y: 1, blur: 2, spread: 0, color: "#0D000000" },
  shadowMd: { x: 0, y: 4, blur: 8, spread: -2, color: "#1A000000" },
  shadowLg: { x: 0, y: 10, blur: 24, spread: -4, color: "#24000000" },
  scrim: "#66000000",
  sidebar: "#FAFAFA",
  sidebarForeground: "#18181B",
  sidebarBorder: "#E4E4E7",
  sidebarAccent: "#F4F4F5",
  sidebarAccentForeground: "#18181B",
  brand: "#2563EB",
  brandForeground: "#FFFFFF",
  success: "#059669",
  warning: "#D97706",
  info: "#2563EB",
  tabBar: "#FAFAFA",
  gridHeader: "#F4F4F5",
  gridHover: "#F4F4F5",
  conn: ["#2563EB", "#F59E0B", "#14B8A6", "#A78BFA", "#EC4899", "#84CC16"],
  gridText: "#24292F",
  gridZebra: "#F7F8FA",
  gridBorder: "#E4E4E7",
  logoBg: "#0D9488",
  logoGlyph: "#FFFFFF",
  teal: "#0D9488",
  ok: "#059669",
  warn: "#D97706",
};

export const darkTheme: Theme = {
  background: "#09090B",
  foreground: "#FAFAFA",
  card: "#09090B",
  cardForeground: "#FAFAFA",
  popover: "#09090B",
  popoverForeground: "#FAFAFA",
  primary: "#FAFAFA",
  primaryForeground: "#18181B",
  secondary: "#27272A",
  secondaryForeground: "#FAFAFA",
  muted: "#27272A",
  mutedForeground: "#A1A1AA",
  accent: "#27272A",
  accentForeground: "#FAFAFA",
  destructive: "#7F1D1D",
  destructiveForeground: "#FAFAFA",
  border: "#27272A",
  input: "#27272A",
  ring: "#D4D4D8",
  radius: 8,
  shadowSm: { x: 0, y: 1, blur: 2, spread: 0, color: "#4D000000" },
  shadowMd: { x: 0, y: 4, blur: 8, spread: -2, color: "#59000000" },
  shadowLg: { x: 0, y: 10, blur: 24, spread: -4, color: "#73000000" },
  scrim: "#99000000",
  sidebar: "#0C0C0E",
  sidebarForeground: "#FAFAFA",
  sidebarBorder: "#27272A",
  sidebarAccent: "#1B1B1F",
  sidebarAccentForeground: "#FAFAFA",
  brand: "#3B82F6",
  brandForeground: "#FFFFFF",
  success: "#34D399",
  warning: "#FBBF24",
  info: "#60A5FA",
  tabBar: "#0C0C0E",
  gridHeader: "#18181B",
  gridHover: "#18181B",
  conn: ["#60A5FA", "#FBBF24", "#2DD4BF", "#C4B5FD", "#F472B6", "#A3E635"],
  gridText: "#E4E4E7",
  gridZebra: "#111113",
  gridBorder: "#27272A",
  logoBg: "#2DD4BF",
  logoGlyph: "#09090B",
  teal: "#2DD4BF",
  ok: "#34D399",
  warn: "#FBBF24",
};

export type ThemeMode = "light" | "dark";

/// The active palette (read by every component at render time).
export const theme = signal<Theme>(lightTheme);

export function currentThemeMode(): ThemeMode {
  return theme() === darkTheme ? "dark" : "light";
}

/// The host's native-palette hook (`__zsx_theme`, installed by the zsx
/// runtime's host). Native widgets - the chart's panel and grid, the
/// native text-edit context menu - draw from zui's own palette rather than
/// these TSX tokens, so the mode is mirrored onto it on every switch.
const syncNativeTheme = (globalThis as unknown as {
  __zsx_theme?: (mode: ThemeMode) => void;
}).__zsx_theme;

export function setThemeMode(mode: ThemeMode) {
  theme.set(mode === "dark" ? darkTheme : lightTheme);
  if (typeof syncNativeTheme === "function") syncNativeTheme(mode);
}

export function toggleThemeMode() {
  setThemeMode(currentThemeMode() === "dark" ? "light" : "dark");
}
