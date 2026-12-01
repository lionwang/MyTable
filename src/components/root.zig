//! components - shared UI components for MyTable apps.
//!
//! This file is the module's aggregation root and its export surface: the
//! build wires the `components` module here, and everything a consumer may
//! touch is re-exported below - when the module is packaged or exported as
//! a shared library, this is the contract that ships.
//!
//! This module sits *above* `zui` (and above `zsx`): pieces of interface
//! that more than one app needs, but that belong to neither the framework
//! nor the TSX runtime. The first such piece is `editor`, the text /
//! caret / selection / undo model behind every multiline editor in the
//! project - the zsx `<Input>` bridge (`zsx/input.zig`) and the SQL
//! editor (`components/sql_editor.zig`) both build on it, which is where
//! the code lived duplicated before the split.
//!
//! The model is deliberately free of `zui` imports (no elements, no
//! rendering): it is pure text geometry plus buffer edits, so any consumer
//! - TSX-driven or native - can use it as-is.

/// The module version, bumped with breaking changes to the export surface.
pub const version = "0.1.0";

/// The editor text model: `Caret`, `Selection`, `History`, line / offset
/// geometry, UTF-16 conversion (Skia's glyph indexing) and the shared
/// buffer edits (insert / backspace / delete-forward / selection cut).
pub const editor = @import("editor.zig");

// --- the components -----------------------------------------------------
//
// Everything below renders zui elements. `ui.render` is the registry the
// zsx bridge delegates unknown TSX node types to; the rest are the native
// entry points (and the registry's implementations).

/// The component registry: JSON node -> native component, plus the `Sink`
/// callback interface and the JSON property helpers.
pub const ui = @import("ui.zig");
/// The editable text field: shared state, key/mouse handling, rendering
/// and the controlled-value sync behind `input` / `textarea` / the SQL
/// editor.
pub const field = @import("field.zig");
/// Single-line (`input`) and multi-line (`textarea`) fields over
/// `field.State`.
pub const input = @import("input_field.zig");
/// Push button, image (file reading with a path cache) and canvas (draw
/// primitives) - the JSON-prop adapters over the zui widgets.
pub const basic = @import("basic.zig");
/// The SQL editor: syntax highlighting, completion popup, line gutter.
pub const sql_editor = @import("sql_editor.zig");
/// The split panel: two panes and a draggable divider.
pub const split = @import("split.zig");
/// Line / bar / pie chart panels over zui's chart widgets.
pub const chart = @import("chart.zig");
/// The text primitives: `P` (paragraph) and `Span` (inline run).
pub const text = @import("text.zig");
/// Read-only selectable text (`SelectableText`): drag to select, right-click
/// copy; used by the result dock's command / error messages.
pub const selectable_text = @import("selectable_text.zig");
/// The scroll container (vertical / horizontal; pin bottom for logs).
pub const scroll = @import("scroll.zig");
/// The data table: header, zebra rows, truncation, scrolling body.
pub const table = @import("table.zig");
/// The form: labeled fields whose submit gesture collects the values into
/// JSON (native) or rewires the TSX submit handlers.
pub const form = @import("form.zig");
/// The one-time-code field behind the TSX `<InputOTP>`: a row of
/// single-character slots with a centered caret and an active-slot ring.
pub const otp = @import("otp.zig");
