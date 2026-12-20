//! Screen routing and match controls. Session owns the game, including all reveal and rematch transitions.
const std = @import("std");
const rules = @import("rules");
const session = @import("session.zig");
const protocol = @import("protocol.zig");
const net = @import("net.zig");
const layout = @import("board_layout.zig");
const board = @import("board_view.zig");
const ui = @import("ui_widgets.zig");

//----------------------------------------------------------------------------------------------------------------------
const Session = session.Session;
const Widgets = ui.Widgets;
const hud_x = 580;

//======================================================================================================================
// Screen transitions and board interaction
//======================================================================================================================
pub const UiView = struct {
    tier: rules.Tier = .high,
    observe_armed: bool = false,
    address: ui.Address = .{},
    joining: bool = false,
    addresses: [8][4]u8 = undefined,
    address_count: ?usize = null,
    match_id: u32 = 0,
    turn_seq: u16 = 0,

    pub fn frame(self: *UiView, w: *Widgets, s: *Session) !bool {
        self.syncTurn(s);
        if (w.escape) {
            if (s.state == .idle and !self.joining) return false;
            if (self.observe_armed) {
                self.observe_armed = false;
            } else {
                self.back(s);
            }
        }

        switch (s.state) {
            .idle => if (self.joining) {
                try self.joinLobby(w, s);
            } else {
                return self.menu(w, s);
            },
            .listening => try self.hostLobby(w, s),
            .connecting => try self.joinLobby(w, s),
            .handshaking => if (s.mode == .lan_host) {
                try self.hostLobby(w, s);
            } else {
                try self.joinLobby(w, s);
            },
            .playing, .revealing, .finished => {
                try self.boardInput(w, s);
                if (s.state == .disconnected) {
                    try self.disconnect(w, s);
                } else {
                    try self.hud(w, s);
                }
            },
            .disconnected => try self.disconnect(w, s),
        }
        return true;
    }

    fn back(self: *UiView, s: *Session) void {
        s.leave();
        self.* = .{ .address = self.address };
    }

    fn syncTurn(self: *UiView, s: *const Session) void {
        const new_match = self.match_id != s.match_id;
        if (new_match) self.tier = .high;
        if (new_match or self.turn_seq != s.turn_seq or !s.canSubmitMove() or !s.match.canObserve()) {
            self.observe_armed = false;
        }
        if (s.match.isHighTierOnCooldown(s.match.current_player)) self.tier = .low;
        self.match_id = s.match_id;
        self.turn_seq = s.turn_seq;
    }

    fn boardInput(self: *UiView, w: *const Widgets, s: *Session) !void {
        const click = if (w.clicked) w.mouse else null;
        if (s.state == .revealing) {
            if (w.skip or (click != null and layout.contains(click.?))) s.requestSkipReveal();
            return;
        }
        if (!s.canSubmitMove()) return;
        if (w.high and s.match.canPlayTier(.high)) self.tier = .high;
        if (w.low) self.tier = .low;
        if (w.toggle and s.match.canObserve()) self.observe_armed = !self.observe_armed;
        const coord = layout.pick(click orelse return) orelse return;
        if (!s.match.canPlaceAt(coord)) return;

        s.submitMove(.{ .coord = coord, .tier = self.tier, .observe = self.observe_armed }) catch |err| {
            if (s.state != .disconnected) return err;
        };
        // Local commits and pending LAN requests both consume the armed toggle immediately.
        self.syncTurn(s);
    }

    fn menu(self: *UiView, w: *Widgets, s: *Session) !bool {
        try w.panel(.modal, 0, 0, null);
        try w.rect(-202, -201, 100, 2, ui.border);
        try w.rect(202, -201, 100, 2, ui.border);
        try w.sprite("stone_prob_black_70", -108, -201, 68, 68, .{});
        try w.sprite("stone_prob_white_90", -36, -201, 68, 68, .{});
        try w.sprite("stone_prob_black_90", 36, -201, 68, 68, .{});
        try w.sprite("stone_prob_white_70", 108, -201, 68, 68, .{});
        try w.label("QUANTUM", -126, -135, 60, ui.cyan);
        try w.label("GOMOKU", 144, -135, 60, ui.primary);
        try w.label("PLACE A STONE. OBSERVE THE BOARD.", 0, -91, 23, ui.secondary);

        if (try w.button(.primary, 0, -27, "LOCAL MATCH", true, ui.cyan)) {
            try s.startLocal(.default, null);
        }
        if (try w.button(.primary, 0, 49, "HOST LAN ROOM", true, null)) {
            s.startHost(protocol.default_port, .random, .default) catch |err| {
                if (s.state != .disconnected) return err;
            };
        }
        if (try w.button(.primary, 0, 125, "JOIN LAN ROOM", true, null)) self.joining = true;
        return !try w.button(.secondary, 0, 201, "QUIT", true, null);
    }

    fn hostLobby(self: *UiView, w: *Widgets, s: *Session) !void {
        try w.panel(.modal, 0, 0, null);
        try w.label("HOST LAN ROOM", 0, -202, 46, ui.gold);
        const status = if (s.state == .handshaking) "STARTING MATCH..." else "WAITING FOR OPPONENT...";
        try w.label(status, 0, -158, 26, ui.cyan);
        try w.rect(0, -130, 520, 2, ui.border);
        if (self.address_count == null) self.address_count = net.localLanIpv4s(&self.addresses).len;
        try hostAddresses(w, self.addresses[0..self.address_count.?], s.boundPort());
        try w.label("YOUR SIDE", 0, 66, 24, ui.secondary);
        try w.rect(-162, 66, 132, 2, ui.border);
        try w.rect(162, 66, 132, 2, ui.border);
        for ([_]session.SidePreference{ .black, .white, .random }, 0..) |side, i| {
            const x = (@as(f32, @floatFromInt(i)) - 1) * 146;
            const text = switch (side) {
                .black => "BLACK",
                .white => "WHITE",
                .random => "RANDOM",
            };
            const accent = if (side == s.side_pref) ui.cyan else null;
            if (try w.button(.small, x, 109, text, true, accent)) try s.setSidePreference(side);
        }
        if (try w.button(.secondary, 0, 196, "CANCEL", true, null)) self.back(s);
    }

    fn joinLobby(self: *UiView, w: *Widgets, s: *Session) !void {
        const busy = s.state != .idle;
        try w.panel(.modal, 0, 0, null);
        try w.label("JOIN LAN ROOM", 0, -194, 46, ui.cyan);
        try w.label("HOST IPV4 ADDRESS OR IPV4:PORT", 0, -116, 24, ui.secondary);
        const submitted = try w.input(&self.address, 0, -58, !busy);
        const address = self.address.value();
        const problem = addressProblem(address);
        if (busy) {
            const status = if (s.state == .connecting) "CONNECTING..." else "WAITING FOR HOST...";
            try w.label(status, 0, 5, 26, ui.cyan);
        } else if (problem) |message| {
            try w.label(message, 0, 5, 24, ui.coral);
        } else {
            try w.label("DEFAULT PORT 27015", 0, 5, 24, ui.secondary);
        }
        const enabled = !busy and problem == null;
        const connect = try w.button(.primary, 0, 94, "CONNECT", enabled, ui.cyan);
        if (enabled and (connect or submitted)) {
            s.startJoin(address) catch |err| {
                if (s.state != .disconnected) return err;
            };
        }
        if (try w.button(.secondary, 0, 185, "BACK", true, null)) self.back(s);
    }

    fn disconnect(self: *UiView, w: *Widgets, s: *Session) !void {
        try w.panel(.modal, 0, 0, null);
        try w.label("DISCONNECTED", 0, -125, 50, ui.coral);
        try w.rect(0, -67, 440, 2, ui.border);
        const reason = s.disconnect_reason;
        if (std.mem.find(u8, reason, ". ")) |end| {
            try w.label(reason[0 .. end + 1], 0, -12, 26, ui.primary);
            try w.label(reason[end + 2 ..], 0, 26, 26, ui.primary);
        } else {
            try w.label(reason, 0, 7, 26, ui.primary);
        }
        if (try w.button(.primary, 0, 138, "RETURN TO MENU", true, ui.cyan)) self.back(s);
    }

    fn hud(self: *UiView, w: *Widgets, s: *Session) !void {
        try w.panel(.main, hud_x, 0, null);
        try matchHeader(w, s);
        try playerCard(w, s, .black, -241);
        try playerCard(w, s, .white, -101);
        try w.rect(hud_x, 353, 460, 2, ui.border);
        if (s.state == .finished) {
            try self.results(w, s);
            return;
        }
        try self.actions(w, s);
        if (s.state == .revealing) try revealBanner(w, s);
        if (s.mode == .local_hotseat) {
            if (try w.button(.secondary, 460, 409, "RESTART", true, null)) try s.restartLocal();
            if (try w.button(.secondary, 700, 409, "MENU", true, null)) self.back(s);
        } else if (try leaveButton(w, "LEAVE")) self.back(s);
    }

    fn actions(self: *UiView, w: *Widgets, s: *const Session) !void {
        const active = s.canSubmitMove();
        if (s.state == .revealing) {
            try w.label("OBSERVATION IN PROGRESS", hud_x, -6, 24, ui.cyan);
        } else if (!active) {
            try w.label("WAITING FOR OPPONENT...", hud_x, -6, 24, ui.secondary);
        } else if (s.last_rejection) |reason| {
            try w.label(rejectionText(reason), hud_x, -6, 24, ui.coral);
        } else {
            try w.label("SELECT STONE", hud_x, -6, 24, ui.secondary);
        }

        for ([_]rules.Tier{ .high, .low }) |tier| {
            const high = tier == .high;
            const locked = high and s.match.isHighTierOnCooldown(s.match.current_player);
            const enabled = active and !locked;
            const selected = self.tier == tier and enabled;
            const x: f32 = if (high) 460 else 700;
            const accent = if (selected) ui.cyan else null;
            if (try w.button(.tier, x, 87, "", enabled, accent)) self.tier = tier;
            const stone = board.probabilityGraphic(s.match.current_player, tier);
            try w.sprite(stone, x - 48, 87, 108, 108, .{ .a = if (enabled) 1 else 0.55 });
            const tint = if (!enabled) ui.muted else if (selected) ui.cyan else ui.primary;
            try w.label(if (high) "90%" else "70%", x + 48, if (locked) 56 else 66, 40, tint);
            try w.label(if (high) "[1]" else "[2]", x + 48, if (locked) 90 else 107, 25, tint);
            if (locked) try w.label("LOCKED", x + 48, 121, 22, ui.coral);
        }

        const can_arm = active and s.match.canObserve();
        const accent = if (self.observe_armed) ui.amber else null;
        if (try w.button(.primary, hud_x, 214, "OBSERVE AFTER PLACE", can_arm, accent)) {
            self.observe_armed = !self.observe_armed;
        }
        if (self.observe_armed) {
            try w.label("ARMED: PLACE + OBSERVE", hud_x, 277, 28, ui.amber);
        } else {
            try w.label("PLACE ONLY", hud_x, 277, 28, if (active) ui.primary else ui.muted);
        }
        const hint = switch (s.match.phase) {
            .playing => if (s.match.canObserve()) "[O] / [TAB] TO TOGGLE" else "NO OBSERVATIONS LEFT",
            .endgame => |left| if (left == 1) "AUTO OBSERVE AFTER THIS MOVE" else "AUTO OBSERVE IN 2 MOVES",
            // The rules may have advanced to the final board during the preceding reveal.
            .finished => "FINAL OBSERVATION NEXT",
        };
        try w.label(hint, hud_x, 314, 23, if (can_arm) ui.secondary else ui.muted);
    }

    fn results(self: *UiView, w: *Widgets, s: *Session) !void {
        const result = s.observation().?.outcome.?;
        const headline = switch (result) {
            .win => |win| if (win.winner == .black) "BLACK WINS!" else "WHITE WINS!",
            .draw => "DRAW",
        };
        const reason = switch (result) {
            .win => |win| switch (win.reason) {
                .single_color => "5+ IN A ROW",
                .active_priority => "BOTH CONNECTED - OBSERVER WINS",
            },
            .draw => |draw| switch (draw) {
                .both_colors => "ENDGAME - BOTH CONNECTED",
                .no_lines => "ENDGAME - NO 5-IN-A-ROW",
            },
        };
        try w.label(headline, hud_x, 37, 54, ui.gold);
        try w.label(reason, hud_x, 93, 24, ui.secondary);
        switch (s.mode) {
            .local_hotseat => {
                if (try w.button(.primary, hud_x, 215, "PLAY AGAIN", true, ui.cyan)) {
                    try s.restartLocal();
                }
                if (try w.button(.secondary, hud_x, 409, "MAIN MENU", true, null)) self.back(s);
                return;
            },
            .lan_host => {
                const swap = try w.button(.primary, hud_x, 177, "REMATCH (SWAP)", true, ui.cyan);
                const keep = try w.button(.primary, hud_x, 265, "REMATCH (KEEP)", true, null);
                if (swap or keep) {
                    s.hostRematch(swap) catch |err| {
                        if (s.state != .disconnected) return err;
                    };
                }
            },
            .lan_client => try w.label("WAITING FOR HOST REMATCH...", hud_x, 215, 25, ui.cyan),
            .menu => unreachable,
        }
        if (try leaveButton(w, "LEAVE ROOM")) self.back(s);
    }
};

//======================================================================================================================
// LAN lobby information
//======================================================================================================================
fn hostAddresses(w: *Widgets, addresses: []const [4]u8, port: u16) !void {
    var buf: [48]u8 = undefined;
    if (addresses.len == 0) try w.label("NO LAN ADDRESS DETECTED", 0, -62, 27, ui.coral);
    const columns: usize = if (addresses.len > 4) 2 else 1;
    const rows = (addresses.len + columns - 1) / columns;
    const height: f32 = if (columns == 2) 21 else if (rows > 2) 26 else 32;
    for (addresses, 0..) |ip, i| {
        const parts = .{ ip[0], ip[1], ip[2], ip[3], port };
        const text = try std.fmt.bufPrint(&buf, "{d}.{d}.{d}.{d}:{d}", parts);
        const x: f32 = if (columns == 1) 0 else if (i % 2 == 0) -145 else 145;
        const row = @as(f32, @floatFromInt(i / columns)) - @as(f32, @floatFromInt(rows - 1)) / 2;
        try w.label(text, x, -62 + row * (height + 4), height, ui.primary);
    }
    const local = try std.fmt.bufPrint(&buf, "ON THIS PC   127.0.0.1:{d}", .{port});
    try w.label(local, 0, 19, 24, ui.secondary);
}

//----------------------------------------------------------------------------------------------------------------------
fn addressProblem(address: []const u8) ?[]const u8 {
    _ = protocol.parseHostPort(address, protocol.default_port) catch |err| return switch (err) {
        error.InvalidPort => "PORT MUST BE 1-65535",
        error.InvalidAddress => "ENTER A VALID IPV4 ADDRESS",
    };
    return null;
}

//======================================================================================================================
// Match indicators
//======================================================================================================================
fn matchHeader(w: *Widgets, s: *const Session) !void {
    const mode = switch (s.mode) {
        .local_hotseat => "LOCAL 2P",
        .lan_host => "LAN HOST",
        .lan_client => "LAN CLIENT",
        .menu => unreachable,
    };
    const color = if (s.mode == .lan_host) ui.gold else ui.cyan;
    try w.panel(.badge, 424, -420, color);
    try w.label(mode, 424, -420, 22, color);
    var buf: [48]u8 = undefined;
    const local = s.mode == .local_hotseat;
    if (local or s.state == .finished) {
        const moves = try std.fmt.bufPrint(&buf, "MOVES  {d}", .{s.turn_seq});
        try w.label(moves, 716, -420, 24, ui.secondary);
    } else {
        const yours = s.local_color == s.match.current_player;
        const role = if (yours) "YOUR TURN" else "OPPONENT TURN";
        try w.label(role, 696, -420, 25, if (yours) ui.cyan else ui.secondary);
    }
    const endgame = s.match.phase == .endgame;
    const title = if (s.state == .finished)
        "FINAL BOARD"
    else if (s.match.current_player == .black) "BLACK TURN" else "WHITE TURN";
    const title_color = if (s.state == .finished) ui.gold else ui.cyan;
    try w.label(title, hud_x, if (endgame) -370 else -355, 44, title_color);
    if (endgame) {
        const count = s.match.phase.endgame;
        const text = if (count == 1) "ENDGAME   1 MOVE LEFT" else "ENDGAME   2 MOVES LEFT";
        // The atlas is printable ASCII. Center the gold dot in the three-cell gap.
        const dot_x = hud_x + (8.5 - @as(f32, @floatFromInt(text.len)) / 2) * 15;
        try w.pill(hud_x, -329, 382, ui.gold);
        try w.rect(dot_x, -329, 5, 5, ui.gold);
        try w.label(text, hud_x, -329, 25, ui.gold);
    }
}

//----------------------------------------------------------------------------------------------------------------------
fn playerCard(w: *Widgets, s: *const Session, player: rules.Player, y: f32) !void {
    const active = s.match.current_player == player and s.state != .finished;
    try w.panel(.card, hud_x, y, if (active) ui.cyan else null);
    const black = player == .black;
    const stone = if (black) "stone_solid_black" else "stone_solid_white";
    try w.sprite(stone, 406, y, 94, 94, .{});
    try w.label(if (black) "BLACK" else "WHITE", 507, y - 25, 32, if (black) ui.primary else ui.amber);
    if (s.local_color) |local| {
        const yours = local == player;
        try w.label(if (yours) "[YOU]" else "[OPP]", 595, y - 25, 22, if (yours) ui.cyan else ui.secondary);
    }
    const locked = s.match.isHighTierOnCooldown(player);
    const color = if (locked) ui.coral else ui.cyan;
    try w.panel(.badge, 716, y - 25, color);
    try w.label(if (locked) "90% LOCKED" else "90% READY", 716, y - 25, 21, color);
    const count = s.match.observationsLeft(player);
    for (0..3) |i| {
        const orb = if (i < count) "ui_orb_ready" else "ui_orb_spent";
        try w.sprite(orb, 476 + 36 * @as(f32, @floatFromInt(i)), y + 24, 32, 32, .{});
    }
    var buf: [16]u8 = undefined;
    const charges = try std.fmt.bufPrint(&buf, "OBS: {d}/3", .{count});
    try w.label(charges, 716, y + 24, 24, if (count > 0) ui.secondary else ui.muted);
}

//----------------------------------------------------------------------------------------------------------------------
fn leaveButton(w: *Widgets, text: []const u8) !bool {
    try w.panel(.badge, 447, 409, ui.cyan);
    try w.label("CONNECTED", 447, 409, 22, ui.cyan);
    return w.button(.secondary, 700, 409, text, true, null);
}

//----------------------------------------------------------------------------------------------------------------------
fn rejectionText(reason: protocol.RejectReason) []const u8 {
    return switch (reason) {
        .wrong_match => "MATCH CHANGED",
        .wrong_turn => "TURN CHANGED",
        .busy => "HOST BUSY - TRY AGAIN",
        .out_of_bounds => "OUTSIDE THE BOARD",
        .occupied => "INTERSECTION OCCUPIED",
        .high_tier_on_cooldown => "90% LOCKED",
        .no_observations => "NO OBSERVATIONS LEFT",
        .game_over => "MATCH FINISHED",
    };
}

//----------------------------------------------------------------------------------------------------------------------
fn revealBanner(w: *Widgets, s: *Session) !void {
    try w.panel(.banner, -290, -492, null);
    try w.label("OBSERVATION - NO 5-IN-A-ROW", -408, -505, 25, ui.cyan);
    const voted = s.reveal.local_skipped;
    const ready = s.reveal.remote_skipped and !voted;
    var buf: [64]u8 = undefined;
    const message = if (voted)
        try std.fmt.bufPrint(&buf, "WAITING FOR OPPONENT ({d:.1}s)", .{s.reveal.remaining})
    else
        try std.fmt.bufPrint(&buf, "RESUMING IN {d:.1}s", .{s.reveal.remaining});
    try w.label(message, if (ready) -534 else -408, -479, 24, ui.primary);
    if (ready) {
        try w.pill(-273, -479, 208, ui.cyan);
        try w.label("OPPONENT READY", -273, -479, 22, ui.cyan);
    }
    if (try w.button(.secondary, 14, -492, "SKIP [SPACE]", !voted, ui.cyan)) s.requestSkipReveal();
}

//======================================================================================================================
// Headless controls
//======================================================================================================================
test "shortcuts, placement, reveal clicks and cooldown follow the same turn as the board" {
    defer rules.deinit();
    var s: Session = .{};
    defer s.leave();
    try s.startLocal(.default, 42);
    var view: UiView = .{};
    view.syncTurn(&s);
    try view.boardInput(&.{ .toggle = true, .mouse = layout.center, .clicked = true }, &s);
    try std.testing.expectEqual(.revealing, s.state);
    try std.testing.expect(!view.observe_armed);
    try view.boardInput(&.{ .mouse = .{ .x = -740, .y = 0 }, .clicked = true }, &s);
    try std.testing.expectEqual(.playing, s.state);
    try std.testing.expectEqual(1, s.turn_seq);
    try view.boardInput(&.{ .mouse = layout.center, .clicked = true }, &s);
    try std.testing.expectEqual(1, s.turn_seq);

    const next = layout.world(.{ .x = 7, .y = 6 });
    try view.boardInput(&.{ .mouse = next, .clicked = true }, &s);
    try std.testing.expectEqual(2, s.turn_seq);
    try std.testing.expectEqual(.low, view.tier);
    try view.boardInput(&.{ .high = true, .toggle = true }, &s);
    try std.testing.expectEqual(.low, view.tier);
    try std.testing.expect(view.observe_armed);
    try s.restartLocal();
    view.syncTurn(&s);
    try std.testing.expectEqual(.high, view.tier);
    try std.testing.expect(!view.observe_armed);
}

//----------------------------------------------------------------------------------------------------------------------
test "network ownership and pending requests lock the action dock" {
    var s: Session = .{ .mode = .lan_client, .state = .playing, .local_color = .white };
    defer s.leave();
    var view: UiView = .{};
    const input: Widgets = .{ .low = true, .toggle = true, .mouse = layout.center, .clicked = true };
    try view.boardInput(&input, &s);
    try std.testing.expectEqual(.high, view.tier);
    try std.testing.expect(!view.observe_armed);
    s.local_color = .black;
    s.pending_move = true;
    try view.boardInput(&input, &s);
    try std.testing.expectEqual(.high, view.tier);
    try std.testing.expect(!view.observe_armed);
}

//----------------------------------------------------------------------------------------------------------------------
test "join status validates addresses and optional ports against protocol rules" {
    try std.testing.expect(addressProblem("127.0.0.1") == null);
    try std.testing.expect(addressProblem("127.0.0.1:27015") == null);
    try std.testing.expect(addressProblem("127.0.0") != null);
    try std.testing.expect(addressProblem("127.0.0.1:0") != null);
}
