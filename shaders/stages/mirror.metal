
float interleavedGradient(float2 pixel, float frame);

// What the passes that draw the mirror image write to alpha for a fragment at world `p`:
// h / (h + scene.mirror[2].y) for its height h above the mirror plane.
float mirrorHeight(float3 p, constant SceneUniforms& scene) {
    const auto h = max(p.y - scene.mirror[3].x, 0.0);
    return h / (h + scene.mirror[2].y);
}

// T_REFLECT, the room's mirror image, and a clamping linear sampler.
struct MirrorImage {
    texture2d<float> image;
    sampler linear;
};

// What the level floor at world `p`, `distance` from the eye, mirrors of the room: the image
// in T_REFLECT where the fragment itself lies on screen, since the image is drawn through the
// camera's mirror image. The image's alpha is h / (h + scene.mirror[2].y) for what stands h
// above the floor, and 1 where it holds nothing. What a ray meets further along is blurred
// more, by the polish's `alpha`, and moved further by the tilt of the shading normal `N`, so
// what stands on the floor mirrors sharply where it meets it. `pixel` turns the sample
// pattern. Returns the colour times its cover, and in alpha the cover: the share of the
// polish's reflection the image supplies, the rest being what the floor mirrored without it.
float4 readMirror(MirrorImage mirror, float3 p, float distance, float3 N, float alpha, float2 pixel,
                  constant SceneUniforms& scene) {
    const auto clip = scene.mirrorViewProj * float4(p, 1.0);
    const auto uv = clip.xy / clip.w * float2(0.5, -0.5) + 0.5;
    // A mirrored ray that meets something d past the floor, seen from e before it, shows it
    // d / (e + d) of the way: h / (h + eye height) for a level floor.
    const auto scale = scene.mirror[2].y;
    const auto a = mirror.image.sample(mirror.linear, uv, level(0.0)).a;
    const auto along = scale * a / (scale * a + (scene.cameraPos[1] - scene.mirror[3].x) * (1.0 - a));
    const auto border = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
    const auto inside = smoothstep(0.0, scene.mirror[3].y, border);
    const auto most = scene.mirror[1].zw;
    // A tilt of the normal turns the mirrored ray twice as far.
    const auto tilt = (scene.mirrorViewProj[0].xy * N.x + scene.mirrorViewProj[2].xy * N.z) * float2(0.5, -0.5);
    const auto texel = 1.0 / float2(mirror.image.get_width(), mirror.image.get_height());
    const auto radius = max(min(scene.mirror[1].xy * (alpha * along), most) * inside, texel * scene.mirror[3].z);
    // Keep even steep grain within the gloss footprint. Reflections.reach includes this drift.
    const auto drift = 0.25 * radius;
    const auto bent = clamp(tilt * (2.0 * scene.mirror[0].z * along * distance / clip.w), -drift, drift) * inside;
    const auto fadeFrom = scene.mirror[2].x / (scene.mirror[2].x + scale);
    const auto count = scene.mirror[2].z;
    const auto turn = 6.2831853 * interleavedGradient(pixel, scene.mirror[2].w);
    // A spiral of equal areas, each sample the golden angle on from the last.
    auto dir = float2(cos(turn), sin(turn));
    auto sum = float4(0.0);
    for (auto i = 0.0; i < count; i += 1.0) {
        const auto t = mirror.image.sample(mirror.linear, uv + bent + dir * (sqrt((i + 0.5) / count) * radius), level(0.0));
        // What stands at fade_to has alpha 0.5.
        const auto cover = 1.0 - smoothstep(fadeFrom, 0.5, t.a);
        sum += float4(t.rgb * cover, cover);
        dir = float2(dir.x * -0.7373688 - dir.y * 0.6754903, dir.x * 0.6754903 + dir.y * -0.7373688);
    }
    // Compress bright details in the wax and lift the reflected midtones.
    // Measure the peak before the height fade so the response preserves
    // both the hue and the coverage of a silhouette.
    const auto image = sum * (scene.mirror[0].x / count);
    if (image.a == 0.0) { return image; }
    const auto peak = max(image.r, max(image.g, image.b)) / (image.a * mix(2.3, 0.22, scene.dark));
    const auto response = (1.0 + 1.87 * smoothstep(0.10, 0.26, peak)) / (1.0 + 2.10 * peak);
    return float4(image.rgb * mix(1.0, response, mix(0.30, 1.0, scene.dark)), image.a);
}
