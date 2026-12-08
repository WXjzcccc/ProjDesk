//! The data model on its own: date arithmetic, the tree helpers and the
//! labels. No database here — `src/tests/src/data/store.zig` covers the SQL around them.
const std = @import("std");
const model = @import("../data/model.zig");

test "date: parse, format and epoch round trip" {
    const d = model.Date.parse("2026-12-03").?;
    try std.testing.expectEqual(@as(i32, 2026), d.year);
    try std.testing.expectEqual(@as(u8, 12), d.month);
    var buf: [10]u8 = undefined;
    try std.testing.expectEqualStrings("2026-12-03", d.format(&buf));
    try std.testing.expect(model.Date.parse("2026-13-01") == null);
    try std.testing.expect(model.Date.parse("2026-02-30") == null);
    try std.testing.expect(model.Date.parse("") == null);
    try std.testing.expect(model.Date.parse("2026/12/03") == null);
    try std.testing.expectEqual(@as(i64, 0), (model.Date{ .year = 1970, .month = 1, .day = 1 }).epochDay());
    try std.testing.expectEqual(@as(i64, 20790), d.epochDay());
    for ([_]i64{ -100000, -1, 0, 1, 20711, 2932896 }) |days| {
        try std.testing.expectEqual(days, model.Date.fromEpochDay(days).epochDay());
    }
    try std.testing.expectEqual(@as(u8, 29), model.daysInMonth(2024, 2));
    try std.testing.expectEqual(@as(u8, 28), model.daysInMonth(2026, 2));
}

test "date: week starts on Monday, compare and overdue" {
    // 2026-12-03 is a Thursday.
    const thu = model.Date.parse("2026-12-03").?;
    try std.testing.expectEqual(@as(u8, 3), thu.weekday());
    var buf: [10]u8 = undefined;
    try std.testing.expectEqualStrings("2026-11-30", thu.startOfWeek().format(&buf));
    try std.testing.expectEqualStrings("2026-12-07", thu.startOfWeek().addDays(7).format(&buf));
    try std.testing.expectEqual(model.Date.Order.lt, model.Date.compare(thu, thu.addDays(1)));
    try std.testing.expectEqual(model.Date.Order.gt, model.Date.compare(thu, thu.addDays(-1)));
    try std.testing.expectEqual(@as(i32, 7), model.Date.daysUntil(thu, thu.addDays(7)));
}

test "model: tree order and descendants" {
    const gpa = std.testing.allocator;
    var doc = model.ProjectDoc.init(gpa);
    defer doc.deinit();
    const a = doc.allocator();
    try doc.nodes.append(a, .{ .id = 1, .title = "根", .kind = .milestone, .ord = 0 });
    try doc.nodes.append(a, .{ .id = 2, .title = "子", .parent_id = 1, .ord = 0 });
    try doc.nodes.append(a, .{ .id = 3, .title = "孙", .parent_id = 2, .ord = 0 });
    try doc.nodes.append(a, .{ .id = 4, .title = "另一根", .ord = 1 });

    var order = try doc.treeOrder(gpa, true);
    defer order.deinit(gpa);
    try std.testing.expectEqualSlices(i64, &.{ 1, 2, 3, 4 }, order.items);

    try std.testing.expect(doc.isDescendant(3, 1));
    try std.testing.expect(!doc.isDescendant(1, 3));
    try std.testing.expect(!doc.isDescendant(1, 1));
    try std.testing.expect(doc.canReparent(1, 3) == false);
    try std.testing.expect(doc.canReparent(3, 4));

    // Collapsing 2 hides 3.
    doc.node(2).?.collapsed = true;
    var collapsed = try doc.treeOrder(gpa, true);
    defer collapsed.deinit(gpa);
    try std.testing.expectEqualSlices(i64, &.{ 1, 2, 4 }, collapsed.items);

    try std.testing.expectEqual(@as(i32, 2), doc.nextOrd(null));

    const n = doc.node(2).?.*;
    try std.testing.expect(doc.isOverdue(.{ .due_at = "2026-12-01" }, model.Date.parse("2026-12-03").?));
    try std.testing.expect(!doc.isOverdue(n, model.Date.parse("2026-12-03").?));
}

test "model: kind labels round trip" {
    for ([_]model.Kind{ .milestone, .group, .task }) |k| {
        try std.testing.expectEqual(k, model.Kind.parse(k.label()));
    }
    try std.testing.expectEqualStrings("里程碑", model.Kind.milestone.label());
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("1.2 KB", model.formatSize(&buf, 1229));
    try std.testing.expectEqualStrings("512 B", model.formatSize(&buf, 512));
}

// ------------------------------------------------- audit regressions

test "date: a year below 1 does not parse, so format cannot clamp it" {
    try std.testing.expect(model.Date.parse("-026-01-01") == null);
    try std.testing.expect(model.Date.parse("0000-01-01") == null);
    try std.testing.expect(model.Date.parse("0001-01-01") != null);
    try std.testing.expect(model.Date.parse("9999-12-31") != null);
}
