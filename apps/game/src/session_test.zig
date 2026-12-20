const std = @import("std");
const rules = @import("rules");
const protocol = @import("protocol.zig");
const session = @import("session.zig");

//----------------------------------------------------------------------------------------------------------------------
const Session = session.Session;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;

//======================================================================================================================
// Hotseat play and observation playback
//======================================================================================================================
fn move(x: u8, y: u8, tier: rules.Tier, observe: bool) rules.Move {
    return .{ .coord = .{ .x = x, .y = y }, .tier = tier, .observe = observe };
}

//----------------------------------------------------------------------------------------------------------------------
test "hotseat observes for five seconds or until skipped and keeps a separate 90% cooldown per player" {
    defer rules.deinit();
    var game: Session = .{};
    defer game.leave();
    try game.startLocal(.default, 42);
    try expectEqual(.local_hotseat, game.mode);
    try expect(game.canSubmitMove());
    try game.submitMove(move(0, 0, .high, true));
    try expectEqual(.revealing, game.state);
    try expectEqual(5.0, game.reveal.remaining);
    try expectEqual(.active, game.observation().?.kind);
    try expectEqual(null, game.observation().?.outcome);
    try expect(!game.canSubmitMove());
    const white = move(1, 0, .high, true);
    try expectError(error.NotPlaying, game.submitMove(white));
    game.tick(4.75);
    try expectEqual(0.25, game.reveal.remaining);
    try expectEqual(.revealing, game.state);
    game.tick(0.25);
    try expectEqual(.playing, game.state);
    try expect(game.observation() == null);
    try expectEqual(.white, game.match.current_player);
    try expectEqual(.high, game.match.pieceAt(.{ .x = 0, .y = 0 }).?.tier);

    try game.submitMove(white);
    game.requestSkipReveal();
    try expectEqual(.playing, game.state);
    try expect(game.observation() == null);
    try expectEqual(.black, game.match.current_player);
    try expectError(error.HighTierOnCooldown, game.submitMove(move(2, 0, .high, false)));
    try game.submitMove(move(2, 0, .low, false));
    try expectError(error.HighTierOnCooldown, game.submitMove(move(3, 0, .high, false)));
    try game.submitMove(move(3, 0, .low, false));
    try game.submitMove(move(4, 0, .high, false));
    try expectEqual(5, game.turn_seq);
}

//----------------------------------------------------------------------------------------------------------------------
test "hotseat exhausts both budgets, plays two extra placements and holds the automatic draw until restart" {
    defer rules.deinit();
    var game: Session = .{};
    defer game.leave();
    const config: rules.Config = .{ .observations_per_player = 1 };
    try game.startLocal(config, 23);
    for (0..2) |x| {
        try game.submitMove(move(@intCast(x), 0, .low, true));
        game.requestSkipReveal();
    }
    try expectEqual(2, game.match.phase.endgame);
    try expectError(error.NoObservations, game.submitMove(move(2, 0, .low, true)));
    try game.submitMove(move(2, 0, .low, false));
    try expectEqual(1, game.match.phase.endgame);
    try game.submitMove(move(3, 0, .low, false));
    try expectEqual(.finished, game.state);
    try expectError(error.NotPlaying, game.submitMove(move(4, 0, .low, false)));
    game.tick(60);
    game.requestSkipReveal();
    try expectEqual(.endgame_auto, game.observation().?.kind);
    try expectEqual(.no_lines, game.observation().?.outcome.?.draw);
    try game.restartLocal();
    try expectEqual(.playing, game.state);
    try expectEqual(0, game.turn_seq);
    try expectEqual(try rules.Match.init(config), game.match);
    try expect(game.observation() == null and game.last_turn == null);
}

//----------------------------------------------------------------------------------------------------------------------
test "the 169th placement shows the unresolved active collapse before the final automatic snapshot" {
    defer rules.deinit();
    var game: Session = .{};
    defer game.leave();
    // Invert low stones in alternating paired rows to prevent lines in all four directions.
    // With this seed the last (high) stone rolls 22 and 95 on the two successive collapses.
    try game.startLocal(.{ .low_prob = 0 }, 3);
    const columns = [_]u8{ 0, 2, 1, 3, 4, 6, 5, 7, 8, 10, 9, 11, 12 };
    for (0..13) |y| {
        for (columns) |x| {
            const last = x == 12 and y == 12;
            try game.submitMove(move(x, @intCast(y), if (last) .high else .low, last));
        }
    }
    try expectEqual(169, game.turn_seq);
    try expectEqual(2, game.last_turn.?.observations().len);
    try expect(game.match.phase == .finished);
    try expectEqual(.revealing, game.state);
    try expectEqual(0, game.reveal.snapshot_index);
    try expectEqual(.active, game.observation().?.kind);
    try expectEqual(null, game.observation().?.outcome);
    try expectEqual(.black, game.observation().?.colorAt(.{ .x = 12, .y = 12 }));
    game.requestSkipReveal();
    try expectEqual(.finished, game.state);
    try expectEqual(1, game.reveal.snapshot_index);
    try expectEqual(.endgame_auto, game.observation().?.kind);
    try expectEqual(.no_lines, game.observation().?.outcome.?.draw);
    try expectEqual(.white, game.observation().?.colorAt(.{ .x = 12, .y = 12 }));
}

//======================================================================================================================
// Loopback test harness
//======================================================================================================================
const Pair = struct {
    const Event = enum { synced, playing, rejected, host_skipped, client_skipped, disconnected };

    host: Session = .{},
    client: Session = .{},

    fn close(self: *Pair) void {
        self.client.leave();
        self.host.leave();
    }

    fn connect(self: *Pair, pref: session.SidePreference, config: rules.Config) !void {
        try self.host.startHost(0, pref, config);
        try self.join();
    }

    fn join(self: *Pair) !void {
        try expectEqual(.listening, self.host.state);
        try expect(self.host.boundPort() != 0);
        var buf: [32]u8 = undefined;
        const address = try std.fmt.bufPrint(&buf, "127.0.0.1:{d}", .{self.host.boundPort()});
        try self.client.startJoin(address);
        try self.waitFor(.synced);
        try expectEqual(.playing, self.host.state);
        try expectEqual(.lan_host, self.host.mode);
        try expectEqual(.lan_client, self.client.mode);
        try expectEqual(self.host.local_color.?.other(), self.client.local_color);
        try expectEqual(self.host.match.config, self.client.match.config);
        try expectEqual(self.host.stateHash(), self.client.stateHash());
    }

    // Let the OS deliver packets without advancing the session clocks.
    fn waitFor(self: *Pair, event: Event) !void {
        for (0..1000) |i| {
            self.host.tick(0);
            self.client.tick(0);
            const disconnected = self.host.state == .disconnected or self.client.state == .disconnected;
            if (disconnected and event != .disconnected) {
                std.debug.print("Unexpected disconnect: {s} {s}\n", .{
                    self.host.disconnect_reason,
                    self.client.disconnect_reason,
                });
                return error.UnexpectedDisconnect;
            }
            const ready = switch (event) {
                .synced => self.host.state == self.client.state and self.host.match_id == self.client.match_id and
                    self.host.turn_seq == self.client.turn_seq and !self.client.pending_move and
                    (self.host.state == .playing or self.host.state == .revealing or self.host.state == .finished),
                .playing => self.host.state == .playing and self.client.state == .playing,
                .rejected => self.client.last_rejection != null,
                .host_skipped => self.client.reveal.remote_skipped,
                .client_skipped => self.host.reveal.remote_skipped,
                .disconnected => disconnected,
            };
            if (ready) return;
            if (i >= 8) try std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake);
        }
        return error.LoopbackTimeout;
    }

    // Send deliberately invalid requests below the client's normal preflight checks.
    fn expectRejected(self: *Pair, id: u32, seq: u16, placement: rules.Move, reason: protocol.RejectReason) !void {
        const socket = &self.client.connection.client;
        try socket.send(.{ .move_request = .{ .match_id = id, .turn_seq = seq, .move = placement } });
        for (0..1000) |i| {
            self.host.tick(0);
            try socket.tick(0);
            if (try socket.receive()) |message| {
                try expect(message == .move_rejected);
                try expectEqual(id, message.move_rejected.match_id);
                try expectEqual(seq, message.move_rejected.turn_seq);
                try expectEqual(reason, message.move_rejected.reason);
                try expectEqual(self.client.stateHash(), self.host.stateHash());
                return;
            }
            if (i >= 8) try std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake);
        }
        return error.LoopbackTimeout;
    }

    fn play(self: *Pair, placement: rules.Move) !void {
        const seq = self.host.turn_seq + 1;
        const host_turn = self.host.match.current_player == self.host.local_color.?;
        try expectEqual(host_turn, self.host.canSubmitMove());
        try expectEqual(!host_turn, self.client.canSubmitMove());
        const actor = if (host_turn) &self.host else &self.client;
        try actor.submitMove(placement);
        try self.waitFor(.synced);
        try expectEqual(seq, self.host.turn_seq);
        try expectEqual(placement, self.client.match.last_move.?.move);
        try expectEqual(self.host.match, self.client.match);
        try expectEqual(self.host.stateHash(), self.client.stateHash());
        if (self.host.observation()) |snapshot| {
            const remote = self.client.observation().?;
            try expectEqual(snapshot.colors, remote.colors);
            try expectEqual(snapshot.outcome, remote.outcome);
            try std.testing.expectEqualSlices(rules.WinningLine, snapshot.winningLines(), remote.winningLines());
        }
    }
};

//======================================================================================================================
// LAN play
//======================================================================================================================
test "loopback handshake honors the host side preference and lobby changes" {
    defer rules.deinit();
    for ([_]session.SidePreference{ .black, .white, .random }) |pref| {
        var pair: Pair = .{};
        defer pair.close();
        try pair.connect(pref, .{ .board_size = 9, .observations_per_player = 2 });
        switch (pref) {
            .black => try expectEqual(.black, pair.host.local_color.?),
            .white => try expectEqual(.white, pair.host.local_color.?),
            .random => try expect(pair.host.local_color != null),
        }
        try pair.play(move(0, 0, .low, false));
    }
    var pair: Pair = .{};
    defer pair.close();
    try pair.host.startHost(0, .black, .default);
    try pair.host.setSidePreference(.white);
    try pair.join();
    try expectEqual(.white, pair.host.local_color.?);
}

//----------------------------------------------------------------------------------------------------------------------
test "loopback rejects illegal moves and duplicate requests without advancing either board" {
    defer rules.deinit();
    var pair: Pair = .{};
    defer pair.close();
    try pair.connect(.black, .default);
    const first = move(0, 0, .high, false);
    try expectError(error.NotYourTurn, pair.client.submitMove(first));
    try expectError(error.OutOfBounds, pair.host.submitMove(move(13, 0, .low, false)));
    try pair.play(first);
    const second = move(1, 0, .high, false);
    try expectError(error.NotYourTurn, pair.host.submitMove(second));
    try expectError(error.Occupied, pair.client.submitMove(first));
    try pair.client.submitMove(second);
    try expect(pair.client.pending_move and !pair.client.canSubmitMove());
    try expectError(error.MovePending, pair.client.submitMove(second));
    try expectEqual(1, pair.client.turn_seq);
    try expect(pair.client.match.pieceAt(second.coord) == null);
    try pair.waitFor(.synced);
    try expectEqual(2, pair.client.turn_seq);
    try expectError(error.HighTierOnCooldown, pair.host.submitMove(move(2, 0, .high, false)));
    try pair.play(move(2, 0, .low, false));
    try expectError(error.HighTierOnCooldown, pair.client.submitMove(move(3, 0, .high, false)));
    try pair.play(move(3, 0, .low, false));
    try expectEqual(4, pair.host.turn_seq);
}

//----------------------------------------------------------------------------------------------------------------------
test "loopback reveals identical colors and requires both skips in either order" {
    defer rules.deinit();
    var pair: Pair = .{};
    defer pair.close();
    try pair.connect(.black, .default);
    for (0..2) |x| {
        try pair.play(move(@intCast(x), 0, .high, true));
        try expectEqual(.revealing, pair.host.state);
        try expect(!pair.host.canSubmitMove() and !pair.client.canSubmitMove());
        const first = if (x == 0) &pair.client else &pair.host;
        const second = if (x == 0) &pair.host else &pair.client;
        first.requestSkipReveal();
        try pair.waitFor(if (x == 0) .client_skipped else .host_skipped);
        try expect(first.reveal.local_skipped and !second.reveal.local_skipped);
        pair.host.tick(1);
        pair.client.tick(1);
        try expectEqual(.revealing, pair.host.state);
        try expectEqual(.revealing, pair.client.state);
        second.requestSkipReveal();
        try pair.waitFor(.playing);
        try expect(pair.host.observation() == null and pair.client.observation() == null);
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "loopback reveal follows the host timeout and tolerates late completion after the client safety cap" {
    defer rules.deinit();
    var pair: Pair = .{};
    defer pair.close();
    try pair.connect(.black, .default);
    try pair.play(move(0, 0, .low, true));
    pair.client.tick(5.25);
    try expectEqual(.revealing, pair.client.state);
    pair.client.tick(0.25);
    try expectEqual(.playing, pair.client.state);

    // The host's clock is still at zero. An early request must be rejected without consuming the turn.
    const next = move(1, 0, .low, true);
    try pair.client.submitMove(next);
    try pair.waitFor(.rejected);
    try expectEqual(.busy, pair.client.last_rejection.?);
    try expect(pair.client.canSubmitMove());
    try expectEqual(1, pair.host.turn_seq);
    try expectEqual(pair.host.stateHash(), pair.client.stateHash());
    pair.host.tick(5);
    try pair.play(next);
    try expectEqual(null, pair.client.last_rejection);
    pair.host.tick(5);
    try pair.waitFor(.playing);
}

//----------------------------------------------------------------------------------------------------------------------
test "loopback retains both winning lines and rematches with swapped or unchanged colors" {
    defer rules.deinit();
    var pair: Pair = .{};
    defer pair.close();
    const config: rules.Config = .{ .low_prob = 0 };
    try pair.connect(.black, config);
    for ([_]bool{ true, false }) |swap| {
        for (0..5) |x| {
            try pair.play(move(@intCast(x), 0, .low, false));
            try pair.play(move(@intCast(x), 1, .low, x == 4));
        }
        try expectEqual(.finished, pair.host.state);
        const final = pair.host.observation().?;
        try expectEqual(.active, final.kind);
        try expectEqual(2, final.winningLines().len);
        try expectEqual(.white, final.outcome.?.win.winner);
        try expectEqual(.active_priority, final.outcome.?.win.reason);
        const color = pair.host.local_color.?;
        const id = pair.host.match_id;
        try pair.host.hostRematch(swap);
        try pair.waitFor(.synced);
        try expectEqual(.playing, pair.host.state);
        try expectEqual(id + 1, pair.client.match_id);
        try expectEqual(if (swap) color.other() else color, pair.host.local_color.?);
        try expectEqual(pair.host.local_color.?.other(), pair.client.local_color.?);
        try expectEqual(0, pair.client.turn_seq);
        try expectEqual(try rules.Match.init(config), pair.client.match);
        try expect(pair.host.observation() == null and pair.client.observation() == null);
        try expectEqual(pair.host.stateHash(), pair.client.stateHash());
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "loopback leave by either side disconnects its peer with an ASCII reason" {
    defer rules.deinit();
    for ([_]bool{ true, false }) |host_leaves| {
        var pair: Pair = .{};
        defer pair.close();
        try pair.connect(.black, .default);
        const departing = if (host_leaves) &pair.host else &pair.client;
        const peer = if (host_leaves) &pair.client else &pair.host;
        departing.leave();
        try expectEqual(.menu, departing.mode);
        try expectEqual(.idle, departing.state);
        try pair.waitFor(.disconnected);
        try expectEqual(.disconnected, peer.state);
        try expect(peer.disconnect_reason.len > 0);
        for (peer.disconnect_reason) |byte| try expect(std.ascii.isPrint(byte));
        peer.leave();
        try expectEqual(.menu, peer.mode);
        try expectEqual(.idle, peer.state);
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "loopback plays both snapshots on the last cell and keeps the result after disconnect" {
    defer rules.deinit();
    var pair: Pair = .{};
    defer pair.close();
    try pair.connect(.white, .{ .board_size = 5, .low_prob = 0 });
    for (0..5) |y| {
        for ([_]u8{ 0, 2, 1, 3, 4 }) |x| try pair.play(move(x, @intCast(y), .low, x == 4 and y == 4));
    }
    try expectEqual(2, pair.host.last_turn.?.observations().len);
    try expectEqual(.active, pair.client.observation().?.kind);
    try expectError(error.NotFinished, pair.host.hostRematch(true));
    pair.client.requestSkipReveal();
    pair.host.requestSkipReveal();
    try pair.waitFor(.synced);
    try expectEqual(.finished, pair.client.state);
    try expectEqual(.endgame_auto, pair.host.observation().?.kind);
    try expectEqual(.no_lines, pair.client.observation().?.outcome.?.draw);
    pair.host.leave();
    try pair.waitFor(.disconnected);
    try expectEqual(.endgame_auto, pair.client.observation().?.kind);
    pair.client.leave();
    try expect(pair.client.observation() == null);
}

//======================================================================================================================
// Host validation and connection failures
//======================================================================================================================
test "host rejects stale, out-of-turn and illegal wire requests before accepting a valid move" {
    defer rules.deinit();
    var pair: Pair = .{};
    defer pair.close();
    try pair.connect(.black, .default);
    const first = move(0, 0, .high, false);
    const id = pair.host.match_id;
    try pair.expectRejected(id, 1, first, .wrong_turn);
    try pair.play(first);
    try pair.expectRejected(id - 1, 2, first, .wrong_match);
    try pair.expectRejected(id, 1, first, .wrong_turn);
    try pair.expectRejected(id, 2, first, .occupied);
    try pair.expectRejected(id, 2, move(255, 0, .low, true), .out_of_bounds);
    try pair.play(move(1, 0, .high, true));
    try expectEqual(2, pair.host.turn_seq);
}

//----------------------------------------------------------------------------------------------------------------------
test "client disconnects on a bad commit hash and never publishes the unverified turn" {
    defer rules.deinit();
    var pair: Pair = .{};
    defer pair.close();
    try pair.connect(.black, .default);
    const first = move(0, 0, .high, true);
    const before = pair.client.stateHash();
    var match = pair.host.match;
    const result = try match.play(first, 42);
    try pair.host.connection.host.send(.{ .turn_commit = .{
        .match_id = pair.host.match_id,
        .turn_seq = 1,
        .player = .black,
        .move = first,
        .rng_seed = 42,
        .state_hash = protocol.computeStateHash(&match, &result) ^ 1,
    } });
    try pair.waitFor(.disconnected);
    try expectEqual(.disconnected, pair.client.state);
    try expect(std.mem.find(u8, pair.client.disconnect_reason, "hash mismatch") != null);
    try expectEqual(0, pair.client.turn_seq);
    try expectEqual(before, pair.client.stateHash());
    try expect(pair.client.last_turn == null and !pair.client.canSubmitMove());
}

//----------------------------------------------------------------------------------------------------------------------
test "silent opponent times out and the session can immediately start another game" {
    defer rules.deinit();
    var pair: Pair = .{};
    defer pair.close();
    try pair.connect(.black, .default);
    pair.host.tick(8);
    try expectEqual(.disconnected, pair.host.state);
    try expect(std.mem.find(u8, pair.host.disconnect_reason, "timed out") != null);
    try expectEqual(0, pair.host.boundPort());
    try pair.host.startLocal(.default, null);
    try expectEqual(.playing, pair.host.state);
    try expectEqual(0, pair.host.disconnect_reason.len);
    try expect(pair.host.canSubmitMove());
}
