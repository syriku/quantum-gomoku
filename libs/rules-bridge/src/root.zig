//! Desktop rules use QuickJS for state transitions and native values for rendering and replay.
const types = @import("types.zig");
const engine = @import("engine.zig");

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
pub const Board = types.Board;
pub const Move = types.Move;
pub const Placement = types.Placement;
pub const Phase = types.Phase;
pub const Outcome = types.Outcome;
pub const WinningLine = types.WinningLine;
pub const ObservationKind = types.ObservationKind;
pub const Observation = types.Observation;
pub const TurnResult = types.TurnResult;
pub const Match = types.Match;
pub const Engine = engine.Engine;

//----------------------------------------------------------------------------------------------------------------------
/// Release the shared runtime. Existing matches and snapshots remain valid.
pub fn deinit() void {
    engine.deinit();
}

//======================================================================================================================
// Tests
//======================================================================================================================
test {
    _ = @import("engine.zig");
    _ = @import("host.zig");
    _ = @import("rules_test.zig");
    _ = @import("endgame_test.zig");
    _ = @import("offscreen_test.zig");
}
