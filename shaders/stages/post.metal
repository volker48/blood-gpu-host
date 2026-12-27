
// ---------------------------------------------------------------------------
// HDR Bloom + Filmic Post-Processing Passes
// ---------------------------------------------------------------------------

// Post fragment bind points: PostParams at buffer 0, a linear and a nearest clamping sampler
// at samplers 0 and 1, and the draw's four sources at textures 0-3. A source is a colour
// target, except source 0 of the depth prep programs, which is the scene's depth target.
// The host also binds the frame's last SceneUniforms at buffer 2 and the shadow map with its
// comparison sampler at texture 4 / sampler 2, which the volumetric march reads.

// The sixteen vec4 of gpu_host.PostParams. Each program documents the lanes it reads.
struct PostParams {
    float4 v[16];
};
static_assert(sizeof(PostParams) == 256, "Blood post parameter stride");

struct PostOut {
    float4 position [[position]];
    float2 uv;
};

vertex PostOut post_vertex(uint vid [[vertex_id]]) {
    const float2 pos[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    const float2 p = pos[vid];
    PostOut out;
    out.position = float4(p, 0.0, 1.0);
    out.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    return out;
}

// PostProgram.DepthPrep: the view-space depth of source 0, the scene's depth target, for
// the pixel it is drawn to.
// v[0]: view depth = x / (depth + y).
fragment float4 depth_prep_fragment(PostOut in [[stage_in]],
                                    depth2d<float> depth [[texture(0)]],
                                    constant PostParams& post [[buffer(0)]]) {
    const auto d = depth.read(uint2(in.position.xy));
    return float4(post.v[0].x / (d + post.v[0].y), 0.0, 0.0, 1.0);
}

// PostProgram.DepthPrepMs: the same from sample 0 of a multisampled depth target.
fragment float4 depth_prep_ms_fragment(PostOut in [[stage_in]],
                                       depth2d_ms<float> depth [[texture(0)]],
                                       constant PostParams& post [[buffer(0)]]) {
    const auto d = depth.read(uint2(in.position.xy), 0);
    return float4(post.v[0].x / (d + post.v[0].y), 0.0, 0.0, 1.0);
}

// Interleaved gradient noise (Jimenez): a per-pixel value in 0..1 whose every 3 x 3 block is
// close to evenly spread. `frame` moves the pattern along itself, so that successive frames
// give each pixel a well-spread sequence.
float interleavedGradient(float2 pixel, float frame) {
    const auto p = pixel + 5.588238 * frame;
    return fract(52.9829189 * fract(0.06711056 * p.x + 0.00583715 * p.y));
}
