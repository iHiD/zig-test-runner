// The root of a program built by bin/build-program.sh. It runs the student's
// main.zig with worlds_stdout.zig's Io, so each print reaches the calls pipe
// with its line.
const std = @import("std");
const student = @import("main.zig");
const worlds_stdout = @import("worlds_stdout.zig");

pub const std_options_debug_io: std.Io = worlds_stdout.io;

const Main = @typeInfo(@TypeOf(student.main)).@"fn";

pub fn main(init: std.process.Init) Main.return_type.? {
    var wrapped = init;
    wrapped.io = worlds_stdout.wrap(init.io);
    const result = if (Main.param_types.len == 0)
        student.main()
    else if (Main.param_types[0].? == std.process.Init.Minimal)
        student.main(init.minimal)
    else
        student.main(wrapped);
    if (@typeInfo(@TypeOf(result)) == .error_union) {
        // The start code reports an error that main returns, and that report stays on stderr.
        return result catch |err| {
            worlds_stdout.crashing = true;
            return err;
        };
    }
    return result;
}
