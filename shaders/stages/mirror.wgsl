
// What the passes that draw the mirror image write to alpha for a fragment at world `p`:
// h / (h + scene.mirror[2].y) for its height h above the mirror plane.
fn mirrorHeight(p: vec3f) -> f32 {
    let h = max(p.y - scene.mirror[3].x, 0.0);
    return h / (h + scene.mirror[2].y);
}

// What the level floor at world `p`, `distance` from the eye, mirrors of the room: the image
// in T_REFLECT where the fragment itself lies on screen, since the image is drawn through the
// camera's mirror image. The image's alpha is h / (h + scene.mirror[2].y) for what stands h
// above the floor, and 1 where it holds nothing. What a ray meets further along is blurred
// more, by the polish's `alpha`, and moved further by the tilt of the shading normal `N`, so
// what stands on the floor mirrors sharply where it meets it. `pixel` turns the sample
// pattern. Returns the colour times its cover, and in alpha the cover: the share of the
// polish's reflection the image supplies, the rest being what the floor mirrored without it.
fn readMirror(p: vec3f, distance: f32, N: vec3f, alpha: f32, pixel: vec2f) -> vec4f {
    let clip = scene.mirrorViewProj * vec4f(p, 1.0);
    let uv = clip.xy / clip.w * vec2f(0.5, -0.5) + 0.5;
    // A mirrored ray that meets something d past the floor, seen from e before it, shows it
    // d / (e + d) of the way: h / (h + eye height) for a level floor.
    let scale = scene.mirror[2].y;
    let a = textureSampleLevel(mirrorTex, giSampler, uv, 0.0).a;
    let along = scale * a / (scale * a + (scene.cameraPos.y - scene.mirror[3].x) * (1.0 - a));
    let border = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
    let inside = smoothstep(0.0, scene.mirror[3].y, border);
    let most = scene.mirror[1].zw;
    // A tilt of the normal turns the mirrored ray twice as far.
    let tilt = (scene.mirrorViewProj[0].xy * N.x + scene.mirrorViewProj[2].xy * N.z) * vec2f(0.5, -0.5);
    let texel = 1.0 / vec2f(textureDimensions(mirrorTex));
    let radius = max(min(scene.mirror[1].xy * (alpha * along), most) * inside, texel * scene.mirror[3].z);
    // Keep even steep grain within the gloss footprint. Reflections.reach includes this drift.
    let drift = 0.25 * radius;
    let bent = clamp(tilt * (2.0 * scene.mirror[0].z * along * distance / clip.w), -drift, drift) * inside;
    let fadeFrom = scene.mirror[2].x / (scene.mirror[2].x + scale);
    let count = scene.mirror[2].z;
    let turn = 6.2831853 * interleavedGradient(pixel, scene.mirror[2].w);
    // A spiral of equal areas, each sample the golden angle on from the last.
    var dir = vec2f(cos(turn), sin(turn));
    var sum = vec4f(0.0);
    for (var i = 0.0; i < count; i += 1.0) {
        let t = textureSampleLevel(mirrorTex, giSampler, uv + bent + dir * (sqrt((i + 0.5) / count) * radius), 0.0);
        // What stands at fade_to has alpha 0.5.
        let cover = 1.0 - smoothstep(fadeFrom, 0.5, t.a);
        sum += vec4f(t.rgb * cover, cover);
        dir = vec2f(dir.x * -0.7373688 - dir.y * 0.6754903, dir.x * 0.6754903 + dir.y * -0.7373688);
    }
    // Compress bright details in the wax and lift the reflected midtones.
    // Measure the peak before the height fade so the response preserves
    // both the hue and the coverage of a silhouette.
    let image = sum * (scene.mirror[0].x / count);
    if (image.a == 0.0) { return image; }
    let peak = max(image.r, max(image.g, image.b)) / (image.a * mix(2.3, 0.22, scene.dark));
    let response = (1.0 + 1.87 * smoothstep(0.10, 0.26, peak)) / (1.0 + 2.10 * peak);
    return vec4f(image.rgb * mix(1.0, response, mix(0.30, 1.0, scene.dark)), image.a);
}
