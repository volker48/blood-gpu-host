
// The lower edge of the light's orthographic map crosses both rooms. Fade the
// filtered shadow over the last third of a world unit before the map runs out.
fn shadowCoverage(p: vec3f) -> f32 {
    let edge = min(p.xy, vec2f(1.0) - p.xy);
    return smoothstep(0.0, 1.0, min(min(edge.x * 63.0, edge.y * 35.4), (1.0 - p.z) * 102.0));
}

fn visibility(s: Surface, front: bool) -> f32 {
    if scene.hasShadow == 0u || (s.flags & 1u) == 0u { return 1.0; }
    // The map shades the key by day and the moon by night. Neither lights a surface that
    // faces away from it, so such a fragment does without the lookup.
    let toLight = select(scene.keyDir.xyz, scene.moonDir.xyz, scene.dark >= 0.5);
    let NdotL = dot(select(-s.normal, s.normal, front), toLight);
    if NdotL <= 0.0 { return 0.0; }
    let p = s.shadow.xyz / s.shadow.w;
    if any(p.xy <= vec2f(0.0)) || any(p.xy >= vec2f(1.0)) || p.z > 1.0 { return 1.0; }
    let uv = vec2f(p.x, 1.0 - p.y);
    let z = p.z - 0.00055;
    // The mirror image is seen blurred in the floor: one filtered comparison serves it.
    if scene.mirror[0].w > 0.5 { return mix(1.0, textureSampleCompareLevel(shadowMap, shadowSampler, uv, z), shadowCoverage(p)); }
    // Rotated PCSS: 6-tap blocker search (center + 5 spiral) + 8-tap rotated Vogel PCF,
    // widening the penumbra linearly with ortho blocker distance so distant casters soften.
    let turn = 6.2831853 * interleavedGradient(s.position.xy, scene.mirror[2].w);
    let slope = clamp(sqrt(max(1.0 - NdotL * NdotL, 0.0)) / max(NdotL, 0.25), 0.0, 2.5);
    let selfBias = 0.00055 * slope;
    let searchTex = 26.0;
    var blockers = 0.0;
    var blockerDepth = 0.0;
    let d0 = textureLoad(shadowMap, clamp(vec2i(uv * 1024.0), vec2i(0), vec2i(1023)), 0);
    if d0 < z {
        blockerDepth += d0;
        blockers += 1.0;
    }
    var sDir = vec2f(cos(turn), sin(turn));
    for (var i = 0u; i < 5u; i++) {
        let frac = (f32(i) + 0.5) * (1.0 / 5.0);
        let radTex = searchTex * (0.14 + 0.86 * frac);
        let suv = uv + sDir * (radTex * scene.shadowTexel);
        let depth = textureLoad(shadowMap, clamp(vec2i(suv * 1024.0), vec2i(0), vec2i(1023)), 0);
        if depth < z - selfBias * radTex {
            blockerDepth += depth;
            blockers += 1.0;
        }
        sDir = vec2f(sDir.x * -0.7373688 - sDir.y * 0.6754903, sDir.x * 0.6754903 + sDir.y * -0.7373688);
    }
    if blockers == 0.0 { return 1.0; }
    let avgBlocker = blockerDepth / blockers;
    let gap = max(z - avgBlocker, 0.0);
    let penumbra = clamp(1.3 + gap * mix(46.0, 130.0, smoothstep(0.052, 0.095, gap)), 1.3, 28.0);
    let r = scene.shadowTexel * penumbra;
    let zTap = z - min(penumbra * selfBias * 0.25, 0.006);
    var pDir = vec2f(cos(turn + 1.0471976), sin(turn + 1.0471976));
    var sum = 0.0;
    for (var i = 0u; i < 8u; i++) {
        let rad = sqrt((f32(i) + 0.5) * (1.0 / 8.0)) * r;
        sum += textureSampleCompareLevel(shadowMap, shadowSampler, uv + pDir * rad, zTap);
        pDir = vec2f(pDir.x * -0.7373688 - pDir.y * 0.6754903, pDir.x * 0.6754903 + pDir.y * -0.7373688);
    }
    return mix(1.0, sum * (1.0 / 8.0), shadowCoverage(p));
}
