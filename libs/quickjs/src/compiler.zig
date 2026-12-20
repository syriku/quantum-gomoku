const std = @import("std");
const quickjs = @import("quickjs");

//======================================================================================================================
// QuickJS bytecode compiler
//======================================================================================================================
pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 3 or args.len > 4) return usage();

    var mode: ?quickjs.Mode = null;
    var paths: [2][:0]const u8 = undefined;
    var count: usize = 0;
    for (args[1..]) |arg| {
        if (std.mem.cutPrefix(u8, arg, "--")) |flag| {
            if (mode != null) return usage();
            mode = std.meta.stringToEnum(quickjs.Mode, flag) orelse return usage();
        } else {
            if (count == paths.len) return usage();
            paths[count] = arg;
            count += 1;
        }
    }
    if (count != paths.len) return usage();
    const input, const output = paths;

    const cwd = std.Io.Dir.cwd();
    const source = cwd.readFileAllocOptions(init.io, input, arena, .unlimited, .of(u8), 0) catch |err| {
        std.debug.print("Cannot read {s}: {t}\n", .{ input, err });
        return 1;
    };

    const runtime = try quickjs.Runtime.init();
    defer runtime.deinit();
    const ctx = try quickjs.Context.init(runtime);
    defer ctx.deinit();

    const bytecode = ctx.compileScriptToBytecode(arena, source, input, mode orelse .script) catch |err| {
        if (err != error.Exception) return err;
        const message = try ctx.formatException(arena);
        std.debug.print("{s}: {s}\n", .{ input, message });
        return 1;
    };

    cwd.writeFile(init.io, .{ .sub_path = output, .data = bytecode }) catch |err| {
        std.debug.print("Cannot write {s}: {t}\n", .{ output, err });
        return 1;
    };
    return 0;
}

//----------------------------------------------------------------------------------------------------------------------
fn usage() u8 {
    std.debug.print("Usage: qjs-compile [--script | --module] <input.js> <output.qbc>\n", .{});
    return 2;
}
