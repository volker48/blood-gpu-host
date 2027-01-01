# GPU frame protocol

The producer supplies validated commands, target descriptors, meshes and static
textures. Both hosts use the same numeric IDs and byte offsets. All streams
are little-endian. See [commands.blood](commands.blood), [layout.blood](layout.blood)
and [targets.blood](targets.blood) for the definitions.

## Recording a frame

Use `provide { RecordingGpuHost }` at a test root. Scene code takes
`mut state: GpuState` and declares `needs { GpuHost } fails { GpuError }`.
Keep one `GpuState.new()` per device across frames. This keeps recording free of
OS locks on single-threaded Wasm.

1. Call `GpuHost.configure(mut state, config)` with the frame's `RenderConfig`,
   then `GpuHost.upload(mut state, mesh, vertices, indices)?` once per mesh.
   Each ID names a complete vertex stream and mesh-local u32 triangle indices.
   Expand 16-bit source indices before upload. A successful replacement reuses the ID.
2. Reserve a `CommandBuffer.with_capacity(command_count, uniform_count, post_count)`.
   Call `reset()` between frames. For each pass, call `begin_pass(PassBegin)`,
   `set_uniforms(scene)`, one or more `draw_indexed_instanced(draw)` calls and
   `end_pass()`. Select shadow casters by submitting only their opaque instances.
   Reuse the shadow texture on frames without a shadow pass. After the passes,
   call `post(program, dst, sources, flags, params)` once per fullscreen draw.
3. Call `GpuHost.submit(mut state, frame, instances)?`. The host consumes all
   borrowed slices during the call. The recorder returns `FrameStats` and keeps
   the last successful list of resolved passes, uniform indices and draws in
   `state.draws()` and the post draws in `state.posts()`. It validates uploads
   but retains only mesh descriptors. Inspect the original frame for uniform
   values before resetting it.

`validate_frame(targets, commands, uniforms, post_params)` checks the same
sequencing and targets as a pure function over a target table and the flat
buffers an engine wrote. It fails when

- a pass or post draw names a target that is not in use, or flag bits that do not exist;
- a pass's depth target is not Depth32Float, its colour target is not
  Rgba16Float, or the two differ in size or sample count;
- a shadow pass has a colour or resolve target or multisampled depth;
- a pass that is no shadow pass draws into `T_SHADOW`, or any pass resolves
  into `T_REFLECT`: scene fragments are bound both, and a host takes each away
  only from the pass whose depth or colour target it is;
- a resolve source is not multisampled, or the resolve target is multisampled
  or differs from the source in size or format;
- a post draw sits inside a pass, writes a depth or multisampled target,
  samples its own destination or the drawable, writes `T_REFLECT`, which
  every post draw is bound along with the scene uniforms, blends without
  `POST_LOAD`, indexes parameters out of range, or comes in a frame with no
  uniform block, which post programs are bound the last of;
- a post source has the wrong type for its slot: `DepthPrep` reads one-sample
  depth at source 0 and `DepthPrepMs` multisampled depth, neither may leave
  that slot empty, and every other slot of every program takes one-sample
  colour. An R32Float target fits only the slots read unfiltered: source 1 of
  `Luminance` and `BloomDown` and source 3 of `Composite`;
- a post draw blends into an R32Float target;
- a bound uniform block has more than six candles, a shadow enable above 1,
  more than 32 contact occluders, or a contact slab whose range runs backward
  or past the occluders the block holds.

`GpuHost.submit` also fails when a draw's mesh, index range or instance range
is not there, an instance's layer is not its pass's, or an instance's flags
name a material set past `MATERIAL_SETS`.

## Render configuration and targets

`RenderConfig` holds the drawable's pixel size, what the device can do, the
anti-aliasing mode and the render scale. `RenderConfig.new()` has no drawable,
no known capabilities and scale 1, and is not `ready()` until `set_drawable`
and `set_caps` have both succeeded. `set_drawable` refuses a zero or
over-16384 dimension. `set_caps` takes the host's `CAP_*` bits, refuses bits
that name no capability and selects `Taa`, which every device renders.
`set_aa` selects a mode at its largest render scale and refuses one the device
cannot render: `Msaa4` without `CAP_MSAA4` (bit 0, four-sample render targets).
`set_scale` sets the share of each side of the drawable the scene is drawn at
and refuses one outside the mode's `min_scale()` to `max_scale()`. All four
leave the configuration unchanged when they refuse. A host reports what its
device can do and never chooses a mode or a scale on its own.

| AaMode | Number | Scene | Render scale |
| --- | ---: | --- | --- |
| None | 0 | One sample | 1 |
| Fxaa | 1 | One sample, edges searched in the encoded composite | 1 |
| Msaa4 | 2 | Four samples, with `CAP_MSAA4` | 1 |
| Taa | 3 | One jittered sample, accumulated over frames. The default | 0.5 to 1 |
| Taau | 4 | As `Taa`, drawn smaller than the drawable | 0.5 to 0.67 (`TAAU_SCALE`) |

`mode.temporal()` is true of `Taa` and `Taau`. A scaled side is
`max(1, floor(side × scale + 0.5))`.

`cfg.target(id)` and `cfg.targets()`, a `TargetTable` of all `TARGET_COUNT`
slots, give one 16-byte `TargetDesc` per slot: u32 `width`, `height`, `format` and `samples`. Width 0 marks a slot the
configuration does not use. A host keeps one texture per used slot and
recreates it when the descriptor changes. Formats are Rgba16Float 0,
Rgba8Unorm 1, R16Float 2, Depth32Float 3, Output 4, the drawable in whatever
format the host presents, and R32Float 5. A host draws into an R32Float target
without blending and reads it with a sampler that does not filter, which
needs no optional feature of Metal or WebGPU: WebGPU declares such a source
`unfilterable-float`.

| Id | Target | In use now |
| ---: | --- | --- |
| 0 | `T_OUTPUT` | Output, drawable size. The host supplies its texture each frame |
| 1 | `T_SHADOW` | Depth32Float, 1024 × 1024 |
| 2 | `T_SCENE_MS` | Rgba16Float × 4 samples, render size, `Msaa4` only |
| 3 | `T_SCENE` | Rgba16Float, render size. Alpha is 1 on the boiling surface, otherwise the share of the pixel see-through surfaces cover, more than 1 where a flame is, or less than 0 where a mote is, by its cover |
| 4 | `T_DEPTH` | Depth32Float, render size, 4 samples in `Msaa4` |
| 5 | `T_SCENE_Z` | R16Float, render size: view-space depth, one sample in every mode |
| 6, 7 | `T_REFLECT`, `T_REFLECT_DEPTH` | Rgba16Float and Depth32Float, `max(1, render size >> 1)`, one sample in every mode: the room's mirror image for the floor. Alpha is `h / (h + fade_to)` for what stands `h` above the mirror plane, and 1 where the image holds nothing |
| 8 | `T_VOLUME` | Rgba16Float, `max(1, render size >> 1)`: the light the room's air scatters toward the eye, with the share of the light behind it that it lets through in alpha |
| 9, 10 | `T_HISTORY_A`, `T_HISTORY_B` | Rgba16Float, drawable size, temporal modes only: the accumulated frame, written to one while the other is read. Alpha is the nearest view depth around the pixel, negated where a flame or a mote covers any of it |
| 11, 12 | `T_DOF_A`, `T_DOF_B` | Rgba16Float, `max(1, drawable size >> 1)`: the picture gathered by its circle of confusion, written to one from the other. Alpha is that circle's radius in their pixels, negative nearer than the plane in focus until the gather, which leaves the blur it gave |
| 13, 14 | `T_LUM_A`, `T_LUM_B` | R32Float, 1 × 1: the adapted log2 luminance, written to one while the other is read. A frame at 120 a second moves it by less than a half float's steps, which would hold it still |
| 15–20 | `T_BLOOM_0` upward | Rgba16Float, `max(1, size >> (level + 1))`, `BLOOM_LEVELS` (6) of them. Alpha is the mean log2 luminance of the scene under the texel |
| 21 | `T_LDR` | Rgba8Unorm, drawable size, `Fxaa` only: the encoded composite with luma in alpha |

`TARGET_COUNT` is 22 and `T_NONE` (0xFFFFFFFF) means no target. Render size
is the drawable's scaled by the render scale, and bloom levels halve the
drawable's.

## Static textures

A static texture's pixels come from Blood. Its 24-byte `TextureDesc` holds u32
`kind` (Tex2DArray 0, Tex3D 1, Cube 2), `format` (Rgba8Unorm 0, Rgba16Float 1), `width`,
`height`, `depth_or_layers` and `mip_levels`. Width 0 marks one with no pixels
yet. A host uploads a texture when its version differs from the one it holds.
Version 0 means not available. Pixels are tightly packed and mip-major: for
each mip from the largest, every layer or depth slice in order, each row-major.

| Id | Texture | State |
| ---: | --- | --- |
| 0 | `TEX_SURFACE` | 256 × 256 × 9 Rgba8Unorm array with 9 mips, from `write_surface_texture`: eight layers of relief, then the environment reflectance table |
| 1–3 | `TEX_GI_R`, `TEX_GI_G`, `TEX_GI_B` | Baked indirect light of the active scene: a Tex3D Rgba16Float volume, one colour channel each |
| 4–6 | `TEX_GI_DYN_R`, `TEX_GI_DYN_G`, `TEX_GI_DYN_B` | Indirect light of dynamic objects: 5 × 4 × 2 Tex3D Rgba16Float, one colour channel each |
| 7 | `TEX_ENVIRONMENT` | 64 × 64 × 6 Rgba8Unorm cube with seven GGX-filtered mips |


Supply pixels for all eight bindings, including zero-filled volumes for unused
GI layers. The cube stores `sqrt(radiance) / 3`, with faces in +X, −X,
+Y, −Y, +Z, −Z order and roughness increasing with mip level. See
[the material shader](shaders/stages/material.wgsl) for the capture box and decoding.

**Global illumination.** Every GI texel is one L1 spherical-harmonic probe of
one colour channel, `[L0, L1x, L1y, L1z]` with `L0 = (1/π)∫L dω` and
`L1 = (1/π)∫L ω dω`, so the shader's `evalShChannel` returns irradiance / π.
Scene fragments add the two layers and sample both with hardware trilinear
filtering through a clamping linear sampler.

Use `gi_texture_box` to map the baked grid to texel centres. For the dynamic
grid, start with 40 `EMPTY_GI_PROBE` values, inject light with
`gi_inject_point_bounce` and apply `gi_diffuse_second_bounce`. Upload each
colour channel separately.

## Host bindings

All offsets and strides below are bytes. Matrices use column-major order.
The model transform assumes uniform scale for normal transformation.

| Stream | Stride | Location | Offset | Format | Meaning |
| --- | ---: | --- | --- | --- | --- |
| 0 per vertex | 28 | 0, 1 | 0, 12 | float32x3 | Position and normal |
| 0 per vertex | 28 | 2 | 24 | unorm8x4 | sRGB, finish in low five alpha bits, tint in bit 5 |
| 1 per instance | 88 | 3–6 | 0, 16, 32, 48 | float32x4 | Transform columns |
| 1 per instance | 88 | 7 | 64 | float32x4 | Linear RGB tint or wire filter parameters |
| 1 per instance | 88 | 8 | 80 | uint32 | Bit 0 receives shadows, bits 8–11 the material set |
| 1 per instance | 88 | CPU only | 84 | uint32 | Opaque 0, clear 1, flame 2, mote 3 |

For square wire sides, the normal length is half a face width and the
upper three bits of the finish byte describe a signed axis. Bits 5–6
select X, Y or Z (1–3), and bit 7 reverses it. The normal crossed with
that axis runs from the face centre towards the vertex. Caps use zero
for the axis. A wire uses its instance tint X for the filter width in scene
pixels, Y for the width across uprights, Z for the panel normal's Y/Z slope and W for pixel width at unit depth,
zero under MSAA and in the mirror. Only a moving, full-resolution temporal
view narrows the filter on uprights to compensate for reprojection.

Each `GpuCmd` occupies 24 bytes. The first u32 is the tag. Read only the
selected payload starting at byte 4.

| Tag | Command | Payload, u32 each |
| ---: | --- | --- |
| 0 | BeginPass | `kind, color, resolve, depth, flags` |
| 1 | SetUniforms | Index into the frame's uniform array |
| 2 | DrawIndexedInstanced | `mesh, first_index, index_count, first_instance, instance_count`, counting elements |
| 3 | EndPass | None |
| 4 | Post | `program, dst, sources, params, flags` |
| 5 | SetShading | The `SHADE_*` features the draws after it in the pass are shaded with |

**Passes.** Kinds are Shadow 0, Opaque 1, Clear 2, Flame 3, ReflectOpaque 4,
ReflectFlame 5 and Mote 6. The reflect kinds draw the mirror image. See [reflect.blood](reflect.blood). `color`, `resolve`
and `depth` are target ids or `T_NONE`. Flag 1 (`PASS_LOAD_COLOR`) keeps the
colour target's contents, otherwise the pass clears it to
`FrameInfo.clear_color`. Flag 2 (`PASS_LOAD_DEPTH`) keeps depth, otherwise the
pass clears it to 1. Flag 4 (`PASS_STORE_DEPTH`) keeps depth after the pass. A
multisampled colour target keeps its samples only while `resolve` is `T_NONE`.
The pass that names a resolve target resolves into it and leaves the samples
undefined.

`PassBegin.shadow()` draws depth alone into `T_SHADOW` and stores it.
`cfg.scene_pass(kind, first)` targets `cfg.scene_color()` and `T_DEPTH`, loads
both unless it is the first, and stores depth. `cfg.closing(begin)` turns the
frame's last scene pass into the one that resolves to `T_SCENE` under `Msaa4`.
It keeps depth, which depth prep reads. Scene passes run opaque, flame, clear, mote,
after the mirror image when the frame has one. A host may run
consecutive passes in one encoder when their colour and depth targets match,
the later one loads both and the earlier one names no resolve target or the same one.

**Shading.** A branch that a surface's material decides costs the scene
shaders the work of both its sides, so a draw is shaded by a fragment program
built for the features its materials ask for. `SetShading` names them: lobes 1
(`SHADE_LOBES`, a surface that is not matte), coat 2, sheen 4, body 8 (light
that wraps round and through it), effects 16 (boiling, glints, iridescence, a
glowing rim), relief 32, floorboards 64 and picture lights 128. A pass begins with
`SHADE_DEFAULT`, all except floorboards and geometric coverage. Only the floor class enables the
trace and mirror lookup. `SHADE_ALL` is the mask of supported bits.
Only the Opaque, Clear, Mote and ReflectOpaque kinds, whose
fragments are surfaces, take the command. A program built without a feature
shows a material that asks for it wrongly, and one built with more shows it as
it is: `SpecularTuning.shading(material)` is what a row asks for, and
`shading_class` sorts it into one of the eight material classes so that a frame
needs a handful of programs. The last entry in `SHADING_CLASSES` draws
enamel wires after the solid surfaces, with `SHADE_COVERAGE` (256).
For opaque geometry this enables source-alpha blending on RGB only and keeps depth writes.
The vertex stage widens each side by half the filter width, extending
very thin wires to at least a scene pixel. The
fragment stage weights it by the overlap of the original strip and the
pixel. The mirrored draw uses the original geometry and material.
`validate_frame` refuses unknown bits and passes
that shade nothing. Which triangles a draw may take is the caller's to keep.

**Post draws.** A Post command draws one fullscreen triangle into `dst`
outside any pass. `sources` packs four target ids, one byte each with source 0
in the low byte and 0xFF for an empty slot (`post_sources`, `post_source`).
`params` indexes the frame's `PostParams` array. Each block is 256 bytes with
16-byte alignment and holds sixteen vec4. In `flags`, the low two bits select
the blend: 0 replaces, 1 adds, 2 (`POST_BLEND_OVER`) computes
`dst.rgb = src.rgb + dst.rgb × src.a` and leaves the destination's alpha as it
was. Flag 4
(`POST_LOAD`) keeps the destination's contents. Without it they are undefined
before the draw. No program writes depth.

| Number | PostProgram | Fragment | Sources | Parameters |
| ---: | --- | --- | --- | --- |
| 0 | DepthPrep | `depth_prep_fragment` | 0 one-sample depth | `v[0]` x, y the projection's `[14]` and `[10]` |
| 1 | DepthPrepMs | `depth_prep_ms_fragment` | 0 multisampled depth, of which it reads sample 0 | As DepthPrep |
| 2 | Volumetric | `volumetric_fragment` | 0 view depth. It also reads the frame's last `SceneUniforms` and the shadow map | `v[0]` x what the shaft adds to the floor it lands on, as a share of that floor's own light, y the share of the shaft's radiance the floor sends back whatever its colour, zw the scene's size, in pixels. `v[1]`, `v[2]` the camera's ray frame, `view_ray_frame`. `v[3]` x shadow samples per ray, y start pattern, z anisotropy, w dust noise. `v[4]` x scatter, y extinction, z height falloff, w density floor. `v[5]` rgb ambient radiance, w noise frequency. `v[6]` xyz noise offset, w candle strength. `v[7]`, `v[8]` xyz the haze box's corners, w the glow's core radius and reach. `v[9]` x key strength, y key shadow, z moon strength, w moon shadow. `v[10]` rgb shaft radiance, w its falloff distance. `v[11]` xyz direction toward its light, w soft edge growth. `v[12]` xyz the opening's sill, w its half width. `v[13]` x arch spring, y soft edge, z glazing bar half thickness, w bar spacing. `v[14]`, `v[15]` xyz the corners of the box that shades the shaft, `v[14]` w shaft samples per ray, `v[15]` w distance along the beam for dust to reach full density past the frame |
| 3 | VolumetricApply | `volumetric_apply_fragment` | 0 the march, 1 view depth | `v[0]` xy source 0's size, zw the scene's, in pixels. `v[1]` x depth tolerance |
| 4 | TaaResolve | `taa_resolve_fragment` | 0 scene, 1 view depth, 2 history, 3 the march or empty | `v[0]` xy scene size, zw destination size, in pixels. `v[1]` xy jitter, z 1 when the history is valid, w a new frame's share at rest. `v[2]` x, y clip box half-width in standard deviations at rest and in motion, z depth tolerance, w sample falloff. `v[3]` x, y the projection's `-[10]` and `[14]`, z the box's floor at rest, w a new frame's share in motion. `v[4]`–`v[7]` columns of the matrix from this frame's clip space to the history's. `v[8]` xy source 3's size in pixels, z its depth tolerance, w 1 when there is a source 3. `v[9]` x 1 when the view is where the history's was, y how much neighbourhood contrast steadies a settled pixel, z the most it does, w the motion in pixels that takes the box's floor away. `v[10]` x the share of the floor that detail finer than the neighbourhood keeps in motion, y how far the history's average may lie outside the box for that, as a share of what it keeps, z 1 when something in the scene moved since the frame before, w how far a kept depth may then lie outside the depths around its pixel, as a share of its depth. `v[11]` x a new frame's share for each part of a pixel a mote covers, y how deep the lobes of the cubic are that the history is read with in motion, z the multiplier on the box floor at rest |
| 5 | DofBlur | `dof_blur_fragment` | 0 colour, 1 scene coverage if source 0 carries depth, otherwise view depth (stage 0 only) | `v[0]` x the stage: 0 shrinks source 0 to half size with its circle of confusion in alpha, 1 gathers, 2 smooths. Stage 0: y 1 when source 0's alpha is view depth, zw source 0's texel size, `v[1]` x the sharp band, y aperture, z the largest circle, w the fraction of that capped radius used in the foreground, `v[2]` `Focus.plane`. Stage 1: y taps, zw source 0's texel size, `v[1]` w the largest circle. Stage 2: zw source 0's texel size |
| 6 | Luminance | `luminance_fragment` | 0 the smallest bloom level, 1 the adapted luminance | `v[0]` x 1 when source 1 holds a value, y, z the share of the way to a brighter and to a darker metered luminance this frame moves, w how fast a sample's weight falls with its squared distance from the middle |
| 7 | BloomDown | `bloom_downsample_fragment` | 0 colour, 1 the adapted luminance for the first level | `v[0]` xy source texel size, z threshold, w knee. `v[1]` x 1 for the first level, y the share of what the threshold holds back that passes all the same, z the daylight glint gain. `v[2]`, `v[3]` xy the exposure, as below |
| 8 | BloomUp | `bloom_upsample_fragment` | 0 colour | `v[0]` xy the tent's radius in source texture coordinates, z the share of the result source 0 supplies |
| 9 | Composite | `composite_fragment` | 0 scene, 1 bloom, 2 the gathered picture when the lens is open, 3 the adapted luminance | `v[0]` x bloom weight, y scene weight, z sharpening, w the blur in half-size pixels over which source 2 takes over from the scene, 0 with no source 2. `v[1]` x above 0.5 writes the encoded colour's luma to alpha, zw source 0's texel size. `v[2]` x key, y `ev_ref`, z compensation, w 1 when source 3 holds a value. `v[3]` x, y the stops the departure is held within, z tone curve (0 ACES, 1 AgX), w gamma. `v[4]` contrast, saturation, vibrance, monochrome. `v[5]`, `v[6]` rgb the shadow and highlight tints, w the black and white levels. `v[7]` rgb lift, w interlace. `v[8]` rgb monochrome tint, w chroma bleed. `v[9]` distortion, chromatic aberration, vignette, vignette falloff. `v[10]` rgb halation, w vignette roundness. `v[11]` xy gate weave, z line jitter, w wobble phase. `v[12]` head-switch height and tear, stray line count, edge peaking. `v[13]`–`v[15]` the film surface |
| 10 | Fxaa | `fxaa_fragment` | 0 encoded colour with luma in alpha | `v[0]` xy source texel size. `v[1]` x sub-pixel removal, y edge threshold, z least edge threshold. `v[13]`–`v[15]` the film surface |

The film surface, at the same lanes of whichever program writes the drawable:
`v[13]` grain strength, grain size in pixels, grain frame, midtone response.
`v[14]` scanline darkness, scanline count, dust chance, scratch chance.
`v[15]` film frame, gate edge width, letterbox bar height, the view's width
over its height.

## Dynamic resolution and uniform layout

**Dynamic resolution.** `ScaleGovernor` chooses a temporal mode's render
scale from how frames go. `report(tuning, mode, interval_ms, gpu_ms)` takes
one frame: the milliseconds since the frame before it was started, 0 for a
frame that follows none, and the milliseconds the GPU spent on the latest
frame the host has measured, 0 when it has none. A frame follows none when it
is the first, or the first after a time the host knows its display asked for
nothing: a hidden page, an app in the background, a machine asleep. Told as an
interval, two such waits close together would pass for a device that cannot
keep up. A frame's cost is its GPU time where that is
known and its interval, which bounds it, otherwise. A frame with neither is
ignored and no frame counts for more than two budgets. `scale(mode)` is then
the scale to draw at, and `cfg.follow(governor)` applies it.

The scale moves along `SCALE_LADDER`, 1, 0.85, 0.75, 0.67, 0.58 and 0.5, from
the mode's `max_scale()` down. With a `ScaleTuning`, a frame is late when its
interval exceeds `late_after` of `budget_ms`, and the scale drops a rung once
more than `late_share` of recent frames were late. Where the GPU is timed, its
smoothed time must also exceed `lower_above` of the budget: late frames with a
quick GPU are late for a reason a smaller scene would not help. A long GPU
time alone never lowers the scale. A GPU that other processes share reports
times with their work in them, and while every frame still arrives on time
there is nothing to give resolution up for. The scale rises a rung when the
cost predicted for the larger scale, the smoothed cost times the ratio of
their pixels, has stayed under `raise_below` of the budget for `raise_after`
frames, through which too few were late to lower it. A frame's cost grows no faster than its pixels,
so the rise cannot put the cost back over the budget and a steady load settles
on one rung. A device that cannot time its GPU, on a display that refreshes
once a budget, never sees that room in its intervals and keeps the scale it
was lowered to until a `restart`. Every change, and the start, is followed by
`hold` frames without another. The governor is on to begin with.
`set_on(false)` and `restart` return to the largest scale and forget the
frames before, and the modes that are not temporal always draw at scale 1. The
history targets keep the drawable's size, so accumulation carries on across a
change of scale.

**Frame info.** `FrameInfo` is 36 bytes: f32x4 `clear_color` at 0, then u32
`cmd_count`, `uniform_count`, `instance_count`, `post_count` and `frame`, a
counter that starts at 1.

`SceneUniforms` occupies 11184 bytes with 16-byte alignment. When suballocating
GPU uniform buffers, round each binding offset up to the device's required
alignment. Use the CPU array index to select the source block.

- Matrices start at 0 and 64. Supply a view-projection matrix with 0..1 depth
  and a shadow matrix mapping world coordinates to 0..1 XYZ with Y up.
- Camera XYZ starts at 128, darkness at 140. Seven padded light vectors start
  at 144 in key direction, key color, moon direction, moon color, sky, ground,
  ambient order. Key and moon color each store their shadow weight in
  `w`. Both fade to zero as the map changes projection at twilight.
  `SceneUniforms.storybook_raw(dark)` initializes linear lights
  for darkness from 0 to 1, identity matrices, and no active shadows, candles,
  picture lights, GI volumes or contact occluders. No shader reads the ground colour now.
- Environment intensity, shadow texel, u32 shadow enable and u32 candle count
  start at 256, 260, 264 and 268. Six padded positions start at 272 and six
  linear colors at 368. Multiply candle RGB by strength times
  `2.6 + 3.9 * dark` before storing it.
- The dynamic GI layer starts at 464: `gi_origin` (`w` = its strength) and
  `gi_inv_extent` (`w` = indirect picture light strength) map world space to 0..1 across the probe grid, and
  `gi_dyn_scale` at 496 and `gi_dyn_bias` at 512 map that to texture
  coordinates.
- The baked GI volume starts at 528: `gi_bake_origin` (`w` = its strength) and
  `gi_bake_inv_extent` at 544 (`w` = rear edge neutral blend) map world space straight to texture coordinates,
  and `gi_open` at 560 is the open-space green probe, whose L0 must exceed the length of L1.
- Contact shadows start at 576. `contact_meta[0]` is the occluder count,
  `contact_slab` at 592 holds the bottom of the lowest height slab and the
  inverse slab height, and `contact_bins` at 608 holds sixteen u32, one per
  slab: the first occluder index in the low byte and one past the last in the
  next. `contact_ao` at 672 holds 32 `[x, base_y, z, 1 / radius²]` records,
  sorted so that each slab's range covers the occluders whose base lies in it
  or in the slab above. `SceneUniforms.set_contact_occluders` writes all four
  from `[x, base_y, z, radius]` records and refuses more than 32.
- The picture lights start at 1184. `picture_color` is their radiance, with
  `w` 1 while they are lit and 0 otherwise. `picture_pos` at 1200 holds the
  two lights: the first lights what lies at x < 0 and the second the rest.
  `picture_blocker_min` at 1232 and `picture_blocker_max` at 1264 hold the
  corners of the two boxes that shade them. A fragment outside the boxes is
  lit as far as the way to its light misses both, fading out over the first
  1.6 of the way through a box, and a fragment inside one is lit.
  `picture_reach` at 1296 holds the distance from x = 0 up to which the lights
  reach in full and the one where they are gone, then the same two for
  height. `picture_aim` at 1312 is the unit direction they point, with the
  falloff in `w`: a light dims as 1 / (1 + falloff × distance²).
  `picture_cone` at 1328 holds the cosines from that direction at which a
  light begins and is full, and in `z` the share a surface facing across the
  light still takes. `SceneUniforms.set_picture_lights` writes all seven from
  the lights, the boxes and a `PictureWash`.
- `specular` at 1344 is a `SpecularTuning`, two vec4. The first holds the
  roughness below which a layer mirrors the room cube and above which the light
  around it, that light's gain, and the least GGX alpha of a light's
  highlight. The second holds `highlight_floor` in x: a light gives a lobe a
  highlight from that radiance times the lobe's alpha squared. Its y is
  `matte_above`: a surface without a clear coat whose material is at least
  that rough has no lobe of its own, and its diffuse layer returns the lobe's
  share of the light. `SceneUniforms.set_surface_parallax(true)` writes
  grain and leather depths in tile units to z and w after specular tuning.
  Both default to zero. The dominant projection traces the first visible
  height, fading to normal mapping for subpixel travel and where projections
  exchange dominance. This is independent of the floorboard trace.
  `materials` at
  1376 holds the 100 rows of `material_table()`, 96 bytes each.
- `relief` at 10976 is `ReliefTuning.lanes(cfg)`: the share of a unit normal
  past which an object axis' projection weighs in, how many times finer a
  layer's second reading is, what a reading's screen footprint is multiplied
  by, and the whole number a floorboard's number is hashed with for how it
  lies on the layer. The footprint factor is 1 except in a temporal mode, where it is
  `2 ^ temporal_lod_bias × render_scale`.
- `boards` at 10992 holds four vec4 that `set_floorboards` writes from a
  room's `Floorboards` and `BOARD_RELIEF`: `[origin, 1 / pitch, height, band]`,
  `[depth, bevel, repeats per unit along a board, U slope to X slope]`,
  `[start, 1 / length, stagger, underlay]` and `[half_width, bevel_slope,
  cavity, layer]`. A band below 0 marks a room without boards, and a
  `1 / length` of 0 boards without ends. `BoardRelief.untraced()` gives the
  channel between two boards no depth, so no ray sinks into it and it is a
  dark line where the mesh lies, and `BoardRelief.flat()` neither rounds a
  face toward it nor shades it besides.
- `mirror_view_proj` at 11056 and the four vec4 of `mirror` at 11120 belong to
  the floor's reflections. `set_mirror` writes them for the scene passes: the
  frame's unjittered view-projection, then `[strength, polish, bend, 0]`,
  `[blur_x, blur_y, max_blur_x, max_blur_y]`, `[fade_from, fade_to, taps,
  dither_frame]` and `[height, edge, min_blur, grazing]`. `mirrored` gives the
  block of the passes that draw the image: `mirror[0]` is `[0, 0, 0, 1]`,
  `mirror[2].y` the `fade_to` that scales the height in alpha and
  `mirror[3].x` the plane's height. All are zero in a frame without
  reflections.

## Materials

Instance flag bits 8–11 select `Item` (0), `Shell` (1), `Painted` (2),
`Wire` (3) or `Rug` (4). The shader looks up `set × 20 + finish` in the
100 rows returned by `material_table()`. See [material.blood](material.blood)
for the definitions.

A `Material` is six vec4, which the shaders read as they are.

| Lane | x | y | z | w |
| --- | --- | --- | --- | --- |
| `surface` | Perceptual roughness | Metallic share | Reflectance of the dielectric share head on, `f0_from_ior` | Gain of the room cube |
| `layers` | Clear coat strength | Clear coat roughness | Sheen of a fabric | How far diffuse light wraps round the body and shines through it |
| `relief` | `TEX_SURFACE` layer, or -1 | Repeats per unit of object space along U | The same along V | What the layer's slopes are multiplied by |
| `detail` | How much the layer's tone varies the base colour | The same for roughness | Strength of a second, finer reading of the layer | Effect: 0 none, 1 a brew that boils, 2 facets that glint, 3 floorboards |
| `glow` | Light given off by day, as a multiple of the base colour | The same by night | A rim of it at grazing angles, or how brightly a see-through surface's silhouette mirrors the room | Iridescence |
| `color` | Base colour gain | Saturation, 1 as painted | Opacity of a see-through surface head on | The same along its edge |


## Pipelines and bind points

A host builds scene pipelines per pass kind, sample count and, for the kinds
that shade surfaces, the features of `SetShading`, and post pipelines per
program, destination format and blend. The features are constant 0 of the
Metal fragment functions (`shadeFeatures`, a function constant) and the
`SHADE_FEATURES` override of the WGSL module. Every pass uses
less-equal depth testing and a Depth32Float attachment.


| Kind | Vertex | Fragment | Front face | Cull | Depth write | Blend |
| --- | --- | --- | --- | --- | --- | --- |
| Shadow | `shadow_vertex` | None | Counter-clockwise | None | Yes | |
| Opaque | `storybook_vertex` | `opaque_fragment` | Counter-clockwise | Back | Yes | Replace |
| Flame | `storybook_vertex` | `flame_fragment` | Counter-clockwise | Back | Yes | Replace |
| Clear | `storybook_vertex` | `clear_fragment` | Counter-clockwise | Back | No | Straight alpha |
| Mote | `storybook_vertex` | `clear_fragment` | Counter-clockwise | Back | No | Straight alpha for colour. Alpha is replaced by the fragment's, negated |
| ReflectOpaque | `storybook_vertex` | `opaque_fragment` | Clockwise | Back | Yes | Replace |
| ReflectFlame | `storybook_vertex` | `flame_fragment` | Clockwise | Back | Yes | Replace |

Post draws use `post_vertex`, which needs no vertex buffers, and three vertices.
Scene passes render linear HDR. Composite tone-maps and sRGB-encodes, so the
drawable is a UNORM format.

| Resource | Metal | WebGPU |
| --- | --- | --- |
| Mesh vertices, instances | Vertex buffers 0, 1 | Vertex buffers 0, 1 |
| `SceneUniforms` | Buffer 2, both stages | Group 0 binding 0 |
| `T_SHADOW` and a linear clamping less-equal comparison sampler | Texture 0, sampler 0 | Group 0 bindings 1, 2 |
| `TEX_ENVIRONMENT` cube for the scene fragment stages | Texture 9, sampler 1 | Group 0 bindings 14, 4 |
| `TEX_SURFACE` and a repeating trilinear sampler, for the scene fragment stages | Texture 1, sampler 1 | Group 0 bindings 3, 4 |
| `TEX_GI_R`, `_G`, `_B`, `TEX_GI_DYN_R`, `_G`, `_B` and a clamping linear sampler | Textures 2–7, sampler 2 | Group 0 bindings 5–10, 11 |
| `T_REFLECT`, read with the GI volumes' sampler, for the opaque and clear fragment stages | Texture 8 | Group 0 binding 12 |
| The frame's instances, for the opaque and clear fragment stages | Fragment buffer 1 | Group 0 binding 13, read-only storage |
| `PostParams` | Fragment buffer 0 | Group 1 binding 0 |
| Linear and nearest clamping samplers | Samplers 0, 1 | Group 1 bindings 1, 2 |
| Post sources 0–3 | Textures 0–3 | Group 1 bindings 3–6 |
| Frame's last `SceneUniforms`, for post draws | Buffer 2 | Group 0 binding 0 |
| `T_SHADOW` and its sampler, for post draws | Texture 4, sampler 2 | Group 0 bindings 1, 2 |

Bind a dummy depth texture in place of `T_SHADOW` when the bound uniforms
disable shadows or the pass draws into `T_SHADOW`, and a 1 × 1 dummy for an
empty post source. Bind a 1 × 1 Rgba16Float stand-in in place of `T_REFLECT`
in a pass whose colour target it is, since a pass cannot read what it draws
into, and when the configuration does not use the slot. No shader samples the
stand-in: the uniforms of those passes carry no reflection strength. A post source is bound as what its target is: colour, depth
or multisampled depth. Every target can therefore be both rendered to and read. Nothing else has a stand-in: a host fails the frame when a
draw would read a static texture the engine has given no pixels, or when a
post draw comes with no uniform block.
The volumetric march is the post program that reads the scene uniforms and
shadow map.

Consecutive passes into the same colour and depth targets may share one
render pass when each later one loads both. The resolve target and the depth
store of the shared pass are those of its last pass. Both hosts do this.
