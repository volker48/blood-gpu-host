
// How the floorboard of row `board` that is number `run` along it lies on its layer: where
// along the layer it starts in x, and -1 in y for a board turned side for side and in z for
// one turned end for end, 1 otherwise. All three come from one hash of the board's numbers
// and scene.relief.w, so that no two boards side by side show the same grain and nothing in
// the layer lines up across the floor.
fn boardLie(board: f32, run: f32) -> vec3f {
    let start = hash3i(vec3i(i32(board), i32(scene.relief.w), i32(run)));
    return vec3f(start, select(1.0, -1.0, fract(start * 2.0) < 0.5), select(1.0, -1.0, fract(start * 4.0) < 0.5));
}

// Where the floorboard of row `board`, which lies as `lie` says, puts object-space (x, z) on
// its layer: U held inside one row, and V along it.
fn boardUv(xz: vec2f, board: f32, lie: vec3f) -> vec2f {
    let across = clamp((xz.x - scene.boards[0].x) * scene.boards[0].y - board, 0.0, 1.0);
    // Each board takes a different slice of the grain, shorter than one
    // repeat along its length so the same knot cannot recur on that board.
    let offset = (fract(13.0 * lie.x) - 0.5) * 0.22;
    return vec2f(0.5 + offset + (across - 0.5) * lie.y * 0.78, xz.y * scene.boards[1].z * lie.z * 0.78 + fract(21.0 * lie.x));
}

const boardTaper = 0.54;

// Signed distance in object space to the nearest joint of a positive frequency.
fn jointDistance(position: f32, frequency: f32) -> f32 {
    return (position - floor(position + 0.5)) / frequency;
}

// Clip both lips to the pixel. On a vertical mesh face the projected
// footprint can be a point. Crossed lips leave no opening at all.
fn grooveCoverage(u: f32, lips: vec2f, width: f32) -> f32 {
    if (width == 0.0) { return select(0.0, 1.0, u > lips.x && u < lips.y); }
    let extent = vec2f(0.5 * width);
    let clipped = clamp(lips - u, -extent, extent);
    return max(0.0, clipped.y - clipped.x) / width;
}

// The ray u + slide * d meets a groove floored at -deep. Each wall
// slopes in from its board's lip, projected at that board's elevation.
// Returns mouth coverage, signed wall coverage (+ on the positive side),
// occlusion depth and the fraction of the light visible past both lips.
fn grooveTrace(u: f32, slide: f32, sun: f32, span: f32, deep: f32, width: f32, heights: vec2f) -> vec4f {
    let taper = boardTaper;
    let soft = max(width, 1e-4) * 0.6;
    let rim = span + taper * deep;
    let lips = vec2f(-rim, rim) + (vec2f(-taper, taper) + slide) * heights;
    let mouth = grooveCoverage(u, lips, width);
    // The painted gap retains its cavity tint without a wall or a lip shadow.
    if (deep == 0.0 || mouth == 0.0) { return vec4f(mouth, 0.0, 1.0, 1.0); }
    // A wider slope within the same opening leaves a narrower flat bed.
    let slope = taper + min(0.40, 0.5 * span / deep);
    let speed = max(vec2f(slope - slide, slope + slide), vec2f(1e-4));
    let dist = vec2f(u - lips.x, lips.y - u);
    let depths = dist / speed - heights;
    let right = depths.y < depths.x;
    let toWall = min(depths.x, depths.y);
    let hit = min(toWall, deep);
    let side = select(-1.0, 1.0, right);
    let wall = smoothstep(-soft, soft, (deep - toWall) * select(speed.x, speed.y, right));
    // The light ray must leave between the two lips at their respective heights.
    let leave = vec2f(u + (slide + sun) * hit) + sun * heights;
    let clear = vec2f(rim) + taper * heights + vec2f(leave.x, -leave.y);
    let light = smoothstep(-soft, span * 0.38, min(clear.x, clear.y));
    // At grazing incidence the near lip hides the bottom. Its contact shadow
    // then falls across the visible foot of the opposite wall.
    let height = select(heights.x, heights.y, right);
    let visible = min(deep + height, (lips.y - lips.x) / select(speed.x, speed.y, right));
    let sunk = clamp((hit + height) / visible, 0.0, 1.0);
    return vec4f(mouth, side * wall, sunk, light);
}

// The floorboards at object-space `o`, a point of a board's face or of what a mesh shows
// under the gap between two, with unit object-space normal `n`, seen along the unit
// object-space direction `V` toward the eye: parallax occlusion mapping of the channels
// between the boards, side by side and end to end. A channel's shape is known, so the view
// ray is met with it exactly: it enters the plane of the faces, and inside a channel's mouth
// goes on down to the far wall or the bottom, which the near lip hides the rest of. `L` is
// the unit object-space direction to the light the shadow map shades, which the lip toward
// it keeps from the bottom and from the foot of a wall. A face is rounded over toward the
// channel. `dx` and `dy` are the change of `o` across a pixel, `slope` the material's slope
// scale, and `under` whether `o` lies on what the mesh shows under its boards, which is
// painted as dark as a channel's bottom.
fn boardRelief(o: vec3f, n: vec3f, V: vec3f, L: vec3f, dx: vec3f, dy: vec3f, slope: f32, under: bool) -> Relief {
    let layer = u32(scene.boards[3].w);
    let perUnit = vec2f(scene.boards[0].y, scene.boards[1].z) * 0.78;
    let du = dx.xz * perUnit;
    let dv = dy.xz * perUnit;
    // The level a reading of this footprint takes from a layer 256 texels across.
    let lod = 0.5 * log2(max(max(dot(du, du), dot(dv, dv)), 1e-12)) + 8.0;
    // Where the view ray enters the plane of the boards' faces.
    let sink = 1.0 / max(V.y, 0.02);
    let at = o.xz + V.xz * ((scene.boards[0].z - o.y) * sink);
    let across = (at.x - scene.boards[0].x) * scene.boards[0].y;
    let board = floor(across);
    let along = (at.y - scene.boards[2].x) * scene.boards[2].y - fract(board * scene.boards[2].z);
    let run = floor(along);
    let lie = boardLie(board, run);
    let span = scene.boards[3].x;
    let deep = scene.boards[1].x;
    // How far the entry lies from the middle of the nearest channel beside the board and
    // of the nearest at one of its ends, which a floor of endless boards has none of.
    let ux = jointDistance(across, scene.boards[0].y);
    var uz = 0.0;
    if (scene.boards[2].y > 0.0) { uz = jointDistance(along, scene.boards[2].y); }
    // Both channels meet the same corner of this plank. Project that
    // corner once, so the cut end reaches the edge even on a raised board.
    let footprint = abs(dx.xz) + abs(dy.xz);
    // Project the grain and both lips onto the same raised face. Sliding
    // the groove without its grain makes the surface swim during a turn.
    let variation = 0.44 * deep;
    let elevation = (lie.x - 0.5) * variation;
    let offset = V.xz * (sink * elevation);
    let t = textureSampleLevel(surfaceTex, surfaceSampler, boardUv(at + offset, board, lie), layer, lod);
    let corner = abs(vec2f(ux, uz) + offset) - (span + boardTaper * (deep + elevation));
    let ends = scene.boards[2].y > 0.0 && corner.y < corner.x && corner.x > 0.0;
    let u = select(ux, uz, ends);
    let stepToNext = select(1.0, -1.0, u >= 0.0);
    let adjacent = select(board + stepToNext, board, ends);
    let adjacentRun = floor((at.y - scene.boards[2].x) * scene.boards[2].y - fract(adjacent * scene.boards[2].z));
    let otherRun = select(adjacentRun, run + stepToNext, ends);
    let other = boardLie(adjacent, otherRun).x;
    let elevations = vec2f(elevation, (other - 0.5) * variation);
    let heights = select(elevations, elevations.yx, u >= 0.0);
    let slide = -select(V.x, V.z, ends) * sink;
    let sun = select(L.x, L.z, ends) / max(L.y, 0.05);
    let cut = grooveTrace(u, slide, sun, span, deep, select(footprint.x, footprint.y, ends), heights);
    // The end shadow covers the part of a shared pixel left by the side.
    // The continuous groove owns its wall, so only wood carries an end glint.
    let otherEdge = select(corner.y, corner.x, ends);
    let otherWidth = select(footprint.y, footprint.x, ends);
    let interval = vec2f(-2.0 * (span + boardTaper * deep), 0.0);
    let overlap = select(0.0, grooveCoverage(otherEdge, interval, otherWidth), scene.boards[2].y > 0.0);
    let join = select(overlap, 0.65 * (1.0 - smoothstep(0.0, 0.6 * scene.boards[1].y, corner.x)), ends);
    let g = vec4f(cut.x + (1.0 - cut.x) * overlap, cut.y * (1.0 - join), mix(cut.z, 1.0, join), cut.w);
    let wall = abs(g.y);
    let axis = select(vec3f(1.0, 0.0, 0.0), vec3f(0.0, 0.0, 1.0), ends);
    let inset = select(corner.x, corner.y, ends);
    let bevel = (1.0 - clamp(inset / scene.boards[1].y, 0.0, 1.0)) * (1.0 - join);
    let rounded = axis.xz * (stepToNext * bevel * scene.boards[3].y);
    // Grooves in the grain take less wax. The existing layer supplies
    // their height as well as their slope at the filtered footprint.
    let grain = (t.xy * 255.0 - 128.0) * lie.yz * (slope * 2.5 / 127.0);
    let face = vec3f(grain.x * scene.boards[1].w + rounded.x, 1.0, grain.y + rounded.y);
    let pores = clamp((0.42 - t.z) * (1.5 * slope), 0.0, 0.38);
    // The shoulder rounds up into the light. At a grazing angle the far
    // wall fills the opening and the near lip shadows more of it.
    let exposed = 1.0 - smoothstep(0.65, 2.0, abs(slide));
    let shoulder = 1.0 - smoothstep(0.32 + 0.17 * exposed, 0.75 + 0.15 * exposed, g.z);
    let pitch = boardTaper + 1.25 * shoulder;
    let inside = vec3f(0.0, mix(1.0, pitch, wall), 0.0) - axis * g.y;
    let normal = mix(face, inside, g.x);
    let raw = select(1.0, scene.boards[2].w, under);
    let bottom = g.x * (1.0 - wall);
    let sawn = mix(1.0 / scene.boards[2].w, 0.35 + 0.65 * shoulder, wall);
    let lip = 1.0 + bevel * scene.boards[3].y * (0.23 + 0.34 * stepToNext * dot(axis, L));
    let tint = raw * mix(lip, sawn, g.x);
    return Relief(
        (normalize(normal) - n) / max(slope, 1e-4),
        (t.w * (255.0 / 128.0) - 1.0) * (1.0 - bottom),
        1.0 - mix(0.55 * pores, scene.boards[3].z * g.z * (1.0 - shoulder), g.x),
        mix(1.0, g.w, g.x), tint, (1.0 - pores) * (1.0 - g.x) * (1.0 - 0.65 * bevel * scene.boards[3].y));
}
