# sdl3-gpu

a minimal [SDL3 GPU](https://wiki.libsdl.org/SDL3/CategoryGPU) proof-of-concept in Zig. shaders are written in GLSL, compiled to SPIR-V, then cross-compiled to MSL mostly as a proof-of-concept. this is all handled automatically thanks to the magic of the [zig build system](https://ziglang.org/learn/build-system/).

## deps

- **zig 0.15.2+**
- **sdl3**
- **glslangvalidator** - for glsl to spirv compilation
- **cmake** - because sdl_shadercross uses it
- **ninja** - because cmake needs a backend

on macos with homebrew:

```
brew install sdl3 glslang cmake ninja
```

## build/run

```
zig build run
```

that's it. shaders compile automatically. cmake only runs once (unless you delete `.zig-cache/sdl_shadercross`).

## shaders

files in `shaders/` with these extensions:
- `*.vert.glsl` - vertex shaders
- `*.frag.glsl` - fragment shaders

get discovered and compiled automatically

## why

vulkan is a soporific and opengl is dead and metal only works on one platform and webgpu isn't ready and i just wanted to draw a triangle, as one does
