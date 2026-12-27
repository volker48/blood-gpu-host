
// The AgX tone curve (Troy Sobotka), in Benjamin Wrensch's fit: radiance to display-linear
// colour. It desaturates toward white as light grows where ACES holds hue and contrast.
float3 agx(float3 color) {
    const auto inset = float3x3(
        float3(0.842479062253094, 0.0423282422610123, 0.0423756549057051),
        float3(0.0784335999999992, 0.878468636469772, 0.0784336),
        float3(0.0792237451477643, 0.0791661274605434, 0.879142973793104)
    );
    const auto outset = float3x3(
        float3(1.19687900512017, -0.0528968517574562, -0.0529716355144438),
        float3(-0.0980208811401368, 1.15190312990417, -0.0980434501171241),
        float3(-0.0989611768448433, -0.0989540371256001, 1.15107367264116)
    );
    const auto minEv = -12.47393;
    const auto maxEv = 4.026069;
    const auto x = (clamp(log2(max(inset * color, float3(1.0e-10))), minEv, maxEv) - minEv) / (maxEv - minEv);
    const auto x2 = x * x;
    const auto x4 = x2 * x2;
    const auto curve = 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
    return pow(clamp(outset * curve, float3(0.0), float3(1.0)), float3(2.2));
}

// Smooth 1D value noise from hash3i, used for organic scratch wander and breaks.
float scratchNoise(float p, int k, int seed) {
    const auto yi = int(floor(p));
    const auto yf = p - floor(p);
    const auto ys = yf * yf * (3.0 - 2.0 * yf);
    return mix(hash3i(int3(k, seed, yi)), hash3i(int3(k, seed, yi + 1)), ys);
}

// What lies on the surface of the picture, over the encoded colour: scanlines, scratches,
// dust, the gate's edge, the letterbox and grain, in that order. The draw that writes the
// drawable applies it, at lanes shared by every such program.
// v[13]: x = grain strength, y = a grain's size in pixels, z = which frame of grain,
//        w = how far grain keeps to the midtones.
// v[14]: x = scanline darkness, y = scanlines in the view, z = the chance of a speck of
//        dust in a cell, w = the chance of each scratch.
// v[15]: x = which frame of film, y = the width of the gate's soft edge, z = the height of
//        a letterbox bar, w = the view's width over its height.
float3 filmSurface(float3 encoded, float2 uv, float2 pixel, constant PostParams& post) {
    const auto grain = post.v[13];
    const auto marks = post.v[14];
    const auto frame = post.v[15];
    const auto seed = int(frame.x);
    auto c = encoded;
    // As in the composite, one test spares a clean picture every mark.
    if (marks.x > 0.0 || marks.z > 0.0 || marks.w > 0.0 || frame.y > 0.0 || frame.z > 0.0) {
        if (marks.x > 0.0) {
            c *= 1.0 - marks.x * (0.5 - 0.5 * cos(uv.y * marks.y * 6.2831853));
        }
        if (marks.w > 0.0) {
            for (int k = 0; k < 3; k++) {
                if (hash3i(int3(k, seed, 11)) < marks.w) {
                    const auto x0 = 0.06 + 0.88 * hash3i(int3(k, seed, 23));
                    const auto y0 = hash3i(int3(k, seed, 31)) * 0.72;
                    const auto y1 = y0 + 0.16 + 0.44 * hash3i(int3(k, seed, 37));
                    const auto span = smoothstep(y0, y0 + 0.05, uv.y) * (1.0 - smoothstep(y1 - 0.05, y1, uv.y));
                    if (span > 0.0) {
                        const auto w1 = scratchNoise(uv.y * 9.0 + hash3i(int3(k, seed, 41)) * 17.0, k, seed * 3 + 1) - 0.5;
                        const auto w2 = scratchNoise(uv.y * 29.0 + hash3i(int3(k, seed, 43)) * 31.0, k, seed * 3 + 2) - 0.5;
                        const auto x = x0 + 0.0045 * w1 + 0.0014 * w2;
                        const auto dash = smoothstep(0.22, 0.62, scratchNoise(uv.y * 16.0 + float(k) * 7.0, k, seed * 3 + 3));
                        const auto width = 0.00060 + 0.00090 * hash3i(int3(k, seed, 47));
                        const auto tone = hash3i(int3(k, seed, 53)) > 0.45 ? 0.90 : 0.10;
                        const auto strength = 0.40 + 0.36 * hash3i(int3(k, seed, 59));
                        c = mix(c, float3(tone), span * dash * strength * (1.0 - smoothstep(0.0, width, abs(uv.x - x))));
                    }
                }
            }
        }
        if (marks.z > 0.0) {
            const auto grid = float2(14.0, 9.0);
            const auto shift = float2(hash3i(int3(seed, 71, 3)), hash3i(int3(seed, 73, 5)));
            const auto shifted = uv * grid + shift;
            const auto cell = floor(shifted);
            const auto id = int3(int(cell.x), int(cell.y), seed);
            if (hash3i(id) < marks.z) {
                const auto centre = 0.22 + 0.56 * float2(hash3i(id + int3(0, 0, 101)), hash3i(id + int3(0, 0, 202)));
                const auto at = (cell + centre - shift) / grid;
                const auto d = (uv - at) * float2(frame.w, 1.0);
                const auto ang = hash3i(id + int3(0, 0, 404)) * 6.2831853;
                const auto ca = cos(ang);
                const auto sa = sin(ang);
                const auto lx = d.x * ca - d.y * sa;
                auto ly = d.x * sa + d.y * ca;
                const auto e0 = hash3i(id + int3(0, 0, 505));
                const auto elong = 1.0 + 3.2 * e0 * e0;
                const auto bend = (hash3i(id + int3(0, 0, 606)) - 0.5) * 70.0;
                ly -= bend * lx * lx;
                const auto q = float2(lx / elong, ly);
                const auto theta = atan2(q.y, q.x);
                const auto wobble = 1.0 + 0.28 * sin(3.0 * theta + hash3i(id + int3(0, 0, 707)) * 6.2831853)
                                  + 0.18 * cos(5.0 * theta + hash3i(id + int3(0, 0, 808)) * 6.2831853);
                const auto s0 = hash3i(id + int3(0, 0, 303));
                // Rotation preserves length. An elongated radius r can bend by at
                // most |bend| r², so r <= margin / (1 + |bend| margin) fits.
                const auto room = min(centre, 1.0 - centre) * float2(frame.w, 1.0) / grid;
                const auto margin = min(room.x, room.y);
                const auto limit = margin / (elong * (1.0 + abs(bend) * margin));
                const auto size = min((0.0014 + 0.0038 * s0 * sqrt(s0)) * wobble, limit);
                const auto speck = 1.0 - smoothstep(size * 0.35, size, length(q));
                const auto opac = 0.40 + 0.42 * hash3i(id + int3(0, 0, 909));
                const auto tone = hash3i(id + int3(0, 0, 1009)) > 0.78 ? 0.85 : 0.06;
                c = mix(c, float3(tone), speck * opac);
            }
        }
        if (frame.y > 0.0) {
            const auto wobble = 0.72 + 0.56 * scratchNoise(uv.x * 11.0 + uv.y * 13.0, 9, seed * 2 + 7);
            const auto edge = min(min(uv.x, 1.0 - uv.x) * frame.w, min(uv.y, 1.0 - uv.y));
            c *= mix(0.28, 1.0, smoothstep(0.0, frame.y * wobble, edge));
        }
        if (frame.z > 0.0) {
            c *= smoothstep(frame.z - 0.002, frame.z, min(uv.y, 1.0 - uv.y));
        }
    }
    if (grain.x > 0.0) {
        const auto p = (pixel - 0.5) / grain.y;
        const auto cell = floor(p);
        const auto f = p - cell;
        const auto i = int3(int(cell.x), int(cell.y), int(grain.z));
        // A pixel is the whole of a cell its own size, so one value stands for the four.
        auto n = hash3i(i);
        if (grain.y > 1.0) {
            n = mix(mix(n, hash3i(i + int3(1, 0, 0)), f.x),
                    mix(hash3i(i + int3(0, 1, 0)), hash3i(i + int3(1, 1, 0)), f.x), f.y);
        }
        const auto l = dot(c, float3(0.299, 0.587, 0.114));
        c += (n - 0.5) * grain.x * mix(1.0, 4.0 * l * (1.0 - l), grain.w);
    }
    return clamp(c, float3(0.0), float3(1.0));
}

// PostProgram.Composite: the frame as it is shown. In order:
//  1. where the picture is read from: the gate's weave, the lens's distortion, then the
//     tape's line jitter, wobble and head-switch band;
//  2. source 0, the scene in linear radiance, read there: red and blue parted from green
//     toward the corners, each line softened by its neighbours, colour trailing behind
//     brightness, edges along the line boosted, and the whole sharpened; then source 2,
//     the picture out of focus, in its place as far as its alpha, the blur radius that
//     reached the pixel, has grown toward v[0].w;
//  3. exposure by source 3, the adapted luminance; the bloom chain in source 1 added, and
//     added again tinted as halation;
//  4. the split tone, which carries white balance and flicker; the vignette;
//  5. the tone curve and sRGB encoding;
//  6. on the encoded colour: levels, lift, gamma, contrast, saturation with vibrance and
//     monochrome;
//  7. a dither of one 8-bit step, then filmSurface unless FXAA follows and applies it.
// v[0]: x = what bloom is multiplied by, y = what the exposed scene is, z = how much to
//       sharpen source 0, w = the blur radius at which source 2 replaces the scene
//       outright, 0 when there is no source 2.
// v[1]: x = 1 to write the luma of the encoded colour to alpha for FXAA, 0 for alpha 1,
//       zw = source 0's texel size.
// v[2], v[3].xy: the exposure, as exposureOf takes them.
// v[3]: z = the tone curve, 0 the ACES fit to 1 the AgX fit, w = gamma.
// v[4]: x = contrast, y = saturation, z = vibrance, w = monochrome.
// v[5]: rgb = what dark radiance is multiplied by, w = the encoded level shown as black.
// v[6]: rgb = what bright radiance is multiplied by, w = the encoded level shown as white.
// v[7]: rgb = lift, w = the share of a line taken from its neighbours.
// v[8]: rgb = the tint of monochrome, w = how far colour trails, in view widths.
// v[9]: x = distortion, above 0 a barrel and below a pincushion, y = how far red and blue
//       part at the corners, z = vignette strength, w = the power of the distance from the
//       middle it follows.
// v[10]: rgb = halation, w = the vignette's shape, 0 the view's oval to 1 a circle.
// v[11]: xy = the gate's weave, z = how far a line strays, in view widths, w = where the
//        tape's slow wobble stands.
// v[12]: x = the height of the head-switch band, y = how far it is torn sideways, z = the
//        count of lines that stray, w = how far edges along a line are boosted.
// v[13] to v[15]: as filmSurface takes them.
fragment float4 composite_fragment(PostOut in [[stage_in]],
                                   texture2d<float> hdrScene [[texture(0)]],
                                   texture2d<float> bloomTex [[texture(1)]],
                                   texture2d<float> dofTex [[texture(2)]],
                                   texture2d<float> lum [[texture(3)]],
                                   sampler lin [[sampler(0)]],
                                   sampler nearest [[sampler(1)]],
                                   constant PostParams& post [[buffer(0)]]) {
    const auto texel = post.v[1].zw;
    const auto optics = post.v[9];
    const auto across = texel.y / texel.x;
    const auto corner = 0.25 * (across * across + 1.0);
    auto uv = in.uv + post.v[11].xy;
    const auto fromMiddle = uv - float2(0.5);
    const auto reach = dot(fromMiddle * float2(across, 1.0), fromMiddle * float2(across, 1.0)) / corner;
    // One test spares a lens with none of these faults all of them. Tested one at a time
    // they are worked out for every pixel and thrown away.
    const bool faulty = optics.x != 0.0 || optics.y > 0.0 || post.v[11].z > 0.0 || post.v[7].w > 0.0
                     || post.v[8].w > 0.0 || post.v[12].w > 0.0;
    if (faulty) {
        if (optics.x != 0.0) {
            uv = float2(0.5) + fromMiddle * ((1.0 + optics.x * reach) / (1.0 + max(optics.x, 0.0)));
        }
        if (post.v[11].z > 0.0) {
            const auto line = int(floor(uv.y * post.v[12].z));
            const auto seed = int(post.v[15].x);
            uv.x += post.v[11].z * (hash3i(int3(line, seed, 7)) - 0.5 + 1.5 * sin(uv.y * 9.0 + post.v[11].w));
            if (uv.y > 1.0 - post.v[12].x) {
                const auto band = (uv.y - (1.0 - post.v[12].x)) / max(post.v[12].x, 1.0e-5);
                uv.x += post.v[12].y * band * band * (0.6 + 0.4 * hash3i(int3(line, seed, 13)));
            }
        }
    }

    auto hdr = hdrScene.sample(lin, uv, level(0.0)).rgb;
    if (faulty) {
        if (optics.y > 0.0) {
            const auto part = (uv - float2(0.5)) * (optics.y * reach);
            hdr.r = hdrScene.sample(lin, uv + part, level(0.0)).r;
            hdr.b = hdrScene.sample(lin, uv - part, level(0.0)).b;
        }
        if (post.v[7].w > 0.0) {
            const auto above = hdrScene.sample(lin, uv - float2(0.0, texel.y), level(0.0)).rgb;
            const auto below = hdrScene.sample(lin, uv + float2(0.0, texel.y), level(0.0)).rgb;
            hdr = mix(hdr, (above + below) * 0.5, post.v[7].w);
        }
        if (post.v[8].w > 0.0) {
            const auto trail = float2(post.v[8].w, 0.0);
            const auto smear = hdr * 0.50
                             + hdrScene.sample(lin, uv - trail, level(0.0)).rgb * 0.35
                             + hdrScene.sample(lin, uv - trail * 2.0, level(0.0)).rgb * 0.15;
            const auto weights = float3(0.2126, 0.7152, 0.0722);
            const auto hereY = dot(hdr, weights);
            const auto smearY = dot(smear, weights);
            if (smearY > 1.0e-4) {
                hdr = mix(hdr, smear * (hereY / smearY), 0.55);
            }
        }
        if (post.v[11].z > 0.0 && post.v[12].x > 0.0 && uv.y > 1.0 - post.v[12].x) {
            // Soft noisy VHS head-switch tracking strip along the bottom edge.
            const auto band = (uv.y - (1.0 - post.v[12].x)) / post.v[12].x;
            const auto gx = int(floor(uv.x * 180.0));
            const auto gy = int(floor(uv.y * post.v[12].z * 2.0));
            const auto n = hash3i(int3(gx, gy, int(post.v[15].x) * 5 + 19));
            const auto snow = smoothstep(0.15, 0.95, band) * (0.20 + 0.30 * n);
            const auto yLuma = dot(hdr, float3(0.2126, 0.7152, 0.0722));
            hdr = mix(hdr, float3(yLuma * (0.65 + 0.70 * n) + 0.04 * n), snow);
        }
        if (post.v[12].w > 0.0) {
            // Aperture correction: each pixel is pushed away from the mean of the two a
            // little way along its line, in proportion to its own brightness, so that an edge
            // overshoots on both sides.
            const auto weights = float3(0.2126, 0.7152, 0.0722);
            const auto aside = float2(2.0 * texel.x, 0.0);
            const auto here = dot(hdr, weights);
            const auto sides = 0.5 * (dot(hdrScene.sample(lin, uv - aside, level(0.0)).rgb, weights)
                                    + dot(hdrScene.sample(lin, uv + aside, level(0.0)).rgb, weights));
            hdr *= 1.0 + post.v[12].w * (here - sides) / max(here + sides, 1.0e-4);
        }
    }
    if (post.v[0].z > 0.0) {
        // Unsharp mask against the four neighbours, held within their range so that it
        // steepens an edge without ringing past either side of it.
        const auto n = hdrScene.sample(lin, uv - float2(0.0, texel.y), level(0.0)).rgb;
        const auto s = hdrScene.sample(lin, uv + float2(0.0, texel.y), level(0.0)).rgb;
        const auto w = hdrScene.sample(lin, uv - float2(texel.x, 0.0), level(0.0)).rgb;
        const auto e = hdrScene.sample(lin, uv + float2(texel.x, 0.0), level(0.0)).rgb;
        const auto lo = min(hdr, min(min(n, s), min(w, e)));
        const auto hi = max(hdr, max(max(n, s), max(w, e)));
        hdr = clamp(hdr + (hdr - (n + s + w + e) * 0.25) * post.v[0].z, lo, hi);
    }
    if (post.v[0].w > 0.0) {
        const auto blurred = dofTex.sample(lin, uv, level(0.0));
        hdr = mix(hdr, blurred.rgb, smoothstep(0.0, post.v[0].w, blurred.a));
    }
    const auto exposure = exposureOf(lum, nearest, post.v[2], post.v[3]);
    const auto bloom = bloomTex.sample(lin, uv, level(0.0)).rgb;
    auto bloomAdd = bloom * (float3(post.v[0].x) + post.v[10].rgb);
    // Bound accumulated bloom so crowded emitters stay readable; diffusion lenses (scene < 1)
    // carry part of the scene itself in the bloom chain and keep a wider ceiling.
    const auto bloomCap = post.v[0].y < 0.99 ? 2.0 : 0.72;
    const auto bloomPeak = max(bloomAdd.r, max(bloomAdd.g, bloomAdd.b));
    bloomAdd *= bloomCap / (bloomCap + bloomPeak);
    auto color = hdr * (exposure * post.v[0].y) + bloomAdd;

    // Split tone: shadows take one tint and highlights another.
    const auto luma = dot(color, float3(0.2126, 0.7152, 0.0722));
    color *= mix(post.v[5].rgb, post.v[6].rgb, smoothstep(0.15, 0.95, luma));

    // The vignette darkens by the distance from the middle of the view, which is 1 at the
    // corners, and belongs to the lens: the weave and the tape do not move it.
    const auto wide = mix(1.0, across, post.v[10].w);
    const auto off = (in.uv - float2(0.5)) * float2(wide, 1.0);
    color *= 1.0 - optics.z * pow(dot(off, off) / (0.25 * (wide * wide + 1.0)), optics.w * 0.5);

    const auto radiance = max(color, float3(0.0));
    const auto curve = post.v[3].z;
    float3 mapped;
    if (curve <= 0.0) {
        // Hue-preserving highlight shoulder before ACES so bright emitters roll off into
        // saturated colour instead of clipping to flat white.
        const auto peak = max(radiance.r, max(radiance.g, radiance.b));
        auto rolled = radiance;
        if (peak > 0.65) {
            const auto excess = peak - 0.65;
            rolled *= (0.65 + excess / (1.0 + excess / 1.5)) / peak;
        }
        mapped = aces(rolled);
    } else if (curve >= 1.0) {
        mapped = agx(radiance);
    } else {
        const auto peak = max(radiance.r, max(radiance.g, radiance.b));
        auto rolled = radiance;
        if (peak > 0.65) {
            const auto excess = peak - 0.65;
            rolled *= (0.65 + excess / (1.0 + excess / 1.5)) / peak;
        }
        mapped = mix(aces(rolled), agx(radiance), curve);
    }

    auto encoded = (srgb(mapped) - post.v[5].w) / (post.v[6].w - post.v[5].w);
    // Compress silver highlights before the white point can flatten them.
    if (post.v[4].w > 0.85) {
        const auto excess = max(encoded - 0.84, float3(0.0));
        encoded -= smoothstep(0.85, 1.0, post.v[4].w) * excess * excess / (0.16 + excess);
    }
    encoded = clamp(encoded, float3(0.0), float3(1.0));
    auto liftMask = 1.0 - encoded;
    if (post.v[0].y < 0.99) {
        liftMask *= smoothstep(float3(0.06), float3(0.32), encoded);
    }
    if (post.v[4].w > 0.0) {
        const auto shadows = smoothstep(float3(0.0), float3(0.035), encoded) * (1.0 - smoothstep(float3(0.08), float3(0.32), encoded));
        liftMask = mix(liftMask, shadows, smoothstep(0.0, 0.85, post.v[4].w));
    }
    encoded += post.v[7].rgb * liftMask;
    if (post.v[3].w != 1.0) {
        encoded = pow(encoded, float3(post.v[3].w));
    }
    // Contrast is an S-curve through black, middle grey and white, so it never clips.
    if (post.v[4].x != 1.0) {
        encoded = mix(0.5 * pow(2.0 * encoded, float3(post.v[4].x)),
                      1.0 - 0.5 * pow(2.0 - 2.0 * encoded, float3(post.v[4].x)), step(float3(0.5), encoded));
    }
    const auto grey = dot(encoded, float3(0.299, 0.587, 0.114));
    const auto chroma = max(encoded.r, max(encoded.g, encoded.b)) - min(encoded.r, min(encoded.g, encoded.b));
    encoded = mix(float3(grey), encoded, post.v[4].y * (1.0 + post.v[4].z * (1.0 - chroma)));
    encoded = mix(encoded, grey * post.v[8].rgb, post.v[4].w);
    // Vibrance can push a single channel out of gamut after the tone curve.
    if (post.v[0].y < 1.0) {
        const auto excess = max(encoded - 0.82, float3(0.0));
        encoded -= smoothstep(0.0, 0.19, 1.0 - post.v[0].y) * excess * excess / (0.18 + excess);
    }

    const auto dither = (hash3i(int3(int(in.position.x), int(in.position.y), 0)) - 0.5) * (1.0 / 255.0);
    encoded = clamp(encoded + float3(dither), float3(0.0), float3(1.0));
    if (post.v[1].x > 0.5) {
        return float4(encoded, dot(encoded, float3(0.299, 0.587, 0.114)));
    }
    return float4(filmSurface(encoded, in.uv, in.position.xy, post), 1.0);
}
