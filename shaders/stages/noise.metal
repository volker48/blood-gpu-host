
// Deterministic integer hash (identical in Metal and WGSL).
float hash3i(int3 p) {
    uint n = as_type<uint>(p.x) * 374761393u + as_type<uint>(p.y) * 668265263u + as_type<uint>(p.z) * 2147483647u;
    n = (n ^ (n >> 13u)) * 1274126177u;
    n = n ^ (n >> 16u);
    return float(n & 0x00ffffffu) * (1.0 / 16777216.0);
}

float valueNoise3(float3 p) {
    const auto i = int3(floor(p));
    const auto f = fract(p);
    const auto u = f * f * (3.0 - 2.0 * f);
    const auto n000 = hash3i(i + int3(0, 0, 0));
    const auto n100 = hash3i(i + int3(1, 0, 0));
    const auto n010 = hash3i(i + int3(0, 1, 0));
    const auto n110 = hash3i(i + int3(1, 1, 0));
    const auto n001 = hash3i(i + int3(0, 0, 1));
    const auto n101 = hash3i(i + int3(1, 0, 1));
    const auto n011 = hash3i(i + int3(0, 1, 1));
    const auto n111 = hash3i(i + int3(1, 1, 1));
    const auto nx00 = mix(n000, n100, u.x);
    const auto nx10 = mix(n010, n110, u.x);
    const auto nx01 = mix(n001, n101, u.x);
    const auto nx11 = mix(n011, n111, u.x);
    return mix(mix(nx00, nx10, u.y), mix(nx01, nx11, u.y), u.z);
}
