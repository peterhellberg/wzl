//! Tiny wsl-inspired whitespace linter for Zig sources.
//!
//! Works on `zig fmt` output: a statement's continuation lines are indented
//! deeper than its first line, and its closing line (`}`, `};`, `});`, ...)
//! returns to the first line's indent. Each statement is compared with the
//! previous statement at the same indent in the same block, so multi-line
//! statements are judged by what they are, not by their last line. Comments
//! and string contents are ignored, and a blank line that a rule asks for
//! goes above any comment attached to the statement.

const std = @import("std");

const Rule = enum {
    after_defer,
    after_block,
    after_inline_control,
    after_switch,
    after_decl,
    after_assign,
    after_expr,
    before_return,
    before_control,
};

/// What a statement is, judged by its first line.
const Kind = enum {
    const_decl, // const x = ...
    var_decl, // var x = ...
    assign, // x = ..., x += ..., _ = ...
    expr, // calls, try ..., @builtin(...), unreachable
    control, // if/for/while/switch statements
    branch, // return, break, continue
    deferral, // defer, errdefer
    other, // fn/test/pub declarations, container fields, labels, prongs
};

const Finding = struct {
    /// Line of the statement that should be separated from the one above.
    line: usize,
    /// Line to insert the blank line before (above any attached comments).
    insert_before: usize,
    rule: Rule,
};

fn starts(line: []const u8, prefix: []const u8) bool {
    return std.mem.startsWith(u8, line, prefix);
}

fn ends(line: []const u8, suffix: []const u8) bool {
    return std.mem.endsWith(u8, line, suffix);
}

fn indent(line: []const u8) usize {
    var n: usize = 0;

    while (n < line.len and line[n] == ' ') : (n += 1) {}

    return n;
}

fn isIdentChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// The code part of a trimmed line: trailing `//` comments removed and
/// string and character literal contents blanked, so keyword checks don't
/// match text inside them.
fn codePart(allocator: std.mem.Allocator, line: []const u8) ![]const u8 {
    var out = try allocator.dupe(u8, line);
    var i: usize = 0;

    while (i < out.len) : (i += 1) {
        const c = out[i];

        if (c == '/' and i + 1 < out.len and out[i + 1] == '/') {
            return std.mem.trimEnd(u8, out[0..i], " \t");
        }

        if (c != '"' and c != '\'') continue;

        i += 1;

        while (i < out.len and out[i] != c) : (i += 1) {
            if (out[i] == '\\' and i + 1 < out.len) {
                out[i] = '_';
                i += 1;
            }

            out[i] = '_';
        }
    }

    return out;
}

/// Strips a leading `label: ` and `inline `.
fn withoutPrefixes(line: []const u8) []const u8 {
    var rest = line;
    var n: usize = 0;

    while (n < rest.len and isIdentChar(rest[n])) : (n += 1) {}

    if (n > 0 and starts(rest[n..], ": ")) rest = rest[n + 2 ..];

    if (starts(rest, "inline ")) rest = rest["inline ".len..];

    return rest;
}

fn isControl(line: []const u8) bool {
    const rest = withoutPrefixes(line);

    return starts(rest, "if ") or starts(rest, "for ") or starts(rest, "while ") or starts(rest, "switch ");
}

fn isDecl(line: []const u8) bool {
    return starts(line, "const ") or starts(line, "var ");
}

/// Operators that assign. Comparisons (`==`, `!=`, `<=`, `>=`) are not here.
const assign_ops = [_][]const u8{
    "=",   "+=",  "-=",  "*=",  "/=",  "%=",  "|=",  "&=",  "^=",
    "<<=", ">>=", "+%=", "-%=", "*%=", "+|=", "-|=", "*|=", "<<|=",
};

const Span = struct { start: usize, end: usize };

/// Position of the assignment operator in `line`, or null. Only an operator
/// surrounded by spaces counts, as `zig fmt` writes them.
fn assignOp(line: []const u8) ?Span {
    var i: usize = 1;

    while (i + 1 < line.len) : (i += 1) {
        if (line[i] != '=' or line[i + 1] != ' ') continue;

        var start = i;

        while (start > 0 and std.mem.indexOfScalar(u8, "+-*/%|&^<>", line[start - 1]) != null) : (start -= 1) {}

        if (start == 0 or line[start - 1] != ' ') continue;

        const op = line[start .. i + 1];

        for (assign_ops) |candidate| {
            if (std.mem.eql(u8, op, candidate)) return .{ .start = start, .end = i + 1 };
        }
    }

    return null;
}

fn isAssignment(line: []const u8) bool {
    if (isDecl(line) or starts(line, ".")) return false;

    return assignOp(line) != null;
}

/// Whether `line` continues the statement on `prev` rather than starting a
/// new one. A statement can only start after a line that ends one (`;`), a
/// block (`{`, `}`) or a list item (`,`). `zig fmt` also puts some
/// continuation lines at the statement's own indent: the `{` after a
/// multi-line condition, `else` in a multi-line `if` expression, `;` and `++`
/// after a multi-line string, and `asm` operand lines.
fn isContinuation(prev: []const u8, line: []const u8) bool {
    if (starts(line, "\\\\")) return true;

    if (prev.len == 0) return false;

    if (starts(prev, "\\\\")) return true;

    const continuation_starts = [_][]const u8{ "{", "else", ";", ":", "++", "**", "orelse", "catch", "and ", "or " };

    for (continuation_starts) |prefix| {
        if (starts(line, prefix)) return true;
    }

    const last = prev[prev.len - 1];

    return std.mem.indexOfScalar(u8, ";{},", last) == null;
}

fn isClosing(line: []const u8) bool {
    return line.len > 0 and std.mem.indexOfScalar(u8, "})],", line[0]) != null;
}

/// Container fields, call arguments and switch prongs: list items, not
/// statements, so never separated by blank lines.
fn isListItem(line: []const u8) bool {
    return ends(line, ",") or std.mem.indexOf(u8, line, " => ") != null;
}

fn kindOf(line: []const u8) Kind {
    if (isListItem(line)) return .other;

    if (isControl(line)) return .control;

    if (starts(line, "const ")) return .const_decl;

    if (starts(line, "var ")) return .var_decl;

    if (starts(line, "return") or starts(line, "break") or starts(line, "continue")) return .branch;

    if (starts(line, "defer ") or starts(line, "errdefer ")) return .deferral;

    if (isAssignment(line)) return .assign;

    const others = [_][]const u8{ "pub ", "fn ", "test ", ".", "else", "{", "comptime ", "export ", "extern ", "inline fn " };

    for (others) |prefix| {
        if (starts(line, prefix)) return .other;
    }

    if (ends(line, ": {")) return .other; // labeled block

    return .expr;
}

/// Kinds that may only be cuddled with statements of the same kind.
fn isCuddleKind(kind: Kind) bool {
    return switch (kind) {
        .const_decl, .var_decl, .assign, .expr => true,
        else => false,
    };
}

/// A statement head: the first line of the previous statement at an indent.
const Head = struct {
    indent: usize,
    code: []const u8,
    kind: Kind,
};

fn lint(allocator: std.mem.Allocator, content: []const u8) !std.ArrayList(Finding) {
    var findings: std.ArrayList(Finding) = .empty;
    var heads: std.ArrayList(Head) = .empty;
    defer heads.deinit(allocator);

    var line_no: usize = 0;
    var blank = true; // a blank line since the last code line
    var comment_start: ?usize = null; // first comment line since the last code line
    var prev: []const u8 = "";
    var prev_indent: usize = 0;

    var lines = std.mem.splitScalar(u8, content, '\n');

    while (lines.next()) |raw| {
        line_no += 1;

        const trimmed = std.mem.trim(u8, raw, " \t\r");

        if (trimmed.len == 0) {
            blank = true;
            comment_start = null;

            continue;
        }

        if (starts(trimmed, "//")) {
            if (comment_start == null) comment_start = line_no;

            continue;
        }

        const ind = indent(raw);
        const code = if (starts(trimmed, "\\\\")) trimmed else try codePart(allocator, trimmed);

        defer {
            prev = code;
            prev_indent = ind;
            blank = false;
            comment_start = null;
        }

        // Only first lines of statements are compared: not closing lines,
        // multi-line string lines, or continuation lines.
        const block_start = ind > prev_indent and ends(prev, "{");

        if (isClosing(code) or isContinuation(prev, code) or (ind > prev_indent and !block_start)) continue;

        while (heads.items.len > 0 and heads.items[heads.items.len - 1].indent > ind) _ = heads.pop();

        const kind = kindOf(code);

        const sibling: ?Head = if (!block_start and heads.items.len > 0 and heads.items[heads.items.len - 1].indent == ind)
            heads.items[heads.items.len - 1]
        else
            null;

        if (sibling != null and !blank and !isListItem(code) and !isListItem(sibling.?.code)) {
            const p = sibling.?;
            // The previous statement's closing line, when it spanned lines.
            const closer: ?[]const u8 = if (prev_indent == ind and isClosing(prev)) prev else null;
            const block = closer != null and std.mem.eql(u8, closer.?, "}");
            const inline_control = p.kind == .control and !ends(p.code, "{") and !block;
            const switch_expr = closer != null and std.mem.eql(u8, closer.?, "};") and std.mem.indexOf(u8, p.code, "switch (") != null;

            var rule: ?Rule = null;

            if (p.kind == .deferral and closer == null) {
                rule = .after_defer;
            } else if (block) {
                rule = .after_block;
            } else if (inline_control) {
                rule = .after_inline_control;
            } else if (switch_expr and kind != .const_decl and kind != .var_decl) {
                rule = .after_switch;
            } else if (kind == .branch) {
                rule = .before_return;
            } else if (kind == .control) {
                rule = .before_control;
            } else if (p.kind != kind and isCuddleKind(kind)) {
                rule = switch (p.kind) {
                    .const_decl, .var_decl => .after_decl,
                    .assign => .after_assign,
                    .expr => .after_expr,
                    else => null,
                };
            }

            if (rule) |r| {
                try findings.append(allocator, .{ .line = line_no, .insert_before = comment_start orelse line_no, .rule = r });
            }
        }

        const head: Head = .{ .indent = ind, .code = code, .kind = kind };

        if (sibling != null) {
            heads.items[heads.items.len - 1] = head;
        } else {
            try heads.append(allocator, head);
        }
    }

    return findings;
}

fn check(allocator: std.mem.Allocator, io: std.Io, path: []const u8, fix: bool, violations: *usize, fixed: *usize) !void {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);

    var buf: [1 << 20]u8 = undefined;

    const content = buf[0..try file.readPositionalAll(io, &buf, 0)];

    var findings = try lint(allocator, content);
    defer findings.deinit(allocator);

    for (findings.items) |f| {
        if (fix) {
            std.debug.print("{s}:{d}: {s}: fixed\n", .{ path, f.line, @tagName(f.rule) });
        } else {
            var lines = std.mem.splitScalar(u8, content, '\n');

            for (1..f.line) |_| _ = lines.next();

            std.debug.print("{s}:{d}: {s}: {s}\n", .{ path, f.line, @tagName(f.rule), std.mem.trim(u8, lines.next().?, " \t\r") });
        }
    }

    if (!fix) {
        violations.* += findings.items.len;

        return;
    }

    fixed.* += findings.items.len;

    if (findings.items.len == 0) return;

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);

    var next: usize = 0;
    var out_line: usize = 0;
    var rewritten = std.mem.splitScalar(u8, content, '\n');

    while (rewritten.next()) |raw| {
        out_line += 1;

        // Findings come in line order; several may share an insert point.
        var insert = false;

        while (next < findings.items.len and findings.items[next].insert_before == out_line) : (next += 1) insert = true;

        if (insert) try out.append(allocator, '\n');

        try out.appendSlice(allocator, raw);
        try out.append(allocator, '\n');
    }

    while (out.items.len > 1 and out.items[out.items.len - 1] == '\n' and out.items[out.items.len - 2] == '\n') {
        out.items.len -= 1;
    }

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.items });
}

pub fn main(init: std.process.Init.Minimal) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();

    const allocator = arena.allocator();

    var threaded: std.Io.Threaded = .init(allocator, .{});
    defer threaded.deinit();

    const io = threaded.io();

    var paths: std.ArrayList([]const u8) = .empty;
    var fix = false;
    var args = try std.process.Args.Iterator.initAllocator(init.args, allocator);
    defer args.deinit();

    _ = args.next(); // skip argv[0]

    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "-w") or std.mem.eql(u8, arg, "--write")) {
            fix = true;

            continue;
        }

        try paths.append(allocator, try allocator.dupe(u8, arg));
    }

    if (paths.items.len == 0) {
        var dir = std.Io.Dir.cwd().openDir(io, "src", .{ .iterate = true }) catch {
            std.debug.print("wzl: no src/ directory here; pass .zig file paths or run from a project root\n", .{});
            std.process.exit(1);
        };
        defer dir.close(io);

        var it = dir.iterate();

        while (try it.next(io)) |entry| {
            if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".zig")) {
                try paths.append(allocator, try std.fs.path.join(allocator, &.{ "src", entry.name }));
            }
        }
    }

    var violations: usize = 0;
    var fixed: usize = 0;

    for (paths.items) |path| try check(allocator, io, path, fix, &violations, &fixed);

    if (fixed != 0) std.debug.print("{d} whitespace violation(s) fixed\n", .{fixed});

    if (violations != 0) {
        std.debug.print("{d} whitespace violation(s)\n", .{violations});
        std.process.exit(1);
    }
}

// -- Tests ------------------------------------------------------------------

const Expected = struct { line: usize, rule: Rule };

fn lintForTest(arena: *std.heap.ArenaAllocator, source: []const u8) ![]const Finding {
    return (try lint(arena.allocator(), source)).items;
}

fn expectFindings(source: []const u8, expected: []const Expected) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const findings = try lintForTest(&arena, source);

    errdefer for (findings) |f| std.debug.print("  got {d}: {s}\n", .{ f.line, @tagName(f.rule) });

    try std.testing.expectEqual(expected.len, findings.len);

    for (expected, findings) |want, got| {
        try std.testing.expectEqual(want.line, got.line);
        try std.testing.expectEqual(want.rule, got.rule);
    }
}

test "classification" {
    try std.testing.expectEqual(@as(usize, 4), indent("    var x = 1"));
    try std.testing.expectEqual(Kind.const_decl, kindOf("const x = 1;"));
    try std.testing.expectEqual(Kind.var_decl, kindOf("var x: u8 = 1;"));
    try std.testing.expectEqual(Kind.assign, kindOf("digits[len] = d;"));
    try std.testing.expectEqual(Kind.assign, kindOf("pos += take;"));
    try std.testing.expectEqual(Kind.assign, kindOf("x |= 1;"));
    try std.testing.expectEqual(Kind.assign, kindOf("h *%= 3;"));
    try std.testing.expectEqual(Kind.assign, kindOf("_ = args.next();"));
    try std.testing.expectEqual(Kind.expr, kindOf("@memcpy(a, b);"));
    try std.testing.expectEqual(Kind.expr, kindOf("try w.flush();"));
    try std.testing.expectEqual(Kind.expr, kindOf("if_ok();"));
    try std.testing.expectEqual(Kind.expr, kindOf("check(a == b);"));
    try std.testing.expectEqual(Kind.control, kindOf("for (0..2) |i| {"));
    try std.testing.expectEqual(Kind.control, kindOf("outer: while (true) {"));
    try std.testing.expectEqual(Kind.control, kindOf("inline for (xs) |x| use(x);"));
    try std.testing.expectEqual(Kind.branch, kindOf("break :blk total;"));
    try std.testing.expectEqual(Kind.deferral, kindOf("errdefer free(x);"));
    try std.testing.expectEqual(Kind.other, kindOf("bytes: []u8 = @splat(0),"));
    try std.testing.expectEqual(Kind.other, kindOf(".count = 1,"));
    try std.testing.expectEqual(Kind.other, kindOf("if (a) \"x\" else \"y\","));
    try std.testing.expectEqual(Kind.other, kindOf("0x4a => {"));
}

test "codePart ignores comments and strings" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    try std.testing.expectEqualStrings("const a = g();", try codePart(arena.allocator(), "const a = g(); // returns it"));
    try std.testing.expectEqualStrings("p(\"_____\");", try codePart(arena.allocator(), "p(\"try x\");"));
}

test "defer and errdefer" {
    try expectFindings(
        \\fn f() !void {
        \\    defer a();
        \\    b();
        \\    errdefer c();
        \\    d();
        \\}
    , &.{ .{ .line = 3, .rule = .after_defer }, .{ .line = 5, .rule = .after_defer } });
}

test "blocks, also with a trailing comment" {
    try expectFindings(
        \\fn f() void {
        \\    if (a) {
        \\        b();
        \\    } // done
        \\    const x = 1;
        \\}
    , &.{.{ .line = 5, .rule = .after_block }});
}

test "one-line control statements" {
    try expectFindings(
        \\fn f() void {
        \\    var total: u64 = 0;
        \\
        \\    for (xs) |x| total += x;
        \\    break :blk total;
        \\}
    , &.{.{ .line = 5, .rule = .after_inline_control }});
    try expectFindings(
        \\fn f() void {
        \\    for (xs) |x| {
        \\        if (t < x) return x;
        \\        t -= x;
        \\    }
        \\}
    , &.{.{ .line = 4, .rule = .after_inline_control }});
}

test "control statements are never cuddled" {
    try expectFindings(
        \\fn f() void {
        \\    var n: usize = 0;
        \\    while (n < 10) {
        \\        n += 1;
        \\    }
        \\
        \\    const len = g();
        \\    if (len > 10) return;
        \\}
    , &.{ .{ .line = 3, .rule = .before_control }, .{ .line = 8, .rule = .before_control } });
}

test "const and var are different kinds" {
    try expectFindings(
        \\fn f() void {
        \\    var apdu_buf: [261]u8 = undefined;
        \\    const a = try build(&apdu_buf);
        \\    const resp = try send(a);
        \\    var x = resp;
        \\    var y = x;
        \\}
    , &.{ .{ .line = 3, .rule = .after_decl }, .{ .line = 5, .rule = .after_decl } });
}

test "return is never cuddled" {
    try expectFindings(
        \\fn f() u64 {
        \\    const now = g();
        \\    return now;
        \\}
        \\
        \\fn h() u64 {
        \\    return 1;
        \\}
    , &.{.{ .line = 3, .rule = .before_return }});
}

test "declarations, assignments and expressions don't mix" {
    try expectFindings(
        \\fn f() void {
        \\    var buf: [4]u8 = undefined;
        \\    @memcpy(buf[0..2], data);
        \\    buf[2] = 0x90;
        \\    buf[3] = 0x00;
        \\    reply(buf[0..4]);
        \\    const n = 1;
        \\}
    , &.{
        .{ .line = 3, .rule = .after_decl },
        .{ .line = 4, .rule = .after_expr },
        .{ .line = 6, .rule = .after_assign },
        .{ .line = 7, .rule = .after_expr },
    });
}

test "switch expressions" {
    try expectFindings(
        \\fn f() void {
        \\    const x = switch (y) {
        \\        else => 1,
        \\    };
        \\    const z = 2;
        \\    use(x, z);
        \\}
    , &.{.{ .line = 6, .rule = .after_decl }});
    try expectFindings(
        \\fn f() void {
        \\    x = switch (y) {
        \\        else => 1,
        \\    };
        \\    use(x);
        \\}
    , &.{.{ .line = 5, .rule = .after_switch }});
}

test "a switch statement doesn't make a later literal a switch" {
    try expectFindings(
        \\fn f(x: u8) void {
        \\    switch (x) {
        \\        else => {},
        \\    }
        \\
        \\    const s: S = .{
        \\        .a = 1,
        \\    };
        \\
        \\    use(s);
        \\}
    , &.{});
}

test "no blank line at the start of a block" {
    try expectFindings(
        \\fn f(tag: ?u8) void {
        \\    const t = tag orelse {
        \\        s.x = 0;
        \\        return;
        \\    };
        \\}
    , &.{.{ .line = 4, .rule = .before_return }});
}

test "comments are ignored, and the blank line goes above them" {
    try expectFindings(
        \\fn f() void {
        \\    const a = g(); // returns the value
        \\    if (a) {}
        \\    // why
        \\    // because
        \\    b = 1;
        \\}
    , &.{ .{ .line = 3, .rule = .before_control }, .{ .line = 6, .rule = .after_inline_control } });

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const findings = try lintForTest(&arena,
        \\fn f() void {
        \\    if (a) {}
        \\    // why
        \\    b = 1;
        \\}
    );

    try std.testing.expectEqual(@as(usize, 3), findings[0].insert_before);
}

test "functions are separated, list items are not" {
    try expectFindings(
        \\fn f() void {
        \\    g();
        \\}
        \\fn h() void {}
    , &.{.{ .line = 4, .rule = .after_block }});
}

test "arguments, fields and prongs are not statements" {
    try expectFindings(
        \\fn f() void {
        \\    print("{s}", .{
        \\        prefix,
        \\        if (a) "x" else "y",
        \\        @as(u32, t) * 100,
        \\    });
        \\    const v = switch (k) {
        \\        0x4a => {
        \\            g();
        \\        },
        \\        .b => 1,
        \\    };
        \\}
    , &.{.{ .line = 7, .rule = .after_expr }});
}

test "continuation lines at the statement's own indent are left alone" {
    try expectFindings(
        \\fn f() void {
        \\    if (a and
        \\        b)
        \\    {
        \\        g();
        \\    }
        \\
        \\    const x = if (a)
        \\        b
        \\    else
        \\        c;
        \\    const s =
        \\        \\\\text
        \\    ++ "\\n";
        \\    const t =
        \\        \\\\text
        \\    ;
        \\    asm volatile ("x"
        \\        : [r] "=r" (-> u32),
        \\        :
        \\        : .{ .memory = true });
        \\    const v = switch (k) {
        \\        .linux => if (p or
        \\            q)
        \\            r
        \\        else {},
        \\    };
        \\}
    , &.{
        .{ .line = 18, .rule = .after_decl },
        .{ .line = 22, .rule = .after_expr },
    });
}

test "multi-line statements are judged by their first line" {
    try expectFindings(
        \\fn f() void {
        \\    std.debug.print(
        \\        \\text
        \\    , .{});
        \\    try w.print("{s}", .{
        \\        x,
        \\    });
        \\    const y = 1;
        \\}
    , &.{.{ .line = 8, .rule = .after_expr }});
}
