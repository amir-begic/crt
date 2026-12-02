import CRTCore
import SwiftUI

/// Settings window (⌘,): assign any effect from the punch-in library to each of the 12 K.O. II
/// Group C pads. Laid out like the pads themselves (7 8 9 / 4 5 6 / 1 2 3 / . 0 ENT).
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

    public init(engine: PerformanceEngineController) {
        self.engine = engine
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: S.m) {
            FaceplatePanel(index: "01", title: "punch-in pads · group c", accessory: {
                Button("reset") { engine.resetPunchInPads() }
                    .buttonStyle(KeyButtonStyle(compact: true))
            }) {
                Text("hold a pad to engage its effect. any effect can sit on any pad; the same effect can sit on several.")
                    .font(T.legend)
                    .foregroundStyle(P.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: S.s) {
                    ForEach(0..<4, id: \.self) { row in
                        HStack(spacing: S.s) {
                            ForEach(gridOrder[(row * 3)..<(row * 3 + 3)], id: \.padIndex) { item in
                                padCard(padIndex: item.padIndex, keyCap: item.keyCap)
                            }
                        }
                    }
                }

                Text("\(PunchInFXKind.allCases.count) effects in the library · saved with the show preset")
                    .font(T.legend)
                    .foregroundStyle(P.inkTertiary)
                Text("pressure = pad velocity, then aftertouch while held. on the k.o. ii, turn pad velocity on: shift + erase, type 301 (soft touch) or 302 (hard playing), enter.")
                    .font(T.legend)
                    .foregroundStyle(P.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FaceplatePanel(index: "02", title: "autopilot", accessory: {
                Toggle("on", isOn: Binding(
                    get: { engine.preset.autopilot.enabled },
                    set: { engine.setAutopilotEnabled($0) }
                ))
                .toggleStyle(.switch)
                .tint(P.orange)
            }) {
                Text("plays the punch-ins by itself, on the beat: a big hit when a drop lands, stutters at the end of a buildup, a hit every few bars in a groove, calm effects in breakdowns. hitting a pad yourself pauses it for four bars. k.o. ii: group d \".\" turns it on and off.")
                    .font(T.legend)
                    .foregroundStyle(P.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: S.s) {
                    KeyMenu(
                        legend: "amount",
                        items: AutopilotAmount.allCases,
                        selection: engine.preset.autopilot.amount,
                        title: { "\($0.rawValue) · \($0.summary)" },
                        onSelect: { engine.setAutopilotAmount($0) },
                        minWidth: 220
                    )
                    Text("uses the effects on the pads above that have \"autopilot may use\" ticked. strobe and blackout are off by default.")
                        .font(T.legend)
                        .foregroundStyle(P.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            FaceplatePanel(index: "03", title: "type flash · words", accessory: { EmptyView() }) {
                Text("the type flash punch-in shows these one per beat. separate with commas.")
                    .font(T.legend)
                    .foregroundStyle(P.inkTertiary)
                TextField("louder, again, crt", text: $typeWordsText)
                    .textFieldStyle(.plain)
                    .font(T.body)
                    .padding(S.s)
                    .background(P.display, in: RoundedRectangle(cornerRadius: CRTTheme.Radius.display))
                    .onSubmit { engine.setTypeFlashWords(fromText: typeWordsText) }
                    .onChange(of: typeWordsText) { _, text in engine.setTypeFlashWords(fromText: text) }
                Text("up to 16 words · saved with the show preset")
                    .font(T.legend)
                    .foregroundStyle(P.inkTertiary)
            }
        }
        .onAppear { typeWordsText = engine.preset.typeFlashWords.joined(separator: ", ") }
        .padding(S.m)
        .frame(width: 660)
        .background(ChassisBackground().ignoresSafeArea())
        .foregroundStyle(P.ink)
        .preferredColorScheme(.dark)
    }

    private func padCard(padIndex: Int, keyCap: String) -> some View {
        let fx = engine.preset.punchInFX(forPad: padIndex)
        let isDefault = PunchInFXKind.defaultPadLayout.indices.contains(padIndex)
            && PunchInFXKind.defaultPadLayout[padIndex] == fx
        return VStack(alignment: .leading, spacing: S.s) {
            HStack(alignment: .firstTextBaseline) {
                DotMatrixKeycap(keyCap: keyCap, font: T.settingsKeycap, dotSize: 3.0)
                    .foregroundStyle(P.ink)
                Spacer()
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
                minWidth: 180
            )
            Text(fx.summary.lowercased())
                .font(T.legend)
                .foregroundStyle(P.inkSecondary)
                .lineLimit(2, reservesSpace: true)
            Text(fx.pressureBehaviour)
                .font(T.legend)
                .foregroundStyle(fx == .code ? P.orange : P.inkTertiary)
            Toggle("autopilot may use", isOn: Binding(
                get: { !engine.preset.autopilot.excluded.contains(fx) },
                set: { engine.setAutopilot(fx, allowed: $0) }
            ))
            .toggleStyle(.checkbox)
            .font(T.legend)
            .foregroundStyle(P.inkSecondary)
            .tint(P.orange)
        }
        .padding(S.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(P.key.opacity(0.5), in: RoundedRectangle(cornerRadius: CRTTheme.Radius.key))
        .overlay(
            RoundedRectangle(cornerRadius: CRTTheme.Radius.key)
                .strokeBorder(P.rule, lineWidth: CRTTheme.Size.hairline)
        )
    }
}
