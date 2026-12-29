const std = @import("std");
const maze = @import("maze.zig");

fn first(steps: []const u32) u32 {
    return steps[3];
}

fn count(steps: []const u32) u32 {
    return first(steps) + 1;
}

pub fn main() void {
    maze.move();
    const steps = [_]u32{ 1, 2 };
    std.debug.print("{d}\n", .{count(&steps)});
}
