const std = @import("std");

pub const sdl = @cImport({
    @cDefine("SDL_MAIN_HANDLED", {});
    @cInclude("SDL3/SDL.h");
    @cInclude("SDL3_shadercross/SDL_shadercross.h");
});

/// Helper to panic with the current SDL error message
/// Cribbed from https://github.com/Gota7/zig-sdl3-gpu-examples
fn sdlFail(comptime msg: []const u8) noreturn {
    std.debug.panic("{s}: {s}\n", .{ msg, sdl.SDL_GetError() });
}

fn loadShaderSource(allocator: std.mem.Allocator, rel_name: []const u8) ![]u8 {
    // TODO: less ugh but still not ideal
    const base_path = sdl.SDL_GetBasePath() orelse return error.SdlGetBasePathFailed;
    const base_path_slice = std.mem.span(base_path);
    const full_path = try std.fs.path.join(allocator, &.{ base_path_slice, "..", "shaders", rel_name });
    defer allocator.free(full_path);

    return std.fs.cwd().readFileAlloc(allocator, full_path, std.math.maxInt(usize));
}

pub fn main() !void {
    if (!sdl.SDL_InitSubSystem(sdl.SDL_INIT_VIDEO)) {
        return error.SdlError;
    }
    defer sdl.SDL_QuitSubSystem(sdl.SDL_INIT_VIDEO);

    if (!sdl.SDL_ShaderCross_Init()) {
        sdlFail("SDL_ShaderCross_Init failed");
    }
    defer sdl.SDL_ShaderCross_Quit();

    const formats = sdl.SDL_ShaderCross_GetSPIRVShaderFormats();
    const device = sdl.SDL_CreateGPUDevice(formats, true, null);
    if (device == null) sdlFail("SDL_CreateGPUDevice failed");
    defer sdl.SDL_DestroyGPUDevice(device);

    const window = sdl.SDL_CreateWindow("hello triangle", 800, 600, 0) orelse
        sdlFail("SDL_CreateWindow failed");
    defer sdl.SDL_DestroyWindow(window);

    if (!sdl.SDL_ClaimWindowForGPUDevice(device, window)) {
        sdlFail("SDL_ClaimWindowForGPUDevice failed");
    }
    defer sdl.SDL_ReleaseWindowFromGPUDevice(device, window);

    if (!sdl.SDL_SetGPUSwapchainParameters(device, window, sdl.SDL_GPU_SWAPCHAINCOMPOSITION_SDR, sdl.SDL_GPU_PRESENTMODE_VSYNC)) {
        sdlFail("SDL_SetGPUSwapchainParameters failed");
    }

    const allocator = std.heap.page_allocator;
    const vs_source = try loadShaderSource(allocator, "triangle.vert.msl");
    defer allocator.free(vs_source);
    const fs_source = try loadShaderSource(allocator, "triangle.frag.msl");
    defer allocator.free(fs_source);

    const vs_create_info = sdl.SDL_GPUShaderCreateInfo{
        .code_size = vs_source.len,
        .code = @ptrCast(vs_source.ptr),
        // You Can't Call A Metal Function 'main'
        .entrypoint = "main0",
        .format = sdl.SDL_GPU_SHADERFORMAT_MSL,
        .stage = sdl.SDL_GPU_SHADERSTAGE_VERTEX,
        .num_samplers = 0,
        .num_storage_textures = 0,
        .num_storage_buffers = 0,
        .num_uniform_buffers = 0,
        .props = 0,
    };
    const fs_create_info = sdl.SDL_GPUShaderCreateInfo{
        .code_size = fs_source.len,
        .code = @ptrCast(fs_source.ptr),
        .entrypoint = "main0",
        .format = sdl.SDL_GPU_SHADERFORMAT_MSL,
        .stage = sdl.SDL_GPU_SHADERSTAGE_FRAGMENT,
        .num_samplers = 0,
        .num_storage_textures = 0,
        .num_storage_buffers = 0,
        .num_uniform_buffers = 0,
        .props = 0,
    };
    const vertex_shader = sdl.SDL_CreateGPUShader(device, &vs_create_info);
    if (vertex_shader == null) {
        sdlFail("SDL_CreateGPUShader (vertex) failed");
    }
    defer sdl.SDL_ReleaseGPUShader(device, vertex_shader);
    const fragment_shader = sdl.SDL_CreateGPUShader(device, &fs_create_info);
    if (fragment_shader == null) {
        sdlFail("SDL_CreateGPUShader (fragment) failed");
    }
    defer sdl.SDL_ReleaseGPUShader(device, fragment_shader);

    // swapchain bollocks
    const swapchain_format = sdl.SDL_GetGPUSwapchainTextureFormat(device, window);
    const pipeline_info = sdl.SDL_GPUGraphicsPipelineCreateInfo{
        .vertex_shader = vertex_shader,
        .fragment_shader = fragment_shader,
        .target_info = sdl.SDL_GPUGraphicsPipelineTargetInfo{
            .color_target_descriptions = &sdl.SDL_GPUColorTargetDescription{
                .format = swapchain_format,
            },
            .num_color_targets = 1,
        },
        // everything else is zero-initialised
    };
    const pipeline = sdl.SDL_CreateGPUGraphicsPipeline(device, &pipeline_info);
    if (pipeline == null) {
        sdlFail("SDL_CreateGPUGraphicsPipeline failed");
    }
    defer sdl.SDL_ReleaseGPUGraphicsPipeline(device, pipeline);

    // focus the window on startup
    _ = sdl.SDL_RaiseWindow(window);

    std.debug.print("SDL3 GPU render loop starting...\n", .{});

    while (true) {
        var event: sdl.SDL_Event = undefined;
        while (sdl.SDL_PollEvent(&event)) {
            if (event.type == sdl.SDL_EVENT_QUIT) {
                return;
            }
        }

        const cmd_buf = sdl.SDL_AcquireGPUCommandBuffer(device);
        var width: u32 = undefined;
        var height: u32 = undefined;
        var texture: ?*sdl.SDL_GPUTexture = undefined;
        const acq_res = sdl.SDL_WaitAndAcquireGPUSwapchainTexture(cmd_buf, window, &texture, &width, &height);
        // TODO: hmm.
        if (!acq_res or texture == null) {
            _ = sdl.SDL_CancelGPUCommandBuffer(cmd_buf);
            sdlFail("Failed to acquire swapchain texture");
            return;
        }
        var color_targets = [_]sdl.SDL_GPUColorTargetInfo{
            .{
                .texture = texture,
                .clear_color = sdl.SDL_FColor{
                    .r = 0.33,
                    .g = 0.33,
                    .b = 0.50,
                    .a = 1.00,
                },
                .load_op = sdl.SDL_GPU_LOADOP_CLEAR,
                .store_op = sdl.SDL_GPU_STOREOP_STORE,
            },
        };
        const render_pass = sdl.SDL_BeginGPURenderPass(
            cmd_buf,
            &color_targets[0],
            color_targets.len,
            null,
        );
        const viewport = sdl.SDL_GPUViewport{
            .x = 0.0,
            .y = 0.0,
            .w = @floatFromInt(width),
            .h = @floatFromInt(height),
            .min_depth = 0.0,
            .max_depth = 1.0,
        };
        sdl.SDL_SetGPUViewport(render_pass, &viewport);
        sdl.SDL_BindGPUGraphicsPipeline(render_pass, pipeline);
        sdl.SDL_DrawGPUPrimitives(render_pass, 3, 1, 0, 0);
        sdl.SDL_EndGPURenderPass(render_pass);
        if (!sdl.SDL_SubmitGPUCommandBuffer(cmd_buf)) {
            sdlFail("Failed to submit command buffer");
        }
    }
}
