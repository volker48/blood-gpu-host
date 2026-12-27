
// TEX_SURFACE and its repeating trilinear sampler.
struct SurfaceMaps {
    texture2d_array<float> layers;
    sampler repeating;
    texturecube<float> environment;
};

// Intersect the reflected ray with the stage box and look back from the
// capture eye at (0, 5, 3.5). The seven mips are uniform in roughness.
float3 roomReflection(float3 world, float3 ray, float rough, SurfaceMaps maps) {
    const auto p = world - float3(0.0, 7.5, 6.0);
    const auto reach = (float3(12.0, 7.5, 9.0) - sign(ray) * p) / max(abs(ray), float3(0.0001));
    const auto projected = world - float3(0.0, 5.0, 3.5) + ray * max(0.0, min(reach.x, min(reach.y, reach.z)));
    const auto encoded = maps.environment.sample(maps.repeating, projected, level(rough * 6.0)).rgb;
    return encoded * encoded * 9.0;
}

// The share of a hemisphere of uniform light a GGX lobe of reflectance f0 returns toward the
// eye is f0 * x + y: gpu_host.env_brdf_lookup, from the table in layer SURFACE_ENV_BRDF, 8,
// whose texel centres span roughness and the square root of the cosine, with the square root
// of the bias in green.
float2 envBrdf(float rough, float NdotV, SurfaceMaps maps) {
    const auto at = clamp(float2(rough, sqrt(max(NdotV, 0.0))), float2(0.0), float2(1.0)) * (255.0 / 256.0) + 0.5 / 256.0;
    const auto t = maps.layers.sample(maps.repeating, at, 8, level(0.0));
    return float2(t.x, t.y * t.y);
}

// What every light needs of the surface and the view.
struct Lobes {
    float3 N;
    float3 V;
    float NdotV;
    float3 F0;
    // GGX alpha squared of the base lobe, and the view's half of its Smith visibility.
    float a2;
    float visV;
    // Diffuse light reaches wrap of the way round the body, spread over the wider reach it
    // lights: gpu_host.wrapped_diffuse.
    float wrap;
    float spread;
    // The clear coat: its normal, strength and alpha squared. Strength 0 for none.
    float3 Nc;
    float coat;
    float coatA2;
    // A fabric's sheen and the alpha of its Charlie lobe. Strength 0 for none.
    float sheen;
    float sheenAlpha;
    // What the layers above leave of the diffuse light, of the base lobe and of the sheen,
    // with each one's own colour.
    float3 diffuse;
    float3 specular;
    float3 sheenTint;
    // The inverse of the radiance from which a light gives the surface a highlight.
    float perHighlight;
    // Whether any light gives the surface more than diffuse light.
    bool lobed;
};

// Light gathered from the lights.
struct Lit {
    // What the lights shed on the diffuse layer, before its colour.
    float3 irradiance;
    // Everything else but the base lobe.
    float3 color;
    // The base lobe, which a see-through surface's opacity rises with.
    float3 shine;
};

// Schlick's weight of the reflectance at grazing incidence: gpu_host.schlick_weight.
float schlickWeight(float VdotH) {
    const auto f = max(1.0 - VdotH, 0.0);
    const auto f2 = f * f;
    return f2 * f2 * f;
}

// GGX distribution times height-correlated Smith visibility times the cosine to the light:
// gpu_host.ggx_distribution and smith_visibility.
float ggxLobe(float NdotH, float NdotL, float NdotV, float visV, float a2) {
    const auto d = NdotH * NdotH * (a2 - 1.0) + 1.0;
    const auto D = a2 / (3.14159265 * d * d);
    const auto vis = 0.5 / (NdotL * visV + NdotV * sqrt(NdotL * NdotL * (1.0 - a2) + a2));
    return D * vis * NdotL;
}

// What the base lobe returns of a light of unit radiance from L, cosine included.
float3 baseSpec(Lobes b, float3 L) {
    const auto NdotL = dot(b.N, L);
    if (NdotL <= 0.0) { return float3(0.0); }
    const auto H = normalize(L + b.V);
    const auto fw = schlickWeight(dot(b.V, H));
    return (b.F0 + (1.0 - b.F0) * fw) * ggxLobe(max(dot(b.N, H), 0.0), NdotL, b.NdotV, b.visV, b.a2);
}

// Adds a light of `radiance` from the unit direction L to every layer of the surface. The
// diffuse layer's share is gathered as irradiance, which the caller colours once the lights
// are in. A light too dim to show in the surface's smoothest lobe adds no highlight, and comes
// to its whole highlight at twice that radiance.
void addLight(thread Lit& lit, Lobes b, float3 L, float3 radiance) {
    const auto NdotL = dot(b.N, L);
    lit.irradiance += radiance * (max(NdotL + b.wrap, 0.0) * b.spread);
    if ((!shadeLobes && !shadeSheen) || !b.lobed) { return; }
    const auto NcdotL = dot(b.Nc, L);
    if (NdotL <= 0.0 && (!shadeCoat || b.coat <= 0.0 || NcdotL <= 0.0)) { return; }
    const auto highlight = shadeLobes ? clamp(max(radiance.r, max(radiance.g, radiance.b)) * b.perHighlight - 1.0, 0.0, 1.0) : 0.0;
    if (highlight > 0.0 || (shadeSheen && b.sheen > 0.0)) {
        const auto H = normalize(L + b.V);
        const auto VdotH = max(dot(b.V, H), 0.0);
        const auto fw = schlickWeight(VdotH);
        auto sum = float3(0.0);
        if (NdotL > 0.0) {
            const auto NdotH = max(dot(b.N, H), 0.0);
            if (shadeLobes) {
                const auto lobe = ggxLobe(NdotH, NdotL, b.NdotV, b.visV, b.a2) * highlight;
                lit.shine += radiance * (b.specular * (b.F0 + (1.0 - b.F0) * fw) * lobe);
            }
            if (shadeSheen && b.sheen > 0.0) {
                // Charlie distribution with Neubelt's visibility: gpu_host.charlie_distribution.
                const auto inv = 1.0 / b.sheenAlpha;
                const auto D = (2.0 + inv) * pow(max(1.0 - NdotH * NdotH, 0.0), inv * 0.5) * 0.15915494;
                sum += b.sheenTint * (D * NdotL / (4.0 * (NdotL + b.NdotV - NdotL * b.NdotV)));
            }
        }
        if (shadeCoat && b.coat > 0.0 && NcdotL > 0.0) {
            const auto NcdotH = max(dot(b.Nc, H), 0.0);
            const auto d = NcdotH * NcdotH * (b.coatA2 - 1.0) + 1.0;
            // Kelemen's visibility, which a smooth film is close to.
            const auto lobe = b.coatA2 / (3.14159265 * d * d) * 0.25 / max(VdotH * VdotH, 0.01);
            lit.shine += radiance * ((0.04 + 0.96 * fw) * lobe * NcdotL * b.coat * highlight);
        }
        lit.color += radiance * sum;
    }
}
