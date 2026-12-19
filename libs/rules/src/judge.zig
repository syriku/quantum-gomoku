const std = @import("std");
const types = @import("types.zig");

//----------------------------------------------------------------------------------------------------------------------
const Coord = types.Coord;
const Player = types.Player;
const Outcome = types.Outcome;
const max_board_size = types.max_board_size;
const win_length = types.win_length;

//======================================================================================================================
// Observation snapshots
//======================================================================================================================
pub const ObservationKind = enum { active, endgame_auto };

//----------------------------------------------------------------------------------------------------------------------
/// Horizontal lines run left to right. All other lines run top to bottom.
pub const WinningLine = struct {
    color: Player,
    start: Coord,
    end: Coord,
    len: u8,

    pub fn coordAt(self: WinningLine, i: u8) Coord {
        std.debug.assert(i < self.len);
        var point = self.start;
        if (self.start.x < self.end.x) point.x += i;
        if (self.start.x > self.end.x) point.x -= i;
        if (self.start.y < self.end.y) point.y += i;
        return point;
    }

    pub fn contains(self: WinningLine, coord: Coord) bool {
        const i = if (self.start.y == self.end.y) coord.x -| self.start.x else coord.y -| self.start.y;
        return i < self.len and std.meta.eql(self.coordAt(i), coord);
    }
};

//----------------------------------------------------------------------------------------------------------------------
/// Owns the collapsed colors and every maximal line, including those of the losing color.
pub const Observation = struct {
    kind: ObservationKind,
    trigger_player: Player,
    board_size: u8,
    outcome: ?Outcome = null,
    colors: [max_board_size][max_board_size]?Player = @splat(@splat(null)),
    lines: [max_lines]WinningLine = undefined,
    line_count: u16 = 0,

    // In each direction the runs are disjoint and each winning run uses at least five cells.
    const max_lines = directions.len * (max_board_size * max_board_size / win_length);

    pub fn colorAt(self: *const Observation, coord: Coord) ?Player {
        if (!coord.inBounds(self.board_size)) return null;
        return self.colors[coord.y][coord.x];
    }

    pub fn winningLines(self: *const Observation) []const WinningLine {
        return self.lines[0..self.line_count];
    }

    pub fn isWinningAt(self: *const Observation, coord: Coord) bool {
        for (self.winningLines()) |line| {
            if (line.contains(coord)) return true;
        }
        return false;
    }
};

//======================================================================================================================
// Independent collapse and adjudication
//======================================================================================================================
pub fn observe(
    board: *const types.Board,
    config: types.Config,
    kind: ObservationKind,
    trigger_player: Player,
    rng: std.Random,
) Observation {
    var snapshot: Observation = .{
        .kind = kind,
        .trigger_player = trigger_player,
        .board_size = config.board_size,
    };
    // A stable row-major draw order makes replay independent of placement order.
    for (board[0..config.board_size], 0..) |row, y| {
        for (row[0..config.board_size], 0..) |cell, x| {
            const piece = cell orelse continue;
            const keep = rng.uintLessThan(u8, 100) < config.probability(piece.tier);
            snapshot.colors[y][x] = if (keep) piece.player else piece.player.other();
        }
    }
    findLines(&snapshot);
    snapshot.outcome = adjudicate(&snapshot);
    return snapshot;
}

//----------------------------------------------------------------------------------------------------------------------
fn adjudicate(snapshot: *const Observation) ?Outcome {
    const lines = snapshot.winningLines();
    if (lines.len == 0) {
        return if (snapshot.kind == .active) null else .{ .draw = .no_lines };
    }

    const color = lines[0].color;
    for (lines[1..]) |line| {
        if (line.color == color) continue;
        return switch (snapshot.kind) {
            .active => .{ .win = .{ .winner = snapshot.trigger_player, .reason = .active_priority } },
            .endgame_auto => .{ .draw = .both_colors },
        };
    }
    return .{ .win = .{ .winner = color, .reason = .single_color } };
}

//======================================================================================================================
// Maximal runs
//======================================================================================================================
const directions = [_]struct { dx: i8, dy: i8 }{
    .{ .dx = 1, .dy = 0 },
    .{ .dx = 0, .dy = 1 },
    .{ .dx = 1, .dy = 1 },
    .{ .dx = -1, .dy = 1 },
};

//----------------------------------------------------------------------------------------------------------------------
fn neighbor(coord: Coord, dx: i8, dy: i8, size: u8) ?Coord {
    const x = @as(i16, coord.x) + dx;
    const y = @as(i16, coord.y) + dy;
    if (x < 0 or x >= size or y < 0 or y >= size) return null;
    return .{ .x = @intCast(x), .y = @intCast(y) };
}

//----------------------------------------------------------------------------------------------------------------------
fn findLines(snapshot: *Observation) void {
    const size = snapshot.board_size;
    for (snapshot.colors[0..size], 0..) |row, y| {
        for (row[0..size], 0..) |cell, x| {
            const color = cell orelse continue;
            const start: Coord = .{ .x = @intCast(x), .y = @intCast(y) };
            for (directions) |d| {
                // Only the first cell of a run can emit it, however long it is.
                if (neighbor(start, -d.dx, -d.dy, size)) |prev| {
                    if (snapshot.colors[prev.y][prev.x] == color) continue;
                }
                var end = start;
                var len: u8 = 1;
                while (neighbor(end, d.dx, d.dy, size)) |next| {
                    if (snapshot.colors[next.y][next.x] != color) break;
                    end = next;
                    len += 1;
                }
                if (len < win_length) continue;
                snapshot.lines[snapshot.line_count] = .{ .color = color, .start = start, .end = end, .len = len };
                snapshot.line_count += 1;
            }
        }
    }
}
