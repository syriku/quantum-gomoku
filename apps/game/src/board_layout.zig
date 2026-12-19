//! Geometry in camera space, independent of the window size and the Orx runtime.
const std = @import("std");
const rules = @import("rules");
const orx = @import("orx");

//----------------------------------------------------------------------------------------------------------------------
const Vec2 = orx.Vec2;
const Coord = rules.Coord;

//======================================================================================================================
// The grid in resources/manifest.json, scaled uniformly with its frame
//======================================================================================================================
pub const grid_size = 13;
pub const center: Vec2 = .{ .x = -290, .y = 16 };
pub const size = 910.0;
pub const scale = size / 1024.0;
pub const pitch = 72 * scale;
pub const snap_radius = pitch * 0.48;
const inset = size / 2 - 80 * scale;
const origin = center.sub(.{ .x = inset, .y = inset });

//----------------------------------------------------------------------------------------------------------------------
pub fn world(coord: Coord) Vec2 {
    const index: Vec2 = .{ .x = @floatFromInt(coord.x), .y = @floatFromInt(coord.y) };
    return origin.add(index.scale(pitch));
}

//----------------------------------------------------------------------------------------------------------------------
/// Reveal clicks can land anywhere on the board, including the wood outside the grid.
pub fn contains(point: Vec2) bool {
    const delta = point.sub(center);
    return @abs(delta.x) <= size / 2 and @abs(delta.y) <= size / 2;
}

//----------------------------------------------------------------------------------------------------------------------
pub fn pick(point: Vec2) ?Coord {
    if (!contains(point)) return null;
    const offset = point.sub(origin);
    const x = @round(offset.x / pitch);
    const y = @round(offset.y / pitch);
    if (x < 0 or y < 0 or x >= grid_size or y >= grid_size) return null;
    const coord: Coord = .{ .x = @intFromFloat(x), .y = @intFromFloat(y) };
    return if (world(coord).distance(point) <= snap_radius) coord else null;
}

//======================================================================================================================
// Winning lines
//======================================================================================================================
pub const Beam = struct {
    center: Vec2,
    length: f32,
    radians: f32,
};

//----------------------------------------------------------------------------------------------------------------------
pub fn beam(line: rules.WinningLine) Beam {
    const start = world(line.start);
    const end = world(line.end);
    const delta = end.sub(start);
    return .{
        .center = start.lerp(end, 0.5),
        .length = delta.length(),
        .radians = std.math.atan2(delta.y, delta.x),
    };
}

//======================================================================================================================
// Tests
//======================================================================================================================
test "all intersections match the scaled source pixels and round trip" {
    try std.testing.expectEqual(center, world(.{ .x = 6, .y = 6 }));
    for (0..grid_size) |y| {
        for (0..grid_size) |x| {
            const coord: Coord = .{ .x = @intCast(x), .y = @intCast(y) };
            const px: f32 = @floatFromInt(80 + x * 72);
            const py: f32 = @floatFromInt(80 + y * 72);
            const point: Vec2 = .{ .x = -745 + px * 910 / 1024, .y = -439 + py * 910 / 1024 };
            try std.testing.expectEqual(point, world(coord));
            try std.testing.expectEqual(coord, pick(point).?);
        }
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "radial snapping covers the outer intersections but excludes gaps, border and invalid points" {
    const top_left: Coord = .{ .x = 0, .y = 0 };
    const bottom_right: Coord = .{ .x = 12, .y = 12 };
    try std.testing.expectEqual(top_left, pick(world(top_left).sub(.{ .x = snap_radius - 0.1 })).?);
    try std.testing.expectEqual(bottom_right, pick(world(bottom_right).add(.{ .y = snap_radius - 0.1 })).?);
    try std.testing.expect(pick(world(top_left).sub(.{ .x = snap_radius + 0.1 })) == null);
    try std.testing.expect(pick(center.add(.{ .x = pitch / 2.0 })) == null);
    try std.testing.expect(pick(center.add(.{ .x = 25, .y = 25 })) == null);
    try std.testing.expect(contains(.{ .x = -745, .y = -439 }));
    try std.testing.expect(pick(.{ .x = -745, .y = -439 }) == null);
    try std.testing.expect(!contains(.{ .x = 166, .y = 471 }));
    try std.testing.expect(pick(.{ .x = std.math.nan(f32) }) == null);
}

//----------------------------------------------------------------------------------------------------------------------
test "horizontal, vertical and both diagonal beams span the complete maximal line" {
    const Case = struct { start: Coord, end: Coord, radians: f32, length: f32 };
    const span = 12 * pitch;
    const diagonal = span * @sqrt(2.0);
    const tl: Coord = .{ .x = 0, .y = 0 };
    const tr: Coord = .{ .x = 12, .y = 0 };
    const br: Coord = .{ .x = 12, .y = 12 };
    const bl: Coord = .{ .x = 0, .y = 12 };
    for ([_]Case{
        .{ .start = tl, .end = tr, .radians = 0, .length = span },
        .{ .start = tr, .end = br, .radians = std.math.pi / 2.0, .length = span },
        .{ .start = tl, .end = br, .radians = std.math.pi / 4.0, .length = diagonal },
        .{ .start = tr, .end = bl, .radians = 3 * std.math.pi / 4.0, .length = diagonal },
    }) |case| {
        const line: rules.WinningLine = .{ .start = case.start, .end = case.end, .len = 13, .color = .black };
        const result = beam(line);
        try std.testing.expectEqual(world(line.coordAt(6)), result.center);
        try std.testing.expectApproxEqAbs(case.length, result.length, 0.001);
        try std.testing.expectApproxEqAbs(case.radians, result.radians, 0.00001);
    }

    // An even run must be centered between two intersections.
    const six = beam(.{
        .start = .{ .x = 1, .y = 4 },
        .end = .{ .x = 6, .y = 4 },
        .len = 6,
        .color = .white,
    });
    try std.testing.expectEqual(world(.{ .x = 3, .y = 4 }).add(.{ .x = pitch * 0.5 }), six.center);
    try std.testing.expectEqual(5 * pitch, six.length);
}
