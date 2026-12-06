import AppKit
@testable import CRTUI
import Testing

@MainActor
@Suite struct RightClickMenuTests {
    private func mouseEvent(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    @Test func onlyRightClicksAndControlClicksOpenTheMenu() {
        #expect(RightClickMenuView.opensMenu(mouseEvent(.rightMouseDown)))
        #expect(RightClickMenuView.opensMenu(mouseEvent(.leftMouseDown, modifiers: .control)))
        #expect(!RightClickMenuView.opensMenu(mouseEvent(.leftMouseDown)))
        #expect(!RightClickMenuView.opensMenu(mouseEvent(.rightMouseUp)))
        #expect(!RightClickMenuView.opensMenu(mouseEvent(.leftMouseUp, modifiers: .control)))
        #expect(!RightClickMenuView.opensMenu(mouseEvent(.mouseMoved)))
    }

    @Test func buildsTheMenuAndRunsTheChosenAction() throws {
        var log: [String] = []
        let menu = RightClickMenuView.makeMenu([
            .action("load") { log.append("load") },
            .submenu("zoom", [
                .action("1×", checked: true) { log.append("1x") },
                .action("2×") { log.append("2x") },
            ]),
            .divider,
            .info("no camera connected"),
        ])

        #expect(menu.items.map(\.title) == ["load", "zoom", "", "no camera connected"])
        #expect(menu.items[2].isSeparatorItem)
        #expect(!menu.items[3].isEnabled)

        let zoom = try #require(menu.items[1].submenu)
        #expect(zoom.items.map(\.state) == [.on, .off])

        // Choosing an item runs its closure.
        menu.performActionForItem(at: 0)
        zoom.performActionForItem(at: 1)
        #expect(log == ["load", "2x"])
    }

    @Test func showsNoMenuWithoutItems() {
        let view = RightClickMenuView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        #expect(view.menu(for: mouseEvent(.rightMouseDown)) == nil)
        view.items = { [] }
        #expect(view.menu(for: mouseEvent(.rightMouseDown)) == nil)
        view.items = { [.info("x")] }
        #expect(view.menu(for: mouseEvent(.rightMouseDown))?.items.count == 1)
    }

    /// The window picks the menu by position, not by hit-testing: the innermost menu view
    /// under the pointer, and none outside every menu view or under a hidden one.
    @Test func findsTheInnermostMenuUnderThePointer() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: root.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = root

        let outer = RightClickMenuView(frame: NSRect(x: 50, y: 50, width: 200, height: 200))
        let container = NSView(frame: NSRect(x: 100, y: 100, width: 100, height: 100))
        let inner = RightClickMenuView(frame: container.bounds)
        container.addSubview(inner)
        root.addSubview(outer)
        root.addSubview(container)

        #expect(RightClickMenuView.topmost(in: root, at: NSPoint(x: 60, y: 60)) === outer)
        #expect(RightClickMenuView.topmost(in: root, at: NSPoint(x: 150, y: 150)) === inner)
        #expect(RightClickMenuView.topmost(in: root, at: NSPoint(x: 10, y: 10)) == nil)
        #expect(outer.hitTest(NSPoint(x: 60, y: 60)) == nil)

        container.isHidden = true
        #expect(RightClickMenuView.topmost(in: root, at: NSPoint(x: 150, y: 150)) === outer)
    }
}
