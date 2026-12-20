const std = @import("std");
const rules = @import("rules");
const protocol = @import("protocol.zig");

//----------------------------------------------------------------------------------------------------------------------
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;
const Message = protocol.Message;
const encode = protocol.encode;
const decode = protocol.decode;
const computeStateHash = protocol.computeStateHash;

//======================================================================================================================
// Wire contract
//======================================================================================================================
const move: rules.Move = .{ .coord = .{ .x = 4, .y = 7 }, .tier = .low, .observe = true };

//----------------------------------------------------------------------------------------------------------------------
const commit: Message = .{ .turn_commit = .{
    .match_id = 0x12345678,
    .turn_seq = 0x0102,
    .player = .white,
    .move = move,
    .rng_seed = 0x0123456789abcdef,
    .state_hash = 0xfedcba9876543210,
} };

//----------------------------------------------------------------------------------------------------------------------
test "v1 frame lengths exclude message tags and all multi-byte fields use network order" {
    var buf: [protocol.max_frame_len]u8 = undefined;
    const hello: Message = .{ .hello = .{ .protocol_version = protocol.protocol_version } };
    try std.testing.expectEqualSlices(u8, &.{ 0, 2, 1, 0, 1 }, try encode(hello, &buf));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 8 }, try encode(.heartbeat, &buf));
    const expected = [_]u8{
        0,    27,   4,    0x12, 0x34, 0x56, 0x78, 1,    2,    1,
        4,    7,    1,    1,    0x01, 0x23, 0x45, 0x67, 0x89, 0xab,
        0xcd, 0xef, 0xfe, 0xdc, 0xba, 0x98, 0x76, 0x54, 0x32, 0x10,
    };
    try expectEqual(expected.len, buf.len);
    try std.testing.expectEqualSlices(u8, &expected, try encode(commit, &buf));
}

//----------------------------------------------------------------------------------------------------------------------
test "all messages decode incrementally and leave the next frame untouched" {
    defer rules.deinit();
    const reveal: protocol.Reveal = .{ .match_id = 17, .turn_seq = 169, .snapshot_index = 1 };
    const messages = [_]Message{
        .{ .hello = .{ .protocol_version = protocol.protocol_version } },
        .{ .match_start = .{
            .match_id = 17,
            .config = .{ .board_size = 15, .observations_per_player = 4, .high_prob = 99, .low_prob = 1 },
            .host_color = .white,
            .client_color = .black,
        } },
        .{ .move_request = .{ .match_id = 17, .turn_seq = 168, .move = move } },
        commit,
        .{ .move_rejected = .{ .match_id = 17, .turn_seq = 168, .reason = .occupied } },
        .{ .reveal_skip = reveal },
        .{ .reveal_done = reveal },
        .heartbeat,
        .{ .leave = .{ .reason = .desync } },
    };
    for (messages) |message| {
        var buf: [protocol.max_frame_len * 2]u8 = undefined;
        const bytes = try encode(message, &buf);
        for (0..bytes.len) |split| try expect(try decode(bytes[0..split]) == null);
        try expectError(error.BufferTooSmall, encode(message, buf[0 .. bytes.len - 1]));
        const next = try encode(commit, buf[bytes.len..]);
        const stream = buf[0 .. bytes.len + next.len];
        const frame = (try decode(stream)).?;
        try expectEqual(bytes.len, frame.len);
        try expectEqual(message, frame.message);
        try expectEqual(commit, (try decode(stream[frame.len..])).?.message);
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "reject impossible lengths, unknown tags, incompatible versions and malformed payloads" {
    defer rules.deinit();
    try expectError(error.InvalidLength, decode(&.{ 0xff, 0xff, 8 }));
    try expectError(error.InvalidLength, decode(&.{ 0, 1, 1 }));
    try expectError(error.InvalidMessage, decode(&.{ 0, 0, 0xff }));
    try expectError(error.UnsupportedVersion, decode(&.{ 0, 2, 1, 0, 2 }));
    try expectError(error.InvalidMessage, decode(&.{ 0, 1, 9, 0xff }));
    try expectError(error.InvalidMessage, decode(&.{ 0, 7, 6, 0, 0, 0, 1, 0, 1, 2 }));
    try expectError(error.InvalidMessage, decode(&.{ 0, 10, 2, 0, 0, 0, 1, 13, 3, 90, 70, 0, 0 }));
    try expectError(error.InvalidMessage, decode(&.{ 0, 10, 2, 0, 0, 0, 1, 13, 3, 70, 90, 0, 1 }));
    for ([_]usize{ 9, 12, 13 }) |index| {
        var buf: [protocol.max_frame_len]u8 = undefined;
        _ = try encode(commit, &buf);
        buf[index] = 2;
        try expectError(error.InvalidMessage, decode(&buf));
    }
}

//======================================================================================================================
// Turn replay and hashing
//======================================================================================================================
test "v1 replay pins the initial board hash and the state hashes of both TypeScript bridge vectors" {
    defer rules.deinit();
    const game = try rules.Match.init(.default);
    try expectEqual(0x05dc58cbac40e87e, computeStateHash(&game, null));

    // Recreate the twelve low stones from libs/rules/test/bridge-vectors.json in placement order.
    var opening = try rules.Match.init(.{ .board_size = 5 });
    for (2..14) |i| {
        const coord: rules.Coord = .{ .x = @intCast(i % 5), .y = @intCast(i / 5) };
        _ = try opening.play(.{ .coord = coord, .tier = .low }, 0);
    }
    const observe: rules.Move = .{ .coord = .{ .x = 4, .y = 2 }, .tier = .low, .observe = true };
    const vectors = [_]struct { seed: u64, lines: u16, hash: u64 }{
        .{ .seed = 0x0123456789abcdef, .lines = 1, .hash = 0x7983de3256bb00ce },
        .{ .seed = 0xffffffffffffffff, .lines = 0, .hash = 0xd2ca82d299e184ab },
    };
    for (vectors) |vector| {
        var match = opening;
        const turn = try match.play(observe, vector.seed);
        try expectEqual(1, turn.snapshot_count);
        try expectEqual(vector.lines, turn.snapshots[0].line_count);
        try expectEqual(vector.hash, computeStateHash(&match, &turn));
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "the same turn seed reproduces collapsed colors and the complete state hash" {
    defer rules.deinit();
    var host = try rules.Match.init(.default);
    var client = host;
    const seed = commit.turn_commit.rng_seed;
    const turn = try host.play(move, seed);
    var replay = try client.play(move, seed);
    const hash = computeStateHash(&host, &turn);
    try expectEqual(turn.snapshots[0].colors, replay.snapshots[0].colors);
    try expectEqual(hash, computeStateHash(&client, &replay));
    try expect(hash != computeStateHash(&client, null));

    replay.snapshots[1] = replay.snapshots[0];
    replay.snapshots[0].lines[0] = .{
        .color = .black,
        .start = .{ .x = 0, .y = 0 },
        .end = .{ .x = 4, .y = 0 },
        .len = 5,
    };
    try expectEqual(hash, computeStateHash(&client, &replay));
    replay.snapshots[0].line_count = 1;
    try expect(hash != computeStateHash(&client, &replay));
    replay.snapshots[0].line_count = 0;
    replay.snapshot_count = 2;
    replay.snapshots[1].kind = .endgame_auto;
    replay.snapshots[1].outcome = .{ .draw = .no_lines };
    const both = computeStateHash(&client, &replay);
    try expect(hash != both);
    for (&replay.snapshots) |*snapshot| {
        const color = &snapshot.colors[move.coord.y][move.coord.x];
        color.* = color.*.?.other();
        try expect(both != computeStateHash(&client, &replay));
        color.* = color.*.?.other();
    }
    replay.snapshots[1].outcome = .{ .draw = .both_colors };
    try expect(both != computeStateHash(&client, &replay));
}

//----------------------------------------------------------------------------------------------------------------------
test "state hash distinguishes cell positions, player budgets, cooldowns and phases" {
    defer rules.deinit();
    const initial = try rules.Match.init(.default);
    const hash = computeStateHash(&initial, null);
    var game = initial;
    game.players.getPtr(.white).observations_left -= 1;
    try expect(hash != computeStateHash(&game, null));
    game = initial;
    game.players.getPtr(.black).high_on_cooldown = true;
    try expect(hash != computeStateHash(&game, null));
    game = initial;
    game.phase = .{ .endgame = 1 };
    try expect(hash != computeStateHash(&game, null));
    game.phase = .{ .finished = .{ .win = .{ .winner = .black, .reason = .active_priority } } };
    try expect(hash != computeStateHash(&game, null));
    game = initial;
    game.board[0][0] = .{ .player = .white, .tier = .high };
    const placed = computeStateHash(&game, null);
    game.board[0][1] = game.board[0][0];
    game.board[0][0] = null;
    try expect(placed != computeStateHash(&game, null));
}

//======================================================================================================================
// Lobby address parsing
//======================================================================================================================
test "IPv4 accepts a default or explicit decimal port and rejects invalid addresses" {
    const parse = protocol.parseHostPort;
    const addr = try parse("192.168.1.9", protocol.default_port);
    try expectEqual([4]u8{ 192, 168, 1, 9 }, addr.ip);
    try expectEqual(27015, addr.port);
    try expectEqual(8080, (try parse("127.0.0.1", 8080)).port);
    try expectEqual(65535, (try parse("127.0.0.1:65535", 8080)).port);
    for ([_][]const u8{ "", "localhost", "127.1", "256.1.2.3", "1.2.3.4.5", "192.168.001.1" }) |bad| {
        try expectError(error.InvalidAddress, parse(bad, protocol.default_port));
    }
    for ([_][]const u8{
        "127.0.0.1:",
        "127.0.0.1:0",
        "127.0.0.1:65536",
        "127.0.0.1:-1",
        "127.0.0.1:1_2",
        "127.0.0.1:1:2",
    }) |bad| {
        try expectError(error.InvalidPort, parse(bad, protocol.default_port));
    }
}
