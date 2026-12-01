//! Minimal Win32 locking primitives for the engine's worker mailbox.
//!
//! Zig 0.17's `std.Thread.Mutex` grew an `Io` parameter for the new async
//! runtime; the engine needs plain blocking OS synchronization, and zui is a
//! Windows-only stack anyway (see `zui.win32`), so the few kernel32 calls are
//! declared here directly.

const std = @import("std");

/// RTL_CRITICAL_SECTION (40 bytes on x64): the layout is internal to Win32,
/// but `InitializeCriticalSection` fills whatever we hand it, so only the size
/// and alignment must match.
pub const CRITICAL_SECTION = extern struct {
    debug_info: ?*anyopaque = null,
    lock_count: i32 = 0,
    recursion_count: i32 = 0,
    owning_thread: ?*anyopaque = null,
    lock_semaphore: ?*anyopaque = null,
    spin_count: usize = 0,
};

pub const CONDITION_VARIABLE = extern struct {
    ptr: ?*anyopaque = null,
};

extern "kernel32" fn InitializeCriticalSection(lpCriticalSection: *CRITICAL_SECTION) callconv(.c) void;
extern "kernel32" fn EnterCriticalSection(lpCriticalSection: *CRITICAL_SECTION) callconv(.c) void;
extern "kernel32" fn LeaveCriticalSection(lpCriticalSection: *CRITICAL_SECTION) callconv(.c) void;
extern "kernel32" fn DeleteCriticalSection(lpCriticalSection: *CRITICAL_SECTION) callconv(.c) void;
extern "kernel32" fn InitializeConditionVariable(cond: *CONDITION_VARIABLE) callconv(.c) void;
extern "kernel32" fn WakeConditionVariable(cond: *CONDITION_VARIABLE) callconv(.c) void;
extern "kernel32" fn SleepConditionVariableCS(
    cond: *CONDITION_VARIABLE,
    cs: *CRITICAL_SECTION,
    dw_milliseconds: u32,
) callconv(.c) i32;

pub const Mutex = struct {
    cs: CRITICAL_SECTION = .{},
    initialized: bool = false,

    pub fn lock(self: *Mutex) void {
        if (!self.initialized) {
            InitializeCriticalSection(&self.cs);
            self.initialized = true;
        }
        EnterCriticalSection(&self.cs);
    }

    pub fn unlock(self: *Mutex) void {
        LeaveCriticalSection(&self.cs);
    }

    pub fn deinit(self: *Mutex) void {
        if (self.initialized) DeleteCriticalSection(&self.cs);
    }
};

pub const Condition = struct {
    cv: CONDITION_VARIABLE = .{},

    /// The caller must hold `mutex`; it is released while waiting and
    /// reacquired before returning (Win32 semantics).
    pub fn wait(self: *Condition, mutex: *Mutex) void {
        _ = SleepConditionVariableCS(&self.cv, &mutex.cs, 0xFFFFFFFF);
    }

    pub fn signal(self: *Condition) void {
        WakeConditionVariable(&self.cv);
    }
};

extern "kernel32" fn GetTickCount64() callconv(.c) u64;

/// Milliseconds since boot; `std.time.milliTimestamp` is gone in 0.17 and the
/// engine only needs elapsed wall time.
pub fn millis() u64 {
    return GetTickCount64();
}
