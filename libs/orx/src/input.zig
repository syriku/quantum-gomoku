const c = @import("orx_raw");
const rt = @import("runtime.zig");
const math = @import("math.zig");

//======================================================================================================================
// Input sets
//======================================================================================================================
/// Use defer to restore the previous set in reverse push order.
pub const SetGuard = struct {
    active: bool = true,

    pub fn deinit(self: *SetGuard) void {
        if (!self.active) return;
        rt.checkStatus(c.orxInput_PopSet()) catch unreachable;
        self.active = false;
    }
};

//----------------------------------------------------------------------------------------------------------------------
pub fn selectSet(name: [:0]const u8) rt.Error!void {
    try rt.checkStatus(c.orxInput_SelectSet(name.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getCurrentSet() [:0]const u8 {
    return rt.string(c.orxInput_GetCurrentSet());
}

//----------------------------------------------------------------------------------------------------------------------
pub fn pushSet(name: [:0]const u8) rt.Error!SetGuard {
    try rt.checkStatus(c.orxInput_PushSet(name.ptr));
    return .{};
}

//----------------------------------------------------------------------------------------------------------------------
pub fn enableSet(name: [:0]const u8, enabled: bool) rt.Error!void {
    try rt.checkStatus(c.orxInput_EnableSet(name.ptr, rt.fromBool(enabled)));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn isSetEnabled(name: [:0]const u8) bool {
    return rt.toBool(c.orxInput_IsSetEnabled(name.ptr));
}

//======================================================================================================================
// Named actions in the selected set
//======================================================================================================================
pub fn isActive(name: [:0]const u8) bool {
    return rt.toBool(c.orxInput_IsActive(name.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn hasNewStatus(name: [:0]const u8) bool {
    return rt.toBool(c.orxInput_HasNewStatus(name.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn hasBeenActivated(name: [:0]const u8) bool {
    return rt.toBool(c.orxInput_HasBeenActivated(name.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn hasBeenDeactivated(name: [:0]const u8) bool {
    return rt.toBool(c.orxInput_HasBeenDeactivated(name.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getValue(name: [:0]const u8) f32 {
    return c.orxInput_GetValue(name.ptr);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn resetValue(name: [:0]const u8) rt.Error!void {
    try rt.checkStatus(c.orxInput_ResetValue(name.ptr));
}

//======================================================================================================================
// Mouse
//======================================================================================================================
pub const mouse = struct {
    pub const Button = enum(c.orxMOUSE_BUTTON) {
        left = c.orxMOUSE_BUTTON_LEFT,
        right = c.orxMOUSE_BUTTON_RIGHT,
        middle = c.orxMOUSE_BUTTON_MIDDLE,
        extra_1 = c.orxMOUSE_BUTTON_EXTRA_1,
        extra_2 = c.orxMOUSE_BUTTON_EXTRA_2,
        extra_3 = c.orxMOUSE_BUTTON_EXTRA_3,
        extra_4 = c.orxMOUSE_BUTTON_EXTRA_4,
        extra_5 = c.orxMOUSE_BUTTON_EXTRA_5,
        wheel_up = c.orxMOUSE_BUTTON_WHEEL_UP,
        wheel_down = c.orxMOUSE_BUTTON_WHEEL_DOWN,
    };

    pub fn getPosition() ?math.Vec2 {
        var raw: c.orxVECTOR = undefined;
        if (c.orxMouse_GetPosition(&raw) == null) return null;
        return math.Vec2.fromRaw(raw);
    }

    pub fn getMoveDelta() ?math.Vec2 {
        var raw: c.orxVECTOR = undefined;
        if (c.orxMouse_GetMoveDelta(&raw) == null) return null;
        return math.Vec2.fromRaw(raw);
    }

    pub fn getWheelDelta() f32 {
        return c.orxMouse_GetWheelDelta();
    }

    pub fn isButtonPressed(button: Button) bool {
        return rt.toBool(c.orxMouse_IsButtonPressed(@backingInt(button)));
    }

    pub fn showCursor(show: bool) rt.Error!void {
        try rt.checkStatus(c.orxMouse_ShowCursor(rt.fromBool(show)));
    }
};
