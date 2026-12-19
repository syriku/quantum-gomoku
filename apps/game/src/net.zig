//! Polled IPv4 transport for the game loop. Each endpoint owns one socket and must be closed after use.
const std = @import("std");
const builtin = @import("builtin");
const protocol = @import("protocol.zig");

//----------------------------------------------------------------------------------------------------------------------
const c = std.c;
const windows = builtin.os.tag == .windows;
const api = if (windows) Winsock else c;
const Socket = if (windows) usize else c.fd_t;
const invalid_socket = if (windows) std.math.maxInt(Socket) else -1;
const Address = c.sockaddr.in;
const Message = protocol.Message;

//======================================================================================================================
// Single-opponent endpoints
//======================================================================================================================
/// init(port) listens on all IPv4 interfaces. The first accept replaces the listening socket.
pub const HostServer = Endpoint(.host);

//----------------------------------------------------------------------------------------------------------------------
/// init(ip, port) starts a connection. Poll tick() until connected() before sending the handshake.
pub const ClientSocket = Endpoint(.client);

//----------------------------------------------------------------------------------------------------------------------
const heartbeat_seconds = 2.0;

//----------------------------------------------------------------------------------------------------------------------
const timeout_seconds = 8.0;

//----------------------------------------------------------------------------------------------------------------------
fn Endpoint(comptime role: enum { host, client }) type {
    return struct {
        const Self = @This();

        pub const init = if (role == .host) listen else connect;

        socket: Socket,
        ready: bool = false,
        idle: f64 = 0,
        heartbeat: f64 = 0,
        rx: Buffer = .{},
        tx: Buffer = .{},

        fn listen(port: u16) !Self {
            var self: Self = .{ .socket = try openSocket() };
            errdefer self.close();
            // Linux can retain a recently closed game's port in TIME_WAIT.
            if (!windows) try setOption(self.socket, c.SOL.SOCKET, c.SO.REUSEADDR);
            const addr: Address = .{ .addr = 0, .port = std.mem.nativeToBig(u16, port) };
            if (api.bind(self.socket, @ptrCast(&addr), @sizeOf(Address)) != 0) return error.BindFailed;
            if (api.listen(self.socket, 1) != 0) return error.ListenFailed;
            return self;
        }

        fn connect(ip: [4]u8, port: u16) !Self {
            var self: Self = .{ .socket = try openSocket() };
            errdefer self.close();
            const addr: Address = .{ .addr = @bitCast(ip), .port = std.mem.nativeToBig(u16, port) };
            if (api.connect(self.socket, @ptrCast(&addr), @sizeOf(Address)) == 0) {
                try self.markConnected();
            } else if (!connectPending()) return error.ConnectFailed;
            return self;
        }

        pub fn boundPort(self: *const Self) u16 {
            if (self.socket == invalid_socket) return 0;
            var addr: Address = undefined;
            var len: c.socklen_t = @sizeOf(Address);
            if (api.getsockname(self.socket, @ptrCast(&addr), &len) != 0) return 0;
            return std.mem.bigToNative(u16, addr.port);
        }

        pub fn connected(self: *const Self) bool {
            return self.ready;
        }

        fn markConnected(self: *Self) !void {
            try setOption(self.socket, c.IPPROTO.TCP, c.TCP.NODELAY);
            self.idle = 0;
            self.ready = true;
        }

        /// Advance with elapsed seconds, then drain receive() until null. A listener never times out.
        /// Read at most one buffer per tick so a busy peer cannot stall the frame loop.
        pub fn tick(self: *Self, dt: f64) !void {
            if (self.socket == invalid_socket) return error.NotConnected;
            errdefer self.close();
            if (!self.ready) {
                if (role == .host) {
                    const peer = try acceptSocket(self.socket) orelse return;
                    closeSocket(self.socket);
                    self.socket = peer;
                } else if (!try connectComplete(self.socket)) {
                    self.idle += dt;
                    if (self.idle >= timeout_seconds) return error.Timeout;
                    return;
                }
                try self.markConnected();
            } else {
                self.idle += dt;
                self.heartbeat += dt;
            }

            const buf = self.rx.writable();
            if (buf.len > 0) {
                const n = api.recv(self.socket, buf.ptr, @intCast(buf.len), 0);
                if (n == 0) return error.PeerDisconnected;
                if (n < 0) {
                    if (!wouldBlock()) return error.SocketError;
                } else {
                    self.rx.end += @intCast(n);
                    self.idle = 0;
                }
            }
            if (self.idle >= timeout_seconds) return error.Timeout;
            if (self.heartbeat >= heartbeat_seconds) {
                self.heartbeat = @mod(self.heartbeat, heartbeat_seconds);
                try self.send(.heartbeat);
            } else try self.flush();
        }

        /// Queue a complete frame and try writing immediately. Short writes are resumed on the next tick.
        pub fn send(self: *Self, message: Message) !void {
            if (!self.ready) return error.NotConnected;
            const frame = protocol.encode(message, self.tx.writable()) catch return error.SendBufferFull;
            self.tx.end += frame.len;
            try self.flush();
        }

        fn flush(self: *Self) !void {
            const buf = self.tx.readable();
            if (buf.len == 0) return;
            const flags = if (windows) 0 else c.MSG.NOSIGNAL;
            const n = api.send(self.socket, buf.ptr, @intCast(buf.len), flags);
            if (n < 0 and wouldBlock()) return;
            if (n <= 0) return error.SocketError;
            self.tx.start += @intCast(n);
        }

        /// Partial frames stay buffered. Heartbeats are returned like every other message.
        pub fn receive(self: *Self) !?Message {
            const frame = try protocol.decode(self.rx.readable()) orelse return null;
            self.rx.start += frame.len;
            return frame.message;
        }

        pub fn close(self: *Self) void {
            if (self.socket == invalid_socket) return;
            closeSocket(self.socket);
            if (windows) _ = Winsock.WSACleanup();
            self.* = .{ .socket = invalid_socket };
        }
    };
}

//----------------------------------------------------------------------------------------------------------------------
const Buffer = struct {
    bytes: [32 * protocol.max_frame_len]u8 = undefined,
    start: usize = 0,
    end: usize = 0,

    fn readable(self: *const Buffer) []const u8 {
        return self.bytes[self.start..self.end];
    }

    fn writable(self: *Buffer) []u8 {
        if (self.start != 0 and self.bytes.len - self.end < protocol.max_frame_len) {
            const pending = self.readable();
            @memmove(self.bytes[0..pending.len], pending);
            self.start = 0;
            self.end = pending.len;
        }
        return self.bytes[self.end..];
    }
};

//======================================================================================================================
// Non-blocking socket operations
//======================================================================================================================
fn openSocket() !Socket {
    if (windows) {
        var data: Winsock.WSAData = undefined;
        if (Winsock.WSAStartup(0x0202, &data) != 0) return error.SocketError;
    }
    errdefer {
        if (windows) _ = Winsock.WSACleanup();
    }
    const flags = if (windows) 0 else c.SOCK.NONBLOCK | c.SOCK.CLOEXEC;
    const socket = api.socket(c.AF.INET, c.SOCK.STREAM | flags, c.IPPROTO.TCP);
    if (socket == invalid_socket) return error.SocketError;
    errdefer closeSocket(socket);
    if (windows) try Winsock.nonBlocking(socket);
    return socket;
}

//----------------------------------------------------------------------------------------------------------------------
fn closeSocket(socket: Socket) void {
    if (windows) {
        _ = Winsock.closesocket(socket);
    } else _ = c.close(socket);
}

//----------------------------------------------------------------------------------------------------------------------
fn setOption(socket: Socket, level: i32, option: u32) !void {
    const enabled: i32 = 1;
    if (api.setsockopt(socket, level, option, &enabled, @sizeOf(i32)) != 0) return error.SocketError;
}

//----------------------------------------------------------------------------------------------------------------------
fn acceptSocket(socket: Socket) !?Socket {
    const peer = if (windows)
        Winsock.accept(socket, null, null)
    else
        c.accept4(socket, null, null, c.SOCK.NONBLOCK | c.SOCK.CLOEXEC);
    if (peer == invalid_socket) {
        if (wouldBlock()) return null;
        return error.SocketError;
    }
    errdefer closeSocket(peer);
    if (windows) try Winsock.nonBlocking(peer);
    return peer;
}

//----------------------------------------------------------------------------------------------------------------------
fn wouldBlock() bool {
    if (windows) return Winsock.WSAGetLastError() == Winsock.WSAEWOULDBLOCK;
    return switch (c.errno(-1)) {
        .AGAIN, .INTR => true,
        else => false,
    };
}

//----------------------------------------------------------------------------------------------------------------------
fn connectPending() bool {
    if (windows) return wouldBlock();
    return switch (c.errno(-1)) {
        .INPROGRESS, .INTR => true,
        else => false,
    };
}

//----------------------------------------------------------------------------------------------------------------------
fn connectComplete(socket: Socket) !bool {
    const PollFd = if (windows) Winsock.PollFd else c.pollfd;
    const writable = if (windows) Winsock.POLLOUT else c.POLL.OUT;
    const poll = if (windows) Winsock.WSAPoll else c.poll;
    var fds = [_]PollFd{.{ .fd = socket, .events = writable }};
    const count = poll(&fds, 1, 0);
    if (count == 0 or (count < 0 and wouldBlock())) return false;
    if (count < 0 or fds[0].revents & writable == 0) return error.ConnectFailed;
    // Failed connects can also report writability. SO_ERROR holds the actual result.
    var status: i32 = undefined;
    var len: c.socklen_t = @sizeOf(i32);
    if (api.getsockopt(socket, c.SOL.SOCKET, c.SO.ERROR, &status, &len) != 0 or status != 0) {
        return error.ConnectFailed;
    }
    return true;
}

//======================================================================================================================
// Lobby addresses
//======================================================================================================================
/// Returns a possibly empty prefix of buf in network byte order. Call on lobby entry or refresh.
pub fn localLanIpv4s(buf: [][4]u8) [][4]u8 {
    var count: usize = 0;
    if (buf.len == 0) return buf;
    if (windows) {
        var table: IpAddrTable = undefined;
        var size: u32 = @sizeOf(IpAddrTable);
        if (GetIpAddrTable(&table, &size, 0) != 0) return buf[0..0];
        for (table.rows[0..table.count]) |row| {
            if (row.flags & (IpAddrTable.disconnected | IpAddrTable.deleted) != 0) continue;
            addAddress(buf, &count, row.address);
            if (count == buf.len) break;
        }
    } else {
        var first: ?*IfAddrs = null;
        if (getifaddrs(&first) != 0) return buf[0..0];
        defer freeifaddrs(first);
        var current = first;
        while (current) |iface| : (current = iface.next) {
            const flags: std.os.linux.IFF = @bitCast(@as(u16, @truncate(iface.flags)));
            if (!flags.UP or flags.LOOPBACK) continue;
            const addr = iface.addr orelse continue;
            if (addr.family != c.AF.INET) continue;
            const ipv4: *const Address = @ptrCast(@alignCast(addr));
            addAddress(buf, &count, ipv4.addr);
            if (count == buf.len) break;
        }
    }
    return buf[0..count];
}

//----------------------------------------------------------------------------------------------------------------------
fn addAddress(buf: [][4]u8, count: *usize, address: u32) void {
    const ip: [4]u8 = @bitCast(address);
    if (ip[0] == 0 or ip[0] == 127 or ip[0] >= 224) return;
    for (buf[0..count.*]) |existing| {
        if (std.mem.eql(u8, &existing, &ip)) return;
    }
    buf[count.*] = ip;
    count.* += 1;
}

//======================================================================================================================
// Platform declarations missing from std.c
//======================================================================================================================
const IfAddrs = extern struct {
    next: ?*IfAddrs,
    name: [*:0]const u8,
    flags: u32,
    addr: ?*c.sockaddr,
    netmask: ?*c.sockaddr,
    destination: ?*c.sockaddr,
    data: ?*anyopaque,
};

//----------------------------------------------------------------------------------------------------------------------
extern "c" fn getifaddrs(first: *?*IfAddrs) i32;

//----------------------------------------------------------------------------------------------------------------------
extern "c" fn freeifaddrs(first: ?*IfAddrs) void;

//----------------------------------------------------------------------------------------------------------------------
const IpAddrTable = extern struct {
    const disconnected = 0x0008;
    const deleted = 0x0040;

    count: u32,
    rows: [256]extern struct {
        address: u32,
        index: u32,
        mask: u32,
        broadcast: u32,
        reassembly: u32,
        unused: u16,
        flags: u16,
    },
};

//----------------------------------------------------------------------------------------------------------------------
extern "iphlpapi" fn GetIpAddrTable(table: *IpAddrTable, size: *u32, sort: i32) callconv(.winapi) u32;

//----------------------------------------------------------------------------------------------------------------------
const Winsock = struct {
    const WSAEWOULDBLOCK = 10035;
    const POLLOUT = 0x0010;
    const FIONBIO = 0x8004667e;

    const PollFd = extern struct {
        fd: Socket,
        events: i16,
        revents: i16 = 0,
    };

    const WSAData = extern struct {
        version: u16,
        high_version: u16,
        max_sockets: u16,
        max_datagram: u16,
        vendor_info: ?[*:0]u8,
        description: [257]u8,
        system_status: [129]u8,
    };

    fn nonBlocking(fd: Socket) !void {
        var enabled: u32 = 1;
        if (ioctlsocket(fd, FIONBIO, &enabled) != 0) return error.SocketError;
    }

    extern "ws2_32" fn WSAStartup(u16, *WSAData) callconv(.winapi) i32;
    extern "ws2_32" fn WSACleanup() callconv(.winapi) i32;
    extern "ws2_32" fn WSAGetLastError() callconv(.winapi) i32;
    extern "ws2_32" fn WSAPoll([*]PollFd, u32, i32) callconv(.winapi) i32;
    extern "ws2_32" fn socket(i32, i32, i32) callconv(.winapi) Socket;
    extern "ws2_32" fn closesocket(Socket) callconv(.winapi) i32;
    extern "ws2_32" fn ioctlsocket(Socket, u32, *u32) callconv(.winapi) i32;
    extern "ws2_32" fn bind(Socket, *const c.sockaddr, u32) callconv(.winapi) i32;
    extern "ws2_32" fn listen(Socket, i32) callconv(.winapi) i32;
    extern "ws2_32" fn accept(Socket, ?*c.sockaddr, ?*u32) callconv(.winapi) Socket;
    extern "ws2_32" fn connect(Socket, *const c.sockaddr, u32) callconv(.winapi) i32;
    extern "ws2_32" fn getsockname(Socket, *c.sockaddr, *u32) callconv(.winapi) i32;
    extern "ws2_32" fn setsockopt(Socket, i32, u32, *const anyopaque, u32) callconv(.winapi) i32;
    extern "ws2_32" fn getsockopt(Socket, i32, u32, *anyopaque, *u32) callconv(.winapi) i32;
    extern "ws2_32" fn send(Socket, [*]const u8, i32, i32) callconv(.winapi) i32;
    extern "ws2_32" fn recv(Socket, [*]u8, i32, i32) callconv(.winapi) i32;
};

//======================================================================================================================
// Transport tests
//======================================================================================================================
test "heartbeats are sent at two seconds and silence disconnects after eight seconds" {
    var server = try HostServer.init(0);
    defer server.close();
    try server.tick(20);
    try std.testing.expect(!server.connected());
    var client = try ClientSocket.init(.{ 127, 0, 0, 1 }, server.boundPort());
    defer client.close();
    for (0..1000) |_| {
        try server.tick(0);
        try client.tick(0);
        if (server.connected() and client.connected()) break;
        try std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake);
    } else return error.NoConnection;

    try server.tick(1.75);
    try client.tick(0);
    try std.testing.expect(try client.receive() == null);
    try server.tick(0.25);
    for (0..1000) |_| {
        try client.tick(0);
        if (try client.receive()) |message| {
            try std.testing.expect(message == .heartbeat);
            break;
        }
        try std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake);
    } else return error.NoHeartbeat;
    try server.tick(5.75);
    try std.testing.expect(server.connected());
    try std.testing.expectError(error.Timeout, server.tick(0.25));
    try std.testing.expect(!server.connected());
    for (0..1000) |_| {
        client.tick(0) catch |err| {
            try std.testing.expect(err == error.PeerDisconnected or err == error.SocketError);
            try std.testing.expect(!client.connected());
            break;
        };
        while (try client.receive()) |message| try std.testing.expect(message == .heartbeat);
        try std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake);
    } else return error.NoDisconnect;
}

//----------------------------------------------------------------------------------------------------------------------
test "compaction preserves a split frame followed by another complete frame" {
    var peer: HostServer = .{ .socket = invalid_socket };
    const rx = &peer.rx;
    rx.start = rx.bytes.len - 2;
    rx.end = rx.bytes.len;
    @memcpy(rx.bytes[rx.start..], &[_]u8{ 0, 1 });
    try std.testing.expect(try peer.receive() == null);
    var encoded: [protocol.max_frame_len]u8 = undefined;
    const bytes = try protocol.encode(.{ .leave = .{ .reason = .left } }, &encoded);
    @memcpy(rx.writable()[0 .. bytes.len - 2], bytes[2..]);
    rx.end += bytes.len - 2;
    rx.end += (try protocol.encode(.heartbeat, rx.writable())).len;
    try std.testing.expectEqual(.left, (try peer.receive()).?.leave.reason);
    try std.testing.expect((try peer.receive()).? == .heartbeat);
    try std.testing.expect(try peer.receive() == null);
}

//----------------------------------------------------------------------------------------------------------------------
test "lobby enumeration respects capacity and excludes loopback" {
    var buf: [8][4]u8 = undefined;
    try std.testing.expectEqual(0, localLanIpv4s(buf[0..0]).len);
    const addresses = localLanIpv4s(&buf);
    for (addresses, 0..) |ip, index| {
        try std.testing.expect(ip[0] != 0 and ip[0] != 127);
        for (addresses[0..index]) |other| try std.testing.expect(!std.mem.eql(u8, &ip, &other));
    }
}
