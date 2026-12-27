import Foundation
import Metal

/// Read back a shadow triangle through DepthPrep. No window, asset files or app header.
@main
struct Smoke {
    @MainActor static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { fatalError("Metal device required") }
        let source = try String(contentsOfFile: "generated/renderer.metal", encoding: .utf8)
        let host = try MetalGpuHost(device: device, source: source)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: 16, height: 16, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        let output = device.makeTexture(descriptor: desc)!
        let vertices: [Float] = [
            0.25, 0.25, 0.5, 0, 0, 1, 0,
            0.75, 0.25, 0.5, 0, 0, 1, 0,
            0.50, 0.75, 0.5, 0, 0, 1, 0,
        ]
        let indices: [UInt32] = [0, 1, 2]
        let mesh = MetalGpuHost.Mesh(
            vertices: device.makeBuffer(bytes: vertices, length: vertices.count * 4)!,
            indices: device.makeBuffer(bytes: indices, length: indices.count * 4)!)
        var targets = Array(repeating: MetalGpuHost.Target.unused, count: 22)
        targets[0] = .init(width: 16, height: 16, format: 4, samples: 1)
        targets[1] = .init(width: 16, height: 16, format: 3, samples: 1)
        var uniforms = [Float](repeating: 0, count: 11184 / 4)
        var instance = [Float](repeating: 0, count: 88 / 4)
        for i in 0..<4 {
            uniforms[16 + 5 * i] = 1
            instance[5 * i] = 1
        }
        uniforms[560 / 4] = 1
        var post = [Float](repeating: 0, count: 256 / 4)
        post[0] = 1
        let frame = MetalGpuHost.Frame(
            words: [
                0, 0, .max, .max, 1, 4,
                1, 0, 0, 0, 0, 0,
                2, 7, 0, 3, 0, 1,
                3, 0, 0, 0, 0, 0,
                4, 0, 0, 0xffff_ff01, 0, 0,
            ],
            uniforms: uniforms.withUnsafeBytes { Data($0) },
            instances: instance.withUnsafeBytes { Data($0) },
            postParams: post.withUnsafeBytes { Data($0) },
            clearColor: MTLClearColorMake(0, 0, 0, 1), targets: targets)
        let buffer = try host.replay(frame, output: output, meshes: [7: mesh], textures: [:])
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }
        var pixels = [Float](repeating: 0, count: 256)
        output.getBytes(&pixels, bytesPerRow: 64, from: MTLRegionMake2D(0, 0, 16, 16), mipmapLevel: 0)
        precondition(pixels[0] == 1 && pixels[8 * 16 + 8] == 2, "Unexpected inverse depth")
        print("Metal shadow and depth readback passed on \(device.name)")
    }
}
