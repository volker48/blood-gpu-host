
struct VertexIn {
    @location(0) position: vec3f,
    @location(1) normal: vec3f,
    @location(2) rgba: vec4f,
    @location(3) c0: vec4f,
    @location(4) c1: vec4f,
    @location(5) c2: vec4f,
    @location(6) c3: vec4f,
    @location(7) tint: vec4f,
    @location(8) flags: u32,
}

struct Surface {
    @builtin(position) position: vec4f,
    @location(0) color: vec3f,
    @location(1) world: vec3f,
    @location(2) normal: vec3f,
    @location(3) shadow: vec4f,
    // Row of SceneUniforms.materials.
    @location(4) @interpolate(flat) material: u32,
    @location(5) @interpolate(flat) flags: u32,
    // Where the instance lies in the frame's instance buffer, which the fragment stage reads
    // its transform from: every value a vertex hands on is stored once for each vertex drawn,
    // which costs more than a fragment's reading of the buffer saves.
    @location(6) @interpolate(flat) instance: u32,
}

fn model(v: VertexIn) -> mat4x4f {
    return mat4x4f(v.c0, v.c1, v.c2, v.c3);
}

@vertex fn shadow_vertex(v: VertexIn) -> @builtin(position) vec4f {
    let p = scene.shadowMatrix * (model(v) * vec4f(v.position, 1.0));
    // Undo the stage's XY bias. Z already uses the Metal/WebGPU depth range.
    return vec4f(2.0 * p.xy - vec2f(p.w), p.zw);
}

@vertex fn storybook_vertex(v: VertexIn, @builtin(instance_index) instance: u32) -> Surface {
    let m = model(v);
    var world = m * vec4f(v.position, 1.0);
    // The wire's packed face normal determines its footprint. Light every strand
    // with the same panel normal, even in the mirror and under hardware MSAA.
    let wire = ((v.flags >> 8u) & 15u) == 3u;
    let lighting = select(v.normal, vec3f(0.0, v.tint.z, 1.0), wire);
    let normal = normalize((m * vec4f(lighting, 0.0)).xyz);
    let packedColor = u32(v.rgba.a * 255.0 + 0.5);
    let rawFinish = packedColor & 31u;
    let time = scene.keyDir.w;

    if rawFinish == 20u {
        let seed = m[3].x * 7.13 + m[3].y * 3.71 + m[3].z * 5.29;
        let h = clamp(v.position.y * 1.4, 0.0, 1.2);
        let bend = h * h;
        let swayX = (sin(time * 9.2 + seed) * 0.022 + sin(time * 19.7 + seed * 1.7) * 0.011) * bend;
        let swayZ = (cos(time * 8.1 + seed * 1.3) * 0.018 + sin(time * 16.3 + seed * 2.1) * 0.009) * bend;
        let stretch = 1.0 + (sin(time * 13.5 + seed) * 0.075 + cos(time * 24.1 + seed * 0.8) * 0.04) * h;
        world.x += swayX;
        world.z += swayZ;
        world.y += (stretch - 1.0) * 0.08 * h;
    }

    let rgb = v.rgba.rgb;
    let linear = select(rgb / 12.92, pow((rgb + 0.055) / 1.055, vec3f(2.4)), rgb >= vec3f(0.04045));
    var out: Surface;
    out.position = scene.viewProj * world;
    out.world = world.xyz;
    out.color = select(linear, linear * v.tint.rgb, !wire && (packedColor & 32u) != 0u);
    out.normal = normal;
    if rawFinish == 20u {
        out.shadow = vec4f(v.position.y, m[3].x * 7.13 + m[3].z * 5.29, 0.0, 1.0);
    } else {
        out.shadow = scene.shadowMatrix * vec4f(world.xyz + normal * 0.035, 1.0);
    }
    // The instance's material set travels in its flags from bit 8.
    out.material = ((v.flags >> 8u) & 15u) * 20u + min(rawFinish, 19u);
    out.flags = v.flags;
    // A square wire projects to the sum of its two visible face widths. Extend
    // both sides by half the filter width, retaining the lighting positions.
    // Carry half-width in the normal length and signed distance in the affine
    // shadow coordinate's spare w. MSAA and the mirror use the original geometry.
    if (wire && scene.mirror[0].w < 0.5) {
        out.shadow.w = 0.0;
        let axis = (packedColor >> 5u) & 3u;
        if (axis != 0u && v.tint.w > 0.0) {
            let along = normalize(m[axis - 1u].xyz);
            let face = (m * vec4f(v.normal, 0.0)).xyz;
            let side = cross(face, along) * select(1.0, -1.0, (packedColor & 128u) != 0u);
            let across = normalize(cross(scene.cameraPos - world.xyz, along));
            let footprint = out.position.w * v.tint.w;
            let radius = abs(dot(face, across)) + abs(dot(side, across));
            let offset = dot(face + side, across);
            // Oblique uprights need the full filter to stay continuous.
            let upright = mix(v.tint.y, v.tint.x, smoothstep(0.08, 0.20, abs(across.z)));
            let pixel = max(select(v.tint.x, upright, axis == 2u) * footprint, footprint - 2.0 * radius);
            out.position += scene.viewProj * vec4f(across * (0.5 * pixel * offset / radius), 0.0);
            out.normal = normal * (radius / pixel);
            out.shadow.w = offset / pixel + 0.5 * offset / radius;
        }
    }
    // The inscribed triangles must enclose the whole antialiased disc.
    // Expand past the chords of the 10 by 6 sphere and leave a half-pixel
    // border. Only the raster footprint changes, not the lighting position.
    if ((v.flags & 2u) != 0u && dot(m[0].xyz, m[0].xyz) > 0.0) {
        let radius = 0.5 * length(m[0].xyz);
        let pixel = out.position.w * v.tint.w;
        let pad = 0.1 * radius + 0.6 * pixel;
        let radial = world.xyz - m[3].xyz + normal * pad;
        // Inflate only the raster footprint. The near hemisphere must
        // still meet the scene at the depth of the original sphere.
        let border = scene.viewProj * vec4f(normal * pad, 0.0);
        out.position += vec4f(border.xy - out.position.xy * (border.w / out.position.w), 0.0, 0.0);
        out.shadow = vec4f(radial / pixel, radius / pixel);
    }
    out.instance = instance;
    return out;
}
