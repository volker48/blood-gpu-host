
// How far each step of FXAA's search along an edge moves, in texels: quality preset 29.
const FXAA_STEPS = array<f32, 12>(1.0, 1.0, 1.0, 1.0, 1.0, 1.5, 2.0, 2.0, 2.0, 2.0, 4.0, 8.0);

fn fxaaLuma(uv: vec2f) -> f32 {
    return textureSampleLevel(postTex0, postSampler, uv, 0.0).a;
}

// PostProgram.Fxaa: FXAA 3.11 (Timothy Lottes), quality path, of source 0, an encoded image
// with its luma in alpha. A pixel with enough local contrast finds which way the edge
// through it runs, walks along the edge both ways until it ends, and from where the pixel
// sits on that span shifts its lookup across the edge. Contrast with the 3x3 average also
// shifts it, which softens features smaller than a pixel.
// filmSurface goes over the filtered picture, so that grain is neither smeared nor taken
// for an edge.
// v[0]: xy = texel size of source 0.
// v[1]: x = sub-pixel removal, y = edge threshold, z = least edge threshold.
// v[13] to v[15]: as filmSurface takes them.
@fragment fn fxaa_fragment(in: PostOut) -> @location(0) vec4f {
    let texel = post.v[0].xy;
    let tune = post.v[1];
    var posM = in.uv;
    let rgbyM = textureSampleLevel(postTex0, postSampler, posM, 0.0);
    let lumaM = rgbyM.a;
    var lumaS = fxaaLuma(posM + vec2f(0.0, 1.0) * texel);
    let lumaE = fxaaLuma(posM + vec2f(1.0, 0.0) * texel);
    var lumaN = fxaaLuma(posM + vec2f(0.0, -1.0) * texel);
    let lumaW = fxaaLuma(posM + vec2f(-1.0, 0.0) * texel);
    let rangeMax = max(max(lumaN, lumaW), max(lumaE, max(lumaS, lumaM)));
    let rangeMin = min(min(lumaN, lumaW), min(lumaE, min(lumaS, lumaM)));
    let range = rangeMax - rangeMin;
    if range < max(tune.z, rangeMax * tune.y) { return vec4f(filmSurface(rgbyM.rgb, in.uv, in.pos.xy), 1.0); }

    let lumaNW = fxaaLuma(posM + vec2f(-1.0, -1.0) * texel);
    let lumaSE = fxaaLuma(posM + vec2f(1.0, 1.0) * texel);
    let lumaNE = fxaaLuma(posM + vec2f(1.0, -1.0) * texel);
    let lumaSW = fxaaLuma(posM + vec2f(-1.0, 1.0) * texel);
    let lumaNS = lumaN + lumaS;
    let lumaWE = lumaW + lumaE;
    let lumaNESE = lumaNE + lumaSE;
    let lumaNWNE = lumaNW + lumaNE;
    let lumaNWSW = lumaNW + lumaSW;
    let lumaSWSE = lumaSW + lumaSE;
    let edgeHorz = abs(lumaNWSW - 2.0 * lumaW) + abs(lumaNS - 2.0 * lumaM) * 2.0 + abs(lumaNESE - 2.0 * lumaE);
    let edgeVert = abs(lumaSWSE - 2.0 * lumaS) + abs(lumaWE - 2.0 * lumaM) * 2.0 + abs(lumaNWNE - 2.0 * lumaN);
    let horzSpan = edgeHorz >= edgeVert;
    let subpixA = (lumaNS + lumaWE) * 2.0 + lumaNWSW + lumaNESE;
    let subpixC = clamp(abs(subpixA * (1.0 / 12.0) - lumaM) / range, 0.0, 1.0);

    // From here N and S are the two neighbours across the edge, whichever way it runs.
    if !horzSpan {
        lumaN = lumaW;
        lumaS = lumaE;
    }
    var lengthSign = select(texel.x, texel.y, horzSpan);
    let gradientN = lumaN - lumaM;
    let gradientS = lumaS - lumaM;
    let pairN = abs(gradientN) >= abs(gradientS);
    let gradientScaled = max(abs(gradientN), abs(gradientS)) * 0.25;
    if pairN { lengthSign = -lengthSign; }
    let lumaNN = select(lumaS, lumaN, pairN) + lumaM;

    var posB = posM;
    if horzSpan {
        posB.y += lengthSign * 0.5;
    } else {
        posB.x += lengthSign * 0.5;
    }
    let offNP = select(vec2f(0.0, texel.y), vec2f(texel.x, 0.0), horzSpan);
    var steps = FXAA_STEPS;
    var posN = posB - offNP * FXAA_STEPS[0];
    var posP = posB + offNP * FXAA_STEPS[0];
    var lumaEndN = fxaaLuma(posN) - lumaNN * 0.5;
    var lumaEndP = fxaaLuma(posP) - lumaNN * 0.5;
    var doneN = abs(lumaEndN) >= gradientScaled;
    var doneP = abs(lumaEndP) >= gradientScaled;
    if !doneN { posN -= offNP * FXAA_STEPS[1]; }
    if !doneP { posP += offNP * FXAA_STEPS[1]; }
    for (var i = 2; i < 12 && !(doneN && doneP); i++) {
        if !doneN { lumaEndN = fxaaLuma(posN) - lumaNN * 0.5; }
        if !doneP { lumaEndP = fxaaLuma(posP) - lumaNN * 0.5; }
        doneN = abs(lumaEndN) >= gradientScaled;
        doneP = abs(lumaEndP) >= gradientScaled;
        if !doneN { posN -= offNP * steps[i]; }
        if !doneP { posP += offNP * steps[i]; }
    }

    let dstN = select(posM.y - posN.y, posM.x - posN.x, horzSpan);
    let dstP = select(posP.y - posM.y, posP.x - posM.x, horzSpan);
    let lumaMLTZero = lumaM - lumaNN * 0.5 < 0.0;
    let goodSpan = (select(lumaEndP, lumaEndN, dstN < dstP) < 0.0) != lumaMLTZero;
    let pixelOffset = select(0.0, 0.5 - min(dstN, dstP) / (dstP + dstN), goodSpan);
    let subpixF = (3.0 - 2.0 * subpixC) * subpixC * subpixC;
    let shift = max(pixelOffset, subpixF * subpixF * tune.x) * lengthSign;
    if horzSpan {
        posM.y += shift;
    } else {
        posM.x += shift;
    }
    return vec4f(filmSurface(textureSampleLevel(postTex0, postSampler, posM, 0.0).rgb, in.uv, in.pos.xy), 1.0);
}
