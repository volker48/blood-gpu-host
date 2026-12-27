import assert from "node:assert/strict";
import test from "node:test";
import { displayLoop, renderer } from "./gpu-host.js";

test("display timing excludes pauses and uses seconds only for tick", () => {
  const steps = [],
    reports = [],
    sizes = [];
  let clock = 0;
  const source = {
    setDrawable(w, h) {
      assert.deepEqual([w, h], [800, 600]);
    },
    resize(w, h) {
      sizes.push([w, h]);
    },
    tick(dt) {
      steps.push(dt);
      return 3;
    },
    reportFrameTime(interval, gpu) {
      reports.push([interval, gpu]);
    },
  };
  const loop = displayLoop(
    source,
    (draws) => draws,
    () => 4,
    () => ++clock,
  );
  assert.equal(loop.frame(100, 800, 600, 400, 300), null);
  assert.equal(loop.frame(300, 800, 600, 400, 300), null);
  const stats = loop.frame(600, 800, 600, 400, 300);
  assert.deepEqual(stats.frameMs, { mean: 250, p50: 200, p95: 300, max: 300 });
  assert.equal(stats.draws, 3);
  assert.equal(stats.cpuMs, 1);
  loop.rest();
  assert.equal(loop.frame(9000, 800, 600), null);
  assert.deepEqual(steps, [0, 0.2, 0.3, 0]);
  assert.deepEqual(reports, [
    [0, 4],
    [200, 4],
    [300, 4],
    [0, 4],
  ]);
  assert.deepEqual(sizes, [
    [400, 300],
    [800, 600],
  ]);
});

test("WebGPU replay merges compatible passes and draws a fullscreen post", (t) => {
  // Record calls at the WebGPU boundary so this runs without a canvas or GPU.
  const globals = {
    GPUBufferUsage: { COPY_DST: 1, VERTEX: 2, STORAGE: 4, UNIFORM: 8 },
    GPUShaderStage: { VERTEX: 1, FRAGMENT: 2 },
    GPUTextureUsage: { TEXTURE_BINDING: 1, RENDER_ATTACHMENT: 2, COPY_DST: 4 },
  };
  for (const [name, value] of Object.entries(globals)) {
    if (name in globalThis) continue;
    globalThis[name] = value;
    t.after(() => delete globalThis[name]);
  }
  const events = [];
  const pass = {
    setBindGroup() {},
    setVertexBuffer() {},
    setIndexBuffer() {},
    setPipeline(p) {
      events.push(p.fragment.entryPoint);
    },
    drawIndexed(...args) {
      events.push(args);
    },
    draw(count) {
      events.push(count);
    },
    end() {
      events.push("end");
    },
  };
  const texture = { width: 16, height: 16, createView: () => ({}) };
  const identity = (options) => options;
  const device = {
    limits: { minUniformBufferOffsetAlignment: 256 },
    createShaderModule: identity,
    createBuffer: identity,
    createSampler: identity,
    createBindGroupLayout: identity,
    createPipelineLayout: identity,
    createRenderPipeline: identity,
    createBindGroup: identity,
    createTexture: () => texture,
    createCommandEncoder: () => ({
      beginRenderPass() {
        events.push("begin");
        return pass;
      },
      finish() {
        return {};
      },
    }),
    queue: {
      writeBuffer() {},
      writeTexture() {},
      submit() {
        events.push("submit");
      },
    },
  };
  const source = {
    maxInstances: 1,
    maxUniforms: 1,
    maxPost: 1,
    targets: () => [4, 3, 0, 0, 3].map((format) => ({ width: 16, height: 16, format, samples: 1 })),
    textureVersions: () => Array(8).fill(1),
    texture(id) {
      const depthOrLayers = id === 7 ? 6 : 1;
      return {
        kind: id === 7 ? 2 : id === 0 ? 0 : 1,
        format: 0,
        width: 1,
        height: 1,
        depthOrLayers,
        mipLevels: 1,
        pixels: new Uint8Array(depthOrLayers * 4),
      };
    },
  };
  const draw = renderer(
    device,
    { getCurrentTexture: () => texture },
    "bgra8unorm",
    "",
    { 7: { vertex: {}, index: { size: 12 } } },
    source,
  );
  const none = 0xffffffff;
  const words = new Uint32Array([
    0,
    1,
    3,
    none,
    4,
    4,
    1,
    0,
    0,
    0,
    0,
    0,
    5,
    1,
    0,
    0,
    0,
    0,
    2,
    7,
    0,
    3,
    0,
    1,
    3,
    0,
    0,
    0,
    0,
    0,
    0,
    2,
    3,
    none,
    4,
    7,
    1,
    0,
    0,
    0,
    0,
    0,
    3,
    0,
    0,
    0,
    0,
    0,
    4,
    10,
    0,
    0xffffff03,
    0,
    0,
  ]);
  const frame = {
    words,
    clearColor: [0, 0, 0, 1],
    buffer: new ArrayBuffer(11528),
    uniforms: 0,
    uniformCount: 1,
    instances: 11184,
    instanceCount: 1,
    post: 11272,
    postCount: 1,
  };
  assert.equal(draw(frame), 2);
  assert.deepEqual(events, [
    "begin",
    "opaque_fragment",
    "opaque_fragment",
    [3, 1, 0, 0, 0],
    "clear_fragment",
    "end",
    "begin",
    "fxaa_fragment",
    3,
    "end",
    "submit",
  ]);
  assert.throws(() => draw({ ...frame, words: words.subarray(1) }), /Truncated GPU command/);
  assert.throws(() => draw({ ...frame, instanceCount: 0 }), /Draw range/);
});
