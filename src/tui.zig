// TUI provides a terminal user interface, including input handling.
const std = @import("std");
const posix = std.posix; // use this over std.os.linux for mac/linux.
const Io = std.Io;
const date = @import("date.zig");
const Config = @import("config.zig").Config;
const schedule = @import("schedule.zig");

const Key = union(enum) {
    byte: u8,
    up,
    down,
    left,
    right,
    delete,
    q,
    ignored, // pass-through for keys we don't care about
};

const Action = enum {
    none,
    quit,
    move_up,
    move_down
};

const State = struct {
    cursor_grid_position: u32 = 0,
    day_view_current: u32,

    fn init(io: std.Io) !State {
        return .{
            .day_view_current = try date.today(io),
        };
    }
};

pub fn run(allocator: std.mem.Allocator, io: Io, config: *const Config) !void {
    const view_state = try State.init(io);
    const schedule_state = try schedule.load(allocator, io, config.schedule_file);

    const tty = posix.STDIN_FILENO;
    const saved = posix.tcgetattr(tty) catch return error.CannotReadTty;

    var mode = saved;
    mode.lflag.ICANON = false;
    mode.lflag.ISIG = false;
    mode.iflag.IXON = false;
    mode.cc[@backingInt(posix.V.MIN)] = 1;
    mode.cc[@backingInt(posix.V.TIME)] = 0;

    posix.tcsetattr(tty, .NOW, mode) catch return error.CannotSetTty;
    defer restoreTerminal(io, tty, saved);

    try eventLoop(io, view_state, schedule_state, config);
}

fn restoreTerminal(io: Io, tty: posix.fd_t, saved: posix.termios) void {
    // Restore terminal driver configuration
    posix.tcsetattr(tty, .NOW, saved) catch {};

    // Additionally restore terminal emulator configuration by setting expected
    // defaults.
    var buffer: [64]u8 = undefined;
    var output = Io.File.stdout().writer(io, &buffer);
    output.interface.writeAll("\x1b[?25h") catch return;
    output.interface.flush() catch {};
}

fn eventLoop(io: Io, view_state: State, schedule_state: schedule.Schedule, config: *const Config) !void {
    while (true) {
        var buffer: [4096]u8 = undefined;
        var output = Io.File.stdout().writer(io, &buffer);

        try draw(&output.interface, view_state, schedule_state, config);
        try output.interface.flush();

        const key = try readKey(io) orelse return;
        const intent = actionForKey(view_state, schedule_state, key);

        if (intent == .quit) return;

        performAction(view_state, schedule_state, intent);
    }
}

fn performAction(view_state: State, schedule_state: schedule.Schedule, intent: Action) void {
    _ = view_state;
    _ = schedule_state;

    switch (intent) {
        .move_up => {
            // modify view_state
        },
        .move_down => {
            // modify view_state
        },
        .none => {},
        .quit => unreachable,
    }
}

fn actionForKey(view_state: State, schedule_state: schedule.Schedule, key: Key) Action {
    _ = view_state;
    _ = schedule_state;

    return switch (key) {
        .up => .move_up,
        .down => .move_down,
        .byte => |byte| switch (byte) {
            'q' => .quit,
            'k' => .move_up,
            else => .none,
        },
        else => .none
    };
}

fn readKey(io: Io) !?Key {
    const first = try readByte(io, false) orelse return null;
    if (first != 0x1b) return .{ .byte = first };

    const second = try readByte(io, true)
        orelse return .{ .byte = 0x1b };

    if (second == 0x11 or second == 0x03) return .{ .byte = second };
    if (second != '[' and second != 'O') return .ignored;

    var sequence: [8]u8 = undefined;
    for (&sequence, 0..) |*byte, i| {
        byte.* = try readByte(io, true) orelse return .ignored;

        if (byte.* == 0x11 or byte.* == 0x03)
            return .{ .byte = byte.* };

        if (byte.* >= 0x40 and byte.* <= 0x7e)
            return decodeSequence(sequence[0 .. i + 1]);
    }
    return .ignored;
}

fn decodeSequence(sequence: []const u8) Key {
    if (std.mem.eql(u8, sequence, "3~")) return .delete;
    if (sequence.len != 1) return .ignored;

    return switch(sequence[0]) {
        'A' => .up,
        'B' => .down,
        'C' => .right,
        'D' => .left,
        else => .ignored,
    };
}

fn readByte(io: Io, timed: bool) !?u8 {
    if (timed) {
        var fds = [_]posix.pollfd{.{ .fd = 0, .events = posix.POLL.IN, .revents = 0 }};
        const result = try posix.poll(&fds, 50);
        if (result == 0) return null;
    }

    var byte: [1]u8 = undefined;

    while (true) {
        const count = Io.File.stdin().readStreaming(io, &.{&byte}) catch |err| switch (err) {
            error.EndOfStream => return null,
            else => return err,
        };
        if (count != 0) return byte[0];
    }
}

fn drawGrid(writer: *Io.Writer, view_state: State, schedule_state: schedule.Schedule, config: *const Config) !void {
    // unused for now
    _ = view_state;
    _ = schedule_state;
    _ = config;

    try writer.print("+-------------------+-------------------+-------------------+-------------------+\n", .{});
    try writer.print("|                   |                   |                   |                   |\n", .{});
    try writer.print("|                   |                   |                   |                   |\n", .{});
    try writer.print("|                   |                   |                   |                   |\n", .{});
    try writer.print("|                   |                   |                   |                   |\n", .{});
    try writer.print("|                   |                   |                   |                   |\n", .{});
    try writer.print("|                   |                   |                   |                   |\n", .{});
    try writer.print("+-------------------+-------------------+-------------------+-------------------+\n", .{});
}

fn draw(writer: *Io.Writer, view_state: State, schedule_state: schedule.Schedule, config: *const Config) !void {
    // Not sure what this does yet
    try writer.writeAll("\x1b[?25l\x1b[H\x1b[2J");

    // Printing debug info, should move to a key press probably with a 'q' to
    // return kinda thing.
    try writer.print("view: {any}\n", .{view_state});
    try writer.print("config: {any}\n", .{config.*});
    try writer.print("schedule actions: {any}\n", .{schedule_state.actions()});
    try writer.print("schedule blocks: {any}\n", .{schedule_state.blocks()});

    try drawGrid(writer, view_state, schedule_state, config);
}

// need a function to draw the UI
// pub fn draw

// and draw the time grid itself
// pub fn draw_grid

// do we just re-draw the whole grid on update?
