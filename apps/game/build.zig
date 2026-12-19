const std = @import("std");

//======================================================================================================================
// Game executable and tests
//======================================================================================================================
pub fn build(b: *std.Build) void {
    const options = .{
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    };
    const exe = b.addExecutable(.{
        .name = "quantum",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = options.target,
            .optimize = options.optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "rules", .module = b.dependency("rules", options).module("rules") },
                .{ .name = "orx", .module = b.dependency("orx", options).module("orx") },
            },
        }),
    });
    if (options.target.result.os.tag == .windows) {
        exe.root_module.linkSystemLibrary("ws2_32", .{});
        exe.root_module.linkSystemLibrary("iphlpapi", .{});
    }
    b.installArtifact(exe);

    const workspace = b.path("../..");
    const run = b.addRunArtifact(exe);
    run.setCwd(workspace);
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Run quantum").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = exe.root_module });
    const run_tests = b.addRunArtifact(tests);
    run_tests.setCwd(workspace);
    b.step("test", "Run game tests").dependOn(&run_tests.step);
}
