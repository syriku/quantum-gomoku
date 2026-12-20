const std = @import("std");
const builtin = @import("builtin");
const qjs = @import("quickjs");

//----------------------------------------------------------------------------------------------------------------------
const c = qjs.c;
const testing = std.testing;
const log = std.log.scoped(.rules);

//======================================================================================================================
// Native globals
//======================================================================================================================
pub fn install(ctx: qjs.Context) qjs.Error!void {
    const global = try ctx.globalObject();
    defer global.deinit();

    const console = try ctx.newObject();
    defer console.deinit();
    try console.bindFunction("log", 0, consoleMethod(log.info));
    try console.bindFunction("warn", 0, consoleMethod(log.warn));
    try console.bindFunction("error", 0, consoleMethod(log.err));
    try global.set("console", console);

    const crypto = try ctx.newObject();
    defer crypto.deinit();
    try crypto.bindFunction("getRandomValues", 1, getRandomValues);
    try global.set("crypto", crypto);
}

//----------------------------------------------------------------------------------------------------------------------
fn consoleMethod(comptime print: anytype) qjs.HostFunction {
    return struct {
        fn call(ctx: qjs.Context, args: qjs.Arguments) qjs.Error!qjs.Value {
            const allocator = if (builtin.is_test) testing.allocator else std.heap.c_allocator;
            var line: std.ArrayList(u8) = .empty;
            defer line.deinit(allocator);

            // Coerce before writing so a throwing toString cannot leave a partial log line.
            for (0..args.len) |i| {
                const arg = args.get(i);
                defer arg.deinit();
                const text = try arg.toString(allocator);
                defer allocator.free(text);
                if (i > 0) try line.append(allocator, ' ');
                try line.appendSlice(allocator, text);
            }
            print("{s}", .{line.items});
            return ctx.newUndefined();
        }
    }.call;
}

//----------------------------------------------------------------------------------------------------------------------
fn getRandomValues(ctx: qjs.Context, args: qjs.Arguments) qjs.Error!qjs.Value {
    const view = args.get(0);
    errdefer view.deinit();
    switch (c.JS_GetTypedArrayType(view.raw)) {
        c.JS_TYPED_ARRAY_UINT8C...c.JS_TYPED_ARRAY_BIG_UINT64 => {},
        else => return ctx.throwTypeError("Expected an integer TypedArray"),
    }
    const bytes = try view.writableTypedArrayBytes();
    if (bytes.len > 65536) {
        _ = c.JS_ThrowRangeError(ctx.raw, "getRandomValues accepts at most 65536 bytes");
        return error.Exception;
    }
    std.Io.Threaded.global_single_threaded.io().random(bytes);
    return view;
}

//======================================================================================================================
// Native binding tests
//======================================================================================================================
fn checkBindings(script: [:0]const u8) !void {
    const runtime = try qjs.Runtime.init();
    defer runtime.deinit();
    const ctx = try qjs.Context.init(runtime);
    defer ctx.deinit();
    try install(ctx);

    const result = try ctx.evalScript(script, "host-test.js");
    defer result.deinit();
    try testing.expect(result.isBool() and try result.toBool());
}

//----------------------------------------------------------------------------------------------------------------------
test "console converts arguments in order and propagates conversion errors" {
    try checkBindings(
        \\const seen = [];
        \\const arg = n => ({ toString() { seen.push(n); return String(n); } });
        \\const bad = { toString() { throw new Error("conversion failed"); } };
        \\[console.log, console.warn, console.error].every(print => {
        \\    try { print(arg(1), arg(2), bad); }
        \\    catch (err) { return err.message === "conversion failed"; }
        \\    return false;
        \\}) && seen.join() === "1,2,1,2,1,2" && console.log("host test", 42) === undefined
    );
}

//----------------------------------------------------------------------------------------------------------------------
test "getRandomValues fills only the view and supports the rules BigUint64Array seed" {
    try checkBindings(
        \\const bytes = new Uint8Array(66).fill(99);
        \\const view = bytes.subarray(1, 65);
        \\const seed = () => crypto.getRandomValues(new BigUint64Array(1))[0];
        \\crypto.getRandomValues(view) === view && new Set(view).size > 1 &&
        \\    bytes[0] === 99 && bytes[65] === 99 && typeof seed() === "bigint" &&
        \\    new Set([seed(), seed(), seed()]).size > 1
    );
}

//----------------------------------------------------------------------------------------------------------------------
test "getRandomValues rejects invalid views and enforces the quota in bytes" {
    try checkBindings(
        \\const detached = new Uint8Array(1);
        \\detached.buffer.transfer();
        \\const bad = [undefined, {}, [], new ArrayBuffer(4), new DataView(new ArrayBuffer(4)),
        \\             new Float32Array(1), detached];
        \\function rejects(value, error) {
        \\    try { crypto.getRandomValues(value); }
        \\    catch (e) { return e instanceof error; }
        \\    return false;
        \\}
        \\bad.every(value => rejects(value, TypeError)) &&
        \\    rejects(new Uint8Array(65537), RangeError) && rejects(new Uint32Array(16385), RangeError) &&
        \\    crypto.getRandomValues(new Uint32Array(16384)).byteLength === 65536 &&
        \\    crypto.getRandomValues(new Uint8Array(0)).length === 0
    );
}

//----------------------------------------------------------------------------------------------------------------------
test "getRandomValues respects whole elements in resized views" {
    try checkBindings(
        \\const buffer = new ArrayBuffer(8, { maxByteLength: 128 });
        \\const view = new Uint32Array(buffer, 4);
        \\Object.defineProperty(view, "byteLength", { value: 1234 });
        \\buffer.resize(99);
        \\const bytes = new Uint8Array(buffer);
        \\crypto.getRandomValues(view);
        \\bytes.slice(0, 4).every(b => b === 0) && bytes.slice(8, 96).some(b => b !== 0) &&
        \\    bytes.slice(96).every(b => b === 0)
    );
}
