const std = @import("std");
const qjs = @import("quickjs");

//----------------------------------------------------------------------------------------------------------------------
const testing = std.testing;
const allocator = testing.allocator;

//======================================================================================================================
// JavaScript values and ownership
//======================================================================================================================
test "evaluate a classic script and convert primitives" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    rt.setMemoryLimit(16 * 1024 * 1024);
    rt.setMaxStackSize(512 * 1024);
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();

    const number = try ctx.evalScript("const x = 6; x * 7", "basic.js");
    defer number.deinit();
    try testing.expect(number.isNumber());
    try testing.expectEqual(42, try number.toI32());

    const flag = ctx.newBool(true);
    defer flag.deinit();
    try testing.expect(flag.isBool() and try flag.toBool());
    const signed = ctx.newI32(-123);
    defer signed.deinit();
    try testing.expectEqual(-123, try signed.toI32());
    const fraction = ctx.newF64(0.125);
    defer fraction.deinit();
    try testing.expectEqual(0.125, try fraction.toF64());
}

//----------------------------------------------------------------------------------------------------------------------
test "a property retains its own reference and a method sees the supplied receiver" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();

    const obj = try ctx.evalScript("({ read() { return this.text; } })", "object.js");
    defer obj.deinit();
    try testing.expect(obj.isObject());
    const text = "left\x00\u{03bb}right";
    {
        const value = try ctx.newString(text);
        defer value.deinit();
        try obj.set("text", value);
    }
    const method = try obj.get("read");
    defer method.deinit();
    try testing.expect(method.isFunction());
    const copy = blk: {
        const result = try method.call(obj, &.{});
        defer result.deinit();
        break :blk result.dup();
    };
    defer copy.deinit();
    const clear = try ctx.evalScript("null", "object.js");
    defer clear.deinit();
    try testing.expect(clear.isNull());
    try obj.set("text", clear);
    try testing.expect(copy.isString());
    const bytes = try copy.toString(allocator);
    defer allocator.free(bytes);
    try testing.expectEqualStrings(text, bytes);
}

//----------------------------------------------------------------------------------------------------------------------
test "BigInt joins unsigned halves without rounding through a Number" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();

    const join = try ctx.evalScript("(hi, lo) => (BigInt(hi) << 32n) | BigInt(lo)", "seed.js");
    defer join.deinit();
    for ([_]u64{ 0, 0x0123_4567_89ab_cdef, 0x8000_0000_0000_0001, 0xffff_ffff_ffff_ffff }) |seed| {
        const hi = ctx.newU32(@truncate(seed >> 32));
        defer hi.deinit();
        const lo = ctx.newU32(@truncate(seed));
        defer lo.deinit();
        try testing.expectEqual(@as(u32, @truncate(seed)), try lo.toU32());
        const value = try join.call(null, &.{ hi, lo });
        defer value.deinit();
        try testing.expect(value.isBigInt());
        try testing.expectEqual(seed, try value.toBigU64());
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "Uint8Array copies honor view offsets and ArrayBuffer writes stay in JS" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();

    var input = [_]u8{ 0, 1, 128, 255 };
    const array = try ctx.newUint8Array(&input);
    defer array.deinit();
    const buffer = try ctx.newArrayBuffer(&input);
    defer buffer.deinit();
    input[1] = 10;
    try testing.expect(array.isUint8Array() and buffer.isArrayBuffer());
    const run = try ctx.evalScript(
        \\(array, buffer) => {
        \\    new Uint8Array(buffer)[2] = array[1];
        \\    return array.subarray(1, 3);
        \\}
    , "bytes.js");
    defer run.deinit();
    const view = try run.call(null, &.{ array, buffer });
    defer view.deinit();
    const slice = try view.toUint8Array(allocator);
    defer allocator.free(slice);
    try testing.expectEqualSlices(u8, &.{ 1, 128 }, slice);
    const bytes = try buffer.toArrayBuffer(allocator);
    defer allocator.free(bytes);
    try testing.expectEqualSlices(u8, &.{ 0, 1, 1, 255 }, bytes);
    try testing.expectEqual(128, input[2]);
}

//----------------------------------------------------------------------------------------------------------------------
test "tracking views follow buffer resizes and stop working after detachment" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();

    const view = try ctx.evalScript(
        \\const buf = new ArrayBuffer(4, { maxByteLength: 10 });
        \\const view = new Uint8Array(buf, 1);
        \\Object.defineProperty(view, 'length', { value: 999 });
        \\buf.resize(2);
        \\view
    , "resize.js");
    defer view.deinit();
    try view.writeUint8Array(&.{42});
    const grow = try ctx.evalScript("buf.resize(6)", "resize.js");
    defer grow.deinit();
    const bytes = try view.toUint8Array(allocator);
    defer allocator.free(bytes);
    try testing.expectEqualSlices(u8, &.{ 42, 0, 0, 0, 0 }, bytes);

    const moved = try ctx.evalScript("buf.transfer()", "resize.js");
    defer moved.deinit();
    try testing.expectError(error.Exception, view.toUint8Array(allocator));
    const reason = try ctx.formatException(allocator);
    defer allocator.free(reason);
    try testing.expect(std.mem.find(u8, reason, "TypeError") != null);
}

//======================================================================================================================
// Host calls and exceptions
//======================================================================================================================
fn echo(_: qjs.Context, args: qjs.Arguments) qjs.Error!qjs.Value {
    return args.get(0);
}

//----------------------------------------------------------------------------------------------------------------------
test "a host method can return a retained argument and handles missing arguments" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();
    const global = try ctx.globalObject();
    defer global.deinit();
    const host = try ctx.newObject();
    defer host.deinit();
    try host.bindFunction("echo", 1, echo);
    try global.set("host", host);

    const answer = try ctx.evalScript("host.echo({ answer: 42 }).answer", "host.js");
    defer answer.deinit();
    try testing.expectEqual(42, try answer.toI32());
    const missing = try ctx.evalScript("host.echo()", "host.js");
    defer missing.deinit();
    try testing.expect(missing.isUndefined());
}

//----------------------------------------------------------------------------------------------------------------------
fn fill(_: qjs.Context, args: qjs.Arguments) qjs.Error!qjs.Value {
    const view = args.get(0);
    errdefer view.deinit();
    try view.writeUint8Array(&.{ 7, 9 });
    return view;
}

//----------------------------------------------------------------------------------------------------------------------
test "host writes stay inside a subarray and host exceptions reach JavaScript" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();
    const global = try ctx.globalObject();
    defer global.deinit();
    try global.bindFunction("fill", 1, fill);

    const result = try ctx.evalScript(
        \\const a = new Uint8Array(4);
        \\const sub = a.subarray(1, 3);
        \\if (fill(sub) !== sub) throw new Error("unexpected return value");
        \\a
    , "fill.js");
    defer result.deinit();
    const bytes = try result.toUint8Array(allocator);
    defer allocator.free(bytes);
    try testing.expectEqualSlices(u8, &.{ 0, 7, 9, 0 }, bytes);
    const caught = try ctx.evalScript("try { fill(a); } catch (e) { e instanceof TypeError; }", "fill.js");
    defer caught.deinit();
    try testing.expect(try caught.toBool());
}

//----------------------------------------------------------------------------------------------------------------------
test "exceptions include a message and source location and leave the context usable" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();

    try testing.expectError(error.Exception, ctx.evalScript("throw new Error('boom')", "failure.js"));
    const message = try ctx.formatException(allocator);
    defer allocator.free(message);
    try testing.expect(std.mem.find(u8, message, "Error: boom") != null);
    try testing.expect(std.mem.find(u8, message, "failure.js") != null);

    const frozen = try ctx.evalScript("Object.freeze({})", "frozen.js");
    defer frozen.deinit();
    const value = try ctx.newString("still owned");
    defer value.deinit();
    try testing.expectError(error.Exception, frozen.set("text", value));
    const reason = try ctx.formatException(allocator);
    defer allocator.free(reason);
    try testing.expect(std.mem.find(u8, reason, "TypeError") != null);
    const text = try value.toString(allocator);
    defer allocator.free(text);
    try testing.expectEqualStrings("still owned", text);
}

//----------------------------------------------------------------------------------------------------------------------
test "throwing getters do not leave a second pending exception" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();

    const source = "throw { toString() { return 'original'; }, get stack() { throw 'secondary'; } }";
    try testing.expectError(error.Exception, ctx.evalScript(source, "nested.js"));
    const reason = try ctx.formatException(allocator);
    defer allocator.free(reason);
    try testing.expectEqualStrings("original", reason);
    try testing.expect(!qjs.c.JS_HasException(ctx.raw));
}

//----------------------------------------------------------------------------------------------------------------------
test "cannot mix object references across contexts" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();
    const other = try qjs.Context.init(rt);
    defer other.deinit();

    const fn_value = try ctx.evalScript("v => v", "identity.js");
    defer fn_value.deinit();
    const obj = try other.newObject();
    defer obj.deinit();
    try testing.expectError(error.ContextMismatch, fn_value.set("prop", obj));
    try testing.expectError(error.ContextMismatch, fn_value.call(obj, &.{}));
    try testing.expectError(error.ContextMismatch, fn_value.call(null, &.{obj}));
}

//======================================================================================================================
// Bytecode lifetime
//======================================================================================================================
test "bytecode runs in a fresh runtime after the compiler runtime is freed" {
    const bytecode = blk: {
        const rt = try qjs.Runtime.init();
        defer rt.deinit();
        const ctx = try qjs.Context.init(rt);
        defer ctx.deinit();
        const code = try ctx.compileScriptToBytecode(allocator, "globalThis.x = 42; x", "answer.js", .script);
        errdefer allocator.free(code);
        const before = try ctx.evalScript("globalThis.x", "check.js");
        defer before.deinit();
        try testing.expect(before.isUndefined());
        break :blk code;
    };
    defer allocator.free(bytecode);

    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();
    const result = try ctx.evalBytecode(bytecode);
    defer result.deinit();
    try testing.expectEqual(42, try result.toI32());
}

//----------------------------------------------------------------------------------------------------------------------
test "serialization allocation failure and throwing bytecode release their references" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();

    const source = "throw new Error('bytecode error')";
    try testing.expectError(
        error.OutOfMemory,
        ctx.compileScriptToBytecode(testing.failing_allocator, source, "throw.js", .script),
    );
    const bytecode = try ctx.compileScriptToBytecode(allocator, source, "throw.js", .script);
    defer allocator.free(bytecode);
    try testing.expectError(error.Exception, ctx.evalBytecode(bytecode));
    const message = try ctx.formatException(allocator);
    defer allocator.free(message);
    try testing.expect(std.mem.find(u8, message, "bytecode error") != null);
}

//----------------------------------------------------------------------------------------------------------------------
test "qjs-compile produces executable classic script and module bytecode" {
    const rt = try qjs.Runtime.init();
    defer rt.deinit();
    const ctx = try qjs.Context.init(rt);
    defer ctx.deinit();

    const script = try ctx.evalBytecode(@embedFile("script.qbc"));
    defer script.deinit();
    try testing.expectEqual(42, try script.toI32());
    const promise = try ctx.evalBytecode(@embedFile("module.qbc"));
    defer promise.deinit();
    const answer = try ctx.evalScript("globalThis.answer", "check.js");
    defer answer.deinit();
    try testing.expectEqual(42, try answer.toI32());
}
