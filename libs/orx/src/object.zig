const std = @import("std");
const c = @import("orx_raw");
const rt = @import("runtime.zig");
const math = @import("math.zig");
const Sound = @import("sound.zig").Sound;

//----------------------------------------------------------------------------------------------------------------------
const Error = rt.Error;
const Vec3 = math.Vec3;
const Color = math.Color;

//======================================================================================================================
// Scene objects
//======================================================================================================================
/// Copies refer to the same object. Handles from picking and hierarchy queries are borrowed.
pub const Object = struct {
    raw: *c.orxOBJECT,

    pub fn createFromConfig(section: [:0]const u8) Error!Object {
        return .{ .raw = c.orxObject_CreateFromConfig(section.ptr) orelse return error.OrxFailure };
    }

    /// During event dispatch, use setLifeTime(0) to schedule deletion instead.
    pub fn delete(self: Object) Error!void {
        if (rt.toBool(c.orxEvent_IsSending())) return error.OrxFailure;
        try rt.checkStatus(c.orxObject_Delete(self.raw));
    }

    /// Zero schedules deletion and a negative value disables the lifetime limit.
    pub fn setLifeTime(self: Object, seconds: f32) Error!void {
        try rt.checkStatus(c.orxObject_SetLifeTime(self.raw, seconds));
    }

    pub fn getLifeTime(self: Object) f32 {
        return c.orxObject_GetLifeTime(self.raw);
    }

    pub fn enable(self: Object, enabled: bool) Error!void {
        try rt.checkStatus(c.orxObject_Enable(self.raw, rt.fromBool(enabled)));
    }

    pub fn enableRecursive(self: Object, enabled: bool) void {
        c.orxObject_EnableRecursive(self.raw, rt.fromBool(enabled));
    }

    pub fn isEnabled(self: Object) bool {
        return rt.toBool(c.orxObject_IsEnabled(self.raw));
    }

    pub fn pause(self: Object, paused: bool) Error!void {
        try rt.checkStatus(c.orxObject_Pause(self.raw, rt.fromBool(paused)));
    }

    pub fn pauseRecursive(self: Object, paused: bool) void {
        c.orxObject_PauseRecursive(self.raw, rt.fromBool(paused));
    }

    pub fn isPaused(self: Object) bool {
        return rt.toBool(c.orxObject_IsPaused(self.raw));
    }

    pub fn setPosition(self: Object, position: Vec3) Error!void {
        try rt.checkStatus(c.orxObject_SetPosition(self.raw, &position.toRaw()));
    }

    pub fn getPosition(self: Object) ?Vec3 {
        return self.readVector(c.orxObject_GetPosition);
    }

    pub fn setWorldPosition(self: Object, position: Vec3) Error!void {
        try rt.checkStatus(c.orxObject_SetWorldPosition(self.raw, &position.toRaw()));
    }

    pub fn getWorldPosition(self: Object) ?Vec3 {
        return self.readVector(c.orxObject_GetWorldPosition);
    }

    pub fn setRotation(self: Object, radians: f32) Error!void {
        try rt.checkStatus(c.orxObject_SetRotation(self.raw, radians));
    }

    pub fn getRotation(self: Object) f32 {
        return c.orxObject_GetRotation(self.raw);
    }

    pub fn setScale(self: Object, scale: Vec3) Error!void {
        try rt.checkStatus(c.orxObject_SetScale(self.raw, &scale.toRaw()));
    }

    pub fn getScale(self: Object) ?Vec3 {
        return self.readVector(c.orxObject_GetScale);
    }

    pub fn setSize(self: Object, size: Vec3) Error!void {
        try rt.checkStatus(c.orxObject_SetSize(self.raw, &size.toRaw()));
    }

    pub fn getSize(self: Object) ?Vec3 {
        return self.readVector(c.orxObject_GetSize);
    }

    pub fn setPivot(self: Object, pivot: Vec3) Error!void {
        try rt.checkStatus(c.orxObject_SetPivot(self.raw, &pivot.toRaw()));
    }

    pub fn getPivot(self: Object) ?Vec3 {
        return self.readVector(c.orxObject_GetPivot);
    }

    fn readVector(self: Object, comptime getter: @TypeOf(c.orxObject_GetPosition)) ?Vec3 {
        var result: c.orxVECTOR = undefined;
        if (getter(self.raw, &result) == null) return null;
        return Vec3.fromRaw(result);
    }

    pub fn setColor(self: Object, color: Color) Error!void {
        try rt.checkStatus(c.orxObject_SetColor(self.raw, &color.toRaw()));
    }

    pub fn getColor(self: Object) ?Color {
        var color: c.orxCOLOR = undefined;
        if (c.orxObject_GetColor(self.raw, &color) == null) return null;
        return Color.fromRaw(color);
    }

    pub fn clearColor(self: Object) Error!void {
        try rt.checkStatus(c.orxObject_SetColor(self.raw, null));
    }

    /// Changes normalized RGB channels while preserving alpha.
    pub fn setRgb(self: Object, rgb: Vec3) Error!void {
        try rt.checkStatus(c.orxObject_SetRGB(self.raw, &rgb.toRaw()));
    }

    pub fn setAlpha(self: Object, alpha: f32) Error!void {
        try rt.checkStatus(c.orxObject_SetAlpha(self.raw, alpha));
    }

    pub fn getAlpha(self: Object) f32 {
        return c.orxObject_GetAlpha(self.raw);
    }

    /// Links a caller-owned graphic. Unlink it with null before releasing the caller's reference.
    pub fn setGraphic(self: Object, graphic: ?*c.orxGRAPHIC) Error!void {
        const next = graphic orelse {
            c.orxObject_UnlinkStructure(self.raw, c.orxSTRUCTURE_ID_GRAPHIC);
            return;
        };
        const structure: *c.orxSTRUCTURE = @ptrCast(@alignCast(next));
        // Linking first unlinks the current graphic, which can destroy one created by config.
        if (c._orxObject_GetStructure(self.raw, c.orxSTRUCTURE_ID_GRAPHIC) == structure) return;
        try rt.checkStatus(c.orxObject_LinkStructure(self.raw, structure));
    }

    pub fn setCurrentAnim(self: Object, name: ?[:0]const u8) Error!void {
        try rt.checkStatus(c.orxObject_SetCurrentAnim(self.raw, if (name) |anim| anim.ptr else null));
    }

    /// Follow the animation link graph toward the named target. Pass null to clear it.
    pub fn setTargetAnim(self: Object, name: ?[:0]const u8) Error!void {
        try rt.checkStatus(c.orxObject_SetTargetAnim(self.raw, if (name) |anim| anim.ptr else null));
    }

    pub fn setTextString(self: Object, text: [:0]const u8) Error!void {
        try rt.checkStatus(c.orxObject_SetTextString(self.raw, text.ptr));
    }

    pub fn getTextString(self: Object) [:0]const u8 {
        return rt.string(c.orxObject_GetTextString(self.raw));
    }

    pub fn addFX(self: Object, section: [:0]const u8) Error!void {
        try rt.checkStatus(c.orxObject_AddFX(self.raw, section.ptr));
    }

    pub fn addUniqueFX(self: Object, section: [:0]const u8) Error!void {
        try rt.checkStatus(c.orxObject_AddUniqueFX(self.raw, section.ptr));
    }

    pub fn removeFX(self: Object, section: [:0]const u8) Error!void {
        try rt.checkStatus(c.orxObject_RemoveFX(self.raw, section.ptr));
    }

    pub fn removeAllFX(self: Object) Error!void {
        try rt.checkStatus(c.orxObject_RemoveAllFXs(self.raw));
    }

    /// True when any effects are attached, including delayed effects.
    pub fn hasFX(self: Object) bool {
        const effects = c._orxObject_GetStructure(self.raw, c.orxSTRUCTURE_ID_FXPOINTER);
        return effects != null and c.orxFXPointer_GetCount(@ptrCast(effects)) != 0;
    }

    pub fn getName(self: Object) [:0]const u8 {
        return rt.string(c.orxObject_GetName(self.raw));
    }

    pub fn getGuid(self: Object) u64 {
        return c.orxStructure_GetGUID(self.raw);
    }

    pub fn getGroupName(self: Object) [:0]const u8 {
        return rt.string(c.orxString_GetFromID(c.orxObject_GetGroupID(self.raw)));
    }

    pub fn setGroupName(self: Object, group: [:0]const u8) Error!void {
        try rt.checkStatus(c.orxObject_SetGroupID(self.raw, c.orxString_GetID(group.ptr)));
    }

    /// Parenting determines the transform hierarchy.
    pub fn setParent(self: Object, parent: ?Object) Error!void {
        try rt.checkStatus(c.orxObject_SetParent(self.raw, if (parent) |p| p.raw else null));
    }

    /// Returns null for non-object parents, such as cameras.
    pub fn getParent(self: Object) ?Object {
        return fromStructure(c.orxObject_GetParent(self.raw));
    }

    /// Ownership determines lifetime and recursive operations.
    pub fn setOwner(self: Object, owner: ?Object) void {
        c.orxObject_SetOwner(self.raw, if (owner) |o| o.raw else null);
    }

    /// Returns null for non-object owners, such as spawners.
    pub fn getOwner(self: Object) ?Object {
        return fromStructure(c.orxObject_GetOwner(self.raw));
    }

    fn fromStructure(raw: ?*c.orxSTRUCTURE) ?Object {
        const structure = raw orelse return null;
        if (c.orxStructure_GetID(structure) != c.orxSTRUCTURE_ID_OBJECT) return null;
        return .{ .raw = @ptrCast(structure) };
    }

    pub fn getOwnedChild(self: Object) ?Object {
        return .{ .raw = c.orxObject_GetOwnedChild(self.raw) orelse return null };
    }

    pub fn getOwnedSibling(self: Object) ?Object {
        // Orx asserts that the object has an object owner.
        if (self.getOwner() == null) return null;
        return .{ .raw = c.orxObject_GetOwnedSibling(self.raw) orelse return null };
    }

    /// Resolve an Orx ownership path such as "Panel.Button[1]". Orx 1.17 copies it into a 256-byte buffer.
    pub fn findOwnedChild(self: Object, path: [:0]const u8) ?Object {
        if (path.len == 0 or path[0] == 0 or path.len >= 256) return null;
        return .{ .raw = c.orxObject_FindOwnedChild(self.raw, path.ptr) orelse return null };
    }

    /// Iterate direct children in ownership order. Keep the owner and pending children alive during iteration.
    pub fn ownedChildren(self: Object) ChildIterator {
        return .{ .pending = self.getOwnedChild() };
    }

    pub const ChildIterator = struct {
        pending: ?Object,

        pub fn next(self: *ChildIterator) ?Object {
            const child = self.pending orelse return null;
            self.pending = child.getOwnedSibling();
            return child;
        }
    };

    /// Store a borrowed pointer. Keep it alive until replaced, cleared with null, or the object dies.
    pub fn setUserData(self: Object, data: ?*anyopaque) void {
        c.orxObject_SetUserData(self.raw, data);
    }

    /// T must match the pointee type passed to setUserData.
    pub fn getUserData(self: Object, comptime T: type) ?*T {
        return rt.context(T, c.orxObject_GetUserData(self.raw));
    }

    pub fn addSound(self: Object, section: [:0]const u8) Error!void {
        try rt.checkStatus(c.orxObject_AddSound(self.raw, section.ptr));
    }

    pub fn removeSound(self: Object, section: [:0]const u8) Error!void {
        try rt.checkStatus(c.orxObject_RemoveSound(self.raw, section.ptr));
    }

    pub fn getLastAddedSound(self: Object) ?Sound {
        return .{ .raw = c.orxObject_GetLastAddedSound(self.raw) orelse return null };
    }

    /// Pick the nearest enabled object at or behind the given depth. A null group includes all groups.
    pub fn pick(world: Vec3, group: ?[:0]const u8) ?Object {
        const id = if (group) |name| c.orxString_Hash(name.ptr) else c.orxSTRINGID_UNDEFINED;
        return .{ .raw = c.orxObject_Pick(&world.toRaw(), id) orelse return null };
    }
};

//======================================================================================================================
// Tests
//======================================================================================================================
test "object handles distinguish objects from other Orx structures" {
    var header: c.orxSTRUCTURE = undefined;
    header.u64GUID = c.orxSTRUCTURE_ID_CAMERA;
    try std.testing.expect(Object.fromStructure(null) == null);
    try std.testing.expect(Object.fromStructure(&header) == null);
    header.u64GUID = c.orxSTRUCTURE_ID_OBJECT;
    const object = Object.fromStructure(&header).?;
    try std.testing.expectEqual(header.u64GUID, object.getGuid());
}
