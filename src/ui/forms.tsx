/// <reference path="../zsx/ts/zsx.d.ts" />
///
/// Form components: Input / Textarea / Checkbox / Switch / RadioGroup /
/// Select / Combobox / Slider / InputOTP / Toggle / ToggleGroup / Form.
/// Controlled-first: pass `value` + `onChange`; an explicit `id` enables the
/// internal fallback state (stateFor).

import { theme } from "./theme";
import { alpha, cn, stateFor } from "./utils";
import { Icon } from "./icons";
import { anchorKey, closePanel, openPanel, overlayOpen, registerPanel } from "./overlay_host";

function fieldStyle(t: ReturnType<typeof theme>): Style {
  return {
    height: 36,
    // Opaque, like shadcn's input on its surface: the focus ring is a
    // shadow painted behind the box, and a transparent background would let
    // it tint the whole field. With an opaque fill only the outer ring of
    // the shadow shows - the interior keeps its color on focus.
    backgroundColor: t.background,
    color: t.foreground,
    fontSize: 14,
    padding: { left: 10, right: 10, top: 6, bottom: 6 },
    borderRadius: 6,
    border: 1,
    borderColor: t.input,
    // shadcn's input focus: the border turns ring-colored and a soft 3px
    // ring appears outside the field (never a filled highlight).
    focus: {
      borderColor: t.ring,
      shadow: { x: 0, y: 0, blur: 0, spread: 3, color: alpha(t.ring, 0.5) },
    },
  };
}

export interface InputProps {
  id: string;
  value?: string;
  placeholder?: string;
  disabled?: boolean;
  type?: "text" | "password";
  /** Keep the focus when the user clicks non-focusable content (a chat
   *  composer). Regular fields blur on an outside click. */
  stickyFocus?: boolean;
  onInput?: (text: string) => void;
  onSubmit?: () => void;
  style?: Style;
}

export function Input(props: InputProps) {
  const t = theme();
  if (props.type === "password") return PasswordInput(props);
  return h("Input", {
    key: props.id,
    value: props.value || "",
    placeholder: props.placeholder || "",
    disabled: props.disabled,
    stickyFocus: props.stickyFocus,
    onInput: props.onInput,
    onSubmit: props.onSubmit,
    style: cn(fieldStyle(t), props.style),
  });
}

function PasswordInput(props: InputProps) {
  const t = theme();
  const shown = stateFor(props.id + "-show", false);
  // One native field for both states: `password` only switches the display
  // to bullets, so the placeholder / caret / line box never move when the
  // eye is toggled - and the field stays editable while masked.
  return (
    <View style={{ flexDirection: "row", alignItems: "center", gap: 6 }}>
      <View style={{ flexGrow: 1 }}>
        {h("Input", {
          key: props.id,
          value: props.value || "",
          placeholder: props.placeholder || "",
          password: !shown(),
          disabled: props.disabled,
          stickyFocus: props.stickyFocus,
          onInput: props.onInput,
          onSubmit: props.onSubmit,
          style: cn(fieldStyle(t), props.style),
        })}
      </View>
      <View
        onClick={() => {
          if (!props.disabled) shown.set(!shown());
        }}
        style={{
          width: 36,
          height: 36,
          borderRadius: 6,
          border: 1,
          borderColor: t.input,
          alignItems: "center",
          justifyContent: "center",
          flexShrink: 0,
          hover: { backgroundColor: t.accent },
        }}
      >
        <Icon name={shown() ? "eye" : "eye-off"} size={16} color={t.mutedForeground} />
      </View>
    </View>
  );
}

export function Textarea(props: InputProps & { rows?: number }) {
  const t = theme();
  const rows = props.rows || 3;
  return h("Textarea", {
    key: props.id,
    value: props.value || "",
    placeholder: props.placeholder || "",
    disabled: props.disabled,
    onInput: props.onInput,
    onSubmit: props.onSubmit,
    style: cn(fieldStyle(t), { height: rows * 22 + 16, padding: { left: 10, right: 10, top: 8, bottom: 8 } }, props.style),
  });
}

export function Checkbox(props: {
  id?: string;
  checked?: boolean;
  onCheckedChange?: (checked: boolean) => void;
  disabled?: boolean;
  style?: Style;
}) {
  const t = theme();
  const stored = props.id ? stateFor(props.id, false) : null;
  const checked = props.checked !== undefined ? props.checked : stored ? stored() : false;
  const toggle = () => {
    if (props.disabled) return;
    const next = !checked;
    if (props.onCheckedChange) props.onCheckedChange(next);
    else if (stored) stored.set(next);
  };
  return (
    <View
      onClick={toggle}
      style={cn(
        {
          width: 16,
          height: 16,
          borderRadius: 4,
          border: 1,
          borderColor: checked ? t.primary : t.input,
          backgroundColor: checked ? t.primary : "transparent",
          alignItems: "center",
          justifyContent: "center",
          flexShrink: 0,
          opacity: props.disabled ? 0.5 : 1,
        },
        props.style,
      )}
      hover={props.disabled ? undefined : { borderColor: checked ? t.primary : t.ring }}
    >
      {checked ? <Icon name="check" size={12} color={t.primaryForeground} strokeWidth={3} /> : null}
    </View>
  );
}

export function Switch(props: {
  id?: string;
  checked?: boolean;
  onCheckedChange?: (checked: boolean) => void;
  disabled?: boolean;
  style?: Style;
}) {
  const t = theme();
  const stored = props.id ? stateFor(props.id, false) : null;
  const checked = props.checked !== undefined ? props.checked : stored ? stored() : false;
  const toggle = () => {
    if (props.disabled) return;
    const next = !checked;
    if (props.onCheckedChange) props.onCheckedChange(next);
    else if (stored) stored.set(next);
  };
  return (
    <View
      onClick={toggle}
      style={cn(
        {
          width: 36,
          height: 20,
          borderRadius: 10,
          padding: 2,
          flexDirection: "row",
          alignItems: "center",
          justifyContent: checked ? "flex-end" : "flex-start",
          backgroundColor: checked ? t.primary : t.input,
          flexShrink: 0,
          opacity: props.disabled ? 0.5 : 1,
        },
        props.style,
      )}
    >
      <View
        style={{
          width: 16,
          height: 16,
          borderRadius: 8,
          backgroundColor: checked ? t.primaryForeground : t.background,
          shadow: t.shadowSm,
        }}
      />
    </View>
  );
}

export interface RadioOption {
  value: string;
  label: string;
}

export function RadioGroup(props: {
  id?: string;
  value?: string;
  onValueChange?: (value: string) => void;
  options: RadioOption[];
  disabled?: boolean;
  style?: Style;
}) {
  const t = theme();
  const stored = props.id ? stateFor(props.id, props.value || "") : null;
  const value = props.value !== undefined ? props.value : stored ? stored() : "";
  const choose = (v: string) => {
    if (props.disabled) return;
    if (props.onValueChange) props.onValueChange(v);
    else if (stored) stored.set(v);
  };
  const rows = props.options.map((o) => {
    const active = value === o.value;
    return (
      <View
        key={o.value}
        onClick={() => choose(o.value)}
        style={{ flexDirection: "row", alignItems: "center", gap: 8, opacity: props.disabled ? 0.5 : 1, flexShrink: 0 }}
      >
        <View
          style={{
            width: 16,
            height: 16,
            borderRadius: 8,
            border: 1,
            borderColor: active ? t.primary : t.input,
            alignItems: "center",
            justifyContent: "center",
            flexShrink: 0,
          }}
          hover={props.disabled ? undefined : { borderColor: t.ring }}
        >
          {active ? <View style={{ width: 8, height: 8, borderRadius: 4, backgroundColor: t.primary }} /> : null}
        </View>
        <Text value={o.label} style={{ color: t.foreground, fontSize: 14 }} />
      </View>
    );
  });
  return <View style={cn({ flexDirection: "column", gap: 10 }, props.style)}>{rows}</View>;
}

export interface SelectOption {
  value: string;
  label: string;
}

function selectTriggerStyle(t: ReturnType<typeof theme>): Style {
  return {
    height: 36,
    padding: { left: 10, right: 10 },
    borderRadius: 6,
    border: 1,
    borderColor: t.input,
    backgroundColor: "transparent",
    flexDirection: "row",
    alignItems: "center",
    gap: 8,
    flexShrink: 0,
    hover: { backgroundColor: t.accent, borderColor: alpha(t.ring, 0.6) },
  };
}

export function Select(props: {
  id: string;
  value?: string;
  onValueChange?: (value: string) => void;
  placeholder?: string;
  options: SelectOption[];
  disabled?: boolean;
  width?: number;
  style?: Style;
}) {
  const t = theme();
  const open = stateFor(props.id + "-open", false);
  const stored = stateFor(props.id + "-value", props.value || "");
  const value = props.value !== undefined ? props.value : stored();
  let current: SelectOption | null = null;
  for (let i = 0; i < props.options.length; i++) {
    if (props.options[i].value === value) current = props.options[i];
  }
  const trigger = anchorKey(props.id);
  const isOpen = () => overlayOpen(props.id);

  registerPanel(props.id, () => {
    if (!isOpen()) return null;
    const items = props.options.map((o) => {
      const active = o.value === value;
      return (
        <View
          key={o.value}
          onClick={() => {
            if (props.onValueChange) props.onValueChange(o.value);
            else stored.set(o.value);
            closePanel(props.id);
            open.set(false);
          }}
          style={{
            height: 30,
            padding: { left: 8, right: 8 },
            borderRadius: 5,
            flexDirection: "row",
            alignItems: "center",
            gap: 8,
            flexShrink: 0,
            backgroundColor: active ? t.accent : "transparent",
            hover: { backgroundColor: t.accent },
          }}
        >
          <Text value={o.label} style={{ color: t.foreground, fontSize: 13.5, flexGrow: 1 }} />
          {active ? <Icon name="check" size={14} color={t.foreground} /> : null}
        </View>
      );
    });
    return (
      <View
        style={{
          position: "absolute",
          anchor: trigger,
          anchorSide: "bottom",
          anchorAlign: "start",
          anchorOffset: 4,
          minWidth: props.width || 200,
          padding: 4,
          borderRadius: 6,
          border: 1,
          borderColor: t.border,
          backgroundColor: t.popover,
          color: t.popoverForeground,
          shadow: t.shadowMd,
          flexDirection: "column",
          flexShrink: 0,
        }}
      >
        {items}
      </View>
    );
  });

  const toggle = () => {
    if (props.disabled) return;
    if (isOpen()) {
      closePanel(props.id);
      open.set(false);
    } else {
      openPanel(props.id);
      open.set(true);
    }
  };
  return (
    <View style={cn({ flexDirection: "column", width: props.width, flexShrink: 0 }, props.style)}>
      <View
        onClick={toggle}
        style={cn(selectTriggerStyle(t), { anchorKey: trigger, opacity: props.disabled ? 0.5 : 1 })}
      >
        <Text
          value={current ? current.label : props.placeholder || "请选择"}
          style={{ color: current ? t.foreground : t.mutedForeground, fontSize: 14, flexGrow: 1, maxLines: 1 }}
        />
        <Icon name="chevrons-up-down" size={14} color={t.mutedForeground} />
      </View>
    </View>
  );
}

export function Combobox(props: {
  id: string;
  value?: string;
  onValueChange?: (value: string) => void;
  placeholder?: string;
  options: SelectOption[];
  width?: number;
  style?: Style;
}) {
  const t = theme();
  const open = stateFor(props.id + "-open", false);
  const query = stateFor(props.id + "-query", "");
  const stored = stateFor(props.id + "-value", props.value || "");
  const value = props.value !== undefined ? props.value : stored();
  let current: SelectOption | null = null;
  for (let i = 0; i < props.options.length; i++) {
    if (props.options[i].value === value) current = props.options[i];
  }
  const trigger = anchorKey(props.id);

  registerPanel(props.id, () => {
    if (!overlayOpen(props.id)) return null;
    const needle = query().toLowerCase();
    const filtered = props.options.filter((o) => needle.length === 0 || o.label.toLowerCase().indexOf(needle) >= 0);
    const rows = filtered.map((o) => (
      <View
        key={o.value}
        onClick={() => {
          if (props.onValueChange) props.onValueChange(o.value);
          else stored.set(o.value);
          query.set("");
          closePanel(props.id);
          open.set(false);
        }}
        style={{
          height: 30,
          padding: { left: 8, right: 8 },
          borderRadius: 5,
          flexDirection: "row",
          alignItems: "center",
          flexShrink: 0,
          hover: { backgroundColor: t.accent },
        }}
      >
        <Text value={o.label} style={{ color: t.foreground, fontSize: 13.5, flexGrow: 1 }} />
        {o.value === value ? <Icon name="check" size={14} color={t.foreground} /> : null}
      </View>
    ));
    return (
      <View
        style={{
          position: "absolute",
          anchor: trigger,
          anchorSide: "bottom",
          anchorAlign: "start",
          anchorOffset: 4,
          width: props.width || 220,
          padding: 4,
          borderRadius: 6,
          border: 1,
          borderColor: t.border,
          backgroundColor: t.popover,
          shadow: t.shadowMd,
          flexDirection: "column",
          flexShrink: 0,
        }}
      >
        <View style={{ padding: { left: 4, right: 4, top: 4, bottom: 4 } }}>
          {h("Input", {
            key: props.id + "-search",
            value: query(),
            placeholder: "搜索…",
            onInput: (text: string) => query.set(text),
            style: cn(fieldStyle(t), { height: 30, fontSize: 13 }),
          })}
        </View>
        {rows.length > 0 ? rows : <Text value="没有匹配项" style={{ color: t.mutedForeground, fontSize: 12.5, padding: 8 }} />}
      </View>
    );
  });

  return (
    <View style={cn({ flexDirection: "column", width: props.width, flexShrink: 0 }, props.style)}>
      <View
        onClick={() => {
          const next = !overlayOpen(props.id);
          if (next) {
            openPanel(props.id);
            open.set(true);
          } else {
            closePanel(props.id);
            open.set(false);
          }
        }}
        style={cn(selectTriggerStyle(t), { anchorKey: trigger })}
      >
        <Text
          value={current ? current.label : props.placeholder || "搜索并选择…"}
          style={{ color: current ? t.foreground : t.mutedForeground, fontSize: 14, flexGrow: 1, maxLines: 1 }}
        />
        <Icon name="search" size={14} color={t.mutedForeground} />
      </View>
    </View>
  );
}

export function Slider(props: {
  id?: string;
  value?: number;
  onValueChange?: (value: number) => void;
  min?: number;
  max?: number;
  step?: number;
  width?: number;
  disabled?: boolean;
  style?: Style;
}) {
  const t = theme();
  const min = props.min !== undefined ? props.min : 0;
  const max = props.max !== undefined ? props.max : 100;
  const step = props.step !== undefined ? props.step : 1;
  const width = props.width || 200;
  const stored = props.id ? stateFor(props.id, props.value !== undefined ? props.value : min) : null;
  const value = props.value !== undefined ? props.value : stored ? stored() : min;
  return h("Slider", {
    value: value,
    min: min,
    max: max,
    step: step,
    disabled: props.disabled,
    trackColor: t.secondary,
    rangeColor: t.primary,
    thumbColor: t.background,
    thumbBorderColor: t.primary,
    onValueChange: (text: string) => {
      const v = parseFloat(text);
      if (!isNaN(v)) {
        if (props.onValueChange) props.onValueChange(v);
        else if (stored) stored.set(v);
      }
    },
    style: cn({ width: width, height: 22 }, props.style),
  });
}

/// A one-time-code field: one code point per slot. The native component
/// (`components/otp.zig`) owns the slot model - typing fills a slot and
/// advances (a box never holds two characters), Backspace walks back,
/// arrows / clicks move the caret, a pasted code spreads across the slots,
/// and the focused slot is ringed with its caret centered. Controlled like
/// every field: pass `value` + `onValueChange`, or an `id` for the internal
/// store.
export function InputOTP(props: {
  id: string;
  length?: number;
  value?: string;
  onValueChange?: (value: string) => void;
  autofocus?: boolean;
  style?: Style;
}) {
  const t = theme();
  const n = props.length || 6;
  const stored = stateFor(props.id, props.value || "");
  const value = props.value !== undefined ? props.value : stored();
  return h("InputOTP", {
    key: props.id,
    length: n,
    value: value,
    autofocus: props.autofocus,
    onValueChange: (text: string) => {
      if (props.onValueChange) props.onValueChange(text);
      else stored.set(text);
    },
    cellWidth: 36,
    cellHeight: 40,
    borderRadius: 6,
    fontSize: 18,
    borderColor: t.input,
    ringColor: t.ring,
    foreground: t.foreground,
    caretColor: t.foreground,
    style: cn({ flexDirection: "row", alignItems: "center", gap: 8 }, props.style),
  });
}

export function Toggle(props: {
  pressed?: boolean;
  onPressedChange?: (pressed: boolean) => void;
  variant?: "default" | "outline";
  disabled?: boolean;
  style?: Style;
  children?: Child[];
}) {
  const t = theme();
  const pressed = !!props.pressed;
  return (
    <View
      onClick={() => {
        if (!props.disabled) props.onPressedChange && props.onPressedChange(!pressed);
      }}
      hover={{ backgroundColor: t.accent, color: t.accentForeground }}
      style={cn(
        {
          height: 36,
          padding: { left: 12, right: 12 },
          borderRadius: 6,
          flexDirection: "row",
          alignItems: "center",
          justifyContent: "center",
          gap: 6,
          flexShrink: 0,
          backgroundColor: pressed ? t.accent : "transparent",
          color: pressed ? t.accentForeground : t.foreground,
          fontSize: 14,
          fontWeight: "medium",
          border: props.variant === "outline" ? 1 : 0,
          borderColor: t.input,
          opacity: props.disabled ? 0.5 : 1,
        },
        props.style,
      )}
    >
      {props.children || []}
    </View>
  );
}

export function ToggleGroup(props: {
  id?: string;
  type?: "single" | "multiple";
  value?: string | string[];
  onValueChange?: (value: string | string[]) => void;
  options: { value: string; label: string }[];
  style?: Style;
}) {
  const t = theme();
  const type = props.type || "single";
  const stored = props.id ? stateFor<any>(props.id, props.value !== undefined ? props.value : type === "single" ? "" : []) : null;
  const value = props.value !== undefined ? props.value : stored ? stored() : type === "single" ? "" : [];
  const isOn = (v: string) => {
    if (type === "single") return value === v;
    return Array.isArray(value) && value.indexOf(v) >= 0;
  };
  const choose = (v: string) => {
    let next: string | string[];
    if (type === "single") {
      next = v;
    } else {
      const arr: string[] = Array.isArray(value) ? value.slice() : [];
      const at = arr.indexOf(v);
      if (at >= 0) arr.splice(at, 1);
      else arr.push(v);
      next = arr;
    }
    if (props.onValueChange) props.onValueChange(next);
    else if (stored) stored.set(next);
  };
  const items = props.options.map((o) => (
    <View
      key={o.value}
      onClick={() => choose(o.value)}
      style={{
        height: 34,
        padding: { left: 12, right: 12 },
        alignItems: "center",
        justifyContent: "center",
        backgroundColor: isOn(o.value) ? t.accent : "transparent",
        color: isOn(o.value) ? t.accentForeground : t.foreground,
        fontSize: 13.5,
        fontWeight: "medium",
        hover: { backgroundColor: t.accent, color: t.accentForeground },
      }}
    >
      <Text value={o.label} />
    </View>
  ));
  return (
    <View
      style={cn(
        { flexDirection: "row", borderRadius: 6, border: 1, borderColor: t.input, overflow: "hidden", flexShrink: 0 },
        props.style,
      )}
    >
      {items}
    </View>
  );
}

// --- Form -----------------------------------------------------------------

export function Form(props: { onSubmit?: () => void; style?: Style; children?: Child[] }) {
  return h("Form", { onSubmit: props.onSubmit, style: cn({ flexDirection: "column", gap: 14 }, props.style) }, ...(props.children || []));
}

export function FormField(props: {
  label?: string;
  description?: string;
  error?: string;
  style?: Style;
  children?: Child[];
}) {
  const t = theme();
  return (
    <View style={cn({ flexDirection: "column", gap: 6, flexShrink: 0 }, props.style)}>
      {props.label ? <View style={{ color: t.foreground, fontSize: 13.5, fontWeight: "medium" }}><Text value={props.label} /></View> : null}
      {props.children || []}
      {props.description ? <Text value={props.description} style={{ color: t.mutedForeground, fontSize: 12 }} /> : null}
      {props.error ? <Text value={props.error} style={{ color: t.destructive, fontSize: 12 }} /> : null}
    </View>
  );
}

export function FormItem(props: { style?: Style; children?: Child[] }) {
  return <View style={cn({ flexDirection: "column", gap: 6 }, props.style)}>{props.children || []}</View>;
}

export function FormLabel(props: { children?: Child[] }) {
  const t = theme();
  return <View style={{ color: t.foreground, fontSize: 13.5, fontWeight: "medium" }}>{props.children || []}</View>;
}

export function FormControl(props: { children?: Child[] }) {
  return <View style={{ flexDirection: "column" }}>{props.children || []}</View>;
}

export function FormDescription(props: { children?: Child[] }) {
  const t = theme();
  return <View style={{ color: t.mutedForeground, fontSize: 12 }}>{props.children || []}</View>;
}

export function FormMessage(props: { children?: Child[] }) {
  const t = theme();
  return <View style={{ color: t.destructive, fontSize: 12 }}>{props.children || []}</View>;
}
