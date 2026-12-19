//! Protocol v1. Field declaration order and enum values are part of the wire format.
const std = @import("std");
const rules = @import("rules");

//----------------------------------------------------------------------------------------------------------------------
const Reader = std.Io.Reader;
const Writer = std.Io.Writer;

//======================================================================================================================
// LAN messages
//======================================================================================================================
pub const protocol_version: u16 = 1;

//----------------------------------------------------------------------------------------------------------------------
pub const default_port: u16 = 27015;

//----------------------------------------------------------------------------------------------------------------------
pub const RejectReason = enum(u8) {
    wrong_match,
    wrong_turn,
    busy,
    out_of_bounds,
    occupied,
    high_tier_on_cooldown,
    no_observations,
    game_over,
};

//----------------------------------------------------------------------------------------------------------------------
pub const LeaveReason = enum(u8) { left, protocol_error, desync };

//----------------------------------------------------------------------------------------------------------------------
pub const Reveal = struct {
    match_id: u32,
    turn_seq: u16,
    snapshot_index: u8,
};

//----------------------------------------------------------------------------------------------------------------------
pub const Message = union(enum(u8)) {
    hello: struct { protocol_version: u16 } = 1,
    match_start: struct {
        match_id: u32,
        config: rules.Config,
        host_color: rules.Player,
        client_color: rules.Player,
    } = 2,
    move_request: struct {
        match_id: u32,
        turn_seq: u16,
        move: rules.Move,
    } = 3,
    turn_commit: struct {
        match_id: u32,
        turn_seq: u16,
        player: rules.Player,
        move: rules.Move,
        rng_seed: u64,
        state_hash: u64,
    } = 4,
    move_rejected: struct {
        match_id: u32,
        turn_seq: u16,
        reason: RejectReason,
    } = 5,
    reveal_skip: Reveal = 6,
    reveal_done: Reveal = 7,
    heartbeat: void = 8,
    leave: struct { reason: LeaveReason } = 9,
};

//======================================================================================================================
// Framing: u16 payload length (excluding the type), u8 message type, then the payload
//======================================================================================================================
const header_len = 3;

//----------------------------------------------------------------------------------------------------------------------
pub const max_frame_len: usize = blk: {
    var longest: usize = 0;
    for (std.meta.fieldTypes(Message)) |Payload| longest = @max(longest, wireLen(Payload));
    break :blk header_len + longest;
};

//----------------------------------------------------------------------------------------------------------------------
pub const Frame = struct {
    message: Message,
    len: usize,
};

//----------------------------------------------------------------------------------------------------------------------
pub fn encode(message: Message, buf: []u8) ![]const u8 {
    switch (message) {
        inline else => |payload, tag| {
            const len = comptime wireLen(@TypeOf(payload));
            if (buf.len < header_len + len) return error.BufferTooSmall;
            std.mem.writeInt(u16, buf[0..2], len, .big);
            buf[2] = @backingInt(tag);
            var writer = Writer.fixed(buf[header_len..][0..len]);
            writeValue(&writer, payload);
            return buf[0 .. header_len + len];
        },
    }
}

//----------------------------------------------------------------------------------------------------------------------
/// A partial frame returns null. On success discard only frame.len bytes from the receive buffer.
pub fn decode(bytes: []const u8) !?Frame {
    if (bytes.len < header_len) return null;
    const len = std.mem.readInt(u16, bytes[0..2], .big);
    const tag = std.enums.fromInt(std.meta.Tag(Message), bytes[2]) orelse return error.InvalidMessage;
    const message = switch (tag) {
        inline else => |kind| blk: {
            const Payload = @FieldType(Message, @tagName(kind));
            const size = comptime wireLen(Payload);
            if (len != size) return error.InvalidLength;
            if (bytes.len < header_len + size) return null;
            var reader = Reader.fixed(bytes[header_len..][0..size]);
            break :blk @unionInit(Message, @tagName(kind), try readValue(&reader, Payload));
        },
    };
    switch (message) {
        .hello => |hello| if (hello.protocol_version != protocol_version) return error.UnsupportedVersion,
        .match_start => |start| {
            start.config.validate() catch return error.InvalidMessage;
            if (start.host_color == start.client_color) return error.InvalidMessage;
        },
        .reveal_skip, .reveal_done => |reveal| if (reveal.snapshot_index > 1) return error.InvalidMessage,
        else => {},
    }
    return .{ .message = message, .len = header_len + len };
}

//======================================================================================================================
// Canonical field encoding
//======================================================================================================================
/// All message payloads have a fixed size. Check it before reading or writing any fields.
fn wireLen(comptime T: type) usize {
    switch (@typeInfo(T)) {
        .void => return 0,
        .bool, .@"enum" => return 1,
        .int => return @divExact(@bitSizeOf(T), 8),
        .@"struct" => |info| {
            var len: usize = 0;
            for (info.field_types) |Field| len += wireLen(Field);
            return len;
        },
        else => @compileError("Unsupported payload type " ++ @typeName(T)),
    }
}

//----------------------------------------------------------------------------------------------------------------------
/// The state hash uses the same byte order, plus explicit optional presence and tagged union discriminants.
fn writeValue(writer: *Writer, value: anytype) void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .void => {},
        .bool => writer.writeByte(@intFromBool(value)) catch unreachable,
        .@"enum" => writer.writeByte(@backingInt(value)) catch unreachable,
        .int => writer.writeInt(std.math.ByteAlignedInt(T), value, .big) catch unreachable,
        .@"struct" => |info| inline for (info.field_names) |name| writeValue(writer, @field(value, name)),
        .array => for (value) |item| writeValue(writer, item),
        .optional => {
            writeValue(writer, value != null);
            if (value) |item| writeValue(writer, item);
        },
        .@"union" => switch (value) {
            inline else => |payload, tag| {
                writeValue(writer, tag);
                writeValue(writer, payload);
            },
        },
        else => @compileError("Unsupported field type " ++ @typeName(T)),
    }
}

//----------------------------------------------------------------------------------------------------------------------
fn readValue(reader: *Reader, comptime T: type) !T {
    switch (@typeInfo(T)) {
        .void => return {},
        .bool => return switch (reader.takeByte() catch unreachable) {
            0 => false,
            1 => true,
            else => error.InvalidMessage,
        },
        .@"enum" => return std.enums.fromInt(T, reader.takeByte() catch unreachable) orelse error.InvalidMessage,
        .int => return reader.takeInt(T, .big) catch unreachable,
        .@"struct" => |info| {
            var value: T = undefined;
            inline for (info.field_names, info.field_types) |name, Field| {
                @field(value, name) = try readValue(reader, Field);
            }
            return value;
        },
        else => @compileError("Unsupported payload type " ++ @typeName(T)),
    }
}

//======================================================================================================================
// Deterministic turn replay
//======================================================================================================================
pub const TurnRng = struct {
    stream: std.Random.SplitMix64,

    pub fn random(self: *TurnRng) std.Random {
        return std.Random.init(self, fill);
    }

    fn fill(self: *TurnRng, bytes: []u8) void {
        // One low byte per draw, independent of host endianness and the caller's buffer size.
        for (bytes) |*byte| byte.* = @truncate(self.stream.next());
    }
};

//----------------------------------------------------------------------------------------------------------------------
pub fn turnRng(rng_seed: u64) TurnRng {
    return .{ .stream = .init(rng_seed) };
}

//----------------------------------------------------------------------------------------------------------------------
/// Hash only initialized data. Unused snapshots and unused winning line slots contain undefined bytes.
pub fn computeStateHash(match: *const rules.Match, last_turn_opt: ?*const rules.TurnResult) u64 {
    var buf: [256]u8 = undefined;
    var hash = Writer.Hashing(std.hash.Fnv1a_64).initHasher(.init(), &buf);
    const writer = &hash.writer;
    writeValue(writer, match.*);
    writeValue(writer, last_turn_opt != null);
    if (last_turn_opt) |turn| {
        writeValue(writer, turn.placement);
        writeValue(writer, turn.snapshot_count);
        for (turn.observations()) |*snapshot| {
            writeValue(writer, snapshot.kind);
            writeValue(writer, snapshot.trigger_player);
            writeValue(writer, snapshot.board_size);
            writeValue(writer, snapshot.outcome);
            writeValue(writer, snapshot.colors);
            writeValue(writer, snapshot.line_count);
            for (snapshot.winningLines()) |line| writeValue(writer, line);
        }
    }
    writer.flush() catch unreachable;
    return hash.hasher.final();
}

//======================================================================================================================
// IPv4 lobby addresses
//======================================================================================================================
pub const HostPort = struct {
    ip: [4]u8,
    port: u16,
};

//----------------------------------------------------------------------------------------------------------------------
pub fn parseHostPort(input: []const u8, fallback_port: u16) !HostPort {
    const end = std.mem.findScalar(u8, input, ':') orelse input.len;
    var port = fallback_port;
    if (end < input.len) {
        const digits = input[end + 1 ..];
        for (digits) |byte| if (!std.ascii.isDigit(byte)) return error.InvalidPort;
        port = std.fmt.parseUnsigned(u16, digits, 10) catch return error.InvalidPort;
    }
    if (port == 0) return error.InvalidPort;
    const addr = std.Io.net.Ip4Address.parse(input[0..end], port) catch return error.InvalidAddress;
    return .{ .ip = addr.bytes, .port = addr.port };
}

//======================================================================================================================
// Tests
//======================================================================================================================
test {
    _ = @import("protocol_test.zig");
}
