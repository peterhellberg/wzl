//! Tiny wsl-inspired whitespace linter for Zig sources.
//! Rules: blank after `defer`, after declarations and loops, after blocks and
//! switch expressions, and after early exits.

const std = @import("std");

const Rule = enum {
    after_defer,
    after_decl_run,
    after_block,
    after_early_exit,
    after_decl,
    after_switch,
    after_inline_loop,
};

fn starts(line: []const u8, prefix: []const u8) bool {
    return std.mem.startsWith(u8, line, prefix);
}

fn indent(line: []const u8) usize {
    var n: usize = 0;
    while (n < line.len and line[n] == ' ') : (n += 1) {}
    return n;
}

fn isDecl(line: []const u8) bool {
    return starts(line, "const ") or starts(line, "var ");
}

fn isDeferStatement(line: []const u8) bool {
    return starts(line, "defer ") and !std.mem.endsWith(u8, line, "{");
}

fn isControl(line: []const u8) bool {
    return starts(line, "if ") or starts(line, "for ") or starts(line, "while ");
}

fn isBlockEnd(line: []const u8) bool {
    return std.mem.eql(u8, line, "}");
}

fn isAssignment(line: []const u8) bool {
    if (isDecl(line) or starts(line, "defer ") or isControl(line) or starts(line, "return ") or
        starts(line, ".") or std.mem.indexOf(u8, line, ": ") != null)
    {
        return false;
    }

    return std.mem.indexOf(u8, line, " = ") != null or
        std.mem.indexOf(u8, line, "+=") != null or
        std.mem.indexOf(u8, line, "-=") != null or
        std.mem.indexOf(u8, line, "*=") != null or
        std.mem.indexOf(u8, line, "/=") != null;
}

fn isInlineLoop(line: []const u8) bool {
    return (starts(line, "for ") or starts(line, "while ")) and !std.mem.endsWith(u8, line, "{");
}

test "classification" {
    try std.testing.expectEqual(@as(usize, 4), indent("    var x = 1"));
    try std.testing.expect(isDecl("const x = 1"));
    try std.testing.expect(isDeferStatement("defer free(x);"));
    try std.testing.expect(!isDeferStatement("defer {"));
    try std.testing.expect(!isDecl("x = 1"));
    try std.testing.expect(isControl("for (0..2) |i| {"));
    try std.testing.expect(!isControl("} else if (x) {"));
    try std.testing.expect(isBlockEnd("}"));
    try std.testing.expect(!isBlockEnd("};"));
    try std.testing.expect(!isBlockEnd("},"));
    try std.testing.expect(!isBlockEnd("});"));
    try std.testing.expect(!isBlockEnd("} else {"));
    try std.testing.expect(isAssignment("digits[len] = d;"));
    try std.testing.expect(!isAssignment("const d = 1;"));
    try std.testing.expect(!isAssignment("defer free(x);"));
    try std.testing.expect(isAssignment("pos += take;"));
    try std.testing.expect(!isAssignment("bytes: []u8 = @splat(0),"));
    try std.testing.expect(!isAssignment(".count = 1,"));
    try std.testing.expect(isInlineLoop("for (0..n) |i| use(i);"));
    try std.testing.expect(!isInlineLoop("for (0..n) |i| {"));
}

fn check(allocator: std.mem.Allocator, io: std.Io, path: []const u8, fix: bool, violations: *usize, fixed: *usize) !void {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);

    var buf: [1 << 20]u8 = undefined;
    const content = buf[0 .. try file.readPositionalAll(io, &buf, 0)];

    var line_no: usize = 0;
    var decl_run: usize = 0;
    var blank = false;
    var prev: ?[]const u8 = null;
    var prev_indent: usize = 0;
    var in_switch = false;
    var inserts: std.ArrayList(usize) = .empty;
    defer inserts.deinit(allocator);

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw| {
        line_no += 1;
        const current_indent = indent(raw);
        const line = std.mem.trim(u8, raw, " \t\r");

        if (line.len == 0) {
            decl_run = 0;
            blank = true;
            continue;
        }

        if (!blank) {
            if (prev) |p| {
                var rule: ?Rule = null;
                if ((std.mem.indexOf(u8, p, "return") != null or std.mem.indexOf(u8, p, "try ") != null) and
                    !std.mem.endsWith(u8, p, "{") and
                    (isControl(line) or starts(line, "return ")))
                {
                    rule = .after_early_exit;
                } else if (isDeferStatement(p) and !starts(line, "}")) {
                    rule = .after_defer;
                } else if (decl_run >= 2 and isControl(line)) {
                    rule = .after_decl_run;
                } else if (isBlockEnd(p) and !isDecl(line) and !starts(line, "}") and current_indent <= prev_indent) {
                    rule = .after_block;
                } else if (in_switch and std.mem.eql(u8, p, "};") and !isDecl(line) and !starts(line, "}")) {
                    rule = .after_switch;
                } else if (isDecl(p) and isAssignment(line)) {
                    rule = .after_decl;
                } else if (isInlineLoop(p) and isAssignment(line)) {
                    rule = .after_inline_loop;
                }

                if (rule) |r| {
                    if (fix) {
                        try inserts.append(allocator, line_no);
                        fixed.* += 1;
                        std.debug.print("{s}:{d}: {s}: fixed\n", .{ path, line_no, @tagName(r) });
                    } else {
                        std.debug.print("{s}:{d}: {s}: {s}\n", .{ path, line_no, @tagName(r), line });
                        violations.* += 1;
                    }
                }

                if (in_switch and std.mem.eql(u8, p, "};")) in_switch = false;
            }
        }

        if (isDecl(line)) {
            decl_run += 1;
        } else {
            decl_run = 0;
        }

        if (std.mem.indexOf(u8, line, "switch (") != null and std.mem.endsWith(u8, line, "{")) in_switch = true;

        prev = line;
        prev_indent = current_indent;
        blank = false;
    }

    if (fix and inserts.items.len > 0) {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        var next_insert: usize = 0;
        var out_line: usize = 0;
        var rewritten = std.mem.splitScalar(u8, content, '\n');

        while (rewritten.next()) |raw| {
            out_line += 1;
            if (next_insert < inserts.items.len and inserts.items[next_insert] == out_line) {
                try out.append(allocator, '\n');
                next_insert += 1;
            }

            try out.appendSlice(allocator, raw);
            try out.append(allocator, '\n');
        }

        while (out.items.len > 1 and out.items[out.items.len - 1] == '\n' and out.items[out.items.len - 2] == '\n') {
            out.items.len -= 1;
        }

        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.items });
    }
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
