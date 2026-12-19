//! Resource storage priority and lookup. All returned strings belong to Orx.
const c = @import("orx_raw");
const rt = @import("runtime.zig");

//======================================================================================================================
// Built-in resource groups
//======================================================================================================================
pub const config_group = c.orxCONFIG_KZ_RESOURCE_GROUP;

//----------------------------------------------------------------------------------------------------------------------
pub const texture_group = c.orxTEXTURE_KZ_RESOURCE_GROUP;

//----------------------------------------------------------------------------------------------------------------------
pub const font_group = c.orxFONT_KZ_RESOURCE_GROUP;

//----------------------------------------------------------------------------------------------------------------------
pub const sound_group = c.orxSOUND_KZ_RESOURCE_GROUP;

//======================================================================================================================
// Storage management
//======================================================================================================================
/// In bootstrap, use addStorage(config_group, "data/config", true) to search that path first.
pub fn addStorage(group: [:0]const u8, storage: [:0]const u8, add_first: bool) rt.Error!void {
    try rt.checkStatus(c.orxResource_AddStorage(group.ptr, storage.ptr, rt.fromBool(add_first)));
}

//----------------------------------------------------------------------------------------------------------------------
/// A null group or storage matches every group or storage, respectively.
pub fn removeStorage(group: ?[:0]const u8, storage: ?[:0]const u8) rt.Error!void {
    try rt.checkStatus(c.orxResource_RemoveStorage(
        if (group) |g| g.ptr else null,
        if (storage) |s| s.ptr else null,
    ));
}

//----------------------------------------------------------------------------------------------------------------------
pub fn reloadStorage() rt.Error!void {
    try rt.checkStatus(c.orxResource_ReloadStorage());
}

//----------------------------------------------------------------------------------------------------------------------
/// Sync one group or all groups (null). Orx 1.17 dispatches events but always reports failure.
pub fn sync(group: ?[:0]const u8) rt.Error!void {
    try rt.checkStatus(c.orxResource_Sync(if (group) |g| g.ptr else null));
}

//======================================================================================================================
// Groups, storages and locations
//======================================================================================================================
pub fn getGroupCount() u32 {
    return c.orxResource_GetGroupCount();
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getGroup(index: u32) ?[:0]const u8 {
    const name = c.orxResource_GetGroup(index);
    return if (name == null) null else rt.string(name);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getStorageCount(group: [:0]const u8) u32 {
    return c.orxResource_GetStorageCount(group.ptr);
}

//----------------------------------------------------------------------------------------------------------------------
pub fn getStorage(group: [:0]const u8, index: u32) ?[:0]const u8 {
    const name = c.orxResource_GetStorage(group.ptr, index);
    return if (name == null) null else rt.string(name);
}

//----------------------------------------------------------------------------------------------------------------------
/// A sync or cache clear can invalidate a previously returned location.
pub fn locate(group: [:0]const u8, name: [:0]const u8) ?[:0]const u8 {
    const location = c.orxResource_Locate(group.ptr, name.ptr);
    return if (location == null) null else rt.string(location);
}
