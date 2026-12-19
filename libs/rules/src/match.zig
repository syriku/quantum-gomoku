const std = @import("std");
const types = @import("types.zig");
const judge = @import("judge.zig");

//----------------------------------------------------------------------------------------------------------------------
const Config = types.Config;
const Coord = types.Coord;
const Player = types.Player;
const Tier = types.Tier;
const Observation = judge.Observation;
const Outcome = types.Outcome;

//======================================================================================================================
// Turn history
//======================================================================================================================
pub const TurnResult = struct {
    placement: types.Placement,
    snapshots: [2]Observation = undefined,
    snapshot_count: u2 = 0,

    /// In playback order. The slice is valid for the lifetime of this result.
    pub fn observations(self: *const TurnResult) []const Observation {
        return self.snapshots[0..self.snapshot_count];
    }
};

//======================================================================================================================
// Match state
//======================================================================================================================
const PlayerState = struct {
    observations_left: u8,
    high_on_cooldown: bool = false,
};

//----------------------------------------------------------------------------------------------------------------------
/// The board always stores probability states. Only a TurnResult owns collapsed colors.
pub const Match = struct {
    config: Config,
    /// The next player to act, or the player who made the final move.
    current_player: Player = .black,
    last_move: ?types.Placement = null,
    phase: types.Phase = .playing,
    board: types.Board = @splat(@splat(null)),
    vacancies: u16,
    players: std.EnumArray(Player, PlayerState),

    pub fn init(config: Config) !Match {
        try config.validate();
        return .{
            .config = config,
            .vacancies = @as(u16, config.board_size) * config.board_size,
            .players = .initFill(.{ .observations_left = config.observations_per_player }),
        };
    }

    pub fn pieceAt(self: *const Match, coord: Coord) ?types.Piece {
        if (!coord.inBounds(self.config.board_size)) return null;
        return self.board[coord.y][coord.x];
    }

    pub fn observationsLeft(self: *const Match, player: Player) u8 {
        return self.players.get(player).observations_left;
    }

    pub fn isHighTierOnCooldown(self: *const Match, player: Player) bool {
        return self.players.get(player).high_on_cooldown;
    }

    pub fn canPlayTier(self: *const Match, tier: Tier) bool {
        return self.phase != .finished and (tier == .low or !self.isHighTierOnCooldown(self.current_player));
    }

    pub fn canObserve(self: *const Match) bool {
        return self.phase == .playing and self.observationsLeft(self.current_player) != 0;
    }

    pub fn canPlaceAt(self: *const Match, coord: Coord) bool {
        if (!coord.inBounds(self.config.board_size)) return false;
        return self.phase != .finished and self.board[coord.y][coord.x] == null;
    }

    pub fn outcome(self: *const Match) ?Outcome {
        return if (self.phase == .finished) self.phase.finished else null;
    }

    /// Reject illegal moves before mutating the match or consuming any random numbers.
    pub fn play(self: *Match, move: types.Move, rng: std.Random) !TurnResult {
        if (self.phase == .finished) return error.GameOver;
        if (!move.coord.inBounds(self.config.board_size)) return error.OutOfBounds;
        const cell = &self.board[move.coord.y][move.coord.x];
        if (cell.* != null) return error.Occupied;
        if (!self.canPlayTier(move.tier)) return error.HighTierOnCooldown;
        if (move.observe and !self.canObserve()) return error.NoObservations;

        const player = self.current_player;
        const state = self.players.getPtr(player);
        var turn: TurnResult = .{ .placement = .{ .player = player, .move = move } };
        cell.* = .{ .player = player, .tier = move.tier };
        self.vacancies -= 1;
        state.high_on_cooldown = move.tier == .high;
        self.last_move = turn.placement;

        if (move.observe) {
            state.observations_left -= 1;
            self.observe(&turn, .active, rng);
            if (self.phase == .finished) return turn;
        }

        // A full board takes precedence over starting or continuing the extra placements.
        if (self.vacancies == 0 or (self.phase == .endgame and self.phase.endgame == 1)) {
            self.observe(&turn, .endgame_auto, rng);
            return turn;
        }
        if (self.phase == .endgame) {
            self.phase.endgame -= 1;
        } else if (move.observe and state.observations_left == 0 and self.observationsLeft(player.other()) == 0) {
            const extra: u2 = if (player == .black) 1 else 2;
            self.phase = .{ .endgame = @intCast(@min(extra, self.vacancies)) };
        }

        self.current_player = player.other();
        return turn;
    }

    fn observe(self: *Match, turn: *TurnResult, kind: judge.ObservationKind, rng: std.Random) void {
        const snapshot = &turn.snapshots[turn.snapshot_count];
        snapshot.* = judge.observe(&self.board, self.config, kind, self.current_player, rng);
        turn.snapshot_count += 1;
        if (snapshot.outcome) |result| self.phase = .{ .finished = result };
    }
};
