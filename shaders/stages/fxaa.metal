
// How far each step of FXAA's search along an edge moves, in texels: quality preset 29.
constant float FXAA_STEPS[12] = { 1.0, 1.0, 1.0, 1.0, 1.0, 1.5, 2.0, 2.0, 2.0, 2.0, 4.0, 8.0 };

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
fragment float4 fxaa_fragment(PostOut in [[stage_in]],
                              texture2d<float> src [[texture(0)]],
                              sampler lin [[sampler(0)]],
                              constant PostParams& post [[buffer(0)]]) {
    const auto texel = post.v[0].xy;
    const auto tune = post.v[1];
    auto posM = in.uv;
    const auto rgbyM = src.sample(lin, posM, level(0.0));
    const auto lumaM = rgbyM.a;
    auto lumaS = src.sample(lin, posM + float2(0.0, 1.0) * texel, level(0.0)).a;
    const auto lumaE = src.sample(lin, posM + float2(1.0, 0.0) * texel, level(0.0)).a;
    auto lumaN = src.sample(lin, posM + float2(0.0, -1.0) * texel, level(0.0)).a;
    const auto lumaW = src.sample(lin, posM + float2(-1.0, 0.0) * texel, level(0.0)).a;
    const auto rangeMax = max(max(lumaN, lumaW), max(lumaE, max(lumaS, lumaM)));
    const auto rangeMin = min(min(lumaN, lumaW), min(lumaE, min(lumaS, lumaM)));
    const auto range = rangeMax - rangeMin;
    if (range < max(tune.z, rangeMax * tune.y)) { return float4(filmSurface(rgbyM.rgb, in.uv, in.position.xy, post), 1.0); }

    const auto lumaNW = src.sample(lin, posM + float2(-1.0, -1.0) * texel, level(0.0)).a;
    const auto lumaSE = src.sample(lin, posM + float2(1.0, 1.0) * texel, level(0.0)).a;
    const auto lumaNE = src.sample(lin, posM + float2(1.0, -1.0) * texel, level(0.0)).a;
    const auto lumaSW = src.sample(lin, posM + float2(-1.0, 1.0) * texel, level(0.0)).a;
    const auto lumaNS = lumaN + lumaS;
    const auto lumaWE = lumaW + lumaE;
    const auto lumaNESE = lumaNE + lumaSE;
    const auto lumaNWNE = lumaNW + lumaNE;
    const auto lumaNWSW = lumaNW + lumaSW;
    const auto lumaSWSE = lumaSW + lumaSE;
    const auto edgeHorz = abs(lumaNWSW - 2.0 * lumaW) + abs(lumaNS - 2.0 * lumaM) * 2.0 + abs(lumaNESE - 2.0 * lumaE);
    const auto edgeVert = abs(lumaSWSE - 2.0 * lumaS) + abs(lumaWE - 2.0 * lumaM) * 2.0 + abs(lumaNWNE - 2.0 * lumaN);
    const auto horzSpan = edgeHorz >= edgeVert;
    const auto subpixA = (lumaNS + lumaWE) * 2.0 + lumaNWSW + lumaNESE;
    const auto subpixC = clamp(abs(subpixA * (1.0 / 12.0) - lumaM) / range, 0.0, 1.0);

    // From here N and S are the two neighbours across the edge, whichever way it runs.
    if (!horzSpan) {
        lumaN = lumaW;
        lumaS = lumaE;
    }
    auto lengthSign = horzSpan ? texel.y : texel.x;
    const auto gradientN = lumaN - lumaM;
    const auto gradientS = lumaS - lumaM;
    const auto pairN = abs(gradientN) >= abs(gradientS);
    const auto gradientScaled = max(abs(gradientN), abs(gradientS)) * 0.25;
    if (pairN) { lengthSign = -lengthSign; }
    const auto lumaNN = (pairN ? lumaN : lumaS) + lumaM;

    auto posB = posM;
    if (horzSpan) {
        posB.y += lengthSign * 0.5;
    } else {
        posB.x += lengthSign * 0.5;
    }
    const auto offNP = horzSpan ? float2(texel.x, 0.0) : float2(0.0, texel.y);
    auto posN = posB - offNP * FXAA_STEPS[0];
    auto posP = posB + offNP * FXAA_STEPS[0];
    auto lumaEndN = src.sample(lin, posN, level(0.0)).a - lumaNN * 0.5;
    auto lumaEndP = src.sample(lin, posP, level(0.0)).a - lumaNN * 0.5;
    auto doneN = abs(lumaEndN) >= gradientScaled;
    auto doneP = abs(lumaEndP) >= gradientScaled;
    if (!doneN) { posN -= offNP * FXAA_STEPS[1]; }
    if (!doneP) { posP += offNP * FXAA_STEPS[1]; }
    for (int i = 2; i < 12 && !(doneN && doneP); i++) {
        if (!doneN) { lumaEndN = src.sample(lin, posN, level(0.0)).a - lumaNN * 0.5; }
        if (!doneP) { lumaEndP = src.sample(lin, posP, level(0.0)).a - lumaNN * 0.5; }
        doneN = abs(lumaEndN) >= gradientScaled;
        doneP = abs(lumaEndP) >= gradientScaled;
        if (!doneN) { posN -= offNP * FXAA_STEPS[i]; }
        if (!doneP) { posP += offNP * FXAA_STEPS[i]; }
    }

    const auto dstN = horzSpan ? posM.x - posN.x : posM.y - posN.y;
    const auto dstP = horzSpan ? posP.x - posM.x : posP.y - posM.y;
    const auto lumaMLTZero = lumaM - lumaNN * 0.5 < 0.0;
    const auto goodSpan = ((dstN < dstP ? lumaEndN : lumaEndP) < 0.0) != lumaMLTZero;
    const auto pixelOffset = goodSpan ? 0.5 - min(dstN, dstP) / (dstP + dstN) : 0.0;
    const auto subpixF = (3.0 - 2.0 * subpixC) * subpixC * subpixC;
    const auto shift = max(pixelOffset, subpixF * subpixF * tune.x) * lengthSign;
    if (horzSpan) {
        posM.y += shift;
    } else {
        posM.x += shift;
    }
    return float4(filmSurface(src.sample(lin, posM, level(0.0)).rgb, in.uv, in.position.xy, post), 1.0);
}
