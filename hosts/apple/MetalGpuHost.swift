import Foundation
import Metal
import os

private struct HostError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

// Packed CPU strides from layout.blood and commands.blood.
private let vertexStride = 28
private let instanceStride = 88
private let uniformStride = 11184
private let postParamsStride = 256
private let shadeAll: UInt32 = 511
private let shadeDefault = shadeAll & ~(64 | 256)

// The ids the host gives a meaning of its own: `gpu_host.T_OUTPUT` is the drawable it supplies,
// `T_SHADOW` the shadow map it binds for scene and post draws, `T_REFLECT` the mirror image,
// `TEX_SURFACE` the detail array and `TEX_GI_R` to `TEX_GI_DYN_B` the six GI volumes it binds
// for scene draws. Every other id is only a number that commands name.
private let outputTarget: UInt32 = 0
private let shadowTarget: UInt32 = 1
private let reflectTarget: UInt32 = 6
private let noTarget = UInt32.max
private let emptySource: UInt32 = 0xFF
private let environmentTexture: UInt32 = 7
private let surfaceTexture: UInt32 = 0
private let giTextures: ClosedRange<UInt32> = 1...6
/// The fragment texture index of the first GI volume. The rest follow in id order.
private let giTextureIndex = 2
/// The fragment texture index of `T_REFLECT`, which the GI volumes' sampler reads.
private let reflectTextureIndex = 8

private let passLoadColor: UInt32 = 1
private let passLoadDepth: UInt32 = 2
private let passStoreDepth: UInt32 = 4
private let postBlendMask: UInt32 = 3
private let postLoad: UInt32 = 4

/// Decode only the selected union member. Unused words are unspecified.
private enum Command {
    struct Begin {
        let kind, color, resolve, depth, flags: UInt32
    }
    struct Post {
        let program, dst, sources, params, flags: UInt32
    }
    struct Draw {
        let mesh, firstIndex, indexCount, firstInstance, instanceCount: UInt32
    }
    case begin(Begin)
    case uniforms(UInt32)
    case draw(Draw)
    case end
    case post(Post)
    case shading(UInt32)

    init(_ words: [UInt32], at i: Int) throws {
        switch words[i] {
        case 0:
            self = .begin(
                Begin(
                    kind: words[i + 1], color: words[i + 2], resolve: words[i + 3],
                    depth: words[i + 4], flags: words[i + 5]))
        case 1: self = .uniforms(words[i + 1])
        case 2:
            self = .draw(
                Draw(
                    mesh: words[i + 1], firstIndex: words[i + 2], indexCount: words[i + 3],
                    firstInstance: words[i + 4], instanceCount: words[i + 5]))
        case 3: self = .end
        case 4:
            self = .post(
                Post(
                    program: words[i + 1], dst: words[i + 2], sources: words[i + 3],
                    params: words[i + 4], flags: words[i + 5]))
        case 5: self = .shading(words[i + 1])
        default: throw HostError("Unknown GPU command \(words[i]) at word \(i)")
        }
    }
}

private func vertexLayout() -> MTLVertexDescriptor {
    let layout = MTLVertexDescriptor()
    layout.layouts[0].stride = vertexStride
    layout.layouts[1].stride = instanceStride
    layout.layouts[1].stepFunction = .perInstance
    layout.layouts[1].stepRate = 1
    func attribute(_ index: Int, _ buffer: Int, _ offset: Int, _ format: MTLVertexFormat) {
        layout.attributes[index].bufferIndex = buffer
        layout.attributes[index].offset = offset
        layout.attributes[index].format = format
    }
    attribute(0, 0, 0, .float3)
    attribute(1, 0, 12, .float3)
    attribute(2, 0, 24, .uchar4Normalized)
    for column in 0..<5 { attribute(3 + column, 1, column * 16, .float4) }
    attribute(8, 1, 80, .uint)
    return layout
}

/// `gpu_host.PassKind`, with what the host must know to draw each kind.
private enum Pass: UInt32 {
    case shadow = 0
    case opaque = 1
    case clear = 2
    case flame = 3
    case reflectOpaque = 4
    case reflectFlame = 5
    case mote = 6

    fileprivate var vertexName: String { self == .shadow ? "shadow_vertex" : "storybook_vertex" }

    fileprivate var fragmentName: String? {
        switch self {
        case .shadow: nil
        case .opaque, .reflectOpaque: "opaque_fragment"
        case .clear, .mote: "clear_fragment"
        case .flame, .reflectFlame: "flame_fragment"
        }
    }

    /// A mirrored camera flips the winding of every triangle.
    fileprivate var winding: MTLWinding {
        self == .reflectOpaque || self == .reflectFlame ? .clockwise : .counterClockwise
    }

    fileprivate var cullMode: MTLCullMode { self == .shadow ? .none : .back }
    /// Only see-through surfaces leave depth as it is. A flame is opaque: it hides the
    /// see-through surfaces behind it, and what reads depth after the scene reads its own.
    fileprivate var writesDepth: Bool { self != .clear && self != .mote }
    fileprivate var samplesShadow: Bool { self == .opaque || self == .reflectOpaque }
    /// The kinds whose fragment function declares the surface detail array and the GI volumes.
    fileprivate var bindsStatics: Bool {
        self == .opaque || self == .reflectOpaque || self == .clear || self == .mote
    }
    /// `gpu_host.PassKind.shades`: the kinds whose fragment function is built for the features
    /// a `SetShading` names, its function constant 0.
    fileprivate var shades: Bool { bindsStatics }

    fileprivate func pipeline(
        _ device: MTLDevice, _ library: MTLLibrary, sampleCount: Int, shading: UInt32
    ) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        desc.rasterSampleCount = sampleCount
        desc.vertexDescriptor = vertexLayout()
        desc.depthAttachmentPixelFormat = .depth32Float
        guard let vertex = library.makeFunction(name: vertexName) else { throw HostError("Missing \(vertexName)") }
        desc.vertexFunction = vertex
        if let name = fragmentName {
            if shades {
                let constants = MTLFunctionConstantValues()
                var features = shading
                constants.setConstantValue(&features, type: .uint, index: 0)
                desc.fragmentFunction = try library.makeFunction(name: name, constantValues: constants)
            } else {
                guard let fragment = library.makeFunction(name: name) else { throw HostError("Missing \(name)") }
                desc.fragmentFunction = fragment
            }
            let color = desc.colorAttachments[0]!
            color.pixelFormat = .rgba16Float
            // SHADE_COVERAGE mixes an edge with the opaque colour already drawn.
            if self == .opaque && shading & 256 != 0 {
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .sourceAlpha
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.writeMask = [.red, .green, .blue]
            } else if self == .clear || self == .mote {
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .sourceAlpha
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.sourceAlphaBlendFactor = .one
                if self == .mote {
                    // A mote leaves the negative of its cover in alpha, whatever was there.
                    color.alphaBlendOperation = .reverseSubtract
                    color.destinationAlphaBlendFactor = .zero
                } else {
                    color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
            }
        }
        return try device.makeRenderPipelineState(descriptor: desc)
    }
}

private func postFragmentName(_ program: UInt32) throws -> String {
    switch program {
    case 0: "depth_prep_fragment"
    case 1: "depth_prep_ms_fragment"
    case 2: "volumetric_fragment"
    case 3: "volumetric_apply_fragment"
    case 4: "taa_resolve_fragment"
    case 5: "dof_blur_fragment"
    case 6: "luminance_fragment"
    case 7: "bloom_downsample_fragment"
    case 8: "bloom_upsample_fragment"
    case 9: "composite_fragment"
    case 10: "fxaa_fragment"
    default: throw HostError("Unknown post program \(program)")
    }
}

private func depthState(_ device: MTLDevice, write: Bool) throws -> MTLDepthStencilState {
    let desc = MTLDepthStencilDescriptor()
    desc.depthCompareFunction = .lessEqual
    desc.isDepthWriteEnabled = write
    guard let state = device.makeDepthStencilState(descriptor: desc) else {
        throw HostError("Cannot create depth state")
    }
    return state
}

/// A one-texel texture to bind where a draw has nothing for a slot its shader declares.
private func standInTexture(_ device: MTLDevice, format: MTLPixelFormat) throws -> MTLTexture {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 1, height: 1, mipmapped: false)
    desc.storageMode = .private
    desc.usage = [.renderTarget, .shaderRead]
    guard let texture = device.makeTexture(descriptor: desc) else {
        throw HostError("Cannot create a stand-in \(format) texture")
    }
    return texture
}

private func samplerState(
    _ device: MTLDevice, filter: MTLSamplerMinMagFilter, mip: MTLSamplerMipFilter = .notMipmapped,
    address: MTLSamplerAddressMode = .clampToEdge, compare: MTLCompareFunction = .never
) throws -> MTLSamplerState {
    let desc = MTLSamplerDescriptor()
    desc.minFilter = filter
    desc.magFilter = filter
    desc.mipFilter = mip
    desc.sAddressMode = address
    desc.tAddressMode = address
    desc.rAddressMode = address
    desc.compareFunction = compare
    guard let sampler = device.makeSamplerState(descriptor: desc) else { throw HostError("Cannot create sampler") }
    return sampler
}

/// `blend` is the `POST_BLEND_*` number in the low bits of `PostDraw.flags`.
private func makePostPipeline(
    _ device: MTLDevice, _ library: MTLLibrary, program: UInt32,
    pixelFormat: MTLPixelFormat, blend: UInt32
) throws -> MTLRenderPipelineState {
    let fragmentName = try postFragmentName(program)
    let desc = MTLRenderPipelineDescriptor()
    guard let vertex = library.makeFunction(name: "post_vertex"),
        let fragment = library.makeFunction(name: fragmentName)
    else { throw HostError("Missing post shader \(fragmentName)") }
    desc.vertexFunction = vertex
    desc.fragmentFunction = fragment
    let color = desc.colorAttachments[0]!
    color.pixelFormat = pixelFormat
    switch blend {
    case 0:
        break
    case 1:
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.destinationRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .one
    case 2:
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.destinationRGBBlendFactor = .sourceAlpha
        color.sourceAlphaBlendFactor = .zero
        color.destinationAlphaBlendFactor = .one
    default:
        throw HostError("Unknown post blend mode \(blend)")
    }
    return try device.makeRenderPipelineState(descriptor: desc)
}

/// The render targets Blood describes, by slot id. `sync` recreates only those whose
/// descriptor changed, so the shadow map and anything else of a fixed size survive a resize.
private struct TargetPool {
    private let device: MTLDevice
    private(set) var descs: [MetalGpuHost.Target]
    private var textures: [MTLTexture?]

    init(device: MTLDevice) {
        self.device = device
        let count = 22
        descs = Array(repeating: MetalGpuHost.Target.unused, count: count)
        textures = Array(repeating: nil, count: count)
    }

    private static func pixelFormat(_ desc: MetalGpuHost.Target, id: Int) throws -> MTLPixelFormat {
        switch Int(desc.format) {
        case 0: return .rgba16Float
        case 1: return .rgba8Unorm
        case 2: return .r16Float
        case 3: return .depth32Float
        case 5: return .r32Float
        default: throw HostError("Target \(id) has unknown format \(desc.format)")
        }
    }

    mutating func sync(_ next: [MetalGpuHost.Target], output: MTLTexture) throws {
        guard next.count == descs.count else { throw HostError("Expected \(descs.count) target slots") }
        for (id, desc) in next.enumerated() where desc != descs[id] {
            if desc.width == 0 || desc.format == 4 {
                descs[id] = desc
                textures[id] = nil
                continue
            }
            let texture = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: try Self.pixelFormat(desc, id: id), width: Int(desc.width), height: Int(desc.height),
                mipmapped: false)
            texture.storageMode = .private
            // Any target may be a post source, multisampled depth included.
            texture.usage = [.renderTarget, .shaderRead]
            if desc.samples > 1 {
                guard device.supportsTextureSampleCount(Int(desc.samples)) else {
                    throw HostError("This GPU cannot render target \(id) with \(desc.samples) samples")
                }
                texture.textureType = .type2DMultisample
                texture.sampleCount = Int(desc.samples)
            }
            guard let made = device.makeTexture(descriptor: texture) else {
                throw HostError("Cannot create \(desc.width) × \(desc.height) texture for target \(id)")
            }
            textures[id] = made
            descs[id] = desc
        }
        let drawable = descs[Int(outputTarget)]
        guard Int(drawable.format) == 4, Int(drawable.width) == output.width,
            Int(drawable.height) == output.height
        else {
            throw HostError(
                "The engine expects a \(drawable.width) × \(drawable.height) drawable, "
                    + "not \(output.width) × \(output.height)")
        }
    }

    /// Whether the configuration uses target `id`.
    func inUse(_ id: UInt32) -> Bool { descs.indices.contains(Int(id)) && descs[Int(id)].width != 0 }

    func desc(_ id: UInt32) throws -> MetalGpuHost.Target {
        guard descs.indices.contains(Int(id)), descs[Int(id)].width != 0 else {
            throw HostError("A command names target \(id), which is not in use")
        }
        return descs[Int(id)]
    }

    /// The texture of a target the pool owns. The drawable is not one of them.
    func texture(_ id: UInt32) throws -> MTLTexture {
        guard descs.indices.contains(Int(id)), let texture = textures[Int(id)] else {
            throw HostError("A command names target \(id), which the host holds no texture for")
        }
        return texture
    }
}

/// A frame owns its CPU-written resources until Metal finishes reading them.
/// Encoding is serial on the main actor. Only completion runs on a Metal thread.
@MainActor
private final class FrameUploads {
    private(set) var data: MTLBuffer?
    private let busy = OSAllocatedUnfairLock(initialState: false)
    var available: Bool { busy.withLock { !$0 } }

    func storage(device: MTLDevice, length: Int) throws -> MTLBuffer {
        if let data, data.length >= length { return data }
        guard let made = device.makeBuffer(length: length, options: .storageModeShared) else {
            throw HostError("Cannot allocate frame buffers")
        }
        data = made
        return made
    }

    func reserve(until buffer: MTLCommandBuffer) {
        busy.withLock { $0 = true }
        buffer.addCompletedHandler { [busy] _ in busy.withLock { $0 = false } }
    }
}

private struct ScenePipelineKey: Hashable {
    let pass: Pass
    let sampleCount: Int
    /// The features its fragment function is built for, 0 for a kind that shades no surface.
    let shading: UInt32
}

private struct ScenePipeline {
    let key: ScenePipelineKey
    let state: MTLRenderPipelineState
}

private struct PostPipelineKey: Hashable {
    let program: UInt32
    let pixelFormat: MTLPixelFormat
    let blend: UInt32
}

/// Main-actor command replayer. Supply resources from the same device and commit
/// returned buffers in frame order so temporal targets keep their contents.
@MainActor
final class MetalGpuHost {
    /// A slot in RenderConfig.targets(), including unused slots.
    struct Target: Equatable {
        let width, height, format, samples: UInt32
        static let unused = Target(width: 0, height: 0, format: 0, samples: 0)
    }

    /// One mesh-local vertex stream and its uint32 indices, both starting at byte zero.
    struct Mesh {
        let vertices, indices: MTLBuffer
    }

    /// Pass only the used prefixes of each packed stream, without capacity padding.
    struct Frame {
        let words: [UInt32]
        let uniforms, instances, postParams: Data
        let clearColor: MTLClearColor
        let targets: [Target]
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let library: MTLLibrary
    private var scenePipelines = [ScenePipelineKey: ScenePipeline]()
    private var postPipelines = [PostPipelineKey: MTLRenderPipelineState]()
    private let writeDepth, readDepth: MTLDepthStencilState
    /// `noShadow` stands in for the shadow map in draws whose uniforms turn shadows off, and
    /// `noSource` for a source slot a post draw leaves empty and for `T_REFLECT` in the
    /// passes that draw into it, which cannot read it.
    private let noShadow, noSource: MTLTexture
    private let shadowSampler, surfaceSampler, linearSampler, nearestSampler: MTLSamplerState
    private var targets: TargetPool
    private var uploads = [FrameUploads]()

    private func nextUploads() -> FrameUploads {
        if let free = uploads.first(where: { $0.available }) { return free }
        let slot = FrameUploads()
        // Keep the usual three frames. Extra queued work gets private storage
        // without blocking encoding or growing the cache indefinitely.
        if uploads.count < 3 { uploads.append(slot) }
        return slot
    }

    init(device: MTLDevice, source: String) throws {
        guard let queue = device.makeCommandQueue() else { throw HostError("Cannot create command queue") }
        self.device = device
        self.queue = queue
        library = try device.makeLibrary(source: source, options: nil)
        writeDepth = try depthState(device, write: true)
        readDepth = try depthState(device, write: false)
        noShadow = try standInTexture(device, format: .depth32Float)
        noSource = try standInTexture(device, format: .rgba16Float)
        shadowSampler = try samplerState(device, filter: .linear, compare: .lessEqual)
        surfaceSampler = try samplerState(device, filter: .linear, mip: .linear, address: .repeat)
        linearSampler = try samplerState(device, filter: .linear)
        nearestSampler = try samplerState(device, filter: .nearest)
        targets = TargetPool(device: device)
    }

    private func scenePipeline(_ pass: Pass, sampleCount: Int, shading: UInt32? = nil) throws -> ScenePipeline {
        if let shading {
            guard pass.shades else { throw HostError("SetShading in \(pass)") }
            guard shading & ~shadeAll == 0 else { throw HostError("Unknown shading bits in \(shading)") }
        }
        let features = shading ?? (pass.shades ? shadeDefault : 0)
        let key = ScenePipelineKey(pass: pass, sampleCount: sampleCount, shading: features)
        if let made = scenePipelines[key] { return made }
        let made = ScenePipeline(
            key: key, state: try pass.pipeline(device, library, sampleCount: sampleCount, shading: key.shading))
        scenePipelines[key] = made
        return made
    }

    private func postPipeline(_ draw: Command.Post, pixelFormat: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let key = PostPipelineKey(program: draw.program, pixelFormat: pixelFormat, blend: draw.flags & postBlendMask)
        if let made = postPipelines[key] { return made }
        let made = try makePostPipeline(
            device, library, program: key.program, pixelFormat: key.pixelFormat, blend: key.blend)
        postPipelines[key] = made
        return made
    }

    /// Encode one validated frame. The caller owns presentation and commit.
    /// Replace modified textures or wait for every buffer using them to finish.
    func replay(
        _ frame: Frame, output: MTLTexture, meshes: [UInt32: Mesh],
        textures: [UInt32: MTLTexture]
    ) throws -> MTLCommandBuffer {
        guard frame.words.count.isMultiple(of: 6),
            frame.uniforms.count.isMultiple(of: uniformStride),
            frame.instances.count.isMultiple(of: instanceStride),
            frame.postParams.count.isMultiple(of: postParamsStride)
        else { throw HostError("Incomplete GPU frame record") }
        let commands = try stride(from: 0, to: frame.words.count, by: 6).map { try Command(frame.words, at: $0) }
        let uniformCount = frame.uniforms.count / uniformStride
        let instanceCount = frame.instances.count / instanceStride
        let postCount = frame.postParams.count / postParamsStride
        try targets.sync(frame.targets, output: output)
        let slot = nextUploads()
        let postOffset = frame.uniforms.count
        let instanceOffset = postOffset + frame.postParams.count
        guard let buffer = queue.makeCommandBuffer() else { throw HostError("Cannot allocate command buffer") }
        let data = try slot.storage(device: device, length: instanceOffset + max(instanceStride, frame.instances.count))
        func copy(_ bytes: Data, at offset: Int) {
            bytes.withUnsafeBytes {
                if let base = $0.baseAddress {
                    data.contents().advanced(by: offset).copyMemory(from: base, byteCount: bytes.count)
                }
            }
        }
        copy(frame.uniforms, at: 0)
        copy(frame.postParams, at: postOffset)
        copy(frame.instances, at: instanceOffset)

        func texture(_ id: UInt32) throws -> MTLTexture {
            guard let image = textures[id] else { throw HostError("Missing static texture \(id)") }
            return image
        }

        func attachment(_ id: UInt32) throws -> MTLTexture {
            id == outputTarget ? output : try targets.texture(id)
        }
        /// Tile-based GPUs pay for every load and store, so consecutive passes into the same
        /// targets share one encoder when the later ones load both. Returns the last pass that
        /// joins the one at `index`, which decides the store actions, and how many passes join.
        func mergeGroup(from index: Int, first: Command.Begin) -> (last: Command.Begin, passes: Int) {
            var last = first
            var passes = 1
            scan: for next in (index + 1)..<commands.endIndex {
                switch commands[next] {
                case .begin(let begin):
                    let loads = passLoadDepth | (begin.color == noTarget ? 0 : passLoadColor)
                    guard begin.color == last.color, begin.depth == last.depth, begin.flags & loads == loads,
                        last.resolve == noTarget || last.resolve == begin.resolve
                    else { break scan }
                    last = begin
                    passes += 1
                case .post:
                    break scan
                default:
                    break
                }
            }
            return (last, passes)
        }

        func makeEncoder(first: Command.Begin, last: Command.Begin) throws -> MTLRenderCommandEncoder {
            let desc = MTLRenderPassDescriptor()
            desc.depthAttachment.texture = try attachment(first.depth)
            desc.depthAttachment.loadAction = first.flags & passLoadDepth != 0 ? .load : .clear
            desc.depthAttachment.clearDepth = 1
            desc.depthAttachment.storeAction = last.flags & passStoreDepth != 0 ? .store : .dontCare
            if first.color != noTarget {
                let target = desc.colorAttachments[0]!
                target.texture = try attachment(first.color)
                target.loadAction = first.flags & passLoadColor != 0 ? .load : .clear
                target.clearColor = frame.clearColor
                if last.resolve != noTarget {
                    // A pass that resolves hands its samples over and keeps none of them.
                    target.resolveTexture = try attachment(last.resolve)
                    target.storeAction = .multisampleResolve
                } else {
                    target.storeAction = .store
                }
            }
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: desc) else {
                throw HostError("Cannot encode pass \(first.kind)")
            }
            encoder.setVertexBuffer(data, offset: instanceOffset, index: 1)
            encoder.setFragmentBuffer(data, offset: instanceOffset, index: 1)
            return encoder
        }

        var encoder: MTLRenderCommandEncoder?
        defer { encoder?.endEncoding() }
        var passesLeft = 0
        var active: ScenePipelineKey?
        func bind(_ pipeline: ScenePipeline, to encoder: MTLRenderCommandEncoder) {
            encoder.setRenderPipelineState(pipeline.state)
            active = pipeline.key
        }
        var bound = false
        var passColor = noTarget
        var passSamples = 1
        for index in commands.indices {
            let command = commands[index]
            switch command {
            case .begin(let begin):
                guard active == nil else { throw HostError("BeginPass inside a pass") }
                guard let pass = Pass(rawValue: begin.kind) else { throw HostError("Unknown pass kind \(begin.kind)") }
                bound = false
                passColor = begin.color
                if encoder == nil {
                    let group = mergeGroup(from: index, first: begin)
                    encoder = try makeEncoder(first: begin, last: group.last)
                    passesLeft = group.passes
                }
                guard let encoder else { throw HostError("No encoder for pass \(begin.kind)") }
                passesLeft -= 1
                passSamples = Int(try targets.desc(begin.depth).samples)
                bind(try scenePipeline(pass, sampleCount: passSamples), to: encoder)
                encoder.setDepthStencilState(pass.writesDepth ? writeDepth : readDepth)
                encoder.setFrontFacing(pass.winding)
                encoder.setCullMode(pass.cullMode)
            case .uniforms(let id):
                guard let pass = active?.pass, let encoder else { throw HostError("SetUniforms outside a pass") }
                let block = Int(id)
                guard block < uniformCount else { throw HostError("Uniform block \(block) out of range") }
                bound = true
                encoder.setVertexBuffer(data, offset: block * uniformStride, index: 2)
                guard pass.fragmentName != nil else { break }
                encoder.setFragmentBuffer(data, offset: block * uniformStride, index: 2)
                if pass.samplesShadow {
                    let lit = data.contents().load(fromByteOffset: block * uniformStride + 264, as: UInt32.self) != 0
                    encoder.setFragmentTexture(try lit ? targets.texture(shadowTarget) : noShadow, index: 0)
                    encoder.setFragmentSamplerState(shadowSampler, index: 0)
                }
                if pass.bindsStatics {
                    encoder.setFragmentTexture(try texture(surfaceTexture), index: 1)
                    encoder.setFragmentSamplerState(surfaceSampler, index: 1)
                    encoder.setFragmentTexture(try texture(environmentTexture), index: 9)
                    for id in giTextures {
                        let index = giTextureIndex + Int(id - giTextures.lowerBound)
                        encoder.setFragmentTexture(try texture(id), index: index)
                    }
                    encoder.setFragmentSamplerState(linearSampler, index: 2)
                    // A pass cannot read the target it draws into.
                    let mirrored = passColor != reflectTarget && targets.inUse(reflectTarget)
                    encoder.setFragmentTexture(
                        try mirrored ? targets.texture(reflectTarget) : noSource, index: reflectTextureIndex)
                }
            case .shading(let features):
                guard let pass = active?.pass, let encoder else { throw HostError("SetShading outside a pass") }
                bind(try scenePipeline(pass, sampleCount: passSamples, shading: features), to: encoder)
            case .draw(let draw):
                guard active != nil, let encoder else { throw HostError("Draw outside a pass") }
                guard bound else { throw HostError("Draw without uniforms") }
                guard let mesh = meshes[draw.mesh] else { throw HostError("Unknown mesh \(draw.mesh)") }
                guard Int(draw.firstIndex) + Int(draw.indexCount) <= mesh.indices.length / 4,
                    Int(draw.firstInstance) + Int(draw.instanceCount) <= instanceCount
                else { throw HostError("Draw range exceeds mesh \(draw.mesh) or frame instances") }
                encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
                encoder.drawIndexedPrimitives(
                    type: .triangle, indexCount: Int(draw.indexCount),
                    indexType: .uint32, indexBuffer: mesh.indices,
                    indexBufferOffset: Int(draw.firstIndex) * 4,
                    instanceCount: Int(draw.instanceCount), baseVertex: 0,
                    baseInstance: Int(draw.firstInstance))
            case .end:
                guard active != nil, let open = encoder else { throw HostError("EndPass outside a pass") }
                active = nil
                if passesLeft == 0 {
                    open.endEncoding()
                    encoder = nil
                }
            case .post(let draw):
                guard encoder == nil else { throw HostError("Post draw inside a pass") }
                guard Int(draw.params) < postCount else {
                    throw HostError("Post parameters \(draw.params) out of range")
                }
                let destination = try attachment(draw.dst)
                let desc = MTLRenderPassDescriptor()
                desc.colorAttachments[0].texture = destination
                desc.colorAttachments[0].loadAction = draw.flags & postLoad != 0 ? .load : .dontCare
                desc.colorAttachments[0].storeAction = .store
                guard let post = buffer.makeRenderCommandEncoder(descriptor: desc) else {
                    throw HostError("Cannot encode post program \(draw.program)")
                }
                defer { post.endEncoding() }
                post.setRenderPipelineState(try postPipeline(draw, pixelFormat: destination.pixelFormat))
                post.setFragmentBuffer(data, offset: postOffset + Int(draw.params) * postParamsStride, index: 0)
                post.setFragmentSamplerState(linearSampler, index: 0)
                post.setFragmentSamplerState(nearestSampler, index: 1)
                for slot in 0..<4 {
                    let source = (draw.sources >> UInt32(slot * 8)) & emptySource
                    post.setFragmentTexture(source == emptySource ? noSource : try targets.texture(source), index: slot)
                }
                guard uniformCount > 0 else { throw HostError("A post draw in a frame with no uniforms") }
                post.setFragmentBuffer(data, offset: (uniformCount - 1) * uniformStride, index: 2)
                post.setFragmentTexture(try targets.texture(shadowTarget), index: 4)
                post.setFragmentSamplerState(shadowSampler, index: 2)
                post.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        }
        guard encoder == nil else { throw HostError("The frame ends inside a pass") }
        slot.reserve(until: buffer)
        return buffer
    }
}
