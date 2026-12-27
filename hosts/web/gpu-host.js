/**
 * @typedef {{width: number, height: number, format: number, samples: number}} Target
 * @typedef {{buffer: ArrayBuffer, words: Uint32Array, uniforms: number, uniformCount: number,
 *   instances: number, instanceCount: number, post: number, postCount: number,
 *   clearColor: GPUColor}} Frame
 */
const VERTEX = 28,
  INSTANCE = 88,
  UNIFORM = 11184,
  COMMAND = 24,
  POST_PARAMS = 256;

// The ids this host gives a meaning of its own: gpu_host.T_OUTPUT is the canvas texture it
// supplies, T_SHADOW the shadow map it binds in group 0, T_REFLECT the mirror image, and
// TEX_SURFACE and TEX_GI the detail array and the six GI volumes beside them. Every other id
// is only a number that commands name.
const T_OUTPUT = 0,
  T_SHADOW = 1,
  T_REFLECT = 6,
  T_NONE = 0xffffffff,
  NO_SOURCE = 0xff,
  TEX_SURFACE = 0,
  TEX_ENVIRONMENT = 7,
  ENVIRONMENT_BINDING = 14,
  // TEX_GI_R, _G, _B, then TEX_GI_DYN_R, _G, _B, at bindings GI_BINDING onwards.
  TEX_GI = [1, 2, 3, 4, 5, 6],
  GI_BINDING = 5,
  // After the GI volumes and their sampler, which reads it too.
  REFLECT_BINDING = 12,
  // The frame's instances, which the scene fragment stages read as well as the vertex stage.
  INSTANCE_BINDING = 13;
const PASS_LOAD_COLOR = 1,
  PASS_LOAD_DEPTH = 2,
  PASS_STORE_DEPTH = 4,
  POST_BLEND_MASK = 3,
  POST_LOAD = 4;
const hdrFormat = "rgba16float";
const depthFormat = "depth32float";
// gpu_host.TargetFormat. Output, whose format the canvas chooses, has none here.
const exactFormat = "r32float";
/** @type {(GPUTextureFormat | null)[]} */
const targetFormats = ["rgba16float", "rgba8unorm", "r16float", depthFormat, null, exactFormat];
// gpu_host.TextureKind and TextureFormat, the latter with its bytes per texel.
/** @type {Array<{dimension: GPUTextureDimension, viewDimension: GPUTextureViewDimension}>} */
const textureKinds = [
  { dimension: "2d", viewDimension: "2d-array" },
  { dimension: "3d", viewDimension: "3d" },
  { dimension: "2d", viewDimension: "cube" },
];
/** @type {Array<{format: GPUTextureFormat, texel: number}>} */
const textureFormats = [
  { format: "rgba8unorm", texel: 4 },
  { format: "rgba16float", texel: 8 },
];
/** @param {number} shaderLocation @param {number} offset @param {GPUVertexFormat} format */
const attribute = (shaderLocation, offset, format) => ({ shaderLocation, offset, format });
/** @type {GPUVertexBufferLayout[]} */
const buffers = [
  {
    arrayStride: VERTEX,
    attributes: [
      attribute(0, 0, "float32x3"),
      attribute(1, 12, "float32x3"),
      attribute(2, 24, "unorm8x4"),
    ],
  },
  {
    arrayStride: INSTANCE,
    stepMode: "instance",
    attributes: [
      ...[0, 1, 2, 3, 4].map((i) => attribute(3 + i, 16 * i, "float32x4")),
      attribute(8, 80, "uint32"),
    ],
  },
];
/** @type {GPUBlendState} */
const alphaBlend = {
  color: { srcFactor: "src-alpha", dstFactor: "one-minus-src-alpha" },
  alpha: { srcFactor: "one", dstFactor: "one-minus-src-alpha" },
};
// A mote leaves the negative of its cover in alpha, whatever was there.
/** @type {GPUBlendState} */
const moteBlend = {
  color: alphaBlend.color,
  alpha: { operation: "reverse-subtract", srcFactor: "one", dstFactor: "zero" },
};
// gpu_host.PassKind. The reflect kinds draw through a mirrored camera, which flips the winding.
// Only see-through surfaces leave depth as it is. A flame is opaque: it hides the see-through
// surfaces behind it, and what reads depth after the scene reads its own.
const PASS_OPAQUE = 1;
// gpu_host.SHADE_DEFAULT excludes floorboards and geometric coverage.
const SHADE_ALL = 511,
  SHADE_DEFAULT = SHADE_ALL & ~(64 | 256);
/** @type {Array<{name: string, vertex?: string, fragment?: string, shades?: boolean, depthWrite?: boolean, blend?: GPUBlendState, frontFace?: GPUFrontFace, cullMode?: GPUCullMode}>} */
const passKinds = [
  { name: "Shadow", vertex: "shadow_vertex", cullMode: "none" },
  { name: "Opaque", fragment: "opaque_fragment", shades: true },
  { name: "Clear", fragment: "clear_fragment", shades: true, blend: alphaBlend, depthWrite: false },
  { name: "Flame", fragment: "flame_fragment" },
  { name: "ReflectOpaque", fragment: "opaque_fragment", shades: true, frontFace: "cw" },
  { name: "ReflectFlame", fragment: "flame_fragment", frontFace: "cw" },
  { name: "Mote", fragment: "clear_fragment", shades: true, blend: moteBlend, depthWrite: false },
];
// gpu_host.PostProgram, with the fragment entry point of each one the shader implements.
const postPrograms = [
  { name: "DepthPrep", fragment: "depth_prep_fragment" },
  { name: "DepthPrepMs", fragment: "depth_prep_ms_fragment" },
  { name: "Volumetric", fragment: "volumetric_fragment" },
  { name: "VolumetricApply", fragment: "volumetric_apply_fragment" },
  { name: "TaaResolve", fragment: "taa_resolve_fragment" },
  { name: "DofBlur", fragment: "dof_blur_fragment" },
  { name: "Luminance", fragment: "luminance_fragment" },
  { name: "BloomDown", fragment: "bloom_downsample_fragment" },
  { name: "BloomUp", fragment: "bloom_upsample_fragment" },
  { name: "Composite", fragment: "composite_fragment" },
  { name: "Fxaa", fragment: "fxaa_fragment" },
];
// How a post source slot is declared to WebGPU, by what its target holds.
/** @type {Record<string, GPUTextureBindingLayout>} */
const sourceKinds = {
  color: {},
  // A 32-bit float, which no sampler filters without a feature the device may lack.
  exact: { sampleType: "unfilterable-float" },
  depth: { sampleType: "depth" },
  depthMs: { sampleType: "depth", multisampled: true },
};
/** @type {GPUBlendComponent} */
const add = { srcFactor: "one", dstFactor: "one" };
/** @type {GPUBlendComponent} */
const over = { srcFactor: "one", dstFactor: "src-alpha" };
/** @type {GPUBlendComponent} */
const keep = { srcFactor: "zero", dstFactor: "one" };
// POST_BLEND_*: replace, additive, and dst.rgb = src.rgb + dst.rgb × src.a with alpha kept.
const postBlends = [undefined, { color: add, alpha: add }, { color: over, alpha: keep }];

/**
 * Create a WebGPU command replayer for a configured canvas and assembled WGSL.
 * Meshes are indexed by ID, each with vertex and uint32 index GPU buffers.
 * The source provides capacities, target descriptors and versioned static textures.
 * See PROTOCOL.md for numeric IDs, strides and shader bindings.
 * @param {GPUDevice} device
 * @param {GPUCanvasContext} context
 * @param {GPUTextureFormat} outputFormat
 * @param {string} code
 * @param {Record<number, {vertex: GPUBuffer, index: GPUBuffer}>} meshes
 * @param {{maxUniforms: number, maxPost: number, maxInstances: number,
 *   targets(): Target[],
 *   textureVersions(): number[], texture(id: number): {kind: number, format: number,
 *   width: number, height: number, depthOrLayers: number, mipLevels: number, pixels: Uint8Array},
 *   shadingMasks?: number[], sceneSamples?: () => number}} source
 * @param {{measured(ms: number): void, failed(error: unknown): void}} [timing]
 */
export function renderer(device, context, outputFormat, code, meshes, source, timing) {
  // From the start of a frame's first pass to the end of its last. One measurement is in
  // flight at a time, and the frames drawn meanwhile go untimed.
  const timer =
    timing && device.features.has("timestamp-query")
      ? {
          timing,
          queries: device.createQuerySet({ type: "timestamp", count: 2 }),
          resolved: device.createBuffer({
            size: 16,
            usage: GPUBufferUsage.QUERY_RESOLVE | GPUBufferUsage.COPY_SRC,
          }),
          read: device.createBuffer({
            size: 16,
            usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
          }),
          busy: false,
        }
      : null;
  const module = device.createShaderModule({ code });
  const both = GPUShaderStage.VERTEX | GPUShaderStage.FRAGMENT;
  const fragment = GPUShaderStage.FRAGMENT;
  const sceneGroup = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: both, buffer: { hasDynamicOffset: true, minBindingSize: UNIFORM } },
      { binding: 1, visibility: fragment, texture: { sampleType: "depth" } },
      { binding: 2, visibility: fragment, sampler: { type: "comparison" } },
      { binding: 3, visibility: fragment, texture: { viewDimension: "2d-array" } },
      { binding: 4, visibility: fragment, sampler: { type: "filtering" } },
      ...TEX_GI.map((_, i) => ({
        binding: GI_BINDING + i,
        visibility: fragment,
        texture: /** @type {GPUTextureBindingLayout} */ ({ viewDimension: "3d" }),
      })),
      { binding: GI_BINDING + TEX_GI.length, visibility: fragment, sampler: { type: "filtering" } },
      { binding: ENVIRONMENT_BINDING, visibility: fragment, texture: { viewDimension: "cube" } },
      { binding: REFLECT_BINDING, visibility: fragment, texture: {} },
      { binding: INSTANCE_BINDING, visibility: fragment, buffer: { type: "read-only-storage" } },
    ],
  });
  const sceneLayout = device.createPipelineLayout({ bindGroupLayouts: [sceneGroup] });
  // A post draw's group 1 layout follows what its four sources hold, since WebGPU types a
  // depth binding apart from a colour one. `kinds` names a `sourceKinds` entry for each slot.
  /** @typedef {{key: string, group: GPUBindGroupLayout, pipeline: GPUPipelineLayout}} PostLayout */
  /** @type {Map<string, PostLayout>} */
  const postLayouts = new Map();
  /** @param {string[]} kinds */
  function postLayout(kinds) {
    const key = kinds.join();
    let layout = postLayouts.get(key);
    if (layout) return layout;
    const group = device.createBindGroupLayout({
      entries: [
        {
          binding: 0,
          visibility: fragment,
          buffer: { hasDynamicOffset: true, minBindingSize: POST_PARAMS },
        },
        { binding: 1, visibility: fragment, sampler: { type: "filtering" } },
        { binding: 2, visibility: fragment, sampler: { type: "non-filtering" } },
        ...kinds.map((kind, slot) => ({
          binding: 3 + slot,
          visibility: fragment,
          texture: sourceKinds[kind],
        })),
      ],
    });
    // Post programs may read the scene uniforms and shadow map too, so they keep group 0.
    const pipeline = device.createPipelineLayout({ bindGroupLayouts: [sceneGroup, group] });
    layout = { key, group, pipeline };
    postLayouts.set(key, layout);
    return layout;
  }

  const scenePipelines = new Map();
  // `shading` is the features a SetShading names. A kind that shades surfaces,
  // gpu_host.PassKind.shades, has its fragment stage built for them through the shader's
  // SHADE_FEATURES constant.
  /** @param {number} kind @param {number} samples @param {number} [shading] */
  function scenePipeline(kind, samples, shading) {
    const style = passKinds[kind];
    if (shading !== undefined) {
      if (!style.shades) throw new Error(`SetShading in ${style.name}`);
      if (shading & ~SHADE_ALL) throw new Error(`Unknown shading bits in ${shading}`);
    }
    const features = shading ?? (style.shades ? SHADE_DEFAULT : 0);
    const key = `${kind}:${samples}:${features}`;
    let pipeline = scenePipelines.get(key);
    if (pipeline) return pipeline;
    /** @type {GPUColorTargetState} */
    const target = { format: hdrFormat, blend: style.blend };
    // SHADE_COVERAGE mixes an edge with the opaque colour already drawn.
    if (kind === PASS_OPAQUE && features & 256) {
      target.blend = alphaBlend;
      target.writeMask = GPUColorWrite.RED | GPUColorWrite.GREEN | GPUColorWrite.BLUE;
    }
    pipeline = device.createRenderPipeline({
      layout: sceneLayout,
      vertex: { module, entryPoint: style.vertex ?? "storybook_vertex", buffers },
      fragment: style.fragment
        ? {
            module,
            entryPoint: style.fragment,
            targets: [target],
            constants: style.shades ? { SHADE_FEATURES: features } : undefined,
          }
        : undefined,
      primitive: {
        topology: "triangle-list",
        frontFace: style.frontFace ?? "ccw",
        cullMode: style.cullMode ?? "back",
      },
      depthStencil: {
        format: depthFormat,
        depthCompare: "less-equal",
        depthWriteEnabled: style.depthWrite ?? true,
      },
      multisample: { count: samples },
    });
    scenePipelines.set(key, pipeline);
    return pipeline;
  }
  // The chosen mode is known now. Prepare the opaque programs before the first frame.
  const samples = source.sceneSamples?.() ?? 1;
  for (const mask of source.shadingMasks ?? []) scenePipeline(PASS_OPAQUE, samples, mask);

  const postPipelines = new Map();
  /** @param {number} program @param {GPUTextureFormat} format @param {number} blend @param {PostLayout} layout */
  function postPipeline(program, format, blend, layout) {
    const key = `${program}:${format}:${blend}:${layout.key}`;
    let pipeline = postPipelines.get(key);
    if (pipeline) return pipeline;
    const entry = postPrograms[program];
    if (!entry) throw new Error(`Unknown post program ${program}`);
    if (!entry.fragment) {
      throw new Error(`Post program ${entry.name} is not implemented by the WebGPU host yet`);
    }
    if (blend >= postBlends.length) throw new Error(`Unknown post blend mode ${blend}`);
    pipeline = device.createRenderPipeline({
      layout: layout.pipeline,
      vertex: { module, entryPoint: "post_vertex" },
      fragment: {
        module,
        entryPoint: entry.fragment,
        targets: [{ format, blend: postBlends[blend] }],
      },
    });
    postPipelines.set(key, pipeline);
    return pipeline;
  }

  const alignment = device.limits.minUniformBufferOffsetAlignment;
  /** @param {number} size */
  const aligned = (size) => Math.ceil(size / alignment) * alignment;
  const stride = aligned(UNIFORM);
  const postStride = aligned(POST_PARAMS);
  /** @param {number} size @param {number} usage */
  const dynamic = (size, usage) =>
    device.createBuffer({ size, usage: usage | GPUBufferUsage.COPY_DST });
  const scene = dynamic(Math.max(1, source.maxUniforms) * stride, GPUBufferUsage.UNIFORM);
  const postParams = dynamic(Math.max(1, source.maxPost) * postStride, GPUBufferUsage.UNIFORM);
  const objects = dynamic(
    Math.max(1, source.maxInstances) * INSTANCE,
    GPUBufferUsage.VERTEX | GPUBufferUsage.STORAGE,
  );
  const shadowSampler = device.createSampler({
    compare: "less-equal",
    minFilter: "linear",
    magFilter: "linear",
  });
  const surfaceSampler = device.createSampler({
    addressModeU: "repeat",
    addressModeV: "repeat",
    minFilter: "linear",
    magFilter: "linear",
    mipmapFilter: "linear",
  });
  const linearSampler = device.createSampler({ minFilter: "linear", magFilter: "linear" });
  const nearestSampler = device.createSampler();
  const sampled = GPUTextureUsage.TEXTURE_BINDING;
  // WebGPU wants every binding filled. These stand in where a frame has nothing to bind:
  // the shadow map while it is being drawn or switched off, and an empty post source slot or
  // the mirror image while it is being drawn.
  const noShadow = device
    .createTexture({ size: [1, 1], format: depthFormat, usage: sampled })
    .createView();
  const noSource = device
    .createTexture({ size: [1, 1], format: hdrFormat, usage: sampled })
    .createView();

  // Render targets by slot id, recreated only when their descriptor changes.
  /** @type {Array<Target & {texture?: GPUTexture, view?: GPUTextureView}>} */
  const pool = [];
  // Bind groups hold target and texture views, so they are rebuilt when either changes.
  /** @type {Record<string, GPUBindGroup> | null} */
  let sceneGroups = null;
  const postGroups = new Map();
  function forgetGroups() {
    sceneGroups = null;
    postGroups.clear();
  }
  /** @param {Target[]} descs @param {GPUTexture} output */
  function syncTargets(descs, output) {
    descs.forEach((desc, id) => {
      const held = pool[id];
      if (
        held &&
        held.width === desc.width &&
        held.height === desc.height &&
        held.format === desc.format &&
        held.samples === desc.samples
      ) {
        return;
      }
      held?.texture?.destroy();
      pool[id] = { ...desc };
      forgetGroups();
      const format = targetFormats[desc.format];
      if (format === undefined) throw new Error(`Target ${id} has unknown format ${desc.format}`);
      if (!desc.width || format === null) return;
      // Any target may be a post source, multisampled depth included.
      const texture = device.createTexture({
        size: [desc.width, desc.height],
        format,
        sampleCount: desc.samples,
        usage: GPUTextureUsage.RENDER_ATTACHMENT | sampled,
      });
      pool[id].texture = texture;
      pool[id].view = texture.createView();
    });
    const drawable = pool[T_OUTPUT];
    if (
      targetFormats[drawable.format] !== null ||
      drawable.width !== output.width ||
      drawable.height !== output.height
    ) {
      throw new Error(
        `The engine expects a ${drawable.width} × ${drawable.height} drawable, ` +
          `not ${output.width} × ${output.height}`,
      );
    }
  }
  /** @param {number} id */
  function target(id) {
    const held = pool[id];
    if (!held?.width) throw new Error(`A command names target ${id}, which is not in use`);
    return held;
  }
  /** @param {number} id */
  function targetView(id) {
    const { view } = target(id);
    if (!view) throw new Error(`A command names target ${id}, which the host holds no texture for`);
    return view;
  }

  // Static textures by id, uploaded again whenever Blood changes their version. A texture
  // whose shape stays the same keeps its GPU texture, and so the bind groups that hold it.
  /** @type {Array<{key: string, texture: GPUTexture, view: GPUTextureView, version?: number} | undefined>} */
  const statics = [];
  /** @param {number[]} versions */
  function syncTextures(versions) {
    versions.forEach((version, id) => {
      const held = statics[id];
      if ((held?.version ?? 0) === version) return;
      if (!version) {
        held?.texture.destroy();
        statics[id] = undefined;
        forgetGroups();
        return;
      }
      const { kind, format, width, height, depthOrLayers, mipLevels, pixels } = source.texture(id);
      const shape = textureKinds[kind];
      const encoding = textureFormats[format];
      if (!shape || !encoding)
        throw new Error(`Static texture ${id} has an unknown kind or format`);
      const key = [kind, format, width, height, depthOrLayers, mipLevels].join();
      let entry = held;
      if (entry?.key !== key) {
        entry?.texture.destroy();
        const texture = device.createTexture({
          size: [width, height, depthOrLayers],
          dimension: shape.dimension,
          format: encoding.format,
          mipLevelCount: mipLevels,
          usage: sampled | GPUTextureUsage.COPY_DST,
        });
        entry = {
          key,
          texture,
          view: texture.createView({ dimension: shape.viewDimension }),
        };
        statics[id] = entry;
        forgetGroups();
      }
      // Mip-major: each mip holds every layer, or every depth slice, in order.
      let offset = 0;
      for (let mip = 0; mip < mipLevels; mip++) {
        const w = Math.max(1, width >> mip);
        const h = Math.max(1, height >> mip);
        const d = shape.dimension === "3d" ? Math.max(1, depthOrLayers >> mip) : depthOrLayers;
        device.queue.writeTexture(
          { texture: entry.texture, mipLevel: mip },
          pixels,
          { offset, bytesPerRow: w * encoding.texel, rowsPerImage: h },
          [w, h, d],
        );
        offset += w * h * d * encoding.texel;
      }
      if (offset !== pixels.byteLength) {
        throw new Error(
          `Static texture ${id} uses ${offset} of the ${pixels.byteLength} bytes the engine wrote`,
        );
      }
      entry.version = version;
    });
  }
  /** @param {number} id */
  function staticView(id) {
    const held = statics[id];
    if (!held) throw new Error(`The engine has given static texture ${id} no pixels`);
    return held.view;
  }

  function sceneBindings() {
    if (sceneGroups) return sceneGroups;
    /** @param {GPUTextureView} shadow @param {GPUTextureView} mirror */
    const make = (shadow, mirror) =>
      device.createBindGroup({
        layout: sceneGroup,
        entries: [
          { binding: 0, resource: { buffer: scene, size: UNIFORM } },
          { binding: 1, resource: shadow },
          { binding: 2, resource: shadowSampler },
          { binding: 3, resource: staticView(TEX_SURFACE) },
          { binding: 4, resource: surfaceSampler },
          ...TEX_GI.map((id, i) => ({ binding: GI_BINDING + i, resource: staticView(id) })),
          { binding: GI_BINDING + TEX_GI.length, resource: linearSampler },
          { binding: ENVIRONMENT_BINDING, resource: staticView(TEX_ENVIRONMENT) },
          { binding: REFLECT_BINDING, resource: mirror },
          { binding: INSTANCE_BINDING, resource: { buffer: objects } },
        ],
      });
    const shadow = targetView(T_SHADOW);
    const mirror = pool[T_REFLECT]?.view ?? noSource;
    // `blind` groups are for the passes that draw the mirror image, which cannot read it.
    sceneGroups = {
      lit: make(shadow, mirror),
      unlit: make(noShadow, mirror),
      litBlind: make(shadow, noSource),
      unlitBlind: make(noShadow, noSource),
    };
    return sceneGroups;
  }
  /** The group 1 bindings of a post draw with these packed sources, and their layout. */
  /** @param {number} sources */
  function postBindings(sources) {
    let bound = postGroups.get(sources);
    if (bound) return bound;
    const slots = [0, 8, 16, 24].map((shift) => (sources >>> shift) & NO_SOURCE);
    const layout = postLayout(
      slots.map((id) => {
        if (id === NO_SOURCE) return "color";
        const format = targetFormats[target(id).format];
        if (format === exactFormat) return "exact";
        if (format !== depthFormat) return "color";
        return target(id).samples > 1 ? "depthMs" : "depth";
      }),
    );
    const group = device.createBindGroup({
      layout: layout.group,
      entries: [
        { binding: 0, resource: { buffer: postParams, size: POST_PARAMS } },
        { binding: 1, resource: linearSampler },
        { binding: 2, resource: nearestSampler },
        ...slots.map((id, slot) => ({
          binding: 3 + slot,
          resource: id === NO_SOURCE ? noSource : targetView(id),
        })),
      ],
    });
    bound = { group, layout };
    postGroups.set(sources, bound);
    return bound;
  }

  /** @param {Frame} frame */
  return function draw(frame) {
    const output = context.getCurrentTexture();
    syncTargets(source.targets(), output);
    // Uploading a texture calls into WASM, which may grow memory, so borrow the buffer after it.
    syncTextures(source.textureVersions());
    const { buffer, words, uniforms, uniformCount, instances, instanceCount, post, postCount } =
      frame;
    if (words.length % (COMMAND / 4)) throw new Error("Truncated GPU command");
    if (
      instanceCount > source.maxInstances ||
      uniformCount > source.maxUniforms ||
      postCount > source.maxPost
    )
      throw new Error("Frame exceeds allocated GPU buffer capacity");
    device.queue.writeBuffer(objects, 0, buffer, instances, instanceCount * INSTANCE);
    for (let i = 0; i < uniformCount; i++) {
      device.queue.writeBuffer(scene, i * stride, buffer, uniforms + i * UNIFORM, UNIFORM);
    }
    for (let i = 0; i < postCount; i++) {
      device.queue.writeBuffer(
        postParams,
        i * postStride,
        buffer,
        post + i * POST_PARAMS,
        POST_PARAMS,
      );
    }
    const encoder = device.createCommandEncoder();
    let outputView;
    /** @param {number} id */
    const attachment = (id) =>
      id === T_OUTPUT ? (outputView ??= output.createView()) : targetView(id);
    const BEGIN_PASS = 0,
      POST = 4,
      SET_SHADING = 5;
    // Tile-based GPUs pay for every load and store, so consecutive passes into the same
    // targets share one render pass when the later ones load both. Returns the resolve target
    // and flags of the last pass that joins the one at `at`, which decide how the shared pass
    // ends, and how many passes join.
    /** @param {number} at */
    function mergeGroup(at) {
      let [color, resolve, depth, flags] = words.subarray(at + 2, at + 6);
      let passes = 1;
      for (let next = at + COMMAND / 4; next < words.length; next += COMMAND / 4) {
        if (words[next] === POST) break;
        if (words[next] !== BEGIN_PASS) continue;
        const [c, r, d, f] = words.subarray(next + 2, next + 6);
        const loads = PASS_LOAD_DEPTH | (c === T_NONE ? 0 : PASS_LOAD_COLOR);
        const joins =
          c === color &&
          d === depth &&
          (f & loads) === loads &&
          (resolve === T_NONE || resolve === r);
        if (!joins) break;
        resolve = r;
        flags = f;
        passes++;
      }
      return { resolve, flags, passes };
    }
    /** @type {GPURenderPassEncoder | null} */
    let pass = null;
    // Whether commands are between a BeginPass and its EndPass, and how many more passes the
    // open render pass takes after the current one.
    let inPass = false,
      boundUniforms = false,
      passesLeft = 0;
    let depthTarget = T_NONE,
      colorTarget = T_NONE,
      passKind = 0,
      draws = 0;
    let lastPost = words.length - COMMAND / 4;
    while (lastPost >= 0 && words[lastPost] !== POST) lastPost -= COMMAND / 4;
    // A frame is timed when it opens with a pass and closes with a post draw, as all do.
    const timed = timer && !timer.busy && words[0] === BEGIN_PASS && lastPost >= 0;
    for (let i = 0; i < words.length; i += COMMAND / 4) {
      const arg = words[i + 1];
      switch (words[i]) {
        case BEGIN_PASS: {
          // BeginPass: kind, color, resolve, depth, flags
          if (inPass) throw new Error("BeginPass inside a pass");
          const [color, , depth, flags] = words.subarray(i + 2, i + 6);
          if (!passKinds[arg]) throw new Error(`Unknown pass kind ${arg}`);
          if (!pass) {
            const last = mergeGroup(i);
            /** @type {GPURenderPassColorAttachment[]} */
            const colorAttachments =
              color === T_NONE
                ? []
                : [
                    {
                      view: attachment(color),
                      resolveTarget: last.resolve === T_NONE ? undefined : attachment(last.resolve),
                      loadOp: flags & PASS_LOAD_COLOR ? "load" : "clear",
                      // A pass that resolves hands its samples over and keeps none of them.
                      storeOp: last.resolve === T_NONE ? "store" : "discard",
                      clearValue: frame.clearColor,
                    },
                  ];
            pass = encoder.beginRenderPass({
              colorAttachments,
              depthStencilAttachment: {
                view: attachment(depth),
                depthLoadOp: flags & PASS_LOAD_DEPTH ? "load" : "clear",
                depthClearValue: 1,
                depthStoreOp: last.flags & PASS_STORE_DEPTH ? "store" : "discard",
              },
              timestampWrites:
                timed && i === 0
                  ? { querySet: timer.queries, beginningOfPassWriteIndex: 0 }
                  : undefined,
            });
            passesLeft = last.passes;
            pass.setVertexBuffer(1, objects);
          }
          passesLeft--;
          inPass = true;
          boundUniforms = false;
          depthTarget = depth;
          colorTarget = color;
          passKind = arg;
          // A pass begins with the general features. Only the floor class traces boards.
          pass.setPipeline(scenePipeline(arg, target(depth).samples));
          break;
        }
        case SET_SHADING:
          if (!inPass || !pass) throw new Error("SetShading outside a pass");
          pass.setPipeline(scenePipeline(passKind, target(depthTarget).samples, arg));
          break;
        case 1: {
          // SetUniforms
          if (!inPass || !pass) throw new Error("SetUniforms outside a pass");
          if (arg >= uniformCount) throw new Error(`Uniform block ${arg} out of range`);
          const enabled = new Uint32Array(buffer, uniforms + arg * UNIFORM + 264, 1)[0];
          // Neither the shadow map nor the mirror image can be sampled by the pass that draws it.
          const groups = sceneBindings();
          const shadowed = enabled && depthTarget !== T_SHADOW;
          const group =
            colorTarget === T_REFLECT
              ? shadowed
                ? groups.litBlind
                : groups.unlitBlind
              : shadowed
                ? groups.lit
                : groups.unlit;
          pass.setBindGroup(0, group, [arg * stride]);
          boundUniforms = true;
          break;
        }
        case 2: {
          // DrawIndexedInstanced
          if (!inPass || !pass) throw new Error("Draw outside a pass");
          if (!boundUniforms) throw new Error("Draw without uniforms");
          if (!meshes[arg]) throw new Error(`Unknown mesh ${arg}`);
          const { vertex, index } = meshes[arg];
          pass.setVertexBuffer(0, vertex);
          pass.setIndexBuffer(index, "uint32");
          if (
            words[i + 4] + words[i + 5] > instanceCount ||
            words[i + 2] + words[i + 3] > index.size / 4
          )
            throw new Error(`Draw range exceeds mesh ${arg} or frame instances`);
          pass.drawIndexed(words[i + 3], words[i + 5], words[i + 2], 0, words[i + 4]);
          draws++;
          break;
        }
        case 3: // EndPass
          if (!inPass || !pass) throw new Error("EndPass outside a pass");
          inPass = false;
          if (!passesLeft) {
            pass.end();
            pass = null;
          }
          break;
        case POST: {
          // Post: program, dst, sources, params, flags
          if (pass) throw new Error("Post draw inside a pass");
          if (!uniformCount) throw new Error("A post draw needs the frame's scene uniforms");
          const [dst, sources, params, flags] = words.subarray(i + 2, i + 6);
          if (params >= postCount) throw new Error(`Post parameters ${params} out of range`);
          const format = dst === T_OUTPUT ? outputFormat : targetFormats[target(dst).format];
          if (!format) throw new Error(`Invalid post target ${dst}`);
          const fullscreen = encoder.beginRenderPass({
            colorAttachments: [
              {
                view: attachment(dst),
                loadOp: flags & POST_LOAD ? "load" : "clear",
                storeOp: "store",
              },
            ],
            timestampWrites:
              timed && i === lastPost
                ? { querySet: timer.queries, endOfPassWriteIndex: 1 }
                : undefined,
          });
          const bound = postBindings(sources);
          fullscreen.setPipeline(postPipeline(arg, format, flags & POST_BLEND_MASK, bound.layout));
          fullscreen.setBindGroup(0, sceneBindings().lit, [(uniformCount - 1) * stride]);
          fullscreen.setBindGroup(1, bound.group, [params * postStride]);
          fullscreen.draw(3);
          fullscreen.end();
          draws++;
          break;
        }
        default:
          throw new Error(`Unknown GPU command ${words[i]}`);
      }
    }
    if (pass) throw new Error("The frame ends inside a pass");
    if (timed) {
      encoder.resolveQuerySet(timer.queries, 0, 2, timer.resolved, 0);
      encoder.copyBufferToBuffer(timer.resolved, 0, timer.read, 0, 16);
    }
    device.queue.submit([encoder.finish()]);
    if (timed) {
      timer.busy = true;
      timer.read.mapAsync(GPUMapMode.READ).then(
        () => {
          const [began, ended] = new BigUint64Array(timer.read.getMappedRange());
          timer.read.unmap();
          timer.busy = false;
          // Nanoseconds. A browser may reset its clock between the two, which measures nothing.
          if (ended > began) timer.timing.measured(Number(ended - began) / 1e6);
        },
        (error) => {
          timer.busy = false;
          timer.timing.failed(error);
        },
      );
    }
    return draws;
  };
}

/** Nearest-rank percentile of an ascending list. */
/** @param {number[]} sorted @param {number} share */
const percentile = (sorted, share) =>
  sorted[Math.min(sorted.length - 1, Math.max(0, Math.ceil(share * sorted.length) - 1))];

/**
 * The frames of a display, which asks for one at a time. `frame` steps `source` by the time
 * since the frame before, has `draw` draw what the engine wrote, and tells the engine how
 * long the frame took to follow the one before and what `gpuMs()` says the GPU spent on the
 * latest frame it has timed. `draw` returns how many draws it made. `clock` gives the
 * milliseconds a frame's own work is timed by.
 * @template T
 * @param {{setDrawable(width: number, height: number): void, tick(dt: number): T,
 *   resize?(width: number, height: number): void, renderScale?(): number,
 *   reportFrameTime?(interval: number, gpuMs: number): void}} source
 * @param {(frame: T) => number} draw
 */
export function displayLoop(source, draw, gpuMs = () => 0, clock = () => performance.now()) {
  /** @type {number | undefined} */
  let previous;
  /** @type {number[]} */
  let intervals = [];
  let cssW = 0,
    cssH = 0,
    startTime,
    busy = 0,
    drawn = 0;
  return {
    /**
     * Says that the display went without asking for frames, however long, as a hidden page's
     * does. The next frame follows none: it steps no time and reports no interval, and the
     * statistics start over with it, so the time away is in none of them and is not taken
     * for a frame that came late.
     */
    rest() {
      previous = undefined;
      startTime = undefined;
      intervals = [];
      busy = 0;
    },
    /**
     * The frame the display asked for at `now`, in milliseconds, into a drawable of `width`
     * by `height` pixels that covers `cssWidth` by `cssHeight` CSS pixels. Returns the
     * statistics of the frames since it last returned any, once half a second of them has
     * passed, and null otherwise. Times are milliseconds between frames, and cpuMs is the
     * mean time the work of those frames took, each of which followed another.
     * @param {number} now
     * @param {number} width
     * @param {number} height
     */
    frame(now, width, height, cssWidth = width, cssHeight = height) {
      const began = clock();
      // Blood sizes every render target from the drawable, in pixels.
      source.setDrawable(width, height);
      if (cssWidth !== cssW || cssHeight !== cssH) {
        cssW = cssWidth;
        cssH = cssHeight;
        // Keep rig dimensions and pointer input in CSS pixels, independently of render scale.
        source.resize?.(cssWidth, cssHeight);
      }
      // How long it has been since the display asked for the frame before, 0 for one that
      // follows none.
      const interval = previous === undefined ? 0 : now - previous;
      const draws = draw(source.tick(interval / 1000));
      drawn++;
      // The scale this frame was drawn at. What the engine is told next may move it.
      const renderScale = source.renderScale?.() ?? 1;
      const measured = gpuMs();
      source.reportFrameTime?.(interval, measured);
      // A frame that follows none has no wait to count, so its work is counted in no mean
      // either: the first frame of a visit builds what every later one reuses.
      if (previous !== undefined) {
        intervals.push(interval);
        busy += clock() - began;
      }
      previous = now;
      startTime ??= now;
      if (now - startTime < 500 || !intervals.length) return null;
      const sorted = intervals.toSorted((a, b) => a - b);
      const mean = sorted.reduce((a, b) => a + b, 0) / sorted.length;
      const stats = {
        fps: Math.round(1000 / mean),
        draws,
        // Every frame the loop has drawn, which tells a later frame from an earlier one.
        drawn,
        frames: sorted.length,
        frameMs: {
          mean,
          p50: percentile(sorted, 0.5),
          p95: percentile(sorted, 0.95),
          max: sorted.at(-1),
        },
        cpuMs: busy / sorted.length,
        width,
        height,
        gpuMs: measured,
        renderScale,
      };
      startTime = now;
      intervals = [];
      busy = 0;
      return stats;
    },
  };
}
