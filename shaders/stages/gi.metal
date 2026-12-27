
// The six GI volumes and their sampler: TEX_GI_R, _G, _B, then TEX_GI_DYN_R, _G, _B.
struct GiVolumes {
    texture3d<float> bakedR;
    texture3d<float> bakedG;
    texture3d<float> bakedB;
    texture3d<float> dynR;
    texture3d<float> dynG;
    texture3d<float> dynB;
    sampler linear;
};

// Indirect light at a surface point.
struct GiLight {
    // Irradiance / PI on the surface: the baked volume plus the light of the placed items.
    float3 diffuse;
    // How much of the studio the room leaves visible along the reflection, 0..1.
    float envOcclusion;
    // The probe the diffuse light was rebuilt from, a colour channel each.
    float4 r;
    float4 g;
    float4 b;
};

// Radiance arriving from `dir`, as far as an L1 probe tells: a soft mirror image of the room
// for a rough surface. This is the probe's linear reconstruction, L0 / 4 + 3/4 L1 . dir, with
// the L1 term eased by the 2/3 a cosine lobe's width costs it.
float3 giAlong(GiLight gi, float3 dir) {
    const auto toward = float4(0.25, dir * 0.5);
    return max(float3(dot(gi.r, toward), dot(gi.g, toward), dot(gi.b, toward)), float3(0.0));
}

// `Ng` is the geometric normal, `N` the shading normal and `R` the direction the surface's
// smoothest layer mirrors. The baked volume is read a little way off the surface, so that a wall or a shelf board
// takes the light of the side it faces and not of what lies behind it. The probes are L1
// spherical harmonics [L0, L1x, L1y, L1z], one colour channel to a texture.
GiLight sampleGi(float3 world, float3 Ng, float3 N, float3 R, constant SceneUniforms& scene, GiVolumes vol) {
    const auto uvw = (world + Ng * 0.3 - scene.giBakeOrigin.xyz) * scene.giBakeInvExtent.xyz;
    auto r = vol.bakedR.sample(vol.linear, uvw, level(0.0)) * scene.giBakeOrigin.w;
    auto g = vol.bakedG.sample(vol.linear, uvw, level(0.0)) * scene.giBakeOrigin.w;
    auto b = vol.bakedB.sample(vol.linear, uvw, level(0.0)) * scene.giBakeOrigin.w;
    GiLight gi;
    // The room hides the studio from a reflection by as much as the baked volume holds less
    // light along it than open space does. L0 + dot(L1, R) weighs the light by how far it
    // comes from the side R points to and is never negative, because |L1| <= L0. Green
    // stands in for luminance.
    const auto along = float4(1.0, R);
    gi.envOcclusion = clamp(dot(g, along) / dot(scene.giOpen, along), 0.0, 1.0);
    // Beyond the rear probes, the tray room's wall inherits the tint of
    // the wood inside the case. Fade the clamped sample towards its own
    // luminance over one cell, preserving every SH moment of luminance.
    if (scene.giBakeInvExtent.w > 0.0) {
        const auto rear = 1.0 - smoothstep(0.25, 1.25, uvw.z * float(vol.bakedG.get_depth()));
        const auto neutral = scene.giBakeInvExtent.w * rear;
        const auto grey = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        r = mix(r, grey, neutral);
        g = mix(g, grey, neutral);
        b = mix(b, grey, neutral);
    }
    // The items' probes fade out past their grid, so that its edge probes do not reach forever.
    const auto t = (world - scene.giOrigin.xyz) * scene.giInvExtent.xyz;
    const auto outside = max(abs(t - float3(0.5)) - float3(0.5), float3(0.0));
    const auto weight = scene.giOrigin.w * exp(-dot(outside, outside) * 8.0);
    if (weight > 0.001) {
        const auto dynUvw = t * scene.giDynScale.xyz + scene.giDynBias.xyz;
        r += vol.dynR.sample(vol.linear, dynUvw, level(0.0)) * weight;
        g += vol.dynG.sample(vol.linear, dynUvw, level(0.0)) * weight;
        b += vol.dynB.sample(vol.linear, dynUvw, level(0.0)) * weight;
    }
    gi.diffuse = float3(evalShChannel(r, N), evalShChannel(g, N), evalShChannel(b, N));
    // Downward-facing horizontal undersides (such as shelf boards) receive only
    // upward indirect bounce, which staging exaggerates for walls and props. Attenuate
    // flat undersides while keeping curved object bottoms and levelled (--without gi)
    // probes untouched.
    const auto dirShare = clamp(length(g.yzw) / max(g.x, 1.0e-4), 0.0, 1.0);
    const auto down = clamp(-Ng.y, 0.0, 1.0);
    gi.diffuse *= mix(1.0, 0.28, down * down * smoothstep(0.0, 0.15, dirShare));
    // Picture light returns through the lower openings. Measure the
    // recess from the same case bounds that block the direct wash.
    if (shadePicture && scene.pictureColor.w > 0.5 && scene.giInvExtent.w > 0.0) {
        const auto side = world.x < 0.0 ? 0 : 1;
        const auto lo = scene.pictureBlockerMin[side].xyz;
        const auto hi = scene.pictureBlockerMax[side].xyz;
        if (all(world > lo) && all(world < hi)) {
            const auto local = (world - lo) / (hi - lo);
            const auto opening = smoothstep(0.0, 0.04, min(local.x, 1.0 - local.x));
            const auto rows = smoothstep(0.0, 0.03, local.y) * (1.0 - smoothstep(0.32, 0.62, local.y));
            const auto recess = 1.0 - smoothstep(0.30, 1.0, local.z);
            gi.diffuse += float3(0.82, 1.0, 1.08) * (scene.giInvExtent.w * opening * rows * recess);
        }
    }
    gi.r = r;
    gi.g = g;
    gi.b = b;
    return gi;
}
