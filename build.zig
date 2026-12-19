const std = @import("std");

//======================================================================================================================
// Workspace build, run and tests
//======================================================================================================================
pub fn build(b: *std.Build) void {
    const options = .{
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    };
    const rules = b.dependency("rules", options);
    const orx = b.dependency("orx", options);
    const game = b.dependency("game", options);

    const exe = game.artifact("quantum");
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.setCwd(b.path("."));
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Run quantum").dependOn(&run.step);

    const test_rules = b.step("test-rules", "Run rules tests");
    test_rules.dependOn(testStep(rules));

    const test_orx = b.step("test-orx", "Run Orx tests");
    test_orx.dependOn(testStep(orx));

    const tests = b.step("test", "Run all workspace tests");
    tests.dependOn(test_rules);
    tests.dependOn(test_orx);
    tests.dependOn(testStep(game));
}

//----------------------------------------------------------------------------------------------------------------------
fn testStep(package: *std.Build.Dependency) *std.Build.Step {
    return &package.builder.top_level_steps.get("test").?.step;
}
