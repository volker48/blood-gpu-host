
// Indirect light at a surface point.
struct GiLight {
    // Irradiance / PI on the surface: the baked volume plus the light of the placed items.
    diffuse: vec3f,
    // How much of the studio the room leaves visible along the reflection, 0..1.
    envOcclusion: f32,
    // The probe the diffuse light was rebuilt from, a colour channel each.
    r: vec4f,
    g: vec4f,
    b: vec4f,
}

// Radiance arriving from `dir`, as far as an L1 probe tells: a soft mirror image of the room
// for a rough surface. This is the probe's linear reconstruction, L0 / 4 + 3/4 L1 . dir, with
// the L1 term eased by the 2/3 a cosine lobe's width costs it.
fn giAlong(gi: GiLight, dir: vec3f) -> vec3f {
    let toward = vec4f(0.25, dir * 0.5);
    return max(vec3f(dot(gi.r, toward), dot(gi.g, toward), dot(gi.b, toward)), vec3f(0.0));
}

// `Ng` is the geometric normal, `N` the shading normal and `R` the direction the surface's
// smoothest layer mirrors. The baked volume is read a little way off the surface, so that a wall or a shelf board
// takes the light of the side it faces and not of what lies behind it. The probes are L1
// spherical harmonics [L0, L1x, L1y, L1z], one colour channel to a texture.
fn sampleGi(world: vec3f, Ng: vec3f, N: vec3f, R: vec3f) -> GiLight {
    let uvw = (world + Ng * 0.3 - scene.giBakeOrigin.xyz) * scene.giBakeInvExtent.xyz;
    var r = textureSampleLevel(giBakedR, giSampler, uvw, 0.0) * scene.giBakeOrigin.w;
    var g = textureSampleLevel(giBakedG, giSampler, uvw, 0.0) * scene.giBakeOrigin.w;
    var b = textureSampleLevel(giBakedB, giSampler, uvw, 0.0) * scene.giBakeOrigin.w;
    // The room hides the studio from a reflection by as much as the baked volume holds less
    // light along it than open space does. L0 + dot(L1, R) weighs the light by how far it
    // comes from the side R points to and is never negative, because |L1| <= L0. Green
    // stands in for luminance.
    let along = vec4f(1.0, R);
    let envOcclusion = clamp(dot(g, along) / dot(scene.giOpen, along), 0.0, 1.0);
    // Beyond the rear probes, the tray room's wall inherits the tint of
    // the wood inside the case. Fade the clamped sample towards its own
    // luminance over one cell, preserving every SH moment of luminance.
    if scene.giBakeInvExtent.w > 0.0 {
        let rear = 1.0 - smoothstep(0.25, 1.25, uvw.z * f32(textureDimensions(giBakedG, 0).z));
        let neutral = scene.giBakeInvExtent.w * rear;
        let grey = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        r = mix(r, grey, neutral);
        g = mix(g, grey, neutral);
        b = mix(b, grey, neutral);
    }
    // The items' probes fade out past their grid, so that its edge probes do not reach forever.
    let t = (world - scene.giOrigin.xyz) * scene.giInvExtent.xyz;
    let outside = max(abs(t - vec3f(0.5)) - vec3f(0.5), vec3f(0.0));
    let weight = scene.giOrigin.w * exp(-dot(outside, outside) * 8.0);
    if weight > 0.001 {
        let dynUvw = t * scene.giDynScale.xyz + scene.giDynBias.xyz;
        r += textureSampleLevel(giDynR, giSampler, dynUvw, 0.0) * weight;
        g += textureSampleLevel(giDynG, giSampler, dynUvw, 0.0) * weight;
        b += textureSampleLevel(giDynB, giSampler, dynUvw, 0.0) * weight;
    }
    // Downward-facing horizontal undersides (such as shelf boards) receive only
    // upward indirect bounce, which staging exaggerates for walls and props. Attenuate
    // flat undersides while keeping curved object bottoms and levelled (--without gi)
    // probes untouched.
    let dirShare = clamp(length(g.yzw) / max(g.x, 1.0e-4), 0.0, 1.0);
    let down = clamp(-Ng.y, 0.0, 1.0);
    let underAtten = mix(1.0, 0.28, down * down * smoothstep(0.0, 0.15, dirShare));
    var diffuse = vec3f(evalShChannel(r, N), evalShChannel(g, N), evalShChannel(b, N)) * underAtten;
    // Picture light returns through the lower openings. Measure the
    // recess from the same case bounds that block the direct wash.
    if shadePicture && scene.pictureColor.w > 0.5 && scene.giInvExtent.w > 0.0 {
        let side = select(1u, 0u, world.x < 0.0);
        let lo = scene.pictureBlockerMin[side].xyz;
        let hi = scene.pictureBlockerMax[side].xyz;
        if all(world > lo) && all(world < hi) {
            let local = (world - lo) / (hi - lo);
            let opening = smoothstep(0.0, 0.04, min(local.x, 1.0 - local.x));
            let rows = smoothstep(0.0, 0.03, local.y) * (1.0 - smoothstep(0.32, 0.62, local.y));
            let recess = 1.0 - smoothstep(0.30, 1.0, local.z);
            diffuse += vec3f(0.82, 1.0, 1.08) * (scene.giInvExtent.w * opening * rows * recess);
        }
    }
    return GiLight(diffuse, envOcclusion, r, g, b);
}
