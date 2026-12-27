
// How many samples a side the meter takes of the smallest bloom level.
const METER_GRID = 6;

// PostProgram.Luminance: meters the frame and steps the adapted luminance toward it, as
// gpu_host.Exposure.adapt does. Source 0's alpha is the mean log2 luminance of the scene
// under each texel of the smallest bloom level, source 1 the adapted log2 luminance the
// last frame left, and the 1 x 1 destination takes this frame's.
// v[0]: x = 1 when source 1 holds a value, otherwise the metered luminance is written as
//       it is. y, z = the share of the way to a brighter and to a darker metered luminance
//       this frame moves. w = how fast a sample's weight falls with its squared distance
//       from the middle of the view.
@fragment fn luminance_fragment(in: PostOut) -> @location(0) vec4f {
    var sum = 0.0;
    var total = 0.0;
    for (var y = 0; y < METER_GRID; y++) {
        for (var x = 0; x < METER_GRID; x++) {
            let at = (vec2f(f32(x), f32(y)) + 0.5) / f32(METER_GRID);
            let d = at - vec2f(0.5);
            let w = exp(-dot(d, d) * post.v[0].w);
            sum += textureSampleLevel(postTex0, postSampler, at, 0.0).a * w;
            total += w;
        }
    }
    let metered = clamp(sum / total, EV_FLOOR, EV_CEIL);
    if post.v[0].x < 0.5 { return vec4f(metered, 0.0, 0.0, 1.0); }
    let adapted = textureSampleLevel(postTex1, postNearest, vec2f(0.5), 0.0).r;
    let rate = select(post.v[0].z, post.v[0].y, metered > adapted);
    return vec4f(adapted + (metered - adapted) * rate, 0.0, 0.0, 1.0);
}
