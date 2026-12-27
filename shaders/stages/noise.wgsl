
// Deterministic integer hash (identical in Metal and WGSL).
fn hash3i(p: vec3i) -> f32 {
    var n = bitcast<u32>(p.x) * 374761393u + bitcast<u32>(p.y) * 668265263u + bitcast<u32>(p.z) * 2147483647u;
    n = (n ^ (n >> 13u)) * 1274126177u;
    n = n ^ (n >> 16u);
    return f32(n & 0x00ffffffu) * (1.0 / 16777216.0);
}

fn valueNoise3(p: vec3f) -> f32 {
    let i = vec3i(floor(p));
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    let n000 = hash3i(i + vec3i(0, 0, 0));
    let n100 = hash3i(i + vec3i(1, 0, 0));
    let n010 = hash3i(i + vec3i(0, 1, 0));
    let n110 = hash3i(i + vec3i(1, 1, 0));
    let n001 = hash3i(i + vec3i(0, 0, 1));
    let n101 = hash3i(i + vec3i(1, 0, 1));
    let n011 = hash3i(i + vec3i(0, 1, 1));
    let n111 = hash3i(i + vec3i(1, 1, 1));
    let nx00 = mix(n000, n100, u.x);
    let nx10 = mix(n010, n110, u.x);
    let nx01 = mix(n001, n101, u.x);
    let nx11 = mix(n011, n111, u.x);
    return mix(mix(nx00, nx10, u.y), mix(nx01, nx11, u.y), u.z);
}
