const std = @import("std");
const rules = @import("root.zig");

//----------------------------------------------------------------------------------------------------------------------
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;
const Match = rules.Match;
const Player = rules.Player;
const Coord = rules.Coord;

//======================================================================================================================
// Configuration and move legality
//======================================================================================================================
test "v0.1 defaults and configuration boundaries" {
    defer rules.deinit();
    const config = rules.Config.default;
    comptime try config.validate();
    try config.validate();
    try expectEqual(Match.default, try Match.init(config));
    try expectEqual(13, config.board_size);
    try expectEqual(3, config.observations_per_player);
    try expectEqual(90, config.probability(.high));
    try expectEqual(70, config.probability(.low));
    try expectEqual(19, rules.max_board_size);
    const invalid = [_]struct { config: rules.Config, err: anyerror }{
        .{ .config = .{ .board_size = 0 }, .err = error.InvalidBoardSize },
        .{ .config = .{ .board_size = 4 }, .err = error.InvalidBoardSize },
        .{ .config = .{ .board_size = 20 }, .err = error.InvalidBoardSize },
        .{ .config = .{ .board_size = 255 }, .err = error.InvalidBoardSize },
        .{ .config = .{ .observations_per_player = 0 }, .err = error.InvalidObservationCount },
        .{ .config = .{ .high_prob = 101 }, .err = error.InvalidProbabilities },
        .{ .config = .{ .high_prob = 70 }, .err = error.InvalidProbabilities },
        .{ .config = .{ .low_prob = 91 }, .err = error.InvalidProbabilities },
    };
    inline for (invalid) |case| {
        comptime try expectError(case.err, case.config.validate());
        try expectError(case.err, case.config.validate());
        try expectError(case.err, Match.init(case.config));
    }

    const game = try Match.init(.{ .board_size = 19, .observations_per_player = 255 });
    try expectEqual(255, game.observationsLeft(.white));
    try expect(game.canPlaceAt(.{ .x = 18, .y = 18 }));
    try expect(!game.canPlaceAt(.{ .x = 19, .y = 0 }));
}

//----------------------------------------------------------------------------------------------------------------------
test "move rejection leaves the board, history, HUD and random stream untouched" {
    defer rules.deinit();
    var game = try Match.init(.{ .board_size = 5, .observations_per_player = 1 });
    const seed: u64 = 42;
    try expectEqual(.black, game.current_player);
    try expectEqual(null, game.last_move);
    try expectEqual(null, game.outcome());
    try expect(game.canPlayTier(.high) and game.canPlayTier(.low) and game.canObserve());

    const first: rules.Move = .{ .coord = .{ .x = 4, .y = 4 }, .tier = .high, .observe = true };
    const placed = try game.play(first, seed);
    try expectEqual(rules.Placement{ .move = first, .player = .black }, placed.placement);
    try expectEqual(placed.placement, game.last_move);
    try expectEqual(0, game.observationsLeft(.black));
    try expectEqual(1, game.observationsLeft(.white));
    try expect(!game.canPlaceAt(first.coord));
    try expect(game.canPlayTier(.high) and game.canObserve());
    const second: rules.Move = .{ .coord = .{ .x = 0, .y = 0 }, .tier = .high };
    _ = try game.play(second, seed);
    try expect(!game.canPlayTier(.high) and !game.canObserve());
    try expect(game.isHighTierOnCooldown(.black) and game.isHighTierOnCooldown(.white));

    const before = game;
    const valid: Coord = .{ .x = 1, .y = 1 };
    // Empty draws would throw if an illegal move tried to collapse the board.
    for ([_]Coord{ .{ .x = 5, .y = 0 }, .{ .x = 0, .y = 255 } }) |outside| {
        try expect(!game.canPlaceAt(outside));
        try expectEqual(null, game.pieceAt(outside));
        try expectError(error.OutOfBounds, game.playWithDraws(.{ .coord = outside, .tier = .low }, &.{}));
    }
    try expectError(error.Occupied, game.playWithDraws(.{ .coord = first.coord, .tier = .low }, &.{}));
    try expectError(error.HighTierOnCooldown, game.playWithDraws(.{ .coord = valid, .tier = .high }, &.{}));
    const observe: rules.Move = .{ .coord = valid, .tier = .low, .observe = true };
    try expectError(error.NoObservations, game.playWithDraws(observe, &.{}));
    try expectEqual(before, game);

    _ = try game.play(.{ .coord = valid, .tier = .low }, seed);
    try expect(!game.canPlayTier(.high) and game.canObserve());
    _ = try game.play(.{ .coord = .{ .x = 2, .y = 2 }, .tier = .low }, seed);
    try expect(game.canPlayTier(.high) and game.canPlayTier(.low));
    try expect(!game.canObserve() and game.phase == .playing);
    _ = try game.play(.{ .coord = .{ .x = 3, .y = 3 }, .tier = .high }, seed);
}

//======================================================================================================================
// Active observation and independent probability states
//======================================================================================================================
test "a line alone does not settle a turn and either caller can lose to the other color" {
    defer rules.deinit();
    const seed: u64 = 13;
    for ([_]Player{ .black, .white }) |winner| {
        // With low probability set to zero, a row of the caller's stones always favors the opponent.
        var game = try Match.init(.{ .high_prob = 100, .low_prob = 0 });
        const last: usize = if (winner == .white) 11 else 12;
        for (0..last - 1) |i| {
            const x: u8 = @intCast(i / 2);
            const y: u8 = if (game.current_player == winner) 3 + x % 2 else 0;
            const result = try game.play(.{ .coord = .{ .x = x, .y = y }, .tier = .low }, seed);
            try expectEqual(0, result.observations().len);
            try expect(game.phase == .playing and game.outcome() == null);
        }
        const end: Coord = .{ .x = 5, .y = 0 };
        const result = try game.play(.{ .coord = end, .tier = .low, .observe = true }, seed);
        const snapshot = &result.observations()[0];
        try expectEqual(.active, snapshot.kind);
        try expectEqual(winner.other(), snapshot.trigger_player);
        try expectEqual(1, snapshot.winningLines().len);
        try expectEqual(6, snapshot.winningLines()[0].len);
        try expectEqual(winner, snapshot.colorAt(end));
        try expectEqual(winner.other(), game.pieceAt(end).?.player);
        try expectEqual(winner, game.outcome().?.win.winner);
        try expectEqual(.single_color, game.outcome().?.win.reason);
        try expectEqual(snapshot.outcome, game.outcome());

        const empty: rules.Move = .{ .coord = .{ .x = 12, .y = 12 }, .tier = .low };
        try expect(!game.canPlaceAt(empty.coord) and !game.canObserve() and !game.canPlayTier(.low));
        const final = game;
        try expectError(error.GameOver, game.play(empty, seed));
        try expectEqual(final, game);
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "each observation redraws old stones and previous snapshots survive later turns" {
    defer rules.deinit();
    var game = try Match.init(.{ .high_prob = 90, .low_prob = 24 });
    const a: Coord = .{ .x = 6, .y = 6 };
    const b: Coord = .{ .x = 12, .y = 12 };
    const first_move: rules.Move = .{ .coord = a, .tier = .high, .observe = true };
    const second_move: rules.Move = .{ .coord = b, .tier = .low, .observe = true };
    const first = try game.playWithDraws(first_move, &.{89});
    // Both draws equal their respective thresholds and must flip the owners' colors.
    const second = try game.playWithDraws(second_move, &.{ 90, 24 });
    try expectEqual(.black, first.observations()[0].colorAt(a));
    try expectEqual(null, first.observations()[0].colorAt(b));
    try expectEqual(.white, second.observations()[0].colorAt(a));
    try expectEqual(.black, second.observations()[0].colorAt(b));
    try expectEqual(null, second.observations()[0].outcome);
    try expectEqual(rules.Piece{ .player = .black, .tier = .high }, game.pieceAt(a));
    try expectEqual(rules.Piece{ .player = .white, .tier = .low }, game.pieceAt(b));
}

//----------------------------------------------------------------------------------------------------------------------
test "both tiers of both players match their configured black frequencies" {
    defer rules.deinit();
    // Each group of four placements covers black high, white high, black low and white low.
    const samples = 20_000;
    const groups = 25;
    for ([_]rules.Config{ .default, .{ .high_prob = 83, .low_prob = 58 } }) |config| {
        var pending = try Match.init(config);
        const size: usize = config.board_size;
        const last = 4 * groups - 1;
        for (0..last) |i| {
            const point: Coord = .{ .x = @intCast(i % size), .y = @intCast(i / size) };
            _ = try pending.play(.{ .coord = point, .tier = if (i % 4 < 2) .high else .low }, 0);
        }
        const move: rules.Move = .{
            .coord = .{ .x = @intCast(last % size), .y = @intCast(last / size) },
            .tier = .low,
            .observe = true,
        };
        var black: [4]usize = @splat(0);
        for (0..samples / groups) |seed| {
            var game = pending;
            const turn = try game.play(move, seed);
            const snapshot = &turn.observations()[0];
            for (0..4 * groups) |i| {
                if (snapshot.colors[i / size][i % size] == .black) black[i % 4] += 1;
            }
        }
        const high = config.high_prob;
        const low = config.low_prob;
        for (black, [_]u8{ high, 100 - high, low, 100 - low }) |count, percent| {
            const target = @as(usize, percent) * samples / 100;
            try expect(count >= target - samples / 50 and count <= target + samples / 50);
        }
    }
}

//======================================================================================================================
// Winning geometry on a deterministic board
//======================================================================================================================
// Leave one white stone for the active turn so each geometry fixture runs through the public bridge.
fn inspectBoard(board: *const rules.Board, white_x: u8) !rules.Observation {
    var game = try Match.init(.{ .board_size = rules.max_board_size, .high_prob = 100 });
    game.current_player = .white;
    game.board = board.*;
    game.board[0][white_x] = null;
    for (&game.board) |*row| {
        for (row) |cell| {
            if (cell != null) game.vacancies -= 1;
        }
    }

    const move: rules.Move = .{ .coord = .{ .x = white_x, .y = 0 }, .tier = .high, .observe = true };
    const turn = try game.playWithDraws(move, &.{0});
    return turn.observations()[0];
}

//----------------------------------------------------------------------------------------------------------------------
test "four crossing lines include both diagonals, one maximal overline and shared highlights" {
    defer rules.deinit();
    var board: rules.Board = @splat(@splat(null));
    const black: rules.Piece = .{ .player = .black, .tier = .high };
    @memset(&board[9], black);
    for (6..13) |y| board[y][9] = black;
    for (7..12) |y| {
        board[y][y] = black;
        board[y][18 - y] = black;
    }
    board[0][0] = .{ .player = .white, .tier = .high };

    const snapshot = try inspectBoard(&board, 0);
    const lines = snapshot.winningLines();
    const expected = [_]rules.WinningLine{
        .{ .color = .black, .start = .{ .x = 0, .y = 9 }, .end = .{ .x = 18, .y = 9 }, .len = 19 },
        .{ .color = .black, .start = .{ .x = 9, .y = 6 }, .end = .{ .x = 9, .y = 12 }, .len = 7 },
        .{ .color = .black, .start = .{ .x = 7, .y = 7 }, .end = .{ .x = 11, .y = 11 }, .len = 5 },
        .{ .color = .black, .start = .{ .x = 11, .y = 7 }, .end = .{ .x = 7, .y = 11 }, .len = 5 },
    };
    try expectEqual(expected.len, lines.len);
    for (expected) |wanted| {
        for (lines) |line| {
            if (std.meta.eql(wanted, line)) break;
        } else return error.MissingWinningLine;
    }
    const center: Coord = .{ .x = 9, .y = 9 };
    for (lines) |line| {
        try expectEqual(center, line.coordAt(line.len / 2));
        try expect(line.contains(center));
        try expect(!line.contains(.{ .x = 255, .y = 9 }));
    }
    try expect(snapshot.isWinningAt(center));
    try expect(!snapshot.isWinningAt(.{ .x = 0, .y = 0 }));
    try expect(!snapshot.isWinningAt(.{ .x = 6, .y = 6 }));
    try expectEqual(null, snapshot.colorAt(.{ .x = 19, .y = 9 }));
    try expectEqual(.black, snapshot.outcome.?.win.winner);
}

//----------------------------------------------------------------------------------------------------------------------
test "opposite colors and empty cells break runs, including two groups of four" {
    defer rules.deinit();
    var board: rules.Board = @splat(@splat(null));
    const black: rules.Piece = .{ .player = .black, .tier = .high };
    @memset(board[0][0..5], black);
    @memset(board[0][5..10], .{ .player = .white, .tier = .high });
    @memset(board[0][10..14], black);
    @memset(board[0][15..19], black);
    const snapshot = try inspectBoard(&board, 5);
    try expectEqual(2, snapshot.winningLines().len);
    for (0..19) |x| {
        try expectEqual(x < 10, snapshot.isWinningAt(.{ .x = @intCast(x), .y = 0 }));
    }
    try expectEqual(.white, snapshot.outcome.?.win.winner);
    try expectEqual(.active_priority, snapshot.outcome.?.win.reason);
}

//----------------------------------------------------------------------------------------------------------------------
test "dense 19 by 19 observations preserve every disjoint line in each direction" {
    defer rules.deinit();
    var board: rules.Board = undefined;
    for (&board) |*row| {
        for (row, 0..) |*cell, x| {
            cell.* = .{ .player = if (x / 5 % 2 == 0) .black else .white, .tier = .high };
        }
    }
    const snapshot = try inspectBoard(&board, 5);
    // Nineteen verticals, three full stripes per row and fifteen starts per stripe on each diagonal.
    try expectEqual(19 + 3 * 19 + 2 * 3 * 15, snapshot.winningLines().len);
}
