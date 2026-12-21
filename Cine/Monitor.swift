import MetalKit
import SwiftUI

/// Must match `Uni` in Shaders.metal.
private struct Uniforms {
    var crop: SIMD4<Float>
    var peak: SIMD4<Float>
    var view: SIMD2<Float>
    var input: Int32
    var rotated: Int32
    var transfer: Int32
    var lut: Int32
    var zebra: Int32
    var zebraLevel: Float
    var peaking: Int32
    var falseColor: Int32
    var wide: Int32
    var fullRange: Int32
}

/// How the monitor should look. Set from the main thread.
struct MonitorLook: Equatable {
    var vertical = false
    var lut: Int32 = 1
    var zebra = false
    var zebraLevel: Float = 0.95
    var peaking = false
    var peak = SIMD4<Float>(0.36, 1, 0.48, 1)
    var falseColor = false
}

/// Draws the newest camera frame into a Metal view at the display's rate.
final class Monitor: NSObject, MTKViewDelegate, FrameSink {
    let device: MTLDevice? = MTLCreateSystemDefaultDevice()
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var cache: CVMetalTextureCache?
    private var emptyLUT: MTLTexture?
    private var cube: MTLTexture?

    private let lock = NSLock()
    private var latest: (CVPixelBuffer, Bool)?
    private var _look = MonitorLook()
    private var _source: ColorMode = .sdr

    var look: MonitorLook {
        get { lock.lock(); defer { lock.unlock() }; return _look }
        set { lock.lock(); _look = newValue; lock.unlock() }
    }

    override init() {
        super.init()
        guard let device else { return }
        queue = device.makeCommandQueue()
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        emptyLUT = make3D(size: 2, data: Array(repeating: SIMD3<Float>(0, 0, 0), count: 8))
        // Compiling the shader takes a moment, so it happens off the main thread
        // and the app opens straight away; the frame fills in once it's ready.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let lib = try? device.makeLibrary(source: monitorShaderSource, options: nil) else { return }
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "monitorVertex")
            d.fragmentFunction = lib.makeFunction(name: "monitorFragment")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            let state = try? device.makeRenderPipelineState(descriptor: d)
            let saved = CubeLUT.saved()
            guard let self else { return }
            self.lock.lock(); self.pipeline = state; self.lock.unlock()
            if let saved { self.setCube(saved) }
        }
    }

    func source(color: ColorMode) {
        lock.lock(); _source = color; lock.unlock()
    }

    func push(_ pixels: CVPixelBuffer, rotated: Bool) {
        lock.lock(); latest = (pixels, rotated); lock.unlock()
    }

    /// A loaded .cube file, or nil to drop it.
    func setCube(_ lut: CubeLUT?) {
        let t = lut.flatMap { make3D(size: $0.size, data: $0.rgb) }
        lock.lock(); cube = t; lock.unlock()
    }

    private func make3D(size n: Int, data: [SIMD3<Float>]) -> MTLTexture? {
        guard let device, data.count == n * n * n else { return nil }
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba16Float
        d.width = n; d.height = n; d.depth = n
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        var half = [Float16](); half.reserveCapacity(n * n * n * 4)
        for c in data { half += [Float16(c.x), Float16(c.y), Float16(c.z), 1] }
        half.withUnsafeBytes { raw in
            t.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0,
                      withBytes: raw.baseAddress!, bytesPerRow: n * 8, bytesPerImage: n * n * 8)
        }
        return t
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        lock.lock()
        let frame = latest
        let look = _look
        let source = _source
        let cube = self.cube
        let pipeline = self.pipeline
        lock.unlock()
        guard let (pb, rotated) = frame, let pipeline, let queue, let cache,
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer() else { return }

        let fmt = CVPixelBufferGetPixelFormatType(pb)
        let bgra = fmt == kCVPixelFormatType_32BGRA
        let ten = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        var keep: [CVMetalTexture] = []
        func texture(_ plane: Int, _ format: MTLPixelFormat) -> MTLTexture? {
            let planar = CVPixelBufferIsPlanar(pb)
            let w = planar ? CVPixelBufferGetWidthOfPlane(pb, plane) : CVPixelBufferGetWidth(pb)
            let h = planar ? CVPixelBufferGetHeightOfPlane(pb, plane) : CVPixelBufferGetHeight(pb)
            var cv: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, format, w, h, plane, &cv)
            guard let cv else { return nil }
            keep.append(cv)
            return CVMetalTextureGetTexture(cv)
        }
        let t0 = bgra ? texture(0, .bgra8Unorm) : texture(0, ten ? .r16Unorm : .r8Unorm)
        let t1 = bgra ? t0 : texture(1, ten ? .rg16Unorm : .rg8Unorm)
        guard let t0, let t1 else { return }

        let W = Double(CVPixelBufferGetWidth(pb)), H = Double(CVPixelBufferGetHeight(pb))
        let crop = Camera.crop(vertical: look.vertical, uprightWidth: rotated ? H : W, uprightHeight: rotated ? W : H)
        let full = fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        var u = Uniforms(
            crop: SIMD4(Float(crop.minX), Float(crop.minY), Float(crop.width), Float(crop.height)),
            peak: look.peak,
            view: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
            input: bgra ? 1 : 0, rotated: rotated ? 1 : 0,
            transfer: bgra ? 0 : (source == .log ? 2 : source == .hdr ? 1 : 0),
            lut: look.lut == 3 && cube == nil ? 0 : look.lut,
            zebra: look.zebra ? 1 : 0, zebraLevel: look.zebraLevel,
            peaking: look.peaking ? 1 : 0, falseColor: look.falseColor ? 1 : 0,
            wide: source == .sdr ? 0 : 1, fullRange: full ? 1 : 0)

        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(t0, index: 0)
        enc.setFragmentTexture(t1, index: 1)
        enc.setFragmentTexture(cube ?? emptyLUT, index: 2)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.addCompletedHandler { _ in _ = keep }
        cmd.commit()
    }
}

/// The live picture inside the frame.
struct MonitorView: UIViewRepresentable {
    let monitor: Monitor

    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: monitor.device)
        v.colorPixelFormat = .bgra8Unorm
        v.framebufferOnly = true
        v.preferredFramesPerSecond = 60
        v.clearColor = MTLClearColor(red: 0.067, green: 0.067, blue: 0.067, alpha: 1)
        v.delegate = monitor
        v.isOpaque = true
        v.backgroundColor = UIColor(white: 0.067, alpha: 1)
        (v.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        return v
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}

// MARK: - .cube files

/// A 3D LUT read from a .cube file (the usual format for grading LUTs).
struct CubeLUT {
    var size: Int
    var rgb: [SIMD3<Float>]
    var name: String

    static var folder: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LUTs")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var savedURL: URL { folder.appendingPathComponent("custom.cube") }

    static func parse(_ text: String, name: String) -> CubeLUT? {
        var size = 0
        var rgb: [SIMD3<Float>] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("LUT_3D_SIZE") {
                size = Int(line.split(separator: " ").last ?? "") ?? 0
                continue
            }
            let parts = line.split(separator: " ").compactMap { Float($0) }
            if parts.count == 3, line.first.map({ $0.isNumber || $0 == "-" || $0 == "." }) == true {
                rgb.append(SIMD3(parts[0], parts[1], parts[2]))
            }
        }
        guard size >= 2, size <= 128, rgb.count == size * size * size else { return nil }
        return CubeLUT(size: size, rgb: rgb, name: name)
    }

    /// Copies a picked file in and reads it. Returns nil if it isn't a 3D .cube.
    static func importFile(_ url: URL) -> CubeLUT? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let lut = parse(text, name: url.deletingPathExtension().lastPathComponent) else { return nil }
        try? FileManager.default.removeItem(at: savedURL)
        try? text.write(to: savedURL, atomically: true, encoding: .utf8)
        return lut
    }

    static func saved() -> CubeLUT? {
        guard let text = try? String(contentsOf: savedURL, encoding: .utf8) else { return nil }
        return parse(text, name: "Custom")
    }
}
