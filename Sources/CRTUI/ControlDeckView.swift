import AppKit
import CRTAudio
import CRTClock
import CRTCore
import CRTMIDI
import CRTRender
import SwiftUI

/// SwiftUI wrapper embedding a zero-copy `MetalSurfaceView` preview inside the Control Deck.
public struct MetalPreviewView: NSViewRepresentable {
    public let renderEngine: MetalRenderEngine

    public init(renderEngine: MetalRenderEngine) {
        self.renderEngine = renderEngine
    }

    public func makeNSView(context: Context) -> MetalSurfaceView {
        let view = MetalSurfaceView(device: renderEngine.device, lowLatencyDoubleBuffer: false)
        renderEngine.attachPreviewLayer(view.metalLayer)
        return view
    }

    public func updateNSView(_ nsView: MetalSurfaceView, context: Context) {
        nsView.updateDrawableSize()
    }
}

/// Teenage-Engineering-inspired dark booth Control Deck featuring:
/// - Live BPM, Beat LEDs, 6-Band Audio & Drop State Strip
/// - Zero-Copy Live Metal Output Preview + Morph Controls
/// - EP-133 K.O. II Visual 3x4 Pad Mirror with Live MIDI Learn & Inspector
/// - Master CRT / Glitch / Feedback Sliders & Modulation Matrix
public struct ControlDeckView: View {
    @ObservedObject public var engine: PerformanceEngineController
    @State private var showMIDIMonitor: Bool = false

    private let accentOrange = Color(red: 1.0, green: 0.34, blue: 0.08)
    private let accentCyan = Color(red: 0.12, green: 0.85, blue: 0.96)
    private let panelBG = Color(red: 0.09, green: 0.095, blue: 0.11)
    private let chassisBG = Color(red: 0.05, green: 0.055, blue: 0.065)

    public init(engine: PerformanceEngineController) {
        self.engine = engine
    }

    public var body: some View {
        VStack(spacing: 10) {
            topTransportBar
            HStack(alignment: .top, spacing: 10) {
                leftMonitorAndDeckColumn
                    .frame(minWidth: 370, maxWidth: 430)
                centerKO2PadMirrorColumn
                    .frame(minWidth: 400, maxWidth: .infinity)
                rightShaderAndModulationColumn
                    .frame(minWidth: 310, maxWidth: 350)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(12)
        .background(chassisBG)
        .foregroundColor(.white)
    }

    // MARK: - Top Transport, Audio Reactivity & HDMI Output Bar

    private var topTransportBar: some View {
        HStack(spacing: 14) {
            // Brand + BPM + Beat LEDs
            HStack(spacing: 10) {
                Text("CRT")
                    .font(.system(size: 18, weight: .black, design: .monospaced))
                    .foregroundColor(accentOrange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(4)

                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "%.1f BPM", engine.beatSnapshot.bpm))
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                    HStack(spacing: 4) {
                        ForEach(0..<4, id: \.self) { beatIdx in
                            Circle()
                                .fill(engine.beatSnapshot.beatInBar == beatIdx ? accentOrange : Color.white.opacity(0.18))
                                .frame(width: 7, height: 7)
                        }
                    }
                }

                Button("TAP") { engine.clockManager.tapTempo() }
                    .buttonStyle(.bordered)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))

                Picker("", selection: Binding(
                    get: { engine.clockSourceKind },
                    set: { engine.switchClockSource($0) }
                )) {
                    ForEach(ClockSourceKind.allCases, id: \.self) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 116)

                Picker("Q", selection: Binding(
                    get: { engine.preset.quantizeGrid },
                    set: {
                        engine.preset.quantizeGrid = $0
                        engine.syncPresetToBridge()
                    }
                )) {
                    ForEach(QuantizeGrid.allCases, id: \.self) { grid in
                        Text("Q: \(grid.rawValue)").tag(grid)
                    }
                }
                .labelsHidden()
                .frame(width: 90)
            }

            Divider().frame(height: 28)

            // 6-Band DJ Audio Meter + Drop Section Badge
            HStack(spacing: 10) {
                audioMeterBars

                Text(engine.audioSnapshot.section.displayName)
                    .font(.system(size: 11, weight: .black, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(sectionColor(engine.audioSnapshot.section).opacity(0.25))
                    .foregroundColor(sectionColor(engine.audioSnapshot.section))
                    .cornerRadius(4)

                if engine.audioSnapshot.isSilent {
                    Text("SILENT (Check Audio Permission)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.yellow)
                }

                Button(engine.audioSourceKind == .rekordboxProcessTap ? "AUDIO: TAP" : "AUDIO: LINE-IN") {
                    let next: AudioInputSourceKind = engine.audioSourceKind == .rekordboxProcessTap
                        ? .hardwareInput(deviceName: nil)
                        : .rekordboxProcessTap
                    engine.switchAudioSource(next)
                }
                .buttonStyle(.bordered)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
            }

            Spacer()

            // GPU Telemetry + HDMI Screen Picker + LIVE LOCK
            HStack(spacing: 8) {
                Text(String(format: "%.0f FPS · %.1fms", engine.telemetry.fps, engine.telemetry.gpuFrameTimeMs))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(accentCyan)

                Menu {
                    Button("HDMI Off (Preview Only)") { engine.openHDMIOutput(onScreenIndex: nil) }
                    Divider()
                    ForEach(Array(engine.availableScreens.enumerated()), id: \.offset) { idx, screen in
                        Button("Display \(idx + 1): \(screen.localizedName) (\(Int(screen.frame.width))×\(Int(screen.frame.height)))") {
                            engine.openHDMIOutput(onScreenIndex: idx)
                        }
                    }
                } label: {
                    Label(
                        engine.selectedOutputScreenIndex == nil ? "HDMI OUT" : "HDMI: #\(engine.selectedOutputScreenIndex! + 1)",
                        systemImage: "display"
                    )
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                }
                .frame(width: 112)

                Button(action: { engine.setLiveLocked(!engine.isLiveLocked) }) {
                    Label(engine.isLiveLocked ? "LIVE LOCKED" : "LIVE LOCK", systemImage: engine.isLiveLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                }
                .buttonStyle(.borderedProminent)
                .tint(engine.isLiveLocked ? .red : .gray.opacity(0.4))

                Button("SAVE") { engine.savePresetPanel() }
                    .font(.system(size: 10, design: .monospaced))
                Button("LOAD") { engine.loadPresetPanel() }
                    .font(.system(size: 10, design: .monospaced))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(panelBG)
        .cornerRadius(8)
    }

    private var audioMeterBars: some View {
        let bands: [Float] = [
            engine.audioSnapshot.subBass,
            engine.audioSnapshot.kick,
            engine.audioSnapshot.lowMid,
            engine.audioSnapshot.mid,
            engine.audioSnapshot.high,
            engine.audioSnapshot.air
        ]
        return HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<bands.count, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(idx < 2 ? accentOrange : accentCyan)
                    .frame(width: 5, height: max(3, CGFloat(bands[idx]) * 26))
            }
        }
        .frame(height: 28, alignment: .bottom)
    }

    // MARK: - Left Column: Live Metal Monitor & Deck Morphing

    private var leftMonitorAndDeckColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("MASTER OUTPUT MONITOR")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(.secondary)

            MetalPreviewView(renderEngine: engine.renderEngine)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .background(Color.black)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(engine.selectedOutputScreenIndex != nil ? accentOrange : Color.white.opacity(0.15), lineWidth: 1.5)
                )

            // Deck Morph & Procedural Controls
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("MORPH MODE")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.secondary)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { engine.preset.shaderParams.morphMode },
                        set: {
                            engine.preset.shaderParams.morphMode = $0
                            engine.syncPresetToBridge()
                        }
                    )) {
                        ForEach(MorphTransitionMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }

                HStack {
                    Text("PROCEDURAL")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.secondary)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { engine.preset.shaderParams.proceduralKind },
                        set: {
                            engine.preset.shaderParams.proceduralKind = $0
                            engine.syncPresetToBridge()
                        }
                    )) {
                        ForEach(ProceduralGeneratorKind.allCases, id: \.self) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }

                sliderRow(title: "PROC OPACITY", value: Binding(
                    get: { engine.preset.shaderParams.proceduralOpacity },
                    set: { engine.preset.shaderParams.proceduralOpacity = $0; engine.syncPresetToBridge() }
                ), range: 0...1)

                HStack {
                    Text("OVERLAY BLEND")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.secondary)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { engine.preset.shaderParams.overlayBlendMode },
                        set: {
                            engine.preset.shaderParams.overlayBlendMode = $0
                            engine.syncPresetToBridge()
                        }
                    )) {
                        ForEach(OverlayBlendMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }

                sliderRow(title: "OVL OPACITY", value: Binding(
                    get: { engine.preset.shaderParams.overlayOpacity },
                    set: { engine.preset.shaderParams.overlayOpacity = $0; engine.syncPresetToBridge() }
                ), range: 0...1)

                sliderRow(title: "MASTER DIMMER", value: Binding(
                    get: { engine.preset.shaderParams.masterDimmer },
                    set: { engine.preset.shaderParams.masterDimmer = $0; engine.syncPresetToBridge() }
                ), range: 0...1)
            }
            .padding(10)
            .background(Color.white.opacity(0.04))
            .cornerRadius(6)

            if let msg = engine.importStatusMessage {
                Text(msg)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(accentCyan)
                    .lineLimit(2)
            }

            Spacer()
        }
        .padding(10)
        .background(panelBG)
        .cornerRadius(8)
    }

    // MARK: - Center Column: Teenage Engineering EP-133 K.O. II Visual 3x4 Pad Mirror

    private var centerKO2PadMirrorColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("EP-133 K.O. II PAD MIRROR")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
                Text(engine.connectedMIDIDevices.isEmpty ? "NO USB MIDI" : engine.connectedMIDIDevices.joined(separator: ", "))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(engine.connectedMIDIDevices.isEmpty ? .gray : .green)
                Button(showMIDIMonitor ? "HIDE MIDI LOG" : "MIDI MONITOR") {
                    showMIDIMonitor.toggle()
                }
                .font(.system(size: 10, design: .monospaced))
            }

            // Group A / B / C / D Selector Buttons (Matches K.O. II left-side Group strip)
            HStack(spacing: 6) {
                ForEach(KO2Group.allCases, id: \.self) { group in
                    Button(action: { engine.activeGroup = group }) {
                        HStack(spacing: 4) {
                            Text(group.rawValue)
                                .font(.system(size: 13, weight: .black, design: .monospaced))
                            Text(group.defaultRoleTitle)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(engine.activeGroup == group ? accentOrange : Color.white.opacity(0.07))
                        .foregroundColor(.white)
                        .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let learnLabel = engine.midiLearnTargetLabel {
                HStack {
                    Text("MIDI LEARN ARMED: Hit any K.O. II pad/knob to bind → \(learnLabel)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.black)
                    Spacer()
                    Button("CANCEL") { engine.cancelMIDILearn() }
                }
                .padding(8)
                .background(Color.yellow)
                .cornerRadius(5)
            }

            // 3x4 K.O. II Physical Pad Grid Order: [7,8,9 / 4,5,6 / 1,2,3 / .,0,ENT]
            let gridOrder: [(padIndex: Int, keyCap: String)] = [
                (6, "7"), (7, "8"), (8, "9"),
                (3, "4"), (4, "5"), (5, "6"),
                (0, "1"), (1, "2"), (2, "3"),
                (9, "."), (10, "0"), (11, "ENT")
            ]

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(gridOrder, id: \.padIndex) { item in
                    ko2PadTile(padIndex: item.padIndex, keyCap: item.keyCap)
                }
            }

            if showMIDIMonitor {
                VStack(alignment: .leading, spacing: 3) {
                    Text("LIVE COREMIDI INSPECTOR")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(accentCyan)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(engine.recentMIDILog) { ev in
                                Text("[\(ev.sourceName)] \(ev.summaryText)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.85))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 85)
                }
                .padding(8)
                .background(Color.black.opacity(0.6))
                .cornerRadius(6)
            }

            Spacer()
        }
        .padding(10)
        .background(panelBG)
        .cornerRadius(8)
    }

    @ViewBuilder
    private func ko2PadTile(padIndex: Int, keyCap: String) -> some View {
        switch engine.activeGroup {
        case .a:
            let slot = engine.preset.clipSlots.first(where: { $0.padIndex == padIndex })
            let isActive = engine.activeClipPad == padIndex
            let isQueued = engine.queuedClipPad == padIndex
            padCard(
                keyCap: keyCap,
                title: slot?.displayName ?? "Empty Clip",
                subtitle: slot != nil ? "\(Int(slot!.nativeBPM ?? 128)) BPM" : "Right-click / +",
                thumbnailPath: slot?.thumbnailPath,
                isActive: isActive,
                isQueued: isQueued,
                onTap: {
                    if slot != nil {
                        engine.triggerClipPad(padIndex)
                    } else {
                        engine.importVideo(forGroup: .a, padIndex: padIndex)
                    }
                },
                onSecondaryImport: { engine.importVideo(forGroup: .a, padIndex: padIndex) },
                onMIDILearn: { engine.armMIDILearn(for: .triggerClipPad(padIndex), mode: .latch, label: "Clip Pad \(keyCap)") }
            )

        case .b:
            let slot = engine.preset.overlaySlots.first(where: { $0.padIndex == padIndex })
            let isActive = engine.activeOverlayPad == padIndex
            padCard(
                keyCap: keyCap,
                title: slot?.displayName ?? "Empty Overlay",
                subtitle: slot != nil ? "ProRes 4444" : "Import Alpha",
                thumbnailPath: slot?.thumbnailPath,
                isActive: isActive,
                isQueued: false,
                onTap: {
                    if slot != nil {
                        engine.toggleOverlayPad(padIndex)
                    } else {
                        engine.importVideo(forGroup: .b, padIndex: padIndex)
                    }
                },
                onSecondaryImport: { engine.importVideo(forGroup: .b, padIndex: padIndex) },
                onMIDILearn: { engine.armMIDILearn(for: .toggleOverlayPad(padIndex), mode: .toggle, label: "Overlay Pad \(keyCap)") }
            )

        case .c:
            let fx = PunchInFXKind(rawValue: padIndex) ?? .crtOverdrive
            let isHeld = engine.activePunchIns[fx] != nil
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(keyCap)
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .foregroundColor(isHeld ? .black : accentOrange)
                    Spacer()
                    Text("HOLD")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(isHeld ? .black.opacity(0.7) : .secondary)
                }
                Spacer()
                Text(fx.shortLabel)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(isHeld ? .black : .white)
            }
            .padding(8)
            .frame(height: 76)
            .background(isHeld ? accentOrange : Color.white.opacity(0.06))
            .cornerRadius(6)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(isHeld ? Color.white : Color.white.opacity(0.14), lineWidth: 1))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in engine.setPunchInFX(fx, active: true, velocity: 0.9) }
                    .onEnded { _ in engine.setPunchInFX(fx, active: false) }
            )
            .contextMenu {
                Button("MIDI Learn \(fx.shortLabel)") {
                    engine.armMIDILearn(for: .punchInFX(fx), mode: .momentary, label: fx.shortLabel)
                }
            }

        case .d:
            let scene = engine.preset.scenes.first(where: { $0.padIndex == padIndex })
            padCard(
                keyCap: keyCap,
                title: scene?.name ?? "Scene \(padIndex + 1)",
                subtitle: scene != nil ? "Click to Recall" : "Right-click Save",
                thumbnailPath: nil,
                isActive: false,
                isQueued: false,
                onTap: {
                    if scene != nil {
                        engine.recallScene(padIndex)
                    } else {
                        engine.captureCurrentScene(toPad: padIndex)
                    }
                },
                onSecondaryImport: { engine.captureCurrentScene(toPad: padIndex) },
                onMIDILearn: { engine.armMIDILearn(for: .recallScene(padIndex), mode: .latch, label: "Scene \(padIndex + 1)") }
            )
        }
    }

    private func padCard(
        keyCap: String,
        title: String,
        subtitle: String,
        thumbnailPath: String?,
        isActive: Bool,
        isQueued: Bool,
        onTap: @escaping () -> Void,
        onSecondaryImport: @escaping () -> Void,
        onMIDILearn: @escaping () -> Void
    ) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let path = thumbnailPath, let nsImage = NSImage(contentsOfFile: path) {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFill()
                    .frame(height: 76)
                    .clipped()
                    .opacity(0.45)
            } else {
                Color.white.opacity(isActive ? 0.14 : 0.05)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(keyCap)
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .foregroundColor(isActive ? accentOrange : .white.opacity(0.65))
                    Spacer()
                    if isQueued {
                        Text("NEXT")
                            .font(.system(size: 9, weight: .black, design: .monospaced))
                            .foregroundColor(.yellow)
                    }
                }
                Spacer()
                Text(title)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.white.opacity(0.65))
                    .lineLimit(1)
            }
            .padding(7)
        }
        .frame(height: 76)
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isActive ? accentOrange : (isQueued ? Color.yellow : Color.white.opacity(0.14)), lineWidth: isActive || isQueued ? 2 : 1)
        )
        .onTapGesture(perform: onTap)
        .contextMenu {
            Button("Load / Replace Clip...") { onSecondaryImport() }
            Button("MIDI Learn Pad") { onMIDILearn() }
        }
    }

    // MARK: - Right Column: Master CRT/FX Sliders & Audio Modulation Matrix

    private var rightShaderAndModulationColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("MASTER SHADER FX")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.secondary)
                    Spacer()
                    Toggle("AUTO FX", isOn: Binding(
                        get: { engine.preset.shaderParams.autoEnergyReactivity },
                        set: { engine.preset.shaderParams.autoEnergyReactivity = $0; engine.syncPresetToBridge() }
                    ))
                    .toggleStyle(.switch)
                    .font(.system(size: 10, design: .monospaced))
                }

                VStack(spacing: 7) {
                    sliderRow(title: "CRT ANALOG", value: Binding(
                        get: { engine.preset.shaderParams.crtIntensity },
                        set: { engine.preset.shaderParams.crtIntensity = $0; engine.syncPresetToBridge() }
                    ), range: 0...1)
                    sliderRow(title: "CURVATURE", value: Binding(
                        get: { engine.preset.shaderParams.curvature },
                        set: { engine.preset.shaderParams.curvature = $0; engine.syncPresetToBridge() }
                    ), range: 0...0.45)
                    sliderRow(title: "PHOSPHOR BLOOM", value: Binding(
                        get: { engine.preset.shaderParams.bloomAmount },
                        set: { engine.preset.shaderParams.bloomAmount = $0; engine.syncPresetToBridge() }
                    ), range: 0...1.5)
                    sliderRow(title: "FEEDBACK TRAILS", value: Binding(
                        get: { engine.preset.shaderParams.feedbackDecay },
                        set: { engine.preset.shaderParams.feedbackDecay = $0; engine.syncPresetToBridge() }
                    ), range: 0...0.95)
                    sliderRow(title: "LIQUID WARP", value: Binding(
                        get: { engine.preset.shaderParams.liquidWarp },
                        set: { engine.preset.shaderParams.liquidWarp = $0; engine.syncPresetToBridge() }
                    ), range: 0...1)
                    sliderRow(title: "VHS GLITCH", value: Binding(
                        get: { engine.preset.shaderParams.glitchAmount },
                        set: { engine.preset.shaderParams.glitchAmount = $0; engine.syncPresetToBridge() }
                    ), range: 0...1)
                    sliderRow(title: "RGB SPLIT", value: Binding(
                        get: { engine.preset.shaderParams.chromaticAberration },
                        set: { engine.preset.shaderParams.chromaticAberration = $0; engine.syncPresetToBridge() }
                    ), range: 0...0.05)
                }
                .padding(10)
                .background(Color.white.opacity(0.04))
                .cornerRadius(6)

                Text("AUDIO MODULATION MATRIX")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.secondary)

                VStack(spacing: 6) {
                    ForEach(Array(engine.preset.modulationRoutes.enumerated()), id: \.element.id) { idx, route in
                        HStack(spacing: 6) {
                            Toggle("", isOn: Binding(
                                get: { engine.preset.modulationRoutes[idx].enabled },
                                set: { engine.preset.modulationRoutes[idx].enabled = $0; engine.syncPresetToBridge() }
                            ))
                            .labelsHidden()
                            Text("\(route.source.rawValue) → \(route.target.rawValue)")
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                            Slider(value: Binding(
                                get: { engine.preset.modulationRoutes[idx].amount },
                                set: { engine.preset.modulationRoutes[idx].amount = $0; engine.syncPresetToBridge() }
                            ), in: -1...1)
                            .frame(width: 70)
                        }
                    }
                }
                .padding(10)
                .background(Color.white.opacity(0.04))
                .cornerRadius(6)
            }
        }
        .padding(10)
        .background(panelBG)
        .cornerRadius(8)
    }

    private func sliderRow(title: String, value: Binding<Float>, range: ClosedRange<Float>) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(0.75))
                .frame(width: 105, alignment: .leading)
            Slider(value: value, in: range)
                .tint(accentOrange)
            Text(String(format: "%.2f", value.wrappedValue))
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }

    private func sectionColor(_ section: MusicalSection) -> Color {
        switch section {
        case .breakdown: return .blue
        case .buildup:   return .yellow
        case .drop:      return accentOrange
        case .groove:    return .green
        }
    }
}
