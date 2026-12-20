//! Persistent board objects. Only the cursor preview changes between committed turns and observations.
const std = @import("std");
const orx = @import("orx");
const rules = @import("rules");
const Session = @import("session.zig").Session;
const layout = @import("board_layout.zig");

//----------------------------------------------------------------------------------------------------------------------
const c = orx.c;
const Object = orx.Object;
const Color = orx.Color;
const side = layout.grid_size;

//======================================================================================================================
// Shared graphics
//======================================================================================================================
const Sprite = enum {
    stone_prob_black_90,
    stone_prob_black_70,
    stone_prob_white_90,
    stone_prob_white_70,
    stone_solid_black,
    stone_solid_white,
    win_highlight_black,
    win_highlight_white,

    fn probability(player: rules.Player, tier: rules.Tier) Sprite {
        return switch (player) {
            .black => if (tier == .high) .stone_prob_black_90 else .stone_prob_black_70,
            .white => if (tier == .high) .stone_prob_white_90 else .stone_prob_white_70,
        };
    }

    fn solid(player: rules.Player) Sprite {
        return if (player == .black) .stone_solid_black else .stone_solid_white;
    }

    fn ring(player: rules.Player) Sprite {
        return if (player == .black) .win_highlight_black else .win_highlight_white;
    }
};

//----------------------------------------------------------------------------------------------------------------------
pub fn probabilityGraphic(player: rules.Player, tier: rules.Tier) [:0]const u8 {
    return @tagName(Sprite.probability(player, tier));
}

//----------------------------------------------------------------------------------------------------------------------
const Graphics = struct {
    // Orx stores tint on the graphic. A preview must never recolor the corresponding placed stones.
    face: ?*c.orxGRAPHIC = null,
    preview: ?*c.orxGRAPHIC = null,

    fn load(self: *Graphics, sprite: Sprite) !void {
        const section = @tagName(sprite);
        self.face = c.orxGraphic_CreateFromConfig(section.ptr) orelse return error.OrxFailure;
        if (std.mem.startsWith(u8, section, "stone_prob_")) {
            self.preview = c.orxGraphic_CreateFromConfig(section.ptr) orelse return error.OrxFailure;
        }
    }

    fn release(self: Graphics) void {
        if (self.face) |graphic| _ = c.orxGraphic_Delete(graphic);
        if (self.preview) |graphic| _ = c.orxGraphic_Delete(graphic);
    }
};

//======================================================================================================================
// Object pool
//======================================================================================================================
fn create(owner: Object, section: [:0]const u8) !Object {
    const object = try Object.createFromConfig(section);
    object.setOwner(owner);
    return object;
}

//----------------------------------------------------------------------------------------------------------------------
/// The template sets the depth. Movement on the board only changes X and Y.
fn moveTo(object: Object, point: orx.Vec2) !void {
    const position = object.getPosition() orelse return error.OrxFailure;
    try object.setPosition(point.xyz(position.z));
}

//----------------------------------------------------------------------------------------------------------------------
const Cell = struct {
    stone: Object,
    shadow: Object,
    ring: Object,

    fn init(board: Object, coord: rules.Coord) !Cell {
        const point = layout.world(coord);
        const cell: Cell = .{
            .stone = try create(board, "Stone"),
            .shadow = try create(board, "Shadow"),
            .ring = try create(board, "WinRing"),
        };
        try moveTo(cell.stone, point);
        try moveTo(cell.shadow, point);
        try moveTo(cell.ring, point);
        return cell;
    }
};

//----------------------------------------------------------------------------------------------------------------------
const Position = struct {
    match_id: u32,
    turn: u16,
    snapshot: ?u8,
};

//----------------------------------------------------------------------------------------------------------------------
const Preview = struct {
    coord: rules.Coord,
    sprite: Sprite,
    armed: bool,

    fn at(session: *const Session, mouse: ?orx.Vec2, tier: rules.Tier, armed: bool) ?Preview {
        if (!session.canSubmitMove()) return null;
        const coord = layout.pick(mouse orelse return null) orelse return null;
        if (!session.match.canPlaceAt(coord)) return null;
        return .{
            .coord = coord,
            .sprite = .probability(session.match.current_player, tier),
            .armed = armed,
        };
    }
};

//======================================================================================================================
// Scene synchronization
//======================================================================================================================
pub const BoardView = struct {
    // A winning run consumes at least five disjoint cells in its direction.
    const max_lines = 4 * (side * side / rules.win_length);

    desk: Object,
    board: Object,
    veil: Object,
    marker: Object,
    reticle: Object,
    armed_glow: Object,
    ghost: Object,
    cells: [side][side]Cell = undefined,
    beams: [max_lines]Object = undefined,
    graphics: std.EnumArray(Sprite, Graphics) = .initFill(.{}),
    position: ?Position = null,
    preview: ?Preview = null,

    pub fn init() !BoardView {
        const desk = try Object.createFromConfig("Desk");
        errdefer desk.delete() catch {};
        const board = try create(desk, "Board");
        var self: BoardView = .{
            .desk = desk,
            .board = board,
            .veil = try create(board, "CollapseVeil"),
            .marker = try create(board, "LastMove"),
            .reticle = try create(board, "Reticle"),
            .armed_glow = try create(board, "ArmedGlow"),
            .ghost = try create(board, "Ghost"),
        };
        errdefer for (self.graphics.values) |graphics| graphics.release();
        for (std.meta.tags(Sprite)) |sprite| try self.graphics.getPtr(sprite).load(sprite);
        for (&self.cells, 0..) |*row, y| {
            for (row, 0..) |*cell, x| cell.* = try Cell.init(board, .{ .x = @intCast(x), .y = @intCast(y) });
        }
        for (&self.beams) |*object| object.* = try create(board, "WinBeam");
        board.enableRecursive(false);
        return self;
    }

    pub fn deinit(self: *BoardView) void {
        // Deleting the desk recursively unlinks all pooled objects before we drop the graphic references.
        self.desk.delete() catch {};
        for (self.graphics.values) |graphics| graphics.release();
    }

    pub fn sync(
        self: *BoardView,
        session: *const Session,
        mouse: ?orx.Vec2,
        tier: rules.Tier,
        observe_armed: bool,
    ) !void {
        switch (session.state) {
            .playing, .revealing, .finished => {},
            else => {
                if (self.position != null) self.board.enableRecursive(false);
                self.position = null;
                self.preview = null;
                return;
            },
        }
        if (session.match.config.board_size != side) return error.UnsupportedBoardSize;
        const observation = session.observation();
        const next: Position = .{
            .match_id = session.match_id,
            .turn = session.turn_seq,
            .snapshot = if (observation != null) session.reveal.snapshot_index else null,
        };
        if (self.position == null or !std.meta.eql(self.position.?, next)) {
            const placed = self.position == null or self.position.?.match_id != next.match_id or
                self.position.?.turn != next.turn;
            try self.updateBoard(&session.match, observation, placed);
            self.position = next;
        }

        const preview = Preview.at(session, mouse, tier, observe_armed);
        if (!std.meta.eql(self.preview, preview)) try self.updatePreview(preview);
    }

    fn updateBoard(
        self: *BoardView,
        match: *const rules.Match,
        observation: ?*const rules.Observation,
        placed: bool,
    ) !void {
        try self.board.enable(true);
        for (&self.cells, 0..) |*row, y| {
            for (row, 0..) |cell, x| {
                const piece = match.board[y][x];
                try cell.stone.enable(piece != null);
                try cell.shadow.enable(piece != null);
                try cell.ring.enable(false);
                if (piece) |p| {
                    const sprite = if (observation) |obs|
                        Sprite.solid(obs.colors[y][x].?)
                    else
                        Sprite.probability(p.player, p.tier);
                    try cell.stone.setGraphic(self.graphics.get(sprite).face.?);
                } else if (cell.stone.hasFX()) {
                    try cell.stone.removeAllFX();
                }
            }
        }
        try self.marker.enable(match.last_move != null);
        if (match.last_move) |last| {
            const coord = last.move.coord;
            try moveTo(self.marker, layout.world(coord));
            if (placed) try self.cells[coord.y][coord.x].stone.addFX("PlacementPop");
        }

        if (self.veil.hasFX()) try self.veil.removeAllFX();
        try self.veil.enable(observation != null);
        if (observation != null) try self.veil.addFX("CollapseFlash");
        const lines: []const rules.WinningLine = if (observation) |obs| obs.winningLines() else &.{};
        for (lines, 0..) |line, i| try self.showLine(self.beams[i], line);
        for (self.beams[lines.len..]) |object| try object.enable(false);
    }

    fn showLine(self: *BoardView, object: Object, line: rules.WinningLine) !void {
        const beam = layout.beam(line);
        try moveTo(object, beam.center);
        try object.setRotation(beam.radians);
        try object.setScale(.{ .x = beam.length / 256, .y = 0.7, .z = 1 });
        const cyan = Color.rgba8(108, 229, 245, 255);
        const amber = Color.rgba8(245, 158, 108, 255);
        try object.setColor(if (line.color == .black) cyan else amber);
        try object.enable(true);
        if (!object.hasFX()) try object.addFX("WinPulse");

        const graphic = self.graphics.get(.ring(line.color)).face.?;
        for (0..line.len) |i| {
            const coord = line.coordAt(@intCast(i));
            const ring = self.cells[coord.y][coord.x].ring;
            try ring.setGraphic(graphic);
            try ring.enable(true);
        }
    }

    fn updatePreview(self: *BoardView, preview: ?Preview) !void {
        if (preview) |p| {
            const point = layout.world(p.coord);
            try moveTo(self.reticle, point);
            try moveTo(self.ghost, point);
            try self.ghost.setGraphic(self.graphics.get(p.sprite).preview.?);
            const gold = Color.rgba8(246, 210, 139, 170);
            try self.ghost.setColor(if (p.armed) gold else .{ .a = 0.58 });
            if (p.armed) try moveTo(self.armed_glow, point);
            try self.reticle.setColor(if (p.armed) .rgba8(255, 83, 54, 255) else .{});
        }
        try self.armed_glow.enable(preview != null and preview.?.armed);
        try self.ghost.enable(preview != null);
        try self.reticle.enable(preview != null);
        self.preview = preview;
    }
};

//======================================================================================================================
// Tests
//======================================================================================================================
test "preview follows ownership, vacancies and reveal state" {
    defer rules.deinit();
    var session: Session = .{};
    try session.startLocal(.default, 19);
    defer session.leave();
    const preview = Preview.at(&session, layout.center, .high, true).?;
    try std.testing.expectEqual(Sprite.stone_prob_black_90, preview.sprite);
    try std.testing.expect(preview.armed);
    try session.submitMove(.{ .coord = preview.coord, .tier = .high, .observe = preview.armed });

    const empty = layout.world(.{ .x = 8, .y = 6 });
    try std.testing.expect(Preview.at(&session, empty, .low, false) == null);
    session.requestSkipReveal();
    try std.testing.expect(Preview.at(&session, layout.center, .low, false) == null);
    try std.testing.expectEqual(Sprite.stone_prob_white_70, Preview.at(&session, empty, .low, false).?.sprite);
    session.pending_move = true;
    try std.testing.expect(Preview.at(&session, empty, .low, false) == null);
}
