const std = @import("std");
const c = @import("orx_raw");
const rt = @import("runtime.zig");

//----------------------------------------------------------------------------------------------------------------------
const Error = rt.Error;
const expectEqual = std.testing.expectEqual;

//======================================================================================================================
// Sound playback
//======================================================================================================================
/// Only delete sounds you created. Sounds retrieved from an Object are borrowed.
pub const Sound = struct {
    raw: *c.orxSOUND,

    pub const Status = enum(c.orxSOUND_STATUS) {
        playing = c.orxSOUND_STATUS_PLAY,
        paused = c.orxSOUND_STATUS_PAUSE,
        stopped = c.orxSOUND_STATUS_STOP,
        none = c.orxSOUND_STATUS_NONE,

        fn fromRaw(raw: c.orxSOUND_STATUS) Status {
            return switch (raw) {
                c.orxSOUND_STATUS_PLAY => .playing,
                c.orxSOUND_STATUS_PAUSE => .paused,
                c.orxSOUND_STATUS_STOP => .stopped,
                else => .none,
            };
        }
    };

    pub fn createFromConfig(section: [:0]const u8) Error!Sound {
        return .{ .raw = c.orxSound_CreateFromConfig(section.ptr) orelse return error.OrxFailure };
    }

    pub fn delete(self: Sound) Error!void {
        try rt.checkStatus(c.orxSound_Delete(self.raw));
    }

    pub fn play(self: Sound) Error!void {
        try rt.checkStatus(c.orxSound_Play(self.raw));
    }

    pub fn pause(self: Sound) Error!void {
        try rt.checkStatus(c.orxSound_Pause(self.raw));
    }

    pub fn stop(self: Sound) Error!void {
        try rt.checkStatus(c.orxSound_Stop(self.raw));
    }

    pub fn getStatus(self: Sound) Status {
        return Status.fromRaw(c.orxSound_GetStatus(self.raw));
    }

    pub fn setVolume(self: Sound, volume: f32) Error!void {
        try rt.checkStatus(c.orxSound_SetVolume(self.raw, volume));
    }

    pub fn getVolume(self: Sound) f32 {
        return c.orxSound_GetVolume(self.raw);
    }

    pub fn setPitch(self: Sound, pitch: f32) Error!void {
        try rt.checkStatus(c.orxSound_SetPitch(self.raw, pitch));
    }

    pub fn getPitch(self: Sound) f32 {
        return c.orxSound_GetPitch(self.raw);
    }

    pub fn setLoop(self: Sound, loop: bool) Error!void {
        try rt.checkStatus(c.orxSound_Loop(self.raw, rt.fromBool(loop)));
    }

    pub fn isLooping(self: Sound) bool {
        return rt.toBool(c.orxSound_IsLooping(self.raw));
    }
};

//======================================================================================================================
// Tests
//======================================================================================================================
test "sound status handles known states, sentinels and unknown values" {
    const Status = Sound.Status;
    try expectEqual(Status.playing, Status.fromRaw(c.orxSOUND_STATUS_PLAY));
    try expectEqual(Status.paused, Status.fromRaw(c.orxSOUND_STATUS_PAUSE));
    try expectEqual(Status.stopped, Status.fromRaw(c.orxSOUND_STATUS_STOP));
    try expectEqual(Status.none, Status.fromRaw(c.orxSOUND_STATUS_NONE));
    try expectEqual(Status.none, Status.fromRaw(c.orxSOUND_STATUS_NUMBER));
    try expectEqual(Status.none, Status.fromRaw(12345));
}
