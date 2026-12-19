const std = @import("std");
const c = @import("orx_raw");
const rt = @import("runtime.zig");
const config = @import("config.zig");
const resource = @import("resource.zig");
const Vec3 = @import("math.zig").Vec3;

//----------------------------------------------------------------------------------------------------------------------
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;

//======================================================================================================================
// Headless config and resource tests
//======================================================================================================================
pub fn configValues() !void {
    const initial = config.getCurrentSection();
    var empty = "".*;
    try expectError(error.OrxFailure, config.loadFromMemory(&empty));

    const source =
        \\[ZigConfigTest]
        \\Names = red # green # blue
        \\Flags = false # true
        \\Numbers = 4 # -9 # -5000000000 # 10000000000
        \\Weights = 1.25 # 0.5
        \\Points = (1, 2, 3) # (-4, 5, 6)
        \\
    ;
    var buffer = source.*;
    try config.loadFromMemory(&buffer);
    try expect(config.hasSection("ZigConfigTest"));
    try expectEqualStrings(initial, config.getCurrentSection());

    {
        var guard = try config.pushSection("ZigConfigTest");
        defer guard.deinit();
        try emptyNames("");
        try emptyNames("\x00ignored");
        try expectEqualStrings("ZigConfigTest", config.getCurrentSection());
        try expectEqual(3, config.getListCount("Names"));
        try expectEqualStrings("green", config.getListString("Names", 1));
        try expect(config.getListBool("Flags", 1));
        try expectEqual(4, config.getListU32("Numbers", 0));
        try expectEqual(-9, config.getListI32("Numbers", 1));
        try expectEqual(-5_000_000_000, config.getListI64("Numbers", 2));
        try expectEqual(10_000_000_000, config.getListU64("Numbers", 3));
        try expectEqual(1.25, config.getListF32("Weights", 0));
        const point = Vec3{ .x = -4, .y = 5, .z = 6 };
        try expectEqual(point, config.getListVec3("Points", 1).?);
        try expect(config.getListVec3("Points", 0xffff) == null);

        try config.setBool("Enabled", true);
        try config.setI32("Offset", -50);
        try config.setI64("Signed", -5_000_000_000);
        try config.setU32("Mask", 3_000_000_000);
        try config.setU64("Unsigned", 10_000_000_000);
        try config.setF32("Weight", 2.5);
        try config.setString("Label", "sample");
        try config.setVec3("Point", point);
        try expect(config.getBool("Enabled"));
        try expectEqual(-50, config.getI32("Offset"));
        try expectEqual(-5_000_000_000, config.getI64("Signed"));
        try expectEqual(3_000_000_000, config.getU32("Mask"));
        try expectEqual(10_000_000_000, config.getU64("Unsigned"));
        try expectEqual(2.5, config.getF32("Weight"));
        try expectEqualStrings("sample", config.getString("Label"));
        try expectEqual(point, config.getVec3("Point").?);
        try expect(config.hasValue("Label"));
        try config.clearValue("Label");
        try expect(!config.hasValue("Label"));

        {
            var child = try config.pushSection("ZigConfigChild@ZigConfigTest");
            defer child.deinit();
            try expectEqualStrings("ZigConfigChild", config.getCurrentSection());
            try expect(config.getBool("Enabled"));
        }
        try expectEqualStrings("ZigConfigTest", config.getCurrentSection());
    }

    try expectEqualStrings(initial, config.getCurrentSection());
    try config.clearSection("ZigConfigChild");
    try config.clearSection("ZigConfigTest");
    try expect(!config.hasSection("ZigConfigTest"));
}

//----------------------------------------------------------------------------------------------------------------------
fn emptyNames(name: [:0]const u8) !void {
    try expectError(error.OrxFailure, config.load(name));
    try expectError(error.OrxFailure, config.save(name, false));
    try expectError(error.OrxFailure, config.pushSection(name));
    try expectError(error.OrxFailure, config.clearSection(name));
    try expectError(error.OrxFailure, config.clearValue(name));
    try expect(!config.hasSection(name));
    try expect(!config.hasValue(name));

    try expect(!config.getBool(name));
    try expectEqual(0, config.getI32(name));
    try expectEqual(0, config.getI64(name));
    try expectEqual(0, config.getU32(name));
    try expectEqual(0, config.getU64(name));
    try expectEqual(0, config.getF32(name));
    try expectEqualStrings("", config.getString(name));
    try expect(config.getVec3(name) == null);

    try expectEqual(0, config.getListCount(name));
    try expect(!config.getListBool(name, 0));
    try expectEqual(0, config.getListI32(name, 0));
    try expectEqual(0, config.getListI64(name, 0));
    try expectEqual(0, config.getListU32(name, 0));
    try expectEqual(0, config.getListU64(name, 0));
    try expectEqual(0, config.getListF32(name, 0));
    try expectEqualStrings("", config.getListString(name, 0));
    try expect(config.getListVec3(name, 0) == null);

    try expectError(error.OrxFailure, config.setBool(name, true));
    try expectError(error.OrxFailure, config.setI32(name, 1));
    try expectError(error.OrxFailure, config.setI64(name, 1));
    try expectError(error.OrxFailure, config.setU32(name, 1));
    try expectError(error.OrxFailure, config.setU64(name, 1));
    try expectError(error.OrxFailure, config.setF32(name, 1));
    try expectError(error.OrxFailure, config.setString(name, "value"));
    try expectError(error.OrxFailure, config.setVec3(name, .{}));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn resources() !void {
    const group = "ZigResourceTest";
    const storage = "data/config";
    const name = "fixture.ini";
    try resource.reloadStorage();
    try resource.addStorage(group, storage, true);
    defer resource.removeStorage(group, storage) catch unreachable;
    try expect(resource.getGroup(0) != null);
    try expect(resource.getGroup(resource.getGroupCount()) == null);
    try expectEqualStrings(storage, resource.getStorage(group, 0).?);
    try expect(resource.getStorage(group, resource.getStorageCount(group)) == null);

    // Use the built-in memory resource type, independent of the test runner's working directory.
    const contents = "[Fixture]\n";
    try rt.checkStatus(c.orxResource_SetMemoryResource(group, storage, name, contents.len, contents));
    defer _ = c.orxResource_SetMemoryResource(group, storage, name, 0, null);
    defer _ = c.orxResource_ClearCache(group);
    try expectEqualStrings("mem:ZigResourceTest:data/config/fixture.ini", resource.locate(group, name).?);
    try expectError(error.OrxFailure, resource.sync(group));
}
