
// The sixteen vec4 of gpu_host.PostParams. Each program documents the lanes it reads.
struct PostParams {
    v: array<vec4f, 16>,
}

// Group 1 is bound for post draws only: PostParams, a linear and a nearest clamping sampler,
// and the draw's four sources. For a post draw group 0 holds the frame's last SceneUniforms,
// which the volumetric march reads along with the shadow map.
// A source is a colour target, except source 0 of the depth prep programs, which is the
// scene's depth target: those two bind it through a depth declaration of the same binding.
@group(1) @binding(0) var<uniform> post: PostParams;
@group(1) @binding(1) var postSampler: sampler;
@group(1) @binding(2) var postNearest: sampler;
@group(1) @binding(3) var postTex0: texture_2d<f32>;
@group(1) @binding(3) var postDepth0: texture_depth_2d;
@group(1) @binding(3) var postDepthMs0: texture_depth_multisampled_2d;
@group(1) @binding(4) var postTex1: texture_2d<f32>;
@group(1) @binding(5) var postTex2: texture_2d<f32>;
@group(1) @binding(6) var postTex3: texture_2d<f32>;

struct PostOut {
    @builtin(position) pos: vec4f,
    @location(0) uv: vec2f,
}

@vertex fn post_vertex(@builtin(vertex_index) vid: u32) -> PostOut {
    let uv = vec2f(f32((vid << 1u) & 2u), f32(vid & 2u));
    return PostOut(vec4f(uv * vec2f(2.0, -2.0) + vec2f(-1.0, 1.0), 0.0, 1.0), uv);
}

// PostProgram.DepthPrep: the view-space depth of source 0, the scene's depth target, for
// the pixel it is drawn to.
// v[0]: view depth = x / (depth + y).
@fragment fn depth_prep_fragment(in: PostOut) -> @location(0) vec4f {
    let d = textureLoad(postDepth0, vec2i(in.pos.xy), 0);
    return vec4f(post.v[0].x / (d + post.v[0].y), 0.0, 0.0, 1.0);
}

// PostProgram.DepthPrepMs: the same from sample 0 of a multisampled depth target.
@fragment fn depth_prep_ms_fragment(in: PostOut) -> @location(0) vec4f {
    let d = textureLoad(postDepthMs0, vec2i(in.pos.xy), 0);
    return vec4f(post.v[0].x / (d + post.v[0].y), 0.0, 0.0, 1.0);
}

// Interleaved gradient noise (Jimenez): a per-pixel value in 0..1 whose every 3 x 3 block is
// close to evenly spread. `frame` moves the pattern along itself, so that successive frames
// give each pixel a well-spread sequence.
fn interleavedGradient(pixel: vec2f, frame: f32) -> f32 {
    let p = pixel + 5.588238 * frame;
    return fract(52.9829189 * fract(0.06711056 * p.x + 0.00583715 * p.y));
}
