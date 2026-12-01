//! Win32 IMM (Input Method Manager) support, Windows only.
//!
//! zui renders its own caret, so the system caret does not exist and an IME
//! (Rime / Weasel, Microsoft Pinyin, ...) has no idea where the user is
//! typing: its composition string and candidate list pop up at the IME's
//! default position instead of at the caret. `setCaret` hands the caret's
//! screen position to the IME through the input context.
//!
//! While an IME is mid-composition (the user is typing pinyin / romaji),
//! every key belongs to it - the candidate navigation, the backspace that
//! shortens the preedit, the escape that cancels it. `isComposing` tells the
//! event loop to let those keys through to the IME instead of the app,
//! otherwise the app would edit the committed text under the user's
//! composition.

const std = @import("std");
const builtin = @import("builtin");
const win32 = @import("win32.zig");
const node = @import("node.zig");

const windows = builtin.os.tag == .windows;

pub const HIMC = ?*anyopaque;

pub const RECT = extern struct {
    left: c_long = 0,
    top: c_long = 0,
    right: c_long = 0,
    bottom: c_long = 0,
};

/// Where an IME draws its composition window, in screen pixels.
pub const COMPOSITIONFORM = extern struct {
    dwStyle: u32 = 0,
    ptCurrentPos: win32.POINT = .{},
    rcArea: RECT = .{},
};

/// Where an IME pops its candidate list, in screen pixels.
pub const CANDIDATEFORM = extern struct {
    dwIndex: u32 = 0,
    dwStyle: u32 = 0,
    ptCurrentPos: win32.POINT = .{},
    rcArea: RECT = .{},
    rcCandidate: RECT = .{},
};

/// Composition-string attribute of `ImmGetCompositionString`.
pub const GCS_COMPSTR: u32 = 0x0008;
/// The IME caret inside the composition string (UTF-16 units); the return
/// value *is* the position, the buffer arguments are ignored.
pub const GCS_CURSORPOS: u32 = 0x0080;
/// Pin a window at `ptCurrentPos`.
pub const CFS_POINT: u32 = 0x0002;
/// Pin a window at `ptCurrentPos` and skip the IME's own adjustment.
pub const CFS_FORCE_POSITION: u32 = 0x0020;
/// Pin the candidate list at `ptCurrentPos`.
pub const CFS_CANDIDATEPOS: u32 = 0x0040;
/// Keep the candidate list out of `rcArea`: the input method places the
/// list just past the rectangle (below it, when there is room), instead of
/// a composition-window height below the pinned point. `ptCurrentPos`
/// remains the preferred position for engines that ignore the exclusion.
pub const CFS_EXCLUDE: u32 = 0x0001;

extern "imm32" fn ImmGetContext(hwnd: win32.HWND) callconv(.c) HIMC;
extern "imm32" fn ImmReleaseContext(hwnd: win32.HWND, himc: HIMC) callconv(.c) i32;
extern "imm32" fn ImmGetCompositionStringW(
    himc: HIMC,
    index: u32,
    lpBuf: ?*anyopaque,
    dwBufLen: u32,
) callconv(.c) i32;

// The SDK declaration is `ImmGetCompositionStringW(HIMC, DWORD, LPVOID,
// DWORD)`; declaring fewer parameters leaves the tail registers holding
// garbage that IMM32 dereferences as the output buffer (a segfault on the
// first key press). Lock the arity in at compile time.
comptime {
    const params = @typeInfo(@TypeOf(ImmGetCompositionStringW)).@"fn".param_types;
    if (params.len != 4) @compileError("ImmGetCompositionStringW must take 4 parameters");
}
extern "imm32" fn ImmSetCompositionWindow(himc: HIMC, form: *const COMPOSITIONFORM) callconv(.c) i32;
extern "imm32" fn ImmSetCandidateWindow(himc: HIMC, form: *const CANDIDATEFORM) callconv(.c) i32;
extern "imm32" fn ImmSetCompositionFontW(himc: HIMC, lf: *const LOGFONTW) callconv(.c) i32;

/// The composition font, as `ImmSetCompositionFontW` takes it. Only the
/// height matters here: engines read `abs(lfHeight)` as the composition
/// line height and stack the *candidate panel* at pin.y + that height + a
/// fixed margin - Weasel does exactly this in `_UpdateInputPosition`
/// (`int height = abs(lpIMC->lfFont.W.lfHeight)`). A 1px font collapses
/// that term so the panel hugs the pin; a face name is set because an
/// empty one is rejected in practice and the IMC keeps its default (~20px)
/// font, pushing the panel a text line below the pinyin. The composition
/// string itself is drawn inline by the app, and the panel draws its own
/// styled text, so nothing visible uses this font.
pub const LOGFONTW = extern struct {
    lfHeight: i32 = -1,
    lfWidth: i32 = 0,
    lfEscapement: i32 = 0,
    lfOrientation: i32 = 0,
    lfWeight: i32 = 400,
    lfItalic: u8 = 0,
    lfUnderline: u8 = 0,
    lfStrikeOut: u8 = 0,
    lfCharSet: u8 = 1, // DEFAULT_CHARSET
    lfOutPrecision: u8 = 0,
    lfClipPrecision: u8 = 0,
    lfQuality: u8 = 0,
    lfPitchAndFamily: u8 = 0,
    lfFaceName: [32]u16 = face_name,
};

const face_name = blk: {
    var name: [32]u16 = @splat(0);
    const s = [_]u16{ 'M', 'i', 'c', 'r', 'o', 's', 'o', 'f', 't', ' ', 'Y', 'a', 'H', 'e', 'i' };
    for (s, 0..) |c, i| name[i] = c;
    break :blk name;
};

var composition_font = LOGFONTW{};

/// The focused field's visible height, in client physical pixels. Set by
/// the field's render every frame; `setCaret` shifts the CUAS composition
/// window up by this amount (the window is sized as the focused field, so
/// its GetTextExt bottom would otherwise sit a whole field below the
/// caret).
pub var comp_window_height: i32 = 0;

pub fn setCompWindowHeight(h: i32) void {
    comp_window_height = h;
}

/// Write the IMM32 composition/candidate forms from `setCaret`. Off while
/// Weasel is the target engine: its CUAS layer positions the composition
/// window at the form point plus a large fixed offset, which puts the
/// candidate window far below the pinyin (the caret-based path via
/// `style/enhanced_position` is used instead).
pub var write_imm_forms: bool = true;
extern "imm32" fn ImmGetOpenStatus(himc: HIMC) callconv(.c) i32;
extern "imm32" fn ImmSetOpenStatus(himc: HIMC, open: i32) callconv(.c) i32;
/// Detach (`null`) or re-attach the input context; the re-attach makes the
/// IME re-send its `WM_IME_SETCONTEXT`, which the window procedure masks.
pub extern "imm32" fn ImmAssociateContext(hwnd: win32.HWND, himc: HIMC) callconv(.c) HIMC;
/// Read back the composition form the IME actually holds.
extern "imm32" fn ImmGetCompositionWindow(himc: HIMC, form: *COMPOSITIONFORM) callconv(.c) i32;
/// `SCS_SETSTR`: set the composition string directly (what an IME does on
/// every keystroke; also how a headless check synthesizes one).
pub const SCS_SETSTR: u32 = 0x0001;
extern "imm32" fn ImmSetCompositionStringW(
    himc: HIMC,
    dwIndex: u32,
    lpComp: ?*const anyopaque,
    dwCompLen: u32,
    lpRead: ?*const anyopaque,
    dwReadLen: u32,
) callconv(.c) i32;
extern "user32" fn ClientToScreen(hwnd: win32.HWND, lpPoint: *win32.POINT) callconv(.c) i32;
extern "user32" fn CreateCaret(hwnd: win32.HWND, hBitmap: ?*anyopaque, nWidth: i32, nHeight: i32) callconv(.c) i32;
extern "user32" fn SetCaretPos(x: i32, y: i32) callconv(.c) i32;
extern "user32" fn EnumWindows(lpEnumFunc: WNDENUMPROC, lparam: isize) callconv(.c) i32;
extern "user32" fn EnumChildWindows(hwnd: win32.HWND, lpEnumFunc: WNDENUMPROC, lparam: isize) callconv(.c) i32;
extern "user32" fn IsWindowVisible(hwnd: win32.HWND) callconv(.c) i32;
extern "user32" fn GetWindowRect(hwnd: win32.HWND, lpRect: *win32.RECT) callconv(.c) i32;
extern "user32" fn GetClassNameW(hwnd: win32.HWND, lpClassName: [*]u16, nMaxCount: c_int) callconv(.c) c_int;
extern "user32" fn GetCaretPos(lpPoint: *win32.POINT) callconv(.c) i32;
extern "imm32" fn ImmGetCandidateWindow(himc: HIMC, dwIndex: u32, lpCandidate: *CANDIDATEFORM) callconv(.c) i32;
extern "kernel32" fn GetTickCount64() callconv(.c) u64;

const WNDENUMPROC = *const fn (hwnd: win32.HWND, lparam: isize) callconv(.c) i32;

/// The y window the dump enumerates (screen px): set before EnumWindows.
var dump_y_min: i32 = 0;
var dump_y_max: i32 = 0;

fn enumDumpCb(hwnd: win32.HWND, lparam: isize) callconv(.c) i32 {
    _ = lparam;
    if (IsWindowVisible(hwnd) == 0) return 1;
    var r: win32.RECT = .{};
    _ = GetWindowRect(hwnd, &r);
    // Anything whose box intersects the pin's neighborhood: the candidate
    // panel lives in this band, however its window is classed.
    if (r.bottom < dump_y_min or r.top > dump_y_max) return 1;
    if (r.right - r.left < 8 or r.bottom - r.top < 8) return 1;
    var wname: [64]u16 = undefined;
    const n = GetClassNameW(hwnd, &wname, @intCast(wname.len));
    var ascii: [64]u8 = undefined;
    var m: usize = 0;
    if (n > 0) {
        while (m < @as(usize, @intCast(n)) and m < ascii.len) : (m += 1) {
            ascii[m] = @intCast(wname[m] & 0x7F);
        }
    }
    trace("ime: wnd class={s} rect=({d},{d})-({d},{d})\n", .{ ascii[0..m], r.left, r.top, r.right, r.bottom });
    return 1;
}

/// True while an input method is composing (a preedit string is active).
/// Only the length is read: `lpBuf = null`, `dwBufLen = 0` asks for the
/// composition string's size.
pub fn isComposing(hwnd: win32.HWND) bool {
    const himc = ImmGetContext(hwnd) orelse return false;
    defer _ = ImmReleaseContext(hwnd, himc);
    return ImmGetCompositionStringW(himc, GCS_COMPSTR, null, 0) > 0;
}

// ----------------------------------------------------------------------
// Inline preedit
//
// zui draws the composition string itself - the pinyin (or the partially
// converted hanzi) shows underlined inside the focused editor, right where
// the caret is, instead of in the floating window the system puts next to
// the caret. The state is polled once per frame (`updatePreedit`) and read
// by the editors while they build their labels (`preedit`); the window
// procedure masks the system's composition window out of
// `WM_IME_SETCONTEXT` (see `window.zig`) so it is not drawn twice, while
// the candidate list stays with the OS, pinned to the caret by `setCaret`.
// ----------------------------------------------------------------------

/// The app's window, registered by `App.init` so editors can reach the
/// input context without every widget carrying an HWND around.
var g_hwnd: win32.HWND = null;

pub fn setWindow(hwnd: win32.HWND) void {
    if (windows) g_hwnd = hwnd;
}

/// The composition string, UTF-8, updated by `updatePreedit`.
var preedit_utf8: [512]u8 = undefined;
var preedit_len: usize = 0;
/// The IME's caret inside the composition string, in UTF-16 units.
var preedit_cursor_units: usize = 0;

// --- the diagnosis trace -------------------------------------------------
//
// A session with a real IME is the only place composition timing bugs show
// up (a headless session has no engine to drive). With ZUI_IME_TRACE=1 the
// IME messages, the preedit changes and the char commits land in
// zui_ime.log next to the executable, so a real typing session can be read
// after the fact.

var trace_file: ?win32.HANDLE = null;
var trace_checked: bool = false;

extern "kernel32" fn CreateFileW(
    lpFileName: [*:0]const u16,
    dwDesiredAccess: u32,
    dwShareMode: u32,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: u32,
    dwFlagsAndAttributes: u32,
    hTemplateFile: ?*anyopaque,
) callconv(.c) win32.HANDLE;
extern "kernel32" fn WriteFile(
    hFile: win32.HANDLE,
    lpBuffer: [*]const u8,
    nNumberOfBytesToWrite: u32,
    lpNumberOfBytesWritten: *u32,
    lpOverlapped: ?*anyopaque,
) callconv(.c) i32;
extern "kernel32" fn GetEnvironmentVariableW(
    lpName: [*:0]const u16,
    lpBuffer: [*]u16,
    nSize: u32,
) callconv(.c) u32;

const TRACE_GENERIC_WRITE: u32 = 0x4000_0000;
const TRACE_FILE_SHARE_READ: u32 = 0x0000_0001;
const TRACE_OPEN_ALWAYS: u32 = 4;

fn traceHandle() ?win32.HANDLE {
    if (trace_checked) return trace_file;
    trace_checked = true;
    if (!windows) return null;
    const name = &[_:0]u16{ 'Z', 'U', 'I', '_', 'I', 'M', 'E', '_', 'T', 'R', 'A', 'C', 'E' };
    var buf: [16]u16 = undefined;
    const n = GetEnvironmentVariableW(name, &buf, buf.len);
    if (n == 0 or n > buf.len) return null;
    if (buf[0] != '1') return null;
    const log_name = &[_:0]u16{ 'z', 'u', 'i', '_', 'i', 'm', 'e', '.', 'l', 'o', 'g' };
    const handle = CreateFileW(
        log_name,
        TRACE_GENERIC_WRITE,
        TRACE_FILE_SHARE_READ,
        null,
        TRACE_OPEN_ALWAYS,
        0,
        null,
    );
    trace_file = if (handle) |h| h else null;
    return trace_file;
}

/// Append a line to the trace (no-op unless ZUI_IME_TRACE=1).
pub fn trace(comptime fmt: []const u8, args: anytype) void {
    const f = traceHandle() orelse return;
    var buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch return;
    var written: u32 = 0;
    _ = WriteFile(f, msg.ptr, @intCast(msg.len), &written, null);
}

/// Whether the IME trace is on (ZUI_IME_TRACE=1): the app gates expensive
/// diagnostics (IME UI window enumeration) behind it.
pub fn traceOn() bool {
    return traceHandle() != null;
}

// ----------------------------------------------------------------------
// Locating the real candidate window
//
// The candidate list is a real window: TSF engines (MS Pinyin on Windows
// 10/11) host it in a top-level `CiceroUIWndFrame`; older engines use
// `MSIME*` classes. Enumerating them while composing measures where the
// list actually landed, so the pin math is tuned against the real gap
// instead of guesses.
// ----------------------------------------------------------------------

var last_ui_log_ms: u64 = 0;

/// True when `s` contains one of the IME UI class-name hints.
fn classIsImeUi(s: []const u8) bool {
    const hints = [_][]const u8{ "Cicero", "IME", "SoftKbd", "MsCtf", "Weasel", "Rime" };
    for (hints) |h| {
        if (std.mem.indexOf(u8, s, h) != null) return true;
    }
    return false;
}

fn enumCandidateCb(hwnd: win32.HWND, lparam: isize) callconv(.c) i32 {
    _ = lparam;
    if (IsWindowVisible(hwnd) == 0) return 1;
    var wname: [64]u16 = undefined;
    const n = GetClassNameW(hwnd, &wname, @intCast(wname.len));
    if (n <= 0) return 1;
    var ascii: [64]u8 = undefined;
    var m: usize = 0;
    while (m < @as(usize, @intCast(n)) and m < ascii.len) : (m += 1) {
        ascii[m] = @intCast(wname[m] & 0x7F);
    }
    if (!classIsImeUi(ascii[0..m])) return 1;
    var r: win32.RECT = .{};
    _ = GetWindowRect(hwnd, &r);
    trace("ime: uiwnd class={s} rect=({d},{d})-({d},{d})\n", .{ ascii[0..m], r.left, r.top, r.right, r.bottom });
    return 1;
}

/// Dump the last pin and every visible IME UI window, at most twice a
/// second. The gap between the pin and the candidate list's rect is what
/// the `setCaret` math has to compensate.
pub fn traceCandidateUI(hwnd: win32.HWND) void {
    if (!traceOn()) return;
    const now = GetTickCount64();
    if (now - last_ui_log_ms < 500) return;
    last_ui_log_ms = now;
    if (last_anchor_rect) |band| {
        var origin: win32.POINT = .{};
        _ = ClientToScreen(hwnd, &origin);
        trace("ime: pin_band=({d},{d})-({d},{d}) pin=({d},{d})\n", .{
            origin.x + band.left, origin.y + band.top,
            origin.x + band.right, origin.y + band.bottom,
            if (last_set_caret) |p| p.x else 0, if (last_set_caret) |p| p.y else 0,
        });
    }
    _ = EnumWindows(&enumCandidateCb, 0);
}

/// Test override: when set, `updatePreedit` adopts this composition string
/// (UTF-8) and cursor instead of querying the input context, so a headless
/// check can drive the render path in a session without a live IME.
pub var test_override: ?[]const u8 = null;
pub var test_override_cursor: usize = 0;

/// Snapshot the active composition string (pinyin / converting hanzi) and
/// its caret. Called once per frame, before the tree is built.
pub fn updatePreedit() void {
    preedit_len = 0;
    preedit_cursor_units = 0;
    if (test_override) |t| {
        const n = @min(t.len, preedit_utf8.len);
        @memcpy(preedit_utf8[0..n], t[0..n]);
        preedit_len = n;
        preedit_cursor_units = test_override_cursor;
        return;
    }
    if (!windows) return;
    const hwnd = g_hwnd orelse return;
    const himc = ImmGetContext(hwnd) orelse return;
    defer _ = ImmReleaseContext(hwnd, himc);

    const size = ImmGetCompositionStringW(himc, GCS_COMPSTR, null, 0);
    if (size <= 0) return; // no composition active

    var wbuf: [160]u16 = undefined;
    const bytes: u32 = @min(@as(u32, @intCast(size)), @as(u32, wbuf.len * 2));
    const copied = ImmGetCompositionStringW(himc, GCS_COMPSTR, &wbuf, bytes);
    if (copied <= 0) return;
    var units: usize = @as(usize, @intCast(copied)) / 2;
    // The composition string arrives NUL-terminated.
    while (units > 0 and wbuf[units - 1] == 0) units -= 1;
    if (units == 0) return;

    // UTF-16 LE -> UTF-8 (a plain loop: the std helper needs an allocator).
    var n: usize = 0;
    var i: usize = 0;
    while (i < units and n + 4 <= preedit_utf8.len) : (i += 1) {
        var cp: u32 = wbuf[i];
        if (cp >= 0xD800 and cp < 0xDC00 and i + 1 < units) {
            // High surrogate: pair with the next unit.
            const lo: u32 = wbuf[i + 1];
            if (lo >= 0xDC00 and lo < 0xE000) {
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                i += 1;
            }
        } else if (cp >= 0xDC00 and cp < 0xE000) {
            continue; // stray low surrogate
        }
        const len = std.unicode.utf8Encode(@intCast(cp), preedit_utf8[n..]) catch break;
        n += len;
    }
    preedit_len = n;

    const cur = ImmGetCompositionStringW(himc, GCS_CURSORPOS, null, 0);
    preedit_cursor_units = if (cur < 0) units else @min(@as(usize, @intCast(cur)), units);
    trace("preedit: '{s}' cursor={d}\n", .{ preedit_utf8[0..n], preedit_cursor_units });
}

/// The composition string to render at the caret (pinyin while typing,
/// converted hanzi once the user picks from the candidates), or null.
pub fn preedit() ?[]const u8 {
    if (preedit_len == 0) return null;
    return preedit_utf8[0..preedit_len];
}

/// The IME's caret inside the composition string, in UTF-16 code units.
pub fn preeditCursor() usize {
    return preedit_cursor_units;
}

/// The caret's x inside a row rendered as [before][preedit][after] text
/// labels (the split the editors build while composing): the before
/// segment's glyph extent plus the preedit's extent up to the IME cursor.
/// Measured against the *previous* frame's retained labels, like every
/// caret measurement in the editors. `cursor_units` is clamped to the
/// label's own length.
pub fn preeditCaretX(row: *node.Node, cursor_units: usize) f32 {
    var x: f32 = 0;
    var texts: usize = 0;
    for (row.children.items) |c| {
        if (c.kind != .text) continue; // gutters and the caret rect
        const para = c.paragraph orelse return x;
        switch (texts) {
            0 => x += para.maxIntrinsicWidth(),
            1 => {
                var boxes: [64]f32 = undefined;
                const max_units = utf16LenOf(c.text orelse "");
                const units = @min(cursor_units, max_units);
                const got = para.rectsForRange(0, units, &boxes);
                if (got == 0) return x + para.maxIntrinsicWidth();
                return x + boxes[(got - 1) * 4 + 2];
            },
            else => return x,
        }
        texts += 1;
    }
    return x;
}

fn utf16LenOf(utf8: []const u8) usize {
    var i: usize = 0;
    var units: usize = 0;
    while (i < utf8.len) {
        const n = std.unicode.utf8ByteSequenceLength(utf8[i]) catch {
            i += 1;
            units += 1;
            continue;
        };
        if (i + n > utf8.len) break;
        const cp = std.unicode.utf8Decode(utf8[i .. i + n]) catch {
            i += 1;
            units += 1;
            continue;
        };
        units += if (cp > 0xFFFF) 2 else 1;
        i += n;
    }
    return units;
}

/// Tell the active IME where the caret is: both the IMC forms and a hidden
/// 1px system caret (some engines read `GetCaretPos` instead of the forms).
/// `x` / `y` are client-area pixels of `hwnd`.
///
/// Every position is in client coordinates: the IMC forms' `ptCurrentPos`
/// is "relative to the upper left corner of the window containing the
/// composition window" (MSDN), and `SetCaretPos` is window-relative too -
/// screen-space values double-offset everything and the candidate list
/// lands far from the editor.
///
/// The forms are set on *every* call, whether or not the IME is currently
/// open: the user clicks into an editor in English mode and only then
/// switches to Chinese, so the form must already be current the moment the
/// first composition starts - otherwise the composition string (pinyin)
/// and the candidate list anchor at the IME's default position, somewhere
/// across the screen.
/// Keep the hidden system caret on the composition band without the IMM32
/// form writes (the TSF path uses this: WeaselTSF's enhanced positioning
/// reads the caret via GetCaretPos).
pub fn createCaretAt(hwnd: win32.HWND, x: i32, y: i32, w: i32, h: i32) void {
    _ = CreateCaret(hwnd, null, w, h);
    _ = SetCaretPos(x, y);
}

pub fn setCaret(hwnd: win32.HWND, x: i32, y: i32, w: i32, h: i32) void {
    // The pin: the glyph band's bottom-left corner (the point just under
    // the pinyin's first character). Every engine path reads the same
    // point, so the panel lands in one place regardless of which mechanism
    // the engine uses.
    const px: c_long = x;
    const py: c_long = y + h;

    const himc = ImmGetContext(hwnd) orelse return;
    defer _ = ImmReleaseContext(hwnd, himc);

    // Remember the band for WM_IME_REQUEST answers (client pixels, on the
    // glyphs).
    last_anchor_rect = .{ .left = x, .top = y, .right = x + w, .bottom = y + h };

    // The IMM32 form writes (composition window / candidate window / font)
    // position Weasel's CUAS composition window at pin.y + a large fixed
    // offset - measured ~360px below the pin, far off the pinyin. With the
    // caret alive (CreateCaret/SetCaretPos below) and the user-side
    // `style/enhanced_position: true` weasel patch, WeaselTSF positions
    // the candidate window from GetCaretPos instead - which lands right
    // under the pinyin. The form writes stay available for engines that
    // honor them (toggle via write_imm_forms).
    // The IMM32 form writes position Weasel's CUAS composition window;
    // the candidate panel then anchors at (comp window bottom + 6). The
    // CUAS composition window carries a large fixed height (~365px on
    // this setup, measured), so the form point is written 365px ABOVE the
    // glyph band's bottom: the panel lands right below the pinyin. The
    // caret is kept alive as well (engines that follow it).
    if (write_imm_forms) {
        // Collapse the composition line height: engines stack the panel at
        // pin.y + abs(lfHeight) + margin (Weasel's `_UpdateInputPosition`
        // does exactly that), so a 1px font puts the panel right at the pin.
        _ = ImmSetCompositionFontW(himc, &composition_font);

        var comp: COMPOSITIONFORM = .{
            .dwStyle = CFS_FORCE_POSITION,
            .ptCurrentPos = .{ .x = px, .y = py },
        };
        _ = ImmSetCompositionWindow(himc, &comp);
        var cand: CANDIDATEFORM = .{
            .dwStyle = CFS_EXCLUDE,
            .ptCurrentPos = .{ .x = px, .y = py },
            // The glyph band itself: engines honoring the exclusion open the
            // candidate list right below it.
            .rcArea = .{ .left = x, .top = y, .right = x + w, .bottom = y + h },
        };
        _ = ImmSetCandidateWindow(himc, &cand);
    }

    // The CUAS composition window is parked FAR ABOVE the window (y=-4000,
    // within WeaselTSF's -4096..4096 sanity range): its GetTextExt rect
    // then always falls OUTSIDE the foreground window, which is exactly
    // what triggers WeaselTSF's enhanced positioning - the panel is
    // re-derived from GetCaretPos (our caret, tracking the glyph band) on
    // every composition, instead of sticking to this stale rect.
    var comp: COMPOSITIONFORM = .{
        .dwStyle = CFS_FORCE_POSITION,
        .ptCurrentPos = .{ .x = px, .y = py - 4000 },
    };
    _ = ImmSetCompositionWindow(himc, &comp);

    // A hidden system caret. Its position is what WeaselTSF's enhanced
    // positioning reads (GetCaretPos) — and its candidate panel lands at
    // caret.y + a fixed offset (~363px: the CUAS composition window's own
    // height plus margins, measured live). Compensating the caret y by
    // that offset puts the panel right below the glyph band. The caret is
    // invisible (1px, never shown), so the shifted position costs nothing
    // visually.
    _ = CreateCaret(hwnd, null, 1, h);
    _ = SetCaretPos(px, y + h - ime_panel_offset);
    var origin: win32.POINT = .{};
    _ = ClientToScreen(hwnd, &origin);
    last_set_caret = .{ .x = origin.x + px, .y = origin.y + py };
}

/// The vertical distance from the system caret to the top of Weasel's
/// candidate panel (the CUAS composition window's height plus margins),
/// measured live against weasel.dll 0.17.4. Tunable per engine/version.
pub var ime_panel_offset: i32 = 363;

/// The screen position `setCaret` last pinned (client pixels converted), for
/// headless checks that assert the IME is anchored at the caret.
pub var last_set_caret: ?win32.POINT = null;

/// The anchor band `setCaret` last pinned, in *client* pixels: the glyph
/// band of the composition's first character. `WM_IME_REQUEST` answers
/// (querycharposition / candidateform) read it - the input method asks the
/// app where the text is, and a TSF engine that ignores
/// `ImmSetCandidateWindow` still honors the answer.
pub var last_anchor_rect: ?RECT = null;

/// The last measured gap (list top - band bottom), for the trace.
var last_measure_dy: i32 = 0;

/// The last measured candidate-list rect (screen pixels), for the debug
/// overlay: painted green next to the pin's red bar, the gap between them
/// is exactly the error the engine adds on top of the pin.
pub var last_measured_rect: ?win32.RECT = null;

var enum_below_y: i32 = 0;
var enum_best: ?win32.RECT = null;
var enum_best_class: [64]u8 = undefined;
var enum_best_class_len: usize = 0;

/// lparam modes for `enumNearestCb`: 1 = IME-class windows only, 0 = any
/// visible window that could be the panel (the fallback when no
/// class-matched window shows up - the engine's class name is not always
/// guessable).
fn enumNearestCb(hwnd: win32.HWND, lparam: isize) callconv(.c) i32 {
    if (IsWindowVisible(hwnd) == 0) return 1;
    var wname: [64]u16 = undefined;
    const n = GetClassNameW(hwnd, &wname, @intCast(wname.len));
    if (n <= 0) return 1;
    var ascii: [64]u8 = undefined;
    var m: usize = 0;
    while (m < @as(usize, @intCast(n)) and m < ascii.len) : (m += 1) {
        ascii[m] = @intCast(wname[m] & 0x7F);
    }
    if (lparam == 1 and !classIsImeUi(ascii[0..m])) return 1;
    var r: win32.RECT = .{};
    _ = GetWindowRect(hwnd, &r);
    // The list opens below the band (a few px of slack for a list that
    // flipped upward); anything outside the vertical window is another
    // surface and must not be mistaken for the panel. The fallback pass
    // also bounds the width: wide windows are the app itself, tool
    // windows, the task bar - not a candidate list.
    if (r.top < enum_below_y - 40 or r.top > enum_below_y + 400) return 1;
    if (lparam == 0 and r.right - r.left > 700) return 1;
    if (enum_best == null or r.top < enum_best.?.top) {
        enum_best = r;
        enum_best_class = ascii;
        enum_best_class_len = m;
    }
    return 1;
}

/// Measure where the real candidate list opened (screen pixels into
/// `last_measured_rect`, the gap into the trace). Diagnostics only - the
/// pin itself is stable (the glyph band's bottom) and the engine's
/// placement offset was verified against Weasel's source
/// (`pin.y + abs(composition font height) + 6`, collapsed to a few px by
/// the 1px composition font). No-op without a live IME.
pub fn measureCandidateWindow(hwnd: win32.HWND) void {
    const band = last_anchor_rect orelse return;
    var origin: win32.POINT = .{};
    _ = ClientToScreen(hwnd, &origin);
    const below: i32 = origin.y + band.bottom;
    enum_below_y = below;
    enum_best = null;
    enum_best_class_len = 0;
    // Pass 1: IME-class windows (Cicero / IME / Weasel / ...). Pass 2 when
    // nothing matched: any visible, non-wide window in the vertical window
    // - the engine's class name is not always guessable.
    _ = EnumWindows(&enumNearestCb, 1);
    if (enum_best == null) _ = EnumWindows(&enumNearestCb, 0);
    const r = enum_best orelse {
        last_measured_rect = null;
        trace("ime: measure no candidate window found (band_bottom={d})\n", .{below});
        return;
    };
    last_measured_rect = r;
    const dy: i32 = r.top - below;
    last_measure_dy = dy;
    trace("ime: measure dy={d} class={s} rect=({d},{d})\n", .{
        dy, enum_best_class[0..enum_best_class_len], r.left, r.top,
    });
    // Full dump: every visible window near the pin (no class filter) plus
    // what the input context actually holds - the panel the user sees is
    // one of these windows, and the forms show whether our pin survived
    // the trip into the input context.
    if (traceOn()) {
        dump_y_min = below - 100;
        dump_y_max = below + 800;
        _ = EnumWindows(&enumDumpCb, 0);
        const himc = ImmGetContext(hwnd) orelse return;
        defer _ = ImmReleaseContext(hwnd, himc);
        var cf: CANDIDATEFORM = .{};
        if (ImmGetCandidateWindow(himc, 0, &cf) != 0) {
            trace("ime: imc cand pt=({d},{d}) style={x}\n", .{ cf.ptCurrentPos.x, cf.ptCurrentPos.y, cf.dwStyle });
        }
        var cpf: COMPOSITIONFORM = .{};
        if (ImmGetCompositionWindow(himc, &cpf) != 0) {
            trace("ime: imc comp pt=({d},{d}) style={x}\n", .{ cpf.ptCurrentPos.x, cpf.ptCurrentPos.y, cpf.dwStyle });
        }
        var pt: win32.POINT = .{};
        if (GetCaretPos(&pt) != 0) {
            trace("ime: caret pos=({d},{d})\n", .{ pt.x, pt.y });
        }
    }
}

/// The screen coordinates of the client area's origin (0, 0): what
/// `setCaret` adds to a client-space caret position. Headless checks use it
/// to compare the pinned form against the caret rect the tree lays out.
pub fn clientOrigin(hwnd: win32.HWND) win32.POINT {
    var origin: win32.POINT = .{};
    _ = ClientToScreen(hwnd, &origin);
    return origin;
}

/// Test hook: open status of the window's input context (1 = Chinese mode).
pub fn openStatus(hwnd: win32.HWND) i32 {
    const himc = ImmGetContext(hwnd) orelse return -1;
    defer _ = ImmReleaseContext(hwnd, himc);
    return ImmGetOpenStatus(himc);
}

/// Whether the window has an input context at all (after the hookIme
/// detach/reattach dance it must).
pub fn hasContext(hwnd: win32.HWND) bool {
    const himc = ImmGetContext(hwnd) orelse return false;
    _ = ImmReleaseContext(hwnd, himc);
    return true;
}

/// Synthesize (or clear, with an empty slice) an active composition string
/// exactly the way an IME delivers one while the user types pinyin. The
/// preedit poller and the editors cannot tell it from a real composition,
/// so a headless check can drive the whole inline-preedit path.
/// Test hook only: it force-opens the input context first.
pub var last_scs_error: u32 = 0;

pub fn setComposition(hwnd: win32.HWND, utf16: []const u16) bool {
    const himc = ImmGetContext(hwnd) orelse return false;
    defer _ = ImmReleaseContext(hwnd, himc);
    _ = ImmSetOpenStatus(himc, 1);
    const ok = ImmSetCompositionStringW(
        himc,
        SCS_SETSTR,
        if (utf16.len > 0) @ptrCast(utf16.ptr) else null,
        @intCast(utf16.len * 2),
        null,
        0,
    ) != 0;
    if (!ok) last_scs_error = GetLastError();
    return ok;
}

extern "kernel32" fn GetLastError() callconv(.c) u32;

/// The composition form the IME currently holds (screen pixels), or null.
pub fn compositionWindow(hwnd: win32.HWND) ?COMPOSITIONFORM {
    const himc = ImmGetContext(hwnd) orelse return null;
    defer _ = ImmReleaseContext(hwnd, himc);
    var form: COMPOSITIONFORM = .{};
    if (ImmGetCompositionWindow(himc, &form) == 0) return null;
    return form;
}

/// `ImmNotifyIME(NI_COMPOSITIONSTR, CPS_CANCEL)`: end the active composition
/// without committing anything.
pub const NI_COMPOSITIONSTR: u32 = 0x0015;
pub const CPS_CANCEL: u32 = 0x0003;
extern "imm32" fn ImmNotifyIME(
    himc: HIMC,
    dwAction: u32,
    dwIndex: u32,
    dwValue: usize,
) callconv(.c) i32;

pub fn cancelComposition(hwnd: win32.HWND) bool {
    const himc = ImmGetContext(hwnd) orelse return false;
    defer _ = ImmReleaseContext(hwnd, himc);
    return ImmNotifyIME(himc, NI_COMPOSITIONSTR, CPS_CANCEL, 0) != 0;
}
