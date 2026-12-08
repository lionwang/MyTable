//! Minimal Win32 ABI bindings shared by the window and tray modules.
//!
//! Declared by hand rather than translating <windows.h> with clang (which GLFW's
//! `glfw3native.h` would drag in): only a handful of stable ABI symbols are
//! needed - handles, window styles, icon loading and the notification-area
//! structs - and translate-c of the full Windows headers is slow and noisy.
//! The Windows types/functions are guarded by `builtin.os.tag`; the same
//! file also hosts the small POSIX/XDG system-service counterparts used on
//! Linux (paths, file IO, dialogs, HTTP).

const std = @import("std");
const builtin = @import("builtin");
const windows = builtin.os.tag == .windows;

pub const HWND = ?*anyopaque;
pub const HICON = ?*anyopaque;
pub const HMENU = ?*anyopaque;
pub const HMODULE = ?*anyopaque;
pub const HANDLE = ?*anyopaque;
/// Same handle type as HMODULE at the ABI level; `ShellExecuteW` returns it.
pub const HINSTANCE = HMODULE;

/// A Win32 GUID (`guidItem` in NOTIFYICONDATAW); kept zeroed.
pub const GUID = extern struct {
    Data1: u32 = 0,
    Data2: u16 = 0,
    Data3: u16 = 0,
    Data4: [8]u8 = @splat(0),
};

pub const POINT = extern struct { x: c_long = 0, y: c_long = 0 };

pub const WNDCLASSEXW = extern struct {
    cbSize: u32 = 0,
    style: u32 = 0,
    lpfnWndProc: ?*const fn (HWND, u32, usize, isize) callconv(.c) isize = null,
    cbClsExtra: c_int = 0,
    cbWndExtra: c_int = 0,
    hInstance: HMODULE = null,
    hIcon: HICON = null,
    hCursor: ?*anyopaque = null,
    hbrBackground: ?*anyopaque = null,
    lpszMenuName: ?[*:0]const u16 = null,
    lpszClassName: ?[*:0]const u16 = null,
    hIconSm: HICON = null,
};

pub const NOTIFYICONDATAW = extern struct {
    cbSize: u32 = 0,
    hWnd: HWND = null,
    uID: u32 = 0,
    uFlags: u32 = 0,
    uCallbackMessage: u32 = 0,
    hIcon: HICON = null,
    /// Max tooltip length is 128 wchars incl. the terminator.
    szTip: [128]u16 = std.mem.zeroes([128]u16),
    dwState: u32 = 0,
    dwStateMask: u32 = 0,
    szInfo: [256]u16 = std.mem.zeroes([256]u16),
    /// NOTIFYICONDATAW unions uTimeout / uVersion over the same u32.
    uVersion: u32 = 0,
    szInfoTitle: [64]u16 = std.mem.zeroes([64]u16),
    dwInfoFlags: u32 = 0,
    guidItem: GUID = .{},
    hBalloonIcon: HICON = null,
};

// ---- window styles / frame ---------------------------------------------
pub const GWL_STYLE: c_int = -16;
pub const GWLP_WNDPROC: c_int = -4;
pub const GWLP_USERDATA: c_int = -12;
pub const WS_SYSMENU: usize = 0x0008_0000;
pub const WS_THICKFRAME: usize = 0x0004_0000;
/// Enables `ShowWindow(SW_MAXIMIZE)`: without it Win32 silently ignores the
/// maximize of a popup-style window (what the custom title bar's button does).
pub const WS_MAXIMIZEBOX: usize = 0x0001_0000;

pub const SWP_NOSIZE: u32 = 0x0001;
pub const SWP_NOMOVE: u32 = 0x0002;
pub const SWP_NOZORDER: u32 = 0x0004;
pub const SWP_FRAMECHANGED: u32 = 0x0020;

/// "Non-client left button down": posted to the caption area to start the
/// native modal drag from custom chrome.
pub const WM_NCLBUTTONDOWN: u32 = 0x00A1;
/// Asks the window how much of a proposed rect is client area (the rest is
/// the non-client frame, which DWM paints itself).
pub const WM_NCCALCSIZE: u32 = 0x0083;
/// Asks where a screen point lands on the window (client area, edge, caption).
pub const WM_NCHITTEST: u32 = 0x0084;
/// Hit-test code for the caption (drag) area.
pub const HTCAPTION: usize = 2;
/// Hit-test codes for the sizing edges of a `WS_THICKFRAME` window.
pub const HTCLIENT: usize = 1;
pub const HTLEFT: usize = 10;
pub const HTRIGHT: usize = 11;
pub const HTTOP: usize = 12;
pub const HTTOPLEFT: usize = 13;
pub const HTTOPRIGHT: usize = 14;
pub const HTBOTTOM: usize = 15;
pub const HTBOTTOMLEFT: usize = 16;
pub const HTBOTTOMRIGHT: usize = 17;

/// A Win32 window procedure (same shape as `WNDCLASSEXW.lpfnWndProc`).
pub const WndProc = *const fn (HWND, u32, usize, isize) callconv(.c) isize;

pub const RECT = extern struct {
    left: c_long = 0,
    top: c_long = 0,
    right: c_long = 0,
    bottom: c_long = 0,
};

// ---- icon loading --------------------------------------------------------
pub const IMAGE_ICON: u32 = 1;
pub const LR_LOADFROMFILE: u32 = 0x0000_0010;
pub const LR_DEFAULTSIZE: u32 = 0x0000_0040;
pub const SM_CXICON: c_int = 11;
pub const SM_CYICON: c_int = 12;
pub const SM_CXSMICON: c_int = 49;
pub const SM_CYSMICON: c_int = 50;

// ---- messages ------------------------------------------------------------
pub const WM_NULL: u32 = 0x0000;
pub const WM_SETICON: u32 = 0x0080;
pub const WM_GETICON: u32 = 0x007F;
pub const ICON_SMALL: usize = 0;
pub const ICON_BIG: usize = 1;
pub const WM_APP: u32 = 0x8000;
pub const WM_LBUTTONUP: u32 = 0x0202;
pub const WM_LBUTTONDBLCLK: u32 = 0x0203;
pub const WM_RBUTTONUP: u32 = 0x0205;
pub const WM_RBUTTONDBLCLK: u32 = 0x0206;

// ---- shell notification area (system tray) -------------------------------
pub const NIM_ADD: u32 = 0x0000_0000;
pub const NIM_MODIFY: u32 = 0x0000_0001;
pub const NIM_DELETE: u32 = 0x0000_0002;
pub const NIF_MESSAGE: u32 = 0x0000_0001;
pub const NIF_ICON: u32 = 0x0000_0002;
pub const NIF_TIP: u32 = 0x0000_0004;

// ---- popup menus ----------------------------------------------------------
pub const MF_STRING: u32 = 0x0000_0000;
pub const MF_GRAYED: u32 = 0x0000_0001;
pub const MF_SEPARATOR: u32 = 0x0000_0800;
pub const TPM_LEFTALIGN: u32 = 0x0000_0000;
pub const TPM_TOPALIGN: u32 = 0x0000_0000;
/// TrackPopupMenu returns the chosen item's id instead of a BOOL.
pub const TPM_RETURNCMD: u32 = 0x0000_0100;

// ---- window show state ----------------------------------------------------
pub const SW_HIDE: c_int = 0;
pub const SW_SHOW: c_int = 5;

/// The parent passed to CreateWindowExW for a message-only window: hidden,
/// never in the taskbar, receiving only messages directed at it - the ideal
/// callback target for a notification-area icon.
pub const HWND_MESSAGE: HWND = @ptrFromInt(@as(usize, @bitCast(~@as(isize, 2))));

pub extern "user32" fn GetWindowLongPtrW(hWnd: HWND, nIndex: c_int) isize;
pub extern "user32" fn SetWindowLongPtrW(hWnd: HWND, nIndex: c_int, dwNewLong: isize) isize;
pub extern "user32" fn SetWindowPos(
    hWnd: HWND,
    hWndInsertAfter: HWND,
    X: c_int,
    Y: c_int,
    cx: c_int,
    cy: c_int,
    uFlags: u32,
) c_int;
pub extern "user32" fn SendMessageW(hWnd: HWND, Msg: u32, wParam: usize, lParam: isize) isize;
pub extern "user32" fn PostMessageW(hWnd: HWND, Msg: u32, wParam: usize, lParam: isize) c_int;
pub extern "user32" fn GetSystemMetrics(nIndex: c_int) c_int;
pub extern "user32" fn LoadImageW(
    hInst: HMODULE,
    name: ?[*:0]const u16,
    uType: u32,
    cxDesired: c_int,
    cyDesired: c_int,
    fuLoad: u32,
) HANDLE;
pub extern "user32" fn DestroyIcon(hIcon: HICON) c_int;
pub extern "user32" fn ShowWindow(hWnd: HWND, nCmdShow: c_int) c_int;
pub extern "user32" fn SetForegroundWindow(hWnd: HWND) c_int;
/// The window the user is currently working in; at click time that is the
/// app's own window, so a modal dialog can own it without plumbing.
pub extern "user32" fn GetForegroundWindow() HWND;
/// Release the mouse capture, so a posted non-client message starts its own
/// modal loop instead of feeding our event queue.
pub extern "user32" fn ReleaseCapture() c_int;
/// The cursor position (screen coordinates, low word x) of the last message
/// retrieved from the queue - the lParam a non-client drag wants.
pub extern "user32" fn GetMessagePos() u32;
pub extern "user32" fn GetCursorPos(lpPoint: ?*POINT) c_int;
pub extern "user32" fn FindWindowW(lpClassName: ?[*:0]const u16, lpWindowName: ?[*:0]const u16) HWND;

/// DWM window-corner preference (Windows 11): round the top-level window's
/// corners at the compositor level, the signature Win11 look for apps that
/// draw their own chrome. Values: 0 default, 1 don't round, 2 round, 3 round
/// small. Silently does nothing on older systems.
pub extern "dwmapi" fn DwmSetWindowAttribute(
    hwnd: HWND,
    dwAttribute: u32,
    pvAttribute: *const u32,
    cbAttribute: u32,
) isize;

pub const DWMWA_WINDOW_CORNER_PREFERENCE: u32 = 33;
/// Win10-style subtle corners: the small DWM radius, not Win11's big one.
pub const DWMWCP_ROUNDSMALL: u32 = 3;
/// Win11's default corner radius (the big round).
pub const DWMWCP_ROUND: u32 = 2;

/// Round the window's corners at the compositor level (DWM clips the
/// window; the client area keeps drawing edge-to-edge) - the signature
/// Win11 look for apps that draw their own chrome. Best effort: an older
/// Windows just ignores the attribute.
pub fn roundCorners(hwnd: HWND) void {
    var pref = DWMWCP_ROUND;
    _ = DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &pref, 4);
}
pub extern "user32" fn GetModuleHandleW(lpModuleName: ?[*:0]const u16) HMODULE;
pub extern "user32" fn RegisterClassExW(lpwcx: ?*const WNDCLASSEXW) u16;
pub extern "user32" fn CreateWindowExW(
    dwExStyle: u32,
    lpClassName: [*:0]const u16,
    lpWindowName: [*:0]const u16,
    dwStyle: u32,
    X: c_int,
    Y: c_int,
    nWidth: c_int,
    nHeight: c_int,
    hWndParent: HWND,
    hMenu: HMENU,
    hInstance: HMODULE,
    lpParam: ?*anyopaque,
) HWND;
pub extern "user32" fn DestroyWindow(hWnd: HWND) c_int;
pub extern "user32" fn DefWindowProcW(hWnd: HWND, Msg: u32, wParam: usize, lParam: isize) isize;
/// Forward a message to the window procedure a subclass replaced.
pub extern "user32" fn CallWindowProcW(
    lpPrevWndFunc: ?WndProc,
    hWnd: HWND,
    Msg: u32,
    wParam: usize,
    lParam: isize,
) isize;
pub extern "user32" fn GetWindowRect(hWnd: HWND, lpRect: ?*RECT) c_int;
/// Whether the window is currently maximized.
pub extern "user32" fn IsZoomed(hWnd: HWND) c_int;
pub extern "user32" fn CreatePopupMenu() HMENU;
pub extern "user32" fn AppendMenuW(
    hMenu: HMENU,
    uFlags: u32,
    idNewItem: usize,
    lpNewItem: ?[*:0]const u16,
) c_int;
pub extern "user32" fn TrackPopupMenu(
    hMenu: HMENU,
    uFlags: u32,
    x: c_int,
    y: c_int,
    nReserved: c_int,
    hWnd: HWND,
    prcRect: ?*anyopaque,
) c_int;
pub extern "user32" fn DestroyMenu(hMenu: HMENU) c_int;
pub extern "shell32" fn Shell_NotifyIconW(dwMessage: u32, pdata: ?*NOTIFYICONDATAW) c_int;
/// The shell's "open" dispatch: URLs go to the default browser, documents
/// and folders to their association (what an `<a href>` does).
pub extern "shell32" fn ShellExecuteW(
    hwnd: HWND,
    lpOperation: ?[*:0]const u16,
    lpFile: [*:0]const u16,
    lpParameters: ?[*:0]const u16,
    lpDirectory: ?[*:0]const u16,
    nShowCmd: c_int,
) HINSTANCE;
/// The path of the executable (or a module): what an app's assets sit next
/// to, whatever the working directory is.
pub extern "kernel32" fn GetModuleFileNameW(hModule: HMODULE, lpFilename: ?[*:0]u16, nSize: u32) u32;

/// The directory containing the running executable (allocator-owned).
/// Used to find bundled runtime assets next to the binary.
pub fn exeDir(allocator: std.mem.Allocator) ?[]u8 {
    if (!windows) {
        var buf: [4096]u8 = undefined;
        const n = std.c.readlink("/proc/self/exe", &buf, buf.len);
        if (n <= 0) return null;
        const exe = buf[0..@intCast(n)];
        const dir = std.fs.path.dirname(exe) orelse return null;
        return allocator.dupe(u8, dir) catch null;
    }
    var wbuf: [1024]u16 = undefined;
    const len = GetModuleFileNameW(null, @ptrCast(&wbuf), wbuf.len);
    if (len == 0) return null;
    const exe = std.unicode.utf16LeToUtf8Alloc(allocator, wbuf[0..len]) catch return null;
    defer allocator.free(exe);
    const dir = std.fs.path.dirname(exe) orelse return null;
    return allocator.dupe(u8, dir) catch null;
}

/// Open a URL or file path with the system default handler (UTF-8 in).
/// Returns false when the shell refuses (a return value of 32 or less).
/// Uses the page allocator for the transient UTF-16 conversion.
pub fn openUrl(url: []const u8) bool {
    if (!windows) {
        const allocator = std.heap.page_allocator;
        const z = dupeZ(allocator, url) catch return false;
        defer allocator.free(z);
        return zui_linux_open_url(z.ptr) != 0;
    }
    const allocator = std.heap.page_allocator;
    const wurl = std.unicode.utf8ToUtf16LeAllocZ(allocator, url) catch return false;
    defer allocator.free(wurl);
    const verb = std.unicode.utf8ToUtf16LeAllocZ(allocator, "open") catch return false;
    defer allocator.free(verb);
    return @intFromPtr(ShellExecuteW(null, verb.ptr, wurl.ptr, null, null, SW_SHOW)) > 32;
}

// ---- common file dialogs (comdlg32) ---------------------------------------
/// `OFN_PATHMUSTEXIST | OFN_FILEMUSTEXIST`: only existing files can be
/// picked, so the reader never has to second-guess the string.
pub const OFN_PATHMUSTEXIST: u32 = 0x0000_0800;
pub const OFN_FILEMUSTEXIST: u32 = 0x0000_1000;
pub const OFN_NOCHANGEDIR: u32 = 0x0000_0008;

pub const OPENFILENAMEW = extern struct {
    lStructSize: u32 = @sizeOf(OPENFILENAMEW),
    hwndOwner: HWND = null,
    hInstance: HMODULE = null,
    lpstrFilter: ?[*:0]const u16 = null,
    lpstrCustomFilter: ?[*:0]u16 = null,
    nMaxCustFilter: u32 = 0,
    nFilterIndex: u32 = 0,
    lpstrFile: ?[*:0]u16 = null,
    nMaxFile: u32 = 0,
    lpstrFileTitle: ?[*:0]u16 = null,
    nMaxFileTitle: u32 = 0,
    lpstrInitialDir: ?[*:0]const u16 = null,
    lpstrTitle: ?[*:0]const u16 = null,
    Flags: u32 = 0,
    nFileOffset: u16 = 0,
    nFileExtension: u16 = 0,
    lpstrDefExt: ?[*:0]const u16 = null,
    lCustData: usize = 0,
    lpfnHook: ?*anyopaque = null,
    lpTemplateName: ?[*:0]const u16 = null,
    pvReserved: ?*anyopaque = null,
    dwReserved: u32 = 0,
    FlagsEx: u32 = 0,
};

/// True when the user picked a file (the path is in `ofn.lpstrFile`).
pub extern "comdlg32" fn GetOpenFileNameW(ofn: *OPENFILENAMEW) c_int;
pub extern "comdlg32" fn GetSaveFileNameW(ofn: *OPENFILENAMEW) c_int;

/// `OFN_OVERWRITEPROMPT`: ask before replacing an existing file.
pub const OFN_OVERWRITEPROMPT: u32 = 0x0000_0002;

/// Show the native "save file" dialog: same filter format as `pickOpenFile`,
/// `defaultName` seeds the file-name box (extension from `filter` is applied
/// by lpstrDefExt when omitted). Returns the picked path (UTF-8,
/// allocator-owned), or null when the user cancelled.
pub fn pickSaveFile(allocator: std.mem.Allocator, title: []const u8, filter: []const u8, defaultName: []const u8) ?[]u8 {
    if (!windows) return linuxPickFile(allocator, true, title, filter, defaultName);
    var file_buf: [4096]u16 = undefined;
    @memset(&file_buf, 0);
    // Seed the file name box; the buffer keeps room for a longer edited path.
    const wseed = std.unicode.utf8ToUtf16LeAlloc(allocator, defaultName) catch return null;
    defer allocator.free(wseed);
    const seed_len = @min(wseed.len, file_buf.len - 1);
    @memcpy(file_buf[0..seed_len], wseed[0..seed_len]);
    const wtitle = std.unicode.utf8ToUtf16LeAllocZ(allocator, title) catch return null;
    defer allocator.free(wtitle);
    // The filter's label\0pattern\0\0 layout: convert in two passes.
    var wfilter_buf: [1024]u16 = undefined;
    var wf_len: usize = 0;
    var it = std.mem.splitScalar(u8, filter, 0);
    while (it.next()) |part| {
        if (part.len == 0) break;
        const w = std.unicode.utf8ToUtf16LeAlloc(allocator, part) catch return null;
        defer allocator.free(w);
        if (wf_len + w.len + 2 > wfilter_buf.len) break;
        @memcpy(wfilter_buf[wf_len .. wf_len + w.len], w);
        wf_len += w.len + 1;
    }
    if (wf_len == 0) {
        wfilter_buf[0] = 0;
        wfilter_buf[1] = 0;
        wf_len = 2;
    } else wfilter_buf[wf_len] = 0;

    var ofn: OPENFILENAMEW = .{};
    ofn.lpstrFilter = @ptrCast(&wfilter_buf);
    ofn.lpstrFile = @ptrCast(&file_buf);
    ofn.nMaxFile = file_buf.len;
    ofn.lpstrTitle = wtitle.ptr;
    ofn.Flags = OFN_PATHMUSTEXIST | OFN_OVERWRITEPROMPT | OFN_NOCHANGEDIR;
    if (GetSaveFileNameW(&ofn) == 0) return null;
    const len = std.mem.indexOfScalar(u16, &file_buf, 0) orelse return null;
    return std.unicode.utf16LeToUtf8Alloc(allocator, file_buf[0..len]) catch null;
}

/// Show the native "open file" dialog and return the picked path (UTF-8,
/// allocator-owned), or null when the user cancelled. `filter` is the
/// classic comdlg32 form: `"CSV\0*.csv\0Parquet\0*.parquet\0"` (NUL-
/// separated pairs, double-NUL terminated) as a UTF-8 string - this helper
/// converts the embedded NULs along the way.
pub fn pickOpenFile(allocator: std.mem.Allocator, title: []const u8, filter: []const u8) ?[]u8 {
    if (!windows) return linuxPickFile(allocator, false, title, filter, "");
    var file_buf: [4096]u16 = undefined;
    @memset(&file_buf, 0);
    const wtitle = std.unicode.utf8ToUtf16LeAllocZ(allocator, title) catch return null;
    defer allocator.free(wtitle);
    // The filter's label\0pattern\0\0 layout: convert in two passes.
    var wfilter_buf: [1024]u16 = undefined;
    var wf_len: usize = 0;
    var it = std.mem.splitScalar(u8, filter, 0);
    while (it.next()) |part| {
        if (part.len == 0) break;
        const w = std.unicode.utf8ToUtf16LeAlloc(allocator, part) catch return null;
        defer allocator.free(w);
        if (wf_len + w.len + 2 > wfilter_buf.len) break;
        @memcpy(wfilter_buf[wf_len .. wf_len + w.len], w);
        wf_len += w.len + 1;
    }
    if (wf_len == 0) {
        wfilter_buf[0] = 0;
        wfilter_buf[1] = 0;
        wf_len = 2;
    } else wfilter_buf[wf_len] = 0;

    var ofn: OPENFILENAMEW = .{};
    ofn.lpstrFilter = @ptrCast(&wfilter_buf);
    ofn.lpstrFile = @ptrCast(&file_buf);
    ofn.nMaxFile = file_buf.len;
    ofn.lpstrTitle = wtitle.ptr;
    ofn.Flags = OFN_PATHMUSTEXIST | OFN_FILEMUSTEXIST | OFN_NOCHANGEDIR;
    if (GetOpenFileNameW(&ofn) == 0) return null;
    const len = std.mem.indexOfScalar(u16, &file_buf, 0) orelse return null;
    return std.unicode.utf16LeToUtf8Alloc(allocator, file_buf[0..len]) catch null;
}

// ---- WinHTTP (Elasticsearch REST calls) ------------------------------------
pub const HINTERNET = ?*anyopaque;

pub extern "winhttp" fn WinHttpOpen(
    pszAgentW: ?[*:0]const u16,
    dwAccessType: u32,
    pszProxyW: ?[*:0]const u16,
    pszProxyBypassW: ?[*:0]const u16,
    dwFlags: u32,
) HINTERNET;
pub extern "winhttp" fn WinHttpCloseHandle(hInternet: HINTERNET) c_int;
pub extern "winhttp" fn WinHttpConnect(
    hSession: HINTERNET,
    pszServerNameW: [*:0]const u16,
    nServerPort: u16,
    dwReserved: u32,
) HINTERNET;
/// `WinHttpOpenRequest`: `verb` / `obj` are NUL-terminated UTF-16, the
/// version is `HTTP/1.1` when null.
pub extern "winhttp" fn WinHttpOpenRequest(
    hConnect: HINTERNET,
    pszVerbW: ?[*:0]const u16,
    pszObjNameW: [*:0]const u16,
    pszVersionW: ?[*:0]const u16,
    pszReferrerW: ?[*:0]const u16,
    ppwszAcceptTypesW: ?[*]const ?[*:0]const u16,
    dwFlags: u32,
) HINTERNET;
pub extern "winhttp" fn WinHttpSetCredentials(
    hRequest: HINTERNET,
    AuthTargets: u32,
    AuthScheme: u32,
    pszUserNameW: ?[*:0]const u16,
    pszPasswordW: ?[*:0]const u16,
    pAuthParams: ?*anyopaque,
) c_int;
pub extern "winhttp" fn WinHttpSendRequest(
    hRequest: HINTERNET,
    lpszHeadersW: ?[*:0]const u16,
    dwHeadersLength: u32,
    lpOptional: ?*const anyopaque,
    dwOptionalLength: u32,
    dwTotalLength: u32,
    dwContext: usize,
) c_int;
pub extern "winhttp" fn WinHttpReceiveResponse(hRequest: HINTERNET, lpReserved: ?*anyopaque) c_int;
pub extern "winhttp" fn WinHttpQueryDataAvailable(hRequest: HINTERNET, lpdwNumberOfBytesAvailable: *u32) c_int;
pub extern "winhttp" fn WinHttpReadData(hRequest: HINTERNET, lpBuffer: *anyopaque, dwNumberOfBytesToRead: u32, lpdwNumberOfBytesRead: *u32) c_int;

/// WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, no per-request flags.
pub const winhttp_default_proxy: u32 = 0;
/// WINHTTP_FLAG_SECURE (https).
pub const winhttp_secure: u32 = 0x0080_0000;
/// WINHTTP_AUTH_TARGET_SERVER + WINHTTP_AUTH_SCHEME_BASIC.
pub const winhttp_auth_server: u32 = 0x0000_0001;
pub const winhttp_auth_basic: u32 = 0x0000_0001;
/// 443 is https, 80 plain http; anything else passes through verbatim.
pub const winhttp_port_https: u16 = 443;
pub const winhttp_port_http: u16 = 80;

/// One simple GET over WinHTTP: `url` is `http(s)://host[:port]/path`.
/// Returns the response body (allocator-owned) plus the HTTP status (0 on
/// transport failure). Basic auth is sent when both user and pass are
/// non-empty. No redirects are followed.
pub const HttpResult = struct { status: u32, body: []u8 };

pub fn httpGet(allocator: std.mem.Allocator, url: []const u8, user: ?[]const u8, pass: ?[]const u8) !HttpResult {
    if (!windows) return linuxHttpGet(allocator, url, user, pass);
    const url_parsed = parseUrl(url) orelse return error.InvalidUrl;

    const port: u16 = url_parsed.port orelse
        (if (std.mem.eql(u8, url_parsed.scheme, "https")) winhttp_port_https else winhttp_port_http);
    const secure = std.mem.eql(u8, url_parsed.scheme, "https");

    const wagent = std.unicode.utf8ToUtf16LeAllocZ(allocator, "MyTable") catch return error.Oom;
    defer allocator.free(wagent);
    const session = WinHttpOpen(wagent.ptr, winhttp_default_proxy, null, null, 0) orelse return error.HttpOpenFailed;
    defer _ = WinHttpCloseHandle(session);

    const whost = std.unicode.utf8ToUtf16LeAllocZ(allocator, url_parsed.host) catch return error.Oom;
    defer allocator.free(whost);
    const connect = WinHttpConnect(session, whost.ptr, port, 0) orelse return error.HttpConnectFailed;
    defer _ = WinHttpCloseHandle(connect);

    const wverb = std.unicode.utf8ToUtf16LeAllocZ(allocator, "GET") catch return error.Oom;
    defer allocator.free(wverb);
    const wpath = std.unicode.utf8ToUtf16LeAllocZ(allocator, url_parsed.path) catch return error.Oom;
    defer allocator.free(wpath);
    const flags: u32 = if (secure) winhttp_secure else 0;
    const request = WinHttpOpenRequest(connect, wverb.ptr, wpath.ptr, null, null, null, flags) orelse
        return error.HttpOpenRequestFailed;
    defer _ = WinHttpCloseHandle(request);

    if (user != null and pass != null) {
        // Basic auth sent proactively in the header (Elasticsearch expects
        // it without a challenge round).
        const pair = try std.fmt.allocPrint(allocator, "{s}:{s}", .{ user.?, pass.? });
        defer allocator.free(pair);
        var b64: [4096]u8 = undefined;
        const enc_len = base64Encode(&b64, pair);
        const header_txt = try std.fmt.allocPrint(allocator, "Authorization: Basic {s}\r\n", .{b64[0..enc_len]});
        defer allocator.free(header_txt);
        const wheader = std.unicode.utf8ToUtf16LeAllocZ(allocator, header_txt) catch return error.Oom;
        defer allocator.free(wheader);
        if (WinHttpSendRequest(request, wheader.ptr, @intCast(header_txt.len), null, 0, 0, 0) == 0)
            return error.HttpSendFailed;
    } else {
        if (WinHttpSendRequest(request, null, 0, null, 0, 0, 0) == 0) return error.HttpSendFailed;
    }
    if (WinHttpReceiveResponse(request, null) == 0) return error.HttpNoResponse;

    var body: std.ArrayList(u8) = .empty;
    errdefer body.deinit(allocator);
    var avail: u32 = 0;
    while (WinHttpQueryDataAvailable(request, &avail) != 0 and avail > 0) {
        const chunk = try allocator.alloc(u8, avail);
        defer allocator.free(chunk);
        var read: u32 = 0;
        if (WinHttpReadData(request, @ptrCast(chunk.ptr), avail, &read) == 0) break;
        if (read == 0) break;
        try body.appendSlice(allocator, chunk[0..read]);
    }
    return .{ .status = 200, .body = try body.toOwnedSlice(allocator) };
}

/// Split `scheme://host[:port]/path` (path may be empty → "/").
fn parseUrl(url: []const u8) ?struct { scheme: []const u8, host: []const u8, port: ?u16, path: []const u8 } {
    const scheme_end = std.mem.indexOf(u8, url, "://") orelse return null;
    const scheme = url[0..scheme_end];
    var rest = url[scheme_end + 3 ..];
    if (rest.len == 0) return null;
    const path_start = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
    const authority = rest[0..path_start];
    if (path_start < rest.len) rest = rest[path_start..] else rest = "/";
    // The authority is host[:port]; IPv6 is not handled (ES workbenches do
    // not use it in practice here).
    const port_idx = std.mem.lastIndexOfScalar(u8, authority, ':');
    if (port_idx) |i| {
        const host = authority[0..i];
        const port = std.fmt.parseInt(u16, authority[i + 1 ..], 10) catch {
            return .{ .scheme = scheme, .host = authority, .port = null, .path = rest };
        };
        return .{ .scheme = scheme, .host = host, .port = port, .path = rest };
    }
    return .{ .scheme = scheme, .host = authority, .port = null, .path = rest };
}

/// Standard base64 (RFC 4648) over a small buffer; returns the length.
fn base64Encode(out: []u8, in: []const u8) usize {
    const tbl = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    var o: usize = 0;
    var i: usize = 0;
    while (i + 3 <= in.len) : (i += 3) {
        const n = (@as(u24, in[i]) << 16) | (@as(u24, in[i + 1]) << 8) | in[i + 2];
        if (o + 4 > out.len) break;
        out[o + 0] = tbl[(n >> 18) & 63];
        out[o + 1] = tbl[(n >> 12) & 63];
        out[o + 2] = tbl[(n >> 6) & 63];
        out[o + 3] = tbl[n & 63];
        o += 4;
    }
    const rem = in.len - i;
    if (rem == 1 and o + 4 <= out.len) {
        const n = @as(u24, in[i]) << 16;
        out[o + 0] = tbl[(n >> 18) & 63];
        out[o + 1] = tbl[(n >> 12) & 63];
        out[o + 2] = '=';
        out[o + 3] = '=';
        o += 4;
    } else if (rem == 2 and o + 4 <= out.len) {
        const n = (@as(u24, in[i]) << 16) | (@as(u24, in[i + 1]) << 8);
        out[o + 0] = tbl[(n >> 18) & 63];
        out[o + 1] = tbl[(n >> 12) & 63];
        out[o + 2] = tbl[(n >> 6) & 63];
        out[o + 3] = '=';
        o += 4;
    }
    return o;
}

// ---- small kernel32 file IO (JSON persistence) ------------------------------
pub const GENERIC_WRITE: u32 = 0x4000_0000;
pub const GENERIC_READ: u32 = 0x8000_0000;
pub const CREATE_ALWAYS: u32 = 2;
/// `OPEN_ALWAYS`: create the file when missing, open it otherwise.
pub const OPEN_ALWAYS: u32 = 4;
/// `FILE_APPEND_DATA`: the write goes to the end regardless of the offset.
pub const FILE_APPEND_DATA: u32 = 0x0004;
pub const OPEN_EXISTING: u32 = 3;
pub const FILE_SHARE_READ: u32 = 1;
pub const INVALID_HANDLE_VALUE: HANDLE = @ptrFromInt(@as(usize, @bitCast(-@as(isize, 1))));

pub extern "kernel32" fn CreateFileW(
    lpFileName: [*:0]const u16,
    dwDesiredAccess: u32,
    dwShareMode: u32,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: u32,
    dwFlagsAndAttributes: u32,
    hTemplateFile: HANDLE,
) HANDLE;
pub extern "kernel32" fn ReadFile(
    hFile: HANDLE,
    lpBuffer: *anyopaque,
    nNumberOfBytesToRead: u32,
    lpNumberOfBytesRead: *u32,
    lpOverlapped: ?*anyopaque,
) c_int;
pub extern "kernel32" fn WriteFile(
    hFile: HANDLE,
    lpBuffer: ?*const anyopaque,
    nNumberOfBytesToWrite: u32,
    lpNumberOfBytesWritten: *u32,
    lpOverlapped: ?*anyopaque,
) c_int;
pub extern "kernel32" fn CloseHandle(hObject: HANDLE) c_int;
pub extern "kernel32" fn GetEnvironmentVariableW(
    lpName: [*:0]const u16,
    lpBuffer: ?[*]u16,
    nSize: u32,
) u32;

/// `%APPDATA%\MyTable\name`, or null when APPDATA is unset. Allocator-owned.
pub fn appDataPath(allocator: std.mem.Allocator, sub: []const u8) ![]u8 {
    if (!windows) return linuxAppDataPath(allocator, sub);
    var wname: [256]u16 = undefined;
    const wappdata = std.unicode.utf8ToUtf16LeAllocZ(allocator, "APPDATA") catch return error.Oom;
    defer allocator.free(wappdata);
    const len = GetEnvironmentVariableW(wappdata.ptr, @ptrCast(&wname), wname.len);
    if (len == 0 or len > wname.len) return error.NoAppData;
    const appdata = try std.unicode.utf16LeToUtf8Alloc(allocator, wname[0..len]);
    defer allocator.free(appdata);
    return std.fs.path.join(allocator, &.{ appdata, "MyTable", sub });
}

/// Read a whole UTF-8 file (allocator-owned). Null when it does not exist.
pub fn readFileAlloc(allocator: std.mem.Allocator, path: []const u8) ?[]u8 {
    if (!windows) return linuxReadFileAlloc(allocator, path);
    const wpath = std.unicode.utf8ToUtf16LeAllocZ(allocator, path) catch return null;
    defer allocator.free(wpath);
    const h = CreateFileW(wpath.ptr, GENERIC_READ, FILE_SHARE_READ, null, OPEN_EXISTING, 0, null);
    if (h == INVALID_HANDLE_VALUE or h == null) return null;
    defer _ = CloseHandle(h);
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    var tmp: [4096]u8 = undefined;
    var got: u32 = 0;
    while (ReadFile(h, @ptrCast(&tmp), tmp.len, &got, null) != 0 and got > 0) {
        buf.appendSlice(allocator, tmp[0..got]) catch return null;
    }
    return buf.toOwnedSlice(allocator) catch null;
}

/// Overwrite a UTF-8 file (creating the directories along the way is the
/// caller's job).
pub fn writeFile(allocator: std.mem.Allocator, path: []const u8, data: []const u8) bool {
    if (!windows) return linuxWriteFile(allocator, path, data, false);
    const wpath = std.unicode.utf8ToUtf16LeAllocZ(allocator, path) catch return false;
    defer allocator.free(wpath);
    const h = CreateFileW(wpath.ptr, GENERIC_WRITE, 0, null, CREATE_ALWAYS, 0, null);
    if (h == INVALID_HANDLE_VALUE or h == null) return false;
    defer _ = CloseHandle(h);
    var written: u32 = 0;
    while (written < data.len) {
        const chunk_len: u32 = @intCast(@min(data.len - written, 0x7fff_ffff));
        var wrote: u32 = 0;
        if (WriteFile(h, @ptrCast(data.ptr + written), chunk_len, &wrote, null) == 0) return false;
        if (wrote == 0) return false;
        written += wrote;
    }
    return true;
}

/// Append `data` to a UTF-8 file, creating it when missing.
pub fn appendFile(allocator: std.mem.Allocator, path: []const u8, data: []const u8) bool {
    if (!windows) return linuxWriteFile(allocator, path, data, true);
    const wpath = std.unicode.utf8ToUtf16LeAllocZ(allocator, path) catch return false;
    defer allocator.free(wpath);
    const h = CreateFileW(wpath.ptr, FILE_APPEND_DATA, 0, null, OPEN_ALWAYS, 0, null);
    if (h == INVALID_HANDLE_VALUE or h == null) return false;
    defer _ = CloseHandle(h);
    var written: u32 = 0;
    while (written < data.len) {
        const chunk_len: u32 = @intCast(@min(data.len - written, 0x7fff_ffff));
        var wrote: u32 = 0;
        if (WriteFile(h, @ptrCast(data.ptr + written), chunk_len, &wrote, null) == 0) return false;
        if (wrote == 0) return false;
        written += wrote;
    }
    return true;
}

extern "kernel32" fn CreateDirectoryW(path_name: [*:0]const u16, security_attributes: ?*anyopaque) c_int;

/// Create every directory along `path` (`%APPDATA%\MyTable` style: the
/// final component included). Per-prefix mkdirs; already-exists and drive
/// roots are ignored - a following read/write reports any real problem.
pub fn ensureDir(alloc: std.mem.Allocator, path: []const u8) void {
    if (!windows) return linuxEnsureDir(alloc, path);
    // Walk the separators and mkdir each prefix. The drive root ("X:\")
    // seeds the walk: mkdir of a bare drive fails harmlessly, so the
    // absolute prefixes are built straight from `path` (a component
    // iterator would drop the drive and make the prefixes relative).
    var i: usize = 0;
    if (path.len >= 3 and path[1] == ':') i = 3;
    while (i < path.len) {
        const end = std.mem.indexOfAnyPos(u8, path, i, "\\/") orelse path.len;
        mkdirUtf8(alloc, path[0..end]);
        if (end == path.len) break;
        i = end + 1;
    }
}

fn mkdirUtf8(alloc: std.mem.Allocator, prefix: []const u8) void {
    if (prefix.len == 0) return;
    const w = std.unicode.utf8ToUtf16LeAllocZ(alloc, prefix) catch return;
    defer alloc.free(w);
    _ = CreateDirectoryW(w.ptr, null);
}

/// An icon pair as Win32 wants it: a small one for the title bar and a big
/// one for Alt+Tab / the taskbar. Load it with `loadFile` (an .ico that
/// embeds several sizes is ideal) and release with `destroy`; an `Icon`
/// holds raw shared-by-handle values, copying it does not copy the handles.
pub const Icon = struct {
    small: HICON = null,
    big: HICON = null,

    /// Load an icon from a UTF-8 path to an .ico file (PNG / other formats
    /// are not supported by LoadImageW; ship an .ico with 16 and 32 bpp
    /// sizes inside). A relative path is searched relative to the executable
    /// directory first, then as given, so an icon installed next to the exe
    /// loads no matter what the working directory is. Returns
    /// `error.IconLoadFailed` when neither variant could be loaded.
    pub fn loadFile(allocator: std.mem.Allocator, path: []const u8) !Icon {
        if (!windows) return error.IconLoadFailed;
        const candidates = exeRelativeCandidates(allocator, path) catch &.{path};

        for (candidates) |candidate| {
            if (iconFromPath(allocator, candidate)) |icon| {
                if (candidates.len > 1) allocator.free(candidates[0]);
                return icon;
            }
        }
        if (candidates.len > 1) allocator.free(candidates[0]);
        return error.IconLoadFailed;
    }

    fn iconFromPath(allocator: std.mem.Allocator, path: []const u8) ?Icon {
        const wpath = std.unicode.utf8ToUtf16LeAllocZ(allocator, path) catch return null;
        defer allocator.free(wpath);

        // Zero sizes mean "system metrics": 32-ish for the big icon and
        // 16-ish for the small one; LoadImageW picks the closest size the
        // .ico actually contains and scales if needed.
        const big = LoadImageW(
            null,
            wpath.ptr,
            IMAGE_ICON,
            GetSystemMetrics(SM_CXICON),
            GetSystemMetrics(SM_CYICON),
            LR_LOADFROMFILE,
        );
        const small = LoadImageW(
            null,
            wpath.ptr,
            IMAGE_ICON,
            GetSystemMetrics(SM_CXSMICON),
            GetSystemMetrics(SM_CYSMICON),
            LR_LOADFROMFILE,
        );
        if (big == null and small == null) return null;
        return .{ .small = small, .big = big };
    }

    /// `[exe_dir/path, path]` for a relative path (absolute paths come back
    /// unchanged from `join`); the second slot reuses the caller's slice.
    fn exeRelativeCandidates(allocator: std.mem.Allocator, path: []const u8) ![]const []const u8 {
        var wbuf: [1024]u16 = undefined;
        const len = GetModuleFileNameW(null, @ptrCast(&wbuf), wbuf.len);
        if (len == 0) return &.{path};
        const exe = std.unicode.utf16LeToUtf8Alloc(allocator, wbuf[0..len]) catch return &.{path};
        defer allocator.free(exe);
        const exe_dir = std.fs.path.dirname(exe) orelse return &.{path};
        const joined = try std.fs.path.join(allocator, &.{ exe_dir, path });
        const out = try allocator.alloc([]const u8, 2);
        out[0] = joined;
        out[1] = path;
        return out;
    }

    /// Release the handles loaded by `loadFile`; safe to call twice.
    pub fn destroy(self: *Icon) void {
        if (!windows) {
            self.* = .{};
            return;
        }
        if (self.big) |h| _ = DestroyIcon(h);
        if (self.small) |h| _ = DestroyIcon(h);
        self.* = .{};
    }
};

// ---------------------------------------------------------------------------
// Linux (POSIX / XDG) counterparts of the small system services above.
//
// The names stay under `win32` for call-site compatibility, but on Linux
// these are ordinary POSIX / libcurl / XDG-portal operations.
// ---------------------------------------------------------------------------

fn dupeZ(allocator: std.mem.Allocator, s: []const u8) ![:0]u8 {
    const out = try allocator.allocSentinel(u8, s.len, 0);
    @memcpy(out[0..s.len], s);
    return out;
}

extern fn zui_linux_open_url(url: [*:0]const u8) c_int;
extern fn zui_linux_pick_file(
    save: c_int,
    title: [*:0]const u8,
    filter: [*:0]const u8,
    default_name: [*:0]const u8,
    out: [*]u8,
    cap: usize,
) isize;
extern fn zui_linux_http_get(
    url: [*:0]const u8,
    user: ?[*:0]const u8,
    pass: ?[*:0]const u8,
    body: *?[*]u8,
    body_len: *usize,
) c_int;
extern fn zui_linux_free(ptr: ?*anyopaque) void;

fn linuxAppDataPath(allocator: std.mem.Allocator, sub: []const u8) ![]u8 {
    const config = std.c.getenv("XDG_CONFIG_HOME");
    if (config) |p| {
        if (p[0] != 0) {
            return std.fs.path.join(allocator, &.{ std.mem.span(p), "MyTable", sub });
        }
    }
    const home = std.c.getenv("HOME") orelse return error.NoAppData;
    if (home[0] == 0) return error.NoAppData;
    return std.fs.path.join(allocator, &.{ std.mem.span(home), ".config", "MyTable", sub });
}

fn linuxPickFile(
    allocator: std.mem.Allocator,
    save: bool,
    title: []const u8,
    filter: []const u8,
    default_name: []const u8,
) ?[]u8 {
    const title_z = dupeZ(allocator, title) catch return null;
    defer allocator.free(title_z);
    const filter_z = dupeZ(allocator, filter) catch return null;
    defer allocator.free(filter_z);
    const name_z = dupeZ(allocator, default_name) catch return null;
    defer allocator.free(name_z);
    var buf: [4096]u8 = undefined;
    const n = zui_linux_pick_file(
        if (save) 1 else 0,
        title_z.ptr,
        filter_z.ptr,
        name_z.ptr,
        &buf,
        buf.len,
    );
    if (n <= 0) return null;
    return allocator.dupe(u8, buf[0..@intCast(n)]) catch null;
}

fn linuxHttpGet(
    allocator: std.mem.Allocator,
    url: []const u8,
    user: ?[]const u8,
    pass: ?[]const u8,
) !HttpResult {
    const url_z = try dupeZ(allocator, url);
    defer allocator.free(url_z);
    const user_z = if (user) |u| try dupeZ(allocator, u) else null;
    defer if (user_z) |u| allocator.free(u);
    const pass_z = if (pass) |p| try dupeZ(allocator, p) else null;
    defer if (pass_z) |p| allocator.free(p);
    var body: ?[*]u8 = null;
    var body_len: usize = 0;
    const status = zui_linux_http_get(url_z.ptr, if (user_z) |u| u.ptr else null, if (pass_z) |p| p.ptr else null, &body, &body_len);
    if (status < 0) return error.HttpRequestFailed;
    defer zui_linux_free(if (body) |b| @ptrCast(b) else null);
    const copy = try allocator.dupe(u8, if (body) |b| b[0..body_len] else &.{});
    return .{ .status = @intCast(status), .body = copy };
}

fn linuxReadFileAlloc(allocator: std.mem.Allocator, path: []const u8) ?[]u8 {
    const path_z = dupeZ(allocator, path) catch return null;
    defer allocator.free(path_z);
    const fd = std.c.open(path_z.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return null;
    defer _ = std.c.close(fd);
    var out: std.ArrayList(u8) = .empty;
    var tmp: [8192]u8 = undefined;
    while (true) {
        const n = std.c.read(fd, &tmp, tmp.len);
        if (n < 0) {
            out.deinit(allocator);
            return null;
        }
        if (n == 0) break;
        out.appendSlice(allocator, tmp[0..@intCast(n)]) catch {
            out.deinit(allocator);
            return null;
        };
    }
    return out.toOwnedSlice(allocator) catch null;
}

fn linuxWriteFile(allocator: std.mem.Allocator, path: []const u8, data: []const u8, append: bool) bool {
    const path_z = dupeZ(allocator, path) catch return false;
    defer allocator.free(path_z);
    const flags: std.c.O = if (append)
        .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }
    else
        .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true };
    const fd = std.c.open(path_z.ptr, flags, @as(std.c.mode_t, 0o644));
    if (fd < 0) return false;
    defer _ = std.c.close(fd);
    var written: usize = 0;
    while (written < data.len) {
        const n = std.c.write(fd, data.ptr + written, data.len - written);
        if (n <= 0) return false;
        written += @intCast(n);
    }
    return true;
}

fn linuxEnsureDir(allocator: std.mem.Allocator, path: []const u8) void {
    if (path.len == 0) return;
    var i: usize = 1; // keep the leading '/'
    while (i <= path.len) : (i += 1) {
        if (i < path.len and path[i] != '/') continue;
        const prefix = path[0..i];
        if (prefix.len == 0) continue;
        const prefix_z = dupeZ(allocator, prefix) catch return;
        defer allocator.free(prefix_z);
        _ = std.c.mkdir(prefix_z.ptr, @as(std.c.mode_t, 0o755));
    }
}
