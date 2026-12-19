const std = @import("std");

//======================================================================================================================
// Rules module and tests
//======================================================================================================================
pub fn build(b: *std.Build) void {
    const rules = b.addModule("rules", .{
        .root_source_file = b.path("src/root.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });

    const tests = b.addTest(.{ .root_module = rules });
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run rules tests").dependOn(&run_tests.step);
}
