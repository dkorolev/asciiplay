import AppKit

/// Keep one entry per terminal column, including the empty second cell of a wide glyph.
struct TerminalScreen: Equatable {
    let cells: [[String]]
    let fontRatio: CGFloat
    let cols: Int
    var rows: Int { cells.count }

    init?(cells: [[String]], fontRatio: CGFloat) {
        guard let cols = cells.first?.count, cols > 0, cells.allSatisfy({ $0.count == cols }),
              fontRatio.isFinite, fontRatio > 0 else { return nil }
        self.cells = cells
        self.cols = cols
        self.fontRatio = fontRatio
    }

    func columns(in row: Int, selected range: Range<Int>) -> Range<Int> {
        let offset = row * cols
        return max(0, range.lowerBound - offset)..<min(cols, range.upperBound - offset)
    }

    func text(in range: Range<Int>) -> String {
        guard !range.isEmpty else { return "" }
        var lines: [String] = []
        for row in (range.lowerBound / cols)...((range.upperBound - 1) / cols) {
            let line = cells[row]
            let selected = columns(in: row, selected: range)
            // Strip terminal padding, preserving indentation and spaces inside the line.
            let contentEnd = (line.lastIndex { $0 != " " } ?? -1) + 1
            lines.append(line[selected.clamped(to: 0..<contentEnd)].joined())
        }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}

struct TerminalLayout {
    let fontSize, width, height, left, top: CGFloat

    init(bounds: NSRect, cols: Int, rows: Int, fontRatio: CGFloat, scale: CGFloat = 1) {
        #if QUICK_LOOK
        let padding = min(16, bounds.width * 0.04)
        let minimum: CGFloat = 0
        #else
        // Match the padded canvas and one-device-pixel minimum in terminal.js.
        let padding: CGFloat = 16
        let minimum = 1 / scale
        #endif
        fontSize = max(minimum, min((bounds.width - padding * 2) / (CGFloat(cols) * fontRatio),
                                    (bounds.height - padding * 2) / (CGFloat(rows) * 1.25)))
        width = fontSize * fontRatio
        height = fontSize * 1.25
        left = bounds.midX - width * CGFloat(cols) / 2
        top = bounds.midY - height * CGFloat(rows) / 2
    }
}

@MainActor
private final class CopyBalloon: NSVisualEffectView {
    init() {
        let label = NSTextField(labelWithString: "Copied!")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.sizeToFit()
        super.init(frame: NSRect(x: 0, y: 0, width: label.frame.width + 46, height: 34))
        material = .hudWindow
        state = .active
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = bounds.height / 2
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        let check = NSImageView(frame: NSRect(x: 12, y: 9, width: 16, height: 16))
        check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        check.contentTintColor = .systemGreen
        addSubview(check)
        label.setFrameOrigin(NSPoint(x: 33, y: (bounds.height - label.frame.height) / 2))
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func showBriefly() {
        let lifetime = 1.4
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, 0.08, 0.85, 1]
            fade.duration = lifetime
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            layer?.add(fade, forKey: "fade")
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(lifetime))
            self?.removeFromSuperview()
        }
    }
}

@MainActor
final class TerminalSelection: NSView, NSMenuItemValidation {
    var pasteboard = NSPasteboard.general
    var screen: TerminalScreen? {
        didSet {
            guard screen != oldValue else { return }
            anchor = nil
            selection = 0..<0
            isHidden = screen == nil
            window?.invalidateCursorRects(for: self)
        }
    }
    private weak var balloon: CopyBalloon?
    private var anchor: Int?
    private var selection = 0..<0 {
        didSet {
            guard selection != oldValue else { return }
            balloon?.removeFromSuperview()
            needsDisplay = true
        }
    }
    var selectedText: String { screen?.text(in: selection) ?? "" }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { screen != nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func grid(_ screen: TerminalScreen) -> TerminalLayout {
        TerminalLayout(bounds: bounds, cols: screen.cols, rows: screen.rows, fontRatio: screen.fontRatio,
                       scale: window?.backingScaleFactor ?? 1)
    }

    override func resetCursorRects() {
        guard let screen else { return }
        let grid = grid(screen)
        addCursorRect(bounds.insetBy(dx: grid.left, dy: grid.top), cursor: .iBeam)
    }

    // Use insertion positions between columns. Snap either half of a wide glyph to its outer edge.
    private func boundary(_ point: NSPoint, _ screen: TerminalScreen) -> Int {
        let grid = grid(screen)
        guard grid.width > 0, grid.height > 0 else { return 0 }
        let row = Int(floor((point.y - grid.top) / grid.height))
        if row < 0 { return 0 }
        if row >= screen.rows { return screen.rows * screen.cols }
        let x = (point.x - grid.left) / grid.width
        var col = min(screen.cols, max(0, Int(x.rounded())))
        if col > 0, col < screen.cols, screen.cells[row][col].isEmpty {
            col += x < CGFloat(col) ? -1 : 1
        }
        return row * screen.cols + col
    }

    override func mouseDown(with event: NSEvent) {
        guard let screen else { return }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        selection = 0..<0
        anchor = boundary(point, screen)
        guard event.clickCount >= 2 else { return }
        anchor = nil
        let grid = grid(screen)
        guard grid.width > 0, grid.height > 0 else { return }
        let row = Int(floor((point.y - grid.top) / grid.height))
        let col = Int(floor((point.x - grid.left) / grid.width))
        guard screen.cells.indices.contains(row), screen.cells[row].indices.contains(col) else { return }
        let offset = row * screen.cols
        if event.clickCount >= 3 {
            selection = offset..<(offset + screen.cols)
        } else {
            let line = screen.cells[row]
            let space = line[col] == " "
            var start = col, end = col + 1
            while start > 0, (line[start - 1] == " ") == space { start -= 1 }
            while end < screen.cols, (line[end] == " ") == space { end += 1 }
            selection = (offset + start)..<(offset + end)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let screen, let anchor else { return }
        let end = boundary(convert(event.locationInWindow, from: nil), screen)
        selection = min(anchor, end)..<max(anchor, end)
    }

    override func mouseUp(with event: NSEvent) { anchor = nil }

    override func layout() {
        super.layout()
        guard let balloon, let screen, !selection.isEmpty else { return }
        let grid = grid(screen)
        let first = selection.lowerBound / screen.cols
        let last = (selection.upperBound - 1) / screen.cols
        let columns = screen.columns(in: first, selected: selection)
        let middle = CGFloat(columns.lowerBound + columns.upperBound) / 2
        let x = grid.left + middle * grid.width - balloon.frame.width / 2
        let above = grid.top + CGFloat(first) * grid.height - balloon.frame.height - 8
        let below = grid.top + CGFloat(last + 1) * grid.height + 8
        let y: CGFloat
        if above >= 8 { y = above }
        else if below + balloon.frame.height <= bounds.height - 8 { y = below }
        else { y = bounds.midY - balloon.frame.height / 2 }
        balloon.setFrameOrigin(NSPoint(x: max(8, min(x, bounds.width - balloon.frame.width - 8)).rounded(),
                                       y: y.rounded()))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let screen, !selection.isEmpty else { return }
        let grid = grid(screen)
        NSColor.selectedTextBackgroundColor.withAlphaComponent(0.5).setFill()
        for row in (selection.lowerBound / screen.cols)...((selection.upperBound - 1) / screen.cols) {
            let columns = screen.columns(in: row, selected: selection)
            NSRect(x: grid.left + CGFloat(columns.lowerBound) * grid.width, y: grid.top + CGFloat(row) * grid.height,
                   width: CGFloat(columns.count) * grid.width, height: grid.height).fill()
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags.isEmpty, [36, 76].contains(event.keyCode), !selection.isEmpty {
            if !event.isARepeat { copy(nil) }
            return
        }
        super.keyDown(with: event)
    }

    @objc func copy(_ sender: Any?) {
        let text = selectedText
        guard !text.isEmpty else { return }
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else { return }
        balloon?.removeFromSuperview()
        let confirmation = CopyBalloon()
        balloon = confirmation
        addSubview(confirmation)
        needsLayout = true
        confirmation.showBriefly()
    }

    override func selectAll(_ sender: Any?) {
        guard let screen else { return }
        window?.makeFirstResponder(self)
        selection = 0..<(screen.rows * screen.cols)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copy(_:)) { return !selectedText.isEmpty }
        return screen != nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard screen != nil else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "c").target = self
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "a").target = self
        return menu
    }
}
