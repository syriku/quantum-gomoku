const std = @import("std");
const builtin = @import("builtin");
const qjs = @import("quickjs");
const codec = @import("codec.zig");
const host = @import("host.zig");
const types = @import("types.zig");

//----------------------------------------------------------------------------------------------------------------------
const Config = types.Config;
const Match = types.Match;
const Move = types.Move;
const TurnResult = types.TurnResult;
const testing = std.testing;

//======================================================================================================================
// Shared engine for the game thread
//======================================================================================================================
var shared: ?Engine = null;

//----------------------------------------------------------------------------------------------------------------------
pub fn get() !*const Engine {
    if (shared == null) shared = try Engine.init();
    return &shared.?;
}

//----------------------------------------------------------------------------------------------------------------------
pub fn deinit() void {
    if (shared) |engine| engine.deinit();
    shared = null;
}

//======================================================================================================================
// QuickJS runtime and protocol v1 entry points
//======================================================================================================================
const Operation = enum { validateConfig, createMatch, playTurn, playTurnWithDraws };

//----------------------------------------------------------------------------------------------------------------------
const Functions = std.EnumArray(Operation, qjs.Value);

//----------------------------------------------------------------------------------------------------------------------
fn load(ctx: qjs.Context) qjs.Error!Functions {
    try host.install(ctx);
    const script = try ctx.evalBytecode(@embedFile("rules_bytecode"));
    defer script.deinit();

    const global = try ctx.globalObject();
    defer global.deinit();
    const bridge = try global.get("__quantumRules");
    defer bridge.deinit();
    const version = try bridge.get("version");
    defer version.deinit();
    if (!version.isNumber() or try version.toF64() != 1) return ctx.throwTypeError("Expected rules bridge v1");

    var functions = Functions.initFill(ctx.newUndefined());
    errdefer for (functions.values) |function| function.deinit();
    for (std.enums.values(Operation)) |op| {
        const function = try bridge.get(@tagName(op));
        functions.set(op, function);
        if (!function.isFunction()) return ctx.throwTypeError("Missing rules bridge function");
    }
    return functions;
}

//----------------------------------------------------------------------------------------------------------------------
fn failure(ctx: ?qjs.Context, err: qjs.Error) error{RulesRuntimeFailure} {
    if (err == error.Exception and ctx != null) {
        const allocator = if (builtin.is_test) testing.allocator else std.heap.c_allocator;
        const message = ctx.?.formatException(allocator) catch return error.RulesRuntimeFailure;
        defer allocator.free(message);
        std.log.warn("QuickJS rules exception: {s}", .{message});
    } else {
        std.log.warn("QuickJS rules failure: {t}", .{err});
    }
    return error.RulesRuntimeFailure;
}

//----------------------------------------------------------------------------------------------------------------------
/// An independent, single-threaded runtime. All matches and returned snapshots outlive the engine.
pub const Engine = struct {
    runtime: qjs.Runtime,
    ctx: qjs.Context,
    functions: Functions,

    pub const Random = union(enum) { seed: u64, draws: []const u8 };

    pub fn init() !Engine {
        const runtime = qjs.Runtime.init() catch |err| return failure(null, err);
        errdefer runtime.deinit();
        runtime.setMemoryLimit(16 * 1024 * 1024);
        runtime.setMaxStackSize(512 * 1024);

        const ctx = qjs.Context.init(runtime) catch |err| return failure(null, err);
        errdefer ctx.deinit();
        const functions = load(ctx) catch |err| return failure(ctx, err);
        return .{ .runtime = runtime, .ctx = ctx, .functions = functions };
    }

    pub fn deinit(self: Engine) void {
        for (self.functions.values) |function| function.deinit();
        self.ctx.deinit();
        self.runtime.deinit();
    }

    pub fn validateConfig(self: *const Engine, config: Config) !void {
        const result = self.callConfig(.validateConfig, config) catch |err| return failure(self.ctx, err);
        defer result.deinit();
        if (!result.isNumber()) return error.RulesRuntimeFailure;
        const code = result.toU32() catch |err| return failure(self.ctx, err);
        try codec.checkStatus(code);
    }

    pub fn createMatch(self: *const Engine, config: Config) !Match {
        const result = self.callConfig(.createMatch, config) catch |err| return failure(self.ctx, err);
        defer result.deinit();
        const bytes = result.uint8ArrayBytes() catch |err| return failure(self.ctx, err);
        return codec.decodeMatch(bytes);
    }

    pub fn play(self: *const Engine, match: *Match, move: Move, random: Random) !TurnResult {
        var buffer: codec.StateBuffer = undefined;
        const state = try codec.encodeState(match, &buffer);
        const result = self.callTurn(state, &codec.encodeMove(move), random) catch |err| return failure(self.ctx, err);
        defer result.deinit();
        const bytes = result.uint8ArrayBytes() catch |err| return failure(self.ctx, err);
        return codec.decodeTurn(match, bytes);
    }

    fn callConfig(self: *const Engine, op: Operation, config: Config) qjs.Error!qjs.Value {
        const input = try self.ctx.newUint8Array(&codec.encodeConfig(config));
        defer input.deinit();
        return self.functions.get(op).call(null, &.{input});
    }

    fn callTurn(self: *const Engine, state: []const u8, move: []const u8, random: Random) qjs.Error!qjs.Value {
        const board = try self.ctx.newUint8Array(state);
        defer board.deinit();
        const action = try self.ctx.newUint8Array(move);
        defer action.deinit();

        switch (random) {
            .seed => |seed| {
                const lo = self.ctx.newU32(@truncate(seed));
                defer lo.deinit();
                const hi = self.ctx.newU32(@truncate(seed >> 32));
                defer hi.deinit();
                return self.functions.get(.playTurn).call(null, &.{ board, action, lo, hi });
            },
            .draws => |values| {
                const draws = try self.ctx.newUint8Array(values);
                defer draws.deinit();
                return self.functions.get(.playTurnWithDraws).call(null, &.{ board, action, draws });
            },
        }
    }
};

//======================================================================================================================
// Bytecode parity and ownership
//======================================================================================================================
test "QuickJS responses match all TypeScript protocol v1 vectors byte for byte" {
    const Fixture = struct {
        state: []const u8,
        move: [4]u8,
        vectors: []const struct { seed: []const u8, response: []const u8 },
    };
    const fixture = try std.json.parseFromSlice(Fixture, testing.allocator, @embedFile("bridge_vectors"), .{});
    defer fixture.deinit();
    const engine = try Engine.init();
    defer engine.deinit();

    var initial = try engine.createMatch(.{ .board_size = 5 });
    for (2..14) |i| {
        const coord: types.Coord = .{ .x = @intCast(i % 5), .y = @intCast(i / 5) };
        _ = try engine.play(&initial, .{ .coord = coord, .tier = .low }, .{ .seed = 0 });
    }
    var buffer: codec.StateBuffer = undefined;
    const state = try codec.encodeState(&initial, &buffer);
    const move = codec.encodeMove(.{ .coord = .{ .x = 4, .y = 2 }, .tier = .low, .observe = true });
    try testing.expectEqualSlices(u8, fixture.value.state, state);
    try testing.expectEqualSlices(u8, &fixture.value.move, &move);
    try testing.expect(fixture.value.vectors.len != 0);
    for (fixture.value.vectors) |vector| {
        const seed = try std.fmt.parseInt(u64, vector.seed, 0);
        const result = try engine.callTurn(state, &move, .{ .seed = seed });
        defer result.deinit();
        const bytes = try result.uint8ArrayBytes();
        try testing.expectEqualSlices(u8, vector.response, bytes);

        var match = initial;
        // Every truncated frame, including a complete state with a partial snapshot, must fail atomically.
        for (0..bytes.len) |end| {
            try testing.expectError(error.RulesRuntimeFailure, codec.decodeTurn(&match, bytes[0..end]));
        }
        try testing.expectEqual(initial, match);
        const turn = try codec.decodeTurn(&match, bytes);
        try testing.expectEqual(match.last_move.?, turn.placement);
        try testing.expectEqual(1, turn.observations().len);
        try testing.expectEqual(match.outcome(), turn.observations()[0].outcome);
        var next: codec.StateBuffer = undefined;
        try testing.expectEqualSlices(u8, bytes[1..][0..state.len], try codec.encodeState(&match, &next));
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "standalone engines release cached functions, host objects and contexts on each teardown" {
    for (0..8) |_| {
        const engine = try Engine.init();
        defer engine.deinit();
        try engine.validateConfig(.default);
        try testing.expectError(error.InvalidBoardSize, engine.validateConfig(.{ .board_size = 4 }));
        var match = try engine.createMatch(.default);
        const move: Move = .{ .coord = .{ .x = 2, .y = 3 }, .tier = .low, .observe = true };
        _ = try engine.play(&match, move, .{ .draws = &.{99} });
        try testing.expectError(error.Occupied, engine.play(&match, move, .{ .seed = 42 }));
    }
}

//----------------------------------------------------------------------------------------------------------------------
test "invalid scripted draws report a runtime failure and leave the context reusable" {
    const engine = try Engine.init();
    defer engine.deinit();
    var match = try engine.createMatch(.default);
    const move: Move = .{ .coord = .{ .x = 1, .y = 2 }, .tier = .high, .observe = true };
    for ([_][]const u8{ &.{}, &.{100} }) |draws| {
        const level = testing.log_level;
        testing.log_level = .err;
        defer testing.log_level = level;
        try testing.expectError(error.RulesRuntimeFailure, engine.play(&match, move, .{ .draws = draws }));
        try testing.expect(!qjs.c.JS_HasException(engine.ctx.raw));
        try testing.expectEqual(Match.default, match);
    }
    _ = try engine.play(&match, move, .{ .seed = 1 });
}

//----------------------------------------------------------------------------------------------------------------------
test "value copies survive repeated shared teardown and lazy reinitialization" {
    const rules = @import("root.zig");
    defer rules.deinit();
    for (0..4) |_| {
        var match = try Match.init(.default);
        rules.deinit();
        rules.deinit();
        const coord: types.Coord = .{ .x = 2, .y = 3 };
        const turn = try match.play(.{ .coord = coord, .tier = .low, .observe = true }, 42);
        rules.deinit();
        try testing.expectEqual(.black, match.pieceAt(coord).?.player);
        try testing.expectEqual(2, match.observationsLeft(.black));
        try testing.expect(turn.observations()[0].colorAt(coord) != null);
        try testing.expect(shared == null);
    }
}
