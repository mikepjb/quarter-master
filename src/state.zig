const std = @import("std");
const date = @import("date.zig");

pub const View = enum {
    default, // the main grid + unscheduled tasks view
    task,
    debug, // prints debug info
};

pub const EntryMode = enum {
    none,
    action,
    block, // a.k.a scheduled time block
    task,
};

pub const State = struct {
    cursor_grid_position: u32 = 0,
    cursor_task_position: u32 = 0,
    day_view_current: u32,
    view_current: View = .default,

    entry_mode: EntryMode = .none,
    entry_buffer: [256]u8 = undefined,
    entry_length: u16 = 0,
    entry_error: []const u8 = "",
    entry_quarters: u32 = 1,

    save_error: []const u8 = "", // TODO possibly combine with 'notice'
    notice: []const u8 = "",

    // multi-stage input state
    input_pending_g: bool = false,
    input_command_count: u32 = 0,

    dirty: bool = false, // whether this has been modified and in-theory does
                         // not match what is on disk.


    pub fn init(io: std.Io) !State {
        return .{
            .day_view_current = try date.today(io),
        };
    }
};

