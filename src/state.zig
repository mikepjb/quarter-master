const std = @import("std");
const date = @import("date.zig");

pub const View = enum {
    default, // the main grid + unscheduled tasks view
    debug, // prints debug info
};

pub const State = struct {
    cursor_grid_position: u32 = 0,
    day_view_current: u32,
    view_current: View = .default,

    pub fn init(io: std.Io) !State {
        return .{
            .day_view_current = try date.today(io),
        };
    }
};

