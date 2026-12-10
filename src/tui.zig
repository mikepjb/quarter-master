// TUI provides a terminal user interface, including input handling.
const std = @import("std");
const posix = std.posix; // use this over std.os.linux for mac/linux.
const Io = std.Io;
const date = @import("date.zig");
const Config = @import("config.zig").Config;
const schedule = @import("schedule.zig");
const grid = @import("grid.zig");
const term = @import("term.zig");
const input = @import("tui/input.zig");

// TODO tidy up with overall state import, public interface needs restricting.
const View = @import("state.zig").View;
const State = @import("state.zig").State;

const Action = input.Action;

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

        const key = try input.readKey(io, Io.File.stdin()) orelse {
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

        if (handleHelpKey(view_state, key)) continue;

        // Avoid triggering actions when we are in entry mode.
        if (view_state.entry.mode != .none) {
            if (view_state.entry.handleKey(key) == .submit)
                try submitEntry(view_state, schedule_state, io);
            continue;
        }

        switch (view_state.commands.consumeCount(key)) {
            .ignored => {},
            .consumed, .overflow => |result| {
                view_state.notice = if (result == .overflow) "Count is too large" else "";
                continue;
            },
        }

        const intent = view_state.commands.actionForKey(key);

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

// Help is global: intercept it before entry editing, counts, and g prefixes.
fn handleHelpKey(view_state: *State, key: input.Key) bool {
    switch (key) {
        .byte => |byte| {
            if (byte != '?') return false;
            view_state.help_visible = !view_state.help_visible;
            return true;
        },
        else => return false,
    }
}

fn performNavigation(io: Io, view_state: *State, intent: Action) !bool {
    const position = view_state.cursor_grid_position;
    const count = @max(@as(u32, 1), view_state.commands.count);
    const row_index = position / grid.columns;
    const column_index = position % grid.columns;

    switch (intent) {
        .move_next => {
            view_state.cursor_grid_position = (position + count % grid.cell_count) % grid.cell_count;
        },
        .move_prev => {
            view_state.cursor_grid_position =
                (position + grid.cell_count - count % grid.cell_count) % grid.cell_count;
        },
        .move_start => {
            view_state.cursor_grid_position = position - position % grid.columns;
        },
        .move_end => {
            view_state.cursor_grid_position = position - position % grid.columns + grid.columns - 1;
        },
        .move_up => {
            view_state.cursor_grid_position = position - @min(count, row_index) * grid.columns;
        },
        .move_down => {
            const remaining = grid.rows - 1 - row_index;
            view_state.cursor_grid_position = position + @min(count, remaining) * grid.columns;
        },
        .move_left => {
            view_state.cursor_grid_position = position - @min(count, column_index);
        },
        .move_right => {
            const remaining = grid.columns - 1 - column_index;
            view_state.cursor_grid_position = position + @min(count, remaining);
        },
        .move_top => {
            const hour = std.math.clamp(
                view_state.commands.count,
                grid.view_start_hour,
                grid.view_start_hour + grid.rows - 1,
            );
            view_state.cursor_grid_position = (hour - grid.view_start_hour) * grid.columns + column_index;
        },
        .move_bottom => {
            view_state.cursor_grid_position = (grid.cell_count - grid.columns) + column_index;
        },
        .mark_g_prefix => view_state.commands.pending_g = true,
        .unmark_g_prefix => view_state.commands.pending_g = false,
        .previous_day => {
            if (view_state.day_view_current > 0) view_state.day_view_current -= 1;
        },
        .next_day => {
            if (view_state.day_view_current < date.last_day) view_state.day_view_current += 1;
        },
        .today => view_state.day_view_current = try date.today(io),
        else => return false,
    }
    return true;
}

fn performAction(io: Io, view_state: *State, schedule_state: *schedule.Schedule, intent: Action) !void {
    // always unmark g-prefix after any action completes
    defer {
        if (intent != .mark_g_prefix) {
            view_state.commands.pending_g = false;
            view_state.commands.count = 0;
        }
    }

    view_state.notice = "";

    if (view_state.view_current == .task) {
        if (try performTaskAction(io, view_state, schedule_state, intent))
            return;
    }

    const position = view_state.cursor_grid_position;
    std.debug.assert(position < grid.cell_count);

    if (try performNavigation(io, view_state, intent)) return;

    switch (intent) {
        .create_action => {
            if (view_state.view_current != .default) return;
            view_state.entry.begin(.action, @max(@as(u32, 1), view_state.commands.count));
        },
        .create_block => {
            if (view_state.view_current != .default) return;
            view_state.entry.begin(.block, @max(@as(u32, 1), view_state.commands.count));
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
            if (view_state.view_current == .debug) return;
            view_state.entry.begin(.task, 1);
        },
        .cycle_type => try cycleCursorType(view_state, schedule_state),
        .view_debug => view_state.view_current = .debug,
        .view_task_list => view_state.view_current = .task,
        .reset => {
            view_state.view_current = .default;
            view_state.commands.pending_g = false;
            view_state.commands.count = 0;
        },
        .none => {},
        else => unreachable, // Navigation is handled above; quit in the event loop.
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
    const count = @max(@as(u32, 1), view_state.commands.count);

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
        .cycle_type => {
            if (position < schedule_state.tasks_count) {
                const id = schedule_state.tasks()[position].id;
                if (schedule_state.cycleType(id)) view_state.dirty = true;
            }
        },
        .move_left, .move_right => {},
        .view_task_list => view_state.view_current = .default,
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

fn cycleCursorType(view_state: *State, schedule_state: *schedule.Schedule) !void {
    if (view_state.view_current != .default) return;
    const cells = try grid.display(view_state.*, schedule_state);
    const position = view_state.cursor_grid_position;
    const cell = cells[position / grid.columns][position % grid.columns];
    const id = cell.action_id orelse cell.block_id orelse return;
    if (schedule_state.cycleType(id)) view_state.dirty = true;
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
    const cells = try grid.display(view_state.*, schedule_state);
    const position = view_state.cursor_grid_position;
    const cell = cells[position / grid.columns][position % grid.columns];
    var kind: []const u8 = "wealth";
    if (cell.block_id) |id| {
        for (schedule_state.blocks()) |*block| {
            if (!std.mem.eql(u8, &block.id, &id)) continue;
            kind = block.kind();
            break;
        }
    }

    try schedule_state.createAction(io, .{
        .name = name,
        .type = kind,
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
    if (view_state.entry.quarters == 0 or
        view_state.entry.quarters > remaining)
        return error.InvalidDuration;

    const start = grid.view_start_hour * 60 + position * 15;
    const end = start + view_state.entry.quarters * 15;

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
    const entry = &view_state.entry;
    const name = std.mem.trim(u8, entry.buffer[0..entry.length], " ");

    if (name.len == 0) {
        entry.error_message = "Entry a name";
        return;
    }

    switch (entry.mode) {
        .task => {
            schedule_state.createTask(io, .{ .name = name }) catch |err| {
                entry.error_message = @errorName(err);
                return;
            };
        },
        .block => {
            createCursorBlock(view_state, schedule_state, io, name) catch |err| {
                entry.error_message = @errorName(err);
                return;
            };
        },
        .action => {
            createCursorAction(view_state, schedule_state, io, name) catch |err| {
                entry.error_message = @errorName(err);
                return;
            };
        },
        .none => return,
    }

    entry.close();
    view_state.dirty = true;
}

fn scheduleSelectedTask(
    io: Io,
    view_state: *State,
    schedule_state: *schedule.Schedule,
) !void {
    if (view_state.cursor_task_position >= schedule_state.tasks_count) return;

    view_state.entry.quarters =
        @max(@as(u32, 1), view_state.commands.count);
    const range = try cursorRange(view_state);

    const cells = try grid.display(view_state.*, schedule_state);
    const first = view_state.cursor_grid_position;
    const end = first + view_state.entry.quarters;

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
        .task => try drawTaskList(writer, view_state, schedule_state, config),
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

    if (view_state.help_visible) try drawKeybindings(writer);

    try writer.writeAll(term.frame_end);
}

fn drawKeybindings(writer: *Io.Writer) !void {
    try writer.writeAll(
        term.line_end ++ term.style_bold ++ "Keybindings" ++ term.style_reset ++ term.line_end ++
            "Anywhere: ? show/hide keybindings" ++ term.line_end ++
            "Outside entry: q save and quit | Ctrl-C grid | n toggle task list | v debug" ++ term.line_end ++
            "Movement: h/j/k/l or arrows (right arrow moves right) | w/b next/previous | 0/$ row start/end" ++ term.line_end ++
            "          gg/G top/bottom | 9gg go to hour 09 (preserves quarter)" ++ term.line_end ++
            "          number prefix repeats movement or sets duration" ++ term.line_end ++
            "Dates: [ previous day | ] next day | Ctrl-G today" ++ term.line_end ++
            "Grid: Enter new action | s new time block | c new task" ++ term.line_end ++
            "      d delete action | D delete time block | t cycle type" ++ term.line_end ++
            "Task list: j/k or arrows select | Enter schedule task at grid cursor" ++ term.line_end ++
            "           c new task | d delete task | t cycle type | n return to grid" ++ term.line_end ++
            "Entry: Enter submit | Esc/Ctrl-C cancel | Backspace erase | Ctrl-W erase word" ++ term.line_end,
    );
}

fn drawInputUI(writer: *Io.Writer, view_state: *const State) !void {
    const entry = &view_state.entry;
    if (entry.mode == .none) return;

    const prompt = switch (entry.mode) {
        .task => "New task",
        .action => "New action",
        .block => "New scheduled time block",
        .none => unreachable,
    };

    // TODO should probably display an actual cursor here.
    try writer.print(term.line_end ++ "{s}: {s}_" ++ term.line_end ++ "{s}" ++ term.line_end, .{
        prompt,
        entry.buffer[0..entry.length],
        entry.error_message,
    });

    if (entry.mode != .task) {
        try writer.print(" ({d} minutes)", .{
            entry.quarters * 15,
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

fn row(writer: *Io.Writer, hour: u64, cells: [4]grid.Cell, hour_current: bool, config: *const Config) !void {
    const hour_style = if (hour_current)
        term.style_reset ++ term.style_bold ++ term.style_yellow
    else
        term.style_dim;
    try writer.print(
        term.style_dim ++ "│{s}{d:0>2}" ++ term.style_reset ++ term.style_dim ++ "│" ++ term.style_reset,
        .{ hour_style, hour },
    );

    for (cells) |c| {
        try printCell(writer, c, cell_width, config);
        try writer.writeAll(term.style_dim ++ "│" ++ term.style_reset);
    }

    try writer.writeAll(term.line_end);
}

fn printCell(writer: *Io.Writer, cell: grid.Cell, width: u64, config: *const Config) !void {
    const style_code = switch (cell.style) {
        .Action => term.style_bold,
        .Empty, .Block => term.style_reset,
    };

    try writer.writeAll(term.style_reset);
    try writer.writeAll(
        if (cell.selected) term.style_cyan ++ ">" ++ term.style_reset else " ",
    );

    try writer.writeAll(style_code);
    switch (cell.style) {
        .Action => try writer.writeAll(config.color(cell.kind).foreground()),
        .Block => try writer.writeAll(term.Color.bright_black.foreground()),
        .Empty => {},
    }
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

fn drawTaskList(writer: *Io.Writer, view_state: *const State, schedule_state: *const schedule.Schedule, config: *const Config) !void {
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

        try writer.print("{s}{s}" ++ term.style_reset ++ term.line_end, .{
            config.color(task.kind()).foreground(), task.name(),
        });
    }
}

fn drawGrid(writer: *Io.Writer, view_state: *const State, schedule_state: *const schedule.Schedule, config: *const Config, current: date.Current) !void {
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
        try row(writer, hour, hour_cells, hour_current, config);
    }

    try writer.writeAll(term.style_dim ++ "└──┴───────────────────┴───────────────────┴───────────────────┴───────────────────┘" ++ term.style_reset ++ term.line_end);
    try drawGridSummary(writer, view_state, schedule_state, cells, config);
}

fn drawGridSummary(writer: *Io.Writer, view_state: *const State, schedule_state: *const schedule.Schedule, cells: grid.Grid, config: *const Config) !void {
    const totals = try grid.allocationMinutes(view_state.day_view_current, schedule_state);
    var percentages: [std.meta.tags(schedule.Type).len]u16 = undefined;
    var totals_width: u64 = percentages.len - 1; // Spaces between buckets.
    for (totals, &percentages) |minutes, *percent| {
        percent.* = @intCast((@as(u32, minutes) * 100 + 720) / 1440);
        totals_width += if (percent.* == 100) @as(u64, 4) else if (percent.* >= 10) 3 else 2;
    }
    const position = view_state.cursor_grid_position;
    const cell = cells[position / grid.columns][position % grid.columns];
    const grid_width: u64 = 4 + grid.columns * (cell_width + 3);
    try drawGridDescription(writer, cell, grid_width - totals_width - 1, config);
    try writer.writeAll(" ");
    for (std.meta.tags(schedule.Type), percentages, 0..) |kind, percent, index| {
        if (index != 0) try writer.writeAll(" ");
        try writer.print("{s}{d}%" ++ term.style_reset, .{
            config.color(@tagName(kind)).foreground(), percent,
        });
    }
    try writer.writeAll(term.line_end);
}

fn drawGridDescription(writer: *Io.Writer, cell: grid.Cell, width: u64, config: *const Config) !void {
    var buffer: [1024]u8 = undefined;
    const description = if (cell.style == .Empty) "" else try std.fmt.bufPrint(&buffer, "{s} ({s})", .{ cell.name, cell.kind });
    var length = @min(description.len, width);
    while (length > 0 and length < description.len and description[length] & 0xc0 == 0x80)
        length -= 1;
    if (cell.style == .Action) try writer.writeAll(term.style_bold);
    if (cell.style != .Empty) {
        const color = if (cell.style == .Block) term.Color.bright_black else config.color(cell.kind);
        try writer.writeAll(color.foreground());
    }
    try writer.print("{0s:<[1]}" ++ term.style_reset, .{ description[0..length], width });
}

test "t cycles the visible entity from any occupied quarter and wraps" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};
    try events.createBlock(std.testing.io, .{
        .name = "block",
        .when = .{ .start = "0900".*, .end = "1000".* },
    });
    try events.createAction(std.testing.io, .{
        .name = "action",
        .when = .{
            .start = .{ .date = "2026-06-04", .time = "0900".* },
            .end = .{ .date = "2026-06-04", .time = "0930".* },
        },
    });
    var view: State = .{
        .day_view_current = try date.parse("2026-06-04"),
        .cursor_grid_position = 21, // Continuation at 09:15, over a block.
    };
    const intent = view.commands.actionForKey(.{ .byte = 't' });
    try std.testing.expectEqualStrings("wealth", events.actions()[0].kind());
    for ([_][]const u8{ "study", "fun", "void", "social", "health", "wealth" }) |expected| {
        view.dirty = false;
        try performAction(std.testing.io, &view, events, intent);
        try std.testing.expectEqualStrings(expected, events.actions()[0].kind());
        try std.testing.expectEqualStrings("wealth", events.blocks()[0].kind());
        const cells = try grid.display(view, events);
        try std.testing.expectEqualStrings(expected, cells[5][0].kind);
        try std.testing.expectEqualStrings(expected, cells[5][1].kind);
        try std.testing.expect(view.dirty);
        try std.testing.expectEqual(@as(u32, 21), view.cursor_grid_position);
    }
    view.cursor_grid_position = 22; // Block only at 09:30.
    try performAction(std.testing.io, &view, events, intent);
    try std.testing.expectEqualStrings("study", events.blocks()[0].kind());
    try std.testing.expectEqualStrings("wealth", events.actions()[0].kind());

    view.cursor_grid_position = 0;
    view.dirty = false;
    try performAction(std.testing.io, &view, events, intent);
    try std.testing.expect(!view.dirty);
    view.view_current = .debug;
    view.cursor_grid_position = 21;
    try performAction(std.testing.io, &view, events, intent);
    try std.testing.expect(!view.dirty);
}

test "t cycles only the selected task and ignores empty lists" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};
    var view: State = .{ .day_view_current = 0, .view_current = .task };
    try performAction(std.testing.io, &view, events, .cycle_type);
    try std.testing.expect(!view.dirty);
    try events.createTask(std.testing.io, .{ .name = "first" });
    try events.createTask(std.testing.io, .{ .name = "second" });
    view.cursor_task_position = 1;
    try performAction(std.testing.io, &view, events, .cycle_type);
    try std.testing.expectEqualStrings("wealth", events.tasks()[0].kind());
    try std.testing.expectEqualStrings("study", events.tasks()[1].kind());
    try std.testing.expect(view.dirty);
}

test "configured type colors reach grid labels, continuations and task text" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};
    try events.createBlock(std.testing.io, .{
        .name = "block",
        .type = "fun",
        .when = .{ .start = "0900".*, .end = "1000".* },
    });
    try events.createAction(std.testing.io, .{
        .name = "action",
        .type = "health",
        .when = .{
            .start = .{ .date = "2026-06-04", .time = "0900".* },
            .end = .{ .date = "2026-06-04", .time = "0930".* },
        },
    });
    try events.createTask(std.testing.io, .{ .name = "task", .type = "wealth" });
    const config: Config = .{ .colors = .{ .white, .red, .bright_magenta, .cyan, .yellow, .bright_red } };
    var view: State = .{ .day_view_current = try date.parse("2026-06-04") };
    var buffer: [32 * 1024]u8 = undefined;
    var writer = Io.Writer.fixed(&buffer);
    try draw(&writer, &view, events, &config, .{ .day = 0, .hour = 0 });
    const frame = writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, frame, term.style_bold ++ "\x1b[31maction") != null);
    try std.testing.expect(std.mem.indexOf(u8, frame, term.style_bold ++ "\x1b[31m-") != null);
    try std.testing.expect(std.mem.indexOf(u8, frame, term.style_reset ++ "\x1b[90mblock") != null);
    try std.testing.expect(std.mem.indexOf(u8, frame, "\x1b[33mblock") == null);
    view.view_current = .task;
    writer.end = 0;
    try draw(&writer, &view, events, &config, .{ .day = 0, .hour = 0 });
    try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), "\x1b[95mtask" ++ term.style_reset) != null);
}

test "compact footer aligns descriptions and colored totals on one row" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};
    const name = "a longer action name than a grid cell";
    try events.createBlock(std.testing.io, .{
        .name = "pencilled in",
        .type = "fun",
        .when = .{ .start = "0900".*, .end = "1000".* },
    });
    try events.createAction(std.testing.io, .{
        .name = name,
        .type = "health",
        .when = .{
            .start = .{ .date = "2026-06-04", .time = "0900".* },
            .end = .{ .date = "2026-06-04", .time = "0930".* },
        },
    });
    try events.createAction(std.testing.io, .{
        .name = "void",
        .type = "void",
        .when = .{
            .start = .{ .date = "2026-06-04", .time = "0200".* },
            .end = .{ .date = "2026-06-04", .time = "0215".* },
        },
    });
    const config: Config = .{};
    var view: State = .{ .day_view_current = try date.parse("2026-06-04") };
    const cases = [_]struct { position: u32, style: []const u8, description: []const u8 }{
        .{ .position = 20, .style = term.style_bold ++ "\x1b[32m", .description = name ++ " (health)" },
        .{ .position = 21, .style = term.style_bold ++ "\x1b[32m", .description = name ++ " (health)" },
        .{ .position = 22, .style = "\x1b[90m", .description = "pencilled in (fun)" },
        .{ .position = 0, .style = "", .description = "" },
    };
    for (cases) |item| {
        view.cursor_grid_position = item.position;
        var buffer: [1024]u8 = undefined;
        var writer = Io.Writer.fixed(&buffer);
        try drawGridSummary(&writer, &view, events, try grid.display(view, events), &config);
        var expected_buffer: [1024]u8 = undefined;
        var expected = Io.Writer.fixed(&expected_buffer);
        try expected.writeAll(item.style);
        try expected.print("{0s:<[1]}" ++ term.style_reset ++ " ", .{ item.description, @as(u64, 66) });
        try expected.writeAll("\x1b[35m0%" ++ term.style_reset ++ " " ++
            "\x1b[32m2%" ++ term.style_reset ++ " " ++
            "\x1b[37m0%" ++ term.style_reset ++ " " ++
            "\x1b[36m0%" ++ term.style_reset ++ " " ++
            "\x1b[94m0%" ++ term.style_reset ++ " " ++
            "\x1b[31m1%" ++ term.style_reset ++ term.line_end);
        try std.testing.expectEqualStrings(expected.buffered(), writer.buffered());
    }
}

test "blocks stay gray for every type and footer descriptions fit without splitting UTF-8" {
    const config: Config = .{};
    for (std.meta.tags(schedule.Type)) |kind| {
        var buffer: [256]u8 = undefined;
        var writer = Io.Writer.fixed(&buffer);
        try printCell(&writer, .{ .label = "block", .style = .Block, .kind = @tagName(kind) }, cell_width, &config);
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), "\x1b[90mblock") != null);
        writer.end = 0;
        try drawGridDescription(&writer, .{
            .label = "",
            .name = "123456789é",
            .style = .Block,
            .kind = @tagName(kind),
        }, 10, &config);
        try std.testing.expectEqualStrings("\x1b[90m123456789 " ++ term.style_reset, writer.buffered());
    }
}

test "new actions inherit the starting block type, including beneath actions and overnight" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};
    try events.createBlock(std.testing.io, .{
        .name = "morning",
        .type = "health",
        .when = .{ .start = "0900".*, .end = "1000".* },
    });
    try events.createBlock(std.testing.io, .{
        .name = "later overlap",
        .type = "study",
        .when = .{ .start = "0930".*, .end = "1030".* },
    });
    try events.createBlock(std.testing.io, .{
        .name = "overnight",
        .type = "fun",
        .when = .{ .start = "2200".*, .end = "0500".* },
    });
    try events.createAction(std.testing.io, .{
        .name = "existing action",
        .type = "void",
        .when = .{
            .start = .{ .date = "2026-06-04", .time = "0915".* },
            .end = .{ .date = "2026-06-04", .time = "0930".* },
        },
    });
    const cases = [_]struct { position: u32, quarters: u32 = 1, kind: []const u8 }{
        .{ .position = 20, .kind = "health" },
        .{ .position = 21, .quarters = 4, .kind = "health" },
        .{ .position = 22, .kind = "study" },
        .{ .position = 26, .kind = "wealth" },
        .{ .position = 0, .kind = "fun" },
        .{ .position = 4, .kind = "wealth" },
    };
    for (cases) |item| {
        var view: State = .{
            .day_view_current = try date.parse("2026-06-04"),
            .cursor_grid_position = item.position,
            .commands = .{ .count = item.quarters },
        };
        try performAction(std.testing.io, &view, events, .create_action);
        for ("new action") |byte| _ = view.entry.handleKey(.{ .byte = byte });
        try submitEntry(&view, events, std.testing.io);
        try std.testing.expectEqualStrings(item.kind, events.actions()[events.actions_count - 1].kind());
        try std.testing.expectEqual(.none, view.entry.mode);
        try std.testing.expect(view.dirty);
    }
    try std.testing.expectEqualStrings("health", events.blocks()[0].kind());
    try std.testing.expectEqualStrings("study", events.blocks()[1].kind());
}

test "entry submission preserves text on failure and closes only on success" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};
    var view: State = .{
        .day_view_current = 0,
        .cursor_grid_position = grid.cell_count - 1,
        .commands = .{ .count = 2 },
    };

    try performAction(std.testing.io, &view, events, .create_action);
    try std.testing.expectEqual(@as(u32, 0), view.commands.count);
    try std.testing.expectEqual(@as(u32, 2), view.entry.quarters);
    _ = view.entry.handleKey(.{ .byte = ' ' });
    try submitEntry(&view, events, std.testing.io);
    try std.testing.expectEqualStrings("Entry a name", view.entry.error_message);
    try std.testing.expectEqual(.action, view.entry.mode);
    try std.testing.expect(!view.dirty);

    for (" write tests  ") |byte| _ = view.entry.handleKey(.{ .byte = byte });
    try std.testing.expectEqual(.submit, view.entry.handleKey(.{ .byte = '\r' }));
    try std.testing.expectEqual(@as(u64, 0), events.actions_count);
    try submitEntry(&view, events, std.testing.io);
    try std.testing.expectEqualStrings("InvalidDuration", view.entry.error_message);
    try std.testing.expectEqualStrings("  write tests  ", view.entry.buffer[0..view.entry.length]);
    try std.testing.expectEqual(.action, view.entry.mode);
    try std.testing.expect(!view.dirty);

    view.cursor_grid_position = 0;
    try submitEntry(&view, events, std.testing.io);
    try std.testing.expectEqual(@as(u64, 1), events.actions_count);
    try std.testing.expectEqualStrings("write tests", events.actions()[0].name());
    try std.testing.expectEqualStrings("0430", &events.actions()[0].when.end.time);
    try std.testing.expectEqual(.none, view.entry.mode);
    try std.testing.expectEqual(@as(u16, 0), view.entry.length);
    try std.testing.expectEqualStrings("", view.entry.error_message);
    try std.testing.expect(view.dirty);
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
        try printCell(&writer, .{ .label = case.label, .style = .Empty }, cell_width, &.{});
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

test "help toggles in every view and entry mode without changing interaction state" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};
    const config: Config = .{};
    var buffer: [32 * 1024]u8 = undefined;
    var writer = Io.Writer.fixed(&buffer);

    for ([_]View{ .default, .task, .debug }) |view_current| {
        for ([_]input.Entry.Mode{ .none, .task, .action, .block }) |mode| {
            var view: State = .{
                .day_view_current = 0,
                .view_current = view_current,
                .cursor_grid_position = 21,
                .commands = .{ .count = 3, .pending_g = true },
            };
            if (mode != .none) {
                view.entry.begin(mode, 2);
                for ("draft") |byte| _ = view.entry.handleKey(.{ .byte = byte });
            }

            try std.testing.expect(!handleHelpKey(&view, .up));
            try std.testing.expect(!handleHelpKey(&view, .{ .byte = 'c' }));
            for ([_]bool{ true, false }) |visible| {
                try std.testing.expect(handleHelpKey(&view, .{ .byte = '?' }));
                try std.testing.expectEqual(visible, view.help_visible);
                writer.end = 0;
                try draw(&writer, &view, events, &config, .{ .day = 0, .hour = 9 });
                const heading = term.style_bold ++ "Keybindings";
                try std.testing.expectEqual(visible, std.mem.indexOf(u8, writer.buffered(), heading) != null);
                try std.testing.expectEqual(view_current, view.view_current);
                try std.testing.expectEqual(mode, view.entry.mode);
                try std.testing.expectEqual(@as(u32, 21), view.cursor_grid_position);
                try std.testing.expectEqual(@as(u32, 3), view.commands.count);
                try std.testing.expect(view.commands.pending_g);
                try std.testing.expect(!view.dirty);
                if (mode != .none)
                    try std.testing.expectEqualStrings("draft", view.entry.buffer[0..view.entry.length]);
            }
        }
    }
}

test "c creates tasks from empty and populated task lists" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};

    var view: State = .{
        .day_view_current = 0,
        .view_current = .task,
        .cursor_grid_position = 21,
    };

    for (0..2) |index| {
        const intent = view.commands.actionForKey(.{ .byte = 'c' });
        try performAction(std.testing.io, &view, events, intent);
        try std.testing.expectEqual(.task, view.entry.mode);

        // Empty submissions keep the prompt open without creating a task.
        try submitEntry(&view, events, std.testing.io);
        try std.testing.expectEqual(@as(u64, @intCast(index)), events.tasks_count);
        try std.testing.expectEqual(.task, view.entry.mode);
        try std.testing.expectEqualStrings("Entry a name", view.entry.error_message);

        for ("new task") |byte| _ = view.entry.handleKey(.{ .byte = byte });
        try std.testing.expectEqual(.submit, view.entry.handleKey(.{ .byte = '\r' }));
        try submitEntry(&view, events, std.testing.io);

        try std.testing.expectEqual(@as(u64, @intCast(index + 1)), events.tasks_count);
        try std.testing.expectEqualStrings("new task", events.tasks()[index].name());
        try std.testing.expectEqual(.none, view.entry.mode);
        try std.testing.expectEqual(View.task, view.view_current);
        try std.testing.expectEqual(@as(u32, 21), view.cursor_grid_position);
        try std.testing.expect(view.dirty);
    }
}

test "l toggles between the grid and task list without moving the grid cursor" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};

    var view: State = .{
        .day_view_current = 0,
        .cursor_grid_position = 21,
    };
    const intent = view.commands.actionForKey(.{ .byte = 'l' });

    try performAction(std.testing.io, &view, events, intent);
    try std.testing.expectEqual(View.task, view.view_current);
    try std.testing.expectEqual(@as(u32, 21), view.cursor_grid_position);

    try performAction(std.testing.io, &view, events, intent);
    try std.testing.expectEqual(View.default, view.view_current);
    try std.testing.expectEqual(@as(u32, 21), view.cursor_grid_position);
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

    try events.createTask(std.testing.io, .{ .name = "review PR", .type = "health" });
    const id = events.tasks()[0].id;

    var view: State = .{
        .day_view_current = try date.parse("2026-06-04"),
        .view_current = .task,
        .cursor_grid_position = 21, // 09:15
        .commands = .{ .count = 3 },
    };

    try performAction(std.testing.io, &view, events, .create_action);

    try std.testing.expectEqual(@as(u64, 0), events.tasks_count);
    try std.testing.expectEqual(@as(u64, 1), events.actions_count);

    const action = &events.actions()[0];
    try std.testing.expectEqualDeep(id, action.id);
    try std.testing.expectEqualStrings("review PR", action.name());
    try std.testing.expectEqualStrings("health", action.kind());
    try std.testing.expectEqualStrings("0915", &action.when.start.time);
    try std.testing.expectEqual(View.default, view.view_current);
    try std.testing.expect(view.dirty);
}

test "gg jumps to the top or a counted hour while preserving the column" {
    const events = try std.testing.allocator.create(schedule.Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};

    const cases = [_]struct { keys: []const u8, hour: u32 }{
        .{ .keys = "gg", .hour = grid.view_start_hour },
        .{ .keys = "9gg", .hour = 9 },
        .{ .keys = "12gg", .hour = 12 },
        .{ .keys = "21gg", .hour = 21 },
        .{ .keys = "1gg", .hour = grid.view_start_hour },
        .{ .keys = "65535gg", .hour = grid.view_start_hour + grid.rows - 1 },
    };
    for (cases) |case| {
        for (0..grid.columns) |column| {
            var view: State = .{
                .day_view_current = 0,
                .cursor_grid_position = @intCast(2 * grid.columns + column),
            };
            for (case.keys) |byte| {
                const key: input.Key = .{ .byte = byte };
                if (view.commands.consumeCount(key) != .ignored) continue;
                try performAction(std.testing.io, &view, events, view.commands.actionForKey(key));
            }
            const expected: u32 = @intCast((case.hour - grid.view_start_hour) * grid.columns + column);
            try std.testing.expectEqual(expected, view.cursor_grid_position);
            try std.testing.expectEqual(@as(u32, 0), view.commands.count);
            try std.testing.expect(!view.commands.pending_g);
        }
    }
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
            .commands = .{ .count = case.count },
        };

        try performAction(std.testing.io, &view, events, case.intent);

        try std.testing.expectEqual(case.expected, view.cursor_grid_position);
        try std.testing.expectEqual(@as(u32, 0), view.commands.count);
    }
}
