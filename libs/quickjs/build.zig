const std = @import("std");
const Translator = @import("translate_c").Translator;

//======================================================================================================================
// QuickJS-NG core and C API
//======================================================================================================================
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const qjs = b.dependency("quickjs_ng", .{});
    const engine = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const bindings: Translator = .init(b.dependency("translate_c", .{}), .{
        .name = "quickjs_raw",
        .c_source_file = qjs.path("quickjs.h"),
        .target = target,
        .optimize = optimize,
        .extra_args = &.{"-std=gnu11"},
    });

    // Match the static qjs target with QJS_BUILD_LIBC off. quickjs.h provides QJS_VERSION_*.
    engine.addIncludePath(qjs.path("."));
    // Unoptimized JS_CallInternal frames exhaust a 512 KiB JS stack after just a few nested calls on Windows.
    // Keep assertions and debug info while letting Clang reuse stack slots in the interpreter.
    const c_flags = [_][]const u8{ "-std=gnu11", "-funsigned-char" };
    engine.addCSourceFiles(.{
        .root = qjs.path("."),
        .files = &.{ "dtoa.c", "libregexp.c", "libunicode.c", "quickjs.c" },
        .flags = if (optimize == .debug) &(c_flags ++ .{"-Og"}) else &c_flags,
    });
    engine.addCMacro("QUICKJS_NG_BUILD", "1");
    engine.addCMacro("_GNU_SOURCE", "1");
    if (target.result.os.tag == .windows) {
        engine.addCMacro("WIN32_LEAN_AND_MEAN", "1");
        engine.addCMacro("_WIN32_WINNT", "0x0601");
        engine.addCMacro("_CRT_SECURE_NO_WARNINGS", "1");
        engine.addCMacro("_CRT_NONSTDC_NO_DEPRECATE", "1");
    } else {
        for ([_][]const u8{ "m", "dl", "pthread" }) |lib| bindings.mod.linkSystemLibrary(lib, .{});
    }
    bindings.linkLibrary(b.addLibrary(.{ .name = "qjs", .root_module = engine }));

    const api = b.addModule("quickjs", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "quickjs_raw", .module = bindings.mod }},
    });
    const compiler = b.addExecutable(.{
        .name = "qjs-compile",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/compiler.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "quickjs", .module = api }},
        }),
    });
    b.installArtifact(compiler);

    const tests = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "quickjs", .module = api }},
    });
    const test_step = b.step("test", "Run QuickJS and bytecode compiler tests");
    addCompilerTests(b, test_step, tests, compiler);
    const run_tests = b.addRunArtifact(b.addTest(.{ .root_module = tests }));
    test_step.dependOn(&run_tests.step);
}

//----------------------------------------------------------------------------------------------------------------------
fn addCompilerTests(
    b: *std.Build,
    step: *std.Build.Step,
    tests: *std.Build.Module,
    compiler: *std.Build.Step.Compile,
) void {
    const files = b.addWriteFiles();
    const script = b.addRunArtifact(compiler);
    script.addFileArg(files.add("script.js", "6 * 7"));
    tests.addAnonymousImport("script.qbc", .{ .root_source_file = script.addOutputFileArg2("script.qbc", .{}) });

    const module = b.addRunArtifact(compiler);
    module.addArg("--module");
    module.addFileArg(files.add("module.js", "export const x = 42; globalThis.answer = x;"));
    tests.addAnonymousImport("module.qbc", .{ .root_source_file = module.addOutputFileArg2("module.qbc", .{}) });

    const invalid = b.addRunArtifact(compiler);
    invalid.addFileArg(files.add("invalid.js", "let = ;"));
    _ = invalid.addOutputFileArg2("invalid.qbc", .{});
    invalid.expectExitCode(1);
    invalid.expectStdErrMatch("SyntaxError");
    step.dependOn(&invalid.step);
}
