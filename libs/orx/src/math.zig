const std = @import("std");
const c = @import("orx_raw");

//----------------------------------------------------------------------------------------------------------------------
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

//======================================================================================================================
// Vectors
//======================================================================================================================
pub const Vec2 = struct {
    x: f32 = 0,
    y: f32 = 0,

    pub fn xyz(self: Vec2, z: f32) Vec3 {
        return .{ .x = self.x, .y = self.y, .z = z };
    }

    pub fn toRaw(self: Vec2) c.orxVECTOR {
        return self.xyz(0).toRaw();
    }

    pub fn fromRaw(raw: c.orxVECTOR) Vec2 {
        return Vec3.fromRaw(raw).xy();
    }

    pub fn add(self: Vec2, other: Vec2) Vec2 {
        return .{ .x = self.x + other.x, .y = self.y + other.y };
    }

    pub fn sub(self: Vec2, other: Vec2) Vec2 {
        return .{ .x = self.x - other.x, .y = self.y - other.y };
    }

    pub fn scale(self: Vec2, factor: f32) Vec2 {
        return .{ .x = self.x * factor, .y = self.y * factor };
    }

    pub fn lerp(self: Vec2, other: Vec2, t: f32) Vec2 {
        return self.scale(1 - t).add(other.scale(t));
    }

    pub fn dot(self: Vec2, other: Vec2) f32 {
        return self.x * other.x + self.y * other.y;
    }

    pub fn length(self: Vec2) f32 {
        return @sqrt(self.dot(self));
    }

    pub fn distance(self: Vec2, other: Vec2) f32 {
        return self.sub(other).length();
    }
};

//----------------------------------------------------------------------------------------------------------------------
pub const Vec3 = struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,

    pub fn xy(self: Vec3) Vec2 {
        return .{ .x = self.x, .y = self.y };
    }

    pub fn toRaw(self: Vec3) c.orxVECTOR {
        return .{
            .unnamed_0 = .{ .fX = self.x },
            .unnamed_1 = .{ .fY = self.y },
            .unnamed_2 = .{ .fZ = self.z },
        };
    }

    pub fn fromRaw(raw: c.orxVECTOR) Vec3 {
        return .{ .x = raw.unnamed_0.fX, .y = raw.unnamed_1.fY, .z = raw.unnamed_2.fZ };
    }

    pub fn add(self: Vec3, other: Vec3) Vec3 {
        return .{ .x = self.x + other.x, .y = self.y + other.y, .z = self.z + other.z };
    }

    pub fn sub(self: Vec3, other: Vec3) Vec3 {
        return .{ .x = self.x - other.x, .y = self.y - other.y, .z = self.z - other.z };
    }

    pub fn scale(self: Vec3, factor: f32) Vec3 {
        return .{ .x = self.x * factor, .y = self.y * factor, .z = self.z * factor };
    }

    pub fn lerp(self: Vec3, other: Vec3, t: f32) Vec3 {
        return self.scale(1 - t).add(other.scale(t));
    }

    pub fn dot(self: Vec3, other: Vec3) f32 {
        return self.x * other.x + self.y * other.y + self.z * other.z;
    }

    pub fn length(self: Vec3) f32 {
        return @sqrt(self.dot(self));
    }
};

//======================================================================================================================
// Color and bounds
//======================================================================================================================
/// Orx uses normalized, non-premultiplied channels. The default is opaque white.
pub const Color = struct {
    r: f32 = 1,
    g: f32 = 1,
    b: f32 = 1,
    a: f32 = 1,

    pub fn rgb(r: f32, g: f32, b: f32) Color {
        return rgba(r, g, b, 1);
    }

    pub fn rgba(r: f32, g: f32, b: f32, a: f32) Color {
        return .{ .r = r, .g = g, .b = b, .a = a };
    }

    pub fn rgba8(r: u8, g: u8, b: u8, a: u8) Color {
        return rgba(channel(r), channel(g), channel(b), channel(a));
    }

    fn channel(value: u8) f32 {
        return @as(f32, @floatFromInt(value)) / 255.0;
    }

    pub fn withAlpha(self: Color, alpha: f32) Color {
        return rgba(self.r, self.g, self.b, alpha);
    }

    /// Interpolate all four channels independently without clamping t.
    pub fn lerp(self: Color, other: Color, t: f32) Color {
        const s = 1 - t;
        return rgba(
            s * self.r + t * other.r,
            s * self.g + t * other.g,
            s * self.b + t * other.b,
            s * self.a + t * other.a,
        );
    }

    pub fn toRaw(self: Color) c.orxCOLOR {
        const channels: Vec3 = .{ .x = self.r, .y = self.g, .z = self.b };
        return .{ .unnamed_0 = .{ .vRGB = channels.toRaw() }, .fAlpha = self.a };
    }

    pub fn fromRaw(raw: c.orxCOLOR) Color {
        const channels = Vec3.fromRaw(raw.unnamed_0.vRGB);
        return rgba(channels.x, channels.y, channels.z, raw.fAlpha);
    }
};

//----------------------------------------------------------------------------------------------------------------------
/// Axis-aligned box from the top-left (minimum) to the bottom-right (maximum) corner.
pub const Aabb = struct {
    min: Vec3,
    max: Vec3,

    pub fn toRaw(self: Aabb) c.orxAABOX {
        return .{ .vTL = self.min.toRaw(), .vBR = self.max.toRaw() };
    }

    pub fn fromRaw(raw: c.orxAABOX) Aabb {
        return .{ .min = Vec3.fromRaw(raw.vTL), .max = Vec3.fromRaw(raw.vBR) };
    }

    pub fn size(self: Aabb) Vec3 {
        return self.max.sub(self.min);
    }

    pub fn center(self: Aabb) Vec3 {
        return self.min.add(self.size().scale(0.5));
    }

    pub fn contains2D(self: Aabb, point: Vec2) bool {
        return point.x >= self.min.x and point.x <= self.max.x and
            point.y >= self.min.y and point.y <= self.max.y;
    }
};

//======================================================================================================================
// Tests
//======================================================================================================================
test "vector arithmetic and depth at the Orx boundary" {
    const p: Vec2 = .{ .x = -3, .y = 4 };
    try expectEqual(5, p.length());
    try expectEqual(p.scale(2), p.add(p));
    try expectEqual(p, p.scale(2).sub(p));
    try expectEqual(p.xyz(0), Vec3.fromRaw(p.toRaw()));
    const v = p.xyz(12);
    try expectEqual(p, Vec2.fromRaw(v.toRaw()));
    try expectEqual(v, Vec3.fromRaw(v.toRaw()));
    try expectEqual(13, v.length());
    try expectEqual(12, v.toRaw().unnamed_2.fZ);
}

//----------------------------------------------------------------------------------------------------------------------
test "vector distance and interpolation in two and three dimensions" {
    const start: Vec2 = .{ .x = -2, .y = 5 };
    const end: Vec2 = .{ .x = 1, .y = 1 };
    try expectEqual(0, start.distance(start));
    try expectEqual(5, start.distance(end));
    try expectEqual(start, start.lerp(end, 0));
    try expectEqual(end, start.lerp(end, 1));
    try expectEqual(Vec2{ .x = -0.5, .y = 3 }, start.lerp(end, 0.5));

    const a = start.xyz(-4);
    const b = end.xyz(8);
    try expectEqual(a, a.lerp(b, 0));
    try expectEqual(b, a.lerp(b, 1));
    try expectEqual(Vec3{ .x = -1.25, .y = 4, .z = -1 }, a.lerp(b, 0.25));
}

//----------------------------------------------------------------------------------------------------------------------
test "color channels map to RGB and alpha independently" {
    const color = Color.rgb(1, 0.25, 0).withAlpha(0.5);
    const raw = color.toRaw();
    try expectEqual(0.25, raw.unnamed_0.vRGB.unnamed_1.fG);
    try expectEqual(0.5, raw.fAlpha);
    try expectEqual(color, Color.fromRaw(raw));
    try expectEqual(Color.rgba(0, 1, 0, 1.0 / 3.0), Color.rgba8(0, 255, 0, 85));
}

//----------------------------------------------------------------------------------------------------------------------
test "color interpolation blends RGB and alpha independently" {
    const start = Color.rgba(1, 0, 0.5, 0);
    const end = Color.rgba(0, 1, 0, 1);
    try expectEqual(start, start.lerp(end, 0));
    try expectEqual(end, start.lerp(end, 1));
    try expectEqual(Color.rgba(0.75, 0.25, 0.375, 0.25), start.lerp(end, 0.25));
}

//----------------------------------------------------------------------------------------------------------------------
test "box preserves depth while 2D picking includes both edges" {
    const box: Aabb = .{ .min = .{ .x = -5, .y = -2 }, .max = .{ .x = 3, .y = 8, .z = 6 } };
    try expectEqual(box, Aabb.fromRaw(box.toRaw()));
    try expectEqual(Vec3{ .x = 8, .y = 10, .z = 6 }, box.size());
    try expectEqual(Vec3{ .x = -1, .y = 3, .z = 3 }, box.center());
    try expect(box.contains2D(box.min.xy()));
    try expect(box.contains2D(box.max.xy()));
    try expect(!box.contains2D(.{ .x = 4, .y = 2 }));
}
