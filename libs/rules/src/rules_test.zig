const std = @import("std");
const rules = @import("root.zig");
const types = @import("types.zig");
const judge = @import("judge.zig");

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
    const config = rules.Config.default;
    try config.validate();
    try expectEqual(13, config.board_size);
    try expectEqual(3, config.observations_per_player);
    try expectEqual(90, config.probability(.high));
    try expectEqual(70, config.probability(.low));
    try expectEqual(19, rules.max_board_size);
    for ([_]u8{ 0, 4, 20, 255 }) |size| {
        try expectError(error.InvalidBoardSize, Match.init(.{ .board_size = size }));
    }
    try expectError(error.InvalidObservationCount, Match.init(.{ .observations_per_player = 0 }));
    try expectError(error.InvalidProbabilities, Match.init(.{ .high_prob = 101 }));
    try expectError(error.InvalidProbabilities, Match.init(.{ .high_prob = 70 }));
    try expectError(error.InvalidProbabilities, Match.init(.{ .low_prob = 91 }));

    const game = try Match.init(.{ .board_size = 19, .observations_per_player = 255 });
    try expectEqual(255, game.observationsLeft(.white));
    try expect(game.canPlaceAt(.{ .x = 18, .y = 18 }));
    try expect(!game.canPlaceAt(.{ .x = 19, .y = 0 }));
}

//----------------------------------------------------------------------------------------------------------------------
test "move rejection leaves the board, history, HUD and random stream untouched" {
    var game = try Match.init(.{ .board_size = 5, .observations_per_player = 1 });
    var prng = std.Random.DefaultPrng.init(42);
    const rng = prng.random();
    try expectEqual(.black, game.current_player);
    try expectEqual(null, game.last_move);
    try expectEqual(null, game.outcome());
    try expect(game.canPlayTier(.high) and game.canPlayTier(.low) and game.canObserve());

    const first: rules.Move = .{ .coord = .{ .x = 4, .y = 4 }, .tier = .high, .observe = true };
    const placed = try game.play(first, rng);
    try expectEqual(rules.Placement{ .move = first, .player = .black }, placed.placement);
    try expectEqual(placed.placement, game.last_move);
    try expectEqual(0, game.observationsLeft(.black));
    try expectEqual(1, game.observationsLeft(.white));
    try expect(!game.canPlaceAt(first.coord));
    try expect(game.canPlayTier(.high) and game.canObserve());
    const second: rules.Move = .{ .coord = .{ .x = 0, .y = 0 }, .tier = .high };
    _ = try game.play(second, rng);
    try expect(!game.canPlayTier(.high) and !game.canObserve());
    try expect(game.isHighTierOnCooldown(.black) and game.isHighTierOnCooldown(.white));

    const before = game;
    const stream = prng;
    const valid: Coord = .{ .x = 1, .y = 1 };
    for ([_]Coord{ .{ .x = 5, .y = 0 }, .{ .x = 0, .y = 255 } }) |outside| {
        try expect(!game.canPlaceAt(outside));
        try expectEqual(null, game.pieceAt(outside));
        try expectError(error.OutOfBounds, game.play(.{ .coord = outside, .tier = .low }, rng));
    }
    try expectError(error.Occupied, game.play(.{ .coord = first.coord, .tier = .low }, rng));
    try expectError(error.HighTierOnCooldown, game.play(.{ .coord = valid, .tier = .high }, rng));
    try expectError(error.NoObservations, game.play(.{ .coord = valid, .tier = .low, .observe = true }, rng));
    try expectEqual(before, game);
    try expectEqual(stream, prng);

    _ = try game.play(.{ .coord = valid, .tier = .low }, rng);
    try expect(!game.canPlayTier(.high) and game.canObserve());
    _ = try game.play(.{ .coord = .{ .x = 2, .y = 2 }, .tier = .low }, rng);
    try expect(game.canPlayTier(.high) and game.canPlayTier(.low));
    try expect(!game.canObserve() and game.phase == .playing);
    _ = try game.play(.{ .coord = .{ .x = 3, .y = 3 }, .tier = .high }, rng);
}

//======================================================================================================================
// Active observation and independent probability states
//======================================================================================================================
test "a line alone does not settle a turn and either caller can lose to the other color" {
    var prng = std.Random.DefaultPrng.init(13);
    const rng = prng.random();
    for ([_]Player{ .black, .white }) |winner| {
        // With low probability set to zero, a row of the caller's stones always favors the opponent.
        var game = try Match.init(.{ .high_prob = 100, .low_prob = 0 });
        const last: usize = if (winner == .white) 11 else 12;
        for (0..last - 1) |i| {
            const x: u8 = @intCast(i / 2);
            const y: u8 = if (game.current_player == winner) 3 + x % 2 else 0;
            const result = try game.play(.{ .coord = .{ .x = x, .y = y }, .tier = .low }, rng);
            try expectEqual(0, result.observations().len);
            try expect(game.phase == .playing and game.outcome() == null);
        }
        const end: Coord = .{ .x = 5, .y = 0 };
        const result = try game.play(.{ .coord = end, .tier = .low, .observe = true }, rng);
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
        try expectError(error.GameOver, game.play(empty, rng));
        try expectEqual(final, game);
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "each observation redraws old stones and previous snapshots survive later turns" {
    // This seed rolls 89, 90, 24. The last two rolls equal their respective thresholds.
    var game = try Match.init(.{ .high_prob = 90, .low_prob = 24 });
    var prng = std.Random.DefaultPrng.init(803);
    const rng = prng.random();
    const a: Coord = .{ .x = 6, .y = 6 };
    const b: Coord = .{ .x = 12, .y = 12 };
    const first = try game.play(.{ .coord = a, .tier = .high, .observe = true }, rng);
    const second = try game.play(.{ .coord = b, .tier = .low, .observe = true }, rng);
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
    var board: types.Board = @splat(@splat(null));
    board[0][0] = .{ .player = .black, .tier = .high };
    board[0][1] = .{ .player = .black, .tier = .low };
    board[0][2] = .{ .player = .white, .tier = .high };
    board[0][3] = .{ .player = .white, .tier = .low };
    var prng = std.Random.DefaultPrng.init(0x71e2);
    const samples = 20_000;
    for ([_]rules.Config{ .default, .{ .high_prob = 83, .low_prob = 58 } }) |config| {
        var black: [4]usize = @splat(0);
        for (0..samples) |_| {
            const snapshot = judge.observe(&board, config, .active, .black, prng.random());
            for (&black, 0..) |*count, x| {
                if (snapshot.colorAt(.{ .x = @intCast(x), .y = 0 }) == .black) count.* += 1;
            }
        }
        const high = config.high_prob;
        const low = config.low_prob;
        for (black, [_]u8{ high, low, 100 - high, 100 - low }) |count, percent| {
            const target = @as(usize, percent) * samples / 100;
            try expect(count >= target - samples / 50 and count <= target + samples / 50);
        }
    }
}

//======================================================================================================================
// Winning geometry on a deterministic board
//======================================================================================================================
fn inspectBoard(board: *const types.Board) rules.Observation {
    var prng = std.Random.DefaultPrng.init(0);
    const config: rules.Config = .{ .board_size = 19, .high_prob = 100 };
    return judge.observe(board, config, .active, .white, prng.random());
}

//----------------------------------------------------------------------------------------------------------------------
test "four crossing lines include both diagonals, one maximal overline and shared highlights" {
    var board: types.Board = @splat(@splat(null));
    const black: rules.Piece = .{ .player = .black, .tier = .high };
    @memset(&board[9], black);
    for (6..13) |y| board[y][9] = black;
    for (7..12) |y| {
        board[y][y] = black;
        board[y][18 - y] = black;
    }
    board[0][0] = .{ .player = .white, .tier = .high };

    const snapshot = inspectBoard(&board);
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
    var board: types.Board = @splat(@splat(null));
    const black: rules.Piece = .{ .player = .black, .tier = .high };
    @memset(board[0][0..5], black);
    @memset(board[0][5..10], .{ .player = .white, .tier = .high });
    @memset(board[0][10..14], black);
    @memset(board[0][15..19], black);
    const snapshot = inspectBoard(&board);
    try expectEqual(2, snapshot.winningLines().len);
    for (0..19) |x| {
        try expectEqual(x < 10, snapshot.isWinningAt(.{ .x = @intCast(x), .y = 0 }));
    }
    try expectEqual(.white, snapshot.outcome.?.win.winner);
    try expectEqual(.active_priority, snapshot.outcome.?.win.reason);
}

//----------------------------------------------------------------------------------------------------------------------
test "dense 19 by 19 observations preserve every disjoint line in each direction" {
    var board: types.Board = undefined;
    for (&board) |*row| {
        for (row, 0..) |*cell, x| {
            cell.* = .{ .player = if (x / 5 % 2 == 0) .black else .white, .tier = .high };
        }
    }
    const snapshot = inspectBoard(&board);
    // Nineteen verticals, three full stripes per row and fifteen starts per stripe on each diagonal.
    try expectEqual(19 + 3 * 19 + 2 * 3 * 15, snapshot.winningLines().len);
}
