
// Grounding where the floor meets what stands on it and the baseboard. The baked volume
// darkens the shelf bays and tray cubbies itself.
fn floorAO(w: vec3f, N: vec3f) -> f32 {
    let groundAO = (1.0 - smoothstep(0.0, 0.42, w.y)) * max(0.0, -N.y * 0.4 + 0.38) * 0.32;
    let baseboardAO = (1.0 - smoothstep(0.0, 0.50, w.y)) * (1.0 - smoothstep(0.0, 0.75, abs(w.z + 1.95))) * 0.24;
    return 1.0 - groundAO - baseboardAO;
}

// Analytical contact shadows beneath objects. Blood groups the
// occluders by the slab their base is in, so a fragment walks only those near its height.
fn evalContactAO(w: vec3f, N: vec3f) -> f32 {
    if scene.contactMeta.x == 0u || N.y < 0.25 { return 1.0; }
    // A base shades from 0.10 below itself to 0.55 above, which never spans three slabs.
    let slab = u32(clamp((w.y - 0.10 - scene.contactSlab.x) * scene.contactSlab.y, 0.0, 15.0));
    let range = scene.contactBins[slab >> 2u][slab & 3u];
    let end = range >> 8u;
    var occ = 0.0;
    var footprint = 0.0;
    for (var i = range & 0xFFu; i < end; i++) {
        let c = scene.contactAO[i];
        let d = w.xz - c.xz;
        if c.w < 0.0 {
            if (shadeBoards || shadeSheen) && w.y <= 0.10 && dot(d, d) < 6.25 {
                // floor_contact stores the two half sizes together and sin(yaw)
                // in the tag. Measure the gap perpendicular to the closest edge.
                let width = floor(c.y / 2048.0);
                let halfSize = vec2f(width, c.y - 2048.0 * width) / 1024.0;
                let sn = c.w + 2.0;
                let cs = sqrt(1.0 - sn * sn);
                let q = abs(vec2f(cs * d.x - sn * d.y, sn * d.x + cs * d.y)) - halfSize;
                let gap = select(length(max(q, vec2f(0.0))), length(d) - halfSize.y, width == 0.0);
                let foot = 0.56 * (1.0 - smoothstep(0.018, 0.17, gap));
                let skirt = 0.44 * (1.0 - smoothstep(0.0, 0.56, gap));
                footprint = max(footprint, foot + skirt);
            }
            continue;
        }
        let dy = c.y - w.y;
        let r2 = dot(d, d) * c.w;
        if dy < -0.10 || dy > 0.55 || r2 > 3.4 { continue; }
        let hFade = 1.0 - smoothstep(0.04, 0.55, max(dy, 0.0));
        // A tight dark foot that ends about the disc's rim, over a wide soft skirt. A round
        // base hides the tight part, and what stands on corners shows it along its sides.
        let falloff = 0.78 * (1.0 - smoothstep(0.32, 1.35, r2)) + 0.30 / (1.0 + 1.05 * r2 * r2);
        occ = max(occ, falloff * hFade);
    }
    let facing = smoothstep(0.25, 0.75, N.y);
    return 1.0 - max(min(0.78, occ * facing), min(0.94, footprint * facing));
}

// How much of a picture light `toLight` away reaches `p`: none where one of the boxes the
// lights hang over stands in the way. A point inside a box is lit, because the boxes stand
// open toward their lights. The shade comes in over the first stretch of the way through a
// box, so that its edge is soft.
fn pictureLightVisibility(p: vec3f, toLight: vec3f) -> f32 {
    let reach = length(toLight);
    let along = select(toLight, vec3f(1e-5), abs(toLight) < vec3f(1e-5));
    var vis = 1.0;
    for (var i = 0; i < 2; i++) {
        let a = (scene.pictureBlockerMin[i].xyz - p) / along;
        let b = (scene.pictureBlockerMax[i].xyz - p) / along;
        let lo = min(a, b);
        let hi = max(a, b);
        let enter = max(lo.x, max(lo.y, lo.z));
        let leave = min(min(hi.x, min(hi.y, hi.z)), 1.0);
        let through = (leave - max(enter, 0.0)) * reach;
        vis *= select(1.0 - smoothstep(0.0, 1.6, through), 1.0, enter <= 0.0);
    }
    return vis;
}

// Jimenez et al. multi-bounce colored ambient occlusion.
fn multiBounceAO(ao: f32, albedo: vec3f) -> vec3f {
    let a = 2.0404 * albedo - 0.3324;
    let b = -4.7951 * albedo + 0.6417;
    let c = 2.7552 * albedo + 0.6903;
    return max(vec3f(ao), ((ao * a + b) * ao + c) * ao);
}

// Geomerics non-negative L1 spherical-harmonic irradiance reconstruction.
fn evalShChannel(sh: vec4f, N: vec3f) -> f32 {
    let R0 = max(sh.x, 0.0);
    if R0 <= 1e-5 { return 0.0; }
    let R1 = sh.yzw;
    let lenR1 = length(R1);
    let r = clamp(lenR1 / R0, 0.0, 1.0);
    let dir = select(vec3f(0.0), R1 / max(lenR1, 1e-5), lenR1 > 1e-5);
    let q = 0.5 * (1.0 + dot(dir, N));
    let p = 1.0 + 2.0 * r;
    let a = (1.0 - r) / (1.0 + r);
    return R0 * (a + (1.0 - a) * (p + 1.0) * pow(max(q, 0.0), p)) * 0.25;
}

// How a candle's light falls off with distance: d^-1.6, windowed to reach zero at 6.5.
// `d2` is the squared distance, below 42.25, and `invD` its inverse square root.
fn candleAtten(d2: f32, invD: f32) -> f32 {
    let q2 = d2 * (1.0 / 42.25);
    let win = 1.0 - q2 * q2;
    return (win * win) / max(pow(d2 * invD, 1.6), 0.01);
}

// Analytic occlusion for a light enclosed in a letter-tray cubby (open only at z = 0):
// `packX` and `packY` hold packed `[min, max]` bounds, or 0 for
// an open light. Blocks light across cubby dividers, top/bottom shelves and side panels
// while letting it spill softly out the open front.
fn unpackCubbySpan(packed: f32) -> vec2f {
    let v = floor(packed - 0.5);
    let a = floor(v * (1.0 / 2048.0));
    let b = v - a * 2048.0;
    return vec2f(a, b) * (20.0 / 2047.0) - 8.0;
}

fn cubbyVisibility(p: vec3f, light: vec3f, packX: f32, packY: f32) -> f32 {
    if packX < 0.5 { return 1.0; }
    let xr = unpackCubbySpan(packX);
    let yr = unpackCubbySpan(packY);
    if p.z <= 0.0 {
        let outside = max(max(xr.x - p.x, p.x - xr.y), max(yr.x - p.y, p.y - yr.y));
        return 1.0 - smoothstep(0.0, 0.03, outside);
    }
    let t = clamp(-light.z / max(p.z - light.z, 1.0e-4), 0.0, 1.0);
    let ix = light.x + (p.x - light.x) * t;
    let iy = light.y + (p.y - light.y) * t;
    let outside = max(max(xr.x - ix, ix - xr.y), max(yr.x - iy, iy - yr.y));
    return 1.0 - smoothstep(0.0, 0.08, outside);
}
