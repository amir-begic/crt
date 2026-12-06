import AppKit
import AVFoundation
import Combine
import CoreVideo
import CRTAudio
import CRTClock
import CRTCore
import CRTMedia
import CRTMIDI
import CRTRender
import Foundation
import UniformTypeIdentifiers
import os

/// Master live-performance coordinator binding Audio DSP, Beat Clock, Hardware ProRes Decks,
/// EP-133 K.O. II CoreMIDI, 16-bit HDR Metal 3 Rendering, and Dual-Window HDMI output.
@MainActor
public final class PerformanceEngineController: ObservableObject {
    // Subsystems
    public let audioEngine: CoreAudioCaptureEngine
    /// Shares the audio engine's onset history so the default clock can follow the music's tempo.
    public let clockManager: ClockManager
    public let cacheManager = ProResCacheManager()
    public let frameZeroCache = BankFrameZeroCache()
    public let midiEngine = KO2MIDIEngine()
    public let renderEngine: MetalRenderEngine

    // Dual video decks + dedicated alpha overlay deck
    public let deckA = VideoDeckPlayer(name: "Deck A")
    public let deckB = VideoDeckPlayer(name: "Deck B")
    public let overlayDeck = VideoDeckPlayer(name: "Overlay")
    /// The source layer's camera; runs only while the layer shows it. Loaded and stopped on the
    /// render thread.
    public let sourceCameraDeck = VideoDeckPlayer(name: "Source camera")
    /// Render thread only: frames since the source layer last showed its camera.
    nonisolated(unsafe) private var sourceCameraIdleFrames = 0
    /// The camera keeps running this long after the layer stops showing it (about 2 s), so a
    /// scene that goes away and comes back doesn't restart it.
    nonisolated static let sourceCameraLingerFrames = 120

    // Published live UI state (updated at ~30 Hz for smooth zero-jank SwiftUI meters)
    @Published public var preset: ShowPreset = ShowPreset()
    @Published public var activeGroup: KO2Group = .a
    @Published public var activeClipPad: Int? = nil
    @Published public var activeOverlayPad: Int? = nil
    @Published public var queuedClipPad: Int? = nil
    @Published public var activePunchIns: [PunchInFXKind: Float] = [:]
    /// The scene pad last recalled or saved (lit in the Group D pad mirror).
    @Published public var activeScenePad: Int? = nil
    /// True for a moment after the clean key fired (the key flashes).
    @Published public private(set) var isCleanFlashing = false
    private var cleanFlashToken = 0
    /// The preview is in its own floating window instead of the Control Deck.
    @Published public private(set) var isPreviewPoppedOut = false
    private var previewPanel: PreviewPopoutPanel?
    private var previewPanelCloseObserver: NSObjectProtocol?
    private static let previewPoppedOutKey = "previewPoppedOut"
    static let outputResolutionKey = "outputResolution"

    /// 30 Hz meters & MIDI monitor, isolated so they don't invalidate the whole Control Deck.
    public let monitor = LiveMonitorModel()

    @Published public var audioSourceKind: AudioInputSourceKind = .rekordboxProcessTap
    /// What audio is actually captured: Rekordbox, the system-mix fallback, or line-in.
    @Published public private(set) var captureTarget: CaptureTarget = .none
    @Published public var clockSourceKind: ClockSourceKind = .audioTap
    @Published public var midiLearnTargetLabel: String? = nil

    @Published public var availableScreens: [NSScreen] = NSScreen.screens
    @Published public var selectedOutputScreenIndex: Int? = nil
    /// Render resolution for the output (and preview). Saved on this Mac, not in presets: it
    /// depends on the display and the GPU. Never higher than the output display itself.
    @Published public private(set) var outputResolution: OutputResolution =
        UserDefaults.standard.string(forKey: PerformanceEngineController.outputResolutionKey)
            .flatMap(OutputResolution.init(rawValue:)) ?? .p1080
    /// The physical display the output was opened on. Kept while it's unplugged, so the output
    /// comes back on that same display when it's replugged.
    @Published public private(set) var selectedOutputDisplayID: CGDirectDisplayID? = nil
    /// True while the chosen output display is unplugged (the deck shows `out: wait`).
    @Published public private(set) var isWaitingForOutputDisplay = false
    @Published public var isLiveLocked: Bool = false
    @Published public var importStatusMessage: String? = nil
    /// Cameras that can go on a clip or overlay pad; kept up to date as they come and go.
    @Published public private(set) var cameras: [CameraDevice] = []
    /// The recording in progress, if any (its file and when it started).
    @Published public private(set) var recording: (url: URL, startedAt: Date)? = nil
    /// The recording's file size so far and the free disk space, refreshed while recording.
    @Published public private(set) var recordingDisk: RecordingDiskStatus? = nil
    private var recordingDiskTimer: Timer?
    private var recorder: SetRecorder?
    private var cameraObservers: [NSObjectProtocol] = []

    // Sets: `.crtset` files switched between live (see `switchToSet`).
    @Published public private(set) var setList: SetList =
        SetList(paths: UserDefaults.standard.stringArray(forKey: PerformanceEngineController.setListKey) ?? [])
    /// The set on screen (nil until one is loaded; `startEngine` reopens the last one).
    @Published public private(set) var currentSetPath: String?
    /// The set armed to go live on the next bar (its key is lit until it does).
    @Published public private(set) var pendingSetPath: String?
    private var pendingSet: (path: String, preset: ShowPreset, token: Int)?
    private var setSwitchToken = 0
    /// Each set as it was when the show last switched away from it, so edits made during the
    /// show (a saved scene, a punch-in assignment) are still there when the show comes back.
    private var setEdits: [String: ShowPreset] = [:]
    static let setListKey = "setList"
    static let currentSetKey = "currentSet"

    // Thread-safe render state bridge consumed on the CVDisplayLink render thread
    private struct RenderBridgeState {
        var preset: ShowPreset = ShowPreset()
        var activeDeckIsB: Bool = false
        var crossfadeTarget: Float = 0.0
        var crossfadeCurrent: Float = 0.0
        var autoTransitionBeats: Double = 1.0
        var activePunchIns: [PunchInFXKind: Float] = [:]
        /// When each active punch-in (held or autopilot) started, as a running count, so effects
        /// can stack in the order they were pressed (TYPE FLASH under or over GLYPH/CODE).
        var punchInOrder = PunchInPressOrder()
        /// Effect each held Group C pad started, so a note-off releases exactly that effect even
        /// if the pad was reassigned while held.
        var heldPadFX: [Int: PunchInFXKind] = [:]
        var activeClipPad: Int? = nil
        var activeOverlayPad: Int? = nil
        var speedMultiplier: Double = 1.0
        /// Plays punch-ins by itself when `preset.autopilot.enabled`; stepped every frame.
        var autopilot = Autopilot()
        /// Changes clips and recalls scenes by itself (`preset.autopilot.clips` / `.scenes`).
        var lookAutopilot = LookAutopilot()
        /// A scene recall gliding from the previous look to `preset.shaderParams`.
        var sceneGlide: SceneGlideState?
        /// Beat (the next bar line) at which an armed set goes live, with its switch token.
        var setSwitchDue: (beat: Double, token: Int)?
        /// Macro and dimmer values a MIDI knob set since the UI last picked them up. They are
        /// written here together with the bridge's preset, re-applied when the UI pushes its
        /// preset (so that push can't turn the knob back), and moved into the published preset
        /// by `refreshUISnapshot`, which is what makes them stick and get saved.
        var midiKnobs: [MIDIControlAction: Float] = [:]
    }

    /// What a MIDI macro or dimmer knob does to the look. Used for the render thread's copy
    /// and the published preset alike.
    nonisolated static func applyMIDIKnob(_ action: MIDIControlAction, value: Float, to params: inout MasterShaderParams) {
        switch action {
        case .macroX:
            params.macroX = value
            params.crtIntensity = value
        case .macroY:
            params.macroY = value
            params.liquidWarp = value * 0.75
        case .masterDimmer:
            params.masterDimmer = value
        default:
            break
        }
    }

    private final class RenderScratchBox: @unchecked Sendable {
        var midiEvents: [RawMIDIEvent] = []
    }

    private let bridgeLock = OSAllocatedUnfairLock(initialState: RenderBridgeState())
    /// Whether the CC bound to each one-shot action was last above the middle. A knob, fader
    /// or CC button fires such an action once, each time it crosses the middle upwards.
    private let ccWasHigh = OSAllocatedUnfairLock(initialState: [MIDIControlAction: Bool]())

    /// Render-rate cap. On displays faster than this (e.g. 120 Hz ProMotion) the engine renders
    /// every Nth vsync instead of every one, keeping even frame pacing while halving GPU/CPU load.
    /// Per-frame effects (e.g. crossfade easing) are tuned for 60 Hz.
    public static let targetFrameRate: Double = 60

    /// Render every `divisor`-th display-link tick. Written on main, read on the display-link thread.
    private struct FramePacer {
        var divisor = 1
        var tick = 0
    }
    private let framePacer = OSAllocatedUnfairLock(initialState: FramePacer())
    private let renderScratch = RenderScratchBox()

    // External HDMI Fullscreen Window & DisplayLink
    private var hdmiWindow: NSWindow?
    private var hdmiMetalView: MetalSurfaceView?
    private var displayLink: CVDisplayLink?
    private var uiPollTimer: Timer?
    /// The open or save panel on screen, if any (see `showFilePanel`).
    private var openFilePanel: NSSavePanel?
    private var liveActivityToken: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?

    public init() {
        let audio = CoreAudioCaptureEngine()
        self.audioEngine = audio
        self.clockManager = ClockManager(onsetHistory: audio.onsetHistory, beatFeatures: audio.beatFeatures)
        do {
            self.renderEngine = try MetalRenderEngine()
        } catch {
            fatalError("CRT requires an Apple Metal 3 GPU: \(error)")
        }
        setupScreenHotPlugObserver()
        audioEngine.onCaptureTargetChange = { [weak self] target in
            // The engine is driven from main and its process-list listener runs on .main.
            MainActor.assumeIsolated { self?.captureTarget = target }
        }
    }

    public func startEngine() {
        // Reopen the set that was on screen when CRT last quit.
        if let last = UserDefaults.standard.string(forKey: Self.currentSetKey),
           FileManager.default.fileExists(atPath: last) {
            switchToSet(last, immediately: true)
        }
        syncPresetToBridge()
        // The saved output resolution, for the preview and recordings before an output is opened.
        applyOutputResolution()
        audioEngine.start(source: audioSourceKind)
        clockManager.start(kind: clockSourceKind)
        midiEngine.start()
        startDisplayLink(displayID: CGMainDisplayID())
        watchCameras()

        // Refresh SwiftUI meters & MIDI monitor at 30 Hz without touching the 60/120 Hz Metal thread
        uiPollTimer?.invalidate()
        uiPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshUISnapshot()
            }
        }
    }

    public func stopEngine() {
        uiPollTimer?.invalidate()
        uiPollTimer = nil
        stopDisplayLink()
        closeHDMIOutput()
        setLiveLocked(false)
        audioEngine.stop()
        clockManager.stop()
        midiEngine.stop()
        deckA.stop()
        deckB.stop()
        overlayDeck.stop()
        sourceCameraDeck.stop()
    }

    // MARK: - LIVE LOCK Mode (Gig Safety)

    public func setLiveLocked(_ locked: Bool) {
        isLiveLocked = locked
        cacheManager.isLiveLocked = locked
        if locked {
            if liveActivityToken == nil {
                liveActivityToken = ProcessInfo.processInfo.beginActivity(
                    options: [
                        .userInitiated,
                        .latencyCritical,
                        .idleDisplaySleepDisabled,
                        .idleSystemSleepDisabled
                    ],
                    reason: "CRT Live DJ Visual Performance"
                )
            }
        } else if let token = liveActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            liveActivityToken = nil
        }
    }

    // MARK: - Audio & Clock Controls

    public func switchAudioSource(_ source: AudioInputSourceKind) {
        audioSourceKind = source
        audioEngine.start(source: source)
    }

    public func switchClockSource(_ source: ClockSourceKind) {
        clockSourceKind = source
        clockManager.switchSource(to: source)
    }

    public func syncPresetToBridge() {
        // Hand the previous preset back out of the lock, so it (and its arrays) is released after
        // the lock is dropped, not while the render thread may be waiting on it.
        let incoming = preset
        let outgoing = bridgeLock.withLock { state -> ShowPreset in
            let previous = state.preset
            state.preset = incoming
            for (action, value) in state.midiKnobs {
                Self.applyMIDIKnob(action, value: value, to: &state.preset.shaderParams)
            }
            return previous
        }
        _ = outgoing
        if incoming.typeFlashWords != appliedTypeFlashWords {
            appliedTypeFlashWords = incoming.typeFlashWords
            renderEngine.setTypeFlashWords(incoming.typeFlashWords, font: FontFace.dotoCTFont(weight: 900))
        }
        // The pop-out preview shows an orange border while autopilot is on.
        previewPanel?.showsAutopilotBorder = incoming.autopilot.enabled
    }

    /// Words currently in the renderer's TYPE FLASH atlas (rebuilt only when they change).
    private var appliedTypeFlashWords: [String]?

    /// Sets the TYPE FLASH words from comma-separated text, e.g. "louder, again, crt".
    public func setTypeFlashWords(fromText text: String) {
        let words = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        commitPresetEdit { $0.typeFlashWords = words }
    }

    /// Applies an in-progress edit (e.g. a slider mid-drag) straight to the render thread's
    /// copy of the preset without publishing `preset`, so continuous gestures don't re-render
    /// the whole Control Deck on every tick. Follow up with `commitPresetEdit` when done.
    public func previewPresetEdit(_ edit: (inout ShowPreset) -> Void) {
        bridgeLock.withLock { edit(&$0.preset) }
    }

    /// Applies a finished edit to the published preset and pushes it to the render thread.
    public func commitPresetEdit(_ edit: (inout ShowPreset) -> Void) {
        edit(&preset)
        syncPresetToBridge()
    }

    // MARK: - External HDMI Fullscreen Output & Hot-Plug Recovery

    public func openHDMIOutput(onScreenIndex index: Int?) {
        selectedOutputScreenIndex = index
        isWaitingForOutputDisplay = false
        closeHDMIOutput()

        guard let idx = index, idx >= 0, idx < NSScreen.screens.count else {
            selectedOutputDisplayID = nil
            startDisplayLink(displayID: CGMainDisplayID())
            return
        }

        let targetScreen = NSScreen.screens[idx]
        selectedOutputDisplayID = Self.displayID(for: targetScreen)
        let frame = targetScreen.frame

        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: targetScreen
        )
        window.level = .screenSaver
        window.backgroundColor = .black
        window.isOpaque = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.setFrame(frame, display: true)

        let surface = MetalSurfaceView(device: renderEngine.device, lowLatencyDoubleBuffer: true)
        surface.frame = NSRect(origin: .zero, size: frame.size)
        surface.autoresizingMask = [.width, .height]
        window.contentView = surface
        window.orderFrontRegardless()
        surface.updateDrawableSize()

        self.hdmiWindow = window
        self.hdmiMetalView = surface
        renderEngine.attachHDMIOutputLayer(surface.metalLayer)

        // Lock CVDisplayLink directly to the external HDMI display refresh rate
        let displayID = Self.displayID(for: targetScreen) ?? CGMainDisplayID()
        applyOutputResolution()
        startDisplayLink(displayID: displayID)
    }

    public func setOutputResolution(_ resolution: OutputResolution) {
        outputResolution = resolution
        UserDefaults.standard.set(resolution.rawValue, forKey: Self.outputResolutionKey)
        applyOutputResolution()
    }

    /// Renders at the chosen resolution, in the output display's shape, never above its pixels.
    private func applyOutputResolution() {
        let size: (width: Int, height: Int)
        if let window = hdmiWindow, let screen = window.screen {
            size = outputResolution.renderSize(
                displayWidth: Int(window.frame.width * screen.backingScaleFactor),
                displayHeight: Int(window.frame.height * screen.backingScaleFactor)
            )
        } else {
            size = (outputResolution.width, outputResolution.height)
        }
        renderEngine.setRenderResolution(width: size.width, height: size.height)
        // Cameras capture at or below what the output shows.
        CameraFeed.setTargetSize(width: size.width, height: size.height)
    }

    // MARK: - Autopilot

    public func toggleAutopilot() {
        setAutopilotEnabled(!preset.autopilot.enabled)
    }

    public func setAutopilotEnabled(_ on: Bool) {
        commitPresetEdit { $0.autopilot.enabled = on }
    }

    public func setAutopilotAmount(_ amount: AutopilotAmount) {
        commitPresetEdit { $0.autopilot.amount = amount }
    }

    /// Whether autopilot may fire `fx` (Settings).
    public func setAutopilot(_ fx: PunchInFXKind, allowed: Bool) {
        commitPresetEdit { preset in
            if allowed { preset.autopilot.excluded.remove(fx) } else { preset.autopilot.excluded.insert(fx) }
        }
    }

    /// Empties a scene pad; it shows "click to save" again.
    public func clearScene(_ padIndex: Int) {
        commitPresetEdit { $0.scenes.removeAll { $0.padIndex == padIndex } }
        if activeScenePad == padIndex { activeScenePad = nil }
    }

    public func setSceneGlide(_ glide: SceneGlide) {
        commitPresetEdit { $0.sceneGlide = glide }
    }

    // MARK: - Clean

    /// The clean key: drops every punch-in (held or autopilot), turns the overlay off, resets
    /// the look to calm defaults (`MasterShaderParams.cleaned()`) and pauses autopilot for four
    /// bars. The clip keeps playing and the beat clock keeps running, so it isn't a blackout.
    public func cleanOutput() {
        bridgeLock.withLock { state in
            state.activePunchIns.removeAll()
            state.heldPadFX.removeAll()
            state.autopilot.noteManualHit()
            state.sceneGlide = nil
        }
        activePunchIns = [:]
        if let overlay = activeOverlayPad { toggleOverlayPad(overlay) }
        commitPresetEdit { $0.shaderParams = $0.shaderParams.cleaned() }
        // The look no longer matches the last recalled scene.
        activeScenePad = nil

        isCleanFlashing = true
        cleanFlashToken += 1
        let token = cleanFlashToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            if self?.cleanFlashToken == token { self?.isCleanFlashing = false }
        }
    }

    // MARK: - Preview pop-out

    public func togglePreviewPopout() {
        if isPreviewPoppedOut { dockPreview() } else { popOutPreview() }
    }

    /// Moves the preview into a floating window that stays on top of fullscreen apps.
    /// `show: false` (tests) sets the panel up without putting it on screen.
    public func popOutPreview(show: Bool = true) {
        if let panel = previewPanel {
            if show { panel.orderFrontRegardless() }
            return
        }
        let panel = PreviewPopoutPanel(device: renderEngine.device)
        panel.showsAutopilotBorder = preset.autopilot.enabled
        previewPanel = panel
        renderEngine.attachPreviewLayer(panel.surface.metalLayer)
        let layer = panel.surface.metalLayer
        panel.surface.onVisibilityChange = { [renderEngine] visible in
            renderEngine.setPreviewLayerVisible(layer, visible)
        }
        previewPanelCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.previewPanelDidClose() }
        }
        // Show without activating CRT, so a fullscreen DJ app keeps focus.
        if show { panel.orderFrontRegardless() }
        panel.surface.updateDrawableSize()
        isPreviewPoppedOut = true
        if show { UserDefaults.standard.set(true, forKey: Self.previewPoppedOutKey) }
    }

    /// Closes the floating preview; the Control Deck shows the preview again.
    public func dockPreview() {
        previewPanel?.close() // → previewPanelDidClose
    }

    /// Reopens the floating preview if it was open when CRT last quit.
    public func restorePreviewPopout() {
        if UserDefaults.standard.bool(forKey: Self.previewPoppedOutKey) { popOutPreview() }
    }

    private func previewPanelDidClose() {
        guard let panel = previewPanel else { return }
        renderEngine.detachPreviewLayer(panel.surface.metalLayer)
        if let observer = previewPanelCloseObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        previewPanelCloseObserver = nil
        previewPanel = nil
        // The deck view re-attaches its own layer when SwiftUI puts it back.
        isPreviewPoppedOut = false
        // Remember a deliberate close, but not the close that happens when CRT quits.
        if !isTerminating { UserDefaults.standard.set(false, forKey: Self.previewPoppedOutKey) }
    }

    private var isTerminating = false

    /// Called when the app quits, so the pop-out reopens next launch if it was open.
    public func prepareForTermination() {
        isTerminating = true
        // Close a running recording so the file stays playable.
        if let recorder {
            renderEngine.setRecorder(nil)
            audioEngine.setRecordingSink(nil)
            recorder.finishAndWait()
            self.recorder = nil
            recordingDiskTimer?.invalidate()
        }
    }

    public func closeHDMIOutput() {
        renderEngine.attachHDMIOutputLayer(nil)
        let hadOutput = hdmiWindow != nil
        hdmiWindow?.orderOut(nil)
        hdmiWindow = nil
        hdmiMetalView = nil
        // Back to the chosen resolution itself, no longer fitted to the display that's gone.
        if hadOutput { applyOutputResolution() }
    }

    private func setupScreenHotPlugObserver() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.availableScreens = NSScreen.screens
                self.screensChanged()
            }
        }
    }

    /// What to do with the output after the screen list changed.
    enum OutputRecovery: Equatable {
        /// No output chosen: nothing to do.
        case none
        /// The chosen display is present (maybe at a new position): reopen it there.
        case reopen(index: Int)
        /// The chosen display is gone: close the output, keep rendering on the built-in display,
        /// and wait for that same display to come back.
        case waitForDisplay
    }

    /// Matches the output by physical display ID, never by position: after a replug or with
    /// several screens, the old index can point at another screen, even the MacBook's own.
    static func outputRecovery(wanted: CGDirectDisplayID?, screens: [CGDirectDisplayID?]) -> OutputRecovery {
        guard let wanted else { return .none }
        if let index = screens.firstIndex(of: wanted) { return .reopen(index: index) }
        return .waitForDisplay
    }

    /// Cable bumped, replugged, or the arrangement changed mid-set.
    private func screensChanged() {
        let ids = availableScreens.map { Self.displayID(for: $0) }
        switch Self.outputRecovery(wanted: selectedOutputDisplayID, screens: ids) {
        case .none:
            break
        case .reopen(let index):
            openHDMIOutput(onScreenIndex: index)
        case .waitForDisplay:
            // Screen changes often arrive in bursts; only switch the render loop once.
            guard !isWaitingForOutputDisplay else { return }
            closeHDMIOutput()
            selectedOutputScreenIndex = nil
            isWaitingForOutputDisplay = true
            // The display link may be bound to the display that just vanished; if it stops
            // firing, rendering, the preview and MIDI handling all stop with it.
            startDisplayLink(displayID: CGMainDisplayID())
        }
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    // MARK: - Media Import (Auto ProRes Transcode) & Pad Triggering

    public func importVideo(forGroup group: KO2Group, padIndex: Int) {
        guard !isLiveLocked else {
            importStatusMessage = "Disable LIVE LOCK before importing clips"
            return
        }

        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = group == .b ? "Import Alpha Overlay (ProRes 4444)" : "Import Video Clip (ProRes 422 LT)"
        showFilePanel(panel) { [self] in
            if let url = panel.url { importVideo(from: url, forGroup: group, padIndex: padIndex) }
        }
    }

    private func importVideo(from url: URL, forGroup group: KO2Group, padIndex: Int) {
        let preserveAlpha = (group == .b)
        importStatusMessage = "Converting \(url.lastPathComponent) to ProRes…"
        // The conversion takes a while; the set on screen may have changed by the time it's done.
        let setAtStart = currentSetPath

        Task {
            do {
                let slot = try await cacheManager.ingestClip(
                    from: url,
                    padIndex: padIndex,
                    preserveAlpha: preserveAlpha,
                    nativeBPM: clockManager.beatBuffer.read().bpm
                )
                importStatusMessage = finishImport(slot, group: group, intoSet: setAtStart)
            } catch {
                importStatusMessage = "Import error: \(error.localizedDescription)"
            }
        }
    }

    /// Puts an imported clip on its pad in the set the import was started in, which may no
    /// longer be the one on screen. Returns the status line.
    func finishImport(_ slot: MediaSlot, group: KO2Group, intoSet setAtStart: String?) -> String {
        func place(in preset: inout ShowPreset) {
            if group == .a {
                preset.clipSlots.removeAll { $0.padIndex == slot.padIndex }
                preset.clipSlots.append(slot)
            } else if group == .b {
                preset.overlaySlots.removeAll { $0.padIndex == slot.padIndex }
                preset.overlaySlots.append(slot)
            }
        }
        if setAtStart == currentSetPath {
            place(in: &preset)
            frameZeroCache.prewarm(slots: [slot])
            syncPresetToBridge()
            return "Ready: \(slot.displayName) (ProRes Cached)"
        }
        // The show moved on. The set the clip was meant for is kept in `setEdits` since the
        // switch away from it; the clip goes there and is on its pad when the show comes back.
        if let path = setAtStart, var edited = setEdits[path] {
            place(in: &edited)
            setEdits[path] = edited
            return "Ready: \(slot.displayName), added to \(SetList.displayName(of: path))"
        }
        return "\(slot.displayName) was converted, but its set is no longer open. Import it again."
    }

    // MARK: - Recording

    /// Recordings go to ~/Movies/CRT.
    public static var recordingsFolder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("CRT", isDirectory: true)
    }

    /// Below this much free disk space a recording doesn't start (about 20 min of 1080p).
    static let minimumFreeBytesToRecord: Int64 = 3_000_000_000

    public func toggleRecording() {
        if recorder != nil { stopRecording() } else { startRecording() }
    }

    /// Records the output picture (at the render resolution) and the set audio.
    public func startRecording() {
        guard recorder == nil else { return }
        let folder = Self.recordingsFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let free = RecordingDiskStatus.freeBytes(in: folder), free < Self.minimumFreeBytesToRecord {
            importStatusMessage = "Not recording: only \(RecordingDiskStatus.format(free)) free on disk"
            return
        }
        let stamp = Self.recordingDateFormatter.string(from: Date())
        let name = currentSetPath.map(SetList.displayName(of:)) ?? preset.name
        let url = folder.appendingPathComponent("\(Self.safeFileName(name)) \(stamp).mov")

        let size = renderEngine.renderSize
        let recorder = SetRecorder(url: url, width: max(size.width, 2), height: max(size.height, 2))
        self.recorder = recorder
        recording = (url, Date())
        audioEngine.setRecordingSink(recorder)
        recorder.start { [weak self] error in
            Task { @MainActor in
                guard let self, self.recorder === recorder else { return }
                if let error {
                    self.audioEngine.setRecordingSink(nil)
                    self.recorder = nil
                    self.recording = nil
                    self.stopWatchingRecordingDisk()
                    self.importStatusMessage = error.localizedDescription
                } else {
                    self.renderEngine.setRecorder(recorder)
                    self.watchRecordingDisk(url)
                    self.importStatusMessage = "Recording: \(url.lastPathComponent)"
                }
            }
        }
    }

    /// How often the file size and free space are read while recording.
    static let recordingDiskInterval: TimeInterval = 2

    private func watchRecordingDisk(_ url: URL) {
        recordingDiskTimer?.invalidate()
        recordingDisk = RecordingDiskStatus.read(recordingAt: url)
        recordingDiskTimer = Timer.scheduledTimer(withTimeInterval: Self.recordingDiskInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.recordingDiskChanged(RecordingDiskStatus.read(recordingAt: url)) }
        }
    }

    private func stopWatchingRecordingDisk() {
        recordingDiskTimer?.invalidate()
        recordingDiskTimer = nil
        recordingDisk = nil
    }

    /// Stops the recording while there is still room to close the file.
    func recordingDiskChanged(_ status: RecordingDiskStatus) {
        guard recorder != nil else { return }
        recordingDisk = status
        if status.mustStop { stopRecording(diskFull: true) }
    }

    public func stopRecording() {
        stopRecording(diskFull: false)
    }

    private func stopRecording(diskFull: Bool) {
        guard let recorder else { return }
        renderEngine.setRecorder(nil)
        audioEngine.setRecordingSink(nil)
        self.recorder = nil
        recording = nil
        stopWatchingRecordingDisk()
        recorder.finish { [weak self] result in
            Task { @MainActor in
                switch result {
                case .success(let summary):
                    let size = RecordingDiskStatus.format(RecordingDiskStatus.read(recordingAt: summary.url).fileBytes)
                    var message = "Saved recording: \(summary.url.lastPathComponent) (\(size))"
                    if !summary.hasAudio { message += ", no audio" }
                    if summary.droppedFrames > 0 { message += ", \(summary.droppedFrames) frames dropped" }
                    if diskFull { message += ". Stopped: the disk is almost full" }
                    self?.importStatusMessage = message
                case .failure(let error):
                    self?.importStatusMessage = "Recording failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private static let recordingDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f
    }()

    static func safeFileName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "CRT" : cleaned
    }

    // MARK: - Camera Input

    private func watchCameras() {
        refreshCameras()
        guard cameraObservers.isEmpty else { return }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            cameraObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshCameras() }
            })
        }
    }

    private func refreshCameras() {
        cameras = CameraFeed.availableDevices()
    }

    /// Puts a live camera on a clip (A) or overlay (B) pad, asking for camera access the first
    /// time. A pad that's playing switches to the camera at once.
    public func assignCamera(_ camera: CameraDevice, toGroup group: KO2Group, padIndex: Int) {
        guard !isLiveLocked else {
            importStatusMessage = "Disable LIVE LOCK before changing pads"
            return
        }
        guard group == .a || group == .b else { return }
        Task {
            guard await CameraFeed.requestAccess() else {
                importStatusMessage = "Camera access is off: allow CRT in System Settings › Privacy & Security › Camera"
                return
            }
            let slot = MediaSlot.camera(deviceID: camera.id, name: camera.name, padIndex: padIndex)
            if group == .a {
                preset.clipSlots.removeAll { $0.padIndex == padIndex }
                preset.clipSlots.append(slot)
            } else {
                preset.overlaySlots.removeAll { $0.padIndex == padIndex }
                preset.overlaySlots.append(slot)
            }
            syncPresetToBridge()
            if group == .a, activeClipPad == padIndex {
                executeClipSwitch(toPadIndex: padIndex)
            } else if group == .b, activeOverlayPad == padIndex {
                overlayDeck.load(slot: slot)
            }
            importStatusMessage = "Camera on pad: \(camera.name)"
        }
    }

    /// Mirror and zoom of the camera on a clip (A) or overlay (B) pad. A pad that's playing
    /// changes at once.
    public func setCameraFraming(_ framing: CameraFraming, group: KO2Group, padIndex: Int) {
        guard group == .a || group == .b else { return }
        let path: WritableKeyPath<ShowPreset, [MediaSlot]> = group == .a ? \.clipSlots : \.overlaySlots
        guard let index = preset[keyPath: path].firstIndex(where: { $0.padIndex == padIndex && $0.isCamera }) else { return }
        preset[keyPath: path][index].cameraFraming = framing
        let slot = preset[keyPath: path][index]
        syncPresetToBridge()
        if group == .b, activeOverlayPad == padIndex {
            overlayDeck.load(slot: slot)
        } else if group == .a {
            // Whichever deck shows this pad (during a crossfade it can be either).
            for deck in [deckA, deckB] where deck.loadedSlot?.id == slot.id { deck.load(slot: slot) }
        }
    }

    /// The source layer's generator. "Camera" without a camera chosen yet takes the first one
    /// connected.
    public func setSourceKind(_ kind: SourceGeneratorKind) {
        if kind == .camera, preset.sourceCamera == nil {
            guard let first = cameras.first else {
                importStatusMessage = "No camera connected"
                return
            }
            setSourceCamera(first)
            return
        }
        commitPresetEdit { $0.shaderParams.sourceKind = kind }
    }

    /// Puts a live camera on the source layer, asking for camera access the first time. The
    /// framing already set for the layer is kept.
    public func setSourceCamera(_ camera: CameraDevice) {
        Task {
            guard await CameraFeed.requestAccess() else {
                importStatusMessage = "Camera access is off: allow CRT in System Settings › Privacy & Security › Camera"
                return
            }
            var slot = MediaSlot.camera(deviceID: camera.id, name: camera.name, padIndex: 0)
            slot.cameraFraming = preset.sourceCamera?.cameraFraming
            commitPresetEdit {
                $0.sourceCamera = slot
                $0.shaderParams.sourceKind = .camera
                if $0.shaderParams.sourceOpacity < 0.01 { $0.shaderParams.sourceOpacity = 1 }
            }
            importStatusMessage = "Camera on the source layer: \(camera.name)"
        }
    }

    /// Mirror and zoom of the source layer's camera.
    public func setSourceCameraFraming(_ framing: CameraFraming) {
        guard preset.sourceCamera != nil else { return }
        commitPresetEdit { $0.sourceCamera?.cameraFraming = framing }
    }

    /// A clip pad pressed by hand (pauses clip/scene autopilot for a phrase).
    public func triggerClipPad(_ padIndex: Int) {
        bridgeLock.withLock { $0.lookAutopilot.noteManualChange() }
        scheduleClipPad(padIndex)
    }

    private func scheduleClipPad(_ padIndex: Int) {
        let grid = preset.quantizeGrid
        if let immediatePad = clockManager.scheduleClipTrigger(padIndex: padIndex, grid: grid) {
            executeClipSwitch(toPadIndex: immediatePad)
        } else {
            queuedClipPad = padIndex
        }
    }

    /// `opacity`: what the overlay comes on at. Without it (a pad press) the overlay keeps the
    /// current opacity but comes on at 0.85 at least, so a press always shows something.
    public func toggleOverlayPad(_ padIndex: Int, opacity: Float? = nil) {
        if activeOverlayPad == padIndex {
            activeOverlayPad = nil
            overlayDeck.stop()
            preset.shaderParams.overlayOpacity = 0.0
            bridgeLock.withLock {
                $0.activeOverlayPad = nil
                $0.preset.shaderParams.overlayOpacity = 0.0
            }
        } else if let slot = preset.overlaySlots.first(where: { $0.padIndex == padIndex }) {
            activeOverlayPad = padIndex
            overlayDeck.load(slot: slot, frameZeroFallback: frameZeroCache.frameZero(for: slot.id))
            let op = opacity ?? max(preset.shaderParams.overlayOpacity, 0.85)
            preset.shaderParams.overlayOpacity = op
            bridgeLock.withLock {
                $0.activeOverlayPad = padIndex
                $0.preset.shaderParams.overlayOpacity = op
            }
        }
    }

    public func setPunchInFX(_ fx: PunchInFXKind, active: Bool, velocity: Float = 1.0) {
        bridgeLock.withLock { state in
            if active {
                state.activePunchIns[fx] = max(0.15, velocity)
                state.autopilot.noteManualHit()
            } else {
                state.activePunchIns.removeValue(forKey: fx)
            }
        }
    }

    /// Assigns a punch-in effect to a Group C pad (0...11).
    public func assignPunchIn(_ fx: PunchInFXKind, toPad pad: Int) {
        guard (0..<12).contains(pad) else { return }
        commitPresetEdit { preset in
            if preset.punchInPads.count != 12 {
                preset.punchInPads = (0..<12).map { preset.punchInFX(forPad: $0) }
            }
            preset.punchInPads[pad] = fx
        }
    }

    public func resetPunchInPads() {
        commitPresetEdit { $0.punchInPads = PunchInFXKind.defaultPadLayout }
    }

    /// Recalls a scene: its clip, overlay, look and audio modulation. The master dimmer,
    /// crossfader, macros and auto switch stay as they are (`sceneLook(keepingGlobalsFrom:)`),
    /// and the look glides over a beat or a bar (`preset.sceneGlide`) unless set to cut.
    /// `byAutopilot`: autopilot chose it on beat 1 of a bar, so its clip switches at once instead
    /// of waiting for the quantize grid, and it doesn't pause autopilot.
    public func recallScene(_ padIndex: Int, byAutopilot: Bool = false) {
        guard let scene = preset.scenes.first(where: { $0.padIndex == padIndex }) else { return }
        if !byAutopilot { bridgeLock.withLock { $0.lookAutopilot.noteManualChange() } }
        let current = preset.shaderParams
        preset.shaderParams = scene.shaderParams.sceneLook(keepingGlobalsFrom: current)
        if let routes = scene.modulationRoutes { preset.modulationRoutes = routes }
        startLookGlide(beats: preset.sceneGlide.beats)
        syncPresetToBridge()
        activeScenePad = padIndex
        if let clip = scene.clipPadIndex {
            if byAutopilot { executeClipSwitch(toPadIndex: clip) } else { scheduleClipPad(clip) }
        }
        // Set the scene's overlay state rather than toggling it: recalling a scene whose overlay
        // is already showing keeps it, and a scene without one turns the current one off.
        if let ov = scene.overlayPadIndex {
            // At the opacity the scene was saved with (a scene saved with the overlay faded
            // out still gets the pad's usual 0.85).
            let saved = preset.shaderParams.overlayOpacity
            if activeOverlayPad != ov { toggleOverlayPad(ov, opacity: saved > 0.001 ? saved : nil) }
        } else if let current = activeOverlayPad {
            toggleOverlayPad(current)
        }
    }

    /// Starts a glide from the look on screen now (even mid-glide) to the preset's look, which
    /// the caller then pushes with `syncPresetToBridge`. 0 beats = cut.
    private func startLookGlide(beats: Double) {
        let startBeat = clockManager.beatBuffer.read().beatPosition
        bridgeLock.withLock { state in
            let from = state.sceneGlide.map {
                $0.from.gliding(to: state.preset.shaderParams, t: $0.progress(at: startBeat))
            } ?? state.preset.shaderParams
            state.sceneGlide = beats > 0
                ? SceneGlideState(from: from, startBeat: startBeat, lengthBeats: beats)
                : nil
        }
    }

    /// Cycles the morph transition through the UI copy of the preset, so the morph menu
    /// updates and a later settings change doesn't revert it.
    public func cycleMorphMode() {
        commitPresetEdit { preset in
            let all = MorphTransitionMode.allCases
            let index = all.firstIndex(of: preset.shaderParams.morphMode) ?? 0
            preset.shaderParams.morphMode = all[(index + 1) % all.count]
        }
    }

    public func captureCurrentScene(toPad padIndex: Int) {
        let snap = SceneSnapshot(
            padIndex: padIndex,
            name: "scene \(ShowPreset.keyCap(forPad: padIndex))",
            clipPadIndex: activeClipPad,
            overlayPadIndex: activeOverlayPad,
            shaderParams: preset.shaderParams,
            modulationRoutes: preset.modulationRoutes
        )
        preset.scenes.removeAll { $0.padIndex == padIndex }
        preset.scenes.append(snap)
        syncPresetToBridge()
        activeScenePad = padIndex
    }

    // MARK: - MIDI Learn & Presets

    public func armMIDILearn(for action: MIDIControlAction, mode: PadTriggerMode = .latch, label: String) {
        midiLearnTargetLabel = label
        midiEngine.beginMIDILearn(for: action, mode: mode) { [weak self] newMapping in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.preset.midiMappings.removeAll { $0.action == newMapping.action }
                self.preset.midiMappings.append(newMapping)
                self.syncPresetToBridge()
                self.midiLearnTargetLabel = nil
            }
        }
    }

    public func cancelMIDILearn() {
        midiEngine.cancelMIDILearn()
        midiLearnTargetLabel = nil
    }

    /// Development aid for the `--test-kit` launch flag: replaces the preset with one where every
    /// pad is filled. 12 labelled clips (A), 12 alpha overlays (B), the default punch-in layout
    /// (C) and a scene on every Group D scene pad, each scene a different clip,
    /// overlay and look (source layer, glitch generator, morph, CRT). MIDI mappings and the
    /// master look are kept.
    public func loadTestKit() {
        importStatusMessage = "Generating test kit…"
        Task {
            do {
                let kit = try await TestKitGenerator.make()
                let caps = TestKitGenerator.keyCaps
                let generators = ProceduralGeneratorKind.allCases
                let sources = SourceGeneratorKind.generators
                // Blend/opacity pairs that keep the clip underneath visible.
                let sourceBlends: [(OverlayBlendMode, Float)] = [(.screen, 1), (.difference, 1), (.normal, 0.6), (.add, 0.7)]
                let morphs = MorphTransitionMode.allCases
                let scenePads = (0..<12).filter { ShowPreset.groupDActionPads[$0] == nil }
                let scenes: [SceneSnapshot] = scenePads.enumerated().map { k, i in
                    var look = preset.shaderParams
                    look.proceduralKind = generators[i % generators.count]
                    look.sourceKind = sources[k % sources.count]     // every source across the scene pads
                    (look.sourceBlendMode, look.sourceOpacity) = sourceBlends[k % sourceBlends.count]
                    look.morphMode = morphs[i % morphs.count]
                    look.crtIntensity = [0.2, 0.55, 0.9, 0.4][i % 4]
                    look.feedbackDecay = [0.1, 0.5, 0.8, 0.3][(i / 2) % 4]
                    look.overlayOpacity = i.isMultiple(of: 2) ? 0.85 : 0
                    return SceneSnapshot(
                        padIndex: i,
                        name: "test \(caps[i])",
                        clipPadIndex: (i * 5) % 12,                       // spread over the clip pads
                        overlayPadIndex: i.isMultiple(of: 2) ? (i * 7 + 3) % 12 : nil,
                        shaderParams: look
                    )
                }
                var kitPreset = ShowPreset(
                    name: "Test Kit",
                    clipSlots: kit.clips,
                    overlaySlots: kit.overlays,
                    scenes: scenes,
                    shaderParams: preset.shaderParams,
                    modulationRoutes: preset.modulationRoutes,
                    midiMappings: preset.midiMappings,
                    punchInPads: PunchInFXKind.defaultPadLayout
                )
                kitPreset.typeFlashWords = preset.typeFlashWords
                cancelPendingSet()
                setCurrentSet(nil) // the test kit isn't a set file: don't keep it as a set's edits
                preset = kitPreset
                activeScenePad = nil
                frameZeroCache.prewarm(slots: kit.clips + kit.overlays)
                syncPresetToBridge()
                importStatusMessage = "Test kit loaded: 12 clips, 12 overlays, 12 punch-ins, \(scenes.count) scenes"
            } catch {
                importStatusMessage = "Test kit failed: \(error.localizedDescription)"
            }
        }
    }

    /// Shows an open or save panel without a modal loop; `onChoose` runs when a file is chosen.
    ///
    /// The panels are asked for from SwiftUI menus and taps. `runModal()` there blocks while
    /// the menu is still closing (or swallows the click's mouse-up), which leaves SwiftUI
    /// believing a menu is open or a button held: right-click menus then stop opening until
    /// another panel is opened and closed, or the app is relaunched. A panel shown with
    /// `begin` lets the menu finish closing, and the deck stays usable while it is open.
    private func showFilePanel(_ panel: NSSavePanel, onChoose: @escaping @MainActor () -> Void) {
        // One panel at a time: asking again brings the open one to the front.
        if let open = openFilePanel {
            open.makeKeyAndOrderFront(nil)
            return
        }
        openFilePanel = panel
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                self?.openFilePanel = nil
                if response == .OK { onChoose() }
            }
        }
    }

    public func savePresetPanel() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(preset.name).\(ShowPreset.fileExtension)"
        showFilePanel(panel) { [self] in
            if let url = panel.url { savePreset(to: url) }
        }
    }

    private func savePreset(to url: URL) {
        do {
            preset.updatedAt = Date()
            try preset.save(to: url)
            // What's on screen is now this file: it joins the set list as the current set.
            addSets(paths: [url.path])
            setEdits[url.path] = nil
            setCurrentSet(url.path)
            importStatusMessage = "Saved set: \(url.lastPathComponent)"
        } catch {
            importStatusMessage = "Save failed: \(error.localizedDescription)"
        }
    }

    /// Picks `.crtset` files, adds them to the set list and switches to the first one on the
    /// next bar.
    public func loadPresetPanel() {
        chooseSetFiles { [self] paths in
            guard let first = paths.first else { return }
            addSets(paths: paths)
            switchToSet(first)
        }
    }

    // MARK: - Sets

    /// Adds `.crtset` files to the end of the set list (without switching).
    public func addSetsPanel() {
        chooseSetFiles { [self] paths in addSets(paths: paths) }
    }

    private func chooseSetFiles(then use: @escaping @MainActor ([String]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if let type = UTType(filenameExtension: ShowPreset.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        showFilePanel(panel) { use(panel.urls.map(\.path)) }
    }

    public func addSets(paths: [String]) {
        setList.add(paths)
        UserDefaults.standard.set(setList.paths, forKey: Self.setListKey)
    }

    /// Takes a set off the list. The picture doesn't change; its edits in this show are dropped.
    public func removeSet(_ path: String) {
        setList.remove(path)
        setEdits[path] = nil
        UserDefaults.standard.set(setList.paths, forKey: Self.setListKey)
        if pendingSetPath == path { cancelPendingSet() }
        if currentSetPath == path { setCurrentSet(nil) }
    }

    /// Next (+1) or previous (-1) set in the list, wrapping around. Steps from the armed set if
    /// one is waiting, so pressing twice within a bar goes two sets on.
    public func switchSet(by offset: Int) {
        guard let path = setList.neighbour(of: pendingSetPath ?? currentSetPath, offset: offset) else { return }
        switchToSet(path)
    }

    /// The `index`-th set in the list (0-based), for the ⌘1...⌘9 shortcuts.
    public func switchToSet(at index: Int) {
        guard setList.paths.indices.contains(index) else { return }
        switchToSet(setList.paths[index])
    }

    /// Arms a set to go live on the next bar line, once its opening clip and overlay are decoded
    /// (so they show at once). Choosing the armed set again switches right away; choosing the set
    /// already on screen cancels an armed one. On the switch the decks crossfade to the set's
    /// opening scene (its lowest scene pad, else its first clip) and the look glides over a bar.
    /// MIDI mappings, dimmer, crossfader, macros and autopilot on/off stay as they are.
    public func switchToSet(_ path: String, immediately: Bool = false) {
        if path == currentSetPath {
            cancelPendingSet()
            return
        }
        if let pending = pendingSet, pending.path == path {
            commitSetSwitch(token: pending.token)
            return
        }
        let incoming: ShowPreset
        if let edited = setEdits[path] {
            incoming = edited
        } else {
            do {
                incoming = try ShowPreset.load(from: URL(fileURLWithPath: path))
            } catch {
                importStatusMessage = "Can't open set \(SetList.displayName(of: path)): \(error.localizedDescription)"
                return
            }
        }
        setSwitchToken += 1
        let token = setSwitchToken
        pendingSet = (path, incoming, token)
        pendingSetPath = path
        bridgeLock.withLock { $0.setSwitchDue = nil }
        if immediately {
            frameZeroCache.prewarm(slots: incoming.clipSlots + incoming.overlaySlots)
            commitSetSwitch(token: token)
            return
        }
        let opening = Self.openingSlots(of: incoming)
        let rest = (incoming.clipSlots + incoming.overlaySlots).filter { slot in !opening.contains { $0.id == slot.id } }
        Task { [weak self] in
            await self?.frameZeroCache.prewarmAndWait(slots: opening)
            guard let self, self.pendingSet?.token == token else { return }
            let due = BeatMath.nextQuantizedBeat(currentBeat: self.clockManager.beatBuffer.read().beatPosition, grid: .oneBar)
            self.bridgeLock.withLock { $0.setSwitchDue = (due, token) }
            self.frameZeroCache.prewarm(slots: rest)
        }
    }

    public func cancelPendingSet() {
        pendingSet = nil
        pendingSetPath = nil
        bridgeLock.withLock { $0.setSwitchDue = nil }
    }

    private static func openingSlots(of set: ShowPreset) -> [MediaSlot] {
        let clip = set.openingClipPad.flatMap { pad in set.clipSlots.first { $0.padIndex == pad } }
        let overlay = set.openingScene?.overlayPadIndex.flatMap { pad in set.overlaySlots.first { $0.padIndex == pad } }
        return [clip, overlay].compactMap { $0 }
    }

    /// Puts the armed set on screen (called on its bar line, or at once).
    private func commitSetSwitch(token: Int) {
        guard let pending = pendingSet, pending.token == token else { return }
        pendingSet = nil
        pendingSetPath = nil
        bridgeLock.withLock { $0.setSwitchDue = nil }

        if let current = currentSetPath { setEdits[current] = preset }
        // The first set of the show brings its own MIDI mappings; after that the controller
        // stays as it is.
        var next = preset.handingOver(to: pending.preset, keepingMIDI: currentSetPath != nil)

        // Pad numbers mean other media in the new set: a queued clip and the overlay of the old
        // set are dropped (the scene below brings its own overlay).
        clockManager.cancelClipTrigger()
        if activeOverlayPad != nil {
            overlayDeck.stop()
            activeOverlayPad = nil
            next.shaderParams.overlayOpacity = 0
            bridgeLock.withLock { $0.activeOverlayPad = nil }
        }

        let opening = next.openingScene
        if let scene = opening {
            next.shaderParams = scene.shaderParams.sceneLook(keepingGlobalsFrom: next.shaderParams)
            if let routes = scene.modulationRoutes { next.modulationRoutes = routes }
        }
        preset = next
        startLookGlide(beats: SceneGlide.bar.beats)
        syncPresetToBridge()
        activeScenePad = opening?.padIndex

        if let clip = next.openingClipPad { executeClipSwitch(toPadIndex: clip) }
        if let overlay = opening?.overlayPadIndex { toggleOverlayPad(overlay) }

        frameZeroCache.keepOnly(Set((next.clipSlots + next.overlaySlots).map(\.id)))
        setCurrentSet(pending.path)
        importStatusMessage = "Set: \(SetList.displayName(of: pending.path))"
    }

    private func setCurrentSet(_ path: String?) {
        currentSetPath = path
        UserDefaults.standard.set(path, forKey: Self.currentSetKey)
    }

    // MARK: - Real-Time DisplayLink Render Loop (Off Main Thread)

    private func startDisplayLink(displayID: CGDirectDisplayID) {
        stopDisplayLink()
        var link: CVDisplayLink?
        guard CVDisplayLinkCreateWithCGDisplay(displayID, &link) == kCVReturnSuccess,
              let validLink = link else {
            return
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        CVDisplayLinkSetOutputCallback(validLink, { _, _, inOutputTime, _, _, userInfo -> CVReturn in
            guard let ptr = userInfo else { return kCVReturnSuccess }
            let controller = Unmanaged<PerformanceEngineController>.fromOpaque(ptr).takeUnretainedValue()
            let hostTime = Double(inOutputTime.pointee.hostTime) / 1_000_000_000.0
            controller.renderTick(hostTime: hostTime)
            return kCVReturnSuccess
        }, selfPtr)

        // Integer-divisor pacing: the largest divisor that keeps the rate >= target
        // (120 Hz → 60 fps, 60 Hz → 60 fps, 144 Hz → 72 fps, 90 Hz → 90 fps).
        let period = CVDisplayLinkGetNominalOutputVideoRefreshPeriod(validLink)
        let refreshRate = period.timeValue > 0 ? Double(period.timeScale) / Double(period.timeValue) : 60
        let divisor = max(1, Int(refreshRate / Self.targetFrameRate + 0.01))
        framePacer.withLock { $0 = FramePacer(divisor: divisor, tick: 0) }

        CVDisplayLinkStart(validLink)
        self.displayLink = validLink
    }

    private func stopDisplayLink() {
        if let link = displayLink {
            CVDisplayLinkStop(link)
            displayLink = nil
        }
    }

    /// Executes once per external-display vsync on the CVDisplayLink high-priority thread.
    nonisolated private func renderTick(hostTime: CFTimeInterval) {
        let shouldRender = framePacer.withLock { pacer -> Bool in
            defer { pacer.tick = (pacer.tick + 1) % pacer.divisor }
            return pacer.tick == 0
        }
        guard shouldRender else { return }

        // 1. Drain CoreMIDI events (< 1 ms latency)
        midiEngine.eventQueue.drain(into: &renderScratch.midiEvents)
        for event in renderScratch.midiEvents {
            processMIDIEventOnRenderThread(event)
        }

        // 2. Advance master beat clock & check quantized triggers
        let beat = clockManager.tick(hostTime: ProcessInfo.processInfo.systemUptime)
        if let duePad = clockManager.consumeDueClipTrigger(currentBeat: beat.beatPosition) {
            executeClipSwitch(toPadIndex: duePad)
        }
        let dueSet = bridgeLock.withLock { state -> Int? in
            guard let due = state.setSwitchDue, beat.beatPosition >= due.beat else { return nil }
            state.setSwitchDue = nil
            return due.token
        }
        if let token = dueSet {
            Task { @MainActor [weak self] in self?.commitSetSwitch(token: token) }
        }

        // 3. Read lock-free audio DSP snapshot & raw waveform/spectrum textures
        let audio = audioEngine.analysisBuffer.read()
        let audioTex = audioEngine.textureBuffer.read()

        // 4. Advance smooth Deck A <-> Deck B morph crossfade & evaluate final GPU params
        // Under the lock: only advance the crossfade and copy the inputs (a small struct plus
        // copy-on-write arrays/dictionaries). The evaluation runs after the lock is released, so
        // main-thread edits never wait on it.
        let (baseParams, routes, punchIns, speedMult, lookAction, typeUnderText, sourceCamera) = bridgeLock.withLock { state in
            // Autopilot decides on the beat grid; its hit joins the manual punch-ins (a manual
            // hit of the same effect wins).
            state.autopilot.step(beat: beat, audio: audio, settings: state.preset.autopilot,
                                 pool: state.preset.punchInPads)
            let lookAction = state.lookAutopilot.step(
                beat: beat, audio: audio, settings: state.preset.autopilot,
                clipPads: state.preset.clipSlots.map(\.padIndex),
                scenePads: state.preset.scenes.map(\.padIndex),
                currentClip: state.activeClipPad
            )
            var punchIns = state.activePunchIns
            if let auto = state.autopilot.active, punchIns[auto.fx] == nil {
                punchIns[auto.fx] = auto.strength
            }
            state.punchInOrder.update(active: punchIns.keys)
            let typeUnderText = state.punchInOrder.typeFlashUnderText(active: punchIns)
            let step: Float = 0.08 // ~12 frames smooth transition at 60 Hz
            if abs(state.crossfadeTarget - state.crossfadeCurrent) > 0.002 {
                state.crossfadeCurrent += (state.crossfadeTarget - state.crossfadeCurrent) * step
            } else {
                state.crossfadeCurrent = state.crossfadeTarget
            }
            var params = state.preset.shaderParams
            if let glide = state.sceneGlide {
                let t = glide.progress(at: beat.beatPosition)
                if t >= 1 { state.sceneGlide = nil } else { params = glide.from.gliding(to: params, t: t) }
            }
            params.crossfader = state.crossfadeCurrent
            return (params, state.preset.modulationRoutes, punchIns, state.speedMultiplier, lookAction, typeUnderText,
                    state.preset.sourceCamera)
        }

        // Clip/scene autopilot: it decides on beat 1 of a bar, so a clip switches right away.
        switch lookAction {
        case .switchClip(let pad)?:
            executeClipSwitch(toPadIndex: pad)
        case .recallScene(let pad)?:
            Task { @MainActor [weak self] in self?.recallScene(pad, byAutopilot: true) }
        case nil:
            break
        }

        var finalParams = baseParams.evaluated(audio: audio, beat: beat, routes: routes, activePunchIns: punchIns)
        finalParams.typeFlashUnderText = typeUnderText ? 1 : 0
        // Pressure picks the slice length; with both stutter pads held, the shorter slice wins.
        let stutterDiv = punchIns
            .compactMap { fx, pressure in fx.stutterDivision(pressure: pressure) }
            .min()

        // 5. Sync active ProRes decks to live BPM & sample latest zero-copy IOSurface frames
        deckA.syncToClock(beat: beat, speedMultiplier: speedMult, stutterDivision: stutterDiv)
        deckB.syncToClock(beat: beat, speedMultiplier: speedMult, stutterDivision: stutterDiv)
        overlayDeck.syncToClock(beat: beat, speedMultiplier: speedMult, stutterDivision: nil)

        let mediaTime = CACurrentMediaTime()
        let bufA = deckA.copyLatestPixelBuffer(forHostTime: mediaTime)
        let bufB = deckB.copyLatestPixelBuffer(forHostTime: mediaTime)
        let bufOv = overlayDeck.copyLatestPixelBuffer(forHostTime: mediaTime)
        let showsSourceCamera = finalParams.sourceKind == .camera && finalParams.sourceOpacity > 0.001
        updateSourceCameraDeck(camera: sourceCamera, shown: showsSourceCamera)
        let bufSource = showsSourceCamera ? sourceCameraDeck.copyLatestPixelBuffer(forHostTime: mediaTime) : nil

        // 6. Encode single 16-bit HDR Metal command buffer -> HDMI + Preview
        renderEngine.renderFrame(
            hostTime: hostTime,
            params: finalParams,
            audio: audio,
            audioTextures: audioTex,
            beat: beat,
            deckABuffer: bufA,
            deckBBuffer: bufB,
            overlayBuffer: bufOv,
            sourceCameraBuffer: bufSource,
            cameras: CameraInputs(
                deckA: deckA.cameraFraming,
                deckB: deckB.cameraFraming,
                overlay: overlayDeck.cameraFraming,
                source: sourceCameraDeck.cameraFraming
            )
        )
    }

    /// Starts the source layer's camera when the layer shows it (also by a scene or a glide),
    /// follows a change of camera or framing, and stops it a moment after the layer lets go.
    nonisolated private func updateSourceCameraDeck(camera: MediaSlot?, shown: Bool) {
        if shown, let camera {
            sourceCameraIdleFrames = 0
            if sourceCameraDeck.loadedSlot != camera { sourceCameraDeck.load(slot: camera) }
        } else if sourceCameraDeck.loadedSlot != nil {
            sourceCameraIdleFrames += 1
            if camera == nil || sourceCameraIdleFrames > Self.sourceCameraLingerFrames {
                sourceCameraDeck.stop()
            }
        }
    }

    nonisolated func executeClipSwitch(toPadIndex padIndex: Int) {
        // A pad with nothing to play (empty, or its file is gone) leaves the picture alone:
        // crossfading to a deck that wasn't loaded would bring back whatever it played last.
        let found = bridgeLock.withLock { state in
            state.preset.clipSlots.first(where: { $0.padIndex == padIndex })
        }
        guard let slot = found, slot.isCamera
                || FileManager.default.fileExists(atPath: slot.cachedProResPath ?? slot.sourcePath) else { return }

        let targetIsB = bridgeLock.withLock { state -> Bool in
            state.activeDeckIsB.toggle()
            state.crossfadeTarget = state.activeDeckIsB ? 1.0 : 0.0
            state.activeClipPad = padIndex
            return state.activeDeckIsB
        }
        let f0 = frameZeroCache.frameZero(for: slot.id)
        (targetIsB ? deckB : deckA).load(slot: slot, frameZeroFallback: f0)
    }

    nonisolated func processMIDIEventOnRenderThread(_ event: RawMIDIEvent) {
        let mappings = bridgeLock.withLock { $0.preset.midiMappings }

        // Match Note Off against Momentary Punch-In FX mappings cleanly
        if event.kind == .noteOff {
            for map in mappings where map.kind == .noteOn && map.number == event.number {
                if let ch = map.channel, ch != event.channel { continue }
                if case .punchInFX(let fx) = map.action {
                    _ = bridgeLock.withLock { $0.activePunchIns.removeValue(forKey: fx) }
                }
                if case .punchInPad(let pad) = map.action {
                    bridgeLock.withLock { state in
                        if let fx = state.heldPadFX.removeValue(forKey: pad) {
                            state.activePunchIns.removeValue(forKey: fx)
                        }
                    }
                }
            }
            return
        }

        // Aftertouch updates the pressure of held punch-ins live. Poly aftertouch carries the pad's
        // note, so it only changes that pad's effect; channel aftertouch changes every held effect.
        if event.kind == .polyAftertouch || event.kind == .channelAftertouch {
            let pressure = max(0.15, event.value)
            bridgeLock.withLock { state in
                if event.kind == .channelAftertouch {
                    for key in state.activePunchIns.keys {
                        state.activePunchIns[key] = pressure
                    }
                    return
                }
                for map in mappings where map.kind == .noteOn && map.number == event.number {
                    if let ch = map.channel, ch != event.channel { continue }
                    switch map.action {
                    case .punchInPad(let pad):
                        if let fx = state.heldPadFX[pad], state.activePunchIns[fx] != nil {
                            state.activePunchIns[fx] = pressure
                        }
                    case .punchInFX(let fx):
                        if state.activePunchIns[fx] != nil {
                            state.activePunchIns[fx] = pressure
                        }
                    default:
                        break
                    }
                }
            }
            return
        }

        for map in mappings {
            if let ch = map.channel, ch != event.channel { continue }
            guard map.kind == event.kind && map.number == event.number else { continue }

            // A CC arrives with every value on the way (a knob sweep sends dozens), not once
            // per press like a note. Only the continuous controls take each value.
            if event.kind == .controlChange {
                switch map.action {
                case .crossfader, .macroX, .macroY, .masterDimmer, .toggleAutopilot:
                    break
                // Held while the control is up; back at zero is the release (a CC has no note-off).
                case .punchInFX(let fx):
                    if event.value <= 0 {
                        _ = bridgeLock.withLock { $0.activePunchIns.removeValue(forKey: fx) }
                        continue
                    }
                case .punchInPad(let pad):
                    if event.value <= 0 {
                        bridgeLock.withLock { state in
                            if let fx = state.heldPadFX.removeValue(forKey: pad) {
                                state.activePunchIns.removeValue(forKey: fx)
                            }
                        }
                        continue
                    }
                // Everything else fires once, each time the control crosses the middle upwards.
                default:
                    let high = event.value >= 0.5
                    let crossedUp = ccWasHigh.withLock { wasHigh in
                        defer { wasHigh[map.action] = high }
                        return high && !(wasHigh[map.action] ?? false)
                    }
                    guard crossedUp else { continue }
                }
            }

            switch map.action {
            case .triggerClipPad(let pad):
                let grid = bridgeLock.withLock { state in
                    state.lookAutopilot.noteManualChange()
                    return state.preset.quantizeGrid
                }
                if let immediate = clockManager.scheduleClipTrigger(padIndex: pad, grid: grid) {
                    executeClipSwitch(toPadIndex: immediate)
                }
            case .toggleOverlayPad(let pad):
                Task { @MainActor [weak self] in
                    self?.toggleOverlayPad(pad)
                }
            case .punchInFX(let fx):
                bridgeLock.withLock {
                    $0.activePunchIns[fx] = max(0.2, event.value)
                    $0.autopilot.noteManualHit()
                }
            case .punchInPad(let pad):
                bridgeLock.withLock { state in
                    let fx = state.preset.punchInFX(forPad: pad)
                    state.activePunchIns[fx] = max(0.2, event.value)
                    state.heldPadFX[pad] = fx
                    state.autopilot.noteManualHit()
                }
            case .recallScene(let scenePad):
                Task { @MainActor [weak self] in
                    self?.recallScene(scenePad)
                }
            case .crossfader:
                bridgeLock.withLock {
                    $0.crossfadeTarget = event.value
                    $0.crossfadeCurrent = event.value
                }
            case .macroX, .macroY, .masterDimmer:
                // On screen at once; `refreshUISnapshot` moves it into the published preset.
                bridgeLock.withLock {
                    Self.applyMIDIKnob(map.action, value: event.value, to: &$0.preset.shaderParams)
                    $0.midiKnobs[map.action] = event.value
                }
            case .tapTempo:
                clockManager.tapTempo(at: event.timestamp)
            case .nudgePhaseForward:
                clockManager.nudgePhase(beats: 0.04)
            case .nudgePhaseBackward:
                clockManager.nudgePhase(beats: -0.04)
            // These change the preset, so they go through the UI copy (a MIDI-learned mapping).
            case .cycleMorphMode:
                Task { @MainActor [weak self] in self?.cycleMorphMode() }
            case .toggleAutoReactivity:
                Task { @MainActor [weak self] in
                    self?.commitPresetEdit { $0.shaderParams.autoEnergyReactivity.toggle() }
                }
            case .cleanOutput:
                Task { @MainActor [weak self] in self?.cleanOutput() }
            case .nextSet, .previousSet:
                let offset = map.action == .nextSet ? 1 : -1
                Task { @MainActor [weak self] in self?.switchSet(by: offset) }
            case .toggleRecording:
                Task { @MainActor [weak self] in self?.toggleRecording() }
            // A pad toggles autopilot; a knob or fader sets it (on from the middle up).
            case .toggleAutopilot:
                let kind = event.kind
                let value = event.value
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if kind == .controlChange {
                        let on = value >= 0.5
                        if on != self.preset.autopilot.enabled { self.setAutopilotEnabled(on) }
                    } else {
                        self.toggleAutopilot()
                    }
                }
            }
        }
    }

    func refreshUISnapshot() {
        monitor.update(
            audio: audioEngine.analysisBuffer.read(),
            beat: clockManager.beatBuffer.read(),
            telemetry: renderEngine.telemetryBuffer.read()
        )
        monitor.update(connectedMIDIDevices: midiEngine.connectedDevices, recentMIDILog: midiEngine.recentMIDILog)

        // Assigning a @Published property fires objectWillChange even when the value is
        // unchanged, which would re-render the entire Control Deck at 30 Hz. Only write on change.
        let queued = clockManager.queuedClipPadIndex
        if queuedClipPad != queued { queuedClipPad = queued }

        // Knobs turned on the controller since the last refresh become part of the preset.
        let knobs = bridgeLock.withLock { state -> [MIDIControlAction: Float] in
            defer { state.midiKnobs.removeAll(keepingCapacity: true) }
            return state.midiKnobs
        }
        if !knobs.isEmpty {
            var params = preset.shaderParams
            for (action, value) in knobs { Self.applyMIDIKnob(action, value: value, to: &params) }
            if params != preset.shaderParams { preset.shaderParams = params }
        }

        let live = bridgeLock.withLock { state -> (Int?, Int?, [PunchInFXKind: Float]) in
            var punchIns = state.activePunchIns
            if let auto = state.autopilot.active, punchIns[auto.fx] == nil { punchIns[auto.fx] = auto.strength }
            return (state.activeClipPad, state.activeOverlayPad, punchIns)
        }
        if activeClipPad != live.0 { activeClipPad = live.0 }
        if activeOverlayPad != live.1 { activeOverlayPad = live.1 }
        if activePunchIns != live.2 { activePunchIns = live.2 }
    }
}
