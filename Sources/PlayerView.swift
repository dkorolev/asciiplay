import AppKit

@MainActor
private final class Transport: NSVisualEffectView {
    var wheel: ((NSEvent) -> Void)?
    override func scrollWheel(with event: NSEvent) { wheel?(event) }
}

@MainActor
private final class Grip: NSButton {
    var move: ((CGFloat, CGFloat) -> Void)?
    private var point = NSPoint.zero
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        point = NSEvent.mouseLocation
    }
    override func mouseDragged(with event: NSEvent) {
        let next = NSEvent.mouseLocation
        move?(next.x - point.x, next.y - point.y)
        point = next
    }
}

@MainActor
private final class RevealButton: NSButton {
    var move: ((NSPoint) -> Void)?
    private var down = NSPoint.zero
    private var dragged = false

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        down = event.locationInWindow
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        if dragged || hypot(point.x - down.x, point.y - down.y) >= 4 {
            dragged = true
            move?(point)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if !dragged, bounds.contains(convert(event.locationInWindow, from: nil)) { performClick(nil) }
    }
}

@MainActor
private final class SeekSlider: NSSlider {
    var tracking: ((Bool) -> Void)?
    override func mouseDown(with event: NSEvent) {
        tracking?(true)
        super.mouseDown(with: event)
        tracking?(false)
    }
}

@MainActor
final class PlayerView: NSView {
    private let selection = TerminalSelection()
    private let transport = Transport()
    private let grip = Grip()
    private let play = NSButton()
    private let slider = SeekSlider()
    private let elapsed = NSTextField(labelWithString: "0:00")
    private let duration = NSTextField(labelWithString: "—")
    private let hide = NSButton()
    private let reveal = RevealButton()
    private let speed = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rates = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]
    private var revealPosition = NSPoint(x: 0.5, y: 0)
    private let close = NSButton()
    private let error = NSTextField(wrappingLabelWithString: "")
    private var recording: Recording?
    private var idle: Timer?
    private var pointerArea: NSTrackingArea?
    private var resume = false
    private var scrubbing = false
    private var normalized = NSPoint(x: 0.5, y: 0)
    private var explicitlyHidden = false
    private var overlayVisible = true
    private var transportShown = true
    private let persistent: Bool
    var closeAction: (() -> Void)?
    var fullScreen = false { didSet { needsLayout = true } }

    init(persistent: Bool) {
        self.persistent = persistent
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.063, green: 0.071, blue: 0.086, alpha: 1).cgColor
        appearance = NSAppearance(named: .darkAqua)
        if persistent {
            let defaults = UserDefaults.standard
            if let x = defaults.object(forKey: "transportX") as? Double,
               let y = defaults.object(forKey: "transportY") as? Double { normalized = NSPoint(x: x, y: y) }
            if let x = defaults.object(forKey: "revealX") as? Double,
               let y = defaults.object(forKey: "revealY") as? Double { revealPosition = NSPoint(x: x, y: y) }
            explicitlyHidden = defaults.bool(forKey: "transportHidden")
        }
        transport.material = .hudWindow
        transport.state = .active
        transport.blendingMode = .withinWindow
        transport.wantsLayer = true
        transport.layer?.cornerRadius = 12
        transport.layer?.masksToBounds = true
        transport.wheel = { [weak self] event in self?.scrollToSeek(event) }
        selection.isHidden = true
        addSubview(selection)
        addSubview(transport)
        configure(grip, symbol: "line.3.horizontal", label: "Move controls", action: #selector(noAction))
        grip.move = { [weak self] dx, dy in self?.move(dx, dy) }
        configure(play, symbol: "pause.fill", label: "Pause", action: #selector(togglePlay))
        configure(hide, symbol: "eye.slash", label: "Hide controls", action: #selector(toggleControls))
        configure(reveal, symbol: "chevron.up", label: "Show controls", action: #selector(toggleControls))
        reveal.move = { [weak self] point in self?.moveReveal(to: point) }
        speed.bezelStyle = .accessoryBarAction
        speed.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        speed.setAccessibilityLabel("Playback speed")
        speed.toolTip = "Playback speed"
        speed.addItems(withTitles: rates.map { String(format: "%g×", $0) })
        speed.selectItem(at: 3)
        speed.target = self
        speed.action = #selector(changeSpeed)
        configure(close, symbol: "xmark.circle.fill", label: "Close preview", action: #selector(closePreview))
        for label in [elapsed, duration] {
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.alignment = .center
        }
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.isContinuous = true
        slider.setAccessibilityLabel("Playback position")
        slider.tracking = { [weak self] active in self?.trackSlider(active) }
        for view in [play, elapsed, slider, duration, speed, grip, hide] { transport.addSubview(view) }
        addSubview(reveal)
        addSubview(close)
        error.alignment = .center
        error.font = .systemFont(ofSize: 16)
        error.isHidden = true
        addSubview(error)
        update()
    }

    required init?(coder: NSCoder) { nil }

    private func configure(_ button: NSButton, symbol: String, label: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.bezelStyle = .accessoryBarAction
        button.target = self
        button.action = action
    }

    func load(_ url: URL, bundle: Bundle) {
        dispose()
        error.isHidden = true
        let session = Recording(url: url, bundle: bundle)
        recording = session
        session.scroll = { [weak self] event in self?.scrollToSeek(event) }
        session.update = { [weak self] in self?.update() }
        session.failure = { [weak self] message in
            self?.error.stringValue = message
            self?.error.isHidden = false
            self?.needsLayout = true
        }
        addSubview(session.web, positioned: .below, relativeTo: selection)
        needsLayout = true
        showTemporarily()
        update()
        session.start()
    }

    func dispose() {
        idle?.invalidate()
        recording?.dispose()
        recording?.web.removeFromSuperview()
        recording = nil
        selection.screen = nil
        scrubbing = false
    }

    override func layout() {
        super.layout()
        recording?.web.frame = bounds
        selection.frame = bounds
        let safe = safeBounds
        let width = max(120, min(520, safe.width - 32))
        let compact = width < 360
        let height: CGFloat = compact ? 68 : 40
        let travelX = max(0, safe.width - width - 32)
        let travelY = max(0, safe.height - height - 40)
        transport.frame = NSRect(x: safe.minX + 16 + travelX * normalized.x,
                                 y: safe.minY + 20 + travelY * normalized.y, width: width, height: height)
        let y: CGFloat = compact ? 36 : 6
        play.frame = NSRect(x: 8, y: y, width: 30, height: 28)
        let labelWidth: CGFloat = width < 270 ? 43 : 61
        elapsed.frame = NSRect(x: 40, y: y + 6, width: labelWidth, height: 18)
        hide.frame = NSRect(x: width - 36, y: y, width: 29, height: 28)
        grip.frame = NSRect(x: width - 64, y: y, width: 25, height: 28)
        speed.frame = NSRect(x: width - 125, y: y + 2, width: 60, height: 24)
        duration.frame = NSRect(x: width - (compact ? 12 : 127) - labelWidth,
                                y: compact ? 10 : y + 6, width: labelWidth, height: 18)
        slider.frame = NSRect(x: compact ? 12 : 104, y: compact ? 5 : 8,
                              width: compact ? width - 30 - labelWidth : width - 296, height: 24)
        let side = revealPosition.x == 0 || revealPosition.x == 1
        let tabSize = side ? NSSize(width: 24, height: 42) : NSSize(width: 42, height: 24)
        let tabX = safe.minX + 2 + max(0, safe.width - tabSize.width - 4) * revealPosition.x
        let tabY = safe.minY + 2 + max(0, safe.height - tabSize.height - 4) * revealPosition.y
        reveal.frame = NSRect(origin: NSPoint(x: tabX, y: tabY), size: tabSize)
        let direction = side ? (revealPosition.x == 0 ? "right" : "left") : (revealPosition.y == 1 ? "down" : "up")
        reveal.image = NSImage(systemSymbolName: "chevron." + direction, accessibilityDescription: nil)
        close.frame = NSRect(x: safe.minX + 12, y: safe.maxY - 42, width: 34, height: 32)
        error.frame = NSRect(x: 24, y: bounds.midY - 45, width: max(0, bounds.width - 48), height: 90)
        applyVisibility()
    }

    private var safeBounds: NSRect {
        let insets = safeAreaInsets
        return NSRect(x: bounds.minX + insets.left, y: bounds.minY + insets.bottom,
                      width: bounds.width - insets.left - insets.right,
                      height: bounds.height - insets.top - insets.bottom)
    }

    private func moveReveal(to windowPoint: NSPoint) {
        let point = convert(windowPoint, from: nil)
        let safe = safeBounds
        let x = min(1, max(0, (point.x - safe.minX) / max(1, safe.width)))
        let y = min(1, max(0, (point.y - safe.minY) / max(1, safe.height)))
        let distances = [x * safe.width, (1 - x) * safe.width, y * safe.height, (1 - y) * safe.height]
        switch distances.firstIndex(of: distances.min() ?? 0) {
        case 0: revealPosition = NSPoint(x: 0, y: y)
        case 1: revealPosition = NSPoint(x: 1, y: y)
        case 2: revealPosition = NSPoint(x: x, y: 0)
        default: revealPosition = NSPoint(x: x, y: 1)
        }
        if persistent {
            UserDefaults.standard.set(revealPosition.x, forKey: "revealX")
            UserDefaults.standard.set(revealPosition.y, forKey: "revealY")
        }
        normalized = revealPosition
        move(0, 0)
    }

    private func move(_ dx: CGFloat, _ dy: CGFloat) {
        normalized.x = min(1, max(0, normalized.x + dx / max(1, bounds.width - safeAreaInsets.left - safeAreaInsets.right - transport.frame.width - 32)))
        normalized.y = min(1, max(0, normalized.y + dy / max(1, bounds.height - safeAreaInsets.top - safeAreaInsets.bottom - transport.frame.height - 40)))
        if persistent {
            UserDefaults.standard.set(normalized.x, forKey: "transportX")
            UserDefaults.standard.set(normalized.y, forKey: "transportY")
        }
        needsLayout = true
    }

    @objc func resetPosition() {
        normalized = NSPoint(x: 0.5, y: 0)
        revealPosition = normalized
        if persistent {
            UserDefaults.standard.removeObject(forKey: "revealX")
            UserDefaults.standard.removeObject(forKey: "revealY")
        }
        move(0, 0)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect], owner: self)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) { showTemporarily() }

    private func showTemporarily() {
        overlayVisible = true
        applyVisibility()
        idle?.invalidate()
        idle = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideIfIdle() }
        }
    }

    private func hideIfIdle() {
        guard let window, recording?.playing == true, !scrubbing else { return }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if transport.frame.contains(pointer) || close.frame.contains(pointer) { return }
        if let responder = window.firstResponder as? NSView, responder.isDescendant(of: transport) || responder === close { return }
        overlayVisible = false
        applyVisibility()
    }

    private func applyVisibility() {
        let workspace = NSWorkspace.shared
        let show = recording?.failed != true && !explicitlyHidden && (overlayVisible || recording?.playing != true)
        transport.layer?.backgroundColor = workspace.accessibilityDisplayShouldReduceTransparency
            ? NSColor(white: 0.12, alpha: 1).cgColor : nil
        if show != transportShown {
            transportShown = show
            if explicitlyHidden || workspace.accessibilityDisplayShouldReduceMotion {
                transport.alphaValue = show ? 1 : 0
                transport.isHidden = !show
            } else {
                if show { transport.isHidden = false }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.14
                    transport.animator().alphaValue = show ? 1 : 0
                } completionHandler: { [weak self] in
                    DispatchQueue.main.async {
                        guard let self, !self.transportShown else { return }
                        self.transport.isHidden = true
                    }
                }
            }
        }
        reveal.isHidden = !explicitlyHidden
        close.isHidden = !fullScreen
        close.alphaValue = overlayVisible ? 1 : 0.55
    }

    private func update() {
        selection.screen = scrubbing ? nil : recording?.pausedScreen
        if !selection.isHidden, let window, window.firstResponder === recording?.web {
            window.makeFirstResponder(selection)
        }
        let total = recording?.duration
        let position = recording?.position ?? 0
        speed.selectItem(at: rates.firstIndex(of: recording?.rate ?? 1) ?? 3)
        speed.isEnabled = recording?.ready == true && recording?.failed == false
        slider.maxValue = max(0.001, total ?? 0)
        if !scrubbing { slider.doubleValue = position }
        slider.isEnabled = (total ?? 0) > 0 && recording?.failed == false
        elapsed.stringValue = Self.clock(scrubbing ? slider.doubleValue : position)
        duration.stringValue = total.map(Self.clock) ?? "—"
        slider.setAccessibilityValueDescription("\(elapsed.stringValue) of \(duration.stringValue)")
        let playing = recording?.playing == true
        let ended = total.map { position >= $0 } ?? false
        let label = playing ? "Pause" : ended ? "Replay" : "Play"
        play.image = NSImage(systemSymbolName: playing ? "pause.fill" : ended ? "arrow.counterclockwise" : "play.fill",
                             accessibilityDescription: label)
        play.setAccessibilityLabel(label)
        play.toolTip = label
        play.isEnabled = recording?.ready == true && recording?.failed == false && (total == nil || recording?.replayable == true)
        applyVisibility()
    }

    private static func clock(_ seconds: Double) -> String {
        let value = Int(seconds)
        if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    @objc private func changeSpeed() {
        guard rates.indices.contains(speed.indexOfSelectedItem), let recording else { return }
        recording.control(play: recording.playing, rate: rates[speed.indexOfSelectedItem])
    }

    @objc private func noAction() {}
    @objc private func closePreview() { closeAction?() }
    @objc func togglePlay() { if play.isEnabled, let recording { recording.control(play: !recording.playing) } }

    @objc func toggleControls() {
        explicitlyHidden.toggle()
        if persistent { UserDefaults.standard.set(explicitlyHidden, forKey: "transportHidden") }
        showTemporarily()
    }

    private func trackSlider(_ active: Bool) {
        guard let recording else { return }
        if active {
            scrubbing = true
            resume = recording.playing
            recording.control(play: false)
        } else {
            scrubbing = false
            seek(to: slider.doubleValue, play: resume)
        }
    }

    @objc private func sliderChanged() {
        let target = slider.doubleValue
        if !scrubbing { seek(to: target); return }
        elapsed.stringValue = Self.clock(target)
        seek(to: target, play: false)
    }

    override func scrollWheel(with event: NSEvent) { scrollToSeek(event) }

    private func scrollToSeek(_ event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        let x = event.scrollingDeltaX, y = event.scrollingDeltaY
        seek(by: (abs(x) > abs(y) ? x : y) * (event.hasPreciseScrollingDeltas ? 0.1 : 1))
    }

    private func seek(by delta: Double) {
        seek(to: (recording?.position ?? 0) + delta)
    }

    private func seek(to target: Double, play: Bool? = nil) {
        guard let recording, let duration = recording.duration else { return }
        let position = min(duration, max(0, target))
        recording.control(time: position, play: (play ?? recording.playing) && position < duration)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command, selection.screen != nil {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": selection.copy(nil); return true
            case "a": selection.selectAll(nil); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 53, closeAction != nil { closePreview(); return true }
        if ((flags == .option || flags == .command) && [36, 76].contains(event.keyCode)) ||
            (flags.subtracting(.shift).isEmpty && (key == "f" || key == "а")) {
            if !event.isARepeat { window?.toggleFullScreen(nil) }
            return true
        }
        guard flags.subtracting(.shift).isEmpty else { return false }
        if window?.firstResponder === grip, (123...126).contains(event.keyCode) {
            move(event.keyCode == 123 ? -8 : event.keyCode == 124 ? 8 : 0,
                 event.keyCode == 125 ? -8 : event.keyCode == 126 ? 8 : 0)
            return true
        }
        switch event.keyCode {
        case 49:
            if !event.isARepeat { togglePlay() }
        case 123: seek(by: flags.contains(.shift) ? -30 : -5)
        case 124: seek(by: flags.contains(.shift) ? 30 : 5)
        case 115: seek(to: 0)
        case 119: seek(to: recording?.duration ?? 0)
        default:
            guard key == "h" else { return false }
            if !event.isARepeat { toggleControls() }
        }
        return true
    }
}
