// The calls that bin/trace-rewrite puts into a copy of the student's main.zig.
// Each one writes an event to the calls pipe straight away, so the events stay
// in order with the world calls that the interop layer writes to the same pipe.
const std = @import("std");
const Io = std.Io;

const threaded = Io.Threaded.global_single_threaded;
const io: Io = threaded.io();

// After this many lines, the program carries on untraced.
const line_limit = 10_000;

var calls: ?Io.File = null;
var opened = false;
var lines_sent: usize = 0;
var stopped = false;

fn pipe() ?Io.File {
    if (opened) return calls;
    opened = true;
    const path = threaded.environ.process_environ.getPosix("INTEROP_CALLS") orelse return null;
    calls = Io.Dir.cwd().openFile(io, path, .{ .mode = .write_only }) catch null;
    return calls;
}

fn send(bytes: []const u8) void {
    const f = pipe() orelse return;
    f.writeStreamingAll(io, bytes) catch {};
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

pub fn line(n: u32) void {
    if (@inComptime()) return;
    if (stopped) return;
    var buf: [64]u8 = undefined;
    lines_sent += 1;
    if (lines_sent > line_limit) {
        stopped = true;
        send(std.fmt.bufPrint(&buf, "@lines_stopped\t{d}\n", .{n}) catch return);
        return;
    }
    send(std.fmt.bufPrint(&buf, "@line_started\t{d}\n", .{n}) catch return);
}

/// Sends a loop's line each time it goes round, after the first time.
pub fn round(n: u32, started: *bool) void {
    if (@inComptime()) return;
    if (started.*) line(n) else started.* = true;
}

/// Sends the value of a variable that line `n` set.
pub inline fn set(n: u32, comptime name: []const u8, value: anytype) void {
    if (@inComptime()) return;
    if (comptime !shown(@TypeOf(value))) return;
    report(n, name, @frameAddress(), value, false);
}

/// Sends the value of a variable that line `n` may have changed through a call,
/// such as `list.append(x)` or `fill(&grid)`, if the value is different.
pub inline fn touched(n: u32, comptime name: []const u8, value: anytype) void {
    if (@inComptime()) return;
    if (comptime !shown(@TypeOf(value))) return;
    report(n, name, @frameAddress(), value, true);
}

// Types, functions and the standard library's plumbing (an allocator, an Io, a
// writer, std.process.Init) have no value worth showing.
fn shown(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .type, .void, .noreturn, .@"fn", .@"opaque", .frame, .@"anyframe", .undefined => false,
        .pointer => |p| p.size != .one or shown(p.child),
        .@"struct" => !hasPlumbing(T, 2),
        else => true,
    };
}

fn hasPlumbing(comptime T: type, comptime depth: u8) bool {
    switch (@typeInfo(T)) {
        .pointer => |p| return @typeInfo(p.child) == .@"opaque" or @typeInfo(p.child) == .@"fn",
        .optional => |o| return hasPlumbing(o.child, depth),
        .@"struct" => |st| {
            if (depth == 0) return false;
            inline for (st.field_types) |F| {
                if (hasPlumbing(F, depth - 1)) return true;
            }
            return false;
        },
        else => return false,
    }
}

// Bytes show as a string when they are text, and as numbers when they aren't.
fn isText(bytes: []const u8) bool {
    if (!std.unicode.utf8ValidateSlice(bytes)) return false;
    for (bytes) |c| if (c < 0x20 and c != '\n' and c != '\t' and c != '\r') return false;
    return true;
}

// The last value sent for each variable, so `touched` can tell whether it changed.
// A variable is known by its function's frame and its name.
const Seen = struct { frame: usize = 0, name: usize = 0, hash: u64 = 0 };
var seen: [1024]Seen = @splat(.{});

fn report(n: u32, comptime name: []const u8, frame: usize, value: anytype, only_if_changed: bool) void {
    if (stopped) return;
    var vbuf: [1024]u8 = undefined;
    var vw: Io.Writer = .fixed(&vbuf);
    show(&vw, value, 0);
    const text = vw.buffered();

    const hash = std.hash.Wyhash.hash(0, text);
    const slot = &seen[(frame *% 31 +% @intFromPtr(name.ptr)) % seen.len];
    const known = slot.frame == frame and slot.name == @intFromPtr(name.ptr);
    if (only_if_changed and (!known or slot.hash == hash)) return;
    slot.* = .{ .frame = frame, .name = @intFromPtr(name.ptr), .hash = hash };

    var buf: [2048]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    w.print("@variable_changed\t{d}\t" ++ name ++ "\t", .{n}) catch {};
    escape(&w, text);
    w.writeByte('\n') catch {};
    send(w.buffered());
}

fn isString(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |p| switch (p.size) {
            .slice => p.child == u8,
            .one => switch (@typeInfo(p.child)) {
                .array => |a| a.child == u8,
                else => false,
            },
            else => false,
        },
        .array => |a| a.child == u8,
        else => false,
    };
}

fn show(w: *Io.Writer, value: anytype, comptime depth: u8) void {
    const T = @TypeOf(value);
    if (comptime isString(T)) {
        if (isText(value[0..])) {
            w.writeByte('"') catch {};
            w.writeAll(value[0..]) catch {};
            w.writeByte('"') catch {};
        } else w.print("{any}", .{value[0..]}) catch {};
        return;
    }
    switch (@typeInfo(T)) {
        .int, .comptime_int, .float, .comptime_float => w.print("{d}", .{value}) catch {},
        .bool => w.writeAll(if (value) "true" else "false") catch {},
        .null => w.writeAll("null") catch {},
        .optional => if (value) |v| show(w, v, depth) else w.writeAll("null") catch {},
        .error_union => if (value) |v| show(w, v, depth) else |e| w.print("error.{s}", .{@errorName(e)}) catch {},
        .error_set => w.print("error.{s}", .{@errorName(value)}) catch {},
        .enum_literal => w.writeAll("." ++ @tagName(value)) catch {},
        .@"enum" => |e| if (e.mode == .exhaustive) w.print(".{s}", .{@tagName(value)}) catch {} else w.print("{any}", .{value}) catch {},
        // A pointer to one value shows the value, as a parameter such as `self: *Counter` would.
        .pointer => |p| if (p.size == .one and depth == 0) show(w, value.*, depth + 1) else w.print("{any}", .{value}) catch {},
        // An ArrayList shows its items.
        .@"struct" => if (@hasField(T, "items") and @hasField(T, "capacity") and depth < 2)
            show(w, value.items, depth + 1)
        else
            w.print("{any}", .{value}) catch {},
        else => w.print("{any}", .{value}) catch {},
    }
}
