//! The shared DuckDB engine: an in-memory database on its own worker
//! thread, plus the `zsx.call` host ops the TSX apps talk to it through
//! ("tables" / "query" / "samples"). The mytable database manager runs on
//! this engine.

pub const engine = @import("engine.zig");
pub const host_ops = @import("host_ops.zig");
