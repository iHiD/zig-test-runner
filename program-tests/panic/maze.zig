const std = @import("std");
const interop = @import("interop.zig");

pub noinline fn move() void {
    _ = interop.exec("move", @returnAddress(), .{});
}

pub noinline fn turnLeft() void {
    _ = interop.exec("turn_left", @returnAddress(), .{});
}

pub noinline fn canMove() bool {
    return std.mem.eql(u8, interop.exec("can_move", @returnAddress(), .{}), "true");
}
