import AppKit
import CoreText
import SwiftUI

/// Design tokens and controls for the Control Deck: a dark instrument faceplate with a single
/// signature accent, the glossy orange of the OB-4 (`#EC4301`, sampled from the official product
/// photo). Orange marks only what is live or armed; everything else is neutral greys and warm
/// off-white "printed" legends, lowercase, in a monospaced face.
///
/// Every visual value used by the Control Deck lives here. Views never hard-code colors, fonts,
/// spacing or radii.
public enum CRTTheme {

    // MARK: Color

    public enum Palette {
        /// OB-4 glossy orange. The one accent: live, armed, active.
        public static let orange = Color(hex: 0xEC4301)
        /// Lighter quartile of the same paint, for highlights on the accent (pressed, peaks).
        public static let orangeBright = Color(hex: 0xF25505)
        /// Orange wash for subtle fills (queued pads, active rows).
        public static let orangeWash = Color(hex: 0xEC4301).opacity(0.16)
        /// Text and marks drawn on top of orange.
        public static let onOrange = Color(hex: 0x0B0B0C)

        /// Behind the panels: the chassis.
        public static let chassis = Color(hex: 0x0B0B0C)
        /// Panel faceplates.
        public static let faceplate = Color(hex: 0x151516)
        /// Raised parts on a faceplate: keys, menus, wells.
        public static let key = Color(hex: 0x222224)
        public static let keyPressed = Color(hex: 0x2C2C2F)
        /// Hairline rules and outlines.
        public static let rule = Color(hex: 0x2E2E31)
        public static let ruleStrong = Color(hex: 0x46464A)

        /// Display windows (readouts, preview bezel): near-black glass.
        public static let display = Color(hex: 0x050505)
        /// White dot-matrix style readout text.
        public static let displayText = Color(hex: 0xF4F4F2)
        public static let displayDim = Color(hex: 0x5C5C5E)

        /// Printed legends: warm off-white, then two quieter steps.
        public static let ink = Color(hex: 0xE9E7E2)
        public static let inkSecondary = Color(hex: 0x908E89)
        public static let inkTertiary = Color(hex: 0x5D5C58)
    }

    // MARK: Type

    /// Space Mono for printed legends and text, Doto (dot matrix) for display readouts.
    /// Both are bundled (SIL OFL 1.1) and registered by `registerFonts()`; if registration
    /// fails the tokens fall back to the system monospaced face. Legends are lowercase.
    public enum Typography {
        /// Panel legends and control labels.
        public static let legend = FontFace.spaceMono(10)
        /// Panel section numbers ("01").
        public static let index = FontFace.spaceMono(10, bold: true)
        /// Body text: pad titles, route names.
        public static let body = FontFace.spaceMono(11)
        /// Current value shown on a menu key.
        public static let menuValue = FontFace.spaceMono(11)
        /// Small numeric values next to controls.
        public static let value = FontFace.spaceMono(10)
        /// Key captions on group keys.
        public static let keycap = FontFace.spaceMono(13, bold: true)
        /// Key numbers on the settings pad cards.
        public static let settingsKeycap = FontFace.doto(20, weight: 900)
        /// Pad numbers, in the dot-matrix face.
        public static let padNumber = FontFace.doto(30, weight: 900)
        /// Large dot-matrix readouts inside display windows (BPM).
        public static let display = FontFace.doto(30, weight: 700)
        /// Mid-size dot-matrix readouts (section name).
        public static let displayMedium = FontFace.doto(17, weight: 700)
        /// Small readouts inside display windows (units, fps, midi log). Dots are unreadable this
        /// small, so these stay in Space Mono.
        public static let displaySmall = FontFace.spaceMono(10)
        /// Small glyphs on keys (lock).
        public static let icon = Font.system(size: 9, weight: .bold)
        /// Menu chevrons.
        public static let chevron = Font.system(size: 7, weight: .bold)
        /// The wordmark.
        public static let wordmark = FontFace.doto(24, weight: 900)
    }

    // MARK: Metrics

    public enum Space {
        public static let xxs: CGFloat = 2
        public static let xs: CGFloat = 4
        public static let s: CGFloat = 8
        public static let m: CGFloat = 12
        public static let l: CGFloat = 16
        public static let xl: CGFloat = 24
    }

    public enum Radius {
        public static let panel: CGFloat = 6
        public static let key: CGFloat = 4
        public static let display: CGFloat = 3
        public static let led: CGFloat = 1
    }

    public enum Size {
        public static let keyHeight: CGFloat = 26
        public static let compactKeyHeight: CGFloat = 18
        /// Height of the transport strip's display windows, so they line up.
        public static let displayHeight: CGFloat = 46
        /// One Doto dot at the `display` size, used to draw a clean decimal point (Doto's own
        /// period is a cross of five dots).
        public static let displayDot: CGFloat = 3.6
        /// One Doto dot at the `padNumber` size (for the "." pad).
        public static let padDot: CGFloat = 4.2
        public static let padHeight: CGFloat = 78
        public static let padMaxHeight: CGFloat = 128
        public static let led: CGFloat = 6
        public static let hairline: CGFloat = 1
        /// Leading inset that keeps the window's traffic lights clear of the transport strip.
        public static let trafficLightInset: CGFloat = 76
    }
}

// MARK: - Fonts

extension CRTTheme {
    /// Registers the bundled fonts for this process. Call once at launch, before any view is
    /// created. Safe to call more than once.
    public static func registerFonts() {
        FontFace.register()
    }
}

/// Builds `Font`s from the bundled faces, falling back to the system monospaced font.
enum FontFace {
    private static let spaceMonoRegular = "SpaceMono-Regular"
    private static let spaceMonoBold = "SpaceMono-Bold"
    private static let dotoFamily = "Doto"
    /// Doto's roundness axis ('ROND'): 0 = square dots, 100 = round dots. Round, like the
    /// OB-4's dot-matrix display.
    private static let dotoRoundness: Double = 100

    private static var registered = false

    static func register() {
        guard !registered else { return }
        registered = true
        let urls = ["SpaceMono-Regular", "SpaceMono-Bold", "Doto-Variable"].compactMap {
            Bundle.crtUIResources.url(forResource: $0, withExtension: "ttf", subdirectory: "Fonts")
        }
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
    }

    static func spaceMono(_ size: CGFloat, bold: Bool = false) -> Font {
        register()
        if let font = NSFont(name: bold ? spaceMonoBold : spaceMonoRegular, size: size) {
            return Font(font)
        }
        return .system(size: size, weight: bold ? .bold : .regular, design: .monospaced)
    }

    /// Doto as a CoreText font at a given 'wght' (for rendering outside SwiftUI, e.g. the TYPE
    /// FLASH word atlas). nil if the bundled face isn't available.
    static func dotoCTFont(weight: Double, size: CGFloat = 100) -> CTFont? {
        register()
        let variations: [NSNumber: Double] = [fourCC("wght"): weight, fourCC("ROND"): dotoRoundness]
        let descriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute: dotoFamily,
            kCTFontVariationAttribute: variations
        ] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        return (CTFontCopyFamilyName(font) as String) == dotoFamily ? font : nil
    }

    /// Doto at a given 'wght' axis value (100...900).
    static func doto(_ size: CGFloat, weight: Double) -> Font {
        register()
        let variations: [NSNumber: Double] = [
            fourCC("wght"): weight,
            fourCC("ROND"): dotoRoundness
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute: dotoFamily,
            kCTFontVariationAttribute: variations
        ] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        guard (CTFontCopyFamilyName(font) as String) == dotoFamily else {
            return .system(size: size, weight: .medium, design: .monospaced).monospacedDigit()
        }
        return Font(font)
    }

    private static func fourCC(_ tag: String) -> NSNumber {
        NSNumber(value: tag.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
    }
}

extension Bundle {
    /// CRTUI's resource bundle: the app's `Contents/Resources` first (where `build_app.sh`
    /// puts it), then SwiftPM's `Bundle.module` for `swift run` and tests.
    static let crtUIResources: Bundle = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("CRT_CRTUI.bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return Bundle.module
    }()
}

// MARK: - Color hex helper

extension Color {
    /// sRGB color from a 0xRRGGBB literal.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

// MARK: - Panel

/// A faceplate panel with a printed legend: section number, lowercase title, hairline rule,
/// and optional trailing accessories.
struct FaceplatePanel<Accessory: View, Content: View>: View {
    let index: String
    let title: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: CRTTheme.Space.m) {
            HStack(spacing: CRTTheme.Space.s) {
                Text(index)
                    .font(CRTTheme.Typography.index)
                    .foregroundStyle(CRTTheme.Palette.orange)
                Text(title)
                    .font(CRTTheme.Typography.legend)
                    .foregroundStyle(CRTTheme.Palette.inkSecondary)
                    .lineLimit(1)
                    .fixedSize()
                Rectangle()
                    .fill(CRTTheme.Palette.rule)
                    .frame(height: CRTTheme.Size.hairline)
                accessory()
                    .fixedSize()
            }
            .frame(height: CRTTheme.Size.compactKeyHeight)
            content()
        }
        .padding(CRTTheme.Space.m)
        .background(CRTTheme.Palette.faceplate, in: RoundedRectangle(cornerRadius: CRTTheme.Radius.panel))
        .overlay(
            RoundedRectangle(cornerRadius: CRTTheme.Radius.panel)
                .strokeBorder(CRTTheme.Palette.rule, lineWidth: CRTTheme.Size.hairline)
        )
    }
}

extension FaceplatePanel where Accessory == EmptyView {
    init(index: String, title: String, @ViewBuilder content: @escaping () -> Content) {
        self.index = index
        self.title = title
        self.accessory = { EmptyView() }
        self.content = content
    }
}

/// A small printed group label inside a panel ("morph", "fx", ...), with a hairline.
struct LegendRule: View {
    let title: String

    var body: some View {
        HStack(spacing: CRTTheme.Space.s) {
            Text(title)
                .font(CRTTheme.Typography.legend)
                .foregroundStyle(CRTTheme.Palette.inkTertiary)
            Rectangle()
                .fill(CRTTheme.Palette.rule)
                .frame(height: CRTTheme.Size.hairline)
        }
    }
}

// MARK: - Display window

/// A recessed near-black display window for readouts, like the OB-4's dot-matrix display.
struct DisplayWindow<Content: View>: View {
    var padding: CGFloat = CRTTheme.Space.s
    var height: CGFloat? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, padding)
            .padding(.vertical, CRTTheme.Space.xs)
            .frame(height: height)
            .background(CRTTheme.Palette.display, in: RoundedRectangle(cornerRadius: CRTTheme.Radius.display))
            .overlay(
                RoundedRectangle(cornerRadius: CRTTheme.Radius.display)
                    .strokeBorder(CRTTheme.Palette.rule, lineWidth: CRTTheme.Size.hairline)
            )
    }
}

// MARK: - LED

/// A square indicator LED. On = OB-4 orange with a soft glow.
struct LED: View {
    let isOn: Bool
    var size: CGFloat = CRTTheme.Size.led

    var body: some View {
        RoundedRectangle(cornerRadius: CRTTheme.Radius.led)
            .fill(isOn ? CRTTheme.Palette.orange : CRTTheme.Palette.ruleStrong)
            .frame(width: size, height: size)
            .shadow(color: isOn ? CRTTheme.Palette.orange.opacity(0.8) : .clear, radius: isOn ? 3 : 0)
    }
}

// MARK: - Keys (buttons)

/// A hardware key. `.plain` keys are raised grey; `.accent` keys (and any key while `isLit`)
/// are filled orange with dark legends.
struct KeyButtonStyle: ButtonStyle {
    enum Kind { case plain, accent }
    var kind: Kind = .plain
    var isLit: Bool = false
    var minWidth: CGFloat? = nil
    /// Smaller key for panel headers, so legends stay aligned across panels.
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let lit = isLit || kind == .accent
        configuration.label
            .font(compact ? CRTTheme.Typography.legend : CRTTheme.Typography.body)
            .lineLimit(1)
            .padding(.horizontal, compact ? CRTTheme.Space.s : CRTTheme.Space.s + CRTTheme.Space.xxs)
            .frame(minWidth: minWidth, minHeight: compact ? CRTTheme.Size.compactKeyHeight : CRTTheme.Size.keyHeight)
            .foregroundStyle(lit ? CRTTheme.Palette.onOrange : CRTTheme.Palette.ink)
            .background(
                RoundedRectangle(cornerRadius: CRTTheme.Radius.key)
                    .fill(keyFill(lit: lit, pressed: configuration.isPressed))
            )
            .overlay(
                RoundedRectangle(cornerRadius: CRTTheme.Radius.key)
                    .strokeBorder(lit ? Color.clear : CRTTheme.Palette.ruleStrong.opacity(0.6), lineWidth: CRTTheme.Size.hairline)
            )
            .contentShape(RoundedRectangle(cornerRadius: CRTTheme.Radius.key))
    }

    private func keyFill(lit: Bool, pressed: Bool) -> Color {
        if lit { return pressed ? CRTTheme.Palette.orangeBright : CRTTheme.Palette.orange }
        return pressed ? CRTTheme.Palette.keyPressed : CRTTheme.Palette.key
    }
}

// MARK: - Menus

/// A key-styled menu showing a legend and the current value, e.g. `clock  ableton link ▾`.
struct KeyMenu<Item: Hashable>: View {
    let legend: String?
    let items: [Item]
    let selection: Item
    let title: (Item) -> String
    let onSelect: (Item) -> Void
    var minWidth: CGFloat? = nil

    var body: some View {
        Menu {
            ForEach(items, id: \.self) { item in
                Button {
                    onSelect(item)
                } label: {
                    if item == selection {
                        Label(title(item), systemImage: "checkmark")
                    } else {
                        Text(title(item))
                    }
                }
            }
        } label: {
            KeyMenuLabel(legend: legend, value: title(selection), minWidth: minWidth)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// The face of a key-styled menu, also used for menus with custom contents.
struct KeyMenuLabel: View {
    let legend: String?
    let value: String
    var isLit: Bool = false
    var minWidth: CGFloat? = nil

    var body: some View {
        HStack(spacing: CRTTheme.Space.s) {
            if let legend {
                Text(legend)
                    .font(CRTTheme.Typography.legend)
                    .foregroundStyle(isLit ? CRTTheme.Palette.onOrange.opacity(0.7) : CRTTheme.Palette.inkTertiary)
            }
            Text(value)
                .font(CRTTheme.Typography.menuValue)
                .foregroundStyle(isLit ? CRTTheme.Palette.onOrange : CRTTheme.Palette.ink)
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.down")
                .font(CRTTheme.Typography.chevron)
                .foregroundStyle(isLit ? CRTTheme.Palette.onOrange : CRTTheme.Palette.inkSecondary)
        }
        .padding(.horizontal, CRTTheme.Space.s + CRTTheme.Space.xxs)
        .frame(minWidth: minWidth, minHeight: CRTTheme.Size.keyHeight)
        .background(
            RoundedRectangle(cornerRadius: CRTTheme.Radius.key)
                .fill(isLit ? CRTTheme.Palette.orange : CRTTheme.Palette.key)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CRTTheme.Radius.key)
                .strokeBorder(isLit ? Color.clear : CRTTheme.Palette.ruleStrong.opacity(0.6), lineWidth: CRTTheme.Size.hairline)
        )
        .contentShape(Rectangle())
    }
}

// MARK: - LED toggle

/// A toggle drawn as a square LED next to a lowercase legend.
struct LEDToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: CRTTheme.Space.s) {
                LED(isOn: configuration.isOn)
                configuration.label
                    .font(CRTTheme.Typography.legend)
                    .foregroundStyle(configuration.isOn ? CRTTheme.Palette.ink : CRTTheme.Palette.inkTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Fader

/// A hardware-style horizontal fader: hairline track with tick marks, an orange fill from the
/// origin (zero for bipolar ranges, the minimum otherwise) and a slim cap.
///
/// Drag values are kept in local state and reported through `onPreview`; only the final value
/// goes through `onCommit`, so dragging re-renders this view alone (see PerformanceEngineController
/// `previewPresetEdit` / `commitPresetEdit`).
struct Fader: View {
    var legend: String? = nil
    let value: Float
    let range: ClosedRange<Float>
    var showsValue: Bool = true
    let onPreview: (Float) -> Void
    let onCommit: (Float) -> Void

    @State private var draft: Float?

    private static let trackHeight: CGFloat = 18
    private static let capWidth: CGFloat = 4
    private static let tickCount = 9

    var body: some View {
        let shown = draft ?? value
        HStack(spacing: CRTTheme.Space.s) {
            if let legend {
                Text(legend)
                    .font(CRTTheme.Typography.legend)
                    .foregroundStyle(CRTTheme.Palette.inkSecondary)
                    .lineLimit(1)
                    .frame(width: 104, alignment: .leading)
            }
            GeometryReader { geo in
                track(width: geo.size.width, value: shown)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { g in
                                let v = valueAt(x: g.location.x, width: geo.size.width)
                                draft = v
                                onPreview(v)
                            }
                            .onEnded { g in
                                let v = valueAt(x: g.location.x, width: geo.size.width)
                                draft = nil
                                onCommit(v)
                            }
                    )
            }
            .frame(height: Self.trackHeight)
            if showsValue {
                Text(String(format: "%.2f", shown))
                    .font(CRTTheme.Typography.value)
                    .foregroundStyle(draft != nil ? CRTTheme.Palette.orange : CRTTheme.Palette.inkSecondary)
                    .frame(width: 34, alignment: .trailing)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(legend ?? "fader")
        .accessibilityValue(String(format: "%.2f", shown))
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 20
            switch direction {
            case .increment: onCommit(min(range.upperBound, value + step))
            case .decrement: onCommit(max(range.lowerBound, value - step))
            @unknown default: break
            }
        }
    }

    private func track(width: CGFloat, value: Float) -> some View {
        let span = range.upperBound - range.lowerBound
        let origin: Float = range.contains(0) && range.lowerBound < 0 ? 0 : range.lowerBound
        let pos = CGFloat((value - range.lowerBound) / span) * width
        let originX = CGFloat((origin - range.lowerBound) / span) * width
        let mid = Self.trackHeight / 2
        let isDragging = draft != nil

        return ZStack(alignment: .topLeading) {
            // Tick marks
            ForEach(0..<Self.tickCount, id: \.self) { i in
                Rectangle()
                    .fill(CRTTheme.Palette.ruleStrong)
                    .frame(width: CRTTheme.Size.hairline, height: i % 4 == 0 ? 6 : 3)
                    .offset(x: width * CGFloat(i) / CGFloat(Self.tickCount - 1) - 0.5, y: mid + 4)
            }
            // Track
            Rectangle()
                .fill(CRTTheme.Palette.ruleStrong)
                .frame(width: width, height: CRTTheme.Size.hairline)
                .offset(y: mid - 0.5)
            // Fill from origin
            Rectangle()
                .fill(CRTTheme.Palette.orange)
                .frame(width: abs(pos - originX), height: 2)
                .offset(x: min(pos, originX), y: mid - 1)
            // Cap
            RoundedRectangle(cornerRadius: 1)
                .fill(isDragging ? CRTTheme.Palette.orange : CRTTheme.Palette.ink)
                .frame(width: Self.capWidth, height: 12)
                .offset(x: min(max(pos - Self.capWidth / 2, 0), width - Self.capWidth), y: mid - 6)
        }
        .frame(width: width, height: Self.trackHeight, alignment: .topLeading)
    }

    private func valueAt(x: CGFloat, width: CGFloat) -> Float {
        guard width > 0 else { return value }
        let t = Float(min(max(x / width, 0), 1))
        return range.lowerBound + t * (range.upperBound - range.lowerBound)
    }
}

// MARK: - Dot-matrix keycap

/// A K.O. II key number in the Doto face. Doto's period is a five-dot cross, so the "." key
/// draws a single dot sitting on the baseline instead.
struct DotMatrixKeycap: View {
    let keyCap: String
    var font: Font = CRTTheme.Typography.padNumber
    var dotSize: CGFloat = CRTTheme.Size.padDot

    var body: some View {
        if keyCap == "." {
            Text("0")
                .font(font)
                .hidden()
                .overlay(alignment: .bottomLeading) {
                    Circle()
                        .frame(width: dotSize, height: dotSize)
                        .padding(.bottom, dotSize * 1.6)
                        .padding(.leading, dotSize * 0.6)
                }
                .accessibilityLabel("dot")
        } else {
            Text(keyCap)
                .font(font)
        }
    }
}

// MARK: - Chassis background

/// The chassis behind the panels: near-black with a faint dot grid, like a printed manual page.
struct ChassisBackground: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 16
            let dot = Path(ellipseIn: CGRect(x: 0, y: 0, width: 1.2, height: 1.2))
            var y: CGFloat = step / 2
            while y < size.height {
                var x: CGFloat = step / 2
                while x < size.width {
                    context.fill(dot.offsetBy(dx: x, dy: y), with: .color(Color.white.opacity(0.05)))
                    x += step
                }
                y += step
            }
        }
        .background(CRTTheme.Palette.chassis)
        .drawingGroup()
    }
}
