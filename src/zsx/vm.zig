//! A thin Zig wrapper over the QuickJS-ng C API.
//!
//! zsx runs TypeScript components on a dedicated engine thread (QuickJS is
//! single-threaded by contract), and the only values that ever cross the
//! JS/Zig boundary are:
//!
//!   * source code going in (`eval`),
//!   * a JSON snapshot of the component tree coming out (`__zsx_commit`),
//!   * event callbacks going back in (`__zsx_dispatch`).
//!
//! The wrapper therefore covers the small part of the API that needs:
//! runtime/context lifecycle, evaluation, native function registration and
//! exception reporting.
//!
//! Reference counting, per `quickjs.h`: a `JSValue` returned by value is
//! owned (free it), a borrowed one is passed as `JSValueConst` — which, in
//! quickjs-ng's default build, `#define`s to plain `JSValue` (the
//! `JS_CHECK_JSVALUE` build mode that makes it a distinct pointer type does
//! not produce working code). Setters steal their `val` argument; `this_obj`
//! arguments are borrowed. The special values (`JS_UNDEFINED` and friends)
//! are C macros built from compound literals, which translate-c cannot
//! turn into Zig, so they are rebuilt here (see `mkval`).
//!
//! The QuickJS objects themselves are compiled with MSVC's cl.exe (like
//! `zsk.cpp`): quickjs.c is C11 and links against the dynamic CRT, so it
//! cannot be compiled by Zig's clang either.

const std = @import("std");
const log = @import("log.zig");
const q = @import("quickjs");

/// Evaluation flags (see `quickjs.h`): plain global-scope script eval.
pub const EVAL_GLOBAL: c_int = 0;

/// A native function callable from JS (matches QuickJS' `JSCFunction`).
pub const CFunction = *const fn (
    ?*q.JSContext,
    q.JSValue,
    c_int,
    [*c]q.JSValue,
) callconv(.c) q.JSValue;

/// Build a primitive `JSValue` the way QuickJS' `JS_MKVAL` macro does.
pub fn mkval(tag: i64, val: u32) q.JSValue {
    return .{ .u = .{ .uint64 = val }, .tag = tag };
}

/// The JS `undefined` value (QuickJS' macro, materialized).
pub fn undef() q.JSValue {
    return mkval(q.JS_TAG_UNDEFINED, 0);
}

/// A QuickJS runtime + context pair, owned by the engine thread.
pub const Vm = struct {
    rt: *q.JSRuntime,
    ctx: *q.JSContext,

    /// Create the runtime and the context. Must be called from the thread
    /// that will later drive it (QuickJS is single-threaded).
    pub fn init() !Vm {
        const rt = q.JS_NewRuntime() orelse return error.OutOfMemory;
        errdefer q.JS_FreeRuntime(rt);
        // QuickJS defaults to a small JS stack; the workbench's 100-row
        // grids render/serialize deeper than that on Linux.
        q.JS_SetMaxStackSize(rt, 8 * 1024 * 1024);
        const ctx = q.JS_NewContext(rt) orelse return error.OutOfMemory;
        return .{ .rt = rt, .ctx = ctx };
    }

    /// Tear the context and the runtime down. Also engine thread only.
    pub fn deinit(self: *Vm) void {
        q.JS_FreeContext(self.ctx);
        q.JS_FreeRuntime(self.rt);
    }

    /// Set the pointer `JS_GetContextOpaque` returns (how natives reach
    /// back to the `Host` that owns this VM).
    pub fn setOpaque(self: *Vm, ptr: *anyopaque) void {
        q.JS_SetContextOpaque(self.ctx, ptr);
    }

    /// Register a native function on the global object.
    pub fn registerGlobal(self: *Vm, name: [:0]const u8, func: CFunction, argc: c_int) void {
        const global = q.JS_GetGlobalObject(self.ctx);
        defer _ = q.JS_FreeValue(self.ctx, global);
        const fn_obj = q.JS_NewCFunction(self.ctx, func, name.ptr, argc);
        _ = q.JS_SetPropertyStr(self.ctx, global, name.ptr, fn_obj);
    }

    /// Evaluate `source` as a script in the global scope, for effect.
    pub fn eval(self: *Vm, source: []const u8, filename: []const u8) !void {
        var fname_buf: [512]u8 = undefined;
        const fname = std.fmt.bufPrint(&fname_buf, "{s}", .{filename}) catch "zsx";
        const result = q.JS_Eval(self.ctx, source.ptr, source.len, fname.ptr, EVAL_GLOBAL);
        defer _ = q.JS_FreeValue(self.ctx, result);
        if (q.JS_IsException(result)) {
            const msg = self.exceptionMessage();
            log.err("script error: {s}", .{msg});
            return error.ScriptError;
        }
    }

    /// Call the global function `name` with one integer argument (an event
    /// handler id). Used to route UI events back into JS.
    pub fn dispatchEvent(self: *Vm, name: [:0]const u8, handler_id: u32) !void {
        var argv: [1]q.JSValue = .{q.JS_NewInt32(self.ctx, @intCast(handler_id))};
        return self.callGlobal(name, argv[0..]);
    }

    /// Call the global function `name` with a handler id plus the pointer
    /// position (`__zsx_dispatch(id, x, y)`).
    pub fn dispatchPointerEvent(self: *Vm, name: [:0]const u8, handler_id: u32, x: f32, y: f32) !void {
        var argv: [3]q.JSValue = .{
            q.JS_NewInt32(self.ctx, @intCast(handler_id)),
            q.JS_NewFloat64(self.ctx, x),
            q.JS_NewFloat64(self.ctx, y),
        };
        return self.callGlobal(name, argv[0..]);
    }

    /// Call the global function `name` with a mixed argument list. Used for
    /// the host's replies to component code: `__zsx_resolve(seq, ok, json)`,
    /// and the native editor's text updates `__zsx_input(id, text)`.
    pub fn callGlobal(self: *Vm, name: [:0]const u8, argv: []q.JSValue) !void {
        const global = q.JS_GetGlobalObject(self.ctx);
        defer _ = q.JS_FreeValue(self.ctx, global);
        const func = q.JS_GetPropertyStr(self.ctx, global, name.ptr);
        defer _ = q.JS_FreeValue(self.ctx, func);
        if (q.JS_IsUndefined(func)) return error.NoDispatch;
        const this_val = undef();
        const result = q.JS_Call(self.ctx, func, this_val, @intCast(argv.len), argv.ptr);
        defer _ = q.JS_FreeValue(self.ctx, result);
        if (q.JS_IsException(result)) {
            const msg = self.exceptionMessage();
            log.err("error from the JS side of {s}: {s}", .{ name, msg });
            return error.ScriptError;
        }
    }

    /// Run the promise reactions QuickJS queued while the engine thread was
    /// away: `then` callbacks (which is how `zsx.call` delivers replies) only
    /// ever execute as pending jobs, so a host that calls into JS and never
    /// pumps the queue silently drops every continuation.
    pub fn runJobs(self: *Vm) void {
        while (true) {
            var job_ctx: ?*q.JSContext = null;
            const r = q.JS_ExecutePendingJob(self.rt, &job_ctx);
            if (r <= 0) break;
        }
    }

    /// Pull the pending exception off the context as a UTF-8 string.
    fn exceptionMessage(self: *Vm) []const u8 {
        const exc = q.JS_GetException(self.ctx);
        defer _ = q.JS_FreeValue(self.ctx, exc);
        var len: usize = 0;
        const ptr = q.JS_ToCStringLen(self.ctx, &len, exc);
        if (ptr == null) return "exception without a message";
        defer q.JS_FreeCString(self.ctx, ptr);
        return @as([*c]const u8, @ptrCast(ptr))[0..len];
    }
};
