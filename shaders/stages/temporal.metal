
// Colour as the temporal resolve accumulates it: YCoCg, whose axes bound a neighbourhood
// more tightly than RGB's, compressed by its luma so that one very bright sample cannot
// outweigh the rest of a pixel's history.
float3 taaEncode(float3 rgb) {
    const auto ycocg = float3(dot(rgb, float3(0.25, 0.5, 0.25)), dot(rgb, float3(0.5, 0.0, -0.5)),
                              dot(rgb, float3(-0.25, 0.5, -0.25)));
    return ycocg / (1.0 + ycocg.x);
}

float3 taaDecode(float3 c) {
    const auto ycocg = c / max(1.0 - c.x, 1.0 / 4096.0);
    return float3(ycocg.x + ycocg.y - ycocg.z, ycocg.x + ycocg.z, ycocg.x - ycocg.y - ycocg.z);
}

// Bicubic of `tex` at `uv` from five bilinear taps: the nine of the separable form less the
// corners, whose weights are small. `lobe` is how deep the cubic's negative lobes are, 0.5
// for Catmull-Rom. Bilinear history resampling blurs a little more every frame the view
// moves, Catmull-Rom much less, and a deeper lobe gives back what is left of it.
float4 sampleCubic(texture2d<float> tex, sampler lin, float2 uv, float2 size, float lobe) {
    const auto at = uv * size;
    const auto centre = floor(at - 0.5) + 0.5;
    const auto f = at - centre;
    const auto w0 = -lobe * f * (1.0 - f) * (1.0 - f);
    const auto w1 = 1.0 + f * f * (lobe - 3.0 + (2.0 - lobe) * f);
    const auto w3 = -lobe * f * f * (1.0 - f);
    const auto w2 = 1.0 - w0 - w1 - w3;
    const auto w12 = w1 + w2;
    const auto t0 = (centre - 1.0) / size;
    const auto t3 = (centre + 2.0) / size;
    const auto t12 = (centre + w2 / w12) / size;
    const auto sum = tex.sample(lin, float2(t12.x, t0.y), level(0.0)) * (w12.x * w0.y) +
                     tex.sample(lin, float2(t0.x, t12.y), level(0.0)) * (w0.x * w12.y) +
                     tex.sample(lin, t12, level(0.0)) * (w12.x * w12.y) +
                     tex.sample(lin, float2(t3.x, t12.y), level(0.0)) * (w3.x * w12.y) +
                     tex.sample(lin, float2(t12.x, t3.y), level(0.0)) * (w12.x * w3.y);
    const auto weight = w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y;
    return sum / weight;
}

// PostProgram.TaaResolve: accumulates source 0, the scene drawn with this frame's
// sub-pixel jitter, onto source 2, the history of the frames before, at the size of the
// destination. Source 0's alpha is how much of each pixel see-through surfaces cover, more
// than 1 where a flame is, or less than 0 where a mote is, by its cover. Source 1 is the
// scene's view depth. Source 3, when the frame has one, is the volumetric march, laid over
// the scene as it is read. Writes linear HDR colour with the nearest view depth around the
// pixel in alpha, negated where a flame or a mote is near, which the next frame reads as
// history.
// v[0]: xy = scene size in pixels, zw = destination size in pixels.
// v[1]: xy = where each scene pixel was sampled, as an offset from its centre in scene
//       pixels, z = 1 when the history holds the frame before this one, w = the share of
//       a pixel a new frame supplies where nothing moves.
// v[2]: x, y = half the width of the box history is clipped to, in standard deviations
//       of the neighbourhood, at rest and where the view moved a pixel or more or the
//       history is of a surface at another depth, z = how much
//       nearer than the reprojected surface, as a share of its depth, history must be to
//       be discarded as something that hid it, w = how fast a sample's weight falls with
//       its squared distance from the destination pixel's centre, in destination pixels.
// v[3]: clip z of a point at view depth d is x * d + y. z = what is added to the half-width
//       of the box, in the accumulated colour's encoding, where nothing moved, w = the
//       share of a pixel a new frame supplies where the view moved a pixel or more.
// v[4]-v[7]: columns of the matrix from this frame's unjittered clip space to the
//       history's.
// v[8]: xy = source 3's size in pixels, z = the relative depth difference up to which one
//       of its samples counts in full, w = 1 when the frame has a source 3.
// v[9]: x = 1 when the view is where the history's was, so each pixel's history is the
//       history's own pixel. y = how much a deviation of 1 in the neighbourhood's luma
//       adds to what divides the share a new frame supplies where nothing changed,
//       z = the most that divisor reaches, 1 or more. w = the motion, in destination
//       pixels, at which nothing is left of what v[3].z adds, above 0.
// v[10]: x = the share of what v[3].z adds that detail finer than the neighbourhood keeps
//       where the view moves, 0 for none. y = how far the history's average over the
//       neighbourhood may lie outside the box for that, as a share of what x adds.
//       z = 1 when something in the scene moved since the frame before, w = how far, as a
//       share of its depth, the depth a pixel kept may then lie outside the range of
//       depths around it and still be of what is seen there.
// v[11]: x = the share of a pixel a new frame supplies for each part of it a mote covers.
//       y = how deep the lobes are of the cubic the history is read with where the view
//       moves, 0.5 for Catmull-Rom. z = what v[3].z is multiplied by where nothing moved, 1
//       or more.
fragment float4 taa_resolve_fragment(PostOut in [[stage_in]],
                                     texture2d<float> scene [[texture(0)]],
                                     texture2d<float> sceneZ [[texture(1)]],
                                     texture2d<float> history [[texture(2)]],
                                     texture2d<float> volume [[texture(3)]],
                                     sampler lin [[sampler(0)]],
                                     sampler nearest [[sampler(1)]],
                                     constant PostParams& post [[buffer(0)]]) {
    const auto sceneSize = post.v[0].xy;
    const auto outSize = post.v[0].zw;
    const auto jitter = post.v[1].xy;
    // This pixel's centre in scene pixels, and the scene pixel sampled nearest to it.
    const auto at = in.uv * sceneSize;
    const auto first = int2(floor(at - jitter));
    const auto last = int2(sceneSize) - 1;
    const auto toOut = outSize / sceneSize;
    // One reading of the air serves the whole neighbourhood: it varies slowly, and only
    // the nearest sample carries much weight.
    auto air = float4(0.0, 0.0, 0.0, 1.0);
    if (post.v[8].w > 0.5) {
        air = airOver(volume, sceneZ, lin, clamp(first, int2(0), last), post.v[8].xy, sceneSize, post.v[8].z);
    }

    auto current = float3(0.0);
    auto weight = 0.0;
    auto m1 = float3(0.0);
    auto m2 = float3(0.0);
    auto closest = 1.0e9;
    auto farthest = 0.0;
    auto veiled = 0.0;
    auto adrift = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            const auto texel = first + int2(x, y);
            const auto coord = uint2(clamp(texel, int2(0), last));
            const auto tap = scene.read(coord);
            const auto c = taaEncode(max(tap.rgb, float3(0.0)) * air.a + air.rgb);
            veiled = max(veiled, tap.a);
            const auto offset = float2(texel) + 0.5 + jitter - at;
            if (tap.a < 0.0) {
                // Only the disc and its one-scene-pixel fringe should replace
                // history. A corner of the box can be two pixels away.
                adrift = max(adrift, -tap.a * saturate(1.5 - dot(offset, offset)));
            }
            const auto d = offset * toOut;
            const auto w = exp(-post.v[2].w * dot(d, d));
            current += c * w;
            weight += w;
            m1 += c;
            m2 += c * c;
            // The nearest surface around the pixel carries an edge's motion to both sides
            // of it, so the antialiased edge follows the object in front.
            const auto z = sceneZ.read(coord).r;
            closest = min(closest, z);
            farthest = max(farthest, z);
        }
    }
    current /= weight;
    const auto mean = m1 / 9.0;
    const auto deviation = sqrt(max(m2 / 9.0 - mean * mean, float3(0.0)));
    auto animate = 0.0;
    if (adrift > 0.0) {
        // Smooth the glass rim without diluting a bright mote behind a wire.
        current = mix(current, mean, mix(0.32, 0.10, adrift));
    } else if (veiled == 1.0) {
        // At the wall the contrast is a depth intersection. Inside, foam
        // moves across the surface and a long history erases its rings.
        const auto edge = smoothstep(0.032, 0.095, deviation.x);
        current = mix(current, mean, mix(0.06, 0.42, edge));
        if (farthest < closest * 1.01) { animate = 0.11 * (1.0 - edge); }
    }
    // A flame changes shape where it stands, at a depth of its own that hardly moves, and a
    // mote crosses surfaces without touching their depth, so depth cannot say whether the
    // pixel still shows what it did. The sign of the stored depth carries that one was here
    // to the next frame, when it may have moved on. A see-through surface at rest shows what
    // it showed, and is held to no tighter a box than the surface behind it.
    auto stored = (veiled > 1.0 || adrift > 0.0) ? -closest : closest;
    if (post.v[1].z < 0.5) {
        return float4(taaDecode(current), stored);
    }

    auto moved = 0.0;
    auto beforeUv = in.uv;
    // Whether the history is of something that hid what is seen now, and how far it is
    // from being of a surface at this depth, each 0 to 1.
    auto uncovered = 0.0;
    auto apart = 0.0;
    auto previousNear = closest;
    const auto stirred = post.v[10].z > 0.5;
    float4 before;
    if (post.v[9].x > 0.5) {
        before = history.read(uint2(in.position.xy));
        const auto was = abs(before.a);
        if (!stirred && post.v[9].y > 0.0) {
            // Only the jitter moved this edge. Keep the nearest depth seen
            // across its phases so the lens blur cannot toggle at the edge.
            stored = select(min(closest, was), -min(closest, was), stored < 0.0);
        }
    } else {
        const auto ndc = float2(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0);
        const auto clip = float4(ndc * closest, post.v[3].x * closest + post.v[3].y, closest);
        const auto then = float4x4(post.v[4], post.v[5], post.v[6], post.v[7]) * clip;
        const auto thenNdc = then.xy / then.w;
        const auto thenUv = float2(thenNdc.x * 0.5 + 0.5, 0.5 - thenNdc.y * 0.5);
        if (then.w <= 0.0 || any(thenUv < float2(0.0)) || any(thenUv > float2(1.0))) {
            return float4(taaDecode(current), stored);
        }
        moved = length((thenUv - in.uv) * outSize);
        beforeUv = thenUv;
        before = float4(sampleCubic(history, lin, thenUv, outSize, post.v[11].y).rgb, history.sample(nearest, thenUv, level(0.0)).a);
        previousNear = then.w;
        if (!stirred) {
            // History nearer than this surface was when that frame was drawn belonged to
            // something that hid it, which the view has moved off.
            const auto hidden = (then.w - abs(before.a)) / then.w;
            uncovered = saturate(hidden / post.v[2].z - 1.0) * saturate(moved);
            apart = saturate(abs(hidden) / post.v[2].z - 1.0);
        }
        // The foreground motion also carries the background through a thin
        // wire. Rebuild more of a moving depth edge from its current samples.
        if (farthest > closest * 1.01) {
            uncovered = max(uncovered, 0.3 * saturate(moved) * saturate((farthest - closest) / closest * 30.0));
        }
    }

    if (stirred) {
        // A lid can move faster than the camera. Compare the entire jittered
        // depth range in the previous view, even for subpixel camera motion.
        // Along this ray previous clip w is affine in current view depth.
        const auto slope = (previousNear - post.v[6].w * post.v[3].y) / closest;
        const auto span = (farthest - closest) * slope;
        const auto slack = 0.5 * span + post.v[10].w * previousNear;
        const auto was = abs(before.a);
        if (was < previousNear - slack) { uncovered = 1.0; }
        apart = select(0.0, 1.0, was < previousNear - slack || was > previousNear + span + slack);
    }

    const auto motion = saturate(moved);
    // Where the view is at rest, the history is of a surface at this depth and no flame
    // or mote is or was in front of it, the pixel most likely shows what it showed before, and the
    // box can afford to be loose.
    const auto veil = (stored < 0.0 || before.a < 0.0) ? 1.0 : 0.0;
    const auto changed = max(max(motion, veil), apart);

    // What the box gains at rest would let an edge's colour trail off it across a surface
    // the view uncovers slowly, so the least motion takes it away. So does anything that
    // moves in the scene: the shadow it casts moves with it, over surfaces whose depth
    // says nothing of it.
    const auto rest = stirred ? 0.0 : 1.0 - max(changed, saturate(moved / post.v[9].w));
    const auto spread = deviation * mix(post.v[2].x, post.v[2].y, changed);
    auto loose = rest * post.v[11].z;
    if (!stirred && post.v[10].x > 0.0 && post.v[9].x < 0.5) {
        // A scene drawn smaller than the destination misses a line thinner than its pixels
        // along much of its length, and a box from those samples alone would clip the line
        // out of the history there. Where the history's average over the neighbourhood
        // fits the box, what differs from it is finer than the neighbourhood and keeps
        // part of the floor. An edge's colour trailing over a surface is an area: its
        // average does not fit, and it keeps none.
        const auto apart = 0.75 / sceneSize;
        const auto around = 0.25 * (history.sample(lin, beforeUv - apart, level(0.0)).rgb
                                  + history.sample(lin, beforeUv + float2(apart.x, -apart.y), level(0.0)).rgb
                                  + history.sample(lin, beforeUv + float2(-apart.x, apart.y), level(0.0)).rgb
                                  + history.sample(lin, beforeUv + apart, level(0.0)).rgb);
        const auto kept = post.v[10].x * (1.0 - veil);
        const auto outside = abs(taaEncode(max(around, float3(0.0))) - mean) / (spread + post.v[3].z * kept * post.v[10].y + 1.0e-5);
        loose = max(loose, kept * (1.0 - smoothstep(1.0, 2.0, max(outside.x, max(outside.y, outside.z)))));
    }
    const auto reach = spread + post.v[3].z * loose + 1.0e-5;
    auto past = taaEncode(max(before.rgb, float3(0.0)));
    if (before.a < 0.0 && adrift == 0.0 && veiled < 1.0) {
        // A bright trailing edge can still fit the colour box of a dark wire.
        uncovered = max(uncovered, smoothstep(0.005, 0.040, past.x - current.x));
    }
    // Clip towards the neighbourhood's mean, which keeps the hue of what is clipped.
    const auto delta = past - mean;
    const auto excess = abs(delta) / reach;
    past = mean + delta / max(1.0, max(excess.x, max(excess.y, excess.z)));

    if (post.v[9].x < 0.5 && adrift == 0.0) {
        // Glass has the motion of the surface behind it. Its contour needs
        // more of the current image when that depth or colour changes.
        if (veiled > 0.0 && veiled < 1.0 && (apart > 0.0 || deviation.x > 0.016 || farthest > closest * 1.01)) {
            uncovered = max(uncovered, 0.19 * motion);
        } else if (sceneSize.x < outSize.x && veiled < 1.0 && farthest < 1.015 * closest) {
            // Uneven sample weight repeats at the upscale ratio. Equalise it
            // only on smooth gradients, preserving depth and colour edges.
            const auto flatness = (1.0 - smoothstep(0.012, 0.055, deviation.x)) * motion;
            current = mix(current, mean, 0.25 * flatness);
            weight = mix(weight, 0.70, flatness);
        }
    }

    // Each frame samples a pixel somewhere else, so one on an edge or a glint swings by its
    // contrast times the share a frame supplies. Where nothing changed, the more its
    // neighbourhood varies the less of each frame it takes.
    const auto still = post.v[1].w / min(1.0 + post.v[9].y * (0.0175 + deviation.x) * (1.0 - changed), post.v[9].z);
    // A pixel no sample fell near this frame keeps more of its history. What a mote covers
    // of a pixel was somewhere else a frame ago, and the history holds none of it there.
    const auto fresh = max(max(uncovered, animate), saturate(adrift * post.v[11].x));
    const auto share = mix(mix(still, post.v[3].w, motion) * clamp(weight, 0.1, 1.0), 1.0, fresh);
    return float4(taaDecode(mix(past, current, share)), stored);
}
