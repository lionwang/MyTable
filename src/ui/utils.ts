/// <reference path="../zsx/ts/zsx.d.ts" />
///
/// Small helpers the component library is built on: style merging (`cn`),
/// variant maps (`cva`), color math for shadcn's `/90` hover tints, a
/// no-hooks state registry for the few components that own UI state, and
/// calendar date math.

/// Merge Style fragments left-to-right (arrays and falsy entries allowed).
export function cn(...parts: (Style | false | null | undefined | (Style | false | null | undefined)[])[]): Style {
  let out: Style = {};
  for (let i = 0; i < parts.length; i++) {
    const p = parts[i];
    if (!p) continue;
    if (Array.isArray(p)) {
      out = { ...out, ...cn(...p) };
    } else {
      out = { ...out, ...p };
    }
  }
  return out;
}

export type VariantProps = Record<string, string | undefined>;

interface VariantConfig {
  variants?: { [key: string]: { [value: string]: Style } };
  defaultVariants?: VariantProps;
  compoundVariants?: { [key: string]: string | Style }[];
}

/// A tiny `cva`: base + the chosen variant styles (no Tailwind classes).
export function cva(base: Style, config?: VariantConfig) {
  return (props?: VariantProps): Style => {
    let out: Style = { ...base };
    if (!config) return out;
    const chosen: VariantProps = { ...(config.defaultVariants || {}) };
    if (props) {
      for (const k in props) {
        if (props[k] !== undefined) chosen[k] = props[k];
      }
    }
    if (config.variants) {
      for (const key in config.variants) {
        const value = chosen[key];
        if (value === undefined) continue;
        const style = config.variants[key][value];
        if (style) out = { ...out, ...style };
      }
    }
    if (config.compoundVariants) {
      for (let i = 0; i < config.compoundVariants.length; i++) {
        const c = config.compoundVariants[i];
        let match = true;
        let style: Style | null = null;
        for (const k in c) {
          const v = c[k];
          if (typeof v === "string") {
            if (chosen[k] !== v) match = false;
          } else {
            style = v as Style;
          }
        }
        if (match && style) out = { ...out, ...style };
      }
    }
    return out;
  };
}

/// `#RRGGBB` + alpha -> `#AARRGGBB` (zui colors are alpha-first).
export function alpha(color: string, a: number): string {
  if (!color || color.charAt(0) !== "#") return color;
  const k = Math.round(Math.max(0, Math.min(1, a)) * 255);
  const prefix = k.toString(16).toUpperCase();
  if (color.length === 7) return "#" + (prefix.length < 2 ? "0" + prefix : prefix) + color.slice(1);
  if (color.length === 9) {
    // Existing ARGB: replace the alpha channel.
    return "#" + (prefix.length < 2 ? "0" + prefix : prefix) + color.slice(3);
  }
  return color;
}

/// Blend `a` towards `b` by `t` (0..1).
export function mix(a: string, b: string, t: number): string {
  const pa = parseHex(a);
  const pb = parseHex(b);
  if (pa === null || pb === null) return a;
  const ch = (x: number, y: number) => Math.round(x + (y - x) * Math.max(0, Math.min(1, t)));
  const hex = (n: number) => {
    const s = n.toString(16).toUpperCase();
    return s.length < 2 ? "0" + s : s;
  };
  return "#" + hex(ch(pa[0], pb[0])) + hex(ch(pa[1], pb[1])) + hex(ch(pa[2], pb[2]));
}

function parseHex(color: string): number[] | null {
  if (!color || color.charAt(0) !== "#") return null;
  let hex = color.slice(1);
  if (hex.length === 8) hex = hex.slice(2); // drop ARGB alpha
  if (hex.length === 3) hex = hex[0] + hex[0] + hex[1] + hex[1] + hex[2] + hex[2];
  if (hex.length !== 6) return null;
  return [
    parseInt(hex.slice(0, 2), 16),
    parseInt(hex.slice(2, 4), 16),
    parseInt(hex.slice(4, 6), 16),
  ];
}

/// The library's components are pure functions (the zsx runtime re-invokes
/// them every render), so internal UI state cannot live in the function
/// body. Components that need uncontrolled state take an explicit `id` and
/// park their signal here.
const stores: { [key: string]: any } = {};

export function stateFor<T>(id: string, initial: T): Signal<T> {
  const key = "ui:" + id;
  if (stores[key] === undefined) stores[key] = signal(initial);
  return stores[key] as Signal<T>;
}

/// Clear a component's uncontrolled state (e.g. an unmounted dialog).
export function resetState(id: string) {
  delete stores["ui:" + id];
}

let uid_counter = 0;
export function uid(prefix?: string): string {
  uid_counter += 1;
  return (prefix || "ui") + "-" + uid_counter;
}

// --- calendar helpers ------------------------------------------------------

export function pad2(n: number): string {
  return n < 10 ? "0" + n : String(n);
}

export function isoDate(d: Date): string {
  return d.getFullYear() + "-" + pad2(d.getMonth() + 1) + "-" + pad2(d.getDate());
}

export function addDays(d: Date, n: number): Date {
  const out = new Date(d.getTime());
  out.setDate(out.getDate() + n);
  return out;
}

export function addMonths(d: Date, n: number): Date {
  const out = new Date(d.getTime());
  out.setDate(1);
  out.setMonth(out.getMonth() + n);
  return out;
}

export function startOfMonth(d: Date): Date {
  return new Date(d.getFullYear(), d.getMonth(), 1);
}

export function daysInMonth(d: Date): number {
  return new Date(d.getFullYear(), d.getMonth() + 1, 0).getDate();
}

export function sameDay(a: Date, b: Date): boolean {
  return a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
}

export function monthLabel(d: Date): string {
  const months = ["一月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "十一月", "十二月"];
  return d.getFullYear() + "年 " + months[d.getMonth()];
}

export function parseDate(value?: string): Date | null {
  if (!value) return null;
  const m = value.match(/^(\d{4})-(\d{2})-(\d{2})$/);
  if (!m) return null;
  return new Date(parseInt(m[1], 10), parseInt(m[2], 10) - 1, parseInt(m[3], 10));
}
