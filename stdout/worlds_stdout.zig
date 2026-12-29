// An Io that sends what the program writes to stdout or stderr as @stdout_written
// events on the calls pipe, with the line of main.zig that wrote it.
// bin/build-program.sh builds the program with worlds_root.zig as its root, which
// gives this Io to std.debug.print and to a `main` that takes std.process.Init.
const std = @import("std");
const Io = std.Io;

const threaded = Io.Threaded.global_single_threaded;
const inner: Io = threaded.io();

var calls: ?Io.File = null;
var opened = false;

/// Set once the program is crashing, so a panic's or an error's report reaches stderr as it is.
pub var crashing = false;

fn pipe() ?Io.File {
    if (opened) return calls;
    opened = true;
    const path = threaded.environ.process_environ.getPosix("INTEROP_CALLS") orelse return null;
    calls = Io.Dir.cwd().openFile(inner, path, .{ .mode = .write_only }) catch null;
    return calls;
}

fn escape(w: *Io.Writer, text: []const u8) void {
    for (text) |c| switch (c) {
        '\t' => w.writeAll("\\t") catch {},
        '\n' => w.writeAll("\\n") catch {},
        '\r' => w.writeAll("\\r") catch {},
        '\\' => w.writeAll("\\\\") catch {},
        else => w.writeByte(c) catch {},
    };
}

// The line of main.zig that is running, from the first frame in main.zig on the stack.
var symbols: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
fn callerLine() ?u64 {
    defer _ = symbols.reset(.retain_capacity);
    const a = symbols.allocator();
    var addresses: [64]usize = undefined;
    const trace = std.debug.captureCurrentStackTrace(.{}, &addresses);
    const info = std.debug.getSelfDebugInfo() catch return null;
    for (trace.return_addresses) |ra| {
        var found: std.ArrayList(std.debug.Symbol) = .empty;
        info.getSymbols(inner, a, a, ra - 1, false, &found) catch continue;
        for (found.items) |s| {
            const loc = s.source_location orelse continue;
            if (std.mem.eql(u8, std.fs.path.basename(loc.file_name), "main.zig")) return loc.line;
        }
    }
    return null;
}

fn send(f: Io.File, text: []const u8) void {
    if (text.len == 0) return;
    var buf: [16384]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    w.writeAll("@stdout_written\t") catch {};
    if (callerLine()) |l| w.print("{d}", .{l}) catch {};
    w.writeByte('\t') catch {};
    escape(&w, text);
    w.writeByte('\n') catch {};
    f.writeStreamingAll(inner, w.buffered()) catch {};
}

// std.debug.print writes its text in pieces while it holds the stderr lock, so the
// pieces are kept here and sent as one event when it lets go.
var held: [4096]u8 = undefined;
var held_len: usize = 0;
var lock_depth: usize = 0;

fn hold(f: Io.File, text: []const u8) void {
    if (lock_depth == 0) return send(f, text);
    var rest = text;
    while (rest.len > 0) {
        if (held_len == held.len) {
            send(f, held[0..held_len]);
            held_len = 0;
        }
        const n = @min(rest.len, held.len - held_len);
        @memcpy(held[held_len..][0..n], rest[0..n]);
        held_len += n;
        rest = rest[n..];
    }
}

fn isOutput(file: Io.File) bool {
    return file.handle == 1 or file.handle == 2;
}

fn gather(buf: []u8, header: []const u8, data: []const []const u8, splat: usize) []const u8 {
    var w: Io.Writer = .fixed(buf);
    w.writeAll(header) catch {};
    for (data[0 .. data.len - 1]) |d| w.writeAll(d) catch {};
    for (0..splat) |_| w.writeAll(data[data.len - 1]) catch {};
    return w.buffered();
}

fn operate(userdata: ?*anyopaque, op: Io.Operation) Io.Cancelable!Io.Operation.Result {
    switch (op) {
        .file_write_streaming => |o| if (!crashing and isOutput(o.file)) {
            if (pipe()) |f| {
                var buf: [8192]u8 = undefined;
                const bytes = gather(&buf, o.header, o.data, o.splat);
                hold(f, bytes);
                return .{ .file_write_streaming = bytes.len };
            }
        },
        else => {},
    }
    return inner.vtable.operate(userdata, op);
}

fn writePositional(userdata: ?*anyopaque, file: Io.File, header: []const u8, data: []const []const u8, splat: usize, offset: u64) Io.File.WritePositionalError!usize {
    if (!crashing and isOutput(file)) {
        if (pipe()) |f| {
            var buf: [8192]u8 = undefined;
            const bytes = gather(&buf, header, data, splat);
            hold(f, bytes);
            return bytes.len;
        }
    }
    return inner.vtable.fileWritePositional(userdata, file, header, data, splat, offset);
}

fn lockStderr(userdata: ?*anyopaque, mode: ?Io.Terminal.Mode) Io.Cancelable!Io.LockedStderr {
    const ls = try inner.vtable.lockStderr(userdata, mode);
    lock_depth += 1;
    // The stderr writer keeps the Io it was made with, so point it at this one.
    ls.file_writer.io = io;
    return ls;
}

fn tryLockStderr(userdata: ?*anyopaque, mode: ?Io.Terminal.Mode) Io.Cancelable!?Io.LockedStderr {
    const ls = (try inner.vtable.tryLockStderr(userdata, mode)) orelse return null;
    lock_depth += 1;
    ls.file_writer.io = io;
    return ls;
}

fn unlockStderr(userdata: ?*anyopaque) void {
    inner.vtable.unlockStderr(userdata);
    if (lock_depth > 0) lock_depth -= 1;
    if (lock_depth == 0 and held_len > 0) {
        if (pipe()) |f| send(f, held[0..held_len]);
        held_len = 0;
    }
}

// A panic and a segfault both call this before they write their report.
fn crashHandler(userdata: ?*anyopaque) void {
    if (!crashing and held_len > 0) {
        if (pipe()) |f| send(f, held[0..held_len]);
        held_len = 0;
    }
    crashing = true;
    inner.vtable.crashHandler(userdata);
}

const vtable: Io.VTable = blk: {
    var v = inner.vtable.*;
    v.operate = operate;
    v.fileWritePositional = writePositional;
    v.lockStderr = lockStderr;
    v.tryLockStderr = tryLockStderr;
    v.unlockStderr = unlockStderr;
    v.crashHandler = crashHandler;
    break :blk v;
};

pub const io: Io = .{ .userdata = threaded, .vtable = &vtable };

/// The same Io for a different Threaded, such as the one in std.process.Init.
pub fn wrap(other: Io) Io {
    return .{ .userdata = other.userdata, .vtable = &vtable };
}
