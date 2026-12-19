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
