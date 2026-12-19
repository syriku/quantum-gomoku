const c = @import("orx_raw");
const rt = @import("runtime.zig");
const math = @import("math.zig");

//----------------------------------------------------------------------------------------------------------------------
const Error = rt.Error;
const Vec2 = math.Vec2;
const Vec3 = math.Vec3;
const Aabb = math.Aabb;

//======================================================================================================================
// Viewports and cameras
//======================================================================================================================
pub const Viewport = struct {
    raw: *c.orxVIEWPORT,

    pub fn createFromConfig(section: [:0]const u8) Error!Viewport {
        return .{ .raw = c.orxViewport_CreateFromConfig(section.ptr) orelse return error.OrxFailure };
    }

    pub fn delete(self: Viewport) Error!void {
        try rt.checkStatus(c.orxViewport_Delete(self.raw));
    }

    /// Borrows the viewport's current camera.
    pub fn getCamera(self: Viewport) ?Camera {
        return .{ .raw = c.orxViewport_GetCamera(self.raw) orelse return null };
    }

    pub fn getSize(self: Viewport) Vec2 {
        var size: Vec2 = undefined;
        c.orxViewport_GetSize(self.raw, &size.x, &size.y);
        return size;
    }

    pub fn getPosition(self: Viewport) Vec2 {
        var position: Vec2 = undefined;
        c.orxViewport_GetPosition(self.raw, &position.x, &position.y);
        return position;
    }

    pub fn getBox(self: Viewport) Aabb {
        var box: c.orxAABOX = undefined;
        _ = c.orxViewport_GetBox(self.raw, &box);
        return Aabb.fromRaw(box);
    }

    pub fn enable(self: Viewport, enabled: bool) void {
        c.orxViewport_Enable(self.raw, rt.fromBool(enabled));
    }

    pub fn isEnabled(self: Viewport) bool {
        return rt.toBool(c.orxViewport_IsEnabled(self.raw));
    }
};

//----------------------------------------------------------------------------------------------------------------------
pub const Camera = struct {
    raw: *c.orxCAMERA,

    pub fn getPosition(self: Camera) Vec3 {
        var position: c.orxVECTOR = undefined;
        _ = c.orxCamera_GetPosition(self.raw, &position);
        return Vec3.fromRaw(position);
    }

    pub fn setPosition(self: Camera, position: Vec3) Error!void {
        try rt.checkStatus(c.orxCamera_SetPosition(self.raw, &position.toRaw()));
    }

    /// Bounds in camera space, before zoom.
    pub fn getFrustum(self: Camera) Aabb {
        var frustum: c.orxAABOX = undefined;
        _ = c.orxCamera_GetFrustum(self.raw, &frustum);
        return Aabb.fromRaw(frustum);
    }

    pub fn setFrustum(self: Camera, width: f32, height: f32, near: f32, far: f32) Error!void {
        if (!(near <= far)) return error.OrxFailure;
        try rt.checkStatus(c.orxCamera_SetFrustum(self.raw, width, height, near, far));
    }

    pub fn getZoom(self: Camera) f32 {
        return c.orxCamera_GetZoom(self.raw);
    }

    pub fn setZoom(self: Camera, zoom: f32) Error!void {
        if (!(zoom > 0)) return error.OrxFailure;
        try rt.checkStatus(c.orxCamera_SetZoom(self.raw, zoom));
    }

    pub fn getRotation(self: Camera) f32 {
        return c.orxCamera_GetRotation(self.raw);
    }

    pub fn setRotation(self: Camera, radians: f32) Error!void {
        try rt.checkStatus(c.orxCamera_SetRotation(self.raw, radians));
    }
};

//======================================================================================================================
// Coordinate conversion
//======================================================================================================================
/// Returns a point on the camera's near plane, or null outside the rendered area.
/// Pass null to let Orx choose the last enabled viewport containing the point.
pub fn screenToWorld(screen: Vec2, viewport: ?Viewport) ?Vec3 {
    const raw = if (viewport) |v| v.raw else null;
    var world: c.orxVECTOR = undefined;
    if (c.orxRender_GetWorldPosition(&screen.toRaw(), raw, &world) == null) return null;
    return Vec3.fromRaw(world);
}

//----------------------------------------------------------------------------------------------------------------------
/// Project into pixels, which may be off-screen. A null viewport selects the last enabled one with a camera.
pub fn worldToScreen(world: Vec3, viewport: ?Viewport) ?Vec2 {
    const raw = if (viewport) |v| v.raw else null;
    var screen: c.orxVECTOR = undefined;
    if (c.orxRender_GetScreenPosition(&world.toRaw(), raw, &screen) == null) return null;
    return Vec2.fromRaw(screen);
}
