const std = @import("std");
const quarter_master = @import("quarter_master");

pub fn main(init: std.process.Init) !void {
    // TODO my understanding this is not optimised but quick to get going?
    const allocator = init.arena.allocator();

    const io = init.io;
    // const args = try init.minimal.args.toSlice(allocator);
    const config = try quarter_master.config.load(allocator, io, init.environ_map.get("HOME"));
    // const schedule = try quarter_master.schedule.load(allocator, io, config.schedule_file);

    return quarter_master.tui.run(allocator, io, &config);
    // TODO draw initial TUI
    // also needs to setup raw mode with exit recovery
    //
    // listen to input separately

    // TODO re-enable with debug flag
    // std.debug.print("config: {any}\n", .{config});
    // std.debug.print("schedule actions: {any}\n", .{schedule.actions()});
    // std.debug.print("schedule blocks: {any}\n", .{schedule.blocks()});
}
