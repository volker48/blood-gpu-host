# Renderer shaders

Edit the matching `.metal` and `.wgsl` files in [stages/](stages/) together.
The two implementations must agree stage by stage. [order.txt](order.txt)
lists one stage name per line in declaration order for both languages.
Keep declarations before use in Metal. Each fragment after the first owns
the blank line that separates it from the preceding stage.

From the repository root, assemble either shader to stdout or provide an
output path to write and verify the result.

```sh
mkdir -p generated
shaders/assemble.sh metal generated/renderer.metal
shaders/assemble.sh wgsl generated/renderer.wgsl
```

The assembler validates both sets of files before concatenating the selected
language without separators. The [protocol](../PROTOCOL.md) lists shader
entry points and bindings.

Keep the Blood mirrors in sync with changes to these stages.

- **composite** and **noise** — [lens.blood](../lens.blood) uses `Look.source`
  for picking through the screen warp and `shader_hash` for the same `hash3i`
  noise as the film effects.
- **mirror** — [reflect.blood](../reflect.blood) uses `Reflections.reach`
  to bound the planar mirror's sampling footprint.
- **luminance**, **bloom** and **composite** — [host.blood](../host.blood)
  uses `reads_unfiltered` to identify nearest-only R32Float sources. The
  exposure helper lives in **bloom**, before its first use.
