const std = @import("std");
const c = @import("orx_raw");
const rt = @import("runtime.zig");
const data = @import("data_test.zig");
const callbacks = @import("callbacks_test.zig");
const input = @import("input.zig");
const config = @import("config.zig");
const math = @import("math.zig");
const Object = @import("object.zig").Object;
const Camera = @import("viewport.zig").Camera;

//----------------------------------------------------------------------------------------------------------------------
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

//======================================================================================================================
// Isolated Orx module graph
//======================================================================================================================
// Do not load any default config from the test runner's working directory.
fn skipDefaultConfig() callconv(.c) c.orxSTATUS {
    return c.orxSTATUS_FAILURE;
}

//----------------------------------------------------------------------------------------------------------------------
// Keep only the required dependencies of orxObject_Setup. The normal OBJECT and INPUT module
// graphs also initialize optional graphics, sound and hardware plugins.
fn setup() callconv(.c) void {
    const required = [_]c.orxMODULE_ID{
        c.orxMODULE_ID_CAMERA,
        c.orxMODULE_ID_CLOCK,
        c.orxMODULE_ID_FXPOINTER,
        c.orxMODULE_ID_SPAWNER,
        c.orxMODULE_ID_TIMELINE,
        c.orxMODULE_ID_TRIGGER,
    };
    for (required) |id| c.orxModule_AddDependency(c.orxMODULE_ID_USER_DEFINED, id);
}

//----------------------------------------------------------------------------------------------------------------------
test "headless Orx modules work together and release all dependencies" {
    try rt.checkStatus(c._orxDebug_Init());
    defer c._orxDebug_Exit();
    try rt.checkStatus(c.orxConfig_SetBootstrap(skipDefaultConfig));
    defer _ = c.orxConfig_SetBootstrap(null);

    {
        const root = c.orxMODULE_ID_USER_DEFINED;
        c.orxModule_Register(root, "Headless", setup, c.orxObject_Init, c.orxObject_Exit);
        try rt.checkStatus(c.orxModule_Init(root));
        defer c.orxModule_Exit(root);

        try expect(rt.toBool(c.orxModule_IsInitialized(c.orxMODULE_ID_CONFIG)));
        try expect(rt.toBool(c.orxModule_IsInitialized(c.orxMODULE_ID_EVENT)));
        try expect(rt.toBool(c.orxModule_IsInitialized(c.orxMODULE_ID_RESOURCE)));
        try expect(rt.toBool(c.orxModule_IsInitialized(c.orxMODULE_ID_SYSTEM)));
        try data.configValues();
        try data.resources();
        try callbacks.events();
        try callbacks.clocks();
        try cameraTransforms();
        try sceneObjects();
        try ownedHierarchy();
        try inputSets();

        try expect(!rt.toBool(c.orxModule_IsInitialized(c.orxMODULE_ID_DISPLAY)));
        try expect(!rt.toBool(c.orxModule_IsInitialized(c.orxMODULE_ID_RENDER)));
        try expect(!rt.toBool(c.orxModule_IsInitialized(c.orxMODULE_ID_SOUNDSYSTEM)));
        try expect(!rt.toBool(c.orxModule_IsInitialized(c.orxMODULE_ID_PLUGIN)));
    }

    for (0..c.orxMODULE_ID_TOTAL_NUMBER) |id| {
        try expect(!rt.toBool(c.orxModule_IsInitialized(@intCast(id))));
    }
}

//======================================================================================================================
// Device-independent scene state
//======================================================================================================================
fn cameraTransforms() !void {
    const camera: Camera = .{ .raw = c.orxCamera_Create(c.orxCAMERA_KU32_FLAG_2D) orelse return error.OrxFailure };
    defer rt.checkStatus(c.orxCamera_Delete(camera.raw)) catch unreachable;
    const position: math.Vec3 = .{ .x = 12, .y = 6, .z = -1 };
    try camera.setPosition(position);
    try camera.setFrustum(800, 600, 0, 20);
    try camera.setZoom(2);
    try camera.setRotation(0.5);
    try expectEqual(position, camera.getPosition());
    try expectEqual(math.Vec3{ .x = 800, .y = 600, .z = 20 }, camera.getFrustum().size());
    try expectEqual(2, camera.getZoom());
    try expectEqual(0.5, camera.getRotation());
    try std.testing.expectError(error.OrxFailure, camera.setZoom(0));
}

//----------------------------------------------------------------------------------------------------------------------
fn sceneObjects() !void {
    const section = "HeadlessObject";
    const offset: math.Vec3 = .{ .x = 3, .y = 7 };
    {
        var guard = try config.pushSection(section);
        defer guard.deinit();
        try config.setVec3("Position", offset);
    }
    defer config.clearSection(section) catch unreachable;
    const parent = try Object.createFromConfig(section);
    defer parent.delete() catch unreachable;
    const child = try Object.createFromConfig(section);
    defer child.delete() catch unreachable;

    try expect(parent.getGuid() != child.getGuid());
    try expectEqualStrings(section, child.getName());
    try child.setGroupName("TestGroup");
    try expectEqualStrings("TestGroup", child.getGroupName());
    try child.setParent(parent);
    try expectEqual(parent.raw, child.getParent().?.raw);
    try expectEqual(offset, child.getPosition().?);
    try expectEqual(offset.scale(2), child.getWorldPosition().?);
    try child.setParent(null);

    try child.setSize(.{ .x = 8, .y = 8 });
    try child.setPivot(.{ .x = 4, .y = 4 });
    try expectEqual(child.raw, Object.pick(offset, "TestGroup").?.raw);
    try expect(Object.pick(offset.xy().xyz(1), "TestGroup") == null);

    child.setOwner(parent);
    defer child.setOwner(null);
    try expectEqual(parent.raw, child.getOwner().?.raw);
    try expectEqual(child.raw, parent.getOwnedChild().?.raw);
    try expect(child.getOwnedSibling() == null);
    parent.enableRecursive(false);
    try expect(!child.isEnabled());
    parent.enableRecursive(true);
    try expect(child.isEnabled());
    try expect(!child.hasFX());
    try child.addUniqueFX(section);
    try expect(child.hasFX());
    try child.removeAllFX();
    try expect(!child.hasFX());
    try std.testing.expectError(error.OrxFailure, child.setColor(.{}));
    try std.testing.expectError(error.OrxFailure, child.setTargetAnim(null));

    var value: u64 = 42;
    child.setUserData(&value);
    try expectEqual(&value, child.getUserData(u64).?);
    child.setUserData(null);
    try expect(child.getUserData(u64) == null);
}

//----------------------------------------------------------------------------------------------------------------------
fn ownedHierarchy() !void {
    const source =
        \\[OwnedRoot]
        \\ChildList = OwnedNode # OwnedNode
        \\[OwnedNode]
        \\ChildList = OwnedLeaf
        \\[OwnedLeaf]
        \\Position = (1, 2, 0)
        \\
    ;
    var buffer = source.*;
    try config.loadFromMemory(&buffer);
    defer config.clearSection("OwnedLeaf") catch unreachable;
    defer config.clearSection("OwnedNode") catch unreachable;
    defer config.clearSection("OwnedRoot") catch unreachable;
    const parent = try Object.createFromConfig("OwnedRoot");
    defer parent.delete() catch unreachable;

    try expect(parent.findOwnedChild("") == null);
    try expect(parent.findOwnedChild("Missing") == null);
    const first = parent.findOwnedChild("OwnedNode").?;
    const second = parent.findOwnedChild("OwnedNode[1]").?;
    const leaf = parent.findOwnedChild("OwnedNode[1].OwnedLeaf").?;
    try expect(first.raw != second.raw);
    try expectEqual(second.raw, leaf.getOwner().?.raw);

    var children = parent.ownedChildren();
    try expectEqual(first.raw, children.next().?.raw);
    try expectEqual(second.raw, children.next().?.raw);
    try expect(children.next() == null);
    var empty = leaf.ownedChildren();
    try expect(empty.next() == null);

    for ([_]bool{ true, false }) |paused| {
        parent.pauseRecursive(paused);
        for ([_]Object{ parent, first, second, leaf }) |object| try expectEqual(paused, object.isPaused());
    }
}

//----------------------------------------------------------------------------------------------------------------------
fn inputSets() !void {
    // Initialize only the logical input layer, after the last clock tick, so no device is polled.
    try rt.checkStatus(c.orxInput_Init());
    defer c.orxInput_Exit();
    try input.selectSet("Base");
    {
        var guard = try input.pushSet("Menu");
        defer guard.deinit();
        try expectEqualStrings("Menu", input.getCurrentSet());
        try expect(input.isSetEnabled("Menu"));
    }
    try expectEqualStrings("Base", input.getCurrentSet());
    try input.enableSet("Menu", true);
    try expect(input.isSetEnabled("Menu"));
    try input.enableSet("Menu", false);
    try expect(!input.isSetEnabled("Menu"));
}
