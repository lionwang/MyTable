//! HTML-style basic tags for zui, one category per file (`containers`,
//! `text`, `lists`, `tables`, `forms`, `media`) and re-exported flat so a
//! view reads like the markup it mirrors:
//!
//! ```zig
//! const ui = zui.widgets;
//!
//! ui.html.h1(ctx, .{ .content = "Hello" });
//! ui.html.p(ctx, .{ .content = "A paragraph, styled however you like." });
//! ui.html.ul(ctx, .{ .children = &.{
//!     ui.html.li(ctx, .{ .content = "one" }),
//!     ui.html.li(ctx, .{ .content = "two", .marker = "2." }),
//! } });
//! ```
//!
//! Every default (block flow, the heading scale, indents, margins, the
//! link styling) mirrors the HTML user-agent stylesheet and is
//! overridable through `style` - the same "0 / null / default means
//! unset" convention the other widgets follow. Two deliberate limits,
//! both zui layout facts: there is no inline text flow (mixed content
//! wraps at element boundaries) and no grid (tables are equal-width flex
//! rows).
//!
//! The zsx markup layer (`src/zsh/bridge.zig`) maps the same tag names
//! onto these components, so `<div>` in a `.zsx` file and `ui.html.div`
//! in Zig render identically.

/// The category files, for `ui.html.containers.div`-style access.
pub const containers = @import("containers.zig");
pub const text = @import("text.zig");
pub const lists = @import("lists.zig");
pub const tables = @import("tables.zig");
pub const forms = @import("forms.zig");
pub const media = @import("media.zig");
const internal = @import("internal.zig");

// --- containers -----------------------------------------------------------
pub const DivArgs = containers.DivArgs;
pub const div = containers.div;
pub const SpanArgs = containers.SpanArgs;
pub const span = containers.span;
pub const HrArgs = containers.HrArgs;
pub const hr = containers.hr;

// --- text -----------------------------------------------------------------
/// The argument shape of the text-level tags (`p`, headings, runs).
pub const InlineArgs = internal.InlineArgs;
pub const p = text.p;
pub const heading = text.heading;
pub const h1 = text.h1;
pub const h2 = text.h2;
pub const h3 = text.h3;
pub const h4 = text.h4;
pub const h5 = text.h5;
pub const h6 = text.h6;
pub const br = text.br;
pub const LinkArgs = text.LinkArgs;
pub const a = text.a;
pub const strong = text.strong;
pub const b = text.b;
pub const em = text.em;
pub const i = text.i;
pub const u = text.u;
pub const s = text.s;
pub const code = text.code;

// --- lists ----------------------------------------------------------------
pub const ListArgs = lists.ListArgs;
pub const ul = lists.ul;
pub const ol = lists.ol;
pub const LiArgs = lists.LiArgs;
pub const li = lists.li;

// --- tables ---------------------------------------------------------------
pub const TableArgs = tables.TableArgs;
pub const table = tables.table;
pub const RowArgs = tables.RowArgs;
pub const tr = tables.tr;
pub const CellArgs = tables.CellArgs;
pub const td = tables.td;
pub const th = tables.th;

// --- forms ----------------------------------------------------------------
pub const InputArgs = forms.InputArgs;
pub const input = forms.input;

// --- media ----------------------------------------------------------------
pub const ImgArgs = media.ImgArgs;
pub const img = media.img;
