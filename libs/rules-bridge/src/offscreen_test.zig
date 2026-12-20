const std = @import("std");
const rules = @import("root.zig");

//----------------------------------------------------------------------------------------------------------------------
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;

//======================================================================================================================
// Independent observation checks
//======================================================================================================================
fn coord(index: usize, size: usize) rules.Coord {
    return .{ .x = @intCast(index % size), .y = @intCast(index / size) };
}

//----------------------------------------------------------------------------------------------------------------------
// A one-cell border lets the reference scan use four positive strides without wrapping at row ends.
const stride = rules.max_board_size + 2;

//----------------------------------------------------------------------------------------------------------------------
fn unpad(index: usize) rules.Coord {
    return .{ .x = @intCast(index % stride - 1), .y = @intCast(index / stride - 1) };
}

//----------------------------------------------------------------------------------------------------------------------
fn checkObservation(
    snapshot: *const rules.Observation,
    pieces: []const ?rules.Piece,
    player: rules.Player,
    active: bool,
) !?rules.Outcome {
    try expectEqual(player, snapshot.trigger_player);
    try expectEqual(active, snapshot.kind == .active);
    const size: usize = snapshot.board_size;
    try expectEqual(pieces.len, size * size);
    var colors: [stride * stride]?rules.Player = @splat(null);
    var stones = std.EnumArray(rules.Player, usize).initFill(0);
    for (pieces, 0..) |piece, i| {
        const color = snapshot.colorAt(coord(i, size));
        try expectEqual(piece != null, color != null);
        if (piece) |stone| stones.getPtr(stone.player).* += 1;
        colors[(i / size + 1) * stride + i % size + 1] = color;
    }
    if (!active and stones.get(.black) + stones.get(.white) < pieces.len) {
        try expectEqual(stones.get(.black), stones.get(.white));
    }

    // Count consecutive stones ending at each cell. Only a run's last cell contributes a line.
    var black = false;
    var white = false;
    var line_count: usize = 0;
    var winning: [colors.len]bool = @splat(false);
    for ([_]usize{ 1, stride, stride + 1, stride - 1 }) |step| {
        var lengths: [colors.len]u8 = undefined;
        for (colors, 0..) |cell, end| {
            const color = cell orelse continue;
            const len: u8 = if (colors[end - step] == color) lengths[end - step] + 1 else 1;
            lengths[end] = len;
            if (len < 5 or colors[end + step] == color) continue;
            const start = end - (len - 1) * step;
            for (snapshot.winningLines()) |line| {
                if (!std.meta.eql(line.start, unpad(start)) or !std.meta.eql(line.end, unpad(end))) continue;
                try expectEqual(len, line.len);
                try expectEqual(color, line.color);
                for (0..len) |k| {
                    const point = unpad(start + k * step);
                    winning[start + k * step] = true;
                    try expectEqual(point, line.coordAt(@intCast(k)));
                    try expect(line.contains(point));
                }
                break;
            } else return error.MissingWinningLine;
            line_count += 1;
            if (color == .black) black = true else white = true;
        }
    }
    try expectEqual(line_count, snapshot.winningLines().len);
    for (0..pieces.len) |i| {
        const expected = winning[(i / size + 1) * stride + i % size + 1];
        try expectEqual(expected, snapshot.isWinningAt(coord(i, size)));
    }

    const outcome: ?rules.Outcome = if (black != white)
        .{ .win = .{ .winner = if (black) .black else .white, .reason = .single_color } }
    else if (!active)
        .{ .draw = if (black) .both_colors else .no_lines }
    else if (black)
        .{ .win = .{ .winner = player, .reason = .active_priority } }
    else
        null;
    try expectEqual(outcome, snapshot.outcome);
    return outcome;
}

//======================================================================================================================
// Reference game driven by a PRNG or the fuzzer
//======================================================================================================================
fn playGame(config: rules.Config, rng: std.Random, smith: ?*std.testing.Smith) !void {
    var game = try rules.Match.init(config);
    const size: usize = config.board_size;
    const area = size * size;
    const players = [_]rules.Player{ .black, .white };
    var left: [2]u8 = @splat(config.observations_per_player);
    var cooldown: [2]bool = @splat(false);
    var pieces: [rules.max_board_size * rules.max_board_size]?rules.Piece = @splat(null);
    var vacant: [pieces.len]usize = undefined;
    for (vacant[0..area], 0..) |*slot, i| slot.* = i;

    // Vary the frequency between games to exercise both early exhaustion and full boards.
    const interval = rng.intRangeAtMost(u8, 1, 64);
    var auto_turn = area;
    for (0..area) |i| {
        const turn = i + 1;
        const side = i % 2;
        const player = players[side];
        try expectEqual(player, game.current_player);
        try expectEqual(left[side] != 0, game.canObserve());
        try expectEqual(!cooldown[side], game.canPlayTier(.high));
        try expect(game.canPlayTier(.low));

        const slot = if (smith) |s| s.index(area - i) else rng.uintLessThan(usize, area - i);
        const index = vacant[slot];
        std.mem.swap(usize, &vacant[slot], &vacant[area - turn]);
        const point = coord(index, size);
        try expect(game.canPlaceAt(point));
        const high = if (smith) |s| s.value(bool) else rng.boolean();
        const observe = if (smith) |s| s.value(bool) else rng.uintLessThan(u8, interval) == 0;
        const move: rules.Move = .{
            .coord = point,
            .tier = if (high and !cooldown[side]) .high else .low,
            .observe = observe and left[side] != 0,
        };
        const seed = rng.int(u64);
        if (smith) |s| {
            const before = game;
            var invalid = move;
            if (high and cooldown[side]) {
                invalid.tier = .high;
                try expectError(error.HighTierOnCooldown, game.play(invalid, seed));
            } else if (observe and left[side] == 0) {
                invalid.observe = true;
                try expectError(error.NoObservations, game.play(invalid, seed));
            } else if (i != 0 and s.value(bool)) {
                invalid.coord = coord(vacant[s.index(i) + area - i], size);
                try expectError(error.Occupied, game.play(invalid, seed));
            } else {
                invalid.coord.x = s.valueRangeAtMost(u8, config.board_size, 255);
                try expectError(error.OutOfBounds, game.play(invalid, seed));
            }
            try expectEqual(before, game);
        }

        const result = try game.play(move, seed);
        try expectEqual(rules.Placement{ .player = player, .move = move }, result.placement);
        try expectEqual(result.placement, game.last_move);
        try expect(!game.canPlaceAt(point));
        pieces[index] = .{ .player = player, .tier = move.tier };
        cooldown[side] = move.tier == .high;
        if (move.observe) left[side] -= 1;
        for (players, 0..) |p, j| {
            try expectEqual(left[j], game.observationsLeft(p));
            try expectEqual(cooldown[j], game.isHighTierOnCooldown(p));
        }
        for (pieces[0..area], 0..) |piece, j| {
            try expectEqual(piece, game.pieceAt(coord(j, size)));
        }

        const snapshots = result.observations();
        var outcome: ?rules.Outcome = null;
        var count: usize = 0;
        const exhausted = left[0] == 0 and left[1] == 0;
        if (move.observe) {
            try expect(snapshots.len >= 1);
            outcome = try checkObservation(&snapshots[0], pieces[0..area], player, true);
            count += 1;
            // First even turn strictly after the last active observation, capped by the board.
            if (exhausted) auto_turn = @min(area, (turn / 2 + 1) * 2);
        }
        if (outcome == null and turn == auto_turn) {
            if (turn < area) try expect(exhausted and player == .white);
            try expect(snapshots.len > count);
            outcome = try checkObservation(&snapshots[count], pieces[0..area], player, false);
            count += 1;
        }
        try expectEqual(count, snapshots.len);
        try expectEqual(outcome, game.outcome());
        if (outcome) |final| {
            try expectEqual(rules.Phase{ .finished = final }, game.phase);
            try expectEqual(player, game.current_player);
            try expect(!game.canObserve() and !game.canPlayTier(.low) and !game.canPlayTier(.high));
            try expectError(error.GameOver, game.play(move, seed));
            return;
        }
        if (exhausted) {
            try expectEqual(rules.Phase{ .endgame = @intCast(auto_turn - turn) }, game.phase);
        } else {
            try expect(game.phase == .playing);
        }
    }
    return error.UnfinishedGame;
}

//======================================================================================================================
// Offscreen tests
//======================================================================================================================
test "512 complete games with random legal moves preserve all turn and observation invariants" {
    defer rules.deinit();
    var prng = std.Random.DefaultPrng.init(0x3716_fa55_9841_fa19);
    const rng = prng.random();
    for (0..512) |i| {
        const config: rules.Config = if (i % 2 == 0) .default else .{
            .board_size = rng.intRangeAtMost(u8, 5, rules.max_board_size),
            .observations_per_player = rng.intRangeAtMost(u8, 1, 6),
            .high_prob = rng.intRangeAtMost(u8, 80, 100),
            .low_prob = rng.intRangeAtMost(u8, 0, 79),
        };
        try playGame(config, rng, null);
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "fuzz complete move sequences with rejected attempts between legal turns" {
    defer rules.deinit();
    // Smith consumes one little-endian u64 per integer or boolean when replaying the corpus.
    const early = [_]u64{ 7, 1, 42, 0, 1, 1, 7, 0, 1, 1, 1, 0, 7, 1, 1, 3, 0, 1 };
    const late = [_]u64{ 19, 3, 99, 360, 0, 0, 255, 15, 1, 0, 1, 0 };
    try std.testing.fuzz({}, fuzzGame, .{ .corpus = &.{ std.mem.asBytes(&early), std.mem.asBytes(&late) } });
}

//----------------------------------------------------------------------------------------------------------------------
test "replay 128 generated fuzz inputs even on targets without native fuzzing" {
    defer rules.deinit();
    var prng = std.Random.DefaultPrng.init(0x869d_b2b2_dba1_371f);
    const rng = prng.random();
    // Three game parameters, then at most five draws per move. Smith defaults out-of-range words to
    // the minimum, so give both boolean choices and legal board indices substantial probability.
    var words: [3 + 5 * rules.max_board_size * rules.max_board_size][8]u8 = undefined;
    for (0..128) |_| {
        const size = rng.intRangeAtMost(u64, 5, rules.max_board_size);
        std.mem.writeInt(u64, &words[0], size, .little);
        std.mem.writeInt(u64, &words[1], rng.intRangeAtMost(u64, 1, 8), .little);
        std.mem.writeInt(u64, &words[2], rng.int(u64), .little);
        for (words[3..]) |*word| {
            const value = if (rng.boolean()) rng.uintLessThan(u64, size * size) else @intFromBool(rng.boolean());
            std.mem.writeInt(u64, word, value, .little);
        }
        var smith: std.testing.Smith = .{ .in = std.mem.asBytes(&words) };
        try fuzzGame({}, &smith);
    }
}

//----------------------------------------------------------------------------------------------------------------------
fn fuzzGame(_: void, smith: *std.testing.Smith) !void {
    const config: rules.Config = .{
        .board_size = smith.valueRangeAtMost(u8, 5, rules.max_board_size),
        .observations_per_player = smith.valueRangeAtMost(u8, 1, 8),
    };
    var prng = std.Random.DefaultPrng.init(smith.value(u64));
    try playGame(config, prng.random(), smith);
}
