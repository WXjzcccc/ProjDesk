//! The calendar: a day with no clock and no zone, the arithmetic the timeline
//! and the overdue check need, and the machine's own "today".
//!
//! Split out of `src/data/model.zig` (which re-exports all of it) so both files stay
//! under the 600-line ceiling.
const std = @import("std");

/// A calendar day, no clock, no zone: dates are `YYYY-MM-DD` text in the
/// database and this is what reads them.
pub const Date = struct {
    year: i32,
    month: u8,
    day: u8,

    pub const Order = enum { lt, eq, gt };

    pub const empty: Date = .{ .year = 0, .month = 0, .day = 0 };

    /// Strict `YYYY-MM-DD`; anything else (including "") is `null`. The year
    /// runs 1…9999: a leading `-` would parse as a negative year and then be
    /// clamped to `0000` by `format`, so the two would not round trip.
    pub fn parse(s: []const u8) ?Date {
        if (s.len != 10 or s[4] != '-' or s[7] != '-') return null;
        for ([_]usize{ 0, 1, 2, 3, 5, 6, 8, 9 }) |i| {
            if (!std.ascii.isDigit(s[i])) return null;
        }
        const y = std.fmt.parseInt(i32, s[0..4], 10) catch return null;
        if (y < 1) return null;
        const m = std.fmt.parseInt(u8, s[5..7], 10) catch return null;
        const d = std.fmt.parseInt(u8, s[8..10], 10) catch return null;
        if (m < 1 or m > 12) return null;
        if (d < 1 or d > daysInMonth(y, m)) return null;
        return .{ .year = y, .month = m, .day = d };
    }

    /// Writes `YYYY-MM-DD` into `buf`, which must hold at least 10 bytes.
    /// Digits are written by hand: `{d:04}` on a signed year emits a `+` in
    /// Zig 0.17's formatter.
    pub fn format(d: Date, buf: []u8) []const u8 {
        if (buf.len < 10) return buf[0..0];
        writeYear(buf[0..4], d.year);
        buf[4] = '-';
        buf[5] = '0' + d.month / 10;
        buf[6] = '0' + d.month % 10;
        buf[7] = '-';
        buf[8] = '0' + d.day / 10;
        buf[9] = '0' + d.day % 10;
        return buf[0..10];
    }

    /// Days since 1970-01-01 (Howard Hinnant's civil calendar).
    pub fn epochDay(d: Date) i64 {
        const y: i64 = d.year - @as(i64, if (d.month <= 2) 1 else 0);
        const era = @divFloor(y, 400);
        const yoe = y - era * 400;
        const mp: i64 = @as(i64, d.month) + (if (d.month > 2) @as(i64, -3) else 9);
        const doy = @divFloor(153 * mp + 2, 5) + @as(i64, d.day) - 1;
        const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
        return era * 146097 + doe - 719468;
    }

    pub fn fromEpochDay(days: i64) Date {
        const z = days + 719468;
        const era = @divFloor(z, 146097);
        const doe = z - era * 146097;
        const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
        const y = yoe + era * 400;
        const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
        const mp = @divFloor(5 * doy + 2, 153);
        const d = doy - @divFloor(153 * mp + 2, 5) + 1;
        const m = mp + (if (mp < 10) @as(i64, 3) else -9);
        return .{
            .year = @intCast(y + @as(i64, if (m <= 2) 1 else 0)),
            .month = @intCast(m),
            .day = @intCast(d),
        };
    }

    pub fn compare(a: Date, b: Date) Order {
        if (a.epochDay() < b.epochDay()) return .lt;
        if (a.epochDay() > b.epochDay()) return .gt;
        return .eq;
    }

    pub fn addDays(d: Date, n: i32) Date {
        return fromEpochDay(d.epochDay() + n);
    }

    /// Monday is 0, Sunday 6.
    pub fn weekday(d: Date) u8 {
        return @intCast(@mod(d.epochDay() + 3, 7));
    }

    /// The Monday of the week the day falls in.
    pub fn startOfWeek(d: Date) Date {
        return d.addDays(-@as(i32, d.weekday()));
    }

    pub fn startOfMonth(d: Date) Date {
        return .{ .year = d.year, .month = d.month, .day = 1 };
    }

    /// The month after `d`'s, on the 1st.
    pub fn nextMonth(d: Date) Date {
        if (d.month == 12) return .{ .year = d.year + 1, .month = 1, .day = 1 };
        return .{ .year = d.year, .month = d.month + 1, .day = 1 };
    }

    pub fn daysUntil(from: Date, to: Date) i32 {
        return @intCast(to.epochDay() - from.epochDay());
    }
};

/// `YYYY-MM-DD HH:MM` in local time, from a POSIX time: a file's own
/// modification time, shown whole so the year is never a guess.
pub fn formatStampLocal(buf: []u8, seconds: i64, io: std.Io) []const u8 {
    if (buf.len < 16) return buf[0..0];
    const local = seconds + localShiftSeconds(io);
    const day = Date.fromEpochDay(@divFloor(local, 86400));
    const tod: u32 = @intCast(@mod(local, 86400));
    const date = day.format(buf[0..10]);
    if (date.len != 10) return buf[0..0];
    buf[10] = ' ';
    buf[11] = '0' + @as(u8, @intCast(tod / 36000));
    buf[12] = '0' + @as(u8, @intCast((tod / 3600) % 10));
    buf[13] = ':';
    buf[14] = '0' + @as(u8, @intCast((tod / 600) % 6));
    buf[15] = '0' + @as(u8, @intCast((tod / 60) % 10));
    return buf[0..16];
}

/// `YYYY-MM-DD HH-MM-SS` in local time: the name a pasted screenshot takes.
/// A colon is not a character Windows lets a file have, so the clock's own
/// separators are dashes here.
pub fn stampForName(buf: []u8, io: std.Io) []const u8 {
    if (buf.len < 19) return buf[0..0];
    var day: Date = undefined;
    var second: i64 = 0;
    if (@import("builtin").os.tag == .windows) {
        var st: SystemTime = undefined;
        GetLocalTime(&st);
        if (st.year == 0) return buf[0..0];
        day = .{ .year = @intCast(st.year), .month = @intCast(@min(st.month, 12)), .day = @intCast(@max(st.day, 1)) };
        second = @as(i64, @min(st.hour, 23)) * 3600 + @as(i64, @min(st.minute, 59)) * 60 + @as(i64, @min(st.second, 59));
    } else {
        const ts = std.Io.Timestamp.now(io, .real);
        const local = @as(i64, @intCast(@divFloor(ts.nanoseconds, std.time.ns_per_s))) + localShiftSeconds(io);
        day = Date.fromEpochDay(@divFloor(local, 86400));
        second = @mod(local, 86400);
    }
    const date = day.format(buf[0..10]);
    if (date.len != 10) return buf[0..0];
    const tod: u32 = @intCast(@mod(second, 86400));
    buf[10] = ' ';
    buf[11] = '0' + @as(u8, @intCast(tod / 36000));
    buf[12] = '0' + @as(u8, @intCast((tod / 3600) % 10));
    buf[13] = '-';
    buf[14] = '0' + @as(u8, @intCast((tod / 600) % 6));
    buf[15] = '0' + @as(u8, @intCast((tod / 60) % 10));
    buf[16] = '-';
    buf[17] = '0' + @as(u8, @intCast((tod % 60) / 10));
    buf[18] = '0' + @as(u8, @intCast(tod % 10));
    return buf[0..19];
}

/// How far local time is ahead of UTC, in seconds (eight hours in UTC+8).
/// Windows reads it from the same call `today` uses, so a file's clock and
/// the day it is judged against agree.
pub fn localShiftSeconds(io: std.Io) i64 {
    if (@import("builtin").os.tag == .windows) {
        const st = localTime();
        if (st.year > 0) return @as(i64, st.hour) * 3600 + @as(i64, st.minute) * 60 + @as(i64, st.second) - utcSecondsOfDay(io);
    }
    return 0;
}

fn utcSecondsOfDay(io: std.Io) i64 {
    const ts = std.Io.Timestamp.now(io, .real);
    const secs: i64 = @intCast(@divFloor(ts.nanoseconds, std.time.ns_per_s));
    return @mod(secs, 86400);
}

/// The machine's clock in local time, or a zeroed one off Windows.
fn localTime() SystemTime {
    var st: SystemTime = .{ .year = 0, .month = 0, .day_of_week = 0, .day = 0, .hour = 0, .minute = 0, .second = 0, .milliseconds = 0 };
    if (@import("builtin").os.tag == .windows) GetLocalTime(&st);
    return st;
}

/// `YYYY-MM-DD HH:MM` in local time: what `created_at`/`updated_at` hold.
pub fn nowStamp(buf: []u8, io: std.Io) []const u8 {
    if (buf.len < 16) return buf[0..0];
    var day = today(io);
    var hour: u8 = 0;
    var minute: u8 = 0;
    if (@import("builtin").os.tag == .windows) {
        var st: SystemTime = undefined;
        GetLocalTime(&st);
        if (st.year > 0) {
            day = .{ .year = @intCast(st.year), .month = @intCast(@min(st.month, 12)), .day = @intCast(@max(st.day, 1)) };
            hour = @intCast(@min(st.hour, 23));
            minute = @intCast(@min(st.minute, 59));
        }
    }
    const date = day.format(buf[0..10]);
    if (date.len != 10) return buf[0..0];
    buf[10] = ' ';
    buf[11] = '0' + hour / 10;
    buf[12] = '0' + hour % 10;
    buf[13] = ':';
    buf[14] = '0' + minute / 10;
    buf[15] = '0' + minute % 10;
    return buf[0..16];
}

fn writeYear(out: []u8, year: i32) void {
    var y: u32 = @intCast(@min(@max(year, 0), 9999));
    var i: usize = 4;
    while (i > 0) {
        i -= 1;
        out[i] = '0' + @as(u8, @intCast(y % 10));
        y /= 10;
    }
}

pub fn daysInMonth(year: i32, month: u8) u8 {
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if (isLeapYear(year)) 29 else 28,
        else => 0,
    };
}

pub fn isLeapYear(year: i32) bool {
    return (@mod(year, 4) == 0 and @mod(year, 100) != 0) or @mod(year, 400) == 0;
}

const SystemTime = extern struct {
    year: u16,
    month: u16,
    day_of_week: u16,
    day: u16,
    hour: u16,
    minute: u16,
    second: u16,
    milliseconds: u16,
};

extern "kernel32" fn GetLocalTime(out: *SystemTime) callconv(.winapi) void;

/// Today, in the machine's local time
/// date would be a day behind for eight hours every morning in UTC+8), the
/// epoch clock elsewhere.
pub fn today(io: std.Io) Date {
    if (@import("builtin").os.tag == .windows) {
        var st: SystemTime = undefined;
        GetLocalTime(&st);
        if (st.year > 0) return .{
            .year = @intCast(st.year),
            .month = @intCast(@min(st.month, 12)),
            .day = @intCast(@max(st.day, 1)),
        };
    }
    const ts = std.Io.Timestamp.now(io, .real);
    const secs: i64 = @intCast(@divFloor(ts.nanoseconds, std.time.ns_per_s));
    return Date.fromEpochDay(@divFloor(secs, 86400));
}

/// How a byte count reads in a file list (`1.2 MB`).
pub fn formatSize(buf: []u8, bytes: i64) []const u8 {
    const n: f64 = @floatFromInt(@max(bytes, 0));
    if (n < 1024) return std.fmt.bufPrint(buf, "{d} B", .{bytes}) catch buf[0..0];
    if (n < 1024 * 1024) return std.fmt.bufPrint(buf, "{d:.1} KB", .{n / 1024}) catch buf[0..0];
    return std.fmt.bufPrint(buf, "{d:.1} MB", .{n / (1024 * 1024)}) catch buf[0..0];
}
