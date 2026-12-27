
// The volumetric march `volume` brought up to scene pixel `pixel`: rgb is the light the air
// in front of the pixel scatters and a the share of the scene that comes through it. The
// pixel weighs the four low-resolution samples by distance and depth. On a silhouette,
// sample depths within 'tolerance' of the near layer count in full. A softer transition
// than a hard depth reject avoids switching the entire halo on and off with jitter.
fn airOver(volume: texture_2d<f32>, pixel: vec2i, volumeSize: vec2f, sceneSize: vec2f, tolerance: f32) -> vec4f {
    let volumeLast = vec2i(volumeSize) - 1;
    let sceneLast = vec2i(sceneSize) - 1;
    let depth = textureLoad(postTex1, pixel, 0).r;
    let within = depth * tolerance;
    // Sample i lies at scene pixel 2i + 1, so this pixel's centre lies here among them.
    let at = (vec2f(pixel) - 0.5) * 0.5;
    let base = vec2i(floor(at));
    let part = at - vec2f(base);
    let lower = clamp(base, vec2i(0), volumeLast);
    let upper = clamp(base + 1, vec2i(0), volumeLast);
    let marched = vec4f(textureLoad(postTex1, min(lower * 2, sceneLast), 0).r,
                        textureLoad(postTex1, min(vec2i(upper.x, lower.y) * 2, sceneLast), 0).r,
                        textureLoad(postTex1, min(vec2i(lower.x, upper.y) * 2, sceneLast), 0).r,
                        textureLoad(postTex1, min(upper * 2, sceneLast), 0).r);
    let apart = abs(marched - depth);
    // Four samples that all count in full weigh as the sampler's own filter weighs them.
    if all(apart <= vec4f(within)) {
        return textureSampleLevel(volume, postSampler, (at + 0.5) / volumeSize, 0.0);
    }
    // A jittered silhouette alternates between a close foreground and a
    // distant halo. Give the nearer layer priority across that footprint.
    let nearestDepth = min(min(marched.x, marched.y), min(marched.z, marched.w));
    let gaps = abs(marched - min(depth, nearestDepth));
    // Retain part of a distant halo at a thin silhouette. At shallow
    // steps between nearby surfaces keep their lighting separate.
    let farDepth = max(max(marched.x, marched.y), max(marched.z, marched.w));
    let halo = 0.40 * smoothstep(2.0 * within, 4.0 * within, farDepth - nearestDepth);
    let fit = 1.0 - (1.0 - halo) * smoothstep(vec4f(within), vec4f(2.0 * within), gaps);
    let w = fit * vec4f((1.0 - part.x) * (1.0 - part.y), part.x * (1.0 - part.y), (1.0 - part.x) * part.y, part.x * part.y);
    let sum = textureLoad(volume, lower, 0) * w.x + textureLoad(volume, vec2i(upper.x, lower.y), 0) * w.y
            + textureLoad(volume, vec2i(lower.x, upper.y), 0) * w.z + textureLoad(volume, upper, 0) * w.w;
    // A subpixel silhouette can miss all four half-size depth samples.
    // Do not normalise a trace of background glow into a full halo there.
    let total = w.x + w.y + w.z + w.w;
    let missing = smoothstep(within, 2.0 * within, nearestDepth - depth) * 0.7;
    return (sum + vec4f(0.0, 0.0, 0.0, missing)) / (total + missing);
}

// PostProgram.VolumetricApply: source 0, the volumetric march, brought up to the scene's
// size with source 1, the scene's view depth, and drawn over the scene with
// POST_BLEND_OVER. A frame that resolves temporally lays the air over the scene in
// PostProgram.TaaResolve instead.
// v[0]: xy = source 0's size, zw = the scene's size, in pixels.
// v[1]: x = the relative depth difference up to which a sample counts in full.
@fragment fn volumetric_apply_fragment(in: PostOut) -> @location(0) vec4f {
    return airOver(postTex0, vec2i(in.pos.xy), post.v[0].xy, post.v[0].zw, post.v[1].x);
}
