import AVFoundation
import CoreVideo
import Metal
import QuartzCore
import SwiftUI
import VideoToolbox
import os

// AI motion and HDR boost (More → Picture enhancements).
//
// AI motion makes new frames: Apple's frame interpolation (VideoToolbox, iOS 26, on the Neural Engine)
// draws the picture halfway between two frames, so a 24 fps film plays at 48. (mpv's Smooth motion only
// times the film's own frames to the screen, or blends two of them.)
//
// HDR boost gives SDR video an HDR screen's extra brightness: the dark and middle tones stay as they
// are, and the brightest parts (lamps, sky, sparks) rise above the screen's normal white.
//
// Both work on AVPlayer's route: its decoded frames are read as they come, worked on, and drawn in a
// Metal layer over the player's own picture, which plays on underneath and shows again whenever this
// stops (Picture in Picture, AirPlay, a hot phone).

/// Which of the two a video gets, and why one it was asked for is missing.
struct JellyEnhancePlan: Equatable, Sendable {
    var motion = false
    var hdr = false
    var note: String?
    static let off = JellyEnhancePlan()
    var active: Bool { motion || hdr }

    static func make(motion: Bool, hdr: Bool, canSmooth: Bool, canHDR: Bool, sdr: Bool, size: CGSize, fps: Double,
                     constrained: Bool, reason: String) -> JellyEnhancePlan {
        guard motion || hdr else { return .off }
        guard !constrained else { return JellyEnhancePlan(note: "paused " + reason) }
        var plan = JellyEnhancePlan(), notes: [String] = []
        if hdr {
            if !canHDR { notes.append("HDR boost needs an HDR screen") }
            else if !sdr { notes.append("HDR boost: already HDR") }
            else { plan.hdr = true }
        }
        if motion {
            if !canSmooth { notes.append("AI motion isn’t available on this iPhone") }
            else if !sdr { notes.append("AI motion: not for HDR video") }
            else if size.width > 1920 || size.height > 1088 { notes.append("AI motion: up to 1080p") }
            else if fps <= 0 || fps >= 31 { notes.append(fps <= 0 ? "AI motion: unknown frame rate" : "AI motion: already \(Int(fps.rounded())) fps") }
            else { plan.motion = true }
        }
        plan.note = notes.isEmpty ? nil : notes.joined(separator: " · ")
        return plan
    }
}

/// How bright HDR boost makes a tone. The shader does the same sums.
enum JellyHDRCurve {
    /// Below this (linear light, 0–1) nothing changes: faces and shadows stay as graded.
    static let knee: Float = 0.25
    /// The brightest white, in multiples of the screen's normal white.
    static let peak: Float = 2.5
    static func gain(_ light: Float, peak: Float) -> Float {
        let rise = min(1, max(0, (light - knee) / (1 - knee)))
        return 1 + (max(1, peak) - 1) * rise * rise
    }
    /// A mostly white scene (snow, a title card) gets less, or it would dazzle. `level`: the picture's
    /// average signal, 0–1.
    static func eased(_ peak: Float, level: Float) -> Float {
        let bright = min(1, max(0, (level - 0.45) / 0.35))
        return 1 + (max(1, peak) - 1) * (1 - 0.7 * bright * bright * (3 - 2 * bright))
    }
}

/// A frame's brightness on a small grid: enough to see a cut, a frame repeated (anime), and how bright
/// the scene is.
struct JellyFrameGrid: Equatable, Sendable {
    static let columns = 32, rows = 18
    var cells: [Float]
    var level: Float { cells.isEmpty ? 0 : cells.reduce(0, +) / Float(cells.count) }

    enum Change { case none, motion, cut }
    /// A cut (nothing in between to draw), the same frame again, or movement.
    func change(from before: JellyFrameGrid) -> Change {
        guard cells.count == before.cells.count, !cells.isEmpty else { return .cut }
        var total: Float = 0, moved = 0
        for (now, then) in zip(cells, before.cells) {
            let step = abs(now - then)
            total += step
            if step > 0.12 { moved += 1 }
        }
        let mean = total / Float(cells.count)
        if mean < 0.0004 { return .none }
        // Most of the picture different at once is another shot.
        return Float(moved) / Float(cells.count) > 0.45 ? .cut : .motion
    }

    static func read(_ buffer: CVPixelBuffer) -> JellyFrameGrid? {
        guard CVPixelBufferGetPlaneCount(buffer) >= 1, CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        guard width >= columns, height >= rows else { return nil }
        let wide = JellyPixels.isTenBit(CVPixelBufferGetPixelFormatType(buffer))
        var cells: [Float] = []
        cells.reserveCapacity(columns * rows)
        for row in 0..<rows {
            let line = base + (row * height / rows + height / (2 * rows)) * stride
            for column in 0..<columns {
                let x = column * width / columns + width / (2 * columns)
                cells.append(wide ? Float(line.load(fromByteOffset: x * 2, as: UInt16.self)) / 65_535
                             : Float(line.load(fromByteOffset: x, as: UInt8.self)) / 255)
            }
        }
        return JellyFrameGrid(cells: cells)
    }
}

enum JellyPixels {
    static func isTenBit(_ format: OSType) -> Bool {
        format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    }
    static func isFullRange(_ format: OSType) -> Bool {
        format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    }
    /// The four numbers that turn a frame's colour differences into red, green and blue: Cr→R, Cb→G,
    /// Cr→G, Cb→B.
    static func matrix(_ buffer: CVPixelBuffer) -> SIMD4<Float> {
        let named = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
        if named == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String { return [1.402, -0.344136, -0.714136, 1.772] }
        if named == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String { return [1.4746, -0.164553, -0.571353, 1.8814] }
        // Not said: standard definition by its height, else 709.
        if named == nil, CVPixelBufferGetHeight(buffer) <= 576 { return [1.402, -0.344136, -0.714136, 1.772] }
        return [1.5748, -0.187324, -0.468124, 1.8556]
    }
    /// Where black and grey sit, and the scale to 0–1 and ±0.5.
    static func range(_ format: OSType) -> SIMD4<Float> {
        if isTenBit(format) {
            // Ten bits in the top of sixteen.
            let unit = Float(65_535) / 64
            return isFullRange(format) ? [0, 512 / unit, unit / 1023, unit / 1023] : [64 / unit, 512 / unit, unit / 876, unit / 896]
        }
        return isFullRange(format) ? [0, 128 / 255, 1, 1] : [16 / 255, 128 / 255, 255 / 219, 255 / 224]
    }
}

// MARK: Drawing

/// Draws a decoded frame into a Metal texture: its own colours, or with HDR boost.
final class JellyEnhanceRenderer: @unchecked Sendable {
    let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private var cache: CVMetalTextureCache?

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Corner { float4 at [[position]]; float2 uv; };
    vertex Corner jelly_corner(uint id [[vertex_id]]) {
        float2 p = float2((id << 1) & 2, id & 2);
        Corner c;
        c.at = float4(p * float2(2, -2) + float2(-1, 1), 0, 1);
        c.uv = p;
        return c;
    }
    // u[0]: Cr to R, Cb to G, Cr to G, Cb to B. u[1]: luma and chroma offsets, luma and chroma scales.
    // u[2]: the peak (1: colours as they are), the knee, a seed for the grain, unused.
    fragment float4 jelly_picture(Corner in [[stage_in]], texture2d<float> luma [[texture(0)]],
                                  texture2d<float> chroma [[texture(1)]], constant float4 *u [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float y = (luma.sample(s, in.uv).r - u[1].x) * u[1].z;
        float2 c = (chroma.sample(s, in.uv).rg - u[1].y) * u[1].w;
        // A grain finer than one step of the video, so a sky stretched brighter shows no bands.
        float grain = fract(sin(dot(in.at.xy + u[2].z, float2(12.9898, 78.233))) * 43758.5453) - 0.5;
        y += grain * (u[2].x > 1.0 ? 1.0 / 255.0 : 0.0);
        float3 rgb = saturate(float3(y + u[0].x * c.y, y + u[0].y * c.x + u[0].z * c.y, y + u[0].w * c.x));
        // The same curve iOS shows this video with.
        float3 light = pow(rgb, 1.961);
        float bright = mix(dot(light, float3(0.2126, 0.7152, 0.0722)), max3(light.r, light.g, light.b), 0.35);
        float rise = saturate((bright - u[2].y) / (1.0 - u[2].y));
        return float4(light * (1.0 + (u[2].x - 1.0) * rise * rise), 1);
    }
    """

    init?(format: MTLPixelFormat = .rgba16Float) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.source, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "jelly_corner")
        descriptor.fragmentFunction = library.makeFunction(name: "jelly_picture")
        descriptor.colorAttachments[0].pixelFormat = format
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device; self.queue = queue; self.pipeline = pipeline
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
    }

    /// `peak` 1 leaves the colours as they are. `shown` is called with the drawable to present, if any.
    @discardableResult
    func draw(_ buffer: CVPixelBuffer, to target: any MTLTexture, peak: Float, seed: Float, present: (any MTLDrawable)?) -> (any MTLCommandBuffer)? {
        guard let cache, CVPixelBufferGetPlaneCount(buffer) == 2 else { return nil }
        let format = CVPixelBufferGetPixelFormatType(buffer), wide = JellyPixels.isTenBit(format)
        var planes: [CVMetalTexture] = []
        for plane in 0..<2 {
            var made: CVMetalTexture?
            let kind: MTLPixelFormat = plane == 0 ? (wide ? .r16Unorm : .r8Unorm) : (wide ? .rg16Unorm : .rg8Unorm)
            CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, buffer, nil, kind, CVPixelBufferGetWidthOfPlane(buffer, plane),
                                                      CVPixelBufferGetHeightOfPlane(buffer, plane), plane, &made)
            guard let made else { return nil }
            planes.append(made)
        }
        guard let luma = CVMetalTextureGetTexture(planes[0]), let chroma = CVMetalTextureGetTexture(planes[1]),
              let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var numbers: [SIMD4<Float>] = [JellyPixels.matrix(buffer), JellyPixels.range(format), [max(1, peak), JellyHDRCurve.knee, seed, 0]]
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(luma, index: 0)
        encoder.setFragmentTexture(chroma, index: 1)
        encoder.setFragmentBytes(&numbers, length: MemoryLayout<SIMD4<Float>>.stride * numbers.count, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if let present { commands.present(present) }
        // The frame's textures stay until the GPU is done with them.
        let held = JellyHeld(planes)
        commands.addCompletedHandler { _ in held.release() }
        commands.commit()
        return commands
    }
}

/// Keeps something alive until the GPU (or the Neural Engine) has finished with it.
private final class JellyHeld<Value>: @unchecked Sendable {
    private var value: Value?
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func release() { lock.withLock { value = nil } }
}
private struct JellyUnchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

// MARK: Frames in between

/// Apple's low-latency frame interpolation: the picture halfway between two frames.
final class JellyInterpolator: @unchecked Sendable {
    static var isSupported: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        VTLowLatencyFrameInterpolationConfiguration.isSupported
        #endif
    }
    #if targetEnvironment(simulator)
    init?(width: Int, height: Int) { nil }
    var format: OSType { kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange }
    func between(_ before: CVPixelBuffer, _ after: CVPixelBuffer, index: Int64, done: @escaping @Sendable (CVPixelBuffer?) -> Void) { done(nil) }
    func end() {}
    #else
    private let processor = VTFrameProcessor()
    private let sources: CVPixelBufferPool
    private let destinations: CVPixelBufferPool
    let format: OSType
    private let lock = NSLock()
    /// The decoder's own buffers weren't taken: copies from then on.
    private var copies = false
    private var ended = false
    /// The last frame handed over as a copy (it's the next pass's first).
    private var lastCopy: (from: ObjectIdentifier, copy: CVPixelBuffer)?

    init?(width: Int, height: Int) {
        guard let configuration = VTLowLatencyFrameInterpolationConfiguration(frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 1) else { return nil }
        let source = configuration.sourcePixelBufferAttributes, destination = configuration.destinationPixelBufferAttributes
        format = (source[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value ?? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        guard let sources = Self.pool(source, width: width, height: height), let destinations = Self.pool(destination, width: width, height: height) else { return nil }
        self.sources = sources; self.destinations = destinations
        do { try processor.startSession(configuration: configuration) } catch {
            JellyEnhancer.log.error("AI motion didn't start: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
    private static func pool(_ attributes: [String: any Sendable], width: Int, height: Int) -> CVPixelBufferPool? {
        var all = attributes as [String: Any]
        if all[kCVPixelBufferWidthKey as String] == nil { all[kCVPixelBufferWidthKey as String] = width }
        if all[kCVPixelBufferHeightKey as String] == nil { all[kCVPixelBufferHeightKey as String] = height }
        all[kCVPixelBufferMetalCompatibilityKey as String] = true
        if all[kCVPixelBufferIOSurfacePropertiesKey as String] == nil { all[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: Any]() }
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, all as CFDictionary, &pool)
        return pool
    }
    private static func buffer(_ pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &made)
        return made
    }
    /// The planes copied row by row (the two may pad their rows differently).
    private func copy(_ from: CVPixelBuffer) -> CVPixelBuffer? {
        if let lastCopy, lastCopy.from == ObjectIdentifier(from) { return lastCopy.copy }
        guard let to = Self.buffer(sources), CVPixelBufferGetPlaneCount(to) == CVPixelBufferGetPlaneCount(from),
              CVPixelBufferGetPixelFormatType(to) == CVPixelBufferGetPixelFormatType(from) else { return nil }
        CVPixelBufferLockBaseAddress(from, .readOnly); CVPixelBufferLockBaseAddress(to, [])
        defer { CVPixelBufferUnlockBaseAddress(from, .readOnly); CVPixelBufferUnlockBaseAddress(to, []) }
        for plane in 0..<CVPixelBufferGetPlaneCount(from) {
            guard let source = CVPixelBufferGetBaseAddressOfPlane(from, plane), let target = CVPixelBufferGetBaseAddressOfPlane(to, plane) else { return nil }
            let read = CVPixelBufferGetBytesPerRowOfPlane(from, plane), write = CVPixelBufferGetBytesPerRowOfPlane(to, plane)
            let row = min(read, write)
            for line in 0..<min(CVPixelBufferGetHeightOfPlane(from, plane), CVPixelBufferGetHeightOfPlane(to, plane)) {
                memcpy(target + line * write, source + line * read, row)
            }
        }
        lastCopy = (ObjectIdentifier(from), to)
        return to
    }
    /// `done` gets the picture halfway, or nil. One at a time: the caller waits for the last.
    func between(_ before: CVPixelBuffer, _ after: CVPixelBuffer, index: Int64, done: @escaping @Sendable (CVPixelBuffer?) -> Void) {
        let copying = lock.withLock { copies }
        let first = copying ? copy(before) : before, second = copying ? copy(after) : after
        guard let first, let second, let between = Self.buffer(destinations),
              let previous = VTFrameProcessorFrame(buffer: first, presentationTimeStamp: CMTime(value: index * 2 - 2, timescale: 48)),
              let source = VTFrameProcessorFrame(buffer: second, presentationTimeStamp: CMTime(value: index * 2, timescale: 48)),
              let destination = VTFrameProcessorFrame(buffer: between, presentationTimeStamp: CMTime(value: index * 2 - 1, timescale: 48)),
              let parameters = VTLowLatencyFrameInterpolationParameters(sourceFrame: source, previousFrame: previous, interpolationPhase: [0.5], destinationFrames: [destination])
        else { done(nil); return }
        // The colours' description goes with it (the matrix is read when it's drawn).
        CVBufferPropagateAttachments(second, between)
        let made = JellyUnchecked(between), held = JellyHeld((first, second))
        processor.process(parameters: parameters) { [weak self] _, error in
            held.release()
            if let error {
                let retried = self?.lock.withLock { () -> Bool in defer { self?.copies = true }; return self?.copies ?? true } ?? true
                if !retried { JellyEnhancer.log.notice("AI motion copies frames from now on: \(error.localizedDescription, privacy: .public)") }
                done(nil)
            } else {
                done(made.value)
            }
        }
    }
    func end() {
        guard lock.withLock({ () -> Bool in defer { ended = true }; return !ended }) else { return }
        let processor = JellyUnchecked(processor)
        DispatchQueue.global(qos: .utility).async { processor.value.endSession() }
    }
    deinit { end() }
    #endif
}

// MARK: The loop

/// Reads the player's frames, makes the ones in between, and shows each at its time, on a thread of its
/// own (the main thread being busy for a moment doesn't hold the picture up).
final class JellyEnhanceLoop: NSObject, @unchecked Sendable {
    private struct Frame { let buffer: CVPixelBuffer; let time: Double; let grid: JellyFrameGrid? }
    struct Report: Sendable { let shown: Int; let made: Int; let late: Int }

    private let layer: CAMetalLayer
    private let output: AVPlayerItemVideoOutput
    private let renderer: JellyEnhanceRenderer
    private let motion: Bool
    private let period: Double
    private let interpolator: JellyInterpolator?
    /// Told (on the main actor) when the picture is this one's, and when the player's own should show.
    private let visible: @MainActor @Sendable (Bool) -> Void
    /// Told when making frames can't keep up on this video.
    private let tooHeavy: @MainActor @Sendable () -> Void

    // Shared with the main actor and the interpolator.
    private let lock = NSLock()
    private var frames: [Frame] = []
    private var working = false
    private var stopped = false
    private var playing = true
    private var headroom: Float = 1
    private var size = CGSize.zero
    private var redraw = false
    private var made = 0, late = 0, tries = 0
    // The loop's own.
    private var last: Frame?
    private var onScreen: Double?
    private var peak: Float = 1
    private var level: Float = 0.3
    private var lastArrival = 0.0
    private var showing = false
    private var index: Int64 = 1
    private var drawn = 0
    private var hdr: Bool
    private var linkRate: Float = 0

    init?(layer: CAMetalLayer, output: AVPlayerItemVideoOutput, renderer: JellyEnhanceRenderer, plan: JellyEnhancePlan, fps: Double, interpolator: JellyInterpolator?,
          visible: @escaping @MainActor @Sendable (Bool) -> Void, tooHeavy: @escaping @MainActor @Sendable () -> Void) {
        self.layer = layer; self.output = output; self.renderer = renderer
        self.motion = plan.motion && interpolator != nil; self.hdr = plan.hdr
        period = 1 / (fps > 1 ? fps : 24)
        self.interpolator = interpolator; self.visible = visible; self.tooHeavy = tooHeavy
        super.init()
    }

    func start() {
        let thread = Thread { [self] in
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            rate(link, busy: true)
            link.add(to: .current, forMode: .default)
            while !lock.withLock({ stopped }) { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.5)) }
            link.invalidate()
            interpolator?.end()
        }
        thread.name = "JellySpace picture"
        thread.qualityOfService = .userInteractive
        thread.start()
    }
    func stop() { lock.withLock { stopped = true; frames = [] } }
    func set(playing: Bool) { lock.withLock { self.playing = playing } }
    func set(headroom: Float) { lock.withLock { self.headroom = headroom } }
    func set(size: CGSize) { lock.withLock { self.size = size; redraw = true } }
    var report: Report { lock.withLock { Report(shown: drawn, made: made, late: late) } }

    /// Twice the video's rate with AI motion, else its own; ten a second while nothing moves.
    private func rate(_ link: CADisplayLink, busy: Bool) {
        let wanted = busy ? Float((motion ? 2 : 1) / period).rounded() : 10
        guard wanted != linkRate else { return }
        linkRate = wanted
        link.preferredFrameRateRange = CAFrameRateRange(minimum: wanted, maximum: max(wanted, busy ? 120 : 10), preferred: wanted)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard !lock.withLock({ stopped }) else { return }
        autoreleasepool { turn(link) }
    }
    private func turn(_ link: CADisplayLink) {
        let now = output.itemTime(forHostTime: link.targetTimestamp)
        guard now.isNumeric else { return }
        // With frames to make, the next one is asked for ahead of its time (the decoder has it ready).
        let ask = motion ? CMTimeAdd(now, CMTime(seconds: period, preferredTimescale: 90_000)) : now
        var fresh = false
        for time in [now, ask] where output.hasNewPixelBuffer(forItemTime: time) {
            var shown = CMTime.invalid
            guard let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) else { continue }
            arrived(buffer, at: shown.isNumeric ? shown.seconds : time.seconds)
            fresh = true
        }
        let host = CACurrentMediaTime()
        let isPlaying = lock.withLock { playing }
        if fresh { lastArrival = host }
        rate(link, busy: isPlaying || host - lastArrival < 1)
        // Playing with nothing coming (the video went to a TV or a window): the player's own picture again.
        if isPlaying, showing, host - lastArrival > 0.7 { say(false) }
        show(at: now.seconds)
    }
    private func say(_ on: Bool) {
        guard on != showing else { return }
        showing = on
        let visible = visible
        Task { @MainActor in visible(on) }
    }

    private func arrived(_ buffer: CVPixelBuffer, at time: Double) {
        let grid = JellyFrameGrid.read(buffer)
        let frame = Frame(buffer: buffer, time: time, grid: grid)
        let before = last
        last = frame
        if let grid { level += (grid.level - level) * 0.08 }
        let step = before.map { time - $0.time } ?? 0
        // Moved somewhere else: what was waiting is of the old place.
        if step < 0 || step > period * 4 { lock.withLock { frames = [] }; onScreen = nil }
        add(frame)
        guard motion, let before, let interpolator, step > period * 0.5, step < period * 1.6, let grid, let old = before.grid,
              grid.change(from: old) == .motion else { return }
        let free = lock.withLock { () -> Bool in tries += 1; if working { late += 1; return false }; working = true; return true }
        guard free else { checkLoad(); return }
        index += 1
        let middle = before.time + step / 2, held = JellyUnchecked(grid)
        interpolator.between(before.buffer, buffer, index: index) { [weak self] picture in
            guard let self else { return }
            let picture = picture.map { JellyUnchecked($0) }
            lock.withLock {
                working = false
                guard !stopped, let picture else { return }
                // Too late to show: the next frame is up already.
                if let newest = onScreenShared, newest >= middle { late += 1; return }
                made += 1
                insert(Frame(buffer: picture.value, time: middle, grid: held.value))
            }
        }
        checkLoad()
    }
    /// The time of the frame on screen, for the interpolator's thread.
    private var onScreenShared: Double?
    /// After ten seconds of trying, a third of the frames coming too late means it's more than this phone
    /// can do with this video.
    private func checkLoad() {
        let heavy = lock.withLock { () -> Bool in
            guard tries >= 240 else { return false }
            defer { tries = 0; late = 0 }
            return late > 80
        }
        guard heavy else { return }
        let tooHeavy = tooHeavy
        Task { @MainActor in tooHeavy() }
    }
    private func add(_ frame: Frame) { lock.withLock { insert(frame) } }
    /// In order of time (the lock is held).
    private func insert(_ frame: Frame) {
        let place = frames.firstIndex { $0.time > frame.time } ?? frames.count
        if place > 0, abs(frames[place - 1].time - frame.time) < 0.0005 { frames[place - 1] = frame; return }
        frames.insert(frame, at: place)
        if frames.count > 8 { frames.removeFirst(frames.count - 8) }
    }

    private func show(at time: Double) {
        let (frame, room, wanted, again) = lock.withLock { () -> (Frame?, Float, CGSize, Bool) in
            // The latest whose time has come (within a third of a frame).
            let due = frames.lastIndex { $0.time <= time + period / (motion ? 6 : 3) }
            let picked = due.map { frames[$0] }
            if let due, due > 0 { frames.removeFirst(due) }
            defer { redraw = false }
            return (picked, headroom, size, redraw)
        }
        guard let frame, wanted.width > 1, wanted.height > 1 else { return }
        let goal = hdr ? JellyHDRCurve.eased(min(JellyHDRCurve.peak, max(1, room)), level: level) : 1
        let settling = abs(goal - peak) > 0.01
        guard frame.time != onScreen || again || settling else { return }
        peak += (goal - peak) * 0.06
        if layer.drawableSize != wanted { layer.drawableSize = wanted }
        guard let drawable = layer.nextDrawable() else { return }
        renderer.draw(frame.buffer, to: drawable.texture, peak: peak, seed: Float(drawn % 97), present: drawable)
        onScreen = frame.time
        lock.withLock { onScreenShared = frame.time; drawn += 1 }
        say(true)
    }
}

// MARK: The player's side

/// Runs AI motion and HDR boost for the video playing, and lets go when they can't.
@MainActor @Observable final class JellyEnhancer {
    nonisolated static let log = Logger(subsystem: "com.amit29533.TwilDiary.player", category: "enhance")

    private(set) var plan = JellyEnhancePlan.off
    /// This video is too much for AI motion on this phone (until the next one).
    private(set) var tooHeavy = false
    /// The Metal picture is up (else the player's own shows).
    private(set) var visible = false
    @ObservationIgnored let view = JellyEnhanceView()
    @ObservationIgnored private weak var item: AVPlayerItem?
    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    @ObservationIgnored private var loop: JellyEnhanceLoop?
    @ObservationIgnored private var running: (item: ObjectIdentifier, plan: JellyEnhancePlan, fps: Double, size: CGSize)?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var videoFor = ""

    static var canSmooth: Bool { JellyInterpolator.isSupported }
    static var canHDR: Bool { JellyScreen.potentialHeadroom > 1.4 }

    struct Wanted: Equatable {
        var motion: Bool, hdr: Bool
        var sdr: Bool
        var size: CGSize
        var fps: Double
        var constrained: Bool
        var video: String
    }

    /// Set for the video playing: starts, changes or stops as needed.
    func update(_ wanted: Wanted, item: AVPlayerItem?, playing: Bool) {
        if videoFor != wanted.video { videoFor = wanted.video; tooHeavy = false }
        var next = JellyEnhancePlan.make(motion: wanted.motion && !tooHeavy, hdr: wanted.hdr, canSmooth: Self.canSmooth, canHDR: Self.canHDR, sdr: wanted.sdr,
                                         size: wanted.size, fps: wanted.fps, constrained: wanted.constrained, reason: JellyPower.shared.reason)
        if tooHeavy, wanted.motion { next.note = "AI motion: too much for this video" }
        if next.active, item == nil { next = JellyEnhancePlan(note: "only on the standard decoder") }
        if plan != next { plan = next }
        guard next.active, let item, wanted.size.width > 0 else { stop(); return }
        if let running, running.item == ObjectIdentifier(item), running.plan.motion == next.motion, running.plan.hdr == next.hdr,
           running.fps == wanted.fps, running.size == wanted.size {
            loop?.set(playing: playing)
            return
        }
        start(item, plan: next, fps: wanted.fps, size: wanted.size, playing: playing)
    }
    private func start(_ item: AVPlayerItem, plan: JellyEnhancePlan, fps: Double, size: CGSize, playing: Bool) {
        stop()
        let interpolator = plan.motion ? JellyInterpolator(width: Int(size.width), height: Int(size.height)) : nil
        guard let renderer = JellyEnhanceRenderer(), let layer = view.metal else { return }
        guard plan.hdr || interpolator != nil else { self.plan = JellyEnhancePlan(note: "AI motion isn’t available for this video"); return }
        layer.device = renderer.device
        layer.pixelFormat = .rgba16Float
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 3
        layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        layer.wantsExtendedDynamicRangeContent = plan.hdr
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: interpolator?.format ?? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
        ])
        item.add(output)
        self.output = output; self.item = item
        let made = JellyEnhanceLoop(layer: layer, output: output, renderer: renderer, plan: plan, fps: fps, interpolator: interpolator, visible: { [weak self] on in
            guard let self, self.output === output else { return }
            withAnimation(.easeInOut(duration: 0.25)) { self.visible = on }
        }, tooHeavy: { [weak self] in
            guard let self, self.output === output, !self.tooHeavy else { return }
            Self.log.notice("AI motion can't keep up with this video")
            self.tooHeavy = true
        })
        guard let made else { stop(); return }
        loop = made
        running = (ObjectIdentifier(item), plan, fps, size)
        view.video = size
        view.resized = { [weak made] in made?.set(size: $0) }
        view.setNeedsLayout()
        made.set(playing: playing)
        made.start()
        Self.log.notice("on: motion \(plan.motion), hdr \(plan.hdr), \(Int(size.width))x\(Int(size.height)) at \(fps, format: .fixed(precision: 3))")
        // How much brighter than white the screen can go now (it changes with its brightness).
        watch = Task { [weak made] in
            while !Task.isCancelled, let made {
                made.set(headroom: Float(JellyScreen.headroom))
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
    func stop() {
        watch?.cancel(); watch = nil
        loop?.stop(); loop = nil
        if let output { item?.remove(output) }
        output = nil; running = nil
        view.resized = nil
        if visible { visible = false }
    }
    /// For Playback info: "24 → 48 fps", "HDR 2.1×".
    var line: String {
        guard plan.active, visible else { return plan.note ?? "Off" }
        var parts: [String] = []
        if plan.motion, let fps = running?.fps { parts.append("\(Int(fps.rounded())) → \(Int((fps * 2).rounded())) fps") }
        if plan.hdr { parts.append(String(format: "HDR %.1f×", min(Double(JellyHDRCurve.peak), Double(JellyScreen.headroom)))) }
        return parts.joined(separator: " · ")
    }
}

/// The Metal picture, at the size and place the player's own has.
final class JellyEnhanceView: UIView {
    let metal: CAMetalLayer? = CAMetalLayer()
    var video = CGSize.zero
    var filling = false { didSet { if filling != oldValue { setNeedsLayout() } } }
    var resized: ((CGSize) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        if let metal { layer.addSublayer(metal) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The video's rectangle in the view: all of it (Fit), or covering the view (Fill).
    nonisolated static func rect(video: CGSize, in bounds: CGSize, filling: Bool) -> CGRect {
        guard video.width > 0, video.height > 0, bounds.width > 0, bounds.height > 0 else { return CGRect(origin: .zero, size: bounds) }
        let scale = filling ? max(bounds.width / video.width, bounds.height / video.height) : min(bounds.width / video.width, bounds.height / video.height)
        let size = CGSize(width: video.width * scale, height: video.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let metal else { return }
        let place = Self.rect(video: video, in: bounds.size, filling: filling)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metal.frame = place
        let scale = window?.screen.scale ?? traitCollection.displayScale
        metal.contentsScale = scale
        CATransaction.commit()
        resized?(CGSize(width: (place.width * scale).rounded(), height: (place.height * scale).rounded()))
    }
}

struct JellyEnhanceSurface: UIViewRepresentable {
    let enhancer: JellyEnhancer
    let fill: JellyFill
    func makeUIView(context: Context) -> JellyEnhanceView { enhancer.view }
    func updateUIView(_ view: JellyEnhanceView, context: Context) { view.filling = fill == .fill }
}
