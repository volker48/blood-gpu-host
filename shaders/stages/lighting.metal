
// Grounding where the floor meets what stands on it and the baseboard. The baked volume
// darkens the shelf bays and tray cubbies itself.
float floorAO(float3 w, float3 N) {
    const auto groundAO = (1.0 - smoothstep(0.0, 0.42, w.y)) * max(0.0, -N.y * 0.4 + 0.38) * 0.32;
    const auto baseboardAO = (1.0 - smoothstep(0.0, 0.50, w.y)) * (1.0 - smoothstep(0.0, 0.75, abs(w.z + 1.95))) * 0.24;
    return 1.0 - groundAO - baseboardAO;
}

// Analytical contact shadows beneath objects. Blood groups the
// occluders by the slab their base is in, so a fragment walks only those near its height.
float evalContactAO(float3 w, float3 N, constant SceneUniforms& scene) {
    if (scene.contactMeta.x == 0u || N.y < 0.25) { return 1.0; }
    // A base shades from 0.10 below itself to 0.55 above, which never spans three slabs.
    const auto slab = uint(clamp((w.y - 0.10 - scene.contactSlab.x) * scene.contactSlab.y, 0.0, 15.0));
    const auto range = scene.contactBins[slab >> 2u][slab & 3u];
    const auto end = range >> 8u;
    auto occ = 0.0;
    auto footprint = 0.0;
    for (auto i = range & 0xFFu; i < end; i++) {
        const auto c = scene.contactAO[i];
        const auto d = w.xz - c.xz;
        if (c.w < 0.0) {
            if ((shadeBoards || shadeSheen) && w.y <= 0.10 && dot(d, d) < 6.25) {
                // floor_contact stores the two half sizes together and sin(yaw)
                // in the tag. Measure the gap perpendicular to the closest edge.
                const auto width = floor(c.y / 2048.0);
                const auto halfSize = float2(width, c.y - 2048.0 * width) / 1024.0;
                const auto sn = c.w + 2.0;
                const auto cs = sqrt(1.0 - sn * sn);
                const auto q = abs(float2(cs * d.x - sn * d.y, sn * d.x + cs * d.y)) - halfSize;
                const auto gap = width == 0.0 ? length(d) - halfSize.y : length(max(q, float2(0.0)));
                const auto foot = 0.56 * (1.0 - smoothstep(0.018, 0.17, gap));
                const auto skirt = 0.44 * (1.0 - smoothstep(0.0, 0.56, gap));
                footprint = max(footprint, foot + skirt);
            }
            continue;
        }
        const auto dy = c.y - w.y;
        const auto r2 = dot(d, d) * c.w;
        if (dy < -0.10 || dy > 0.55 || r2 > 3.4) { continue; }
        const auto hFade = 1.0 - smoothstep(0.04, 0.55, max(dy, 0.0));
        // A tight dark foot that ends about the disc's rim, over a wide soft skirt. A round
        // base hides the tight part, and what stands on corners shows it along its sides.
        const auto falloff = 0.78 * (1.0 - smoothstep(0.32, 1.35, r2)) + 0.30 / (1.0 + 1.05 * r2 * r2);
        occ = max(occ, falloff * hFade);
    }
    const auto facing = smoothstep(0.25, 0.75, N.y);
    return 1.0 - max(min(0.78, occ * facing), min(0.94, footprint * facing));
}

// How a candle's light falls off with distance: d^-1.6, windowed to reach zero at 6.5.
// `d2` is the squared distance, below 42.25, and `invD` its inverse square root.
float candleAtten(float d2, float invD) {
    const auto q2 = d2 * (1.0 / 42.25);
    const auto win = 1.0 - q2 * q2;
    return (win * win) / max(pow(d2 * invD, 1.6), 0.01);
}

// Analytic occlusion for a light enclosed in a letter-tray cubby (open only at z = 0):
// `packX` and `packY` hold packed `[min, max]` bounds, or 0 for
// an open light. Blocks light across cubby dividers, top/bottom shelves and side panels
// while letting it spill softly out the open front.
float2 unpackCubbySpan(float packed) {
    const auto v = floor(packed - 0.5);
    const auto a = floor(v * (1.0 / 2048.0));
    const auto b = v - a * 2048.0;
    return float2(a, b) * (20.0 / 2047.0) - 8.0;
}

float cubbyVisibility(float3 p, float3 light, float packX, float packY) {
    if (packX < 0.5) { return 1.0; }
    const auto xr = unpackCubbySpan(packX);
    const auto yr = unpackCubbySpan(packY);
    if (p.z <= 0.0) {
        const auto out = max(max(xr.x - p.x, p.x - xr.y), max(yr.x - p.y, p.y - yr.y));
        return 1.0 - smoothstep(0.0, 0.03, out);
    }
    const auto t = clamp(-light.z / max(p.z - light.z, 1.0e-4), 0.0, 1.0);
    const auto ix = light.x + (p.x - light.x) * t;
    const auto iy = light.y + (p.y - light.y) * t;
    const auto out = max(max(xr.x - ix, ix - xr.y), max(yr.x - iy, iy - yr.y));
    return 1.0 - smoothstep(0.0, 0.08, out);
}

// How much of a picture light `toLight` away reaches `p`: none where one of the boxes the
// lights hang over stands in the way. A point inside a box is lit, because the boxes stand
// open toward their lights. The shade comes in over the first stretch of the way through a
// box, so that its edge is soft.
float pictureLightVisibility(float3 p, float3 toLight, constant SceneUniforms& scene) {
    const auto reach = length(toLight);
    const auto along = select(toLight, float3(1e-5), abs(toLight) < float3(1e-5));
    auto vis = 1.0;
    for (int i = 0; i < 2; i++) {
        const auto a = (scene.pictureBlockerMin[i].xyz - p) / along;
        const auto b = (scene.pictureBlockerMax[i].xyz - p) / along;
        const auto lo = min(a, b);
        const auto hi = max(a, b);
        const auto enter = max(lo.x, max(lo.y, lo.z));
        const auto leave = min(min(hi.x, min(hi.y, hi.z)), 1.0);
        const auto through = (leave - max(enter, 0.0)) * reach;
        vis *= enter <= 0.0 ? 1.0 : 1.0 - smoothstep(0.0, 1.6, through);
    }
    return vis;
}

// Jimenez et al. multi-bounce colored ambient occlusion.
float3 multiBounceAO(float ao, float3 albedo) {
    const auto a = 2.0404 * albedo - 0.3324;
    const auto b = -4.7951 * albedo + 0.6417;
    const auto c = 2.7552 * albedo + 0.6903;
    return max(float3(ao), ((ao * a + b) * ao + c) * ao);
}

// Geomerics non-negative L1 spherical-harmonic irradiance reconstruction.
float evalShChannel(float4 sh, float3 N) {
    const auto R0 = max(sh.x, 0.0);
    if (R0 <= 1e-5) { return 0.0; }
    const auto R1 = sh.yzw;
    const auto lenR1 = length(R1);
    const auto r = clamp(lenR1 / R0, 0.0, 1.0);
    const auto dir = (lenR1 > 1e-5) ? (R1 / max(lenR1, 1e-5)) : float3(0.0);
    const auto q = 0.5 * (1.0 + dot(dir, N));
    const auto p = 1.0 + 2.0 * r;
    const auto a = (1.0 - r) / (1.0 + r);
    return R0 * (a + (1.0 - a) * (p + 1.0) * pow(max(q, 0.0), p)) * 0.25;
}
