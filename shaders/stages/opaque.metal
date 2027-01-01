
// Both entry points specialize this lighting calculation with a constant isClear.
float4 shade(Surface s, bool front, bool isClear, float shadow, GiVolumes vol, SurfaceMaps maps,
             MirrorImage mirror, const device Instance* instances, constant SceneUniforms& scene) {
    const auto mat = scene.materials[s.material];
    auto rough = mat.surface.x;
    const auto metalness = isClear ? 0.0 : mat.surface.y;
    auto glow = mix(mat.glow.x, mat.glow.y, scene.dark);
    const auto Ng = normalize(front ? s.normal : -s.normal);
    auto N = Ng;
    const auto toEye = float3(scene.cameraPos) - s.world;
    const auto V = normalize(toEye);
    const auto worldDx = dfdx(s.world);
    const auto worldDy = dfdy(s.world);
    const auto luma = dot(s.color, float3(0.2126, 0.7152, 0.0722));
    auto baseColor = max(mix(float3(luma), s.color, mat.color.y), float3(0.0)) * mat.color.x;
    const auto boils = shadeEffects && !isClear && mat.detail.w == 1.0;
    const auto sparkles = shadeEffects && !isClear && mat.detail.w == 2.0;
    // Groove highlights and the window pool follow a continuous direction
    // even while the map switches between the two projection matrices.
    const auto moonShare = 0.5 + 0.5 * (scene.moonColor.w - scene.keyColor.w);
    const auto toShadowLight = normalize(mix(scene.keyDir.xyz, scene.moonDir.xyz, moonShare));
    auto cavity = 1.0;
    // The share of the material's clear coat the relief leaves.
    auto gloss = 1.0;
    // The passes that draw the mirror image shade cheaply: no relief, contact shadows or
    // highlights, which the floor's blur would lose.
    const auto isImage = scene.mirror[0].w > 0.5;
    // Whether the fragment is one of the room's floorboards.
    auto isBoard = false;

    // Relief from TEX_SURFACE, laid in the instance's object space, so that it stays on an
    // item that moves or turns.
    if (shadeRelief && !isClear && !isImage && mat.relief.x >= 0.0) {
        const auto placed = instances[s.instance];
        const auto cx = float3(placed.c0.xyz);
        const auto cy = float3(placed.c1.xyz);
        const auto cz = float3(placed.c2.xyz);
        // The rows of the inverse of a transform with perpendicular columns are its columns
        // over their squared lengths: the object's axes over their squared length.
        const auto ox = cx / dot(cx, cx);
        const auto oy = cy / dot(cy, cy);
        const auto oz = cz / dot(cz, cz);
        const auto unit = rsqrt(dot(ox, ox));
        // An instance whose boards stand is read with its axes turned, Y for X, Z for Y and X
        // for Z: a layer's V then runs up its upright faces, and its level ones read as ever.
        const auto stands = (s.flags & 4096u) != 0u;
        const auto rx = stands ? oy : ox;
        const auto ry = stands ? oz : oy;
        const auto rz = stands ? ox : oz;
        const auto local = s.world - float3(placed.c3.xyz);
        const auto o = float3(dot(rx, local), dot(ry, local), dot(rz, local));
        const auto n = float3(dot(rx, Ng), dot(ry, Ng), dot(rz, Ng)) * unit;
        const auto dx = float3(dot(rx, worldDx), dot(ry, worldDx), dot(rz, worldDx)) * scene.relief.z;
        const auto dy = float3(dot(rx, worldDy), dot(ry, worldDy), dot(rz, worldDy)) * scene.relief.z;
        Relief relief;
        const auto Vo = float3(dot(rx, V), dot(ry, V), dot(rz, V)) * unit;
        // The vertical edges of a box plank can show right up to the
        // face plane. Trace those slivers too, including the top of a T.
        const auto floorY = scene.boards[0].z;
        const auto band = scene.boards[0].w;
        const auto sunk = o.y < floorY - band;
        isBoard = shadeBoards && mat.detail.w == 3.0 && !stands
            && o.y > floorY - 8.0 * band && (o.y <= floorY || (n.y > 0.9 && o.y < floorY + band));
        if (isBoard) {
            const auto Lo = float3(dot(rx, toShadowLight), dot(ry, toShadowLight), dot(rz, toShadowLight)) * unit;
            relief = boardRelief(maps, o, n, Vo, Lo, dx, dy, mat.relief.w, sunk && n.y > 0.9, scene);
        } else {
            relief = triplanar(maps, o, n, Vo, dx, dy, mat.relief, mat.detail.z, scene);
        }
        const auto bend = relief.bend * (unit * mat.relief.w);
        N = normalize(Ng + bend.x * rx + bend.y * ry + bend.z * rz);
        baseColor *= (1.0 + relief.tone * mat.detail.x) * relief.tint;
        // Pores and grooves, which the tone darkens, are rougher than what stands proud.
        rough = clamp(rough - relief.tone * mat.detail.y, 0.03, 1.0);
        cavity = relief.cavity;
        shadow *= relief.shadow;
        gloss = relief.gloss;
    }

    // Animated boiling cauldron / potion liquid surface
    const auto boilingSurface = boils && N.y > 0.55;
    if (boilingSurface) {
        const auto t = scene.keyDir.w;
        const auto p = s.world.xz * 7.5;
        const auto w1 = sin(p.x * 1.4 + t * 3.1) * cos(p.y * 1.3 - t * 2.6);
        const auto w2 = sin((p.x - p.y) * 1.9 - t * 4.2);
        // Expanding concentric bubble rings on the brew surface
        const auto c1 = length(fract(p * 0.45 + float2(0.13, 0.27)) - 0.5);
        const auto c2 = length(fract(p * 0.62 - float2(0.31, 0.19)) - 0.5);
        const auto r1 = fract(t * 0.65 + floor(p.x * 0.45) * 0.37 + floor(p.y * 0.45) * 0.71);
        const auto r2 = fract(t * 0.82 + floor(p.x * 0.62) * 0.53 + floor(p.y * 0.62) * 0.29);
        const auto ring1 = exp(-pow((c1 - r1 * 0.44) * 18.0, 2.0)) * (1.0 - r1);
        const auto ring2 = exp(-pow((c2 - r2 * 0.42) * 18.0, 2.0)) * (1.0 - r2);
        const auto foam = clamp(ring1 + ring2, 0.0, 1.0);
        // Perturb surface normal for dancing boiling specular highlights
        N = normalize(N + float3(w1 * 0.14 + w2 * 0.09, 0.0, w2 * 0.14 - w1 * 0.09));
        baseColor = mix(baseColor, baseColor * 1.45 + float3(0.08, 0.16, 0.06), foam * 0.65 + (w1 * 0.5 + 0.5) * 0.14);
        glow += foam * (0.45 + 0.35 * scene.dark) + 0.08 * sin(t * 2.8 + p.x);
        rough = mix(rough, 0.07, foam * 0.6);
    }

    const auto NdotV = max(dot(N, V), 0.001);
    const auto R = reflect(-V, N);
    auto grazing = 1.0 - clamp(NdotV, 0.0, 1.0);
    auto disc = 0.0;
    if (isClear && (shadeFeatures & 256u) != 0u) {
        // The padded mesh normal still faces the eye at the true silhouette.
        // Tie the glass rim and opacity to the same signed distance in pixels.
        disc = s.shadow.w - length(cross(s.shadow.xyz, V));
        if (mat.color.z < 1.0) {
            grazing = max(grazing, 0.88 * (1.0 - smoothstep(0.0, 3.5, disc)));
        }
    }
    // Only a see-through surface and a rim that glows have a use for it.
    const auto edge = (isClear || shadeEffects) ? pow(grazing, 2.4) : 0.0;
    const auto isTrays = scene.moonDir.w > 0.5;

    // The back wall of a room's shell is painted a little deeper toward the ceiling.
    if (!isClear && ((s.flags >> 8u) & 15u) == 1u && abs(Ng.z) > 0.7 && s.world.z < -1.2) {
        baseColor *= 1.0 - clamp((s.world.y - 5.0) * 0.012, -0.05, 0.04);
    }

    auto F0 = mix(float3(mat.surface.z), baseColor, metalness);
    if (shadeEffects && !isClear && mat.glow.w > 0.0) {
        const auto irid = 0.5 + 0.5 * cos(6.28318 * (float3(0.0, 0.33, 0.67) + grazing * 1.15));
        F0 = mix(F0, irid * 0.38 + 0.06, 0.72 * mat.glow.w);
    }

    // Floor grounding + analytical contact shadows + Lagarde Specular Occlusion
    const auto cavAO = isClear ? 1.0 : floorAO(s.world, Ng);
    const auto contactAO = (isClear || isImage) ? 1.0 : evalContactAO(s.world, Ng, scene);
    const auto ao = cavAO * contactAO * cavity;
    const auto specOcc = isClear ? 1.0 : clamp(pow(NdotV + ao, exp2(-16.0 * rough - 1.0)) - 1.0 + ao, 0.0, 1.0);

    // The specular lobe's share of the light, with what bounces between its microfacets,
    // and under it the diffuse layer with what the lobe leaves.
    const auto dfg = envBrdf(rough, NdotV, maps);
    const auto specGain = 1.0 + F0 * (1.0 / (dfg.x + dfg.y) - 1.0);
    const auto specAlbedo = (F0 * dfg.x + dfg.y) * specGain;
    // A surface without a coat whose material is at least as rough as scene.specular[1].y has
    // no lobe of its own. One so wide returns light much as the diffuse layer does, which
    // takes its share: the surface mirrors nothing and no light gives it a highlight.
    const auto matte = !shadeLobes || (mat.layers.x <= 0.0 && mat.surface.x >= scene.specular[1].y);
    // The broad reflection sees a darker floor below the window. Keep a
    // warm return from the walls at night, even between the candle pools.
    auto loss = -0.06;
    if (shadeLobes && shadeRelief && !isClear && (s.material == 7u || s.material == 9u)) {
        const auto copper = s.material == 9u ? 1.0 : 0.0;
        const auto sky = smoothstep(-0.5, 0.42, R.y);
        loss = mix(0.65 - 0.38 * sky + 0.24 * copper, 0.23 - 0.36 * sky + 0.44 * copper, scene.dark);
    }
    const auto diffuse = baseColor * (1.0 - specAlbedo * (1.0 - metalness) - loss * metalness) + (matte ? specAlbedo : float3(0.0));

    // Everything that does not come from a light is settled here, layer by layer from the
    // body outward, so that the walk over the lights carries only what a light needs: diffuse
    // and the base lobe, then the sheen of a fabric's fibres, then the clear coat, each
    // taking its share of the light from those beneath.
    const auto coat = (isClear || !shadeCoat) ? 0.0 : mat.layers.x * gloss;
    const auto sheen = (isClear || !shadeSheen) ? 0.0 : mat.layers.z;
    // What the sheen and the coat leave of the layers beneath them.
    auto under = 1.0;
    auto sheenTint = float3(0.0);
    auto room = float3(0.0);
    auto mirrored = float3(0.0);
    {
        // The room cube shows in the surface's smoothest layer alone, the coat where
        // there is one, and whatever lies under a coat mirrors the light around it.
        const auto coated = shadeCoat && coat > 0.0;
        const auto glossDir = coated ? reflect(-V, Ng) : R;
        const auto glossRough = coated ? mat.layers.y : rough;
        const auto gi = sampleGi(s.world, Ng, N, glossDir, scene, vol);
        auto gloss = float3(0.0);
        if (shadeLobes && !matte) {
            const auto soft = smoothstep(scene.specular[0].x, scene.specular[0].y, glossRough);
            const auto captured = roomReflection(s.world, glossDir, glossRough, maps);
            gloss = mix(captured * (mat.surface.w * mix(0.45, 1.0, gi.envOcclusion) * mix(1.0, 0.38, metalness)),
                        giAlong(gi, glossDir) * scene.specular[0].z, soft);
        }
        // None of what the base lobe mirrors comes from behind the surface it is part of.
        const auto horizon = clamp(1.0 + dot(R, Ng), 0.0, 1.0);
        if (!matte) {
            mirrored = (coated ? giAlong(gi, R) * scene.specular[0].z : gloss) * specAlbedo * (specOcc * horizon * horizon);
            if (isClear) {
                // Thicker glass at the silhouette catches a broad, tinted rim.
                mirrored += (gloss + baseColor * 0.42) * (edge * mat.glow.z);
            }
        }
        const auto aoColor = isClear ? float3(1.0) : multiBounceAO(ao, clamp(diffuse, float3(0.0), float3(1.0)));
        room = (scene.ambientColor.rgb * 0.31830989 + gi.diffuse) * diffuse * aoColor;
        if (shadeRelief && !isBoard && mat.relief.x >= 0.0) {
            // The SH diffuse term already sees N. Give the broad fill a
            // raking component too. Some scenes use broad picture
            // lights at night, others have only small candle pools.
            const auto tilt = dot(N - Ng, mix(scene.keyDir.xyz, scene.moonDir.xyz, scene.dark));
            const auto rake = clamp(tilt * (isTrays ? (0.92 - 0.65 * scene.dark) : (0.55 + 1.35 * scene.dark)), -0.28, 0.28);
            // Use green L1 as the strength of directional fill. Fade
            // it out below the hinge and bound it in candlelight.
            if (s.material == 12u && !isTrays) {
                const auto bounce = scene.ambientColor.rgb * clamp(dot(gi.g.yzw, N) * 36.0, 0.0, 1.6);
                room += bounce * (diffuse + 0.075) * aoColor * (scene.dark * scene.dark * (1.0 - smoothstep(0.9, 1.15, s.world.y)));
            }
            // Moonlight rakes the grain across painted shelves.
            const auto shelf = s.material == 57u ? scene.dark : 0.0;
            room *= 1.0 + rake * (1.0 + 1.8 * shelf);
        }
        if (shadeSheen && sheen > 0.0) {
            // gpu_host.sheen_albedo_bound
            const auto taken = sheen * mix(0.9, 0.15, NdotV);
            sheenTint = mix(float3(1.0), baseColor, 0.57) * sheen;
            under = 1.0 - taken;
            // Grazing views see the light scattered through the tips of the fibres.
            room = (room + mirrored) * under + (gi.diffuse + scene.ambientColor.rgb) * (ao * (0.09 + 2.8 * grazing * grazing)) * sheenTint;
            mirrored = float3(0.0);
        }
        if (coated) {
            const auto coatDfg = envBrdf(mat.layers.y, max(dot(Ng, V), 0.001), maps);
            auto coatAlbedo = coat * (0.04 * coatDfg.x + coatDfg.y);
            auto shown = gloss * (specOcc * coatAlbedo);
            if (isBoard && scene.mirror[0].x > 0.0) {
                // The floor's polish mirrors the room's image where the image holds something,
                // in place of the light around it and never on top of it, and whatever it
                // mirrors it keeps from the layers beneath.
                const auto image = readMirror(mirror, s.world, length(toEye), N, mat.layers.y * mat.layers.y, s.position.xy, scene);
                const auto polish = coat * mix(scene.mirror[0].y, scene.mirror[3].w, schlickWeight(dot(Ng, V)));
                // The mirror already sees what occludes the floor. Only wax absorption
                // dims the image, or contact AO would erase the foot of the reflection.
                shown = shown * (1.0 - image.a) + image.rgb * (polish * 0.8);
                coatAlbedo = mix(coatAlbedo, polish, image.a);
            }
            room = (room + mirrored) * (1.0 - coatAlbedo) + shown;
            mirrored = float3(0.0);
            under *= 1.0 - coatAlbedo;
            sheenTint *= 1.0 - coatAlbedo;
        }
    }

    Lobes lobes;
    lobes.N = N;
    lobes.V = V;
    lobes.NdotV = NdotV;
    lobes.F0 = F0;
    // A light is as wide as scene.specular[0].w makes the smoothest highlight.
    const auto lightAlpha = max(rough * rough, scene.specular[0].w);
    lobes.a2 = lightAlpha * lightAlpha;
    lobes.visV = sqrt(NdotV * NdotV * (1.0 - lobes.a2) + lobes.a2);
    lobes.wrap = (isClear || !shadeBody) ? 0.0 : mat.layers.w;
    lobes.spread = 1.0 / ((1.0 + lobes.wrap) * (1.0 + lobes.wrap));
    // Wax follows the grain more gently than the wood underneath.
    lobes.Nc = isBoard ? normalize(Ng + N) : Ng;
    lobes.coat = coat;
    const auto coatAlpha = max(mat.layers.y * mat.layers.y, scene.specular[0].w);
    lobes.coatA2 = coatAlpha * coatAlpha;
    lobes.sheen = sheen;
    lobes.sheenAlpha = max(rough * rough, 0.25);
    lobes.diffuse = diffuse * (0.31830989 * under);
    lobes.specular = specGain * under;
    lobes.sheenTint = sheenTint;
    lobes.perHighlight = (isImage || matte) ? 0.0 : 1.0 / (scene.specular[1].x * (coat > 0.0 ? min(lobes.a2, lobes.coatA2) : lobes.a2));
    lobes.lobed = lobes.perHighlight > 0.0 || sheen > 0.0;
    Lit lit;
    lit.irradiance = float3(0.0);
    lit.color = room;
    lit.shine = mirrored;

    const auto keyVis = mix(1.0, shadow, scene.keyColor.w);
    const auto moonVis = mix(1.0, shadow, 0.82 * scene.moonColor.w);
    const auto grounded = mix(1.0, contactAO, 0.55) * cavity;
    addLight(lit, lobes, scene.keyDir.xyz, scene.keyColor.rgb * (keyVis * grounded));
    addLight(lit, lobes, scene.moonDir.xyz, scene.moonColor.rgb * (moonVis * grounded));

    // Mullioned window gobo light pool on floor & lower back wall.
    if (!isClear && !isTrays && ((Ng.y > 0.6 && s.world.y < 0.25) || (Ng.z > 0.6 && s.world.z < -1.1))) {
        const auto wallFade = (Ng.y > 0.6) ? 1.0 : (1.0 - smoothstep(4.8, 6.6, s.world.y));
        const auto gx = (s.world.x + 2.8 - s.world.z * 0.48) * 0.36;
        const auto gz = (s.world.z - 2.6 + s.world.y * 0.45) * 0.32;
        const auto inRect = (1.0 - smoothstep(0.72, 1.12, abs(gx))) * (1.0 - smoothstep(0.72, 1.15, abs(gz)));
        const auto mullionX = smoothstep(0.035, 0.12, abs(gx));
        const auto mullionZ = smoothstep(0.035, 0.12, abs(gz));
        const auto gobo = inRect * wallFade * (0.20 + 0.80 * mullionX * mullionZ);
        const auto goboColor = mix(float3(1.00, 0.85, 0.54) * 0.68, float3(0.32, 0.48, 1.00) * 0.48, scene.dark);
        if (gobo > 0.0) {
            // The pool is the window's share of the light the shadow map shades: it falls
            // from that light's side and glints as it does.
            const auto pool = goboColor * (gobo * mix(1.0, shadow, scene.keyColor.w + scene.moonColor.w) * contactAO * cavity);
            const auto facing = max(dot(N, toShadowLight), 0.0) / max(dot(Ng, toShadowLight), 0.25);
            lit.irradiance += pool * facing;
            if (!matte) {
                lit.shine += pool * lobes.specular * (baseSpec(lobes, toShadowLight) / max(dot(Ng, toShadowLight), 0.25));
            }
        }
    }

    // Warm picture-light wash over the wooden letter trays, which the trays themselves shade.
    if (shadePicture && !isClear && scene.pictureColor.w > 0.5) {
        // gpu_host.PictureWash: how far across and up the lights reach, in pictureReach, where
        // they point and how they dim, in pictureAim, and their cone and wrap, in pictureCone.
        const auto reach = scene.pictureReach;
        const auto mask = (1.0 - smoothstep(reach.x, reach.y, abs(s.world.x))) * (1.0 - smoothstep(reach.z, reach.w, s.world.y));
        if (mask > 0.001) {
            const auto lamp = scene.picturePos[s.world.x < 0.0 ? 0 : 1].xyz;
            const auto toLamp = lamp - s.world;
            const auto ld = length(toLamp);
            const auto ldir = toLamp / max(ld, 0.001);
            const auto ndotl = mix(max(dot(N, ldir), 0.0), 1.0, scene.pictureCone.z);
            const auto cone = smoothstep(scene.pictureCone.x, scene.pictureCone.y, dot(-ldir, scene.pictureAim.xyz));
            const auto att = cone / (1.0 + scene.pictureAim.w * ld * ld);
            // Judged a little off the surface, so that a tray's own faces fall on the side
            // of it they look out from.
            const auto lifted = s.world + Ng * 0.03;
            const auto lit01 = pictureLightVisibility(lifted, lamp - lifted, scene);
            const auto wash = scene.pictureColor.rgb * (att * mask * lit01);
            lit.irradiance += wash * ndotl;
            if (!matte) {
                lit.shine += wash * lobes.specular * baseSpec(lobes, ldir);
            }
        }
    }

    // Subtle faceted micro-sparkle on crystals, faded where a facet is smaller than a pixel.
    if (sparkles) {
        const auto fwC = clamp(length(abs(worldDx) + abs(worldDy)), 0.001, 1.0);
        const auto spFade = 1.0 - smoothstep(0.015, 0.10, fwC);
        if (spFade > 0.001) {
            const auto cell = int3(floor(s.world * 26.0));
            const auto h1 = hash3i(cell);
            const auto h2 = hash3i(cell + int3(19, 37, 53));
            const auto sparkleDir = normalize(float3(h1 - 0.5, 0.55 + h2 * 0.45, hash3i(cell + int3(7, 13, 29)) - 0.5));
            const auto glint = pow(max(dot(R, sparkleDir), 0.0), 48.0) * step(0.86, h1) * spFade;
            lit.shine += (baseColor * 0.6 + float3(0.5)) * (glint * 1.4);
        }
    }

    const auto candleCount = min(scene.candleCount, 6u);
    const auto glowMod = sparkles ? mix(0.35, 1.0, pow(NdotV, 1.5)) : 1.0;
    // Light the surface gives off, which no layer over it dims.
    lit.color += baseColor * (glow * glowMod + (isClear ? 0.0 : mat.glow.z * edge));
    // Light through wax, liquid and crystal from the lights behind them.
    if (shadeBody && lobes.wrap > 0.0) {
        const auto through = lobes.wrap;
        const auto backKey = pow(clamp(dot(V, -normalize(scene.keyDir.xyz + N * 0.3)), 0.0, 1.0), 4.0);
        const auto backMoon = pow(clamp(dot(V, -normalize(scene.moonDir.xyz + N * 0.3)), 0.0, 1.0), 4.0);
        auto sss = (scene.keyColor.rgb * backKey * keyVis + scene.moonColor.rgb * backMoon * moonVis) * (through * 0.25);
        for (auto i = 0u; i < candleCount; i++) {
            const auto delta = scene.candlePos[i].xyz - s.world;
            const auto d2 = dot(delta, delta);
            if (d2 >= 42.25) { continue; }
            const auto cvis = cubbyVisibility(s.world, scene.candlePos[i].xyz, scene.candlePos[i].w, scene.candleColor[i].w);
            if (cvis <= 0.0) { continue; }
            const auto invD = rsqrt(max(d2, 1e-8));
            const auto backC = pow(clamp(dot(V, -normalize(delta * invD + N * 0.3)), 0.0, 1.0), 4.0);
            sss += scene.candleColor[i].rgb * (candleAtten(d2, invD) * cvis * backC * through * 0.32);
        }
        lit.color += sss * baseColor;
    }

    for (auto i = 0u; i < candleCount; i++) {
        const auto delta = scene.candlePos[i].xyz - s.world;
        const auto d2 = dot(delta, delta);
        if (d2 >= 42.25) { continue; }
        const auto cvis = cubbyVisibility(s.world, scene.candlePos[i].xyz, scene.candlePos[i].w, scene.candleColor[i].w);
        if (cvis <= 0.0) { continue; }
        const auto invD = rsqrt(max(d2, 1e-8));
        addLight(lit, lobes, delta * invD, scene.candleColor[i].rgb * (candleAtten(d2, invD) * cvis));
    }

    // A finite source rolls off towards its peak. Compress all channels
    // together to preserve a metal's hue even on facets aimed at the key.
    if (shadeLobes && !matte) {
        const auto peak = max(lit.shine.r, max(lit.shine.g, lit.shine.b));
        lit.shine *= 1.0 / (1.0 + peak * mix(0.72, 0.22, metalness));
    }

    // A boiling surface marks its intersection with the pot for the resolve.
    // Other solids leave zero for the coverage of any glass in front.
    auto alpha = boilingSurface ? 1.0 : 0.0;
    if (isClear) {
        const auto sheet = s.material % 20u == 1u;
        if (sheet && !matte) {
            // Look through the broad treads, even at grazing angles. The
            // side walls and the two shoulders of a bevel catch more sky.
            const auto top = abs(Ng.y);
            const auto bevel = 4.0 * top * (1.0 - top);
            const auto side = grazing * (1.0 - top);
            lit.color = (lit.color + lit.irradiance * lobes.diffuse) * (0.45 - 0.18 * edge);
            lit.irradiance = float3(0.0);
            lit.shine *= 1.0 + 0.29 * side - 0.38 * top;
            lit.shine += float3(0.76, 0.90, 1.0) * ((bevel + 0.24 * side + 0.10 * top) * (0.77 - 0.36 * scene.dark));
        }
        const auto reflected = max(lit.shine.r, max(lit.shine.g, lit.shine.b));
        alpha = min(0.88, mix(mat.color.z, mat.color.w, edge) + reflected * (sheet ? 0.40 : 0.54));
        if ((shadeFeatures & 256u) != 0u) {
            alpha *= clamp(min(2.0 * s.shadow.w, disc + 0.5), 0.0, 1.0);
        }
    } else if (isImage) {
        alpha = mirrorHeight(s.world, scene);
    }
    return float4(max(lit.irradiance * lobes.diffuse + lit.color + lit.shine, float3(0.0)), alpha);
}

// Scene fragment bind points: SceneUniforms at buffer 2, the shadow map with its comparison
// sampler at texture 0 / sampler 0, the TEX_SURFACE array with its repeating trilinear
// sampler at texture 1 / sampler 1, and the GI volumes TEX_GI_R, _G, _B and TEX_GI_DYN_R,
// _G, _B at textures 2-7 with a clamping linear sampler at sampler 2, which also reads
// T_REFLECT at texture 8, or a stand-in in the passes that draw into it. The frame's instances
// are at buffer 1, as they are for the vertex stage. Texture 9 is the room cube.
fragment float4 opaque_fragment(Surface s [[stage_in]], bool front [[front_facing]],
                                constant SceneUniforms& scene [[buffer(2)]],
                                depth2d<float> shadowMap [[texture(0)]],
                                sampler shadowSampler [[sampler(0)]],
                                texture2d_array<float> surfaceTex [[texture(1)]],
                                sampler surfaceSampler [[sampler(1)]],
                                texture3d<float> bakedR [[texture(2)]],
                                texture3d<float> bakedG [[texture(3)]],
                                texture3d<float> bakedB [[texture(4)]],
                                texture3d<float> dynR [[texture(5)]],
                                texture3d<float> dynG [[texture(6)]],
                                texture3d<float> dynB [[texture(7)]],
                                sampler giSampler [[sampler(2)]],
                                texture2d<float> mirrorTex [[texture(8)]],
                                texturecube<float> environment [[texture(9)]],
                                const device Instance* instances [[buffer(1)]]) {
    const GiVolumes vol = { bakedR, bakedG, bakedB, dynR, dynG, dynB, giSampler };
    const SurfaceMaps maps = { surfaceTex, surfaceSampler, environment };
    const MirrorImage mirror = { mirrorTex, giSampler };
    auto surface = s;
    if ((shadeFeatures & 256u) != 0u) { surface.shadow.w = 1.0; }
    auto result = shade(surface, front, false, visibility(surface, front, scene, shadowMap, shadowSampler), vol, maps, mirror, instances, scene);
    if ((shadeFeatures & 256u) != 0u) {
        // Intersection length of the pixel and the original strip, including
        // the case where both sides of a subpixel wire fall within one pixel.
        const auto r = length(s.normal);
        result.a = clamp(min(2.0 * r, r + 0.5 - abs(s.shadow.w)), 0.0, 1.0);
    }
    return result;
}
