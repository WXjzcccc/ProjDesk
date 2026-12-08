//! SQLite through `zig-sqlite` (vrischmann/zig-sqlite): the package compiles
//! sqlite's own amalgamation for the target the app is built for and binds its
//! C API, so nothing is loaded at run time. Windows, Linux, macOS, iOS and
//! Android get the same engine from the same source — no DLL to find, no
//! system package to match.
//!
//! Every statement goes through the package's high-level API: values are
//! bound as tuples in marker order (never spliced into SQL), and rows are read
//! into structs. One `Store` is one connection, used from the main thread
//! only, and every failure keeps a message and the SQL that caused it in
//! `errText()`, which is what the interface shows in its status line.
const std = @import("std");
const builtin = @import("builtin");
const sqlite = @import("sqlite");
const Allocator = std.mem.Allocator;

pub const Error = error{
    /// sqlite refused: `errText()` says why, with the SQL that failed.
    Sqlite,
    /// A value could not be converted (a column that is NULL where a row is
    /// expected, a row that does not fit its struct).
    BadValue,
    OutOfMemory,
};

pub const Store = struct {
    gpa: Allocator,
    db: sqlite.Db,
    /// The last failure, ready to show: `msg: SQL [sql…]`.
    err_buf: [1024]u8 = undefined,
    err_len: usize = 0,

    /// Opens (creating if needed) `path`, in WAL mode, with foreign keys on
    /// and a five second busy timeout. Joins an existing connection's WAL
    /// rather than fighting it. A missing folder is created first, so a
    /// library can be opened in a place the user has just chosen.
    pub fn open(gpa: Allocator, path: []const u8) Error!Store {
        makeParentDir(path);
        const path_z = gpa.dupeSentinel(u8, path, 0) catch return error.OutOfMemory;
        defer gpa.free(path_z);
        var diags = sqlite.Diagnostics{};
        const db = sqlite.Db.init(.{
            .mode = .{ .File = path_z },
            .open_flags = .{ .write = true, .create = true },
            .threading_mode = .Serialized,
            .diags = &diags,
        }) catch |e| {
            std.log.scoped(.store).err("open {s} failed: {f} ({})", .{ path, diags, e });
            return error.Sqlite;
        };
        var self: Store = .{ .gpa = gpa, .db = db };
        // A lock held by another window should wait, not fail. Set before the
        // WAL switch below, which may need to lock the file; the pragma
        // answers with the timeout it took.
        _ = self.one(void, self.gpa, "PRAGMA busy_timeout=5000;", .{}) catch {};
        // WAL keeps the database one file plus its `-wal`; a failure here
        // (a read-only folder, say) is worth reporting, not ignoring.
        configure(&self) catch {
            self.db.deinit();
            return error.Sqlite;
        };
        return self;
    }

    /// The connection's modes. A failure leaves the message in `errText`.
    ///
    /// The pragmas that answer with a row (setting the journal mode does, and
    /// so do `mmap_size` and `journal_size_limit`) are read through `one`:
    /// the high-level API treats a row as data, not as something to ignore.
    fn configure(self: *Store) Error!void {
        _ = try self.one(void, self.gpa, "PRAGMA journal_mode=WAL;", .{});
        try self.exec("PRAGMA foreign_keys=ON;");
        try self.exec("PRAGMA synchronous=NORMAL;");
        // A library is small — a few hundred rows around a few hundred
        // kilobytes — so a big page cache only buys resident memory. One
        // megabyte, no memory-mapped pages, and temp tables on disk: the
        // expensive scans in this app (a migration's VACUUM) are the ones
        // that would otherwise double the process's footprint.
        _ = self.one(void, self.gpa, "PRAGMA cache_size=-1024;", .{}) catch {};
        _ = self.one(void, self.gpa, "PRAGMA mmap_size=0;", .{}) catch {};
        self.exec("PRAGMA temp_store=FILE;") catch {};
        _ = self.one(void, self.gpa, "PRAGMA journal_size_limit=1048576;", .{}) catch {};
    }

    /// Closes the connection, folding the write-ahead log back into the
    /// database first. Without that checkpoint a running app's `.db` file can
    /// hold none of its tables — copying it, which the product calls a full
    /// backup, would produce an empty file. A checkpoint that fails is not
    /// worth blocking the close on; the rows are still in the log.
    pub fn close(self: *Store) void {
        self.checkpoint();
        self.db.deinit();
        self.db = undefined;
    }

    /// `PRAGMA wal_checkpoint(TRUNCATE)` (and the query planner's `optimize`).
    /// Errors are dropped: this also runs from `close`, where there is no
    /// caller left to tell.
    pub fn checkpoint(self: *Store) void {
        const Done = struct { busy: i64, log: i64, checkpointed: i64 };
        _ = self.one(Done, self.gpa, "PRAGMA wal_checkpoint(TRUNCATE);", .{}) catch return;
        _ = self.one(void, self.gpa, "PRAGMA optimize;", .{}) catch {};
    }

    /// The sqlite version string (`3.48.0`, from zig-sqlite's pin), for the
    /// About line and for the tests that record what the engine supports.
    pub fn version(_: *const Store) []const u8 {
        return std.mem.span(sqlite.c.sqlite3_libversion());
    }

    pub fn errText(self: *const Store) []const u8 {
        return self.err_buf[0..self.err_len];
    }

    /// Records a failure the library did not produce itself (`NotFound`, a
    /// cycle the database refused).
    pub fn setErrText(self: *Store, msg: []const u8) void {
        self.setErr(msg, "");
    }

    /// Runs SQL that returns no rows (DDL, BEGIN/COMMIT, VACUUM). More than
    /// one statement is fine; a runtime slice is copied so sqlite sees the
    /// terminator it walks with.
    pub fn exec(self: *Store, sql: []const u8) Error!void {
        const z = self.gpa.dupeSentinel(u8, sql, 0) catch return error.OutOfMemory;
        defer self.gpa.free(z);
        var diags = sqlite.Diagnostics{};
        self.db.execMulti(z, .{ .diags = &diags }) catch |e| return self.fail(&diags, e, sql);
    }

    /// Runs one statement with `values` bound in marker order.
    pub fn run(self: *Store, sql: []const u8, values: anytype) Error!void {
        var diags = sqlite.Diagnostics{};
        self.db.execDynamic(sql, .{ .diags = &diags }, values) catch |e| return self.fail(&diags, e, sql);
    }

    /// One row read into `T`, or null when the query returns none. Text and
    /// blobs in `T` are allocated from `gpa`; pass the document's arena when
    /// the row is part of a loaded project.
    pub fn one(self: *Store, comptime T: type, gpa: Allocator, sql: []const u8, values: anytype) Error!?T {
        var diags = sqlite.Diagnostics{};
        return self.db.oneDynamicAlloc(T, gpa, sql, .{ .diags = &diags }, values) catch |e| return self.fail(&diags, e, sql);
    }

    /// One row, allocated from the store's own allocator: the shape most
    /// callers (and tests) want.
    pub fn value(self: *Store, comptime T: type, sql: []const u8, values: anytype) Error!?T {
        return self.one(T, self.gpa, sql, values);
    }

    /// `SELECT count(*)`-shaped: the single number, 0 when there is no row.
    pub fn count(self: *Store, sql: []const u8, values: anytype) Error!i64 {
        return (try self.one(i64, self.gpa, sql, values)) orelse 0;
    }

    /// Rows of `T`: `while (try rows.next()) |row|`. The statement is
    /// finalized by `deinit`, which the caller must reach.
    pub fn rows(self: *Store, comptime T: type, gpa: Allocator, sql: []const u8, values: anytype) Error!Rows(T) {
        var diags = sqlite.Diagnostics{};
        var stmt = self.db.prepareDynamicWithDiags(sql, .{ .diags = &diags }) catch |e| return self.fail(&diags, e, sql);
        const it = stmt.iteratorAlloc(T, gpa, values) catch |e| {
            stmt.deinit();
            return self.fail(&diags, e, sql);
        };
        return .{ .store = self, .stmt = stmt, .it = it, .gpa = gpa, .sql = sql };
    }

    pub fn lastInsertId(self: *Store) i64 {
        return self.db.getLastInsertRowID();
    }

    /// Rows changed by the last `INSERT`/`UPDATE`/`DELETE`.
    pub fn changes(self: *Store) i64 {
        return @intCast(self.db.rowsAffected());
    }

    pub fn begin(self: *Store) Error!void {
        try self.exec("BEGIN;");
    }

    pub fn commit(self: *Store) Error!void {
        try self.exec("COMMIT;");
    }

    pub fn rollback(self: *Store) void {
        self.exec("ROLLBACK;") catch {};
    }

    fn setErr(self: *Store, msg: []const u8, sql: []const u8) void {
        var out: []u8 = &self.err_buf;
        var i: usize = 0;
        const head = msg[0..@min(msg.len, 300)];
        @memcpy(out[i..][0..head.len], head);
        i += head.len;
        if (sql.len > 0 and i + 8 < out.len) {
            const tail = sql[0..@min(sql.len, 120)];
            const pre = ": SQL [";
            @memcpy(out[i..][0..pre.len], pre);
            i += pre.len;
            @memcpy(out[i..][0..tail.len], tail);
            i += tail.len;
            out[i] = ']';
            i += 1;
        }
        self.err_len = i;
    }

    fn fail(self: *Store, diags: *const sqlite.Diagnostics, e: anyerror, sql: []const u8) Error {
        if (diags.err) |d| {
            self.setErr(d.message, sql);
        } else {
            self.setErr(@errorName(e), sql);
        }
        return error.Sqlite;
    }
};

/// One result set, read one row at a time. Keep it in a `defer`: its own
/// `deinit` is what finalizes the statement.
pub fn Rows(comptime T: type) type {
    return struct {
        const Self = @This();

        store: *Store,
        stmt: sqlite.DynamicStatement,
        it: sqlite.Iterator(T),
        gpa: Allocator,
        sql: []const u8,
        done: bool = false,
        closed: bool = false,

        /// The next row, or null at the end. Strings in it belong to the
        /// caller: the document's arena in the readers, `gpa` elsewhere.
        pub fn next(self: *Self) Error!?T {
            if (self.done) return null;
            var diags = sqlite.Diagnostics{};
            const row = self.it.nextAlloc(self.gpa, .{ .diags = &diags }) catch |e| return self.store.fail(&diags, e, self.sql);
            if (row == null) self.done = true;
            return row;
        }

        pub fn deinit(self: *Self) void {
            if (self.closed) return;
            self.closed = true;
            self.stmt.deinit();
        }
    };
}

/// The same IO the app's own file work uses: a test's when testing, the
/// process's single-threaded one otherwise. Only the folder creation below
/// needs it; sqlite does its own file IO.
fn defaultIo() std.Io {
    if (comptime builtin.is_test) return std.testing.io;
    return std.Io.Threaded.global_single_threaded.io();
}

/// Best effort: a library may be opened in a folder that does not exist yet
/// (`%LOCALAPPDATA%\ProjDesk` on the first run). Each level is created in
/// turn; a real failure is left for sqlite to report in its own words.
fn makeParentDir(path: []const u8) void {
    const dir = std.Io.Dir.path.dirname(path) orelse return;
    std.Io.Dir.cwd().createDirPath(defaultIo(), dir) catch {};
}

test "store: open sets WAL, foreign keys and reads the version" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(io, &buf);
    const path = try std.fmt.allocPrint(gpa, "{s}/t.db", .{buf[0..n]});
    defer gpa.free(path);

    var s = try Store.open(gpa, path);
    defer s.close();
    try std.testing.expect(std.mem.startsWith(u8, s.version(), "3."));
    // The modes the app opens with, read back through the same connection.
    try std.testing.expectEqual(@as(i64, 5000), try s.count("PRAGMA busy_timeout;", .{}));
    try s.exec("CREATE TABLE IF NOT EXISTS t(a TEXT);");
    // The table-valued pragma takes its names as bound parameters: the
    // migration's column probe does not have to quote them into SQL.
    try std.testing.expectEqual(@as(i64, 1), try s.count("SELECT count(*) FROM pragma_table_info(?1) WHERE name=?2;", .{ "t", "a" }));
    // One call, several statements: this is the shape the schema's DDL takes.
    try s.exec("CREATE TABLE IF NOT EXISTS u(a TEXT); INSERT INTO u(a) VALUES('x');");
    try std.testing.expectEqual(@as(i64, 1), try s.count("SELECT count(*) FROM u;", .{}));
    try s.run("INSERT INTO t(a) VALUES(?1);", .{"值 with 空格"});
    try std.testing.expectEqual(@as(i64, 1), s.changes());
    {
        const mode = (try s.one([]u8, gpa, "PRAGMA journal_mode;", .{})).?;
        defer gpa.free(mode);
        try std.testing.expectEqualStrings("wal", mode);
    }
    {
        const got = (try s.one([]u8, gpa, "SELECT a FROM t;", .{})).?;
        defer gpa.free(got);
        try std.testing.expectEqualStrings("值 with 空格", got);
    }
    // A bad statement keeps a message with the SQL in it.
    const bad = s.one([]u8, gpa, "SELECT * FROM nope;", .{});
    try std.testing.expectError(error.Sqlite, bad);
    try std.testing.expect(std.mem.indexOf(u8, s.errText(), "nope") != null);
}
