//! Minimal blocking synchronization for the engine's worker mailbox.
//!
//! Windows uses kernel32 critical sections / condition variables; Linux uses
//! pthreads (the apps link libc on Linux anyway).

const std = @import("std");
const builtin = @import("builtin");
const windows = builtin.os.tag == .windows;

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

pub const Mutex = if (windows) struct {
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
} else struct {
    cs: std.c.pthread_mutex_t = std.c.PTHREAD_MUTEX_INITIALIZER,

    pub fn lock(self: *Mutex) void {
        _ = std.c.pthread_mutex_lock(&self.cs);
    }

    pub fn unlock(self: *Mutex) void {
        _ = std.c.pthread_mutex_unlock(&self.cs);
    }

    pub fn deinit(self: *Mutex) void {
        _ = std.c.pthread_mutex_destroy(&self.cs);
    }
};

pub const Condition = if (windows) struct {
    cv: CONDITION_VARIABLE = .{},

    /// The caller must hold `mutex`; it is released while waiting and
    /// reacquired before returning (Win32 semantics).
    pub fn wait(self: *Condition, mutex: *Mutex) void {
        _ = SleepConditionVariableCS(&self.cv, &mutex.cs, 0xFFFFFFFF);
    }

    pub fn signal(self: *Condition) void {
        WakeConditionVariable(&self.cv);
    }
} else struct {
    cv: std.c.pthread_cond_t = std.c.PTHREAD_COND_INITIALIZER,

    pub fn wait(self: *Condition, mutex: *Mutex) void {
        _ = std.c.pthread_cond_wait(&self.cv, &mutex.cs);
    }

    pub fn signal(self: *Condition) void {
        _ = std.c.pthread_cond_signal(&self.cv);
    }
};

extern "kernel32" fn GetTickCount64() callconv(.c) u64;

/// Milliseconds since an arbitrary monotonic origin. Only elapsed time is
/// meaningful (the engine's worker timeouts and the UI's input throttle).
pub fn millis() u64 {
    if (windows) return GetTickCount64();
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1000 + @as(u64, @intCast(ts.nsec)) / 1_000_000;
}
