//! Allocation-free rules for quantum gomoku. A move settles fully before play returns.
const types = @import("types.zig");
const judge = @import("judge.zig");
const match = @import("match.zig");

//======================================================================================================================
// Public rules API
//======================================================================================================================
pub const max_board_size = types.max_board_size;
pub const win_length = types.win_length;
pub const Config = types.Config;
pub const Player = types.Player;
pub const Tier = types.Tier;
pub const Piece = types.Piece;
pub const Coord = types.Coord;
pub const Move = types.Move;
pub const Placement = types.Placement;
pub const Phase = types.Phase;
pub const Outcome = types.Outcome;
pub const WinningLine = judge.WinningLine;
pub const ObservationKind = judge.ObservationKind;
pub const Observation = judge.Observation;
pub const TurnResult = match.TurnResult;
pub const Match = match.Match;

//======================================================================================================================
// Tests
//======================================================================================================================
test {
    _ = @import("rules_test.zig");
    _ = @import("endgame_test.zig");
    _ = @import("offscreen_test.zig");
}
