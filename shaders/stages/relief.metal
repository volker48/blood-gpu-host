
// What a surface takes from TEX_SURFACE.
struct Relief {
    // What the relief adds to the object-space unit normal, before the material's slope scale.
    float3 bend;
    // The layer's tone, -1..1 with 0 leaving the surface as it is.
    float tone;
    // The share of the room's light a hollow leaves, and of the shadow map's light.
    float cavity;
    float shadow;
    // What the base colour is multiplied by, and the share of the clear coat that is left.
    float tint;
    float gloss;
};

// One reading of a layer: the stored normal's x along U and y along V, the height, and the
// tone, which the texture holds around 128.
float4 readRelief(SurfaceMaps maps, float2 uv, float layer, float2 dx, float2 dy) {
    const auto t = maps.layers.sample(maps.repeating, uv, uint(layer), gradient2d(dx, dy));
    return float4((t.xy * 255.0 - 128.0) * (1.0 / 127.0), t.z, t.w * (255.0 / 128.0) - 1.0);
}

// `v` as the projection along an object axis sees it: across the layer's U in x, along its V in
// y, and along the axis in z. A projection lays V, the way a layer's grain runs, level: along
// Z on the faces that look along X and along X on the others, as the boards of a chest, a lid
// or a shelf lie.
float3 toAxis(float3 v, int axis) {
    return axis == 0 ? v.yzx : (axis == 1 ? v.zxy : v.yxz);
}

// What a reading `t` along U and V of the projection along an object axis is in object space.
float3 fromAxis(float2 t, int axis) {
    return axis == 0 ? float3(0.0, t.x, t.y) : (axis == 1 ? float3(t.y, 0.0, t.x) : float3(t.y, t.x, 0.0));
}

// The mesh is the top of the height field. March from there to the first
// crossing, interpolating the signed gaps on either side. Explicit gradients
// keep all samples on the same mip even when neighbouring rays stop early.
float2 traceHeight(SurfaceMaps maps, float2 uv, float2 ray, float layer, float2 dx, float2 dy) {
    auto gap = 1.0 - readRelief(maps, uv, layer, dx, dy).z;
    if (gap <= 0.0) { return uv; }
    for (int i = 1; i <= 6; i++) {
        const auto depth = float(i) / 6.0;
        const auto nextGap = 1.0 - readRelief(maps, uv + ray * depth, layer, dx, dy).z - depth;
        if (nextGap <= 0.0) {
            const auto fraction = gap / (gap - nextGap);
            return uv + ray * ((float(i - 1) + fraction) / 6.0);
        }
        gap = nextGap;
    }
    return uv + ray;
}

// The relief of a layer projected along the object's axes onto a surface at object-space `o`
// with unit normal `n`. `dx` and `dy` are the change of `o` across a pixel. An axis weighs in
// by how far the normal's share along it passes scene.relief.x, which at most two axes do, so
// the two the surface faces most are read. `lane` is the material's relief lane and `fine` the
// strength of its second, finer reading, which is taken from the projection the surface faces
// most and fades out toward where another takes over.
Relief triplanar(SurfaceMaps maps, float3 o, float3 n, float3 V, float3 dx, float3 dy, float4 lane, float fine,
                 constant SceneUniforms& scene) {
    const auto a = abs(n);
    const auto most = (a.x >= a.y && a.x >= a.z) ? 0 : (a.y >= a.z ? 1 : 2);
    const auto least = (a.x < a.y && a.x < a.z) ? 0 : (a.y < a.z ? 1 : 2);
    const auto next = 3 - most - least;
    const auto above = max(float2(toAxis(a, most).z, toAxis(a, next).z) - scene.relief.x, 0.0);
    const auto w = above / (above.x + above.y);
    const auto rep = lane.yz;
    const auto finer = rep * scene.relief.y;
    const auto p = toAxis(o, most).xy;
    const auto px = toAxis(dx, most).xy;
    const auto py = toAxis(dy, most).xy;
    auto uv = p * rep;
    auto fineUv = p * finer;
    // SURFACE_GRAIN (1) and SURFACE_LEATHER (5) have square tiles.
    // Only trace the dominant projection. Fade before the axis changes and
    // when the projected ray is subpixel at the actual render resolution.
    const auto depth = (lane.x == 1.0 ? scene.specular[1].z : (lane.x == 5.0 ? scene.specular[1].w : 0.0)) * lane.w;
    if (depth > 0.0) {
        const auto facing = max(dot(V, n), 0.0);
        const auto tangent = toAxis(V - n * facing, most).xy;
        // Bound the distance between samples at grazing angles.
        const auto ray = -tangent * (depth * (w.x - w.y) / max(facing, 0.4));
        const auto footprint = max(length(px * rep), length(py * rep));
        const auto travel = length(ray) * scene.relief.z / max(footprint, 1e-7);
        if (travel > 0.4) {
            uv = traceHeight(maps, uv, ray * smoothstep(0.4, 1.5, travel), lane.x, px * rep, py * rep);
            fineUv = uv * scene.relief.y;
        }
    }
    const auto first = readRelief(maps, uv, lane.x, px * rep, py * rep);
    // Painted trim, fired clay and enamel use just the dominant
    // projection. Fade the slope at a change of axis.
    if (fine == 0.0) {
        return Relief{fromAxis(first.xy * (w.x - w.y), most), first.w * (w.x - w.y), 1.0, 1.0, 1.0, 1.0};
    }
    auto second = float4(0.0);
    if (w.y > 0.0) {
        second = readRelief(maps, toAxis(o, next).xy * rep, lane.x, toAxis(dx, next).xy * rep, toAxis(dy, next).xy * rep);
    }
    const auto third = readRelief(maps, fineUv, lane.x, px * finer, py * finer);
    const auto share = fine * (w.x - w.y);
    Relief r;
    r.bend = fromAxis(first.xy * w.x + third.xy * share, most) + fromAxis(second.xy * w.y, next);
    r.tone = first.w * w.x + second.w * w.y + third.w * (0.5 * share);
    r.cavity = 1.0;
    r.shadow = 1.0;
    r.tint = 1.0;
    r.gloss = 1.0;
    return r;
}
