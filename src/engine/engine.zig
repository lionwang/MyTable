//! The studio's DuckDB engine: one in-memory database, a dedicated worker
//! thread that owns the single connection, and a mailbox the host checks.
//!
//! This is the `data_studio` engine with the remote-source machinery
//! stripped: the studio's data is the built-in demo dataset seeded at
//! startup (the studio UI is TypeScript; the query engine stays native,
//! which is the nsh mixed-model split). All DuckDB calls happen on the
//! worker thread, so a slow query never stalls the render loop - the
//! component code that asked for it gets its answer as a `zsx.call` reply.

const std = @import("std");
const builtin = @import("builtin");
const zui = @import("zui");
const c = @import("duckdb_c.zig");
const sync = @import("sync.zig");

/// One column of a materialized result set.
pub const Column = struct {
    name: []const u8,
    /// DuckDB's type name as printed by the engine, e.g. "VARCHAR", "BIGINT".
    type_name: []const u8,
};

/// A materialized query result: column metadata plus display-ready cell
/// text. `null` cells are SQL NULL; everything else is the text DuckDB
/// itself would print for the value, so lists, structs and decimals render
/// correctly without the caller knowing their physical layouts.
pub const ResultSet = struct {
    alloc: std.mem.Allocator,
    columns: []Column = &.{},
    /// `rows[i][j]` is the text of column `j` in row `i` (or null for NULL).
    rows: [][]?[]const u8 = &.{},
    total_rows: u64 = 0,
    truncated: bool = false,
    rows_changed: u64 = 0,
    elapsed_ms: f64 = 0,
    /// Status line / error message (empty == success).
    message: []const u8 = "",
    failed: bool = false,

    pub fn deinit(self: *ResultSet) void {
        for (self.columns) |col| {
            self.alloc.free(col.name);
            self.alloc.free(col.type_name);
        }
        if (self.columns.len > 0) self.alloc.free(self.columns);
        for (self.rows) |row| {
            for (row) |cell| if (cell) |t| self.alloc.free(t);
            if (row.len > 0) self.alloc.free(row);
        }
        if (self.rows.len > 0) self.alloc.free(self.rows);
        if (self.message.len > 0) self.alloc.free(self.message);
        self.* = .{ .alloc = self.alloc };
    }
};

/// What the host asks the worker to do. The SQL text is copied: the buffer
/// the caller hands in (the JSON payload of a `zsx.call`) must not be read
/// concurrently.
pub const QueryJob = struct {
    sql: []const u8,
    /// An optional session statement executed on the same connection first
    /// (`USE "alias"`): the connection picker's execution scope.
    setup: ?[]const u8 = null,
    /// MySQL / Doris ATTACH alias for a remote-scoped editor tab: writes are
    /// routed through `mysql_execute` (the scanner itself is read-only).
    remote_alias: ?[]const u8 = null,
};

pub const Job = union(enum) {
    query: QueryJob,
    /// Statements run in order, none of them expected to return rows
    /// (ATTACH / CREATE VIEW / LOAD ...); the run stops at the first error.
    exec: [][]const u8,
    quit,
};

/// A finished job, delivered back to whoever polls. The reply is then
/// serialized to JSON for the component side. `message` is borrowed
/// (thread-local on the worker for failures, inside `result` otherwise):
/// the poller copies what it needs before the next query lands.
pub const Completion = struct {
    ok: bool = true,
    message: []const u8 = "",
    result: ?ResultSet = null,

    pub fn deinit(self: *Completion) void {
        if (self.result) |*r| r.deinit();
        self.* = .{};
    }
};

/// The cap on materialized rows; the reply reports the true total.
const max_display_rows: u64 = 500;

/// The sample queries the studio offers (also the seeded tables).
pub const sample_queries = [_][2][]const u8{
    .{ "sales 总览", "SELECT region, product, amount, day FROM sales LIMIT 200" },
    .{ "按地区汇总", "SELECT region, COUNT(*) AS orders, ROUND(AVG(amount), 2) AS avg_amount FROM sales GROUP BY region ORDER BY orders DESC" },
    .{ "商品 Top 10", "SELECT product, SUM(amount) AS total FROM sales GROUP BY product ORDER BY total DESC LIMIT 10" },
    .{ "表清单", "SELECT table_name FROM duckdb_tables() ORDER BY table_name" },
};

pub const Engine = struct {
    alloc: std.mem.Allocator,
    db: ?c.Database = null,
    thread: ?std.Thread = null,

    mutex: sync.Mutex = .{},
    cond: sync.Condition = .{},
    /// The pending job, overwritten when a new one is queued (the studio
    /// keeps at most one in flight - the caller disables itself while a
    /// query runs).
    pending: ?Job = null,
    shutdown: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    inbox_mutex: sync.Mutex = .{},
    inbox: ?Completion = null,

    /// Create the engine on the heap: the worker thread is handed a pointer
    /// to it, so the struct must never move after this.
    pub fn create(alloc: std.mem.Allocator) !*Engine {
        const self = try alloc.create(Engine);
        self.* = .{ .alloc = alloc };

        var db: ?c.Database = null;
        var open_err: ?[*:0]u8 = null;
        if (c.duckdb_open_ext(":memory:", &db, null, &open_err) != 0) {
            if (open_err) |e| {
                std.log.err("engine: duckdb_open failed: {s}", .{e});
                c.duckdb_free(e);
            }
            alloc.destroy(self);
            return error.DuckdbOpenFailed;
        }
        self.db = db;

        self.thread = try std.Thread.spawn(.{}, workerLoop, .{self});
        return self;
    }

    pub fn destroy(self: *Engine) void {
        self.shutdown.store(true, .release);
        self.mutex.lock();
        if (self.pending) |*p| freeJob(self.alloc, p);
        self.pending = .{ .quit = {} };
        self.cond.signal();
        self.mutex.unlock();
        if (self.thread) |t| t.join();
        if (self.db) |db| {
            var handle: ?c.Database = db;
            c.duckdb_close(&handle);
        }
        if (self.inbox) |*comp| comp.deinit();
        self.alloc.destroy(self);
    }

    /// Queue a query (copying the SQL); replaces a still-pending one.
    pub fn enqueueQuery(self: *Engine, sql: []const u8) void {
        self.enqueueQueryWithSetup(sql, null);
    }

    /// Queue one query with an optional `USE ...` setup statement. The
    /// setup and SQL run on the worker's single connection, so the schema
    /// context applies to exactly this query.
    pub fn enqueueQueryWithSetup(self: *Engine, sql: []const u8, setup: ?[]const u8) void {
        self.enqueueQueryRemote(sql, setup, null);
    }

    /// Queue one query with the remote (MySQL / Doris) scope alias: the
    /// worker routes write statements through `mysql_execute`.
    pub fn enqueueQueryRemote(
        self: *Engine,
        sql: []const u8,
        setup: ?[]const u8,
        remote_alias: ?[]const u8,
    ) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.pending) |*p| freeJob(self.alloc, p);
        const sql_copy = self.alloc.dupe(u8, sql) catch unreachable;
        const setup_copy: ?[]const u8 = if (setup) |s|
            (self.alloc.dupe(u8, s) catch null)
        else
            null;
        const remote_copy: ?[]const u8 = if (remote_alias) |a|
            (self.alloc.dupe(u8, a) catch null)
        else
            null;
        self.pending = .{ .query = .{ .sql = sql_copy, .setup = setup_copy, .remote_alias = remote_copy } };
        self.cond.signal();
    }

    /// Queue a multi-statement exec (each statement copied). Replaces a
    /// still-pending job.
    pub fn enqueueExec(self: *Engine, sqls: []const []const u8) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.pending) |*p| freeJob(self.alloc, p);
        const copies = self.alloc.alloc([]const u8, sqls.len) catch unreachable;
        for (sqls, 0..) |sql, i| copies[i] = self.alloc.dupe(u8, sql) catch unreachable;
        self.pending = .{ .exec = copies };
        self.cond.signal();
    }

    /// Take the latest completion, if any. The caller owns it.
    pub fn poll(self: *Engine) ?Completion {
        self.inbox_mutex.lock();
        defer self.inbox_mutex.unlock();
        const comp = self.inbox;
        self.inbox = null;
        return comp;
    }

    fn freeJob(alloc: std.mem.Allocator, job: *Job) void {
        switch (job.*) {
            .query => |q| {
                alloc.free(q.sql);
                if (q.setup) |s| alloc.free(s);
                if (q.remote_alias) |a| alloc.free(a);
            },
            .exec => |sqls| {
                for (sqls) |sql| alloc.free(sql);
                alloc.free(sqls);
            },
            .quit => {},
        }
        job.* = .{ .quit = {} };
    }

    fn workerLoop(self: *Engine) void {
        var con: ?c.Connection = null;
        if (c.duckdb_connect(self.db.?, &con) != 0) {
            self.post(.{ .ok = false, .message = "duckdb_connect failed" });
            return;
        }
        defer c.duckdb_disconnect(&con);

        if (builtin.os.tag == .linux) loadBundledExtensions(con.?);

        // Seed the demo dataset the studio browses. A failure here surfaces
        // through the queries the component asks for (they will fail), so no
        // startup completion is posted.
        _ = seedDemo(con.?);

        while (true) {
            self.mutex.lock();
            while (self.pending == null and !self.shutdown.load(.acquire)) {
                self.cond.wait(&self.mutex);
            }
            const job = self.pending.?;
            self.pending = null;
            self.mutex.unlock();

            switch (job) {
                .quit => break,
                .query => |q| {
                    defer {
                        self.alloc.free(q.sql);
                        if (q.setup) |s| self.alloc.free(s);
                        if (q.remote_alias) |a| self.alloc.free(a);
                    }
                    if (q.setup) |setup| {
                        if (!runStatement(con.?, setup)) {
                            const msg = self.alloc.dupe(u8, lastMessage) catch "query setup failed";
                            self.post(.{ .result = failSet(self.alloc, msg) });
                            continue;
                        }
                    }
                    self.post(.{ .result = runScript(self.alloc, con.?, q.sql, q.remote_alias) });
                },
                .exec => |sqls| {
                    defer {
                        for (sqls) |sql| self.alloc.free(sql);
                        self.alloc.free(sqls);
                    }
                    var ok = true;
                    var msg: []const u8 = "ok";
                    for (sqls) |sql| {
                        if (!runStatement(con.?, sql)) {
                            ok = false;
                            msg = lastMessage;
                            break;
                        }
                    }
                    self.post(.{ .ok = ok, .message = msg });
                },
            }
        }
    }

    fn post(self: *Engine, comp: Completion) void {
        self.inbox_mutex.lock();
        defer self.inbox_mutex.unlock();
        if (self.inbox) |*old| {
            if (old.result) |*r| r.deinit();
        }
        self.inbox = comp;
    }
};

/// The error text of the last failed statement (thread-local to the worker).
threadlocal var last_message_buf: [1024]u8 = undefined;
var lastMessage: []const u8 = "";

fn runStatement(con: c.Connection, sql: []const u8) bool {
    var z_sql = std.heap.page_allocator.allocSentinel(u8, sql.len, 0) catch {
        lastMessage = "out of memory";
        return false;
    };
    defer std.heap.page_allocator.free(z_sql);
    @memcpy(z_sql[0..sql.len], sql);

    var res: c.Result = .{};
    const st = c.duckdb_query(con, z_sql, &res);
    defer c.duckdb_destroy_result(&res);
    if (st == 0) {
        lastMessage = "ok";
        return true;
    }
    const err = c.duckdb_result_error(&res);
    lastMessage = if (err) |e| std.fmt.bufPrint(&last_message_buf, "{s}", .{std.mem.span(e)}) catch "query failed" else "query failed";
    return false;
}

/// Linux ships DuckDB's extensions next to the executable (the official
/// libduckdb.so plus pinned loadable extensions). Point DuckDB at that
/// directory and load the scanners the workbench needs. Windows keeps the
/// statically linked DLL build and skips this.
fn dirExists(path: []const u8) bool {
    var buf: [4096]u8 = undefined;
    if (path.len >= buf.len) return false;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    const fd = std.c.open(@ptrCast(&buf), .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true });
    if (fd < 0) return false;
    _ = std.c.close(fd);
    return true;
}

fn loadBundledExtensions(con: c.Connection) void {
    const alloc = std.heap.page_allocator;
    const exe_dir = zui.win32.exeDir(alloc) orelse return;
    defer alloc.free(exe_dir);
    const local_ext = std.fs.path.join(alloc, &.{ exe_dir, "extensions" }) catch return;
    const installed_ext = std.fs.path.join(alloc, &.{ exe_dir, "..", "lib", "mytable", "extensions" }) catch local_ext;
    const use_installed = !dirExists(local_ext);
    const ext_dir = if (use_installed) installed_ext else local_ext;
    defer alloc.free(local_ext);
    defer if (use_installed) alloc.free(installed_ext);
    const set_sql = std.fmt.allocPrint(alloc, "SET extension_directory='{s}'", .{ext_dir}) catch return;
    defer alloc.free(set_sql);
    _ = runStatement(con, set_sql);
    const names = [_][]const u8{
        "httpfs", "mysql_scanner", "postgres_scanner", "excel",
    };
    for (names) |name| {
        const load_sql = std.fmt.allocPrint(alloc, "LOAD {s}", .{name}) catch continue;
        defer alloc.free(load_sql);
        _ = runStatement(con, load_sql);
    }
}

/// Build the demo tables the studio opens with. Each statement runs
/// on its own: DuckDB rejects multi-statement query strings.
fn seedDemo(con: c.Connection) bool {
    const statements = [_][]const u8{
        "CREATE TABLE regions AS SELECT * FROM (VALUES ('north'), ('south'), ('east'), ('west'), ('central')) AS t(region)",
        "CREATE TABLE products AS SELECT 'p' || printf('%03d', i) AS product, (i % 4) AS category FROM range(1, 41) t(i)",
        "CREATE TABLE sales AS SELECT r.region, 'p' || printf('%03d', (t.i % 40) + 1) AS product, ROUND(50 + 450 * abs(random()), 2) AS amount, DATE '2025-01-01' + (t.i % 365) * INTERVAL '1' DAY AS day, CASE WHEN t.i % 7 = 0 THEN 'returned' ELSE 'shipped' END AS status FROM range(1, 601) t(i), regions r",
    };
    for (statements) |sql| {
        var z_sql = std.heap.page_allocator.allocSentinel(u8, sql.len, 0) catch {
            lastMessage = "out of memory";
            return false;
        };
        defer std.heap.page_allocator.free(z_sql);
        @memcpy(z_sql[0..sql.len], sql);
        if (!runStatement(con, z_sql)) return false;
    }
    return true;
}

/// The index just past a quoted run (`'...'`, `"..."`, `` `...` ``). The
/// doubled quote is the escape form in all three.
fn skipQuoted(sql: []const u8, start: usize, quote: u8) usize {
    var i = start + 1;
    while (i < sql.len) {
        if (sql[i] == quote) {
            if (i + 1 < sql.len and sql[i + 1] == quote) {
                i += 2;
                continue;
            }
            return i + 1;
        }
        i += 1;
    }
    return sql.len;
}

/// The index just past a `$tag$ ... $tag$` dollar-quoted body, or null when
/// the `$` does not open one (`$1` parameters, a lone dollar).
fn skipDollarQuoted(sql: []const u8, start: usize) ?usize {
    var i = start + 1;
    while (i < sql.len and (std.ascii.isAlphanumeric(sql[i]) or sql[i] == '_')) i += 1;
    if (i >= sql.len or sql[i] != '$') return null;
    const tag = sql[start .. i + 1];
    const body_start = i + 1;
    if (std.mem.indexOfPos(u8, sql, body_start, tag)) |close| return close + tag.len;
    return sql.len;
}

/// The index of the first top-level `;` at/after `start` (or sql.len).
/// Semicolons inside strings, quoted identifiers, comments and
/// dollar-quoted bodies do not split.
fn scanStatementEnd(sql: []const u8, start: usize) usize {
    var i = start;
    while (i < sql.len) {
        switch (sql[i]) {
            '\'' => i = skipQuoted(sql, i, '\''),
            '"' => i = skipQuoted(sql, i, '"'),
            '`' => i = skipQuoted(sql, i, '`'),
            '-' => {
                if (i + 1 < sql.len and sql[i + 1] == '-') {
                    i += 2;
                    while (i < sql.len and sql[i] != '\n') i += 1;
                } else i += 1;
            },
            '/' => {
                if (i + 1 < sql.len and sql[i + 1] == '*') {
                    i += 2;
                    while (i + 1 < sql.len and !(sql[i] == '*' and sql[i + 1] == '/')) i += 1;
                    i = if (i + 1 < sql.len) i + 2 else sql.len;
                } else i += 1;
            },
            '$' => {
                if (skipDollarQuoted(sql, i)) |next| i = next else i += 1;
            },
            ';' => return i,
            else => i += 1,
        }
    }
    return sql.len;
}

/// The next non-empty statement in `sql`, advancing `pos`. The slice points
/// into `sql` (leading comments/whitespace included; DuckDB accepts them).
fn nextStatement(sql: []const u8, pos: *usize) ?[]const u8 {
    while (pos.* < sql.len) {
        const start = pos.*;
        const end = scanStatementEnd(sql, start);
        pos.* = if (end < sql.len) end + 1 else sql.len;
        const stmt = sql[start..end];
        if (std.mem.trim(u8, stmt, " \r\n\t").len > 0) return stmt;
    }
    return null;
}

/// Does the statement produce rows by design (SELECT / WITH / VALUES / ...)?
/// Non-query statements are commands: their DuckDB `Count` / `Success`
/// result is reported as text, and a user query that aliases a column
/// `Success` still renders a grid.
fn startsWithQueryKeyword(stmt: []const u8) bool {
    const t = std.mem.trimStart(u8, stmt, " \r\n\t(");
    const words = [_][]const u8{ "select", "with", "values", "table", "from", "pivot", "unpivot", "summarize", "describe", "desc", "explain", "show", "pragma", "call" };
    for (words) |w| {
        if (t.len >= w.len and std.ascii.eqlIgnoreCase(t[0..w.len], w)) return true;
    }
    return false;
}

/// The affected-row count DuckDB (or a remote `mysql_execute`) reports as a
/// one-column `Count` result. Zero when the shape is anything else;
/// `rows_changed` wins when DuckDB filled it in.
fn affectedRows(result: *const ResultSet) u64 {
    if (result.columns.len != 1 or result.rows.len != 1) return 0;
    if (!std.ascii.eqlIgnoreCase(result.columns[0].name, "Count")) return 0;
    const cell = result.rows[0][0] orelse return 0;
    return std.fmt.parseInt(u64, cell, 10) catch 0;
}

/// The first SQL keyword in `stmt`, skipping leading whitespace, line
/// comments and block comments (case preserved).
fn firstKeyword(stmt: []const u8) []const u8 {
    var i: usize = 0;
    while (i < stmt.len) {
        while (i < stmt.len and std.ascii.isWhitespace(stmt[i])) i += 1;
        if (i + 1 < stmt.len and stmt[i] == '-' and stmt[i + 1] == '-') {
            while (i < stmt.len and stmt[i] != '\n') i += 1;
            continue;
        }
        if (i + 1 < stmt.len and stmt[i] == '/' and stmt[i + 1] == '*') {
            i += 2;
            while (i + 1 < stmt.len and !(stmt[i] == '*' and stmt[i + 1] == '/')) i += 1;
            i = if (i + 1 < stmt.len) i + 2 else stmt.len;
            continue;
        }
        break;
    }
    const start = i;
    while (i < stmt.len and (std.ascii.isAlphabetic(stmt[i]) or stmt[i] == '_')) i += 1;
    return stmt[start..i];
}

/// Statements a MySQL / Doris tab must send to the server: DuckDB's
/// scanner is read-only, so INSERT / UPDATE / DELETE / DDL cannot run on
/// the attached catalog directly. Reads (SELECT / WITH / SHOW / EXPLAIN /
/// DESCRIBE / PRAGMA) stay on DuckDB.
fn isRemoteWrite(stmt: []const u8) bool {
    const kw = firstKeyword(stmt);
    const writes = [_][]const u8{
        "insert",   "update", "delete", "replace", "create", "alter", "drop",
        "truncate", "rename", "grant",  "revoke",
    };
    for (writes) |w| {
        if (kw.len == w.len and std.ascii.eqlIgnoreCase(kw, w)) return true;
    }
    return false;
}

fn appendSqlQuoted(out: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    for (s) |ch| {
        if (ch == '\'') try out.append(alloc, '\'');
        try out.append(alloc, ch);
    }
}

/// Wrap one remote write statement in `CALL mysql_execute('<alias>', '<sql>')`
/// - the same path the table data panel uses for its staged updates.
fn wrapRemoteStatement(alloc: std.mem.Allocator, alias: []const u8, stmt: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.appendSlice(alloc, "CALL mysql_execute('");
    try appendSqlQuoted(&out, alloc, alias);
    try out.appendSlice(alloc, "', '");
    try appendSqlQuoted(&out, alloc, stmt);
    try out.appendSlice(alloc, "')");
    return out.toOwnedSlice(alloc);
}

/// Execute a whole editor script. DuckDB's `duckdb_query` rejects
/// multi-statement strings, so split on the top-level semicolons and run the
/// statements in order on the same connection (DDL / DML / SELECT alike).
/// The grid of the last row-returning statement is what the panel shows; a
/// command-only script reports its row changes instead. On a MySQL / Doris
/// scope (`remote_alias`) the write statements are sent to the server via
/// `mysql_execute`; reads still run against the attached catalog.
fn runScript(
    alloc: std.mem.Allocator,
    con: c.Connection,
    sql: []const u8,
    remote_alias: ?[]const u8,
) ResultSet {
    const start = sync.millis();
    var pos: usize = 0;
    var count: usize = 0;
    var changed: u64 = 0;
    var grid: ?ResultSet = null;
    var command: ?ResultSet = null;

    while (nextStatement(sql, &pos)) |stmt| {
        count += 1;
        var wrapped: ?[]u8 = null;
        defer if (wrapped) |w| alloc.free(w);
        var target = stmt;
        if (remote_alias) |alias| {
            if (isRemoteWrite(stmt)) {
                if (wrapRemoteStatement(alloc, alias, stmt)) |w| {
                    wrapped = w;
                    target = w;
                } else |_| {}
            }
        }
        const is_query = startsWithQueryKeyword(stmt);
        var res = runQuery(alloc, con, target);
        if (res.failed) {
            if (grid) |*g| g.deinit();
            if (command) |*cmd| cmd.deinit();
            if (count > 1) {
                const msg = std.fmt.allocPrint(alloc, "第 {d} 条语句: {s}", .{ count, res.message }) catch res.message;
                if (msg.ptr != res.message.ptr and res.message.len > 0) alloc.free(res.message);
                res.message = msg;
            }
            res.elapsed_ms = @floatFromInt(sync.millis() - start);
            return res;
        }
        changed += if (res.rows_changed > 0) res.rows_changed else affectedRows(&res);
        if (!is_query) {
            // A command (DDL / DML / SET / ...): the dock shows the server's
            // information as text, never as a one-column grid. DuckDB's
            // `Count` / `Success` result shapes carry no data worth a table.
            res.deinit();
            if (command) |*cmd| cmd.deinit();
            command = .{ .alloc = alloc };
            continue;
        }
        if (res.columns.len > 0) {
            if (grid) |*g| g.deinit();
            grid = res;
            if (command) |*cmd| cmd.deinit();
            command = null;
        } else {
            if (command) |*cmd| cmd.deinit();
            command = res;
        }
    }

    const elapsed: f64 = @floatFromInt(sync.millis() - start);
    if (grid) |*g| {
        if (g.message.len > 0) alloc.free(g.message);
        g.message = if (changed > 0 and count > 1)
            std.fmt.allocPrint(alloc, "{d} 行 {d} 列，{d} 行变更 · {d} 条语句", .{ g.total_rows, g.columns.len, changed, count }) catch ""
        else if (changed > 0)
            std.fmt.allocPrint(alloc, "{d} 行 {d} 列，{d} 行变更", .{ g.total_rows, g.columns.len, changed }) catch ""
        else if (count > 1)
            std.fmt.allocPrint(alloc, "{d} 行 {d} 列 · {d} 条语句", .{ g.total_rows, g.columns.len, count }) catch ""
        else
            std.fmt.allocPrint(alloc, "{d} 行 {d} 列", .{ g.total_rows, g.columns.len }) catch "";
        g.rows_changed = changed;
        g.elapsed_ms = elapsed;
        if (command) |*cmd| cmd.deinit();
        return g.*;
    }
    if (command) |*cmd_set| {
        if (cmd_set.message.len > 0) alloc.free(cmd_set.message);
        cmd_set.message = if (count > 1 and changed > 0)
            std.fmt.allocPrint(alloc, "{d} 条语句 · 影响 {d} 行 · {d:.0} ms", .{ count, changed, elapsed }) catch ""
        else if (count > 1)
            std.fmt.allocPrint(alloc, "{d} 条语句 · {d:.0} ms", .{ count, elapsed }) catch ""
        else if (changed > 0)
            std.fmt.allocPrint(alloc, "影响 {d} 行 · {d:.0} ms", .{ changed, elapsed }) catch ""
        else
            std.fmt.allocPrint(alloc, "执行完成 · {d:.0} ms", .{elapsed}) catch "";
        cmd_set.rows_changed = changed;
        cmd_set.elapsed_ms = elapsed;
        return cmd_set.*;
    }
    return failSet(alloc, "脚本为空");
}

fn runQuery(alloc: std.mem.Allocator, con: c.Connection, sql: []const u8) ResultSet {
    var z_sql = alloc.allocSentinel(u8, sql.len, 0) catch return failSet(alloc, "out of memory");
    defer alloc.free(z_sql);
    @memcpy(z_sql[0..sql.len], sql);

    const start = sync.millis();
    var res: c.Result = .{};
    const st = c.duckdb_query(con, z_sql, &res);
    defer c.duckdb_destroy_result(&res);

    if (st != 0) {
        const err = c.duckdb_result_error(&res);
        const msg = if (err) |e| std.mem.span(e) else "query failed";
        return failSet(alloc, std.fmt.allocPrint(alloc, "{s}", .{msg}) catch "query failed");
    }

    const elapsed: f64 = @as(f64, @floatFromInt(sync.millis() - start));

    const col_count = c.duckdb_column_count(&res);
    var columns = alloc.alloc(Column, col_count) catch return failSet(alloc, "out of memory");
    var ci: u64 = 0;
    while (ci < col_count) : (ci += 1) {
        const name_ptr = c.duckdb_column_name(&res, ci);
        const name = std.mem.span(name_ptr);
        const type_id = c.duckdb_column_type(&res, ci);
        columns[ci] = .{
            .name = alloc.dupe(u8, name) catch return failSet(alloc, "out of memory"),
            .type_name = alloc.dupe(u8, typeName(type_id)) catch return failSet(alloc, "out of memory"),
        };
    }

    const rows_changed = c.duckdb_rows_changed(&res);
    const total = c.duckdb_row_count(&res);
    const display_rows = @min(total, max_display_rows);

    var rows = alloc.alloc([]?[]const u8, display_rows) catch return failSet(alloc, "out of memory");
    var ri: u64 = 0;
    while (ri < display_rows) : (ri += 1) {
        var row = alloc.alloc(?[]const u8, col_count) catch return failSet(alloc, "out of memory");
        var cj: u64 = 0;
        while (cj < col_count) : (cj += 1) {
            if (c.duckdb_value_is_null(&res, cj, ri)) {
                row[cj] = null;
                continue;
            }
            const text_ptr = c.duckdb_value_varchar(&res, cj, ri) orelse {
                row[cj] = alloc.dupe(u8, "") catch return failSet(alloc, "out of memory");
                continue;
            };
            const text = std.mem.span(text_ptr);
            // DuckDB 2.0: the pointer points into the (deprecated) materialized
            // result, owned by `res` and freed by duckdb_destroy_result below.
            // Freeing it here corrupts the heap.
            row[cj] = alloc.dupe(u8, text) catch return failSet(alloc, "out of memory");
        }
        rows[ri] = row;
    }

    var message = if (rows_changed > 0)
        std.fmt.allocPrint(alloc, "{d} 行 {d} 列，{d} 行变更", .{ total, col_count, rows_changed }) catch ""
    else
        std.fmt.allocPrint(alloc, "{d} 行 {d} 列", .{ total, col_count }) catch "";
    _ = &message;
    return .{
        .alloc = alloc,
        .columns = columns,
        .rows = rows,
        .total_rows = total,
        .truncated = total > display_rows,
        .rows_changed = rows_changed,
        .elapsed_ms = elapsed,
        .message = message,
    };
}

fn failSet(alloc: std.mem.Allocator, msg: []const u8) ResultSet {
    return .{ .alloc = alloc, .failed = true, .message = msg };
}

fn typeName(t: c.Type) []const u8 {
    return switch (t) {
        .boolean => "BOOLEAN",
        .tinyint => "TINYINT",
        .smallint => "SMALLINT",
        .integer => "INTEGER",
        .bigint => "BIGINT",
        .utinyint => "UTINYINT",
        .usmallint => "USMALLINT",
        .uinteger => "UINTEGER",
        .ubigint => "UBIGINT",
        .float_ => "FLOAT",
        .double => "DOUBLE",
        .timestamp => "TIMESTAMP",
        .timestamp_s => "TIMESTAMP_S",
        .timestamp_ms => "TIMESTAMP_MS",
        .timestamp_ns => "TIMESTAMP_NS",
        .timestamp_tz => "TIMESTAMP_TZ",
        .timestamp_tz_ns => "TIMESTAMP_TZ_NS",
        .date => "DATE",
        .time_ => "TIME",
        .time_tz => "TIME_TZ",
        .time_ns => "TIME_NS",
        .interval => "INTERVAL",
        .hugeint => "HUGEINT",
        .varchar => "VARCHAR",
        .blob => "BLOB",
        .decimal => "DECIMAL",
        .enum_ => "ENUM",
        .list => "LIST",
        .struct_ => "STRUCT",
        .map => "MAP",
        .union_ => "UNION",
        .uhugeint => "UHUGEINT",
        .uuid => "UUID",
        .bit => "BIT",
        .array => "ARRAY",
        .bignum => "BIGNUM",
        .variant => "VARIANT",
        .geometry => "GEOMETRY",
        .sqlnull => "NULL",
        .any_ => "ANY",
        .string_literal => "STRING_LITERAL",
        .integer_literal => "INTEGER_LITERAL",
        .invalid => "INVALID",
    };
}
