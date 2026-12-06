import AppKit
import SwiftUI

/// One entry of a right-click menu on the Control Deck.
enum DeckMenuItem {
    /// A command; `checked` puts a checkmark in front of it.
    case action(String, checked: Bool = false, perform: () -> Void)
    case submenu(String, [DeckMenuItem])
    /// Greyed-out text that can't be chosen.
    case info(String)
    case divider
}

extension View {
    /// A right-click (or control-click) menu built with AppKit.
    ///
    /// SwiftUI's `.contextMenu` runs through SwiftUI's own gesture handling, which can get
    /// stuck on macOS 26+ so that no context menu opens again until the app is restarted.
    /// These menus are opened by `ControlDeckWindow` before the click reaches SwiftUI, so they
    /// keep working. `items` is read when the menu opens, so it shows the current state.
    func rightClickMenu(_ items: @escaping () -> [DeckMenuItem]) -> some View {
        overlay(RightClickMenuSurface(items: items))
    }
}

/// Marks the area of a view that has a right-click menu. It takes no events itself.
struct RightClickMenuSurface: NSViewRepresentable {
    var items: () -> [DeckMenuItem]

    func makeNSView(context: Context) -> RightClickMenuView {
        let view = RightClickMenuView()
        view.items = items
        return view
    }

    func updateNSView(_ view: RightClickMenuView, context: Context) {
        view.items = items
    }
}

/// The window of the Control Deck. A right-click or control-click over a view with a
/// `rightClickMenu` opens that menu here, before the event is handed to SwiftUI.
public final class ControlDeckWindow: NSWindow {
    override public func sendEvent(_ event: NSEvent) {
        if RightClickMenuView.opensMenu(event),
           let target = RightClickMenuView.topmost(in: contentView, at: event.locationInWindow),
           let menu = target.menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: target)
            return
        }
        super.sendEvent(event)
    }
}

final class RightClickMenuView: NSView {
    var items: (() -> [DeckMenuItem])?

    /// Whether `event` asks for a context menu: a right-click or a control-click.
    static func opensMenu(_ event: NSEvent) -> Bool {
        switch event.type {
        case .rightMouseDown: true
        case .leftMouseDown: event.modifierFlags.contains(.control)
        default: false
        }
    }

    /// Every event passes through to the view underneath; the window opens the menu.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let items = items?(), !items.isEmpty else { return nil }
        return Self.makeMenu(items)
    }

    /// The menu view under `point` (window coordinates). Of nested ones, the innermost wins.
    static func topmost(in root: NSView?, at point: NSPoint) -> RightClickMenuView? {
        guard let root, !root.isHidden else { return nil }
        var best: RightClickMenuView?
        func visit(_ view: NSView) {
            for subview in view.subviews where !subview.isHidden {
                visit(subview)
            }
            guard let candidate = view as? RightClickMenuView,
                  candidate.convert(candidate.bounds, to: nil).contains(point) else { return }
            if let current = best {
                let area = { (v: NSView) in v.bounds.width * v.bounds.height }
                if area(candidate) < area(current) { best = candidate }
            } else {
                best = candidate
            }
        }
        visit(root)
        return best
    }

    static func makeMenu(_ items: [DeckMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            switch item {
            case let .action(title, checked, perform):
                let entry = ClosureMenuItem(title: title, perform: perform)
                entry.state = checked ? .on : .off
                menu.addItem(entry)
            case let .submenu(title, children):
                let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                entry.submenu = makeMenu(children)
                menu.addItem(entry)
            case let .info(title):
                let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                entry.isEnabled = false
                menu.addItem(entry)
            case .divider:
                menu.addItem(.separator())
            }
        }
        return menu
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let perform: () -> Void

    init(title: String, perform: @escaping () -> Void) {
        self.perform = perform
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc func fire() {
        perform()
    }
}
