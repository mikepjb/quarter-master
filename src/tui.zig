// TUI provides a terminal user interface, including input handling.
const std = @import("std");
const posix = std.posix; // use this over std.os.linux for mac/linux.
const Io = std.Io;
const date = @import("date.zig");
const Config = @import("config.zig").Config;
const schedule = @import("schedule.zig");
const grid = @import("grid.zig");
const term = @import("term.zig");

// TODO tidy up with overall state import, public interface needs restricting.
const View = @import("state.zig").View;
const State = @import("state.zig").State;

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
    delete, // delete_action
    delete_block,
    create_action,
    create_block,
    create_task,
};

const InputAction = enum {
    none,
    insert,
    complete, // input completed, create task/action et cetera
    quit, // exit input UI
};

pub fn run(allocator: std.mem.Allocator, io: Io, config: *const Config) !void {
    var view_state = try State.init(io);

    const schedule_state = try allocator.create(schedule.Schedule);
    defer allocator.destroy(schedule_state);

    try schedule.load(schedule_state, allocator, io, config.schedule_file);

    const tty = posix.STDIN_FILENO;
    const saved = posix.tcgetattr(tty) catch return error.CannotReadTty;

    var mode = saved;
    mode.lflag.ICANON = false;
    mode.lflag.ISIG = false;
    mode.iflag.IXON = false;
    mode.lflag.ECHO = false;
    mode.lflag.ECHONL = false;
    mode.cc[@backingInt(posix.V.MIN)] = 1;
    mode.cc[@backingInt(posix.V.TIME)] = 0;

    posix.tcsetattr(tty, .NOW, mode) catch return error.CannotSetTty;
    defer restoreTerminal(io, tty, saved);

    try eventLoop(allocator, io, &view_state, schedule_state, config);
}

fn restoreTerminal(io: Io, tty: posix.fd_t, saved: posix.termios) void {
    // Restore terminal driver configuration
    posix.tcsetattr(tty, .NOW, saved) catch {};

    // Additionally restore terminal emulator configuration by setting expected
    // defaults.
    var buffer: [64]u8 = undefined;
    var output = Io.File.stdout().writer(io, &buffer);
    output.interface.writeAll(term.restore) catch return;
    output.interface.flush() catch {};
}

fn consumeCount(view_state: *State, key: Key) bool {
    const byte = switch (key) {
        .byte => |value| value,
        else => return false,
    };

    if (byte < '0' or byte > '9') return false;

    if (byte == '0' and view_state.input_command_count == 0)
        return false;

    const digit: u32 = byte - '0';
    const maximum: u32 = 65_535;

    if (view_state.input_command_count > (maximum - digit) / 10) {
        view_state.input_command_count = 0;
        view_state.input_pending_g = false;
        view_state.notice = "Count is too large";
        return true;
    }

    view_state.input_command_count =
        view_state.input_command_count * 10 + digit;

    view_state.input_pending_g = false;
    view_state.notice = "";
    return true;
}

fn eventLoop(allocator: std.mem.Allocator, io: Io, view_state: *State, schedule_state: *schedule.Schedule, config: *const Config) !void {
    // Stage the entire frame before writing, including frames larger than the
    // stdout buffer. Frame size is bounded by the schedule's record/name limits.
    var frame = Io.Writer.Allocating.init(allocator);
    defer frame.deinit();

    while (true) {
        var buffer: [4096]u8 = undefined;
        var output = Io.File.stdout().writer(io, &buffer);

        frame.clearRetainingCapacity();
        try draw(&frame.writer, view_state, schedule_state, config, try date.current(io));
        try output.interface.writeAll(frame.written());
        try output.interface.flush();

        const key = try readKey(io) orelse {
            // TODO Is saving on EOF necessary if we capture C-d?
            if (view_state.dirty) {
                try schedule.save(
                    schedule_state,
                    io,
                    Io.Dir.cwd(),
                    config.schedule_file,
                );
            }
            return;
        };

        // Avoid triggering actions when we are in entry mode.
        if (view_state.entry_mode != .none) {
            try handleEntryKey(view_state, schedule_state, io, key);
            continue;
        }

        // Numerical prefix handling
        if (consumeCount(view_state, key)) continue;

        const intent = actionForKey(view_state, schedule_state, key);

        if (intent == .quit) {
            if (view_state.dirty) {
                schedule.save(
                    schedule_state,
                    io,
                    Io.Dir.cwd(),
                    config.schedule_file,
                ) catch |err| {
                    view_state.save_error = @errorName(err);
                    continue;
                };

                view_state.dirty = false;
                view_state.save_error = "";
            }

            return;
        }

        try performAction(io, view_state, schedule_state, intent);
    }
}

fn performAction(io: Io, view_state: *State, schedule_state: *schedule.Schedule, intent: Action) !void {
    // always unmark g-prefix after any action completes
    defer {
        if (intent != .mark_g_prefix) {
            view_state.input_pending_g = false;
            view_state.input_command_count = 0;
        }
    }

    view_state.notice = "";

    if (view_state.view_current == .task) {
        if (try performTaskAction(io, view_state, schedule_state, intent))
            return;
    }

    const position = view_state.cursor_grid_position;
    std.debug.assert(position < grid.cell_count);

    const count = @max(@as(u32, 1), view_state.input_command_count);
    const row_index = position / grid.columns;
    const column_index = position % grid.columns;

    switch (intent) {
        .move_next => {
            view_state.cursor_grid_position =
                (position + count % grid.cell_count) % grid.cell_count;
        },
        .move_prev => {
            view_state.cursor_grid_position =
                (position + grid.cell_count - count % grid.cell_count) %
                grid.cell_count;
        },
        .move_start => {
            view_state.cursor_grid_position =
                position - position % grid.columns;
        },
        .move_end => {
            view_state.cursor_grid_position =
                position - position % grid.columns + grid.columns - 1;
        },
        .move_up => {
            view_state.cursor_grid_position =
                position - @min(count, row_index) * grid.columns;
        },
        .move_down => {
            const remaining = grid.rows - 1 - row_index;
            view_state.cursor_grid_position =
                position + @min(count, remaining) * grid.columns;
        },
        .move_left => {
            view_state.cursor_grid_position =
                position - @min(count, column_index);
        },
        .move_right => {
            const remaining = grid.columns - 1 - column_index;
            view_state.cursor_grid_position =
                position + @min(count, remaining);
        },
        .move_top => {
            view_state.cursor_grid_position =
                view_state.cursor_grid_position % 4;
        },
        .move_bottom => {
            view_state.cursor_grid_position =
                (grid.cell_count - grid.columns) +
                view_state.cursor_grid_position % 4;
        },
        .mark_g_prefix => view_state.input_pending_g = true,
        .unmark_g_prefix => view_state.input_pending_g = false,
        .previous_day => {
            if (view_state.day_view_current > 0)
                view_state.day_view_current -= 1;
        },
        .next_day => {
            if (view_state.day_view_current < date.last_day)
                view_state.day_view_current += 1;
        },
        .today => {
            view_state.day_view_current = try date.today(io);
        },
        .create_action => {
            if (view_state.view_current != .default) return;
            view_state.entry_mode = .action;
            view_state.entry_length = 0;
            view_state.entry_error = "";
            view_state.entry_quarters =
                @max(@as(u32, 1), view_state.input_command_count);
        },
        .create_block => {
            if (view_state.view_current != .default) return;
            view_state.entry_mode = .block;
            view_state.entry_length = 0;
            view_state.entry_error = "";
            view_state.entry_quarters =
                @max(@as(u32, 1), view_state.input_command_count);
        },
        .delete => {
            if (view_state.view_current != .default) return;

            const cells = try grid.display(view_state.*, schedule_state);
            const cell = cells[position / grid.columns][position % grid.columns];

            if (cell.action_id) |id| {
                if (schedule_state.deleteAction(id))
                    view_state.dirty = true;
            }
        },
        .delete_block => {
            if (view_state.view_current != .default) return;

            const cells = try grid.display(view_state.*, schedule_state);
            const cell = cells[position / grid.columns][position % grid.columns];

            if (cell.block_id) |id| { // else if important here, we don't
                // want to delete BOTH
                // unintentionally.
                if (schedule_state.deleteBlock(id))
                    view_state.dirty = true;
            }
        },
        .create_task => {
            if (view_state.view_current != .default) return;
            view_state.entry_mode = .task;
            view_state.entry_length = 0;
            view_state.entry_error = "";
        },
        .view_debug => view_state.view_current = .debug,
        .view_task_list => view_state.view_current = .task,
        .reset => {
            view_state.view_current = .default;
            view_state.input_pending_g = false;
            view_state.input_command_count = 0;
        },
        .none => {},
        .quit => unreachable,
    }
}

fn performTaskAction(
    io: Io,
    view_state: *State,
    schedule_state: *schedule.Schedule,
    intent: Action,
) !bool {
    clampTaskCursor(view_state, schedule_state);
    const position = view_state.cursor_task_position;
    const count = @max(@as(u32, 1), view_state.input_command_count);

    switch (intent) {
        .move_up, .move_prev => {
            view_state.cursor_task_position =
                position - @min(count, position);
        },
        .move_down, .move_next => {
            if (schedule_state.tasks_count > 0) {
                const last: u32 = @intCast(schedule_state.tasks_count - 1);

                view_state.cursor_task_position =
                    position + @min(count, last - position);
            }
        },
        .move_top, .move_start => {
            view_state.cursor_task_position = 0;
        },
        .move_bottom, .move_end => {
            if (schedule_state.tasks_count > 0) {
                view_state.cursor_task_position =
                    @intCast(schedule_state.tasks_count - 1);
            }
        },
        .move_left, .move_right => {},
        .delete => {
            if (position < schedule_state.tasks_count) {
                const id = schedule_state.tasks()[position].id;

                if (schedule_state.deleteTask(id))
                    view_state.dirty = true;

                clampTaskCursor(view_state, schedule_state);
            }
        },
        .create_action => {
            scheduleSelectedTask(io, view_state, schedule_state) catch |err| switch (err) {
                error.InvalidPosition,
                error.InvalidDuration,
                error.TimeOccupied,
                error.TooManyActions,
                error.TaskNotFound,
                => view_state.notice = @errorName(err),
                else => return err,
            };
        },
        else => return false,
    }

    return true;
}

fn timeText(total_minutes: u32) [4]u8 {
    std.debug.assert(total_minutes < 24 * 60);

    var buffer: [4]u8 = undefined;
    _ = std.fmt.bufPrint(
        &buffer,
        "{d:0>2}{d:0>2}",
        .{ total_minutes / 60, total_minutes % 60 },
    ) catch unreachable;

    return buffer;
}

fn createCursorAction(
    view_state: *const State,
    schedule_state: *schedule.Schedule,
    io: Io,
    name: []const u8,
) !void {
    const range = try cursorRange(view_state);
    const current_date = date.text(view_state.day_view_current);

    try schedule_state.createAction(io, .{
        .name = name,
        .when = .{
            .start = .{
                .date = &current_date,
                .time = range.start,
            },
            .end = .{
                .date = &current_date,
                .time = range.end,
            },
        },
    });
}

fn createCursorBlock(
    view_state: *const State,
    schedule_state: *schedule.Schedule,
    io: Io,
    name: []const u8,
) !void {
    const range = try cursorRange(view_state);

    try schedule_state.createBlock(io, .{
        .name = name,
        .when = .{
            .start = range.start,
            .end = range.end,
        },
    });
}

const CursorRange = struct {
    start: [4]u8,
    end: [4]u8,
};

fn cursorRange(view_state: *const State) !CursorRange {
    const position = view_state.cursor_grid_position;

    if (position >= grid.cell_count)
        return error.InvalidPosition;

    const remaining = grid.cell_count - position;
    if (view_state.entry_quarters == 0 or
        view_state.entry_quarters > remaining)
        return error.InvalidDuration;

    const start = grid.view_start_hour * 60 + position * 15;
    const end = start + view_state.entry_quarters * 15;

    return .{
        .start = timeText(start),
        .end = timeText(end),
    };
}

fn clampTaskCursor(view_state: *State, schedule_state: *const schedule.Schedule) void {
    if (schedule_state.tasks_count == 0) {
        view_state.cursor_task_position = 0;
        return;
    }

    const last: u32 = @intCast(schedule_state.tasks_count - 1);
    view_state.cursor_task_position =
        @min(view_state.cursor_task_position, last);
}

fn submitEntry(view_state: *State, schedule_state: *schedule.Schedule, io: Io) !void {
    const name = std.mem.trim(
        u8,
        view_state.entry_buffer[0..view_state.entry_length],
        " ",
    );

    if (name.len == 0) {
        view_state.entry_error = "Entry a name"; // TODO this isn't really an
        // error? Display? have 2 vars?
        return;
    }

    switch (view_state.entry_mode) {
        .task => {
            schedule_state.createTask(io, .{ .name = name }) catch |err| {
                view_state.entry_error = @errorName(err);
                return;
            };
        },
        .block => {
            createCursorBlock(view_state, schedule_state, io, name) catch |err| {
                view_state.entry_error = @errorName(err);
                return;
            };
        },
        .action => {
            createCursorAction(view_state, schedule_state, io, name) catch |err| {
                view_state.entry_error = @errorName(err);
                return;
            };
        },
        .none => return,
    }

    view_state.entry_mode = .none;
    view_state.entry_length = 0;
    view_state.entry_error = "";
    view_state.dirty = true;
}

// handleEntryKey reads a key press and stores it in the entry_buffer until
// enter is pressed at which point it will write either an action or task using
// the current cursor location as reference.
fn handleEntryKey(view_state: *State, schedule_state: *schedule.Schedule, io: Io, key: Key) !void {
    const byte = switch (key) {
        .byte => |value| value,
        else => return,
    };

    switch (byte) {
        '\r', '\n' => {
            try submitEntry(view_state, schedule_state, io);
        },
        0x1b, 0x03 => {
            view_state.entry_mode = .none;
            view_state.entry_length = 0;
            view_state.entry_error = "";
        },
        8, 127 => {
            if (view_state.entry_length > 0)
                view_state.entry_length -= 1;
            view_state.entry_error = "";
        },
        0x17 => { // Ctrl-W
            // remove whitespace
            while (view_state.entry_length > 0 and
                view_state.entry_buffer[view_state.entry_length - 1] == ' ')
            {
                view_state.entry_length -= 1;
            }

            // then all non-whitespace but no more after that
            while (view_state.entry_length > 0 and
                view_state.entry_buffer[view_state.entry_length - 1] != ' ')
            {
                view_state.entry_length -= 1;
            }

            view_state.entry_error = "";
        },
        32...126 => { // Printable ASCII
            if (view_state.entry_length == view_state.entry_buffer.len) {
                view_state.entry_error = "Name is too long";
                return;
            }

            view_state.entry_buffer[view_state.entry_length] = byte;
            view_state.entry_length += 1;
            view_state.entry_error = "";
        },
        else => {},
    }

    // typing as a small state machine
    // entry
    // escape/ctrl+c
    // backspace
    // printable character
    // arrows/other controls (ignored for now) + incl. ctrl + w backward word!
}

fn actionForKey(view_state: *State, schedule_state: *const schedule.Schedule, key: Key) Action {
    _ = schedule_state;

    if (view_state.input_pending_g) {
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
            '[' => .previous_day,
            ']' => .next_day,
            'd' => .delete,
            'D' => .delete_block,
            'v' => .view_debug,
            't' => .view_task_list,
            'g' => .mark_g_prefix,
            'G' => .move_bottom,
            0x07 => .today, // Ctrl + G
            0x03 => .reset, // Ctrl + C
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

fn scheduleSelectedTask(
    io: Io,
    view_state: *State,
    schedule_state: *schedule.Schedule,
) !void {
    if (view_state.cursor_task_position >= schedule_state.tasks_count) return;

    view_state.entry_quarters =
        @max(@as(u32, 1), view_state.input_command_count);
    const range = try cursorRange(view_state);

    const cells = try grid.display(view_state.*, schedule_state);
    const first = view_state.cursor_grid_position;
    const end = first + view_state.entry_quarters;

    for (first..end) |position| {
        if (cells[position / grid.columns][position % grid.columns].action_id != null)
            return error.TimeOccupied;
    }

    const id =
        schedule_state.tasks()[view_state.cursor_task_position].id;
    const current_date = date.text(view_state.day_view_current);

    try schedule_state.scheduleTask(io, id, .{
        .start = .{
            .date = &current_date,
            .time = range.start,
        },
        .end = .{
            .date = &current_date,
            .time = range.end,
        },
    });

    clampTaskCursor(view_state, schedule_state);
    view_state.dirty = true;
    view_state.view_current = .default;
}

fn draw(writer: *Io.Writer, view_state: *const State, schedule_state: *const schedule.Schedule, config: *const Config, current: date.Current) !void {
    try writer.writeAll(term.frame_begin);

    const title = switch (view_state.view_current) {
        .default => "Schedule",
        .task => "Unscheduled Tasks",
        .debug => "Debug",
    };

    try writer.print(
        term.style_bold ++ "{s} {s}" ++ term.style_reset ++ term.line_end ++
            term.style_dim ++ "{s}" ++ term.style_reset ++ term.line_end ++ term.line_end,
        .{
            date.weekday(view_state.day_view_current),
            date.text(view_state.day_view_current),
            title,
        },
    );

    switch (view_state.view_current) {
        .default => try drawGrid(writer, view_state, schedule_state, config, current),
        .debug => try drawDebugInfo(writer, view_state, schedule_state, config),
        .task => try drawTaskList(writer, view_state, schedule_state),
    }

    try drawInputUI(writer, view_state);

    if (view_state.notice.len != 0) {
        try writer.print(term.line_end ++ "{s}" ++ term.line_end, .{view_state.notice});
    }

    if (view_state.save_error.len != 0) {
        try writer.print(
            term.line_end ++ "Save failed: {s}" ++ term.line_end,
            .{view_state.save_error},
        );
    }

    try writer.writeAll(term.frame_end);
}

fn drawInputUI(writer: *Io.Writer, view_state: *const State) !void {
    if (view_state.entry_mode == .none) return;

    const prompt = switch (view_state.entry_mode) {
        .task => "New task",
        .action => "New action",
        .block => "New scheduled time block",
        .none => unreachable,
    };

    // TODO should probably display an actual cursor here.
    try writer.print(term.line_end ++ "{s}: {s}_" ++ term.line_end ++ "{s}" ++ term.line_end, .{
        prompt,
        view_state.entry_buffer[0..view_state.entry_length],
        view_state.entry_error,
    });

    if (view_state.entry_mode != .task) {
        try writer.print(" ({d} minutes)", .{
            view_state.entry_quarters * 15,
        });
    }
}

fn drawDebugInfo(writer: *Io.Writer, view_state: *const State, schedule_state: *const schedule.Schedule, config: *const Config) !void {
    try writer.print("view: {any}" ++ term.line_end, .{view_state});
    try writer.print("config: {any}" ++ term.line_end, .{config.*});
    try writer.print("schedule actions: {any}" ++ term.line_end, .{schedule_state.actions()});
    try writer.print("schedule blocks: {any}" ++ term.line_end, .{schedule_state.blocks()});
    try writer.writeAll(term.line_end ++ term.line_end ++ "Press C-c to return");
}

const cell_width = 17;

fn row(writer: *Io.Writer, hour: u64, cells: [4]grid.Cell, hour_current: bool) !void {
    const hour_style = if (hour_current)
        term.style_reset ++ term.style_bold ++ term.style_yellow
    else
        term.style_dim;
    try writer.print(
        term.style_dim ++ "│{s}{d:0>2}" ++ term.style_reset ++ term.style_dim ++ "│" ++ term.style_reset,
        .{ hour_style, hour },
    );

    for (cells) |c| {
        try printCell(writer, c, cell_width);
        try writer.writeAll(term.style_dim ++ "│" ++ term.style_reset);
    }

    try writer.writeAll(term.line_end);
}

fn printCell(writer: *Io.Writer, cell: grid.Cell, width: u64) !void {
    const style_code = switch (cell.style) {
        .Action, .Empty => term.style_reset,
        .Block => term.style_dim,
    };

    try writer.writeAll(term.style_reset);
    try writer.writeAll(
        if (cell.selected) term.style_cyan ++ ">" ++ term.style_reset else " ",
    );

    try writer.writeAll(style_code);
    var label_length = @min(cell.label.len, width);
    // TUI entry is ASCII, but loaded labels may contain multi-byte characters.
    // Do not leave a partial UTF-8 sequence at the truncation boundary.
    while (label_length > 0 and label_length < cell.label.len and
        cell.label[label_length] & 0xc0 == 0x80)
    {
        label_length -= 1;
    }
    try writer.print("{0s:<[1]} ", .{ cell.label[0..label_length], width });
    try writer.writeAll(term.style_reset);
}

fn drawTaskList(writer: *Io.Writer, view_state: *const State, schedule_state: *const schedule.Schedule) !void {
    if (schedule_state.tasks_count == 0) {
        try writer.writeAll("No unscheduled tasks." ++ term.line_end);
        return;
    }

    for (schedule_state.tasks(), 0..) |*task, index| {
        try writer.writeAll(
            if (index == view_state.cursor_task_position)
                term.style_cyan ++ ">" ++ term.style_reset ++ " "
            else
                "  ",
        );

        try writer.print("{s}" ++ term.line_end, .{task.name()});
    }
}

fn drawGrid(writer: *Io.Writer, view_state: *const State, schedule_state: *const schedule.Schedule, config: *const Config, current: date.Current) !void {
    // unused for now
    _ = config;
    const cells = try grid.display(view_state.*, schedule_state);

    try writer.writeAll(term.style_dim ++ "┌──┬───────────────────┬───────────────────┬───────────────────┬───────────────────┐" ++ term.style_reset ++ term.line_end);

    // TODO is this cells, 0.. necessary? is it better than rows => cells?
    // N.B this itereates over cells AND a range starting from 0.
    // the loop stops when cells runs out.
    for (cells, 0..) |hour_cells, index| {
        if (index != 0) { // prints a separator before every row except the
            // first.
            try writer.writeAll(term.style_dim ++ "├──┼───────────────────┼───────────────────┼───────────────────┼───────────────────┤" ++ term.style_reset ++ term.line_end);
        }
        const hour = grid.view_start_hour + index;
        const hour_current = view_state.day_view_current == current.day and hour == current.hour;
        try row(writer, hour, hour_cells, hour_current);
    }

    try writer.writeAll(term.style_dim ++ "└──┴───────────────────┴───────────────────┴───────────────────┴───────────────────┘" ++ term.style_reset ++ term.line_end);
}

test "cell labels fit the grid width" {
    const cases = [_]struct {
        label: []const u8,
        expected: []const u8,
    }{
        .{ .label = "", .expected = "                  " },
        .{ .label = "short", .expected = "short             " },
        .{ .label = "12345678901234567", .expected = "12345678901234567 " },
        .{ .label = "12345678901234567890", .expected = "12345678901234567 " },
        .{ .label = "1234567890123456é", .expected = "1234567890123456  " },
    };

    for (cases) |case| {
        var buffer: [256]u8 = undefined;
        var writer = Io.Writer.fixed(&buffer);
        try printCell(&writer, .{ .label = case.label, .style = .Empty }, cell_width);
        try std.testing.expectEqualStrings(
            term.style_reset ++ " " ++ term.style_reset,
            writer.buffered()[0 .. term.style_reset.len * 2 + 1],
        );
        const label = writer.buffered()[term.style_reset.len * 2 + 1 ..];
        try std.testing.expectEqualStrings(case.expected, label[0 .. label.len - term.style_reset.len]);
    }
}

test "current hour is highlighted independently of the cursor only on today's grid" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};

    var view: State = .{ .day_view_current = 1, .cursor_grid_position = 0 };
    const config: Config = .{};
    var buffer: [32 * 1024]u8 = undefined;
    var writer = Io.Writer.fixed(&buffer);
    const highlight = term.style_bold ++ term.style_yellow;

    try draw(&writer, &view, events, &config, .{ .day = 1, .hour = 9 });
    try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), highlight ++ "09") != null);
    try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), term.style_cyan ++ ">") != null);
    try std.testing.expectEqual(@as(u32, 0), view.cursor_grid_position);

    // The next input-triggered redraw updates the hour without moving selection.
    writer.end = 0;
    try draw(&writer, &view, events, &config, .{ .day = 1, .hour = 10 });
    try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), highlight ++ "09") == null);
    try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), highlight ++ "10") != null);

    // Other dates and hours outside the grid have no current-hour highlight.
    const cases = [_]date.Current{
        .{ .day = 0, .hour = 9 },
        .{ .day = 2, .hour = 9 },
        .{ .day = 1, .hour = 0 },
        .{ .day = 1, .hour = 23 },
    };
    for (cases) |current| {
        writer.end = 0;
        try draw(&writer, &view, events, &config, current);
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), highlight) == null);
    }
}

test "redraw overwrites rows and clears stale content without blanking the screen" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};

    var view: State = .{ .day_view_current = 0 };
    const config: Config = .{};
    var buffer: [32 * 1024]u8 = undefined;
    var writer = Io.Writer.fixed(&buffer);

    try draw(&writer, &view, events, &config, .{ .day = 0, .hour = 9 });
    const frame = writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, frame, "\x1b[2J") == null);
    try std.testing.expect(std.mem.endsWith(u8, frame, "\x1b[0m\x1b[J"));
    var lines = std.mem.splitScalar(u8, frame, '\n');
    while (lines.next()) |line| {
        if (lines.index == null) break;
        try std.testing.expect(std.mem.endsWith(u8, line, "\x1b[K\r"));
    }

    // Switching to a shorter view must also erase the old grid below it.
    view.view_current = .task;
    writer.end = 0;
    try draw(&writer, &view, events, &config, .{ .day = 0, .hour = 9 });
    try std.testing.expect(writer.buffered().len < frame.len);
    try std.testing.expect(std.mem.endsWith(u8, writer.buffered(), "\x1b[0m\x1b[J"));
}

test "row start and end preserve the current row" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};

    const cases = [_]struct {
        position: u32,
        start: u32,
        end: u32,
    }{
        .{ .position = 0, .start = 0, .end = 3 },
        .{ .position = 7, .start = 4, .end = 7 },
        .{ .position = 14, .start = 12, .end = 15 },
        .{ .position = 71, .start = 68, .end = 71 },
    };

    for (cases) |case| {
        var view: State = .{
            .day_view_current = 0,
            .cursor_grid_position = case.position,
        };

        try performAction(std.testing.io, &view, events, .move_start);
        try std.testing.expectEqual(
            case.start,
            view.cursor_grid_position,
        );

        view.cursor_grid_position = case.position;
        try performAction(std.testing.io, &view, events, .move_end);
        try std.testing.expectEqual(
            case.end,
            view.cursor_grid_position,
        );
    }
}

test "deleting the last task clamps selection and preserves the grid cursor" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};

    try events.createTask(std.testing.io, .{ .name = "keep" });
    try events.createTask(std.testing.io, .{ .name = "remove" });

    var view: State = .{
        .day_view_current = 0,
        .view_current = .task,
        .cursor_task_position = 1,
        .cursor_grid_position = 21,
    };

    try performAction(std.testing.io, &view, events, .delete);

    try std.testing.expectEqual(@as(u64, 1), events.tasks_count);
    try std.testing.expectEqualStrings("keep", events.tasks()[0].name());
    try std.testing.expectEqual(@as(u32, 0), view.cursor_task_position);
    try std.testing.expectEqual(@as(u32, 21), view.cursor_grid_position);
    try std.testing.expect(view.dirty);
}

test "scheduling a task preserves its identity and uses the numeric duration" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};

    try events.createTask(std.testing.io, .{ .name = "review PR" });
    const id = events.tasks()[0].id;

    var view: State = .{
        .day_view_current = try date.parse("2026-06-04"),
        .view_current = .task,
        .cursor_grid_position = 21, // 09:15
        .input_command_count = 3,
    };

    try performAction(std.testing.io, &view, events, .create_action);

    try std.testing.expectEqual(@as(u64, 0), events.tasks_count);
    try std.testing.expectEqual(@as(u64, 1), events.actions_count);

    const action = &events.actions()[0];
    try std.testing.expectEqualDeep(id, action.id);
    try std.testing.expectEqualStrings("review PR", action.name());
    try std.testing.expectEqualStrings("0915", &action.when.start.time);
    try std.testing.expectEqual(View.default, view.view_current);
    try std.testing.expect(view.dirty);
}

test "counted grid movement stops at directional boundaries" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};

    const cases = [_]struct {
        position: u32,
        count: u32,
        intent: Action,
        expected: u32,
    }{
        .{ .position = 0, .count = 12, .intent = .move_down, .expected = 48 },
        .{ .position = 68, .count = 12, .intent = .move_down, .expected = 68 },
        .{ .position = 14, .count = 12, .intent = .move_left, .expected = 12 },
        .{ .position = 14, .count = 12, .intent = .move_right, .expected = 15 },
        .{ .position = 4, .count = 12, .intent = .move_up, .expected = 0 },
        .{ .position = 0, .count = 0, .intent = .move_down, .expected = 4 },
    };

    for (cases) |case| {
        var view: State = .{
            .day_view_current = 0,
            .cursor_grid_position = case.position,
            .input_command_count = case.count,
        };

        try performAction(std.testing.io, &view, events, case.intent);

        try std.testing.expectEqual(case.expected, view.cursor_grid_position);
        try std.testing.expectEqual(@as(u32, 0), view.input_command_count);
    }
}
