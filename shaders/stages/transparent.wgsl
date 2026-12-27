
@fragment fn clear_fragment(s: Surface, @builtin(front_facing) front: bool) -> @location(0) vec4f {
    return shade(s, front, true, 1.0);
}

@fragment fn flame_fragment(s: Surface) -> @location(0) vec4f {
    let t = scene.keyDir.w;
    let seed = s.shadow.y;
    let N = normalize(s.normal);
    let V = normalize(scene.cameraPos - s.world);
    let core = pow(clamp(abs(dot(N, V)), 0.0, 1.0), 0.75);
    let h = clamp(s.shadow.x * 2.2 - 1.1, 0.0, 1.0);
    let turb = 0.5 + 0.5 * sin(t * 14.5 + seed + h * 9.0) * cos(t * 9.3 - seed * 0.7);
    let flicker = 0.88 + 0.24 * turb;

    let wickBlue = vec3f(0.45, 0.68, 1.40);
    let hotCore = vec3f(3.60, 2.95, 1.75);
    let midAmber = vec3f(2.85, 1.05, 0.14);
    let tipOrange = vec3f(1.65, 0.28, 0.02);

    var fire = mix(hotCore, midAmber, smoothstep(0.15, 0.65, h));
    fire = mix(fire, tipOrange, smoothstep(0.55, 1.0, h));
    fire = mix(wickBlue, fire, smoothstep(0.0, 0.18, h));
    fire = mix(midAmber * 0.85, fire, smoothstep(0.08, 0.75, core));
    fire *= flicker * (1.0 + 0.35 * scene.dark);
    // See-through surfaces blend the scene's alpha toward 1. A flame, which changes where it
    // stands, writes 2, and no see-through surface drawn over it brings that back to 1 or under. In the
    // mirror image it has a height like the rest.
    return vec4f(max(fire, vec3f(0.0)), select(2.0, mirrorHeight(s.world), scene.mirror[0].w > 0.5));
}
