const std = @import("std");
const Io = std.Io;
const term = @import("term.zig");
const Type = @import("schedule.zig").Type;

const Key = enum {
    schedule_file,
    start_hour,
    end_hour,
    separator,
    color_work,
    color_personal,
    color_health,
    color_rest,
};

pub const Separator = enum {
    dotted,
    solid,

    pub fn glyph(self: Separator) []const u8 {
        return if (self == .dotted) "┊" else "│";
    }
};

pub const Config = struct {
    schedule_file: []const u8 = "",
    start_hour: usize = 4,
    end_hour: usize = 21,
    separator: Separator = .dotted,
    colors: [4]term.Color = .{ .white, .cyan, .green, .blue },

    pub fn color(self: *const Config, kind: []const u8) term.Color {
        const known = std.meta.stringToEnum(Type, kind) orelse .work;
        return self.colors[@backingInt(known)];
    }
};

pub fn load(allocator: std.mem.Allocator, io: Io, home: ?[]const u8) !Config {
    if (home) |dir| {
        const path = try std.fs.path.join(allocator, &.{ dir, ".qmrc" });
        defer allocator.free(path);
        if (try read(allocator, io, path)) |bytes| {
            defer allocator.free(bytes);
            return parse(allocator, bytes, home);
        }
    }
    // TODO again feels sub-optimal
    return .{ .schedule_file = try allocator.dupe(u8, "schedule.json") };
}

fn parse(allocator: std.mem.Allocator, bytes: []const u8, home: ?[]const u8) !Config {
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    var config: Config = .{};

    var values: [8]?[]const u8 = @splat(null);

    while (lines.next()) |line| {
        const comment = std.mem.indexOfScalar(u8, line, '#') orelse line.len;
        const content = std.mem.trim(u8, line[0..comment], " \t\r");

        if (content.len == 0) continue;

        const equals = std.mem.indexOfScalar(u8, content, '=') orelse return error.InvalidConfig;
        const key = std.mem.trim(u8, content[0..equals], " \t");
        const value = std.mem.trim(u8, content[equals + 1 ..], " \t");

        if (value.len == 0 or std.mem.indexOfScalar(u8, value, 0) != null) {
            return error.InvalidConfig;
        }

        const field = std.meta.stringToEnum(Key, key) orelse return error.UnknownConfigKey;
        const index = @backingInt(field);

        if (values[index] != null) return error.DuplicateConfigKey;
        values[index] = value;
    }

    config.start_hour = try hour(values[1], 4);
    config.end_hour = try hour(values[2], 21);
    if (config.start_hour > config.end_hour) return error.InvalidHours;
    config.separator = std.meta.stringToEnum(Separator, values[3] orelse "dotted") orelse return error.InvalidSeparator;
    for (values[4..], &config.colors) |value, *color| {
        if (value) |text| {
            color.* = std.meta.stringToEnum(term.Color, text) orelse return error.InvalidColor;
        }
    }
    config.schedule_file = try expand(allocator, values[0] orelse "schedule.json", home);
    return config;
}

test "colors default independently and accept only the sixteen terminal colors" {
    const allocator = std.testing.allocator;
    const defaults = try parse(allocator, "# empty config\n", null);
    defer allocator.free(defaults.schedule_file);
    try std.testing.expectEqualStrings("schedule.json", defaults.schedule_file);
    try std.testing.expectEqual(term.Color.white, defaults.color("work"));
    try std.testing.expectEqual(term.Color.cyan, defaults.color("personal"));
    try std.testing.expectEqual(term.Color.green, defaults.color("health"));
    try std.testing.expectEqual(term.Color.blue, defaults.color("rest"));
    try std.testing.expectEqual(defaults.color("work"), defaults.color("legacy"));

    for (std.meta.tags(term.Color)) |color| {
        var buffer: [256]u8 = undefined;
        const text = try std.fmt.bufPrint(
            &buffer,
            "color_work = {s} # comment\n" ++
                "color_personal = bright_magenta\ncolor_health = red\ncolor_rest = yellow\n",
            .{@tagName(color)},
        );
        const config = try parse(allocator, text, null);
        defer allocator.free(config.schedule_file);
        try std.testing.expectEqual(color, config.color("work"));
        try std.testing.expectEqual(term.Color.bright_magenta, config.color("personal"));
        try std.testing.expectEqual(term.Color.red, config.color("health"));
        try std.testing.expectEqual(term.Color.yellow, config.color("rest"));
    }
    for ([_][]const u8{ "orange", "16", "rgb(255,255,255)", "38;5;100", "\x1b[31m" }) |invalid| {
        var buffer: [128]u8 = undefined;
        const text = try std.fmt.bufPrint(&buffer, "color_work = {s}\n", .{invalid});
        try std.testing.expectError(error.InvalidColor, parse(allocator, text, null));
    }
    try std.testing.expectError(error.DuplicateConfigKey, parse(allocator, "color_rest = red\ncolor_rest = blue\n", null));
}

test "config fields are validated after all lines and paths expand once" {
    const config = try parse(
        std.testing.allocator,
        "start_hour = 22\nend_hour = 23\nschedule_file = ~/plan.json\ncolor_work = green\n",
        "/home/test",
    );
    defer std.testing.allocator.free(config.schedule_file);
    try std.testing.expectEqualStrings("/home/test/plan.json", config.schedule_file);
    try std.testing.expectEqual(@as(usize, 22), config.start_hour);
    try std.testing.expectError(error.InvalidHours, parse(std.testing.allocator, "start_hour = 22\nend_hour = 21", null));
}

fn read(allocator: std.mem.Allocator, io: Io, path: []const u8) !?[]u8 {
    const dir = Io.Dir.cwd();
    return dir.readFileAlloc(io, path, allocator, .limited(16 * 1024)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
}

fn hour(value: ?[]const u8, default: usize) !usize {
    const text = value orelse return default;
    const result = std.fmt.parseInt(usize, text, 10) catch return error.InvalidHours;
    if (result > 23) return error.InvalidHours;
    return result;
}

fn expand(allocator: std.mem.Allocator, path: []const u8, home: ?[]const u8) ![]u8 {
    for ([_][]const u8{ "$HOME/", "${HOME}/", "~/" }) |prefix| {
        if (std.mem.startsWith(u8, path, prefix)) {
            const dir = home orelse return error.HomeNotSet;
            return std.fs.path.join(allocator, &.{ dir, path[prefix.len..] });
        }
    }
    if (std.mem.indexOfScalar(u8, path, '$') != null or path[0] == '~') return error.InvalidConfig;
    return allocator.dupe(u8, path);
}
