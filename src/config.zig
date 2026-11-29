const std = @import("std");
const Io = std.Io;

const Key = enum {
    schedule_file,
    start_hour,
    end_hour,
    separator,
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

    var values: [4]?[]const u8 = @splat(null);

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

        const start = try hour(values[1], 4);
        const end = try hour(values[2], 21);
        if (start > end) return error.InvalidHours;

        config.separator = std.meta.stringToEnum(Separator, values[3] orelse "dotted") orelse return error.InvalidSeparator;
        config.schedule_file = try expand(allocator, values[0] orelse "schedule.json", home);
        config.start_hour = start;
        config.end_hour = end;

    }

    return config;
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
