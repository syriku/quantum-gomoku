const std = @import("std");
const c = @import("orx_raw");
const rt = @import("runtime.zig");
const config = @import("config.zig");
const clock_api = @import("clock.zig");
const event_api = @import("event.zig");

//----------------------------------------------------------------------------------------------------------------------
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const Clock = clock_api.Clock;
const ClockInfo = clock_api.ClockInfo;
const Event = event_api.Event;

//======================================================================================================================
// Headless clock and event dispatch
//======================================================================================================================
pub fn clocks() !void {
    const Counter = struct {
        ticks: usize = 0,
        last: ?ClockInfo = null,

        fn tick(self: *@This(), info: ClockInfo) void {
            self.ticks += 1;
            self.last = info;
        }
    };

    const core = try Clock.getCore();
    try expectEqual(core.raw, Clock.get("core").?.raw);

    const name = "HeadlessTestClock";
    {
        var section = try config.pushSection(name);
        defer section.deinit();
        try config.setF32(c.orxCLOCK_KZ_CONFIG_FREQUENCY, 0);
    }
    defer config.clearSection(name) catch unreachable;
    const clock = try Clock.createFromConfig(name);
    defer clock.delete() catch unreachable;
    try expectEqual(clock.raw, Clock.get(name).?.raw);
    try std.testing.expectError(error.OrxFailure, clock.setModifier(.average, 0.5));
    try clock.setModifier(.fixed, 0.125);

    var first: Counter = .{};
    var second: Counter = .{};
    try clock.register(&first, Counter.tick, .normal);
    defer clock.unregister(&first, Counter.tick) catch unreachable;
    {
        try clock.register(&second, Counter.tick, .high);
        defer clock.unregister(&second, Counter.tick) catch unreachable;
        clock.pause(true);
        try expect(clock.isPaused());
        try rt.checkStatus(c.orxClock_Update());
        try expectEqual(0, first.ticks);
        clock.pause(false);
        try rt.checkStatus(c.orxClock_Update());
        try expectEqual(1, first.ticks);
        try expectEqual(1, second.ticks);
        try expectEqual(0.125, first.last.?.dt);
        try expectEqual(first.last.?, clock.getInfo());
    }
    try rt.checkStatus(c.orxClock_Update());
    try expectEqual(2, first.ticks);
    try expectEqual(1, second.ticks);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn events() !void {
    const kind = c.orxEVENT_TYPE_USER_DEFINED;
    const Receiver = struct {
        calls: usize = 0,
        total: u32 = 0,

        fn receive(self: *@This(), event: Event) bool {
            self.calls += 1;
            if (event.payloadAs(u32)) |amount| self.total += amount.*;
            return event.event_type == kind and event.id != 3;
        }
    };
    var filtered: Receiver = .{};
    var all: Receiver = .{};

    try event_api.addHandler(kind, &all, Receiver.receive, null);
    defer event_api.removeHandler(kind, &all, Receiver.receive) catch unreachable;
    {
        try event_api.addHandler(kind, &filtered, Receiver.receive, event_api.idFlag(1) | event_api.idFlag(3));
        defer event_api.removeHandler(kind, &filtered, Receiver.receive) catch unreachable;

        try event_api.sendShort(kind, 2);
        var value: u32 = 42;
        try event_api.send(.{ .event_type = kind, .id = 1, .payload = &value });
        try expectEqual(2, all.calls);
        try expectEqual(1, filtered.calls);
        try expectEqual(42, filtered.total);
        try std.testing.expectError(error.OrxFailure, event_api.sendShort(kind, 3));
        try expectEqual(1, filtered.calls);
    }
    try event_api.sendShort(kind, 1);
    try expectEqual(4, all.calls);
    try expectEqual(1, filtered.calls);
}
