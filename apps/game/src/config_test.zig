//! Exercise the real Orx include parser and storage search without opening display, sound or input devices.
const std = @import("std");
const orx = @import("orx");

//----------------------------------------------------------------------------------------------------------------------
const c = orx.c;
const config = orx.config;
const resource = orx.resource;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectStrings = std.testing.expectEqualStrings;

//======================================================================================================================
// Config graph and files
//======================================================================================================================
fn skipDefault() callconv(.c) c.orxSTATUS {
    return c.orxSTATUS_FAILURE;
}

//----------------------------------------------------------------------------------------------------------------------
fn requireSection(name: [:0]const u8) !void {
    errdefer std.debug.print("Missing config section [{s}]\n", .{name});
    try expect(config.hasSection(name));
    // Orx can create an empty section implicitly if a parent name is misspelled.
    try expect(orx.runtime.string(c.orxConfig_GetOrigin(name.ptr)).len != 0);
}

//----------------------------------------------------------------------------------------------------------------------
fn texturePath(name: [:0]const u8) ![]const u8 {
    errdefer std.debug.print("Missing texture {s}\n", .{name});
    const location = resource.locate(resource.texture_group, name) orelse return error.MissingTexture;
    const path = orx.runtime.string(c.orxResource_GetPath(location.ptr));
    try std.Io.Dir.cwd().access(std.testing.io, path, .{});
    return path;
}

//----------------------------------------------------------------------------------------------------------------------
fn checkReferences() !void {
    for (0..c.orxConfig_GetSectionCount()) |index| {
        const name = orx.runtime.string(c.orxConfig_GetSection(@intCast(index)));
        // Resource.Font and Resource.Texture are storage lists, not object references.
        if (std.mem.eql(u8, name, "Resource")) continue;
        if (orx.runtime.string(c.orxConfig_GetOrigin(name.ptr)).len == 0) continue;
        var section = try config.pushSection(name);
        defer section.deinit();
        const parent = orx.runtime.string(c.orxConfig_GetParent(name.ptr));
        if (parent.len != 0) try requireSection(parent);
        for ([_][:0]const u8{ "Camera", "Graphic", "Text", "Font", "SlotList", "FXList", "ChildList" }) |key| {
            if (!config.hasValue(key)) continue;
            for (0..config.getListCount(key)) |i| try requireSection(config.getListString(key, i));
        }
        if (config.hasValue("Texture")) {
            const texture = config.getString("Texture");
            if (!std.mem.eql(u8, texture, "pixel")) _ = try texturePath(texture);
        }
    }
}

//----------------------------------------------------------------------------------------------------------------------
fn checkPng(path: []const u8, width: u32, height: u32) !void {
    var header: [24]u8 = undefined;
    const bytes = try std.Io.Dir.cwd().readFile(std.testing.io, path, &header);
    try expectEqual(header.len, bytes.len);
    try expectStrings("\x89PNG\r\n\x1a\n", header[0..8]);
    try expectEqual(width, std.mem.readInt(u32, header[16..20], .big));
    try expectEqual(height, std.mem.readInt(u32, header[20..24], .big));
}

//----------------------------------------------------------------------------------------------------------------------
fn checkManifest() !void {
    const Asset = struct { id: [:0]const u8, png: []const u8, width: u32, height: u32 };
    const Manifest = struct { assets: []const Asset };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const cwd = std.Io.Dir.cwd();
    const contents = try cwd.readFileAlloc(std.testing.io, "resources/manifest.json", gpa, .limited(65536));
    const manifest = try std.json.parseFromSliceLeaky(Manifest, gpa, contents, .{ .ignore_unknown_fields = true });
    for (manifest.assets) |asset| {
        try requireSection(asset.id);
        var section = try config.pushSection(asset.id);
        defer section.deinit();
        const name = config.getString("Texture");
        try expectStrings(std.fs.path.basename(asset.png), name);
        try expectStrings("center", config.getString("Pivot"));
        try checkPng(try texturePath(name), asset.width, asset.height);
    }
}

//======================================================================================================================
// Headless integration
//======================================================================================================================
test "quantum.ini resolves every object, FX slot, manifest PNG and printable ASCII cell" {
    try orx.checkStatus(c._orxDebug_Init());
    defer c._orxDebug_Exit();
    try orx.checkStatus(c.orxConfig_SetBootstrap(skipDefault));
    defer _ = c.orxConfig_SetBootstrap(null);
    try orx.checkStatus(c.orxModule_Init(c.orxMODULE_ID_CONFIG));
    defer c.orxModule_Exit(c.orxMODULE_ID_CONFIG);

    try resource.addStorage(resource.config_group, "data/config", true);
    // The debug engine logs every include twice, even for a successful load.
    c._orxDebug_EnableLevel(c.orxDEBUG_LEVEL_CONFIG, 0);
    defer c._orxDebug_EnableLevel(c.orxDEBUG_LEVEL_CONFIG, 1);
    try config.load("quantum.ini");
    try resource.reloadStorage();
    try expect(!orx.runtime.toBool(c.orxModule_IsInitialized(c.orxMODULE_ID_DISPLAY)));

    for ([_][:0]const u8{
        "Display", "MainViewport", "MainCamera",   "Resource",      "Input",    "Desk",      "Board",   "CollapseVeil",
        "Shadow",  "Stone",        "Ghost",        "Reticle",       "LastMove", "WinBeam",   "WinRing", "UiLabel",
        "UiRect",  "UiFont",       "PlacementPop", "CollapseFlash", "WinPulse", "ArmedGlow",
    }) |name| try requireSection(name);
    try checkReferences();
    try checkManifest();

    var section = try config.pushSection("UiFont");
    defer section.deinit();
    const list = config.getString("CharacterList");
    try expectEqual(95, list.len);
    for (list, 32..) |byte, ascii| try expectEqual(ascii, byte);
    try expectEqual(orx.Vec3{ .x = 24, .y = 40 }, config.getVec3("CharacterSize").?);
    try checkPng(try texturePath(config.getString("Texture")), 384, 240);
}
