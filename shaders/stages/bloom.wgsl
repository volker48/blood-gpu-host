
fn karisWeight(c: vec3f) -> f32 {
    let l = dot(c, vec3f(0.2126, 0.7152, 0.0722));
    return 1.0 / (1.0 + l);
}

fn softThreshold(c: vec3f, threshold: f32, knee: f32) -> vec3f {
    let br = max(c.r, max(c.g, c.b));
    let soft = clamp(br - threshold + knee, 0.0, 2.0 * knee);
    let contrib = max(br - threshold, (soft * soft) / max(4.0 * knee, 1e-4));
    return c * (contrib / max(br, 1e-4));
}

// The stops a metered luminance is held within: gpu_host.EV_FLOOR and EV_CEIL.
const EV_FLOOR = -16.0;
const EV_CEIL = 16.0;

// What scene radiance is multiplied by: gpu_host.Exposure.scale of the adapted log2
// luminance in `lum`, a 1 x 1 target. `a` is [key, ev_ref, compensation, 1 when `lum`
// holds a value] and `b.xy` the stops its departure from ev_ref is held within. Without a
// value the exposure is the key.
fn exposureOf(lum: texture_2d<f32>, a: vec4f, b: vec4f) -> f32 {
    let ev = select(a.y, textureSampleLevel(lum, postNearest, vec2f(0.5), 0.0).r, a.w > 0.5);
    return a.x * exp2(-a.z * clamp(ev - a.y, b.x, b.y));
}

// PostProgram.BloomDown: 13-tap Jimenez/Karis downsample of source 0. Alpha carries the
// mean log2 luminance of the unexposed scene down the chain, for PostProgram.Luminance.
// v[0]: xy = texel size of source 0, z = bright-pass threshold, w = its knee.
// v[1]: x = 1 for the first level, which reads the scene: it weighs its taps against
//       fireflies, exposes them by source 1 and applies the threshold. y = the share of
//       what the threshold holds back that is let through all the same. z = glint gain.
// v[2], v[3]: the first level's exposure, as exposureOf takes them.
@fragment fn bloom_downsample_fragment(in: PostOut) -> @location(0) vec4f {
    let params = post.v[0];
    let t = params.xy;
    let uv = in.uv;
    let a = textureSampleLevel(postTex0, postSampler, uv + vec2f(-2.0, -2.0) * t, 0.0);
    let b = textureSampleLevel(postTex0, postSampler, uv + vec2f( 0.0, -2.0) * t, 0.0);
    let c = textureSampleLevel(postTex0, postSampler, uv + vec2f( 2.0, -2.0) * t, 0.0);
    let d = textureSampleLevel(postTex0, postSampler, uv + vec2f(-1.0, -1.0) * t, 0.0);
    let e = textureSampleLevel(postTex0, postSampler, uv + vec2f( 1.0, -1.0) * t, 0.0);
    let f = textureSampleLevel(postTex0, postSampler, uv + vec2f(-2.0,  0.0) * t, 0.0);
    let g = textureSampleLevel(postTex0, postSampler, uv, 0.0);
    let h = textureSampleLevel(postTex0, postSampler, uv + vec2f( 2.0,  0.0) * t, 0.0);
    let i = textureSampleLevel(postTex0, postSampler, uv + vec2f(-1.0,  1.0) * t, 0.0);
    let j = textureSampleLevel(postTex0, postSampler, uv + vec2f( 1.0,  1.0) * t, 0.0);
    let k = textureSampleLevel(postTex0, postSampler, uv + vec2f(-2.0,  2.0) * t, 0.0);
    let l = textureSampleLevel(postTex0, postSampler, uv + vec2f( 0.0,  2.0) * t, 0.0);
    let m = textureSampleLevel(postTex0, postSampler, uv + vec2f( 2.0,  2.0) * t, 0.0);

    let plain = g * 0.125 + (a + c + k + m) * 0.03125 + (b + f + h + l) * 0.0625 + (d + e + i + j) * 0.125;
    if post.v[1].x < 0.5 { return vec4f(max(plain.rgb, vec3f(0.0)), plain.a); }

    let g0 = (d.rgb + e.rgb + i.rgb + j.rgb) * 0.25;
    let g1 = (a.rgb + b.rgb + f.rgb + g.rgb) * 0.25;
    let g2 = (b.rgb + c.rgb + g.rgb + h.rgb) * 0.25;
    let g3 = (f.rgb + g.rgb + k.rgb + l.rgb) * 0.25;
    let g4 = (g.rgb + h.rgb + l.rgb + m.rgb) * 0.25;
    let w0 = karisWeight(g0) * 0.50;
    let w1 = karisWeight(g1) * 0.125;
    let w2 = karisWeight(g2) * 0.125;
    let w3 = karisWeight(g3) * 0.125;
    let w4 = karisWeight(g4) * 0.125;
    let avg = (g0 * w0 + g1 * w1 + g2 * w2 + g3 * w3 + g4 * w4) / max(w0 + w1 + w2 + w3 + w4, 1e-4);
    let exposed = max(avg, vec3f(0.0)) * exposureOf(postTex1, post.v[2], post.v[3]);
    var excess = softThreshold(exposed, params.z, params.w);
    let excessPeak = max(excess.r, max(excess.g, excess.b));
    // Softly bound each emitter's bloom contribution while preserving its hue.
    excess *= 2.8 / (2.8 + excessPeak);
    // Apply the daylight gain to the bounded light so a small, hot glint
    // gets its full share without moving the threshold or the meter.
    let luminance = dot(exposed, vec3f(0.2126, 0.7152, 0.0722));
    excess *= 1.0 + post.v[1].z * smoothstep(params.z - 2.0 * max(params.w, 1.0e-4), params.z, luminance);
    let bright = mix(excess, exposed, post.v[1].y);
    let luma = dot(max(plain.rgb, vec3f(0.0)), vec3f(0.2126, 0.7152, 0.0722));
    return vec4f(bright, clamp(log2(max(luma, 1.0e-5)), EV_FLOOR, EV_CEIL));
}

// PostProgram.BloomUp: 9-tap tent upsample of source 0, drawn with POST_BLEND_OVER so that
// the destination becomes a mix of itself and the wider level under it.
// v[0]: xy = the tent's radius in source 0's texture coordinates, z = the share of the
//       result that source 0 supplies.
@fragment fn bloom_upsample_fragment(in: PostOut) -> @location(0) vec4f {
    let t = post.v[0].xy;
    let uv = in.uv;
    var sum = textureSampleLevel(postTex0, postSampler, uv, 0.0).rgb * 4.0;
    sum += (textureSampleLevel(postTex0, postSampler, uv + vec2f(-t.x,  0.0), 0.0).rgb +
            textureSampleLevel(postTex0, postSampler, uv + vec2f( t.x,  0.0), 0.0).rgb +
            textureSampleLevel(postTex0, postSampler, uv + vec2f( 0.0, -t.y), 0.0).rgb +
            textureSampleLevel(postTex0, postSampler, uv + vec2f( 0.0,  t.y), 0.0).rgb) * 2.0;
    sum += textureSampleLevel(postTex0, postSampler, uv + vec2f(-t.x, -t.y), 0.0).rgb +
           textureSampleLevel(postTex0, postSampler, uv + vec2f( t.x, -t.y), 0.0).rgb +
           textureSampleLevel(postTex0, postSampler, uv + vec2f(-t.x,  t.y), 0.0).rgb +
           textureSampleLevel(postTex0, postSampler, uv + vec2f( t.x,  t.y), 0.0).rgb;
    let share = post.v[0].z;
    return vec4f(sum * (share / 16.0), 1.0 - share);
}
