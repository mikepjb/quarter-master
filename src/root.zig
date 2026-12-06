const std = @import("std");

// main packages for the application
pub const config = @import("config.zig");
pub const schedule = @import("schedule.zig");
pub const tui = @import("tui.zig");

// minor packages to support the application
pub const date = @import("date.zig");
pub const id = @import("id.zig");

test {
    _ = @import("tui.zig");
    _ = @import("tui/input.zig");
    _ = @import("grid.zig");
    _ = @import("schedule.zig");
    _ = @import("date.zig");
    _ = @import("id.zig");
}
