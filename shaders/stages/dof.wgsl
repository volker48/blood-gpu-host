
// The circle of confusion of a surface at view depth `depth` seen at `uv`, as
// gpu_host.Focus.coc: its blur radius in pixels of the half-size target, negative nearer
// than the plane in focus. `lens` is [band, aperture, max_coc, near] and `plane` Focus.plane.
fn cocOf(depth: f32, uv: vec2f, lens: vec4f, plane: vec4f) -> f32 {
    let off = depth * (plane.x * uv.x + plane.y * uv.y + plane.z) + plane.w;
    let side = select(1.0, lens.w, off < 0.0);
    let radius = side * min(lens.y * max(abs(off) - lens.x, 0.0) / max(depth, 1.0e-3), lens.z);
    return select(radius, -radius, off < 0.0);
}

// The cosine and sine of the golden angle, which turns each tap of a disc from the last.
const GOLDEN_TURN = vec2f(-0.73736888, 0.67549029);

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
@fragment fn dof_blur_fragment(in: PostOut) -> @location(0) vec4f {
    let stage = post.v[0].x;
    let texel = post.v[0].zw;
    if stage < 0.5 {
        let picture = textureSampleLevel(postTex0, postSampler, in.uv, 0.0);
        var mask: vec4f;
        var z: vec4f;
        if post.v[0].y > 0.5 {
            z = abs(textureGather(3, postTex0, postNearest, in.uv));
            mask = textureGather(3, postTex1, postNearest, in.uv);
        } else {
            z = textureGather(0, postTex1, postNearest, in.uv);
            mask = textureGather(3, postTex0, postNearest, in.uv);
        }
        let coverage = max(max(mask.x, mask.y), max(mask.z, mask.w));
        var coc = cocOf(z.x, in.uv, post.v[1], post.v[2]);
        for (var k = 1; k < 4; k++) {
            let c = cocOf(z[k], in.uv, post.v[1], post.v[2]);
            if abs(c) < abs(coc) { coc = c; }
        }
        return vec4f(picture.rgb, coc * (1.0 - smoothstep(0.10, 0.55, coverage)));
    }
    if stage > 1.5 {
        let h = 0.5 * texel;
        let a = textureSampleLevel(postTex0, postSampler, in.uv + vec2f(-h.x, -h.y), 0.0);
        let b = textureSampleLevel(postTex0, postSampler, in.uv + vec2f(h.x, -h.y), 0.0);
        let c = textureSampleLevel(postTex0, postSampler, in.uv + vec2f(-h.x, h.y), 0.0);
        let d = textureSampleLevel(postTex0, postSampler, in.uv + vec2f(h.x, h.y), 0.0);
        // The tent smooths colour. Keep its sharpest radius so the wall
        // cannot spread blur back over a focused silhouette.
        return vec4f((a.rgb + b.rgb + c.rgb + d.rgb) * 0.25, min(min(a.a, b.a), min(c.a, d.a)));
    }
    let centre = textureSampleLevel(postTex0, postNearest, in.uv, 0.0);
    let count = i32(post.v[0].y);
    var sum = centre.rgb;
    var size = abs(centre.a);
    var total = 1.0;
    var turn = vec2f(1.0, 0.0);
    for (var i = 0; i < count; i++) {
        let r = post.v[1].w * sqrt((f32(i) + 0.5) / f32(count));
        let tap = textureSampleLevel(postTex0, postNearest, in.uv + turn * r * texel, 0.0);
        var spread = abs(tap.a);
        if tap.a > centre.a { spread = min(spread, 2.0 * abs(centre.a)); }
        let m = smoothstep(r - 0.5, r + 0.5, spread);
        sum += mix(sum / total, tap.rgb, m);
        size += mix(size / total, spread, m);
        total += 1.0;
        turn = vec2f(turn.x * GOLDEN_TURN.x - turn.y * GOLDEN_TURN.y, turn.x * GOLDEN_TURN.y + turn.y * GOLDEN_TURN.x);
    }
    return vec4f(sum / total, size / total);
}
