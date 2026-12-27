
struct VertexIn {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float4 rgba [[attribute(2)]];
    float4 c0 [[attribute(3)]];
    float4 c1 [[attribute(4)]];
    float4 c2 [[attribute(5)]];
    float4 c3 [[attribute(6)]];
    float4 tint [[attribute(7)]];
    uint flags [[attribute(8)]];
};

// One instance as the frame's instance buffer holds it, gpu_host.InstanceData: the columns of
// its transform, its tint, its flags and its layer.
struct Instance {
    packed_float4 c0;
    packed_float4 c1;
    packed_float4 c2;
    packed_float4 c3;
    packed_float4 tint;
    uint flags;
    uint layer;
};
static_assert(sizeof(Instance) == 88, "Blood instance stride");

struct Surface {
    float4 position [[position]];
    float3 color;
    float3 world;
    float3 normal;
    float4 shadow;
    // Row of SceneUniforms.materials.
    uint material [[flat]];
    uint flags [[flat]];
    // Where the instance lies in the frame's instance buffer, which the fragment stage reads
    // its transform from: every value a vertex hands on is stored once for each vertex drawn,
    // which costs more than a fragment's reading of the buffer saves.
    uint instance [[flat]];
};

float4x4 model(VertexIn v) {
    return float4x4(v.c0, v.c1, v.c2, v.c3);
}

vertex float4 shadow_vertex(VertexIn v [[stage_in]], constant SceneUniforms& scene [[buffer(2)]]) {
    const auto p = scene.shadowMatrix * (model(v) * float4(v.position, 1.0));
    // Undo the stage's XY bias. Z already uses the Metal/WebGPU depth range.
    return float4(2.0 * p.xy - float2(p.w), p.zw);
}

vertex Surface storybook_vertex(VertexIn v [[stage_in]], uint instance [[instance_id]],
                                constant SceneUniforms& scene [[buffer(2)]]) {
    const auto m = model(v);
    auto world = m * float4(v.position, 1.0);
    // The wire's packed face normal determines its footprint. Light every strand
    // with the same panel normal, even in the mirror and under hardware MSAA.
    const auto wire = ((v.flags >> 8u) & 15u) == 3u;
    const auto lighting = select(v.normal, float3(0.0, v.tint.z, 1.0), wire);
    const auto normal = normalize((m * float4(lighting, 0.0)).xyz);
    const auto packedColor = uint(v.rgba.a * 255.0 + 0.5);
    const auto rawFinish = packedColor & 31u;
    const auto time = scene.keyDir.w;

    // Organic flickering sway + stretch for candle flames (finish 20)
    if (rawFinish == 20u) {
        const auto seed = m[3].x * 7.13 + m[3].y * 3.71 + m[3].z * 5.29;
        const auto h = clamp(v.position.y * 1.4, 0.0, 1.2);
        const auto bend = h * h;
        const auto swayX = (sin(time * 9.2 + seed) * 0.022 + sin(time * 19.7 + seed * 1.7) * 0.011) * bend;
        const auto swayZ = (cos(time * 8.1 + seed * 1.3) * 0.018 + sin(time * 16.3 + seed * 2.1) * 0.009) * bend;
        const auto stretch = 1.0 + (sin(time * 13.5 + seed) * 0.075 + cos(time * 24.1 + seed * 0.8) * 0.04) * h;
        world.x += swayX;
        world.z += swayZ;
        world.y += (stretch - 1.0) * 0.08 * h;
    }

    const auto rgb = v.rgba.rgb;
    const auto linear = select(rgb / 12.92, pow((rgb + 0.055) / 1.055, float3(2.4)), rgb >= float3(0.04045));
    Surface out;
    out.position = scene.viewProj * world;
    out.world = world.xyz;
    out.color = (!wire && (packedColor & 32u) != 0u) ? linear * v.tint.rgb : linear;
    out.normal = normal;
    if (rawFinish == 20u) {
        // Repurpose shadow.xy for flame local height & seed in flame_fragment
        out.shadow = float4(v.position.y, m[3].x * 7.13 + m[3].z * 5.29, 0.0, 1.0);
    } else {
        out.shadow = scene.shadowMatrix * float4(world.xyz + normal * 0.035, 1.0);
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
        const auto axis = (packedColor >> 5u) & 3u;
        if (axis != 0u && v.tint.w > 0.0) {
            const auto along = normalize(m[axis - 1u].xyz);
            const auto face = (m * float4(v.normal, 0.0)).xyz;
            const auto side = cross(face, along) * select(1.0, -1.0, (packedColor & 128u) != 0u);
            const auto across = normalize(cross(float3(scene.cameraPos) - world.xyz, along));
            const auto footprint = out.position.w * v.tint.w;
            const auto radius = abs(dot(face, across)) + abs(dot(side, across));
            const auto offset = dot(face + side, across);
            // Oblique uprights need the full filter to stay continuous.
            const auto upright = mix(v.tint.y, v.tint.x, smoothstep(0.08, 0.20, abs(across.z)));
            const auto pixel = max(select(v.tint.x, upright, axis == 2u) * footprint, footprint - 2.0 * radius);
            out.position += scene.viewProj * float4(across * (0.5 * pixel * offset / radius), 0.0);
            out.normal = normal * (radius / pixel);
            out.shadow.w = offset / pixel + 0.5 * offset / radius;
        }
    }
    // The inscribed triangles must enclose the whole antialiased disc.
    // Expand past the chords of the 10 by 6 sphere and leave a half-pixel
    // border. Only the raster footprint changes, not the lighting position.
    if ((v.flags & 2u) != 0u && dot(m[0].xyz, m[0].xyz) > 0.0) {
        const auto radius = 0.5 * length(m[0].xyz);
        const auto pixel = out.position.w * v.tint.w;
        const auto pad = 0.1 * radius + 0.6 * pixel;
        const auto radial = world.xyz - m[3].xyz + normal * pad;
        // Inflate only the raster footprint. The near hemisphere must
        // still meet the scene at the depth of the original sphere.
        const auto border = scene.viewProj * float4(normal * pad, 0.0);
        out.position += float4(border.xy - out.position.xy * (border.w / out.position.w), 0.0, 0.0);
        out.shadow = float4(radial / pixel, radius / pixel);
    }
    out.instance = instance;
    return out;
}
