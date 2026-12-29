// Writes a copy of a student's main.zig with calls to worlds_trace.zig, so the
// program reports each line it runs and each variable it changes.
//
// Usage: rewrite <main.zig> <traced main.zig> [<line>,<line>...]
//
// Every line stays where it was, so stack traces and world calls keep their lines.
// The line call for a statement goes at the end of the token before it, which is
// usually on the line above, so the statement's own columns don't move either.
// The optional list names lines where only line calls are added: the build passes
// it when a traced copy didn't compile, naming the lines the compiler blamed.
const std = @import("std");
const Ast = std.zig.Ast;

// Inserts at the same place go in order of `prio`, then in the order they were made.
// 0: what the code before this place changed, 1: a closing brace, 2: the next line's call.
const Insert = struct { at: u32, prio: u8, order: u32, text: []const u8 };

var tree: Ast = undefined;
var inserts: std.ArrayList(Insert) = .empty;
var discarded: std.StringHashMapUnmanaged(void) = .empty;
var imports: std.StringHashMapUnmanaged(void) = .empty;
var plain_lines: std.AutoHashMapUnmanaged(u32, void) = .empty;
var gpa: std.mem.Allocator = undefined;
var counter: u32 = 0;
var rounds: u32 = 0;

fn lineOf(tok: Ast.TokenIndex) u32 {
    return @intCast(tree.tokenLocation(0, tok).line + 1);
}

fn fmt(comptime format: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(gpa, format, args) catch @panic("out of memory");
}

fn add(at: u32, prio: u8, text: []const u8) void {
    if (text.len == 0) return;
    counter += 1;
    inserts.append(gpa, .{ .at = at, .prio = prio, .order = counter, .text = text }) catch @panic("out of memory");
}

fn tokenEnd(tok: Ast.TokenIndex) u32 {
    return tree.tokenStart(tok) + @as(u32, @intCast(tree.tokenSlice(tok).len));
}

// Where a call that must run just before `tok` goes: straight after the token before it.
fn justBefore(tok: Ast.TokenIndex) u32 {
    if (tok == 0) return tree.tokenStart(tok);
    // A multiline string's line runs to the end of the line, so code can't follow it there.
    if (tree.tokenTag(tok - 1) == .multiline_string_literal_line) return tree.tokenStart(tok);
    return tokenEnd(tok - 1);
}

// The first token of the line that `tok` is on.
fn lineStart(tok: Ast.TokenIndex) Ast.TokenIndex {
    var t = tok;
    while (t > 0 and lineOf(t - 1) == lineOf(tok)) t -= 1;
    return t;
}

// Whether anything on the line before `tok` calls a function, as in `maze.move(); maze.move();`.
// Each such call gets its own step, so the line is sent again after it.
fn callBefore(tok: Ast.TokenIndex) bool {
    var t = lineStart(tok);
    while (t < tok) : (t += 1) {
        if (tree.tokenTag(t) == .identifier and tree.tokenTag(t + 1) == .l_paren) return true;
    }
    return false;
}

// A statement's line is sent if it starts its line, or if a call came before it on its line.
fn sendsLine(tok: Ast.TokenIndex) bool {
    return lineStart(tok) == tok or callBefore(tok);
}

fn lineCall(l: u32) []const u8 {
    return fmt(" worlds_trace.line({d});", .{l});
}

fn skipped(l: u32, name: []const u8) bool {
    return plain_lines.contains(l) or discarded.contains(name) or std.mem.eql(u8, name, "_");
}

fn setCall(l: u32, name: []const u8) []const u8 {
    if (skipped(l, name)) return "";
    return fmt(" worlds_trace.set({d}, \"{s}\", {s});", .{ l, name, name });
}

fn touchedCall(l: u32, name: []const u8) []const u8 {
    if (skipped(l, name) or imports.contains(name)) return "";
    return fmt(" worlds_trace.touched({d}, \"{s}\", {s});", .{ l, name, name });
}

// The variable at the root of `a`, `a[i]`, `a.b`, `a.b[i].c`, `a.*` or `a[1..]`.
fn rootName(node: Ast.Node.Index) ?[]const u8 {
    var n = node;
    while (true) switch (tree.nodeTag(n)) {
        .identifier => return tree.tokenSlice(tree.nodeMainToken(n)),
        .array_access => n = tree.nodeData(n).node_and_node[0],
        .field_access => n = tree.nodeData(n).node_and_token[0],
        .deref => n = tree.nodeData(n).node,
        .slice_open => n = tree.nodeData(n).node_and_node[0],
        .slice, .slice_sentinel => n = tree.nodeData(n).node_and_extra[0],
        else => return null,
    };
}

// The variables that a call could change: its receiver (`list.append(x)`), and the
// arguments that can point into the caller (`fill(&grid)`, `sort(items)`).
fn callTouches(node: Ast.Node.Index, l: u32, out: *std.ArrayList(u8)) void {
    var n = node;
    while (true) switch (tree.nodeTag(n)) {
        .@"try" => n = tree.nodeData(n).node,
        .@"catch", .@"orelse" => n = tree.nodeData(n).node_and_node[0],
        else => break,
    };
    var buf: [1]Ast.Node.Index = undefined;
    const call = tree.fullCall(&buf, n) orelse return;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    if (tree.nodeTag(call.ast.fn_expr) == .field_access) {
        if (rootName(tree.nodeData(call.ast.fn_expr).node_and_token[0])) |name| {
            seen.put(gpa, name, {}) catch {};
            out.appendSlice(gpa, touchedCall(l, name)) catch {};
        }
    }
    for (call.ast.params) |p| {
        const target = if (tree.nodeTag(p) == .address_of) tree.nodeData(p).node else p;
        const name = rootName(target) orelse continue;
        if (seen.contains(name)) continue;
        seen.put(gpa, name, {}) catch {};
        out.appendSlice(gpa, touchedCall(l, name)) catch {};
    }
}

// What a statement changes, as the calls to put after its semicolon.
fn changes(s: Ast.Node.Index) []const u8 {
    const l = lineOf(tree.firstToken(s));
    if (tree.fullVarDecl(s)) |v| {
        if (v.ast.init_node.unwrap()) |init| {
            if (tree.nodeTag(init) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(init)), "undefined")) return "";
        } else return "";
        return setCall(l, tree.tokenSlice(v.ast.mut_token + 1));
    }
    var out: std.ArrayList(u8) = .empty;
    switch (tree.nodeTag(s)) {
        .assign => {
            const lhs, const rhs = tree.nodeData(s).node_and_node;
            if (tree.nodeTag(lhs) == .identifier and std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(lhs)), "_")) {
                callTouches(rhs, l, &out);
            } else if (rootName(lhs)) |name| {
                out.appendSlice(gpa, setCall(l, name)) catch {};
            }
        },
        .assign_add, .assign_sub, .assign_mul, .assign_div, .assign_mod, .assign_add_wrap, .assign_sub_wrap, .assign_mul_wrap, .assign_add_sat, .assign_sub_sat, .assign_mul_sat, .assign_shl, .assign_shl_sat, .assign_shr, .assign_bit_and, .assign_bit_or, .assign_bit_xor => {
            if (rootName(tree.nodeData(s).node_and_node[0])) |name| out.appendSlice(gpa, setCall(l, name)) catch {};
        },
        .assign_destructure => {
            const d = tree.assignDestructure(s);
            for (d.ast.variables) |v| {
                if (tree.fullVarDecl(v)) |vd| {
                    out.appendSlice(gpa, setCall(l, tree.tokenSlice(vd.ast.mut_token + 1))) catch {};
                } else if (rootName(v)) |name| {
                    out.appendSlice(gpa, setCall(l, name)) catch {};
                }
            }
        },
        else => callTouches(s, l, &out),
    }
    return out.items;
}

fn isBlock(n: Ast.Node.Index) bool {
    return switch (tree.nodeTag(n)) {
        .block, .block_semicolon, .block_two, .block_two_semicolon => true,
        else => false,
    };
}

// The calls that set what `|a, b|` or `|*a|` captured.
fn captureSets(payload: ?Ast.TokenIndex, l: u32) []const u8 {
    var t = payload orelse return "";
    var out: std.ArrayList(u8) = .empty;
    while (true) : (t += 1) switch (tree.tokenTag(t)) {
        .identifier => out.appendSlice(gpa, setCall(l, tree.tokenSlice(t))) catch {},
        .comma, .asterisk => {},
        else => break,
    };
    return out.items;
}

// Puts `start` at the start of a body: after its `{`, or in braces added around a
// body that has none. `last` is true for the body that ends the statement, whose
// semicolon goes inside the added braces.
fn bodyStart(n: Ast.Node.Index, header: Ast.TokenIndex, start: []const u8, last: bool) void {
    if (isBlock(n)) {
        add(tokenEnd(tree.nodeMainToken(n)), 0, start);
        return;
    }
    const first = tree.firstToken(n);
    const end = tree.lastToken(n);
    const l = lineOf(first);
    const line = if (l != lineOf(header) or sendsLine(first)) lineCall(l) else "";
    add(tree.tokenStart(first), 1, fmt("{{{s}{s} ", .{ start, line }));
    const set = changes(n);
    if (last and tree.tokenTag(end + 1) == .semicolon) {
        add(tokenEnd(end + 1), 0, set);
        add(tokenEnd(end + 1), 1, " }");
    } else {
        add(tokenEnd(end), 0, fmt(";{s} }}", .{set}));
    }
}

fn ifBodies(f: Ast.full.If, header: Ast.TokenIndex) void {
    const l = lineOf(f.ast.if_token);
    bodyStart(f.ast.then_expr, header, captureSets(f.payload_token, l), f.ast.else_expr == .none);
    const e = f.ast.else_expr.unwrap() orelse return;
    const else_line = lineOf(f.else_token);
    if (tree.fullIf(e)) |inner| {
        // An `else if` on its own line is a step of its own, sent before its condition runs.
        const il = lineOf(inner.ast.if_token);
        if (il != l and !plain_lines.contains(il)) {
            rounds += 1;
            const cond_first = tree.firstToken(inner.ast.cond_expr);
            add(tree.tokenStart(cond_first), 1, fmt("worlds_elif{d}: {{ worlds_trace.line({d}); break :worlds_elif{d} ", .{ rounds, il, rounds }));
            add(tokenEnd(tree.lastToken(inner.ast.cond_expr)), 1, "; }");
        }
        ifBodies(inner, inner.ast.if_token);
    } else {
        bodyStart(e, header, captureSets(f.error_token, else_line), true);
    }
}

fn statement(s: Ast.Node.Index) void {
    const first = tree.firstToken(s);
    const l = lineOf(first);
    switch (tree.nodeTag(s)) {
        .@"comptime", .@"defer", .@"errdefer" => return,
        else => {},
    }
    if (sendsLine(first)) add(justBefore(first), 2, lineCall(l));
    const end = tree.lastToken(s);
    if (tree.tokenTag(end + 1) == .semicolon) add(tokenEnd(end + 1), 0, changes(s));

    if (tree.fullIf(s)) |f| {
        ifBodies(f, f.ast.if_token);
    } else if (tree.fullWhile(s)) |w| {
        // The loop's line is sent again each time it goes round, before the condition
        // runs again: the continue expression is the place for that.
        const cont_line = lineCall(l);
        if (w.ast.cont_expr.unwrap()) |c| {
            add(tree.tokenStart(tree.firstToken(c)), 1, fmt("{{{s} ", .{cont_line}));
            add(tokenEnd(tree.lastToken(c)), 1, fmt(";{s} }}", .{changes(c)}));
        } else {
            var after = tree.lastToken(w.ast.cond_expr) + 1; // the `)`
            if (w.payload_token) |p| {
                after = p;
                while (tree.tokenTag(after) != .pipe) after += 1;
            }
            add(tokenEnd(after), 1, fmt(" : ({s})", .{cont_line[1 .. cont_line.len - 1]}));
        }
        bodyStart(w.ast.then_expr, w.ast.while_token, captureSets(w.payload_token, l), w.ast.else_expr == .none);
    } else if (tree.fullFor(s)) |f| {
        // A flag before the loop tells its body whether it has gone round yet.
        rounds += 1;
        add(justBefore(first), 2, fmt(" var worlds_round{d} = false;", .{rounds}));
        const start = fmt(" worlds_trace.round({d}, &worlds_round{d});{s}", .{ l, rounds, captureSets(f.payload_token, l) });
        bodyStart(f.ast.then_expr, f.ast.for_token, start, f.ast.else_expr == .none);
    } else if (tree.fullSwitch(s)) |sw| {
        const sl = lineOf(sw.ast.switch_token);
        for (sw.ast.cases) |c| {
            const case = tree.fullSwitchCase(c).?;
            const body = case.ast.target_expr;
            const bl = lineOf(tree.firstToken(body));
            const sets = captureSets(case.payload_token, bl);
            if (isBlock(body)) {
                add(tokenEnd(tree.nodeMainToken(body)), 0, sets);
            } else {
                // A switch that is a statement gives no value, so each prong can be a block.
                const line = if (bl != sl) lineCall(bl) else "";
                add(tree.tokenStart(tree.firstToken(body)), 1, fmt("{{{s}{s} ", .{ line, sets }));
                add(tokenEnd(tree.lastToken(body)), 1, "; }");
            }
        }
    }
}

pub fn main(init: std.process.Init) !void {
    gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len < 3) {
        std.debug.print("usage: rewrite <main.zig> <traced main.zig> [<line>,<line>...]\n", .{});
        std.process.exit(2);
    }
    if (args.len > 3) {
        var it = std.mem.tokenizeScalar(u8, args[3], ',');
        while (it.next()) |n| try plain_lines.put(gpa, try std.fmt.parseInt(u32, n, 10), {});
    }
    const source = try std.Io.Dir.cwd().readFileAllocOptions(init.io, args[1], gpa, .unlimited, .of(u8), 0);
    tree = try Ast.parse(gpa, source, .{ .recover = false });
    if (tree.errors.len > 0) return error.ParseFailed;

    // `_ = x;` is an error once anything else reads x, so those names are left alone.
    var i: Ast.TokenIndex = 0;
    while (i + 3 < tree.tokens.len) : (i += 1) {
        if (std.mem.eql(u8, tree.tokenSlice(i), "_") and tree.tokenTag(i + 1) == .equal and
            tree.tokenTag(i + 2) == .identifier and tree.tokenTag(i + 3) == .semicolon)
            try discarded.put(gpa, tree.tokenSlice(i + 2), {});
        // A call through `maze` or `std` can't change them.
        if (tree.tokenTag(i) == .keyword_const and tree.tokenTag(i + 1) == .identifier and
            tree.tokenTag(i + 2) == .equal and tree.tokenTag(i + 3) == .builtin and
            std.mem.eql(u8, tree.tokenSlice(i + 3), "@import"))
            try imports.put(gpa, tree.tokenSlice(i + 1), {});
    }

    for (0..tree.nodes.len) |n_index| {
        const n: Ast.Node.Index = @enumFromInt(n_index);
        var buf: [2]Ast.Node.Index = undefined;
        if (tree.blockStatements(&buf, n)) |stmts| {
            for (stmts) |s| statement(s);
        }
        if (tree.nodeTag(n) == .fn_decl) {
            var pbuf: [1]Ast.Node.Index = undefined;
            const proto = tree.fullFnProto(&pbuf, tree.nodeData(n).node_and_node[0]).?;
            const lbrace = tree.nodeMainToken(tree.nodeData(n).node_and_node[1]);
            const l = lineOf(proto.ast.fn_token);
            var it = proto.iterate(&tree);
            while (it.next()) |p| {
                if (p.comptime_noalias != null) continue;
                if (p.anytype_ellipsis3) |t| if (tree.tokenTag(t) == .ellipsis3) continue;
                if (p.name_token) |nt| add(tokenEnd(lbrace), 0, setCall(l, tree.tokenSlice(nt)));
            }
        }
    }

    std.mem.sort(Insert, inserts.items, {}, struct {
        fn lt(_: void, a: Insert, b: Insert) bool {
            if (a.at != b.at) return a.at < b.at;
            if (a.prio != b.prio) return a.prio < b.prio;
            return a.order < b.order;
        }
    }.lt);

    var out: std.ArrayList(u8) = .empty;
    var pos: u32 = 0;
    for (inserts.items) |ins| {
        try out.appendSlice(gpa, source[pos..ins.at]);
        try out.appendSlice(gpa, ins.text);
        pos = ins.at;
    }
    try out.appendSlice(gpa, source[pos..]);
    try out.appendSlice(gpa, "\nconst worlds_trace = @import(\"worlds_trace.zig\");\n");
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[2], .data = out.items });
}
