const std = @import("std");
const builtin = @import("builtin");
const c = @import("orx_raw");

//----------------------------------------------------------------------------------------------------------------------
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;

//======================================================================================================================
// C boundary
//======================================================================================================================
pub const Error = error{OrxFailure};

//----------------------------------------------------------------------------------------------------------------------
pub fn checkStatus(status: c.orxSTATUS) Error!void {
    if (status != c.orxSTATUS_SUCCESS) return error.OrxFailure;
}

//----------------------------------------------------------------------------------------------------------------------
pub fn toBool(value: c.orxBOOL) bool {
    return value != 0;
}

//----------------------------------------------------------------------------------------------------------------------
pub fn fromBool(value: bool) c.orxBOOL {
    return @intFromBool(value);
}

//----------------------------------------------------------------------------------------------------------------------
/// Borrow a NUL-terminated Orx string. Null represents an empty string.
pub fn string(ptr: ?[*]const u8) [:0]const u8 {
    const terminated: [*:0]const u8 = @ptrCast(ptr orelse return "");
    return std.mem.span(terminated);
}

//----------------------------------------------------------------------------------------------------------------------
/// Validate app and callback pointers before exposing their addresses to Orx.
pub fn MutablePointee(comptime Ptr: type) type {
    const info = @typeInfo(Ptr);
    if (info != .pointer or info.pointer.size != .one or info.pointer.attrs.@"const") {
        @compileError("expected a mutable single-item pointer (*T), got " ++ @typeName(Ptr));
    }
    return info.pointer.child;
}

//----------------------------------------------------------------------------------------------------------------------
/// The caller must use the type originally stored at this address.
pub fn context(comptime T: type, ptr: ?*anyopaque) ?*T {
    return @ptrCast(@alignCast(ptr));
}

//======================================================================================================================
// Engine version
//======================================================================================================================
pub const Version = struct {
    major: u32,
    minor: u32,
    build: u32,
    release: [:0]const u8,
};

//----------------------------------------------------------------------------------------------------------------------
pub fn getVersion() Version {
    var raw: c.orxVERSION = undefined;
    _ = c.orxSystem_GetVersion(&raw);
    return .{
        .major = raw.u32Major,
        .minor = raw.u32Minor,
        .build = raw.u32Build,
        .release = string(raw.zRelease),
    };
}

//======================================================================================================================
// Desktop application lifecycle
//======================================================================================================================
/// Call on the main thread with a mutable app pointer and the argument to Zig's main.
/// Provide pub init(*App) !void and pub run(*App) !bool. Return false to exit normally.
/// Optional pub bootstrap(*App) !bool runs before the default config loads. Return false to skip it.
/// Optional pub exit(*App) void runs after successful initialization. Callback errors propagate to the caller.
pub fn run(app: anytype, process: std.process.Init) !void {
    if (builtin.os.tag != .windows) return runWithArgs(app, process.minimal.args.vector);

    // Windows exposes one WTF-16 command line. The iterator owns the resulting WTF-8 strings.
    var args = try process.minimal.args.iterateAllocator(process.gpa);
    defer args.deinit();

    var argv: std.ArrayList([*:0]const u8) = .empty;
    defer argv.deinit(process.gpa);
    while (args.next()) |arg| try argv.append(process.gpa, arg.ptr);
    try runWithArgs(app, argv.items);
}

//----------------------------------------------------------------------------------------------------------------------
/// Allocation-free entry point for an existing argument vector, including the executable name at index zero.
pub fn runWithArgs(app: anytype, argv: []const [*:0]const u8) !void {
    const App = MutablePointee(@TypeOf(app));
    if (argv.len == 0 or argv.len > std.math.maxInt(u32)) return error.InvalidArguments;
    if (active != null) return error.AlreadyRunning;

    const Callbacks = Bridge(App);
    var state: Callbacks = .{ .app = app };
    active = &state;
    defer {
        active = null;
        frame_index = 0;
    }

    if (@hasDecl(App, "bootstrap")) try checkStatus(c.orxConfig_SetBootstrap(Callbacks.bootstrap));
    defer if (@hasDecl(App, "bootstrap")) {
        _ = c.orxConfig_SetBootstrap(null);
    };

    // Desktop orxParam_SetArgs duplicates each string before use, despite its mutable C signature.
    const params: [*c][*c]u8 = @ptrCast(@constCast(argv.ptr));
    c.orx_Execute(@intCast(argv.len), params, Callbacks.init, Callbacks.runFrame, Callbacks.exit);
    if (state.failure) |err| return err;
    if (!state.initialized) return error.OrxFailure;
}

//----------------------------------------------------------------------------------------------------------------------
// orx_Execute is synchronous and its callbacks carry no user data. Only one app can own the engine.
var active: ?*anyopaque = null;

//----------------------------------------------------------------------------------------------------------------------
var frame_index: u32 = 0;

//----------------------------------------------------------------------------------------------------------------------
/// Zero-based frame of the desktop loop, or zero outside run. Orx ticks the clocks after the run callback.
pub fn frameCount() u32 {
    return frame_index;
}

//----------------------------------------------------------------------------------------------------------------------
fn Bridge(comptime App: type) type {
    return struct {
        app: *App,
        initialized: bool = false,
        failure: ?anyerror = null,
        next_frame: u32 = 0,

        fn current() *@This() {
            return context(@This(), active).?;
        }

        fn fail(self: *@This(), err: anyerror) c.orxSTATUS {
            self.failure = err;
            return c.orxSTATUS_FAILURE;
        }

        fn bootstrap() callconv(.c) c.orxSTATUS {
            const self = current();
            const result: anyerror!bool = self.app.bootstrap();
            const load_default = result catch |err| return self.fail(err);
            return if (load_default) c.orxSTATUS_SUCCESS else c.orxSTATUS_FAILURE;
        }

        fn init() callconv(.c) c.orxSTATUS {
            const self = current();
            // A bootstrap failure only suppresses the default file in Orx. Stop startup on a Zig error.
            if (self.failure != null) return c.orxSTATUS_FAILURE;
            const result: anyerror!void = self.app.init();
            result catch |err| return self.fail(err);
            self.initialized = true;
            return c.orxSTATUS_SUCCESS;
        }

        fn runFrame() callconv(.c) c.orxSTATUS {
            const self = current();
            frame_index = self.next_frame;
            self.next_frame +%= 1;
            const result: anyerror!bool = self.app.run();
            const keep_running = result catch |err| return self.fail(err);
            return if (keep_running) c.orxSTATUS_SUCCESS else c.orxSTATUS_FAILURE;
        }

        fn exit() callconv(.c) void {
            const self = current();
            if (@hasDecl(App, "exit") and self.initialized) self.app.exit();
        }
    };
}

//======================================================================================================================
// Tests
//======================================================================================================================
test "status, booleans, nullable strings and typed contexts" {
    try checkStatus(c.orxSTATUS_SUCCESS);
    try expectError(error.OrxFailure, checkStatus(c.orxSTATUS_FAILURE));
    try expectError(error.OrxFailure, checkStatus(c.orxSTATUS_NONE));
    try expect(toBool(fromBool(true)));
    try expect(!toBool(fromBool(false)));
    try expect(toBool(7));

    const sentinel: [*:0]const u8 = "orx";
    const optional: ?[*]const u8 = sentinel;
    try std.testing.expectEqualStrings("orx", string(sentinel));
    try std.testing.expectEqualStrings("orx", string(optional));
    try std.testing.expectEqualStrings("", string(null));
    var value: u64 = 12;
    try expectEqual(&value, context(u64, &value).?);
    try expectEqual(null, context(u64, null));
}

//----------------------------------------------------------------------------------------------------------------------
test "Orx runtime matches the linked headers" {
    const version = getVersion();
    try expect(version.major == c.__orxVERSION_MAJOR__);
    try expect(version.minor == c.__orxVERSION_MINOR__);
    try expect(version.build == c.__orxVERSION_BUILD__);
    try expect(version.release.len != 0);
}

//----------------------------------------------------------------------------------------------------------------------
test "desktop bridge distinguishes skipping default config, normal exit and app errors" {
    const start = run;
    const App = struct {
        frames: u32 = 0,
        exited: bool = false,
        reject: bool = false,

        pub fn bootstrap(self: *@This()) !bool {
            if (self.reject) return error.NoData;
            return false;
        }

        pub fn init(self: *@This()) void {
            self.frames = 0;
        }

        pub fn run(self: *@This()) !bool {
            try expectEqual(self.frames, frameCount());
            self.frames += 1;
            return self.frames < 2;
        }

        pub fn exit(self: *@This()) void {
            self.exited = true;
        }

        fn main(self: *@This(), process: std.process.Init) !void {
            try start(self, process);
        }
    };
    // Link both entry points, but invoke only the Zig shims.
    std.mem.doNotOptimizeAway(&App.main);
    var app: App = .{};
    const Callbacks = Bridge(App);
    var state: Callbacks = .{ .app = &app };
    active = &state;
    defer {
        active = null;
        frame_index = 0;
    }

    try expectError(error.AlreadyRunning, runWithArgs(&app, &.{"app"}));
    try expectEqual(c.orxSTATUS_FAILURE, Callbacks.bootstrap());
    try checkStatus(Callbacks.init());
    try checkStatus(Callbacks.runFrame());
    try expectEqual(c.orxSTATUS_FAILURE, Callbacks.runFrame());
    Callbacks.exit();
    try expectEqual(null, state.failure);
    try expect(app.exited);

    app = .{ .reject = true };
    state = .{ .app = &app };
    try expectEqual(c.orxSTATUS_FAILURE, Callbacks.bootstrap());
    try expectEqual(c.orxSTATUS_FAILURE, Callbacks.init());
    Callbacks.exit();
    try expectEqual(error.NoData, state.failure.?);
    try expect(!state.initialized);
    try expect(!app.exited);
}

//----------------------------------------------------------------------------------------------------------------------
test "desktop bridge skips app exit when init fails" {
    const App = struct {
        exited: bool = false,

        pub fn init(_: *@This()) !void {
            return error.InitFailed;
        }

        pub fn exit(self: *@This()) void {
            self.exited = true;
        }
    };
    var app: App = .{};
    const Callbacks = Bridge(App);
    var state: Callbacks = .{ .app = &app };
    active = &state;
    defer active = null;

    try expectEqual(c.orxSTATUS_FAILURE, Callbacks.init());
    Callbacks.exit();
    try expectEqual(error.InitFailed, state.failure.?);
    try expect(!app.exited);
}

//----------------------------------------------------------------------------------------------------------------------
test "app without optional callbacks preserves frame errors" {
    const App = struct {
        pub fn init(_: *@This()) !void {}

        pub fn run(_: *@This()) !bool {
            return error.FrameFailed;
        }
    };
    var app: App = .{};
    try expectError(error.InvalidArguments, runWithArgs(&app, &.{}));
    const Callbacks = Bridge(App);
    var state: Callbacks = .{ .app = &app };
    active = &state;
    defer active = null;
    try checkStatus(Callbacks.init());
    try expectEqual(c.orxSTATUS_FAILURE, Callbacks.runFrame());
    Callbacks.exit();
    try expectEqual(error.FrameFailed, state.failure.?);
}
