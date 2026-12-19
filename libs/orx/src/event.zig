const std = @import("std");
const c = @import("orx_raw");
const rt = @import("runtime.zig");

//----------------------------------------------------------------------------------------------------------------------
const expectEqual = std.testing.expectEqual;

//======================================================================================================================
// Event values and synchronous dispatch
//======================================================================================================================
/// Orx tracks 32 IDs per event type. Handles and payloads are borrowed for the duration of dispatch.
pub const Event = struct {
    event_type: c.orxEVENT_TYPE,
    id: u5,
    sender: c.orxHANDLE = null,
    recipient: c.orxHANDLE = null,
    payload: ?*anyopaque = null,

    pub fn fromRaw(raw: c.orxEVENT) Event {
        return .{
            .event_type = raw.eType,
            .id = @intCast(raw.eID),
            .sender = raw.hSender,
            .recipient = raw.hRecipient,
            .payload = raw.pstPayload,
        };
    }

    pub fn toRaw(self: Event) c.orxEVENT {
        return .{
            .eType = self.event_type,
            .eID = self.id,
            .hSender = self.sender,
            .hRecipient = self.recipient,
            .pstPayload = self.payload,
            .pContext = null,
        };
    }

    /// The caller must choose T according to this event's type and ID.
    pub fn payloadAs(self: Event, comptime T: type) ?*T {
        return rt.context(T, self.payload);
    }

    pub fn senderAs(self: Event, comptime T: type) ?*T {
        return rt.context(T, self.sender);
    }

    pub fn recipientAs(self: Event, comptime T: type) ?*T {
        return rt.context(T, self.recipient);
    }
};

//----------------------------------------------------------------------------------------------------------------------
/// Returns error.OrxFailure if a handler stops propagation.
pub fn send(event: Event) rt.Error!void {
    var raw = event.toRaw();
    try rt.checkStatus(c.orxEvent_Send(&raw));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn sendShort(event_type: c.orxEVENT_TYPE, id: u5) rt.Error!void {
    try rt.checkStatus(c.orxEvent_SendShort(event_type, id));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn idFlag(id: u5) u32 {
    return @as(u32, 1) << id;
}

//======================================================================================================================
// Typed event handlers
//======================================================================================================================
/// Keep context at a stable address until removal. Return true to continue dispatch, false to stop.
/// Pass null for all IDs or combine idFlag values with bitwise OR to filter them.
pub fn addHandler(
    event_type: c.orxEVENT_TYPE,
    context: anytype,
    comptime handler: fn (*rt.MutablePointee(@TypeOf(context)), Event) bool,
    id_flags: ?u32,
) rt.Error!void {
    const callback = bridge(@TypeOf(context.*), handler);
    try rt.checkStatus(c.orxEvent_AddHandlerWithContext(event_type, callback, context));
    errdefer _ = c.orxEvent_RemoveHandlerWithContext(event_type, callback, context);
    if (id_flags) |flags| {
        const all = c.orxEVENT_KU32_MASK_ID_ALL;
        try rt.checkStatus(c.orxEvent_SetHandlerIDFlags(callback, event_type, context, flags, all));
    }
}

//----------------------------------------------------------------------------------------------------------------------
/// Removes every registration matching the type, handler and context.
pub fn removeHandler(
    event_type: c.orxEVENT_TYPE,
    context: anytype,
    comptime handler: fn (*rt.MutablePointee(@TypeOf(context)), Event) bool,
) rt.Error!void {
    const callback = bridge(@TypeOf(context.*), handler);
    try rt.checkStatus(c.orxEvent_RemoveHandlerWithContext(event_type, callback, context));
}

//----------------------------------------------------------------------------------------------------------------------
fn bridge(comptime T: type, comptime handler: fn (*T, Event) bool) c.orxEVENT_HANDLER {
    return struct {
        fn dispatch(raw: [*c]const c.orxEVENT) callconv(.c) c.orxSTATUS {
            const context = rt.context(T, raw.*.pContext) orelse return c.orxSTATUS_FAILURE;
            return if (handler(context, Event.fromRaw(raw.*))) c.orxSTATUS_SUCCESS else c.orxSTATUS_FAILURE;
        }
    }.dispatch;
}

//======================================================================================================================
// Tests
//======================================================================================================================
test "event bridge passes typed pointers and translates propagation status" {
    const Receiver = struct {
        total: u32 = 0,

        fn receive(self: *@This(), event: Event) bool {
            if (event.recipientAs(@This()) != self) return false;
            const sender = event.senderAs(@This()) orelse return false;
            const value = event.payloadAs(u32) orelse return false;
            self.total += sender.total + value.*;
            return true;
        }
    };
    var source: Receiver = .{ .total = 2 };
    var target: Receiver = .{};
    var amount: u32 = 5;
    const event: Event = .{
        .event_type = c.orxEVENT_TYPE_USER_DEFINED,
        .id = 31,
        .sender = &source,
        .recipient = &target,
        .payload = &amount,
    };
    var raw = event.toRaw();
    raw.pContext = &target;
    const dispatch = bridge(Receiver, Receiver.receive).?;
    try expectEqual(c.orxSTATUS_SUCCESS, dispatch(&raw));
    try expectEqual(7, target.total);
    raw.pstPayload = null;
    try expectEqual(c.orxSTATUS_FAILURE, dispatch(&raw));
    try expectEqual(0x80000000, idFlag(event.id));
}
