// Terminal output sequences. Keep input escape-sequence decoding in the TUI.
pub const Color = enum(u8) {
    black,
    red,
    green,
    yellow,
    blue,
    magenta,
    cyan,
    white,
    bright_black,
    bright_red,
    bright_green,
    bright_yellow,
    bright_blue,
    bright_magenta,
    bright_cyan,
    bright_white,

    pub fn foreground(self: Color) []const u8 {
        return switch (self) {
            inline else => |color| "\x1b[" ++ switch (@backingInt(color)) {
                0...7 => std.fmt.comptimePrint("{d}", .{30 + @backingInt(color)}),
                8...15 => std.fmt.comptimePrint("{d}", .{90 + @backingInt(color) - 8}),
                else => unreachable,
            } ++ "m",
        };
    }
};

const std = @import("std");
pub const style_reset = "\x1b[0m";
pub const style_bold = "\x1b[1m";
pub const style_dim = "\x1b[2m";
pub const style_cyan = "\x1b[36m";
pub const style_yellow = "\x1b[33m";

pub const cursor_hide = "\x1b[?25l";
pub const cursor_show = "\x1b[?25h";
pub const cursor_home = "\x1b[H";
pub const erase_line_end = "\x1b[K";
pub const erase_screen_end = "\x1b[J";

// Erase old trailing text before advancing; CR makes column zero explicit.
pub const line_end = erase_line_end ++ "\r\n";
pub const frame_begin = cursor_hide ++ cursor_home ++ style_reset;
pub const frame_end = style_reset ++ erase_screen_end;
pub const restore = style_reset ++ cursor_show;
