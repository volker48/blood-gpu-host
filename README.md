# Blood GPU Host

Record a frame once in Blood, then replay it on WebGPU or Metal. The
`gpu_host` package defines the command stream, validates it without a GPU,
and supplies matching [shader stages](shaders/README.md) for both backends.

The application provides the scene, camera, meshes, texture data and frame
schedule. Blood selects render targets, passes, shading features and post
parameters. The hosts cache pipelines, reuse targets and merge compatible
passes. The [frame protocol](PROTOCOL.md) covers the binary layout, texture
slots, sample counts, blend modes and shader bindings.

## Build and test

Use Blood **0.0.24** with the bundled `noise` package pinned in
[package.lock](package.lock). Run from the repository root. The web tests
use Node.js 24 and its built-in test runner.

```sh
blood check && blood test && blood lint
mkdir -p generated
shaders/assemble.sh metal generated/renderer.metal
shaders/assemble.sh wgsl generated/renderer.wgsl
node --check hosts/web/gpu-host.js
node --test hosts/web/gpu-host.test.mjs
```

On a Mac with Metal and Swift 6, run an offscreen indexed draw and verify
the pixels returned by the depth preparation shader.

```sh
swiftc -swift-version 6 hosts/apple/MetalGpuHost.swift hosts/apple/tests/Smoke.swift -o generated/smoke
MTL_DEBUG_LAYER=1 generated/smoke
```

## Produce a frame

1. Set the drawable size and device capabilities on a `RenderConfig`. Obtain
   the target table with `cfg.targets()`. Reuse a `CommandBuffer` across
   frames, calling `reset()` before recording the next one.
2. Begin a pass, bind a `SceneUniforms` snapshot, optionally set shading,
   draw indexed instances, then end the pass. Append fullscreen post draws
   outside the passes. Write the final image to `T_OUTPUT`.
3. Validate the stream with `validate_frame`. For mesh and instance checks,
   use `GpuHost.submit` with `RecordingGpuHost`. The [recording tests](gpu_host_tests.blood)
   show uploads, frame submission and inspection without a GPU.
4. Pass the used command, uniform, instance and post parameter streams to
   the host before reusing their storage. Both replayers expect validated
   producer data and mesh-local 32-bit triangle indices.

For native integration, `blood build gpu_host --emit staticlib --emit-header
generated/gpu_host.h -o generated/libgpu_host.a` builds the library and C
header. The `gpu_*` exports report buffer strides and initialize a uniform
block. Applications expose their own frame producer to native or Wasm code.
The shader entry point `storybook_vertex`, the lighting preset
`SceneUniforms.storybook_raw` and the `gpu_storybook_uniforms` export keep
their original names for compatibility.

## WebGPU

Import [gpu-host.js](hosts/web/gpu-host.js) as an ES module. Configure the
canvas context for the same device and UNORM format you pass to `renderer`.
Supply the assembled WGSL string and a mesh table indexed by mesh ID with
`{ vertex, index }` GPU buffers.

```js
import { renderer, displayLoop } from "./hosts/web/gpu-host.js";

const draw = renderer(device, context, format, wgsl, meshes, source);
const loop = displayLoop(source, draw);
function paint(now) {
  loop.frame(now, canvas.width, canvas.height, canvas.clientWidth, canvas.clientHeight);
  requestAnimationFrame(paint);
}
requestAnimationFrame(paint);
```

The example assumes the application has set up the GPU and supplied a
`source` with the following interface.

- Set fixed capacities in `maxUniforms`, `maxInstances` and `maxPost`.
  Return all 22 descriptors from `targets()` and eight version numbers from
  `textureVersions()`. Increment a slot's version when its pixels change.
  `texture(id)` returns `{ kind, format, width, height, depthOrLayers,
  mipLevels, pixels }` with mip-major `Uint8Array` data.
- `setDrawable(width, height)` receives pixel dimensions. `tick(dt)` advances
  time in seconds and returns a frame. Its `words` is a `Uint32Array` with
  six words per command. `uniforms`, `instances` and `post` are byte offsets
  into the frame's `buffer` (an `ArrayBuffer`). Include `uniformCount`,
  `instanceCount`, `postCount` and `clearColor`. For growable Wasm memory,
  expose `buffer` and `words` as getters so texture uploads can grow memory
  before the replayer borrows it.
- Optional hooks are `resize(cssWidth, cssHeight)`, `renderScale()` and
  `reportFrameTime(intervalMs, gpuMs)`. Call `loop.rest()` when pausing.
  For timestamp queries, pass `{ measured(ms), failed(error) }` as the last
  argument of `renderer` and a function returning the latest GPU time in
  milliseconds as the third argument of `displayLoop`.

## Metal

Add [MetalGpuHost.swift](hosts/apple/MetalGpuHost.swift) to the app target.
It uses Foundation, Metal and os. The [smoke test](hosts/apple/tests/Smoke.swift)
shows how to construct a frame without an app-specific bridging header.

```swift
// Create once on the main actor.
let host = try MetalGpuHost(device: device, source: metalSource)

// For each drawable, supply the current frame and resource tables.
let buffer = try host.replay(frame, output: drawable.texture, meshes: meshes, textures: textures)
buffer.present(drawable)
buffer.commit()
```

Use `MetalGpuHost.Frame` with six `UInt32` words per command, tightly packed
`Data` for each other stream, the clear color and 22 target descriptors.
Provide `[UInt32: MetalGpuHost.Mesh]` and `[UInt32: MTLTexture]` keyed by ID.
The caller uploads static textures and must keep mesh and texture contents
stable until submitted work completes. The host copies the frame streams and
retains their storage until the command buffer completes. Commit in order.

## Adapting the shaders

The supplied materials and lighting target stylized indoor scenes. They
include a fixed probe grid, optional shelf occlusion, a room-sized environment
capture box, floor reflections and window lighting. Adjust those assumptions
in [gi.blood](gi.blood) and the paired [shader stages](shaders/stages/) when
using different world units or geometry. Surface draws need the detail array,
six GI volumes and an environment cube. WebGPU requires all eight static
bindings even on depth-only frames that bind the scene group.

[MIT license](LICENSE) · Copyright 2026 Marcus McCurdy
