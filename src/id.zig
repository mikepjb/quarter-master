// Canonical lowercase UUID v4 identifiers, backed by secure randomness.
const std = @import("std");
const Io = std.Io;

pub const Id = [36]u8;

pub fn generate(io: Io) Io.RandomSecureError!Id {
    var bytes: [16]u8 = undefined;
    try io.randomSecure(&bytes);

    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;

    const hex = std.fmt.bytesToHex(bytes, .lower);
    var id: Id = undefined;
    _ = std.fmt.bufPrint(&id, "{s}-{s}-{s}-{s}-{s}", .{
        hex[0..8],
        hex[8..12],
        hex[12..16],
        hex[16..20],
        hex[20..32],
    }) catch unreachable;
    return id;
}

test "generation formats secure random bytes with UUID v4 version and variant bits" {
    const Random = struct {
        fn fill(context: ?*anyopaque, buffer: []u8) Io.RandomSecureError!void {
            const bytes: *const [16]u8 = @ptrCast(context.?);
            @memcpy(buffer, bytes);
        }
    };
    var vtable = Io.failing.vtable.*;
    vtable.randomSecure = Random.fill;
    const cases = [_]struct { bytes: [16]u8, expected: []const u8 }{
        .{ .bytes = @splat(0x00), .expected = "00000000-0000-4000-8000-000000000000" },
        .{ .bytes = @splat(0xff), .expected = "ffffffff-ffff-4fff-bfff-ffffffffffff" },
        .{
            .bytes = .{ 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff },
            .expected = "00112233-4455-4677-8899-aabbccddeeff",
        },
    };
    for (cases) |case| {
        var bytes = case.bytes;
        const id = try generate(.{ .userdata = &bytes, .vtable = &vtable });
        try std.testing.expectEqualStrings(case.expected, &id);
    }
}

test "generation propagates entropy failure" {
    try std.testing.expectError(error.EntropyUnavailable, generate(Io.failing));
}
