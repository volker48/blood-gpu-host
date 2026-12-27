
// Intersect the reflected ray with the stage box and look back from the
// capture eye at (0, 5, 3.5). The seven mips are uniform in roughness.
fn roomReflection(world: vec3f, ray: vec3f, rough: f32) -> vec3f {
    let p = world - vec3f(0.0, 7.5, 6.0);
    let reach = (vec3f(12.0, 7.5, 9.0) - sign(ray) * p) / max(abs(ray), vec3f(0.0001));
    let projected = world - vec3f(0.0, 5.0, 3.5) + ray * max(0.0, min(reach.x, min(reach.y, reach.z)));
    let encoded = textureSampleLevel(environment, surfaceSampler, projected, rough * 6.0).rgb;
    return encoded * encoded * 9.0;
}

// The share of a hemisphere of uniform light a GGX lobe of reflectance f0 returns toward the
// eye is f0 * x + y: gpu_host.env_brdf_lookup, from the table in layer SURFACE_ENV_BRDF, 8,
// whose texel centres span roughness and the square root of the cosine, with the square root
// of the bias in green.
fn envBrdf(rough: f32, NdotV: f32) -> vec2f {
    let at = clamp(vec2f(rough, sqrt(max(NdotV, 0.0))), vec2f(0.0), vec2f(1.0)) * (255.0 / 256.0) + 0.5 / 256.0;
    let t = textureSampleLevel(surfaceTex, surfaceSampler, at, 8, 0.0);
    return vec2f(t.x, t.y * t.y);
}

// What every light needs of the surface and the view.
struct Lobes {
    N: vec3f,
    V: vec3f,
    NdotV: f32,
    F0: vec3f,
    // GGX alpha squared of the base lobe, and the view's half of its Smith visibility.
    a2: f32,
    visV: f32,
    // Diffuse light reaches wrap of the way round the body, spread over the wider reach it
    // lights: gpu_host.wrapped_diffuse.
    wrap: f32,
    spread: f32,
    // The clear coat: its normal, strength and alpha squared. Strength 0 for none.
    Nc: vec3f,
    coat: f32,
    coatA2: f32,
    // A fabric's sheen and the alpha of its Charlie lobe. Strength 0 for none.
    sheen: f32,
    sheenAlpha: f32,
    // What the layers above leave of the diffuse light, of the base lobe and of the sheen,
    // with each one's own colour.
    diffuse: vec3f,
    specular: vec3f,
    sheenTint: vec3f,
    // The inverse of the radiance from which a light gives the surface a highlight.
    perHighlight: f32,
    // Whether any light gives the surface more than diffuse light.
    lobed: bool,
}

// Light gathered from the lights.
struct Lit {
    // What the lights shed on the diffuse layer, before its colour.
    irradiance: vec3f,
    // Everything else but the base lobe.
    color: vec3f,
    // The base lobe, which a see-through surface's opacity rises with.
    shine: vec3f,
}

// Schlick's weight of the reflectance at grazing incidence: gpu_host.schlick_weight.
fn schlickWeight(VdotH: f32) -> f32 {
    let f = max(1.0 - VdotH, 0.0);
    let f2 = f * f;
    return f2 * f2 * f;
}

// GGX distribution times height-correlated Smith visibility times the cosine to the light:
// gpu_host.ggx_distribution and smith_visibility.
fn ggxLobe(NdotH: f32, NdotL: f32, NdotV: f32, visV: f32, a2: f32) -> f32 {
    let d = NdotH * NdotH * (a2 - 1.0) + 1.0;
    let D = a2 / (3.14159265 * d * d);
    let vis = 0.5 / (NdotL * visV + NdotV * sqrt(NdotL * NdotL * (1.0 - a2) + a2));
    return D * vis * NdotL;
}

// What the base lobe returns of a light of unit radiance from L, cosine included.
fn baseSpec(b: Lobes, L: vec3f) -> vec3f {
    let NdotL = dot(b.N, L);
    if NdotL <= 0.0 { return vec3f(0.0); }
    let H = normalize(L + b.V);
    let fw = schlickWeight(dot(b.V, H));
    return (b.F0 + (1.0 - b.F0) * fw) * ggxLobe(max(dot(b.N, H), 0.0), NdotL, b.NdotV, b.visV, b.a2);
}

// Adds a light of `radiance` from the unit direction L to every layer of the surface. The
// diffuse layer's share is gathered as irradiance, which the caller colours once the lights
// are in. A light too dim to show in the surface's smoothest lobe adds no highlight, and comes
// to its whole highlight at twice that radiance.
fn addLight(lit: ptr<function, Lit>, b: Lobes, L: vec3f, radiance: vec3f) {
    let NdotL = dot(b.N, L);
    (*lit).irradiance += radiance * (max(NdotL + b.wrap, 0.0) * b.spread);
    if (!shadeLobes && !shadeSheen) || !b.lobed { return; }
    let NcdotL = dot(b.Nc, L);
    if NdotL <= 0.0 && (!shadeCoat || b.coat <= 0.0 || NcdotL <= 0.0) { return; }
    var highlight = 0.0;
    if shadeLobes { highlight = clamp(max(radiance.r, max(radiance.g, radiance.b)) * b.perHighlight - 1.0, 0.0, 1.0); }
    if highlight > 0.0 || (shadeSheen && b.sheen > 0.0) {
        let H = normalize(L + b.V);
        let VdotH = max(dot(b.V, H), 0.0);
        let fw = schlickWeight(VdotH);
        var sum = vec3f(0.0);
        if NdotL > 0.0 {
            let NdotH = max(dot(b.N, H), 0.0);
            if shadeLobes {
                let lobe = ggxLobe(NdotH, NdotL, b.NdotV, b.visV, b.a2) * highlight;
                (*lit).shine += radiance * (b.specular * (b.F0 + (1.0 - b.F0) * fw) * lobe);
            }
            if shadeSheen && b.sheen > 0.0 {
                // Charlie distribution with Neubelt's visibility: gpu_host.charlie_distribution.
                let inv = 1.0 / b.sheenAlpha;
                let D = (2.0 + inv) * pow(max(1.0 - NdotH * NdotH, 0.0), inv * 0.5) * 0.15915494;
                sum += b.sheenTint * (D * NdotL / (4.0 * (NdotL + b.NdotV - NdotL * b.NdotV)));
            }
        }
        if shadeCoat && b.coat > 0.0 && NcdotL > 0.0 {
            let NcdotH = max(dot(b.Nc, H), 0.0);
            let d = NcdotH * NcdotH * (b.coatA2 - 1.0) + 1.0;
            // Kelemen's visibility, which a smooth film is close to.
            let lobe = b.coatA2 / (3.14159265 * d * d) * 0.25 / max(VdotH * VdotH, 0.01);
            (*lit).shine += radiance * ((0.04 + 0.96 * fw) * lobe * NcdotL * b.coat * highlight);
        }
        (*lit).color += radiance * sum;
    }
}
