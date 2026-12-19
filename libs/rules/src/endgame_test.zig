const std = @import("std");
const rules = @import("root.zig");

//----------------------------------------------------------------------------------------------------------------------
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;

//======================================================================================================================
// Scripted observations on a board filled in row-major order
//======================================================================================================================
const Pattern = enum {
    no_lines,
    both_colors,
    black,
    white,

    fn color(pattern: Pattern, index: usize, size: usize) rules.Player {
        return switch (pattern) {
            // Alternate pairs in each row and invert every other row.
            .no_lines => if ((index % size / 2 + index / size) % 2 == 0) .black else .white,
            .both_colors => if (index % 2 == 0) .black else .white,
            .black => .black,
            .white => .white,
        };
    }
};

//----------------------------------------------------------------------------------------------------------------------
const Rolls = struct {
    size: usize,
    ply: usize,
    patterns: [2]?Pattern,
    used: usize = 0,

    fn fill(self: *Rolls, bytes: []u8) void {
        for (bytes) |*byte| {
            const index = self.used % self.ply;
            const owner: rules.Player = if (index % 2 == 0) .black else .white;
            const pattern = self.patterns[self.used / self.ply].?;
            // uintLessThan(u8, 100) accepts these bytes as rolls 50 and 97 without retries.
            byte.* = if (pattern.color(index, self.size) == owner) 129 else 250;
            self.used += 1;
        }
    }
};

//----------------------------------------------------------------------------------------------------------------------
fn coord(index: usize, size: usize) rules.Coord {
    return .{ .x = @intCast(index % size), .y = @intCast(index / size) };
}

//----------------------------------------------------------------------------------------------------------------------
fn play(
    game: *rules.Match,
    ply: usize,
    tier: rules.Tier,
    active: ?Pattern,
    auto: ?Pattern,
) !rules.TurnResult {
    const size = game.config.board_size;
    var rolls: Rolls = .{ .size = size, .ply = ply, .patterns = .{ active orelse auto, auto } };
    const move: rules.Move = .{ .coord = coord(ply - 1, size), .tier = tier, .observe = active != null };
    const result = try game.play(move, std.Random.init(&rolls, Rolls.fill));
    const observations = result.observations();
    const count: usize = @as(usize, @intFromBool(active != null)) + @intFromBool(auto != null);
    try expectEqual(count, observations.len);
    try expectEqual(count * ply, rolls.used);
    for (observations, 0..) |*observation, i| {
        const player: rules.Player = if (ply % 2 == 0) .white else .black;
        try expectEqual(player, observation.trigger_player);
        if (active != null and i == 0) {
            try expectEqual(.active, observation.kind);
        } else {
            try expectEqual(.endgame_auto, observation.kind);
            try expect(game.phase == .finished);
        }
        const pattern = rolls.patterns[i].?;
        for (0..ply) |index| {
            try expectEqual(pattern.color(index, size), observation.colorAt(coord(index, size)));
        }
        if (i + 1 == count) {
            try expectEqual(game.outcome(), observation.outcome);
        } else {
            try expectEqual(null, observation.outcome);
        }
    }
    return result;
}

//----------------------------------------------------------------------------------------------------------------------
fn beforeSixth(ply: usize) !rules.Match {
    var game = try rules.Match.init(.default);
    // Spend the first four chances, then leave one chance for the player moving on the requested turn.
    const fifth: usize = if (ply % 2 == 0) 5 else 6;
    for (1..ply) |turn| {
        const observe = turn <= 4 or turn == fifth;
        const tier: rules.Tier = if (turn == ply - 1) .high else .low;
        _ = try play(&game, turn, tier, if (observe) .no_lines else null, null);
    }
    try expect(game.phase == .playing);
    try expectEqual(1, game.observationsLeft(game.current_player));
    try expectEqual(0, game.observationsLeft(game.current_player.other()));
    return game;
}

//======================================================================================================================
// Last active observation and extra turns
//======================================================================================================================
test "black spends the last chance and white has one extra turn with cooldown intact" {
    var game = try beforeSixth(7);
    _ = try play(&game, 7, .high, .no_lines, null);
    try expectEqual(1, game.phase.endgame);
    try expectEqual(.white, game.current_player);
    try expect(!game.canObserve());
    try expectError(error.NoObservations, play(&game, 8, .low, .black, null));
    try expectError(error.HighTierOnCooldown, play(&game, 8, .high, null, null));
    _ = try play(&game, 8, .low, null, .no_lines);
    try expectEqual(.no_lines, game.outcome().?.draw);
}

//----------------------------------------------------------------------------------------------------------------------
test "white spends the last chance and both players get one extra turn before automatic settlement" {
    var pending = try beforeSixth(64);
    _ = try play(&pending, 64, .high, .no_lines, null);
    try expectEqual(2, pending.phase.endgame);
    try expectEqual(.black, pending.current_player);
    try expect(!pending.canObserve());
    try expectError(error.HighTierOnCooldown, play(&pending, 65, .high, null, null));
    _ = try play(&pending, 65, .low, null, null);
    try expectEqual(1, pending.phase.endgame);
    try expectEqual(.white, pending.current_player);
    try expectError(error.HighTierOnCooldown, play(&pending, 66, .high, null, null));

    for ([_]Pattern{ .black, .white, .both_colors }) |pattern| {
        var game = pending;
        _ = try play(&game, 66, .low, null, pattern);
        const outcome = game.outcome().?;
        if (pattern == .both_colors) {
            try expectEqual(.both_colors, outcome.draw);
        } else {
            try expectEqual(pattern.color(0, game.config.board_size), outcome.win.winner);
            try expectEqual(.single_color, outcome.win.reason);
        }
    }
}

//======================================================================================================================
// Full board and competing triggers
//======================================================================================================================
test "a decisive sixth observation on turn 168 or 169 takes priority over every automatic trigger" {
    for ([_]usize{ 168, 169 }) |ply| {
        const pending = try beforeSixth(ply);
        for ([_]Pattern{ .black, .white, .both_colors }) |pattern| {
            var game = pending;
            _ = try play(&game, ply, .low, pattern, null);
            const win = game.outcome().?.win;
            if (pattern == .both_colors) {
                try expectEqual(pending.current_player, win.winner);
                try expectEqual(.active_priority, win.reason);
            } else {
                try expectEqual(pattern.color(0, game.config.board_size), win.winner);
                try expectEqual(.single_color, win.reason);
            }
        }
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "turn 168 leaves just one extra turn after white spends the last chance" {
    var game = try beforeSixth(168);
    _ = try play(&game, 168, .low, .no_lines, null);
    try expectEqual(1, game.phase.endgame);
    try expectEqual(.black, game.current_player);
    _ = try play(&game, 169, .low, null, .both_colors);
    try expectEqual(.both_colors, game.outcome().?.draw);
}

//----------------------------------------------------------------------------------------------------------------------
test "filling the board settles immediately even with unused chances" {
    var pending = try rules.Match.init(.default);
    for (1..169) |ply| _ = try play(&pending, ply, .low, null, null);

    var game = pending;
    _ = try play(&game, 169, .low, null, .no_lines);
    try expectEqual(.no_lines, game.outcome().?.draw);
    try expectEqual(3, game.observationsLeft(.black));
    try expectEqual(3, game.observationsLeft(.white));

    _ = try play(&pending, 169, .low, .no_lines, .white);
    try expectEqual(.white, pending.outcome().?.win.winner);
    try expectEqual(2, pending.observationsLeft(.black));
    try expectEqual(3, pending.observationsLeft(.white));
}

//----------------------------------------------------------------------------------------------------------------------
test "turn 169 unresolved sixth observation returns two independent snapshots in order" {
    var game = try beforeSixth(169);
    const result = try play(&game, 169, .low, .no_lines, .both_colors);
    const snapshots = result.observations();
    try expectEqual(0, snapshots[0].winningLines().len);
    // A full checkerboard has 17 diagonals of length 5..13 in each direction.
    try expectEqual(34, snapshots[1].winningLines().len);
    try expectEqual(.both_colors, game.outcome().?.draw);
    try expectEqual(0, game.observationsLeft(.black));
    try expectEqual(0, game.observationsLeft(.white));
}

//----------------------------------------------------------------------------------------------------------------------
test "white exhausts a custom budget on the final cell of an even board" {
    var game = try rules.Match.init(.{ .board_size = 6, .observations_per_player = 1 });
    _ = try play(&game, 1, .low, .no_lines, null);
    for (2..36) |ply| _ = try play(&game, ply, .low, null, null);
    _ = try play(&game, 36, .low, .no_lines, .black);
    try expectEqual(.black, game.outcome().?.win.winner);
    try expectEqual(.single_color, game.outcome().?.win.reason);
}
