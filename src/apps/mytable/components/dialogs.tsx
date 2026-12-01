/// <reference path="../../../src/zsx/ts/zsx.d.ts" />
///
/// The new-connection wizard (the two-step flow): step 1 picks a data-source
/// type from a searchable, category-filtered card grid; step 2 edits the
/// connection. Host databases (MySQL / PostgreSQL / Doris) also get
/// TLS/SSL and advanced tabs whose values are real DuckDB ATTACH
/// connection-string options, not decoration.
///
/// The app owns every signal - components are pure, because the runtime
/// re-invokes a component function on every commit (state created inside a
/// component body would not survive).

import { theme } from "./theme";
import {
  Button as UiButton,
  Checkbox as UiCheckbox,
  Icon as UiIcon,
  Input as UiInput,
} from "../../../ui/index";

export type ConnKind = "mysql" | "postgres" | "doris" | "es" | "s3" | "remote";
export type ConnTab = "info" | "tls" | "advanced";
export type ConnStatusKind = "idle" | "error" | "ok" | "busy";

/// The connection form (one shared shape: `url`/`indexes` are ES-only, the
/// S3 fields are S3-only, the TLS/advanced keys are host-only, everything
/// else is the host/port/user/... set).
export type ConnFields = Record<string, string>;

export interface ConnTypeInfo {
  kind: ConnKind;
  label: string;
  category: string;
  /// The two-letter mark on the type card (there are no logo assets).
  monogram: string;
  color: string;
  /// Search keywords: English aliases and Chinese hints.
  keywords: string;
  /// Host databases show the TLS/SSL and advanced tabs.
  host: boolean;
  port: string;
  user: string;
}

export const CONN_TYPES: ConnTypeInfo[] = [
  { kind: "mysql", label: "MySQL", category: "关系型数据库", monogram: "My", color: "#F59E0B", keywords: "mysql mariadb 关系", host: true, port: "3306", user: "root" },
  { kind: "postgres", label: "PostgreSQL", category: "关系型数据库", monogram: "Pg", color: "#3B82F6", keywords: "postgres postgresql pg 关系", host: true, port: "5432", user: "postgres" },
  { kind: "doris", label: "Doris", category: "数仓分析", monogram: "Do", color: "#84CC16", keywords: "doris olap 数仓", host: true, port: "9030", user: "root" },
  { kind: "es", label: "Elasticsearch", category: "文档/缓存/检索", monogram: "Es", color: "#14B8A6", keywords: "elastic elasticsearch es 检索 搜索", host: false, port: "", user: "" },
  { kind: "s3", label: "S3 / MinIO", category: "对象存储", monogram: "S3", color: "#A78BFA", keywords: "s3 minio oss object 对象存储", host: false, port: "", user: "" },
  { kind: "remote", label: "远程文件", category: "文件", monogram: "Rv", color: "#EC4899", keywords: "remote http https file parquet csv xlsx json 文件", host: false, port: "", user: "" },
];

export const CONN_CATEGORIES: string[] = [
  "全部类型",
  "关系型数据库",
  "数仓分析",
  "文档/缓存/检索",
  "对象存储",
  "文件",
];

export function typeInfo(kind: ConnKind | null): ConnTypeInfo | null {
  if (kind === null) return null;
  for (let i = 0; i < CONN_TYPES.length; i++) {
    if (CONN_TYPES[i].kind === kind) return CONN_TYPES[i];
  }
  return null;
}

export interface WizardProps {
  open: Signal<boolean>;
  step: Signal<number>;
  kind: Signal<ConnKind | null>;
  tab: Signal<ConnTab>;
  category: Signal<string>;
  query: Signal<string>;
  fields: Signal<ConnFields>;
  status: Signal<string>;
  statusKind: Signal<ConnStatusKind>;
  showPassword: Signal<boolean>;
  connecting: Signal<boolean>;
  testing: Signal<boolean>;
  onPick: (kind: ConnKind) => void;
  onNext: () => void;
  onBack: () => void;
  onClose: () => void;
  onTab: (tab: ConnTab) => void;
  onCategory: (category: string) => void;
  onQuery: (text: string) => void;
  onChange: (patch: ConnFields) => void;
  onParseUrl: () => void;
  onTest: () => void;
  onSave: () => void;
  onListIndexes: () => void;
  onListObjects: () => void;
  onPickPath: (key: "tls_ca" | "tls_cert" | "tls_key") => void;
}

// --- shared little controls ------------------------------------------------

const LABEL_W = 108;

function inputStyle(): Style {
  return {
    height: 30,
    flexGrow: 1,
    backgroundColor: theme().bg,
    color: theme().text,
    fontSize: 11.5,
    padding: { left: 9, right: 9, top: 4, bottom: 4 },
    borderRadius: 6,
    border: 1,
    borderColor: theme().borderStrong,
  };
}

function TextInput(props: {
  id: string;
  value?: string;
  placeholder?: string;
  onInput: (text: string) => void;
  style?: Style;
}) {
  const style: Style = { ...inputStyle(), ...(props.style || {}) };
  return (
    <UiInput
      id={props.id}
      value={props.value || ""}
      onInput={props.onInput}
      placeholder={props.placeholder}
      style={style}
    />
  );
}

function SmallButton(props: { label: string; onClick: () => void; ghost?: boolean }) {
  const t = theme();
  return (
    <View
      onClick={props.onClick}
      style={{
        height: 26,
        padding: { left: 10, right: 10 },
        alignItems: "center",
        justifyContent: "center",
        borderRadius: 5,
        flexShrink: 0,
        border: 1,
        borderColor: t.border,
        backgroundColor: props.ghost ? "transparent" : t.panelAlt,
      }}
    >
      <Text
        value={props.label}
        style={{ color: props.ghost ? t.accent : t.dim, fontSize: 11.5 }}
      />
    </View>
  );
}

/// One labeled form row: a fixed label column plus the control, with an
/// optional hint line under the control.
function Row(props: { label: string; hint?: string; children?: Child[] }) {
  return (
    <View style={{ flexDirection: "column", flexShrink: 0, margin: { bottom: 9 } }}>
      <View style={{ flexDirection: "row", alignItems: "center" }}>
        <View style={{ width: LABEL_W, flexShrink: 0 }}>
          <Text value={props.label} style={{ color: theme().dim, fontSize: 12 }} />
        </View>
        <View style={{ flexGrow: 1 }}>{props.children || []}</View>
      </View>
      {props.hint ? (
        <View style={{ padding: { left: LABEL_W }, margin: { top: 3 } }}>
          <Text value={props.hint} style={{ color: theme().faint, fontSize: 10.5 }} />
        </View>
      ) : null}
    </View>
  );
}

/// A checkbox without native widgets: a rounded box plus the check glyph.
function Check(props: {
  checked: boolean;
  label: string;
  hint?: string;
  onChange: () => void;
}) {
  const t = theme();
  return (
    <View style={{ flexDirection: "column", flexShrink: 0 }}>
      <View
        style={{ flexDirection: "row", alignItems: "center", gap: 8 }}
      >
        <UiCheckbox checked={props.checked} onCheckedChange={() => props.onChange()} />
        <View onClick={props.onChange}>
          <Text value={props.label} style={{ color: t.text, fontSize: 12 }} />
        </View>
      </View>
      {props.hint ? (
        <View style={{ padding: { left: 24 }, margin: { top: 2 } }}>
          <Text value={props.hint} style={{ color: t.faint, fontSize: 10.5 }} />
        </View>
      ) : null}
    </View>
  );
}

/// A segmented choice (the TLS mode, the S3 URL style).
function Pills(props: {
  options: { value: string; label: string }[];
  value: string;
  onChange: (value: string) => void;
}) {
  const t = theme();
  const pills = props.options.map((option) => {
    const active = option.value === props.value;
    return (
      <View
        key={option.value}
        onClick={() => props.onChange(option.value)}
        style={{
          height: 26,
          padding: { left: 10, right: 10 },
          alignItems: "center",
          justifyContent: "center",
          borderRadius: 5,
          flexShrink: 0,
          border: 1,
          borderColor: active ? t.accent : t.border,
          backgroundColor: active ? t.accentSoft : "transparent",
        }}
      >
        <Text
          value={option.label}
          style={{ color: active ? t.accentText : t.dim, fontSize: 11.5 }}
        />
      </View>
    );
  });
  return <View style={{ flexDirection: "row", wrap: true, gap: 4 }}>{pills}</View>;
}

/// The per-connection color: the theme's connection palette as swatches.
function Swatches(props: { value: string; onChange: (color: string) => void }) {
  const t = theme();
  const dots = t.conn.map((color) => (
    <View
      key={color}
      onClick={() => props.onChange(color)}
      style={{
        width: 22,
        height: 22,
        borderRadius: 11,
        alignItems: "center",
        justifyContent: "center",
        flexShrink: 0,
        border: 2,
        borderColor: props.value === color ? t.text : "transparent",
      }}
    >
      <View style={{ width: 14, height: 14, borderRadius: 7, backgroundColor: color }} />
    </View>
  ));
  return <View style={{ flexDirection: "row", gap: 6, alignItems: "center" }}>{dots}</View>;
}

function dotsFor(n: number): string {
  let s = "";
  for (let i = 0; i < n && i < 16; i++) s += "•";
  return s;
}

/// Password entry with the eye toggle: while hidden the field paints dots
/// and a click reveals the editable input (TSX has no native password
/// field; this is the closest honest equivalent).
function PasswordRow(props: {
  id: string;
  value: string;
  shown: boolean;
  placeholder: string;
  onReveal: () => void;
  onToggle: () => void;
  onInput: (text: string) => void;
}) {
  const t = theme();
  const hidden_dots = dotsFor(props.value.length);
  return (
    <View style={{ flexDirection: "row", alignItems: "center" }}>
      {props.shown ? (
        <TextInput
          id={props.id}
          value={props.value}
          placeholder={props.placeholder}
          onInput={props.onInput}
        />
      ) : (
        <View
          onClick={props.onReveal}
          style={{
            flexGrow: 1,
            height: 30,
            flexDirection: "row",
            alignItems: "center",
            padding: { left: 9, right: 9 },
            borderRadius: 6,
            border: 1,
            borderColor: t.borderStrong,
            backgroundColor: t.bg,
          }}
        >
          <Text
            value={props.value.length > 0 ? hidden_dots : props.placeholder}
            style={{ color: props.value.length > 0 ? t.text : t.faint, fontSize: 11.5, flexGrow: 1 }}
          />
        </View>
      )}
      <View style={{ width: 6 }} />
      <View
        onClick={props.onToggle}
        style={{
          width: 58,
          height: 30,
          flexDirection: "row",
          alignItems: "center",
          justifyContent: "center",
          gap: 4,
          borderRadius: 6,
          flexShrink: 0,
          border: 1,
          borderColor: props.shown ? t.brand : t.borderStrong,
          backgroundColor: props.shown ? t.brandSoft : t.bg,
          hover: { backgroundColor: props.shown ? t.brandSoft : t.hover },
        }}
      >
        <UiIcon name={props.shown ? "eye-off" : "eye"} size={12.5} color={props.shown ? t.brand : t.dim} />
        <Text
          value={props.shown ? "隐藏" : "显示"}
          style={{ color: props.shown ? t.brand : t.dim, fontSize: 10.5, fontWeight: "medium" }}
        />
      </View>
    </View>
  );
}

/// The two-letter type badge: a tinted rounded square with the monogram.
function TypeMark(props: { info: ConnTypeInfo; size?: number }) {
  const size = props.size || 36;
  // "#26RRGGBB" is ARGB with a 15% alpha: the badge's soft tint.
  const tint = "#26" + props.info.color.slice(1);
  return (
    <View
      style={{
        width: size,
        height: size,
        borderRadius: size * 0.3,
        backgroundColor: tint,
        alignItems: "center",
        justifyContent: "center",
        flexShrink: 0,
      }}
    >
      <Text
        value={props.info.monogram}
        style={{ color: props.info.color, fontSize: size * 0.36, fontWeight: "bold" }}
      />
    </View>
  );
}

// --- the type picker (step 1) ----------------------------------------------

function TypePicker(props: WizardProps) {
  const t = theme();
  const selected = typeInfo(props.kind());
  const category = props.category();
  const needle = props.query().trim().toLowerCase();

  const visible = CONN_TYPES.filter((entry) => {
    if (needle.length > 0) {
      return (
        (entry.label + " " + entry.category + " " + entry.keywords)
          .toLowerCase()
          .indexOf(needle) >= 0
      );
    }
    return category === "全部类型" || entry.category === category;
  });

  const categories = CONN_CATEGORIES.map((name) => {
    const active = category === name;
    return (
      <View
        key={name}
        onClick={() => props.onCategory(name)}
        style={{
          height: 30,
          padding: { left: 9, right: 9 },
          justifyContent: "center",
          borderRadius: 6,
          flexShrink: 0,
          backgroundColor: active ? t.sidebarAccent : "transparent",
          hover: { backgroundColor: active ? t.sidebarAccent : t.hover },
        }}
      >
        <Text
          value={name}
          style={{
            color: active ? t.text : t.dim,
            fontSize: 11.5,
            fontWeight: active ? "semibold" : "regular",
          }}
        />
      </View>
    );
  });

  const cards = visible.map((entry) => {
    const active = props.kind() === entry.kind;
    return (
      <View
        key={entry.kind}
        onClick={() => props.onPick(entry.kind)}
        style={{
          width: 158,
          height: 100,
          flexShrink: 0,
          flexDirection: "column",
          alignItems: "center",
          justifyContent: "center",
          gap: 6,
          borderRadius: 9,
          border: 1,
          borderColor: active ? t.brand : t.border,
          backgroundColor: active ? t.brandSoft : t.panel,
          hover: { backgroundColor: active ? t.brandSoft : t.hover },
        }}
      >
        <TypeMark info={entry} size={34} />
        <Text
          value={entry.label}
          style={{
            color: active ? t.text : t.text,
            fontSize: 12,
            fontWeight: "semibold",
            maxLines: 1,
            textAlign: "center",
          }}
        />
        <Text value={entry.category} style={{ color: t.faint, fontSize: 9.5, maxLines: 1 }} />
      </View>
    );
  });

  // zui's flex layout has no wrap: chunk the cards into explicit rows.
  const cardRows: VNode[][] = [];
  for (let i = 0; i < cards.length; i += 4) cardRows.push(cards.slice(i, i + 4));

  return (
    <View
      style={{
        flexGrow: 1,
        flexDirection: "row",
        padding: { left: 18, right: 18, top: 16, bottom: 14 },
        overflow: "hidden",
      }}
    >
      <View style={{ width: 158, flexDirection: "column", gap: 2, flexShrink: 0 }}>
        <Text
          value="分类"
          style={{ color: t.faint, fontSize: 9.5, fontWeight: "semibold", letterSpacing: 0.5, padding: { left: 9, bottom: 5 } }}
        />
        {categories}
      </View>
      <View style={{ width: 1, backgroundColor: t.border, margin: { left: 16, right: 18 }, flexShrink: 0 }} />
      <View style={{ flexGrow: 1, flexDirection: "column", overflow: "hidden" }}>
        <Text value="选择数据库类型" style={{ color: t.text, fontSize: 14, fontWeight: "semibold" }} />
        <Text
          value="选择要连接的数据源，下一步填写连接信息。已保存的连接会出现在左侧导航中。"
          style={{ color: t.dim, fontSize: 10.5, marginTop: 3 }}
        />
        <View style={{ height: 12 }} />
        <Input
          key="nc-search"
          value={props.query()}
          onInput={props.onQuery}
          placeholder="搜索数据库类型"
          style={{ ...inputStyle(), flexGrow: 0, height: 32, backgroundColor: t.panel }}
        />
        <View style={{ height: 14 }} />
        <View style={{ flexDirection: "column", gap: 12 }}>
          {cardRows.map((row, idx) => (
            <View key={"cardrow-" + idx} style={{ flexDirection: "row", gap: 12 }}>
              {row}
            </View>
          ))}
        </View>
        {visible.length === 0 ? (
          <Text value="没有匹配的数据库类型" style={{ color: t.faint, fontSize: 11.5, margin: { top: 16 } }} />
        ) : null}
        <View style={{ flexGrow: 1 }} />
        <View
          style={{
            flexDirection: "row",
            alignItems: "flex-start",
            gap: 8,
            padding: 10,
            borderRadius: 8,
            border: 1,
            borderColor: t.border,
            backgroundColor: t.panel,
            flexShrink: 0,
          }}
        >
          <View
            style={{
              width: 22,
              height: 22,
              borderRadius: 6,
              backgroundColor: t.brandSoft,
              alignItems: "center",
              justifyContent: "center",
              flexShrink: 0,
            }}
          >
            <UiIcon name="info" size={12} color={t.brand} />
          </View>
          <View style={{ flexDirection: "column", gap: 2, flexGrow: 1 }}>
            <Text value="本地文件也可以直接打开" style={{ color: t.text, fontSize: 11, fontWeight: "semibold" }} />
            <Text
              value="CSV / Parquet / Excel / JSON 可以通过「文件 → 打开本地文件…」注册为 files 视图，无需新建连接。"
              style={{ color: t.dim, fontSize: 10, lineHeight: 1.45 }}
            />
          </View>
        </View>
      </View>
    </View>
  );
}

// --- the details form (step 2) ---------------------------------------------

interface FormProps {
  info: ConnTypeInfo;
  f: ConnFields;
  tab: ConnTab;
  shownPassword: boolean;
  onReveal: () => void;
  onTogglePassword: () => void;
  onChange: (patch: ConnFields) => void;
  onParseUrl: () => void;
  onListIndexes: () => void;
  onListObjects: () => void;
  onPickPath: (key: "tls_ca" | "tls_cert" | "tls_key") => void;
  onBack: () => void;
}

function NameTypeColor(props: FormProps) {
  const t = theme();
  const info = props.info;
  const f = props.f;
  const onChange = props.onChange;
  return (
    <View style={{ flexDirection: "column" }}>
      <Row label="名称">
        <TextInput
          id={info.kind + "-name"}
          value={f.name}
          onInput={(v) => onChange({ name: v })}
          placeholder="连接名称，留空则自动生成"
        />
      </Row>
      <Row label="类型">
        <View style={{ flexDirection: "row", alignItems: "center" }}>
          <TypeMark info={info} size={24} />
          <View style={{ width: 8 }} />
          <Text value={info.label} style={{ color: t.text, fontSize: 12, flexGrow: 1 }} />
          <SmallButton label="更换" ghost onClick={props.onBack} />
        </View>
      </Row>
      <Row label="颜色">
        <Swatches value={f.color} onChange={(color) => onChange({ color: color })} />
      </Row>
    </View>
  );
}

function HostForm(props: FormProps) {
  const f = props.f;
  const info = props.info;
  const onChange = props.onChange;
  const urlHint =
    info.kind === "postgres"
      ? "postgres://user:password@host:5432/database"
      : info.kind === "doris"
        ? "mysql://user:password@host:9030/database"
        : "mysql://user:password@host:3306/database";
  const savePassword = f.save_password !== "0";
  return (
    <View style={{ flexDirection: "column" }}>
      <NameTypeColor {...props} />
      <Row label="URL（可选）" hint={urlHint}>
        <View style={{ flexDirection: "row", alignItems: "center" }}>
          <TextInput
            id={info.kind + "-url"}
            value={f.url}
            onInput={(v) => onChange({ url: v })}
            placeholder={urlHint}
          />
          <View style={{ width: 6 }} />
          <SmallButton label="解析" onClick={props.onParseUrl} />
        </View>
      </Row>
      <Row label="主机 / 端口">
        <View style={{ flexDirection: "row", alignItems: "center" }}>
          <TextInput
            id={info.kind + "-host"}
            value={f.host}
            onInput={(v) => onChange({ host: v })}
            placeholder="127.0.0.1"
          />
          <View style={{ width: 8 }} />
          <TextInput
            id={info.kind + "-port"}
            value={f.port}
            onInput={(v) => onChange({ port: v })}
            placeholder={info.port}
            style={{ width: 92, flexGrow: 0 }}
          />
        </View>
      </Row>
      <Row label="用户名">
        <TextInput
          id={info.kind + "-user"}
          value={f.user}
          onInput={(v) => onChange({ user: v })}
          placeholder={info.user}
        />
      </Row>
      <Row label="密码">
        <PasswordRow
          id={info.kind + "-password"}
          value={f.password}
          shown={props.shownPassword}
          placeholder="可选"
          onReveal={props.onReveal}
          onToggle={props.onTogglePassword}
          onInput={(v) => onChange({ password: v })}
        />
      </Row>
      <Row label=" ">
        <Check
          checked={savePassword}
          label="保存密码"
          hint={savePassword ? undefined : "密码不写入磁盘，重启后重新连接需要再次输入。"}
          onChange={() => onChange({ save_password: savePassword ? "0" : "1" })}
        />
      </Row>
      <Row label="数据库">
        <TextInput
          id={info.kind + "-database"}
          value={f.database}
          onInput={(v) => onChange({ database: v })}
          placeholder="可选"
        />
      </Row>
    </View>
  );
}

function EsForm(props: FormProps) {
  const f = props.f;
  const info = props.info;
  const onChange = props.onChange;
  const savePassword = f.save_password !== "0";
  return (
    <View style={{ flexDirection: "column" }}>
      <NameTypeColor {...props} />
      <Row label="地址">
        <TextInput
          id="es-url"
          value={f.url}
          onInput={(v) => onChange({ url: v })}
          placeholder="http://localhost:9200"
        />
      </Row>
      <Row label="用户名">
        <TextInput
          id="es-user"
          value={f.user}
          onInput={(v) => onChange({ user: v })}
          placeholder="elastic"
        />
      </Row>
      <Row label="密码">
        <PasswordRow
          id="es-password"
          value={f.password}
          shown={props.shownPassword}
          placeholder="可选"
          onReveal={props.onReveal}
          onToggle={props.onTogglePassword}
          onInput={(v) => onChange({ password: v })}
        />
      </Row>
      <Row label=" ">
        <Check
          checked={savePassword}
          label="保存密码"
          hint={savePassword ? undefined : "密码不写入磁盘，重启后重新连接需要再次输入。"}
          onChange={() => onChange({ save_password: savePassword ? "0" : "1" })}
        />
      </Row>
      <Row label="索引" hint="逗号分隔；或点击「列出索引」从服务端拉取">
        <View style={{ flexDirection: "row", alignItems: "center" }}>
          <TextInput
            id="es-indexes"
            value={f.indexes}
            onInput={(v) => onChange({ indexes: v })}
            placeholder="orders, products"
          />
          <View style={{ width: 6 }} />
          <SmallButton label="列出索引" onClick={props.onListIndexes} />
        </View>
      </Row>
    </View>
  );
}

function S3Form(props: FormProps) {
  const f = props.f;
  const onChange = props.onChange;
  const saveSecret = f.save_password !== "0";
  return (
    <View style={{ flexDirection: "column" }}>
      <NameTypeColor {...props} />
      <Row label="Endpoint" hint="留空走 AWS；MinIO 等自建端点填完整地址">
        <TextInput
          id="s3-endpoint"
          value={f.endpoint}
          onInput={(v) => onChange({ endpoint: v })}
          placeholder="s3.amazonaws.com"
        />
      </Row>
      <Row label="区域">
        <TextInput
          id="s3-region"
          value={f.region}
          onInput={(v) => onChange({ region: v })}
          placeholder="us-east-1"
        />
      </Row>
      <Row label="AccessKey">
        <TextInput
          id="s3-key"
          value={f.key}
          onInput={(v) => onChange({ key: v })}
        />
      </Row>
      <Row label="SecretKey">
        <PasswordRow
          id="s3-secret"
          value={f.secret}
          shown={props.shownPassword}
          placeholder="可选"
          onReveal={props.onReveal}
          onToggle={props.onTogglePassword}
          onInput={(v) => onChange({ secret: v })}
        />
      </Row>
      <Row label=" ">
        <Check
          checked={saveSecret}
          label="保存 SecretKey"
          hint={saveSecret ? undefined : "密钥不写入磁盘，重启后重新连接需要再次输入。"}
          onChange={() => onChange({ save_password: saveSecret ? "0" : "1" })}
        />
      </Row>
      <Row label="Bucket">
        <TextInput
          id="s3-bucket"
          value={f.bucket}
          onInput={(v) => onChange({ bucket: v })}
          placeholder="my-bucket"
        />
      </Row>
      <Row label="前缀">
        <TextInput
          id="s3-prefix"
          value={f.prefix}
          onInput={(v) => onChange({ prefix: v })}
          placeholder="可选，如 warehouse/"
        />
      </Row>
      <Row label="对象" hint="逗号分隔；或点击「列出对象」从 bucket 拉取">
        <View style={{ flexDirection: "row", alignItems: "center" }}>
          <TextInput
            id="s3-objects"
            value={f.objects}
            onInput={(v) => onChange({ objects: v })}
            placeholder="orders.parquet, users.csv"
          />
          <View style={{ width: 6 }} />
          <SmallButton label="列出对象" onClick={props.onListObjects} />
        </View>
      </Row>
      <Row label="URL 样式">
        <Pills
          value={f.url_style || "path"}
          options={[
            { value: "virtual", label: "Virtual Hosted" },
            { value: "path", label: "Path" },
          ]}
          onChange={(v) => onChange({ url_style: v })}
        />
      </Row>
      <Row label=" ">
        <Check
          checked={f.use_ssl !== "false"}
          label="使用 HTTPS（自建端点）"
          onChange={() => onChange({ use_ssl: f.use_ssl === "false" ? "true" : "false" })}
        />
      </Row>
    </View>
  );
}

function RemoteForm(props: FormProps) {
  const f = props.f;
  const onChange = props.onChange;
  return (
    <View style={{ flexDirection: "column" }}>
      <NameTypeColor {...props} />
      <Row label="地址" hint="https://…/data.parquet 或 s3://bucket/key.csv；格式按扩展名">
        <TextInput
          id="remote-url"
          value={f.url}
          onInput={(v) => onChange({ url: v })}
          placeholder="https://…/data.parquet"
        />
      </Row>
    </View>
  );
}

function tlsOptions(kind: ConnKind): { value: string; label: string }[] {
  if (kind === "postgres") {
    return [
      { value: "disable", label: "禁用" },
      { value: "prefer", label: "优先" },
      { value: "require", label: "要求" },
      { value: "verify-ca", label: "验证 CA" },
      { value: "verify-full", label: "验证主机" },
    ];
  }
  return [
    { value: "disabled", label: "禁用" },
    { value: "preferred", label: "优先" },
    { value: "required", label: "要求" },
    { value: "verify_ca", label: "验证 CA" },
    { value: "verify_identity", label: "验证主机" },
  ];
}

function TlsForm(props: FormProps) {
  const f = props.f;
  const info = props.info;
  const onChange = props.onChange;
  const options = tlsOptions(info.kind);
  const disabledValue = info.kind === "postgres" ? "disable" : "disabled";
  const mode = f.tls_mode || disabledValue;
  const enabled = mode !== disabledValue;
  return (
    <View style={{ flexDirection: "column" }}>
      <Row label="TLS 模式" hint={enabled ? undefined : "未启用 TLS；选择优先/要求/验证后可配置证书。"}>
        <Pills value={mode} options={options} onChange={(v) => onChange({ tls_mode: v })} />
      </Row>
      {enabled ? (
        <View style={{ flexDirection: "column" }}>
          <Row label="CA 证书" hint={info.kind === "postgres" ? "服务端证书的根 CA（sslrootcert）" : "服务端证书的根 CA（ssl_ca）"}>
            <View style={{ flexDirection: "row", alignItems: "center" }}>
              <TextInput
                id={info.kind + "-tls-ca"}
                value={f.tls_ca}
                onInput={(v) => onChange({ tls_ca: v })}
                placeholder="可选，如 C:/certs/root.crt"
              />
              <View style={{ width: 6 }} />
              <SmallButton label="浏览…" onClick={() => props.onPickPath("tls_ca")} />
            </View>
          </Row>
          <Row label="客户端证书" hint="双向认证（mTLS）时填写；与私钥一起使用">
            <View style={{ flexDirection: "row", alignItems: "center" }}>
              <TextInput
                id={info.kind + "-tls-cert"}
                value={f.tls_cert}
                onInput={(v) => onChange({ tls_cert: v })}
                placeholder="可选，client.crt"
              />
              <View style={{ width: 6 }} />
              <SmallButton label="浏览…" onClick={() => props.onPickPath("tls_cert")} />
            </View>
          </Row>
          <Row label="客户端私钥">
            <View style={{ flexDirection: "row", alignItems: "center" }}>
              <TextInput
                id={info.kind + "-tls-key"}
                value={f.tls_key}
                onInput={(v) => onChange({ tls_key: v })}
                placeholder="可选，client.key"
              />
              <View style={{ width: 6 }} />
              <SmallButton label="浏览…" onClick={() => props.onPickPath("tls_key")} />
            </View>
          </Row>
        </View>
      ) : null}
    </View>
  );
}

function AdvancedForm(props: FormProps) {
  const f = props.f;
  const info = props.info;
  const onChange = props.onChange;
  return (
    <View style={{ flexDirection: "column" }}>
      {info.kind === "postgres" ? (
        <Row label="连接超时" hint="秒；留空使用驱动默认值">
          <TextInput
            id="pg-connect-timeout"
            value={f.connect_timeout}
            onInput={(v) => onChange({ connect_timeout: v })}
            placeholder="如 10"
            style={{ width: 120, flexGrow: 0 }}
          />
        </Row>
      ) : null}
      <Row
        label="连接参数"
        hint="原样追加到 ATTACH 连接串（key=value，空格分隔）；留空不追加"
      >
        <TextInput
          id={info.kind + "-params"}
          value={f.params}
          onInput={(v) => onChange({ params: v })}
          placeholder={
            info.kind === "postgres"
              ? "application_name=mytable"
              : "compress=true"
          }
        />
      </Row>
      <Row label=" ">
        <Text
          value="测试连接使用临时别名，成功后立即断开，不会写入连接列表。"
          style={{ color: theme().faint, fontSize: 10.5 }}
        />
      </Row>
    </View>
  );
}

function Details(props: WizardProps) {
  const t = theme();
  const kind = props.kind();
  const info = typeInfo(kind);
  if (info === null) return <View style={{ flexGrow: 0 }} />;

  const f = props.fields();
  const tab = props.tab();
  const formProps: FormProps = {
    info: info,
    f: f,
    tab: tab,
    shownPassword: props.showPassword(),
    onReveal: () => {
      if (!props.showPassword()) props.showPassword.set(true);
    },
    onTogglePassword: () => props.showPassword.set(!props.showPassword()),
    onChange: props.onChange,
    onParseUrl: props.onParseUrl,
    onListIndexes: props.onListIndexes,
    onListObjects: props.onListObjects,
    onPickPath: props.onPickPath,
    onBack: props.onBack,
  };

  const tabs: { key: ConnTab; label: string }[] = info.host
    ? [
        { key: "info", label: "连接信息" },
        { key: "tls", label: "TLS/SSL" },
        { key: "advanced", label: "高级" },
      ]
    : [];

  const tabViews = tabs.map((item) => {
    const active = tab === item.key;
    return (
      <View
        key={item.key}
        onClick={() => props.onTab(item.key)}
        style={{
          height: 32,
          padding: { left: 12, right: 12 },
          alignItems: "center",
          justifyContent: "center",
          flexShrink: 0,
          border: { bottom: 2 },
          borderColor: active ? t.brand : "transparent",
          hover: { backgroundColor: active ? "transparent" : t.panelAlt },
        }}
      >
        <Text
          value={item.label}
          style={{
            color: active ? t.text : t.dim,
            fontSize: 11.5,
            fontWeight: active ? "semibold" : "medium",
          }}
        />
      </View>
    );
  });

  return (
    <View
      style={{
        flexGrow: 1,
        flexDirection: "column",
        padding: { left: 18, right: 18, top: 12, bottom: 8 },
        overflow: "hidden",
      }}
    >
      {tabs.length > 0 ? (
        <View
          style={{
            flexDirection: "row",
            gap: 2,
            margin: { bottom: 14 },
            border: { bottom: 1 },
            borderColor: t.border,
            flexShrink: 0,
          }}
        >
          {tabViews}
        </View>
      ) : null}
      {tab === "tls" && info.host ? (
        <TlsForm {...formProps} />
      ) : tab === "advanced" && info.host ? (
        <AdvancedForm {...formProps} />
      ) : info.kind === "es" ? (
        <EsForm {...formProps} />
      ) : info.kind === "s3" ? (
        <S3Form {...formProps} />
      ) : info.kind === "remote" ? (
        <RemoteForm {...formProps} />
      ) : (
        <HostForm {...formProps} />
      )}
    </View>
  );
}

// --- the dialog chrome -----------------------------------------------------

export function NewConnectionDialog(props: WizardProps) {
  if (!props.open()) return <View style={{ flexGrow: 0 }} />;

  const t = theme();
  const step = props.step();
  const selected = typeInfo(props.kind());
  const busy = props.connecting() || props.testing();
  const status = props.status();
  const statusKind = props.statusKind();
  const statusColor =
    statusKind === "error" ? t.danger : statusKind === "ok" ? t.ok : statusKind === "busy" ? t.dim : t.faint;
  const statusText = status.length > 0 ? status : "测试连接不会保存任何内容";

  const headerTitle = step === 1 ? "新建连接" : (selected ? selected.label + " 连接" : "新建连接");
  const headerHint = step === 1 ? "选择要连接的数据源类型" : "填写连接信息，测试后保存";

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
        style={{
          position: "absolute",
          left: 0,
          top: 0,
          right: 0,
          bottom: 0,
          backgroundColor: t.dialogScrim,
        }}
        onClick={busy ? undefined : props.onClose}
      />
      <View
        style={{
          width: 900,
          height: 680,
          borderRadius: 12,
          flexDirection: "column",
          overflow: "hidden",
          backgroundColor: t.panel,
          border: 1,
          borderColor: t.dialogBorder,
          shadow: { x: 0, y: 24, blur: 60, spread: -12, color: "#59000000" },
        }}
      >
        <View
          style={{
            height: 58,
            flexDirection: "row",
            alignItems: "center",
            gap: 10,
            padding: { left: 16, right: 12 },
            flexShrink: 0,
            borderBottom: 1,
            borderColor: t.border,
          }}
        >
          {step === 2 ? (
            <UiButton
              variant="ghost"
              size="icon-sm"
              icon="arrow-left"
              disabled={busy}
              onClick={props.onBack}
            />
          ) : (
            <View
              style={{
                width: 30,
                height: 30,
                borderRadius: 8,
                backgroundColor: t.brand,
                alignItems: "center",
                justifyContent: "center",
                flexShrink: 0,
              }}
            >
              <UiIcon name="database" size={16} color={t.brandForeground} strokeWidth={2.2} />
            </View>
          )}
          <View style={{ flexDirection: "column", gap: 2, flexGrow: 1 }}>
            <Text value={headerTitle} style={{ color: t.text, fontSize: 14, fontWeight: "semibold" }} />
            <Text value={headerHint} style={{ color: t.dim, fontSize: 10.5 }} />
          </View>
          <View
            style={{
              height: 20,
              padding: { left: 8, right: 8 },
              borderRadius: 10,
              backgroundColor: t.panelAlt,
              alignItems: "center",
              justifyContent: "center",
              flexShrink: 0,
            }}
          >
            <Text
              value={"第 " + step + " 步 · 共 2 步"}
              style={{ color: t.dim, fontSize: 9.5, fontWeight: "medium" }}
            />
          </View>
          <UiButton
            variant="ghost"
            size="icon-sm"
            icon="x"
            disabled={busy}
            onClick={props.onClose}
          />
        </View>

        {step === 2 ? <Details {...props} /> : <TypePicker {...props} />}

        {step === 1 ? (
          <View
            style={{
              height: 62,
              flexDirection: "row",
              alignItems: "center",
              gap: 8,
              padding: { left: 18, right: 16 },
              flexShrink: 0,
              borderTop: 1,
              borderColor: t.border,
              backgroundColor: t.panel,
            }}
          >
            <Text
              value={selected ? "已选择：" + selected.label : "请选择数据库类型"}
              style={{ color: selected ? t.text : t.dim, fontSize: 11.5, flexGrow: 1 }}
            />
            <UiButton variant="outline" onClick={props.onClose}>
              <Text value="取消" />
            </UiButton>
            <UiButton
              disabled={selected === null}
              onClick={props.onNext}
            >
              <Text value="下一步" />
            </UiButton>
          </View>
        ) : (
          <View
            style={{
              height: 62,
              flexDirection: "row",
              alignItems: "center",
              gap: 8,
              padding: { left: 18, right: 16 },
              flexShrink: 0,
              borderTop: 1,
              borderColor: t.border,
              backgroundColor: t.panel,
            }}
          >
            <View style={{ flexGrow: 1, flexDirection: "row", alignItems: "center", overflow: "hidden" }}>
              {statusKind !== "idle" && status.length > 0 ? (
                <View
                  style={{
                    width: 6,
                    height: 6,
                    borderRadius: 3,
                    backgroundColor: statusColor,
                    margin: { right: 6 },
                    flexShrink: 0,
                  }}
                />
              ) : null}
              <Text
                value={statusText}
                style={{ color: statusColor, fontSize: 11, maxLines: 1 }}
              />
            </View>
            <UiButton variant="outline" disabled={busy} onClick={props.onBack}>
              <Text value="上一步" />
            </UiButton>
            <UiButton
              variant="outline"
              disabled={busy}
              onClick={props.onTest}
            >
              <Text value={props.testing() ? "测试中…" : "测试"} />
            </UiButton>
            <UiButton
              disabled={busy}
              onClick={props.onSave}
            >
              <Text value={props.connecting() ? "连接中…" : "保存并连接"} />
            </UiButton>
          </View>
        )}
      </View>
    </View>
  );
}
