const std = @import("std");
const c = @import("orx_raw");
const rt = @import("runtime.zig");

//----------------------------------------------------------------------------------------------------------------------
const expectEqual = std.testing.expectEqual;

//======================================================================================================================
// Clock timing and callback order
//======================================================================================================================
pub const ClockInfo = struct {
    dt: f32,
    time: f32,
    tick_size: f32,
    /// Zero-based game frame during runtime.run, zero outside it. Orx 1.17 stores this in the game loop.
    frame_count: u32,

    pub fn fromRaw(raw: c.orxCLOCK_INFO) ClockInfo {
        return .{
            .dt = raw.fDT,
            .time = raw.fTime,
            .tick_size = raw.fTickSize,
            .frame_count = rt.frameCount(),
        };
    }
};

//----------------------------------------------------------------------------------------------------------------------
pub const Modifier = enum(c.orxCLOCK_MODIFIER) {
    fixed = c.orxCLOCK_MODIFIER_FIXED,
    multiply = c.orxCLOCK_MODIFIER_MULTIPLY,
    maxed = c.orxCLOCK_MODIFIER_MAXED,
    average = c.orxCLOCK_MODIFIER_AVERAGE,
};

//----------------------------------------------------------------------------------------------------------------------
pub const Priority = enum(c.orxCLOCK_PRIORITY) {
    lowest = c.orxCLOCK_PRIORITY_LOWEST,
    lower = c.orxCLOCK_PRIORITY_LOWER,
    low = c.orxCLOCK_PRIORITY_LOW,
    normal = c.orxCLOCK_PRIORITY_NORMAL,
    high = c.orxCLOCK_PRIORITY_HIGH,
    higher = c.orxCLOCK_PRIORITY_HIGHER,
    highest = c.orxCLOCK_PRIORITY_HIGHEST,
};

//======================================================================================================================
// Clock handles and typed callbacks
//======================================================================================================================
pub const Clock = struct {
    raw: *c.orxCLOCK,

    /// Both getCore and get return borrowed handles.
    pub fn getCore() rt.Error!Clock {
        return get(c.orxCLOCK_KZ_CORE) orelse error.OrxFailure;
    }

    pub fn get(name: [:0]const u8) ?Clock {
        return .{ .raw = c.orxClock_Get(name.ptr) orelse return null };
    }

    pub fn createFromConfig(name: [:0]const u8) rt.Error!Clock {
        return .{ .raw = c.orxClock_CreateFromConfig(name.ptr) orelse return error.OrxFailure };
    }

    /// Release one owned reference outside a clock update. Orx reports failure if others still hold the clock.
    pub fn delete(self: Clock) rt.Error!void {
        try rt.checkStatus(c.orxClock_Delete(self.raw));
    }

    pub fn getInfo(self: Clock) ClockInfo {
        // Orx returns the address of the clock's embedded info.
        return ClockInfo.fromRaw(c.orxClock_GetInfo(self.raw).*);
    }

    pub fn pause(self: Clock, paused: bool) void {
        c.orxClock_Pause(self.raw, rt.fromBool(paused));
    }

    pub fn isPaused(self: Clock) bool {
        return rt.toBool(c.orxClock_IsPaused(self.raw));
    }

    /// Zero disables the modifier. For average, specify a whole number of history samples.
    pub fn setModifier(self: Clock, modifier: Modifier, value: f32) rt.Error!void {
        if (modifier == .average) {
            // Orx converts the sample count to u32, allocates a u32 byte size and takes a modulus by the count.
            const limit = (1 << 32) / @sizeOf(f32);
            if (value < 0 or value >= limit or @trunc(value) != value) return error.OrxFailure;
        }
        try rt.checkStatus(c.orxClock_SetModifier(self.raw, @backingInt(modifier), value));
    }

    /// Keep the context pointer stable until unregister. Higher priorities run first.
    pub fn register(
        self: Clock,
        context: anytype,
        comptime callback: fn (*rt.MutablePointee(@TypeOf(context)), ClockInfo) void,
        priority: Priority,
    ) rt.Error!void {
        const dispatch = bridge(@TypeOf(context.*), callback);
        const status = c.orxClock_Register(self.raw, dispatch, context, c.orxMODULE_ID_MAIN, @backingInt(priority));
        try rt.checkStatus(status);
    }

    /// Removes all registrations matching the callback and context on this clock.
    pub fn unregister(
        self: Clock,
        context: anytype,
        comptime callback: fn (*rt.MutablePointee(@TypeOf(context)), ClockInfo) void,
    ) rt.Error!void {
        const dispatch = bridge(@TypeOf(context.*), callback);
        try rt.checkStatus(c.orxClock_Unregister(self.raw, dispatch, context));
    }
};

//----------------------------------------------------------------------------------------------------------------------
fn bridge(comptime T: type, comptime callback: fn (*T, ClockInfo) void) c.orxCLOCK_FUNCTION {
    return struct {
        fn dispatch(raw: [*c]const c.orxCLOCK_INFO, context: ?*anyopaque) callconv(.c) void {
            callback(rt.context(T, context) orelse return, ClockInfo.fromRaw(raw.*));
        }
    }.dispatch;
}

//======================================================================================================================
// Tests
//======================================================================================================================
test "clock bridge copies timing values to a typed callback" {
    const Receiver = struct {
        last: ?ClockInfo = null,

        fn tick(self: *@This(), info: ClockInfo) void {
            self.last = info;
        }
    };
    const raw: c.orxCLOCK_INFO = .{
        .fTickSize = 0.125,
        .fDT = 0.25,
        .fTime = 2,
        .afModifierList = @splat(0),
    };
    var receiver: Receiver = .{};
    const dispatch = bridge(Receiver, Receiver.tick).?;
    dispatch(&raw, null);
    try expectEqual(null, receiver.last);
    dispatch(&raw, &receiver);
    const info = receiver.last.?;
    try expectEqual(0.125, info.tick_size);
    try expectEqual(0.25, info.dt);
    try expectEqual(2, info.time);
    try expectEqual(0, info.frame_count);
}
