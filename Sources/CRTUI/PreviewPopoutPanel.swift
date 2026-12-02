import AppKit
import CRTRender

/// The output preview in its own floating window, so it stays visible over a fullscreen DJ app
/// (e.g. Rekordbox in its own Space) without taking keyboard focus from it.
///
/// - Non-activating panel: clicking or dragging it doesn't make CRT the active app, so the DJ
///   app keeps its keyboard shortcuts.
/// - Joins every Space, including other apps' fullscreen Spaces, and floats above them.
/// - Resizable with the output's 16:9 aspect kept, movable by dragging anywhere; the frame is
///   remembered between launches.
/// - Closing it docks the preview back into the Control Deck.
/// - An orange border shows while autopilot is on.
@MainActor
final class PreviewPopoutPanel: NSPanel {
    static let frameAutosaveName = "CRTPreviewPopout"
    static let minimumContentSize = NSSize(width: 256, height: 144)

    let surface: MetalSurfaceView
    private let border = AutopilotBorderView()

    /// Orange frame around the picture while autopilot plays the punch-ins.
    var showsAutopilotBorder: Bool {
        get { !border.isHidden }
        set { border.isHidden = !newValue }
    }

    init(device: MTLDevice) {
        surface = MetalSurfaceView(device: device, lowLatencyDoubleBuffer: false)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 270),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        title = "CRT preview"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        backgroundColor = .black
        isOpaque = true
        hasShadow = true

        // Stay on top, also over other apps' fullscreen Spaces, and don't hide when CRT
        // isn't the active app (panels do by default).
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false

        contentAspectRatio = NSSize(width: 16, height: 9)
        contentMinSize = Self.minimumContentSize

        // The Metal surface fills the window; the border view sits on top of it.
        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        surface.frame = container.bounds
        surface.autoresizingMask = [.width, .height]
        border.frame = container.bounds
        border.autoresizingMask = [.width, .height]
        border.isHidden = true
        container.addSubview(surface)
        container.addSubview(border)
        contentView = container

        // Restore the last frame, or start in the lower right of the main screen.
        if !setFrameUsingName(Self.frameAutosaveName) {
            if let visible = NSScreen.main?.visibleFrame {
                setFrameOrigin(NSPoint(x: visible.maxX - frame.width - 24, y: visible.minY + 24))
            }
        }
        setFrameAutosaveName(Self.frameAutosaveName)
    }

    // A non-activating panel can still be key so the close shortcut (⌘W) works when clicked.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A non-interactive orange frame drawn over the preview.
private final class AutopilotBorderView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.borderColor = NSColor(CRTTheme.Palette.orange).cgColor
        layer?.borderWidth = 4
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // Clicks and drags go through to the window (moving it), never to the border.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
