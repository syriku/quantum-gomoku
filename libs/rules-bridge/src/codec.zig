//! Binary protocol v1, defined in libs/rules/src/bridge.ts. No native struct layout crosses the boundary.
const std = @import("std");
const types = @import("types.zig");

//----------------------------------------------------------------------------------------------------------------------
const Match = types.Match;
const Player = types.Player;
const Outcome = types.Outcome;
const Observation = types.Observation;
const TurnResult = types.TurnResult;
const invalid = error.RulesRuntimeFailure;

//======================================================================================================================
// Status and wire tags
//======================================================================================================================
pub fn checkStatus(code: u32) !void {
    return switch (code) {
        0 => {},
        1 => error.InvalidBoardSize,
        2 => error.InvalidObservationCount,
        3 => error.InvalidProbabilities,
        4 => error.GameOver,
        5 => error.OutOfBounds,
        6 => error.Occupied,
        7 => error.HighTierOnCooldown,
        8 => error.NoObservations,
        else => invalid,
    };
}

//----------------------------------------------------------------------------------------------------------------------
const outcomes = [_]Outcome{
    .{ .win = .{ .winner = .black, .reason = .single_color } },
    .{ .win = .{ .winner = .white, .reason = .single_color } },
    .{ .win = .{ .winner = .black, .reason = .active_priority } },
    .{ .win = .{ .winner = .white, .reason = .active_priority } },
    .{ .draw = .both_colors },
    .{ .draw = .no_lines },
};

//----------------------------------------------------------------------------------------------------------------------
fn outcomeCode(outcome: Outcome) u8 {
    for (outcomes, 1..) |candidate, code| {
        if (std.meta.eql(outcome, candidate)) return @intCast(code);
    }
    unreachable;
}

//----------------------------------------------------------------------------------------------------------------------
fn readOutcome(code: u8) !Outcome {
    if (code == 0 or code > outcomes.len) return invalid;
    return outcomes[code - 1];
}

//----------------------------------------------------------------------------------------------------------------------
fn readBool(code: u8) !bool {
    if (code > 1) return invalid;
    return code == 1;
}

//----------------------------------------------------------------------------------------------------------------------
fn readPlayer(code: u8) !Player {
    return std.enums.fromInt(Player, code) orelse invalid;
}

//======================================================================================================================
// Requests
//======================================================================================================================
const header_len = 18;

//----------------------------------------------------------------------------------------------------------------------
pub const StateBuffer = [header_len + types.max_board_size * types.max_board_size]u8;

//----------------------------------------------------------------------------------------------------------------------
pub fn encodeConfig(config: types.Config) [4]u8 {
    return .{ config.board_size, config.observations_per_player, config.high_prob, config.low_prob };
}

//----------------------------------------------------------------------------------------------------------------------
pub fn encodeMove(move: types.Move) [4]u8 {
    return .{ move.coord.x, move.coord.y, @backingInt(move.tier), @intFromBool(move.observe) };
}

//----------------------------------------------------------------------------------------------------------------------
pub fn encodeState(match: *const Match, bytes: *StateBuffer) ![]const u8 {
    const n = match.config.board_size;
    if (n < types.win_length or n > types.max_board_size) return error.InvalidBoardSize;
    bytes[0..4].* = encodeConfig(match.config);
    bytes[4] = @backingInt(match.current_player);
    bytes[5] = match.observationsLeft(.black);
    bytes[6] = @intFromBool(match.isHighTierOnCooldown(.black));
    bytes[7] = match.observationsLeft(.white);
    bytes[8] = @intFromBool(match.isHighTierOnCooldown(.white));
    bytes[9..11].* = switch (match.phase) {
        .playing => .{ 0, 0 },
        .endgame => |remaining| .{ 1, remaining },
        .finished => |outcome| .{ 2, outcomeCode(outcome) },
    };
    std.mem.writeInt(u16, bytes[11..13], match.vacancies, .little);
    if (match.last_move) |last| {
        bytes[13] = @backingInt(last.player);
        bytes[14..18].* = encodeMove(last.move);
    } else {
        bytes[13..18].* = .{ 0xff, 0, 0, 0, 0 };
    }
    var pos: usize = header_len;
    for (match.board[0..n]) |row| {
        for (row[0..n]) |cell| {
            bytes[pos] = if (cell) |piece|
                1 + 2 * @as(u8, @backingInt(piece.player)) + @backingInt(piece.tier)
            else
                0;
            pos += 1;
        }
    }
    return bytes[0..pos];
}

//======================================================================================================================
// Responses
//======================================================================================================================
pub fn decodeMatch(bytes: []const u8) !Match {
    var frame = try Frame.init(bytes);
    const match = try frame.readState();
    if (frame.bytes.len != 0) return invalid;
    return match;
}

//----------------------------------------------------------------------------------------------------------------------
pub fn decodeTurn(match: *Match, bytes: []const u8) !TurnResult {
    var frame = try Frame.init(bytes);
    const next = try frame.readState();
    var turn: TurnResult = .{ .placement = next.last_move orelse return invalid };
    const count = (try frame.take(1))[0];
    if (count > turn.snapshots.len) return invalid;
    turn.snapshot_count = @intCast(count);
    for (turn.snapshots[0..count]) |*snapshot| {
        try frame.readObservation(snapshot, next.config.board_size);
    }
    // Commit only after decoding all snapshots, so even a malformed tail leaves the caller's value untouched.
    if (frame.bytes.len != 0) return invalid;
    match.* = next;
    return turn;
}

//----------------------------------------------------------------------------------------------------------------------
const Frame = struct {
    bytes: []const u8,

    fn init(bytes: []const u8) !Frame {
        if (bytes.len == 0 or (bytes[0] != 0 and bytes.len != 1)) return invalid;
        try checkStatus(bytes[0]);
        return .{ .bytes = bytes[1..] };
    }

    fn take(self: *Frame, len: usize) ![]const u8 {
        if (self.bytes.len < len) return invalid;
        const result = self.bytes[0..len];
        self.bytes = self.bytes[len..];
        return result;
    }

    fn readState(self: *Frame) !Match {
        const h = try self.take(header_len);
        const n = h[0];
        if (n < types.win_length or n > types.max_board_size) return invalid;
        var match: Match = .{
            .config = .{
                .board_size = n,
                .observations_per_player = h[1],
                .high_prob = h[2],
                .low_prob = h[3],
            },
            .current_player = try readPlayer(h[4]),
            .players = .init(.{
                .black = .{ .observations_left = h[5], .high_on_cooldown = try readBool(h[6]) },
                .white = .{ .observations_left = h[7], .high_on_cooldown = try readBool(h[8]) },
            }),
            .phase = switch (h[9]) {
                0 => if (h[10] == 0) .playing else return invalid,
                1 => if (h[10] == 1 or h[10] == 2) .{ .endgame = @intCast(h[10]) } else return invalid,
                2 => .{ .finished = try readOutcome(h[10]) },
                else => return invalid,
            },
            .vacancies = std.mem.readInt(u16, h[11..13], .little),
        };
        if (h[13] != 0xff) {
            match.last_move = .{
                .player = try readPlayer(h[13]),
                .move = .{
                    .coord = .{ .x = h[14], .y = h[15] },
                    .tier = std.enums.fromInt(types.Tier, h[16]) orelse return invalid,
                    .observe = try readBool(h[17]),
                },
            };
        }
        var vacancies: u16 = 0;
        for (match.board[0..n]) |*row| {
            for (row[0..n], try self.take(n)) |*cell, tag| {
                cell.* = switch (tag) {
                    0 => blk: {
                        vacancies += 1;
                        break :blk null;
                    },
                    1...4 => .{
                        .player = if (tag <= 2) .black else .white,
                        .tier = if (tag % 2 == 1) .high else .low,
                    },
                    else => return invalid,
                };
            }
        }
        if (match.vacancies != vacancies) return invalid;
        return match;
    }

    fn readObservation(self: *Frame, snapshot: *Observation, n: u8) !void {
        const h = try self.take(6);
        if (h[2] != n) return invalid;
        snapshot.* = .{
            .kind = std.enums.fromInt(types.ObservationKind, h[0]) orelse return invalid,
            .trigger_player = try readPlayer(h[1]),
            .board_size = n,
            .outcome = if (h[3] == 0) null else try readOutcome(h[3]),
            .line_count = std.mem.readInt(u16, h[4..6], .little),
        };
        if (snapshot.line_count > snapshot.lines.len) return invalid;
        for (snapshot.colors[0..n]) |*row| {
            for (row[0..n], try self.take(n)) |*cell, tag| {
                cell.* = if (tag == 0) null else try readPlayer(tag - 1);
            }
        }
        for (snapshot.lines[0..snapshot.line_count]) |*line| {
            const data = try self.take(6);
            line.* = .{
                .color = try readPlayer(data[0]),
                .start = .{ .x = data[1], .y = data[2] },
                .end = .{ .x = data[3], .y = data[4] },
                .len = data[5],
            };
            if (!line.start.inBounds(n) or !line.end.inBounds(n) or line.len < types.win_length or line.len > n)
                return invalid;
        }
    }
};
