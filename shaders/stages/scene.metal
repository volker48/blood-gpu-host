#include <metal_stdlib>
using namespace metal;

// What the surfaces of a draw may ask of shade(), as GpuCmd.SetShading chose for the draw:
// the gpu_host.SHADE_* bits. A program built without a bit leaves out the work behind it, and
// Blood gives it only surfaces whose materials, in frames whose scene, do not ask for it.
constant uint shadeFeatures [[function_constant(0)]];
// A lobe of the surface's own, which a matte material has none of.
constant bool shadeLobes = (shadeFeatures & 1u) != 0u;
constant bool shadeCoat = (shadeFeatures & 2u) != 0u;
constant bool shadeSheen = (shadeFeatures & 4u) != 0u;
// Light that wraps round the body and shines through it.
constant bool shadeBody = (shadeFeatures & 8u) != 0u;
// A brew that boils, facets that glint, iridescence and a rim that glows.
constant bool shadeEffects = (shadeFeatures & 16u) != 0u;
// Relief from a TEX_SURFACE layer.
constant bool shadeRelief = (shadeFeatures & 32u) != 0u;
// Floorboards, traced for parallax, with the mirror image in their polish.
constant bool shadeBoards = (shadeFeatures & 64u) != 0u;
// The picture lights over the trays.
constant bool shadePicture = (shadeFeatures & 128u) != 0u;

// One row of gpu_host.Material.
struct Material {
    // Roughness, metallic share, a dielectric's reflectance head on, room reflection gain.
    float4 surface;
    // Clear coat strength and roughness, sheen, how far light wraps round and shines through.
    float4 layers;
    // TEX_SURFACE layer or -1, repeats per unit along U and V, slope scale.
    float4 relief;
    // Tone to base colour, tone to roughness, finer reading's strength, effect.
    float4 detail;
    // Glow by day and by night, rim, iridescence.
    float4 glow;
    // Base colour gain and saturation, opacity of a see-through surface head on and at its edge.
    float4 color;
};

struct SceneUniforms {
    float4x4 viewProj;
    float4x4 shadowMatrix;
    packed_float3 cameraPos;
    float dark;
    float4 keyDir;
    float4 keyColor;
    float4 moonDir;
    float4 moonColor;
    float4 skyColor;
    float4 groundColor;
    float4 ambientColor;
    float envIntensity;
    float shadowTexel;
    uint hasShadow;
    uint candleCount;
    float4 candlePos[6];
    float4 candleColor[6];
    float4 giOrigin;
    float4 giInvExtent;
    float4 giDynScale;
    float4 giDynBias;
    float4 giBakeOrigin;
    float4 giBakeInvExtent;
    float4 giOpen;
    uint4 contactMeta;
    float4 contactSlab;
    uint4 contactBins[4];
    float4 contactAO[32];
    float4 pictureColor;
    float4 picturePos[2];
    float4 pictureBlockerMin[2];
    float4 pictureBlockerMax[2];
    float4 pictureReach;
    float4 pictureAim;
    float4 pictureCone;
    // gpu_host.SpecularTuning. [0]: x, y the roughness below which a layer mirrors the
    // room cube and above which the light around it, z that light's gain, w the least alpha of
    // a light's highlight. [1]: x the radiance, per unit of a lobe's alpha squared, under
    // which a light gives no highlight, y the roughness from which a surface without a coat
    // takes none at all. z and w hold the UV depths of grain and leather.
    float4 specular[2];
    // gpu_host.material_table: row = material set * 20 + finish.
    Material materials[100];
    // gpu_host.ReliefTuning: x the share of a normal's component no projection is read
    // under, y how many times finer the second reading is, z what a reading's footprint is
    // multiplied by, w what a floorboard's number is multiplied by to give its start along V.
    float4 relief;
    // SceneUniforms.set_floorboards. [0]: x object-space X of a gap between boards, y boards
    // per unit, z the height of their faces, w how far from it a face may lie. [1]: x the
    // depth of the channel between two boards, y how far from it a face is rounded over,
    // z the layer's repeats per unit along a board, w what its slopes across a board are
    // multiplied by. [2]: x object-space Z the boards' ends are counted from, y boards per
    // unit along a row or 0 for boards without ends, z the share of a board each row lies
    // further along than the last, w how many times lighter a face is than what lies under
    // the boards. [3]: x half the channel's width, y a face's slope at the channel's lip,
    // z how much of the room's light the channel's depth takes, w the layer.
    float4 boards[4];
    // SceneUniforms.set_mirror: the unjittered view-projection the floor finds itself in
    // T_REFLECT with, the room's mirror image.
    float4x4 mirrorViewProj;
    // [0]: x the share of what the floor's polish mirrors that the image supplies, y the
    // polish's reflectance head on, z how far the floor's relief bends a mirrored ray, w 1 in
    // the passes that draw the image, SceneUniforms.mirrored. [1]: x, y the blur of a mirrored
    // ray per unit of the polish's alpha, z, w the most blur, all in shares of the image's
    // width and height. [2]: x, y the heights the image fades out between, z samples of the
    // image, w which turn of their pattern. [3]: x the mirror plane's height, y the share of
    // the image at its edges over which the bend and the blur shrink to nothing, z the least
    // blur in the image's texels, w the polish's reflectance along the floor.
    float4 mirror[4];
};
static_assert(sizeof(SceneUniforms) == 11184, "Blood uniform stride");
static_assert(__builtin_offsetof(SceneUniforms, hasShadow) == 264, "Blood uniform layout");
static_assert(__builtin_offsetof(SceneUniforms, giOrigin) == 464, "Blood uniform layout");
static_assert(__builtin_offsetof(SceneUniforms, contactMeta) == 576, "Blood uniform layout");
static_assert(__builtin_offsetof(SceneUniforms, contactAO) == 672, "Blood uniform layout");
static_assert(__builtin_offsetof(SceneUniforms, pictureColor) == 1184, "Blood uniform layout");
static_assert(__builtin_offsetof(SceneUniforms, pictureReach) == 1296, "Blood uniform layout");
static_assert(__builtin_offsetof(SceneUniforms, specular) == 1344, "Blood uniform layout");
static_assert(__builtin_offsetof(SceneUniforms, materials) == 1376, "Blood uniform layout");
static_assert(__builtin_offsetof(SceneUniforms, relief) == 10976, "Blood uniform layout");
static_assert(__builtin_offsetof(SceneUniforms, boards) == 10992, "Blood uniform layout");
static_assert(__builtin_offsetof(SceneUniforms, mirrorViewProj) == 11056, "Blood uniform layout");
static_assert(__builtin_offsetof(SceneUniforms, mirror) == 11120, "Blood uniform layout");
static_assert(sizeof(Material) == 96, "Blood material stride");
