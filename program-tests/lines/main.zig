const std = @import("std");
const maze = @import("maze.zig");

fn walk(steps: u32) u32 {
    var moved: u32 = 0;
    for (0..steps) |_| {
        maze.move();
        moved += 1;
    }
    return moved;
}

pub fn main() void {
    const moved = walk(2);
    var turns: u32 = 0;
    while (maze.canMove()) : (turns += 1) {
        maze.turnLeft(); maze.turnLeft();
        if (turns == 1) break;
    }
    var path: [3]u8 = .{ 1, 2, 3 };
    path[1] = 7;
    std.debug.print("{d} {d} {any}\n", .{ moved, turns, path });
}
