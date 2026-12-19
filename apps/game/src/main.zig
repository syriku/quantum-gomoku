const std = @import("std");
const game = @import("root.zig");
const App = @import("app.zig").App;

//======================================================================================================================
// Game entry point
//======================================================================================================================
pub fn main(init: std.process.Init) !void {
    var app = try App.prepare(init);
    try game.orx.run(&app, init);
}

//======================================================================================================================
// Tests
//======================================================================================================================
test "link the desktop entry point without opening a window" {
    _ = game;
    std.mem.doNotOptimizeAway(&main);
}
