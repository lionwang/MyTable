//! The studio's host ops: the `zsx.call` handlers the TypeScript UI uses.
//!
//! The engine thread of the zsx host calls `handle` (see `Host.CallHandler`);
//! posting the query to the DuckDB worker and returning immediately keeps
//! JS free while the query runs, and the worker's reply lands back through
//! `Host.postReply` from *its* thread. This is the nsh mixed-model split
//! in miniature: the TSX side owns presentation, the Zig side owns the data.

const std = @import("std");
const zsx = @import("zsx");
const engine_mod = @import("engine.zig");
const sync = @import("sync.zig");
const zui = @import("zui");
const win32 = zui.win32;

/// Everything the handler needs: the allocator, the zsx host (to reply)
/// and the DuckDB engine (to run queries). Created once in `main` and
/// shared by pointer.
pub const Studio = struct {
    alloc: std.mem.Allocator,
    engine: *engine_mod.Engine,
};

/// One queued job: the JS promise's seq paired with the SQL to run. A
/// single statement is a plain query (its result set goes back as the
/// grid-shaped JSON); several are an `exec` run (statements run in order,
/// the reply is just ok / message) - that is what connections and view
/// creation use.
const Job = struct {
    seq: u32,
    sqls: []const []const u8,
    /// Optional `USE ...` executed before a single query (the editor's
    /// selected connection scope).
    setup: ?[]const u8 = null,
    /// The MySQL / Doris ATTACH alias when the tab runs against a remote
    /// source: write statements go through `mysql_execute` (the scanner is
    /// read-only) while reads stay on DuckDB against the attached catalog.
    remote_alias: ?[]const u8 = null,
};

/// The engine runs one job at a time, so the ops layer serializes the
/// calls: anything that arrives while a job runs waits in `jobs` and is
/// submitted when the running one completes (see `deliverReplies`). `handle`
/// runs on the zsx engine thread, `deliverReplies` on the UI thread, so the
/// queue takes a Win32 critical section.
var jobs: std.ArrayList(Job) = .empty;
var jobs_mu: sync.Mutex = .{};
var active_seq: u32 = 0;
var pending_studio: ?*Studio = null;

/// The `zsx.call` entry point (runs on the zsx engine thread).
pub fn handle(context: *anyopaque, host: *zsx.Host, op: []const u8, payload: []const u8, seq: u32) void {
    const studio: *Studio = @ptrCast(@alignCast(context));

    if (std.mem.eql(u8, op, "samples")) {
        // The static list of sample queries: [["name","sql"], ...].
        var j = JsonWriter.init(studio.alloc);
        defer j.deinit();
        j.raw("[");
        for (engine_mod.sample_queries, 0..) |q, i| {
            if (i > 0) j.raw(",");
            j.raw("[");
            j.str(q[0]);
            j.raw(",");
            j.str(q[1]);
            j.raw("]");
        }
        j.raw("]");
        host.postReply(seq, true, j.slice());
        return;
    }

    if (std.mem.eql(u8, op, "copy_text")) {
        // The tree context menu's copy actions: put a name / connection
        // summary on the Windows clipboard.
        var text_buf: [4096]u8 = undefined;
        const text = extractField(&text_buf, payload, "text") orelse "";
        _ = zui.skia.clipboardSetText(text);
        host.postReply(seq, true, "ok");
        return;
    }

    if (std.mem.eql(u8, op, "read_clipboard")) {
        // The data grid's paste: reply with the clipboard text as a JSON
        // string (empty when the clipboard is locked / holds no text).
        const buf = studio.alloc.alloc(u8, 1 << 20) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        defer studio.alloc.free(buf);
        const text = zui.skia.clipboardGetText(buf);
        var j = JsonWriter.init(studio.alloc);
        defer j.deinit();
        j.str(text);
        host.postReply(seq, true, j.slice());
        return;
    }

    if (std.mem.eql(u8, op, "query")) {
        // The payload is {"sql": "..."}; pull the sql out with a tiny scan
        // rather than a full JSON parse (zsx.call's payload always comes
        // from JSON.stringify, so the shape is fixed). The buffer is sized
        // from the payload: a script may be far longer than any fixed cap.
        const sql_buf = studio.alloc.alloc(u8, payload.len + 1) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        defer studio.alloc.free(sql_buf);
        const sql = extractField(sql_buf, payload, "sql") orelse "";
        if (sql.len == 0) {
            host.postReply(seq, false, "engine: empty query payload");
            return;
        }
        var catalog_buf: [256]u8 = undefined;
        var schema_buf: [256]u8 = undefined;
        var remote_buf: [256]u8 = undefined;
        const catalog = extractField(&catalog_buf, payload, "catalog") orelse "memory";
        const schema = extractField(&schema_buf, payload, "schema") orelse "main";
        // `remote` is the MySQL / Doris ATTACH alias: the editor's write
        // statements then run on the server through mysql_execute.
        const remote = extractField(&remote_buf, payload, "remote") orelse "";
        var use_buf: [600]u8 = undefined;
        const use = useStatement(&use_buf, catalog, schema);
        submitOne(studio, host, seq, sql, use, if (remote.len > 0) remote else null);
        return;
    }

    if (std.mem.eql(u8, op, "tables")) {
        submit(studio, host, seq, &.{"SELECT table_name FROM duckdb_tables() ORDER BY table_name"});
        return;
    }

    if (std.mem.eql(u8, op, "catalog")) {
        // Every data source in one list: the local database, file views,
        // attached MySQL catalogs and Elasticsearch schemas. Local files and
        // ES indexes register as *views* (duckdb_tables() lists base tables
        // only), so both catalogs are unioned. The fourth column is the
        // object kind the navigator shows as the row note.
        //
        // The catalog functions describe the *current* database, and the
        // worker connection keeps whatever catalog the last scoped query
        // left (a MySQL tab sets `USE "<alias>"`). Reset to memory first:
        // otherwise opening a MySQL connection made the local branch
        // vanish until the connection was closed again.
        submitOne(studio, host, seq, "SELECT database_name, schema_name, table_name, 'TABLE' FROM duckdb_tables() " ++
            "WHERE schema_name NOT IN ('information_schema', 'pg_catalog') " ++
            "AND database_name NOT IN ('system', 'temp') " ++
            "UNION ALL " ++
            "SELECT database_name, schema_name, view_name, 'VIEW' FROM duckdb_views() " ++
            "WHERE schema_name NOT IN ('information_schema', 'pg_catalog') " ++
            "AND database_name NOT IN ('system', 'temp') " ++
            "ORDER BY database_name, schema_name, table_name", "USE memory", null);
        return;
    }

    if (std.mem.eql(u8, op, "exec")) {
        // {"sqls": ["...", ...]} - statements that return no rows.
        const sqls = extractStringArray(payload, "sqls") orelse {
            host.postReply(seq, false, "engine: exec payload needs a sqls array");
            return;
        };
        defer studio.alloc.free(sqls);
        submit(studio, host, seq, sqls);
        return;
    }

    if (std.mem.eql(u8, op, "connect")) {
        connectOp(studio, host, seq, payload);
        return;
    }

    if (std.mem.eql(u8, op, "disconnect")) {
        disconnectOp(studio, host, seq, payload);
        return;
    }

    if (std.mem.eql(u8, op, "open_file")) {
        openFileOp(studio, host, seq, payload);
        return;
    }

    if (std.mem.eql(u8, op, "es_indexes")) {
        esIndexesOp(studio, host, seq, payload);
        return;
    }

    if (std.mem.eql(u8, op, "s3_secret")) {
        s3SecretOp(studio, host, seq, payload);
        return;
    }

    if (std.mem.eql(u8, op, "s3_objects")) {
        s3ObjectsOp(studio, host, seq, payload);
        return;
    }

    if (std.mem.eql(u8, op, "export_data")) {
        exportDataOp(studio, host, seq, payload);
        return;
    }

    if (std.mem.eql(u8, op, "extensions")) {
        // The loaded/installed state of the extensions MyTable relies on:
        // the 工具 → 扩展状态 view and the headless check both read this.
        submit(studio, host, seq, &.{"SELECT extension_name, loaded, installed, install_mode " ++
            "FROM duckdb_extensions() ORDER BY extension_name"});
        return;
    }

    if (std.mem.eql(u8, op, "pick_file")) {
        // The native picker on its own thread: the dialog is modal per
        // thread, and keeping the engine thread free lets other calls
        // (query results) keep flowing while the user browses.
        const ctx = studio.alloc.create(PickCtx) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        ctx.* = .{ .host = host, .seq = seq };
        const t = std.Thread.spawn(.{}, pickThread, .{ctx}) catch {
            studio.alloc.destroy(ctx);
            host.postReply(seq, false, "engine: could not start the file dialog");
            return;
        };
        t.detach();
        return;
    }

    if (std.mem.eql(u8, op, "pick_save")) {
        const ctx = studio.alloc.create(PickCtx) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        var default_buf: [256]u8 = undefined;
        const default_name = extractField(&default_buf, payload, "default") orelse "export.csv";
        ctx.* = .{ .host = host, .seq = seq, .default = studio.alloc.dupe(u8, default_name) catch null };
        const t = std.Thread.spawn(.{}, pickSaveThread, .{ctx}) catch {
            if (ctx.default) |d| studio.alloc.free(d);
            studio.alloc.destroy(ctx);
            host.postReply(seq, false, "engine: could not start the file dialog");
            return;
        };
        t.detach();
        return;
    }

    if (std.mem.eql(u8, op, "pick_any")) {
        // The generic single-file picker (certificates, keys - anything the
        // data-file filters would hide). Replies with a JSON-quoted path.
        const ctx = studio.alloc.create(PickCtx) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        ctx.* = .{ .host = host, .seq = seq };
        const t = std.Thread.spawn(.{}, pickAnyThread, .{ctx}) catch {
            studio.alloc.destroy(ctx);
            host.postReply(seq, false, "engine: could not start the file dialog");
            return;
        };
        t.detach();
        return;
    }

    if (std.mem.eql(u8, op, "sources")) {
        sourcesOp(studio, host, seq);
        return;
    }

    if (std.mem.eql(u8, op, "save_source")) {
        saveSourceOp(studio, host, seq, payload);
        return;
    }

    if (std.mem.eql(u8, op, "remove_source")) {
        removeSourceOp(studio, host, seq, payload);
        return;
    }

    if (std.mem.eql(u8, op, "workspace_save")) {
        workspaceSaveOp(studio, host, seq, payload);
        return;
    }

    if (std.mem.eql(u8, op, "workspace_load")) {
        workspaceLoadOp(studio, host, seq);
        return;
    }

    host.postReply(seq, false, "engine: unknown op");
}

/// Queue a job (one statement = a query with a result set, several = an
/// ordered exec run) for the worker, starting it unless one is already
/// running. The SQL is copied: the payload buffer belongs to this call's
/// frame.
fn submit(studio: *Studio, host: *zsx.Host, seq: u32, sqls: []const []const u8) void {
    const copies = studio.alloc.alloc([]const u8, sqls.len) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    for (sqls, 0..) |sql, i| copies[i] = studio.alloc.dupe(u8, sql) catch {
        for (copies[0..i]) |c| studio.alloc.free(c);
        studio.alloc.free(copies);
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    pending_studio = studio;

    jobs_mu.lock();
    defer jobs_mu.unlock();
    jobs.append(studio.alloc, .{ .seq = seq, .sqls = copies }) catch {
        for (copies) |c| studio.alloc.free(c);
        studio.alloc.free(copies);
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    // Nothing running: hand the front job to the worker right away.
    if (active_seq == 0) startNext(studio);
}

/// Queue one query with an optional session setup (`USE`). The setup is
/// copied too; the engine's worker executes both on its single connection.
fn submitOne(
    studio: *Studio,
    host: *zsx.Host,
    seq: u32,
    sql: []const u8,
    setup: ?[]const u8,
    remote_alias: ?[]const u8,
) void {
    const sqls = studio.alloc.alloc([]const u8, 1) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    sqls[0] = studio.alloc.dupe(u8, sql) catch {
        studio.alloc.free(sqls);
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    const setup_copy: ?[]const u8 = if (setup) |s|
        (studio.alloc.dupe(u8, s) catch null)
    else
        null;
    const remote_copy: ?[]const u8 = if (remote_alias) |a|
        (studio.alloc.dupe(u8, a) catch null)
    else
        null;
    pending_studio = studio;

    jobs_mu.lock();
    defer jobs_mu.unlock();
    jobs.append(studio.alloc, .{ .seq = seq, .sqls = sqls, .setup = setup_copy, .remote_alias = remote_copy }) catch {
        studio.alloc.free(sqls[0]);
        studio.alloc.free(sqls);
        if (setup_copy) |s| studio.alloc.free(s);
        if (remote_copy) |a| studio.alloc.free(a);
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    if (active_seq == 0) startNext(studio);
}

/// Pop the front job and post it to the worker. The caller holds `jobs_mu`.
fn startNext(studio: *Studio) void {
    const job = jobs.orderedRemove(0);
    active_seq = job.seq;
    const sqls = job.sqls;
    defer {
        for (sqls) |s| studio.alloc.free(s);
        studio.alloc.free(sqls);
        if (job.setup) |s| studio.alloc.free(s);
        if (job.remote_alias) |a| studio.alloc.free(a);
    }
    if (sqls.len == 1) {
        studio.engine.enqueueQueryRemote(sqls[0], job.setup, job.remote_alias);
    } else {
        studio.engine.enqueueExec(sqls);
    }
}

/// Poll the DuckDB engine on the UI thread and deliver whatever completed
/// to the JS promise that asked for it. Called once per frame from the
/// app's root render (the completion is owned by this thread).
pub fn deliverReplies(host: *zsx.Host) void {
    const studio = pending_studio orelse return;
    // Nothing asked for, nothing to pick up: the poll is skipped entirely so
    // a completion that lands a frame later can still find its promise.
    if (active_seq == 0) return;

    var comp = studio.engine.poll() orelse return;
    const seq = active_seq;

    // Hand the next queued query to the worker before replying, so the
    // engine stays busy while the JS side renders.
    jobs_mu.lock();
    active_seq = 0;
    if (jobs.items.len > 0) startNext(studio);
    jobs_mu.unlock();

    if (comp.result) |*result| {
        defer result.deinit();
        // A failed statement (bad SQL, a dead ATTACH target) rejects: the
        // caller's failure handler shows the message instead of parsing a
        // result set that does not exist.
        if (result.failed) {
            host.postReply(seq, false, if (result.message.len > 0) result.message else "engine: query failed");
            return;
        }
        var j = JsonWriter.init(studio.alloc);
        defer j.deinit();
        resultSetJson(&j, result);
        host.postReply(seq, true, j.slice());
        return;
    }

    // A failure (or the startup note): reply with the message.
    host.postReply(seq, comp.ok, if (comp.message.len > 0) comp.message else "engine: query failed");
}

// ---------------------------------------------------------------------------
// Data sources: connections (MySQL / Elasticsearch), local files, and their
// persisted registry. All the DuckDB work goes through the worker as exec
// jobs; the ES side uses a small WinHTTP client (listing indexes is not
// something the extension exposes).
// ---------------------------------------------------------------------------

const PickCtx = struct {
    host: *zsx.Host,
    seq: u32,
    /// `pick_save` only: the file-name box seed (allocator-owned).
    default: ?[]const u8 = null,
};

fn pickThread(ctx: *PickCtx) void {
    const alloc = std.heap.page_allocator;
    const picked = win32.pickOpenFile(alloc, "打开数据文件", "CSV\x00*.csv;*.tsv\x00Parquet\x00*.parquet\x00Excel\x00*.xlsx\x00JSON\x00*.json;*.ndjson\x00所有文件\x00*.*\x00");
    defer if (picked) |p| alloc.free(p);
    defer alloc.destroy(ctx);
    if (picked) |path| {
        ctx.host.postReply(ctx.seq, true, path);
    } else {
        ctx.host.postReply(ctx.seq, false, "cancelled");
    }
}

/// The native save dialog on its own thread (same shape as `pickThread`):
/// the reply is the chosen path, or a rejection with "cancelled".
fn pickSaveThread(ctx: *PickCtx) void {
    const alloc = std.heap.page_allocator;
    const picked = win32.pickSaveFile(alloc, "导出数据", "CSV\x00*.csv\x00Parquet\x00*.parquet\x00Excel\x00*.xlsx\x00所有文件\x00*.*\x00", ctx.default orelse "export.csv");
    defer if (picked) |p| alloc.free(p);
    defer alloc.destroy(ctx);
    if (ctx.default) |d| alloc.free(d);
    if (picked) |path| {
        ctx.host.postReply(ctx.seq, true, path);
    } else {
        ctx.host.postReply(ctx.seq, false, "cancelled");
    }
}

/// The unrestricted single-file picker: any extension is selectable - the
/// TLS certificate / key paths of the connection wizard. The reply is a
/// JSON string (unlike `pick_file`, whose bare path the old caller
/// JSON.parsed), so the TSX side can `JSON.parse` it uniformly.
fn pickAnyThread(ctx: *PickCtx) void {
    const alloc = std.heap.page_allocator;
    const picked = win32.pickOpenFile(alloc, "选择文件", "所有文件\x00*.*\x00");
    defer if (picked) |p| alloc.free(p);
    defer alloc.destroy(ctx);
    const path = picked orelse {
        ctx.host.postReply(ctx.seq, false, "cancelled");
        return;
    };
    var j = JsonWriter.init(alloc);
    defer j.deinit();
    j.str(path);
    ctx.host.postReply(ctx.seq, true, j.slice());
}

/// `{"kind":"mysql", "name", "host", "port", "user", "password", "database",
///   "tls_mode", "tls_ca", "tls_cert", "tls_key", "params"}` (the TLS fields
/// map onto `ssl_mode`/`sslmode` and the cert paths; `params` is appended
/// verbatim) or `{"kind":"es", "name", "url", "user", "password",
/// "indexes":[...]}`: attach (mysql) or materialize as schema views (es) and
/// persist the source so the next app start reconnects.
fn connectOp(studio: *Studio, host: *zsx.Host, seq: u32, payload: []const u8) void {
    var kind_buf: [64]u8 = undefined;
    const kind = extractField(&kind_buf, payload, "kind") orelse {
        host.postReply(seq, false, "connect: missing kind");
        return;
    };
    var name_buf: [256]u8 = undefined;
    const name = extractField(&name_buf, payload, "name") orelse {
        host.postReply(seq, false, "connect: missing name");
        return;
    };
    // The app owns the alias derivation (it persists the same value in the
    // source record). Fall back to the legacy derivation only when an older
    // caller sends no alias - a mismatch detaches the catalog from its tree
    // branch after a rename.
    var alias_in_buf: [256]u8 = undefined;
    var alias_buf2: [256]u8 = undefined;
    const alias = blk: {
        if (extractField(&alias_in_buf, payload, "alias")) |a| {
            if (a.len > 0) break :blk sanitizeIdent(&alias_buf2, a);
        }
        break :blk sanitizeIdent(&alias_buf2, name);
    };

    // The optional extras the connection wizard offers: TLS material (real
    // connection-string options of both scanners) and raw extra parameters.
    var tls_mode_buf: [64]u8 = undefined;
    var tls_ca_buf: [512]u8 = undefined;
    var tls_cert_buf: [512]u8 = undefined;
    var tls_key_buf: [512]u8 = undefined;
    var params_buf: [512]u8 = undefined;
    const tls_mode = extractField(&tls_mode_buf, payload, "tls_mode") orelse "";
    const tls_ca = extractField(&tls_ca_buf, payload, "tls_ca") orelse "";
    const tls_cert = extractField(&tls_cert_buf, payload, "tls_cert") orelse "";
    const tls_key = extractField(&tls_key_buf, payload, "tls_key") orelse "";
    const params = extractField(&params_buf, payload, "params") orelse "";

    if (std.mem.eql(u8, kind, "mysql") or std.mem.eql(u8, kind, "doris")) {
        // Doris speaks the MySQL wire protocol on its FE (query port 9030),
        // so the mysql_scanner attaches to it with the same statement - the
        // scanner pushes filters / projections / limits down to either.
        var host_buf: [256]u8 = undefined;
        var port_buf: [16]u8 = undefined;
        var user_buf: [128]u8 = undefined;
        var pw_buf: [256]u8 = undefined;
        var db_buf: [128]u8 = undefined;
        const db_host = extractField(&host_buf, payload, "host") orelse "localhost";
        const default_port: []const u8 = if (std.mem.eql(u8, kind, "doris")) "9030" else "3306";
        const port = extractField(&port_buf, payload, "port") orelse default_port;
        const user = extractField(&user_buf, payload, "user") orelse "root";
        const password = extractField(&pw_buf, payload, "password") orelse "";
        const database = extractField(&db_buf, payload, "database") orelse "";

        // The ATTACH connection string: key=value pairs, SQL-quoted as one
        // string. Empty values are omitted - the scanner's dsn parser
        // rejects a bare `password=` / `database=` pair ("Unrecognized
        // configuration parameter").
        var conn: std.ArrayList(u8) = .empty;
        defer conn.deinit(studio.alloc);
        appendConnPair(&conn, studio.alloc, "host", db_host);
        appendConnPair(&conn, studio.alloc, "port", port);
        appendConnPair(&conn, studio.alloc, "user", user);
        if (password.len > 0) appendConnPair(&conn, studio.alloc, "password", password);
        // The MySQL catalog resolves its DEFAULT_SCHEMA from `database` (or
        // the attach SCHEMA option). Without one, `USE alias` fails before
        // the editor can switch to the chosen database. information_schema
        // exists on MySQL and Doris and is always readable, so it is a safe
        // placeholder default; the editor follows with USE "<database>".
        appendConnPair(
            &conn,
            studio.alloc,
            "database",
            if (database.len > 0) database else "information_schema",
        );
        // TLS: the mysql_scanner passes these through to the MariaDB
        // connector (ssl_mode plus the certificate paths).
        if (tls_mode.len > 0 and !std.mem.eql(u8, tls_mode, "disabled")) {
            appendConnPair(&conn, studio.alloc, "ssl_mode", tls_mode);
        }
        if (tls_ca.len > 0) appendConnPair(&conn, studio.alloc, "ssl_ca", tls_ca);
        if (tls_cert.len > 0) appendConnPair(&conn, studio.alloc, "ssl_cert", tls_cert);
        if (tls_key.len > 0) appendConnPair(&conn, studio.alloc, "ssl_key", tls_key);
        appendRawParams(&conn, studio.alloc, params);

        var sql_buf: [4096]u8 = undefined;
        const sql = std.fmt.bufPrint(&sql_buf, "ATTACH '{s}' AS \"{s}\" (TYPE mysql)", .{ conn.items, alias }) catch {
            host.postReply(seq, false, "connect: ATTACH statement too long");
            return;
        };
        submit(studio, host, seq, &.{sql});
        return;
    }

    if (std.mem.eql(u8, kind, "postgres")) {
        // The postgres_scanner ATTACH string is a libpq dsn: `dbname` (not
        // `database`) names the database. Filter/projection pushdown works
        // exactly like the mysql scanner's.
        var host_buf: [256]u8 = undefined;
        var port_buf: [16]u8 = undefined;
        var user_buf: [128]u8 = undefined;
        var pw_buf: [256]u8 = undefined;
        var db_buf: [128]u8 = undefined;
        const db_host = extractField(&host_buf, payload, "host") orelse "localhost";
        const port = extractField(&port_buf, payload, "port") orelse "5432";
        const user = extractField(&user_buf, payload, "user") orelse "postgres";
        const password = extractField(&pw_buf, payload, "password") orelse "";
        const database = extractField(&db_buf, payload, "database") orelse "";

        var conn: std.ArrayList(u8) = .empty;
        defer conn.deinit(studio.alloc);
        appendConnPair(&conn, studio.alloc, "host", db_host);
        appendConnPair(&conn, studio.alloc, "port", port);
        appendConnPair(&conn, studio.alloc, "user", user);
        if (password.len > 0) appendConnPair(&conn, studio.alloc, "password", password);
        if (database.len > 0) appendConnPair(&conn, studio.alloc, "dbname", database);
        // TLS: libpq-style names (`sslmode`, root cert, client material) and
        // the optional connect timeout, straight into the dsn.
        if (tls_mode.len > 0 and !std.mem.eql(u8, tls_mode, "disable")) {
            appendConnPair(&conn, studio.alloc, "sslmode", tls_mode);
        }
        if (tls_ca.len > 0) appendConnPair(&conn, studio.alloc, "sslrootcert", tls_ca);
        if (tls_cert.len > 0) appendConnPair(&conn, studio.alloc, "sslcert", tls_cert);
        if (tls_key.len > 0) appendConnPair(&conn, studio.alloc, "sslkey", tls_key);
        var timeout_buf: [16]u8 = undefined;
        const connect_timeout = extractField(&timeout_buf, payload, "connect_timeout") orelse "";
        if (connect_timeout.len > 0) appendConnPair(&conn, studio.alloc, "connect_timeout", connect_timeout);
        appendRawParams(&conn, studio.alloc, params);

        var sql_buf: [4096]u8 = undefined;
        const sql = std.fmt.bufPrint(&sql_buf, "ATTACH '{s}' AS \"{s}\" (TYPE postgres)", .{ conn.items, alias }) catch {
            host.postReply(seq, false, "connect: ATTACH statement too long");
            return;
        };
        submit(studio, host, seq, &.{sql});
        return;
    }

    if (std.mem.eql(u8, kind, "s3")) {
        // An S3 "connection" is a stored secret plus one view per selected
        // object (the ES pattern: the objects arrive in the payload, the
        // dialog fills them via 列出对象). Everything runs as one ordered
        // exec batch on the worker.
        var endpoint_buf: [256]u8 = undefined;
        var region_buf: [64]u8 = undefined;
        var key_buf: [256]u8 = undefined;
        var secret_buf: [256]u8 = undefined;
        var bucket_buf: [256]u8 = undefined;
        var ssl_buf: [8]u8 = undefined;
        var style_buf: [16]u8 = undefined;
        const endpoint = extractField(&endpoint_buf, payload, "endpoint") orelse "";
        const region = extractField(&region_buf, payload, "region") orelse "";
        const key_id = extractField(&key_buf, payload, "key") orelse "";
        const secret_key = extractField(&secret_buf, payload, "secret") orelse "";
        const bucket = extractField(&bucket_buf, payload, "bucket") orelse "";
        const use_ssl = extractField(&ssl_buf, payload, "use_ssl") orelse "";
        const url_style = extractField(&style_buf, payload, "url_style") orelse "";

        var secret_name_buf: [144]u8 = undefined;
        const secret_name = std.fmt.bufPrint(&secret_name_buf, "{s}_secret", .{alias}) catch {
            host.postReply(seq, false, "connect: alias too long");
            return;
        };

        var list: std.ArrayList([]const u8) = .empty;
        defer list.deinit(studio.alloc);

        const secret_sql = buildS3SecretSql(studio.alloc, secret_name, key_id, secret_key, region, endpoint, use_ssl, url_style) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        list.append(studio.alloc, secret_sql) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };

        const schema_sql = std.fmt.allocPrint(studio.alloc, "CREATE SCHEMA IF NOT EXISTS \"{s}\"", .{alias}) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        list.append(studio.alloc, schema_sql) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };

        const objects_opt = extractStringArray(payload, "objects");
        defer if (objects_opt) |objs| freeStringArray(objs);
        const objects: []const []const u8 = objects_opt orelse &.{};
        // One view per object; a duplicate base name (two files with the
        // same stem) gets a numeric suffix so every view survives.
        var seen: [64][]const u8 = undefined;
        var seen_n: usize = 0;
        defer for (seen[0..seen_n]) |s| studio.alloc.free(s);
        for (objects) |obj| {
            var key_buf2: [256]u8 = undefined;
            const obj_key = extractObjectKey(&key_buf2, obj) orelse continue;
            const reader = readerForObject(obj_key) orelse continue;
            var base_buf: [128]u8 = undefined;
            const base = objectViewName(&base_buf, obj_key);
            var unique_buf: [136]u8 = undefined;
            const view_name = uniqueViewName(&unique_buf, base, &seen, seen_n) orelse break;
            const owned = studio.alloc.dupe(u8, view_name) catch break;
            if (seen_n < seen.len) {
                seen[seen_n] = owned;
                seen_n += 1;
            } else {
                studio.alloc.free(owned);
                break;
            }
            var view: std.ArrayList(u8) = .empty;
            defer view.deinit(studio.alloc);
            view.appendSlice(studio.alloc, "CREATE OR REPLACE VIEW \"") catch break;
            view.appendSlice(studio.alloc, alias) catch break;
            view.appendSlice(studio.alloc, "\".\"") catch break;
            view.appendSlice(studio.alloc, view_name) catch break;
            view.appendSlice(studio.alloc, "\" AS SELECT * FROM ") catch break;
            view.appendSlice(studio.alloc, reader) catch break;
            view.appendSlice(studio.alloc, "('s3://") catch break;
            appendSqlQuoted(&view, studio.alloc, bucket) catch break;
            view.appendSlice(studio.alloc, "/") catch break;
            appendSqlQuoted(&view, studio.alloc, obj_key) catch break;
            view.appendSlice(studio.alloc, "')") catch break;
            list.append(studio.alloc, view.items) catch break;
        }
        submit(studio, host, seq, list.items);
        return;
    }

    if (std.mem.eql(u8, kind, "es")) {
        var url_buf: [512]u8 = undefined;
        var es_user_buf: [128]u8 = undefined;
        var es_pw_buf: [256]u8 = undefined;
        const url = extractField(&url_buf, payload, "url") orelse {
            host.postReply(seq, false, "connect: Elasticsearch needs a url");
            return;
        };
        const user = extractField(&es_user_buf, payload, "user") orelse "";
        const password = extractField(&es_pw_buf, payload, "password") orelse "";
        const indexes = extractStringArray(payload, "indexes") orelse {
            host.postReply(seq, false, "connect: Elasticsearch needs an indexes list");
            return;
        };
        defer freeStringArray(indexes);

        // A schema per connection, one view per index - the views show up in
        // duckdb_tables() next to the local tables, and joins are plain SQL.
        var list: std.ArrayList([]const u8) = .empty;
        defer list.deinit(studio.alloc);
        const create = std.fmt.allocPrint(studio.alloc, "CREATE SCHEMA IF NOT EXISTS \"{s}\"", .{alias}) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        list.append(studio.alloc, create) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        for (indexes) |index| {
            var idx_buf: [128]u8 = undefined;
            const idx_ident = sanitizeIdent(&idx_buf, index);
            var view: std.ArrayList(u8) = .empty;
            defer view.deinit(studio.alloc);
            view.appendSlice(studio.alloc, "CREATE OR REPLACE VIEW \"") catch break;
            view.appendSlice(studio.alloc, alias) catch break;
            view.appendSlice(studio.alloc, "\".\"") catch break;
            view.appendSlice(studio.alloc, idx_ident) catch break;
            view.appendSlice(studio.alloc, "\" AS SELECT * FROM elasticsearch_query(host := '") catch break;
            appendSqlQuoted(&view, studio.alloc, url) catch break;
            view.appendSlice(studio.alloc, "', index := '") catch break;
            appendSqlQuoted(&view, studio.alloc, index) catch break;
            view.appendSlice(studio.alloc, "'") catch break;
            if (user.len > 0) {
                view.appendSlice(studio.alloc, ", username := '") catch break;
                appendSqlQuoted(&view, studio.alloc, user) catch break;
                view.appendSlice(studio.alloc, "', password := '") catch break;
                appendSqlQuoted(&view, studio.alloc, password) catch break;
                view.appendSlice(studio.alloc, "'") catch break;
            }
            view.appendSlice(studio.alloc, ")") catch break;
            list.append(studio.alloc, view.items) catch break;
        }
        submit(studio, host, seq, list.items);
        return;
    }

    host.postReply(seq, false, "connect: unknown kind (want mysql / postgres / doris / es / s3)");
}

/// `{"kind", "alias"}`: detach the catalog (mysql / doris / postgres), drop
/// the schema (es / s3 - which also drops the views) plus the S3 secret,
/// or drop the file view - then the caller forgets the saved source.
fn disconnectOp(studio: *Studio, host: *zsx.Host, seq: u32, payload: []const u8) void {
    var kind_buf: [64]u8 = undefined;
    const kind = extractField(&kind_buf, payload, "kind") orelse {
        host.postReply(seq, false, "disconnect: missing kind");
        return;
    };
    var alias_buf: [128]u8 = undefined;
    const alias = extractField(&alias_buf, payload, "alias") orelse {
        host.postReply(seq, false, "disconnect: missing alias");
        return;
    };
    if (std.mem.eql(u8, kind, "mysql") or std.mem.eql(u8, kind, "doris") or std.mem.eql(u8, kind, "postgres")) {
        const sql = std.fmt.allocPrint(studio.alloc, "DETACH \"{s}\"", .{alias}) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        defer studio.alloc.free(sql);
        // Mint a source, then select a database and run a query: the query's
        // `USE <alias>` setup leaves that catalog as the default database,
        // and DuckDB refuses to DETACH the default. The editor's database
        // switch detaches and re-attaches the same alias, so move the default
        // back to memory first (otherwise the re-ATTACH collides with the
        // still-attached catalog).
        submit(studio, host, seq, &.{ "USE memory", sql });
        return;
    }
    if (std.mem.eql(u8, kind, "es")) {
        const sql = std.fmt.allocPrint(studio.alloc, "DROP SCHEMA IF EXISTS \"{s}\" CASCADE", .{alias}) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        defer studio.alloc.free(sql);
        // A previous query scoped to this schema may have left it current;
        // leave it before dropping the schema that contains it.
        submit(studio, host, seq, &.{ "USE memory", sql });
        return;
    }
    if (std.mem.eql(u8, kind, "s3")) {
        // The schema holds the per-object views; the secret was the
        // connection's credentials.
        var secret_name_buf: [144]u8 = undefined;
        const secret_name = std.fmt.bufPrint(&secret_name_buf, "{s}_secret", .{alias}) catch {
            host.postReply(seq, false, "disconnect: alias too long");
            return;
        };
        const schema_sql = std.fmt.allocPrint(studio.alloc, "DROP SCHEMA IF EXISTS \"{s}\" CASCADE", .{alias}) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        defer studio.alloc.free(schema_sql);
        const secret_sql = std.fmt.allocPrint(studio.alloc, "DROP SECRET IF EXISTS \"{s}\"", .{secret_name}) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        defer studio.alloc.free(secret_sql);
        submit(studio, host, seq, &.{ "USE memory", schema_sql, secret_sql });
        return;
    }
    const sql = std.fmt.allocPrint(studio.alloc, "DROP VIEW IF EXISTS \"files\".\"{s}\"", .{alias}) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    defer studio.alloc.free(sql);
    submit(studio, host, seq, &.{sql});
}

/// `{"path", "alias"?}`: the local file becomes a view, so joins against it
/// are plain SQL. The reader is picked by extension.
fn openFileOp(studio: *Studio, host: *zsx.Host, seq: u32, payload: []const u8) void {
    var path_buf: [1024]u8 = undefined;
    const path = extractField(&path_buf, payload, "path") orelse {
        host.postReply(seq, false, "open_file: missing path");
        return;
    };
    const alias = blk: {
        var alias_in_buf: [128]u8 = undefined;
        var alias_out_buf: [128]u8 = undefined;
        if (extractField(&alias_in_buf, payload, "alias")) |a| break :blk sanitizeIdent(&alias_out_buf, a);
        // The filename minus extension is the default alias.
        const base = std.fs.path.basename(path);
        const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse base.len;
        break :blk sanitizeIdent(&alias_out_buf, base[0..dot]);
    };
    if (alias.len == 0) {
        host.postReply(seq, false, "open_file: could not derive a name from the path");
        return;
    }

    const reader: []const u8 = blk: {
        const ext = std.fs.path.extension(path);
        if (std.mem.eql(u8, ext, ".csv") or std.mem.eql(u8, ext, ".tsv") or std.mem.eql(u8, ext, ".txt"))
            break :blk "read_csv_auto";
        if (std.mem.eql(u8, ext, ".parquet"))
            break :blk "read_parquet";
        if (std.mem.eql(u8, ext, ".xlsx"))
            break :blk "read_xlsx";
        if (std.mem.eql(u8, ext, ".json") or std.mem.eql(u8, ext, ".jsonl") or std.mem.eql(u8, ext, ".ndjson"))
            break :blk "read_json_auto";
        break :blk "";
    };
    if (reader.len == 0) {
        host.postReply(seq, false, "open_file: unsupported file type (csv / parquet / xlsx / json)");
        return;
    }

    var sql: std.ArrayList(u8) = .empty;
    defer sql.deinit(studio.alloc);
    // The view lives in the `files` schema: the catalog query groups by
    // database/schema, so local tables, file views and ES views each get
    // their own branch in the workbench tree.
    sql.appendSlice(studio.alloc, "CREATE SCHEMA IF NOT EXISTS \"files\"; CREATE OR REPLACE VIEW \"files\".\"") catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    sql.appendSlice(studio.alloc, alias) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    sql.appendSlice(studio.alloc, "\" AS SELECT * FROM ") catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    sql.appendSlice(studio.alloc, reader) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    sql.appendSlice(studio.alloc, "('") catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    appendSqlQuoted(&sql, studio.alloc, path) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    sql.appendSlice(studio.alloc, "')") catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    submit(studio, host, seq, &.{sql.items});
}

/// `{"url", "user"?, "password"?}`: ask the cluster for its index list
/// (`_cat/indices`). The extension itself can only query, not list.
fn esIndexesOp(studio: *Studio, host: *zsx.Host, seq: u32, payload: []const u8) void {
    var url_buf: [512]u8 = undefined;
    var user_buf: [128]u8 = undefined;
    var pw_buf: [256]u8 = undefined;
    const url = extractField(&url_buf, payload, "url") orelse {
        host.postReply(seq, false, "es_indexes: missing url");
        return;
    };
    const user = extractField(&user_buf, payload, "user") orelse "";
    const password = extractField(&pw_buf, payload, "password") orelse "";

    var full: std.ArrayList(u8) = .empty;
    defer full.deinit(studio.alloc);
    var base = url;
    if (base.len > 0 and base[base.len - 1] == '/') base = base[0 .. base.len - 1];
    full.appendSlice(studio.alloc, base) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    full.appendSlice(studio.alloc, "/_cat/indices?format=json") catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };

    const resp = win32.httpGet(studio.alloc, full.items, if (user.len > 0) user else null, if (password.len > 0) password else null) catch |e| {
        host.postReply(seq, false, std.fmt.allocPrint(studio.alloc, "Elasticsearch 不可达: {s}", .{@errorName(e)}) catch "Elasticsearch unreachable");
        return;
    };
    defer studio.alloc.free(resp.body);

    // _cat/indices?format=json is a flat array of {index, health, ...}.
    var parsed = std.json.parseFromSlice(std.json.Value, studio.alloc, resp.body, .{}) catch {
        host.postReply(seq, false, "Elasticsearch 返回了无法解析的响应");
        return;
    };
    defer parsed.deinit();
    const arr = switch (parsed.value) {
        .array => |a| a,
        else => {
            host.postReply(seq, false, "Elasticsearch 返回的不是索引列表");
            return;
        },
    };
    var j = JsonWriter.init(studio.alloc);
    defer j.deinit();
    j.raw("[");
    var n: usize = 0;
    for (arr.items) |item| {
        const obj = switch (item) {
            .object => |o| o,
            else => continue,
        };
        if (obj.get("index")) |v| switch (v) {
            .string => |s| {
                if (n > 0) j.raw(",");
                j.str(s);
                n += 1;
            },
            else => {},
        };
    }
    j.raw("]");
    host.postReply(seq, true, j.slice());
}

// ---- S3 / object storage ----------------------------------------------------
//
// The httpfs extension gives DuckDB its S3 filesystem; credentials live in
// named secrets. A connection = `CREATE OR REPLACE SECRET` + one view per
// selected object (the ES pattern); the 工具 side browse (列出对象) creates
// the same secret up front so `glob('s3://…')` can list the bucket.

/// Build `CREATE OR REPLACE SECRET "<name>" (TYPE S3, …)`. Region / endpoint
/// / URL_STYLE / USE_SSL clauses are appended only when set (Amazon defaults
/// apply otherwise; MinIO-style deployments set endpoint + url_style=path).
fn buildS3SecretSql(
    alloc: std.mem.Allocator,
    secret_name: []const u8,
    key_id: []const u8,
    secret_key: []const u8,
    region: []const u8,
    endpoint: []const u8,
    use_ssl: []const u8,
    url_style: []const u8,
) ![]u8 {
    var sql: std.ArrayList(u8) = .empty;
    errdefer sql.deinit(alloc);
    try sql.appendSlice(alloc, "CREATE OR REPLACE SECRET \"");
    try sql.appendSlice(alloc, secret_name);
    try sql.appendSlice(alloc, "\" (TYPE S3, KEY_ID '");
    try appendSqlQuoted(&sql, alloc, key_id);
    try sql.appendSlice(alloc, "', SECRET '");
    try appendSqlQuoted(&sql, alloc, secret_key);
    try sql.appendSlice(alloc, "'");
    if (region.len > 0) {
        try sql.appendSlice(alloc, ", REGION '");
        try appendSqlQuoted(&sql, alloc, region);
        try sql.appendSlice(alloc, "'");
    }
    if (endpoint.len > 0) {
        try sql.appendSlice(alloc, ", ENDPOINT '");
        try appendSqlQuoted(&sql, alloc, endpoint);
        try sql.appendSlice(alloc, "'");
    }
    if (url_style.len > 0) {
        try sql.appendSlice(alloc, ", URL_STYLE '");
        try appendSqlQuoted(&sql, alloc, url_style);
        try sql.appendSlice(alloc, "'");
    }
    if (use_ssl.len > 0) {
        // true / false, unquoted - DuckDB parses it as a boolean parameter.
        try sql.appendSlice(alloc, ", USE_SSL ");
        try sql.appendSlice(alloc, if (std.mem.eql(u8, use_ssl, "false")) "false" else "true");
    }
    try sql.appendSlice(alloc, ")");
    return sql.toOwnedSlice(alloc);
}

/// `{"name", "endpoint"?, "region"?, "key", "secret", "use_ssl"?, "url_style"?}`:
/// create (or replace) the S3 secret so the bucket can be browsed before
/// anything is "connected". The name follows the connect flow so the same
/// secret is simply refreshed there.
fn s3SecretOp(studio: *Studio, host: *zsx.Host, seq: u32, payload: []const u8) void {
    var name_buf: [128]u8 = undefined;
    var alias_buf2: [128]u8 = undefined;
    const name = extractField(&name_buf, payload, "name") orelse {
        host.postReply(seq, false, "s3_secret: missing name");
        return;
    };
    const alias = sanitizeIdent(&alias_buf2, name);
    var secret_name_buf: [144]u8 = undefined;
    const secret_name = std.fmt.bufPrint(&secret_name_buf, "{s}_secret", .{alias}) catch {
        host.postReply(seq, false, "s3_secret: alias too long");
        return;
    };
    var endpoint_buf: [256]u8 = undefined;
    var region_buf: [64]u8 = undefined;
    var key_buf: [256]u8 = undefined;
    var secret_buf: [256]u8 = undefined;
    var ssl_buf: [8]u8 = undefined;
    var style_buf: [16]u8 = undefined;
    const endpoint = extractField(&endpoint_buf, payload, "endpoint") orelse "";
    const region = extractField(&region_buf, payload, "region") orelse "";
    const key_id = extractField(&key_buf, payload, "key") orelse "";
    const secret_key = extractField(&secret_buf, payload, "secret") orelse "";
    const use_ssl = extractField(&ssl_buf, payload, "use_ssl") orelse "";
    const url_style = extractField(&style_buf, payload, "url_style") orelse "";

    const sql = buildS3SecretSql(studio.alloc, secret_name, key_id, secret_key, region, endpoint, use_ssl, url_style) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    defer studio.alloc.free(sql);
    submit(studio, host, seq, &.{sql});
}

/// `{"bucket", "prefix"?}`: one glob level over the bucket (the secret must
/// exist - the dialog calls `s3_secret` first). The reply is the result set
/// of `SELECT file FROM glob('s3://<bucket>/<prefix>*') LIMIT 500`; the UI
/// maps the rows to object keys.
fn s3ObjectsOp(studio: *Studio, host: *zsx.Host, seq: u32, payload: []const u8) void {
    var bucket_buf: [256]u8 = undefined;
    var prefix_buf: [256]u8 = undefined;
    const bucket = extractField(&bucket_buf, payload, "bucket") orelse {
        host.postReply(seq, false, "s3_objects: missing bucket");
        return;
    };
    const prefix = extractField(&prefix_buf, payload, "prefix") orelse "";

    var sql: std.ArrayList(u8) = .empty;
    defer sql.deinit(studio.alloc);
    sql.appendSlice(studio.alloc, "SELECT file FROM glob('s3://") catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    appendSqlQuoted(&sql, studio.alloc, bucket) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    sql.append(studio.alloc, '/') catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    appendSqlQuoted(&sql, studio.alloc, prefix) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    sql.appendSlice(studio.alloc, "*') LIMIT 500") catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    submit(studio, host, seq, &.{sql.items});
}

// ---- export ------------------------------------------------------------------
//
// The grid shows at most a few thousand rows (`max_display_rows`); the
// export runs the tab's SQL again inside COPY, so it streams the full
// result to disk without the display truncation.

/// `{"sql", "path"}`: `COPY (<sql>) TO '<path>'` with the format taken from
/// the file extension (csv + header / parquet / xlsx). OVERWRITE is safe to
/// set - the save dialog already asked before replacing an existing file.
fn exportDataOp(studio: *Studio, host: *zsx.Host, seq: u32, payload: []const u8) void {
    // The SQL can be as long as the payload (JSON-escaped, so it only ever
    // decodes shorter): size the buffer off the payload, not a fixed cap.
    const sql_buf = studio.alloc.alloc(u8, payload.len) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    defer studio.alloc.free(sql_buf);
    const raw_sql = extractField(sql_buf, payload, "sql") orelse {
        host.postReply(seq, false, "export: missing sql");
        return;
    };
    var path_buf: [1024]u8 = undefined;
    const path = extractField(&path_buf, payload, "path") orelse {
        host.postReply(seq, false, "export: missing path");
        return;
    };

    // COPY cannot wrap a multi-statement script: one trailing `;` (the
    // editor's usual ending) is stripped, anything more is rejected.
    const sql = std.mem.trimEnd(u8, raw_sql, " \r\n\t;");
    if (std.mem.indexOfScalar(u8, sql, ';') != null) {
        host.postReply(seq, false, "导出只支持单条 SELECT 语句（请去掉多余的 ;）");
        return;
    }

    const format: []const u8 = blk: {
        const ext = std.fs.path.extension(path);
        if (std.mem.eql(u8, ext, ".csv") or std.mem.eql(u8, ext, ".tsv")) break :blk "FORMAT CSV, HEADER";
        if (std.mem.eql(u8, ext, ".parquet")) break :blk "FORMAT PARQUET";
        if (std.mem.eql(u8, ext, ".xlsx")) break :blk "FORMAT XLSX";
        break :blk "";
    };
    if (format.len == 0) {
        host.postReply(seq, false, "导出仅支持 csv / parquet / xlsx");
        return;
    }

    const out = std.fmt.allocPrint(studio.alloc, "COPY ({s}) TO '{s}' ({s}, OVERWRITE TRUE)", .{ sql, path, format }) catch {
        host.postReply(seq, false, "engine: out of memory");
        return;
    };
    defer studio.alloc.free(out);
    submit(studio, host, seq, &.{out});
}

// ---- the persisted source registry ------------------------------------------

/// The JSONL file the sources live in: `%APPDATA%\MyTable\sources.jsonl`,
/// one source record per line. Saves rewrite the file (upsert by alias), so
/// one identity never ends up on several lines.
fn sourcesPath(studio: *Studio) ?[]u8 {
    const path = win32.appDataPath(studio.alloc, "sources.jsonl") catch return null;
    return path;
}

/// One source record's identity: the stored alias (the stable ATTACH name),
/// falling back to the display name for legacy records without one. The
/// returned slices point into the caller's buffers.
const SourceKey = struct {
    alias: ?[]const u8,
    name: ?[]const u8,
};

fn sourceKey(alias_buf: []u8, name_buf: []u8, line: []const u8) SourceKey {
    const alias = extractField(alias_buf, line, "alias");
    const name = extractField(name_buf, line, "name");
    return .{
        .alias = if (alias) |a| (if (a.len > 0) a else null) else null,
        .name = name,
    };
}

/// Do two records describe the same source? The alias is the identity when
/// both carry one; legacy pairs fall back to the name.
fn sameSourceKey(a: SourceKey, b: SourceKey) bool {
    if (a.alias != null and b.alias != null) return std.mem.eql(u8, a.alias.?, b.alias.?);
    if (a.name != null and b.name != null) return std.mem.eql(u8, a.name.?, b.name.?);
    return false;
}

/// Reply `[{...}, ...]` - the records as the app saved them. Duplicate
/// records for one identity (an interrupted rename used to append a second
/// line) collapse to the newest: a single connection must never show up as
/// several tree branches.
fn sourcesOp(studio: *Studio, host: *zsx.Host, seq: u32) void {
    const path = sourcesPath(studio) orelse {
        host.postReply(seq, true, "[]");
        return;
    };
    defer studio.alloc.free(path);
    const content = win32.readFileAlloc(studio.alloc, path) orelse {
        host.postReply(seq, true, "[]");
        return;
    };
    defer studio.alloc.free(content);

    var lines: std.ArrayList([]const u8) = .empty;
    defer lines.deinit(studio.alloc);
    var collect = std.mem.splitScalar(u8, content, '\n');
    while (collect.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \r\t");
        if (trimmed.len == 0 or trimmed[0] != '{') continue;
        lines.append(studio.alloc, trimmed) catch break;
    }

    var j = JsonWriter.init(studio.alloc);
    defer j.deinit();
    j.raw("[");
    var first = true;
    var n: usize = 0;
    for (lines.items, 0..) |line, i| {
        var alias_buf: [512]u8 = undefined;
        var name_buf: [512]u8 = undefined;
        const key = sourceKey(&alias_buf, &name_buf, line);
        var superseded = false;
        for (lines.items[i + 1 ..]) |later| {
            var later_alias: [512]u8 = undefined;
            var later_name: [512]u8 = undefined;
            if (sameSourceKey(key, sourceKey(&later_alias, &later_name, later))) {
                superseded = true;
                break;
            }
        }
        if (superseded) continue;
        if (!first) j.raw(",");
        j.raw(line);
        first = false;
        n += 1;
        if (n >= 200) break;
    }
    j.raw("]");
    host.postReply(seq, true, j.slice());
}

/// Upsert a source record (the payload object verbatim): a record with the
/// same identity is replaced in place, duplicates of it are dropped, and a
/// new identity is appended. The old append-only behaviour turned a repeated
/// rename confirm into several copies of one connection.
fn saveSourceOp(studio: *Studio, host: *zsx.Host, seq: u32, payload: []const u8) void {
    const trimmed = std.mem.trim(u8, payload, " \r\t");
    if (trimmed.len < 2 or trimmed[0] != '{') {
        host.postReply(seq, false, "save_source: payload is not an object");
        return;
    }
    const path = sourcesPath(studio) orelse {
        host.postReply(seq, false, "save_source: no APPDATA directory");
        return;
    };
    defer studio.alloc.free(path);

    var new_alias: [512]u8 = undefined;
    var new_name: [512]u8 = undefined;
    const new_key = sourceKey(&new_alias, &new_name, trimmed);

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(studio.alloc);
    var replaced = false;
    if (win32.readFileAlloc(studio.alloc, path)) |content| {
        defer studio.alloc.free(content);
        var it = std.mem.splitScalar(u8, content, '\n');
        while (it.next()) |line| {
            const line_trimmed = std.mem.trim(u8, line, " \r\t");
            if (line_trimmed.len == 0 or line_trimmed[0] != '{') continue;
            var alias_buf: [512]u8 = undefined;
            var name_buf: [512]u8 = undefined;
            if (sameSourceKey(new_key, sourceKey(&alias_buf, &name_buf, line_trimmed))) {
                if (replaced) continue;
                out.appendSlice(studio.alloc, trimmed) catch {
                    host.postReply(seq, false, "engine: out of memory");
                    return;
                };
                out.append(studio.alloc, '\n') catch {
                    host.postReply(seq, false, "engine: out of memory");
                    return;
                };
                replaced = true;
                continue;
            }
            out.appendSlice(studio.alloc, line_trimmed) catch {
                host.postReply(seq, false, "engine: out of memory");
                return;
            };
            out.append(studio.alloc, '\n') catch {
                host.postReply(seq, false, "engine: out of memory");
                return;
            };
        }
    }
    if (!replaced) {
        out.appendSlice(studio.alloc, trimmed) catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
        out.append(studio.alloc, '\n') catch {
            host.postReply(seq, false, "engine: out of memory");
            return;
        };
    }

    // APPDATA\MyTable may not exist yet (first source).
    if (win32.appDataPath(studio.alloc, "") catch null) |dir| {
        defer studio.alloc.free(dir);
        ensureDir(studio.alloc, dir);
    }
    if (!win32.writeFile(studio.alloc, path, out.items)) {
        host.postReply(seq, false, "save_source: could not write the sources file");
        return;
    }
    host.postReply(seq, true, "ok");
}

/// `{"name"}`: drop every record whose `name` matches, rewrite the file.
fn removeSourceOp(studio: *Studio, host: *zsx.Host, seq: u32, payload: []const u8) void {
    var name_buf: [512]u8 = undefined;
    const name = extractField(&name_buf, payload, "name") orelse {
        host.postReply(seq, false, "remove_source: missing name");
        return;
    };
    const path = sourcesPath(studio) orelse {
        host.postReply(seq, false, "remove_source: no APPDATA directory");
        return;
    };
    defer studio.alloc.free(path);
    const content = win32.readFileAlloc(studio.alloc, path) orelse {
        host.postReply(seq, true, "ok");
        return;
    };
    defer studio.alloc.free(content);

    var kept: std.ArrayList(u8) = .empty;
    defer kept.deinit(studio.alloc);
    var it = std.mem.splitScalar(u8, content, '\n');
    while (it.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \r\t");
        if (trimmed.len == 0 or trimmed[0] != '{') continue;
        // Match by the record's own "name" field.
        var record_buf: [512]u8 = undefined;
        if (extractField(&record_buf, trimmed, "name")) |record_name| {
            if (std.mem.eql(u8, record_name, name)) continue;
        }
        kept.appendSlice(studio.alloc, trimmed) catch break;
        kept.append(studio.alloc, '\n') catch break;
    }
    if (!win32.writeFile(studio.alloc, path, kept.items)) {
        host.postReply(seq, false, "remove_source: could not rewrite the sources file");
        return;
    }
    host.postReply(seq, true, "ok");
}

/// Create every directory along `path` (a `%APPDATA%\MyTable` style path).
fn ensureDir(alloc: std.mem.Allocator, path: []const u8) void {
    win32.ensureDir(alloc, path);
}

// ---- the UI workspace file ----------------------------------------------------
//
// The apps' UI state (mytable's open query tabs with their SQL) persists as one
// JSON document at `%APPDATA%\MyTable\mytable_workspace.json`, written through
// `workspace_save` and read back through `workspace_load`. Unlike the
// sources registry (append-per-record) this is whole-document: the UI
// replaces it on every change, so a stale tab list never mixes with a new
// one.

fn workspacePath(studio: *Studio) ?[]u8 {
    return win32.appDataPath(studio.alloc, "mytable_workspace.json") catch null;
}

/// `{...}` (any JSON object, verbatim): rewrite the workspace file.
fn workspaceSaveOp(studio: *Studio, host: *zsx.Host, seq: u32, payload: []const u8) void {
    const trimmed = std.mem.trim(u8, payload, " \r\t");
    if (trimmed.len < 2 or trimmed[0] != '{') {
        host.postReply(seq, false, "workspace_save: payload is not an object");
        return;
    }
    const path = workspacePath(studio) orelse {
        host.postReply(seq, false, "workspace_save: no APPDATA directory");
        return;
    };
    defer studio.alloc.free(path);
    if (win32.appDataPath(studio.alloc, "") catch null) |dir| {
        defer studio.alloc.free(dir);
        ensureDir(studio.alloc, dir);
    }
    if (!win32.writeFile(studio.alloc, path, trimmed)) {
        host.postReply(seq, false, "workspace_save: could not write the workspace file");
        return;
    }
    host.postReply(seq, true, "ok");
}

/// Reply with the saved workspace document ("" when there is none - the
/// first run or a cleared file; the app treats both as "start fresh").
fn workspaceLoadOp(studio: *Studio, host: *zsx.Host, seq: u32) void {
    const path = workspacePath(studio) orelse {
        host.postReply(seq, true, "");
        return;
    };
    defer studio.alloc.free(path);
    const content = win32.readFileAlloc(studio.alloc, path) orelse {
        host.postReply(seq, true, "");
        return;
    };
    defer studio.alloc.free(content);
    // The stored document is already JSON; hand it back as-is.
    host.postReply(seq, true, content);
}

// ---- SQL + identifier helpers ------------------------------------------------

/// Make a name safe as a DuckDB identifier: [A-Za-z0-9_] only, leading
/// digits get a prefix, empty names fall back to "source". The sanitized
/// name lands in `buf` (the caller owns it: this used to slice its own
/// stack frame, which the next call reused as garbage).
/// FNV-1a over the UTF-16 code units - the exact hash the TSX
/// `identHash` uses, so an alias derived on either side matches. Astral
/// code points feed their surrogate pair, like JS charCodeAt.
fn fnvByte(h0: u32, b: u8) u32 {
    return (h0 ^ b) *% 0x01000193;
}

fn identHash(name: []const u8) u32 {
    var h: u32 = 0x811c9dc5;
    var i: usize = 0;
    while (i < name.len) {
        const seq_len: usize = std.unicode.utf8ByteSequenceLength(name[i]) catch 1;
        const cp: u21 = if (i + seq_len <= name.len)
            (std.unicode.utf8Decode(name[i..][0..seq_len]) catch @as(u21, name[i]))
        else
            @as(u21, name[i]);
        if (cp <= 0xFFFF) {
            h = fnvByte(h, @intCast(cp & 0xFF));
            h = fnvByte(h, @intCast((cp >> 8) & 0xFF));
        } else {
            const v = cp - 0x10000;
            const hi: u16 = 0xD800 + @as(u16, @intCast(v >> 10));
            const lo: u16 = 0xDC00 + @as(u16, @intCast(v & 0x3FF));
            h = fnvByte(h, @intCast(hi & 0xFF));
            h = fnvByte(h, @intCast(hi >> 8));
            h = fnvByte(h, @intCast(lo & 0xFF));
            h = fnvByte(h, @intCast(lo >> 8));
        }
        i += seq_len;
    }
    return h;
}

fn appendIdentHash(buf: []u8, out: *usize, hash: u32) void {
    const digits = "0123456789abcdef";
    buf[out.*] = '_';
    out.* += 1;
    var shift: u5 = 20;
    while (true) {
        buf[out.*] = digits[(hash >> shift) & 0xF];
        out.* += 1;
        if (shift == 0) break;
        shift -= 4;
    }
}

/// The DuckDB ATTACH alias derived from a connection name: a pure ASCII
/// name survives, every rewritten / dropped character (Chinese, dashes,
/// spaces, a leading digit) adds a hash of the original name so distinct
/// names never collapse onto one alias. Mirrors the TSX `sanitizeIdent`.
fn sanitizeIdent(buf: []u8, name: []const u8) []const u8 {
    if (buf.len < 16) return "source";
    // Reserve the hash suffix ("_xxxxxx") plus the possible "t" shift.
    const limit = buf.len - 8;
    var out: usize = 0;
    var rewritten = false;
    var i: usize = 0;
    while (i < name.len) {
        const seq_len: usize = std.unicode.utf8ByteSequenceLength(name[i]) catch 1;
        const cp: u21 = if (i + seq_len <= name.len)
            (std.unicode.utf8Decode(name[i..][0..seq_len]) catch @as(u21, name[i]))
        else
            @as(u21, name[i]);
        if (cp < 0x80) {
            const c: u8 = @intCast(cp);
            if ((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_') {
                if (out >= limit) break;
                buf[out] = c;
                out += 1;
            } else if (c != ' ') {
                if (out >= limit) break;
                buf[out] = '_';
                out += 1;
                rewritten = true;
            } else {
                rewritten = true;
            }
        } else {
            // JS iterates UTF-16 code units: a BMP char is one "_", an
            // astral one is two.
            const units: usize = if (cp <= 0xFFFF) 1 else 2;
            var u: usize = 0;
            while (u < units) : (u += 1) {
                if (out >= limit) break;
                buf[out] = '_';
                out += 1;
            }
            rewritten = true;
        }
        i += seq_len;
    }
    const hash = identHash(name);
    if (out == 0) {
        const prefix = "source_";
        @memcpy(buf[0..prefix.len], prefix);
        out = prefix.len;
        appendIdentHash(buf, &out, hash);
        return buf[0..out];
    }
    if (buf[0] >= '0' and buf[0] <= '9') {
        // Identifiers cannot start with a digit; shift and prefix.
        var k: usize = out;
        while (k > 0) : (k -= 1) buf[k] = buf[k - 1];
        buf[0] = 't';
        out += 1;
        rewritten = true;
    }
    if (rewritten) appendIdentHash(buf, &out, hash);
    return buf[0..out];
}

/// Escape a value for a SQL single-quoted string ('' for ').
fn sqlValue(s: []const u8) []const u8 {
    // Connection strings with quotes are rare; the buf below still doubles
    // them through appendSqlQuoted when building the statement. For the
    // key=value connection string we only pass the cleaned value through.
    return s;
}

/// Append `key=value` plus a separating space to the connection string.
fn appendConnPair(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, key: []const u8, value: []const u8) void {
    if (buf.items.len > 0) buf.append(alloc, ' ') catch return;
    buf.appendSlice(alloc, key) catch return;
    buf.append(alloc, '=') catch return;
    buf.appendSlice(alloc, value) catch return;
}

/// Append the wizard's free-form extra parameters verbatim (a space before
/// them when the connection string already has pairs). Power users use it
/// for scanner options the form does not know about; a malformed pair is
/// reported by the scanner's own parser.
fn appendRawParams(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, params: []const u8) void {
    const trimmed = std.mem.trim(u8, params, " \t\r\n");
    if (trimmed.len == 0) return;
    if (buf.items.len > 0) buf.append(alloc, ' ') catch return;
    buf.appendSlice(alloc, trimmed) catch return;
}

/// Append `s` into `buf` with every `'` doubled (SQL string escaping).
fn appendSqlQuoted(buf: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    for (s) |c| {
        if (c == '\'') {
            try buf.appendSlice(alloc, "''");
        } else if (c == '\\') {
            // Backslashes are literals in DuckDB strings, but doubling keeps
            // Windows paths unambiguous in error messages too.
            try buf.appendSlice(alloc, "\\\\");
        } else {
            try buf.append(alloc, c);
        }
    }
}

/// Free an array produced by `extractStringArray` (which allocates the
/// strings and the slice itself with the page allocator).
fn freeStringArray(arr: []const []const u8) void {
    const alloc = std.heap.page_allocator;
    for (arr) |item| alloc.free(item);
    alloc.free(arr);
}

/// An S3 object entry from the dialog ("orders.parquet" or a full
/// "s3://bucket/orders.parquet") reduced to the key inside the bucket: a
/// full URL has its `s3://<bucket>/` prefix stripped. The value lands in
/// `buf`.
fn extractObjectKey(buf: []u8, obj: []const u8) ?[]const u8 {
    var key = obj;
    if (std.mem.startsWith(u8, key, "s3://")) {
        key = key["s3://".len..];
        // Everything up to the first '/' is the bucket; ignore it (the view
        // is built from the connection's own bucket).
        const slash = std.mem.indexOfScalar(u8, key, '/') orelse return null;
        key = key[slash + 1 ..];
    }
    // A leading slash (the dialog normalizes, but be lenient).
    while (key.len > 0 and key[0] == '/') key = key[1..];
    if (key.len == 0 or key.len >= buf.len) return null;
    @memcpy(buf[0..key.len], key);
    return buf[0..key.len];
}

/// The DuckDB view name for an object key: the basename minus its
/// extension, sanitized as an identifier ("orders_2026.parquet" →
/// "orders_2026").
fn objectViewName(buf: []u8, key: []const u8) []const u8 {
    const base = std.fs.path.basename(key);
    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse base.len;
    return sanitizeIdent(buf, base[0..dot]);
}

/// De-duplicate a view name within one connection: the first user of a
/// base name wins, later ones get `<name>_2`, `<name>_3`, … The returned
/// slice points into `buf`.
fn uniqueViewName(buf: []u8, base: []const u8, seen: []const []const u8, seen_n: usize) ?[]const u8 {
    var taken = false;
    for (seen[0..seen_n]) |s| {
        if (std.mem.eql(u8, s, base)) taken = true;
    }
    if (!taken) {
        if (base.len >= buf.len) return null;
        @memcpy(buf[0..base.len], base);
        return buf[0..base.len];
    }
    // A number suffix: retry from 2 upward (a rare collision - two objects
    // with the same stem).
    var n: u32 = 2;
    while (n < 1000) : (n += 1) {
        const candidate = std.fmt.bufPrint(buf, "{s}_{d}", .{ base, n }) catch return null;
        var clash = false;
        for (seen[0..seen_n]) |s| {
            if (std.mem.eql(u8, s, candidate)) clash = true;
        }
        if (!clash) return candidate;
    }
    return null;
}

/// The DuckDB reader for an S3 object key, by extension.
fn readerForObject(key: []const u8) ?[]const u8 {
    const ext = std.fs.path.extension(key);
    if (std.mem.eql(u8, ext, ".parquet")) return "read_parquet";
    if (std.mem.eql(u8, ext, ".csv") or std.mem.eql(u8, ext, ".tsv")) return "read_csv_auto";
    if (std.mem.eql(u8, ext, ".json") or std.mem.eql(u8, ext, ".jsonl") or std.mem.eql(u8, ext, ".ndjson")) return "read_json_auto";
    if (std.mem.eql(u8, ext, ".xlsx")) return "read_xlsx";
    return null;
}

/// Extract `"<field>": ["a", "b"]` from a fixed-shape payload: the values
/// as an allocator-owned slice of slices (null when the field is missing or
/// not an array).
fn extractStringArray(payload: []const u8, field: []const u8) ?[][]const u8 {
    var key_buf: [128]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "\"{s}\":", .{field}) catch return null;
    const i = std.mem.indexOf(u8, payload, key) orelse return null;
    var j = i + key.len;
    while (j < payload.len and (payload[j] == ' ' or payload[j] == '\t')) j += 1;
    if (j >= payload.len or payload[j] != '[') return null;
    j += 1;

    var list: std.ArrayList([]const u8) = .empty;
    const alloc = std.heap.page_allocator;
    while (j < payload.len and payload[j] != ']') {
        while (j < payload.len and (payload[j] == ' ' or payload[j] == ',' or payload[j] == '\t')) j += 1;
        if (j >= payload.len or payload[j] == ']') break;
        if (payload[j] != '"') return null;
        j += 1;
        // Decode with the standard minimal escapes (same rule as
        // extractField): the decoded string is page-allocated.
        var out: std.ArrayList(u8) = .empty;
        while (j < payload.len and payload[j] != '"') : (j += 1) {
            const ch = payload[j];
            if (ch == '\\' and j + 1 < payload.len) {
                const esc = payload[j + 1];
                const repl: ?u8 = switch (esc) {
                    'n' => '\n',
                    't' => '\t',
                    'r' => '\r',
                    'b' => 8,
                    'f' => 12,
                    '"', '\\', '/' => esc,
                    else => null,
                };
                if (repl) |r| {
                    out.append(alloc, r) catch return null;
                } else {
                    out.append(alloc, ch) catch return null;
                    out.append(alloc, esc) catch return null;
                }
                j += 1;
            } else {
                out.append(alloc, ch) catch return null;
            }
        }
        if (j >= payload.len) return null;
        j += 1; // the closing quote
        const owned = out.toOwnedSlice(alloc) catch return null;
        list.append(alloc, owned) catch return null;
    }
    return list.toOwnedSlice(alloc) catch null;
}

fn resultSetJson(j: *JsonWriter, result: *const engine_mod.ResultSet) void {
    j.raw("{\"columns\":[");
    for (result.columns, 0..) |col, i| {
        if (i > 0) j.raw(",");
        j.raw("{\"name\":");
        j.str(col.name);
        j.raw(",\"type\":");
        j.str(col.type_name);
        j.raw("}");
    }
    j.raw("],\"rows\":[");
    for (result.rows, 0..) |row, i| {
        if (i > 0) j.raw(",");
        j.raw("[");
        for (row, 0..) |cell, k| {
            if (k > 0) j.raw(",");
            if (cell) |text| {
                j.str(text);
            } else {
                j.raw("null");
            }
        }
        j.raw("]");
    }
    j.raw("]");
    j.raw(",\"total\":");
    j.int(@intCast(result.total_rows));
    j.raw(",\"truncated\":");
    j.raw(if (result.truncated) "true" else "false");
    j.raw(",\"ms\":");
    j.num(result.elapsed_ms);
    j.raw(",\"message\":");
    j.str(result.message);
    j.raw("}");
}

/// A tiny JSON builder over an array list: the reply payloads are simple
/// enough that pulling in `std.json` machinery costs more than it saves,
/// and escaping stays explicit and testable.
const JsonWriter = struct {
    buf: std.ArrayList(u8) = .empty,
    alloc: std.mem.Allocator,

    fn init(alloc: std.mem.Allocator) JsonWriter {
        return .{ .alloc = alloc };
    }

    fn deinit(self: *JsonWriter) void {
        self.buf.deinit(self.alloc);
    }

    fn slice(self: *const JsonWriter) []const u8 {
        return self.buf.items;
    }

    fn raw(self: *JsonWriter, s: []const u8) void {
        self.buf.appendSlice(self.alloc, s) catch {};
    }

    fn byte(self: *JsonWriter, b: u8) void {
        self.buf.append(self.alloc, b) catch {};
    }

    fn int(self: *JsonWriter, v: u64) void {
        var tmp: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "{d}", .{v}) catch return;
        self.raw(s);
    }

    fn num(self: *JsonWriter, v: f64) void {
        var tmp: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&tmp, "{d:.1}", .{v}) catch return;
        self.raw(s);
    }

    /// Escape and quote a string. The cell text the engine produces is
    /// arbitrary UTF-8, including `"` and control characters from BLOBs.
    fn str(self: *JsonWriter, s: []const u8) void {
        self.byte('"');
        for (s) |b| switch (b) {
            '"' => {
                self.byte('\\');
                self.byte('"');
            },
            '\\' => {
                self.byte('\\');
                self.byte('\\');
            },
            '\n' => {
                self.byte('\\');
                self.byte('n');
            },
            '\r' => {
                self.byte('\\');
                self.byte('r');
            },
            '\t' => {
                self.byte('\\');
                self.byte('t');
            },
            0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F => {
                const hexdig = "0123456789abcdef";
                self.byte('\\');
                self.byte('u');
                self.byte('0');
                self.byte('0');
                self.byte(hexdig[(b >> 4) & 0xF]);
                self.byte(hexdig[b & 0xF]);
            },
            else => self.byte(b),
        };
        self.byte('"');
    }
};

/// `USE "catalog"[."schema"]` for the editor's connection scope. Double
/// quotes inside identifiers are doubled, like SQL identifiers.
fn appendQuotedIdent(buf: []u8, n: *usize, value: []const u8) bool {
    for (value) |ch| {
        if (n.* + 2 > buf.len) return false;
        if (ch == '"') {
            buf[n.*] = '"';
            buf[n.* + 1] = '"';
            n.* += 2;
        } else {
            buf[n.*] = ch;
            n.* += 1;
        }
    }
    if (n.* + 1 > buf.len) return false;
    buf[n.*] = '"';
    n.* += 1;
    return true;
}

/// The session setup for a query scope. Two statements are used:
///   USE "catalog"; USE "schema"
/// `USE catalog.schema` is implemented by DuckDB's own catalogs but not by
/// the MySQL scanner, whose catalog switches to a schema only after the
/// catalog itself is current. duckdb_query executes both statements before
/// the query.
fn useStatement(buf: []u8, catalog: []const u8, schema: []const u8) []const u8 {
    var n: usize = 0;
    const head = "USE \"";
    @memcpy(buf[0..head.len], head);
    n = head.len;
    if (!appendQuotedIdent(buf, &n, catalog)) return buf[0..n];
    if (schema.len > 0) {
        const sep = "; USE \"";
        if (n + sep.len > buf.len) return buf[0..n];
        @memcpy(buf[n .. n + sep.len], sep);
        n += sep.len;
        if (!appendQuotedIdent(buf, &n, schema)) return buf[0..n];
    }
    return buf[0..n];
}

/// Extract `"<field>"` from the small fixed-shape payload `zsx.call` sends.
/// Not a general JSON parser: the runtime always stringifies the payload
/// with JSON.stringify, so this only needs `{"sql":"..."}` (with the
/// standard minimal escapes). The decoded value lands in the caller's
/// destination buffer, so extracting several fields from one payload keeps
/// every earlier value intact (a shared buffer here used to make `kind`
/// compare against the next field's text).
fn hexDigit(ch: u8) ?u21 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => null,
    };
}

const UnicodeEscape = struct { cp: u21, len: usize };

/// Read `\uXXXX` at `pos` (the backslash), combining a valid surrogate pair
/// into one code point. Returns the escaped payload span too, so the scanner
/// can skip it. Malformed escapes return null and are kept verbatim.
fn readUnicodeEscape(payload: []const u8, pos: usize) ?UnicodeEscape {
    if (pos + 6 > payload.len or payload[pos] != '\\' or payload[pos + 1] != 'u') return null;
    var cp: u21 = 0;
    var k: usize = 0;
    while (k < 4) : (k += 1) {
        const h = hexDigit(payload[pos + 2 + k]) orelse return null;
        cp = cp * 16 + h;
    }
    var len: usize = 6;
    if (cp >= 0xD800 and cp <= 0xDBFF) {
        if (pos + 12 <= payload.len and payload[pos + 6] == '\\' and payload[pos + 7] == 'u') {
            var lo: u21 = 0;
            var ok = true;
            k = 0;
            while (k < 4) : (k += 1) {
                const h = hexDigit(payload[pos + 8 + k]) orelse {
                    ok = false;
                    break;
                };
                lo = lo * 16 + h;
            }
            if (ok and lo >= 0xDC00 and lo <= 0xDFFF) {
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                len = 12;
            }
        }
    }
    return .{ .cp = cp, .len = len };
}

fn extractField(buf: []u8, payload: []const u8, field: []const u8) ?[]const u8 {
    var key_buf: [128]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "\"{s}\":", .{field}) catch return null;
    const i = std.mem.indexOf(u8, payload, key) orelse return null;
    var j = i + key.len;
    while (j < payload.len and (payload[j] == ' ' or payload[j] == '\t')) j += 1;
    if (j >= payload.len or payload[j] != '"') return null;
    j += 1;

    // The payload is JSON, so the string is escape-encoded: a newline typed
    // in the editor arrives as the two characters '\' 'n'. DuckDB parses the
    // decoded text, so undo the escapes while scanning.
    var out: usize = 0;
    while (j < payload.len) : (j += 1) {
        const ch = payload[j];
        if (ch == '"') return buf[0..out];
        if (ch == '\\' and j + 1 < payload.len) {
            const esc = payload[j + 1];
            const repl: ?u8 = switch (esc) {
                'n' => '\n',
                't' => '\t',
                'r' => '\r',
                'b' => 8,
                'f' => 12,
                '"', '\\', '/' => esc,
                else => null,
            };
            if (repl) |r| {
                if (out >= buf.len) return null;
                buf[out] = r;
                out += 1;
            } else {
                // `\uXXXX` (QuickJS escapes surrogates, so an emoji name
                // arrives this way): decode it - the file stores the record
                // with escapes and remove/upsert compares decoded names.
                if (esc == 'u') {
                    var decoded = false;
                    if (readUnicodeEscape(payload, j)) |ue| {
                        var tmp: [4]u8 = undefined;
                        if (std.unicode.utf8Encode(ue.cp, &tmp)) |n| {
                            if (out + n > buf.len) return null;
                            @memcpy(buf[out .. out + n], tmp[0..n]);
                            out += n;
                            j += ue.len - 1;
                            decoded = true;
                        } else |_| {}
                    }
                    if (!decoded) {
                        // A malformed / lone-surrogate escape: keep it raw.
                        if (out + 1 >= buf.len) return null;
                        buf[out] = ch;
                        buf[out + 1] = esc;
                        out += 2;
                    }
                } else {
                    // An escape this extractor does not model: keep it.
                    if (out + 1 >= buf.len) return null;
                    buf[out] = ch;
                    buf[out + 1] = esc;
                    out += 2;
                }
            }
            j += 1;
            continue;
        }
        if (out >= buf.len) return null;
        buf[out] = ch;
        out += 1;
    }
    return null;
}
