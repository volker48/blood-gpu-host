
// The volumetric march `volume` brought up to scene pixel `pixel`: rgb is the light the air
// in front of the pixel scatters and a the share of the scene that comes through it. The
// pixel weighs the four low-resolution samples by distance and depth. On a silhouette,
// sample depths within 'tolerance' of the near layer count in full. A softer transition
// than a hard depth reject avoids switching the entire halo on and off with jitter.
float4 airOver(texture2d<float> volume, texture2d<float> sceneZ, sampler lin, int2 pixel,
               float2 volumeSize, float2 sceneSize, float tolerance) {
    const auto volumeLast = int2(volumeSize) - 1;
    const auto sceneLast = int2(sceneSize) - 1;
    const auto depth = sceneZ.read(uint2(pixel)).r;
    const auto within = depth * tolerance;
    // Sample i lies at scene pixel 2i + 1, so this pixel's centre lies here among them.
    const auto at = (float2(pixel) - 0.5) * 0.5;
    const auto base = int2(floor(at));
    const auto part = at - float2(base);
    const auto lower = clamp(base, int2(0), volumeLast);
    const auto upper = clamp(base + 1, int2(0), volumeLast);
    const auto marched = float4(sceneZ.read(uint2(min(lower * 2, sceneLast))).r,
                                sceneZ.read(uint2(min(int2(upper.x, lower.y) * 2, sceneLast))).r,
                                sceneZ.read(uint2(min(int2(lower.x, upper.y) * 2, sceneLast))).r,
                                sceneZ.read(uint2(min(upper * 2, sceneLast))).r);
    const auto apart = abs(marched - depth);
    // Four samples that all count in full weigh as the sampler's own filter weighs them.
    if (all(apart <= float4(within))) {
        return volume.sample(lin, (at + 0.5) / volumeSize, level(0));
    }
    // A jittered silhouette alternates between a close foreground and a
    // distant halo. Give the nearer layer priority across that footprint.
    const auto nearestDepth = min(min(marched.x, marched.y), min(marched.z, marched.w));
    const auto gaps = abs(marched - min(depth, nearestDepth));
    // Retain part of a distant halo at a thin silhouette. At shallow
    // steps between nearby surfaces keep their lighting separate.
    const auto farDepth = max(max(marched.x, marched.y), max(marched.z, marched.w));
    const auto halo = 0.40 * smoothstep(2.0 * within, 4.0 * within, farDepth - nearestDepth);
    const auto fit = 1.0 - (1.0 - halo) * smoothstep(float4(within), float4(2.0 * within), gaps);
    const auto w = fit * float4((1.0 - part.x) * (1.0 - part.y), part.x * (1.0 - part.y), (1.0 - part.x) * part.y, part.x * part.y);
    const auto sum = volume.read(uint2(lower)) * w.x + volume.read(uint2(upper.x, lower.y)) * w.y
                   + volume.read(uint2(lower.x, upper.y)) * w.z + volume.read(uint2(upper)) * w.w;
    // A subpixel silhouette can miss all four half-size depth samples.
    // Do not normalise a trace of background glow into a full halo there.
    const auto total = w.x + w.y + w.z + w.w;
    const auto missing = smoothstep(within, 2.0 * within, nearestDepth - depth) * 0.7;
    return (sum + float4(0.0, 0.0, 0.0, missing)) / (total + missing);
}

// PostProgram.VolumetricApply: source 0, the volumetric march, brought up to the scene's
// size with source 1, the scene's view depth, and drawn over the scene with
// POST_BLEND_OVER. A frame that resolves temporally lays the air over the scene in
// PostProgram.TaaResolve instead.
// v[0]: xy = source 0's size, zw = the scene's size, in pixels.
// v[1]: x = the relative depth difference up to which a sample counts in full.
fragment float4 volumetric_apply_fragment(PostOut in [[stage_in]],
                                          texture2d<float> volume [[texture(0)]],
                                          texture2d<float> sceneZ [[texture(1)]],
                                          sampler lin [[sampler(0)]],
                                          constant PostParams& post [[buffer(0)]]) {
    return airOver(volume, sceneZ, lin, int2(in.position.xy), post.v[0].xy, post.v[0].zw, post.v[1].x);
}
