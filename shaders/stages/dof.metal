
// The circle of confusion of a surface at view depth `depth` seen at `uv`, as
// gpu_host.Focus.coc: its blur radius in pixels of the half-size target, negative nearer
// than the plane in focus. `lens` is [band, aperture, max_coc, near] and `plane` Focus.plane.
float cocOf(float depth, float2 uv, float4 lens, float4 plane) {
    const auto off = depth * (plane.x * uv.x + plane.y * uv.y + plane.z) + plane.w;
    const auto side = off < 0.0 ? lens.w : 1.0;
    const auto radius = side * min(lens.y * max(abs(off) - lens.x, 0.0) / max(depth, 1.0e-3), lens.z);
    return off < 0.0 ? -radius : radius;
}

// The cosine and sine of the golden angle, which turns each tap of a disc from the last.
constant float2 GOLDEN_TURN = float2(-0.73736888, 0.67549029);

// PostProgram.DofBlur: depth of field at half size, in the stage v[0].x names.
// Stage 0 halves source 0, the resolved frame, and writes to alpha the circle of confusion
// of least radius among the four pixels each of its own covers, so that a pixel astride a
// sharp edge counts as sharp. View depth is the size of source 0's alpha when v[0].y is 1
// and source 1 otherwise. Scene alpha marks clear surfaces that do not write
// depth. Keep the background blur through clear panes and protect bright rims.
//   v[0]: zw = source 0's texel size. v[1]: the lens and v[2]: the plane in focus, as
//   cocOf takes them.
// Stage 1 gathers a disc about each pixel of source 0, stage 0's output: a tap counts as
// far as its own circle reaches the pixel, and one that lies behind the pixel reaches no
// further than twice the pixel's own circle, so what is in focus keeps its edge against
// what is behind it while what is in front spreads over it. Alpha takes the mean radius of
// what was gathered.
//   v[0]: y = taps, zw = source 0's texel size. v[1]: w = the disc's radius in texels.
// Stage 2 passes a 3 x 3 tent over source 0, stage 1's output.
//   v[0]: zw = source 0's texel size.
fragment float4 dof_blur_fragment(PostOut in [[stage_in]],
                                  texture2d<float> src [[texture(0)]],
                                  texture2d<float> auxiliary [[texture(1)]],
                                  sampler lin [[sampler(0)]],
                                  sampler nearest [[sampler(1)]],
                                  constant PostParams& post [[buffer(0)]]) {
    const auto stage = post.v[0].x;
    const auto texel = post.v[0].zw;
    if (stage < 0.5) {
        const auto picture = src.sample(lin, in.uv, level(0.0));
        float4 mask;
        float4 z;
        if (post.v[0].y > 0.5) {
            z = abs(src.gather(nearest, in.uv, int2(0), component::w));
            mask = auxiliary.gather(nearest, in.uv, int2(0), component::w);
        } else {
            z = auxiliary.gather(nearest, in.uv, int2(0), component::x);
            mask = src.gather(nearest, in.uv, int2(0), component::w);
        }
        const auto coverage = max(max(mask.x, mask.y), max(mask.z, mask.w));
        auto coc = cocOf(z.x, in.uv, post.v[1], post.v[2]);
        for (int k = 1; k < 4; k++) {
            const auto c = cocOf(z[k], in.uv, post.v[1], post.v[2]);
            if (abs(c) < abs(coc)) { coc = c; }
        }
        return float4(picture.rgb, coc * (1.0 - smoothstep(0.10, 0.55, coverage)));
    }
    if (stage > 1.5) {
        const auto h = 0.5 * texel;
        const auto a = src.sample(lin, in.uv + float2(-h.x, -h.y), level(0.0));
        const auto b = src.sample(lin, in.uv + float2(h.x, -h.y), level(0.0));
        const auto c = src.sample(lin, in.uv + float2(-h.x, h.y), level(0.0));
        const auto d = src.sample(lin, in.uv + float2(h.x, h.y), level(0.0));
        // The tent smooths colour. Keep its sharpest radius so the wall
        // cannot spread blur back over a focused silhouette.
        return float4((a.rgb + b.rgb + c.rgb + d.rgb) * 0.25, min(min(a.a, b.a), min(c.a, d.a)));
    }
    const auto centre = src.sample(nearest, in.uv, level(0.0));
    const auto count = int(post.v[0].y);
    auto sum = centre.rgb;
    auto size = abs(centre.a);
    auto total = 1.0;
    auto turn = float2(1.0, 0.0);
    for (int i = 0; i < count; i++) {
        const auto r = post.v[1].w * sqrt((float(i) + 0.5) / float(count));
        const auto tap = src.sample(nearest, in.uv + turn * r * texel, level(0.0));
        auto spread = abs(tap.a);
        if (tap.a > centre.a) { spread = min(spread, 2.0 * abs(centre.a)); }
        const auto m = smoothstep(r - 0.5, r + 0.5, spread);
        sum += mix(sum / total, tap.rgb, m);
        size += mix(size / total, spread, m);
        total += 1.0;
        turn = float2(turn.x * GOLDEN_TURN.x - turn.y * GOLDEN_TURN.y, turn.x * GOLDEN_TURN.y + turn.y * GOLDEN_TURN.x);
    }
    return float4(sum / total, size / total);
}
