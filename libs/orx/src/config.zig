//! Scalar lookups follow Orx defaults (zero, false or an empty string) and select a random item from lists.
//! Use hasValue to distinguish missing keys. Returned strings are borrowed and may change on later Orx calls.
//! Empty keys, section names and filenames yield query defaults or error.OrxFailure on writes and loads.
const std = @import("std");
const c = @import("orx_raw");
const rt = @import("runtime.zig");
const Vec3 = @import("math.zig").Vec3;

//======================================================================================================================
// Configuration files
//======================================================================================================================
// A sentinel slice may contain an earlier NUL. Orx asserts on empty C strings in debug builds.
fn isEmpty(value: [:0]const u8) bool {
    return value.len == 0 or value[0] == 0;
}

//----------------------------------------------------------------------------------------------------------------------
pub fn load(filename: [:0]const u8) rt.Error!void {
    if (isEmpty(filename)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_Load(filename.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
/// Orx parses in place. End the final line with a newline and keep the sentinel outside the byte count.
pub fn loadFromMemory(buffer: [:0]u8) rt.Error!void {
    if (buffer.len == 0 or buffer.len > std.math.maxInt(u32)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_LoadFromMemory(buffer.ptr, @intCast(buffer.len)));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn save(filename: [:0]const u8, encrypt: bool) rt.Error!void {
    if (isEmpty(filename)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_Save(filename.ptr, rt.fromBool(encrypt), null));
}

//----------------------------------------------------------------------------------------------------------------------
/// Release outstanding section guards before clearing the configuration.
pub fn clear() rt.Error!void {
    try rt.checkStatus(c.orxConfig_Clear(null));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn reloadHistory() rt.Error!void {
    try rt.checkStatus(c.orxConfig_ReloadHistory());
}

//======================================================================================================================
// Section stack and keys
//======================================================================================================================
/// Pop in reverse order using defer. Do not clear a section while it is on the stack.
pub const SectionGuard = struct {
    active: bool = true,

    pub fn deinit(self: *SectionGuard) void {
        if (!self.active) return;
        rt.checkStatus(c.orxConfig_PopSection()) catch unreachable;
        self.active = false;
    }
};

//----------------------------------------------------------------------------------------------------------------------
pub fn pushSection(name: [:0]const u8) rt.Error!SectionGuard {
    if (isEmpty(name)) return error.OrxFailure;
    if (std.mem.findScalar(u8, name, '@') != null) {
        try pushInheritedSection(name);
    } else {
        try rt.checkStatus(c.orxConfig_PushSection(name.ptr));
    }
    return .{};
}

//----------------------------------------------------------------------------------------------------------------------
// Orx temporarily writes through its const pointer to split child and parent names at '@'.
// Use the same line capacity as the Orx 1.17 file reader.
fn pushInheritedSection(name: [:0]const u8) rt.Error!void {
    var buffer: [16384]u8 = undefined;
    if (name.len >= buffer.len) return error.OrxFailure;
    @memcpy(buffer[0..name.len], name);
    buffer[name.len] = 0;
    try rt.checkStatus(c.orxConfig_PushSection(&buffer));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getCurrentSection() [:0]const u8 {
    return rt.string(c.orxConfig_GetCurrentSection());
}

//----------------------------------------------------------------------------------------------------------------------
pub fn hasSection(name: [:0]const u8) bool {
    if (isEmpty(name)) return false;
    return rt.toBool(c.orxConfig_HasSection(name.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn hasValue(key: [:0]const u8) bool {
    if (isEmpty(key)) return false;
    return rt.toBool(c.orxConfig_HasValue(key.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn clearSection(name: [:0]const u8) rt.Error!void {
    if (isEmpty(name)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_ClearSection(name.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn clearValue(key: [:0]const u8) rt.Error!void {
    if (isEmpty(key)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_ClearValue(key.ptr));
}

//======================================================================================================================
// Typed values
//======================================================================================================================
pub fn getBool(key: [:0]const u8) bool {
    if (isEmpty(key)) return false;
    return rt.toBool(c.orxConfig_GetBool(key.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn setBool(key: [:0]const u8, value: bool) rt.Error!void {
    if (isEmpty(key)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_SetBool(key.ptr, rt.fromBool(value)));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getI32(key: [:0]const u8) i32 {
    if (isEmpty(key)) return 0;
    return c.orxConfig_GetS32(key.ptr);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn setI32(key: [:0]const u8, value: i32) rt.Error!void {
    if (isEmpty(key)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_SetS32(key.ptr, value));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getI64(key: [:0]const u8) i64 {
    if (isEmpty(key)) return 0;
    return c.orxConfig_GetS64(key.ptr);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn setI64(key: [:0]const u8, value: i64) rt.Error!void {
    if (isEmpty(key)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_SetS64(key.ptr, value));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getU32(key: [:0]const u8) u32 {
    if (isEmpty(key)) return 0;
    return c.orxConfig_GetU32(key.ptr);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn setU32(key: [:0]const u8, value: u32) rt.Error!void {
    if (isEmpty(key)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_SetU32(key.ptr, value));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getU64(key: [:0]const u8) u64 {
    if (isEmpty(key)) return 0;
    return c.orxConfig_GetU64(key.ptr);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn setU64(key: [:0]const u8, value: u64) rt.Error!void {
    if (isEmpty(key)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_SetU64(key.ptr, value));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getF32(key: [:0]const u8) f32 {
    if (isEmpty(key)) return 0;
    return c.orxConfig_GetFloat(key.ptr);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn setF32(key: [:0]const u8, value: f32) rt.Error!void {
    if (isEmpty(key)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_SetFloat(key.ptr, value));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getString(key: [:0]const u8) [:0]const u8 {
    if (isEmpty(key)) return "";
    return rt.string(c.orxConfig_GetString(key.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn setString(key: [:0]const u8, value: [:0]const u8) rt.Error!void {
    if (isEmpty(key)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_SetString(key.ptr, value.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getVec3(key: [:0]const u8) ?Vec3 {
    if (isEmpty(key)) return null;
    var raw: c.orxVECTOR = undefined;
    if (c.orxConfig_GetVector(key.ptr, &raw) == null) return null;
    return Vec3.fromRaw(raw);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn setVec3(key: [:0]const u8, value: Vec3) rt.Error!void {
    if (isEmpty(key)) return error.OrxFailure;
    try rt.checkStatus(c.orxConfig_SetVector(key.ptr, &value.toRaw()));
}

//======================================================================================================================
// Indexed list access
//======================================================================================================================
pub fn getListCount(key: [:0]const u8) usize {
    if (isEmpty(key)) return 0;
    return @intCast(c.orxConfig_GetListCount(key.ptr));
}

//----------------------------------------------------------------------------------------------------------------------
// Orx stores list length in a u16 and asserts that indices are strictly below 0xFFFF.
fn listIndex(index: usize) ?i32 {
    if (index >= std.math.maxInt(u16)) return null;
    return @intCast(index);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getListString(key: [:0]const u8, index: usize) [:0]const u8 {
    if (isEmpty(key)) return "";
    return rt.string(c.orxConfig_GetListString(key.ptr, listIndex(index) orelse return ""));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getListBool(key: [:0]const u8, index: usize) bool {
    if (isEmpty(key)) return false;
    return rt.toBool(c.orxConfig_GetListBool(key.ptr, listIndex(index) orelse return false));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getListI32(key: [:0]const u8, index: usize) i32 {
    if (isEmpty(key)) return 0;
    return c.orxConfig_GetListS32(key.ptr, listIndex(index) orelse return 0);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getListI64(key: [:0]const u8, index: usize) i64 {
    if (isEmpty(key)) return 0;
    return c.orxConfig_GetListS64(key.ptr, listIndex(index) orelse return 0);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getListU32(key: [:0]const u8, index: usize) u32 {
    if (isEmpty(key)) return 0;
    return c.orxConfig_GetListU32(key.ptr, listIndex(index) orelse return 0);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getListU64(key: [:0]const u8, index: usize) u64 {
    if (isEmpty(key)) return 0;
    return c.orxConfig_GetListU64(key.ptr, listIndex(index) orelse return 0);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getListF32(key: [:0]const u8, index: usize) f32 {
    if (isEmpty(key)) return 0;
    return c.orxConfig_GetListFloat(key.ptr, listIndex(index) orelse return 0);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getListVec3(key: [:0]const u8, index: usize) ?Vec3 {
    if (isEmpty(key)) return null;
    var raw: c.orxVECTOR = undefined;
    if (c.orxConfig_GetListVector(key.ptr, listIndex(index) orelse return null, &raw) == null) return null;
    return Vec3.fromRaw(raw);
}
