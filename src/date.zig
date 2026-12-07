const std = @import("std");
const epoch = std.time.epoch;

// Calendar days since 1970-01-01. Dates and current-hour highlights use UTC.
pub const last_day = 2932896; // 9999-12-31

pub const Current = struct {
    day: u32,
    hour: u8,
    minute: u8 = 0,
};

pub fn current(io: std.Io) !Current {
    const seconds = std.Io.Timestamp.now(io, .real).toSeconds();
    const day = @divFloor(seconds, 86400);

    if (day < 0 or day > last_day) return error.InvalidDate;

    return .{
        .day = @intCast(day),
        .hour = @intCast(@divFloor(@mod(seconds, 86400), 3600)),
        .minute = @intCast(@divFloor(@mod(seconds, 3600), 60)),
    };
}

pub fn today(io: std.Io) !u32 {
    return (try current(io)).day;
}

pub fn parse(value: []const u8) !u32 {
    if (value.len != 10) return error.InvalidDateLength;
    if (value[4] != '-' or value[7] != '-') return error.InvalidDateFormat;

    for (value, 0..) |c, i| {
        if (i != 4 and i != 7 and !std.ascii.isDigit(c))
            return error.InvalidDate;
    }

    const year = std.fmt.parseInt(u16, value[0..4], 10) catch return error.InvalidDate;
    const month = std.fmt.parseInt(u16, value[5..7], 10) catch return error.InvalidDate;
    const day = std.fmt.parseInt(u16, value[8..10], 10) catch return error.InvalidDate;

    if (year < 1970 or year > 9999) return error.InvalidDate;
    if (month < 1 or month > 12) return error.InvalidDate;

    const daysInMonth = epoch.getDaysInMonth(year, @fromBackingInt(@as(u4, @intCast(month))));
    if (day < 1 or day > daysInMonth) return error.InvalidDate;

    var result: u32 = day - 1;
    for (1970..year) |y| result += epoch.getDaysInYear(@intCast(y));
    for (1..month) |m| result += epoch.getDaysInMonth(year, @fromBackingInt(@as(u4, @intCast(m))));

    return result;
}

pub fn text(day: u32) [10]u8 {
    std.debug.assert(day <= last_day);

    const yd = (epoch.EpochDay{ .day = day }).calculateYearDay();
    const md = yd.calculateMonthDay();

    var buffer: [10]u8 = undefined;

    _ = std.fmt.bufPrint(
        &buffer,
        "{d:0>4}-{d:0>2}-{d:0>2}",
        .{ yd.year, md.month.numeric(), @as(u8, md.day_index) + 1 },
    ) catch unreachable;

    return buffer;
}

pub fn weekday(day: u32) []const u8 {
    std.debug.assert(day <= last_day);

    const names = [_][]const u8{
        "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat",
    };

    // Day zero, 1970-01-01 was Thursday.
    return names[(day + 4) % 7];
}

test "weekday follow the epoch and leap-day arithmetic" {
    try std.testing.expectEqualStrings("Thu", weekday(0));
    try std.testing.expectEqualStrings("Sun", weekday(3));
    try std.testing.expectEqualStrings(
        "Sun",
        weekday(try parse("2026-12-06")),
    );
}

test "calendar arithmetic crosses leap, month and year boundaries" {
    const leap = try parse("2024-02-28");
    try std.testing.expectEqualStrings("2024-02-29", &text(leap + 1));
    try std.testing.expectEqualStrings("2024-03-01", &text(leap + 2));
    try std.testing.expectEqualStrings("2027-01-01", &text(try parse("2026-12-31") + 1));
    try std.testing.expectEqual(last_day, try parse("9999-12-31"));
    try std.testing.expectError(error.InvalidDate, parse("2023-02-29"));
    try std.testing.expectError(error.InvalidDate, parse("2024-13-01"));
}
