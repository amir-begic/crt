import AppKit
import CoreVideo
import CRTCore
import CRTMedia
import Foundation
import Metal
import QuartzCore
import os

/// Byte-for-byte mirror of `FrameUniforms` in `CRTShaders.metal`.
public struct MetalFrameUniforms {
    public var time: Float = 0
    public var bpm: Float = 128
    public var beatPosition: Float = 0
    public var beatPhase: Float = 0

    public var barPhase: Float = 0
    public var subBass: Float = 0
    public var kick: Float = 0
    public var lowMid: Float = 0

    public var mid: Float = 0
    public var high: Float = 0
    public var air: Float = 0
    public var rms: Float = 0

    public var kickOnset: Float = 0
    public var snareOnset: Float = 0
    public var hiHatOnset: Float = 0
    public var energy: Float = 0

    public var buildupTension: Float = 0
    public var dropImpulse: Float = 0
    public var crossfader: Float = 0
    public var morphMode: Int32 = 0

    public var overlayOpacity: Float = 0
    public var overlayBlendMode: Int32 = 0
    public var proceduralKind: Int32 = 1
    public var proceduralOpacity: Float = 0.45

    public var proceduralBlendMode: Int32 = 1
    public var feedbackDecay: Float = 0.18
    public var feedbackZoom: Float = 0.008
    public var feedbackRotation: Float = 0.004

    public var crtIntensity: Float = 0.55
    public var scanlineDensity: Float = 240.0
    public var curvature: Float = 0.14
    public var bloomAmount: Float = 0.35

    public var glitchAmount: Float = 0
    public var liquidWarp: Float = 0.08
    public var chromaticAberration: Float = 0.004
    public var glyphAmount: Float = 0
    public var codeAmount: Float = 0
    public var codeCellScale: Float = 2

    public var strobeIntensity: Float = 0
    public var hueFlipAmount: Float = 0
    public var zoomPunch: Float = 0
    public var masterDimmer: Float = 1.0

    public var macroX: Float = 0.5
    public var macroY: Float = 0.5
    public var resolutionX: Float = 1920
    public var resolutionY: Float = 1080

    public var hasDeckA: Int32 = 0
    public var hasDeckB: Int32 = 0
    public var hasOverlay: Int32 = 0
    /// GLYPH glyph pixel size at 1080p (took the old `_pad0` slot, so the layout is unchanged).
    public var glyphCellScale: Float = 2

    // Must match the Metal `FrameUniforms` field for field (all 4-byte scalars).
    public var tileCount: Float = 1
    public var slitScanDepth: Float = 0
    public var historyNewest: Int32 = 0
    public var historyFilled: Int32 = 0
    public var historyCapacity: Int32 = 0
    public var typeFlashAmount: Float = 0
    public var typeFlashSize: Float = 0.6
    public var typeWordCount: Int32 = 0
    public var sourceKind: Int32 = 0
    public var sourceOpacity: Float = 1
    public var sourceBlendMode: Int32 = 0
    public var sourceColorRange: Float = 1
    public var sourceColorAR: Float = 0
    public var sourceColorAG: Float = 0
    public var sourceColorAB: Float = 0
    public var sourceColorBR: Float = 0
    public var sourceColorBG: Float = 0
    public var sourceColorBB: Float = 0
    public var typeFlashUnderText: Float = 0
    public var segmentAmount: Float = 0
    public var segmentCellScale: Float = 2
    public var xrayAmount: Float = 0
    public var xraySmear: Float = 0
    public var hasSourceCamera: Int32 = 0

    public init() {}
}

/// Real-time GPU telemetry exposed to the Control Deck.
public struct RenderTelemetry: Sendable {
    public var fps: Double = 60.0
    public var gpuFrameTimeMs: Double = 0.0
    public var renderWidth: Int = 1920
    public var renderHeight: Int = 1080

    public init(fps: Double = 60.0, gpuFrameTimeMs: Double = 0.0, renderWidth: Int = 1920, renderHeight: Int = 1080) {
        self.fps = fps
        self.gpuFrameTimeMs = gpuFrameTimeMs
        self.renderWidth = renderWidth
        self.renderHeight = renderHeight
    }
}

/// Low-latency Metal-backed `NSView` driving either the external HDMI fullscreen projector
/// or the Control Deck live preview pane.
public final class MetalSurfaceView: NSView {
    public let metalLayer = CAMetalLayer()

    public init(device: MTLDevice, lowLatencyDoubleBuffer: Bool = true) {
        super.init(frame: .zero)
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.presentsWithTransaction = false
        metalLayer.displaySyncEnabled = true
        metalLayer.maximumDrawableCount = lowLatencyDoubleBuffer ? 2 : 3
        // Layer-backed via makeBackingLayer(); content comes only from Metal presents, so
        // AppKit must never redraw or invalidate this view on its own.
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .never
    }

    public override func makeBackingLayer() -> CALayer {
        metalLayer
    }

    /// Called on the main thread when the view's window starts or stops being visible
    /// (minimised, fully covered, on another Space). Also called once when the view moves
    /// into a window.
    public var onVisibilityChange: ((Bool) -> Void)?
    private var windowObservers: [NSObjectProtocol] = []

    /// Whether any part of the view's window is on screen. (Occlusion already covers a
    /// minimised window; `isMiniaturized` is still true while it un-minimises, so it isn't used.)
    public var isShownOnScreen: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        return window.occlusionState.contains(.visible)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers = []
        if let window {
            let names: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification
            ]
            windowObservers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reportVisibility() }
                }
            }
        }
        reportVisibility()
    }

    private func reportVisibility() {
        onVisibilityChange?(isShownOnScreen)
    }

    deinit {
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    public override var wantsUpdateLayer: Bool { true }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    public override func layout() {
        super.layout()
        updateDrawableSize()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    public func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        if metalLayer.contentsScale != scale {
            metalLayer.contentsScale = scale
        }
        let w = max(1, Int(bounds.width * scale))
        let h = max(1, Int(bounds.height * scale))
        if Int(metalLayer.drawableSize.width) != w || Int(metalLayer.drawableSize.height) != h {
            metalLayer.drawableSize = CGSize(width: w, height: h)
        }
    }
}

/// 16-bit linear HDR (`rgba16Float`) Metal 3 Render Graph for Apple Silicon.
///
/// A frame's zero-copy textures, kept until the GPU is done with them. It holds their cache too
/// and lets the textures go first: a texture released after its cache is gone crashes in
/// CoreVideo (an engine can be deallocated while its last frame is still on the GPU).
private final class FrameTextures: @unchecked Sendable {
    private var textures: [CVMetalTexture?]
    private let cache: CVMetalTextureCache?

    init(textures: [CVMetalTexture?], cache: CVMetalTextureCache?) {
        self.textures = textures
        self.cache = cache
    }

    deinit {
        textures.removeAll()
    }
}

/// Which of a frame's inputs are live cameras, and how each is framed. nil = a file, shown as
/// it is.
public struct CameraInputs: Sendable {
    public var deckA: CameraFraming?
    public var deckB: CameraFraming?
    public var overlay: CameraFraming?
    public var source: CameraFraming?

    public init(deckA: CameraFraming? = nil, deckB: CameraFraming? = nil,
                overlay: CameraFraming? = nil, source: CameraFraming? = nil) {
        self.deckA = deckA
        self.deckB = deckB
        self.overlay = overlay
        self.source = source
    }
}

/// Renders the full dual-deck + overlay + procedural + feedback + CRT master pipeline ONCE
/// per vsync inside a single `MTLCommandBuffer`, then zero-copy blits to both the external
/// HDMI fullscreen output layer and the Control Deck preview.
public final class MetalRenderEngine: @unchecked Sendable {
    public let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private var textureCache: CVMetalTextureCache?

    // Compiled render pipelines
    private let compositePipeline: MTLRenderPipelineState
    private let feedbackPipeline: MTLRenderPipelineState
    private let masterFXPipeline: MTLRenderPipelineState
    private let blitPipeline: MTLRenderPipelineState
    private let historyPipeline: MTLRenderPipelineState
    private let preFXPipeline: MTLRenderPipelineState

    // SLIT-SCAN frame history: a ring of downscaled recent frames (~0.8 s at 60 fps, ~64 MB).
    static let historyCapacity = 48
    static let historyFormat: MTLPixelFormat = .rg11b10Float
    private let historyTexture: MTLTexture
    private var historyNewest = 0
    private var historyFilled = 0
    /// Scene after TILE / SLIT-SCAN; only rendered while one of them is active.
    private var preFXTexture: MTLTexture!

    // TYPE FLASH word atlas: one 4:1 slice per word, rebuilt only when the words change.
    static let typeSliceSize = (width: 2048, height: 512)
    private let typeAtlasLock: OSAllocatedUnfairLock<(texture: MTLTexture, count: Int)>
    private let emptyTypeAtlas: MTLTexture

    // 16-bit Linear HDR offscreen render targets
    private var renderWidth: Int = 1920
    private var renderHeight: Int = 1080
    private var compositeTexture: MTLTexture!
    private var feedbackTextures: [MTLTexture] = []
    private var feedbackPingIndex: Int = 0
    private var masterOutputTexture: MTLTexture!
    /// Camera inputs after framing, one per input (deck A, deck B, overlay, source layer); made
    /// when a camera is first shown there. sRGB like the deck textures, so sampling decodes.
    private var cameraTextures: [MTLTexture?] = [nil, nil, nil, nil]
    private let cameraFitPipeline: MTLRenderPipelineState
    static let cameraFormat: MTLPixelFormat = .bgra8Unorm_srgb
    static let maxCameraWidth = 1920

    // 1x1 black placeholder texture + 1D audio textures
    private let blackPlaceholderTexture: MTLTexture
    private let waveformTexture: MTLTexture
    private let spectrumTexture: MTLTexture

    // Presentable target layers (HDMI fullscreen + Control Deck preview). CAMetalLayer isn't
    // Sendable; the lock only hands the references from the main thread (attach) to the render
    // thread, which is the only place that calls nextDrawable/present, so unchecked is safe.
    private let layerLock = OSAllocatedUnfairLock<(hdmi: CAMetalLayer?, preview: CAMetalLayer?)>(uncheckedState: (nil, nil))
    public let telemetryBuffer = TripleBuffer<RenderTelemetry>(initialValue: RenderTelemetry())
    /// While recording, each frame is also drawn into one of the recorder's buffers.
    private let recorderLock = OSAllocatedUnfairLock<SetRecorder?>(uncheckedState: nil)

    /// Starts (or with nil, stops) drawing frames into `recorder`.
    public func setRecorder(_ recorder: SetRecorder?) {
        recorderLock.withLockUnchecked { $0 = recorder }
    }

    /// The size frames are rendered at, e.g. to record at the output resolution.
    public var renderSize: (width: Int, height: Int) {
        let telemetry = telemetryBuffer.read()
        return (telemetry.renderWidth, telemetry.renderHeight)
    }

    private var fpsWindowStart: CFTimeInterval = 0
    private var fpsWindowFrames = 0
    private var smoothedFPS: Double = 60.0
    private var startTime: CFTimeInterval = ProcessInfo.processInfo.systemUptime

    public init() throws {
        guard let gpu = MTLCreateSystemDefaultDevice(),
              let queue = gpu.makeCommandQueue() else {
            throw NSError(domain: "CRTRender", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to initialize Apple Metal 3 GPU device"
            ])
        }
        self.device = gpu
        self.commandQueue = queue

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, gpu, nil, &cache)
        self.textureCache = cache

        let library = try Self.loadShaderLibrary(device: gpu)

        self.compositePipeline = try Self.makePipeline(
            device: gpu, library: library, fragment: "composite_decks_fragment", pixelFormat: .rgba16Float
        )
        self.feedbackPipeline = try Self.makePipeline(
            device: gpu, library: library, fragment: "feedback_fragment", pixelFormat: .rgba16Float
        )
        self.masterFXPipeline = try Self.makePipeline(
            device: gpu, library: library, fragment: "master_fx_fragment", pixelFormat: .bgra8Unorm
        )
        self.blitPipeline = try Self.makePipeline(
            device: gpu, library: library, fragment: "blit_output_fragment", pixelFormat: .bgra8Unorm
        )
        self.cameraFitPipeline = try Self.makePipeline(
            device: gpu, library: library, fragment: "camera_fit_fragment", pixelFormat: Self.cameraFormat
        )
        self.historyPipeline = try Self.makePipeline(
            device: gpu, library: library, fragment: "history_copy_fragment", pixelFormat: Self.historyFormat
        )
        self.preFXPipeline = try Self.makePipeline(
            device: gpu, library: library, fragment: "punch_prefx_fragment", pixelFormat: .rgba16Float
        )

        let historyDesc = MTLTextureDescriptor()
        historyDesc.textureType = .type2DArray
        historyDesc.pixelFormat = Self.historyFormat
        historyDesc.width = 768
        historyDesc.height = 432
        historyDesc.arrayLength = Self.historyCapacity
        historyDesc.storageMode = .private
        historyDesc.usage = [.renderTarget, .shaderRead]
        self.historyTexture = gpu.makeTexture(descriptor: historyDesc)!

        let emptyAtlas = Self.makeTypeAtlasTexture(device: gpu, slices: 1, width: 1, height: 1)
        self.emptyTypeAtlas = emptyAtlas
        self.typeAtlasLock = OSAllocatedUnfairLock(uncheckedState: (emptyAtlas, 0))

        // 1x1 black fallback texture
        let blackDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: 1, height: 1, mipmapped: false
        )
        blackDesc.usage = [.shaderRead]
        self.blackPlaceholderTexture = gpu.makeTexture(descriptor: blackDesc)!
        var zeroPixel: UInt32 = 0
        self.blackPlaceholderTexture.replace(
            region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zeroPixel, bytesPerRow: 4
        )

        // 1D Audio Waveform & FFT Spectrum textures
        let wfDesc = MTLTextureDescriptor()
        wfDesc.textureType = .type1D
        wfDesc.pixelFormat = .r32Float
        wfDesc.width = AudioTexturePayload.waveformCount
        wfDesc.usage = [.shaderRead]
        self.waveformTexture = gpu.makeTexture(descriptor: wfDesc)!

        let spDesc = MTLTextureDescriptor()
        spDesc.textureType = .type1D
        spDesc.pixelFormat = .r32Float
        spDesc.width = AudioTexturePayload.spectrumCount
        spDesc.usage = [.shaderRead]
        self.spectrumTexture = gpu.makeTexture(descriptor: spDesc)!

        allocateRenderTargets(width: renderWidth, height: renderHeight)
    }

    public func attachHDMIOutputLayer(_ layer: CAMetalLayer?) {
        layerLock.withLockUnchecked { $0.hdmi = layer }
    }

    public func attachPreviewLayer(_ layer: CAMetalLayer?) {
        layerLock.withLockUnchecked { $0.preview = layer }
        previewFlight.withLock { $0 = PreviewFlight() }
    }

    /// Detaches `layer` only if it is still the preview target. The preview moves between the
    /// Control Deck and the pop-out window, and the view being torn down must not detach the
    /// layer that has just taken over.
    public func detachPreviewLayer(_ layer: CAMetalLayer) {
        let detached = layerLock.withLockUnchecked { state -> Bool in
            guard state.preview === layer else { return false }
            state.preview = nil
            return true
        }
        if detached { previewFlight.withLock { $0 = PreviewFlight() } }
    }

    /// Preview layers whose window can't be seen. macOS doesn't show their frames, so their
    /// drawables never come back and `nextDrawable()` would block the render thread (and with
    /// it the next HDMI frame). The preview isn't drawn at all while its layer is in here.
    private let hiddenPreviewLayers = OSAllocatedUnfairLock(initialState: Set<ObjectIdentifier>())

    /// Tells the engine whether `layer`'s window is visible. Call from the preview view.
    public func setPreviewLayerVisible(_ layer: CAMetalLayer, _ visible: Bool) {
        let id = ObjectIdentifier(layer)
        let changed = hiddenPreviewLayers.withLock { hidden -> Bool in
            visible ? hidden.remove(id) != nil : hidden.insert(id).inserted
        }
        // Drawables handed out before it was hidden may never be reported as shown.
        if changed && visible { previewFlight.withLock { $0 = PreviewFlight() } }
    }

    /// The current preview target (tests only).
    public var previewLayerForTesting: CAMetalLayer? {
        layerLock.withLockUnchecked { $0.preview }
    }

    /// Asks for a new render size. Called from the main thread; the render thread swaps its
    /// textures at the start of its next frame, so a frame in flight never loses them.
    public func setRenderResolution(width: Int, height: Int) {
        let clampedW = min(max(width, 640), 3840)
        let clampedH = min(max(height, 360), 2160)
        pendingRenderSize.withLock { $0 = (clampedW, clampedH) }
    }

    private let pendingRenderSize = OSAllocatedUnfairLock<(width: Int, height: Int)?>(initialState: nil)

    private func applyPendingRenderSize() {
        guard let size = pendingRenderSize.withLock({ p -> (width: Int, height: Int)? in
            defer { p = nil }
            return p
        }) else { return }
        guard size.width != renderWidth || size.height != renderHeight else { return }
        allocateRenderTargets(width: size.width, height: size.height)
    }

    /// Executes one full frame of the 16-bit HDR render graph inside a single `MTLCommandBuffer`.
    public func renderFrame(
        hostTime: CFTimeInterval,
        params: MasterShaderParams,
        audio: AudioAnalysisSnapshot,
        audioTextures: AudioTexturePayload,
        beat: BeatSnapshot,
        deckABuffer: CVPixelBuffer?,
        deckBBuffer: CVPixelBuffer?,
        overlayBuffer: CVPixelBuffer?,
        sourceCameraBuffer: CVPixelBuffer? = nil,
        cameras: CameraInputs = CameraInputs()
    ) {
        applyPendingRenderSize()
        // Count frames over ~0.5 s windows: a stable, true frame rate rather than an average
        // of per-frame intervals, which jitter with every scheduling hiccup.
        let frameStart = ProcessInfo.processInfo.systemUptime
        if fpsWindowStart == 0 { fpsWindowStart = frameStart }
        fpsWindowFrames += 1
        let windowElapsed = frameStart - fpsWindowStart
        if windowElapsed >= 0.5 {
            smoothedFPS = Double(fpsWindowFrames) / windowElapsed
            fpsWindowFrames = 0
            fpsWindowStart = frameStart
        }

        // 1. Upload latest 1D audio waveform & FFT textures (tiny: 3 KB total)
        audioTextures.waveform.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                waveformTexture.replace(
                    region: MTLRegionMake1D(0, min(ptr.count, AudioTexturePayload.waveformCount)),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: 0
                )
            }
        }
        audioTextures.spectrum.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                spectrumTexture.replace(
                    region: MTLRegionMake1D(0, min(ptr.count, AudioTexturePayload.spectrumCount)),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: 0
                )
            }
        }

        // 2. Wrap IOSurface video frames zero-copy into Metal textures
        let cvTexA = deckABuffer.flatMap { makeZeroCopyTexture(from: $0) }
        let cvTexB = deckBBuffer.flatMap { makeZeroCopyTexture(from: $0) }
        let cvTexOv = overlayBuffer.flatMap { makeZeroCopyTexture(from: $0) }

        let cvTexSrc = sourceCameraBuffer.flatMap { makeZeroCopyTexture(from: $0) }

        var texA = cvTexA.flatMap { CVMetalTextureGetTexture($0) }
        var texB = cvTexB.flatMap { CVMetalTextureGetTexture($0) }
        var texOv = cvTexOv.flatMap { CVMetalTextureGetTexture($0) }
        var texSrc = cvTexSrc.flatMap { CVMetalTextureGetTexture($0) }

        // 3. Populate per-frame GPU uniform struct
        var uniforms = MetalFrameUniforms()
        uniforms.time = Float(frameStart - startTime)
        uniforms.bpm = Float(beat.bpm)
        uniforms.beatPosition = Float(beat.beatPosition)
        uniforms.beatPhase = Float(beat.beatPhase)
        uniforms.barPhase = Float(beat.barPhase)
        uniforms.subBass = audio.subBass
        uniforms.kick = audio.kick
        uniforms.lowMid = audio.lowMid
        uniforms.mid = audio.mid
        uniforms.high = audio.high
        uniforms.air = audio.air
        uniforms.rms = audio.rms
        uniforms.kickOnset = audio.kickOnset
        uniforms.snareOnset = audio.snareOnset
        uniforms.hiHatOnset = audio.hiHatOnset
        uniforms.energy = audio.energy
        uniforms.buildupTension = audio.buildupTension
        uniforms.dropImpulse = audio.dropImpulse
        uniforms.crossfader = params.crossfader
        uniforms.morphMode = params.morphMode.rawValue
        uniforms.overlayOpacity = params.overlayOpacity
        uniforms.overlayBlendMode = params.overlayBlendMode.rawValue
        uniforms.proceduralKind = params.proceduralKind.rawValue
        uniforms.proceduralOpacity = params.proceduralOpacity
        uniforms.proceduralBlendMode = params.proceduralBlendMode.rawValue
        uniforms.sourceKind = params.sourceKind.rawValue
        uniforms.sourceOpacity = params.sourceOpacity
        uniforms.sourceBlendMode = params.sourceBlendMode.rawValue
        uniforms.sourceColorRange = params.sourceColorRange
        uniforms.sourceColorAR = params.sourceColorA.r
        uniforms.sourceColorAG = params.sourceColorA.g
        uniforms.sourceColorAB = params.sourceColorA.b
        uniforms.sourceColorBR = params.sourceColorB.r
        uniforms.sourceColorBG = params.sourceColorB.g
        uniforms.sourceColorBB = params.sourceColorB.b
        uniforms.feedbackDecay = params.feedbackDecay
        uniforms.feedbackZoom = params.feedbackZoom
        uniforms.feedbackRotation = params.feedbackRotation
        uniforms.crtIntensity = params.crtIntensity
        uniforms.scanlineDensity = params.scanlineDensity
        uniforms.curvature = params.curvature
        uniforms.bloomAmount = params.bloomAmount
        uniforms.glitchAmount = params.glitchAmount
        uniforms.liquidWarp = params.liquidWarp
        uniforms.chromaticAberration = params.chromaticAberration
        uniforms.glyphAmount = params.glyphAmount
        uniforms.codeAmount = params.codeAmount
        uniforms.codeCellScale = params.codeCellScale
        uniforms.glyphCellScale = params.glyphCellScale
        uniforms.strobeIntensity = params.strobeIntensity
        uniforms.hueFlipAmount = params.hueFlipAmount
        uniforms.zoomPunch = params.zoomPunch
        uniforms.masterDimmer = params.masterDimmer
        uniforms.macroX = params.macroX
        uniforms.macroY = params.macroY
        uniforms.resolutionX = Float(renderWidth)
        uniforms.resolutionY = Float(renderHeight)
        uniforms.hasDeckA = texA != nil ? 1 : 0
        uniforms.hasDeckB = texB != nil ? 1 : 0
        uniforms.hasOverlay = texOv != nil ? 1 : 0
        uniforms.tileCount = params.tileCount
        uniforms.slitScanDepth = params.slitScanDepth
        uniforms.typeFlashAmount = params.typeFlashAmount
        uniforms.typeFlashSize = params.typeFlashSize
        uniforms.typeFlashUnderText = params.typeFlashUnderText
        uniforms.segmentAmount = params.segmentAmount
        uniforms.segmentCellScale = params.segmentCellScale
        uniforms.xrayAmount = params.xrayAmount
        uniforms.xraySmear = params.xraySmear

        // This frame goes into the next history slice (written below, before the scene punch-ins).
        historyNewest = (historyNewest + 1) % Self.historyCapacity
        historyFilled = min(historyFilled + 1, Self.historyCapacity)
        uniforms.historyNewest = Int32(historyNewest)
        uniforms.historyFilled = Int32(historyFilled)
        uniforms.historyCapacity = Int32(Self.historyCapacity)
        let typeAtlas = typeAtlasLock.withLockUnchecked { $0 }
        uniforms.typeWordCount = Int32(typeAtlas.count)

        guard let cmdBuffer = commandQueue.makeCommandBuffer() else { return }

        // Pass 0: Camera inputs, cropped to the output's shape (mirror, zoom) -> cameraTextures.
        // Files skip this: they are sampled as they are.
        texA = fitCamera(texA, framing: cameras.deckA, slot: 0, cmdBuffer: cmdBuffer)
        texB = fitCamera(texB, framing: cameras.deckB, slot: 1, cmdBuffer: cmdBuffer)
        texOv = fitCamera(texOv, framing: cameras.overlay, slot: 2, cmdBuffer: cmdBuffer)
        texSrc = fitCamera(texSrc, framing: cameras.source, slot: 3, cmdBuffer: cmdBuffer)
        uniforms.hasSourceCamera = texSrc != nil ? 1 : 0

        let prevFeedback = feedbackTextures[feedbackPingIndex]
        let nextFeedback = feedbackTextures[1 - feedbackPingIndex]

        // Pass 1: Dual-Deck Morph + Overlays + Procedural Audio -> compositeTexture (rgba16Float)
        if let enc = makeFullscreenEncoder(cmdBuffer: cmdBuffer, target: compositeTexture) {
            enc.setRenderPipelineState(compositePipeline)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<MetalFrameUniforms>.stride, index: 0)
            enc.setFragmentTexture(texA ?? blackPlaceholderTexture, index: 0)
            enc.setFragmentTexture(texB ?? blackPlaceholderTexture, index: 1)
            enc.setFragmentTexture(texOv ?? blackPlaceholderTexture, index: 2)
            enc.setFragmentTexture(waveformTexture, index: 3)
            enc.setFragmentTexture(spectrumTexture, index: 4)
            enc.setFragmentTexture(prevFeedback, index: 5)
            enc.setFragmentTexture(texSrc ?? blackPlaceholderTexture, index: 6)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        // Pass 2: Ping-Pong Feedback Trails -> nextFeedback (rgba16Float)
        if let enc = makeFullscreenEncoder(cmdBuffer: cmdBuffer, target: nextFeedback) {
            enc.setRenderPipelineState(feedbackPipeline)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<MetalFrameUniforms>.stride, index: 0)
            enc.setFragmentTexture(compositeTexture, index: 0)
            enc.setFragmentTexture(prevFeedback, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        feedbackPingIndex = 1 - feedbackPingIndex

        // Pass 2b: Downscaled copy of the scene into the frame history (for SLIT-SCAN)
        let historyPass = MTLRenderPassDescriptor()
        historyPass.colorAttachments[0].texture = historyTexture
        historyPass.colorAttachments[0].slice = historyNewest
        historyPass.colorAttachments[0].loadAction = .dontCare
        historyPass.colorAttachments[0].storeAction = .store
        if let enc = cmdBuffer.makeRenderCommandEncoder(descriptor: historyPass) {
            enc.setRenderPipelineState(historyPipeline)
            enc.setFragmentTexture(nextFeedback, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        // Pass 2c: Scene punch-ins (TILE, SLIT-SCAN, and TYPE FLASH when it goes under GLYPH/CODE)
        // -> preFXTexture, only while active
        var masterScene: MTLTexture = nextFeedback
        if params.tileCount > 1.01 || params.slitScanDepth > 0.5
            || (params.typeFlashUnderText > 0.5 && params.typeFlashAmount > 0.001),
           let enc = makeFullscreenEncoder(cmdBuffer: cmdBuffer, target: preFXTexture) {
            enc.setRenderPipelineState(preFXPipeline)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<MetalFrameUniforms>.stride, index: 0)
            enc.setFragmentTexture(nextFeedback, index: 0)
            enc.setFragmentTexture(historyTexture, index: 1)
            enc.setFragmentTexture(typeAtlas.texture, index: 2)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            masterScene = preFXTexture
        }

        // Pass 3: Master FX Stack (CRT, VHS Glitch, Liquid Warp, Code, Type, Hue Flip, rolloff, sRGB encode) -> masterOutputTexture
        if let enc = makeFullscreenEncoder(cmdBuffer: cmdBuffer, target: masterOutputTexture) {
            enc.setRenderPipelineState(masterFXPipeline)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<MetalFrameUniforms>.stride, index: 0)
            enc.setFragmentTexture(masterScene, index: 0)
            enc.setFragmentTexture(typeAtlas.texture, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        // Pass 4: Zero-Copy Blit to External HDMI Fullscreen & Control Deck Preview
        let targets = layerLock.withLockUnchecked { $0 }

        if let hdmiLayer = targets.hdmi, let drawable = hdmiLayer.nextDrawable() {
            if let enc = makeFullscreenEncoder(cmdBuffer: cmdBuffer, target: drawable.texture) {
                enc.setRenderPipelineState(blitPipeline)
                enc.setFragmentTexture(masterOutputTexture, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            cmdBuffer.present(drawable)
        }

        // Pass 5: Recording. Scaled into the recorder's frame; skipped when it has no free buffer.
        var recordTexture: CVMetalTexture?
        if let recorder = recorderLock.withLockUnchecked({ $0 }),
           let frame = recorder.nextFrameBuffer(),
           let cvTex = makeZeroCopyTexture(from: frame, format: .bgra8Unorm),
           let target = CVMetalTextureGetTexture(cvTex),
           let enc = makeFullscreenEncoder(cmdBuffer: cmdBuffer, target: target) {
            enc.setRenderPipelineState(blitPipeline)
            enc.setFragmentTexture(masterOutputTexture, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            recordTexture = cvTex
            let renderedAt = CACurrentMediaTime()
            cmdBuffer.addCompletedHandler { _ in
                recorder.frameRendered(frame, at: renderedAt)
            }
        }

        // Keep CVMetalTexture wrappers alive until GPU completes command buffer
        let retainedCV = FrameTextures(textures: [cvTexA, cvTexB, cvTexOv, cvTexSrc, recordTexture], cache: textureCache)
        let fpsSnapshot = smoothedFPS
        let w = renderWidth
        let h = renderHeight

        dumpFrameIfRequested(cmdBuffer: cmdBuffer, uniforms: uniforms)

        cmdBuffer.addCompletedHandler { [weak self] cb in
            _ = retainedCV
            let gpuMs = max(0, (cb.gpuEndTime - cb.gpuStartTime) * 1000.0)
            self?.telemetryBuffer.publish(RenderTelemetry(
                fps: fpsSnapshot,
                gpuFrameTimeMs: gpuMs,
                renderWidth: w,
                renderHeight: h
            ))
        }
        cmdBuffer.commit()

        // Preview last, in its own command buffer: the HDMI frame above is already committed,
        // so a preview that can't get a drawable (window covered, minimised, slow compositor)
        // can never delay the output that matters at a gig.
        if let previewLayer = targets.preview,
           case let previewID = ObjectIdentifier(previewLayer),
           !hiddenPreviewLayers.withLock({ $0.contains(previewID) }) {
            presentPreview(on: previewLayer, hdmiAttached: targets.hdmi != nil)
        }

        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }

    // MARK: - Best-effort preview

    /// Preview drawables handed out but not yet shown on screen, and when one last was shown.
    private struct PreviewFlight {
        var inFlight = 0
        var lastShown: CFTimeInterval = 0
        var frame = 0
    }
    private let previewFlight = OSAllocatedUnfairLock(initialState: PreviewFlight())
    /// Frames the preview skipped because all its drawables were busy (for diagnostics/tests).
    public private(set) var previewFramesSkipped = 0
    /// Frames the preview was drawn (for diagnostics/tests).
    public private(set) var previewFramesDrawn = 0

    /// Whether to draw the preview this frame: half rate while HDMI is attached (the preview is
    /// only a monitor), and never when all its drawables are still waiting to be shown, because
    /// that is exactly when `nextDrawable()` would block the render thread. After 0.5 s without
    /// any shown drawable it tries again, so a lost callback can't freeze the preview for good.
    static func shouldDrawPreview(inFlight: Int, maxDrawables: Int, sinceLastShown: CFTimeInterval,
                                  frame: Int, hdmiAttached: Bool) -> Bool {
        if hdmiAttached && frame % 2 == 1 { return false }
        if inFlight >= maxDrawables && sinceLastShown < 0.5 { return false }
        return true
    }

    private func presentPreview(on layer: CAMetalLayer, hdmiAttached: Bool) {
        // Before the preview has a size there's nothing to draw into (and asking logs
        // "nextDrawable returning nil because allocation failed").
        guard layer.drawableSize.width >= 1, layer.drawableSize.height >= 1 else { return }
        let now = CACurrentMediaTime()
        let maxDrawables = layer.maximumDrawableCount
        let draw = previewFlight.withLock { f -> Bool in
            f.frame += 1
            let ok = Self.shouldDrawPreview(
                inFlight: f.inFlight, maxDrawables: maxDrawables,
                sinceLastShown: now - f.lastShown, frame: f.frame, hdmiAttached: hdmiAttached
            )
            if ok {
                if f.inFlight >= maxDrawables { f.inFlight = 0 }   // recovered after a stall
                f.inFlight += 1
            }
            return ok
        }
        guard draw else {
            previewFramesSkipped += 1
            return
        }
        guard let drawable = layer.nextDrawable(), let cmd = commandQueue.makeCommandBuffer() else {
            previewFlight.withLock { $0.inFlight = max(0, $0.inFlight - 1) }
            return
        }
        drawable.addPresentedHandler { [weak self] _ in
            self?.previewFlight.withLock { f in
                f.inFlight = max(0, f.inFlight - 1)
                f.lastShown = CACurrentMediaTime()
            }
        }
        if let enc = makeFullscreenEncoder(cmdBuffer: cmd, target: drawable.texture) {
            enc.setRenderPipelineState(blitPipeline)
            enc.setFragmentTexture(masterOutputTexture, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        cmd.present(drawable)
        cmd.commit()
        previewFramesDrawn += 1
    }

    // MARK: - Private Metal Helpers

    /// Draws a camera frame into this input's own texture, cropped to the output's shape and
    /// mirrored / zoomed as `framing` says. Without a framing (a file) the texture is returned
    /// as it is.
    private func fitCamera(_ texture: MTLTexture?, framing: CameraFraming?, slot: Int, cmdBuffer: MTLCommandBuffer) -> MTLTexture? {
        guard let texture, let framing else { return texture }
        if cameraTextures[slot] == nil {
            // The output's shape, no larger than 1080p: cameras rarely deliver more.
            let width = min(renderWidth, Self.maxCameraWidth)
            let height = max(2, Int((Double(width) * Double(renderHeight) / Double(renderWidth)).rounded()))
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: Self.cameraFormat, width: width, height: height, mipmapped: false)
            desc.usage = [.renderTarget, .shaderRead]
            desc.storageMode = .private
            cameraTextures[slot] = device.makeTexture(descriptor: desc)
        }
        guard let target = cameraTextures[slot],
              let enc = makeFullscreenEncoder(cmdBuffer: cmdBuffer, target: target) else { return texture }
        let scale = framing.sampleScale(sourceWidth: texture.width, sourceHeight: texture.height,
                                        outputWidth: renderWidth, outputHeight: renderHeight)
        var fit = SIMD2<Float>(scale.x, scale.y)
        enc.setRenderPipelineState(cameraFitPipeline)
        enc.setFragmentBytes(&fit, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        enc.setFragmentTexture(texture, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        return target
    }

    private func allocateRenderTargets(width: Int, height: Int) {
        // The camera textures follow the output's shape; they are made again when next used.
        cameraTextures = [nil, nil, nil, nil]
        self.renderWidth = width
        self.renderHeight = height

        let hdrDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false
        )
        hdrDesc.storageMode = .private
        hdrDesc.usage = [.renderTarget, .shaderRead]

        self.compositeTexture = device.makeTexture(descriptor: hdrDesc)!
        self.feedbackTextures = [
            device.makeTexture(descriptor: hdrDesc)!,
            device.makeTexture(descriptor: hdrDesc)!
        ]

        let outDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        outDesc.storageMode = .private
        outDesc.usage = [.renderTarget, .shaderRead]
        self.masterOutputTexture = device.makeTexture(descriptor: outDesc)!

        let preDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false
        )
        preDesc.storageMode = .private
        preDesc.usage = [.renderTarget, .shaderRead]
        self.preFXTexture = device.makeTexture(descriptor: preDesc)!
    }

    // MARK: - TYPE FLASH words

    /// Renders `words` (up to 16) into the TYPE FLASH atlas, one slice per word, each centred and
    /// fitted to a 4:1 box. Call when the words change (not per frame); the render thread picks
    /// up the new atlas on its next frame. `font` sets the face (size is chosen per word); nil
    /// uses a heavy system font.
    public func setTypeFlashWords(_ words: [String], font: CTFont?) {
        let cleaned = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(16)
        guard !cleaned.isEmpty else {
            typeAtlasLock.withLockUnchecked { $0 = (emptyTypeAtlas, 0) }
            return
        }
        let (w, h) = Self.typeSliceSize
        let atlas = Self.makeTypeAtlasTexture(device: device, slices: cleaned.count, width: w, height: h)
        let baseFont = font ?? (NSFont.systemFont(ofSize: 100, weight: .black) as CTFont)
        var pixels = [UInt8](repeating: 0, count: w * h)
        for (slice, word) in cleaned.enumerated() {
            for i in pixels.indices { pixels[i] = 0 }
            pixels.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(
                    data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
                ) else { return }
                Self.drawFitted(word, font: baseFont, in: ctx, width: CGFloat(w), height: CGFloat(h))
            }
            atlas.replace(
                region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, slice: slice,
                withBytes: pixels, bytesPerRow: w, bytesPerImage: w * h
            )
        }
        typeAtlasLock.withLockUnchecked { $0 = (atlas, cleaned.count) }
    }

    private static func drawFitted(_ word: String, font: CTFont, in ctx: CGContext, width: CGFloat, height: CGFloat) {
        func line(size: CGFloat) -> CTLine {
            let sized = CTFontCreateCopyWithAttributes(font, size, nil, nil)
            let text = NSAttributedString(string: word, attributes: [
                .font: sized, .foregroundColor: CGColor(gray: 1, alpha: 1),
            ])
            return CTLineCreateWithAttributedString(text)
        }
        let probe = line(size: 100)
        let bounds = CTLineGetImageBounds(probe, ctx)
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = min(width * 0.94 / bounds.width, height * 0.86 / bounds.height)
        let fitted = line(size: 100 * scale)
        let fb = CTLineGetImageBounds(fitted, ctx)
        ctx.textPosition = CGPoint(x: (width - fb.width) / 2 - fb.minX, y: (height - fb.height) / 2 - fb.minY)
        CTLineDraw(fitted, ctx)
    }

    private static func makeTypeAtlasTexture(device: MTLDevice, slices: Int, width: Int, height: Int) -> MTLTexture {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type2DArray
        desc.pixelFormat = .r8Unorm
        desc.width = width
        desc.height = height
        desc.arrayLength = max(1, slices)
        desc.usage = [.shaderRead]
        return device.makeTexture(descriptor: desc)!
    }

    // MARK: - Frame dump (development aid)

    /// `CRT_FRAME_DUMP=/some/folder`: while GLYPH or CODE is on, saves the output frame about four
    /// times a second as a PNG named after the effect and its glyph size. These are the exact
    /// pixels sent to HDMI, for comparing against what the TV shows. Written off the render thread.
    private static let frameDumpFolder: URL? = ProcessInfo.processInfo.environment["CRT_FRAME_DUMP"]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    private var lastFrameDump: CFTimeInterval = 0
    private var frameDumpCount = 0
    private static let frameDumpQueue = DispatchQueue(label: "crt.frame-dump", qos: .utility)

    private func dumpFrameIfRequested(cmdBuffer: MTLCommandBuffer, uniforms: MetalFrameUniforms) {
        guard let folder = Self.frameDumpFolder,
              uniforms.glyphAmount > 0.001 || uniforms.codeAmount > 0.001 else { return }
        let now = CACurrentMediaTime()
        guard now - lastFrameDump >= 0.25 else { return }
        lastFrameDump = now
        frameDumpCount += 1
        let w = masterOutputTexture.width, h = masterOutputTexture.height
        let bytesPerRow = w * 4
        guard let buffer = device.makeBuffer(length: bytesPerRow * h, options: .storageModeShared),
              let blit = cmdBuffer.makeBlitCommandEncoder() else { return }
        blit.copy(from: masterOutputTexture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: bytesPerRow,
                  destinationBytesPerImage: bytesPerRow * h)
        blit.endEncoding()
        var label = String(format: "%04d", frameDumpCount)
        if uniforms.glyphAmount > 0.001 { label += String(format: "-glyph%g", uniforms.glyphCellScale) }
        if uniforms.codeAmount > 0.001 { label += String(format: "-code%g", uniforms.codeCellScale) }
        let url = folder.appendingPathComponent(label + ".png")
        cmdBuffer.addCompletedHandler { _ in
            Self.frameDumpQueue.async {
                let space = CGColorSpace(name: CGColorSpace.sRGB)!
                let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
                guard let ctx = CGContext(data: buffer.contents(), width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: bytesPerRow, space: space, bitmapInfo: info),
                      let image = ctx.makeImage() else { return }
                let rep = NSBitmapImageRep(cgImage: image)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
            }
        }
    }

    /// Test-only: copies the last rendered frame (8-bit BGRA, sRGB-encoded) into memory. Runs on
    /// the render command queue, so it waits for frames already submitted.
    func readMasterOutputForTesting() -> (width: Int, height: Int, bgra: [UInt8])? {
        let w = masterOutputTexture.width, h = masterOutputTexture.height
        let bytesPerRow = w * 4
        guard let buffer = device.makeBuffer(length: bytesPerRow * h, options: .storageModeShared),
              let cmd = commandQueue.makeCommandBuffer(),
              let blit = cmd.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: masterOutputTexture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: bytesPerRow,
                  destinationBytesPerImage: bytesPerRow * h)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        let bytes = Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: UInt8.self), count: bytesPerRow * h))
        return (w, h, bytes)
    }

    /// Decks are read as sRGB (decoded to linear on sampling); the recording target is written
    /// as plain `bgra8Unorm`, because the master output is already sRGB-encoded.
    private func makeZeroCopyTexture(from pixelBuffer: CVPixelBuffer, format: MTLPixelFormat = .bgra8Unorm_srgb) -> CVMetalTexture? {
        guard let cache = textureCache else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            format,
            width,
            height,
            0,
            &cvTex
        )
        return status == kCVReturnSuccess ? cvTex : nil
    }

    private func makeFullscreenEncoder(cmdBuffer: MTLCommandBuffer, target: MTLTexture) -> MTLRenderCommandEncoder? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        return cmdBuffer.makeRenderCommandEncoder(descriptor: pass)
    }

    private static func makePipeline(
        device: MTLDevice,
        library: MTLLibrary,
        fragment: String,
        pixelFormat: MTLPixelFormat
    ) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "fullscreen_vertex")
        desc.fragmentFunction = library.makeFunction(name: fragment)
        desc.colorAttachments[0].pixelFormat = pixelFormat
        return try device.makeRenderPipelineState(descriptor: desc)
    }

    /// Loads compiled Metal library from Bundle.module, falling back to compiling
    /// `Shaders/CRTShaders.metal` at runtime (ensuring `swift run` and Xcode both work seamlessly).
    private static func loadShaderLibrary(device: MTLDevice) throws -> MTLLibrary {
        let resources = Bundle.crtRenderResources
        if let defaultLib = try? device.makeDefaultLibrary(bundle: resources) {
            return defaultLib
        }
        guard let shaderURL = resources.url(forResource: "CRTShaders", withExtension: "metal", subdirectory: "Shaders")
            ?? resources.url(forResource: "CRTShaders", withExtension: "metal") else {
            throw NSError(domain: "CRTRender", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Could not locate CRTShaders.metal in CRTRender bundle"
            ])
        }
        let source = try String(contentsOf: shaderURL, encoding: .utf8)
        let options = MTLCompileOptions()
        options.fastMathEnabled = true
        return try device.makeLibrary(source: source, options: options)
    }
}

extension Bundle {
    /// CRTRender's resource bundle. SwiftPM's generated `Bundle.module` only looks next to the
    /// executable's bundle root and in the absolute `.build` path, so inside `CRT.app` (where
    /// `build_app.sh` places it in `Contents/Resources`) it only worked on the machine that
    /// built it. Look in the app's resources first.
    static let crtRenderResources: Bundle = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("CRT_CRTRender.bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return Bundle.module
    }()
}
