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
    move_down,
    view_default,
    view_debug,
};

const View = enum {
    default, // the main grid + unscheduled tasks view
    debug, // prints debug info
};

const State = struct {
    cursor_grid_position: u32 = 0,
    day_view_current: u32,
    view_current: View = .default,

    fn init(io: std.Io) !State {
        return .{
            .day_view_current = try date.today(io),
        };
    }
};

const CellStyle = enum {
    Empty,
    Action,
    Block,
    Selected,
};

const Cell = struct {
    label: []const u8,
    style: CellStyle,
};

pub fn run(allocator: std.mem.Allocator, io: Io, config: *const Config) !void {
    var view_state = try State.init(io);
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

    try eventLoop(io, &view_state, schedule_state, config);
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

fn eventLoop(io: Io, view_state: *State, schedule_state: schedule.Schedule, config: *const Config) !void {
    while (true) {
        var buffer: [4096]u8 = undefined;
        var output = Io.File.stdout().writer(io, &buffer);

        try draw(io, &output.interface, view_state, schedule_state, config);
        try output.interface.flush();

        const key = try readKey(io) orelse return;
        const intent = actionForKey(view_state, schedule_state, key);

        if (intent == .quit) return;

        performAction(view_state, schedule_state, intent);
    }
}

fn performAction(view_state: *State, schedule_state: schedule.Schedule, intent: Action) void {
    _ = schedule_state;

    switch (intent) {
        .move_up => {
            // modify view_state
        },
        .move_down => {
            // modify view_state
        },
        .view_debug => {
            view_state.view_current = .debug;
        },
        .view_default => {
            view_state.view_current = .default;
        },
        .none => {},
        .quit => unreachable,
    }
}

fn actionForKey(view_state: *State, schedule_state: schedule.Schedule, key: Key) Action {
    _ = view_state;
    _ = schedule_state;

    return switch (key) {
        .up => .move_up,
        .down => .move_down,
        .byte => |byte| switch (byte) {
            'q' => .quit,
            'h' => .view_debug,
            'g' => .view_default, // TODO temp mappings, Ctrl-c return
            'k' => .move_up,
            else => .none,
        },
        else => .none,
    };
}

fn readKey(io: Io) !?Key {
    const first = try readByte(io, false) orelse return null;
    if (first != 0x1b) return .{ .byte = first };

    const second = try readByte(io, true) orelse return .{ .byte = 0x1b };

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

    return switch (sequence[0]) {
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

fn draw(io: std.Io, writer: *Io.Writer, view_state: *const State, schedule_state: schedule.Schedule, config: *const Config) !void {
    // Not sure what this does yet
    try writer.writeAll("\x1b[?25l\x1b[H\x1b[2J");

    // TODO should really be a switch statement
    if (view_state.view_current != .default) {
        try drawDebugInfo(writer, view_state, schedule_state, config);
    } else {
        try drawGrid(io, writer, view_state, schedule_state, config);
    }
}

fn drawDebugInfo(writer: *Io.Writer, view_state: *const State, schedule_state: schedule.Schedule, config: *const Config) !void {
    try writer.print("view: {any}\n", .{view_state});
    try writer.print("config: {any}\n", .{config.*});
    try writer.print("schedule actions: {any}\n", .{schedule_state.actions()});
    try writer.print("schedule blocks: {any}\n", .{schedule_state.blocks()});
    try writer.print("\n\nPress C-c to return", .{});
}

const cell_width = 17;

fn row(writer: *Io.Writer, hour: u64, cells: [4]Cell) !void {
    try writer.print("│{d:0>2}│", .{hour});

    for (cells) |c| {
        try printCell(writer, c.label, cell_width, c.style);
        try writer.print("│", .{});
    }

    try writer.print("\n", .{});
}

fn printCell(writer: *Io.Writer, label: []const u8, width: u64, style: CellStyle) !void {
    const style_code = switch (style) {
        // TODO extract to term.zig something like this for escape codes by
        // name?
       .Action => "\x1b[0m",
       .Block => "\x1b[2m",
       .Selected => "\x1b[7m",
       .Empty => "\x1b[0m",
    };

    const reset = "\x1b[0m";

    try writer.print(" {0s}{1s:<[2]}{3s} ", .{ style_code, label, width, reset });
}

fn drawGrid(io: std.Io, writer: *Io.Writer, view_state: *const State, schedule_state: schedule.Schedule, config: *const Config) !void {
    // unused for now
    _ = view_state;
    _ = schedule_state;
    _ = config;
    const today = date.text(try date.today(io));

    try writer.print("{s}\n\n", .{today});
    try writer.print("┌──┬───────────────────┬───────────────────┬───────────────────┬───────────────────┐\n", .{});
    try row(writer, 4, .{ .{ .label = "work-block", .style = .Block }, .{ .label = "work-block", .style = .Block }, .{ .label = "review PR", .style = .Action }, .{ .label = "", .style = .Empty } });
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│05│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│06│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│07│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│08│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│09│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│10│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│11│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│12│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│13│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│14│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│15│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│16│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│17│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│18│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│19│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│20│                   │                   │                   │                   │\n", .{});
    try writer.print("├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤\n", .{});
    try writer.print("│21│                   │                   │                   │                   │\n", .{});
    try writer.print("└──┴───────────────────┴───────────────────┴───────────────────┴───────────────────┘\n", .{});
    // ┌┐┘└─├┤┼┬┴

    // TODO not actually the grid anymore, let's extract!
    try writer.print("\n", .{});

    try writer.print("─────────────────────────────────────────────────────────────────────────────────\n", .{});

    try writer.print("\n", .{});

    try writer.print("Unscheduled Tasks\n", .{});
    try writer.print("example: study concurrency control mechanisms in postgresql", .{});
}
