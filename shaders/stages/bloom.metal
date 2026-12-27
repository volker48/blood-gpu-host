
float3 softThreshold(float3 c, float threshold, float knee) {
    const auto br = max(c.r, max(c.g, c.b));
    const auto soft = clamp(br - threshold + knee, 0.0, 2.0 * knee);
    const auto contrib = max(br - threshold, (soft * soft) / max(4.0 * knee, 1e-4));
    return c * (contrib / max(br, 1e-4));
}

float karisWeight(float3 c) {
    const auto l = dot(c, float3(0.2126, 0.7152, 0.0722));
    return 1.0 / (1.0 + l);
}

// The stops a metered luminance is held within: gpu_host.EV_FLOOR and EV_CEIL.
constant float EV_FLOOR = -16.0;
constant float EV_CEIL = 16.0;

// What scene radiance is multiplied by: gpu_host.Exposure.scale of the adapted log2
// luminance in `lum`, a 1 x 1 target. `a` is [key, ev_ref, compensation, 1 when `lum`
// holds a value] and `b.xy` the stops its departure from ev_ref is held within. Without a
// value the exposure is the key.
float exposureOf(texture2d<float> lum, sampler nearest, float4 a, float4 b) {
    const auto ev = a.w > 0.5 ? lum.sample(nearest, float2(0.5), level(0.0)).r : a.y;
    return a.x * exp2(-a.z * clamp(ev - a.y, b.x, b.y));
}

// PostProgram.BloomDown: 13-tap Jimenez/Karis downsample of source 0. Alpha carries the
// mean log2 luminance of the unexposed scene down the chain, for PostProgram.Luminance.
// v[0]: xy = texel size of source 0, z = bright-pass threshold, w = its knee.
// v[1]: x = 1 for the first level, which reads the scene: it weighs its taps against
//       fireflies, exposes them by source 1 and applies the threshold. y = the share of
//       what the threshold holds back that is let through all the same. z = glint gain.
// v[2], v[3]: the first level's exposure, as exposureOf takes them.
fragment float4 bloom_downsample_fragment(PostOut in [[stage_in]],
                                          texture2d<float> src [[texture(0)]],
                                          texture2d<float> lum [[texture(1)]],
                                          sampler lin [[sampler(0)]],
                                          sampler nearest [[sampler(1)]],
                                          constant PostParams& post [[buffer(0)]]) {
    const auto params = post.v[0];
    const auto t = params.xy;
    const auto uv = in.uv;
    const auto a = src.sample(lin, uv + float2(-2.0, -2.0) * t, level(0.0));
    const auto b = src.sample(lin, uv + float2( 0.0, -2.0) * t, level(0.0));
    const auto c = src.sample(lin, uv + float2( 2.0, -2.0) * t, level(0.0));
    const auto d = src.sample(lin, uv + float2(-1.0, -1.0) * t, level(0.0));
    const auto e = src.sample(lin, uv + float2( 1.0, -1.0) * t, level(0.0));
    const auto f = src.sample(lin, uv + float2(-2.0,  0.0) * t, level(0.0));
    const auto g = src.sample(lin, uv, level(0.0));
    const auto h = src.sample(lin, uv + float2( 2.0,  0.0) * t, level(0.0));
    const auto i = src.sample(lin, uv + float2(-1.0,  1.0) * t, level(0.0));
    const auto j = src.sample(lin, uv + float2( 1.0,  1.0) * t, level(0.0));
    const auto k = src.sample(lin, uv + float2(-2.0,  2.0) * t, level(0.0));
    const auto l = src.sample(lin, uv + float2( 0.0,  2.0) * t, level(0.0));
    const auto m = src.sample(lin, uv + float2( 2.0,  2.0) * t, level(0.0));

    const auto plain = g * 0.125 + (a + c + k + m) * 0.03125 + (b + f + h + l) * 0.0625 + (d + e + i + j) * 0.125;
    if (post.v[1].x < 0.5) { return float4(max(plain.rgb, float3(0.0)), plain.a); }

    const auto g0 = (d.rgb + e.rgb + i.rgb + j.rgb) * 0.25;
    const auto g1 = (a.rgb + b.rgb + f.rgb + g.rgb) * 0.25;
    const auto g2 = (b.rgb + c.rgb + g.rgb + h.rgb) * 0.25;
    const auto g3 = (f.rgb + g.rgb + k.rgb + l.rgb) * 0.25;
    const auto g4 = (g.rgb + h.rgb + l.rgb + m.rgb) * 0.25;
    const auto w0 = karisWeight(g0) * 0.50;
    const auto w1 = karisWeight(g1) * 0.125;
    const auto w2 = karisWeight(g2) * 0.125;
    const auto w3 = karisWeight(g3) * 0.125;
    const auto w4 = karisWeight(g4) * 0.125;
    const auto avg = (g0 * w0 + g1 * w1 + g2 * w2 + g3 * w3 + g4 * w4) / max(w0 + w1 + w2 + w3 + w4, 1e-4);
    const auto exposed = max(avg, float3(0.0)) * exposureOf(lum, nearest, post.v[2], post.v[3]);
    auto excess = softThreshold(exposed, params.z, params.w);
    const auto excessPeak = max(excess.r, max(excess.g, excess.b));
    // Softly bound each emitter's bloom contribution while preserving its hue.
    excess *= 2.8 / (2.8 + excessPeak);
    // Apply the daylight gain to the bounded light so a small, hot glint
    // gets its full share without moving the threshold or the meter.
    const auto luminance = dot(exposed, float3(0.2126, 0.7152, 0.0722));
    excess *= 1.0 + post.v[1].z * smoothstep(params.z - 2.0 * max(params.w, 1.0e-4), params.z, luminance);
    const auto bright = mix(excess, exposed, post.v[1].y);
    const auto luma = dot(max(plain.rgb, float3(0.0)), float3(0.2126, 0.7152, 0.0722));
    return float4(bright, clamp(log2(max(luma, 1.0e-5)), EV_FLOOR, EV_CEIL));
}

// PostProgram.BloomUp: 9-tap tent upsample of source 0, drawn with POST_BLEND_OVER so that
// the destination becomes a mix of itself and the wider level under it.
// v[0]: xy = the tent's radius in source 0's texture coordinates, z = the share of the
//       result that source 0 supplies.
fragment float4 bloom_upsample_fragment(PostOut in [[stage_in]],
                                        texture2d<float> src [[texture(0)]],
                                        sampler lin [[sampler(0)]],
                                        constant PostParams& post [[buffer(0)]]) {
    const auto t = post.v[0].xy;
    const auto uv = in.uv;
    auto sum = src.sample(lin, uv, level(0.0)).rgb * 4.0;
    sum += (src.sample(lin, uv + float2(-t.x,  0.0), level(0.0)).rgb +
            src.sample(lin, uv + float2( t.x,  0.0), level(0.0)).rgb +
            src.sample(lin, uv + float2( 0.0, -t.y), level(0.0)).rgb +
            src.sample(lin, uv + float2( 0.0,  t.y), level(0.0)).rgb) * 2.0;
    sum += src.sample(lin, uv + float2(-t.x, -t.y), level(0.0)).rgb +
           src.sample(lin, uv + float2( t.x, -t.y), level(0.0)).rgb +
           src.sample(lin, uv + float2(-t.x,  t.y), level(0.0)).rgb +
           src.sample(lin, uv + float2( t.x,  t.y), level(0.0)).rgb;
    const auto share = post.v[0].z;
    return float4(sum * (share / 16.0), 1.0 - share);
}
