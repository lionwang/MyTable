//! Hand-written Zig bindings over the subset of DuckDB's C API
//! (vendor/duckdb/duckdb.h, v2.0.1) that the data studio needs.
//!
//! The project compiles C headers with MSVC's cl.exe and translate-c, but
//! duckdb.h is a large flat surface we only touch a small part of, so the
//! declarations are written by hand following the same style as `zui.skia`.
//! Everything links against duckdb.dll through the duckdb.lib import library.

const std = @import("std");

/// Opaque handle: every duckdb handle is a pointer to a struct holding a
/// single `internal_ptr` (see duckdb.h's `struct _duckdb_database`).
const Handle = extern struct {
    internal_ptr: ?*anyopaque = null,
};

pub const Database = *Handle;
pub const Connection = *Handle;
pub const DataChunk = *Handle;
pub const Vector = *Handle;

pub const State = enum(c_int) {
    success = 0,
    error_ = 1,
};

/// The physical/logical type of a result column (duckdb_type, common subset).
pub const Type = enum(c_int) {
    invalid = 0,
    boolean = 1,
    tinyint = 2,
    smallint = 3,
    integer = 4,
    bigint = 5,
    utinyint = 6,
    usmallint = 7,
    uinteger = 8,
    ubigint = 9,
    float_ = 10,
    double = 11,
    timestamp = 12,
    date = 13,
    time_ = 14,
    interval = 15,
    hugeint = 16,
    varchar = 17,
    blob = 18,
    decimal = 19,
    timestamp_s = 20,
    timestamp_ms = 21,
    timestamp_ns = 22,
    enum_ = 23,
    list = 24,
    struct_ = 25,
    map = 26,
    uuid = 27,
    union_ = 28,
    bit = 29,
    time_tz = 30,
    timestamp_tz = 31,
    uhugeint = 32,
    array = 33,
    any_ = 34,
    bignum = 35,
    sqlnull = 36,
    string_literal = 37,
    integer_literal = 38,
    time_ns = 39,
    geometry = 40,
    variant = 41,
    timestamp_tz_ns = 42,
};

/// duckdb_result: passed by value to `fetchChunk` (48 bytes -> MSVC passes it
/// by hidden reference; Zig's extern struct matches that layout).
pub const Result = extern struct {
    deprecated_column_count: u64 = 0,
    deprecated_row_count: u64 = 0,
    deprecated_rows_changed: u64 = 0,
    deprecated_columns: ?*anyopaque = null,
    deprecated_error_message: ?[*:0]u8 = null,
    internal_data: ?*anyopaque = null,
};

/// The internal representation of a VARCHAR value. Strings up to 12 bytes are
/// inlined; longer ones carry a pointer (non-owning) to the character data.
pub const StringT = extern struct {
    pub const Pointer = extern struct {
        length: u32 = 0,
        prefix: [4]u8 = .{ 0, 0, 0, 0 },
        ptr: ?[*]const u8 = null,
    };
    pub const Inlined = extern struct {
        length: u32 = 0,
        data: [12]u8 = std.mem.zeroes([12]u8),
    };
    value: extern union {
        pointer: Pointer,
        inlined: Inlined,
    } = .{ .inlined = .{} },
};

pub const Date = extern struct { days: i32 = 0 };
pub const Time = extern struct { micros: i64 = 0 };
pub const Timestamp = extern struct { micros: i64 = 0 };

pub const DateStruct = extern struct {
    year: i32 = 0,
    month: i8 = 0,
    day: i8 = 0,
};
pub const TimeStruct = extern struct {
    hour: i8 = 0,
    min: i8 = 0,
    sec: i8 = 0,
    micros: i32 = 0,
};
pub const TimestampStruct = extern struct {
    date: DateStruct = .{},
    time: TimeStruct = .{},
};
pub const Interval = extern struct {
    months: i32 = 0,
    days: i32 = 0,
    micros: i64 = 0,
};
pub const Hugeint = extern struct {
    lower: u64 = 0,
    upper: i64 = 0,
};
pub const Blob = extern struct {
    data: ?[*]const u8 = null,
    size: u64 = 0,
};

pub const Config = *Handle;

// --- lifecycle -----------------------------------------------------------

pub extern "duckdb" fn duckdb_open(path: ?[*:0]const u8, out: *?Database) c_int;
pub extern "duckdb" fn duckdb_open_ext(
    path: ?[*:0]const u8,
    out: *?Database,
    config: ?Config,
    out_error: *?[*:0]u8,
) c_int;
pub extern "duckdb" fn duckdb_close(database: *?Database) void;

pub extern "duckdb" fn duckdb_connect(database: Database, out: *?Connection) c_int;
pub extern "duckdb" fn duckdb_disconnect(connection: *?Connection) void;

pub extern "duckdb" fn duckdb_create_config(out: *?Config) c_int;
pub extern "duckdb" fn duckdb_set_config(config: Config, name: [*:0]const u8, option: [*:0]const u8) c_int;
pub extern "duckdb" fn duckdb_destroy_config(config: *?Config) void;

// --- queries -------------------------------------------------------------

pub extern "duckdb" fn duckdb_query(
    connection: Connection,
    query: [*:0]const u8,
    out: *Result,
) c_int;
pub extern "duckdb" fn duckdb_destroy_result(result: *Result) void;

pub extern "duckdb" fn duckdb_result_error(result: *Result) ?[*:0]const u8;
pub extern "duckdb" fn duckdb_column_count(result: *Result) u64;
pub extern "duckdb" fn duckdb_row_count(result: *Result) u64;
pub extern "duckdb" fn duckdb_rows_changed(result: *Result) u64;
pub extern "duckdb" fn duckdb_column_name(result: *Result, col: u64) [*:0]const u8;
pub extern "duckdb" fn duckdb_column_type(result: *Result, col: u64) Type;

// --- streaming chunks ----------------------------------------------------

pub extern "duckdb" fn duckdb_fetch_chunk(result: Result) ?DataChunk;
pub extern "duckdb" fn duckdb_destroy_data_chunk(chunk: *?DataChunk) void;
pub extern "duckdb" fn duckdb_data_chunk_get_size(chunk: DataChunk) u64;
pub extern "duckdb" fn duckdb_data_chunk_get_vector(chunk: DataChunk, col_idx: u64) Vector;
pub extern "duckdb" fn duckdb_vector_get_data(vector: Vector) ?*anyopaque;
pub extern "duckdb" fn duckdb_vector_get_validity(vector: Vector) ?[*]u64;

// --- value accessors -----------------------------------------------------

pub extern "duckdb" fn duckdb_value_is_null(result: *Result, col: u64, row: u64) bool;
pub extern "duckdb" fn duckdb_value_varchar(result: *Result, col: u64, row: u64) ?[*:0]u8;
pub extern "duckdb" fn duckdb_free(ptr: ?*anyopaque) void;

pub extern "duckdb" fn duckdb_string_t_length(string: StringT) u32;
pub extern "duckdb" fn duckdb_string_t_data(string: *StringT) [*]const u8;
pub extern "duckdb" fn duckdb_validity_row_is_valid(validity: [*]u64, row: u64) bool;
pub extern "duckdb" fn duckdb_from_date(date: Date) DateStruct;
pub extern "duckdb" fn duckdb_from_timestamp(ts: Timestamp) TimestampStruct;
pub extern "duckdb" fn duckdb_hugeint_to_double(val: Hugeint) f64;

/// The string data of a VARCHAR vector slot, as a byte slice. The slice points
/// into DuckDB's buffer and is only valid while the chunk is alive.
pub fn stringSlice(s: *StringT) []const u8 {
    const len = duckdb_string_t_length(s.*);
    const ptr = duckdb_string_t_data(s);
    return ptr[0..len];
}
