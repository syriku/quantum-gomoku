pub const rules = @import("rules");
pub const orx = @import("orx");
pub const protocol = @import("protocol.zig");
pub const net = @import("net.zig");
pub const session = @import("session.zig");
pub const board_layout = @import("board_layout.zig");

//======================================================================================================================
// Game core
//======================================================================================================================
pub const Session = session.Session;

//======================================================================================================================
// Tests
//======================================================================================================================
test {
    _ = protocol;
    _ = net;
    _ = session;
    _ = board_layout;
    _ = @import("ui_widgets.zig");
    _ = @import("ui_view.zig");
    _ = @import("config_test.zig");
}
