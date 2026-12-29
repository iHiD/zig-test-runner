const std = @import("std");
const maze = @import("maze.zig");

fn greet(name: []const u8) []const u8 {
    std.debug.print("hello {s}\n", .{name});
    return name;
}

pub fn main(init: std.process.Init) !void {
    maze.move();
    std.debug.print("{s} moved\n", .{greet("bob")});
    const print = std.debug.print;
    print("a tab\there\n", .{});
    var buffer: [64]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    try stdout.interface.print("to stdout\n", .{});
    try stdout.interface.flush();
}
