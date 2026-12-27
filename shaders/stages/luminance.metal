
// How many samples a side the meter takes of the smallest bloom level.
constant int METER_GRID = 6;

// PostProgram.Luminance: meters the frame and steps the adapted luminance toward it, as
// gpu_host.Exposure.adapt does. Source 0's alpha is the mean log2 luminance of the scene
// under each texel of the smallest bloom level, source 1 the adapted log2 luminance the
// last frame left, and the 1 x 1 destination takes this frame's.
// v[0]: x = 1 when source 1 holds a value, otherwise the metered luminance is written as
//       it is. y, z = the share of the way to a brighter and to a darker metered luminance
//       this frame moves. w = how fast a sample's weight falls with its squared distance
//       from the middle of the view.
fragment float4 luminance_fragment(PostOut in [[stage_in]],
                                   texture2d<float> meter [[texture(0)]],
                                   texture2d<float> last [[texture(1)]],
                                   sampler lin [[sampler(0)]],
                                   sampler nearest [[sampler(1)]],
                                   constant PostParams& post [[buffer(0)]]) {
    auto sum = 0.0;
    auto total = 0.0;
    for (int y = 0; y < METER_GRID; y++) {
        for (int x = 0; x < METER_GRID; x++) {
            const auto at = (float2(float(x), float(y)) + 0.5) / float(METER_GRID);
            const auto d = at - float2(0.5);
            const auto w = exp(-dot(d, d) * post.v[0].w);
            sum += meter.sample(lin, at, level(0.0)).a * w;
            total += w;
        }
    }
    const auto metered = clamp(sum / total, EV_FLOOR, EV_CEIL);
    if (post.v[0].x < 0.5) { return float4(metered, 0.0, 0.0, 1.0); }
    const auto adapted = last.sample(nearest, float2(0.5), level(0.0)).r;
    const auto rate = metered > adapted ? post.v[0].y : post.v[0].z;
    return float4(adapted + (metered - adapted) * rate, 0.0, 0.0, 1.0);
}
