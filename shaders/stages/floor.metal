
float hash3i(int3 p);

// How the floorboard of row `board` that is number `run` along it lies on its layer: where
// along the layer it starts in x, and -1 in y for a board turned side for side and in z for
// one turned end for end, 1 otherwise. All three come from one hash of the board's numbers
// and scene.relief.w, so that no two boards side by side show the same grain and nothing in
// the layer lines up across the floor.
float3 boardLie(float board, float run, constant SceneUniforms& scene) {
    const auto start = hash3i(int3(int(board), int(scene.relief.w), int(run)));
    return float3(start, fract(start * 2.0) < 0.5 ? -1.0 : 1.0, fract(start * 4.0) < 0.5 ? -1.0 : 1.0);
}

// Where the floorboard of row `board`, which lies as `lie` says, puts object-space (x, z) on
// its layer: U held inside one row, and V along it.
float2 boardUv(float2 xz, float board, float3 lie, constant SceneUniforms& scene) {
    const auto across = clamp((xz.x - scene.boards[0].x) * scene.boards[0].y - board, 0.0, 1.0);
    // Each board takes a different slice of the grain, shorter than one
    // repeat along its length so the same knot cannot recur on that board.
    const auto offset = (fract(13.0 * lie.x) - 0.5) * 0.22;
    return float2(0.5 + offset + (across - 0.5) * lie.y * 0.78, xz.y * scene.boards[1].z * lie.z * 0.78 + fract(21.0 * lie.x));
}

constant float boardTaper = 0.54;

// Signed distance in object space to the nearest joint of a positive frequency.
float jointDistance(float position, float frequency) {
    return (position - floor(position + 0.5)) / frequency;
}

// Clip both lips to the pixel. On a vertical mesh face the projected
// footprint can be a point. Crossed lips leave no opening at all.
float grooveCoverage(float u, float2 lips, float width) {
    if (width == 0.0) { return u > lips.x && u < lips.y ? 1.0 : 0.0; }
    const auto extent = float2(0.5 * width);
    const auto clipped = clamp(lips - u, -extent, extent);
    return max(0.0, clipped.y - clipped.x) / width;
}

// The ray u + slide * d meets a groove floored at -deep. Each wall
// slopes in from its board's lip, projected at that board's elevation.
// Returns mouth coverage, signed wall coverage (+ on the positive side),
// occlusion depth and the fraction of the light visible past both lips.
float4 grooveTrace(float u, float slide, float sun, float span, float deep, float width, float2 heights) {
    const auto taper = boardTaper;
    const auto soft = max(width, 1e-4) * 0.6;
    const auto rim = span + taper * deep;
    const auto lips = float2(-rim, rim) + (float2(-taper, taper) + slide) * heights;
    const auto mouth = grooveCoverage(u, lips, width);
    // The painted gap retains its cavity tint without a wall or a lip shadow.
    if (deep == 0.0 || mouth == 0.0) { return float4(mouth, 0.0, 1.0, 1.0); }
    // A wider slope within the same opening leaves a narrower flat bed.
    const auto slope = taper + min(0.40, 0.5 * span / deep);
    const auto speed = max(float2(slope - slide, slope + slide), float2(1e-4));
    const auto dist = float2(u - lips.x, lips.y - u);
    const auto depths = dist / speed - heights;
    const auto right = depths.y < depths.x;
    const auto toWall = min(depths.x, depths.y);
    const auto hit = min(toWall, deep);
    const auto side = select(-1.0, 1.0, right);
    const auto wall = smoothstep(-soft, soft, (deep - toWall) * select(speed.x, speed.y, right));
    // The light ray must leave between the two lips at their respective heights.
    const auto leave = float2(u + (slide + sun) * hit) + sun * heights;
    const auto clear = float2(rim) + taper * heights + float2(leave.x, -leave.y);
    const auto light = smoothstep(-soft, span * 0.38, min(clear.x, clear.y));
    // At grazing incidence the near lip hides the bottom. Its contact shadow
    // then falls across the visible foot of the opposite wall.
    const auto height = select(heights.x, heights.y, right);
    const auto visible = min(deep + height, (lips.y - lips.x) / select(speed.x, speed.y, right));
    const auto sunk = clamp((hit + height) / visible, 0.0, 1.0);
    return float4(mouth, side * wall, sunk, light);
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
Relief boardRelief(SurfaceMaps maps, float3 o, float3 n, float3 V, float3 L, float3 dx, float3 dy, float slope,
                   bool under, constant SceneUniforms& scene) {
    const auto layer = uint(scene.boards[3].w);
    const auto perUnit = float2(scene.boards[0].y, scene.boards[1].z) * 0.78;
    const auto du = dx.xz * perUnit;
    const auto dv = dy.xz * perUnit;
    // The level a reading of this footprint takes from a layer 256 texels across.
    const auto lod = 0.5 * log2(max(max(dot(du, du), dot(dv, dv)), 1e-12)) + 8.0;
    // Where the view ray enters the plane of the boards' faces.
    const auto sink = 1.0 / max(V.y, 0.02);
    const auto at = o.xz + V.xz * ((scene.boards[0].z - o.y) * sink);
    const auto across = (at.x - scene.boards[0].x) * scene.boards[0].y;
    const auto board = floor(across);
    const auto along = (at.y - scene.boards[2].x) * scene.boards[2].y - fract(board * scene.boards[2].z);
    const auto run = floor(along);
    const auto lie = boardLie(board, run, scene);
    const auto span = scene.boards[3].x;
    const auto deep = scene.boards[1].x;
    // How far the entry lies from the middle of the nearest channel beside the board and
    // of the nearest at one of its ends, which a floor of endless boards has none of.
    const auto ux = jointDistance(across, scene.boards[0].y);
    float uz = 0.0;
    if (scene.boards[2].y > 0.0) { uz = jointDistance(along, scene.boards[2].y); }
    // Both channels meet the same corner of this plank. Project that
    // corner once, so the cut end reaches the edge even on a raised board.
    const auto footprint = abs(dx.xz) + abs(dy.xz);
    // Project the grain and both lips onto the same raised face. Sliding
    // the groove without its grain makes the surface swim during a turn.
    const auto variation = 0.44 * deep;
    const auto elevation = (lie.x - 0.5) * variation;
    const auto offset = V.xz * (sink * elevation);
    const auto t = maps.layers.sample(maps.repeating, boardUv(at + offset, board, lie, scene), layer, level(lod));
    const auto corner = abs(float2(ux, uz) + offset) - (span + boardTaper * (deep + elevation));
    const auto ends = scene.boards[2].y > 0.0 && corner.y < corner.x && corner.x > 0.0;
    const auto u = select(ux, uz, ends);
    const auto stepToNext = select(1.0, -1.0, u >= 0.0);
    const auto adjacent = select(board + stepToNext, board, ends);
    const auto adjacentRun = floor((at.y - scene.boards[2].x) * scene.boards[2].y - fract(adjacent * scene.boards[2].z));
    const auto otherRun = select(adjacentRun, run + stepToNext, ends);
    const auto other = boardLie(adjacent, otherRun, scene).x;
    const auto elevations = float2(elevation, (other - 0.5) * variation);
    const auto heights = select(elevations, elevations.yx, u >= 0.0);
    const auto slide = -select(V.x, V.z, ends) * sink;
    const auto sun = select(L.x, L.z, ends) / max(L.y, 0.05);
    const auto cut = grooveTrace(u, slide, sun, span, deep, select(footprint.x, footprint.y, ends), heights);
    // The end shadow covers the part of a shared pixel left by the side.
    // The continuous groove owns its wall, so only wood carries an end glint.
    const auto otherEdge = select(corner.y, corner.x, ends);
    const auto otherWidth = select(footprint.y, footprint.x, ends);
    const auto interval = float2(-2.0 * (span + boardTaper * deep), 0.0);
    const auto overlap = select(0.0, grooveCoverage(otherEdge, interval, otherWidth), scene.boards[2].y > 0.0);
    const auto join = select(overlap, 0.65 * (1.0 - smoothstep(0.0, 0.6 * scene.boards[1].y, corner.x)), ends);
    const auto g = float4(cut.x + (1.0 - cut.x) * overlap, cut.y * (1.0 - join), mix(cut.z, 1.0, join), cut.w);
    const auto wall = abs(g.y);
    const auto axis = select(float3(1.0, 0.0, 0.0), float3(0.0, 0.0, 1.0), ends);
    const auto inset = select(corner.x, corner.y, ends);
    const auto bevel = (1.0 - clamp(inset / scene.boards[1].y, 0.0, 1.0)) * (1.0 - join);
    const auto rounded = axis.xz * (stepToNext * bevel * scene.boards[3].y);
    // Grooves in the grain take less wax. The existing layer supplies
    // their height as well as their slope at the filtered footprint.
    const auto grain = (t.xy * 255.0 - 128.0) * lie.yz * (slope * 2.5 / 127.0);
    const auto face = float3(grain.x * scene.boards[1].w + rounded.x, 1.0, grain.y + rounded.y);
    const auto pores = clamp((0.42 - t.z) * (1.5 * slope), 0.0, 0.38);
    // The shoulder rounds up into the light. At a grazing angle the far
    // wall fills the opening and the near lip shadows more of it.
    const auto exposed = 1.0 - smoothstep(0.65, 2.0, abs(slide));
    const auto shoulder = 1.0 - smoothstep(0.32 + 0.17 * exposed, 0.75 + 0.15 * exposed, g.z);
    const auto pitch = boardTaper + 1.25 * shoulder;
    const auto inside = float3(0.0, mix(1.0, pitch, wall), 0.0) - axis * g.y;
    const auto normal = mix(face, inside, g.x);
    const auto raw = select(1.0, scene.boards[2].w, under);
    const auto bottom = g.x * (1.0 - wall);
    const auto sawn = mix(1.0 / scene.boards[2].w, 0.35 + 0.65 * shoulder, wall);
    const auto lip = 1.0 + bevel * scene.boards[3].y * (0.23 + 0.34 * stepToNext * dot(axis, L));
    const auto tint = raw * mix(lip, sawn, g.x);
    Relief r;
    r.bend = (normalize(normal) - n) / max(slope, 1e-4);
    r.tone = (t.w * (255.0 / 128.0) - 1.0) * (1.0 - bottom);
    r.cavity = 1.0 - mix(0.55 * pores, scene.boards[3].z * g.z * (1.0 - shoulder), g.x);
    r.shadow = mix(1.0, g.w, g.x);
    r.tint = tint;
    r.gloss = (1.0 - pores) * (1.0 - g.x) * (1.0 - 0.65 * bevel * scene.boards[3].y);
    return r;
}
