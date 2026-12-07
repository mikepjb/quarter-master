const std = @import("std");
const date = @import("date.zig");
const grid = @import("grid.zig");
const input = @import("tui/input.zig");

pub const View = enum {
    default, // the main grid + unscheduled tasks view
    task,
    debug, // prints debug info
};

pub const State = struct {
    cursor_grid_position: u32 = 0,
    cursor_task_position: u32 = 0,
    day_view_current: u32,
    view_current: View = .default,
    help_visible: bool = false,

    entry: input.Entry = .{},

    save_error: []const u8 = "", // TODO possibly combine with 'notice'
    notice: []const u8 = "",

    commands: input.Commands = .{},

    dirty: bool = false, // whether this has been modified and in-theory does
    // not match what is on disk.

    pub fn init(io: std.Io) !State {
        return initCurrent(try date.current(io));
    }

    fn initCurrent(current: date.Current) State {
        const minute: u32 = @as(u32, current.hour) * 60 + current.minute;
        const elapsed = minute -| (grid.view_start_hour * 60);
        return .{
            .day_view_current = current.day,
            .cursor_grid_position = @min(elapsed / 15, grid.cell_count - 1),
        };
    }
};

test "startup selects the current quarter clamped to grid boundaries" {
    const cases = [_]struct { hour: u8, minute: u8, position: u32 }{
        .{ .hour = 0, .minute = 0, .position = 0 },
        .{ .hour = 3, .minute = 59, .position = 0 },
        .{ .hour = 4, .minute = 0, .position = 0 },
        .{ .hour = 9, .minute = 14, .position = 20 },
        .{ .hour = 9, .minute = 15, .position = 21 },
        .{ .hour = 9, .minute = 30, .position = 22 },
        .{ .hour = 9, .minute = 45, .position = 23 },
        .{ .hour = 21, .minute = 45, .position = grid.cell_count - 1 },
        .{ .hour = 22, .minute = 0, .position = grid.cell_count - 1 },
        .{ .hour = 23, .minute = 59, .position = grid.cell_count - 1 },
    };

    for (cases) |case| {
        const view = State.initCurrent(.{
            .day = 123,
            .hour = case.hour,
            .minute = case.minute,
        });
        try std.testing.expectEqual(case.position, view.cursor_grid_position);
        try std.testing.expectEqual(@as(u32, 123), view.day_view_current);
        try std.testing.expectEqual(View.default, view.view_current);
    }
}
