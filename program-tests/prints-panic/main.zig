const std = @import("std");

pub fn main() void {
    const steps = [_]u32{ 1, 2 };
    std.debug.print("before", .{});
    var i: usize = 3;
    _ = &i;
    std.debug.print("{d}\n", .{steps[i]});
}
