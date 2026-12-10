// Decode terminal input and edit bounded entry text; never mutate the schedule.
const std = @import("std");
const Io = std.Io;
const posix = std.posix;

pub const Key = union(enum) {
    byte: u8,
    up,
    down,
    left,
    right,
    delete,
    ignored,
};

pub const Action = enum {
    none,
    quit,
    move_next,
    move_prev,
    move_start,
    move_end,
    move_up,
    move_down,
    move_left,
    move_right,
    move_top,
    move_bottom,
    mark_g_prefix,
    unmark_g_prefix,
    previous_day,
    next_day,
    today,
    reset,
    view_debug,
    view_task_list,
    cycle_type,
    delete,
    delete_block,
    create_action,
    create_block,
    create_task,
};

pub const Commands = struct {
    count: u32 = 0,
    pending_g: bool = false,

    pub const CountResult = enum { ignored, consumed, overflow };

    pub fn consumeCount(self: *Commands, key: Key) CountResult {
        const byte = switch (key) {
            .byte => |value| value,
            else => return .ignored,
        };
        if (byte < '0' or byte > '9') return .ignored;
        if (byte == '0' and self.count == 0) return .ignored;

        const digit: u32 = byte - '0';
        const count_max: u32 = 65_535;
        if (self.count > (count_max - digit) / 10) {
            self.count = 0;
            self.pending_g = false;
            return .overflow;
        }

        self.count = self.count * 10 + digit;
        self.pending_g = false;
        return .consumed;
    }

    // Application dispatch marks/clears the g prefix and consumes the count
    // after executing the returned action, including failed actions.
    pub fn actionForKey(self: *const Commands, key: Key) Action {
        if (self.pending_g) {
            return switch (key) {
                .byte => |byte| switch (byte) {
                    'g' => .move_top,
                    else => .unmark_g_prefix,
                },
                else => .unmark_g_prefix,
            };
        }

        return switch (key) {
            .left => .move_left,
            .down => .move_down,
            .up => .move_up,
            .right => .move_right,
            .byte => |byte| switch (byte) {
                '\r', '\n' => .create_action,
                's' => .create_block,
                'c' => .create_task,
                'q' => .quit,
                '0' => .move_start,
                '$' => .move_end,
                'w' => .move_next,
                'b' => .move_prev,
                'h' => .move_left,
                'j' => .move_down,
                'k' => .move_up,
                'l' => .move_right,
                'n' => .view_task_list,
                '[' => .previous_day,
                ']' => .next_day,
                'd' => .delete,
                'D' => .delete_block,
                'v' => .view_debug,
                't' => .cycle_type,
                'g' => .mark_g_prefix,
                'G' => .move_bottom,
                0x07 => .today, // Ctrl-G
                0x03 => .reset, // Ctrl-C
                else => .none,
            },
            else => .none,
        };
    }
};

pub const Entry = struct {
    pub const Mode = enum { none, action, block, task };
    pub const Result = enum { none, submit };

    mode: Mode = .none,
    buffer: [256]u8 = undefined,
    length: u16 = 0,
    error_message: []const u8 = "",
    quarters: u32 = 1,

    pub fn begin(self: *Entry, mode: Mode, quarters: u32) void {
        std.debug.assert(mode != .none and quarters > 0);
        self.* = .{ .mode = mode, .quarters = quarters };
    }

    pub fn close(self: *Entry) void {
        self.mode = .none;
        self.length = 0;
        self.error_message = "";
    }

    // Submission leaves the entry intact so the caller can report validation
    // failures without losing text. Only successful submission closes it.
    pub fn handleKey(self: *Entry, key: Key) Result {
        std.debug.assert(self.mode != .none);
        const byte = switch (key) {
            .byte => |value| value,
            else => return .none,
        };

        switch (byte) {
            '\r', '\n' => return .submit,
            0x1b, 0x03 => self.close(),
            8, 127 => {
                if (self.length > 0) self.length -= 1;
                self.error_message = "";
            },
            0x17 => { // Ctrl-W: trailing spaces, then the preceding word.
                while (self.length > 0 and self.buffer[self.length - 1] == ' ')
                    self.length -= 1;
                while (self.length > 0 and self.buffer[self.length - 1] != ' ')
                    self.length -= 1;
                self.error_message = "";
            },
            32...126 => {
                if (self.length == self.buffer.len) {
                    self.error_message = "Name is too long";
                    return .none;
                }
                self.buffer[self.length] = byte;
                self.length += 1;
                self.error_message = "";
            },
            else => {},
        }
        return .none;
    }
};

// Read one key from the supplied terminal/file. Escape sequences are bounded
// to eight bytes, with the existing 50ms timeout for each continuation byte.
pub fn readKey(io: Io, source: Io.File) !?Key {
    const first = try readByte(io, source, false) orelse return null;
    if (first != 0x1b) return .{ .byte = first };

    const second = try readByte(io, source, true) orelse return .{ .byte = 0x1b };
    if (second == 0x11 or second == 0x03) return .{ .byte = second };
    if (second != '[' and second != 'O') return .ignored;

    var sequence: [8]u8 = undefined;
    for (&sequence, 0..) |*byte, index| {
        byte.* = try readByte(io, source, true) orelse return .ignored;
        if (byte.* == 0x11 or byte.* == 0x03)
            return .{ .byte = byte.* };
        if (byte.* >= 0x40 and byte.* <= 0x7e)
            return decodeSequence(sequence[0 .. index + 1]);
    }
    return .ignored;
}

fn decodeSequence(sequence: []const u8) Key {
    if (std.mem.eql(u8, sequence, "3~")) return .delete;
    if (sequence.len != 1) return .ignored;
    return switch (sequence[0]) {
        'A' => .up,
        'B' => .down,
        'C' => .right,
        'D' => .left,
        else => .ignored,
    };
}

fn readByte(io: Io, source: Io.File, timed: bool) !?u8 {
    if (timed) {
        var descriptors = [_]posix.pollfd{.{ .fd = source.handle, .events = posix.POLL.IN, .revents = 0 }};
        if (try posix.poll(&descriptors, 50) == 0) return null;
    }

    var byte: [1]u8 = undefined;
    while (true) {
        const count = source.readStreaming(io, &.{&byte}) catch |err| switch (err) {
            error.EndOfStream => return null,
            else => return err,
        };
        if (count != 0) return byte[0];
    }
}

test "key reader decodes bytes, escapes, bounded sequences and EOF" {
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const cases = [_]struct { bytes: []const u8, key: ?Key }{
        .{ .bytes = "", .key = null },
        .{ .bytes = "q", .key = .{ .byte = 'q' } },
        .{ .bytes = "\x1b", .key = .{ .byte = 0x1b } },
        .{ .bytes = "\x1b[A", .key = .up },
        .{ .bytes = "\x1b[B", .key = .down },
        .{ .bytes = "\x1b[C", .key = .right },
        .{ .bytes = "\x1b[D", .key = .left },
        .{ .bytes = "\x1bOA", .key = .up },
        .{ .bytes = "\x1b[3~", .key = .delete },
        .{ .bytes = "\x1bx", .key = .ignored },
        .{ .bytes = "\x1b[", .key = .ignored },
        .{ .bytes = "\x1b[1;2A", .key = .ignored },
        .{ .bytes = "\x1b[111111111A", .key = .ignored },
        .{ .bytes = "\x1b\x03", .key = .{ .byte = 0x03 } },
        .{ .bytes = "\x1b[\x03", .key = .{ .byte = 0x03 } },
    };
    for (cases) |case| {
        try directory.dir.writeFile(std.testing.io, .{ .sub_path = "keys", .data = case.bytes });
        const source = try directory.dir.openFile(std.testing.io, "keys", .{});
        defer source.close(std.testing.io);
        try std.testing.expectEqualDeep(case.key, try readKey(std.testing.io, source));
    }
}

test "counts preserve zero motion, accept multiple digits and reject overflow" {
    var commands: Commands = .{};
    try std.testing.expectEqual(.ignored, commands.consumeCount(.{ .byte = '0' }));
    try std.testing.expectEqual(.move_start, commands.actionForKey(.{ .byte = '0' }));
    for ("120") |byte|
        try std.testing.expectEqual(.consumed, commands.consumeCount(.{ .byte = byte }));
    try std.testing.expectEqual(@as(u32, 120), commands.count);
    try std.testing.expectEqual(.ignored, commands.consumeCount(.left));
    try std.testing.expectEqual(.move_down, commands.actionForKey(.{ .byte = 'j' }));
    try std.testing.expectEqual(@as(u32, 120), commands.count);

    commands = .{};
    for ("65535") |byte|
        try std.testing.expectEqual(.consumed, commands.consumeCount(.{ .byte = byte }));
    try std.testing.expectEqual(@as(u32, 65_535), commands.count);
    commands.pending_g = true;
    try std.testing.expectEqual(.overflow, commands.consumeCount(.{ .byte = '0' }));
    try std.testing.expectEqual(@as(u32, 0), commands.count);
    try std.testing.expect(!commands.pending_g);
}

test "command mapping and pending g preserve existing bindings" {
    var commands: Commands = .{};
    const cases = [_]struct { key: Key, action: Action }{
        .{ .key = .left, .action = .move_left },
        .{ .key = .down, .action = .move_down },
        .{ .key = .up, .action = .move_up },
        .{ .key = .right, .action = .move_right },
        .{ .key = .{ .byte = '\r' }, .action = .create_action },
        .{ .key = .{ .byte = 's' }, .action = .create_block },
        .{ .key = .{ .byte = 'c' }, .action = .create_task },
        .{ .key = .{ .byte = 't' }, .action = .cycle_type },
        .{ .key = .{ .byte = 'l' }, .action = .view_task_list },
        .{ .key = .{ .byte = 'g' }, .action = .mark_g_prefix },
        .{ .key = .{ .byte = 'G' }, .action = .move_bottom },
        .{ .key = .{ .byte = 'q' }, .action = .quit },
        .{ .key = .{ .byte = 0x03 }, .action = .reset },
        .{ .key = .delete, .action = .none },
        .{ .key = .ignored, .action = .none },
    };
    for (cases) |case|
        try std.testing.expectEqual(case.action, commands.actionForKey(case.key));
    commands.pending_g = true;
    try std.testing.expectEqual(.move_top, commands.actionForKey(.{ .byte = 'g' }));
    try std.testing.expectEqual(.unmark_g_prefix, commands.actionForKey(.{ .byte = 'q' }));
    try std.testing.expectEqual(.unmark_g_prefix, commands.actionForKey(.down));
    try std.testing.expectEqual(.consumed, commands.consumeCount(.{ .byte = '2' }));
    try std.testing.expect(!commands.pending_g);
}

test "entry editing handles deletion, submission, cancellation and ignored keys" {
    var entry: Entry = .{};
    entry.begin(.action, 3);
    for ("first second  ") |byte| _ = entry.handleKey(.{ .byte = byte });
    _ = entry.handleKey(.{ .byte = 0x17 });
    try std.testing.expectEqualStrings("first ", entry.buffer[0..entry.length]);
    _ = entry.handleKey(.{ .byte = 127 });
    _ = entry.handleKey(.{ .byte = 8 });
    try std.testing.expectEqualStrings("firs", entry.buffer[0..entry.length]);
    entry.error_message = "validation failed";
    _ = entry.handleKey(.left);
    _ = entry.handleKey(.{ .byte = 0x01 });
    try std.testing.expectEqualStrings("validation failed", entry.error_message);
    try std.testing.expectEqual(.submit, entry.handleKey(.{ .byte = '\r' }));
    try std.testing.expectEqual(.submit, entry.handleKey(.{ .byte = '\n' }));
    try std.testing.expectEqual(.action, entry.mode);
    try std.testing.expectEqual(@as(u32, 3), entry.quarters);
    try std.testing.expectEqualStrings("firs", entry.buffer[0..entry.length]);

    for ([_]u8{ 0x1b, 0x03 }) |byte| {
        entry.begin(.task, 1);
        _ = entry.handleKey(.{ .byte = 'q' });
        _ = entry.handleKey(.{ .byte = byte });
        try std.testing.expectEqual(.none, entry.mode);
        try std.testing.expectEqual(@as(u16, 0), entry.length);
        try std.testing.expectEqualStrings("", entry.error_message);
    }
    entry.begin(.block, 2);
    _ = entry.handleKey(.{ .byte = 8 });
    _ = entry.handleKey(.{ .byte = 0x17 });
    try std.testing.expectEqual(@as(u16, 0), entry.length);
}

test "entry length is bounded and editing recovers after overflow" {
    var entry: Entry = .{};
    entry.begin(.task, 1);
    for (0..entry.buffer.len) |_| _ = entry.handleKey(.{ .byte = 'a' });
    try std.testing.expectEqual(@as(u16, 256), entry.length);
    _ = entry.handleKey(.{ .byte = 'b' });
    try std.testing.expectEqual(@as(u16, 256), entry.length);
    try std.testing.expectEqualStrings("Name is too long", entry.error_message);
    _ = entry.handleKey(.{ .byte = 127 });
    _ = entry.handleKey(.{ .byte = 'b' });
    try std.testing.expectEqual(@as(u16, 256), entry.length);
    try std.testing.expectEqual(@as(u8, 'b'), entry.buffer[255]);
    try std.testing.expectEqualStrings("", entry.error_message);
    entry.close();
    try std.testing.expectEqual(.none, entry.mode);
}
