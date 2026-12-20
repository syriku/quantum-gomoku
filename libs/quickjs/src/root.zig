//! QuickJS-NG core, without the libc modules or a module loader.
//! Each returned Runtime, Context and Value owns one reference. Use defer to release
//! values before their context and contexts before their runtime. Copy values with dup().
//! Functions borrow their arguments. The caller frees slices returned with an allocator.
//! On error.Exception, use Context.formatException to consume the pending exception.
const std = @import("std");
pub const c = @import("quickjs_raw");

//----------------------------------------------------------------------------------------------------------------------
const Allocator = std.mem.Allocator;

//======================================================================================================================
// Engine lifetime and evaluation
//======================================================================================================================
pub const Error = error{ OutOfMemory, Exception, ContextMismatch, TooManyArguments };

//----------------------------------------------------------------------------------------------------------------------
pub const Mode = enum { script, module };

//----------------------------------------------------------------------------------------------------------------------
pub const Runtime = struct {
    raw: *c.JSRuntime,

    pub fn init() Error!Runtime {
        return .{ .raw = c.JS_NewRuntime() orelse return error.OutOfMemory };
    }

    pub fn deinit(self: Runtime) void {
        c.JS_FreeRuntime(self.raw);
    }

    pub fn setMemoryLimit(self: Runtime, bytes: usize) void {
        c.JS_SetMemoryLimit(self.raw, bytes);
    }

    pub fn setMaxStackSize(self: Runtime, bytes: usize) void {
        c.JS_SetMaxStackSize(self.raw, bytes);
    }
};

//----------------------------------------------------------------------------------------------------------------------
pub const Context = struct {
    raw: *c.JSContext,

    pub fn init(runtime: Runtime) Error!Context {
        return .{ .raw = c.JS_NewContext(runtime.raw) orelse return error.OutOfMemory };
    }

    pub fn deinit(self: Context) void {
        c.JS_FreeContext(self.raw);
    }

    fn own(self: Context, raw: c.JSValue) Value {
        return .{ .ctx = self, .raw = raw };
    }

    fn checked(self: Context, raw: c.JSValue) Error!Value {
        if (c.JS_IsException(raw)) return error.Exception;
        return self.own(raw);
    }

    pub fn globalObject(self: Context) Error!Value {
        return self.checked(c.JS_GetGlobalObject(self.raw));
    }

    pub fn newObject(self: Context) Error!Value {
        return self.checked(c.JS_NewObject(self.raw));
    }

    pub fn newUndefined(self: Context) Value {
        return self.own(immediate(c.JS_TAG_UNDEFINED));
    }

    pub fn newNull(self: Context) Value {
        return self.own(immediate(c.JS_TAG_NULL));
    }

    pub fn newBool(self: Context, value: bool) Value {
        return self.own(c.JS_NewBool(self.raw, value));
    }

    pub fn newI32(self: Context, value: i32) Value {
        return self.own(c.JS_NewInt32(self.raw, value));
    }

    pub fn newU32(self: Context, value: u32) Value {
        return self.own(c.JS_NewUint32(self.raw, value));
    }

    pub fn newF64(self: Context, value: f64) Value {
        return self.own(c.JS_NewFloat64(self.raw, value));
    }

    pub fn newString(self: Context, utf8: []const u8) Error!Value {
        return self.checked(c.JS_NewStringLen(self.raw, utf8.ptr, utf8.len));
    }

    pub fn newUint8Array(self: Context, bytes: []const u8) Error!Value {
        return self.checked(c.JS_NewUint8ArrayCopy(self.raw, bytes.ptr, bytes.len));
    }

    pub fn newArrayBuffer(self: Context, bytes: []const u8) Error!Value {
        return self.checked(c.JS_NewArrayBufferCopy(self.raw, bytes.ptr, bytes.len));
    }

    pub fn evalScript(self: Context, source: [:0]const u8, filename: [:0]const u8) Error!Value {
        return self.checked(c.JS_Eval(self.raw, source.ptr, source.len, filename.ptr, c.JS_EVAL_TYPE_GLOBAL));
    }

    pub fn compileScriptToBytecode(
        self: Context,
        allocator: Allocator,
        source: [:0]const u8,
        filename: [:0]const u8,
        mode: Mode,
    ) Error![]u8 {
        const kind = switch (mode) {
            .script => c.JS_EVAL_TYPE_GLOBAL,
            .module => c.JS_EVAL_TYPE_MODULE,
        };
        const flags = kind | c.JS_EVAL_FLAG_COMPILE_ONLY;
        const compiled = try self.checked(c.JS_Eval(self.raw, source.ptr, source.len, filename.ptr, flags));
        defer compiled.deinit();

        var len: usize = undefined;
        const bytes = c.JS_WriteObject(self.raw, &len, compiled.raw, c.JS_WRITE_OBJ_BYTECODE) orelse
            return error.Exception;
        defer c.js_free(self.raw, bytes);
        return allocator.dupe(u8, bytes[0..len]);
    }

    /// Only load trusted bytecode built with this engine version. Modules return a Promise.
    pub fn evalBytecode(self: Context, bytes: []const u8) Error!Value {
        const compiled = try self.checked(c.JS_ReadObject(self.raw, bytes.ptr, bytes.len, c.JS_READ_OBJ_BYTECODE));
        if (c.JS_ResolveModule(self.raw, compiled.raw) < 0) {
            compiled.deinit();
            return error.Exception;
        }
        // JS_EvalFunction consumes the input even when execution throws.
        return self.checked(c.JS_EvalFunction(self.raw, compiled.raw));
    }

    pub fn throwTypeError(self: Context, message: [:0]const u8) Error {
        _ = c.JS_ThrowTypeError(self.raw, "%s", message.ptr);
        return error.Exception;
    }

    /// Consume the exception and include the JS stack when available. A thrown object's
    /// toString or stack getter can itself throw, so discard secondary exceptions.
    pub fn formatException(self: Context, allocator: Allocator) Allocator.Error![]u8 {
        if (!c.JS_HasException(self.raw)) return allocator.dupe(u8, "No pending exception");
        const exception = self.own(c.JS_GetException(self.raw));
        defer exception.deinit();
        defer if (c.JS_HasException(self.raw)) c.JS_FreeValue(self.raw, c.JS_GetException(self.raw));

        const message = exception.toString(allocator) catch |err| switch (err) {
            error.Exception => return allocator.dupe(u8, "JavaScript exception"),
            error.OutOfMemory => return error.OutOfMemory,
        };
        errdefer allocator.free(message);
        if (!exception.isObject()) return message;
        const stack = exception.get("stack") catch return message;
        defer stack.deinit();
        if (!stack.isString()) return message;
        const trace = stack.toString(allocator) catch |err| switch (err) {
            error.Exception => return message,
            error.OutOfMemory => return error.OutOfMemory,
        };
        defer allocator.free(trace);
        if (trace.len == 0) return message;
        const result = try std.fmt.allocPrint(allocator, "{s}\n{s}", .{ message, trace });
        allocator.free(message);
        return result;
    }
};

//======================================================================================================================
// Owned values
//======================================================================================================================
// translate_c expands JS_MKVAL via std.mem.zeroInit, which cannot initialize JSValueUnion.
// On 64-bit targets these constants have a zero payload and the tag from quickjs.h.
fn immediate(comptime tag: i64) c.JSValue {
    return .{ .u = .{ .uint64 = 0 }, .tag = tag };
}

//----------------------------------------------------------------------------------------------------------------------
pub const Value = struct {
    ctx: Context,
    raw: c.JSValue,

    pub fn deinit(self: Value) void {
        c.JS_FreeValue(self.ctx.raw, self.raw);
    }

    pub fn dup(self: Value) Value {
        return self.ctx.own(c.JS_DupValue(self.ctx.raw, self.raw));
    }

    pub fn isUndefined(self: Value) bool {
        return c.JS_IsUndefined(self.raw);
    }

    pub fn isNull(self: Value) bool {
        return c.JS_IsNull(self.raw);
    }

    pub fn isBool(self: Value) bool {
        return c.JS_IsBool(self.raw);
    }

    pub fn isNumber(self: Value) bool {
        return c.JS_IsNumber(self.raw);
    }

    pub fn isBigInt(self: Value) bool {
        return c.JS_IsBigInt(self.raw);
    }

    pub fn isString(self: Value) bool {
        return c.JS_IsString(self.raw);
    }

    pub fn isObject(self: Value) bool {
        return c.JS_IsObject(self.raw);
    }

    pub fn isFunction(self: Value) bool {
        return c.JS_IsFunction(self.ctx.raw, self.raw);
    }

    pub fn isUint8Array(self: Value) bool {
        return c.JS_GetTypedArrayType(self.raw) == c.JS_TYPED_ARRAY_UINT8;
    }

    pub fn isArrayBuffer(self: Value) bool {
        return c.JS_IsArrayBuffer(self.raw);
    }

    pub fn toBool(self: Value) Error!bool {
        const result = c.JS_ToBool(self.ctx.raw, self.raw);
        if (result < 0) return error.Exception;
        return result != 0;
    }

    pub fn toI32(self: Value) Error!i32 {
        var result: i32 = undefined;
        if (c.JS_ToInt32(self.ctx.raw, &result, self.raw) < 0) return error.Exception;
        return result;
    }

    pub fn toU32(self: Value) Error!u32 {
        var result: u32 = undefined;
        if (c.JS_ToUint32(self.ctx.raw, &result, self.raw) < 0) return error.Exception;
        return result;
    }

    pub fn toF64(self: Value) Error!f64 {
        var result: f64 = undefined;
        if (c.JS_ToFloat64(self.ctx.raw, &result, self.raw) < 0) return error.Exception;
        return result;
    }

    /// Convert a BigInt modulo 2^64 without passing through a JS Number.
    pub fn toBigU64(self: Value) Error!u64 {
        var result: u64 = undefined;
        if (c.JS_ToBigUint64(self.ctx.raw, &result, self.raw) < 0) return error.Exception;
        return result;
    }

    pub fn toString(self: Value, allocator: Allocator) error{ Exception, OutOfMemory }![]u8 {
        var len: usize = undefined;
        const ptr = c.JS_ToCStringLen(self.ctx.raw, &len, self.raw) orelse return error.Exception;
        defer c.JS_FreeCString(self.ctx.raw, ptr);
        return allocator.dupe(u8, ptr[0..len]);
    }

    // This pointer is valid only until JS can run again and detach or resize the buffer.
    fn typedArrayView(self: Value, access: enum { read, write }) Error![]u8 {
        const ctx = self.ctx;
        var offset: usize = undefined;
        var len: usize = undefined;
        var width: usize = undefined;
        const buffer = try ctx.checked(c.JS_GetTypedArrayBuffer(ctx.raw, self.raw, &offset, &len, &width));
        defer buffer.deinit();
        if (access == .write and c.JS_IsImmutableArrayBuffer(buffer.raw) != 0) {
            return ctx.throwTypeError("Expected a writable ArrayBuffer");
        }

        // In 0.18 the C accessors report the initial length of length-tracking views.
        // After a resize only a tracking view can have an element beyond that length.
        // Check the actual index, since JS can override the length property.
        var size: usize = undefined;
        const ptr = c.JS_GetArrayBuffer(ctx.raw, &size, buffer.raw) orelse return error.Exception;
        if (offset > size) return ctx.throwTypeError("TypedArray offset out of bounds");
        const available = (size - offset) / width * width;
        if (len < available) {
            const index = c.JS_NewAtomUInt32(ctx.raw, @intCast(len / width));
            if (index == c.JS_ATOM_NULL) return error.Exception;
            defer c.JS_FreeAtom(ctx.raw, index);
            const present = c.JS_GetOwnProperty(ctx.raw, null, self.raw, index);
            if (present < 0) return error.Exception;
            if (present != 0) len = available;
        }
        return ptr[offset..][0..@min(len, available)];
    }

    /// Borrow the visible bytes of a writable TypedArray. Keep the value alive and
    /// finish writing before any JS can run again and detach or resize the buffer.
    pub fn writableTypedArrayBytes(self: Value) Error![]u8 {
        return self.typedArrayView(.write);
    }

    /// Borrow a Uint8Array until the value is released or JS can run again.
    pub fn uint8ArrayBytes(self: Value) Error![]const u8 {
        if (!self.isUint8Array()) return self.ctx.throwTypeError("Expected a Uint8Array");
        return self.typedArrayView(.read);
    }

    pub fn toUint8Array(self: Value, allocator: Allocator) Error![]u8 {
        return allocator.dupe(u8, try self.uint8ArrayBytes());
    }

    /// Replace exactly the bytes visible through this view, respecting its offset.
    pub fn writeUint8Array(self: Value, bytes: []const u8) Error!void {
        if (!self.isUint8Array()) return self.ctx.throwTypeError("Expected a Uint8Array");
        const view = try self.writableTypedArrayBytes();
        if (bytes.len != view.len) return self.ctx.throwTypeError("Uint8Array length mismatch");
        @memcpy(view, bytes);
    }

    pub fn toArrayBuffer(self: Value, allocator: Allocator) Error![]u8 {
        if (!self.isArrayBuffer()) return self.ctx.throwTypeError("Expected an ArrayBuffer");
        var len: usize = undefined;
        const ptr = c.JS_GetArrayBuffer(self.ctx.raw, &len, self.raw) orelse return error.Exception;
        return allocator.dupe(u8, ptr[0..len]);
    }

    pub fn get(self: Value, name: [:0]const u8) Error!Value {
        return self.ctx.checked(c.JS_GetPropertyStr(self.ctx.raw, self.raw, name.ptr));
    }

    pub fn set(self: Value, name: [:0]const u8, value: Value) Error!void {
        if (self.ctx.raw != value.ctx.raw) return error.ContextMismatch;
        // JS_SetPropertyStr consumes its last argument on both success and failure.
        if (c.JS_SetPropertyStr(self.ctx.raw, self.raw, name.ptr, value.dup().raw) < 0) return error.Exception;
    }

    /// Pass null for a plain function call with an undefined receiver.
    pub fn call(self: Value, this: ?Value, args: []const Value) Error!Value {
        const ctx = self.ctx;
        const receiver = this orelse ctx.newUndefined();
        if (receiver.ctx.raw != ctx.raw) return error.ContextMismatch;
        const argc = std.math.cast(c_int, args.len) orelse return error.TooManyArguments;
        var local: [8]c.JSValue = undefined;
        const argv = if (args.len <= local.len)
            local[0..args.len]
        else
            try std.heap.c_allocator.alloc(c.JSValue, args.len);
        defer if (args.len > local.len) std.heap.c_allocator.free(argv);
        for (args, argv) |arg, *slot| {
            if (arg.ctx.raw != ctx.raw) return error.ContextMismatch;
            slot.* = arg.raw;
        }
        return ctx.checked(c.JS_Call(ctx.raw, self.raw, receiver.raw, argc, argv.ptr));
    }

    pub fn bindCFunction(self: Value, name: [:0]const u8, arity: u8, callback: *const c.JSCFunction) Error!void {
        const function = try self.ctx.checked(c.JS_NewCFunction(self.ctx.raw, callback, name.ptr, arity));
        defer function.deinit();
        try self.set(name, function);
    }

    pub fn bindFunction(self: Value, name: [:0]const u8, arity: u8, comptime callback: HostFunction) Error!void {
        try self.bindCFunction(name, arity, struct {
            fn invoke(
                context: ?*c.JSContext,
                receiver: c.JSValue,
                argc: c_int,
                argv: [*c]c.JSValue,
            ) callconv(.c) c.JSValue {
                const ctx = Context{ .raw = context.? };
                const result = callback(ctx, .{
                    .ctx = ctx,
                    .this = receiver,
                    .len = @intCast(argc),
                    .argv = argv,
                }) catch |err| switch (err) {
                    error.Exception => return immediate(c.JS_TAG_EXCEPTION),
                    error.OutOfMemory => return c.JS_ThrowOutOfMemory(context),
                    else => return c.JS_ThrowTypeError(context, "%s", @errorName(err).ptr),
                };
                if (result.ctx.raw != ctx.raw) {
                    result.deinit();
                    return c.JS_ThrowTypeError(context, "Host returned a value from another context");
                }
                return result.raw;
            }
        }.invoke);
    }
};

//======================================================================================================================
// Native callbacks
//======================================================================================================================
/// The callback borrows ctx and args for the duration of the call and transfers its result to JS.
pub const HostFunction = fn (ctx: Context, args: Arguments) Error!Value;

//----------------------------------------------------------------------------------------------------------------------
/// QuickJS owns the argument list. Each accessor returns a new owned reference.
pub const Arguments = struct {
    ctx: Context,
    this: c.JSValue,
    len: usize,
    argv: [*c]const c.JSValue,

    pub fn receiver(self: Arguments) Value {
        return self.ctx.own(self.this).dup();
    }

    pub fn get(self: Arguments, index: usize) Value {
        if (index >= self.len) return self.ctx.newUndefined();
        return self.ctx.own(self.argv[index]).dup();
    }
};
