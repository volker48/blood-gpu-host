
float interleavedGradient(float2 pixel, float frame);

// The lower edge of the light's orthographic map crosses both rooms. Fade the
// filtered shadow over the last third of a world unit before the map runs out.
float shadowCoverage(float3 p) {
    const auto edge = min(p.xy, float2(1.0) - p.xy);
    return smoothstep(0.0, 1.0, min(min(edge.x * 63.0, edge.y * 35.4), (1.0 - p.z) * 102.0));
}

float visibility(Surface s, bool front, constant SceneUniforms& scene,
                 depth2d<float> shadowMap, sampler shadowSampler) {
    if (scene.hasShadow == 0u || (s.flags & 1u) == 0u) { return 1.0; }
    // The map shades the key by day and the moon by night. Neither lights a surface that
    // faces away from it, so such a fragment does without the lookup.
    const auto toLight = scene.dark >= 0.5 ? scene.moonDir.xyz : scene.keyDir.xyz;
    const auto NdotL = dot(front ? s.normal : -s.normal, toLight);
    if (NdotL <= 0.0) { return 0.0; }
    const auto p = s.shadow.xyz / s.shadow.w;
    if (any(p.xy <= float2(0.0)) || any(p.xy >= float2(1.0)) || p.z > 1.0) { return 1.0; }
    // Flip both center and offsets for the top-left texture origin.
    const auto uv = float2(p.x, 1.0 - p.y);
    const auto z = p.z - 0.00055;
    // The mirror image is seen blurred in the floor: one filtered comparison serves it.
    if (scene.mirror[0].w > 0.5) { return mix(1.0, shadowMap.sample_compare(shadowSampler, uv, z, level(0)), shadowCoverage(p)); }
    // Rotated PCSS: 6-tap blocker search (center + 5 spiral) + 8-tap rotated Vogel PCF,
    // widening the penumbra linearly with ortho blocker distance so distant casters soften.
    const auto turn = 6.2831853 * interleavedGradient(s.position.xy, scene.mirror[2].w);
    const auto slope = clamp(sqrt(max(1.0 - NdotL * NdotL, 0.0)) / max(NdotL, 0.25), 0.0, 2.5);
    const auto selfBias = 0.00055 * slope;
    const auto searchTex = 26.0;
    auto blockerSum = 0.0;
    auto blockerCount = 0.0;
    const auto d0 = shadowMap.read(uint2(clamp(int2(uv * 1024.0), int2(0), int2(1023))));
    if (d0 < z) {
        blockerSum += d0;
        blockerCount += 1.0;
    }
    auto sDir = float2(cos(turn), sin(turn));
    for (int i = 0; i < 5; i++) {
        const auto frac = (float(i) + 0.5) * (1.0 / 5.0);
        const auto radTex = searchTex * (0.14 + 0.86 * frac);
        const auto suv = uv + sDir * (radTex * scene.shadowTexel);
        const auto texel = uint2(clamp(int2(suv * 1024.0), int2(0), int2(1023)));
        const auto d = shadowMap.read(texel);
        if (d < z - selfBias * radTex) {
            blockerSum += d;
            blockerCount += 1.0;
        }
        sDir = float2(sDir.x * -0.7373688 - sDir.y * 0.6754903, sDir.x * 0.6754903 + sDir.y * -0.7373688);
    }
    if (blockerCount < 0.5) { return 1.0; }
    const auto avgBlocker = blockerSum / blockerCount;
    const auto gap = max(z - avgBlocker, 0.0);
    const auto penumbra = clamp(1.3 + gap * mix(46.0, 130.0, smoothstep(0.052, 0.095, gap)), 1.3, 28.0);
    const auto r = scene.shadowTexel * penumbra;
    const auto zTap = z - min(penumbra * selfBias * 0.25, 0.006);
    auto pDir = float2(cos(turn + 1.0471976), sin(turn + 1.0471976));
    auto sum = 0.0;
    for (int i = 0; i < 8; i++) {
        const auto rad = sqrt((float(i) + 0.5) * (1.0 / 8.0)) * r;
        sum += shadowMap.sample_compare(shadowSampler, uv + pDir * rad, zTap, level(0));
        pDir = float2(pDir.x * -0.7373688 - pDir.y * 0.6754903, pDir.x * 0.6754903 + pDir.y * -0.7373688);
    }
    return mix(1.0, sum * (1.0 / 8.0), shadowCoverage(p));
}
