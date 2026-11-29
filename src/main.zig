const std = @import("std");
const quarter_master = @import("quarter_master");

pub fn main(init: std.process.Init) !void {
    // TODO my understanding this is not optimised but quick to get going?
    const allocator = init.arena.allocator();

    const io = init.io;
    // const args = try init.minimal.args.toSlice(allocator);
    const config = try quarter_master.config.load(allocator, io, init.environ_map.get("HOME"));

    const schedule = quarter_master.schedule.load(allocator, io, config.schedule_file) catch |err| {
        switch (err) {
            error.UnknownField => std.debug.print(
                "Invalid schedule file '{s}': unrecognized JSON field.\n",
                .{config.schedule_file},
            ),
            else => std.debug.print(
                "Could not load schedule file '{s}': {s}\n",
                .{ config.schedule_file, @errorName(err) },
            ),
        }
        std.process.exit(1);
    };

    // TODO load schedule
    //
    // TODO draw initial TUI
    // also needs to setup raw mode with exit recovery
    //
    // listen to input separately

    std.debug.print("config: {any}\n", .{config});
    std.debug.print("schedule actions: {any}\n", .{schedule.actions()});
    std.debug.print("schedule blocks: {any}\n", .{schedule.blocks()});
}
