// grid.zig is responsible for taking state and producing output that is ready
// to display. The response should be an array of arrays (since we print the
// grid row by row) so that it is easy to pass into the TUI renderer.

const std = @import("std");
const schedule = @import("schedule.zig");
const state = @import("state.zig");

pub const CellStyle = enum {
    Empty,
    Action,
    Block,
    Selected,
};

// TODO pub for now?
pub const Cell = struct {
    label: []const u8,
    style: CellStyle,
};

const rows = 18; // 0400-2100
const columns = 4; // 4 quarters in an hour

// TODO should probably come from config
const view_start_hour = 4;

pub const Grid = [18][4]Cell;

pub fn display(day: [10]u8, view_state: state.State, schedule_state: schedule.Schedule) !Grid {
    _ = view_state;

    var grid: Grid = .{};

    // write actions
    // then write blocks placing around actions i.e next block if taken
    for (schedule_state.actions) |a| {
        if (a.when.start.date == day) {
            const start_time = a.when.start.time;
            std.debug.assert(start_time.len == 4);
            const start_hour = try std.fmt.parseInt(u64, start_time[0..2], 10);
            const start_minute = try std.fmt.parseInt(u64, start_time[2..4], 10);

            if (start_hour > 24) return error.InvalidTimeHour;
            if (start_minute != 0 or
                start_minute != 15 or
                start_minute != 30 or
                start_minute != 45)
                return error.InvalidTimeMinuteNonQuarterly;


            grid[start_hour - view_start_hour][start_minute / 4] = .{ .label = a.name, .style = .Action };
        }
    }

    return grid;
}

// TODO let's write our first test here, nice and functional!
