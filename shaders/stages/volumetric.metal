
// Henyey-Greenstein phase function: the share of light scattered, per steradian, through an
// angle whose cosine is `c`. `g` above 0 favours scattering onward.
float henyeyGreenstein(float c, float g) {
    const auto g2 = g * g;
    const auto spread = max(1.0 + g2 - 2.0 * g * c, 1.0e-4);
    return (1.0 - g2) / (12.5663706 * spread * sqrt(spread));
}

// The light a point light scatters toward the eye along the first `len` of the ray from
// `eye` along `dir`, in closed form: the integral of 1 / (d^2 + core^2) - 1 / (reach^2 + core^2)
// over the part of the ray within `reach` of the light, d being the distance to it. The
// second term lowers the falloff so that it reaches zero at `reach`.
float pointScatter(float3 eye, float3 dir, float len, float3 light, float core, float reach) {
    const auto toLight = light - eye;
    const auto mid = dot(toLight, dir);
    const auto off2 = max(dot(toLight, toLight) - mid * mid, 0.0);
    const auto reach2 = reach * reach;
    if (off2 >= reach2) { return 0.0; }
    const auto chord = sqrt(reach2 - off2);
    const auto start = max(mid - chord, 0.0);
    const auto stop = min(mid + chord, len);
    if (stop <= start) { return 0.0; }
    const auto core2 = core * core;
    const auto h = sqrt(off2 + core2);
    const auto integral = max((atan((stop - mid) / h) - atan((start - mid) / h)) / h - (stop - start) / (reach2 + core2), 0.0);
    // Smooth C3 radial rolloff removes the outer disc edge; foreground silhouettes, lamp
    // details and props right beside an emitter stay un-veiled while the wall behind keeps
    // the full soft halo.
    const auto edge = 1.0 - off2 / reach2;
    const auto closestY = eye.y + dir.y * min(mid, len);
    const auto below = mix(0.08, 1.0, smoothstep(light.y - 0.55, light.y - 0.05, closestY));
    const auto coreZone = (1.0 - smoothstep(core * 0.6, core * 1.6, sqrt(off2))) * 0.22;
    const auto behind = smoothstep(mid + 0.08, mid + 1.15, len);
    const auto front = max(behind, coreZone * smoothstep(mid - chord, mid - chord * 0.25, len));
    return integral * (edge * edge * edge) * below * front;
}

// The air a ray passes through over `len` of its way as it climbs evenly from height `low`
// to height `high`, in lengths of floor-level air: the integral of
// thin + (1 - thin) * exp(-falloff * y) along it.
float airColumn(float low, float high, float len, float falloff, float thin) {
    const auto rise = falloff * (high - low);
    // The mean of exp(-falloff * y) over the climb. A level ray's is the value at its height.
    const auto mean = abs(rise) < 1.0e-3 ? exp(-0.5 * falloff * (low + high))
                                         : (exp(-falloff * low) - exp(-falloff * high)) / rise;
    return len * (thin + (1.0 - thin) * mean);
}

// `span`, the start and end of a stretch of a ray, narrowed to where `at + rate * t` is
// below 0. An empty stretch ends at or before its start.
float2 clipBelow(float2 span, float at, float rate) {
    if (abs(rate) < 1.0e-7) { return at < 0.0 ? span : float2(span.x, span.x); }
    const auto t = -at / rate;
    return rate > 0.0 ? float2(span.x, min(span.y, t)) : float2(max(span.x, t), span.y);
}

// How much of the window beam is on its way to `p`: 1 inside the shaft the arched opening
// lets through, falling to 0 across its soft edge, less the shade of the box of furniture in
// its way. `at` is where the light that reaches `p` came through the wall, from the middle of
// the sill, `travelled` how far it has come since, `soft` half the soft edge's width there
// and `fromLight` one over each part of the direction toward the light.
// v[12]: w = half the opening's width.
// v[13]: x = height of the arch's spring above the sill.
// v[14], v[15]: xyz = corners of the box that shades the shaft.
float windowBeam(float3 p, float2 at, float travelled, float soft, float3 fromLight, constant PostParams& post) {
    const auto outside = max(length(float2(at.x, max(at.y - post.v[13].x, 0.0))) - post.v[12].w, -at.y);
    auto lit = 1.0 - smoothstep(-soft, soft, outside);
    const auto lo = (post.v[14].xyz - p) * fromLight;
    const auto hi = (post.v[15].xyz - p) * fromLight;
    const auto first = min(lo, hi);
    const auto last = max(lo, hi);
    const auto enter = max(max(first.x, max(first.y, first.z)), 0.0);
    const auto leave = min(min(last.x, min(last.y, last.z)), travelled);
    lit *= 1.0 - smoothstep(0.0, 2.0 * soft, leave - enter);
    return lit;
}

// What the opening's glazing bars leave of the light that came through the wall at `at`: one
// bar upright through the middle and two across. A bar's shadow spreads over the soft edge's
// half-width `soft` and thins by as much.
// v[13]: z = half a glazing bar's thickness, 0 for no bars, w = the bars' spacing.
float windowBars(float2 at, float soft, constant PostParams& post) {
    if (post.v[13].z <= 0.0) { return 1.0; }
    const auto spacing = post.v[13].w;
    const auto across = at.y - spacing * clamp(floor(at.y / spacing + 0.5), 1.0, 2.0);
    const auto bar = min(abs(at.x), abs(across));
    const auto reach = post.v[13].z + soft;
    return 1.0 - (post.v[13].z / reach) * (1.0 - smoothstep(0.0, reach, bar));
}

// PostProgram.Volumetric: the light the room's air scatters toward the eye in front of each
// surface, at half the scene's size, and how much of the surface's own light the air lets
// through. Pixel (i, j) stands for the block of scene pixels around (2i + 1, 2j + 1) and takes
// the view depth of scene pixel (2i, 2j) from source 0, which the upsample relies on. Haze
// lies in a box and thins with height, which a ray's fog and the unshadowed light of the key
// and the moon in it follow in closed form, as the candles' glow does. Samples are taken only
// for what varies along a ray: v[3].x across the stretch of haze the shadow map covers, for
// the light it removes, and v[14].w across the stretch inside the window's shaft, whose dust
// is as thick at every height. Each run of samples starts a per-pixel fraction of a step in.
// The shaft's dust hangs thickest in a sheet down its middle, and it is where a ray crosses
// that sheet that the glazing bars shade the shaft and its dust is thicker or thinner: seen
// through the whole depth of the shaft neither would show.
// Writes linear HDR light in rgb, the floor's sheen where the shaft lands on it included,
// and in alpha what the scene behind is multiplied by: the transmittance, raised where the
// shaft lands by the light it brings there.
// v[0]: x = how much the shaft adds to the light of the floor it lands on, as a share of
//       what the floor shows without it, y = the share of the beam's radiance that floor
//       sends back whatever its colour, zw = the scene's size, in pixels.
// v[1], v[2]: the camera's ray frame, gpu_host.view_ray_frame.
// v[3]: x = shadow samples per ray, y = which per-pixel offset pattern, z = Henyey-Greenstein
//       anisotropy, w = how much noise varies the shaft's density.
// v[4]: x = light scattered per unit distance at the floor, as a share of the light
//       arriving, y = share of the light behind removed per unit distance at the floor,
//       z, w = how the air thins: its density at height h is w + (1 - w) * exp(-z * h).
// v[5]: rgb = radiance arriving from every side, w = the noise's cycles per unit.
// v[6]: xyz = the noise's displacement, w = what candle radiance is multiplied by.
// v[7], v[8]: xyz = corners of the box of haze, whose foot is the floor, w = the candle
//       glow's core radius and reach.
// v[9]: x, z = what the key's and the moon's radiance are multiplied by, y, w = how much of
//       each the shadow map removes where it shades.
// v[10]: rgb = radiance of the window beam, w = distance over which the shaft fades to 1/e.
// v[11]: xyz = unit direction toward the beam's light, w = growth of its soft edge per unit
//        travelled.
// v[12]: xyz = the middle of the opening's sill.
// v[13]: y = half the soft edge's width at the opening.
// v[14]: w = shaft samples per ray.
// v[15]: w = distance along the light ray for dust to reach full density past the frame,
//        above 0.
// The rest of v[12]-v[15] is windowBeam's and windowBars'.
fragment float4 volumetric_fragment(PostOut in [[stage_in]],
                                    texture2d<float> sceneZ [[texture(0)]],
                                    depth2d<float> shadowMap [[texture(4)]],
                                    sampler shadowSampler [[sampler(2)]],
                                    constant PostParams& post [[buffer(0)]],
                                    constant SceneUniforms& scene [[buffer(2)]]) {
    const auto sceneSize = post.v[0].zw;
    const auto cell = uint2(in.position.xy);
    const auto depth = sceneZ.read(min(cell * 2u, uint2(sceneSize) - 1u)).r;
    const auto uv = (float2(cell) * 2.0 + 1.0) / sceneSize;
    const auto ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    const auto across = post.v[1].xyz;
    const auto upward = post.v[2].xyz;
    const auto along = normalize(cross(upward, across)) + (ndc.x + post.v[1].w) * across + (ndc.y + post.v[2].w) * upward;
    const auto stretch = length(along);
    const auto dir = along / stretch;
    const auto surface = depth * stretch;
    const auto eye = float3(scene.cameraPos);

    auto light = float3(0.0);
    const auto candles = min(scene.candleCount, 6u);
    for (auto i = 0u; i < candles; i++) {
        const auto lp = scene.candlePos[i].xyz;
        const auto closestT = clamp(dot(lp - eye, dir), 0.0, surface);
        const auto cvis = cubbyVisibility(eye + dir * closestT, lp, scene.candlePos[i].w, scene.candleColor[i].w);
        if (cvis <= 0.0) { continue; }
        const auto scatter = pointScatter(eye, dir, surface, lp, post.v[7].w, post.v[8].w);
        if (scatter <= 0.0) { continue; }
        // Rear shelf edges are at z = -1.66. Light scattered in front of
        // their tops has a shorter path than the halo against the wall.
        const auto hit = eye + dir * surface;
        const auto board = 0.7 + 3.2 * clamp(floor((hit.y + 0.9) / 3.2), 0.0, 2.0);
        const auto onShelf = smoothstep(-1.94, -1.66, hit.z) * (1.0 - smoothstep(0.01, 0.27, abs(hit.y - board)));
        // Keep the cool lamp and the enclosed tray lights at full reach.
        const auto warm = smoothstep(1.8, 3.0, scene.candleColor[i].r / max(scene.candleColor[i].b, 0.001));
        const auto openAir = mix(0.42, 1.0, smoothstep(1.75, 2.95, surface - closestT));
        const auto foreground = 1.0 - 0.28 * smoothstep(1.75, 3.2, lp.z);
        const auto glow = mix(1.0, (1.0 - 0.51 * onShelf) * openAir * foreground, warm * (1.0 - scene.moonDir.w));
        light += scene.candleColor[i].rgb * (scatter * cvis * glow);
    }
    light *= post.v[6].w;
    // Gently compress overlapping candle/lamp glow cores so clustered emitters do not veil
    // adjacent props in one orange sheet while single-emitter outer falloff stays intact.
    const auto pointLum = dot(light, float3(0.2126, 0.7152, 0.0722));
    light /= 1.0 + 0.75 * pointLum;

    // The stretch of the ray inside the box of haze and in front of the surface.
    const auto step3 = select(dir, float3(1.0e-6), abs(dir) < float3(1.0e-6));
    const auto lo = (post.v[7].xyz - eye) / step3;
    const auto hi = (post.v[8].xyz - eye) / step3;
    const auto first = min(lo, hi);
    const auto last = max(lo, hi);
    const auto enter = max(max(first.x, max(first.y, first.z)), 0.0);
    const auto leave = min(min(last.x, min(last.y, last.z)), surface);
    const auto g = post.v[3].z;
    const auto dither = interleavedGradient(in.position.xy, post.v[3].y);
    auto through = 1.0;
    // What a unit of floor-level air along the ray scatters of the light arriving, dimmed as
    // the ray's haze dims on average what lies within it.
    auto share = post.v[4].x;
    if (leave > enter) {
        const auto falloff = post.v[4].z;
        const auto thin = post.v[4].w;
        const auto column = airColumn(eye.y + dir.y * enter, eye.y + dir.y * leave, leave - enter, falloff, thin);
        const auto fade = post.v[4].y * column;
        through = exp(-fade);
        share *= fade < 1.0e-4 ? 1.0 : (1.0 - through) / fade;
        const auto key = scene.keyColor.rgb * (post.v[9].x * henyeyGreenstein(dot(dir, scene.keyDir.xyz), g));
        const auto moon = scene.moonColor.rgb * (post.v[9].z * henyeyGreenstein(dot(dir, scene.moonDir.xyz), g));
        // Scattering from every side has no direction to favour.
        const auto ambient = post.v[5].rgb * 0.0795774715;
        light += (ambient + key + moon) * (share * column);

        const auto removed = key * post.v[9].y + moon * post.v[9].w;
        if (scene.hasShadow != 0u && any(removed > float3(0.0))) {
            // The shadow matrix is affine, so a ray's shadow coordinates are a line.
            const auto shadowEye = (scene.shadowMatrix * float4(eye, 1.0)).xyz;
            const auto shadowDir = (scene.shadowMatrix * float4(dir, 0.0)).xyz;
            auto span = float2(enter, leave);
            span = clipBelow(span, -shadowEye.x, -shadowDir.x);
            span = clipBelow(span, shadowEye.x - 1.0, shadowDir.x);
            span = clipBelow(span, -shadowEye.y, -shadowDir.y);
            span = clipBelow(span, shadowEye.y - 1.0, shadowDir.y);
            span = clipBelow(span, shadowEye.z - 1.0, shadowDir.z);
            if (span.y > span.x) {
                const auto steps = int(post.v[3].x);
                const auto pace = (span.y - span.x) / float(steps);
                auto t = span.x + dither * pace;
                auto shaded = 0.0;
                for (int i = 0; i < steps; i++) {
                    const auto s = shadowEye + shadowDir * t;
                    const auto lit = shadowMap.sample_compare(shadowSampler, float2(s.x, 1.0 - s.y), s.z, level(0));
                    shaded += shadowCoverage(s) * (1.0 - lit) * (thin + (1.0 - thin) * exp(-falloff * (eye.y + dir.y * t)));
                    t += pace;
                }
                // Too few samples can find more shade than the ray has haze.
                light = max(light - removed * (share * shaded * pace), float3(0.0));
            }
        }
    }

    if (any(post.v[10].rgb > float3(0.0))) {
        const auto toLight = post.v[11].xyz;
        const auto fromLight = 1.0 / toLight;
        // Along the ray these all change evenly, so the shaft's outer bounds clip it.
        const auto travelEye = (post.v[12].z - eye.z) * fromLight.z;
        const auto travelDir = -dir.z * fromLight.z;
        const auto atEye = eye.xy + toLight.xy * travelEye - post.v[12].xy;
        const auto atDir = dir.xy + toLight.xy * travelDir;
        const auto softEye = post.v[13].y + post.v[11].w * travelEye;
        const auto softDir = post.v[11].w * travelDir;
        const auto halfWidth = post.v[12].w;
        auto span = float2(0.0, surface);
        span = clipBelow(span, -travelEye, -travelDir);
        span = clipBelow(span, atEye.x - halfWidth - softEye, atDir.x - softDir);
        span = clipBelow(span, -atEye.x - halfWidth - softEye, -atDir.x - softDir);
        span = clipBelow(span, -atEye.y - softEye, -atDir.y - softDir);
        span = clipBelow(span, atEye.y - post.v[13].x - halfWidth - softEye, atDir.y - softDir);
        if (span.y > span.x) {
            const auto steps = int(post.v[14].w);
            const auto pace = (span.y - span.x) / float(steps);
            auto t = span.x + fract(dither + 0.618034) * pace;
            auto shaft = 0.0;
            for (int i = 0; i < steps; i++) {
                const auto travelled = travelEye + travelDir * t;
                // Only the frame itself is clear of dust. Masking the entire
                // ray by its endpoint would cut the shaft off at the sill.
                shaft += windowBeam(eye + dir * t, atEye + atDir * t, travelled, softEye + softDir * t, fromLight, post)
                       * smoothstep(0.0, post.v[15].w, travelled) * exp(-travelled / post.v[10].w);
                t += pace;
            }
            // The sheet is the one the opening's diagonal sweeps along the light's way, the
            // diagonal that crosses every bar and turns the sheet toward the room. A ray that
            // leaves the shaft or meets a surface short of the sheet is judged there instead.
            const auto facing = normalize(cross(toLight, float3(toLight.x < 0.0 ? 0.70710678 : -0.70710678, 0.70710678, 0.0)));
            const auto axis = post.v[12].xyz + float3(0.0, 0.5 * (post.v[13].x + halfWidth), 0.0);
            const auto closing = dot(dir, facing);
            const auto crossing = clamp(abs(closing) > 1.0e-5 ? dot(axis - eye, facing) / closing : span.x, span.x, span.y);
            const auto atSheet = atEye + atDir * crossing;
            const auto bars = windowBars(atSheet, softEye + softDir * crossing, post);
            // Dust lies in streaks along the light's way, and clumps drift through them.
            const auto streaks = valueNoise3(float3(atSheet * (6.0 * post.v[5].w), (travelEye + travelDir * crossing) * post.v[5].w) + post.v[6].xyz);
            const auto clumps = valueNoise3((eye + dir * crossing) * (2.0 * post.v[5].w) + 3.0 * post.v[6].xyz);
            const auto dust = 1.0 + post.v[3].w * (streaks + clumps - 1.0);
            const auto endAt = atEye + atDir * surface;
            const auto shaftLight = post.v[10].rgb * (henyeyGreenstein(dot(dir, toLight), g) * share * dust * bars * shaft * pace);
            // The window lights free air above the chests. Down among the cases
            // only the short stretch in front of their faces catches sunlight.
            const auto landing = eye + dir * surface;
            const auto low = (1.0 - scene.dark) * (1.0 - smoothstep(1.9, 4.6, landing.y));
            const auto inCases = (1.0 - smoothstep(-0.85, 0.12, landing.z))
                               * (1.0 - smoothstep(4.65, 4.95, abs(landing.x))) * smoothstep(1.5, 1.9, landing.y);
            const auto clearAir = mix(1.0 - 0.41 * low, 1.0 - 0.50 * inCases, scene.moonDir.w);
            light += shaftLight * clearAir;
            // A ray the shaft's bounds did not cut short ends on a surface inside them.
            // Horizontal floor and rug surfaces receive a soft arched window
            // pool of light (multiplicative by their own colour, shadowed by chests, never
            // washing vertical chest fronts to milky grey).
            if (scene.moonDir.w < 0.5 && post.v[0].x > 0.0 && span.y >= surface && landing.y < post.v[7].y + 0.06) {
                const auto upCell = uint2(cell.x, cell.y > 0u ? cell.y - 1u : 0u);
                const auto upDepth = sceneZ.read(min(upCell * 2u, uint2(sceneSize) - 1u)).r;
                const auto upUv = (float2(upCell) * 2.0 + 1.0) / sceneSize;
                const auto upNdc = float2(upUv.x * 2.0 - 1.0, 1.0 - upUv.y * 2.0);
                const auto upAlong = normalize(cross(upward, across)) + (upNdc.x + post.v[1].w) * across + (upNdc.y + post.v[2].w) * upward;
                const auto upY = eye.y + upAlong.y * upDepth;
                const auto flatFloor = 1.0 - smoothstep(0.006, 0.014, abs(upY - landing.y));
                const auto landed = windowBeam(landing, endAt, travelEye + travelDir * surface, 0.28, fromLight, post)
                                  * windowBars(endAt, 0.16, post)
                                  * (1.0 - smoothstep(0.03, 0.06, landing.y - post.v[7].y))
                                  * flatFloor;
                const auto poolGain = post.v[0].x * mix(1.15, 0.42, scene.dark);
                through *= 1.0 + poolGain * landed;
                // Reflect the cool part of the beam without raising the
                // red of the boards or adding a white wash to the rug.
                const auto cool = max(post.v[10].rgb - post.v[10].rrr, float3(0.0));
                light += (post.v[10].rgb * post.v[0].y + 0.0019 * cool) * landed;
            }
        }
    }
    // Project the off-screen window on the exposed plaster beside the left
    // case. Keep the print, the case and its recessed slats out of the pool.
    if (scene.moonDir.w > 0.5 && post.v[0].x > 0.0) {
        const auto landing = eye + dir * surface;
        if (landing.z < -0.9 && landing.x < -4.8) {
            const auto wy = landing.y - 5.7;
            const auto wx = landing.x + 6.95 + (wy - 2.0) * 0.24;
            const auto arch = max(length(float2(wx, max(wy - 2.85, 0.0))) - 1.84, -wy);
            const auto patchShape = 1.0 - smoothstep(-0.23, 0.27, arch);
            const auto bar = min(abs(wx), min(abs(wy - 1.4), abs(wy - 2.85)));
            const auto bars = 0.10 + 0.90 * smoothstep(0.025, 0.17, bar);
            auto sunVis = 1.0;
            if (scene.hasShadow != 0u) {
                const auto sp = (scene.shadowMatrix * float4(landing + float3(0.0, 0.0, 0.06), 1.0)).xyz;
                if (all(sp.xy > float2(0.0)) && all(sp.xy < float2(1.0)) && sp.z <= 1.0) {
                    sunVis = shadowMap.sample_compare(shadowSampler, float2(sp.x, 1.0 - sp.y), sp.z - 0.001, level(0));
                    sunVis = mix(1.0, sunVis, shadowCoverage(sp) * scene.keyColor.w);
                }
            }
            const auto sunlit = patchShape * bars * sunVis * (1.0 - smoothstep(-5.1, -4.8, landing.x));
            through *= 1.0 + 2.6 * post.v[0].x * sunlit;
        }
    }
    // Warm volumetric gallery spotlight cones above the letter-tray room's picture lights at
    // night, shaped cleanly above and in front of the trays so recessed cubby blacks stay deep.
    if (scene.pictureColor.w > 0.5) {
        const auto coneAim = normalize(float3(0.0, -0.84, -0.54));
        for (int p = 0; p < 2; p++) {
            const auto lamp = scene.picturePos[p].xyz + float3(0.0, 1.0, 0.1);
            // A narrow luminous lip on the front rail, cut off by anything
            // the camera sees in front of it. The case is open toward +Z.
            const auto lip = scene.picturePos[p].xyz + float3(0.0, 0.14, -2.34);
            const auto lipT = (lip.z - eye.z) / step3.z;
            const auto uvLip = abs(eye.xy + dir.xy * lipT - lip.xy);
            const auto rim = length(float2(max(uvLip.x - 0.65, 0.0), uvLip.y));
            const auto source = 0.32 * (1.0 - smoothstep(0.012, 0.048, rim))
                              + 0.032 * (1.0 - smoothstep(0.0, 0.23, rim));
            light += scene.pictureColor.rgb * (source * smoothstep(0.0, 0.05, surface - lipT));
            const auto pLo = (lamp - float3(3.4, 7.5, 3.2) - eye) / step3;
            const auto pHi = (lamp + float3(3.4, 0.3, 0.6) - eye) / step3;
            const auto pFirst = min(pLo, pHi);
            const auto pLast = max(pLo, pHi);
            const auto cEnter = max(max(pFirst.x, max(pFirst.y, pFirst.z)), 0.0);
            const auto cLeave = min(min(pLast.x, min(pLast.y, pLast.z)), surface);
            if (cLeave > cEnter) {
                const auto cSteps = 6;
                const auto cPace = (cLeave - cEnter) / float(cSteps);
                auto ct = cEnter + fract(dither + 0.381966 * float(p + 1)) * cPace;
                auto coneSum = 0.0;
                for (int i = 0; i < cSteps; i++) {
                    const auto q = eye + dir * ct;
                    const auto delta = q - lamp;
                    const auto d2 = dot(delta, delta);
                    const auto dist = sqrt(max(d2, 1.0e-4));
                    const auto aim = dot(delta / dist, coneAim);
                    const auto cone = smoothstep(0.76, 0.96, aim);
                    const auto atten = exp(-dist * 0.38) / (1.0 + 0.14 * d2);
                    const auto lowFade = smoothstep(3.8, 8.2, q.y);
                    const auto frontAir = max(smoothstep(-0.15, 0.40, q.z), smoothstep(9.0, 9.7, q.y));
                    coneSum += cone * atten * lowFade * frontAir * smoothstep(0.20, 0.95, dist);
                    ct += cPace;
                }
                const auto midQ = eye + dir * (0.5 * (cEnter + cLeave));
                const auto dust = 1.0 + post.v[3].w * (valueNoise3(midQ * (1.8 * post.v[5].w) + post.v[6].xyz) - 0.5);
                light += scene.pictureColor.rgb * (coneSum * cPace * dust * post.v[4].x * 1.64);
            }
        }
    }
    return float4(light, through);
}
