// In Quarter Master we have a concept of actions, you have planned to take and
// time blocks which are allocations of what you would normally do in a give
// time frame.
//
// i.e You may have a Work block planned from 13:00 -> 14:00 but it could
// contain 4 work actions.
//
// N.B we're practicing tiger style, so all memory should be pre-allocated. IF
// we hit the max slots for an action/block we should start archiving the oldest
// items. This seems like extra work and honestly it is up front an extra
// concern (i.e in a dynamic memory world you just add to the heap until you
// have a problem) but this way hopefully, at least in a larger scale
// application we avoid one more edge case in production - there will never be a
// situation where we hold more actions/blocks than we've been able to test for
// prior to release.

const std = @import("std");
const Io = std.Io;

const actions_name_length_max = 256;
const actions_amount_max = 4096;
const blocks_name_length_max = 256;
const blocks_amount_max = 4096;
const state_file_size_max = 1024 * 1024; // 1mb

const Action = struct {
    id: u64,
    name: []const u8,
    when: TimeRange,
    type: []const u8 = "work",
};

const TimeBlock = struct {
    id: u64,
    name: []const u8,
    when: RecurringTimeRange,
    type: []const u8 = "work",
};

pub const Schedule = struct {
    actions_buffer: [actions_amount_max]Action = undefined,
    actions_count: u64 = 0,

    blocks_buffer: [blocks_amount_max]TimeBlock = undefined,
    blocks_count: u64 = 0,

    pub fn createAction(self: *Schedule, action: Action) !void {
        if (self.actions_count >= self.actions_buffer.len) return error.TooManyActions;
        if (action.name.len == 0) return error.InvalidName;
        if (action.name.len > actions_name_length_max) return error.InvalidName;

        // TODO we should write to the file at this point

        self.actions_buffer[self.actions_count] = action;
        self.actions_count += 1;
    }

    pub fn createBlock(self: *Schedule, block: TimeBlock) !void {
        if (self.blocks_count >= self.blocks_buffer.len) return error.TooManyBlocks;
        if (block.name.len == 0) return error.InvalidName;
        if (block.name.len > blocks_name_length_max) return error.InvalidName;

        // TODO we should write to the file at this point

        self.blocks_buffer[self.blocks_count] = block;
        self.blocks_count += 1;
    }

    pub fn actions(self: *const Schedule) []const Action {
        return self.actions_buffer[0..self.actions_count];
    }

    pub fn blocks(self: *const Schedule) []const TimeBlock {
        return self.blocks_buffer[0..self.blocks_count];
    }
};

const ScheduleFile = struct {
    actions: []const Action = &.{},
    blocks: []const TimeBlock = &.{},
};

const Date = struct {
    year: u16,
    month: u8,
    day: u8,
};

const Time = struct {
    minute_of_day: u16,
};

const DateTime = struct {
    date: []const u8,   // "YYYY-mm-dd" format
    minute_of_day: u16, // 0–1439, counted from midnight
};

// N.B end can be before start for recurring events that start on the previous
// day (say 10pm) and end at 4am thw following morning.
const RecurringTimeRange = struct {
    start: Time,
    end: Time, // Exclusive
};

const TimeRange = struct {
    start: DateTime,
    end: DateTime, // Exclusive
};

pub fn load(allocator: std.mem.Allocator, io: Io, path: []const u8) !Schedule {
    const dir = Io.Dir.cwd();
    const bytes = dir.readFileAlloc(io, path, allocator, .limited(state_file_size_max)) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => return err,
    };
    defer allocator.free(bytes);
    return parse(allocator, bytes);
}

fn parse(allocator: std.mem.Allocator, bytes: []const u8) !Schedule {
    if (bytes.len > state_file_size_max) return error.FileTooLarge;
    const parsed = try std.json.parseFromSlice(ScheduleFile, allocator, bytes, .{});
    defer parsed.deinit();

    const schedule = parsed.value;
    if (schedule.actions.len > actions_amount_max) return error.TooManyActions;

    var self: Schedule = .{};

    for (schedule.actions) |action| try self.createAction(action);
    for (schedule.blocks) |block| try self.createBlock(block);

    return self;
}
