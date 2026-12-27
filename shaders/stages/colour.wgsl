
fn srgb(c: vec3f) -> vec3f {
    let hi = pow(max(c, vec3f(0.0)), vec3f(1.0 / 2.4)) * 1.055 - 0.055;
    return select(c * 12.92, hi, c >= vec3f(0.0031308));
}

fn aces(color: vec3f) -> vec3f {
    let inputMatrix = mat3x3f(
        vec3f(0.59719, 0.07600, 0.02840),
        vec3f(0.35458, 0.90834, 0.13383),
        vec3f(0.04823, 0.01566, 0.83777)
    );
    let outputMatrix = mat3x3f(
        vec3f(1.60475, -0.10208, -0.00327),
        vec3f(-0.53108, 1.10813, -0.07276),
        vec3f(-0.07367, -0.00605, 1.07602)
    );
    let v = inputMatrix * (color * (1.02 / 0.6));
    let a = v * (v + 0.0245786) - 0.000090537;
    let b = v * (0.983729 * v + 0.4329510) + 0.238081;
    return clamp(outputMatrix * (a / b), vec3f(0.0), vec3f(1.0));
}
