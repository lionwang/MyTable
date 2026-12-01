//! TSF (Text Services Framework) bridge — the Chrome-style IME integration.
//!
//! GLFW windows are "TSF unaware": Windows runs input methods for them
//! through CUAS (Cicero Unaware Application Support), which positions the
//! candidate window wherever its internal proxy thinks the text is - and
//! ignores everything the app pins through IMM32 (verified live: the
//! candidate form / composition form / font / char-position responses are
//! all read but never used for placement). The fix is what Chrome, Qt and
//! Electron do: become a TSF application. The IME (WeaselTSF, MS Pinyin,
//! Sogou - all TSF text services) then asks THIS store where the
//! composition characters are (`GetTextExt`), and the candidate window
//! follows the caret exactly.
//!
//! Scope (deliberately minimal, Chromium's TSFTextStore as the reference):
//!  - one document: the focused text field's buffer, addressed in UTF-16
//!    code units (TSF's ACP = "application character position");
//!  - `GetTextExt` answers with the glyph band of the queried position
//!    (what the candidate window anchors on);
//!  - the IME's composition edits arrive as store `SetText` calls and are
//!    applied to the field (the preedit in, the committed hanzi replacing
//!    it);
//!  - keystrokes are routed through `ITfKeystrokeMgr` - keys the IME eats
//!    never reach the app (that is what makes composition work).
//!
//! Everything is fail-safe: if activation fails at any point the bridge
//! stays inactive and the app keeps the legacy IMM32 behavior.

const std = @import("std");
const builtin = @import("builtin");
const win32 = @import("win32.zig");
const ime = @import("ime.zig");

const builtin_os = builtin.os.tag;

const HRESULT = i32;
const ULONG = u32;
const LONG = i32;
const BOOL = i32;
const DWORD = u32;

const S_OK: HRESULT = 0;
const E_NOTIMPL: HRESULT = @bitCast(@as(u32, 0x8000_4001));
const E_FAIL: HRESULT = @bitCast(@as(u32, 0x8000_4008));
const E_INVALIDARG: HRESULT = @bitCast(@as(u32, 0x8007_0057));

const COINIT_APARTMENTTHREADED: u32 = 0x2;
const CLSCTX_INPROC_SERVER: u32 = 0x1;

pub const GUID = win32.GUID;

fn eqlGuid(a: GUID, b: GUID) bool {
    return a.Data1 == b.Data1 and a.Data2 == b.Data2 and a.Data3 == b.Data3 and
        std.mem.eql(u8, &a.Data4, &b.Data4);
}
const HWND = win32.HWND;

fn guid(d1: u32, d2: u16, d3: u16, tail: [8]u8) GUID {
    return .{ .Data1 = d1, .Data2 = d2, .Data3 = d3, .Data4 = tail };
}

// GUIDs from the Windows SDK headers (msctf.h / textstor.h,
// MIDL_INTERFACE attributes).
const iid_iunknown = guid(0x00000000, 0x0000, 0x0000, .{ 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 });
const clsid_tf_thread_mgr = guid(0x529A9E6B, 0x6587, 0x4F23, .{ 0xAB, 0x9E, 0x9C, 0x7D, 0x68, 0x3E, 0x3C, 0x50 });
const iid_itf_thread_mgr = guid(0xAA80E801, 0x2021, 0x11D2, .{ 0x93, 0xE0, 0x00, 0x60, 0xB0, 0x67, 0xB8, 0x6E });
const iid_itf_document_mgr = guid(0xAA80E7F4, 0x2021, 0x11D2, .{ 0x93, 0xE0, 0x00, 0x60, 0xB0, 0x67, 0xB8, 0x6E });
const iid_itf_context = guid(0xAA80E7FD, 0x2021, 0x11D2, .{ 0x93, 0xE0, 0x00, 0x60, 0xB0, 0x67, 0xB8, 0x6E });
const iid_itf_keystroke_mgr = guid(0xAA80E7F0, 0x2021, 0x11D2, .{ 0x93, 0xE0, 0x00, 0x60, 0xB0, 0x67, 0xB8, 0x6E });
const iid_itf_text_store_acp = guid(0x28888FE3, 0xC2A0, 0x483A, .{ 0xA3, 0xEA, 0x8C, 0xB1, 0xCE, 0x51, 0xFF, 0x3D });
const iid_itf_text_store_acp_sink = guid(0x22D44C94, 0xA419, 0x4542, .{ 0xA2, 0x72, 0xAE, 0x26, 0x09, 0x3E, 0xCE, 0xCF });
const iid_itf_context_owner_composition_sink = guid(0x5F20AA40, 0xB57A, 0x4F34, .{ 0x96, 0xAB, 0x35, 0x76, 0xF3, 0x77, 0xCC, 0x79 });
const iid_itf_source = guid(0x4EA48A35, 0x60AE, 0x446F, .{ 0x8F, 0xD6, 0xE6, 0xA8, 0xD8, 0x24, 0x59, 0xF7 });

const TS_AE_END: LONG = 2;
const TS_E_SYNCHRONOUS: HRESULT = @bitCast(@as(u32, 0x8004_0208));
const TS_LF_READ: DWORD = 0x1;
const TS_LF_READWRITE: DWORD = 0x2;

// ---- crash-forensics call log -------------------------------------------
// Every store entry point logs BEFORE its body runs, so the tail of the
// trace file names the call that was in flight when a fault happened
// inside the IME's edit-session plumbing.

var call_seq: u32 = 0;

fn slog(comptime fmt: []const u8, args: anytype) void {
    call_seq +%= 1;
    ime.trace("tsf[{d:0>5}] " ++ fmt, .{call_seq} ++ args);
}

const IUnknownVtbl = extern struct {
    QueryInterface: *const fn (*anyopaque, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    AddRef: *const fn (*anyopaque) callconv(.c) ULONG,
    Release: *const fn (*anyopaque) callconv(.c) ULONG,
};

// ---- called-side interface vtables (prefixes: only what we invoke) ----

const ITfThreadMgr = opaque {};
const ITfThreadMgrFullVtbl = extern struct {
    QueryInterface: *const fn (*ITfThreadMgr, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    AddRef: *const fn (*ITfThreadMgr) callconv(.c) ULONG,
    Release: *const fn (*ITfThreadMgr) callconv(.c) ULONG,
    Activate: *const fn (*ITfThreadMgr, *i32) callconv(.c) HRESULT,
    Deactivate: *const fn (*ITfThreadMgr) callconv(.c) HRESULT,
    CreateDocumentMgr: *const fn (*ITfThreadMgr, *?*ITfDocumentMgr) callconv(.c) HRESULT,
    EnumDocumentMgrs: *const fn (*ITfThreadMgr, *?*anyopaque) callconv(.c) HRESULT,
    GetFocus: *const fn (*ITfThreadMgr, *?*ITfDocumentMgr) callconv(.c) HRESULT,
    SetFocus: *const fn (*ITfThreadMgr, *ITfDocumentMgr) callconv(.c) HRESULT,
    AssociateFocus: *const fn (*ITfThreadMgr, HWND, *ITfDocumentMgr, *?*ITfDocumentMgr) callconv(.c) HRESULT,
};
const ITfDocumentMgr = opaque {};
const ITfContext = opaque {};
const ITfContextVtbl = extern struct {
    QueryInterface: *const fn (*ITfContext, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    AddRef: *const fn (*ITfContext) callconv(.c) ULONG,
    Release: *const fn (*ITfContext) callconv(.c) ULONG,
    RequestEditSession: *const fn (*ITfContext, i32, *anyopaque, DWORD, *HRESULT) callconv(.c) HRESULT,
    InWriteSession: *const fn (*ITfContext, i32, *BOOL) callconv(.c) HRESULT,
    GetSelection: *const fn (*ITfContext, i32, ULONG, ULONG, *?*anyopaque, *ULONG) callconv(.c) HRESULT,
    SetSelection: *const fn (*ITfContext, i32, ULONG, *?*anyopaque) callconv(.c) HRESULT,
    GetStart: *const fn (*ITfContext, i32, *?*anyopaque) callconv(.c) HRESULT,
    GetEnd: *const fn (*ITfContext, i32, *?*anyopaque) callconv(.c) HRESULT,
    GetActiveView: *const fn (*ITfContext, *?*anyopaque) callconv(.c) HRESULT,
    EnumViews: *const fn (*ITfContext, *?*anyopaque) callconv(.c) HRESULT,
    GetStatus: *const fn (*ITfContext, *TS_STATUS) callconv(.c) HRESULT,
    GetProperty: *const fn (*ITfContext, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    GetAppProperty: *const fn (*ITfContext, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    TrackProperties: *const fn (*ITfContext, ?*anyopaque, ULONG, ?*anyopaque, ULONG, DWORD) callconv(.c) HRESULT,
    EnumProperties: *const fn (*ITfContext, i32, *?*anyopaque) callconv(.c) HRESULT,
    GetDocumentMgr: *const fn (*ITfContext, *?*ITfDocumentMgr) callconv(.c) HRESULT,
    CreateRangeBackup: *const fn (*ITfContext, i32, *anyopaque, *?*anyopaque) callconv(.c) HRESULT,
};
const ITfKeystrokeMgr = opaque {};
const ITfSource = opaque {};
const ITfTextStoreACPSink = opaque {};

const ITfThreadMgrVtbl = extern struct {
    QueryInterface: *const fn (*ITfThreadMgr, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    AddRef: *const fn (*ITfThreadMgr) callconv(.c) ULONG,
    Release: *const fn (*ITfThreadMgr) callconv(.c) ULONG,
    Activate: *const fn (*ITfThreadMgr, *i32) callconv(.c) HRESULT,
    Deactivate: *const fn (*ITfThreadMgr) callconv(.c) HRESULT,
    CreateDocumentMgr: *const fn (*ITfThreadMgr, *?*ITfDocumentMgr) callconv(.c) HRESULT,
    EnumDocumentMgrs: *const fn (*ITfThreadMgr, *?*anyopaque) callconv(.c) HRESULT,
    GetFocus: *const fn (*ITfThreadMgr, *?*ITfDocumentMgr) callconv(.c) HRESULT,
    SetFocus: *const fn (*ITfThreadMgr, *ITfDocumentMgr) callconv(.c) HRESULT,
};

const ITfDocumentMgrVtbl = extern struct {
    QueryInterface: *const fn (*ITfDocumentMgr, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    AddRef: *const fn (*ITfDocumentMgr) callconv(.c) ULONG,
    Release: *const fn (*ITfDocumentMgr) callconv(.c) ULONG,
    CreateContext: *const fn (*ITfDocumentMgr, i32, DWORD, *anyopaque, *?*ITfContext, *i32) callconv(.c) HRESULT,
    Push: *const fn (*ITfDocumentMgr, *ITfContext, DWORD) callconv(.c) HRESULT,
    Pop: *const fn (*ITfDocumentMgr, DWORD) callconv(.c) HRESULT,
};

const ITfKeystrokeMgrVtbl = extern struct {
    QueryInterface: *const fn (*ITfKeystrokeMgr, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    AddRef: *const fn (*ITfKeystrokeMgr) callconv(.c) ULONG,
    Release: *const fn (*ITfKeystrokeMgr) callconv(.c) ULONG,
    AdviseKeyEventSink: *const fn (*ITfKeystrokeMgr, i32, *anyopaque, BOOL) callconv(.c) HRESULT,
    UnadviseKeyEventSink: *const fn (*ITfKeystrokeMgr, i32) callconv(.c) HRESULT,
    GetForeground: *const fn (*ITfKeystrokeMgr, *i32) callconv(.c) HRESULT,
    TestKeyDown: *const fn (*ITfKeystrokeMgr, usize, isize, *BOOL) callconv(.c) HRESULT,
    TestKeyUp: *const fn (*ITfKeystrokeMgr, usize, isize, *BOOL) callconv(.c) HRESULT,
    KeyDown: *const fn (*ITfKeystrokeMgr, usize, isize, *BOOL) callconv(.c) HRESULT,
    KeyUp: *const fn (*ITfKeystrokeMgr, usize, isize, *BOOL) callconv(.c) HRESULT,
};

const ITfSourceVtbl = extern struct {
    QueryInterface: *const fn (*ITfSource, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    AddRef: *const fn (*ITfSource) callconv(.c) ULONG,
    Release: *const fn (*ITfSource) callconv(.c) ULONG,
    AdviseSink: *const fn (*ITfSource, *const GUID, *anyopaque, *u32) callconv(.c) HRESULT,
    UnadviseSink: *const fn (*ITfSource, u32) callconv(.c) HRESULT,
};

// ---- TS structures (textstor.h) ----

const TS_STATUS = extern struct { dwDynamicFlags: DWORD = 0, dwStaticFlags: DWORD = 0 };
const TS_TEXTCHANGE = extern struct { acpStart: LONG = 0, acpOldEnd: LONG = 0, acpNewEnd: LONG = 0 };
const TS_SELECTIONSTYLE = extern struct { ase: LONG = TS_AE_END, fInterimChar: BOOL = 0 };
const TS_SELECTION_ACP = extern struct { acpStart: LONG = 0, acpEnd: LONG = 0, style: TS_SELECTIONSTYLE = .{} };

// ---- the document host: the active text field's model ----

/// The bridge between the store (COM, here in zui) and the active text
/// field's document (the editor model, in components). All positions are
/// UTF-16 code unit offsets into the field's buffer. Registered by the
/// focused field's render; the last focused field wins.
pub const Host = struct {
    ctx: *anyopaque,
    /// The document's UTF-16 length.
    docLen16: *const fn (*anyopaque) LONG,
    /// Copy doc text [start, end) into `out` (UTF-16); returns the count.
    copyText16: *const fn (*anyopaque, LONG, LONG, [*]u16, usize) usize,
    /// Replace doc text [start, end) with `text16` - the IME's composition
    /// edits (the preedit) and commits both arrive here.
    replace16: *const fn (*anyopaque, LONG, LONG, []const u16) void,
    /// The insertion point's ACP.
    caret16: *const fn (*anyopaque) LONG,
    /// Move the insertion point.
    setCaret16: *const fn (*anyopaque, LONG) void,
};

pub var host: ?Host = null;

pub fn setHost(h: ?Host) void {
    host = h;
}

// ---- the COM store ------------------------------------------------------

var store_ref: ULONG = 1;
var sink_ptr: ?*anyopaque = null;
var hwnd_store: HWND = null;

var thread_mgr: ?*ITfThreadMgr = null;
var doc_mgr: ?*ITfDocumentMgr = null;
var context: ?*ITfContext = null;
var keymgr: ?*ITfKeystrokeMgr = null;
var client_id: i32 = 0;
var comp_sink_cookie: u32 = 0;

pub var active: bool = false;

extern "ole32" fn CoInitializeEx(reserved: ?*anyopaque, model: u32) callconv(.c) HRESULT;
extern "ole32" fn CoCreateInstance(clsid: *const GUID, outer: ?*anyopaque, ctx: u32, riid: *const GUID, out: *?*anyopaque) callconv(.c) HRESULT;
extern "user32" fn ClientToScreen(hwnd: HWND, pt: *win32.POINT) callconv(.c) i32;

// The store object: its first field is the ITextStoreACP vtable pointer,
// so casting the object to the interface works per the COM ABI. The
// composition sink is a SEPARATE object (its own vtable first): TSF calls
// its slots by position, and a shared object would dispatch the sink's
// OnStartComposition into the store's AdviseSink.
const Store = extern struct {
    store_vtbl: *const ITextStoreACPVtbl,
    refcount: ULONG,
};

var store_instance = Store{
    .store_vtbl = &itf_text_store_acp_vtbl,
    .refcount = 1,
};

const CompSink = extern struct {
    vtbl: *const ITfContextOwnerCompositionSinkVtbl,
};

var comp_sink_instance = CompSink{
    .vtbl = &itf_context_owner_composition_sink_vtbl,
};

fn storeQueryInterface(self: *anyopaque, riid: *const GUID, out: *?*anyopaque) callconv(.c) HRESULT {
    if (eqlGuid(riid.*, iid_iunknown) or eqlGuid(riid.*, iid_itf_text_store_acp)) {
        out.* = self;
        _ = storeAddRef(self);
        return S_OK;
    }
    out.* = null;
    return E_FAIL;
}

fn storeAddRef(self: *anyopaque) callconv(.c) ULONG {
    _ = self;
    store_instance.refcount += 1;
    return store_instance.refcount;
}

fn storeRelease(self: *anyopaque) callconv(.c) ULONG {
    _ = self;
    if (store_instance.refcount > 0) store_instance.refcount -= 1;
    return store_instance.refcount;
}

/// Hold the advised sink with a real reference. msctf hands us a refcounted
/// object; storing a bare pointer let it be freed underneath us, and the
/// next `OnLockGranted` dispatch (weasel's edit session) then ran on freed
/// memory - the weasel.dll crash this bridge was disabled for.
var sink_refs: ULONG = 0;

fn releaseSink() void {
    const s = sink_ptr orelse return;
    sink_ptr = null;
    if (sink_refs == 0) return;
    const vtbl: *const IUnknownVtbl = @as(**IUnknownVtbl, @ptrCast(@alignCast(s))).*;
    _ = vtbl.Release(s);
    sink_refs -= 1;
}

fn storeAdviseSink(self: *anyopaque, riid: *const GUID, punk: ?*anyopaque, cookie: ?*u32) callconv(.c) HRESULT {
    _ = self;
    slog("AdviseSink riid={x} punk={x} cookie_ptr={x}", .{
        riid.Data1, @intFromPtr(punk), @intFromPtr(cookie),
    });
    // CUAS (textinputframework.dll) advises its sink during Push with the
    // literal integer 0x1f in the cookie pointer slot - writing through it
    // faults immediately. Only real out-params (a plausible address) get
    // the cookie; UnadviseSink tolerates an unknown cookie.
    const valid_cookie = if (cookie) |c| @intFromPtr(c) >= 0x10000 else false;
    if (valid_cookie) cookie.?.* = 0;
    if (!eqlGuid(riid.*, iid_itf_text_store_acp_sink)) {
        slog("AdviseSink -> E_INVALIDARG (iid)", .{});
        return E_INVALIDARG;
    }
    const p = punk orelse return E_INVALIDARG;
    releaseSink(); // re-advise replaces the old sink
    const vtbl: *const IUnknownVtbl = @as(**IUnknownVtbl, @ptrCast(@alignCast(p))).*;
    _ = vtbl.AddRef(p);
    sink_refs += 1;
    sink_ptr = p;
    if (valid_cookie) cookie.?.* = 1;
    slog("AdviseSink -> S_OK cookie=1 (AddRef'd)", .{});
    return S_OK;
}

fn storeUnadviseSink(self: *anyopaque, punk: ?*anyopaque) callconv(.c) HRESULT {
    _ = self;
    slog("UnadviseSink punk={x} match={}", .{ @intFromPtr(punk), sink_ptr == punk });
    if (sink_ptr == punk) releaseSink();
    return S_OK;
}

var store_lock_flags: DWORD = 0;

fn storeRequestLock(self: *anyopaque, flags: DWORD, phr: *HRESULT) callconv(.c) HRESULT {
    _ = self;
    slog("RequestLock flags={x} (read={d} write={d} sync={d})", .{
        flags,
        @intFromBool(flags & TS_LF_READ != 0),
        @intFromBool(flags & TS_LF_READWRITE != 0),
        @intFromBool((flags & 0x4) != 0), // TF_ES_SYNC lives in the same word per msctf
    });
    // Always grant: weasel's own edit sessions nest (a session inside
    // OnLockGranted requests another lock), and denying them wedges the
    // IME - its later sessions stop running and the candidate window
    // freezes at a stale position. The store methods are reentrant-safe.
    phr.* = S_OK;
    const s = sink_ptr orelse {
        slog("RequestLock -> S_OK but NO SINK (nothing granted!)", .{});
        return S_OK;
    };
    const sink: *ITfTextStoreACPSink = @ptrCast(@alignCast(s));
    const sv: *ITfTextStoreACPSinkVtbl = @as(**ITfTextStoreACPSinkVtbl, @ptrCast(@alignCast(sink))).*;
    slog("OnLockGranted flags={x} -> entering", .{flags});
    sv.OnLockGranted(sink, flags);
    slog("OnLockGranted flags={x} <- returned", .{flags});
    return S_OK;
}

fn storeGetStatus(self: *anyopaque, status: *TS_STATUS) callconv(.c) HRESULT {
    _ = self;
    status.* = .{};
    slog("GetStatus -> dynamic={x} static={x}", .{ status.dwDynamicFlags, status.dwStaticFlags });
    return S_OK;
}

fn storeQueryInsert(self: *anyopaque, start: LONG, end: LONG, cch: ULONG, out_start: *LONG, out_end: *LONG) callconv(.c) HRESULT {
    _ = self;
    out_start.* = start;
    out_end.* = end + @as(LONG, @intCast(cch));
    slog("QueryInsert start={d} end={d} cch={d} -> ({d},{d})", .{ start, end, cch, out_start.*, out_end.* });
    return S_OK;
}

fn storeGetSelection(self: *anyopaque, index: ULONG, count: ULONG, out: [*]TS_SELECTION_ACP, fetched: *ULONG) callconv(.c) HRESULT {
    _ = self;
    // Always report exactly one selection: consumers (weasel.dll included)
    // read out[0] without checking the fetched count. Tolerate any index:
    // a zero-fetch success leaves caller-owned out[0] uninitialized, and
    // downstream range math on that garbage is exactly the kind of fault
    // that surfaced inside weasel.dll.
    var caret: LONG = 0;
    if (host) |h| caret = h.caret16(h.ctx);
    var written: ULONG = 0;
    if (count > 0) {
        out[0] = .{ .acpStart = caret, .acpEnd = caret, .style = .{ .ase = TS_AE_END, .fInterimChar = 0 } };
        written = 1;
    }
    fetched.* = written;
    slog("GetSelection index={x} count={d} -> caret={d} fetched={d}", .{ index, count, caret, fetched.* });
    return S_OK;
}

fn storeSetSelection(self: *anyopaque, count: ULONG, selections: [*]const TS_SELECTION_ACP) callconv(.c) HRESULT {
    _ = self;
    slog("SetSelection count={d}", .{count});
    if (count == 0) return S_OK;
    if (host) |h| h.setCaret16(h.ctx, selections[0].acpEnd);
    return S_OK;
}

const TS_RT_PLAIN: ULONG = 0;

fn storeGetText(self: *anyopaque, start: LONG, end: LONG, out: [*]u16, cap: ULONG, got: *ULONG, run: ?*anyopaque, run_cap: ULONG, run_got: ?*ULONG, next: ?*LONG) callconv(.c) HRESULT {
    _ = self;
    got.* = 0;
    if (run_got) |rg| rg.* = 0;
    if (next) |n| n.* = start;
    if (cap == 0) return S_OK;
    const h = host orelse {
        slog("GetText start={d} end={d} cap={d} -> no host", .{ start, end, cap });
        return S_OK;
    };
    const len = h.docLen16(h.ctx);
    const s: LONG = @max(start, 0);
    // acpEnd < 0 (CUAS sends -1) means "through the end of the document".
    const e: LONG = if (end < 0) len else @min(end, len);
    slog("GetText start={d} end={d} cap={d} len={d} clamped=({d},{d})", .{ start, end, cap, len, s, e });
    if (e <= s) return S_OK;
    const n = h.copyText16(h.ctx, s, e, out, cap);
    got.* = @intCast(n);
    if (next) |nx| nx.* = s + @as(LONG, @intCast(n));
    // One plain run covering the returned text: the contract pairs the
    // plain-text count with run info, and weasel.dll iterates the runs.
    // Zero counts as ZERO runs - a run of length 0 sends run iterators
    // (weasel's included) into unchecked territory.
    if (n > 0 and run_cap != 0) {
        if (run) |r| {
            const TSRunInfo = extern struct { uCount: ULONG, type: ULONG };
            const runi: *TSRunInfo = @ptrCast(@alignCast(r));
            runi.* = .{ .uCount = @intCast(n), .type = TS_RT_PLAIN };
            if (run_got) |rg| rg.* = 1;
        }
    }
    slog("GetText -> got={d} runs={d}", .{ got.*, if (run_got) |rg| rg.* else 0 });
    return S_OK;
}

fn storeSetText(self: *anyopaque, flags: DWORD, start: LONG, end: LONG, text: [*]const u16, cch: ULONG, change: ?*TS_TEXTCHANGE) callconv(.c) HRESULT {
    _ = self;
    slog("SetText flags={x} start={d} end={d} cch={d} change_ptr={}", .{ flags, start, end, cch, change != null });
    const h = host orelse return E_FAIL;
    h.replace16(h.ctx, start, end, text[0..cch]);
    if (change) |c| {
        c.* = .{ .acpStart = start, .acpOldEnd = end, .acpNewEnd = start + @as(LONG, @intCast(cch)) };
    }
    return S_OK;
}

fn storeGetEnd(self: *anyopaque, out: *LONG) callconv(.c) HRESULT {
    _ = self;
    out.* = if (host) |h| h.docLen16(h.ctx) else 0;
    slog("GetEndACP -> {d}", .{out.*});
    return S_OK;
}

fn storeGetActiveView(self: *anyopaque, out: *i32) callconv(.c) HRESULT {
    _ = self;
    out.* = 0;
    slog("GetActiveView -> 0", .{});
    return S_OK;
}

/// The glyph band of the composition anchor, in window-client physical
/// pixels. Registered by the focused field s render every frame - NOT by
/// tree scanning, which goes stale the moment the caret moves to a row
/// whose marker/caret-bar rect does not match the scan (blink, scroll).
pub var anchor: ?win32.RECT = null;

pub fn setAnchor(r: win32.RECT) void {
    if (!std.meta.eql(anchor, r)) {
        ime.trace("tsf: setAnchor ({d},{d})\n", .{ r.left, r.top });
    }
    anchor = r;
}

fn anchorScreenRect(hwnd: HWND) ?win32.RECT {
    const band = anchor orelse return null;
    var origin: win32.POINT = .{};
    _ = ClientToScreen(hwnd, &origin);
    return .{
        .left = origin.x + band.left,
        .top = origin.y + band.top,
        .right = origin.x + @max(band.right, band.left + 2),
        .bottom = origin.y + band.bottom,
    };
}

fn storeGetTextExt(self: *anyopaque, view: i32, start: LONG, end: LONG, rect: *win32.RECT, clipped: *BOOL) callconv(.c) HRESULT {
    _ = self;
    _ = view;
    // No anchor yet (the field has not rendered): an empty rect with S_OK
    // reads as "position unknown" downstream; E_FAIL makes some hosts
    // dereference garbage.
    rect.* = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    clipped.* = 1;
    if (anchorScreenRect(hwnd_store)) |r| {
        rect.* = r;
        clipped.* = 0;
    }
    slog("GetTextExt start={d} end={d} -> ({d},{d})-({d},{d}) clipped={d}", .{
        start, end, rect.left, rect.top, rect.right, rect.bottom, clipped.*,
    });
    return S_OK;
}

fn storeGetScreenExt(self: *anyopaque, view: i32, rect: *win32.RECT) callconv(.c) HRESULT {
    _ = self;
    _ = view;
    rect.* = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    if (anchorScreenRect(hwnd_store)) |r| rect.* = r;
    slog("GetScreenExt -> ({d},{d})-({d},{d})", .{ rect.left, rect.top, rect.right, rect.bottom });
    return S_OK;
}

fn storeGetWnd(self: *anyopaque, view: i32, out: *HWND) callconv(.c) HRESULT {
    _ = self;
    _ = view;
    out.* = hwnd_store;
    slog("GetWnd -> {x}", .{@intFromPtr(out.*)});
    return S_OK;
}

fn storeGetACPFromPoint(self: *anyopaque, view: i32, pt: win32.POINT, flags: DWORD, out: *LONG) callconv(.c) HRESULT {
    _ = self;
    _ = view;
    _ = flags;
    // Mouse position to ACP: only the IME's own UI uses it; report the
    // insertion point.
    if (host) |h| {
        out.* = h.caret16(h.ctx);
        slog("GetACPFromPoint pt=({d},{d}) -> {d}", .{ pt.x, pt.y, out.* });
        return S_OK;
    }
    slog("GetACPFromPoint -> E_FAIL (no host)", .{});
    return E_FAIL;
}

fn storeGetFormattedText(self: *anyopaque, start: LONG, end: LONG, out: *?*anyopaque) callconv(.c) HRESULT {
    _ = self;
    _ = start;
    _ = end;
    out.* = null;
    return E_NOTIMPL;
}

fn storeGetEmbedded(self: *anyopaque, pos: LONG, svc: GUID, format: GUID, out: *?*anyopaque) callconv(.c) HRESULT {
    _ = self;
    _ = pos;
    _ = svc;
    _ = format;
    out.* = null;
    return E_NOTIMPL;
}

fn storeQueryInsertEmbedded(self: *anyopaque, svc: ?*const GUID, format: ?*const GUID, ok: *BOOL) callconv(.c) HRESULT {
    _ = self;
    _ = svc;
    _ = format;
    ok.* = 0;
    return S_OK;
}

fn storeInsertEmbedded(self: *anyopaque, flags: DWORD, start: LONG, end: LONG, obj: *anyopaque, change: *TS_TEXTCHANGE) callconv(.c) HRESULT {
    _ = self;
    _ = flags;
    _ = start;
    _ = end;
    _ = obj;
    change.* = .{};
    return E_NOTIMPL;
}

fn storeInsertTextAtSelection(self: *anyopaque, flags: DWORD, text: [*]const u16, cch: ULONG, change: *TS_TEXTCHANGE) callconv(.c) HRESULT {
    _ = self;
    slog("InsertTextAtSelection flags={x} cch={d}", .{ flags, cch });
    const h = host orelse {
        change.* = .{};
        return E_FAIL;
    };
    const caret = h.caret16(h.ctx);
    h.replace16(h.ctx, caret, caret, text[0..cch]);
    change.* = .{ .acpStart = caret, .acpOldEnd = caret, .acpNewEnd = caret + @as(LONG, @intCast(cch)) };
    return S_OK;
}

fn storeInsertEmbeddedAtSelection(self: *anyopaque, flags: DWORD, obj: *anyopaque, change: *TS_TEXTCHANGE) callconv(.c) HRESULT {
    _ = self;
    _ = flags;
    _ = obj;
    change.* = .{};
    return E_NOTIMPL;
}

fn storeRequestSupportedAttrs(self: *anyopaque, flags: DWORD, count: ULONG, guids: ?*GUID) callconv(.c) HRESULT {
    _ = self;
    _ = guids;
    slog("RequestSupportedAttrs flags={x} count={d}", .{ flags, count });
    return S_OK;
}

fn storeRequestAttrsAtPosition(self: *anyopaque, pos: LONG, count: ULONG, guids: ?*GUID) callconv(.c) HRESULT {
    _ = self;
    _ = guids;
    slog("RequestAttrsAtPosition pos={d} count={d}", .{ pos, count });
    return S_OK;
}

fn storeRequestAttrsTransitioningAtPosition(self: *anyopaque, pos: LONG, delta: DWORD, count: ULONG, guids: ?*GUID) callconv(.c) HRESULT {
    _ = self;
    _ = guids;
    slog("RequestAttrsTransitioningAtPosition pos={d} delta={x} count={d}", .{ pos, delta, count });
    return S_OK;
}

fn storeFindNextAttrTransition(self: *anyopaque, start: LONG, halt: LONG, count: ULONG, guids: ?*GUID, flags: DWORD, found: *LONG, found_any: *BOOL) callconv(.c) HRESULT {
    _ = self;
    _ = count;
    _ = guids;
    _ = flags;
    found.* = halt;
    found_any.* = 0;
    slog("FindNextAttrTransition start={d} halt={d} -> {d} any={d}", .{ start, halt, found.*, found_any.* });
    return S_OK;
}

fn storeRetrieveRequestedAttrs(self: *anyopaque, count: ULONG, out: ?*anyopaque, fetched: *ULONG) callconv(.c) HRESULT {
    _ = self;
    _ = out;
    fetched.* = 0;
    slog("RetrieveRequestedAttrs count={d} -> fetched=0", .{count});
    return S_OK;
}

const ITextStoreACPVtbl = extern struct {
    QueryInterface: *const fn (*anyopaque, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    AddRef: *const fn (*anyopaque) callconv(.c) ULONG,
    Release: *const fn (*anyopaque) callconv(.c) ULONG,
    AdviseSink: *const fn (*anyopaque, *const GUID, ?*anyopaque, *u32) callconv(.c) HRESULT,
    UnadviseSink: *const fn (*anyopaque, ?*anyopaque) callconv(.c) HRESULT,
    RequestLock: *const fn (*anyopaque, DWORD, *HRESULT) callconv(.c) HRESULT,
    GetStatus: *const fn (*anyopaque, *TS_STATUS) callconv(.c) HRESULT,
    QueryInsert: *const fn (*anyopaque, LONG, LONG, ULONG, *LONG, *LONG) callconv(.c) HRESULT,
    GetSelection: *const fn (*anyopaque, ULONG, ULONG, [*]TS_SELECTION_ACP, *ULONG) callconv(.c) HRESULT,
    SetSelection: *const fn (*anyopaque, ULONG, [*]const TS_SELECTION_ACP) callconv(.c) HRESULT,
    GetText: *const fn (*anyopaque, LONG, LONG, [*]u16, ULONG, *ULONG, ?*anyopaque, ULONG, ?*ULONG, ?*LONG) callconv(.c) HRESULT,
    SetText: *const fn (*anyopaque, DWORD, LONG, LONG, [*]const u16, ULONG, ?*TS_TEXTCHANGE) callconv(.c) HRESULT,
    GetFormattedText: *const fn (*anyopaque, LONG, LONG, *?*anyopaque) callconv(.c) HRESULT,
    GetEmbedded: *const fn (*anyopaque, LONG, GUID, GUID, *?*anyopaque) callconv(.c) HRESULT,
    QueryInsertEmbedded: *const fn (*anyopaque, ?*const GUID, ?*const GUID, *BOOL) callconv(.c) HRESULT,
    InsertEmbedded: *const fn (*anyopaque, DWORD, LONG, LONG, *anyopaque, *TS_TEXTCHANGE) callconv(.c) HRESULT,
    InsertTextAtSelection: *const fn (*anyopaque, DWORD, [*]const u16, ULONG, *TS_TEXTCHANGE) callconv(.c) HRESULT,
    InsertEmbeddedAtSelection: *const fn (*anyopaque, DWORD, *anyopaque, *TS_TEXTCHANGE) callconv(.c) HRESULT,
    RequestSupportedAttrs: *const fn (*anyopaque, DWORD, ULONG, ?*GUID) callconv(.c) HRESULT,
    RequestAttrsAtPosition: *const fn (*anyopaque, LONG, ULONG, ?*GUID) callconv(.c) HRESULT,
    RequestAttrsTransitioningAtPosition: *const fn (*anyopaque, LONG, DWORD, ULONG, ?*GUID) callconv(.c) HRESULT,
    FindNextAttrTransition: *const fn (*anyopaque, LONG, LONG, ULONG, ?*GUID, DWORD, *LONG, *BOOL) callconv(.c) HRESULT,
    RetrieveRequestedAttrs: *const fn (*anyopaque, ULONG, ?*anyopaque, *ULONG) callconv(.c) HRESULT,
    GetEndACP: *const fn (*anyopaque, *LONG) callconv(.c) HRESULT,
    GetActiveView: *const fn (*anyopaque, *i32) callconv(.c) HRESULT,
    GetACPFromPoint: *const fn (*anyopaque, i32, win32.POINT, DWORD, *LONG) callconv(.c) HRESULT,
    GetTextExt: *const fn (*anyopaque, i32, LONG, LONG, *win32.RECT, *BOOL) callconv(.c) HRESULT,
    GetScreenExt: *const fn (*anyopaque, i32, *win32.RECT) callconv(.c) HRESULT,
    GetWnd: *const fn (*anyopaque, i32, *HWND) callconv(.c) HRESULT,
};

// TSF implements the sink; we only call OnLockGranted through this vtable.
const ITfTextStoreACPSinkVtbl = extern struct {
    QueryInterface: *const fn (*anyopaque, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    AddRef: *const fn (*anyopaque) callconv(.c) ULONG,
    Release: *const fn (*anyopaque) callconv(.c) ULONG,
    OnTextChange: *const fn (*anyopaque, DWORD, *const TS_TEXTCHANGE) callconv(.c) void,
    OnSelectionChange: *const fn (*anyopaque) callconv(.c) void,
    OnLayoutChange: *const fn (*anyopaque, DWORD, i32) callconv(.c) void,
    OnStatusChange: *const fn (*anyopaque, DWORD) callconv(.c) void,
    OnAttrsChange: *const fn (*anyopaque, LONG, LONG, DWORD) callconv(.c) void,
    OnLockGranted: *const fn (*anyopaque, DWORD) callconv(.c) void,
    OnStartEditTransaction: *const fn (*anyopaque) callconv(.c) void,
    OnEndEditTransaction: *const fn (*anyopaque) callconv(.c) void,
};

const itf_text_store_acp_vtbl = ITextStoreACPVtbl{
    .QueryInterface = storeQueryInterface,
    .AddRef = storeAddRef,
    .Release = storeRelease,
    .AdviseSink = storeAdviseSink,
    .UnadviseSink = storeUnadviseSink,
    .RequestLock = storeRequestLock,
    .GetStatus = storeGetStatus,
    .QueryInsert = storeQueryInsert,
    .GetSelection = storeGetSelection,
    .SetSelection = storeSetSelection,
    .GetText = storeGetText,
    .SetText = storeSetText,
    .GetFormattedText = storeGetFormattedText,
    .GetEmbedded = storeGetEmbedded,
    .QueryInsertEmbedded = storeQueryInsertEmbedded,
    .InsertEmbedded = storeInsertEmbedded,
    .InsertTextAtSelection = storeInsertTextAtSelection,
    .InsertEmbeddedAtSelection = storeInsertEmbeddedAtSelection,
    .RequestSupportedAttrs = storeRequestSupportedAttrs,
    .RequestAttrsAtPosition = storeRequestAttrsAtPosition,
    .RequestAttrsTransitioningAtPosition = storeRequestAttrsTransitioningAtPosition,
    .FindNextAttrTransition = storeFindNextAttrTransition,
    .RetrieveRequestedAttrs = storeRetrieveRequestedAttrs,
    .GetEndACP = storeGetEnd,
    .GetActiveView = storeGetActiveView,
    .GetACPFromPoint = storeGetACPFromPoint,
    .GetTextExt = storeGetTextExt,
    .GetScreenExt = storeGetScreenExt,
    .GetWnd = storeGetWnd,
};

// ---- the composition sink (ITfContextOwnerCompositionSink) ----

const ITfContextOwnerCompositionSinkVtbl = extern struct {
    QueryInterface: *const fn (*anyopaque, *const GUID, *?*anyopaque) callconv(.c) HRESULT,
    AddRef: *const fn (*anyopaque) callconv(.c) ULONG,
    Release: *const fn (*anyopaque) callconv(.c) ULONG,
    OnStartComposition: *const fn (*anyopaque, *anyopaque, *BOOL) callconv(.c) HRESULT,
    OnUpdateComposition: *const fn (*anyopaque, *anyopaque, *anyopaque) callconv(.c) HRESULT,
    OnEndComposition: *const fn (*anyopaque, *anyopaque) callconv(.c) HRESULT,
};

const itf_context_owner_composition_sink_vtbl = ITfContextOwnerCompositionSinkVtbl{
    .QueryInterface = compSinkQueryInterface,
    .AddRef = compSinkAddRef,
    .Release = compSinkRelease,
    .OnStartComposition = compSinkStart,
    .OnUpdateComposition = compSinkUpdate,
    .OnEndComposition = compSinkEnd,
};

var composing: bool = false;

fn compSinkQueryInterface(self: *anyopaque, riid: *const GUID, out: *?*anyopaque) callconv(.c) HRESULT {
    if (eqlGuid(riid.*, iid_iunknown) or eqlGuid(riid.*, iid_itf_context_owner_composition_sink)) {
        out.* = self;
        return S_OK;
    }
    out.* = null;
    return E_FAIL;
}

fn compSinkAddRef(self: *anyopaque) callconv(.c) ULONG {
    _ = self;
    return 1;
}

fn compSinkRelease(self: *anyopaque) callconv(.c) ULONG {
    _ = self;
    return 1;
}

fn compSinkStart(self: *anyopaque, composition: *anyopaque, accepted: *BOOL) callconv(.c) HRESULT {
    _ = self;
    composing = true;
    accepted.* = 1;
    slog("OnStartComposition p={x} -> accept", .{@intFromPtr(composition)});
    return S_OK;
}

fn compSinkUpdate(self: *anyopaque, old: *anyopaque, new: *anyopaque) callconv(.c) HRESULT {
    _ = self;
    slog("OnUpdateComposition old={x} new={x}", .{ @intFromPtr(old), @intFromPtr(new) });
    return S_OK;
}

fn compSinkEnd(self: *anyopaque, composition: *anyopaque) callconv(.c) HRESULT {
    _ = self;
    composing = false;
    slog("OnEndComposition p={x}", .{@intFromPtr(composition)});
    return S_OK;
}

// ---- activation / focus / key routing ----

/// Activate the TSF bridge for `hwnd`. Safe to call when COM or TSF is
/// unavailable: the bridge simply stays inactive and the app keeps the
/// legacy IMM32 behavior.
pub fn activate(hwnd: HWND) void {
    if (active or builtin_os != .windows) return;
    const cohr = CoInitializeEx(null, COINIT_APARTMENTTHREADED);
    ime.trace("tsf: CoInitializeEx hr={x}\n", .{@as(u32, @bitCast(cohr))});

    hwnd_store = hwnd;
    var tm: ?*anyopaque = null;
    const tmhr = CoCreateInstance(&clsid_tf_thread_mgr, null, CLSCTX_INPROC_SERVER, &iid_itf_thread_mgr, &tm);
    if (tmhr != S_OK or tm == null) {
        ime.trace("tsf: no thread mgr hr={x}\n", .{@as(u32, @bitCast(tmhr))});
        return;
    }
    thread_mgr = @ptrCast(@alignCast(tm.?));
    const tmv: *ITfThreadMgrVtbl = @as(**ITfThreadMgrVtbl, @ptrCast(@alignCast(thread_mgr.?))).*;
    {
        const slots: [*]*const anyopaque = @ptrCast(@alignCast(thread_mgr.?));
        ime.trace("tsf: vtbl slots: {x} {x} {x} {x} {x}\n", .{
            @intFromPtr(slots[0]), @intFromPtr(slots[1]), @intFromPtr(slots[2]),
            @intFromPtr(slots[3]), @intFromPtr(slots[4]),
        });
    }

    // Probe: AddRef through slot 1 (harmless) — if this crashes, the
    // vtable layout itself is wrong; if it survives, Activate is the problem.
    ime.trace("tsf: probe AddRef -> {d}\n", .{tmv.AddRef(thread_mgr.?)});
    var tid: i32 = 0;
    if (tmv.Activate(thread_mgr.?, &tid) != S_OK) {
        ime.trace("tsf: activate failed\n", .{});
        return;
    }
    client_id = tid;

    var dm: ?*ITfDocumentMgr = null;
    if (tmv.CreateDocumentMgr(thread_mgr.?, &dm) != S_OK or dm == null) return;
    doc_mgr = @ptrCast(@alignCast(dm.?));
    const dmv: *ITfDocumentMgrVtbl = @as(**ITfDocumentMgrVtbl, @ptrCast(@alignCast(doc_mgr.?))).*;

    const store_unk: *anyopaque = @ptrCast(&store_instance);
    var ctx: ?*ITfContext = null;
    var ec: i32 = 0;
    if (dmv.CreateContext(doc_mgr.?, client_id, 0, store_unk, &ctx, &ec) != S_OK or ctx == null) return;
    context = @ptrCast(@alignCast(ctx.?));
    if (dmv.Push(doc_mgr.?, context.?, 0) != S_OK) return;

    // Advise the composition sink (composition lifecycle tracking).
    const ctx_unk: *anyopaque = @ptrCast(@alignCast(context.?));
    const ctx_vtbl: **ITfContextVtbl = @ptrCast(@alignCast(ctx_unk));
    var src_unk: ?*anyopaque = null;
    const ctx_ptr: *ITfContext = @ptrCast(@alignCast(ctx_unk));
    if (ctx_vtbl.*.QueryInterface(ctx_ptr, &iid_itf_source, &src_unk) == S_OK and src_unk != null) {
        const src: *ITfSource = @ptrCast(@alignCast(src_unk.?));
        const sv: *ITfSourceVtbl = @as(**ITfSourceVtbl, @ptrCast(@alignCast(src))).*;
        var cookie: u32 = 0;
        const sink_obj: *anyopaque = @ptrCast(&comp_sink_instance);
        if (sv.AdviseSink(src, &iid_itf_context_owner_composition_sink, sink_obj, &cookie) == S_OK) {
            comp_sink_cookie = cookie;
        }
    }

    var km_unk: ?*anyopaque = null;
    if (tmv.QueryInterface(thread_mgr.?, &iid_itf_keystroke_mgr, &km_unk) == S_OK and km_unk != null) {
        keymgr = @ptrCast(@alignCast(km_unk.?));
    }

    // Bind the window to OUR document manager: without this the window's
    // keystrokes/compositions keep landing on the CUAS proxy context
    // created at window creation, and the IME never queries our store
    // (the candidate window then falls back to its default position).
    const ITfThreadMgrAssociateFocus = *const fn (*ITfThreadMgr, HWND, *ITfDocumentMgr, *?*ITfDocumentMgr) callconv(.c) HRESULT;
    const tmv_full: *ITfThreadMgrFullVtbl = @as(**ITfThreadMgrFullVtbl, @ptrCast(@alignCast(thread_mgr.?))).*;
    var prev_dm: ?*ITfDocumentMgr = null;
    const assoc: ITfThreadMgrAssociateFocus = tmv_full.AssociateFocus;
    if (assoc(thread_mgr.?, hwnd, doc_mgr.?, &prev_dm) != S_OK) {
        ime.trace("tsf: AssociateFocus failed\n", .{});
    }
    if (prev_dm) |pd| {
        const pdmv: *ITfDocumentMgrVtbl = @as(**ITfDocumentMgrVtbl, @ptrCast(@alignCast(pd))).*;
        _ = pdmv.Release(pd);
    }

    // Detach the legacy IMM32 context from the window: with it attached the
    // system runs the composition through the CUAS/IMM-compat path (which
    // ignores our store and positions the candidate window at its own
    // default), and our TSF context never sees the keys.
    _ = ime.ImmAssociateContext(hwnd, null);

    active = true;
    ime.trace("tsf: activated tid={d}\n", .{client_id});
}

pub fn deactivate() void {
    if (!active) return;
    active = false;
    composing = false;
    // No COM teardown at all: deactivate() only ever runs from App.deinit,
    // i.e. process teardown, and releasing the TSF objects from here faults
    // inside MSCTF reproducibly - ITfThreadMgr::Deactivate first, then the
    // plain IUnknown::Release, field by field (observed with the
    // Weasel/RIME TIP registered; the setup, which the SDK layout
    // confirms, is correct - the fault is in MSCTF's own teardown).
    // Nothing here is a resource the process needs to release before dying:
    // the OS reclaims the thread manager, document manager, context and
    // sink references, and the app closes cleanly instead of crashing.
    thread_mgr = null;
    doc_mgr = null;
    context = null;
    keymgr = null;
    sink_ptr = null;
    sink_refs = 0;
    comp_sink_cookie = 0;
}

/// Route a key event through TSF. Returns true when the IME consumed it
/// (the caller must not process the key any further).
pub fn keyDown(wparam: usize, lparam: isize) bool {
    if (!active) return false;
    ime.trace("tsf: keyDown wp={x}\n", .{wparam});
    const km = keymgr orelse return false;
    const kv: *ITfKeystrokeMgrVtbl = @as(**ITfKeystrokeMgrVtbl, @ptrCast(@alignCast(km))).*;
    var eaten: BOOL = 0;
    var hr1: HRESULT = -1;
    var hr2: HRESULT = -1;
    hr1 = kv.TestKeyDown(km, wparam, lparam, &eaten);
    if (hr1 == S_OK and eaten != 0) {
        hr2 = kv.KeyDown(km, wparam, lparam, &eaten);
        ime.trace("tsf: keyDown test-eaten hr={x} eaten={d}\n", .{ @as(u32, @bitCast(hr1)), eaten });
        return eaten != 0;
    }
    hr2 = kv.KeyDown(km, wparam, lparam, &eaten);
    ime.trace("tsf: keyDown hr1={x} hr2={x} eaten={d}\n", .{ @as(u32, @bitCast(hr1)), @as(u32, @bitCast(hr2)), eaten });
    return eaten != 0;
}

pub fn keyUp(wparam: usize, lparam: isize) bool {
    if (!active) return false;
    const km = keymgr orelse return false;
    const kv: *ITfKeystrokeMgrVtbl = @as(**ITfKeystrokeMgrVtbl, @ptrCast(@alignCast(km))).*;
    var eaten: BOOL = 0;
    if (kv.TestKeyUp(km, wparam, lparam, &eaten) == S_OK and eaten != 0) {
        _ = kv.KeyUp(km, wparam, lparam, &eaten);
        return eaten != 0;
    }
    if (kv.KeyUp(km, wparam, lparam, &eaten) == S_OK and eaten != 0) return true;
    return false;
}

pub fn isComposing() bool {
    return composing;
}

// ---- store protocol tests: the contract every IME's edit sessions run on.
// These pin the semantics that broke (or nearly broke) real IMEs: the -1
// end sentinel, the always-one-selection rule (weasel reads out[0] without
// checking the fetched count), splice reports, and the no-sink lock path.

var test_doc: struct {
    buf: [64]u16 = @splat(0),
    len: LONG = 0,
    caret: LONG = 0,
} = .{};

fn tDocLen(_: *anyopaque) LONG {
    return test_doc.len;
}

fn tCopy(_: *anyopaque, s: LONG, e: LONG, out: [*]u16, cap: usize) usize {
    const avail: usize = @intCast(@max(e - s, 0));
    const n = @min(@min(avail, cap), @as(usize, @intCast(@max(test_doc.len - s, 0))));
    @memcpy(out[0..n], test_doc.buf[@intCast(s)..][0..n]);
    return n;
}

fn tReplace(_: *anyopaque, s: LONG, e: LONG, text: []const u16) void {
    const tail: []u16 = test_doc.buf[@intCast(e)..@intCast(test_doc.len)];
    const new_caret = s + @as(LONG, @intCast(text.len));
    std.mem.copyBackwards(
        u16,
        test_doc.buf[@intCast(new_caret)..][0..tail.len],
        tail,
    );
    @memcpy(test_doc.buf[@intCast(s)..][0..text.len], text);
    test_doc.len = new_caret + @as(LONG, @intCast(tail.len));
}

fn tCaret(_: *anyopaque) LONG {
    return test_doc.caret;
}

fn tSetCaret(_: *anyopaque, c: LONG) void {
    test_doc.caret = c;
}

fn installTestHost() void {
    host = .{
        .ctx = @ptrCast(&test_doc),
        .docLen16 = tDocLen,
        .copyText16 = tCopy,
        .replace16 = tReplace,
        .caret16 = tCaret,
        .setCaret16 = tSetCaret,
    };
}

test "tsf store: GetText treats a negative end as document end" {
    installTestHost();
    defer host = null;
    test_doc = .{};
    const text = "select 1";
    for (text, 0..) |c, i| test_doc.buf[i] = @intCast(c);
    test_doc.len = @intCast(text.len);

    var out: [32]u16 = undefined;
    var got: ULONG = 0;
    var next: LONG = -99;
    const hr = storeGetText(@ptrCast(&store_instance), 0, -1, &out, out.len, &got, null, 0, null, &next);
    try std.testing.expectEqual(S_OK, hr);
    try std.testing.expectEqual(@as(ULONG, text.len), got);
    try std.testing.expectEqual(@as(LONG, text.len), next);
    const want: []const u16 = &.{ 's', 'e', 'l', 'e', 'c', 't', ' ', '1' };
    try std.testing.expectEqualSlices(u16, want, out[0..got]);
}

test "tsf store: GetSelection always fills one selection" {
    installTestHost();
    defer host = null;
    test_doc = .{};
    test_doc.caret = 5;

    var sel: [4]TS_SELECTION_ACP = undefined;
    var fetched: ULONG = 0;
    // TF_DEFAULT_SELECTION arrives as 0xffffffff (observed in the trace).
    _ = storeGetSelection(@ptrCast(&store_instance), 0xffffffff, 1, &sel, &fetched);
    try std.testing.expectEqual(@as(ULONG, 1), fetched);
    try std.testing.expectEqual(@as(LONG, 5), sel[0].acpStart);
    try std.testing.expectEqual(@as(LONG, 5), sel[0].acpEnd);
}

test "tsf store: SetText splices the document and reports the change" {
    installTestHost();
    defer host = null;
    test_doc = .{};
    const text = "hello world";
    for (text, 0..) |c, i| test_doc.buf[i] = @intCast(c);
    test_doc.len = @intCast(text.len);

    var change = TS_TEXTCHANGE{};
    const wbuf: [2]u16 = .{ 0x4F60, 0x597D }; // 你好
    const hr = storeSetText(@ptrCast(&store_instance), 0, 6, 11, &wbuf, 2, &change);
    try std.testing.expectEqual(S_OK, hr);
    try std.testing.expectEqual(@as(LONG, 6 + 2), test_doc.len);
    try std.testing.expectEqual(@as(LONG, 6), change.acpStart);
    try std.testing.expectEqual(@as(LONG, 11), change.acpOldEnd);
    try std.testing.expectEqual(@as(LONG, 8), change.acpNewEnd);

    var out: [16]u16 = undefined;
    var got: ULONG = 0;
    _ = storeGetText(@ptrCast(&store_instance), 0, -1, &out, out.len, &got, null, 0, null, null);
    try std.testing.expectEqual(@as(ULONG, 8), got);
    const want: []const u16 = &.{ 'h', 'e', 'l', 'l', 'o', ' ', 0x4F60, 0x597D };
    try std.testing.expectEqualSlices(u16, want, out[0..got]);
}

test "tsf store: RequestLock without a sink grants without faulting" {
    sink_ptr = null;
    var hr: HRESULT = -1;
    const rc = storeRequestLock(@ptrCast(&store_instance), TS_LF_READWRITE, &hr);
    try std.testing.expectEqual(S_OK, rc);
    try std.testing.expectEqual(S_OK, hr);
}

test "tsf store: GetTextExt without an anchor is empty and clipped" {
    anchor = null;
    hwnd_store = null;
    var rect = win32.RECT{ .left = -1, .top = -1, .right = -1, .bottom = -1 };
    var clipped: BOOL = 0;
    const hr = storeGetTextExt(@ptrCast(&store_instance), 0, 0, 1, &rect, &clipped);
    try std.testing.expectEqual(S_OK, hr);
    try std.testing.expectEqual(@as(BOOL, 1), clipped);
    try std.testing.expectEqual(@as(LONG, 0), rect.left);
    try std.testing.expectEqual(@as(LONG, 0), rect.bottom);
}
