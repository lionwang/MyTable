/// <reference path="../zsx/ts/zsx.d.ts" />
///
/// The vector icon component: a thin wrapper over the native `Icon` registry
/// (`src/components/icon.zig`). The set is curated and name-based; add names
/// in both places.

import { theme } from "./theme";

export type IconName =
  | "check"
  | "x"
  | "chevron-down"
  | "chevron-up"
  | "chevron-left"
  | "chevron-right"
  | "chevrons-up-down"
  | "plus"
  | "minus"
  | "search"
  | "more-horizontal"
  | "calendar"
  | "clock"
  | "user"
  | "lock"
  | "eye"
  | "eye-off"
  | "settings"
  | "database"
  | "inbox"
  | "table"
  | "columns"
  | "refresh"
  | "play"
  | "download"
  | "upload"
  | "info"
  | "alert-triangle"
  | "alert-circle"
  | "check-circle"
  | "x-circle"
  | "sun"
  | "moon"
  | "panel-left"
  | "panel-right"
  | "menu"
  | "arrow-left"
  | "arrow-right"
  | "external-link"
  | "copy"
  | "trash"
  | "pencil"
  | "folder"
  | "file"
  | "server"
  | "filter"
  | "sort"
  | "grip-vertical"
  | "circle"
  | "dot"
  | "loader"
  | "sparkles"
  | "file-code"
  | "braces"
  | "panel-bottom"
  | "bookmark"
  | "key-round"
  | "list-tree"
  | "terminal"
  | "save"
  | "history"
  | "chevrons-right"
  | "zap";

export interface IconProps {
  name: IconName;
  size?: number;
  color?: string;
  strokeWidth?: number;
  fill?: boolean;
  /// Rotate the glyph continuously (a loader / spinner).
  spin?: boolean;
  style?: Style;
}

export function Icon(props: IconProps) {
  const color = props.color || theme().foreground;
  return h("Icon", {
    name: props.name,
    size: props.size || 16,
    color: color,
    strokeWidth: props.strokeWidth || 2,
    fill: props.fill,
    spin: props.spin,
    style: props.style,
  });
}
