const std = @import("std");
const maze = @import("maze.zig");

pub fn main() void {
    maze.move();
    maze.turnLeft();
    if (maze.canMove()) {
        maze.move();
    }
    std.debug.print("Finished\n", .{});
}
