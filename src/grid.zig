// grid.zig is responsible for taking state and producing output that is ready
// to display. The response should be an array of arrays (since we print the
// grid row by row) so that it is easy to pass into the TUI renderer.

const std = @import("std");
const schedule = @import("schedule.zig");
const state = @import("state.zig");

// TODO potentially this isn't style but state? or we need something new
// essentially when updating we want to check if the cell is empty before
// writing there. At worst we can just check for an empty .label.
pub const CellStyle = enum {
    Empty,
    Action,
    Block,
};

// TODO pub for now?
pub const Cell = struct {
    label: []const u8,
    style: CellStyle,
    kind: []const u8 = "work",
    selected: bool = false,
    action_id: ?schedule.Id = null,
    block_id: ?schedule.Id = null,
};

pub const rows = 18; // 0400-2100
pub const columns = 4; // 4 quarters in an hour
pub const cell_count = rows * columns;

// TODO should probably come from config
pub const view_start_hour = 4;

pub const Grid = [rows][columns]Cell;

const empty_cell: Cell = .{
    .label = "",
    .style = .Empty,
};

const empty_row: [columns]Cell = @splat(empty_cell);

fn minutes(time: [4]u8) !u32 {
    const hour = try std.fmt.parseInt(u32, time[0..2], 10);
    const minute = try std.fmt.parseInt(u32, time[2..4], 10);

    if (hour >= 24) return error.InvalidTimeHour;
    if (minute >= 60) return error.InvalidTimeMinute;
    if (minute % 15 != 0) return error.InvalidTimeMinuteNonQuarterly;

    return hour * 60 + minute;
}

pub fn display(view_state: state.State, schedule_state: *const schedule.Schedule) !Grid {
    var grid: Grid = @splat(empty_row);

    for (schedule_state.blocks()) |*block| {
        const start = try minutes(block.when.start);
        const end = try minutes(block.when.end);

        for (0..cell_count) |position| {
            const minute: u32 = @intCast(
                view_start_hour * 60 + position * 15,
            );

            const inside = if (start <= end)
                minute >= start and minute < end
            else
                minute >= start or minute < end;

            if (!inside) continue;

            grid[position / columns][position % columns] = .{
                .label = block.name(),
                .style = .Block,
                .kind = block.kind(),
                .block_id = block.id,
            };
        }
    }

    for (schedule_state.actions()) |*action| {
        const start =
            @as(u64, action.when.start.date) * 1440 +
            try minutes(action.when.start.time);

        const end =
            @as(u64, action.when.end.date) * 1440 +
            try minutes(action.when.end.time);

        if (end <= start) return error.InvalidTimeRange;

        for (0..cell_count) |position| {
            const instant =
                @as(u64, view_state.day_view_current) * 1440 +
                view_start_hour * 60 +
                position * 15;

            if (instant < start or instant >= end) continue;

            grid[position / columns][position % columns] = .{
                .label = if (instant == start) action.name() else "-",
                .style = .Action,
                .kind = action.kind(),
                .action_id = action.id,
                .block_id = grid[position / columns][position % columns].block_id,
            };
        }
    }

    const position = view_state.cursor_grid_position;
    std.debug.assert(position < cell_count);

    grid[position / columns][position % columns].selected = true;

    return grid;
}

test "places an action in its quarter-hour cell" {
    var events: schedule.Schedule = .{};
    try events.createAction(std.testing.io, .{
        .id = "00000000-0000-0000-0000-000000000001".*,
        .name = "review PR",
        .when = .{
            .start = .{
                .date = "2026-06-03",
                .time = "0915".*,
            },
            .end = .{
                .date = "2026-06-03",
                .time = "0930".*,
            },
        },
    });

    const view: state.State = .{
        .day_view_current = try @import("date.zig").parse("2026-06-03"),
    };

    const result = try display(view, &events);

    // 09:15 = fifth row after 04:00, second quarter.
    try std.testing.expectEqualStrings("review PR", result[5][1].label);
    try std.testing.expectEqual(CellStyle.Action, result[5][1].style);
    try std.testing.expectEqual(CellStyle.Empty, result[5][0].style);
}
