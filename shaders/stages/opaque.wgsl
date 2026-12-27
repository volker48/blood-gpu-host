
// Both entry points specialize this lighting calculation with a constant isClear.
fn shade(s: Surface, front: bool, isClear: bool, mapShadow: f32) -> vec4f {
    let mat = scene.materials[s.material];
    var shadow = mapShadow;
    var rough = mat.surface.x;
    let metalness = select(mat.surface.y, 0.0, isClear);
    var glow = mix(mat.glow.x, mat.glow.y, scene.dark);
    let Ng = normalize(select(-s.normal, s.normal, front));
    var N = Ng;
    let toEye = scene.cameraPos - s.world;
    let V = normalize(toEye);
    let worldDx = dpdx(s.world);
    let worldDy = dpdy(s.world);
    let luma = dot(s.color, vec3f(0.2126, 0.7152, 0.0722));
    var baseColor = max(mix(vec3f(luma), s.color, mat.color.y), vec3f(0.0)) * mat.color.x;
    let boils = shadeEffects && !isClear && mat.detail.w == 1.0;
    let sparkles = shadeEffects && !isClear && mat.detail.w == 2.0;
    // Groove highlights and the window pool follow a continuous direction
    // even while the map switches between the two projection matrices.
    let moonShare = 0.5 + 0.5 * (scene.moonColor.w - scene.keyColor.w);
    let toShadowLight = normalize(mix(scene.keyDir.xyz, scene.moonDir.xyz, moonShare));
    var cavity = 1.0;
    // The share of the material's clear coat the relief leaves.
    var gloss = 1.0;
    // The passes that draw the mirror image shade cheaply: no relief, contact shadows or
    // highlights, which the floor's blur would lose.
    let isImage = scene.mirror[0].w > 0.5;
    // Whether the fragment is one of the room's floorboards.
    var isBoard = false;

    // Relief from TEX_SURFACE, laid in the instance's object space, so that it stays on an
    // item that moves or turns.
    if shadeRelief && !isClear && !isImage && mat.relief.x >= 0.0 {
        let placed = s.instance * INSTANCE_FLOATS;
        let cx = vec3f(instances[placed], instances[placed + 1u], instances[placed + 2u]);
        let cy = vec3f(instances[placed + 4u], instances[placed + 5u], instances[placed + 6u]);
        let cz = vec3f(instances[placed + 8u], instances[placed + 9u], instances[placed + 10u]);
        // The rows of the inverse of a transform with perpendicular columns are its columns
        // over their squared lengths: the object's axes over their squared length.
        let ox = cx / dot(cx, cx);
        let oy = cy / dot(cy, cy);
        let oz = cz / dot(cz, cz);
        let unit = inverseSqrt(dot(ox, ox));
        // An instance whose boards stand is read with its axes turned, Y for X, Z for Y and X
        // for Z: a layer's V then runs up its upright faces, and its level ones read as ever.
        let stands = (s.flags & 4096u) != 0u;
        let rx = select(ox, oy, stands);
        let ry = select(oy, oz, stands);
        let rz = select(oz, ox, stands);
        let local = s.world - vec3f(instances[placed + 12u], instances[placed + 13u], instances[placed + 14u]);
        let o = vec3f(dot(rx, local), dot(ry, local), dot(rz, local));
        let n = vec3f(dot(rx, Ng), dot(ry, Ng), dot(rz, Ng)) * unit;
        let dx = vec3f(dot(rx, worldDx), dot(ry, worldDx), dot(rz, worldDx)) * scene.relief.z;
        let dy = vec3f(dot(rx, worldDy), dot(ry, worldDy), dot(rz, worldDy)) * scene.relief.z;
        var relief: Relief;
        // The vertical edges of a box plank can show right up to the
        // face plane. Trace those slivers too, including the top of a T.
        let floorY = scene.boards[0].z;
        let band = scene.boards[0].w;
        let sunk = o.y < floorY - band;
        isBoard = shadeBoards && mat.detail.w == 3.0 && !stands
            && o.y > floorY - 8.0 * band && (o.y <= floorY || (n.y > 0.9 && o.y < floorY + band));
        if isBoard {
            let Vo = vec3f(dot(rx, V), dot(ry, V), dot(rz, V)) * unit;
            let Lo = vec3f(dot(rx, toShadowLight), dot(ry, toShadowLight), dot(rz, toShadowLight)) * unit;
            relief = boardRelief(o, n, Vo, Lo, dx, dy, mat.relief.w, sunk && n.y > 0.9);
        } else {
            relief = triplanar(o, n, dx, dy, mat.relief, mat.detail.z);
        }
        let bend = relief.bend * (unit * mat.relief.w);
        N = normalize(Ng + bend.x * rx + bend.y * ry + bend.z * rz);
        baseColor *= (1.0 + relief.tone * mat.detail.x) * relief.tint;
        // Pores and grooves, which the tone darkens, are rougher than what stands proud.
        rough = clamp(rough - relief.tone * mat.detail.y, 0.03, 1.0);
        cavity = relief.cavity;
        shadow *= relief.shadow;
        gloss = relief.gloss;
    }

    // Animated boiling cauldron / potion liquid surface
    let boilingSurface = boils && N.y > 0.55;
    if boilingSurface {
        let t = scene.keyDir.w;
        let p = s.world.xz * 7.5;
        let w1 = sin(p.x * 1.4 + t * 3.1) * cos(p.y * 1.3 - t * 2.6);
        let w2 = sin((p.x - p.y) * 1.9 - t * 4.2);
        // Expanding concentric bubble rings on the brew surface
        let c1 = length(fract(p * 0.45 + vec2f(0.13, 0.27)) - 0.5);
        let c2 = length(fract(p * 0.62 - vec2f(0.31, 0.19)) - 0.5);
        let r1 = fract(t * 0.65 + floor(p.x * 0.45) * 0.37 + floor(p.y * 0.45) * 0.71);
        let r2 = fract(t * 0.82 + floor(p.x * 0.62) * 0.53 + floor(p.y * 0.62) * 0.29);
        let ring1 = exp(-pow((c1 - r1 * 0.44) * 18.0, 2.0)) * (1.0 - r1);
        let ring2 = exp(-pow((c2 - r2 * 0.42) * 18.0, 2.0)) * (1.0 - r2);
        let foam = clamp(ring1 + ring2, 0.0, 1.0);
        // Perturb surface normal for dancing boiling specular highlights
        N = normalize(N + vec3f(w1 * 0.14 + w2 * 0.09, 0.0, w2 * 0.14 - w1 * 0.09));
        baseColor = mix(baseColor, baseColor * 1.45 + vec3f(0.08, 0.16, 0.06), foam * 0.65 + (w1 * 0.5 + 0.5) * 0.14);
        glow += foam * (0.45 + 0.35 * scene.dark) + 0.08 * sin(t * 2.8 + p.x);
        rough = mix(rough, 0.07, foam * 0.6);
    }

    let NdotV = max(dot(N, V), 0.001);
    let R = reflect(-V, N);
    var grazing = 1.0 - clamp(NdotV, 0.0, 1.0);
    var disc = 0.0;
    if (isClear && (SHADE_FEATURES & 256u) != 0u) {
        // The padded mesh normal still faces the eye at the true silhouette.
        // Tie the glass rim and opacity to the same signed distance in pixels.
        disc = s.shadow.w - length(cross(s.shadow.xyz, V));
        if (mat.color.z < 1.0) {
            grazing = max(grazing, 0.88 * (1.0 - smoothstep(0.0, 3.5, disc)));
        }
    }
    // Only a see-through surface and a rim that glows have a use for it.
    var edge = 0.0;
    if isClear || shadeEffects { edge = pow(grazing, 2.4); }
    let isTrays = scene.moonDir.w > 0.5;

    // The back wall of a room's shell is painted a little deeper toward the ceiling.
    if !isClear && ((s.flags >> 8u) & 15u) == 1u && abs(Ng.z) > 0.7 && s.world.z < -1.2 {
        baseColor *= 1.0 - clamp((s.world.y - 5.0) * 0.012, -0.05, 0.04);
    }

    var F0 = mix(vec3f(mat.surface.z), baseColor, metalness);
    if shadeEffects && !isClear && mat.glow.w > 0.0 {
        let irid = 0.5 + 0.5 * cos(6.28318 * (vec3f(0.0, 0.33, 0.67) + grazing * 1.15));
        F0 = mix(F0, irid * 0.38 + 0.06, 0.72 * mat.glow.w);
    }

    // Floor grounding + analytical contact shadows + Lagarde Specular Occlusion
    let cavAO = select(floorAO(s.world, Ng), 1.0, isClear);
    // select() would walk the occluders for the fragments that take none of it.
    var contactAO = 1.0;
    if !isClear && !isImage { contactAO = evalContactAO(s.world, Ng); }
    let ao = cavAO * contactAO * cavity;
    let specOcc = select(clamp(pow(NdotV + ao, exp2(-16.0 * rough - 1.0)) - 1.0 + ao, 0.0, 1.0), 1.0, isClear);

    // The specular lobe's share of the light, with what bounces between its microfacets,
    // and under it the diffuse layer with what the lobe leaves.
    let dfg = envBrdf(rough, NdotV);
    let specGain = 1.0 + F0 * (1.0 / (dfg.x + dfg.y) - 1.0);
    let specAlbedo = (F0 * dfg.x + dfg.y) * specGain;
    // A surface without a coat whose material is at least as rough as scene.specular[1].y has
    // no lobe of its own. One so wide returns light much as the diffuse layer does, which
    // takes its share: the surface mirrors nothing and no light gives it a highlight.
    let matte = !shadeLobes || (mat.layers.x <= 0.0 && mat.surface.x >= scene.specular[1].y);
    // The broad reflection sees a darker floor below the window. Keep a
    // warm return from the walls at night, even between the candle pools.
    var loss = -0.06;
    if (shadeLobes && shadeRelief && !isClear && (s.material == 7u || s.material == 9u)) {
        let copper = select(0.0, 1.0, s.material == 9u);
        let sky = smoothstep(-0.5, 0.42, R.y);
        loss = mix(0.65 - 0.38 * sky + 0.24 * copper, 0.23 - 0.36 * sky + 0.44 * copper, scene.dark);
    }
    let diffuse = baseColor * (1.0 - specAlbedo * (1.0 - metalness) - loss * metalness) + select(vec3f(0.0), specAlbedo, matte);

    // Everything that does not come from a light is settled here, layer by layer from the
    // body outward, so that the walk over the lights carries only what a light needs: diffuse
    // and the base lobe, then the sheen of a fabric's fibres, then the clear coat, each
    // taking its share of the light from those beneath.
    let coat = select(mat.layers.x * gloss, 0.0, isClear || !shadeCoat);
    let sheen = select(mat.layers.z, 0.0, isClear || !shadeSheen);
    // What the sheen and the coat leave of the layers beneath them.
    var beneath = 1.0;
    var sheenTint = vec3f(0.0);
    var room = vec3f(0.0);
    var mirrored = vec3f(0.0);
    {
        // The room cube shows in the surface's smoothest layer alone, the coat where
        // there is one, and whatever lies under a coat mirrors the light around it.
        let coated = shadeCoat && coat > 0.0;
        let glossDir = select(R, reflect(-V, Ng), coated);
        let glossRough = select(rough, mat.layers.y, coated);
        let gi = sampleGi(s.world, Ng, N, glossDir);
        var gloss = vec3f(0.0);
        if shadeLobes && !matte {
            let soft = smoothstep(scene.specular[0].x, scene.specular[0].y, glossRough);
            let captured = roomReflection(s.world, glossDir, glossRough);
            gloss = mix(captured * (mat.surface.w * mix(0.45, 1.0, gi.envOcclusion) * mix(1.0, 0.38, metalness)),
                        giAlong(gi, glossDir) * scene.specular[0].z, soft);
        }
        // None of what the base lobe mirrors comes from behind the surface it is part of.
        let horizon = clamp(1.0 + dot(R, Ng), 0.0, 1.0);
        if !matte {
            mirrored = select(gloss, giAlong(gi, R) * scene.specular[0].z, coated) * specAlbedo * (specOcc * horizon * horizon);
            if isClear {
                // Thicker glass at the silhouette catches a broad, tinted rim.
                mirrored += (gloss + baseColor * 0.42) * (edge * mat.glow.z);
            }
        }
        let aoColor = select(multiBounceAO(ao, clamp(diffuse, vec3f(0.0), vec3f(1.0))), vec3f(1.0), isClear);
        room = (scene.ambientColor.rgb * 0.31830989 + gi.diffuse) * diffuse * aoColor;
        if shadeRelief && !isBoard && mat.relief.x >= 0.0 {
            // The SH diffuse term already sees N. Give the broad fill a
            // raking component too. Some scenes use broad picture
            // lights at night, others have only small candle pools.
            let tilt = dot(N - Ng, mix(scene.keyDir.xyz, scene.moonDir.xyz, scene.dark));
            let rake = clamp(tilt * (select(0.55 + 1.35 * scene.dark, 0.92 - 0.65 * scene.dark, isTrays)), -0.28, 0.28);
            // Use green L1 as the strength of directional fill. Fade
            // it out below the hinge and bound it in candlelight.
            if (s.material == 12u && !isTrays) {
                let bounce = scene.ambientColor.rgb * clamp(dot(gi.g.yzw, N) * 36.0, 0.0, 1.6);
                room += bounce * (diffuse + 0.075) * aoColor * (scene.dark * scene.dark * (1.0 - smoothstep(0.9, 1.15, s.world.y)));
            }
            // Moonlight rakes the grain across painted shelves.
            let shelf = select(0.0, scene.dark, s.material == 57u);
            room *= 1.0 + rake * (1.0 + 1.8 * shelf);
        }
        if shadeSheen && sheen > 0.0 {
            // gpu_host.sheen_albedo_bound
            let taken = sheen * mix(0.9, 0.15, NdotV);
            sheenTint = mix(vec3f(1.0), baseColor, 0.57) * sheen;
            beneath = 1.0 - taken;
            // Grazing views see the light scattered through the tips of the fibres.
            room = (room + mirrored) * beneath + (gi.diffuse + scene.ambientColor.rgb) * (ao * (0.09 + 2.8 * grazing * grazing)) * sheenTint;
            mirrored = vec3f(0.0);
        }
        if coated {
            let coatDfg = envBrdf(mat.layers.y, max(dot(Ng, V), 0.001));
            var coatAlbedo = coat * (0.04 * coatDfg.x + coatDfg.y);
            var shown = gloss * (specOcc * coatAlbedo);
            if isBoard && scene.mirror[0].x > 0.0 {
                // The floor's polish mirrors the room's image where the image holds something,
                // in place of the light around it and never on top of it, and whatever it
                // mirrors it keeps from the layers beneath.
                let image = readMirror(s.world, length(toEye), N, mat.layers.y * mat.layers.y, s.position.xy);
                let polish = coat * mix(scene.mirror[0].y, scene.mirror[3].w, schlickWeight(dot(Ng, V)));
                // The mirror already sees what occludes the floor. Only wax absorption
                // dims the image, or contact AO would erase the foot of the reflection.
                shown = shown * (1.0 - image.a) + image.rgb * (polish * 0.8);
                coatAlbedo = mix(coatAlbedo, polish, image.a);
            }
            room = (room + mirrored) * (1.0 - coatAlbedo) + shown;
            mirrored = vec3f(0.0);
            beneath *= 1.0 - coatAlbedo;
            sheenTint *= 1.0 - coatAlbedo;
        }
    }

    var lobes: Lobes;
    lobes.N = N;
    lobes.V = V;
    lobes.NdotV = NdotV;
    lobes.F0 = F0;
    // A light is as wide as scene.specular[0].w makes the smoothest highlight.
    let lightAlpha = max(rough * rough, scene.specular[0].w);
    lobes.a2 = lightAlpha * lightAlpha;
    lobes.visV = sqrt(NdotV * NdotV * (1.0 - lobes.a2) + lobes.a2);
    lobes.wrap = select(mat.layers.w, 0.0, isClear || !shadeBody);
    lobes.spread = 1.0 / ((1.0 + lobes.wrap) * (1.0 + lobes.wrap));
    // Wax follows the grain more gently than the wood underneath.
    lobes.Nc = select(Ng, normalize(Ng + N), isBoard);
    lobes.coat = coat;
    let coatAlpha = max(mat.layers.y * mat.layers.y, scene.specular[0].w);
    lobes.coatA2 = coatAlpha * coatAlpha;
    lobes.sheen = sheen;
    lobes.sheenAlpha = max(rough * rough, 0.25);
    lobes.diffuse = diffuse * (0.31830989 * beneath);
    lobes.specular = specGain * beneath;
    lobes.sheenTint = sheenTint;
    lobes.perHighlight = select(1.0 / (scene.specular[1].x * select(lobes.a2, min(lobes.a2, lobes.coatA2), coat > 0.0)), 0.0, isImage || matte);
    lobes.lobed = lobes.perHighlight > 0.0 || sheen > 0.0;
    var lit = Lit(vec3f(0.0), room, mirrored);

    let keyVis = mix(1.0, shadow, scene.keyColor.w);
    let moonVis = mix(1.0, shadow, 0.82 * scene.moonColor.w);
    let grounded = mix(1.0, contactAO, 0.55) * cavity;
    addLight(&lit, lobes, scene.keyDir.xyz, scene.keyColor.rgb * (keyVis * grounded));
    addLight(&lit, lobes, scene.moonDir.xyz, scene.moonColor.rgb * (moonVis * grounded));

    // Mullioned window gobo light pool on floor & lower back wall.
    if !isClear && !isTrays && ((Ng.y > 0.6 && s.world.y < 0.25) || (Ng.z > 0.6 && s.world.z < -1.1)) {
        let wallFade = select(1.0 - smoothstep(4.8, 6.6, s.world.y), 1.0, Ng.y > 0.6);
        let gx = (s.world.x + 2.8 - s.world.z * 0.48) * 0.36;
        let gz = (s.world.z - 2.6 + s.world.y * 0.45) * 0.32;
        let inRect = (1.0 - smoothstep(0.72, 1.12, abs(gx))) * (1.0 - smoothstep(0.72, 1.15, abs(gz)));
        let mullionX = smoothstep(0.035, 0.12, abs(gx));
        let mullionZ = smoothstep(0.035, 0.12, abs(gz));
        let gobo = inRect * wallFade * (0.20 + 0.80 * mullionX * mullionZ);
        let goboColor = mix(vec3f(1.00, 0.85, 0.54) * 0.68, vec3f(0.32, 0.48, 1.00) * 0.48, scene.dark);
        if gobo > 0.0 {
            // The pool is the window's share of the light the shadow map shades: it falls
            // from that light's side and glints as it does.
            let pool = goboColor * (gobo * mix(1.0, shadow, scene.keyColor.w + scene.moonColor.w) * contactAO * cavity);
            let facing = max(dot(N, toShadowLight), 0.0) / max(dot(Ng, toShadowLight), 0.25);
            lit.irradiance += pool * facing;
            if !matte {
                lit.shine += pool * lobes.specular * (baseSpec(lobes, toShadowLight) / max(dot(Ng, toShadowLight), 0.25));
            }
        }
    }

    // Warm picture-light wash over the wooden letter trays, which the trays themselves shade.
    if shadePicture && !isClear && scene.pictureColor.w > 0.5 {
        // gpu_host.PictureWash: how far across and up the lights reach, in pictureReach, where
        // they point and how they dim, in pictureAim, and their cone and wrap, in pictureCone.
        let reach = scene.pictureReach;
        let mask = (1.0 - smoothstep(reach.x, reach.y, abs(s.world.x))) * (1.0 - smoothstep(reach.z, reach.w, s.world.y));
        if mask > 0.001 {
            let lamp = scene.picturePos[select(1, 0, s.world.x < 0.0)].xyz;
            let toLamp = lamp - s.world;
            let ld = length(toLamp);
            let ldir = toLamp / max(ld, 0.001);
            let ndotl = mix(max(dot(N, ldir), 0.0), 1.0, scene.pictureCone.z);
            let cone = smoothstep(scene.pictureCone.x, scene.pictureCone.y, dot(-ldir, scene.pictureAim.xyz));
            let att = cone / (1.0 + scene.pictureAim.w * ld * ld);
            // Judged a little off the surface, so that a tray's own faces fall on the side
            // of it they look out from.
            let lifted = s.world + Ng * 0.03;
            let lit01 = pictureLightVisibility(lifted, lamp - lifted);
            let wash = scene.pictureColor.rgb * (att * mask * lit01);
            lit.irradiance += wash * ndotl;
            if !matte {
                lit.shine += wash * lobes.specular * baseSpec(lobes, ldir);
            }
        }
    }

    // Subtle faceted micro-sparkle on crystals, faded where a facet is smaller than a pixel.
    if sparkles {
        let fwC = clamp(length(abs(worldDx) + abs(worldDy)), 0.001, 1.0);
        let spFade = 1.0 - smoothstep(0.015, 0.10, fwC);
        if spFade > 0.001 {
            let cell = vec3i(floor(s.world * 26.0));
            let h1 = hash3i(cell);
            let h2 = hash3i(cell + vec3i(19, 37, 53));
            let sparkleDir = normalize(vec3f(h1 - 0.5, 0.55 + h2 * 0.45, hash3i(cell + vec3i(7, 13, 29)) - 0.5));
            let glint = pow(max(dot(R, sparkleDir), 0.0), 48.0) * step(0.86, h1) * spFade;
            lit.shine += (baseColor * 0.6 + vec3f(0.5)) * (glint * 1.4);
        }
    }

    let candleCount = min(scene.candleCount, 6u);
    let glowMod = select(1.0, mix(0.35, 1.0, pow(NdotV, 1.5)), sparkles);
    // Light the surface gives off, which no layer over it dims.
    lit.color += baseColor * (glow * glowMod + select(mat.glow.z * edge, 0.0, isClear));
    // Light through wax, liquid and crystal from the lights behind them.
    if shadeBody && lobes.wrap > 0.0 {
        let through = lobes.wrap;
        let backKey = pow(clamp(dot(V, -normalize(scene.keyDir.xyz + N * 0.3)), 0.0, 1.0), 4.0);
        let backMoon = pow(clamp(dot(V, -normalize(scene.moonDir.xyz + N * 0.3)), 0.0, 1.0), 4.0);
        var sss = (scene.keyColor.rgb * backKey * keyVis + scene.moonColor.rgb * backMoon * moonVis) * (through * 0.25);
        for (var i = 0u; i < candleCount; i++) {
            let delta = scene.candlePos[i].xyz - s.world;
            let d2 = dot(delta, delta);
            if d2 >= 42.25 { continue; }
            let cvis = cubbyVisibility(s.world, scene.candlePos[i].xyz, scene.candlePos[i].w, scene.candleColor[i].w);
            if cvis <= 0.0 { continue; }
            let invD = inverseSqrt(max(d2, 1e-8));
            let backC = pow(clamp(dot(V, -normalize(delta * invD + N * 0.3)), 0.0, 1.0), 4.0);
            sss += scene.candleColor[i].rgb * (candleAtten(d2, invD) * cvis * backC * through * 0.32);
        }
        lit.color += sss * baseColor;
    }

    for (var i = 0u; i < candleCount; i++) {
        let delta = scene.candlePos[i].xyz - s.world;
        let d2 = dot(delta, delta);
        if d2 >= 42.25 { continue; }
        let cvis = cubbyVisibility(s.world, scene.candlePos[i].xyz, scene.candlePos[i].w, scene.candleColor[i].w);
        if cvis <= 0.0 { continue; }
        let invD = inverseSqrt(max(d2, 1e-8));
        addLight(&lit, lobes, delta * invD, scene.candleColor[i].rgb * (candleAtten(d2, invD) * cvis));
    }

    // A finite source rolls off towards its peak. Compress all channels
    // together to preserve a metal's hue even on facets aimed at the key.
    if shadeLobes && !matte {
        let peak = max(lit.shine.r, max(lit.shine.g, lit.shine.b));
        lit.shine *= 1.0 / (1.0 + peak * mix(0.72, 0.22, metalness));
    }

    // A boiling surface marks its intersection with the pot for the resolve.
    // Other solids leave zero for the coverage of any glass in front.
    var alpha = select(0.0, 1.0, boilingSurface);
    if isClear {
        let sheet = s.material % 20u == 1u;
        if (sheet && !matte) {
            // Look through the broad treads, even at grazing angles. The
            // side walls and the two shoulders of a bevel catch more sky.
            let top = abs(Ng.y);
            let bevel = 4.0 * top * (1.0 - top);
            let side = grazing * (1.0 - top);
            lit.color = (lit.color + lit.irradiance * lobes.diffuse) * (0.45 - 0.18 * edge);
            lit.irradiance = vec3f(0.0);
            lit.shine *= 1.0 + 0.29 * side - 0.38 * top;
            lit.shine += vec3f(0.76, 0.90, 1.0) * ((bevel + 0.24 * side + 0.10 * top) * (0.77 - 0.36 * scene.dark));
        }
        let reflected = max(lit.shine.r, max(lit.shine.g, lit.shine.b));
        alpha = min(0.88, mix(mat.color.z, mat.color.w, edge) + reflected * select(0.54, 0.40, sheet));
        if ((SHADE_FEATURES & 256u) != 0u) {
            alpha *= clamp(min(2.0 * s.shadow.w, disc + 0.5), 0.0, 1.0);
        }
    } else if isImage {
        alpha = mirrorHeight(s.world);
    }
    return vec4f(max(lit.irradiance * lobes.diffuse + lit.color + lit.shine, vec3f(0.0)), alpha);
}

@fragment fn opaque_fragment(s: Surface, @builtin(front_facing) front: bool) -> @location(0) vec4f {
    var surface = s;
    if ((SHADE_FEATURES & 256u) != 0u) { surface.shadow.w = 1.0; }
    var result = shade(surface, front, false, visibility(surface, front));
    if ((SHADE_FEATURES & 256u) != 0u) {
        // Intersection length of the pixel and the original strip, including
        // the case where both sides of a subpixel wire fall within one pixel.
        let r = length(s.normal);
        result.a = clamp(min(2.0 * r, r + 0.5 - abs(s.shadow.w)), 0.0, 1.0);
    }
    return result;
}
