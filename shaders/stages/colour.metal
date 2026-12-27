
float3 srgb(float3 c) {
    const auto hi = pow(max(c, float3(0.0)), float3(1.0 / 2.4)) * 1.055 - 0.055;
    return select(c * 12.92, hi, c >= float3(0.0031308));
}

float3 aces(float3 color) {
    const auto inputMatrix = float3x3(
        float3(0.59719, 0.07600, 0.02840),
        float3(0.35458, 0.90834, 0.13383),
        float3(0.04823, 0.01566, 0.83777)
    );
    const auto outputMatrix = float3x3(
        float3(1.60475, -0.10208, -0.00327),
        float3(-0.53108, 1.10813, -0.07276),
        float3(-0.07367, -0.00605, 1.07602)
    );
    const auto v = inputMatrix * (color * (1.02 / 0.6));
    const auto a = v * (v + 0.0245786) - 0.000090537;
    const auto b = v * (0.983729 * v + 0.4329510) + 0.238081;
    return clamp(outputMatrix * (a / b), float3(0.0), float3(1.0));
}
