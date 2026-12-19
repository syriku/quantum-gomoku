const std = @import("std");
const Translator = @import("translate_c").Translator;

//======================================================================================================================
// Orx desktop engine and C API
//======================================================================================================================
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const orx = b.dependency("orx", .{});
    const external = b.dependency("orx_extern", .{});
    const headers = orx.path("code/include");
    const debug = optimize == .debug;

    const engine = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
    });
    const bindings: Translator = .init(b.dependency("translate_c", .{}), .{
        .name = "orx_raw",
        .c_source_file = orx.path("code/include/orx.h"),
        .target = target,
        .optimize = optimize,
        // Interpret empty parameter lists in Orx callback typedefs as zero arguments.
        .extra_args = &.{"-std=c23"},
    });
    engine.addIncludePath(headers);
    bindings.addIncludePath(headers);

    // The source archive lacks the orxBuild.h normally generated from Git history.
    engine.addCMacro("__orxVERSION_BUILD__", "0");
    bindings.defineCMacro("__orxVERSION_BUILD__", "0");
    engine.addCMacro("__orxEMBEDDED__", "1");
    bindings.defineCMacro("__orxSTATIC__", "1");
    if (debug) {
        engine.addCMacro("__orxDEBUG__", "1");
        bindings.defineCMacro("__orxDEBUG__", "1");
    }
    if (target.result.os.tag == .windows and optimize == .safe) {
        // MinGW's fortified memset passes a logical expression to this builtin. Make C's implicit
        // bool-to-int conversion explicit for translate_c in the inline orx_Execute body.
        bindings.run.addArg("-D__builtin_object_size(p,t)=__builtin_object_size((p),(t)+0)");
    }

    for (include_dirs) |dir| engine.addIncludePath(external.path(dir));
    engine.addCSourceFiles(.{ .root = orx.path("code/src"), .files = &sources });
    // Orx 1.17 forms each event ID mask as (orxU32)(1 << i), including i == 31.
    engine.addCSourceFile(.{
        .file = orx.path("code/src/core/orxEvent.c"),
        .flags = &.{"-fno-sanitize=shift-base"},
    });
    // The profiler shifts a time-derived signed watermark into the marker ID's high bits.
    engine.addCSourceFile(.{
        .file = orx.path("code/src/debug/orxProfiler.c"),
        .flags = &.{"-fno-sanitize=shift-base"},
    });
    engine.addCSourceFile(.{
        .file = orx.path("code/src/plugin/orxPlugin_EmbeddedList.cpp"),
        .flags = &.{ "-std=c++11", "-fno-exceptions", "-fno-rtti" },
    });

    linkPlatform(b, bindings, engine, external, target.result, debug);

    const api = b.addModule("orx", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "orx_raw", .module = bindings.mod }},
    });

    const tests = b.addTest(.{ .root_module = api });
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run Orx tests").dependOn(&run_tests.step);
}

//----------------------------------------------------------------------------------------------------------------------
fn platformDir(target: std.Target) ?[]const u8 {
    // Match the ABI of the prebuilt libraries shipped in orx-extern.
    if (target.cpu.arch != .x86_64 or target.abi != .gnu) return null;
    return switch (target.os.tag) {
        .windows => "mingw/64",
        .linux => "linux64",
        else => null,
    };
}

//----------------------------------------------------------------------------------------------------------------------
fn linkPlatform(
    b: *std.Build,
    bindings: Translator,
    engine: *std.Build.Module,
    external: *std.Build.Dependency,
    target: std.Target,
    debug: bool,
) void {
    const platform = platformDir(target) orelse {
        // Only fail when a step actually needs Orx.
        const fail = b.addFail("Orx requires x86_64-windows-gnu or x86_64-linux-gnu");
        bindings.run.step.dependOn(&fail.step);
        return;
    };
    bindings.linkLibrary(b.addLibrary(.{ .name = "orx", .root_module = engine }));
    const api = bindings.mod;
    api.addObjectFile(external.path(b.fmt("glfw-3/lib/{s}/libglfw3.a", .{platform})));
    api.addObjectFile(external.path(b.fmt("libwebp/lib/{s}/libwebpdecoder.a", .{platform})));
    api.addObjectFile(external.path(b.fmt("LiquidFun-1.1.0/lib/{s}/libliquidfun{s}.a", .{
        platform, if (debug) "d" else "",
    })));

    if (target.os.tag == .windows) {
        for ([_][]const u8{ "winmm", "gdi32", "user32", "shell32", "opengl32" }) |lib| {
            api.linkSystemLibrary(lib, .{});
        }
    } else {
        engine.addCMacro("_GNU_SOURCE", "1");
        for ([_][]const u8{ "X11", "Xrandr", "GL", "dl", "m", "rt", "pthread" }) |lib| {
            api.linkSystemLibrary(lib, .{});
        }
    }
}

//======================================================================================================================
// Inputs from code/build/premake4.lua, excluding the launcher and Android entry point
//======================================================================================================================
const include_dirs = [_][]const u8{
    "rpmalloc/rpmalloc",
    "xxHash",
    "LiquidFun-1.1.0/include",
    "stb_image",
    "stb_truetype",
    "miniaudio",
    "stb_vorbis",
    "libwebp/src",
    "msdfgen",
    "basisu",
    "qoa",
    "qoi",
    "glfw-3/include",
};

//----------------------------------------------------------------------------------------------------------------------
const sources = [_][]const u8{
    "anim/orxAnim.c",
    "anim/orxAnimPointer.c",
    "anim/orxAnimSet.c",
    "base/orxModule.c",
    "base/orxType.c",
    "core/orxClock.c",
    "core/orxCommand.c",
    "core/orxConfig.c",
    "core/orxConsole.c",
    "core/orxLocale.c",
    "core/orxResource.c",
    "core/orxSystem.c",
    "core/orxThread.c",
    "debug/orxDebug.c",
    "debug/orxFPS.c",
    "display/orxDisplay.c",
    "display/orxFont.c",
    "display/orxGraphic.c",
    "display/orxScreenshot.c",
    "display/orxText.c",
    "display/orxTexture.c",
    "io/orxFile.c",
    "io/orxInput.c",
    "io/orxJoystick.c",
    "io/orxKeyboard.c",
    "io/orxMouse.c",
    "main/orxParam.c",
    "math/orxMath.c",
    "math/orxVector.c",
    "memory/orxBank.c",
    "memory/orxMemory.c",
    "object/orxFrame.c",
    "object/orxFX.c",
    "object/orxFXPointer.c",
    "object/orxObject.c",
    "object/orxSpawner.c",
    "object/orxStructure.c",
    "object/orxTimeLine.c",
    "object/orxTrigger.c",
    "physics/orxBody.c",
    "physics/orxPhysics.c",
    "plugin/orxPlugin.c",
    "render/orxCamera.c",
    "render/orxRender.c",
    "render/orxShader.c",
    "render/orxViewport.c",
    "sound/orxSound.c",
    "sound/orxSoundPointer.c",
    "sound/orxSoundSystem.c",
    "utils/orxHashTable.c",
    "utils/orxLinkList.c",
    "utils/orxString.c",
    "utils/orxTree.c",
};
