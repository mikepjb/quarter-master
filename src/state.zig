const std = @import("std");
const date = @import("date.zig");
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

    entry: input.Entry = .{},

    save_error: []const u8 = "", // TODO possibly combine with 'notice'
    notice: []const u8 = "",

    commands: input.Commands = .{},

    dirty: bool = false, // whether this has been modified and in-theory does
    // not match what is on disk.

    pub fn init(io: std.Io) !State {
        return .{
            .day_view_current = try date.today(io),
        };
    }
};
