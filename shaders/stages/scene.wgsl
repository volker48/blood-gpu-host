// One row of gpu_host.Material.
struct Material {
    // Roughness, metallic share, a dielectric's reflectance head on, room reflection gain.
    surface: vec4f,
    // Clear coat strength and roughness, sheen, how far light wraps round and shines through.
    layers: vec4f,
    // TEX_SURFACE layer or -1, repeats per unit along U and V, slope scale.
    relief: vec4f,
    // Tone to base colour, tone to roughness, finer reading's strength, effect.
    detail: vec4f,
    // Glow by day and by night, rim, iridescence.
    glow: vec4f,
    // Base colour gain and saturation, opacity of a see-through surface head on and at its edge.
    color: vec4f,
}

// Vertex and instance attributes use separate streams. See README for strides.
struct SceneUniforms {
    viewProj: mat4x4f,
    shadowMatrix: mat4x4f,
    cameraPos: vec3f,
    dark: f32,
    keyDir: vec4f,
    keyColor: vec4f,
    moonDir: vec4f,
    moonColor: vec4f,
    skyColor: vec4f,
    groundColor: vec4f,
    ambientColor: vec4f,
    envIntensity: f32,
    shadowTexel: f32,
    hasShadow: u32,
    candleCount: u32,
    candlePos: array<vec4f, 6>,
    candleColor: array<vec4f, 6>,
    giOrigin: vec4f,
    giInvExtent: vec4f,
    giDynScale: vec4f,
    giDynBias: vec4f,
    giBakeOrigin: vec4f,
    giBakeInvExtent: vec4f,
    giOpen: vec4f,
    contactMeta: vec4u,
    contactSlab: vec4f,
    contactBins: array<vec4u, 4>,
    contactAO: array<vec4f, 32>,
    pictureColor: vec4f,
    picturePos: array<vec4f, 2>,
    pictureBlockerMin: array<vec4f, 2>,
    pictureBlockerMax: array<vec4f, 2>,
    pictureReach: vec4f,
    pictureAim: vec4f,
    pictureCone: vec4f,
    // gpu_host.SpecularTuning: in [0] x, y the roughness below which a layer mirrors the
    // room cube and above which the light around it, z that light's gain, w the least alpha of
    // a light's highlight; in [1] x the radiance, over a lobe's alpha squared, from which a
    // light gives it a highlight, y the roughness from which a surface without a coat takes
    // none at all. z and w hold the UV depths of grain and leather.
    specular: array<vec4f, 2>,
    // gpu_host.material_table: row = material set * 20 + finish.
    materials: array<Material, 100>,
    // gpu_host.ReliefTuning.lanes: the normal's share past which an axis' projection weighs
    // in, how many times finer the second reading is, what a reading's footprint is
    // multiplied by, and what a floorboard's number is multiplied by for its start along V.
    relief: vec4f,
    // SceneUniforms.set_floorboards. [0]: x object-space X of a gap between boards, y boards
    // per unit, z the height of their faces, w how far from it a face may lie. [1]: x the
    // depth of the channel between two boards, y how far from it a face is rounded over,
    // z the layer's repeats per unit along a board, w what its slopes across a board are
    // multiplied by. [2]: x object-space Z the boards' ends are counted from, y boards per
    // unit along a row or 0 for boards without ends, z the share of a board each row lies
    // further along than the last, w how many times lighter a face is than what lies under
    // the boards. [3]: x half the channel's width, y a face's slope at the channel's lip,
    // z how much of the room's light the channel's depth takes, w the layer.
    boards: array<vec4f, 4>,
    // SceneUniforms.set_mirror: the unjittered view-projection the floor finds itself in
    // T_REFLECT with, the room's mirror image.
    mirrorViewProj: mat4x4f,
    // [0]: x the share of what the floor's polish mirrors that the image supplies, y the
    // polish's reflectance head on, z how far the floor's relief bends a mirrored ray, w 1 in
    // the passes that draw the image, SceneUniforms.mirrored. [1]: x, y the blur of a mirrored
    // ray per unit of the polish's alpha, z, w the most blur, all in shares of the image's
    // width and height. [2]: x, y the heights the image fades out between, z samples of the
    // image, w which turn of their pattern. [3]: x the mirror plane's height, y the share of
    // the image at its edges over which the bend and the blur shrink to nothing, z the least
    // blur in the image's texels, w the polish's reflectance along the floor.
    mirror: array<vec4f, 4>,
}

// Group 0 is bound for every draw, scene and post: the uniforms, the shadow map with its
// comparison sampler, the TEX_SURFACE array with its repeating trilinear sampler, the GI
// volumes TEX_GI_R, _G, _B and TEX_GI_DYN_R, _G, _B with a clamping linear sampler, and
// T_REFLECT, which that sampler reads too, or a stand-in in the passes that draw into it.
@group(0) @binding(0) var<uniform> scene: SceneUniforms;
@group(0) @binding(1) var shadowMap: texture_depth_2d;
@group(0) @binding(2) var shadowSampler: sampler_comparison;
@group(0) @binding(3) var surfaceTex: texture_2d_array<f32>;
@group(0) @binding(4) var surfaceSampler: sampler;
@group(0) @binding(5) var giBakedR: texture_3d<f32>;
@group(0) @binding(6) var giBakedG: texture_3d<f32>;
@group(0) @binding(7) var giBakedB: texture_3d<f32>;
@group(0) @binding(8) var giDynR: texture_3d<f32>;
@group(0) @binding(9) var giDynG: texture_3d<f32>;
@group(0) @binding(10) var giDynB: texture_3d<f32>;
@group(0) @binding(11) var giSampler: sampler;
@group(0) @binding(12) var mirrorTex: texture_2d<f32>;
// The frame's instances, gpu_host.InstanceData, INSTANCE_FLOATS floats to each: the columns of
// an instance's transform lead it.
@group(0) @binding(13) var<storage, read> instances: array<f32>;
@group(0) @binding(14) var environment: texture_cube<f32>;
const INSTANCE_FLOATS = 22u;

// What the surfaces of a draw may ask of shade(), as GpuCmd.SetShading chose for the draw:
// the gpu_host.SHADE_* bits. A program built without a bit leaves out the work behind it, and
// Blood gives it only surfaces whose materials, in frames whose scene, do not ask for it.
override SHADE_FEATURES: u32 = 191u;
// A lobe of the surface's own, which a matte material has none of.
override shadeLobes: bool = (SHADE_FEATURES & 1u) != 0u;
override shadeCoat: bool = (SHADE_FEATURES & 2u) != 0u;
override shadeSheen: bool = (SHADE_FEATURES & 4u) != 0u;
// Light that wraps round the body and shines through it.
override shadeBody: bool = (SHADE_FEATURES & 8u) != 0u;
// A brew that boils, facets that glint, iridescence and a rim that glows.
override shadeEffects: bool = (SHADE_FEATURES & 16u) != 0u;
// Relief from a TEX_SURFACE layer.
override shadeRelief: bool = (SHADE_FEATURES & 32u) != 0u;
// Floorboards, traced for parallax, with the mirror image in their polish.
override shadeBoards: bool = (SHADE_FEATURES & 64u) != 0u;
// The picture lights over the trays.
override shadePicture: bool = (SHADE_FEATURES & 128u) != 0u;
