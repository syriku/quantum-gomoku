const std = @import("std");

//======================================================================================================================
// Desktop rules module and tests
//======================================================================================================================
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const quickjs = b.dependency("quickjs", .{ .target = target, .optimize = optimize });
    const rules = b.addModule("rules", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "quickjs", .module = quickjs.module("quickjs") }},
    });
    rules.addAnonymousImport("rules_bytecode", .{ .root_source_file = buildBytecode(b, optimize) });
    rules.addAnonymousImport("bridge_vectors", .{ .root_source_file = b.path("../rules/test/bridge-vectors.json") });

    const tests = b.addTest(.{ .root_module = rules });
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run rules bridge tests").dependOn(&run_tests.step);
}

//----------------------------------------------------------------------------------------------------------------------
fn buildBytecode(b: *std.Build, optimize: std.builtin.OptimizeMode) std.Build.LazyPath {
    const pnpm = if (b.graph.host.result.os.tag == .windows) "pnpm.cmd" else "pnpm";
    const bundle = b.addSystemCommand(&.{ pnpm, "--silent", "--filter", "@quantum/rules", "run", "build:bundle" });
    bundle.setCwd(b.path("../.."));
    bundle.addArg("--log-level=warning");
    for ([_][]const u8{ "bridge", "index", "types", "rng", "judge", "match" }) |name| {
        bundle.addFileInput(b.path(b.fmt("../rules/src/{s}.ts", .{name})));
    }
    bundle.addFileInput(b.path("../rules/package.json"));
    // pnpm starts esbuild in the selected package directory, independent of the build's working directory.
    const filename = "rules.bundle.js";
    const js = bundle.addOutputFileArg2(filename, .{ .prefix = "--outfile=", .make_absolute = true });

    const host = b.dependency("quickjs", .{ .target = b.graph.host, .optimize = optimize });
    const compile = b.addRunArtifact(host.artifact("qjs-compile"));
    // QuickJS records the input filename in the bytecode. Keep the cache path out of it.
    compile.setCwd(js.dirname());
    compile.addFileInput(js);
    compile.addArg(filename);
    return compile.addOutputFileArg2("rules.qbc", .{});
}
