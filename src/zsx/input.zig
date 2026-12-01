//! The zsx-side adapter behind a TSX `<Input>` / `<Textarea>` node.
//!
//! The editing itself lives in `components.field` (the same state,
//! handlers and rendering every native editor uses). What this file adds
//! is the TSX controlled-value protocol: the buffer is mirrored into the
//! TSX store - a local edit posts the new text to the engine thread
//! (`__zsx_input`), the runtime stores it in a signal, and the committed
//! value comes back - an echo the sync recognizes through its
//! pending-post log and ignores, while a different value (a sample query
//! loaded from the sidebar) is adopted with the caret moved to the end.
//!
//! This replaces the earlier design where the JS runtime kept the editing
//! state and the bridge forwarded char / key / mouse events: JS has no
//! access to glyph positions, so clicks could not place the caret and
//! there was no clipboard or undo.

const std = @import("std");
const zui = @import("zui");
const element_mod = zui.element;
const field_mod = @import("components").field;

const Host = @import("host.zig").Host;

/// One TSX field's persistent state, owned by the `Host` (keyed by the
/// node's `key` prop) so it survives reconciliation - the text the user
/// typed must not reset when a commit rebuilds the tree.
pub const EditorState = struct {
    alloc: std.mem.Allocator,
    host: *Host,

    field: field_mod.State,
    sync: field_mod.Sync,

    /// Refreshed on every build from the committed node.
    on_input: u32 = 0,
    on_submit: u32 = 0,

    fn deinit(self: *EditorState) void {
        self.field.deinit();
        self.sync.deinit();
    }

    // --- the hooks (field -> TSX store) ---------------------------------

    fn editThunk(ctx: *anyopaque, f: *field_mod.State) void {
        const self: *EditorState = @ptrCast(@alignCast(ctx));
        if (self.on_input != 0) {
            self.sync.notePosted(f.buf.items);
            self.host.postInputText(self.on_input, f.buf.items);
        }
    }

    fn submitThunk(ctx: *anyopaque, _: *field_mod.State) void {
        const self: *EditorState = @ptrCast(@alignCast(ctx));
        if (self.on_submit != 0) self.host.postEvent(self.on_submit);
    }

    // --- the controlled value (TSX store -> field) ----------------------

    /// Apply the committed `value` unless it is already on screen, is the
    /// echo of one of our own edits, or is a commit we already reconciled
    /// (stale). Runs on every render; the checks make it a no-op in the
    /// steady state. The echo checks matter: the engine thread's commit
    /// lags a frame or two behind a local edit, and without them a value
    /// from before (or interleaved between) our keystrokes would clobber
    /// the editing the moment it happens.
    pub fn syncValue(self: *EditorState, value: []const u8) void {
        if (!self.sync.shouldAdopt(self.field.buf.items, value)) return;
        self.field.adopt(value);
        self.sync.noteSeen(value);
    }
};

/// Persistent editor states, one per `key` prop, owned by the host. States
/// of inputs that left the tree stay (small, and the app usually has one
/// editor); they are freed with the host.
pub const Registry = struct {
    map: std.StringHashMapUnmanaged(*EditorState) = .empty,

    pub fn getOrCreate(self: *Registry, alloc: std.mem.Allocator, key: []const u8, host: *Host) *EditorState {
        if (self.map.get(key)) |st| return st;
        const st = alloc.create(EditorState) catch @panic("zsx: out of memory");
        st.* = .{
            .alloc = alloc,
            .host = host,
            .field = field_mod.State.init(alloc),
            .sync = field_mod.Sync.init(alloc),
        };
        st.field.hooks = .{ .ctx = st, .on_edit = EditorState.editThunk, .on_submit = EditorState.submitThunk };
        const key_copy = alloc.dupe(u8, key) catch @panic("zsx: out of memory");
        self.map.put(alloc, key_copy, st) catch @panic("zsx: out of memory");
        return st;
    }

    pub fn deinit(self: *Registry, alloc: std.mem.Allocator) void {
        var it = self.map.iterator();
        while (it.next()) |e| {
            e.value_ptr.*.deinit();
            alloc.destroy(e.value_ptr.*);
            alloc.free(e.key_ptr.*);
        }
        self.map.deinit(alloc);
    }
};

// ----------------------------------------------------------------------
// The component
// ----------------------------------------------------------------------

pub const Props = struct {
    st: *EditorState,
    /// The committed value (the controlled `value` prop).
    value: []const u8,
    /// The container style: background / padding / color / fontSize /
    /// fontFamily flow through (TSX `style`, or the `fontFamily` prop
    /// the bridge folds in) - rows render at the given family, defaulting
    /// to `Consolas`.
    style: element_mod.Style,
    placeholder: []const u8,
    autofocus: bool,
    /// Keep the focus through clicks on non-focusable content (a composer).
    sticky_focus: bool = false,
};

/// The component element the bridge drops into the tree.
pub fn component(ctx: *zui.Context, args: Props) element_mod.Element {
    return ctx.componentProps("zsxInput", args, render);
}

fn render(ctx: *zui.Context, props: Props) element_mod.Element {
    const st = props.st;
    st.syncValue(props.value);
    return field_mod.render(ctx, &st.field, .{
        .style = props.style,
        .placeholder = props.placeholder,
        .autofocus = props.autofocus,
        .sticky_focus = props.sticky_focus,
    });
}
