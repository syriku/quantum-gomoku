//! Desktop lifecycle. Orx changes cwd to the executable directory before calling bootstrap.
const std = @import("std");
const orx = @import("orx");
const rules = @import("rules");
const protocol = @import("protocol.zig");
const Session = @import("session.zig").Session;
const BoardView = @import("board_view.zig").BoardView;
const UiView = @import("ui_view.zig").UiView;
const Widgets = @import("ui_widgets.zig").Widgets;

//======================================================================================================================
// Launch options and workspace
//======================================================================================================================
const Launch = union(enum) {
    menu,
    local,
    host: u16,
    join: []const u8,

    fn parse(args: []const [:0]const u8) !Launch {
        if (args.len == 0) return .menu;
        const flag = args[0];
        if (std.mem.eql(u8, flag, "--local") and args.len == 1) return .local;
        if (std.mem.eql(u8, flag, "--host") and args.len <= 2) {
            if (args.len == 1) return .{ .host = protocol.default_port };
            const port = std.fmt.parseUnsigned(u16, args[1], 10) catch return error.InvalidPort;
            return .{ .host = port };
        }
        if (std.mem.eql(u8, flag, "--join") and args.len == 2) {
            _ = try protocol.parseHostPort(args[1], protocol.default_port);
            return .{ .join = args[1] };
        }
        return error.InvalidArguments;
    }
};

//----------------------------------------------------------------------------------------------------------------------
fn workspace(io: std.Io, arena: std.mem.Allocator) ![]const u8 {
    var dir: []const u8 = try std.process.currentPathAlloc(io, arena);
    while (true) {
        const path = try std.fs.path.join(arena, &.{ dir, "data", "config", "quantum.ini" });
        std.Io.Dir.accessAbsolute(io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => {
                dir = std.fs.path.dirname(dir) orelse return error.MissingGameData;
                continue;
            },
            else => return err,
        };
        return dir;
    }
}

//======================================================================================================================
// Desktop application
//======================================================================================================================
pub const App = struct {
    io: std.Io,
    root: []const u8,
    launch: Launch,
    viewport: orx.Viewport = undefined,
    board: BoardView = undefined,
    ui: UiView = .{},
    widgets: Widgets = .{},
    session: Session = .{},
    last_time: f64 = 0,

    pub fn prepare(process: std.process.Init) !App {
        const arena = process.arena.allocator();
        const args = try process.minimal.args.toSlice(arena);
        const launch = Launch.parse(args[1..]) catch |err| {
            std.debug.print("Usage: quantum [--local | --host [port] | --join ip[:port]]\n", .{});
            return err;
        };
        return .{ .io = process.io, .root = try workspace(process.io, arena), .launch = launch };
    }

    pub fn bootstrap(self: *App) !bool {
        try std.process.setCurrentPath(self.io, self.root);
        try orx.resource.addStorage(orx.resource.config_group, "data/config", true);
        try orx.config.load("quantum.ini");
        return false;
    }

    pub fn init(self: *App) !void {
        self.viewport = try orx.Viewport.createFromConfig("MainViewport");
        errdefer self.viewport.delete() catch {};
        self.board = try BoardView.init();
        errdefer self.board.deinit();
        try orx.input.selectSet("Input");

        const session = &self.session;
        errdefer rules.deinit();
        errdefer session.leave();
        switch (self.launch) {
            .menu => {},
            .local => try session.startLocal(.default, null),
            .host => |port| session.startHost(port, .random, .default) catch |err| {
                if (session.state != .disconnected) return err;
            },
            .join => |address| {
                self.ui.address.set(address);
                session.startJoin(address) catch |err| {
                    if (session.state != .disconnected) return err;
                };
            },
        }
        self.last_time = orx.c.orxSystem_GetTime();
    }

    fn mouseWorld(self: *const App) ?orx.Vec2 {
        // Orx applies the camera's correction ratio to both rendering and picking on video mode changes.
        const screen = orx.mouse.getPosition() orelse return null;
        const world = orx.screenToWorld(screen, self.viewport) orelse return null;
        if (@abs(world.x) <= 960 and @abs(world.y) <= 540) return world.xy();
        return null;
    }

    pub fn run(self: *App) !bool {
        const now = orx.c.orxSystem_GetTime();
        self.session.tick(now - self.last_time);
        self.last_time = now;
        // The protocol can carry other rule presets, but the board and probability art are fixed at v0.1.
        if (self.session.mode == .lan_client and !std.meta.eql(self.session.match.config, rules.Config.default)) {
            self.session.leave();
            self.session.state = .disconnected;
            self.session.disconnect_reason = "Unsupported match settings.";
        }

        const mouse = self.mouseWorld();
        self.widgets.begin(mouse);
        if (!try self.ui.frame(&self.widgets, &self.session)) return false;
        try self.widgets.end();
        try self.board.sync(&self.session, mouse, self.ui.tier, self.ui.observe_armed);
        return true;
    }

    pub fn exit(self: *App) void {
        self.session.leave();
        rules.deinit();
        self.widgets.deinit();
        self.board.deinit();
        self.viewport.delete() catch {};
    }
};

//======================================================================================================================
// Tests
//======================================================================================================================
test "launch flags support default and explicit ports without consuming unrelated values" {
    try std.testing.expect(try Launch.parse(&.{}) == .menu);
    try std.testing.expect(try Launch.parse(&.{"--local"}) == .local);
    try std.testing.expectEqual(protocol.default_port, (try Launch.parse(&.{"--host"})).host);
    try std.testing.expectEqual(30500, (try Launch.parse(&.{ "--host", "30500" })).host);
    const peer = "127.0.0.1:30500";
    try std.testing.expectEqualStrings(peer, (try Launch.parse(&.{ "--join", peer })).join);
    try std.testing.expectError(error.InvalidArguments, Launch.parse(&.{"--join"}));
    try std.testing.expectError(error.InvalidPort, Launch.parse(&.{ "--host", "70000" }));
    try std.testing.expectError(error.InvalidAddress, Launch.parse(&.{ "--join", "bad" }));
}
