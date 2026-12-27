
// The AgX tone curve (Troy Sobotka), in Benjamin Wrensch's fit: radiance to display-linear
// colour. It desaturates toward white as light grows where ACES holds hue and contrast.
fn agx(color: vec3f) -> vec3f {
    let inset = mat3x3f(
        vec3f(0.842479062253094, 0.0423282422610123, 0.0423756549057051),
        vec3f(0.0784335999999992, 0.878468636469772, 0.0784336),
        vec3f(0.0792237451477643, 0.0791661274605434, 0.879142973793104)
    );
    let outset = mat3x3f(
        vec3f(1.19687900512017, -0.0528968517574562, -0.0529716355144438),
        vec3f(-0.0980208811401368, 1.15190312990417, -0.0980434501171241),
        vec3f(-0.0989611768448433, -0.0989540371256001, 1.15107367264116)
    );
    let minEv = -12.47393;
    let maxEv = 4.026069;
    let x = (clamp(log2(max(inset * color, vec3f(1.0e-10))), vec3f(minEv), vec3f(maxEv)) - minEv) / (maxEv - minEv);
    let x2 = x * x;
    let x4 = x2 * x2;
    let curve = 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
    return pow(clamp(outset * curve, vec3f(0.0), vec3f(1.0)), vec3f(2.2));
}

// Smooth 1D value noise from hash3i, used for organic scratch wander and breaks.
fn scratchNoise(p: f32, k: i32, seed: i32) -> f32 {
    let yi = i32(floor(p));
    let yf = p - floor(p);
    let ys = yf * yf * (3.0 - 2.0 * yf);
    return mix(hash3i(vec3i(k, seed, yi)), hash3i(vec3i(k, seed, yi + 1)), ys);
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
fn filmSurface(encoded: vec3f, uv: vec2f, pixel: vec2f) -> vec3f {
    let grain = post.v[13];
    let marks = post.v[14];
    let frame = post.v[15];
    let seed = i32(frame.x);
    var c = encoded;
    // As in the composite, one test spares a clean picture every mark.
    if marks.x > 0.0 || marks.z > 0.0 || marks.w > 0.0 || frame.y > 0.0 || frame.z > 0.0 {
        if marks.x > 0.0 {
            c *= 1.0 - marks.x * (0.5 - 0.5 * cos(uv.y * marks.y * 6.2831853));
        }
        if marks.w > 0.0 {
            for (var k = 0; k < 3; k++) {
                if hash3i(vec3i(k, seed, 11)) < marks.w {
                    let x0 = 0.06 + 0.88 * hash3i(vec3i(k, seed, 23));
                    let y0 = hash3i(vec3i(k, seed, 31)) * 0.72;
                    let y1 = y0 + 0.16 + 0.44 * hash3i(vec3i(k, seed, 37));
                    let span = smoothstep(y0, y0 + 0.05, uv.y) * (1.0 - smoothstep(y1 - 0.05, y1, uv.y));
                    if span > 0.0 {
                        let w1 = scratchNoise(uv.y * 9.0 + hash3i(vec3i(k, seed, 41)) * 17.0, k, seed * 3 + 1) - 0.5;
                        let w2 = scratchNoise(uv.y * 29.0 + hash3i(vec3i(k, seed, 43)) * 31.0, k, seed * 3 + 2) - 0.5;
                        let x = x0 + 0.0045 * w1 + 0.0014 * w2;
                        let dash = smoothstep(0.22, 0.62, scratchNoise(uv.y * 16.0 + f32(k) * 7.0, k, seed * 3 + 3));
                        let width = 0.00060 + 0.00090 * hash3i(vec3i(k, seed, 47));
                        let tone = select(0.10, 0.90, hash3i(vec3i(k, seed, 53)) > 0.45);
                        let strength = 0.40 + 0.36 * hash3i(vec3i(k, seed, 59));
                        c = mix(c, vec3f(tone), span * dash * strength * (1.0 - smoothstep(0.0, width, abs(uv.x - x))));
                    }
                }
            }
        }
        if marks.z > 0.0 {
            let grid = vec2f(14.0, 9.0);
            let shift = vec2f(hash3i(vec3i(seed, 71, 3)), hash3i(vec3i(seed, 73, 5)));
            let shifted = uv * grid + shift;
            let cell = floor(shifted);
            let id = vec3i(i32(cell.x), i32(cell.y), seed);
            if hash3i(id) < marks.z {
                let centre = 0.22 + 0.56 * vec2f(hash3i(id + vec3i(0, 0, 101)), hash3i(id + vec3i(0, 0, 202)));
                let at = (cell + centre - shift) / grid;
                let d = (uv - at) * vec2f(frame.w, 1.0);
                let ang = hash3i(id + vec3i(0, 0, 404)) * 6.2831853;
                let ca = cos(ang);
                let sa = sin(ang);
                let lx = d.x * ca - d.y * sa;
                var ly = d.x * sa + d.y * ca;
                let e0 = hash3i(id + vec3i(0, 0, 505));
                let elong = 1.0 + 3.2 * e0 * e0;
                let bend = (hash3i(id + vec3i(0, 0, 606)) - 0.5) * 70.0;
                ly -= bend * lx * lx;
                let q = vec2f(lx / elong, ly);
                let theta = atan2(q.y, q.x);
                let wobble = 1.0 + 0.28 * sin(3.0 * theta + hash3i(id + vec3i(0, 0, 707)) * 6.2831853)
                           + 0.18 * cos(5.0 * theta + hash3i(id + vec3i(0, 0, 808)) * 6.2831853);
                let s0 = hash3i(id + vec3i(0, 0, 303));
                // Rotation preserves length. An elongated radius r can bend by at
                // most |bend| r², so r <= margin / (1 + |bend| margin) fits.
                let room = min(centre, 1.0 - centre) * vec2f(frame.w, 1.0) / grid;
                let margin = min(room.x, room.y);
                let limit = margin / (elong * (1.0 + abs(bend) * margin));
                let size = min((0.0014 + 0.0038 * s0 * sqrt(s0)) * wobble, limit);
                let speck = 1.0 - smoothstep(size * 0.35, size, length(q));
                let opac = 0.40 + 0.42 * hash3i(id + vec3i(0, 0, 909));
                let tone = select(0.06, 0.85, hash3i(id + vec3i(0, 0, 1009)) > 0.78);
                c = mix(c, vec3f(tone), speck * opac);
            }
        }
        if frame.y > 0.0 {
            let wobble = 0.72 + 0.56 * scratchNoise(uv.x * 11.0 + uv.y * 13.0, 9, seed * 2 + 7);
            let edge = min(min(uv.x, 1.0 - uv.x) * frame.w, min(uv.y, 1.0 - uv.y));
            c *= mix(0.28, 1.0, smoothstep(0.0, frame.y * wobble, edge));
        }
        if frame.z > 0.0 {
            c *= smoothstep(frame.z - 0.002, frame.z, min(uv.y, 1.0 - uv.y));
        }
    }
    if grain.x > 0.0 {
        let p = (pixel - 0.5) / grain.y;
        let cell = floor(p);
        let f = p - cell;
        let i = vec3i(i32(cell.x), i32(cell.y), i32(grain.z));
        // A pixel is the whole of a cell its own size, so one value stands for the four.
        var n = hash3i(i);
        if grain.y > 1.0 {
            n = mix(mix(n, hash3i(i + vec3i(1, 0, 0)), f.x),
                    mix(hash3i(i + vec3i(0, 1, 0)), hash3i(i + vec3i(1, 1, 0)), f.x), f.y);
        }
        let l = dot(c, vec3f(0.299, 0.587, 0.114));
        c += (n - 0.5) * grain.x * mix(1.0, 4.0 * l * (1.0 - l), grain.w);
    }
    return clamp(c, vec3f(0.0), vec3f(1.0));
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
@fragment fn composite_fragment(in: PostOut) -> @location(0) vec4f {
    let texel = post.v[1].zw;
    let optics = post.v[9];
    let across = texel.y / texel.x;
    let corner = 0.25 * (across * across + 1.0);
    var uv = in.uv + post.v[11].xy;
    let fromMiddle = uv - vec2f(0.5);
    let reach = dot(fromMiddle * vec2f(across, 1.0), fromMiddle * vec2f(across, 1.0)) / corner;
    // One test spares a lens with none of these faults all of them. Tested one at a time
    // they are worked out for every pixel and thrown away.
    let faulty = optics.x != 0.0 || optics.y > 0.0 || post.v[11].z > 0.0 || post.v[7].w > 0.0
              || post.v[8].w > 0.0 || post.v[12].w > 0.0;
    if faulty {
        if optics.x != 0.0 {
            uv = vec2f(0.5) + fromMiddle * ((1.0 + optics.x * reach) / (1.0 + max(optics.x, 0.0)));
        }
        if post.v[11].z > 0.0 {
            let line = i32(floor(uv.y * post.v[12].z));
            let seed = i32(post.v[15].x);
            uv.x += post.v[11].z * (hash3i(vec3i(line, seed, 7)) - 0.5 + 1.5 * sin(uv.y * 9.0 + post.v[11].w));
            if uv.y > 1.0 - post.v[12].x {
                let band = (uv.y - (1.0 - post.v[12].x)) / max(post.v[12].x, 1.0e-5);
                uv.x += post.v[12].y * band * band * (0.6 + 0.4 * hash3i(vec3i(line, seed, 13)));
            }
        }
    }

    var hdr = textureSampleLevel(postTex0, postSampler, uv, 0.0).rgb;
    if faulty {
        if optics.y > 0.0 {
            let part = (uv - vec2f(0.5)) * (optics.y * reach);
            hdr.r = textureSampleLevel(postTex0, postSampler, uv + part, 0.0).r;
            hdr.b = textureSampleLevel(postTex0, postSampler, uv - part, 0.0).b;
        }
        if post.v[7].w > 0.0 {
            let above = textureSampleLevel(postTex0, postSampler, uv - vec2f(0.0, texel.y), 0.0).rgb;
            let below = textureSampleLevel(postTex0, postSampler, uv + vec2f(0.0, texel.y), 0.0).rgb;
            hdr = mix(hdr, (above + below) * 0.5, post.v[7].w);
        }
        if post.v[8].w > 0.0 {
            let trail = vec2f(post.v[8].w, 0.0);
            let smear = hdr * 0.50
                      + textureSampleLevel(postTex0, postSampler, uv - trail, 0.0).rgb * 0.35
                      + textureSampleLevel(postTex0, postSampler, uv - trail * 2.0, 0.0).rgb * 0.15;
            let weights = vec3f(0.2126, 0.7152, 0.0722);
            let hereY = dot(hdr, weights);
            let smearY = dot(smear, weights);
            if smearY > 1.0e-4 {
                hdr = mix(hdr, smear * (hereY / smearY), 0.55);
            }
        }
        if post.v[11].z > 0.0 && post.v[12].x > 0.0 && uv.y > 1.0 - post.v[12].x {
            // Soft noisy VHS head-switch tracking strip along the bottom edge.
            let band = (uv.y - (1.0 - post.v[12].x)) / post.v[12].x;
            let gx = i32(floor(uv.x * 180.0));
            let gy = i32(floor(uv.y * post.v[12].z * 2.0));
            let n = hash3i(vec3i(gx, gy, i32(post.v[15].x) * 5 + 19));
            let snow = smoothstep(0.15, 0.95, band) * (0.20 + 0.30 * n);
            let yLuma = dot(hdr, vec3f(0.2126, 0.7152, 0.0722));
            hdr = mix(hdr, vec3f(yLuma * (0.65 + 0.70 * n) + 0.04 * n), snow);
        }
        if post.v[12].w > 0.0 {
            // Aperture correction: each pixel is pushed away from the mean of the two a
            // little way along its line, in proportion to its own brightness, so that an edge
            // overshoots on both sides.
            let weights = vec3f(0.2126, 0.7152, 0.0722);
            let aside = vec2f(2.0 * texel.x, 0.0);
            let here = dot(hdr, weights);
            let sides = 0.5 * (dot(textureSampleLevel(postTex0, postSampler, uv - aside, 0.0).rgb, weights)
                                    + dot(textureSampleLevel(postTex0, postSampler, uv + aside, 0.0).rgb, weights));
            hdr *= 1.0 + post.v[12].w * (here - sides) / max(here + sides, 1.0e-4);
        }
    }
    if post.v[0].z > 0.0 {
        // Unsharp mask against the four neighbours, held within their range so that it
        // steepens an edge without ringing past either side of it.
        let n = textureSampleLevel(postTex0, postSampler, uv - vec2f(0.0, texel.y), 0.0).rgb;
        let s = textureSampleLevel(postTex0, postSampler, uv + vec2f(0.0, texel.y), 0.0).rgb;
        let w = textureSampleLevel(postTex0, postSampler, uv - vec2f(texel.x, 0.0), 0.0).rgb;
        let e = textureSampleLevel(postTex0, postSampler, uv + vec2f(texel.x, 0.0), 0.0).rgb;
        let lo = min(hdr, min(min(n, s), min(w, e)));
        let hi = max(hdr, max(max(n, s), max(w, e)));
        hdr = clamp(hdr + (hdr - (n + s + w + e) * 0.25) * post.v[0].z, lo, hi);
    }
    if post.v[0].w > 0.0 {
        let blurred = textureSampleLevel(postTex2, postSampler, uv, 0.0);
        hdr = mix(hdr, blurred.rgb, smoothstep(0.0, post.v[0].w, blurred.a));
    }
    let exposure = exposureOf(postTex3, post.v[2], post.v[3]);
    let bloom = textureSampleLevel(postTex1, postSampler, uv, 0.0).rgb;
    var bloomAdd = bloom * (vec3f(post.v[0].x) + post.v[10].rgb);
    // Bound accumulated bloom so crowded emitters stay readable; diffusion lenses (scene < 1)
    // carry part of the scene itself in the bloom chain and keep a wider ceiling.
    let bloomCap = select(0.72, 2.0, post.v[0].y < 0.99);
    let bloomPeak = max(bloomAdd.r, max(bloomAdd.g, bloomAdd.b));
    bloomAdd *= bloomCap / (bloomCap + bloomPeak);
    var color = hdr * (exposure * post.v[0].y) + bloomAdd;

    // Split tone: shadows take one tint and highlights another.
    let luma = dot(color, vec3f(0.2126, 0.7152, 0.0722));
    color *= mix(post.v[5].rgb, post.v[6].rgb, smoothstep(0.15, 0.95, luma));

    // The vignette darkens by the distance from the middle of the view, which is 1 at the
    // corners, and belongs to the lens: the weave and the tape do not move it.
    let wide = mix(1.0, across, post.v[10].w);
    let off = (in.uv - vec2f(0.5)) * vec2f(wide, 1.0);
    color *= 1.0 - optics.z * pow(dot(off, off) / (0.25 * (wide * wide + 1.0)), optics.w * 0.5);

    let radiance = max(color, vec3f(0.0));
    let curve = post.v[3].z;
    var mapped: vec3f;
    if curve <= 0.0 {
        // Hue-preserving highlight shoulder before ACES so bright emitters roll off into
        // saturated colour instead of clipping to flat white.
        let peak = max(radiance.r, max(radiance.g, radiance.b));
        var rolled = radiance;
        if peak > 0.65 {
            let excess = peak - 0.65;
            rolled *= (0.65 + excess / (1.0 + excess / 1.5)) / peak;
        }
        mapped = aces(rolled);
    } else if curve >= 1.0 {
        mapped = agx(radiance);
    } else {
        let peak = max(radiance.r, max(radiance.g, radiance.b));
        var rolled = radiance;
        if peak > 0.65 {
            let excess = peak - 0.65;
            rolled *= (0.65 + excess / (1.0 + excess / 1.5)) / peak;
        }
        mapped = mix(aces(rolled), agx(radiance), curve);
    }

    var encoded = (srgb(mapped) - post.v[5].w) / (post.v[6].w - post.v[5].w);
    // Compress silver highlights before the white point can flatten them.
    if (post.v[4].w > 0.85) {
        let excess = max(encoded - 0.84, vec3f(0.0));
        encoded -= smoothstep(0.85, 1.0, post.v[4].w) * excess * excess / (0.16 + excess);
    }
    encoded = clamp(encoded, vec3f(0.0), vec3f(1.0));
    var liftMask = 1.0 - encoded;
    if (post.v[0].y < 0.99) {
        liftMask *= smoothstep(vec3f(0.06), vec3f(0.32), encoded);
    }
    if (post.v[4].w > 0.0) {
        let shadows = smoothstep(vec3f(0.0), vec3f(0.035), encoded) * (1.0 - smoothstep(vec3f(0.08), vec3f(0.32), encoded));
        liftMask = mix(liftMask, shadows, smoothstep(0.0, 0.85, post.v[4].w));
    }
    encoded += post.v[7].rgb * liftMask;
    if post.v[3].w != 1.0 {
        encoded = pow(encoded, vec3f(post.v[3].w));
    }
    // Contrast is an S-curve through black, middle grey and white, so it never clips.
    if post.v[4].x != 1.0 {
        encoded = mix(0.5 * pow(2.0 * encoded, vec3f(post.v[4].x)),
                      1.0 - 0.5 * pow(2.0 - 2.0 * encoded, vec3f(post.v[4].x)), step(vec3f(0.5), encoded));
    }
    let grey = dot(encoded, vec3f(0.299, 0.587, 0.114));
    let chroma = max(encoded.r, max(encoded.g, encoded.b)) - min(encoded.r, min(encoded.g, encoded.b));
    encoded = mix(vec3f(grey), encoded, post.v[4].y * (1.0 + post.v[4].z * (1.0 - chroma)));
    encoded = mix(encoded, grey * post.v[8].rgb, post.v[4].w);
    // Vibrance can push a single channel out of gamut after the tone curve.
    if (post.v[0].y < 1.0) {
        let excess = max(encoded - 0.82, vec3f(0.0));
        encoded -= smoothstep(0.0, 0.19, 1.0 - post.v[0].y) * excess * excess / (0.18 + excess);
    }

    let dither = (hash3i(vec3i(i32(in.pos.x), i32(in.pos.y), 0)) - 0.5) * (1.0 / 255.0);
    encoded = clamp(encoded + vec3f(dither), vec3f(0.0), vec3f(1.0));
    if post.v[1].x > 0.5 {
        return vec4f(encoded, dot(encoded, vec3f(0.299, 0.587, 0.114)));
    }
    return vec4f(filmSurface(encoded, in.uv, in.pos.xy), 1.0);
}
