
// What a surface takes from TEX_SURFACE.
struct Relief {
    // What the relief adds to the object-space unit normal, before the material's slope scale.
    bend: vec3f,
    // The layer's tone, -1..1 with 0 leaving the surface as it is.
    tone: f32,
    // The share of the room's light a hollow leaves, and of the shadow map's light.
    cavity: f32,
    shadow: f32,
    // What the base colour is multiplied by, and the share of the clear coat that is left.
    tint: f32,
    gloss: f32,
}

// One reading of a layer: the stored normal's x along U and y along V, the height, and the
// tone, which the texture holds around 128.
fn readRelief(uv: vec2f, layer: f32, dx: vec2f, dy: vec2f) -> vec4f {
    let t = textureSampleGrad(surfaceTex, surfaceSampler, uv, u32(layer), dx, dy);
    return vec4f((t.xy * 255.0 - 128.0) * (1.0 / 127.0), t.z, t.w * (255.0 / 128.0) - 1.0);
}

// `v` as the projection along an object axis sees it: across the layer's U in x, along its V in
// y, and along the axis in z. A projection lays V, the way a layer's grain runs, level: along
// Z on the faces that look along X and along X on the others, as the boards of a chest, a lid
// or a shelf lie.
fn toAxis(v: vec3f, axis: i32) -> vec3f {
    return select(select(v.yxz, v.zxy, axis == 1), v.yzx, axis == 0);
}

// What a reading `t` along U and V of the projection along an object axis is in object space.
fn fromAxis(t: vec2f, axis: i32) -> vec3f {
    return select(select(vec3f(t.y, t.x, 0.0), vec3f(t.y, 0.0, t.x), axis == 1), vec3f(0.0, t.x, t.y), axis == 0);
}

// The mesh is the top of the height field. March from there to the first
// crossing, interpolating the signed gaps on either side. Explicit gradients
// keep all samples on the same mip even when neighbouring rays stop early.
fn traceHeight(uv: vec2f, ray: vec2f, layer: f32, dx: vec2f, dy: vec2f) -> vec2f {
    var gap = 1.0 - readRelief(uv, layer, dx, dy).z;
    if gap <= 0.0 { return uv; }
    for (var i = 1; i <= 6; i++) {
        let depth = f32(i) / 6.0;
        let nextGap = 1.0 - readRelief(uv + ray * depth, layer, dx, dy).z - depth;
        if nextGap <= 0.0 {
            let fraction = gap / (gap - nextGap);
            return uv + ray * ((f32(i - 1) + fraction) / 6.0);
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
fn triplanar(o: vec3f, n: vec3f, V: vec3f, dx: vec3f, dy: vec3f, lane: vec4f, fine: f32) -> Relief {
    let a = abs(n);
    let most = select(select(2, 1, a.y >= a.z), 0, a.x >= a.y && a.x >= a.z);
    let least = select(select(2, 1, a.y < a.z), 0, a.x < a.y && a.x < a.z);
    let between = 3 - most - least;
    let above = max(vec2f(toAxis(a, most).z, toAxis(a, between).z) - scene.relief.x, vec2f(0.0));
    let w = above / (above.x + above.y);
    let rep = lane.yz;
    let finer = rep * scene.relief.y;
    let p = toAxis(o, most).xy;
    let px = toAxis(dx, most).xy;
    let py = toAxis(dy, most).xy;
    var uv = p * rep;
    var fineUv = p * finer;
    // SURFACE_GRAIN (1) and SURFACE_LEATHER (5) have square tiles.
    // Only trace the dominant projection. Fade before the axis changes and
    // when the projected ray is subpixel at the actual render resolution.
    let depth = select(select(0.0, scene.specular[1].z, lane.x == 1.0), scene.specular[1].w, lane.x == 5.0) * lane.w;
    if depth > 0.0 {
        let facing = max(dot(V, n), 0.0);
        let tangent = toAxis(V - n * facing, most).xy;
        // Bound the distance between samples at grazing angles.
        let ray = -tangent * (depth * (w.x - w.y) / max(facing, 0.4));
        let footprint = max(length(px * rep), length(py * rep));
        let travel = length(ray) * scene.relief.z / max(footprint, 1e-7);
        if travel > 0.4 {
            uv = traceHeight(uv, ray * smoothstep(0.4, 1.5, travel), lane.x, px * rep, py * rep);
            fineUv = uv * scene.relief.y;
        }
    }
    let reading0 = readRelief(uv, lane.x, px * rep, py * rep);
    // Painted trim, fired clay and enamel use just the dominant
    // projection. Fade the slope at a change of axis.
    if fine == 0.0 {
        return Relief(fromAxis(reading0.xy * (w.x - w.y), most), reading0.w * (w.x - w.y), 1.0, 1.0, 1.0, 1.0);
    }
    var reading1 = vec4f(0.0);
    if w.y > 0.0 {
        reading1 = readRelief(toAxis(o, between).xy * rep, lane.x, toAxis(dx, between).xy * rep, toAxis(dy, between).xy * rep);
    }
    let reading2 = readRelief(fineUv, lane.x, px * finer, py * finer);
    let share = fine * (w.x - w.y);
    return Relief(
        fromAxis(reading0.xy * w.x + reading2.xy * share, most) + fromAxis(reading1.xy * w.y, between),
        reading0.w * w.x + reading1.w * w.y + reading2.w * (0.5 * share),
        1.0,
        1.0,
        1.0,
        1.0);
}
