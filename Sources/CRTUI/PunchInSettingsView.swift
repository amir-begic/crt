import CRTCore
import SwiftUI

/// Settings window (⌘,), in tabs:
/// - punch-in pads: any effect from the library on each of the 12 Group C pads, laid out like
///   the pads themselves (7 8 9 / 4 5 6 / 1 2 3 / . 0 ENT)
/// - autopilot: on/off, amount, which pad effects it may use
/// - type flash: the words
public struct PunchInSettingsView: View {
    @ObservedObject public var engine: PerformanceEngineController

    private typealias P = CRTTheme.Palette
    private typealias T = CRTTheme.Typography
    private typealias S = CRTTheme.Space

    /// K.O. II physical order, matching the pad mirror in the Control Deck.
    private let gridOrder: [(padIndex: Int, keyCap: String)] = [
        (6, "7"), (7, "8"), (8, "9"),
        (3, "4"), (4, "5"), (5, "6"),
        (0, "1"), (1, "2"), (2, "3"),
        (9, "."), (10, "0"), (11, "ent")
    ]

    @State private var typeWordsText = ""
    /// The open tab, remembered between openings.
    @AppStorage("settingsTab") private var tab: Tab = .pads

    enum Tab: String, CaseIterable {
        case pads = "punch-in pads"
        case autopilot = "autopilot"
        case typeFlash = "type flash"
    }

    public init(engine: PerformanceEngineController) {
        self.engine = engine
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: S.m) {
            HStack(spacing: S.s) {
                ForEach(Tab.allCases, id: \.self) { item in
                    Button(item.rawValue) { tab = item }
                        .buttonStyle(KeyButtonStyle(isLit: tab == item, minWidth: 120))
                }
                Spacer()
            }

            switch tab {
            case .pads: padsPanel
            case .autopilot: autopilotPanel
            case .typeFlash: typeFlashPanel
            }
        }
        .onAppear { typeWordsText = engine.preset.typeFlashWords.joined(separator: ", ") }
        .padding(S.m)
        .frame(width: 620, alignment: .topLeading)
        .background(ChassisBackground().ignoresSafeArea())
        .foregroundStyle(P.ink)
        .preferredColorScheme(.dark)
    }

    // MARK: - Tabs

    private var padsPanel: some View {
        FaceplatePanel(index: "01", title: "punch-in pads · group c", accessory: {
            Button("reset") { engine.resetPunchInPads() }
                .buttonStyle(KeyButtonStyle(compact: true))
        }) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: S.s), count: 3), spacing: S.s) {
                ForEach(gridOrder, id: \.padIndex) { item in
                    padCard(padIndex: item.padIndex, keyCap: item.keyCap)
                }
            }
            note("hold a pad to engage its effect; any of the \(PunchInFXKind.allCases.count) effects can sit on any pad. hover a pad for what its effect does. the line under each effect is what pressure changes; pressure = pad velocity (k.o. ii: shift + erase, 301 or 302, enter).")
        }
    }

    private var autopilotPanel: some View {
        FaceplatePanel(index: "02", title: "autopilot", accessory: {
            Toggle("on", isOn: Binding(
                get: { engine.preset.autopilot.enabled },
                set: { engine.setAutopilotEnabled($0) }
            ))
            .toggleStyle(.switch)
            .tint(P.orange)
        }) {
            note("plays the punch-ins by itself, on the beat: a big hit when a drop lands, stutters at the end of a buildup, regular hits in a groove, calm effects in breakdowns. hitting a pad yourself pauses it for four bars. k.o. ii: group d \".\".")
            KeyMenu(
                legend: "amount",
                items: AutopilotAmount.allCases,
                selection: engine.preset.autopilot.amount,
                title: { "\($0.rawValue) · \($0.summary)" },
                onSelect: { engine.setAutopilotAmount($0) },
                minWidth: 220
            )
            Text("uses")
                .font(T.legend)
                .foregroundStyle(P.inkSecondary)
            // The effects on the pads, lit = autopilot may use it.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: S.s), count: 4), spacing: S.s) {
                ForEach(padEffects, id: \.self) { fx in
                    let allowed = !engine.preset.autopilot.excluded.contains(fx)
                    Button {
                        engine.setAutopilot(fx, allowed: !allowed)
                    } label: {
                        Text(fx.title.lowercased()).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(KeyButtonStyle(isLit: allowed, compact: true))
                        .help(allowed ? "autopilot uses \(fx.title.lowercased()); click to leave it out" : "left out; click to let autopilot use it")
                }
            }
            note("only the effects on the pads are used. strobe and blackout are left out by default.")
        }
    }

    private var typeFlashPanel: some View {
        FaceplatePanel(index: "03", title: "type flash · words", accessory: { EmptyView() }) {
            note("the type flash punch-in shows these one per beat. separate with commas.")
            TextField("louder, again, crt", text: $typeWordsText)
                .textFieldStyle(.plain)
                .font(T.body)
                .padding(S.s)
                .background(P.display, in: RoundedRectangle(cornerRadius: CRTTheme.Radius.display))
                .onSubmit { engine.setTypeFlashWords(fromText: typeWordsText) }
                .onChange(of: typeWordsText) { _, text in engine.setTypeFlashWords(fromText: text) }
            note("up to 16 words · saved with the show preset")
        }
    }

    /// Effects on the Group C pads, each once, in pad order.
    private var padEffects: [PunchInFXKind] {
        var seen = Set<PunchInFXKind>()
        return gridOrder.map { engine.preset.punchInFX(forPad: $0.padIndex) }.filter { seen.insert($0).inserted }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(T.legend)
            .foregroundStyle(P.inkTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func padCard(padIndex: Int, keyCap: String) -> some View {
        let fx = engine.preset.punchInFX(forPad: padIndex)
        let isDefault = PunchInFXKind.defaultPadLayout.indices.contains(padIndex)
            && PunchInFXKind.defaultPadLayout[padIndex] == fx
        return VStack(alignment: .leading, spacing: S.xs) {
            HStack(alignment: .center) {
                DotMatrixKeycap(keyCap: keyCap, font: T.settingsKeycap, dotSize: 3.0)
                    .foregroundStyle(P.ink)
                    .fixedSize()
                Spacer(minLength: 0)
                if !isDefault {
                    LED(isOn: true, size: 5)
                        .help("changed from the default layout")
                }
            }
            KeyMenu(
                legend: nil,
                items: PunchInFXKind.allCases,
                selection: fx,
                title: { $0.title.lowercased() },
                onSelect: { engine.assignPunchIn($0, toPad: padIndex) },
                minWidth: 150
            )
            Text(fx.pressureBehaviour.replacingOccurrences(of: "pressure → ", with: "→ "))
                .font(T.legend)
                .foregroundStyle(P.inkTertiary)
                .lineLimit(1)
        }
        .padding(S.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(P.key.opacity(0.5), in: RoundedRectangle(cornerRadius: CRTTheme.Radius.key))
        .overlay(
            RoundedRectangle(cornerRadius: CRTTheme.Radius.key)
                .strokeBorder(P.rule, lineWidth: CRTTheme.Size.hairline)
        )
        .help(fx.summary.lowercased())
    }
}
