const std = @import("std");
const engine = @import("engine.zig");

//======================================================================================================================
// Game configuration
//======================================================================================================================
pub const max_board_size = 19;

//----------------------------------------------------------------------------------------------------------------------
pub const win_length = 5;

//----------------------------------------------------------------------------------------------------------------------
/// Boards must fit a winning line and each player starts with at least one observation.
/// Probabilities are whole percentages with 0 <= low < high <= 100.
pub const Config = struct {
    board_size: u8 = 13,
    observations_per_player: u8 = 3,
    high_prob: u8 = 90,
    low_prob: u8 = 70,

    pub const default: Config = .{};

    pub fn validate(self: Config) !void {
        if (!@inComptime()) return (try engine.get()).validateConfig(self);

        if (self.board_size < win_length or self.board_size > max_board_size) return error.InvalidBoardSize;
        if (self.observations_per_player == 0) return error.InvalidObservationCount;
        if (self.low_prob >= self.high_prob or self.high_prob > 100) return error.InvalidProbabilities;
    }

    /// Percentage chance that a stone retains its owner's color.
    pub fn probability(self: Config, tier: Tier) u8 {
        return switch (tier) {
            .high => self.high_prob,
            .low => self.low_prob,
        };
    }
};

//======================================================================================================================
// Board and moves
//======================================================================================================================
pub const Player = enum {
    black,
    white,

    pub fn other(self: Player) Player {
        return switch (self) {
            .black => .white,
            .white => .black,
        };
    }
};

//----------------------------------------------------------------------------------------------------------------------
pub const Tier = enum { high, low };

//----------------------------------------------------------------------------------------------------------------------
pub const Piece = struct {
    player: Player,
    tier: Tier,
};

//----------------------------------------------------------------------------------------------------------------------
/// Zero-based intersections, with x increasing rightwards and y downwards.
pub const Coord = struct {
    x: u8,
    y: u8,

    pub fn inBounds(self: Coord, size: u8) bool {
        return self.x < size and self.y < size;
    }
};

//----------------------------------------------------------------------------------------------------------------------
pub const Board = [max_board_size][max_board_size]?Piece;

//----------------------------------------------------------------------------------------------------------------------
pub const Move = struct {
    coord: Coord,
    tier: Tier,
    observe: bool = false,
};

//----------------------------------------------------------------------------------------------------------------------
pub const Placement = struct {
    player: Player,
    move: Move,
};

//======================================================================================================================
// Adjudication
//======================================================================================================================
pub const Outcome = union(enum) {
    win: struct {
        winner: Player,
        reason: enum { single_color, active_priority },
    },
    draw: enum { both_colors, no_lines },
};

//----------------------------------------------------------------------------------------------------------------------
pub const Phase = union(enum) {
    playing,
    /// Actual placements remaining until automatic observation, capped by vacant cells.
    endgame: u2,
    finished: Outcome,
};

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
    pub const max_lines = 4 * (max_board_size * max_board_size / win_length);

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
// Turn history
//======================================================================================================================
pub const TurnResult = struct {
    placement: Placement,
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
    last_move: ?Placement = null,
    phase: Phase = .playing,
    board: Board = @splat(@splat(null)),
    vacancies: u16,
    players: std.EnumArray(Player, PlayerState),

    pub const default: Match = .{
        .config = .default,
        .vacancies = @as(u16, Config.default.board_size) * Config.default.board_size,
        .players = .initFill(.{ .observations_left = Config.default.observations_per_player }),
    };

    pub fn init(config: Config) !Match {
        return (try engine.get()).createMatch(config);
    }

    pub fn pieceAt(self: *const Match, coord: Coord) ?Piece {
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

    /// Replay a turn using the same 64-bit seed on every platform.
    pub fn play(self: *Match, move: Move, rng_seed: u64) !TurnResult {
        return (try engine.get()).play(self, move, .{ .seed = rng_seed });
    }

    /// Cycle through scripted draws in 0..99 across both observations, starting over on each turn.
    pub fn playWithDraws(self: *Match, move: Move, draws: []const u8) !TurnResult {
        return (try engine.get()).play(self, move, .{ .draws = draws });
    }
};
