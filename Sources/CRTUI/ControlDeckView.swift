import AppKit
import CRTAudio
import CRTClock
import CRTCore
import CRTMedia
import CRTMIDI
import CRTRender
import SwiftUI

/// SwiftUI wrapper embedding a zero-copy `MetalSurfaceView` preview inside the Control Deck.
public struct MetalPreviewView: NSViewRepresentable {
    public let renderEngine: MetalRenderEngine

    public init(renderEngine: MetalRenderEngine) {
        self.renderEngine = renderEngine
    }

    public func makeCoordinator() -> MetalRenderEngine { renderEngine }

    public func makeNSView(context: Context) -> MetalSurfaceView {
        let view = MetalSurfaceView(device: renderEngine.device, lowLatencyDoubleBuffer: false)
        renderEngine.attachPreviewLayer(view.metalLayer)
        let layer = view.metalLayer
        view.onVisibilityChange = { [renderEngine] visible in
            renderEngine.setPreviewLayerVisible(layer, visible)
        }
        return view
    }

    public func updateNSView(_ nsView: MetalSurfaceView, context: Context) {
        // Drawable size is maintained by MetalSurfaceView.layout(); nothing to sync here.
    }

    /// Releases the preview target when the deck preview goes away (e.g. popped out), unless
    /// the pop-out window has already taken it over.
    public static func dismantleNSView(_ nsView: MetalSurfaceView, coordinator: MetalRenderEngine) {
        coordinator.detachPreviewLayer(nsView.metalLayer)
    }
}

/// The Control Deck: a dark instrument faceplate (see `CRTTheme`) with
/// - a transport strip: wordmark, BPM display, clock & quantize, audio meter, output & live lock
/// - 01 output: live Metal preview, morph, procedural and overlay controls
/// - 02 pads: the EP-133 K.O. II 3×4 pad mirror with groups, MIDI learn and monitor
/// - 03 fx: master shader faders and the audio modulation matrix
public struct ControlDeckView: View {
    @ObservedObject public var engine: PerformanceEngineController
    @State private var showMIDIMonitor: Bool = false

    private typealias P = CRTTheme.Palette
    private typealias T = CRTTheme.Typography
    private typealias S = CRTTheme.Space

    public init(engine: PerformanceEngineController) {
        self.engine = engine
    }

    public var body: some View {
        VStack(spacing: S.s) {
            transportStrip
            HStack(alignment: .top, spacing: S.s) {
                outputPanel
                    .frame(minWidth: 370, maxWidth: 430)
                padsPanel
                    .frame(minWidth: 400, maxWidth: .infinity)
                fxPanel
                    .frame(minWidth: 310, maxWidth: 350)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(S.s)
        .background(ChassisBackground().ignoresSafeArea())
        .foregroundStyle(P.ink)
        .tint(P.orange)
    }

    // MARK: - Transport strip

    /// Phase nudge per click in beats: a fine step, or a whole beat while ⌥ is held.
    static func nudgeStep(optionHeld: Bool = NSEvent.modifierFlags.contains(.option)) -> Double {
        optionHeld ? 1.0 : 0.04
    }

    /// Input key legend: what is actually being captured.
    static func inputLabel(_ target: CaptureTarget) -> String {
        switch target {
        case .rekordbox: return "in: rkbx"
        case .systemMix: return "in: mix"
        case .lineIn: return "in: line"
        case .none: return "in: off"
        }
    }

    static func inputHelp(_ target: CaptureTarget) -> String {
        switch target {
        case .rekordbox: return "Capturing Rekordbox's audio. Click for line-in."
        case .systemMix: return "Rekordbox isn't playing audio yet, so CRT hears every app (notifications too). Switches to Rekordbox automatically when it starts. Click for line-in."
        case .lineIn: return "Capturing the default audio input. Click for Rekordbox."
        case .none: return "No audio input. Click to capture Rekordbox."
        }
    }

    private var transportStrip: some View {
        HStack(spacing: S.s) {
            wordmark

            DisplayWindow(padding: S.m, height: CRTTheme.Size.displayHeight) {
                BeatReadout(monitor: engine.monitor, onSetDownbeat: { engine.clockManager.setDownbeat() })
            }
            .fixedSize()

            Button("tap") { engine.clockManager.tapTempo() }
                .buttonStyle(KeyButtonStyle(minWidth: 44))
                .fixedSize()

            // Fix a half- or double-tempo reading; detection keeps the chosen octave.
            // Stacked compact keys so the pair takes one key's width in the strip.
            VStack(spacing: S.xxs) {
                Button("×2") { engine.clockManager.scaleTempo(by: 2.0) }
                    .buttonStyle(KeyButtonStyle(minWidth: 28, compact: true))
                    .help("Double the tempo")
                Button("÷2") { engine.clockManager.scaleTempo(by: 0.5) }
                    .buttonStyle(KeyButtonStyle(minWidth: 28, compact: true))
                    .help("Halve the tempo")
            }
            .fixedSize()

            // Phase nudge: a small step per click to line the beat up with the music, or a
            // whole beat with ⌥ to move the downbeat (beat 1 isn't detected).
            VStack(spacing: S.xxs) {
                Button("+") { engine.clockManager.nudgePhase(beats: Self.nudgeStep()) }
                    .buttonStyle(KeyButtonStyle(minWidth: 28, compact: true))
                    .help("Nudge the beat forward (⌥-click: one whole beat)")
                Button("−") { engine.clockManager.nudgePhase(beats: -Self.nudgeStep()) }
                    .buttonStyle(KeyButtonStyle(minWidth: 28, compact: true))
                    .help("Nudge the beat back (⌥-click: one whole beat)")
            }
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("phase nudge")

            autopilotKey
            cleanKey
            recordKey
            if let disk = engine.recordingDisk {
                Text(disk.text)
                    .font(T.legend)
                    .monospacedDigit()
                    .foregroundStyle(disk.isLow ? P.orange : P.inkSecondary)
                    .fixedSize()
                    .help("Size of the recording so far and free space on its disk. The recording stops by itself when the disk is almost full.")
                    .accessibilityLabel("recording size and free disk space")
            }

            KeyMenu(
                legend: "clock",
                items: ClockSourceKind.allCases,
                selection: engine.clockSourceKind,
                title: { $0.rawValue.lowercased() },
                onSelect: { engine.switchClockSource($0) }
            )

            KeyMenu(
                legend: "q",
                items: QuantizeGrid.allCases,
                selection: engine.preset.quantizeGrid,
                title: { $0.rawValue.lowercased() },
                onSelect: { grid in engine.commitPresetEdit { $0.quantizeGrid = grid } }
            )

            divider

            DisplayWindow(height: CRTTheme.Size.displayHeight) {
                AudioMeterStrip(monitor: engine.monitor)
            }
            .fixedSize()

            Button(Self.inputLabel(engine.captureTarget)) {
                let next: AudioInputSourceKind = engine.audioSourceKind == .rekordboxProcessTap
                    ? .hardwareInput(deviceName: nil)
                    : .rekordboxProcessTap
                engine.switchAudioSource(next)
            }
            .buttonStyle(KeyButtonStyle())
            .fixedSize()
            .help(Self.inputHelp(engine.captureTarget))

            Spacer(minLength: 0)

            hdmiMenu

            Button {
                engine.setLiveLocked(!engine.isLiveLocked)
            } label: {
                HStack(spacing: S.xs + S.xxs) {
                    Image(systemName: engine.isLiveLocked ? "lock.fill" : "lock.open")
                        .font(T.icon)
                    Text(engine.isLiveLocked ? "locked" : "live lock")
                }
            }
            .buttonStyle(KeyButtonStyle(isLit: engine.isLiveLocked))
            .fixedSize()
        }
        .padding(.horizontal, S.m)
        .padding(.vertical, S.s)
        .background(P.faceplate, in: RoundedRectangle(cornerRadius: CRTTheme.Radius.panel))
        .overlay(
            RoundedRectangle(cornerRadius: CRTTheme.Radius.panel)
                .strokeBorder(P.rule, lineWidth: CRTTheme.Size.hairline)
        )
    }

    private var wordmark: some View {
        HStack(alignment: .firstTextBaseline, spacing: S.xs) {
            Text("crt")
                .font(T.wordmark)
                .foregroundStyle(P.ink)
            RoundedRectangle(cornerRadius: 1)
                .fill(P.orange)
                .frame(width: 7, height: 7)
        }
        .padding(.trailing, S.xs)
        .fixedSize()
        .accessibilityLabel("CRT")
    }

    private var divider: some View {
        Rectangle()
            .fill(P.rule)
            .frame(width: CRTTheme.Size.hairline, height: 28)
            .padding(.horizontal, S.xs)
    }

    private var hdmiMenu: some View {
        Menu {
            Button("off (preview only)") { engine.openHDMIOutput(onScreenIndex: nil) }
            Divider()
            ForEach(Array(engine.availableScreens.enumerated()), id: \.offset) { idx, screen in
                Button("display \(idx + 1): \(screen.localizedName) (\(Int(screen.frame.width))×\(Int(screen.frame.height)))") {
                    engine.openHDMIOutput(onScreenIndex: idx)
                }
            }
            Divider()
            Picker("resolution", selection: Binding(
                get: { engine.outputResolution },
                set: { engine.setOutputResolution($0) }
            )) {
                ForEach(OutputResolution.allCases, id: \.self) { res in
                    Text(res == .p1080 ? "\(res.rawValue) (default)" : res.rawValue).tag(res)
                }
            }
            .pickerStyle(.menu)
        } label: {
            KeyMenuLabel(
                legend: "out",
                value: engine.isWaitingForOutputDisplay
                    ? "wait"
                    : (engine.selectedOutputScreenIndex.map { "\($0 + 1)" } ?? "off"),
                isLit: engine.selectedOutputScreenIndex != nil
            )
        }
        .help(engine.isWaitingForOutputDisplay
              ? "The output display was unplugged. CRT keeps running and reopens the output when the same display is plugged back in."
              : "Fullscreen output display and render resolution (never above the display's own; higher is sharper but costs the GPU more — watch the ms readout)")
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    // MARK: - 01 output

    private var outputPanel: some View {
        FaceplatePanel(index: "01", title: "output", accessory: { setKeys }) {
            previewMonitor

            VStack(alignment: .leading, spacing: S.s) {
                LegendRule(title: "morph")
                labeledMenu("mode",
                            items: MorphTransitionMode.allCases,
                            selection: engine.preset.shaderParams.morphMode,
                            title: { $0.displayName.lowercased() },
                            set: { mode in engine.commitPresetEdit { $0.shaderParams.morphMode = mode } })

                LegendRule(title: "source")
                    .padding(.top, S.xs)
                labeledMenu("generator",
                            items: SourceGeneratorKind.allCases,
                            selection: engine.preset.shaderParams.sourceKind,
                            title: { $0.displayName.lowercased() },
                            set: { kind in engine.setSourceKind(kind) })
                if engine.preset.shaderParams.sourceKind == .camera {
                    sourceCameraRows
                }
                labeledMenu("blend",
                            items: OverlayBlendMode.allCases,
                            selection: engine.preset.shaderParams.sourceBlendMode,
                            title: { $0.displayName.lowercased() },
                            set: { mode in engine.commitPresetEdit { $0.shaderParams.sourceBlendMode = mode } })
                fader("opacity", \.shaderParams.sourceOpacity, range: 0...1)
                fader("color range", \.shaderParams.sourceColorRange, range: 0...1)
                sourceColorsRow

                LegendRule(title: "glitch")
                    .padding(.top, S.xs)
                labeledMenu("generator",
                            items: ProceduralGeneratorKind.allCases,
                            selection: engine.preset.shaderParams.proceduralKind,
                            title: { $0.displayName.lowercased() },
                            set: { kind in engine.commitPresetEdit { $0.shaderParams.proceduralKind = kind } })
                fader("opacity", \.shaderParams.proceduralOpacity, range: 0...1)

                LegendRule(title: "overlay")
                    .padding(.top, S.xs)
                labeledMenu("blend",
                            items: OverlayBlendMode.allCases,
                            selection: engine.preset.shaderParams.overlayBlendMode,
                            title: { $0.displayName.lowercased() },
                            set: { mode in engine.commitPresetEdit { $0.shaderParams.overlayBlendMode = mode } })
                fader("opacity", \.shaderParams.overlayOpacity, range: 0...1)

                LegendRule(title: "master")
                    .padding(.top, S.xs)
                fader("dimmer", \.shaderParams.masterDimmer, range: 0...1)
            }

            if let msg = engine.importStatusMessage {
                HStack(spacing: S.s) {
                    LED(isOn: true)
                    Text(msg.lowercased())
                        .font(T.legend)
                        .foregroundStyle(P.inkSecondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)
        }
    }

    private var previewMonitor: some View {
        let hdmiActive = engine.selectedOutputScreenIndex != nil
        let autopilotOn = engine.preset.autopilot.enabled
        return Group {
            if engine.isPreviewPoppedOut {
                // The preview is in the floating window; offer to bring it back.
                VStack(spacing: S.s) {
                    Text("preview popped out")
                        .font(T.displaySmall)
                        .foregroundStyle(P.displayDim)
                    Button("dock") { engine.dockPreview() }
                        .buttonStyle(KeyButtonStyle(minWidth: 44, compact: true))
                        .help("Bring the preview back into the Control Deck (⌘⇧P)")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MetalPreviewView(renderEngine: engine.renderEngine)
            }
        }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .background(P.display)
            .clipShape(RoundedRectangle(cornerRadius: CRTTheme.Radius.display))
            .padding(S.xs)
            .background(P.display, in: RoundedRectangle(cornerRadius: CRTTheme.Radius.key))
            .overlay(
                RoundedRectangle(cornerRadius: CRTTheme.Radius.key)
                    .strokeBorder(
                        hdmiActive || autopilotOn ? P.orange : P.rule,
                        lineWidth: autopilotOn ? 4 : (hdmiActive ? 1.5 : CRTTheme.Size.hairline)
                    )
            )
            .overlay(alignment: .topLeading) {
                HStack(spacing: S.xs + S.xxs) {
                    LED(isOn: hdmiActive, size: 5)
                    Text(hdmiActive ? "on air" : "preview")
                        .font(T.displaySmall)
                        .foregroundStyle(hdmiActive ? P.displayText : P.displayDim)
                    if autopilotOn {
                        Text("· auto")
                            .font(T.displaySmall)
                            .foregroundStyle(P.orange)
                    }
                }
                .padding(.horizontal, S.s)
                .padding(.vertical, S.xs + S.xxs)
            }
            .overlay(alignment: .topTrailing) {
                TelemetryReadout(monitor: engine.monitor)
                    .padding(.horizontal, S.s)
                    .padding(.vertical, S.xs + S.xxs)
            }
            .overlay(alignment: .bottomTrailing) {
                if !engine.isPreviewPoppedOut {
                    Button("pop out") { engine.popOutPreview() }
                        .buttonStyle(KeyButtonStyle(minWidth: 44, compact: true))
                        .help("Show the preview in a floating window that stays on top of fullscreen apps (⌘⇧P)")
                        .padding(S.s)
                }
            }
    }

    // MARK: - 02 pads

    private var padsPanel: some View {
        FaceplatePanel(index: "02", title: "pads · ep-133 k.o. ii", accessory: {
            HStack(spacing: S.s) {
                MIDIDeviceLabel(monitor: engine.monitor)
                if engine.activeGroup == .c {
                    SettingsLink { Text("assign") }
                        .buttonStyle(KeyButtonStyle(compact: true))
                }
                Button(showMIDIMonitor ? "hide log" : "midi log") { showMIDIMonitor.toggle() }
                    .buttonStyle(KeyButtonStyle(isLit: showMIDIMonitor, compact: true))
            }
        }) {
            groupSelector

            if let learnLabel = engine.midiLearnTargetLabel {
                HStack(spacing: S.s) {
                    RoundedRectangle(cornerRadius: CRTTheme.Radius.led)
                        .fill(P.onOrange)
                        .frame(width: CRTTheme.Size.led, height: CRTTheme.Size.led)
                    Text("midi learn armed · hit a pad or knob to bind → \(learnLabel.lowercased())")
                        .font(T.body)
                        .foregroundStyle(P.onOrange)
                        .lineLimit(1)
                    Spacer()
                    Button("cancel") { engine.cancelMIDILearn() }
                        .buttonStyle(KeyButtonStyle())
                }
                .padding(.horizontal, S.s)
                .padding(.vertical, S.xs + S.xxs)
                .background(P.orange, in: RoundedRectangle(cornerRadius: CRTTheme.Radius.key))
            }

            // 3x4 K.O. II physical pad order: [7,8,9 / 4,5,6 / 1,2,3 / .,0,ENT]
            let gridOrder: [(padIndex: Int, keyCap: String)] = [
                (6, "7"), (7, "8"), (8, "9"),
                (3, "4"), (4, "5"), (5, "6"),
                (0, "1"), (1, "2"), (2, "3"),
                (9, "."), (10, "0"), (11, "ent")
            ]

            // Rows stretch to fill the panel height (each key capped by PadKey's max height).
            VStack(spacing: S.s) {
                ForEach(0..<4, id: \.self) { row in
                    HStack(spacing: S.s) {
                        ForEach(gridOrder[(row * 3)..<(row * 3 + 3)], id: \.padIndex) { item in
                            padTile(padIndex: item.padIndex, keyCap: item.keyCap)
                        }
                    }
                }
            }
            .frame(maxHeight: showMIDIMonitor ? nil : .infinity, alignment: .top)

            if showMIDIMonitor {
                DisplayWindow {
                    VStack(alignment: .leading, spacing: S.xs) {
                        Text("coremidi in")
                            .font(T.displaySmall)
                            .foregroundStyle(P.displayDim)
                        MIDILogList(monitor: engine.monitor)
                            .frame(height: 85)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// Group A / B / C / D keys, matching the K.O. II's group strip.
    private var groupSelector: some View {
        HStack(spacing: S.s) {
            ForEach(KO2Group.allCases, id: \.self) { group in
                let isActive = engine.activeGroup == group
                Button {
                    engine.activeGroup = group
                } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: S.s) {
                            Text(group.rawValue.lowercased())
                                .font(T.keycap)
                            Text(Self.groupLegend(group))
                                .font(T.legend)
                                .foregroundStyle(isActive ? P.onOrange : P.inkSecondary)
                                .fixedSize()
                            Spacer(minLength: 0)
                        }
                        HStack {
                            Text(group.rawValue.lowercased())
                                .font(T.keycap)
                            Spacer(minLength: 0)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(KeyButtonStyle(isLit: isActive))
            }
        }
    }

    @ViewBuilder
    private func padTile(padIndex: Int, keyCap: String) -> some View {
        switch engine.activeGroup {
        case .a:
            let slot = engine.preset.clipSlots.first(where: { $0.padIndex == padIndex })
            PadKey(
                keyCap: keyCap,
                title: slot?.displayName.lowercased() ?? "empty",
                subtitle: slot.map { $0.isCamera ? "live camera" : "\(Int($0.nativeBPM ?? 128)) bpm" } ?? "click to load",
                thumbnailPath: slot?.thumbnailPath,
                isEmpty: slot == nil,
                state: engine.activeClipPad == padIndex ? .lit : (engine.queuedClipPad == padIndex ? .queued : .idle)
            )
            .onTapGesture {
                if slot != nil {
                    engine.triggerClipPad(padIndex)
                } else {
                    engine.importVideo(forGroup: .a, padIndex: padIndex)
                }
            }
            .contextMenu {
                Button("load / replace clip…") { engine.importVideo(forGroup: .a, padIndex: padIndex) }
                cameraMenu(group: .a, padIndex: padIndex)
                if let slot, slot.isCamera { cameraFramingMenu(slot.framing) { engine.setCameraFraming($0, group: .a, padIndex: padIndex) } }
                Button("midi learn pad") { engine.armMIDILearn(for: .triggerClipPad(padIndex), mode: .latch, label: "Clip Pad \(keyCap)") }
            }

        case .b:
            let slot = engine.preset.overlaySlots.first(where: { $0.padIndex == padIndex })
            PadKey(
                keyCap: keyCap,
                title: slot?.displayName.lowercased() ?? "empty",
                subtitle: slot.map { $0.isCamera ? "live camera" : "prores 4444" } ?? "click to load alpha",
                thumbnailPath: slot?.thumbnailPath,
                isEmpty: slot == nil,
                state: engine.activeOverlayPad == padIndex ? .lit : .idle
            )
            .onTapGesture {
                if slot != nil {
                    engine.toggleOverlayPad(padIndex)
                } else {
                    engine.importVideo(forGroup: .b, padIndex: padIndex)
                }
            }
            .contextMenu {
                Button("load / replace overlay…") { engine.importVideo(forGroup: .b, padIndex: padIndex) }
                cameraMenu(group: .b, padIndex: padIndex)
                if let slot, slot.isCamera { cameraFramingMenu(slot.framing) { engine.setCameraFraming($0, group: .b, padIndex: padIndex) } }
                Button("midi learn pad") { engine.armMIDILearn(for: .toggleOverlayPad(padIndex), mode: .toggle, label: "Overlay Pad \(keyCap)") }
            }

        case .c:
            let fx = engine.preset.punchInFX(forPad: padIndex)
            PadKey(
                keyCap: keyCap,
                title: fx.shortLabel.lowercased(),
                subtitle: "hold",
                thumbnailPath: nil,
                isEmpty: false,
                state: engine.activePunchIns[fx] != nil ? .lit : .idle,
                pressure: engine.activePunchIns[fx]
            )
            // Hold to play. On a Force Touch trackpad, pressing harder raises the strength live,
            // like the K.O. II's aftertouch; a light click starts at ~0.3.
            .overlay(
                PressurePadSurface(
                    onPress: { strength in engine.setPunchInFX(fx, active: true, velocity: strength) },
                    onPressure: { strength in engine.setPunchInFX(fx, active: true, velocity: strength) },
                    onRelease: { engine.setPunchInFX(fx, active: false) }
                )
            )
            .contextMenu {
                Menu("assign effect") {
                    ForEach(PunchInFXKind.allCases, id: \.self) { option in
                        Button {
                            engine.assignPunchIn(option, toPad: padIndex)
                        } label: {
                            if option == fx {
                                Label(option.title.lowercased(), systemImage: "checkmark")
                            } else {
                                Text(option.title.lowercased())
                            }
                        }
                    }
                }
                Button("midi learn pad \(keyCap)") {
                    engine.armMIDILearn(for: .punchInPad(padIndex), mode: .momentary, label: "Punch Pad \(keyCap)")
                }
            }

        case .d:
            switch ShowPreset.groupDActionPads[padIndex] {
            case .toggleAutopilot: autopilotPad(keyCap: keyCap)
            case .cleanOutput: cleanPad(keyCap: keyCap)
            default: scenePad(keyCap: keyCap, padIndex: padIndex)
            }
        }
    }

    /// "use camera ›" in a clip or overlay pad's menu: one entry per connected camera.
    @ViewBuilder
    private func cameraMenu(group: KO2Group, padIndex: Int) -> some View {
        Menu("use camera") {
            if engine.cameras.isEmpty {
                Text("no camera connected")
            }
            ForEach(engine.cameras) { camera in
                Button(camera.name.lowercased()) {
                    engine.assignCamera(camera, toGroup: group, padIndex: padIndex)
                }
            }
        }
    }

    /// "mirror" and "zoom ›" for a pad that holds a camera.
    @ViewBuilder
    private func cameraFramingMenu(_ framing: CameraFraming, set: @escaping (CameraFraming) -> Void) -> some View {
        Button {
            set(CameraFraming(mirrored: !framing.mirrored, zoom: framing.zoom))
        } label: {
            if framing.mirrored {
                Label("mirror camera", systemImage: "checkmark")
            } else {
                Text("mirror camera")
            }
        }
        Menu("camera zoom") {
            ForEach(CameraFraming.zoomSteps, id: \.self) { zoom in
                Button {
                    set(CameraFraming(mirrored: framing.mirrored, zoom: zoom))
                } label: {
                    if zoom == framing.zoom {
                        Label(Self.zoomTitle(zoom), systemImage: "checkmark")
                    } else {
                        Text(Self.zoomTitle(zoom))
                    }
                }
            }
        }
    }

    /// "1×", "1.25×"
    static func zoomTitle(_ zoom: Float) -> String {
        "\(zoom.formatted(.number.precision(.fractionLength(0...2))))×"
    }

    /// Under the source generator menu while it is "camera": which camera, mirror and zoom.
    @ViewBuilder
    private var sourceCameraRows: some View {
        let slot = engine.preset.sourceCamera
        let current = slot.flatMap { s in s.cameraDeviceID.map { CameraDevice(id: $0, name: s.displayName) } }
        let framing = slot?.framing ?? CameraFraming()
        // The chosen camera stays in the list while it's unplugged.
        let devices = engine.cameras + (current.map { c in engine.cameras.contains { $0.id == c.id } ? [] : [c] } ?? [])
        if let current {
            labeledMenu("camera",
                        items: devices,
                        selection: devices.first { $0.id == current.id } ?? current,
                        title: { $0.name.lowercased() },
                        set: { engine.setSourceCamera($0) })
            labeledMenu("mirror",
                        items: [false, true],
                        selection: framing.mirrored,
                        title: { $0 ? "on" : "off" },
                        set: { engine.setSourceCameraFraming(CameraFraming(mirrored: $0, zoom: framing.zoom)) })
            labeledMenu("zoom",
                        items: CameraFraming.zoomSteps,
                        selection: framing.zoom,
                        title: { Self.zoomTitle($0) },
                        set: { engine.setSourceCameraFraming(CameraFraming(mirrored: framing.mirrored, zoom: $0)) })
        }
    }

    /// Group D "0" on the K.O. II: clean, flashes when it fires.
    private func cleanPad(keyCap: String) -> some View {
        PadKey(
            keyCap: keyCap,
            title: "clean",
            subtitle: "drop all fx",
            thumbnailPath: nil,
            isEmpty: false,
            state: engine.isCleanFlashing ? .lit : .idle
        )
        .onTapGesture { engine.cleanOutput() }
    }

    /// Group D "." on the K.O. II: autopilot on/off, lit while on.
    private func autopilotPad(keyCap: String) -> some View {
        let settings = engine.preset.autopilot
        return PadKey(
            keyCap: keyCap,
            title: "autopilot",
            subtitle: settings.enabled ? "on · \(settings.amount.rawValue)" : "off",
            thumbnailPath: nil,
            isEmpty: false,
            state: settings.enabled ? .lit : .idle
        )
        .onTapGesture { engine.toggleAutopilot() }
        .contextMenu { autopilotMenu }
    }

    @ViewBuilder
    private func scenePad(keyCap: String, padIndex: Int) -> some View {
        let scene = engine.preset.scenes.first(where: { $0.padIndex == padIndex })
        PadKey(
            keyCap: keyCap,
            title: scene?.name.lowercased() ?? "scene \(keyCap)",
            subtitle: scene?.summary() ?? "click to save",
            thumbnailPath: nil,
            isEmpty: scene == nil,
            state: scene != nil && engine.activeScenePad == padIndex ? .lit : .idle
        )
        .onTapGesture {
            if scene != nil {
                engine.recallScene(padIndex)
            } else {
                engine.captureCurrentScene(toPad: padIndex)
            }
        }
        .help(scene == nil
              ? "Click to save the current look here: clip, overlay, generator, FX and audio modulation."
              : "Click to recall. Right-click to update it with the current look, clear it, or set the scene transition.")
        .contextMenu {
            Button(scene == nil ? "save current look here" : "update with current look") {
                engine.captureCurrentScene(toPad: padIndex)
            }
            if scene != nil {
                Button("clear scene") { engine.clearScene(padIndex) }
            }
            Menu("scene transition") {
                ForEach(SceneGlide.allCases, id: \.self) { glide in
                    Button {
                        engine.setSceneGlide(glide)
                    } label: {
                        if glide == engine.preset.sceneGlide {
                            Label(glide.title, systemImage: "checkmark")
                        } else {
                            Text(glide.title)
                        }
                    }
                }
            }
            Button("midi learn pad") { engine.armMIDILearn(for: .recallScene(padIndex), mode: .latch, label: "Scene \(keyCap)") }
        }
    }


    // MARK: - Autopilot

    /// Plays the punch-ins by itself; lit while on. Right-click: amount and MIDI Learn.
    private var autopilotKey: some View {
        let settings = engine.preset.autopilot
        return Button(settings.enabled ? "auto \(settings.amount.rawValue)" : "autopilot") {
            engine.toggleAutopilot()
        }
        .buttonStyle(KeyButtonStyle(isLit: settings.enabled, minWidth: 92))
        .fixedSize()
        .help("Autopilot: plays punch-in FX to the music, changes clips every phrase and recalls scenes on drops. Right-click to choose what it plays, the amount and MIDI Learn. K.O. II: group D \".\"")
        .contextMenu { autopilotMenu }
    }

    private func autopilotBinding(_ key: WritableKeyPath<AutopilotSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { engine.preset.autopilot[keyPath: key] },
            set: { on in engine.commitPresetEdit { $0.autopilot[keyPath: key] = on } }
        )
    }

    /// Drops every FX back to a clean picture; flashes when it fires.
    private var cleanKey: some View {
        Button("clean") { engine.cleanOutput() }
            .buttonStyle(KeyButtonStyle(isLit: engine.isCleanFlashing, minWidth: 56))
            .fixedSize()
            .help("Clean: drop all punch-ins, the overlay and the glitch generator, and go back to calm settings. The clip keeps playing; autopilot pauses for four bars. K.O. II: group D \"0\"")
            .contextMenu {
                Button("midi learn clean") {
                    engine.armMIDILearn(for: .cleanOutput, mode: .toggle, label: "Clean")
                }
            }
    }

    /// Records the output picture and the set audio to ~/Movies/CRT; lit with the elapsed time
    /// while recording.
    private var recordKey: some View {
        Button {
            engine.toggleRecording()
        } label: {
            if let startedAt = engine.recording?.startedAt {
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    Text("rec " + Self.elapsed(since: startedAt, now: context.date))
                        .monospacedDigit()
                }
            } else {
                Text("rec")
            }
        }
        .buttonStyle(KeyButtonStyle(isLit: engine.recording != nil, minWidth: 56))
        .fixedSize()
        .help("Record: the output picture and the set audio to a movie in ~/Movies/CRT. Click again to stop. Right-click to open the folder or MIDI Learn.")
        .contextMenu {
            Button("show recordings in finder") {
                let folder = PerformanceEngineController.recordingsFolder
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(folder)
            }
            Button("midi learn record") {
                engine.armMIDILearn(for: .toggleRecording, mode: .toggle, label: "Record")
            }
        }
    }

    /// "4:07" or "1:02:33".
    static func elapsed(since start: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(start)))
        let (h, m, sec) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// Set switcher: ‹ › step through the set list, the menu picks a set. A chosen set is armed
    /// (lit, "→ name") until it goes live on the next bar; choosing it again switches at once.
    private var setKeys: some View {
        let pending = engine.pendingSetPath
        let current = engine.currentSetPath
        let value = pending.map { "→ " + Self.shortSetName($0) }
            ?? current.map(Self.shortSetName) ?? "no set"
        return HStack(spacing: S.xxs) {
            Button("‹") { engine.switchSet(by: -1) }
                .buttonStyle(KeyButtonStyle(minWidth: 22, compact: true))
                .help("Previous set, on the next bar (⌘[)")
                .contextMenu {
                    Button("midi learn previous set") {
                        engine.armMIDILearn(for: .previousSet, mode: .toggle, label: "Previous Set")
                    }
                }
            Menu {
                ForEach(Array(engine.setList.paths.enumerated()), id: \.element) { index, path in
                    Button {
                        engine.switchToSet(path)
                    } label: {
                        let name = (index < 9 ? "\(index + 1)  " : "") + SetList.displayName(of: path)
                        if path == pending {
                            Label(name + "  (next bar)", systemImage: "arrow.right")
                        } else if path == current {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }
                if !engine.setList.paths.isEmpty { Divider() }
                Button("add sets…") { engine.addSetsPanel() }
                if let current {
                    Button("remove \"\(SetList.displayName(of: current))\" from list") { engine.removeSet(current) }
                }
                Divider()
                Button("save set as…") { engine.savePresetPanel() }
                Button("load set…") { engine.loadPresetPanel() }
            } label: {
                HStack(spacing: S.xs) {
                    Text("set").foregroundStyle(pending != nil ? P.onOrange.opacity(0.7) : P.inkTertiary)
                    Text(value)
                    Image(systemName: "chevron.down").font(T.chevron)
                }
            }
            .menuStyle(.button)
            .buttonStyle(KeyButtonStyle(isLit: pending != nil, compact: true))
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Switch sets on the next bar: the look glides over a bar and the decks crossfade to the set's first scene. MIDI mappings, dimmer and knobs stay as they are. ⌘1…⌘9 pick a set.")
            Button("›") { engine.switchSet(by: 1) }
                .buttonStyle(KeyButtonStyle(minWidth: 22, compact: true))
                .help("Next set, on the next bar (⌘])")
                .contextMenu {
                    Button("midi learn next set") {
                        engine.armMIDILearn(for: .nextSet, mode: .toggle, label: "Next Set")
                    }
                }
        }
        .fixedSize()
    }

    /// A set's name cut to fit the top bar (the menu shows it in full).
    static func shortSetName(_ path: String) -> String {
        let name = SetList.displayName(of: path)
        return name.count > 18 ? String(name.prefix(17)) + "…" : name
    }

    @ViewBuilder
    private var autopilotMenu: some View {
        Toggle("punch-ins", isOn: autopilotBinding(\.punchIns))
        Toggle("clips (group A)", isOn: autopilotBinding(\.clips))
        Toggle("scenes on drops (group D)", isOn: autopilotBinding(\.scenes))
        Menu("clips every") {
            ForEach(AutopilotSettings.clipPhraseChoices, id: \.self) { bars in
                Button {
                    engine.commitPresetEdit { $0.autopilot.clipEveryBars = bars }
                } label: {
                    if bars == engine.preset.autopilot.clipEveryBars {
                        Label("\(bars) bars", systemImage: "checkmark")
                    } else {
                        Text("\(bars) bars")
                    }
                }
            }
        }
        Divider()
        Menu("amount") {
            ForEach(AutopilotAmount.allCases, id: \.self) { amount in
                Button {
                    engine.setAutopilotAmount(amount)
                } label: {
                    if amount == engine.preset.autopilot.amount {
                        Label("\(amount.rawValue) · \(amount.summary)", systemImage: "checkmark")
                    } else {
                        Text("\(amount.rawValue) · \(amount.summary)")
                    }
                }
            }
        }
        Button("choose effects… (settings)") {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
        Button("midi learn autopilot") {
            engine.armMIDILearn(for: .toggleAutopilot, mode: .toggle, label: "Autopilot")
        }
    }

    // MARK: - 03 fx

    private var fxPanel: some View {
        FaceplatePanel(index: "03", title: "fx", accessory: {
            Toggle("auto", isOn: Binding(
                get: { engine.preset.shaderParams.autoEnergyReactivity },
                set: { on in engine.commitPresetEdit { $0.shaderParams.autoEnergyReactivity = on } }
            ))
            .toggleStyle(LEDToggleStyle())
            .fixedSize()
        }) {
            ScrollView {
                VStack(alignment: .leading, spacing: S.s) {
                    LegendRule(title: "master shader")
                    fader("crt analog", \.shaderParams.crtIntensity, range: 0...1)
                    fader("curvature", \.shaderParams.curvature, range: 0...0.45)
                    fader("phosphor bloom", \.shaderParams.bloomAmount, range: 0...1.5)
                    fader("feedback trails", \.shaderParams.feedbackDecay, range: 0...0.95)
                    fader("liquid warp", \.shaderParams.liquidWarp, range: 0...1)
                    fader("vhs glitch", \.shaderParams.glitchAmount, range: 0...1)
                    fader("rgb split", \.shaderParams.chromaticAberration, range: 0...0.05)

                    LegendRule(title: "audio modulation")
                        .padding(.top, S.s)
                    ForEach(Array(engine.preset.modulationRoutes.enumerated()), id: \.element.id) { idx, route in
                        HStack(spacing: S.s) {
                            Toggle(isOn: Binding(
                                get: { route.enabled },
                                set: { on in engine.commitPresetEdit { $0.modulationRoutes[idx].enabled = on } }
                            )) {
                                Text("\(route.source.rawValue.spacedLowercase) → \(route.target.rawValue.spacedLowercase)")
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .toggleStyle(LEDToggleStyle())
                            Spacer(minLength: S.xs)
                            Fader(
                                value: route.amount,
                                range: -1...1,
                                showsValue: false,
                                onPreview: { v in engine.previewPresetEdit { $0.modulationRoutes[idx].amount = v } },
                                onCommit: { v in engine.commitPresetEdit { $0.modulationRoutes[idx].amount = v } }
                            )
                            .frame(width: 84)
                        }
                    }
                }
                .padding(.trailing, S.xs)
            }
            .scrollIndicators(.never)
        }
    }

    // MARK: - Helpers

    /// Short key legends for the group strip, so all four fit at the minimum window width.
    private static func groupLegend(_ group: KO2Group) -> String {
        switch group {
        case .a: return "clips"
        case .b: return "layers"
        case .c: return "punch"
        case .d: return "scenes"
        }
    }

    /// A fader bound to a preset value. Drags stay local to the fader (see `Fader`).
    private func fader(_ legend: String, _ keyPath: WritableKeyPath<ShowPreset, Float>, range: ClosedRange<Float>) -> some View {
        Fader(
            legend: legend,
            value: engine.preset[keyPath: keyPath],
            range: range,
            onPreview: { v in engine.previewPresetEdit { $0[keyPath: keyPath] = v } },
            onCommit: { v in engine.commitPresetEdit { $0[keyPath: keyPath] = v } }
        )
    }

    /// The plasma palette's two accent colors, with a reset to the original orange / cyan.
    private var sourceColorsRow: some View {
        HStack(spacing: S.s) {
            Text("colors")
                .font(T.legend)
                .foregroundStyle(P.inkSecondary)
                .frame(width: 104, alignment: .leading)
            ColorPicker("color a", selection: sourceColorBinding(\.shaderParams.sourceColorA), supportsOpacity: false)
                .labelsHidden()
            ColorPicker("color b", selection: sourceColorBinding(\.shaderParams.sourceColorB), supportsOpacity: false)
                .labelsHidden()
            Button("reset") {
                engine.commitPresetEdit {
                    $0.shaderParams.sourceColorA = .plasmaOrange
                    $0.shaderParams.sourceColorB = .plasmaCyan
                }
            }
            .buttonStyle(.plain)
            .font(T.legend)
            .foregroundStyle(P.inkSecondary)
            Spacer(minLength: 0)
        }
    }

    private func sourceColorBinding(_ keyPath: WritableKeyPath<ShowPreset, PaletteColor>) -> Binding<Color> {
        Binding(
            get: {
                let c = engine.preset[keyPath: keyPath]
                return Color(.sRGB, red: Double(c.r), green: Double(c.g), blue: Double(c.b))
            },
            set: { color in
                guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return }
                let picked = PaletteColor(r: Float(ns.redComponent), g: Float(ns.greenComponent), b: Float(ns.blueComponent))
                engine.commitPresetEdit { $0[keyPath: keyPath] = picked }
            }
        )
    }

    private func labeledMenu<Item: Hashable>(
        _ legend: String,
        items: [Item],
        selection: Item,
        title: @escaping (Item) -> String,
        set: @escaping (Item) -> Void
    ) -> some View {
        HStack(spacing: S.s) {
            Text(legend)
                .font(T.legend)
                .foregroundStyle(P.inkSecondary)
                .frame(width: 104, alignment: .leading)
            KeyMenu(legend: nil, items: items, selection: selection, title: title, onSelect: set, minWidth: 180)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Pad key

/// One K.O. II pad as a hardware key: keycap number top-left, title and subtitle bottom-left.
/// Lit = filled orange (playing / held), queued = orange outline (fires on the next grid step).
private struct PadKey: View {
    enum State { case idle, queued, lit }

    let keyCap: String
    let title: String
    let subtitle: String
    let thumbnailPath: String?
    let isEmpty: Bool
    let state: State
    /// Pad pressure 0...1 while held (punch-ins); drawn as a meter along the bottom edge.
    var pressure: Float? = nil

    private typealias P = CRTTheme.Palette
    private typealias T = CRTTheme.Typography

    var body: some View {
        let lit = state == .lit
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: CRTTheme.Radius.key)
                .fill(lit ? P.orange : (state == .queued ? P.orangeWash : P.key))

            if !lit, let path = thumbnailPath, let image = ThumbnailCache.shared.image(atPath: path) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .saturation(0)
                    .opacity(0.28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: CRTTheme.Radius.key))
            }

            VStack(alignment: .leading, spacing: CRTTheme.Space.xxs) {
                HStack(alignment: .top) {
                    padNumber
                        .foregroundStyle(lit ? P.onOrange : P.ink)
                    Spacer()
                    if state == .queued {
                        Text("next")
                            .font(T.legend)
                            .foregroundStyle(P.orange)
                    }
                }
                Spacer(minLength: 0)
                Text(title)
                    .font(T.body)
                    .foregroundStyle(lit ? P.onOrange : (isEmpty ? P.inkTertiary : P.ink))
                    .lineLimit(1)
                Text(subtitle)
                    .font(T.legend)
                    .foregroundStyle(lit ? P.onOrange.opacity(0.7) : P.inkTertiary)
                    .lineLimit(1)
            }
            .padding(CRTTheme.Space.s)
        }
        .overlay(alignment: .bottomLeading) {
            if let pressure, lit {
                GeometryReader { geo in
                    Rectangle()
                        .fill(P.onOrange.opacity(0.55))
                        .frame(width: geo.size.width * CGFloat(min(max(pressure, 0), 1)), height: 3)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .padding(.horizontal, CRTTheme.Space.s)
                .padding(.bottom, CRTTheme.Space.xs)
                .accessibilityLabel("pressure \(Int(pressure * 100)) percent")
            }
        }
        .frame(maxWidth: .infinity, minHeight: CRTTheme.Size.padHeight, maxHeight: CRTTheme.Size.padMaxHeight)
        .overlay(
            RoundedRectangle(cornerRadius: CRTTheme.Radius.key)
                .strokeBorder(
                    state == .queued ? P.orange : (lit ? Color.clear : P.ruleStrong.opacity(0.6)),
                    style: StrokeStyle(lineWidth: state == .queued ? 1.5 : CRTTheme.Size.hairline, dash: state == .queued ? [4, 3] : [])
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: CRTTheme.Radius.key))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// The key number in Doto. Doto's period is a five-dot cross, so the "." key gets a single
    /// dot sitting on the baseline instead.
    @ViewBuilder
    private var padNumber: some View {
        DotMatrixKeycap(keyCap: keyCap)
    }
}

// MARK: - Live Readout Leaf Views
//
// Each observes only `LiveMonitorModel`, so 30 Hz meter updates re-evaluate these few views
// instead of the entire Control Deck.

private struct BeatReadout: View {
    @ObservedObject var monitor: LiveMonitorModel
    /// Clicking the beat lights makes the beat playing now beat 1 of the bar.
    var onSetDownbeat: () -> Void = {}

    var body: some View {
        HStack(alignment: .center, spacing: CRTTheme.Space.m) {
            HStack(alignment: .lastTextBaseline, spacing: CRTTheme.Space.s) {
                DotMatrixNumber(text: String(format: "%05.1f", monitor.bpm))
                Text("bpm")
                    .font(CRTTheme.Typography.displaySmall)
                    .foregroundStyle(CRTTheme.Palette.displayDim)
            }
            VStack(alignment: .leading, spacing: CRTTheme.Space.xs) {
                HStack(spacing: CRTTheme.Space.xs) {
                    ForEach(0..<4, id: \.self) { beatIdx in
                        LED(isOn: monitor.beatInBar == beatIdx, size: 7)
                    }
                }
                // A generous click target around the small lights.
                .padding(CRTTheme.Space.xs)
                .contentShape(Rectangle())
                .onTapGesture { onSetDownbeat() }
                .padding(-CRTTheme.Space.xs)
                .help("Click on the \"one\" of the music to make it beat 1. CRT keeps your choice for 8 s, then goes on detecting beat 1 by itself.")
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("set beat 1")
                ClockSyncStatus(source: monitor.clockSource, peers: monitor.clockPeers, syncState: monitor.clockSyncState)
            }
        }
    }
}

/// Whether the beat grid is locked to something real: `audio` when following the music,
/// `link 2` for Link with two peers; otherwise `locking…`, `hold`, `tap` or `int clock`.
private struct ClockSyncStatus: View {
    let source: ClockSourceKind
    let peers: Int
    let syncState: ClockSyncState

    private var isSynced: Bool {
        switch source {
        case .audioTap: return syncState == .locked
        case .abletonLink, .proDJLink: return peers > 0
        }
    }

    private var label: String {
        switch source {
        case .audioTap:
            switch syncState {
            case .locked: return "audio"
            case .locking: return "locking…"
            case .holding: return "hold"
            case .manual: return "tap"
            }
        case .abletonLink: return peers > 0 ? "link \(peers)" : "int clock"
        case .proDJLink: return peers > 0 ? "cdj" : "int clock"
        }
    }

    var body: some View {
        // Reserve the widest label's width so the transport strip doesn't shift as peers come and go.
        Text("int clock")
            .hidden()
            .overlay(alignment: .leading) {
                Text(label)
                    .foregroundStyle(isSynced ? CRTTheme.Palette.orange : CRTTheme.Palette.displayText)
            }
            .font(CRTTheme.Typography.displaySmall)
            .fixedSize()
            .accessibilityLabel(isSynced ? "synced, \(peers) peers" : "\(label), not synced")
    }
}

/// A decimal number in the Doto display face, with the decimal point drawn as a single dot
/// (Doto's period glyph is a five-dot cross) and a faint glow like a lit dot-matrix display.
private struct DotMatrixNumber: View {
    let text: String

    var body: some View {
        let parts = text.split(separator: ".", maxSplits: 1).map(String.init)
        HStack(alignment: .lastTextBaseline, spacing: CRTTheme.Size.displayDot * 0.6) {
            Text(parts[0])
            if parts.count > 1 {
                Circle()
                    .frame(width: CRTTheme.Size.displayDot, height: CRTTheme.Size.displayDot)
                    .alignmentGuide(.lastTextBaseline) { d in d[.bottom] }
                Text(parts[1])
            }
        }
        .font(CRTTheme.Typography.display)
        .foregroundStyle(CRTTheme.Palette.displayText)
        .shadow(color: CRTTheme.Palette.displayText.opacity(0.35), radius: 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

private struct AudioMeterStrip: View {
    @ObservedObject var monitor: LiveMonitorModel

    var body: some View {
        HStack(spacing: CRTTheme.Space.m) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<monitor.bands.count, id: \.self) { idx in
                    Rectangle()
                        .fill(idx < 2 ? CRTTheme.Palette.orange : CRTTheme.Palette.displayText)
                        .frame(width: 4, height: max(2, CGFloat(monitor.bands[idx]) * 26))
                }
            }
            .frame(height: 28, alignment: .bottom)

            VStack(alignment: .leading, spacing: 0) {
                Text(monitor.section.displayName.lowercased())
                    .font(CRTTheme.Typography.displayMedium)
                    .foregroundStyle(monitor.section == .drop ? CRTTheme.Palette.orange : CRTTheme.Palette.displayText)
                Text(monitor.isSilent ? "no signal" : "section")
                    .font(CRTTheme.Typography.displaySmall)
                    .foregroundStyle(monitor.isSilent ? CRTTheme.Palette.orange : CRTTheme.Palette.displayDim)
            }
            .frame(minWidth: 96, alignment: .leading)
        }
    }
}

private struct TelemetryReadout: View {
    @ObservedObject var monitor: LiveMonitorModel

    var body: some View {
        Text(String(format: "%d fps · %.1f ms", monitor.fps, monitor.gpuFrameTimeMs))
            .font(CRTTheme.Typography.displaySmall)
            .foregroundStyle(CRTTheme.Palette.displayDim)
            .fixedSize()
    }
}

private struct MIDIDeviceLabel: View {
    @ObservedObject var monitor: LiveMonitorModel

    var body: some View {
        let connected = !monitor.connectedMIDIDevices.isEmpty
        HStack(spacing: CRTTheme.Space.xs + CRTTheme.Space.xxs) {
            LED(isOn: connected, size: 5)
            Text(connected ? monitor.connectedMIDIDevices.joined(separator: ", ").lowercased() : "no usb midi")
                .font(CRTTheme.Typography.legend)
                .foregroundStyle(connected ? CRTTheme.Palette.ink : CRTTheme.Palette.inkTertiary)
                .lineLimit(1)
        }
        .fixedSize()
    }
}

private struct MIDILogList: View {
    @ObservedObject var monitor: LiveMonitorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(monitor.recentMIDILog) { ev in
                    Text("[\(ev.sourceName)] \(ev.summaryText)".lowercased())
                        .font(CRTTheme.Typography.displaySmall)
                        .foregroundStyle(CRTTheme.Palette.displayText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private extension String {
    /// "chromaticAberration" → "chromatic aberration"
    var spacedLowercase: String {
        var out = ""
        for ch in self {
            if ch.isUppercase, !out.isEmpty, out.last != " " { out.append(" ") }
            out.append(contentsOf: ch.lowercased())
        }
        return out
    }
}
