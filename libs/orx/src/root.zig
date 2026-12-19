//! Desktop Orx helpers. Handles borrow Orx state unless explicitly created by the caller.
//! Use run(&app, init) from main(init: std.process.Init). See runtime.run for the callback signatures.
//! Use c for the complete Orx API or pass a handle's raw pointer to an unwrapped function.
const std = @import("std");
pub const c = @import("orx_raw");
pub const runtime = @import("runtime.zig");
pub const math = @import("math.zig");
pub const config = @import("config.zig");
pub const resource = @import("resource.zig");
pub const object = @import("object.zig");
pub const viewport = @import("viewport.zig");
pub const input = @import("input.zig");
pub const clock = @import("clock.zig");
pub const event = @import("event.zig");
pub const sound = @import("sound.zig");

//======================================================================================================================
// Application lifecycle
//======================================================================================================================
pub const Error = runtime.Error;

//----------------------------------------------------------------------------------------------------------------------
pub const checkStatus = runtime.checkStatus;

//----------------------------------------------------------------------------------------------------------------------
pub const Version = runtime.Version;

//----------------------------------------------------------------------------------------------------------------------
pub const getVersion = runtime.getVersion;

//----------------------------------------------------------------------------------------------------------------------
pub const run = runtime.run;

//----------------------------------------------------------------------------------------------------------------------
pub const runWithArgs = runtime.runWithArgs;

//======================================================================================================================
// Math and color
//======================================================================================================================
pub const Vec2 = math.Vec2;

//----------------------------------------------------------------------------------------------------------------------
pub const Vec3 = math.Vec3;

//----------------------------------------------------------------------------------------------------------------------
pub const Color = math.Color;

//----------------------------------------------------------------------------------------------------------------------
pub const Aabb = math.Aabb;

//======================================================================================================================
// Scene and coordinate conversion
//======================================================================================================================
pub const Object = object.Object;

//----------------------------------------------------------------------------------------------------------------------
pub const Viewport = viewport.Viewport;

//----------------------------------------------------------------------------------------------------------------------
pub const Camera = viewport.Camera;

//----------------------------------------------------------------------------------------------------------------------
pub const screenToWorld = viewport.screenToWorld;

//----------------------------------------------------------------------------------------------------------------------
pub const worldToScreen = viewport.worldToScreen;

//======================================================================================================================
// Input, clocks, events and sound
//======================================================================================================================
pub const mouse = input.mouse;

//----------------------------------------------------------------------------------------------------------------------
pub const Clock = clock.Clock;

//----------------------------------------------------------------------------------------------------------------------
pub const ClockInfo = clock.ClockInfo;

//----------------------------------------------------------------------------------------------------------------------
pub const Event = event.Event;

//----------------------------------------------------------------------------------------------------------------------
pub const Sound = sound.Sound;

//======================================================================================================================
// Tests
//======================================================================================================================
test {
    _ = @import("headless_test.zig");
}

//----------------------------------------------------------------------------------------------------------------------
test "handles have pointer size and alignment" {
    inline for (.{ Object, Viewport, Camera, Clock, Sound }) |Handle| {
        const Raw = @FieldType(Handle, "raw");
        try std.testing.expectEqual(@sizeOf(Raw), @sizeOf(Handle));
        try std.testing.expectEqual(@alignOf(Raw), @alignOf(Handle));
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "link the desktop API without executing it" {
    // Generic shims have concrete instantiations in the subsystem tests.
    inline for (.{
        runtime, math,                Vec2,           Vec3,   Color,    Aabb,
        config,  config.SectionGuard, resource,       Object, viewport, Viewport,
        Camera,  input,               input.SetGuard, mouse,  Clock,    ClockInfo,
        event,   Event,               Sound,
    }) |Api| {
        inline for (comptime std.meta.declarations(Api)) |name| {
            const member = @field(Api, name);
            const info = @typeInfo(@TypeOf(member));
            if (info == .@"fn" and !info.@"fn".is_generic) std.mem.doNotOptimizeAway(&member);
        }
    }
    std.mem.doNotOptimizeAway(&c.orx_Execute);
}
