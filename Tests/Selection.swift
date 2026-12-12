import AppKit

@main
struct Selection {
    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let player = PlayerView(persistent: false)
        window.contentView = player
        let view = player.subviews.compactMap { $0 as? TerminalSelection }.first!
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        view.pasteboard = board
        let bundle = Bundle(path: CommandLine.arguments[1])!
        player.load(URL(fileURLWithPath: "Tests/selection.cast"), bundle: bundle)
        app.activate()
        window.makeKeyAndOrderFront(nil)
        defer { player.dispose(); window.close() }

        func key(_ code: UInt16, _ text: String = "", _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                             timestamp: 0, windowNumber: window.windowNumber, context: nil,
                             characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        }

        func mouseEvent(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) -> NSEvent {
            let screen = view.screen!
            let grid = TerminalLayout(bounds: view.bounds, cols: screen.cols, rows: screen.rows,
                                      fontRatio: screen.fontRatio, scale: window.backingScaleFactor)
            let point = NSPoint(x: grid.left + x * grid.width, y: grid.top + y * grid.height)
            return NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                                      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
        }

        func drag(from x: CGFloat, _ y: CGFloat, to endX: CGFloat, _ endY: CGFloat) {
            window.sendEvent(mouseEvent(.leftMouseDown, x, y))
            window.sendEvent(mouseEvent(.leftMouseDragged, endX, endY))
            window.sendEvent(mouseEvent(.leftMouseUp, endX, endY))
        }

        func click(_ x: CGFloat, _ y: CGFloat, count: Int) {
            window.sendEvent(mouseEvent(.leftMouseDown, x, y, clicks: count))
            window.sendEvent(mouseEvent(.leftMouseUp, x, y, clicks: count))
        }

        func copiedBalloon() -> NSView? {
            view.subviews.first { balloon in
                balloon.subviews.contains { ($0 as? NSTextField)?.stringValue == "Copied!" }
            }
        }

        func waitForFrame(_ cols: Int) async throws {
            for _ in 0..<100 {
                if view.screen?.cols == cols && !view.isHidden { return }
                try await Task.sleep(for: .milliseconds(30))
            }
            fatalError("Missing paused frame with \(cols) columns")
        }

        // The slider becomes available once all events have arrived.
        let transport = player.subviews.compactMap { $0 as? NSVisualEffectView }.first!
        let slider = transport.subviews.compactMap { $0 as? NSSlider }.first!
        for _ in 0..<100 {
            if slider.isEnabled { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        precondition(slider.isEnabled && view.isHidden && view.screen == nil)
        precondition(player.handleKey(key(49, " ")))
        try await waitForFrame(20)
        precondition(window.performKeyEquivalent(with: key(0, "a", .command)))
        precondition(view.selectedText == "$ hello 界e\u{301}🙂\n\n  third row", view.selectedText.debugDescription)
        drag(from: 2, 0.5, to: 7, 0.5)
        precondition(view.selectedText == "hello", view.selectedText.debugDescription)
        precondition(window.firstResponder === view)
        precondition(copiedBalloon() == nil && board.string(forType: .string) == nil)
        window.sendEvent(key(36, "\r"))
        precondition(board.string(forType: .string) == "hello" && copiedBalloon() != nil)
        let afterReturn = board.changeCount
        precondition(window.performKeyEquivalent(with: key(8, "c", .command)))
        precondition(board.changeCount > afterReturn && board.string(forType: .string) == "hello")
        precondition(copiedBalloon() != nil && view.subviews.count == 1)
        window.setContentSize(NSSize(width: 480, height: 520))
        player.layoutSubtreeIfNeeded()
        precondition(view.bounds.contains(copiedBalloon()!.frame))
        try await Task.sleep(for: .milliseconds(1650))
        precondition(copiedBalloon() == nil)
        precondition(view.selectedText == "hello")
        drag(from: 7, 2.5, to: 8.8, 0.5)
        let menu = view.menu(for: mouseEvent(.rightMouseDown, 9, 0.5))!
        menu.update()
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Copy"))
        let multiline = "界e\u{301}🙂\n\n  third"
        precondition(board.string(forType: .string) == multiline && copiedBalloon() != nil)
        click(4, 0.5, count: 2)
        precondition(view.selectedText == "hello" && copiedBalloon() == nil)
        click(4, 2.5, count: 3)
        precondition(view.selectedText == "  third row")
        click(4, 2.5, count: 1)
        precondition(view.selectedText.isEmpty)
        menu.update()
        precondition(menu.item(withTitle: "Copy")?.isEnabled == false)
        view.copy(nil)
        precondition(board.string(forType: .string) == multiline)
        view.selectAll(nil)
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 2, wheel2: 0, wheel3: 0)!
        let start = slider.doubleValue
        view.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        precondition(slider.doubleValue > start && view.selectedText.isEmpty)
        try await waitForFrame(20)

        // A horizontal swipe can include a small vertical component.
        func swipe(_ x: Int32) -> NSEvent {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 1, wheel2: x, wheel3: 0)!
            return NSEvent(cgEvent: event)!
        }
        let beforeSwipe = slider.doubleValue
        view.scrollWheel(with: swipe(10))
        precondition(abs(slider.doubleValue - beforeSwipe - 1) < 0.001, "Right swipe should advance")
        try await waitForFrame(20)
        transport.scrollWheel(with: swipe(-10))
        precondition(abs(slider.doubleValue - beforeSwipe) < 0.001, "Left swipe should rewind")
        try await waitForFrame(20)

        view.selectAll(nil)
        precondition(player.handleKey(key(119)))
        precondition(view.selectedText.isEmpty)
        try await waitForFrame(24)
        view.selectAll(nil)
        precondition(view.selectedText == "final frame")
        window.sendEvent(key(76, "\u{3}", .numericPad))
        precondition(board.string(forType: .string) == "final frame" && copiedBalloon() != nil)
        player.layoutSubtreeIfNeeded()
        precondition(!view.convert(copiedBalloon()!.frame, to: player).intersects(transport.frame))
        precondition(player.handleKey(key(49, " ")))
        precondition(view.isHidden && view.selectedText.isEmpty && copiedBalloon() == nil)
        print("Paused selection and copy passed")
    }
}
