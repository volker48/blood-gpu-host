
fragment float4 clear_fragment(Surface s [[stage_in]], bool front [[front_facing]],
                               constant SceneUniforms& scene [[buffer(2)]],
                               texture2d_array<float> surfaceTex [[texture(1)]],
                               sampler surfaceSampler [[sampler(1)]],
                               texture3d<float> bakedR [[texture(2)]],
                               texture3d<float> bakedG [[texture(3)]],
                               texture3d<float> bakedB [[texture(4)]],
                               texture3d<float> dynR [[texture(5)]],
                               texture3d<float> dynG [[texture(6)]],
                               texture3d<float> dynB [[texture(7)]],
                               sampler giSampler [[sampler(2)]],
                               texture2d<float> mirrorTex [[texture(8)]],
                                texturecube<float> environment [[texture(9)]],
                               const device Instance* instances [[buffer(1)]]) {
    const GiVolumes vol = { bakedR, bakedG, bakedB, dynR, dynG, dynB, giSampler };
    const SurfaceMaps maps = { surfaceTex, surfaceSampler, environment };
    const MirrorImage mirror = { mirrorTex, giSampler };
    return shade(s, front, true, 1.0, vol, maps, mirror, instances, scene);
}

fragment float4 flame_fragment(Surface s [[stage_in]], constant SceneUniforms& scene [[buffer(2)]]) {
    const auto t = scene.keyDir.w;
    const auto seed = s.shadow.y;
    const auto N = normalize(s.normal);
    const auto V = normalize(float3(scene.cameraPos) - s.world);
    const auto core = pow(clamp(abs(dot(N, V)), 0.0, 1.0), 0.75);
    // Vertical gradient along the teardrop flame (0 = wick base, 1 = flickering tip)
    const auto h = clamp(s.shadow.x * 2.2 - 1.1, 0.0, 1.0);
    const auto turb = 0.5 + 0.5 * sin(t * 14.5 + seed + h * 9.0) * cos(t * 9.3 - seed * 0.7);
    const auto flicker = 0.88 + 0.24 * turb;

    // Multi-zone blackbody fire palette: blue-white wick -> incandescent core -> amber -> deep orange tip
    const auto wickBlue = float3(0.45, 0.68, 1.40);
    const auto hotCore = float3(3.60, 2.95, 1.75);
    const auto midAmber = float3(2.85, 1.05, 0.14);
    const auto tipOrange = float3(1.65, 0.28, 0.02);

    auto fire = mix(hotCore, midAmber, smoothstep(0.15, 0.65, h));
    fire = mix(fire, tipOrange, smoothstep(0.55, 1.0, h));
    fire = mix(wickBlue, fire, smoothstep(0.0, 0.18, h));
    // Hotter white-gold center along view axis, richer orange around the silhouette
    fire = mix(midAmber * 0.85, fire, smoothstep(0.08, 0.75, core));
    fire *= flicker * (1.0 + 0.35 * scene.dark);
    // See-through surfaces blend the scene's alpha toward 1. A flame, which changes where it
    // stands, writes 2, and no see-through surface drawn over it brings that back to 1 or
    // under. In the mirror image it has a height like the rest.
    return float4(max(fire, float3(0.0)), scene.mirror[0].w > 0.5 ? mirrorHeight(s.world, scene) : 2.0);
}
