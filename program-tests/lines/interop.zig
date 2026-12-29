const std = @import("std");

const Pipes = struct {
    calls: std.Io.File,
    replies: std.Io.File.Reader,
};

var pipes: ?Pipes = null;
var replies_buffer: [4096]u8 = undefined;
var kept: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
var symbols: std.heap.ArenaAllocator = .init(std.heap.page_allocator);

/// Sends a call with the line of the student's code that made it, and returns the reply's value.
/// `return_address` is where the world's function returns to, which is in the student's code.
/// The value lasts until the next call.
pub fn exec(name: []const u8, return_address: usize, args: anytype) []const u8 {
    const io = std.Options.debug_io;
    const open = if (pipes) |*open| open else connect(io);

    var buffer: [4096]u8 = undefined;
    var call: std.Io.Writer = .fixed(&buffer);
    call.print("{s}\t{d}", .{ name, line(io, return_address) }) catch stop(1);
    inline for (args) |arg| {
        const format = switch (@typeInfo(@TypeOf(arg))) {
            .int, .comptime_int => "\t{d}",
            .bool => "\t{}",
            else => "\t{s}",
        };
        call.print(format, .{arg}) catch stop(1);
    }
    call.writeByte('\n') catch stop(1);
    return send(io, open, call.buffered());
}

/// Copies a reply's value, so that it lasts until the program ends.
pub fn keep(value: []const u8) []const u8 {
    return kept.allocator().dupe(u8, value) catch stop(1);
}

fn send(io: std.Io, open: *Pipes, call: []const u8) []const u8 {
    open.calls.writeStreamingAll(io, call) catch stop(1);
    const reply = (open.replies.interface.takeDelimiter('\n') catch stop(1)) orelse stop(1);

    const tab = std.mem.indexOfScalar(u8, reply, '\t');
    const status = reply[0 .. tab orelse reply.len];
    if (std.mem.eql(u8, status, "ok")) return if (tab) |at| reply[at + 1 ..] else "";
    stop(if (std.mem.eql(u8, status, "done")) 0 else 1);
}

// Zig runs no code before main, so the first call opens the pipes.
fn connect(io: std.Io) *Pipes {
    const environ = std.Options.debug_threaded_io.?.environ.process_environ;
    const calls = environ.getPosix("INTEROP_CALLS");
    const replies = environ.getPosix("INTEROP_REPLIES");
    if (calls == null or replies == null) {
        std.debug.print("INTEROP_CALLS and INTEROP_REPLIES must name the two pipes.\n", .{});
        stop(1);
    }
    const calls_file = std.Io.Dir.cwd().openFile(io, calls.?, .{ .mode = .write_only }) catch stop(1);
    const replies_file = std.Io.Dir.cwd().openFile(io, replies.?, .{}) catch stop(1);
    pipes = .{ .calls = calls_file, .replies = replies_file.readerStreaming(io, &replies_buffer) };
    _ = send(io, &pipes.?, "program_started\t0\n");
    return &pipes.?;
}

// Zig has no way to pass the caller's line to a function, so this looks the
// return address up in the program's own debug information.
fn line(io: std.Io, return_address: usize) u64 {
    defer _ = symbols.reset(.retain_capacity);
    const info = std.debug.getSelfDebugInfo() catch return 0;
    var found: std.ArrayList(std.debug.Symbol) = .empty;
    // The return address is the instruction after the call, which can belong to the next line.
    info.getSymbols(io, symbols.allocator(), symbols.allocator(), return_address - 1, false, &found) catch return 0;
    if (found.items.len == 0) return 0;
    const location = found.items[0].source_location orelse return 0;
    return location.line;
}

// exit doesn't unwind, so the student's code can't catch it and none of its defers run.
fn stop(code: u8) noreturn {
    std.process.exit(code);
}
