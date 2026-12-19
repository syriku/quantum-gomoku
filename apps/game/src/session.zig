//! Single-threaded game controller. Call tick once per frame, including in the lobby and after a win.
//! A live Session owns its sockets. Do not copy it. Call leave when returning to the menu or shutting down.
const std = @import("std");
const rules = @import("rules");
const protocol = @import("protocol.zig");
const net = @import("net.zig");

//----------------------------------------------------------------------------------------------------------------------
const Player = rules.Player;
const Message = protocol.Message;
const RejectReason = protocol.RejectReason;

//======================================================================================================================
// Lobby and playback state
//======================================================================================================================
pub const Mode = enum { menu, local_hotseat, lan_host, lan_client };

//----------------------------------------------------------------------------------------------------------------------
pub const State = enum { idle, listening, connecting, handshaking, playing, revealing, finished, disconnected };

//----------------------------------------------------------------------------------------------------------------------
pub const SidePreference = enum { black, white, random };

//----------------------------------------------------------------------------------------------------------------------
pub const Reveal = struct {
    pub const duration = 5.0;
    pub const client_limit = 5.5;

    snapshot_index: u8 = 0,
    remaining: f64 = 0,
    local_skipped: bool = false,
    remote_skipped: bool = false,
    elapsed: f64 = 0,
};

//----------------------------------------------------------------------------------------------------------------------
const Connection = union(enum) {
    none,
    host: net.HostServer,
    client: net.ClientSocket,

    fn close(self: *Connection, reason: ?protocol.LeaveReason) void {
        switch (self.*) {
            .none => return,
            inline else => |*socket| {
                if (reason) |why| {
                    if (socket.connected()) socket.send(.{ .leave = .{ .reason = why } }) catch {};
                }
                socket.close();
            },
        }
        self.* = .none;
    }
};

//======================================================================================================================
// Game session
//======================================================================================================================
pub const Session = struct {
    mode: Mode = .menu,
    state: State = .idle,
    match: rules.Match = rules.Match.init(.default) catch unreachable,
    match_id: u32 = 0,
    /// Committed placements. Requests and commits name the next turn, starting at one.
    turn_seq: u16 = 0,
    last_turn: ?rules.TurnResult = null,
    reveal: Reveal = .{},

    side_pref: SidePreference = .random,
    local_color: ?Player = null,
    pending_move: bool = false,
    last_rejection: ?RejectReason = null,
    disconnect_reason: []const u8 = "",

    connection: Connection = .none,
    requested_move: rules.Move = undefined,
    local_seeds: std.Random.SplitMix64 = .init(0),

    /// Pass null for fresh entropy, or a fixed seed for reproducible local games.
    pub fn startLocal(self: *Session, config: rules.Config, seed: ?u64) !void {
        const match = try rules.Match.init(config);
        self.leave();
        self.mode = .local_hotseat;
        self.local_seeds = .init(seed orelse randomSeed());
        self.beginMatch(match, 1, null);
    }

    pub fn restartLocal(self: *Session) !void {
        if (self.mode != .local_hotseat) return error.NotLocal;
        self.beginMatch(try rules.Match.init(self.match.config), self.match_id +% 1, null);
    }

    pub fn startHost(self: *Session, port: u16, side_pref: SidePreference, config: rules.Config) !void {
        const match = try rules.Match.init(config);
        self.leave();
        self.mode = .lan_host;
        self.state = .listening;
        self.side_pref = side_pref;
        self.match = match;
        const socket = net.HostServer.init(port) catch |err| {
            self.disconnect(err);
            return err;
        };
        self.connection = .{ .host = socket };
    }

    pub fn setSidePreference(self: *Session, side_pref: SidePreference) !void {
        if (self.mode != .lan_host or (self.state != .listening and self.state != .handshaking)) {
            return error.NotInLobby;
        }
        self.side_pref = side_pref;
    }

    pub fn boundPort(self: *const Session) u16 {
        return if (self.connection == .host) self.connection.host.boundPort() else 0;
    }

    pub fn startJoin(self: *Session, address: []const u8) !void {
        const peer = try protocol.parseHostPort(address, protocol.default_port);
        self.leave();
        self.mode = .lan_client;
        self.state = .connecting;
        const socket = net.ClientSocket.init(peer.ip, peer.port) catch |err| {
            self.disconnect(err);
            return err;
        };
        self.connection = .{ .client = socket };
    }

    pub fn hostRematch(self: *Session, swap_sides: bool) !void {
        if (self.mode != .lan_host) return error.NotHost;
        if (self.state != .finished) return error.NotFinished;
        const color = self.local_color.?;
        try self.startHostedMatch(if (swap_sides) color.other() else color);
    }

    pub fn leave(self: *Session) void {
        self.connection.close(.left);
        self.* = .{};
    }

    pub fn tick(self: *Session, dt: f64) void {
        if (self.state == .disconnected) return;
        const seconds = if (std.math.isFinite(dt)) @max(0, dt) else 0;
        // Time since the previous frame belongs only to the snapshot already on screen.
        if (self.state == .revealing) {
            self.reveal.elapsed += seconds;
            self.reveal.remaining = @max(0, Reveal.duration - self.reveal.elapsed);
        }
        switch (self.connection) {
            .none => {},
            inline else => |*socket| self.poll(socket, seconds) catch |err| {
                self.disconnect(err);
                return;
            },
        }
        if (self.state != .revealing) return;
        if (self.mode == .lan_client) {
            if (self.reveal.elapsed >= Reveal.client_limit) self.advanceReveal();
        } else if (self.reveal.remaining == 0) {
            self.finishReveal();
        }
    }

    pub fn canSubmitMove(self: *const Session) bool {
        return self.state == .playing and !self.pending_move and
            (self.mode == .local_hotseat or self.local_color == self.match.current_player);
    }

    pub fn submitMove(self: *Session, move: rules.Move) !void {
        if (self.state != .playing) return error.NotPlaying;
        if (self.pending_move) return error.MovePending;
        if (!self.canSubmitMove()) return error.NotYourTurn;
        if (self.mode != .lan_client) return self.commit(move);

        // Preflight the same UI queries available to a local player. Only the host settles a turn.
        if (!move.coord.inBounds(self.match.config.board_size)) return error.OutOfBounds;
        if (!self.match.canPlaceAt(move.coord)) return error.Occupied;
        if (!self.match.canPlayTier(move.tier)) return error.HighTierOnCooldown;
        if (move.observe and !self.match.canObserve()) return error.NoObservations;
        try self.send(.{ .move_request = .{
            .match_id = self.match_id,
            .turn_seq = self.turn_seq + 1,
            .move = move,
        } });
        self.pending_move = true;
        self.requested_move = move;
        self.last_rejection = null;
    }

    pub fn stateHash(self: *const Session) u64 {
        const turn = if (self.last_turn) |*result| result else null;
        return protocol.computeStateHash(&self.match, turn);
    }

    /// The match may already be finished while playing back the first of two snapshots.
    /// Draw this observation until it returns null, then draw the probability board.
    pub fn observation(self: *const Session) ?*const rules.Observation {
        if (self.state == .revealing) return &self.last_turn.?.observations()[self.reveal.snapshot_index];
        // Retain the final collapse even if the opponent disconnects on the result screen.
        if (self.match.phase != .finished) return null;
        const snapshots = self.last_turn.?.observations();
        return &snapshots[snapshots.len - 1];
    }

    pub fn requestSkipReveal(self: *Session) void {
        if (self.state != .revealing or self.reveal.local_skipped) return;
        if (self.mode == .local_hotseat) return self.advanceReveal();
        self.reveal.local_skipped = true;
        self.send(.{ .reveal_skip = self.revealId() }) catch return;
        if (self.mode == .lan_host and self.reveal.remote_skipped) self.finishReveal();
    }

    fn beginMatch(self: *Session, match: rules.Match, id: u32, color: ?Player) void {
        self.match = match;
        self.match_id = id;
        self.local_color = color;
        self.turn_seq = 0;
        self.pending_move = false;
        self.last_rejection = null;
        self.last_turn = null;
        self.reveal = .{};
        self.state = .playing;
    }

    fn startHostedMatch(self: *Session, color: Player) !void {
        const match = try rules.Match.init(self.match.config);
        const id = self.match_id +% 1;
        try self.send(.{ .match_start = .{
            .match_id = id,
            .config = match.config,
            .host_color = color,
            .client_color = color.other(),
        } });
        self.beginMatch(match, id, color);
    }

    fn commit(self: *Session, move: rules.Move) !void {
        // Rejected moves must not advance the reproducible seed stream.
        var seeds = self.local_seeds;
        const seed = if (self.mode == .local_hotseat) seeds.next() else randomSeed();
        var rng = protocol.turnRng(seed);
        const turn = try self.match.play(move, rng.random());
        self.local_seeds = seeds;
        self.recordTurn(turn);
        if (self.mode == .lan_host) {
            try self.send(.{ .turn_commit = .{
                .match_id = self.match_id,
                .turn_seq = self.turn_seq,
                .player = turn.placement.player,
                .move = move,
                .rng_seed = seed,
                .state_hash = self.stateHash(),
            } });
        }
    }

    fn recordTurn(self: *Session, turn: rules.TurnResult) void {
        self.turn_seq += 1;
        self.pending_move = false;
        self.last_rejection = null;
        self.last_turn = turn;
        self.showSnapshot(0);
    }

    fn showSnapshot(self: *Session, index: u8) void {
        const snapshots = self.last_turn.?.observations();
        self.reveal = .{};
        if (index >= snapshots.len) {
            self.state = .playing;
            return;
        }
        self.reveal.snapshot_index = index;
        if (snapshots[index].outcome != null) {
            self.state = .finished;
        } else {
            self.reveal.remaining = Reveal.duration;
            self.state = .revealing;
        }
    }

    fn revealId(self: *const Session) protocol.Reveal {
        return .{
            .match_id = self.match_id,
            .turn_seq = self.turn_seq,
            .snapshot_index = self.reveal.snapshot_index,
        };
    }

    fn finishReveal(self: *Session) void {
        if (self.mode == .lan_host) self.send(.{ .reveal_done = self.revealId() }) catch return;
        self.advanceReveal();
    }

    fn advanceReveal(self: *Session) void {
        self.showSnapshot(self.reveal.snapshot_index + 1);
    }

    fn poll(self: *Session, socket: anytype, dt: f64) !void {
        try socket.tick(dt);
        if (!socket.connected()) return;
        if (self.state == .connecting) {
            try socket.send(.{ .hello = .{ .protocol_version = protocol.protocol_version } });
            self.state = .handshaking;
        } else if (self.state == .listening) {
            self.state = .handshaking;
        }
        while (try socket.receive()) |message| {
            try self.handle(message);
            if (self.state == .disconnected) return;
        }
    }

    fn send(self: *Session, message: Message) !void {
        const result = switch (self.connection) {
            .none => error.NotConnected,
            inline else => |*socket| socket.send(message),
        };
        result catch |err| {
            self.disconnect(err);
            return err;
        };
    }

    fn handle(self: *Session, message: Message) !void {
        switch (message) {
            .heartbeat => {},
            .leave => |bye| return switch (bye.reason) {
                .left => error.PeerLeft,
                .protocol_error => error.PeerProtocolError,
                .desync => error.PeerDesync,
            },
            .hello => {
                if (self.mode != .lan_host or self.state != .handshaking) return error.UnexpectedMessage;
                const color: Player = switch (self.side_pref) {
                    .black => .black,
                    .white => .white,
                    .random => if (randomSeed() & 1 == 0) .black else .white,
                };
                try self.startHostedMatch(color);
            },
            .match_start => |start| {
                if (self.mode != .lan_client) return error.UnexpectedMessage;
                if (self.state != .handshaking and self.state != .finished) return error.UnexpectedMessage;
                if (start.match_id != self.match_id +% 1) return error.UnexpectedMessage;
                self.beginMatch(try rules.Match.init(start.config), start.match_id, start.client_color);
            },
            .move_request => |request| {
                if (self.mode != .lan_host or self.state == .handshaking) return error.UnexpectedMessage;
                if (try self.handleRequest(request)) |reason| {
                    try self.send(.{ .move_rejected = .{
                        .match_id = request.match_id,
                        .turn_seq = request.turn_seq,
                        .reason = reason,
                    } });
                }
            },
            .turn_commit => |turn| try self.replay(turn),
            .move_rejected => |reject| {
                if (self.mode != .lan_client) return error.UnexpectedMessage;
                if (self.pending_move and reject.match_id == self.match_id and reject.turn_seq == self.turn_seq + 1) {
                    self.pending_move = false;
                    self.last_rejection = reject.reason;
                }
            },
            .reveal_skip => |id| {
                // Late skips and completions may cross a timer expiry or a rematch.
                if (self.state != .revealing or !std.meta.eql(id, self.revealId())) return;
                self.reveal.remote_skipped = true;
                if (self.mode == .lan_host and self.reveal.local_skipped) self.finishReveal();
            },
            .reveal_done => |id| {
                if (self.mode != .lan_client) return error.UnexpectedMessage;
                if (self.state == .revealing and std.meta.eql(id, self.revealId())) self.advanceReveal();
            },
        }
    }

    fn handleRequest(self: *Session, request: @FieldType(Message, "move_request")) !?RejectReason {
        if (request.match_id != self.match_id) return .wrong_match;
        if (self.state == .finished) return .game_over;
        if (self.state != .playing) return .busy;
        if (request.turn_seq != self.turn_seq + 1 or self.local_color == self.match.current_player) return .wrong_turn;
        self.commit(request.move) catch |err| return switch (err) {
            error.OutOfBounds => .out_of_bounds,
            error.Occupied => .occupied,
            error.HighTierOnCooldown => .high_tier_on_cooldown,
            error.NoObservations => .no_observations,
            error.GameOver => .game_over,
            else => err,
        };
        return null;
    }

    fn replay(self: *Session, turn: @FieldType(Message, "turn_commit")) !void {
        if (self.mode != .lan_client or self.state != .playing) return error.UnexpectedMessage;
        if (turn.match_id != self.match_id or turn.turn_seq != self.turn_seq + 1) return error.InvalidCommit;
        if (turn.player != self.match.current_player) return error.InvalidCommit;
        if (turn.player == self.local_color and
            (!self.pending_move or !std.meta.eql(self.requested_move, turn.move))) return error.InvalidCommit;

        // Publish only verified results. A desync leaves the last consistent board intact.
        var match = self.match;
        var rng = protocol.turnRng(turn.rng_seed);
        const result = match.play(turn.move, rng.random()) catch return error.InvalidCommit;
        if (protocol.computeStateHash(&match, &result) != turn.state_hash) return error.StateHashMismatch;
        self.match = match;
        self.recordTurn(result);
    }

    fn disconnect(self: *Session, err: anyerror) void {
        if (self.state == .disconnected) return;
        const reason: ?protocol.LeaveReason = switch (err) {
            error.StateHashMismatch => .desync,
            error.InvalidCommit,
            error.UnexpectedMessage,
            error.UnsupportedVersion,
            error.InvalidLength,
            error.InvalidMessage,
            => .protocol_error,
            else => null,
        };
        self.connection.close(reason);
        self.pending_move = false;
        self.state = .disconnected;
        self.disconnect_reason = switch (err) {
            error.PeerLeft => "Opponent left the game.",
            error.PeerDisconnected => "Opponent disconnected.",
            error.PeerDesync, error.StateHashMismatch => "State hash mismatch. The games are out of sync.",
            error.PeerProtocolError => "Opponent reported a protocol error.",
            error.UnsupportedVersion => "Incompatible protocol version.",
            error.InvalidCommit => "Invalid turn commit from host.",
            error.InvalidMessage, error.InvalidLength, error.UnexpectedMessage => "Invalid message from opponent.",
            error.Timeout => "Connection timed out.",
            error.ConnectFailed => "Could not connect to host.",
            error.BindFailed, error.ListenFailed => "Could not listen on this port.",
            error.SendBufferFull => "Opponent is not reading messages.",
            else => "Network connection failed.",
        };
    }
};

//----------------------------------------------------------------------------------------------------------------------
fn randomSeed() u64 {
    var seed: u64 = undefined;
    std.Io.Threaded.global_single_threaded.io().random(std.mem.asBytes(&seed));
    return seed;
}

//======================================================================================================================
// Tests
//======================================================================================================================
test {
    _ = @import("session_test.zig");
}
