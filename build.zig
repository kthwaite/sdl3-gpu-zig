const std = @import("std");
const builtin = @import("builtin");

const ShadercrossBuild = struct {
    build_step: *std.Build.Step,
    include_path: std.Build.LazyPath,
    static_lib: std.Build.LazyPath,
    spirv_cross_c_lib: std.Build.LazyPath,
    spirv_cross_lib_dir: std.Build.LazyPath,
    // TODO: can we make this a lazypath too
    exe_path: []const u8,
};

fn addSdlShadercross(b: *std.Build, optimize: std.builtin.OptimizeMode) ShadercrossBuild {
    const src_dir = b.path("vendor/SDL_shadercross");
    const build_dir_str = b.pathJoin(&.{ b.cache_root.path.?, "sdl_shadercross" });
    std.fs.cwd().makePath(build_dir_str) catch |err| {
        std.debug.panic("failed to create shadercross build dir: {s}", .{@errorName(err)});
    };
    std.fs.cwd().makePath(b.pathJoin(&.{ build_dir_str, "external", "SPIRV-Cross" })) catch |err| {
        std.debug.panic("failed to create SPIRV-Cross build dir: {s}", .{@errorName(err)});
    };

    const cfg = b.addSystemCommand(&.{
        "cmake",
        "-S",
        src_dir.getPath(b),
        "-B",
        build_dir_str,
        "-G",
        "Ninja",
        b.fmt("-DCMAKE_BUILD_TYPE={s}", .{if (optimize == .Debug) "Debug" else "Release"}),

        "-DSDLSHADERCROSS_STATIC=ON",
        "-DSDLSHADERCROSS_SHARED=OFF",
        "-DSDLSHADERCROSS_TESTS=OFF",
        "-DSDLSHADERCROSS_SPIRVCROSS_SHARED=OFF",

        // use vendored deps
        "-DSDLSHADERCROSS_VENDORED=ON",
        // necessary to compile spv -> mtl
        "-DSDLSHADERCROSS_CLI=ON",
        // turn this on to break things
        "-DSDLSHADERCROSS_DXC=OFF",
    });

    // demented
    const build_cmd = b.addSystemCommand(&.{ "cmake", "--build", build_dir_str });
    build_cmd.step.dependOn(&cfg.step);

    const lib_path_str = b.pathJoin(&.{ build_dir_str, "libSDL3_shadercross.a" });
    const spirv_cross_c_path = b.pathJoin(&.{ build_dir_str, "external", "SPIRV-Cross", "libspirv-cross-c.a" });
    const spirv_cross_lib_dir_str = b.pathJoin(&.{ build_dir_str, "external", "SPIRV-Cross" });

    // kind of redundant as this hasn't been tested on windows and we're not enabling dxc
    const exe_name = if (builtin.os.tag == .windows) "shadercross.exe" else "shadercross";
    const exe_path = b.pathJoin(&.{ build_dir_str, exe_name });

    return .{
        .build_step = &build_cmd.step,
        .include_path = b.path("vendor/SDL_shadercross/include"),
        .static_lib = .{ .cwd_relative = lib_path_str },
        .spirv_cross_c_lib = .{ .cwd_relative = spirv_cross_c_path },
        .spirv_cross_lib_dir = .{ .cwd_relative = spirv_cross_lib_dir_str },
        .exe_path = exe_path,
    };
}

const CompiledSpv = struct {
    path: std.Build.LazyPath,
    step: *std.Build.Step,
};

fn compileSpv(
    b: *std.Build,
    input_rel: []const u8,
    stage: []const u8,
    out_basename: []const u8,
) CompiledSpv {
    const run = b.addSystemCommand(&.{ "glslangValidator", "-V", "-S", stage });

    // Input file (tracked for caching)
    run.addFileArg(b.path(input_rel));

    // Output path (tracked for caching) — this also appends the path to argv
    run.addArg("-o");
    const out = run.addOutputFileArg(out_basename);

    return .{ .path = out, .step = &run.step };
}

fn convertSpvToMsl(
    b: *std.Build,
    sc: ShadercrossBuild,
    spv: CompiledSpv,
    stage: []const u8,
    out_basename: []const u8,
) CompiledSpv {
    const run = b.addSystemCommand(&.{sc.exe_path});
    run.step.dependOn(sc.build_step);
    run.step.dependOn(spv.step);

    run.addFileArg(spv.path);
    run.addArgs(&.{ "-s", "SPIRV", "-d", "MSL", "-t", stage, "-e", "main", "-o" });
    const out = run.addOutputFileArg(out_basename);

    return .{ .path = out, .step = &run.step };
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // === castholme/sdl3 ===
    const sdl_dep = b.dependency("sdl", .{
        .target = target,
        .optimize = optimize,
        .lto = null,
    });

    const exe = b.addExecutable(.{
        .name = "sdl3_gpu",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.addIncludePath(sdl_dep.path("include"));
    exe.linkSystemLibrary("SDL3");

    // === SDL_shadercross ===
    const sc = addSdlShadercross(b, optimize);
    exe.step.dependOn(sc.build_step);
    exe.addIncludePath(sc.include_path);
    exe.addObjectFile(sc.static_lib);
    exe.addObjectFile(sc.spirv_cross_c_lib);
    const spirv_cross_libs = [_][]const u8{
        "libspirv-cross-core.a",
        "libspirv-cross-glsl.a",
        "libspirv-cross-hlsl.a",
        "libspirv-cross-msl.a",
        "libspirv-cross-reflect.a",
        "libspirv-cross-cpp.a",
    };
    for (spirv_cross_libs) |lib_name| {
        exe.addObjectFile(.{
            .cwd_relative = b.pathJoin(&.{ sc.spirv_cross_lib_dir.getPath(b), lib_name }),
        });
    }
    exe.linkLibCpp();

    // === shaders ===
    const shaders_step = b.step("shaders", "Compile shaders (GLSL -> SPIR-V -> MSL)");
    // this could/will probably be an array in future
    const vs_spv = compileSpv(
        b,
        "shaders/triangle.vert.glsl",
        "vert",
        "triangle.vert.spv",
    );
    const fs_spv = compileSpv(
        b,
        "shaders/triangle.frag.glsl",
        "frag",
        "triangle.frag.spv",
    );
    const vs_msl = convertSpvToMsl(b, sc, vs_spv, "vertex", "triangle.vert.msl");
    const fs_msl = convertSpvToMsl(b, sc, fs_spv, "fragment", "triangle.frag.msl");

    // stuff everything in ./zig-out/shaders
    b.getInstallStep().dependOn(&b.addInstallFileWithDir(vs_spv.path, .prefix, "shaders/triangle.vert.spv").step);
    b.getInstallStep().dependOn(&b.addInstallFileWithDir(fs_spv.path, .prefix, "shaders/triangle.frag.spv").step);
    b.getInstallStep().dependOn(&b.addInstallFileWithDir(vs_msl.path, .prefix, "shaders/triangle.vert.msl").step);
    b.getInstallStep().dependOn(&b.addInstallFileWithDir(fs_msl.path, .prefix, "shaders/triangle.frag.msl").step);

    // shaders step depends on all shader compilation steps
    shaders_step.dependOn(vs_spv.step);
    shaders_step.dependOn(fs_spv.step);
    shaders_step.dependOn(vs_msl.step);
    shaders_step.dependOn(fs_msl.step);

    // exe step depends on shaders being built
    exe.step.dependOn(shaders_step);
    b.installArtifact(exe);

    const run_step = b.step("run", "Run the app");

    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);

    run_cmd.step.dependOn(b.getInstallStep());

    if (b.args) |args| {
        run_cmd.addArgs(args);
    }

    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });

    const run_exe_tests = b.addRunArtifact(exe_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_exe_tests.step);
}
