// In Quarter Master we have a concept of actions, you have planned to take and
// time blocks which are allocations of what you would normally do in a give
// time frame.
//
// i.e You may have a Study block planned from 13:00 -> 14:00 but it could
// contain 4 study actions.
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
const date = @import("date.zig");
const identifier = @import("id.zig");

const actions_name_length_max = 256;
const actions_amount_max = 4096;
const blocks_name_length_max = 256;
const blocks_amount_max = 4096;
const tasks_name_length_max = 256;
const tasks_amount_max = 4096;
const type_length_max = 256;
const state_file_size_max = 1024 * 1024; // 1mb

pub const Id = identifier.Id;

pub const Type = enum(u8) {
    social,
    health,
    wealth,
    study,
    fun,
    void,

    pub fn next(current: []const u8) Type {
        const kind = std.meta.stringToEnum(Type, current) orelse return .wealth;
        return @fromBackingInt(@intCast((@backingInt(kind) + 1) % std.meta.tags(Type).len));
    }
};

const Action = struct {
    id: Id,
    name_buffer: [actions_name_length_max]u8 = undefined,
    name_length: u16 = 0,
    when: TimeRange,
    type_buffer: [type_length_max]u8 = undefined,
    type_length: u16 = 0,

    pub fn name(self: *const Action) []const u8 {
        return self.name_buffer[0..self.name_length];
    }

    pub fn kind(self: *const Action) []const u8 {
        return self.type_buffer[0..self.type_length];
    }
};

const TimeBlock = struct {
    id: Id,
    name_buffer: [actions_name_length_max]u8 = undefined,
    name_length: u16 = 0,
    when: RecurringTimeRange,
    type_buffer: [type_length_max]u8 = undefined,
    type_length: u16 = 0,

    pub fn name(self: *const TimeBlock) []const u8 {
        return self.name_buffer[0..self.name_length];
    }

    pub fn kind(self: *const TimeBlock) []const u8 {
        return self.type_buffer[0..self.type_length];
    }
};

const Task = struct {
    id: Id,
    name_buffer: [tasks_name_length_max]u8 = undefined,
    name_length: u16 = 0,
    type_buffer: [type_length_max]u8 = undefined,
    type_length: u16 = 0,

    pub fn name(self: *const Task) []const u8 {
        return self.name_buffer[0..self.name_length];
    }

    pub fn kind(self: *const Task) []const u8 {
        return self.type_buffer[0..self.type_length];
    }
};

const InputTask = struct {
    id: ?Id = null,
    name: []const u8,
    type: []const u8 = "wealth",
};

const InputDateTime = struct {
    date: []const u8,
    time: Time,
};

const InputTimeRange = struct {
    start: InputDateTime,
    end: InputDateTime,
};

const InputAction = struct {
    id: ?Id = null,
    name: []const u8,
    when: InputTimeRange,
    type: []const u8 = "wealth",
};

const InputTimeBlock = struct {
    id: ?Id = null,
    name: []const u8,
    when: RecurringTimeRange,
    type: []const u8 = "wealth",
};

const InputSchedule = struct {
    actions: []const InputAction = &.{},
    blocks: []const InputTimeBlock = &.{},
    tasks: []const InputTask = &.{},
};

pub const Schedule = struct {
    actions_buffer: [actions_amount_max]Action = undefined,
    actions_count: u64 = 0,

    blocks_buffer: [blocks_amount_max]TimeBlock = undefined,
    blocks_count: u64 = 0,

    tasks_buffer: [tasks_amount_max]Task = undefined,
    tasks_count: u64 = 0,

    pub fn createAction(self: *Schedule, io: Io, input: InputAction) !void {
        if (self.actions_count >= self.actions_buffer.len)
            return error.TooManyActions;
        if (input.name.len == 0 or input.name.len > actions_name_length_max)
            return error.InvalidName;
        if (input.type.len == 0 or input.type.len > type_length_max)
            return error.InvalidType;

        const start_date = try date.parse(input.when.start.date);
        const end_date = try date.parse(input.when.end.date);

        const action = &self.actions_buffer[self.actions_count];
        action.id = input.id orelse try identifier.generate(io);

        @memcpy(action.name_buffer[0..input.name.len], input.name);
        action.name_length = @intCast(input.name.len);

        @memcpy(action.type_buffer[0..input.type.len], input.type);
        action.type_length = @intCast(input.type.len);

        action.when = .{
            .start = .{ .date = start_date, .time = input.when.start.time },
            .end = .{ .date = end_date, .time = input.when.end.time },
        };

        self.actions_count += 1;
    }

    pub fn deleteAction(self: *Schedule, id: Id) bool {
        for (self.actions_buffer[0..self.actions_count], 0..) |*action, index| {
            // TODO lookup will optimise this iteration and DLL?
            if (!std.mem.eql(u8, &action.id, &id)) continue;

            // shift remaining records
            var next = index;
            while (next + 1 < self.actions_count) : (next += 1) {
                self.actions_buffer[next] = self.actions_buffer[next + 1];
            }

            self.actions_count -= 1;
            self.actions_buffer[self.actions_count] = undefined;
            return true;
        }

        return false;
    }

    pub fn deleteTask(self: *Schedule, id: Id) bool {
        for (self.tasks_buffer[0..self.tasks_count], 0..) |*action, index| {
            if (!std.mem.eql(u8, &action.id, &id)) continue;

            var next = index;
            while (next + 1 < self.tasks_count) : (next += 1) {
                self.tasks_buffer[next] = self.tasks_buffer[next + 1];
            }

            self.tasks_count -= 1;
            self.tasks_buffer[self.tasks_count] = undefined;
            return true;
        }

        return false;
    }

    pub fn deleteBlock(self: *Schedule, id: Id) bool {
        for (self.blocks_buffer[0..self.blocks_count], 0..) |*block, index| {
            // TODO lookup will optimise this iteration and DLL?
            if (!std.mem.eql(u8, &block.id, &id)) continue;

            // shift remaining records
            var next = index;
            while (next + 1 < self.blocks_count) : (next += 1) {
                self.blocks_buffer[next] = self.blocks_buffer[next + 1];
            }

            self.blocks_count -= 1;
            self.blocks_buffer[self.blocks_count] = undefined;
            return true;
        }

        return false;
    }

    pub fn createBlock(self: *Schedule, io: Io, input: InputTimeBlock) !void {
        if (self.blocks_count >= self.blocks_buffer.len) return error.TooManyBlocks;
        if (input.name.len == 0) return error.InvalidName;
        if (input.name.len > blocks_name_length_max) return error.InvalidName;
        if (input.type.len == 0) return error.InvalidType;
        if (input.type.len > type_length_max) return error.InvalidType;

        const block = &self.blocks_buffer[self.blocks_count];
        block.id = input.id orelse try identifier.generate(io);
        block.when = input.when;

        @memcpy(block.name_buffer[0..input.name.len], input.name);
        block.name_length = @intCast(input.name.len);

        @memcpy(block.type_buffer[0..input.type.len], input.type);
        block.type_length = @intCast(input.type.len);

        self.blocks_count += 1;
    }

    pub fn createTask(self: *Schedule, io: Io, input: InputTask) !void {
        if (self.tasks_count >= self.tasks_buffer.len) return error.TooManyTasks;
        if (input.name.len == 0) return error.InvalidName;
        if (input.name.len > tasks_name_length_max) return error.InvalidName;

        if (input.type.len == 0 or input.type.len > type_length_max)
            return error.InvalidType;

        const task = &self.tasks_buffer[self.tasks_count];
        task.id = input.id orelse try identifier.generate(io);

        @memcpy(task.name_buffer[0..input.name.len], input.name);
        task.name_length = @intCast(input.name.len);
        @memcpy(task.type_buffer[0..input.type.len], input.type);
        task.type_length = @intCast(input.type.len);

        self.tasks_count += 1;
    }

    pub fn scheduleTask(
        self: *Schedule,
        io: Io,
        id: Id,
        when: InputTimeRange,
    ) !void {
        for (self.tasks()) |*task| {
            if (!std.mem.eql(u8, &task.id, &id)) continue;

            try self.createAction(io, .{
                .id = task.id,
                .name = task.name(),
                .type = task.kind(),
                .when = when,
            });

            const removed = self.deleteTask(id);
            std.debug.assert(removed);
            return;
        }

        return error.TaskNotFound;
    }

    pub fn cycleType(self: *Schedule, id: Id) bool {
        inline for (.{
            self.actions_buffer[0..self.actions_count],
            self.blocks_buffer[0..self.blocks_count],
            self.tasks_buffer[0..self.tasks_count],
        }) |records| {
            for (records) |*record| {
                if (!std.mem.eql(u8, &record.id, &id)) continue;
                const kind = @tagName(Type.next(record.kind()));
                @memcpy(record.type_buffer[0..kind.len], kind);
                record.type_length = @intCast(kind.len);
                return true;
            }
        }
        return false;
    }

    pub fn actions(self: *const Schedule) []const Action {
        return self.actions_buffer[0..self.actions_count];
    }

    pub fn blocks(self: *const Schedule) []const TimeBlock {
        return self.blocks_buffer[0..self.blocks_count];
    }

    pub fn tasks(self: *const Schedule) []const Task {
        return self.tasks_buffer[0..self.tasks_count];
    }
};

const Time = [4]u8;

const DateTime = struct {
    date: u32, // "YYYY-mm-dd" format
    time: Time,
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

pub fn save(
    self: *const Schedule,
    io: Io,
    dir: Io.Dir,
    path: []const u8,
) !void {
    var atomic = try dir.createFileAtomic(
        io,
        path,
        .{ .replace = true },
    );
    defer atomic.deinit(io);

    var buffer: [4096]u8 = undefined;
    var output = atomic.file.writer(io, &buffer);

    try writeJson(self, &output.interface);

    if (output.logicalPos() > state_file_size_max)
        return error.FileTooLarge;

    try output.interface.flush();
    try atomic.file.sync(io);
    try atomic.replace(io);
}

pub fn load(self: *Schedule, allocator: std.mem.Allocator, io: Io, path: []const u8) !void {
    self.* = .{};

    const dir = Io.Dir.cwd();
    const bytes = dir.readFileAlloc(io, path, allocator, .limited(state_file_size_max)) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer allocator.free(bytes);
    try parse(self, allocator, io, bytes);
}

fn parse(self: *Schedule, allocator: std.mem.Allocator, io: Io, bytes: []const u8) !void {
    if (bytes.len > state_file_size_max) return error.FileTooLarge;
    const parsed = try std.json.parseFromSlice(InputSchedule, allocator, bytes, .{});
    defer parsed.deinit();

    const schedule = parsed.value;
    if (schedule.actions.len > actions_amount_max) return error.TooManyActions;

    for (schedule.actions) |action| try self.createAction(io, action);
    for (schedule.blocks) |block| try self.createBlock(io, block);
    for (schedule.tasks) |task| try self.createTask(io, task);
}

pub fn writeJson(self: *const Schedule, writer: *Io.Writer) !void {
    var json: std.json.Stringify = .{
        .writer = writer,
        .options = .{ .whitespace = .indent_2 },
    };

    try json.beginObject();

    try json.objectField("actions");
    try json.beginArray();
    for (self.actions()) |*action| {
        const start_date = date.text(action.when.start.date);
        const end_date = date.text(action.when.end.date);

        try json.write(InputAction{
            .id = action.id,
            .name = action.name(),
            .type = action.kind(),
            .when = .{
                .start = .{
                    .date = &start_date,
                    .time = action.when.start.time,
                },
                .end = .{
                    .date = &end_date,
                    .time = action.when.end.time,
                },
            },
        });
    }
    try json.endArray();

    try json.objectField("blocks");
    try json.beginArray();
    for (self.blocks()) |*block| {
        try json.write(InputTimeBlock{
            .id = block.id,
            .name = block.name(),
            .type = block.kind(),
            .when = block.when,
        });
    }
    try json.endArray();

    try json.objectField("tasks");
    try json.beginArray();
    for (self.tasks()) |*task| {
        try json.write(InputTask{
            .id = task.id,
            .name = task.name(),
            .type = task.kind(),
        });
    }
    try json.endArray();

    try json.endObject();
    try writer.writeByte('\n');
}

test "entropy failure does not create schedule records" {
    const events = try std.testing.allocator.create(Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};

    try std.testing.expectError(error.EntropyUnavailable, events.createTask(Io.failing, .{ .name = "task" }));
    try std.testing.expectError(error.EntropyUnavailable, events.createBlock(Io.failing, .{
        .name = "block",
        .when = .{ .start = "0900".*, .end = "1000".* },
    }));
    try std.testing.expectError(error.EntropyUnavailable, events.createAction(Io.failing, .{
        .name = "action",
        .when = .{
            .start = .{ .date = "2026-06-04", .time = "0900".* },
            .end = .{ .date = "2026-06-04", .time = "0930".* },
        },
    }));
    try std.testing.expectEqual(@as(u64, 0), events.tasks_count);
    try std.testing.expectEqual(@as(u64, 0), events.blocks_count);
    try std.testing.expectEqual(@as(u64, 0), events.actions_count);
}

test "generated ids survive JSON round trips without requiring entropy" {
    const source = try std.testing.allocator.create(Schedule);
    defer std.testing.allocator.destroy(source);
    source.* = .{};
    const target = try std.testing.allocator.create(Schedule);
    defer std.testing.allocator.destroy(target);
    target.* = .{};

    try source.createTask(std.testing.io, .{ .name = "task", .type = "health" });
    try source.createBlock(std.testing.io, .{
        .name = "block",
        .type = "fun",
        .when = .{ .start = "0900".*, .end = "1000".* },
    });
    try source.createAction(std.testing.io, .{
        .name = "action",
        .type = "study",
        .when = .{
            .start = .{ .date = "2026-06-04", .time = "0900".* },
            .end = .{ .date = "2026-06-04", .time = "0930".* },
        },
    });

    var buffer: [4096]u8 = undefined;
    var writer = Io.Writer.fixed(&buffer);
    try writeJson(source, &writer);
    try parse(target, std.testing.allocator, Io.failing, writer.buffered());
    try std.testing.expectEqual(@as(u64, 1), target.tasks_count);
    try std.testing.expectEqual(@as(u64, 1), target.blocks_count);
    try std.testing.expectEqual(@as(u64, 1), target.actions_count);
    try std.testing.expectEqualDeep(source.tasks()[0].id, target.tasks()[0].id);
    try std.testing.expectEqualDeep(source.blocks()[0].id, target.blocks()[0].id);
    try std.testing.expectEqualDeep(source.actions()[0].id, target.actions()[0].id);
    try std.testing.expectEqualStrings("health", target.tasks()[0].kind());
    try std.testing.expectEqualStrings("fun", target.blocks()[0].kind());
    try std.testing.expectEqualStrings("study", target.actions()[0].kind());
}

test "untyped tasks default to wealth and invalid types do not create tasks" {
    const events = try std.testing.allocator.create(Schedule);
    defer std.testing.allocator.destroy(events);
    events.* = .{};
    try parse(events, std.testing.allocator, Io.failing,
        \\{"tasks":[{"id":"00000000-0000-0000-0000-000000000001","name":"legacy"}]}
    );
    try std.testing.expectEqualStrings("wealth", events.tasks()[0].kind());
    try std.testing.expectError(error.InvalidType, events.createTask(Io.failing, .{ .name = "empty", .type = "" }));
    const oversized: [type_length_max + 1]u8 = @splat('x');
    try std.testing.expectError(error.InvalidType, events.createTask(Io.failing, .{ .name = "oversized", .type = &oversized }));
    try std.testing.expectEqual(@as(u64, 1), events.tasks_count);
    try std.testing.expectEqual(Type.wealth, Type.next("unknown"));
    try std.testing.expect(!events.cycleType("00000000-0000-0000-0000-000000000002".*));
}
