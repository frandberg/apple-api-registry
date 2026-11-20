//! Compares two facts files, ignoring their first line (which holds the
//! clang and SDK versions), and reports the first difference.
//!
//!   compare EXPECTED ACTUAL

const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len != 3) {
        std.debug.print("usage: compare EXPECTED ACTUAL\n", .{});
        std.process.exit(2);
    }
    const expected = try std.Io.Dir.cwd().readFileAlloc(io, args[1], gpa, .unlimited);
    const actual = try std.Io.Dir.cwd().readFileAlloc(io, args[2], gpa, .unlimited);
    var e = std.mem.splitScalar(u8, expected, '\n');
    var a = std.mem.splitScalar(u8, actual, '\n');
    _ = e.next();
    _ = a.next();
    var line: usize = 2;
    while (true) : (line += 1) {
        const el = e.next();
        const al = a.next();
        if (el == null and al == null) return;
        if (el == null or al == null or !std.mem.eql(u8, el.?, al.?)) {
            std.debug.print("{s} and {s} differ at line {d}:\n  expected: {s}\n  actual:   {s}\n(run `zig build update-fixtures` if the change is intended)\n", .{
                args[1], args[2], line, el orelse "<end of file>", al orelse "<end of file>",
            });
            std.process.exit(1);
        }
    }
}
